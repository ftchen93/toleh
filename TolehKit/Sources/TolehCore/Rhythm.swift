import Foundation

/// Puts the cuts of a video on the beat of its music.
///
/// Every shot gets a little longer or shorter for it. Which one by how much is decided for all of them together: moving one
/// cut moves all that follow.
public enum Rhythm {
    /// A shot, as far as its cuts matter.
    public struct Shot: Hashable, Sendable {
        public var footage: UUID
        /// The part that shows, in seconds into the footage.
        public var start: Double
        public var end: Double
        public var speed: Double
        /// How long the footage is, and a single frame of it.
        public var whole: Double
        public var frame: Double
        /// It has to go on beginning, or ending, with the same picture. The first one is an order, the second one a wish.
        public var keepsStart: Bool
        public var keepsEnd: Bool
        /// How long it has to be seen at least, in seconds of the finished video.
        public var shortest: Double

        public init(footage: UUID, start: Double, end: Double, speed: Double = 1, whole: Double, frame: Double, keepsStart: Bool = false, keepsEnd: Bool = false, shortest: Double = 0.5) {
            (self.footage, self.start, self.end, self.speed, self.whole, self.frame, self.keepsStart, self.keepsEnd, self.shortest) = (footage, start, end, speed, whole, frame, keepsStart, keepsEnd, shortest)
        }

        /// Seconds in the finished video.
        public var length: Double { (end - start) / speed }
    }

    /// Goes on in the footage right where the shot before ended. The cut between them can move, but there is only the one.
    static func goesOn(_ a: Shot, _ b: Shot) -> Bool { a.footage == b.footage && abs(b.start - a.end) < 0.1 }

    /// When a new picture shows that is meant to come with this beat. A picture that comes a little too early looks right, one
    /// that comes too late looks wrong.
    static func picture(for beat: Double, _ frame: Double) -> Double { (beat / frame + 0.4).rounded(.down) * frame }

    /// How much a cut costs at each kind of moment.
    private static func price(_ m: Music.Mark, _ isFree: Bool) -> Double {
        let k = m.kind.rawValue
        return isFree ? [3.5, 1.6, 0.6, 0.25, 0][k] - 0.5 * m.news : [0.3, 0.5, 0.2, 0.1, 0][k] - 0.05 * m.news
    }

    /// Without a beat for longer than this, as before the song comes in, a cut can be anywhere in between.
    static let silence = 1.2
    /// But not as near to a beat as this. It would look like a miss.
    static let near = 0.3
    /// What a miss costs. More than any stretching, so that it only happens where nothing else is possible.
    private static let miss = 6.0

    /// A moment that a cut could be at, and what that costs.
    private struct Place { var time: Double, price: Double }

    /// Everywhere that a cut could be, in order.
    /// - Parameter misses: whether that includes everything between the beats.
    private static func places(for shots: [Shot], _ marks: [Music.Mark], _ frame: Double, _ isFree: Bool, misses: Bool) -> [Place] {
        var cuts: [Double] = [], at = 0.0
        for s in shots { at += s.length; cuts.append(at) }
        var out = marks.map { Place(time: picture(for: $0.time, frame), price: price($0, isFree)) }, last: Double?
        for t in marks.map(\.time) + [at + 10] {
            let from = last ?? 0, isSilent = t - from > silence
            if isSilent || misses {
                // Where a cut is now is as good as anywhere, and it needn't move.
                for x in Array(stride(from: from + 0.1, to: t - 0.05, by: 0.1)) + cuts where x > from + 0.05 && x < t - 0.05 {
                    let isFine = isSilent && x - (last ?? -1) >= near && t - x >= near
                    if isFine || misses { out.append(Place(time: x, price: isFine ? price(Music.Mark(x, .none), isFree) : miss)) }
                }
            }
            last = t
        }
        return out.sorted { $0.time < $1.time }
    }

