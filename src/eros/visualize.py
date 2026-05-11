"""Standalone HTML visualization for analyzer output."""

from __future__ import annotations

import argparse
import csv
import html
import json
from pathlib import Path
from typing import Iterable


Record = dict[str, object]


def load_records(path: Path, input_format: str = 'auto') -> list[Record]:
    """Load analyzer records from JSONL or CSV."""

    chosen_format = detect_format(path, input_format)
    if chosen_format == 'jsonl':
        return load_jsonl(path)
    return load_csv(path)


def detect_format(path: Path, input_format: str) -> str:
    """Resolve an input format from user choice and filename."""

    if input_format != 'auto':
        return input_format
    if path.suffix.lower() == '.csv':
        return 'csv'
    return 'jsonl'


def load_jsonl(path: Path) -> list[Record]:
    """Load JSONL records."""

    records: list[Record] = []
    with path.open('r', encoding='utf-8') as handle:
        for line in handle:
            stripped = line.strip()
            if stripped:
                records.append(json.loads(stripped))
    return records


def load_csv(path: Path) -> list[Record]:
    """Load CSV records and coerce known numeric fields."""

    records: list[Record] = []
    with path.open('r', encoding='utf-8', newline='') as handle:
        reader = csv.DictReader(handle)
        for row in reader:
            records.append({
                key: coerce_csv_value(key, value)
                for key, value in row.items()
            })
    return records


def coerce_csv_value(key: str, value: str) -> object:
    """Coerce CSV strings into useful values."""

    if key == 'updated':
        return value.lower() == 'true'
    try:
        if key in {'frame_index', 'roi_x0', 'roi_y0', 'roi_x1', 'roi_y1'}:
            return int(value)
        return float(value)
    except ValueError:
        return value


def render_html(records: Iterable[Record], title: str = 'Eros Analysis') -> str:
    """Render analyzer records as standalone HTML."""

    record_list = list(records)
    escaped_title = html.escape(title)
    charts = [
        render_chart(
            record_list,
            'disparity_px',
            'Measured disparity px',
            '#2563eb',
        ),
        render_chart(
            record_list,
            'target_offset_px',
            'Target offset px',
            '#dc2626',
        ),
        render_chart(
            record_list,
            'smoothed_offset_px',
            'Smoothed offset px',
            '#16a34a',
        ),
        render_chart(
            record_list,
            'confidence',
            'Confidence',
            '#9333ea',
            y_min=0.0,
            y_max=1.0,
        ),
    ]
    summary = render_summary(record_list)

    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>{escaped_title}</title>
<style>
body {{
    color: #111827;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
    margin: 32px;
}}
.summary {{
    display: grid;
    gap: 8px;
    grid-template-columns: repeat(auto-fit, minmax(180px, 1fr));
    margin: 24px 0;
}}
.metric {{
    border: 1px solid #d1d5db;
    border-radius: 8px;
    padding: 12px;
}}
.metric strong {{
    display: block;
    font-size: 13px;
    font-weight: 600;
}}
.metric span {{
    font-size: 22px;
}}
.chart {{
    margin: 24px 0;
}}
svg {{
    border: 1px solid #d1d5db;
    border-radius: 8px;
    max-width: 100%;
}}
</style>
</head>
<body>
<h1>{escaped_title}</h1>
{summary}
{''.join(charts)}
</body>
</html>
"""


def render_summary(records: list[Record]) -> str:
    """Render summary metrics."""

    count = len(records)
    if count == 0:
        return '<p>No records.</p>'

    duration = float(records[-1].get('time_s', 0.0))
    avg_confidence = average(records, 'confidence')
    offset_min, offset_max = min_max(records, 'smoothed_offset_px')
    disparity_min, disparity_max = min_max(records, 'disparity_px')

    metrics = [
        ('Samples', str(count)),
        ('Duration', f'{duration:.2f}s'),
        ('Avg confidence', f'{avg_confidence:.3f}'),
        ('Disparity range', f'{disparity_min:.2f} .. {disparity_max:.2f}'),
        ('Offset range', f'{offset_min:.2f} .. {offset_max:.2f}'),
    ]
    items = ''.join(
        '<div class="metric">'
        f'<strong>{html.escape(label)}</strong>'
        f'<span>{html.escape(value)}</span>'
        '</div>'
        for label, value in metrics
    )
    return f'<div class="summary">{items}</div>'


def render_chart(
    records: list[Record],
    field: str,
    title: str,
    color: str,
    y_min: float | None = None,
    y_max: float | None = None,
) -> str:
    """Render one SVG line chart."""

    width = 900
    height = 220
    pad_left = 64
    pad_right = 24
    pad_top = 32
    pad_bottom = 36
    plot_width = width - pad_left - pad_right
    plot_height = height - pad_top - pad_bottom

    values = [float(record.get(field, 0.0)) for record in records]
    times = [
        float(record.get('time_s', index))
        for index, record in enumerate(records)
    ]
    if not values:
        return ''

    x_min = min(times)
    x_max = max(times)
    if x_min == x_max:
        x_max = x_min + 1.0

    value_min = min(values) if y_min is None else y_min
    value_max = max(values) if y_max is None else y_max
    if value_min == value_max:
        value_min -= 1.0
        value_max += 1.0
    else:
        padding = (value_max - value_min) * 0.08
        value_min = value_min - padding if y_min is None else value_min
        value_max = value_max + padding if y_max is None else value_max

    points = []
    for time_s, value in zip(times, values, strict=True):
        x = pad_left + (time_s - x_min) / (x_max - x_min) * plot_width
        y = (
            pad_top
            + (value_max - value)
            / (value_max - value_min)
            * plot_height
        )
        points.append(f'{x:.2f},{y:.2f}')

    grid = render_grid(
        width,
        height,
        pad_left,
        pad_right,
        pad_top,
        pad_bottom,
    )
    axis_labels = render_axis_labels(
        value_min,
        value_max,
        x_min,
        x_max,
        width,
        height,
        pad_left,
        pad_bottom,
    )
    escaped_title = html.escape(title)
    return f"""<section class="chart">
