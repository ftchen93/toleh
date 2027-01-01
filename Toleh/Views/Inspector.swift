import SwiftUI
import TolehCore
import TolehMedia

struct Inspector: View {
    let editor: Editor

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ViewControls(editor: editor)
                Divider()
                MoveControls(editor: editor)
                if let c = editor.clip {
                    Divider()
                    ColourControls(editor: editor, clip: c)
                    Divider()
                    ClipControls(editor: editor, clip: c)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(!editor.missing.isEmpty || editor.project.clips.isEmpty)
    }
}

private struct ViewControls: View {
    let editor: Editor

    var body: some View {
        let a = editor.aim
        Panel("View") {
            MapPanel(editor: editor)
            Dial(name: "Direction", value: a.yaw.wrapped, range: -180...180) { v in set { $0.yaw = v; $0 = $0.near(editor.aimNow.yaw) } } done: { editor.endGroup() }
            Dial(name: "Tilt", value: a.pitch, range: -90...90) { v in set { $0.pitch = v } } done: { editor.endGroup() }
            Dial(name: "Lean", value: a.lean, range: -180...180) { v in set { $0.lean = v } } done: { editor.endGroup() }
            Dial(name: "Width", value: a.fov, range: Aim.fovRange, isLog: true) { v in set { $0.fov = v } } done: { editor.endGroup() }
                .help("How much of the scene the picture takes in")
            HStack(spacing: 6) {
                preset("Ahead", "arrow.up", "Look where the front lens faces") { Aim(yaw: 0, pitch: 0, fov: min($0.fov, 110)) }
                preset("Behind", "arrow.down", "Look the other way") { Aim(yaw: 180, pitch: 0, fov: min($0.fov, 110)) }
                preset("Planet", "globe.asia.australia", "Look straight down from far above") { Aim(yaw: $0.yaw, pitch: -90, fov: 290) }
                preset("Level", "level", "Stop leaning") { var b = $0; b.lean = 0; return b }
            }
        }
    }

    private func set(_ change: (inout Aim) -> Void) {
        editor.holdStill()
        var a = editor.aimNow
        change(&a)
        editor.look(a, "Change View", group: "dial")
    }

    private func preset(_ name: String, _ symbol: String, _ help: String, _ aim: @escaping (Aim) -> Aim) -> some View {
        Button {
            editor.holdStill()
            let now = editor.aimNow
            editor.look(aim(now).near(now.yaw), name, group: nil)
        } label: {
            VStack(spacing: 3) { Image(systemName: symbol).frame(height: 16); Text(name).font(.caption) }.frame(maxWidth: .infinity).padding(.vertical, 3)
        }
        .help(help)
    }
}

/// Everything around the camera, with an outline of what's in the picture.
private struct MapPanel: View {
    let editor: Editor

    var body: some View {
        // Read out here: a canvas doesn't notice changes in what it reads itself.
        let aim = editor.aim, aspect = editor.project.shape.aspect
        ViewportView(editor: editor, kind: .map)
            .aspectRatio(2, contentMode: .fit)
            .overlay {
                Canvas { c, size in
                    let map = PictureMap(aim, aspect: aspect)
                    var line = Path()
                    var last: CGPoint?
                    let edge = map.outline(each: 24).map(Spot.init)
                    for s in edge + [edge[0]] {
                        let p = CGPoint(x: (s.yaw / 360 + 0.5) * size.width, y: (0.5 - s.pitch / 180) * size.height)
                        // Lift the pen where the outline leaves on one side and comes back on the other.
                        if let l = last, abs(l.x - p.x) < size.width / 2 { line.addLine(to: p) } else { line.move(to: p) }
                        last = p
                    }
                    c.stroke(line, with: .color(.black.opacity(0.5)), lineWidth: 3.5)
                    c.stroke(line, with: .color(Tone.accent), lineWidth: 1.5)
                    let m = Spot(map.direction(Vec2(0.5, 0.5))), p = CGPoint(x: (m.yaw / 360 + 0.5) * size.width, y: (0.5 - m.pitch / 180) * size.height)
                    c.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)), with: .color(Tone.accent))
                }
                .allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: 6))
            .help("Click or drag to look there")
    }
}

private struct MoveControls: View {
    let editor: Editor

