import Foundation
import simd
import Testing
@testable import TolehCore

/// Birds, cats and the like: what belongs together, and what becomes of it in a draft.
@Suite struct AnimalTests {
    static func flock(_ yaw: Double = 175, _ pitch: Double = -8, width: Double = 24, sure: Double = 0.95) -> Animal { Animal(.bird, spot: Spot(yaw: yaw, pitch: pitch), width: width, height: 9, sure: sure) }

    /// Three videos of an outing. In those named, there are animals.
    static func films(_ which: Set<Int> = [1], _ animals: @escaping (Double) -> [Animal] = { _ in [flock()] }, change: (inout World) -> Void = { _ in }) -> [Film] {
        FlightTests.films(change).enumerated().map { n, f in
            var f = f
            for i in f.watched.glances.indices { f.watched.glances[i].animals = which.contains(n) ? animals(f.watched.glances[i].time) : [] }
            return f
        }
    }

    // MARK: Which belong together

    @Test func aFlockStaysTheSameFlock() throws {
        // Each time other ones of it are noticed, and now and then none.
        var w = World.outing().film(duration: 40).watched
        for i in w.glances.indices {
            let t = w.glances[i].time
            w.glances[i].animals = t == 12 ? [] : [Self.flock(170 + 12 * sin(t * 2), -8 + 3 * cos(t * 3))] + (t < 20 ? [Self.flock(-40, 20, width: 6, sure: 0.7)] : []) + (t == 26 ? [Animal(.dog, spot: Spot(yaw: 20, pitch: -30), width: 10, height: 10)] : [])
        }
        let h = w.herds()
        #expect(h.count == 2 && h.allSatisfy { $0.kind == .bird } && h[0].sights.count == 19 && h[1].sights.count == 9, "\(h.map(\.sights.count))")
        // It hardly moves, wherever those are that were noticed.
        let yaws = stride(from: 0.0, through: 38, by: 0.5).compactMap { h[0].state(at: $0)?.spot.yaw }
        #expect(yaws.count == 77 && yaws.allSatisfy { abs(($0 - 170).wrapped) < 9 } && zip(yaws, yaws.dropFirst()).allSatisfy { abs(($1 - $0).wrapped) < 3.5 })
        #expect(h[1].state(at: 5)!.spot.away(from: Spot(yaw: -40, pitch: 20)) < 0.1 && h[1].state(at: 25) == nil)
        // Nobody looked, or there was nothing.
        w.glances = w.glances.map { var g = $0; g.animals = nil; return g }
        #expect(w.herds().isEmpty)
        w.glances = w.glances.map { var g = $0; g.animals = []; return g }
        #expect(w.herds().isEmpty)
    }

    @Test func aCatIsWhereItIs() throws {
        var w = World.family().film(duration: 20).watched
        for i in w.glances.indices { w.glances[i].animals = [Animal(.cat, spot: Spot(yaw: -100 + 9 * w.glances[i].time, pitch: -30), width: 14, height: 12)] }
        let h = try #require(w.herds().first)
        #expect(w.herds().count == 1)
        for t in stride(from: 0.0, through: 18, by: 0.7) { #expect(abs((h.state(at: t)!.spot.yaw - (-100 + 9 * t)).wrapped) < 1.2, "\(t)") }
    }

    // MARK: In a draft

    @Test(arguments: [15.0, 30], Wishes.Feel.allCases) func theyGetAShot(_ length: Double, _ feel: Wishes.Feel) throws {
        for round in 0..<4 { for shape in Shape.allCases {
            let films = Self.films(), d = DirectorTests.director(films, Wishes(length: length, feel: feel, round: round), shape), t = d.draft(), wild = t.filter { $0.subject.animals != nil }
            DirectorTests.check(t, films, d)
            #expect((1...max(1, t.count / 2)).contains(wild.count) && wild.allSatisfy { $0.footage == films[1].footage.id && $0.why == .animals && $0.flight != nil }, "\(t.map(\.why))")
            // The first one is for those who were there.
            #expect(t[0].flight == .land && !t[0].subject.people.isEmpty && t[0].course?.hasPeople == true)
            // And in every one of them they are really seen, in the middle and from near.
            for a in wild {
                let c = try #require(d.clip(a)), seen = stride(from: a.start, through: a.end, by: 0.1).filter { t in
                    FlightTests.shown(Spot(yaw: 175, pitch: -8), c.path.aim(at: t), shape).map { abs($0.x - 0.5) < 0.3 && abs($0.y - 0.5) < 0.3 } == true && c.path.aim(at: t).fov < 170
                }
                #expect(Double(seen.count) * 0.1 > 0.32 * a.length, "\(a.flight!) \(shape): \(seen.count) of \(Int(a.length * 10))")
            }
        } }
    }

