import Foundation
import simd
import Testing
@testable import TolehCore

@Suite struct AimTests {
    @Test func looksWhereItIsTold() {
        for (aim, want) in [(Aim(yaw: 0, pitch: 0), Vec3(0, 0, 1)), (Aim(yaw: 90, pitch: 0), Vec3(1, 0, 0)), (Aim(yaw: 0, pitch: 90), Vec3(0, -1, 0)), (Aim(yaw: 180, pitch: 0), Vec3(0, 0, -1))] {
            #expect(simd_distance(PictureMap(aim, aspect: 1.5).direction(Vec2(0.5, 0.5)), want) < 1e-12)
            #expect(simd_distance(aim.spot.direction, want) < 1e-12)
        }
        // Up in the picture is up in the scene, and right is right.
        let map = PictureMap(.start, aspect: 1)
        #expect(map.direction(Vec2(0.5, 0.1)).y < 0)
        #expect(map.direction(Vec2(0.9, 0.5)).x > 0)
        // Leaning turns the picture clockwise: something straight up moves to the right.
        let up = Spot(yaw: 0, pitch: 20).direction
        #expect(PictureMap(Aim(yaw: 0, pitch: 0, lean: 10), aspect: 1).point(up)!.x > 0.51)
    }

    /// A number too big for an Int, typed into a number box, used to bring the app down.
    @Test func anythingCanBeTypedIntoANumberBox() {
        let tilt = -90.0...90
        for (typed, want) in [("45", 45.0), (" 45 ", 45), ("12,5", 12.5), ("-7.25", -7.25), ("0", 0), ("91", 90), ("-400", -90), ("99999999999999999999999", 90), ("-1e30", -90), ("9223372036854775808", 90)] {
            #expect(Double(typed: typed, in: tilt) == want, "\(typed)")
        }
        for typed in ["", " ", "abc", "nan", "-nan", "inf", "-infinity", "1e999", "0x1p2000", "1.2.3", "--5", "1e", "٣٤", "45°", "😀"] { #expect(Double(typed: typed, in: tilt) == nil, "\(typed)") }
    }

    @Test func everyPointComesBack() {
        for fov in [20.0, 60, 90, 120, 170, 200, 330] {
            for aspect in [9.0 / 16, 1, 16.0 / 9] {
                let map = PictureMap(Aim(yaw: 140, pitch: -35, lean: 12, fov: fov), aspect: aspect)
                for x in stride(from: 0.0, through: 1, by: 0.125) {
                    for y in stride(from: 0.0, through: 1, by: 0.125) {
                        let d = map.direction(Vec2(x, y))
                        #expect(abs(simd_length(d) - 1) < 1e-9)
                        let back = map.point(d)
                        #expect(back != nil && simd_distance(back!, Vec2(x, y)) < 1e-6, "\(fov) \(aspect) \(x) \(y)")
                    }
                }
            }
        }
    }

    @Test func longerSideShowsTheWholeAngle() {
        for fov in [40.0, 100, 180, 300] {
            for (aspect, a, b) in [(16.0 / 9, Vec2(0, 0.5), Vec2(1, 0.5)), (9.0 / 16, Vec2(0.5, 0), Vec2(0.5, 1))] {
                let map = PictureMap(Aim(yaw: 0, pitch: 0, fov: fov), aspect: aspect)
                let half = [a, b].map { atan2(simd_length(simd_cross(map.ray($0), Vec3(0, 0, 1))), map.ray($0).z).degrees }
                #expect(abs(half[0] + half[1] - fov) < 1e-6)
            }
        }
    }

    @Test func narrowViewsKeepLinesStraightAndWideOnesBend() {
        #expect(Aim(yaw: 0, pitch: 0, fov: 60).bend == 0)
        #expect(Aim(yaw: 0, pitch: 0, fov: 180).bend == 1)
        #expect(PictureMap(Aim(yaw: 0, pitch: 0, fov: 60), aspect: 1).point(Vec3(0, 0, -1)) == nil)
    }

    @Test func draggingKeepsThePlaceUnderTheCursor() {
        for aim in [Aim(yaw: 0, pitch: 0), Aim(yaw: 170, pitch: 30, lean: 15, fov: 70), Aim(yaw: -20, pitch: -60, fov: 130), Aim(yaw: 5, pitch: -90, fov: 260)] {
            let place = PictureMap(aim, aspect: 0.75).direction(Vec2(0.4, 0.55))
            for to in [Vec2(0.41, 0.56), Vec2(0.6, 0.5), Vec2(0.3, 0.7)] {
                let moved = aim.putting(place, at: to, aspect: 0.75)
                // Looking straight down, only so much can be reached without leaning; it should still get closer.
                let after = simd_distance(PictureMap(moved, aspect: 0.75).point(place)!, to)
                #expect(after < 1e-4 || abs(moved.pitch) == 90 && after < simd_distance(Vec2(0.4, 0.55), to), "\(aim) \(to) \(after)")
                #expect(moved.lean == aim.lean && moved.fov == aim.fov && abs(moved.pitch) <= 90)
            }
        }
    }

    @Test func anglesWrap() {
        #expect(190.0.wrapped == -170 && (-190.0).wrapped == 170 && 720.0.wrapped == 0)
        #expect(Aim(yaw: -170, pitch: 0).near(170).yaw == 190)
        #expect(Aim(yaw: 10, pitch: 0).near(725).yaw == 730)
        #expect(abs(Spot(yaw: 179, pitch: 0).away(from: Spot(yaw: -179, pitch: 0)) - 2) < 1e-9)
    }
}

@Suite struct PathTests {
    func key(_ t: Double, _ yaw: Double, _ move: Move = .smooth, fov: Double = 90) -> Key { Key(time: t, aim: Aim(yaw: yaw, pitch: yaw / 10, fov: fov), move: move) }

