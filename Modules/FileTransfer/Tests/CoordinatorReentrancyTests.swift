import CoreBridge
@testable import FileTransfer
import Foundation
import ServerAPI
import XCTest

final class TransferCoordinatorReentrancyTests: XCTestCase {
    private let callId = "call-1"
    private let peer = "alice"

    private func makeCoordinator(
        signaling: any TransferSignaling,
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

    func test_accept_received_before_offer_send_returns() async throws {
        let url = try makeTempFile(name: "early-accept.bin", contents: Data())
        defer { try? FileManager.default.removeItem(at: url) }
        let signaling = EarlyAcceptSignaling()
        let recorder = RecorderFake()
        let coordinator = try makeCoordinator(
            signaling: signaling,
            recorder: recorder,
            transport: FilesTransportFake { _ in
                FilesTransportFake.CannedReply(status: 200, body: Data(), headers: [:])
            }
        )
        await signaling.bind(coordinator)
        let fileId = try await coordinator.sendFile(
            fileURL: url, callId: callId, peer: peer, channel: LoopbackChannel()
        )

        try await waitUntil { recorder.envelopes.count == 1 }
        let message = try HRLMsgSend.from(bodyJSON: XCTUnwrap(recorder.envelopes.first).bodyJSON)
        XCTAssertEqual(message.file?.fileId, fileId)
    }

    func test_second_offer_rejected_while_first_offer_is_sending() async throws {
        let url = try makeTempFile(name: "overlap.bin", contents: Data())
        defer { try? FileManager.default.removeItem(at: url) }
        let signaling = OverlappingOfferSignaling(fileURL: url)
        let coordinator = try makeCoordinator(
            signaling: signaling,
            recorder: RecorderFake(),
            transport: FilesTransportFake { _ in
                FilesTransportFake.CannedReply(status: 200, body: Data(), headers: [:])
            }
        )
        await signaling.bind(coordinator)
        _ = try await coordinator.sendFile(
            fileURL: url, callId: callId, peer: peer, channel: LoopbackChannel()
        )

        let rejection = await signaling.rejection
        XCTAssertEqual(rejection, .transferAlreadyActive)
    }

    func test_failed_offer_releases_call_for_retry() async throws {
        let url = try makeTempFile(name: "retry.bin", contents: Data())
        defer { try? FileManager.default.removeItem(at: url) }
        let coordinator = try makeCoordinator(
            signaling: FailFirstOfferSignaling(),
            recorder: RecorderFake(),
            transport: FilesTransportFake { _ in
                FilesTransportFake.CannedReply(status: 200, body: Data(), headers: [:])
            }
        )
        let channel = LoopbackChannel()
        do {
            _ = try await coordinator.sendFile(fileURL: url, callId: callId, peer: peer, channel: channel)
            XCTFail("expected first offer to fail")
        } catch let error as TransferError {
            XCTAssertEqual(error, .channelClosed)
        }

        _ = try await coordinator.sendFile(fileURL: url, callId: callId, peer: peer, channel: channel)
    }
}

/// A fast peer answers an offer while the local signaling send is suspended.
private actor EarlyAcceptSignaling: TransferSignaling {
    private weak var coordinator: TransferCoordinator?

    func bind(_ coordinator: TransferCoordinator) {
        self.coordinator = coordinator
    }

    func send(_ offered: HRLEnvelope) async throws {
        guard offered.type == HRLTypes.fileOffer else { return }
        let offer = try HRLFileOffer.from(bodyJSON: offered.bodyJSON)
        let accept = HRLFileAccept(callId: offer.callId, fileId: offer.fileId)
        await coordinator?.handle(.envelope(envelope(HRLTypes.fileAccept, bodyJSON: accept.bodyJSON)))
    }
}

/// A second send enters the coordinator while the first offer is in flight.
private actor OverlappingOfferSignaling: TransferSignaling {
    private let fileURL: URL
    private weak var coordinator: TransferCoordinator?
    private var attempted = false
    private(set) var rejection: TransferError?

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func bind(_ coordinator: TransferCoordinator) {
        self.coordinator = coordinator
    }

    func send(_ offered: HRLEnvelope) async throws {
        guard offered.type == HRLTypes.fileOffer, !attempted, let coordinator else { return }
        attempted = true
        let offer = try HRLFileOffer.from(bodyJSON: offered.bodyJSON)
        do {
            _ = try await coordinator.sendFile(
                fileURL: fileURL, callId: offer.callId, peer: "alice", channel: LoopbackChannel()
            )
        } catch let error as TransferError {
            rejection = error
        }
    }
}

private actor FailFirstOfferSignaling: TransferSignaling {
    private var failed = false

    func send(_ offered: HRLEnvelope) async throws {
        guard offered.type == HRLTypes.fileOffer, !failed else { return }
        failed = true
        throw TransferError.channelClosed
    }
}
