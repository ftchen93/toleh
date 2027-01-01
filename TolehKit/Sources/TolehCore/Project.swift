import Foundation

/// The shape of the finished video.
public enum Shape: String, Codable, CaseIterable, Sendable {
    case tall = "9:16"
    case post = "3:4"
    case square = "1:1"
    case wide = "16:9"

    /// Width divided by height.
    public var aspect: Double {
        switch self {
        case .tall: 9.0 / 16
        case .post: 3.0 / 4
        case .square: 1
        case .wide: 16.0 / 9
        }
    }

    /// Pixels, with the shorter side at `short`. Always even, as video needs.
    public func size(short: Int) -> (width: Int, height: Int) {
        let long = { (r: Double) in Int((Double(short) * r / 2).rounded()) * 2 }
        return aspect >= 1 ? (long(aspect), short) : (short, long(1 / aspect))
    }
}

/// What to do with the camera's own movement, for footage that comes with motion data.
public enum Steady: String, Codable, CaseIterable, Sendable {
    /// Level and smooth, and turns when the camera turns.
    case turns
    /// Level, and keeps facing the same way however the camera turns.
    case locked
    /// As the lenses saw it.
    case off
}

/// A 360 video on disk. Toleh only ever points at it; the file itself is never copied or changed.
public struct Footage: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// The system's own way to find the file again, also after it is moved or renamed.
    public var bookmark: Data
    public var duration: Double
    public var frameRate: Double
    /// Set when it came straight from the camera.
    public var camera: String?
    public var hasMotion: Bool
    public var hasSound: Bool
    /// Who can be heard when, once somebody has listened.
    public var voices: [Voice]

    public init(id: UUID = UUID(), name: String, bookmark: Data = Data(), duration: Double, frameRate: Double,
                camera: String? = nil, hasMotion: Bool = false, hasSound: Bool = true, voices: [Voice] = []) {
        self.id = id
        self.name = name
        self.bookmark = bookmark
        self.duration = duration
        self.frameRate = frameRate
        self.camera = camera
        self.hasMotion = hasMotion
        self.hasSound = hasSound
        self.voices = voices
    }

    /// The nearest moment at which a frame starts.
    public func snap(_ time: Double) -> Double {
        (((time * frameRate).rounded()) / frameRate).clamped(0...duration)
    }

    public var frame: Double { 1 / frameRate }
}

