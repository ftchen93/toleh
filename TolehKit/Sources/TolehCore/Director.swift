import Foundation
import simd

/// What you want the draft to be like.
public struct Wishes: Codable, Hashable, Sendable {
    public enum Feel: String, Codable, CaseIterable, Sendable { case calm, lively }
    public enum View: String, Codable, CaseIterable, Sendable {
        /// From far out, with the place and everybody in it, and always on the move.
        case wide
        /// Near to one or two of them at a time.
        case close
    }

    /// Seconds. Nil keeps everything that is any good.
    public var length: Double?
    public var feel: Feel
    public var view: View
    /// Who it is about: any sighting of each of them. Empty leaves it to the footage.
    public var who: [Mention]
    /// Which animals it is about.
    public var animals: [Animal.Kind]
    /// Begins and ends as a tiny planet.
    public var planet: Bool
    /// The camera swings from one shot to the next.
    public var swings: Bool
    /// Comes with a song, unless there is one already.
    public var music: Bool
    /// Goes up to get something else out of the same footage.
    public var round: Int

    public init(length: Double? = 30, feel: Feel = .calm, view: View = .wide, who: [Mention] = [], animals: [Animal.Kind] = [], planet: Bool = true, swings: Bool = true, music: Bool = true, round: Int = 0) {
        (self.length, self.feel, self.view, self.who, self.animals, self.planet, self.swings, self.music, self.round) = (length, feel, view, who, animals, planet, swings, music, round)
    }

    /// What suits so many seconds of footage. A draft that keeps nearly all of it is no draft.
    public init(for footage: Double) { self.init(length: footage < 45 ? 15 : footage > 300 ? 60 : 30, feel: .lively) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(length: try c.decodeIfPresent(Double.self, forKey: .length), feel: (try? c.decodeIfPresent(Feel.self, forKey: .feel)) ?? .calm, view: (try? c.decodeIfPresent(View.self, forKey: .view)) ?? .wide,
                  who: try c.decodeIfPresent([Mention].self, forKey: .who) ?? [], animals: (try? c.decodeIfPresent([Animal.Kind].self, forKey: .animals)) ?? [], planet: try c.decodeIfPresent(Bool.self, forKey: .planet) ?? true,
                  swings: try c.decodeIfPresent(Bool.self, forKey: .swings) ?? true, music: try c.decodeIfPresent(Bool.self, forKey: .music) ?? true, round: try c.decodeIfPresent(Int.self, forKey: .round) ?? 0)
    }
}

extension Wishes {
    /// How each clip comes in after the one before. Two views of the same moment are joined by one real turn of the camera.
    /// Everywhere else a lively draft also dives and rolls now and then: the same trick every time is no trick.
    public func joins(_ clips: [Clip]) -> [Join] {
        guard swings else { return clips.map { _ in .cut } }
        if view == .wide { return clips.indices.map { i in i > 0 ? join(clips, i) : .swing } }
        let lively: [Join] = [.swing, .dive, .swing, .roll]
        var jumps = 0
        return clips.indices.map { i in
            // That of the first clip only counts once something is put in front of it.
            guard i > 0 else { return .swing }
            let (a, b) = (clips[i - 1], clips[i])
            if a.footage == b.footage, abs(b.start - a.end) < 0.1 { return .swing }
            jumps += 1
            return feel == .lively ? lively[(jumps - 1) % lively.count] : .swing
        }
    }

    /// From down on the ground into a flash, and from high above into a dive. In between, a plain cut on the beat is as good as
    /// anything.
    private func join(_ clips: [Clip], _ i: Int) -> Join {
        let (a, b) = (clips[i - 1], clips[i])
        switch a.take?.flight {
        case .land: return .flash
        case .rise: return .dive
        default: break
        }
        if a.footage == b.footage, abs(b.start - a.end) < 0.1 { return .swing }
        // The view swings round in the shot itself: that is enough of it.
        if b.take?.flight == .swing || a.take?.flight == .swing { return .cut }
        return i.isMultiple(of: 2) ? .swing : feel == .lively ? .flash : .cut
    }
}

/// What a shot looks at.
public enum Subject: Codable, Hashable, Sendable {
    case person(Mention)
    case pair(Mention, Mention)
    /// Animals, in about this direction.
    case animals(Animal.Kind, Double)
    /// The scenery, in this direction.
    case view(Double)
    case planet

    public var people: [Mention] {
        switch self {
        case .person(let a): [a]
        case .pair(let a, let b): [a, b]
        case .animals, .view, .planet: []
        }
    }

    public var animals: Animal.Kind? { if case .animals(let kind, _) = self { kind } else { nil } }
}

/// One shot: a stretch of footage, and what to look at meanwhile.
public struct Take: Codable, Hashable, Identifiable, Sendable {
    /// Why it is worth seeing.
    public enum Why: String, Codable, Sendable { case laughing, smiling, cheering, talking, together, near, animals, view }

    public var id: UUID
    public var footage: UUID
    public var start: Double
    public var end: Double
    public var subject: Subject
    public var size: Size
    public var why: Why
    public var score: Double
    public var fromPlanet: Bool
    public var toPlanet: Bool
    /// How the camera moves, and what that goes by. Without a flight, the keyframes are all there is.
    public var flight: Flight?
    public var course: Course?

    public init(id: UUID = UUID(), footage: UUID, start: Double, end: Double, subject: Subject, size: Size = .medium, why: Why = .near, score: Double = 0, fromPlanet: Bool = false, toPlanet: Bool = false, flight: Flight? = nil, course: Course? = nil) {
        (self.id, self.footage, self.start, self.end, self.subject, self.size, self.why, self.score, self.fromPlanet, self.toPlanet, self.flight, self.course) = (id, footage, start, end, subject, size, why, score, fromPlanet, toPlanet, flight, course)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), footage: try c.decode(UUID.self, forKey: .footage), start: try c.decode(Double.self, forKey: .start), end: try c.decode(Double.self, forKey: .end),
                  subject: try c.decode(Subject.self, forKey: .subject), size: try c.decode(Size.self, forKey: .size), why: try c.decode(Why.self, forKey: .why), score: try c.decode(Double.self, forKey: .score),
                  fromPlanet: try c.decodeIfPresent(Bool.self, forKey: .fromPlanet) ?? false, toPlanet: try c.decodeIfPresent(Bool.self, forKey: .toPlanet) ?? false,
                  flight: try? c.decodeIfPresent(Flight.self, forKey: .flight), course: try? c.decodeIfPresent(Course.self, forKey: .course))
    }

    public var length: Double { end - start }
}

/// Chooses the moments that are worth keeping, and decides for each what to look at and from how near.
public struct Director: Sendable {
    public let films: [Film]
    public let cast: Cast
    public let wishes: Wishes
    public let shape: Shape

    private static let step = 0.5
    /// Everybody who may get a shot of their own.
    private static let most = 6
    /// Degrees from chest to crown of someone very near.
    private static let near = 25.0

    /// Someone, or two people, or animals, or the scenery, all through one video.
    private struct Line {
        var film: Int, who: [Int]
        /// Which of the animals in that video.
        var herd: Int?
        /// How good a picture of them is, for every half-second. Zero when they aren't there.
        var values: [Double]
        var sums: [Double]
        /// Whether half the head of somebody else very near would be at the edge of that picture.
        var isCrowded: [Bool]

        init(film: Int, who: [Int], herd: Int? = nil, values: [Double], isCrowded: [Bool]) {
            (self.film, self.who, self.herd, self.values, self.isCrowded) = (film, who, herd, values, isCrowded)
            sums = values.reduce(into: [0]) { $0.append($0.last! + $1) }
        }
        var isScenery: Bool { who.isEmpty && herd == nil }
        func mean(_ r: Range<Int>) -> Double { (sums[r.upperBound] - sums[r.lowerBound]) / Double(r.count) }
        func presence(_ r: Range<Int>) -> Double { Double(values[r].count { $0 > 0 }) / Double(r.count) }
        /// What a shot of it is worth. The best half-second counts too: a laugh is short. Half a head spoils it quickly.
        func worth(_ r: Range<Int>) -> Double {
            (0.7 * mean(r) + 0.3 * values[r].max()!) * (1 - 0.7 * min(1, 2.5 * Double(isCrowded[r].count { $0 }) / Double(r.count)))
        }
    }
    private let lines: [Line]
    /// Whoever holds the camera in every video, unless you chose them yourself.
    private let holders: [Int?]
    /// Every person's sightings in every video.
    private let seen: [[Int: [(time: Double, seen: Seen, mention: Mention)]]]
    private let gaps: [Double]
    /// The looks around that say something about the scenery, for every video.
    private let scenery: [[Glance]]
    /// The animals in every video.
    private let herds: [[Herd]]
    /// Every stretch that could become a shot, the best first.
    private let windows: [Window]

