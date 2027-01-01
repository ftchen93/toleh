import AppKit
import ImageIO
import Observation
import TolehCore
import TolehMedia
import UniformTypeIdentifiers

/// Small pictures of clips, as in the timeline.
///
/// Reading a frame of 8K footage takes a while, so that happens once for each, in the background. What is kept is a tiny
/// picture of everything around the camera. Looking elsewhere then redraws the thumbnails at once.
@MainActor @Observable final class Thumbs {
    private struct Place: Hashable { var footage: Footage.ID, frame: Int }
    private struct Ask: Hashable { var place: Place, aim: Aim, steady: Steady, shape: Shape, height: Double, finish: Finish }
    private struct Slot: Hashable { var clip: Clip.ID, time: Double, height: Double, mood: Mood }

    /// Goes up when there are new ones.
    private(set) var version = 0
    @ObservationIgnored private var small: [Place: Shot] = [:]
    @ObservationIgnored private var drawn: [Ask: CGImage] = [:]
    /// What was last seen at a place in the timeline, to go on showing for a moment.
    @ObservationIgnored private var latest: [Slot: CGImage] = [:]
    /// When the next new ones may be drawn, and what was decided for everything that is drawn right now.
    @ObservationIgnored private var rested = ContinuousClock.now
    @ObservationIgnored private var mayDraw: Bool?
    @ObservationIgnored private var catchingUp: Task<Void, Never>?
    @ObservationIgnored private var waiting: [(Place, Source)] = []
    /// How often each was tried.
    @ObservationIgnored private var asked: [Place: Int] = [:]
    @ObservationIgnored private var busy = 0

    static let height = 60.0

    /// Nil until it has been read; `version` goes up when it's there.
    /// - Parameter height: at most this high, in points.
    func image(_ clip: Clip, _ source: Source, at time: Double, _ shape: Shape, _ mood: Mood, height: Double = Thumbs.height) -> CGImage? {
        // Cameras write a full picture every second or two, and those are quick to read. Some files have far fewer.
        var frame = source.nearestFull(time)
        if abs(source.frameTimes[frame] - time) > 1.2 { frame = source.frame(at: time.rounded()) }
        let place = Place(footage: clip.footage, frame: frame)
        guard let s = small[place] else {
            want(place, source)
            return nil
        }
        var aim = clip.path.aim(at: time)
        aim.yaw = aim.yaw.wrapped.rounded()
        (aim.pitch, aim.lean, aim.fov) = (aim.pitch.rounded(), aim.lean.rounded(), aim.fov.rounded())
        let finish = Finish(clip.light, mood), ask = Ask(place: place, aim: aim, steady: clip.steady, shape: shape, height: height, finish: finish), slot = Slot(clip: clip.id, time: time, height: height, mood: mood)
        if let i = drawn[ask] {
            latest[slot] = i
            return i
        }
        if let old = latest[slot], abs(Double(old.width) / Double(old.height) - shape.aspect) < 0.03, !isTimeToDraw() { return old }
        if drawn.count > 1500 { (drawn, latest) = ([:], [:]) }
        let size = shape.size(short: Int(2 * height * min(1, shape.aspect)))
        let i = Painter.shared.image(s, Look(.flat(aim, aspect: shape.aspect), steady: clip.steady, finish: finish), width: size.width, height: size.height)
        drawn[ask] = i
        latest[slot] = i
        return i
    }

    /// While you turn the view, all of them change all the time. A few times a second is enough to follow that, and
    /// leaves the time for the big picture.
    private func isTimeToDraw() -> Bool {
        if let mayDraw { return mayDraw }
        let now = ContinuousClock.now, yes = now >= rested
        // One answer for the whole row, which is drawn in one go.
        mayDraw = yes
        DispatchQueue.main.async { self.mayDraw = nil }
        if yes {
            rested = now + .milliseconds(120)
        } else if catchingUp == nil {
            catchingUp = Task {
                try? await Task.sleep(until: rested)
                catchingUp = nil
                version += 1
            }
        }
        return yes
    }

    /// Lets go of the videos too.
    func forget() { (small, drawn, latest, waiting) = ([:], [:], [:], []) }

    private func want(_ p: Place, _ s: Source) {
        guard asked[p] == nil else { return }
        asked[p] = 1
        waiting.append((p, s))
        next()
    }

    private func next() {
        // The newest first: that's what you are looking at. Two at a time keeps playing smooth.
        guard busy < 2, let (place, source) = waiting.popLast() else { return }
        busy += 1
        Task {
            let s = await apart { (try? source.shot(at: source.frameTimes[place.frame])).flatMap { Painter.shared.small($0) } }
            busy -= 1
            if let s {
                small[place] = s
                version += 1
            } else if let n = asked[place], n < 4 {
                // The video decoder can be busy with something else.
                asked[place] = n + 1
                try? await Task.sleep(for: .seconds(0.5))
                waiting.append((place, source))
            }
            next()
        }
    }
}

nonisolated enum Photo {
    /// In sRGB, which every phone, site and printer shows the same.
    static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB), let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let d = NSMutableData()
        guard let i = c.makeImage(), let out = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, i, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(out) ? d as Data : nil
    }
}

/// Times in words.
enum Clock {
    /// 1:02:03 or 0:12
    static func text(_ s: Double) -> String {
        let n = Int(max(0, s) + 0.0005), (h, m) = (n / 3600, n / 60 % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, n % 60) : String(format: "%d:%02d", m, n % 60)
    }
    /// 0:12.34
    static func fine(_ s: Double) -> String {
        let n = Int((max(0, s) * 100 + 0.05).rounded(.down))
        return text(Double(n / 100)) + String(format: ".%02d", n % 100)
    }
    /// 0.12.34, for file names, which can't have colons.
    static func file(_ s: Double) -> String { fine(s).replacingOccurrences(of: ":", with: ".") }
}