    @Test func goesThroughEveryKeyframeWithoutOvershooting() {
        let keys = [key(1, 0), key(2, 30), key(2.5, 100), key(5, 90), key(6, 90), key(9, -40, fov: 40)]
        let path = Path(keys: keys, still: .start)
        for k in keys { #expect(abs(path.aim(at: k.time).yaw - k.aim.yaw) < 1e-9 && abs(path.aim(at: k.time).fov - k.aim.fov) < 1e-9) }
        for (a, b) in zip(keys, keys.dropFirst()) {
            var last = a.aim.yaw
            for t in stride(from: a.time, through: b.time, by: 0.01) {
                let y = path.aim(at: t).yaw
                #expect(y >= min(a.aim.yaw, b.aim.yaw) - 1e-9 && y <= max(a.aim.yaw, b.aim.yaw) + 1e-9)
                #expect(a.aim.yaw <= b.aim.yaw ? y >= last - 1e-9 : y <= last + 1e-9)
                last = y
            }
        }
        #expect(path.aim(at: 0) == keys[0].aim && path.aim(at: 99) == keys[5].aim)
        #expect(Path(keys: [], still: Aim(yaw: 7, pitch: 8)).aim(at: 3).yaw == 7)
    }

    @Test func startsAndStopsGentlyAndFlowsOnTheWay() {
        let path = Path(keys: [key(0, 0), key(1, 30), key(2, 60)], still: .start)
        func speed(_ t: Double) -> Double { (path.aim(at: t + 1e-4).yaw - path.aim(at: t - 1e-4).yaw) / 2e-4 }
        #expect(speed(0.001) < 1 && speed(1.999) < 1)
        #expect(abs(speed(1) - 30) < 0.1)                    // Straight through the middle one.
        #expect(abs(speed(1 - 1e-3) - speed(1 + 1e-3)) < 1)  // And without a jolt.
    }

    @Test func otherMoves() {
        let even = Path(keys: [key(0, 0, .even), key(2, 60)], still: .start)
        #expect(abs(even.aim(at: 0.5).yaw - 15) < 1e-9)
        let cut = Path(keys: [key(0, 0, .cut), key(2, 60)], still: .start)
        #expect(cut.aim(at: 1.999).yaw == 0 && cut.aim(at: 2).yaw == 60)
    }
}
