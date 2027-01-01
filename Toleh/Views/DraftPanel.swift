import SwiftUI
import TolehCore

/// To the right of the picture: what Toleh does for you, or every setting by hand.
struct SidePanel: View {
    enum Side: String { case draft, hand }

    let editor: Editor
    @AppStorage("side") private var side = Side.draft

    var body: some View {
        VStack(spacing: 0) {
            Picker("Panel", selection: $side) {
                Text("Draft").tag(Side.draft)
                Text("By Hand").tag(Side.hand)
            }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)
            switch side {
            case .draft: DraftPanel(editor: editor, helper: editor.helper)
            case .hand: Inspector(editor: editor)
            }
        }
    }
}

struct DraftPanel: View {
    let editor: Editor
    let helper: Helper

    var body: some View {
        ScrollViewReader { scroller in ScrollView {
            VStack(spacing: 0) {
                if editor.project.footage.count > 1 {
                    // Whoever has just dropped videos in is still in the Finder. The first drag has to work all the same.
                    // Never switched off, not even while a draft is being made: that would break off a drag that is going on.
                    VideoOrder(editor: editor).allowsWindowActivationEvents()
                    Divider()
                }
                switch helper.work {
                case .watching(let p): Watching(helper: helper, part: p)
                default: if helper.isReady { Choices(helper: helper) } else { Invitation(helper: helper) }
                }
                Divider()
                MusicPanel(editor: editor) { scroller.scrollTo("music", anchor: .top) }.id("music")
                if !helper.isBusy, let c = editor.clip {
                    Divider()
                    Looks(editor: editor, clip: c)
                }
                if helper.isReady, !helper.isBusy, let c = editor.clip {
                    Divider()
                    ThisShot(editor: editor, helper: helper, clip: c)
                    if !helper.moments.isEmpty {
                        Divider()
                        MoreMoments(editor: editor, helper: helper)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize) }
        .disabled(!editor.missing.isEmpty || editor.project.clips.isEmpty)
        // A little patience, so that nothing is worked out while a clip is still being pulled at.
        .task(id: helper.now) {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { await helper.findIdeas() }
        }
    }
}

private struct Invitation: View {
    let helper: Helper

    var body: some View {
        Panel("First Draft") {
            Text("Toleh can watch your footage, pick the good moments, point the camera at the people and animals in them and cut it all together.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button { helper.watchAndDraft() } label: { Label("Make a First Draft", systemImage: "sparkles").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).controlSize(.large)
            Text("Nothing leaves this Mac.").font(.callout).foregroundStyle(.tertiary)
        }
    }
}

private struct Watching: View {
    let helper: Helper
    let part: Double

    var body: some View {
        Panel("Watching Your Footage") {
            HStack(spacing: 10) {
                ProgressView(value: part).accessibilityLabel("Watching")
                Text("\(Int(part * 100))%").monospacedDigit().foregroundStyle(.secondary)
                Button("Stop") { helper.stop() }.controlSize(.small)
            }
            Text("Looking for people, animals, smiles, laughter and good views. You can look around meanwhile. Nothing leaves this Mac.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What the draft should be like.
private struct Choices: View {
    let helper: Helper

    var body: some View {
        @Bindable var helper = helper
        Panel("Draft") {
            row("Length") {
                Picker("Length", selection: $helper.wishes.length) {
                    Text("15 s").tag(Double?.some(15))
                    Text("30 s").tag(Double?.some(30))
                    Text("1 min").tag(Double?.some(60))
                    Text("All").tag(Double?.none)
                }
                .help("“All” keeps every good moment")
            }
            row("View") {
                Picker("View", selection: $helper.wishes.view) {
                    Text("Wide").tag(Wishes.View.wide)
                    Text("Close").tag(Wishes.View.close)
                }
                .help("The whole place with everybody in it, always on the move, or near to one or two people at a time")
            }
            row("Feel") {
                Picker("Feel", selection: $helper.wishes.feel) {
                    Text("Calm").tag(Wishes.Feel.calm)
                    Text("Lively").tag(Wishes.Feel.lively)
                }
                .help("Longer shots, or quicker cuts")
            }
            if !helper.people.isEmpty || !helper.animals.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Who it’s about").foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            // In front, where they can be seen: there are never many, but there may be a whole row of people.
                            ForEach(helper.animals, id: \.self) { k in FaceButton(name: k.words, picture: helper.portraits[k], symbol: k.symbol, isChosen: helper.isChosen(k)) { helper.toggle(k) }.help("Mostly about the \(k.words.lowercased())") }
                            ForEach(helper.people) { p in FaceButton(name: "Person \(p.id + 1)", picture: helper.faces[p.portrait], symbol: "person.fill", isChosen: helper.isChosen(p)) { helper.toggle(p) } }
                        }.padding(2)
                    }
                    .scrollIndicators(.never)
                }
                .help("Choose one or more of them. With nobody chosen, Toleh decides.")
            }
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Swing from shot to shot", isOn: $helper.wishes.swings).help("The camera turns to the next shot instead of cutting to it")
                Toggle("Start and end as a tiny planet", isOn: $helper.wishes.planet)
                Toggle("Put a song under it", isOn: $helper.wishes.music).help("One of Toleh’s, cut on its beat. A song you chose yourself stays.")
            }
            HStack(spacing: 8) {
                Button { helper.draft() } label: { Text("Make Draft").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
                    .help("Cut a new draft like this. ⌘Z brings the last one back.")
                Button { helper.draft(isNew: true) } label: { Label("Surprise Me", systemImage: "dice").frame(maxWidth: .infinity) }
                    .help("The same wishes, but other moments (⇧⌘D)")
            }
            .controlSize(.large)
        }
        .disabled(helper.isBusy)
    }

    private func row(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 50, alignment: .leading).foregroundStyle(.secondary)
            content().pickerStyle(.segmented).labelsHidden()
        }
    }
}

/// Somebody the video could be about, or some animals.
private struct FaceButton: View {
    let name: String
    let picture: CGImage?
    /// As long as there is no picture.
    let symbol: String
    let isChosen: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            ZStack {
                Circle().fill(Tone.clip)
                if let picture { Image(decorative: picture, scale: 2).resizable().scaledToFill() } else { Image(systemName: symbol).foregroundStyle(.tertiary) }
            }
            .frame(width: 46, height: 46)
            .clipShape(.circle)
            .overlay { Circle().strokeBorder(isChosen ? Tone.accent : .white.opacity(0.15), lineWidth: isChosen ? 3 : 1) }
            .overlay(alignment: .bottomTrailing) { if isChosen { Image(systemName: "checkmark.circle.fill").foregroundStyle(.black, Tone.accent) } }
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// The look of the whole video, shown on the clip under the playhead.
private struct Looks: View {
    let editor: Editor
    let clip: Clip

    var body: some View {
        Panel("Look") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: editor.project.shape.aspect > 1 ? 3 : 5), spacing: 8) {
                ForEach(Mood.allCases, id: \.self) { m in
                    Button { editor.wear(m) } label: { Tile(editor: editor, clip: clip, mood: m) }
                        .buttonStyle(.plain)
                        .help(m == .plain ? "The colours as they came out of the camera" : "Puts the light right in every shot, and gives all of them this look")
                        .accessibilityLabel(m.name)
                        .accessibilityAddTraits(editor.project.mood == m ? .isSelected : [])
                }
            }
        }
    }

