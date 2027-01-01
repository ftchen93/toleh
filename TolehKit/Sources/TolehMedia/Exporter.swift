import AVFoundation
import Foundation
import TolehCore
import VideoToolbox

public struct ExportSettings: Sendable, Equatable {
    public enum Codec: String, CaseIterable, Sendable { case h265 = "H.265", h264 = "H.264" }

    /// The picture's shorter side, in pixels.
    public var short: Int
    public var codec: Codec

    public init(short: Int = 1080, codec: Codec = .h265) {
        self.short = short
        self.codec = codec
    }

    /// Enough for every other app to work with, and to compress once more, without visible loss. The larger the picture, the less each
    /// of its pixels has to say.
    public func bitRate(width: Int, height: Int, frameRate: Double) -> Int {
        let pixels = Double(width * height) * frameRate, small = pow(1080 / Double(max(min(width, height), 1080)), 0.7)
        return Int(pixels * small * (codec == .h265 ? 0.42 : 0.6))
    }

    public func bytes(for project: Project, frameRate: Double) -> Int64 {
        let s = project.shape.size(short: short)
        return Int64(project.duration * Double(bitRate(width: s.width, height: s.height, frameRate: frameRate) + 256_000) / 8)
    }
}

/// The finished video can go anywhere, except where the footage or the song is.
public struct FootageInTheWay: LocalizedError, Equatable {
    public var name: String
    public var isSong = false
    public var errorDescription: String? { "“\(name)” is the \(isSong ? "song" : "footage") itself." }
    public var recoverySuggestion: String? { "Toleh never writes over your files. Save this one under another name." }
}

/// Makes the finished video.
public enum Exporter {
    public static func frameRate(_ project: Project, _ sources: [Footage.ID: Source]) -> Double { Cut.frameRate(project, sources) }

