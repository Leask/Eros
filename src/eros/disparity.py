"""Local stereo disparity estimation."""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np


@dataclass(frozen=True)
class DisparityEstimate:
    """Result of a local stereo matching pass."""

    disparity_px: float
    confidence: float
    score: float
    second_score: float
    texture: float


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

    search = min(max(0, int(max_shift)), width - 4)
    texture = float((left.std() + right.std()) * 0.5)
    if texture <= 1e-6:
        return DisparityEstimate(
            disparity_px=0.0,
            confidence=0.0,
            score=-1.0,
            second_score=-1.0,
            texture=texture,
        )

    scores: list[tuple[int, float]] = []
    for disparity in range(-search, search + 1):
        left_crop, right_crop = _overlap_for_disparity(left, right, disparity)
        if left_crop.shape[1] < 4:
            continue
        scores.append((disparity, _ncc(left_crop, right_crop)))

    if not scores:
        return DisparityEstimate(
            disparity_px=0.0,
            confidence=0.0,
            score=-1.0,
            second_score=-1.0,
            texture=texture,
        )

    ordered = sorted(scores, key=lambda item: item[1], reverse=True)
    best_disparity, best_score = ordered[0]
    second_score = _best_competing_score(ordered, best_disparity)

    score_confidence = np.clip((best_score + 1.0) * 0.5, 0.0, 1.0)
    uniqueness = np.clip((best_score - second_score) / 0.05, 0.0, 1.0)
    texture_confidence = np.clip(texture / 16.0, 0.0, 1.0)
    confidence = float(score_confidence * uniqueness * texture_confidence)

    return DisparityEstimate(
        disparity_px=float(best_disparity),
        confidence=confidence,
        score=float(best_score),
        second_score=float(second_score),
        texture=texture,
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
