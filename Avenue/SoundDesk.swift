import AppKit

/// The waveform and key marks share the same 30 fps positions as the export.
private final class BeatStrip: NSView {
    var waveform: [Float] = [] { didSet { needsDisplay = true } }
    var grid = BeatGrid(seconds: 30) { didSet { needsDisplay = true } }
    var keys: [Double] = [] { didSet { needsDisplay = true } }
    var position = 0.0 { didSet { needsDisplay = true } }
    var enabled = true
    var sync = true { didSet { needsDisplay = true } }
    var seek: ((Double) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width - 4, h = bounds.height
        NSColor.black.withAlphaComponent(0.27).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let x: (Double) -> CGFloat = { 2 + w * CGFloat($0) }
        let cursor = x(position)
        let step = w / CGFloat(max(1, waveform.count))
        for (i, peak) in waveform.enumerated() {
            let at = 2 + CGFloat(i)*step
            let height = max(1.0, CGFloat(peak)*0.82*h)
            (at <= cursor ? NSColor.systemTeal : NSColor.systemTeal.withAlphaComponent(0.4)).setFill()
            NSRect(x: at, y: (h-height)/2, width: max(1,step-0.65), height: height).fill()
        }
        for beat in grid.beats {
            let accent = beat.downbeat
            NSColor.white.withAlphaComponent(sync ? (accent ? 0.55 : 0.21) : 0.11).setFill()
            NSRect(x: x(beat.position), y: 1, width: 1, height: accent ? h-2 : h*0.32).fill()
        }
        NSColor.white.setFill()
        for key in keys {
            NSBezierPath(ovalIn: NSRect(x: x(key)-2.5, y: h-6, width: 5, height: 5)).fill()
        }
        NSColor.systemOrange.setFill()
        NSRect(x: cursor-1, y: 0, width: 2, height: h).fill()
    }

    private func move(_ event: NSEvent) {
        guard enabled else { return }
        let t = Double((convert(event.locationInWindow, from: nil).x-2)/max(1,bounds.width-4))
        let clamped = min(1,max(0,t))
        seek?(sync && clamped > 0 && clamped < 1 ? grid.snap(clamped) : clamped)
    }
    override func mouseDown(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
}

/// Audio changes affect the local preview and the next export, never
/// system volume. Muting keeps beat timing but removes the audio track.
final class SoundDesk: NSView {
    static let panelHeight: CGFloat = 102
    private let waveform = BeatStrip()
    private let music = NSSlider(), air = NSSlider()
    private let sync = NSButton(checkboxWithTitle: "Beat Sync", target: nil, action: nil)
    private let mute = NSButton(checkboxWithTitle: "Mute", target: nil, action: nil)
    private let musicValue = NSTextField(labelWithString: ""), windValue = NSTextField(labelWithString: "")
    var onChange: ((StudioMix, Bool) -> Void)?
    var onSeek: ((Double) -> Void)?
    var syncEnabled: Bool { sync.state == .on }
    var mix: StudioMix { StudioMix(score: music.floatValue, wind: air.floatValue, muted: mute.state == .on) }
    var enabled = true {
        didSet {
            for c in [music, air, sync, mute] as [NSControl] { c.isEnabled = enabled }
            waveform.enabled = enabled
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        if #available(macOS 10.14, *) { appearance = NSAppearance(named: .darkAqua) }
        wantsLayer = true
        layer?.backgroundColor = CGColor(red: 0.056, green: 0.080, blue: 0.103, alpha: 1)
        func label(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
                   _ field: NSTextField = NSTextField(labelWithString: "")) {
            field.frame = NSRect(x: x, y: y, width: width, height: 18)
            field.stringValue = title
            field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            field.textColor = y > 60 ? .systemTeal : .labelColor
            addSubview(field)
        }
        label("RIDGELINE     /     96 BPM", 16, 77, 220)
        sync.state = .on
        sync.frame = NSRect(x: 381, y: 76, width: 104, height: 22)
        mute.frame = NSRect(x: 506, y: 76, width: 80, height: 22)
        sync.toolTip = "Align camera keys to recorded beats. In Follow route, pulse the camera without moving the marker."
        mute.toolTip = "Silence preview and omit audio from the next MP4."
        for button in [sync,mute] {
            button.autoresizingMask = [.minXMargin]
            button.target = self
            button.action = #selector(changed)
            addSubview(button)
        }
        waveform.frame = NSRect(x: 16, y: 33, width: frame.width-32, height: 40)
        waveform.autoresizingMask = [.width]
        waveform.toolTip = "White dots mark camera keys. Click to seek. Beat Sync snaps to the closest beat."
        waveform.seek = { [weak self] t in self?.onSeek?(t) }
        addSubview(waveform)
        for (slider, name, level, x, field) in [(music, "Music", StudioMix().score, CGFloat(16), musicValue),
                                                 (air, "Wind", StudioMix().wind, CGFloat(309), windValue)] {
            label(name, x, 7, 45)
            slider.frame = NSRect(x: x+50, y: 6, width: 165, height: 20)
            slider.minValue = 0
            slider.maxValue = 1
            slider.floatValue = level
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(changed)
            slider.setAccessibilityLabel("Studio " + name)
            addSubview(slider)
            label("", x+219, 7, 47, field)
            field.alignment = .right
        }
        changed()
    }
    required init?(coder: NSCoder) { nil }

    func load(seconds: Int, envelope: [Float]) {
        waveform.grid = BeatGrid(seconds: seconds)
        waveform.waveform = envelope
    }
    func display(at t: Double, keys: [Double]) {
        waveform.position = t
        if waveform.keys != keys { waveform.keys = keys }
    }
    @objc private func changed() {
        waveform.sync = syncEnabled
        musicValue.stringValue = "\(Int((mix.musicLevel*100).rounded()))%"
        windValue.stringValue = "\(Int((mix.windLevel*100).rounded()))%"
        onChange?(mix, syncEnabled)
    }
}
