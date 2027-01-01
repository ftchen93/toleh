import AppKit
import AVFoundation
import Foundation
import simd
import Testing
import TolehFakes
import Vision
@testable import TolehCore
@testable import TolehMedia

/// Somebody who doesn't exist, but whom this Mac takes for a person.
enum Drawn {
    static let size = 512
    static let pixels: [Vec3] = {
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32)!
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
        NSColor(white: 0.55, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        let a = NSAttributedString(string: "🧑‍🏫", attributes: [.font: NSFont(name: "Apple Color Emoji", size: Double(size) * 0.7)!]), z = a.size()
        a.draw(at: NSPoint(x: (Double(size) - z.width) / 2, y: (Double(size) - z.height) / 2))
        NSGraphicsContext.current!.flushGraphics()
        return (0..<(size * size)).map { let p = r.bitmapData! + $0 * 4; return Vec3(Double(p[0]), Double(p[1]), Double(p[2])) / 255 }
    }()

    /// What shows in some direction when somebody about 45 degrees high is at `at`.
    static func colour(_ direction: Vec3, _ at: Spot?) -> Vec3 {
        guard let at else { return Vec3(0.55, 0.55, 0.55) }
        let l = (Turn.y(at.yaw.radians) * Turn.x(at.pitch.radians)).transpose * direction, reach = tan(32 * Double.pi / 180), n = Double(size)
        guard l.z > 0.5, abs(l.x / l.z) < reach, abs(l.y / l.z) < reach else { return Vec3(0.55, 0.55, 0.55) }
        return pixels[min(size - 1, Int((l.y / l.z / reach + 1) / 2 * n)) * size + min(size - 1, Int((l.x / l.z / reach + 1) / 2 * n))]
    }

    static func film(seconds: Double, rate: Int32 = 24, path: @escaping (Double) -> Spot?) async throws -> URL {
        let url = Film.file("mp4")
        try await Film.write([.init(width: 1536, height: 768) { k, b in let at = path(Double(k) / Double(rate)); paint(b) { colour(sphere($0), at) } }], to: url, frames: Int(seconds * Double(rate)), step: CMTime(value: 1, timescale: rate))
        return url
    }

    /// Whether this version of the system sees a face in the drawing. The next one may not.
    static let isRecognised: Bool = {
        let b = buffer(1536, 768), ask = VNDetectFaceRectanglesRequest()
        paint(b) { colour(sphere($0), Spot(yaw: 0, pitch: 0)) }
        guard let picture = Spotter.render(Shot(source: Source(size: SIMD2(1536, 768)), frame: 0, time: 0, buffers: [b]), Aim(yaw: 0, pitch: 0, fov: 84), 640, 640, .off) else { return false }
        try? VNImageRequestHandler(cvPixelBuffer: picture).perform([ask])
        return ask.results?.isEmpty == false
    }()
}

