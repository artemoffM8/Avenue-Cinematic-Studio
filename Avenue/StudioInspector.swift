import AppKit
import UniformTypeIdentifiers

/// Key diamonds live in normalized time, so changing the duration keeps the cut.
private final class CameraStrip: NSView {
    var keys: [Double] = [] { didSet { needsDisplay = true } }
    var cursor = 0.0 { didSet { needsDisplay = true } }
    var seek: ((Double) -> Void)?
    var retime: ((Int, Double) -> Void)?
    var finish: (() -> Void)?
    var enabled = true
    private var drag: Int?
    private var span: CGFloat { max(1, bounds.width - 18) }
    private func x(_ t: Double) -> CGFloat { 9 + span * CGFloat(t) }
    private func time(_ event: NSEvent) -> Double {
        Double(max(0, min(1, (convert(event.locationInWindow, from: nil).x - 9) / span)))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.23).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        let middle = bounds.midY
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSRect(x: 9, y: middle, width: span, height: 1).fill()
        for i in 0...20 {
            let height: CGFloat = i % 5 == 0 ? 6 : 3
            NSRect(x: x(Double(i)/20), y: 1, width: 1, height: height).fill()
        }
        let current = x(cursor)
        NSColor.systemOrange.setFill()
        NSRect(x: current - 1, y: 1, width: 2, height: bounds.height - 2).fill()
        for t in keys {
            let p = x(t)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: p, y: middle + 6))
            path.line(to: NSPoint(x: p + 5, y: middle))
            path.line(to: NSPoint(x: p, y: middle - 6))
            path.line(to: NSPoint(x: p - 5, y: middle))
            path.close()
            (abs(t - cursor) < FlightTrack.spacing ? NSColor.systemOrange : NSColor.systemTeal).setFill()
            path.fill()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        let t = time(event)
        drag = keys.indices.min { abs(keys[$0] - t) < abs(keys[$1] - t) }
        if let i = drag, abs(x(keys[i]) - x(t)) <= 7 { seek?(keys[i]) }
        else { drag = nil; seek?(t) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard enabled else { return }
        if let i = drag { retime?(i, time(event)) } else { seek?(time(event)) }
    }

    override func mouseUp(with event: NSEvent) { drag = nil; finish?() }
}

private final class CameraSlider: NSSlider {
    var finish: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        finish?()
    }
}

