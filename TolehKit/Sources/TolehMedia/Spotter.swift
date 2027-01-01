import CoreVideo
import Foundation
import simd
import TolehCore
import Vision

/// Someone, or something, in the scene.
public struct Sight: Sendable, Hashable, Identifiable {
    public var id = UUID()
    public var spot: Spot
    /// Degrees across and up, as seen from the camera.
    public var width: Double
    public var height: Double
    public var isPerson: Bool

    public init(spot: Spot, width: Double, height: Double, isPerson: Bool) {
        (self.spot, self.width, self.height, self.isPerson) = (spot, width, height, isPerson)
    }
}

/// Finds people and keeps an eye on them. Everything happens on this Mac.
public enum Spotter {
    /// People you can see in this view, from left to right.
    public static func people(in shot: Shot, _ aim: Aim, aspect: Double, steady: Steady) throws -> [Sight] {
        // A very wide view shows people small and bent. Look for them in several ordinary ones instead.
        if aim.fov <= 110 { return try find(shot, aim, aspect, steady).sorted { $0.0.midX < $1.0.midX }.map(\.1) }
        let map = PictureMap(aim, aspect: aspect)
        var found: [Sight] = []
        for pitch in [0.0, -40] { for yaw in stride(from: 0.0, to: 360, by: 60) {
            for (_, s) in try find(shot, Aim(yaw: aim.yaw + yaw, pitch: pitch, fov: 80), 1, steady) where !found.contains(where: { $0.spot.away(from: s.spot) < max($0.width, s.width) * 0.6 }) {
                if let p = map.point(s.spot.direction), p.x > 0, p.x < 1, p.y > 0, p.y < 1 { found.append(s) }
            }
        } }
        return found.sorted { map.point($0.spot.direction)!.x < map.point($1.spot.direction)!.x }
    }

    /// Keeps track of someone until `end`, or until they are lost.
    /// - Returns: where they were about ten times a second, and when they were lost, if they were.
    public static func follow(_ target: Sight, in source: Source, from start: Double, to end: Double, steady: Steady, progress: @escaping @Sendable (Double, Sighting) -> Void) async throws -> (sightings: [Sighting], lost: Double?) {
        let stop = Flag()
        return try await withTaskCancellationHandler {
            try await apart { try track(target, source, start, end, steady, stop, progress) }
        } onCancel: { stop.raise() }
    }

    // MARK: How it works

    private static let side = 512

    private static func track(_ target: Sight, _ source: Source, _ start: Double, _ end: Double, _ steady: Steady, _ stop: Flag, _ progress: (Double, Sighting) -> Void) throws -> (sightings: [Sighting], lost: Double?) {
        let first = source.frame(at: start), last = max(first, source.frame(at: end - 0.5 / source.frameRate)), each = max(1, Int((source.frameRate * 0.1).rounded()))
        let reader = try FrameReader(source, from: first, through: last, deep: false)
        var seen = [Sighting(time: start, spot: target.spot)], now = target, speed = Vec3.zero, missed = 0, unsure = 0, thing: Thing?, before: Shot?
        let every = Double(each) / source.frameRate
        /// What there is so far, without the part at the end that rests on looks alone.
        func result(lost: Bool) -> (sightings: [Sighting], lost: Double?) {
            let sure = lost ? Array(seen.dropLast(min(unsure, seen.count - 1))) : seen
            return (fill(sure, each: every), lost ? sure[sure.count - 1].time : nil)
        }
        while let shot = try reader.next() {
            if stop.isUp { throw CancellationError() }
            guard (shot.frame - first) % each == 0 || shot.frame == last else { continue }
            // Expect them a little further on; look wider the longer they have been out of sight.
            let hope = simd_normalize(now.spot.direction + speed * (shot.frame == first ? 0 : every))
            var found: Sight?, isSure = true
            try autoreleasepool {
                if target.isPerson {
                    let aim = Aim(yaw: Spot(hope).yaw, pitch: Spot(hope).pitch, fov: (max(now.height, now.width) * 2.6 + Double(missed) * 6).clamped(45...105))
                    let reach = max(now.width, now.height) * 0.7 + 4 + Double(missed) * 4
                    found = try find(shot, aim, 1, steady).map(\.1).filter {
                        $0.spot.away(from: Spot(hope)) < reach && (0.45...2.2).contains($0.height / now.height)
                    }.min { a, b in cost(a, hope, now) < cost(b, hope, now) }
                    if found != nil { thing = nil }
                }
                if found == nil {
                    // Not a person, or one who doesn't look like it right now: turned away, helmet on, half hidden. Go by
                    // looks, starting from where they were last certain to be.
                    if thing == nil { thing = Thing(now); if let before { _ = try thing!.find(before, steady) } }
                    found = try thing!.find(shot, steady)
                    isSure = !target.isPerson
                }
            }
            before = shot
            if var f = found {
                missed = 0
                unsure = isSure ? 0 : unsure + 1
                if shot.frame != first { speed = speed * 0.6 + (f.spot.direction - now.spot.direction) / every * 0.4 }
                // Boxes breathe a little from frame to frame.
                f.width = now.width * 0.8 + f.width * 0.2
                f.height = now.height * 0.8 + f.height * 0.2
                f.isPerson = target.isPerson
                now = f
                let s = Sighting(time: shot.time, spot: f.spot)
                if shot.time > seen[seen.count - 1].time + 1e-6 { seen.append(s) } else { seen[seen.count - 1] = s }
                progress((shot.time - start) / max(end - start, 1e-6), s)
                // Looks can wander off to something else. Without seeing a person for this long, don't believe them.
                if Double(unsure) * every > 4 { return result(lost: true) }
            } else {
                missed += 1
                speed = speed * 0.8
                now.spot = Spot(hope)
                // Behind a tree or another person for a moment is fine; a second and a half is gone.
                if Double(missed) * every > 1.5 { return result(lost: true) }
            }
        }
        // Gone just before the end is as good as followed to the end.
        return result(lost: false)
    }

