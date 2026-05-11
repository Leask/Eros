import numpy as np

from eros.analyzer import AnalyzerConfig, analyze_frame
from eros.control import OffsetController
from eros.roi import RoiSpec


def make_sbs_frame(disparity_px: int) -> np.ndarray:
    rng = np.random.default_rng(11)
    left = rng.integers(0, 255, size=(80, 120), dtype=np.uint8)
    right = np.zeros_like(left)
    right[:, :120 - disparity_px] = left[:, disparity_px:]
    return np.concatenate([left, right], axis=1)


def test_analyze_frame_returns_offset_for_center_roi() -> None:
    frame = make_sbs_frame(8)
    config = AnalyzerConfig(
        layout='sbs',
        roi=RoiSpec(width=0.70, height=0.70),
        max_shift=16,
    )

    result = analyze_frame(
        frame=frame,
        frame_index=0,
        time_s=0.0,
        config=config,
        controller=OffsetController(),
    )

    assert result.disparity_px == 8
    assert result.target_offset_px == -8
    assert result.smoothed_offset_px == -8
    assert result.confidence > 0.5

