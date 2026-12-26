# From track points to a timed film

The example uses three untimed stages of the Tour du Mont Blanc. Progress follows distance. The displayed profile comes from GPX elevations, while the surrounding surface comes from the four SRTM tiles. The stages do not represent a summit ascent.

## Reproduce the edit

Open the [demo kit](https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/download/studio-preview-1/Mont-Blanc-Demo.zip) as described in the [quick start](../README.md#fly-the-tour-du-mont-blanc). All three films use portrait framing, shadows, haze and Beat Sync.

| Take | Camera | Overlay | Light | Clouds / Snow | Music / Wind | Length |
| --- | --- | --- | --- | --- | --- | --- |
| Ridgeline | Peak flight | Clean film | Day cycle | 66% / 37% | 84% / 45% | 30 s |
| Alpenglow | My keyframes · RidgeKeys.json | Clean film | Sunset | 79% / 68% | 84% / 45% | 15 s |
| Trail | Follow route | Route + stats | Day cycle | 66% / 37% | 0% / 85% | 15 s |

The camera file holds relative poses and times. Lighting, framing and mixer levels stay in the current session. In Alpenglow, switch Beat Sync off and back on before editing. The first interior key moves from 2.84 to 3.13 seconds. Saving the keys stores the visible timing.

## How it works

| Component | Implementation |
| --- | --- |
| [Elevation](../Avenue/ElevationProfile.swift) and [analytics](../Avenue/RouteAnalytics.swift) | Route sections stay tied to distance. Segment breaks never turn into invented travel across a gap. |
| [Privacy Guard](../Avenue/PrivacyGuard.swift) | Computes a separate geometry-only export with a preview. Removing endpoint zones does not anonymize the remaining geometry. |
| [Elevation tiles](../Avenue/HeightMosaic.swift) and [sampling](../Avenue/Terrain.cpp) | Local HGT grids supply the height field. Missing tiles are identified before playback. |
| [Camera](../Avenue/CinematicStudio.swift) | Slope-limited cubic interpolation and wrapped headings connect keyframes. The terrain scene checks clearance. |
| [Renderer](../Avenue/Terrain.metal) | Metal shades the height field, casts shadows and draws weather. Terrain relief is exaggerated for readability. |
| [Audio](../Avenue/StudioAudio.swift) and [export](../Avenue/MovieExporter.swift) | Each video frame corresponds to 1,600 stereo PCM sample frames at 48 kHz. Video and AAC inputs advance independently under writer backpressure. |

### Why the beat grid is tied to one track

The score has a quiet final decay. A metronome would keep producing hits through the last chord, so the editor uses the actual attack times. It keeps both endpoints, avoids colliding keys and moves an eligible key by at most ten video frames. Follow mode adjusts camera distance without moving the GPS marker in time.

The 15-second cut joins the opening to the final phrase at 7.5 seconds. The 30-second cut plays the whole score. The minute cut repeats it with a short fade at the join. Importing arbitrary songs is outside this preview.

## Verification

The clean Xcode build used the repository's shared scheme with CoreGPX 0.9.2 and MapCache 0.10.0 from Package.resolved. The Apple silicon test run passed all 52 project tests, including the Metal and stereo export tests. The Release build also produced an Intel slice. Runtime testing was on Apple silicon.

The separate Mont Blanc validation pass covered four HGT files, nine manual keys, a one-minute stereo export and a silent control. The three original portrait exports decoded to 1,800 video frames. The 11 interior keys in the two scored clips fell within 15 ms of the measured attacks at 5 ms analysis resolution. This checks encoded media timing. Device output latency depends on the display and audio device.

The public trail film adds a visible route credit after export. Its AAC packets match the original. The preview has no signed installer. The default local build uses a separate bundle identifier and omits the original team's Maps entitlement in the Quick Look extensions. Local rendering needs no developer account. The standard basemap and extension behavior depend on macOS and the provider.

### Run locally

Use an Apple silicon Mac with a recent Xcode and Metal. The test target requires macOS 14 or newer. Tests that need Metal can skip when no GPU is exposed, including on hosted runners.

```sh
python3 Demo/verify.py
xcodebuild -project Avenue.xcodeproj -scheme Avenue \
  -destination 'platform=macOS,arch=arm64' -configuration Debug \
  -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO clean test
xcodebuild -project Avenue.xcodeproj -scheme Avenue \
  -destination 'generic/platform=macOS' -configuration Release \
  -onlyUsePackageVersionsFromResolvedFile build
```

To verify a downloaded kit, pass the extracted Mont-Blanc folder to `python3 Demo/verify.py`. The [release](https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/tag/studio-preview-1) includes SHA-256 checksums for all four downloads. Keep the [source credits](../Demo/SOURCES.md) with the films.
