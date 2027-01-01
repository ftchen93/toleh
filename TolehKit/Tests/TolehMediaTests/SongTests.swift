import AVFoundation
import Foundation
import Testing
@testable import TolehCore
@testable import TolehMedia

/// Songs whose every sound is known.
enum Band {
    /// Writes what `play` says for every moment, on both sides.
    static func write(_ length: Double, rate: Double = 44_100, as ending: String = "wav", sides: Int = 2, _ play: (Double) -> Double) throws -> URL {
        let url = Film.file(ending), isWhole = ending != "m4a"
        let settings: [String: Any] = isWhole
            ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: sides, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
            : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: sides, AVEncoderBitRateKey: 192_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false), n = Int(length * rate)
        let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
        b.frameLength = AVAudioFrameCount(n)
        for i in 0..<n { let v = Float(play(Double(i) / rate)); for c in 0..<sides { b.floatChannelData![c][i] = v } }
        try file.write(from: b)
        return url
    }

    /// An MP3 without a sound in it, whose first frame says how many there are, true or not. 38 of them make a second.
    static func silence(frames: Int, says: Int) throws -> URL {
        let url = Film.file("mp3"), frame = Data([0xFF, 0xFB, 0x90, 0]) + Data(count: 413)
        var first = frame
        first.replaceSubrange(36..<48, with: Data("Xing".utf8) + Data([0, 0, 0, 1]) + withUnsafeBytes(of: UInt32(says).bigEndian) { Data($0) })
        try (0..<frames).reduce(into: first) { all, _ in all += frame }.write(to: url)
        return url
    }

    /// A short tone at every whole second. Each has its own pitch, so that you can tell which one it is.
    static func counting(_ t: Double) -> Double {
        let k = (t + 1e-9).rounded(.down), since = t - k
        return since < 0.1 ? 0.5 * sin(2 * .pi * pitch(k) * since) * min(1, (0.1 - since) / 0.01) : 0
    }
    static func pitch(_ second: Double) -> Double { 500 + 50 * second }

    /// Bass drum, snare and hats: four beats to a bar, the first one stressed by a note of a bass that changes with it.
    static func drums(_ tempo: Double, from start: Double, bars: Int) -> (play: (Double) -> Double, beats: [Double]) {
        let gap = 60 / tempo, beats = (0..<(bars * 4)).map { start + Double($0) * gap }
        var luck: UInt64 = 7
        let hiss = (0..<44_100).map { _ -> Double in luck = luck &* 6_364_136_223_846_793_005 &+ 1; return Double(luck >> 32) / Double(UInt32.max) * 2 - 1 }
        func noise(_ t: Double) -> Double { hiss[Int(t * 44_100) % hiss.count] }
        return ({ t in
            let x = (t - start) / gap
            guard x >= 0, x < Double(bars * 4) else { return 0 }
            let k = Int(x), since = t - beats[k], half = t - start - (x * 2).rounded(.down) / 2 * gap, bar = k / 4
            var v = 0.16 * noise(t) * exp(-half / 0.02)                                                                       // Hat
            v += k % 2 == 0 ? 0.55 * sin(2 * .pi * (50 * since + 4 * (1 - exp(-since / 0.03)))) * exp(-since / 0.12) : 0       // Bass drum
            v += k % 2 == 1 ? (0.32 * noise(t + 0.3) + 0.2 * sin(2 * .pi * 190 * since)) * exp(-since / 0.07) : 0              // Snare
            let inBar = t - beats[bar * 4], note = [55.0, 73.42, 65.41, 49][bar % 4] * 2
            v += 0.22 * (sin(2 * .pi * note * inBar) + 0.4 * sin(4 * .pi * note * inBar)) * exp(-inBar / 0.9)                  // Bass
            if k % 4 == 0 { v += 0.12 * [2.0, 2.5, 3].reduce(0) { $0 + sin(2 * .pi * note * $1 * 2 * since) } * exp(-since / 0.35) }   // Chord
            return v
        }, beats)
    }

    /// When which second of the song begins, in what is heard.
    static func seconds(_ s: [Float], rate: Double = 48_000) -> [(at: Double, second: Int)] {
        var out: [(Double, Int)] = [], quiet = 10_000
        for i in s.indices {
            guard abs(s[i]) > 0.004 else { quiet += 1; continue }
            if quiet > 4000, i + 3600 < s.count {
                // The pitch with the most to it.
                let best = (0..<200).max { a, b in strength(s, i, pitch(Double(a)), rate) < strength(s, i, pitch(Double(b)), rate) }!
                out.append((Double(i) / rate, best))
            }
            quiet = 0
        }
        return out
    }
    private static func strength(_ s: [Float], _ from: Int, _ f: Double, _ rate: Double) -> Double {
        var (x, y) = (0.0, 0.0)
        for i in 0..<3600 { let a = 2 * .pi * f * Double(i) / rate; x += Double(s[from + i]) * cos(a); y += Double(s[from + i]) * sin(a) }
        return x * x + y * y
    }

    static func level(_ s: [Float], _ from: Double, _ to: Double, rate: Double = 48_000) -> Double {
        let part = s[Int(from * rate)..<min(s.count, Int(to * rate))]
        return (part.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, part.count))).squareRoot()
    }
}

