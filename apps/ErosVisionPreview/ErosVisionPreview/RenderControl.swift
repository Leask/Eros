import Foundation

struct RenderControlSnapshot: Sendable {
    var offsetPx: Float
    var eyeWidth: Float
    var eyeHeight: Float
    var showAdjusted: Bool
    var showCrosshair: Bool
    var projectionRadiusMeters: Float
    var videoURLString: String
    var videoRevision: Int
    var dynamicDepthEnabled: Bool
    var dynamicDepthScalePx: Float
    var dynamicDepthGain: Float
    var dynamicDepthNeutral: Float
    var depthFocusEnabled: Bool
    var depthFocusStrength: Float
    var disparityRetention: Float
    var disparityComfortDeg: Float
    var disparityDepthBlend: Float
    var disparityNearPercentile: Float
    var featureAlignEnabled: Bool
    var featureAlignGain: Float
    var featureAlignSearchPx: Float
    var nearPullbackEnabled: Bool
    var nearPullbackStart: Float
    var nearPullbackMaxMeters: Float
    var viewportCenterX: Float
    var viewportCenterY: Float
    var depthTrack: DepthTrack?
    var depthTrackRevision: Int
    var playbackPaused: Bool
    var seekTimeS: Double
    var seekRevision: Int

    var rightOffsetUV: Float {
        guard eyeWidth > 0.0 else {
            return 0.0
        }
        return offsetPx / eyeWidth
    }

    var eyeAspect: Float {
        guard eyeHeight > 0.0 else {
            return 1.0
        }
        return max(0.1, eyeWidth / eyeHeight)
    }
}

final class RenderControl: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot = RenderControlSnapshot(
        offsetPx: 0.0,
        eyeWidth: 1024.0,
        eyeHeight: 1024.0,
        showAdjusted: true,
        showCrosshair: true,
        projectionRadiusMeters: 12.0,
        videoURLString: "",
        videoRevision: 0,
        dynamicDepthEnabled: false,
        dynamicDepthScalePx: -96.0,
        dynamicDepthGain: 1.0,
        dynamicDepthNeutral: 0.5,
        depthFocusEnabled: false,
        depthFocusStrength: 0.55,
        disparityRetention: 0.6,
        disparityComfortDeg: 1.2,
        disparityDepthBlend: 0.35,
        disparityNearPercentile: 0.85,
        featureAlignEnabled: false,
        featureAlignGain: 1.0,
        featureAlignSearchPx: 96.0,
        nearPullbackEnabled: true,
        nearPullbackStart: 0.78,
        nearPullbackMaxMeters: 4.0,
        viewportCenterX: 0.5,
        viewportCenterY: 0.5,
        depthTrack: nil,
        depthTrackRevision: 0,
        playbackPaused: false,
        seekTimeS: 0.0,
        seekRevision: 0
    )

    func update(
        offsetPx: Float,
        eyeWidth: Float,
        eyeHeight: Float,
        showAdjusted: Bool,
        showCrosshair: Bool,
        projectionRadiusMeters: Float,
        videoURLString: String,
        videoRevision: Int,
        dynamicDepthEnabled: Bool,
        dynamicDepthScalePx: Float,
        dynamicDepthGain: Float,
        dynamicDepthNeutral: Float,
        depthFocusEnabled: Bool,
        depthFocusStrength: Float,
        disparityRetention: Float,
        disparityComfortDeg: Float,
        disparityDepthBlend: Float,
        disparityNearPercentile: Float,
        featureAlignEnabled: Bool,
        featureAlignGain: Float,
        featureAlignSearchPx: Float,
        nearPullbackEnabled: Bool,
        nearPullbackStart: Float,
        nearPullbackMaxMeters: Float,
        viewportCenterX: Float,
        viewportCenterY: Float,
        depthTrack: DepthTrack?,
        depthTrackRevision: Int,
        playbackPaused: Bool,
        seekTimeS: Double,
        seekRevision: Int
    ) {
        lock.lock()
        snapshot = RenderControlSnapshot(
            offsetPx: offsetPx,
            eyeWidth: max(1.0, eyeWidth),
            eyeHeight: max(1.0, eyeHeight),
            showAdjusted: showAdjusted,
            showCrosshair: showCrosshair,
            projectionRadiusMeters: max(1.0, projectionRadiusMeters),
            videoURLString: videoURLString,
            videoRevision: videoRevision,
            dynamicDepthEnabled: dynamicDepthEnabled,
            dynamicDepthScalePx: dynamicDepthScalePx,
            dynamicDepthGain: max(0.0, dynamicDepthGain),
            dynamicDepthNeutral: dynamicDepthNeutral,
            depthFocusEnabled: depthFocusEnabled,
            depthFocusStrength: min(1.0, max(0.0, depthFocusStrength)),
            disparityRetention: min(1.0, max(0.0, disparityRetention)),
            disparityComfortDeg: min(3.0, max(0.1, disparityComfortDeg)),
            disparityDepthBlend: min(1.0, max(0.0, disparityDepthBlend)),
            disparityNearPercentile: min(
                0.98,
                max(0.5, disparityNearPercentile)
            ),
            featureAlignEnabled: featureAlignEnabled,
            featureAlignGain: max(0.0, featureAlignGain),
            featureAlignSearchPx: min(256.0, max(8.0, featureAlignSearchPx)),
            nearPullbackEnabled: nearPullbackEnabled,
            nearPullbackStart: min(0.99, max(0.0, nearPullbackStart)),
            nearPullbackMaxMeters: max(0.0, nearPullbackMaxMeters),
            viewportCenterX: min(1.0, max(0.0, viewportCenterX)),
            viewportCenterY: min(1.0, max(0.0, viewportCenterY)),
            depthTrack: depthTrack,
            depthTrackRevision: depthTrackRevision,
            playbackPaused: playbackPaused,
            seekTimeS: max(0.0, seekTimeS),
            seekRevision: seekRevision
        )
        lock.unlock()
    }

    func current() -> RenderControlSnapshot {
        lock.lock()
        let currentSnapshot = snapshot
        lock.unlock()
        return currentSnapshot
    }
}
