# Eros

Eros is an early prototype for realtime stereo autofocus in stereoscopic
video. The first MVP is a desktop command-line analyzer that samples the
current viewport center, estimates local left/right disparity, and emits an
offset control curve.

## Phase 0 CLI

Generate a synthetic SBS sample with known, changing disparity:

```bash
PYTHONPATH=src python3 -m eros.synthetic /tmp/eros-sample.mp4 \
    --layout sbs \
    --min-disparity 4 \
    --max-disparity 18 \
    --duration 4
```

Analyze a side-by-side video:

```bash
PYTHONPATH=src python3 -m eros.cli ./sample-sbs.mp4 \
    --layout sbs \
    --output analysis.jsonl
```

Analyze an over-under / top-bottom video:

```bash
PYTHONPATH=src python3 -m eros.cli ./sample-tb.mp4 \
    --layout tb \
    --interval 0.25
```

Useful options:

- `--center-x` and `--center-y`: simulated viewport center in normalized UV.
- `--roi-width` and `--roi-height`: local analysis window size.
- `--max-shift`: maximum horizontal disparity search range in pixels.
- `--roi-grid`: odd-sized local sample grid around the viewport center.
- `--roi-stride`: spacing between sample centers, in ROI-size units.
- Boundary-hit ROI samples are rejected by default. Use
  `--keep-boundary-samples` only for debugging.
- `--matcher-scale`: coarse matcher scale for pyramid search. Use `1.0` to
  force the original full-resolution search.
- `--refine-radius`: full-resolution search radius around the coarse match.
- `--matcher`: matching feature. `ncc` is the intensity baseline;
  `gradient-ncc` uses Sobel gradients and is currently better on the local
  8K test video.
- `--format`: `jsonl` or `csv`.

Output fields include:

- `disparity_px`: measured local disparity, `x_left - x_right`.
- `target_offset_px`: suggested correction, currently `-disparity_px`.
- `smoothed_offset_px`: filtered control value for a renderer.
- `confidence`: confidence in the local stereo match.
- `peak_margin`: gap between the best match and the nearest competing peak.
- `sample_count`: number of ROI samples considered.
- `accepted_samples`: number of ROI samples accepted into aggregation.
- `boundary_samples`: number of ROI samples that hit the disparity search edge.
- `accepted_weight_ratio`: center-weighted share of accepted samples.
- `boundary_ratio`: share of samples that hit the search boundary.

Render the analyzer output as a standalone HTML report:

```bash
mkdir -p reports
PYTHONPATH=src python3 -m eros.visualize \
    analysis.jsonl \
    reports/report.html
```

JSONL reports include ROI diagnostics grids for the first sampled frames. Each
cell shows local disparity, confidence, and combined weight. Red borders mark
samples that hit the search boundary and were rejected.
Cells also show matcher mode and the full-resolution refinement window, which
helps distinguish range failures from low-confidence matches.

End-to-end synthetic check:

```bash
PYTHONPATH=src python3 -m eros.synthetic /tmp/eros-sample.mp4
PYTHONPATH=src python3 -m eros.cli /tmp/eros-sample.mp4 \
    --layout sbs \
    --output reports/eros-analysis.jsonl
PYTHONPATH=src python3 -m eros.visualize \
    reports/eros-analysis.jsonl \
    reports/eros-report.html
```

Render a low-resolution original/adjusted preview video:

```bash
PYTHONPATH=src python3 -m eros.preview \
    /tmp/eros-sample.mp4 \
    reports/eros-analysis.jsonl \
    reports/eros-preview.mp4 \
    --layout sbs \
    --duration 10 \
    --eye-width 640
```

The preview stacks original stereo packing above adjusted stereo packing. The
adjusted view applies `smoothed_offset_px` to the right eye after scaling it to
the preview resolution.

Generated report files under `reports/` are ignored by git. Keep reproducible
code, commands, and test expectations in the repository; keep local media
analysis artifacts local.
