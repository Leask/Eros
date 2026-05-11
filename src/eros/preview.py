"""Preview renderer for applying analyzed stereo offsets to video."""

from __future__ import annotations

import argparse
import json
from dataclasses import dataclass
from pathlib import Path

import cv2
import numpy as np

from eros.frame import normalize_layout, split_stereo_frame
from eros.synthetic import compose_stereo_frame


@dataclass(frozen=True)
class OffsetPoint:
    """One timestamped offset control sample."""

    time_s: float
    offset_px: float


def load_offset_points(
    path: Path,
    field: str = 'smoothed_offset_px',
) -> list[OffsetPoint]:
    """Load timestamped offsets from analyzer JSONL."""

    points: list[OffsetPoint] = []
    with path.open('r', encoding='utf-8') as handle:
        for line in handle:
            stripped = line.strip()
            if not stripped:
                continue
            record = json.loads(stripped)
            points.append(
                OffsetPoint(
                    time_s=float(record.get('time_s', 0.0)),
                    offset_px=float(record.get(field, 0.0)),
                )
            )

    points.sort(key=lambda point: point.time_s)
    return points


def interpolate_offset(points: list[OffsetPoint], time_s: float) -> float:
    """Linearly interpolate an offset curve."""

    if not points:
        return 0.0
    if time_s <= points[0].time_s:
        return points[0].offset_px
    if time_s >= points[-1].time_s:
        return points[-1].offset_px

    for index in range(1, len(points)):
        prev = points[index - 1]
        current = points[index]
        if time_s <= current.time_s:
            span = current.time_s - prev.time_s
            if span <= 0.0:
                return current.offset_px
            ratio = (time_s - prev.time_s) / span
            return prev.offset_px + ratio * (current.offset_px - prev.offset_px)

    return points[-1].offset_px


def shift_image_horiz(image: np.ndarray, shift_px: float) -> np.ndarray:
    """Shift an image horizontally with black fill."""

    matrix = np.array(
        [[1.0, 0.0, float(shift_px)], [0.0, 1.0, 0.0]],
        dtype=np.float32,
    )
    return cv2.warpAffine(
        image,
        matrix,
        (image.shape[1], image.shape[0]),
        flags=cv2.INTER_LINEAR,
        borderMode=cv2.BORDER_CONSTANT,
        borderValue=0,
    )


def resize_eye(image: np.ndarray, eye_width: int) -> np.ndarray:
    """Resize one eye view to a target width while preserving aspect ratio."""

    if eye_width <= 0:
        raise ValueError('eye_width must be positive')
    scale = eye_width / float(image.shape[1])
    eye_height = max(1, int(round(image.shape[0] * scale)))
    return cv2.resize(
        image,
        (eye_width, eye_height),
        interpolation=cv2.INTER_AREA,
    )


def render_preview_frame(
    frame: np.ndarray,
    layout: str,
    offset_px: float,
    eye_width: int,
) -> np.ndarray:
    """Render a stacked original/adjusted preview frame."""

    canonical = normalize_layout(layout)
    views = split_stereo_frame(frame, canonical)
    original_eye_width = views.left.shape[1]
    left = resize_eye(views.left, eye_width)
    right = resize_eye(views.right, eye_width)

    scaled_offset = offset_px * eye_width / float(max(1, original_eye_width))
    # Analyzer offset is the UV correction. To visually align the right image,
    # translate pixels in the opposite direction.
    adjusted_right = shift_image_horiz(right, -scaled_offset)

    original = compose_stereo_frame(left, right, canonical)
    adjusted = compose_stereo_frame(left, adjusted_right, canonical)
    annotate(original, 'original')
    annotate(adjusted, f'adjusted offset={offset_px:.1f}px')
    return np.concatenate([original, adjusted], axis=0)


def annotate(image: np.ndarray, text: str) -> None:
    """Draw a small label on a preview image."""

    cv2.putText(
        image,
        text,
        (12, 28),
        cv2.FONT_HERSHEY_SIMPLEX,
        0.7,
        (255, 255, 255),
        2,
        cv2.LINE_AA,
    )
    cv2.putText(
        image,
        text,
        (12, 28),
        cv2.FONT_HERSHEY_SIMPLEX,
        0.7,
        (0, 0, 0),
        1,
        cv2.LINE_AA,
    )


