<div align="center">

# Avenue · Cinematic Studio

**Turn a GPX track into a mountain film on your Mac.**

[Download the films](https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/tag/studio-preview-1) · [Try Mont Blanc](#fly-the-tour-du-mont-blanc) · [Inside the renderer](Docs/Engineering.md) · [Build checks](https://github.com/artemoffM8/Avenue-Cinematic-Studio/actions/workflows/swift.yml)

<a href="https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/tag/studio-preview-1"><img src="Demo/flight.webp" width="988" alt="Three Avenue exports side by side. A sunrise flight over a ridge, a moving trail marker with an elevation graph, and a sunset flight with camera keyframes."></a>

<sub>Tour du Mont Blanc · Stages 07–09 · 43.88 km · 1,182 points · Four elevation tiles</sub><br>
<sub>Route © <a href="https://www.openstreetmap.org/copyright">OpenStreetMap contributors</a> via TrekTMB · EU-DEM profile · NASA SRTM terrain · <a href="Demo/SOURCES.md">Credits</a></sub>

</div>

This independent fork builds on [Vincent Neo’s Avenue](https://github.com/vincentneo/Avenue-GPX-Viewer). Pick a climb on the elevation chart, follow it across a 3D terrain model, then choose which parts of the trip appear in the film. The editor runs locally with AppKit, Metal and AVFoundation.

## Watch with sound

| Film | Camera and soundtrack | MP4 |
| --- | --- | --- |
| [Ridgeline](https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/download/studio-preview-1/Ridgeline-Reel.mp4) | A continuous flight over five ridges with the full instrumental score | 1080 × 1920 · 30 s |
| [Alpenglow](https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/download/studio-preview-1/Alpenglow-Sound-4K.mp4) | Nine camera keys at sunset. Listen for the change at 7.5 seconds | 2160 × 3840 · 15 s |
| [Trail](https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/download/studio-preview-1/Mont-Blanc-Trail-4K.mp4) | Follow the route with live distance, elevation and wind alone | 2160 × 3840 · 15 s |

## Fly the Tour du Mont Blanc

**Source preview for macOS.** Use a Mac with Metal and a recent Xcode. The shared scheme uses local ad hoc signing. No Apple developer team or API key is needed. The first build resolves CoreGPX and MapCache through Swift Package Manager.

```sh
git clone https://github.com/artemoffM8/Avenue-Cinematic-Studio.git
cd Avenue-Cinematic-Studio
open Avenue.xcodeproj
```

1. Choose **Avenue → My Mac** and press **⌘R**. Download and unpack the [Mont Blanc demo kit](https://github.com/artemoffM8/Avenue-Cinematic-Studio/releases/download/studio-preview-1/Mont-Blanc-Demo.zip).
2. In the launch window press **⇧⌘R** and open `Mont-Blanc.gpx`. This opens the replay directly, without requesting a basemap.
3. Pause playback. Choose **3D · Local HGT…**, select all four HGT files together and wait for **Metal**.
4. Choose **Studio… → Load keys… → RidgeKeys.json**. Select **Reel · 9:16**, **Clean film**, **Sunset** and **15 sec**.
5. Turn on **Beat Sync** and press **Play**. Choose **4K UHD → Export MP4…** to render a vertical movie.

For a quick trial without the terrain download, use [the included GPX](Demo/Mont-Blanc.gpx) and **3D · GPX**. The surrounding terrain in this mode is simulated from the recorded elevations.

## What you can edit

- **Route.** Link the map and elevation graph, drag to compare a section, then replay just that stretch.
- **Camera.** Follow the marker, fly over nearby ridges or place up to 48 keys. Save camera positions and timing as portable JSON.
- **Light and weather.** Change the sun angle, clouds, shadows, haze and snow. Scrubbing back returns the weather to the same point in the shot.
- **Sound.** Mix the two included layers independently. Beat Sync uses measured attacks in the built-in 96 BPM score. Muting removes the audio track from the MP4.
- **Delivery.** Export 15, 30 or 60 seconds at 30 fps in landscape or portrait. Choose a clean frame, a route line or live statistics.

## Before sharing a personal track

Use **⇧⌘E** to preview a separate geometry-only GPX with endpoint exclusion zones. The remaining coordinates are still real. **Clean film** hides overlays, but a recognizable ridge or route can still identify a location. The standard map view may contact its tile provider. The local replay path above works with files on your Mac.

[Build and test notes](Docs/Engineering.md) · [Demo data and audio credits](Demo/SOURCES.md) · [Upstream notices](Docs/Notices.md) · [GPLv3](LICENSE)

Modified on 25 December 2026 by [artemoffM8](https://github.com/artemoffM8). This fork adds route analytics, privacy export, 3D replay, camera editing, weather, audio and film export to the original viewer. The application is distributed under the GNU GPL version 3 or later. The public route data is licensed separately under ODbL 1.0.

Avenue GPX Viewer for macOS © 2020–2023 Vincent Neo. Portions by Juan M. Merlos from [iOS-Open-GPX-Tracker](https://github.com/merlos/iOS-Open-GPX-Tracker), used with permission. The [original license and warranty notices](Docs/Notices.md) apply.
