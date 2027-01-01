import Foundation
import Metal
import simd
import TolehCore

/// What is done to a picture once it has been drawn: its light is put right, then it gets the look of the whole video.
public struct Finish: Hashable, Sendable {
    public var light: Light
    public var mood: Mood
    /// How far it is on the way to white, from 0 to 1.
    public var flash: Double

    public init(_ light: Light, _ mood: Mood, flash: Double = 0) { (self.light, self.mood, self.flash) = (light, mood, flash) }

    /// The colours stay as they came out of the camera.
    var isPlain: Bool { mood == .plain && flash == 0 }
}

/// The steps on the way to a finished picture.
struct Sheets {
    /// As drawn, in more shades than a screen can show, because brightening pulls them apart.
    let picture: MTLTexture
    /// Three small ones, to find out how bright it is around every place.
    let small: MTLTexture, gathered: MTLTexture, calmed: MTLTexture

    init?(_ device: MTLDevice, _ width: Int, _ height: Int) {
        func make(_ w: Int, _ h: Int, _ f: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        let part = min(1, 112 / Double(min(width, height))), w = max(1, Int((Double(width) * part).rounded())), h = max(1, Int((Double(height) * part).rounded()))
        guard let p = make(width, height, .rgba16Float), let a = make(w, h, .rg16Float), let b = make(w, h, .rg16Float), let c = make(w, h, .rg16Float) else { return nil }
        (picture, small, gathered, calmed) = (p, a, b, c)
    }
}

/// Laid out like `Finish` in the shader.
struct FinishUniforms {
    typealias Row = SIMD4<Float>
    /// Width and height of the picture, how many of its pixels one pixel of footage takes up, and how much noise to add.
    var size: Row
    /// Black, what stretches the rest up to white, how much brighter the dark parts get, contrast.
    var tone: Row
    /// Colour, clarity, sharpness, dark corners.
    var look: Row
    /// Green in place of red, how much noise to even out, faded black, and how far on the way to white.
    var fix: Row
    var gains: Row, dark: Row, bright: Row

    init(_ f: Finish, width: Int, height: Int, enlarged: Double, step: Float) {
        func row(_ a: Double, _ b: Double, _ c: Double, _ d: Double = 0) -> Row { Row(Float(a), Float(b), Float(c), Float(d)) }
        let l = f.mood == .plain ? Light() : f.light, m = f.mood.recipe, g = l.gains
        size = row(Double(width), Double(height), enlarged.clamped(1...3), Double(step))
        tone = row(l.black, 1 / max(l.white - l.black, 0.1), exp2(l.lift), m.contrast)
        // All the way up is a good deal more than the look asks for, all the way down is black and white.
        look = row((m.colour + l.colour * (l.colour > 0 ? 0.8 : 1 + m.colour)).clamped(-1...1.4), m.clarity, m.sharpness, m.corners)
        fix = row(l.rescue, ((l.lift - 0.35) / 0.9).clamped(0...1), m.fade, f.flash)
        gains = row(g.x, g.y, g.z)
        dark = row(m.dark.x, m.dark.y, m.dark.z)
        bright = row(m.bright.x, m.bright.y, m.bright.z)
    }
}

extension Painter {
    /// Turns `s.picture` into the finished one.
    func finish(_ s: Sheets, _ f: Finish, enlarged: Double, to target: MTLTexture, in commands: MTLCommandBuffer) {
        func step(_ name: String, _ from: [MTLTexture], _ to: MTLTexture, _ set: (MTLRenderCommandEncoder) -> Void = { _ in }) {
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = to
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setRenderPipelineState(pipeline(name, to.pixelFormat))
            for (i, t) in from.enumerated() { e.setFragmentTexture(t, index: i) }
            set(e)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        step("shrunk", [s.picture], s.small) {
            var size = SIMD4<Float>(Float(s.small.width), Float(s.small.height), 0, 0)
            $0.setFragmentBytes(&size, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        }
        step("gathered", [s.small], s.gathered)
        step("calmed", [s.gathered], s.calmed)
        step("finished", [s.picture, s.calmed], target) {
            var u = FinishUniforms(f, width: target.width, height: target.height, enlarged: enlarged, step: Self.step(target.pixelFormat))
            $0.setFragmentBytes(&u, length: MemoryLayout<FinishUniforms>.stride, index: 0)
        }
    }
}
