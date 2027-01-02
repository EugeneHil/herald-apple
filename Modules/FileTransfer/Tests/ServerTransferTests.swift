// Server transport tests (Plan 4 Task 11): streaming upload with digest
// verification, download with the X-Herald-Sha256 check over the staged
// file (bytes never sit in memory as one Data; nothing is left behind on
// a mismatch or a cancellation), and the cap rejection that must happen
// before a single byte hits the network.

@testable import FileTransfer
import Foundation
import ServerAPI
import XCTest

/// Answers with a canned status/body/headers and records every request,
/// including the bytes read back from a streamed (httpBodyStream) body.
final class FilesTransportFake: HTTPTransport, @unchecked Sendable {
    struct Call {
        let request: URLRequest
        let body: Data
    }

    /// One canned HTTP answer.
    struct CannedReply: Sendable {
        let status: Int
        let body: Data
        let headers: [String: String]
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private let answer: @Sendable (URLRequest) -> CannedReply

    init(answer: @escaping @Sendable (URLRequest) -> CannedReply) {
        self.answer = answer
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let body = Self.readStreamedBody(request)
        lock.withLock {
            recorded.append(Call(request: request, body: body))
        }
        let reply = answer(request)
        guard let http = HTTPURLResponse(
            url: request.url ?? URL(fileURLWithPath: "/nonexistent"),
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: reply.headers
        ) else {
            throw APIError.malformedResponse
        }
        return (reply.body, http)
    }

    /// The file path: the canned body lands on disk in 16 KiB chunks with
    /// a report per chunk — the way the real download task streams — and
    /// the file's URL is handed to the caller.
    func file(
        for request: URLRequest,
        progress: @escaping HTTPProgress
    ) async throws -> (fileURL: URL, response: URLResponse) {
        let body = Self.readStreamedBody(request)
        lock.withLock {
            recorded.append(Call(request: request, body: body))
        }
        let reply = answer(request)
        guard let http = HTTPURLResponse(
            url: request.url ?? URL(fileURLWithPath: "/nonexistent"),
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: reply.headers
        ) else {
            throw APIError.malformedResponse
        }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-transfer-fake-\(UUID().uuidString).bin")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }
        let chunkSize = 16 * 1024
        var offset = 0
        while offset < reply.body.count {
            let end = min(offset + chunkSize, reply.body.count)
            try handle.write(contentsOf: reply.body.subdata(in: offset ..< end))
            offset = end
            progress(Int64(offset), Int64(reply.body.count))
        }
        return (temp, http)
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    /// URLSession delivers httpBodyStream in production; the fake drains it
    /// so the tests can assert exactly which bytes went on the wire.
    private static func readStreamedBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody {
            return data
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var all = Data()
        let bufferSize = 16 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: bufferSize)
            if read <= 0 {
                break
            }
            all.append(buffer, count: read)
        }
        return all
    }
}

final class ServerTransferTests: XCTestCase {
    private func makeFilesClient(
        _ transport: any HTTPTransport,
        token: String = "tok-123"
    ) throws -> FilesClient {
        let tokens = TokenFake(token: token)
        return try FilesClient(
            baseURL: XCTUnwrap(URL(string: "https://server.example")),
            transport: transport,
            tokens: tokens
        )
    }

    /// Plan test name: test_upload_streams_and_verifies_digest
    func test_upload_streams_and_verifies_digest() async throws {
        let contents = randomBytes(5000)
        let url = try makeTempFile(name: "upload.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let digest = sha256Hex(contents)
        let replyTemplate =
            #"{"fileId":"abc123456789012345678901234567890","sha256":"%@","size":%lld}"#

        let transport = FilesTransportFake { _ in
            FilesTransportFake.CannedReply(
                status: 201,
                body: Data(String(format: replyTemplate, digest, Int64(contents.count)).utf8),
                headers: [:]
            )
        }
        let transfer = try ServerFileTransfer(files: makeFilesClient(transport))

        let reply = try await transfer.upload(fileURL: url)
        XCTAssertEqual(reply.fileId, "abc123456789012345678901234567890")
        XCTAssertEqual(reply.sha256, digest)
        XCTAssertEqual(reply.size, 5000)

        let call = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(call.request.httpMethod, "PUT")
        XCTAssertEqual(call.request.url?.path, "/api/v1/files")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-123")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Content-Length"), "5000")
        // The bytes went on the wire streamed from disk, not buffered whole.
        XCTAssertEqual(call.body, contents)