    /// Writes next to the destination first and moves the result into place at the end, so a video that is already there
    /// survives if this one fails or is cancelled.
    /// - Parameter tune: the project's song. Without it, the video is made as if it had none.
    public static func export(_ project: Project, _ sources: [Footage.ID: Source], _ settings: ExportSettings, with tune: Tune? = nil, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        if isIn(url, sources.values.map(\.url)) { throw FootageInTheWay(name: url.lastPathComponent) }
        if let tune, isIn(url, [tune.url]) { throw FootageInTheWay(name: url.lastPathComponent, isSong: true) }
        let files = FileManager.default
        let folder = (try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)) ?? files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let draft = folder.appendingPathComponent(url.lastPathComponent)
        let job = Job(project, sources, tune, settings, draft, progress)
        try await withTaskCancellationHandler {
            try await apart { try job.run() }
        } onCancel: { job.cancel() }
        if files.fileExists(atPath: url.path) { _ = try files.replaceItemAt(url, withItemAt: draft) } else { try files.moveItem(at: draft, to: url) }
    }

    /// Whether this is one of the files the project is made of, by whatever name or link it is reached.
    private static func isIn(_ url: URL, _ used: [URL]) -> Bool {
        func file(_ u: URL) -> (any NSObjectProtocol)? { (try? u.resolvingSymlinksInPath().resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier }
        guard let here = file(url) else { return false }   // Nothing there yet.
        return used.contains { file($0).map { here.isEqual($0) } ?? false }
    }

    private final class Job: @unchecked Sendable {
        let project: Project, sources: [Footage.ID: Source], tune: Tune?, settings: ExportSettings, url: URL, progress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var cancelled = false

        init(_ project: Project, _ sources: [Footage.ID: Source], _ tune: Tune?, _ settings: ExportSettings, _ url: URL, _ progress: @escaping @Sendable (Double) -> Void) {
            var project = project
            if tune == nil { project.music = nil }
            (self.project, self.sources, self.tune, self.settings, self.url, self.progress) = (project, sources, tune, settings, url, progress)
        }

        func cancel() { lock.withLock { cancelled = true } }
        private func check() throws { if lock.withLock({ cancelled }) { throw CancellationError() } }

        func run() throws {
            let clips = Stretch.row(project, sources), rate = Cut.frameRate(project, sources), step = Cut.frameDuration(rate)
            guard !clips.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
            let (width, height) = project.shape.size(short: settings.short), aspect = Double(width) / Double(height)
            let count = max(1, Int((project.duration / step.seconds).rounded())), end = CMTimeMultiply(step, multiplier: Int32(count))
            // Footage in ten bits stays in ten bits. H.264 can't do that everywhere.
            let isDeep = settings.codec == .h265 && clips.contains { $0.source.isDeep }

            let writer = try AVAssetWriter(url: url, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(width, height, rate, isDeep))
            video.expectsMediaDataInRealTime = false
            let sink = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: isDeep ? kCVPixelFormatType_ARGB2101010LEPacked : kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            ])
            writer.add(video)
            let song = project.music.flatMap { m in tune.map { (tune: $0, pieces: m.pieces(project.duration)) } }
            let sound = Soundtrack(clips, Mix(project), song).map { Sound($0, writer) }
            guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            writer.startSession(atSourceTime: .zero)
            sound?.start()
            do {
                // The chip draws a few frames at once; they are written in order.
                var drawing: [Drawing] = [], reader: FrameReader?, held: Shot?, at = -1
                func write(_ d: Drawing) throws {
                    guard d.wait() else { throw CocoaError(.featureUnsupported) }
                    while !video.isReadyForMoreMediaData {
                        try check()
                        guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                        usleep(1500)
                    }
                    guard sink.append(d.buffer, withPresentationTime: d.time) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                }
                for k in 0..<count {
                    try check()
                    if let e = sound?.error { throw e }
                    try autoreleasepool {
                        let time = CMTimeMultiply(step, multiplier: Int32(k)), t = time.seconds
                        let i = clips.lastIndex { $0.begin <= t + 1e-6 } ?? 0, s = clips[i], want = s.frame(at: t)
                        if i != at {
                            (reader, held, at) = (nil, nil, i)
                            reader = try FrameReader(s.source, from: want, through: s.source.lastFrame(from: s.clip.end - 1e-6), deep: true)
                        }
                        while held == nil || held!.frame < want, let next = try reader?.next() { held = next }
                        guard let shot = held?.at(s.footageTime(at: t)) else { throw SourceError.notVideo(s.source.url.lastPathComponent) }
                        var b: CVPixelBuffer?
                        guard let pool = sink.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b) == kCVReturnSuccess, let b else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                        for (key, value) in [(kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2), (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2), (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)] {
                            CVBufferSetAttachment(b, key, value, .shouldPropagate)
                        }
                        let d = Drawing(b, time)
                        let show = s.showing, look = Look(.flat(show.aim(at: shot.time), aspect: aspect), steady: s.clip.steady, sweep: show.sweep(at: shot.time, frame: step.seconds), finish: Finish(show.light(at: shot.time), project.mood, flash: show.flash(at: shot.time)))
                        Painter.shared.paint(shot, look, to: b, fine: true) { d.done($0) }
                        drawing.append(d)
                        if drawing.count > 3 { try write(drawing.removeFirst()) }
                    }
                    if k % 5 == 0 { progress(Double(k) / Double(count)) }
                }
                for d in drawing { try write(d) }
                video.markAsFinished()
                try sound?.finish(check)
                writer.endSession(atSourceTime: end)
                let finished = DispatchSemaphore(value: 0)
                writer.finishWriting { finished.signal() }
                finished.wait()
                guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                progress(1)
            } catch {
                sound?.stop()
                writer.cancelWriting()
                throw error
            }
        }

        private func videoSettings(_ width: Int, _ height: Int, _ rate: Double, _ isDeep: Bool) -> [String: Any] {
            [AVVideoCodecKey: settings.codec == .h265 ? AVVideoCodecType.hevc : .h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
             AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
             AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: settings.bitRate(width: width, height: height, frameRate: rate), AVVideoExpectedSourceFrameRateKey: Int(rate.rounded()), AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoProfileLevelKey: settings.codec == .h264 ? AVVideoProfileLevelH264HighAutoLevel : (isDeep ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String,
             ] as [String: Any]]
        }
    }

    /// A frame the graphics chip is working on.
    private final class Drawing: @unchecked Sendable {
        let buffer: CVPixelBuffer, time: CMTime
        private let ready = DispatchSemaphore(value: 0)
        private var good = false
        init(_ b: CVPixelBuffer, _ t: CMTime) { (buffer, time) = (b, t) }
        func done(_ ok: Bool) { good = ok; ready.signal() }
        func wait() -> Bool { ready.wait(); return good }
    }

    /// Feeds the sound to the writer on a queue of its own: the writer wants sound and picture in step.
    private final class Sound: @unchecked Sendable {
        private let track: Soundtrack, input: AVAssetWriterInput
        private let queue = DispatchQueue(label: "toleh.sound"), over = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var problem: Error?
        private var isOver = false
        var error: Error? { lock.withLock { problem } }

        init(_ t: Soundtrack, _ writer: AVAssetWriter) {
            track = t
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Soundtrack.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
        }

        func start() {
            input.requestMediaDataWhenReady(on: queue) { [self] in
                while input.isReadyForMoreMediaData, !lock.withLock({ isOver }) {
                    do {
                        // When the writer won't take any more it has failed, and says why itself.
                        guard let s = try track.next(), input.append(s) else { return end(nil) }
                    } catch { return end(error) }
                }
            }
        }

        private func end(_ e: Error?) {
            let first = lock.withLock { () -> Bool in
                if isOver { return false }
                (isOver, problem) = (true, e)
                return true
            }
            if first { input.markAsFinished(); over.signal() }
        }

        func finish(_ check: () throws -> Void) throws {
            while over.wait(timeout: .now() + 0.05) == .timedOut { try check() }
            if let error { throw error }
        }

        func stop() {
            lock.withLock { isOver = true }
            queue.sync {}
        }
    }
}
