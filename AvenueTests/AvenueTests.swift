//
//  AvenueTests.swift
//  AvenueTests
//
//  Created by Vincent on 7/7/19.
//  Copyright © 2019 Vincent. All rights reserved.
//

import XCTest
import AVFoundation
import Metal
import MapKit
import CoreGPX
@testable import Avenue

final class ElevationProfileTests: XCTestCase {
    private func profile(_ body: String) throws -> ElevationProfile {
        let xml = """
        <gpx version="1.1" creator="Example" xmlns="http://www.topografix.com/GPX/1/1">
        \(body)
        </gpx>
        """
        let root = try XCTUnwrap(GPXParser(withData: Data(xml.utf8)).parsedData())
        return ElevationProfile(root)
    }

    func testDistanceUsesSpacingRatherThanPointCount() throws {
        let result = try profile("""
        <trk><trkseg>
          <trkpt lat="0" lon="0"><ele>-10</ele></trkpt>
          <trkpt lat="0" lon="0.001"><ele>25</ele></trkpt>
          <trkpt lat="0" lon="0.01"><ele>5</ele></trkpt>
        </trkseg></trk>
        """)
        XCTAssertTrue(result.isVisible)
        XCTAssertEqual(result.distance, 1113, accuracy: 3)
        XCTAssertEqual(result.range, -10...25)
        XCTAssertEqual(result.index(at: 0.6), 2)
        XCTAssertEqual(result.index(at: -1), 0)
        XCTAssertEqual(result.index(at: 2), 2)
        XCTAssertNil(result.index(at: .nan))
        XCTAssertEqual(result.samples[1].coordinate.longitude, 0.001)
    }

    func testMissingHeightLeavesGapButPreservesDistance() throws {
        let result = try profile("""
        <trk><trkseg>
          <trkpt lat="0" lon="0"><ele>10</ele></trkpt>
          <trkpt lat="0" lon="0.01"/>
          <trkpt lat="0" lon="0.02"><ele>20</ele></trkpt>
        </trkseg></trk>
        """)
        XCTAssertEqual(result.distance, 2226, accuracy: 5)
        XCTAssertEqual(result.range, 10...20)
        let middle = try XCTUnwrap(result.index(at: 0.5))
        XCTAssertNil(result.samples[middle].elevation)
    }

    func testSeparateSegmentsAndRoutesDoNotAddConnectingDistance() throws {
        let result = try profile("""
        <trk>
          <trkseg><trkpt lat="0" lon="0"><ele>8</ele></trkpt><trkpt lat="0" lon="0.01"><ele>9</ele></trkpt></trkseg>
          <trkseg><trkpt lat="0" lon="90"><ele>4</ele></trkpt><trkpt lat="0" lon="90.01"><ele>5</ele></trkpt></trkseg>
        </trk>
        <rte><rtept lat="0" lon="-90"><ele>7</ele></rtept><rtept lat="0" lon="-89.99"><ele>1</ele></rtept></rte>
        """)
        XCTAssertEqual(result.distance, 3339, accuracy: 7)
        XCTAssertEqual(result.samples.map { $0.startsSegment }, [true, false, true, false, true, false])
        XCTAssertEqual(result.range, 1...9)
    }


    func testStatsUseOnlyAdjacentRecordedPairs() throws {
        let data = try profile("""
        <trk><trkseg>
          <trkpt lat="0" lon="0"><ele>10</ele><time>2020-01-01T00:00:00Z</time></trkpt>
          <trkpt lat="0" lon="0.001"><ele>20</ele><time>2020-01-01T00:01:00Z</time></trkpt>
          <trkpt lat="0" lon="0.001"><ele>20</ele><time>2020-01-01T00:01:30Z</time></trkpt>
          <trkpt lat="0" lon="0.003"><ele>15</ele><time>2020-01-01T00:03:00Z</time></trkpt>
        </trkseg></trk>
        """)
        let all = data.statistics()
        XCTAssertEqual(all.ascent, 10)
        XCTAssertEqual(all.descent, 5)
        XCTAssertEqual(all.moving, 150)
        XCTAssertEqual(all.stopped, 30)
        XCTAssertEqual(try XCTUnwrap(all.averageSpeed), all.distance / 180, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(all.peakSpeed), 2.47, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(all.averageGrade), 4.49, accuracy: 0.03)
        XCTAssertEqual(try XCTUnwrap(all.peakGrade), 8.98, accuracy: 0.03)
        let part = data.statistics(in: 1...3)
        XCTAssertEqual(part.ascent, 0)
        XCTAssertEqual(part.descent, 5)
        XCTAssertEqual(part.duration, 120)
        XCTAssertEqual(part.distance, 222.6, accuracy: 1)
    }

    func testGapsAndInvalidTimestampsNeverBridge() throws {
        let data = try profile("""
        <trk><trkseg>
          <trkpt lat="1" lon="2"><ele>0</ele><time>2020-01-01T00:02:00Z</time></trkpt>
          <trkpt lat="1" lon="2.01"><time>2020-01-01T00:01:00Z</time></trkpt>
          <trkpt lat="1" lon="2.02"><ele>100</ele></trkpt>
        </trkseg><trkseg>
          <trkpt lat="4" lon="2"><ele>500</ele><time>2020-01-02T00:01:00Z</time></trkpt>
          <trkpt lat="4" lon="2.01"><ele>490</ele><time>2020-01-02T00:01:00Z</time></trkpt>
        </trkseg></trk>
        """)
        let all = data.statistics()
        XCTAssertTrue(all.incompleteTime)
        XCTAssertTrue(all.incompleteHeight)
        XCTAssertNil(all.averageSpeed)
        XCTAssertNil(data.statistics(in: 0...2).peakGrade)
        XCTAssertEqual(all.ascent, 0)
        XCTAssertEqual(all.descent, 10)
        XCTAssertEqual(data.segments(in: 0...4).map { $0.count }, [3, 2])
        XCTAssertTrue(data.segments(in: 2...3).isEmpty)
    }

    func testFlatRouteAtSeaLevelIsVisible() throws {
        let result = try profile("""
        <rte><rtept lat="1" lon="2"><ele>0</ele></rtept><rtept lat="1" lon="3"><ele>0</ele></rtept></rte>
        """)
        XCTAssertTrue(result.isVisible)
        XCTAssertEqual(result.range, 0...0)
    }

    func testHideEmptyAndStationaryProfiles() throws {
        let result = try profile("""
        <trk><trkseg>
          <trkpt lat="2" lon="3"><ele>23</ele></trkpt>
          <trkpt lat="2" lon="3"><ele>22</ele></trkpt>
        </trkseg></trk>
        """)
        XCTAssertFalse(result.isVisible)
        XCTAssertNil(result.index(at: 0))
        XCTAssertFalse(ElevationProfile(GPXRoot()).isVisible)
    }

    func testNoElevationDoesNotEraseDistance() throws {
        let result = try profile("""
        <trk><trkseg><trkpt lat="0" lon="0"/><trkpt lat="0" lon="0.01"/></trkseg></trk>
        """)
        XCTAssertTrue(result.isVisible)
        XCTAssertNil(result.range)
        XCTAssertEqual(result.distance, 1113, accuracy: 3)
    }

