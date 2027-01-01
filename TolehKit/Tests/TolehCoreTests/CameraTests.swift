import Foundation
import simd
import Testing
import TolehFakes
@testable import TolehCore

@Suite struct LensTests {
    static let window = LensRig.Window(source: Vec2(5376, 5376), kept: Vec2(5312, 5312), shift: .zero)

    /// Worked out separately, by the Python sketch that first stitched a real X5 frame cleanly.
    @Test(arguments: [
        ("v3", 0, Vec3(0, 0, 1), Vec2(0.498147168, 0.501092862)),
        ("v3", 0, Vec3(-0.861640436855, 0.123091490979, 0.492365963917), Vec2(0.206916051, 0.543500397)),
        ("v3", 0, Vec3(-0.310684883001, -0.932054649002, -0.186410929800), Vec2(0.341229809, 0.024781556)),
        ("v3", 1, Vec3(0.110263569284, 0.992372123556, 0.055131784642), Vec2(0.447151675, 0.970096777)),
        ("v3", 1, Vec3(-0.928279121633, 0.206284249252, -0.309426373878), Vec2(0.848299883, 0.581727397)),
        ("v6", 0, Vec3(0.309426373878, -0.206284249252, 0.928279121633), Vec2(0.583814011, 0.444336912)),
        ("v6", 0, Vec3(0.110263569284, 0.992372123556, 0.055131784642), Vec2(0.546939225, 0.934112292)),
        ("v6", 1, Vec3(-0.310684883001, -0.932054649002, -0.186410929800), Vec2(0.628878724, 0.129010035)),
        ("v6", 1, Vec3(0.021195195170, -0.847807806799, -0.529879879249), Vec2(0.496509290, 0.222144610)),
    ])
    func matchesTheSketch(version: String, lens: Int, direction: Vec3, want: Vec2) throws {
        let rig = try need(LensRig(version == "v3" ? FakeCamera.v3 : FakeCamera.v6, window: Self.window))
        let l = rig.lenses[lens]
        #expect(simd_distance(l.project(l.rigFromLens.transpose * direction), want) < 2e-7)
    }

    @Test func lensesFaceOppositeWays() throws {
        let rig = try need(LensRig(FakeCamera.v6, window: nil))
        #expect((rig.lenses[0].rigFromLens * Vec3(0, 0, 1)).z > 0.999 && (rig.lenses[1].rigFromLens * Vec3(0, 0, 1)).z < -0.999)
        #expect(rig.lenses.allSatisfy { ($0.rigFromLens * Vec3(0, 1, 0)).y > 0.999 })   // Both upright.
        #expect(abs(rig.lenses[0].origin.z - 0.016) < 0.001 && abs(rig.lenses[1].origin.z + 0.016) < 0.001)
    }

    @Test func refusesNonsense() {
        for bad in ["", "2", "_", "2_1_2_3", FakeCamera.v3 + "_1", FakeCamera.v3.replacingOccurrences(of: "4269.530", with: "nan"),
                    FakeCamera.v3.replacingOccurrences(of: "4269.530", with: "0"), FakeCamera.v3.replacingOccurrences(of: "197632", with: "132096"),
                    FakeCamera.v3.replacingOccurrences(of: "197632", with: "-5"), "3" + FakeCamera.v3.dropFirst()] {
            #expect(LensRig(bad, window: nil) == nil)
        }
    }
}