    /// Where someone is, how big, and how good a picture of them would be.
    private struct Here { var spot: Spot, width: Double, height: Double, look: Double }

    public init(_ films: [Film], _ cast: Cast, _ wishes: Wishes, _ shape: Shape) {
        (self.films, self.cast, self.wishes, self.shape) = (films, cast, wishes, shape)
        let seen = films.map { f in
            var by: [Int: [(time: Double, seen: Seen, mention: Mention)]] = [:]
            for (k, g) in f.watched.glances.enumerated() { for (i, s) in g.people.enumerated() {
                let m = Mention(footage: f.footage.id, glance: k, index: i)
                if let p = cast.person(m) { by[p.id, default: []].append((g.time, s, m)) }
            } }
            return by
        }
        let gaps = films.map { f in
            let t = f.watched.glances.map(\.time), d = zip(t.dropFirst(), t).map(-).sorted()
            return d.isEmpty ? 2 : d[d.count / 2]
        }
        let scenery = films.map { f in
            let holder = f.watched.holder()
            return f.watched.glances.enumerated().map { k, g in
                // Towards whoever holds the camera there is mostly them to see, not the scenery.
                guard let i = holder[k] else { return g }
                var g = g
                g.vistas.removeAll { abs(($0.yaw - g.people[i].bust.spot.yaw).wrapped) < 60 }
                return g
            }.filter { !$0.vistas.isEmpty }
        }
        let herds = films.map { Array($0.watched.herds().prefix(3)) }
        (self.seen, self.gaps, self.scenery, self.herds) = (seen, gaps, scenery, herds)
        let whole = films.reduce(0) { $0 + $1.watched.duration }

        let chosen = Set(wishes.who.compactMap { cast.person($0)?.id })
        let holders = films.map { f in cast.people.first { $0.holds.contains(f.footage.id) && !chosen.contains($0.id) }?.id }
        self.holders = holders
        // Who each video is mostly about, besides whoever holds the camera. That counts there, even for someone who is in none of the others.
        let shares = zip(seen, holders).map { by, holder in
            let w = by.filter { $0.key != holder }.mapValues { $0.reduce(0) { $0 + $1.seen.weight } }, most = max(w.values.max() ?? 0, 1e-9)
            return w.mapValues { $0 / most }
        }
        func importance(_ p: Person, _ f: Int) -> Double {
            // Once you have said who it is about, the others only get a shot when there is nothing better to fill in with.
            chosen.isEmpty && wishes.animals.isEmpty ? min(1, 0.25 + 0.6 * max(p.weight, 0.5 * (shares[f][p.id] ?? 0)).squareRoot() + 0.25 * p.youth) : chosen.contains(p.id) ? 1 : 0.12
        }
        let main = cast.people.enumerated().filter { i, p in i < Self.most || chosen.contains(p.id) || holders.contains(p.id) || shares.contains { $0[p.id] ?? 0 > 0.35 } }.map(\.element)
        var lines: [Line] = []
        let reach = Framing.reach(shape)
        for (f, film) in films.enumerated() {
            let w = film.watched, n = max(1, Int((w.duration / Self.step).rounded(.up))), hear = w.heard
            func time(_ i: Int) -> Double { (Double(i) + 0.5) * Self.step }
            // What the moment itself is worth, whoever is in the picture.
            let calm = (0..<n).map { w.calm(from: Double($0) * Self.step, to: Double($0 + 1) * Self.step) * (w.glance(before: time($0)).map { w.glances[$0].light } ?? 0.5 < 0.05 ? 0.2 : 1) }
            /// The system's ear is never quite silent, and wavers a little from one time to the next. Nothing that faint decides anything.
            func sure(_ row: [Double], _ i: Int) -> Double { max(0, Heard.at(row, time(i), Heard.step) - 0.1) / 0.9 }
            let joy = (0..<n).map { 1 + 0.8 * sure(hear.laughs, $0) + 0.4 * sure(hear.cheers, $0) + 0.35 * sure(hear.voices, $0) }
            var here: [Int: [Here?]] = [:]
            for p in main {
                guard let s = seen[f][p.id] else { continue }
                here[p.id] = (0..<n).map { i in Self.state(s, at: time(i), gap: gaps[f]).map { let b = $0.bust; return Here(spot: b.spot, width: b.width, height: b.height, look: Self.look($0, holds: holders[f] == p.id)) } }
            }
            /// Very near, there is no overlooking half a head at the edge of the picture.
            let near = here.sorted { $0.key < $1.key }.filter { $0.value.contains { $0?.height ?? 0 > Self.near } }
            func crowded(_ who: Int...) -> [Bool] {
                // From far out nobody is cut in half.
                if wishes.view == .wide { return [Bool](repeating: false, count: n) }
                let others = near.filter { !who.contains($0.key) }.map(\.value), own = who.compactMap { here[$0] }
                return (0..<n).map { i in others.contains { v in
                    guard let o = v[i], o.height > Self.near else { return false }
                    let head = Framing.head(of: (o.spot, o.width, o.height))
                    return own.contains { $0[i].map { !Framing.isClear(($0.spot, $0.width, $0.height), of: head, reach) } ?? false }
                } }
            }
            for p in main {
                guard let v = here[p.id] else { continue }
                lines.append(Line(film: f, who: [p.id], values: (0..<n).map { (v[$0]?.look ?? 0) * importance(p, f) * joy[$0] * calm[$0] }, isCrowded: crowded(p.id)))
            }
            // Two people who fit into one picture together. In long footage it is enough to check that every two seconds.
            let each = whole > 240 ? 4 : 1
            for (a, p) in main.enumerated() { for q in main.dropFirst(a + 1) {
                guard let x = here[p.id], let y = here[q.id] else { continue }
                var fit: (at: Int, room: Double?)?
                let v = (0..<n).map { i -> Double in
                    guard let u = x[i], let o = y[i], u.look > 0.2, o.look > 0.2 else { return 0 }
                    if fit.map({ i - $0.at >= each }) ?? true { fit = (i, Framing.room(for: [(u.spot, u.width, u.height), (o.spot, o.width, o.height)], shape)) }
                    guard let room = fit!.room else { return 0 }
                    return (0.75 * max(u.look, o.look) + 0.6 * min(u.look, o.look)) * max(importance(p, f), importance(q, f)) * joy[i] * calm[i] * (1 - 0.35 * ((room - 95) / 43).clamped(0...1))
                }
                if v.contains(where: { $0 > 0 }) { lines.append(Line(film: f, who: [p.id, q.id], values: v, isCrowded: crowded(p.id, q.id))) }
            } }
            for (h, herd) in herds[f].enumerated() {
                // Somebody who films animals wants to see them, but once you have said who it is about, it is about those.
                let much = wishes.animals.contains(herd.kind) ? 1.2 : chosen.isEmpty && wishes.animals.isEmpty ? 1 : 0.4
                lines.append(Line(film: f, who: [], herd: h, values: (0..<n).map { i in (herd.state(at: time(i)).map(Self.look) ?? 0) * much * calm[i] }, isCrowded: [Bool](repeating: false, count: n)))
            }
            let views = scenery[f]
            if !views.isEmpty {
                var k = 0
                lines.append(Line(film: f, who: [], values: (0..<n).map { i in
                    while k + 1 < views.count, abs(views[k + 1].time - time(i)) < abs(views[k].time - time(i)) { k += 1 }
                    let g = views[k], best = g.vistas.map(\.beauty).max()!
                    return 0.02 + 0.42 * ((best + 0.25) / 0.75).clamped(0...1) * (0.4 + 0.6 * g.outdoors) * calm[i] * (chosen.isEmpty && wishes.animals.isEmpty ? 1 : 0.5)
                }, isCrowded: [Bool](repeating: false, count: n)))
            }
        }
        self.lines = lines
        windows = Self.windows(films, lines, scenery, wishes, whole) { line, t in
            if let h = line.herd { return herds[line.film][h].state(at: t)?.spot.direction ?? .zero }
            return line.who.reduce(Vec3.zero) { $0 + (Self.state(seen[line.film][$1]!, at: t, gap: gaps[line.film])?.bust.spot.direction ?? .zero) }
        }
    }