/// A stretch of footage in the finished video, with its own camera move.
public struct Clip: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var footage: UUID
    /// The part that is used, in seconds into the footage.
    public var start: Double
    public var end: Double
    public var speed: Double
    public var volume: Double
    public var steady: Steady
    /// The view while there are no keyframes.
    public var still: Aim
    /// In time order. Those outside `start...end` are kept: they still shape the move, and come back when you
    /// lengthen the clip again.
    public private(set) var keys: [Key]
    /// How it comes in after the clip before it.
    public var join: Join
    public var light: Light
    /// What the draft had in mind with it. Stays when you change the clip by hand.
    public var take: Take?

    public static let speeds = 0.25...16.0

    public init(id: UUID = UUID(), footage: UUID, start: Double, end: Double, speed: Double = 1, volume: Double = 1,
                steady: Steady = .turns, still: Aim = .start, keys: [Key] = [], join: Join = .cut, light: Light = Light(), take: Take? = nil) {
        self.id = id
        self.footage = footage
        self.start = start
        self.end = end
        self.speed = speed
        self.volume = volume
        self.steady = steady
        self.still = still
        self.keys = keys.sorted { $0.time < $1.time }
        self.join = join
        self.light = light
        self.take = take
    }

    /// Puts another camera move in place of this one. Every keyframe that is still there stays the same one: it may be selected.
    mutating func take(_ move: (still: Aim, keys: [Key])) {
        let old = keys
        (still, keys) = move
        for i in keys.indices where i < old.count { keys[i].id = old[i].id }
    }

    /// Whether the camera does exactly the same.
    func moves(like o: Clip) -> Bool { still == o.still && keys.elementsEqual(o.keys) { $0.time == $1.time && $0.aim == $1.aim && $0.move == $1.move } }

    /// Seconds in the finished video.
    public var length: Double { (end - start) / speed }
    public var path: Path { Path(keys: keys, still: still) }
    /// The keyframes you can see and change.
    public var shownKeys: [Key] { keys.filter { $0.time >= start - 1e-6 && $0.time <= end + 1e-6 } }

    public func key(near time: Double, within reach: Double) -> Key? {
        shownKeys.min { abs($0.time - time) < abs($1.time - time) }.flatMap { abs($0.time - time) <= reach ? $0 : nil }
    }

    /// Changes the view at a moment. Without keyframes that is the view of the whole clip; with them, that moment has one.
    ///
    /// What the draft has planned around it goes along, as far as it is about the same thing. If you turn to the birds, you want to
    /// go on looking at them, and not be whipped back a second later to what the draft had in mind. Your own keyframes never move.
    /// - Parameters:
    ///   - reach: how near a keyframe counts as being at this moment, in seconds.
    ///   - was: the clip before you began to drag, as long as you do. Every step of a drag is worked out from there.
    public mutating func setAim(_ aim: Aim, at time: Double, reach: Double, since was: Clip? = nil) {
        let old = was ?? self
        guard !old.keys.isEmpty else {
            still = aim
            still.yaw = aim.yaw.wrapped
            return
        }
        var k = old.planned, new = aim
        let before = old.path.aim(at: time)
        // With as few turns as possible from where it looked so far.
        new.yaw = before.yaw + (aim.yaw - before.yaw).wrapped

        // Two different views within a moment are a jump. So one that is almost here is this one, and one of the draft's gives way even
        // sooner. Unless it is meant to jump.
        func isHere(_ j: Int) -> Bool {
            let away = abs(k[j].time - time)
            return away <= reach || away <= max(2 * reach, (k[j].part == nil ? 0.07 : 0.15) * speed) && k[j].time >= start - 1e-6 && k[j].time <= end + 1e-6
        }
        let next = k.firstIndex { $0.time > time } ?? k.count
        var from = next, to = next
        while from > 0, isHere(from - 1), from == next || k[from - 1].move != .cut { from -= 1 }
        while to < k.count, isHere(to), to == 0 || k[to - 1].move != .cut || k[to].time - time <= reach { to += 1 }
        let here = k[from..<to]
        var key = here.min { abs($0.time - time) < abs($1.time - time) } ?? Key(id: keys.first { $0.time == time }?.id ?? UUID(), time: time, aim: new, move: from > 0 ? k[from - 1].move : .smooth)
        if abs(key.time - time) > reach { key.time = time }
        (key.aim, key.move, key.part) = (new, here.last?.move ?? key.move, nil)
        /// What this moment is about. On the way from one thing to another, that is the nearer one.
        let last = k[..<from].last { $0.part != nil }, first = k[to...].first { $0.part != nil }
        func away(_ o: Key) -> Double { o.aim.spot.away(from: before.spot) }
        let part = here.lazy.compactMap(\.part).first ?? (last.flatMap { l in first.map { away(l) <= away($0) ? l : $0 } } ?? last ?? first)?.part
        /// On the way down from a planet it is about where that ends.
        let isFalling = before.isFarOff && from > 0 && to < k.count && k[from - 1].aim.isFarOff && !k[to].aim.isFarOff && !here.contains { $0.aim.isFarOff }
        k.replaceSubrange(from..<to, with: [key])

        let by = SIMD4(new.yaw - before.yaw, new.pitch - before.pitch, new.lean - before.lean, log(new.fov / before.fov))
        /// The same change for another one of the draft's, if it is about the same thing.
        func along(_ o: Key) -> Aim? {
            guard let p = o.part, p == part, !before.isFarOff || o.aim.isFarOff || isFalling else { return nil }
            var a = o.aim
            a.yaw += by.x
            // A planet turns along, but it goes on being one. And what it falls to turns along, but nobody looks at that from above.
            if before.isFarOff == a.isFarOff { (a.pitch, a.lean, a.fov) = ((a.pitch + by.y).clamped(-90...90), a.lean + by.z, (a.fov * exp(by.w)).clamped(Aim.fovRange)) }
            return a
        }
        var (lo, hi) = (from, from)
        while hi + 1 < k.count, let a = along(k[hi + 1]) { k[hi + 1].aim = a; hi += 1 }
        // What came before stays, and the view turns from there to here. But if there is no time to do that calmly, it looks here right away.
        let much = max(abs(by.x), abs(by.y), abs(by.z), 45 * abs(by.w))
        while lo > 0, much * speed > 45 * (k[lo].time - k[lo - 1].time), let a = along(k[lo - 1]) { k[lo - 1].aim = a; lo -= 1 }
        if lo > 0, much > 15, k[lo - 1].part != nil, k[lo - 1].move == .even { k[lo - 1].move = .smooth }

        // To what stayed as it was, it turns the short way, unless it went the long way before.
        for (j, turned) in [(lo, by.x), (hi + 1, -by.x)] where j > 0 && j < k.count {
            guard abs(k[j].aim.yaw - k[j - 1].aim.yaw - turned) <= 180 else { continue }
            let shift = k[j].aim.near(k[j - 1].aim.yaw).yaw - k[j].aim.yaw
            for m in j..<k.count { k[m].aim.yaw += shift }
        }
        guard !k.elementsEqual(keys, by: { $0.time == $1.time && $0.aim == $1.aim && $0.move == $1.move }) else { return }
        keys = k
        // From now on this is yours.
        take?.flight = nil
    }

    /// The keyframes, with those that a draft has planned marked as such. A swing goes from one thing to another, and so may the way up.
    private var planned: [Key] {
        guard let flight = take?.flight, let a = keys.first?.aim.yaw, let b = keys.last?.aim.yaw else { return keys }
        let isTwo = (flight == .swing || flight == .rise) && abs(b - a) > 60
        return keys.map { k in
            var k = k
            k.part = !isTwo || abs(k.aim.yaw - a) < 30 ? 0 : abs(k.aim.yaw - b) < 45 ? 1 : 2
            return k
        }
    }

    /// From now on the camera move is yours, and nothing plans it anew. What you haven't touched is still known to be the draft's.
    /// - Parameter was: the clip before you changed it.
    mutating func letGo(after was: Clip) {
        let old = was.planned
        for i in keys.indices where keys[i].part == nil {
            if let o = old.first(where: { $0.id == keys[i].id }), o.time == keys[i].time, o.aim == keys[i].aim { keys[i].part = o.part }
        }
        take?.flight = nil
    }

    /// Changes the whole clip's view by as much as `new` differs from `old`, keeping every movement.
    public mutating func shift(from old: Aim, to new: Aim) {
        keys = planned
        func moved(_ a: Aim) -> Aim {
            Aim(yaw: a.yaw + (new.yaw - old.yaw).wrapped, pitch: (a.pitch + new.pitch - old.pitch).clamped(-90...90), lean: a.lean + new.lean - old.lean,
                fov: (a.fov * new.fov / old.fov).clamped(Aim.fovRange))
        }
        for i in keys.indices { keys[i].aim = moved(keys[i].aim) }
        still = moved(still)
        still.yaw = still.yaw.wrapped
    }

    /// Goes closer or further away all through the clip. A tiny planet stays one.
    public mutating func zoom(by factor: Double) {
        keys = planned
        func zoomed(_ a: Aim) -> Aim { var a = a; if a.fov <= 200 { a.fov = (a.fov * factor).clamped(Aim.fovRange.lowerBound...200) }; return a }
        for i in keys.indices { keys[i].aim = zoomed(keys[i].aim) }
        still = zoomed(still)
    }

    /// Writes all views anew after a change of what directions are measured from. A clip that looks one way all the time
    /// keeps looking at the same thing at this moment.
    public mutating func turnAims(at time: Double, by turned: (Aim, Double) -> Aim) {
        keys = planned
        for i in keys.indices { keys[i].aim = turned(keys[i].aim, keys[i].time) }
        still = turned(still, time)
        still.yaw = still.yaw.wrapped
    }

    /// Pins the view as it is at this moment. Does nothing if there is a keyframe already.
    @discardableResult
    public mutating func addKey(at time: Double, reach: Double) -> Key {
        if let old = key(near: time, within: reach) { return old }
        return insert(Key(time: time, aim: path.aim(at: time)))
    }

    @discardableResult
    private mutating func insert(_ key: Key) -> Key {
        let i = keys.firstIndex { $0.time > key.time } ?? keys.count
        var key = key
        if i > 0 { key.move = keys[i - 1].move }
        keys.insert(key, at: i)
        turnShortest(around: i)
        return keys[i]
    }

    /// Writes yaws so the view turns the short way to and from this keyframe, whatever way it was dragged there.
    private mutating func turnShortest(around i: Int) {
        if i > 0 { keys[i].aim = keys[i].aim.near(keys[i - 1].aim.yaw) }
        guard i + 1 < keys.count else { return }
        let shift = keys[i + 1].aim.near(keys[i].aim.yaw).yaw - keys[i + 1].aim.yaw
        for j in (i + 1)..<keys.count { keys[j].aim.yaw += shift }
    }

    public mutating func removeKey(_ id: Key.ID) {
        guard let i = keys.firstIndex(where: { $0.id == id }) else { return }
        let gone = keys.remove(at: i)
        // Once nothing is left to see, leave nothing behind that still moves the view.
        if shownKeys.isEmpty { clearKeys(keeping: gone.aim) } else if i > 0, i < keys.count { turnShortest(around: i) }
    }

    /// Back to one view for the whole clip.
    public mutating func clearKeys(keeping aim: Aim) {
        keys = []
        still = aim
        still.yaw = aim.yaw.wrapped
    }

    /// Moves a keyframe in time, no further than a frame from its neighbours.
    public mutating func moveKey(_ id: Key.ID, to time: Double, frame: Double) {
        guard let i = keys.firstIndex(where: { $0.id == id }) else { return }
        let lo = max(start, i > 0 ? keys[i - 1].time + frame : -.infinity)
        let hi = min(end, i + 1 < keys.count ? keys[i + 1].time - frame : .infinity)
        if lo <= hi { (keys[i].time, keys[i].part) = (time.clamped(lo...hi), nil) }
    }

    fileprivate mutating func renewKeys(where isTaken: (Key.ID) -> Bool) {
        for i in keys.indices where isTaken(keys[i].id) { keys[i].id = UUID() }
    }

    public mutating func setMove(_ move: Move, from id: Key.ID) {
        if let i = keys.firstIndex(where: { $0.id == id }) { keys[i].move = move }
    }

    /// Makes the move that arrives at this keyframe go round the other side.
    public mutating func turnOtherWay(to id: Key.ID) {
        guard let i = keys.firstIndex(where: { $0.id == id }), i > 0 else { return }
        let turn = keys[i].aim.yaw - keys[i - 1].aim.yaw
        // From short to long or back; exactly on the spot becomes one full turn to the right.
        let shift = turn > 180 ? -360.0 : turn < -180 ? 360 : turn > 0 ? -360 : 360
        for j in i..<keys.count { keys[j].aim.yaw += shift }
    }

    /// Replaces the keyframes from the first to the last new one, as following someone does.
    public mutating func replaceKeys(with new: [Key]) {
        guard let a = new.first?.time, let b = new.last?.time else { return }
        let before = keys.filter { $0.time < a - 1e-6 }, after = keys.filter { $0.time > b + 1e-6 }
        keys = before
        for k in new {
            keys.append(k)
            if keys.count > before.count + 1 { continue }   // The new ones are already in step with each other.
            turnShortest(around: keys.count - 1)
        }
        if let first = new.first, before.count < keys.count {
            let shift = keys[before.count].aim.yaw - first.aim.yaw
            for j in keys.indices.dropFirst(before.count + 1) { keys[j].aim.yaw += shift }
        }
        let i = keys.count - 1
        keys += after
        if !after.isEmpty { turnShortest(around: i) }
    }
}

