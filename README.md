# Eros

Auto focus 3D VR player for Vision Pro.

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

## visionOS Preview App

`apps/ErosVisionPreview` is a first subjective-debugging app for Apple Vision
Pro. It uses CompositorServices + Metal instead of a normal SwiftUI video
window, so the immersive preview can render the SBS left half to the left eye
and the SBS right half to the right eye. The current version streams an SBS 180
test video from a temporary HTTP server on the Mac, decodes it with
`AVPlayerItemVideoOutput`, uploads frames through `CVMetalTextureCache`, and
renders them onto a 180-degree spherical projection mesh.

Create the current 5-minute high-quality 8K SBS 180 test clip with audio:

```bash
ffmpeg -hide_banner -y \
    -ss 55.055 \
    -i test_video/test_01.mp4 \
    -t 300 \
    -map 0:v:0 \
    -map 0:a:0 \
    -vf format=yuv420p \
    -c:v hevc_videotoolbox \
    -profile:v main \
    -spatial_aq 1 \
    -tag:v hvc1 \
    -b:v 90M \
    -maxrate 130M \
    -bufsize 260M \
    -c:a copy \
    -movflags +faststart \
    reports/test_01_sbs_180_8k_5m_audio.mp4
```

Convert that SBS clip into Apple projected media for AVKit immersive playback:

```bash
avconvert \
    --source reports/test_01_sbs_180_8k_5m_audio.mp4 \
    --output reports/test_01_apmp_half_equirect_5m_max_audio.mov \
    --preset PresetMVHEVC7680x7680 \
    --sourceProjection HalfEquirectangular \
    --sourceViewPacking SideBySide \
    --duration 300 \
    --replace \
    --progress \
    --verbose
```

Keep this conversion single-pass for the current MVP. A 60-second multipass
probe can complete, but the 5-minute 8K job has repeatedly been killed by the
system during CoreMedia processing. The preserved quality target is the 8K
MV-HEVC preset, not `--multiPass`.

Serve repository files from the Mac while testing:

```bash
cd /Volumes/Betty/Eros
python3 scripts/serve_test_media.py --directory . --port 8765
```

The app defaults to:

```text
http://192.168.1.83:8765/reports/test_01_sbs_180_8k_5m_audio.mp4
http://192.168.1.83:8765/reports/test_01_apmp_half_equirect_5m_max_audio.mov
```

If the Mac IP changes, update the URL field in the app window and press Load.
Replacing the file under `reports/` is enough for the next app reload; the video
is no longer packaged into the app bundle.

The current streaming preview starts with a fixed `0px` global right-eye offset.
The offset slider applies a manual UV correction while the immersive video is
open. Older staged still-frame `PreviewAssets/Config.json` values are not used
by the streaming player.

## Depth Track Experiment

The first dynamic-depth route keeps inference offline and writes a subtitle-like
JSONL track. The chosen MVP model is
`depth-anything/Depth-Anything-V2-Small-hf`: it is Apache-2.0, runs through
Transformers, is small enough for Apple Silicon MPS, and has a matching Apple
CoreML variant for a later on-device route.

Generate one depth record every 5 seconds:

```bash
PYTHONPATH=src python3 -m eros.depth_track \
    reports/test_01_sbs_180_8k_5m_audio.mp4 \
    --output reports/test_01_sbs_180_8k_5m_depth_v2_small_5s.jsonl \
    --interval 5 \
    --grid-width 64 \
    --grid-height 32 \
    --progress
```

The output starts with a metadata row, followed by `depth_sample` rows. Each
sample stores a per-frame percentile-normalized `relative_nearness_grid`
quantized to integers from `0` to `1000`. The current test output has 61 samples
from `0s` through `300s`, with a 64x32 grid per sample. Playback can later
sample this grid at the current viewport-center UV, interpolate between adjacent
time samples, and feed the result into the dynamic offset controller.

`ErosVisionPreview` can load the JSONL track through the Depth Track URL field.
Playback maps the Apple Vision Pro head-forward ray onto the SBS 180
equirectangular projection, samples that live viewport-center UV from the depth
track, interpolates by AVPlayer time, and computes:

