import AVFoundation
import CoreImage
import Foundation
import simd
import SoundAnalysis
import TolehCore
import Vision

/// Raised from anywhere to stop something that is busy on another thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var up = false
    func raise() { lock.withLock { up = true } }
    var isUp: Bool { lock.withLock { up } }
}

/// Goes through a whole video once and notes who is there, what it looks like and what there is to hear.
///
/// It looks around about every two seconds, always at a full picture where the file has one, so that ten minutes of
/// footage take one or two, not ten. Everything happens on this Mac.
public enum Watcher {
    /// - Parameter progress: how far it is, from 0 to 1, and what was just seen. Comes from another thread.
    public static func watch(_ source: Source, progress: @escaping @Sendable (Double, Glance?) -> Void) async throws -> Watched {
        let stop = Flag()
        return try await withTaskCancellationHandler {
            async let heard = apart(.utility) { try listen(to: source, stop) }
            async let glances = apart(.utility) { try look(through: source, stop, progress) }
            async let turning = apart(.utility) { swings(source) }
            return try await Watched(duration: source.duration, glances: glances, heard: heard, turning: turning, detail: Painter.detail(source))
        } onCancel: { stop.raise() }
    }

    // MARK: Looking

    /// When to look around. `isQuick` ones sit on a full picture, which is read without its neighbours.
    static func moments(_ source: Source) -> [(time: Double, isQuick: Bool)] {
        let step = (source.duration / 400).clamped(1.4...6), last = source.duration - 0.5 / source.frameRate
        var out: [(time: Double, isQuick: Bool)] = []
        func bridge(to end: Double) {
            // Some files hardly have any full pictures. Read a few frames in between the slow way.
            let from = out.last?.time ?? 0, gap = max(step, 2.5), n = Int((end - from) / gap)
            if n > 0 { for k in 1..<max(n, 1) { out.append((from + (end - from) * Double(k) / Double(n), false)) } }
        }
        for i in source.fullFrames {
            let t = source.frameTimes[i]
            guard t <= last, t - (out.last?.time ?? -.infinity) > step * 0.95 else { continue }
            if !out.isEmpty { bridge(to: t) }
            out.append((t, true))
        }
        if out.isEmpty { out.append((0, false)) }
        if last - out[out.count - 1].time > 3 { bridge(to: last); out.append((last, false)) }
        return out
    }

