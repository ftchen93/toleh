import AVFoundation
import CoreVideo
import Foundation
import simd
import Testing
import TolehFakes
import VideoToolbox
@testable import TolehCore
@testable import TolehMedia

struct Trouble: Error { var what: String }

/// For tests that read files on the threads all of them share. Were every one of those to wait for a frame, none would ever
/// come (see `apart`), so only a few such tests run at the same time.
struct FewAtOnce: SuiteTrait, TestTrait, TestScoping {
    private actor Door {
        private var free = max(2, ProcessInfo.processInfo.activeProcessorCount / 2), waiting: [CheckedContinuation<Void, Never>] = []
        func enter() async { if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } } }
        func leave() { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
    }
    private static let door = Door()
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await function() }
        await Self.door.enter()
        do { try await function() } catch { await Self.door.leave(); throw error }
        await Self.door.leave()
    }
}
extension Trait where Self == FewAtOnce { static var fewAtOnce: Self { Self() } }

/// Makes video files whose every frame is known.
enum Film {
    static let folder: URL = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("toleh-tests-\(ProcessInfo.processInfo.processIdentifier)")
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: Film.folder) }
        return u
    }()
    static func file(_ ending: String) -> URL { folder.appendingPathComponent("\(UUID().uuidString.prefix(8)).\(ending)") }

    struct Track {
        var width: Int, height: Int
        var format = kCVPixelFormatType_32BGRA
        /// Fills in a frame.
        var draw: (Int, CVPixelBuffer) -> Void
    }

    /// - Parameter beeps: a short tone at every whole second.
    static func write(_ tracks: [Track], to url: URL, frames: Int, step: CMTime, beeps: Bool = true, hlg: Bool = false, quality: Double = 0.9, skip: Set<Int> = []) async throws {
        let w = try AVAssetWriter(url: url, fileType: .mp4), colour: [String: Any] = hlg
            ? [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
            : [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        var inputs: [(AVAssetWriterInput, AVAssetWriterInputPixelBufferAdaptor, Track)] = []
        for t in tracks {
            let deep = t.format != kCVPixelFormatType_32BGRA
            let i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: t.width, AVVideoHeightKey: t.height, AVVideoColorPropertiesKey: colour,
                AVVideoCompressionPropertiesKey: [AVVideoQualityKey: quality, AVVideoMaxKeyFrameIntervalKey: 15, AVVideoProfileLevelKey: deep ? kVTProfileLevel_HEVC_Main10_AutoLevel as String : kVTProfileLevel_HEVC_Main_AutoLevel as String] as [String: Any]])
            i.expectsMediaDataInRealTime = false
            i.mediaTimeScale = 120_000
            let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: t.format, kCVPixelBufferWidthKey as String: t.width, kCVPixelBufferHeightKey as String: t.height])
            w.add(i)
            inputs.append((i, a, t))
        }
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
        if beeps { w.add(sound) }
        guard w.startWriting() else { throw w.error! }
        w.startSession(atSourceTime: .zero)
        let length = Double(frames) * step.seconds
        nonisolated(unsafe) let (inputs_, w_, sound_) = (inputs, w, sound)
        let step_ = step
        try await withThrowingTaskGroup(of: Void.self) { group in
            for n in inputs_.indices {
                group.addTask {
                    let (i, a, t) = inputs_[n]
                    for k in 0..<frames where !skip.contains(k) {
                        while !i.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)); if w_.status == .failed { throw w_.error! } }
                        var b: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, a.pixelBufferPool!, &b)
                        t.draw(k, b!)
                        if !a.append(b!, withPresentationTime: CMTimeMultiply(step_, multiplier: Int32(k))) { throw w_.error! }
                    }
                    i.markAsFinished()
                }
            }
            if beeps {
                group.addTask {
                    var f: CMAudioFormatDescription?
                    var d = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
                    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
                    var at = 0
                    let total = Int(length * 48_000)
                    while at < total {
                        while !sound_.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
                        let n = min(4800, total - at)
                        var s = [Float]()
                        for i in at..<(at + n) {
                            let t = Double(i) / 48_000, since = t - t.rounded(.down), v = t > 0.5 && since < 0.05 ? Float(0.6 * sin(2 * .pi * 1000 * t)) : 0
                            s += [v, v]
                        }
                        var block: CMBlockBuffer?, sample: CMSampleBuffer?
                        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 8, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n * 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
                        CMBlockBufferReplaceDataBytes(with: s, blockBuffer: block!, offsetIntoDestination: 0, dataLength: n * 8)
                        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: f!, sampleCount: n, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sample)
                        if !sound_.append(sample!) { throw w_.error! }
                        at += n
                    }
                    sound_.markAsFinished()
                }
            }
            try await group.waitForAll()
        }
        w.endSession(atSourceTime: CMTimeMultiply(step, multiplier: Int32(frames)))
        await w.finishWriting()
        if w.status != .completed { throw w.error! }
    }

    /// Every frame has its number on it, in black and white bars: ten bits, from 30 degrees left to 30 right.
    static func numbered(frames: Int, step: CMTime, width: Int = 512, beeps: Bool = true, skip: Set<Int> = []) async throws -> URL {
        let url = file("mp4")
        try await write([Track(width: width, height: width / 2) { k, b in
            paint(b) { p in
                let bar = Int(((p.x - 0.5) * 360 + 30) / 6 + 1000) - 1000
                return (0..<10).contains(bar) ? (k >> bar & 1 == 1 ? Vec3(0.95, 0.95, 0.95) : Vec3(0.05, 0.05, 0.05)) : Vec3(0.2, 0.4, 0.6)
            }
        }], to: url, frames: frames, step: step, beeps: beeps, skip: skip)
        return url
    }

    /// Reads that number back from a flat view that looks straight ahead.
    static func number(_ p: Pixels, _ aim: Aim) -> Int {
        let map = PictureMap(aim, aspect: Double(p.w) / Double(p.h))
        return (0..<10).reduce(0) { n, bar in
            let at = map.point(Spot(yaw: Double(bar) * 6 - 27, pitch: 0).direction)!
            return n | (p[Int(at.x * Double(p.w)), Int(at.y * Double(p.h))].y > 0.5 ? 1 << bar : 0)
        }
    }
    static func number(_ s: Shot) -> Int {
        let aim = Aim(yaw: 0, pitch: 0, fov: 70)
        return number(Pixels(Painter.shared.image(s, Look(.flat(aim, aspect: 2), steady: .off), width: 200, height: 100)!), aim)
    }

    /// What a camera held by someone walking records of the known scene: two lenses, rows read one after the other.
    static func camera(_ fake: FakeCamera, size: Int = 720, deep: Bool = false) async throws -> URL {
        let url = file("insv"), data = fake.trailer(), tmp = file("insv")
        try data.write(to: tmp)
        guard let rig = try CameraFile.read(tmp, tracks: 2)?.rig else { throw Trouble(what: "no rig") }
        let views = [0, 1].map { t in PainterTests().fisheye(rig.lenses.first { $0.track == t }!, size) }
        try await write([0, 1].map { t in
            Track(width: size, height: size) { k, b in
                CVPixelBufferLockBaseAddress(b, [])
                defer { CVPixelBufferUnlockBaseAddress(b, []) }
                nonisolated(unsafe) let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
                let row = CVPixelBufferGetBytesPerRow(b), view = views[t], start = Double(k) / fake.fps, readout = fake.readoutMs / 1000, pose = fake.pose
                // The time a camera notes for a frame is that of its middle row.
                let turn = (0..<size).map { y in Mat3(pose(start + readout * ((Double(y) + 0.5) / Double(size) - 0.5))) }
                DispatchQueue.concurrentPerform(iterations: size) { y in
                    for x in 0..<size {
                        let c = view[y * size + x].map { scene(turn[y] * $0) } ?? .zero, p = base + y * row + x * 4
                        for (i, v) in [c.z, c.y, c.x, 1].enumerated() { p[i] = UInt8((v * 255).rounded().clamped(0...255)) }
                    }
                }
            }
        }, to: url, frames: fake.frames, step: CMTime(value: 1, timescale: CMTimeScale(fake.fps)))
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: data)
        try h.close()
        return url
    }

    /// How many frames are in a video file, without decoding them.
    static func stored(_ url: URL) async throws -> Int {
        let asset = AVURLAsset(url: url), r = try AVAssetReader(asset: asset), o = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .video)[0], outputSettings: nil)
        r.add(o)
        r.startReading()
        var n = 0
        while let b = o.copyNextSampleBuffer() { n += CMSampleBufferGetNumSamples(b) }
        return n
    }

    /// In how many bits a video file keeps every colour.
    static func bits(_ url: URL) async throws -> Int {
        let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)[0], about = try await track.load(.formatDescriptions)[0]
        return CMFormatDescriptionGetExtension(about, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int ?? 8   // Files with eight don't always say so.
    }

    /// All frames of an ordinary video file, and its sound.
    static func readBack(_ url: URL) async throws -> (frames: [(Double, Pixels)], sound: [Float], size: CGSize, duration: Double) {
        let all = try await stored(url)
        var got = try await read(url)
        // With many tests at work the Mac loses a picture now and then while it reads. One that isn't in the file is missing every time.
        for _ in 0..<2 where got.frames.count < all {
            print("READ AGAIN: \(got.frames.count) of \(all) pictures came, and \(got.empty.count) without a picture: \(got.empty.prefix(3))")
            got = try await read(url)
        }
        return (got.frames, got.sound, got.size, got.duration)
    }

    private static func read(_ url: URL) async throws -> (frames: [(Double, Pixels)], sound: [Float], size: CGSize, duration: Double, empty: [String]) {
        let asset = AVURLAsset(url: url), v = try await asset.loadTracks(withMediaType: .video)[0], a = try await asset.loadTracks(withMediaType: .audio).first
        let r = try AVAssetReader(asset: asset), o = AVAssetReaderTrackOutput(track: v, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        let s = a.map { AVAssetReaderTrackOutput(track: $0, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]) }
        r.add(o)
        if let s { r.add(s) }
        r.startReading()
        var frames = [(Double, Pixels)](), sound = [Float](), empty = [String]()
        while let b = o.copyNextSampleBuffer() {
            let t = CMSampleBufferGetPresentationTimeStamp(b).seconds
            if let i = CMSampleBufferGetImageBuffer(b) { frames.append((t, Pixels(i))) } else { empty.append("\(t): \(CMSampleBufferGetNumSamples(b)) samples, \(CMCopyDictionaryOfAttachments(allocator: nil, target: b, attachmentMode: kCMAttachmentMode_ShouldPropagate).map { "\($0)" } ?? "no notes")") }
        }
        while let s, let b = s.copyNextSampleBuffer() {
            let d = CMSampleBufferGetDataBuffer(b)!, n = CMBlockBufferGetDataLength(d), at = Int((CMSampleBufferGetPresentationTimeStamp(b).seconds * 48_000).rounded())
            var part = [Float](repeating: 0, count: n / 4)
            CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: n, destination: &part)
            if at > sound.count { sound += [Float](repeating: 0, count: at - sound.count) }
            sound += part
        }
        if let e = r.error { throw e }
        return (frames, sound, try await v.load(.naturalSize), try await asset.load(.duration).seconds, empty)
    }

    /// When each beep starts, in seconds.
    static func beeps(_ s: [Float]) -> [Double] {
        var out = [Double](), quiet = 0
        for (i, v) in s.enumerated() {
            if abs(v) > 0.12 { if quiet > 4000 { out.append(Double(i) / 48_000) }; quiet = 0 } else { quiet += 1 }
        }
        return out
    }
}

extension Pixels {
    init(_ b: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let (w, h, row) = (CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b), CVPixelBufferGetBytesPerRow(b)), base = CVPixelBufferGetBaseAddress(b)!
        var d = Data(capacity: w * h * 4)
        for y in 0..<h { d.append(Data(bytes: base + y * row, count: w * 4)) }
        self.init(w: w, h: h, data: d)
    }
}
