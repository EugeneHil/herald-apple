// ByteProgressExchange (post-v0.1 polish): the progress-capable exchange of
// the pinned transport. A plain data task on the caller's session — the kind
// session.data(for:) runs — with the task's byte counters observed while it
// moves: bytes sent for a request with a body, bytes received otherwise. The
// session's delegate stays the only delegate in the exchange, so every trust
// decision (the SPKI pin, fail closed) is exactly the plain path's.

import Foundation
import Synchronization

final class ByteProgressExchange: @unchecked Sendable {
    private let state = Mutex<State>(State())

    private struct State {
        var task: URLSessionDataTask?
        var observation: NSKeyValueObservation?
        var cancelled = false
    }

    /// Runs the exchange. `progress` is last called before this returns or
    /// throws; cancelling the caller cancels the session's task.
    func data(
        for request: URLRequest,
        on session: URLSession,
        progress: @escaping HTTPProgress
    ) async throws -> (Data, URLResponse) {
        let isUpload = request.httpBody != nil || request.httpBodyStream != nil
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    // The last word on the count is read here — the counter
                    // notifications may still be catching up — and nothing is
                    // observed once the exchange has returned.
                    let counted: URLSessionDataTask? = self.state.withLock { state in
                        state.observation = nil
                        return state.task
                    }
                    if let counted {
                        progress(
                            Self.count(of: counted, isUpload: isUpload),
                            Self.expected(of: counted, isUpload: isUpload)
                        )
                    }
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, let response {
                        continuation.resume(returning: (data, response))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                let observed = task.observe(Self.counter(isUpload), options: [.new]) { task, _ in
                    progress(
                        Self.count(of: task, isUpload: isUpload),
                        Self.expected(of: task, isUpload: isUpload)
                    )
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

    private static func counter(_ isUpload: Bool) -> KeyPath<URLSessionDataTask, Int64> {
        isUpload ? \.countOfBytesSent : \.countOfBytesReceived
    }

    private static func count(of task: URLSessionDataTask, isUpload: Bool) -> Int64 {
        isUpload ? task.countOfBytesSent : task.countOfBytesReceived
    }

    private static func expected(of task: URLSessionDataTask, isUpload: Bool) -> Int64 {
        isUpload ? task.countOfBytesExpectedToSend : task.countOfBytesExpectedToReceive
    }
}
