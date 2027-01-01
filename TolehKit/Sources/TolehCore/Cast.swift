import Foundation

/// A video together with what was noticed in it.
public struct Film: Sendable {
    public var footage: Footage
    public var watched: Watched

    public init(_ footage: Footage, _ watched: Watched) { (self.footage, self.watched) = (footage, watched) }
}

/// One sighting among all the notes. It keeps pointing at the same person when videos are added and everyone is sorted
/// out anew.
public struct Mention: Codable, Hashable, Sendable {
    public var footage: UUID
    public var glance: Int
    public var index: Int

    public init(footage: UUID, glance: Int, index: Int) { (self.footage, self.glance, self.index) = (footage, glance, index) }
}

/// Someone who shows up again and again.
public struct Person: Identifiable, Sendable {
    public var id: Int
    public var mentions: [Mention]
    /// From 0, surely grown up, to 1, surely a baby or a small child.
    public var youth: Double
    /// How much this footage is about them, from 0 to 1 for whoever it is about the most.
    public var weight: Double
    /// Where they can be recognised best.
    public var portrait: Mention
    /// The videos in which they hold the camera themselves.
    public var holds: Set<UUID> = []
}

/// Who is in the footage.
///
/// Nobody here has a name or is looked up anywhere. People are told apart by what they look like and where they were a
/// moment before, and two people seen at the same time are never taken for one.
public struct Cast: Sendable {
    /// The most important first.
    public private(set) var people: [Person] = []
    private var ids: [Mention: Int] = [:]

    public func person(_ m: Mention) -> Person? { ids[m].map { people[$0] } }

    private struct Track {
        var film: Int, mentions: [Mention], seen: [Seen], times: [Double]
        /// They hold the camera.
        var holds = false
        /// A few sightings from all along it, those with a face first.
        var samples: [Seen] {
            let faces = seen.filter { !($0.face?.looks.isEmpty ?? true) }, from = faces.count >= 3 ? faces : seen, n = min(6, from.count)
            return (0..<n).map { from[$0 * from.count / n] }
        }
        /// Judged from a face it counts for more than from a whole figure.
        var youth: (sum: Double, count: Double) {
            seen.reduce((0, 0)) { let w = $1.face != nil && $1.nearness > 0.3 ? 4.0 : 1; return ($0.0 + $1.youth * w, $0.1 + w) }
        }
    }

    public init(_ films: [Film]) {
        var tracks: [Track] = []
        for (f, film) in films.enumerated() { tracks += Self.tracks(film, f) }
        // A passer-by who shows up once and far away is nobody in particular, and nor is a back.
        func weight(_ t: Track) -> Double { t.seen.reduce(0) { $0 + $1.weight } }
        tracks = Array(tracks.filter { weight($0) > 0.05 }.sorted { weight($0) > weight($1) }.prefix(240))

        // Join the two groups that look most alike until none look alike enough.
        var groups = tracks.map { [$0] }
        func unlike(_ a: [Track], _ b: [Track]) -> Double {
            let glances = Set(a.flatMap(\.mentions).map { Mention(footage: $0.footage, glance: $0.glance, index: 0) })
            if b.contains(where: { $0.mentions.contains { glances.contains(Mention(footage: $0.footage, glance: $0.glance, index: 0)) } }) { return .infinity }
            var all: [Double] = []
            for x in a.flatMap(\.samples).prefix(12) { for y in b.flatMap(\.samples).prefix(12) { let d = x.unlike(y); if d.isFinite { all.append(d) } } }
            guard !all.isEmpty else { return .infinity }
            func youth(_ g: [Track]) -> Double { let y = g.map(\.youth).reduce((0, 0)) { ($0.0 + $1.sum, $0.1 + $1.count) }; return y.0 / max(y.1, 1) }
            // At arm's length a face changes with every move. But whoever held the camera last time probably does so now.
            let sameHand = a.contains(where: \.holds) && b.contains(where: \.holds)
            return all.reduce(0, +) / Double(all.count) + 0.35 * abs(youth(a) - youth(b)) - (sameHand ? 0.2 : 0)
        }
        var table = groups.indices.map { i in groups.indices.map { j in j < i ? unlike(groups[i], groups[j]) : .infinity } }
        while groups.count > 1 {
            var best = (0.63, 0, 0)
            for i in groups.indices { for j in 0..<i where table[i][j] < best.0 { best = (table[i][j], i, j) } }
            guard best.1 != best.2 else { break }
            let (i, j) = (best.1, best.2)
            groups[j] += groups[i]
            groups.remove(at: i)
            table.remove(at: i)
            for k in table.indices { table[k].remove(at: i) }
            for k in groups.indices where k != j { let d = unlike(groups[max(k, j)], groups[min(k, j)]); table[max(k, j)][min(k, j)] = d }
        }

        // Whoever holds the camera is near all the time, no matter what it is about. The others are measured among themselves.
        func sum(_ g: [Track], _ holds: Bool) -> Double { g.reduce(0) { $0 + ($1.holds == holds ? weight($1) : 0) } }
        let filmed = groups.map { sum($0, false) }, scale = max(filmed.max() ?? 0, 0.1 * (groups.map { sum($0, true) }.max() ?? 0), 1e-9)
        let weights = zip(groups, filmed).map { g, w in max(w / scale, g.contains(where: \.holds) ? 0.5 : 0) }, most = max(weights.max() ?? 1, 1e-9)
        var out: [Person] = []
        for (g, w) in zip(groups, weights) {
            let y = g.map(\.youth).reduce((0, 0)) { ($0.0 + $1.sum, $0.1 + $1.count) }, youth = y.0 / max(y.1, 1)
            func clear(_ s: Seen) -> Double { (s.face.map { 1 + $0.quality * 2 + min($0.size, 20) / 20 - $0.turned / 45 } ?? 0) + s.nearness }
            let all = g.flatMap { zip($0.mentions, $0.seen) }
            out.append(Person(id: 0, mentions: all.map(\.0), youth: youth, weight: w / most, portrait: all.max { clear($0.1) < clear($1.1) }!.0,
                              holds: Set(g.filter(\.holds).map { films[$0.film].footage.id })))
        }
        // Little ones first: it is mostly about them, even when a grown-up is in the picture just as much.
        out.sort { ($0.weight * (1 + 0.8 * $0.youth), $1.portrait.glance) > ($1.weight * (1 + 0.8 * $1.youth), $0.portrait.glance) }
        for i in out.indices { out[i].id = i; for m in out[i].mentions { ids[m] = i } }
        people = out
    }

