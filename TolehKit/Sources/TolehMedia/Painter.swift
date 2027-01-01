import CoreVideo
import Foundation
import Metal
import simd
import TolehCore

/// What to draw from a picture.
public struct Look: Sendable {
    public enum Output: Sendable {
        /// A flat picture, the way an ordinary camera would have taken it.
        case flat(Aim, aspect: Double)
        /// Everything around the camera, twice as wide as it is high.
        case sphere
    }

    public var output: Output
    public var steady: Steady
    /// The view when the shutter opens and when it closes, for turns so quick that a real camera would blur them.
    public var sweep: Sweep?
    /// What is done to the colours. Nil leaves them as the camera saw them.
    public var finish: Finish?

    public init(_ output: Output, steady: Steady = .turns, sweep: Sweep? = nil, finish: Finish? = nil) {
        (self.output, self.steady, self.sweep, self.finish) = (output, steady, sweep, finish)
    }
}

/// Draws 360 footage with the graphics chip. The preview and the finished video both come from here, so they match.
public final class Painter: @unchecked Sendable {
    public static let shared = Painter()

    public let device: MTLDevice
    let queue: MTLCommandQueue
    private let library: MTLLibrary
    private let textures: CVMetalTextureCache
    private let lock = NSLock()
    private struct Kind: Hashable { var name: String, format: MTLPixelFormat }
    private var pipelines: [Kind: MTLRenderPipelineState] = [:]
    private let blank: MTLTexture
    /// Pictures that aren't finished yet, by size, the last used at the end.
    private var sheets: [Sheets] = []

    /// How wide a band the two lenses are mixed over, in degrees.
    static let seam = 6.0

