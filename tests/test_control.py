from eros.control import OffsetControlConfig, OffsetController


def test_low_confidence_keeps_previous_offset() -> None:
    controller = OffsetController()

    state = controller.update(20.0, confidence=0.0, time_s=0.0)

    assert state.offset_px == 0.0
    assert state.updated is False


def test_first_confident_update_snaps_to_target() -> None:
    controller = OffsetController()

    state = controller.update(12.0, confidence=1.0, time_s=0.0)

    assert state.offset_px == 12.0
    assert state.updated is True


def test_first_low_confidence_update_does_not_snap() -> None:
    controller = OffsetController()

    state = controller.update(160.0, confidence=0.55, time_s=0.0)

    assert state.offset_px == 0.0
    assert state.updated is False


def test_rate_limit_bounds_large_change() -> None:
    controller = OffsetController(
        OffsetControlConfig(
            alpha=1.0,
            max_velocity_px_s=10.0,
            snap_first=False,
        )
    )

    controller.update(0.0, confidence=1.0, time_s=0.0)
    state = controller.update(100.0, confidence=1.0, time_s=0.5)

    assert state.offset_px == 5.0
