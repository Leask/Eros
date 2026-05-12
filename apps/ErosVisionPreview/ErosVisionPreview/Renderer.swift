@preconcurrency import AVFoundation
@preconcurrency import ARKit
@preconcurrency import CompositorServices
import CoreVideo
import Foundation
import Metal
import QuartzCore
import simd

nonisolated let alignedUniformsSize =
    (MemoryLayout<Uniforms>.size + 0xFF) & -0x100
nonisolated let alignedViewProjectionArraySize =
    (MemoryLayout<ViewProjectionArray>.size + 0xFF) & -0x100
nonisolated let maxBuffersInFlight = 3

extension MTLDevice {
    nonisolated var supportsErosMSAA: Bool {
        supports32BitMSAA && supportsTextureSampleCount(4)
    }

    nonisolated var erosRasterSampleCount: Int {
        supportsErosMSAA ? 4 : 1
    }
}

extension LayerRenderer.Clock.Instant {
    nonisolated var timeInterval: TimeInterval {
        let components = LayerRenderer.Clock.Instant.epoch
            .duration(to: self)
            .components
        let nanoseconds = TimeInterval(
            components.attoseconds / 1_000_000_000
        )
        return TimeInterval(components.seconds) +
            (nanoseconds / TimeInterval(NSEC_PER_SEC))
    }
}

final class RendererTaskExecutor: TaskExecutor {
    static let shared = RendererTaskExecutor()

    private let queue = DispatchQueue(
        label: "dev.eros.vision-preview.render",
        qos: .userInteractive
    )

    func enqueue(_ job: UnownedJob) {
        queue.async {
            job.runSynchronously(on: self.asUnownedSerialExecutor())
        }
    }

    nonisolated func asUnownedSerialExecutor() -> UnownedTaskExecutor {
        UnownedTaskExecutor(ordinary: self)
    }
}

