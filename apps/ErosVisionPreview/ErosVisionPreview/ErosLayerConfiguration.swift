import CompositorServices
import Metal
import SwiftUI

struct ErosLayerConfiguration: CompositorLayerConfiguration {
    func makeConfiguration(
        capabilities: LayerRenderer.Capabilities,
        configuration: inout LayerRenderer.Configuration
    ) {
        print("ErosDebug: compositor configuration begin")
        let colorFormats = capabilities.supportedColorFormats(
            options: []
        )
        configuration.colorFormat =
            colorFormats.contains(.bgra8Unorm_srgb) ?
            .bgra8Unorm_srgb : (colorFormats.first ?? .bgra8Unorm_srgb)

        let depthFormats = capabilities.supportedDepthFormats
        configuration.depthFormat = depthFormats.contains(.depth32Float) ?
            .depth32Float : (depthFormats.first ?? .depth32Float)
        configuration.isFoveationEnabled = false
        configuration.generateFlippedRasterizationRateMaps = false

        let supportedLayouts = capabilities.supportedLayouts(options: [])
        if supportedLayouts.contains(.layered) {
            configuration.layout = .layered
        } else if supportedLayouts.contains(.shared) {
            configuration.layout = .shared
        } else {
            configuration.layout = supportedLayouts.first ?? .dedicated
        }
        print(
            "ErosDebug: compositor configuration complete " +
            "layout=\(configuration.layout) foveation=false"
        )
    }
}
