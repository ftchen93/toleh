import Foundation
import simd

/// Which way the lenses were turned at every moment, levelled with gravity.
public final class Motion: Sendable {
    /// How the lenses sat while one frame was taken.
    public struct Pose: Sendable, Equatable {
        /// Turns a direction in the steadied scene into the lenses' own axes, at the frame's middle row.
        public var rigFromScene: Mat3
        /// How far the camera turned while the sensor read the frame from top to bottom, in radians.
        public var roll: Vec3

        public static let still = Pose(rigFromScene: matrix_identity_double3x3, roll: .zero)
    }

    private static let step = 0.002
    private let start: Double
    /// Scene from rig, with down pointing down.
    private let level: [simd_quatf]
    /// How far the camera has turned to the right since the start, and the same with the shakes taken out.
    private let heading: [Float]
    private let smooth: [Float]
    /// Where lens 0 faced at heading zero, in radians. Yaw 0 of the `.locked` view points there.
    ///
    /// It's measured from where that lens faces when you take the very first reading and make it level the shortest way.
    private let front: Double
    private let readout: Double

    public init?(_ tape: MotionTape, readout: Double) {
        guard tape.times.count > 10, let t0 = tape.times.first, let t1 = tape.times.last, t1 - t0 > 0.1, t1 - t0 < 24 * 3600 else { return nil }
        self.readout = readout
        start = t0
        let n = Int((t1 - t0) / Self.step) + 1

        // The turning and the pull, both at even steps.
        var spin = [Vec3](), pull = [Vec3](), q = simd_quatd.none, last = simd_quatd.none
        spin.reserveCapacity(n)
        pull.reserveCapacity(n)
        for i in 1..<tape.times.count {
            let dt = tape.times[i] - tape.times[i - 1]
            // A gap means the recording was paused. Nobody knows how the camera turned meanwhile.
            let turn = dt < 0.05 ? Vec3(tape.turn[i - 1] + tape.turn[i]) / 2 * dt : .zero
            while pull.count < n, case let f = (t0 + Double(pull.count) * Self.step - tape.times[i - 1]) / dt, f <= 1 + 1e-9 {
                let now = q * Self.rotation(turn * f)
                if !pull.isEmpty { spin.append(Self.vector(last.inverse * now)) }
                pull.append(Vec3(tape.pull[i - 1]) + (Vec3(tape.pull[i]) - Vec3(tape.pull[i - 1])) * f)
                last = now
            }
            q = (q * Self.rotation(turn)).normalized
        }
        while pull.count < n { pull.append(pull.last ?? .zero); spin.append(.zero) }
        while spin.count < n { spin.append(.zero) }

        // A minute at a time, each overlapping the next by half, and each carrying on where the last one was heading.
        let piece = Int(60 / Self.step), hop = piece / 2
        var levelled = [simd_quatd](), bias = Vec3.zero, from = 0
        levelled.reserveCapacity(n)
        while levelled.count < n {
            let to = n - from < piece + hop ? n : from + piece
            var part = Self.levelled(spin[from..<to], pull[from..<to], bias: &bias)
            let shared = levelled.count - from
            if shared > 0 {
                let d = levelled[from + shared / 2] * part[shared / 2].inverse, turn = simd_quatd(angle: 2 * atan2(d.imag.y, d.real), axis: Vec3(0, 1, 0))
                for i in part.indices { part[i] = turn * part[i] }
                for i in 0..<shared {
                    let f = Double(i) / Double(shared)
                    levelled[from + i] = simd_slerp(levelled[from + i], part[i], f * f * (3 - 2 * f))
                }
            }
            levelled += part[shared...]
            from += hop
        }
        level = levelled.map { simd_quatf(ix: Float($0.imag.x), iy: Float($0.imag.y), iz: Float($0.imag.z), r: Float($0.real)) }

        // Down is y, so turning to the right is turning about y.
        var h = [0.0]
        h.reserveCapacity(n)
        for i in 1..<n { h.append(h[i - 1] + Self.vector(levelled[i] * levelled[i - 1].inverse).y) }
        heading = h.map(Float.init)
        smooth = Self.blur(h.map { Vec3($0, 0, 0) }, sigma: 0.6 / Self.step).map { Float($0.x) }

        // Lens 0 faces its heading plus this, on average. With that lens pointing up or down there is no telling.
        var facing = Vec2.zero
        for i in stride(from: 0, to: n, by: 25) {
            let f = levelled[i].act(Vec3(0, 0, 1)), a = -h[i]
            facing += Vec2(cos(a) * f.x + sin(a) * f.z, -sin(a) * f.x + cos(a) * f.z)
        }
        front = simd_length(facing) > 1e-6 ? atan2(facing.x, facing.y) : 0
    }