    func testInvalidCoordinatesBreakContinuityAndNonFiniteHeightsAreMissing() {
        let root = GPXRoot()
        let segment = GPXTrackSegment()
        let track = GPXTrack()
        let point = GPXTrackPoint(latitude: 1, longitude: 2)
        point.elevation = .infinity
        segment.points = [point, GPXTrackPoint(latitude: 95, longitude: 2),
                          GPXTrackPoint(latitude: 1, longitude: 3)]
        track.segments = [segment]
        root.tracks = [track]
        let result = ElevationProfile(root)
        XCTAssertEqual(result.distance, 0)
        XCTAssertEqual(result.samples.map { $0.startsSegment }, [true, true])
        XCTAssertNil(result.range)
    }
}

@MainActor
final class ElevationMapTests: XCTestCase {
    private func load(_ document: Document, heights: Bool) throws -> (MapView, ElevationProfileView) {
        let xml = """
        <gpx version="1.1" creator="Example" xmlns="http://www.topografix.com/GPX/1/1">
          <trk><trkseg>
            <trkpt lat="1" lon="2">\(heights ? "<ele>60</ele>" : "")</trkpt>
            <trkpt lat="1.01" lon="2.01"/>
            <trkpt lat="1.02" lon="2.02">\(heights ? "<ele>80</ele>" : "")</trkpt>
          </trkseg></trk>
        </gpx>
        """
        try document.read(from: Data(xml.utf8), ofType: "GPX File")
        document.makeWindowControllers()
        let controller = try XCTUnwrap(document.windowControllers.first?.contentViewController as? ViewController)
        let map = try XCTUnwrap(controller.mapView)
        let chart = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? ElevationProfileView }.first)
        let loaded = expectation(forNotification: Notification.Name("GPXFileFinishedLoading"), object: map)
        wait(for: [loaded], timeout: 10)
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(map.overlays.compactMap { $0 as? MKPolyline }.count, 1)
        XCTAssertFalse(chart.isHidden)
        XCTAssertEqual(chart.frame.height, ElevationProfileView.preferredHeight, accuracy: 1)
        XCTAssertEqual(map.frame.minY, chart.frame.maxY, accuracy: 1)
        return (map, chart)
    }

    func testChartDrivesOnlyItsOwnMap() throws {
        let first = Document()
        let second = Document()
        defer { second.close(); first.close() }
        let (map, chart) = try load(first, heights: true)
        let window = try XCTUnwrap(chart.window)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            let location = chart.convert(NSPoint(x: x, y: 100), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                    timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                       timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, characters: "", charactersIgnoringModifiers: "",
                                                       isARepeat: false, keyCode: code))
            chart.keyDown(with: event)
        }
        chart.mouseDown(with: try mouse(.leftMouseDown, 54))
        let marker = try XCTUnwrap(map.annotations.compactMap { $0 as? MKPointAnnotation }.first)
        XCTAssertEqual(marker.coordinate.longitude, 2, accuracy: 0.000001)
        let controller = try XCTUnwrap(first.windowControllers.first?.contentViewController as? ViewController)
        let cursor = try XCTUnwrap(controller.mapView(map, viewFor: marker))
        XCTAssertEqual(cursor.centerOffset, .zero)
        let size = try XCTUnwrap(cursor.image?.size)
        let picker = controller.glassView ?? controller.dropDownMenu
        for sample in try XCTUnwrap(map.elevationProfile).samples {
            let position = map.convert(sample.coordinate, toPointTo: map)
            XCTAssertTrue(map.bounds.insetBy(dx: size.width / 2, dy: size.height / 2).contains(position))
            XCTAssertGreaterThan(position.x - size.width / 2, picker.frame.maxX)
        }
        chart.mouseDragged(with: try mouse(.leftMouseDragged, chart.bounds.midX))
        XCTAssertEqual(marker.coordinate.longitude, 2.01, accuracy: 0.000001)
        chart.mouseUp(with: try mouse(.leftMouseUp, chart.bounds.midX))
        XCTAssertEqual(chart.selection, 0...1)
        XCTAssertEqual(map.overlays.filter { $0 is MKPolyline }.count, 2)
        let (other, _) = try load(second, heights: false)
        XCTAssertTrue(map.annotations.contains { $0 === marker })
        XCTAssertFalse(other.annotations.contains { $0 is MKPointAnnotation })
        window.setContentSize(NSSize(width: 720, height: 480))
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(chart.frame.width, map.frame.width, accuracy: 1)
        XCTAssertEqual(chart.frame.maxY, map.frame.minY, accuracy: 1)
        chart.mouseMoved(with: try mouse(.mouseMoved, chart.bounds.maxX - 14))
        XCTAssertEqual(marker.coordinate.longitude, 2.02, accuracy: 0.000001)
        XCTAssertEqual(marker.coordinate.latitude, 1.02, accuracy: 0.000001)
        XCTAssertEqual(map.annotations.filter { $0 is MKPointAnnotation }.count, 1)
        try key(123)
        XCTAssertEqual(marker.coordinate.longitude, 2.01, accuracy: 0.000001)
        try key(124)
        XCTAssertEqual(marker.coordinate.longitude, 2.02, accuracy: 0.000001)
        chart.mouseDown(with: try mouse(.leftMouseDown, chart.bounds.maxX))
        chart.mouseUp(with: try mouse(.leftMouseUp, 54))
        XCTAssertEqual(chart.selection, 0...2)
        try key(124, flags: .shift)
        XCTAssertEqual(chart.selection, 1...2)
        try key(123, flags: .shift)
        XCTAssertEqual(chart.selection, 0...2)
        XCTAssertEqual(map.overlays.filter { $0 is MKPolyline }.count, 2)
        try key(53)
        XCTAssertNil(chart.selection)
        XCTAssertEqual(map.overlays.filter { $0 is MKPolyline }.count, 1)
        XCTAssertFalse(map.annotations.contains { $0 is MKPointAnnotation })
    }
}

final class PrivacyGuardTests: XCTestCase {
    private func clean(_ segments: [[Double]], radius: Double = 200) throws -> PrivateRoute {
        let tracks = segments.map { values in
            let points = values.map {
                """
                <trkpt lat="0" lon="\($0)">
                  <ele>543</ele><time>2020-01-01T10:00:00Z</time><name>TestPoint</name>
                  <extensions><reading>TestSensor</reading></extensions>
                </trkpt>
                """
            }.joined()
            return "<trkseg>\(points)</trkseg>"
        }.joined()
        let input = """
        <gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1" creator="TestDevice">
          <metadata><name>TestName</name></metadata>
          <wpt lat="0" lon="0"><name>TestLocation</name></wpt>
          <trk><name>TestTrack</name>\(tracks)</trk>
        </gpx>
        """
        let root = try XCTUnwrap(GPXParser(withData: Data(input.utf8)).parsedData())
        return PrivateRoute(profile: ElevationProfile(root), radius: radius)
    }

    func testCopyContainsOnlyTrimmedGeometryAndRoundTrips() throws {
        let route = try clean([[0, 0.001, 0.003, 0.005, 0.007, 0.009, 0.01]])
        let data = try XCTUnwrap(route.data)
        let xml = String(decoding: data, as: UTF8.self)
        for tag in ["Test", "<wpt", "<time", "<ele", "<metadata", "<extensions", "<name", "<link"] {
            XCTAssertFalse(xml.contains(tag))
        }
        let root = try XCTUnwrap(GPXParser(withData: data).parsedData())
        XCTAssertEqual(ElevationProfile(root).samples.map { $0.coordinate.longitude }, [0.003, 0.005, 0.007])
        XCTAssertTrue(root.waypoints.isEmpty)
    }

