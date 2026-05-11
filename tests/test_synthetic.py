from pathlib import Path

import cv2
import numpy as np

from eros.synthetic import (
    compose_stereo_frame,
    disparity_at_time,
    shift_right_from_left,
    write_synthetic_video,
)


def test_shift_right_from_left_positive_disparity() -> None:
    left = np.arange(20, dtype=np.uint8).reshape(2, 10)

    right = shift_right_from_left(left, 3)

    assert np.array_equal(right[:, :7], left[:, 3:])
    assert np.all(right[:, 7:] == 0)


def test_shift_right_from_left_negative_disparity() -> None:
    left = np.arange(20, dtype=np.uint8).reshape(2, 10)

    right = shift_right_from_left(left, -2)

    assert np.array_equal(right[:, 2:], left[:, :8])
    assert np.all(right[:, :2] == 0)


def test_compose_stereo_frame_layouts() -> None:
    left = np.full((2, 3), 1, dtype=np.uint8)
    right = np.full((2, 3), 2, dtype=np.uint8)

    sbs = compose_stereo_frame(left, right, 'sbs')
    tb = compose_stereo_frame(left, right, 'tb')

    assert sbs.shape == (2, 6)
    assert tb.shape == (4, 3)


def test_disparity_schedule_constant_and_linear() -> None:
    assert disparity_at_time(0.0, 1.0, 7, 7) == 7
    assert disparity_at_time(0.5, 1.0, 0, 10, mode='linear') == 5


def test_write_synthetic_video(tmp_path: Path) -> None:
    output = tmp_path / 'synthetic.mp4'

    write_synthetic_video(
        output=output,
        layout='sbs',
        width=96,
        height=54,
        fps=6.0,
        duration_s=0.5,
        min_disparity=5,
        max_disparity=5,
    )

    capture = cv2.VideoCapture(str(output))
    try:
        assert capture.isOpened()
        ok, frame = capture.read()
        assert ok
        assert frame.shape[:2] == (54, 192)
    finally:
        capture.release()

