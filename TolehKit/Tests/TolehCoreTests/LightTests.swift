import Foundation
import simd
import Testing
@testable import TolehCore

@Suite struct LightTests {
    /// Skin in ordinary light, as bright as it should be.
    static let skin = SIMD3(0.68, 0.51, 0.43)

    /// A picture with as much of every brightness between two.
    static func glimpse(_ from: Double, _ to: Double, shade: SIMD3<Double>? = SIMD3(0.2, 0.2, 0.2), faces: [SIMD3<Double>] = [], colour: Double? = 0.4) -> Glimpse {
        Glimpse(steps: (0..<128).map { let v = (Double($0) + 0.5) / 128; return v > from && v < to ? 10 : 0 }, shade: shade, faces: faces, colour: colour)
    }
    static func light(_ g: Glimpse...) -> Light { Light(for: g) }

    @Test func goodFootageIsLeftAlone() {
        for g in [Self.glimpse(0, 1), Self.glimpse(0, 1, faces: [Self.skin]), Self.glimpse(0, 1, shade: nil, faces: [Self.skin, Self.skin * 0.9], colour: nil)] {
            let l = Self.light(g)
            #expect(l.black < 0.01 && l.white > 0.99 && abs(l.lift) < 0.1 && l.warmth == 0 && l.tint == 0 && l.colour == 0 && l.rescue == 0, "\(l)")
        }
        #expect(Light(for: []) == Light() && Light(for: [Glimpse(steps: [])]) == Light() && Self.light(Self.glimpse(2, 3)) == Light())
    }

    @Test func dimFootageGetsBrighterButNightStaysNight() {
        /// What becomes of a brightness, as in the shader.
        func shown(_ v: Double, _ l: Light) -> Double { let x = (v - l.black) / (l.white - l.black), s = exp2(l.lift); return s * x / (1 + (s - 1) * x) }
        let tops = [0.7, 0.55, 0.4, 0.25, 0.1], lights = tops.map { Self.light(Self.glimpse(0, $0)) }, middles = zip(tops, lights).map { shown($0 / 2, $1) }, gains = zip(tops, middles).map { $1 / ($0 / 2) }
        #expect(lights.allSatisfy { $0.lift >= 0 && $0.lift <= 1.8 && $0.white >= 0.66 })
        // The darker it was, the more is done about it. But what was darker still is.
        #expect(zip(gains, gains.dropFirst()).allSatisfy { $1 > $0 } && gains[0] > 1.3 && gains[4] > 3, "\(gains)")
        #expect(zip(middles, middles.dropFirst()).allSatisfy { $1 < $0 } && middles[4] < 0.25, "\(middles)")
        // Too bright is put right as well, but only a little: what is white stays white.
        let bright = Self.light(Self.glimpse(0.5, 1))
        #expect(bright.lift < -0.1 && bright.lift >= -0.5)
    }

    @Test func hazeGetsItsDepthBack() {
        let l = Self.light(Self.glimpse(0.08, 0.8))
        #expect(l.black > 0.06 && l.black < 0.08 && abs(l.white - 0.8 / 0.97) < 0.02, "\(l)")
        #expect(Self.light(Self.glimpse(0.4, 0.8)).black == 0.1)   // Fog is fog.
    }

    @Test func peopleComeBeforeTheSky() {
        let sky = Self.light(Self.glimpse(0.1, 1)), dark = Self.light(Self.glimpse(0.1, 1, faces: [Self.skin * 0.4])), fine = Self.light(Self.glimpse(0.1, 1, faces: [Self.skin]))
        #expect(dark.lift > sky.lift + 0.5 && dark.lift > fine.lift + 0.5 && abs(fine.lift) < 0.15, "\(sky.lift) \(dark.lift) \(fine.lift)")
        // One bad picture out of three doesn't decide it.
        let one = Self.light(Self.glimpse(0.1, 1, faces: [Self.skin]), Self.glimpse(0.1, 1, faces: [Self.skin]), Self.glimpse(0.1, 1, faces: [Self.skin * 0.2]))
        #expect(abs(one.lift) < 0.15)
    }

