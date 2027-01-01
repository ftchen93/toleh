import Foundation
import Testing
@testable import TolehCore

@Suite struct ProjectTests {
    let footage = Footage(name: "A.insv", duration: 20, frameRate: 25, camera: "Insta360 X6", hasMotion: true)

    func sample() -> Project {
        var p = Project(name: "Trip")
        p.add(footage)
        p.add(Footage(name: "B.mp4", duration: 10, frameRate: 30))
        return p
    }

    @Test func findsTheClipAtATime() {
        var p = sample()
        p.clips[0].speed = 2
        p.trim(p.clips[1].id, start: 4)
        #expect(p.duration == 16)
        #expect(p.place(at: 3)! == (0, 6))
        #expect(p.place(at: 10)! == (1, 4))
        #expect(p.place(at: 99)! == (1, 10))
        #expect(p.time(of: 6, in: 0) == 3 && p.time(of: 5, in: 1) == 11)
        #expect(Project(name: "").place(at: 0) == nil)
        #expect(p.clips[0].steady == .turns && p.clips[1].steady == .off)
    }

    @Test func splittingChangesNothingYouSee() {
        var p = sample()
        for (t, yaw) in [(2.0, 0.0), (8, 90), (15, 20)] { p.clips[0].addKey(at: t, reach: 0.02); p.clips[0].setAim(Aim(yaw: yaw, pitch: 0), at: t, reach: 0.02) }
        let before = stride(from: 0.0, to: 30, by: 0.04).map { t in p.place(at: t).map { p.clips[$0.index].path.aim(at: $0.footageTime).yaw }! }
        let id = p.split(at: 5.013)
        #expect(id != nil && p.clips.count == 3 && p.clips[0].end == 5 && p.clips[1].start == 5 && p.clips[1].id == id)
        let after = stride(from: 0.0, to: 30, by: 0.04).map { t in p.place(at: t).map { p.clips[$0.index].path.aim(at: $0.footageTime).yaw }! }
        #expect(zip(before, after).allSatisfy { abs($0 - $1) < 1e-9 })
        #expect(p.clips[0].shownKeys.count == 1 && p.clips[1].shownKeys.count == 2)
        #expect(p.split(at: 5) == nil && p.split(at: 0) == nil && p.split(at: 30) == nil)   // Never an empty clip.
    }

