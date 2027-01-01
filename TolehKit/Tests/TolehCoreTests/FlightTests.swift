import Foundation
import simd
import Testing
@testable import TolehCore

@Suite struct FlightTests {
    static func course(_ yaw: Double = 40, pitch: Double = -20, from: Double = 0, to: Double = 12, people: Bool = true, other: Double? = -130, lively: Bool = true, right: Bool = true, moves: (Double) -> Double = { _ in 0 }) -> Course {
        let goal = stride(from: from, through: to, by: 0.25).map { Sighting(time: $0, spot: Spot(yaw: (yaw + moves($0)).wrapped, pitch: pitch)) }
        return Course(goal: goal, width: people ? 26 : 0, height: people ? 32 : 0, other: other, isLively: lively, toRight: right)
    }
    static func path(_ f: Flight, _ c: Course, _ from: Double, _ to: Double, speed: Double = 1, _ shape: Shape = .wide, hits: [Music.Mark] = [], drop: Double = Flight.drop) -> (keys: [Key], path: Path) {
        let m = f.keys(c, from: from, to: to, speed: speed, in: shape, hits: hits, drop: drop)
        return (m.keys, Path(keys: m.keys, still: m.still))
    }
    /// Where in the picture a direction shows, if it does.
    static func shown(_ s: Spot, _ a: Aim, _ shape: Shape = .wide) -> Vec2? { PictureMap(a, aspect: shape.aspect).point(s.direction).flatMap { (0...1).contains($0.x) && (0...1).contains($0.y) ? $0 : nil } }

    /// How fast the view turns at a moment, in degrees a second.
    static func turning(_ p: Path, _ t: Double) -> Double {
        let r = simd_quatd(p.aim(at: t - 0.02).rotation.transpose * p.aim(at: t + 0.02).rotation).angle
        return min(r, 2 * .pi - r).degrees / 0.04
    }

    /// What there is to see has to be seen: in every shot the view all but stands still for a while.
    @Test func comesToRest() {
        for shape in Shape.allCases { for length in [3.7, 5] { for flight in Flight.allCases {
            let p = Self.path(flight, Self.course(), 0, length, shape).path, still = stride(from: 0.1, to: length - 0.1, by: 0.05).filter { Self.turning(p, $0) < 10 }.count
            #expect(Double(still) * 0.05 > (flight == .land ? 0.35 : 0.3 * length), "\(flight) \(shape) \(length): \(Double(still) * 0.05) s")
        } } }
    }

    /// Whatever the shot is like, the camera has a whole and quiet way through it.
    @Test(arguments: Flight.allCases) func fitsAnyShot(_ flight: Flight) {
        for shape in Shape.allCases { for lively in [true, false] { for right in [true, false] { for length in [flight.shortest * 0.8, flight.shortest, 3.5, 5, 9] { for speed in [1.0, 2.5, 0.5] {
            let (from, to) = (3.0, 3 + length * speed), c = Self.course(170, from: from, to: to, lively: lively, right: right), (keys, path) = Self.path(flight, c, from, to, speed: speed, shape)
            #expect(keys.count >= 2 && abs(keys[0].time - from) < 1e-9 && abs(keys.last!.time - to) < 1e-9, "\(keys.map(\.time))")
            #expect(zip(keys, keys.dropFirst()).allSatisfy { $1.time > $0.time + 1e-3 }, "\(flight) \(length): \(keys.map(\.time))")
            #expect(keys.allSatisfy { Aim.fovRange.contains($0.aim.fov) && (-90...90).contains($0.aim.pitch) && abs($0.aim.lean) < 10 } && abs(keys[0].aim.yaw) <= 180)
            // It never jumps. A planet may whirl, nothing else turns faster than the eye can take.
            var fastest = 0.0
            for t in stride(from: from, to: to - 0.02 * speed, by: 0.02 * speed) {
                let r = simd_quatd(path.aim(at: t).rotation.transpose * path.aim(at: t + 0.02 * speed).rotation).angle
                fastest = max(fastest, min(r, 2 * .pi - r).degrees / 0.02)
            }
            #expect(fastest < (flight == .land && lively ? 3000 : flight == .land || length < flight.shortest ? 700 : 420), "\(flight) \(shape) \(length) s: \(fastest)° a second")
            // Always from far out, except right up to somebody.
            #expect(stride(from: from, through: to, by: 0.1).allSatisfy { path.aim(at: $0).fov >= (flight == .near ? 91.9 : 123) })
        } } } } }
    }

