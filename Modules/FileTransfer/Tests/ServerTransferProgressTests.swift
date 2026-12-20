// Server transfer progress (post-v0.1 polish): the server upload and the
// server download report the body's bytes while they move — the same
// TransferProgress the data-channel path streams — and keep verifying their
// digests exactly as before.

import FileTransfer
import Foundation
import ServerAPI
import XCTest

/// One raw byte report of a transport: cumulative `transferred` of `total`.
struct SentBytes: Equatable {
    let transferred: Int64
    let total: Int64

    init(_ transferred: Int64, _ total: Int64) {
        self.transferred = transferred
        self.total = total
    }
}

/// A transport on the progress-capable path: reports the scripted byte
/// counts, then answers with a canned status/body/headers.
final class ProgressTransportFake: HTTPTransport, @unchecked Sendable {
    private let scripted: [SentBytes]
    private let status: Int
    private let body: Data
    private let headers: [String: String]

    init(reporting scripted: [SentBytes], status: Int, body: Data, headers: [String: String] = [:]) {
        self.scripted = scripted
        self.status = status
        self.body = body
        self.headers = headers
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await data(for: request, progress: { _, _ in })
    }

    func data(for request: URLRequest, progress: @escaping HTTPProgress) async throws -> (Data, URLResponse) {
        for report in scripted {
            progress(report.transferred, report.total)
        }
        let responseURL = request.url ?? URL(fileURLWithPath: "/nonexistent")
        guard let http = HTTPURLResponse(
            url: responseURL,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers.isEmpty ? nil : headers
        ) else {
            throw APIError.malformedResponse
        }
        return (body, http)
    }

    /// The file path: the same scripted counts, then the canned body as a
    /// file on disk.
    func file(
        for request: URLRequest,
        progress: @escaping HTTPProgress
    ) async throws -> (fileURL: URL, response: URLResponse) {
        let (data, response) = try await data(for: request, progress: progress)
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-progress-fake-\(UUID().uuidString).bin")
        try data.write(to: temp)
        return (temp, response)
    }
}

/// Collects the progress values handed to a reporter, from any thread.
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [TransferProgress] = []

    func append(_ progress: TransferProgress) {
        lock.withLock { collected.append(progress) }
    }

    var items: [TransferProgress] {
        lock.withLock { collected }
    }

    var isEmpty: Bool {
        lock.withLock { collected.isEmpty }
    }

    /// The reporter handed to a seam.
    var report: @Sendable (TransferProgress) -> Void {
        { [self] in append($0) }
    }
}

