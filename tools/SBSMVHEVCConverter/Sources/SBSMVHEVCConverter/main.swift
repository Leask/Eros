import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

enum ConverterError: Error, CustomStringConvertible {
    case missingInput
    case missingValue(String)
    case invalidArgument(String)
    case noVideoTrack
    case unsupportedFrameSize(CGSize, StereoLayout)
    case cannotAddReaderOutput
    case cannotStartReader(String)
    case cannotAddWriterInput
    case cannotStartWriter(String)
    case missingPixelBufferPool
    case cannotCreatePixelBuffer(OSStatus)
    case missingImageBuffer
    case unsupportedPixelFormat(OSType)
    case appendFailed(String)
    case writerFailed(String)

    var description: String {
        switch self {
        case .missingInput:
            return "missing input video path"
        case .missingValue(let flag):
            return "missing value for \(flag)"
        case .invalidArgument(let message):
            return message
        case .noVideoTrack:
            return "input asset has no visual track"
        case .unsupportedFrameSize(let size, let layout):
            return "input frame size \(size) is not valid for \(layout.rawValue)"
        case .cannotAddReaderOutput:
            return "cannot add AVAssetReaderTrackOutput"
        case .cannotStartReader(let message):
            return "cannot start AVAssetReader: \(message)"
        case .cannotAddWriterInput:
            return "cannot add AVAssetWriterInput"
        case .cannotStartWriter(let message):
            return "cannot start AVAssetWriter: \(message)"
        case .missingPixelBufferPool:
            return "writer adaptor did not create a pixel buffer pool"
        case .cannotCreatePixelBuffer(let status):
            return "cannot create pixel buffer from pool: \(status)"
        case .missingImageBuffer:
            return "sample buffer has no image buffer"
        case .unsupportedPixelFormat(let format):
            return "unsupported pixel format: \(format)"
        case .appendFailed(let message):
            return "cannot append multiview frame: \(message)"
        case .writerFailed(let message):
            return "writer failed: \(message)"
        }
    }
}

enum StereoLayout: String {
    case sbs
    case tb
    case ou

    var normalized: StereoLayout {
        self == .ou ? .tb : self
    }
}

enum StereoEye {
    case left
    case right
}

struct SpatialMetadata {
    var baselineMillimeters: Double
    var horizontalFOVDegrees: Double
    var disparityAdjustment: Double
}

struct ConverterOptions {
    var inputURL: URL
    var outputURL: URL
    var layout: StereoLayout
    var startSeconds: Double
    var durationSeconds: Double?
    var spatialMetadata: SpatialMetadata?
}

struct EyeFrame {
    var width: Int
    var height: Int
}

@main
struct SBSMVHEVCConverter {
    static func main() async {
        do {
            let options = try parseOptions(Array(CommandLine.arguments.dropFirst()))
            let converter = Converter(options: options)
            let frames = try await converter.run()
            print("wrote \(frames) multiview frames to \(options.outputURL.path)")
        } catch {
            fputs("error: \(error)\n\n\(usage())\n", stderr)
            Foundation.exit(1)
        }
    }
}

final class Converter {
    private let options: ConverterOptions

    init(options: ConverterOptions) {
        self.options = options
    }

    func run() async throws -> Int {
        let asset = AVURLAsset(url: options.inputURL)
        let track = try await loadVideoTrack(from: asset)
        let sideBySideFrameSize = try await track.load(.naturalSize)
        let eyeFrame = try makeEyeFrame(
            from: sideBySideFrameSize,
            layout: options.layout.normalized
        )

        if FileManager.default.fileExists(atPath: options.outputURL.path) {
            try FileManager.default.removeItem(at: options.outputURL)
        }

        let reader = try makeReader(asset: asset, track: track)
        let trackOutput = reader.outputs.compactMap {
            $0 as? AVAssetReaderTrackOutput
        }.first!

        let writer = try makeWriter(eyeFrame: eyeFrame)
        let writerInput = writer.inputs.first!
        let adaptor = AVAssetWriterInputTaggedPixelBufferGroupAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: pixelBufferAttributes(eyeFrame: eyeFrame)
        )

        guard writer.startWriting() else {
            throw ConverterError.cannotStartWriter(writer.errorText)
        }
        writer.startSession(atSourceTime: .zero)

        guard let pool = adaptor.pixelBufferPool else {
            throw ConverterError.missingPixelBufferPool
        }

        let readStart = reader.timeRange.start
        var frameCount = 0

