"""Generate sparse monocular-depth tracks for stereo preview playback."""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Protocol, TextIO

import numpy as np

from eros.frame import split_stereo_frame

DEFAULT_MODEL_ID = 'depth-anything/Depth-Anything-V2-Small-hf'


@dataclass(frozen=True)
class DepthTrackConfig:
    """Configuration for sparse depth-track extraction."""

    video: Path
    output: Path
    layout: str = 'sbs'
    interval_s: float = 5.0
    model_id: str = DEFAULT_MODEL_ID
    device: str = 'auto'
    grid_width: int = 64
    grid_height: int = 32
    center_x: float = 0.5
    center_y: float = 0.5
    center_radius: int = 2
    low_percentile: float = 2.0
    high_percentile: float = 98.0
    max_samples: int | None = None
    start_s: float = 0.0
    end_s: float | None = None
    invert: bool = False
    progress: bool = False


@dataclass(frozen=True)
class VideoSample:
    """One sampled left-eye frame from a stereo video."""

    frame_index: int
    time_s: float
    image: np.ndarray


@dataclass(frozen=True)
class DepthRecord:
    """Serializable depth-track record for one sampled time."""

    frame_index: int
    time_s: float
    grid_width: int
    grid_height: int
    low_percentile: float
    high_percentile: float
    raw_min: float
    raw_max: float
    raw_mean: float
    center_mean: float
    center_median: float
    center_p10: float
    center_p90: float
    relative_nearness_grid: list[int]

    def to_json_record(self) -> dict[str, object]:
        return {
            'type': 'depth_sample',
            'frame_index': self.frame_index,
            'time_s': round(self.time_s, 6),
            'grid_width': self.grid_width,
            'grid_height': self.grid_height,
            'low_percentile': self.low_percentile,
            'high_percentile': self.high_percentile,
            'raw_min': self.raw_min,
            'raw_max': self.raw_max,
            'raw_mean': self.raw_mean,
            'center_mean': self.center_mean,
            'center_median': self.center_median,
            'center_p10': self.center_p10,
            'center_p90': self.center_p90,
            'relative_nearness_grid': self.relative_nearness_grid,
        }


