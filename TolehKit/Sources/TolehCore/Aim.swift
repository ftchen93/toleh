import Foundation
import simd

public typealias Vec2 = SIMD2<Double>
public typealias Vec3 = SIMD3<Double>
public typealias Mat3 = simd_double3x3

/// Everywhere in Toleh, x points right, y down and z ahead.
public enum Turn {
    public static func x(_ a: Double) -> Mat3 { Mat3(rows: [Vec3(1, 0, 0), Vec3(0, cos(a), -sin(a)), Vec3(0, sin(a), cos(a))]) }
    public static func y(_ a: Double) -> Mat3 { Mat3(rows: [Vec3(cos(a), 0, sin(a)), Vec3(0, 1, 0), Vec3(-sin(a), 0, cos(a))]) }
    public static func z(_ a: Double) -> Mat3 { Mat3(rows: [Vec3(cos(a), -sin(a), 0), Vec3(sin(a), cos(a), 0), Vec3(0, 0, 1)]) }
}

extension Double {
    public var radians: Double { self * .pi / 180 }
    public var degrees: Double { self * 180 / .pi }
    /// The same angle between -180 and 180.
    public var wrapped: Double { self - 360 * ((self + 180) / 360).rounded(.down) }
    public func clamped(_ r: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }

    /// What somebody typed into a number box, brought into range. Nil if that isn't a number.
    ///
    /// People type anything, "1e999" too, and turning a number like that into an Int ends the app.
    public init?(typed: String, in range: ClosedRange<Double>) {
        guard let v = Double(typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), v.isFinite else { return nil }
        self = v.clamped(range)
    }
}

/// A place on the sphere around the camera, in degrees: yaw to the right, pitch up.
public struct Spot: Codable, Hashable, Sendable {
    public var yaw: Double
    public var pitch: Double

    public init(yaw: Double, pitch: Double) {
        self.yaw = yaw
        self.pitch = pitch
    }

    public init(_ d: Vec3) {
        let n = simd_normalize(d)
        yaw = atan2(n.x, n.z).degrees
        pitch = asin((-n.y).clamped(-1...1)).degrees
    }

    public var direction: Vec3 {
        let (a, b) = (yaw.radians, pitch.radians)
        return Vec3(cos(b) * sin(a), -sin(b), cos(b) * cos(a))
    }

    /// The angle between two places, in degrees.
    public func away(from other: Spot) -> Double {
        atan2(simd_length(simd_cross(direction, other.direction)), simd_dot(direction, other.direction)).degrees
    }
}

/// Where the picture looks and how much of the scene it takes in. Angles are in degrees.
public struct Aim: Codable, Hashable, Sendable {
    /// To the right. Not wrapped, so a move can go round more than once.
    public var yaw: Double
    /// Up.
    public var pitch: Double
    /// How far the picture leans, clockwise.
    public var lean: Double
    /// The angle seen across the picture's longer side.
    public var fov: Double

    /// From high above, or up into the sky: there the picture is about everything at once, not about something in the middle of it.
    var isFarOff: Bool { pitch < -60 || pitch > 35 || fov > 240 }

    public static let fovRange = 20.0...330.0
    public static let start = Aim(yaw: 0, pitch: 0, lean: 0, fov: 100)

    public init(yaw: Double, pitch: Double, lean: Double = 0, fov: Double = 100) {
        self.yaw = yaw
        self.pitch = pitch
        self.lean = lean
        self.fov = fov
    }

    public var spot: Spot { Spot(yaw: yaw.wrapped, pitch: pitch) }

    /// Turns the picture's own axes into the scene's.
    public var rotation: Mat3 { Turn.y(yaw.radians) * Turn.x(pitch.radians) * Turn.z(-lean.radians) }

    /// 0 draws like an ordinary lens, with straight lines kept straight; 1 bends them the way a tiny planet does.
    /// An ordinary lens can't go past 180 degrees and stretches the corners long before that, so wide views bend.
    public var bend: Double {
        let t = ((fov - 75) / 95).clamped(0...1)
        return t * t * (3 - 2 * t)
    }