    /// Someone between two looks around, or just before or after one.
    private static func state(_ s: [(time: Double, seen: Seen, mention: Mention)], at t: Double, gap: Double) -> Seen? {
        let i = s.first(from: t) { $0.time }, a = i > 0 ? s[i - 1] : nil, b = i < s.count ? s[i] : nil
        if let a, let b, b.time - a.time < gap * 2.6 {
            let f = (t - a.time) / max(b.time - a.time, 1e-6)
            var m = f < 0.5 ? a.seen : b.seen
            func mix(_ x: Spot, _ y: Spot) -> Spot { Spot(x.direction * (1 - f) + y.direction * f) }
            m.spot = mix(a.seen.spot, b.seen.spot)
            m.width = a.seen.width * (1 - f) + b.seen.width * f
            m.height = a.seen.height * (1 - f) + b.seen.height * f
            if var x = a.seen.face, let y = b.seen.face {
                x.spot = mix(x.spot, y.spot)
                x.size = x.size * (1 - f) + y.size * f
                x.turned = x.turned * (1 - f) + y.turned * f
                x.quality = x.quality * (1 - f) + y.quality * f
                x.smiles = m.face?.smiles ?? false
                m.face = x
            }
            return m
        }
        return [a, b].compactMap { $0 }.filter { abs($0.time - t) < gap * 0.75 }.min { abs($0.time - t) < abs($1.time - t) }?.seen
    }

    /// How good a picture of someone would be: near, in good light, facing the camera, and best of all smiling.
    /// - Parameter holds: they hold the camera. Being near is no merit then: nobody else ever gets that close.
    static func look(_ s: Seen, holds: Bool = false) -> Double {
        let pleasing = 0.45 + 0.6 * (((s.beauty ?? -0.1) + 0.6) / 1.1).clamped(0...1)
        return max(0.01, (pow(holds ? min(s.nearness, 0.4) : s.nearness, 0.6) * (0.35 + 0.65 * s.facing) + (s.face?.smiles == true ? 0.3 : 0)) * pleasing)
    }

    /// The same for animals. They look the part whatever they are doing, so it is mostly a matter of being there for sure.
    static func look(_ a: Animal) -> Double { 0.35 + 0.25 * ((a.sure - 0.5) / 0.4).clamped(0...1) + 0.2 * ((a.beauty + 0.1) / 0.6).clamped(0...1) }

    // MARK: Choosing

    private struct Window {
        var line: Int, range: Range<Int>, score: Double
        /// Which way it looks, more or less.
        var way: Vec3
        var seconds: Double { Double(range.count) * Director.step }
    }

    private static func lengths(_ wishes: Wishes, _ whole: Double) -> [Double] {
        // A flight takes a while. Three and a half seconds are two bars of most songs.
        let all = wishes.view == .wide ? wishes.feel == .calm ? [4, 5.5, 7.5] : [3, 3.5, 4.5] : wishes.feel == .calm ? [3.5, 5, 7] : [2, 3, 4]
        // With hardly more footage than wished for, more angles make up for fewer moments.
        return whole < 1.6 * (wishes.length ?? 0) ? Array(all.prefix(2)) : all
    }
    private var lengths: [Double] { Self.lengths(wishes, films.reduce(0) { $0 + $1.watched.duration }) }

    /// Shots shorter than this leave no time for coming down from the planet, or for going back up.
    private var first: Double { wishes.view == .wide ? 3.8 : 4.2 }
    private var last: Double { wishes.view == .wide ? 3.5 : 4.6 }

    /// How long all shots together may be when they are picked. The first and the last one get longer after that.
    private var goal: Double? {
        guard let length = wishes.length, wishes.planet else { return wishes.length }
        return max(0.6 * length, length - max(0, first - lengths[1]) - max(0, last - lengths[1]))
    }

    private static func windows(_ films: [Film], _ lines: [Line], _ scenery: [[Glance]], _ wishes: Wishes, _ whole: Double, _ direction: (Line, Double) -> Vec3) -> [Window] {
        var out: [Window] = []
        // The more footage there is, the less it matters where exactly a shot begins.
        let lengths = lengths(wishes, whole), each = whole > 900 ? 4 : whole > 240 ? 2 : 1
        for (l, line) in lines.enumerated() {
            let w = films[line.film].watched, n = line.values.count
            for length in lengths {
                let k = min(n, Int((length / step).rounded()))
                guard Double(k) * step >= min(lengths[0], w.duration * 0.9) - 0.01 else { continue }
                for i in stride(from: 0, through: n - k, by: each) {
                    let r = i..<(i + k), from = Double(i) * step, to = from + Double(k) * step
                    guard line.presence(r) > 0.8, w.calm(from: from, to: to) > 0.3 else { continue }
                    let v = line.worth(r), mid = (from + to) / 2
                    let way = line.isScenery ? Spot(yaw: bestView(scenery[line.film], from, to, besides: nil), pitch: 0).direction : direction(line, mid)
                    out.append(Window(line: l, range: r, score: v * (length == lengths[1] ? 1 : 0.95) * chance(wishes.round, l, i), way: simd_length(way) > 1e-6 ? simd_normalize(way) : way))
                }
            }
        }
        return out.sorted { ($0.score, $1.line, $1.range.lowerBound) > ($1.score, $0.line, $0.range.lowerBound) }
    }

    /// Another round means other luck, but always the same for the same round.
    private static func chance(_ round: Int, _ line: Int, _ i: Int) -> Double {
        guard round > 0 else { return 1 }
        var h = UInt64(truncatingIfNeeded: round &* 7_919 &+ line &* 104_729 &+ (i / 6) &* 1_299_709) &* 0x9E37_79B9_7F4A_7C15
        h ^= h >> 29
        h = h &* 0xBF58_476D_1CE4_E5B9
        return 0.72 + 0.28 * Double(h >> 40) / Double(1 << 24)
    }

    /// Nobody but whoever holds the camera.
    private func isSelfie(_ w: Window) -> Bool { selfie(w) == 1 }
    /// How much of a shot is about whoever holds the camera: half of it when they are in it with somebody.
    private func selfie(_ w: Window) -> Double { let l = lines[w.line]; return holders[l.film].map(l.who.contains) == true ? 1 / Double(l.who.count) : 0 }

    private func kind(_ l: Line) -> Animal.Kind? { l.herd.map { herds[l.film][$0].kind } }
    private func isWild(_ w: Window) -> Bool { lines[w.line].herd != nil }

    /// How much two shots would look like each other, from 0 to 1.
    private func alike(_ a: Window, _ b: Window) -> Double {
        let (x, y) = (lines[a.line], lines[b.line])
        /// Less than 35 degrees apart.
        var sameWay: Bool { x.film == y.film && simd_dot(a.way, b.way) > 0.819 }
        if let p = kind(x), let q = kind(y) { return p == q ? sameWay ? 1 : 0.7 : 0.3 }
        if kind(x) != kind(y) { return sameWay ? 0.5 : 0 }
        if x.who == y.who { return x.who.isEmpty && !sameWay ? 0.4 : 1 }
        return x.who.contains { y.who.contains($0) } ? 0.8 : sameWay ? 0.6 : 0
    }

