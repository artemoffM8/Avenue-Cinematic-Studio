import CoreGraphics
import CoreText
import Foundation

/// A self-contained, north-up diagram. No tile requests, window capture,
/// filenames, absolute coordinates or recording dates enter the movie.
final class ReplayScene {
    static let width = 1280
    static let height = 720
    let route: RouteReplay
    private let points: [CGPoint]
    private let shape: CGPath
    private let profile: CGPath
    private let bounds: CGRect
    private let indices: [Int]
    let unit: Double.DistanceUnitTypes
    private let hasHeight: Bool
    private let floorColor = CGColor(red: 0.037, green: 0.077, blue: 0.112, alpha: 1)
    private let white = CGColor(gray: 0.98, alpha: 1)
    private let muted = CGColor(red: 0.59, green: 0.70, blue: 0.76, alpha: 1)
    private let mint = CGColor(red: 0.28, green: 0.96, blue: 0.77, alpha: 1)
    private let amber = CGColor(red: 1, green: 0.71, blue: 0.30, alpha: 1)

    init(_ route: RouteReplay, unit: Double.DistanceUnitTypes) {
        self.route = route
        self.unit = unit
        let samples = route.samples
        let base = samples[0].coordinate
        let scale = max(0.001, cos(base.latitude * .pi / 180))
        var projected: [CGPoint] = []
        var box = CGRect.zero
        var longitude = 0.0, previous = base.longitude
        var low = Double.infinity, high = -Double.infinity
        for s in samples {
            var d = s.coordinate.longitude - previous
            if d > 180 { d -= 360 }
            if d < -180 { d += 360 }
            longitude += d
            previous = s.coordinate.longitude
            let p = CGPoint(x: longitude * scale, y: s.coordinate.latitude - base.latitude)
            projected.append(p)
            box = box.union(CGRect(origin: p, size: .zero))
            if let h = s.elevation { low = min(low, h); high = max(high, h) }
        }
        bounds = box
        points = projected
        hasHeight = low.isFinite
        let map = CGMutablePath(), chart = CGMutablePath()
        var chosen: [Int] = []
        var pen = false
        let stride = max(1, samples.count / 5000)
        for i in samples.indices {
            let s = samples[i]
            if s.startsSegment || !samples.indices.contains(i + 1) || samples[i + 1].startsSegment || i % stride == 0 {
                chosen.append(i)
                if s.startsSegment || i == 0 { map.move(to: projected[i]) }
                else { map.addLine(to: projected[i]) }
            }
            if s.startsSegment || s.elevation == nil { pen = false }
            guard let h = s.elevation else { continue }
            if pen && i % stride != 0 && i < samples.count - 1 &&
                samples[i + 1].elevation != nil && !samples[i + 1].startsSegment { continue }
            let x = 56 + 1168 * (s.distance - samples[0].distance) / route.distance
            let y = high > low ? 52 + 68 * (h - low) / (high - low) : 86
            let p = CGPoint(x: x, y: y)
            if pen { chart.addLine(to: p) } else { chart.move(to: p) }
            pen = true
        }
        indices = chosen
        shape = map
        profile = chart
    }

