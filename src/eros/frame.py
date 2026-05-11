"""Stereo frame splitting helpers."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal

import numpy as np

StereoLayout = Literal['sbs', 'tb']


@dataclass(frozen=True)
class StereoViews:
    """Left and right images extracted from a stereo container frame."""

    left: np.ndarray
    right: np.ndarray


def normalize_layout(layout: str) -> StereoLayout:
    """Return the canonical layout name."""

    normalized = layout.strip().lower().replace('_', '-')
    sbs_aliases = {'sbs', 'lr', 'left-right', 'side-by-side'}
    tb_aliases = {'tb', 'ud', 'ou', 'over-under', 'top-bottom'}

    if normalized in sbs_aliases:
        return 'sbs'
    if normalized in tb_aliases:
        return 'tb'

    raise ValueError(f'Unsupported stereo layout: {layout!r}')


def split_stereo_frame(frame: np.ndarray, layout: str) -> StereoViews:
    """Split an SBS or TB frame into left and right eye images."""

    canonical = normalize_layout(layout)
    if frame.ndim not in (2, 3):
        raise ValueError('Frame must be a 2D or 3D array')

    height, width = frame.shape[:2]
    if canonical == 'sbs':
        if width < 2:
            raise ValueError('SBS frame is too narrow')
        midpoint = width // 2
        return StereoViews(
            left=frame[:, :midpoint].copy(),
            right=frame[:, midpoint:midpoint * 2].copy(),
        )

    if height < 2:
        raise ValueError('TB frame is too short')
    midpoint = height // 2
    return StereoViews(
        left=frame[:midpoint, :].copy(),
        right=frame[midpoint:midpoint * 2, :].copy(),
    )