    /// Shots of the same footage that follow each other without a gap.
    private struct Run {
        var shots: Range<Int>
        /// Footage that is left in front of them and after them, in seconds of the finished video.
        var before: Double, after: Double
        /// When each of them ends, counted from the beginning of the first.
        var ends: [Double]
        var length: Double { ends[ends.count - 1] }
    }

    private static func runs(_ shots: [Shot]) -> [Run] {
        var out: [Run] = [], a = 0
        while a < shots.count {
            var b = a + 1
            while b < shots.count, goesOn(shots[b - 1], shots[b]) { b += 1 }
            let (first, last) = (shots[a], shots[b - 1])
            // Two neighbours share what lies between them. Nothing gets shown twice.
            let before = a > 0 && shots[a - 1].footage == first.footage && shots[a - 1].end <= first.start ? (first.start - shots[a - 1].end) / 2 : first.start
            let after = b < shots.count && shots[b].footage == last.footage && shots[b].start >= last.end ? (shots[b].start - last.end) / 2 : last.whole - last.end
            var at = 0.0
            out.append(Run(shots: a..<b, before: first.keepsStart ? 0 : max(0, before - first.frame) / first.speed, after: max(0, after - last.frame) / last.speed, ends: shots[a..<b].map { at += $0.length; return at }))
            a = b
        }
        return out
    }

    /// The same shots with their cuts on the beat.
    ///
    /// A shot can make that impossible: one that is over before the next beat comes, with none of its footage left. Then it is
    /// that one which misses, and all the others don't. Nil when there is no way at all.
    /// - Parameters:
    ///   - marks: where a cut would fit, for a while longer than the video lasts now.
    ///   - frame: how long a picture of the finished video shows.
    ///   - isFree: for a new draft. Shots may then get a good deal longer or shorter, to end where a bar does.
    public static func fit(_ shots: [Shot], to marks: [Music.Mark], frame: Double, isFree: Bool = false) -> [Shot]? {
        guard !marks.isEmpty, shots.count > 1 || isFree, !shots.isEmpty else { return nil }
        return fit(shots, marks, frame, isFree, misses: false) ?? fit(shots, marks, frame, isFree, misses: true)
    }

