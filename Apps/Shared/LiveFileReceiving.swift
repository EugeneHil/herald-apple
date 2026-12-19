// LiveFileReceiving (e2e item 7): opens received files — the copy this
// device kept when a data-channel transfer completed, or a digest-verified
// download of a server file on its first open.

import Conversation
import FileTransfer
import Foundation
import Messaging

struct LiveFileReceiving: FileReceiving {
    let store: any ReceivedFileStoring
    let server: ServerFileTransfer

    func localCopy(of file: FileMeta) -> URL? {
        store.location(sha256: file.sha256, name: file.name)
    }

    func download(_ file: FileMeta) async throws -> URL {
        try await download(file, progress: { _ in })
    }

    /// ServerFileTransfer verifies the digest before it writes anything and
    /// reports the received bytes under the file's own id.
    func download(_ file: FileMeta, progress: @escaping TransferProgressReport) async throws -> URL {
        let fetched = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-fetched-\(UUID().uuidString)", isDirectory: false)
        try await server.download(fileId: file.fileId, destination: fetched, progress: progress)
        defer { try? FileManager.default.removeItem(at: fetched) }
        let bytes = try Data(contentsOf: fetched)
        guard let kept = store.save(bytes, name: file.name, sha256: file.sha256) else {
            throw FileReceivingError.notKept
        }
        return kept
    }
}

enum FileReceivingError: Error {
    /// This device keeps no received files.
    case notKept
}
