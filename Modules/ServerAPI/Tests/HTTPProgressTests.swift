// Transfer progress through the transport seam (post-v0.1 polish): the
// progress-capable path is additive — a transport that implements only
// `data(for:)` still conforms and reports nothing — and FilesClient hands its
// callers byte counts against the file's own size.

@testable import ServerAPI
import XCTest

/// One byte report: cumulative `transferred` bytes of `total`.
struct ByteReport: Equatable, Sendable {
    let transferred: Int64
    let total: Int64

    init(_ transferred: Int64, _ total: Int64) {
        self.transferred = transferred
        self.total = total
    }
}

/// Records every byte report a client made, from any thread.
final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ByteReport] = []

    /// The reporter handed to a client.
    var progress: HTTPProgress {
        { [self] transferred, total in
            lock.withLock { recorded.append(ByteReport(transferred, total)) }
        }
    }

    var reports: [ByteReport] {
        lock.withLock { recorded }
    }
}

/// A transport on the progress-capable path: reports the scripted byte
/// counts, then answers with a canned status/body/headers.
final class ProgressTransportFake: HTTPTransport, @unchecked Sendable {
    private let status: Int
    private let body: Data
    private let headers: [String: String]
    private let scripted: [ByteReport]

    init(
        status: Int,
        body: Data,
        headers: [String: String] = [:],
        reporting scripted: [ByteReport]
    ) {
        self.status = status
        self.body = body
        self.headers = headers
        self.scripted = scripted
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
}

final class HTTPProgressTests: XCTestCase {
    private let tokens = TokenStoreFake()
    private let baseURL = URL(string: "https://server.example")!

    func test_transport_without_progress_support_reports_nothing() async throws {
        // TransportFake implements only `data(for:)`: the plain exchange.
        let fake = TransportFake(status: 200, body: Data("bytes".utf8))
        let client = FilesClient(baseURL: baseURL, transport: fake, tokens: tokens)
        try await tokens.save("tok-123")
        let recorder = ProgressRecorder()

        let result = try await client.download(fileId: "f1e2d3", progress: recorder.progress)

        XCTAssertEqual(result.data, Data("bytes".utf8))
        XCTAssertTrue(recorder.reports.isEmpty, "a plain transport reports no progress")
        XCTAssertEqual(fake.requests.count, 1, "the exchange itself is unchanged")
    }

    func test_download_progress_flows_from_the_transport() async throws {
        let scripted = [ByteReport(0, 6), ByteReport(3, 6), ByteReport(6, 6)]
        let fake = ProgressTransportFake(
            status: 200,
            body: Data("bytes".utf8),
            headers: ["X-Herald-Sha256": "cafebabe"],
            reporting: scripted
        )
        let client = FilesClient(baseURL: baseURL, transport: fake, tokens: tokens)
        try await tokens.save("tok-123")
        let recorder = ProgressRecorder()

        let result = try await client.download(fileId: "f1e2d3", progress: recorder.progress)

        XCTAssertEqual(recorder.reports, scripted, "the transport's counts reach the caller as they are")
        XCTAssertEqual(result.data, Data("bytes".utf8))
        XCTAssertEqual(result.sha256, "cafebabe")
    }

    func test_upload_progress_counts_against_the_file_size() async throws {
        let fileURL = try makeTempFile(bytes: Data(repeating: 7, count: 1000))
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let reply = Data(#"{"fileId":"f1e2d3","sha256":"deadbeef","size":1000}"#.utf8)
        // Raw counts start without a known total and overshoot the body by
        // the request headers: the caller sees the file's bytes only.
        let fake = ProgressTransportFake(
            status: 201,
            body: reply,
            reporting: [ByteReport(0, 0), ByteReport(50, 1300), ByteReport(1300, 1300)]
        )
        let client = FilesClient(baseURL: baseURL, transport: fake, tokens: tokens)
        try await tokens.save("tok-123")
        let recorder = ProgressRecorder()

        let uploaded = try await client.upload(fileURL: fileURL, progress: recorder.progress)

        XCTAssertEqual(
            recorder.reports,
            [ByteReport(0, 1000), ByteReport(50, 1000), ByteReport(1000, 1000)],
            "every report is clamped to the file and counted against its size"
        )
        XCTAssertEqual(uploaded.fileId, "f1e2d3")
    }

    private func makeTempFile(bytes: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-progress-\(UUID().uuidString).bin")
        try bytes.write(to: url)
        return url
    }
}
