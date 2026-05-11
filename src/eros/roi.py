"""Region-of-interest extraction."""

from __future__ import annotations

from dataclasses import dataclass

import numpy as np


@dataclass(frozen=True)
class RoiSpec:
    """Normalized viewport-centered ROI specification."""

    center_x: float = 0.5
    center_y: float = 0.5
    width: float = 0.30
    height: float = 0.30


@dataclass(frozen=True)
class RoiBounds:
    """Integer ROI bounds in image coordinates."""

    x0: int
    y0: int
    x1: int
    y1: int

    @property
    def width(self) -> int:
        return self.x1 - self.x0

    @property
    def height(self) -> int:
        return self.y1 - self.y0


def clamp(value: float, lower: float, upper: float) -> float:
    """Clamp a floating point value into a closed interval."""

    return max(lower, min(upper, value))


def roi_bounds(shape: tuple[int, ...], spec: RoiSpec) -> RoiBounds:
    """Convert a normalized ROI specification into image coordinates."""

    height, width = shape[:2]
    if width <= 0 or height <= 0:
        raise ValueError('Image dimensions must be positive')

    roi_width = max(1, int(round(width * clamp(spec.width, 0.01, 1.0))))
    roi_height = max(1, int(round(height * clamp(spec.height, 0.01, 1.0))))

    center_x = int(round(clamp(spec.center_x, 0.0, 1.0) * (width - 1)))
    center_y = int(round(clamp(spec.center_y, 0.0, 1.0) * (height - 1)))

    x0 = center_x - roi_width // 2
    y0 = center_y - roi_height // 2
    x0 = int(clamp(x0, 0, max(0, width - roi_width)))
    y0 = int(clamp(y0, 0, max(0, height - roi_height)))

    return RoiBounds(
        x0=x0,
        y0=y0,
        x1=x0 + roi_width,
        y1=y0 + roi_height,
    )


def extract_roi(
    image: np.ndarray,
    spec: RoiSpec,
) -> tuple[np.ndarray, RoiBounds]:
    """Extract a normalized ROI and return it with its bounds."""

    bounds = roi_bounds(image.shape, spec)
    return image[bounds.y0:bounds.y1, bounds.x0:bounds.x1].copy(), bounds
