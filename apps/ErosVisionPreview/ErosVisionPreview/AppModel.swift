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
    private let projectedVideoURLDefaultsKey = "ErosProjectedVideoURL"

    @Published var immersiveSpaceState = ImmersiveSpaceState.closed
    @Published var offsetPx: Float = 0.0
    @Published var showAdjusted = true
    @Published var projectionRadiusMeters: Float = 12.0
    @Published var eyeWidthPx: Float = 4096.0
    @Published var eyeHeightPx: Float = 4096.0
    @Published var videoURLText: String
    @Published var activeVideoURLString: String
    @Published var videoRevision = 0
    @Published var projectedVideoURLText: String

    init() {
        let defaultURL = "http://192.168.1.83:8765/reports/" +
            "test_01_sbs_180_8k_5m_audio.mp4"
        let defaultProjectedURL = "http://192.168.1.83:8765/reports/" +
            "test_01_apmp_half_equirect_5m_max_audio.mov"
        let savedURL = UserDefaults.standard.string(
            forKey: videoURLDefaultsKey
        )
        let savedProjectedURL = UserDefaults.standard.string(
            forKey: projectedVideoURLDefaultsKey
        )
        let initialURL = Self.savedOrDefaultURL(
            savedURL,
            defaultURL: defaultURL,
            replacing: ["test_01_sbs_180_8k_1m.mp4"]
        )
        let projectedURL = Self.savedOrDefaultURL(
            savedProjectedURL,
            defaultURL: defaultProjectedURL,
            replacing: ["test_01_apmp_half_equirect_60s.mov"]
        )
        self.videoURLText = initialURL
        self.activeVideoURLString = initialURL
        self.projectedVideoURLText = projectedURL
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

    var projectedVideoURL: URL? {
        URL(
            string: projectedVideoURLText.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        )
    }

    func saveProjectedVideoURL() {
        let trimmedURL = projectedVideoURLText.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard URL(string: trimmedURL) != nil else {
            return
        }
        projectedVideoURLText = trimmedURL
        UserDefaults.standard.set(
            trimmedURL,
            forKey: projectedVideoURLDefaultsKey
        )
    }

    private static func savedOrDefaultURL(
        _ savedURL: String?,
        defaultURL: String,
        replacing oldFileNames: [String]
    ) -> String {
        guard let savedURL, !savedURL.isEmpty else {
            return defaultURL
        }
        if oldFileNames.contains(where: savedURL.contains) {
            return defaultURL
        }
        return savedURL
    }
}
