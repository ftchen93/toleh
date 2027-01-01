import Foundation
import simd

/// The two back-to-back fisheye lenses of a 360 camera, from the calibration the camera writes into every file.
///
/// The format was worked out by the telemetry-parser project (AdrianEddy, MIT or Apache-2.0);
/// this is a fresh implementation of what its notes describe. The scene's axes are those of lens 0.
public struct LensRig: Sendable, Equatable {
    public struct Lens: Sendable, Equatable {
        /// Which video track holds this lens, and which part of its picture (x, y, width, height from 0 to 1).
        public var track: Int
        public var area: SIMD4<Double>
        /// The unified-sphere mirror parameter.
        public var xi: Double
        /// In widths of the lens's own picture.
        public var focal: Vec2
        public var centre: Vec2
        /// Five radial terms, then tangential and thin-prism terms.
        public var bends: [Double]
        public var rigFromLens: Mat3
        /// Metres from the middle of the camera.
        public var origin: Vec3

        /// Where a direction in the lens's own axes lands in its picture, from 0,0 to 1,1.
        public func project(_ p: Vec3) -> Vec2 {
            let m = Vec2(p.x, p.y) / (xi * simd_length(p) + p.z), r2 = simd_length_squared(m), d = bends
            let r = 1 + r2 * (d[0] + r2 * (d[1] + r2 * (d[2] + r2 * (d[3] + r2 * d[4]))))
            let t = Vec2(d[5] + d[7] * r2, d[6] + d[8] * r2)
            let cross = 2 * m.x * m.y
            let x = m.x * r + (r2 + 2 * m.x * m.x) * t.x + cross * t.y + d[9] * r2 + d[11] * r2 * r2
            let y = m.y * r + (r2 + 2 * m.y * m.y) * t.y + cross * t.x + d[10] * r2 + d[12] * r2 * r2
            return centre + focal * Vec2(x, y)
        }
    }

    public var lenses: [Lens]
    /// Yaw, pitch and roll of lens 0 as the camera states them, in degrees. The motion sensor is described by them too.
    public var mount: Vec3

    /// The part of the sensor a calibration describes, and the part of it that was recorded.
    struct Window: Equatable {
        var source: Vec2
        var kept: Vec2
        var shift: Vec2
    }

    /// Reads a calibration string: numbers joined by underscores, version 3 or 6. Nil for anything else.
    init?(_ text: String, window: Window?) {
        let words = text.split(separator: "_", omittingEmptySubsequences: false)
        let n = words.compactMap { Double($0) }
        guard n.count == words.count, n.allSatisfy(\.isFinite), let tail = n.last, tail >= 0, tail < 1e9, n.first == 2 else { return nil }
        let version = Int(tail) >> 16
        let terms = version == 3 ? 5 : 13
        guard version == 3 || version == 6, n.count == 2 * (14 + terms) + 2 else { return nil }

        /// The rotation as stored takes the scene into the lens, and leaves out that the lenses are back to back.
        func stored(_ a: Vec3, first: Bool) -> Mat3 {
            let r = Turn.y(a.y.radians + .pi / 2) * Turn.z(a.x.radians) * Turn.x(a.z.radians)
            return first ? r * Turn.z(.pi) : r
        }
        let base = stored(Vec3(0, 0, 90), first: true)
        lenses = []
        for i in 0..<2 {
            let b = Array(n[(1 + i * (14 + terms))..<(1 + (i + 1) * (14 + terms))])
            let frame = Vec2(b[11 + terms] / 2, b[12 + terms])
            guard frame.x > 1, frame.y > 1, b[1] > 0, b[2] > 0 else { return nil }
            // The two pictures sit side by side in the calibration, so the second centre is one picture to the right.
            var centre = Vec2(b[3] - frame.x * Double(i), b[4]), focal = Vec2(b[1], b[2]), size = frame
            if let w = window, w.kept.x > 1, w.kept.y > 1, abs(frame.x * w.source.y - frame.y * w.source.x) < 1 {
                let scale = w.source.x / frame.x
                centre = scale * (centre + 0.5) - 0.5 - (w.source - w.kept) / 2 - w.shift
                focal *= scale
                size = w.kept
            }
            let d = Array(b[11..<(11 + terms)])
            // The older form is the newer one with most terms at zero, and its tangential pair the other way round.
            let bends = version == 6 ? d : [d[0], d[1], d[2], 0, 0, d[4], d[3], 0, 0, 0, 0, 0, 0]
            let angles = Vec3(b[5], b[6], b[7])
            lenses.append(Lens(track: i, area: SIMD4(0, 0, 1, 1), xi: b[0], focal: focal / (size - 1), centre: centre / (size - 1), bends: bends,
                               rigFromLens: base * stored(angles, first: i == 0).transpose, origin: Vec3(b[8], b[9], b[10])))
        }
        mount = Vec3(n[6], n[7], n[8])
        let middle = (lenses[0].origin + lenses[1].origin) / 2
        for i in 0..<2 { lenses[i].origin -= middle }
    }

    /// Tells each lens where its picture is: a track of its own, or half of a shared one.
    mutating func place(tracks: Int, reversed: Bool) {
        for i in 0..<2 {
            let slot = reversed ? 1 - i : i
            lenses[i].track = tracks == 1 ? 0 : slot
            lenses[i].area = tracks == 1 ? SIMD4(Double(slot) / 2, 0, 0.5, 1) : SIMD4(0, 0, 1, 1)
        }
    }
}
