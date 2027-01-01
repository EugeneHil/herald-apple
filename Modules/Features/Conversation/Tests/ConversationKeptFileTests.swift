// Kept copies and the preview (post-v0.1 polish): the preview holds its
// copy for as long as it is shown — the store never evicts it — and lets
// go of it on dismiss; a copy the store evicted fails to open as not on
// this device, or is fetched again while the server still has it.

@testable import Conversation
import FileTransfer
import Foundation
import Messaging
import XCTest

/// The app root's receive seam over a real store: what LiveFileReceiving does.
private struct KeptReceiving: FileReceiving {
    let store: any ReceivedFileStoring

    func localCopy(of file: FileMeta) -> URL? {
        guard let kept = store.location(sha256: file.sha256, name: file.name) else { return nil }
        return held(kept)
    }

    func download(_ file: FileMeta) async throws -> URL {
        guard let kept = store.save(Data("fetched".utf8), name: file.name, sha256: file.sha256),
              let shown = held(kept)
        else {
            throw URLError(.cannotCreateFile)
        }
        return shown
    }

    func previewEnded(for url: URL) {
        store.release(url)
    }

    /// Takes the copy into use for as long as it is shown; nil when the
    /// store lost it in the instant before.
    private func held(_ kept: URL) -> URL? {
        store.retain(kept)
        guard FileManager.default.fileExists(atPath: kept.path) else {
            store.release(kept)
            return nil
        }
        return kept
    }
}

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

final class ConversationKeptFileTests: XCTestCase {
    private let sha = String(repeating: "ab", count: 32)
    private let clock = ManualClock(Date(timeIntervalSince1970: 1_700_000_000))
    private var directory = FileManager.default.temporaryDirectory
    private var fillers = 0

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kept-\(UUID().uuidString)", isDirectory: true)
        fillers = 0
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func file(_ name: String = "notes.txt", transport: String = "p2p") -> FileMeta {
        FileMeta(name: name, size: 7, sha256: sha, transport: transport, fileId: "ff01")
    }

    /// A view model whose receive seam is a real store with a tiny cap
    /// (two ten-byte copies fit; the third makes room).
    @MainActor
    private func makeViewModel() throws -> (viewModel: ConversationViewModel, store: ReceivedFileStore) {
        let store = ReceivedFileStore(directory: directory, maxBytes: 25, now: clock.now)
        let messages = try Fixtures.inMemoryStore()
        let viewModel = ConversationViewModel(
            localUser: "alice",
            peer: "bob",
            store: messages,
            messaging: MessagingService(
                localUser: "alice", store: messages, outbox: Outbox(), signaling: SignalingSendingFake()
            ),
            events: EventSource<MessagingEvent>().subscribe,
            transfers: EventSource<TransferEvent>().subscribe,
            sender: FileSendingFake(),
            receiving: KeptReceiving(store: store)
        )
        return (viewModel, store)
    }

    private func save(_ store: ReceivedFileStore, _ file: FileMeta) throws {
        _ = try XCTUnwrap(store.save(Data(repeating: 1, count: 5), name: file.name, sha256: file.sha256))
    }

    private func kept(_ store: ReceivedFileStore, _ file: FileMeta) -> Bool {
        store.location(sha256: file.sha256, name: file.name) != nil
    }

    /// Stores `count` more eight-byte copies, each newer than the last.
    private func overflow(_ store: ReceivedFileStore, count: Int = 4) {
        for _ in 0 ..< count {
            clock.advance(minutes: 1)
            fillers += 1
            // A digest in the shape the store builds paths from (64
            // lowercase hex characters), distinct per filler.
            store.save(Data(repeating: 1, count: 8), name: "filler-\(fillers)", sha256: String(format: "%064x", fillers))
        }
    }

    @MainActor
    func test_the_shown_copy_survives_an_overflowing_save() async throws {
        let (viewModel, store) = try makeViewModel()
        let notes = file()
        try save(store, notes)
        await viewModel.open(notes)

        overflow(store)

        XCTAssertTrue(kept(store, notes), "the copy in the preview is never evicted")

        // Dismissed, it is an ordinary candidate again.
        viewModel.dismissPreview()
        overflow(store, count: 2)

        XCTAssertFalse(kept(store, notes), "nothing holds the copy once the preview is gone")
    }

