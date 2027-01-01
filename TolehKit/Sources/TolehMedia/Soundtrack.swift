import AVFoundation
import Foundation
import TolehCore

/// The finished video's sound: one clip after the other, and the song under them.
///
/// For playing, the system mixes the whole project itself. Where clips of different speeds meet, though, it now and
/// then repeats a scrap of one clip inside the next (in one of ten exports of the test's project, on macOS 26.6, with
/// nothing changed in between). So here every clip is read by itself and cut to its exact length.
final class Soundtrack {
    static let rate = 48_000

    /// A run of samples, and the part of a recording that belongs there.
    private struct Span {
        var range: Range<Int>
        var track: AVAssetTrack
        var part: CMTimeRange
        var speed = 1.0
        var gain: Mix.Curve
        /// Samples to come up in, and to go away in, where a recording begins or ends in the middle of a clip.
        var edge = 0
    }

    /// Sounds that follow each other. In between it is silent.
    private struct Layer {
        var spans: [Span]
        private var k = 0
        private var tape: Tape?

        init(_ spans: [Span]) { self.spans = spans.filter { !$0.range.isEmpty } }

        /// Adds what is to be heard from this sample on. It has to be asked for in order.
        mutating func add(to out: inout [Float], from start: Int) throws {
            let end = start + out.count / 2
            while k < spans.count, spans[k].range.lowerBound < end {
                let s = spans[k], a = max(start, s.range.lowerBound), b = min(end, s.range.upperBound)
                if a == s.range.lowerBound { tape = try Tape(s.track, s.part, speed: s.speed) }
                var part = [Float](repeating: 0, count: 2 * (b - a))
                try tape?.read(into: &part)
                let gains = s.gain.gains(from: Double(a) / Double(Soundtrack.rate), step: 1 / Double(Soundtrack.rate), count: b - a), edge = Float(min(s.edge, s.range.count / 3))
                for i in 0..<(b - a) {
                    var g = gains[i]
                    if edge > 0 { g *= min(1, (Float(a + i - s.range.lowerBound) + 0.5) / edge, (Float(s.range.upperBound - a - i) - 0.5) / edge) }
                    out[2 * (a - start + i)] += part[2 * i] * g
                    out[2 * (a - start + i) + 1] += part[2 * i + 1] * g
                }
                guard b == s.range.upperBound else { return }
                tape = nil
                k += 1
            }
        }
    }

    private var layers: [Layer] = []
    private var at = 0
    private let length: Int
    private let format: CMAudioFormatDescription

    /// Nil when there is nothing to hear.
    init?(_ stretches: [Stretch], _ mix: Mix, _ song: (tune: Tune, pieces: [Music.Piece])? = nil) {
        func sample(_ seconds: Double) -> Int { Int((seconds * Double(Self.rate)).rounded()) }
        let own = stretches.compactMap { s -> Span? in
            let c = s.clip, whole = sample(s.begin)..<sample(s.begin + s.length), gain = mix.clips[s.index]
            guard !gain.isSilent, let has = s.source.sound else { return nil }
            let a = max(c.start, has.from), b = min(c.end, has.to)
            guard b - a > 0.001 else { return nil }
            let from = max(whole.lowerBound, min(whole.upperBound, sample(s.begin + (a - c.start) / c.speed))), to = max(from, min(whole.upperBound, sample(s.begin + (b - c.start) / c.speed)))
            return Span(range: from..<to, track: has.track, part: CMTimeRange(start: s.source.trackTime(a), end: s.source.trackTime(b)), speed: c.speed, gain: gain, edge: Self.rate / 200)
        }
        let end = stretches.last.map { sample($0.begin + $0.length) } ?? 0
        (length, layers) = (end, [Layer(own)])
        if let song, !mix.music.isSilent {
            layers.append(Layer(song.pieces.map { p in
                Span(range: sample(p.at)..<max(sample(p.at), min(end, sample(p.end))), track: song.tune.track, part: CMTimeRange(start: song.tune.trackTime(p.from), end: song.tune.trackTime(p.to)), gain: mix.music)
            }))
        }
        var about = AudioStreamBasicDescription(mSampleRate: Double(Self.rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var made: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &about, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &made)
        guard layers.contains(where: { !$0.spans.isEmpty }), let made else { return nil }
        format = made
    }

    /// The next tenth of a second or less. Nil at the end.
    func next() throws -> CMSampleBuffer? {
        guard at < length else { return nil }
        let n = min(Self.rate / 10, length - at)
        var sound = [Float](repeating: 0, count: n * 2)
        for i in layers.indices { try layers[i].add(to: &sound, from: at) }
        if layers.count > 1 { Self.soften(&sound) }
        let bytes = sound.count * 4
        var block: CMBlockBuffer?, buffer: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block, CMBlockBufferReplaceDataBytes(with: sound, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) == noErr,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: n, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: CMTimeScale(Self.rate)),
                                                                   packetDescriptions: nil, sampleBufferOut: &buffer) == noErr
        else { throw CocoaError(.fileReadUnknown) }
        at += n
        return buffer
    }

    /// A laugh on top of a loud song can be more than a file can hold. What is too much is bent instead of cut off, and stays a little
    /// below the top: sites that compress the video once more make some peaks higher.
    static func soften(_ sound: inout [Float]) {
        for i in sound.indices where abs(sound[i]) > 0.7 { sound[i] = (sound[i] < 0 ? -1 : 1) * (0.7 + 0.2 * tanh((abs(sound[i]) - 0.7) / 0.2)) }
    }

    /// A part of a recording, at its speed but not at another pitch.
    private final class Tape {
        private let reader: AVAssetReader, output: AVAssetReaderAudioMixOutput
        private var waiting: [Float] = [], used = 0

        init(_ track: AVAssetTrack, _ part: CMTimeRange, speed: Double) throws {
            let c = AVMutableComposition(), t = c.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            try t.insertTimeRange(part, of: track, at: .zero)
            if speed != 1 { t.scaleTimeRange(CMTimeRange(start: .zero, duration: part.duration), toDuration: Stretch.time(part.duration.seconds / speed)) }
            reader = try AVAssetReader(asset: c)
            output = AVAssetReaderAudioMixOutput(audioTracks: [t], audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Soundtrack.rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
            output.audioTimePitchAlgorithm = .spectral
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        }

        deinit { reader.cancelReading() }

        /// Fills all of `out`, with silence once the clip has no more. (At changed speeds it comes out a little short or
        /// long.)
        func read(into out: inout [Float]) throws {
            var n = 0
            while n < out.count {
                if used == waiting.count {
                    guard let s = output.copyNextSampleBuffer() else {
                        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
                        return
                    }
                    guard let d = CMSampleBufferGetDataBuffer(s) else { continue }
                    waiting = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4)
                    used = 0
                    CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: waiting.count * 4, destination: &waiting)
                }
                let k = min(out.count - n, waiting.count - used)
                out.replaceSubrange(n..<(n + k), with: waiting[used..<(used + k)])
                n += k
                used += k
            }
        }
    }
}
