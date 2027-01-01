import Foundation
import simd
import Testing
@testable import TolehCore
import TolehFakes

struct LongTests {
    /// Half an hour of walking about, turning round now and then.
    @Test func halfAnHourOpensQuickly() throws {
        func walk(_ t: Double) -> simd_quatd {
            simd_quatd(Turn.y((40 * sin(t / 7) + t * 3 + 4 * sin(t * 11)).radians) * Turn.x((-10 + 3 * sin(t * 9)).radians) * Turn.z((15 + 5 * sin(t * 7.3)).radians))
        }
        var fake = FakeCamera()
        (fake.frames, fake.pose, fake.bias) = (54_000, walk, Vec3(0.4, -0.3, 0.2))
        let clock = ContinuousClock()
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).insv"), wrote = try clock.measure { try fake.trailer().write(to: url) }
        defer { try? FileManager.default.removeItem(at: url) }
        var file: CameraFile!, motion: Motion!
        let read = try clock.measure { file = try CameraFile.read(url, tracks: 2) }, worked = clock.measure { motion = Motion(file.motion!, readout: file.readout) }
        let asked = clock.measure { for i in 0..<54_000 { _ = motion.pose(at: file.frameClock[i], .turns) } }
        print("half an hour: writing \(wrote), reading \(read), levelling \(worked), 54,000 poses \(asked)")
        // Still level at the very end.
        for t in [5.0, 900, 1795] {
            let up = motion.pose(at: t, .turns).rigFromScene * Vec3(0, -1, 0), want = walk(t).inverse.act(Vec3(0, -1, 0))
            #expect(acos(min(1, simd_dot(up, want))).degrees < 1, "\(t): \(acos(min(1, simd_dot(up, want))).degrees)°")
        }
        #expect(read + worked < .seconds(3))
    }
}