    private static func cost(_ s: Sight, _ hope: Vec3, _ now: Sight) -> Double { s.spot.away(from: Spot(hope)) / now.height + abs(log(s.height / now.height)) * 0.7 }

    /// Even steps again, straight across the moments when they were hidden.
    static func fill(_ s: [Sighting], each: Double) -> [Sighting] {
        guard var last = s.first else { return [] }
        var out = [last]
        for n in s.dropFirst() {
            let gaps = Int(((n.time - last.time) / each).rounded())
            if gaps > 1 {
                let (a, b) = (last.spot.direction, n.spot.direction)
                for g in 1..<gaps { let f = Double(g) / Double(gaps); out.append(Sighting(time: last.time + (n.time - last.time) * f, spot: Spot(a * (1 - f) + b * f))) }
            }
            out.append(n)
            last = n
        }
        return out
    }

    static func render(_ shot: Shot, _ aim: Aim, _ width: Int, _ height: Int, _ steady: Steady, _ finish: Finish? = nil) -> CVPixelBuffer? {
        var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        guard let b else { return nil }
        let ready = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var good = false
        Painter.shared.paint(shot, Look(.flat(aim, aspect: Double(width) / Double(height)), steady: steady, finish: finish), to: b, fine: false) { good = $0; ready.signal() }
        ready.wait()
        return good ? b : nil
    }

    /// People in one flat view, with their boxes in the picture.
    private static func find(_ shot: Shot, _ aim: Aim, _ aspect: Double, _ steady: Steady) throws -> [(CGRect, Sight)] {
        let long = aspect == 1 ? side : 960, (w, h) = aspect >= 1 ? (long, Int(Double(long) / aspect)) : (Int(Double(long) * aspect), long)
        guard let picture = render(shot, aim, w, h, steady) else { return [] }
        let ask = VNDetectHumanRectanglesRequest()
        ask.upperBodyOnly = true   // Steadier than whole bodies, which change whenever a leg is hidden, and nearer the face.
        try VNImageRequestHandler(cvPixelBuffer: picture).perform([ask])
        let map = PictureMap(aim, aspect: aspect)
        return (ask.results ?? []).filter { $0.confidence > 0.4 }.map { ($0.boundingBox, sight($0.boundingBox, map, person: true)) }
    }

    /// Vision measures from the bottom left.
    private static func sight(_ box: CGRect, _ map: PictureMap, person: Bool) -> Sight {
        func at(_ x: Double, _ y: Double) -> Spot { Spot(map.direction(Vec2(x, 1 - y))) }
        let (x, y) = (box.midX, box.midY)
        return Sight(spot: at(x, y), width: at(box.minX, y).away(from: at(box.maxX, y)), height: at(x, box.minY).away(from: at(x, box.maxY)), isPerson: person)
    }

    /// Follows anything that isn't a person by what it looks like.
    ///
    /// Its view stays put while the thing is well inside it, so the tracker sees an ordinary steady shot, and moves along
    /// when the thing nears the edge.
    private final class Thing {
        private var aim: Aim, box: CGRect, tracker = VNSequenceRequestHandler(), last: VNDetectedObjectObservation

        init(_ s: Sight) {
            aim = Self.aim(s)
            box = Self.box(s, PictureMap(aim, aspect: 1))
            last = VNDetectedObjectObservation(boundingBox: box)
        }

        private static func aim(_ s: Sight) -> Aim { Aim(yaw: s.spot.yaw, pitch: s.spot.pitch, fov: (max(s.width, s.height) * 4).clamped(40...100)) }
        private static func box(_ s: Sight, _ map: PictureMap) -> CGRect {
            let p = map.point(s.spot.direction) ?? Vec2(0.5, 0.5), long = 2 * map.half.x
            let w = 2 * tan(s.width.radians / 2) / long, h = 2 * tan(s.height.radians / 2) / long
            return CGRect(x: p.x - w / 2, y: 1 - p.y - h / 2, width: w, height: h).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }

        func find(_ shot: Shot, _ steady: Steady) throws -> Sight? {
            guard let picture = Spotter.render(shot, aim, side, side, steady) else { return nil }
            let ask = VNTrackObjectRequest(detectedObjectObservation: last)
            ask.trackingLevel = .accurate
            try tracker.perform([ask], on: picture)
            guard let r = ask.results?.first as? VNDetectedObjectObservation, r.confidence > 0.3 else { return nil }
            last = r
            let s = Spotter.sight(r.boundingBox, PictureMap(aim, aspect: 1), person: false)
            if abs(r.boundingBox.midX - 0.5) > 0.2 || abs(r.boundingBox.midY - 0.5) > 0.2 {
                aim = Self.aim(s)
                // The same frame once more from the new angle, so the tracker learns the thing as it looks from there.
                last = VNDetectedObjectObservation(boundingBox: Self.box(s, PictureMap(aim, aspect: 1)))
                tracker = VNSequenceRequestHandler()
                if let again = Spotter.render(shot, aim, side, side, steady) {
                    let first = VNTrackObjectRequest(detectedObjectObservation: last)
                    first.trackingLevel = .accurate
                    try tracker.perform([first], on: again)
                    if let r = first.results?.first as? VNDetectedObjectObservation { last = r }
                }
            }
            return s
        }
    }
}
