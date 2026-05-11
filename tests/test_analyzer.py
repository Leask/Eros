import pytest
import numpy as np

from eros.analyzer import (
    AnalyzerConfig,
    RoiSample,
    aggregate_samples,
    analyze_frame,
    sample_roi_specs,
    weighted_median,
)
from eros.control import OffsetController
from eros.roi import RoiBounds, RoiSpec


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


def test_aggregate_rejects_boundary_samples() -> None:
    samples = [
        make_sample(disparity=64.0, confidence=0.9, boundary_hit=True),
        make_sample(disparity=8.0, confidence=0.5, boundary_hit=False),
    ]

    result = aggregate_samples(
        samples,
        min_sample_confidence=0.05,
        reject_boundary_samples=True,
    )

    assert result.disparity_px == 8.0
    assert result.accepted_samples == 1
    assert result.boundary_samples == 1


def make_sample(
    disparity: float,
    confidence: float,
    boundary_hit: bool,
) -> RoiSample:
    return RoiSample(
        center_x=0.5,
        center_y=0.5,
        center_weight=1.0,
        disparity_px=disparity,
        confidence=confidence,
        combined_weight=confidence,
        score=0.9,
        second_score=0.1,
        peak_margin=0.8,
        texture=40.0,
        method='full',
        matcher='ncc',
        coarse_disparity_px=0.0,
        search_min_px=-64,
        search_max_px=64,
        roi=RoiBounds(0, 0, 10, 10),
        boundary_hit=boundary_hit,
        accepted=not boundary_hit,
    )
