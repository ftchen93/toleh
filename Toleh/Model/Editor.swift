import AppKit
import Observation
import TolehCore
import TolehMedia

/// The project that is open: what's in it, where the playhead is, and everything you can do to it.
@MainActor @Observable final class Editor {
    enum Selection: Equatable { case clip(Clip.ID), key(Key.ID) }
    enum Following: Equatable { case no, looking, choosing([Sight]), running(Double) }
    /// An edge of a clip that is being pulled at, and how things were before.
    struct Trimming: Equatable {
        let clip: Clip.ID, index: Int, isStart: Bool, was: Project
        var before: Clip { was.clips[index] }
        var length: Double { was.duration }
    }
    /// A song that is being listened to, and how much of it is done.
    struct Listening: Equatable { let id = UUID(); var name: String, part = 0.0 }

    private(set) var project: Project
    private(set) var sources: [Footage.ID: Source] = [:]
    /// Every song opened so far: undoing can bring one back.
    private(set) var tunes: [Song.ID: Tune] = [:]
    /// The song under the video, if its file is there.
    var tune: Tune? { project.music.flatMap { tunes[$0.song.id] } }
    var isSongMissing: Bool { project.music != nil && tune == nil }
    private(set) var listening: Listening?
    /// Footage whose file isn't where it was. What no clip uses isn't missed.
    var missing: [Footage] { project.footage.filter { f in sources[f.id] == nil && project.clips.contains { $0.footage == f.id } } }
    /// What you still have a hand on may have gone when a draft arrives. That can't be selected any more.
    var selection: Selection? {
        didSet { if !isThere(selection) { selection = nil; selectHere() } }
    }

    /// Seconds into the finished video.
    private(set) var time = 0.0
    /// The same, but no more than ten times a second while playing, for everything that needn't follow every frame.
    private(set) var moment = 0.0
    private(set) var isPlaying = false
    /// Goes up with every new frame to show.
    private(set) var version = 0

    private(set) var trimming: Trimming?
    /// The clip whose edge is being pulled at, as it is now.
    var trimmed: Clip? { trimming.flatMap { t in project.clips.first { $0.id == t.clip } } }
    /// Whether looking elsewhere changes one moment or the whole camera move.
    var changesWholeClip = false
    private(set) var following = Following.no
    /// A short remark under the picture. It goes away by itself.
    private(set) var note: String?
    var isExporting = false
    /// All the footage is here.
    var canFinish: Bool { missing.isEmpty && !project.clips.isEmpty }
    var problem: Problem? { get { library.problem } set { library.problem = newValue } }

    @ObservationIgnored let player = Player()
    @ObservationIgnored let thumbs = Thumbs()
    @ObservationIgnored let undo = UndoManager()
    /// Watches the footage and makes drafts of it.
    @ObservationIgnored private(set) lazy var helper = Helper(self)
    /// Called when there may be something new to draw.
    @ObservationIgnored var wake: [ObjectIdentifier: () -> Void] = [:]
    @ObservationIgnored private unowned let library: Library
    @ObservationIgnored private var reached: [URL] = []
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var hearing: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var noting: Task<Void, Never>?
    @ObservationIgnored private var lastGroup: (name: String, at: Date)?

    init(_ project: Project, library: Library) {
        (self.project, self.library) = (project, library)
        undo.groupsByEvent = false
        selection = project.clips.first.map { .clip($0.id) }
        player.stopped = { [weak self] error in
            self?.isPlaying = false
            if let error { self?.problem = Problem("Playback stopped.", error.localizedDescription) }
        }
    }

    // MARK: Footage

