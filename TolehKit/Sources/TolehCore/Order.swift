import Foundation

/// What comes first, and what comes after that.

extension Footage {
    /// When it was filmed, going by the name the camera gave it, like VID_20250614_101530_00_003.insv. That is the time where the
    /// camera was. Nil for a name that says nothing about it.
    public static func filmed(name: String) -> Date? {
        guard let m = name.firstMatch(of: #/(?:^|[^0-9])((?:19|20)[0-9]{2})([0-9]{2})([0-9]{2})[_\-T ]?([0-9]{2})([0-9]{2})([0-9]{2})(?![0-9])/#), case let n = [m.1, m.2, m.3, m.4, m.5, m.6].compactMap({ Int($0) }), n.count == 6 else { return nil }
        let c = DateComponents(calendar: Calendar(identifier: .gregorian), year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4], second: n[5])
        return c.isValidDate ? c.date : nil
    }
}

extension Sequence {
    /// Those filmed first come first. Long recordings are cut into files with the same time, which are told apart by their
    /// names. What doesn't know its time goes to the end, in the order it is in now.
    public func inTimeOrder(_ filmed: (Element) -> Date?, _ name: (Element) -> String) -> [Element] {
        enumerated().map { (at: $0.offset, when: filmed($0.element), name: name($0.element), it: $0.element) }.sorted { a, b in
            guard let x = a.when, let y = b.when else { return a.when != nil || (b.when == nil && a.at < b.at) }
            if x != y { return x < y }
            let names = a.name.localizedStandardCompare(b.name)
            return names == .orderedSame ? a.at < b.at : names == .orderedAscending
        }.map(\.it)
    }

    /// In the order of what they belong to. Those that belong to the same thing stay the way they are, and what isn't mentioned
    /// goes to the end.
    func inOrder<T: Equatable>(_ order: [T], of owner: (Element) -> T) -> [Element] {
        enumerated().map { (place: order.firstIndex(of: owner($0.element)) ?? order.count, at: $0.offset, it: $0.element) }.sorted { ($0.place, $0.at) < ($1.place, $1.at) }.map(\.it)
    }
}

extension Project {
    /// Puts the videos in this order, and the shots along with them. Those of the same video stay the way they are.
    public mutating func arrange(_ order: [Footage.ID]) {
        footage = footage.inOrder(order, of: \.id)
        clips = clips.inOrder(order, of: \.footage)
    }

    /// After shots changed places, came or went. A video that came down from a planet still does that at the very beginning, and
    /// nowhere else, and it still ends high up. Shots that fly like the one now next to them get another way to fly. All the
    /// others stay as they are, and so does everything you did by hand.
    /// - Parameter director: someone who knows what there is to see in the footage. Without one, it goes by what each shot knows.
    mutating func restage(after old: Project, by director: Director? = nil) {
        let now = clips.map(\.id), was = old.clips.map(\.id), both = Set(now).intersection(was)
        guard now != was, clips.count > 1, !both.isEmpty, let first = old.clips.first, let last = old.clips.last else { return }
        let isMoved = now.filter(both.contains) != was.filter(both.contains)
        /// The shots that are seen in another way now.
        var changed: Set<Int> = []
        func isFree(_ i: Int) -> Bool { clips[i].take.map { ($0.flight != nil || $0.course == nil) && $0.subject != .planet } ?? false }

        if now[0] != was[0], first.comesDown {
            let gone = index(of: first.id), before = clips[0].length
            if isFree(0) {
                lengthen(0, to: clips[0].take?.flight == nil ? 4.2 : max(3.8, Flight.drop(on: music.flatMap { $0.isLeading ? $0.song : nil }) + 1.4))
                if clips[0].comeDown(by: director) { changed.insert(0) }
            }
            if let gone {
                shorten(gone, by: clips[0].length - before)
                if clips[gone].take?.flight == nil { clips[gone].forgetPlanet(atStart: true) } else { clips[gone].take?.flight = nil; fly(gone, director) }
                changed.insert(gone)
            }
        }
        let n = clips.count - 1
        if now[n] != was[was.count - 1], last.goesUp, old.clips.count > 2, n > 1, isFree(n), !clips[n].goesUp {
            let gone = index(of: last.id)
            if clips[n].take?.flight == nil {
                lengthen(n, to: 4.6)
                if clips[n].goUp() { changed.insert(n); if let gone { clips[gone].forgetPlanet(atStart: false); changed.insert(gone) } }
            } else {
                lengthen(n, to: 3.5)
                clips[n].take?.flight = nil
                fly(n, director)
                changed.insert(n)
                // Twice the same big ending is one too many.
                if let gone, clips[gone].take?.flight == clips[n].take?.flight { clips[gone].take?.flight = nil; fly(gone, director); changed.insert(gone) }
            }
        }
        for i in clips.indices.dropFirst() {
            guard let mine = clips[i].take?.flight, mine == clips[i - 1].take?.flight, changed.contains(i) || changed.contains(i - 1) || isMoved && old.neighbour(before: now[i]) != now[i - 1] else { continue }
            // The first and the last one are what people remember, so the other one gives way.
            let k = i == n ? i - 1 : i
            guard k > 0 else { continue }
            clips[k].take?.flight = nil
            fly(k, director)
            changed.insert(k)
        }
        guard let wishes, isMoved || !changed.isEmpty else { return }
        let planned = Set(zip(old.clips, wishes.joins(old.clips)).filter { $0.join == $1 }.map(\.0.id)), joins = wishes.joins(clips)
        for i in clips.indices.dropFirst() where planned.contains(now[i]) && (changed.contains(i) || changed.contains(i - 1) || old.neighbour(before: now[i]) != now[i - 1]) { clips[i].join = joins[i] }
    }

