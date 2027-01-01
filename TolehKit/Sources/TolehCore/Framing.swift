import Foundation
import simd

/// Where someone is while a shot lasts, and how big they look.
public struct Trail: Sendable, Hashable {
    /// The middle of the head and shoulders, in time order.
    public var sightings: [Sighting]
    /// Degrees across and up.
    public var width: Double
    public var height: Double

    public init(_ sightings: [Sighting], width: Double, height: Double) { (self.sightings, self.width, self.height) = (sightings, width, height) }

    public func spot(at time: Double) -> Spot? {
        guard let i = sightings.firstIndex(where: { $0.time >= time }) else { return sightings.last?.spot }
        guard i > 0 else { return sightings[0].spot }
        let (a, b) = (sightings[i - 1], sightings[i]), f = (time - a.time) / max(b.time - a.time, 1e-9)
        return Spot(a.spot.direction * (1 - f) + b.spot.direction * f)
    }

    func head(at time: Double) -> (spot: Spot, width: Double, height: Double)? { spot(at: time).map { Framing.head(of: ($0, width, height)) } }
}

/// How much of someone the picture shows.
public enum Size: String, Codable, CaseIterable, Sendable {
    case close, medium, wide

    /// The share of the picture's height that head and shoulders take up.
    var share: Double { [.close: 0.6, .medium: 0.4, .wide: 0.23][self]! }
    /// Beyond this, faces near the edge bend too much.
    var widest: Double { [.close: 112, .medium: 122, .wide: 138][self]! }

    public var closer: Size? { self == .wide ? .medium : self == .medium ? .close : nil }
    public var wider: Size? { self == .close ? .medium : self == .medium ? .wide : nil }
}

/// Puts people into the picture the way a camera operator would.
public enum Framing {
    /// The narrowest view that still looks sharp.
    /// - Parameter detail: footage pixels in a degree.
    public static func narrowest(_ detail: Double) -> Double { (950 / max(detail, 1)).clamped(56...76) }

    /// Just the head, which is the upper middle of head and shoulders.
    static func head(of p: (spot: Spot, width: Double, height: Double)) -> (spot: Spot, width: Double, height: Double) {
        (Spot(yaw: p.spot.yaw, pitch: min(90, p.spot.pitch + p.height * 0.26)), p.width * 0.36, p.height * 0.42)
    }

    /// Whether someone can be shown without half of this other head at the edge of the picture.
    /// - Parameter reach: see below.
    static func isClear(_ p: (spot: Spot, width: Double, height: Double), of head: (spot: Spot, width: Double, height: Double), _ reach: (across: Double, up: Double)) -> Bool {
        let across = abs((p.spot.yaw - head.spot.yaw).wrapped) * cos(((p.spot.pitch + head.spot.pitch) / 2).radians) - head.width / 2, up = abs(p.spot.pitch - head.spot.pitch) - head.height / 2
        return across > reach.across * 0.75 || up > reach.up * 0.75
    }

    /// How far a picture of someone goes on beyond them, in degrees, at the least: when they are to one side of it, and near.
    static func reach(_ shape: Shape) -> (across: Double, up: Double) {
        let map = PictureMap(Aim(yaw: 0, pitch: 0, fov: 88), aspect: shape.aspect)
        func from(_ a: Vec2, to b: Vec2) -> Double { Spot(map.direction(a)).away(from: Spot(map.direction(b))) }
        return (from(Vec2(0.68, 0.44), to: Vec2(1, 0.44)), from(Vec2(0.5, 0.44), to: Vec2(0.5, 0)))
    }

    /// The view for people who are at these places now.
    public static func aim(on people: [(spot: Spot, width: Double, height: Double)], _ size: Size, _ shape: Shape, detail: Double) -> Aim {
        let group = Group(people, size, shape)
        /// The narrowest view for which something holds that holds for every wider one too.
        func least(_ fits: (Double) -> Bool) -> Double {
            var (lo, hi) = (narrowest(detail), size.widest)
            guard !fits(lo) else { return lo }
            for _ in 0..<12 { let mid = (lo + hi) / 2; if fits(mid) { hi = mid } else { lo = mid } }
            return hi
        }
        return group.placed(max(least(group.isRoomy), least(group.isAll)))
    }