    private init() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { fatalError("This device has no graphics chip Toleh can use") }
        device = d
        queue = q
        do { library = try d.makeLibrary(source: shaderSource, options: nil) } catch { fatalError("Shader: \(error)") }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, d, nil, &cache)
        textures = cache!
        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        one.usage = .shaderRead
        blank = d.makeTexture(descriptor: one)!
    }

    func pipeline(_ name: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState {
        lock.lock()
        defer { lock.unlock() }
        let kind = Kind(name: name, format: format)
        if let p = pipelines[kind] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "corners")
        d.fragmentFunction = library.makeFunction(name: name)
        d.colorAttachments[0].pixelFormat = format
        let p = try! device.makeRenderPipelineState(descriptor: d)
        pipelines[kind] = p
        return p
    }

    /// Sharing them is safe, also between threads: the chip does one drawing after the other, each from beginning to end.
    func sheets(_ width: Int, _ height: Int) -> Sheets? {
        lock.lock()
        defer { lock.unlock() }
        if let i = sheets.firstIndex(where: { $0.picture.width == width && $0.picture.height == height }) {
            let s = sheets.remove(at: i)
            sheets.append(s)
            return s
        }
        guard let s = Sheets(device, width, height) else { return nil }
        sheets.append(s)
        // The window's, those for all sorts of small pictures, and more while the window changes its size. Finished 4K alone takes 66 MB.
        while sheets.count > 1, sheets.count > 8 || sheets.reduce(0, { $0 + $1.picture.width * $1.picture.height }) > 12_000_000 { sheets.removeFirst() }
        return s
    }

    private func texture(_ b: CVPixelBuffer, _ format: MTLPixelFormat, plane: Int, keep: inout [CVMetalTexture]) -> MTLTexture? {
        let planar = CVPixelBufferIsPlanar(b)
        let (w, h) = planar ? (CVPixelBufferGetWidthOfPlane(b, plane), CVPixelBufferGetHeightOfPlane(b, plane)) : (CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b))
        var t: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, textures, b, nil, format, w, h, plane, &t)
        guard let t else { return nil }
        keep.append(t)
        return CVMetalTextureGetTexture(t)
    }

    /// To draw on the screen with.
    public func commands() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    /// Adds the drawing to a command buffer.
    /// - Parameter fine: takes the time to smooth and sharpen, as the finished video and stills deserve.
    public func paint(_ shot: Shot, _ look: Look, to target: MTLTexture, in commands: MTLCommandBuffer, fine: Bool = false) {
        guard let f = look.finish, !f.isPlain, case .flat = look.output, let s = sheets(target.width, target.height) else { return draw(shot, look, to: target, in: commands, fine: fine) }
        draw(shot, look, to: s.picture, in: commands, fine: fine)
        finish(s, f, enlarged: Self.enlarged(shot, look, width: target.width), to: target, in: commands)
    }

    private func draw(_ shot: Shot, _ look: Look, to target: MTLTexture, in commands: MTLCommandBuffer, fine: Bool) {
        var keep = [CVMetalTexture](), inputs = [MTLTexture?](repeating: nil, count: 4)
        let colour = CVPixelBufferGetPixelFormatType(shot.buffers[0]) == kCVPixelFormatType_32BGRA
        for (i, f) in shot.buffers.prefix(2).enumerated() {
            if colour { inputs[i * 2] = texture(f, .bgra8Unorm, plane: 0, keep: &keep); continue }
            let deep = Self.isDeep(f)
            inputs[i * 2] = texture(f, deep ? .r16Unorm : .r8Unorm, plane: 0, keep: &keep)
            inputs[i * 2 + 1] = texture(f, deep ? .rg16Unorm : .rg8Unorm, plane: 1, keep: &keep)
        }
        var s = Self.uniforms(shot, look, size: SIMD2(target.width, target.height), fine: fine)
        s.options.z = Self.isDeep(shot.buffers[0]) ? Self.step(target.pixelFormat) : 0

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setRenderPipelineState(pipeline("paint", target.pixelFormat))
        e.setFragmentBytes(&s, length: MemoryLayout<SceneUniforms>.stride, index: 0)
        for (i, t) in inputs.enumerated() { e.setFragmentTexture(t ?? blank, index: i) }
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        // The frames have to stay as they are until the chip has read them.
        commands.addCompletedHandler { [keep, buffers = shot.buffers] _ in withExtendedLifetime((keep, buffers)) {} }
    }

    /// Draws into a pixel buffer and calls back when it is ready.
    func paint(_ shot: Shot, _ look: Look, to buffer: CVPixelBuffer, fine: Bool, done: @escaping @Sendable (Bool) -> Void) {
        var keep = [CVMetalTexture]()
        let isDeep = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_ARGB2101010LEPacked
        guard let t = texture(buffer, isDeep ? .bgr10a2Unorm : .bgra8Unorm, plane: 0, keep: &keep), let c = queue.makeCommandBuffer() else { return done(false) }
        paint(shot, look, to: t, in: c, fine: fine)
        c.addCompletedHandler { [keep] c in withExtendedLifetime((keep, buffer)) { done(c.status == .completed) } }
        c.commit()
    }

    /// Draws into memory and waits for it.
    public func image(_ shot: Shot, _ look: Look, width: Int, height: Int, fine: Bool = false) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let c = queue.makeCommandBuffer() else { return nil }
        paint(shot, look, to: t, in: c, fine: fine)
        c.commit()
        c.waitUntilCompleted()
        guard c.status == .completed else { return nil }
        var bytes = Data(count: width * height * 4)
        bytes.withUnsafeMutableBytes { t.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        return CGDataProvider(data: bytes as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: Self.colours, bitmapInfo: info, provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    /// Shrinks a frame to half a megabyte, from which any view can still be drawn at the size of a thumbnail.
    public func small(_ shot: Shot) -> Shot? {
        var b: CVPixelBuffer?
        let size = shot.source.small.size, ready = DispatchSemaphore(value: 0)
        CVPixelBufferCreate(nil, size.x, size.y, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b)
        guard let b else { return nil }
        nonisolated(unsafe) var good = false
        paint(shot, Look(.sphere, steady: .off), to: b, fine: false) { good = $0; ready.signal() }
        ready.wait()
        return good ? Shot(source: shot.source.small, frame: shot.frame, time: shot.time, buffers: [b]) : nil
    }

    /// The size at which a view shows all the detail in the footage without blowing it up, within what's useful for a photo.
    public static func bestSize(_ shot: Shot, _ aim: Aim, _ shape: Shape) -> (width: Int, height: Int) {
        let map = PictureMap(aim, aspect: shape.aspect), short = min(map.half.x, map.half.y) * 2 * detail(shot)
        return shape.size(short: Int((short / 2).rounded().clamped(540...1440)) * 2)
    }

    /// Footage pixels in a radian, in the middle of what the camera sees.
    private static func detail(_ shot: Shot) -> Double { detail(shot.source, width: Double(CVPixelBufferGetWidth(shot.buffers[0]))) }
    private static func detail(_ source: Source, width: Double) -> Double {
        guard let l = source.rig?.lenses[0] else { return width / (2 * .pi) }
        return width * l.area.z * l.focal.x / (1 + l.xi)
    }
    /// The same in a degree.
    static func detail(_ source: Source) -> Double { detail(source, width: Double(source.size.x)).radians }

    /// Ordinary video colours, shown the way QuickTime shows them.
    public static let colours = CGColorSpace(name: CGColorSpace.coreMedia709)!

    /// From one shade to the next in a picture of this kind. One that is worked on further has as good as no steps.
    static func step(_ f: MTLPixelFormat) -> Float { f == .rgba16Float ? 0 : f == .bgr10a2Unorm ? 1.0 / 1023 : 1.0 / 255 }

    static func isDeep(_ b: CVPixelBuffer) -> Bool {
        [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange].contains(CVPixelBufferGetPixelFormatType(b))
    }

    static func uniforms(_ shot: Shot, _ look: Look, size: SIMD2<Int>, fine: Bool) -> SceneUniforms {
        typealias Row = SceneUniforms.Row
        var s = SceneUniforms()
        let pose = shot.source.pose(of: shot.frame, look.steady)
        func rows(_ m: Mat3) -> (Row, Row, Row) { let t = m.transpose; return (Row(Vec3f(t.columns.0), 0), Row(Vec3f(t.columns.1), 0), Row(Vec3f(t.columns.2), 0)) }

        /// Output pixels in a radian, where the picture is most squeezed.
        let density: Double
        /// How many pixels the picture moves while the shutter is open.
        var moves = 0.0
        switch look.output {
        case .sphere:
            (s.rig0, s.rig1, s.rig2) = rows(pose.rigFromScene)
            s.flat = Row(0, 0, 0, 1)
            density = Double(size.x) / (2 * .pi)
        case .flat(let aim, let aspect):
            let map = PictureMap(aim, aspect: aspect)
            (s.rig0, s.rig1, s.rig2) = rows(pose.rigFromScene * map.rotation)
            s.flat = Row(Float(map.half.x), Float(map.half.y), Float(map.bend), 0)
            density = Double(size.x) / (2 * map.half.x)
            if let sweep = look.sweep {
                let a = PictureMap(sweep.from, aspect: aspect), b = PictureMap(sweep.to, aspect: aspect), turn = simd_quatd(a.rotation.transpose * b.rotation)
                let angle = turn.angle > .pi ? turn.angle - 2 * .pi : turn.angle, spin = abs(angle) > 1e-9 ? turn.axis * angle : .zero
                // In a view this wide, the edges move much further than the middle.
                for y in 0...4 {
                    for x in 0...4 {
                        let p = Vec2(Double(x), Double(y)) / 4
                        if let q = b.point(a.direction(p)) { moves = max(moves, min(simd_length((q - p) * Vec2(Double(size.x), Double(size.y))), Double(size.x + size.y) / 2)) }
                    }
                }
                if moves > 1.5 {
                    // From halfway, in the picture's own axes: there the turn is the same all the way.
                    (s.rig0, s.rig1, s.rig2) = rows(pose.rigFromScene * a.rotation * Mat3(simd_quatd(angle: angle / 2, axis: abs(angle) > 1e-9 ? turn.axis : Vec3(0, 0, 1))))
                    s.flat = Row(Float((a.half.x + b.half.x) / 2), Float((a.half.y + b.half.y) / 2), Float((a.bend + b.bend) / 2), 0)
                    s.zoom = Row(Float(b.half.x - a.half.x), Float(b.half.y - a.half.y), Float(b.bend - a.bend), 0)
                    s.spin = Row(Vec3f(spin), Float((moves / 3).rounded(.up).clamped(8...(fine ? 128 : 40))))
                }
            }
        }
        s.roll = Row(Vec3f(pose.roll), shot.source.rig == nil ? 0 : 1)

        let frame = shot.buffers[0]
        if let rig = shot.source.rig {
            func lens(_ l: LensRig.Lens) -> SceneUniforms.Lens {
                var u = SceneUniforms.Lens()
                (u.fromRig0, u.fromRig1, u.fromRig2) = rows(l.rigFromLens.transpose)
                u.place = Row(Float(l.centre.x), Float(l.centre.y), Float(l.focal.x), Float(l.focal.y))
                u.area = Row(l.area)
                let d = l.bends.map(Float.init)
                u.bends0 = Row(d[0], d[1], d[2], d[3])
                u.bends1 = Row(d[4], d[5], d[6], d[7])
                u.bends2 = Row(d[8], d[9], d[10], d[11])
                u.rest = Row(d[12], Float(l.xi), Float(l.track), 0)
                return u
            }
            s.lens0 = lens(rig.lenses[0])
            s.lens1 = lens(rig.lenses[1])
        }
        // Enough samples that no footage pixel is skipped when shrinking; that is what makes fine detail flicker.
        let shrink = detail(shot) / density, most = fine ? 4.0 : 2.0
        s.output = Row(Float(size.x), Float(size.y), Float((shrink * 0.8).rounded(.up).clamped(1...most)), fine && shrink < 1.2 && s.spin.w == 0 ? 1 : 0)
        s.options = Row(Float((seam / 2).radians), 0, 0, 0)
        colours(frame, &s)
        return s
    }

    /// How many pixels of the picture come out of one pixel of footage, in the middle.
    static func enlarged(_ shot: Shot, _ look: Look, width: Int) -> Double {
        guard case .flat(let aim, let aspect) = look.output else { return 1 }
        return Double(width) / (2 * PictureMap(aim, aspect: aspect).half.x) / detail(shot)
    }

    private static func colours(_ b: CVPixelBuffer, _ s: inout SceneUniforms) {
        typealias Row = SceneUniforms.Row
        let format = CVPixelBufferGetPixelFormatType(b)
        guard format != kCVPixelFormatType_32BGRA else { s.options.y = 1; return }
        func note(_ key: CFString) -> String? { CVBufferCopyAttachment(b, key, nil) as? String }
        let matrix = note(kCVImageBufferYCbCrMatrixKey), transfer = note(kCVImageBufferTransferFunctionKey), primaries = note(kCVImageBufferColorPrimariesKey)
        // Red and blue weights of each standard; everything else follows from them.
        let (kr, kb): (Float, Float) = matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String ? (0.2627, 0.0593)
            : matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String ? (0.299, 0.114) : (0.2126, 0.0722)
        let kg = 1 - kr - kb
        let full = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let deep = isDeep(b)
        // Ten bits sit at the top of sixteen, so what the chip reads as 1 is a touch more than the largest value.
        let whole: Float = deep ? 1023 : 255, step: Float = deep ? 4 : 1, unit: Float = deep ? 65535.0 / 65472 : 1
        let y = unit * (full ? 1 : whole / (219 * step)), c = unit * (full ? 1 : whole / (224 * step))
        let black = full ? 0 : -16 / Float(219), grey: Float = full ? -Float(128 * step) / whole : -Float(128) / 224
        func row(_ u: Float, _ v: Float) -> Row { Row(y, u * c, v * c, black + (u + v) * grey) }
        s.red = row(0, 2 * (1 - kr))
        s.green = row(-2 * (1 - kb) * kb / kg, -2 * (1 - kr) * kr / kg)
        s.blue = row(2 * (1 - kb), 0)
        s.tone = Row(transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String ? 1 : transfer == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String ? 2 : 0,
                     primaries == kCVImageBufferColorPrimaries_ITU_R_2020 as String ? 1 : 0, 0, 0)
    }
}

private typealias Vec3f = SIMD3<Float>
private extension SIMD4<Float> {
    init(_ v: SIMD3<Float>, _ w: Float) { self.init(v.x, v.y, v.z, w) }
}
