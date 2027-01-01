import Foundation
import simd

/// Where someone was seen at a moment.
public struct Sighting: Codable, Hashable, Sendable {
    /// Seconds into the footage.
    public var time: Double
    public var spot: Spot

    public init(time: Double, spot: Spot) {
        self.time = time
        self.spot = spot
    }
}

public enum Follow {
    /// Turns sightings into a calm camera move with as few keyframes as it takes to stay within `slack` degrees of it.
    ///
    /// - Parameters:
    ///   - sightings: in time order, more or less evenly spaced.
    ///   - aim: gives the zoom and lean, and the yaw to start from.
    public static func keys(from sightings: [Sighting], aim: Aim, calm: Double = 0.45, slack: Double = 1.2) -> [Key] {
        guard let first = sightings.first, let last = sightings.last else { return [] }
        func key(_ s: Sighting) -> Key { Key(time: s.time, aim: Aim(yaw: s.spot.yaw, pitch: s.spot.pitch, lean: aim.lean, fov: aim.fov)) }
        guard sightings.count > 2, last.time > first.time else { return [key(first)] }

        // Smooth the directions themselves, so passing behind the camera is nothing special.
        let step = (last.time - first.time) / Double(sightings.count - 1)
        let calmed = Motion.blur(sightings.map(\.spot.direction), sigma: calm / step)
        var path = zip(sightings, calmed).map { Sighting(time: $0.time, spot: simd_length($1) > 0.05 ? Spot($1) : $0.spot) }
        var yaw = aim.yaw
        for i in path.indices {   // Unwrapped: each yaw is the one nearest to the last.
            yaw += (path[i].spot.yaw - yaw).wrapped
            path[i].spot.yaw = yaw
        }

        // Start with the ends, then add a keyframe wherever the move is furthest off, until it is close enough.
        var chosen = [0, path.count - 1]
        while true {
            let move = Path(keys: chosen.map { key(path[$0]) }, still: aim)
            let extra = zip(chosen, chosen.dropFirst()).compactMap { a, b -> Int? in
                guard b - a > 1 else { return nil }
                let worst = ((a + 1)..<b).map { i -> (Int, Double) in
                    let m = move.aim(at: path[i].time)
                    return (i, Spot(yaw: m.yaw, pitch: m.pitch).away(from: path[i].spot))
                }.max { $0.1 < $1.1 }!
                return worst.1 > slack ? worst.0 : nil
            }
            if extra.isEmpty { break }
            chosen = (chosen + extra).sorted()
        }
        return chosen.map { key(path[$0]) }
    }
}
