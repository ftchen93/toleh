import SwiftUI
import TolehCore
import TolehMedia

struct EditorView: View {
    let editor: Editor
    let library: Library
    @State private var zoom = 1.0
    @State private var isTargeted = false

    var body: some View {
        @Bindable var editor = editor
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Stage(editor: editor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Tone.stage)
                Divider()
                Transport(editor: editor, zoom: $zoom).background(Tone.panel)
                // Even while another app is in front: the first click then does something here, not just wake the window.
                TimelineArea(editor: editor, zoom: $zoom).allowsWindowActivationEvents()
                    .frame(height: TimelineArea.height + (editor.project.music == nil ? 0 : SongStrip.height + 6))
                    .background(Tone.stage)
            }
            Divider()
            SidePanel(editor: editor)
                .frame(width: 292)
                .background(Tone.panel)
        }
        .overlay { if isTargeted { DropHint(text: "Add videos or a song") } }
        .dropDestination(for: URL.self) { urls, _ in Task { await editor.add(urls) }; return true } isTargeted: { isTargeted = $0 }
        .navigationTitle(editor.project.name)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Projects", systemImage: "chevron.left") { library.close() }.help("Back to all projects")
            }
            ToolbarItem(placement: .principal) { ShapePicker(editor: editor) }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Save Photo…", systemImage: "camera") { Command.photo.run(editor) }
                    .help("Save this picture as a photo (⇧⌘P)")
                    .disabled(!editor.canFinish)
                Button("Export…", systemImage: "square.and.arrow.up") { Command.export.run(editor) }
                    .help("Make the finished video (⌘E)")
                    .disabled(!editor.canFinish)
            }
        }
        .sheet(isPresented: $editor.isExporting) { ExportSheet(editor: editor) }
        .background(Keys(editor: editor))
    }
}

/// The keyboard, while you aren't typing somewhere.
private struct Keys: NSViewRepresentable {
    let editor: Editor

    final class Listener: NSView {
        var monitor: Any?
        var handle: ((NSEvent) -> Bool)?
        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, let window, e.window === window, window.attachedSheet == nil, !(window.firstResponder is NSText) else { return e }
                return handle?(e) == true ? nil : e
            }
        }
    }

    func makeNSView(context: Context) -> Listener {
        let v = Listener()
        v.handle = { [editor] in Self.press($0, editor) }
        return v
    }
    func updateNSView(_ v: Listener, context: Context) {}

    /// - Returns: whether the key meant something.
    static func press(_ e: NSEvent, _ editor: Editor) -> Bool {
        if let c = Command(e) { c.run(editor); return true }
        let m = e.modifierFlags.intersection([.command, .option, .control, .shift])
        guard m.isSubset(of: .shift) else { return false }
        if [51, 117].contains(e.keyCode) { editor.deleteSelection(); return true }
        guard editor.missing.isEmpty else { return false }
        let far = m.contains(.shift)
        switch e.keyCode {
        case 49: editor.togglePlay()                      // Space
        case 123: editor.step(far ? -15 : -1)             // Left
        case 124: editor.step(far ? 15 : 1)               // Right
        case 126: editor.goToKey(-1)                      // Up
        case 125: editor.goToKey(1)                       // Down
        case 115: editor.seek(to: 0)                      // Home
        case 119: editor.seek(to: editor.project.duration)  // End
        case 53:                                          // Escape
            guard editor.following != .no else { return false }
            editor.cancelFollowing()
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "k": editor.toggleKey()
            case "f": editor.beginFollowing()
            case "[": editor.trimHere(start: true)
            case "]": editor.trimHere(start: false)
            default: return false
            }
        }
        return true
    }
}

struct DropHint: View {
    let text: String

    var body: some View {
        RoundedRectangle(cornerRadius: 14).fill(Tone.accent.opacity(0.12)).strokeBorder(Tone.accent, lineWidth: 2)
            .overlay { Label(text, systemImage: "plus.circle.fill").font(.title2.bold()).padding(16).background(.regularMaterial, in: .capsule) }
            .padding(12)
            .allowsHitTesting(false)
    }
}

