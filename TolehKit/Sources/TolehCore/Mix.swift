import Foundation

/// Somebody who can be heard in the footage.
public struct Voice: Codable, Hashable, Sendable {
    /// Seconds into the footage.
    public var from: Double
    public var to: Double
    /// How much it matters: 1 for a laugh, less for cheers, half as much for words.
    public var weight: Double
    /// How loud it is, in decibels.
    public var level: Double

    public init(from: Double, to: Double, weight: Double, level: Double = -24) { (self.from, self.to, self.weight, self.level) = (from, to, weight, level) }
}

extension Heard {
    /// Every laugh, every cheer and everything said, as stretches of time.
    public func moments() -> [Voice] {
        /// The ear isn't quite sure of itself. A single half-second of words is more often wrong than right.
        func runs(_ row: [Double], _ sure: Double, _ weight: Double, least: Int) -> [Voice] {
            var out: [Voice] = [], from: Int?, last = 0
            func end() { if let f = from, last - f + 1 >= least { out.append(voice(f, last, weight)) }; from = nil }
            for (i, v) in row.enumerated() where v >= sure {
                if from != nil, i - last > 2 { end() }
                if from == nil { from = i }
                last = i
            }
            end()
            return out
        }
        func voice(_ a: Int, _ b: Int, _ weight: Double) -> Voice {
            let from = Double(a) * Self.step, to = Double(b + 1) * Self.step, i = Int(from / Self.fine)..<Int(to / Self.fine), loud = levels[i.clamped(to: 0..<levels.count)].sorted()
            return Voice(from: from, to: to, weight: weight, level: loud.isEmpty ? -24 : (loud[loud.count * 4 / 5] * 50 - 60).rounded())
        }
        return (runs(laughs, 0.35, 1, least: 1) + runs(cheers, 0.5, 0.8, least: 2) + runs(voices, 0.5, 0.5, least: 2)).sorted { ($0.from, $0.weight) < ($1.from, $1.weight) }
    }
}

extension Array {
    /// The first place from which on this is true. It has to be false for all before it.
    func partitioningIndex(_ isAfter: (Element) -> Bool) -> Int {
        var (lo, hi) = (0, count)
        while lo < hi { let mid = (lo + hi) / 2; if isAfter(self[mid]) { hi = mid } else { lo = mid + 1 } }
        return lo
    }
}

/// How loud everything is at every moment of the finished video: each clip's own sound, and the song under them.
///
/// Playing and exporting go by the same one, so that you hear in the finished video what you heard while making it.
public struct Mix: Hashable, Sendable {
    /// Goes in straight lines from point to point.
    public struct Curve: Hashable, Sendable {
        public struct Point: Hashable, Sendable {
            /// Seconds into the finished video.
            public var time: Double
            public var gain: Double
        }
        public private(set) var points: [Point] = []

        init(_ points: [Point] = []) { self.points = points }

        public func gain(at t: Double) -> Double {
            guard let first = points.first, let last = points.last else { return 0 }
            if t <= first.time { return first.gain }
            if t >= last.time { return last.gain }
            var (lo, hi) = (0, points.count - 1)
            while hi - lo > 1 { let mid = (lo + hi) / 2; if points[mid].time <= t { lo = mid } else { hi = mid } }
            let (a, b) = (points[lo], points[hi])
            return b.time > a.time ? a.gain + (b.gain - a.gain) * (t - a.time) / (b.time - a.time) : b.gain
        }

        /// The same, for as many moments in a row as you want. Much quicker than asking for every one of them.
        public func gains(from start: Double, step: Double, count: Int) -> [Float] {
            guard let first = points.first else { return [Float](repeating: 0, count: count) }
            var k = points.partitioningIndex { $0.time > start } - 1
            return (0..<count).map { i in
                let t = start + Double(i) * step
                while k + 1 < points.count, points[k + 1].time <= t { k += 1 }
                guard k >= 0 else { return Float(first.gain) }
                guard k + 1 < points.count else { return Float(points[k].gain) }
                let (a, b) = (points[k], points[k + 1])
                return Float(a.gain + (b.gain - a.gain) * (t - a.time) / (b.time - a.time))
            }
        }

        /// Whether there is anything to hear at all.
        public var isSilent: Bool { points.allSatisfy { $0.gain <= 0 } }

        /// The two of them multiplied. Exact at every point of either, and close enough in between.
        func times(_ other: Curve) -> Curve {
            let all = Set(points.map(\.time) + other.points.map(\.time)).sorted()
            return Curve(all.map { Point(time: $0, gain: gain(at: $0) * other.gain(at: $0)) })
        }

        /// The same from here to there only.
        func part(_ from: Double, _ to: Double) -> Curve {
            Curve([Point(time: from, gain: gain(at: from))] + points.filter { $0.time > from && $0.time < to } + [Point(time: to, gain: gain(at: to))])
        }
    }

    /// One for each clip of the project.
    public private(set) var clips: [Curve]
    /// Empty when there is no song.
    public private(set) var music = Curve()