    /// Scene from rig, level all along, from turning speeds and what the camera weighs on.
    ///
    /// Taking that weight for "down" fails on anything that moves: going round a bend on a scooter it points well off
    /// to the side for seconds. What does hold is that all those pushes only add up to a change of speed, and nobody
    /// gains speed without end. So the turning is trusted all the way, and the two things it can't know are solved for:
    /// which way was up at the start, and by how much a sensor held still thinks that it turns.
    ///
    /// Checked on an X5 on a motorcycle in the bends, against the horizon you can see: 1 to 3 degrees off, where
    /// averaging the weight over a few seconds is 12 off and more. On an X6 carried through a street, walls and posts
    /// stand within a degree of upright.
    private static func levelled(_ spin: ArraySlice<Vec3>, _ pull: ArraySlice<Vec3>, bias: inout Vec3) -> [simd_quatd] {
        let every = Int(0.25 / step), memory = 10.0, doubt = 0.1.radians, g = 9.81
        var turned = [simd_quatd](), up = Vec3(0, -1, 0), speed = 5.0 / g
        for _ in 0..<4 {
            // With the bias taken out: the turning, the sum of all pushes, and what a little more bias would do to it.
            turned.removeAll(keepingCapacity: true)
            var q = simd_quatd.none, sum = Vec3.zero, once = Mat3(0), twice = Mat3(0), pushes = [Vec3](), effects = [Mat3]()
            for (i, (s, p)) in zip(spin, pull).enumerated() {
                turned.append(q)
                if i % every == 0 { pushes.append(sum); effects.append(twice) }
                let r = Mat3(q)
                sum += r * p * step
                once += r * step
                twice += once * step
                q = (q * rotation(s - bias * step)).normalized
            }
            if simd_length(sum) > 1e-9, up == Vec3(0, -1, 0) { up = simd_normalize(sum) }

            // sum(t) = start + up * t - up x (twice * more bias) + leftover speed, which forgets itself after a while.
            let cross = Mat3(columns: (Vec3(0, up.z, -up.y), Vec3(-up.z, 0, up.x), Vec3(up.y, -up.x, 0))), h = Double(every) * step
            let keep = exp(-h / memory), fresh = (1 - keep * keep).squareRoot()
            var (aa, ab, bb) = (0.0, 0.0, 0.0), (ka, kb, kk) = (Mat3(0), Mat3(0), Mat3(0)), (ya, yb, yk) = (Vec3.zero, Vec3.zero, Vec3.zero)
            for i in pushes.indices {
                let old = i > 0 ? keep : 0, w = i > 0 ? 1 / fresh : 1, t = Double(i) * h
                let a = w * (1 - old), b = w * (t - old * (t - h))
                let k = -1 * cross * (effects[i] - (i > 0 ? old * effects[i - 1] : Mat3(0))) * w, y = (pushes[i] - (i > 0 ? old * pushes[i - 1] : .zero)) * w
                aa += a * a; ab += a * b; bb += b * b
                ka += a * k; kb += b * k; kk += k.transpose * k
                ya += a * y; yb += b * y; yk += k.transpose * y
            }
            let det = aa * bb - ab * ab
            guard pushes.count > 3, det > 1e-12 else { break }
            let trust = (speed / doubt) * (speed / doubt)
            func solve(_ a: Vec3, _ b: Vec3) -> (Vec3, Vec3) { ((bb * a - ab * b) / det, (aa * b - ab * a) / det) }
            func solve(_ a: Mat3, _ b: Mat3) -> (Mat3, Mat3) { ((1 / det) * (bb * a - ab * b), (1 / det) * (aa * b - ab * a)) }
            let (sa, sb) = solve(ka, kb), (za, zb) = solve(ya, yb)
            let left = kk - ka.transpose * sa - kb.transpose * sb + Mat3(diagonal: Vec3(repeating: trust))
            let more = left.inverse * (yk - ka.transpose * za - kb.transpose * zb - trust * bias)
            guard simd_length(more).isFinite else { break }
            let start = za - sa * more, found = zb - sb * more
            guard simd_length(found) > 0.2 else { break }
            var rest = 0.0
            for i in pushes.indices { rest += simd_length_squared(pushes[i] - start - found * (Double(i) * h) + cross * (effects[i] * more)) }
            speed = (rest / Double(3 * pushes.count)).squareRoot().clamped((0.3 / g)...(15 / g))
            bias += more
            up = simd_normalize(found)
        }
        let first = shortest(from: up, to: Vec3(0, -1, 0))
        return turned.map { (first * $0).normalized }
    }