    func testReturningHomeSplitsTrackAndSuppressesIsolatedPoints() throws {
        let route = try clean([[0, 0.004, 0.005, 0.001, 0.005, 0.001, 0.009, 0.01, 0]])
        XCTAssertEqual(route.lines.map { $0.count }, [2, 2])
        XCTAssertEqual(route.count, 4)
    }

    func testSparseEdgeAcrossProtectedAreaIsNeverReconnected() throws {
        let route = try clean([[0, 0.004, 0.006, -0.006, -0.004, 0]])
        XCTAssertEqual(route.lines.map { $0.count }, [2, 2])
        let copy = try XCTUnwrap(route.data)
        let root = try XCTUnwrap(GPXParser(withData: copy).parsedData())
        XCTAssertEqual(root.tracks.first?.segments.count, 2)
    }

    func testEndpointsAlsoProtectOtherSegments() throws {
        let route = try clean([[0, 0.004, 0.006, 0.01], [0.03, 0.02, 0.01, 0.009, 0.003, 0.004, 0]])
        XCTAssertEqual(route.lines.map { $0.count }, [2, 2])
        XCTAssertFalse(route.lines.joined().contains { $0.longitude == 0.01 })
    }

    func testTooShortOrInvalidRadiusProducesNoFile() throws {
        XCTAssertNil(try clean([[0, 0.001, 0.002]]).data)
        XCTAssertNil(try clean([[0, 0.01, 0.02, 0.03]], radius: .nan).data)
        XCTAssertNil(try clean([[0, 0.01, 0.02, 0.03]], radius: 0).data)
    }

    func testWriteRejectsSourceAndExistingDestinations() throws {
        let route = try clean([[0, 0.01, 0.02, 0.03]])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("source.gpx")
        let copy = folder.appendingPathComponent("copy.gpx")
        let sentinel = Data("Synthetic only".utf8)
        try sentinel.write(to: original)
        XCTAssertThrowsError(try route.writeCopy(to: original, original: original))
        XCTAssertThrowsError(try route.writeCopy(to: original, original: nil))
        XCTAssertEqual(try Data(contentsOf: original), sentinel)
        try route.writeCopy(to: copy, original: original)
        XCTAssertEqual(try Data(contentsOf: copy), route.data)
        XCTAssertThrowsError(try route.writeCopy(to: copy, original: original))
    }
}

final class RouteReplayTests: XCTestCase {
    private func profile(_ lines: [[(Double, Double?, Double?)]]) -> ElevationProfile {
        let root = GPXRoot()
        let track = GPXTrack()
        track.segments = lines.map { line in
            let segment = GPXTrackSegment()
            segment.points = line.map { x, h, seconds in
                let p = GPXTrackPoint(latitude: 0, longitude: x)
                p.elevation = h
                p.time = seconds.map { Date(timeIntervalSince1970: $0) }
                return p
            }
            return segment
        }
        root.tracks = [track]
        return ElevationProfile(root)
    }

    func testTimeInterpolationHoldsRecordedStop() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 0, 0), (0.01, 20, 10), (0.01, 20, 30), (0.02, 10, 40)]])))
        XCTAssertEqual(r.duration, 40)
        XCTAssertEqual(r.frame(at: 0.125).height, 10)
        XCTAssertEqual(r.frame(at: 0.125).climb, 10)
        XCTAssertEqual(r.frame(at: 0.5).speed, 0)
        XCTAssertEqual(r.frame(at: 0.5).coordinate.longitude, 0.01, accuracy: 0.000001)
        XCTAssertEqual(r.frame(at: 2).distance, r.distance, accuracy: 0.001)
        XCTAssertEqual(r.frame(at: .nan).distance, 0)
    }

    func testDistanceFallbackDoesNotInventValues() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 0, 10), (0.01, nil, 2), (0.03, nil, nil)]])))
        let frame = r.frame(at: 0.5)
        XCTAssertNil(r.duration)
        XCTAssertNil(frame.speed)
        XCTAssertNil(frame.elapsed)
        XCTAssertNil(frame.height)
        XCTAssertNil(frame.climb)
        XCTAssertEqual(frame.coordinate.longitude, 0.015, accuracy: 0.000001)
    }

    func testSegmentBreakConsumesNoTimeAndNeverFliesAcrossGap() throws {
        let p = profile([[(0, 0, 0), (0.01, 10, 10)], [(80, 200, 1000), (80.01, 220, 1010)]])
        let r = try XCTUnwrap(RouteReplay(p))
        XCTAssertEqual(r.duration, 20)
        XCTAssertLessThan(r.frame(at: 0.499).coordinate.longitude, 0.02)
        XCTAssertEqual(r.frame(at: 0.5).coordinate.longitude, 80)
        XCTAssertEqual(r.frame(at: 1).climb, 30)
        XCTAssertNil(RouteReplay(p, section: 1...2))
    }

    func testSectionResetsDistanceTimeAndGain() throws {
        let p = profile([[(0, 1, 0), (0.01, 40, 100), (0.04, 55, 160), (0.06, 100, 200)]])
        let r = try XCTUnwrap(RouteReplay(p, section: 1...2))
        XCTAssertEqual(r.duration, 60)
        XCTAssertEqual(r.frame(at: 0).distance, 0)
        XCTAssertEqual(r.frame(at: 1).climb, 15)
        XCTAssertEqual(r.frame(at: 1).coordinate.longitude, 0.04, accuracy: 0.00001)
        XCTAssertNil(RouteReplay(p, section: 0...5))
        XCTAssertNil(RouteReplay(p, section: 0...0))
    }

    func testShortWayAcrossDateLine() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(179.99, nil, nil), (-179.99, nil, nil)]])))
        XCTAssertEqual(abs(r.frame(at: 0.5).coordinate.longitude), 180, accuracy: 0.0001)
    }

    func testMovieCancellationAndOverwriteProtection() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, nil, nil), (0.01, nil, nil)]])))
        let scene = ReplayScene(r, unit: .metric)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        let job = Progress(totalUnitCount: 1)
        job.cancel()
        XCTAssertThrowsError(try MovieExporter.render(scene, follow: true, seconds: 1, to: url, progress: job))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let original = Data("Synthetic".utf8)
        try original.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try MovieExporter.render(scene, follow: true, seconds: 1, to: url,
                                                       progress: Progress(totalUnitCount: 1)))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testMovieEncodesDecodableSilentH264() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 1, 0), (0.01, 40, 10), (0.02, 11, 20)]])))
        let finished = expectation(description: "Encode and decode on a worker queue")
        DispatchQueue.global(qos: .default).async {
            defer { finished.fulfill() }
            do { try Self.checkMovie(r, terrain: nil) }
            catch { XCTFail("Movie validation failed: \(error)") }
        }
        wait(for: [finished], timeout: 90)
    }

    private static func checkMovie(_ r: RouteReplay, terrain: TerrainScene?,
                                   quality: MovieExporter.Quality = .fullHD, look: TerrainLook = TerrainLook()) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try MovieExporter.render(ReplayScene(r, unit: .metric), follow: true, seconds: 1, to: url,
                                 progress: Progress(totalUnitCount: 1), terrain: terrain, quality: quality, look: look)
        let bytes = try Data(contentsOf: url, options: .alwaysMapped)
        let dates = try MovieHeaderDates.fields(in: bytes)
        XCTAssertEqual(dates.count, 3)
        for range in dates { XCTAssertTrue(bytes[range].allSatisfy { $0 == 0 }) }
        let asset = AVURLAsset(url: url)
        let video = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
        XCTAssertEqual(asset.tracks.count, 1)
        let loaded = XCTestExpectation(description: "Read movie metadata asynchronously")
        asset.loadValuesAsynchronously(forKeys: ["metadata"]) {
            XCTAssertEqual(asset.statusOfValue(forKey: "metadata", error: nil), .loaded)
            XCTAssertTrue(asset.metadata.isEmpty)
            loaded.fulfill()
        }
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 10), .completed)
        let descriptions = try XCTUnwrap(video.formatDescriptions as? [CMFormatDescription])
        let description = try XCTUnwrap(descriptions.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(description), kCMVideoCodecType_H264)
        var size = terrain == nil ? CGSize(width: 1280, height: 720) :
            (quality == .uhd ? CGSize(width: 3840, height: 2160) : CGSize(width: 1920, height: 1080))
        if look.studio?.portrait == true { size = CGSize(width: size.height, height: size.width) }
        XCTAssertEqual(video.preferredTransform, .identity)
        XCTAssertEqual(video.naturalSize, size)
        XCTAssertEqual(video.nominalFrameRate, 30, accuracy: 0.1)
        XCTAssertEqual(asset.duration.seconds, 1, accuracy: 0.01)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            let image = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(sample).seconds, Double(count)/30, accuracy: 0.0001)
            XCTAssertEqual(CVPixelBufferGetWidth(image), Int(size.width))
            XCTAssertEqual(CVPixelBufferGetHeight(image), Int(size.height))
            count += 1
        }
        XCTAssertEqual(count, 30)
        XCTAssertEqual(reader.status, .completed)
    }
}

