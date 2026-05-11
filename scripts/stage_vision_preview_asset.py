"""Stage a single SBS/TB frame for the visionOS stereo preview app."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import cv2

from eros.frame import normalize_layout, split_stereo_frame
from eros.preview import interpolate_offset, load_offset_points
from eros.preview import resize_eye
from eros.synthetic import compose_stereo_frame


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description='Stage a still stereo frame for ErosVisionPreview.'
    )
    parser.add_argument('video', type=Path)
    parser.add_argument(
        'output_dir',
        type=Path,
        nargs='?',
        default=Path('apps/ErosVisionPreview/PreviewAssets'),
    )
    parser.add_argument('--analysis', type=Path)
    parser.add_argument('--layout', default='sbs')
    parser.add_argument('--time', type=float, default=10.0)
    parser.add_argument('--eye-width', type=int, default=1024)
    parser.add_argument(
        '--offset-field',
        default='smoothed_offset_px',
    )
    return parser.parse_args()


def read_frame(video_path: Path, time_s: float) -> tuple[object, float]:
    capture = cv2.VideoCapture(str(video_path))
    if not capture.isOpened():
        raise RuntimeError(f'Could not open video: {video_path}')

    try:
        fps = float(capture.get(cv2.CAP_PROP_FPS) or 0.0)
        if fps <= 0.0:
            fps = 30.0
        frame_index = max(0, int(round(time_s * fps)))
        capture.set(cv2.CAP_PROP_POS_FRAMES, frame_index)
        ok, frame = capture.read()
        if not ok:
            raise RuntimeError(f'Could not read frame at {time_s:.3f}s')
        actual_time_s = frame_index / fps
        return frame, actual_time_s
    finally:
        capture.release()


def load_offset(
    analysis_path: Path | None,
    time_s: float,
    offset_field: str,
) -> float:
    if analysis_path is None:
        return 0.0
    points = load_offset_points(analysis_path, field=offset_field)
    return interpolate_offset(points, time_s)


def main() -> None:
    args = parse_args()
    layout = normalize_layout(args.layout)
    frame, actual_time_s = read_frame(args.video, args.time)
    views = split_stereo_frame(frame, layout)

    left = resize_eye(views.left, args.eye_width)
    right = resize_eye(views.right, args.eye_width)
    staged = compose_stereo_frame(left, right, layout)

    args.output_dir.mkdir(parents=True, exist_ok=True)
    frame_path = args.output_dir / 'StereoFrame.png'
    if not cv2.imwrite(str(frame_path), staged):
        raise RuntimeError(f'Could not write staged frame: {frame_path}')

    source_offset = load_offset(
        args.analysis,
        actual_time_s,
        args.offset_field,
    )
    scale = left.shape[1] / float(max(1, views.left.shape[1]))
    config = {
        'sourceName': args.video.name,
        'layout': layout,
        'timeS': actual_time_s,
        'offsetPx': source_offset * scale,
        'sourceOffsetPx': source_offset,
        'eyeWidth': float(left.shape[1]),
        'eyeHeight': float(left.shape[0]),
    }
    config_path = args.output_dir / 'Config.json'
    config_path.write_text(
        json.dumps(config, indent=2, sort_keys=True),
        encoding='utf-8',
    )

    print(f'wrote {frame_path}')
    print(f'wrote {config_path}')
    print(f'offset_px={config["offsetPx"]:.3f}')


if __name__ == '__main__':
    main()