    private static func fit(_ shots: [Shot], _ marks: [Music.Mark], _ frame: Double, _ isFree: Bool, misses: Bool) -> [Shot]? {
        let all = places(for: shots, marks, frame, isFree, misses: misses), runs = runs(shots), count = shots.count
        // Every cut stays within a few seconds of where it was. The last one is the end of the video.
        var windows: [Range<Int>] = [], at = 0.0
        for (k, s) in shots.enumerated() {
            at += s.length
            let reach = min(misses ? 2 : 6, max(1.5, 0.6 * at)), a = all.firstIndex { $0.time >= at - reach } ?? all.count, b = all.firstIndex { $0.time > at + reach } ?? all.count
            guard a < b || k == count - 1 else { return nil }
            windows.append(a..<max(a, b))
        }
        func time(_ k: Int, _ i: Int) -> Double { k < 0 ? 0 : all[windows[k].lowerBound + i].time }
        func size(_ k: Int) -> Int { k < 0 ? 1 : windows[k].count }
        func off(_ is: Double, _ wish: Double) -> Double { let d = (`is` - wish) / (isFree ? 0.22 * wish + 0.35 : 0.3); return d * d }

        /// For each cut and each place it could be, and each place where its run could begin: what it all costs up to there,
        /// and where the cut before it is.
        var costs: [[Double]] = [], from: [[Int]] = []
        /// The same for the end of each run, wherever that began.
        var done = [0.0], begun: [[Int]] = []
        /// What the end of the video costs, and which cuts lead there. An end that isn't on a beat is no trouble.
        var best: (cost: Double, end: Int?, before: Int, run: Int)?
        for run in runs {
            let b = run.shots.lowerBound - 1, starts = size(b)
            for k in run.shots {
                let s = shots[k], isFirst = k == run.shots.lowerBound, isLast = k == count - 1, wish = s.length, place = run.ends[k - run.shots.lowerBound], least = min(s.shortest, s.length) - (misses ? 0.1 : 0)
                var now = [Double](repeating: .infinity, count: max(1, size(k)) * starts), back = [Int](repeating: 0, count: now.count)
                for r in 0..<starts {
                    let begin = time(b, r)
                    for p in isFirst ? r..<(r + 1) : 0..<size(k - 1) {
                        let sum = isFirst ? done[r] : costs[k - 1][p * starts + r], was = isFirst ? begin : time(k - 1, p)
                        guard sum.isFinite else { continue }
                        if isLast {
                            // The same picture at the end as before, or a shot as long as it was.
                            let long = isFree ? wish : run.length - (was - begin)
                            if long >= max(0, least) - 1e-6, was + long - begin <= run.length + run.before + run.after + 1e-6 {
                                let c = sum + (isFree ? 0.5 : 0) + off(long, wish)
                                if c < best?.cost ?? .infinity { best = (c, nil, p, r) }
                            }
                            if !isFree { continue }
                        }
                        for i in 0..<size(k) {
                            let t = time(k, i), long = t - was
                            guard long >= max(0, least) - 1e-6, t - begin <= run.length + run.before + run.after + 1e-6 else { continue }
                            let c = sum + off(long, wish) + (isFirst ? 0 : off(t - begin, place)) + all[windows[k].lowerBound + i].price * (isLast ? 0.5 : 1)
                            if isLast { if c < best?.cost ?? .infinity { best = (c, i, p, r) } } else if c < now[i * starts + r] { (now[i * starts + r], back[i * starts + r]) = (c, p) }
                        }
                    }
                }
                costs.append(now)
                from.append(back)
            }
            let k = run.shots.upperBound - 1
            guard k < count - 1 else { break }
            let ways = (0..<size(k)).map { i in (0..<starts).min { costs[k][i * starts + $0] < costs[k][i * starts + $1] }! }
            begun.append(ways)
            done = ways.enumerated().map { i, r in costs[k][i * starts + r] }
        }
        guard let best else { return nil }

        // Back from the end to the beginning.
        var cuts = [Double?](repeating: nil, count: count)
        cuts[count - 1] = best.end.map { time(count - 1, $0) }
        var (i, r, n) = (best.before, best.run, runs.count - 1)
        for k in stride(from: count - 2, through: 0, by: -1) {
            if k + 1 == runs[n].shots.lowerBound {
                // `i` is where this run begins, which is where the one before ends.
                n -= 1
                r = begun[n][i]
            }
            cuts[k] = time(k, i)
            i = from[k][i * size(runs[n].shots.lowerBound - 1) + r]
        }
        return place(shots, runs, cuts, isFree)
    }

    /// Finds the footage for shots that are to end at these moments.
    private static func place(_ shots: [Shot], _ runs: [Run], _ cuts: [Double?], _ isFree: Bool) -> [Shot] {
        var out = shots, at = 0.0
        for run in runs {
            let (a, b) = (run.shots.lowerBound, run.shots.upperBound - 1), first = shots[a], begin = at
            func snap(_ t: Double) -> Double { ((t / first.frame).rounded() * first.frame).clamped(0...first.whole) }
            // Without a moment to end at, it ends as it did.
            let end = cuts[b] ?? (isFree ? at + (cuts[a..<b].last.flatMap { $0 }.map { $0 - at } ?? 0) + shots[b].length : at + run.length)
            let more = end - begin - run.length
            // What a shot is about is in its middle. So it gets longer, or shorter, at both ends.
            var front = more / 2
            if first.keepsStart { front = 0 } else if shots[b].keepsEnd { front = more }
            if more > 0 {
                front = min(front, run.before)
                front = max(front, more - run.after)
                if first.keepsStart { front = 0 }
            }
            /// Leaves a picture at least for every shot from this one on.
            func room(_ k: Int) -> Double { max(0, first.whole - Double(b - k + 1) * first.frame) }
            var from = min(abs(front) < 1e-9 ? first.start : snap(first.start - front * first.speed), room(a))
            for k in a...b {
                let s = shots[k], until = k == b ? end : cuts[k]!
                out[k].start = from
                out[k].end = min(k == b ? s.whole : room(k + 1), max(from + s.frame, snap(from + (until - at) * s.speed)))
                at += out[k].length
                from = out[k].end
            }
        }
        return out
    }
}

