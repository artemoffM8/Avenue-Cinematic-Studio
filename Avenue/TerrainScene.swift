import CoreGraphics
import CoreText
import CoreVideo
import Metal
import Foundation

// Ground is built once, then shared read-only by preview and export.
// Depth and shadow storage is synchronized independently by TerrainMetal.
final class TerrainScene: @unchecked Sendable {
    enum Failure: Error { case noHeights, render, graphics }
    let tileCount: Int
    var measured: Bool { tileCount > 0 }
    private let ground: OpaquePointer
    private let metal: TerrainMetal?
    let flight: PeakFlight
    var usesMetal: Bool { metal != nil }
    private let points: [ATPoint]
    private let segmentIndex: [Int]
    private let bearing: Float
    private let route: RouteReplay
    private let unit: Double.DistanceUnitTypes
    private struct Vertex {
        let index: Double
        let position: ATPoint
    }
    private let paths: [[Vertex]]
    private let overviewDistance: Float
    private let chart: CGPath

    deinit { ATFreeGround(ground) }

    init(_ route: RouteReplay, unit: Double.DistanceUnitTypes, tiles: TerrainTiles? = nil) throws {
        self.route = route
        self.unit = unit
        let samples = route.samples
        let lat = samples.map { $0.coordinate.latitude }
        var previous = samples[0].coordinate.longitude
        var lon = [Double]()
        for s in samples {
            var x = s.coordinate.longitude
            x += 360 * ((previous - x) / 360).rounded()
            lon.append(x)
            previous = x
        }
        let midLat = (lat.min()! + lat.max()!) / 2
        let midLon = (lon.min()! + lon.max()!) / 2
        let cosLat = max(0.001, cos(midLat * .pi / 180))
        let dx = (lon.max()! - lon.min()!) * cosLat
        let dy = lat.max()! - lat.min()!
        let span = max(0.000001, max(dx, dy))
        let heights = samples.compactMap { $0.elevation }
        guard tiles != nil || heights.count >= 2 else { throw Failure.noHeights }
        let low = heights.min() ?? 0, high = heights.max() ?? 0
        let relief = min(0.128, (high - low) * 2.4 / (span * 111320))
        var local = [ATPoint]()
        var lines = [[Int]]()
        var segments = [Int]()
        let graph = CGMutablePath()
        var pen = false
        let stride = max(1, samples.count / 5000)
        for i in samples.indices {
            let s = samples[i]
            let x = (lon[i] - midLon) * cosLat / span, y = (lat[i] - midLat) / span
            let q = ((s.elevation ?? low) - low) / max(1, high - low)
            local.append(ATPoint(x: Float(x), y: Float(y), z: Float(0.026 + q * relief)))
            if i == 0 || s.startsSegment { lines.append([]); pen = false }
            segments.append(lines.count - 1)
            let boundary = i == samples.count - 1 || samples[i+1].startsSegment
            if lines.last!.isEmpty || boundary || i % stride == 0 { lines[lines.count - 1].append(i) }
            guard s.elevation != nil else { pen = false; continue }
            if pen && !boundary && i % stride != 0 && samples[i+1].elevation != nil { continue }
            let p = CGPoint(x: 55 + 1170 * (s.distance - samples[0].distance) / route.distance, y: 33 + 38 * q)
            if pen { graph.addLine(to: p) } else { graph.move(to: p) }
            pen = true
        }
        segmentIndex = segments
        chart = graph
        // Rotate the long axis toward the width of the frame.
        var xx = 0.0, yy = 0.0, xy = 0.0
        for p in local {
            xx += Double(p.x * p.x)
            yy += Double(p.y * p.y)
            xy += Double(p.x * p.y)
        }
        let heading = Float(atan2(2 * xy, xx - yy) / 2)
        // The principal axis has two directions. When possible, frame the
        // start on the left and the finish on the right.
        let deltaX = local[local.count - 1].x - local[0].x
        let deltaY = local[local.count - 1].y - local[0].y
        bearing = deltaX * cos(heading) + deltaY * sin(heading) < 0 ? heading + .pi : heading
        let ptr: OpaquePointer?
        if let tiles = tiles {
            let mosaic = try tiles.mosaic(latitude: midLat, longitude: midLon, span: span, cosLatitude: cosLat)
            tileCount = mosaic.tileCount
            ptr = ATCreateGround(nil, 0, mosaic.samples, Int32(mosaic.samples.count), Float(span * 111320))
        } else {
            tileCount = 0
            let valid = local.indices.filter { samples[$0].elevation != nil }
            let count = min(valid.count, 192)
            let anchors = (0..<count).map { local[valid[$0 * (valid.count - 1) / max(1, count - 1)]] }
            ptr = ATCreateGround(anchors, Int32(count), nil, 0, 0)
        }
        guard let field = ptr else { throw Failure.render }
        ground = field
        flight = PeakFlight { ATHeight(field, $0, $1) }
        if MTLCreateSystemDefaultDevice() != nil {
            do {
                metal = try TerrainMetal(ground: field)
            } catch {
                ATFreeGround(field)
                throw Failure.graphics
            }
        } else {
            metal = nil
            ATBakeStaticLight(field)
        }
        for i in local.indices { local[i].z = ATHeight(field, local[i].x, local[i].y) }
        points = local
        // Drape long edges over intermediate ridges as well. Limit the
        // subdivision budget for sparse tracks that double back frequently.
        let limit = max(1, 20000 / max(1, lines.reduce(0) { $0 + $1.count }))
        paths = lines.filter { $0.count > 1 }.map { line in
            var result = [Vertex(index: Double(line[0]), position: local[line[0]])]
            for (i,j) in zip(line, line.dropFirst()) {
                let a = local[i], b = local[j]
                let count = min(limit, max(1, Int(ceil(hypot(a.x-b.x, a.y-b.y) * 260))))
                for k in 1...count {
                    let t = Float(k) / Float(count)
                    let x = a.x + t * (b.x-a.x), y = a.y + t * (b.y-a.y)
                    let p = ATPoint(x: x, y: y, z: ATHeight(field, x, y))
                    result.append(Vertex(index: Double(i) + Double(j-i) * Double(t), position: p))
                }
            }
            return result
        }
        let axis = bearing
        var across: Float = 0
        for p in local {
            for yaw in [axis - 0.34, axis, axis + 0.34] {
                across = max(across, abs(p.y*cos(yaw) - p.x*sin(yaw)))
            }
        }
        overviewDistance = max(1.34, 0.74 + 1.9 * across)
    }

