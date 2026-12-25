import AVFoundation
import Darwin
import Foundation

/// Shared with the preview. Rendering happens on a worker queue and writes
/// into a private temporary file before publishing a complete local copy.
enum MovieExporter {
    enum Failure: Error { case encoding, cancelled, destination, bufferPool, setup, header, sound }
    static let fps: Int32 = 30

    enum Quality: Int, CaseIterable {
        case fullHD = 1920
        case uhd = 3840

        var title: String { self == .uhd ? "4K UHD" : "1080p" }
        var height: Int { rawValue * 9 / 16 }
        func dimensions(portrait: Bool) -> String {
            portrait ? "\(height) × \(rawValue)" : "\(rawValue) × \(height)"
        }
        var bitrate: Int { self == .uhd ? 48_000_000 : 14_000_000 }
    }

    static func render(_ scene: ReplayScene, follow: Bool, seconds: Int, to destination: URL,
                       progress: Progress, terrain: TerrainScene? = nil,
                       quality: Quality = .fullHD, look: TerrainLook = TerrainLook(),
                       mix: StudioMix = .silent) throws {
        guard destination.isFileURL, destination.pathExtension.lowercased() == "mp4",
              !FileManager.default.fileExists(atPath: destination.path), (1...120).contains(seconds)
        else { throw Failure.destination }
        guard !progress.isCancelled else { throw Failure.cancelled }
        guard look.studio == nil || terrain?.usesMetal == true else { throw Failure.setup }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: temp) }
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        writer.metadata = []
        var look = look
        look.studio?.seconds = Float(seconds)
        let portrait = look.studio?.portrait == true
        let width = terrain == nil ? ReplayScene.width : (portrait ? quality.height : quality.rawValue)
        let height = terrain == nil ? ReplayScene.height : (portrait ? quality.rawValue : quality.height)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: terrain == nil ? 4_000_000 : quality.bitrate,
                                               AVVideoMaxKeyFrameIntervalKey: 60]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        var attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        if terrain?.usesMetal == true {
            attributes.merge(TerrainScene.surfaceOptions) { _, value in value }
        }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(input) else { throw Failure.encoding }
        writer.add(input)
        let soundtrack = look.studio != nil && mix.audible ?
            try StudioAudioWriter(writer, seconds: seconds, mix: mix) : nil
        guard writer.startWriting() else { throw writer.error ?? Failure.setup }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? Failure.bufferPool }
        let frames = seconds * Int(fps)
        progress.totalUnitCount = Int64(frames)
        // A writer may ask for more AAC input while holding video (or
        // vice versa). Never wait for both inputs to be ready together.
        var i = 0, audioFrame = soundtrack == nil ? frames : 0
        var deadline = ProcessInfo.processInfo.systemUptime + 20
        while i < frames || audioFrame < frames {
            if progress.isCancelled { throw Failure.cancelled }
            guard writer.status == .writing else { throw writer.error ?? Failure.encoding }
            let videoReady = i < frames && input.isReadyForMoreMediaData
            if let audio = soundtrack, audioFrame < frames, audio.input.isReadyForMoreMediaData,
               audioFrame <= i || !videoReady {
                try autoreleasepool { try audio.append(frame: audioFrame) }
                audioFrame += 1
                if audioFrame == frames { audio.input.markAsFinished() }
                deadline = ProcessInfo.processInfo.systemUptime + 20
                continue
            }
            guard videoReady else {
                guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.encoding }
                Thread.sleep(forTimeInterval: 0.002)
                continue
            }
            try autoreleasepool {
                var pixel: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess, let buffer = pixel
                else { throw Failure.encoding }
                let fraction = Double(i) / Double(frames - 1)
                if let terrain = terrain {
                    try terrain.render(into: buffer, at: fraction, follow: follow, look: look)
                } else {
                    try paint(scene, fraction: fraction, follow: follow, buffer: buffer)
                }
                let stamp = CMTime(value: Int64(i), timescale: fps)
                guard adaptor.append(buffer, withPresentationTime: stamp) else { throw writer.error ?? Failure.encoding }
            }
            i += 1
            if i == frames { input.markAsFinished() }
            progress.completedUnitCount = Int64(min(i, audioFrame))
            deadline = ProcessInfo.processInfo.systemUptime + 20
        }
        progress.completedUnitCount = Int64(frames)
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: fps))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        guard done.wait(timeout: .now() + 60) == .success, writer.status == .completed else { throw writer.error ?? Failure.encoding }
        guard !progress.isCancelled else { throw Failure.cancelled }
        try MovieHeaderDates.clear(in: temp)
        guard !progress.isCancelled else { throw Failure.cancelled }
        try FileManager.default.copyItem(at: temp, to: destination)
    }

    private static func paint(_ scene: ReplayScene, fraction: Double, follow: Bool, buffer: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure.encoding }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer),
                                      height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
        else { throw Failure.encoding }
        scene.draw(context, at: fraction, follow: follow)
    }
}

/// AVAssetWriter fills the creation and modification clocks of these ISO
/// media headers even when metadata is empty. Visit only container headers,
/// never scan encoded samples for tag strings. Inspect the complete layout
/// before changing the private, finished movie.
enum MovieHeaderDates {
    static func fields(in bytes: Data) throws -> [Range<Int>] {
        let invalid = MovieExporter.Failure.header
        var fields = [Range<Int>]()
        var types = Set<String>()
        func uint(_ i: Int, _ length: Int) -> UInt64 {
            bytes[i..<(i + length)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }
        func scan(_ span: Range<Int>, parent: String) throws {
            var offset = span.lowerBound
            while offset < span.upperBound {
                let remain = span.upperBound - offset
                guard remain >= 8 else { throw invalid }
                let type = String(decoding: bytes[(offset+4)..<(offset+8)], as: UTF8.self)
                var size = uint(offset, 4)
                var header = 8
                if size == 1 {
                    guard remain >= 16 else { throw invalid }
                    size = uint(offset+8, 8)
                    header = 16
                } else if size == 0 { size = UInt64(remain) }
                guard size >= UInt64(header), size <= UInt64(remain) else { throw invalid }
                let payload = offset + header
                let end = offset + Int(size)
                switch (parent, type) {
                case ("", "moov"), ("moov", "trak"), ("trak", "mdia"):
                    try scan(payload..<end, parent: type)
                case ("moov", "mvhd"), ("trak", "tkhd"), ("mdia", "mdhd"):
                    guard end - payload >= 12, bytes[payload] <= 1 else { throw invalid }
                    let length = bytes[payload] == 0 ? 8 : 16
                    guard end - payload >= 4 + length else { throw invalid }
                    fields.append((payload+4)..<(payload+4+length))
                    types.insert(type)
                default: break
                }
                offset = end
            }
        }
        try scan(bytes.startIndex..<bytes.endIndex, parent: "")
        guard types.count == 3 else { throw invalid }
        return fields
    }

    static func clear(in file: URL) throws {
        let ranges = try fields(in: Data(contentsOf: file, options: .alwaysMapped))
        let handle = try FileHandle(forUpdating: file)
        defer { handle.closeFile() }
        var zeros = [UInt8](repeating: 0, count: 16)
        for field in ranges {
            let count = pwrite(handle.fileDescriptor, &zeros, field.count, off_t(field.lowerBound))
            guard count == field.count else { throw MovieExporter.Failure.header }
        }
    }
}
