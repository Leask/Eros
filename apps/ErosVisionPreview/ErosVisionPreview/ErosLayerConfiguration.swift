import CompositorServices
import Metal
import SwiftUI

struct ErosLayerConfiguration: CompositorLayerConfiguration {
    func makeConfiguration(
        capabilities: LayerRenderer.Capabilities,
        configuration: inout LayerRenderer.Configuration
    ) {
        configuration.colorFormat = capabilities.supportedColorFormats(
            options: []
        ).first ?? .bgra8Unorm_srgb
        configuration.colorUsage = [.renderTarget]
        configuration.depthFormat = capabilities.supportedDepthFormats.first ??
            .depth32Float
        configuration.depthUsage = [.renderTarget]
        configuration.isFoveationEnabled = capabilities.supportsFoveation
        configuration.generateFlippedRasterizationRateMaps = true

        let layoutOptions: LayerRenderer.Capabilities.SupportedLayoutsOptions =
            capabilities.supportsFoveation ? [.foveationEnabled] : []
        let supportedLayouts = capabilities.supportedLayouts(
            options: layoutOptions
        )
        configuration.layout = supportedLayouts.contains(.layered) ?
            .layered : (supportedLayouts.first ?? .layered)
    }
}
