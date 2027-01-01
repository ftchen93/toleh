import Foundation

/// How the view travels from one keyframe to the next.
public enum Move: String, Codable, CaseIterable, Sendable {
    /// Eases in and out, and flows through keyframes on the way.
    case smooth
    /// The same speed all the way.
    case even
    /// Stays put, then jumps.
    case cut
}

public struct Key: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Seconds into the footage, so trimming, speed and order never shift what the view does.
    public var time: Double
    public var aim: Aim
    /// The move from here to the next keyframe.
    public var move: Move
    /// For one that a draft has planned, in a shot that you have changed since: those with the same number are about the same thing.
    /// Nil for your own.
    var part: Int?

    public init(id: UUID = UUID(), time: Double, aim: Aim, move: Move = .smooth) {
        self.id = id
        self.time = time
        self.aim = aim
        self.move = move
    }
}

/// A camera move worked out once from its keyframes, then asked for any moment.
public struct Path: Sendable {
    private let keys: [Key]
    /// Yaw, pitch, lean and the logarithm of the field of view, so zooming feels even.
    private let values: [SIMD4<Double>]
    private let slopes: [SIMD4<Double>]
    private let still: Aim

    /// - Parameter keys: in time order.
    public init(keys: [Key], still: Aim) {
        self.keys = keys
        self.still = still
        let v = keys.map { SIMD4($0.aim.yaw, $0.aim.pitch, $0.aim.lean, log($0.aim.fov)) }
        values = v
        var s = [SIMD4<Double>](repeating: .zero, count: v.count)
        // Keep moving through a keyframe only when the moves on both sides are smooth and go the same way. That never
        // overshoots a keyframe, and starts and stops gently.
        for i in v.indices.dropFirst().dropLast() where keys[i - 1].move == .smooth && keys[i].move == .smooth {
            let (h0, h1) = (keys[i].time - keys[i - 1].time, keys[i + 1].time - keys[i].time)
            guard h0 > 1e-6, h1 > 1e-6 else { continue }
            let (a, b) = ((v[i] - v[i - 1]) / h0, (v[i + 1] - v[i]) / h1)
            for c in 0..<4 where a[c] * b[c] > 0 {
                s[i][c] = 3 * (h0 + h1) / ((2 * h1 + h0) / a[c] + (h1 + 2 * h0) / b[c])
            }
        }
        slopes = s
    }

    public func aim(at time: Double) -> Aim {
        guard let first = keys.first, let last = keys.last else { return still }
        if time <= first.time { return first.aim }
        if time >= last.time { return last.aim }
        // The last keyframe at or before this time.
        var (lo, hi) = (0, keys.count - 1)
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keys[mid].time <= time { lo = mid } else { hi = mid }
        }
        let h = keys[hi].time - keys[lo].time, t = (time - keys[lo].time) / h
        let v: SIMD4<Double>
        switch keys[lo].move {
        case .cut: return keys[lo].aim
        case .even: v = values[lo] + (values[hi] - values[lo]) * t
        case .smooth:
            let t2 = t * t, t3 = t2 * t
            let arrive: Double = 3 * t2 - 2 * t3, leaving: Double = (t3 - 2 * t2 + t) * h, arriving: Double = (t3 - t2) * h
            let place = values[lo] * (1 - arrive) + values[hi] * arrive
            v = place + slopes[lo] * leaving + slopes[hi] * arriving
        }
        return Aim(yaw: v.x, pitch: v.y, lean: v.z, fov: exp(v.w))
    }
}
