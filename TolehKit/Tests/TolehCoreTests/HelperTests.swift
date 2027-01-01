import Foundation
import simd
import Testing
@testable import TolehCore

/// Always the same luck.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    mutating func normal() -> Double { (0..<12).reduce(-6) { s, _ in s + Double.random(in: 0..<1, using: &self) } }
}

/// People who do what we tell them to, and the notes that would be made of them.
struct World {
    struct Someone {
        var face: [Float]
        var youth = 0.0, size = 14.0, isTurned = 20.0, beauty = 0.1
        var isThere: (Double) -> Bool = { _ in true }
        var smiles: (Double) -> Bool = { _ in false }
        var at: (Double) -> Spot
        /// How much their looks vary from one moment to the next, compared with what tells people apart.
        var changes = 0.35
    }
    var people: [Someone] = []
    var laughs: ClosedRange<Double>?
    var swings: ClosedRange<Double>?
    var talks: [ClosedRange<Double>] = []
    var beauty: (Double) -> Double = { _ in 0 }
    var outdoors = 0.8
    /// How fast the camera turns, in degrees a second. A hand is never quite still.
    var turns = 12.0

    static func face(_ seed: UInt64) -> [Float] {
        var d = Dice(seed)
        let v = (0..<768).map { _ in d.normal() }, n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return v.map { Float($0 / n) }
    }

    func film(_ name: String = "A.insv", duration: Double, seed: UInt64 = 1, every: Double = 2) -> Film {
        var d = Dice(seed), glances: [Glance] = []
        func looks(_ s: Someone) -> Looks {
            let noise = Self.face(d.next())
            return Looks(zip(s.face, noise).map { $0 + $1 * Float(s.changes) })
        }
        for t in stride(from: 0, to: duration, by: every) {
            let seen = people.filter { $0.isThere(t) }.map { p -> Seen in
                let at = p.at(t), face = Face(spot: at, size: p.size, turned: p.isTurned, smiles: p.smiles(t), quality: 0.4, looks: looks(p)), b = Seen.bust(of: at, size: p.size)
                return Seen(spot: b.spot, width: b.width, height: b.height, face: face, youth: p.youth, looks: looks(p), beauty: p.beauty)
            }
            glances.append(Glance(time: t, people: seen, vistas: stride(from: 0.0, to: 360, by: 60).map { Vista(yaw: $0.wrapped, beauty: beauty($0.wrapped)) }, outdoors: outdoors))
        }
        func row(_ on: (Double) -> Bool, _ step: Double) -> [Double] { stride(from: 0, to: duration, by: step).map { on($0 + step / 2) ? 0.9 : 0 } }
        let heard = Heard(laughs: row({ laughs?.contains($0) ?? false }, Heard.step), voices: row({ t in talks.contains { $0.contains(t) } }, Heard.step), cheers: row({ _ in false }, Heard.step),
                          levels: row({ t in talks.contains { $0.contains(t) } }, Heard.fine).map { $0 * 0.7 + 0.1 })
        let turning = stride(from: 0, to: duration, by: Watched.turnStep).map { swings?.contains($0) ?? false ? 800.0 : turns }
        return Film(Footage(name: name, duration: duration, frameRate: 25, camera: "Insta360 X6", hasMotion: true), Watched(duration: duration, glances: glances, heard: heard, turning: turning, detail: 16))
    }

    /// A child with two grown-ups on a walk.
    static func family(_ change: (inout World) -> Void = { _ in }) -> World {
        var w = World(people: [
            Someone(face: face(1), youth: 0.9, size: 13, at: { Spot(yaw: -20 + 10 * sin($0 / 3), pitch: -25) }),
            Someone(face: face(2), size: 13, at: { _ in Spot(yaw: 60, pitch: 5) }),
            Someone(face: face(3), size: 11, at: { _ in Spot(yaw: 170, pitch: 0) }),
        ])
        change(&w)
        return w
    }

    /// The same family, filmed by a fourth who holds the camera on a stick. From that near a face looks different all the time.
    static func outing(_ change: (inout World) -> Void = { _ in }) -> World {
        family {
            $0.people.append(Someone(face: face(4), size: 28, isTurned: 3, beauty: 0.5, smiles: { Int($0) % 8 < 6 }, at: { Spot(yaw: 10 + 6 * sin($0), pitch: 10 - 25 * abs(sin($0 / 5))) }, changes: 0.6))
            change(&$0)
        }
    }
}

@Suite struct WatchedTests {
    @Test func looksKeepTheirDistance() throws {
        let a = World.face(1)
        for (seed, share) in [(2, 0.1), (3, 0.3), (4, 0.6), (5, 1.0), (6, 3.0)] as [(UInt64, Double)] {
            let other = World.face(seed), b = zip(a, other).map { $0 * Float(1 - min(share, 1)) + $1 * Float(share) }
            let n = b.reduce(0) { $0 + $1 * $1 }.squareRoot(), real = Double(zip(a, b).reduce(0) { $0 + pow($1.0 - $1.1 / n, 2) }.squareRoot())
            #expect(abs(Looks(a).away(from: Looks(b)) - real) < 0.17, "\(real) became \(Looks(a).away(from: Looks(b)))")
        }
        #expect(Looks(a).away(from: Looks(a)) == 0)
        // Brighter is not somebody else, and those too small to tell are nobody.
        #expect(Looks(a).away(from: Looks(a.map { $0 * 7 })) < 0.02)
        #expect(Looks().away(from: Looks(a)) == .infinity && Looks([]).isEmpty && Looks([0, 0]).isEmpty)
        let d = try JSONEncoder().encode([Looks(a)])
        #expect(try JSONDecoder().decode([Looks].self, from: d) == [Looks(a)] && d.count < 200)
    }

    @Test func pausesAreFound() {
        var h = Heard(levels: [Double](repeating: 0.8, count: 200))
        for i in 108..<113 { h.levels[i] = 0.1 }   // A breath from 5.4 to 5.65 s.
        #expect(abs(h.pause(near: 5.1, within: -0.5...0.8) - 5.5) < 0.11)
        #expect(h.pause(near: 5.1, within: -0.5...0.2) == 5.1)   // Too far off to be worth it.
        #expect(h.pause(near: 5.5, within: -0.5...0.5) == 5.5)
        #expect(Heard().pause(near: 3, within: -1...1) == 3)
        #expect(h.pause(near: 9.99, within: -0.3...5) <= 10)
        #expect(Heard.at([1, 2], 0.6, 0.5) == 2 && Heard.at([1, 2], 7, 0.5) == 0 && Heard.at([1, 2], -1, 0.5) == 0)
        #expect(Heard.most([1, 3, 2], 0.6, 0.9, 0.5) == 3 && Heard.most([], 0, 9, 0.5) == 0)
    }

