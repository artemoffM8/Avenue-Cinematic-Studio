import AppKit
import CoreGPX
import MapKit
import UniformTypeIdentifiers

private final class ReplayCanvas: NSView {
    var scene: ReplayScene?
    var terrain: TerrainScene?
    var fraction = 0.0
    var follow = true
    var look = TerrainLook()
    var failed: (() -> Void)?
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext, let scene = scene else { return }
        c.saveGState()
        c.setFillColor(CGColor(gray: 0.05, alpha: 1))
        c.fill(bounds)
        let size = look.studio?.size ?? CGSize(width: 1280, height: 720)
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        c.translateBy(x: bounds.midX - size.width * scale/2, y: bounds.midY - size.height * scale/2)
        c.scaleBy(x: scale, y: scale)
        if let terrain = terrain {
            do {
                let width = look.studio?.portrait == true ? (bounds.height > 1000 ? 1080 : 720) :
                    (terrain.usesMetal ? (bounds.width > 1100 ? 1920 : 1280) : 960)
                try terrain.draw(c, at: fraction, follow: follow, width: width, look: look)
            }
            catch {
                if look.studio?.portrait == true {
                    c.translateBy(x: 0, y: 437.5)
                    c.scaleBy(x: 0.5625, y: 0.5625)
                }
                scene.draw(c, at: fraction, follow: follow)
                failed?()
            }
        } else { scene.draw(c, at: fraction, follow: follow) }
        c.restoreGState()
    }
}

