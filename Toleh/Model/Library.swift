import AppKit
import Observation
import TolehCore
import TolehMedia
import UniformTypeIdentifiers

/// Something went wrong, in words for the person using the app.
struct Problem: Identifiable, Equatable {
    var id = UUID()
    var title: String
    var text: String

    init(_ title: String, _ text: String = "") { (self.title, self.text) = (title, text) }

    init(_ error: Error) {
        let e = error as NSError
        title = (error as? LocalizedError)?.errorDescription ?? e.localizedDescription
        text = (error as? LocalizedError)?.recoverySuggestion ?? e.localizedRecoverySuggestion ?? ""
    }
}

/// The projects on this Mac. Each is a small file that points at its footage; the footage itself is never copied.
@MainActor @Observable final class Library {
    struct Entry: Identifiable, Equatable {
        var project: Project
        /// Changes with the picture, so the grid knows to load it again.
        var cover: Date?
        var id: UUID { project.id }
    }

    private(set) var entries: [Entry] = []
    private(set) var editor: Editor?
    /// The name of the file being opened, while that takes a moment.
    private(set) var opening: String?
    var problem: Problem?

    let folder = URL.applicationSupportDirectory.appending(path: "Projects", directoryHint: .isDirectory)

    static let insv = UTType(filenameExtension: "insv", conformingTo: .movie) ?? .movie
    static let kinds: [UTType] = [insv, .mpeg4Movie, .quickTimeMovie, .movie]

    init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        refresh()
    }

    private func file(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).json") }
    func cover(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).jpg") }

    func refresh() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        entries = files.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Project.self, from: data) else { return nil }
            return Entry(project: p, cover: try? cover(p.id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        }.sorted { $0.project.changed > $1.project.changed }
    }

    func save(_ project: Project) {
        do { try JSONEncoder().encode(project).write(to: file(project.id), options: .atomic) } catch { problem = Problem("“\(project.name)” couldn’t be saved.", error.localizedDescription) }
    }

    // MARK: Opening and closing

    /// Starts a project with these videos.
    func create(with urls: [URL]) {
        guard opening == nil else { return }
        let song = urls.first(where: Self.isSong), urls = videos(in: urls.filter { !Self.isSong($0) })
        guard !urls.isEmpty else {
            if let song, problem == nil { problem = Problem("“\(song.lastPathComponent)” is a song.", "Start with a 360 video, then drop the song on it.") }
            return
        }
        close()
        opening = urls[0].lastPathComponent
        Task {
            defer { opening = nil }
            let e = Editor(Project(name: "", shape: .wide), library: self)
            await e.add(urls)
            // Every video was turned away; the editor has already said why.
            guard let first = e.project.footage.first, !e.project.clips.isEmpty else { return e.close() }
            e.edit("Name") { $0.name = (first.name as NSString).deletingPathExtension }
            e.goToStart()
            e.forgetUndo()
            save(e.project)
            editor = e
            if let song { e.add(song: song) }
            e.helper.begin()
        }
    }

    func open(_ id: UUID) {
        guard opening == nil, let entry = entries.first(where: { $0.id == id }) else { return }
        close()
        opening = entry.project.name
        Task {
            defer { opening = nil }
            let e = Editor(entry.project, library: self)
            await e.openFootage()
            editor = e
            e.helper.remember()
        }
    }

    func close() {
        editor?.close()
        editor = nil
        refresh()
    }

    // MARK: Looking after projects

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let editor, editor.project.id == id { return editor.edit("Rename") { $0.name = name } }
        guard var p = entries.first(where: { $0.id == id })?.project else { return }
        p.name = name
        save(p)
        refresh()
    }

    func duplicate(_ id: UUID) {
        guard var p = entries.first(where: { $0.id == id })?.project else { return }
        (p.id, p.name, p.changed) = (UUID(), "\(p.name) copy", Date())
        save(p)
        try? FileManager.default.copyItem(at: cover(id), to: cover(p.id))
        refresh()
    }

    func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: cover(id))
        refresh()
    }

    // MARK: Choosing files

    /// These files, with folders replaced by the videos in them: Insta360 puts every recording in a folder of its own,
    /// next to a small copy (.lrv) that is only good for a preview. Says so when nothing is left.
    func videos(in urls: [URL]) -> [URL] {
        var found: [URL] = []
        for url in urls {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { found.append(url); continue }
            _ = url.startAccessingSecurityScopedResource()
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                problem = Problem("Toleh can’t look into “\(url.lastPathComponent)”.", "Drop the folder again, or drop the video inside it.")
                continue
            }
            let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])?.compactMap { $0 as? URL } ?? []
            let videos = inside.filter { ["insv", "mp4", "mov", "m4v"].contains($0.pathExtension.lowercased()) }
            if videos.isEmpty { problem = Problem("There’s no video in “\(url.lastPathComponent)”.", "Choose a file straight from the camera (.insv) or a 360 video exported as MP4.") }
            found += videos.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return found
    }

    static func isSong(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .audio) == true }

    static func chooseSong(_ prompt: String = "Choose a song to play under the video.") -> URL? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.audio]
        p.message = prompt
        return p.runModal() == .OK ? p.url : nil
    }

    static func chooseVideos(_ prompt: String, many: Bool = true) -> [URL] {
        let p = NSOpenPanel()
        p.allowedContentTypes = kinds
        p.allowsMultipleSelection = many
        p.message = prompt
        return p.runModal() == .OK ? p.urls : []
    }
}
