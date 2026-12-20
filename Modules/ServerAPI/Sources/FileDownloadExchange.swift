// FileDownloadExchange: the file path of the pinned transport — the
// sibling of ByteProgressExchange for downloads. A plain download task on
// the caller's session — the loading system writes the body into its own
// temp file as it arrives, so a 100 MB download never sits in memory as
// one Data — with the task's received-byte counter observed while it
// moves. The session's delegate stays the only delegate in the exchange,
// so every trust decision (the SPKI pin, fail closed) is exactly the data
// paths'.

import Foundation
import Synchronization

final class FileDownloadExchange: @unchecked Sendable {
    private let state = Mutex<State>(State())

    private struct State {
        var task: URLSessionDownloadTask?
        var observation: NSKeyValueObservation?
        var cancelled = false
    }

    /// Runs the download. `progress` is last called before this returns or
    /// throws; cancelling the caller cancels the session's task, and the
    /// loading system discards its partial file. On success the body is a
    /// file this layer owns (a fresh `herald-download-…` in the app's temp
    /// directory) — never the loading system's own temp file, which it
    /// deletes the moment the completion handler returns.
    func file(
        for request: URLRequest,
        on session: URLSession,
        progress: @escaping HTTPProgress
    ) async throws -> (URL, URLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: request) { fileURL, response, error in
                    // The last word on the count is read here — the counter
                    // notifications may still be catching up — and nothing is
                    // observed once the exchange has returned.
                    let counted: URLSessionDownloadTask? = self.state.withLock { state in
                        state.observation = nil
                        return state.task
                    }
                    if let counted {
                        progress(counted.countOfBytesReceived, counted.countOfBytesExpectedToReceive)
                    }
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let fileURL, let response {
                        // Take the bytes over before resuming: the system
                        // removes its temp file as this handler returns, so
                        // only a move that happens here is safe.
                        let owned = FileManager.default.temporaryDirectory
                            .appendingPathComponent("herald-download-\(UUID().uuidString)", isDirectory: false)
                        do {
                            try FileManager.default.moveItem(at: fileURL, to: owned)
                            continuation.resume(returning: (owned, response))
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                let observed = task.observe(\.countOfBytesReceived, options: [.new]) { task, _ in
                    progress(task.countOfBytesReceived, task.countOfBytesExpectedToReceive)
                }
                let alreadyCancelled: Bool = state.withLock { state in
                    state.task = task
                    state.observation = observed
                    return state.cancelled
                }
                task.resume()
                if alreadyCancelled {
                    task.cancel()
                }
            }
        } onCancel: {
            state.withLock { $0.task }?.cancel()
        }
    }
}
