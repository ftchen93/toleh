import Foundation

/// Does work on a thread of its own: everything that waits for frames, for the disk or for the graphics chip.
///
/// A detached task won't do. All of those share as many threads as the Mac has cores, and the system's own video reader
/// needs one of them now and then. Once every one of them waits for a frame, none ever comes, and the app hangs for good.
public func apart<T: Sendable, E: Error>(_ quality: QualityOfService = .userInitiated, _ work: @escaping @Sendable () throws(E) -> T) async throws(E) -> T {
    let result: Result<T, E> = await withCheckedContinuation { done in
        let t = Thread { done.resume(returning: Result(catching: work)) }
        t.qualityOfService = quality
        t.start()
    }
    return try result.get()
}
