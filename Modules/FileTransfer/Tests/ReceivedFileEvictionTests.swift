// Kept-file eviction (post-v0.1 polish): a store over a temporary
// directory with a tiny cap and a clock the test sets by hand. A new file
// over the cap evicts the least recently used copy and leaves the others;
// the file being stored and a copy in a preview are never evicted; an
// evicted copy has no location again.

import FileTransfer
import Foundation
import XCTest

/// A clock the test sets by hand.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        current = start
    }

    func advance(minutes: Int) {
        lock.withLock {
            current = current.addingTimeInterval(Double(minutes) * 60)
        }
    }

    var now: @Sendable () -> Date {
        { [self] in lock.withLock { current } }
    }
}

final class ReceivedFileEvictionTests: XCTestCase {
    private let clock = ManualClock(Date(timeIntervalSince1970: 1_700_000_000))
    private var directory = FileManager.default.temporaryDirectory

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("received-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    /// Ten-byte copies under a cap of two and a half.
    private func makeStore(cap: Int64 = 25) -> ReceivedFileStore {
        ReceivedFileStore(directory: directory, maxBytes: cap, now: clock.now)
    }

    private func sha(_ name: String) -> String {
        sha256Hex(Data(name.utf8))
    }

    @discardableResult
    private func save(_ store: ReceivedFileStore, _ name: String, bytes: Int = 10) throws -> URL {
        try XCTUnwrap(store.save(Data(repeating: 1, count: bytes), name: name, sha256: sha(name)))
    }

    private func kept(_ store: ReceivedFileStore, _ name: String) -> Bool {
        store.location(sha256: sha(name), name: name) != nil
    }

    func test_a_new_file_over_the_cap_evicts_the_least_recently_used() throws {
        let store = makeStore()
        try save(store, "a")
        clock.advance(minutes: 1)
        try save(store, "b")
        clock.advance(minutes: 1)

        try save(store, "c")

        XCTAssertFalse(kept(store, "a"), "the oldest copy makes room")
        XCTAssertTrue(kept(store, "b"), "the others are intact")
        XCTAssertTrue(kept(store, "c"))
    }

    func test_under_the_cap_nothing_is_evicted() throws {
        let store = makeStore()
        try save(store, "a")
        clock.advance(minutes: 1)
        try save(store, "b")

        XCTAssertTrue(kept(store, "a"))
        XCTAssertTrue(kept(store, "b"))
    }

    func test_the_last_open_counts_as_the_use() throws {
        let store = makeStore()
        let first = try save(store, "a")
        clock.advance(minutes: 1)
        try save(store, "b")
        // Opened and closed again: the older copy is now the more recent.
        clock.advance(minutes: 1)
        store.retain(first)
        store.release(first)
        clock.advance(minutes: 1)

        try save(store, "c")

        XCTAssertTrue(kept(store, "a"), "the last-opened copy stays")
        XCTAssertFalse(kept(store, "b"), "the copy nobody opened lately makes room")
    }

    func test_a_copy_in_a_preview_is_never_evicted() throws {
        let store = makeStore()
        let shown = try save(store, "a")
        clock.advance(minutes: 1)
        try save(store, "b")
        clock.advance(minutes: 1)
        store.retain(shown)
        clock.advance(minutes: 1)

        try save(store, "c")

        XCTAssertTrue(kept(store, "a"), "the copy in the preview is never evicted")
        XCTAssertFalse(kept(store, "b"), "the next least recent copy makes room instead")

        // Once the preview is gone the copy is an ordinary candidate again.
        store.release(shown)
        clock.advance(minutes: 1)
        try save(store, "d")

        XCTAssertFalse(kept(store, "a"), "released, it is the least recent copy now")
        XCTAssertTrue(kept(store, "c"))
        XCTAssertTrue(kept(store, "d"))
    }

    func test_the_file_being_stored_is_never_evicted() throws {
        let store = makeStore(cap: 15)
        try save(store, "a")
        try save(store, "b")

        // Bigger than the whole cap: it stays, everything else makes room.
        try save(store, "big", bytes: 20)

        XCTAssertFalse(kept(store, "a"))
        XCTAssertFalse(kept(store, "b"))
        XCTAssertTrue(kept(store, "big"), "the file being stored is never the one evicted")
    }

    func test_an_evicted_copy_has_no_location_again() throws {
        let store = makeStore(cap: 15)
        try save(store, "a")
        clock.advance(minutes: 1)
        try save(store, "b")

        XCTAssertNil(store.location(sha256: sha("a"), name: "a"), "opening it finds nothing")
        XCTAssertNotNil(store.location(sha256: sha("b"), name: "b"))
    }
}
