import Foundation
import simd

/// A camera move that is planned as a whole, from the first picture of a shot to the last.
///
/// Going near to a face throws away most of what a 360 camera saw, and what is left gets soft. A flight keeps far out: there
/// is the place, with everybody in it, it is all sharp, and the view can travel. How far out, how fast and in which order was
/// measured on an edit that people like.
public enum Flight: String, Codable, CaseIterable, Sendable {
    /// A tiny planet that rocks to the music and whirls round. Then it comes down to them.
    case land
    /// Sees them from far out, and goes up until they stand on a tiny planet.
    case rise
    /// Looks at the scenery, then swings round to them.
    case swing
    /// From far out right up to somebody.
    case near
    /// Slowly past them, from one side to the other.
    case drift
    /// Over the scenery, then up into the sky.
    case soar

    /// Anything shorter would be hectic.
    public var shortest: Double {
        switch self {
        case .land: 3.1
        case .rise: 2.4
        case .swing: 2.2
        case .soar: 2
        case .near: 1.6
        case .drift: 1.2
        }
    }

    /// How long it is a planet before it falls, when no song says otherwise.
    public static let drop = 1.8

    /// The same with this song: so many beats that it falls when a bar begins.
    public static func drop(on song: Song?) -> Double {
        guard let song, song.hasBeat else { return drop }
        let gaps = zip(song.beats.dropFirst(), song.beats).map(-).sorted(), beat = gaps[gaps.count / 2]
        return [4, 2, 3, 8, 6].map { Double($0) * beat }.first { (1.35...2.35).contains($0) } ?? drop
    }
}

/// What a flight goes by. It is kept with the shot, so that the flight can be planned anew whenever the shot gets longer or
/// shorter, the song changes or the picture gets another shape.
public struct Course: Codable, Hashable, Sendable {
    public enum About: String, Codable, Sendable { case people, animals, scenery }
    /// Something to look at: where it is, and how much room it takes up in degrees.
    public struct Place: Codable, Hashable, Sendable {
        public var spot: Spot
        public var width: Double
        public var height: Double

        public init(spot: Spot, width: Double, height: Double) { (self.spot, self.width, self.height) = (spot, width, height) }
    }

    /// Where that is which the shot is about, at some moments in time order.
    public var goal: [Sighting]
    /// How much room they take up, in degrees. Nothing at all for scenery.
    public var width: Double
    public var height: Double
    /// Another direction worth looking in.
    public var other: Double?
    /// Animals, when those are what is to be seen in the other direction.
    public var from: Place?
    /// Nil in shots from before there were animals.
    public var about: About?
    /// Footage pixels in a degree.
    public var detail: Double
    public var isLively: Bool
    /// They take turns in which way they go.
    public var toRight: Bool

    public init(goal: [Sighting], width: Double = 0, height: Double = 0, other: Double? = nil, detail: Double = 15, isLively: Bool = true, toRight: Bool = true) {
        (self.goal, self.width, self.height, self.other, self.detail, self.isLively, self.toRight) = (goal, width, height, other, detail, isLively, toRight)
    }

    var hasPeople: Bool { height > 0 && about != .animals }
}

extension Flight {
    /// The view at one moment. Its yaw counts from what the shot is about.
    private struct Pose {
        var time: Double, yaw: Double, pitch: Double, lean = 0.0, fov: Double, move = Move.smooth
    }

    /// The narrowest view that is still sharp. A wide picture spreads it over more pixels than a tall one.
    static func narrowest(_ detail: Double, _ shape: Shape) -> Double { ((shape.aspect > 1 ? 1500.0 : 1250) / max(detail, 1)).clamped(92...124) }

    /// The view of animals that are so wide apart. They are small and far away, so it goes nearer than to people, even if that
    /// costs some sharpness.
    static func nearest(to width: Double, _ detail: Double, _ shape: Shape) -> Double {
        /// From one edge of the picture to the other.
        func across(_ fov: Double) -> Double {
            let map = PictureMap(Aim(yaw: 0, pitch: 0, fov: fov), aspect: shape.aspect)
            return Spot(map.direction(Vec2(0, 0.5))).away(from: Spot(map.direction(Vec2(1, 0.5))))
        }
        return stride(from: ((shape.aspect > 1 ? 1150.0 : 950) / max(detail, 1)).clamped(76...108), to: 130, by: 4).first { across($0) > width } ?? 130
    }

