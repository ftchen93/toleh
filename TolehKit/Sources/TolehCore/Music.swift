import Foundation

/// The song under the video, and how the two go together.
public struct Music: Codable, Hashable, Sendable {
    public var song: Song
    /// The moment of the song that the video begins with, in seconds. Below zero, the song only comes in that much later.
    public var from: Double
    /// How loud the song is, from 0 to 1. At 1, every song is about as loud as the next.
    public var volume: Double
    /// How loud the video's own sound stays under it, from 0 to 1.
    public var own: Double
    /// Gets out of the way when somebody laughs or talks.
    public var givesWay: Bool
    /// The cuts fall on its beat.
    public var leads: Bool
    /// It came with a draft, and nobody asked for this one. The next draft may bring another.
    public var mayChange: Bool

    public init(_ song: Song, from: Double = 0, volume: Double = 0.8, own: Double = 0.3, givesWay: Bool = true, leads: Bool = true, mayChange: Bool = false) {
        (self.song, self.from, self.volume, self.own, self.givesWay, self.leads, self.mayChange) = (song, from, volume, own, givesWay, leads, mayChange)
    }

    /// Whether there is anything to cut on, and it is wanted.
    public var isLeading: Bool { leads && song.hasBeat }

    // MARK: Which part of the song plays when

    /// A stretch of the song as it plays under the video.
    public struct Piece: Hashable, Sendable {
        /// When it begins in the video.
        public var at: Double
        /// The part of the song.
        public var from: Double
        public var to: Double
        public var end: Double { at + to - from }
    }

    /// The song from beginning to end of a video. One that is over too soon goes round again, without losing the beat.
    public func pieces(_ length: Double) -> [Piece] {
        var out: [Piece] = [], at = max(0, -from), s = max(0, from)
        guard length > at, s < song.duration else { return [] }
        let round = song.round
        while at < length - 1e-6, out.count < 1000 {
            // Once it has gone past the place where it could go round, it plays to the very end.
            let stays = length - at <= song.duration - s, end = stays ? s + length - at : s < round.upperBound - 0.05 ? round.upperBound : song.duration
            out.append(Piece(at: at, from: s, to: end))
            at += end - s
            s = round.lowerBound
        }
        return out
    }

    // MARK: Where a cut would fit

    /// A moment of the video at which the music gives a cut a reason.
    public struct Mark: Hashable, Sendable {
        public enum Kind: Int, Sendable, Comparable {
            /// Nothing at all; between two beats; a beat; the middle of a bar of four; the beginning of a bar.
            case none, between, beat, middle, bar
            public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
        }
        public var time: Double
        public var kind: Kind
        /// How different the song goes on from here, from 0 to 1.
        public var news: Double

        public init(_ time: Double, _ kind: Kind, news: Double = 0) { (self.time, self.kind, self.news) = (time, kind, news) }
    }

    /// Beats further apart than this leave room for a cut between them.
    static let slow = 0.7

    /// Everything there is to cut on, in time order.
    /// - Parameters:
    ///   - length: of the video. Whether the song has to go round depends on it, and so does what comes after that.
    ///   - beyond: goes on for so much longer, with what the song still has.
    public func marks(_ length: Double, beyond: Double = 0) -> [Mark] {
        guard song.hasBeat else { return [] }
        var pieces = pieces(length)
        if let last = pieces.indices.last { pieces[last].to = min(song.duration, pieces[last].to + beyond) }
        var kinds = [Mark.Kind](repeating: .beat, count: song.beats.count), news = [Double](repeating: 0, count: song.beats.count)
        for (n, b) in song.bars.enumerated() where kinds.indices.contains(b) {
            kinds[b] = .bar
            news[b] = song.news.indices.contains(n) ? song.news[n] : 0
            if n + 1 < song.bars.count, song.bars[n + 1] - b == 4 { kinds[b + 2] = .middle }
        }
        var out: [Mark] = []
        for p in pieces {
            for i in song.beats.indices where song.beats[i] >= p.from - 1e-6 && song.beats[i] < p.to - 1e-6 {
                let t = p.at + song.beats[i] - p.from
                out.append(Mark(t, kinds[i], news: news[i]))
                if i + 1 < song.beats.count {
                    let gap = song.beats[i + 1] - song.beats[i]
                    if gap > Self.slow, gap < 2 * Self.slow, song.beats[i] + gap / 2 < p.to { out.append(Mark(t + gap / 2, .between)) }
                }
            }
        }
        return out
    }

    // MARK: The best part

    /// Beginnings of bars that are worth beginning with, the best first: where the song has just got going, and where it goes
    /// on for as long as the video does.
    /// - Parameter length: of the video from that moment on.
    public func parts(_ length: Double) -> [Double] { song.parts(length) }