    public var range: ClosedRange<Double> { start...(start + Double(level.count - 1) * Self.step) }

    private func spot(_ t: Double) -> (Int, Float) {
        let x = ((t - start) / Self.step).clamped(0...Double(level.count - 1)), i = min(Int(x), max(0, level.count - 2))
        return (i, Float(x - Double(i)))
    }

    private func orientation(_ t: Double) -> simd_quatd {
        let (i, f) = spot(t), j = min(i + 1, level.count - 1)
        let q = simd_slerp(level[i], level[j], f).normalized
        return simd_quatd(ix: Double(q.imag.x), iy: Double(q.imag.y), iz: Double(q.imag.z), r: Double(q.real))
    }

    private static func value(_ a: [Float], _ s: (Int, Float)) -> Double { Double(a[s.0] + (a[min(s.0 + 1, a.count - 1)] - a[s.0]) * s.1) }

    /// How the steadied scene is turned against the level world: to the camera's own calm heading, or not at all.
    private func facing(_ t: Double, _ steady: Steady) -> Double {
        front + (steady == .turns ? Self.value(smooth, spot(t)) : 0)
    }

    /// - Parameter t: when the frame's middle row was read, on the sensor's clock.
    ///
    /// That is the time the camera notes for a frame, with nothing to add. Measured by looking for the shift that leaves
    /// far-off things the stillest: 0.0 ms on an X6 (give or take 0.3, clouds and roofs), 0 on an X5 (give or take 1,
    /// the sun and the horizon). With it the scene stays within about a degree even while an X6 is whirled round at
    /// 1700 degrees a second. Being 10 ms off here leaves several times the shake in ordinary walking footage.
    public func pose(at t: Double, _ steady: Steady) -> Pose {
        let a = orientation(t - readout / 2), b = orientation(t + readout / 2)
        let roll = readout > 0 ? Self.vector(a.inverse * b) : .zero
        guard steady != .off else { return Pose(rigFromScene: matrix_identity_double3x3, roll: .zero) }
        return Pose(rigFromScene: Mat3(orientation(t).inverse) * Turn.y(facing(t, steady)), roll: roll)
    }

