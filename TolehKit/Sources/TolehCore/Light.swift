import Foundation
import simd

/// How the light and the colours of a clip are put right, before the mood of the whole video goes on top. Left alone it
/// changes nothing.
public struct Light: Codable, Hashable, Sendable {
    /// The brightness that turns black, and the one that turns white. Hazy footage gets its depth back this way.
    public var black = 0.0
    public var white = 1.0
    /// How much brighter the dark parts become, in stops. Bright parts get less and less of it, so a sky stays a sky.
    public var lift = 0.0
    /// From bluer to yellower, and from greener to pinker, -1...1.
    public var warmth = 0.0
    public var tint = 0.0
    /// From greyer to more colourful, -1...1.
    public var colour = 0.0
    /// In blue light, as in front of an aquarium, a face has next to no red in it, and more of nothing is still nothing.
    /// So much of the green takes its place, but only in the dark parts: the water stays blue.
    public var rescue = 0.0

    public static let lifts = -2.0...2.0

    public init(black: Double = 0, white: Double = 1, lift: Double = 0, warmth: Double = 0, tint: Double = 0, colour: Double = 0, rescue: Double = 0) {
        (self.black, self.white, self.lift, self.warmth, self.tint, self.colour, self.rescue) = (black, white, lift, warmth, tint, colour, rescue)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ k: CodingKeys, _ usual: Double, _ range: ClosedRange<Double>) throws -> Double { (try c.decodeIfPresent(Double.self, forKey: k) ?? usual).clamped(range) }
        self.init(black: try read(.black, 0, 0...0.4), white: try read(.white, 1, 0.5...1), lift: try read(.lift, 0, Self.lifts), warmth: try read(.warmth, 0, -1...1),
                  tint: try read(.tint, 0, -1...1), colour: try read(.colour, 0, -1...1), rescue: try read(.rescue, 0, 0...1))
    }

    /// Somewhere between two of them, for a view that swings from one clip to the next.
    public func mixed(with o: Light, _ part: Double) -> Light {
        func m(_ k: KeyPath<Light, Double>) -> Double { self[keyPath: k] + (o[keyPath: k] - self[keyPath: k]) * part }
        return Light(black: m(\.black), white: m(\.white), lift: m(\.lift), warmth: m(\.warmth), tint: m(\.tint), colour: m(\.colour), rescue: m(\.rescue))
    }

    /// What red, green and blue are multiplied by.
    public var gains: SIMD3<Double> {
        let g = SIMD3(exp(0.16 * warmth + 0.05 * tint), exp(-0.1 * tint), exp(-0.22 * warmth + 0.05 * tint))
        // Another colour, but no other brightness.
        return g / simd_dot(g, SIMD3(0.2126, 0.7152, 0.0722))
    }
}

/// What a clip looks like before anything is done about it: a few numbers taken from one of its pictures.
public struct Glimpse: Sendable {
    /// How much of the picture is this bright, in equal steps from black to white.
    public var steps: [Double]
    /// The average colour of its dark parts. Nil when it has none to speak of.
    public var shade: SIMD3<Double>?
    /// The average colour of every face in it.
    public var faces: [SIMD3<Double>]
    /// How colourful it is, from 0 for black and white to 1. Nil when nobody knows.
    public var colour: Double?

    public init(steps: [Double], shade: SIMD3<Double>? = nil, faces: [SIMD3<Double>] = [], colour: Double? = nil) { (self.steps, self.shade, self.faces, self.colour) = (steps, shade, faces, colour) }
}

