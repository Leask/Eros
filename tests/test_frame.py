import numpy as np
import pytest

from eros.frame import normalize_layout, split_stereo_frame


def test_normalize_layout_aliases() -> None:
    assert normalize_layout('sbs') == 'sbs'
    assert normalize_layout('left-right') == 'sbs'
    assert normalize_layout('ou') == 'tb'
    assert normalize_layout('top-bottom') == 'tb'


def test_split_sbs_frame() -> None:
    left = np.full((4, 5), 1, dtype=np.uint8)
    right = np.full((4, 5), 2, dtype=np.uint8)
    frame = np.concatenate([left, right], axis=1)

    views = split_stereo_frame(frame, 'sbs')

    assert np.array_equal(views.left, left)
    assert np.array_equal(views.right, right)


def test_split_tb_frame() -> None:
    left = np.full((4, 5), 1, dtype=np.uint8)
    right = np.full((4, 5), 2, dtype=np.uint8)
    frame = np.concatenate([left, right], axis=0)

    views = split_stereo_frame(frame, 'tb')

    assert np.array_equal(views.left, left)
    assert np.array_equal(views.right, right)


def test_unknown_layout_raises() -> None:
    with pytest.raises(ValueError):
        normalize_layout('checkerboard')