extension RouteReplayTests {
    func testTerrainExportDecodesFullHD() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 100, 0), (0.01, 180, 10), (0.02, 150, 20)]])))
        let finished = expectation(description: "Decode 1080p")
        DispatchQueue.global().async {
            defer { finished.fulfill() }
            do { try Self.checkMovie(r, terrain: TerrainScene(r, unit: .metric)) }
            catch { XCTFail("Terrain movie validation failed: \(error)") }
        }
        wait(for: [finished], timeout: 90)
    }

    func testTerrainCameraSeeksDeterministicallyAndReturnsToOverview() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(179.99, 100, 0), (-179.99, 500, 60)]])))
        let renderer = try TerrainScene(r, unit: .metric)
        XCTAssertFalse(renderer.measured)
        let a = renderer.camera(at: r.frame(at: 0), follow: true)
        let b = renderer.camera(at: r.frame(at: 0.5), follow: true)
        let c = renderer.camera(at: r.frame(at: 1), follow: true)
        XCTAssertGreaterThan(a.distance, b.distance)
        XCTAssertEqual(c.distance, a.distance)
        XCTAssertNotEqual(a.rightY, c.rightY)
        XCTAssertEqual(b.x, 0, accuracy: 0.0001)
        XCTAssertEqual(b.z, renderer.camera(at: r.frame(at: 0.5), follow: true).z)
        XCTAssertEqual(renderer.camera(at: r.frame(at: 0.25), follow: false).x, 0)
    }

    func testTerrainRejectsMissingHeightsAndMalformedTiles() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, nil, nil), (0.01, 0, nil)]])))
        XCTAssertThrowsError(try TerrainScene(r, unit: .metric))
        XCTAssertNil(TerrainTile(name: "N00E000.hgt", data: Data([1])))
        let bytes = Data(repeating: 0, count: 1201*1201*2)
        XCTAssertNil(TerrainTile(name: "N90E000.hgt", data: bytes))
        XCTAssertNil(TerrainTile(name: "invalid.hgt", data: bytes))
        let tile = try XCTUnwrap(TerrainTile(name: "S01W001.hgt", data: bytes))
        XCTAssertEqual(tile.key.west, -1)
        XCTAssertThrowsError(try TerrainScene(r, unit: .metric, tiles: TerrainTiles([tile])))
    }

    func testLocalHeightGridWithoutGPXHeights() throws {
        let xml = """
        <gpx version="1.1" creator="Example" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><trkseg><trkpt lat="0.5" lon="0.48"/><trkpt lat="0.5" lon="0.52"/></trkseg></trk></gpx>
        """
        let root = try XCTUnwrap(GPXParser(withData: Data(xml.utf8)).parsedData())
        let r = try XCTUnwrap(RouteReplay(ElevationProfile(root)))
        var bytes = Data(repeating: 0, count: 1201*1201*2)
        bytes.withUnsafeMutableBytes { raw in
            let values = raw.bindMemory(to: Int16.self)
            for row in 0..<1201 {
                for col in 500...700 { values[row*1201+col] = Int16((col-600)*5).bigEndian }
            }
        }
        let tile = try XCTUnwrap(TerrainTile(name: "N00E000.hgt", data: bytes))
        let scene = try TerrainScene(r, unit: .metric, tiles: TerrainTiles([tile]))
        XCTAssertTrue(scene.measured)
        let a = scene.camera(at: r.frame(at: 0.25), follow: true)
        let b = scene.camera(at: r.frame(at: 0.75), follow: true)
        XCTAssertGreaterThan(b.z, a.z)
        let voids = Data(repeating: 0x80, count: bytes.count)
        var bad = voids
        bad[2*(600*1201+600)+1] = 0
        let broken = try XCTUnwrap(TerrainTile(name: "N00E000.hgt", data: bad))
        XCTAssertThrowsError(try TerrainScene(r, unit: .metric, tiles: TerrainTiles([broken])))
    }
}

final class HeightMosaicTests: XCTestCase {
    private func tile(_ name: String, _ meters: Int16, side: Int = 1201) throws -> TerrainTile {
        var data = Data(count: side * side * 2)
        data.withUnsafeMutableBytes { raw in
            raw.bindMemory(to: Int16.self).initialize(repeating: meters.bigEndian)
        }
        return try XCTUnwrap(TerrainTile(name: name, data: data))
    }

    private func height(_ grid: TerrainTiles.Mosaic, _ x: Int, _ y: Int) -> Float {
        let s = grid.samples[y*1025+x]
        return s.sum / s.weight
    }

    func testSharedEdgePreservesSteepSlopes() throws {
        func slope(_ name: String, _ west: Bool) throws -> TerrainTile {
            var bytes = Data(count: 2 * 1201 * 1201)
            bytes.withUnsafeMutableBytes { raw in
                let h = raw.bindMemory(to: Int16.self)
                for row in 0...1200 {
                    h[row*1201 + (west ? 1199 : 1)] = Int16(west ? -100 : 100).bigEndian
                }
            }
            return try XCTUnwrap(TerrainTile(name: name, data: bytes))
        }
        let set = try TerrainTiles([slope("N00W001.hgt", true), slope("N00E000.hgt", false)])
        let g = try set.mosaic(latitude: 0.5, longitude: 0, span: 0.1, cosLatitude: 1)
        XCTAssertEqual(g.tileCount, 2)
        XCTAssertEqual(height(g,512,512), 0, accuracy: 0.001)
        // Each grid step covers 0.33 / 1024 degrees. A blend of neighbouring
        // slopes instead of their shared boundary would flatten this ramp.
        let step = Float(0.33 / 1024 * 1200 * 100)
        XCTAssertEqual(height(g,511,512), -step, accuracy: 0.001)
        XCTAssertEqual(height(g,513,512), step, accuracy: 0.001)
    }