    /// Picks the best moments one after the other, each time asking what is best next to those already there.
    private func pick() -> [Window] {
        guard let top = windows.first?.score else { return [] }
        let floor = max(0.05, top * (wishes.length == nil ? 0.4 : 0.22)), goal = goal ?? .infinity, filmShare = goal.isFinite ? goal / Double(films.count) : 40, short = lengths[0]
        /// What the shots picked so far leave of it, and how much it is like all of them together.
        var left = windows.prefix { $0.score > floor }.map { (window: $0, keeps: 1.0, alike: 0.0) }
        // You took every video for a reason: one with nothing that good still gets its best moment in, long or short.
        let good = Set(left.map { lines[$0.window.line].film })
        var tried: Set<[Int]> = []
        for w in windows.dropFirst(left.count) where w.score > 0.015 && !good.contains(lines[w.line].film) && tried.insert([lines[w.line].film, w.range.count]).inserted { left.append((w, 1, 0)) }
        /// Videos that a place is kept for, as long as there is one for each.
        var waiting = Double(films.count) * short <= goal + short * 0.25 ? Set(left.map { lines[$0.window.line].film }) : []
        var out: [Window] = [], total = 0.0, seconds = [Double](repeating: 0, count: films.count), selfies = 0.0, wild = 0.0
        while total < goal - short * 0.5 || !waiting.isEmpty, !left.isEmpty {
            /// How much we want it, what it is worth by itself, and which one it is.
            var best: (Double, Double, Int)?
            for (i, c) in left.enumerated() {
                let w = c.window, film = lines[w.line].film
                // They are sorted, and nothing makes a moment more than a third better.
                if let best, w.score * 1.35 <= best.0 { break }
                let others = waiting.count - (waiting.contains(film) ? 1 : 0)
                if !waiting.isEmpty, total + w.seconds + Double(others) * short > goal + short * 0.5 { continue }
                let mine = seconds[film]
                var v = w.score * c.keeps * (mine > 0 ? 1 / (1 + 0.5 * max(0, mine / filmShare - 1)) : out.isEmpty ? 1 : 1.35)
                // Too much of the same gets boring, even when each time is good.
                if out.count > 1 { v *= 1 - 0.4 * c.alike / Double(out.count) }
                if total + w.seconds > goal * 1.12 { v *= 0.6 }
                // Whoever holds the camera is there all the time. Anything else goes first, but when there is nothing else they will do.
                // Animals are a treat, not a diet.
                let wish = v * (1 - 0.7 * selfie(w) * (selfies + 0.5) / (Double(out.count) + 0.5)) * (isWild(w) && wishes.animals.isEmpty ? 1 - 0.6 * wild / Double(out.count + 1) : 1)
                if wish > best?.0 ?? 0 { best = (wish, v, i) }
            }
            guard let best, best.1 > floor * 0.6 || left[best.2].window.score <= floor else { break }
            let o = left[best.2].window, film = lines[o.line].film
            out.append(o)
            selfies += selfie(o)
            wild += isWild(o) ? 1 : 0
            total += o.seconds
            seconds[film] += o.seconds
            waiting.remove(film)
            left.removeAll { lines[$0.window.line].film == film && ($0.window.range.overlaps(o.range) || $0.window.score <= floor) }
            for i in left.indices {
                let w = left[i].window, like = alike(o, w)
                left[i].alike += like
                guard lines[w.line].film == film else { continue }
                let gap = Double(max(o.range.lowerBound - w.range.upperBound, w.range.lowerBound - o.range.upperBound)) * Self.step
                // Right after each other works from another angle; the same angle again is just a longer shot.
                left[i].keeps *= (gap < 1 ? 0.97 : gap < 5 ? 0.85 : gap < 15 ? 0.93 : 1) * (1 - (gap < 5 ? 0.3 : gap < 15 ? 0.2 : 0.1) * like)
            }
        }
        out.sort { (lines[$0.line].film, $0.range.lowerBound) < (lines[$1.line].film, $1.range.lowerBound) }
        breakUp(&out)
        feature(&out)
        return out
    }

    /// Whoever went to see the birds wants the birds in the video. One shot is about them whenever there are any, but not the first
    /// one, which comes down from the planet: that is for the people who were there. For the same reason animals don't take over the
    /// rest, unless you ask for that.
    private func feature(_ shots: inout [Window]) {
        guard shots.count > 1, wishes.who.isEmpty || !wishes.animals.isEmpty, windows.contains(where: isWild) else { return }
        if isWild(shots[0]), wishes.animals.isEmpty {
            let was = shots[0], f = lines[was.line].film
            let people = lines.indices.filter { lines[$0].film == f && !lines[$0].who.isEmpty && lines[$0].presence(was.range) > 0.8 }.map { Window(line: $0, range: was.range, score: lines[$0].worth(was.range), way: was.way) }
            if let best = people.filter({ !isSelfie($0) }).max(by: { $0.score < $1.score }), best.score > 0.2 * was.score { shots[0] = best }
        }
        /// The best shot of another sort for this place, between its neighbours from the same video.
        func other(_ i: Int, _ isRight: (Window) -> Bool) -> Window? {
            let f = lines[shots[i].line].film, least = min(shots[i].range.count, lengths.count)
            let from = lines[shots[i - 1].line].film == f ? shots[i - 1].range.upperBound : 0, to = i + 1 < shots.count && lines[shots[i + 1].line].film == f ? shots[i + 1].range.lowerBound : .max
            return windows.first { isRight($0) && lines[$0.line].film == f && $0.range.lowerBound >= from && $0.range.upperBound <= to && $0.range.count >= least }
        }
        let many = shots.dropFirst().count(where: isWild)
        if many > 0 {
            guard wishes.animals.isEmpty else { return }
            for _ in 0..<max(0, min(many - 1, shots.count(where: isWild) - max(1, shots.count / 2))) {
                let people = shots.indices.dropFirst().filter { isWild(shots[$0]) }.compactMap { i in other(i) { !lines[$0.line].who.isEmpty && !isSelfie($0) }.map { (at: i, shot: $0, loss: shots[i].score - $0.score) } }
                guard let best = people.filter({ $0.shot.score > 0.25 * shots[$0.at].score }).min(by: { $0.loss < $1.loss }) else { return }
                shots[best.at] = best.shot
            }
            return
        }
        var best: (gain: Double, at: Int, shot: Window)?
        for i in shots.indices.dropFirst() {
            let old = shots[i]
            guard let new = other(i, isWild) else { continue }
            // What is lost counts less when there is more of it: another view, another selfie, somebody who is in it anyway.
            let isSpare = lines[old.line].isScenery || isSelfie(old) || shots.indices.contains { $0 != i && !Set(lines[shots[$0].line].who).isDisjoint(with: lines[old.line].who) }
            let gain = new.score - (isSpare ? 0.4 : 0.8) * old.score - (i == shots.count - 1 ? 0.05 : 0)
            // A good laugh is worth more than any bird.
            if gain > best?.gain ?? -0.6 { best = (gain, i, new) }
        }
        if let best { shots[best.at] = best.shot }
    }

    /// Two selfies in a row are one too many, and so is one at the very start, when there is anything else to see meanwhile.
    private func breakUp(_ shots: inout [Window]) {
        for i in shots.indices where isSelfie(shots[i]) && (i == 0 ? shots.count > 1 : isSelfie(shots[i - 1])) {
            var best: (worth: Double, at: Int, shot: Window)?
            for k in i == 0 ? [0] : [i - 1, i] {
                let w = shots[k], beside = [k - 1, k + 1].filter(shots.indices.contains).map { lines[shots[$0].line].who }
                /// How it compares to the selfie. Someone who is in the next shot, or was in the last, is not much of a change. Nor is a second view.
                func consider(_ other: Window) {
                    let who = lines[other.line].who, fresh = who.isEmpty ? (shots.contains { lines[$0.line].who.isEmpty && isWild($0) == isWild(other) } ? 0.7 : 1) : beside.contains(who) ? 0.5 : beside.joined().contains(where: who.contains) ? 0.75 : 1
                    let worth = other.score / w.score * fresh
                    if !isSelfie(other), worth > max(best?.worth ?? 0, 0.35) { best = (worth, k, other) }
                }
                // The first shot may also be of another moment before the second one.
                if i == 0 { for o in windows where lines[o.line].film == lines[w.line].film && o.range.count >= w.range.count && (lines[shots[1].line].film > lines[w.line].film || o.range.upperBound <= shots[1].range.lowerBound) { consider(o) } }
                for l in lines.indices where lines[l].film == lines[w.line].film && lines[l].presence(w.range) > 0.8 {
                    let other = Window(line: l, range: w.range, score: lines[l].worth(w.range), way: w.way)
                    consider(other)
                }
            }
            if let best { shots[best.at] = best.shot }
        }
    }

    // MARK: Making shots of them

    private func mention(_ person: Int, _ film: Int, _ from: Double, _ to: Double) -> Mention {
        let s = seen[film][person]!, mid = (from + to) / 2
        return s.min { abs($0.time - mid) < abs($1.time - mid) }!.mention
    }

