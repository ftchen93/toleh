import CoreVideo
import Foundation
import simd
import TolehCore
import Vision

/// Looks for animals all around: the flock on the other side of the pond as well as the dog right here.
///
/// In a view wide enough to find people in, a flock is a few dots, and nobody could name them. Narrow views leave no doubt. So
/// this goes all round in small ones, and where there seems to be something, once more in still smaller ones, close together.
/// Those also tell where exactly they are and how far they spread.
enum Naturalist {
    /// How sure it has to be for a second look, and after that one.
    private static let seems = 0.38, isSure = 0.6

    /// All directions but straight up and straight down.
    static let around = views(45, step: 33.75, pitches: [40, 6.25, -27.5, -61.25])

    private static func views(_ fov: Double, step: Double, pitches: [Double]) -> [Aim] {
        pitches.flatMap { pitch in
            let n = Int((360 * max(cos(pitch.radians), 0.3) / step).rounded(.up))
            return (0..<n).map { Aim(yaw: 360 * Double($0) / Double(n), pitch: pitch, fov: fov) }
        }
    }

    static func animals(in shot: Shot) throws -> [Animal] {
        var hits: [(spot: Spot, sure: Double)] = []
        for aim in around { if let j = try judge(shot, aim), j.sure > 0.25 { hits.append((aim.spot, j.sure)) } }
        var out: [Animal] = []
        // The densest spot first. Three groups are more than any video needs.
        while out.count < 3, hits.contains(where: { $0.sure > seems }) {
            func much(_ s: Spot) -> Double { hits.reduce(0) { $0 + $1.sure * $1.sure * exp(-pow(s.away(from: $1.spot) / 25, 2)) } }
            let top = hits.max { much($0.spot) < much($1.spot) }!.spot, near = hits.filter { $0.spot.away(from: top) < 40 }
            let middle = Spot(near.reduce(Vec3.zero) { $0 + $1.spot.direction * $1.sure * $1.sure }), found = try closer(shot, middle)
            if let found { out.append(found) }
            let done = found.map { ($0.spot, max(42, $0.width / 2 + 25)) } ?? (middle, 42)
            hits.removeAll { $0.spot.away(from: done.0) < done.1 || $0.spot.away(from: top) < 1 }
        }
        return out
    }

    /// The second look: whether there is anything, and if so where exactly.
    private static func closer(_ shot: Shot, _ middle: Spot) throws -> Animal? {
        let step = 15.0, fov = 30.0
        var all: [(spot: Spot, sure: Double, kind: Animal.Kind)] = []
        for row in [-1.5, -0.5, 0.5, 1.5] {
            let pitch = (middle.pitch + row * step).clamped(-80...80)
            for column in [-2.5, -1.5, -0.5, 0.5, 1.5, 2.5] {
                let aim = Aim(yaw: middle.yaw + column * step / max(cos(pitch.radians), 0.3), pitch: pitch, fov: fov)
                if let j = try judge(shot, aim) { all.append((aim.spot, j.sure, j.kind)) }
            }
        }
        guard let most = all.map(\.sure).max(), most >= isSure else { return nil }
        let good = all.filter { $0.sure >= max(0.4, most / 2) }
        // One small view alone may be anything.
        guard good.count > 1 || most > 0.85 else { return nil }
        let spot = Spot(good.reduce(Vec3.zero) { $0 + $1.spot.direction * $1.sure * $1.sure })
        let kind = Animal.Kind.allCases.max { a, b in good.filter { $0.kind == a }.reduce(0) { $0 + $1.sure } < good.filter { $0.kind == b }.reduce(0) { $0 + $1.sure } }!
        func spread(_ v: [Double]) -> Double { max(8, v.max()! - v.min()! + step - fov) }
        var animal = Animal(kind, spot: spot, width: spread(good.map { ($0.spot.yaw - spot.yaw).wrapped * cos(spot.pitch.radians) }), height: spread(good.map(\.spot.pitch)), sure: most, beauty: 0)
        if kind == .cat || kind == .dog { if let b = try box(shot, spot) { (animal.spot, animal.width, animal.height) = b } else if most < 0.85 { return nil } }
        if let picture = Spotter.render(shot, Aim(yaw: animal.spot.yaw, pitch: animal.spot.pitch, fov: max(104, animal.width * 1.6)), 480, 480, .turns) {
            let beauty = VNCalculateImageAestheticsScoresRequest()
            try VNImageRequestHandler(cvPixelBuffer: picture).perform([beauty])
            animal.beauty = Double(beauty.results?.first?.overallScore ?? 0)
        }
        return animal
    }

    /// Cats and dogs the system finds by itself, to the pixel. What it doesn't find is a cushion.
    private static func box(_ shot: Shot, _ middle: Spot) throws -> (Spot, Double, Double)? {
        let aim = Aim(yaw: middle.yaw, pitch: middle.pitch, fov: 74), map = PictureMap(aim, aspect: 1), ask = VNRecognizeAnimalsRequest()
        guard let picture = Spotter.render(shot, aim, 640, 640, .turns) else { return nil }
        try VNImageRequestHandler(cvPixelBuffer: picture).perform([ask])
        guard let b = ask.results?.filter({ $0.confidence > 0.4 }).max(by: { $0.boundingBox.height < $1.boundingBox.height })?.boundingBox else { return nil }
        func at(_ x: Double, _ y: Double) -> Spot { Spot(map.direction(Vec2(x, 1 - y))) }
        return (at(b.midX, b.midY), at(b.minX, b.midY).away(from: at(b.maxX, b.midY)), at(b.midX, b.minY).away(from: at(b.midX, b.maxY)))
    }

    /// Whether one view shows an animal, and what kind.
    private static func judge(_ shot: Shot, _ aim: Aim) throws -> (sure: Double, kind: Animal.Kind)? {
        guard let picture = Spotter.render(shot, aim, 360, 360, .turns) else { return nil }
        let ask = VNClassifyImageRequest()
        try VNImageRequestHandler(cvPixelBuffer: picture).perform([ask])
        var share: [String: Double] = [:]
        for r in ask.results ?? [] where r.confidence > 0.1 { share[r.identifier] = Double(r.confidence) }
        guard let animal = share["animal"] else { return (0, .other) }
        func most(_ names: [String]) -> Double { names.compactMap { share[$0] }.max() ?? 0 }
        // Whatever looks like an animal but was made by somebody.
        let sure = max(0, animal - most(["stuffed_animals", "toy", "statue", "illustrations", "carousel", "costume", "origami", "figurine"]))
        let kinds: [(Animal.Kind, Double)] = [(.bird, most(["bird"])), (.fish, most(["fish", "jellyfish", "cephalopod", "seahorse", "starfish"])), (.cat, most(["cat", "adult_cat", "kitten"])), (.dog, most(["dog"]))]
        let best = kinds.max { $0.1 < $1.1 }!
        return (sure, best.1 > animal * 0.5 ? best.0 : .other)
    }
}
