@preconcurrency import AVFoundation
@preconcurrency import ARKit
@preconcurrency import CompositorServices
import CoreGraphics
import CoreText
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
nonisolated let hudVertexBufferIndex = 3
nonisolated let hudTextureIndex = 1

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
    let hudPipelineState: MTLRenderPipelineState
    let depthState: MTLDepthStencilState
    let fallbackTexture: MTLTexture
    let vertexBuffer: MTLBuffer
    let vertexCount: Int
    let hudVertexBuffer: MTLBuffer
    let hudVertexCount: Int
    let hudTextureProvider: HUDTextureProvider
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
    var activeSeekRevision = 0
    var activePlaybackPaused: Bool?
    var smoothedDynamicOffsetPx: Float = 0.0
    var smoothedDepthFocusOffsetPx: Float = 0.0
    var smoothedFeatureOffsetPx: Float = 0.0
    var smoothedRadiusPullbackMeters: Float = 0.0
    var targetDepthFocusOffsetPx: Float = 0.0
    var targetFeatureOffsetPx: Float = 0.0
    var observedFeatureDisparityPx: Float = 0.0
    var focusNearnessSignal: Float?
    var focusDisparityPx: Float = 0.0
    var predictedDisparityPx: Float = 0.0
    var depthFocusTargetDisparityPx: Float = 0.0
    var residualDisparityPx: Float = 0.0
    var disparityCalibration = DisparityCalibration()
    var featureConfidence: Float = 0.0
    var featureOffsetHistory = [Float]()
    var lastDynamicUpdateTimeS: TimeInterval?
    var lastFeatureAlignmentUpdateTimeS: TimeInterval = 0.0
    var lastReliableFeatureAlignmentTimeS: TimeInterval = 0.0
    var lastDepthLogBucket = Int.min
    var lastTelemetryUpdateTimeS: TimeInterval = 0.0
    var liveViewportCenter = SIMD2<Float>(0.5, 0.5)
    var hasLiveViewportCenter = false
    let featureAlignmentEstimator = FeatureAlignmentEstimator()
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
        self.hudPipelineState = try! Self.buildHUDPipeline(
            device: device,
            layerRenderer: layerRenderer
        )
        self.depthState = Self.buildDepthStencilState(device: device)
        let fallbackTexture = Self.loadStereoTexture(device: device)
        self.fallbackTexture = fallbackTexture
        self.currentStereoTexture = fallbackTexture
        let hudMesh = Self.buildHUDMesh(device: device)
        self.hudVertexBuffer = hudMesh.buffer
        self.hudVertexCount = hudMesh.vertexCount
        self.hudTextureProvider = HUDTextureProvider(device: device)

        #if !targetEnvironment(simulator)
        residencySetDesc.initialCapacity = 5
        let residencySet = try! device.makeResidencySet(
            descriptor: residencySetDesc
        )
        residencySet.addAllocations([
            vertexBuffer,
            hudVertexBuffer,
            dynamicUniformBuffer,
            fallbackTexture,
            hudTextureProvider.texture,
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

    static func buildHUDPipeline(
        device: MTLDevice,
        layerRenderer: LayerRenderer
    ) throws -> MTLRenderPipelineState {
        let library = device.makeDefaultLibrary()
        let pipelineDescriptor = MTLRenderPipelineDescriptor()
        pipelineDescriptor.label = "ErosHUDPipeline"
        pipelineDescriptor.vertexFunction =
            library?.makeFunction(name: "hudVertexShader")
        pipelineDescriptor.fragmentFunction =
            library?.makeFunction(name: "hudFragmentShader")
        pipelineDescriptor.rasterSampleCount = device.erosRasterSampleCount
        pipelineDescriptor.colorAttachments[0].pixelFormat =
            layerRenderer.configuration.colorFormat
        pipelineDescriptor.colorAttachments[0].isBlendingEnabled = true
        pipelineDescriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        pipelineDescriptor.colorAttachments[0].destinationRGBBlendFactor =
            .oneMinusSourceAlpha
        pipelineDescriptor.colorAttachments[0].rgbBlendOperation = .add
        pipelineDescriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        pipelineDescriptor.colorAttachments[0].destinationAlphaBlendFactor =
            .oneMinusSourceAlpha
        pipelineDescriptor.colorAttachments[0].alphaBlendOperation = .add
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

    static func buildHUDMesh(device: MTLDevice) -> MeshBuffer {
        let vertexCount = 6
        let vertices = [HUDVertex](
            repeating: HUDVertex(position: .zero, texCoord: .zero),
            count: vertexCount * maxBuffersInFlight
        )
        let buffer = device.makeBuffer(
            bytes: vertices,
            length: MemoryLayout<HUDVertex>.stride * vertices.count,
            options: [.storageModeShared]
        )!
        return MeshBuffer(buffer: buffer, vertexCount: vertexCount)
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

    struct DynamicOffsetTelemetry {
        let playbackTimeS: Double
        let durationS: Double
        let viewportCenterX: Float
        let viewportCenterY: Float
        let centerNearness: Float?
        let focusNearness: Float?
        let predictedDisparityPx: Float
        let depthFocusTargetPx: Float
        let depthFocusOffsetPx: Float
        let observedDisparityPx: Float
        let residualDisparityPx: Float
        let calibrationSlope: Float
        let calibrationBias: Float
        let dynamicOffsetPx: Float
        let featureOffsetPx: Float
        let featureConfidence: Float
        let effectiveOffsetPx: Float
        let radiusPullbackMeters: Float
        let effectiveRadiusMeters: Float
    }

    private func updateUniforms(
        _ snapshot: RenderControlSnapshot
    ) -> DynamicOffsetTelemetry {
        let telemetry = dynamicOffsetTelemetry(snapshot)
        let radius = telemetry.effectiveRadiusMeters
        let modelMatrix = matrix4x4Scale(radius, radius, radius)

        uniforms[0].modelMatrix = modelMatrix
        uniforms[0].viewportCenter = SIMD2<Float>(
            telemetry.viewportCenterX,
            telemetry.viewportCenterY
        )
        uniforms[0].rightOffsetUV =
            telemetry.effectiveOffsetPx / snapshot.eyeWidth
        uniforms[0].showAdjusted = snapshot.showAdjusted ? 1.0 : 0.0
        uniforms[0].showCrosshair = snapshot.showCrosshair ? 1.0 : 0.0
        uniforms[0]._padding0 = 0.0
        uniforms[0]._padding1 = SIMD2<Float>(0.0, 0.0)
        return telemetry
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
        activeSeekRevision = snapshot.seekRevision
        activePlaybackPaused = nil
    }

    private func applySeek(_ snapshot: RenderControlSnapshot) {
        guard snapshot.seekRevision != activeSeekRevision else {
            return
        }
        activeSeekRevision = snapshot.seekRevision
        videoProvider?.seek(
            to: snapshot.seekTimeS,
            paused: snapshot.playbackPaused
        )
        activePlaybackPaused = snapshot.playbackPaused
        smoothedDynamicOffsetPx = 0.0
        smoothedDepthFocusOffsetPx = 0.0
        smoothedFeatureOffsetPx = 0.0
        targetDepthFocusOffsetPx = 0.0
        targetFeatureOffsetPx = 0.0
        observedFeatureDisparityPx = 0.0
        focusNearnessSignal = nil
        focusDisparityPx = 0.0
        predictedDisparityPx = 0.0
        depthFocusTargetDisparityPx = 0.0
        residualDisparityPx = 0.0
        disparityCalibration.reset()
        featureConfidence = 0.0
        featureOffsetHistory.removeAll()
        smoothedRadiusPullbackMeters = 0.0
        lastDynamicUpdateTimeS = nil
        lastFeatureAlignmentUpdateTimeS = 0.0
        lastReliableFeatureAlignmentTimeS = 0.0
    }

    private func applyPlaybackState(_ snapshot: RenderControlSnapshot) {
        guard activePlaybackPaused != snapshot.playbackPaused else {
            return
        }
        activePlaybackPaused = snapshot.playbackPaused
        videoProvider?.setPaused(snapshot.playbackPaused)
    }

    private func updateVideoTexture() {
        guard let texture = videoProvider?.currentTexture() else {
            return
        }
        currentStereoTexture = texture
    }

    private func dynamicOffsetTelemetry(
        _ snapshot: RenderControlSnapshot
    ) -> DynamicOffsetTelemetry {
        if snapshot.depthTrackRevision != activeDepthTrackRevision {
            activeDepthTrackRevision = snapshot.depthTrackRevision
            smoothedDynamicOffsetPx = 0.0
            smoothedDepthFocusOffsetPx = 0.0
            targetDepthFocusOffsetPx = 0.0
            focusNearnessSignal = nil
            focusDisparityPx = 0.0
            predictedDisparityPx = 0.0
            depthFocusTargetDisparityPx = 0.0
            residualDisparityPx = 0.0
            disparityCalibration.reset()
            smoothedRadiusPullbackMeters = 0.0
            lastDynamicUpdateTimeS = nil
            lastDepthLogBucket = Int.min
        }
        let playbackTimeS = videoProvider?.currentTimeSeconds ?? 0.0
        let durationS = videoProvider?.durationSeconds ?? 0.0
        var focusSnapshot = snapshot
        let viewportCenter = currentViewportCenter(snapshot: snapshot)
        focusSnapshot.viewportCenterX = viewportCenter.x
        focusSnapshot.viewportCenterY = viewportCenter.y
        let nearness = Self.centerNearness(
            snapshot: focusSnapshot,
            playbackTimeS: playbackTimeS
        )
        let focusNearness = Self.focusNearness(
            snapshot: focusSnapshot,
            playbackTimeS: playbackTimeS
        )
        let now = CACurrentMediaTime()
        let previous = lastDynamicUpdateTimeS ?? now
        let delta = max(0.0, min(0.2, now - previous))
        lastDynamicUpdateTimeS = now
        let alpha = Float(1.0 - exp(-delta / 0.45))

        updateFeatureAlignmentTarget(snapshot: focusSnapshot, now: now)

        let targetDynamicOffsetPx: Float
        if snapshot.dynamicDepthEnabled, let nearness {
            targetDynamicOffsetPx = (
                nearness - snapshot.dynamicDepthNeutral
            ) * snapshot.dynamicDepthScalePx * snapshot.dynamicDepthGain
        } else {
            targetDynamicOffsetPx = 0.0
        }
        let targetPullbackMeters: Float
        if let pullbackNearness = focusNearness ?? nearness {
            targetPullbackMeters = Self.nearPullbackMeters(
                nearness: pullbackNearness,
                snapshot: snapshot
            )
        } else {
            targetPullbackMeters = 0.0
        }
        updateDisparityControllerTarget(
            snapshot: snapshot,
            nearness: focusNearness ?? nearness
        )
        smoothedDynamicOffsetPx += (
            targetDynamicOffsetPx - smoothedDynamicOffsetPx
        ) * alpha
        smoothDepthFocusOffset(delta: delta)
        residualDisparityPx = focusDisparityPx - smoothedDepthFocusOffsetPx
        smoothFeatureOffset(delta: delta)
        smoothedRadiusPullbackMeters += (
            targetPullbackMeters - smoothedRadiusPullbackMeters
        ) * alpha

        let bucket = Int(playbackTimeS / 5.0)
        if bucket != lastDepthLogBucket {
            lastDepthLogBucket = bucket
            let effective = snapshot.offsetPx +
                smoothedDynamicOffsetPx + smoothedDepthFocusOffsetPx +
                smoothedFeatureOffsetPx
            let depth = nearness.map {
                String(format: "%.3f", $0)
            } ?? "none"
            let focusNear = focusNearness.map {
                String(format: "%.3f", $0)
            } ?? "none"
            print(
                "ErosDebug: depth offset t=\(playbackTimeS) " +
                "near=\(depth) " +
                "focusNear=\(focusNear) " +
                "uv=\(viewportCenter.x),\(viewportCenter.y) " +
                "dynamic=\(smoothedDynamicOffsetPx) " +
                "focus=\(smoothedDepthFocusOffsetPx) " +
                "targetDisp=\(depthFocusTargetDisparityPx) " +
                "predicted=\(predictedDisparityPx) " +
                "observed=\(observedFeatureDisparityPx) " +
                "residual=\(residualDisparityPx) " +
                "feature=\(smoothedFeatureOffsetPx) " +
                "featureConfidence=\(featureConfidence) " +
                "gain=\(snapshot.dynamicDepthGain) " +
                "pullback=\(smoothedRadiusPullbackMeters) " +
                "effective=\(effective)"
            )
        }

        return DynamicOffsetTelemetry(
            playbackTimeS: playbackTimeS,
            durationS: durationS,
            viewportCenterX: viewportCenter.x,
            viewportCenterY: viewportCenter.y,
            centerNearness: focusNearness ?? nearness,
            focusNearness: focusNearness,
            predictedDisparityPx: predictedDisparityPx,
            depthFocusTargetPx: depthFocusTargetDisparityPx,
            depthFocusOffsetPx: smoothedDepthFocusOffsetPx,
            observedDisparityPx: observedFeatureDisparityPx,
            residualDisparityPx: residualDisparityPx,
            calibrationSlope: disparityCalibration.coefficients.slope,
            calibrationBias: disparityCalibration.coefficients.bias,
            dynamicOffsetPx: smoothedDynamicOffsetPx,
            featureOffsetPx: smoothedFeatureOffsetPx,
            featureConfidence: featureConfidence,
            effectiveOffsetPx: snapshot.offsetPx +
                smoothedDynamicOffsetPx + smoothedDepthFocusOffsetPx +
                smoothedFeatureOffsetPx,
            radiusPullbackMeters: smoothedRadiusPullbackMeters,
            effectiveRadiusMeters: snapshot.projectionRadiusMeters +
                smoothedRadiusPullbackMeters
        )
    }

    private func currentViewportCenter(
        snapshot: RenderControlSnapshot
    ) -> SIMD2<Float> {
        guard hasLiveViewportCenter else {
            return SIMD2<Float>(
                snapshot.viewportCenterX,
                snapshot.viewportCenterY
            )
        }
        return liveViewportCenter
    }

    static func centerNearness(
        snapshot: RenderControlSnapshot,
        playbackTimeS: Double
    ) -> Float? {
        guard snapshot.dynamicDepthEnabled || snapshot.nearPullbackEnabled,
              let depthTrack = snapshot.depthTrack,
              !depthTrack.isEmpty else {
            return nil
        }
        return depthTrack.relativeNearness(
            at: playbackTimeS,
            centerX: snapshot.viewportCenterX,
            centerY: snapshot.viewportCenterY
        )
    }

    static func focusNearness(
        snapshot: RenderControlSnapshot,
        playbackTimeS: Double
    ) -> Float? {
        guard snapshot.depthFocusEnabled || snapshot.nearPullbackEnabled,
              let depthTrack = snapshot.depthTrack,
              !depthTrack.isEmpty else {
            return nil
        }
        return depthTrack.focusNearness(
            at: playbackTimeS,
            centerX: snapshot.viewportCenterX,
            centerY: snapshot.viewportCenterY,
            radius: 2,
            percentile: snapshot.disparityNearPercentile
        )
    }

    private func updateFeatureAlignmentTarget(
        snapshot: RenderControlSnapshot,
        now: TimeInterval
    ) {
        guard snapshot.featureAlignEnabled || snapshot.depthFocusEnabled else {
            targetFeatureOffsetPx = 0.0
            featureConfidence = 0.0
            featureOffsetHistory.removeAll()
            observedFeatureDisparityPx = 0.0
            return
        }
        guard now - lastFeatureAlignmentUpdateTimeS >= 0.05 else {
            return
        }
        lastFeatureAlignmentUpdateTimeS = now
        guard let pixelBuffer = videoProvider?.currentPixelBuffer,
              let estimate = featureAlignmentEstimator.estimate(
                  pixelBuffer: pixelBuffer,
                  snapshot: snapshot
              ) else {
            decayFeatureConfidence()
            if now - lastReliableFeatureAlignmentTimeS > 1.2 {
                targetFeatureOffsetPx *= 0.96
            }
            return
        }
        featureConfidence += (estimate.confidence - featureConfidence) * 0.25
        guard estimate.confidence >= 0.18 else {
            return
        }

        lastReliableFeatureAlignmentTimeS = now
        featureOffsetHistory.append(estimate.offsetPx)
        if featureOffsetHistory.count > 5 {
            featureOffsetHistory.removeFirst(featureOffsetHistory.count - 5)
        }

        observedFeatureDisparityPx = Self.median(featureOffsetHistory)
        let candidate = snapshot.featureAlignEnabled ?
            observedFeatureDisparityPx * snapshot.featureAlignGain : 0.0
        if abs(candidate - targetFeatureOffsetPx) >= 0.35 {
            targetFeatureOffsetPx = candidate
        }
    }

    private func updateDisparityControllerTarget(
        snapshot: RenderControlSnapshot,
        nearness: Float?
    ) {
        guard let nearness else {
            focusNearnessSignal = nil
            focusDisparityPx = 0.0
            predictedDisparityPx = 0.0
            depthFocusTargetDisparityPx = 0.0
            residualDisparityPx = 0.0
            targetDepthFocusOffsetPx *= 0.96
            return
        }

        focusNearnessSignal = nearness
        updateDisparityCalibration(nearness: nearness, snapshot: snapshot)
        let prediction = disparityCalibration.predict(nearness)
        predictedDisparityPx = prediction ?? observedFeatureDisparityPx

        let predictionWeight = prediction == nil ? 0.0 :
            snapshot.disparityDepthBlend * disparityCalibration.confidence
        let observationWeight = featureConfidence >= 0.18 ?
            1.0 - predictionWeight : 0.0
        let totalWeight = predictionWeight + observationWeight
        let focusDisparityPx: Float
        if totalWeight > 0.0 {
            focusDisparityPx = (
                observedFeatureDisparityPx * observationWeight +
                predictedDisparityPx * predictionWeight
            ) / totalWeight
        } else {
            focusDisparityPx = 0.0
        }
        self.focusDisparityPx = focusDisparityPx

        let retained = focusDisparityPx * snapshot.disparityRetention
        let comfortLimitPx = Self.comfortLimitPx(snapshot: snapshot)
        let targetPx = min(comfortLimitPx, max(-comfortLimitPx, retained))
        depthFocusTargetDisparityPx = targetPx
        residualDisparityPx = focusDisparityPx - smoothedDepthFocusOffsetPx
        guard snapshot.depthFocusEnabled else {
            targetDepthFocusOffsetPx = 0.0
            return
        }
        guard totalWeight > 0.0 else {
            targetDepthFocusOffsetPx *= 0.98
            return
        }

        targetDepthFocusOffsetPx = (
            focusDisparityPx - targetPx
        ) * snapshot.depthFocusStrength
    }

    private func updateDisparityCalibration(
        nearness: Float,
        snapshot: RenderControlSnapshot
    ) {
        guard snapshot.depthFocusEnabled,
              featureConfidence >= 0.35 else {
            return
        }
        disparityCalibration.add(
            x: nearness,
            y: observedFeatureDisparityPx,
            weight: featureConfidence
        )
    }

    private func smoothDepthFocusOffset(delta: TimeInterval) {
        let alpha = Float(1.0 - exp(-delta / 0.6))
        let wanted = smoothedDepthFocusOffsetPx +
            (targetDepthFocusOffsetPx - smoothedDepthFocusOffsetPx) * alpha
        let maxStep = Float(delta) * 90.0
        let step = min(
            maxStep,
            max(-maxStep, wanted - smoothedDepthFocusOffsetPx)
        )
        smoothedDepthFocusOffsetPx += step
        if abs(smoothedDepthFocusOffsetPx) < 0.03,
           abs(targetDepthFocusOffsetPx) < 0.03 {
            smoothedDepthFocusOffsetPx = 0.0
        }
    }

    private func smoothFeatureOffset(delta: TimeInterval) {
        let alpha = Float(1.0 - exp(-delta / 0.65))
        let wanted = smoothedFeatureOffsetPx +
            (targetFeatureOffsetPx - smoothedFeatureOffsetPx) * alpha
        let maxStep = Float(delta) * 120.0
        let step = min(
            maxStep,
            max(-maxStep, wanted - smoothedFeatureOffsetPx)
        )
        smoothedFeatureOffsetPx += step
        if abs(smoothedFeatureOffsetPx) < 0.03,
           abs(targetFeatureOffsetPx) < 0.03 {
            smoothedFeatureOffsetPx = 0.0
        }
    }

    private func decayFeatureConfidence() {
        featureConfidence *= 0.92
        if featureConfidence < 0.01 {
            featureConfidence = 0.0
        }
    }

    static func median(_ values: [Float]) -> Float {
        guard !values.isEmpty else {
            return 0.0
        }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) * 0.5
        }
        return sorted[middle]
    }

    static func comfortLimitPx(snapshot: RenderControlSnapshot) -> Float {
        let degrees = max(0.1, snapshot.disparityComfortDeg)
        return snapshot.eyeWidth * degrees / 180.0
    }

    static func nearPullbackMeters(
        nearness: Float,
        snapshot: RenderControlSnapshot
    ) -> Float {
        guard snapshot.nearPullbackEnabled,
              snapshot.nearPullbackMaxMeters > 0.0 else {
            return 0.0
        }
        let denominator = max(0.01, 1.0 - snapshot.nearPullbackStart)
        let linear = (nearness - snapshot.nearPullbackStart) / denominator
        let clamped = min(1.0, max(0.0, linear))
        let eased = clamped * clamped * (3.0 - 2.0 * clamped)
        return eased * snapshot.nearPullbackMaxMeters
    }

    private func updatePlaybackTelemetry(
        snapshot: RenderControlSnapshot,
        telemetry: DynamicOffsetTelemetry
    ) {
        let now = CACurrentMediaTime()
        guard now - lastTelemetryUpdateTimeS >= 0.15 else {
            return
        }
        lastTelemetryUpdateTimeS = now
        let hudText = Self.hudText(snapshot: snapshot, telemetry: telemetry)
        hudTextureProvider.update(text: hudText)

        Task { @MainActor in
            appModel.updatePlaybackTelemetry(
                timeS: telemetry.playbackTimeS,
                durationS: telemetry.durationS,
                viewportCenterX: telemetry.viewportCenterX,
                viewportCenterY: telemetry.viewportCenterY,
                centerNearness: telemetry.centerNearness,
                depthFocusTargetPx: telemetry.depthFocusTargetPx,
                depthFocusOffsetPx: telemetry.depthFocusOffsetPx,
                observedDisparityPx: telemetry.observedDisparityPx,
                predictedDisparityPx: telemetry.predictedDisparityPx,
                residualDisparityPx: telemetry.residualDisparityPx,
                disparityCalibrationSlope: telemetry.calibrationSlope,
                disparityCalibrationBias: telemetry.calibrationBias,
                dynamicOffsetPx: telemetry.dynamicOffsetPx,
                featureOffsetPx: telemetry.featureOffsetPx,
                featureConfidence: telemetry.featureConfidence,
                effectiveOffsetPx: telemetry.effectiveOffsetPx,
                radiusPullbackMeters: telemetry.radiusPullbackMeters,
                effectiveRadiusMeters: telemetry.effectiveRadiusMeters
            )
        }
    }

    static func hudText(
        snapshot: RenderControlSnapshot,
        telemetry: DynamicOffsetTelemetry
    ) -> String {
        let depth = telemetry.centerNearness.map {
            String(format: "%.3f", $0)
        } ?? "none"
        return String(
            format: (
                "EROS | %@ %@/%@ | n %@ uv %.2f,%.2f\n" +
                "off %.1f=t%.1f+d%.1f+dc%.1f+f%.1f | " +
                "obs %.1f pred %.1f tgt %.1f res %.1f"
            ),
            snapshot.playbackPaused ? "PAUSE" : "PLAY",
            Self.formatTime(telemetry.playbackTimeS),
            Self.formatTime(telemetry.durationS),
            depth,
            telemetry.viewportCenterX,
            telemetry.viewportCenterY,
            telemetry.effectiveOffsetPx,
            snapshot.offsetPx,
            telemetry.dynamicOffsetPx,
            telemetry.depthFocusOffsetPx,
            telemetry.featureOffsetPx,
            telemetry.observedDisparityPx,
            telemetry.predictedDisparityPx,
            telemetry.depthFocusTargetPx,
            telemetry.residualDisparityPx
        )
    }

    static func formatTime(_ timeS: Double) -> String {
        guard timeS.isFinite, timeS > 0.0 else {
            return "00:00"
        }
        let totalSeconds = Int(timeS.rounded())
        return String(
            format: "%02d:%02d",
            totalSeconds / 60,
            totalSeconds % 60
        )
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
        applySeek(snapshot)
        applyPlaybackState(snapshot)
        updateVideoTexture()
        let telemetry = updateUniforms(snapshot)
        updatePlaybackTelemetry(snapshot: snapshot, telemetry: telemetry)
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
        updateLiveViewportCenter(
            anchorTransform: drawable.deviceAnchor?.originFromAnchorTransform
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
            hudTextureProvider.texture,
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
        renderHUD(
            encoder: encoder,
            drawable: drawable,
            drawableTarget: drawableTarget
        )
        encoder.endEncoding()

        drawable.encodePresent(commandBuffer: commandBuffer)
    }

    private func updateLiveViewportCenter(anchorTransform: float4x4?) {
        guard let anchorTransform else {
            return
        }
        let forward = -simd_normalize(
            SIMD3<Float>(
                anchorTransform.columns.2.x,
                anchorTransform.columns.2.y,
                anchorTransform.columns.2.z
            )
        )
        guard forward.x.isFinite,
              forward.y.isFinite,
              forward.z.isFinite else {
            return
        }
        let yaw = atan2(forward.x, -forward.z)
        let pitch = asin(min(1.0, max(-1.0, forward.y)))
        liveViewportCenter = SIMD2<Float>(
            min(1.0, max(0.0, yaw / Float.pi + 0.5)),
            min(1.0, max(0.0, 0.5 - pitch / Float.pi))
        )
        hasLiveViewportCenter = true
    }

    private func renderHUD(
        encoder: MTLRenderCommandEncoder,
        drawable: LayerRenderer.Drawable,
        drawableTarget: DrawableTarget
    ) {
        let hudOffset = updateHUDVertices(drawable: drawable)
        encoder.setRenderPipelineState(hudPipelineState)
        encoder.setDepthStencilState(nil)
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
            hudVertexBuffer,
            offset: hudOffset,
            index: hudVertexBufferIndex
        )
        encoder.setVertexBuffer(
            drawableTarget.viewProjectionBuffer,
            offset: drawableTarget.viewProjectionBufferOffset,
            index: BufferIndex.viewProjection.rawValue
        )
        encoder.setFragmentTexture(
            hudTextureProvider.texture,
            index: hudTextureIndex
        )
        encoder.drawPrimitives(
            type: .triangle,
            vertexStart: 0,
            vertexCount: hudVertexCount
        )
    }

    private func updateHUDVertices(
        drawable: LayerRenderer.Drawable
    ) -> Int {
        let anchorTransform =
            drawable.deviceAnchor?.originFromAnchorTransform ??
            matrix_identity_float4x4
        let origin = SIMD3<Float>(
            anchorTransform.columns.3.x,
            anchorTransform.columns.3.y,
            anchorTransform.columns.3.z
        )
        let right = simd_normalize(
            SIMD3<Float>(
                anchorTransform.columns.0.x,
                anchorTransform.columns.0.y,
                anchorTransform.columns.0.z
            )
        )
        let up = simd_normalize(
            SIMD3<Float>(
                anchorTransform.columns.1.x,
                anchorTransform.columns.1.y,
                anchorTransform.columns.1.z
            )
        )
        let forward = -simd_normalize(
            SIMD3<Float>(
                anchorTransform.columns.2.x,
                anchorTransform.columns.2.y,
                anchorTransform.columns.2.z
            )
        )

        let center = origin + forward * 2.8 + up * 0.32
        let halfWidth: Float = 1.45
        let halfHeight: Float = 0.2
        let topLeft = center - right * halfWidth + up * halfHeight
        let bottomLeft = center - right * halfWidth - up * halfHeight
        let bottomRight = center + right * halfWidth - up * halfHeight
        let topRight = center + right * halfWidth + up * halfHeight

        let vertices = [
            HUDVertex(position: topLeft, texCoord: [0.0, 1.0]),
            HUDVertex(position: bottomLeft, texCoord: [0.0, 0.0]),
            HUDVertex(position: bottomRight, texCoord: [1.0, 0.0]),
            HUDVertex(position: topLeft, texCoord: [0.0, 1.0]),
            HUDVertex(position: bottomRight, texCoord: [1.0, 0.0]),
            HUDVertex(position: topRight, texCoord: [1.0, 1.0]),
        ]
        let byteCount = MemoryLayout<HUDVertex>.stride * vertices.count
        let offset = byteCount * uniformBufferIndex
        vertices.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else {
                return
            }
            hudVertexBuffer.contents()
                .advanced(by: offset)
                .copyMemory(from: baseAddress, byteCount: byteCount)
        }
        return offset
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
    private(set) var currentPixelBuffer: CVPixelBuffer?
    private var lastItemTimeS: Double = 0.0
    private var playbackPaused = false

    var currentTimeSeconds: Double {
        let playerTime = player.currentTime().seconds
        if playerTime.isFinite {
            return playerTime
        }
        return lastItemTimeS
    }

    var durationSeconds: Double {
        guard let item = player.currentItem,
              item.duration.isNumeric,
              item.duration.seconds.isFinite else {
            return 0.0
        }
        return item.duration.seconds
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

    func setPaused(_ paused: Bool) {
        guard playbackPaused != paused else {
            return
        }
        playbackPaused = paused
        if paused {
            player.pause()
        } else {
            player.play()
        }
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

        currentPixelBuffer = pixelBuffer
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

    func seek(to timeS: Double, paused: Bool) {
        let seekTime = CMTime(seconds: max(0.0, timeS), preferredTimescale: 600)
        lastItemTimeS = timeS
        player.seek(
            to: seekTime,
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        playbackPaused = paused
        if paused {
            player.pause()
        } else {
            player.play()
        }
    }

    private func restartIfNeeded() {
        guard !playbackPaused else {
            return
        }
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

struct FeatureAlignmentEstimate {
    let offsetPx: Float
    let confidence: Float
}

struct DisparityCalibration {
    private(set) var weight: Float = 0.0
    private(set) var sumX: Float = 0.0
    private(set) var sumY: Float = 0.0
    private(set) var sumXX: Float = 0.0
    private(set) var sumXY: Float = 0.0

    var coefficients: (slope: Float, bias: Float) {
        guard weight >= 3.0 else {
            return (0.0, 0.0)
        }
        let meanX = sumX / weight
        let meanY = sumY / weight
        let variance = sumXX - sumX * meanX
        guard abs(variance) > 1e-4 else {
            return (0.0, meanY)
        }
        let covariance = sumXY - sumX * meanY
        let slope = covariance / variance
        let bias = meanY - slope * meanX
        return (slope, bias)
    }

    var confidence: Float {
        min(1.0, max(0.0, weight / 18.0))
    }

    mutating func add(x: Float, y: Float, weight sampleWeight: Float) {
        let w = min(1.0, max(0.0, sampleWeight))
        guard w > 0.0, x.isFinite, y.isFinite else {
            return
        }
        let decay: Float = 0.995
        weight *= decay
        sumX *= decay
        sumY *= decay
        sumXX *= decay
        sumXY *= decay

        weight += w
        sumX += x * w
        sumY += y * w
        sumXX += x * x * w
        sumXY += x * y * w
    }

    func predict(_ x: Float) -> Float? {
        guard weight >= 3.0, confidence > 0.05, x.isFinite else {
            return nil
        }
        let coefficients = coefficients
        return coefficients.slope * x + coefficients.bias
    }

    mutating func reset() {
        weight = 0.0
        sumX = 0.0
        sumY = 0.0
        sumXX = 0.0
        sumXY = 0.0
    }
}

final class FeatureAlignmentEstimator {
    private let sampleColumns = 28
    private let sampleRows = 20
    private let windowWidthPx = 360
    private let windowHeightPx = 240

    func estimate(
        pixelBuffer: CVPixelBuffer,
        snapshot: RenderControlSnapshot
    ) -> FeatureAlignmentEstimate? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
        }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let halfWidth = width / 2
        guard halfWidth > windowWidthPx,
              height > windowHeightPx else {
            return nil
        }

        let centerX = Int(snapshot.viewportCenterX * Float(halfWidth))
        let centerY = Int(snapshot.viewportCenterY * Float(height))
        let maxShift = min(Int(snapshot.featureAlignSearchPx), halfWidth / 4)
        let pixels = baseAddress.assumingMemoryBound(to: UInt8.self)
        let context = MatchingContext(
            pixels: pixels,
            bytesPerRow: bytesPerRow,
            halfWidth: halfWidth,
            height: height,
            centerX: min(halfWidth - 1, max(0, centerX)),
            centerY: min(height - 1, max(0, centerY))
        )

        guard let coarse = bestShift(
            context: context,
            lowerBound: -maxShift,
            upperBound: maxShift,
            step: 4
        ) else {
            return nil
        }
        let fineLower = max(-maxShift, coarse.shift - 5)
        let fineUpper = min(maxShift, coarse.shift + 5)
        guard let fine = bestShift(
            context: context,
            lowerBound: fineLower,
            upperBound: fineUpper,
            step: 1
        ) else {
            return nil
        }

        let edgePenalty = abs(fine.shift) >= maxShift - 2 ? 0.5 : 1.0
        let confidence = min(
            1.0,
            max(0.0, ((fine.score - 0.25) / 0.55) * edgePenalty)
        )
        guard confidence > 0.05 else {
            return nil
        }
        let offsetPx = subpixelShift(
            context: context,
            shift: fine.shift,
            score: fine.score,
            lowerBound: -maxShift,
            upperBound: maxShift
        )
        return FeatureAlignmentEstimate(
            offsetPx: Float(offsetPx),
            confidence: Float(confidence)
        )
    }

    private struct MatchingContext {
        let pixels: UnsafePointer<UInt8>
        let bytesPerRow: Int
        let halfWidth: Int
        let height: Int
        let centerX: Int
        let centerY: Int
    }

    private func bestShift(
        context: MatchingContext,
        lowerBound: Int,
        upperBound: Int,
        step: Int
    ) -> (shift: Int, score: Double)? {
        var bestShift = 0
        var bestScore = -Double.infinity
        var shift = lowerBound
        while shift <= upperBound {
            let score = scoreShift(context: context, shift: shift)
            if score > bestScore {
                bestScore = score
                bestShift = shift
            }
            shift += step
        }
        guard bestScore.isFinite else {
            return nil
        }
        return (bestShift, bestScore)
    }

    private func subpixelShift(
        context: MatchingContext,
        shift: Int,
        score: Double,
        lowerBound: Int,
        upperBound: Int
    ) -> Double {
        guard shift > lowerBound,
              shift < upperBound else {
            return Double(shift)
        }
        let leftScore = scoreShift(context: context, shift: shift - 1)
        let rightScore = scoreShift(context: context, shift: shift + 1)
        guard leftScore.isFinite,
              rightScore.isFinite else {
            return Double(shift)
        }

        let denominator = leftScore - 2.0 * score + rightScore
        guard abs(denominator) > 1e-6 else {
            return Double(shift)
        }
        let offset = 0.5 * (leftScore - rightScore) / denominator
        guard offset.isFinite else {
            return Double(shift)
        }
        return Double(shift) + min(0.5, max(-0.5, offset))
    }

    private func scoreShift(
        context: MatchingContext,
        shift: Int
    ) -> Double {
        let valueCount = sampleColumns * sampleRows * 3
        var leftValues = [Double]()
        var rightValues = [Double]()
        leftValues.reserveCapacity(valueCount)
        rightValues.reserveCapacity(valueCount)

        for row in 0..<sampleRows {
            let y = sampleCoordinate(
                center: context.centerY,
                size: windowHeightPx,
                index: row,
                count: sampleRows,
                limit: context.height
            )
            for column in 0..<sampleColumns {
                let eyeX = sampleCoordinate(
                    center: context.centerX,
                    size: windowWidthPx,
                    index: column,
                    count: sampleColumns,
                    limit: context.halfWidth
                )
                let rightEyeX = eyeX + shift
                guard rightEyeX >= 0, rightEyeX < context.halfWidth else {
                    return -Double.infinity
                }
                appendFeature(
                    context: context,
                    x: eyeX,
                    y: y,
                    values: &leftValues
                )
                appendFeature(
                    context: context,
                    x: context.halfWidth + rightEyeX,
                    y: y,
                    values: &rightValues
                )
            }
        }
        return normalizedCorrelation(leftValues, rightValues)
    }

    private func sampleCoordinate(
        center: Int,
        size: Int,
        index: Int,
        count: Int,
        limit: Int
    ) -> Int {
        let start = center - size / 2
        let offset = (index * max(1, size - 1)) / max(1, count - 1)
        return min(limit - 1, max(0, start + offset))
    }

    private func appendFeature(
        context: MatchingContext,
        x: Int,
        y: Int,
        values: inout [Double]
    ) {
        let center = gray(context: context, x: x, y: y)
        let left = gray(context: context, x: max(0, x - 1), y: y)
        let rightLimit = context.halfWidth * 2 - 1
        let right = gray(context: context, x: min(rightLimit, x + 1), y: y)
        let up = gray(context: context, x: x, y: max(0, y - 1))
        let down = gray(
            context: context,
            x: x,
            y: min(context.height - 1, y + 1)
        )
        values.append(center)
        values.append((right - left) * 1.5)
        values.append((down - up) * 1.5)
    }

    private func gray(
        context: MatchingContext,
        x: Int,
        y: Int
    ) -> Double {
        let offset = y * context.bytesPerRow + x * 4
        let blue = Double(context.pixels[offset])
        let green = Double(context.pixels[offset + 1])
        let red = Double(context.pixels[offset + 2])
        return red * 0.299 + green * 0.587 + blue * 0.114
    }

    private func normalizedCorrelation(
        _ leftValues: [Double],
        _ rightValues: [Double]
    ) -> Double {
        guard leftValues.count == rightValues.count,
              !leftValues.isEmpty else {
            return -Double.infinity
        }
        let count = Double(leftValues.count)
        let leftMean = leftValues.reduce(0.0, +) / count
        let rightMean = rightValues.reduce(0.0, +) / count
        var covariance = 0.0
        var leftVariance = 0.0
        var rightVariance = 0.0
        for index in leftValues.indices {
            let left = leftValues[index] - leftMean
            let right = rightValues[index] - rightMean
            covariance += left * right
            leftVariance += left * left
            rightVariance += right * right
        }
        let denominator = sqrt(leftVariance * rightVariance)
        guard denominator > 1.0 else {
            return -Double.infinity
        }
        return covariance / denominator
    }
}

final class HUDTextureProvider {
    let width = 1536
    let height = 256
    let texture: MTLTexture
    private var lastText = ""

    init(device: MTLDevice) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        texture = device.makeTexture(descriptor: descriptor)!
        texture.label = "ErosHUDTexture"
        let initialText =
            "EROS | PLAY 00:00/00:00 | n none uv 0.50,0.50\n" +
            "off 0.0=t0.0+d0.0+dc0.0+f0.0 | " +
            "obs 0.0 pred 0.0 tgt 0.0 res 0.0"
        update(text: initialText)
    }

    func update(text: String) {
        guard text != lastText else {
            return
        }
        lastText = text

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bytesPerRow = width * 4
        pixels.withUnsafeMutableBytes { rawBuffer in
            guard let context = CGContext(
                data: rawBuffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                    CGBitmapInfo.byteOrder32Big.rawValue
            ) else {
                return
            }

            context.translateBy(x: 0.0, y: CGFloat(height))
            context.scaleBy(x: 1.0, y: -1.0)
            let background = CGRect(
                x: 0.0,
                y: 0.0,
                width: CGFloat(width),
                height: CGFloat(height)
            )
            context.setFillColor(
                CGColor(red: 0.02, green: 0.025, blue: 0.035, alpha: 0.62)
            )
            context.addPath(
                CGPath(
                    roundedRect: background,
                    cornerWidth: 24.0,
                    cornerHeight: 24.0,
                    transform: nil
                )
            )
            context.fillPath()
            context.setFillColor(
                CGColor(red: 0.25, green: 0.82, blue: 1.0, alpha: 0.85)
            )
            context.fill(
                CGRect(
                    x: 0.0,
                    y: 0.0,
                    width: CGFloat(width),
                    height: 10.0
                )
            )

            let font = CTFontCreateWithName("Menlo" as CFString, 34.0, nil)
            let color = CGColor(
                red: 0.94,
                green: 0.98,
                blue: 1.0,
                alpha: 1.0
            )
            let attributes: [NSAttributedString.Key: Any] = [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key:
                    color,
            ]
            context.textMatrix = .identity
            let lines = text.components(separatedBy: "\n").prefix(2)
            for (index, lineText) in lines.enumerated() {
                let line = CTLineCreateWithAttributedString(
                    NSAttributedString(string: lineText, attributes: attributes)
                )
                context.textPosition = CGPoint(
                    x: 36.0,
                    y: index == 0 ? 150.0 : 86.0
                )
                CTLineDraw(line, context)
            }
        }

        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: pixels,
            bytesPerRow: bytesPerRow
        )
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
