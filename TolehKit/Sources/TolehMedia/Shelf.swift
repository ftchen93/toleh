import Foundation
import TolehCore

/// The songs that come with Toleh, so that a draft has music from the start. They belong to everybody, see
/// `Resources/Songs/About.txt`. What there is to hear in them has been written down beforehand.
public enum Shelf {
    /// What a song is like.
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case happy, groovy, action, electro, epic, chill, acoustic, dreamy

        /// Which drafts it is for.
        public var feel: Wishes.Feel {
            switch self {
            case .happy, .groovy, .action, .electro, .epic: .lively
            case .chill, .acoustic, .dreamy: .calm
            }
        }
    }

    struct Entry: Codable { var kind: Kind, song: Song }

    static let folder = Bundle.module.url(forResource: "Songs", withExtension: nil)!
    /// The best of each kind come first.
    static let entries: [Entry] = (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: folder.appending(path: "Songs.json")))) ?? []

    public static func songs(_ kind: Kind) -> [Song] { entries.filter { $0.kind == kind }.map(\.song) }
    public static func kind(of song: Song) -> Kind? { song.own.flatMap { own in entries.first { $0.song.own == own }?.kind } }

    /// Songs for drafts that are to feel like this. After each comes one of another kind.
    /// - Parameter best: only so many of each kind.
    public static func songs(for feel: Wishes.Feel, best: Int = .max) -> [Song] {
        let all = Kind.allCases.filter { $0.feel == feel }.map { Array(songs($0).prefix(best)) }
        return (0..<(all.map(\.count).max() ?? 0)).flatMap { n in all.compactMap { $0.indices.contains(n) ? $0[n] : nil } }
    }

    /// One of the best that suits a draft, and another one with every turn.
    public static func song(for feel: Wishes.Feel, _ turn: Int) -> Song? {
        let all = songs(for: feel, best: 3)
        return all.isEmpty ? nil : all[(turn % all.count + all.count) % all.count]
    }

    /// The one after this. After one of your own, any.
    public static func song(after song: Song) -> Song? {
        let all = songs(for: kind(of: song)?.feel ?? .lively)
        return all.isEmpty ? nil : all[((all.firstIndex { $0.own == song.own } ?? -1) + 1) % all.count]
    }

    /// Whether one of them is made for drafts that are to feel like this.
    public static func suits(_ song: Song, _ feel: Wishes.Feel) -> Bool { kind(of: song)?.feel == feel }

    /// Where such a song is. Nil for all others.
    public static func url(_ song: Song) -> URL? { song.own.map { folder.appending(path: $0) }.flatMap { FileManager.default.isReadableFile(atPath: $0.path) ? $0 : nil } }
}
