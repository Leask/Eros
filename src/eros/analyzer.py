"""Frame-level stereo autofocus analysis."""

from __future__ import annotations

from dataclasses import asdict, dataclass

import numpy as np

from eros.control import OffsetController
from eros.disparity import estimate_local_disparity
from eros.frame import split_stereo_frame
from eros.roi import RoiBounds, RoiSpec, extract_roi


@dataclass(frozen=True)
class AnalyzerConfig:
    """Configuration for one-frame stereo autofocus analysis."""

    layout: str = 'sbs'
    roi: RoiSpec = RoiSpec()
    max_shift: int = 64


@dataclass(frozen=True)
class FrameAnalysis:
    """Serializable analysis result for one sampled frame."""

    frame_index: int
    time_s: float
    disparity_px: float
    target_offset_px: float
    smoothed_offset_px: float
    offset_fraction: float
    confidence: float
    score: float
    second_score: float
    texture: float
    roi: RoiBounds
    updated: bool

    def to_record(self) -> dict[str, object]:
        record = asdict(self)
        record['roi'] = asdict(self.roi)
        return record


def analyze_frame(
    frame: np.ndarray,
    frame_index: int,
    time_s: float,
    config: AnalyzerConfig,
    controller: OffsetController,
) -> FrameAnalysis:
    """Analyze a sampled frame and update the offset controller."""

    views = split_stereo_frame(frame, config.layout)
    left_roi, bounds = extract_roi(views.left, config.roi)
    right_roi, _ = extract_roi(views.right, config.roi)

    estimate = estimate_local_disparity(
        left_roi=left_roi,
        right_roi=right_roi,
        max_shift=config.max_shift,
    )
    target_offset_px = -estimate.disparity_px
    state = controller.update(
        target_offset_px=target_offset_px,
        confidence=estimate.confidence,
        time_s=time_s,
    )

    view_width = max(1, views.left.shape[1])
    offset_fraction = state.offset_px / float(view_width)

    return FrameAnalysis(
        frame_index=frame_index,
        time_s=time_s,
        disparity_px=estimate.disparity_px,
        target_offset_px=target_offset_px,
        smoothed_offset_px=state.offset_px,
        offset_fraction=offset_fraction,
        confidence=estimate.confidence,
        score=estimate.score,
        second_score=estimate.second_score,
        texture=estimate.texture,
        roi=bounds,
        updated=state.updated,
    )

