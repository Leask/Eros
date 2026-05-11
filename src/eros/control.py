"""Offset smoothing and safety control."""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class OffsetControlConfig:
    """Parameters for smoothing a raw offset control signal."""

    alpha: float = 0.25
    deadband_px: float = 0.25
    max_velocity_px_s: float = 48.0
    min_confidence: float = 0.20
    snap_min_confidence: float = 0.75
    snap_first: bool = True


@dataclass(frozen=True)
class OffsetState:
    """Current filtered offset state."""

    offset_px: float
    updated: bool


class OffsetController:
    """Low-pass and rate-limit target stereo offsets."""

    def __init__(self, config: OffsetControlConfig | None = None) -> None:
        self.config = config or OffsetControlConfig()
        self._offset_px = 0.0
        self._time_s: float | None = None
        self._initialized = False

    @property
    def offset_px(self) -> float:
        return self._offset_px

    def update(
        self,
        target_offset_px: float,
        confidence: float,
        time_s: float,
    ) -> OffsetState:
        """Update the filtered offset when confidence is sufficient."""

        if confidence < self.config.min_confidence:
            self._time_s = time_s
            return OffsetState(offset_px=self._offset_px, updated=False)

        if self.config.snap_first and not self._initialized:
            if confidence < self.config.snap_min_confidence:
                self._time_s = time_s
                return OffsetState(offset_px=self._offset_px, updated=False)
            self._offset_px = target_offset_px
            self._time_s = time_s
            self._initialized = True
            return OffsetState(offset_px=self._offset_px, updated=True)

        dt = 0.0 if self._time_s is None else max(0.0, time_s - self._time_s)
        self._time_s = time_s
        self._initialized = True

        delta = target_offset_px - self._offset_px
        if abs(delta) < self.config.deadband_px:
            return OffsetState(offset_px=self._offset_px, updated=False)

        alpha = self.config.alpha * max(0.0, min(1.0, confidence))
        proposed = self._offset_px + alpha * delta

        if dt > 0:
            max_delta = self.config.max_velocity_px_s * dt
            proposed_delta = proposed - self._offset_px
            if abs(proposed_delta) > max_delta:
                proposed = self._offset_px + max_delta * _sign(proposed_delta)

        self._offset_px = proposed
        return OffsetState(offset_px=self._offset_px, updated=True)


def _sign(value: float) -> float:
    return -1.0 if value < 0 else 1.0