    func testFourTilesKeepOrientationAndShareOneCorner() throws {
        let files = try [tile("S01W001.hgt", -50), tile("S01E000.hgt", 50),
                         tile("N00W001.hgt", 150), tile("N00E000.hgt", 250)]
        let g = try TerrainTiles(files.reversed()).mosaic(latitude: 0, longitude: 0, span: 0.1, cosLatitude: 1)
        XCTAssertEqual(g.tileCount, 4)
        XCTAssertEqual(height(g,0,0), -50)
        XCTAssertEqual(height(g,1024,0), 50)
        XCTAssertEqual(height(g,0,1024), 150)
        XCTAssertEqual(height(g,1024,1024), 250)
        XCTAssertEqual(height(g,512,512), 100, accuracy: 0.001)
        XCTAssertEqual(height(g,0,512), 50, accuracy: 0.001)
        let other = try TerrainTiles(files).mosaic(latitude: 0, longitude: 0, span: 0.1, cosLatitude: 1)
        for i in stride(from: 0, to: g.samples.count, by: 457) {
            XCTAssertEqual(g.samples[i].sum, other.samples[i].sum)
            XCTAssertEqual(g.samples[i].weight, other.samples[i].weight, accuracy: 0.00001)
            XCTAssertEqual(g.samples[i].weight, 1, accuracy: 0.00001)
        }
    }

    func testMixedResolutionsAndDateLine() throws {
        let east = try tile("N00E179.SRTMGL1.hgt", 940, side: 3601)
        let west = try tile("n00w180.hgt", 960)
        let tiles = try TerrainTiles([east, west])
        for lon in [-180.0,180.0] {
            let g = try tiles.mosaic(latitude: 0.5, longitude: lon, span: 0.1, cosLatitude: 1)
            XCTAssertEqual(height(g,100,512), 940)
            XCTAssertEqual(height(g,512,512), 950, accuracy: 0.001)
            XCTAssertEqual(height(g,900,512), 960)
        }
    }

    func testOnlyNeededFilesAreReadAndMissingTilesReported() throws {
        let keys = ["N00E000.hgt", "N00E001.hgt", "N01E000.hgt"]
        // No files exist here. Missing coverage must be detected before I/O.
        let urls = keys.map { FileManager.default.temporaryDirectory.appendingPathComponent($0) }
        let indexed = try TerrainTiles(urls: urls)
        XCTAssertThrowsError(try indexed.mosaic(latitude: 1, longitude: 1, span: 0.05, cosLatitude: 1)) {
            XCTAssertEqual($0 as? TerrainTiles.Failure, .missing([TerrainKey(south: 1, west: 1)]))
        }
        let extra = try tile("S01W001.hgt", .min)
        let actual = try tile("N00E000.hgt", 12)
        let g = try TerrainTiles([extra,actual]).mosaic(latitude: 0.5, longitude: 0.5, span: 0.1, cosLatitude: 1)
        XCTAssertEqual(g.tileCount, 1)
        XCTAssertEqual(height(g,512,512), 12)
    }

    func testRejectsDuplicateInvalidAndVoidTiles() throws {
        XCTAssertNil(TerrainKey(name: "N00E180.hgt"))
        XCTAssertNil(TerrainKey(name: "N00E000.hgt.zip"))
        let a = try tile("N00E000.hgt", 123)
        let b = try tile("n00e000.srtmgl3.hgt", 123)
        XCTAssertThrowsError(try TerrainTiles([a,b])) {
            XCTAssertEqual($0 as? TerrainTiles.Failure, .duplicate)
        }
        let missing = try tile("N00E001.hgt", .min)
        let set = try TerrainTiles([a,missing])
        XCTAssertThrowsError(try set.mosaic(latitude: 0.5, longitude: 1, span: 0.1, cosLatitude: 1)) {
            XCTAssertEqual($0 as? TerrainTiles.Failure, .void)
        }
        XCTAssertThrowsError(try set.mosaic(latitude: 89.99, longitude: 1, span: 0.1, cosLatitude: 0.001)) {
            XCTAssertEqual($0 as? TerrainTiles.Failure, .unsupportedArea)
        }
    }
}

extension HeightMosaicTests {
    func testMeasuredReplaySkipsGapsAndKeepsTheSameViewWhenSeeking() throws {
        let xml = """
        <gpx version="1.1" creator="Example" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><trkseg><trkpt lat="0.5" lon="-0.1"/><trkpt lat="0.5" lon="-0.05"/></trkseg>
        <trkseg><trkpt lat="0.5" lon="0.05"/><trkpt lat="0.5" lon="0.1"/></trkseg></trk></gpx>
        """
        let root = try XCTUnwrap(GPXParser(withData: Data(xml.utf8)).parsedData())
        let replay = try XCTUnwrap(RouteReplay(ElevationProfile(root)))
        let tiles = try TerrainTiles([tile("N00W001.hgt", 400), tile("N00E000.hgt", 400)])
        let scene = try TerrainScene(replay, unit: .metric, tiles: tiles)
        XCTAssertEqual(scene.tileCount, 2)
        let before = scene.camera(at: replay.frame(at: 0.4999), follow: true)
        let after = scene.camera(at: replay.frame(at: 0.5001), follow: true)
        XCTAssertLessThan(before.x, -0.249)
        XCTAssertGreaterThan(after.x, 0.249)
        XCTAssertEqual(before.x, scene.camera(at: replay.frame(at: 0.4999), follow: true).x)
    }
}