    /// How loud a song is made, in decibels on average. It gets out of the way for voices and dies away at the end, so that the whole
    /// video comes out one or two decibels quieter than this. That is what the video sites want.
    private static let usual = -12.5
    /// What is left of the song under a laugh.
    private static let under = 0.34
    /// Seconds the song needs to get out of the way, and to come back.
    private static let goes = 0.35, comes = 0.7
    /// How long it takes to die away at the end.
    static let fade = 1.8

    public init(_ p: Project) {
        let length = p.duration
        typealias Point = Curve.Point
        /// Up at the beginning of each clip, and down at its end.
        let shapes = p.clips.indices.map { i -> Curve in
            let c = p.clips[i], a = p.begins(i), b = a + c.length, f = Showing.fades(p, i)
            return Curve([Point(time: a, gain: 0), Point(time: a + f.in, gain: c.volume), Point(time: max(a + f.in, b - f.out), gain: c.volume), Point(time: b, gain: 0)])
        }
        guard let m = p.music, length > 0 else { clips = shapes; return }
        let voices = m.givesWay && m.own > 0 ? Self.voices(p) : []
        clips = zip(p.clips.indices, shapes).map { i, shape in
            let a = p.begins(i), b = a + p.clips[i].length, mine = voices.filter { $0.clip == i }
            guard !mine.isEmpty else { return Curve(shape.points.map { Point(time: $0.time, gain: $0.gain * m.own) }) }
            // Someone far from the camera is brought a little nearer.
            let boost = pow(10, (-20 - mine.map(\.level).max()!) / 20).clamped(1...2.5)
            let own = Curve(Self.room(mine, length).points.map { Point(time: $0.time, gain: m.own + (boost - m.own) * $0.gain) })
            return shape.times(own.part(a, b))
        }
        // A quiet song with loud moments isn't made so loud that those would be cut off.
        let loud = m.volume * min(pow(10, (Self.usual - m.song.loudness) / 20), 1.1 / max(m.song.peak, 0.01)).clamped(0.05...4)
        var points: [Point] = []
        for (n, piece) in m.pieces(length).enumerated() {
            // Out of the middle of a song it comes up gently while the planet turns, and at once where the video begins with a beat.
            let up = n > 0 ? 0.003 : piece.from > 0.05 && p.landing > 0 ? min(1.2, 0.6 * p.landing) : 0.01, down = 0.012
            let a = piece.at, b = max(a + 0.02, piece.end), top = min(a + up, (a + b) / 2)
            points += [Point(time: a, gain: 0), Point(time: top, gain: loud), Point(time: max(top, b - down), gain: loud), Point(time: b, gain: 0)]
        }
        guard !points.isEmpty else { return }
        if points[0].time > 0 { points.insert(Point(time: 0, gain: 0), at: 0) }
        let end = min(Self.fade, length / 4)
        // As the ear hears it, halfway down is much less than half.
        let out = Curve([Point(time: 0, gain: 1), Point(time: length - end, gain: 1), Point(time: length - end / 2, gain: 0.36), Point(time: length, gain: 0)])
        let way = Curve(Self.room(voices, length).points.map { Point(time: $0.time, gain: 1 - (1 - Self.under) * $0.gain) })
        music = Curve(points).times(out).times(way)
    }

    /// Whom the song gets out of the way for, in seconds of the finished video.
    private static func voices(_ p: Project) -> [(clip: Int, from: Double, to: Double, weight: Double, level: Double)] {
        var all: [(clip: Int, from: Double, to: Double, weight: Double, level: Double)] = []
        for (i, c) in p.clips.enumerated() where c.volume > 0 {
            for v in p.footage(of: c)?.voices ?? [] {
                let a = max(v.from, c.start), b = min(v.to, c.end)
                // What is cut off after a syllable is better not brought out.
                if (b - a) / c.speed > 0.35 { all.append((i, p.begins(i) + (a - c.start) / c.speed, p.begins(i) + (b - c.start) / c.speed, v.weight, v.level)) }
            }
        }
        // Where somebody talks all the time, there would be nothing left of the song. Then only laughs and cheers count.
        let words = all.filter { $0.weight <= 0.5 }.reduce(0) { $0 + $1.to - $1.from }
        return words > 0.45 * p.duration ? all.filter { $0.weight > 0.5 } : all
    }

    /// 0 where the song has everything to itself, 1 where it is out of the way.
    private static func room(_ voices: [(clip: Int, from: Double, to: Double, weight: Double, level: Double)], _ length: Double) -> Curve {
        guard !voices.isEmpty else { return Curve([.init(time: 0, gain: 0), .init(time: length, gain: 0)]) }
        let step = 0.05, n = Int((length / step).rounded(.up))
        var row = [Double](repeating: 0, count: n + 1)
        for v in voices {
            for k in max(0, Int((v.from - goes) / step))...min(n, max(0, Int(((v.to + comes) / step).rounded(.up)))) {
                let t = Double(k) * step
                row[k] = max(row[k], v.weight * min(1, (t - (v.from - goes)) / goes, (v.to + comes - t) / comes).clamped(0...1))
            }
        }
        // Only the corners.
        let points = row.indices.filter { k in k == 0 || k == n || abs(row[k - 1] - 2 * row[k] + row[k + 1]) > 1e-9 }
        return Curve(points.map { .init(time: min(length, Double($0) * step), gain: row[$0]) })
    }
}