    private static func look(through source: Source, _ stop: Flag, _ progress: @escaping @Sendable (Double, Glance?) -> Void) throws -> [Glance] {
        let when = moments(source), lock = NSLock()
        nonisolated(unsafe) var out = [Glance?](repeating: nil, count: when.count)
        nonisolated(unsafe) var done = 0, trouble: Error?, next = 0
        // Two at a time: while one is being read, the other is being looked at.
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            let eye = Eye()
            while let k = lock.withLock({ next < when.count && trouble == nil && !stop.isUp ? { defer { next += 1 }; return next }() : nil }) {
                autoreleasepool {
                    do {
                        let g = try eye.glance(source.shot(at: when[k].time, quick: when[k].isQuick), isThorough: k % 2 == 0 || when.count < 12, forAnimals: k % 2 == 0 || when.count < 120)
                        let part = lock.withLock { out[k] = g; done += 1; return Double(done) / Double(when.count) }
                        progress(part, g)
                    } catch { lock.withLock { trouble = trouble ?? error } }
                }
            }
        }
        if stop.isUp { throw CancellationError() }
        if let trouble { throw trouble }
        return out.compactMap { $0 }.sorted { $0.time < $1.time }
    }

    /// Everything one look around needs. Each thread has its own.
    private final class Eye {
        private let smiles = CIDetector(ofType: CIDetectorTypeFace, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyLow])

        /// A box around someone, as angles.
        private struct Box { var spot: Spot, width: Double, height: Double, sure: Double, isCut: Bool }

        /// All directions but straight up, in views small enough to find people some way off. The last four are for someone so
        /// near that they don't fit into one of those.
        private static let views: [Aim] = [0.0, -42].flatMap { pitch in stride(from: 0.0, to: 360, by: 60).map { Aim(yaw: $0, pitch: pitch, fov: 84) } }
            + stride(from: 0.0, to: 360, by: 90).map { Aim(yaw: $0, pitch: -10, fov: 150) }

        func glance(_ shot: Shot, isThorough: Bool, forAnimals: Bool) throws -> Glance {
            var bodies: [Box] = [], faces: [(box: Box, turned: Double)] = [], vistas: [Vista] = [], open: [Double] = []
            for aim in Self.views {
                let map = PictureMap(aim, aspect: 1), isWide = aim.fov > 100, isLevel = aim.pitch == 0
                guard let picture = Spotter.render(shot, aim, 640, 640, .turns) else { continue }
                let ask = VNDetectHumanRectanglesRequest(), askFaces = VNDetectFaceRectanglesRequest(), beauty = VNCalculateImageAestheticsScoresRequest(), scene = VNClassifyImageRequest()
                ask.upperBodyOnly = true
                var all: [VNRequest] = [ask, askFaces]
                if isThorough, isLevel { all.append(beauty) }
                if isThorough, isLevel, aim.yaw == 0 || aim.yaw == 180 { all.append(scene) }
                try VNImageRequestHandler(cvPixelBuffer: picture).perform(all)
                func box(_ b: CGRect, _ sure: Double) -> Box {
                    func at(_ x: Double, _ y: Double) -> Spot { Spot(map.direction(Vec2(x, 1 - y))) }
                    return Box(spot: at(b.midX, b.midY), width: at(b.minX, b.midY).away(from: at(b.maxX, b.midY)), height: at(b.midX, b.minY).away(from: at(b.midX, b.maxY)),
                               sure: sure, isCut: b.minX < 0.01 || b.maxX > 0.99 || b.minY < 0.01 || b.maxY > 0.99)
                }
                bodies += (ask.results ?? []).filter { $0.confidence > 0.45 }.map { box($0.boundingBox, Double($0.confidence)) }.filter { !isWide || $0.height > 35 }
                faces += (askFaces.results ?? []).filter { $0.confidence > 0.4 }.map { (box($0.boundingBox, Double($0.confidence)), abs(($0.yaw?.doubleValue ?? 0).degrees)) }.filter { !isWide || $0.0.height > 14 }
                if let b = beauty.results?.first { vistas.append(Vista(yaw: aim.yaw.wrapped, beauty: Double(b.overallScore))) }
                if let s = scene.results { open.append(Double(s.first { $0.identifier == "outdoor" }?.confidence ?? 0)) }
            }
            return try Glance(time: shot.time, people: people(bodies, faces, shot), vistas: vistas, animals: forAnimals ? Naturalist.animals(in: shot) : nil, outdoors: open.isEmpty ? 0 : open.reduce(0, +) / Double(open.count), light: light(shot))
        }

        /// The same person shows in several of the overlapping views; this makes one of them again, with their own face.
        private func people(_ bodies: [Box], _ faces: [(box: Box, turned: Double)], _ shot: Shot) throws -> [Seen] {
            func overlaps(_ a: Box, _ b: Box) -> Bool {
                let w = max(a.width, b.width), h = max(a.height, b.height)
                return abs((a.spot.yaw - b.spot.yaw).wrapped) * cos(a.spot.pitch.radians) < w * 0.5 && abs(a.spot.pitch - b.spot.pitch) < h * 0.5
            }
            var kept: [(box: Box, turned: Double)] = []
            for f in faces.sorted(by: { ($0.box.isCut ? 1 : 0, -$0.box.sure) < ($1.box.isCut ? 1 : 0, -$1.box.sure) }) where !kept.contains(where: { overlaps($0.box, f.box) }) { kept.append(f) }
            /// Whose face it could be: near the top of the box, in the middle, and of a fitting size.
            func fits(_ f: Box, _ b: Box) -> Bool {
                abs((f.spot.yaw - b.spot.yaw).wrapped) * cos(b.spot.pitch.radians) < b.width * 0.4 && f.spot.pitch - b.spot.pitch > -b.height * 0.2 && f.spot.pitch - b.spot.pitch < b.height * 0.55
                    && (0.16...0.75).contains(f.height / b.height)
            }
            var found: [(box: Box, face: Int?)] = [], taken = Set<Int>()
            for b in bodies.sorted(by: { ($0.isCut ? 1 : 0, -$0.height * $0.sure) < ($1.isCut ? 1 : 0, -$1.height * $1.sure) }) {
                let face = kept.indices.filter { !taken.contains($0) && fits(kept[$0].box, b) }.max { kept[$0].box.height < kept[$1].box.height }
                if let i = found.firstIndex(where: { overlaps($0.box, b) }) {
                    // A child in front of a grown-up has a face of their own, and a much smaller box.
                    guard let face, found[i].face != nil, b.height < found[i].box.height * 0.6 else { continue }
                    taken.insert(face)
                    found.append((b, face))
                } else {
                    if let face { taken.insert(face) }
                    found.append((b, face))
                }
            }
            // Someone so near that only the face shows, or two people so close together that they looked like one.
            for i in kept.indices where !taken.contains(i) && kept[i].box.height > 6 {
                let f = kept[i].box
                if found.contains(where: { p in overlaps(p.box, f) && (p.face.map { kept[$0].box.spot.away(from: f.spot) < 1.2 * max(kept[$0].box.height, f.height) } ?? !p.box.isCut) }) { continue }
                found.append((Box(spot: Spot(yaw: f.spot.yaw, pitch: (f.spot.pitch - f.height * 0.6).clamped(-89...89)), width: min(f.width * 2.2, 100), height: min(f.height * 2.6, 100), sure: f.sure, isCut: f.isCut), i))
            }
            let near = found.filter { $0.box.height >= 8 }.sorted { $0.box.height > $1.box.height }.prefix(14)
            return try near.enumerated().map { n, p in try seen(p.box, p.face.map { kept[$0] }, shot, isDetailed: n < 8) }
        }

        private func seen(_ b: Box, _ f: (box: Box, turned: Double)?, _ shot: Shot, isDetailed: Bool) throws -> Seen {
            var s = Seen(spot: b.spot, width: b.width, height: b.height)
            guard isDetailed, b.height >= 11 else {
                s.face = f.map { Face(spot: $0.box.spot, size: $0.box.height, turned: $0.turned, quality: 0.1) }
                return s
            }
            let around = Aim(yaw: b.spot.yaw, pitch: b.spot.pitch, fov: (max(b.width, b.height) * 1.15).clamped(20...110))
            if let picture = Spotter.render(shot, around, 384, 384, .turns) {
                let looks = VNGenerateImageFeaturePrintRequest(), kind = VNClassifyImageRequest()
                try VNImageRequestHandler(cvPixelBuffer: picture).perform([looks, kind])
                s.looks = Self.looks(looks)
                s.youth = Self.youth(kind)
            }
            if s.nearness > 0.25 {
                // As they would show in a shot, with some of what is around them.
                let scene = Aim(yaw: b.spot.yaw, pitch: b.spot.pitch, fov: (max(b.width, b.height) * 2).clamped(56...110)), beauty = VNCalculateImageAestheticsScoresRequest()
                if let picture = Spotter.render(shot, scene, 480, 480, .turns) { try VNImageRequestHandler(cvPixelBuffer: picture).perform([beauty]) }
                s.beauty = beauty.results?.first.map { Double($0.overallScore) }
            }
            if let f {
                var face = Face(spot: f.box.spot, size: f.box.height, turned: f.turned, quality: 0.15)
                func close(_ times: Double, down: Double = 0) -> Aim { Aim(yaw: f.box.spot.yaw, pitch: (f.box.spot.pitch - f.box.height * down).clamped(-90...90), fov: (f.box.height * times).clamped(20...110)) }
                // Head and shoulders alone tell apart people who stand close together, which the whole box can't.
                if f.box.height > 5, let picture = Spotter.render(shot, close(2.4, down: 0.25), 320, 320, .turns) {
                    let looks = VNGenerateImageFeaturePrintRequest()
                    try VNImageRequestHandler(cvPixelBuffer: picture).perform([looks])
                    face.looks = Self.looks(looks)
                }
                if f.box.height > 3.5, f.turned < 60, let picture = Spotter.render(shot, close(1.9), 320, 320, .turns) {
                    let quality = VNDetectFaceCaptureQualityRequest(), kind = VNClassifyImageRequest()
                    try VNImageRequestHandler(cvPixelBuffer: picture).perform([quality, kind])
                    // Better than from the whole box, which may show the grown-up who holds them too.
                    s.youth = Self.youth(kind)
                    face.quality = Double(quality.results?.first?.faceCaptureQuality ?? 0.15)
                    face.smiles = smiles?.features(in: CIImage(cvPixelBuffer: picture), options: [CIDetectorSmile: true]).contains { ($0 as? CIFaceFeature)?.hasSmile == true } ?? false
                }
                s.face = face
            }
            return s
        }

        private static func looks(_ r: VNGenerateImageFeaturePrintRequest) -> Looks {
            guard let l = r.results?.first as? VNFeaturePrintObservation, l.elementType == .float else { return Looks() }
            return Looks(l.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        }

        /// Grown-ups get called a child now and then, but hardly ever a baby.
        private static func youth(_ r: VNClassifyImageRequest) -> Double {
            func share(_ name: String) -> Double { Double(r.results?.first { $0.identifier == name }?.confidence ?? 0) }
            return ((share("baby") + 0.8 * share("child") - 0.15) / 0.55).clamped(0...1)
        }

        private func light(_ shot: Shot) -> Double {
            guard let i = Painter.shared.image(shot, Look(.sphere, steady: .turns), width: 48, height: 24), let d = i.dataProvider?.data as Data? else { return 0.5 }
            // The rows near straight up and down cover hardly anything.
            var sum = 0.0, all = 0.0
            for y in 0..<24 {
                let w = sin((Double(y) + 0.5) / 24 * .pi)
                for x in 0..<48 { let p = (y * 48 + x) * 4; sum += w * (0.114 * Double(d[p]) + 0.587 * Double(d[p + 1]) + 0.299 * Double(d[p + 2])) / 255; all += w }
            }
            return sum / all
        }
    }

    /// How fast the camera turned, for every quarter of a second.
    static func swings(_ source: Source) -> [Double] {
        guard source.motion != nil, source.frameTimes.count > 2 else { return [] }
        var out = [Double](repeating: 0, count: Int((source.duration / Watched.turnStep).rounded(.up))), before = source.pose(of: 0, .locked).rigFromScene
        for k in 1..<source.frameTimes.count {
            let now = source.pose(of: k, .locked).rigFromScene, turn = simd_quatd(now * before.transpose), dt = source.frameTimes[k] - source.frameTimes[k - 1]
            let speed = 2 * atan2(simd_length(turn.imag), abs(turn.real)).degrees / max(dt, 1e-3), i = Int(source.frameTimes[k] / Watched.turnStep)
            if out.indices.contains(i) { out[i] = max(out[i], speed) }
            before = now
        }
        return out.map { ($0 * 10).rounded() / 10 }
    }

    // MARK: Listening

    private final class Ear: NSObject, SNResultsObserving {
        private static let laughs: Set = ["laughter", "baby_laughter", "giggling", "belly_laugh", "chuckle_chortle", "snicker"]
        private static let voices: Set = ["speech", "babble", "shout", "yell", "children_shouting", "whispering", "singing"]
        private static let cheers: Set = ["cheering", "applause", "clapping"]
        var heard = Heard()

        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let r = result as? SNClassificationResult else { return }
            // Each result covers a second; it belongs to the half-second in its middle.
            let i = Int(((r.timeRange.start.seconds + r.timeRange.duration.seconds / 2) / Heard.step).rounded(.down))
            func most(_ of: Set<String>) -> Double { r.classifications.filter { of.contains($0.identifier) }.map(\.confidence).max() ?? 0 }
            func note(_ v: Double, _ row: inout [Double]) {
                while row.count <= i { row.append(0) }
                row[i] = max(row[i], (v * 100).rounded() / 100)
            }
            note(most(Self.laughs), &heard.laughs)
            note(most(Self.voices), &heard.voices)
            note(most(Self.cheers), &heard.cheers)
        }
    }

    private static func listen(to source: Source, _ stop: Flag) throws -> Heard {
        guard let sound = source.sound else { return Heard() }
        let rate = 16_000.0, reader = try AVAssetReader(asset: source.asset)
        let out = AVAssetReaderTrackOutput(track: sound.track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(out)
        // Footage whose sound can't be read can still be looked at.
        guard reader.startReading(), let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return Heard() }
        let ear = Ear(), analyzer = SNAudioStreamAnalyzer(format: format), ask = try SNClassifySoundRequest(classifierIdentifier: .version1)
        ask.windowDuration = CMTime(seconds: 1, preferredTimescale: 16_000)
        ask.overlapFactor = 0.5
        try analyzer.add(ask, withObserver: ear)
        // Sound that starts later than the picture gets silence in front, so that all times mean the same.
        var at: AVAudioFramePosition = 0, sum = 0.0, count = 0
        let each = Int(rate * Heard.fine)
        func hear(_ samples: UnsafeBufferPointer<Float>) {
            guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), samples.count > 0 else { return }
            b.frameLength = AVAudioFrameCount(samples.count)
            b.floatChannelData![0].update(from: samples.baseAddress!, count: samples.count)
            analyzer.analyze(b, atAudioFramePosition: at)
            at += AVAudioFramePosition(samples.count)
            for v in samples {
                sum += Double(v * v)
                count += 1
                guard count == each else { continue }
                // From -60 decibels, a silent room, to -10, as loud as it gets.
                let level = ((10 * log10(sum / Double(each) + 1e-9) + 60) / 50).clamped(0...1)
                ear.heard.levels.append((level * 1000).rounded() / 1000)
                (sum, count) = (0, 0)
            }
        }
        let late = max(0, Int(sound.from * rate))
        if late > 0 { [Float](repeating: 0, count: min(late, Int(source.duration * rate) + 1)).withUnsafeBufferPointer(hear) }
        while let s = out.copyNextSampleBuffer() {
            if stop.isUp { reader.cancelReading(); throw CancellationError() }
            guard let d = CMSampleBufferGetDataBuffer(s) else { continue }
            var part = [Float](repeating: 0, count: CMBlockBufferGetDataLength(d) / 4)
            CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: part.count * 4, destination: &part)
            part.withUnsafeBufferPointer(hear)
        }
        analyzer.completeAnalysis()
        return ear.heard
    }
}