extension RouteReplayTests {
    private func mountainScene() throws -> TerrainScene {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 110, nil), (0.01, 450, nil), (0.02, 150, nil)]])))
        return try TerrainScene(r, unit: .metric)
    }

    func testTimeOfDayIsIndependentOfLocalClockAndSeeks() {
        for preset in TerrainTime.allCases where preset != .cycle {
            let look = TerrainLook(time: preset)
            XCTAssertEqual(look.sun(at: 0), look.sun(at: 1))
        }
        let cycle = TerrainLook()
        XCTAssertEqual(cycle.sun(at: .nan), cycle.sun(at: 0))
        XCTAssertEqual(cycle.sun(at: 1.1), cycle.sun(at: 1))
        XCTAssertGreaterThan(cycle.sun(at: 0).x, 0)
        XCTAssertLessThan(cycle.sun(at: 0.85).x, 0)
        XCTAssertGreaterThan(cycle.sun(at: 0.5).z, 0.5)
        XCTAssertLessThan(cycle.sun(at: 1).z, 0)
        for i in 0...100 {
            let v = cycle.sun(at: Double(i)/100)
            XCTAssertEqual(v.x*v.x + v.y*v.y + v.z*v.z, 1, accuracy: 0.0001)
        }
    }

    func testTerrainExportDecodesUHD() throws {
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 100, 0), (0.01, 180, 10), (0.02, 150, 20)]])))
        let finished = expectation(description: "Decode all 30 frames of the 4K movie")
        DispatchQueue.global().async {
            defer { finished.fulfill() }
            do { try Self.checkMovie(r, terrain: TerrainScene(r, unit: .metric), quality: .uhd) }
            catch { XCTFail("UHD movie validation failed") }
        }
        wait(for: [finished], timeout: 90)
    }

    func testTerrainRejectsIncorrectTargetBeforeDrawing() throws {
        let scene = try mountainScene()
        var pixel: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, nil, &pixel), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixel)
        XCTAssertThrowsError(try scene.render(into: buffer, at: 0, follow: false, look: TerrainLook()))
    }

    // Sample only the terrain between the two HUD gradients. The camera and
    // progress are identical, so a change of text cannot make this test pass.
    private func terrainSamples(_ scene: TerrainScene, _ look: TerrainLook) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8,
            bytesPerRow: 2560, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: 0.5, y: 0.5)
        try scene.draw(context, at: 0.54, follow: true, width: 640, look: look)
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var samples = [UInt8]()
        for y in stride(from: 76, to: 226, by: 3) {
            for x in stride(from: 0, to: 640, by: 3) {
                let b = y * 2560 + x * 4
                samples.append(bytes[b])
                samples.append(bytes[b+1])
                samples.append(bytes[b+2])
            }
        }
        return samples
    }

    func testMetalLightsShadowsHazeAndRepeatableSeek() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "Requires a Metal device")
        let scene = try mountainScene()
        XCTAssertTrue(scene.usesMetal)
        let sunrise = TerrainLook(time: .sunrise)
        let first = try terrainSamples(scene, sunrise)
        func changes(_ look: TerrainLook) throws -> Int {
            let next = try terrainSamples(scene, look)
            return zip(first,next).filter { abs(Int($0.0)-Int($0.1)) >= 3 }.count
        }
        XCTAssertGreaterThan(try changes(TerrainLook(time: .sunrise, shadows: false)), 100)
        XCTAssertGreaterThan(try changes(TerrainLook(time: .sunrise, haze: false)), 100)
        XCTAssertGreaterThan(try changes(TerrainLook(time: .night)), first.count/2)
        XCTAssertGreaterThan(try changes(TerrainLook(time: .sunset)), 1000)
        let again = try terrainSamples(scene, sunrise)
        XCTAssertTrue(again == first)
    }
}

final class MovieHeaderTests: XCTestCase {
    private func box(_ type: String, _ body: Data, extended: Bool = false) -> Data {
        let n = UInt8(body.count + (extended ? 16 : 8))
        var bytes = Data([0,0,0,extended ? 1 : n]) + Data(type.utf8)
        if extended { bytes += Data([0,0,0,0,0,0,0,n]) }
        return bytes + body
    }

    func testOnlyHeaderClocksAreCleared() throws {
        let frame = box("mdat",Data("mvhd and tkhd in sample data".utf8))
        let a = Data([0,0,0,1]) + Data(repeating: 5, count: 8) + Data([11,12])
        let b = Data([1,0,0,7]) + Data(repeating: 6, count: 16) + Data([13,14])
        let media = box("mdia",box("mdhd",b))
        let track = box("trak",box("tkhd",a)+media)
        let data = frame + box("moov",box("mvhd",b)+track,extended:true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try MovieHeaderDates.clear(in: url)
        let cleaned = try Data(contentsOf: url)
        XCTAssertEqual(cleaned.count, data.count)
        XCTAssertEqual(cleaned.prefix(frame.count), frame)
        let changed = data.indices.filter { data[$0] != cleaned[$0] }
        XCTAssertEqual(changed.count, 40)
        XCTAssertTrue(changed.allSatisfy { (data[$0] == 5 || data[$0] == 6) && cleaned[$0] == 0 })
    }

    func testUnrecognizedOrTruncatedHeaderIsRejected() {
        let tiny = Data([0,0,0,3]) + Data("moov".utf8)
        let huge = Data([0,0,0,1]) + Data("moov".utf8) + Data(repeating: 255, count: 8)
        let unknown = box("moov",box("mvhd",Data(repeating: 3,count: 64)))
        for data in [Data(),tiny,huge,unknown,box("moov",Data([1,2]))] {
            XCTAssertThrowsError(try MovieHeaderDates.fields(in: data))
        }
    }
}

extension RouteReplayTests {
    func testFlightKeysStayOrderedWhenEditedAndDragged() throws {
        var path = FlightTrack()
        var p = FlightPose.origin
        XCTAssertFalse(path.set(p, at: .nan))
        for t in [1.0, -0.5, 0.6, 0.3] { XCTAssertTrue(path.set(p, at: t)) }
        XCTAssertEqual(path.keys.map(\.time), [0, 0.3, 0.6, 1])
        p.heading = 370
        p.altitude = .nan
        p.tilt = 95
        XCTAssertTrue(path.set(p, at: 0.301))
        XCTAssertEqual(path.keys.count, 4)
        XCTAssertEqual(path.keys[1].pose.heading, 10)
        XCTAssertEqual(path.keys[1].pose.altitude, FlightPose.origin.altitude)
        XCTAssertEqual(path.keys[1].pose.tilt, 78)
        let t = try XCTUnwrap(path.retime(index: 1, to: 0.9))
        XCTAssertEqual(t, 0.6 - FlightTrack.spacing, accuracy: 1e-10)
        XCTAssertEqual(path.index(at: t), 1)
        XCTAssertEqual(path.index(at: 0.6), 2)
        XCTAssertNil(path.retime(index: 4, to: 0))
        XCTAssertNil(path.retime(index: 0, to: .infinity))
        path.remove(at: t)
        XCTAssertEqual(path.keys.map(\.time), [0, 0.6, 1])
        for time in [1.0, 0, 0.6] { path.remove(at: time) }
        XCTAssertEqual(path.keys.count, 1)
        XCTAssertEqual(path.pose(at: 1), path.pose(at: 0))
        for i in 0...100 { path.set(.origin, at: Double(i)/100) }
        XCTAssertEqual(path.keys.count, FlightTrack.limit)
        XCTAssertFalse(path.set(p, at: 1))
        XCTAssertTrue(path.set(p, at: 0))
    }

    func testCameraTakesShortArcAndHoldsTheEndpoints() {
        var track = FlightTrack()
        var p = FlightPose.origin
        p.heading = 175
        track.set(p, at: 0.1)
        p.heading = -175
        p.east = 0.9
        track.set(p, at: 0.6)
        p.heading = -160
        p.east = 0.4
        track.set(p, at: 0.81)
        XCTAssertEqual(track.pose(at: 0).heading, 175)
        XCTAssertEqual(track.pose(at: 1), p)
        XCTAssertEqual(track.pose(at: 0.6).heading, -175)
        var previous = track.pose(at: 0)
        for i in 1...900 {
            let frame = track.pose(at: Double(i)/900)
            XCTAssertLessThan(abs(FlightPose.wrap(frame.heading - previous.heading)), 0.2)
            XCTAssertTrue((0...0.90001).contains(frame.east))
            previous = frame
        }
    }

