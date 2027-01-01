import Foundation
import Testing
@testable import TolehCore

/// Which video comes first, and what happens to the shots when they change places.
@Suite struct OrderTests {
    @Test func theNameSaysWhenItWasFilmed() throws {
        func parts(_ name: String) -> [Int]? {
            Footage.filmed(name: name).map { let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0); return [c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!] }
        }
        #expect(parts("VID_20250614_101530_00_003.insv") == [2025, 6, 14, 10, 15, 30])
        #expect(parts("20240229_235959.mp4") == [2024, 2, 29, 23, 59, 59] && parts("PXL_20250101_000000123.mp4") == nil && parts("trip 2025-1-2.mp4") == nil)
        // No such day, no such hour, and numbers that are something else.
        for name in ["VID_20251314_101530_00_003.insv", "VID_20250229_120000.insv", "VID_20250614_251530.insv", "GS010123.mp4", "", "12345678_123456.mp4", "120250614_101530.mp4"] { #expect(parts(name) == nil, "\(name)") }
    }

    @Test func whatWasFilmedFirstComesFirst() {
        func sorted(_ all: [String]) -> [String] { all.inTimeOrder(Footage.filmed(name:)) { $0 } }
        let a = "VID_20250601_174500_00_041.insv", b = "VID_20250614_091205_00_001.insv", c = "VID_20250614_093440_00_002.insv", d = "VID_20250614_101530_00_003.insv"
        #expect(sorted([d, c, b, a]) == [a, b, c, d] && sorted([b, a]) == [a, b] && sorted([]) == [])
        // A long recording in several files, and files that don't say.
        let parts = ["VID_20250614_101530_00_010.insv", "VID_20250614_101530_00_009.insv"]
        #expect(sorted(["export 2.mp4", parts[0], "export 1.mp4", parts[1], a]) == [a, parts[1], parts[0], "export 2.mp4", "export 1.mp4"])
    }

    /// Two shots of each of three videos.
    static func project(_ change: (inout Project) -> Void = { _ in }) -> Project {
        let f = (0..<3).map { Footage(name: "\($0).insv", duration: 60, frameRate: 25, hasMotion: true) }
        var p = Project(name: "Trip", footage: f)
        p.clips = f.flatMap { [Clip(footage: $0.id, start: 5, end: 8), Clip(footage: $0.id, start: 20, end: 24)] }
        change(&p)
        return p
    }

    @Test func shotsGoAlongWithTheirVideos() {
        var p = Self.project()
        let f = p.footage.map(\.id), c = p.clips
        p.arrange([f[2], f[0], f[1]])
        #expect(p.footage.map(\.id) == [f[2], f[0], f[1]] && p.clips == [c[4], c[5], c[0], c[1], c[2], c[3]])
        // Shots of one video that you put the other way round stay that way.
        p.clips = [c[5], c[0], c[4], c[2]]
        p.arrange([f[0], f[1], f[2]])
        #expect(p.clips == [c[0], c[2], c[5], c[4]])
        // Videos that aren't mentioned go to the end, and unknown ones do no harm.
        p.arrange([UUID(), f[2]])
        #expect(p.footage.map(\.id) == [f[2], f[0], f[1]])
        let same = p
        p.arrange(p.footage.map(\.id))
        #expect(p == same)
    }

    /// Before there is a draft, there are only whole videos in a row. A draft shows them in the order they are in.
    @Test func wholeVideosSayWhatComesFirst() {
        var p = Project(name: "Trip")
        let f = (0..<3).map { Footage(name: "\($0).insv", duration: 60, frameRate: 25, hasMotion: true) }, c = f.map { p.add($0) }
        p.move(c[2], before: 0)
        #expect(p.clips.map(\.id) == [c[2], c[0], c[1]] && p.footage.map(\.id) == [f[2].id, f[0].id, f[1].id])
        p.move(c[2], before: 3)
        #expect(p.clips.map(\.id) == c && p.footage.map(\.id) == f.map(\.id))
        // The same video twice: each goes where you put it.
        let again = p.add(f[0])
        p.move(again, before: 1)
        #expect(p.clips.map(\.id) == [c[0], again, c[1], c[2]])
        p.move(again, before: 3)
        #expect(p.clips.map(\.id) == [c[0], c[1], again, c[2]])
        p.move(c[0], before: 4)
        #expect(p.clips.map(\.id) == [c[1], again, c[2], c[0]] && p.footage.map(\.id) == [f[1].id, f[0].id, f[2].id])
        // A piece of one is a shot, and says nothing about the videos.
        p.clips[0].end = 20
        let was = p.footage
        p.move(p.clips[0].id, before: 4)
        #expect(p.footage == was && p.clips.map(\.id) == [again, c[2], c[0], c[1]])
    }