    @Test func aPlanetFallsWhenItIsTold() {
        for drop in [1.4, 1.8, 2.3] { for right in [true, false] {
            let c = Self.course(right: right), (keys, path) = Self.path(.land, c, 1, 5.2, drop: drop)
            // It rocks to and fro, whirls round, and only then falls.
            let rocks = [0.35, 0.95, 1.45, 2].map { path.aim(at: 1 + $0 / 4 * drop).yaw }
            #expect((rocks[1] - rocks[0]) * (rocks[2] - rocks[1]) < 0 && (rocks[2] - rocks[1]) * (rocks[3] - rocks[2]) < 0)
            #expect(stride(from: 1, through: 1 + drop, by: 0.05).allSatisfy { path.aim(at: $0).fov > 280 && path.aim(at: $0).pitch < -80 })
            #expect(path.aim(at: 1 + drop + 0.4).fov < 260 && keys.contains { abs($0.time - 1 - drop) < 1e-9 })
            // Down on the ground it looks at them, from far enough to see where they are.
            let end = path.aim(at: 5.2), at = Self.shown(Spot(yaw: 40, pitch: -20), end)
            #expect(end.fov < 145 && abs((end.yaw - 40).wrapped) < 0.01 && at.map { abs($0.x - 0.5) < 0.02 && $0.y > 0.4 && $0.y < 0.75 } == true, "\(end) \(String(describing: at))")
        } }
        // Asked for calm, it only turns slowly.
        let calm = Self.path(.land, Self.course(lively: false), 0, 6).path
        #expect(abs((calm.aim(at: 6).yaw - 40).wrapped) < 0.01 && abs(calm.aim(at: 6).yaw - calm.aim(at: 0).yaw) < 110)
        #expect(stride(from: 0, to: 1.6, by: 0.1).allSatisfy { abs(calm.aim(at: $0 + 0.1).yaw - calm.aim(at: $0).yaw) < 12 })
        // Someone near isn't cut off meanwhile, in a tall picture neither.
        for shape in Shape.allCases {
            var near = Self.course(pitch: -5, lively: false)
            (near.width, near.height) = (50, 80)
            let p = Self.path(.land, near, 0, 6, shape).path, lost = stride(from: 0, through: 6, by: 0.1).filter { Self.shown(Spot(yaw: 40, pitch: 35), p.aim(at: $0), shape) == nil }
            #expect(lost.isEmpty, "\(shape): \(lost)")
        }
    }

