import Foundation
import Testing
@testable import TolehCore

extension Song {
    /// A song that keeps time, quiet at first and then all there.
    static func steady(_ tempo: Double = 120, meter: Int = 4, length: Double = 150, from: Double = 0.4, wobble: Double = 0, busy: (Double) -> Double = { $0 < 40 ? 0.3 : 0.95 }) -> Song {
        var beats: [Double] = [], t = from
        while t < length - 1 { beats.append(t); t += 60 / tempo * (1 + wobble * sin(t / 7)) }
        let bars = Array(stride(from: 0, to: beats.count, by: meter)), full = beats.map(busy)
        let news = bars.map { b in b == 0 ? 0 : min(1, abs(full[b] - full[b - 1]) * 1.5) }
        return Song(name: "Song", duration: length, beats: beats, bars: bars, sureness: 0.95, fullness: full, news: news, levels: Data(repeating: 128, count: Int(length / Song.fine)))
    }
}

@Suite struct MusicTests {
    let a = Footage(name: "A.insv", duration: 200, frameRate: 30000.0 / 1001, hasMotion: true)
    let b = Footage(name: "B.mp4", duration: 60, frameRate: 25)

    /// Clips one after the other, some of them right where the last one ended.
    func project(_ d: inout Dice, count: Int, feature: Double = 0.3) -> Project {
        var p = Project(name: "Trip", footage: [a, b]), at = 1.0
        var f = a
        for _ in 0..<count {
            if at > f.duration - 12 { (f, at) = (f.id == a.id ? b : a, 1) }
            if Double.random(in: 0..<1, using: &d) > feature { at += Double.random(in: 0.3..<4, using: &d) }
            let start = f.snap(at), end = f.snap(start + Double.random(in: 1.2..<6, using: &d))
            p.clips.append(Clip(footage: f.id, start: start, end: end))
            at = end
        }
        return p
    }

    // MARK: The song under the video

    @Test func aSongLongEnoughPlaysOnce() {
        let m = Music(.steady(), from: 30)
        #expect(m.pieces(20) == [.init(at: 0, from: 30, to: 50)])
        // It can also come in later than the picture.
        #expect(Music(.steady(), from: -2).pieces(20) == [.init(at: 2, from: 0, to: 18)])
        #expect(Music(.steady(), from: 400).pieces(20).isEmpty && Music(.steady(), from: -30).pieces(20).isEmpty)
    }

