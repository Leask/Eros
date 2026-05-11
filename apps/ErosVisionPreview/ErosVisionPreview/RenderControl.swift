import Foundation

struct RenderControlSnapshot: Sendable {
    var offsetPx: Float
    var eyeWidth: Float
    var eyeHeight: Float
    var showAdjusted: Bool
    var planeHeightMeters: Float
    var planeDistanceMeters: Float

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
        planeHeightMeters: 1.8,
        planeDistanceMeters: 2.4
    )

    func update(
        offsetPx: Float,
        eyeWidth: Float,
        eyeHeight: Float,
        showAdjusted: Bool,
        planeHeightMeters: Float,
        planeDistanceMeters: Float
    ) {
        lock.lock()
        snapshot = RenderControlSnapshot(
            offsetPx: offsetPx,
            eyeWidth: max(1.0, eyeWidth),
            eyeHeight: max(1.0, eyeHeight),
            showAdjusted: showAdjusted,
            planeHeightMeters: max(0.25, planeHeightMeters),
            planeDistanceMeters: max(0.5, planeDistanceMeters)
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
