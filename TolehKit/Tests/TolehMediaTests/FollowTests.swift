import AVFoundation
import Foundation
import simd
import Testing
@testable import TolehCore
@testable import TolehMedia

@Suite(.fewAtOnce) struct FollowingTests {
    /// Where the made-up thing is: it wanders right round the camera, rising and falling.
    static func path(_ t: Double) -> Spot { Spot(yaw: (100 + 40 * t).wrapped, pitch: 12 * sin(t * 1.3)) }

    @Test func followsAThingRightRoundTheCamera() async throws {
        let url = Film.file("mp4"), rate = 30.0
        // A round target with a ring and a cross on a busy background.
        try await Film.write([.init(width: 1536, height: 768) { k, b in
            let at = Self.path(Double(k) / rate), m = Turn.y(at.yaw.radians) * Turn.x(at.pitch.radians)
            paint(b) { p in
                let d = sphere(p), l = m.transpose * d, r = acos(l.z.clamped(-1...1)).degrees
                if r > 9 { return scene(d) * 0.5 + 0.2 * Vec3(sin(40 * d.x), sin(37 * d.y), sin(43 * d.z)) * 0.5 + 0.1 }
                let cross = abs(l.x) < 0.02 || abs(l.y) < 0.02
                return r > 6 ? Vec3(0.9, 0.2, 0.1) : cross ? Vec3(0, 0, 0) : Vec3(1, 1, 0.9)
            }
        }], to: url, frames: 150, step: CMTime(value: 1, timescale: 30), beeps: false)
        let source = try await Source.open(url), target = Sight(spot: Self.path(0), width: 19, height: 19, isPerson: false)
        nonisolated(unsafe) var last = 0.0
        let (seen, lost) = try await Spotter.follow(target, in: source, from: 0, to: 5, steady: .off) { p, _ in #expect(p >= last); last = p }
        #expect(lost == nil && seen.count >= 50 && seen[0].time == 0 && seen.last!.time > 4.9)
        for s in seen { #expect(s.spot.away(from: Self.path(s.time)) < 4, "\(s) \(Self.path(s.time))") }

        // As keyframes it stays close, turning the same way all along.
        let keys = Follow.keys(from: seen, aim: Aim(yaw: 100, pitch: 0, fov: 60)), path = Path(keys: keys, still: .start)
        #expect(keys.count < 15 && abs(keys.last!.aim.yaw - 297) < 6)
        for t in stride(from: 0.3, to: 4.7, by: 0.1) { #expect(path.aim(at: t).spot.away(from: Self.path(t)) < 6) }

        let job = Task { try await Spotter.follow(target, in: source, from: 0, to: 5, steady: .off) { _, _ in } }
        job.cancel()
        await #expect(throws: CancellationError.self) { _ = try await job.value }
    }

    @Test func gapsAreBridgedEvenly() {
        let s = [0.0, 0.1, 0.5, 0.6].map { Sighting(time: $0, spot: Spot(yaw: 170 + $0 * 40, pitch: 0)) }, f = Spotter.fill(s, each: 0.1)
        #expect(f.count == 7)
        for (k, g) in f.enumerated() { #expect(abs(g.time - Double(k) / 10) < 1e-9 && g.spot.away(from: Spot(yaw: 170 + Double(k) * 4, pitch: 0)) < 0.05) }
        #expect(Spotter.fill([], each: 0.1).isEmpty)
    }

    @Test func nobodyInAnEmptyScene() throws {
        #expect(try Spotter.people(in: PainterTests.around, Aim(yaw: 0, pitch: 0, fov: 90), aspect: 1, steady: .off).isEmpty)
        #expect(try Spotter.people(in: PainterTests.around, Aim(yaw: 0, pitch: -90, fov: 280), aspect: 1, steady: .off).isEmpty)
    }
}
