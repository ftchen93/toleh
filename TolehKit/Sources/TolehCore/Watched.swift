import Foundation

/// A face, seen at one moment.
public struct Face: Codable, Hashable, Sendable {
    public var spot: Spot
    /// Degrees from chin to forehead.
    public var size: Double
    /// Degrees away from looking straight at the camera.
    public var turned: Double
    public var smiles: Bool
    /// How good a portrait it would make, from 0 to 1: sharp, well lit, eyes open.
    public var quality: Double
    /// Of the head and shoulders alone. Empty for faces too small to tell.
    public var looks: Looks

    public init(spot: Spot, size: Double, turned: Double = 0, smiles: Bool = false, quality: Double = 0.4, looks: Looks = Looks()) {
        (self.spot, self.size, self.turned, self.smiles, self.quality, self.looks) = (spot, size, turned, smiles, quality, looks)
    }
}

/// Someone, seen at one moment.
public struct Seen: Codable, Hashable, Sendable {
    /// The middle of the head and shoulders.
    public var spot: Spot
    /// Degrees across and up.
    public var width: Double
    public var height: Double
    public var face: Face?
    /// From 0, surely grown up, to 1, surely a baby or a small child.
    public var youth: Double
    /// What all of them looks like, in numbers that are close together for the same person. Empty for people too small to tell.
    public var looks: Looks
    /// How pleasing a picture of them is, from -1 to 1: light, colours, clutter. Nil for people too far off to matter.
    public var beauty: Double?

    public init(spot: Spot, width: Double, height: Double, face: Face? = nil, youth: Double = 0, looks: Looks = Looks(), beauty: Double? = nil) {
        (self.spot, self.width, self.height, self.face, self.youth, self.looks, self.beauty) = (spot, width, height, face, youth, looks, beauty)
    }

    /// Head and shoulders, which is what a picture of someone is built around.
    ///
    /// The box around someone very near often has another person in it, or is cut off. Their face says more then.
    public var bust: (spot: Spot, width: Double, height: Double) {
        guard let f = face, f.size > 9 else { return (spot, width, height) }
        return Self.bust(of: f.spot, size: f.size)
    }

    /// Head and shoulders that go with a face.
    public static func bust(of face: Spot, size: Double) -> (spot: Spot, width: Double, height: Double) {
        (Spot(yaw: face.yaw, pitch: (face.pitch - size * 0.7).clamped(-89...89)), size * 2.2, size * 2.9)
    }

    /// How different two sightings look, or infinity when there is no telling.
    public func unlike(_ other: Seen) -> Double {
        if let a = face?.looks, let b = other.face?.looks, !a.isEmpty, !b.isEmpty { return a.away(from: b) }
        return looks.away(from: other.looks)
    }

    /// From 0 for someone seen from behind to 1 for a clear face that looks at the camera.
    public var facing: Double {
        guard let f = face else { return 0.1 }
        return (1 - ((f.turned - 15) / 65).clamped(0...1)) * (0.5 + 0.5 * min(1, f.quality / 0.4))
    }

    /// From 0 for a passer-by in the distance to 1 for someone right in front of the camera.
    public var nearness: Double { max(((height - 11) / 32).clamped(0...1), face.map { (($0.size - 2.5) / 11).clamped(0...1) } ?? 0) }
    /// Degrees from chest to crown, whether it was the face or the figure that was seen better.
    var span: Double { max(height, (face?.size ?? 0) * 2.9) }
    /// What a sighting says for someone being there to be filmed: near, and not from behind.
    var weight: Double { pow(nearness, 1.5) * (0.35 + 0.65 * facing) }
}

/// What someone looks like, as a point on a sphere with many dimensions.
public struct Looks: Codable, Hashable, Sendable {
    public private(set) var values: [Int8] = []

    public static let count = 128
    public var isEmpty: Bool { values.isEmpty }

    public init() {}