    /// How wide the view has to be for all of them to be in it. Nil when they are too far apart.
    public static func room(for people: [(spot: Spot, width: Double, height: Double)], _ shape: Shape) -> Double? {
        let group = Group(people, .wide, shape)
        guard group.isAll(Size.wide.widest) else { return nil }
        return stride(from: 40, to: Size.wide.widest, by: 4).first { group.isAll($0) } ?? Size.wide.widest
    }

    /// People, and how they would show in a view around them.
    private struct Group {
        let middle: Spot, corners: [[Vec3]], size: Size, aspect: Double

        init(_ people: [(spot: Spot, width: Double, height: Double)], _ size: Size, _ shape: Shape) {
            (self.size, aspect) = (size, shape.aspect)
            // Everyone's heads and shoulders as corners in the scene, and the point halfway between the outermost.
            corners = people.map { p in
                [(-0.5, 0.0), (0.5, 0.0), (0.0, 0.5), (0.0, -0.5)].map { x, y in
                    Spot(yaw: p.spot.yaw + x * p.width / max(cos(p.spot.pitch.radians), 0.3), pitch: (p.spot.pitch + y * p.height).clamped(-90...90)).direction
                }
            }
            middle = Spot(people.reduce(Vec3.zero) { $0 + $1.spot.direction })
        }

        func placed(_ fov: Double) -> Aim { Framing.view(middle, fov, size, aspect) }

        private func places(_ fov: Double) -> [[Vec2]]? {
            let map = PictureMap(placed(fov), aspect: aspect), p = corners.map { $0.compactMap { map.point($0) } }
            return p.contains { $0.count < 4 } ? nil : p
        }
        /// Heads and shoulders no larger than this size asks for.
        func isRoomy(_ fov: Double) -> Bool { places(fov).map { $0.allSatisfy { $0[3].y - $0[2].y <= size.share && $0[1].x - $0[0].x <= 0.86 } } ?? false }
        /// Everyone in the picture. One person may touch the edge; that is what being close is about.
        func isAll(_ fov: Double) -> Bool { corners.count < 2 || places(fov).map { $0.joined().allSatisfy { $0.x > 0.03 && $0.x < 0.97 && $0.y > 0.03 && $0.y < 0.97 } } ?? false }
    }

    /// Puts a place where faces belong: a little above the middle, except up close and in a wide picture.
    /// - Parameter across: where between the left edge, 0, and the right one, 1.
    fileprivate static func view(_ s: Spot, _ fov: Double, _ size: Size, _ aspect: Double, across: Double = 0.5) -> Aim {
        Aim(yaw: s.yaw, pitch: s.pitch, fov: fov).putting(s.direction, at: Vec2(across, size == .close || aspect > 1.5 ? 0.49 : 0.44), aspect: aspect)
    }

    /// Looks straight down from above, with everything around it: a tiny planet.
    public static func planet(yaw: Double) -> Aim { Aim(yaw: yaw, pitch: -90, fov: 288) }

