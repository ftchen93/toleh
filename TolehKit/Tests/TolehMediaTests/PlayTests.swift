import AVFoundation
import Foundation
import simd
import Testing
import TolehFakes
@testable import TolehCore
@testable import TolehMedia

/// Two pieces of numbered footage at different rates, cut into clips of different speeds.
struct Reel {
    var project = Project(name: "Reel", shape: .wide)
    var sources: [Footage.ID: Source] = [:]

    init(_ steps: [CMTime], frames: Int = 90, clips: [(Int, Double, Double, Double)]) async throws {
        var made: [Footage] = []
        for s in steps {
            let source = try await Source.open(try await Film.numbered(frames: frames, step: s)), f = source.footage(bookmark: Data())
            made.append(f)
            sources[f.id] = source
        }
        project.footage = made
        project.clips = clips.map { n, a, b, speed in Clip(footage: made[n].id, start: made[n].snap(a), end: made[n].snap(b), speed: speed, still: Aim(yaw: 0, pitch: 0, fov: 70)) }
    }

    /// The frame that ought to show at a moment. One that is about to start may show up to a sixth of its time early.
    func want(_ time: Double) -> [Int] {
        let (i, t) = project.place(at: time)!, c = project.clips[i], s = sources[c.footage]!, last = s.frame(at: c.end - 0.002)
        return [min(s.frame(at: t), last), min(s.frame(at: t + 0.15 / s.frameRate), last)]
    }
}

let mixed: [(Int, Double, Double, Double)] = [(0, 0.4, 1.6, 1), (1, 1.0, 2.0, 0.5), (0, 0.2, 2.6, 4), (1, 0, 0.5, 1), (0, 2.2, 2.24, 1), (1, 0.7, 2.3, 1.5)]
let twoRates = [CMTime(value: 1001, timescale: 30_000), CMTime(value: 1, timescale: 25)]

