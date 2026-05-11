import Foundation
import SwiftUI

@MainActor
@Observable
final class AppModel {
    enum ImmersiveSpaceState {
        case closed
        case inTransition
        case open
    }

    let immersiveSpaceID = "StereoPreviewSpace"

    var immersiveSpaceState = ImmersiveSpaceState.closed
    var asset: PreviewAsset
    var offsetPx: Float
    var showAdjusted = true
    var planeHeightMeters: Float = 1.8
    var planeDistanceMeters: Float = 2.4

    init(asset: PreviewAsset = PreviewAsset.load()) {
        self.asset = asset
        self.offsetPx = asset.offsetPx
    }

    var offsetRange: ClosedRange<Double> {
        let magnitude = max(24.0, Double(abs(asset.offsetPx)) * 2.0)
        return (-magnitude)...magnitude
    }

    func sync(to renderControl: RenderControl) {
        renderControl.update(
            offsetPx: offsetPx,
            eyeWidth: asset.eyeWidth,
            eyeHeight: asset.eyeHeight,
            showAdjusted: showAdjusted,
            planeHeightMeters: planeHeightMeters,
            planeDistanceMeters: planeDistanceMeters
        )
    }
}