@Suite struct CameraFileTests {
    func read(_ data: Data, tracks: Int = 2) throws -> CameraFile? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).insv")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try CameraFile.read(url, tracks: tracks)
    }

    @Test(arguments: [true, false]) func readsWhatTheCameraWrites(table: Bool) throws {
        var fake = FakeCamera()
        fake.table = table
        let f = try need(try read(Data(repeating: 7, count: 5000) + fake.trailer()))
        #expect(f.model == "Insta360 X6" && f.readout == 0.021 && !f.isHalf)
        #expect(f.rig?.lenses.map(\.track) == [1, 0])   // Lens 0 is in the second track.
        #expect(f.frameClock.count == 62 && abs(f.frameClock[0]) < 1e-6 && abs(f.frameClock[30] - 1) < 1e-6)
        let tape = try need(f.motion)
        #expect(abs(tape.times[0] + 0.6) < 1e-5 && tape.times.count > 3000)
        #expect(simd_distance(tape.pull[100], SIMD3(0, -1, 0)) < 0.002 && simd_length(tape.turn[100]) < 0.002)
    }

    @Test func usesTheOlderCalibrationWhenThatIsAllThereIs() throws {
        var fake = FakeCamera()
        fake.model = "Insta360 X4"
        fake.offsets = [54: FakeCamera.v3]
        fake.layout = [79: 2, 80: 2]
        let f = try need(try read(fake.trailer()))
        #expect(f.rig?.lenses[0].bends[1] == 2.01072550 && f.rig?.lenses.map(\.track) == [0, 1] && f.motion != nil)
    }

    @Test func bothLensesInOnePicture() throws {
        let f = try need(try read(FakeCamera().trailer(), tracks: 1))
        #expect(!f.isHalf && f.rig?.lenses.map(\.area) == [SIMD4(0.5, 0, 0.5, 1), SIMD4(0, 0, 0.5, 1)])
        var half = FakeCamera()
        half.layout = [:]
        #expect(try need(try read(half.trailer(), tracks: 1)).isHalf)
        half.layout = [79: 1]
        #expect(try need(try read(half.trailer(), tracks: 1)).isHalf)
    }

    @Test func doesNotSteadyCamerasItDoesNotKnow() throws {
        var fake = FakeCamera()
        fake.model = "Insta360 Something Else"
        let f = try need(try read(fake.trailer()))
        #expect(f.rig != nil && f.motion == nil)
    }

    @Test func otherFilesAreNotFromACamera() throws {
        #expect(try read(Data()) == nil)
        #expect(try read(Data(repeating: 0, count: 100_000)) == nil)
    }

    @Test func damagedFilesNeverCrash() throws {
        let good = [true, false].map { t in var f = FakeCamera(); f.frames = 3; f.before = 0.05; f.table = t; return f.trailer() }
        var g = SplitMix(seed: 7)
        for round in 0..<600 {
            var d = good[round % 2]
            for _ in 0..<Int.random(in: 1...12, using: &g) {
                // Mostly near the end, where the sizes and offsets are.
                let back = Bool.random(using: &g) ? Int.random(in: 33...140, using: &g) : Int.random(in: 33..<d.count, using: &g)
                d[d.count - back] = [0, 255, UInt8.random(in: 0...255, using: &g)].randomElement(using: &g)!
            }
            if round % 5 == 0 { d.removeFirst(Int.random(in: 0..<(d.count - 80), using: &g)) }
            _ = try read(d)
        }
    }

    /// Set TOLEH_SAMPLE to a file straight from an X-series camera to check a real one too.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOLEH_SAMPLE"] != nil)) func realFile() throws {
        let f = try need(try CameraFile.read(URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOLEH_SAMPLE"]!), tracks: 2))
        let tape = try need(f.motion), motion = try need(Motion(tape, readout: f.readout))
        print("real file:", f.model, "tracks", f.rig!.lenses.map(\.track), "readout", f.readout, "frames", f.frameClock.count, "motion", motion.range)
        #expect(f.rig != nil && f.frameClock.count > 1 && abs(f.frameClock[0]) < 0.001)
        // It weighs one g: on average when it is shaken on a motorcycle, most of the time when it is whirled round.
        let mean = simd_length(tape.pull.reduce(SIMD3<Float>.zero, +) / Float(tape.pull.count)), usual = tape.pull.map(simd_length).sorted()[tape.pull.count / 2]
        #expect(min(abs(mean - 1), abs(usual - 1)) < 0.1, "\(mean) \(usual)")
    }
}

