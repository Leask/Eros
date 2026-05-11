import numpy as np

from eros.disparity import estimate_local_disparity


def make_shifted_pair(
    disparity_px: int,
    height: int = 48,
    width: int = 96,
) -> tuple[np.ndarray, np.ndarray]:
    rng = np.random.default_rng(7)
    left = rng.integers(0, 255, size=(height, width), dtype=np.uint8)
    right = np.zeros_like(left)

    if disparity_px >= 0:
        right[:, :width - disparity_px] = left[:, disparity_px:]
    else:
        shift = -disparity_px
        right[:, shift:] = left[:, :width - shift]

    return left, right


def test_estimates_positive_disparity() -> None:
    left, right = make_shifted_pair(9)

    estimate = estimate_local_disparity(left, right, max_shift=16)

    assert estimate.disparity_px == 9
    assert estimate.confidence > 0.5
    assert estimate.score > 0.9


def test_estimates_negative_disparity() -> None:
    left, right = make_shifted_pair(-6)

    estimate = estimate_local_disparity(left, right, max_shift=16)

    assert estimate.disparity_px == -6
    assert estimate.confidence > 0.5
    assert estimate.score > 0.9


def test_flat_roi_has_zero_confidence() -> None:
    left = np.zeros((32, 32), dtype=np.uint8)
    right = np.zeros((32, 32), dtype=np.uint8)

    estimate = estimate_local_disparity(left, right, max_shift=8)

    assert estimate.confidence == 0.0


def test_coarse_to_fine_estimates_large_disparity() -> None:
    left, right = make_shifted_pair(84, height=96, width=320)

    estimate = estimate_local_disparity(
        left,
        right,
        max_shift=128,
        coarse_scale=0.25,
        refine_radius=16,
    )

    assert estimate.disparity_px == 84
    assert estimate.method == 'coarse-to-fine'
    assert estimate.confidence > 0.5
    assert estimate.search_min_px <= 84 <= estimate.search_max_px


def test_gradient_ncc_estimates_disparity() -> None:
    left, right = make_shifted_pair(11, height=72, width=160)

    estimate = estimate_local_disparity(
        left,
        right,
        max_shift=24,
        matcher='gradient-ncc',
    )

    assert estimate.disparity_px == 11
    assert estimate.matcher == 'gradient-ncc'
    assert estimate.peak_margin > 0.0
