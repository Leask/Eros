"""Local stereo disparity estimation."""

from __future__ import annotations

from dataclasses import dataclass

import cv2
import numpy as np


@dataclass(frozen=True)
class DisparityEstimate:
    """Result of a local stereo matching pass."""

    disparity_px: float
    confidence: float
    score: float
    second_score: float
    peak_margin: float
    texture: float
    method: str = 'full'
    matcher: str = 'ncc'
    coarse_disparity_px: float = 0.0
    search_min_px: int = 0
    search_max_px: int = 0
    boundary_hit: bool = False


def to_gray_float(image: np.ndarray) -> np.ndarray:
    """Convert an image to grayscale float32."""

    if image.ndim == 2:
        gray = image
    elif image.ndim == 3 and image.shape[2] >= 3:
        channels = image.astype(np.float32)
        gray = (
            0.114 * channels[:, :, 0]
            + 0.587 * channels[:, :, 1]
            + 0.299 * channels[:, :, 2]
        )
    else:
        raise ValueError('Image must be grayscale or RGB/BGR-like')

    return gray.astype(np.float32, copy=False)


def _overlap_for_disparity(
    left: np.ndarray,
    right: np.ndarray,
    disparity: int,
) -> tuple[np.ndarray, np.ndarray]:
    """Return overlapping crops for disparity x_left - x_right."""

    if disparity >= 0:
        return left[:, disparity:], right[:, :right.shape[1] - disparity]
    return left[:, :left.shape[1] + disparity], right[:, -disparity:]


def _ncc(left: np.ndarray, right: np.ndarray) -> float:
    """Compute normalized cross-correlation for two same-size crops."""

    if left.size == 0 or right.size == 0:
        return -1.0

    left_centered = left - float(left.mean())
    right_centered = right - float(right.mean())
    denom = float(
        np.linalg.norm(left_centered)
        * np.linalg.norm(right_centered)
    )
    if denom <= 1e-6:
        return -1.0

    return float(np.sum(left_centered * right_centered) / denom)


def estimate_local_disparity(
    left_roi: np.ndarray,
    right_roi: np.ndarray,
    max_shift: int = 64,
    coarse_scale: float = 0.25,
    refine_radius: int = 24,
    matcher: str = 'ncc',
) -> DisparityEstimate:
    """Estimate local horizontal disparity between left and right ROIs.

    The returned disparity uses the convention `x_left - x_right`.
    Positive values mean the matching content appears further left in the
    right-eye image.
    """

    left = to_gray_float(left_roi)
    right = to_gray_float(right_roi)
    if left.shape != right.shape:
        raise ValueError('Left and right ROIs must have the same shape')

    height, width = left.shape[:2]
    if height < 4 or width < 8:
        raise ValueError('ROI is too small for disparity estimation')

    left_match, right_match, texture = prepare_match_images(
        left,
        right,
        matcher,
    )
    search = min(max(0, int(max_shift)), width - 4)
    if texture <= 1e-6:
        return DisparityEstimate(
            disparity_px=0.0,
            confidence=0.0,
            score=-1.0,
            second_score=-1.0,
            peak_margin=0.0,
            texture=texture,
            matcher=matcher,
        )

    if should_use_coarse_to_fine(search, width, coarse_scale, refine_radius):
        return estimate_coarse_to_fine(
            left=left_match,
            right=right_match,
            search=search,
            texture=texture,
            coarse_scale=coarse_scale,
            refine_radius=refine_radius,
            matcher=matcher,
        )

    return estimate_full_search(
        left=left_match,
        right=right_match,
        search_min=-search,
        search_max=search,
        texture=texture,
        method='full',
        matcher=matcher,
        coarse_disparity_px=0.0,
    )


def prepare_match_images(
    left: np.ndarray,
    right: np.ndarray,
    matcher: str,
) -> tuple[np.ndarray, np.ndarray, float]:
    """Prepare matcher-specific images and texture estimate."""

    normalized = matcher.strip().lower()
    if normalized == 'ncc':
        texture = float((left.std() + right.std()) * 0.5)
        return left, right, texture

    if normalized in {'gradient', 'gradient-ncc'}:
        left_gradient = gradient_magnitude(left)
        right_gradient = gradient_magnitude(right)
        texture = float((left_gradient.std() + right_gradient.std()) * 0.5)
        return left_gradient, right_gradient, texture

    raise ValueError(f'Unsupported matcher: {matcher!r}')


def gradient_magnitude(image: np.ndarray) -> np.ndarray:
    """Return Sobel gradient magnitude for matching."""

    grad_x = cv2.Sobel(image, cv2.CV_32F, 1, 0, ksize=3)
    grad_y = cv2.Sobel(image, cv2.CV_32F, 0, 1, ksize=3)
    return cv2.magnitude(grad_x, grad_y)


def should_use_coarse_to_fine(
    search: int,
    width: int,
    coarse_scale: float,
    refine_radius: int,
) -> bool:
    """Return whether a pyramid search is useful for this ROI."""

    if coarse_scale <= 0.0 or coarse_scale >= 1.0:
        return False
    if refine_radius <= 0:
        return False
    if search <= refine_radius:
        return False
    return int(round(width * coarse_scale)) >= 8