    /// Changing a keyframe in one half of a clip, or in a copy, must leave the other one alone.
    @Test func everyClipHasItsOwnKeyframes() throws {
        var p = sample()
        for t in [2.0, 8, 15] { p.clips[0].addKey(at: t, reach: 0.02) }
        let ids = p.clips[0].keys.map(\.id), right = p.split(at: 5)!, copy = p.duplicate(right)!
        let shared = p
        p.tellKeysApart()
        let all = p.clips.flatMap(\.keys).map(\.id)
        #expect(all.count == 9 && Set(all).count == 9 && p.clips[0].keys.map(\.id) == ids)
        #expect(p.clips.map { $0.keys.map(\.time) } == shared.clips.map { $0.keys.map(\.time) } && p.clips.map(\.id) == shared.clips.map(\.id))
        // What is apart stays as it is.
        let once = p
        p.tellKeysApart()
        #expect(p == once)
        let (i, j) = (p.index(of: right)!, p.index(of: copy)!), key = p.clips[i].shownKeys[0].id
        #expect(p.clips.filter { c in c.keys.contains { $0.id == key } }.map(\.id) == [right])
        p.clips[i].moveKey(key, to: 10, frame: 0.04)
        #expect(p.clips[i].keys.map(\.time) == [2, 10, 15] && p.clips[j].keys.map(\.time) == [2, 8, 15] && p.clips[0].keys.map(\.time) == [2, 8, 15])
        // A project saved before this is put right when it is read.
        let read = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(shared)).clips.flatMap(\.keys)
        #expect(read.count == 9 && Set(read.map(\.id)).count == 9)
    }

    @Test func trimmingStaysInsideTheFootage() {
        var p = sample()
        let id = p.clips[0].id
        p.trim(id, start: -5, end: 50)
        #expect(p.clips[0].start == 0 && p.clips[0].end == 20)
        p.trim(id, start: 30)
        #expect(abs(p.clips[0].start - 19.96) < 1e-9)
        p.trim(id, start: 3.03, end: 1)
        #expect(p.clips[0].start == 3.04 && abs(p.clips[0].end - 3.08) < 1e-9)
    }

    @Test func orderDeleteAndDuplicate() {
        var p = sample()
        let (a, b) = (p.clips[0].id, p.clips[1].id)
        p.move(a, before: 2)
        #expect(p.clips.map(\.id) == [b, a])
        p.move(a, before: 0)
        #expect(p.clips.map(\.id) == [a, b])
        p.move(a, before: 1)
        #expect(p.clips.map(\.id) == [a, b])
        let c = p.duplicate(a)!
        #expect(p.clips.map(\.id) == [a, c, b])
        p.delete(a)
        #expect(p.footage.count == 2)
        p.delete(c)
        #expect(p.footage.map(\.name) == ["B.mp4"])
    }

    @Test func aViewWithoutKeyframesCoversTheWholeClip() {
        var c = Clip(footage: UUID(), start: 0, end: 10)
        c.setAim(Aim(yaw: 370, pitch: 5), at: 3, reach: 0.02)
        #expect(c.keys.isEmpty && c.still.yaw == 10 && c.path.aim(at: 9).pitch == 5)
        c.addKey(at: 2, reach: 0.02)
        c.setAim(Aim(yaw: 50, pitch: 0), at: 6, reach: 0.02)
        #expect(c.keys.count == 2 && c.path.aim(at: 0).yaw == 10 && c.path.aim(at: 8).yaw == 50)
        c.setAim(Aim(yaw: 55, pitch: 0), at: 6.01, reach: 0.02)   // Same frame: changes it instead of adding one.
        #expect(c.keys.count == 2 && c.keys[1].aim.yaw == 55)
    }

    @Test func turnsTheShortWayUnlessAsked() {
        var c = Clip(footage: UUID(), start: 0, end: 10)
        c.addKey(at: 0, reach: 0.02)
        c.setAim(Aim(yaw: 1100, pitch: 0), at: 5, reach: 0.02)   // Dragged round three times.
        #expect(c.keys[1].aim.yaw == 20)
        c.setAim(Aim(yaw: 170, pitch: 0), at: 8, reach: 0.02)
        c.setAim(Aim(yaw: -170, pitch: 0), at: 9, reach: 0.02)
        #expect(c.keys[3].aim.yaw == 190)
        c.turnOtherWay(to: c.keys[1].id)
        #expect(c.keys.map(\.aim.yaw) == [0, -340, -190, -170])
        c.turnOtherWay(to: c.keys[1].id)
        #expect(c.keys.map(\.aim.yaw) == [0, 20, 170, 190])
        c.setAim(Aim(yaw: -150, pitch: 0), at: 5, reach: 0.02)   // The ones after it stay the short way too.
        #expect(c.keys.map(\.aim.yaw) == [0, -150, -190, -170])
    }

    @Test func removingTheLastVisibleKeyframeStopsAllMovement() {
        var c = Clip(footage: UUID(), start: 4, end: 6)
        for (t, y) in [(1.0, 0.0), (5, 40), (9, 80)] { c.addKey(at: t, reach: 0.02); c.setAim(Aim(yaw: y, pitch: 0), at: t, reach: 0.02) }
        c = Clip(footage: c.footage, start: 4, end: 6, keys: [Key(time: 1, aim: Aim(yaw: 0, pitch: 0)), Key(time: 5, aim: Aim(yaw: 40, pitch: 0)), Key(time: 9, aim: Aim(yaw: 80, pitch: 0))])
        #expect(c.shownKeys.count == 1)
        c.removeKey(c.shownKeys[0].id)
        #expect(c.keys.isEmpty && c.path.aim(at: 4).yaw == 40 && c.path.aim(at: 6).yaw == 40)
    }

    @Test func shiftingMovesTheWholeMove() {
        var c = Clip(footage: UUID(), start: 0, end: 10, still: Aim(yaw: 170, pitch: 0, fov: 100), keys: [Key(time: 1, aim: Aim(yaw: 0, pitch: 80, fov: 60)), Key(time: 5, aim: Aim(yaw: 400, pitch: 0, fov: 100))])
        c.shift(from: Aim(yaw: 40, pitch: 0, lean: 0, fov: 100), to: Aim(yaw: -300, pitch: 20, lean: 5, fov: 50))
        #expect(c.keys.map(\.aim.yaw) == [20, 420] && c.keys.map(\.aim.pitch) == [90, 20] && c.keys.map(\.aim.fov) == [30, 50] && c.keys[0].aim.lean == 5)
        #expect(c.still.yaw == -170)
    }

    /// What directions are measured from drifts along the clip: a still view has to be put right for the moment on screen.
    @Test func measuringDirectionsAnewKeepsTheViewYouSee() {
        let later = { (a: Aim, t: Double) in Aim(yaw: a.yaw + 10 * t, pitch: a.pitch, lean: a.lean, fov: a.fov) }
        var c = Clip(footage: UUID(), start: 2, end: 10)
        c.still = Aim(yaw: 170, pitch: 5, fov: 80)
        c.turnAims(at: 6, by: later)
        #expect(c.still == Aim(yaw: 170 + 60 - 360, pitch: 5, fov: 80))
        for (t, yaw) in [(3.0, 10.0), (8, 40)] { c.addKey(at: t, reach: 0.02); c.setAim(Aim(yaw: yaw, pitch: 0), at: t, reach: 0.02) }
        c.turnAims(at: 6, by: later)
        #expect(c.keys.map(\.aim.yaw) == [40, 120])
    }

    @Test func movingAKeyframeKeepsTheOrder() {
        var c = Clip(footage: UUID(), start: 0, end: 10, keys: [1, 2, 3].map { Key(time: $0, aim: .start) })
        c.moveKey(c.keys[1].id, to: 9, frame: 0.04)
        #expect(abs(c.keys[1].time - 2.96) < 1e-9)
        c.moveKey(c.keys[1].id, to: 0, frame: 0.04)
        #expect(abs(c.keys[1].time - 1.04) < 1e-9)
        c.moveKey(c.keys[2].id, to: 99, frame: 0.04)
        #expect(c.keys[2].time == 10)
    }

    @Test func survivesSavingAndMissingFields() throws {
        var p = sample()
        p.clips[0].addKey(at: 3, reach: 0.02)
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(back == p)
        let thin = #"{"id":"\#(UUID())","name":"Old","clips":[{"id":"\#(UUID())","footage":"\#(UUID())","start":1,"end":2,"steady":"someday"}],"shape":"5:4"}"#
        let old = try JSONDecoder().decode(Project.self, from: Data(thin.utf8))
        #expect(old.shape == .tall && old.clips[0].speed == 1 && old.clips[0].steady == .turns && old.clips[0].keys.isEmpty)
    }

    @Test func sizes() {
        #expect(Shape.tall.size(short: 1080) == (1080, 1920) && Shape.post.size(short: 1080) == (1080, 1440))
        #expect(Shape.wide.size(short: 1080) == (1920, 1080) && Shape.square.size(short: 2160) == (2160, 2160))
        #expect(Shape.allCases.allSatisfy { $0.size(short: 1440).width % 2 == 0 && $0.size(short: 1440).height % 2 == 0 })
    }

    /// While a draft is being made, you can go on. What you took out by then doesn't come back.
    @Test func aDraftDoesntBringBackWhatIsGone() {
        let (a, b) = (Footage(name: "A", duration: 10, frameRate: 25), Footage(name: "B", duration: 10, frameRate: 25))
        var p = Project(name: "", footage: [a, b])
        p.add(a); p.add(b)
        let draft = [Clip(footage: a.id, start: 1, end: 3), Clip(footage: b.id, start: 2, end: 5), Clip(footage: a.id, start: 6, end: 8)]
        p.delete(p.clips[1].id)
        #expect(p.footage.map(\.id) == [a.id])
        p.use(draft, for: Wishes())
        #expect(p.clips == [draft[0], draft[2]] && p.wishes == Wishes())
        p.insert(Clip(footage: b.id, start: 0, end: 1))
        #expect(p.clips.count == 2)
        // Nothing left of it: everything stays as it is.
        let before = p
        p.use([Clip(footage: b.id, start: 2, end: 5)], for: Wishes(length: 60))
        #expect(p == before)
    }

    @Test func afterADraftTheFootageStays() throws {
        var p = sample()
        let (a, b) = (p.footage[0], p.footage[1])
        p.wishes = Wishes()
        p.clips = [Clip(footage: a.id, start: 1, end: 3), Clip(footage: a.id, start: 8, end: 9), Clip(footage: b.id, start: 2, end: 4)]
        for (f, start, place) in [(a, 5.0, 1), (b, 0.0, 3), (b, 6.0, 5), (a, 0.0, 0)] {
            let c = Clip(footage: f.id, start: start, end: start + 1)
            p.insert(c)
            #expect(p.index(of: c.id) == place, "\(p.clips.map(\.start))")
        }
        let new = Take(footage: a.id, start: 1, end: 3, subject: .planet)
        p.clips[1].take = new
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
        for c in p.clips { p.delete(c.id) }
        #expect(p.clips.isEmpty && p.footage == [a, b])
        p.clips = [Clip(footage: a.id, start: 1, end: 3), Clip(footage: b.id, start: 2, end: 4)]
        p.remove(footage: a.id)
        #expect(p.footage == [b] && p.clips.count == 1)
        // By hand, what isn't used goes.
        p.wishes = nil
        p.delete(p.clips[0].id)
        #expect(p.footage.isEmpty)
        // A clip that has just gone may still be asked about.
        #expect(p.begins(7) == 0)
    }

    @Test func closerAndWider() {
        var c = Clip(footage: UUID(), start: 0, end: 4, still: Aim(yaw: 0, pitch: 0, fov: 90), keys: [Key(time: 0, aim: Aim(yaw: 0, pitch: -90, fov: 288)), Key(time: 2, aim: Aim(yaw: 10, pitch: 0, fov: 100))])
        let before = c
        c.zoom(by: 0.8)
        #expect(c.keys.map(\.aim.fov) == [288, 80] && c.still.fov == 72)
        c.zoom(by: 1 / 0.8)
        #expect(abs(c.keys[1].aim.fov - 100) < 1e-9 && c.keys[1].aim.yaw == before.keys[1].aim.yaw)
        for _ in 0..<30 { c.zoom(by: 1.3) }
        #expect(c.keys[1].aim.fov == 200)
        for _ in 0..<30 { c.zoom(by: 0.7) }
        #expect(c.keys[1].aim.fov == Aim.fovRange.lowerBound && c.keys[0].aim.fov == 288)
    }
}