    /// The same view, with its yaw written as the turn nearest to `other`.
    public func near(_ other: Double) -> Aim {
        var a = self
        a.yaw = other + (yaw - other).wrapped
        return a
    }
}

/// The flat picture that an aim gives: which way each point of it looks, and back.
public struct PictureMap: Sendable {
    public let rotation: Mat3
    public let bend: Double
    /// Half the picture's width and height, in the flat units that `radius` returns.
    public let half: Vec2

    /// - Parameter aspect: width divided by height.
    public init(_ aim: Aim, aspect: Double) {
        rotation = aim.rotation
        bend = aim.bend
        let reach = Self.radius(aim.fov.clamped(Aim.fovRange).radians / 2, bend: bend)
        half = aspect >= 1 ? Vec2(reach, reach / aspect) : Vec2(reach * aspect, reach)
    }

    /// How far from the picture's centre something at this angle from the middle of the view lands.
    static func radius(_ angle: Double, bend: Double) -> Double { (1 + bend) * sin(angle) / (bend + cos(angle)) }

    /// The direction in the picture's own axes. `p` runs from 0,0 at the top left to 1,1 at the bottom right.
    public func ray(_ p: Vec2) -> Vec3 {
        let q = (p * 2 - 1) * half / (1 + bend)
        let k2 = simd_length_squared(q)
        let c = ((1 + k2 * (1 - bend * bend)).squareRoot() - k2 * bend) / (1 + k2)
        return Vec3(q.x * (bend + c), q.y * (bend + c), c)
    }

    /// The direction in the scene.
    public func direction(_ p: Vec2) -> Vec3 { rotation * ray(p) }

    /// Where in the picture a direction shows, which can be outside 0...1. Nil when it can't be drawn at all.
    public func point(_ direction: Vec3) -> Vec2? {
        let d = rotation.transpose * simd_normalize(direction)
        let scale = bend + d.z
        guard scale > 1e-3 else { return nil }
        return (Vec2(d.x, d.y) * (1 + bend) / scale / half + 1) / 2
    }

    /// Points along the picture's edge, as directions in the scene.
    public func outline(each side: Int = 16) -> [Vec3] {
        let steps = (0..<side).map { Double($0) / Double(side) }
        let edge = steps.map { Vec2($0, 0) } + steps.map { Vec2(1, $0) } + steps.map { Vec2(1 - $0, 1) } + steps.map { Vec2(0, 1 - $0) }
        return edge.map(direction)
    }
}

extension Aim {
    /// Turns the view so that a place in the scene shows at `p`: what dragging the picture does.
    public func putting(_ place: Vec3, at p: Vec2, aspect: Double) -> Aim {
        var a = self
        let want = Vec2(p.x, p.y)
        func miss(_ a: Aim) -> Vec2? { PictureMap(a, aspect: aspect).point(place).map { $0 - want } }
        for _ in 0..<12 {
            guard let m = miss(a) else { break }
            if simd_length(m) < 1e-6 { break }
            var (b, c) = (a, a)
            b.yaw += 0.01
            c.pitch += a.pitch > 0 ? -0.01 : 0.01
            guard let mb = miss(b), let mc = miss(c) else { break }
            let dy = (mb - m) / 0.01, dp = (mc - m) / (c.pitch - a.pitch)
            let det = dy.x * dp.y - dp.x * dy.y
            guard abs(det) > 1e-9 else { break }
            let yaw = -(m.x * dp.y - dp.x * m.y) / det, pitch = -(dy.x * m.y - m.x * dy.y) / det
            // Near straight up or down a small drag asks for a huge turn; take it in steps.
            let step = min(1, 25 / max(abs(yaw), abs(pitch), 1e-9))
            a.yaw += yaw * step
            a.pitch = (a.pitch + pitch * step).clamped(-90...90)
        }
        return a
    }
}