class DepthEstimator(Protocol):
    """Protocol used by tests and concrete Hugging Face estimator."""

    model_id: str
    device: str

    def estimate(self, image: np.ndarray, size: tuple[int, int]) -> np.ndarray:
        """Return a depth grid with shape `(height, width)`."""


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description='Generate a sparse JSONL depth track for stereo video.',
    )
    parser.add_argument('video', type=Path, help='Input stereoscopic video.')
    parser.add_argument(
        '--output',
        type=Path,
        required=True,
        help='Output JSONL path.',
    )
    parser.add_argument(
        '--layout',
        default='sbs',
        choices=['sbs', 'tb', 'lr', 'ud', 'ou'],
        help='Stereo packing layout.',
    )
    parser.add_argument(
        '--interval',
        type=float,
        default=5.0,
        help='Sampling interval in seconds.',
    )
    parser.add_argument(
        '--model',
        default=DEFAULT_MODEL_ID,
        help='Hugging Face depth-estimation model id.',
    )
    parser.add_argument(
        '--device',
        default='auto',
        choices=['auto', 'cpu', 'mps', 'cuda'],
        help='Torch device for model inference.',
    )
    parser.add_argument(
        '--grid-width',
        type=int,
        default=64,
        help='Stored depth grid width.',
    )
    parser.add_argument(
        '--grid-height',
        type=int,
        default=32,
        help='Stored depth grid height.',
    )
    parser.add_argument(
        '--center-x',
        type=float,
        default=0.5,
        help='Normalized viewport center X for summary stats.',
    )
    parser.add_argument(
        '--center-y',
        type=float,
        default=0.5,
        help='Normalized viewport center Y for summary stats.',
    )
    parser.add_argument(
        '--center-radius',
        type=int,
        default=2,
        help='Radius, in grid cells, for center summary stats.',
    )
    parser.add_argument(
        '--low-percentile',
        type=float,
        default=2.0,
        help='Low percentile for per-frame robust normalization.',
    )
    parser.add_argument(
        '--high-percentile',
        type=float,
        default=98.0,
        help='High percentile for per-frame robust normalization.',
    )
    parser.add_argument(
        '--start',
        type=float,
        default=0.0,
        help='Start time in seconds.',
    )
    parser.add_argument(
        '--end',
        type=float,
        default=None,
        help='Optional end time in seconds.',
    )
    parser.add_argument(
        '--max-samples',
        type=int,
        default=None,
        help='Maximum sampled frames to process.',
    )
    parser.add_argument(
        '--invert',
        action='store_true',
        help='Invert normalized depth if the model direction is undesired.',
    )
    parser.add_argument(
        '--progress',
        action='store_true',
        help='Print one progress line for each sampled frame.',
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    config = DepthTrackConfig(
        video=args.video,
        output=args.output,
        layout=args.layout,
        interval_s=args.interval,
        model_id=args.model,
        device=args.device,
        grid_width=args.grid_width,
        grid_height=args.grid_height,
        center_x=args.center_x,
        center_y=args.center_y,
        center_radius=args.center_radius,
        low_percentile=args.low_percentile,
        high_percentile=args.high_percentile,
        max_samples=args.max_samples,
        start_s=args.start,
        end_s=args.end,
        invert=args.invert,
        progress=args.progress,
    )

    try:
        estimator = HuggingFaceDepthEstimator(
            model_id=config.model_id,
            device=config.device,
        )
        write_depth_track(config, estimator)
    except DepthTrackError as error:
        print(f'eros-depth-track: {error}', file=sys.stderr)
        return 2

    return 0


def write_depth_track(
    config: DepthTrackConfig,
    estimator: DepthEstimator,
) -> None:
    """Generate and write a JSONL depth track."""

    _validate_config(config)
    config.output.parent.mkdir(parents=True, exist_ok=True)
    with config.output.open('w', encoding='utf-8') as handle:
        write_metadata(config, estimator, handle)
        records = iter_depth_records(config, estimator)
        for record in records:
            handle.write(
                json.dumps(record.to_json_record(), ensure_ascii=False) + '\n'
            )
            if config.progress:
                print(
                    'eros-depth-track: '
                    f'{record.time_s:.3f}s frame {record.frame_index}',
                    file=sys.stderr,
                    flush=True,
                )


def write_metadata(
    config: DepthTrackConfig,
    estimator: DepthEstimator,
    handle: TextIO,
) -> None:
    """Write the JSONL header record."""

    metadata = {
        'type': 'metadata',
        'schema_version': 1,
        'track': 'eros.depth.relative_nearness.v1',
        'source_video': str(config.video),
        'layout': config.layout,
        'eye': 'left',
        'model_id': estimator.model_id,
        'device': estimator.device,
        'interval_s': config.interval_s,
        'grid_width': config.grid_width,
        'grid_height': config.grid_height,
        'center_x': config.center_x,
        'center_y': config.center_y,
        'center_radius': config.center_radius,
        'normalization': 'per-frame percentile',
        'quantization': 'uint10 stored as integer 0..1000',
        'relative_nearness_semantics': 'larger values are treated as nearer',
        'invert': config.invert,
    }
    handle.write(json.dumps(metadata, ensure_ascii=False) + '\n')


def iter_depth_records(
    config: DepthTrackConfig,
    estimator: DepthEstimator,
) -> Iterable[DepthRecord]:
    """Yield depth records for sampled video frames."""

    size = (config.grid_height, config.grid_width)
    for sample in iter_video_samples(config):
        raw_grid = estimator.estimate(sample.image, size=size)
        yield build_depth_record(
            raw_grid=raw_grid,
            sample=sample,
            config=config,
        )


def iter_video_samples(config: DepthTrackConfig) -> Iterable[VideoSample]:
    """Yield left-eye video samples at the configured interval."""

    import cv2

    capture = cv2.VideoCapture(str(config.video))
    if not capture.isOpened():
        raise DepthTrackError(f'Could not open video: {config.video}')

    fps = float(capture.get(cv2.CAP_PROP_FPS) or 0.0)
    if fps <= 0.0:
        fps = 30.0

    frame_count = int(capture.get(cv2.CAP_PROP_FRAME_COUNT) or 0)
    duration_s = frame_count / fps if frame_count > 0 else None
    end_s = config.end_s
    if end_s is None:
        end_s = duration_s

    sample_index = 0
    time_s = max(0.0, config.start_s)
    try:
        while end_s is None or time_s <= end_s + 1e-6:
            if config.max_samples is not None:
                if sample_index >= config.max_samples:
                    break

            capture.set(cv2.CAP_PROP_POS_MSEC, time_s * 1000.0)
            ok, frame = capture.read()
            if not ok:
                break

            frame_index = int(round(time_s * fps))
            views = split_stereo_frame(frame, config.layout)
            yield VideoSample(
                frame_index=frame_index,
                time_s=time_s,
                image=views.left,
            )
            sample_index += 1
            time_s += config.interval_s
    finally:
        capture.release()


def build_depth_record(
    raw_grid: np.ndarray,
    sample: VideoSample,
    config: DepthTrackConfig,
) -> DepthRecord:
    """Normalize one depth grid and build a JSONL-ready record."""

    if raw_grid.shape != (config.grid_height, config.grid_width):
        raise DepthTrackError(
            'Depth estimator returned '
            f'{raw_grid.shape}, expected '
            f'{(config.grid_height, config.grid_width)}'
        )

    grid = raw_grid.astype(np.float32, copy=False)
    finite = grid[np.isfinite(grid)]
    if finite.size == 0:
        raise DepthTrackError('Depth estimator returned no finite values')

    low = float(np.percentile(finite, config.low_percentile))
    high = float(np.percentile(finite, config.high_percentile))
    denom = max(1e-6, high - low)
    normalized = np.clip((grid - low) / denom, 0.0, 1.0)
    if config.invert:
        normalized = 1.0 - normalized

    center_values = extract_center_values(
        normalized,
        center_x=config.center_x,
        center_y=config.center_y,
        radius=config.center_radius,
    )
    quantized = np.rint(normalized * 1000.0).astype(np.uint16)

    return DepthRecord(
        frame_index=sample.frame_index,
        time_s=sample.time_s,
        grid_width=config.grid_width,
        grid_height=config.grid_height,
        low_percentile=low,
        high_percentile=high,
        raw_min=float(np.min(finite)),
        raw_max=float(np.max(finite)),
        raw_mean=float(np.mean(finite)),
        center_mean=float(np.mean(center_values)),
        center_median=float(np.median(center_values)),
        center_p10=float(np.percentile(center_values, 10.0)),
        center_p90=float(np.percentile(center_values, 90.0)),
        relative_nearness_grid=quantized.reshape(-1).astype(int).tolist(),
    )


def extract_center_values(
    grid: np.ndarray,
    center_x: float,
    center_y: float,
    radius: int,
) -> np.ndarray:
    """Extract a center patch from a normalized depth grid."""

    height, width = grid.shape
    x = int(round(np.clip(center_x, 0.0, 1.0) * float(width - 1)))
    y = int(round(np.clip(center_y, 0.0, 1.0) * float(height - 1)))
    patch_radius = max(0, int(radius))
    x0 = max(0, x - patch_radius)
    x1 = min(width, x + patch_radius + 1)
    y0 = max(0, y - patch_radius)
    y1 = min(height, y + patch_radius + 1)
    return grid[y0:y1, x0:x1].reshape(-1)


class HuggingFaceDepthEstimator:
    """Depth estimator backed by Transformers and PyTorch."""

    def __init__(self, model_id: str, device: str = 'auto') -> None:
        try:
            import torch
            from PIL import Image
            from transformers import AutoImageProcessor
            from transformers import AutoModelForDepthEstimation
        except ImportError as error:
            raise DepthTrackError(
                'Depth generation requires the optional depth dependencies. '
                'Install with `python3 -m pip install -e .[depth]`.'
            ) from error

        self.model_id = model_id
        self._torch = torch
        self._image_cls = Image
        self.device = select_torch_device(torch, device)
        self.processor = AutoImageProcessor.from_pretrained(model_id)
        self.model = AutoModelForDepthEstimation.from_pretrained(model_id)
        self.model.to(self.device)
        self.model.eval()

    def estimate(self, image: np.ndarray, size: tuple[int, int]) -> np.ndarray:
        """Return a depth grid with shape `(height, width)`."""

        import cv2

        torch = self._torch
        rgb = cv2.cvtColor(image, cv2.COLOR_BGR2RGB)
        pil_image = self._image_cls.fromarray(rgb)
        inputs = self.processor(images=pil_image, return_tensors='pt')
        inputs = {
            key: value.to(self.device)
            for key, value in inputs.items()
        }
        with torch.inference_mode():
            outputs = self.model(**inputs)
            depth = self._post_process_depth(outputs, pil_image)
            resized = torch.nn.functional.interpolate(
                depth,
                size=size,
                mode='bicubic',
                align_corners=False,
            )
        return resized.squeeze().detach().cpu().numpy()

    def _post_process_depth(self, outputs: object, image: object) -> object:
        post_process = getattr(
            self.processor,
            'post_process_depth_estimation',
            None,
        )
        if post_process is None:
            return outputs.predicted_depth.unsqueeze(1)

        height = getattr(image, 'height')
        width = getattr(image, 'width')
        try:
            processed = post_process(
                outputs,
                source_sizes=[(height, width)],
            )
        except TypeError:
            processed = post_process(
                outputs,
                target_sizes=[(height, width)],
            )
        return processed[0]['predicted_depth'].unsqueeze(0).unsqueeze(0)


def select_torch_device(torch: object, requested: str) -> str:
    """Select an inference device for PyTorch."""

    if requested != 'auto':
        return requested

    backends = getattr(torch, 'backends', None)
    mps = getattr(backends, 'mps', None)
    if mps is not None and mps.is_available():
        return 'mps'

    cuda = getattr(torch, 'cuda', None)
    if cuda is not None and cuda.is_available():
        return 'cuda'

    return 'cpu'


def _validate_config(config: DepthTrackConfig) -> None:
    if config.interval_s <= 0.0:
        raise DepthTrackError('Sampling interval must be positive')
    if config.grid_width <= 0 or config.grid_height <= 0:
        raise DepthTrackError('Grid dimensions must be positive')
    if config.low_percentile >= config.high_percentile:
        raise DepthTrackError('Low percentile must be below high percentile')
    if not config.video.exists():
        raise DepthTrackError(f'Input video does not exist: {config.video}')


class DepthTrackError(RuntimeError):
    """User-facing depth-track generation error."""


if __name__ == '__main__':
    raise SystemExit(main())
