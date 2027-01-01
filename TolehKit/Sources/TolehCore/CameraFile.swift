import Foundation
import simd

/// What an Insta360 camera writes after the video itself: how its lenses bend, and how it moved.
public struct CameraFile: Sendable {
    public var model: String
    public var rig: LensRig?
    public var motion: MotionTape?
    /// Seconds the sensor takes to read one frame, top row to bottom row.
    public var readout: Double
    /// When the middle row of each frame was read, on the motion sensor's clock. The clock's zero is the first frame.
    public var frameClock: [Double]
    /// Each lens is in a file of its own.
    public var isHalf: Bool

    private static let magic = Data("8db42d694ccc418790edff439fe026bf".utf8)
    private static let footer = 72

    /// Nil when the file isn't from an Insta360 camera.
    public static func read(_ url: URL, tracks: Int) throws -> CameraFile? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size > UInt64(footer) else { return nil }
        func bytes(at offset: UInt64, _ count: Int) throws -> Data? {
            guard count >= 0, offset <= size, UInt64(count) <= size - offset else { return nil }
            try file.seek(toOffset: offset)
            let d = try file.read(upToCount: count) ?? Data()
            return d.count == count ? Data(d) : nil
        }
        guard let end = try bytes(at: size - UInt64(footer), footer), end.suffix(32) == magic else { return nil }
        let trailer = UInt64(end.number(at: 32, UInt32.self))
        guard trailer >= UInt64(footer), trailer <= size else { return nil }
        let start = size - trailer

        // Where the records are: from the table at the end, or by walking back from it when there is none.
        var records: [UInt8: (offset: UInt64, size: Int)] = [:]
        var at = size - UInt64(footer)
        if let last = try bytes(at: at - min(at, 6), 6), last[1] == 0 {
            let length = Int(last.number(at: 2, UInt32.self))
            if let table = try bytes(at: at >= UInt64(6 + length) ? at - UInt64(6 + length) : size, length) {
                for i in stride(from: 0, through: table.count - 10, by: 10) where table[i] != 0 {
                    records[table[i]] = (start + UInt64(table.number(at: i + 6, UInt32.self)), Int(table.number(at: i + 2, UInt32.self)))
                }
            }
        }
        if records.isEmpty {
            for _ in 0..<256 where at >= start + 6 {
                guard let head = try bytes(at: at - 6, 6) else { break }
                let length = Int(head.number(at: 2, UInt32.self))
                guard at >= start + UInt64(6 + length) else { break }
                at -= UInt64(6 + length)
                records[head[1]] = (at, length)
            }
        }
        func record(_ id: UInt8) throws -> Data? { try records[id].flatMap { try bytes(at: $0.offset, $0.size) } }
        guard let about = try record(1) else { return nil }
        return CameraFile(about: Fields(about), gyro: try record(3), exposures: try record(4), tracks: tracks)
    }

    init(about f: Fields, gyro: Data?, exposures: Data?, tracks: Int) {
        model = f.text(2) ?? "Insta360"
        readout = abs(f.double(25) ?? 0) / 1000
        if !(readout < 0.1) { readout = 0 }
        // 1: one lens per file. A camera that says nothing about its layout is an older one that does the same.
        isHalf = tracks < 2 && (f.int(79) == 1 || f.int(131) == 2 || (f.int(79) ?? 0) == 0 && (f.int(80) ?? 0) == 0 && (f.int(131) ?? 0) == 0)

        let window = f.message(27).flatMap { w -> LensRig.Window? in
            guard let a = w.int(1), let b = w.int(2), let c = w.int(3), let d = w.int(4), a > 0, b > 0, c > 0, d > 0 else { return nil }
            return .init(source: Vec2(Double(a), Double(b)), kept: Vec2(Double(c), Double(d)), shift: Vec2(Double(w.int(5) ?? 0), Double(w.int(6) ?? 0)))
        }
        // The newest description of the lenses first.
        rig = [111, 54].lazy.compactMap { f.text($0) }.compactMap { LensRig($0, window: window) }.first
        rig?.place(tracks: tracks, reversed: f.int(80) == 1 && f.int(131) != 1)

        // Raw readings count in microseconds, older ones in milliseconds.
        let raw = f.int(62) == 1, tick = raw ? 1e-6 : 1e-3
        let first = Double(f.int(24) ?? 0) * tick
        // Field 28 names a delay of the motion sensor of 1 to 2 ms. The pictures say otherwise: see Motion.pose.
        let ranges = f.message(65)
        motion = nil
        if let gyro, let rig, let axes = Self.sensorAxes(model: model, mount: rig.mount) {
            motion = MotionTape(gyro, raw: raw, tick: tick, zero: first, pullRange: Double(ranges?.int(1) ?? 16), turnRange: Double(ranges?.int(2) ?? 2000), axes: axes)
        }
        frameClock = []
        if let e = exposures {
            let step = f.int(176) == 1 ? 18 : 16
            let times = stride(from: 0, through: e.count - step, by: step).map { Double(e.number(at: $0, UInt64.self)) * tick - first }
            // Frames taken before you pressed the button are listed but not in the video.
            frameClock = Array(times.drop { $0 < -0.004 })
        }
    }

    /// How the motion sensor sits in the camera: turns its readings into the scene's axes.
    ///
    /// Measured on an X5 and an X6 (the sun and the clouds have to stand still while the camera moves). The X3 and X4 are
    /// described the same way by telemetry-parser. Other cameras differ, so their footage isn't steadied.
    static func sensorAxes(model: String, mount m: Vec3) -> Mat3? {
        guard ["Insta360 X3", "Insta360 X4", "Insta360 X5", "Insta360 X6"].contains(model) else { return nil }
        let toLens = Turn.z(m.z.radians) * Turn.y(m.y.radians) * Turn.x(m.x.radians)
        return Mat3(rows: [Vec3(0, 0, -1), Vec3(0, 1, 0), Vec3(1, 0, 0)]) * toLens
    }
}

