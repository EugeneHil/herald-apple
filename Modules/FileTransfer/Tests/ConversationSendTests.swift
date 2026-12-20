// Conversation send tests (e2e item 7): the conversation's "send a file"
// picks the transport — the call's data channel while a call with the peer
// has one open, the server otherwise — and a call's end releases its
// channel, failing offers the peer never accepted.

import CoreBridge
@testable import FileTransfer
import Foundation
import ServerAPI
import XCTest

final class ConversationSendTests: XCTestCase {
    private let callId = "call-1"
    private let peer = "alice"

    private func makeCoordinator(
        signaling: SignalingFake,
        recorder: RecorderFake,
        transport: FilesTransportFake
    ) throws -> TransferCoordinator {
        let files = try FilesClient(
            baseURL: XCTUnwrap(URL(string: "https://server.example")),
            transport: transport,
            tokens: TokenFake(token: "tok-123")
        )
        return TransferCoordinator(
            signaling: signaling,
            recorder: recorder,
            server: ServerFileTransfer(files: files)
        )
    }

    /// A server transport whose upload reply carries `fileId` and a digest
    /// matching `contents`.
    private func uploadReplyTransport(
        contents: Data,
        fileId: String = "srv0000000000000000000000000000000"
    ) -> FilesTransportFake {
        FilesTransportFake { _ in
            FilesTransportFake.CannedReply(
                status: 201,
                body: Data(
                    #"{"fileId":"\#(fileId)","sha256":"\#(sha256Hex(contents))","size":\#(contents.count)}"#.utf8
                ),
                headers: [:]
            )
        }
    }

    /// Plan test name: test_conversation_send_uses_the_server_without_a_call
    func test_conversation_send_uses_the_server_without_a_call() async throws {
        let contents = randomBytes(1000)
        let url = try makeTempFile(name: "notes.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = uploadReplyTransport(contents: contents)
        let signaling = SignalingFake()
        let recorder = RecorderFake()
        let coordinator = try makeCoordinator(signaling: signaling, recorder: recorder, transport: transport)

        let route = try await coordinator.send(fileURL: url, to: peer)

        XCTAssertEqual(route, .server)
        XCTAssertTrue(transport.calls.contains { $0.request.httpMethod == "PUT" }, "the bytes went over HTTP")
        let envelope = try XCTUnwrap(recorder.envelopes.first)
        let message = try HRLMsgSend.from(bodyJSON: envelope.bodyJSON)
        XCTAssertEqual(message.to, peer, "the upload is recorded as a message to the peer")
        XCTAssertEqual(try XCTUnwrap(message.file).transport, "server")
    }

    /// Plan test name: test_conversation_send_uses_the_data_channel_during_a_call
    func test_conversation_send_uses_the_data_channel_during_a_call() async throws {
        let contents = randomBytes(1000)
        let url = try makeTempFile(name: "photo.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = uploadReplyTransport(contents: contents)
        let signaling = SignalingFake()
        let coordinator = try makeCoordinator(
            signaling: signaling, recorder: RecorderFake(), transport: transport
        )
        await coordinator.bindPeer(callId: callId, peer: peer)
        await coordinator.attach(channel: LoopbackChannel(), for: callId)

        let route = try await coordinator.send(fileURL: url, to: peer)

        guard case let .peerToPeer(sentCallId, fileId) = route else {
            return XCTFail("a call with the peer is live, so the file is offered over its data channel")
        }
        XCTAssertEqual(sentCallId, callId)
        let offer = try XCTUnwrap(signaling.envelopesOfType(HRLTypes.fileOffer).first)
        XCTAssertEqual(try HRLFileOffer.from(bodyJSON: offer.bodyJSON).fileId, fileId)
        XCTAssertFalse(
            transport.calls.contains { $0.request.httpMethod == "PUT" },
            "nothing goes over HTTP while the data channel is open"
        )
    }

    /// Plan test name: test_conversation_send_falls_back_to_the_server_after_the_call
    func test_conversation_send_falls_back_to_the_server_after_the_call() async throws {
        let contents = randomBytes(1000)
        let url = try makeTempFile(name: "after-call.bin", contents: contents)
        defer { try? FileManager.default.removeItem(at: url) }
        let transport = uploadReplyTransport(contents: contents)
        let signaling = SignalingFake()
        let coordinator = try makeCoordinator(
            signaling: signaling, recorder: RecorderFake(), transport: transport
        )
        await coordinator.bindPeer(callId: callId, peer: peer)
        await coordinator.attach(channel: LoopbackChannel(), for: callId)
        await coordinator.endCall(callId: callId)

        let route = try await coordinator.send(fileURL: url, to: peer)

        XCTAssertEqual(route, .server, "the ended call's channel is gone")
        XCTAssertTrue(
            signaling.envelopesOfType(HRLTypes.fileOffer).isEmpty,
            "the file must not be offered over the dead channel"
        )
    }

    /// Plan test name: test_ending_a_call_fails_an_offer_the_peer_never_accepted
    func test_ending_a_call_fails_an_offer_the_peer_never_accepted() async throws {
        let url = try makeTempFile(name: "unaccepted.bin", contents: randomBytes(1000))
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = try makeCoordinator(
            signaling: SignalingFake(),
            recorder: RecorderFake(),
            transport: FilesTransportFake { _ in
                FilesTransportFake.CannedReply(status: 200, body: Data(), headers: [:])
            }
        )
        let eventBox = EventBox()
        let eventsTask = Task {
            let events = await coordinator.events
            for await event in events {
                eventBox.append(event)
            }
        }
        defer { eventsTask.cancel() }
        await coordinator.bindPeer(callId: callId, peer: peer)
        let fileId = try await coordinator.sendFile(
            fileURL: url, callId: callId, peer: peer, channel: LoopbackChannel()
        )

        await coordinator.endCall(callId: callId)

        let expectedCallId = callId
        let expectedFileId = fileId
        try await waitUntil {
            eventBox.events.contains { event in
                guard case let .failed(failedCallId, failedFileId, reason) = event else {
                    return false
                }
                return failedCallId == expectedCallId && failedFileId == expectedFileId
                    && reason == .channelClosed
            }
        }
    }
}
