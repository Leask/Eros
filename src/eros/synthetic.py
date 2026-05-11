"""Synthetic stereoscopic video generation for repeatable MVP checks."""

from __future__ import annotations

import argparse
import math
from pathlib import Path

import cv2
import numpy as np

from eros.frame import normalize_layout


def make_texture(
    width: int,
    height: int,
    seed: int = 1,
) -> np.ndarray:
    """Create a textured grayscale image with enough matching features."""

    rng = np.random.default_rng(seed)
    image = rng.integers(0, 255, size=(height, width), dtype=np.uint8)

    for index in range(16):
        x = int(rng.integers(0, max(1, width - 40)))
        y = int(rng.integers(0, max(1, height - 40)))
        radius = int(rng.integers(8, 28))
        value = int(40 + (index * 37) % 180)
        cv2.circle(image, (x, y), radius, value, thickness=-1)

    return cv2.GaussianBlur(image, (3, 3), 0)


def shift_right_from_left(left: np.ndarray, disparity_px: int) -> np.ndarray:
    """Create the right view for a known `x_left - x_right` disparity."""

    right = np.zeros_like(left)
    width = left.shape[1]
    disparity = int(disparity_px)

    if disparity >= 0:
        if disparity < width:
            right[:, :width - disparity] = left[:, disparity:]
    else:
        shift = -disparity
        if shift < width:
            right[:, shift:] = left[:, :width - shift]

    return right


def compose_stereo_frame(
    left: np.ndarray,
    right: np.ndarray,
    layout: str,
) -> np.ndarray:
    """Pack left and right views into an SBS or TB container frame."""

    canonical = normalize_layout(layout)
    if canonical == 'sbs':
        return np.concatenate([left, right], axis=1)
    return np.concatenate([left, right], axis=0)


def disparity_at_time(
    time_s: float,
    duration_s: float,
    min_disparity: int,
    max_disparity: int,
    mode: str = 'sine',
) -> int:
    """Return synthetic disparity for a frame time."""

    if min_disparity == max_disparity:
        return int(min_disparity)

    progress = 0.0 if duration_s <= 0 else time_s / duration_s
    progress = max(0.0, min(1.0, progress))

    if mode == 'linear':
        value = min_disparity + progress * (max_disparity - min_disparity)
    elif mode == 'step':
        midpoint = (min_disparity + max_disparity) * 0.5
        value = min_disparity if progress < 0.5 else midpoint
        value = max_disparity if progress >= 0.75 else value
    else:
        phase = (math.sin(progress * math.tau - math.pi / 2.0) + 1.0) * 0.5
        value = min_disparity + phase * (max_disparity - min_disparity)

    return int(round(value))


def write_synthetic_video(
    output: Path,
    layout: str = 'sbs',
    width: int = 320,
    height: int = 180,
    fps: float = 24.0,
    duration_s: float = 4.0,
    min_disparity: int = 4,
    max_disparity: int = 18,
    mode: str = 'sine',
    seed: int = 1,
) -> None:
    """Write a synthetic SBS/TB video to disk."""

    canonical = normalize_layout(layout)
    frame_count = max(1, int(round(fps * duration_s)))
    texture_width = width + abs(min_disparity) + abs(max_disparity) + 32
    texture = make_texture(texture_width, height, seed=seed)

    if canonical == 'sbs':
        output_size = (width * 2, height)
    else:
        output_size = (width, height * 2)

    fourcc = cv2.VideoWriter_fourcc(*'mp4v')
    writer = cv2.VideoWriter(str(output), fourcc, fps, output_size, True)
    if not writer.isOpened():
        raise RuntimeError(f'Could not open video writer: {output}')

    try:
        for frame_index in range(frame_count):
            time_s = frame_index / fps
            disparity = disparity_at_time(
                time_s=time_s,
                duration_s=duration_s,
                min_disparity=min_disparity,
                max_disparity=max_disparity,
                mode=mode,
            )
            pan = frame_index % max(1, texture_width - width)
            left_gray = texture[:, pan:pan + width]
            right_gray = shift_right_from_left(left_gray, disparity)
            frame_gray = compose_stereo_frame(left_gray, right_gray, canonical)
            frame_bgr = cv2.cvtColor(frame_gray, cv2.COLOR_GRAY2BGR)
            writer.write(frame_bgr)
    finally:
        writer.release()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description='Generate synthetic SBS/TB videos with known disparity.',
    )
    parser.add_argument('output', type=Path, help='Output video path.')
    parser.add_argument(
        '--layout',
        default='sbs',
        choices=['sbs', 'tb', 'lr', 'ud', 'ou'],
        help='Stereo packing layout.',
    )
    parser.add_argument('--width', type=int, default=320, help='Eye width.')
    parser.add_argument('--height', type=int, default=180, help='Eye height.')
    parser.add_argument('--fps', type=float, default=24.0, help='Frame rate.')
    parser.add_argument(
        '--duration',
        type=float,
        default=4.0,
        help='Duration in seconds.',
    )
    parser.add_argument(
        '--min-disparity',
        type=int,
        default=4,
        help='Minimum disparity in pixels.',
    )
    parser.add_argument(
        '--max-disparity',
        type=int,
        default=18,
        help='Maximum disparity in pixels.',
    )
    parser.add_argument(
        '--mode',
        choices=['sine', 'linear', 'step'],
        default='sine',
        help='Disparity schedule.',
    )
    parser.add_argument('--seed', type=int, default=1, help='Texture seed.')
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    write_synthetic_video(
        output=args.output,
        layout=args.layout,
        width=args.width,
        height=args.height,
        fps=args.fps,
        duration_s=args.duration,
        min_disparity=args.min_disparity,
        max_disparity=args.max_disparity,
        mode=args.mode,
        seed=args.seed,
    )
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

