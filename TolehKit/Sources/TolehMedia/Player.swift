import AVFoundation
import Foundation
import QuartzCore
import TolehCore

/// Plays the project. It delivers whole 360 frames; where to look is decided when they are drawn.
@MainActor public final class Player {
    /// The frame to draw, and the clip it belongs to.
    public private(set) var shot: (shot: Shot, clip: Clip.ID)?
    public private(set) var isPlaying = false
    /// Called when playing stops by itself, at the end or because something went wrong.
    public var stopped: (Error?) -> Void = { _ in }

    private let player = AVPlayer()
    private var output: AVPlayerItemVideoOutput?
    private var stash = Stash()
    private var parts: [Part] = []
    private var loud: Loud?
    private var under: Under?
    private var channels = Cut.Channels()
    private var length = 0.0
    /// The moment last asked for. The player itself only gets there a little later.
    private var target: Double?
    private var isSeeking = false
    private var wantsExact = true
    private var observers: [NSObjectProtocol] = []
    private var watching: NSKeyValueObservation?

    /// What a clip needs the player to know. The rest, such as where it looks, never interrupts playing.
    private struct Part: Equatable {
        var id: Clip.ID, footage: Footage.ID, start: Double, end: Double, speed: Double
        init(_ c: Clip) { (id, footage, start, end, speed) = (c.id, c.footage, c.start, c.end, c.speed) }
    }

    /// Everything that decides how loud it is. That can change while it plays.
    private struct Loud: Equatable {
        var clips: [[Double]], voices: [[Voice]], music: Music?
        init(_ p: Project) {
            clips = p.clips.indices.map { let f = Showing.fades(p, $0); return [p.clips[$0].volume, f.in, f.out] }
            (voices, music) = (p.footage.map(\.voices), p.music)
        }
    }

    /// The part of the song that plays.
    private struct Under: Equatable { var song: Song.ID, from: Double, file: URL }

    public init() {
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// Seconds into the finished video.
    public var time: Double {
        if let target { return target }
        let t = player.currentTime().seconds   // Not a number while there is nothing to play.
        return t.isFinite ? t.clamped(0...length) : 0
    }

    /// Shows this project from now on, staying at the same moment. Cheap when nothing changed that matters to playing.
    /// - Parameter tune: the project's song. Without it, the project plays as if it had none.
    public func load(_ project: Project, _ sources: [Footage.ID: Source], with tune: Tune? = nil, at moment: Double? = nil) throws {
        var project = project
        if tune == nil { project.music = nil }
        let new = project.clips.filter { sources[$0.footage] != nil }.map(Part.init), loud = Loud(project), under = project.music.flatMap { m in tune.map { Under(song: m.song.id, from: m.from, file: $0.url) } }
        if new == parts, under == self.under, let item = player.currentItem {
            if loud != self.loud { item.audioMix = Cut.audio(Mix(project), channels) }
            self.loud = loud
            if let moment { seek(to: moment) }
            return
        }
        let at = moment ?? time, stash = Stash(), cut = try Cut(project, sources, tune, stash: stash)
        (parts, self.loud, self.under, channels, length, self.stash) = (new, loud, under, cut.channels, project.duration, stash)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        // A player that goes away in the middle of a seek is never let go of by the system, and its files stay open: after
        // closing the project, the disk they are on couldn't be ejected.
        player.currentItem?.cancelPendingSeeks()
        guard !new.isEmpty else {
            player.replaceCurrentItem(with: nil)
            (shot, output, target) = (nil, nil, nil)
            return
        }
        let item = AVPlayerItem(asset: cut.composition)
        item.videoComposition = cut.video
        item.audioMix = Cut.audio(Mix(project), channels)
        item.audioTimePitchAlgorithm = .spectral
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(out)
        output = out
        observers = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.ended(nil) } },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] n in
                let e = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                MainActor.assumeIsolated { self?.ended(e) }
            },
        ]
        watching = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let e = item.error
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(e) } }
        }
        player.replaceCurrentItem(with: item)
        isSeeking = false
        seek(to: at)
        if isPlaying { player.play() }
    }

    private func ended(_ error: Error?) {
        isPlaying = false
        stopped(error)
    }

    public func play() {
        guard player.currentItem != nil else { return }
        if time >= length - 0.02 { seek(to: 0) }
        isPlaying = true
        player.play()
    }

    public func pause() {
        isPlaying = false
        player.pause()
        // Stop on a whole frame, the one that shows.
        if target == nil { seek(to: time) }
    }

    /// - Parameter exact: false while you drag along the timeline, when keeping up matters more than the very frame.
    public func seek(to moment: Double, exact: Bool = true) {
        // The very end belongs to no frame.
        target = moment.clamped(0...max(0, length - 0.001))
        wantsExact = exact
        next()
    }

    /// One seek at a time, always to the latest place asked for.
    private func next() {
        guard !isSeeking, let to = target, player.currentItem != nil else { return }
        isSeeking = true
        let exact = wantsExact, slack = exact ? CMTime.zero : CMTime(seconds: 0.4, preferredTimescale: 600), item = player.currentItem
        player.seek(to: Stretch.time(to), toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.player.currentItem === item else { return }
                self.isSeeking = false
                if self.target == to, self.wantsExact == exact { if exact { self.target = nil } } else { self.next() }
            } }
        }
    }

    /// A frame that was asked for isn't here yet, or more are coming.
    public var isBusy: Bool { player.currentItem != nil && (isPlaying || isSeeking || target != nil || shot == nil) }

    /// Picks up a new frame if there is one. Call it for every refresh of the screen.
    public func refresh() -> Bool {
        guard let output else { return false }
        let t = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: t), let b = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil), let s = stash.take(Passer.number(on: b)) else { return false }
        shot = s
        return true
    }

    /// How many frames are waiting. For tests.
    var waiting: Int { stash.count }
}
