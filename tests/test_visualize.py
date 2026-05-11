import json
from pathlib import Path

from eros.visualize import load_records, render_html


def sample_records() -> list[dict[str, object]]:
    return [
        {
            'frame_index': 0,
            'time_s': 0.0,
            'disparity_px': 8.0,
            'target_offset_px': -8.0,
            'smoothed_offset_px': -8.0,
            'offset_fraction': -0.05,
            'confidence': 0.9,
            'score': 0.95,
            'second_score': 0.2,
            'peak_margin': 0.75,
            'texture': 40.0,
            'roi': {'x0': 1, 'y0': 2, 'x1': 3, 'y1': 4},
            'sample_count': 1,
            'accepted_samples': 1,
            'boundary_samples': 0,
            'accepted_weight_ratio': 1.0,
            'boundary_ratio': 0.0,
            'samples': [
                {
                    'center_x': 0.5,
                    'center_y': 0.5,
                    'disparity_px': 8.0,
                    'confidence': 0.9,
                    'combined_weight': 0.9,
                    'matcher': 'ncc',
                    'method': 'full',
                    'peak_margin': 0.75,
                    'coarse_disparity_px': 0.0,
                    'search_min_px': -16,
                    'search_max_px': 16,
                    'accepted': True,
                    'boundary_hit': False,
                }
            ],
            'updated': True,
        },
        {
            'frame_index': 1,
            'time_s': 0.5,
            'disparity_px': 10.0,
            'target_offset_px': -10.0,
            'smoothed_offset_px': -8.5,
            'offset_fraction': -0.053,
            'confidence': 0.8,
            'score': 0.92,
            'second_score': 0.3,
            'peak_margin': 0.62,
            'texture': 41.0,
            'roi': {'x0': 1, 'y0': 2, 'x1': 3, 'y1': 4},
            'sample_count': 1,
            'accepted_samples': 0,
            'boundary_samples': 1,
            'accepted_weight_ratio': 0.0,
            'boundary_ratio': 1.0,
            'samples': [
                {
                    'center_x': 0.5,
                    'center_y': 0.5,
                    'disparity_px': 10.0,
                    'confidence': 0.8,
                    'combined_weight': 0.0,
                    'matcher': 'gradient-ncc',
                    'method': 'coarse-to-fine',
                    'peak_margin': 0.62,
                    'coarse_disparity_px': 10.0,
                    'search_min_px': -16,
                    'search_max_px': 16,
                    'accepted': False,
                    'boundary_hit': True,
                }
            ],
            'updated': True,
        },
    ]


def test_load_jsonl_records(tmp_path: Path) -> None:
    path = tmp_path / 'analysis.jsonl'
    path.write_text(
        ''.join(json.dumps(record) + '\n' for record in sample_records()),
        encoding='utf-8',
    )

    records = load_records(path)

    assert len(records) == 2
    assert records[0]['disparity_px'] == 8.0


def test_load_csv_records(tmp_path: Path) -> None:
    path = tmp_path / 'analysis.csv'
    path.write_text(
        'frame_index,time_s,disparity_px,updated\n'
        '0,0.0,8.0,true\n',
        encoding='utf-8',
    )

    records = load_records(path)

    assert records[0]['frame_index'] == 0
    assert records[0]['disparity_px'] == 8.0
    assert records[0]['updated'] is True


def test_render_html_contains_expected_sections() -> None:
    rendered = render_html(sample_records(), title='Check')

    assert '<h1>Check</h1>' in rendered
    assert 'Measured disparity px' in rendered
    assert 'Smoothed offset px' in rendered
    assert 'Confidence' in rendered
    assert 'Peak margin' in rendered
    assert 'ROI Diagnostics' in rendered
    assert 'accepted=0/1 boundary=1' in rendered
    assert 'gradient' in rendered