/// The camera's movement as its sensors recorded it, in the scene's axes.
public struct MotionTape: Sendable, Equatable {
    /// Seconds from the first frame of the video; earlier readings are below zero.
    public var times: [Double] = []
    /// Turning speed in radians a second.
    public var turn: [SIMD3<Float>] = []
    /// What the camera weighs on, in g. Points up while it is held still.
    public var pull: [SIMD3<Float>] = []

    public init(times: [Double], turn: [SIMD3<Float>], pull: [SIMD3<Float>]) {
        self.times = times
        self.turn = turn
        self.pull = pull
    }

    init?(_ data: Data, raw: Bool, tick: Double, zero: Double, pullRange: Double, turnRange: Double, axes: Mat3) {
        let step = raw ? 20 : 56, count = data.count / step
        guard count > 10 else { return nil }
        times.reserveCapacity(count)
        turn.reserveCapacity(count)
        pull.reserveCapacity(count)
        let (g, w) = (pullRange / 32768, (turnRange / 32768).radians)
        data.withUnsafeBytes { b in
            for i in 0..<count {
                let at = i * step, t = Double(b.loadUnaligned(fromByteOffset: at, as: UInt64.self).littleEndian) * tick - zero
                guard t > (times.last ?? -.infinity) else { continue }
                func value(_ k: Int) -> Double {
                    raw ? Double(b.loadUnaligned(fromByteOffset: at + 8 + 2 * k, as: UInt16.self).littleEndian) - 32768
                        : Double(bitPattern: b.loadUnaligned(fromByteOffset: at + 8 + 8 * k, as: UInt64.self).littleEndian)
                }
                let p = axes * Vec3(value(0), value(1), value(2)) * (raw ? g : 1), r = axes * Vec3(value(3), value(4), value(5)) * (raw ? w : 1)
                guard simd_length(p).isFinite, simd_length(r).isFinite else { continue }
                times.append(t)
                pull.append(SIMD3<Float>(p))
                turn.append(SIMD3<Float>(r))
            }
        }
        guard times.count > 10 else { return nil }
    }
}

extension Data {
    /// A little-endian number. The caller checks that it fits.
    func number<T: FixedWidthInteger>(at offset: Int, _ type: T.Type) -> T {
        withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}

/// Just enough of the protobuf format to pick fields out by number. Stops quietly at anything malformed.
struct Fields {
    private enum Value { case int(UInt64), bytes(Data) }
    private var values: [Int: Value] = [:]

    init(_ d: Data) {
        let b = [UInt8](d)
        var i = 0
        func varint() -> UInt64? {
            var (r, s) = (UInt64(0), UInt64(0))
            while i < b.count, s < 64 {
                let c = b[i]
                i += 1
                r |= UInt64(c & 127) << s
                if c & 128 == 0 { return r }
                s += 7
            }
            return nil
        }
        while i < b.count {
            guard let k = varint(), k >> 3 > 0, k >> 3 < 1 << 29 else { return }
            let field = Int(k >> 3), length: Int
            switch k & 7 {
            case 0:
                guard let v = varint() else { return }
                values[field] = .int(v)
                continue
            case 1: length = 8
            case 5: length = 4
            case 2:
                guard let v = varint(), v <= UInt64(b.count) else { return }
                length = Int(v)
            default: return
            }
            guard length <= b.count - i else { return }
            values[field] = .bytes(Data(b[i..<(i + length)]))
            i += length
        }
    }

    func int(_ n: Int) -> Int? { if case .int(let v)? = values[n] { Int(truncatingIfNeeded: v) } else { nil } }
    func double(_ n: Int) -> Double? { if case .bytes(let d)? = values[n], d.count == 8 { Double(bitPattern: d.number(at: 0, UInt64.self)) } else { nil } }
    func text(_ n: Int) -> String? { if case .bytes(let d)? = values[n], !d.isEmpty { String(data: d, encoding: .utf8) } else { nil } }
    func message(_ n: Int) -> Fields? { if case .bytes(let d)? = values[n] { Fields(d) } else { nil } }
}
