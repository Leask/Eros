from pathlib import Path

import numpy as np

from eros.depth_track import DepthRecord
from eros.depth_track import DepthTrackConfig
from eros.depth_track import VideoSample
from eros.depth_track import build_depth_record
from eros.depth_track import extract_center_values


def test_extract_center_values_clamps_to_grid() -> None:
    grid = np.arange(16, dtype=np.float32).reshape(4, 4)

    values = extract_center_values(
        grid,
        center_x=1.0,
        center_y=1.0,
        radius=1,
    )

    assert values.tolist() == [10.0, 11.0, 14.0, 15.0]


def test_build_depth_record_quantizes_grid() -> None:
    config = DepthTrackConfig(
        video=Path('input.mp4'),
        output=Path('depth.jsonl'),
        grid_width=4,
        grid_height=2,
        low_percentile=0.0,
        high_percentile=100.0,
        center_radius=0,
    )
    sample = VideoSample(
        frame_index=120,
        time_s=2.0,
        image=np.zeros((2, 4, 3), dtype=np.uint8),
    )
    raw_grid = np.array(
        [
            [0.0, 1.0, 2.0, 3.0],
            [4.0, 5.0, 6.0, 7.0],
        ],
        dtype=np.float32,
    )

    record = build_depth_record(raw_grid, sample, config)

    assert isinstance(record, DepthRecord)
    assert record.frame_index == 120
    assert record.time_s == 2.0
    assert record.relative_nearness_grid == [
        0,
        143,
        286,
        429,
        571,
        714,
        857,
        1000,
    ]
    assert record.center_median == np.float32(2.0 / 7.0)
