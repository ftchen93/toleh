import Foundation
import simd
import Testing
@testable import TolehCore

/// Changing by hand what a draft has planned.
@Suite struct RetouchTests {
    /// A shot of a draft, 4 seconds long, from second 5 on.
    static func shot(_ flight: Flight, _ course: Course = FlightTests.course(-90, pitch: -18, from: 5, to: 9), _ shape: Shape = .wide, to end: Double = 9, speed: Double = 1) -> Clip {
        let move = flight.keys(course, from: 5, to: end, speed: speed, in: shape)
        return Clip(footage: UUID(), start: 5, end: end, speed: speed, still: move.still, keys: move.keys, take: Take(footage: UUID(), start: 5, end: end, subject: .view(0), flight: flight, course: course))
    }
    static let frame = 1 / 30.0, reach = 0.6 / 30
    static let birds = Spot(yaw: -178, pitch: -7)

    /// The fastest turn between two moments, in degrees a second.
    static func fastest(_ c: Clip, _ from: Double, _ to: Double) -> Double { stride(from: from + 0.02, to: to - 0.02, by: 0.02).map { FlightTests.turning(c.path, $0) }.max() ?? 0 }
    static func same(_ a: Aim, _ b: Aim, _ slack: Double = 1e-6) -> Bool { ShowingTests.apart(a, b) < slack }

    /// Somebody turns to the birds and goes near. Then the shot is about the birds, up to its end.
    @Test(arguments: [Flight.near, .drift, .rise]) func whoTurnsToTheBirdsStaysThere(_ flight: Flight) {
        for speed in [1.0, 0.25, 2] {
            var c = Self.shot(flight, speed: speed)
            let plan = c.path
            c.setAim(Aim(yaw: -167, pitch: -8, fov: 165), at: 5.6, reach: Self.reach)
            // A little later, as a hand does it: that isn't another keyframe, but the same one.
            c.setAim(Aim(yaw: -167, pitch: -8, fov: 183), at: 5.624, reach: Self.reach)
            #expect(c.keys.count { abs($0.time - 5.61) < 0.1 } == 1 && Self.same(c.path.aim(at: 5.624), Aim(yaw: -167, pitch: -8, fov: 183)))
            let mid = 5.0 + (flight == .rise ? 1.2 : 2.4)
            c.setAim(Aim(yaw: Self.birds.yaw, pitch: Self.birds.pitch, fov: 80), at: mid, reach: Self.reach)
            #expect(Self.same(c.path.aim(at: mid), Aim(yaw: Self.birds.yaw, pitch: Self.birds.pitch, fov: 80)))
            for t in stride(from: mid, through: flight == .rise ? mid + 0.3 : 9, by: 0.1) {
                let a = c.path.aim(at: t)
                #expect(Spot(yaw: a.yaw, pitch: a.pitch).away(from: Self.birds) < 20 && a.fov < 125, "\(flight) \(speed)× at \(t): \(a)")
            }
            // It never whips, neither on the way there nor after that.
            #expect(Self.fastest(c, 5, flight == .rise ? mid + 0.3 : 9) * speed < 90, "\(flight) \(speed)×: \(Self.fastest(c, 5, 9))")
            // The shot begins where they are, as there is hardly any time to turn there. In slow motion there is.
            #expect((abs((c.path.aim(at: 5).yaw + 167).wrapped) < 25) == (speed > 0.7), "\(speed)×: \(c.path.aim(at: 5))")
            if flight == .rise {
                let a = c.path.aim(at: 9), b = plan.aim(at: 9)
                #expect(a.fov == b.fov && a.pitch == b.pitch && abs((a.yaw - b.yaw + 88).wrapped) < 30, "still a planet, with the birds on top of it: \(a), planned \(b)")
            }
        }
    }