public struct Project: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var created: Date
    public var changed: Date
    public var shape: Shape
    public var footage: [Footage]
    public var clips: [Clip]
    /// The look of all of it.
    public var mood = Mood.plain
    /// What the last draft was asked to be like.
    public var wishes: Wishes?
    /// The song under it.
    public var music: Music?

    public init(id: UUID = UUID(), name: String, created: Date = Date(), shape: Shape = .tall, footage: [Footage] = [], clips: [Clip] = []) {
        self.id = id
        self.name = name
        self.created = created
        changed = created
        self.shape = shape
        self.footage = footage
        self.clips = clips
    }

    public var duration: Double { clips.reduce(0) { $0 + $1.length } }

    public func footage(of clip: Clip) -> Footage? { footage.first { $0.id == clip.footage } }
    public func index(of clip: Clip.ID) -> Int? { clips.firstIndex { $0.id == clip } }
    /// When a clip begins in the finished video. What is on screen may still ask about a clip that has just gone.
    public func begins(_ index: Int) -> Double { clips.prefix(index).reduce(0) { $0 + $1.length } }

    /// The clip showing at a moment of the finished video, and how far into its footage that is.
    public func place(at time: Double) -> (index: Int, footageTime: Double)? {
        guard !clips.isEmpty else { return nil }
        var from = 0.0
        for (i, c) in clips.enumerated() {
            if time < from + c.length - 1e-6 || i == clips.count - 1 {
                return (i, (c.start + (time - from) * c.speed).clamped(c.start...c.end))
            }
            from += c.length
        }
        return nil
    }

    /// The moment in the finished video when this part of the footage shows.
    public func time(of footageTime: Double, in index: Int) -> Double {
        begins(index) + (footageTime - clips[index].start) / clips[index].speed
    }

    // MARK: Editing

    /// Cuts the clip at this moment in two. Both halves keep the whole camera move, so nothing you see changes.
    @discardableResult
    public mutating func split(at time: Double) -> Clip.ID? {
        guard let (i, t) = place(at: time), let f = footage(of: clips[i]) else { return nil }
        let cut = f.snap(t)
        guard cut >= clips[i].start + f.frame * 0.9, cut <= clips[i].end - f.frame * 0.9 else { return nil }
        // Neither half is a whole flight any more.
        clips[i].letGo(after: clips[i])
        var right = clips[i]
        right.id = UUID()
        right.start = cut
        right.join = .cut
        clips[i].end = cut
        clips.insert(right, at: i + 1)
        return right.id
    }

    /// Changes which part of the footage a clip uses, keeping at least one frame.
    public mutating func trim(_ id: Clip.ID, start: Double? = nil, end: Double? = nil) {
        guard let i = index(of: id), let f = footage(of: clips[i]) else { return }
        if let start { clips[i].start = max(0, min(f.snap(start), clips[i].end - f.frame)) }
        if let end { clips[i].end = min(f.duration, max(f.snap(end), clips[i].start + f.frame)) }
    }

    /// Footage that nothing is left of goes as well, except after a draft: that never uses everything, and what it left
    /// out can still be brought in.
    public mutating func delete(_ id: Clip.ID) {
        clips.removeAll { $0.id == id }
        guard wishes == nil else { return }
        let used = Set(clips.map(\.footage))
        footage.removeAll { !used.contains($0.id) }
    }

    /// Takes footage out of the project for good, with every clip made of it.
    public mutating func remove(footage id: Footage.ID) {
        clips.removeAll { $0.footage == id }
        footage.removeAll { $0.id == id }
    }

    /// Puts a song under the video that nobody asked for. The next draft may bring another one.
    public mutating func suggest(_ song: Song, lasting: Double? = nil) {
        play(song, lasting: lasting)
        music?.mayChange = true
    }

    /// Puts a draft in place of the clips. Making one takes a moment: footage you took out meanwhile stays out.
    public mutating func use(_ draft: [Clip], for wishes: Wishes) {
        let left = draft.filter { footage(of: $0) != nil }
        guard !left.isEmpty else { return }
        let before = landing
        (clips, self.wishes) = (left, wishes)
        fly()
        // The moment of the song that the view came down on stays that.
        let now = landing
        music?.from += before - now
        fly()
    }

    /// Puts a clip where it belongs in the order things happened: after those of the same video that start earlier.
    public mutating func insert(_ c: Clip) {
        guard footage(of: c) != nil else { return }
        func place(_ x: Clip) -> (Int, Double) { (footage.firstIndex { $0.id == x.footage } ?? 0, x.start) }
        let mine = place(c)
        let after = clips.lastIndex { place($0) <= mine }
        clips.insert(c, at: after.map { $0 + 1 } ?? 0)
    }

    @discardableResult
    public mutating func duplicate(_ id: Clip.ID) -> Clip.ID? {
        guard let i = index(of: id) else { return nil }
        var copy = clips[i]
        copy.id = UUID()
        copy.join = .cut
        clips.insert(copy, at: i + 1)
        return copy.id
    }

    /// Makes sure that a keyframe belongs to one clip only. Both halves of a clip cut in two start out with the same ones,
    /// and so does a copy: a change meant for one of them would end up in the other.
    public mutating func tellKeysApart() {
        var seen = Set<Key.ID>()
        for i in clips.indices { clips[i].renewKeys { !seen.insert($0).inserted } }
    }

    /// Puts a clip in front of the one now at `index`; the clip count puts it last.
    public mutating func move(_ id: Clip.ID, before index: Int) {
        guard let i = self.index(of: id), index >= 0, index <= clips.count else { return }
        let isUncut = isUncut, c = clips.remove(at: i)
        clips.insert(c, at: index > i ? index - 1 : index)
        // Whole videos in a row: that is the order they are meant to be in, also in a draft.
        if isUncut { footage = footage.inOrder(clips.map(\.footage), of: \.id) }
    }

    /// Puts footage at the end, as one clip.
    @discardableResult
    public mutating func add(_ f: Footage, aim: Aim = .start) -> Clip.ID {
        if !footage.contains(where: { $0.id == f.id }) { footage.append(f) }
        let c = Clip(footage: f.id, start: 0, end: f.duration, steady: f.hasMotion ? .turns : .off, still: aim)
        clips.append(c)
        return c.id
    }
}

