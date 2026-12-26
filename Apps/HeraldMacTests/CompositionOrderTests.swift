// CompositionOrderTests (F1, 2026-12-22 rehearsal): the built session
// graph must carry the session signaling branches. Creating the signaling
// multiplexer starts the client's connect loop during composition, and the
// multiplexer replays state to late branches, never news — a branch that
// arrives with start()'s tasks misses everything the server pushed at
// connect, which is how the relaunch backlog was lost 3/3 on the
// simulator. The pin looks the branch field up through Mirror so it runs
// (and fails) against an unmodified composition instead of failing to
// compile there.

@testable import HeraldMac
import ServerAPI
import XCTest

@MainActor
final class CompositionOrderTests: XCTestCase {
    func test_graph_carries_session_signaling_branches() async throws {
        let built = await Self.buildGraph()
        let graph = try XCTUnwrap(built, "the smoke environment builds the graph")
        defer { graph.stop() }

        let fields = Mirror(reflecting: graph).children.compactMap(\.label)
        XCTAssertTrue(
            fields.contains("signalingBranches"),
            "the graph must carry the messaging and transfer signaling branches subscribed "
                + "at assembly construction (F1): fields=\(fields)"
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