    @Test func aSwingIsNotCalm() {
        let w = World(swings: 4...5).film(duration: 10).watched
        #expect(w.calm(from: 0, to: 3) == 1 && w.calm(from: 4, to: 5) < 0.1 && w.calm(from: 2, to: 6) < 0.1)
        #expect(Watched(duration: 5, glances: []).calm(from: 0, to: 5) == 1)
    }

    @Test func nearAndFacingCount() {
        func seen(_ size: Double, turned: Double = 0) -> Seen { let b = Seen.bust(of: .init(yaw: 0, pitch: 0), size: size); return Seen(spot: b.spot, width: b.width, height: b.height, face: Face(spot: .init(yaw: 0, pitch: 0), size: size, turned: turned)) }
        #expect(seen(2).nearness < seen(6).nearness && seen(6).nearness < seen(12).nearness && seen(20).nearness == 1)
        #expect(seen(8).facing == 1 && seen(8, turned: 60).facing < 0.5 && Seen(spot: .init(yaw: 0, pitch: 0), width: 20, height: 30).facing < 0.2)
        // Up close the box is no good, but the face is.
        var near = seen(20)
        (near.width, near.spot) = (150, Spot(yaw: 40, pitch: 0))
        #expect(near.bust.width == 44 && near.bust.spot.yaw == 0)
    }
}

@Suite struct CastTests {
    /// Which of the made-up people each person turned out to be: they are listed in the same order at every look around.
    static func sorted(_ films: [Film], _ cast: Cast) -> [[Int: Int]] {
        cast.people.map { p in p.mentions.reduce(into: [:]) { n, m in n[films.first { $0.footage.id == m.footage }!.watched.glances[m.glance].people[m.index].youth > 0.5 ? 0 : m.index, default: 0] += 1 } }
    }

