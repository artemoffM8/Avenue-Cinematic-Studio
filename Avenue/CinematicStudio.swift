import Foundation
import CoreGraphics

/// Positions use the local height field, never absolute GPS coordinates.
/// The eye is specified in world space, not as a crop of an existing frame.
struct FlightPose: Equatable, Codable {
    var east, north, altitude, heading, tilt: Float
    static let limits: [ClosedRange<Float>] = [-1.52...1.52, -1.52...1.52, 0.065...0.65, -180...180, -5...78]
    static let axes: [WritableKeyPath<FlightPose, Float>] = [\.east, \.north, \.altitude, \.heading, \.tilt]
    static let origin = FlightPose(east: 0, north: -0.5, altitude: 0.26, heading: 0, tilt: 22)

    static func wrap(_ degrees: Float) -> Float {
        let v = degrees.truncatingRemainder(dividingBy: 360)
        return v > 180 ? v-360 : (v < -180 ? v+360 : v)
    }

    var bounded: FlightPose {
        var p = self
        for (axis, limit) in zip(Self.axes, Self.limits) {
            var v = p[keyPath: axis]
            if !v.isFinite { v = Self.origin[keyPath: axis] }
            if axis == \FlightPose.heading { v = Self.wrap(v) }
            p[keyPath: axis] = min(limit.upperBound, max(limit.lowerBound, v))
        }
        return p
    }
}

struct FlightTrack: Equatable {
    struct Key: Equatable, Codable {
        let time: Double
        var pose: FlightPose
    }
    static let spacing = 1.0 / 300
    static let limit = 48
    private(set) var keys: [Key] = []

    func index(at t: Double) -> Int? {
        keys.indices.min { abs(keys[$0].time-t) < abs(keys[$1].time-t) }
            .flatMap { abs(keys[$0].time-t) < Self.spacing ? $0 : nil }
    }

    @discardableResult
    mutating func set(_ pose: FlightPose, at fraction: Double) -> Bool {
        guard fraction.isFinite else { return false }
        let t = min(1, max(0, fraction))
        if let i = index(at: t) {
            keys[i].pose = pose.bounded
        } else {
            guard keys.count < Self.limit else { return false }
            keys.insert(Key(time: t, pose: pose.bounded), at: keys.firstIndex { $0.time > t } ?? keys.count)
        }
        return true
    }

    mutating func remove(at t: Double) {
        guard keys.count > 1, let i = index(at: t) else { return }
        keys.remove(at: i)
    }

    mutating func retime(index i: Int, to fraction: Double) -> Double? {
        guard fraction.isFinite, keys.indices.contains(i) else { return nil }
        let left = i == 0 ? 0 : keys[i-1].time + Self.spacing
        let right = i+1 == keys.count ? 1 : keys[i+1].time - Self.spacing
        let t = min(right, max(left, fraction))
        keys[i] = Key(time: t, pose: keys[i].pose)
        return t
    }

    /// Return a timed copy. Preserve opening and closing poses, protect
    /// close neighbors and leave the underlying edit untouched on toggles.
    func aligned(to grid: BeatGrid) -> FlightTrack {
        guard keys.count > 2, !grid.beats.isEmpty else { return self }
        var copy = self
        let targets = keys.map { grid.snap($0.time) }
        for i in 1..<(keys.count-1) {
            let time = targets[i]
            guard time - keys[i-1].time >= Self.spacing,
                  keys[i+1].time - time >= Self.spacing,
                  time - copy.keys[i-1].time >= Self.spacing,
                  time != targets[i-1], time != targets[i+1] else { continue }
            copy.keys[i] = Key(time: time, pose: keys[i].pose)
        }
        return copy
    }

    /// Nonuniform, slope-limited cubic Hermite. Shared tangents maintain C1
    /// motion, including across 180 degrees. Endpoints hold outside the keys.
    func pose(at t: Double) -> FlightPose {
        guard let start = keys.first, let end = keys.last else { return .origin }
        guard t.isFinite, t > start.time else { return start.pose }
        guard t < end.time, let j = keys.firstIndex(where: { $0.time > t }) else { return end.pose }
        let i = j - 1
        let span = Float(keys[j].time - keys[i].time)
        let u = Float(t - keys[i].time) / span
        var result = start.pose
        for axis in FlightPose.axes {
            func delta(_ k: Int) -> Float {
                let v = keys[k+1].pose[keyPath:axis] - keys[k].pose[keyPath:axis]
                return axis == \FlightPose.heading ? FlightPose.wrap(v) : v
            }
            func tangent(_ k: Int) -> Float {
                guard k > 0, k+1 < keys.count else { return 0 }
                let a = delta(k-1) / Float(keys[k].time - keys[k-1].time)
                let b = delta(k) / Float(keys[k+1].time - keys[k].time)
                return a*b > 0 ? 2*a*b / (a+b) : 0
            }
            let drift = (1-u)*tangent(i) - u*tangent(j)
            result[keyPath: axis] = keys[i].pose[keyPath: axis] + u*u*(3-2*u)*delta(i) + span*u*(1-u)*drift
        }
        return result.bounded
    }
}

/// Only normalized camera parameters cross the file boundary. Do not
/// serialize the scene, track samples, source URLs or an absolute clock.
extension FlightTrack {
    private struct Preset: Codable {
        let version: Int
        let keys: [Key]
    }
    enum FileError: Error { case invalid }
    static let maxBytes = 65536

