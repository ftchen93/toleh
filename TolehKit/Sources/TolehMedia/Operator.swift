import CoreVideo
import Foundation
import simd
import TolehCore
import Vision

/// Keeps the people of a shot in the picture, frame by frame.
///
/// The looks around are two seconds apart. That says who is where, but a child turns in less. So the operator goes
/// through the shot once more, looks for faces and shoulders about eight times a second near where they should be, and
/// then finds the one path that fits best from beginning to end. Knowing what comes later, it isn't led astray by
/// somebody who walks through the picture.
public enum Operator {
    /// - Parameter rough: where everyone is, more or less.
    /// - Returns: the same people, precisely. Whoever can't be found keeps the rough path.
    public static func trails(_ rough: [Trail], in source: Source, from start: Double, to end: Double, steady: Steady) async throws -> [Trail] {
        guard !rough.isEmpty, end > start else { return rough }
        let stop = Flag()
        return try await withTaskCancellationHandler {
            try await apart { try follow(rough, source, start, end, steady, stop) }
        } onCancel: { stop.raise() }
    }

    /// Somebody it could be, at one moment.
    struct Candidate { var spot: Spot, width: Double, height: Double, isFace: Bool }

    private static func follow(_ rough: [Trail], _ source: Source, _ start: Double, _ end: Double, _ steady: Steady, _ stop: Flag) throws -> [Trail] {
        let first = source.frame(at: start), last = max(first, source.frame(at: end - 0.5 / source.frameRate)), each = max(1, Int((source.frameRate * 0.125).rounded()))
        let reader = try FrameReader(source, from: first, through: last, deep: false)
        var times: [Double] = [], found = rough.map { _ in [[Candidate]]() }
        while let shot = try reader.next() {
            if stop.isUp { throw CancellationError() }
            guard (shot.frame - first) % each == 0 || shot.frame == last else { continue }
            times.append(shot.time)
            try autoreleasepool { for (i, r) in rough.enumerated() { found[i].append(try candidates(shot, near: r.spot(at: shot.time)!, max(r.width, r.height), steady)) } }
        }
        return zip(rough, found).map { r, f in best(r, times, f) ?? r }
    }

    private static func candidates(_ shot: Shot, near spot: Spot, _ size: Double, _ steady: Steady) throws -> [Candidate] {
        let aim = Aim(yaw: spot.yaw, pitch: spot.pitch, fov: (size * 1.8 + 30).clamped(60...130)), map = PictureMap(aim, aspect: 1)
        guard let picture = Spotter.render(shot, aim, 512, 512, steady) else { return [] }
        let bodies = VNDetectHumanRectanglesRequest(), faces = VNDetectFaceRectanglesRequest()
        bodies.upperBodyOnly = true
        try VNImageRequestHandler(cvPixelBuffer: picture).perform([bodies, faces])
        func seen(_ b: CGRect) -> Seen {
            func at(_ x: Double, _ y: Double) -> Spot { Spot(map.direction(Vec2(x, 1 - y))) }
            return Seen(spot: at(b.midX, b.midY), width: at(b.minX, b.midY).away(from: at(b.maxX, b.midY)), height: at(b.midX, b.minY).away(from: at(b.midX, b.maxY)))
        }
        return (bodies.results ?? []).filter { $0.confidence > 0.4 && $0.boundingBox.minY > 0.01 && $0.boundingBox.maxY < 0.99 }.map { let s = seen($0.boundingBox); return Candidate(spot: s.spot, width: s.width, height: s.height, isFace: false) }
            + (faces.results ?? []).filter { $0.confidence > 0.4 }.map { let s = seen($0.boundingBox), b = Seen.bust(of: s.spot, size: s.height); return Candidate(spot: b.spot, width: b.width, height: b.height, isFace: true) }
    }

