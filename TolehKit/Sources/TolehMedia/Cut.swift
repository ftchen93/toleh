import AVFoundation
import Foundation
import TolehCore

/// A clip's place in the finished video, and the footage that belongs to every moment of it.
final class Stretch: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    /// Which clip of the project it is.
    let index: Int
    let clip: Clip
    let source: Source
    /// What it shows, together with the ways from the clip before and to the one after.
    let showing: Showing
    let begin: Double
    let length: Double
    let timeRange: CMTimeRange
    let stash: Stash?

    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let requiredSourceTrackIDs: [NSValue]?

    init(_ index: Int, _ showing: Showing, _ source: Source, begin: Double, tracks: [CMPersistentTrackID] = [], stash: Stash? = nil) {
        (self.index, clip, self.source, self.showing, self.begin, self.stash) = (index, showing.clip, source, showing, begin, stash)
        length = clip.length
        timeRange = CMTimeRange(start: Self.time(begin), end: Self.time(begin + length))
        requiredSourceTrackIDs = tracks.map { NSNumber(value: $0) }
    }

    /// The project's clips in a row, leaving out those without footage.
    static func row(_ project: Project, _ sources: [Footage.ID: Source]) -> [Stretch] {
        project.clips.indices.compactMap { i in
            let c = project.clips[i]
            guard let s = sources[c.footage], c.length > 1e-4 else { return nil }
            return Stretch(i, Showing(project, i), s, begin: project.begins(i))
        }
    }

    /// Fine enough for every usual frame rate to come out whole.
    static func time(_ seconds: Double) -> CMTime { CMTime(value: CMTimeValue((seconds * 120_000).rounded()), timescale: 120_000) }

    /// The part of the footage that plays. It starts just inside the first frame: right on the edge, a rounding error
    /// somewhere in the system would show the frame before, but steady it like this one.
    var used: (from: Double, to: Double) { (clip.start + 0.15 / source.frameRate, clip.end) }

    /// Where the view is in its move, `time` seconds into the finished video.
    func footageTime(at time: Double) -> Double { (clip.start + (time - begin) * clip.speed).clamped(clip.start...clip.end) }

    /// The frame that shows then.
    func frame(at time: Double) -> Int {
        let (a, b) = used
        return source.lastFrame(from: a + ((time - begin) / length).clamped(0...1) * (b - a) - 1e-9)
    }
}

/// The project as AVFoundation plays it: the used parts of the footage, one after the other. (A finished video is put
/// together by `Exporter` and `Soundtrack` instead.)
struct Cut {
    let composition = AVMutableComposition()
    let video = AVMutableVideoComposition()
    /// Which track has the clips' own sound, and which one the song.
    private(set) var channels = Channels()

    struct Channels { var own: CMPersistentTrackID?, song: CMPersistentTrackID? }

    /// - Parameters:
    ///   - tune: the project's song, if that is to be heard.
    ///   - stash: where the frames go.
    init(_ project: Project, _ sources: [Footage.ID: Source], _ tune: Tune? = nil, stash: Stash) throws {
        var pictures = [AVMutableCompositionTrack](), sound: AVMutableCompositionTrack?
        // Nothing may go on for longer than the pictures do, not even by the smallest step there is: past the last instruction
        // the system draws no picture at all, and while it is paused it then doesn't draw the others either.
        func insert(_ track: AVAssetTrack, _ source: Source, _ from: Double, _ to: Double, into: AVMutableCompositionTrack, at begin: Double, lasting: Double, until last: CMTime) throws {
            let range = CMTimeRange(start: source.trackTime(from), end: source.trackTime(to)), at = Stretch.time(begin)
            try into.insertTimeRange(range, of: track, at: at)
            into.scaleTimeRange(CMTimeRange(start: at, duration: range.duration), toDuration: min(Stretch.time(begin + lasting), last) - at)
        }
        var stretches: [Stretch] = []
        for s in Stretch.row(project, sources) {
            let (clip, source, begin) = (s.clip, s.source, s.begin)
            for (n, track) in source.pictures.enumerated() {
                if pictures.count <= n { pictures.append(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!) }
                try insert(track, source, s.used.from, s.used.to, into: pictures[n], at: begin, lasting: clip.length, until: s.timeRange.end)
            }
            if let has = source.sound {
                let a = max(clip.start, has.from), b = min(clip.end, has.to)
                if b - a > 0.001 {
                    if sound == nil { sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }
                    try insert(has.track, source, a, b, into: sound!, at: begin + (a - clip.start) / clip.speed, lasting: (b - a) / clip.speed, until: s.timeRange.end)
                }
            }
            stretches.append(Stretch(s.index, s.showing, source, begin: begin, tracks: pictures.prefix(source.pictures.count).map(\.trackID), stash: stash))
        }
        channels.own = sound?.trackID
        if let tune, let pieces = project.music?.pieces(project.duration), !pieces.isEmpty, let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let last = stretches.last?.timeRange.end ?? .zero
            for p in pieces {
                let at = Stretch.time(p.at), long = min(Stretch.time(p.end), last) - at
                if long > .zero { try track.insertTimeRange(CMTimeRange(start: tune.trackTime(p.from), duration: long), of: tune.track, at: at) }
            }
            channels.song = track.trackID
        }
        let rate = Self.frameRate(project, sources)
        video.customVideoCompositorClass = Passer.self
        video.renderSize = Passer.size
        video.frameDuration = Self.frameDuration(rate)
        video.instructions = stretches
    }

    /// The same for the system.
    static func audio(_ mix: Mix, _ channels: Channels) -> AVMutableAudioMix {
        func parameters(_ track: CMPersistentTrackID?, _ curves: [Mix.Curve]) -> AVMutableAudioMixInputParameters? {
            guard let track else { return nil }
            let p = AVMutableAudioMixInputParameters()
            p.trackID = track
            for c in curves {
                for (a, b) in zip(c.points, c.points.dropFirst()) {
                    let range = CMTimeRange(start: Stretch.time(a.time), end: Stretch.time(b.time))
                    if range.duration > .zero { p.setVolumeRamp(fromStartVolume: Float(a.gain), toEndVolume: Float(b.gain), timeRange: range) }
                }
            }
            return p
        }
        let out = AVMutableAudioMix()
        out.inputParameters = [parameters(channels.own, mix.clips), parameters(channels.song, [mix.music])].compactMap { $0 }
        return out
    }

    /// The finished video runs at the rate of its first clip, which is what most of it will be; no more than 60.
    static func frameRate(_ project: Project, _ sources: [Footage.ID: Source]) -> Double {
        var r = project.clips.first.flatMap { sources[$0.footage]?.frameRate } ?? 30
        while r > 61 { r /= 2 }
        return r
    }

    /// 1001/30000 of a second rather than 0.0333666.
    static func frameDuration(_ rate: Double) -> CMTime {
        let whole = rate.rounded()
        if abs(rate - whole) < 1e-6 { return CMTime(value: 1, timescale: CMTimeScale(whole)) }
        if abs(rate - whole * 1000 / 1001) < 1e-3 { return CMTime(value: 1001, timescale: CMTimeScale(whole * 1000)) }
        return CMTime(seconds: 1 / rate, preferredTimescale: 120_000)
    }
}