    var body: some View {
        @Bindable var editor = editor
        let hasKeys = editor.clip?.keys.isEmpty == false
        Panel("Camera Move") {
            HStack(spacing: 8) {
                Button { editor.beginFollowing() } label: { Label("Follow…", systemImage: "figure.walk.motion").frame(maxWidth: .infinity) }
                    .help("Keep someone in the picture by itself (F)")
                    .disabled(editor.following != .no)
                Button { editor.toggleKey() } label: {
                    Label("Keyframe", systemImage: editor.keyHere == nil ? "diamond" : "diamond.fill").frame(maxWidth: .infinity)
                }
                .tint(editor.keyHere == nil ? nil : Tone.accent)
                .help(editor.keyHere == nil ? "Pin the view at this moment (K)" : "Remove the keyframe here (K)")
                .accessibilityLabel(editor.keyHere == nil ? "Add keyframe" : "Remove keyframe")
            }
            if hasKeys {
                Picker("Looking around changes", selection: $editor.changesWholeClip) {
                    Text("This Moment").tag(false)
                    Text("Whole Move").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Whether looking elsewhere changes this moment, or shifts all of the clip’s keyframes together")
                if let k = editor.moveHere {
                    HStack {
                        Text("Moves").frame(width: 62, alignment: .leading).foregroundStyle(.secondary)
                        Picker("Moves", selection: Binding { k.move } set: { m in editor.change(k.id, "Change Move") { $0.setMove(m, from: k.id) } }) {
                            Text("Smoothly").tag(Move.smooth)
                            Text("Evenly").tag(Move.even)
                            Text("In one jump").tag(Move.cut)
                        }
                        .labelsHidden()
                    }
                    .help("How the view gets from the last keyframe to the next one")
                }
                HStack {
                    if let c = editor.clip, let k = editor.moveHere, let next = c.keys.first(where: { $0.time > k.time }) {
                        Button("Go the Other Way Round") { editor.change(next.id, "Turn the Other Way") { $0.turnOtherWay(to: next.id) } }
                            .help("Turn left instead of right to the next keyframe, or right instead of left")
                    }
                    Spacer()
                    Button("Remove All", role: .destructive) { editor.clearKeys() }.help("Remove all keyframes from this clip")
                }
                .controlSize(.small)
            } else {
                Text("To move the camera, add a keyframe, go to another moment and look somewhere else.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ColourControls: View {
    let editor: Editor
    let clip: Clip

    var body: some View {
        let mood = editor.project.mood
        Panel("Colour") {
            HStack {
                Text("Look").frame(width: 62, alignment: .leading).foregroundStyle(.secondary)
                Picker("Look", selection: Binding { mood } set: { editor.wear($0) }) { ForEach(Mood.allCases, id: \.self) { Text($0.name).tag($0) } }.labelsHidden()
            }
            .help("The look of the whole video")
            if mood == .plain {
                Text("With a look, you can also change the light and the colours of every clip.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                dial("Light", \.lift, 50, "How bright the dark parts of this clip are")
                dial("Warmth", \.warmth, 100, "From bluer to yellower")
                dial("Colour", \.colour, 100, "From grey to colourful")
                HStack {
                    Button("Automatic") { editor.autoLight() }.help("Find out anew what light this clip needs")
                    Spacer()
                    Button("Reset") { editor.changeClip("Reset Light") { $0.light = Light() } }.help("Leave the light in this clip as it is").disabled(clip.light == Light())
                }
                .controlSize(.small)
            }
        }
    }

    /// - Parameter scale: what 1 is shown as.
    private func dial(_ name: String, _ part: WritableKeyPath<Light, Double>, _ scale: Double, _ help: String) -> some View {
        Dial(name: name, value: clip.light[keyPath: part] * scale, range: -100...100, unit: "") { v in editor.changeClip(name, group: name) { $0.light[keyPath: part] = v / scale } } done: { editor.endGroup() }.help(help)
    }
}

private struct ClipControls: View {
    let editor: Editor
    let clip: Clip

    private static let speeds: [Double] = [0.25, 0.5, 1, 1.5, 2, 4, 8, 16]

    var body: some View {
        let f = editor.footage(of: clip)
        Panel("Clip") {
            if let f {
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.name).lineLimit(1).truncationMode(.middle).help(f.name)
                    Text([f.camera, "\(Clock.text(f.duration))", "\(Int(f.frameRate.rounded())) frames a second"].compactMap { $0 }.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                    if let d = editor.disk(of: f) { Label("On “\(d)”. Keep it connected.", systemImage: "externaldrive").font(.callout).foregroundStyle(.secondary) }
                }
            }
            if editor.project.clips.first?.id != clip.id {
                HStack {
                    Text("Comes in").frame(width: 62, alignment: .leading).foregroundStyle(.secondary)
                    Picker("Comes in", selection: Binding { clip.join } set: { editor.setJoin($0, clip.id) }) { ForEach(Join.allCases, id: \.self) { Text($0.name).tag($0) } }.labelsHidden()
                }
                .help("How the video gets from the clip before to this one. You see it when you play it.")
            }
            HStack {
                Text("Speed").frame(width: 62, alignment: .leading).foregroundStyle(.secondary)
                Picker("Speed", selection: Binding { clip.speed } set: { s in editor.changeClip("Speed") { $0.speed = s } }) {
                    ForEach(Self.speeds, id: \.self) { Text($0 == 1 ? "Normal" : "\($0.formatted())×").tag($0) }
                    if !Self.speeds.contains(clip.speed) { Text("\(clip.speed.formatted())×").tag(clip.speed) }
                }
                .labelsHidden()
            }
            if f?.hasSound == true {
                Dial(name: "Volume", value: clip.volume * 100, range: 0...100, unit: "%") { v in editor.changeClip("Volume", group: "volume") { $0.volume = v / 100 } } done: { editor.endGroup() }
            }
            if f?.hasMotion == true {
                HStack {
                    Text("Steady").frame(width: 62, alignment: .leading).foregroundStyle(.secondary)
                    Picker("Steady", selection: Binding { clip.steady } set: { editor.setSteady($0) }) {
                        Text("Turns with the camera").tag(Steady.turns)
                        Text("Keeps facing one way").tag(Steady.locked)
                        Text("Off").tag(Steady.off)
                    }
                    .labelsHidden()
                }
            } else if f?.camera != nil {
                Text("Toleh can’t steady footage from this camera yet. For steady footage, export a 360 video from Insta360 Studio and use that.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
