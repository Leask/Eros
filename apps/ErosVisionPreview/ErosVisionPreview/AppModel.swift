import Combine
import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    enum ImmersiveSpaceState {
        case closed
        case inTransition
        case open
    }

    let immersiveSpaceID = "StereoPreviewSpace"
    private let videoURLDefaultsKey = "ErosRemoteVideoURL"

    @Published var immersiveSpaceState = ImmersiveSpaceState.closed
    @Published var offsetPx: Float = 0.0
    @Published var showAdjusted = true
    @Published var projectionRadiusMeters: Float = 12.0
    @Published var eyeWidthPx: Float = 4096.0
    @Published var eyeHeightPx: Float = 4096.0
    @Published var videoURLText: String
    @Published var activeVideoURLString: String
    @Published var videoRevision = 0

    init() {
        let defaultURL = "http://192.168.1.83:8765/reports/" +
            "test_01_sbs_180_8k_1m.mp4"
        let savedURL = UserDefaults.standard.string(
            forKey: videoURLDefaultsKey
        )
        let initialURL = savedURL?.isEmpty == false ? savedURL! : defaultURL
        self.videoURLText = initialURL
        self.activeVideoURLString = initialURL
    }

    var offsetRange: ClosedRange<Double> {
        let magnitude = max(256.0, Double(abs(offsetPx)) * 2.0)
        return (-magnitude)...magnitude
    }

    func sync(to renderControl: RenderControl) {
        renderControl.update(
            offsetPx: offsetPx,
            eyeWidth: eyeWidthPx,
            eyeHeight: eyeHeightPx,
            showAdjusted: showAdjusted,
            projectionRadiusMeters: projectionRadiusMeters,
            videoURLString: activeVideoURLString,
            videoRevision: videoRevision
        )
    }

    func applyVideoURL() {
        let trimmedURL = videoURLText.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard URL(string: trimmedURL) != nil else {
            return
        }
        activeVideoURLString = trimmedURL
        UserDefaults.standard.set(trimmedURL, forKey: videoURLDefaultsKey)
        videoRevision += 1
    }
}
