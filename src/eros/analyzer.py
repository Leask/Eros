"""Frame-level stereo autofocus analysis."""

from __future__ import annotations

import math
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
    roi_grid: int = 1
    roi_stride: float = 0.50
    min_sample_confidence: float = 0.05
    reject_boundary_samples: bool = True
    matcher_scale: float = 0.25
    refine_radius: int = 24
    matcher: str = 'ncc'


@dataclass(frozen=True)
class RoiSample:
    """One local ROI disparity sample."""

    center_x: float
    center_y: float
    center_weight: float
    disparity_px: float
    confidence: float
    combined_weight: float
    score: float
    second_score: float
    peak_margin: float
    texture: float
    method: str
    matcher: str
    coarse_disparity_px: float
    search_min_px: int
    search_max_px: int
    roi: RoiBounds
    boundary_hit: bool
    accepted: bool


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
    peak_margin: float
    texture: float
    roi: RoiBounds
    sample_count: int
    accepted_samples: int
    boundary_samples: int
    accepted_weight_ratio: float
    boundary_ratio: float
    samples: list[RoiSample]
    updated: bool

    def to_record(self) -> dict[str, object]:
        return asdict(self)


def analyze_frame(
    frame: np.ndarray,
    frame_index: int,
    time_s: float,
    config: AnalyzerConfig,
    controller: OffsetController,
) -> FrameAnalysis:
    """Analyze a sampled frame and update the offset controller."""

    views = split_stereo_frame(frame, config.layout)
    samples = collect_roi_samples(
        left=views.left,
        right=views.right,
        config=config,
    )
    focus = aggregate_samples(
        samples,
        min_sample_confidence=config.min_sample_confidence,
        reject_boundary_samples=config.reject_boundary_samples,
    )
    target_offset_px = -focus.disparity_px
    state = controller.update(
        target_offset_px=target_offset_px,
        confidence=focus.confidence,
        time_s=time_s,
    )

    view_width = max(1, views.left.shape[1])
    offset_fraction = state.offset_px / float(view_width)
    center_sample = min(
        samples,
        key=lambda sample: _center_distance(sample, config.roi),
    )

    return FrameAnalysis(
        frame_index=frame_index,
        time_s=time_s,
        disparity_px=focus.disparity_px,
        target_offset_px=target_offset_px,
        smoothed_offset_px=state.offset_px,
        offset_fraction=offset_fraction,
        confidence=focus.confidence,
        score=focus.score,
        second_score=focus.second_score,
        peak_margin=focus.peak_margin,
        texture=focus.texture,
        roi=center_sample.roi,
        sample_count=len(samples),
        accepted_samples=focus.accepted_samples,
        boundary_samples=focus.boundary_samples,
        accepted_weight_ratio=focus.accepted_weight_ratio,
        boundary_ratio=focus.boundary_ratio,
        samples=samples,
        updated=state.updated,
    )


@dataclass(frozen=True)
class FocusEstimate:
    """Aggregated focus disparity from one or more ROI samples."""

    disparity_px: float
    confidence: float
    score: float
    second_score: float
    peak_margin: float
    texture: float
    accepted_samples: int
    boundary_samples: int
    accepted_weight_ratio: float
    boundary_ratio: float


def collect_roi_samples(
    left: np.ndarray,
    right: np.ndarray,
    config: AnalyzerConfig,
) -> list[RoiSample]:
    """Collect a grid of local disparity samples around the viewport center."""

    samples: list[RoiSample] = []
    for spec, center_weight in sample_roi_specs(config):
        left_roi, bounds = extract_roi(left, spec)
        right_roi, _ = extract_roi(right, spec)
        estimate = estimate_local_disparity(
            left_roi=left_roi,
            right_roi=right_roi,
            max_shift=config.max_shift,
            coarse_scale=config.matcher_scale,
            refine_radius=config.refine_radius,
            matcher=config.matcher,
        )
        boundary_hit = estimate.boundary_hit
        accepted = (
            estimate.confidence >= config.min_sample_confidence
            and not (boundary_hit and config.reject_boundary_samples)
        )
        combined_weight = center_weight * estimate.confidence
        if not accepted:
            combined_weight = 0.0
        samples.append(
            RoiSample(
                center_x=spec.center_x,
                center_y=spec.center_y,
                center_weight=center_weight,
                disparity_px=estimate.disparity_px,
                confidence=estimate.confidence,
                combined_weight=combined_weight,
                score=estimate.score,
                second_score=estimate.second_score,
                peak_margin=estimate.peak_margin,
                texture=estimate.texture,
                method=estimate.method,
                matcher=estimate.matcher,
                coarse_disparity_px=estimate.coarse_disparity_px,
                search_min_px=estimate.search_min_px,
                search_max_px=estimate.search_max_px,
                roi=bounds,
                boundary_hit=boundary_hit,
                accepted=accepted,
            )
        )

    return samples