    private struct Tile: View {
        let editor: Editor
        let clip: Clip
        let mood: Mood

        var body: some View {
            let isWorn = editor.project.mood == mood
            VStack(spacing: 4) {
                Color.clear
                    .aspectRatio(editor.project.shape.aspect, contentMode: .fit)
                    .overlay { if let i = picture { Image(decorative: i, scale: 2).resizable().scaledToFill() } else { Tone.clip } }
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(isWorn ? Tone.accent : .white.opacity(0.12), lineWidth: isWorn ? 2.5 : 1) }
                Text(mood.name).font(.caption2).lineLimit(1).foregroundStyle(isWorn ? .primary : .secondary)
            }
            .contentShape(.rect)
        }

        private var picture: CGImage? {
            let version = editor.thumbs.version   // Goes up when there is something new to show.
            guard version >= 0, let source = editor.sources[clip.footage] else { return nil }
            return editor.thumbs.image(clip, source, at: (clip.start + clip.end) / 2, editor.project.shape, mood, height: 84)
        }
    }
}

/// The clip under the playhead, and other ways to show it.
private struct ThisShot: View {
    let editor: Editor
    let helper: Helper
    let clip: Clip

    var body: some View {
        Panel("This Shot") {
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    tool("Earlier", "arrow.left", "One place further to the front (⌥⌘←). Or drag it on the timeline.") { editor.moveClip(-1) }.disabled(!editor.canMoveClip(-1))
                    tool("Later", "arrow.right", "One place further to the back (⌥⌘→). Or drag it on the timeline.") { editor.moveClip(1) }.disabled(!editor.canMoveClip(1))
                    tool("Remove", "trash", "Take this shot out") { editor.selection = .clip(clip.id); editor.deleteSelection() }
                }
                HStack(spacing: 6) {
                    tool("Closer", "plus.magnifyingglass", "Show less, bigger") { editor.changeClip("Closer", group: "closer") { $0.zoom(by: 0.85) } }
                    tool("Wider", "minus.magnifyingglass", "Show more, smaller") { editor.changeClip("Wider", group: "closer") { $0.zoom(by: 1 / 0.85) } }
                    tool("Swap", "arrow.triangle.2.circlepath", "Another good moment instead of this one") { helper.swap() }.disabled(helper.moments.isEmpty || helper.placing != nil)
                }
            }
            if !helper.flights.isEmpty {
                HStack(spacing: 8) {
                    Text("Camera").foregroundStyle(.secondary)
                    Menu {
                        ForEach(helper.flights, id: \.self) { f in Button { helper.use(flight: f) } label: { Label(f.words, systemImage: clip.take?.flight == f ? "checkmark" : f.symbol) } }
                    } label: { Label(clip.take?.flight?.words ?? "By Hand", systemImage: clip.take?.flight?.symbol ?? "hand.draw") }
                    .help("How the camera moves in this shot")
                }
                .disabled(helper.placing != nil)
            }
            if !helper.angles.isEmpty {
                Text("Other angles at this moment").foregroundStyle(.secondary)
                Ideas(editor: editor, helper: helper, ideas: helper.angles) { helper.use(angle: $0) }
            }
        }
    }

    private func tool(_ name: String, _ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { VStack(spacing: 3) { Image(systemName: symbol).frame(height: 16); Text(name).font(.caption) }.frame(maxWidth: .infinity).padding(.vertical, 3) }.help(help)
    }
}

