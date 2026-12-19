// ReceivedFileStore (e2e item 7): where a file received on this device
// lives. A data-channel transfer used to be discarded right after its
// digest check and a server file was never downloaded, so a file bubble
// had nothing to open.

import Foundation

/// The seam the transfer coordinator and the conversation share: what this
/// device keeps of the files it received.
public protocol ReceivedFileStoring: Sendable {
    /// Keeps the verified bytes; nil when this store keeps nothing.
    @discardableResult
    func save(_ data: Data, name: String, sha256: String) -> URL?
    /// The kept copy, when this device has it.
    func location(sha256: String, name: String) -> URL?
}

/// The store under a directory of the app's own.
public struct ReceivedFileStore: ReceivedFileStoring {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The store under the app's Application Support directory: received
    /// files stay across relaunches.
    public static func live() -> ReceivedFileStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return ReceivedFileStore(
            directory: support.appendingPathComponent("Herald/Received", isDirectory: true)
        )
    }

    public func save(_ data: Data, name: String, sha256: String) -> URL? {
        let url = fileURL(sha256: sha256, name: name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    public func location(sha256: String, name: String) -> URL? {
        let url = fileURL(sha256: sha256, name: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// `<sha256>-<name>` under the store directory.
    private func fileURL(sha256: String, name: String) -> URL {
        directory.appendingPathComponent("\(sha256)-\(Self.safe(name))", isDirectory: false)
    }

    /// The name comes from the peer: only its last path component is used,
    /// so it can never point outside the store.
    private static func safe(_ name: String) -> String {
        let component = (name as NSString).lastPathComponent
        return component.isEmpty ? "file" : component
    }
}

/// Keeps nothing: the coordinator's default, so a test run never writes
/// into the app's support directory.
public struct DisabledReceivedFileStore: ReceivedFileStoring {
    public init() {}

    public func save(_: Data, name _: String, sha256 _: String) -> URL? {
        nil
    }

    public func location(sha256 _: String, name _: String) -> URL? {
        nil
    }
}