    /// The view that looks at the same thing after `steady` changes: directions are measured from something else then.
    /// How far the picture leans stays as it was chosen.
    public func turned(_ aim: Aim, at t: Double, from old: Steady, to new: Steady) -> Aim {
        func facing(_ s: Steady) -> Double { self.facing(t, s == .off ? .turns : s).degrees }
        var a = aim
        guard old != new, old == .off || new == .off else {
            a.yaw += facing(old) - facing(new)
            return a
        }
        // Without steadying, directions go by the camera itself, and that can be held at any angle. The camera's own
        // calm heading is never far from that, so by way of it no yaw ends up a whole turn off.
        a.yaw += facing(old) - facing(.turns)
        let rig = pose(at: t, .turns).rigFromScene, turn = (new == .off ? rig : rig.transpose) * Turn.y(a.yaw.radians) * Turn.x(a.pitch.radians)
        let ahead = turn * Vec3(0, 0, 1), top = turn * Vec3(0, -1, 0), spot = Spot(ahead)
        // Looking straight up or down, only the top of the picture tells which way it is turned.
        let yaw = abs(spot.pitch) < 89.9 ? spot.yaw : Spot(ahead.y > 0 ? top : -top).yaw
        a.yaw += (yaw - a.yaw).wrapped + facing(.turns) - facing(new)
        a.pitch = spot.pitch
        return a
    }

    // MARK: Rotations

    static func rotation(_ v: Vec3) -> simd_quatd {
        let a = simd_length(v)
        return a < 1e-9 ? simd_quatd(ix: v.x / 2, iy: v.y / 2, iz: v.z / 2, r: 1).normalized : simd_quatd(angle: a, axis: v / a)
    }

    static func vector(_ q: simd_quatd) -> Vec3 {
        let q = q.real < 0 ? -q : q, s = simd_length(q.imag)
        return s < 1e-12 ? q.imag * 2 : q.imag / s * 2 * atan2(s, q.real)
    }

    static func shortest(from a: Vec3, to b: Vec3) -> simd_quatd {
        guard simd_length(a) > 1e-9 else { return .none }
        let a = simd_normalize(a), d = simd_dot(a, b)
        if d < -0.999999 {   // Upside down: any level axis will do.
            return simd_quatd(angle: .pi, axis: simd_normalize(simd_cross(b, abs(b.x) < 0.9 ? Vec3(1, 0, 0) : Vec3(0, 0, 1))))
        }
        let c = simd_cross(a, b)
        return simd_quatd(ix: c.x, iy: c.y, iz: c.z, r: 1 + d).normalized
    }

    /// A bell-shaped average that looks both ways, so it doesn't lag.
    ///
    /// Before the first value and after the last it carries on in a straight line.
    static func blur(_ v: [Vec3], sigma: Double) -> [Vec3] {
        let reach = Int(((sigma * sigma + 0.25).squareRoot() - 0.5).rounded())   // Three boxes of 2r+1 have a variance of r(r+1).
        guard reach > 0, v.count > 1 else { return v }
        /// The line through the values nearest one end: its height at that end, and its slope away from it.
        func line(_ near: [Vec3]) -> (Vec3, Vec3) {
            let n = Double(near.count), mean = near.reduce(.zero, +) / n, mid = (n - 1) / 2
            guard n > 1 else { return (mean, .zero) }
            var (up, across) = (Vec3.zero, 0.0)
            for (i, x) in near.enumerated() {
                up += (x - mean) * (Double(i) - mid)
                across += (Double(i) - mid) * (Double(i) - mid)
            }
            return (mean - up / across * mid, up / across)
        }
        let pad = 3 * reach, some = min(v.count, 2 * reach + 1)
        let (a0, a1) = line(Array(v.prefix(some))), (b0, b1) = line(v.suffix(some).reversed())
        var a = (0..<pad).map { a0 - a1 * Double(pad - $0) } + v + (0..<pad).map { b0 - b1 * Double($0 + 1) }
        for _ in 0..<3 {   // Each pass uses up `reach` values at both ends.
            var sum = a[..<(2 * reach)].reduce(Vec3.zero, +), b = [Vec3]()
            b.reserveCapacity(a.count - 2 * reach)
            for i in (2 * reach)..<a.count {
                sum += a[i]
                b.append(sum / Double(2 * reach + 1))
                sum -= a[i - 2 * reach]
            }
            a = b
        }
        return a
    }
}

private extension simd_quatd { static var none: simd_quatd { simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) } }