// MARK: The project and its song

extension Project {
    /// How long the view takes to come down from the tiny planet at the beginning, in seconds. Zero when it doesn't begin there.
    ///
    /// That is when it has arrived. But a planet that whirls round is let go of at one moment, and falls. That one counts then.
    public var landing: Double {
        guard let c = clips.first, c.path.aim(at: c.start).fov > 200, let k = c.keys.firstIndex(where: { $0.time > c.start && $0.aim.fov <= 230 }), c.keys[k].time < c.end else { return 0 }
        let t = (c.keys[k > 0 && c.keys[k].aim.fov > 200 ? k - 1 : k].time - c.start) / c.speed
        return t < 8 ? t : 0
    }

    /// How long a picture of the finished video shows.
    var frame: Double {
        var rate = clips.first.flatMap(footage(of:))?.frameRate ?? 30
        while rate > 61 { rate /= 2 }
        return 1 / rate
    }

    /// Whether every cut comes with a beat, as far as whole frames allow.
    public var isInTime: Bool { misses == 0 }

    /// How many cuts don't, although there is a beat nearby.
    var misses: Int {
        guard let music, music.isLeading else { return 0 }
        let marks = music.marks(duration, beyond: 1).map(\.time), frame = frame
        var at = 0.0, count = 0
        for i in clips.indices.dropLast() {
            at += clips[i].length
            let slack = 0.55 * max(frame, (footage(of: clips[i])?.frame ?? frame) / clips[i].speed)
            let k = marks.partitioningIndex { $0 > at }, before = k > 0 ? marks[k - 1] : nil, after = k < marks.count ? marks[k] : nil
            guard let next = [before, after].compactMap({ $0 }).min(by: { abs($0 - at) < abs($1 - at) }) else { continue }
            if (after ?? .infinity) - (before ?? 0) > Rhythm.silence, abs(next - at) > Rhythm.near - slack { continue }
            if abs(Rhythm.picture(for: next, frame) - at) > slack { count += 1 }
        }
        return count
    }

    /// Whole videos in a row, with nothing done to them yet.
    public var isUncut: Bool { clips.allSatisfy { c in footage(of: c).map { c.start == 0 && c.end == $0.duration && c.speed == 1 } ?? true } }

    /// Puts the cuts on the beat of the song, as far as the clips allow. Changes nothing when they are on it already, or when
    /// they are not meant to be.
    public mutating func keepTime() {
        guard let music, music.isLeading, clips.count > 1, !isUncut else { return }
        var off = misses
        // A video that gets a little longer for it may need the song to go round, which changes the beats at its end. And a
        // first clip that gets longer may only then begin with the planet.
        for _ in 0..<4 where off > 0 {
            let before = duration, pieces = music.pieces(before), landing = landing, frame = frame
            let shots = clips.enumerated().compactMap { i, c -> Rhythm.Shot? in
                guard let f = footage(of: c) else { return nil }
                let isDown = i == 0 && landing > 0, rises = i == clips.count - 1 && c.path.aim(at: c.end).fov > 200
                // A flight fits any part of the footage, as long as there is time for it.
                if let flight = c.take?.flight { return Rhythm.Shot(footage: c.footage, start: c.start, end: c.end, speed: c.speed, whole: f.duration, frame: f.frame, shortest: isDown ? landing + 1.3 : 0.8 * flight.shortest) }
                return Rhythm.Shot(footage: c.footage, start: c.start, end: c.end, speed: c.speed, whole: f.duration, frame: f.frame, keepsStart: isDown, keepsEnd: rises, shortest: isDown ? landing + 0.7 : 0.4)
            }
            guard shots.count == clips.count, let new = Rhythm.fit(shots, to: music.marks(before, beyond: 12), frame: frame) else { return }
            let old = clips
            for i in clips.indices { (clips[i].start, clips[i].end) = (new[i].start, new[i].end) }
            // If only the very end is too long for the song, the video ends with it.
            if let p = pieces.last, let last = clips.last, let f = footage(of: last), duration > before {
                let over = duration - (p.at + music.song.duration - p.from)
                if over > 0, over < 3, last.length - over > 1 { clips[clips.count - 1].end = max(last.start + f.frame, f.snap(last.end - over * last.speed - f.frame)) }
            }
            // What can't be helped stays as it is, and so does everything around it.
            let left = misses
            guard left < off else { clips = old; return }
            off = left
        }
    }