    private func position(_ f: RouteReplay.Frame) -> ATPoint {
        let a = points[f.edge-1], b = points[f.edge], t = Float(f.mix)
        let x = a.x + t * (b.x - a.x), y = a.y + t * (b.y - a.y)
        return ATPoint(x: x, y: y, z: ATHeight(ground, x, y))
    }

    // A centred triangular window tames GPS switchbacks. Keep the marker,
    // path and counters on the exact sample, including after a seek.
    private func focus(at f: RouteReplay.Frame) -> ATPoint {
        var p = position(f)
        guard measured else { return p }
        var x: Float = 0, y: Float = 0, total: Float = 0
        for offset in -9...9 {
            let neighbor = route.frame(at: f.fraction + Double(offset) * 0.001)
            guard segmentIndex[neighbor.edge] == segmentIndex[f.edge] else { continue }
            let point = position(neighbor)
            let weight = Float(10 - abs(offset))
            x += (point.x - p.x) * weight
            y += (point.y - p.y) * weight
            total += weight
        }
        let divisor = max(total, hypot(x, y) / 0.02)
        p.x += x / divisor
        p.y += y / divisor
        return p
    }

    func camera(at f: RouteReplay.Frame, follow: Bool) -> ATCamera {
        let t = Float(f.fraction)
        let ramp = follow ? min(1, min(t, 1-t) / 0.18) : 0
        let blend = ramp * ramp * (3 - 2*ramp)
        let yaw = bearing + (follow ? (t - 0.5) * 0.68 : 0)
        let p = focus(at: f)
        // Damp vertical movement on rough ground without looking ahead
        // across a segment break. Use the same camera for seeking and export.
        var z: Float = 0
        for i in -4...4 {
            z += ATHeight(ground, p.x + 0.008 * Float(i) * cos(yaw), p.y + 0.008 * Float(i) * sin(yaw))
        }
        return ATCamera(x: p.x * blend, y: p.y * blend, z: 0.075 * (1-blend) + z/9 * blend,
                        rightX: cos(yaw), rightY: sin(yaw),
                        distance: overviewDistance * (1-blend) + 0.58 * blend, altitude: 0.85 - 0.59 * blend)
    }

