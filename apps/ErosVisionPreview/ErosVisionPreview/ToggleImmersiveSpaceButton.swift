import SwiftUI

struct ToggleImmersiveSpaceButton: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismissImmersiveSpace) private var dismissImmersiveSpace
    @Environment(\.openImmersiveSpace) private var openImmersiveSpace

    var body: some View {
        Button {
            Task { @MainActor in
                switch appModel.immersiveSpaceState {
                    case .open:
                        appModel.immersiveSpaceState = .inTransition
                        print("ErosDebug: dismiss immersive space")
                        await dismissImmersiveSpace()

                    case .closed:
                        appModel.immersiveSpaceState = .inTransition
                        print("ErosDebug: open immersive space requested")
                        switch await openImmersiveSpace(
                            id: appModel.immersiveSpaceID
                        ) {
                            case .opened:
                                print("ErosDebug: immersive space opened")
                                break
                            case .userCancelled, .error:
                                print("ErosDebug: immersive space open failed")
                                fallthrough
                            @unknown default:
                                appModel.immersiveSpaceState = .closed
                        }

                    case .inTransition:
                        break
                }
            }
        } label: {
            Text(appModel.immersiveSpaceState == .open ?
                 "Close Stereo Preview" : "Open Stereo Preview")
        }
        .buttonStyle(.borderedProminent)
        .disabled(appModel.immersiveSpaceState == .inTransition)
    }
}