        while reader.status == .reading {
            if !writerInput.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 2_000_000)
                continue
            }

            guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else {
                break
            }

            try autoreleasepool {
                try append(
                    sampleBuffer: sampleBuffer,
                    readStart: readStart,
                    pool: pool,
                    adaptor: adaptor,
                    eyeFrame: eyeFrame
                )
            }

            frameCount += 1
            if frameCount % 30 == 0 {
                print("processed \(frameCount) frames")
            }
        }

        if reader.status == .failed {
            throw ConverterError.cannotStartReader(reader.errorText)
        }

        writerInput.markAsFinished()
        await writer.finishWriting()

        if writer.status == .failed {
            throw ConverterError.writerFailed(writer.errorText)
        }

        return frameCount
    }

    private func loadVideoTrack(from asset: AVURLAsset) async throws -> AVAssetTrack {
        guard let track = try await asset.loadTracks(
            withMediaCharacteristic: .visual
        ).first else {
            throw ConverterError.noVideoTrack
        }
        return track
    }

    private func makeReader(
        asset: AVURLAsset,
        track: AVAssetTrack
    ) throws -> AVAssetReader {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = makeTimeRange()

        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: outputSettings
        )
        output.alwaysCopiesSampleData = false

        guard reader.canAdd(output) else {
            throw ConverterError.cannotAddReaderOutput
        }
        reader.add(output)

        guard reader.startReading() else {
            throw ConverterError.cannotStartReader(reader.errorText)
        }
        return reader
    }

    private func makeWriter(eyeFrame: EyeFrame) throws -> AVAssetWriter {
        let writer = try AVAssetWriter(outputURL: options.outputURL, fileType: .mov)
        var compressionProperties = multiviewCompressionProperties()

        if let metadata = options.spatialMetadata {
            addSpatialMetadata(metadata, to: &compressionProperties)
        }

        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: eyeFrame.width,
            AVVideoHeightKey: eyeFrame.height,
            AVVideoCompressionPropertiesKey: compressionProperties,
        ]

        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: outputSettings
        )
        input.expectsMediaDataInRealTime = false

        guard writer.canAdd(input) else {
            throw ConverterError.cannotAddWriterInput
        }
        writer.add(input)
        return writer
    }

    private func append(
        sampleBuffer: CMSampleBuffer,
        readStart: CMTime,
        pool: CVPixelBufferPool,
        adaptor: AVAssetWriterInputTaggedPixelBufferGroupAdaptor,
        eyeFrame: EyeFrame
    ) throws {
        guard let source = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            throw ConverterError.missingImageBuffer
        }

        let leftBuffer = try makePixelBuffer(from: pool)
        let rightBuffer = try makePixelBuffer(from: pool)

        try copyEye(
            .left,
            from: source,
            to: leftBuffer,
            eyeFrame: eyeFrame,
            layout: options.layout.normalized
        )
        try copyEye(
            .right,
            from: source,
            to: rightBuffer,
            eyeFrame: eyeFrame,
            layout: options.layout.normalized
        )

        let left = CMTaggedBuffer(
            tags: [.videoLayerID(0), .stereoView(.leftEye)],
            pixelBuffer: leftBuffer
        )
        let right = CMTaggedBuffer(
            tags: [.videoLayerID(1), .stereoView(.rightEye)],
            pixelBuffer: rightBuffer
        )

        let presentationTime = CMTimeSubtract(
            CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            readStart
        )

        if !adaptor.appendTaggedBuffers(
            [left, right],
            withPresentationTime: presentationTime
        ) {
            throw ConverterError.appendFailed(
                "writer input was not able to accept the tagged buffers"
            )
        }
    }

    private func makeTimeRange() -> CMTimeRange {
        let start = CMTime(seconds: options.startSeconds, preferredTimescale: 600)
        guard let durationSeconds = options.durationSeconds else {
            return CMTimeRange(start: start, duration: .positiveInfinity)
        }
        let duration = CMTime(seconds: durationSeconds, preferredTimescale: 600)
        return CMTimeRange(start: start, duration: duration)
    }
}