    /// The path through the candidates that stays near the rough one, jumps the least and misses the fewest moments.
    static func best(_ rough: Trail, _ times: [Double], _ found: [[Candidate]]) -> Trail? {
        guard times.count > 1 else { return nil }
        let scale = max(rough.height, 12)
        // The last choice at every moment is "not to be seen".
        func price(_ c: Candidate, _ k: Int) -> Double { 0.6 * min(2, c.spot.away(from: rough.spot(at: times[k])!) / scale) + 0.5 * abs(log(c.height / rough.height)) + (c.isFace ? 0 : 0.12) }
        func jump(_ a: Candidate, _ b: Candidate) -> Double { min(3, a.spot.away(from: b.spot) / (scale * 0.3)) + (a.isFace == b.isFace ? 0 : 0.35) }
        let missing = 0.85
        var cost = found[0].map { price($0, 0) } + [missing], from: [[Int]] = [[]]
        for k in 1..<times.count {
            let (before, now) = (found[k - 1], found[k])
            var (next, came) = ([Double](), [Int]())
            for j in 0...now.count {
                let options = (0...before.count).map { i in cost[i] + (i < before.count && j < now.count ? jump(before[i], now[j]) : 0.15) }, i = options.indices.min { options[$0] < options[$1] }!
                next.append(options[i] + (j < now.count ? price(now[j], k) : missing))
                came.append(i)
            }
            cost = next
            from.append(came)
        }
        var at = cost.indices.min { cost[$0] < cost[$1] }!, chosen: [(Double, Candidate)] = []
        for k in stride(from: times.count - 1, through: 0, by: -1) {
            if at < found[k].count { chosen.append((times[k], found[k][at])) }
            if k > 0 { at = from[k][at] }
        }
        chosen.reverse()
        // Faces and shoulders don't have quite the same middle. Go by one of them only.
        let faces = chosen.filter { $0.1.isFace }, one = faces.count * 5 >= chosen.count * 2 ? faces : chosen.filter { !$0.1.isFace }
        guard one.count >= 2, one.count * 5 >= times.count * 2, let a = one.first, let b = one.last else { return nil }
        var path = Spotter.fill(one.map { Sighting(time: $0.0, spot: $0.1.spot) }, each: (times[times.count - 1] - times[0]) / Double(times.count - 1))
        if a.0 > times[0] { path.insert(Sighting(time: times[0], spot: a.1.spot), at: 0) }
        if b.0 < times[times.count - 1] { path.append(Sighting(time: times[times.count - 1], spot: b.1.spot)) }
        return Trail(path, width: one.map(\.1.width).sorted()[one.count / 2], height: one.map(\.1.height).sorted()[one.count / 2])
    }
}

/// Makes a first draft out of what the director chose.
public enum Drafter {
    /// - Parameters:
    ///   - sources: the open footage, by its id.
    ///   - progress: how far it is, from 0 to 1.
    public static func clips(_ takes: [Take], by director: Director, from sources: [UUID: Source], progress: @escaping @Sendable (Double) -> Void) async throws -> [Clip] {
        let whole = max(takes.reduce(0) { $0 + $1.length }, 0.01)
        var out = [Clip?](repeating: nil, count: takes.count), done = 0.0
        try await withThrowingTaskGroup(of: (Int, Clip?).self) { group in
            var next = 0
            func add() {
                guard next < takes.count else { return }
                let n = next, take = takes[n]
                next += 1
                group.addTask { (n, try await clip(take, by: director, from: sources[take.footage], number: n)) }
            }
            // Two shots at a time: that keeps the video decoder busy without filling the memory.
            add()
            add()
            for try await (n, c) in group {
                out[n] = c
                done += takes[n].length
                progress(done / whole)
                add()
            }
        }
        var clips = out.compactMap { $0 }
        for (i, l) in Light.agreed(clips.map(\.light), clips.map(\.footage)).enumerated() { clips[i].light = l }
        for (i, j) in director.joins(clips).enumerated() { clips[i].join = j }
        return clips
    }

    public static func clip(_ take: Take, by director: Director, from source: Source?, number: Int) async throws -> Clip? {
        // From far out, the looks around say well enough where everybody is.
        guard let source, !take.subject.people.isEmpty, take.flight == nil || take.flight == .near else { return try await lit(director.clip(take, number: number), source, director.shape) }
        let own = director.trails(take), all = try await Operator.trails(own + (take.flight == nil ? director.others(near: take) : []), in: source, from: take.start, to: take.end, steady: source.motion == nil ? .off : .turns)
        return try await lit(director.clip(take, trails: Array(all.prefix(own.count)), besides: Array(all.dropFirst(own.count)), number: number), source, director.shape)
    }

    private static func lit(_ clip: Clip?, _ source: Source?, _ shape: Shape) async throws -> Clip? {
        guard var clip, let source else { return clip }
        clip.light = try await apart { [clip] in try Meter.light(for: clip, from: source, shape) }
        return clip
    }
}