    @Test func goesWhereItIsMeantTo() {
        let c = Self.course(), here = Spot(yaw: 40, pitch: -20)
        let rise = Self.path(.rise, c, 0, 4).path
        #expect(Self.shown(here, rise.aim(at: 0)) != nil && rise.aim(at: 4).fov > 290 && rise.aim(at: 4).pitch < -70 && Self.path(.rise, c, 0, 4, .tall).path.aim(at: 4).fov > 280)
        let swing = Self.path(.swing, c, 0, 4).path
        #expect(abs((swing.aim(at: 0.3).yaw + 130).wrapped) < 10 && abs((swing.aim(at: 3.9).yaw - 40).wrapped) < 5 && Self.shown(here, swing.aim(at: 0.3)) == nil && Self.shown(here, swing.aim(at: 3.5)) != nil)
        // The short way round, whichever that is.
        for other in [-150.0, -60, 100, 170, -179] {
            let p = Self.path(.swing, Self.course(other: other), 0, 4).path
            #expect(abs(p.aim(at: 4).yaw - p.aim(at: 0).yaw) < 195, "\(other)")
        }
        for shape in Shape.allCases {
            let near = Self.path(.near, c, 0, 4, shape).path, at = Self.shown(here, near.aim(at: 3.9), shape)!
            #expect(near.aim(at: 0).fov > 170 && near.aim(at: 4).fov < 125 && abs(at.x - 0.5) < 0.02 && abs(at.y - 0.47) < 0.04, "\(shape) \(at)")
        }
        // Footage with more detail can be looked at from nearer. Someone who fills the picture needs room.
        var far = c; (far.width, far.height) = (9, 11)
        var fine = far; fine.detail = 22
        var big = fine; (big.width, big.height) = (60, 80)
        let (a, b, d) = (Self.path(.near, far, 0, 4).path.aim(at: 4).fov, Self.path(.near, fine, 0, 4).path.aim(at: 4).fov, Self.path(.near, big, 0, 4).path.aim(at: 4).fov)
        #expect(b < a - 5 && d > b + 10, "\(a) \(b) \(d)")
        let drift = Self.path(.drift, c, 0, 4).path, back = Self.path(.drift, Self.course(right: false), 0, 4).path
        #expect(drift.aim(at: 4).yaw - drift.aim(at: 0).yaw > 25 && back.aim(at: 4).yaw - back.aim(at: 0).yaw < -25 && Self.shown(here, drift.aim(at: 2)) != nil)
        let soar = Self.path(.soar, c, 0, 4).path
        #expect(soar.aim(at: 2).pitch < -20 && soar.aim(at: 4).pitch > 40 && soar.aim(at: 4).fov > 250)
    }

    /// Somebody walks half round the camera meanwhile.
    @Test func goesAlongWithThem() {
        for flight in [Flight.rise, .drift, .near, .swing] {
            let c = Self.course(150, moves: { 22 * $0 }), p = Self.path(flight, c, 0, 5).path
            for t in stride(from: flight == .swing ? 3.8 : 0.5, through: flight == .rise ? 2 : 4.8, by: 0.3) {
                let there = Spot(yaw: (150 + 22 * t).wrapped, pitch: -20)
                #expect(Self.shown(there, p.aim(at: t)).map { abs($0.x - 0.5) < 0.38 } == true, "\(flight) \(t): \(p.aim(at: t).yaw.wrapped) for \(there.yaw)")
            }
            // Not so if they only shift about: from out there, that would be restless.
            #expect(Self.path(flight, Self.course(moves: { 3 * sin($0 * 3) }), 0, 5).keys.count == Self.path(flight, Self.course(), 0, 5).keys.count)
        }
        #expect(Flight.rise.keys(Course(goal: []), from: 0, to: 3, in: .wide).keys.isEmpty)
    }