    /// With animals everywhere there is still a place for people, also when the song is so slow that one shot has to go again.
    @Test(arguments: [15.0, 30], Wishes.Feel.allCases) func theyDoNotTakeOver(_ length: Double, _ feel: Wishes.Feel) {
        for tempo in [nil, 64.0, 90, 140] { for round in 0..<4 { for shape in [Shape.wide, .tall] {
            let films = Self.films([0, 1, 2]), d = DirectorTests.director(films, Wishes(length: length, feel: feel, round: round), shape)
            let t = d.draft(to: tempo.map { Music(.steady($0), from: 45) }, landing: 2), wild = t.map { $0.subject.animals != nil }
            #expect(!wild[0] && wild.contains(true) && wild.count { $0 } <= max(1, t.count / 2), "\(tempo ?? 0) \(shape): \(t.map(\.why))")
            // Unless that is what you ask for.
            let all = DirectorTests.director(films, Wishes(length: length, feel: feel, animals: [.bird], round: round), shape).draft()
            #expect(all.count { $0.subject.animals != nil } * 2 > all.count, "\(all.map(\.why))")
        } } }
    }

    /// Without any, every draft is what it was before anybody looked for them.
    @Test func nothingChangesWithoutThem() {
        for round in 0..<3 {
            let w = Wishes(length: 30, feel: .lively, round: round), none = FlightTests.films(), empty = Self.films([])
            func plain(_ t: [Take]) -> [String] { t.map { "\($0.start) \($0.end) \($0.why) \($0.flight!) \($0.course!.goal.map(\.spot.yaw)) \($0.course!.other ?? 0)" } }
            #expect(plain(DirectorTests.director(none, w, .wide).draft()) == plain(DirectorTests.director(empty, w, .wide).draft()))
        }
    }