```text
effective_offset_px = manual_trim_px
    + lowpass((relative_nearness - neutral) * depth_scale_px * auto_gain)
    + lowpass((observed_disparity_px - target_disparity_px)
        * focus_strength)
    + lowpass(feature_align_offset_px)

effective_radius_m = base_radius_m
    + lowpass(smoothstep(relative_nearness, pullback_start, 1.0)
        * pullback_max_m)
```

Start with `Dynamic Depth` off, set a comfortable manual trim, then enable it
and adjust `Depth Scale`, `Auto Gain`, and `Neutral` on device. `Manual Trim`
is an additive baseline offset, not the automatic coefficient. `Depth Scale`
maps the normalized depth signal into pixels, while `Auto Gain` is a runtime
multiplier for the automatic part only. The default scale is negative because
near samples should usually push the right-eye image in the same direction as
the existing negative manual offset correction.

`Disparity Ctrl` is the stereo-grounded focus controller. It maps normalized
nearness to an expected viewport-center disparity, calibrated against the live
stereo feature probe. It deliberately does not present the monocular depth
model as a true metric distance. The current controller uses:

```text
d_pred = slope * focus_nearness + bias
d_focus = weighted_blend(observed_disparity_px, d_pred)
d_target = clamp(
    d_focus * stereo_retention,
    -comfort_limit_px,
    comfort_limit_px
)
comfort_limit_px = comfort_limit_deg * eye_width_px / 180
disparity_controller_offset_px =
    (d_focus - d_target) * correction_gain
```

The live center feature probe estimates observed disparity, but the controller
no longer drives the image to zero disparity. `Stereo Retention` chooses how
much of the measured 3D offset should remain, `Comfort Limit` caps the residual
disparity in visual degrees, `Depth Blend` controls how strongly the calibrated
depth prediction participates, and `Near Percentile` samples a small depth-grid
patch around the current viewport center so near foreground objects are not
washed out by the local median. Test this mode with `Dynamic Depth` and direct
`Feature Align` disabled first, then layer the older controls back in only if
the comparison is useful.

`Near Pullback` uses the same center-depth signal to move the SBS 180 projection
sphere farther away when the viewed region is very near. `Pullback Start`
defines the nearness threshold where this begins, and `Pullback Max` caps the
extra render distance. This does not replace offset correction; it reduces the
worst close-object pressure before the offset controller fine-tunes stereo
alignment. It can also run with `Dynamic Depth` disabled, as long as a depth
track is loaded.

The preview app also exposes two runtime controls for subjective testing:

- `Playback`: a play/pause button plus a progress slider backed by
  `AVPlayer.seek`, so the same scene can be revisited without replacing the
  test asset. Pausing freezes AVPlayer time while the renderer and dynamic
  depth controller continue updating against the current frame.
- `Feature Align`: a second experimental correction route that does not use the
  depth JSONL track. It samples the current viewport-center ROI from the live
  SBS frame, searches the matching right-eye patch, and applies the measured
  feature offset with `Feature Gain`. The current MVP uses a lightweight local
  descriptor, luminance plus x/y gradients with normalized correlation, so it
  can validate the alignment idea before replacing the matcher with a CoreML or
  Vision feature model. The runtime controller refines the match to a sub-pixel
  peak, keeps a short median history, holds the last reliable target when
  confidence drops, and velocity-limits the displayed offset so alignment moves
  continuously instead of snapping between estimates. When `Disparity Ctrl` is
  on, the same probe is also used as an observed-disparity sensor even if
  direct `Feature Align` correction is off.
- `Crosshair`: draws per-eye crosshairs at the live viewport-center content UV.
  The right-eye marker is drawn after the current effective offset is applied,
  so manual trim, depth offset, and feature alignment can be inspected by
  watching the two markers move relative to each other. The same guide also
  draws a white origin at the true view center and overlays a small edge map
  from the current video center ROI, using cyan for the left eye and amber for
  the right eye. When the offset is good, the real-content contours should fuse
  around the origin instead of appearing as two separated outlines.
- Immersive HUD: a top-of-view overlay that updates during playback with the
  effective VAC offset, manual trim, smoothed dynamic offset, smoothed
  disparity-controller offset, smoothed feature offset, observed, predicted,
  target, and residual disparity, live viewport-center UV, center depth
  nearness, playback time, and radius pullback.

