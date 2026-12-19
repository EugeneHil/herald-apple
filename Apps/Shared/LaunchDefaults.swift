// LaunchDefaults: the defaults the app root reads and writes the session
// through. A test host must never touch the user's real defaults — the
// smoke session the root seeds would overwrite a registered session and
// outlive the test run — so under XCTest the root runs on a
// process-private in-memory store instead.

import Foundation
import ServerAPI
import Synchronization

enum LaunchDefaults {
    /// The root's session store: the user's real defaults, or — under a
    /// test host — a store nothing written to leaves the process.
    static func store(isRunningUnderTestHost: Bool) -> any DefaultsWriting {
        isRunningUnderTestHost ? VolatileDefaults() : UserDefaultsWriter()
    }
}

/// A process-private `DefaultsWriting` store.
final class VolatileDefaults: DefaultsWriting, Sendable {
    private let storage = Mutex<[String: Data]>([:])

    func setData(_ data: Data, forKey key: String) {
        storage.withLock { $0[key] = data }
    }

    func data(forKey key: String) -> Data? {
        storage.withLock { $0[key] }
    }

    func removeObject(forKey key: String) {
        storage.withLock { _ = $0.removeValue(forKey: key) }
    }
}
