// The real pinned client on the progress-capable path (post-v0.1 polish):
// byte counts arrive from the session's own task counters while the body
// moves, cancelling the caller cancels the exchange, the streamed upload
// body still goes on the wire whole, and the never-log rule holds here as on
// the plain path. The stub protocol never reaches TLS; the exchange runs a
// plain data task on the caller's own session, so the SPKI pinner stays the
// session's delegate exactly as before.

import Foundation
@testable import ServerAPI
import XCTest

/// Answers with a canned status/headers/body: in spaced chunks (so the
/// session's byte counter moves more than once), or never (until stopped).
/// Drains a streamed request body the way a real transport would.
final class ChunkedStubURLProtocol: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var body = Data()
        var headers: [String: String] = [:]
        var chunkSize = 3000
        var chunkDelay: TimeInterval = 0
        /// Never answers; the exchange ends only when stopped.
        var hangs = false
    }

    private static let lock = NSLock()
    // Accessed only under `lock`; `nonisolated(unsafe)` silences the global
    // mutable state check that cannot see the guard.
    private nonisolated(unsafe) static var answer = Answer()
    private nonisolated(unsafe) static var started = 0
    private nonisolated(unsafe) static var stopped = 0
    private nonisolated(unsafe) static var uploaded = Data()

    static func set(_ answer: Answer) {
        lock.withLock {
            Self.answer = answer
            started = 0
            stopped = 0
            uploaded = Data()
        }
    }

    static var startedCount: Int {
        lock.withLock { started }
    }

    static var stopCount: Int {
        lock.withLock { stopped }
    }

    static var uploadedBody: Data {
        lock.withLock { uploaded }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let client else { return }
        let answer = Self.currentAnswer()
        Self.lock.withLock { Self.started += 1 }
        Self.record(body: Self.readStreamedBody(request))
        let responseURL = request.url ?? URL(fileURLWithPath: "/nonexistent")
        guard let response = HTTPURLResponse(
            url: responseURL,
            statusCode: answer.status,
            httpVersion: "HTTP/1.1",
            headerFields: answer.headers.isEmpty ? nil : answer.headers
        ) else { return }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard !answer.hangs else { return }
        var offset = 0
        while offset < answer.body.count {
            if offset > 0, answer.chunkDelay > 0 {
                Thread.sleep(forTimeInterval: answer.chunkDelay)
            }
            let end = min(offset + answer.chunkSize, answer.body.count)
            client.urlProtocol(self, didLoad: answer.body.subdata(in: offset ..< end))
            offset = end
        }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.lock.withLock { Self.stopped += 1 }
    }

    private static func currentAnswer() -> Answer {
        lock.withLock { answer }
    }

    private static func record(body: Data) {
        lock.withLock { uploaded = body }
    }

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

final class PinnedHTTPClientProgressTests: XCTestCase {
    private let logger = LoggingFake()
    private let filesAddress = "https://server.example/api/v1/files"

