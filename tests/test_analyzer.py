import pytest
import numpy as np

from eros.analyzer import (
    AnalyzerConfig,
    analyze_frame,
    sample_roi_specs,
    weighted_median,
)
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


def test_analyze_frame_aggregates_multi_roi_samples() -> None:
    frame = make_sbs_frame(8)
    config = AnalyzerConfig(
        layout='sbs',
        roi=RoiSpec(width=0.25, height=0.25),
        max_shift=16,
        roi_grid=3,
        roi_stride=0.50,
    )

    result = analyze_frame(
        frame=frame,
        frame_index=0,
        time_s=0.0,
        config=config,
        controller=OffsetController(),
    )

    assert result.disparity_px == 8
    assert result.sample_count == 9
    assert result.accepted_samples == 9
    assert result.confidence > 0.5
    assert result.samples[0].center_weight == pytest.approx(1.0)


def test_even_roi_grid_is_rounded_up_to_odd_grid() -> None:
    config = AnalyzerConfig(roi_grid=2)

    specs = sample_roi_specs(config)

    assert len(specs) == 9


def test_weighted_median_prefers_high_weight_value() -> None:
    result = weighted_median(
        values=[1.0, 9.0, 10.0],
        weights=[10.0, 1.0, 1.0],
    )

    assert result == 1.0


def test_weighted_median_rejects_mismatched_lengths() -> None:
    with pytest.raises(ValueError):
        weighted_median([1.0], [1.0, 2.0])
