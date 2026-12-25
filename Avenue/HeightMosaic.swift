import Foundation

/// Tile indices are southwest corners, including for negative coordinates.
struct TerrainKey: Hashable {
    let south: Int
    let west: Int

    init(south: Int, west: Int) {
        self.south = south
        self.west = ((west + 180) % 360 + 360) % 360 - 180
    }

    init?(name: String) {
        let n = name.uppercased()
        guard n.range(of: #"^[NS][0-9]{2}[EW][0-9]{3}(\.SRTMGL[13])?\.HGT\z"#,
                      options: .regularExpression) != nil,
              let lat = Int(n.dropFirst().prefix(2)), let lon = Int(n.dropFirst(4).prefix(3)) else { return nil }
        let y = n.hasPrefix("S") ? -lat : lat
        let x = n.dropFirst(3).first == "W" ? -lon : lon
        guard (-90..<90).contains(y), (-180..<180).contains(x) else { return nil }
        self.init(south: y, west: x)
    }

    var name: String {
        String(format: "%@%02d%@%03d.hgt", south < 0 ? "S" : "N", abs(south), west < 0 ? "W" : "E", abs(west))
    }
}

struct TerrainTile {
    let key: TerrainKey
    let side: Int
    let bytes: Data
    static let sizes = [1201, 3601]

    init?(name: String, data: Data) {
        guard let id = TerrainKey(name: name),
              let size = Self.sizes.first(where: { data.count == 2 * $0 * $0 }) else { return nil }
        key = id
        side = size
        bytes = data
    }
}

/// Index names first. Only selected, required tiles are opened, one at a time.
struct TerrainTiles {
    enum Failure: Error, Equatable {
        case invalid, duplicate, unsupportedArea, missing([TerrainKey]), void
    }
    private var sources = [TerrainKey: () throws -> TerrainTile]()

    init(_ tiles: [TerrainTile]) throws {
        for tile in tiles {
            guard sources[tile.key] == nil else { throw Failure.duplicate }
            sources[tile.key] = { tile }
        }
    }

    init(urls: [URL]) throws {
        for url in urls {
            guard url.isFileURL, let id = TerrainKey(name: url.lastPathComponent) else { throw Failure.invalid }
            guard sources[id] == nil else { throw Failure.duplicate }
            sources[id] = {
                let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard info.isRegularFile == true, TerrainTile.sizes.contains(where: { 2 * $0 * $0 == info.fileSize }),
                      let tile = TerrainTile(name: url.lastPathComponent, data: try Data(contentsOf: url))
                else { throw Failure.invalid }
                return tile
            }
        }
    }

    struct Mosaic {
        let samples: [ATHeightSample]
        let tileCount: Int
    }

    /// The longitude of the scene stays unwrapped. Only lookup keys wrap
    /// at the date line, keeping E179 and W180 adjacent in the output.
    func mosaic(latitude: Double, longitude: Double, span: Double, cosLatitude: Double) throws -> Mosaic {
        let dy = AT_GROUND_RADIUS * span, dx = dy / cosLatitude
        let bottom = latitude - dy, left = longitude - dx
        guard bottom >= -90, latitude + dy <= 90, dx > 0, dy > 0, dx < 180,
              longitude.isFinite, abs(longitude) < 1e12 else { throw Failure.unsupportedArea }
        let rows = Int(floor(bottom))..<Int(ceil(latitude + dy))
        let columns = Int(floor(left))..<Int(ceil(longitude + dx))
        var needed = [(TerrainKey, ATWindow)]()
        for row in rows {
            for col in columns {
                let key = TerrainKey(south: row, west: col)
                let window = ATWindow(x: left - Double(col), y: bottom - Double(row), width: 2*dx, height: 2*dy)
                needed.append((key, window))
            }
        }
        let missing = needed.map { $0.0 }.filter { sources[$0] == nil }
        guard missing.isEmpty else { throw Failure.missing(missing) }
        let size = Int(AT_GRID_SIDE)
        var grid = [ATHeightSample](repeating: ATHeightSample(), count: size * size)
        let count = Int32(grid.count)
        for (key, window) in needed {
            try autoreleasepool {
                guard let tile = try sources[key]?() else { throw Failure.invalid }
                let ok = tile.bytes.withUnsafeBytes { bytes in
                    ATAddTile(&grid, count, window, bytes.bindMemory(to: UInt8.self).baseAddress,
                              Int32(bytes.count), Int32(tile.side))
                }
                guard ok != 0 else { throw Failure.void }
            }
        }
        return Mosaic(samples: grid, tileCount: needed.count)
    }
}
