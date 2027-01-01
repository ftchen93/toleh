import AppKit
import CryptoKit
import Observation
import TolehCore
import TolehMedia

/// Watches the footage for you and cuts a first draft: which moments, who to look at, from how near. You then keep what
/// you like and swap the rest.
@MainActor @Observable final class Helper {
    enum Work: Equatable { case none, watching(Double), drafting(Double) }

    /// A shot that could be used, with a view to draw a small picture of it.
    struct Idea: Identifiable, Equatable {
        var take: Take
        var time: Double
        var aim: Aim
        var steady: Steady
        var id: UUID { take.id }
    }

    private(set) var work = Work.none
    /// What was noticed, for every video that has been watched.
    private(set) var notes: [Footage.ID: Watched] = [:]
    /// Those it could be about, the most important first.
    private(set) var people: [Person] = []
    private(set) var faces: [Mention: CGImage] = [:]
    /// The animals it could be about, those there are the most of first.
    private(set) var animals: [Animal.Kind] = []
    private(set) var portraits: [Animal.Kind: CGImage] = [:]
    /// Other ways to show the clip under the playhead.
    private(set) var angles: [Idea] = []
    /// Good moments that aren't in the video.
    private(set) var moments: [Idea] = []
    /// The ways the camera could move in it.
    private(set) var flights: [Flight] = []
    private(set) var pictures: [UUID: CGImage] = [:]
    /// The idea that is being put in.
    private(set) var placing: UUID?
    var wishes: Wishes

    @ObservationIgnored private unowned let editor: Editor
    @ObservationIgnored private var cast: Cast?
    @ObservationIgnored private var job: Task<Void, Never>?
    /// Whether the job ends in a draft, if there is one.
    @ObservationIgnored private var makesDraft: () -> Bool = { false }
    @ObservationIgnored private var small: Task<Void, Never>?
    /// Moments that were swapped away. They don't come back by themselves.
    @ObservationIgnored private var unwanted: [(footage: UUID, range: ClosedRange<Double>)] = []
    @ObservationIgnored private var director: (key: Key, value: Director)?
    /// Videos that couldn't be watched.
    private var failed: Set<Footage.ID> = []
    /// The clip that the angles are for.
    private var anglesFor: UUID?

    private struct Key: Equatable { var footage: [UUID], wishes: Wishes, shape: Shape }

    init(_ editor: Editor) {
        self.editor = editor
        wishes = editor.project.wishes ?? Wishes()
    }

    /// Whoever knows this footage by now.
    var expert: Director? { director?.value }

    /// Everything there is has been watched.
    var isReady: Bool { !notes.isEmpty && editor.project.footage.allSatisfy { notes[$0.id] != nil || failed.contains($0.id) || editor.sources[$0.id] == nil } }
    var isBusy: Bool { work != .none }
    /// A draft is on its way.
    var willDraft: Bool { job != nil && makesDraft() }
    var hasDraft: Bool { editor.project.wishes != nil }

    // MARK: Watching

    /// For a new project: watches everything, then makes a draft, unless you have started editing by then.
    func begin() {
        let p = editor.project
        suit()
        /// Looking around meanwhile is no reason to do without, nor is putting the videos in another order. Cutting is.
        func work(_ p: Project) -> [[Double]] { p.clips.map { [$0.start, $0.end, $0.speed, Double($0.keys.count)] }.sorted { $0.lexicographicallyPrecedes($1) } }
        let isUntouched = { [unowned self] in work(editor.project) == work(p) }
        start(isUntouched) { [self] in
            if isUntouched() { await makeDraft(isFirst: true) } else { editor.say("Your footage has been watched. Make Draft cuts it for you.") }
        }
    }

    /// For a project from before: picks up the notes there are. A draft whose notes are gone is watched once more, so that
    /// its shots can still be changed.
    func remember() {
        for f in editor.project.footage { if let s = editor.sources[f.id], let w = Notes.load(s) { note(w, f.id) } }
        if hasDraft || !notes.isEmpty { start {} }
    }

    /// Another video came in.
    func footageChanged() {
        guard !notes.isEmpty || hasDraft else { return }
        start { [self] in editor.say("The new footage has been watched. Make Draft mixes it in.") }
    }

    /// What the button does when nothing has been watched yet.
    func watchAndDraft() {
        failed = []
        if !hasDraft { suit() }
        start({ true }) { [self] in await makeDraft(isFirst: true) }
    }

