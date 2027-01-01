import Foundation

/// The beats of a song, made out of how much each moment sounds like one.
///
/// Peaks alone won't do: some beats are only felt, and some notes between them are louder than any beat. People tap along
/// evenly, so this looks for the row of beats that fits the whole song best while hardly ever changing its pace.
public struct Pulse: Sendable {
    /// Moments in a second, in what goes in.
    public static let rate = 50.0

    /// Seconds, in time order.
    public private(set) var beats: [Double] = []
    /// Which of the beats start a bar.
    public private(set) var bars: [Int] = []
    /// How clear the beat is, from 0, where none was to be heard, to 1.
    public private(set) var sureness = 0.0

    /// Twice as fine as what goes in, so that the pace doesn't have to jump between whole steps.
    private static let fine = 2
    /// Steps from one beat to the next, from 215 beats a minute down to 55.
    private static let gaps = Int(60 / 215 * rate * Double(fine))...Int((60 / 55 * rate * Double(fine)).rounded(.up))

    /// - Parameters:
    ///   - beat: how much more likely than not there is a beat, as a logarithm, for every fiftieth of a second.
    ///   - bar: the same for the beginning of a bar.
    public init(beat: [Float], bar: [Float]) {
        guard beat.count == bar.count, beat.count > Self.gaps.upperBound else { return }
        // Being very sure about one moment must not outweigh all the others.
        func tamed(_ v: Double) -> Double { let p = 0.04 + 0.92 / (1 + exp(-v)); return log(p / (1 - p)) }
        func finer(_ row: [Float]) -> [Double] {
            (0..<(row.count * Self.fine)).map { i in
                let k = i / Self.fine, f = Double(i % Self.fine) / Double(Self.fine)
                return Double(row[k]) * (1 - f) + Double(row[min(k + 1, row.count - 1)]) * f
            }
        }
        let raw = finer(beat), found = Self.row(raw.map(tamed))
        guard found.count > 3 else { return }
        beats = found.map { Double($0) / Double(Self.fine) / Self.rate }
        sureness = found.map { i in 1 / (1 + exp(-raw[max(0, i - 1)...min(raw.count - 1, i + 1)].max()!)) }.reduce(0, +) / Double(found.count)
        let begins = finer(bar)
        bars = Self.bars(found.map { i in 1 / (1 + exp(-begins[max(0, i - 2)...min(begins.count - 1, i + 2)].max()!)) })
    }

    /// The row of steps that collects the most, minus what changes of pace cost.
    private static func row(_ worth: [Double]) -> [Int] {
        let n = worth.count, lowest = gaps.lowerBound, count = gaps.count
        // How well a row does that has a beat at a step, the last gap before it being so long; and how long the gap before that was.
        var best = [Float](repeating: -.infinity, count: n * count), before = [UInt8](repeating: 255, count: n * count)
        /// The best of a step, whatever the gap.
        var tops = [(value: Float, gap: Int)](repeating: (-.infinity, 0), count: n)
        // Someone who slows down a little does so gradually. Another pace altogether is as bad as a few missing beats.
        let reach = 14, jump: Float = 9
        let cost = (0..<count).map { g in (max(0, g - reach)...min(count - 1, g + reach)).map { h -> Float in let r = log(Double(g + lowest) / Double(h + lowest)) / 0.035; return min(jump, Float(r * r / 2)) } }
        for t in 0..<n {
            let mine = Float(worth[t])
            for g in 0..<count {
                let from = t - g - lowest
                // The song may begin with any gap, but every beat left out at the start costs a little.
                guard from >= 0 else { if t < gaps.upperBound { best[t * count + g] = mine } ; continue }
                var top = tops[from].value - jump, pick = tops[from].gap
                let lo = max(0, g - reach), row = from * count
                for h in lo...min(count - 1, g + reach) {
                    let v = best[row + h] - cost[g][h - lo]
                    if v > top { (top, pick) = (v, h) }
                }
                best[t * count + g] = top + mine
                before[t * count + g] = UInt8(pick)
            }
            for g in 0..<count where best[t * count + g] > tops[t].value { tops[t] = (best[t * count + g], g) }
        }
        guard var t = (max(0, n - gaps.upperBound)..<n).max(by: { tops[$0].value < tops[$1].value }) else { return [] }
        var g = tops[t].gap, out: [Int] = []
        while t >= 0 {
            out.append(t)
            let h = before[t * count + g]
            t -= g + lowest
            guard h != 255 else { break }
            g = Int(h)
        }
        return out.reversed()
    }

    /// Which beats start a bar of three or four, given how likely each of them does.
    private static func bars(_ likely: [Double]) -> [Int] {
        // Every place in a bar of three, then every place in a bar of four.
        let places = [(3, 0), (3, 1), (3, 2), (4, 0), (4, 1), (4, 2), (4, 3)], jump = 7.0
        func next(_ s: Int) -> Int { s < 3 ? (s + 1) % 3 : 3 + (s - 2) % 4 }
        var best = [Double](repeating: 0, count: places.count), before: [[Int]] = []
        for p in likely {
            let q = 0.03 + 0.94 * p, top = best.indices.max { best[$0] < best[$1] }!
            var now = [Double](repeating: -.infinity, count: places.count), from = [Int](repeating: top, count: places.count)
            for s in places.indices { now[s] = best[top] - jump }
            for s in places.indices where best[s] > now[next(s)] { (now[next(s)], from[next(s)]) = (best[s], s) }
            for s in places.indices { now[s] += places[s].1 == 0 ? log(q) : log(1 - q) }
            best = now
            before.append(from)
        }
        var s = best.indices.max { best[$0] < best[$1] }!, out: [Int] = []
        for i in likely.indices.reversed() {
            if places[s].1 == 0 { out.append(i) }
            s = before[i][s]
        }
        return out.reversed()
    }
}
