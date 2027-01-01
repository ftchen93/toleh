import CoreVideo
import Foundation
import simd
import Testing
import TolehFakes
@testable import TolehCore
@testable import TolehMedia

/// A scene that is known exactly in every direction: soft waves of colour without any edges.
func scene(_ d: Vec3) -> Vec3 {
    Vec3(0.5 + 0.35 * sin(5 * d.x + 2 * d.y), 0.5 + 0.35 * sin(6 * d.y - 3 * d.z + 1), 0.5 + 0.35 * cos(5 * d.z + 4 * d.x))
}

func buffer(_ w: Int, _ h: Int, _ format: OSType = kCVPixelFormatType_32BGRA) -> CVPixelBuffer {
    var b: CVPixelBuffer?
    CVPixelBufferCreate(nil, w, h, format, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
    return b!
}

/// Fills a buffer with a colour for every spot, given as 0...1 across and down. Sixteen-bit floats would be nicer; eight bits do.
func paint(_ b: CVPixelBuffer, _ colour: @escaping (Vec2) -> Vec3) {
    CVPixelBufferLockBaseAddress(b, [])
    defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let (w, h, row) = (CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b), CVPixelBufferGetBytesPerRow(b))
    nonisolated(unsafe) let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
    nonisolated(unsafe) let colour = colour
    DispatchQueue.concurrentPerform(iterations: h) { y in
        for x in 0..<w {
            let c = colour(Vec2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h)))
            let p = base + y * row + x * 4
            for (i, v) in [c.z, c.y, c.x, 1].enumerated() { p[i] = UInt8((v * 255).rounded().clamped(0...255)) }
        }
    }
}

func sphere(_ p: Vec2) -> Vec3 { Spot(yaw: (p.x - 0.5) * 360, pitch: (0.5 - p.y) * 180).direction }

/// The colours of an image, 0...1.
struct Pixels {
    let w: Int, h: Int, data: Data
    init(w: Int, h: Int, data: Data) { (self.w, self.h, self.data) = (w, h, data) }
    init(_ i: CGImage) { self.init(w: i.width, h: i.height, data: i.dataProvider!.data! as Data) }
    subscript(x: Int, y: Int) -> Vec3 { let o = (y * w + x) * 4; return Vec3(Double(data[o + 2]), Double(data[o + 1]), Double(data[o])) / 255 }

    /// The largest and the average difference from what a view ought to show.
    func off(_ want: (Vec2) -> Vec3) -> (worst: Double, mean: Double) {
        var (worst, sum, n) = (0.0, 0.0, 0.0)
        for y in stride(from: 0, to: h, by: 5) { for x in stride(from: 0, to: w, by: 5) {
            let d = simd_reduce_max(simd_abs(self[x, y] - want(Vec2((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h)))))
            (worst, sum, n) = (max(worst, d), sum + d, n + 1)
        } }
        return (worst, sum / n)
    }
}

@Suite struct PainterTests {
    static let around: Shot = {
        let b = buffer(2048, 1024)
        paint(b) { scene(sphere($0)) }
        return Shot(source: Source(size: SIMD2(2048, 1024)), frame: 0, time: 0, buffers: [b])
    }()