    /// Asks for what goes with this much footage.
    private func suit() { wishes = Wishes(for: editor.project.footage.reduce(0) { $0 + $1.duration }) }

    private func start(_ makesDraft: @escaping () -> Bool = { false }, then next: @escaping () async -> Void) {
        job?.cancel()
        self.makesDraft = makesDraft
        // Holds on to the editor until it is done, however early the project is closed.
        job = Task { [editor] in
            await watchAll()
            if !Task.isCancelled { await next() }
            if !Task.isCancelled { (work, job) = (.none, nil) }
            withExtendedLifetime(editor) {}
        }
    }

    private func note(_ w: Watched, _ id: Footage.ID) {
        notes[id] = w
        editor.heard(w.heard.moments(), in: id)
    }

    private func watchAll() async {
        let left = editor.project.footage.compactMap { f in notes[f.id] == nil && !failed.contains(f.id) ? editor.sources[f.id].map { (f, $0) } : nil }
        let whole = left.reduce(0.01) { $0 + $1.0.duration }
        var done = 0.0
        if !left.isEmpty { work = .watching(0) }
        for (f, s) in left {
            if let w = Notes.load(s) {
                note(w, f.id)
            } else {
                let before = done
                do {
                    let w = try await Watcher.watch(s) { p, _ in
                        Task { @MainActor [weak self] in if let self, case .watching = work { work = .watching((before + p * f.duration) / whole) } }
                    }
                    if Task.isCancelled { return }
                    note(w, f.id)
                    Task.detached(priority: .utility) { Notes.save(w, s) }
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    failed.insert(f.id)
                    editor.problem = Problem("Toleh couldn’t watch “\(f.name)”.", error.localizedDescription)
                }
            }
            done += f.duration
            work = .watching(done / whole)
        }
        await recast()
    }

    func stop() {
        job?.cancel()
        small?.cancel()
        (job, small, work, placing) = (nil, nil, .none, nil)
    }

    private func films() -> [Film] { editor.project.footage.compactMap { f in notes[f.id].map { Film(f, $0) } } }

    /// Sorts out anew who is who, and gets a picture of each.
    private func recast() async {
        let films = films()
        let c = await Task.detached(priority: .userInitiated) { Cast(films) }.value
        (cast, director) = (c, nil)
        // Someone who was hardly there isn't worth offering.
        people = Array(c.people.filter { $0.weight > 0.12 || $0.mentions.count > 4 }.prefix(8))
        for p in people where faces[p.portrait] == nil && !Task.isCancelled {
            guard let f = films.first(where: { $0.footage.id == p.portrait.footage }), let s = editor.sources[f.footage.id] else { continue }
            let g = f.watched.glances[p.portrait.glance], who = g.people[p.portrait.index], steady: Steady = f.footage.hasMotion ? .turns : .off
            let spot = who.face?.spot ?? Spot(yaw: who.spot.yaw, pitch: who.spot.pitch + who.height * 0.2), size = who.face.map { $0.size * 2.2 } ?? who.height * 0.75
            let aim = Aim(yaw: spot.yaw, pitch: spot.pitch, fov: size.clamped(20...100))
            faces[p.portrait] = await apart {
                (try? s.shot(at: g.time, quick: true)).flatMap { Painter.shared.image($0, Look(.flat(aim, aspect: 1), steady: steady), width: 112, height: 112, fine: true) }
            }
        }
        await meetAnimals(films)
    }

    /// The same for the animals. One picture does for all of a kind.
    private func meetAnimals(_ films: [Film]) async {
        let all = films.flatMap { f in f.watched.herds().map { (footage: f.footage, herd: $0) } }
        func much(_ k: Animal.Kind) -> Double { all.filter { $0.herd.kind == k }.reduce(0) { $0 + $1.herd.sights.reduce(0) { $0 + $1.animal.sure } } }
        animals = Animal.Kind.allCases.filter { much($0) > 0 }.sorted { much($0) > much($1) }
        for k in animals where portraits[k] == nil && !Task.isCancelled {
            let sights = all.filter { $0.herd.kind == k }.flatMap { h in h.herd.sights.map { (footage: h.footage, sight: $0) } }
            // Where they can be seen best: surely there, in good light, and close together.
            guard let best = sights.max(by: { $0.sight.animal.appeal < $1.sight.animal.appeal }), let s = editor.sources[best.footage.id] else { continue }
            let a = best.sight.animal, aim = Aim(yaw: a.spot.yaw, pitch: a.spot.pitch, fov: (max(a.width, a.height) * 1.2).clamped(20...50)), steady: Steady = best.footage.hasMotion ? .turns : .off
            portraits[k] = await apart {
                (try? s.shot(at: best.sight.time, quick: true)).flatMap { Painter.shared.image($0, Look(.flat(aim, aspect: 1), steady: steady), width: 112, height: 112, fine: true) }
            }
        }
    }