<h2>{escaped_title}</h2>
<svg viewBox="0 0 {width} {height}" role="img">
<title>{escaped_title}</title>
{grid}
{axis_labels}
<polyline fill="none" stroke="{color}" stroke-width="2.5"
    points="{' '.join(points)}" />
</svg>
</section>
"""


def render_grid(
    width: int,
    height: int,
    pad_left: int,
    pad_right: int,
    pad_top: int,
    pad_bottom: int,
) -> str:
    """Render background grid lines."""

    right = width - pad_right
    bottom = height - pad_bottom
    lines = [
        f'<line x1="{pad_left}" y1="{pad_top}" x2="{pad_left}" '
        f'y2="{bottom}" stroke="#9ca3af" />',
        f'<line x1="{pad_left}" y1="{bottom}" x2="{right}" '
        f'y2="{bottom}" stroke="#9ca3af" />',
    ]
    for index in range(1, 4):
        y = pad_top + (bottom - pad_top) * index / 4.0
        lines.append(
            f'<line x1="{pad_left}" y1="{y:.2f}" x2="{right}" '
            'y2="{:.2f}" stroke="#e5e7eb" />'.format(y)
        )
    return '\n'.join(lines)


def render_axis_labels(
    value_min: float,
    value_max: float,
    x_min: float,
    x_max: float,
    width: int,
    height: int,
    pad_left: int,
    pad_bottom: int,
) -> str:
    """Render min/max labels."""

    right = width - 24
    bottom = height - pad_bottom
    return f"""
<text x="8" y="38" font-size="12">{value_max:.2f}</text>
<text x="8" y="{bottom}" font-size="12">{value_min:.2f}</text>
<text x="{pad_left}" y="{height - 10}" font-size="12">{x_min:.2f}s</text>
<text x="{right}" y="{height - 10}" font-size="12"
    text-anchor="end">{x_max:.2f}s</text>
"""


def average(records: list[Record], field: str) -> float:
    values = [float(record.get(field, 0.0)) for record in records]
    return sum(values) / len(values) if values else 0.0


def min_max(records: list[Record], field: str) -> tuple[float, float]:
    values = [float(record.get(field, 0.0)) for record in records]
    return (min(values), max(values)) if values else (0.0, 0.0)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description='Render Eros analyzer output as standalone HTML.',
    )
    parser.add_argument('input', type=Path, help='Input JSONL or CSV file.')
    parser.add_argument('output', type=Path, help='Output HTML file.')
    parser.add_argument(
        '--format',
        choices=['auto', 'jsonl', 'csv'],
        default='auto',
        help='Input format.',
    )
    parser.add_argument(
        '--title',
        default='Eros Analysis',
        help='Report title.',
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    records = load_records(args.input, args.format)
    args.output.write_text(
        render_html(records, title=args.title),
        encoding='utf-8',
    )
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
