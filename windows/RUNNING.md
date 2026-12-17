# Moga Video Edit for Windows: running the portable build

## Requirements

- Windows 10/11 x64 with a GPU/driver that supports Direct3D 11 (the UI is Qt Quick; the compositor runs on the CPU).
- Nothing to install: `dist\MogaVideoEdit\` carries Qt 6.10, FFmpeg 8.1 (LGPL shared) and the MSVC runtime.
  If `vcruntime140.dll` is missing on an old PC, install the VC++ 2015-2022 x64 redistributable.

## Run

```
dist\MogaVideoEdit\moga_video_edit.exe                      # home screen
dist\MogaVideoEdit\moga_video_edit.exe samples\basico.mogaproj
dist\MogaVideoEdit\moga_video_edit.exe --no-mcp             # without the MCP server
dist\MogaVideoEdit\moga_video_edit.exe --screenshot out.png samples\basico.mogaproj
dist\MogaVideoEdit\moga_video_edit.exe --selftest <folder> samples   # end-to-end check, exit code 0 = OK
```

The MCP server listens on `127.0.0.1:47920` (HTTP, local only). Headless use: set `QT_QPA_PLATFORM=offscreen`
and `QT_QUICK_BACKEND=software`.

## Rebuild the package

```
cmake --build <build-dir> --config Release
powershell -ExecutionPolicy Bypass -File windows\tools\package.ps1 -BuildDir <build-dir> -FfmpegBin <ffmpeg>\bin [-QtDir C:\Qt\6.10.3\msvc2022_64] [-OutDir ...] [-SkipSmoke]
```

The script runs windeployqt (`--qmldir windows\src\app\qml`), copies the FFmpeg DLLs, adds the MSVC runtime and the
`samples\` project, then runs the packaged `--selftest` with a clean PATH.

## What works

Projects (`.mogaproj`), import, timeline editing, playback with audio, 59 effects, 17 blend modes, looks and `.cube` LUTs,
text and text animation, keyframes, speed ramps, mattes, vector masks and shapes, particles, motion blur (CPU),
3D layers with camera and lights (CPU), point and planar tracking, proxies, captions (SRT),
and export to H.264, ProRes 4444 alpha, FFV1, WebM VP9 alpha, GIF, APNG and PNG sequence, with BS.1770 loudness.
MCP: 84 of 104 listed tools are real.

## What does not (see `docs/WINDOWS-PARITY.md`)

- 20 MCP tools answer "not supported on Windows yet" (AI, downloads, package, Motion Tools, shortcut editing...).
- 3D is CPU only: no shadows, depth of field, extrusion, PBR or models. The compositor is not GPU based (no QRhi/shaders).
- Export formats absent from the LGPL FFmpeg: HEVC, ProRes 422/XQ, DNxHR, AV1, MP3, EXR.
- Lottie import is basic (no paths, strokes, mattes or effects).

## Captions (optional)

Configure with `-DWHISPER_DIR=<whisper.cpp source folder>` (built statically, CPU with AVX2, nothing fetched).
Without it the app builds and says captions are unavailable. Put a `ggml-*.bin` model in `models\` beside the
exe or in `%APPDATA%\MogaVideoEdit\models`, or choose it in Settings. The model is not packaged.
