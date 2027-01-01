// ReceivedFileStore (e2e item 7, eviction post-v0.1 polish): where a file
// received on this device lives. A data-channel transfer used to be
// discarded right after its digest check and a server file was never
// downloaded, so a file bubble had nothing to open.
//
// Eviction: whenever a file is stored and the store is over its cap
// (`maxBytes`, 1 GiB live), the least recently used copies go until it
// fits — last use is the last time a copy was taken into a preview
// (`retain`), or its store time when it never was. Never evicted: the file
// being stored and a copy in use, so a store may sit over its cap while
// such copies exist. An evicted copy simply has no location again: opening
// it fails as "not on this device", or fetches it once more while the
// server still has it.

import Foundation
import Synchronization

/// The seam the transfer coordinator and the conversation share: what this
/// device keeps of the files it received.
public protocol ReceivedFileStoring: Sendable {
    /// Keeps the verified bytes; nil when this store keeps nothing.
    @discardableResult
    func save(_ data: Data, name: String, sha256: String) -> URL?
    /// Keeps a verified file that already lives on disk by moving it into
    /// the store — the bytes are never read back whole; nil when this
    /// store keeps nothing.
    @discardableResult
    func save(fileAt url: URL, name: String, sha256: String) -> URL?
    /// The kept copy, when this device has it.
    func location(sha256: String, name: String) -> URL?
    /// A kept copy is in use — open in a preview: never evicted once this
    /// returns, until it is released, and its last use is now. A copy is
    /// evictable until then: retain it before handing it out, and make
    /// sure it is still there.
    func retain(_ url: URL)
    /// The copy is no longer in use.
    func release(_ url: URL)
}

public extension ReceivedFileStoring {
    /// Nothing to protect: a store that keeps nothing evicts nothing.
    func retain(_: URL) {}

    func release(_: URL) {}
}

/// The store under a directory of the app's own.
public struct ReceivedFileStore: ReceivedFileStoring {
    /// The live store's cap: 1 GiB of kept files.
    public static let defaultCapBytes: Int64 = 1024 * 1024 * 1024

    private let directory: URL
    private let maxBytes: Int64
    private let now: @Sendable () -> Date
    private let state: StoreState

    /// - Parameters:
    ///   - maxBytes: the cap eviction enforces whenever a file is stored.
    ///   - now: the clock a copy's "last used" is read from.
    public init(
        directory: URL,
        maxBytes: Int64 = ReceivedFileStore.defaultCapBytes,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.now = now
        state = StoreState()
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

    /// Keeps the bytes, then evicts the least recently used copies until the
    /// store fits its cap again.
    @discardableResult
    public func save(_ data: Data, name: String, sha256: String) -> URL? {
        guard let url = resolvedURL(sha256: sha256, name: name) else { return nil }
        return state.inUse.withLock { inUse in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                return nil
            }
            Self.touch(url, at: now())
            evictOverflow(keeping: url, inUse: inUse)
            return url
        }
    }

    /// Keeps a verified on-disk file by moving it into the store, then
    /// evicts the least recently used copies exactly as `save(_:name:sha256:)`
    /// does. The bytes are never read into memory; a file on another volume
    /// cannot be renamed over and is copied instead.
    @discardableResult
    public func save(fileAt file: URL, name: String, sha256: String) -> URL? {
        guard let url = resolvedURL(sha256: sha256, name: name) else { return nil }
        return state.inUse.withLock { inUse in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: url)
                do {
                    try FileManager.default.moveItem(at: file, to: url)
                } catch {
                    try FileManager.default.copyItem(at: file, to: url)
                }
            } catch {
                return nil
            }
            Self.touch(url, at: now())
            evictOverflow(keeping: url, inUse: inUse)
            return url
        }
    }

    public func location(sha256: String, name: String) -> URL? {
        guard let url = resolvedURL(sha256: sha256, name: name),
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    public func retain(_ url: URL) {
        state.inUse.withLock { $0.formUnion([Self.key(url)]) }
        Self.touch(url, at: now())
    }

    public func release(_ url: URL) {
        state.inUse.withLock { $0.subtract([Self.key(url)]) }
    }

    // MARK: - Eviction

    /// Removes the least recently used copies until the store fits its cap
    /// again. Never touched: the copy just stored and the copies in use —
    /// their bytes still count, so a store may sit over its cap while they
    /// are shown. The caller holds the store's lock.
    private func evictOverflow(keeping kept: URL, inUse: Set<String>) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: directory.path) else { return }
        var total: Int64 = 0
        var candidates: [Candidate] = []
        for name in names {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            guard let size = Self.byteCount(of: url), let lastUsed = Self.lastUsed(of: url) else { continue }
            total += size
            let key = Self.key(url)
            if key != Self.key(kept), !inUse.contains(key) {
                candidates.append(Candidate(url: url, size: size, lastUsed: lastUsed))
            }
        }
        for candidate in candidates.sorted(by: { $0.lastUsed < $1.lastUsed }) where total > maxBytes {
            guard (try? files.removeItem(at: candidate.url)) != nil else { continue }
            total -= candidate.size
        }
    }

    /// A copy eviction may remove.
    private struct Candidate {
        let url: URL
        let size: Int64
        let lastUsed: Date
    }

    /// A copy's last use is its modification time: set when it is stored
    /// and refreshed every time it is handed to a preview.
    private static func touch(_ url: URL, at date: Date) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private static func byteCount(of url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber
        else {
            return nil
        }
        return number.int64Value
    }

    private static func lastUsed(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// Is this exactly a SHA-256 digest in its canonical shape: 64
    /// lowercase hex characters. The digest arrives from the peer's
    /// message (a `FileMeta.sha256` nobody validated before), so it is
    /// never trusted as a path component before this check passes.
    static func isValidDigest(_ sha256: String) -> Bool {
        sha256.count == 64 && sha256.allSatisfy { char in
            guard char.isASCII, char.unicodeScalars.count == 1,
                  let scalar = char.unicodeScalars.first
            else { return false }
            switch scalar.value {
            case 0x30 ... 0x39, 0x61 ... 0x66: return true // 0-9, a-f
            default: return false
            }
        }
    }

    /// The path a verified digest and the sanitised name resolve to, nil
    /// when the digest is not canonical or the resolution would land
    /// outside the store directory. The standardized-prefix check is the
    /// real boundary: it holds even if the digest rule above ever changed.
    private func resolvedURL(sha256: String, name: String) -> URL? {
        guard Self.isValidDigest(sha256) else { return nil }
        let url = directory.appendingPathComponent("\(sha256)-\(Self.safe(name))", isDirectory: false)
        guard url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/") else {
            return nil
        }
        return url
    }

    /// The name comes from the peer: only its last path component is used,
    /// so it can never point outside the store.
    private static func safe(_ name: String) -> String {
        let component = (name as NSString).lastPathComponent
        return component.isEmpty ? "file" : component
    }
}

/// The copies in use right now. Eviction and `retain` take the same lock,
/// so a copy is safe from the moment `retain` returns.
private final class StoreState: Sendable {
    let inUse = Mutex<Set<String>>([])
}

/// Keeps nothing: the coordinator's default, so a test run never writes
/// into the app's support directory.
public struct DisabledReceivedFileStore: ReceivedFileStoring {
    public init() {}

    public func save(_: Data, name _: String, sha256 _: String) -> URL? {
        nil
    }

    public func save(fileAt _: URL, name _: String, sha256 _: String) -> URL? {
        nil
    }

    public func location(sha256 _: String, name _: String) -> URL? {
        nil
    }
}