@Suite(.fewAtOnce) struct HelperMediaTests {
    @Test func looksAroundOftenEnough() async throws {
        // A full picture every 15 frames, which is 1.5 seconds here.
        let s = try await Source.open(try await Film.numbered(frames: 300, step: CMTime(value: 1, timescale: 10), width: 256, beeps: false)), m = Watcher.moments(s)
        #expect(m[0].time == 0 && m.count >= 12 && m.last!.time > 26.5 && m.last!.time < 30)
        #expect(zip(m, m.dropFirst()).allSatisfy { $1.time - $0.time > 1.3 && $1.time - $0.time < 3.8 })
        for k in m where k.isQuick { #expect(s.fullFrames.contains(s.frame(at: k.time))) }
        // A file with a single full picture, half an hour long: then the frames between have to be read as well.
        let long = Watcher.moments(Source(size: SIMD2(64, 32), frameTimes: (0..<54_000).map { Double($0) / 30 }))
        #expect(long.count > 300 && long.count < 500 && !long[5].isQuick && long.last!.time > 1790 && zip(long, long.dropFirst()).allSatisfy { $1.time - $0.time < 6 })
        #expect(Watcher.moments(Source(size: SIMD2(64, 32))).count == 1)
    }

    @Test func noticesSwings() async throws {
        var fake = FakeCamera()
        fake.frames = 90
        // Still, then half a turn within a second, then still.
        fake.pose = { t in simd_quatd(Turn.y((180 * min(max(t - 1, 0), 1)).radians)) }
        let s = try await Source.open(try await Film.camera(fake, size: 128)), swings = Watcher.swings(s)
        #expect(swings.count == 12)
        #expect(swings[0..<3].allSatisfy { $0 < 5 } && swings[5..<7].allSatisfy { abs($0 - 180) < 15 } && swings[9..<11].allSatisfy { $0 < 5 }, "\(swings)")
        #expect(Watcher.swings(Source(size: SIMD2(64, 32))).isEmpty)
    }

    @Test func nobodyThereButSomethingToHear() async throws {
        let s = try await Source.open(try await Film.numbered(frames: 120, step: CMTime(value: 1, timescale: 24)))
        nonisolated(unsafe) var last = 0.0, looks = 0
        let lock = NSLock(), w = try await Watcher.watch(s) { p, g in lock.withLock { #expect(p >= last - 0.51 && p <= 1 && g != nil); last = max(last, p); looks += 1 } }
        #expect(w.duration == s.duration && w.glances.count == looks && last == 1 && w.glances.allSatisfy { $0.people.isEmpty && $0.time < 5 && $0.light > 0.2 && $0.light < 0.8 })
        #expect(w.glances.contains { $0.vistas.count == 6 } && w.glances.map(\.time) == w.glances.map(\.time).sorted())
        // A beep at every whole second.
        #expect(abs(w.heard.levels.count - 100) <= 2)
        for t in 1...4 { #expect(Heard.most(w.heard.levels, Double(t) - 0.03, Double(t) + 0.12, Heard.fine) > 0.5 && Heard.at(w.heard.levels, Double(t) + 0.5, Heard.fine) < 0.2) }
        #expect(abs(w.detail - 512 / 360.0) < 0.2)
        let kept = try JSONDecoder().decode(Watched.self, from: JSONEncoder().encode(w))
        #expect(kept == w)

        let job = Task { try await Watcher.watch(s) { _, _ in } }
        job.cancel()
        await #expect(throws: CancellationError.self) { _ = try await job.value }
        // No sound at all is no trouble either.
        let silent = try await Watcher.watch(try await Source.open(try await Film.numbered(frames: 30, step: CMTime(value: 1, timescale: 24), beeps: false))) { _, _ in }
        #expect(silent.heard == Heard() && silent.glances.count >= 1)
    }

    /// From the file to a clip that keeps somebody in the picture, with somebody whose way is known.
    @Test(.enabled(if: Drawn.isRecognised)) func findsAndFollowsSomebody() async throws {
        let path = { (t: Double) in Spot(yaw: (150 + 14 * t).wrapped, pitch: -4 + 4 * sin(t)) }, seconds = 10.0
        let source = try await Source.open(try await Drawn.film(seconds: seconds, path: path)), watched = try await Watcher.watch(source) { _, _ in }
        let there = watched.glances.filter { !$0.people.isEmpty }
        #expect(there.count >= watched.glances.count - 1, "\(watched.glances.map(\.people.count))")
        /// The head is in the upper half of the figure.
        func off(_ s: Spot, _ t: Double) -> Double { s.away(from: Spot(yaw: path(t).yaw, pitch: path(t).pitch + 6)) }
        for g in there { #expect(g.people.count == 1 && off(g.people[0].face?.spot ?? .init(yaw: 0, pitch: 0), g.time) < 9, "\(g.time) \(g.people.map(\.spot)) \(path(g.time))") }

        let film = TolehCore.Film(source.footage(bookmark: Data()), watched), cast = Cast([film])
        #expect(cast.people.count == 1)
        let d = Director([film], cast, Wishes(length: 8, view: .close, planet: false), .tall), takes = d.draft().filter { !$0.subject.people.isEmpty }
        #expect(!takes.isEmpty)
        nonisolated(unsafe) var last = 0.0
        let clips = try await Drafter.clips(takes, by: d, from: [film.footage.id: source]) { p in #expect(p >= last); last = p }
        #expect(clips.count == takes.count && abs(last - 1) < 1e-9)
        for (c, t) in zip(clips, takes) {
            #expect(c.start == t.start && c.end == t.end && c.take == t)
            for s in stride(from: c.start, through: c.end, by: 0.2) {
                let at = PictureMap(c.path.aim(at: s), aspect: Shape.tall.aspect).point(Spot(yaw: path(s).yaw, pitch: path(s).pitch + 4).direction)
                #expect(at.map { abs($0.x - 0.5) < 0.2 && $0.y > 0.2 && $0.y < 0.65 } ?? false, "\(s): \(String(describing: at))")
            }
        }

        // Not there at all: the rough way has to do.
        let rough = [Trail([Sighting(time: 0, spot: Spot(yaw: -60, pitch: 0)), Sighting(time: 3, spot: Spot(yaw: -50, pitch: 0))], width: 20, height: 26)]
        #expect(try await Operator.trails(rough, in: source, from: 0, to: 3, steady: .off) == rough)
        #expect(try await Operator.trails([], in: source, from: 0, to: 3, steady: .off).isEmpty)
        #expect(try await Drafter.clip(takes[0], by: d, from: nil, number: 0) != nil)
        let job = Task { try await Operator.trails(rough, in: source, from: 0, to: 9, steady: .off) }
        job.cancel()
        await #expect(throws: CancellationError.self) { _ = try await job.value }
    }

    typealias Candidate = Operator.Candidate

    @Test func isNotLedAstray() throws {
        // Somebody walks from left to right; a passer-by crosses the other way, and for half a second nobody is found.
        let times = (0..<40).map { Double($0) * 0.125 }, way = { (t: Double) in Spot(yaw: -20 + 8 * t, pitch: 0) }
        let rough = Trail([0, 2, 4, 5].map { Sighting(time: Double($0), spot: Spot(yaw: way(Double($0)).yaw + 4, pitch: 2)) }, width: 26, height: 35)
        var dice = Luck(3)
        let found = times.map { t -> [Candidate] in
            func one(_ s: Spot, _ h: Double, face: Bool) -> Candidate { Candidate(spot: Spot(yaw: s.yaw + dice.next(), pitch: s.pitch + dice.next()), width: h * 0.75, height: h, isFace: face) }
            var c = [one(Spot(yaw: 25 - 9 * t, pitch: 1), 33, face: true)]
            if t < 2 || t > 2.5 { c.append(one(way(t), 35, face: true)); c.append(one(Spot(yaw: way(t).yaw, pitch: -5), 40, face: false)) }
            return c.shuffled()
        }
        let trail = try #require(Operator.best(rough, times, found))
        // While one of them can't be seen and the other is in the very same place, anybody could be wrong.
        for s in trail.sightings { #expect(s.spot.away(from: way(s.time)) < (s.time > 1.95 && s.time < 2.55 ? 12 : 2.5), "\(s)") }
        #expect(trail.sightings.first!.time == 0 && trail.sightings.last!.time == times.last! && abs(trail.height - 35) < 0.1)
        #expect(zip(trail.sightings, trail.sightings.dropFirst()).allSatisfy { $1.time > $0.time && $1.time - $0.time < 0.2 })   // The gap is bridged.
        #expect(Operator.best(rough, times, times.map { _ in [] }) == nil && Operator.best(rough, [0], [[]]) == nil)
        // Now and then something far away is not worth following.
        #expect(Operator.best(rough, times, times.enumerated().map { $0.offset % 6 == 0 ? [Candidate(spot: Spot(yaw: 60, pitch: 40), width: 20, height: 30, isFace: true)] : [] }) == nil)
    }

    private struct Luck {
        var state: UInt64
        init(_ s: UInt64) { state = s &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func next() -> Double { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Double(state >> 40) / Double(1 << 24) - 0.5 }
    }

    /// Set TOLEH_SAMPLE to a file straight from an X-series camera to check a real one too. It is only read, and no picture of it is kept.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOLEH_SAMPLE"] != nil)) func realFile() async throws {
        let s = try await Source.open(URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOLEH_SAMPLE"]!)), w = try await Watcher.watch(s) { _, _ in }
        #expect(!w.glances.isEmpty && !w.turning.isEmpty && w.glances.allSatisfy { $0.time <= s.duration })
        let film = TolehCore.Film(s.footage(bookmark: Data()), w)
        for (shape, view) in [(Shape.tall, Wishes.View.close), (.wide, .wide), (.tall, .wide)] {
            let d = Director([film], Cast([film]), Wishes(view: view), shape), takes = d.draft(), clips = try await Drafter.clips(takes, by: d, from: [film.footage.id: s]) { _ in }
            #expect(!clips.isEmpty && clips.count == takes.count && clips.allSatisfy { $0.keys.count >= 2 && $0.end <= s.duration + 1e-6 })
        }
    }
}