actor Renderer {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let dynamicUniformBuffer: MTLBuffer
    let pipelineState: MTLRenderPipelineState
    let depthState: MTLDepthStencilState
    let fallbackTexture: MTLTexture
    let vertexBuffer: MTLBuffer
    let vertexCount: Int
    let endFrameEvent: MTLSharedEvent
    let worldTracking: WorldTrackingProvider
    let layerRenderer: LayerRenderer
    let appModel: AppModel
    let renderControl: RenderControl

    #if !targetEnvironment(simulator)
    let residencySets: [MTLResidencySet]
    let commandQueueResidencySet: MTLResidencySet
    #endif

    var committedFrameIndex = UInt64(maxBuffersInFlight)
    var uniformBufferOffset = 0
    var uniformBufferIndex = 0
    var uniforms: UnsafeMutablePointer<Uniforms>
    var currentStereoTexture: MTLTexture
    var videoProvider: VideoTextureProvider?
    var activeVideoRevision = Int.min
    var activeDepthTrackRevision = Int.min
    var smoothedDynamicOffsetPx: Float = 0.0
    var lastDynamicUpdateTimeS: TimeInterval?
    var lastDepthLogBucket = Int.min
    var perDrawableTarget = [LayerRenderer.Drawable.Target: DrawableTarget]()
    var loggedFirstFrame = false

    init(
        _ layerRenderer: LayerRenderer,
        appModel: AppModel,
        renderControl: RenderControl
    ) {
        print("ErosDebug: renderer init begin")
        self.layerRenderer = layerRenderer
        self.device = layerRenderer.device
        self.appModel = appModel
        self.renderControl = renderControl
        self.commandQueue = device.makeCommandQueue()!

        #if !targetEnvironment(simulator)
        let residencySetDesc = MTLResidencySetDescriptor()
        residencySetDesc.initialCapacity = 4
        var createdResidencySets = [MTLResidencySet]()
        for _ in 0...maxBuffersInFlight {
            createdResidencySets.append(
                try! device.makeResidencySet(descriptor: residencySetDesc)
            )
        }
        self.residencySets = createdResidencySets
        #endif

        self.endFrameEvent = device.makeSharedEvent()!
        self.endFrameEvent.signaledValue = UInt64(maxBuffersInFlight)

        let uniformBufferSize = alignedUniformsSize * maxBuffersInFlight
        self.dynamicUniformBuffer = device.makeBuffer(
            length: uniformBufferSize,
            options: [.storageModeShared]
        )!
        self.dynamicUniformBuffer.label = "ErosUniformBuffer"
        self.uniforms = UnsafeMutableRawPointer(
            dynamicUniformBuffer.contents()
        ).bindMemory(to: Uniforms.self, capacity: 1)

        let mesh = Self.buildSBS180Mesh(device: device)
        self.vertexBuffer = mesh.buffer
        self.vertexCount = mesh.vertexCount
        self.pipelineState = try! Self.buildRenderPipeline(
            device: device,
            layerRenderer: layerRenderer
        )
        self.depthState = Self.buildDepthStencilState(device: device)
        let fallbackTexture = Self.loadStereoTexture(device: device)
        self.fallbackTexture = fallbackTexture
        self.currentStereoTexture = fallbackTexture

        #if !targetEnvironment(simulator)
        residencySetDesc.initialCapacity = 5
        let residencySet = try! device.makeResidencySet(
            descriptor: residencySetDesc
        )
        residencySet.addAllocations([
            vertexBuffer,
            dynamicUniformBuffer,
            fallbackTexture,
        ])
        residencySet.commit()
        self.commandQueueResidencySet = residencySet
        commandQueue.addResidencySet(residencySet)
        #endif

        self.worldTracking = WorldTrackingProvider()
        print("ErosDebug: renderer init complete")
    }

    @MainActor
    static func startRenderLoop(
        _ layerRenderer: LayerRenderer,
        appModel: AppModel,
        renderControl: RenderControl,
        arSession: ARKitSession
    ) {
        print("ErosDebug: start render loop requested")
        Task(executorPreference: RendererTaskExecutor.shared) {
            print("ErosDebug: render task started")
            let renderer = Renderer(
                layerRenderer,
                appModel: appModel,
                renderControl: renderControl
            )
            await renderer.startARSession(arSession)
            await renderer.renderLoop()
        }
    }

    private func startARSession(_ arSession: ARKitSession) async {
        do {
            print("ErosDebug: AR session run begin")
            try await arSession.run([worldTracking])
            print("ErosDebug: AR session run complete")
        } catch {
            print("ErosDebug: AR session failed: \(error)")
        }
    }

    static func buildRenderPipeline(
        device: MTLDevice,
        layerRenderer: LayerRenderer
    ) throws -> MTLRenderPipelineState {
        let library = device.makeDefaultLibrary()
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.label = "ErosStereoPipeline"
        pipelineDescriptor.vertexFunction =
            library?.makeFunction(name: "stereoVertexShader")
        pipelineDescriptor.fragmentFunction =
            library?.makeFunction(name: "stereoFragmentShader")
        pipelineDescriptor.rasterSampleCount = device.erosRasterSampleCount
        pipelineDescriptor.colorAttachments[0].pixelFormat =
            layerRenderer.configuration.colorFormat
        pipelineDescriptor.depthAttachmentPixelFormat =
            layerRenderer.configuration.depthFormat
        pipelineDescriptor.maxVertexAmplificationCount =
            layerRenderer.properties.viewCount
        return try device.makeRenderPipelineState(descriptor: pipelineDescriptor)
    }

    static func buildDepthStencilState(device: MTLDevice) -> MTLDepthStencilState {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = .greater
        descriptor.isDepthWriteEnabled = true
        return device.makeDepthStencilState(descriptor: descriptor)!
    }

    struct MeshBuffer {
        let buffer: MTLBuffer
        let vertexCount: Int
    }

    static func buildSBS180Mesh(device: MTLDevice) -> MeshBuffer {
        let horizontalSegments = 96
        let verticalSegments = 48
        let horizontalFOV = Float.pi
        let verticalFOV = Float.pi
        var vertices = [StereoVertex]()
        vertices.reserveCapacity(horizontalSegments * verticalSegments * 6)

        func makeVertex(_ u: Float, _ v: Float) -> StereoVertex {
            let yaw = (u - 0.5) * horizontalFOV
            let pitch = (0.5 - v) * verticalFOV
            let cosPitch = cos(pitch)
            let direction = SIMD3<Float>(
                sin(yaw) * cosPitch,
                sin(pitch),
                -cos(yaw) * cosPitch
            )
            return StereoVertex(
                position: direction,
                texCoord: SIMD2<Float>(u, v)
            )
        }

        for y in 0..<verticalSegments {
            let v0 = Float(y) / Float(verticalSegments)
            let v1 = Float(y + 1) / Float(verticalSegments)

            for x in 0..<horizontalSegments {
                let u0 = Float(x) / Float(horizontalSegments)
                let u1 = Float(x + 1) / Float(horizontalSegments)

                let topLeft = makeVertex(u0, v0)
                let bottomLeft = makeVertex(u0, v1)
                let bottomRight = makeVertex(u1, v1)
                let topRight = makeVertex(u1, v0)

                vertices.append(topLeft)
                vertices.append(bottomLeft)
                vertices.append(bottomRight)
                vertices.append(topLeft)
                vertices.append(bottomRight)
                vertices.append(topRight)
            }
        }

        let buffer = device.makeBuffer(
            bytes: vertices,
            length: MemoryLayout<StereoVertex>.stride * vertices.count,
            options: [.storageModeShared]
        )!
        return MeshBuffer(buffer: buffer, vertexCount: vertices.count)
    }

    static func loadStereoTexture(device: MTLDevice) -> MTLTexture {
        return makeFallbackTexture(device: device)
    }

    static func makeFallbackTexture(device: MTLDevice) -> MTLTexture {
        let width = 1024
        let height = 512
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                let leftEye = x < width / 2
                let tile = ((x / 48) + (y / 48)) % 2 == 0
                pixels[index + 0] = leftEye ? (tile ? 230 : 40) : 40
                pixels[index + 1] = leftEye ? 60 : (tile ? 230 : 40)
                pixels[index + 2] = leftEye ? 50 : 220
                pixels[index + 3] = 255
            }
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: pixels,
            bytesPerRow: width * 4
        )
        texture.label = "ErosFallbackStereoFrame"
        return texture
    }

    private func updateDynamicBufferState(frameIndex: UInt64) {
        uniformBufferIndex = (uniformBufferIndex + 1) % maxBuffersInFlight
        uniformBufferOffset = alignedUniformsSize * uniformBufferIndex
        uniforms = UnsafeMutableRawPointer(
            dynamicUniformBuffer.contents() + uniformBufferOffset
        ).bindMemory(to: Uniforms.self, capacity: 1)

        #if !targetEnvironment(simulator)
        residencySets[uniformBufferIndex].removeAllAllocations()
        residencySets[uniformBufferIndex].commit()
        #endif

        perDrawableTarget = perDrawableTarget.filter {
            $0.value.lastUsedFrameIndex + 90 > frameIndex
        }
    }

    private func updateUniforms(_ snapshot: RenderControlSnapshot) {
        let radius = snapshot.projectionRadiusMeters
        let modelMatrix = matrix4x4Scale(radius, radius, radius)
        let effectiveOffsetPx = dynamicOffsetPx(snapshot)

        uniforms[0].modelMatrix = modelMatrix
        uniforms[0].rightOffsetUV = effectiveOffsetPx / snapshot.eyeWidth
        uniforms[0].showAdjusted = snapshot.showAdjusted ? 1.0 : 0.0
        uniforms[0]._padding0 = 0.0
        uniforms[0]._padding1 = 0.0
    }

    private func updateVideoSource(_ snapshot: RenderControlSnapshot) {
        guard snapshot.videoRevision != activeVideoRevision else {
            return
        }
        activeVideoRevision = snapshot.videoRevision
        videoProvider = nil
        currentStereoTexture = fallbackTexture

        guard let url = URL(string: snapshot.videoURLString) else {
            print("ErosDebug: invalid video URL")
            return
        }
        print("ErosDebug: video source update \(url.absoluteString)")
        videoProvider = VideoTextureProvider(url: url, device: device)
    }

    private func updateVideoTexture() {
        guard let texture = videoProvider?.currentTexture() else {
            return
        }
        currentStereoTexture = texture
    }

    private func dynamicOffsetPx(_ snapshot: RenderControlSnapshot) -> Float {
        if snapshot.depthTrackRevision != activeDepthTrackRevision {
            activeDepthTrackRevision = snapshot.depthTrackRevision
            smoothedDynamicOffsetPx = 0.0
            lastDynamicUpdateTimeS = nil
            lastDepthLogBucket = Int.min
        }
        guard snapshot.dynamicDepthEnabled,
              let depthTrack = snapshot.depthTrack,
              !depthTrack.isEmpty,
              let playbackTimeS = videoProvider?.currentTimeSeconds,
              let nearness = depthTrack.relativeNearness(
                  at: playbackTimeS,
                  centerX: snapshot.viewportCenterX,
                  centerY: snapshot.viewportCenterY
              ) else {
            smoothedDynamicOffsetPx = 0.0
            lastDynamicUpdateTimeS = nil
            return snapshot.offsetPx
        }

        let targetDynamicOffsetPx = (
            nearness - snapshot.dynamicDepthNeutral
        ) * snapshot.dynamicDepthScalePx
        let now = CACurrentMediaTime()
        let previous = lastDynamicUpdateTimeS ?? now
        let delta = max(0.0, min(0.2, now - previous))
        lastDynamicUpdateTimeS = now
        let alpha = Float(1.0 - exp(-delta / 0.45))
        smoothedDynamicOffsetPx += (
            targetDynamicOffsetPx - smoothedDynamicOffsetPx
        ) * alpha

        let bucket = Int(playbackTimeS / 5.0)
        if bucket != lastDepthLogBucket {
            lastDepthLogBucket = bucket
            let effective = snapshot.offsetPx + smoothedDynamicOffsetPx
            print(
                "ErosDebug: depth offset t=\(playbackTimeS) " +
                "near=\(nearness) dynamic=\(smoothedDynamicOffsetPx) " +
                "effective=\(effective)"
            )
        }

        return snapshot.offsetPx + smoothedDynamicOffsetPx
    }

    func renderFrame() {
        guard let frame = layerRenderer.queryNextFrame() else {
            return
        }
        if !loggedFirstFrame {
            loggedFirstFrame = true
            print("ErosDebug: first compositor frame \(frame.frameIndex)")
        }
        guard endFrameEvent.wait(
            untilSignaledValue: committedFrameIndex -
                UInt64(maxBuffersInFlight),
            timeoutMS: 10_000
        ) else {
            return
        }

        frame.startUpdate()
        updateDynamicBufferState(frameIndex: frame.frameIndex)
        let snapshot = renderControl.current()
        updateVideoSource(snapshot)
        updateVideoTexture()
        updateUniforms(snapshot)
        frame.endUpdate()

        guard let timing = frame.predictTiming() else {
            return
        }
        LayerRenderer.Clock().wait(until: timing.optimalInputTime)

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        #if !targetEnvironment(simulator)
        commandBuffer.useResidencySet(residencySets[uniformBufferIndex])
        #endif

        let drawables = frame.queryDrawables()
        guard !drawables.isEmpty else {
            return
        }

        frame.startSubmission()

        for drawable in drawables {
            render(
                drawable: drawable,
                commandBuffer: commandBuffer,
                frameIndex: frame.frameIndex
            )
        }

        committedFrameIndex += 1
        commandBuffer.encodeSignalEvent(
            endFrameEvent,
            value: committedFrameIndex
        )
        commandBuffer.commit()
        frame.endSubmission()
    }

    func render(
        drawable: LayerRenderer.Drawable,
        commandBuffer: MTLCommandBuffer,
        frameIndex: UInt64
    ) {
        let time = drawable.frameTiming.presentationTime.timeInterval
        drawable.deviceAnchor = worldTracking.queryDeviceAnchor(
            atTimestamp: time
        )

        if perDrawableTarget[drawable.target] == nil {
            perDrawableTarget[drawable.target] =
                DrawableTarget(drawable: drawable)
        }
        let drawableTarget = perDrawableTarget[drawable.target]!
        drawableTarget.updateBufferState(
            uniformBufferIndex: uniformBufferIndex,
            frameIndex: frameIndex
        )
        drawableTarget.updateViewProjectionArray(drawable: drawable)

        let renderPassDescriptor = MTLRenderPassDescriptor()
        if device.supportsErosMSAA {
            let renderTargets =
                drawableTarget.memorylessTargets[uniformBufferIndex]
            renderPassDescriptor.colorAttachments[0].resolveTexture =
                drawable.colorTextures[0]
            renderPassDescriptor.colorAttachments[0].texture =
                renderTargets.color
            renderPassDescriptor.depthAttachment.resolveTexture =
                drawable.depthTextures[0]
            renderPassDescriptor.depthAttachment.texture =
                renderTargets.depth
            renderPassDescriptor.colorAttachments[0].storeAction =
                .multisampleResolve
            renderPassDescriptor.depthAttachment.storeAction =
                .multisampleResolve
        } else {
            renderPassDescriptor.colorAttachments[0].texture =
                drawable.colorTextures[0]
            renderPassDescriptor.depthAttachment.texture =
                drawable.depthTextures[0]
            renderPassDescriptor.colorAttachments[0].storeAction = .store
            renderPassDescriptor.depthAttachment.storeAction = .store
        }

        renderPassDescriptor.colorAttachments[0].loadAction = .clear
        renderPassDescriptor.colorAttachments[0].clearColor =
            MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
        renderPassDescriptor.depthAttachment.loadAction = .clear
        renderPassDescriptor.depthAttachment.clearDepth = 0.0
        renderPassDescriptor.rasterizationRateMap =
            drawable.rasterizationRateMaps.first
        if layerRenderer.configuration.layout == .layered {
            renderPassDescriptor.renderTargetArrayLength =
                drawable.views.count
        }

        #if !targetEnvironment(simulator)
        let residencySet = residencySets[uniformBufferIndex]
        residencySet.addAllocations([
            drawable.colorTextures[0],
            drawable.depthTextures[0],
            currentStereoTexture,
            drawableTarget.viewProjectionBuffer,
        ])
        residencySet.commit()
        #endif

        guard let encoder = commandBuffer.makeRenderCommandEncoder(
            descriptor: renderPassDescriptor
        ) else {
            return
        }

        encoder.label = "ErosStereoRenderEncoder"
        encoder.setCullMode(.none)
        encoder.setRenderPipelineState(pipelineState)
        encoder.setDepthStencilState(depthState)
        encoder.setViewports(drawable.views.map { $0.textureMap.viewport })

        if drawable.views.count > 1 {
            var mappings = (0..<drawable.views.count).map {
                MTLVertexAmplificationViewMapping(
                    viewportArrayIndexOffset: UInt32($0),
                    renderTargetArrayIndexOffset: UInt32($0)
                )
            }
            encoder.setVertexAmplificationCount(
                drawable.views.count,
                viewMappings: &mappings
            )
        }

        encoder.setVertexBuffer(
            vertexBuffer,
            offset: 0,
            index: BufferIndex.vertices.rawValue
        )
        encoder.setVertexBuffer(
            dynamicUniformBuffer,
            offset: uniformBufferOffset,
            index: BufferIndex.uniforms.rawValue
        )
        encoder.setVertexBuffer(
            drawableTarget.viewProjectionBuffer,
            offset: drawableTarget.viewProjectionBufferOffset,
            index: BufferIndex.viewProjection.rawValue
        )
        encoder.setFragmentBuffer(
            dynamicUniformBuffer,
            offset: uniformBufferOffset,
            index: BufferIndex.uniforms.rawValue
        )
        encoder.setFragmentTexture(
            currentStereoTexture,
            index: TextureIndex.stereoFrame.rawValue
        )
        encoder.drawPrimitives(
            type: .triangle,
            vertexStart: 0,
            vertexCount: vertexCount
        )
        encoder.endEncoding()

        drawable.encodePresent(commandBuffer: commandBuffer)
    }

    func renderLoop() {
        while true {
            if layerRenderer.state == .invalidated {
                Task { @MainActor in
                    appModel.immersiveSpaceState = .closed
                }
                return
            }

            if layerRenderer.state == .paused {
                Task { @MainActor in
                    appModel.immersiveSpaceState = .inTransition
                }
                layerRenderer.waitUntilRunning()
                continue
            }

            Task { @MainActor in
                if appModel.immersiveSpaceState != .open {
                    appModel.immersiveSpaceState = .open
                }
            }
            autoreleasepool {
                renderFrame()
            }
        }
    }
}