    override func setUp() {
        super.setUp()
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer())
    }

    private func makeClient() -> PinnedHTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkedStubURLProtocol.self]
        return PinnedHTTPClient(session: URLSession(configuration: configuration), logger: logger)
    }

    private func downloadRequest() throws -> URLRequest {
        let base = try filesURL()
        return URLRequest(url: base.appendingPathComponent("f1e2d3"))
    }

    private func filesURL() throws -> URL {
        try XCTUnwrap(URL(string: filesAddress))
    }

    func test_download_reports_bytes_as_the_body_arrives() async throws {
        let body = Data(repeating: 42, count: 30000)
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(
            body: body,
            headers: ["Content-Length": "30000"],
            chunkSize: 3000,
            chunkDelay: 0.02
        ))
        let recorder = ProgressRecorder()

        let request = try downloadRequest()
        let (data, response) = try await makeClient().data(for: request, progress: recorder.progress)

        XCTAssertEqual(data, body)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let reports = recorder.reports
        XCTAssertEqual(reports.last, ByteReport(30000, 30000), "the final count is exact")
        XCTAssertEqual(reports.first?.total, 30000, "the expected size is known from the first report")
        XCTAssertTrue(
            reports.contains { $0.transferred > 0 && $0.transferred < 30000 },
            "the counter moves while the body arrives: \(reports)"
        )
        XCTAssertTrue(isMonotonic(reports), "counts never move backward: \(reports)")
    }

    func test_download_without_a_declared_length_reports_no_total() async throws {
        // No Content-Length on the answer: the size stays unknown while the
        // bytes still arrive, so callers keep their bar indeterminate.
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(body: Data(repeating: 1, count: 9000)))
        let recorder = ProgressRecorder()

        let request = try downloadRequest()
        _ = try await makeClient().data(for: request, progress: recorder.progress)

        XCTAssertFalse(recorder.reports.isEmpty, "the received bytes are still counted")
        XCTAssertTrue(
            recorder.reports.allSatisfy { $0.total <= 0 },
            "no total is reported while the length is unknown: \(recorder.reports)"
        )
        XCTAssertEqual(recorder.reports.last?.transferred, 9000)
    }

    func test_progress_path_never_logs_the_token() async throws {
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(body: Data("ok".utf8)))
        var request = try downloadRequest()
        request.setValue("Bearer SECRET-TOKEN", forHTTPHeaderField: "Authorization")

        _ = try await makeClient().data(for: request, progress: { _, _ in })

        // The non-empty check proves the logging seam was exercised.
        XCTAssertFalse(logger.messages.isEmpty)
        XCTAssertTrue(
            logger.messages.allSatisfy { !$0.contains("SECRET-TOKEN") },
            "a log line leaked the token: \(logger.messages)"
        )
    }

    func test_upload_on_the_progress_path_streams_the_body_whole() async throws {
        let bytes = Data(repeating: 9, count: 5000)
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-progress-upload-\(UUID().uuidString).bin")
        try bytes.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let reply = Data(#"{"fileId":"f1e2d3","sha256":"deadbeef","size":5000}"#.utf8)
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(status: 201, body: reply))
        let base = try filesURL()
        var request = URLRequest(url: base)
        request.httpMethod = "PUT"
        request.setValue("5000", forHTTPHeaderField: "Content-Length")
        request.httpBodyStream = InputStream(url: fileURL)

        let (data, response) = try await makeClient().data(for: request, progress: { _, _ in })

        XCTAssertEqual(data, reply)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 201)
        XCTAssertEqual(ChunkedStubURLProtocol.uploadedBody, bytes, "the streamed body goes on the wire whole")
    }

    /// A URLProtocol stub reads the streamed body itself, so the upload's
    /// byte counter only moves on the real loading system.
    func test_upload_reports_bytes_as_the_body_is_sent() async throws {
        let bytes = Data(repeating: 5, count: 2_000_000)
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("herald-loopback-upload-\(UUID().uuidString).bin")
        try bytes.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let reply = Data(#"{"fileId":"f1e2d3"}"#.utf8)
        let server = try await LoopbackHTTPServer.start(
            answer: LoopbackHTTPServer.Answer(status: 201, body: reply)
        )
        defer { server.stop() }
        let client = PinnedHTTPClient(session: URLSession(configuration: .ephemeral), logger: logger)
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)/api/v1/files"))
        var request = URLRequest(url: address)
        request.httpMethod = "PUT"
        request.setValue("\(bytes.count)", forHTTPHeaderField: "Content-Length")
        request.httpBodyStream = InputStream(url: fileURL)
        let recorder = ProgressRecorder()

        let (data, _) = try await client.data(for: request, progress: recorder.progress)

        XCTAssertEqual(data, reply)
        XCTAssertEqual(server.requestBodies, [bytes], "the whole body reached the server")
        XCTAssertEqual(
            recorder.reports.last?.transferred,
            Int64(bytes.count),
            "the sent count is exact once the body is on the wire: \(recorder.reports)"
        )
        XCTAssertTrue(isMonotonic(recorder.reports), "counts never move backward: \(recorder.reports)")
        XCTAssertTrue(recorder.reports.allSatisfy { $0.transferred <= Int64(bytes.count) })
    }

    func test_cancelling_the_caller_cancels_the_exchange() async throws {
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(hangs: true))
        let client = makeClient()
        let request = try downloadRequest()

        let exchange = Task { try await client.data(for: request, progress: { _, _ in }) }
        let started = await waitUntil { ChunkedStubURLProtocol.startedCount == 1 }
        XCTAssertTrue(started, "the request reached the transport")
        exchange.cancel()

        do {
            _ = try await exchange.value
            XCTFail("expected the cancelled exchange to throw")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
        // The session stops the protocol on its own queue, which may answer
        // after the exchange has already returned to the caller.
        let stopped = await waitUntil { ChunkedStubURLProtocol.stopCount == 1 }
        XCTAssertTrue(stopped, "the session's task was cancelled")
    }

    private func isMonotonic(_ reports: [ByteReport]) -> Bool {
        zip(reports, reports.dropFirst()).allSatisfy { $0.transferred <= $1.transferred }
    }

    /// Polls until `condition` holds (bounded).
    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
