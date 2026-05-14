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
    private let depthTrackURLDefaultsKey = "ErosDepthTrackURL"

    @Published var immersiveSpaceState = ImmersiveSpaceState.closed
    @Published var offsetPx: Float = 0.0
    @Published var showAdjusted = true
    @Published var showCrosshair = true
    @Published var projectionRadiusMeters: Float = 12.0
    @Published var eyeWidthPx: Float = 4096.0
    @Published var eyeHeightPx: Float = 4096.0
    @Published var videoURLText: String
    @Published var activeVideoURLString: String
    @Published var videoRevision = 0
    @Published var projectedVideoURLText: String
    @Published var depthTrackURLText: String
    @Published var depthTrackStatus = "No depth track"
    @Published var depthTrack: DepthTrack?
    @Published var depthTrackRevision = 0
    @Published var isLoadingDepthTrack = false
    @Published var dynamicDepthEnabled = false
    @Published var dynamicDepthScalePx: Float = -96.0
    @Published var dynamicDepthGain: Float = 1.0
    @Published var dynamicDepthNeutral: Float = 0.5
    @Published var depthFocusEnabled = false
    @Published var depthFocusStrength: Float = 0.55
    @Published var disparityRetention: Float = 0.6
    @Published var disparityComfortDeg: Float = 1.2
    @Published var disparityDepthBlend: Float = 0.35
    @Published var disparityNearPercentile: Float = 0.85
    @Published var featureAlignEnabled = false
    @Published var featureAlignGain: Float = 1.0
    @Published var featureAlignSearchPx: Float = 96.0
    @Published var nearPullbackEnabled = true
    @Published var nearPullbackStart: Float = 0.78
    @Published var nearPullbackMaxMeters: Float = 4.0
    @Published var viewportCenterX: Float = 0.5
    @Published var viewportCenterY: Float = 0.5
    @Published var playbackTimeS: Double = 0.0
    @Published var playbackDurationS: Double = 0.0
    @Published var centerNearness: Float?
    @Published var depthFocusTargetPx: Float = 0.0
    @Published var depthFocusOffsetPx: Float = 0.0
    @Published var observedDisparityPx: Float = 0.0
    @Published var predictedDisparityPx: Float = 0.0
    @Published var residualDisparityPx: Float = 0.0
    @Published var disparityCalibrationSlope: Float = 0.0
    @Published var disparityCalibrationBias: Float = 0.0
    @Published var dynamicOffsetPx: Float = 0.0
    @Published var featureOffsetPx: Float = 0.0
    @Published var featureConfidence: Float = 0.0
    @Published var effectiveOffsetPx: Float = 0.0
    @Published var radiusPullbackMeters: Float = 0.0
    @Published var effectiveRadiusMeters: Float = 12.0
    @Published var playbackPaused = false
    @Published var seekTimeS: Double = 0.0
    @Published var seekRevision = 0

    init() {
        let defaultURL = "http://192.168.1.83:8765/reports/" +
            "test_01_sbs_180_8k_5m_audio.mp4"
        let defaultProjectedURL = "http://192.168.1.83:8765/reports/" +
            "test_01_apmp_half_equirect_5m_max_audio.mov"
        let defaultDepthTrackURL = "http://192.168.1.83:8765/reports/" +
            "test_01_sbs_180_8k_5m_depth_v2_small_5s.jsonl"
        let savedURL = UserDefaults.standard.string(
            forKey: videoURLDefaultsKey
        )
        let savedProjectedURL = UserDefaults.standard.string(
            forKey: projectedVideoURLDefaultsKey
        )
        let savedDepthTrackURL = UserDefaults.standard.string(
            forKey: depthTrackURLDefaultsKey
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
        let depthTrackURL = Self.savedOrDefaultURL(
            savedDepthTrackURL,
            defaultURL: defaultDepthTrackURL,
            replacing: []
        )
        self.videoURLText = initialURL
        self.activeVideoURLString = initialURL
        self.projectedVideoURLText = projectedURL
        self.depthTrackURLText = depthTrackURL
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
            showCrosshair: showCrosshair,
            projectionRadiusMeters: projectionRadiusMeters,
            videoURLString: activeVideoURLString,
            videoRevision: videoRevision,
            dynamicDepthEnabled: dynamicDepthEnabled,
            dynamicDepthScalePx: dynamicDepthScalePx,
            dynamicDepthGain: dynamicDepthGain,
            dynamicDepthNeutral: dynamicDepthNeutral,
            depthFocusEnabled: depthFocusEnabled,
            depthFocusStrength: depthFocusStrength,
            disparityRetention: disparityRetention,
            disparityComfortDeg: disparityComfortDeg,
            disparityDepthBlend: disparityDepthBlend,
            disparityNearPercentile: disparityNearPercentile,
            featureAlignEnabled: featureAlignEnabled,
            featureAlignGain: featureAlignGain,
            featureAlignSearchPx: featureAlignSearchPx,
            nearPullbackEnabled: nearPullbackEnabled,
            nearPullbackStart: nearPullbackStart,
            nearPullbackMaxMeters: nearPullbackMaxMeters,
            viewportCenterX: viewportCenterX,
            viewportCenterY: viewportCenterY,
            depthTrack: depthTrack,
            depthTrackRevision: depthTrackRevision,
            playbackPaused: playbackPaused,
            seekTimeS: seekTimeS,
            seekRevision: seekRevision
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

    func loadDepthTrack() async {
        let trimmedURL = depthTrackURLText.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard let url = URL(string: trimmedURL) else {
            depthTrackStatus = "Invalid depth URL"
            return
        }

        isLoadingDepthTrack = true
        depthTrackStatus = "Loading depth track"
        defer {
            isLoadingDepthTrack = false
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let parsedTrack = try DepthTrack.parse(data: data)
            depthTrackURLText = trimmedURL
            depthTrack = parsedTrack
            depthTrackRevision += 1
            UserDefaults.standard.set(
                trimmedURL,
                forKey: depthTrackURLDefaultsKey
            )
            depthTrackStatus = "\(parsedTrack.samples.count) samples"
        } catch {
            depthTrack = nil
            depthTrackRevision += 1
            depthTrackStatus = "Depth load failed"
            print("ErosDebug: depth track load failed \(error)")
        }
    }

    func requestSeek(to timeS: Double) {
        let duration = playbackDurationS
        let clampedTime: Double
        if duration > 0.0 {
            clampedTime = min(duration, max(0.0, timeS))
        } else {
            clampedTime = max(0.0, timeS)
        }
        seekTimeS = clampedTime
        playbackTimeS = clampedTime
        seekRevision += 1
    }

    func togglePlaybackPaused() {
        playbackPaused.toggle()
    }

    func updatePlaybackTelemetry(
        timeS: Double,
        durationS: Double,
        viewportCenterX: Float,
        viewportCenterY: Float,
        centerNearness: Float?,
        depthFocusTargetPx: Float,
        depthFocusOffsetPx: Float,
        observedDisparityPx: Float,
        predictedDisparityPx: Float,
        residualDisparityPx: Float,
        disparityCalibrationSlope: Float,
        disparityCalibrationBias: Float,
        dynamicOffsetPx: Float,
        featureOffsetPx: Float,
        featureConfidence: Float,
        effectiveOffsetPx: Float,
        radiusPullbackMeters: Float,
        effectiveRadiusMeters: Float
    ) {
        playbackTimeS = max(0.0, timeS)
        playbackDurationS = max(0.0, durationS)
        self.viewportCenterX = viewportCenterX
        self.viewportCenterY = viewportCenterY
        self.centerNearness = centerNearness
        self.depthFocusTargetPx = depthFocusTargetPx
        self.depthFocusOffsetPx = depthFocusOffsetPx
        self.observedDisparityPx = observedDisparityPx
        self.predictedDisparityPx = predictedDisparityPx
        self.residualDisparityPx = residualDisparityPx
        self.disparityCalibrationSlope = disparityCalibrationSlope
        self.disparityCalibrationBias = disparityCalibrationBias
        self.dynamicOffsetPx = dynamicOffsetPx
        self.featureOffsetPx = featureOffsetPx
        self.featureConfidence = featureConfidence
        self.effectiveOffsetPx = effectiveOffsetPx
        self.radiusPullbackMeters = radiusPullbackMeters
        self.effectiveRadiusMeters = effectiveRadiusMeters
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