extension Light {
    /// What suits a clip that looks like this. Careful on purpose: footage that is fine is left alone, and night stays night.
    public init(for seen: [Glimpse]) {
        self.init()
        let n = seen.map(\.steps.count).min() ?? 0
        guard n > 1 else { return }
        let steps = (0..<n).map { i in seen.reduce(0) { $0 + $1.steps[i] } }, all = steps.reduce(0, +)
        guard all > 0 else { return }
        /// The brightness that this part of the picture stays below.
        func level(_ part: Double) -> Double {
            var left = part * all
            for (i, s) in steps.enumerated() { if s >= left { return (Double(i) + (s > 0 ? left / s : 0)) / Double(n) }; left -= s }
            return 1
        }
        black = min(level(0.004) * 0.9, 0.1)
        white = (level(0.996) / 0.97).clamped(0.66...1)
        /// The lift that takes a brightness into this range; see `Tone` in the shader.
        func stops(_ v: Double, into range: ClosedRange<Double>) -> Double {
            let x = ((v - black) / (white - black)).clamped(0.02...0.98), t = x.clamped(range)
            return log2(t * (1 - x) / (x * (1 - t)))
        }
        let middle = stops(level(0.5), into: 0.36...0.6)
        let faces = seen.flatMap(\.faces).filter { $0.min() > 0.004 }, bright = faces.map { simd_dot($0, SIMD3(0.2126, 0.7152, 0.0722)) }.sorted()
        // People first: against a bright sky everything but them is bright enough.
        let want = faces.isEmpty ? 0.7 * middle : 0.8 * stops(bright[bright.count / 2], into: 0.46...0.64) + 0.2 * middle
        lift = want > 0 ? min(0.85 * want, 1.8) : max(0.5 * want, -0.5)

        func middling(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        // A grey day takes the colour out of everything. Some of it can be had back.
        let colours = seen.compactMap(\.colour)
        if !colours.isEmpty { colour = ((0.3 - middling(colours)) / 0.2).clamped(0...1) * 0.6 }

        // The camera is good at telling what colour the light is, except when the light is coloured. In front of an
        // aquarium, all that isn't water gives it away: people, walls and the floor should add up to some sort of grey.
        let shades = seen.compactMap(\.shade).filter { $0.min() > 1e-3 }
        guard !shades.isEmpty else { return }
        let shade = (red: middling(shades.map { $0.x / $0.y }), blue: middling(shades.map { $0.z / $0.y }))
        if shade.red < 0.62 { rescue = min(0.6, 0.9 * (1 - shade.red)) }
        // So do faces: any skin has more red in it than green, and less blue.
        guard !faces.isEmpty else { return }
        let red = middling(faces.map { $0.x / $0.y }), blue = middling(faces.map { $0.z / $0.y })
        if red < 0.85, shade.red < 0.85 {
            rescue = max(rescue, min(0.6, 1.04 - red))
        } else if rescue == 0 {
            /// Only as far as the faces and all the rest agree. A visor in the sun isn't blue because of the light.
            func both(_ a: Double, _ b: Double) -> Double { a * b > 0 ? (abs(a) < abs(b) ? a : b) * 0.5 : 0 }
            let more = both(log(red.clamped(1.14...1.46) / red), -log(shade.red)), less = both(log(blue.clamped(0.7...0.96) / blue), -log(shade.blue))
            warmth = ((more - less) / 0.38).clamped(-0.4...0.4)
            tint = ((more - 0.16 * warmth) / 0.15).clamped(-0.4...0.4)
        }
    }

    /// The same for clips that follow each other: those of one video are in the same light, so that one shot can't be blue
    /// and the next one yellow.
    public static func agreed(_ lights: [Light], _ videos: [UUID]) -> [Light] {
        zip(lights, videos).map { l, v in
            let same = zip(lights, videos).filter { $0.1 == v }.map(\.0)
            func mean(_ k: KeyPath<Light, Double>) -> Double { same.reduce(0) { $0 + $1[keyPath: k] } / Double(same.count) }
            func near(_ k: KeyPath<Light, Double>, _ part: Double) -> Double { l[keyPath: k] + (mean(k) - l[keyPath: k]) * part }
            return Light(black: near(\.black, 0.4), white: near(\.white, 0.4), lift: near(\.lift, 0.3), warmth: near(\.warmth, 0.8), tint: near(\.tint, 0.8), colour: near(\.colour, 0.6), rescue: near(\.rescue, 0.6))
        }
    }
}

/// The look of the whole video.
public enum Mood: String, Codable, CaseIterable, Sendable {
    /// Nothing is done at all.
    case plain
    case natural, vivid, warm, film

    /// What a first draft gets. Colours that nobody notices look better for longer than those that shout.
    public static let usual = Mood.natural

    /// What goes into a look. All of them are parts of something, 0...1, unless it says so.
    public struct Recipe: Sendable {
        /// Darker darks and brighter brights.
        public var contrast = 0.0
        /// Stronger colours, most of all the weak ones, and least of all skin. Can be below 0.
        public var colour = 0.0
        /// Brings out the shapes of things, as light from the side does.
        public var clarity = 0.0
        public var sharpness = 0.0
        /// Darker corners.
        public var corners = 0.0
        /// Black that isn't quite black.
        public var fade = 0.0
        /// What the dark and the bright parts are tinted with: red, green and blue to add.
        public var dark = SIMD3<Double>.zero, bright = SIMD3<Double>.zero
    }

    public var recipe: Recipe {
        switch self {
        case .plain: Recipe()
        case .natural: Recipe(contrast: 0.22, colour: 0.25, clarity: 0.14, sharpness: 0.7)
        case .vivid: Recipe(contrast: 0.42, colour: 0.7, clarity: 0.28, sharpness: 0.85, corners: 0.1)
        case .warm: Recipe(contrast: 0.3, colour: 0.4, clarity: 0.16, sharpness: 0.7, corners: 0.12, dark: SIMD3(0.012, 0, -0.014), bright: SIMD3(0.035, 0.004, -0.05))
        case .film: Recipe(contrast: 0.42, colour: 0.02, clarity: 0.12, sharpness: 0.55, corners: 0.2, fade: 0.035, dark: SIMD3(-0.02, 0.003, 0.03), bright: SIMD3(0.04, 0.002, -0.045))
        }
    }
}
