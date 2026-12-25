import AVFoundation
import Foundation

/// A soundtrack never depends on a GPS timestamp, location or microphone.
struct StudioMix: Equatable {
    var score: Float = 0.84
    var wind: Float = 0.45
    var muted = false
    static let silent = StudioMix(muted: true)
    private func gain(_ value: Float) -> Float {
        muted || !value.isFinite ? 0 : min(1, max(0, value))
    }
    var musicLevel: Float { gain(score) }
    var windLevel: Float { gain(wind) }
    var audible: Bool { musicLevel > 0 || windLevel > 0 }
}

/// Measured attacks in the bundled 96 BPM recording. The last chord has
/// a tail, so no artificial beats are added to the release. Markers use
/// presentation frame numbers and the player's inclusive end convention.
struct BeatGrid {
    struct Beat {
        let sample: Int
        let frame: Int
        let position: Double
        let downbeat: Bool
    }
    private static let milliseconds = [
        10, 665, 1260, 1885, 2505, 3130, 3755, 4385, 5010, 5635, 6260, 6880,
        7520, 8135, 8770, 9385, 10015, 10630, 11260, 11885, 12515, 13135, 13760, 14390,
        15010, 15635, 16275, 16890, 17510, 18130, 18760, 19385, 20010, 20635, 21260, 21885,
        22515, 23145, 23765, 24390, 25015, 25635, 26265, 26885, 27520
    ]
    let beats: [Beat]
    let lastFrame: Int

    init(seconds: Int) {
        let last = seconds * Int(MovieExporter.fps) - 1
        lastFrame = last
        var markers: [Beat] = []
        guard [15,30,60].contains(seconds) else { beats = []; return }
        for pass in 0..<(seconds == 60 ? 2 : 1) {
            for (i, onset) in Self.milliseconds.enumerated() {
                if seconds == 15 && (12..<36).contains(i) { continue }
                let ms = onset + pass * 30_000 - (seconds == 15 && i >= 36 ? 15_000 : 0)
                let sample = ms * (StudioPCM.rate / 1000)
                let frame = Int((Double(sample) / Double(StudioPCM.samplesPerFrame)).rounded())
                markers.append(Beat(sample: sample, frame: frame, position: Double(frame)/Double(last),
                                    downbeat: i % 4 == 0))
            }
        }
        beats = markers
    }

    /// Avoid large moves in the quiet tail and preserve tightly spaced keys.
    func snap(_ t: Double) -> Double {
        guard t > 0, t < 1, let nearest = beats.min(by: { abs($0.position-t) < abs($1.position-t) }),
              abs(nearest.position-t) * Double(lastFrame) <= 10 else { return t }
        return nearest.position
    }

    func push(at position: Double) -> Float {
        guard let beat = beats.last(where: { $0.position <= position }) else { return 0 }
        let u = (position - beat.position) * Double(lastFrame) / 17
        guard u < 1 else { return 0 }
        let envelope = sin(.pi * u)
        return Float(envelope * envelope) * (beat.downbeat ? 1 : 0.36)
    }
}