    @Test func youMaySayWhatItIsAbout() {
        let films = Self.films([0, 1, 2]), cast = Cast(films)
        func draft(_ w: Wishes) -> [Take] { Director(films, cast, w, .wide).draft() }
        let birds = draft(Wishes(length: 30, feel: .lively, animals: [.bird])), few = draft(Wishes(length: 30, feel: .lively)), one = cast.people[0]
        #expect(birds.count { $0.subject.animals == .bird } * 2 > birds.count && birds.count { $0.subject.animals == .bird } > few.count { $0.subject.animals == .bird }, "\(birds.map(\.why)) \(few.map(\.why))")
        // Only this one, please.
        let hers = draft(Wishes(length: 30, feel: .lively, who: [one.portrait]))
        #expect(hers.count { $0.subject.animals != nil } <= 1 && hers.count { t in t.subject.people.contains { cast.person($0)?.id == one.id } } * 2 > hers.count)
        // They are among the angles of a moment, and among the other ideas.
        let d = Director(films, cast, Wishes(), .wide)
        #expect(d.angles(for: films[0].footage.id, from: 8, to: 12).contains { $0.subject.animals == .bird && $0.flight == .near })
        #expect(d.others(besides: []).contains { $0.subject.animals == .bird })
        for t in d.angles(for: films[0].footage.id, from: 8, to: 12) where t.subject.animals != nil { #expect(d.flights(for: t, from: 8, to: 12, isFirst: true) == Flight.allCases) }
    }

    // MARK: How the camera moves

    static func take(_ film: Film, _ flight: Flight, _ d: Director) -> Take? { d.flown(Take(footage: film.footage.id, start: 10, end: 14.5, subject: .animals(.bird, 175), why: .animals), flight) }

    /// First the birds, then those who came to see them.
    @Test func aSwingGoesFromThemToPeople() throws {
        let films = Self.films(change: { $0.people = [.init(face: World.face(1), size: 14, at: { _ in Spot(yaw: 20, pitch: -10) })] })
        for shape in Shape.allCases {
            let d = DirectorTests.director(films, Wishes(), shape)
            // Whether the shot is about the birds or about the people, it is the same.
            let person = Take(footage: films[1].footage.id, start: 10, end: 14.5, subject: .person(Mention(footage: films[1].footage.id, glance: 6, index: 0)))
            for t in [try #require(Self.take(films[1], .swing, d)), try #require(d.flown(person, .swing))] {
                let p = try #require(d.clip(t)).path, c = try #require(t.course)
                #expect(c.from != nil && c.hasPeople && FlightTests.shown(Spot(yaw: 175, pitch: -8), p.aim(at: 11), shape) != nil && FlightTests.shown(Spot(yaw: 20, pitch: -10), p.aim(at: 11), shape) == nil)
                #expect(FlightTests.shown(Spot(yaw: 20, pitch: -10), p.aim(at: 14), shape) != nil && FlightTests.shown(Spot(yaw: 175, pitch: -8), p.aim(at: 14), shape) == nil)
                #expect(p.aim(at: 11).fov < p.aim(at: 14).fov)
            }
            // Not when they have just been shown.
            #expect(d.flown(person, .swing, knowsAnimals: true)?.course?.from == nil)
        }
        // If they are right next to them, there is nothing to swing to.
        let close = AnimalTests.films(change: { $0.people = [.init(face: World.face(1), size: 14, at: { _ in Spot(yaw: 160, pitch: -10) })] })
        #expect(Self.take(close[1], .swing, DirectorTests.director(close, Wishes(), .wide)) == nil)
    }

    /// Going up from them, it turns until the people on the other side stand on top of the planet, not head down.
    @Test func nobodyHangsUpsideDown() throws {
        for yaw in [20.0, -20, -60, 60, 5] { for shape in Shape.allCases {
            let films = Self.films(change: { $0.people = [.init(face: World.face(1), size: 30, at: { _ in Spot(yaw: yaw, pitch: -10) })] }), d = DirectorTests.director(films, Wishes(), shape)
            let t = try #require(Self.take(films[1], .rise, d)), p = try #require(d.clip(t)).path, end = p.aim(at: 14.4), map = PictureMap(end, aspect: shape.aspect)
            #expect(FlightTests.shown(Spot(yaw: 175, pitch: -8), p.aim(at: 10.5), shape) != nil && end.fov > 270)
            let feet = try #require(map.point(Spot(yaw: yaw, pitch: -40).direction)), head = try #require(map.point(Spot(yaw: yaw, pitch: 10).direction))
            #expect(head.y < feet.y && feet.y < 0.5 && abs(head.x - 0.5) < 0.25, "\(yaw) \(shape): head at \(head), feet at \(feet)")
            // The short way round.
            #expect(abs(end.yaw - p.aim(at: 10).yaw) < 200)
        } }
    }

    @Test func aFlockFitsIn() throws {
        for shape in Shape.allCases { for width in [4.0, 24, 50, 80] { for detail in [9.0, 16, 25] {
            let c = Course(goal: [Sighting(time: 0, spot: Spot(yaw: 30, pitch: -8))], width: width, height: 9, detail: detail)
            var wild = c
            wild.about = .animals
            let end = FlightTests.path(.near, wild, 0, 4, shape).path.aim(at: 4)
            #expect(FlightTests.shown(Spot(yaw: 30, pitch: -8), end, shape).map { abs($0.x - 0.5) < 0.02 && abs($0.y - 0.5) < 0.15 } == true)
            #expect((76...130).contains(end.fov) && (width > 50 || [-1.0, 1].allSatisfy { FlightTests.shown(Spot(yaw: 30 + $0 * width / 2, pitch: -8), end, shape) != nil }), "\(shape) \(width) \(detail): \(end.fov)")
        } } }
    }

    // MARK: Files

    @Test func filesFromBefore() throws {
        let c = try JSONDecoder().decode(Course.self, from: Data(#"{"goal":[],"width":3,"height":4,"detail":12,"isLively":true,"toRight":false}"#.utf8))
        #expect(c.about == nil && c.from == nil && c.hasPeople)
        #expect(try JSONDecoder().decode(Wishes.self, from: Data(#"{"length":30,"feel":"calm"}"#.utf8)).animals.isEmpty)
        let films = Self.films(), d = DirectorTests.director(films, Wishes(length: 15, feel: .lively, animals: [.bird, .cat]), .wide), t = d.draft()
        #expect(t.contains { $0.subject.animals != nil } && t.contains { $0.course?.from != nil || $0.course?.about == .animals })
        #expect(try JSONDecoder().decode([Take].self, from: JSONEncoder().encode(t)) == t && JSONDecoder().decode(Wishes.self, from: JSONEncoder().encode(d.wishes)) == d.wishes)
        let g = Glance(time: 1, animals: [Self.flock()])
        #expect(try JSONDecoder().decode(Glance.self, from: JSONEncoder().encode(g)) == g)
        #expect(try JSONDecoder().decode(Glance.self, from: Data(#"{"time":1,"people":[],"vistas":[],"outdoors":0.5,"light":0.5}"#.utf8)).animals == nil)
    }
}
