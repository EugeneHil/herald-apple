// Received file tests (e2e item 7): where a file received on this device
// lives, and that a completed data-channel transfer is kept there instead
// of being discarded after its digest check.

import CoreBridge
@testable import FileTransfer
import Foundation
import ServerAPI
import XCTest

/// A coordinator over the fakes; the canned transport answers 200 to
/// everything, so nothing here touches the network.
private func makeKeptCoordinator(
    signaling: SignalingFake,
    recorder: RecorderFake,
    receivedFiles: any ReceivedFileStoring
) throws -> TransferCoordinator {
    let files = try FilesClient(
        baseURL: XCTUnwrap(URL(string: "https://server.example")),
        transport: FilesTransportFake { _ in
            FilesTransportFake.CannedReply(status: 200, body: Data(), headers: [:])
        },
        tokens: TokenFake(token: "tok-123")
    )
    return TransferCoordinator(
        signaling: signaling,
        recorder: recorder,
        server: ServerFileTransfer(files: files),
        receivedFiles: receivedFiles
    )
}

final class ReceivedFileStoreTests: XCTestCase {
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

    func test_saved_bytes_live_where_location_reports() throws {
        let store = ReceivedFileStore(directory: directory)
        let sha = sha256Hex(Data("report".utf8))
        XCTAssertNil(store.location(sha256: sha, name: "report.txt"), "nothing is kept yet")

        let saved = try XCTUnwrap(store.save(Data("report".utf8), name: "report.txt", sha256: sha))

        XCTAssertEqual(try Data(contentsOf: saved), Data("report".utf8))
        XCTAssertEqual(store.location(sha256: sha, name: "report.txt"), saved)
    }

    /// Plan test name: test_save_by_file_moves_the_bytes_into_the_store
    func test_save_by_file_moves_the_bytes_into_the_store() throws {
        let store = ReceivedFileStore(directory: directory)
        let sha = sha256Hex(Data("report".utf8))
        let fetched = FileManager.default.temporaryDirectory
            .appendingPathComponent("fetched-\(UUID().uuidString).bin")
        try Data("report".utf8).write(to: fetched)
        defer { try? FileManager.default.removeItem(at: fetched) }

        let saved = try XCTUnwrap(store.save(fileAt: fetched, name: "report.txt", sha256: sha))

        XCTAssertEqual(try Data(contentsOf: saved), Data("report".utf8))
        XCTAssertEqual(store.location(sha256: sha, name: "report.txt"), saved)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fetched.path),
            "the fetched file was moved into the store, never read back whole"
        )
    }

    /// Plan test name: test_save_by_file_evicts_like_any_other_save
    func test_save_by_file_evicts_like_any_other_save() throws {
        // A 5-byte cap: the moved file (4 bytes) next to the two 1-byte
        // copies overflows it, so the oldest copy makes room.
        let store = ReceivedFileStore(directory: directory, maxBytes: 5)
        let old = store.save(Data(repeating: 1, count: 1), name: "old.txt", sha256: "old")
        let newer = store.save(Data(repeating: 2, count: 1), name: "newer.txt", sha256: "newer")
        let fetched = FileManager.default.temporaryDirectory
            .appendingPathComponent("fetched-\(UUID().uuidString).bin")
        try Data("kept".utf8).write(to: fetched)
        defer { try? FileManager.default.removeItem(at: fetched) }

        let saved = try XCTUnwrap(store.save(fileAt: fetched, name: "kept.txt", sha256: sha256Hex(Data("kept".utf8))))

        XCTAssertFalse(FileManager.default.fileExists(atPath: old?.path ?? "/missing"), "the oldest copy is evicted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: newer?.path ?? "/missing"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path), "the copy just stored is never evicted")
    }

    func test_name_cannot_escape_the_store_directory() throws {
        let store = ReceivedFileStore(directory: directory)

        let saved = try XCTUnwrap(
            store.save(Data("x".utf8), name: "../../escape.txt", sha256: String(repeating: "ab", count: 32))
        )

        XCTAssertEqual(
            saved.deletingLastPathComponent().standardizedFileURL,
            directory.standardizedFileURL,
            "only the name's last path component is used"
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
    }

    func test_disabled_store_keeps_nothing() {
        let store = DisabledReceivedFileStore()

        XCTAssertNil(store.save(Data("x".utf8), name: "x.txt", sha256: String(repeating: "ab", count: 32)))
        XCTAssertNil(store.save(fileAt: URL(fileURLWithPath: "/nonexistent"), name: "x.txt", sha256: "ab"))
        XCTAssertNil(store.location(sha256: String(repeating: "ab", count: 32), name: "x.txt"))
    }
}

final class ReceivedFileCoordinatorTests: XCTestCase {
    func test_completed_data_channel_file_is_kept_on_this_device() async throws {
        let contents = randomBytes(1000)
        let url = try makeTempFile(name: "kept.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("received-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ReceivedFileStore(directory: directory)
        let sha = sha256Hex(contents)
        // The coordinator keeps the file under the name the sender's
        // manifest carries: the staged file's own name.
        let name = url.lastPathComponent
        let senderSignaling = SignalingFake()
        let receiverSignaling = SignalingFake()
        let sender = try makeKeptCoordinator(
            signaling: senderSignaling, recorder: RecorderFake(), receivedFiles: DisabledReceivedFileStore()
        )
        let receiver = try makeKeptCoordinator(
            signaling: receiverSignaling, recorder: RecorderFake(), receivedFiles: store
        )
        let callId = "call-1"

        // Offer, accept, then the chunk and ack frames travel the loopback.
        let channel = LoopbackChannel()
        await receiver.attach(channel: channel, for: callId)
        _ = try await sender.sendFile(fileURL: url, callId: callId, peer: "bob", channel: channel)
        let offer = try XCTUnwrap(senderSignaling.envelopesOfType(HRLTypes.fileOffer).first)
        await receiver.handle(.envelope(offer))
        let accept = try XCTUnwrap(receiverSignaling.envelopesOfType(HRLTypes.fileAccept).first)
        await sender.handle(.envelope(accept))
        let pump = Task {
            for await frame in channel.frames {
                if TransferFrames.parseAckFrame(frame) != nil {
                    await sender.handleInboundFrame(frame)
                } else {
                    await receiver.handleInboundFrame(frame)
                }
            }
        }
        defer { pump.cancel() }

        try await waitUntil(timeout: 10) { store.location(sha256: sha, name: name) != nil }

        let kept = try XCTUnwrap(store.location(sha256: sha, name: name))
        XCTAssertEqual(try Data(contentsOf: kept), contents, "the verified bytes are kept as received")
    }
}