/// Both stems are mastered 48 kHz stereo PCM16 with a canonical 44-byte WAV
/// header. Edit in samples, then use the exact same stems for preview and AAC.
struct StudioPCM {
    static let rate = 48_000
    static let samplesPerFrame = rate / Int(MovieExporter.fps)
    static let bytesPerSample = 4 // one left/right pair
    let seconds: Int
    let music, wind: Data
    private static func header(_ byteCount: Int) -> Data {
        var data = Data("RIFF".utf8)
        func size(_ n: Int) {
            var v = UInt32(n).littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        size(byteCount + 36)
        data.append(Data("WAVEfmt ".utf8))
        size(16)
        data.append(contentsOf: [1,0,2,0])
        size(rate)
        size(rate * bytesPerSample)
        data.append(contentsOf: [4,0,16,0])
        data.append(Data("data".utf8))
        size(byteCount)
        return data
    }

    init(seconds: Int) throws {
        guard [15,30,60].contains(seconds) else { throw MovieExporter.Failure.sound }
        self.seconds = seconds
        music = try Self.prepare("Ridgeline", seconds: seconds, song: true)
        wind = try Self.prepare("AlpineAir", seconds: seconds, song: false)
    }

    private static func prepare(_ name: String, seconds: Int, song: Bool) throws -> Data {
        let bytes = rate * bytesPerSample
        guard let url = Bundle(for: StudioPreview.self).url(forResource: name, withExtension: "wav"),
              let source = try? Data(contentsOf: url, options: .mappedIfSafe),
              source.count == 44 + 30 * bytes, source.prefix(44) == header(30 * bytes)
        else { throw MovieExporter.Failure.sound }
        var result = header(seconds * bytes)
        result.reserveCapacity(44 + seconds * bytes)
        if song && seconds == 15 {
            // Enter the closing phrase on its downbeat, not halfway through a bar.
            let splice = 44 + 15 * bytes / 2
            result.append(source[44..<splice])
            result.append(source[(splice + 15 * bytes)...])
            let blend = rate / 16
            source.withUnsafeBytes { src in
                result.withUnsafeMutableBytes { dst in
                    let a = src.bindMemory(to: Int16.self), b = dst.bindMemory(to: Int16.self)
                    for i in 0..<blend {
                        let amount = Double(i) / Double(blend)
                        let u = amount * amount * (3 - 2*amount)
                        for ch in 0..<2 {
                            let j = splice/2 - 2*blend + i*2 + ch
                            b[j] = Int16(Double(a[j])*(1-u) + Double(a[j + 30*rate])*u)
                        }
                    }
                }
            }
        } else {
            result.append(source[44..<(44 + min(30,seconds)*bytes)])
            if seconds == 60 { result.append(source[44...]) }
        }
        let total = seconds * rate
        result.withUnsafeMutableBytes { raw in
            let values = raw.bindMemory(to: Int16.self)
            func fade(_ start: Int, _ step: Int, _ count: Int) {
                for i in 0..<count {
                    let x = Float(i)/Float(count)
                    let gain = x*x*(3-2*x)
                    let j = 22 + (start + i*step)*2
                    values[j] = Int16(Float(values[j])*gain)
                    values[j+1] = Int16(Float(values[j+1])*gain)
                }
            }
            fade(0, 1, song ? 192 : rate/4)
            fade(total-1, -1, song ? rate/3 : rate*4/5)
            if song && seconds == 60 {
                fade(30*rate-1, -1, rate/4)
                fade(30*rate, 1, 192)
            }
        }
        return result
    }

    /// Peak envelope of the actual arrangement, for the seek strip.
    func envelope(columns: Int) -> [Float] {
        guard columns > 0 else { return [] }
        let n = seconds * Self.rate
        return music.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Int16.self)
            return (0..<columns).map { k in
                var peak: Float = 0
                for i in stride(from: n*k/columns, to: n*(k+1)/columns, by: 13) {
                    peak = max(peak, abs(Float(values[22+2*i])), abs(Float(values[23+2*i])))
                }
                return min(1, peak/23000)
            }
        }
    }

    func fill(_ buffer: UnsafeMutableRawBufferPointer, frame: Int, mix: StudioMix) {
        let count = Self.samplesPerFrame * 2
        let offset = 22 + frame*count
        let a = mix.musicLevel, b = mix.windLevel
        let out = buffer.bindMemory(to: Int16.self)
        music.withUnsafeBytes { song in
            wind.withUnsafeBytes { air in
                let s = song.bindMemory(to: Int16.self), w = air.bindMemory(to: Int16.self)
                for i in 0..<count {
                    let m = Float(s[offset+i])*a + Float(w[offset+i])*b
                    out[i] = Int16(clamping: Int(m.rounded()))
                }
            }
        }
    }
}