    // MARK: Drafts

    private func currentDirector() async -> Director? {
        guard let cast, !notes.isEmpty else { return nil }
        let films = films(), w = wishes, shape = editor.project.shape, key = Key(footage: films.map(\.footage.id), wishes: w, shape: shape)
        if let director, director.key == key { return director.value }
        let d = await Task.detached(priority: .userInitiated) { Director(films, cast, w, shape) }.value
        director = (key, d)
        return d
    }

    /// - Parameter isNew: asks for something else than last time.
    func draft(isNew: Bool = false) {
        if isNew { wishes.round += 1 }
        start({ true }) { [self] in await makeDraft(isFirst: false) }
    }

    private func makeDraft(isFirst: Bool) async {
        work = .drafting(0)
        let asked = wishes
        // A song that is still being listened to decides how long the shots are.
        await editor.listened()
        let was = editor.project
        guard !Task.isCancelled, let d = await currentDirector() else { return }
        let suggest = await suggestion(for: asked)
        var plan = editor.project
        suggest(&plan)
        let music = plan.music, landing = plan.landing, takes = await Task.detached(priority: .userInitiated) { d.draft(to: music, landing: landing) }.value
        guard !takes.isEmpty else { return editor.say("Nothing stood out in this footage. You can still edit it by hand.") }
        do {
            let clips = try await Drafter.clips(takes, by: d, from: editor.sources) { p in
                Task { @MainActor [weak self] in if let self, case .drafting = work { work = .drafting(p) } }
            }
            // A song chosen meanwhile may still be on its way.
            await editor.listened()
            if Task.isCancelled || clips.isEmpty { return }
            // With the videos in another order by now, or another song under them, this isn't the draft it should be.
            let now = editor.project
            guard now.footage.map(\.id) == was.footage.map(\.id), now.music?.song == was.music?.song else { return await makeDraft(isFirst: isFirst) }
            unwanted = []
            guard editor.use(clips, for: asked, after: suggest) else { return }
            let length = editor.project.duration, back = isFirst ? "⌘Z brings back the whole video." : "⌘Z brings back the last one."
            let short = asked.length.map { length < $0 * 0.75 } ?? false
            let beat = editor.project.music.flatMap { $0.isLeading ? ", on the beat of “\($0.song.name)”" : nil } ?? ""
            editor.say("\(editor.project.clips.count) shots, \(Clock.text(length))\(beat). " + (short ? "There wasn’t more worth showing. " : "") + back)
        } catch { if !Task.isCancelled { editor.problem = Problem("The draft couldn’t be made.", error.localizedDescription) } }
    }

    /// How long a draft is going to be, as far as anybody can say.
    func length(for w: Wishes) -> Double? { w.length.map { min($0, editor.project.footage.reduce(0) { $0 + $1.duration }) } }

    /// What a draft does about the music. A song that somebody chose stays, and so does silence, if they wanted that.
    private func suggestion(for w: Wishes) async -> (inout Project) -> Void {
        if let m = editor.project.music, !m.mayChange { return { _ in } }
        guard w.music else { return { $0.music = nil } }
        // The last one goes with this draft as well, unless something else was asked for.
        if let song = editor.project.music?.song, Shelf.suits(song, w.feel), editor.project.wishes?.round == w.round { return { _ in } }
        // Not every video begins with the same song.
        guard let song = Shelf.song(for: w.feel, Int(editor.project.id.uuid.15) + w.round), await editor.isReady(song) else { return { _ in } }
        let long = length(for: w)
        return { if $0.music?.song.own != song.own { $0.suggest(song, lasting: long) } }
    }

    func isChosen(_ p: Person) -> Bool { wishes.who.contains { cast?.person($0)?.id == p.id } }
    func toggle(_ p: Person) {
        if isChosen(p) { wishes.who.removeAll { cast?.person($0)?.id == p.id } } else { wishes.who.append(p.portrait) }
    }

