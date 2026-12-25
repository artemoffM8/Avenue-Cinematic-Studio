import CoreLocation
import Foundation

/// A replay is a snapshot of the chosen section. The time axis excludes
/// segment breaks. Mixed or missing clocks fall back to distance throughout.
struct RouteReplay {
    struct Frame {
        let fraction: Double
        let edge: Int
        let mix: Double
        let coordinate: CLLocationCoordinate2D
        let distance: Double
        let height: Double?
        let speed: Double?
        let elapsed: Double?
        let climb: Double?
    }

    let samples: [ElevationProfile.Sample]
    let distance: Double
    let duration: Double?
    let section: ClosedRange<Int>?
    var isSection: Bool { section != nil }
    private let axis: [Double]
    private let ascent: [Double]
    private let firstHeightEdge: Int?

    init?(_ profile: ElevationProfile, section: ClosedRange<Int>? = nil) {
        guard profile.isVisible else { return nil }
        let range = section ?? 0...(profile.samples.count - 1)
        guard range.lowerBound >= 0, range.upperBound < profile.samples.count else { return nil }
        // Do not frame unrelated singletons at the edges of a selection.
        var lower = range.lowerBound, upper = range.upperBound
        while lower < upper && profile.samples[lower + 1].startsSegment { lower += 1 }
        while upper > lower && profile.samples[upper].startsSegment { upper -= 1 }
        let points = Array(profile.samples[lower...upper])
        let start = points[0].distance
        let length = points[points.count - 1].distance - start
        guard length > 0 else { return nil }
        var times = [0.0], gains = [0.0]
        var clock = true
        var first: Int?
        var seconds = 0.0, gain = 0.0
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            if !b.startsSegment {
                if let t0 = a.time, let t1 = b.time, t1 > t0 {
                    seconds += t1.timeIntervalSince(t0)
                } else { clock = false }
                if b.distance > a.distance, let x = a.elevation, let y = b.elevation {
                    if first == nil { first = i }
                    gain += max(0, y - x)
                }
            }
            times.append(seconds)
            gains.append(gain)
        }
        samples = points
        self.section = section
        distance = length
        duration = clock && seconds > 0 ? seconds : nil
        axis = duration == nil ? points.map { $0.distance - start } : times
        ascent = gains
        firstHeightEdge = first
    }

    func frame(at progress: Double) -> Frame {
        let f = progress.isFinite ? min(1, max(0, progress)) : 0
        let target = (duration ?? distance) * f
        // Upper-bound lookup skips zero-duration gaps, never interpolating
        // from the previous segment's endpoint to the next start.
        var low = 1, high = samples.count - 1
        while low < high {
            let mid = (low + high) / 2
            if axis[mid] <= target { low = mid + 1 } else { high = mid }
        }
        let i = low, a = samples[i - 1], b = samples[i]
        let delta = axis[i] - axis[i - 1]
        let t = delta > 0 ? min(1, max(0, (target - axis[i - 1]) / delta)) : 1
        func blend(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        var end = b.coordinate.longitude
        if end - a.coordinate.longitude > 180 { end -= 360 }
        if end - a.coordinate.longitude < -180 { end += 360 }
        var lon = blend(a.coordinate.longitude, end)
        if lon > 180 { lon -= 360 }
        if lon < -180 { lon += 360 }
        let coordinate = CLLocationCoordinate2D(latitude: blend(a.coordinate.latitude, b.coordinate.latitude), longitude: lon)
        var elevation: Double?
        if let x = a.elevation, let y = b.elevation { elevation = blend(x, y) }
        else if t == 0 { elevation = a.elevation }
        else if t == 1 { elevation = b.elevation }
        return Frame(fraction: f, edge: i, mix: t, coordinate: coordinate,
                     distance: blend(a.distance, b.distance) - samples[0].distance, height: elevation,
                     speed: duration != nil && delta > 0 ? (b.distance - a.distance) / delta : nil,
                     elapsed: duration.map { $0 * f },
                     climb: firstHeightEdge.map { _ in blend(ascent[i - 1], ascent[i]) })
    }

    static func clock(_ value: Double) -> String {
        let s = Int(value.rounded(.down))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }
}
