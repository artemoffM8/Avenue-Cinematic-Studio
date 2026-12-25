import CoreLocation
import Foundation

/// Only adjacent samples inside one segment contribute to a metric.
struct RouteAnalytics {
    let distance: Double
    private(set) var ascent = 0.0
    private(set) var descent = 0.0
    private var gradedDistance = 0.0
    private(set) var peakGrade: Double?
    private var timedDistance = 0.0
    private(set) var peakSpeed: Double?
    private(set) var moving = 0.0
    private(set) var stopped = 0.0
    private(set) var incompleteTime = false
    private(set) var incompleteHeight = false

    var duration: Double { moving + stopped }
    var averageSpeed: Double? { duration > 0 ? timedDistance / duration : nil }
    var averageGrade: Double? { gradedDistance > 0 ? 100 * (ascent + descent) / gradedDistance : nil }

    init(_ samples: ArraySlice<ElevationProfile.Sample>) {
        distance = (samples.last?.distance ?? 0) - (samples.first?.distance ?? 0)
        for (a, b) in zip(samples, samples.dropFirst()) where !b.startsSegment {
            let run = b.distance - a.distance
            if run > 0 {
                if let start = a.elevation, let end = b.elevation {
                    let rise = end - start
                    ascent += max(0, rise)
                    descent += max(0, -rise)
                    gradedDistance += run
                    peakGrade = max(peakGrade ?? 0, abs(rise) * 100 / run)
                } else {
                    incompleteHeight = true
                }
            }
            guard let start = a.time, let end = b.time, end > start else {
                incompleteTime = true
                continue
            }
            let seconds = end.timeIntervalSince(start)
            let speed = run / seconds
            timedDistance += run
            peakSpeed = max(peakSpeed ?? 0, speed)
            if speed < 0.5 { stopped += seconds } else { moving += seconds }
        }
    }

    func columns(unit: Double.DistanceUnitTypes) -> [(String, String, String)] {
        func speed(_ value: Double?) -> String {
            guard let value = value else { return "—" }
            switch unit {
            case .metric: return String(format: "%.1f km/h", value * 3.6)
            case .imperial: return String(format: "%.1f mph", value * 3600 / kMetersPerMile)
            case .nautical: return String(format: "%.1f kn", value * 3600 / kMetersPerNauticalMile)
            }
        }
        func height(_ value: Double) -> String {
            peakGrade == nil ? "—" : value.toAltitude(useImperial: unit == .imperial)
        }
        func percent(_ value: Double?) -> String {
            value.map { String(format: "%.1f%%", $0) } ?? "—"
        }
        func clock(_ value: Double) -> String {
            guard duration > 0 else { return "—" }
            let seconds = Int(value.rounded())
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        let h = incompleteHeight && peakGrade != nil ? " *" : ""
        let t = incompleteTime && peakSpeed != nil ? " *" : ""
        return [("Elevation" + h, "↑ " + height(ascent), "↓ " + height(descent)),
                ("Abs. grade" + h, "Avg " + percent(averageGrade), "Max " + percent(peakGrade)),
                ("Speed" + t, "Avg " + speed(averageSpeed), "Max " + speed(peakSpeed)),
                ("Time" + t, "Move " + clock(moving), "Stop " + clock(stopped))]
    }
}

extension ElevationProfile {
    func statistics(in selection: ClosedRange<Int>? = nil) -> RouteAnalytics {
        if let selection = selection { return RouteAnalytics(samples[selection]) }
        return RouteAnalytics(samples[...])
    }

    func segments(in selection: ClosedRange<Int>) -> [[CLLocationCoordinate2D]] {
        var lines: [[CLLocationCoordinate2D]] = []
        var line: [CLLocationCoordinate2D] = []
        for sample in samples[selection] {
            if sample.startsSegment {
                if line.count > 1 { lines.append(line) }
                line = []
            }
            line.append(sample.coordinate)
        }
        if line.count > 1 { lines.append(line) }
        return lines
    }
}
