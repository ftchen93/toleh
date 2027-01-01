import SwiftUI
import TolehCore
import TolehMedia

/// The song under the video: which one, which part of it, and how loud.
struct MusicPanel: View {
    let editor: Editor
    /// Brings the panel up to where all of it can be seen.
    let show: () -> Void
    /// The kind of songs that the list shows. Nil while it is closed.
    @State private var kind: Shelf.Kind?

    var body: some View {
        Panel("Music") {
            if let l = editor.listening {
                Listening(editor: editor, listening: l)
            } else if let m = editor.project.music {
                if editor.isSongMissing { Lost(editor: editor, song: m.song) } else { Playing(editor: editor, music: m, kind: $kind) }
            } else {
                NoSong(editor: editor, kind: $kind)
            }
        }
        .onChange(of: kind == nil) { if kind != nil { withAnimation { show() } } }
    }
}

private struct NoSong: View {
    let editor: Editor
    @Binding var kind: Shelf.Kind?

    var body: some View {
        HStack(spacing: 8) {
            ListButton(editor: editor, title: "Pick One", kind: $kind)
            Button { Command.music.run(editor) } label: { Label("Your Own…", systemImage: "music.note").frame(maxWidth: .infinity) }.help("Or drop one on the window (⇧⌘M)")
        }
        .controlSize(.large)
        if let kind { SongList(editor: editor, kind: kind) { self.kind = $0 } }
        Text("The cuts land on its beat, and it gets quieter when someone laughs or talks.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Opens and closes the list of songs.
private struct ListButton: View {
    let editor: Editor
    let title: String
    @Binding var kind: Shelf.Kind?

    var body: some View {
        Button { withAnimation(.snappy) { kind = kind == nil ? first : nil } } label: {
            HStack(spacing: 6) {
                Image(systemName: "music.note.list")
                Text(title)
                Image(systemName: "chevron.down").font(.caption2.bold()).rotationEffect(.degrees(kind == nil ? 0 : 180))
            }
            .frame(maxWidth: .infinity)
        }
        .help("\(Shelf.Kind.allCases.reduce(0) { $0 + Shelf.songs($1).count }) songs that come with Toleh")
        .accessibilityLabel(title)
        .accessibilityValue(kind == nil ? "closed" : "open")
    }

    /// The kind that is under the video now.
    private var first: Shelf.Kind { editor.project.music.flatMap { Shelf.kind(of: $0.song) } ?? (editor.helper.wishes.feel == .calm ? .chill : .happy) }
}

/// The songs that come with Toleh. A click puts one under the video and plays it, so you can try one after the other.
private struct SongList: View {
    let editor: Editor
    let kind: Shelf.Kind
    let choose: (Shelf.Kind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                ForEach(Shelf.Kind.allCases, id: \.self) { k in
                    Button { choose(k) } label: {
                        Text(k.name).font(.callout).lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity).padding(.vertical, 4)
                            .foregroundStyle(k == kind ? .black : .primary)
                            .background(k == kind ? AnyShapeStyle(Tone.accent) : AnyShapeStyle(.white.opacity(0.08)), in: .rect(cornerRadius: 6))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(k == kind ? .isSelected : [])
                }
            }
            VStack(spacing: 1) { ForEach(Shelf.songs(kind)) { Row(editor: editor, song: $0) } }
        }
    }

    private struct Row: View {
        let editor: Editor
        let song: Song
        @State private var isPointedAt = false

        var body: some View {
            let isIn = editor.project.music?.song.own == song.own, isHeard = isIn && editor.isPlaying
            Button { if isIn { editor.togglePlay() } else { editor.add(ours: song) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: isHeard ? isPointedAt ? "pause.fill" : "speaker.wave.2.fill" : isIn || isPointedAt ? "play.fill" : "music.note")
                        .font(.callout).foregroundStyle(isIn ? AnyShapeStyle(Tone.accent) : AnyShapeStyle(.secondary)).frame(width: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(song.name).fontWeight(isIn ? .semibold : .regular).lineLimit(1)
                        Text([song.artist, song.tempo.map { "\(Int($0.rounded())) BPM" }].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(Clock.text(song.duration)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(isIn ? Tone.accent.opacity(0.16) : .white.opacity(isPointedAt ? 0.07 : 0), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isPointedAt = $0 }
            .help(isIn ? song.name : "Hear “\(song.name)” with your video")
            .accessibilityElement()
            .accessibilityLabel(song.name)
            .accessibilityAddTraits(isIn ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { if isIn { editor.togglePlay() } else { editor.add(ours: song) } }
        }
    }
}

extension Shelf.Kind {
    var name: String { rawValue.capitalized }
}

private struct Listening: View {
    let editor: Editor
    let listening: Editor.Listening

    var body: some View {
        HStack(spacing: 10) {
            ProgressView(value: listening.part).accessibilityLabel("Listening")
            Button("Stop") { editor.stopListening() }.controlSize(.small)
        }
        Text("Finding the beat of “\(listening.name)”…").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }
}

private struct Lost: View {
    let editor: Editor
    let song: Song

    var body: some View {
        Label("Can’t find “\(song.name)”", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.primary, Tone.accent).lineLimit(2)
        Text("The song was moved or deleted, or it’s on a disk that isn’t connected. The cuts stay as they are.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Show Me Where It Is…") { editor.locateSong() }
            Button("Remove") { editor.removeMusic() }
        }
    }
}

private struct Playing: View {
    let editor: Editor
    let music: Music
    @Binding var kind: Shelf.Kind?

    var body: some View {
        let song = music.song
        HStack(spacing: 10) {
            Image(systemName: "music.note").foregroundStyle(Tone.accent).frame(width: 34, height: 34).background(Tone.accent.opacity(0.16), in: .rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 1) {
                Text(song.name).fontWeight(.medium).lineLimit(1).help(song.name)
                Text([song.artist, song.tempo.map { "\(Int($0.rounded())) BPM" } ?? "no clear beat"].compactMap { $0 }.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Your Own Song…") { Command.music.run(editor) }
                Divider()
                Button("Remove", role: .destructive) { editor.removeMusic() }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Song options")
        }
        HStack(spacing: 8) {
            ListButton(editor: editor, title: "All Songs", kind: $kind)
            Button { editor.addAnother() } label: { Label("Another", systemImage: "shuffle").frame(maxWidth: .infinity) }
                .help("Another one of Toleh’s songs, of another kind")
                .accessibilityLabel("Another song")
        }
        if let kind { SongList(editor: editor, kind: kind) { self.kind = $0 } }
        SongMap(editor: editor, music: music, length: editor.project.duration)
        Dial(name: "Song", value: music.volume * 100, range: 0...100, unit: "%") { v in editor.changeMusic("Song Volume", group: "song volume") { $0.volume = v / 100 } } done: { editor.endGroup() }
        Dial(name: "Video", value: music.own * 100, range: 0...100, unit: "%") { v in editor.changeMusic("Video Volume", group: "video volume") { $0.own = v / 100 } } done: { editor.endGroup() }
            .help("How loud the video’s own sound stays under the song")
        VStack(alignment: .leading, spacing: 6) {
            if song.hasBeat {
                Toggle("Cut on the beat", isOn: Binding { music.leads } set: { on in editor.changeMusic(on ? "Cut on the Beat" : "Cut Freely") { $0.leads = on } })
                    .help("Cuts land on a beat, and stay on one while you edit")
            } else {
                Text("Without a clear beat, the cuts stay where they are.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Quieter for laughs and voices", isOn: Binding { music.givesWay } set: { on in editor.changeMusic("Make Room") { $0.givesWay = on } })
                .help("The song steps back while someone laughs or talks, and the video’s own sound comes forward")
                .disabled(music.own == 0)
        }
    }
}

/// All of the song, and the part of it that plays. Drag that somewhere else.
private struct SongMap: View {
    let editor: Editor
    let music: Music
    /// How long the video is.
    let length: Double
    /// Where the song would start if you let go now.
    @State private var dragged: Double?
    @GestureState private var isDragging = false

    var body: some View {
        let song = music.song, from = dragged ?? music.from, end = min(song.duration, from + length)
        VStack(spacing: 6) {
            GeometryReader { g in
                let scale = g.size.width / song.duration, a = max(0, from) * scale, b = max(a + 6, end * scale)
                /// Where the song starts after a drag. The part stays where you took hold of it. Taken outside of it, it comes to the pointer.
                let start = { (v: DragGesture.Value) -> Double in
                    let now = music.from * scale, wide = min(length, song.duration) * scale, held = (now...(now + wide)).contains(v.startLocation.x) ? v.startLocation.x - now : wide / 2
                    return ((v.location.x - held) / scale).clamped(0...max(0, song.duration - min(length, song.duration * 0.25)))
                }
                bars(song.levels, a...b)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 5).fill(Tone.accent.opacity(0.1)).strokeBorder(Tone.accent, lineWidth: 1.5).frame(width: b - a).offset(x: a)
                    }
                    .overlay(alignment: .leading) { if dragged == nil { Needle(editor: editor, music: music, length: length, scale: scale) } }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0).updating($isDragging) { _, now, _ in now = true }.onChanged { v in
                        dragged = start(v)
                    }.onEnded { v in
                        let new = start(v)
                        if abs(new - music.from) > 0.05 { editor.playSong(from: new) }
                        dragged = nil
                    })
                    .onChange(of: isDragging) { if !isDragging { dragged = nil } }
            }
            .frame(height: 42)
            .help("Drag to choose another part of the song")
            .accessibilityElement()
            .accessibilityLabel("Part of the song that plays")
            .accessibilityValue("\(Clock.text(max(0, from))) to \(Clock.text(end))")
            HStack {
                Text("\(Clock.text(max(0, from))) – \(Clock.text(end))").monospacedDigit()
                Text(from + length > song.duration + 0.1 ? "goes round" : "of \(Clock.text(song.duration))").foregroundStyle(.tertiary)
                Spacer()
                Button("Another Part") { editor.playAnotherPart() }.controlSize(.small).disabled(!song.hasBeat)
                    .help("Goes on to the next good part of the song, and plays it")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func bars(_ levels: Data, _ inside: ClosedRange<Double>) -> some View {
        Canvas { c, size in
            let step = 3.0, n = Int(size.width / step), each = Double(levels.count) / Double(max(1, n))
            let means = (0..<n).map { k -> Double in
                let a = levels.startIndex + Int(Double(k) * each), part = levels[min(a, levels.endIndex)..<min(levels.endIndex, max(a + 1, levels.startIndex + Int(Double(k + 1) * each)))]
                return part.isEmpty ? 0 : Double(part.reduce(0) { $0 + Int($1) }) / Double(part.count)
            }
            // From end to end the loudest parts nearly fill it, however even or uneven the song is.
            let top = max(means.max() ?? 0, 1)
            for (k, m) in means.enumerated() {
                let h = max(2, m / top * (size.height - 8)), x = Double(k) * step
                c.fill(Path(roundedRect: CGRect(x: x, y: (size.height - h) / 2, width: 2, height: h), cornerRadius: 1), with: .color(inside.contains(x + 1) ? Tone.accent : .white.opacity(0.22)))
            }
        }
    }

    /// Where in the song the playhead is. On its own, because it moves all the time.
    private struct Needle: View {
        let editor: Editor
        let music: Music
        let length: Double
        let scale: Double

        var body: some View {
            let t = editor.moment
            if let p = music.pieces(length).last(where: { $0.at <= t }), t <= p.end {
                Rectangle().fill(.white).frame(width: 1.5).offset(x: (p.from + t - p.at) * scale).allowsHitTesting(false)
            }
        }
    }
}

/// The song under the clips, with its beats. Click it to go there. Drag it, and another part of it plays here.
struct SongStrip: View {
    let editor: Editor
    let music: Music
    let scale: Double
    let seen: ClosedRange<Double>
    /// How far it has been dragged, in seconds.
    @State private var by = 0.0
    @GestureState private var isDragging = false

    static let height = 26.0

    var body: some View {
        // Read out here: a canvas doesn't notice changes in what it reads itself.
        var now = music
        let _ = now.from -= by
        let length = editor.project.duration, pieces = now.pieces(length), marks = music.isLeading ? now.marks(length) : [], loud = by == 0 ? Mix(editor.project).music : nil, name = music.song.name
        return Canvas { c, size in
            draw(c, size, pieces, marks, loud, name)
        }
        .frame(width: seen.upperBound - seen.lowerBound, height: Self.height)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).updating($isDragging) { _, now, _ in now = true }.onChanged { v in
            if by != 0 || abs(v.translation.width) > 4 { by = v.translation.width / scale }
        }.onEnded { v in
            if by == 0, abs(v.translation.width) <= 4 {
                editor.pause()
                editor.seek(to: (v.startLocation.x - TimelineArea.margin) / scale)
            } else {
                editor.playSong(from: music.from - v.translation.width / scale)
            }
            by = 0
        })
        .onChange(of: isDragging) { if !isDragging { by = 0 } }
        .offset(x: seen.lowerBound)
        .help("“\(name)”. Drag it to hear another part of it here.")
        .accessibilityElement()
        .accessibilityLabel("Song under the clips")
        .accessibilityValue(name)
    }

    private func draw(_ c: GraphicsContext, _ size: CGSize, _ pieces: [Music.Piece], _ marks: [Music.Mark], _ loud: Mix.Curve?, _ name: String) {
        let song = music.song, levels = song.levels, top = max(1e-6, loud?.points.map(\.gain).max() ?? 1)
        func x(_ t: Double) -> Double { TimelineArea.margin + t * scale - seen.lowerBound }
        for p in pieces where x(p.end) > 0 && x(p.at) < size.width {
            let (a, b) = (x(p.at), x(p.end) - 1)
            c.fill(Path(roundedRect: CGRect(x: a, y: 0, width: max(1, b - a), height: size.height), cornerRadius: 5), with: .color(Tone.accent.opacity(0.15)))
            // As loud as you hear it: where it makes room for a laugh, you see that as well.
            for k in stride(from: max(0, Int(-a / 3)), to: Int(min(b, size.width) - a) / 3, by: 1) {
                let t = (Double(k) * 3 + 1) / scale, wide = 3 / scale, i = levels.startIndex + Int((p.from + t) / Song.fine), j = max(i + 1, levels.startIndex + Int((p.from + t + wide) / Song.fine))
                guard i < levels.endIndex else { break }
                let part = levels[i..<min(j, levels.endIndex)], level = Double(part.reduce(0) { $0 + Int($1) }) / Double(part.count) / 220 * (loud?.gain(at: p.at + t) ?? top) / top, h = max(1.5, min(1, level) * (size.height - 6))
                c.fill(Path(roundedRect: CGRect(x: a + Double(k) * 3 + 1, y: size.height - 3 - h, width: 2, height: h), cornerRadius: 1), with: .color(Tone.accent.opacity(0.6)))
            }
        }
        // Only as many beats as the eye can tell apart.
        let bars = marks.filter { $0.kind == .bar }, every = bars.count > 1 ? (bars[bars.count - 1].time - bars[0].time) / Double(bars.count - 1) * scale : 0
        for m in marks where every > 7 && (m.kind == .bar || (m.kind > .between && every > 28)) {
            let at = x(m.time)
            guard at >= 0, at <= size.width else { continue }
            c.fill(Path(CGRect(x: at - 0.5, y: 0, width: 1, height: m.kind == .bar ? size.height : 7)), with: .color(.white.opacity(m.kind == .bar ? 0.4 : 0.3)))
        }
        let label = c.resolve(Text("\(Image(systemName: "music.note")) \(name)").font(.caption2.bold())), wide = min(label.measure(in: CGSize(width: 220, height: 20)).width, 220), left = max(x(pieces.first?.at ?? 0), 0) + 5
        guard !pieces.isEmpty, wide + 12 < size.width else { return }
        c.fill(Path(roundedRect: CGRect(x: left, y: 5, width: wide + 10, height: 16), cornerRadius: 4), with: .color(.black.opacity(0.6)))
        c.draw(label, in: CGRect(x: left + 5, y: 6, width: wide, height: 14))
    }
}
