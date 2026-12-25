import AppKit
import CoreGPX
import CoreLocation
import UniformTypeIdentifiers

/// A new geometry-only document. No XML fragments, identifiers or filenames
/// from the input are reused. All valid segment endpoints are protected.
struct PrivateRoute {
    typealias Coordinate = CLLocationCoordinate2D
    let lines: [[Coordinate]]
    let inputCount: Int
    var count: Int { lines.reduce(0) { $0 + $1.count } }

    init(profile: ElevationProfile, radius: Double) {
        let samples = profile.samples
        inputCount = samples.count
        guard radius.isFinite, radius > 0 else { lines = []; return }
        let locations = samples.map { CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
        let ends = locations.indices.filter {
            samples[$0].startsSegment || $0 == samples.count - 1 || samples[$0 + 1].startsSegment
        }.map { locations[$0] }.sorted { $0.coordinate.latitude < $1.coordinate.latitude }

        // Restrict distance checks to a conservative latitude band. Also cut
        // sparse edges that might pass through a protected area between fixes.
        func touchesZone(_ a: CLLocation, _ b: CLLocation) -> Bool {
            let length = a.distance(from: b)
            let band = (length + radius + 1) / 100_000
            let latitude = a.coordinate.latitude
            var low = 0, high = ends.count
            while low < high {
                let mid = low + (high - low) / 2
                if ends[mid].coordinate.latitude < latitude - band { low = mid + 1 } else { high = mid }
            }
            for center in ends.dropFirst(low) {
                if center.coordinate.latitude > latitude + band { break }
                // If a shortest path touches the disk, the sum of endpoint
                // distances to its center cannot exceed length + 2 * radius.
                if a.distance(from: center) + b.distance(from: center) <= length + 2 * (radius + 1) {
                    return true
                }
            }
            return false
        }

        var output: [[Coordinate]] = []
        var run: [Coordinate] = []
        func flush() {
            if run.count >= 2 { output.append(run) }
            run = []
        }
        for i in locations.indices.dropFirst() {
            let a = locations[i - 1], b = locations[i]
            if samples[i].startsSegment || touchesZone(a, b) { flush(); continue }
            if a.distance(from: b) == 0 { continue }
            if run.isEmpty { run.append(a.coordinate) }
            run.append(b.coordinate)
        }
        flush()
        lines = output
    }

    var data: Data? {
        guard !lines.isEmpty else { return nil }
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Avenue" xmlns="http://www.topografix.com/GPX/1/1">
        <trk>
        """
        for line in lines {
            xml += "\n<trkseg>\n"
            for point in line {
                xml += String(format: "<trkpt lat=\"%.6f\" lon=\"%.6f\"/>\n",
                              locale: Locale(identifier: "en_US_POSIX"), point.latitude, point.longitude)
            }
            xml += "</trkseg>\n"
        }
        xml += "</trk>\n</gpx>\n"
        return Data(xml.utf8)
    }

    func writeCopy(to url: URL, original: URL?) throws {
        guard let data = data, url.isFileURL, url.pathExtension.lowercased() == "gpx",
              url.resolvingSymlinksInPath().standardizedFileURL != original?.resolvingSymlinksInPath().standardizedFileURL
        else { throw CocoaError(.fileWriteInvalidFileName) }
        try data.write(to: url, options: .withoutOverwriting)
    }
}

/// A schematic preview without a tile provider or geocoding.
private final class RoutePreview: NSView {
    var lines: [[CLLocationCoordinate2D]] = [] { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
        guard let origin = lines.first?.first else { return }
        let longitudeScale = cos(origin.latitude * .pi / 180)
        func project(_ point: CLLocationCoordinate2D) -> CGPoint {
            var x = point.longitude - origin.longitude
            if x > 180 { x -= 360 }
            if x < -180 { x += 360 }
            return CGPoint(x: x * longitudeScale, y: point.latitude - origin.latitude)
        }
        var box = CGRect.zero
        for line in lines {
            for point in line { box = box.union(CGRect(origin: project(point), size: .zero)) }
        }
        let scale = min((bounds.width - 30) / max(box.width, 0.000001),
                        (bounds.height - 30) / max(box.height, 0.000001))
        let path = NSBezierPath()
        path.lineWidth = 2.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        for line in lines {
            for (index, point) in line.enumerated() {
                let p = project(point)
                let q = CGPoint(x: bounds.midX + (p.x - box.midX) * scale, y: bounds.midY + (p.y - box.midY) * scale)
                if index == 0 { path.move(to: q) } else { path.line(to: q) }
            }
        }
        NSColor.systemBlue.setStroke()
        path.stroke()
    }
}

@MainActor
final class PrivacyGuard: NSObject {
    private let profile: ElevationProfile
    private let original: URL?
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 510, height: 448),
                                styleMask: [.titled], backing: .buffered, defer: false)
    private let popup = NSPopUpButton(frame: NSRect(x: 330, y: 339, width: 156, height: 28))
    private let preview = RoutePreview(frame: NSRect(x: 24, y: 143, width: 462, height: 183))
    private let saveButton = NSButton(title: "Save Copy…", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let radii = [100, 250, 500, 1000, 2000]
    private var result: PrivateRoute?

    init(profile: ElevationProfile, original: URL?) {
        self.profile = profile
        self.original = original
        super.init()
    }

    @objc private func refresh() {
        let route = PrivateRoute(profile: profile, radius: Double(radii[popup.indexOfSelectedItem]))
        result = route
        preview.lines = route.lines
        let segments = route.lines.count == 1 ? "1 segment" : "\(route.lines.count) segments"
        status.stringValue = route.lines.isEmpty ? "No usable line remains. Try a smaller radius." :
            "\(route.count) of \(route.inputCount) points kept  ·  \(segments)"
        saveButton.isEnabled = !route.lines.isEmpty
    }

    @objc private func accept() { NSApp.stopModal(withCode: .OK) }
    @objc private func cancel() { NSApp.stopModal(withCode: .cancel) }

    func present() {
        panel.title = "Privacy Guard"
        panel.isReleasedWhenClosed = false
        let heading = NSTextField(labelWithString: "Export coordinates only")
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        heading.frame = NSRect(x: 24, y: 401, width: 460, height: 26)
        let label = NSTextField(labelWithString: "Hide every segment start and end within")
        label.frame = NSRect(x: 24, y: 342, width: 300, height: 21)
        let note = NSTextField(labelWithString: "Full document. Return visits to protected areas are also removed.")
        note.frame = NSRect(x: 24, y: 376, width: 462, height: 21)
        note.textColor = .secondaryLabelColor
        let warning = NSTextField(wrappingLabelWithString:
            "Times, heights, names, waypoints and extensions are removed. The remaining path can still identify places. Review it before sharing.")
        warning.frame = NSRect(x: 24, y: 55, width: 462, height: 49)
        warning.font = .systemFont(ofSize: 12)
        warning.textColor = .secondaryLabelColor
        popup.addItems(withTitles: radii.map { "\($0) m" })
        popup.selectItem(at: 2)
        popup.target = self
        popup.action = #selector(refresh)
        popup.setAccessibilityLabel("Radius at each end")
        status.frame = NSRect(x: 24, y: 111, width: 462, height: 20)
        status.alignment = .center
        status.font = .systemFont(ofSize: 13, weight: .medium)
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(accept)
        saveButton.frame = NSRect(x: 352, y: 15, width: 138, height: 32)
        cancelButton.frame = NSRect(x: 238, y: 15, width: 108, height: 32)
        for item in [heading, note, label, popup, preview, status, warning, saveButton, cancelButton] as [NSView] {
            panel.contentView?.addSubview(item)
        }
        refresh()
        panel.center()
        let response = NSApp.runModal(for: panel)
        panel.orderOut(nil)
        guard response == .OK, let route = result, !route.lines.isEmpty else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = "Route-copy.gpx"
        save.restrictToGPX()
        save.message = "Choose a new filename. Existing files are never overwritten."
        guard save.runModal() == .OK, let url = save.url else { return }
        do { try route.writeCopy(to: url, original: original) }
        catch { Self.explain("Could not save a new GPX. Choose an unused filename in a writable folder.") }
    }

    static func explain(_ text: String) {
        let notice = NSAlert()
        notice.messageText = "Privacy Guard"
        notice.informativeText = text
        notice.runModal()
    }
}

private extension NSSavePanel {
    func restrictToGPX() {
        if #available(macOS 11, *) {
            if let type = UTType(filenameExtension: "gpx") { allowedContentTypes = [type] }
        } else {
            allowedFileTypes = ["gpx"]
        }
    }
}

extension AppDelegate {
    @IBAction func privacyGuard(_ sender: Any?) {
        if let document = NSDocumentController.shared.currentDocument as? Document,
           let controller = document.windowControllers.first?.contentViewController as? ViewController,
           let profile = controller.mapView.elevationProfile {
            let guardPanel = PrivacyGuard(profile: profile, original: document.fileURL)
            withExtendedLifetime(guardPanel) { guardPanel.present() }
            return
        }

        // Available from the welcome screen without opening a map window.
        let open = NSOpenPanel()
        open.title = "Privacy Guard"
        open.message = "Choose a GPX to clean locally without opening a map."
        open.restrictToGPX()
        open.allowsMultipleSelection = false
        guard open.runModal() == .OK, let url = open.url else { return }
        guard let data = try? Data(contentsOf: url), let root = GPXParser(withData: data).parsedData() else {
            PrivacyGuard.explain("Could not read the selected GPX.")
            return
        }
        let guardPanel = PrivacyGuard(profile: ElevationProfile(root), original: url)
        withExtendedLifetime(guardPanel) { guardPanel.present() }
    }
}