    private func why(_ line: Line, _ from: Double, _ to: Double) -> Take.Why {
        let w = films[line.film].watched, h = w.heard
        if line.herd != nil { return .animals }
        if line.who.isEmpty { return .view }
        if Heard.most(h.laughs, from, to, Heard.step) > 0.35 { return .laughing }
        if line.who.contains(where: { p in seen[line.film][p]!.contains { $0.time >= from - 0.3 && $0.time <= to + 0.3 && $0.seen.face?.smiles == true } }) { return .smiling }
        if Heard.most(h.cheers, from, to, Heard.step) > 0.4 { return .cheering }
        let part = stride(from: from, to: to, by: Heard.step).map { Heard.at(h.voices, $0, Heard.step) }
        if part.count(where: { $0 > 0.4 }) * 3 > part.count { return .talking }
        return line.who.count > 1 ? .together : .near
    }

    private func subject(_ line: Line, _ from: Double, _ to: Double) -> Subject {
        if let h = line.herd { let herd = herds[line.film][h]; return .animals(herd.kind, (herd.state(at: (from + to) / 2) ?? herd.nearest(to: (from + to) / 2)).spot.yaw) }
        let m = line.who.map { mention($0, line.film, from, to) }
        if m.count == 2 { return .pair(m[0], m[1]) }
        if m.count == 1 { return .person(m[0]) }
        return .view(bestView(line.film, from, to, besides: nil))
    }

    private func bestView(_ film: Int, _ from: Double, _ to: Double, besides: Double?) -> Double { Self.bestView(scenery[film], from, to, besides: besides) }

    private static func bestView(_ all: [Glance], _ from: Double, _ to: Double, besides: Double?) -> Double {
        views(all, from, to).first { v in besides.map { abs((v - $0).wrapped) > 45 } ?? true } ?? 0
    }

