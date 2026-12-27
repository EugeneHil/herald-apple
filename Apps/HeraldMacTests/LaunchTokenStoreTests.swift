// LaunchTokenStore tests (F9): the token store the app's session runs on.
// A test host must never read the user's real device token — its keychain
// item's ACL does not admit a freshly built host, and macOS blocks the read
// on a SecurityAgent prompt nobody answers — so under XCTest the store is
// process-private, the same way LaunchDefaults isolates the defaults.

@testable import HeraldMac
import ServerAPI
import XCTest

final class LaunchTokenStoreTests: XCTestCase {
    func test_test_host_store_is_process_private() async throws {
        let store = LaunchTokenStore.store(isRunningUnderTestHost: true)

        XCTAssertFalse(store is KeychainTokenStore, "a test host must not hold the real keychain store")
        try await store.save("tok-host")
        let loaded = try await store.load()
        XCTAssertEqual(loaded, "tok-host")
        try await store.clear()
        let cleared = try await store.load()
        XCTAssertNil(cleared)
    }

    func test_real_launch_keeps_the_keychain_store() {
        let store = LaunchTokenStore.store(isRunningUnderTestHost: false)

        XCTAssertTrue(store is KeychainTokenStore, "a real launch keeps the device token in the Keychain (spec 6)")
    }
}