        // A server digest that does not match what we sent is an error.
        let lying = FilesTransportFake { _ in
            FilesTransportFake.CannedReply(
                status: 201,
                body: Data(String(format: replyTemplate, "deadbeef", Int64(contents.count)).utf8),
                headers: [:]
            )
        }
        let lyingTransfer = try ServerFileTransfer(files: makeFilesClient(lying))
        do {
            _ = try await lyingTransfer.upload(fileURL: url)
            XCTFail("expected digestMismatch")
        } catch let error as TransferError {
            XCTAssertEqual(error, .digestMismatch(expected: digest, actual: "deadbeef"))
        }
    }

    /// Plan test name: test_download_verifies_digest
    func test_download_verifies_digest() async throws {
        let contents = randomBytes(3000)
        let digest = sha256Hex(contents)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-transfer-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("download.bin")

        let transport = FilesTransportFake { _ in
            FilesTransportFake.CannedReply(
                status: 200,
                body: contents,
                headers: ["X-Herald-Sha256": digest, "Content-Type": "application/octet-stream"]
            )
        }
        let transfer = try ServerFileTransfer(files: makeFilesClient(transport))

        try await transfer.download(fileId: "abc123456789012345678901234567890", destination: destination)

        let call = try XCTUnwrap(transport.calls.first)
        XCTAssertEqual(call.request.httpMethod, "GET")
        XCTAssertEqual(call.request.url?.path, "/api/v1/files/abc123456789012345678901234567890")
        XCTAssertEqual(call.request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-123")

        let saved = try Data(contentsOf: destination)
        XCTAssertEqual(saved, contents)
        // The staging copy became the destination: nothing is left behind.
        XCTAssertEqual(
            (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [],
            ["download.bin"]
        )
    }

    /// Plan test name: test_download_digest_mismatch_is_error
    func test_download_digest_mismatch_is_error() async throws {
        let contents = randomBytes(100)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-transfer-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("bad.bin")

        let transport = FilesTransportFake { _ in
            FilesTransportFake.CannedReply(
                status: 200,
                body: contents,
                headers: [
                    "X-Herald-Sha256":
                        "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
                ]
            )
        }
        let transfer = try ServerFileTransfer(files: makeFilesClient(transport))

        do {
            try await transfer.download(
                fileId: "abc123456789012345678901234567890",
                destination: destination
            )
            XCTFail("expected digestMismatch")
        } catch let error as TransferError {
            XCTAssertEqual(
                error,
                .digestMismatch(
                    expected: "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
                    actual: sha256Hex(contents)
                )
            )
        }
        // Nothing is written when the digest check fails — the destination
        // is not touched and the staged bytes are gone.
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(
            (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty ?? false,
            "no staging copy is left behind"
        )
    }

    /// Plan test name: test_download_without_digest_header_is_error
    func test_download_without_digest_header_is_error() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-transfer-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("unverified.bin")

        let transport = FilesTransportFake { _ in
            FilesTransportFake.CannedReply(status: 200, body: Data("bytes".utf8), headers: [:])
        }
        let transfer = try ServerFileTransfer(files: makeFilesClient(transport))

        do {
            try await transfer.download(
                fileId: "abc123456789012345678901234567890",
                destination: destination
            )
            XCTFail("expected digestMissing")
        } catch let error as TransferError {
            XCTAssertEqual(error, .digestMissing)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(
            (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty ?? false
        )
    }

    /// Plan test name: test_cancelling_a_download_leaves_nothing_behind
    func test_cancelling_a_download_leaves_nothing_behind() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-transfer-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("cancelled.bin")

        let hung = HangingDownloadTransport()
        let transfer = try ServerFileTransfer(
            files: makeFilesClient(hung, token: "tok-123")
        )

        let download = Task { try await transfer.download(
            fileId: "abc123456789012345678901234567890",
            destination: destination
        ) }
        try await waitUntil { hung.hasStarted }
        download.cancel()

        do {
            _ = try await download.value
            XCTFail("expected the cancelled download to throw")
        } catch is CancellationError {
            // The caller's cancellation rides through.
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertTrue(
            (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty ?? false,
            "no staging copy is left behind"
        )
    }

    /// Plan test name: test_file_over_cap_rejected_before_network
    func test_file_over_cap_rejected_before_network() async throws {
        // A sparse file one byte over the 100 MB cap: no payload write, but
        // the size attribute reports the full length.
        let url = try makeSparseTempFile(name: "huge.bin", size: FileLimits.maxUploadBytes + 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let transport = FilesTransportFake { _ in FilesTransportFake.CannedReply(status: 200, body: Data(), headers: [:]) }
        let transfer = try ServerFileTransfer(files: makeFilesClient(transport))

        do {
            _ = try await transfer.upload(fileURL: url)
            XCTFail("expected tooLarge")
        } catch let error as TransferError {
            XCTAssertEqual(error, .tooLarge(bytes: FileLimits.maxUploadBytes + 1, cap: FileLimits.maxUploadBytes))
        }
        XCTAssertTrue(transport.calls.isEmpty, "an over-cap file must never reach the network")
    }
}

/// A transport whose download never completes: it parks until the caller's
/// task is cancelled, then rides the cancellation out — a server that goes
/// quiet mid-body.
final class HangingDownloadTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var reached = false

    var hasStarted: Bool {
        lock.withLock { reached }
    }

    func data(for _: URLRequest) async throws -> (Data, URLResponse) {
        throw APIError.malformedResponse
    }

    func file(
        for _: URLRequest,
        progress _: @escaping HTTPProgress
    ) async throws -> (fileURL: URL, response: URLResponse) {
        lock.withLock { reached = true }
        while !Task.isCancelled {
            // Throws CancellationError the moment the task is cancelled.
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CancellationError()
    }
}
