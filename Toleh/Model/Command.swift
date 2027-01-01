import SwiftUI

/// What the menus and their keys do to the open project.
///
/// The keys are caught by the editor itself (`Keys`), because SwiftUI leaves a menu command switched off until someone
/// has opened the menu once. The menus are there to be found, and for the mouse.
enum Command: CaseIterable {
    case addVideo, music, photo, export, draft, split, duplicate, earlier, later, follow, keyframe, previousKey, nextKey

    var name: LocalizedStringKey {
        switch self {
        case .addVideo: "Add Video…"
        case .music: "Choose a Song…"
        case .photo: "Save Photo…"
        case .export: "Export Video…"
        case .draft: "Make a New Draft"
        case .split: "Split at Playhead"
        case .duplicate: "Duplicate"
        case .earlier: "Move Earlier"
        case .later: "Move Later"
        case .follow: "Follow…"
        case .keyframe: "Add or Remove Keyframe"
        case .previousKey: "Previous Keyframe"
        case .nextKey: "Next Keyframe"
        }
    }

    var key: (KeyEquivalent, EventModifiers) {
        switch self {
        case .addVideo: ("i", .command)
        case .music: ("m", [.command, .shift])
        case .photo: ("p", [.command, .shift])
        case .export: ("e", .command)
        case .draft: ("d", [.command, .shift])
        case .split: ("b", .command)
        case .duplicate: ("d", .command)
        case .earlier: (.leftArrow, [.command, .option])
        case .later: (.rightArrow, [.command, .option])
        case .follow: ("f", [.command, .shift])
        case .keyframe: ("k", .command)
        case .previousKey: (.leftArrow, .command)
        case .nextKey: (.rightArrow, .command)
        }
    }

    init?(_ e: NSEvent) {
        var m: EventModifiers = []
        for (a, b) in [(NSEvent.ModifierFlags.command, EventModifiers.command), (.shift, .shift), (.option, .option), (.control, .control)] where e.modifierFlags.contains(a) { m.insert(b) }
        guard let c = e.charactersIgnoringModifiers?.lowercased(), let found = Self.allCases.first(where: { String($0.key.0.character) == c && $0.key.1 == m }) else { return nil }
        self = found
    }

    @MainActor func run(_ e: Editor) {
        // Without its footage there is nothing to look at while editing.
        guard e.missing.isEmpty || self == .addVideo else { return }
        switch self {
        case .addVideo: Task { await e.add(Library.chooseVideos("Choose 360 videos to add at the end.")) }
        case .music: if let song = Library.chooseSong() { e.add(song: song) }
        case .photo: if e.canFinish { e.savePhoto() }
        case .export: if e.canFinish { e.pause(); e.isExporting = true }
        case .draft: if !e.helper.isBusy { e.helper.isReady ? e.helper.draft(isNew: e.helper.hasDraft) : e.helper.watchAndDraft() }
        case .split: e.split()
        case .duplicate: e.duplicate()
        case .earlier: e.moveClip(-1)
        case .later: e.moveClip(1)
        case .follow: e.beginFollowing()
        case .keyframe: e.toggleKey()
        case .previousKey: e.goToKey(-1)
        case .nextKey: e.goToKey(1)
        }
    }
}