struct Missing: Error {}
func need<T>(_ v: T?) throws -> T { if let v { return v }; throw Missing() }

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@Suite struct MotionTests {
    /// Someone walks along with the camera on a stick: it leans, sways, bobs and turns a corner.
    static func walk(_ t: Double) -> simd_quatd {
        let turn = 100 / (1 + exp(-(t - 5) * 1.5)), sway = 4 * sin(t * 11) + 2 * sin(t * 23)
        return simd_quatd(Turn.y((30 + turn + sway).radians) * Turn.x((-12 + 3 * sin(t * 9)).radians) * Turn.z((18 + 5 * sin(t * 7.3)).radians))
    }

    static func tape(_ pose: @escaping (Double) -> simd_quatd, bump: @escaping (Double) -> Vec3 = { _ in .zero }, bias: Vec3 = .zero, frames: Int = 300) throws -> CameraFile {
        var fake = FakeCamera()
        (fake.frames, fake.pose, fake.bump, fake.bias) = (frames, pose, bump, bias)
        return try need(try fake.file())
    }

    /// A scooter on a winding road: it leans into every bend, brakes, speeds up and rattles.
    struct Ride {
        static func speed(_ t: Double) -> Double { 11 + 4 * sin(t * 0.35) }                                   // metres a second
        static func heading(_ t: Double) -> Double { 1.1 * sin(t * 0.42) + 0.6 * sin(t * 0.23 + 1) + t * 0.05 }  // radians
        static func velocity(_ t: Double) -> Vec3 { speed(t) * Vec3(sin(heading(t)), 0, cos(heading(t))) }
        static func push(_ t: Double) -> Vec3 { (velocity(t + 0.01) - velocity(t - 0.01)) / 0.02 / 9.81 }
        static func pose(_ t: Double) -> simd_quatd {
            let bend = (heading(t + 0.01) - heading(t - 0.01)) / 0.02 * speed(t) / 9.81
            // The camera sits a little askew on the handlebar.
            return simd_quatd(Turn.y(heading(t)) * Turn.z(atan(bend)) * Turn.x(0.004 * sin(t * 160)) * Turn.x(-0.3) * Turn.z(0.2))
        }
    }

    @Test(arguments: [(25.0, 3.2), (150, 4)]) func staysLevelRoundTheBends(seconds: Double, allowed: Double) throws {
        let file = try Self.tape(Ride.pose, bump: { Ride.push($0) + 0.3 * Vec3(sin($0 * 211), sin($0 * 173), sin($0 * 190)) }, bias: Vec3(0.12, -0.08, 0.15), frames: Int(seconds * 30))
        let motion = try need(Motion(try need(file.motion), readout: file.readout))
        var worst = 0.0, jump = 0.0, yaws = [Double]()
        for t in stride(from: 0.0, to: seconds, by: 1.0 / 30) {
            let q = Ride.pose(t).inverse, back = motion.pose(at: t, .locked).rigFromScene.transpose
            worst = max(worst, 90 - Spot(back * q.act(Vec3(0, -1, 0))).pitch)
            yaws.append(Spot(back * q.act(Vec3(0, 0, 1))).yaw)
        }
        for (a, b) in zip(yaws, yaws.dropFirst()) { jump = max(jump, abs((a - b).wrapped)) }
        #expect(worst < allowed)
        #expect(jump < 0.06)     // Never a jolt, also not where two pieces of a minute meet.
    }

    @Test func horizonIsLevelAndSceneStandsStill() throws {
        // Footsteps shake the accelerometer by half a g; none of that may reach the picture.
        let file = try Self.tape(Self.walk, bump: { Vec3(0.2 * sin($0 * 12), 0.5 * abs(sin($0 * 12)) - 0.32, 0.3 * sin($0 * 25)) })
        let motion = try need(Motion(try need(file.motion), readout: file.readout))
        var yaws = [Double]()
        for t in stride(from: 0.0, to: 9.9, by: 1.0 / 30) {
            let pose = motion.pose(at: t, .locked)
            // Something fixed in the scene, seen by the lenses, and back through what Toleh worked out.
            let seen = Self.walk(t).inverse.act(Vec3(0, 0, 1)), found = pose.rigFromScene.transpose * seen
            #expect(abs(Spot(found).pitch) < 1.6, "tilted at \(t)")
            yaws.append(Spot(found).yaw)
            let up = pose.rigFromScene.transpose * Self.walk(t).inverse.act(Vec3(0, -1, 0))
            #expect(Spot(up).pitch > 88.4)
        }
        #expect(yaws.max()! - yaws.min()! < 1.5)
        // From one frame to the next it has to be much steadier than that.
        #expect(zip(yaws, yaws.dropFirst()).allSatisfy { abs($0 - $1) < 0.05 })
    }

    @Test func turnsWithTheCameraButNotWithItsShakes() throws {
        let file = try Self.tape(Self.walk), motion = try need(Motion(try need(file.motion), readout: file.readout))
        var last: Double?, total = 0.0, jerk = 0.0, speed = 0.0
        for t in stride(from: 0.0, to: 9.9, by: 1.0 / 30) {
            let p = motion.pose(at: t, .turns), ahead = Self.walk(t).act(p.rigFromScene * Vec3(0, 0, 1))
            #expect(abs(Spot(ahead).pitch) < 1.5)
            let yaw = Spot(ahead).yaw
            if let l = last { let v = (yaw - l).wrapped * 30; total += v / 30; if t > 0.1 { jerk = max(jerk, abs(v - speed)) }; speed = v }
            last = yaw
        }
        #expect(abs(total - 100) < 8, "\(total)")      // Round the corner with the camera,
        #expect(jerk < 4, "\(jerk)")                  // smoothly: the sway alone changes speed by over 40 a frame.
    }

    @Test func readoutFollowsFastTurns() throws {
        let file = try Self.tape { simd_quatd(Turn.y((40 * $0).radians)) }, motion = try need(Motion(try need(file.motion), readout: file.readout))
        let roll = motion.pose(at: 3, .turns).roll
        #expect(abs(roll.y.degrees - 40 * 0.021) < 0.02 && abs(roll.x) < 1e-3 && abs(roll.z) < 1e-3)
        #expect(motion.pose(at: 3, .off) == .still)
    }

    /// Being off by a few milliseconds shows most while the camera is whirled round.
    @Test func keepsUpWithAWhirl() throws {
        let whirl = { (t: Double) in simd_quatd(Turn.x((1500 * (t - 2).clamped(0...1.5)).radians) * Turn.z(1.5)) }
        let file = try Self.tape(whirl, frames: 150), motion = try need(Motion(try need(file.motion), readout: file.readout))
        for t in stride(from: 1.0, to: 4.5, by: 1.0 / 30) where abs(t - 2) > 0.02 && abs(t - 3.5) > 0.02 {
            let pose = motion.pose(at: t, .locked), first = motion.pose(at: 1, .locked)
            // The same place at the top, the middle and the bottom row.
            for row in [-0.5, 0, 0.5] {
                let seen = whirl(t + row * file.readout).inverse * whirl(1), now = Motion.rotation(row * pose.roll).inverse * simd_quatd(pose.rigFromScene)
                let d = seen.act(first.rigFromScene * Vec3(0, 0, 1))
                #expect(simd_distance(now.act(Vec3(0, 0, 1)), d) < 0.012, "\(t), row \(row)")
            }
        }
    }

    @Test func changingTheModeKeepsTheDirection() throws {
        // Upright, tilted as on a motorcycle, and hanging upside down.
        for lean in [0.0, 70, 180] {
            let file = try Self.tape({ Self.walk($0) * simd_quatd(Turn.z(lean.radians)) }), motion = try need(Motion(try need(file.motion), readout: file.readout))
            for t in [0.5, 4, 8] {
                for old in Steady.allCases { for new in Steady.allCases { for aim in [Aim(yaw: 33, pitch: 0), Aim(yaw: 340, pitch: -35, lean: 12, fov: 80), Aim(yaw: -100, pitch: 60), Aim(yaw: 50, pitch: -90, fov: 290), Aim(yaw: 50, pitch: 90)] {
                    let now = motion.turned(aim, at: t, from: old, to: new), what: Comment = "\(lean)° \(t) \(old) → \(new) \(aim) \(now)"
                    let was = motion.pose(at: t, old).rigFromScene, will = motion.pose(at: t, new).rigFromScene
                    #expect(simd_distance(was * aim.spot.direction, will * now.spot.direction) < 1e-6, what)
                    #expect(now.lean == aim.lean && now.fov == aim.fov, what)
                    // Level both before and after, the picture is the very same one, also straight down.
                    if old == new || (old != .off && new != .off) {
                        let (a, b) = (was * aim.rotation, will * now.rotation)
                        #expect((0..<3).allSatisfy { simd_distance(a[$0], b[$0]) < 1e-6 }, what)
                    }
                    // And back again.
                    guard abs(aim.pitch) < 89 else { continue }
                    let back = motion.turned(now, at: t, from: new, to: old)
                    #expect(abs((back.yaw - aim.yaw).wrapped) < 1e-6 && abs(back.pitch - aim.pitch) < 1e-6, what)
                } } }
            }
        }
    }

    @Test func startsFacingLensZeroHoweverTheCameraIsHeld() throws {
        // Upright, lying on its side, and hanging upside down.
        for lean in [0.0, 90, 180] {
            let file = try Self.tape({ _ in simd_quatd(Turn.y(2) * Turn.z(lean.radians)) }, frames: 60), motion = try need(Motion(try need(file.motion), readout: file.readout))
            let d = motion.pose(at: 1, .turns).rigFromScene * Vec3(0, 0, 1), up = motion.pose(at: 1, .turns).rigFromScene * Vec3(0, -1, 0)
            #expect(simd_distance(d, Vec3(0, 0, 1)) < 0.03, "\(lean)")
            #expect(simd_distance(up, Turn.z(lean.radians).transpose * Vec3(0, -1, 0)) < 0.03, "\(lean)")
        }
    }

    @Test func oddRecordings() {
        #expect(Motion(MotionTape(times: [], turn: [], pull: []), readout: 0) == nil)
        let t = (0..<2000).map { Double($0) / 1000 + ($0 > 1000 ? 5 : 0) }   // Paused for five seconds.
        let m = Motion(MotionTape(times: t, turn: t.map { _ in SIMD3(0, 1, 0) }, pull: t.map { _ in SIMD3(0, 0, 0) }), readout: 0.02)
        #expect(m != nil && m!.pose(at: 3, .turns).rigFromScene.determinant > 0.99 && m!.pose(at: -50, .locked).roll.y.isFinite && m!.pose(at: 50, .turns).roll.y.isFinite)
    }

    @Test func blurKeepsStraightLinesAndEnds() {
        let line = (0..<500).map { Vec3(Double($0), 3, -2 * Double($0)) }
        for (a, b) in zip(line, Motion.blur(line, sigma: 30)) { #expect(simd_distance(a, b) < 1e-6) }
        let wave = (0..<4000).map { Vec3(sin(Double($0) * 0.02), 0, 0) }
        let want = exp(-0.5 * pow(0.02 * 30, 2))   // What a true bell curve leaves of this wave.
        #expect(abs(Motion.blur(wave, sigma: 30)[1000...3000].map(\.x).max()! - want) < 0.02)
        #expect(Motion.blur([Vec3(1, 1, 1)], sigma: 9).count == 1 && Motion.blur([], sigma: 9).isEmpty)
    }
}