    func draw(_ c: CGContext, at fraction: Double, follow: Bool) {
        let f = route.frame(at: fraction)
        let samples = route.samples
        let a = points[f.edge - 1], b = points[f.edge]
        let current = CGPoint(x: a.x + (b.x - a.x) * f.mix, y: a.y + (b.y - a.y) * f.mix)
        let ratio = CGFloat(f.distance / route.distance)
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: CGColor) {
            c.setFillColor(color)
            c.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        func dot(_ p: CGPoint, _ r: CGFloat, _ color: CGColor) {
            c.setFillColor(color)
            c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        }
        func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                  _ color: CGColor, bold: Bool = false, right: Bool = false, tracking: CGFloat = 0) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue-Medium") as CFString, size, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTKernAttributeName as String): tracking
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
            let width = right ? CTLineGetTypographicBounds(line, nil, nil, nil) : 0
            c.textMatrix = .identity
            c.textPosition = CGPoint(x: x - width, y: y)
            CTLineDraw(line, c)
        }
        func stroke(_ path: CGPath, _ color: CGColor, _ width: CGFloat) {
            c.setLineWidth(width)
            c.setStrokeColor(color)
            c.addPath(path)
            c.strokePath()
        }
        let dim = white.copy(alpha: 0.12)!
        rect(0, 0, 1280, 720, floorColor)
        c.setLineJoin(.round)
        c.setLineCap(.round)
        let viewport = CGRect(x: 350, y: 198, width: 874, height: 420)
        let fit = min(744 / max(bounds.width, 0.000001), 318 / max(bounds.height, 0.000001))
        // Open and finish on an overview. Ease the screen transform itself
        // so the marker stays in frame throughout the camera transition.
        let ramp = follow ? min(1, min(f.fraction, 1 - f.fraction) / 0.14) : 0
        let blend = ramp * ramp * (3 - 2 * ramp)
        let zoom = fit * (1 + 1.45 * blend)
        let tx = viewport.midX - fit * (bounds.midX * (1 - blend) + current.x * 2.45 * blend)
        let ty = viewport.midY - fit * (bounds.midY * (1 - blend) + current.y * 2.45 * blend)
        c.saveGState()
        c.addPath(CGPath(roundedRect: viewport, cornerWidth: 22, cornerHeight: 22, transform: nil))
        c.clip()
        rect(350, 198, 874, 420, CGColor(red: 0.066, green: 0.142, blue: 0.189, alpha: 1))
        let grid = white.copy(alpha: 0.055)!
        for i in -1...15 {
            let d = CGFloat(i) * 64
            rect(350 + d + tx.truncatingRemainder(dividingBy: 64), 198, 1, 420, grid)
            rect(350, 198 + d + ty.truncatingRemainder(dividingBy: 64), 874, 1, grid)
        }
        c.saveGState()
        c.translateBy(x: tx, y: ty)
        c.scaleBy(x: zoom, y: zoom)
        for width: CGFloat in [114, 76, 42] { stroke(shape, mint.copy(alpha: 0.035)!, width / zoom) }
        stroke(shape, floorColor, 14 / zoom)
        stroke(shape, muted.copy(alpha: 0.88)!, 6 / zoom)
        let travelled = CGMutablePath()
        for i in indices {
            if i >= f.edge { break }
            if i == 0 || samples[i].startsSegment { travelled.move(to: points[i]) }
            else { travelled.addLine(to: points[i]) }
        }
        travelled.addLine(to: current)
        stroke(travelled, mint, 7 / zoom)
        dot(points[0], 7 / zoom, mint)
        dot(points[points.count - 1], 7 / zoom, amber)
        c.restoreGState()
        let marker = CGPoint(x: current.x * zoom + tx, y: current.y * zoom + ty)
        dot(marker, 25, mint.copy(alpha: 0.18)!)
        dot(marker, 14, floorColor)
        dot(marker, 11, white)
        dot(marker, 7, mint)
        text("N", 1188, 586, 14, white, bold: true)
        rect(1192, 556, 2, 23, white)
        c.restoreGState()

        let metric = unit == .metric
        let divisor = metric ? 1000.0 : (unit == .imperial ? kMetersPerMile : kMetersPerNauticalMile)
        let suffix = metric ? "KM" : (unit == .imperial ? "MI" : "NMI")
        func height(_ v: Double?) -> String { v?.toAltitude(useImperial: unit == .imperial) ?? "—" }
        let speedUnit = metric ? "km/h" : (unit == .imperial ? "mph" : "kn")
        let speed = f.speed.map { String(format: "%.1f ", $0 * 3600 / divisor) + speedUnit } ?? "—"
        dot(CGPoint(x: 63, y: 665), 7, mint)
        text("AVENUE", 84, 656, 24, white, bold: true, tracking: 3)
        text(route.isSection ? "SECTION REPLAY" : "ROUTE REPLAY", 245, 658, 15, muted, tracking: 2)
        text(f.elapsed.map { RouteReplay.clock($0) } ?? "DISTANCE MODE", 1224, 655, 22, white, bold: true, right: true)
        text("DISTANCE  /  " + suffix, 56, 575, 15, muted, tracking: 2)
        let number = String(format: "%.2f", f.distance / divisor)
        text(number, 53, 500, min(76, 435 / CGFloat(number.count)), mint, bold: true)
        rect(56, 472, 236, 1, dim)
        for (i, pair) in [("SPEED", speed), ("ELEVATION", height(f.height)), ("ASCENT", height(f.climb))].enumerated() {
            let y = CGFloat(436 - i * 87)
            text(pair.0, 56, y, 14, muted, tracking: 2)
            text(pair.1, 56, y - 40, 31, white, bold: true)
        }

        text(hasHeight ? "ELEVATION PROFILE" : "ROUTE PROGRESS", 56, 151, 15, muted, tracking: 2)
        text(String(format: "%.0f%%", ratio * 100), 1224, 150, 21, mint, bold: true, right: true)
        rect(56, 39, 1168, 3, dim)
        rect(56, 39, 1168 * ratio, 3, mint)
        if hasHeight {
            stroke(profile, muted.copy(alpha: 0.57)!, 3)
            c.saveGState()
            c.clip(to: CGRect(x: 52, y: 44, width: 4 + ratio * 1168, height: 88))
            stroke(profile, mint, 4)
            c.restoreGState()
        } else {
            text("No recorded elevation", 56, 81, 19, muted)
        }
        rect(55 + 1168 * ratio, 39, 2, 90, amber)
        dot(CGPoint(x: 56 + 1168 * ratio, y: 40), 5, amber)
    }
}