private struct ShapePicker: View {
    let editor: Editor

    var body: some View {
        Picker("Shape", selection: Binding { editor.project.shape } set: { s in editor.edit("Shape") { $0.shape = s } }) {
            ForEach(Shape.allCases, id: \.self) { s in
                Label { Text(s.rawValue) } icon: { Image(systemName: s.symbol) }.tag(s)
            }
        }
        .pickerStyle(.segmented)
        .labelStyle(.titleOnly)
        .help("The shape of the finished video")
        .accessibilityIdentifier("shape")
    }
}

extension Shape {
    var symbol: String {
        switch self {
        case .tall: "rectangle.portrait"
        case .post: "rectangle.ratio.3.to.4"
        case .square: "square"
        case .wide: "rectangle"
        }
    }
}

/// The picture, and what lies on top of it.
private struct Stage: View {
    let editor: Editor

    var body: some View {
        ZStack {
            if let f = editor.missing.first {
                Missing(editor: editor, footage: f)
            } else {
                ViewportView(editor: editor, kind: .view)
                    .aspectRatio(editor.project.shape.aspect, contentMode: .fit)
                    .overlay { Sights(editor: editor) }
                    .padding(18)
            }
        }
        // At the top, where there's mostly sky: the people to click are further down.
        .overlay(alignment: .top) { Remark(editor: editor).padding(.top, 28) }
    }
}

private struct Missing: View {
    let editor: Editor
    let footage: Footage

    var body: some View {
        ContentUnavailableView {
            Label("Can’t find “\(footage.name)”", systemImage: "questionmark.video")
        } description: {
            Text("It was moved or deleted, or it’s on a disk that isn’t connected.")
        } actions: {
            Button("Show Me Where It Is…") { editor.locate(footage) }.buttonStyle(.borderedProminent)
            Button("Look Again") { Task { await editor.openFootage() } }
            if editor.project.clips.contains(where: { $0.footage != footage.id }) {
                Button("Remove It from the Project") { editor.removeClips(of: footage) }
            }
        }
    }
}

/// Boxes round the people you can follow.
private struct Sights: View {
    let editor: Editor

    var body: some View {
        GeometryReader { g in
            if case .choosing(let people) = editor.following {
                let map = PictureMap(editor.aim, aspect: g.size.width / g.size.height)
                ForEach(people) { s in
                    if let p = map.point(s.spot.direction) {
                        let long = 2 * map.half.x, w = 2 * tan(min(s.width, 150).radians / 2) / long * g.size.width, h = 2 * tan(min(s.height, 150).radians / 2) / long * g.size.width
                        Button { editor.follow(s) } label: {
                            RoundedRectangle(cornerRadius: 8).fill(Tone.accent.opacity(0.14)).strokeBorder(Tone.accent, lineWidth: 2.5).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .frame(width: max(w, 26), height: max(h, 26))
                        .position(x: p.x * g.size.width, y: p.y * g.size.height)
                        .help("Follow this person")
                        .accessibilityLabel("Follow this person")
                    }
                }
            }
        }
        .clipped()
    }
}

/// One line at the top of the picture: what to do next, how far along something is, or how it went.
private struct Remark: View {
    let editor: Editor

    var body: some View {
        switch editor.following {
        case .looking: bubble { ProgressView().controlSize(.small); Text("Looking for people…") }
        case .choosing(let people):
            bubble {
                Text(people.isEmpty ? "Nobody recognised here. Click what you want to follow." : "Click who to follow. Anything else works too.")
                Button("Cancel") { editor.cancelFollowing() }
            }
        case .running(let p):
            bubble {
                ProgressView(value: p).frame(width: 140)
                Text("Following…").monospacedDigit()
                Button("Stop") { editor.cancelFollowing() }
            }
        case .no:
            if case .drafting(let p) = editor.helper.work {
                bubble { ProgressView(value: p).frame(width: 140); Text("Cutting a draft…") }
            } else if let n = editor.note { bubble { Text(n) } }
        }
    }

    private func bubble(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10, content: content).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial, in: .capsule)
    }
}
