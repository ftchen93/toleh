import AVFoundation
import Foundation
import simd
import Testing
import TolehFakes
@testable import TolehCore
@testable import TolehMedia

/// Stores ordinary colours the way a camera in HDR mode does: ten bits, HLG, BT.2020. White is 203 nits.
func paintHLG(_ b: CVPixelBuffer, _ colour: @escaping (Vec2) -> Vec3) {
    func code(_ c: Vec3) -> Vec3 {
        let l = Vec3(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2)) * 0.203
        let w = Vec3(dot(l, Vec3(0.6274, 0.3293, 0.0433)), dot(l, Vec3(0.0691, 0.9195, 0.0114)), dot(l, Vec3(0.0164, 0.0880, 0.8956))), k = Vec3(0.2627, 0.678, 0.0593)
        let e = w * pow(max(dot(w, k), 1e-9), -1 / 6)
        func curve(_ v: Double) -> Double { v <= 1 / 12 ? sqrt(3 * v) : 0.17883277 * log(12 * v - 0.28466892) + 0.55991073 }
        let v = Vec3(curve(e.x), curve(e.y), curve(e.z)), y = dot(v, k)
        return Vec3(64 + 876 * y, 512 + 896 * (v.z - y) / 1.8814, 512 + 896 * (v.x - y) / 1.4746)
    }
    CVPixelBufferLockBaseAddress(b, [])
    defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let (w, h) = (CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b))
    nonisolated(unsafe) let planes = (0..<2).map { CVPixelBufferGetBaseAddressOfPlane(b, $0)! }
    let rows = (0..<2).map { CVPixelBufferGetBytesPerRowOfPlane(b, $0) }
    nonisolated(unsafe) let colour = colour
    DispatchQueue.concurrentPerform(iterations: h / 2) { j in
        let c = (planes[1] + j * rows[1]).assumingMemoryBound(to: UInt16.self)
        for i in 0..<(w / 2) {
            for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                let v = code(colour(Vec2((Double(2 * i + dx) + 0.5) / Double(w), (Double(2 * j + dy) + 0.5) / Double(h))))
                (planes[0] + (2 * j + dy) * rows[0]).assumingMemoryBound(to: UInt16.self)[2 * i + dx] = UInt16(v.x.rounded()) << 6
            }
            let v = code(colour(Vec2((Double(i) * 2 + 1) / Double(w), (Double(j) * 2 + 1) / Double(h))))
            (c[2 * i], c[2 * i + 1]) = (UInt16(v.y.rounded()) << 6, UInt16(v.z.rounded()) << 6)
        }
    }
}