private struct MoreMoments: View {
    let editor: Editor
    let helper: Helper

    var body: some View {
        Panel("Good Moments Not Used") {
            Ideas(editor: editor, helper: helper, ideas: helper.moments) { helper.use(moment: $0) }
            Text("Click one to put it in. It goes where it belongs in time.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Small pictures to choose from.
private struct Ideas: View {
    let editor: Editor
    let helper: Helper
    let ideas: [Helper.Idea]
    let choose: (Helper.Idea) -> Void

    var body: some View {
        let aspect = editor.project.shape.aspect
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: aspect > 1 ? 2 : 3), spacing: 6) {
            ForEach(ideas) { i in
                Button { choose(i) } label: { tile(i, aspect) }
                    .buttonStyle(.plain)
                    .help(i.take.words)
                    .accessibilityLabel(i.take.words)
            }
        }
        .disabled(helper.placing != nil)
    }

    private func tile(_ i: Helper.Idea, _ aspect: Double) -> some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay { if let p = helper.pictures[i.id] { Image(decorative: p, scale: 2).resizable().scaledToFill() } else { Tone.clip } }
            .overlay(alignment: .bottomLeading) {
                Image(systemName: i.take.symbol)
                    .font(.caption2.bold()).padding(4).background(.black.opacity(0.6), in: .rect(cornerRadius: 4)).padding(4)
            }
            .overlay { if helper.placing == i.id { ZStack { Color.black.opacity(0.5); ProgressView().controlSize(.small) } } }
            .clipShape(.rect(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.12)) }
            .contentShape(.rect)
    }
}