/// One local player. The movie is rendered from route data, never from a
/// screenshot of the map window. Changing playback speed does not alter GPS speed.
@MainActor
final class ReplayWindow: NSObject, NSWindowDelegate {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 896, height: 649),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
    private let canvas = ReplayCanvas()
    private let play = NSButton(title: "Play", target: nil, action: nil)
    private let follow = NSButton(checkboxWithTitle: "Follow", target: nil, action: nil)
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let rate = NSPopUpButton()
    private let style = NSPopUpButton()
    private let light = NSPopUpButton()
    private let haze = NSButton(checkboxWithTitle: "Haze", target: nil, action: nil)
    private let shadows = NSButton(checkboxWithTitle: "Shadows", target: nil, action: nil)
    private let quality = NSPopUpButton()
    private let studio = NSButton(title: "Studio…", target: nil, action: nil)
    private let inspector = StudioInspector(frame: .zero)
    private let sound = SoundDesk(frame: NSRect(x: 0, y: 145, width: 596, height: SoundDesk.panelHeight))
    private let preview = StudioPreview()
    private let renderer = NSTextField(labelWithString: "")
    private var resolution: MovieExporter.Quality {
        quality.indexOfSelectedItem == 1 ? .uhd : .fullHD
    }
    private var preparing = false
    private var closed = false
    private let length = NSPopUpButton()
    private let export = NSButton(title: "Export MP4…", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let scene: ReplayScene
    private let rates: [Double] = [1, 5, 10, 50, 250, 500]
    private let durations = [15, 30, 60]
    private var timer: Timer?
    private var sourceCloseObserver: NSObjectProtocol?
    private var lastTick = 0.0
    private var lastMapUpdate = 0.0
    private var playing = false
    private var job: Progress?
    private weak var source: ViewController?
    private var savedCamera: MKMapCamera?
    private var cameraSet = false
    var onClose: (() -> Void)?

    init(route: RouteReplay, source: ViewController?) {
        self.source = source
        scene = ReplayScene(route, unit: Preferences.shared.distanceUnitType)
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 896, height: 649)
        window.title = route.isSection ? "Route Replay — Selected section" : "Route Replay"
        let content = window.contentView!
        canvas.scene = scene
        canvas.failed = { [weak self] in
            self?.status.stringValue = "3D preview unavailable. Showing 2D. Try reopening the replay."
        }
        canvas.frame = NSRect(x: 0, y: 145, width: 896, height: 504)
        canvas.autoresizingMask = [.width, .height]
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        canvas.setAccessibilityLabel("Animated route and elevation profile")
        content.addSubview(canvas)
        slider.frame = NSRect(x: 17, y: 111, width: 862, height: 26)
        slider.autoresizingMask = [.width]
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(scrub)
        slider.setAccessibilityLabel("Replay position")
        content.addSubview(slider)
        play.frame = NSRect(x: 14, y: 34, width: 88, height: 32)
        play.target = self
        play.action = #selector(toggle)
        play.keyEquivalent = " "
        content.addSubview(play)
        rate.frame = NSRect(x: 108, y: 35, width: 115, height: 29)
        rate.addItem(withTitle: "Tour · 30s")
        if route.duration != nil { rate.addItems(withTitles: rates.map { "\(Int($0))×" }) }
        rate.setAccessibilityLabel("Playback speed")
        rate.toolTip = "Tour covers the route in 30 seconds. Multipliers use the recorded time."
        content.addSubview(rate)
        follow.frame = NSRect(x: 239, y: 39, width: 95, height: 23)
        follow.state = .on
        follow.target = self
        follow.action = #selector(changeCamera)
        content.addSubview(follow)
        style.frame = NSRect(x: 327, y: 35, width: 162, height: 29)
        style.addItems(withTitles: ["2D · 720p", "3D · GPX", "3D · Local HGT…"])
        style.setAccessibilityLabel("Replay terrain")
        style.toolTip = "GPX uses simulated surroundings. Choose local HGT files to build a single terrain surface."
        style.target = self
        style.action = #selector(changeStyle)
        content.addSubview(style)
        let label = NSTextField(labelWithString: "Light")
        label.frame = NSRect(x: 20, y: 79, width: 52, height: 21)
        light.frame = NSRect(x: 70, y: 74, width: 153, height: 29)
        light.addItems(withTitles: TerrainTime.allCases.map { $0.title })
        light.setAccessibilityLabel("Time of day")
        light.toolTip = "The day cycle follows replay progress. Lighting is simulated and never reads location or clock settings."
        shadows.frame = NSRect(x: 239, y: 78, width: 107, height: 23)
        haze.frame = NSRect(x: 355, y: 78, width: 85, height: 23)
        shadows.state = .on
        haze.state = .on
        shadows.toolTip = "Cast shadows into valleys from the surrounding terrain."
        haze.toolTip = "Scatter light over distant peaks and through low valleys."
        content.addSubview(label)
        for option in [light, shadows, haze] as [NSControl] {
            option.target = self
            option.action = #selector(changeLook)
            content.addSubview(option)
        }
        studio.frame = NSRect(x: 441, y: 73, width: 116, height: 32)
        studio.toolTip = "Cinematic Studio requires Metal terrain."
        studio.target = self
        studio.action = #selector(toggleStudio)
        content.addSubview(studio)
        let sidebar = StudioInspector.panelWidth
        inspector.frame = NSRect(x: 896 - sidebar, y: 145, width: sidebar, height: 504)
        inspector.autoresizingMask = [.minXMargin, .height]
        inspector.isHidden = true
        inspector.onChange = { [weak self] settings in
            self?.canvas.look.studio = settings
            if let self = self {
                self.sound.display(at: self.canvas.fraction, keys: self.inspector.displayedKeys)
            }
            self?.updateOptions()
            self?.canvas.needsDisplay = true
        }
        inspector.onStatus = { [weak self] text in self?.status.stringValue = text }
        inspector.onSeek = { [weak self] t in
            guard let self = self else { return }
            if self.playing { self.toggle() }
            self.slider.doubleValue = t
            self.update(force: true)
        }
        content.addSubview(inspector)
        sound.autoresizingMask = [.width]
        sound.isHidden = true
        sound.onSeek = inspector.onSeek
        sound.onChange = { [weak self] mix, sync in
            guard let self = self else { return }
            self.preview.levels(mix)
            if self.inspector.settings.beatSync != sync {
                self.inspector.setSync(sync)
                self.canvas.look.studio = self.inspector.settings
                self.update(force: true)
            }
            self.audioStatus()
        }
        content.addSubview(sound)
        renderer.frame = NSRect(x: 564, y: 79, width: 311, height: 21)
        renderer.alignment = .right
        renderer.font = .systemFont(ofSize: 12, weight: .medium)
        renderer.textColor = .secondaryLabelColor
        renderer.autoresizingMask = [.minXMargin]
        content.addSubview(renderer)
        quality.frame = NSRect(x: 516, y: 35, width: 109, height: 29)
        quality.addItems(withTitles: MovieExporter.Quality.allCases.map { $0.title })
        quality.setAccessibilityLabel("3D movie resolution")
        quality.toolTip = "Full HD or 4K. In Reel mode, frames are 1080 × 1920 or 2160 × 3840."
        quality.target = self
        quality.action = #selector(changeLook)
        length.frame = NSRect(x: 631, y: 35, width: 91, height: 29)
        length.addItems(withTitles: durations.map { "\($0) sec" })
        length.selectItem(at: 1)
        length.setAccessibilityLabel("Movie duration")
        length.target = self
        length.action = #selector(changeLength)
        export.frame = NSRect(x: 727, y: 34, width: 154, height: 32)
        export.target = self
        export.action = #selector(exportMovie)
        for control in [quality, length, export] as [NSView] {
            control.autoresizingMask = [.minXMargin]
            content.addSubview(control)
        }
        status.frame = NSRect(x: 20, y: 9, width: 856, height: 20)
        status.autoresizingMask = [.width]
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.stringValue = (route.duration == nil ? "Distance mode. " : "") +
            "Local MP4 · 720p · 30 fps. Route shape and statistics stay visible. Use Privacy Guard before sharing."
        content.addSubview(status)
        updateOptions()
        window.center()
    }

    func present() {
        savedCamera = source?.mapView.camera.copy() as? MKMapCamera
        window.makeKeyAndOrderFront(nil)
        if let sourceWindow = source?.view.window {
            sourceCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: sourceWindow, queue: .main
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.window.close() }
            }
        }
        let t = Timer(timeInterval: 1 / 30, target: self, selector: #selector(tick),
                      userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if scene.route.samples.lazy.compactMap({ $0.elevation }).prefix(2).count == 2 {
            style.selectItem(at: 1)
            prepareTerrain(playAfter: true, urls: nil)
        } else {
            toggle()
            update(force: true)
        }
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        preview.reset()
        if let observer = sourceCloseObserver { NotificationCenter.default.removeObserver(observer) }
        timer?.invalidate()
        timer = nil
        job?.cancel()
        source?.setReplayCursor(nil)
        restoreCamera()
        onClose?()
    }

    func reuse(for controller: ViewController?) -> Bool {
        if window.isKeyWindow || (controller === source && controller?.replaySection == scene.route.section) {
            window.makeKeyAndOrderFront(nil)
            return true
        }
        if job != nil {
            window.makeKeyAndOrderFront(nil)
            return true
        }
        window.close()
        return false
    }

    private var duration: Int { durations[length.indexOfSelectedItem] }

    private func audioStatus() {
        let output = sound.mix.audible ? "Stereo AAC · 48 kHz" : "Silent MP4"
        let timing = sound.syncEnabled ? "Beat Sync on" : "Original timing"
        status.stringValue = "\(output) · \(timing) · Save keys keeps camera positions and timing only."
    }

    private func preparePreview() {
        do {
            try preview.prepare(seconds: duration)
            preview.levels(sound.mix)
            audioStatus()
        } catch {
            status.stringValue = "Sound preview unavailable. Check the audio output and bundled files."
        }
        sound.load(seconds: duration, envelope: preview.waveform)
    }

    @objc private func changeLength() {
        if playing && !inspector.isHidden { toggle() }
        inspector.setDuration(duration)
        if !inspector.isHidden {
            preparePreview()
            canvas.look.studio = inspector.settings
            updateOptions()
            update(force: true)
        }
    }

    private func showStudio(_ open: Bool) {
        guard open == inspector.isHidden else { return }
        inspector.isHidden = !open
        studio.title = open ? "Exit Studio" : "Studio…"
        if open, window.frame.height < 777, let screen = window.screen {
            var frame = window.frame
            let growth = max(0, min(777, screen.visibleFrame.height) - frame.height)
            frame.origin.y = max(screen.visibleFrame.minY, frame.origin.y - growth)
            frame.size.height += growth
            window.setFrame(frame, display: false)
        }
        sound.isHidden = !open
        let extra = open ? SoundDesk.panelHeight : 0
        canvas.frame = NSRect(x: 0, y: inspector.frame.minY + extra,
                              width: open ? inspector.frame.minX : inspector.frame.maxX,
                              height: inspector.frame.height - extra)
        if open {
            inspector.setDuration(duration)
            inspector.scene = canvas.terrain
            inspector.setSync(sound.syncEnabled)
            preparePreview()
        } else {
            preview.reset()
            status.stringValue = "Local replay · Route shape and statistics stay visible. Use Privacy Guard before sharing."
        }
        canvas.look.studio = open ? inspector.settings : nil
        canvas.needsDisplay = true
    }

    @objc private func toggleStudio() {
        guard canvas.terrain?.usesMetal == true else { return }
        if playing { toggle() }
        showStudio(inspector.isHidden)
        updateOptions()
        update(force: true)
    }

    private func updateOptions() {
        let active = job == nil && !preparing
        let metal = canvas.terrain?.usesMetal == true
        if !metal && !inspector.isHidden { showStudio(false) }
        studio.isEnabled = active && metal
        studio.isHidden = !metal
        inspector.scene = canvas.terrain
        inspector.enabled = active && metal && !inspector.isHidden
        sound.enabled = inspector.enabled
        follow.isEnabled = active && inspector.isHidden
        rate.isEnabled = active && inspector.isHidden
        rate.item(at: 0)?.title = inspector.isHidden ? "Tour · 30s" : "Film · \(duration)s"
        if !inspector.isHidden { rate.selectItem(at: 0) }
        for control in [light, shadows, haze] as [NSControl] { control.isEnabled = active && metal }
        quality.isEnabled = active && canvas.terrain != nil
        quality.isHidden = canvas.terrain == nil
        if let terrain = canvas.terrain {
            let engine = terrain.usesMetal ? "Metal" : "CPU · Fixed light"
            renderer.stringValue = "\(engine)  ·  \(resolution.dimensions(portrait: canvas.look.studio?.portrait == true))  ·  30 fps"
        } else {
            renderer.stringValue = "2D  ·  1280 × 720  ·  30 fps"
        }
    }

    @objc private func changeLook() {
        canvas.look = TerrainLook(time: TerrainTime(rawValue: light.indexOfSelectedItem) ?? .cycle,
                                  shadows: shadows.state == .on, haze: haze.state == .on, studio: canvas.look.studio)
        updateOptions()
        canvas.needsDisplay = true
    }

    private func selectCurrentStyle() {
        style.selectItem(at: canvas.terrain.map { $0.measured ? 2 : 1 } ?? 0)
    }

    @objc private func changeStyle() {
        let resume = playing
        if playing { toggle() }
        switch style.indexOfSelectedItem {
        case 0:
            canvas.terrain = nil
            updateOptions()
            status.stringValue = "2D · 720p · Route shape and statistics stay visible."
            update(force: true)
            if resume { toggle() }
        case 1:
            prepareTerrain(playAfter: resume, urls: nil)
        default:
            let panel = NSOpenPanel()
            panel.title = "Local height tiles"
            panel.message = "Select all HGT files covering the route and nearby terrain together. No download."
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            if #available(macOS 11, *) {
                if let hgt = UTType(filenameExtension: "hgt") { panel.allowedContentTypes = [hgt] }
            } else { panel.allowedFileTypes = ["hgt"] }
            guard panel.runModal() == .OK, !panel.urls.isEmpty else {
                selectCurrentStyle()
                if resume { toggle() }
                return
            }
            prepareTerrain(playAfter: resume, urls: panel.urls)
        }
    }

    private func prepareTerrain(playAfter: Bool, urls: [URL]?) {
        guard !preparing, job == nil else { return }
        preparing = true
        updateOptions()
        status.stringValue = "Building 3D terrain locally…"
        for control in [play, slider, style, export] as [NSControl] { control.isEnabled = false }
        let route = scene.route, unit = scene.unit
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { () throws -> TerrainScene in
                let tiles = try urls.map { try TerrainTiles(urls: $0) }
                return try TerrainScene(route, unit: unit, tiles: tiles)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.closed else { return }
                self.preparing = false
                for control in [self.play, self.slider, self.style, self.export] as [NSControl] { control.isEnabled = true }
                switch result {
                case .success(let terrain):
                    self.canvas.terrain = terrain
                    let count = terrain.tileCount
                    let label = count == 1 ? "1 HGT tile" : "\(count) HGT tiles"
                    let kind = terrain.measured ? label + " · vertical scale adjusted" : "Simulated relief from GPX heights"
                    self.status.stringValue = kind + " · Route shape visible. Use Privacy Guard before sharing."
                case .failure(TerrainScene.Failure.graphics):
                    self.status.stringValue = "Metal could not prepare the terrain. Previous view retained."
                case .failure(TerrainScene.Failure.noHeights):
                    self.status.stringValue = "Need at least two elevations. Choose a local HGT file or use 2D."
                case .failure(TerrainTiles.Failure.missing(let keys)):
                    let names = keys.prefix(4).map { $0.name }.joined(separator: ", ")
                    let suffix = keys.count > 4 ? " and \(keys.count - 4) more" : ""
                    self.status.stringValue = "Missing \(names)\(suffix). Reselect all tiles together."
                case .failure(TerrainTiles.Failure.duplicate):
                    self.status.stringValue = "Duplicate HGT tile. Select only one file per area."
                case .failure(TerrainTiles.Failure.unsupportedArea):
                    self.status.stringValue = "Terrain extends beyond the grid. Try a shorter section."
                case .failure(TerrainTiles.Failure.void):
                    self.status.stringValue = "Missing elevation samples. Choose complete HGT files. Previous view retained."
                case .failure:
                    self.status.stringValue = "Cannot read terrain. Check HGT names and sizes. Previous view retained."
                }
                self.updateOptions()
                self.selectCurrentStyle()
                self.update(force: true)
                if playAfter { self.toggle() }
            }
        }
    }

    @objc private func toggle() {
        if !playing && slider.doubleValue >= 1 { slider.doubleValue = 0 }
        playing.toggle()
        play.title = playing ? "Pause" : "Play"
        if !playing { preview.pause() }
        else if !inspector.isHidden {
            if !preview.play(from: slider.doubleValue, mix: sound.mix) {
                status.stringValue = "No audio output for preview. Export uses the selected audio mix."
            } else { audioStatus() }
        }
        lastTick = ProcessInfo.processInfo.systemUptime
    }

    @objc private func scrub() {
        if playing && !inspector.isHidden { toggle() }
        lastTick = ProcessInfo.processInfo.systemUptime
        update(force: true)
    }

    @objc private func changeCamera() {
        canvas.follow = follow.state == .on
        if !canvas.follow { restoreCamera() }
        update(force: true)
    }

    private func restoreCamera() {
        if cameraSet, let camera = savedCamera {
            source?.mapView.setCamera(camera, animated: false)
        }
        cameraSet = false
    }

    @objc private func tick() {
        if let job = job { status.stringValue = job.isCancelled ? "Cancelling export…" : "Rendering locally · \(Int(job.fractionCompleted * 100))%" }
        guard playing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let index = rate.indexOfSelectedItem
        let total = index > 0 ? (scene.route.duration ?? 30) / rates[index - 1] : (inspector.isHidden ? 30 : Double(duration))
        if let position = preview.position {
            slider.doubleValue = min(1, position)
        } else {
            slider.doubleValue = min(1, slider.doubleValue + (now - lastTick) / total)
        }
        lastTick = now
        if slider.doubleValue >= 1 { toggle() }
        update(force: !playing)
    }

    private func update(force: Bool) {
        canvas.fraction = slider.doubleValue
        if !inspector.isHidden {
            inspector.display(at: canvas.fraction)
            sound.display(at: canvas.fraction, keys: inspector.displayedKeys)
        }
        canvas.needsDisplay = true
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastMapUpdate > 0.09 else { return }
        lastMapUpdate = now
        let frame = scene.route.frame(at: canvas.fraction)
        guard let source = source, source.view.window != nil else { return }
        source.setReplayCursor(frame.coordinate, distance: frame.distance + scene.route.samples[0].distance)
        if canvas.follow {
            let map = source.mapView!
            if !cameraSet {
                let meters = min(30_000, max(500, scene.route.distance * 0.27))
                map.setRegion(MKCoordinateRegion(center: frame.coordinate, latitudinalMeters: meters,
                                                 longitudinalMeters: meters), animated: false)
                cameraSet = true
            } else {
                map.setCenter(frame.coordinate, animated: false)
            }
        }
    }

    @objc private func exportMovie() {
        if let job = job { job.cancel(); return }
        if playing { toggle() }
        let panel = NSSavePanel()
        let terrain = canvas.terrain
        let quality = resolution, look = canvas.look
        let mix = inspector.isHidden ? StudioMix.silent : sound.mix
        let trackLabel = mix.audible ? "Stereo AAC" : "Silent"
        let defaultName = look.studio?.portrait == true ? "Avenue-Reel.mp4" :
            (quality == .uhd ? "Terrain-Replay-4K.mp4" : "Terrain-Replay.mp4")
        panel.nameFieldStringValue = terrain == nil ? "Route-Replay.mp4" : defaultName
        if #available(macOS 11, *) { panel.allowedContentTypes = [.mpeg4Movie] }
        else { panel.allowedFileTypes = ["mp4"] }
        panel.message = look.studio == nil ?
            "Choose a new file. Video includes the route shape and statistics, without place names or recording dates." :
            "\(trackLabel) · Choose a new file. Terrain and route overlays can reveal locations. The film stays on your Mac."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let progress = Progress(totalUnitCount: 1)
        let route = scene.route, unit = scene.unit, follow = canvas.follow, seconds = durations[length.indexOfSelectedItem]
        job = progress
        updateOptions()
        export.title = "Cancel export"
        style.isEnabled = false
        length.isEnabled = false
        self.follow.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async {
            let message: String
            do {
                try MovieExporter.render(ReplayScene(route, unit: unit), follow: follow, seconds: seconds, to: url, progress: progress,
                                         terrain: terrain, quality: quality, look: look, mix: mix)
                let size = terrain == nil ? "1280 × 720" : quality.dimensions(portrait: look.studio?.portrait == true)
                message = "MP4 saved locally · \(seconds) seconds · \(size) · 30 fps · \(trackLabel)"
            } catch MovieExporter.Failure.sound {
                message = "Could not encode the soundtrack. Check the audio files or select Mute for silent export."
            } catch MovieExporter.Failure.cancelled {
                message = "Export cancelled."
            } catch MovieExporter.Failure.header {
                message = "Could not remove export timestamps. No movie was saved."
            } catch MovieExporter.Failure.destination {
                message = "Choose a new .mp4 filename. Existing files are not overwritten."
            } catch {
                message = "Export failed (code \((error as NSError).code)). Check the destination and available disk space."
            }
            DispatchQueue.main.async {
                self.job = nil
                self.updateOptions()
                self.export.title = "Export MP4…"
                self.style.isEnabled = true
                self.length.isEnabled = true
                self.status.stringValue = message
            }
        }
    }
}