    /// Whether the cuts are where they are in the other one, under the same part of the same song.
    public func isCut(like o: Project) -> Bool {
        clips.count == o.clips.count && zip(clips, o.clips).allSatisfy { $0.id == $1.id && $0.start == $1.start && $0.end == $1.end && $0.speed == $1.speed }
            && music?.song.id == o.music?.song.id && music?.from == o.music?.from && music?.leads == o.music?.leads
    }

    /// Lets a clip end on the nearest beat. For while somebody pulls at one of its edges.
    /// - Parameter isStart: whether it is the front one.
    public mutating func endOnBeat(_ id: Clip.ID, byStart isStart: Bool) {
        guard let music, music.isLeading, let i = index(of: id), i < clips.count - 1 else { return }
        let c = clips[i], at = begins(i), end = at + c.length
        guard let mark = music.marks(duration, beyond: 2).map(\.time).filter({ $0 > at + 0.15 }).min(by: { abs($0 - end) < abs($1 - end) }), abs(mark - end) < 1.2 else { return }
        let long = (Rhythm.picture(for: mark, frame) - at) * c.speed
        if isStart { trim(id, start: c.end - long) } else { trim(id, end: c.start + long) }
    }

    /// Puts this song under the video, from the part of it that suits best.
    /// - Parameter lasting: how long the video is going to be, if it won't stay as it is.
    public mutating func play(_ song: Song, lasting: Double? = nil) {
        var new = Music(song)
        // Another song keeps how loud you wanted it.
        if let old = music { (new.volume, new.own, new.givesWay, new.leads) = (old.volume, old.own, old.givesWay, old.leads) }
        music = new
        // The planet turns to this song now.
        fly()
        let landing = landing
        if let part = song.parts(max(5, (lasting ?? duration) - landing)).first { music?.put(part, at: landing) } else { music?.from = song.start }
        keepTime()
        fly()
    }

    /// The good parts of the song, as moments that the view could come down on.
    public var parts: [Double] { music?.parts(max(5, duration - landing)) ?? [] }

    /// Goes on to the next good part of the song.
    public mutating func playAnotherPart() {
        let landing = landing, all = parts
        guard let now = music.map({ $0.from + landing }) else { return }
        guard !all.isEmpty else { return }
        let i = all.firstIndex { abs($0 - now) < 0.3 }.map { ($0 + 1) % all.count } ?? 0
        music?.put(all[i], at: landing)
        keepTime()
        fly()
    }

    /// Moves the song under the video. It stays in step: the view comes down on the beginning of a bar.
    public mutating func play(from moment: Double) {
        guard let m = music else { return }
        let landing = landing, at = moment + landing, bars = m.song.bars.map { m.song.beats[$0] }
        music?.from = m.song.hasBeat ? (bars.min { abs($0 - at) < abs($1 - at) } ?? at) - landing : moment.clamped(0...max(0, m.song.duration - 1))
        keepTime()
        fly()
    }
}