@Suite(.serialized, .fewAtOnce) struct PlayTests {
    @MainActor func wait(_ p: Player, _ seconds: Double = 5, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { throw Trouble(what: "nothing after \(seconds) s, at \(p.time)") }
            _ = p.refresh()
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @Test @MainActor func everySeekShowsTheRightFrame() async throws {
        let reel = try await Reel(twoRates, clips: mixed), p = Player(), length = reel.project.duration
        try p.load(reel.project, reel.sources)
        try await wait(p) { p.shot != nil }
        for k in 0..<60 {
            let t = (Double(k * 37 % 60) + 0.31) / 60 * length, before = p.shot?.shot.time
            p.seek(to: t)
            // The player shows whole frames of the finished video, so what counts is the one that is on then.
            let (i, _) = reel.project.place(at: t)!, id = reel.project.clips[i].id
            try await wait(p) { p.shot!.shot.time != before && p.shot!.clip == id && abs(p.shot!.shot.time - reel.project.place(at: t)!.footageTime) < 0.045 * reel.project.clips[i].speed }
            let s = p.shot!.shot
            #expect(Film.number(s) == s.frame, "at \(t): shows \(Film.number(s)), taken for \(s.frame)")
        }
    }

    @Test @MainActor func playsThroughCutsAndSpeedsInOrder() async throws {
        let reel = try await Reel(twoRates, clips: mixed), p = Player(), length = reel.project.duration
        var over = false, seen: [(Clip.ID, Int, Double)] = [], most = 0
        p.stopped = { e in #expect(e == nil); over = true }
        try p.load(reel.project, reel.sources)
        try await wait(p) { p.shot != nil }
        // All the other tests keep the Mac busy meanwhile. One undisturbed run out of three shows what it can do.
        for _ in 0..<3 where Double(seen.count) <= length * 29.97 * 0.8 {
            (over, seen) = (false, [])
            p.play()
            try await wait(p, length + 6) {
                if p.refresh(), let s = p.shot {
                    #expect(Film.number(s.shot) == s.shot.frame)
                    // Before it starts again from the beginning, the last picture is still there.
                    if !(seen.isEmpty && s.clip != reel.project.clips[0].id) { seen.append((s.clip, s.shot.frame, s.shot.time)) }
                }
                most = max(most, p.waiting)
                return over
            }
            #expect(!p.isPlaying)
        }
        // Every clip was shown, in order, never going back, and few of the finished video's frames were missed.
        #expect(reel.project.clips.filter { $0.length > 0.1 }.allSatisfy { c in seen.contains { $0.0 == c.id } })
        for (a, b) in zip(seen, seen.dropFirst()) where a.0 == b.0 { #expect(b.1 >= a.1 && b.2 > a.2) }
        print("played \(seen.count) of \(Int(length * 29.97)) frames, at most \(most) waiting")
        #expect(Double(seen.count) > length * 29.97 * 0.8)
        // And again from the start.
        over = false
        p.play()
        try await wait(p) { p.shot!.clip == reel.project.clips[0].id }
        p.pause()
    }

    @Test @MainActor func editsWhilePausedKeepTheMoment() async throws {
        let reel = try await Reel(twoRates, clips: [(0, 0, 2, 1), (1, 0, 2, 1)]), p = Player()
        var project = reel.project
        try p.load(project, reel.sources, at: 2.5)
        try await wait(p) { p.shot?.clip == project.clips[1].id && abs(p.shot!.shot.time - 0.5) < 0.03 }
        let shown = p.shot!.shot.buffers[0]
        project.clips[1].setAim(Aim(yaw: 50, pitch: 0), at: 0.5, reach: 0.02)   // Looking elsewhere needs no new frames.
        project.clips[0].volume = 0.2
        try p.load(project, reel.sources)
        #expect(p.shot!.shot.buffers[0] === shown && abs(p.time - 2.5) < 0.05)
        project.trim(project.clips[0].id, end: 1)
        try p.load(project, reel.sources, at: 1.5)
        try await wait(p) { p.shot!.shot.buffers[0] !== shown }
        #expect(p.shot!.clip == project.clips[1].id && abs(p.shot!.shot.time - 0.5) < 0.04)
        project.clips = []
        try p.load(project, reel.sources)
        #expect(p.shot == nil && p.time == 0)
    }

    /// The system never lets go of a player that goes away on its way to another place, nor of what it plays. As that keeps
    /// the files open, no disk with footage on it could be ejected after its project was closed.
    @Test @MainActor func closingOnTheWaySomewhereLetsGoOfTheVideo() async throws {
        final class Weak { weak var source: Source?; init(_ s: Source) { source = s } }
        var all: [Weak] = [], fake = FakeCamera()
        fake.frames = 600
        let film = try await Film.camera(fake, size: 256)
        for k in 0..<8 {
            let p = Player(), s = try await Source.open(film), f = s.footage(bookmark: Data())
            var project = Project(name: "", footage: [f])
            project.add(f)
            all.append(Weak(s))
            try p.load(project, [f.id: s], at: 0)
            try await wait(p) { p.shot != nil && !p.isBusy }
            p.play()
            try await Task.sleep(for: .milliseconds(150))
            p.seek(to: 19)
            try await Task.sleep(for: .milliseconds([0, 2, 5, 20][k % 4]))
            try p.load(Project(name: ""), [:])
        }
        let end = Date().addingTimeInterval(3)
        while all.contains(where: { $0.source != nil }), Date() < end { try await Task.sleep(for: .milliseconds(20)) }
        let held = all.count { $0.source != nil }
        #expect(held == 0)
    }

    @Test @MainActor func scrubbingEndsOnTheLastPlaceAskedFor() async throws {
        let reel = try await Reel(twoRates, clips: [(0, 0, 3, 1)]), p = Player()
        try p.load(reel.project, reel.sources)
        try await wait(p) { p.shot != nil }
        for k in 0..<80 { p.seek(to: Double(k) / 30, exact: false); _ = p.refresh(); try await Task.sleep(for: .milliseconds(3)) }
        p.seek(to: 1.23)
        #expect(p.time == 1.23)
        try await wait(p) { reel.want(1.23).contains(p.shot!.shot.frame) }
        try await Task.sleep(for: .milliseconds(200))
        _ = p.refresh()
        #expect(reel.want(1.23).contains(p.shot!.shot.frame) && Film.number(p.shot!.shot) == p.shot!.shot.frame)
    }
}

@Suite(.fewAtOnce) struct ExportTests {
    @Test(arguments: ExportSettings.Codec.allCases) func finishedVideoHasTheRightFramesAndSound(codec: ExportSettings.Codec) async throws {
        var reel = try await Reel(twoRates, clips: mixed)
        reel.project.clips[1].volume = 0
        let url = Film.file("mp4")
        nonisolated(unsafe) var last = 0.0
        try await Exporter.export(reel.project, reel.sources, ExportSettings(short: 360, codec: codec), to: url) { #expect($0 >= last); last = $0 }
        #expect(last == 1)
        let (frames, sound, size, duration) = try await Film.readBack(url), rate = 30_000.0 / 1001, length = reel.project.duration
        #expect(size == CGSize(width: 640, height: 360) && frames.count == Int((length * rate).rounded()) && abs(duration - length) < 0.04, "\(size) \(frames.count) \(duration) \(length)")
        for (k, (t, p)) in frames.enumerated() {
            #expect(abs(t - Double(k) / rate) < 0.001)
            #expect(reel.want(Double(k) / rate).contains(Film.number(p, Aim(yaw: 0, pitch: 0, fov: 70))), "frame \(k)")
        }
        // Each whole second of footage beeps. Where should that be in the finished video?
        let want = reel.project.clips.indices.flatMap { i -> [Double] in
            let c = reel.project.clips[i]
            return c.volume == 0 ? [] : (1...3).map(Double.init).filter { $0 >= c.start && $0 < c.end - 0.03 }.map { reel.project.time(of: $0, in: i) }
        }
        let got = Film.beeps(sound)
        #expect(got.count == want.count, "\(got) \(want)")
        for (a, b) in zip(got, want) { #expect(abs(a - b) < 0.035, "\(got) \(want)") }
    }

    /// The system's own mixer repeats a scrap of a fast clip in the next one, about one time in ten.
    @Test func soundIsRightEveryTime() async throws {
        var reel = try await Reel(twoRates, clips: mixed)
        let row = { Stretch.row(reel.project, reel.sources) }
        func all(_ t: Soundtrack?) throws -> [Float] {
            var out = [Float]()
            while let s = try t?.next(), let d = CMSampleBufferGetDataBuffer(s) {
                #expect(CMSampleBufferGetPresentationTimeStamp(s) == CMTime(value: CMTimeValue(out.count / 2), timescale: 48_000))
                var p = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4)
                CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: p.count * 4, destination: &p)
                out += p
            }
            return stride(from: 0, to: out.count, by: 2).map { out[$0] }
        }
        for round in 0..<12 {
            let s = try all(Soundtrack(row(), Mix(reel.project)))
            #expect(s.count == Int((reel.project.duration * 48_000).rounded()))
            #expect(Film.beeps(s).count == 6, "round \(round): \(Film.beeps(s))")
        }
        // The first clip is at normal speed: its beep has to be there to the sample, give or take the fade at the start.
        let first = try all(Soundtrack(row(), Mix(reel.project))), want = Int((1 - reel.project.clips[0].start) * 48_000)
        #expect(first[..<(want - 1)].allSatisfy { abs($0) < 0.02 } && first[want..<(want + 48)].contains { abs($0) > 0.3 })
        // Volume and silence.
        reel.project.clips[0].volume = 0.25
        let quiet = try all(Soundtrack(row(), Mix(reel.project)))
        #expect(abs(quiet[want..<(want + 2000)].max()! / first[want..<(want + 2000)].max()! - 0.25) < 0.01)
        for i in reel.project.clips.indices { reel.project.clips[i].volume = 0 }
        #expect(Soundtrack(row(), Mix(reel.project)) == nil)
    }

    @Test func theViewMovesAsAsked() async throws {
        // Known scene, a camera move with every kind of change, and the picture compared with what it should be.
        let url = Film.file("mp4"), out = Film.file("mp4")
        try await Film.write([.init(width: 1024, height: 512) { _, b in paint(b) { scene(sphere($0)) } }], to: url, frames: 30, step: CMTime(value: 1, timescale: 30), beeps: false)
        let s = try await Source.open(url), f = s.footage(bookmark: Data())
        var p = Project(name: "Move", shape: .tall)
        p.add(f)
        p.clips[0] = Clip(footage: f.id, start: 0, end: 1, speed: 0.5, keys: [Key(time: 0.1, aim: Aim(yaw: 0, pitch: 0, fov: 70)), Key(time: 0.6, aim: Aim(yaw: 200, pitch: 40, lean: 20, fov: 120)), Key(time: 0.9, aim: Aim(yaw: 300, pitch: -90, fov: 280))])
        #expect(!f.hasSound)
        try await Exporter.export(p, [f.id: s], ExportSettings(short: 360), to: out) { _ in }
        let (frames, sound, size, _) = try await Film.readBack(out)
        #expect(frames.count == 60 && size == CGSize(width: 360, height: 640) && sound.isEmpty)
        for (k, (_, q)) in frames.enumerated() {
            let map = PictureMap(p.clips[0].path.aim(at: Double(k) / 60), aspect: 9.0 / 16), off = q.off { scene(map.direction($0)) }
            #expect(off.mean < 0.012 && off.worst < 0.08, "frame \(k): \(off)")
        }
    }

    /// A project has the name of its first video, so without this it's one careless click on "Replace" away.
    @Test func theFootageItselfIsNeverReplaced() async throws {
        let url = try await Film.numbered(frames: 12, step: CMTime(value: 1, timescale: 30)), before = try Data(contentsOf: url), link = Film.file("mp4")
        let s = try await Source.open(url), f = s.footage(bookmark: Data()), files = FileManager.default
        var p = Project(name: "Same")
        p.add(f)
        try files.createSymbolicLink(at: link, withDestinationURL: url)
        // Another spelling is the same file on most disks, but not on all.
        let shouted = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent.uppercased())
        for to in [url, link, shouted] where files.fileExists(atPath: to.path) {
            await #expect(throws: FootageInTheWay(name: to.lastPathComponent)) { try await Exporter.export(p, [f.id: s], ExportSettings(short: 180), to: to) { _ in } }
            #expect(try Data(contentsOf: url) == before)
        }
        // Right next to it is fine.
        let beside = Film.file("mp4")
        try await Exporter.export(p, [f.id: s], ExportSettings(short: 180), to: beside) { _ in }
        #expect(try await Film.readBack(beside).frames.count == 12 && Data(contentsOf: url) == before)
    }

    @Test func aFailedOrCancelledExportLeavesTheOldFileAlone() async throws {
        let reel = try await Reel([CMTime(value: 1, timescale: 30)], clips: [(0, 0, 3, 0.25)]), url = Film.file("mp4")
        try Data("precious".utf8).write(to: url)
        let job = Task { try await Exporter.export(reel.project, reel.sources, ExportSettings(short: 2160), to: url) { _ in } }
        try await Task.sleep(for: .milliseconds(250))
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(try Data(contentsOf: url) == Data("precious".utf8))
        await #expect(throws: (any Error).self) { try await Exporter.export(Project(name: "Empty"), [:], ExportSettings(), to: url) { _ in } }
        #expect(try Data(contentsOf: url) == Data("precious".utf8))
        // And one that works replaces it.
        try await Exporter.export(reel.project, reel.sources, ExportSettings(short: 180), to: url) { _ in }
        #expect(try await Film.stored(url) == 360)
        let times = try await Film.readBack(url).frames.map(\.0)
        let gaps = zip(times, times.dropFirst()).filter { a, b in b - a > 0.04 }.map { a, _ in a }
        #expect(times.count == 360, "\(times.count) frames up to \(times.last ?? -1), gaps after \(gaps.prefix(9))")
    }
}