private func parseOptions(_ arguments: [String]) throws -> ConverterOptions {
    var inputPath: String?
    var outputPath: String?
    var layout = StereoLayout.sbs
    var startSeconds = 0.0
    var durationSeconds: Double?
    var spatial = false
    var baseline = 64.0
    var horizontalFOV = 80.0
    var disparityAdjustment = 0.0
    var index = 0

    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "-h", "--help":
            print(usage())
            Foundation.exit(0)
        case "--output", "-o":
            outputPath = try value(after: argument, in: arguments, at: &index)
        case "--layout", "-l":
            let rawLayout = try value(after: argument, in: arguments, at: &index)
            guard let parsed = StereoLayout(rawValue: rawLayout) else {
                throw ConverterError.invalidArgument("invalid layout: \(rawLayout)")
            }
            layout = parsed
        case "--start":
            startSeconds = try parseDouble(argument, arguments, &index)
        case "--duration":
            durationSeconds = try parseDouble(argument, arguments, &index)
        case "--spatial", "-s":
            spatial = true
        case "--baseline", "-b":
            baseline = try parseDouble(argument, arguments, &index)
        case "--fov", "-f":
            horizontalFOV = try parseDouble(argument, arguments, &index)
        case "--disparity-adjustment", "--disparityAdjustment", "-d":
            disparityAdjustment = try parseDouble(argument, arguments, &index)
        default:
            if argument.hasPrefix("-") {
                throw ConverterError.invalidArgument("unknown flag: \(argument)")
            }
            if inputPath == nil {
                inputPath = argument
            } else if outputPath == nil {
                outputPath = argument
            } else {
                throw ConverterError.invalidArgument("unexpected argument: \(argument)")
            }
        }
        index += 1
    }

    guard let inputPath else {
        throw ConverterError.missingInput
    }

    let inputURL = URL(fileURLWithPath: inputPath)
    let outputURL = outputPath.map { URL(fileURLWithPath: $0) } ?? defaultOutputURL(
        for: inputURL
    )
    let metadata = spatial ? SpatialMetadata(
        baselineMillimeters: baseline,
        horizontalFOVDegrees: horizontalFOV,
        disparityAdjustment: disparityAdjustment
    ) : nil

    return ConverterOptions(
        inputURL: inputURL,
        outputURL: outputURL,
        layout: layout,
        startSeconds: startSeconds,
        durationSeconds: durationSeconds,
        spatialMetadata: metadata
    )
}

private func value(
    after flag: String,
    in arguments: [String],
    at index: inout Int
) throws -> String {
    let valueIndex = index + 1
    guard valueIndex < arguments.count else {
        throw ConverterError.missingValue(flag)
    }
    index = valueIndex
    return arguments[valueIndex]
}

private func parseDouble(
    _ flag: String,
    _ arguments: [String],
    _ index: inout Int
) throws -> Double {
    let rawValue = try value(after: flag, in: arguments, at: &index)
    guard let value = Double(rawValue) else {
        throw ConverterError.invalidArgument("invalid number for \(flag): \(rawValue)")
    }
    return value
}

private func defaultOutputURL(for inputURL: URL) -> URL {
    let base = inputURL.deletingPathExtension().lastPathComponent
    return inputURL
        .deletingLastPathComponent()
        .appendingPathComponent("\(base)_MVHEVC.mov")
}

private func makeEyeFrame(
    from frameSize: CGSize,
    layout: StereoLayout
) throws -> EyeFrame {
    let width = Int(frameSize.width.rounded())
    let height = Int(frameSize.height.rounded())

    switch layout {
    case .sbs:
        guard width > 0, height > 0, width % 2 == 0 else {
            throw ConverterError.unsupportedFrameSize(frameSize, layout)
        }
        return EyeFrame(width: width / 2, height: height)
    case .tb, .ou:
        guard width > 0, height > 0, height % 2 == 0 else {
            throw ConverterError.unsupportedFrameSize(frameSize, layout)
        }
        return EyeFrame(width: width, height: height / 2)
    }
}

private func multiviewCompressionProperties() -> [String: Any] {
    [
        kVTCompressionPropertyKey_MVHEVCVideoLayerIDs as String: [0, 1],
        kVTCompressionPropertyKey_MVHEVCViewIDs as String: [0, 1],
        kVTCompressionPropertyKey_MVHEVCLeftAndRightViewIDs as String: [0, 1],
        kVTCompressionPropertyKey_HasLeftStereoEyeView as String: true,
        kVTCompressionPropertyKey_HasRightStereoEyeView as String: true,
    ]
}

