import ARKit
import CompositorServices
import SwiftUI

@main
struct ErosVisionPreviewApp: App {
    @StateObject private var appModel = AppModel()
    @State private var arSession = ARKitSession()
    @State private var renderControl = RenderControl()

    var body: some Scene {
        WindowGroup {
            ContentView(renderControl: renderControl)
                .environmentObject(appModel)
        }
        .defaultSize(width: 760, height: 820)
        .windowResizability(.contentSize)

        ImmersiveSpace(id: appModel.immersiveSpaceID) {
            CompositorLayer(configuration: ErosLayerConfiguration()) {
                layerRenderer in
                Renderer.startRenderLoop(
                    layerRenderer,
                    appModel: appModel,
                    renderControl: renderControl,
                    arSession: arSession
                )
            }
        }
        .immersionStyle(selection: .constant(.full), in: .full)
    }
}