/// Frames on their way from the player to the screen.
///
/// The player wants a finished picture from us, but where you look can change while it is paused, and dragging has to
/// feel immediate. So it gets a tiny picture with only a number on it, and the frames themselves wait here.
final class Stash: @unchecked Sendable {
    private let lock = NSLock()
    private var shots: [UInt32: (Shot, Clip.ID)] = [:]
    private var next: UInt32 = 1

    func put(_ shot: Shot, _ clip: Clip.ID) -> UInt32 {
        lock.withLock {
            let id = next
            next += 1
            shots[id] = (shot, clip)
            // Nobody is looking, as when the window is hidden: don't let frames of 40 MB and more pile up.
            if shots.count > 24, let old = shots.keys.min() { shots[old] = nil }
            return id
        }
    }

    /// Also forgets everything before it.
    func take(_ id: UInt32) -> (Shot, Clip.ID)? {
        lock.withLock {
            let found = shots[id]
            for k in shots.keys where k < id { shots[k] = nil }
            return found
        }
    }

    var count: Int { lock.withLock { shots.count } }
}

/// Hands frames to the stash instead of drawing them.
final class Passer: NSObject, AVVideoCompositing, @unchecked Sendable {
    static let size = CGSize(width: 32, height: 16)

    // Eight bits are plenty for looking at while editing, and take half the memory.
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
    // Without these the system would turn HDR footage into ordinary colours by its own rules, unlike the finished video.
    var supportsWideColorSourceFrames: Bool { true }
    var supportsHDRSourceFrames: Bool { true }

    func renderContextChanged(_ context: AVVideoCompositionRenderContext) {}

    func startRequest(_ r: AVAsynchronousVideoCompositionRequest) {
        guard let s = r.videoCompositionInstruction as? Stretch, let out = r.renderContext.newPixelBuffer() else { return r.finish(with: CocoaError(.featureUnsupported)) }
        let time = r.compositionTime.seconds, buffers = (s.requiredSourceTrackIDs ?? []).compactMap { r.sourceFrame(byTrackID: ($0 as! NSNumber).int32Value) }
        var id: UInt32 = 0
        if buffers.count == s.source.pictures.count {
            id = s.stash?.put(Shot(source: s.source, frame: s.frame(at: time), time: s.footageTime(at: time), buffers: buffers), s.clip.id) ?? 0
        }
        CVPixelBufferLockBaseAddress(out, [])
        CVPixelBufferGetBaseAddress(out)!.storeBytes(of: id, as: UInt32.self)
        CVPixelBufferUnlockBaseAddress(out, [])
        r.finish(withComposedVideoFrame: out)
    }

    static func number(on buffer: CVPixelBuffer) -> UInt32 {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return CVPixelBufferGetBaseAddress(buffer)!.load(as: UInt32.self)
    }
}