    func clearance(_ pose: FlightPose) -> Float {
        pose.altitude - ATHeight(ground, pose.east, pose.north)
    }

    /// The route camera targets the trail. The other modes fly through
    /// absolute scene positions. Sample a small safety margin around the eye.
    func studioPose(_ studio: CinematicStudio, at t: Double) -> FlightPose {
        var pose: FlightPose
        switch studio.camera {
        case .route:
            let f = route.frame(at: t)
            let p = focus(at: f)
            let angle = bearing + (Float(f.fraction)-0.5)*0.82
            // The follow camera breathes with the beat without retiming
            // the trail, its marker, elevations, or recorded speed.
            let accent = studio.beatSync ? studio.grid.push(at: f.fraction) : 0
            let range: Float = 0.42 + 0.26 * pow(2*Float(f.fraction)-1, 2) - accent*0.006
            let lift = 0.212 + (range - 0.42)*0.52
            pose = FlightPose(east: p.x+range*sin(angle), north: p.y-range*cos(angle),
                              altitude: p.z + lift, heading: -angle*180/Float.pi,
                              tilt: atan2(lift, range)*180/Float.pi + 3)
        case .peaks, .custom: pose = studio.cameraTrack(flight.track).pose(at: t)
        }
        pose = pose.bounded
        var floor: Float = 0
        for i in -3...3 {
            for j in -3...3 {
                let x = pose.east + Float(i)*0.006, y = pose.north + Float(j)*0.006
                floor = max(floor, ATHeight(ground, x, y) - 0.002*Float(i*i + j*j))
            }
        }
        pose.altitude = max(pose.altitude, floor + 0.034)
        return pose
    }

    static let surfaceOptions: [String: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
    ]

