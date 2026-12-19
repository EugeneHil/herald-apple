// TransferCoordinator server upload (post-v0.1 polish): the server fallback
// with its bytes reported as they move, split out of
// TransferCoordinator.swift so each file stays inside the lint budgets. The
// public entry points stay in the files that already held them.

import Foundation

extension TransferCoordinator {
    /// The server fallback, reporting the upload's bytes to `progress`: one
    /// upload per `callId` at a time, no accept needed — the bytes go
    /// straight up — and the transfer is recorded as a normal msg.send
    /// message. Every report carries one local id for the whole upload: the
    /// server assigns the file's id only in its reply.
    @discardableResult
    func sendViaServer(
        fileURL: URL,
        callId: String,
        peer: String,
        progress: @escaping TransferProgressReport
    ) async throws -> CompletedTransfer {
        guard !activeServerCalls.contains(callId) else {
            throw TransferError.transferAlreadyActive
        }
        activeServerCalls.insert(callId)
        defer { activeServerCalls.remove(callId) }
        let uploadId = UUID().uuidString
        let reply = try await server.upload(fileURL: fileURL) { transferred, total in
            progress(TransferProgress(fileId: uploadId, bytesTransferred: transferred, totalBytes: total))
        }
        let completed = CompletedTransfer(
            callId: callId,
            fileId: reply.fileId,
            name: fileURL.lastPathComponent,
            size: reply.size,
            sha256: reply.sha256,
            transport: .server
        )
        await recordCompletion(completed, to: peer)
        eventsContinuation.yield(.completed(completed))
        return completed
    }
}