/// The edit stays with this replay. No bookmarks, GPS data or history on disk.
final class StudioInspector: NSView {
    static let panelWidth: CGFloat = 300
    override var isFlipped: Bool { true }
    weak var scene: TerrainScene?
    var onChange: ((CinematicStudio) -> Void)?
    var onStatus: ((String) -> Void)?
    var onSeek: ((Double) -> Void)?
    private(set) var settings = CinematicStudio()
    private let camera = NSPopUpButton(), format = NSPopUpButton(), overlay = NSPopUpButton()
    private let strip = CameraStrip()
    private let clock = NSTextField(labelWithString: "")
    private var bars: [NSSlider] = [], readings: [NSTextField] = []
    private let insert = NSButton(), remove = NSButton(), back = NSButton(), next = NSButton()
    private let undo = NSButton(), load = NSButton(), save = NSButton()
    private var history: [(CinematicStudio.Camera, FlightTrack, Double)] = []
    private var editing: Int?
    private var position = 0.0
    private var track: FlightTrack {
        settings.cameraTrack(scene?.flight.track ?? FlightTrack())
    }
    var displayedKeys: [Double] { track.keys.map(\.time) }
    func setSync(_ sync: Bool) {
        settings.beatSync = sync
        display(at: position)
    }
    var enabled = true {
        didSet {
            strip.enabled = enabled
            for case let control as NSControl in subviews where !(control is NSTextField) { control.isEnabled = enabled }
            display(at: position)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        if #available(macOS 10.14, *) { appearance = NSAppearance(named: .darkAqua) }
        wantsLayer = true
        layer?.backgroundColor = CGColor(red: 0.076, green: 0.104, blue: 0.133, alpha: 1)
        func label(_ name: String, _ y: CGFloat, heading: Bool = false) {
            let text = NSTextField(labelWithString: name)
            text.font = .systemFont(ofSize: heading ? 12 : 13, weight: heading ? .bold : .regular)
            text.textColor = heading ? .systemTeal : .labelColor
            text.frame = NSRect(x: 16, y: y, width: heading ? 178 : 77, height: 19)
            addSubview(text)
        }
        func menu(_ item: NSPopUpButton, _ name: String, _ options: [String], _ y: CGFloat) {
            label(name, y + 5)
            item.frame = NSRect(x: 91, y: y, width: 196, height: 26)
            item.addItems(withTitles: options)
            item.autoenablesItems = false
            item.setAccessibilityLabel("Studio " + name)
            item.target = self
            item.action = #selector(changeMenu)
            addSubview(item)
        }
        func bar(_ name: String, _ range: ClosedRange<Float>, _ y: CGFloat) {
            label(name, y + 2)
            let slider = CameraSlider(value: 0, minValue: Double(range.lowerBound), maxValue: Double(range.upperBound),
                                  target: self, action: #selector(changeBar(_:)))
            slider.finish = { [weak self] in self?.editing = nil }
            slider.frame = NSRect(x: 93, y: y, width: 132, height: 22)
            slider.tag = bars.count
            slider.isContinuous = true
            slider.setAccessibilityLabel("Studio " + name)
            bars.append(slider)
            addSubview(slider)
            let value = NSTextField(labelWithString: "")
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            value.frame = NSRect(x: 224, y: y + 3, width: 59, height: 19)
            readings.append(value)
            addSubview(value)
        }
        func button(_ item: NSButton, _ title: String, _ help: String, _ x: CGFloat, _ w: CGFloat, _ action: Selector) {
            item.bezelStyle = .rounded
            item.title = title
            item.controlSize = .small
            item.frame = NSRect(x: x, y: 260, width: w, height: 26)
            item.toolTip = help
            item.setAccessibilityLabel(help)
            item.target = self
            item.action = action
            addSubview(item)
        }
        label("CINEMATIC STUDIO", 14, heading: true)
        menu(camera, "Camera", ["Peak flight", "Follow route", "My keyframes"], 37)
        menu(format, "Frame", ["Reel  ·  9:16", "Wide  ·  16:9"], 65)
        menu(overlay, "Overlay", ["Clean film", "Route line", "Route + stats"], 93)
        bar("Clouds", 0...1, 128)
        bar("Snow", 0...1, 155)
        label("CAMERA KEYS", 193, heading: true)
        clock.frame = NSRect(x: 142, y: 192, width: 141, height: 20)
        clock.alignment = .right
        clock.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        addSubview(clock)
        strip.frame = NSRect(x: 16, y: 216, width: 268, height: 36)
        strip.toolTip = "Click to seek. Drag a diamond to move a key in time."
        strip.finish = { [weak self] in self?.editing = nil }
        strip.seek = { [weak self] t in self?.onSeek?(t) }
        strip.retime = { [weak self] i, t in self?.move(i, to: t) }
        addSubview(strip)
        button(back, "‹", "Previous key", 11, 37, #selector(jump(_:)))
        button(next, "›", "Next key", 46, 37, #selector(jump(_:)))
        button(insert, "+ Key", "Add camera key", 83, 68, #selector(addKey))
        button(remove, "Delete", "Delete current key", 152, 72, #selector(removeKey))
        button(undo, "Undo", "Undo last camera edit", 224, 65, #selector(undoKey))
        for (i, name) in ["East", "North", "Altitude", "Heading", "Tilt"].enumerated() {
            bar(name, FlightPose.limits[i], 297 + 27 * CGFloat(i))
        }
        for b in bars.dropFirst(2) { b.toolTip = "Editing creates a key. Heights follow a minimum ground clearance." }
        button(load, "Load keys…", "Load camera keys", 11, 138, #selector(loadKeys))
        button(save, "Save keys…", "Save camera keys", 150, 139, #selector(saveKeys))
        load.setFrameOrigin(NSPoint(x: 11, y: 440))
        save.setFrameOrigin(NSPoint(x: 150, y: 440))
        save.toolTip = "Save the active diamonds as relative camera positions. Add a key first in Follow route."
    }

    required init?(coder: NSCoder) { nil }

    func setDuration(_ seconds: Int) {
        settings.seconds = Float(seconds)
        display(at: position)
    }

    func display(at t: Double) {
        position = t
        let path = track, times = path.keys.map(\.time)
        if strip.keys != times { strip.keys = times }
        strip.cursor = t
        let selected = path.index(at: t) != nil
        let room = path.keys.count < FlightTrack.limit
        insert.isEnabled = enabled && room && !selected
        remove.isEnabled = enabled && selected && times.count > 1
        back.isEnabled = enabled && times.contains { $0 < t - 0.00001 }
        next.isEnabled = enabled && times.contains { $0 > t + 0.00001 }
        undo.isEnabled = enabled && !history.isEmpty
        save.isEnabled = enabled && !times.isEmpty
        camera.item(at: 2)?.isEnabled = !settings.track.keys.isEmpty
        camera.selectItem(at: settings.camera.rawValue)
        clock.stringValue = String(format: "%d keys   %05.2f s", times.count, t * (Double(settings.seconds) - 1/Double(MovieExporter.fps)))
        let p = scene?.studioPose(settings, at: t) ?? .origin
        let values = [settings.clouds, settings.snow] + FlightPose.axes.map { p[keyPath: $0] }
        for i in values.indices {
            let v = values[i]
            bars[i].isEnabled = enabled && (i < 2 || room || selected)
            if editing != i { bars[i].floatValue = v }
            readings[i].stringValue = i < 2 ? "\(Int((v * 100).rounded()))%" :
                String(format: i < 5 ? "%.3f" : "%.1f°", v)
        }
    }

    @objc private func changeMenu() {
        settings.camera = CinematicStudio.Camera(rawValue: camera.indexOfSelectedItem) ?? .peaks
        settings.portrait = format.indexOfSelectedItem == 0
        settings.overlay = CinematicStudio.Overlay(rawValue: overlay.indexOfSelectedItem) ?? .clean
        changed()
    }

    private func changed() {
        display(at: position)
        onChange?(settings)
    }

    private func beginEdit(_ id: Int? = nil) {
        if editing == nil || editing != id {
            history.append((settings.camera, settings.track, position))
            if history.count > 64 { history.removeFirst() }
        }
        editing = id
        switch settings.camera {
        case .peaks, .custom: settings.track = track
        case .route:
            settings.track = FlightTrack()
            if let scene = scene {
                for i in 0...10 {
                    let t = Double(i)/10
                    settings.track.set(scene.studioPose(settings, at: t), at: t)
                }
            }
        }
        settings.camera = .custom
    }

    private func endGesture() {
        if NSApp.currentEvent?.type != .leftMouseDragged && NSApp.currentEvent?.type != .leftMouseDown {
            editing = nil
        }
    }

    @objc private func changeBar(_ sender: NSSlider) {
        let i = sender.tag
        if i == 0 { settings.clouds = sender.floatValue }
        else if i == 1 { settings.snow = sender.floatValue }
        else if let scene = scene {
            let value = sender.floatValue
            onSeek?(position)
            let t = position
            var p = scene.studioPose(settings, at: t)
            beginEdit(i)
            sender.floatValue = value
            p[keyPath: FlightPose.axes[i - 2]] = value
            settings.track.set(p, at: t)
            if let i = settings.track.index(at: t) { onSeek?(track.keys[i].time) }
            endGesture()
        }
        changed()
    }

    @objc private func saveKeys() {
        let path = track
        guard !path.keys.isEmpty else { return }
        onSeek?(position)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Avenue-Camera.json"
        panel.message = "Choose a new file. Saves relative camera keys only. No GPX, file paths or recording times."
        if #available(macOS 11, *) { panel.allowedContentTypes = [.json] }
        else { panel.allowedFileTypes = ["json"] }
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL else { return }
        do {
            try path.encoded().write(to: url, options: .withoutOverwriting)
            onStatus?("Camera keys saved locally. Frame, weather, lighting and movie settings stay in this session.")
        } catch { onStatus?("Could not save camera keys. Choose a new filename in a writable folder.") }
    }

    @objc private func loadKeys() {
        onSeek?(position)
        let panel = NSOpenPanel()
        panel.message = "Load relative camera keys on this terrain. Undo restores the previous camera."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if #available(macOS 11, *) { panel.allowedContentTypes = [.json] }
        else { panel.allowedFileTypes = ["json"] }
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL else { return }
        do {
            let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard attributes.isRegularFile == true, let count = attributes.fileSize,
                  (1...FlightTrack.maxBytes).contains(count) else { throw FlightTrack.FileError.invalid }
            let path = try FlightTrack.decode(Data(contentsOf: url))
            beginEdit()
            settings.track = path
            onSeek?(path.keys[0].time)
            changed()
            onStatus?("Camera keys loaded. Check framing and ground clearance when changing terrain.")
        } catch { onStatus?("Invalid camera file. The previous flight is unchanged.") }
    }

    @objc private func jump(_ sender: NSButton) {
        let times = track.keys.map(\.time)
        let t = sender === back ? times.last { $0 < position - 0.00001 } : times.first { $0 > position + 0.00001 }
        if let t = t { onSeek?(t) }
    }

    @objc private func addKey() {
        guard let scene = scene else { return }
        onSeek?(position)
        let pose = scene.studioPose(settings, at: position)
        beginEdit()
        settings.track.set(pose, at: position)
        if let i = settings.track.index(at: position) { onSeek?(track.keys[i].time) }
        changed()
    }

    @objc private func removeKey() {
        onSeek?(position)
        beginEdit()
        settings.track.remove(at: position)
        changed()
    }

    @objc private func undoKey() {
        guard let (mode, track, t) = history.popLast() else { return }
        settings.camera = mode
        settings.track = track
        onSeek?(t)
        changed()
    }

    private func move(_ index: Int, to fraction: Double) {
        beginEdit(-1)
        guard settings.track.retime(index: index, to: fraction) != nil else { return }
        onSeek?(track.keys[index].time)
        changed()
    }
}
