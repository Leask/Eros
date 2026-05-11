"""Command-line interface for the Phase 0 analyzer."""

from __future__ import annotations

import argparse
import csv
import json
import sys
from pathlib import Path
from typing import Iterable, TextIO

import cv2

from eros.analyzer import AnalyzerConfig, FrameAnalysis, analyze_frame
from eros.control import OffsetControlConfig, OffsetController
from eros.roi import RoiSpec


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description='Analyze local stereo disparity for SBS/TB videos.',
    )
    parser.add_argument('video', type=Path, help='Input stereoscopic video.')
    parser.add_argument(
        '--layout',
        default='sbs',
        choices=['sbs', 'tb', 'lr', 'ud', 'ou'],
        help='Stereo packing layout.',
    )
    parser.add_argument(
        '--interval',
        type=float,
        default=0.25,
        help='Sampling interval in seconds.',
    )
    parser.add_argument(
        '--center-x',
        type=float,
        default=0.5,
        help='Normalized viewport center X.',
    )
    parser.add_argument(
        '--center-y',
        type=float,
        default=0.5,
        help='Normalized viewport center Y.',
    )
    parser.add_argument(
        '--roi-width',
        type=float,
        default=0.30,
        help='Normalized ROI width.',
    )
    parser.add_argument(
        '--roi-height',
        type=float,
        default=0.30,
        help='Normalized ROI height.',
    )
    parser.add_argument(
        '--max-shift',
        type=int,
        default=64,
        help='Maximum horizontal disparity search in pixels.',
    )
    parser.add_argument(
        '--roi-grid',
        type=int,
        default=3,
        help='Odd-sized ROI sample grid around viewport center.',
    )
    parser.add_argument(
        '--roi-stride',
        type=float,
        default=0.50,
        help='Spacing between ROI sample centers, in ROI-size units.',
    )
    parser.add_argument(
        '--min-sample-confidence',
        type=float,
        default=0.05,
        help='Minimum confidence for a local ROI sample to be aggregated.',
    )
    parser.add_argument(
        '--keep-boundary-samples',
        action='store_true',
        help='Keep ROI samples that hit the disparity search boundary.',
    )
    parser.add_argument(
        '--matcher-scale',
        type=float,
        default=0.25,
        help='Coarse matcher scale. Use 1.0 for full-resolution search.',
    )
    parser.add_argument(
        '--matcher',
        choices=['ncc', 'gradient-ncc'],
        default='ncc',
        help='Local ROI matching feature.',
    )
    parser.add_argument(
        '--refine-radius',
        type=int,
        default=24,
        help='Full-resolution refinement radius around coarse disparity.',
    )
    parser.add_argument(
        '--format',
        choices=['jsonl', 'csv'],
        default='jsonl',
        help='Output format.',
    )
    parser.add_argument(
        '--output',
        type=Path,
        default=None,
        help='Output path. Defaults to stdout.',
    )
    parser.add_argument(
        '--max-frames',
        type=int,
        default=None,
        help='Maximum number of sampled frames to analyze.',
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    config = AnalyzerConfig(
        layout=args.layout,
        roi=RoiSpec(
            center_x=args.center_x,
            center_y=args.center_y,
            width=args.roi_width,
            height=args.roi_height,
        ),
        max_shift=args.max_shift,
        roi_grid=args.roi_grid,
        roi_stride=args.roi_stride,
        min_sample_confidence=args.min_sample_confidence,
        reject_boundary_samples=not args.keep_boundary_samples,
        matcher_scale=args.matcher_scale,
        refine_radius=args.refine_radius,
        matcher=args.matcher,
    )
    controller = OffsetController(OffsetControlConfig())

    try:
        records = analyze_video(args, config, controller)
        with _open_output(args.output) as handle:
            write_results(records, handle, args.format)
    except ErosCliError as error:
        print(f'eros-analyze: {error}', file=sys.stderr)
        return 2

    return 0


def analyze_video(
    args: argparse.Namespace,
    config: AnalyzerConfig,
    controller: OffsetController,
) -> list[FrameAnalysis]:
    capture = cv2.VideoCapture(str(args.video))
    if not capture.isOpened():
        raise ErosCliError(f'Could not open video: {args.video}')

    fps = float(capture.get(cv2.CAP_PROP_FPS) or 0.0)
    if fps <= 0.0:
        fps = 30.0

    step = max(1, int(round(fps * max(0.001, args.interval))))
    records: list[FrameAnalysis] = []
    frame_index = 0

    try:
        while True:
            ok, frame = capture.read()
            if not ok:
                break

            if frame_index % step == 0:
                time_s = frame_index / fps
                records.append(
                    analyze_frame(
                        frame=frame,
                        frame_index=frame_index,
                        time_s=time_s,
                        config=config,
                        controller=controller,
                    )
                )
                if args.max_frames is not None:
                    if len(records) >= args.max_frames:
                        break

            frame_index += 1
    finally:
        capture.release()

    return records


def write_results(
    records: Iterable[FrameAnalysis],
    handle: TextIO,
    output_format: str,
) -> None:
    record_list = [record.to_record() for record in records]
    if output_format == 'jsonl':
        for record in record_list:
            handle.write(json.dumps(record, ensure_ascii=False) + '\n')
        return

    fieldnames = [
        'frame_index',
        'time_s',
        'disparity_px',
        'target_offset_px',
        'smoothed_offset_px',
        'offset_fraction',
        'confidence',
        'score',
        'second_score',
        'peak_margin',
        'texture',
        'sample_count',
        'accepted_samples',
        'boundary_samples',
        'accepted_weight_ratio',
        'boundary_ratio',
        'updated',
        'roi_x0',
        'roi_y0',
        'roi_x1',
        'roi_y1',
    ]
    writer = csv.DictWriter(
        handle,
        fieldnames=fieldnames,
        extrasaction='ignore',
    )
    writer.writeheader()
    for record in record_list:
        roi = record.pop('roi')
        record.update({
            'roi_x0': roi['x0'],
            'roi_y0': roi['y0'],
            'roi_x1': roi['x1'],
            'roi_y1': roi['y1'],
        })
        writer.writerow(record)


class ErosCliError(RuntimeError):
    """CLI-level error with a user-facing message."""


class _NullContext:
    def __init__(self, handle: TextIO) -> None:
        self.handle = handle

    def __enter__(self) -> TextIO:
        return self.handle

    def __exit__(self, *args: object) -> None:
        return None


def _open_output(path: Path | None) -> _NullContext | TextIO:
    if path is None:
        return _NullContext(sys.stdout)
    return path.open('w', encoding='utf-8', newline='')


if __name__ == '__main__':
    raise SystemExit(main())
