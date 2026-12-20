// The pinned client on the file path (streaming downloads): the body
// lands on disk as it arrives — while the server is still streaming, a
// partial download file already holds bytes in the temp directory — and
// the returned URL holds the whole body, byte counts arrive from the
// session's own task counters, cancelling the caller cancels the
// exchange, and the never-log rule holds here as on the data paths. The
// session's delegate stays the only delegate, so the SPKI pinner is
// untouched exactly as on the data paths.

import Foundation
@testable import ServerAPI
import XCTest

final class PinnedHTTPClientFileTests: XCTestCase {
    private let logger = LoggingFake()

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
        let base = try XCTUnwrap(URL(string: "https://server.example/api/v1/files"))
        return URLRequest(url: base.appendingPathComponent("f1e2d3"))
    }

    /// Plan test name: test_download_lands_on_disk_while_it_streams
    func test_download_lands_on_disk_while_it_streams() async throws {
        let body = Data(repeating: 7, count: 300_000)
        // Three chunks a second apart: while the last chunk is still on
        // its way, the first is already on disk.
        let server = try await LoopbackHTTPServer.start(
            answer: LoopbackHTTPServer.Answer(body: body, chunkSize: 100_000, chunkDelay: 1.0)
        )
        defer { server.stop() }
        let address = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)/api/v1/files/f1e2d3"))
        let client = PinnedHTTPClient(session: URLSession(configuration: .ephemeral), logger: logger)

        // Only files this exchange creates count: stale partials of earlier
        // runs must not vouch for it.
        let before = Self.partialDownloadNames()
        let exchange = Task { try await client.file(for: URLRequest(url: address), progress: { _, _ in }) }
        let partial = await Self.largestPartialDownload(
            total: Int64(body.count),
            excluding: before,
            limit: 3.0
        )
        let (fileURL, response) = try await exchange.value
        defer { try? FileManager.default.removeItem(at: fileURL) }

        XCTAssertGreaterThan(partial, 0, "bytes reach the disk before the body finished")
        XCTAssertLessThan(partial, Int64(body.count), "the file grew while the response was still streaming")
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(try Data(contentsOf: fileURL), body, "the returned file holds the whole body")
    }

    /// Plan test name: test_file_exchange_reports_bytes_as_they_arrive
    func test_file_exchange_reports_bytes_as_they_arrive() async throws {
        let body = Data(repeating: 42, count: 30000)
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(
            body: body,
            headers: ["Content-Length": "30000"],
            chunkSize: 3000,
            chunkDelay: 0.02
        ))
        let recorder = ProgressRecorder()

        let (fileURL, response) = try await makeClient().file(
            for: downloadRequest(),
            progress: recorder.progress
        )
        defer { try? FileManager.default.removeItem(at: fileURL) }

        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(recorder.reports.last, ByteReport(30000, 30000), "the final count is exact")
        XCTAssertEqual(recorder.reports.first?.total, 30000, "the expected size is known from the first report")
        XCTAssertTrue(
            recorder.reports.contains { $0.transferred > 0 && $0.transferred < 30000 },
            "the counter moves while the body arrives: \(recorder.reports)"
        )
        XCTAssertTrue(isMonotonic(recorder.reports), "counts never move backward: \(recorder.reports)")
        XCTAssertEqual(try Data(contentsOf: fileURL), body)
    }

    func test_file_path_never_logs_the_token() async throws {
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(body: Data("ok".utf8)))
        var request = try downloadRequest()
        request.setValue("Bearer SECRET-TOKEN", forHTTPHeaderField: "Authorization")

        let (fileURL, _) = try await makeClient().file(for: request, progress: { _, _ in })
        defer { try? FileManager.default.removeItem(at: fileURL) }

        // The non-empty check proves the logging seam was exercised.
        XCTAssertFalse(logger.messages.isEmpty)
        XCTAssertTrue(
            logger.messages.allSatisfy { !$0.contains("SECRET-TOKEN") },
            "a log line leaked the token: \(logger.messages)"
        )
    }

    func test_cancelling_the_caller_cancels_the_file_exchange() async throws {
        ChunkedStubURLProtocol.set(ChunkedStubURLProtocol.Answer(hangs: true))
        let client = makeClient()
        let request = try downloadRequest()

        let exchange = Task { try await client.file(for: request, progress: { _, _ in }) }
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

    // MARK: - Fixtures

    /// The loading system's partial download files (`CFNetworkDownload_*`
    /// in the process temp directory) right now.
    private static func partialDownloadNames() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        return Set(names.filter { $0.hasPrefix("CFNetworkDownload") })
    }

    /// Polls the loading system's partial download files for the largest
    /// size seen while the exchange is still running — evidence that bytes
    /// land on disk before the response is complete, which a whole-body
    /// buffer cannot do. Only files created after `excluding` are watched.
    private static func largestPartialDownload(
        total: Int64,
        excluding: Set<String>,
        limit: TimeInterval
    ) async -> Int64 {
        let files = FileManager.default
        let deadline = Date().addingTimeInterval(limit)
        var largest: Int64 = 0
        while Date() < deadline {
            for name in partialDownloadNames().subtracting(excluding) {
                let attributes = try? files.attributesOfItem(atPath: NSTemporaryDirectory() + name)
                largest = max(largest, (attributes?[.size] as? NSNumber)?.int64Value ?? 0)
            }
            if largest > 0, largest < total {
                return largest
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return largest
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