    /// The camera move of a shot.
    /// - Parameters:
    ///   - start: seconds into the footage, like `end`.
    ///   - hits: the beats while it shows, in seconds of the finished video since the shot began.
    ///   - drop: how long it stays a planet before it falls, in the same seconds.
    public func keys(_ c: Course, from start: Double, to end: Double, speed: Double = 1, in shape: Shape, hits: [Music.Mark] = [], drop: Double = Flight.drop) -> (still: Aim, keys: [Key]) {
        guard let first = c.goal.first, end > start else { return (.start, []) }
        let mean = c.goal.reduce(Vec3.zero) { $0 + $1.spot.direction }, middle = simd_length(mean) > 0.05 ? Spot(mean) : first.spot
        let plan = poses(c, middle, (end - start) / speed, shape, hits, drop).map { p in var p = clear(p, c, middle, shape); p.time = start + p.time * speed; return p }
        // From this far out it takes a good deal of walking about before the view has to go along.
        let slack = self == .near ? 4.0 : 12
        let stays = c.goal.allSatisfy { abs(($0.spot.yaw - middle.yaw).wrapped) < slack }
        let way = stays ? [] : Follow.keys(from: c.goal, aim: Aim(yaw: middle.yaw, pitch: 0, fov: 100), calm: 0.7, slack: slack * 0.4)
        let theirs = Path(keys: way, still: Aim(yaw: middle.yaw, pitch: 0)), own = Path(keys: plan.map { Key(time: $0.time, aim: Aim(yaw: $0.yaw, pitch: $0.pitch, lean: $0.lean, fov: $0.fov), move: $0.move) }, still: .start)
        // Both ways at once: that of the flight, and theirs.
        let more = way.map(\.time).filter { t in t > start + 0.2 && t < end - 0.2 && !plan.contains { abs($0.time - t) < 0.3 } }
        var keys = (plan.map(\.time) + more).sorted().map { t in
            var a = own.aim(at: t)
            a.yaw += theirs.aim(at: t).yaw
            return Key(time: t, aim: a, move: plan.last { $0.time <= t }?.move ?? .smooth)
        }
        // Written so that the first one is an ordinary direction.
        let shift = keys[0].aim.yaw - keys[0].aim.yaw.wrapped
        for i in keys.indices { keys[i].aim.yaw -= shift }
        return (keys[0].aim, keys)
    }

