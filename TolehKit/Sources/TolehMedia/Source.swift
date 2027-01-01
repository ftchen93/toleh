import AVFoundation
import Foundation
import simd
import TolehCore

public enum SourceError: LocalizedError, Equatable {
    case notVideo(String), notSphere(String), smallCopy(String), oneLens(String), unknownLenses(String)

    public var errorDescription: String? {
        switch self {
        case .notVideo(let n): "“\(n)” isn’t a video Toleh can open."
        case .notSphere(let n): "“\(n)” is an ordinary video, not a 360 one."
        case .smallCopy(let n): "“\(n)” is the small preview copy the camera keeps for itself."
        case .oneLens(let n): "“\(n)” holds only one of the two lenses."
        case .unknownLenses(let n): "Toleh can’t read how the lenses in “\(n)” fit together."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .notVideo: "Toleh opens .insv files straight from an Insta360 X-series camera, and 360 videos (MP4 or MOV) that are twice as wide as they are high."
        case .notSphere: "Choose a file recorded in 360 mode: an .insv file, or a video that is twice as wide as it is high."
        case .smallCopy: "Open the .insv file with the same number instead."
        case .oneLens, .unknownLenses: "In Insta360 Studio, export it as a 360 video (2:1), then open that file here."
        }
    }
}

/// A 360 video that is open and ready to play.
public final class Source: @unchecked Sendable {
    public let url: URL
    let asset: AVURLAsset
    /// One track with the whole sphere, or the tracks that hold the two lenses.
    let pictures: [AVAssetTrack]
    /// The sound, and which part of the footage has it: it can start later than the picture, or end before it.
    struct Sound { var track: AVAssetTrack, from: Double, to: Double }
    let sound: Sound?
    /// When every frame starts, in seconds from the first.
    public let frameTimes: [Double]
    /// The frames that are stored as full pictures. The rest only store what changed.
    let fullFrames: [Int]
    /// When the first frame starts on the file's own clock.
    private let zero: Double
    /// Whether it is stored in ten bits.
    let isDeep: Bool
    private let isFullRange: Bool
    public let frameRate: Double
    public let duration: Double
    /// Pixels in one track.
    public let size: SIMD2<Int>
    /// Nil when the footage is already one picture of the whole sphere.
    public let rig: LensRig?
    public let motion: Motion?
    public let camera: String?
    /// When it was filmed, if there is anything that says so.
    public let filmed: Date?
    /// When each frame was taken, on the motion sensor's clock.
    private let clock: [Double]

