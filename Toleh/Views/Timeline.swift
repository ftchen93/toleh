import SwiftUI
import TolehCore
import TolehMedia

/// Play, step from keyframe to keyframe, cut.
struct Transport: View {
    let editor: Editor
    @Binding var zoom: Double

    var body: some View {
        HStack(spacing: 14) {
            Times(editor: editor).frame(width: 150, alignment: .leading)
            Spacer()
            HStack(spacing: 4) {
                button("Previous Keyframe", "chevron.left.2", "To the last keyframe (↑)") { editor.goToKey(-1) }
                button("Back One Frame", "chevron.left", "Back one frame (←)") { editor.step(-1) }
                Button { editor.togglePlay() } label: { Image(systemName: editor.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 34, height: 28).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .help(editor.isPlaying ? "Pause (Space)" : "Play (Space)")
                    .accessibilityLabel(editor.isPlaying ? "Pause" : "Play")
                button("On One Frame", "chevron.right", "On one frame (→)") { editor.step(1) }
                button("Next Keyframe", "chevron.right.2", "To the next keyframe (↓)") { editor.goToKey(1) }
            }
            Spacer()
            HStack(spacing: 4) {
                button("Split", "scissors", "Split the clip here (⌘B)") { editor.split() }
                button("Delete", "trash", "Delete the selected clip or keyframe (⌫)") { editor.deleteSelection() }.disabled(editor.selection == nil)
                Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary).padding(.leading, 8)
                Slider(value: Binding { log2(zoom) } set: { zoom = exp2($0) }, in: 0...7).controlSize(.small).frame(width: 90).accessibilityLabel("Timeline zoom")
                Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .disabled(!editor.missing.isEmpty)
    }

    private func button(_ name: String, _ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 28, height: 26).contentShape(.rect) }.buttonStyle(.plain).help(help).accessibilityLabel(name)
    }

    /// On its own, because it changes with every frame.
    private struct Times: View {
        let editor: Editor
        var body: some View {
            HStack(spacing: 4) {
                if let c = editor.trimmed {
                    Text(Clock.fine(c.length))
                    Text("long").foregroundStyle(.secondary)
                } else {
                    Text(Clock.fine(editor.time)).accessibilityIdentifier("time")
                    Text("/ \(Clock.text(editor.project.duration))").foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
        }
    }
}

struct TimelineArea: View {
    let editor: Editor
    @Binding var zoom: Double
    @State private var position = ScrollPosition(edge: .leading)
    /// How far it is scrolled.
    @State private var offset = 0.0
    @State private var pinched: Double?
    @State private var moving: Moving?

    /// A clip on its way to another place.
    struct Moving: Equatable {
        var clip: Clip.ID, by: Double
        /// The clip it will be in front of.
        var to: Int
    }

    static let margin = 24.0
    /// Without a song.
    static let height = 134.0