    /// What a shot goes to later isn't what it is about now.
    @Test func aSwingHasTwoEnds() {
        let c = Self.shot(.swing, FlightTests.course(40, from: 5, to: 9, other: -130)), plan = c.path
        var early = c, late = c
        early.setAim(Aim(yaw: -90, pitch: 10, fov: 100), at: 5.4, reach: Self.reach)
        #expect(Self.same(early.path.aim(at: 9), plan.aim(at: 9)) && Self.same(early.path.aim(at: 8), plan.aim(at: 8)) && Self.same(early.path.aim(at: 5.4), Aim(yaw: -90, pitch: 10, fov: 100)))
        #expect(Self.fastest(early, 5, 9) < 300)
        late.setAim(Aim(yaw: 100, pitch: -10, fov: 90), at: 8.5, reach: Self.reach)
        #expect(Self.same(late.path.aim(at: 5), plan.aim(at: 5)) && Self.same(late.path.aim(at: 5.8), plan.aim(at: 5.8), 3) && abs((late.path.aim(at: 9).yaw - 100).wrapped) < 3 && late.path.aim(at: 9).fov < 95)
        #expect(late.path.aim(at: 7.7).fov < 110 && abs((late.path.aim(at: 7.7).yaw - 100).wrapped) < 4, "it arrives there: \(late.path.aim(at: 7.7))")
        // On the way it belongs to the nearer end, which goes along. So the turn doesn't get much quicker, and what you turned to stays
        // in the picture for a while: before it leaves, or when it gets there.
        for (t, isEarly) in [(6.1, true), (6.4, true), (7.2, false), (7.5, false)] { for by in [-60.0, 60] {
            var mid = c
            let was = plan.aim(at: t), new = Aim(yaw: was.yaw + by, pitch: was.pitch, fov: was.fov)
            mid.setAim(new, at: t, reach: Self.reach)
            let (first, end) = (mid.path.aim(at: 5.85).yaw - plan.aim(at: 5.85).yaw, mid.path.aim(at: 9).yaw - plan.aim(at: 9).yaw)
            #expect(Self.same(mid.path.aim(at: t), new) && abs((isEarly ? first : end).wrapped - by) < 3 && abs((isEarly ? end : first).wrapped) < 6, "\(t) by \(by): \(first), \(end)")
            #expect(Self.fastest(mid, 5, 9) < Self.fastest(c, 5, 9) + 130, "\(t) by \(by): \(Self.fastest(mid, 5, 9)), \(Self.fastest(c, 5, 9)) before")
        } }
    }

