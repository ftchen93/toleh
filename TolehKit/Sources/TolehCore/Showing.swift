import Foundation
import simd

/// How a clip comes in after the one before it.
public enum Join: String, Codable, CaseIterable, Sendable {
    /// From one frame to the next.
    case cut
    /// The camera swings round. From one view to another of the same moment that is a single turn, with nothing cut at all;
    /// otherwise it is so quick that nobody sees the cut in the middle of it.
    case swing
    /// The same, head over heels.
    case roll
    /// Right into the picture, and out of it in the next clip.
    case dive
    /// Everything goes white for a moment, as if something had gone off.
    case flash

    /// How long each half takes, in seconds of the finished video.
    var half: Double { self == .flash ? 0.17 : 0.34 }
}

/// The view when the shutter opens, and when it closes.
public struct Sweep: Hashable, Sendable {
    public var from: Aim
    public var to: Aim

    public init(from: Aim, to: Aim) { (self.from, self.to) = (from, to) }
}

/// A clip among its neighbours: what the picture shows at every moment of it, with the ways from one clip to the next.
///
/// The camera move of the clip itself knows nothing about those. So you can go on changing it, reorder clips and trim them,
/// and the ways between them always fit.
public struct Showing: Sendable {
    public let clip: Clip
    /// How long the sound takes to come up, and to go.
    public let fades: (in: Double, out: Double)
    private let path: Path
    private let comes: Way?
    private let goes: Way?

    /// This clip's half of the way from one clip to another.
    private struct Way {
        /// Seconds in the finished video.
        var lasts: Double
        /// How far off its own path the view is at the cut: yaw, pitch, lean, and the logarithm of the field of view.
        var off: SIMD4<Double>
        /// What the light is like at the cut: halfway between the two.
        var light: Light
        /// How white the picture is there, from 0 to 1.
        var flash = 0.0
    }

    public init(_ p: Project, _ i: Int) {
        clip = p.clips[i]
        fades = Self.fades(p, i)
        path = clip.path
        comes = i > 0 ? Self.ways(p.clips[i - 1], clip, i)?.in : nil
        goes = i + 1 < p.clips.count ? Self.ways(clip, p.clips[i + 1], i + 1)?.out : nil
    }

    private static func ways(_ a: Clip, _ b: Clip, _ number: Int) -> (out: Way, in: Way)? {
        guard b.join != .cut else { return nil }
        let from = a.path.aim(at: a.end), to = b.path.aim(at: b.start), apart = (to.yaw - from.yaw).wrapped
        // The same moment, seen in two ways: then there is a real way from the one to the other.
        let isOne = a.footage == b.footage && a.steady == b.steady && abs(b.start - a.end) < 0.1
        let real = SIMD4(apart, to.pitch - from.pitch, to.lean - from.lean, log(to.fov / from.fov)) / 2
        /// Left and right take turns, unless one of them is the way it lies.
        let side: Double = a.footage == b.footage && abs(apart) > 10 ? (apart > 0 ? 1 : -1) : number.isMultiple(of: 2) ? -1 : 1
        var (out, into): (SIMD4<Double>, SIMD4<Double>)
        switch b.join {
        case .cut: return nil
        case .swing: (out, into) = isOne ? (real, -real) : (SIMD4(58 * side, 0, 0, 0.1), SIMD4(-58 * side, 0, 0, 0.1))
        case .roll: (out, into) = isOne ? (real, -real) : (SIMD4(24 * side, 0, 0, 0.18), SIMD4(-24 * side, 0, 0, 0.18))
        case .dive: (out, into) = (SIMD4(0, 0, 0, -0.95), SIMD4(0, 0, 0, 0.6))
        case .flash: (out, into) = (SIMD4(0, 0, 0, -0.35), SIMD4(0, 0, 0, 0.3))
        }
        if b.join == .roll {
            // Upside down is upside down, whichever way round you got there.
            out.z += 180 * side
            into.z -= 180 * side
        }
        let light = a.light.mixed(with: b.light, 0.5), flash = b.join == .flash ? 0.92 : 0
        return (Way(lasts: lasts(a, b.join), off: out, light: light, flash: flash), Way(lasts: lasts(b, b.join), off: into, light: light, flash: flash))
    }

    /// This clip's half of any way. A very short clip is still seen for a moment.
    private static func lasts(_ c: Clip, _ j: Join) -> Double { min(j.half, 0.35 * c.length) }

    /// A cut in the sound is heard when none is seen, and without any fade at all it would even click.
    public static func fades(_ p: Project, _ i: Int) -> (in: Double, out: Double) {
        let c = p.clips[i]
        func f(_ j: Join) -> Double { min(j == .cut ? 0.006 : 0.5 * lasts(c, j), c.length / 3) }
        return (f(i > 0 ? c.join : .cut), f(i + 1 < p.clips.count ? p.clips[i + 1].join : .cut))
    }

    /// How near the cut this moment is, seconds into the footage: 0 where the way begins, 1 at the cut, and on beyond it.
    private func part(of w: Way, at t: Double, isEnd: Bool) -> Double {
        max(0, 1 - (isEnd ? clip.end - t : t - clip.start) / clip.speed / max(w.lasts, 1e-6))
    }

    /// The view at a moment, seconds into the footage.
    public func aim(at t: Double) -> Aim {
        var a = path.aim(at: t)
        for (w, isEnd) in [(comes, false), (goes, true)] {
            guard let w else { continue }
            // It gathers speed up to the cut, and loses it again after that.
            let p = part(of: w, at: t, isEnd: isEnd), off = w.off * (p * p * p)
            guard p > 0 else { continue }
            (a.yaw, a.pitch, a.lean, a.fov) = (a.yaw + off.x, (a.pitch + off.y).clamped(-90...90), a.lean + off.z, (a.fov * exp(off.w)).clamped(Aim.fovRange))
        }
        return a
    }

    public func light(at t: Double) -> Light {
        var l = clip.light
        for (w, isEnd) in [(comes, false), (goes, true)] {
            guard let w else { continue }
            let p = min(1, part(of: w, at: t, isEnd: isEnd))
            if p > 0 { l = l.mixed(with: w.light, p) }
        }
        return l
    }

    /// How white the picture is at a moment, from 0 to 1.
    public func flash(at t: Double) -> Double {
        [(comes, false), (goes, true)].reduce(0) { most, w in w.0.map { max(most, $0.flash * pow(min(1, part(of: $0, at: t, isEnd: w.1)), 1.6)) } ?? most }
    }

    /// How the view turns while the shutter is open. Nil unless it is really quick: a sharp picture is better than a smooth one, and
    /// only a whirl or the turn right at a cut would show its steps.
    /// - Parameter frame: how long a frame of the finished video lasts.
    public func sweep(at t: Double, frame: Double) -> Sweep? {
        // Film cameras keep the shutter open for half of every frame.
        let open = 0.5 * frame, half = open / 2 * clip.speed, a = aim(at: t - half), b = aim(at: t + half)
        let turn = simd_quatd(a.rotation.transpose * b.rotation).angle, angle = min(turn, 2 * .pi - turn).degrees
        let speed = max(angle, abs(log(b.fov / a.fov)) * 45) / open, part = ((speed - 200) / 420).clamped(0...1)
        return part <= 0 ? nil : part >= 1 ? Sweep(from: a, to: b) : Sweep(from: aim(at: t - half * part), to: aim(at: t + half * part))
    }
}