def render_preview_video(
    video_path: Path,
    analysis_path: Path,
    output_path: Path,
    layout: str = 'sbs',
    start_s: float = 0.0,
    duration_s: float = 10.0,
    output_fps: float = 12.0,
    eye_width: int = 640,
    offset_field: str = 'smoothed_offset_px',
) -> int:
    """Render an MP4 preview and return the number of output frames."""

    points = load_offset_points(analysis_path, offset_field)
    capture = cv2.VideoCapture(str(video_path))
    if not capture.isOpened():
        raise RuntimeError(f'Could not open video: {video_path}')

    source_fps = float(capture.get(cv2.CAP_PROP_FPS) or 0.0)
    if source_fps <= 0.0:
        source_fps = output_fps

    start_frame = max(0, int(round(start_s * source_fps)))
    end_s = start_s + max(0.0, duration_s)
    end_frame = int(round(end_s * source_fps))
    step = max(1, int(round(source_fps / max(0.001, output_fps))))
    writer: cv2.VideoWriter | None = None
    output_frames = 0

    try:
        capture.set(cv2.CAP_PROP_POS_FRAMES, start_frame)
        frame_index = start_frame
        while frame_index <= end_frame:
            ok, frame = capture.read()
            if not ok:
                break

            if (frame_index - start_frame) % step == 0:
                time_s = frame_index / source_fps
                offset_px = interpolate_offset(points, time_s)
                preview = render_preview_frame(
                    frame=frame,
                    layout=layout,
                    offset_px=offset_px,
                    eye_width=eye_width,
                )
                if writer is None:
                    writer = open_writer(
                        output_path,
                        frame=preview,
                        output_fps=output_fps,
                    )
                writer.write(preview)
                output_frames += 1

            frame_index += 1
    finally:
        capture.release()
        if writer is not None:
            writer.release()

    return output_frames


def open_writer(
    output_path: Path,
    frame: np.ndarray,
    output_fps: float,
) -> cv2.VideoWriter:
    """Open a video writer matching the preview frame size."""

    output_path.parent.mkdir(parents=True, exist_ok=True)
    fourcc = cv2.VideoWriter_fourcc(*'mp4v')
    writer = cv2.VideoWriter(
        str(output_path),
        fourcc,
        output_fps,
        (frame.shape[1], frame.shape[0]),
        True,
    )
    if not writer.isOpened():
        raise RuntimeError(f'Could not open video writer: {output_path}')
    return writer


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description='Render a low-resolution stereo offset preview video.',
    )
    parser.add_argument('video', type=Path, help='Input stereoscopic video.')
    parser.add_argument('analysis', type=Path, help='Analyzer JSONL file.')
    parser.add_argument('output', type=Path, help='Output MP4 preview.')
    parser.add_argument(
        '--layout',
        default='sbs',
        choices=['sbs', 'tb', 'lr', 'ud', 'ou'],
        help='Stereo packing layout.',
    )
    parser.add_argument('--start', type=float, default=0.0, help='Start time.')
    parser.add_argument(
        '--duration',
        type=float,
        default=10.0,
        help='Preview duration in seconds.',
    )
    parser.add_argument(
        '--fps',
        type=float,
        default=12.0,
        help='Preview output frame rate.',
    )
    parser.add_argument(
        '--eye-width',
        type=int,
        default=640,
        help='Preview width for each eye view.',
    )
    parser.add_argument(
        '--offset-field',
        default='smoothed_offset_px',
        help='JSONL offset field to apply.',
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    frames = render_preview_video(
        video_path=args.video,
        analysis_path=args.analysis,
        output_path=args.output,
        layout=args.layout,
        start_s=args.start,
        duration_s=args.duration,
        output_fps=args.fps,
        eye_width=args.eye_width,
        offset_field=args.offset_field,
    )
    print(f'wrote {frames} preview frames to {args.output}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