    func openFootage() async {
        for f in project.footage where sources[f.id] == nil {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: f.bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale), let s = await reach(url) else { continue }
            sources[f.id] = s
            if stale, let b = try? url.bookmarkData(options: .withSecurityScope), let i = project.footage.firstIndex(where: { $0.id == f.id }) { project.footage[i].bookmark = b }
        }
        await openSong()
        reload()
    }

    private func openSong() async {
        if let song = project.music?.song, song.own != nil { _ = await isReady(song); return }
        var stale = false
        guard isSongMissing, let song = project.music?.song, let url = try? URL(resolvingBookmarkData: song.bookmark, options: .withSecurityScope, bookmarkDataIsStale: &stale) else { return }
        let allowed = url.startAccessingSecurityScopedResource()
        guard let t = try? await Tune.open(url), t.belongs(to: song) else {
            if allowed { url.stopAccessingSecurityScopedResource() }
            return
        }
        if allowed { reached.append(url) }
        tunes[song.id] = t
        if stale, let b = try? url.bookmarkData(options: .withSecurityScope) { project.music?.song.bookmark = b }
    }

    /// Opens one of the songs that come with Toleh, if it isn't open yet.
    func isReady(_ song: Song) async -> Bool {
        if tunes[song.id] == nil, let url = Shelf.url(song), let t = try? await Tune.open(url), t.belongs(to: song) { tunes[song.id] = t }
        return tunes[song.id] != nil
    }

    /// Opens a file for as long as this project is open. The system only lets the app at files you chose yourself.
    private func reach(_ url: URL) async -> Source? {
        let allowed = url.startAccessingSecurityScopedResource()
        var found = try? await Source.open(url)
        if found == nil, FileManager.default.isReadableFile(atPath: url.path) {
            // On a card that was pulled out and is back again, the system can still be busy letting go of the file it lost.
            try? await Task.sleep(for: .seconds(0.6))
            found = try? await Source.open(url)
        }
        guard let s = found else {
            if allowed { url.stopAccessingSecurityScopedResource() }
            return nil
        }
        if allowed { reached.append(url) }
        return s
    }

    /// Puts videos at the end.
    func add(_ urls: [URL]) async {
        let had = Set(project.clips.map(\.id))
        defer { measure("Add Video") { !had.contains($0.id) } }
        if let song = urls.first(where: Library.isSong) { add(song: song) }
        let videos = await Self.inTimeOrder(library.videos(in: urls.filter { !Library.isSong($0) }))
        guard !videos.isEmpty else { return }
        for url in videos {
            // A file that is in the project already is only used once more.
            if let (id, _) = sources.first(where: { $0.value.url.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }), let f = project.footage.first(where: { $0.id == id }) {
                append(f)
                continue
            }
            let allowed = url.startAccessingSecurityScopedResource()
            do {
                let s = try await Source.open(url), f = s.footage(bookmark: try url.bookmarkData(options: .withSecurityScope))
                sources[f.id] = s
                if allowed { reached.append(url) }
                append(f)
            } catch {
                if allowed { url.stopAccessingSecurityScopedResource() }
                problem = Problem(error)
            }
        }
        helper.footageChanged()
    }

    /// In the order they were filmed. The one they were clicked in, or came out of a folder in, means nothing.
    private static func inTimeOrder(_ urls: [URL]) async -> [URL] {
        guard urls.count > 1 else { return urls }
        var filmed: [URL: Date] = [:]
        for url in urls {
            let allowed = url.startAccessingSecurityScopedResource()
            filmed[url] = await Source.filmed(url)
            if allowed { url.stopAccessingSecurityScopedResource() }
        }
        return urls.inTimeOrder({ filmed[$0] }) { $0.lastPathComponent }
    }

    private func append(_ f: Footage) {
        var id: Clip.ID?
        edit("Add Video", group: "Add Video") { id = $0.add(f) }
        if let id, project.clips.count > 1 {
            selection = .clip(id)
            seek(to: project.begins(project.clips.count - 1))
        } else {
            selection = id.map { .clip($0) }
        }
    }

    /// Points a project at its footage again after the file was moved.
    func locate(_ f: Footage) {
        guard let url = Library.chooseVideos("Where is “\(f.name)” now?", many: false).first else { return }
        Task {
            guard let s = await reach(url) else { problem = Problem(SourceError.notVideo(url.lastPathComponent)); return }
            guard abs(s.duration - f.duration) < 0.5 else { problem = Problem("That’s a different video.", "“\(f.name)” is \(Clock.text(f.duration)) long, this one \(Clock.text(s.duration))."); return }
            guard let b = try? url.bookmarkData(options: .withSecurityScope), let i = project.footage.firstIndex(where: { $0.id == f.id }) else { return }
            sources[f.id] = s
            project.footage[i].bookmark = b
            project.footage[i].name = url.lastPathComponent
            save()
            reload()
        }
    }

    /// The disk the footage is on, if it's one that can be unplugged.
    func disk(of f: Footage) -> String? {
        guard let url = sources[f.id]?.url, let v = try? url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeLocalizedNameKey]) else { return nil }
        return v.volumeIsRemovable == true || v.volumeIsEjectable == true || v.volumeIsInternal == false ? v.volumeLocalizedName : nil
    }

    func close() {
        letGo()
        helper.stop()
        cancelFollowing()
        stopListening()
        measuring?.cancel()
        noting?.cancel()
        player.pause()
        isPlaying = false
        saving?.cancel()
        if !project.clips.isEmpty {
            makeCover()
            library.save(project)
        }
        wake = [:]
        // SwiftUI can hold on to a closed project until the next one is opened. Its videos must not stay open as well, or
        // the disk they are on couldn't be ejected.
        try? player.load(Project(name: ""), [:])
        thumbs.forget()
        (sources, tunes) = ([:], [:])
        reached.forEach { $0.stopAccessingSecurityScopedResource() }
        reached = []
    }

    private func makeCover() {
        guard let (shot, _) = player.shot, let now = scene else { return }
        let s = project.shape.size(short: 360), look = Look(.flat(now.aim, aspect: project.shape.aspect), steady: now.steady, finish: now.finish)
        if let i = Painter.shared.image(shot, look, width: s.width, height: s.height), let d = Photo.jpeg(i, quality: 0.8) { try? d.write(to: library.cover(project.id)) }
    }

    // MARK: Changing things

    /// Every change goes through here, so every change can be undone.
    /// - Parameter group: changes with the same group that follow each other quickly are undone together, like one drag.
    func edit(_ name: String, group: String? = nil, _ change: (inout Project) -> Void) {
        var new = project
        change(&new)
        // Every cut stays on the beat, whatever you do to it. While you pull at one, the others wait until you let go. A clip
        // that goes away meanwhile isn't pulled at any longer.
        let isPulling = trimming.map { new.index(of: $0.clip) != nil } ?? false
        new.settle(after: project, inTime: !isPulling, by: helper.expert)
        guard new != project else { return }
        // However long you rest while pulling at an edge, it is one step.
        let joins = lastGroup.map { $0.name == group && (isPulling || Date().timeIntervalSince($0.at) < 1.2) } ?? false
        if !joins { remember(name) }
        lastGroup = group.map { ($0, Date()) }
        apply(new)
    }

    /// The next change starts a new step to undo.
    func endGroup() { lastGroup = nil }

    /// The project as it is kept, on disk and for ⌘Z. While you pull at an edge, the clips after it move along with it, and
    /// wait for you to let go before they find their beats again. Here they have found them.
    private var settled: Project {
        guard let t = trimming, !project.isCut(like: t.was) else { return project }
        var p = project
        p.keepTime()
        p.fly(after: project)
        return p
    }

    private func remember(_ name: String) {
        let old = settled
        // A step of its own for every change. Left to itself, the undo manager puts everything into one step until the next
        // event has come and gone. But a draft arrives without any, and ⌘Z would take it away together with what you did next.
        let isNew = !undo.isUndoing && !undo.isRedoing
        if isNew { undo.beginUndoGrouping() }
        undo.registerUndo(withTarget: self) { e in
            MainActor.assumeIsolated {
                e.remember(name)
                e.lastGroup = nil
                e.apply(old)
            }
        }
        undo.setActionName(name)
        if isNew { undo.endUndoGrouping() }
    }

    func forgetUndo() { undo.removeAllActions() }

    private func apply(_ new: Project) {
        let old = project
        project = new
        project.changed = Date()
        // Where the files are, and who can be heard in them, is nothing you did. So undoing doesn't change that.
        for i in project.footage.indices {
            if let f = old.footage.first(where: { $0.id == project.footage[i].id }) { (project.footage[i].name, project.footage[i].bookmark, project.footage[i].voices) = (f.name, f.bookmark, f.voices) }
        }
        if let s = old.music?.song, s.id == project.music?.song.id { project.music?.song.bookmark = s.bookmark }
        if !isThere(selection) { selection = nil }
        save()
        // The clip whose edge is being pulled can go in the middle of that, as with ⌫. Then nobody says the drag is over.
        if let t = trimming, project.index(of: t.clip) == nil { trimming = nil }
        if trimming == nil { reload() }
        // Clips may have come or gone in front of the playhead. A keyframe stays selected: it can be right where the next clip starts.
        if case .key = selection {} else { selectHere() }
        wakeUp()
    }

    /// Gives the player what it needs to know. That is nothing at all for most changes.
    private func reload(at: Double? = nil) {
        guard missing.isEmpty else { return }
        do { try player.load(project, sources, with: tune, at: at ?? (time > project.duration ? project.duration : nil)) } catch { problem = Problem("This can’t be played.", error.localizedDescription) }
        time = player.time
        moment = time
        wakeUp()
    }

    private func save() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { library.save(settled) }
        }
    }

    private func wakeUp() { wake.values.forEach { $0() } }

    func say(_ text: String) {
        note = text
        noting?.cancel()
        noting = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { note = nil }
        }
    }

    // MARK: Time

    /// For every refresh of the screen: picks up what the player has for us.
    func tick() {
        if player.refresh() { version += 1 }
        if isPlaying {
            time = player.time
            if abs(time - moment) > 0.1 {
                moment = time
                selectHere()
            }
        }
    }
    /// Nothing will change by itself.
    var isIdle: Bool { !isPlaying && !player.isBusy }

    func play() {
        guard missing.isEmpty, !project.clips.isEmpty else { return }
        cancelFollowing()
        player.play()
        isPlaying = true
        wakeUp()
    }

    func pause() {
        guard isPlaying else { return }
        player.pause()
        isPlaying = false
        time = player.time
        moment = time
        selectHere()
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func seek(to t: Double, exact: Bool = true) {
        if following != .no { cancelFollowing() }
        time = t.clamped(0...max(0, project.duration - 0.001))
        moment = time
        selectHere()
        player.seek(to: time, exact: exact)
        wakeUp()
    }

    private func isThere(_ s: Selection?) -> Bool {
        switch s {
        case .clip(let id): project.index(of: id) != nil
        case .key(let id): project.clips.contains { $0.keys.contains { $0.id == id } }
        case nil: true
        }
    }

    /// What is selected goes along with the playhead. Otherwise ⌫ would take out something else than what you are looking at.
    private func selectHere() {
        guard trimming == nil, let c = clip else { return }
        if case .key(let id) = selection, c.keys.contains(where: { $0.id == id }) { return }
        if selection != .clip(c.id) { selection = .clip(c.id) }
    }

    func step(_ frames: Int) {
        pause()
        let rate = Exporter.frameRate(project, sources), k = (time * rate).rounded() + Double(frames)
        seek(to: k / rate)
    }

    // MARK: Where the playhead is

    func clip(at t: Double) -> Clip? { project.place(at: t).map { project.clips[$0.index] } }
    /// The clip under the playhead: the one the controls change.
    var clip: Clip? { clip(at: moment) }
    var footageTime: Double { project.place(at: time)?.footageTime ?? 0 }
    func footage(of c: Clip) -> Footage? { project.footage(of: c) }
    /// How near a keyframe counts as being on it.
    private func reach(_ c: Clip) -> Double { (footage(of: c)?.frame ?? 1 / 30) * 0.6 }

    /// The view the controls show.
    var aim: Aim { project.place(at: moment).map { project.clips[$0.index].path.aim(at: $0.footageTime) } ?? .start }
    /// What a frame is drawn with.
    struct Scene: Equatable { var aim: Aim, sweep: Sweep?, steady: Steady, finish: Finish }

    /// For the frame that is on screen, which may be a little behind the playhead. While the video plays, the view swings
    /// from clip to clip. When it stands still it is the clip's own, as that is the one you change.
    var scene: Scene? {
        guard let (shot, id) = player.shot, let i = project.index(of: id) ?? project.place(at: time)?.index else { return nil }
        let c = project.clips[i], t = shot.time
        guard isPlaying else { return Scene(aim: c.path.aim(at: t), sweep: nil, steady: c.steady, finish: Finish(c.light, project.mood)) }
        let s = Showing(project, i)
        return Scene(aim: s.aim(at: t), sweep: s.sweep(at: t, frame: 1 / Exporter.frameRate(project, sources)), steady: c.steady, finish: Finish(s.light(at: t), project.mood, flash: s.flash(at: t)))
    }
    var keyHere: Key? {
        guard let p = project.place(at: moment) else { return nil }
        return project.clips[p.index].key(near: p.footageTime, within: reach(project.clips[p.index]))
    }

    // MARK: Looking around

    /// Points the view somewhere else, now or for the whole clip.
    func look(_ new: Aim, _ name: String = "Look Around", group: String? = "aim") {
        guard let (i, t) = project.place(at: time) else { return }
        let c = project.clips[i], reach = reach(c), old = c.path.aim(at: t)
        // Every step of a drag starts from how it was before. What goes along with it comes back with it as well.
        let was = held.flatMap { $0.clip.id == c.id && $0.time == t && group != nil && lastGroup?.name == group && Date().timeIntervalSince(lastGroup!.at) < 1.2 ? $0.clip : nil } ?? c
        held = (was, t)
        edit(name, group: group) {
            if changesWholeClip { $0.clips[i].shift(from: old, to: new) } else { $0.clips[i].setAim(new, at: t, reach: reach, since: was) }
        }
    }
    /// The clip whose view you are dragging, as it was before, and the moment in its footage.
    @ObservationIgnored private var held: (clip: Clip, time: Double)?

    /// Keyframes belong to a moment, so moving pictures have to stop before one is changed.
    func holdStill() { if let c = clip, !c.keys.isEmpty, !changesWholeClip { pause() } }

    func zoom(by factor: Double) {
        holdStill()
        var a = aimNow
        a.fov = (a.fov * factor).clamped(Aim.fovRange)
        look(a, "Zoom", group: "zoom")
    }

    func turn(yaw: Double = 0, pitch: Double = 0, lean: Double = 0) {
        holdStill()
        var a = aimNow
        (a.yaw, a.pitch, a.lean) = (a.yaw + yaw, (a.pitch + pitch).clamped(-90...90), (a.lean + lean).clamped(-180...180))
        look(a)
    }

    /// Exactly at the playhead, not at the last tenth of a second.
    var aimNow: Aim { project.place(at: time).map { project.clips[$0.index].path.aim(at: $0.footageTime) } ?? .start }

    // MARK: Keyframes

    func toggleKey() {
        pause()
        guard let (i, t) = project.place(at: time) else { return }
        let r = reach(project.clips[i])
        if let k = project.clips[i].key(near: t, within: r) { return edit("Remove Keyframe") { $0.clips[i].removeKey(k.id) } }
        var made: Key?
        edit("Add Keyframe") { made = $0.clips[i].addKey(at: t, reach: r) }
        selection = made.map { .key($0.id) }
    }

    /// Goes to the next keyframe, or the last one before here, in any clip.
    func goToKey(_ step: Int) {
        let all = project.clips.indices.flatMap { i in project.clips[i].shownKeys.map { (project.time(of: $0.time, in: i), $0.id) } }
        guard let k = step > 0 ? all.first(where: { $0.0 > time + 0.01 }) : all.last(where: { $0.0 < time - 0.01 }) else { return NSSound.beep() }
        pause()
        seek(to: k.0)
        selection = .key(k.1)
    }

    /// The keyframe whose move the playhead is in the middle of, or about to start.
    var moveHere: Key? {
        guard let c = clip, let t = project.place(at: moment)?.footageTime, let k = c.keys.last(where: { $0.time <= t + reach(c) }), k.id != c.keys.last?.id else { return nil }
        return k
    }

    func change(_ id: Key.ID, _ name: String, _ change: (inout Clip) -> Void) {
        guard let i = project.clips.firstIndex(where: { $0.keys.contains { $0.id == id } }) else { return }
        edit(name) { change(&$0.clips[i]) }
    }

    func clearKeys() {
        guard let (i, _) = project.place(at: time) else { return }
        let a = aimNow
        edit("Remove Keyframes") { $0.clips[i].clearKeys(keeping: a) }
    }

    // MARK: Clips

    func split() {
        pause()
        var made: Clip.ID?
        edit("Split") { made = $0.split(at: time) }
        if let made { selection = .clip(made) } else { NSSound.beep() }
    }

    /// Cuts away everything in this clip before the playhead, or after it.
    func trimHere(start: Bool) {
        pause()
        guard let (i, t) = project.place(at: time) else { return }
        let id = project.clips[i].id
        edit(start ? "Trim Start" : "Trim End") { if start { $0.trim(id, start: t) } else { $0.trim(id, end: t) } }
        seek(to: start ? project.begins(i) : lastMoment(of: i))
    }

    func deleteSelection() {
        pause()
        switch selection {
        case .key(let id): change(id, "Remove Keyframe") { $0.removeKey(id) }
        case .clip(let id):
            guard project.clips.count > 1 else { return say("A project needs at least one clip.") }
            let i = project.index(of: id) ?? 0
            edit("Delete Clip") { $0.delete(id) }
            let next = min(i, project.clips.count - 1)
            selection = .clip(project.clips[next].id)
            seek(to: project.begins(next))
        case nil: NSSound.beep()
        }
    }

    /// For footage that is gone for good.
    func removeClips(of f: Footage) {
        edit("Remove Video") { $0.remove(footage: f.id) }
        selection = project.clips.first.map { .clip($0.id) }
        seek(to: 0)
    }

    /// Puts a clip in front of the one now at `index`; the clip count puts it last.
    func move(_ id: Clip.ID, before index: Int) {
        pause()
        edit("Move Clip") { $0.move(id, before: index) }
        guard let i = project.index(of: id) else { return }
        seek(to: project.begins(i))
        selection = .clip(id)
    }

    /// Puts the clip under the playhead one place further to the front, or to the back.
    func moveClip(_ step: Int) {
        guard let id = clip?.id, canMoveClip(step), let i = project.index(of: id) else { return NSSound.beep() }
        move(id, before: step > 0 ? i + 2 : i - 1)
    }
    func canMoveClip(_ step: Int) -> Bool { clip.flatMap { project.index(of: $0.id) }.map { project.clips.indices.contains($0 + step) } ?? false }

    /// Puts the videos in this order, and their shots along with them.
    func arrange(_ order: [Footage.ID]) {
        guard order != project.footage.map(\.id) else { return }
        pause()
        let id = clip?.id
        edit("Reorder Videos") { $0.arrange(order) }
        guard let id, let i = project.index(of: id) else { return }
        seek(to: project.begins(i))
        selection = .clip(id)
    }

    /// The videos in the order they were filmed.
    var byTime: [Footage.ID] { project.footage.inTimeOrder({ sources[$0.id]?.filmed }) { $0.name }.map(\.id) }

    func duplicate() {
        pause()
        guard let id = clip?.id else { return }
        let t = footageTime
        var made: Clip.ID?
        edit("Duplicate Clip") { made = $0.duplicate(id) }
        // On to the same frame in the copy, as that is the one you want to change now. To be on the beat, it may start a little
        // earlier or later than the first one.
        if let made, let j = project.index(of: made) { seek(to: project.time(of: t.clamped(project.clips[j].start...project.clips[j].end), in: j)) }
    }

    func changeClip(_ name: String, group: String? = nil, _ change: (inout Clip) -> Void) {
        guard let i = project.place(at: time)?.index else { return }
        // A different speed moves everything after it. Stay on the same frame.
        let t = footageTime
        edit(name, group: group) { change(&$0.clips[i]) }
        let now = project.time(of: t.clamped(project.clips[i].start...project.clips[i].end), in: i)
        if abs(now - time) > 0.001 { seek(to: now) }
    }

    func setSteady(_ new: Steady) {
        guard let c = clip, let s = sources[c.footage] else { return }
        // Directions are measured from something else now. Turn them along, so the view stays on what it was on.
        let t = footageTime
        changeClip("Steadying") {
            $0.turnAims(at: t) { s.turned($0, at: $1, from: c.steady, to: new) }
            $0.steady = new
        }
    }

    /// Puts a whole new set of clips in place of the old ones.
    /// - Parameter first: what is done to the project before that, in the same step.
    /// - Returns: whether there was anything in it that still belongs here.
    func use(_ clips: [Clip], for wishes: Wishes, after first: (inout Project) -> Void) -> Bool {
        guard clips.contains(where: { footage(of: $0) != nil }) else { return false }
        pause()
        cancelFollowing()
        letGo()
        edit("Draft") {
            first(&$0)
            // The first one gets a look. If you took it off again, it stays off.
            if $0.mood == .plain, $0.clips.allSatisfy({ $0.light == Light() }) { $0.mood = .usual }
            $0.use(clips, for: wishes)
        }
        goToStart()
        return true
    }

    func goToStart() {
        selection = project.clips.first.map { .clip($0.id) }
        seek(to: 0)
    }

    /// Puts a clip in where it belongs in time, and goes there.
    func insert(_ c: Clip, _ name: String, insteadOf old: Clip.ID? = nil) {
        pause()
        edit(name) {
            $0.insert(c)
            if let old { $0.delete(old) }
        }
        guard let i = project.index(of: c.id) else { return }
        selection = .clip(c.id)
        seek(to: project.begins(i))
    }

    /// Shows a clip from somewhere else. What you set for its length, speed and volume stays, and how it comes in.
    func reshoot(_ id: Clip.ID, as new: Clip, _ name: String = "Another Angle") {
        guard let i = project.index(of: id) else { return }
        edit(name) {
            let old = $0.clips[i]
            $0.clips[i] = Clip(id: id, footage: old.footage, start: old.start, end: old.end, speed: old.speed, volume: old.volume, steady: new.steady, still: new.still, keys: new.keys, join: old.join, light: new.light, take: new.take)
        }
    }

    // MARK: Light and looks

    /// The look of the whole video.
    func wear(_ m: Mood) {
        let isFirst = project.mood == .plain
        edit("Look", group: "Look") { $0.mood = m }
        if isFirst { measure("Look") { $0.light == Light() } }
    }

    /// Finds out what light these clips need, unless nothing would be done about it.
    /// - Parameter name: the change this is a part of. Undoing that undoes both.
    private func measure(_ name: String, _ isMeant: (Clip) -> Bool) {
        let shape = project.shape, asked = project.clips.filter(isMeant).compactMap { c in sources[c.footage].map { (c, $0) } }
        guard project.mood != .plain, !asked.isEmpty else { return }
        measuring?.cancel()
        measuring = Task {
            var found: [Clip.ID: Light] = [:]
            for (c, s) in asked where !Task.isCancelled { found[c.id] = await apart { try? Meter.light(for: c, from: s, shape) } }
            if Task.isCancelled { return }
            if lastGroup?.name == name { lastGroup?.at = Date() }
            edit(name, group: name) { for i in $0.clips.indices { if let l = found[$0.clips[i].id], $0.clips[i].light == Light() { $0.clips[i].light = l } } }
        }
    }

    /// Finds out anew what light this clip needs.
    func autoLight() {
        guard let c = clip, let s = sources[c.footage] else { return }
        let shape = project.shape
        Task {
            let found = await apart { try? Meter.light(for: c, from: s, shape) }
            if let found { edit("Automatic Light") { if let i = $0.index(of: c.id) { $0.clips[i].light = found } } }
        }
    }

    /// How a clip comes in after the one before it, or all of them.
    func setJoin(_ j: Join, _ id: Clip.ID? = nil) {
        edit("Transition") { p in for i in p.clips.indices where id == nil || p.clips[i].id == id { p.clips[i].join = j } }
    }

    // MARK: Music

    /// Listens to a song, then puts it under the video, from its best part and with the cuts on its beat.
    func add(song url: URL) {
        stopListening()
        let mine = Listening(name: url.deletingPathExtension().lastPathComponent)
        listening = mine
        hearing = Task {
            let allowed = url.startAccessingSecurityScopedResource()
            var isKept = false
            defer { if allowed, !isKept { url.stopAccessingSecurityScopedResource() } }
            do {
                let t = try await Tune.open(url)
                let song = try await Listener.listen(to: t, bookmark: try url.bookmarkData(options: .withSecurityScope)) { p in
                    // The last word from a song you have just stopped says nothing about the next one.
                    Task { @MainActor [weak self] in if let l = self?.listening, l.id == mine.id { self?.listening?.part = max(l.part, p) } }
                }
                try Task.checkCancellation()
                if allowed { reached.append(url) }
                (isKept, tunes[song.id], listening) = (true, t, nil)
                take(song)
            } catch {
                if Task.isCancelled { return }
                listening = nil
                problem = Problem(error)
            }
        }
    }

    /// Puts one of the songs that come with Toleh under the video, and lets you hear it.
    func add(ours song: Song) {
        stopListening()
        hearing = Task { if await isReady(song), !Task.isCancelled { take(song) } }
    }

    /// What the project was like before somebody tried this song, and before the ones they tried before that. Every song moves
    /// the cuts a little to get them onto its beat. One after the other, they would move them away from the good moments.
    private var tries: [(before: Project, after: Project)] = []

    /// Whether this is how it was then. ⌘Z brings a project back as it was, only with a new date.
    private func isBack(at p: Project) -> Bool {
        var p = p
        p.changed = project.changed
        return p == project
    }

    /// Goes on to the next one of them that is like this one.
    func addAnother() { if let s = project.music.map({ Shelf.song(after: $0.song) }) ?? Shelf.song(for: helper.wishes.feel, 0) { add(ours: s) } }

    /// Until there is no song on its way any more.
    func listened() async { while let hearing { await hearing.value; if self.hearing == hearing { self.hearing = nil } } }

    func stopListening() {
        hearing?.cancel()
        (hearing, listening) = (nil, nil)
    }

    private func take(_ song: Song) {
        if trimming != nil { endTrim() }
        pause()
        let before = tries.last { isBack(at: $0.after) }?.before ?? project
        let long = helper.willDraft ? helper.length(for: helper.wishes) : nil
        edit(project.music == nil ? "Add Music" : "Change Song") { $0 = before; $0.play(song, lasting: long) }
        endGroup()
        tries = tries.suffix(30) + [(before, project)]
        let isDraft = project.clips.count > 1 && !project.isUncut
        if !song.hasBeat {
            say("“\(song.name)” has no clear beat, so the cuts stay where they are.")
        } else if project.music?.isLeading != true {
            say("“\(song.name)” plays under the video now. The cuts stay where they are.")
        } else if helper.willDraft {
            say("The draft will be cut to the beat of “\(song.name)”.")
        } else if !isDraft {
            say("Make Draft cuts the video to the beat of “\(song.name)”.")
        } else {
            say((project.isInTime ? "Every cut is on the beat of “\(song.name)” now." : "The cuts are on the beat of “\(song.name)” now, except where a clip is too short.") + " ⌘Z takes it away again.")
        }
        // Nobody puts a song in without wanting to hear it. One of your own takes a moment, though, and with a draft on its
        // way, everything would start and stop by itself.
        if canFinish, song.own != nil || !helper.willDraft { hear() }
    }

    /// Plays it from the beginning.
    private func hear() {
        goToStart()
        play()
    }

    /// Goes on to the next good part of the song.
    func playAnotherPart() {
        pause()
        edit("Another Part") { $0.playAnotherPart() }
        hear()
    }

    /// Lets the video begin with this moment of the song, or the nearest one that keeps it in step.
    func playSong(from moment: Double) {
        let wasPlaying = isPlaying
        edit("Move Song") { $0.play(from: moment) }
        if wasPlaying { play() }
    }

    func changeMusic(_ name: String, group: String? = nil, _ change: (inout Music) -> Void) {
        edit(name, group: group) { if var m = $0.music { change(&m); $0.music = m } }
    }

    func removeMusic() {
        // Nor does the next draft bring one.
        helper.wishes.music = false
        edit("Remove Music") { $0.music = nil }
    }

    /// Points the project at its song again after the file was moved.
    func locateSong() {
        guard let song = project.music?.song, let url = Library.chooseSong("Where is “\(song.name)” now?") else { return }
        Task {
            let allowed = url.startAccessingSecurityScopedResource()
            guard let t = try? await Tune.open(url), t.belongs(to: song), let b = try? url.bookmarkData(options: .withSecurityScope) else {
                if allowed { url.stopAccessingSecurityScopedResource() }
                // Another one, then. That is fine, too.
                return add(song: url)
            }
            if allowed { reached.append(url) }
            tunes[song.id] = t
            if project.music?.song.id == song.id { project.music?.song.bookmark = b }
            save()
            reload()
        }
    }

    /// Who can be heard in a video, once it has been watched. The song makes room for them.
    func heard(_ voices: [Voice], in id: Footage.ID) {
        guard let i = project.footage.firstIndex(where: { $0.id == id }), project.footage[i].voices != voices else { return }
        project.footage[i].voices = voices
        save()
        if project.music != nil, trimming == nil { reload() }
    }

    // MARK: Trimming by hand

    /// While an edge is being pulled, the player shows that edge, out of all the footage there is.
    func beginTrim(_ id: Clip.ID, isStart: Bool) {
        pause()
        guard missing.isEmpty, let i = project.index(of: id), let f = footage(of: project.clips[i]) else { return }
        let c = project.clips[i]
        trimming = Trimming(clip: id, index: i, isStart: isStart, was: project)
        selection = .clip(id)
        endGroup()
        var whole = Project(name: "")
        whole.footage = [f]
        whole.clips = [c]
        (whole.clips[0].start, whole.clips[0].end, whole.clips[0].speed) = (0, f.duration, 1)
        try? player.load(whole, sources, at: isStart ? c.start : c.end - f.frame)
    }

    /// - Parameter by: how far the edge is from where it was, in seconds of the finished video.
    func trim(by: Double) {
        guard let t = trimming else { return }
        let by = by * t.before.speed
        edit("Trim", group: "trim") {
            if t.isStart { $0.trim(t.clip, start: t.before.start + by) } else { $0.trim(t.clip, end: t.before.end + by) }
            $0.endOnBeat(t.clip, byStart: t.isStart)
        }
        guard let c = project.clips.first(where: { $0.id == t.clip }), let f = footage(of: c) else { return }
        player.seek(to: t.isStart ? c.start : c.end - f.frame, exact: false)
        wakeUp()
    }

    func endTrim() {
        guard let t = trimming else { return }
        letGo()
        guard let i = project.index(of: t.clip) else { return reload() }
        reload(at: t.isStart ? project.begins(i) : lastMoment(of: i))
    }

    /// Nobody pulls at an edge any more. What the other clips do now is part of the last thing you did, not a step of its own.
    private func letGo() {
        guard trimming != nil else { return }
        let new = settled
        trimming = nil
        endGroup()
        if new != project { apply(new) }
    }

    /// The last frame of a clip, in the finished video.
    private func lastMoment(of i: Int) -> Double { project.begins(i) + max(0, project.clips[i].length - 0.5 * (footage(of: project.clips[i])?.frame ?? 1 / 30) / project.clips[i].speed) }

    // MARK: Following

    /// Step one: show who there is to follow.
    func beginFollowing() {
        pause()
        guard let (shot, _) = player.shot, let steady = clip?.steady, let a = scene?.aim else { return }
        following = .looking
        let aspect = project.shape.aspect
        job = Task {
            let found = await apart { (try? Spotter.people(in: shot, a, aspect: aspect, steady: steady)) ?? [] }
            if !Task.isCancelled { following = .choosing(found) }
        }
    }

    /// Step two, when you clicked a place without a box around it: follow whatever is there.
    func followThing(at d: Vec3) {
        let size = (aimNow.fov * 0.16).clamped(6...26)
        follow(Sight(spot: Spot(d), width: size, height: size, isPerson: false))
    }

    func follow(_ target: Sight) {
        guard let (i, t) = project.place(at: time), let source = sources[project.clips[i].footage] else { return cancelFollowing() }
        let c = project.clips[i], a = aimNow
        following = .running(0)
        job = Task {
            do {
                let (seen, lost) = try await Spotter.follow(target, in: source, from: t, to: c.end, steady: c.steady) { p, _ in
                    Task { @MainActor [weak self] in if case .running = self?.following { self?.following = .running(p) } }
                }
                following = .no
                guard let j = project.index(of: c.id) else { return }
                let keys = Follow.keys(from: seen, aim: a)
                edit("Follow") { $0.clips[j].replaceKeys(with: keys) }
                if let lost, lost < c.end - 0.3 {
                    seek(to: project.time(of: lost, in: j))
                    say("Lost sight at \(Clock.text(time)). Choose Follow again to carry on from here.")
                } else {
                    say("Followed to the end of the clip.")
                }
            } catch is CancellationError {
            } catch {
                following = .no
                problem = Problem("Following didn’t work.", error.localizedDescription)
            }
        }
    }

    func cancelFollowing() {
        job?.cancel()
        job = nil
        following = .no
    }

    // MARK: Photo

    /// The picture on screen, with all the detail the footage has.
    func photo() async -> Data? {
        guard let (i, t) = project.place(at: time), let source = sources[project.clips[i].footage] else { return nil }
        let c = project.clips[i], a = c.path.aim(at: t), shape = project.shape, finish = Finish(c.light, project.mood)
        return await apart { () -> Data? in
            guard let shot = try? source.shot(at: t, deep: true) else { return nil }
            let s = Painter.bestSize(shot, a, shape)
            return Painter.shared.image(shot, Look(.flat(a, aspect: shape.aspect), steady: c.steady, finish: finish), width: s.width, height: s.height, fine: true).flatMap { Photo.jpeg($0, quality: 0.93) }
        }
    }

    /// What to call the finished video. A project starts out with the name of its first video, and that name is taken: one
    /// careless "Replace", and the finished one would be where the footage was.
    var finishedName: String {
        project.footage.contains { ($0.name as NSString).deletingPathExtension.lowercased() == project.name.lowercased() } ? "\(project.name) edit" : project.name
    }

    func savePhoto() {
        pause()
        let p = NSSavePanel()
        p.allowedContentTypes = [.jpeg]
        p.nameFieldStringValue = "\(project.name) \(Clock.file(time)).jpg"
        guard p.runModal() == .OK, let url = p.url else { return }
        Task {
            guard let d = await photo() else { problem = Problem("The photo couldn’t be made."); return }
            do {
                try d.write(to: url, options: .atomic)
                say("Saved “\(url.lastPathComponent)”.")
            } catch { problem = Problem(error) }
        }
    }
}
