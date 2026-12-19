// FileReceiving (e2e item 7): the seam the conversation opens a received
// file through. The bytes of a data-channel file exist on the two devices
// only — this device's copy was kept when the transfer completed; a server
// file is fetched (digest-verified) on first open.

import FileTransfer
import Foundation
import Messaging

/// The conversation's receive seam; the real implementation lives in the
/// app roots (the kept-file store plus the server file client).
public protocol FileReceiving: Sendable {
    /// The copy this device already has of `file`, when it has one.
    func localCopy(of file: FileMeta) -> URL?
    /// Fetches a server-stored file and returns its local copy.
    func download(_ file: FileMeta) async throws -> URL
    /// As `download(_:)`, reporting the received bytes to `progress` as they
    /// arrive — the same progress the data-channel path streams.
    func download(_ file: FileMeta, progress: @escaping TransferProgressReport) async throws -> URL
    /// The copy a `localCopy`/`download` handed out is no longer shown: the
    /// receiver may let it go.
    func previewEnded(for url: URL)
}

public extension FileReceiving {
    /// The plain download: a receiver that implements only `download(_:)`
    /// reports nothing.
    func download(_ file: FileMeta, progress _: @escaping TransferProgressReport) async throws -> URL {
        try await download(file)
    }

    /// A receiver that holds nothing has nothing to let go.
    func previewEnded(for _: URL) {}
}

/// Why opening a file failed, for the bubble it belongs to.
public struct FileOpenFailure: Equatable {
    public let fileId: String
    public let message: String

    public init(fileId: String, message: String) {
        self.fileId = fileId
        self.message = message
    }
}
