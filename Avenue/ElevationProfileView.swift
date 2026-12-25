import AppKit
import CoreLocation

final class ElevationProfileView: NSView {
    static let preferredHeight: CGFloat = 164
    var replayDistance: Double? { didSet { needsDisplay = true } }
    var totals: RouteAnalytics?
    var onRange: ((ClosedRange<Int>?) -> Void)?
    private(set) var selection: ClosedRange<Int>?
    private var anchor: Int?
    private var dragging = false
    private var rangeStats: RouteAnalytics?
    private var columns: [(String, String, String)] = []
    private var downhill: NSBezierPath?
    var onSelection: ((CLLocationCoordinate2D?) -> Void)?
    var profile: ElevationProfile? {
        didSet {
            dragging = false
            anchor = nil
            selection = nil
            rangeStats = nil
            selected = nil
            onRange?(nil)
            updateStats()
            curve = nil
            area = nil
        }
    }
    private var selected: Int? {
        didSet {
            onSelection?(selected.flatMap { profile?.samples[$0].coordinate })
            needsDisplay = true
            updateReadout()
        }
    }
    private var curve: NSBezierPath?
    private var area: NSBezierPath?
    private var cachedSize = NSSize.zero
    private var tracking: NSTrackingArea?
    private var plot: NSRect { NSRect(x: 54, y: 81, width: bounds.width - 68, height: bounds.height - 114) }
    private var readout = ""

    func updateStats() {
        let stats = rangeStats ?? totals
        columns = stats?.columns(unit: Preferences.shared.distanceUnitType) ?? []
        toolTip = "Drag to select a section. Shift + arrows adjusts the selection. Escape clears it. " +
            "Blue = climbing or flat, teal = descending. * Partial data. Average grade uses absolute slopes weighted by distance. " +
            "Speed includes stops. Under 0.5 m/s counts as stopped."
        updateReadout()
    }

    private func showRange(_ range: ClosedRange<Int>?) {
        selection = range
        rangeStats = range.flatMap { profile?.statistics(in: $0) }
        onRange?(range)
        updateStats()
    }

    func updateReadout() {
        guard let profile = profile else { return }
        let unit = Preferences.shared.distanceUnitType
        func altitude(_ value: Double) -> String { value.toAltitude(useImperial: unit == .imperial) }
        if let section = selection {
            let a = profile.samples[section.lowerBound].distance
            let b = profile.samples[section.upperBound].distance
            readout = a.toDistance(type: unit) + " – " + b.toDistance(type: unit)
                + "  ·  " + (b - a).toDistance(type: unit)
        } else if let index = selected {
            let sample = profile.samples[index]
            readout = sample.distance.toDistance(type: unit) + "  ·  " + (sample.elevation.map(altitude) ?? "No elevation")
        } else if let range = profile.range {
            readout = altitude(range.lowerBound) + " – " + altitude(range.upperBound)
                + "  ·  " + profile.distance.toDistance(type: unit)
        }
        if selection == nil && selected == nil && profile.range == nil { readout = profile.distance.toDistance(type: unit) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let details = columns.map { [$0.0, $0.1, $0.2].joined(separator: ", ") }
        setAccessibilityLabel((selection == nil ? "Route, " : "Section, ") + readout + ", " + details.joined(separator: ", "))
        needsDisplay = true
    }

    private func position(_ sample: ElevationProfile.Sample) -> NSPoint? {
        guard let profile = profile else { return nil }
        guard let range = profile.range else {
            return NSPoint(x: plot.minX + plot.width * CGFloat(sample.distance / profile.distance), y: plot.midY)
        }
        guard let height = sample.elevation else { return nil }
        let span = range.upperBound - range.lowerBound
        let fraction = span.isFinite && span > 0 ? (height - range.lowerBound) / span : 0.5
        return NSPoint(x: plot.minX + plot.width * CGFloat(sample.distance / profile.distance),
                       y: plot.minY + plot.height * CGFloat(fraction))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let profile = profile, profile.isVisible, plot.width > 0, plot.height > 0 else { return }
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor
        ]
        let titleY = bounds.maxY - 21
        let heading = selection == nil ? "Drag to select" : "Esc to clear"
        (heading as NSString).draw(at: NSPoint(x: 100, y: titleY), withAttributes: attributes)
        let text = readout as NSString
        let left = plot.maxX - text.size(withAttributes: attributes).width
        text.draw(at: NSPoint(x: left, y: titleY), withAttributes: attributes)
        let tickStyle: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor
        ]
        let unit = Preferences.shared.distanceUnitType
        if let range = profile.range {
            let ticks = range.lowerBound == range.upperBound
                ? [(range.lowerBound, plot.midY)]
                : [(range.lowerBound, plot.minY), (range.upperBound, plot.maxY)]
            for (height, y) in ticks {
                let label = height.toAltitude(useImperial: unit == .imperial) as NSString
                label.draw(at: NSPoint(x: 9, y: y - 6), withAttributes: tickStyle)
                NSColor.gridColor.setFill()
                NSRect(x: plot.minX, y: y, width: plot.width, height: 0.5).fill()
            }
        }
        for tick in 0...4 {
            let fraction = Double(tick) / 4
            let label = (profile.distance * fraction).toDistance(type: unit) as NSString
            let x = plot.minX + CGFloat(fraction) * (plot.width - label.size(withAttributes: tickStyle).width)
            label.draw(at: NSPoint(x: x, y: 63), withAttributes: tickStyle)
        }