    /// The camera move of a shot: it follows them calmly, or stands still when they hardly move, and slowly goes closer.
    ///
    /// They are in the middle, unless the edge of the picture would cut through the head of somebody near who has nothing to
    /// do with it. Then they are to one side, as far as that helps.
    /// - Parameters:
    ///   - others: who else is near.
    ///   - push: how much closer it gets from beginning to end; below 1 it goes back instead.
    public static func keys(_ trails: [Trail], besides others: [Trail] = [], _ size: Size, _ shape: Shape, detail: Double, from start: Double, to end: Double, push: Double = 1.08, fromPlanet: Bool = false, toPlanet: Bool = false) -> (still: Aim, keys: [Key]) {
        guard let first = trails.first, !first.sightings.isEmpty, end > start else { return (.start, []) }
        // Everyone at the same moments, and the point between them.
        let times = first.sightings.map(\.time).filter { $0 >= start - 1e-3 && $0 <= end + 1e-3 }, moments = times.count > 1 ? times : [start, end]
        func people(_ t: Double) -> [(spot: Spot, width: Double, height: Double)] { trails.compactMap { r in r.spot(at: t).map { ($0, r.width, r.height) } } }
        let path = moments.map { t in Sighting(time: t, spot: Spot(people(t).reduce(Vec3.zero) { $0 + $1.spot.direction })) }
        let mean = path.reduce(Vec3.zero) { $0 + $1.spot.direction }, middle = Spot(simd_length(mean) > 0.05 ? mean : path[0].spot.direction)
        // The zoom that suits the whole shot: that of the moment that needs the most room. The very widest may be a fluke.
        let views = stride(from: 0, to: moments.count, by: max(1, moments.count / 8)).map { aim(on: people(moments[$0]), size, shape, detail: detail) }
        let fov = views.map(\.fov).sorted()[views.count * 3 / 4]
        let places = path.allSatisfy { $0.spot.away(from: middle) < 0.055 * fov } ? nil : Follow.keys(from: path, aim: Aim(yaw: path[0].spot.yaw, pitch: 0, fov: fov), calm: 0.6, slack: max(1.2, fov * 0.018))
        // From beginning to end it stays sharp, and faces don't bend. Two people are both in it even at its closest.
        let much = max(push, 1 / push), least = trails.count > 1 ? fov : narrowest(detail)
        let near = max(least, min(fov / much.squareRoot(), size.widest / much)), far = min(near * much, max(near, size.widest))
        /// The whole move, with them at this place across the picture.
        func move(_ across: Double) -> [Key] {
            func view(_ s: Spot, _ t: Double) -> Aim {
                let part = (t - start) / (end - start)
                return Self.view(s, near * pow(far / near, push > 1 ? 1 - part : part), size, shape.aspect, across: across)
            }
            var keys = places?.map { Key(time: $0.time, aim: view($0.aim.spot, $0.time).near($0.aim.yaw)) } ?? [start, end].map { Key(time: $0, aim: view(middle, $0), move: .even) }
            for i in keys.indices.dropFirst() { keys[i].aim = keys[i].aim.near(keys[i - 1].aim.yaw) }
            return keys
        }
        // As a tiny planet everybody is in it anyway.
        let shown = stride(from: start + (fromPlanet ? 2.1 : 0), through: end - (toPlanet ? 1.9 : 0), by: max(0.2, (end - start) / 24))
        func trouble(_ keys: [Key], _ across: Double) -> Double {
            let path = Path(keys: keys, still: keys[0].aim)
            var sum = 0.0, count = 0.0
            for t in shown {
                let aim = path.aim(at: t)
                for o in others.compactMap({ $0.head(at: t) }) {
                    // Half a head is worst. A whole one still takes the eye off those it is about.
                    let s = share(of: o, in: aim, shape.aspect)
                    sum += min(1, o.height / aim.fov / 0.2) * (4 * s * (1 - s) + 0.35 * s)
                }
                for p in trails.compactMap({ $0.head(at: t) }) { sum += 4 * (1 - share(of: p, in: aim, shape.aspect)) }
                count += 1
            }
            return sum / max(count, 1) + 0.25 * pow((across - 0.5) / 0.2, 2)
        }
        var best = move(0.5)
        if !others.isEmpty {
            var now = trouble(best, 0.5)
            for across in stride(from: 0.3, through: 0.701, by: 0.04) {
                let m = move(across), t = trouble(m, across)
                if t < now - 0.02 { (best, now) = (m, t) }
            }
        }
        return planets(best, from: start, to: end, fromPlanet, toPlanet)
    }

    private static func planets(_ keys: [Key], from start: Double, to end: Double, _ first: Bool, _ last: Bool) -> (still: Aim, keys: [Key]) {
        var keys = keys
        if first, end - start > 2.5 { keys = descent(to: keys, still: keys[0].aim, from: start) }
        if last, end - start > (first ? 5 : 2.5) { keys = ascent(from: keys, still: keys[0].aim, to: end) }
        return (keys[0].aim, keys)
    }

    /// Seconds from the planet down to the ground.
    static let landing = 2.1

