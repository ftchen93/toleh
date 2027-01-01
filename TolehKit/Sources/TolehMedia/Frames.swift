import AVFoundation
import CoreVideo
import Foundation
import TolehCore

/// Everything needed to draw one moment: the frame of each lens, or the one frame that holds the whole sphere.
public struct Shot: @unchecked Sendable {
    public let source: Source
    /// Which frame of the footage this is.
    public let frame: Int
    /// Seconds into the footage. Can be later than the frame's own start: a slow clip shows each frame several times,
    /// while the view keeps moving.
    public let time: Double
    let buffers: [CVPixelBuffer]

    /// The same frame at another moment, for a view that moves on.
    func at(_ time: Double) -> Shot { Shot(source: source, frame: frame, time: time, buffers: buffers) }
}

/// Reads the frames of a stretch of footage, one after the other.
final class FrameReader {
    let source: Source
    private let reader: AVAssetReader
    private let outputs: [AVAssetReaderTrackOutput]

    /// - Parameter deep: keeps ten bits where the footage has them.
    init(_ source: Source, from start: Int, through end: Int, deep: Bool) throws {
        self.source = source
        reader = try AVAssetReader(asset: source.asset)
        let format = source.pixelFormat(deep: deep)
        outputs = source.pictures.map {
            let o = AVAssetReaderTrackOutput(track: $0, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferMetalCompatibilityKey as String: true])
            o.alwaysCopiesSampleData = false
            return o
        }
        outputs.forEach(reader.add)
        // From just inside the first frame to just inside the last, so rounding can't add or lose one.
        let inside = 0.2 / source.frameRate
        let from = source.frameTimes[start] + inside, to = source.frameTimes[max(start, end)] + inside
        reader.timeRange = CMTimeRange(start: source.trackTime(from), end: source.trackTime(max(to, from + inside)))
        guard reader.startReading() else { throw reader.error ?? SourceError.notVideo(source.url.lastPathComponent) }
    }

    deinit { reader.cancelReading() }

    /// Nil at the end.
    func next() throws -> Shot? {
        var got: [(Int, CVPixelBuffer)] = []
        for o in outputs {
            guard let f = try pull(o) else { return nil }
            got.append(f)
        }
        // Both lenses are recorded together. Should one be missing a frame, skip the other's too.
        while let late = got.map(\.0).max(), let i = got.firstIndex(where: { $0.0 < late }) {
            guard let f = try pull(outputs[i]) else { return nil }
            got[i] = f
        }
        return Shot(source: source, frame: got[0].0, time: source.frameTimes[got[0].0], buffers: got.map(\.1))
    }

    private func pull(_ o: AVAssetReaderTrackOutput) throws -> (Int, CVPixelBuffer)? {
        while let s = o.copyNextSampleBuffer() {
            guard let b = CMSampleBufferGetImageBuffer(s) else { continue }
            return (source.frame(at: source.time(CMSampleBufferGetPresentationTimeStamp(s)) + 0.2 / source.frameRate), b)
        }
        if reader.status == .failed { throw reader.error ?? SourceError.notVideo(source.url.lastPathComponent) }
        return nil
    }
}

extension Source {
    /// The full picture nearest to a time.
    public func nearestFull(_ time: Double) -> Int {
        let i = frame(at: time), k = fullFrames.partition { $0 > i }   // The first one after it.
        guard k > 0 else { return fullFrames.first ?? i }
        return k < fullFrames.count && fullFrames[k] - i < i - fullFrames[k - 1] ? fullFrames[k] : fullFrames[k - 1]
    }

    /// One frame. Reading an exact one can take a few tenths of a second, as it has to start from the last full picture
    /// before it; `quick` settles for that full picture, which is good enough for thumbnails.
    public func shot(at time: Double, quick: Bool = false, deep: Bool = false) throws -> Shot {
        let i = quick ? nearestFull(time) : frame(at: time)
        // A Mac that is busy loses a picture now and then. The next time it is there.
        guard let p = try FrameReader(self, from: i, through: i, deep: deep).next() ?? FrameReader(self, from: i, through: i, deep: deep).next() else { throw SourceError.notVideo(url.lastPathComponent) }
        return quick ? p : p.at(max(time, p.time))
    }
}

private extension [Int] {
    /// The first place in a sorted list where this becomes true.
    func partition(_ isAfter: (Int) -> Bool) -> Int {
        var (lo, hi) = (0, count)
        while lo < hi { let mid = (lo + hi) / 2; if isAfter(self[mid]) { hi = mid } else { lo = mid + 1 } }
        return lo
    }
}
