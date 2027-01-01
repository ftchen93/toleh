import Foundation
import Testing
@testable import TolehCore
@testable import TolehMedia

/// The songs that come with Toleh.
@Suite(.fewAtOnce) struct ShelfTests {
    static let resources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/TolehMedia/Resources/Songs").standardizedFileURL

    /// Listens to the new ones and writes down what there is to hear. For a new song, put the file into that folder, add it to
    /// `Songs.json` as {"kind":"happy","song":{"name":"…","artist":"…","own":"….m4a","duration":1}}, and run this once with
    /// TOLEH_SHELF=1. Say in `About.txt` where it is from. TOLEH_SHELF=all listens to the others as well.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOLEH_SHELF"] != nil)) func writeDown() async throws {
        /// As they are written there. A new one has nothing but a name so far.
        struct Bare: Codable {
            struct Song: Codable { var name: String, artist: String?, own: String, beats: [Double]? }
            var kind: Shelf.Kind, song: Song
        }
        let list = Self.resources.appending(path: "Songs.json"), text = try Data(contentsOf: list), known = try JSONSerialization.jsonObject(with: text) as! [[String: Any]]
        var entries: [Shelf.Entry] = []
        for (i, bare) in try JSONDecoder().decode([Bare].self, from: text).enumerated() {
            if bare.song.beats != nil, ProcessInfo.processInfo.environment["TOLEH_SHELF"] != "all" { entries.append(try JSONDecoder().decode(Shelf.Entry.self, from: JSONSerialization.data(withJSONObject: known[i]))); continue }
            let old = Song(name: bare.song.name, artist: bare.song.artist, duration: 1, own: bare.song.own), tune = try await Tune.open(Self.resources.appending(path: try #require(old.own)))
            var new = try await Listener.listen(to: tune, bookmark: Data()) { _ in }
            func short(_ v: Double) -> Double { (v * 1e4).rounded() / 1e4 }
            (new.id, new.name, new.artist, new.own) = (old.id, old.name, old.artist, old.own)
            (new.beats, new.fullness, new.news) = (new.beats.map(short), new.fullness.map(short), new.news.map(short))
            entries.append(Shelf.Entry(kind: bare.kind, song: new))
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try e.encode(entries).write(to: list)
    }

    @Test func everySongIsThereAndGoodToCutOn() async throws {
        let all = Shelf.entries.map(\.song), about = try String(contentsOf: Shelf.folder.appending(path: "About.txt"), encoding: .utf8)
        // Enough of each kind to choose from, and not too many to see all of them at once.
        #expect(Shelf.Kind.allCases.allSatisfy { (5...9).contains(Shelf.songs($0).count) } && Wishes.Feel.allCases.flatMap { Shelf.songs(for: $0) }.count == all.count)
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.name)).count == all.count && about.contains("CC0 1.0"))
        for s in all {
            let url = try #require(Shelf.url(s), "\(s.name)"), t = try await Tune.open(url)
            #expect(t.belongs(to: s) && t.title == s.name && t.artist == s.artist && about.contains(s.name), "\(s.name): \(t.title), \(t.artist ?? "-"), \(t.duration)")
            #expect(s.hasBeat && s.sureness > 0.85 && s.duration > 90 && !s.levels.isEmpty && s.parts(15).count > 1 && s.tempo.map { (60...180).contains($0) } == true, "\(s.name)")
            // Nearly every bar has four beats, and a planet can fall when one begins.
            #expect(zip(s.bars.dropFirst(), s.bars).count { $0 - $1 != 4 } * 12 < s.bars.count && (1.35...2.35).contains(Flight.drop(on: s)), "\(s.name)")
        }
    }

    /// Songs die away at their end, and some hold their breath in the middle. A video doesn't end there, however long it is.
    @Test(arguments: [15.0, 20, 31, 46, 61]) func noVideoEndsInSilence(_ long: Double) throws {
        for s in Shelf.entries.map(\.song) where s.ending > long + 8 {
            let l = s.levels.map(Double.init), usual = l.sorted()[l.count / 2], from = try #require(s.parts(long - 2).first) - 2
            let close = l[Int((from + long - 5) / Song.fine)..<Int((from + long - 1.8) / Song.fine)]
            #expect(from + long < s.ending + 1.6 && close.reduce(0, +) / Double(close.count) > 0.4 * usual, "\(s.name), \(long) s from \(from): it ends at \(s.ending)")
        }
    }

    /// What is written down is what there is to hear. The model doesn't always calculate the same to the last digit, so where
    /// two sounds are equally clear, or where a song slows down at its end, a beat may come out at the other one.
    @Test func theNotesAreRight() async throws {
        let s = try #require(Shelf.song(for: .lively, 0)), now = try await Listener.listen(to: try await Tune.open(try #require(Shelf.url(s))), bookmark: Data()) { _ in }
        #expect(now.beats.count == s.beats.count && now.bars == s.bars && abs(now.loudness - s.loudness) < 0.3)
        let moved = zip(now.beats, s.beats).map { abs($0 - $1) }.filter { $0 > 0.02 }
        #expect(moved.count * 20 < s.beats.count && moved.allSatisfy { $0 < 0.15 }, "\(moved)")
    }

    @Test func theyTakeTurns() {
        for feel in Wishes.Feel.allCases {
            let all = Shelf.songs(for: feel), best = Shelf.songs(for: feel, best: 3), kinds = Shelf.Kind.allCases.filter { $0.feel == feel }
            // A draft takes one of the best, and with every turn another one, of another kind.
            #expect(best.count == 3 * kinds.count && Set((-3..<best.count).compactMap { Shelf.song(for: feel, $0)?.name }) == Set(best.map(\.name)))
            #expect(kinds.allSatisfy { k in best.filter { Shelf.kind(of: $0) == k } == Array(Shelf.songs(k).prefix(3)) })
            #expect((0..<best.count).allSatisfy { Shelf.kind(of: Shelf.song(for: feel, $0)!) != Shelf.kind(of: Shelf.song(for: feel, $0 + 1)!) })
            #expect(all.allSatisfy { Shelf.suits($0, feel) && !Shelf.suits($0, feel == .calm ? .lively : .calm) })
            // One after the other, until it is the first one again.
            var s = all[0], seen: [String] = []
            for _ in all { seen.append(s.name); s = Shelf.song(after: s)! }
            #expect(seen == all.map(\.name) && s.own == all[0].own)
        }
        let yours = Song(name: "Yours", duration: 100)
        #expect(Shelf.kind(of: yours) == nil && !Shelf.suits(yours, .calm) && !Shelf.suits(yours, .lively))
        #expect(Shelf.url(yours) == nil && Shelf.song(after: yours) != nil && Shelf.url(Song(name: "Gone", duration: 100, own: "Gone.m4a")) == nil)
    }
}