    @Test func movesOnTheBeat() {
        for (beat, offset) in [(0.46, 0.1), (0.5, 0.0), (0.62, 0.3), (0.4, 0.22)] {
            let hits = stride(from: offset, to: 4, by: beat).enumerated().map { Music.Mark($1, $0 % 4 == 2 ? .bar : .beat) }
            for flight in [Flight.rise, .swing, .near, .soar] {
                let keys = Self.path(flight, Self.course(), 10, 14, hits: hits).keys.dropFirst().dropLast()
                #expect(!keys.isEmpty && keys.allSatisfy { k in hits.contains { abs($0.time - k.time + 10) < 1e-6 } }, "\(flight) \(beat): \(keys.map { $0.time - 10 })")
            }
        }
        #expect(Flight.drop(on: nil) == 1.8 && abs(Flight.drop(on: .steady(120)) - 2) < 0.01 && abs(Flight.drop(on: .steady(131.4)) - 1.826) < 0.01)
        for tempo in stride(from: 60.0, through: 180, by: 5) { #expect((1.35...2.35).contains(Flight.drop(on: .steady(tempo)))) }
    }

    // MARK: In a draft

    static func films(_ change: (inout World) -> Void = { _ in }) -> [Film] { (0..<3).map { n in World.outing(change).film("\(n).insv", duration: 30, seed: UInt64(n) + 1) } }

    @Test(arguments: [15.0, 30, 60], Wishes.Feel.allCases) func everyShotIsFlown(_ length: Double, _ feel: Wishes.Feel) {
        for round in 0..<3 {
            let films = Self.films(), d = DirectorTests.director(films, Wishes(length: length, feel: feel, round: round), .wide), t = d.draft(), flights = t.compactMap(\.flight)
            DirectorTests.check(t, films, d)
            #expect(abs(DirectorTests.length(t) - length) < length * 0.1 + 1.6, "\(DirectorTests.length(t))")
            #expect(flights.count == t.count && t.allSatisfy { $0.course?.goal.isEmpty == false && !$0.fromPlanet && !$0.toPlanet })
            // It opens with the planet and ends with something big, and never does the same twice in a row.
            #expect(flights.first == .land && flights.dropFirst().allSatisfy { $0 != .land } && (t.count < 3 || [.soar, .rise].contains(flights.last!)), "\(flights)")
            #expect(zip(flights, flights.dropFirst()).allSatisfy { $0 != $1 }, "\(flights)")
            #expect(Set(flights).count >= min(4, t.count - 1) && flights.count { $0 == .rise } <= 1 + t.count / 6, "\(flights)")
            #expect(zip(flights, t).allSatisfy { $1.length >= 0.75 * $0.shortest }, "\(zip(flights, t).map { "\($0) \($1.length)" })")
            // Whoever holds the camera is near enough as it is.
            for x in t where x.flight == .near { #expect(x.subject.people != [] && x.subject.people.map(\.index) != [3]) }
        }
    }

    @Test func theSkyIsForOutdoors() {
        func last(_ change: (inout World) -> Void) -> Flight? { DirectorTests.director(Self.films(change), Wishes(length: 20, feel: .lively), .wide).draft().last?.flight }
        func far(_ w: inout World) { w.people = [.init(face: World.face(1), size: 7, at: { _ in Spot(yaw: 60, pitch: -10) })] }
        #expect(last { far(&$0); $0.outdoors = 0.9 } == .soar && last { far(&$0); $0.outdoors = 0 } == .rise)
        // Those who are right there would hang upside down from the sky. So they get a planet to stand on.
        #expect(last { $0.outdoors = 0.9 } == .rise)
        let flat = DirectorTests.director(Self.films(), Wishes(length: 30, feel: .lively, planet: false), .wide).draft().compactMap(\.flight)
        #expect(!flat.contains(.land) && !flat.contains(.rise) && flat.count > 5)
    }

    /// Where nobody is, it flies over the scenery.
    @Test func worksWithoutPeople() {
        let films = Self.films { $0.people = [] }
        for feel in Wishes.Feel.allCases {
            let d = DirectorTests.director(films, Wishes(length: 30, feel: feel), .wide), t = d.draft()
            DirectorTests.check(t, films, d)
            #expect(t.count > 3 && t.allSatisfy { $0.flight != nil && $0.flight != .near && $0.subject.people.isEmpty } && Set(t.map(\.flight)).count > 2)
        }
    }

    /// So little footage that there is nothing to choose from.
    @Test func nothingToFly() {
        for view in Wishes.View.allCases { for feel in Wishes.Feel.allCases { for length in [0, 1 / 30.0, 0.2, 0.9, 2] {
            let film = World.outing().film(duration: length), d = DirectorTests.director([film], Wishes(feel: feel, view: view), .wide)
            for song in [nil, Music(.steady(120))] { #expect(d.draft(to: song).count <= 1) }
        } } }
        #expect(DirectorTests.director([], Wishes(), .wide).draft().isEmpty)
    }

    /// The view was picked for its scenery. The planet falls to whoever is there all the same, but not to the one with the camera.
    @Test func aPlanetFallsToPeople() {
        let film = World(people: [.init(face: World.face(1), size: 16, at: { _ in Spot(yaw: 100, pitch: -10) }), .init(face: World.face(2), size: 50, at: { _ in Spot(yaw: -100, pitch: -20) })]).film(duration: 30)
        let d = DirectorTests.director([film], Wishes(), .wide), view = Take(footage: film.footage.id, start: 10, end: 14.5, subject: .view(0))
        for flight in [Flight.land, .rise, .swing] {
            let c = d.flown(view, flight)!.course!
            #expect(c.height > 0 && c.goal.allSatisfy { abs(($0.spot.yaw - 100).wrapped) < 40 }, "\(flight) \(c.goal[0].spot)")
        }
        #expect(d.flown(view, .drift)!.course!.height == 0 && d.flown(view, .soar)!.course!.goal[0].spot.yaw == 0)
    }

    /// Someone so near that their head is high up.
    @Test(arguments: Flight.allCases) func headsStayOn(_ flight: Flight) {
        for shape in Shape.allCases { for (pitch, height) in [(-20.0, 30.0), (0, 50), (10, 60)] {
            var c = Self.course(pitch: pitch)
            (c.width, c.height) = (height * 0.8, height)
            let p = Self.path(flight, c, 0, 5, shape).path, top = Spot(yaw: 40, pitch: pitch + height / 2)
            // While it looks at them, that is, and not from far above.
            for t in stride(from: 0, through: 5, by: 0.1) where abs((p.aim(at: t).yaw - 40).wrapped) < 25 && p.aim(at: t).pitch > -25 {
                let at = PictureMap(p.aim(at: t), aspect: shape.aspect).point(top.direction)
                #expect(at.map { $0.y > 0.02 } == true, "\(flight) \(shape) \(pitch) \(height) at \(t): \(p.aim(at: t)) \(String(describing: at))")
            }
        } }
    }

    @Test func looksAtEverybodyAround() {
        // Two sit side by side. A shot of one has the other in it as well.
        let film = World(people: [.init(face: World.face(1), size: 14, at: { _ in Spot(yaw: -30, pitch: -10) }), .init(face: World.face(2), size: 13, at: { _ in Spot(yaw: 35, pitch: -10) })]).film(duration: 30), d = DirectorTests.director([film], Wishes(), .wide)
        let one = Take(footage: film.footage.id, start: 10, end: 14, subject: .person(Mention(footage: film.footage.id, glance: 6, index: 0)))
        for flight in [Flight.rise, .drift, .land] {
            let c = d.flown(one, flight)!.course!
            #expect(c.goal.allSatisfy { $0.spot.yaw > -28 && $0.spot.yaw < 5 }, "\(flight): \(c.goal[0].spot)")
            let a = d.clip(d.flown(one, flight)!)!.path.aim(at: flight == .land ? 13.9 : 12)
            #expect([-30.0, 35].allSatisfy { Self.shown(Spot(yaw: $0, pitch: -10), a) != nil }, "\(flight) \(a) \(c.goal[0].spot)")
        }
        // Going near is about one of them.
        #expect(d.flown(one, .near)!.course!.goal.allSatisfy { abs($0.spot.yaw + 30) < 2 })
        #expect(d.flights(for: one, from: 10, to: 14, isFirst: false) == [.rise, .swing, .near, .drift, .soar] && d.flights(for: one, from: 10, to: 14, isFirst: true).first == .land && d.flights(for: one, from: 10, to: 11.4, isFirst: true) == [.near, .drift])
    }

    /// A swing starts where they are still out of the picture, if there is anything to see there.
    @Test func swingsInFromElsewhere() {
        for (size, best) in [(10.0, 120.0), (32, -120)] {
            let f = World(people: [.init(face: World.face(1), size: size, at: { _ in Spot(yaw: 20, pitch: -15) })], beauty: { $0 == 120 ? 0.8 : $0 == -120 ? 0.5 : -0.2 }).film(duration: 30), d = DirectorTests.director([f], Wishes(), .wide)
            let take = d.flown(Take(footage: f.footage.id, start: 10, end: 14, subject: .person(Mention(footage: f.footage.id, glance: 6, index: 0))), .swing)!, c = take.course!
            #expect(c.other == best, "\(size): \(c.other!) \(c.width)")
            // The side of them that is nearer.
            let edge = Spot(yaw: 20 + (best > 0 ? 1 : -1) * c.width / 2, pitch: -15)
            #expect(Self.shown(edge, d.clip(take)!.path.aim(at: 10.2)) == nil)
        }
    }

    @Test func waysFromShotToShot() {
        let films = Self.films()
        for round in 0..<4 { for feel in Wishes.Feel.allCases {
            let d = DirectorTests.director(films, Wishes(length: 40, feel: feel, round: round), .wide), clips = d.draft().enumerated().map { d.clip($1, number: $0)! }, joins = d.joins(clips)
            for i in clips.indices.dropFirst() {
                let before = clips[i - 1].take!.flight
                #expect(before == .land ? joins[i] == .flash : before == .rise ? joins[i] == .dive : joins[i] != .roll, "\(before!) \(joins[i])")
            }
            #expect(joins.contains(.cut) || clips.count < 5)
        } }
        let none = DirectorTests.director(films, Wishes(swings: false), .wide), clips = none.draft().enumerated().map { none.clip($1, number: $0)! }
        #expect(none.joins(clips).allSatisfy { $0 == .cut })
    }

    @Test func aFlashIsWhiteForAMoment() {
        let p = ShowingTests.project(.flash), (x, y) = (Showing(p, 1), Showing(p, 2)), cut = p.clips[1].end, start = p.clips[2].start
        #expect(x.flash(at: cut) > 0.9 && y.flash(at: start) > 0.9 && x.flash(at: cut - 0.18) == 0 && y.flash(at: start + 0.18) == 0 && x.flash(at: cut - 0.08) > 0.1 && x.flash(at: cut - 0.08) < 0.6)
        #expect(Showing(p, 0).flash(at: p.clips[0].start) == 0 && Showing(p, 2).flash(at: p.clips[2].end) == 0)
        for j in Join.allCases where j != .flash { let q = ShowingTests.project(j); #expect(Showing(q, 1).flash(at: q.clips[1].end) == 0) }
    }

    // MARK: In a project

    /// A draft in a project, the way the app makes one.
    static func project(_ song: Song? = nil, _ shape: Shape = .wide, feel: Wishes.Feel = .lively, round: Int = 0) -> Project {
        let films = Self.films(), wishes = Wishes(length: 30, feel: feel, round: round), d = Director(films, Cast(films), wishes, shape)
        var p = Project(name: "Trip", shape: shape, footage: films.map(\.footage))
        p.clips = p.footage.map { Clip(footage: $0.id, start: 0, end: $0.duration) }
        if let song { p.play(song) }
        let old = p
        p.use(d.draft(to: p.music, landing: p.landing).enumerated().map { d.clip($1, number: $0)! }, for: wishes)
        p.settle(after: old)
        return p
    }

    @Test(arguments: [(Wishes.Feel.calm, 84.0), (.calm, 128), (.lively, 72), (.lively, 100), (.lively, 124), (.lively, 131.4), (.lively, 174)]) func cutsAndMovesAreOnTheBeat(_ feel: Wishes.Feel, _ tempo: Double) {
        for round in 0..<3 {
            let song = Song.steady(tempo), p = Self.project(song, feel: feel, round: round), m = p.music!, marks = m.marks(p.duration, beyond: 1)
            #expect(p.isInTime && p.clips.count > 3)
            // The planet falls when a bar begins.
            #expect(abs(p.landing - Flight.drop(on: song)) < 0.02 && song.bars.contains { abs(song.beats[$0] - m.from - p.landing) < 0.03 }, "\(p.landing)")
            var on = 0, all = 0
            for (i, c) in p.clips.enumerated() where [.rise, .swing, .near, .soar].contains(c.take!.flight!) {
                for k in c.shownKeys.dropFirst().dropLast() where c.keys.count <= 4 {
                    let t = p.time(of: k.time, in: i)
                    all += 1
                    if marks.contains(where: { abs($0.time - t) < 0.02 }) { on += 1 }
                }
            }
            #expect(all > 0 && on * 10 >= all * 8, "\(feel) \(tempo): \(on) of \(all) moves")
            let bars = p.clips.indices.dropFirst().count { i in marks.contains { $0.kind == .bar && abs($0.time - p.begins(i)) < 0.05 } }
            // Shots of one and a half bars are fine as well: then it is every other cut.
            #expect(bars >= (p.clips.count - 1) / 2, "\(bars) of \(p.clips.count - 1) cuts where a bar begins")
        }
    }

    /// About as long as you asked for, whatever the song: rather one shot less than a video that goes on and on. But every
    /// video is in it.
    @Test(arguments: [(15.0, Wishes.Feel.lively), (30, .lively), (30, .calm), (60, .lively), (60, .calm)]) func aSongDoesNotMakeItLonger(_ length: Double, _ feel: Wishes.Feel) {
        let films = (0..<4).map { n in World.outing().film("\(n).insv", duration: 40, seed: UInt64(n) + 1) }, cast = Cast(films)
        var most = 0.0, least = 0.0
        for tempo in [72.0, 84, 92, 100, 112, 124, 140, 168] { for round in 0..<2 {
            let wishes = Wishes(length: length, feel: feel, round: round), d = Director(films, cast, wishes, .wide)
            var p = Project(name: "Trip", shape: .wide, footage: films.map(\.footage))
            p.clips = p.footage.map { Clip(footage: $0.id, start: 0, end: $0.duration) }
            p.play(.steady(tempo))
            let old = p
            p.use(d.draft(to: p.music, landing: p.landing).enumerated().map { d.clip($1, number: $0)! }, for: wishes)
            p.settle(after: old)
            (most, least) = (max(most, p.duration - length), min(least, p.duration - length))
            #expect(p.isInTime && Set(p.clips.map(\.footage)).count == 4 && abs(p.duration - length) < max(2, 0.1 * length), "\(tempo), round \(round): \(p.duration) s in \(p.clips.count) shots")
        } }
        print("asked for \(length) s, \(feel): from \((10 * least).rounded() / 10) to +\((10 * most).rounded() / 10) s")
    }

    @Test func aSongThatNobodyAskedFor() throws {
        var p = Self.project(.steady(120))
        #expect(p.music?.mayChange == false)
        p.suggest(.steady(100))
        #expect(p.music?.mayChange == true && p.isInTime && p.clips.allSatisfy { $0.take?.flight != nil })
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
        p.play(.steady(90))
        #expect(p.music?.mayChange == false)
        // Files from before there were such songs.
        let song = try JSONDecoder().decode(Song.self, from: Data(#"{"name":"Old","duration":60}"#.utf8)), wishes = try JSONDecoder().decode(Wishes.self, from: Data(#"{"feel":"lively"}"#.utf8))
        #expect(song.own == nil && wishes.music && wishes.view == .wide)
        #expect(try JSONDecoder().decode(Wishes.self, from: JSONEncoder().encode(Wishes(view: .close, music: false))) == Wishes(view: .close, music: false))
    }

    @Test func aFlightFitsWhateverYouDoToTheShot() throws {
        var p = Self.project(.steady(120))
        let i = try #require(p.clips.firstIndex { $0.take?.flight == .rise || $0.take?.flight == .swing }), id = p.clips[i].id
        func change(_ what: (inout Project) -> Void) { let old = p; what(&p); p.settle(after: old) }
        func isWhole(_ c: Clip) -> Bool { abs(c.keys.first!.time - c.start) < 1e-6 && abs(c.keys.last!.time - c.end) < 1e-6 }
        #expect(p.clips.allSatisfy(isWhole))
        // Longer or shorter, faster, another song, another shape: it is a whole flight again every time.
        let ids = p.clips[i].keys.map(\.id)
        change { $0.trim(id, end: $0.clips[i].end + 1.2) }
        #expect(isWhole(p.clips[i]) && p.clips[i].take?.flight != nil && p.clips[i].keys.map(\.id) == ids && p.isInTime)
        change { $0.clips[i].speed = 1.5 }
        #expect(p.clips.allSatisfy(isWhole) && p.isInTime)
        let before = p.clips[0].keys
        change { $0.play(.steady(92)) }
        #expect(p.clips.allSatisfy(isWhole) && p.isInTime && before.map(\.time) != p.clips[0].keys.map(\.time) && abs(p.landing - Flight.drop(on: .steady(92))) < 0.02)
        let wide = p.clips[0].keys[0].aim.fov
        change { $0.shape = .tall }
        #expect(p.clips[0].keys[0].aim.fov < wide)
        change { $0.music = nil }
        #expect(p.clips.allSatisfy(isWhole) && abs(p.landing - Flight.drop) < 0.02)
        // Nothing new happens by itself.
        let calm = p
        change { _ in }
        #expect(p == calm)
        let again = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        p = again
        change { _ in }
        #expect(p == again && p.clips == calm.clips)
    }

    @Test func whatYouChangeByHandIsYours() throws {
        var p = Self.project()
        func change(_ what: (inout Project) -> Void) { let old = p; what(&p); p.settle(after: old) }
        let id = p.clips[1].id
        change { $0.clips[1].setAim(Aim(yaw: 10, pitch: 5, fov: 90), at: $0.clips[1].start + 1, reach: 0.02) }
        #expect(p.clips[1].take?.flight == nil && p.clips[1].take?.course != nil && p.clips[2].take?.flight != nil)
        let mine = p.clips[1].keys
        change { $0.trim(id, end: $0.clips[1].end - 0.4) }
        change { $0.shape = .square }
        #expect(p.clips[1].keys == mine)
        // The same for closer and wider, and for turning all of it.
        change { $0.clips[2].zoom(by: 0.9) }
        #expect(p.clips[2].take?.flight == nil)
        // Cut in two, both halves go on as if nothing had happened.
        let t = p.begins(3) + p.clips[3].length / 2, seen = stride(from: 0.0, to: p.duration, by: 0.1).map { t in p.place(at: t).map { p.clips[$0.index].path.aim(at: $0.footageTime) }! }
        change { $0.split(at: t) }
        #expect(p.clips[3].take?.flight == nil && p.clips[4].take?.flight == nil && zip(seen, stride(from: 0.0, to: p.duration, by: 0.1).map { t in p.place(at: t).map { p.clips[$0.index].path.aim(at: $0.footageTime) }! }).allSatisfy { ShowingTests.apart($0, $1) < 1e-6 })
        // A copy flies like the one it was made from.
        let n = p.clips.count - 1
        change { $0.duplicate($0.clips[n].id) }
        #expect(p.clips[n].take?.flight != nil && p.clips[n].moves(like: p.clips[n + 1]) && Set(p.clips.flatMap { $0.keys.map(\.id) }).count == p.clips.reduce(0) { $0 + $1.keys.count })
    }

    @Test func olderProjectsStayAsTheyAre() throws {
        // A shot from before there were flights.
        let old = #"{"id":"6B1E1C0A-0D6A-4B59-9E43-0B6A1F8E3C11","footage":"6B1E1C0A-0D6A-4B59-9E43-0B6A1F8E3C12","start":1,"end":4,"subject":{"planet":{}},"size":"wide","why":"view","score":0.5}"#
        let t = try JSONDecoder().decode(Take.self, from: Data(old.utf8))
        #expect(t.flight == nil && t.course == nil)
        let f = Footage(name: "A", duration: 30, frameRate: 30, hasMotion: true)
        var p = Project(name: "Old", footage: [f])
        p.clips = [Clip(footage: f.id, start: 0, end: 4, still: Aim(yaw: 10, pitch: 0, fov: 90), take: t), Clip(footage: f.id, start: 9, end: 12, take: t)]
        let before = p
        p.trim(p.clips[0].id, end: 3)
        p.settle(after: before)
        #expect(p.clips[0].still == before.clips[0].still && p.clips[0].keys.isEmpty && p.clips[1] == before.clips[1])
        // And one from a version that knows more.
        let new = old.replacingOccurrences(of: #""score""#, with: #""flight":"loop","course":{"goal":7},"score""#)
        #expect(try JSONDecoder().decode(Take.self, from: Data(new.utf8)) == t)
    }
}