// MARK: Reading files written by older and newer versions

extension Footage {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  bookmark: try c.decodeIfPresent(Data.self, forKey: .bookmark) ?? Data(),
                  duration: try c.decode(Double.self, forKey: .duration), frameRate: try c.decode(Double.self, forKey: .frameRate),
                  camera: try c.decodeIfPresent(String.self, forKey: .camera),
                  hasMotion: try c.decodeIfPresent(Bool.self, forKey: .hasMotion) ?? false,
                  hasSound: try c.decodeIfPresent(Bool.self, forKey: .hasSound) ?? true,
                  voices: (try? c.decodeIfPresent([Voice].self, forKey: .voices)) ?? [])
    }
}

extension Clip {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), footage: try c.decode(UUID.self, forKey: .footage),
                  start: try c.decode(Double.self, forKey: .start), end: try c.decode(Double.self, forKey: .end),
                  speed: (try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1).clamped(Self.speeds),
                  volume: try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1,
                  steady: (try? c.decodeIfPresent(Steady.self, forKey: .steady)) ?? .turns,
                  still: try c.decodeIfPresent(Aim.self, forKey: .still) ?? .start,
                  keys: try c.decodeIfPresent([Key].self, forKey: .keys) ?? [],
                  join: (try? c.decodeIfPresent(Join.self, forKey: .join)) ?? .cut, light: (try? c.decodeIfPresent(Light.self, forKey: .light)) ?? Light(),
                  take: try? c.decodeIfPresent(Take.self, forKey: .take))
    }
}

extension Project {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  created: try c.decodeIfPresent(Date.self, forKey: .created) ?? Date(),
                  shape: (try? c.decodeIfPresent(Shape.self, forKey: .shape)) ?? .tall,
                  footage: try c.decodeIfPresent([Footage].self, forKey: .footage) ?? [],
                  clips: try c.decodeIfPresent([Clip].self, forKey: .clips) ?? [])
        changed = try c.decodeIfPresent(Date.self, forKey: .changed) ?? created
        mood = (try? c.decodeIfPresent(Mood.self, forKey: .mood)) ?? .plain
        wishes = try? c.decodeIfPresent(Wishes.self, forKey: .wishes)
        music = try? c.decodeIfPresent(Music.self, forKey: .music)
        tellKeysApart()
    }
}
