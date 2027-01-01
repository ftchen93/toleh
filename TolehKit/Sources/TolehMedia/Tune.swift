import AVFoundation
import Foundation
import TolehCore

public enum TuneError: LocalizedError, Equatable {
    case noSound(String), locked(String), short(String), damaged(String)

    public var errorDescription: String? {
        switch self {
        case .noSound(let n): "“\(n)” isn’t a song Toleh can open."
        case .locked(let n): "“\(n)” is copy-protected."
        case .short(let n): "“\(n)” is too short for a song."
        case .damaged(let n): "“\(n)” can’t be read to the end."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .noSound: "Toleh opens songs as MP3, M4A, WAV, AIFF and FLAC files."
        case .locked: "Songs from Apple Music and other streaming services only play in their own apps. Choose a file you downloaded or bought."
        case .short: "Choose one that lasts at least five seconds."
        case .damaged: "The file seems to be damaged, or its download was cut off. Try downloading it again."
        }
    }
}

/// A song that is open and ready to play. Its seconds start with the first sound in the file.
public final class Tune: @unchecked Sendable {
    public let url: URL
    let asset: AVURLAsset
    let track: AVAssetTrack
    /// When that is on the file's own clock.
    private let zero: Double
    public let duration: Double
    /// As it says in the file, or else the file's name.
    public let title: String
    public let artist: String?

    public static func open(_ url: URL) async throws -> Tune { try await Tune(url) }

    private init(_ url: URL) async throws {
        let name = url.lastPathComponent
        self.url = url
        // Without this, times in an MP3 are only guessed, and the beats would drift off.
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        if (try? await asset.load(.hasProtectedContent)) == true { throw TuneError.locked(name) }
        guard let t = try? await asset.loadTracks(withMediaType: .audio).first, let (range, isReady) = try? await t.load(.timeRange, .isPlayable), range.start.seconds.isFinite, range.duration.seconds.isFinite, isReady else { throw TuneError.noSound(name) }
        (track, zero, duration) = (t, range.start.seconds, range.duration.seconds)
        guard duration >= 5 else { throw TuneError.short(name) }
        func text(_ all: [AVMetadataItem], _ id: AVMetadataIdentifier) async -> String? {
            guard let i = AVMetadataItem.metadataItems(from: all, filteredByIdentifier: id).first, let s = try? await i.load(.stringValue) else { return nil }
            let words = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : words
        }
        let about = (try? await asset.load(.commonMetadata)) ?? []
        title = await text(about, .commonIdentifierTitle) ?? (name as NSString).deletingPathExtension
        artist = await text(about, .commonIdentifierArtist)
    }

    /// Whether this is the file that a song was heard in, wherever it is now.
    public func belongs(to song: Song) -> Bool { abs(duration - song.promised) < 0.5 }

    /// Between the song's seconds and the file's own.
    func trackTime(_ time: Double) -> CMTime { CMTime(seconds: time + zero, preferredTimescale: 120_000) }
    func time(_ track: CMTime) -> Double { track.seconds - zero }
}
