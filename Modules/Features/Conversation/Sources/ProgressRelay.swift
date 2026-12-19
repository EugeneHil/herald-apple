// ProgressRelay (post-v0.1 polish): hands the progress reports of one
// server transfer to the main actor in the order they were made — they
// arrive from any thread — and lets its owner wait for the last one before
// moving on, so no bar is left behind once the transfer lands or fails.

import FileTransfer
import Foundation

@MainActor
final class ProgressRelay {
    private let continuation: AsyncStream<TransferProgress>.Continuation
    private let drain: Task<Void, Never>

    /// The reporter handed to the transfer; safe to call from any thread.
    nonisolated let report: TransferProgressReport

    init(apply: @escaping @MainActor (TransferProgress) -> Void) {
        let (stream, continuation) = AsyncStream<TransferProgress>.makeStream()
        self.continuation = continuation
        report = { [continuation] in continuation.yield($0) }
        drain = Task { @MainActor in
            for await progress in stream {
                apply(progress)
            }
        }
    }

    deinit {
        continuation.finish()
    }

    /// Stops accepting reports and returns once every accepted one was applied.
    func close() async {
        continuation.finish()
        await drain.value
    }
}