    /// Squeezes a long list of numbers into a short one that keeps the distances.
    public init(_ long: [Float]) {
        guard !long.isEmpty else { return }
        var out = [Float](repeating: 0, count: Self.count), state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for v in long {
            // The same made-up signs every time: two numbers' worth of them for each value.
            for word in 0..<(Self.count / 64) {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                for bit in 0..<64 { out[word * 64 + bit] += state >> UInt64(bit) & 1 == 1 ? v : -v }
            }
        }
        let size = out.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard size > 0 else { return }
        values = out.map { Int8(($0 / size * 400).rounded().clamped(-127...127)) }
    }

    /// 0 for the very same looks; about 1 and more for someone else.
    public func away(from other: Looks) -> Double {
        guard values.count == other.values.count, !values.isEmpty else { return .infinity }
        var sum = 0
        for (a, b) in zip(values, other.values) { let d = Int(a) - Int(b); sum += d * d }
        return Double(sum).squareRoot() / 400
    }

    public init(from decoder: Decoder) throws {
        values = [UInt8](try decoder.singleValueContainer().decode(Data.self)).map { Int8(bitPattern: $0) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Data(values.map { UInt8(bitPattern: $0) }))
    }
}

private extension Float {
    func clamped(_ r: ClosedRange<Float>) -> Float { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }
}

/// A direction worth looking in for its own sake.
public struct Vista: Codable, Hashable, Sendable {
    public var yaw: Double
    /// How pleasing the picture is, from -1 to 1.
    public var beauty: Double

    public init(yaw: Double, beauty: Double) { (self.yaw, self.beauty) = (yaw, beauty) }
}

/// One look around, in all directions at once.
public struct Glance: Codable, Hashable, Sendable {
    /// Seconds into the footage.
    public var time: Double
    public var people: [Seen]
    public var vistas: [Vista]
    /// Nil when nobody looked for any this time.
    public var animals: [Animal]?
    /// How surely this is out in the open, from 0 to 1.
    public var outdoors: Double
    /// From 0 for black to 1 for white.
    public var light: Double

    public init(time: Double, people: [Seen] = [], vistas: [Vista] = [], animals: [Animal]? = nil, outdoors: Double = 0, light: Double = 0.5) {
        (self.time, self.people, self.vistas, self.animals, self.outdoors, self.light) = (time, people, vistas, animals, outdoors, light)
    }
}

/// What there was to hear. Everything is a row of numbers from 0 to 1, evenly spaced from the start.
public struct Heard: Codable, Hashable, Sendable {
    /// Seconds between two numbers of `laughs`, `voices` and `cheers`.
    public static let step = 0.5
    /// Seconds between two numbers of `levels`.
    public static let fine = 0.05

    public var laughs: [Double]
    public var voices: [Double]
    public var cheers: [Double]
    public var levels: [Double]

    public init(laughs: [Double] = [], voices: [Double] = [], cheers: [Double] = [], levels: [Double] = []) {
        (self.laughs, self.voices, self.cheers, self.levels) = (laughs, voices, cheers, levels)
    }

    static func at(_ row: [Double], _ time: Double, _ step: Double) -> Double {
        let i = Int((time / step).rounded(.down))
        return row.indices.contains(i) ? row[i] : 0
    }
    /// The highest value between two moments.
    static func most(_ row: [Double], _ from: Double, _ to: Double, _ step: Double) -> Double {
        let a = max(0, Int((from / step).rounded(.down))), b = min(row.count, Int((to / step).rounded(.up)))
        return a < b ? row[a..<b].max()! : 0
    }

    /// The quietest moment near this one: the place to cut without going through a word.
    public func pause(near time: Double, within reach: ClosedRange<Double>) -> Double {
        guard !levels.isEmpty else { return time }
        let a = max(0, Int(((time + reach.lowerBound) / Self.fine).rounded(.up))), b = min(levels.count - 1, Int(((time + reach.upperBound) / Self.fine).rounded(.down)))
        guard a <= b else { return time }
        /// A little silence around it counts, and staying close does too.
        func cost(_ i: Int) -> Double {
            let around = levels[max(0, i - 1)...min(levels.count - 1, i + 1)]
            return around.reduce(0, +) / Double(around.count) + 0.12 * abs(Double(i) * Self.fine - time)
        }
        let best = (a...b).min { cost($0) < cost($1) }!, now = Int((time / Self.fine).rounded())
        guard levels.indices.contains(now), cost(best) < cost(now) - 0.02 else { return time }
        return Double(best) * Self.fine
    }
}

