import AVFoundation

/// Reading a video stopped for good, with no error from the system.
struct ReadingStalled: LocalizedError {
    var errorDescription: String? { "The video stopped loading. Try again." }
}

extension AVAssetReaderOutput {
    /// The next sample, or `ReadingStalled` when none comes within `limit` seconds.
    ///
    /// The system's video decoder can stop answering while it is very busy, and then `copyNextSampleBuffer` never returns.
    /// After a stall, leave `reader` alone: its call is still waiting on `queue`.
    func nextSample(of reader: AVAssetReader, on queue: DispatchQueue, within limit: Double = 10) throws -> CMSampleBuffer? {
        let call = Call(reader, self), done = DispatchSemaphore(value: 0)
        queue.async { call.sample = call.output.copyNextSampleBuffer(); done.signal() }
        guard done.wait(timeout: .now() + limit) == .success else { throw ReadingStalled() }
        return call.sample
    }

    /// Keeps the reader for as long as the call takes. The semaphore keeps the two threads from touching the sample at the same time.
    private final class Call: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderOutput
        var sample: CMSampleBuffer?
        init(_ reader: AVAssetReader, _ output: AVAssetReaderOutput) { self.reader = reader; self.output = output }
    }
}