    /// Begins high above, turning slowly, and comes down to where the shot is by itself after two seconds.
    static func descent(to keys: [Key], still: Aim, from start: Double) -> [Key] {
        let land = start + landing, path = Path(keys: keys, still: still), goal = path.aim(at: land)
        return [Key(time: start, aim: planet(yaw: goal.yaw - 75), move: .even), Key(time: start + 0.7, aim: planet(yaw: goal.yaw - 50)), Key(time: land, aim: goal, move: keys.first?.move ?? .smooth)]
            + keys.filter { $0.time > land + 0.1 }
    }

    /// The other way round: goes up in the last two seconds, and turns slowly once it is there.
    static func ascent(from keys: [Key], still: Aim, to end: Double) -> [Key] {
        let leave = end - 1.9, last = Path(keys: keys, still: still).aim(at: leave)
        return keys.filter { $0.time < leave - 0.1 } + [Key(time: leave, aim: last), Key(time: end - 0.45, aim: planet(yaw: last.yaw + 50)), Key(time: end, aim: planet(yaw: last.yaw + 62), move: .even)]
    }

    /// How much of a head and shoulders is in the picture, from 0 to 1.
    static func share(of p: (spot: Spot, width: Double, height: Double), in aim: Aim, _ aspect: Double) -> Double {
        let map = PictureMap(aim, aspect: aspect), across = p.width / max(cos(p.spot.pitch.radians), 0.3), n = 6
        var inside = 0
        for x in 0...n { for y in 0...n {
            let to = Spot(yaw: p.spot.yaw + (Double(x) / Double(n) - 0.5) * across, pitch: (p.spot.pitch + (Double(y) / Double(n) - 0.5) * p.height).clamped(-90...90))
            if let q = map.point(to.direction), (0...1).contains(q.x), (0...1).contains(q.y) { inside += 1 }
        } }
        return Double(inside) / Double((n + 1) * (n + 1))
    }

    /// A slow turn over the scenery. It looks a little to the side when that keeps the edge of the picture from cutting
    /// someone in half: either they are in it or they aren't.
    /// - Parameter around: who is near, at some moments of the shot.
    public static func pan(yaw: Double, _ shape: Shape, from start: Double, to end: Double, right: Bool, isLively: Bool = false, fromPlanet: Bool = false, toPlanet: Bool = false, around: [(time: Double, people: [(spot: Spot, width: Double, height: Double)])] = []) -> (still: Aim, keys: [Key]) {
        func planets(_ m: (still: Aim, keys: [Key])) -> (still: Aim, keys: [Key]) { Self.planets(m.keys, from: start, to: end, fromPlanet, toPlanet) }
        guard around.contains(where: { !$0.people.isEmpty }) else { return planets(pan(straight: yaw, shape, from: start, to: end, right: right, isLively)) }
        func trouble(_ by: Double) -> Double {
            let move = pan(straight: yaw + by, shape, from: start, to: end, right: right, isLively), path = Path(keys: move.keys, still: move.still)
            var sum = 0.0
            for now in around {
                let aim = path.aim(at: now.time.clamped(start...end))
                for p in now.people {
                    let s = share(of: p, in: aim, shape.aspect)
                    sum += 4 * s * (1 - s) * min(1, p.height / 25)
                }
            }
            return sum / Double(around.count) + 0.12 * abs(by) / 35
        }
        var best = (by: 0.0, trouble: trouble(0))
        for k in 1...7 { for by in [Double(5 * k), Double(-5 * k)] {
            let t = trouble(by)
            if t < best.trouble { best = (by, t) }
        } }
        return planets(pan(straight: yaw + best.by, shape, from: start, to: end, right: right, isLively))
    }

    private static func pan(straight yaw: Double, _ shape: Shape, from start: Double, to end: Double, right: Bool, _ isLively: Bool) -> (still: Aim, keys: [Key]) {
        let half = (isLively ? min(22, (end - start) * 4.5) : min(10, (end - start) * 2)) * (right ? 1 : -1), fov = shape == .wide ? 108.0 : 112, pitch = -7.0, near = isLively ? 0.88 : 0.95
        let keys = [Key(time: start, aim: Aim(yaw: yaw - half, pitch: pitch, fov: fov), move: .even), Key(time: end, aim: Aim(yaw: yaw + half, pitch: pitch, fov: fov * near), move: .even)]
        return (keys[0].aim, keys)
    }
}
