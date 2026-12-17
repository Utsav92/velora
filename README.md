# VELORA

[![Watch the VELORA product launch video](media/product-launch-poster.jpg)](media/VELORA_Product_Launch.mp4)

**[Watch the product launch video on iPhone (2:54)](media/VELORA_Product_Launch.mp4)** · [Launch video only (2:25)](media/VELORA_Launch_Video.mp4)

Multitrack video editor for macOS, iPadOS and iOS 26+. Swift 6, SwiftUI, AVFoundation, Metal. No third-party dependencies.

## Run

Open `Velora.xcodeproj` and press Run, or:

```sh
./build.sh test   # 87 tests, including real exports decoded back and pixel-checked
./build.sh mac    # build the Mac app
./build.sh ios    # build for the iOS Simulator
./build.sh run    # build and launch on the Mac

# iPhone UI smoke tests (use any installed iPhone simulator name)
xcodebuild test -project Velora.xcodeproj -scheme Velora -destination 'platform=iOS Simulator,name=Velora-Test'
```

`build.sh` puts all build output in `/Volumes/VeloraBuild` if that volume exists (useful when the SSD is full), otherwise in `./.build`.
To create a temporary 3 GB RAM disk for it: `diskutil erasevolume APFS VeloraBuild $(hdiutil attach -nomount ram://6291456)`.

Projects are saved in `~/Library/Application Support/Velora/Projects` unless `VELORA_PROJECTS_ROOT` is set.

## Layout

| Module | Contents |
|---|---|
| `VeloraCore` | Project model, CMTime/rational timing, edit commands, undo, keyframes, speed curves, `.cube` and caption formats. No UI, no GPU. |
| `VeloraEngine` | Metal render graph + shaders, custom `AVVideoCompositing`, composition builder, exporter, audio DSP and analysis, Vision tools, on-device transcription, persistence. |
| `VeloraUI` | SwiftUI app: home, projects, templates, assets, settings, editor workspace. |

Preview and export go through the same `CompositionBuilder` and `RenderGraph`.

## Verification status

| Area | How far it has been checked |
|---|---|
| Timeline operations, undo, time math, speed integration | Unit tests |
| Cuts, orientation, reverse, speed ramps, freeze frames, text | Real exports, decoded and pixel-checked |
| 156 effects, 29 transitions, 12 blend modes, masks, LUTs, curves | Rendered on the GPU in tests (checks that they apply; looks are not art-directed) |
| H.264, HEVC, HEVC with alpha, ProRes 422, 4K | Real exports |
| Preview matches export | Automated pixel comparison on a graded, transformed clip |
| Captions | Tested on synthesized English speech, on device |
| Scene detection, stabilization, object tracking, silence, beats | Tested on synthetic media only |
| LUFS meter | Checked against the EBU Tech 3341 reference tone |
| Mac app UI | Launched; demo project, preview and playback checked. Most inspectors not click-tested |
| Background removal | Vision request runs; **mask quality on real people not evaluated** |
| Smart Reframe | Only the no-person path is tested |
| Voiceover, camera, Foundation Models assistant | **Written, never exercised.** The assistant's offline parser is tested |
| iPhone | Run on the iOS 27.3 Simulator. UI tests cover the demo project, all 156 effects, transitions between full-length clips, tool drawers, portrait/landscape controls, undo, export + Save to Photos, and persistence across relaunch. Engine tests pass on the Simulator (ProRes and `say`-based caption tests don't run there). **Not run on a physical device** |
| iPad | **Compiles; never run** |

To stress-test with your own footage, run `desktopReel` in `DesktopReelTests.swift` with `VELORA_REEL_DIR` set to a folder of videos and `VELORA_REEL_OUT` to an output folder (prefix both with `TEST_RUNNER_` under `xcodebuild`). It has been run on 173 real videos on the Simulator; 172 imported and matched the Mac render.

## Not implemented

- HDR (HLG, PQ) and Rec. 2020. The pipeline is float internally but outputs SDR Rec. 709 or P3.
- CloudKit sync, StoreKit, App Intents, BackgroundTasks, MetricKit, PencilKit.
- SwiftData/SQLite. Projects are JSON document packages.
- Compound clips and clip grouping.
- Freehand drawing and on-canvas Bezier mask editing (polygon masks are edited with sliders).
- Optical-flow frame interpolation and frame blending (nearest frame only).
- Rotation stabilization (translation only), automatic audio sync, white balance picker.
- Video as a replacement background (color, blur and image work), custom font import, keyframe copy/paste, effect presets (grade presets exist).
- Dedicated insert/overwrite buttons (the engine supports both; the UI has a ripple toggle).

## Animate and 3D

- **Animate** tab: 16 one-tap animations, 3D tilt/turn of any layer, a graph editor for keyframes and easing, and the motion path drawn on the preview.
- **3D** tab: extruded titles, built-in shapes and imported USDZ/OBJ models rendered with SceneKit, with materials and turntable/orbit motion. Importing a model file has not been tested with real-world files yet.

## Templates and settings

- 24 built-in templates with illustrated placeholder photos drawn in code (`TemplateArt.swift`).
- Settings: new-project defaults, photo and transition length, snapping, preview quality, export defaults, storage.