    var body: some View {
        GeometryReader { g in
            // The scale holds still while you pull at an edge.
            let length = max(editor.project.duration, 0.1), scale = max(40, g.size.width - 2 * Self.margin - 44) / (editor.trimming?.length ?? length) * zoom, seen = offset...(offset + g.size.width)
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    Ruler(editor: editor, scale: scale, seen: seen)
                    if let m = moving, let c = editor.project.clips.first(where: { $0.id == m.clip }) {
                        RoundedRectangle(cornerRadius: 6).fill(Tone.accent.opacity(0.12)).strokeBorder(Tone.accent, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .frame(width: max(c.length * scale, 2), height: Thumbs.height).offset(x: Self.margin + slot(m) * scale, y: 34).allowsHitTesting(false).animation(.snappy(duration: 0.2), value: m.to)
                    }
                    ForEach(Array(editor.project.clips.enumerated()), id: \.element.id) { i, c in
                        Strip(editor: editor, clip: c, begins: begins(i), index: i, scale: scale, seen: seen, moving: $moving)
                            .offset(x: Self.margin + begins(i) * scale, y: 34)
                            .animation(moving == nil || moving?.clip == c.id ? nil : .snappy(duration: 0.2), value: moving?.to)
                            .zIndex(moving?.clip == c.id ? 1 : 0)
                    }
                    Button { Command.addVideo.run(editor) } label: {
                        Image(systemName: "plus").font(.title3).frame(width: 30, height: 60).background(Tone.clip, in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help("Add another video (⌘I)")
                    .accessibilityLabel("Add video")
                    .offset(x: Self.margin + begins(editor.project.clips.count) * scale + 10, y: 34)
                    if let m = editor.project.music, editor.trimming == nil { SongStrip(editor: editor, music: m, scale: scale, seen: seen).offset(y: Self.height - 8) }
                    if editor.trimming == nil, moving == nil { Playhead(editor: editor, scale: scale) }
                }
                .frame(width: max(g.size.width, length * scale + 2 * Self.margin + 44), height: g.size.height, alignment: .topLeading)
                .coordinateSpace(.named("timeline"))
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: Double.self) { $0.contentOffset.x } action: { _, x in offset = x }
            .gesture(MagnifyGesture().onChanged { v in
                let start = pinched ?? zoom
                if pinched == nil { pinched = start }
                zoom = (start * v.magnification).clamped(1...128)
            }.onEnded { _ in pinched = nil })
            .onChange(of: zoom) { keepInSight(scale, g.size.width, always: true) }
            .onChange(of: editor.project.clips.map(\.id)) { _, ids in if let m = moving, !ids.contains(m.clip) { moving = nil } }
            .onChange(of: editor.moment) { keepInSight(scale, g.size.width, always: false) }
        }
    }

    /// Where a clip is shown to begin, in seconds. While its start is being pulled in, the gap in front stays open, so
    /// that the edge follows the pointer. While one of them is on its way to another place, the others make room for it.
    private func begins(_ i: Int) -> Double {
        if let m = moving, let from = editor.project.index(of: m.clip), i != from {
            let long = editor.project.clips[from].length, at = editor.project.begins(i)
            return at - (i > from ? long : 0) + (i >= m.to ? long : 0)
        }
        guard let t = editor.trimming, let c = editor.trimmed, t.isStart, i >= t.index else { return editor.project.begins(i) }
        return editor.project.begins(i) + (c.start - t.before.start) / t.before.speed
    }

    /// Where the clip would begin that is on its way.
    private func slot(_ m: Moving) -> Double {
        let at = editor.project.begins(m.to)
        return editor.project.index(of: m.clip).map { $0 < m.to ? at - editor.project.clips[$0].length : at } ?? at
    }

    /// Follows the playhead when it runs out of the window.
    private func keepInSight(_ scale: Double, _ width: Double, always: Bool) {
        let x = Self.margin + editor.time * scale
        if always { position.scrollTo(x: max(0, x - width / 2)) } else if x < offset || x > offset + width - 10 { position.scrollTo(x: max(0, x - width * 0.2)) }
    }
}

/// Times along the top. Drag anywhere on it to move the playhead.
private struct Ruler: View {
    let editor: Editor
    let scale: Double
    let seen: ClosedRange<Double>

    var body: some View {
        let length = editor.project.duration
        Canvas { c, size in
            let steps = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600], step = steps.first { $0 * scale > 62 } ?? 3600, margin = TimelineArea.margin
            var k = max(0, Int((seen.lowerBound - margin) / scale / step) - 1)
            while true {
                let t = Double(k) * step, x = margin + t * scale
                if x > min(seen.upperBound + 80, size.width) || t > length + step / 2 { break }
                c.fill(Path(CGRect(x: x, y: 18, width: 1, height: 6)), with: .color(.white.opacity(0.35)))
                c.draw(Text(step < 1 ? String(format: "%.1f", t) : Clock.text(t)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary), at: CGPoint(x: x + 3, y: 11), anchor: .leading)
                k += 1
            }
        }
        .frame(height: 30)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            editor.pause()
            editor.seek(to: (v.location.x - TimelineArea.margin) / scale, exact: false)
        }.onEnded { v in editor.seek(to: (v.location.x - TimelineArea.margin) / scale) })
        .accessibilityElement()
        .accessibilityLabel("Ruler")
    }
}