    private func neighbour(before id: Clip.ID) -> Clip.ID? { index(of: id).flatMap { $0 > 0 ? clips[$0 - 1].id : nil } }

    /// Decides anew how the camera moves in a shot, so that it goes with those around it.
    private mutating func fly(_ i: Int, _ director: Director?) {
        guard var t = clips[i].take else { return }
        (t.start, t.end) = (clips[i].start, clips[i].end)
        var flights = clips.map { $0.take?.flight }
        let isLast = i > 1 && i == clips.count - 1
        // The last one takes whatever suits it best. If the one before it does the same, that one has to change.
        if isLast { flights[i - 1] = nil }
        if let new = director?.flown(t, at: i, among: flights) { clips[i].take = new; return }
        let beside = [i - 1, i + 1].filter(flights.indices.contains).compactMap { flights[$0] }
        let order: [Flight] = isLast ? [.rise, .swing, .drift] : [.swing, .drift, .rise]
        t.flight = order.first { !beside.contains($0) && clips[i].length >= $0.shortest - 0.05 && ($0 != .swing || t.course?.other != nil) } ?? .drift
        t.size = .wide
        clips[i].take = t
    }

    /// Lets a shot last this long, as far as there is footage around it that isn't shown yet.
    private mutating func lengthen(_ i: Int, to seconds: Double) {
        guard let f = footage(of: clips[i]) else { return }
        let c = clips[i], need = (seconds - c.length) * c.speed, others = clips.filter { $0.id != c.id && $0.footage == c.footage }
        guard need > 0 else { return }
        let before = c.start - (others.map(\.end).filter { $0 <= c.start + 1e-6 }.max() ?? 0), after = (others.map(\.start).filter { $0 >= c.end - 1e-6 }.min() ?? f.duration) - c.end
        let early = min(need, max(0, before)), late = min(need - early, max(0, after))
        (clips[i].start, clips[i].end) = (f.snap(c.start - early), f.snap(c.end + late))
    }

    /// Takes seconds away at the beginning of a shot, but leaves it as long as the others usually are.
    private mutating func shorten(_ i: Int, by seconds: Double) {
        guard let f = footage(of: clips[i]) else { return }
        let c = clips[i], others = clips.indices.filter { $0 != i }.map { clips[$0].length }.sorted(), much = min(seconds, c.length - others[others.count / 2])
        if much > 0 { clips[i].start = f.snap(c.start + much * c.speed) }
    }
}

extension Clip {
    /// Whether the draft lets it come down from a planet, or go up at the end.
    var comesDown: Bool { take?.flight == .land || (take?.flight == nil && take?.course == nil && take?.fromPlanet == true) }
    var goesUp: Bool { take?.flight == .rise || take?.flight == .soar || (take?.flight == nil && take?.course == nil && take?.toPlanet == true) }

    /// Begins on a planet from now on, if it is long enough for that.
    fileprivate mutating func comeDown(by director: Director?) -> Bool {
        guard var t = take, length >= (t.flight == nil ? 2.9 : 0.8 * Flight.land.shortest) else { return false }
        (t.start, t.end) = (start, end)
        if t.flight == nil {
            let new = Framing.descent(to: keys, still: still, from: start)
            take((new[0].aim, new))
            t.fromPlanet = true
        } else if let new = director?.flown(t, .land) {
            t = new
        } else {
            (t.flight, t.size) = (.land, .wide)
        }
        take = t
        return true
    }

    /// The same at the end, for a shot that isn't flown.
    fileprivate mutating func goUp() -> Bool {
        guard length > 3.4 else { return false }
        let new = Framing.ascent(from: keys, still: still, to: end)
        take((new[0].aim, new))
        take?.toPlanet = true
        return true
    }

    /// Without the planet it begins on, or the one it ends on, and otherwise as it was.
    fileprivate mutating func forgetPlanet(atStart: Bool) {
        var keys = keys
        if atStart {
            take?.fromPlanet = false
            if let k = keys.firstIndex(where: { $0.aim.fov <= 200 }), k > 0 { keys.removeFirst(k); keys[0].time = min(start, keys[0].time) }
        } else {
            take?.toPlanet = false
            if let k = keys.lastIndex(where: { $0.aim.fov <= 200 }), k < keys.count - 1 { keys.removeLast(keys.count - 1 - k); keys[k].time = max(end, keys[k].time) }
        }
        if let first = keys.first { take((first.aim, keys)) }
    }
}