final class VideoTextureProvider {
    private let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private let textureCache: CVMetalTextureCache
    private var currentCVTexture: CVMetalTexture?
    private var currentFrameTexture: MTLTexture?
    private var lastItemTimeS: Double = 0.0

    var currentTimeSeconds: Double {
        let playerTime = player.currentTime().seconds
        if playerTime.isFinite {
            return playerTime
        }
        return lastItemTimeS
    }

    init?(url: URL, device: MTLDevice) {
        print("ErosDebug: video provider init \(url.absoluteString)")
        var cache: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            device,
            nil,
            &cache
        )
        guard cacheStatus == kCVReturnSuccess, let cache else {
            print("ErosDebug: video texture cache create failed")
            return nil
        }
        textureCache = cache

        let pixelBufferAttributes: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String:
                kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
        ]
        output = AVPlayerItemVideoOutput(
            pixelBufferAttributes: pixelBufferAttributes
        )
        output.suppressesPlayerRendering = true

        let item = AVPlayerItem(url: url)
        item.add(output)
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = true
        player.isMuted = false
        player.play()
    }

    func currentTexture() -> MTLTexture? {
        restartIfNeeded()

        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        if itemTime.seconds.isFinite {
            lastItemTimeS = itemTime.seconds
        }
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let pixelBuffer = output.copyPixelBuffer(
                  forItemTime: itemTime,
                  itemTimeForDisplay: nil
              ) else {
            return currentFrameTexture
        }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTexture
        )
        guard status == kCVReturnSuccess,
              let cvTexture,
              let texture = CVMetalTextureGetTexture(cvTexture) else {
            return currentFrameTexture
        }

        currentCVTexture = cvTexture
        currentFrameTexture = texture
        return texture
    }

    private func restartIfNeeded() {
        guard let item = player.currentItem,
              item.status == .readyToPlay,
              item.duration.isNumeric else {
            return
        }

        let remaining = item.duration - player.currentTime()
        if remaining.seconds <= 0.05 {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        }
    }
}

