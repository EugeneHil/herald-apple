// LiveFileReceiving tests (e2e item 7, kept-file eviction): the root's
// receive seam holds the copy it hands out for as long as the preview
// shows it — the store never evicts it — and lets it go when the preview
// ends; a copy lost in the instant it is taken is not handed out.

import CryptoKit
import FileTransfer
import Foundation
@testable import HeraldiOS
import Messaging
import ServerAPI
import XCTest

/// Answers every request with the same 200 reply, its body handed over as
/// a file on disk the way the real download path streams; nothing here
/// reaches a network.
private struct CannedTransport: HTTPTransport {
    let body: Data

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url ?? URL(fileURLWithPath: "https://server.example")
        guard let reply = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["X-Herald-Sha256": digest(body)]
        ) else {
            throw URLError(.badServerResponse)
        }
        return (body, reply)
    }

    func file(
        for request: URLRequest,
        progress _: @escaping HTTPProgress
    ) async throws -> (fileURL: URL, response: URLResponse) {
        let (data, response) = try await data(for: request)
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-canned-\(UUID().uuidString).bin")
        try data.write(to: temp)
        return (temp, response)
    }
}

/// A token store that always holds the same token.
private struct FixedToken: TokenStoring {
    func save(_: String) async throws {}

    func load() async throws -> String? {
        "tok"
    }

    func clear() async throws {}
}

/// A store that loses a copy the moment it is taken — an eviction landing
/// in that instant.
private final class LosingStore: ReceivedFileStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var letGo: [URL] = []
    let url: URL

    init(url: URL) {
        self.url = url
    }

    func save(_: Data, name _: String, sha256 _: String) -> URL? {
        nil
    }

    func save(fileAt _: URL, name _: String, sha256 _: String) -> URL? {
        nil
    }

    func location(sha256 _: String, name _: String) -> URL? {
        FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func retain(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    func release(_ url: URL) {
        lock.withLock { letGo.append(url) }
    }

    var released: [URL] {
        lock.withLock { letGo }
    }
}

private func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

final class LiveFileReceivingTests: XCTestCase {
    private let contents = Data("notes".utf8)
    private var directory = FileManager.default.temporaryDirectory

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-receiving-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private var file: FileMeta {
        FileMeta(name: "notes.txt", size: 5, sha256: digest(contents), transport: "p2p", fileId: "ff01")
    }

    /// The root's receive seam over a store whose cap is one copy.
    private func makeReceiving(store: any ReceivedFileStoring) throws -> LiveFileReceiving {
        try LiveFileReceiving(
            store: store,
            server: ServerFileTransfer(
                files: FilesClient(
                    baseURL: XCTUnwrap(URL(string: "https://server.example")),
                    transport: CannedTransport(body: contents),
                    tokens: FixedToken()
                )
            )
        )
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Saves enough to put the store three times over its cap: only a held
    /// copy survives that.
    private func overflow(_ store: ReceivedFileStore, name: String) {
        store.save(Data(repeating: 1, count: 10), name: name, sha256: digest(Data(name.utf8)))
    }

    private func assertHeldUntilThePreviewEnds(
        shown: URL,
        by receiving: LiveFileReceiving,
        store: ReceivedFileStore,
        file: FileMeta
    ) {
        XCTAssertEqual(shown, store.location(sha256: file.sha256, name: file.name))
        overflow(store, name: "filler")
        XCTAssertTrue(exists(shown), "the copy in the preview is never evicted")

        receiving.previewEnded(for: shown)
        overflow(store, name: "another")
        XCTAssertFalse(exists(shown), "let go, it is evicted like any other copy")
    }

    func test_a_kept_copy_is_held_until_the_preview_ends() throws {
        let store = ReceivedFileStore(directory: directory, maxBytes: 5)
        let receiving = try makeReceiving(store: store)
        _ = try XCTUnwrap(store.save(contents, name: file.name, sha256: file.sha256))

        let shown = try XCTUnwrap(receiving.localCopy(of: file))

        assertHeldUntilThePreviewEnds(shown: shown, by: receiving, store: store, file: file)
    }

    func test_a_fetched_server_file_is_held_until_the_preview_ends() async throws {
        let store = ReceivedFileStore(directory: directory, maxBytes: 5)
        let receiving = try makeReceiving(store: store)

        let shown = try await receiving.download(file)

        assertHeldUntilThePreviewEnds(shown: shown, by: receiving, store: store, file: file)
    }

    /// F1 red→green: the fetched bytes used to be kept under the message's
    /// own sha256 even when the digest the server's header verified differs
    /// — the file was not what the sender declared and must be refused.
    func test_a_download_whose_message_digest_differs_from_the_verified_bytes_is_refused() async throws {
        let store = ReceivedFileStore(directory: directory)
        let receiving = try makeReceiving(store: store)
        let wrong = String(repeating: "cd", count: 32)
        let declared = FileMeta(name: "notes.txt", size: 5, sha256: wrong, transport: "server", fileId: "ff01")

        do {
            _ = try await receiving.download(declared)
            XCTFail("a digest the bytes do not verify must be refused")
        } catch {
            // Expected: the declared digest does not match the verified bytes.
        }
        XCTAssertNil(store.location(sha256: wrong, name: "notes.txt"), "nothing was kept")
    }

    func test_a_copy_lost_as_it_is_taken_is_not_handed_out() throws {
        let kept = directory.appendingPathComponent("kept-notes.txt")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try contents.write(to: kept)
        let store = LosingStore(url: kept)
        let receiving = try makeReceiving(store: store)

        XCTAssertNil(receiving.localCopy(of: file), "nothing is handed out")
        XCTAssertEqual(store.released, [kept], "and nothing is left held")
    }
}
