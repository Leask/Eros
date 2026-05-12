import Foundation

struct DepthTrack: Sendable {
    let metadata: DepthTrackMetadata
    let samples: [DepthTrackSample]

    var isEmpty: Bool {
        samples.isEmpty
    }

    func relativeNearness(at timeS: Double, centerX: Float, centerY: Float)
        -> Float?
    {
        guard !samples.isEmpty else {
            return nil
        }
        if samples.count == 1 {
            return samples[0].relativeNearness(centerX: centerX, centerY: centerY)
        }

        if timeS <= samples[0].timeS {
            return samples[0].relativeNearness(centerX: centerX, centerY: centerY)
        }
        if timeS >= samples[samples.count - 1].timeS {
            return samples[samples.count - 1].relativeNearness(
                centerX: centerX,
                centerY: centerY
            )
        }

        var lowerIndex = 0
        var upperIndex = samples.count - 1
        while lowerIndex + 1 < upperIndex {
            let midIndex = (lowerIndex + upperIndex) / 2
            if samples[midIndex].timeS <= timeS {
                lowerIndex = midIndex
            } else {
                upperIndex = midIndex
            }
        }

        let lower = samples[lowerIndex]
        let upper = samples[upperIndex]
        guard let lowerValue = lower.relativeNearness(
            centerX: centerX,
            centerY: centerY
        ), let upperValue = upper.relativeNearness(
            centerX: centerX,
            centerY: centerY
        ) else {
            return nil
        }

        let span = max(0.001, upper.timeS - lower.timeS)
        let fraction = Float((timeS - lower.timeS) / span)
        return lowerValue + (upperValue - lowerValue) * fraction
    }

    static func parse(data: Data) throws -> DepthTrack {
        guard let text = String(data: data, encoding: .utf8) else {
            throw DepthTrackParseError.invalidUTF8
        }

        let decoder = JSONDecoder()
        var metadata: DepthTrackMetadata?
        var samples = [DepthTrackSample]()

        for line in text.split(whereSeparator: \.isNewline) {
            let rowData = Data(line.utf8)
            let rowType = try decoder.decode(DepthTrackRowType.self, from: rowData)
            switch rowType.type {
            case "metadata":
                metadata = try decoder.decode(
                    DepthTrackMetadata.self,
                    from: rowData
                )
            case "depth_sample":
                samples.append(
                    try decoder.decode(DepthTrackSample.self, from: rowData)
                )
            default:
                continue
            }
        }

        guard let metadata else {
            throw DepthTrackParseError.missingMetadata
        }
        guard !samples.isEmpty else {
            throw DepthTrackParseError.missingSamples
        }

        return DepthTrack(
            metadata: metadata,
            samples: samples.sorted { $0.timeS < $1.timeS }
        )
    }
}

struct DepthTrackMetadata: Codable, Sendable {
    let type: String
    let schemaVersion: Int
    let track: String
    let sourceVideo: String
    let layout: String
    let eye: String
    let modelID: String
    let device: String
    let intervalS: Double
    let gridWidth: Int
    let gridHeight: Int
    let centerX: Float
    let centerY: Float
    let centerRadius: Int
    let normalization: String
    let quantization: String
    let relativeNearnessSemantics: String
    let invert: Bool

    enum CodingKeys: String, CodingKey {
        case type
        case schemaVersion = "schema_version"
        case track
        case sourceVideo = "source_video"
        case layout
        case eye
        case modelID = "model_id"
        case device
        case intervalS = "interval_s"
        case gridWidth = "grid_width"
        case gridHeight = "grid_height"
        case centerX = "center_x"
        case centerY = "center_y"
        case centerRadius = "center_radius"
        case normalization
        case quantization
        case relativeNearnessSemantics = "relative_nearness_semantics"
        case invert
    }
}

struct DepthTrackSample: Codable, Sendable {
    let type: String
    let frameIndex: Int
    let timeS: Double
    let gridWidth: Int
    let gridHeight: Int
    let centerMean: Float
    let centerMedian: Float
    let centerP10: Float
    let centerP90: Float
    let relativeNearnessGrid: [Int]

    enum CodingKeys: String, CodingKey {
        case type
        case frameIndex = "frame_index"
        case timeS = "time_s"
        case gridWidth = "grid_width"
        case gridHeight = "grid_height"
        case centerMean = "center_mean"
        case centerMedian = "center_median"
        case centerP10 = "center_p10"
        case centerP90 = "center_p90"
        case relativeNearnessGrid = "relative_nearness_grid"
    }

    func relativeNearness(centerX: Float, centerY: Float) -> Float? {
        guard gridWidth > 0, gridHeight > 0 else {
            return nil
        }
        guard relativeNearnessGrid.count == gridWidth * gridHeight else {
            return nil
        }

        let x = Self.gridCoordinate(centerX, count: gridWidth)
        let y = Self.gridCoordinate(centerY, count: gridHeight)
        let index = y * gridWidth + x
        return Float(relativeNearnessGrid[index]) / 1000.0
    }

    private static func gridCoordinate(_ value: Float, count: Int) -> Int {
        let clamped = min(1.0, max(0.0, value))
        return Int(round(clamped * Float(max(0, count - 1))))
    }
}

private struct DepthTrackRowType: Codable {
    let type: String
}

enum DepthTrackParseError: Error, LocalizedError {
    case invalidUTF8
    case missingMetadata
    case missingSamples

    var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            return "Depth track is not valid UTF-8."
        case .missingMetadata:
            return "Depth track is missing metadata."
        case .missingSamples:
            return "Depth track has no depth samples."
        }
    }
}