def estimate_coarse_to_fine(
    left: np.ndarray,
    right: np.ndarray,
    search: int,
    texture: float,
    coarse_scale: float,
    refine_radius: int,
    matcher: str,
) -> DisparityEstimate:
    """Estimate disparity with a low-res search and full-res refinement."""

    height, width = left.shape[:2]
    coarse_width = max(8, int(round(width * coarse_scale)))
    coarse_height = max(4, int(round(height * coarse_scale)))
    actual_scale = coarse_width / float(width)
    coarse_left = cv2.resize(
        left,
        (coarse_width, coarse_height),
        interpolation=cv2.INTER_AREA,
    )
    coarse_right = cv2.resize(
        right,
        (coarse_width, coarse_height),
        interpolation=cv2.INTER_AREA,
    )
    coarse_search = min(
        max(1, int(round(search * actual_scale))),
        coarse_width - 4,
    )
    coarse = search_best_disparity(
        left=coarse_left,
        right=coarse_right,
        search_min=-coarse_search,
        search_max=coarse_search,
    )
    if coarse is None:
        return DisparityEstimate(
            disparity_px=0.0,
            confidence=0.0,
            score=-1.0,
            second_score=-1.0,
            peak_margin=0.0,
            texture=texture,
            method='coarse-to-fine',
            matcher=matcher,
        )

    coarse_disparity = coarse.best_disparity / actual_scale
    center = int(round(coarse_disparity))
    refine_min = max(-search, center - int(refine_radius))
    refine_max = min(search, center + int(refine_radius))

    estimate = estimate_full_search(
        left=left,
        right=right,
        search_min=refine_min,
        search_max=refine_max,
        texture=texture,
        method='coarse-to-fine',
        matcher=matcher,
        coarse_disparity_px=coarse_disparity,
    )
    coarse_boundary = abs(coarse.best_disparity) >= coarse_search
    return DisparityEstimate(
        disparity_px=estimate.disparity_px,
        confidence=estimate.confidence,
        score=estimate.score,
        second_score=estimate.second_score,
        peak_margin=estimate.peak_margin,
        texture=estimate.texture,
        method=estimate.method,
        matcher=estimate.matcher,
        coarse_disparity_px=coarse_disparity,
        search_min_px=estimate.search_min_px,
        search_max_px=estimate.search_max_px,
        boundary_hit=estimate.boundary_hit or coarse_boundary,
    )


def estimate_full_search(
    left: np.ndarray,
    right: np.ndarray,
    search_min: int,
    search_max: int,
    texture: float,
    method: str,
    matcher: str,
    coarse_disparity_px: float,
) -> DisparityEstimate:
    """Estimate disparity in an explicit full-resolution search window."""

    result = search_best_disparity(
        left=left,
        right=right,
        search_min=search_min,
        search_max=search_max,
    )
    if result is None:
        return DisparityEstimate(
            disparity_px=0.0,
            confidence=0.0,
            score=-1.0,
            second_score=-1.0,
            peak_margin=0.0,
            texture=texture,
            method=method,
            matcher=matcher,
            coarse_disparity_px=coarse_disparity_px,
            search_min_px=search_min,
            search_max_px=search_max,
            boundary_hit=True,
        )

    score_confidence = np.clip((result.best_score + 1.0) * 0.5, 0.0, 1.0)
    peak_margin = result.best_score - result.second_score
    uniqueness = np.clip(peak_margin / 0.05, 0.0, 1.0)
    texture_confidence = np.clip(texture / 16.0, 0.0, 1.0)
    confidence = float(score_confidence * uniqueness * texture_confidence)

    return DisparityEstimate(
        disparity_px=float(result.best_disparity),
        confidence=confidence,
        score=float(result.best_score),
        second_score=float(result.second_score),
        peak_margin=float(peak_margin),
        texture=texture,
        method=method,
        matcher=matcher,
        coarse_disparity_px=coarse_disparity_px,
        search_min_px=search_min,
        search_max_px=search_max,
        boundary_hit=(
            result.best_disparity == search_min
            or result.best_disparity == search_max
        ),
    )


@dataclass(frozen=True)
class SearchResult:
    """Best and competing scores for a disparity search window."""

    best_disparity: int
    best_score: float
    second_score: float


def search_best_disparity(
    left: np.ndarray,
    right: np.ndarray,
    search_min: int,
    search_max: int,
) -> SearchResult | None:
    """Find the best normalized-correlation disparity in a search window."""

    scores: list[tuple[int, float]] = []
    for disparity in range(search_min, search_max + 1):
        if abs(disparity) >= left.shape[1]:
            continue
        left_crop, right_crop = _overlap_for_disparity(left, right, disparity)
        if left_crop.shape[1] < 4:
            continue
        scores.append((disparity, _ncc(left_crop, right_crop)))

    if not scores:
        return None

    ordered = sorted(scores, key=lambda item: item[1], reverse=True)
    best_disparity, best_score = ordered[0]
    second_score = _best_competing_score(ordered, best_disparity)
    return SearchResult(
        best_disparity=best_disparity,
        best_score=float(best_score),
        second_score=float(second_score),
    )


def _best_competing_score(
    ordered_scores: list[tuple[int, float]],
    best_disparity: int,
) -> float:
    """Return the best score outside the immediate winning neighborhood."""

    for disparity, score in ordered_scores[1:]:
        if abs(disparity - best_disparity) > 1:
            return float(score)
    return float(ordered_scores[1][1]) if len(ordered_scores) > 1 else -1.0