@Suite(.fewAtOnce) struct SongTests {
    /// One side of all that is heard.
    func all(_ t: Soundtrack?) throws -> [Float] {
        var out = [Float]()
        while let s = try t?.next(), let d = CMSampleBufferGetDataBuffer(s) {
            #expect(CMSampleBufferGetPresentationTimeStamp(s) == CMTime(value: CMTimeValue(out.count / 2), timescale: 48_000))
            var p = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4)
            CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: p.count * 4, destination: &p)
            out += p
        }
        return stride(from: 0, to: out.count, by: 2).map { out[$0] }
    }

    func soundtrack(_ p: Project, _ sources: [Footage.ID: Source], _ tune: Tune) -> Soundtrack? { Soundtrack(Stretch.row(p, sources), Mix(p), (tune, p.music!.pieces(p.duration))) }

    /// What the player makes of the same project.
    func played(_ p: Project, _ sources: [Footage.ID: Source], _ tune: Tune) async throws -> [Float] {
        let cut = try Cut(p, sources, tune, stash: Stash()), r = try AVAssetReader(asset: cut.composition)
        let o = AVAssetReaderAudioMixOutput(audioTracks: try await cut.composition.loadTracks(withMediaType: .audio), audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        o.audioMix = Cut.audio(Mix(p), cut.channels)
        o.audioTimePitchAlgorithm = .spectral
        r.add(o)
        #expect(r.startReading())
        var out = [Float]()
        while let s = o.copyNextSampleBuffer() {
            let d = CMSampleBufferGetDataBuffer(s)!
            var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4)
            CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: part.count * 4, destination: &part)
            out += part
        }
        return stride(from: 0, to: out.count, by: 2).map { out[$0] }
    }

    @Test(arguments: ["wav", "m4a"]) func theSongPlaysFromTheRightPlace(_ ending: String) async throws {
        var reel = try await Reel(twoRates, clips: mixed)
        let tune = try await Tune.open(try Band.write(40, as: ending, Band.counting)), length = reel.project.duration
        #expect(abs(tune.duration - 40) < 0.05 && tune.artist == nil)
        reel.project.music = Music(Song(name: "", duration: tune.duration, loudness: -14, peak: 0.5), from: 7.3, own: 0)
        let s = try all(soundtrack(reel.project, reel.sources, tune)), heard = Band.seconds(s)
        #expect(s.count == Int((length * 48_000).rounded()))
        #expect(heard.map(\.second) == Array(8..<(8 + heard.count)) && heard.count >= Int(length - 1.5), "\(heard)")
        for h in heard { #expect(abs(h.at - (Double(h.second) - 7.3)) < 0.002, "\(h)") }
        // It can come in later, too.
        reel.project.music!.from = -1.5
        let late = Band.seconds(try all(soundtrack(reel.project, reel.sources, tune)))
        #expect(late.first!.second == 0 && abs(late[0].at - 1.5) < 0.003 && abs(late[1].at - 2.5) < 0.002)
    }

    @Test func aShortSongGoesRound() async throws {
        let film = try await Film.numbered(frames: 90, step: CMTime(value: 1, timescale: 30)), source = try await Source.open(film), f = source.footage(bookmark: Data())
        var p = Project(name: "", footage: [f])
        p.clips = (0..<10).map { _ in Clip(footage: f.id, start: 0, end: 3) }
        let tune = try await Tune.open(try Band.write(12.5, Band.counting))
        // Beats on whole seconds, bars of four, and nothing much at either end.
        let song = Song(name: "", duration: 12.5, beats: (0...12).map(Double.init), bars: [0, 2, 4, 6, 8, 10, 12], fullness: [0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0], loudness: -14, peak: 0.5)
        p.music = Music(song, from: 1, own: 0)
        let pieces = p.music!.pieces(30), heard = Band.seconds(try all(soundtrack(p, [f.id: source], tune)))
        #expect(pieces.count > 2)
        for h in heard {
            let piece = pieces.last { $0.at <= h.at + 0.004 }!
            #expect(abs(h.at - piece.at + piece.from - Double(h.second)) < 0.004, "\(h) \(piece)")
        }
        // A tone every second, all the way through, but for the end that dies away.
        #expect(zip(heard.dropFirst(), heard).allSatisfy { abs($0.at - $1.at - 1) < 0.004 } && heard.count >= 28)
    }

    /// Where one is loud and the other is quiet, too.
    @Test func whatYouHearIsWhatYouGet() async throws {
        var reel = try await Reel(twoRates, clips: [(0, 0.4, 2.9, 1), (1, 0.2, 3.4, 1), (0, 0, 3, 1)])
        let tune = try await Tune.open(try Band.write(30) { 0.25 * sin(2 * .pi * 330 * $0) })
        for i in reel.project.footage.indices { reel.project.footage[i].voices = [Voice(from: 0.9, to: 1.6, weight: 1, level: -8)] }
        reel.project.music = Music(Song(name: "", duration: 30, loudness: -20, peak: 0.25), from: 4, volume: 0.7)
        let a = try all(soundtrack(reel.project, reel.sources, tune)), b = try await played(reel.project, reel.sources, tune), mix = Mix(reel.project)
        #expect(abs(a.count - b.count) < 2000)
        for t in stride(from: 0.0, to: reel.project.duration - 0.06, by: 0.05) {
            let (x, y) = (Band.level(a, t, t + 0.05), Band.level(b, t, t + 0.05))
            #expect(abs(x - y) < 0.012 + 0.05 * max(x, y), "at \(t): \(x) and \(y)")
        }
        // And it is as loud as it ought to be, where nobody beeps.
        for t in [0.3, 2.2, 3.0] { #expect(abs(Band.level(a, t, t + 0.05) - 0.25 / 2.0.squareRoot() * mix.music.gain(at: t + 0.025)) < 0.01) }
    }

    @Test func aFinishedVideoHasItsSong() async throws {
        var reel = try await Reel(twoRates, clips: mixed)
        let url = try Band.write(40, Band.counting), tune = try await Tune.open(url), out = Film.file("mp4")
        // No clip has any sound of its own.
        for i in reel.project.clips.indices { reel.project.clips[i].volume = 0 }
        reel.project.music = Music(Song(name: "", duration: 40, loudness: -14, peak: 0.5), from: 10.25)
        try await Exporter.export(reel.project, reel.sources, ExportSettings(short: 180), with: tune, to: out) { _ in }
        let (frames, sound, _, _) = try await Film.readBack(out), heard = Band.seconds(sound)
        #expect(!frames.isEmpty && heard.count >= Int(reel.project.duration - 1.5))
        for h in heard { #expect(abs(h.at - (Double(h.second) - 10.25)) < 0.004, "\(h)") }
        // Without the file, it's a video without a song.
        try await Exporter.export(reel.project, reel.sources, ExportSettings(short: 180), to: out) { _ in }
        #expect(try await Film.readBack(out).sound.isEmpty)
        // It never takes the place of the song.
        await #expect(throws: FootageInTheWay(name: url.lastPathComponent, isSong: true)) { try await Exporter.export(reel.project, reel.sources, ExportSettings(short: 180), with: tune, to: url) { _ in } }
    }

    @Test @MainActor func thePlayerTakesUpTheSong() async throws {
        let reel = try await Reel(twoRates, clips: [(0, 0, 2, 1), (1, 0, 2, 1)]), p = Player(), tune = try await Tune.open(try Band.write(30, Band.counting)), wait = PlayTests().wait
        var project = reel.project
        try p.load(project, reel.sources, at: 1)
        try await wait(p, 5) { p.shot != nil && !p.isBusy }
        let shown = p.shot!.shot.buffers[0]
        project.music = Music(Song(name: "", duration: 30), from: 3)
        // Without the file there is nothing to play.
        try p.load(project, reel.sources)
        #expect(!p.isBusy)
        try p.load(project, reel.sources, with: tune)
        try await wait(p, 5) { p.shot!.shot.buffers[0] !== shown }
        #expect(abs(p.time - 1) < 0.05)
        try await wait(p, 5) { !p.isBusy }
        // How loud it is can change without any interruption, where it begins can't.
        project.music!.volume = 0.2
        project.music!.givesWay = false
        try p.load(project, reel.sources, with: tune)
        #expect(!p.isBusy)
        project.music!.from = 8
        try p.load(project, reel.sources, with: tune)
        #expect(p.isBusy && abs(p.time - 1) < 0.05)
    }

    /// If the song goes on for the smallest step longer than the pictures, playing works, but whoever stops before it has
    /// begun gets to see no picture ever again.
    @Test @MainActor func theSongEndsWithThePictures() async throws {
        let reel = try await Reel(twoRates, clips: mixed), tune = try await Tune.open(try Band.write(12.5, Band.counting)), length = reel.project.duration, wait = PlayTests().wait
        var project = reel.project, dice = SystemRandomNumberGenerator(), awkward: [Double] = []
        for _ in 0..<400 {
            // A beat, less the way down from the tiny planet. That leaves a few billionths of a billionth over, or not enough.
            let from = (Double.random(in: 0...12, using: &dice) * 10_000).rounded() / 10_000 - Framing.landing
            project.music = Music(Song(name: "", duration: tune.duration), from: from)
            let cut = try Cut(project, reel.sources, tune, stash: Stash()), end = cut.video.instructions.last!.timeRange.end
            #expect(cut.composition.duration == end && cut.composition.tracks.allSatisfy { $0.timeRange.end <= end }, "from \(from): \(cut.composition.duration.value) and \(end.value)")
            // Where simply cutting off the digits would come out one step too long.
            if from > 0, from + length < 12, tune.trackTime(from + length) - tune.trackTime(from) > end { awkward.append(from) }
        }
        #expect(awkward.count > 5)
        for from in awkward.prefix(4) {
            let p = Player()
            project.music!.from = from
            try p.load(project, reel.sources, with: tune, at: 3)
            p.seek(to: 0)
            try await wait(p, 5) { p.shot?.clip == project.clips[0].id && abs(p.shot!.shot.time - project.clips[0].start) < 0.045 }
        }
    }

    @Test func tooLoudIsBentNotCut() {
        var s = stride(from: Float(-3), through: 3, by: 0.01).map { $0 }
        let before = s
        Soundtrack.soften(&s)
        // A tenth stays free: what a site makes of it may have higher peaks.
        #expect(s.allSatisfy { abs($0) <= 0.9 } && zip(s, s.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(zip(s, before).allSatisfy { abs($1) > 0.7 || $0 == $1 })
    }

    @Test func turnsAwayWhatIsNoSong() async throws {
        let text = Film.file("mp3"), short = try Band.write(2, Band.counting)
        try Data("not a song".utf8).write(to: text)
        await #expect(throws: TuneError.noSound(text.lastPathComponent)) { try await Tune.open(text) }
        await #expect(throws: TuneError.short(short.lastPathComponent)) { try await Tune.open(short) }
        #expect([TuneError.noSound("a"), .locked("a"), .short("a"), .damaged("a")].allSatisfy { $0.errorDescription != nil && $0.recoverySuggestion != nil })
    }

    /// Downloads that were cut off: one that can't be read to the end, and one that is simply over too soon.
    @Test func noticesWhenHalfOfItIsMissing() async throws {
        let whole = try Band.write(30, as: "m4a", Band.drums(120, from: 0, bars: 14).play), front = Film.file("m4a")
        let export = try #require(AVAssetExportSession(asset: AVURLAsset(url: whole), presetName: AVAssetExportPresetAppleM4A))
        export.shouldOptimizeForNetworkUse = true
        try await export.export(to: front, as: .m4a)
        let bytes = try Data(contentsOf: front)
        try bytes.prefix(bytes.count * 2 / 5).write(to: front)
        await #expect(throws: TuneError.damaged(front.lastPathComponent)) { try await Listener.listen(to: try await Tune.open(front)) }

        let tune = try await Tune.open(try Band.silence(frames: 600, says: 1800)), song = try await Listener.listen(to: tune), second = 44_100 / 1152.0
        #expect(abs(tune.duration - 1800 / second) < 0.1 && abs(song.duration - 600 / second) < 0.1 && song.promised == tune.duration)
        // It is still known to be the same file later on, and the video has music all the way: what is there goes round.
        let again = try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(song)), pieces = Music(again).pieces(60)
        #expect(tune.belongs(to: again))
        #expect(pieces.count > 3 && pieces.allSatisfy { $0.to <= song.duration + 1e-6 } && abs(pieces.last!.end - 60) < 1e-6)
    }

    /// As if fifteen seconds were a quarter of an hour.
    @Test func onlyTheBeginningOfAMixCounts() async throws {
        let tune = try await Tune.open(try Band.write(40, Band.drums(120, from: 0, bars: 20).play)), song = try await apart { () -> Song in
            let sound = try Listener.read(tune, Flag(), most: 15), picture = Listener.Picture(sound.samples), said = try Listener.ask(picture) { _ in }
            return Listener.song(tune, Data(), sound, picture, Pulse(beat: said.beat, bar: said.bar), Listener.Attacks(sound.samples))
        }
        #expect(song.duration == 15 && tune.belongs(to: song) && song.hasBeat && song.beats.allSatisfy { $0 < 15 })
        #expect(abs(Double(song.levels.count) * Song.fine - 15) < 0.11, "what is drawn is as long as what can be chosen")
        #expect(!song.parts(10).isEmpty && song.parts(10).allSatisfy { $0 < 15 })
    }
}

@Suite(.fewAtOnce) struct ListenerTests {
    @Test(arguments: [(96.0, 0.7), (124, 0.31)]) func findsTheBeatOfASong(_ tempo: Double, _ start: Double) async throws {
        let (play, beats) = Band.drums(tempo, from: start, bars: 20), tune = try await Tune.open(try Band.write(start + 80 * 60 / tempo + 1, play)), song = try await Listener.listen(to: tune)
        #expect(song.hasBeat && abs(song.tempo! - tempo) < 0.3, "\(song.tempo ?? 0) \(song.sureness)")
        let off = beats.dropFirst(4).dropLast(4).map { b in song.beats.map { $0 - b }.min { abs($0) < abs($1) }! }.sorted()
        #expect(abs(off[off.count / 2]) < 0.012 && off.count { abs($0) < 0.02 } > off.count * 9 / 10, "\(off)")
        let bars = song.bars.map { song.beats[$0] }, right = bars.count { b in stride(from: 0, to: beats.count, by: 4).contains { abs(beats[$0] - b) < 0.03 } }
        #expect(right >= bars.count - 2 && bars.count >= 17, "\(right) of \(bars.count)")
        #expect(song.levels.count == Int(tune.duration / Song.fine) && song.fullness.count == song.beats.count && song.news.count == song.bars.count)
        #expect(!song.parts(15).isEmpty && song.peak > 0.5 && song.peak < 1.2)
    }

    /// A tone of 997 Hz on both sides, 20 dB below full, is what the rule gives as an example: -20.
    @Test func measuresHowLoudItIs() async throws {
        let tune = try await Tune.open(try Band.write(8, rate: 48_000) { 0.1 * sin(2 * .pi * 997 * $0) }), song = try await Listener.listen(to: tune)
        #expect(abs(song.loudness + 20) < 0.3 && abs(song.peak - 0.1) < 0.005)
        #expect(!song.hasBeat)
    }

    @Test func silenceIsNoTrouble() async throws {
        let song = try await Listener.listen(to: try await Tune.open(try Band.write(6) { _ in 0 }))
        #expect(!song.hasBeat && song.loudness == -70 && song.levels.allSatisfy { $0 == 0 })
        var p = Project(name: "")
        p.play(song)
        #expect(p.music != nil && p.isInTime)
    }

    @Test func stopsWhenAsked() async throws {
        let tune = try await Tune.open(try Band.write(120, Band.drums(120, from: 0, bars: 58).play)), job = Task { try await Listener.listen(to: tune) }
        try await Task.sleep(for: .milliseconds(30))
        job.cancel()
        await #expect(throws: CancellationError.self) { try await job.value }
    }
}