    /// - Parameter l: how long the shot is, in seconds of the finished video.
    private func poses(_ c: Course, _ goal: Spot, _ l: Double, _ shape: Shape, _ hits: [Music.Mark], _ drop: Double) -> [Pose] {
        /// So far into the shot, or the beat near that. The beginning of a bar is worth a little more.
        func hit(_ part: Double, _ range: ClosedRange<Double>) -> Double {
            let t = part * l
            let near = hits.filter { range.contains($0.time / l) && abs($0.time - t) < 0.14 * l }.min { abs($0.time - t) - ($0.kind == .bar ? 0.05 * l : 0) < abs($1.time - t) - ($1.kind == .bar ? 0.05 * l : 0) }
            return near?.time ?? t
        }
        let side: Double = c.toRight ? 1 : -1, part = c.isLively ? 1 : 0.55, isWild = c.about == .animals, wild = isWild ? Self.nearest(to: c.width, c.detail, shape) : 0
        /// The camera is held up high, so those around it are below, and the horizon belongs above the middle. Animals are where they are.
        let level = isWild ? (goal.pitch + 4).clamped(-35...35) : c.hasPeople ? -15.0 : -8
        /// How wide a planet is. In a tall picture it would get too small.
        let planet = shape.aspect > 1 ? 300.0 : 286
        switch self {
        case .land:
            let fall = min(drop, l - 1), beat = fall / 4, down = min(fall + min(1.35, 0.72 * (l - fall)), l - 0.1), top = -84.0
            let turns = c.isLively ? 720.0 : 0
            /// A calm one begins turned aside. In a tall picture, whoever is near would be cut off if it were as far.
            let aside = c.isLively || shape.aspect >= 1 ? 100.0 : 45
            var out = [Pose(time: 0, yaw: c.isLively ? 0 : -aside * side, pitch: top, fov: planet)]
            if c.isLively {
                // Back and forth like a record under somebody's hand, further every time. Then it is let go.
                out += [(0.35, 0.0), (0.95, -40), (1.45, 12), (2, -58)].map { Pose(time: $0.0 * beat, yaw: $0.1 * side, pitch: top, fov: planet) }
            }
            // It falls fast and lands softly.
            out.append(Pose(time: fall, yaw: (turns - 0.34 * aside) * side, pitch: top, fov: planet * 0.96))
            out.append(Pose(time: fall + 0.4 * (down - fall), yaw: (turns - 0.09 * aside) * side, pitch: (top + level) / 2 + 3, fov: 214))
            out.append(Pose(time: down, yaw: turns * side, pitch: level, fov: isWild ? wild * 1.12 : 142, move: .even))
            out.append(Pose(time: l, yaw: turns * side, pitch: level, fov: isWild ? wild : 135, move: .even))
            return out
        case .rise:
            let up = hit(0.42, 0.25...0.6), there = min(max(hit(0.84, 0.7...0.92), up + 0.6), l - 0.1)
            // From animals on one side it turns on its way up, until those on the other side are the ones who stand on top.
            if isWild, let away = c.other.map({ ($0 - goal.yaw).wrapped }) {
                let way: Double = away < 0 ? -1 : 1
                return [Pose(time: 0, yaw: -3 * way, pitch: level, fov: wild * 1.1, move: .even), Pose(time: up, yaw: 0, pitch: level - 1, fov: wild * 1.25),
                        Pose(time: there, yaw: away - 6 * way, pitch: -76, fov: planet * 0.98, move: .even), Pose(time: l, yaw: away + 4 * way, pitch: -76, fov: planet, move: .even)]
            }
            return [Pose(time: 0, yaw: -4 * side, pitch: level, fov: isWild ? wild * 1.1 : 184, move: .even), Pose(time: up, yaw: 0, pitch: level - 1, fov: isWild ? wild * 1.25 : 206),
                    Pose(time: there, yaw: 18 * side * part, pitch: -76, fov: planet * 0.98, move: .even), Pose(time: l, yaw: 26 * side * part, pitch: -76, fov: planet, move: .even)]
        case .swing:
            if let from = c.from {
                // The animals first, and long enough to be looked at. Then to those who came to see them.
                let away = (from.spot.yaw - goal.yaw).wrapped, near = Self.nearest(to: from.width, c.detail, shape), high = (from.spot.pitch + 4).clamped(-35...35)
                let go = hit(0.42, 0.3...0.52), there = min(max(hit(0.7, 0.6...0.85), go + 0.7), l - 0.1)
                return [Pose(time: 0, yaw: away + 2 * side, pitch: high, fov: near * 1.12, move: .even), Pose(time: go, yaw: away, pitch: high, fov: near),
                        Pose(time: there, yaw: 0, pitch: level - 4, fov: 160, move: .even), Pose(time: l, yaw: away < 0 ? 3 : -3, pitch: level - 4, fov: 150, move: .even)]
            }
            let away = c.other.map { ($0 - goal.yaw).wrapped } ?? 150 * side, go = hit(0.22, 0.1...0.4), there = min(max(hit(0.66, 0.5...0.85), go + 0.7), l - 0.1)
            return [Pose(time: 0, yaw: away * 1.04, pitch: -6, fov: 134, move: .even), Pose(time: go, yaw: away, pitch: -7, fov: 126),
                    Pose(time: there, yaw: 0, pitch: isWild ? level : level - 4, fov: isWild ? wild * 1.2 : 160, move: .even), Pose(time: l, yaw: away < 0 ? 3 : -3, pitch: isWild ? level : level - 4, fov: isWild ? wild : 150, move: .even)]
        case .near:
            let there = min(max(hit(0.5, 0.35...0.7), 0.6), l - 0.1), close = isWild ? Aim(yaw: 0, pitch: level, fov: wild) : close(c, goal, shape), wide = Aim(yaw: 0, pitch: (level + goal.pitch) / 2, fov: isWild ? 168 : 178)
            return [Pose(time: 0, yaw: -8 * side, pitch: wide.pitch, lean: -4 * side * part, fov: wide.fov), Pose(time: there, yaw: close.yaw, pitch: close.pitch, fov: close.fov * 1.07, move: .even),
                    Pose(time: l, yaw: close.yaw, pitch: close.pitch, fov: close.fov, move: .even)]
        case .drift:
            // Slowly enough to look at something meanwhile. The cut and the next shot are quick enough.
            let much = min(isWild ? 12 : 20, (isWild ? 3 : 4.5) * l) * part
            if isWild { return [Pose(time: 0, yaw: -much * side, pitch: level, fov: wild * 1.18, move: .even), Pose(time: l, yaw: 0.8 * much * side, pitch: level, fov: wild, move: .even)] }
            return [Pose(time: 0, yaw: -much * side, pitch: level + 3, lean: -3 * side * part, fov: 164, move: .even), Pose(time: l, yaw: 0.8 * much * side, pitch: level - 2, lean: 3 * side * part, fov: 180, move: .even)]
        case .soar:
            let up = hit(0.55, 0.35...0.7)
            return [Pose(time: 0, yaw: -8 * side, pitch: level - 2, fov: 208, move: .even), Pose(time: up, yaw: 0, pitch: level - 13, fov: 220), Pose(time: l, yaw: 6 * side, pitch: 48, fov: 262)]
        }
    }

