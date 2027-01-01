import AVFoundation
import Foundation
import simd
import Testing
import TolehFakes
@testable import TolehCore
@testable import TolehMedia

@Suite(.fewAtOnce) struct FileTests {
    static let rates: [CMTime] = [CMTime(value: 1, timescale: 25), CMTime(value: 1001, timescale: 30_000), CMTime(value: 1, timescale: 100)]

    @Test(arguments: rates) func everyFrameIsReadAsItself(step: CMTime) async throws {
        let s = try await Source.open(try await Film.numbered(frames: 70, step: step))
        #expect(s.frameTimes.count == 70 && abs(s.frameRate - 1 / step.seconds) < 1e-6 && abs(s.duration - 70 * step.seconds) < 1e-4)
        #expect(s.sound != nil && s.rig == nil && s.motion == nil && s.fullFrames.count >= 4)
        let r = try FrameReader(s, from: 0, through: 69, deep: true)
        for k in 0..<70 { let p = try #require(try r.next()); #expect(p.frame == k && Film.number(p) == k) }
        #expect(try r.next() == nil)
        // Starting anywhere, stopping anywhere.
        for (a, b) in [(1, 1), (17, 40), (69, 69), (33, 33)] {
            let r = try FrameReader(s, from: a, through: b, deep: false)
            var got = [Int]()
            while let p = try r.next() { got.append(Film.number(p)); #expect(p.frame == got.last) }
            #expect(got == Array(a...b))
        }
        for k in [0, 5, 29, 69] {
            #expect(Film.number(try s.shot(at: s.frameTimes[k])) == k)
            let q = try s.shot(at: s.frameTimes[k], quick: true)
            #expect(Film.number(q) == q.frame && abs(q.frame - k) < 15 && s.fullFrames.contains(q.frame))
        }
    }

    @Test func itKnowsWhenItWasFilmed() async throws {
        let film = try await Film.numbered(frames: 10, step: CMTime(value: 1, timescale: 25)), files = FileManager.default, longAgo = Date(timeIntervalSince1970: 1_000_000_000)
        func copy(_ name: String, _ data: Data) throws -> URL {
            let folder = Film.folder.appending(path: UUID().uuidString), url = folder.appending(path: name)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url)
            try files.setAttributes([.creationDate: longAgo], ofItemAtPath: url.path)
            return url
        }
        // The name that a camera gives it, then what is written inside, and only then the date of the file, which copying can change.
        var data = try Data(contentsOf: film)
        let named = try copy("VID_20250614_101530_00_003.mp4", data), plain = try copy("Holiday.mp4", data), noon = Footage.filmed(name: "VID_20250614_101530_00_003.mp4")
        #expect(await Source.filmed(named) == noon && noon != nil)
        #expect(try await Source.open(named).filmed == noon)
        #expect(await Source.filmed(plain).map { abs($0.timeIntervalSinceNow) < 600 } == true)
        // A camera whose clock nobody ever set.
        let at = try #require(data.range(of: Data("mvhd".utf8))).upperBound + 4
        data.replaceSubrange(at..<at + 4, with: [0, 0, 0, 0])
        #expect(await Source.filmed(try copy("Clock not set.mp4", data)) == longAgo)
        // Nothing there at all.
        #expect(await Source.filmed(Film.file("mp4")) == nil)
    }

    @Test func aLostFrameDoesNotShiftTheRest() async throws {
        let s = try await Source.open(try await Film.numbered(frames: 60, step: CMTime(value: 1, timescale: 30), skip: [20, 41]))
        #expect(s.frameTimes.count == 58 && s.frameRate == 30)
        for (at, want) in [(19, 19), (20, 19), (21, 21), (50, 50)] { #expect(Film.number(try s.shot(at: Double(at) / 30)) == want) }
    }

    /// Many more at a time than there are threads to share.
    @Test(.timeLimit(.minutes(1))) func anyNumberCanBeReadAtOnce() async throws {
        let s = try await Source.open(try await Film.numbered(frames: 40, step: CMTime(value: 1, timescale: 30))), n = 3 * ProcessInfo.processInfo.activeProcessorCount
        let got = try await withThrowingTaskGroup(of: Bool.self) { group in
            for k in 0..<n { group.addTask { try await apart { Film.number(try s.shot(at: s.frameTimes[k % 40])) == k % 40 } } }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(got == n)
        await #expect(throws: Trouble.self) { try await apart { () throws -> Void in throw Trouble(what: "on purpose") } }
    }

    @Test func otherFilesAreTurnedAwayWithAReason() async throws {
        func why(_ url: URL) async -> SourceError? { do { _ = try await Source.open(url); return nil } catch { return error as? SourceError } }
        let square = Film.file("mp4"), text = Film.file("mp4"), insv = Film.file("insv")
        try await Film.write([.init(width: 640, height: 360) { _, b in paint(b) { _ in Vec3(0.5, 0.5, 0.5) } }], to: square, frames: 5, step: CMTime(value: 1, timescale: 30))
        try Data("hello".utf8).write(to: text)
        #expect(await why(square) == .notSphere(square.lastPathComponent))
        #expect(await why(text) == .notVideo(text.lastPathComponent))
        #expect(await why(Film.file("lrv")) != nil)
        // A camera file without its trailer, as some copying apps leave behind.
        try FileManager.default.copyItem(at: square, to: insv)
        #expect(await why(insv) == .unknownLenses(insv.lastPathComponent))
        for e in [SourceError.notVideo("a"), .notSphere("a"), .smallCopy("a"), .oneLens("a"), .unknownLenses("a")] { #expect(e.errorDescription != nil && e.recoverySuggestion != nil) }
    }

    /// The whole way from the camera's file to the picture: lenses, stitching, steadying, readout and colours.
    @Test func aShakyCameraGivesASteadyPicture() async throws {
        var fake = FakeCamera()
        fake.frames = 40
        fake.pose = { t in
            let turn = 60 / (1 + exp(-(t - 0.7) * 4)), sway = 4 * sin(t * 11) + 2 * sin(t * 23)
            return simd_quatd(Turn.y((30 + turn + sway).radians) * Turn.x((-12 + 3 * sin(t * 9)).radians) * Turn.z((18 + 5 * sin(t * 7.3)).radians))
        }
        let s = try await Source.open(try await Film.camera(fake)), motion = try #require(s.motion)
        #expect(s.camera == "Insta360 X6" && s.frameTimes.count == 40 && s.frameRate == 30 && s.size == SIMD2(720, 720))

        // Facing one way: every frame has to show the same part of the scene, though the camera swings about 70 degrees.
        // What that part is follows from where the first frame looks.
        let first = Spot(fake.pose(0).act(motion.pose(at: 0, .locked).rigFromScene * Vec3(0, 0, 1))).yaw
        let r = try FrameReader(s, from: 0, through: 39, deep: true)
        var worst = 0.0
        while let shot = try r.next() {
            for aim in [Aim(yaw: 0, pitch: 0, fov: 100), Aim(yaw: 120, pitch: -30, fov: 100), Aim(yaw: 0, pitch: -90, fov: 280)] {
                let map = PictureMap(aim, aspect: 1)
                let off = Pixels(try #require(Painter.shared.image(shot, Look(.flat(aim, aspect: 1), steady: .locked), width: 240, height: 240))).off { scene(Turn.y(first.radians) * map.direction($0)) }
                worst = max(worst, off.mean)
                #expect(off.mean < 0.012 && off.worst < 0.07, "frame \(shot.frame) \(aim) \(off)")
            }
        }
        print("steadied picture: average difference from the true scene", worst)
        // A small copy of a frame draws the same view, steadied too, only softer.
        let small = try #require(Painter.shared.small(try s.shot(at: 1))), aim = Aim(yaw: 60, pitch: -10, fov: 90), view = PictureMap(aim, aspect: 1)
        #expect(Pixels(try #require(Painter.shared.image(small, Look(.flat(aim, aspect: 1), steady: .locked), width: 90, height: 90))).off { scene(Turn.y(first.radians) * view.direction($0)) }.mean < 0.02)
        // Unsteadied, the same comparison must fail badly, or it proves nothing.
        let last = try s.shot(at: 1.2), map = PictureMap(.start, aspect: 1)
        #expect(Pixels(try #require(Painter.shared.image(last, Look(.flat(.start, aspect: 1), steady: .off), width: 240, height: 240))).off { scene(Turn.y(first.radians) * map.direction($0)) }.mean > 0.1)
    }
}
