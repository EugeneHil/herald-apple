import Foundation

/// The peer's receipt snapshot for one of this device's OUTGOING messages
/// (mirrors the core's HRLReceiptState) — the Sent/Delivered/Read line
/// under an outgoing bubble. The incoming direction's progress is
/// `myReadSeq(conversation:)`.
public struct ReceiptState: Equatable, Sendable {
    public let delivered: Bool
    public let read: Bool
    /// When the peer's ack advanced the delivered/read watermark
    /// (ms since epoch) — the receipt time the UI lines carry (F6).
    /// nil when the watermark has no timestamp (a store row written by
    /// an older build, or the watermark does not cover the message).
    public let deliveredAtMs: Int64?
    public let readAtMs: Int64?

    public init(delivered: Bool, read: Bool, deliveredAtMs: Int64? = nil, readAtMs: Int64? = nil) {
        self.delivered = delivered
        self.read = read
        self.deliveredAtMs = deliveredAtMs
        self.readAtMs = readAtMs
    }
}
