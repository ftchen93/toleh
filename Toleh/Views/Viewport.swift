import AppKit
import Metal
import QuartzCore
import SwiftUI
import TolehCore
import TolehMedia

/// The picture you edit, or the small map of everything around the camera. Drawn by the graphics chip.
final class Viewport: NSView {
    enum Kind { case view, map }

    private struct Drawn: Equatable { var version: Int, scene: Editor.Scene, size: CGSize }

    let editor: Editor
    let kind: Kind
    private var link: CADisplayLink?
    private var drawn: Drawn?
    private var idleSince = CACurrentMediaTime()
    /// The place in the scene that was grabbed.
    private var held: Vec3?

    init(_ editor: Editor, _ kind: Kind) {
        (self.editor, self.kind) = (editor, kind)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(kind == .view ? "Picture" : "Map of everything around the camera")
        setAccessibilityIdentifier(kind == .view ? "picture" : "map")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.device = Painter.shared.device
        l.pixelFormat = .bgra8Unorm
        l.colorspace = Painter.colours
        l.isOpaque = true
        l.backgroundColor = .black
        return l
    }

    private var metal: CAMetalLayer { layer as! CAMetalLayer }

    // MARK: Drawing

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { editor.wake[ObjectIdentifier(self)] = nil; return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
        editor.wake[ObjectIdentifier(self)] = { [weak self] in self?.wakeUp() }
    }

    override func layout() { super.layout(); wakeUp() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); wakeUp() }

    private func wakeUp() {
        idleSince = CACurrentMediaTime()
        link?.isPaused = false
    }

    @objc func tick() {
        if kind == .view { editor.tick() }
        draw()
        if !editor.isIdle { idleSince = CACurrentMediaTime() }
        // Rest when nothing moves. Anything that could change the picture calls wakeUp.
        if CACurrentMediaTime() - idleSince > 1.5 { link?.isPaused = true }
    }

    private func draw() {
        let scale = window?.backingScaleFactor ?? 2, size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width >= 2, size.height >= 2, let (shot, _) = editor.player.shot, var scene = editor.scene else { return }
        // The map shows all there is, whatever you look at, as the camera saw it.
        if kind == .map { scene = .init(aim: .start, sweep: nil, steady: scene.steady, finish: Finish(Light(), .plain)) }
        let now = Drawn(version: editor.version, scene: scene, size: size)
        guard now != drawn else { return }
        if metal.drawableSize != size { metal.drawableSize = size; metal.contentsScale = scale }
        guard let target = metal.nextDrawable(), let commands = Painter.shared.commands() else { return }
        let look = Look(kind == .view ? .flat(scene.aim, aspect: size.width / size.height) : .sphere, steady: scene.steady, sweep: scene.sweep, finish: scene.finish)
        // A paused picture gets the finer drawing too.
        Painter.shared.paint(shot, look, to: target.texture, in: commands, fine: kind == .view && !editor.isPlaying && held == nil)
        commands.present(target)
        commands.commit()
        drawn = now
    }

    /// After the hand has let go, draw once more with all the care that takes a little longer.
    private func finer() { drawn = nil; wakeUp() }

    // MARK: Looking around

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: kind == .view ? .openHand : .crosshair) }

    /// 0,0 at the top left to 1,1 at the bottom right.
    private func spot(_ e: NSEvent) -> Vec2 {
        let p = convert(e.locationInWindow, from: nil)
        return Vec2(p.x / bounds.width, 1 - p.y / bounds.height)
    }
    private var aspect: Double { bounds.width / bounds.height }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if case .running = editor.following { return }
        let p = spot(e)
        if kind == .map { editor.holdStill(); return lookAt(p) }
        let place = PictureMap(editor.aimNow, aspect: aspect).direction(p)
        if case .choosing = editor.following { return editor.followThing(at: place) }
        editor.holdStill()
        held = place
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with e: NSEvent) {
        if case .running = editor.following { return }
        if kind == .map { return lookAt(spot(e)) }
        if let held { editor.look(editor.aimNow.putting(held, at: spot(e), aspect: aspect)) }
    }

    override func mouseUp(with e: NSEvent) {
        if held != nil { NSCursor.pop() }
        held = nil
        editor.endGroup()
        finer()
    }

    private func lookAt(_ p: Vec2) {
        var a = editor.aimNow
        a.yaw = (p.x.clamped(0...1) - 0.5) * 360
        a.pitch = (0.5 - p.y.clamped(0...1)) * 180
        editor.look(a.near(editor.aimNow.yaw))
    }

    override func scrollWheel(with e: NSEvent) {
        guard kind == .view else { return super.scrollWheel(with: e) }
        // Two fingers move the picture as they do a map, and a mouse wheel zooms it.
        if e.hasPreciseScrollingDeltas, !e.modifierFlags.contains(.option) {
            guard e.momentumPhase == [], e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0 else { return }
            editor.holdStill()
            let from = Vec2(0.5, 0.5), a = editor.aimNow, to = from + Vec2(e.scrollingDeltaX / bounds.width, e.scrollingDeltaY / bounds.height)
            editor.look(a.putting(PictureMap(a, aspect: aspect).direction(from), at: to, aspect: aspect))
        } else {
            editor.zoom(by: exp(-e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.004 : 0.04)))
        }
    }

    override func magnify(with e: NSEvent) { if kind == .view { editor.zoom(by: 1 / (1 + e.magnification)) } }
    override func rotate(with e: NSEvent) { if kind == .view { editor.turn(lean: Double(-e.rotation)) } }
}

struct ViewportView: NSViewRepresentable {
    let editor: Editor
    let kind: Viewport.Kind

    func makeNSView(context: Context) -> Viewport { Viewport(editor, kind) }
    func updateNSView(_ view: Viewport, context: Context) {}
}
