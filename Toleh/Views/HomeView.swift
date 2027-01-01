import SwiftUI
import TolehCore

struct HomeView: View {
    let library: Library
    @State private var isTargeted = false
    @State private var renaming: Library.Entry?
    @State private var name = ""
    @State private var deleting: Library.Entry?

    var body: some View {
        Group {
            if library.entries.isEmpty { empty } else { grid }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tone.stage)
        .overlay { if isTargeted { DropHint(text: "Start a project") } }
        .overlay { if let name = library.opening { Opening(name: name) } }
        .dropDestination(for: URL.self) { urls, _ in library.create(with: urls); return true } isTargeted: { isTargeted = $0 }
        .navigationTitle("Toleh")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("New Project…", systemImage: "plus", action: choose).help("Start with a 360 video (⌘N)") } }
        .alert("Rename Project", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { e in
            TextField("Name", text: $name)
            Button("Rename") { library.rename(e.id, to: name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete “\(deleting?.project.name ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { e in
            Button("Delete", role: .destructive) { library.delete(e.id) }
        } message: { _ in Text("Your footage and the videos you exported stay where they are.") }
    }

    private func choose() { library.create(with: Library.chooseVideos("Choose one or more 360 videos to start with.")) }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "rotate.3d").font(.system(size: 54, weight: .light)).foregroundStyle(Tone.accent)
            Text("Drop your 360 videos here").font(.title2.bold())
            Text("Toleh watches them, picks the good moments, points the camera and cuts a first draft.\nYou keep what you like, swap the rest, and export.").multilineTextAlignment(.center).foregroundStyle(.secondary)
            Text(".insv files straight from your Insta360, or any 360 video (MP4 or MOV).\nDrop a song along with them, and the cuts land on its beat.").font(.callout).multilineTextAlignment(.center).foregroundStyle(.tertiary)
            Button("Choose Videos…", action: choose).buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 6)
        }
        .padding(40)
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 22)], spacing: 24) {
                ForEach(library.entries) { e in
                    Button { library.open(e.id) } label: { Card(library: library, entry: e) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(e.project.name)
                        .contextMenu {
                            Button("Open") { library.open(e.id) }
                            Button("Rename…") { name = e.project.name; renaming = e }
                            Button("Duplicate") { library.duplicate(e.id) }
                            Divider()
                            Button("Delete…", role: .destructive) { deleting = e }
                        }
                }
            }
            .padding(26)
        }
    }
}

private struct Card: View {
    let library: Library
    let entry: Library.Entry
    @State private var cover: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Tone.panel)
                if let cover { Image(nsImage: cover).resizable().aspectRatio(contentMode: .fit).clipShape(.rect(cornerRadius: 5)).padding(10) } else { Image(systemName: "video").font(.largeTitle).foregroundStyle(.tertiary) }
            }
            .frame(height: 170)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.project.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text("\(Clock.text(entry.project.duration)) · \(entry.project.changed.formatted(.relative(presentation: .named)))").font(.callout).foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
        .task(id: entry.cover) { cover = NSImage(contentsOf: library.cover(entry.id)) }
    }
}

private struct Opening: View {
    let name: String

    var body: some View {
        VStack(spacing: 12) { ProgressView(); Text("Opening “\(name)”…") }.padding(26).background(.regularMaterial, in: .rect(cornerRadius: 14))
    }
}