/// Everything noticed in one video.
public struct Watched: Codable, Hashable, Sendable {
    /// Goes up when looking or listening changes so much that old notes are no longer worth keeping.
    public static let edition = 2

    public var edition = Self.edition
    public var duration: Double
    /// In time order.
    public var glances: [Glance]
    public var heard: Heard
    /// How fast the camera itself turns, in degrees a second, for every quarter of a second. Empty when not known.
    public var turning: [Double]
    /// Footage pixels in a degree: how far one can zoom in before it gets blurred.
    public var detail: Double

    public static let turnStep = 0.25

    public init(duration: Double, glances: [Glance], heard: Heard = Heard(), turning: [Double] = [], detail: Double = 16) {
        (self.duration, self.glances, self.heard, self.turning, self.detail) = (duration, glances, heard, turning, detail)
    }

    /// 1 while the camera is held calmly, near 0 while it is swung about.
    public func calm(from: Double, to: Double) -> Double {
        let a = max(0, Int(from / Self.turnStep)), b = min(turning.count, Int((to / Self.turnStep).rounded(.up)))
        guard a < b else { return 1 }
        let part = turning[a..<b].sorted()
        // A short swing in the middle is no better than a long one, so look at the fast end.
        return 1 - ((part[Int(Double(part.count - 1) * 0.85)] - 70) / 200).clamped(0...0.92)
    }

    /// Who holds the camera: their place among the people of each look around. Empty when nobody does, or nobody can tell.
    ///
    /// An arm or a stick is only so long, so they are much nearer than anybody else, all the time. And the camera goes where
    /// they go, so they stay on the same side of it. A camera that stands still is held by nobody, and none is held by a baby.
    func holder() -> [Int: Int] {
        let turns = turning.sorted()
        guard glances.count > 1, turns.isEmpty || turns[turns.count / 2] > 2 else { return [:] }
        let nearest = glances.enumerated().compactMap { k, g -> (glance: Int, index: Int, seen: Seen, next: Double)? in
            let order = g.people.indices.sorted { g.people[$0].span > g.people[$1].span }
            guard let i = order.first, g.people[i].nearness > 0.7 else { return nil }
            return (k, i, g.people[i], order.count > 1 ? g.people[order[1]].span : 0)
        }
        func sameSide(_ a: Seen, _ b: Seen) -> Bool { abs((a.bust.spot.yaw - b.bust.spot.yaw).wrapped) < 45 || a.bust.spot.away(from: b.bust.spot) < 35 }
        func some<T>(_ all: [T], _ n: Int) -> [T] { stride(from: 0, to: all.count, by: max(1, all.count / n)).map { all[$0] } }
        let few = some(nearest, 120)
        guard let side = few.max(by: { a, b in few.count { sameSide(a.seen, $0.seen) } < few.count { sameSide(b.seen, $0.seen) } }) else { return [:] }
        var there = nearest.filter { sameSide(side.seen, $0.seen) }
        // Somebody else may lean in for a moment.
        let samples = some(there, 12)
        there = there.filter { t in
            let d = samples.filter { $0.glance != t.glance }.map { t.seen.unlike($0.seen) }.filter(\.isFinite).sorted()
            return d.isEmpty || d[d.count / 2] < 0.92
        }
        guard there.count * 5 >= glances.count * 3, there.count > 1, there.map({ $0.next / $0.seen.span }).sorted()[there.count / 2] < 0.7,
              there.reduce(0, { $0 + $1.seen.youth }) / Double(there.count) < 0.5 else { return [:] }
        return Dictionary(uniqueKeysWithValues: there.map { ($0.glance, $0.index) })
    }

    /// The last look around at or before this moment.
    public func glance(before time: Double) -> Int? { glances.lastIndex { $0.time <= time + 1e-3 } }
}