    /// Moves the song so that this moment of it comes this far into the video.
    public mutating func put(_ moment: Double, at time: Double) { from = moment - time }
}

extension Song {
    /// The mean of `fullness` over some bars. Past the end it is silent.
    private func full(_ r: Range<Int>) -> Double {
        guard !r.isEmpty else { return 0 }
        var sum = 0.0, count = 0
        for b in r where bars.indices.contains(b) {
            for i in bars[b]..<(b + 1 < bars.count ? bars[b + 1] : beats.count) { sum += fullness.indices.contains(i) ? fullness[i] : 0; count += 1 }
        }
        return count == 0 ? 0 : sum / Double(count) * Double(r.clamped(to: 0..<max(bars.count, r.lowerBound)).count) / Double(r.count)
    }

    /// When there is something to hear for the first time.
    var start: Double { Double(levels.firstIndex { $0 > 12 } ?? 0) * Self.fine }

    /// How loud it usually is, in the numbers of `levels`.
    private var usual: Double { levels.isEmpty ? 0 : max(1, Double(levels.sorted()[levels.count / 2])) }

    /// When it sounds like itself for the last time. After that it only dies away.
    var ending: Double {
        let usual = usual
        return levels.lastIndex { Double($0) > usual * 0.45 }.map { min(duration, Double($0 + 1) * Self.fine) } ?? duration
    }

    /// The part that can be played over and over: from the first bar that sounds like the song to the last.
    var round: ClosedRange<Double> {
        let whole = 0...duration
        guard hasBeat, bars.count > 5 else { return whole }
        let usual = fullness.sorted()[fullness.count / 2], first = bars.indices.first { full($0..<($0 + 2)) > usual * 0.6 } ?? 0
        guard var last = bars.indices.last(where: { $0 > first && full(($0 - 1)..<$0) > usual * 0.6 }) else { return whole }
        // Songs are made of groups of four bars. Leave out what is too much for that.
        if last - first >= 8 { last -= (last - first) % 4 }
        guard last - first >= 4, beats[bars[last]] - beats[bars[first]] > 6 else { return whole }
        return beats[bars[first]]...beats[bars[last]]
    }

    func parts(_ length: Double) -> [Double] {
        guard hasBeat, bars.count > 4 else { return [] }
        let each = (beats[bars[bars.count - 1]] - beats[bars[0]]) / Double(bars.count - 1), n = max(2, Int((length / each).rounded(.up)))
        // A video may end a moment after the song has. More than that would be silence.
        let over = min(duration, ending + 1.5), usual = usual
        var all = bars.indices.dropLast(2).map { b -> (bar: Int, worth: Double) in
            let before = full(max(0, b - 2)..<max(b, 1)), after = full(b..<(b + 4))
            // At the very beginning of a song there is nothing before.
            let rise = max(0, after - (b == 0 ? 0.35 : before))
            var worth = full(b..<(b + min(n, 16))) + 0.9 * rise + 0.35 * (news.indices.contains(b) ? news[b] : 0)
            // Going round is possible, but far from as good.
            let left = over - beats[bars[b]]
            if left < length {
                worth -= 0.6 + 0.4 * (1 - left / length)
            } else if length > 8, !levels.isEmpty {
                // Nor is it good to end just where the song holds its breath. The last moments fade out anyway.
                let last = levels.dropFirst(Int((beats[bars[b]] + length - 5) / Self.fine)).prefix(Int(3.2 / Self.fine))
                worth -= 0.9 * max(0, 1 - last.reduce(0) { $0 + Double($1) } / Double(max(1, last.count)) / (0.6 * usual))
            }
            return (b, worth)
        }
        all.sort { ($0.worth, $1.bar) > ($1.worth, $0.bar) }
        var out: [Int] = []
        let apart = max(4, Int((10 / each).rounded()))
        for a in all where out.count < 6 && !out.contains(where: { abs($0 - a.bar) < apart }) { out.append(a.bar) }
        return out.map { beats[bars[$0]] }
    }
}

// MARK: Reading files written by older and newer versions

extension Music {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Song.self, forKey: .song), from: try c.decodeIfPresent(Double.self, forKey: .from) ?? 0, volume: (try c.decodeIfPresent(Double.self, forKey: .volume) ?? 0.8).clamped(0...1),
                  own: (try c.decodeIfPresent(Double.self, forKey: .own) ?? 0.3).clamped(0...1), givesWay: try c.decodeIfPresent(Bool.self, forKey: .givesWay) ?? true, leads: try c.decodeIfPresent(Bool.self, forKey: .leads) ?? true,
                  mayChange: try c.decodeIfPresent(Bool.self, forKey: .mayChange) ?? false)
    }
}