    @MainActor
    func test_opening_the_copy_shown_again_keeps_it_held() async throws {
        let (viewModel, store) = try makeViewModel()
        let notes = file()
        try save(store, notes)
        await viewModel.open(notes)

        await viewModel.open(notes)
        overflow(store)

        XCTAssertTrue(kept(store, notes), "the same copy, opened again, is still held")
    }

    @MainActor
    func test_an_evicted_copy_fails_to_open_as_not_on_this_device() async throws {
        let (viewModel, store) = try makeViewModel()
        let notes = file()
        try save(store, notes)
        overflow(store)
        XCTAssertFalse(kept(store, notes), "the premise: the store made room")

        await viewModel.open(notes)

        XCTAssertNil(viewModel.previewURL)
        XCTAssertEqual(viewModel.fileFailure?.fileId, notes.fileId)
        XCTAssertEqual(viewModel.fileFailure?.message, "This file is not on this device")
    }

    @MainActor
    func test_an_evicted_server_file_is_fetched_again() async throws {
        let (viewModel, store) = try makeViewModel()
        let report = file("report.pdf", transport: "server")
        try save(store, report)
        overflow(store)
        XCTAssertFalse(kept(store, report), "the premise: the store made room")

        await viewModel.open(report)

        XCTAssertEqual(viewModel.previewURL, store.location(sha256: report.sha256, name: report.name))
        XCTAssertNil(viewModel.fileFailure, "the server still has it: it is fetched again, no failure")
        XCTAssertTrue(kept(store, report), "and kept once more")
    }

    @MainActor
    func test_dismissing_the_preview_lets_the_copy_go() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        let keptCopy = URL(fileURLWithPath: "/tmp/kept-notes.txt")
        context.receiving.hasCopy(keptCopy, sha256: sha)
        await context.viewModel.open(file())

        context.viewModel.dismissPreview()

        XCTAssertEqual(context.receiving.released, [keptCopy], "the preview lets go of the copy it showed")
    }

    @MainActor
    func test_opening_another_file_lets_the_copy_shown_before_go() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        let first = URL(fileURLWithPath: "/tmp/kept-first.txt")
        let second = URL(fileURLWithPath: "/tmp/kept-second.txt")
        context.receiving.hasCopy(first, sha256: String(repeating: "aa", count: 32))
        context.receiving.hasCopy(second, sha256: String(repeating: "bb", count: 32))

        await context.viewModel.open(FileMeta(name: "first.txt", size: 1, sha256: String(repeating: "aa", count: 32), transport: "p2p", fileId: "f1"))
        await context.viewModel.open(FileMeta(name: "second.txt", size: 1, sha256: String(repeating: "bb", count: 32), transport: "p2p", fileId: "f2"))

        XCTAssertEqual(context.receiving.released, [first], "only the copy shown before is let go")
        XCTAssertEqual(context.viewModel.previewURL, second)
    }

    @MainActor
    func test_opening_the_copy_shown_again_releases_nothing() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        let keptCopy = URL(fileURLWithPath: "/tmp/kept-notes.txt")
        context.receiving.hasCopy(keptCopy, sha256: sha)

        await context.viewModel.open(file())
        await context.viewModel.open(file())

        XCTAssertEqual(context.receiving.released, [], "the copy is still the one shown")

        context.viewModel.dismissPreview()

        XCTAssertEqual(context.receiving.released, [keptCopy], "let go once, with the preview")
    }

    @MainActor
    func test_leaving_the_conversation_lets_the_shown_copy_go() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        let keptCopy = URL(fileURLWithPath: "/tmp/kept-notes.txt")
        context.receiving.hasCopy(keptCopy, sha256: sha)
        await context.viewModel.open(file())

        context.viewModel.stop()

        XCTAssertEqual(context.receiving.released, [keptCopy], "the preview is gone with the screen")
        XCTAssertNil(context.viewModel.previewURL)
    }
}