def sample_roi_specs(config: AnalyzerConfig) -> list[tuple[RoiSpec, float]]:
    """Return weighted ROI specs around the configured viewport center."""

    grid = max(1, int(config.roi_grid))
    if grid % 2 == 0:
        grid += 1

    if grid == 1:
        return [(config.roi, 1.0)]

    radius = grid // 2
    samples: list[tuple[RoiSpec, float]] = []
    for y_index in range(-radius, radius + 1):
        for x_index in range(-radius, radius + 1):
            center_x = _clamp01(
                config.roi.center_x
                + x_index * config.roi.width * config.roi_stride
            )
            center_y = _clamp01(
                config.roi.center_y
                + y_index * config.roi.height * config.roi_stride
            )
            center_distance = math.hypot(x_index, y_index) / float(radius)
            center_weight = math.exp(
                -(center_distance * center_distance) / (2.0 * 0.75 * 0.75)
            )
            samples.append((
                RoiSpec(
                    center_x=center_x,
                    center_y=center_y,
                    width=config.roi.width,
                    height=config.roi.height,
                ),
                center_weight,
            ))

    samples.sort(
        key=lambda item: _center_distance_for_spec(item[0], config.roi),
    )
    return samples


def aggregate_samples(
    samples: list[RoiSample],
    min_sample_confidence: float,
    reject_boundary_samples: bool = True,
) -> FocusEstimate:
    """Aggregate local ROI samples into one robust focus estimate."""

    accepted = [
        sample
        for sample in samples
        if sample.confidence >= min_sample_confidence
        and not (sample.boundary_hit and reject_boundary_samples)
        and sample.combined_weight > 0.0
    ]
    boundary_samples = sum(1 for sample in samples if sample.boundary_hit)
    total_center_weight = sum(sample.center_weight for sample in samples)
    boundary_ratio = boundary_samples / max(1, len(samples))
    if not accepted:
        best = max(samples, key=lambda sample: sample.combined_weight)
        return FocusEstimate(
            disparity_px=best.disparity_px,
            confidence=0.0,
            score=best.score,
            second_score=best.second_score,
            peak_margin=best.peak_margin,
            texture=best.texture,
            accepted_samples=0,
            boundary_samples=boundary_samples,
            accepted_weight_ratio=0.0,
            boundary_ratio=boundary_ratio,
        )

    weights = [sample.combined_weight for sample in accepted]
    disparity = weighted_median(
        values=[sample.disparity_px for sample in accepted],
        weights=weights,
    )
    total_weight = sum(weights)
    confidence = min(1.0, total_weight / max(1e-6, total_center_weight))
    accepted_center_weight = sum(sample.center_weight for sample in accepted)
    accepted_weight_ratio = min(
        1.0,
        accepted_center_weight / max(1e-6, total_center_weight),
    )

    return FocusEstimate(
        disparity_px=disparity,
        confidence=confidence,
        score=weighted_average(
            [sample.score for sample in accepted],
            weights,
        ),
        second_score=weighted_average(
            [sample.second_score for sample in accepted],
            weights,
        ),
        peak_margin=weighted_average(
            [sample.peak_margin for sample in accepted],
            weights,
        ),
        texture=weighted_average(
            [sample.texture for sample in accepted],
            weights,
        ),
        accepted_samples=len(accepted),
        boundary_samples=boundary_samples,
        accepted_weight_ratio=accepted_weight_ratio,
        boundary_ratio=boundary_ratio,
    )


def weighted_median(values: list[float], weights: list[float]) -> float:
    """Return the weighted median for parallel value/weight arrays."""

    if len(values) != len(weights):
        raise ValueError('Values and weights must have the same length')
    if not values:
        raise ValueError('At least one value is required')

    pairs = sorted(zip(values, weights, strict=True), key=lambda item: item[0])
    total = sum(max(0.0, weight) for _, weight in pairs)
    if total <= 0.0:
        return float(pairs[len(pairs) // 2][0])

    threshold = total * 0.5
    cumulative = 0.0
    for value, weight in pairs:
        cumulative += max(0.0, weight)
        if cumulative >= threshold:
            return float(value)

    return float(pairs[-1][0])


def weighted_average(values: list[float], weights: list[float]) -> float:
    """Return a weighted average with zero-weight protection."""

    total = sum(weights)
    if total <= 0.0:
        return 0.0
    weighted_sum = sum(
        value * weight
        for value, weight in zip(values, weights, strict=True)
    )
    return float(
        weighted_sum / total
    )


def _center_distance(sample: RoiSample, roi: RoiSpec) -> float:
    return math.hypot(
        sample.center_x - roi.center_x,
        sample.center_y - roi.center_y,
    )


def _center_distance_for_spec(spec: RoiSpec, roi: RoiSpec) -> float:
    return math.hypot(
        spec.center_x - roi.center_x,
        spec.center_y - roi.center_y,
    )


def _clamp01(value: float) -> float:
    return max(0.0, min(1.0, value))