extension Renderer {
    final class DrawableTarget {
        var lastUsedFrameIndex: UInt64 = 0
        let memorylessTargets: [(color: MTLTexture, depth: MTLTexture)]
        let viewProjectionBuffer: MTLBuffer
        var viewProjectionBufferOffset = 0
        var viewProjectionArray: UnsafeMutablePointer<ViewProjectionArray>

        nonisolated init(drawable: LayerRenderer.Drawable) {
            let device = drawable.colorTextures[0].device

            nonisolated func renderTarget(
                resolveTexture: MTLTexture
            ) -> MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: resolveTexture.pixelFormat,
                    width: resolveTexture.width,
                    height: resolveTexture.height,
                    mipmapped: false
                )
                descriptor.usage = .renderTarget
                descriptor.textureType = .type2DMultisampleArray
                descriptor.sampleCount = device.erosRasterSampleCount
                descriptor.storageMode = .memoryless
                descriptor.arrayLength = resolveTexture.arrayLength
                return device.makeTexture(descriptor: descriptor)!
            }

            if device.supportsErosMSAA {
                memorylessTargets = .init(
                    repeating: (
                        renderTarget(resolveTexture: drawable.colorTextures[0]),
                        renderTarget(resolveTexture: drawable.depthTextures[0])
                    ),
                    count: maxBuffersInFlight
                )
            } else {
                memorylessTargets = []
            }

