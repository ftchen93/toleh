import Foundation
import simd
@testable import TolehCore

/// Writes the part an Insta360 camera adds after the video, with whatever lenses and movement a test asks for.
public struct FakeCamera {
    /// Calibration strings from a real X5, in the older and the newer form. An X6 writes only the newer.
    public static let v3 = "2_2.000000_4269.530_4269.670_2688.390_2703.290_0.402_-0.432_90.003_0.000000_0.000000_0.000000_0.18702514_2.01072550_-3.01867962_-0.00028597_-0.00027196_10752_5376_113_2.000000_4276.260_4277.820_8078.340_2692.770_-0.391_-0.355_89.578_-0.002706_-0.000147_-0.032249_0.19422133_1.97706831_-2.96845055_0.00193654_-0.00116275_10752_5376_113_197632"
    public static let v6 = "2_2.000000_4266.040_4266.390_2689.250_2703.080_0.409_-0.381_89.965_0.000000_0.000000_0.000000_0.24259843_1.33183777_0.03402105_-4.60448074_0.00000000_-0.00078776_-0.00109209_0.01341257_0.00341814_-0.00505066_0.00070317_-0.00831295_-0.00288465_10752_5376_113_2.000000_4273.750_4275.240_8079.520_2688.520_-0.574_-0.313_89.604_-0.000202_-0.000151_-0.031897_0.23359746_1.47924089_-0.63781452_-3.66537929_0.00000000_-0.00160438_0.00146465_0.01153687_-0.00606955_-0.00421255_0.00088728_-0.00692103_0.01957353_10752_5376_113_394240"

    public var model = "Insta360 X6"
    public var offsets: [Int: String] = [111: v6]
    public var readoutMs = 21.0
    public var frames = 60
    public var fps = 30.0
    /// The numbers the camera states about its tracks: lens 0 is in the second one.
    public var layout: [Int: UInt64] = [79: 2, 80: 1, 131: 4]
    public var table = true
    /// Seconds before the first frame at which the sensor starts. It goes on for as long after the last.
    public var before = 0.6
    /// The lenses' orientation: turns directions in the rig into a level scene.
    public var pose: (Double) -> simd_quatd = { _ in simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
    public var bump: (Double) -> Vec3 = { _ in .zero }
    /// What the turning sensor reads while held still, in degrees a second.
    public var bias = Vec3.zero

    public init() {}

    static func varint(_ v: UInt64) -> [UInt8] {
        var (v, out) = (v, [UInt8]())
        repeat { out.append(UInt8(v & 127) | (v > 127 ? 128 : 0)); v >>= 7 } while v > 0
        return out
    }
    static func int(_ n: Int, _ v: UInt64) -> [UInt8] { varint(UInt64(n << 3)) + varint(v) }
    static func bytes(_ n: Int, _ d: [UInt8]) -> [UInt8] { varint(UInt64(n << 3 | 2)) + varint(UInt64(d.count)) + d }
    static func double(_ n: Int, _ v: Double) -> [UInt8] { varint(UInt64(n << 3 | 1)) + le(v.bitPattern) }
    static func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }

    /// Reads the file back the way the app does.
    public func file(tracks: Int = 2) throws -> CameraFile? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).insv")
        try trailer().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try CameraFile.read(url, tracks: tracks)
    }

    public func trailer() -> Data {
        let first = 5_000_000.0   // microseconds on the camera's clock
        var about = Self.bytes(1, Array("TEST".utf8)) + Self.bytes(2, Array(model.utf8)) + Self.int(24, UInt64(first)) + Self.double(25, readoutMs)
        about += Self.bytes(27, Self.int(1, 5376) + Self.int(2, 5376) + Self.int(3, 5312) + Self.int(4, 5312) + Self.int(5, 0) + Self.int(6, 0))
        // Real files state a delay of the motion sensor here (28), but don't have one.
        about += Self.double(28, 1.6) + Self.int(29, 1) + Self.int(62, 1) + Self.bytes(65, Self.int(1, 32) + Self.int(2, 2000))
        for (n, v) in layout.sorted(by: { $0.key < $1.key }) { about += Self.int(n, v) }
        for (n, t) in offsets.sorted(by: { $0.key < $1.key }) { about += Self.bytes(n, Array(t.utf8)) }

        var gyro = [UInt8]()
        let mount = offsets[111].flatMap { LensRig($0, window: nil) } ?? offsets[54].flatMap { LensRig($0, window: nil) }
        let toSensor = (mount.flatMap { CameraFile.sensorAxes(model: "Insta360 X6", mount: $0.mount) } ?? matrix_identity_double3x3).transpose
        for i in 0..<Int((before + Double(frames) / fps + 0.6) * 1000) {
            let t = Double(i) / 1000 - before, h = 0.0005
            let a = pose(t - h), b = pose(t + h), q = pose(t)
            let turn = toSensor * (Motion.vector(a.inverse * b) / (2 * h))
            let pull = toSensor * q.inverse.act(Vec3(0, -1, 0) + bump(t))
            gyro += Self.le(UInt64(first + t * 1e6))
            func word(_ v: Double, _ range: Double) -> [UInt8] { Self.le(UInt16((v / range * 32768 + 32768).rounded().clamped(0...65535))) }
            for k in 0..<3 { gyro += word(pull[k], 32) }
            for k in 0..<3 { gyro += word(turn[k].degrees + bias[k], 2000) }
        }
        var shots = [UInt8]()
        for i in -5..<(frames + 2) { shots += Self.le(UInt64(first + Double(i) / fps * 1e6)) + Self.le((0.001).bitPattern) }

        var out = [UInt8](repeating: 0xAB, count: 40), index: [(UInt8, UInt8, Int, Int)] = []
        for (id, kind, body) in [(UInt8(3), UInt8(0), gyro), (4, 0, shots), (1, 1, about)] {
            index.append((id, kind, body.count, out.count))
            out += body + [kind, id] + Self.le(UInt32(body.count))
        }
        if table {
            var t = [UInt8](repeating: 0, count: 50)
            for (n, e) in index.enumerated() { t.replaceSubrange((n * 10)..<(n * 10 + 10), with: [e.0, e.1] + Self.le(UInt32(e.2)) + Self.le(UInt32(e.3))) }
            out += t + [0, 0] + Self.le(UInt32(t.count))
        } else {
            out.removeFirst(40)
        }
        out += [UInt8](repeating: 0, count: 32) + Self.le(UInt32(out.count + 72)) + Self.le(UInt32(3)) + Array("8db42d694ccc418790edff439fe026bf".utf8)
        return Data(out)
    }
}
