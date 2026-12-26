// StorePersistenceTests (F2, 2026-12-22 rehearsal): the composition's
// message store must live on disk. An in-memory store empties on every
// relaunch, and the client cannot re-fetch history it never stored — the
// server replays only above the delivered watermark — so a rebuilt graph
// has to read the store the previous one wrote.

@testable import HeraldMac
import Messaging
import ServerAPI
import XCTest

@MainActor
final class StorePersistenceTests: XCTestCase {
    func test_rebuilt_graph_keeps_the_history() async throws {
        Self.removeStoreFiles()
        defer { Self.removeStoreFiles() }

        let firstBuilt = await Self.buildGraph()
        let first = try XCTUnwrap(firstBuilt, "the smoke environment builds the graph")
        let conversation = ConversationKey.key("smoke-user", "smoke-peer")
        _ = await first.store.append(StoredMessage(
            id: "persist-1",
            conversation: conversation,
            from: "smoke-user",
            to: "smoke-peer",
            text: "survives a relaunch",
            file: nil,
            seq: 1,
            ts: 1000
        ))
        first.stop()

        let secondBuilt = await Self.buildGraph()
        let second = try XCTUnwrap(secondBuilt, "the rebuild builds a fresh graph")
        defer { second.stop() }
        let history = await second.store.history(conversation: conversation)
        XCTAssertFalse(
            history.isEmpty,
            "a rebuilt graph reads the store the first one wrote (F2)"
        )
    }

    /// The composition smoke's build (the unroutable smoke host never
    /// answers; the client's retries are harmless here).
    private static func buildGraph() async -> SessionGraph? {
        let defaults = SmokeDefaults()
        let configStore = SessionConfigStore(defaults: defaults)
        let config = SessionConfig(
            host: "smoke.herald.test",
            port: 443,
            pin: "c21va2Rldg==",
            username: "smoke-user"
        )
        return await SessionGraph.build(
            config: config,
            deviceId: "42",
            defaults: defaults,
            configStore: configStore,
            makeReporting: makePlatformReporting
        )
    }

    /// The composition's store path (Application Support, the fix's
    /// location) — removed so the test starts and ends with no store.
    /// All three files must go together: deleting only the WAL and SHM
    /// sidecars of a WAL-mode database leaves a schema-less main file
    /// that the next open cannot read (SQLite disk I/O error).
    private static func removeStoreFiles() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let dir = support?.appendingPathComponent("Herald", isDirectory: true) else { return }
        for name in ["messages.sqlite3", "messages.sqlite3-wal", "messages.sqlite3-shm"] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}

/// In-memory DefaultsWriting (the Settings test target's shape, the
/// CompositionSmokeTests copy).
private final class SmokeDefaults: DefaultsWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func setData(_ data: Data, forKey key: String) {
        lock.withLock { storage[key] = data }
    }

    func data(forKey key: String) -> Data? {
        lock.withLock { storage[key] }
    }

    func removeObject(forKey key: String) {
        lock.withLock { _ = storage.removeValue(forKey: key) }
    }
}