    func isChosen(_ k: Animal.Kind) -> Bool { wishes.animals.contains(k) }
    func toggle(_ k: Animal.Kind) { if isChosen(k) { wishes.animals.removeAll { $0 == k } } else { wishes.animals.append(k) } }

    // MARK: Ideas

    /// What the ideas depend on.
    struct Now: Equatable {
        var clip: UUID?
        var start: Double
        var end: Double
        var uses: [String]
        var shape: Shape
        var people: Int
        var isBusy: Bool
        var mood: Mood
    }
    var now: Now {
        let c = editor.clip
        return Now(clip: c?.id, start: c?.start ?? 0, end: c?.end ?? 0, uses: editor.project.clips.map { "\($0.footage)\($0.start)\($0.end)" }, shape: editor.project.shape, people: people.count + animals.count, isBusy: isBusy || editor.trimming != nil, mood: editor.project.mood)
    }

    /// Looks for other angles for the clip under the playhead, and for good moments that aren't used.
    func findIdeas() async {
        guard !isBusy, editor.trimming == nil, isReady, let d = await currentDirector(), let c = editor.clip else { return }
        let used = editor.project.clips.map { (footage: $0.footage, range: $0.start...max($0.end, $0.start)) } + unwanted
        let isFirst = editor.project.clips.first?.id == c.id
        let found = await Task.detached(priority: .userInitiated) { () -> ([Idea], [Idea], [Flight]) in
            func idea(_ t: Take) -> Idea? { d.clip(t).map { let m = ($0.start + $0.end) / 2; return Idea(take: t, time: m, aim: $0.path.aim(at: m), steady: $0.steady) } }
            // One angle doesn't do for a whole long video.
            let angles = c.end - c.start > 30 ? [] : d.angles(for: c.footage, from: c.start, to: c.end).filter { a in c.take.map { !d.looksAtSame($0, a) } ?? true }
            return (angles.prefix(6).compactMap(idea), d.others(besides: used, most: 9).compactMap(idea), c.take.map { d.flights(for: $0, from: c.start, to: c.end, isFirst: isFirst) } ?? [])
        }.value
        guard !Task.isCancelled else { return }
        (angles, moments, flights) = found
        anglesFor = c.id
        let keep = Set((angles + moments).map(\.id))
        pictures = pictures.filter { keep.contains($0.key) }
        // All angles show the same moment, so one frame does for them.
        let shape = editor.project.shape, size = shape.size(short: shape.aspect >= 1 ? 150 : 170), mood = editor.project.mood
        var shots: [String: Shot] = [:]
        for i in angles + moments {
            guard let s = editor.sources[i.take.footage] else { continue }
            let place = "\(i.take.footage)\(i.time)", have = shots[place]
            let (shot, picture) = await apart { () -> (Shot?, CGImage?) in
                guard let shot = have ?? (try? s.shot(at: i.time, quick: true)) else { return (nil, nil) }
                let light = mood == .plain ? nil : try? Meter.glimpse(shot, i.aim, i.steady, shape).map { Light(for: [$0]) }
                return (shot, Painter.shared.image(shot, Look(.flat(i.aim, aspect: shape.aspect), steady: i.steady, finish: Finish(light ?? Light(), mood)), width: size.width, height: size.height))
            }
            if Task.isCancelled { return }
            shots = [place: shot].compactMapValues { $0 }
            pictures[i.id] = picture
        }
    }

    /// Shows the clip under the playhead from another angle.
    func use(angle i: Idea) {
        guard placing == nil, let c = editor.clip, c.id == anglesFor, let n = editor.project.index(of: c.id) else { return }
        place(i.id) { [self] d in
            var t = i.take
            (t.start, t.end) = (c.start, c.end)
            (t.fromPlanet, t.toPlanet) = (c.take?.fromPlanet ?? false, c.take?.toPlanet ?? false)
            if let new = try await Drafter.clip(t, by: d, from: editor.sources[c.footage], number: n) { editor.reshoot(c.id, as: new) }
        }
    }

    /// Lets the camera move in another way in the clip under the playhead.
    func use(flight f: Flight) {
        guard placing == nil, let c = editor.clip, let take = c.take, let n = editor.project.index(of: c.id) else { return }
        place(c.id) { [self] d in
            guard let t = d.flown(Take(id: take.id, footage: c.footage, start: c.start, end: c.end, subject: take.subject, why: take.why, score: take.score), f, n) else { return }
            if let new = try await Drafter.clip(t, by: d, from: editor.sources[c.footage], number: n) { editor.reshoot(c.id, as: new, "Camera Move") }
        }
    }

