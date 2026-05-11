import ARKit
import CompositorServices
import Foundation
import Metal
import MetalKit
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
    let stereoTexture: MTLTexture
    let vertexBuffer: MTLBuffer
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
    var perDrawableTarget = [LayerRenderer.Drawable.Target: DrawableTarget]()

    init(
        _ layerRenderer: LayerRenderer,
        appModel: AppModel,
        renderControl: RenderControl
    ) {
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

        self.vertexBuffer = Self.buildVertexBuffer(device: device)
        self.pipelineState = try! Self.buildRenderPipeline(
            device: device,
            layerRenderer: layerRenderer
        )
        self.depthState = Self.buildDepthStencilState(device: device)
        self.stereoTexture = Self.loadStereoTexture(device: device)

        #if !targetEnvironment(simulator)
        residencySetDesc.initialCapacity = 4
        let residencySet = try! device.makeResidencySet(
            descriptor: residencySetDesc
        )
        residencySet.addAllocations([
            vertexBuffer,
            dynamicUniformBuffer,
            stereoTexture,
        ])
        residencySet.commit()
        self.commandQueueResidencySet = residencySet
        commandQueue.addResidencySet(residencySet)
        #endif

        self.worldTracking = WorldTrackingProvider()
    }

    @MainActor
    static func startRenderLoop(
        _ layerRenderer: LayerRenderer,
        appModel: AppModel,
        renderControl: RenderControl,
        arSession: ARKitSession
    ) {
        Task(executorPreference: RendererTaskExecutor.shared) {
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
            try await arSession.run([worldTracking])
        } catch {
            print("Failed to initialize ARSession: \(error)")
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

    static func buildVertexBuffer(device: MTLDevice) -> MTLBuffer {
        let vertices: [StereoVertex] = [
            StereoVertex(position: SIMD3<Float>(-1.0, 1.0, 0.0),
                         texCoord: SIMD2<Float>(0.0, 0.0)),
            StereoVertex(position: SIMD3<Float>(-1.0, -1.0, 0.0),
                         texCoord: SIMD2<Float>(0.0, 1.0)),
            StereoVertex(position: SIMD3<Float>(1.0, -1.0, 0.0),
                         texCoord: SIMD2<Float>(1.0, 1.0)),
            StereoVertex(position: SIMD3<Float>(-1.0, 1.0, 0.0),
                         texCoord: SIMD2<Float>(0.0, 0.0)),
            StereoVertex(position: SIMD3<Float>(1.0, -1.0, 0.0),
                         texCoord: SIMD2<Float>(1.0, 1.0)),
            StereoVertex(position: SIMD3<Float>(1.0, 1.0, 0.0),
                         texCoord: SIMD2<Float>(1.0, 0.0)),
        ]
        return device.makeBuffer(
            bytes: vertices,
            length: MemoryLayout<StereoVertex>.stride * vertices.count,
            options: [.storageModeShared]
        )!
    }

    static func loadStereoTexture(device: MTLDevice) -> MTLTexture {
        let loader = MTKTextureLoader(device: device)
        let options: [MTKTextureLoader.Option: Any] = [
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue),
            .SRGB: NSNumber(value: false),
        ]

        if let url = Bundle.main.url(
            forResource: "StereoFrame",
            withExtension: "png",
            subdirectory: "PreviewAssets"
        ), let texture = try? loader.newTexture(URL: url, options: options) {
            texture.label = "ErosStereoFrame"
            return texture
        }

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

    private func updateUniforms() {
        let snapshot = renderControl.current()
        let planeHeight = snapshot.planeHeightMeters
        let planeWidth = planeHeight * snapshot.eyeAspect
        let modelMatrix = matrix4x4Translation(
            0.0,
            0.0,
            -snapshot.planeDistanceMeters
        ) * matrix4x4Scale(planeWidth * 0.5, planeHeight * 0.5, 1.0)

        uniforms[0].modelMatrix = modelMatrix
        uniforms[0].rightOffsetUV = snapshot.rightOffsetUV
        uniforms[0].showAdjusted = snapshot.showAdjusted ? 1.0 : 0.0
        uniforms[0]._padding0 = 0.0
        uniforms[0]._padding1 = 0.0
    }

    func renderFrame() {
        guard let frame = layerRenderer.queryNextFrame() else {
            return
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
        updateUniforms()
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
            stereoTexture,
            index: TextureIndex.stereoFrame.rawValue
        )
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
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