    @Test func tellsPeopleApart() {
        let films = [World.family().film(duration: 60, seed: 7), World.family().film("B.insv", duration: 40, seed: 8)], cast = Cast(films)
        #expect(cast.people.count == 3)
        for who in Self.sorted(films, cast) { #expect(who.count == 1, "\(who)") }
        #expect(cast.people.allSatisfy { $0.mentions.count == 50 })
        #expect(cast.people[0].youth > 0.8)   // The little one first.
        #expect(cast.people.map(\.id) == [0, 1, 2] && cast.people.allSatisfy { cast.person($0.portrait)?.id == $0.id })
    }

    @Test func twinsAreTwo() {
        // Hardly to be told apart, but they are in the picture together.
        let same = World.face(5), w = World(people: [
            .init(face: same, at: { _ in Spot(yaw: -40, pitch: 0) }, changes: 0.2), .init(face: same, at: { _ in Spot(yaw: 40, pitch: 0) }, changes: 0.2),
        ]), films = [w.film(duration: 40)], cast = Cast(films)
        #expect(cast.people.count == 2 && cast.people.allSatisfy { $0.mentions.count == 20 })
        for p in cast.people { #expect(Set(p.mentions.map(\.index)).count == 1) }   // And where each of them was keeps them apart.
    }

    @Test func comesBackAfterAWhile() {
        let w = World.family { $0.people[1].isThere = { $0 < 14 || $0 > 40 }; $0.people[1].at = { $0 < 20 ? Spot(yaw: 60, pitch: 5) : Spot(yaw: -120, pitch: 0) } }
        let films = [w.film(duration: 60)], cast = Cast(films)
        #expect(cast.people.count == 3 && cast.people.map(\.mentions.count).sorted() == [16, 30, 30])
    }

    @Test func passersByDontCount() {
        let w = World.family { w in for k in 0..<10 { w.people.append(.init(face: World.face(UInt64(100 + k)), size: 3.2, isThere: { Int($0 / 2) == k }, at: { _ in Spot(yaw: 100, pitch: 0) })) } }
        let cast = Cast([w.film(duration: 60)])
        #expect(cast.people.prefix(3).allSatisfy { $0.mentions.count == 30 && $0.weight > 0.3 } && cast.people.dropFirst(3).allSatisfy { $0.weight < 0.05 })
        #expect(Cast([]).people.isEmpty && Cast([World().film(duration: 10)]).people.isEmpty)
    }

    @Test func choicesOutliveMoreFootage() throws {
        let a = World.family().film(duration: 30, seed: 3), before = Cast([a]), chosen = before.people[2].portrait
        var w = World.family()
        w.people.append(.init(face: World.face(9), size: 18, at: { _ in Spot(yaw: 100, pitch: 0) }))
        let after = Cast([a, w.film("B.insv", duration: 60, seed: 4)])
        #expect(after.people.count == 4)
        #expect(after.person(chosen)!.mentions.contains(chosen) && Set(before.people[2].mentions).isSubset(of: after.person(chosen)!.mentions))
        let kept = try JSONDecoder().decode(Mention.self, from: JSONEncoder().encode(chosen))
        #expect(kept == chosen)
    }
}

/// Whoever holds the camera is always there, always near and nearly always smiling at it. Without knowing that, every draft is
/// about them and nobody else.
@Suite struct SelfieTests {
    static func holder(_ w: World, _ duration: Double = 40, seed: UInt64 = 1) -> [Int: Int] { w.film(duration: duration, seed: seed).watched.holder() }

    @Test func knowsWhoHoldsTheCamera() {
        for seed in 1...20 { #expect(Self.holder(.outing(), seed: UInt64(seed)) == Dictionary(uniqueKeysWithValues: (0..<20).map { ($0, 3) }), "\(seed)") }
        // Away for a while, or somebody else puts their face in front of the lens.
        #expect(Self.holder(.outing { $0.people[3].isThere = { !(10...20).contains($0) } }).count == 14)
        let lean = Self.holder(.outing { w in w.people.append(.init(face: World.face(5), size: 36, isThere: { (10...14).contains($0) }, at: { _ in Spot(yaw: 20, pitch: 0) })) })
        #expect(lean.values.allSatisfy { $0 == 3 } && lean.count == 17, "\(lean)")
        // Without motion data there is no telling that it is held, but nobody else gets that near.
        var plain = World.outing().film(duration: 40).watched
        plain.turning = []
        #expect(plain.holder().count == 20)
    }

    @Test func nobodyHoldsIt() {
        #expect(Self.holder(.family()).isEmpty)
        #expect(Self.holder(.outing { $0.turns = 0.4 }).isEmpty)   // It stands on a table.
        #expect(Self.holder(.outing { $0.people[3].youth = 0.9 }).isEmpty)   // A baby close up.
        #expect(Self.holder(.outing { $0.people[0].size = 24 }).isEmpty)   // Two just as near: it is about both.
        #expect(Self.holder(.outing { $0.people[3].at = { Spot(yaw: ($0 * 50).wrapped, pitch: 0) } }).isEmpty)   // Someone dances around it.
        #expect(Self.holder(.outing { $0.people[3].isThere = { $0 < 14 } }).isEmpty)
        #expect(Self.holder(.outing(), 1).isEmpty && Watched(duration: 10, glances: []).holder().isEmpty)
        #expect(Self.holder(World(outdoors: 1)).isEmpty)
    }

    @Test func isOnePersonInAllVideos() {
        let mine = (0..<3).map { World.outing().film("\($0).insv", duration: 20, seed: UInt64($0 + 3)) }
        // In the last one the others have the camera.
        let theirs = World.outing { $0.people[3] = .init(face: World.face(6), size: 26, isTurned: 5, at: { _ in Spot(yaw: -5, pitch: -10) }, changes: 0.6) }.film("3.insv", duration: 20, seed: 9)
        let cast = Cast(mine + [theirs]), holders = cast.people.filter { !$0.holds.isEmpty }
        #expect(holders.map(\.holds.count).sorted() == [1, 3] && cast.people.count == 5, "\(cast.people.map { ($0.mentions.count, $0.holds.count) })")
        #expect(holders.contains { $0.mentions.count == 30 && $0.mentions.allSatisfy { $0.index == 3 } })
        // They don't push the others out: those still count as before among themselves.
        #expect(cast.people[0].holds.isEmpty && cast.people[0].youth > 0.5 && cast.people[0].weight == 1)
    }

    @Test(arguments: [(15.0, 1), (30, 1), (30, 3), (60, 3)]) func aDraftIsNotAllSelfies(_ length: Double, _ videos: Int) {
        for (seed, feel, view) in (0..<6).flatMap({ s in Wishes.Feel.allCases.flatMap { f in Wishes.View.allCases.map { (UInt64(s), f, $0) } } }) {
            let films = (0..<videos).map { World.outing { $0.beauty = { $0 == 120 ? 0.3 : -0.1 } }.film("\($0).insv", duration: videos == 1 ? 90 : 25, seed: seed * 10 + UInt64($0) + 1) }
            let d = DirectorTests.director(films, Wishes(length: length, feel: feel, view: view, round: Int(seed) % 3)), t = d.draft()
            DirectorTests.check(t, films, d)
            // The fourth in every look around is the one with the camera.
            func isSelfie(_ t: Take) -> Bool { t.subject.people.map(\.index) == [3] }
            let mine = DirectorTests.length(t.filter(isSelfie)), all = DirectorTests.length(t), others = DirectorTests.length(t.filter { $0.subject.people.contains { $0.index != 3 } })
            #expect(mine < all * 0.42 && others > all * 0.4, "\(seed) \(feel): \(mine) and \(others) of \(all) s")
            #expect(!zip(t, t.dropFirst()).contains { isSelfie($0) && isSelfie($1) }, "\(seed) \(feel): \(t.map(isSelfie))")
            // Nor does it open with one.
            #expect(!isSelfie(t[0]), "\(seed) \(feel): \(t.map(isSelfie))")
            // Where whoever holds the camera is, there is no view.
            for x in t { if case .view(let yaw) = x.subject { #expect(abs((yaw - 10).wrapped) > 50) } }
        }
    }

    /// The one with the camera isn't cut in half by the edge of a shot of somebody else.
    @Test func norAreTheyHalfInTheOthers() {
        for feel in Wishes.Feel.allCases { for shape in [Shape.tall, .square] {
            let films = (0..<3).map { World.outing().film("\($0).insv", duration: 30, seed: UInt64($0) + 1) }, d = Director(films, Cast(films), Wishes(length: 30, feel: feel, view: .close), shape)
            var cut = 0, all = 0
            for (n, t) in d.draft().enumerated() where !t.subject.people.isEmpty && !t.subject.people.contains(where: { $0.index == 3 }) {
                let path = d.clip(t, number: n)!.path
                for s in stride(from: t.start + (t.fromPlanet ? 2.2 : 0), to: t.end - (t.toPlanet ? 2 : 0), by: 0.25) {
                    // Where they are at the looks around, and halfway between those.
                    let a = (s / 2).rounded(.down) * 2, f = (s - a) / 2, at = World.outing().people[3].at, b = Seen.bust(of: Spot(at(a).direction * (1 - f) + at(min(a + 2, 28)).direction * f), size: 28)
                    let shown = Framing.share(of: Framing.head(of: b), in: path.aim(at: s), shape.aspect)
                    all += 1
                    if shown > 0.1, shown < 0.9 { cut += 1 }
                }
            }
            #expect(all > 20 && cut * 10 < all, "\(feel) \(shape): \(cut) of \(all)")
        } }
    }

    /// Of two who are just as good to look at, it takes the one who can be shown without half of somebody else's head.
    @Test func whoCanBeShownWellGoesFirst() {
        func seconds(_ beside: Double) -> (Double, Double) {
            let film = World.outing { w in
                w.people[0].youth = 0; w.people.remove(at: 2)
                w.people[0].at = { _ in Spot(yaw: 10 + beside, pitch: 0) }; w.people[1].at = { _ in Spot(yaw: 130, pitch: 0) }
                w.people[2].at = { _ in Spot(yaw: 10, pitch: 0) }
                w.beauty = { _ in -0.5 }
            }.film(duration: 60, seed: 3), t = DirectorTests.director([film], Wishes(length: 15, view: .close)).draft()
            func of(_ i: Int) -> Double { DirectorTests.length(t.filter { $0.subject.people.map(\.index) == [i] }) }
            return (of(0), of(1))
        }
        let near = seconds(20), apart = seconds(-120)
        #expect(near.1 > near.0 * 2, "\(near)")
        #expect(apart.0 > 0 && apart.1 > 0, "\(apart)")
    }

    @Test func butTheyAreInItToo() throws {
        let films = [World.outing().film(duration: 90)], cast = Cast(films), me = try #require(cast.people.first { !$0.holds.isEmpty })
        func seconds(_ wishes: Wishes) -> (Double, Double) {
            let t = Director(films, cast, wishes, .tall).draft()
            return (DirectorTests.length(t.filter { $0.subject.people.contains { cast.person($0)?.id == me.id } }), DirectorTests.length(t))
        }
        #expect(seconds(Wishes(length: 30, view: .close)).0 > 3)
        // When you want it to be about them, it is.
        let chosen = seconds(Wishes(length: 30, view: .close, who: [me.portrait]))
        #expect(chosen.0 > chosen.1 * 0.8, "\(chosen)")
        // Alone in a bare room, there is nothing else to show.
        let alone = [World.outing { $0.people.removeFirst(3); $0.outdoors = 0; $0.beauty = { _ in -0.5 } }.film(duration: 60)], d = DirectorTests.director(alone), t = d.draft()
        DirectorTests.check(t, alone, d)
        #expect(DirectorTests.length(t) > 26 && DirectorTests.length(t.filter { !$0.subject.people.isEmpty }) > 20)
    }
}

@Suite struct FramingTests {
    static func someone(_ s: Spot, _ size: Double = 12) -> (spot: Spot, width: Double, height: Double) { Seen.bust(of: s, size: size) }
    /// Where in the picture something is, and how much of its height it takes.
    static func place(_ p: (spot: Spot, width: Double, height: Double), _ a: Aim, _ shape: Shape) -> (x: Double, y: Double, height: Double)? {
        let m = PictureMap(a, aspect: shape.aspect)
        guard let c = m.point(p.spot.direction), let t = m.point(Spot(yaw: p.spot.yaw, pitch: p.spot.pitch + p.height / 2).direction), let b = m.point(Spot(yaw: p.spot.yaw, pitch: p.spot.pitch - p.height / 2).direction) else { return nil }
        return (c.x, c.y, b.y - t.y)
    }

    @Test(arguments: Shape.allCases) func onePersonFillsTheirShare(_ shape: Shape) {
        for spot in [Spot(yaw: 0, pitch: 0), Spot(yaw: 170, pitch: -35), Spot(yaw: -100, pitch: 25)] {
            var before = 0.0
            for size in Size.allCases {
                let p = Self.someone(spot, 12), a = Framing.aim(on: [p], size, shape, detail: 40), at = Self.place(p, a, shape)!
                #expect(a.fov > before && (at.height < size.share + 0.01 || a.fov == size.widest) && abs(at.x - 0.5) < 0.01 && at.y > 0.35 && at.y < 0.55, "\(shape) \(size) \(a) \(at)")
                before = a.fov
            }
        }
    }

    @Test(arguments: Shape.allCases) func twoPeopleAreBothInIt(_ shape: Shape) {
        for apart in [20.0, 45, 70] {
            let two = [Self.someone(Spot(yaw: 100, pitch: 0)), Self.someone(Spot(yaw: 100 + apart, pitch: -12))]
            guard let room = Framing.room(for: two, shape) else { #expect(apart > 60 && shape != .wide); continue }
            let a = Framing.aim(on: two, .medium, shape, detail: 16)
            #expect(a.fov >= room - 4 || room > 122)
            if room < 118 { for p in two { let at = Self.place(p, a, shape)!; #expect(at.x > 0.05 && at.x < 0.95 && at.y > 0.05 && at.y < 0.95, "\(shape) \(apart) \(at)") } }
        }
        #expect(Framing.room(for: [Self.someone(Spot(yaw: 0, pitch: 0)), Self.someone(Spot(yaw: 170, pitch: 0))], shape) == nil)
    }

    @Test func neverSharperThanTheFootage() {
        #expect(Framing.narrowest(16) > Framing.narrowest(30) || Framing.narrowest(30) == 56)
        #expect(Framing.narrowest(5) == 76 && Framing.narrowest(100) == 56)
        let far = Framing.aim(on: [Self.someone(Spot(yaw: 0, pitch: 0), 1)], .close, .tall, detail: 10)
        #expect(far.fov == 76)
    }

    static func trail(_ at: (Double) -> Spot, from: Double, to: Double, size: Double = 12) -> Trail {
        let p = someone(at(from), size)
        return Trail(stride(from: from, through: to, by: 0.125).map { Sighting(time: $0, spot: someone(at($0), size).spot) }, width: p.width, height: p.height)
    }

    @Test func standsStillForSomeoneWhoDoes() {
        let t = Self.trail({ Spot(yaw: 30 + sin($0 * 5), pitch: 0) }, from: 10, to: 15), m = Framing.keys([t], .medium, .tall, detail: 16, from: 10, to: 15)
        #expect(m.keys.count == 2 && m.keys[0].time == 10 && m.keys[1].time == 15 && abs(m.keys[0].aim.yaw - m.keys[1].aim.yaw) < 0.5)
        #expect(abs(m.keys[0].aim.fov / m.keys[1].aim.fov - 1.08) < 0.001)   // Slowly closer.
    }

    @Test(arguments: Shape.allCases) func staysWithSomeoneWhoWalks(_ shape: Shape) {
        // Right round the camera, past the back of it, with a few wobbles.
        let walk = { (t: Double) in Spot(yaw: (120 + 18 * t + 3 * sin(t * 6)).wrapped, pitch: -10 + 5 * sin(t)) }
        for size in Size.allCases {
            let t = Self.trail(walk, from: 0, to: 7), m = Framing.keys([t], size, shape, detail: 16, from: 0, to: 7), path = Path(keys: m.keys, still: m.still)
            #expect(m.keys.count > 2 && m.keys.count < 14 && zip(m.keys, m.keys.dropFirst()).allSatisfy { abs($1.aim.yaw - $0.aim.yaw) < 120 && $1.time > $0.time })
            var turns: [Double] = []
            for s in stride(from: 0.0, through: 7, by: 0.1) {
                let at = Self.place(Self.someone(walk(s)), path.aim(at: s), shape)
                #expect(at.map { $0.x > 0.25 && $0.x < 0.75 && $0.y > 0.2 && $0.y < 0.72 } ?? false, "\(shape) \(size) \(s) \(String(describing: at))")
                turns.append(abs(path.aim(at: s + 0.05).yaw - path.aim(at: s - 0.05).yaw) * 10)
            }
            #expect(turns.max()! < 45)   // It doesn't jerk.
        }
    }

    /// Going closer is no reason to get blurred, to bend faces, or to lose somebody.
    @Test(arguments: Shape.allCases) func aMoveStaysWithinWhatLooksGood(_ shape: Shape) {
        let one = [Self.trail({ _ in Spot(yaw: 30, pitch: -10) }, from: 0, to: 4)], two = one + [Self.trail({ _ in Spot(yaw: 65, pitch: -5) }, from: 0, to: 4)]
        for people in [one, two] { for size in Size.allCases { for push in [1.25, 1.08, 1 / 1.25] { for detail in [8.0, 11, 30] {
            let m = Framing.keys(people, size, shape, detail: detail, from: 0, to: 4, push: push), path = Path(keys: m.keys, still: m.still), (a, b) = (path.aim(at: 0).fov, path.aim(at: 4).fov)
            #expect(min(a, b) > Framing.narrowest(detail) - 1e-6 && max(a, b) < size.widest + 1e-6 && (push > 1 ? a >= b : a <= b), "\(shape) \(size) \(push) \(detail): \(a) \(b)")
            #expect(a / b < 1.2501 && a / b > 0.7999)
            guard people.count > 1, Framing.room(for: people.map { ($0.sightings[0].spot, $0.width, $0.height) }, shape).map({ $0 < size.widest - 4 }) ?? false else { continue }
            for t in [0.0, 2, 4] { for p in people {
                let at = Self.place((p.sightings[0].spot, p.width, p.height), path.aim(at: t), shape)
                #expect(at.map { $0.x > 0.05 && $0.x < 0.95 && $0.y - $0.height / 2 > 0 && $0.y + $0.height / 2 < 1 } ?? false, "\(shape) \(size) \(push) \(t): \(String(describing: at))")
            } }
        } } } }
    }

    /// How much of a head the edge cuts off at worst while a shot lasts, or how much of it is in the picture if that is less.
    static func cut(_ t: Trail, _ m: (still: Aim, keys: [Key]), _ shape: Shape, from start: Double, to end: Double) -> Double {
        let path = Path(keys: m.keys, still: m.still)
        return stride(from: start, through: end, by: 0.25).map { let s = Framing.share(of: t.head(at: $0)!, in: path.aim(at: $0), shape.aspect); return min(s, 1 - s) }.max()!
    }

    /// Whoever holds the camera is near, and huge. Half of their head at the edge would be the first thing you see.
    @Test(arguments: Shape.allCases) func halfAHeadStaysOutOfIt(_ shape: Shape) {
        var worst = 0.0
        for away in [36.0, 45, 60, 80] { for side in [-1.0, 1] { for size in [Size.medium, .wide] {
            let one = Self.trail({ Spot(yaw: (170 + 3 * sin($0)).wrapped, pitch: -12) }, from: 0, to: 4), b = Seen.bust(of: Spot(yaw: (170 + side * away).wrapped, pitch: -5), size: 26)
            let other = Trail([0.0, 4].map { Sighting(time: $0, spot: b.spot) }, width: b.width, height: b.height)
            func move(_ others: [Trail]) -> (still: Aim, keys: [Key]) { Framing.keys([one], besides: others, size, shape, detail: 12, from: 0, to: 4, push: 1.25) }
            let m = move([other])
            #expect(Self.cut(other, m, shape, from: 0, to: 4) < 0.2, "\(shape) \(size) \(side * away)")
            #expect(Self.cut(one, m, shape, from: 0, to: 4) < 0.01)
            #expect(m.keys.allSatisfy { $0.aim.fov > Framing.narrowest(12) - 1e-6 && $0.aim.fov < size.widest + 1e-6 })
            worst = max(worst, Self.cut(other, move([]), shape, from: 0, to: 4))
            // Far off they change nothing.
            let far = Trail([Sighting(time: 0, spot: Spot(yaw: -10, pitch: 0))], width: b.width, height: b.height)
            #expect(move([far]).keys.map(\.aim) == move([]).keys.map(\.aim))
        } } }
        #expect(worst > 0.4, "\(worst)")   // Without that, it would have been.
    }

    /// Cheek to cheek there is no way round it. Whom it is about still has to be all there.
    @Test func thereMayBeNoWayRoundIt() {
        let one = Self.trail({ _ in Spot(yaw: 0, pitch: 0) }, from: 0, to: 4), b = Seen.bust(of: Spot(yaw: 14, pitch: 0), size: 28)
        for shape in Shape.allCases { for size in Size.allCases {
            let m = Framing.keys([one], besides: [Trail([Sighting(time: 0, spot: b.spot)], width: b.width, height: b.height)], size, shape, detail: 12, from: 0, to: 4)
            #expect(Self.cut(one, m, shape, from: 0, to: 4) < 0.01 && m.keys.count == 2, "\(shape) \(size)")
        } }
    }

    @Test func comesDownFromThePlanet() {
        let t = Self.trail({ _ in Spot(yaw: -170, pitch: 0) }, from: 3, to: 8)
        let plain = Framing.keys([t], .medium, .tall, detail: 16, from: 3, to: 8), m = Framing.keys([t], .medium, .tall, detail: 16, from: 3, to: 8, fromPlanet: true), path = Path(keys: m.keys, still: m.still)
        #expect(m.keys[0].aim.pitch == -90 && m.keys[0].aim.fov > 250 && m.keys.map(\.time) == m.keys.map(\.time).sorted())
        for s in [5.1, 6, 8] {
            let (a, b) = (path.aim(at: s), Path(keys: plain.keys, still: plain.still).aim(at: s))
            #expect(a.spot.away(from: b.spot) < 0.5 && abs(a.fov - b.fov) < 0.8)
        }
        #expect(abs(m.keys[2].aim.yaw - m.keys[0].aim.yaw) < 90)   // The short way down.
        #expect(Framing.keys([t], .medium, .tall, detail: 16, from: 3, to: 5, fromPlanet: true).keys[0].aim.fov < 200)   // No time for that.
    }

    @Test func goesBackUpToThePlanet() {
        let t = Self.trail({ _ in Spot(yaw: -170, pitch: 0) }, from: 3, to: 8)
        let plain = Framing.keys([t], .medium, .tall, detail: 16, from: 3, to: 8), m = Framing.keys([t], .medium, .tall, detail: 16, from: 3, to: 8, toPlanet: true), path = Path(keys: m.keys, still: m.still)
        #expect(m.keys.last!.time == 8 && m.keys.last!.aim.pitch == -90 && m.keys.last!.aim.fov > 250 && m.keys.map(\.time) == m.keys.map(\.time).sorted())
        // Until it leaves, it is the shot it would have been.
        for s in [3, 4.5, 6] {
            let (a, b) = (path.aim(at: s), Path(keys: plain.keys, still: plain.still).aim(at: s))
            #expect(a.spot.away(from: b.spot) < 0.5 && abs(a.fov - b.fov) < 0.8, "\(s): \(a) \(b)")
        }
        #expect(Framing.keys([t], .medium, .tall, detail: 16, from: 3, to: 5, toPlanet: true).keys.last!.aim.fov < 200)   // No time for that.
        // Both, one after the other.
        let both = Framing.keys([t], .medium, .tall, detail: 16, from: 3, to: 9, fromPlanet: true, toPlanet: true)
        #expect(both.keys.first!.aim.fov > 250 && both.keys.last!.aim.fov > 250 && Path(keys: both.keys, still: both.still).aim(at: 6).fov < 130)
        #expect(zip(both.keys, both.keys.dropFirst()).allSatisfy { $1.time > $0.time })
    }

    @Test(arguments: Shape.allCases) func aLivelyCameraTurnsFurther(_ shape: Shape) {
        func turn(_ isLively: Bool, _ seconds: Double, _ right: Bool = true) -> Double {
            let pan = Framing.pan(yaw: 40, shape, from: 0, to: seconds, right: right, isLively: isLively)
            #expect(pan.keys.count == 2 && pan.keys[1].aim.fov < pan.keys[0].aim.fov && abs((pan.keys[0].aim.yaw + pan.keys[1].aim.yaw) / 2 - 40) < 1e-9)
            return pan.keys[1].aim.yaw - pan.keys[0].aim.yaw
        }
        #expect(turn(false, 5) == 20 && turn(true, 5) == 44 && turn(true, 3, false) == -27)
        // Never faster than you can look.
        for s in stride(from: 1.0, through: 9, by: 0.5) { #expect(turn(true, s) / s <= 9 && turn(false, s) / s <= 4) }
    }
}

@Suite struct DirectorTests {
    static func director(_ films: [Film], _ wishes: Wishes = Wishes(view: .close), _ shape: Shape = .tall) -> Director { Director(films, Cast(films), wishes, shape) }
    static func length(_ t: [Take]) -> Double { t.reduce(0) { $0 + $1.length } }

    /// What must hold for every draft.
    static func check(_ takes: [Take], _ films: [Film], _ d: Director) {
        for (a, b) in zip(takes, takes.dropFirst()) where a.footage == b.footage { #expect(b.start >= a.end - 1e-9, "\(a.start)–\(a.end), \(b.start)–\(b.end)") }
        let order = takes.map { t in films.firstIndex { $0.footage.id == t.footage }! }
        #expect(order == order.sorted())
        for (n, t) in takes.enumerated() {
            let f = films.first { $0.footage.id == t.footage }!.footage, c = d.clip(t, number: n)
            #expect(t.start >= 0 && t.end <= f.duration + 1e-9 && t.length >= 0.8)
            #expect(abs(f.snap(t.start) - t.start) < 1e-9 && abs(f.snap(t.end) - t.end) < 1e-9)
            #expect(c != nil && c!.start == t.start && c!.end == t.end && c!.take == t && c!.keys.count >= 2 && c!.keys.first!.time <= t.start + 1e-6 && c!.keys.last!.time >= t.end - 0.5)
        }
    }

    @Test func aDraftIsAsLongAsWishedFor() {
        let films = [World.family().film(duration: 180, seed: 5)]
        for length in [15.0, 30, 60] { for feel in Wishes.Feel.allCases {
            let d = Self.director(films, Wishes(length: length, feel: feel, view: .close)), t = d.draft()
            Self.check(t, films, d)
            #expect(abs(Self.length(t) - length) < length * 0.1 + 1.2, "\(length) \(feel): \(Self.length(t))")
            #expect(t[0].fromPlanet && t.dropFirst().allSatisfy { !$0.fromPlanet })
            #expect(t.last!.toPlanet && t.dropLast().allSatisfy { !$0.toPlanet })
            let up = try! #require(d.clip(t.last!, number: t.count - 1)).path
            #expect(up.aim(at: t.last!.end).fov > 250 && up.aim(at: t.last!.start + 1).fov <= 138, "\(length) \(feel) \(t.last!) \(up.aim(at: t.last!.start + 1))")
            let mean = Self.length(t) / Double(t.count)
            #expect(feel == .calm ? mean > 3.4 : mean < 4.6)
        } }
        #expect(Self.director(films, Wishes(view: .close, planet: false)).draft().allSatisfy { !$0.fromPlanet && !$0.toPlanet })
    }

    @Test func oneShotGoesIntoTheNext() {
        let films = [World.family().film(duration: 180, seed: 5)], a = films[0].footage.id, b = UUID()
        func clip(_ f: UUID, _ from: Double, _ to: Double) -> Clip { Clip(footage: f, start: from, end: to) }
        // The second goes on where the first ends.
        let clips = [clip(a, 0, 3), clip(a, 3, 6), clip(a, 20, 23), clip(a, 40, 43), clip(b, 0, 3), clip(b, 9, 12), clip(b, 12, 15), clip(b, 30, 33)]
        #expect(Self.director(films, Wishes(feel: .lively, view: .close)).joins(clips) == [.swing, .swing, .swing, .dive, .swing, .roll, .swing, .swing])
        #expect(Self.director(films, Wishes(feel: .calm, view: .close)).joins(clips) == clips.map { _ in .swing })
        #expect(Self.director(films, Wishes(feel: .lively, view: .close, swings: false)).joins(clips) == clips.map { _ in .cut })
        #expect(Self.director(films).joins([]).isEmpty)
    }

    @Test func wishesSuitTheFootage() throws {
        #expect([10, 44, 45, 300, 301, 5000].map { Wishes(for: $0).length } == [15, 15, 30, 30, 60, 60])
        let w = Wishes(for: 100)
        #expect(w.feel == .lively && w.planet && w.swings && w.who.isEmpty && w.round == 0)
        // Those of an older project say nothing about swings.
        #expect(try JSONDecoder().decode(Wishes.self, from: Data(#"{"length":30,"feel":"calm","planet":false}"#.utf8)) == Wishes(planet: false))
        #expect(try JSONDecoder().decode(Wishes.self, from: JSONEncoder().encode(Wishes(for: 100))) == w)
    }

    @Test func theLaughIsInIt() {
        let films = [World.family { $0.laughs = 100...103; $0.people[0].smiles = { (100...103).contains($0) } }.film(duration: 180)], t = Self.director(films, Wishes(length: 15, view: .close)).draft()
        let laugh = t.first { $0.start < 101.5 && $0.end > 101.5 }
        #expect(laugh?.why == .laughing && laugh?.subject.people.isEmpty == false, "\(t)")
    }

    @Test func swingsAndTheDarkAreLeftOut() {
        let films = [World.family { $0.swings = 20...60 }.film(duration: 90)]
        for t in Self.director(films, Wishes(length: 60, view: .close)).draft() { #expect(t.end < 21 || t.start > 59, "\(t.start)–\(t.end)") }
    }

    @Test func aboutWhomYouChoose() {
        let films = [World.family { $0.people[2].isThere = { Int($0 / 10) % 2 == 0 } }.film(duration: 180)], cast = Cast(films)
        let third = cast.people.first { $0.mentions.count < 60 }!, d = Director(films, cast, Wishes(view: .close, who: [third.portrait]), .tall), t = d.draft()
        Self.check(t, films, d)
        let with = t.filter { $0.subject.people.contains { cast.person($0)?.id == third.id } }
        #expect(Self.length(with) > Self.length(t) * 0.6, "\(t.map(\.subject))")
        #expect(t.allSatisfy { $0.subject.people.isEmpty || $0.subject.people.contains { cast.person($0)?.id == third.id } })
        for s in with { #expect(Int((s.start + s.end) / 2 / 10) % 2 == 0) }   // Only while they are there.
    }

    @Test func everyVideoGetsItsShare() {
        let films = (0..<4).map { World.family().film("\($0).insv", duration: 60, seed: UInt64($0 + 10)) }, d = Self.director(films), t = d.draft()
        Self.check(t, films, d)
        #expect(Set(t.map(\.footage)).count == 4)
    }

    @Test func aDullVideoIsInItToo() {
        // A ride in the sun, and a few seconds of a meeting in a bare room.
        var room = World(people: [.init(face: World.face(9), size: 7, isTurned: 60, beauty: -0.6, at: { _ in Spot(yaw: 80, pitch: 0) })])
        (room.outdoors, room.beauty) = (0, { _ in -0.65 })
        let films = [World.family().film("ride.insv", duration: 24), room.film("room.insv", duration: 6, seed: 2)]
        for wishes in [Wishes(view: .close), Wishes(length: 60, view: .close), Wishes(length: nil, view: .close)] {
            let d = Self.director(films, wishes), t = d.draft()
            Self.check(t, films, d)
            #expect(t.count { $0.footage == films[1].footage.id } == 1, "\(t)")
        }
        // Among many as well, in the middle, and though the others have plenty left.
        let many = [films[0], World.family().film("2.insv", duration: 90, seed: 5), films[1], World.family().film("3.insv", duration: 90, seed: 6)]
        for feel in Wishes.Feel.allCases { for length in stride(from: 20.0, through: 90, by: 5) {
            let d = Self.director(many, Wishes(length: length, feel: feel, view: .close)), t = d.draft()
            Self.check(t, many, d)
            #expect(Set(t.map(\.footage)).count == 4 && abs(Self.length(t) - length) < length * 0.16 + 1.2, "\(feel) \(length): \(Self.length(t)) \(t.map { u in many.firstIndex { $0.footage.id == u.footage }! })")
        } }
        // Without room for it, the good one goes first. Nothing helps what is swung about all the time.
        #expect(Self.director(films, Wishes(length: 6, view: .close)).draft().allSatisfy { $0.footage == films[0].footage.id })
        room.swings = 0...6
        #expect(Self.director([films[0], room.film("room.insv", duration: 6, seed: 2)]).draft().allSatisfy { $0.footage == films[0].footage.id })
    }

    @Test func everyVideoHasItsOwnStar() {
        // Seen for ten minutes in one, and somebody else just once, in the other. And seven strangers who are there more often.
        let long = World.family { w in for k in 0..<7 { w.people.append(.init(face: World.face(UInt64(20 + k)), size: 9, at: { _ in Spot(yaw: 100 + 8 * Double(k), pitch: 0) })) } }
        var gran = World(people: [.init(face: World.face(9), size: 9, at: { _ in Spot(yaw: 80, pitch: 0) })])
        gran.beauty = { $0 == -120 ? 0.3 : 0 }
        let films = [long.film("long.insv", duration: 600), gran.film("gran.insv", duration: 8, seed: 2)], cast = Cast(films), d = Director(films, cast, Wishes(length: 60, view: .close), .tall), t = d.draft().filter { $0.footage == films[1].footage.id }
        #expect(!t.isEmpty && t.contains { !$0.subject.people.isEmpty }, "\(t.map(\.subject)) \(cast.people.map { ($0.weight * 100).rounded() })")
    }

    @Test func anotherRoundIsAnotherDraftButAlwaysTheSame() {
        let films = [World.family().film(duration: 180)], cast = Cast(films)
        func draft(_ round: Int) -> [[Double]] { Director(films, cast, Wishes(view: .close, round: round), .tall).draft().map { [$0.start, $0.end] } }
        let all = (0..<4).map(draft)
        #expect(Set(all).count == 4 && all == (0..<4).map(draft))
    }

    @Test func aWhisperDecidesNothing() {
        // The system's ear never says quite the same twice about the same sound.
        let film = World.family().film(duration: 40), plain = Self.director([film]).draft().map { [$0.start, $0.end] }
        for seed in 1...6 {
            var (dice, f) = (Dice(UInt64(seed)), film)
            func faint(_ v: [Double]) -> [Double] { v.map { $0 + Double.random(in: 0...0.05, using: &dice) } }
            f.watched.heard = Heard(laughs: faint(f.watched.heard.laughs), voices: faint(f.watched.heard.voices), cheers: faint(f.watched.heard.cheers), levels: f.watched.heard.levels)
            #expect(Self.director([f]).draft().map { [$0.start, $0.end] } == plain)
        }
    }

    @Test func everythingGoodWhenAskedForAll() {
        let films = [World.family { $0.swings = 50...70 }.film(duration: 120)], d = Self.director(films, Wishes(length: nil, view: .close)), t = d.draft()
        Self.check(t, films, d)
        #expect(Self.length(t) > 65 && Self.length(t) < 101, "\(Self.length(t))")
    }

    @Test func noTwoShotsInARowLookTheSame() {
        let films = [World(people: [World.family().people[0]]).film(duration: 120)], d = Self.director(films, Wishes(view: .close, planet: false)), t = d.draft()
        for (a, b) in zip(t, t.dropFirst()) where !a.subject.people.isEmpty && !b.subject.people.isEmpty {
            let x = d.clip(a)!, y = d.clip(b)!
            #expect(abs(log(x.path.aim(at: a.end).fov / y.path.aim(at: b.start).fov)) > 0.08, "\(a.size) \(b.size)")
        }
    }

    @Test func nobodyIsCutInHalf() {
        // The nicest view is right beside someone close to the camera.
        for (at, best) in [(-17.0, -60.0), (20, 60), (150, 180), (-160, 180), (-60, -60)] {
            let film = World(people: [.init(face: World.face(1), size: 15, at: { Spot(yaw: at + 3 * sin($0), pitch: 0) })], beauty: { $0 == best ? 0.6 : -0.2 }).film(duration: 30), d = Self.director([film])
            for shape in Shape.allCases { for number in 0...1 {
                let d = Director(d.films, d.cast, Wishes(view: .close), shape), c = d.clip(Take(footage: film.footage.id, start: 10, end: 15, subject: .view(best), size: .wide, why: .view), number: number)!
                for t in [10.0, 12, 14] {
                    let there = Seen.bust(of: Spot(yaw: at + 3 * sin(t), pitch: 0), size: 15), shown = Framing.share(of: there, in: c.path.aim(at: t), shape.aspect)
                    #expect(shown < 0.17 || shown > 0.83, "\(at) \(best) \(shape) \(t): \(shown)")
                }
                #expect(abs((c.path.aim(at: 12.5).yaw - best).wrapped) < 36)
            } }
        }
        // Straight at it, they would be.
        let m = Framing.pan(yaw: -60, .tall, from: 10, to: 15, right: true), half = Framing.share(of: Seen.bust(of: Spot(yaw: -17, pitch: 0), size: 15), in: m.keys[1].aim, Shape.tall.aspect)
        #expect(half > 0.3 && half < 0.8, "\(half)")
        // Nobody near: straight at it.
        let d = Self.director([World.family { $0.people = [.init(face: World.face(1), size: 2, at: { _ in Spot(yaw: 95, pitch: 0) })] }.film(duration: 30)])
        #expect(abs(d.clip(Take(footage: d.films[0].footage.id, start: 10, end: 15, subject: .view(60), size: .wide, why: .view))!.path.aim(at: 12.5).yaw - 60) < 0.5)
    }

    @Test func cutsBetweenWords() {
        // Talking all the time but for a breath of 0.3 s every 3 s.
        let films = [World.family { w in w.talks = (0..<60).map { let t = Double($0) * 3; return (t + 0.3)...(t + 3) } }.film(duration: 180)]
        let h = films[0].watched.heard, t = Self.director(films).draft(), cuts = t.flatMap { [$0.start, $0.end] }
        let quiet = cuts.filter { Heard.at(h.levels, $0, Heard.fine) < 0.3 || Heard.at(h.levels, $0 - Heard.fine, Heard.fine) < 0.3 }
        // By chance it would be one in ten.
        #expect(Double(quiet.count) > Double(cuts.count) * 0.35, "\(quiet.count) of \(cuts.count)")
    }

    @Test func littleToWorkWith() {
        #expect(Self.director([]).draft().isEmpty)
        // Nobody there: then it is about the scenery, looking to where it is best.
        let view = [World(beauty: { $0 == 120 ? 0.4 : -0.1 }).film(duration: 40)], t = Self.director(view).draft()
        #expect(!t.isEmpty && t.contains { $0.subject == .view(120) } && t.allSatisfy { $0.why == .view })
        for length in [0.4, 1.0, 2, 3, 4] {
            let films = [World.family().film(duration: length)], d = Self.director(films), t = d.draft()
            Self.check(t, films, d)
            #expect(t.count <= 1 && (length < 1 || t.count == 1), "\(length): \(t.count)")
        }
        // No sound, no motion data.
        var plain = World.family().film(duration: 40)
        (plain.watched.heard, plain.watched.turning, plain.footage.hasMotion) = (Heard(), [], false)
        let d = Self.director([plain])
        Self.check(d.draft(), [plain], d)
        #expect(d.clip(d.draft()[0])!.steady == .off)
    }

    @Test func otherMomentsDontRepeatWhatIsThere() {
        let films = [World.family { w in w.talks = (0..<60).map { let t = Double($0) * 3; return (t + 0.3)...(t + 3) } }.film(duration: 120)], d = Self.director(films), t = d.draft()
        var used = t.map { (footage: $0.footage, range: $0.start...$0.end) }
        let more = d.others(besides: used)
        #expect(more.count > 5 && more.count <= 12 && more.map(\.score) == more.map(\.score).sorted(by: >))
        for m in more {
            #expect(used.allSatisfy { m.end <= $0.range.lowerBound + 1e-9 || m.start >= $0.range.upperBound - 1e-9 }, "\(m.start)–\(m.end)")
            #expect(d.clip(m) != nil && m.length > 1)
            used.append((m.footage, (m.start + 0.7)...(m.end - 0.9)))   // They may share a cut with each other.
        }
        #expect(d.others(besides: [(footage: films[0].footage.id, range: 0...120)]).isEmpty)
        #expect(d.others(besides: [], most: 3).count == 3)
    }

    @Test func anglesOfferEveryoneWhoIsThere() {
        let films = [World.family { $0.people[2].isThere = { $0 > 30 } }.film(duration: 60)], d = Self.director(films), early = d.angles(for: films[0].footage.id, from: 5, to: 10), late = d.angles(for: films[0].footage.id, from: 40, to: 45)
        func alone(_ t: [Take]) -> Int { t.count { if case .person = $0.subject { true } else { false } } }
        #expect(alone(early) == 2 && alone(late) == 3 && early.last?.subject == .planet)
        for a in early + late { let c = d.clip(a); #expect(c != nil && c!.start == a.start && c!.end == a.end && !c!.keys.isEmpty) }
        #expect(d.angles(for: UUID(), from: 0, to: 5).isEmpty && !d.angles(for: films[0].footage.id, from: 58, to: 60).isEmpty)
        #expect(d.looksAtSame(early[0], early[0]) && !d.looksAtSame(early[0], early.last!))
    }

    @Test func hoursAreNoTrouble() {
        // Three videos of half an hour each, with twelve people about.
        let films = (0..<3).map { n in World.family { w in for k in 0..<9 { w.people.append(.init(face: World.face(UInt64(50 + k)), size: 7, isThere: { Int($0 / 40) % 9 == k }, at: { _ in Spot(yaw: Double(k) * 40, pitch: 0) })) } }.film("\(n).insv", duration: 1800, seed: UInt64(n + 1), every: 4.5) }
        let began = Date(), cast = Cast(films), sorted = Date()
        for wishes in [Wishes(length: 60, view: .close), Wishes(length: nil)] { let d = Director(films, cast, wishes, .tall); Self.check(d.draft(), films, d) }
        #expect(cast.people.count == 12)
        print("90 minutes: who is who in \(sorted.timeIntervalSince(began)) s, two drafts in \(Date().timeIntervalSince(sorted)) s, \(cast.people.map(\.mentions.count))")
        #expect(sorted.timeIntervalSince(began) < 6 && Date().timeIntervalSince(sorted) < 12, "\(sorted.timeIntervalSince(began)) \(Date().timeIntervalSince(sorted))")
    }

    @Test func wishesFromOlderVersionsStillLoad() throws {
        let w = Wishes(length: nil, feel: .lively, who: [Mention(footage: UUID(), glance: 3, index: 1)], planet: false, round: 2)
        #expect(try JSONDecoder().decode(Wishes.self, from: JSONEncoder().encode(w)) == w)
        #expect(try JSONDecoder().decode(Wishes.self, from: Data(#"{"length":15,"feel":"weird"}"#.utf8)) == Wishes(length: 15))
    }
}