private struct Playhead: View {
    let editor: Editor
    let scale: Double

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 10))
            Rectangle().frame(width: 1.5)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.6), radius: 1.5)
        .frame(width: 12)
        .padding(.top, 20)
        .padding(.bottom, 10)
        .offset(x: TimelineArea.margin + editor.time * scale - 6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One clip: thumbnails, its keyframes below them, and edges to pull at.
private struct Strip: View {
    let editor: Editor
    let clip: Clip
    let begins: Double
    let index: Int
    let scale: Double
    let seen: ClosedRange<Double>
    @Binding var moving: TimelineArea.Moving?
    @GestureState private var isPulling = false
    @GestureState private var isHeld = false

    private var width: Double { max(clip.length * scale, 2) }
    private var isSelected: Bool { editor.selection == .clip(clip.id) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            thumbnails
                .frame(width: width, height: Thumbs.height)
                .background(Tone.clip)
                .clipShape(.rect(cornerRadius: 6))
                .overlay(alignment: .topLeading) { badges }
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(isSelected ? Tone.accent : .black.opacity(0.35), lineWidth: isSelected ? 2 : 1) }
                .contentShape(.rect)
                .pointerStyle(isAlone ? nil : isMoving ? .grabActive : .grabIdle)
                .gesture(grab)
                // A drag that the system breaks off doesn't end, it only stops.
                .onChange(of: isHeld) { if !isHeld, isMoving { moving = nil } }
                .help(isAlone ? "" : "Drag to put this shot somewhere else")
                .accessibilityElement()
                .accessibilityLabel("Clip \(index + 1)")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { choose(at: 0) }
                .contextMenu { menu }
            keys.frame(width: width, height: 20, alignment: .topLeading).offset(y: Thumbs.height + 3)
            edge(isStart: true)
            edge(isStart: false).offset(x: width - 8)
        }
        .scaleEffect(isMoving ? 1.04 : 1)
        .shadow(color: .black.opacity(isMoving ? 0.7 : 0), radius: 10, y: 4)
        .offset(x: isMoving ? moving?.by ?? 0 : 0)
    }

    private var isMoving: Bool { moving?.clip == clip.id }
    private var isAlone: Bool { editor.project.clips.count < 2 }

    private var thumbnails: some View {
        // A canvas is only drawn again when something it was handed has changed. So everything is read out here, and the
        // version is used in there: all the new thumbnails are is a higher number. The video itself is not handed over, as
        // SwiftUI would keep it open after the project is closed.
        let isHere = editor.sources[clip.footage] != nil, shape = editor.project.shape, mood = editor.project.mood, version = editor.thumbs.version
        return Canvas { c, size in
            guard isHere, version >= 0, let source = editor.sources[clip.footage] else { return }
            let w = Thumbs.height * shape.aspect, left = seen.lowerBound - TimelineArea.margin - begins * scale
            var k = max(0, Int(left / w))
            while Double(k) * w < min(size.width, left + (seen.upperBound - seen.lowerBound) + w) {
                let x = Double(k) * w, t = clip.start + min((x + w / 2) / scale, clip.length) * clip.speed
                if let i = editor.thumbs.image(clip, source, at: t, shape, mood) { c.draw(Image(decorative: i, scale: 1), in: CGRect(x: x, y: 0, width: w + 0.5, height: size.height)) }
                k += 1
            }
        }
    }

    @ViewBuilder private var badges: some View {
        HStack(spacing: 4) {
            if index > 0, clip.join != .cut { badge(Image(systemName: clip.join.symbol)) }
            if let t = clip.take { badge(Image(systemName: t.symbol)).help(t.words) }
            if clip.speed != 1 { badge("\(clip.speed.formatted())×") }
            if clip.volume == 0 { badge(Image(systemName: "speaker.slash.fill")) }
        }
        .padding(5)
        .opacity(width > 44 ? 1 : 0)
        .allowsHitTesting(false)
    }
    private func badge(_ t: String) -> some View { badge(Text(t)) }
    private func badge(_ v: some View) -> some View { v.font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.65), in: .rect(cornerRadius: 4)) }

    @ViewBuilder private var menu: some View {
        Button("Split at Playhead") { editor.split() }
        Button("Duplicate") { choose(at: nil); editor.duplicate() }
        Button("Move Earlier") { editor.move(clip.id, before: index - 1) }.disabled(index == 0)
        Button("Move Later") { editor.move(clip.id, before: index + 2) }.disabled(index >= editor.project.clips.count - 1)
        if index > 0 {
            Menu("Comes In") {
                ForEach(Join.allCases, id: \.self) { j in Toggle(j.name, isOn: Binding { clip.join == j } set: { _ in editor.setJoin(j, clip.id) }) }
                Divider()
                Button("All Clips Like This One") { editor.setJoin(clip.join) }
            }
        }
        Divider()
        Button("Delete", role: .destructive) { editor.selection = .clip(clip.id); editor.deleteSelection() }
    }

    // MARK: Hands

    private func choose(at x: Double?) {
        editor.pause()
        if let x { editor.seek(to: editor.project.begins(index) + (x / scale).clamped(0...max(0, clip.length - 0.002))) } else if editor.clip?.id != clip.id { editor.seek(to: editor.project.begins(index)) }
        editor.selection = .clip(clip.id)
    }

    /// A click goes there. Dragging puts the clip somewhere else.
    private var grab: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline")).updating($isHeld) { _, now, _ in now = true }.onChanged { v in
            if let to = target(v.translation.width) { moving = .init(clip: clip.id, by: v.translation.width, to: to) }
        }.onEnded { v in
            // Goes by the drag, not by what it has shown so far: that may be gone already.
            guard let to = target(v.translation.width) else { return choose(at: v.location.x - TimelineArea.margin - editor.project.begins(index) * scale) }
            withAnimation(.snappy(duration: 0.2)) {
                moving = nil
                editor.move(clip.id, before: to)
            }
        }
    }

    /// In front of which clip it lands when it has been dragged so far. Nil while that could still be a click.
    private func target(_ by: Double) -> Int? {
        let p = editor.project
        guard p.clips.count > 1, isMoving || abs(by) > 6 else { return nil }
        // The first one whose middle is to the right of its own.
        let middle = (p.begins(index) + clip.length / 2) * scale + by
        return p.clips.indices.first { $0 != index && (p.begins($0) + p.clips[$0].length / 2) * scale > middle } ?? p.clips.count
    }

    private func edge(isStart: Bool) -> some View {
        Rectangle().fill(isSelected ? Tone.accent : .clear).frame(width: 8, height: Thumbs.height)
            .overlay { if isSelected { Rectangle().fill(.black.opacity(0.6)).frame(width: 1.5, height: 18) } }
            .clipShape(.rect(topLeadingRadius: isStart ? 6 : 0, bottomLeadingRadius: isStart ? 6 : 0, bottomTrailingRadius: isStart ? 0 : 6, topTrailingRadius: isStart ? 0 : 6))
            .contentShape(.rect)
            .pointerStyle(.frameResize(position: isStart ? .leading : .trailing))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).updating($isPulling) { _, now, _ in now = true }.onChanged { v in
                if editor.trimming == nil { editor.beginTrim(clip.id, isStart: isStart) }
                editor.trim(by: v.translation.width / scale)
            }.onEnded { _ in editor.endTrim() })
            // The same here.
            .onChange(of: isPulling) { if !isPulling { editor.endTrim() } }
            .help(isStart ? "Drag to change where the clip starts" : "Drag to change where the clip ends")
            .accessibilityLabel(isStart ? "Clip start" : "Clip end")
    }

    private var keys: some View {
        ZStack(alignment: .topLeading) {
            if clip.shownKeys.count > 1 {
                let a = x(clip.shownKeys.first!), b = x(clip.shownKeys.last!)
                Capsule().fill(Tone.accent.opacity(0.35)).frame(width: max(0, b - a), height: 2).offset(x: a, y: 8)
            }
            ForEach(clip.shownKeys) { k in
                Mark(editor: editor, clip: clip, key: k, index: index, scale: scale).offset(x: x(k) - 9)
            }
        }
    }
    private func x(_ k: Key) -> Double { (k.time - clip.start) / clip.speed * scale }

    /// A keyframe. Click to go there, drag to change when it happens.
    private struct Mark: View {
        let editor: Editor
        let clip: Clip
        let key: Key
        let index: Int
        let scale: Double
        @State private var from: Double?

        var body: some View {
            let isSelected = editor.selection == .key(key.id)
            Image(systemName: key.move == .cut ? "square.fill" : key.move == .even ? "circle.fill" : "diamond.fill")
                .font(.system(size: isSelected ? 13 : 10))
                .foregroundStyle(isSelected ? .white : Tone.accent)
                .frame(width: 18, height: 18)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { v in
                    guard from != nil || abs(v.translation.width) > 3, let f = editor.footage(of: clip) else { return }
                    // Not read back from `from`: a keyframe that is taken away while you drag it no longer keeps anything.
                    let start = from ?? key.time
                    if from == nil { from = start; editor.pause() }
                    editor.selection = .key(key.id)
                    editor.change(key.id, "Move Keyframe") { $0.moveKey(key.id, to: f.snap(start + v.translation.width / scale * clip.speed), frame: f.frame) }
                    go(exact: false)
                }.onEnded { _ in
                    from = nil
                    editor.endGroup()
                    go(exact: true)
                })
                .help("Click to go to this keyframe. Drag to move it.")
                .accessibilityElement()
                .accessibilityLabel("Keyframe at \(Clock.fine(editor.project.begins(index) + (key.time - clip.start) / clip.speed))")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { go(exact: true) }
                .contextMenu {
                    ForEach([(Move.smooth, "Smooth from Here"), (.even, "Even from Here"), (.cut, "Jump from Here")], id: \.0) { m, name in
                        Toggle(name, isOn: Binding { key.move == m } set: { _ in editor.change(key.id, "Change Move") { $0.setMove(m, from: key.id) } })
                    }
                    Divider()
                    Button("Delete", role: .destructive) { editor.change(key.id, "Remove Keyframe") { $0.removeKey(key.id) } }
                }
        }

        private func go(exact: Bool) {
            guard let i = editor.project.index(of: clip.id), let k = editor.project.clips[i].keys.first(where: { $0.id == key.id }) else { return }
            editor.pause()
            editor.seek(to: editor.project.time(of: k.time, in: i), exact: exact)
            editor.selection = .key(k.id)
        }
    }
}