    func testAutomaticAndManualFlightsClearTheGround() throws {
        let scene = try mountainScene()
        XCTAssertEqual(scene.flight.peaks.count, 5)
        XCTAssertEqual(scene.flight.track.keys.count, 6)
        for (a,b) in zip(scene.flight.peaks, scene.flight.peaks.dropFirst()) {
            XCTAssertGreaterThan(hypot(a.x-b.x, a.y-b.y), 0.001)
        }
        var studio = CinematicStudio()
        for key in scene.flight.track.keys {
            var low = key.pose
            low.altitude = 0
            studio.track.set(low, at: key.time)
        }
        for mode in [CinematicStudio.Camera.peaks, .route, .custom] {
            studio.camera = mode
            for i in 0...450 {
                let pose = scene.studioPose(studio, at: Double(i)/450)
                XCTAssertGreaterThanOrEqual(scene.clearance(pose), 0.03399)
                XCTAssertEqual(pose, pose.bounded)
            }
        }
        var eye = FlightPose.origin
        eye.tilt = 0
        let ahead = ATPoint(x: eye.east, y: eye.north + 1, z: eye.altitude)
        let behind = ATPoint(x: eye.east, y: eye.north - 1, z: eye.altitude)
        XCTAssertEqual(eye.project(ahead, portrait: true), CGPoint(x: 360, y: 640))
        XCTAssertEqual(eye.project(ahead, portrait: false), CGPoint(x: 640, y: 360))
        XCTAssertNil(eye.project(behind, portrait: true))
    }

    func testStudioWeatherIsAnimatedAndSeekable() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "Requires Metal")
        let scene = try mountainScene()
        var studio = CinematicStudio()
        studio.camera = .custom
        studio.track.set(scene.flight.track.pose(at: 0.5), at: 0)
        func frame(_ t: Double, clouds: Float, snow: Float) throws -> Data {
            var s = studio
            s.clouds = clouds
            s.snow = snow
            let c = try XCTUnwrap(CGContext(data: nil, width: 360, height: 640, bitsPerComponent: 8,
                bytesPerRow: 1440, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.scaleBy(x: 0.5, y: 0.5)
            try scene.draw(c, at: t, follow: true, width: 360, look: TerrainLook(time: .sunset, studio: s))
            return Data(bytes: try XCTUnwrap(c.data), count: 1440 * 640)
        }
        let clear = try frame(0.25, clouds: 0, snow: 0)
        XCTAssertEqual(clear, try frame(0.90, clouds: 0, snow: 0))
        let clouds = try frame(0.25, clouds: 1, snow: 0)
        let flakes = try frame(0.25, clouds: 0, snow: 1)
        XCTAssertNotEqual(clear, clouds)
        XCTAssertNotEqual(clear, flakes)
        XCTAssertNotEqual(clouds, try frame(0.45, clouds: 1, snow: 0))
        XCTAssertNotEqual(flakes, try frame(0.45, clouds: 0, snow: 1))
        XCTAssertEqual(clouds, try frame(0.25, clouds: 1, snow: 0))
        XCTAssertEqual(flakes, try frame(0.25, clouds: 0, snow: 1))
    }

    func testStudioEncodesPortraitFullHDAndUHD() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "Requires Metal")
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 110, nil), (0.01, 450, nil), (0.02, 150, nil)]])))
        let finished = expectation(description: "Decode both portrait sizes")
        DispatchQueue.global().async {
            defer { finished.fulfill() }
            do {
                let scene = try TerrainScene(r, unit: .metric)
                var studio = CinematicStudio()
                try Self.checkMovie(r, terrain: scene, look: TerrainLook(studio: studio))
                studio.camera = .route
                studio.overlay = .stats
                try Self.checkMovie(r, terrain: scene, quality: .uhd, look: TerrainLook(studio: studio))
            } catch { XCTFail("Portrait movie validation failed") }
        }
        wait(for: [finished], timeout: 90)
    }
}

extension RouteReplayTests {
    func testCameraFileRoundTripContainsOnlyRelativeKeys() throws {
        var path = FlightTrack()
        XCTAssertThrowsError(try path.encoded())
        for i in 0..<FlightTrack.limit {
            var p = FlightPose.origin
            p.heading = Float(i) * 11
            path.set(p, at: Double(i) / Double(FlightTrack.limit - 1))
        }
        _ = path.retime(index: 3, to: 0.9)
        let data = try path.encoded()
        XCTAssertEqual(try FlightTrack.decode(data), path)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "keys"])
        let keys = try XCTUnwrap(object["keys"] as? [[String: Any]])
        XCTAssertEqual(keys.count, FlightTrack.limit)
        for key in keys {
            XCTAssertEqual(Set(key.keys), ["time", "pose"])
            let pose = try XCTUnwrap(key["pose"] as? [String: Any])
            XCTAssertEqual(Set(pose.keys), ["east", "north", "altitude", "heading", "tilt"])
        }
    }

    func testCameraFileRejectsUnusableKeysBeforeReplacingTheFlight() throws {
        let flight = try mountainScene().flight.track
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: flight.encoded()) as? [String: Any])
        let keys = try XCTUnwrap(object["keys"] as? [[String: Any]])
        func reject(_ keys: [[String: Any]], version: Int = 1) throws {
            let data = try JSONSerialization.data(withJSONObject: ["version": version, "keys": keys])
            XCTAssertThrowsError(try FlightTrack.decode(data))
        }
        try reject([], version: 1)
        try reject(keys, version: 2)
        try reject(Array(keys.reversed()))
        try reject(Array(repeating: keys[0], count: 2))
        try reject(Array(repeating: keys[0], count: FlightTrack.limit + 1))
        var invalid = keys[0]
        invalid["time"] = -0.5
        try reject([invalid])
        invalid["time"] = 0.001
        try reject([keys[0], invalid])
        var pose = try XCTUnwrap(invalid["pose"] as? [String: Any])
        pose["altitude"] = 300
        invalid["pose"] = pose
        try reject([invalid])
        XCTAssertThrowsError(try FlightTrack.decode(Data(repeating: 32, count: FlightTrack.maxBytes + 1)))
    }
}

final class StudioSoundTests: XCTestCase {
    func testBeatsUseRecordedAttacksAndPresentationFrames() {
        for (seconds, count) in [(15,21),(30,45),(60,90)] {
            let grid = BeatGrid(seconds: seconds)
            XCTAssertEqual(grid.beats.count, count)
            XCTAssertEqual(grid.beats.first?.frame, 0)
            for beat in grid.beats {
                XCTAssertEqual(beat.position * Double(grid.lastFrame), Double(beat.frame), accuracy: 1e-8)
                XCTAssertLessThanOrEqual(abs(beat.sample - beat.frame*1600), 800)
                XCTAssertEqual(grid.snap(beat.position), beat.position)
            }
            XCTAssertEqual(grid.snap(0), 0)
            XCTAssertEqual(grid.snap(1), 1)
            XCTAssertEqual(grid.snap(0.995), 0.995)
        }
        XCTAssertEqual(BeatGrid(seconds: 15).beats[12].sample, 7515*48)
        XCTAssertEqual(BeatGrid(seconds: 30).beats[12].sample, 7520*48)
        XCTAssertEqual(BeatGrid(seconds: 60).beats[45].sample, 30010*48)
        XCTAssertTrue(BeatGrid(seconds: 1).beats.isEmpty)
    }

