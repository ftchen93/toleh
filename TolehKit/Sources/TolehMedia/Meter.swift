import CoreVideo
import Foundation
import simd
import TolehCore
import Vision

/// Finds out in what light a clip was taken, and what that calls for.
public enum Meter {
    /// Looks at a few moments of the clip, each as it will be seen.
    public static func light(for clip: Clip, from source: Source, _ shape: Shape) throws -> Light {
        let path = clip.path, n = 5
        var seen: [Glimpse] = [], frames: Set<Int> = []
        for k in 0..<n {
            let t = clip.start + (clip.end - clip.start) * (Double(k) + 0.5) / Double(n), aim = path.aim(at: t)
            // A tiny planet is mostly the ground, and over soon.
            guard aim.fov < 200, frames.insert(source.nearestFull(t)).inserted else { continue }
            try autoreleasepool { if let g = try glimpse(source.shot(at: t, quick: true), aim, clip.steady, shape) { seen.append(g) } }
        }
        return Light(for: seen)
    }

    /// The numbers for one picture.
    public static func glimpse(_ shot: Shot, _ aim: Aim, _ steady: Steady, _ shape: Shape) throws -> Glimpse? {
        let size = shape.size(short: 360)
        guard let picture = Spotter.render(shot, aim, size.width, size.height, steady) else { return nil }
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let row = CVPixelBufferGetBytesPerRow(picture), bytes = CVPixelBufferGetBaseAddress(picture)!.assumingMemoryBound(to: UInt8.self)
        func colour(_ x: Int, _ y: Int) -> SIMD3<Double> { let p = bytes + y * row + x * 4; return SIMD3(Double(p[2]), Double(p[1]), Double(p[0])) / 255 }
        var steps = [Double](repeating: 0, count: 128), shade = SIMD3<Double>.zero, dark = 0, colours = 0.0, all = 0.0
        for y in stride(from: 0, to: size.height, by: 2) { for x in stride(from: 0, to: size.width, by: 2) {
            let c = colour(x, y), l = simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722))
            steps[min(127, Int(l * 128))] += 1
            if l > 0.03, l < 0.3 { shade += c; dark += 1 }
            // Black and white have no colour on any day.
            if l > 0.08, l < 0.92 { colours += (c.max() - c.min()) / c.max(); all += 1 }
        } }
        let isDark = dark * 4 * 20 > size.width * size.height   // a twentieth of it at least
        var g = Glimpse(steps: steps, shade: isDark ? shade / Double(dark) : nil, colour: all > 0 ? colours / all : nil)
        // In the dark, or in blue light, the system doesn't find any faces. So it gets to see a better picture. The colours are still those of this one.
        let first = Light(for: [g]), bright = first.lift > 0.3 ? Spotter.render(shot, aim, size.width, size.height, steady, Finish(first, .natural)) : nil
        let look = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cvPixelBuffer: bright ?? picture).perform([look])
        g.faces = (look.results ?? []).filter { $0.confidence > 0.5 }.compactMap { f -> SIMD3<Double>? in
            // Only the middle, without hair, and of that the middle in brightness, without eyes and shine.
            let b = f.boundingBox, w = Double(size.width), h = Double(size.height)
            let xs = Int((b.midX - b.width * 0.25) * w)...Int((b.midX + b.width * 0.25) * w), ys = Int((1 - b.midY - b.height * 0.25) * h)...Int((1 - b.midY + b.height * 0.25) * h)
            guard xs.lowerBound >= 0, ys.lowerBound >= 0, xs.upperBound < size.width, ys.upperBound < size.height else { return nil }
            let all = ys.flatMap { y in xs.map { colour($0, y) } }.sorted { $0.y < $1.y }, part = all[(all.count / 4)..<max(all.count / 4 + 1, all.count * 3 / 4)]
            return part.reduce(.zero, +) / Double(part.count)
        }
        return g
    }
}