Generate the Xcode project and compile:

```bash
xcodegen generate --spec apps/ErosVisionPreview/project.yml
xcodebuild -project apps/ErosVisionPreview/ErosVisionPreview.xcodeproj \
    -target ErosVisionPreview \
    -configuration Debug \
    -sdk xrsimulator \
    build
xcodebuild -project apps/ErosVisionPreview/ErosVisionPreview.xcodeproj \
    -target ErosVisionPreview \
    -configuration Debug \
    -sdk xros \
    CODE_SIGNING_ALLOWED=NO \
    build
```

If Xcode reports a missing Metal toolchain, install the component once:

```bash
xcodebuild -downloadComponent MetalToolchain
```

For real-device debugging, open
`apps/ErosVisionPreview/ErosVisionPreview.xcodeproj`, select the
`ErosVisionPreview` target, choose an Apple Vision Pro device, set a development
team if Xcode asks for signing, and run. Use the window controls to toggle
`Adjusted`, load the HTTP video URL, and move the offset slider while the
immersive SBS 180 projection is open.

Pair Apple Vision Pro with this Mac:

1. Install Xcode with the visionOS SDK and sign in to Xcode with an Apple
   Account.
2. On Apple Vision Pro, enable Developer Mode if Xcode asks for it. For first
   pairing, the setting may appear only after Xcode discovers the device.
3. Put the Mac and Apple Vision Pro on the same Bonjour-compatible Wi-Fi
   network.
4. On Apple Vision Pro, open Settings > General > Remote Devices.
5. In Xcode, open Window > Devices and Simulators > Devices, select the
   discovered Apple Vision Pro, click Pair, and enter the code shown in the
   headset.
6. Wait until Xcode finishes device preparation. The device should then appear
   as a run destination for the `ErosVisionPreview` scheme.

Current local device probe:

```bash
xcrun devicectl list devices
xcrun xctrace list devices
```

At the time of writing, this Mac can see the paired Apple Vision Pro hardware
through `devicectl`; Xcode signing must still be trusted once on the headset
before live debugging.

## Apple MV-HEVC Converter Experiment

`tools/SBSMVHEVCConverter` is a macOS Swift command-line experiment based on
Apple's side-by-side to multiview HEVC path. It converts frame-packed stereo
video into a single MV-HEVC QuickTime track with left/right view layers, and can
add Apple spatial video metadata:

```bash
cd tools/SBSMVHEVCConverter
swift build
```

Convert a short SBS clip:

```bash
cd /Volumes/Betty/Eros
tools/SBSMVHEVCConverter/.build/debug/sbs-mvhevc-converter \
    reports/test_01_sbs_1s_2048x1024.mp4 \
    reports/test_01_mvhevc_spatial_1s.mov \
    --layout sbs \
    --duration 1 \
    --spatial \
    --baseline 64 \
    --fov 80 \
    --disparity-adjustment 0.0
```

Verify the result:

```bash
ffprobe -v error -select_streams v:0 \
    -show_entries \
    stream=codec_name,width,height,view_ids_available,view_pos_available:\
stream_disposition=multilayer:\
stream_side_data=baseline,horizontal_disparity_adjustment,horizontal_field_of_view,projection \
    reports/test_01_mvhevc_spatial_1s.mov
```

The current local 8K `test_video/test_01.mp4` fails direct `AVAssetReader`
decode with `Cannot Decode`, likely because this libx265 8192x4096 HEVC encode
is outside the local Apple decoder path. For now, create a short downscaled SBS
intermediate for the Apple MV-HEVC experiment:

```bash
ffmpeg -hide_banner -y \
    -ss 55.055 \
    -i test_video/test_01.mp4 \
    -t 1 \
    -an \
    -vf scale=2048:1024 \
    -c:v libx264 \
    -pix_fmt yuv420p \
    -preset veryfast \
    reports/test_01_sbs_1s_2048x1024.mp4
```

This route is a native Apple playback control experiment, not a replacement for
the dynamic-offset renderer yet. The useful comparison set is the same clip
converted with `--disparity-adjustment -0.02`, `0.0`, and `0.02`, then viewed
on Apple Vision Pro with Apple's native spatial video presentation.