    @Test(arguments: [(90.0, 3), (120, 4), (171.3, 4)]) func aShortSongGoesRoundInStep(_ tempo: Double, _ meter: Int) {
        let song = Song.steady(tempo, meter: meter, length: 24, busy: { $0 < 3 || $0 > 21 ? 0.1 : 0.9 }), m = Music(song, from: 5), p = m.pieces(90)
        #expect(p.count > 3 && p[0].at == 0 && abs(p.last!.end - 90) < 1e-6)
        for (x, y) in zip(p, p.dropFirst()) { #expect(abs(x.end - y.at) < 1e-9 && x.to > x.from) }
        // From one round to the next the beat goes on as if nothing had happened.
        let marks = m.marks(90).filter { $0.kind != .between }, gaps = zip(marks.dropFirst(), marks).map { $0.time - $1.time }
        #expect(gaps.allSatisfy { abs($0 - 60 / tempo) < 0.002 })
        let bars = marks.filter { $0.kind == .bar }.map(\.time)
        #expect(zip(bars.dropFirst(), bars).allSatisfy { abs($0 - $1 - 60 / tempo * Double(meter)) < 0.005 })
        // Neither the quiet beginning nor the end comes again.
        #expect(p.dropFirst().allSatisfy { $0.from > 2 && $0.from < 6 } && p.dropLast().allSatisfy { $0.to < 22 })
    }

    @Test func marksTellBarsFromBeats() {
        let m = Music(.steady(60, from: 0), from: 0), marks = m.marks(9)
        #expect(marks.prefix(9).map(\.kind) == [.bar, .between, .beat, .between, .middle, .between, .beat, .between, .bar])
        #expect(marks[1].time == 0.5 && marks[8].time == 4)
        // Fast songs have beats enough.
        #expect(!Music(.steady(120)).marks(9).contains { $0.kind == .between })
        var quiet = Song.steady()
        quiet.sureness = 0.3
        #expect(!quiet.hasBeat && Music(quiet).marks(9).isEmpty && !Music(quiet).isLeading && quiet.tempo == nil)
        #expect(abs(Song.steady(97).tempo! - 97) < 0.01)
    }

    @Test func theBestPartIsWhereItGetsGoing() {
        let song = Song.steady(), parts = song.parts(28), first = song.beats.first { $0 >= 40 }!
        #expect(abs(parts[0] - first) < 2.1 && parts.count > 2)
        #expect(zip(parts.sorted().dropFirst(), parts.sorted()).allSatisfy { $0 - $1 > 9 })
        // There has to be enough of the song left. When it is all too short, some part is better than none.
        #expect(parts[0] + 28 < song.duration && song.parts(28).allSatisfy { p in song.bars.contains { song.beats[$0] == p } })
        #expect(!song.parts(600).isEmpty && Song(name: "", duration: 10).parts(5).isEmpty)
    }

    // MARK: Cuts on the beat

    /// Whatever the project and whatever the song: cuts on the beat, nothing twice, one turn stays one turn.
    @Test(arguments: 1...300) func everyCutLandsOnABeat(_ seed: UInt64) throws {
        var d = Dice(seed), p = project(&d, count: Int.random(in: 2...24, using: &d))
        let song = Song.steady(Double.random(in: 62...190, using: &d), meter: seed % 4 == 0 ? 3 : 4, length: Double.random(in: 60...240, using: &d), from: Double.random(in: 0...2, using: &d), wobble: seed % 3 == 0 ? 0.03 : 0)
        if seed % 5 == 0 { p.clips[Int.random(in: 0..<p.clips.count, using: &d)].speed = [0.5, 2, 1.5].randomElement(using: &d)! }
        let old = p
        p.play(song)
        #expect(p.isInTime, "tempo \(song.tempo!)")
        let beats = p.music!.marks(p.duration).map(\.time), frame = p.footage(of: p.clips[0])!.frame
        var at = 0.0
        for (i, c) in p.clips.enumerated() {
            let f = p.footage(of: c)!, was = old.clips[i]
            #expect(c.id == was.id && c.start >= 0 && c.end <= f.duration + 1e-9 && c.length > 0.3)
            // As long as before, give or take a beat, and still about the same thing.
            #expect(abs(c.length - was.length) < 1.3 * 60 / song.tempo! + 0.1 && min(c.end, was.end) - max(c.start, was.start) > 0.4 * min(was.end - was.start, c.end - c.start))
            if i > 0, was.footage == old.clips[i - 1].footage {
                #expect(c.start >= p.clips[i - 1].end - 1e-6)
                if abs(was.start - old.clips[i - 1].end) < 1e-6 { #expect(abs(c.start - p.clips[i - 1].end) < 1e-6) }
            }
            at += c.length
            if i < p.clips.count - 1 {
                // Half a picture off at most, and rather too early than too late.
                let near = beats.map { at - $0 }.min { abs($0) < abs($1) }!, half = 0.55 * max(frame, f.frame / c.speed)
                #expect(near > -0.6 * frame - half - 1e-6 && near < 0.4 * frame + half + 1e-6, "cut \(i) is \(near) s from a beat")
            }
        }
        // Once is enough.
        let once = p
        p.keepTime()
        #expect(p == once)
    }

    @Test func aDraftComesDownOnTheBeat() {
        var p = Project(name: "Trip", footage: [a])
        for s in [10.0, 40, 70, 100] { p.clips.append(Clip(footage: a.id, start: a.snap(s), end: a.snap(s + 4.5))) }
        let first = p.clips[0], keys = Framing.descent(to: [], still: Aim(yaw: 30, pitch: 0, fov: 90), from: first.start)
        p.clips[0].replaceKeys(with: keys)
        #expect(abs(p.landing - 2.1) < 1e-6)
        let song = Song.steady()
        p.play(song)
        let m = p.music!, bar = m.from + p.landing
        #expect(song.bars.contains { abs(song.beats[$0] - bar) < 1e-6 } && abs(bar - 40) < 2.1)
        // It must not land any sooner or later for that.
        #expect(p.clips[0].start == first.start && p.isInTime)
        // The next good part is another one, and in the end it is the first again.
        var seen: Set<Double> = [], q = p
        for _ in 0..<p.parts.count { seen.insert(q.music!.from); q.playAnotherPart(); #expect(q.isInTime) }
        #expect(seen.count == p.parts.count && abs(q.music!.from - m.from) < 1e-6)
        // Pulled somewhere else, it still comes down on a bar.
        q.play(from: 61.234)
        #expect(song.bars.contains { abs(song.beats[$0] - q.music!.from - q.landing) < 1e-6 } && abs(q.music!.from - 61.234) < 1.01)
    }

    @Test func aNewDraftKeepsThePartOfTheSong() {
        var p = Project(name: "Trip", footage: [a])
        p.clips = [Clip(footage: a.id, start: 0, end: 30)]
        p.play(.steady())
        let part = p.music!.from
        var down = Clip(footage: a.id, start: 50, end: 56)
        down.replaceKeys(with: Framing.descent(to: [], still: .start, from: 50))
        p.use([down, Clip(footage: a.id, start: 80, end: 84)], for: Wishes())
        #expect(abs(p.music!.from + 2.1 - part) < 1e-6)
    }

    /// A draft that is made for a song: cut where bars begin, coming down on one, and still about what it would be about without.
    @Test(arguments: [(Wishes.Feel.calm, 84.0), (.calm, 128), (.lively, 72), (.lively, 100), (.lively, 124), (.lively, 174)]) func draftsAreCutToTheSong(_ feel: Wishes.Feel, _ tempo: Double) throws {
        let films = [World.outing().film("a.insv", duration: 70), World.outing().film("b.insv", duration: 50, seed: 2)], wishes = Wishes(length: 30, feel: feel, view: .close), d = Director(films, Cast(films), wishes, .tall), plain = d.draft()
        var p = Project(name: "Trip", shape: .tall, footage: films.map(\.footage))
        p.clips = p.footage.map { Clip(footage: $0.id, start: 0, end: $0.duration) }
        p.play(.steady(tempo))
        let bar = p.music!.from, takes = d.draft(to: p.music, landing: p.landing)
        p.use(takes.enumerated().compactMap { d.clip($1, number: $0) }, for: wishes)
        #expect(abs(p.landing - 2.1) < 0.02 && abs(p.music!.from + p.landing - bar) < 0.02)
        // Up to here nothing was moved but by the director. What is left to do is to make up for whole frames.
        let made = p.clips
        p.keepTime()
        #expect(p.isInTime && zip(made, p.clips).allSatisfy { abs($0.start - $1.start) < 0.13 && abs($0.end - $1.end) < 0.13 })
        let marks = p.music!.marks(p.duration), cuts = p.clips.indices.dropFirst().map { i in marks.min { abs($0.time - p.begins(i)) < abs($1.time - p.begins(i)) }!.kind }
        print("\(feel) \(tempo): \(cuts.map(\.rawValue)), \(p.clips.map { ($0.length * 10).rounded() / 10 }), \(p.duration.rounded()) s, was \(plain.reduce(0) { $0 + $1.length }.rounded())")
        #expect(cuts.count { $0 >= .middle } * 3 >= cuts.count * 2 && cuts.allSatisfy { $0 >= .between })
        #expect(abs(p.duration - 30) < 2.5)
        #expect(p.clips.allSatisfy { $0.length >= 1.15 } && p.clips[0].length > 3)
        // It shows what it would show without the song. One shot more or less is all the difference, for a better length.
        let mine = p.clips.map { (of: $0.footage, start: $0.start, end: $0.end) }, others = plain.map { (of: $0.footage, start: $0.start, end: $0.end) }, (few, many) = mine.count < others.count ? (mine, others) : (others, mine)
        #expect(many.count - few.count <= 1 && few.allSatisfy { a in many.contains { b in a.of == b.of && min(a.end, b.end) - max(a.start, b.start) > 0.5 * min(a.end - a.start, b.end - b.start) } })
        // The view goes up again at the end, as it would have.
        #expect(p.clips.last!.path.aim(at: p.clips.last!.end).fov > 200)
    }

    @Test func leavesAloneWhatIsNotMeant() {
        var d = Dice(5), p = project(&d, count: 6)
        let old = p.clips
        p.keepTime()
        #expect(p.clips == old && p.isInTime)
        p.music = Music(.steady(), leads: false)
        p.keepTime()
        #expect(p.clips == old)
        var quiet = Song.steady()
        quiet.sureness = 0.4
        p.play(quiet)
        #expect(p.clips == old && p.music!.from == 0)
        // Before the song comes in, a cut can be where it likes, but not just missing the first beat.
        var late = p
        late.music = Music(.steady(), from: -9.4)
        late.keepTime()
        let first = late.music!.marks(late.duration)[0].time, cuts = late.clips.indices.dropFirst().map(late.begins)
        #expect(late.isInTime && first > 9 && cuts.contains { $0 < first - 1 } && cuts.allSatisfy { $0 < first - 0.25 || $0 > first - 0.03 })
        let calm = late.clips
        late.keepTime()
        #expect(late.clips == calm)
        // Whole videos wait for a draft. Were they to change for a song, it would look as if you had begun to edit.
        var whole = Project(name: "", footage: [a, b])
        for f in [a, b] { whole.add(f) }
        let untouched = whole.clips
        whole.play(.steady())
        #expect(whole.clips == untouched && whole.isUncut && whole.music != nil)
        whole.split(at: 20)
        whole.keepTime()
        #expect(whole.isInTime && !whole.isUncut)
        // Hardly any footage, and a beat only every second: they can't all be on it, and no harm is done.
        var short = Project(name: "", footage: [Footage(name: "S", duration: 0.5, frameRate: 30)])
        short.clips = [0, 0, 0].map { _ in Clip(footage: short.footage[0].id, start: 0, end: 0.3) }
        short.music = Music(.steady(60))
        let before = short.misses
        short.play(.steady(60))
        #expect(short.clips.count == 3 && short.clips.allSatisfy { $0.start >= 0 && $0.end <= 0.5 && $0.end > $0.start } && short.misses < before)
    }

    /// A short video that is over before the next beat comes. It can't be helped, but the others can.
    @Test(arguments: 1...60) func whatCannotWaitMissesAlone(_ seed: UInt64) {
        var d = Dice(seed), p = project(&d, count: 9)
        let blink = Footage(name: "C.mp4", duration: 0.3, frameRate: 30)
        p.footage.append(blink)
        p.clips.insert(Clip(footage: blink.id, start: 0, end: 0.3), at: Int.random(in: 1...7, using: &d))
        // One that ends with its footage, and one of a single picture after it.
        p.clips.append(Clip(footage: b.id, start: 56, end: b.duration - b.frame))
        p.clips.append(Clip(footage: b.id, start: b.duration - b.frame, end: b.duration))
        p.play(.steady(Double.random(in: 70...110, using: &d)))
        #expect(p.misses <= 2, "\(p.misses) of \(p.clips.count - 1) cuts are off")
        // Nothing vanishes, and nothing is shown that isn't there.
        #expect(p.clips.count == 12 && p.clips.allSatisfy { c in let f = p.footage(of: c)!; return c.start >= 0 && c.end <= f.duration + 1e-9 && c.end - c.start > 0.9 * f.frame })
        let once = p
        p.keepTime()
        #expect(p == once)
        // Something else changes, and all but the same one come along.
        p.trim(p.clips[p.clips.count - 4].id, end: p.clips[p.clips.count - 4].end - 0.31)
        p.keepTime()
        #expect(p.misses <= 2)
    }

    /// An hour of clips must not make every change wait.
    @Test func longProjectsAreQuick() {
        var d = Dice(9)
        let long = Footage(name: "L", duration: 4000, frameRate: 30)
        var p = Project(name: "", footage: [long]), at = 0.0
        for _ in 0..<400 { let e = long.snap(at + Double.random(in: 2..<8, using: &d)); p.clips.append(Clip(footage: long.id, start: long.snap(at), end: e)); at = e + (Bool.random(using: &d) ? 2 : 0) }
        let t = Date()
        p.play(.steady(128, length: 240))
        #expect(p.isInTime && Date().timeIntervalSince(t) < 4)
        let again = Date()
        for _ in 0..<20 { p.keepTime() }
        #expect(Date().timeIntervalSince(again) < 1)
        // Neither must one that can't be on the beat.
        p.footage.append(Footage(name: "S", duration: 0.2, frameRate: 30))
        p.clips.insert(Clip(footage: p.footage[1].id, start: 0, end: 0.2), at: 200)
        let odd = Date()
        p.keepTime()
        print("with one that can't be on the beat: \(Date().timeIntervalSince(odd)) s, \(p.misses) misses")
        #expect(p.misses <= 1 && Date().timeIntervalSince(odd) < 2)
    }

    // MARK: How loud

    @Test func withoutASongNothingChanges() {
        var d = Dice(2), p = project(&d, count: 3)
        p.clips[1].volume = 0.5
        let m = Mix(p), b = p.begins(1), e = p.begins(2)
        #expect(m.music.points.isEmpty && m.clips.count == 3)
        #expect(m.clips[1].gain(at: b) == 0 && m.clips[1].gain(at: b + 0.006) == 0.5 && m.clips[1].gain(at: (b + e) / 2) == 0.5 && m.clips[1].gain(at: e) == 0)
    }

    @Test func theSongMakesRoomForALaugh() {
        var p = Project(name: "Trip", footage: [a])
        p.footage[0].voices = [Voice(from: 16, to: 18, weight: 1, level: -28)]
        p.clips = [Clip(footage: a.id, start: 0, end: 10), Clip(footage: a.id, start: 10, end: 30)]
        p.music = Music(.steady(), from: 45)
        let m = Mix(p), usual = m.music.gain(at: 8), own = m.clips[0].gain(at: 8)
        #expect(abs(usual - 0.8 * pow(10, 1.5 / 20)) < 0.08 && usual > 0.85 && abs(own - 0.3) < 1e-9)
        #expect(m.music.gain(at: 17) < 0.4 * usual && m.clips[1].gain(at: 17) >= 1)
        // It is out of the way before the laugh begins, comes back after it, and dies away at the end.
        #expect(m.music.gain(at: 16) < 0.4 * usual && m.music.gain(at: 15.4) == usual && abs(m.music.gain(at: 19) - usual) < 1e-9 && m.music.gain(at: 30) == 0)
        for t in stride(from: 0.1, to: 28, by: 0.02) { #expect(abs(m.music.gain(at: t + 0.02) - m.music.gain(at: t)) < 0.06) }
        p.music!.givesWay = false
        #expect(Mix(p).music.gain(at: 17) == usual)
        // Muted means muted.
        (p.music!.givesWay, p.music!.own) = (true, 0)
        #expect(Mix(p).music.gain(at: 17) == usual && Mix(p).clips[1].gain(at: 17) == 0)
        (p.music!.own, p.clips[1].volume) = (0.3, 0)
        #expect(Mix(p).music.gain(at: 17) == usual && Mix(p).clips[1].gain(at: 17) == 0)
    }

    @Test func endlessTalkDoesNotDrownTheSong() {
        var p = Project(name: "Trip", footage: [a])
        p.footage[0].voices = [Voice(from: 0, to: 25, weight: 0.5), Voice(from: 8, to: 9, weight: 1)]
        p.clips = [Clip(footage: a.id, start: 0, end: 30)]
        p.music = Music(.steady(), from: 45)
        let m = Mix(p)
        #expect(m.music.gain(at: 20) == m.music.gain(at: 4) && m.music.gain(at: 8.5) < 0.5 * m.music.gain(at: 4))
        p.footage[0].voices[0].to = 6
        #expect(Mix(p).music.gain(at: 4) < Mix(p).music.gain(at: 20))
    }

    @Test func everySongIsAboutAsLoud() {
        var p = Project(name: "", footage: [a])
        p.clips = [Clip(footage: a.id, start: 0, end: 30)]
        func gain(_ loudness: Double, peak: Double) -> Double { var s = Song.steady(); (s.loudness, s.peak) = (loudness, peak); p.music = Music(s, from: 45); return Mix(p).music.gain(at: 10) }
        #expect(abs(20 * log10(gain(-8, peak: 1) / gain(-20, peak: 0.3)) + 12) < 0.01 && gain(-60, peak: 0.001) <= 4)
        // One that is mostly quiet doesn't get so loud that its loud moments would be too much.
        #expect(gain(-26, peak: 0.9) < 1)
    }

    @Test func goingRoundDoesNotClick() {
        var p = Project(name: "", footage: [a])
        p.clips = [Clip(footage: a.id, start: 0, end: 100)]
        p.music = Music(.steady(120, length: 30), from: 3)
        let m = Mix(p), joints = p.music!.pieces(100).dropFirst().map(\.at)
        #expect(joints.count >= 3 && joints.allSatisfy { m.music.gain(at: $0) == 0 && m.music.gain(at: $0 + 0.004) > 0.7 && m.music.gain(at: $0 - 0.013) > 0.7 })
        #expect(zip(m.music.points, m.music.points.dropFirst()).allSatisfy { $0.time < $1.time })
    }

    @Test func findsLaughsAndWords() {
        var h = Heard(laughs: [Double](repeating: 0, count: 40), voices: [Double](repeating: 0.1, count: 40), cheers: [Double](repeating: 0, count: 40), levels: [Double](repeating: 0.3, count: 400))
        for i in 10...12 { h.laughs[i] = 0.8 }
        for i in 20...27 where i != 23 { h.voices[i] = 0.9 }
        h.voices[35] = 0.9
        for i in 100..<130 { h.levels[i] = 0.8 }
        #expect(h.moments() == [Voice(from: 5, to: 6.5, weight: 1, level: -20), Voice(from: 10, to: 14, weight: 0.5, level: -45)])
        #expect(Heard().moments().isEmpty)
    }

    // MARK: Saving

    @Test func projectsKeepTheirSong() throws {
        var d = Dice(3), p = project(&d, count: 4)
        p.footage[0].voices = [Voice(from: 1, to: 2, weight: 1)]
        p.play(.steady(wobble: 0.01))
        let data = try JSONEncoder().encode(p)
        #expect(try JSONDecoder().decode(Project.self, from: data) == p)
        // A project from before there was music, and one whose song makes no sense.
        var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var m = old["music"] as! [String: Any], s = m["song"] as! [String: Any]
        s["beats"] = [3.0, 2, 1]
        m["song"] = s
        old["music"] = m
        #expect(try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: old)).music == nil)
        old["music"] = nil
        #expect(try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: old)).clips == p.clips)
    }
}

@Suite struct PulseTests {
    /// What the network would say about a song that is known exactly.
    static func said(_ beats: [Double], bars: [Int], length: Double, sure: (Int) -> Double = { _ in 4 }, noise: UInt64? = nil) -> (beat: [Float], bar: [Float]) {
        var beat = [Float](repeating: -6, count: Int(length * Pulse.rate)), bar = beat, d = Dice(noise ?? 1)
        if noise != nil { for i in beat.indices { beat[i] += Float(d.normal()); if Double.random(in: 0..<1, using: &d) < 0.01 { beat[i] = 2 } } }
        for (n, t) in beats.enumerated() {
            let i = Int((t * Pulse.rate).rounded())
            for k in -1...1 where beat.indices.contains(i + k) { beat[i + k] = Float(sure(n)) - Float(abs(k)) * 3; if bars.contains(n) { bar[i + k] = Float(sure(n)) - Float(abs(k)) * 3 } }
        }
        return (beat, bar)
    }

    @Test(arguments: [62.0, 97.3, 128, 171, 210]) func findsASteadyBeat(_ tempo: Double) {
        let song = Song.steady(tempo, length: 60), s = Self.said(song.beats, bars: song.bars, length: 60, noise: 4), p = Pulse(beat: s.beat, bar: s.bar)
        #expect(abs(p.beats.count - song.beats.count) <= 2 && p.sureness > 0.9)
        let near = song.beats.map { b in p.beats.map { abs($0 - b) }.min()! }
        #expect(near.count { $0 < 0.025 } > near.count - 3)
        let bars = p.bars.map { p.beats[$0] }, right = bars.count { t in song.bars.contains { abs(song.beats[$0] - t) < 0.03 } }
        #expect(right >= bars.count - 1 && abs(bars.count - song.bars.count) <= 1)
    }

    /// Beats that nothing is played on are still beats.
    @Test func goesOnThroughAPause() {
        let song = Song.steady(120, length: 60), s = Self.said(song.beats, bars: song.bars, length: 60) { (40...47).contains($0) ? -6 : 4 }, p = Pulse(beat: s.beat, bar: s.bar)
        #expect(p.beats.count { $0 > 20.2 && $0 < 24.6 } >= 8 && abs(p.beats.count - song.beats.count) <= 2)
    }

    @Test func threeIsNotFour() {
        let song = Song.steady(150, meter: 3, length: 60), s = Self.said(song.beats, bars: song.bars, length: 60), p = Pulse(beat: s.beat, bar: s.bar)
        #expect(zip(p.bars.dropFirst(), p.bars).allSatisfy { $0 - $1 == 3 })
    }

    @Test func nothingMakesNoTrouble() {
        #expect(Pulse(beat: [], bar: []).beats.isEmpty && Pulse(beat: [1, 2], bar: [1]).beats.isEmpty)
        let silent = Pulse(beat: [Float](repeating: -9, count: 3000), bar: [Float](repeating: -9, count: 3000))
        #expect(silent.sureness < 0.05)
        // A song that gets faster all the time.
        var beats: [Double] = [], t = 0.5, gap = 0.7
        while t < 60 { beats.append(t); t += gap; gap *= 0.993 }
        let s = Self.said(beats, bars: [], length: 60), p = Pulse(beat: s.beat, bar: s.bar), near = beats.map { b in p.beats.map { abs($0 - b) }.min()! }
        #expect(near.count { $0 < 0.03 } > beats.count * 9 / 10)
    }
}