        // Reuse the outline while scrubbing. A missing sample ends the current stroke.
        if curve == nil || cachedSize != bounds.size {
            let path = NSBezierPath()
            path.lineWidth = 2
            path.lineJoinStyle = .round
            path.lineCapStyle = .round
            let descents = NSBezierPath()
            descents.lineWidth = 2
            descents.lineCapStyle = .round
            let fill = NSBezierPath()
            var last: NSPoint?
            func endRun() {
                if let point = last {
                    fill.line(to: NSPoint(x: point.x, y: plot.minY))
                    fill.close()
                    last = nil
                }
            }
            for sample in profile.samples {
                if sample.startsSegment { endRun() }
                guard let point = position(sample) else { endRun(); continue }
                if last == nil {
                    path.move(to: point)
                    fill.move(to: NSPoint(x: point.x, y: plot.minY))
                }
                if let previous = last, point.y < previous.y {
                    descents.move(to: previous)
                    descents.line(to: point)
                }
                path.line(to: point)
                fill.line(to: point)
                last = point
            }
            endRun()
            downhill = descents
            area = fill
            curve = path
            cachedSize = bounds.size
        }
        NSColor.systemBlue.withAlphaComponent(0.13).setFill()
        area?.fill()
        NSColor.systemBlue.setStroke()
        curve?.stroke()
        NSColor.systemTeal.setStroke()
        downhill?.stroke()
        if let section = selection {
            let x0 = plot.minX + plot.width * CGFloat(profile.samples[section.lowerBound].distance / profile.distance)
            let x1 = plot.minX + plot.width * CGFloat(profile.samples[section.upperBound].distance / profile.distance)
            NSColor.systemOrange.withAlphaComponent(0.18).setFill()
            NSRect(x: x0, y: plot.minY, width: x1 - x0, height: plot.height).fill()
            NSColor.systemOrange.setFill()
            for x in [x0, x1] { NSRect(x: x - 1, y: plot.minY, width: 2, height: plot.height).fill() }
        }
        if #available(macOS 10.14, *) {
            NSColor.separatorColor.setFill()
        } else {
            NSColor.gridColor.setFill()
        }
        NSRect(x: 12, y: 59, width: bounds.width - 24, height: 1).fill()
        for (i, column) in columns.enumerated() {
            let x = 12 + CGFloat(i) * (bounds.width - 16) / 4
            (column.0 as NSString).draw(at: NSPoint(x: x, y: 42), withAttributes: tickStyle)
            (column.1 as NSString).draw(at: NSPoint(x: x, y: 24), withAttributes: attributes)
            (column.2 as NSString).draw(at: NSPoint(x: x, y: 7), withAttributes: attributes)
        }
        if let distance = replayDistance {
            let x = plot.minX + plot.width * CGFloat(distance / profile.distance)
            NSColor.systemOrange.setFill()
            NSRect(x: x - 1, y: plot.minY, width: 2, height: plot.height).fill()
            return
        }
        guard let index = selected else { return }
        let sample = profile.samples[index]
        let x = plot.minX + plot.width * CGFloat(sample.distance / profile.distance)
        NSColor.secondaryLabelColor.setFill()
        NSRect(x: x, y: plot.minY, width: 1, height: plot.height).fill()
        if let point = position(sample) {
            NSColor.systemBlue.setFill()
            NSBezierPath(ovalIn: NSRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)).fill()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking = tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                                  .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override var acceptsFirstResponder: Bool { true }

    private func pointIndex(_ event: NSEvent) -> Int? {
        guard plot.width > 0 else { return nil }
        let x = convert(event.locationInWindow, from: nil).x
        return profile?.index(at: Double((x - plot.minX) / plot.width))
    }

    override func mouseMoved(with event: NSEvent) {
        let index = pointIndex(event)
        if selected != index { selected = index }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragging = true
        anchor = pointIndex(event)
        selected = anchor
        showRange(nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let a = anchor, let b = pointIndex(event) else { return }
        selection = a == b ? nil : min(a, b)...max(a, b)
        selected = b
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        mouseDragged(with: event)
        dragging = false
        if selection == nil { anchor = nil }
        showRange(selection)
    }

    override func mouseExited(with event: NSEvent) { if !dragging { selected = nil } }

    override func keyDown(with event: NSEvent) {
        guard let profile = profile, profile.isVisible else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 123, 124:
            let next = event.keyCode == 124
            var current = selected ?? (next ? 0 : profile.samples.count - 1)
            if let range = selection, let fixed = anchor, event.modifierFlags.contains(.shift) {
                current = fixed == range.lowerBound ? range.upperBound : range.lowerBound
            }
            let target = min(profile.samples.count - 1, max(0, current + (next ? 1 : -1)))
            if event.modifierFlags.contains(.shift) {
                let fixed = anchor ?? current
                anchor = fixed
                selected = target
                showRange(target == fixed ? nil : min(fixed, target)...max(fixed, target))
            } else {
                anchor = nil
                selected = selected == nil ? current : target
                showRange(nil)
            }
        case 53:
            dragging = false
            anchor = nil
            selected = nil
            showRange(nil)
        default: super.keyDown(with: event)
        }
    }
}
