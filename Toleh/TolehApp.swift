import SwiftUI
import TolehCore

@main struct TolehApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate

    var body: some Scene {
        Window("Toleh", id: "main") {
            RootView(library: delegate.library)
                .frame(minWidth: 940, minHeight: 640)
                .preferredColorScheme(.dark)
                .tint(Tone.accent)
                // Grey, so the colours around the picture don't change how you see it.
                .toolbarBackground(Tone.panel, for: .windowToolbar)
                .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        }
        .defaultSize(width: 1280, height: 840)
        .windowToolbarStyle(.unified)
        .commands { Menus(library: delegate.library) }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    let library = Library()

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) { library.close() }
    /// Files dropped on the icon in the Dock, or opened with Toleh from the Finder.
    func application(_ app: NSApplication, open urls: [URL]) { library.create(with: urls) }
}

struct RootView: View {
    let library: Library

    var body: some View {
        @Bindable var library = library
        Group {
            if let e = library.editor { EditorView(editor: e, library: library).id(e.project.id) } else { HomeView(library: library) }
        }
        .alert(library.problem?.title ?? "", isPresented: Binding { library.problem != nil } set: { if !$0 { library.problem = nil } }, presenting: library.problem) { _ in
            Button("OK") {}
        } message: { Text($0.text) }
    }
}

private struct Menus: Commands {
    let library: Library

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { library.create(with: Library.chooseVideos("Choose one or more 360 videos to start with.")) }.keyboardShortcut("n")
            item(.addVideo)
            item(.music)
        }
        CommandGroup(replacing: .saveItem) {
            Button("All Projects") { library.close() }.keyboardShortcut("0").disabled(library.editor == nil)
        }
        CommandGroup(replacing: .importExport) { item(.photo); item(.export) }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { undo(true) }.keyboardShortcut("z")
            Button("Redo") { undo(false) }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandMenu("Clip") {
            item(.draft)
            Divider()
            item(.split); item(.duplicate); item(.earlier); item(.later)
            Divider()
            item(.follow); item(.keyframe); item(.previousKey); item(.nextKey)
        }
        CommandGroup(replacing: .help) {}
    }

    private func item(_ c: Command) -> some View {
        Button(c.name) { if let e = library.editor { c.run(e) } }
            .keyboardShortcut(c.key.0, modifiers: c.key.1)
            .disabled(library.editor == nil)
    }

    /// While you type, undo is about the typing.
    private func undo(_ back: Bool) {
        if let text = NSApp.keyWindow?.firstResponder as? NSText, let u = text.undoManager, back ? u.canUndo : u.canRedo { return back ? u.undo() : u.redo() }
        guard let u = library.editor?.undo else { return }
        back ? u.undo() : u.redo()
    }
}
