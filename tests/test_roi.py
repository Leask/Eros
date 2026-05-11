import numpy as np

from eros.roi import RoiSpec, extract_roi, roi_bounds


def test_center_roi_bounds() -> None:
    bounds = roi_bounds((100, 200), RoiSpec(width=0.25, height=0.20))

    assert bounds.width == 50
    assert bounds.height == 20
    assert 70 <= bounds.x0 <= 80
    assert 39 <= bounds.y0 <= 41


def test_roi_clamps_to_image_edges() -> None:
    image = np.arange(100, dtype=np.uint8).reshape(10, 10)
    roi, bounds = extract_roi(
        image,
        RoiSpec(center_x=0.0, center_y=0.0, width=0.5, height=0.5),
    )

    assert bounds.x0 == 0
    assert bounds.y0 == 0
    assert roi.shape == (5, 5)
    assert roi[0, 0] == image[0, 0]