@Suite struct FollowTests {
    @Test func staysCloseWithFewKeyframes() {
        // Someone walks past, behind the camera and back, seen ten times a second with a degree or so of jitter.
        var noise = SystemRandomNumberGenerator()
        func truth(_ t: Double) -> Spot { Spot(yaw: (120 + 90 * sin(t / 4)).wrapped, pitch: -8 + 4 * sin(t)) }
        let seen = stride(from: 0.0, through: 24, by: 0.1).map { t -> Sighting in
            var s = truth(t)
            s.yaw += .random(in: -1.5...1.5, using: &noise)
            s.pitch += .random(in: -1.5...1.5, using: &noise)
            return Sighting(time: t + 100, spot: s)
        }
        let keys = Follow.keys(from: seen, aim: Aim(yaw: 480, pitch: 0, lean: 3, fov: 70))
        #expect(keys.count < 45 && keys.first!.time == 100 && abs(keys.last!.time - 124) < 1e-9)
        #expect(keys.allSatisfy { $0.aim.fov == 70 && $0.aim.lean == 3 })
        #expect(abs(keys[0].aim.yaw - 480) < 10)   // Carries on from the turn the view was on.
        let path = Path(keys: keys, still: .start)
        for s in seen { #expect(path.aim(at: s.time).spot.away(from: truth(s.time - 100)) < 3.5) }
        for (a, b) in zip(keys, keys.dropFirst()) { #expect(abs(a.aim.yaw - b.aim.yaw) < 180) }
    }

    @Test func aLongWayRoundIsFollowedAllTheWay() {
        let seen = stride(from: 0.0, through: 30, by: 0.1).map { Sighting(time: $0, spot: Spot(yaw: ($0 * 36).wrapped, pitch: 0)) }
        let keys = Follow.keys(from: seen, aim: .start)
        #expect(abs(keys.last!.aim.yaw - 1080) < 3)
        var c = Clip(footage: UUID(), start: 0, end: 40, keys: [Key(time: 35, aim: Aim(yaw: 10, pitch: 0))])
        c.replaceKeys(with: keys)
        #expect(abs(c.path.aim(at: 30).yaw - 1080) < 3 && abs(c.path.aim(at: 35).yaw - 1090) < 1e-6)
    }

    @Test func littleToGoOn() {
        #expect(Follow.keys(from: [], aim: .start).isEmpty)
        #expect(Follow.keys(from: [Sighting(time: 3, spot: Spot(yaw: 9, pitch: 1))], aim: .start).map(\.aim.yaw) == [9])
    }
}
