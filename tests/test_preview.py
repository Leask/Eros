import json
from pathlib import Path

import cv2
import numpy as np

from eros.preview import (
    OffsetPoint,
    interpolate_offset,
    render_preview_frame,
    render_preview_video,
    shift_image_horiz,
)
from eros.synthetic import write_synthetic_video


def test_interpolate_offset() -> None:
    points = [
        OffsetPoint(time_s=0.0, offset_px=0.0),
        OffsetPoint(time_s=2.0, offset_px=-10.0),
    ]

    assert interpolate_offset(points, -1.0) == 0.0
    assert interpolate_offset(points, 1.0) == -5.0
    assert interpolate_offset(points, 3.0) == -10.0


def test_shift_image_horiz_positive_shift() -> None:
    image = np.zeros((2, 5, 3), dtype=np.uint8)
    image[:, 1, :] = 255

    shifted = shift_image_horiz(image, 2)

    assert np.all(shifted[:, 3, :] == 255)
    assert np.all(shifted[:, 1, :] == 0)


def test_render_preview_frame_dimensions() -> None:
    left = np.full((20, 30, 3), 40, dtype=np.uint8)
    right = np.full((20, 30, 3), 80, dtype=np.uint8)
    frame = np.concatenate([left, right], axis=1)

    preview = render_preview_frame(
        frame=frame,
        layout='sbs',
        offset_px=-6.0,
        eye_width=15,
    )

    assert preview.shape[:2] == (20, 30)


def test_render_preview_video(tmp_path: Path) -> None:
    video = tmp_path / 'input.mp4'
    analysis = tmp_path / 'analysis.jsonl'
    output = tmp_path / 'preview.mp4'
    write_synthetic_video(
        output=video,
        layout='sbs',
        width=80,
        height=48,
        fps=6.0,
        duration_s=1.0,
        min_disparity=8,
        max_disparity=8,
    )
    analysis.write_text(
        json.dumps({'time_s': 0.0, 'smoothed_offset_px': -8.0}) + '\n'
        + json.dumps({'time_s': 1.0, 'smoothed_offset_px': -8.0}) + '\n',
        encoding='utf-8',
    )

    frames = render_preview_video(
        video_path=video,
        analysis_path=analysis,
        output_path=output,
        layout='sbs',
        start_s=0.0,
        duration_s=0.5,
        output_fps=3.0,
        eye_width=40,
    )

    capture = cv2.VideoCapture(str(output))
    try:
        assert frames > 0
        assert capture.isOpened()
        ok, frame = capture.read()
        assert ok
        assert frame.shape[1] == 80
    finally:
        capture.release()

