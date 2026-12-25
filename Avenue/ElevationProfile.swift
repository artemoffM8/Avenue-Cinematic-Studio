import CoreGPX
import CoreLocation

/// A horizontal distance axis shared by the graph and the map cursor.
struct ElevationProfile {
    struct Sample {
        let distance: Double
        let coordinate: CLLocationCoordinate2D
        let elevation: Double?
        let time: Date?
        let startsSegment: Bool
    }

    private(set) var samples: [Sample] = []
    private(set) var distance = 0.0
    private(set) var range: ClosedRange<Double>?

    init(_ root: GPXRoot) {
        for track in root.tracks {
            for segment in track.segments { append(segment.points) }
        }
        for route in root.routes { append(route.points) }
    }

    private mutating func append<Point: GPXWaypoint>(_ points: [Point]) {
        var previous: CLLocation?
        for point in points {
            guard let lat = point.latitude, let lon = point.longitude,
                  CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: lat, longitude: lon)) else {
                previous = nil
                continue
            }
            let location = CLLocation(latitude: lat, longitude: lon)
            if let previous = previous { distance += location.distance(from: previous) }

            // A missing height still contributes to distance, but interrupts the curve.
            let height = point.elevation.flatMap { $0.isFinite ? $0 : nil }
            if let height = height {
                range = min(range?.lowerBound ?? height, height)...max(range?.upperBound ?? height, height)
            }
            samples.append(Sample(distance: distance, coordinate: location.coordinate,
                                  elevation: height, time: point.time, startsSegment: previous == nil))
            previous = location
        }
    }

    var isVisible: Bool { distance > 0 }

    /// Nearest recorded point, without interpolating across gaps.
    func index(at fraction: Double) -> Int? {
        guard isVisible, fraction.isFinite else { return nil }
        if fraction <= 0 { return 0 }
        if fraction >= 1 { return samples.count - 1 }
        let target = fraction * distance
        var low = 0
        var high = samples.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if samples[mid].distance < target { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return low }
        return target - samples[low - 1].distance < samples[low].distance - target ? low - 1 : low
    }
}
