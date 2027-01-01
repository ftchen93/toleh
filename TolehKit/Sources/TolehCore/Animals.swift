import Foundation
import simd

/// An animal, or a few of them close together, seen at one moment.
public struct Animal: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case bird, fish, cat, dog, other }

    public var kind: Kind
    /// The middle of them.
    public var spot: Spot
    /// How much room they take up, in degrees across and up.
    public var width: Double
    public var height: Double
    /// How certain it is that they are there, from 0 to 1.
    public var sure: Double
    /// How pleasing a picture of them is, from -1 to 1: light, colours, clutter.
    public var beauty: Double

    public init(_ kind: Kind, spot: Spot, width: Double, height: Double, sure: Double = 1, beauty: Double = 0.2) {
        (self.kind, self.spot, self.width, self.height, self.sure, self.beauty) = (kind, spot, width, height, sure, beauty)
    }

    /// How well they can be seen in a small picture.
    public var appeal: Double { sure + 0.5 * beauty - 0.004 * max(width, height) }
}

/// The same animals, all through one video.
public struct Herd: Hashable, Sendable {
    public struct Sight: Hashable, Sendable {
        /// Seconds into the footage.
        public var time: Double
        public var animal: Animal
    }

    public var kind: Animal.Kind
    /// In time order.
    public var sights: [Sight]
    /// Seconds between two looks around, as a rule.
    var gap: Double

    /// Where they are between two looks around, or just before or after one.
    public func state(at t: Double) -> Animal? {
        let i = sights.firstIndex { $0.time >= t } ?? sights.count, a = i > 0 ? sights[i - 1] : nil, b = i < sights.count ? sights[i] : nil
        if let a, let b, b.time - a.time < gap * 3.2 {
            let f = (t - a.time) / max(b.time - a.time, 1e-6), (x, y) = (a.animal, b.animal)
            func mix(_ p: Double, _ q: Double) -> Double { p * (1 - f) + q * f }
            return Animal(kind, spot: Spot(x.spot.direction * (1 - f) + y.spot.direction * f), width: mix(x.width, y.width), height: mix(x.height, y.height), sure: mix(x.sure, y.sure), beauty: mix(x.beauty, y.beauty))
        }
        return [a, b].compactMap { $0 }.filter { abs($0.time - t) < gap }.min { abs($0.time - t) < abs($1.time - t) }?.animal
    }

    /// The one sighting nearest to a moment.
    func nearest(to t: Double) -> Animal { sights.min { abs($0.time - t) < abs($1.time - t) }!.animal }
}

extension Watched {
    /// Which animals there are, those that are there the longest and the most surely first. Something seen only once doesn't
    /// count, however sure it was: the next time it was no longer there, or never had been.
    public func herds() -> [Herd] {
        let looks = glances.compactMap { g in g.animals.map { (time: g.time, animals: $0) } }, d = zip(looks.dropFirst(), looks).map { $0.time - $1.time }.sorted()
        let gap = d.isEmpty ? max(duration, 1) : d[d.count / 2]
        var all: [(herd: Herd, last: Int)] = []
        for (k, look) in looks.enumerated() {
            var taken: Set<Int> = []
            for a in look.animals.sorted(by: { $0.sure > $1.sure }) {
                /// A flock is wide, and its middle isn't quite where it was before.
                func away(_ i: Int) -> Double { a.spot.away(from: all[i].herd.sights.last!.animal.spot) }
                let old = all.indices.filter { i in !taken.contains(i) && all[i].herd.kind == a.kind && k - all[i].last <= 3 && away(i) < 28 + 0.35 * (a.width + all[i].herd.sights.last!.animal.width) }.min { away($0) < away($1) }
                if let i = old { all[i].herd.sights.append(Herd.Sight(time: look.time, animal: a)); all[i].last = k; taken.insert(i) } else {
                    taken.insert(all.count)
                    all.append((Herd(kind: a.kind, sights: [Herd.Sight(time: look.time, animal: a)], gap: gap), k))
                }
            }
        }
        func weight(_ h: Herd) -> Double { h.sights.reduce(0) { $0 + $1.animal.sure } }
        return all.map(\.herd).filter { $0.sights.count > 1 || looks.count == 1 }.map { $0.calmed() }.sorted { weight($0) > weight($1) }
    }
}

private extension Herd {
    /// Evens out how far off each look around was. A cat is where it was seen; a flock across the pond hardly moves, but each time
    /// other ones of it are noticed.
    func calmed() -> Herd {
        guard kind != .cat, kind != .dog, sights.count > 2 else { return self }
        var h = self
        for i in sights.indices {
            let near = sights[max(0, i - 2)...min(sights.count - 1, i + 2)].filter { abs($0.time - sights[i].time) < gap * 2.6 && $0.animal.spot.away(from: sights[i].animal.spot) < 40 }
            func mean(_ v: (Animal) -> Double) -> Double { near.reduce(0) { $0 + v($1.animal) * $1.animal.sure } / near.reduce(0) { $0 + $1.animal.sure } }
            h.sights[i].animal.spot = Spot(near.reduce(Vec3.zero) { $0 + $1.animal.spot.direction * $1.animal.sure })
            (h.sights[i].animal.width, h.sights[i].animal.height) = (mean(\.width), mean(\.height))
        }
        return h
    }
}