    func encoded() throws -> Data {
        guard !keys.isEmpty else { throw FileError.invalid }
        let encoder = JSONEncoder()
        if #available(macOS 10.13, *) { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        return try encoder.encode(Preset(version: 1, keys: keys))
    }

    static func decode(_ data: Data) throws -> FlightTrack {
        guard data.count <= maxBytes else { throw FileError.invalid }
        let preset = try JSONDecoder().decode(Preset.self, from: data)
        guard preset.version == 1, (1...limit).contains(preset.keys.count) else { throw FileError.invalid }
        var result = FlightTrack()
        for k in preset.keys {
            guard (0...1).contains(k.time), k.pose == k.pose.bounded else { throw FileError.invalid }
            if let last = result.keys.last, k.time - last.time < spacing - 1e-12 { throw FileError.invalid }
            result.keys.append(k)
        }
        return result
    }
}

struct CinematicStudio: Equatable {
    enum Camera: Int { case peaks, route, custom }
    enum Overlay: Int { case clean, line, stats }
    var portrait = true
    var camera: Camera = .peaks
    var overlay: Overlay = .clean
    var clouds: Float = 0.66
    var snow: Float = 0.37
    var seconds: Float = 30
    var track = FlightTrack()
    var beatSync = false
    var grid: BeatGrid { BeatGrid(seconds: [15,30,60].contains(seconds) ? Int(seconds) : 0) }
    func cameraTrack(_ peaks: FlightTrack) -> FlightTrack {
        let path = camera == .peaks ? peaks : (camera == .custom ? track : FlightTrack())
        return beatSync ? path.aligned(to: grid) : path
    }
    var size: CGSize { portrait ? CGSize(width: 720, height: 1280) : CGSize(width: 1280, height: 720) }
}

/// The automatic flight visits high terrain in five separate bands, measured
/// from the highest crest towards the interior of this particular height map.
struct PeakFlight {
    typealias XY = SIMD2<Float>
    let peaks: [XY]
    let track: FlightTrack

    init(height: (Float, Float) -> Float) {
        func length(_ p: XY) -> Float { hypot(p.x, p.y) }
        func direction(_ p: XY) -> XY { length(p) > 0.001 ? p / length(p) : XY(0,1) }
        func summit(near center: XY, radius: Float) -> XY {
            var best = center, top: Float = -.infinity
            let cell = Float(AT_GROUND_RADIUS) * 2 / Float(AT_GRID_SIDE - 1)
            let steps = Int(ceil(radius / cell))
            for j in -steps...steps {
                for i in -steps...steps where i*i+j*j <= steps*steps {
                    let p = center + XY(Float(i),Float(j))*cell
                    guard max(abs(p.x),abs(p.y)) <= 1.18 else { continue }
                    let h = height(p.x, p.y)
                    if h > top { top = h; best = p }
                }
            }
            return best
        }
        let first = summit(near: .zero, radius: 1.42)
        let forward = direction(-first)
        let right = XY(forward.y, -forward.x)
        let stride = min(0.39, (length(first) + 0.72) / 4)
        var crests = [first]
        for i in 1...4 {
            crests.append(summit(near: first + Float(i)*stride*forward, radius: stride*0.46))
        }
        peaks = crests
        var path = FlightTrack()
        func key(_ t: Double, _ point: XY, _ aim: XY, _ altitude: Float, _ tilt: Float) {
            let v = direction(aim - point)
            let angle = atan2(v.x,v.y) * 180 / Float.pi
            path.set(FlightPose(east: point.x, north: point.y, altitude: altitude,
                                heading: angle, tilt: tilt), at: t)
        }
        func look(_ i: Int) -> XY {
            crests[i]*0.64 + (first + Float(i)*stride*forward)*0.36
        }
        let a = first - 0.29*forward + 0.07*right
        key(0, a, first, 0.225, 15)
        key(0.19, first - 0.04*forward - 0.062*right, look(1), 0.181, 21)
        key(0.39, look(1) + 0.042*right, look(2), 0.158, 16)
        key(0.59, look(2) - 0.058*right, look(3), 0.165, 18)
        key(0.79, look(3) + 0.048*right, look(4), 0.196, 23)
        key(1, look(4) - 0.06*right, look(4) + forward*0.28 - right*0.25, 0.33, 27)
        track = path
    }
}

extension FlightPose {
    var radians: Float { heading * .pi / 180 }
    var pitch: Float { tilt * .pi / 180 }

    // Same view basis and focal lengths as the GPU. The route and its
    // marker remain registered with the mountains after reframing.
    func project(_ point: ATPoint, portrait: Bool) -> CGPoint? {
        let c = cos(radians), s = sin(radians)
        let x = point.x - east, y = point.y - north, z = point.z - altitude
        let ahead = x*s + y*c
        let depth = ahead*cos(pitch) - z*sin(pitch)
        guard depth >= 0.015 else { return nil }
        let focal: Float = portrait ? 0.72*1280 : 1.06*720
        let u = (portrait ? Float(360) : 640) + (x*c-y*s)*focal/depth
        let v = (portrait ? Float(640) : 360) + (ahead*sin(pitch)+z*cos(pitch))*focal/depth
        return CGPoint(x: CGFloat(u), y: CGFloat(v))
    }
}
