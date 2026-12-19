// FileReceiving (e2e item 7): the seam the conversation opens a received
// file through. The bytes of a data-channel file exist on the two devices
// only — this device's copy was kept when the transfer completed; a server
// file is fetched (digest-verified) on first open.

import Foundation
import Messaging

/// The conversation's receive seam; the real implementation lives in the
/// app roots (the kept-file store plus the server file client).
public protocol FileReceiving: Sendable {
    /// The copy this device already has of `file`, when it has one.
    func localCopy(of file: FileMeta) -> URL?
    /// Fetches a server-stored file and returns its local copy.
    func download(_ file: FileMeta) async throws -> URL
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