    /// Follows everyone from one look around to the next.
    private static func tracks(_ film: Film, _ number: Int) -> [Track] {
        var done: [Track] = [], open: [Track] = []
        let holder = film.watched.holder(), held = holder.keys.sorted()
        if !held.isEmpty {
            let g = film.watched.glances
            done.append(Track(film: number, mentions: held.map { Mention(footage: film.footage.id, glance: $0, index: holder[$0]!) }, seen: held.map { g[$0].people[holder[$0]!] }, times: held.map { g[$0].time }, holds: true))
        }
        for (k, g) in film.watched.glances.enumerated() {
            let here = g.people.enumerated().filter { !$0.element.looks.isEmpty && holder[k] != $0.offset }
            var pairs: [(Double, Int, Int)] = []
            for (i, t) in open.enumerated() { for (j, s) in here.enumerated() {
                let near = t.seen.suffix(3).map { $0.unlike(s.element) }.min()!, last = t.seen[t.seen.count - 1]
                let cost = near + 0.2 * min(1, last.bust.spot.away(from: s.element.bust.spot) / 60) + 0.1 * abs(log(last.height / s.element.height))
                    + (last.face != nil && s.element.face != nil ? 0.35 : 0.1) * abs(last.youth - s.element.youth)
                if cost < 0.78 { pairs.append((cost, i, j)) }
            } }
            var (takenTracks, takenSeen) = (Set<Int>(), Set<Int>())
            for (_, i, j) in pairs.sorted(by: { $0.0 < $1.0 }) where !takenTracks.contains(i) && !takenSeen.contains(j) {
                takenTracks.insert(i)
                takenSeen.insert(j)
                open[i].mentions.append(Mention(footage: film.footage.id, glance: k, index: here[j].offset))
                open[i].seen.append(here[j].element)
                open[i].times.append(g.time)
            }
            for (j, s) in here.enumerated() where !takenSeen.contains(j) {
                open.append(Track(film: number, mentions: [Mention(footage: film.footage.id, glance: k, index: s.offset)], seen: [s.element], times: [g.time]))
            }
            // Out of sight for three looks around: they may come back, but where they were says nothing any more.
            let (gone, still) = (open.filter { $0.mentions.last!.glance < k - 2 }, open.filter { $0.mentions.last!.glance >= k - 2 })
            done += gone
            open = still
        }
        return done + open
    }
}