    /// Puts another good moment in, where it belongs in time.
    func use(moment i: Idea, insteadOf old: Clip? = nil) {
        guard placing == nil else { return }
        place(i.id) { [self] d in
            guard var new = try await Drafter.clip(i.take, by: d, from: editor.sources[i.take.footage], number: 1) else { return }
            new.join = wishes.swings ? .swing : .cut
            if let old { unwanted.append((old.footage, old.start...max(old.end, old.start))) }
            editor.insert(new, old == nil ? "Add Moment" : "Swap Moment", insteadOf: old?.id)
        }
    }

    /// Another good moment instead of the one under the playhead.
    func swap() {
        guard let c = editor.clip, let i = moments.first(where: { $0.take.footage == c.footage }) ?? moments.first else { return editor.say("There are no other good moments left.") }
        use(moment: i, insteadOf: c)
    }

    private func place(_ id: UUID, _ work: @escaping (Director) async throws -> Void) {
        placing = id
        editor.pause()
        small = Task { [editor] in
            defer { placing = nil }
            guard let d = await currentDirector() else { return }
            do { try await work(d) } catch { if !Task.isCancelled { editor.problem = Problem("That didn’t work.", error.localizedDescription) } }
        }
    }
}

/// What was noticed in each video, kept so that nothing has to be watched twice. It is only text, it stays in the app's own
/// folder on this Mac, and the system may clear it away when the disk is full.
nonisolated enum Notes {
    private static let folder = URL.cachesDirectory.appending(path: "Watched", directoryHint: .isDirectory)

    /// The same file under another name, or in another folder, is still the same.
    private static func file(_ s: Source) -> URL? {
        guard let v = try? s.url.resourceValues(forKeys: [.fileSizeKey]), let size = v.fileSize else { return nil }
        let about = "\(size) \(s.duration) \(s.frameTimes.count) \(s.size) \(s.camera ?? "")"
        return folder.appending(path: SHA256.hash(data: Data(about.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    static func load(_ s: Source) -> Watched? {
        guard let f = file(s), let d = try? Data(contentsOf: f), let w = try? JSONDecoder().decode(Watched.self, from: d), w.edition == Watched.edition else { return nil }
        return w
    }

    static func save(_ w: Watched, _ s: Source) {
        guard let f = file(s), let d = try? JSONEncoder().encode(w) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? d.write(to: f, options: .atomic)
    }
}

extension Flight {
    var words: String {
        switch self {
        case .land: "Down From a Planet"
        case .rise: "Up to a Planet"
        case .swing: "Swing Round"
        case .near: "Go Close"
        case .drift: "Drift Past"
        case .soar: "Up to the Sky"
        }
    }

    var symbol: String {
        switch self {
        case .land: "globe.asia.australia"
        case .rise: "arrow.up.circle"
        case .swing: "arrow.turn.up.right"
        case .near: "person.crop.rectangle"
        case .drift: "arrow.left.and.right"
        case .soar: "cloud"
        }
    }
}

extension Take {
    /// What is to be seen in it, in a word or two.
    var words: String { subject == .planet ? "Tiny planet" : subject.animals?.words ?? why.words }
    var symbol: String { subject == .planet ? "globe.asia.australia" : subject.animals?.symbol ?? why.symbol }
}

extension Animal.Kind {
    var words: String {
        switch self {
        case .bird: "Birds"
        case .fish: "Fish"
        case .cat: "Cat"
        case .dog: "Dog"
        case .other: "Animals"
        }
    }

    var symbol: String { self == .other ? "pawprint" : rawValue }
}

private extension Take.Why {
    var words: String {
        switch self {
        case .laughing: "Laughing"
        case .smiling: "Smiling"
        case .cheering: "Cheering"
        case .talking: "Talking"
        case .together: "Together"
        case .near: "In view"
        case .animals: "Animals"
        case .view: "Scenery"
        }
    }

    var symbol: String {
        switch self {
        case .laughing: "face.smiling.inverse"
        case .smiling: "face.smiling"
        case .cheering: "hands.clap"
        case .talking: "bubble.left"
        case .together: "person.2"
        case .near: "person"
        case .animals: "pawprint"
        case .view: "mountain.2"
        }
    }
}