            let bufferSize = alignedViewProjectionArraySize *
                maxBuffersInFlight
            viewProjectionBuffer = device.makeBuffer(
                length: bufferSize,
                options: [.storageModeShared]
            )!
            viewProjectionArray = UnsafeMutableRawPointer(
                viewProjectionBuffer.contents()
            ).bindMemory(to: ViewProjectionArray.self, capacity: 1)
        }

        nonisolated func updateBufferState(
            uniformBufferIndex: Int,
            frameIndex: UInt64
        ) {
            viewProjectionBufferOffset = alignedViewProjectionArraySize *
                uniformBufferIndex
            viewProjectionArray = UnsafeMutableRawPointer(
                viewProjectionBuffer.contents() + viewProjectionBufferOffset
            ).bindMemory(to: ViewProjectionArray.self, capacity: 1)
            lastUsedFrameIndex = frameIndex
        }

        nonisolated func updateViewProjectionArray(
            drawable: LayerRenderer.Drawable
        ) {
            let anchorTransform =
                drawable.deviceAnchor?.originFromAnchorTransform ??
                matrix_identity_float4x4

            nonisolated func viewProjection(for index: Int) -> float4x4 {
                let view = drawable.views[index]
                let viewMatrix = (anchorTransform * view.transform).inverse
                return drawable.computeProjection(viewIndex: index) *
                    viewMatrix
            }

            viewProjectionArray[0].viewProjectionMatrix.0 =
                viewProjection(for: 0)
            if drawable.views.count > 1 {
                viewProjectionArray[0].viewProjectionMatrix.1 =
                    viewProjection(for: 1)
            }
        }
    }
}

nonisolated func matrix4x4Translation(
    _ x: Float,
    _ y: Float,
    _ z: Float
) -> matrix_float4x4 {
    matrix_float4x4(columns: (
        vector_float4(1.0, 0.0, 0.0, 0.0),
        vector_float4(0.0, 1.0, 0.0, 0.0),
        vector_float4(0.0, 0.0, 1.0, 0.0),
        vector_float4(x, y, z, 1.0)
    ))
}

nonisolated func matrix4x4Scale(
    _ x: Float,
    _ y: Float,
    _ z: Float
) -> matrix_float4x4 {
    matrix_float4x4(columns: (
        vector_float4(x, 0.0, 0.0, 0.0),
        vector_float4(0.0, y, 0.0, 0.0),
        vector_float4(0.0, 0.0, z, 0.0),
        vector_float4(0.0, 0.0, 0.0, 1.0)
    ))
}
