// SmokeTests (Plan 4 Task 13 part 2, LNK-39): the composition smoke — the
// real root builds the full session graph over a synthetic config (no
// force unwraps, build failure surfaces as a nil the test asserts on) —
// and the launch smoke — the test host boots the real app, which seeds a
// synthetic session and composes the chats phase.

@testable import Calls
@testable import HeraldMac
import ServerAPI
import XCTest

/// In-memory DefaultsWriting (the Settings test target's shape).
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

@MainActor
final class CompositionSmokeTests: XCTestCase {
    func test_mac_root_builds_full_graph() async throws {
        let built = await Self.buildGraph()
        let graph = try XCTUnwrap(built, "the graph builds over a valid config")

        XCTAssertFalse(graph.callLayout.showsCallScreen, "no call is live at composition")
        XCTAssertEqual(graph.coordinator.currentState.kind, .idle)
        XCTAssertTrue(graph.chatsViewModel.rows.isEmpty)
        // A conversation view model composes from the graph's multiplexer
        // branches (its streams are subscribed lazily per selection).
        let conversation = graph.makeConversationViewModel(peer: "bob")
        XCTAssertTrue(conversation.rows.isEmpty)
        graph.stop()
    }

    func test_mac_view_model_starting_after_a_disconnect_shows_offline() async throws {
        let built = await Self.buildGraph()
        let graph = try XCTUnwrap(built, "the graph builds over a valid config")
        defer { graph.stop() }

        // The service reports a disconnect. An already-started view model
        // shows it, which also guarantees the event passed the
        // multiplexer...
        graph.settingsViewModel.start()
        await graph.messaging.handle(.disconnected(code: 1006))
        try await Self.waitUntil("the disconnect never reached a running view model") {
            !graph.settingsViewModel.online
        }

        // ...then a conversation opens. Its view model subscribes after the
        // fact: the connection state is state, not news, so it must start
        // from the current state instead of its online default.
        let conversation = graph.makeConversationViewModel(peer: "bob")
        conversation.start()
        try await Self.waitUntil("a view model that started after the disconnect stayed online") {
            !conversation.online
        }
        XCTAssertTrue(conversation.showOfflineBanner)
    }

    /// The composition over the synthetic config (nothing is sent: the
    /// smoke host is unroutable).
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

    /// Polls `condition` until it holds; fails the test when it does not
    /// within 5 s.
    private static func waitUntil(_ failure: String, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else {
                XCTFail(failure)
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

@MainActor
final class LaunchSmokeTests: XCTestCase {
    func test_app_launches_and_shows_chats() async throws {
        // The app booted as this bundle's test host; its root seeded the
        // synthetic session and composed the graph from the root view's
        // task. The signaling client's background reconnect loop against
        // the unroutable smoke host is harmless.
        let root = try await Self.launchedRoot()
        let graph = try XCTUnwrap(root.graph)
        XCTAssertEqual(graph.config.username, "smoke-user")
        XCTAssertEqual(graph.deviceId, "42")
        XCTAssertFalse(graph.callLayout.showsCallScreen)
    }

    func test_test_host_session_stays_out_of_real_defaults() throws {
        // The root seeds the smoke session into its launch store at init.
        // Under a test host that store must be process-private: a write
        // through it never reaches the user's real defaults — the smoke
        // session would otherwise overwrite a registered session and
        // outlive the test run.
        let root = try XCTUnwrap(RootState.shared)
        XCTAssertEqual(
            SessionConfigStore(defaults: root.defaults).load()?.host,
            "smoke.herald.test",
            "the smoke session lives in the root's launch store"
        )

        // Unique per run: a marker left behind by an older, leaky build
        // must not fail this test.
        let marker = "io.github.eugenehil.herald.tests.launch-store-marker.\(UUID().uuidString)"
        root.defaults.setData(Data([42]), forKey: marker)
        XCTAssertNil(
            UserDefaults.standard.data(forKey: marker),
            "a write through the test host's launch store reached the real defaults"
        )
    }

    func test_call_state_selects_the_sidebar_conversation() throws {
        // Spec 4.7: the conversation is a sidebar during a call. The shell
        // hands every call-state change to the root, which keeps the
        // selection in step (MacShellLayoutTests covers the rules).
        let root = try XCTUnwrap(RootState.shared)
        let graph = try XCTUnwrap(root.graph)
        let layout = graph.callLayout
        defer {
            // Leave the host's shell as the launch left it.
            root.deselect()
            layout.update(.idle)
            root.callLayoutChanged(layout)
        }

        // A call rings with no conversation open: the sidebar shows the
        // caller's.
        layout.update(Self.callState(.incomingRinging, peer: "bob"))
        root.callLayoutChanged(layout)
        XCTAssertEqual(root.selectedPeer, "bob")
        XCTAssertNotNil(root.conversationViewModel, "the sidebar's conversation is composed")

        // Another chat picked from the list during the call becomes the
        // selection; later snapshots of the call do not reopen the
        // caller's...
        root.select(peer: "alice")
        layout.update(Self.callState(.active, peer: "bob"))
        root.callLayoutChanged(layout)
        XCTAssertEqual(root.selectedPeer, "alice")

        // ...and it stays once the call ends.
        layout.update(Self.callState(.ended, peer: "bob", endReason: .normal))
        root.callLayoutChanged(layout)
        XCTAssertEqual(root.selectedPeer, "alice")
        XCTAssertNotNil(root.conversationViewModel)
        root.deselect()

        // A call that ends unanswered takes the conversation it opened
        // with it.
        layout.update(Self.callState(.incomingRinging, peer: "carol"))
        root.callLayoutChanged(layout)
        XCTAssertEqual(root.selectedPeer, "carol")
        layout.update(Self.callState(.ended, peer: "carol", endReason: .missed))
        root.callLayoutChanged(layout)
        XCTAssertNil(root.conversationViewModel)
    }

    /// The launched app's root (the launch smoke's precondition): the app
    /// booted as this bundle's test host, its root seeded the synthetic
    /// session and composed the graph from the root view's task.
    private static func launchedRoot() async throws -> RootState {
        let deadline = Date().addingTimeInterval(10)
        while !(RootState.shared?.phase == .chats && RootState.shared?.graph != nil) {
            guard Date() < deadline else {
                XCTFail("the app did not reach the chats phase within 10 s")
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return try XCTUnwrap(RootState.shared)
    }

    private static func callState(
        _ kind: CallState.Kind,
        peer: String,
        endReason: CallEndReason? = nil
    ) -> CallState {
        CallState(kind: kind, callId: "c1", peer: peer, video: false, endReason: endReason)
    }
}