private func addSpatialMetadata(
    _ metadata: SpatialMetadata,
    to properties: inout [String: Any]
) {
    let baselineMicrometers = UInt32(metadata.baselineMillimeters * 1_000.0)
    let horizontalFOVMillidegrees = UInt32(metadata.horizontalFOVDegrees * 1_000.0)
    let disparity = Int32(metadata.disparityAdjustment * 10_000.0)

    properties[kVTCompressionPropertyKey_ProjectionKind as String] =
        kCMFormatDescriptionProjectionKind_Rectilinear
    properties[kVTCompressionPropertyKey_StereoCameraBaseline as String] =
        baselineMicrometers
    properties[kVTCompressionPropertyKey_HorizontalFieldOfView as String] =
        horizontalFOVMillidegrees
    properties[kVTCompressionPropertyKey_HorizontalDisparityAdjustment as String] =
        disparity
}

private func pixelBufferAttributes(eyeFrame: EyeFrame) -> [String: Any] {
    [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: eyeFrame.width,
        kCVPixelBufferHeightKey as String: eyeFrame.height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
    ]
}

private func makePixelBuffer(from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferPoolCreatePixelBuffer(
        kCFAllocatorDefault,
        pool,
        &pixelBuffer
    )

    guard status == kCVReturnSuccess, let pixelBuffer else {
        throw ConverterError.cannotCreatePixelBuffer(status)
    }
    return pixelBuffer
}

private func copyEye(
    _ eye: StereoEye,
    from source: CVPixelBuffer,
    to destination: CVPixelBuffer,
    eyeFrame: EyeFrame,
    layout: StereoLayout
) throws {
    let sourceFormat = CVPixelBufferGetPixelFormatType(source)
    let destinationFormat = CVPixelBufferGetPixelFormatType(destination)
    guard sourceFormat == kCVPixelFormatType_32BGRA else {
        throw ConverterError.unsupportedPixelFormat(sourceFormat)
    }
    guard destinationFormat == kCVPixelFormatType_32BGRA else {
        throw ConverterError.unsupportedPixelFormat(destinationFormat)
    }

    CVPixelBufferLockBaseAddress(source, .readOnly)
    CVPixelBufferLockBaseAddress(destination, [])
    defer {
        CVPixelBufferUnlockBaseAddress(destination, [])
        CVPixelBufferUnlockBaseAddress(source, .readOnly)
    }

    guard let sourceBase = CVPixelBufferGetBaseAddress(source),
          let destinationBase = CVPixelBufferGetBaseAddress(destination) else {
        throw ConverterError.missingImageBuffer
    }

    let sourceBytes = sourceBase.assumingMemoryBound(to: UInt8.self)
    let destinationBytes = destinationBase.assumingMemoryBound(to: UInt8.self)
    let sourceStride = CVPixelBufferGetBytesPerRow(source)
    let destinationStride = CVPixelBufferGetBytesPerRow(destination)
    let origin = sourceOrigin(for: eye, layout: layout, eyeFrame: eyeFrame)
    let bytesPerPixel = 4
    let rowBytes = eyeFrame.width * bytesPerPixel

    for row in 0..<eyeFrame.height {
        let sourceOffset = (origin.y + row) * sourceStride
            + origin.x * bytesPerPixel
        let destinationOffset = row * destinationStride
        UnsafeMutableRawPointer(destinationBytes.advanced(by: destinationOffset))
            .copyMemory(
                from: UnsafeRawPointer(sourceBytes.advanced(by: sourceOffset)),
                byteCount: rowBytes
            )
    }
}

private func sourceOrigin(
    for eye: StereoEye,
    layout: StereoLayout,
    eyeFrame: EyeFrame
) -> (x: Int, y: Int) {
    switch (layout, eye) {
    case (.sbs, .left):
        return (0, 0)
    case (.sbs, .right):
        return (eyeFrame.width, 0)
    case (.tb, .left), (.ou, .left):
        return (0, 0)
    case (.tb, .right), (.ou, .right):
        return (0, eyeFrame.height)
    }
}

private func usage() -> String {
    """
    Usage:
      sbs-mvhevc-converter <input> [output] [options]

    Options:
      -o, --output <path>              Output .mov path.
      -l, --layout <sbs|tb|ou>         Input stereo packing. Default: sbs.
          --start <seconds>            Start time. Default: 0.
          --duration <seconds>         Optional clip duration.
      -s, --spatial                    Add Apple spatial video metadata.
      -b, --baseline <millimeters>     Stereo camera baseline. Default: 64.
      -f, --fov <degrees>              Horizontal field of view. Default: 80.
      -d, --disparity-adjustment <n>   Normalized global disparity shift.
    """
}

private extension AVAssetReader {
    var errorText: String {
        error?.localizedDescription ?? "unknown reader error"
    }
}

private extension AVAssetWriter {
    var errorText: String {
        error?.localizedDescription ?? "unknown writer error"
    }
}
