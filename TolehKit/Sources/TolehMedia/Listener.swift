import Accelerate
import AVFoundation
import CoreML
import Foundation
import TolehCore

/// Listens to a song: where its beats are, which of them start a bar, how full it sounds, and how loud it is.
///
/// Finding the beats is left to a small network that has learned it from thousands of songs: Beat This!, by Foscarin,
/// Schlüter and Widmer (see `Resources/Beats.txt`). It is part of the app and runs on this Mac, like everything else.
public enum Listener {
    /// Samples in a second. The network knows no other.
    static let rate = 22_050.0
    /// Samples from one moment to the next: a fiftieth of a second.
    static let hop = 441

    // MARK: Reading

    /// Of a mix that goes on for hours, the first quarter of an hour is all there is to choose from.
    static let most = 900.0

    /// What there is to hear, with both sides mixed into one, and how loud it is.
    struct Sound {
        var samples: [Float] = []
        var duration = 0.0
        /// The average, as broadcasters measure it: in decibels, with the pauses left out.
        var loudness = -70.0
        /// The loudest sample on either side.
        var peak: Float = 0
    }

    static func read(_ tune: Tune, _ stop: Flag, most: Double = most) throws -> Sound {
        let reader = try AVAssetReader(asset: tune.asset), whole = min(tune.duration, most)
        let out = AVAssetReaderTrackOutput(track: tune.track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        reader.timeRange = CMTimeRange(start: tune.trackTime(0), duration: CMTime(seconds: whole, preferredTimescale: 120_000))
        let damaged = TuneError.damaged(tune.url.lastPathComponent)
        guard reader.startReading() else { throw damaged }
        var sound = Sound(), sides = [Loudness(rate), Loudness(rate)]
        sound.samples.reserveCapacity(Int(whole * rate) + 4096)
        while let s = out.copyNextSampleBuffer() {
            if stop.isUp { reader.cancelReading(); throw CancellationError() }
            guard let d = CMSampleBufferGetDataBuffer(s) else { continue }
            var both = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4)
            CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: both.count * 4, destination: &both)
            sound.peak = max(sound.peak, vDSP.maximumMagnitude(both))
            // Wherever the file leaves something out, so does this: all times must mean the same.
            let at = Int((tune.time(CMSampleBufferGetPresentationTimeStamp(s)) * rate).rounded()), n = both.count / 2
            if at > sound.samples.count + 64 {
                let gap = [Float](repeating: 0, count: at - sound.samples.count)
                sound.samples += gap
                for i in 0...1 { sides[i].add(gap) }
            }
            var left = [Float](repeating: 0, count: n), right = left
            for i in 0..<n { (left[i], right[i]) = (both[2 * i], both[2 * i + 1]) }
            sides[0].add(left)
            sides[1].add(right)
            sound.samples += vDSP.multiply(0.5, vDSP.add(left, right))
        }
        // Where a download was cut off, a file can also promise more than it holds. Then the song is only that long.
        let there = Double(sound.samples.count) / rate
        guard reader.status != .failed, there > 1 else { throw damaged }
        sound.duration = there < whole - 0.5 ? there : whole
        sound.loudness = Loudness.of(sides)
        return sound
    }

    /// How loud something sounds, after the broadcasters' rule (ITU-R BS.1770). Two songs with the same number are about as loud.
    struct Loudness {
        /// The power in every tenth of a second, the way the ear weighs it.
        private var tenths: [Double] = []
        private var waiting: [Float] = [], filter: vDSP.Biquad<Float>
        private let tenth: Int

        init(_ rate: Double) {
            tenth = Int(rate / 10)
            func bend(_ f: Double, _ q: Double) -> (k: Double, a0: Double, a1: Double, a2: Double) { let k = tan(.pi * f / rate), a0 = 1 + k / q + k * k; return (k, a0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0) }
            // A head in the way makes high notes louder; very low ones are hardly heard.
            let high = bend(1681.974450955533, 0.7071752369554196), low = bend(38.13547087602444, 0.5003270373238773), v = pow(10, 3.999843853973347 / 20), w = pow(v, 0.4996667741545416), k = high.k, q = 0.7071752369554196
            filter = vDSP.Biquad(coefficients: [(v + w * k / q + k * k) / high.a0, 2 * (k * k - v) / high.a0, (v - w * k / q + k * k) / high.a0, high.a1, high.a2, 1, -2, 1, low.a1, low.a2], channelCount: 1, sectionCount: 2, ofType: Float.self)!
        }

        mutating func add(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            waiting += filter.apply(input: samples)
            var from = 0
            while waiting.count - from >= tenth {
                tenths.append(Double(vDSP.meanSquare(waiting[from..<(from + tenth)])))
                from += tenth
            }
            waiting.removeFirst(from)
        }

        /// Of all sides together, in decibels.
        static func of(_ sides: [Loudness]) -> Double {
            let n = sides.map(\.tenths.count).min() ?? 0
            guard n >= 4 else { return -70 }
            let all = (0..<n).map { i in sides.reduce(0) { $0 + $1.tenths[i] } }, blocks = (0...(n - 4)).map { all[$0..<($0 + 4)].reduce(0, +) / 4 }
            func level(_ power: Double) -> Double { -0.691 + 10 * log10(max(power, 1e-12)) }
            func mean(_ p: [Double]) -> Double { p.isEmpty ? 0 : p.reduce(0, +) / Double(p.count) }
            let heard = blocks.filter { level($0) > -70 }, gate = level(mean(heard)) - 10
            return max(-70, level(mean(heard.filter { level($0) > gate })))
        }
    }

    // MARK: What the network sees

    /// How much of each of 128 pitches there is, from low to high, fifty times a second.
    struct Picture {
        static let bands = 128
        private(set) var values: [Float] = []
        var count: Int { values.count / Self.bands }

        /// The very same steps as in training: every difference would make it less sure.
        init(_ samples: [Float]) {
            guard samples.count > 1024 else { return }
            let size = 1024, half = size / 2, count = 1 + samples.count / Listener.hop, bands = Self.bands
            // The sound goes on backwards at both ends, so that the first moment lies in the middle of its window.
            var x = [Float](repeating: 0, count: samples.count + size)
            x.replaceSubrange(half..<(half + samples.count), with: samples)
            for i in 0..<half { x[half - 1 - i] = samples[i + 1]; x[half + samples.count + i] = samples[samples.count - 2 - i] }
            let window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size))) }, filters = Self.filters(size)
            guard let fft = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)) else { return }
            defer { vDSP_destroy_fftsetup(fft) }
            values = [Float](repeating: 0, count: count * bands)
            var part = [Float](repeating: 0, count: size), real = [Float](repeating: 0, count: half), imaginary = real, strength = [Float](repeating: 0, count: half + 1)
            for t in 0..<count {
                x.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + t * Listener.hop, 1, window, 1, &part, 1, vDSP_Length(size)) }
                real.withUnsafeMutableBufferPointer { r in imaginary.withUnsafeMutableBufferPointer { i in
                    var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    part.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, vDSP_Length(half)) }
                    vDSP_fft_zrip(fft, &z, 1, 10, FFTDirection(kFFTDirection_Forward))
                    // The lowest and the highest one share a place. And all of it comes out twice as large as it should.
                    let ends = (abs(z.realp[0]), abs(z.imagp[0]))
                    vDSP_zvabs(&z, 1, &strength, 1, vDSP_Length(half))
                    (strength[0], strength[half]) = ends
                } }
                for (b, f) in filters.enumerated() {
                    var sum: Float = 0
                    strength.withUnsafeBufferPointer { vDSP_dotpr($0.baseAddress! + f.from, 1, f.weights, 1, &sum, vDSP_Length(f.weights.count)) }
                    values[t * bands + b] = log1p(1000 * sum / 2 / Float(size).squareRoot())
                }
            }
        }

        /// Overlapping triangles, evenly spaced as the ear hears it.
        private static func filters(_ size: Int) -> [(from: Int, weights: [Float])] {
            let step = 200.0 / 3, bend = 1000 / step, grows = log(6.4) / 27
            func pitch(_ hertz: Double) -> Double { hertz < 1000 ? hertz / step : bend + log(hertz / 1000) / grows }
            func hertz(_ pitch: Double) -> Double { pitch < bend ? pitch * step : 1000 * exp(grows * (pitch - bend)) }
            let low = pitch(30), high = pitch(11_000), points = (0..<(bands + 2)).map { hertz(low + (high - low) * Double($0) / Double(bands + 1)) }
            return (0..<bands).map { b in
                let all = (0...(size / 2)).map { k -> Float in
                    let f = Double(k) * Listener.rate / Double(size)
                    return Float(max(0, min((f - points[b]) / (points[b + 1] - points[b]), (points[b + 2] - f) / (points[b + 2] - points[b + 1]))))
                }
                let from = all.firstIndex { $0 > 0 } ?? 0, to = all.lastIndex { $0 > 0 } ?? from
                return (from, Array(all[from...to]))
            }
        }
    }

    // MARK: The network

    /// Looks at half a minute at a time.
    private static let span = 1500
    /// What it says about the very ends of that is left out.
    private static let border = 6

    /// How much each moment sounds like a beat, and like the beginning of a bar.
    static func ask(_ picture: Picture, _ goOn: (Double) throws -> Void) throws -> (beat: [Float], bar: [Float]) {
        let settings = MLModelConfiguration()
        // It takes two seconds for a song. The graphics chip would need less, but has to be prepared for it, which takes longer
        // the first time, and it is busy drawing.
        settings.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: Bundle.module.url(forResource: "Beats", withExtension: "mlmodelc")!, configuration: settings)
        let n = picture.count, bands = Picture.bands, useful = span - 2 * border
        var beat = [Float](repeating: -20, count: n), bar = beat
        var starts = Array(stride(from: -border, to: n - border, by: useful))
        // The last look goes back far enough to be a whole one.
        if n > useful { starts[starts.count - 1] = n - (span - border) }
        for (k, start) in starts.enumerated().reversed() {
            try goOn(1 - Double(k + 1) / Double(starts.count))
            try autoreleasepool {
                let input = try MLMultiArray(shape: [1, NSNumber(value: span), NSNumber(value: bands)], dataType: .float32)
                input.withUnsafeMutableBytes { bytes, _ in
                    let to = bytes.bindMemory(to: Float.self)
                    to.update(repeating: 0)
                    let a = max(0, start), b = min(n, start + span)
                    picture.values.withUnsafeBufferPointer { for i in (a * bands)..<(b * bands) { to[i - start * bands] = $0[i] } }
                }
                let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["spectrogram": input]))
                guard let said = out.featureValue(for: "beats")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
                said.withUnsafeBytes { bytes in
                    let v = bytes.bindMemory(to: Float.self)
                    for t in max(0, start + border)..<min(n, start + span - border) { beat[t] = v[(t - start) * 2]; bar[t] = v[(t - start) * 2 + 1] }
                }
            }
        }
        return (beat, bar)
    }

    // MARK: What it means

    /// How suddenly the sound swells, for every few milliseconds. Every note that is struck makes a peak.
    struct Attacks {
        static let hop = 64
        /// Seconds from one value to the next.
        static let step = Double(hop) / Listener.rate
        private(set) var values: [Float] = []

        init(_ samples: [Float]) {
            let size = 512, half = size / 2, count = samples.count / Self.hop
            guard count > 16, let fft = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2)) else { return }
            defer { vDSP_destroy_fftsetup(fft) }
            // Bands about a third of an octave wide, except for the lowest.
            var edges = [1]
            while edges[edges.count - 1] < half { edges.append(max(edges[edges.count - 1] + 1, Int((Double(edges[edges.count - 1]) * 1.26).rounded()))) }
            edges[edges.count - 1] = half
            let bands = edges.count - 1, lag = 4
            let x = [Float](repeating: 0, count: half) + samples + [Float](repeating: 0, count: size), window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
            var part = [Float](repeating: 0, count: size), real = [Float](repeating: 0, count: half), imaginary = real, power = real
            var rows = [Float](repeating: 0, count: count * bands)
            for t in 0..<count {
                x.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + t * Self.hop, 1, window, 1, &part, 1, vDSP_Length(size)) }
                real.withUnsafeMutableBufferPointer { r in imaginary.withUnsafeMutableBufferPointer { i in
                    var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    part.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, vDSP_Length(half)) }
                    vDSP_fft_zrip(fft, &z, 1, 9, FFTDirection(kFFTDirection_Forward))
                    vDSP_zvmags(&z, 1, &power, 1, vDSP_Length(half))
                } }
                for b in 0..<bands { rows[t * bands + b] = log1p(30 * (power[edges[b]..<edges[b + 1]].reduce(0, +)).squareRoot() / Float(size)) }
            }
            values = [Float](repeating: 0, count: count)
            for t in lag..<count {
                var sum: Float = 0
                for b in 0..<bands { sum += max(0, rows[t * bands + b] - rows[(t - lag) * bands + b]) }
                // The swell lies between the two moments that were compared.
                values[t - lag / 2] = sum
            }
        }

        /// The most sudden moment near this one, and how much it stands out.
        func peak(near time: Double, within reach: Double) -> (time: Double, strength: Double)? {
            let mid = Int((time / Self.step).rounded()), r = Int(reach / Self.step), a = max(1, mid - r), b = min(values.count - 2, mid + r)
            guard a < b else { return nil }
            func worth(_ i: Int) -> Float { let off = Float(i - mid) / Float(r); return values[i] * (1 - 0.35 * off * off) }
            let i = (a...b).max { worth($0) < worth($1) }!
            guard values[i] >= values[i - 1], values[i] >= values[i + 1], values[i] > 0 else { return nil }
            // Between two steps, where the peak really is.
            let (l, m, n) = (Double(values[i - 1]), Double(values[i]), Double(values[i + 1])), bow = l - 2 * m + n
            return ((Double(i) + (bow < 0 ? 0.5 * (l - n) / bow : 0)) * Self.step, m)
        }
    }

    /// The network only knows to about a fiftieth of a second where a beat is, and is usually late. This moves the beats to
    /// where the notes on them are struck.
    static func sharpen(_ beats: [Double], _ attacks: Attacks) -> [Double] {
        let found = beats.map { attacks.peak(near: $0, within: 0.05) }, usual = found.compactMap { $0?.strength }.sorted()
        guard !usual.isEmpty else { return beats }
        let strong = usual[usual.count / 2] * 0.5
        return beats.indices.map { i in
            // What is usual around here says where a beat is that nothing is struck on.
            let near = (max(0, i - 6)...min(beats.count - 1, i + 6)).compactMap { k in found[k].flatMap { $0.strength > strong ? $0.time - beats[k] : nil } }.sorted()
            let off = near.isEmpty ? 0 : near[near.count / 2]
            guard let f = found[i], f.strength > strong, abs(f.time - beats[i] - off) < 0.025 else { return beats[i] + off }
            return f.time
        }
    }

    /// Everything about a song.
    /// - Parameter progress: from 0 to 1. Comes from another thread.
    public static func listen(to tune: Tune, bookmark: Data = Data(), progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Song {
        let stop = Flag()
        return try await withTaskCancellationHandler {
            try await apart {
                let sound = try read(tune, stop)
                progress(0.25)
                let picture = Picture(sound.samples)
                let said = try ask(picture) { if stop.isUp { throw CancellationError() }; progress(0.3 + 0.55 * $0) }
                let pulse = Pulse(beat: said.beat, bar: said.bar), attacks = Attacks(sound.samples)
                if stop.isUp { throw CancellationError() }
                return song(tune, bookmark, sound, picture, pulse, attacks)
            }
        } onCancel: { stop.raise() }
    }

    static func song(_ tune: Tune, _ bookmark: Data, _ sound: Sound, _ picture: Picture, _ pulse: Pulse, _ attacks: Attacks) -> Song {
        var out = Song(name: tune.title, artist: tune.artist, bookmark: bookmark, duration: sound.duration, promised: tune.duration, sureness: pulse.sureness, loudness: (sound.loudness * 10).rounded() / 10, peak: (Double(sound.peak) * 1000).rounded() / 1000)
        let each = Int(rate * Song.fine), loud = stride(from: 0, to: sound.samples.count - each + 1, by: each).map { vDSP.rootMeanSquare(sound.samples[$0..<($0 + each)]) }, top = max(1e-6, loud.sorted()[max(0, loud.count * 98 / 100 - 1)])
        out.levels = Data(loud.map { UInt8(min(255, ($0 / top * 235).rounded())) })
        // The row of beats goes on through the silence before a song and after it. Nobody taps along to that.
        let quiet = top * 0.02, first = (Double(loud.firstIndex { $0 > quiet } ?? 0) - 1) * Song.fine, last = Double((loud.lastIndex { $0 > quiet } ?? loud.count) + 1) * Song.fine
        let kept = pulse.beats.indices.filter { pulse.beats[$0] >= first - 0.05 && pulse.beats[$0] <= last }
        guard let from = kept.first else { return out }
        out.beats = sharpen(kept.map { pulse.beats[$0] }, attacks).map { max(0, ($0 * 10_000).rounded() / 10_000) }
        out.bars = pulse.bars.filter { $0 >= from && $0 <= kept[kept.count - 1] }.map { $0 - from }
        let rows = rows(out.beats, sound.duration, picture)
        out.fullness = fullness(rows)
        out.news = news(rows, out.bars)
        return out
    }

    /// What each beat sounds like: how much there is in each of 16 groups of pitches.
    private static func rows(_ beats: [Double], _ end: Double, _ picture: Picture) -> [[Double]] {
        let groups = 16, wide = Picture.bands / groups
        return beats.indices.map { i in
            let next = i + 1 < beats.count ? beats[i + 1] : min(end, beats[i] + 0.6)
            let a = min(picture.count - 1, max(0, Int((beats[i] * 50).rounded()))), b = min(picture.count, max(a + 1, Int((next * 50).rounded())))
            return (0..<groups).map { g in
                var sum: Float = 0
                for t in a..<b { for k in (g * wide)..<((g + 1) * wide) { sum += picture.values[t * Picture.bands + k] } }
                return Double(sum) / Double((b - a) * wide)
            }
        }
    }

    /// Louder is fuller, and so is having everything from the bass to the cymbals.
    private static func fullness(_ rows: [[Double]]) -> [Double] {
        guard rows.count > 1 else { return rows.map { _ in 1 } }
        // Each group of pitches is compared with itself: the loudest it gets in this song.
        let all = rows[0].indices.map { g in rows.map { $0[g] }.sorted() }, n = rows.count
        let plain = rows.map { r in r.indices.reduce(0.0) { $0 + min(1, max(0, (r[$1] - all[$1][n / 50]) / max(all[$1][n - 1 - n / 50] - all[$1][n / 50], 0.3))) * ($1 < 2 ? 2 : 1) } / Double(r.count + 2) }
        let sorted = plain.sorted(), (low, high) = (sorted[n / 50], sorted[n - 1 - n / 50])
        return plain.map { (((($0 - low) / max(high - low, 0.08)).clamped(0...1)) * 100).rounded() / 100 }
    }

    /// Compares the four bars before each bar with the four bars from there on.
    private static func news(_ rows: [[Double]], _ bars: [Int]) -> [Double] {
        guard bars.count > 2, rows.count > bars[bars.count - 1] else { return bars.map { _ in 0 } }
        let each = bars.indices.map { b -> [Double] in
            let r = bars[b]..<(b + 1 < bars.count ? bars[b + 1] : rows.count)
            return rows[0].indices.map { g in r.reduce(0) { $0 + rows[$1][g] } / Double(r.count) }
        }
        func mean(_ r: Range<Int>) -> [Double] { rows[0].indices.map { g in r.reduce(0) { $0 + each[$1][g] } / Double(r.count) } }
        let plain = bars.indices.map { b -> Double in
            // That it is over soon is no news.
            guard b > 0, b < bars.count - 2 else { return 0 }
            let x = mean(max(0, b - 4)..<b), y = mean(b..<min(bars.count, b + 4)), z = zip(each[b - 1], each[b]).reduce(0) { $0 + abs($1.0 - $1.1) }
            return zip(x, y).reduce(0) { $0 + abs($1.0 - $1.1) } + 0.3 * z
        }
        let top = max(plain.max()!, 1e-6)
        // Only where it changes more than just before and after.
        return plain.indices.map { b in
            let isPeak = plain[b] >= plain[max(0, b - 1)] && plain[b] >= plain[min(plain.count - 1, b + 1)]
            return ((plain[b] / top * (isPeak ? 1 : 0.4)) * 100).rounded() / 100
        }
    }
}