    @Test func colouredLightIsPutRightWhereFacesAndTheRestAgree() {
        // A cloudy day: everything is a little blue. And a lamp: everything is yellow.
        let cold = SIMD3(0.8, 1, 1.3), warm = SIMD3(1.35, 1, 0.6)
        func light(_ shade: SIMD3<Double>, _ face: SIMD3<Double>) -> Light { Self.light(Self.glimpse(0, 1, shade: shade * 0.2, faces: [Self.skin * face])) }
        let c = light(cold, cold), w = light(warm, warm)
        #expect(c.warmth > 0.1 && c.warmth <= 0.4 && w.warmth < -0.1 && w.warmth >= -0.4 && c.rescue == 0, "\(c) \(w)")
        #expect(c.gains.x > c.gains.z && w.gains.x < w.gains.z)
        // A blue visor in white light, and ordinary faces in front of a blue wall.
        for l in [light(.one, cold), light(cold, .one)] { #expect(l.warmth == 0 && l.tint == 0 && l.rescue == 0, "\(l)") }
        // Without anybody there is no telling a blue room from blue light.
        let nobody = Self.light(Self.glimpse(0, 1, shade: cold * 0.2))
        #expect(nobody.warmth == 0 && nobody.tint == 0)
        #expect(abs(light(SIMD3(0.7, 1, 3), SIMD3(0.8, 1, 3)).warmth) <= 0.4)
    }

    @Test func anAquariumGivesFacesTheirRedBack() {
        let water = SIMD3(0.35, 1, 1.4)
        let nobody = Self.light(Self.glimpse(0, 0.5, shade: water * 0.15)), someone = Self.light(Self.glimpse(0, 0.5, shade: water * 0.15, faces: [Self.skin * water * 0.3]))
        #expect(nobody.rescue > 0.5 && nobody.rescue <= 0.6 && someone.rescue >= nobody.rescue && someone.rescue <= 0.6 && someone.warmth == 0 && someone.tint == 0, "\(nobody) \(someone)")
        #expect(Self.light(Self.glimpse(0, 1, shade: SIMD3(0.18, 0.2, 0.22), faces: [Self.skin])).rescue == 0)
    }

    @Test func aGreyDayGetsItsColourBack() {
        #expect(Self.light(Self.glimpse(0, 1, colour: 0.05)).colour == 0.6 && abs(Self.light(Self.glimpse(0, 1, colour: 0.2)).colour - 0.3) < 1e-9)
        #expect(Self.light(Self.glimpse(0, 1, colour: 0.3)).colour < 1e-9 && Self.light(Self.glimpse(0, 1, colour: nil)).colour == 0)
    }

    @Test func clipsOfOneVideoAgree() {
        let (a, b) = (UUID(), UUID()), lights = [Light(lift: 1, warmth: 0.4), Light(lift: 0.2, warmth: 0, colour: 0.5), Light(lift: -0.4, warmth: -0.3)], got = Light.agreed(lights, [a, a, b])
        #expect(got.count == 3 && got[2] == lights[2])
        // Colours have to match, or you see it at once. Brightness less so: one may be in the shade.
        #expect(abs(got[0].warmth - got[1].warmth) < 0.1 && got[0].lift - got[1].lift > 0.4 && got[0].lift < 1)
        #expect(abs(got[0].warmth + got[1].warmth - 0.4) < 1e-9 && abs(got[0].lift + got[1].lift - 1.2) < 1e-9)
        #expect(Light.agreed([], []).isEmpty)
    }

    @Test func aTintChangesNoBrightness() {
        for w in stride(from: -1.0, through: 1, by: 0.5) { for t in stride(from: -1.0, through: 1, by: 0.5) {
            let g = Light(warmth: w, tint: t).gains
            #expect(abs(simd_dot(g, SIMD3(0.2126, 0.7152, 0.0722)) - 1) < 1e-9 && g.min() > 0)
            #expect(w <= 0 || t != 0 || g.x > g.z)
        } }
        #expect(Light().gains == .one)
        let a = Light(black: 0.1, white: 0.8, lift: 1, warmth: 0.4, tint: -0.2, colour: 0.6, rescue: 0.5)
        #expect(Light().mixed(with: a, 0) == Light() && a.mixed(with: a, 0.3) == a && abs(Light().mixed(with: a, 0.5).lift - 0.5) < 1e-9 && abs(Light().mixed(with: a, 0.5).white - 0.9) < 1e-9)
    }

    @Test func onlyThePlainLookDoesNothing() {
        for m in Mood.allCases {
            let r = m.recipe
            #expect((r.contrast + abs(r.colour) + r.clarity + r.sharpness + r.corners + r.fade + simd_length(r.dark) + simd_length(r.bright) == 0) == (m == .plain))
            #expect((0...1).contains(r.contrast) && (0...1).contains(r.clarity) && (0...1).contains(r.sharpness) && r.corners < 0.4 && r.fade < 0.1)
        }
        #expect(Mood.usual != .plain)
    }
}

@Suite struct ShowingTests {
    static let a = Footage(name: "A.insv", duration: 20, frameRate: 25, hasMotion: true), b = Footage(name: "B.insv", duration: 20, frameRate: 25, hasMotion: true)