extension AppDelegate {
    @IBAction func routeReplay(_ sender: Any?) {
        let document = NSDocumentController.shared.currentDocument as? Document
        let controller = document?.windowControllers.first?.contentViewController as? ViewController
        if replayWindow?.reuse(for: controller) == true { return }
        let replay: RouteReplay?
        if let controller = controller {
            replay = controller.currentReplay()
        } else {
            let panel = NSOpenPanel()
            panel.title = "Route Replay"
            panel.message = "Choose a GPX for local replay without loading map tiles."
            if #available(macOS 11, *) {
                if let type = UTType(filenameExtension: "gpx") { panel.allowedContentTypes = [type] }
            } else { panel.allowedFileTypes = ["gpx"] }
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            if let data = try? Data(contentsOf: url), let root = GPXParser(withData: data).parsedData() {
                replay = RouteReplay(ElevationProfile(root))
            } else { replay = nil }
        }
        guard let route = replay else {
            let alert = NSAlert()
            alert.messageText = "No distance to replay"
            alert.informativeText = "Choose a GPX or select a section with at least two distinct points in one segment."
            alert.runModal()
            return
        }
        let player = ReplayWindow(route: route, source: controller)
        player.onClose = { [weak self] in self?.replayWindow = nil }
        replayWindow = player
        player.present()
    }
}
