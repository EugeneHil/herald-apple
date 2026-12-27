// LaunchDefaults: the defaults and the device token store the app's session
// runs on. A test host must never touch the user's real defaults — the
// smoke session the root seeds would overwrite a registered session and
// outlive the test run — nor their real Keychain item, so under XCTest the
// session runs on process-private in-memory stores instead.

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

/// The same rule for the device token: the user's token lives in the login
/// Keychain, and a freshly built test host is not on the item's access list,
/// so a read there blocks on a SecurityAgent prompt nobody answers (F9).
enum LaunchTokenStore {
    /// The session's token store: the Keychain (spec 6), or — under a test
    /// host — a store nothing written to leaves the process.
    static func store(
        isRunningUnderTestHost: Bool = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    ) -> any TokenStoring {
        isRunningUnderTestHost ? VolatileTokenStore() : KeychainTokenStore()
    }
}

/// A process-private `TokenStoring` store.
final class VolatileTokenStore: TokenStoring, Sendable {
    private let storage = Mutex<String?>(nil)

    func save(_ token: String) async throws {
        storage.withLock { $0 = token }
    }

    func load() async throws -> String? {
        storage.withLock { $0 }
    }

    func clear() async throws {
        storage.withLock { $0 = nil }
    }
}