    /// Three clips: the second goes on where the first ends, from another angle. The third is from elsewhere.
    static func project(_ join: Join, speed: Double = 1, length: Double = 4) -> Project {
        var p = Project(name: "Joined", footage: [a, b])
        p.clips = [Clip(footage: a.id, start: 2, end: 2 + length, speed: speed, still: Aim(yaw: 170, pitch: -10, lean: 5, fov: 70), join: join, light: Light(lift: 1)),
                   Clip(footage: a.id, start: 2 + length, end: 2 + 2 * length, speed: speed, still: Aim(yaw: -100, pitch: 20, fov: 100), join: join, light: Light(lift: 0)),
                   Clip(footage: b.id, start: 1, end: 1 + length, speed: speed, still: Aim(yaw: 0, pitch: 0, fov: 90), join: join, light: Light(lift: -1))]
        return p
    }
    /// How far apart two views are, in degrees, with lean and width.
    static func apart(_ a: Aim, _ b: Aim) -> Double {
        let r = simd_quatd(a.rotation.transpose * b.rotation).angle
        return min(r, 2 * .pi - r).degrees + abs(a.fov - b.fov)
    }

    @Test(arguments: Join.allCases) func awayFromTheCutNothingChanges(_ join: Join) {
        for speed in [1.0, 4, 0.5] {
            let p = Self.project(join, speed: speed, length: 6), reach = join.half * speed
            for (i, c) in p.clips.enumerated() {
                let s = Showing(p, i)
                for t in stride(from: c.start + reach + 0.001, through: c.end - reach - 0.001, by: 0.05) { #expect(s.aim(at: t) == c.path.aim(at: t) && s.light(at: t) == c.light && s.sweep(at: t, frame: 1 / 30.0) == nil) }
                // Nothing comes before the first one, or after the last.
                if i == 0 { #expect(s.aim(at: c.start) == c.still && s.light(at: c.start) == c.light) }
                if i == 2 { #expect(s.aim(at: c.end) == c.still && s.light(at: c.end) == c.light) }
                if join == .cut { #expect(s.aim(at: c.start) == c.still && s.aim(at: c.end) == c.still && s.light(at: c.end) == c.light) }
            }
        }
    }

    /// Two views of the same moment: the camera really turns from the one to the other, and there is no cut to see.
    @Test(arguments: [Join.swing, .roll]) func oneTurnOfTheCamera(_ join: Join) {
        let p = Self.project(join), (x, y) = (Showing(p, 0), Showing(p, 1)), cut = p.clips[0].end
        #expect(Self.apart(x.aim(at: cut), y.aim(at: cut)) < 1e-6, "\(x.aim(at: cut)) \(y.aim(at: cut))")
        #expect(x.light(at: cut) == y.light(at: cut) && abs(x.light(at: cut).lift - 0.5) < 1e-9)
        // All the way it goes one way round, the short one, and never jumps.
        var before = x.aim(at: cut - 0.5), whole = 0.0
        for t in stride(from: cut - 0.5, through: cut + 0.5, by: 0.01) {
            let now = (t <= cut ? x : y).aim(at: t), step = (now.yaw - before.yaw).wrapped
            #expect(step > -1e-9 && Self.apart(before, now) < 25, "\(t): \(before) \(now)")
            whole += step
            before = now
        }
        #expect(abs(whole - 90) < 0.01, "\(whole)")
    }

    /// Elsewhere both halves move the same way, so that it looks like one turn.
    @Test func whateverGoesOutComesIn() {
        for join in [Join.swing, .roll] {
            let p = Self.project(join), (x, y) = (Showing(p, 1), Showing(p, 2)), (out, into) = (p.clips[1], p.clips[2])
            let leaving = (x.aim(at: out.end).yaw - x.aim(at: out.end - 0.05).yaw).wrapped, coming = (y.aim(at: into.start + 0.05).yaw - y.aim(at: into.start).yaw).wrapped
            #expect(leaving * coming > 0 && abs(leaving) > 5 && abs(abs(leaving) - abs(coming)) < 1, "\(join) \(leaving) \(coming)")
            let lean = (x.aim(at: out.end).lean - out.still.lean, y.aim(at: into.start).lean - into.still.lean)
            #expect(join == .roll ? abs(abs(lean.0) - 180) < 1e-9 && lean.0 == -lean.1 : lean.0 == 0 && lean.1 == 0)
        }
        let p = Self.project(.dive), (x, y) = (Showing(p, 1), Showing(p, 2)), end = x.aim(at: p.clips[1].end), start = y.aim(at: p.clips[2].start)
        #expect(end.fov < 50 && end.yaw == -100 && start.fov > 150 && start.yaw == 0)
        for i in 0..<3 { for t in stride(from: p.clips[i].start, through: p.clips[i].end, by: 0.02) { #expect(Aim.fovRange.contains(Showing(p, i).aim(at: t).fov)) } }
    }

    @Test func aShortClipIsStillSeen() {
        for length in [0.04, 0.2, 0.6] { for join in Join.allCases {
            let p = Self.project(join, length: length), s = Showing(p, 1), mid = p.clips[1].start + length / 2
            #expect(s.aim(at: mid) == p.clips[1].still && s.light(at: mid) == p.clips[1].light)
            #expect(s.fades.in + s.fades.out <= length * 0.67 + 1e-9)
        } }
    }

    /// Slow moves are sharp, quick ones are blurred as in a real camera.
    @Test func onlyQuickTurnsAreBlurred() throws {
        let p = Self.project(.swing), s = Showing(p, 0), end = p.clips[0].end, frame = 1 / 30.0
        let quick = try #require(s.sweep(at: end - 0.02, frame: frame)), slow = s.sweep(at: end - 0.25, frame: frame)
        #expect(slow == nil && (quick.to.yaw - quick.from.yaw) > 2 && (quick.to.yaw - quick.from.yaw) < 12)
        // Twice as many frames a second are half as long.
        let half = try #require(s.sweep(at: end - 0.02, frame: frame / 2))
        #expect(abs((half.to.yaw - half.from.yaw) / (quick.to.yaw - quick.from.yaw) - 0.5) < 0.1)
        // The move of a clip by itself counts too.
        var fast = Project(name: "", footage: [Self.a])
        fast.clips = [Clip(footage: Self.a.id, start: 0, end: 4, keys: [Key(time: 0, aim: Aim(yaw: 0, pitch: 0), move: .even), Key(time: 0.4, aim: Aim(yaw: 170, pitch: 0), move: .even), Key(time: 4, aim: Aim(yaw: 370, pitch: 0), move: .even)])]
        let own = Showing(fast, 0)
        #expect(own.sweep(at: 0.2, frame: frame) != nil && own.sweep(at: 2.5, frame: frame) == nil)
        // At four times the speed, the slow part is quick as well.
        fast.clips[0].speed = 16
        #expect(Showing(fast, 0).sweep(at: 2.5, frame: frame) != nil)
    }

    @Test func theSoundGoesAlong() {
        var p = Self.project(.swing)
        #expect(Showing.fades(p, 0) == (0.006, 0.17) && Showing.fades(p, 1) == (0.17, 0.17) && Showing.fades(p, 2) == (0.17, 0.006))
        p.clips[2].join = .cut
        #expect(Showing.fades(p, 1) == (0.17, 0.006) && Showing.fades(p, 2) == (0.006, 0.006))
        p.trim(p.clips[2].id, end: 1.01)
        #expect(Showing.fades(p, 2).in <= p.clips[2].length / 3)
    }

    /// Cutting a clip in two, or copying it, must not make anything swing.
    @Test func newCutsAreCuts() {
        var p = Self.project(.swing)
        let before = stride(from: 4.5, to: 7.5, by: 0.04).map { t in p.place(at: t).map { Showing(p, $0.index).aim(at: $0.footageTime) }! }
        let right = p.split(at: 6)!
        #expect(p.clips.map(\.join) == [.swing, .swing, .cut, .swing] && p.clips[2].id == right && p.clips[2].light == p.clips[1].light)
        let after = stride(from: 4.5, to: 7.5, by: 0.04).map { t in p.place(at: t).map { Showing(p, $0.index).aim(at: $0.footageTime) }! }
        #expect(zip(before, after).allSatisfy { Self.apart($0, $1) < 1e-6 })
        _ = p.duplicate(right)
        #expect(p.clips.map(\.join) == [.swing, .swing, .cut, .cut, .swing])
    }

    @Test func olderProjectsLookTheSame() throws {
        var p = Self.project(.dive)
        p.mood = .film
        p.clips[2].take = Take(footage: Self.b.id, start: 1, end: 5, subject: .view(0), why: .view, toPlanet: true)
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)) == p)
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
        j["mood"] = nil
        j["clips"] = (j["clips"] as! [[String: Any]]).map { c in
            var c = c
            c["join"] = nil
            c["light"] = nil
            if var t = c["take"] as? [String: Any] { t["toPlanet"] = nil; c["take"] = t }
            return c
        }
        let old = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: j))
        #expect(old.mood == .plain && old.clips.allSatisfy { $0.join == .cut && $0.light == Light() } && old.clips[2].take?.toPlanet == false && old.clips.map(\.still) == p.clips.map(\.still))
        // And what a newer version may have written.
        j["mood"] = "sparkling"
        j["clips"] = (j["clips"] as! [[String: Any]]).map { c in c.merging(["join": "teleport", "light": ["lift": 9, "white": 0.1, "glow": 1]]) { $1 } }
        let new = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: j))
        #expect(new.mood == .plain && new.clips.allSatisfy { $0.join == .cut && $0.light == Light(white: 0.5, lift: 2) })
    }
}
