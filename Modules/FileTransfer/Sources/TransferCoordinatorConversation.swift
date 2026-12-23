// TransferCoordinator conversation sends (extension): the conversation's
// "send a file" picks the transport — over the call's data channel while a
// call with the peer has one open (spec 4.2), via the server otherwise —
// and a call's end releases its channel so a later send never picks a dead
// one. The progress-capable variants report a server upload's bytes to
// their caller; a data-channel send's progress rides the transfer events.
// Split into an extension so each file stays inside the lint budgets.

import Foundation

extension TransferCoordinator: FileSending {
    public func send(fileURL: URL, to peer: String) async throws -> FileSendRoute {
        try await send(fileURL: fileURL, to: peer, progress: { _ in })
    }

    public func sendViaServer(fileURL: URL, to peer: String) async throws {
        try await sendViaServer(fileURL: fileURL, to: peer, progress: { _ in })
    }

    public func send(
        fileURL: URL,
        to peer: String,
        progress: @escaping TransferProgressReport
    ) async throws -> FileSendRoute {
        let liveCall = peers.first { $0.value == peer && channels[$0.key] != nil }?.key
        if let callId = liveCall, let channel = channels[callId] {
            let fileId = try await sendFile(fileURL: fileURL, callId: callId, peer: peer, channel: channel)
            return .peerToPeer(callId: callId, fileId: fileId)
        }
        try await sendViaServer(
            fileURL: fileURL, callId: Self.conversationScope(peer: peer), peer: peer, progress: progress
        )
        return .server
    }

    public func sendViaServer(
        fileURL: URL,
        to peer: String,
        progress: @escaping TransferProgressReport
    ) async throws {
        try await sendViaServer(
            fileURL: fileURL, callId: Self.conversationScope(peer: peer), peer: peer, progress: progress
        )
    }

    /// The call with `callId` ended and its data channel is gone. Offers
    /// the peer never accepted fail here (the UI offers "Send via server");
    /// a sender already on the wire fails on its own when the channel
    /// closes.
    public func endCall(callId: String) {
        channels.removeValue(forKey: callId)
        peers.removeValue(forKey: callId)
        terminalIncoming = terminalIncoming.filter { $0.value != callId }
        for (fileId, entry) in outgoing where entry.callId == callId && entry.sender == nil {
            failOutgoing(fileId: fileId, callId: callId, reason: .channelClosed)
        }
    }

    /// The bookkeeping key of a server upload outside a call: one upload
    /// per conversation at a time, as one per call.
    static func conversationScope(peer: String) -> String {
        "conversation:\(peer)"
    }
}
