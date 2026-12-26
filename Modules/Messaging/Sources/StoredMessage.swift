import Foundation

/// One persisted chat message. `conversation` is the server-agreed
/// ConversationKey; `seq` is the server-assigned sequence number.
public struct StoredMessage: Equatable, Sendable {
    public let id: String
    public let conversation: String
    public let from: String
    public let to: String
    public let text: String?
    public let file: FileMeta?
    public let seq: Int64
    public let ts: Int64

    public init(
        id: String,
        conversation: String,
        from: String,
        to: String,
        text: String?,
        file: FileMeta?,
        seq: Int64,
        ts: Int64
    ) {
        self.id = id
        self.conversation = conversation
        self.from = from
        self.to = to
        self.text = text
        self.file = file
        self.seq = seq
        self.ts = ts
    }
}