    @Test func nothingHappensToShotsMadeByHand() {
        var p = Self.project()
        let was = p
        p.move(p.clips[0].id, before: 4)
        let moved = p.clips
        p.settle(after: was)
        #expect(p.clips == moved)
    }

    // MARK: In a draft

    static let films = FlightTests.films(), cast = Cast(films)

    static func draft(_ wishes: Wishes, _ song: Song? = nil, _ films: [Film] = films, _ cast: Cast = cast) -> (Project, Director) {
        let d = Director(films, cast, wishes, .wide)
        var p = Project(name: "Trip", shape: .wide, footage: films.map(\.footage))
        p.clips = p.footage.map { Clip(footage: $0.id, start: 0, end: $0.duration) }
        if let song { p.play(song) }
        let old = p
        var clips = d.draft(to: p.music, landing: p.landing).enumerated().map { d.clip($1, number: $0)! }
        for (i, j) in d.joins(clips).enumerated() { clips[i].join = j }
        p.use(clips, for: wishes)
        p.settle(after: old)
        return (p, d)
    }

    /// What must hold for a draft in which shots changed places.
    static func check(_ p: Project, after old: Project, _ about: String) {
        let flights = p.clips.compactMap { $0.take?.flight }, n = p.clips.count
        #expect(flights.count == n && flights.first == .land && flights.dropFirst().allSatisfy { $0 != .land }, "\(about): \(flights)")
        #expect(n < 3 || [.soar, .rise].contains(flights.last!), "\(about): \(flights)")
        #expect(zip(flights, flights.dropFirst()).allSatisfy { $0 != $1 }, "\(about): \(flights)")
        #expect(p.clips[0].path.aim(at: p.clips[0].start).fov > 250 && p.landing > 1.3, "\(about)")
        #expect(p.isInTime, "\(about)")
        for (i, c) in p.clips.enumerated() {
            #expect(abs(c.keys.first!.time - c.start) < 1e-6 && abs(c.keys.last!.time - c.end) < 1e-6 && c.length > 1.2 && c.start >= 0 && c.end <= p.footage(of: c)!.duration + 1e-9, "\(about), shot \(i)")
            // Nothing shows twice, but for a few frames where two shots were one before and each has to reach a beat of its own now.
            let slack = p.music == nil ? 1e-6 : 0.3
            for o in p.clips where o.id != c.id && o.footage == c.footage { #expect(o.end <= c.start + slack || o.start >= c.end - slack, "\(about), shot \(i): \(c.start)–\(c.end), \(o.start)–\(o.end)") }
        }
        #expect(abs(p.duration - old.duration) < 2.5, "\(about): \(old.duration) → \(p.duration)")
        if let w = p.wishes { #expect(p.clips.dropFirst().first?.join == w.joins(p.clips).dropFirst().first, "\(about)") }
    }

    @Test(arguments: [nil, 84.0, 100, 124, 174], Wishes.Feel.allCases) func movedShotsStillMakeAVideo(_ tempo: Double?, _ feel: Wishes.Feel) {
        var kept = 0, all = 0
        for length in [15.0, 30] { for round in 0..<2 {
            let (p, d) = Self.draft(Wishes(length: length, feel: feel, round: round), tempo.map { .steady($0) }), n = p.clips.count
            for i in 0..<n { for to in 0...n where to != i && to != i + 1 { for director in [d, nil] {
                var q = p
                q.move(p.clips[i].id, before: to)
                let order = q.clips.map(\.id)
                q.settle(after: p, by: director)
                #expect(q.clips.map(\.id) == order)
                Self.check(q, after: p, "\(length) s, round \(round), \(i) to \(to)\(director == nil ? " without a director" : "")")
                // Most of them still move as they did.
                all += n
                kept += q.clips.count { c in p.clips.first { $0.id == c.id }?.take?.flight == c.take?.flight }
                // Nothing more happens by itself.
                let calm = q
                q.settle(after: q, by: director)
                #expect(q == calm)
            } } }
        } }
        #expect(kept * 10 > all * 6, "\(kept) of \(all) flights stayed")
    }

    @Test(arguments: [nil, 100.0]) func movedVideosStillMakeAVideo(_ tempo: Double?) {
        let (p, d) = Self.draft(Wishes(length: 30, feel: .lively), tempo.map { .steady($0) }), f = p.footage.map(\.id)
        for order in [[0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            var q = p
            q.arrange(order.map { f[$0] })
            q.settle(after: p, by: d)
            Self.check(q, after: p, "\(order)")
            #expect(q.clips.map { c in order.firstIndex(of: f.firstIndex(of: c.footage)!)! } == q.clips.map { c in order.firstIndex(of: f.firstIndex(of: c.footage)!)! }.sorted())
        }
    }

    /// The shot that begins the video is taken out, put in, or replaced by another one.
    @Test func itAlwaysBeginsAndEndsWell() throws {
        for tempo in [nil, 110.0] {
            let (p, d) = Self.draft(Wishes(length: 30, feel: .lively), tempo.map { .steady($0) }), n = p.clips.count
            var q = p
            q.delete(p.clips[0].id)
            q.settle(after: p, by: d)
            Self.check(q, after: { var o = p; o.clips.removeFirst(); return o }(), "without the first")
            q = p
            q.delete(p.clips[n - 1].id)
            q.settle(after: p, by: d)
            Self.check(q, after: { var o = p; o.clips.removeLast(); return o }(), "without the last")
            // Another moment, in front of it and instead of it.
            let more = d.others(besides: p.clips.map { (footage: $0.footage, range: $0.start...$0.end) }), early = try #require(more.first { $0.footage == p.clips[0].footage })
            var first = try #require(d.clip(early))
            first.take?.flight = .swing
            q = p
            q.clips.insert(first, at: 0)
            q.settle(after: p, by: d)
            Self.check(q, after: { var o = p; o.clips.insert(first, at: 0); return o }(), "another one in front")
            q = p
            q.clips[0] = first
            q.settle(after: p, by: d)
            Self.check(q, after: { var o = p; o.clips[0] = first; return o }(), "another one instead")
        }
    }

    @Test func whatYouChangedByHandGoesAlong() throws {
        let (p, d) = Self.draft(Wishes(length: 30, feel: .lively))
        // The second shot looks where you want it to. It begins the video like that, and the planet doesn't come after it.
        var q = p
        q.clips[1].setAim(Aim(yaw: 10, pitch: 5, fov: 90), at: q.clips[1].start + 1, reach: 0.02)
        q.settle(after: p, by: d)
        #expect(q.clips[1].take?.flight == nil)
        let mine = q.clips[1], before = q
        q.move(mine.id, before: 0)
        q.settle(after: before, by: d)
        #expect(q.clips[0].keys == mine.keys && q.clips[0].still == mine.still && q.clips.allSatisfy { $0.take?.flight != .land })
        // Nor does a first shot that you changed turn into something else.
        var r = p
        r.clips[0].setAim(Aim(yaw: 10, pitch: 5, fov: 90), at: r.clips[0].start + 2.5, reach: 0.02)
        r.settle(after: p, by: d)
        let old = r, first = r.clips[0]
        r.move(first.id, before: 3)
        r.settle(after: old, by: d)
        #expect(r.clips[2].keys == first.keys && r.clips[0].take?.flight != .land)
        // A transition that you chose stays with its shot.
        var s = p
        for i in s.clips.indices { s.clips[i].join = .roll }
        let rolled = s
        s.move(s.clips[1].id, before: 4)
        s.settle(after: rolled, by: d)
        #expect(s.clips.allSatisfy { $0.join == .roll })
    }

    /// Nobody asked for a planet, or a whole new draft came in.
    @Test func noPlanetComesUninvited() {
        let (p, d) = Self.draft(Wishes(length: 30, feel: .lively, planet: false)), (other, _) = Self.draft(Wishes(length: 30, feel: .calm))
        var q = p
        q.move(p.clips[2].id, before: 0)
        q.settle(after: p, by: d)
        #expect(q.clips.allSatisfy { $0.take?.flight != .land && $0.take?.flight != .rise } && q.clips.count == p.clips.count)
        var r = other
        r.use(p.clips, for: p.wishes!)
        r.settle(after: other, by: d)
        #expect(r.clips.map { $0.take?.flight } == p.clips.map { $0.take?.flight })
        // Split and copied shots stay as they were.
        var s = other
        s.split(at: 1.5)
        s.settle(after: other, by: d)
        #expect(s.clips.dropFirst(2).map(\.take) == other.clips.dropFirst().map(\.take) && s.clips.dropFirst(2).map(\.join) == other.clips.dropFirst().map(\.join))
        var t = other
        t.duplicate(other.clips[other.clips.count - 1].id)
        t.settle(after: other, by: d)
        #expect(t.clips.map { $0.take?.flight } == other.clips.map { $0.take?.flight } + [other.clips.last!.take!.flight])
    }

    /// Near to one or two at a time, there are only keyframes to go by.
    @Test(arguments: [nil, 100.0], Wishes.Feel.allCases) func closeOnesToo(_ tempo: Double?, _ feel: Wishes.Feel) {
        let (p, d) = Self.draft(Wishes(length: 30, feel: feel, view: .close), tempo.map { .steady($0) }), n = p.clips.count
        func fov(_ c: Clip, _ t: Double) -> Double { c.path.aim(at: t).fov }
        #expect(fov(p.clips[0], p.clips[0].start) > 250 && fov(p.clips[n - 1], p.clips[n - 1].end) > 250)
        for (i, to) in [(0, 2), (0, n), (1, 0), (n - 1, 0), (n - 1, 1), (2, 0), (1, n)] { for director in [d, nil] {
            var q = p
            q.move(p.clips[i].id, before: to)
            q.settle(after: p, by: director)
            let about = "\(i) to \(to): \(q.clips.map { "\(($0.length * 100).rounded() / 100) \(fov($0, $0.start).rounded())→\(fov($0, $0.end).rounded())" })"
            #expect(q.isInTime && fov(q.clips[0], q.clips[0].start) > 250 && fov(q.clips[n - 1], q.clips[n - 1].end) > 250, "\(about)")
            for (k, c) in q.clips.enumerated() {
                #expect(k == 0 || fov(c, c.start) < 200, "\(about)")
                #expect(k == n - 1 || fov(c, c.end) < 200, "\(about)")
                #expect(c.take?.fromPlanet == (k == 0) && c.take?.toPlanet == (k == n - 1), "\(about)")
            }
            #expect(abs(q.duration - p.duration) < 2.5, "\(about)")
        } }
    }

    /// Four short videos and fifteen seconds: each of them gets one shot.
    @Test func noVideoIsLeftOut() {
        for view in Wishes.View.allCases { for feel in Wishes.Feel.allCases { for (count, length) in [(4, 15.0), (3, 15), (5, 30), (7, 30), (9, 60), (12, 60)] {
            // One of them is far better than the others.
            let films = (0..<count).map { n in World.outing { if n == count - 1 { $0.beauty = { _ in 0.6 }; $0.laughs = 3...12 } }.film("\(n).insv", duration: 12 + Double(n % 3) * 5, seed: UInt64(n) + 30) }, cast = Cast(films)
            for round in 0..<3 {
                let d = Director(films, cast, Wishes(length: length, feel: feel, view: view, round: round), .wide), t = d.draft(), have = Set(t.map(\.footage)).count
                DirectorTests.check(t, films, d)
                // Where a shot takes longer, fewer of them fit.
                let shortest = view == .wide ? feel == .calm ? 4.0 : 3 : feel == .calm ? 3.5 : 2
                if Double(count) * shortest < length - 1.5 { #expect(have == count, "\(count) videos, \(length) s, \(view) \(feel), round \(round): \(have) of them, \(DirectorTests.length(t)) s") }
                #expect(abs(DirectorTests.length(t) - length) < length * 0.16 + 1.6, "\(count) videos, \(length) s, \(view) \(feel), round \(round): \(DirectorTests.length(t)) s")
            }
        } } }
    }
}