    /// What AVFoundation needs to be told about a file whose ending it doesn't know.
    static func options(_ url: URL) -> [String: Any] {
        ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) ? [:] : [AVURLAssetOverrideMIMETypeKey: "video/mp4"]
    }

    public static func open(_ url: URL) async throws -> Source { try await Source(url) }

    private init(_ url: URL) async throws {
        let name = url.lastPathComponent
        self.url = url
        if url.pathExtension.lowercased() == "lrv" { throw SourceError.smallCopy(name) }
        asset = AVURLAsset(url: url, options: Self.options(url).merging([AVURLAssetPreferPreciseDurationAndTimingKey: true]) { a, _ in a })
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), let first = tracks.first else { throw SourceError.notVideo(name) }
        let (natural, rate, range, formats, edits, isListed) = try await first.load(.naturalSize, .nominalFrameRate, .timeRange, .formatDescriptions, .segments, .canProvideSampleCursors)
        size = SIMD2(Int(natural.width), Int(natural.height))
        guard size.x > 0, size.y > 0, !formats.isEmpty, range.start.seconds.isFinite, range.duration.seconds.isFinite, rate.isFinite else { throw SourceError.notVideo(name) }

        var file: CameraFile?
        if !url.pathExtension.isEmpty { file = try? CameraFile.read(url, tracks: tracks.count) }
        let isSphere = abs(Double(size.x) / Double(size.y) - 2) < 0.02
        if url.pathExtension.lowercased() == "insv" || (file?.rig != nil && tracks.count == 2 && size.x == size.y) {
            // Straight from the camera. An .insv can't be shown without knowing its lenses.
            guard let file else { throw SourceError.unknownLenses(name) }
            if file.isHalf, !isSphere { throw SourceError.oneLens(name) }
            guard let r = file.rig, tracks.count == 2 && size.x == size.y || tracks.count == 1 && isSphere else { throw SourceError.unknownLenses(name) }
            rig = r
            pictures = tracks
            camera = file.model
            motion = file.motion.flatMap { Motion($0, readout: file.readout) }
        } else {
            guard isSphere else { throw SourceError.notSphere(name) }
            (rig, camera, motion, pictures) = (nil, nil, nil, [first])
        }

        // The exact time of every frame. Steadying needs it: guessing half a frame wrong would add shake.
        var found = [(time: Double, full: Bool)]()
        let start = range.start.seconds, length = range.duration.seconds
        if isListed, let c = first.makeSampleCursorAtFirstSampleInDecodeOrder() {
            // Frames count time on the recording's clock. The file can start that clock late or skip a part of it, and
            // frames that fall outside exist only to help others; they never show.
            let shown = edits.filter { !$0.isEmpty }.map(\.timeMapping)
            repeat {
                let t = c.presentationTimeStamp.seconds, full = c.currentSampleSyncInfo.sampleIsFullSync.boolValue
                for e in shown where t > e.source.start.seconds - 1e-4 && t < e.source.end.seconds - 1e-4 {
                    let speed = e.source.duration.seconds > 0 ? e.target.duration.seconds / e.source.duration.seconds : 1
                    found.append((e.target.start.seconds + (t - e.source.start.seconds) * speed, full))
                }
            } while c.stepInDecodeOrder(byCount: 1) == 1
            found.sort { $0.time < $1.time }
        }
        if found.count < 2 {
            let n = max(1, Int((length * Double(rate)).rounded()))
            found = (0..<n).map { (start + Double($0) / Double(max(rate, 1)), $0 == 0) }
        }
        zero = found[0].time
        if let t = try? await asset.loadTracks(withMediaType: .audio).first, let r = try? await t.load(.timeRange), r.start.seconds.isFinite, r.end.seconds.isFinite {
            sound = Sound(track: t, from: r.start.seconds - zero, to: r.end.seconds - zero)
        } else {
            sound = nil
        }
        let times = found.map { $0.time - found[0].time }
        frameTimes = times
        fullFrames = found.indices.filter { found[$0].full }
        // The usual gap between frames, not the average: a camera can drop one.
        let gaps = zip(times.dropFirst(), times).map(-).sorted()
        let gap = gaps.isEmpty ? 1 / Double(max(rate, 1)) : gaps[gaps.count / 2]
        frameRate = Self.tidy(1 / max(gap, 1e-3))
        duration = min(start + length - zero, times[times.count - 1] + 1 / frameRate)
        // A damaged file can claim to end before it starts.
        guard duration > 0 else { throw SourceError.notVideo(name) }
        let about = formats[0]
        func note(_ key: CFString) -> Any? { CMFormatDescriptionGetExtension(about, extensionKey: key) }
        isFullRange = (note(kCMFormatDescriptionExtension_FullRangeVideo) as? Bool) ?? false
        isDeep = ((note(kCMFormatDescriptionExtension_BitsPerComponent) as? Int) ?? 8) > 8
        // A camera that notes when each frame was taken is believed as long as it notes all of them.
        let noted = file?.frameClock ?? []
        clock = noted.count >= times.count - 1 ? noted : []
        filmed = await Self.filmed(url)
    }

    /// When a video was filmed. Cameras write that into the name of the file, and most other files have it inside.
    public static func filmed(_ url: URL) async -> Date? {
        if let named = Footage.filmed(name: url.lastPathComponent) { return named }
        // A clock that nobody ever set counts from long ago.
        if let item = try? await AVURLAsset(url: url, options: options(url)).load(.creationDate), let d = try? await item.load(.dateValue), d.timeIntervalSince1970 > 631_152_000 { return d }
        return (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }

    /// The same footage as one small picture of everything around the camera, for thumbnails.
    /// Several threads ask for it at once, which a lazy property can't take.
    var small: Source {
        lock.withLock {
            if let made { return made }
            let new = Source(size: SIMD2(512, 256), motion: motion, frameTimes: frameTimes, frameRate: frameRate, clock: clock)
            made = new
            return new
        }
    }
    private let lock = NSLock()
    private var made: Source?

    /// Also for tests: made-up footage that never touches the disk.
    init(size: SIMD2<Int>, rig: LensRig? = nil, motion: Motion? = nil, frameTimes: [Double] = [0], frameRate: Double = 30, clock: [Double] = []) {
        url = URL(fileURLWithPath: "/dev/null")
        asset = AVURLAsset(url: url)
        (pictures, sound, fullFrames, zero, isDeep, isFullRange, camera, filmed) = ([], nil, [0], 0, false, false, nil, nil)
        self.clock = clock
        (self.size, self.rig, self.motion, self.frameTimes, self.frameRate) = (size, rig, motion, frameTimes, frameRate)
        duration = Double(frameTimes.count) / frameRate
    }

    /// 29.97 rather than 29.9700187.
    private static func tidy(_ rate: Double) -> Double {
        for r in [24000.0 / 1001, 24, 25, 30000.0 / 1001, 30, 48, 50, 60000.0 / 1001, 60, 100, 120000.0 / 1001, 120, 240] where abs(rate - r) < r * 0.0004 { return r }
        return rate
    }

    /// Which frame shows at a time. Times that were rounded a hair too low still find their frame.
    public func frame(at time: Double) -> Int { lastFrame(from: time + 2e-4) }

    /// The last frame that starts at or before exactly this time.
    func lastFrame(from time: Double) -> Int {
        var (lo, hi) = (0, frameTimes.count)
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if frameTimes[mid] <= time { lo = mid } else { hi = mid }
        }
        return lo
    }

    private func sensorTime(_ frame: Int) -> Double { clock.isEmpty ? frameTimes[frame] : clock[min(frame, clock.count - 1)] }

    public func pose(of frame: Int, _ steady: Steady) -> Motion.Pose { motion?.pose(at: sensorTime(frame), steady) ?? .still }

    public func turned(_ aim: Aim, at time: Double, from old: Steady, to new: Steady) -> Aim { motion?.turned(aim, at: sensorTime(frame(at: time)), from: old, to: new) ?? aim }

    /// Between Toleh's seconds, which start at the first frame, and the file's own.
    func trackTime(_ time: Double) -> CMTime { CMTime(seconds: time + zero, preferredTimescale: 120_000) }
    func time(_ track: CMTime) -> Double { track.seconds - zero }

    /// The way the footage itself is stored, so that nothing gets lost or converted on the way to the graphics chip.
    func pixelFormat(deep: Bool) -> OSType {
        deep && isDeep ? (isFullRange ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            : (isFullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    public func footage(bookmark: Data) -> Footage {
        Footage(name: url.lastPathComponent, bookmark: bookmark, duration: duration, frameRate: frameRate, camera: camera, hasMotion: motion != nil, hasSound: sound != nil)
    }
}