/// An upload reply for `contents` (the digest is the caller's choice: a
/// server that saw the same bytes, or one that lies).
private func uploadReply(_ contents: Data, digest: String) -> Data {
    Data(#"{"fileId":"srv0000000000000000000000000000000","sha256":"\#(digest)","size":\#(contents.count)}"#.utf8)
}

final class ServerTransferProgressTests: XCTestCase {
    private let fileId = "abc123456789012345678901234567890"

    private func makeServer(_ transport: HTTPTransport) throws -> ServerFileTransfer {
        let baseURL = try XCTUnwrap(URL(string: "https://server.example"))
        return ServerFileTransfer(files: FilesClient(
            baseURL: baseURL,
            transport: transport,
            tokens: TokenFake(token: "tok-123")
        ))
    }

    private func tempDestination() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("filetransfer-\(UUID().uuidString).bin")
    }

    /// Plan test name: test_server_upload_reports_its_bytes_and_verifies_digest
    func test_server_upload_reports_its_bytes_and_verifies_digest() async throws {
        let contents = randomBytes(4000)
        let digest = sha256Hex(contents)
        let url = try makeTempFile(name: "upload.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let scripted = [SentBytes(0, 4000), SentBytes(1000, 4000), SentBytes(4000, 4000)]
        let server = try makeServer(
            ProgressTransportFake(reporting: scripted, status: 201, body: uploadReply(contents, digest: digest))
        )
        let box = ProgressBox()

        let reply = try await server.upload(fileURL: url) { transferred, total in
            box.append(TransferProgress(fileId: "upload", bytesTransferred: transferred, totalBytes: total))
        }

        XCTAssertEqual(reply.sha256, digest, "the server's digest still has to match")
        XCTAssertEqual(
            box.items.map { SentBytes($0.bytesTransferred, $0.totalBytes) },
            scripted,
            "the upload's bytes reach the caller as they are reported"
        )
    }

    /// Plan test name: test_lying_upload_digest_is_still_an_error
    func test_lying_upload_digest_is_still_an_error() async throws {
        let contents = randomBytes(4000)
        let url = try makeTempFile(name: "lying.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let server = try makeServer(
            ProgressTransportFake(
                reporting: [SentBytes(4000, 4000)],
                status: 201,
                body: uploadReply(contents, digest: "deadbeef")
            )
        )
        let box = ProgressBox()

        do {
            _ = try await server.upload(fileURL: url) { _, _ in box.countReport() }
            XCTFail("expected digestMismatch")
        } catch let error as TransferError {
            XCTAssertEqual(error, .digestMismatch(expected: sha256Hex(contents), actual: "deadbeef"))
        }
    }

    /// Plan test name: test_over_cap_upload_is_rejected_before_any_report
    func test_over_cap_upload_is_rejected_before_any_report() async throws {
        let url = try makeSparseTempFile(name: "huge.bin", size: FileLimits.maxUploadBytes + 1)
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = ProgressTransportFake(
            reporting: [SentBytes(1, 1)],
            status: 201,
            body: Data("{\"fileId\":\"x\"}".utf8)
        )
        let box = ProgressBox()

        do {
            _ = try await makeServer(transport).upload(fileURL: url) { _, _ in box.countReport() }
            XCTFail("expected tooLarge")
        } catch let error as TransferError {
            XCTAssertEqual(error, .tooLarge(bytes: FileLimits.maxUploadBytes + 1, cap: FileLimits.maxUploadBytes))
        }
        XCTAssertTrue(box.isEmpty, "an over-cap file never starts moving")
    }

    /// Plan test name: test_server_download_reports_its_bytes_and_verifies_digest
    func test_server_download_reports_its_bytes_and_verifies_digest() async throws {
        let contents = randomBytes(3000)
        let destination = tempDestination()
        defer { try? FileManager.default.removeItem(at: destination) }
        let scripted = [SentBytes(0, 3000), SentBytes(1500, 3000), SentBytes(3000, 3000)]
        let server = try makeServer(ProgressTransportFake(
            reporting: scripted,
            status: 200,
            body: contents,
            headers: ["X-Herald-Sha256": sha256Hex(contents)]
        ))
        let box = ProgressBox()

        try await server.download(fileId: fileId, destination: destination, progress: box.report)

        XCTAssertEqual(
            box.items,
            scripted.map { TransferProgress(fileId: fileId, bytesTransferred: $0.transferred, totalBytes: $0.total) },
            "the download reports under the file's own id"
        )
        XCTAssertEqual(try Data(contentsOf: destination), contents)
    }

    /// Plan test name: test_failed_download_reports_then_writes_nothing
    func test_failed_download_reports_then_writes_nothing() async throws {
        let contents = randomBytes(3000)
        let destination = tempDestination()
        let server = try makeServer(ProgressTransportFake(
            reporting: [SentBytes(1500, 3000)],
            status: 200,
            body: contents,
            headers: ["X-Herald-Sha256": String(repeating: "ff", count: 32)]
        ))
        let box = ProgressBox()

        do {
            try await server.download(fileId: fileId, destination: destination, progress: box.report)
            XCTFail("expected digestMismatch")
        } catch let error as TransferError {
            XCTAssertEqual(
                error,
                .digestMismatch(expected: String(repeating: "ff", count: 32), actual: sha256Hex(contents))
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), "nothing is written")
        XCTAssertEqual(box.items.count, 1, "the bytes moved before the digest check failed")
    }
}

private extension ProgressBox {
    /// Counts a raw byte report without keeping its value.
    func countReport() {
        append(TransferProgress(fileId: "", bytesTransferred: 0, totalBytes: 0))
    }
}