    @Test(arguments: [Aim(yaw: 0, pitch: 0, fov: 60), Aim(yaw: 175, pitch: 20, lean: -30, fov: 100), Aim(yaw: -90, pitch: -85, fov: 140), Aim(yaw: 10, pitch: -90, fov: 300), Aim(yaw: 200, pitch: 60, lean: 90, fov: 25)], [9.0 / 16, 1, 16.0 / 9])
    func flatViewsShowTheRightPlace(aim: Aim, aspect: Double) throws {
        let (w, h) = aspect >= 1 ? (480, Int(480 / aspect)) : (Int(480 * aspect), 480)
        let map = PictureMap(aim, aspect: Double(w) / Double(h))
        for fine in [false, true] {
            let off = Pixels(try #require(Painter.shared.image(Self.around, Look(.flat(aim, aspect: Double(w) / Double(h))), width: w, height: h, fine: fine))).off { scene(map.direction($0)) }
            #expect(off.worst < 0.02 && off.mean < 0.004, "\(aim) \(off)")
        }
    }

    @Test func wholeSphereComesBackAsItWas() throws {
        let off = Pixels(try #require(Painter.shared.image(Self.around, Look(.sphere), width: 512, height: 256))).off { scene(sphere($0)) }
        #expect(off.worst < 0.02 && off.mean < 0.004, "\(off)")
    }

    @Test func lensesAreStitchedWhereTheyBelong() throws {
        // What each lens of a real camera would see of the scene, worked out backwards from its calibration.
        for (text, shared) in [(FakeCamera.v6, false), (FakeCamera.v3, false), (FakeCamera.v6, true)] {
            var rig = try #require(LensRig(text, window: LensRig.Window(source: Vec2(5376, 5376), kept: Vec2(5312, 5312), shift: .zero)))
            rig.place(tracks: shared ? 1 : 2, reversed: true)
            let size = 900, views = rig.lenses.map { l in fisheye(l, size) }
            var buffers = [buffer(size, size), buffer(size, size)]
            for (l, v) in zip(rig.lenses, views) { paint(buffers[l.track]) { p in v[min(size - 1, Int(p.y * Double(size))) * size + min(size - 1, Int(p.x * Double(size)))].map(scene) ?? .zero } }
            if shared {
                let both = buffer(size * 2, size)
                paint(both) { p in
                    let i = rig.lenses[0].area.x > 0 ? (p.x < 0.5 ? 1 : 0) : (p.x < 0.5 ? 0 : 1), x = (p.x * 2).truncatingRemainder(dividingBy: 1)
                    return views[i][min(size - 1, Int(p.y * Double(size))) * size + min(size - 1, Int(x * Double(size)))].map(scene) ?? .zero
                }
                buffers = [both]
            }
            let shot = Shot(source: Source(size: SIMD2(shared ? size * 2 : size, size), rig: rig), frame: 0, time: 0, buffers: buffers)
            // Straight through the seam as well as into both lenses.
            for aim in [Aim(yaw: 90, pitch: 0, fov: 100), Aim(yaw: 0, pitch: 0, fov: 100), Aim(yaw: 180, pitch: 30, fov: 90), Aim(yaw: 0, pitch: -90, fov: 280)] {
                let map = PictureMap(aim, aspect: 1), off = Pixels(try #require(Painter.shared.image(shot, Look(.flat(aim, aspect: 1), steady: .off), width: 400, height: 400))).off { scene(map.direction($0)) }
                #expect(off.worst < 0.03 && off.mean < 0.005, "\(aim) \(off)")
            }
        }
    }

    /// For every pixel of a lens's picture, the direction it sees; nil well past the edge of its view.
    func fisheye(_ l: LensRig.Lens, _ n: Int) -> [Vec3?] {
        nonisolated(unsafe) let out = UnsafeMutablePointer<Vec3?>.allocate(capacity: n * n)
        defer { out.deallocate() }
        DispatchQueue.concurrentPerform(iterations: n) { y in
            for x in 0..<n {
                let p = Vec2((Double(x) + 0.5) / Double(n), (Double(y) + 0.5) / Double(n)), v = (p - l.centre) / l.focal
                // Solve for the angle from the lens's axis, then nudge both ways until it lands on this pixel.
                var a = SIMD2(simd_length(v) * 2.5, atan2(v.y, v.x))
                func ray(_ a: SIMD2<Double>) -> Vec3 { Vec3(sin(a.x) * cos(a.y), sin(a.x) * sin(a.y), cos(a.x)) }
                for _ in 0..<12 {
                    let f = l.project(ray(a)) - p, dx = (l.project(ray(a + SIMD2(1e-5, 0))) - p - f) / 1e-5, dy = (l.project(ray(a + SIMD2(0, 1e-5))) - p - f) / 1e-5
                    let det = dx.x * dy.y - dy.x * dx.y
                    guard abs(det) > 1e-12 else { break }
                    a -= SIMD2(f.x * dy.y - dy.x * f.y, dx.x * f.y - f.x * dx.y) / det
                    a.x = a.x.clamped(1e-6...2.1)
                }
                (out + y * n + x).initialize(to: simd_distance(l.project(ray(a)), p) < 1e-4 ? l.rigFromLens * ray(a) : nil)
            }
        }
        return Array(UnsafeBufferPointer(start: out, count: n * n))
    }

    @Test func coloursFollowTheStandards() throws {
        // Each case: how it is stored, luma and chroma as stored, and the colour the standard says that is.
        for (format, matrix, y, cb, cr, want) in [
            (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVImageBufferYCbCrMatrix_ITU_R_709_2, 16, 128, 128, Vec3(0, 0, 0)),
            (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVImageBufferYCbCrMatrix_ITU_R_709_2, 235, 128, 128, Vec3(1, 1, 1)),
            (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVImageBufferYCbCrMatrix_ITU_R_709_2, 63, 102, 240, Vec3(1.0021, -0.0011, -0.0007)),
            (kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVImageBufferYCbCrMatrix_ITU_R_709_2, 128, 128, 128, Vec3(0.502, 0.502, 0.502)),
            (kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVImageBufferYCbCrMatrix_ITU_R_601_4, 76, 85, 255, Vec3(0.9962, 0, 0)),
            (kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVImageBufferYCbCrMatrix_ITU_R_709_2, 940, 512, 512, Vec3(1, 1, 1)),
            (kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVImageBufferYCbCrMatrix_ITU_R_709_2, 502, 512, 512, Vec3(0.5, 0.5, 0.5)),
            (kCVPixelFormatType_420YpCbCr10BiPlanarFullRange, kCVImageBufferYCbCrMatrix_ITU_R_709_2, 512, 512, 512, Vec3(0.5005, 0.5005, 0.5005)),
        ] {
            let b = buffer(64, 32, format), deep = Painter.isDeep(b)
            CVBufferSetAttachment(b, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
            CVPixelBufferLockBaseAddress(b, [])
            for plane in 0..<2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(b, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(b, plane)
                for r in 0..<CVPixelBufferGetHeightOfPlane(b, plane) { for c in 0..<CVPixelBufferGetWidthOfPlane(b, plane) * (plane + 1) {
                    let v = plane == 0 ? y : c % 2 == 0 ? cb : cr
                    if deep { (base + r * row).assumingMemoryBound(to: UInt16.self)[c] = UInt16(v << 6) } else { (base + r * row).assumingMemoryBound(to: UInt8.self)[c] = UInt8(v) }
                } }
            }
            CVPixelBufferUnlockBaseAddress(b, [])
            let p = Shot(source: Source(size: SIMD2(64, 32)), frame: 0, time: 0, buffers: [b])
            let got = Pixels(try #require(Painter.shared.image(p, Look(.sphere), width: 64, height: 32)))[30, 15]
            #expect(simd_reduce_max(simd_abs(got - simd_clamp(want, Vec3.zero, Vec3.one))) < 0.0045, "\(y) \(cb) \(cr): \(got)")
        }
    }

    @Test func shaderAndSwiftAgreeOnTheLayout() {
        #expect(MemoryLayout<SceneUniforms>.stride == 16 * (13 + 2 * 9) && MemoryLayout<SceneUniforms>.stride < 4096)
        #expect(MemoryLayout<FinishUniforms>.stride == 16 * 7)
    }
}
private extension Vec3 { static let one = Vec3(1, 1, 1) }
