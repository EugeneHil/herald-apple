// LiveFileReceiving (e2e item 7): opens received files — the copy this
// device kept when a data-channel transfer completed, or a digest-verified
// download of a server file on its first open. The copy it hands out is
// held for as long as the preview shows it: the store never evicts it
// until `previewEnded`, and lets it go then.

import Conversation
import FileTransfer
import Foundation
import Messaging

struct LiveFileReceiving: FileReceiving {
    let store: any ReceivedFileStoring
    let server: ServerFileTransfer

    func localCopy(of file: FileMeta) -> URL? {
        guard let kept = store.location(sha256: file.sha256, name: file.name) else { return nil }
        return held(kept)
    }

    func download(_ file: FileMeta) async throws -> URL {
        try await download(file, progress: { _ in })
    }

    /// ServerFileTransfer verifies the digest over the staged file before
    /// it touches the destination and reports the received bytes under the
    /// file's own id; the verified file is moved into the store — the
    /// fetched bytes are never held in memory.
    func download(_ file: FileMeta, progress: @escaping TransferProgressReport) async throws -> URL {
        let fetched = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-fetched-\(UUID().uuidString)", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: fetched) }
        let verified = try await server.download(fileId: file.fileId, destination: fetched, progress: progress)
        // The header digest the bytes verified against is the sender's
        // claim about the content; the message's own field is what this
        // device was told it receives. They name one file or the file is
        // refused: what arrived is not what the message declared.
        guard verified == file.sha256 else {
            throw TransferError.digestMismatch(expected: file.sha256, actual: verified)
        }
        guard let kept = store.save(fileAt: fetched, name: file.name, sha256: file.sha256),
              let shown = held(kept)
        else {
            throw FileReceivingError.notKept
        }
        return shown
    }

    /// The preview is gone: the copy may be evicted again.
    func previewEnded(for url: URL) {
        store.release(url)
    }

    /// Takes the copy into use for as long as it is shown. Nil when the
    /// store lost it in the instant before: a copy is evictable until it
    /// is taken, so its presence is checked again once it is held.
    private func held(_ kept: URL) -> URL? {
        store.retain(kept)
        guard FileManager.default.fileExists(atPath: kept.path) else {
            store.release(kept)
            return nil
        }
        return kept
    }
}

enum FileReceivingError: Error {
    /// This device keeps no received files, or lost the copy as it was taken.
    case notKept
}