@Suite(.serialized, .fewAtOnce) struct MixedTests {
    @MainActor func shown(_ p: Player, at t: Double, _ clip: Clip.ID, _ footageTime: Double) async throws -> Shot {
        p.seek(to: t)
        for _ in 0..<2500 {
            _ = p.refresh()
            if let s = p.shot, s.clip == clip, abs(s.shot.time - footageTime) < 0.045 { return s.shot }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw Trouble(what: "nothing at \(t)")
    }

    /// HDR footage has to come out in the same ordinary colours on screen, in a photo and in the finished video.
    @Test @MainActor func hdrFootageLooksTheSameEverywhere() async throws {
        let calm = { (d: Vec3) in 0.1 + 0.6 * scene(d) }, url = Film.file("mp4"), out = Film.file("mp4"), aim = Aim(yaw: 40, pitch: 15, fov: 90), map = PictureMap(aim, aspect: 1)
        try await Film.write([.init(width: 1024, height: 512, format: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) { _, b in paintHLG(b) { calm(sphere($0)) } }], to: url, frames: 30, step: CMTime(value: 1, timescale: 30), beeps: false, hlg: true)
        let s = try await Source.open(url), f = s.footage(bookmark: Data())
        var p = Project(name: "HDR", shape: .square)
        p.add(f)
        p.clips[0].still = aim
        func check(_ i: Pixels, _ what: String) {
            let off = i.off { calm(map.direction($0)) }
            #expect(off.mean < 0.01 && off.worst < 0.05, "\(what): \(off)")
        }
        for deep in [true, false] { check(Pixels(try #require(Painter.shared.image(try s.shot(at: 0.5, deep: deep), Look(.flat(aim, aspect: 1)), width: 300, height: 300))), "photo, deep: \(deep)") }
        let player = Player()
        try player.load(p, [f.id: s])
        check(Pixels(try #require(Painter.shared.image(try await shown(player, at: 0.5, p.clips[0].id, 0.5), Look(.flat(aim, aspect: 1)), width: 300, height: 300))), "on screen")
        for codec in ExportSettings.Codec.allCases {
            try await Exporter.export(p, [f.id: s], ExportSettings(short: 360, codec: codec), to: out) { _ in }
            let frames = try await Film.readBack(out).frames
            #expect(frames.count == 30)
            check(frames[15].1, "finished video, \(codec)")
            // Ten bits stay ten bits, where every app can read them.
            #expect(try await Film.bits(out) == (codec == .h265 ? 10 : 8))
        }
        // Eight stay eight.
        let plain = Film.file("mp4")
        try await Film.write([.init(width: 512, height: 256) { _, b in paint(b) { calm(sphere($0)) } }], to: plain, frames: 6, step: CMTime(value: 1, timescale: 30), beeps: false)
        let t = try await Source.open(plain), g = t.footage(bookmark: Data())
        var q = Project(name: "Plain", shape: .square)
        q.add(g)
        try await Exporter.export(q, [g.id: t], ExportSettings(short: 180), to: out) { _ in }
        #expect(try await Film.bits(out) == 8)
    }

    /// A clear sky goes from one shade to the next so slowly that eight bits show every step, or need noise to hide it.
    @Test func tenBitsHoldFinerShades() async throws {
        let url = Film.file("mp4"), aim = Aim(yaw: 0, pitch: 0, fov: 60)
        try await Film.write([.init(width: 1024, height: 512, format: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange) { _, b in paintHLG(b) { p in let v = 0.4 + 0.25 * (p.x - 0.5); return Vec3(v, v, v) } }],
                             to: url, frames: 2, step: CMTime(value: 1, timescale: 30), beeps: false, hlg: true, quality: 1)
        let shot = try await Source.open(url).shot(at: 0, deep: true)
        for finish in [nil, Finish(Light(), .natural)] {
            /// How far off the pixels are from a smooth way from left to right, in steps of an eight-bit picture.
            func roughness(_ format: OSType) async throws -> Double {
                let b = buffer(320, 180, format)
                let good = await withCheckedContinuation { c in Painter.shared.paint(shot, Look(.flat(aim, aspect: 16.0 / 9), steady: .off, finish: finish), to: b, fine: true) { c.resume(returning: $0) } }
                #expect(good)
                CVPixelBufferLockBaseAddress(b, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                let row = CVPixelBufferGetBytesPerRow(b), base = CVPixelBufferGetBaseAddress(b)!
                let green = (60..<120).map { y in (0..<320).map { x in let v = base.loadUnaligned(fromByteOffset: y * row + x * 4, as: UInt32.self); return format == kCVPixelFormatType_32BGRA ? Double(v >> 8 & 255) : Double(v >> 10 & 1023) * 255 / 1023 } }
                var sum = 0.0, n = 0.0
                for x in 0..<320 {
                    let near = (max(0, x - 3)...min(319, x + 3)), mean = near.reduce(0) { s, k in s + green.reduce(0) { $0 + $1[k] } } / Double(near.count * green.count)
                    if near.count == 7 { for g in green { sum += (g[x] - mean) * (g[x] - mean); n += 1 } }
                }
                return (sum / n).squareRoot()
            }
            let deep = try await roughness(kCVPixelFormatType_ARGB2101010LEPacked), flat = try await roughness(kCVPixelFormatType_32BGRA)
            #expect(deep < 0.45 * flat && flat < 0.6, "\(deep) and \(flat)")
        }
    }

    /// A camera's own file, with two lenses, next to an ordinary 360 video in one project.
    @Test @MainActor func cameraFilesAndOrdinaryOnesMix() async throws {
        var fake = FakeCamera()
        fake.frames = 45
        fake.pose = { t in simd_quatd(Turn.y((20 + 25 * t).radians) * Turn.x((8 * sin(t * 5)).radians) * Turn.z((-14 + 4 * sin(t * 7)).radians)) }
        let camera = try await Source.open(try await Film.camera(fake)), flat = try await Source.open(try await Film.numbered(frames: 50, step: CMTime(value: 1, timescale: 25)))
        let a = camera.footage(bookmark: Data()), b = flat.footage(bookmark: Data()), sources = [a.id: camera, b.id: flat], ahead = Aim(yaw: 0, pitch: 0, fov: 70)
        var p = Project(name: "Mixed", shape: .square)
        p.footage = [a, b]
        p.clips = [Clip(footage: a.id, start: 0, end: 0.6, steady: .locked, still: ahead), Clip(footage: b.id, start: 0.4, end: 1.2, still: ahead), Clip(footage: a.id, start: 0.3, end: 1.3, speed: 2, steady: .locked, still: ahead)]
        let first = Spot(fake.pose(0.0105).act(try #require(camera.motion).pose(at: 0, .locked).rigFromScene * Vec3(0, 0, 1))).yaw, map = PictureMap(ahead, aspect: 1)
        func check(_ i: Pixels, _ clip: Int, _ time: Double, _ what: String) {
            if p.clips[clip].footage == b.id {
                #expect([flat.frame(at: time), flat.frame(at: time + 0.006)].contains(Film.number(i, ahead)), "\(what)")
            } else {
                let off = i.off { scene(Turn.y(first.radians) * map.direction($0)) }
                #expect(off.mean < 0.014, "\(what): \(off)")
            }
        }
        let player = Player()
        try player.load(p, sources)
        for t in [0.3, 1.0, 1.6, 0.1, 1.3, 1.85] {
            let (i, time) = p.place(at: t)!, s = try await shown(player, at: t, p.clips[i].id, time)
            #expect(s.buffers.count == (i == 1 ? 1 : 2))
            check(Pixels(try #require(Painter.shared.image(s, Look(.flat(ahead, aspect: 1), steady: p.clips[i].steady), width: 200, height: 200))), i, time, "on screen at \(t)")
        }
        let out = Film.file("mp4")
        try await Exporter.export(p, sources, ExportSettings(short: 360), to: out) { _ in }
        let frames = try await Film.readBack(out).frames
        #expect(frames.count == 57)   // 1.9 seconds at the first clip's 30 frames a second.
        for (k, (t, i)) in frames.enumerated() { let at = p.place(at: t)!; check(i, at.index, at.footageTime, "frame \(k)") }
    }

    /// Stopping right after starting gives a video of a frame or two. From opening it to the finished file, that has to work
    /// like any other: a single frame used to bring the app down.
    @Test(arguments: [1, 2, 3, 7], [true, false]) @MainActor func aFrameOrTwoIsAVideoToo(frames: Int, beeps: Bool) async throws {
        let s = try await Source.open(try await Film.numbered(frames: frames, step: CMTime(value: 1, timescale: 30), beeps: beeps)), f = s.footage(bookmark: Data())
        #expect(s.frameTimes.count == frames && abs(s.duration - Double(frames) / 30) < 1e-3)
        let ends = (Film.number(try s.shot(at: 0)), Film.number(try s.shot(at: s.duration)))
        #expect(ends == (0, frames - 1))
        let film = TolehCore.Film(f, try await Watcher.watch(s) { _, _ in }), d = Director([film], Cast([film]), Wishes(), .tall)
        var p = Project(name: "Short")
        _ = p.add(f)
        // This short, it may not be worth a draft. Then the app says so and leaves the video as it is.
        let draft = try await Drafter.clips(d.draft(), by: d, from: [f.id: s]) { _ in }
        for clips in [p.clips, draft] where !clips.isEmpty {
            p.clips = clips
            let player = Player(), out = Film.file("mp4")
            try player.load(p, [f.id: s])
            _ = try await shown(player, at: 0, p.clips[0].id, p.clips[0].start)
            try await Exporter.export(p, [f.id: s], ExportSettings(short: 360), to: out) { _ in }
            #expect(try await Film.readBack(out).frames.count == Int((p.duration * 30).rounded()))
        }
    }
}
