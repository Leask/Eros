# MV-HEVC Conversion Experiment

Date: 2026-05-11

## Goal

Validate Apple's SBS to MV-HEVC route as a native visionOS playback control
experiment.

## Results

- Built `tools/SBSMVHEVCConverter`.
- Synthetic SBS smoke test converted successfully.
- Direct `AVAssetReader` decode of `test_video/test_01.mp4` failed with
  `Cannot Decode`.
- A 1-second downscaled intermediate from the same source succeeded:
  `reports/test_01_sbs_1s_2048x1024.mp4`.
- Generated real-source MV-HEVC variants:
  - `reports/test_01_mvhevc_spatial_1s_m002.mov`
  - `reports/test_01_mvhevc_spatial_1s.mov`
  - `reports/test_01_mvhevc_spatial_1s_p002.mov`

## Verification

`ffprobe` reports the zero-adjustment real-source output as:

```text
codec_name=hevc
codec_tag_string=hvc1
width=1024
height=1024
view_ids_available=0,1
view_pos_available=1,2
avg_frame_rate=36000/601
nb_frames=60
DISPOSITION:multilayer=1
side_data_type=Stereo 3D
baseline=64000
horizontal_disparity_adjustment=0/10000
horizontal_field_of_view=80000/1000
side_data_type=Spherical Mapping
projection=rectilinear
```

## Commands

```bash
cd /Volumes/Betty/Eros/tools/SBSMVHEVCConverter
swift build
```

```bash
cd /Volumes/Betty/Eros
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

```bash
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

## Interpretation

The Apple-native route is viable for compatible decoded input and produces
valid MV-HEVC/spatial metadata. It is not yet viable as a direct conversion path
for this exact 8K libx265 source through AVFoundation, so the next test should
focus on subjective Apple Vision Pro playback of the generated `.mov` variants.
