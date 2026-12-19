// FileStaging (e2e item 7): a picked file is security-scoped and may live
// in the cloud (the document picker hands out URLs the app may read only
// while it holds access), so the conversation sends a copy from its own
// temporary directory instead — the transfer reads a stable local file
// that keeps the picked name.

import Foundation

enum FileStaging {
    struct Staged {
        let url: URL
        let size: Int64
    }

    /// Copies `picked` into the outgoing directory; throws when the pick
    /// cannot be read.
    static func stage(_ picked: URL) throws -> Staged {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                picked.stopAccessingSecurityScopedResource()
            }
        }
        let size = try fileSize(picked)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-outgoing", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent(picked.lastPathComponent, isDirectory: false)
        try FileManager.default.copyItem(at: picked, to: staged)
        return Staged(url: staged, size: size)
    }

    /// Removes a staged copy; nil (a pick that could not be read) is
    /// nothing to remove.
    static func discard(_ stagedURL: URL?) {
        guard let directory = stagedURL?.deletingLastPathComponent() else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    private static func fileSize(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = attributes[.size] as? NSNumber else {
            throw CocoaError(.fileReadUnknown)
        }
        return number.int64Value
    }
}