    /// Turning the planet doesn't turn those away to whom it falls, and it still whirls round.
    @Test func aPlanetIsAThingOfItsOwn() {
        let c = Self.shot(.land), plan = c.path
        var top = c
        let was = plan.aim(at: 6.2)
        top.setAim(Aim(yaw: was.yaw + 30, pitch: was.pitch, fov: 280), at: 6.2, reach: Self.reach)
        #expect(Self.same(top.path.aim(at: 9), plan.aim(at: 9)) && abs((top.path.aim(at: 9).yaw - top.path.aim(at: 5).yaw) - (plan.aim(at: 9).yaw - plan.aim(at: 5).yaw)) < 361)
        let turned = stride(from: 5.0, to: 6.8, by: 0.02).reduce(0) { $0 + abs(top.path.aim(at: $1 + 0.02).yaw - top.path.aim(at: $1).yaw) }
        #expect(turned > 600, "\(turned)")
        // Once it falls, it is about where it lands: over there now, and seen as it would have been.
        let fall = c.keys.last { $0.aim.isFarOff }!.time, ground = c.keys.first { $0.time > fall }!.time
        for by in [-85.0, -20, 20, 85] {
            var turned = c
            let t = fall + 0.45 * (ground - fall), a = plan.aim(at: t)
            #expect(a.isFarOff && t - fall > 0.15)
            turned.setAim(Aim(yaw: a.yaw + by, pitch: a.pitch, fov: a.fov), at: t, reach: Self.reach)
            for at in [8.4, 9] { let (x, y) = (turned.path.aim(at: at), plan.aim(at: at)); #expect(abs((x.yaw - y.yaw - by).wrapped) < 1 && abs(x.pitch - y.pitch) < 1 && abs(x.fov - y.fov) < 2, "\(by) at \(at): \(x), \(y)") }
        }
        // Down on the ground the planet stays as it was. If it has only just landed, it falls to the right place at once.
        var late = Self.shot(.land, to: 12), soon = c
        let long = late.path
        late.setAim(Aim(yaw: 0, pitch: -10, fov: 100), at: 11, reach: Self.reach)
        #expect(Self.same(late.path.aim(at: 6), long.aim(at: 6)) && Self.same(late.path.aim(at: 5), long.aim(at: 5)) && abs(late.path.aim(at: 12).yaw.wrapped) < 1)
        let down = c.keys[c.keys.count - 2].time
        soon.setAim(Aim(yaw: 0, pitch: -10, fov: 100), at: down + 0.25, reach: Self.reach)
        #expect(Self.same(soon.path.aim(at: 9), Aim(yaw: 0, pitch: -10, fov: soon.path.aim(at: 9).fov), 1) && abs((soon.path.aim(at: down + 0.02).yaw).wrapped) < 3)
        #expect(soon.path.aim(at: 5).fov == plan.aim(at: 5).fov && soon.path.aim(at: 5).pitch == plan.aim(at: 5).pitch)
    }

    @Test func yourOwnKeyframesNeverMove() {
        var c = Self.shot(.near)
        c.setAim(Aim(yaw: 100, pitch: 20, fov: 90), at: 8, reach: Self.reach)
        c.setAim(Aim(yaw: 0, pitch: 0, fov: 70), at: 6.5, reach: Self.reach)
        #expect(Self.same(c.path.aim(at: 8), Aim(yaw: 100, pitch: 20, fov: 90)))
        let after = c.path.aim(at: 9)
        c.setAim(Aim(yaw: 60, pitch: 0, fov: 70), at: 6.5, reach: Self.reach)
        #expect(Self.same(c.path.aim(at: 8), Aim(yaw: 100, pitch: 20, fov: 90)) && Self.same(c.path.aim(at: 9), after))
        // One that you have moved in time is yours as well.
        var d = Self.shot(.near)
        let was = d
        d.moveKey(d.keys.last!.id, to: 8.5, frame: Self.frame)
        d.letGo(after: was)
        let mine = d.path.aim(at: 8.6)
        d.setAim(Aim(yaw: 0, pitch: 0, fov: 70), at: 6, reach: Self.reach)
        #expect(Self.same(d.path.aim(at: 8.6), mine))
    }

    /// However you get there: all that counts is where you let go.
    @Test func aDragIsOneChange() {
        for flight in Flight.allCases {
            let c = Self.shot(flight), t = 6.7, start = c.path.aim(at: t), end = Aim(yaw: start.yaw - 80, pitch: 12, lean: 4, fov: 45)
            var once = c, slowly = c
            once.setAim(end, at: t, reach: Self.reach, since: c)
            for k in 0...40 {
                let f = Double(k) / 40, far = 1 + 0.6 * sin(f * .pi)
                slowly.setAim(Aim(yaw: start.yaw + (end.yaw - start.yaw) * f * far, pitch: start.pitch + (12 - start.pitch) * f * far, lean: 4 * f, fov: start.fov * pow(45 / start.fov, f)), at: t, reach: Self.reach, since: c)
                slowly.take?.flight = nil
            }
            #expect(stride(from: 5, through: 9, by: 0.1).allSatisfy { Self.same(once.path.aim(at: $0), slowly.path.aim(at: $0)) } && once.keys.map(\.time) == slowly.keys.map(\.time), "\(flight)")
            // And back again.
            slowly.setAim(start, at: t, reach: Self.reach, since: c)
            #expect([5.0, 9].allSatisfy { Self.same(slowly.path.aim(at: $0), c.path.aim(at: $0)) }, "\(flight)")
            #expect(Set(slowly.keys.map(\.id)).count == slowly.keys.count && zip(slowly.keys, slowly.keys.dropFirst()).allSatisfy { $0.time < $1.time })
        }
    }

    /// The view jumps at a keyframe because you want it to. What is before the jump isn't what is after it.
    @Test func aJumpStays() {
        var c = Clip(footage: UUID(), start: 0, end: 10, keys: [Key(time: 0, aim: Aim(yaw: 0, pitch: 0)), Key(time: 4, aim: Aim(yaw: 30, pitch: 0), move: .cut), Key(time: 5, aim: Aim(yaw: 90, pitch: 0)), Key(time: 8, aim: Aim(yaw: 95, pitch: 0))])
        c.setAim(Aim(yaw: 35, pitch: 0), at: 4.95, reach: Self.reach)
        #expect(c.path.aim(at: 4.96).yaw == 35 && c.path.aim(at: 5).yaw == 90 && c.path.aim(at: 4.5).yaw == 30 && c.keys.count == 5)
        c.setAim(Aim(yaw: 80, pitch: 0), at: 5.05, reach: Self.reach)
        #expect(c.path.aim(at: 4.96).yaw == 35 && c.path.aim(at: 5.05).yaw == 80 && c.keys.count == 5)
    }

    /// Those without a flight, near to somebody, go along just as well.
    @Test func closeShotsGoAlong() throws {
        let films = [World.family().film(duration: 60, seed: 5)], d = DirectorTests.director(films, Wishes(length: 15, view: .close, planet: false)), take = try #require(d.draft().first { !$0.subject.people.isEmpty && $0.length > 2.5 })
        var c = try #require(d.clip(take))
        let mid = (c.start + c.end) / 2, plan = c.path, turned = Aim(yaw: plan.aim(at: mid).yaw + 100, pitch: 10, fov: 60)
        c.setAim(turned, at: mid, reach: Self.reach)
        #expect(abs((c.path.aim(at: c.end).yaw - plan.aim(at: c.end).yaw - 100).wrapped) < 1e-6 && Self.same(c.path.aim(at: mid), turned))
    }

    @Test func itIsKept() throws {
        var c = Self.shot(.near)
        c.setAim(Aim(yaw: 0, pitch: 0, fov: 70), at: 6.5, reach: Self.reach)
        c.take?.flight = nil
        let again = try JSONDecoder().decode(Clip.self, from: JSONEncoder().encode(c))
        #expect(again == c && c.keys.contains { $0.part != nil })
        var (x, y) = (c, again)
        for k in [\Clip.self] { x[keyPath: k].setAim(Aim(yaw: 50, pitch: 0, fov: 70), at: 7, reach: Self.reach); y[keyPath: k].setAim(Aim(yaw: 50, pitch: 0, fov: 70), at: 7, reach: Self.reach) }
        #expect(x.path.aim(at: 9) == y.path.aim(at: 9) && abs(x.path.aim(at: 9).yaw - 50) < 1)
        // From before anybody made a note of it: those are all taken for yours.
        #expect(try JSONDecoder().decode(Key.self, from: Data(#"{"id":"6B1E1C0A-0D6A-4B59-9E43-0B6A1F8E3C11","time":1,"aim":{"yaw":1,"pitch":2,"lean":0,"fov":90},"move":"smooth"}"#.utf8)).part == nil)
    }

    // MARK: In a project

    /// A video from an earlier version, which planned the same flights in another way.
    static func older(_ song: Song? = nil) -> Project {
        var p = FlightTests.project(song)
        for i in p.clips.indices { let c = p.clips[i]; p.clips[i].take((c.still, c.keys.map { var k = $0; k.aim.pitch += 3; k.aim.fov *= 0.97; return k })) }
        return p
    }

    /// A video that you are happy with stays as it is, whatever a newer version would make of it.
    @Test func whatYouDoNotTouchStaysAsItIs() {
        for song in [nil, Song.steady(120)] {
            let p = Self.older(song)
            func change(_ what: (inout Project) -> Void) -> Project { var q = p; what(&q); q.settle(after: p); return q }
            for q in [change { _ in }, change { $0.name = "B" }, change { $0.mood = .vivid }, change { $0.clips[1].light.lift = 0.5 }, change { $0.clips[1].volume = 0.3 }, change { $0.music?.volume = 0.2 }] { #expect(q.clips.map(\.keys) == p.clips.map(\.keys)) }
            // One shot changed by hand: that one, and no other.
            let one = change { $0.clips[1].setAim(Aim(yaw: 0, pitch: 0, fov: 80), at: $0.clips[1].start + 1.5, reach: Self.reach) }
            #expect(one.clips[1].take?.flight == nil && one.clips.indices.allSatisfy { $0 == 1 || one.clips[$0] == p.clips[$0] })
            // A shot that gets another length is planned anew. The others only if other beats come while they show.
            let n = p.clips.count - 1, last = change { $0.trim($0.clips[n].id, end: $0.clips[n].end - 0.5) }
            #expect(last.clips[n].keys != p.clips[n].keys && last.clips.dropLast().map(\.keys) == p.clips.dropLast().map(\.keys))
            #expect(change { $0.shape = .tall }.clips.indices.allSatisfy { i in !change { $0.shape = .tall }.clips[i].moves(like: p.clips[i]) })
        }
    }

    /// Whatever you do to a shot, the rest of it is still known to be planned.
    @Test func goesOnKnowingWhatWasPlanned() {
        var p = FlightTests.project()
        func change(_ what: (inout Project) -> Void) { let old = p; what(&p); p.settle(after: old) }
        let i = p.clips.firstIndex { $0.take?.flight == .drift || $0.take?.flight == .near }!, t = p.clips[i].start + 0.5 * (p.clips[i].end - p.clips[i].start)
        // Pinned first, then cut in two.
        change { $0.clips[i].addKey(at: t - 0.4, reach: Self.reach) }
        #expect(p.clips[i].take?.flight == nil && p.clips[i].keys.count { $0.part == nil } == 1)
        change { $0.split(at: $0.begins(i) + 0.5 * $0.clips[i].length + 0.3) }
        let end = p.clips[i + 1].path.aim(at: p.clips[i + 1].end)
        change { $0.clips[i + 1].setAim(Aim(yaw: end.yaw + 90, pitch: 0, fov: 80), at: $0.clips[i + 1].start + 0.2, reach: Self.reach) }
        #expect(abs((p.clips[i + 1].path.aim(at: p.clips[i + 1].end).yaw - end.yaw).wrapped) > 60)
        // All of it closer, and then one moment of it somewhere else.
        var q = FlightTests.project()
        let old = q
        q.clips[i].zoom(by: 0.9)
        q.settle(after: old)
        #expect(q.clips[i].take?.flight == nil && q.clips[i].keys.allSatisfy { $0.part != nil })
    }
}