    /// Every direction that something was seen in around that time, the most beautiful first.
    private static func views(_ views: [Glance], _ from: Double, _ to: Double) -> [Double] {
        guard !views.isEmpty else { return [] }
        let a = views.first(from: from - 2) { $0.time }, b = views.first(from: to + 2) { $0.time }, mid = (from + to) / 2
        let near = a < b ? views[a..<b] : views[(a > 0 && (a == views.count || mid - views[a - 1].time < views[a].time - mid) ? a - 1 : a)...].prefix(1)
        var sums: [Double: Double] = [:]
        for v in near.flatMap(\.vistas) { sums[v.yaw, default: 0] += v.beauty }
        return sums.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    /// The first draft: the shots in the order of the videos, and those of each video in the order they happened.
    /// - Parameters:
    ///   - music: the song that the cuts are to fall on.
    ///   - landing: how long the view takes to come down from the planet in the video that the song is under now.
    public func draft(to music: Music? = nil, landing: Double = 0) -> [Take] {
        var picked = pick(), out = takes(picked, music, landing)
        // Coming down, going up and waiting for the beat all make shots longer. When that gets too much, one shot less is nearer
        // to what was asked for.
        if let asked = wishes.length {
            func over(_ t: [Take]) -> Double { t.reduce(0) { $0 + $1.length } - asked }
            while over(out) > max(1, 0.06 * asked), var fewer = without(picked) {
                breakUp(&fewer)
                feature(&fewer)
                let next = takes(fewer, music, landing)
                guard abs(over(next)) < over(out) - 0.5 else { break }
                (picked, out) = (fewer, next)
            }
        }
        if wishes.view == .wide { plan(&out) } else { compose(&out) }
        return out
    }

    /// The same shots without the least good one. Every video keeps one, and the only one with animals stays as well.
    private func without(_ shots: [Window]) -> [Window]? {
        let isRare = shots.count(where: isWild) == 1
        let spare = shots.indices.filter { i in shots.count { lines[$0.line].film == lines[shots[i].line].film } > 1 && !(isRare && isWild(shots[i])) }
        guard shots.count > 2, let i = spare.min(by: { shots[$0].score < shots[$1].score }) else { return nil }
        var out = shots
        out.remove(at: i)
        return out
    }

    /// Makes shots of these moments, each as long as it is going to be.
    private func takes(_ picked: [Window], _ music: Music?, _ landing: Double) -> [Take] {
        var out: [Take] = picked.map { w in
            let line = lines[w.line], film = films[line.film], from = Double(w.range.lowerBound) * Self.step, to = min(Double(w.range.upperBound) * Self.step, film.watched.duration)
            return Take(footage: film.footage.id, start: from, end: to, subject: subject(line, from, to), why: why(line, from, to), score: w.score)
        }
        makeRoom(&out)
        stretch(&out, picked)
        cut(&out)
        if var music, music.isLeading, let first = out.first {
            // What the song does when the view comes down, it does in the new one as well.
            music.from += landing - (!comesDown(first) ? 0 : wishes.view == .wide ? Flight.drop(on: music.song) : Framing.landing)
            keepTime(&out, music)
        }
        return out
    }

    /// Whether there is time for coming down from the planet first.
    private func comesDown(_ first: Take) -> Bool { wishes.planet && first.length > (wishes.view == .wide ? Flight.land.shortest : 2.9) }

    /// Lets every shot last until a good moment to cut: where a bar of the song begins, or at least a beat.
    private func keepTime(_ takes: inout [Take], _ music: Music) {
        let isDown = comesDown(takes[0]), n = takes.count, isWide = wishes.view == .wide, short = 0.6 * lengths[0], ground = isWide ? Flight.drop(on: music.song) + 1.4 : max(3.1, Framing.landing + short), whole = takes.reduce(0) { $0 + $1.length }
        let shots = takes.indices.map { i -> Rhythm.Shot in
            let t = takes[i], f = films.first { $0.footage.id == t.footage }!.footage
            // On the ground there has to be something to see, and before it goes up again as well.
            return Rhythm.Shot(footage: t.footage, start: t.start, end: t.end, whole: f.duration, frame: f.frame, shortest: i == 0 && isDown ? ground : i == n - 1 && n > 2 && wishes.planet ? isWide ? 2.6 : 3.5 : short)
        }
        var rate = films.first { $0.footage.id == takes[0].footage }!.footage.frameRate
        while rate > 61 { rate /= 2 }
        guard let new = Rhythm.fit(shots, to: music.marks(whole, beyond: 20), frame: 1 / rate, isFree: true) else { return }
        for i in takes.indices { (takes[i].start, takes[i].end) = (new[i].start, new[i].end) }
    }

    /// Lets shots run on into good seconds that nobody picked, as long as there is less than was wished for.
    private func stretch(_ takes: inout [Take], _ picked: [Window]) {
        guard let goal = wishes.length else { return }
        var missing = goal - takes.reduce(0) { $0 + $1.length }
        let longest = lengths[lengths.count - 1] * 1.3
        for i in takes.indices.filter({ !isSelfie(picked[$0]) }) + takes.indices.filter({ isSelfie(picked[$0]) }) where missing > 0.5 {
            let line = lines[picked[i].line], film = films[line.film], good = 0.35 * line.mean(picked[i].range)
            func isGood(_ t: Double) -> Bool {
                let k = Int(t / Self.step)
                return line.values.indices.contains(k) && line.values[k] > good && !line.isCrowded[k] && film.watched.calm(from: t - 0.25, to: t + 0.25) > 0.5
            }
            let floor = i > 0 && takes[i - 1].footage == takes[i].footage ? takes[i - 1].end : 0, roof = i + 1 < takes.count && takes[i + 1].footage == takes[i].footage ? takes[i + 1].start : film.watched.duration
            while missing > 0.5, takes[i].length < longest, takes[i].start - Self.step >= floor, isGood(takes[i].start - Self.step / 2) { takes[i].start -= Self.step; missing -= Self.step }
            while missing > 0.5, takes[i].length < longest, takes[i].end + Self.step <= roof, isGood(takes[i].end + Self.step / 2) { takes[i].end += Self.step; missing -= Self.step }
        }
    }

    /// Coming down from the planet and going back up take two seconds each. Those are added to the shot, not taken from it,
    /// if there is any footage before it or after it: from up there nothing has to be going on.
    private func makeRoom(_ takes: inout [Take]) {
        guard wishes.planet, let first = takes.first, let last = takes.last else { return }
        func free(_ i: Int) -> (before: Double, after: Double) {
            let t = takes[i], whole = films.first { $0.footage.id == t.footage }!.watched.duration
            return (t.start - (i > 0 && takes[i - 1].footage == t.footage ? takes[i - 1].end : 0), (i + 1 < takes.count && takes[i + 1].footage == t.footage ? takes[i + 1].start : whole) - t.end)
        }
        let early = min(max(0, self.first - first.length), free(0).before)
        takes[0].start -= early
        takes[0].end += min(max(0, self.first - 0.4 - takes[0].length), free(0).after)
        guard takes.count > 1 else { return }
        let i = takes.count - 1, late = min(max(0, self.last - last.length), free(i).after)
        takes[i].end += late
        takes[i].start -= min(max(0, self.last - 0.6 - takes[i].length), free(i).before)
    }

    /// Moves the cuts to where nobody is in the middle of a word, and closes gaps too short to notice.
    private func cut(_ takes: inout [Take]) {
        for i in takes.indices {
            let f = films.first { $0.footage.id == takes[i].footage }!, h = f.watched.heard, frame = f.footage
            let next = i + 1 < takes.count && takes[i + 1].footage == takes[i].footage ? takes[i + 1].start : nil, before = i > 0 && takes[i - 1].footage == takes[i].footage ? takes[i - 1].end : nil
            if before != takes[i].start {
                takes[i].start = frame.snap(max(before ?? 0, h.pause(near: takes[i].start, within: -0.7...0.4)))
            }
            if let next, next - takes[i].end < 1.05 {
                let at = frame.snap(h.pause(near: (next + takes[i].end) / 2, within: -0.5...0.5))
                takes[i].end = at
                takes[i + 1].start = at
            } else {
                takes[i].end = frame.snap(min(next ?? f.footage.duration, f.footage.duration, h.pause(near: takes[i].end, within: -0.4...0.9)))
            }
        }
        takes.removeAll { $0.length < 0.8 }
    }

    /// Decides from how near to look, so that no two shots in a row of the same person look alike.
    private func compose(_ takes: inout [Take]) {
        for i in takes.indices {
            let t = takes[i]
            guard !t.subject.people.isEmpty || t.subject.animals != nil else {
                takes[i].size = .wide
                // Twice the same view in a row is a jump, not a cut.
                if i > 0, case .view(let now) = t.subject, case .view(let before) = takes[i - 1].subject, t.footage == takes[i - 1].footage, abs((now - before).wrapped) < 45, let f = film(t.footage) {
                    takes[i].subject = .view(bestView(f, t.start, t.end, besides: before))
                }
                continue
            }
            var order: [Size] = switch t.why {
            case .laughing, .smiling: [.close, .medium, .wide]
            case .talking: [.medium, .close, .wide]
            default: [.medium, .wide, .close]
            }
            // An arm's length away is close enough as it is.
            if isHolder(t) { order = t.why == .laughing ? [.medium, .wide, .close] : [.wide, .medium, .close] }
            if i == 0 || t.subject.people.count > 1 { order = [.wide, .medium, .close] }
            if i > 0, i == takes.count - 1, takes.count > 3 { order = [.wide, .medium, .close] }
            let fovs = order.map { fov(t, $0) }
            let before = i > 0 && !Set(ids(takes[i - 1])).isDisjoint(with: ids(t)) ? fov(takes[i - 1], takes[i - 1].size) : nil
            let pick = before.flatMap { b in fovs.firstIndex { abs(log($0 / b)) > 0.17 } } ?? 0
            takes[i].size = order[pick]
        }
        guard wishes.planet, let first = takes.first else { return }
        takes[0].fromPlanet = comesDown(first)
        // What it goes up from has to be seen first.
        if takes.count > 2 { takes[takes.count - 1].toPlanet = takes[takes.count - 1].length > 3.4 }
    }

    // MARK: Seeing all of it

    /// Decides how the camera moves in every shot, never twice in a row in the same way.
    private func plan(_ takes: inout [Take]) {
        let n = takes.count
        // The first and the last one are what people remember. What those take, the others do without.
        for i in takes.indices.sorted(by: { ($0 == 0 ? 0 : $0 == n - 1 ? 1 : 2, $0) < ($1 == 0 ? 0 : $1 == n - 1 ? 1 : 2, $1) }) {
            // Next to a shot of the birds, no other one has to begin with them.
            let isKnown = [i - 1, i + 1].contains { takes.indices.contains($0) && takes[$0].footage == takes[i].footage && takes[$0].subject.animals != nil }
            fly(&takes[i], i, takes.map(\.flight), of: n, knowsAnimals: isKnown)
        }
    }

    /// - Parameters:
    ///   - flights: those of all shots, as far as they are decided.
    ///   - knowsAnimals: they have just been shown.
    private func fly(_ take: inout Take, _ number: Int, _ flights: [Flight?], of count: Int = 1, knowsAnimals: Bool = false) {
        let t = take, all = Flight.allCases.compactMap { f in worth(f, t, number, flights, count).map { (flight: f, worth: $0) } }.sorted { $0.worth > $1.worth }
        for a in all { if let new = flown(t, a.flight, number, knowsAnimals: knowsAnimals) { take = new; return } }
    }

    /// A shot at another place in the video, seen in the way that suits it best there. Going near isn't one of them: for that,
    /// somebody has to look at the footage once more.
    /// - Parameter flights: those of all shots. The one of this shot doesn't count.
    public func flown(_ take: Take, at number: Int, among flights: [Flight?]) -> Take? {
        let ways = Flight.allCases.filter { $0 != .near || take.subject.animals != nil }.compactMap { f in worth(f, take, number, flights, flights.count).map { (flight: f, worth: $0) } }.sorted { $0.worth > $1.worth }
        return ways.lazy.compactMap { flown(take, $0.flight, number) }.first
    }

    /// The same shot, seen in this way. Nil when there is nothing for that.
    public func flown(_ take: Take, _ flight: Flight, _ number: Int = 0, knowsAnimals: Bool = false) -> Take? {
        guard let c = course(take, flight, number, knowsAnimals) else { return nil }
        var t = take
        (t.flight, t.course, t.size, t.fromPlanet, t.toPlanet) = (flight, c, flight == .near ? .medium : .wide, false, false)
        return t
    }

    /// The ways the camera could move in a shot.
    public func flights(for take: Take, from: Double, to: Double, isFirst: Bool) -> [Flight] {
        guard take.subject != .planet else { return [] }
        var t = take
        (t.start, t.end) = (from, to)
        return Flight.allCases.filter { ($0 != .land || isFirst) && t.length >= 0.8 * $0.shortest && flown(t, $0) != nil }
    }

    private func isHolder(_ t: Take) -> Bool { t.subject.people.count == 1 && film(t.footage).map { holders[$0] == ids(t).first } ?? false }

    /// How well a way of flying suits a shot. Nil when it can't be.
    private func worth(_ flight: Flight, _ t: Take, _ number: Int, _ flights: [Flight?], _ count: Int) -> Double? {
        let isPlanet = flight == .land || flight == .rise, hasPeople = !t.subject.people.isEmpty, isWild = t.subject.animals != nil, isLast = number > 1 && number == count - 1
        guard t.subject != .planet, wishes.planet || !isPlanet, t.length >= flight.shortest - 0.05 || flight == .drift else { return nil }
        let around = film(t.footage).map { f in films[f].watched.glances.filter { $0.time > t.start - 2 && $0.time < t.end + 2 } } ?? []
        /// Somebody stands right next to the camera.
        let isMet = around.count { $0.people.contains { $0.span > 26 } } * 2 > around.count
        var v: Double
        switch flight {
        // Nothing else begins a video like this, and it can't come in the middle of one.
        case .land: return number == 0 && count > 1 ? 10 : nil
        case .rise:
            guard flights.count(where: { $0 == .rise }) <= count / 6 else { return nil }
            v = (hasPeople || isWild || isMet ? 0.85 : 0.5) + (isLast ? 0.7 : 0)
        case .swing: v = isWild ? 1.05 : 0.95
        case .near:
            // An arm's length away is near enough as it is.
            guard hasPeople && !isHolder(t) || isWild else { return nil }
            v = switch t.why { case .animals: 1.2; case .laughing, .smiling: 1.1; case .talking, .cheering: 0.9; default: 0.75 }
        case .drift: v = hasPeople || isWild ? 0.65 : 0.75
        case .soar:
            // Up there has to be a sky.
            let isOpen = around.reduce(0) { $0 + $1.outdoors } > 0.4 * Double(max(around.count, 1))
            // Whoever stands right here hangs from the sky then, upside down. On a planet they stand on it.
            v = !isOpen ? 0.2 : isMet ? 0.25 + (isLast ? 1.05 : 0) : (hasPeople ? 0.35 : 0.6) + (isLast ? 1.5 : 0)
        }
        for (k, f) in flights.enumerated() where f == flight && k != number { v -= abs(k - number) == 1 ? 0.8 : abs(k - number) == 2 ? 0.3 : 0.1 }
        return v + 0.4 * (Self.chance(wishes.round, number, 6 * Flight.allCases.firstIndex(of: flight)!) - 1)
    }

    /// Where all of these are, seen as one.
    private static func together(_ all: [Trail]) -> (goal: [Sighting], width: Double, height: Double) {
        let goal = all[0].sightings.map { s in Sighting(time: s.time, spot: Spot(all.reduce(Vec3.zero) { $0 + $1.spot(at: s.time)!.direction })) }, mid = goal[goal.count / 2]
        let far = all.map { r in abs((r.spot(at: mid.time)!.yaw - mid.spot.yaw).wrapped) + r.width / 2 }.max()!
        return (goal, 2 * far, all.map(\.height).max()!)
    }

    /// What a flight goes by in this shot.
    private func course(_ t: Take, _ flight: Flight, _ number: Int, _ knowsAnimals: Bool) -> Course? {
        guard let f = film(t.footage) else { return nil }
        var course = Course(goal: [], detail: films[f].watched.detail, isLively: wishes.feel == .lively, toRight: number.isMultiple(of: 2))
        let views = Self.views(scenery[f], t.start, t.end), mid = (t.start + t.end) / 2
        var people = t
        if t.subject.animals != nil {
            guard let trail = trails(t).first, let spot = trail.spot(at: mid) else { return nil }
            let main = mostSeen(f, t.start, t.end)
            // Whoever came to see them belongs into it as well: that is where it swings to, and where a planet comes down.
            if let main, flight == .swing || flight == .land {
                people.subject = .person(main)
                course.from = Course.Place(spot: spot, width: trail.width, height: trail.height)
            } else {
                (course.about, course.goal, course.width, course.height) = (.animals, trail.sightings, trail.width, trail.height)
                let choice = [main.flatMap { p in films[f].watched.glances[p.glance].people[p.index].bust.spot.yaw }].compactMap { $0 } + views
                course.other = choice.first { abs(($0 - spot.yaw).wrapped) > 80 }
                return flight == .swing && course.other == nil ? nil : course
            }
        }
        if case .view(let yaw) = t.subject {
            // Scenery is where a swing begins. Then it goes to whoever is there to be seen, and so does a planet.
            guard [.swing, .land, .rise].contains(flight), let main = mostSeen(f, t.start, t.end) else {
                course.goal = [Sighting(time: t.start, spot: Spot(yaw: yaw, pitch: 0))]
                course.other = views.first { abs(($0 - yaw).wrapped) > 80 }
                return flight == .near || flight == .swing && course.other == nil ? nil : course
            }
            people.subject = .person(main)
            course.other = yaw
        }
        let own = trails(people)
        guard !own.isEmpty else { return nil }
        (course.goal, course.width, course.height) = Self.together(own)
        guard flight != .near else { return course }
        /// So far away, they are out of the picture.
        let out = min(150, 72 + course.width / 2)
        // Everybody else who is around belongs into the picture as well, so it looks a little towards them.
        let who = ids(people), here = course.goal[course.goal.count / 2].spot
        var sum = 0.0, all = Double(own.count)
        for (p, s) in seen[f].sorted(by: { $0.key < $1.key }) where !who.contains(p) {
            guard let b = Self.state(s, at: mid, gap: gaps[f])?.bust, b.height > 10 else { continue }
            let by = (b.spot.yaw - here.yaw).wrapped, much = 0.7 * min(1, b.height / 30)
            if abs(by) < 75 { (sum, all) = (sum + much * by, all + much) }
        }
        let by = (sum / all).clamped(-28...28)
        for i in course.goal.indices { course.goal[i].spot.yaw = (course.goal[i].spot.yaw + by).wrapped }
        let to = here.yaw + by
        // It starts where they can't be seen yet, if there is anything to look at. Nothing beats animals.
        if course.from == nil, flight == .swing, !knowsAnimals, let (a, h) = herds[f].lazy.compactMap({ h in h.state(at: t.start).map { ($0, h) } }).first(where: { abs(($0.0.spot.yaw - to).wrapped) > 60 }), h.state(at: mid) != nil {
            course.from = Course.Place(spot: a.spot, width: a.width, height: a.height)
        }
        if let from = course.from {
            // Too near for a swing, they are in the picture with them already.
            guard abs((from.spot.yaw - to).wrapped) > 50 else { course.from = nil; return flight == .swing ? nil : course }
            course.other = from.spot.yaw
            return course
        }
        let choice = [course.other].compactMap { $0 } + views
        course.other = choice.first { abs(($0 - to).wrapped) > out } ?? choice.first { abs(($0 - to).wrapped) > 80 }
        return flight == .swing && course.other == nil ? nil : course
    }

    /// Whoever takes up the most room while a shot lasts. Whoever holds the camera only if nobody else is there: they are
    /// always the nearest.
    private func mostSeen(_ f: Int, _ from: Double, _ to: Double) -> Mention? {
        var best: (much: Double, who: Mention)?
        for (p, s) in seen[f].sorted(by: { $0.key < $1.key }) {
            let now = stride(from: from, through: to, by: 0.5).compactMap { Self.state(s, at: $0, gap: gaps[f])?.bust.height }, much = now.reduce(0, +) * (holders[f] == p ? 0.1 : 1)
            guard now.count > 2, now.reduce(0, +) / Double(now.count) > 10, much > best?.much ?? 0 else { continue }
            best = (much, s.min { abs($0.time - (from + to) / 2) < abs($1.time - (from + to) / 2) }!.mention)
        }
        return best?.who
    }

    /// How each clip comes in after the one before.
    public func joins(_ clips: [Clip]) -> [Join] { wishes.joins(clips) }

    private func ids(_ t: Take) -> [Int] { t.subject.people.compactMap { cast.person($0)?.id } }
    private func film(_ id: UUID) -> Int? { films.firstIndex { $0.footage.id == id } }
    private func fov(_ t: Take, _ size: Size) -> Double {
        let r = trails(t).compactMap { r in r.spot(at: (t.start + t.end) / 2).map { (spot: $0, width: r.width, height: r.height) } }
        return r.isEmpty ? 110 : Framing.aim(on: r, size, shape, detail: detail(t.footage)).fov
    }
    private func detail(_ id: UUID) -> Double { film(id).map { films[$0].watched.detail } ?? 12 }

    // MARK: Turning a shot into a clip

    /// Where everyone in a shot is, as well as the looks around tell.
    public func trails(_ take: Take) -> [Trail] {
        guard let f = film(take.footage) else { return [] }
        if case .animals(let kind, let yaw) = take.subject {
            let mid = (take.start + take.end) / 2, times = Array(stride(from: take.start, through: take.end, by: 0.25))
            guard let herd = herds[f].filter({ $0.kind == kind && $0.state(at: mid) != nil }).min(by: { abs(($0.state(at: mid)!.spot.yaw - yaw).wrapped) < abs(($1.state(at: mid)!.spot.yaw - yaw).wrapped) }) else { return [] }
            let now = times.map { t in (time: t, animal: herd.state(at: t) ?? herd.nearest(to: t)) }
            return [Trail(now.map { Sighting(time: $0.time, spot: $0.animal.spot) }, width: now.map(\.animal.width).sorted()[now.count / 2], height: now.map(\.animal.height).sorted()[now.count / 2])]
        }
        return ids(take).compactMap { p in
            guard let s = seen[f][p] else { return nil }
            var spots: [Sighting] = [], sizes: [(Double, Double)] = []
            for t in stride(from: take.start, through: take.end, by: 0.25) {
                guard let now = Self.state(s, at: t, gap: gaps[f]) ?? s.min(by: { abs($0.time - t) < abs($1.time - t) })?.seen else { continue }
                spots.append(Sighting(time: t, spot: now.bust.spot))
                sizes.append((now.bust.width, now.bust.height))
            }
            guard !spots.isEmpty else { return nil }
            return Trail(spots, width: sizes.map(\.0).sorted()[sizes.count / 2], height: sizes.map(\.1).sorted()[sizes.count / 2])
        }
    }

    /// Who else is so near during a shot that half a head at the edge of the picture would be hard to overlook. That is mostly
    /// whoever holds the camera.
    public func others(near take: Take) -> [Trail] {
        guard let f = film(take.footage), !take.subject.people.isEmpty || take.subject.animals != nil else { return [] }
        let own = ids(take), meant = trails(take), times = Array(stride(from: take.start, through: take.end, by: 0.25))
        let found = seen[f].filter { !own.contains($0.key) }.sorted { $0.key < $1.key }.compactMap { _, s -> Trail? in
            let now = times.compactMap { t in Self.state(s, at: t, gap: gaps[f]).map { (time: t, bust: $0.bust) } }, heights = now.map(\.bust.height).sorted()
            guard now.count * 3 > times.count, heights[heights.count / 2] > Self.near else { return nil }
            // On the other side of the camera, they are no trouble.
            guard now.contains(where: { n in meant.contains { $0.spot(at: n.time)!.away(from: n.bust.spot) < 85 } }) else { return nil }
            return Trail(now.map { Sighting(time: $0.time, spot: $0.bust.spot) }, width: now.map(\.bust.width).sorted()[now.count / 2], height: heights[heights.count / 2])
        }
        return Array(found.sorted { $0.height > $1.height }.prefix(2))
    }

    /// Everyone big enough to be noticed, at each look around during a shot.
    private func around(_ film: Int, _ from: Double, _ to: Double) -> [(time: Double, people: [(spot: Spot, width: Double, height: Double)])] {
        let g = films[film].watched.glances, a = g.first(from: from) { $0.time }, b = g.first(from: to) { $0.time }
        return g[max(0, a - 1)..<min(g.count, b + 1)].map { g in (g.time, g.people.map(\.bust).filter { $0.height > 12 }) }
    }

    /// - Parameters:
    ///   - trails: where everyone is, for those who know better than the looks around.
    ///   - others: the same for those near who aren't meant.
    ///   - number: which shot of the draft it is; they take turns in going closer and going back.
    public func clip(_ take: Take, trails: [Trail]? = nil, besides others: [Trail]? = nil, number: Int = 0) -> Clip? {
        guard let i = film(take.footage) else { return nil }
        let f = films[i].footage, steady: Steady = f.hasMotion ? .turns : .off
        if let flight = take.flight, var course = take.course {
            var take = take
            if flight == .near, let trails, !trails.isEmpty { (course.goal, course.width, course.height) = Self.together(trails) }
            take.course = course
            let move = flight.keys(course, from: take.start, to: take.end, in: shape)
            return Clip(footage: f.id, start: take.start, end: take.end, steady: steady, still: move.still, keys: move.keys, take: take)
        }
        let move: (still: Aim, keys: [Key])
        switch take.subject {
        case .person, .pair, .animals:
            let r = trails ?? self.trails(take)
            guard !r.isEmpty else { return nil }
            move = Framing.keys(r, besides: others ?? self.others(near: take), take.size, shape, detail: films[i].watched.detail, from: take.start, to: take.end, push: push(take, number), fromPlanet: take.fromPlanet, toPlanet: take.toPlanet)
        case .view(let yaw):
            move = Framing.pan(yaw: yaw, shape, from: take.start, to: take.end, right: number % 2 == 0, isLively: wishes.feel == .lively, fromPlanet: take.fromPlanet, toPlanet: take.toPlanet, around: around(i, take.start, take.end))
        case .planet:
            move = (Framing.planet(yaw: 0), [Key(time: take.start, aim: Framing.planet(yaw: 0), move: .even), Key(time: take.end, aim: Framing.planet(yaw: 12 * take.length), move: .even)])
        }
        return Clip(footage: f.id, start: take.start, end: take.end, steady: steady, still: move.still, keys: move.keys.map { var k = $0; k.part = 0; return k }, take: take)
    }

    /// How much closer the view gets during a shot. Wide ones take turns with it and go back a little instead.
    private func push(_ take: Take, _ number: Int) -> Double {
        let much = wishes.feel == .lively ? 1.25 : 1.12
        return take.size == .wide && number > 0 && !take.toPlanet ? 1 / much.squareRoot() : much
    }

    // MARK: Other ideas

    /// Good moments that aren't used yet, the best first.
    public func others(besides used: [(footage: UUID, range: ClosedRange<Double>)], most: Int = 12) -> [Take] {
        var out: [Take] = [], taken = films.map { f in used.filter { $0.footage == f.footage.id }.map(\.range) }
        func isFree(_ w: Window) -> Bool {
            let film = lines[w.line].film, from = Double(w.range.lowerBound) * Self.step, to = min(Double(w.range.upperBound) * Self.step, films[film].watched.duration)
            return !taken[film].contains { $0.lowerBound < to - 0.3 && $0.upperBound > from + 0.3 }
        }
        func add(_ w: Window) {
            guard isFree(w) else { return }
            let line = lines[w.line], f = films[line.film], from = Double(w.range.lowerBound) * Self.step, to = min(Double(w.range.upperBound) * Self.step, f.watched.duration)
            taken[line.film].append(from...to)
            var t = [Take(footage: f.footage.id, start: from, end: to, subject: subject(line, from, to), why: why(line, from, to), score: w.score)]
            cut(&t)
            guard var t = t.first else { return }
            // Moving the cuts must not run into a neighbour: nothing is shown twice.
            for u in used where u.footage == t.footage && u.range.lowerBound < t.end && u.range.upperBound > t.start {
                if u.range.upperBound < (t.start + t.end) / 2 { t.start = u.range.upperBound } else { t.end = u.range.lowerBound }
            }
            guard t.length > 1 else { return }
            t.size = t.why == .laughing || t.why == .smiling ? .close : .medium
            if wishes.view == .wide { fly(&t, out.count, []) }
            out.append(t)
        }
        for w in windows where out.count < most {
            // One of the first few is about animals, if there are any.
            if out.count == 2, !out.contains(where: { $0.subject.animals != nil }), let wild = windows.first(where: { isWild($0) && isFree($0) }) { add(wild) }
            add(w)
        }
        return Array(out.prefix(most))
    }

    /// Whether two shots look at the same thing.
    public func looksAtSame(_ a: Take, _ b: Take) -> Bool {
        switch (a.subject, b.subject) {
        case (.planet, .planet): true
        case (.view(let x), .view(let y)): a.footage == b.footage && abs((x - y).wrapped) < 45
        case (.animals(let p, let x), .animals(let q, let y)): a.footage == b.footage && p == q && abs((x - y).wrapped) < 45
        case (.person, .person), (.pair, .pair): Set(ids(a)) == Set(ids(b))
        default: false
        }
    }

    /// Everything there is to look at during a shot: each person, two together, the scenery, and all of it at once.
    public func angles(for footage: UUID, from: Double, to: Double) -> [Take] {
        guard let f = film(footage) else { return [] }
        let r = max(0, Int(from / Self.step))..<max(Int(from / Self.step) + 1, Int((to / Self.step).rounded(.up)))
        var out: [(Double, Take)] = []
        for line in lines where line.film == f && !line.isScenery {
            let r = r.clamped(to: 0..<line.values.count)
            guard !r.isEmpty, line.presence(r) > 0.6 else { continue }
            out.append((line.mean(r) + (line.who.count == 2 ? 0 : 0.1), Take(footage: footage, start: from, end: to, subject: subject(line, from, to), size: line.who.count == 2 ? .wide : .medium, why: why(line, from, to), score: line.mean(r))))
        }
        var takes = out.sorted { $0.0 > $1.0 }.prefix(5).map(\.1)
        let first = bestView(f, from, to, besides: nil)
        for yaw in [first, bestView(f, from, to, besides: first)] { takes.append(Take(footage: footage, start: from, end: to, subject: .view(yaw), size: .wide, why: .view)) }
        if wishes.view == .wide {
            for i in takes.indices { takes[i] = flown(takes[i], takes[i].why == .view || isHolder(takes[i]) ? .drift : .near, i) ?? takes[i] }
        }
        takes.append(Take(footage: footage, start: from, end: to, subject: .planet, size: .wide, why: .view))
        return takes
    }
}

private extension Array {
    /// The first one at or after a moment, in a list that is in time order. Past the end when there is none.
    func first(from time: Double, _ when: (Element) -> Double) -> Int {
        var (lo, hi) = (0, count)
        while lo < hi { let mid = (lo + hi) / 2; if when(self[mid]) < time { lo = mid + 1 } else { hi = mid } }
        return lo
    }
}