    /// The same view a little higher, if somebody near would lose the top of their head.
    private func clear(_ p: Pose, _ c: Course, _ goal: Spot, _ shape: Shape) -> Pose {
        guard c.hasPeople, p.pitch > -60 else { return p }
        var p = p
        let top = Spot(yaw: 0, pitch: min(goal.pitch + c.height / 2, 85)).direction
        while p.pitch < 25, let at = PictureMap(Aim(yaw: p.yaw, pitch: p.pitch, lean: p.lean, fov: p.fov), aspect: shape.aspect).point(top), (0...1).contains(at.x), (-0.6...0.07).contains(at.y) { p.pitch += 1 }
        return p
    }

    /// The view right up to somebody, in the middle of the picture: at the edge of a wide one, faces bend.
    private func close(_ c: Course, _ goal: Spot, _ shape: Shape) -> Aim {
        let at = Spot(yaw: 0, pitch: goal.pitch), fov = Framing.aim(on: [(at, max(c.width, 8), max(c.height, 8))], .medium, shape, detail: c.detail).fov
        return Aim(yaw: 0, pitch: goal.pitch, fov: max(fov, Self.narrowest(c.detail, shape))).putting(at.direction, at: Vec2(0.5, shape.aspect > 1 ? 0.49 : 0.45), aspect: shape.aspect)
    }
}

// MARK: In a project

extension Project {
    /// Everything that a flight is planned for.
    private struct Plan {
        var flight: Flight, course: Course, from: Double, to: Double, speed: Double, shape: Shape, hits: [Music.Mark], drop: Double

        var keys: (still: Aim, keys: [Key]) { flight.keys(course, from: from, to: to, speed: speed, in: shape, hits: hits, drop: drop) }
        func isLike(_ o: Plan) -> Bool {
            flight == o.flight && course == o.course && from == o.from && to == o.to && speed == o.speed && shape == o.shape && abs(drop - o.drop) < 1e-6
                && hits.elementsEqual(o.hits) { $0.kind == $1.kind && abs($0.time - $1.time) < 1e-6 }
        }
    }

    private var plans: [Clip.ID: Plan] {
        guard clips.contains(where: { $0.take?.flight != nil }) else { return [:] }
        let song = music.flatMap { $0.isLeading ? $0 : nil }, beats = (song?.marks(duration, beyond: 1) ?? []).filter { $0.kind >= .beat }, drop = Flight.drop(on: song?.song)
        var out: [Clip.ID: Plan] = [:], at = 0.0
        for c in clips {
            let begin = at
            at += c.length
            guard let flight = c.take?.flight, let course = c.take?.course else { continue }
            let hits = beats.filter { $0.time > begin && $0.time < begin + c.length }.map { Music.Mark($0.time - begin, $0.kind) }
            out[c.id] = Plan(flight: flight, course: course, from: c.start, to: c.end, speed: c.speed, shape: shape, hits: hits, drop: drop)
        }
        return out
    }

    /// Plans every flight anew for the time it has now, and for the beats that come while it shows.
    /// - Parameter old: the project before. Flights for which nothing is different stay exactly as they are there, even if they would be
    ///   planned in another way today: a video that you are happy with doesn't change because you change something else.
    public mutating func fly(after old: Project? = nil) {
        let plans = plans, before = old?.plans ?? [:]
        for i in clips.indices {
            guard let plan = plans[clips[i].id] else { continue }
            if let was = before[clips[i].id], was.isLike(plan), let c = old?.clips.first(where: { $0.id == clips[i].id }), !c.keys.isEmpty { clips[i].take((c.still, c.keys)) } else { clips[i].take(plan.keys) }
        }
    }

    /// After any change: the cuts go back onto the beat, and every flight fits its shot again. One that you have changed by
    /// hand is yours from then on, and stays the way you left it. A video that begins on a planet goes on doing that, whichever
    /// shot comes first now.
    /// - Parameters:
    ///   - inTime: not while an edge is still being pulled at.
    ///   - director: someone who knows the footage, for shots that have to be seen in another way at their new place.
    public mutating func settle(after old: Project, inTime: Bool = true, by director: Director? = nil) {
        tellKeysApart()
        /// What the flights would be like now. Some changes have planned them anew already.
        var flown = self
        flown.fly()
        for i in clips.indices where clips[i].take?.flight != nil {
            guard let was = old.clips.first(where: { $0.id == clips[i].id }), was.take == clips[i].take else { continue }
            if !was.moves(like: clips[i]), !flown.clips[i].moves(like: clips[i]) { clips[i].letGo(after: was) }
        }
        restage(after: old, by: director)
        if inTime, !isCut(like: old) { keepTime() }
        fly(after: old)
    }
}