/// Schedule both layers against the same output device clock. The player
/// drives video time even when Metal drops a preview frame.
@MainActor
final class StudioPreview {
    private var music, wind: AVAudioPlayer?
    private var start: TimeInterval = 0
    private var initial: TimeInterval = 0
    private var running = false
    private(set) var seconds = 0
    private(set) var waveform: [Float] = []

    func prepare(seconds: Int) throws {
        if self.seconds == seconds { return }
        reset()
        let pcm = try StudioPCM(seconds: seconds)
        waveform = pcm.envelope(columns: 320)
        music = try AVAudioPlayer(data: pcm.music)
        wind = try AVAudioPlayer(data: pcm.wind)
        self.seconds = seconds
    }
    func levels(_ mix: StudioMix) {
        music?.volume = mix.musicLevel
        wind?.volume = mix.windLevel
    }
    func play(from t: Double, mix: StudioMix) -> Bool {
        guard let music = music, let wind = wind else { return false }
        pause()
        levels(mix)
        initial = min(1,max(0,t)) * (Double(seconds) - 1 / Double(MovieExporter.fps))
        music.currentTime = initial
        wind.currentTime = initial
        guard music.prepareToPlay(), wind.prepareToPlay() else { return false }
        start = music.deviceCurrentTime + 0.05
        running = music.play(atTime: start) && wind.play(atTime: start)
        if !running { pause() }
        return running
    }
    var position: Double? {
        guard running, let music = music else { return nil }
        let elapsed = music.deviceCurrentTime - start
        let duration = Double(seconds) - 1 / Double(MovieExporter.fps)
        if elapsed < 0 { return initial / duration }
        if elapsed + initial >= duration { return 1 }
        return min(1, (initial + elapsed) / duration)
    }
    func pause() {
        running = false
        music?.stop()
        wind?.stop()
    }
    func reset() {
        pause()
        music = nil
        wind = nil
        seconds = 0
        waveform = []
    }
}

/// One 1,600-sample stereo packet per 30 fps presentation timestamp.
/// This keeps the two writer inputs interleaved even for long UHD renders.
final class StudioAudioWriter {
    let input: AVAssetWriterInput
    private let format: CMAudioFormatDescription
    private let pcm: StudioPCM
    private let mix: StudioMix

    init(_ writer: AVAssetWriter, seconds: Int, mix: StudioMix) throws {
        self.mix = mix
        pcm = try StudioPCM(seconds: seconds)
        var desc = AudioStreamBasicDescription(mSampleRate: Double(StudioPCM.rate),
            mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        var result: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &desc, layoutSize: 0,
            layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil,
            formatDescriptionOut: &result) == noErr, let result = result else { throw MovieExporter.Failure.sound }
        format = result
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: StudioPCM.rate,
            AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192000
        ], sourceFormatHint: format)
        guard writer.canAdd(input) else { throw MovieExporter.Failure.sound }
        writer.add(input)
    }

    func append(frame: Int) throws {
        let n = StudioPCM.samplesPerFrame, length = n * StudioPCM.bytesPerSample
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: length, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
            let block = block else { throw MovieExporter.Failure.sound }
        var pointer: UnsafeMutablePointer<Int8>?
        var contiguous = 0
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: &contiguous,
            totalLengthOut: nil, dataPointerOut: &pointer) == noErr, contiguous == length, let pointer = pointer
        else { throw MovieExporter.Failure.sound }
        pcm.fill(UnsafeMutableRawBufferPointer(start: pointer, count: length), frame: frame, mix: mix)
        var sample: CMSampleBuffer?
        let time = CMTime(value: Int64(frame * n), timescale: CMTimeScale(StudioPCM.rate))
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault,
            dataBuffer: block, formatDescription: format, sampleCount: n, presentationTimeStamp: time,
            packetDescriptions: nil, sampleBufferOut: &sample) == noErr,
            let sample = sample, input.append(sample) else { throw MovieExporter.Failure.sound }
    }
}