    func testAlignmentPreservesPosesAndRawTimesAcrossEdits() {
        var studio = CinematicStudio()
        studio.seconds = 15
        studio.camera = .custom
        let times = [0,0.19,0.255,0.39,0.495,0.59,0.79,0.89,1]
        for (i,t) in times.enumerated() {
            var p = FlightPose.origin
            p.heading = Float(i*12)
            studio.track.set(p, at: t)
        }
        let raw = studio.track
        studio.beatSync = true
        let path = studio.cameraTrack(FlightTrack())
        XCTAssertEqual(path.keys.map(\.pose), raw.keys.map(\.pose))
        XCTAssertEqual(path.keys.first, raw.keys.first)
        XCTAssertEqual(path.keys.last, raw.keys.last)
        let interior = path.keys.dropFirst().dropLast()
        XCTAssertEqual(interior.filter { k in studio.grid.beats.contains { $0.position == k.time } }.count, 6)
        // The last manual key lies in the chord decay, past all recorded hits.
        XCTAssertEqual(path.keys[7].time, times[7])
        for key in interior { XCTAssertEqual(path.pose(at: key.time), key.pose) }
        XCTAssertEqual(path.keys[4].time, 225.0/449, accuracy: 1e-10)
        XCTAssertEqual(path.keys[1].time, 94.0/449, accuracy: 1e-10)
        XCTAssertNotEqual(path, raw)
        studio.seconds = 30
        XCTAssertNotEqual(studio.cameraTrack(FlightTrack()), path)
        studio.beatSync = false
        XCTAssertEqual(studio.cameraTrack(FlightTrack()), raw)
        studio.camera = .peaks
        studio.beatSync = true
        studio.seconds = 15
        XCTAssertEqual(studio.cameraTrack(raw), path)
    }

    func testCrowdedKeysNeverCollapseOrOvertake() {
        var path = FlightTrack()
        for i in 0..<FlightTrack.limit { path.set(.origin, at: 0.12 + Double(i)*0.004) }
        let keys = path.aligned(to: BeatGrid(seconds: 15)).keys
        XCTAssertEqual(keys.count, FlightTrack.limit)
        for (first,second) in zip(keys, keys.dropFirst()) {
            XCTAssertGreaterThanOrEqual(second.time-first.time, FlightTrack.spacing - 1e-10)
        }
    }

    func testStereoEditsFitAllDurationsAndStayBelowClipping() throws {
        for seconds in [15,30,60] {
            try autoreleasepool {
                let pcm = try StudioPCM(seconds: seconds)
                XCTAssertEqual(pcm.music.count, seconds*48000*4+44)
                XCTAssertEqual(pcm.wind.count, pcm.music.count)
                XCTAssertEqual(pcm.envelope(columns: 127).count, 127)
                let music = pcm.music.dropFirst(44), wind = pcm.wind.dropFirst(44)
                for stem in [music, wind] {
                    XCTAssertEqual(Array(stem.prefix(4)), [0,0,0,0])
                    XCTAssertEqual(Array(stem.suffix(4)), [0,0,0,0])
                }
                var peaks = [Int]()
                for stem in [music, wind] {
                    let peak = stem.withUnsafeBytes { bytes in
                        bytes.bindMemory(to: Int16.self).reduce(0) { max($0, abs(Int($1))) }
                    }
                    peaks.append(peak)
                }
                XCTAssertGreaterThan(peaks[0], 15000)
                XCTAssertGreaterThan(peaks[1], 3000)
                XCTAssertLessThan(peaks.reduce(0,+), 32000)
                if seconds == 60 {
                    for stem in [music, wind] {
                        let j = 44 + 30*48000*4
                        let step = stem.withUnsafeBytes { raw -> Int in
                            let samples = raw.bindMemory(to: Int16.self)
                            let i = (j-44)/2
                            return abs(Int(samples[i])-Int(samples[i-2]))
                        }
                        XCTAssertLessThan(step, 3000)
                    }
                }
            }
        }
        XCTAssertThrowsError(try StudioPCM(seconds: 14))
    }

    func testMuteAndIndependentChannelsUseIdenticalSampleOffsets() throws {
        let pcm = try StudioPCM(seconds: 15)
        var data = Data(count: 6400)
        for frame in [0,1,112,224,225,400,449] {
            let start = 44 + 6400*frame
            data.withUnsafeMutableBytes { pcm.fill($0, frame: frame, mix: StudioMix(score: 1, wind: 0)) }
            XCTAssertEqual(data, pcm.music[start..<(start+6400)])
            data.withUnsafeMutableBytes { pcm.fill($0, frame: frame, mix: StudioMix(score: 0, wind: 1)) }
            XCTAssertEqual(data, pcm.wind[start..<(start+6400)])
            data.withUnsafeMutableBytes { pcm.fill($0, frame: frame, mix: .silent) }
            XCTAssertEqual(data, Data(count: 6400))
        }
        XCTAssertFalse(StudioMix(score: -1, wind: .nan).audible)
        XCTAssertTrue(StudioMix(score: 0, wind: 1).audible)
        XCTAssertFalse(StudioMix(score: 0, wind: 0).audible)
        XCTAssertEqual(StudioMix(score: 2).musicLevel, 1)
    }
}

extension RouteReplayTests {
    func testStudioStereoExportTimingPrivacyAndDecode() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "Requires Metal")
        let r = try XCTUnwrap(RouteReplay(profile([[(0, 110, nil), (0.01, 450, nil), (0.02, 150, nil)]])))
        let finished = expectation(description: "Decode a complete stereo movie")
        DispatchQueue.global().async {
            defer { finished.fulfill() }
            do {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                defer { try? FileManager.default.removeItem(at: url) }
                let scene = try TerrainScene(r, unit: .metric)
                var film = CinematicStudio()
                film.beatSync = true
                let progress = Progress(totalUnitCount: 1)
                try MovieExporter.render(ReplayScene(r, unit: .metric), follow: true, seconds: 15, to: url,
                    progress: progress, terrain: scene, look: TerrainLook(studio: film), mix: StudioMix())
                XCTAssertEqual(progress.completedUnitCount, 450)
                let data = try Data(contentsOf: url, options: .alwaysMapped)
                let fields = try MovieHeaderDates.fields(in: data)
                XCTAssertEqual(fields.count, 5)
                for field in fields { XCTAssertTrue(data[field].allSatisfy { $0 == 0 }) }
                let asset = AVURLAsset(url: url)
                XCTAssertEqual(asset.tracks.count, 2)
                let track = try XCTUnwrap(asset.tracks(withMediaType: .audio).first)
                let video = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
                XCTAssertEqual(track.timeRange.start.seconds, 0, accuracy: 0.001)
                XCTAssertEqual(track.timeRange.duration.seconds, video.timeRange.duration.seconds, accuracy: 0.001)
                XCTAssertTrue(asset.metadata.isEmpty)
                let formats = try XCTUnwrap(track.formatDescriptions as? [CMFormatDescription])
                let fmt = try XCTUnwrap(formats.first)
                XCTAssertEqual(CMFormatDescriptionGetMediaSubType(fmt), kAudioFormatMPEG4AAC)
                let audio = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(fmt)).pointee
                XCTAssertEqual(audio.mChannelsPerFrame, 2)
                XCTAssertEqual(audio.mSampleRate, 48000)
                let reader = try AVAssetReader(asset: asset)
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false])
                reader.add(out)
                XCTAssertTrue(reader.startReading())
                var samples = 0
                while let b = out.copyNextSampleBuffer() {
                    XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(b).seconds, Double(samples)/48000, accuracy: 0.00005)
                    samples += CMSampleBufferGetNumSamples(b)
                }
                XCTAssertEqual(reader.status, .completed)
                XCTAssertEqual(samples, 15*48000)
            } catch { XCTFail("Stereo export validation failed. \(error)") }
        }
        wait(for: [finished], timeout: 120)
    }
}