    /// Preview and movie use the same camera, GPU passes and vector overlays.
    func draw(_ c: CGContext, at fraction: Double, follow: Bool, width: Int,
              look: TerrainLook = TerrainLook()) throws {
        let portrait = look.studio?.portrait == true
        guard width > 0, width <= (portrait ? 2160 : 3840), width % (portrait ? 9 : 16) == 0 else { throw Failure.render }
        let height = portrait ? width*16/9 : width*9/16
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                  metal == nil ? nil : Self.surfaceOptions as CFDictionary, &pixel) == kCVReturnSuccess,
              let buffer = pixel else { throw Failure.render }
        try render(into: buffer, at: fraction, follow: follow, look: look, preview: c)
    }

    func render(into buffer: CVPixelBuffer, at fraction: Double, follow: Bool,
                look: TerrainLook, preview: CGContext? = nil) throws {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let portrait = look.studio?.portrait == true
        guard look.studio == nil || usesMetal,
              (portrait ? w * 16 == h * 9 : w * 9 == h * 16),
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA
        else { throw Failure.render }
        let frame = route.frame(at: fraction)
        let camera = camera(at: frame, follow: follow)
        let film = look.studio.map { studioPose($0, at: frame.fraction) }
        try metal?.draw(buffer, camera: camera, at: frame.fraction, look: look, film: film)
        if look.studio?.overlay == .clean && preview == nil { return }
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure.render }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let memory = CVPixelBufferGetBaseAddress(buffer),
              let bitmap = CGContext(data: memory, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags)
        else { throw Failure.render }
        if metal == nil {
            ATDrawGround(ground, camera, memory.assumingMemoryBound(to: UInt32.self), Int32(w), Int32(h), Int32(stride/4))
        }
        let size = look.studio?.size ?? CGSize(width: 1280, height: 720)
        let scale = CGFloat(w) / size.width
        bitmap.scaleBy(x: scale, y: scale)
        if look.studio?.overlay != .clean { drawOverlay(bitmap, frame, camera, look, film) }
        if let preview = preview {
            guard let image = bitmap.makeImage() else { throw Failure.render }
            preview.draw(image, in: CGRect(origin: .zero, size: size))
        }
    }

    private func drawOverlay(_ c: CGContext, _ frame: RouteReplay.Frame, _ camera: ATCamera, _ look: TerrainLook, _ film: FlightPose?) {
        let white = CGColor(gray: 1, alpha: 1)
        let ink = CGColor(red: 0.015, green: 0.053, blue: 0.085, alpha: 1)
        let mint = CGColor(red: 0.27, green: 1, blue: 0.8, alpha: 1)
        let gold = CGColor(red: 1, green: 0.69, blue: 0.17, alpha: 1)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        func stroke(_ path: CGPath, _ color: CGColor, _ size: CGFloat) {
            c.setStrokeColor(color)
            c.setLineWidth(size)
            c.addPath(path)
            c.strokePath()
        }
        func project(_ pos: ATPoint) -> CGPoint? {
            if let film = film { return film.project(pos, portrait: look.studio?.portrait == true) }
            let v = ATProject(camera, pos)
            guard v.z > 0.04 else { return nil }
            return CGPoint(x: Double(v.x) * 1280, y: (1 - Double(v.y)) * 720)
        }
        let done = CGMutablePath(), rest = CGMutablePath()
        let marker = project(position(frame))
        for line in paths where line.count > 1 {
            var pen = false
            let head = Double(frame.edge - 1) + frame.mix
            var previous = line[0].index
            for vertex in line {
                let visited = vertex.index < head
                let path = visited ? done : rest
                if previous < head && !visited, let p = marker {
                    if pen { done.addLine(to: p) }
                    rest.move(to: p)
                    pen = true
                }
                previous = vertex.index
                guard let p = project(vertex.position) else { pen = false; continue }
                if pen { path.addLine(to: p) } else { path.move(to: p) }
                pen = true
            }
        }
        stroke(rest, ink.copy(alpha: 0.72)!, 7)
        stroke(rest, white.copy(alpha: 0.91)!, 3)
        stroke(done, ink.copy(alpha: 0.82)!, 9)
        stroke(done, mint, 5)
        if let marker = marker {
            for (r, color) in [(23.0, gold.copy(alpha: 0.29)!), (14, ink), (11, white), (8, gold)] {
                c.setFillColor(color)
                c.fillEllipse(in: CGRect(x: marker.x-r, y: marker.y-r, width: 2*r, height: 2*r))
            }
        }
        if look.studio?.overlay == .line { return }
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [ink.copy(alpha: 0.98)!, ink.copy(alpha: 0.80)!, ink.copy(alpha: 0)!] as CFArray,
                                  locations: [0,0.49,1])!
        let portrait = look.studio?.portrait == true
        let fades: [(CGFloat,CGFloat)] = portrait ? [(0,513),(1280,1020)] : [(0,245),(720,591)]
        for (start, end) in fades {
            c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: start), end: CGPoint(x: 0, y: end), options: [])
        }
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: CGColor,
                   spacing: CGFloat = 0, right: Bool = false) {
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
            let attrs = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                         NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                         NSAttributedString.Key(kCTKernAttributeName as String): spacing] as [NSAttributedString.Key: Any]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            c.textMatrix = .identity
            c.textPosition = CGPoint(x: x - (right ? CTLineGetTypographicBounds(line, nil, nil, nil) : 0), y: y)
            CTLineDraw(line, c)
        }
        let metric = unit == .metric
        let divisor = metric ? 1000 : (unit == .imperial ? kMetersPerMile : kMetersPerNauticalMile)
        let speedUnit = metric ? "km/h" : (unit == .imperial ? "mph" : "kn")
        let distUnit = metric ? "km" : (unit == .imperial ? "mi" : "nmi")
        func altitude(_ h: Double?) -> String { h?.toAltitude(useImperial: unit == .imperial) ?? "—" }
        let distance = String(format: "%.2f ", frame.distance/divisor) + distUnit
        if portrait {
            // Reserve the bottom and right edges for social player controls.
            label("AVENUE", 54, 1128, 24, mint, spacing: 4)
            label(measured ? "HGT" : "SIMULATED", 54, 1097, 14, white, spacing: 2)
            let ratio = CGFloat(frame.distance / route.distance)
            label("DISTANCE", 54, 362, 14, white, spacing: 2)
            label("ELEVATION", 365, 362, 14, white, spacing: 2)
            label(distance, 54, 310, min(42, 352/CGFloat(distance.count)), mint)
            let h = altitude(frame.height)
            label(h, 365, 310, min(42, 354/CGFloat(h.count)), white)
            c.saveGState()
            c.translateBy(x: 54, y: 212)
            c.scaleBy(x: 548/1170, y: 1)
            c.translateBy(x: -55, y: 0)
            let base = CGMutablePath()
            base.move(to: CGPoint(x:55, y:26))
            base.addLine(to: CGPoint(x:1225, y:26))
            stroke(base, white.copy(alpha:0.22)!, 2)
            stroke(chart, white.copy(alpha:0.62)!, 3)
            let cursor = 55 + 1170*ratio
            c.setFillColor(gold)
            c.fill(CGRect(x:cursor-3,y:24,width:6,height:49))
            c.clip(to: CGRect(x:54,y:20,width:cursor-54,height:56))
            stroke(base,mint,4)
            stroke(chart,mint,4)
            c.restoreGState()
            return
        }
        label("AVENUE", 55, 663, 23, mint, spacing: 3)
        label(route.isSection ? "3D  /  SECTION" : "3D  /  TERRAIN", 215, 664, 15, white, spacing: 2)
        if usesMetal {
            let time = look.time.title.uppercased()
            let phase = CGFloat(look.time.phase(at: frame.fraction))
            let daylight = CGMutablePath()
            daylight.move(to: CGPoint(x: 546, y: 670))
            daylight.addQuadCurve(to: CGPoint(x: 594, y: 670), control: CGPoint(x: 570, y: 691))
            stroke(daylight, white.copy(alpha: 0.53)!, 1.6)
            let x = 546 + 48 * phase, y = 670 + 42 * phase * (1 - phase)
            c.setFillColor(phase > 0.92 ? white : gold)
            c.fillEllipse(in: CGRect(x: x-5, y: y-5, width: 10, height: 10))
            label(time, 611, 665, 14, white, spacing: 2)
        }
        let terrainLabel = tileCount > 1 ? "LOCAL HGT  /  \(tileCount) TILES" : "LOCAL HGT"
        label(measured ? terrainLabel : "SIMULATED RELIEF", 1225, 665, 14, white, spacing: 2, right: true)
        let fields: [(String, String)]
        let positions: [CGFloat]
        if let elapsed = frame.elapsed {
            fields = [("DISTANCE", distance),
                      ("SPEED", frame.speed.map { String(format: "%.1f ", $0*3600/divisor) + speedUnit } ?? "—"),
                      ("ELEVATION", altitude(frame.height)), ("ASCENT", altitude(frame.climb)),
                      ("ELAPSED", RouteReplay.clock(elapsed))]
            positions = [55,322,560,775,983]
        } else {
            let left = max(0, route.distance - frame.distance)
            fields = [("DISTANCE", distance), ("ELEVATION", altitude(frame.height)),
                      ("ASCENT", altitude(frame.climb)),
                      ("REMAINING", String(format: "%.2f ", left/divisor) + distUnit)]
            positions = [55,346,602,858]
        }
        for (i,pair) in fields.enumerated() {
            let x = positions[i]
            label(pair.0, x, 139, 13, white.copy(alpha: 0.78)!, spacing: 2)
            label(pair.1, x, 94, min(34, 310/CGFloat(pair.1.count)), i == 0 ? mint : white)
        }
        let ratio = CGFloat(frame.distance / route.distance)
        label(String(format: "%.0f%%", ratio*100), 1225, 94, 24, mint, right: true)
        let bar = CGMutablePath()
        bar.move(to: CGPoint(x: 55, y: 26))
        bar.addLine(to: CGPoint(x: 1225, y: 26))
        stroke(bar, white.copy(alpha: 0.21)!, 2)
        stroke(chart, white.copy(alpha: 0.5)!, 2)
        let cursor = 55 + ratio * 1170
        c.setFillColor(gold)
        c.fill(CGRect(x: cursor-1, y: 24, width: 2, height: 49))
        c.clip(to: CGRect(x: 54, y: 20, width: cursor-54, height: 56))
        stroke(bar, mint, 3)
        stroke(chart, mint, 2.5)
    }
}
