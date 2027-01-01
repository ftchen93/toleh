import Foundation

/// A song on disk, and what was heard in it. As with footage, Toleh only ever points at the file and never copies it.
public struct Song: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var artist: String?
    /// The system's own way to find the file again, also after it is moved or renamed.
    public var bookmark: Data
    public var duration: Double
    /// How long the file says it is. That is more where a download was cut off, or where it holds hours of music.
    public var promised: Double
    /// When the beats are, in seconds, in time order.
    public var beats: [Double]
    /// Which of them start a bar.
    public var bars: [Int]
    /// How clear the beat is, from 0 to 1.
    public var sureness: Double
    /// How full it sounds from each beat to the next, from 0, the quietest part of this song, to 1.
    public var fullness: [Double]
    /// How different it goes on from each bar, from 0 to 1.
    public var news: [Double]
    /// How loud it is all through, for drawing: 0 to 255 for every twentieth of a second.
    public var levels: Data
    /// How loud all of it is on average, in decibels.
    public var loudness: Double
    /// The loudest single moment. At 1 it is as loud as a file can hold.
    public var peak: Double
    /// The name of the file, if it is one of the songs that come with Toleh. Those need no bookmark.
    public var own: String?

    /// Seconds between two of the `levels`.
    public static let fine = 0.05

    public init(id: UUID = UUID(), name: String, artist: String? = nil, bookmark: Data = Data(), duration: Double, promised: Double? = nil, beats: [Double] = [], bars: [Int] = [], sureness: Double = 1, fullness: [Double] = [], news: [Double] = [], levels: Data = Data(), loudness: Double = -14, peak: Double = 1, own: String? = nil) {
        (self.id, self.name, self.artist, self.bookmark, self.duration, self.beats, self.bars) = (id, name, artist, bookmark, duration, beats, bars)
        (self.promised, self.sureness, self.fullness, self.news, self.levels, self.loudness, self.peak, self.own) = (promised ?? duration, sureness, fullness, news, levels, loudness, peak, own)
    }

    /// Music without a steady beat, such as slow strings, is fine too. There just is nothing to cut on.
    public var hasBeat: Bool { beats.count > 8 && sureness > 0.62 }

    /// Beats in a minute. The usual gap counts, not the average: a song may stop for a moment.
    public var tempo: Double? {
        let gaps = zip(beats.dropFirst(), beats).map(-).sorted()
        guard hasBeat, let gap = gaps.isEmpty ? nil : gaps[gaps.count / 2], gap > 0 else { return nil }
        // Beats are only known to a few thousandths of a second. Over several of them that evens out.
        let near = gaps.filter { abs($0 / gap - 1) < 0.08 }
        return 60 / (near.reduce(0, +) / Double(near.count))
    }
}

// MARK: Reading files written by older and newer versions

extension Song {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(), name: try c.decode(String.self, forKey: .name), artist: try c.decodeIfPresent(String.self, forKey: .artist), bookmark: try c.decodeIfPresent(Data.self, forKey: .bookmark) ?? Data(),
                  duration: try c.decode(Double.self, forKey: .duration), promised: try c.decodeIfPresent(Double.self, forKey: .promised), beats: try c.decodeIfPresent([Double].self, forKey: .beats) ?? [], bars: try c.decodeIfPresent([Int].self, forKey: .bars) ?? [],
                  sureness: try c.decodeIfPresent(Double.self, forKey: .sureness) ?? 1, fullness: try c.decodeIfPresent([Double].self, forKey: .fullness) ?? [], news: try c.decodeIfPresent([Double].self, forKey: .news) ?? [],
                  levels: try c.decodeIfPresent(Data.self, forKey: .levels) ?? Data(), loudness: try c.decodeIfPresent(Double.self, forKey: .loudness) ?? -14, peak: try c.decodeIfPresent(Double.self, forKey: .peak) ?? 1, own: try c.decodeIfPresent(String.self, forKey: .own))
        // Everything else relies on these being in order.
        guard duration.isFinite, duration > 0, zip(beats, beats.dropFirst()).allSatisfy({ $0 < $1 }), zip(bars, bars.dropFirst()).allSatisfy({ $0 < $1 }), bars.allSatisfy(beats.indices.contains) else {
            throw DecodingError.dataCorruptedError(forKey: .beats, in: c, debugDescription: "Beats out of order")
        }
    }
}
