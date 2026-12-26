import AVFoundation
import Foundation

/// Moves sound from a reader into a new file, on its own queue, while the video's
/// frame loop runs. `stop()` ends it for good, so nothing is appended once the writer is
/// cancelled.
final class AudioPassthrough: @unchecked Sendable {
    private let output: AVAssetReaderOutput
    private let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "TrendFrame.finish.audio")
    private let lock = NSLock()
    /// Every sample was copied, or the copy stopped or failed.
    private var isDone = false
    private var succeeded = true
    private var waiter: CheckedContinuation<Bool, Never>?

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput) {
        self.output = output
        self.input = input
    }

    func start() {
        input.requestMediaDataWhenReady(on: queue) { [self] in pump() }
    }

    /// Whether every sample was copied, once the copy is over.
    func finished() async -> Bool {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isDone {
                let result = succeeded
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// Ends the copy without finishing it (the export failed or was cancelled).
    func stop() {
        lock.lock()
        let pending = end(succeeded: false)
        lock.unlock()
        pending?.resume(returning: false)
    }

    private func pump() {
        lock.lock()
        var pending: CheckedContinuation<Bool, Never>?
        while !isDone, input.isReadyForMoreMediaData {
            guard let sample = output.copyNextSampleBuffer() else {
                input.markAsFinished()
                pending = end(succeeded: true)
                break
            }
            if !input.append(sample) { pending = end(succeeded: false) }
        }
        let result = succeeded
        lock.unlock()
        pending?.resume(returning: result)
    }

    /// Marks the copy over; returns the waiter to resume once the lock is released. Call with
    /// the lock held.
    private func end(succeeded result: Bool) -> CheckedContinuation<Bool, Never>? {
        guard !isDone else { return nil }
        isDone = true
        succeeded = result
        defer { waiter = nil }
        return waiter
    }
}
