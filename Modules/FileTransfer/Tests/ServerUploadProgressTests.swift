// Server upload progress through the conversation seams (post-v0.1 polish):
// a send that goes via the server — on its own or as the fallback — reports
// the upload's bytes to its caller, under one id of its own for the whole
// upload; a data-channel send reports nothing here (its progress rides the
// transfer events). The message is recorded either way.

import FileTransfer
import Foundation
import ServerAPI
import XCTest

final class ServerUploadProgressTests: XCTestCase {
    private let callId = "call-1"
    private let peer = "alice"

    private func makeCoordinator(
        recording scripted: [SentBytes],
        contents: Data,
        status: Int = 201
    ) throws -> (coordinator: TransferCoordinator, recorder: RecorderFake) {
        let reply = status == 201
            ? Data(#"{"fileId":"srv0000000000000000000000000000000","sha256":"\#(sha256Hex(contents))","size":\#(contents.count)}"#.utf8)
            : Data()
        let files = try FilesClient(
            baseURL: XCTUnwrap(URL(string: "https://server.example")),
            transport: ProgressTransportFake(reporting: scripted, status: status, body: reply),
            tokens: TokenFake(token: "tok-123")
        )
        let recorder = RecorderFake()
        let coordinator = TransferCoordinator(
            signaling: SignalingFake(),
            recorder: recorder,
            server: ServerFileTransfer(files: files)
        )
        return (coordinator, recorder)
    }

    /// Plan test name: test_conversation_send_reports_the_server_uploads_bytes
    func test_conversation_send_reports_the_server_uploads_bytes() async throws {
        let contents = randomBytes(2000)
        let url = try makeTempFile(name: "notes.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let scripted = [SentBytes(0, 2000), SentBytes(700, 2000), SentBytes(2000, 2000)]
        let (coordinator, recorder) = try makeCoordinator(recording: scripted, contents: contents)
        let box = ProgressBox()

        let route = try await coordinator.send(fileURL: url, to: peer, progress: box.report)

        XCTAssertEqual(route, .server)
        XCTAssertEqual(box.items.map { SentBytes($0.bytesTransferred, $0.totalBytes) }, scripted)
        XCTAssertEqual(Set(box.items.map(\.fileId)).count, 1, "every report carries the upload's own id")
        XCTAssertNotEqual(box.items.first?.fileId, "", "the id is never empty")
        XCTAssertEqual(recorder.envelopes.count, 1, "the upload is still recorded as a message")
    }

    /// Plan test name: test_resend_via_server_reports_the_uploads_bytes
    func test_resend_via_server_reports_the_uploads_bytes() async throws {
        let contents = randomBytes(1000)
        let url = try makeTempFile(name: "resend.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let scripted = [SentBytes(0, 1000), SentBytes(1000, 1000)]
        let (coordinator, recorder) = try makeCoordinator(recording: scripted, contents: contents)
        let box = ProgressBox()

        try await coordinator.sendViaServer(fileURL: url, to: peer, progress: box.report)

        XCTAssertEqual(box.items.map(\.bytesTransferred), [0, 1000])
        XCTAssertEqual(recorder.envelopes.count, 1)
    }

    /// Plan test name: test_failed_server_upload_reports_then_throws
    func test_failed_server_upload_reports_then_throws() async throws {
        let contents = randomBytes(500)
        let url = try makeTempFile(name: "rejected.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let (coordinator, recorder) = try makeCoordinator(
            recording: [SentBytes(250, 500), SentBytes(500, 500)],
            contents: contents,
            status: 413
        )
        let box = ProgressBox()

        do {
            _ = try await coordinator.send(fileURL: url, to: peer, progress: box.report)
            XCTFail("expected server(413)")
        } catch let error as APIError {
            XCTAssertEqual(error, .server(413))
        }
        XCTAssertEqual(box.items.map(\.bytesTransferred), [250, 500], "the bytes moved before the server answered")
        XCTAssertTrue(recorder.envelopes.isEmpty, "a rejected upload records no message")
    }

    /// Plan test name: test_data_channel_send_reports_nothing_to_the_caller
    func test_data_channel_send_reports_nothing_to_the_caller() async throws {
        let contents = randomBytes(1000)
        let url = try makeTempFile(name: "photo.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let (coordinator, _) = try makeCoordinator(
            recording: [SentBytes(1000, 1000)],
            contents: contents
        )
        let box = ProgressBox()
        await coordinator.bindPeer(callId: callId, peer: peer)
        await coordinator.attach(channel: LoopbackChannel(), for: callId)

        let route = try await coordinator.send(fileURL: url, to: peer, progress: box.report)

        guard case .peerToPeer = route else {
            return XCTFail("a live call's data channel carries the file")
        }
        XCTAssertTrue(box.isEmpty, "a data-channel send's progress rides the transfer events, not the caller")
    }
}
