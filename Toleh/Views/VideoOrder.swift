import SwiftUI
import TolehCore
import TolehMedia

/// All videos in the order they are shown. Drag one somewhere else, and its shots go along.
struct VideoOrder: View {
    let editor: Editor
    @State private var moving: Moving?
    @GestureState private var isDragging = false

    /// One on its way to another place.
    struct Moving: Equatable {
        var video: Footage.ID, by: CGSize
        /// The place it would get.
        var to: Int
    }

    private static let gap = 6.0

    var body: some View {
        let videos = editor.project.footage, byTime = editor.byTime
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Videos").font(.headline)
                Spacer()
                if byTime != videos.map(\.id) {
                    Button { withAnimation(.snappy) { editor.arrange(byTime) } } label: { Label("By Time", systemImage: "clock") }
                        .controlSize(.small)
                        .help("Puts them in the order they were filmed")
                }
            }
            .frame(height: 20)
            tiles(videos)
            Text("Drag to change the order.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func tiles(_ videos: [Footage]) -> some View {
        // Many get smaller, so that they don't push everything else out of sight.
        let columns = videos.count > 8 ? 6 : 4, height = videos.count > 8 ? 32.0 : 46, rows = (videos.count + columns - 1) / columns, order = order(videos)
        return GeometryReader { g in
            let size = CGSize(width: (g.size.width - Self.gap * Double(columns - 1)) / Double(columns), height: height)
            let place = { (i: Int) in CGPoint(x: Double(i % columns) * (size.width + Self.gap), y: Double(i / columns) * (size.height + Self.gap)) }
            /// The place that the one from here covers most when it has been dragged so far.
            let target = { (i: Int, by: CGSize) -> Int in
                let x = place(i).x + by.width, y = place(i).y + by.height
                return videos.indices.min { hypot(place($0).x - x, place($0).y - y) < hypot(place($1).x - x, place($1).y - y) } ?? i
            }
            ZStack(alignment: .topLeading) {
                ForEach(Array(videos.enumerated()), id: \.element.id) { i, f in
                    let isMoving = moving?.video == f.id, now = order.firstIndex(of: f.id) ?? i, at = place(isMoving ? i : now), by = isMoving ? moving?.by ?? .zero : .zero
                    Tile(editor: editor, video: f, number: now + 1, isMoving: isMoving)
                        .frame(width: size.width, height: size.height)
                        .offset(x: at.x + by.width, y: at.y + by.height)
                        .zIndex(isMoving ? 1 : 0)
                        .animation(isMoving ? nil : .snappy(duration: 0.22), value: now)
                        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).updating($isDragging) { _, now, _ in now = true }.onChanged { v in
                            moving = Moving(video: f.id, by: v.translation, to: target(i, v.translation))
                        }.onEnded { v in
                            // Goes by the drag, not by what it has shown so far: that may be gone already.
                            withAnimation(.snappy(duration: 0.22)) { moving = nil }
                            move(f.id, to: target(i, v.translation))
                        })
                        .contextMenu {
                            Button("Move to the Front") { move(f.id, to: 0) }.disabled(i == 0)
                            Button("Move Earlier") { move(f.id, to: i - 1) }.disabled(i == 0)
                            Button("Move Later") { move(f.id, to: i + 1) }.disabled(i == videos.count - 1)
                            Button("Move to the End") { move(f.id, to: videos.count - 1) }.disabled(i == videos.count - 1)
                        }
                        .accessibilityAction(named: "Move Earlier") { move(f.id, to: i - 1) }
                        .accessibilityAction(named: "Move Later") { move(f.id, to: i + 1) }
                }
            }
        }
        .frame(height: Double(rows) * (height + Self.gap) - Self.gap)
        // A drag that the system breaks off doesn't end, it only stops.
        .onChange(of: isDragging) { if !isDragging { moving = nil } }
    }

    /// As it would be if you let go now.
    private func order(_ videos: [Footage]) -> [Footage.ID] {
        var ids = videos.map(\.id)
        if let m = moving, let i = ids.firstIndex(of: m.video), ids.indices.contains(m.to) { ids.insert(ids.remove(at: i), at: m.to) }
        return ids
    }

    private func move(_ id: Footage.ID, to j: Int) {
        var ids = editor.project.footage.map(\.id)
        guard let i = ids.firstIndex(of: id), ids.indices.contains(j), i != j else { return }
        ids.insert(ids.remove(at: i), at: j)
        withAnimation(.snappy) { editor.arrange(ids) }
    }

    private struct Tile: View {
        let editor: Editor
        let video: Footage
        let number: Int
        let isMoving: Bool

        var body: some View {
            let shots = editor.project.clips.filter { $0.footage == video.id }, isHere = editor.clip?.footage == video.id
            Color.clear
                .overlay { if let i = picture(shots.first) { Image(decorative: i, scale: 2).resizable().scaledToFill() } else { Tone.clip } }
                .overlay { if shots.isEmpty { Color.black.opacity(0.6) } }
                .clipShape(.rect(cornerRadius: 6))
                .overlay(alignment: .topLeading) {
                    Text("\(number)").font(.caption2.bold().monospacedDigit()).padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.65), in: .rect(cornerRadius: 4)).padding(3)
                }
                .overlay(alignment: .bottomTrailing) { if shots.isEmpty { Image(systemName: "eye.slash").font(.caption2).foregroundStyle(.secondary).padding(4) } }
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(isMoving || isHere ? Tone.accent : .white.opacity(0.12), lineWidth: isMoving || isHere ? 2 : 1) }
                .scaleEffect(isMoving ? 1.08 : 1)
                .shadow(color: .black.opacity(isMoving ? 0.6 : 0), radius: 8, y: 3)
                .contentShape(.rect)
                .pointerStyle(isMoving ? .grabActive : .grabIdle)
                .onTapGesture { show(shots.first) }
                .help(words(shots.count))
                .accessibilityElement()
                .accessibilityLabel("Video \(number)")
                .accessibilityValue(words(shots.count))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { show(shots.first) }
        }

        private func show(_ shot: Clip?) {
            guard let shot, let i = editor.project.index(of: shot.id) else { return editor.say("No shot of this video is used.") }
            editor.pause()
            editor.seek(to: editor.project.begins(i))
            editor.selection = .clip(shot.id)
        }

        private func words(_ shots: Int) -> String {
            let when = editor.sources[video.id]?.filmed.map { ", filmed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            return "\(video.name)\(when). \(shots == 0 ? "No shot of it is used." : shots == 1 ? "One shot." : "\(shots) shots.")"
        }

        /// Its first shot, at a moment when that looks at the place, not at a planet or the sky.
        private func picture(_ shot: Clip?) -> CGImage? {
            let version = editor.thumbs.version   // Goes up when there is something new to show.
            guard version >= 0, let source = editor.sources[video.id] else { return nil }
            let c = shot ?? Clip(id: video.id, footage: video.id, start: 0, end: video.duration, steady: video.hasMotion ? .turns : .off)
            let part = switch c.take?.flight { case .land: 0.9; case .rise, .soar: 0.15; default: 0.5 }
            return editor.thumbs.image(c, source, at: c.start + part * (c.end - c.start), editor.project.shape, editor.project.mood, height: 84)
        }
    }
}
