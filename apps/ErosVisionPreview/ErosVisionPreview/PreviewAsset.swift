import Foundation

struct PreviewAsset: Sendable {
    let hasStereoFrame: Bool
    let sourceName: String
    let layout: String
    let timeS: Double
    let offsetPx: Float
    let sourceOffsetPx: Float
    let eyeWidth: Float
    let eyeHeight: Float

    static func load(bundle: Bundle = .main) -> PreviewAsset {
        guard let configURL = bundle.url(
            forResource: "Config",
            withExtension: "json",
            subdirectory: "PreviewAssets"
        ) else {
            return fallback()
        }

        do {
            let data = try Data(contentsOf: configURL)
            let config = try JSONDecoder().decode(PreviewAssetConfig.self,
                                                  from: data)
            let frameURL = bundle.url(
                forResource: "StereoFrame",
                withExtension: "png",
                subdirectory: "PreviewAssets"
            )
            return PreviewAsset(
                hasStereoFrame: frameURL != nil,
                sourceName: config.sourceName,
                layout: config.layout,
                timeS: config.timeS,
                offsetPx: config.offsetPx,
                sourceOffsetPx: config.sourceOffsetPx,
                eyeWidth: max(1.0, config.eyeWidth),
                eyeHeight: max(1.0, config.eyeHeight)
            )
        } catch {
            return fallback()
        }
    }

    static func fallback() -> PreviewAsset {
        PreviewAsset(
            hasStereoFrame: false,
            sourceName: "synthetic fallback",
            layout: "sbs",
            timeS: 0.0,
            offsetPx: 0.0,
            sourceOffsetPx: 0.0,
            eyeWidth: 1024.0,
            eyeHeight: 1024.0
        )
    }
}

private struct PreviewAssetConfig: Decodable {
    let sourceName: String
    let layout: String
    let timeS: Double
    let offsetPx: Float
    let sourceOffsetPx: Float
    let eyeWidth: Float
    let eyeHeight: Float
}
