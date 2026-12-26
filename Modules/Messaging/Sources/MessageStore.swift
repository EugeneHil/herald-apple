// MessageStore (Plan 4 Task 6): the GRDB (SQLite, WAL) persistence for one
// device's messages and receipt watermarks. Appends are idempotent by
// message id (the first record wins — idempotent sends), history is
// seq-ordered, and receipts are two independent monotonic watermark sets
// (lower marks are ignored): the PEER's delivered/read progress on this
// device's outgoing messages (advanced by the peer's acks) and this
// device's own read progress on incoming messages (advanced by open()).
// Sharing one watermark between the directions marked the sender's own
// messages as read — the rehearsal's 5th finding. Gap detection is
// delegated to the core's ConversationHistory.hasGapAfter — the store
// never invents sync semantics of its own. Message bodies are never
// logged.

import CoreBridge
import Foundation
import GRDB

/// File metadata attached to a message (mirrors the wire's HRLFileMeta).
public struct FileMeta: Codable, Equatable, Sendable {
    public let name: String
    public let size: Int64
    public let sha256: String
    public let transport: String
    public let fileId: String

    public init(name: String, size: Int64, sha256: String, transport: String, fileId: String) {
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.transport = transport
        self.fileId = fileId
    }
}

public actor MessageStore {
    private let queue: DatabaseQueue

    private static let schema = """
    CREATE TABLE IF NOT EXISTS messages (
        id TEXT PRIMARY KEY NOT NULL,
        conversation TEXT NOT NULL,
        sender TEXT NOT NULL,
        recipient TEXT NOT NULL,
        body_text TEXT,
        file_meta TEXT,
        seq INTEGER NOT NULL,
        ts INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS messages_conversation_seq
        ON messages (conversation, seq);
    CREATE TABLE IF NOT EXISTS conversation_receipts (
        conversation TEXT PRIMARY KEY NOT NULL,
        peer_delivered_seq INTEGER NOT NULL DEFAULT 0,
        peer_delivered_ts INTEGER NOT NULL DEFAULT 0,
        peer_read_seq INTEGER NOT NULL DEFAULT 0,
        peer_read_ts INTEGER NOT NULL DEFAULT 0,
        my_read_seq INTEGER NOT NULL DEFAULT 0
    );
    """

    /// `path = nil` gives an anonymous in-memory database (tests); a path
    /// gives a WAL-backed file database the store can be reopened from.
    public init(path: String? = nil) throws {
        if let path {
            queue = try DatabaseQueue(path: path)
        } else {
            queue = try DatabaseQueue()
        }
        try queue.writeWithoutTransaction { db in
            if path != nil {
                try db.execute(sql: "PRAGMA journal_mode=WAL")
            }
            // Pre-split databases kept ONE read watermark per conversation
            // for both directions — the false-Read bug's data model. The
            // mixed values cannot be told apart from pollution, and
            // receipts are ephemeral (peer receipts re-derive from the
            // peer's next acks, my-read from the next open): stale tables
            // are dropped before the schema creates the split shape.
            if try db.tableExists("conversation_receipts") {
                let names = try Set(db.columns(in: "conversation_receipts").map(\.name))
                let expected: Set = [
                    "conversation", "peer_delivered_seq", "peer_delivered_ts",
                    "peer_read_seq", "peer_read_ts", "my_read_seq"
                ]
                if names != expected {
                    try db.execute(sql: "DROP TABLE conversation_receipts")
                }
            }
            for statement in Self.schema.split(separator: ";") {
                try db.execute(sql: String(statement))
            }
        }
    }

    /// Inserts `message`; false when a record with the same id already
    /// exists (idempotent) or the seq is not a positive server seq.
    /// Database failures also answer false — the write is simply retried
    /// by the caller's resend flow, never crash.
    public func append(_ message: StoredMessage) -> Bool {
        guard message.seq > 0 else { return false }
        let fileMetaJSON: String? = message.file.flatMap { meta in
            guard let data = try? JSONEncoder().encode(meta) else { return nil }
            return data.base64EncodedString()
        }
        do {
            return try queue.write { db in
                let exists = try Bool.fetchOne(
                    db,
                    sql: "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ?)",
                    arguments: [message.id]
                ) ?? false
                guard !exists else { return false }
                try db.execute(
                    sql: """
                    INSERT INTO messages
                        (id, conversation, sender, recipient, body_text, file_meta, seq, ts)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        message.id, message.conversation, message.from, message.to,
                        message.text, fileMetaJSON, message.seq, message.ts
                    ]
                )
                return true
            }
        } catch {
            return false
        }
    }

    /// The conversation's messages with seq > afterSeq, in seq order.
    public func history(conversation: String, afterSeq: Int64 = 0) -> [StoredMessage] {
        let rows: [MessageRow] = (try? queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                SELECT id, conversation, sender, recipient, body_text, file_meta, seq, ts
                FROM messages WHERE conversation = ? AND seq > ? ORDER BY seq
                """,
                arguments: [conversation, afterSeq]
            ).compactMap { MessageRow(row: $0) }
        }) ?? []
        return rows.map(\.message)
    }

    /// The highest seq seen in the conversation; 0 when empty.
    public func highestSeq(conversation: String) -> Int64 {
        let highest: Int64? = try? queue.read { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT MAX(seq) FROM messages WHERE conversation = ?",
                arguments: [conversation]
            )
        }
        return highest ?? 0
    }

    /// True when the conversation's records above 0 are not the contiguous
    /// run 1, 2, ... up to the highest seq — the core's gap decision.
    public func hasGap(conversation: String) -> Bool {
        withHistory(conversation: conversation) { $0.hasGapAfter(0) }
    }

    /// The highest seq such that 1 ... seq are all present — the afterSeq
    /// value of a msg.sync request. 0 when empty or broken at the start.
    public func highestContiguousSeq(conversation: String) -> Int64 {
        let seqs = seqs(conversation: conversation)
        var boundary: Int64 = 0
        for seq in seqs {
            guard seq == boundary + 1 else { break }
            boundary = seq
        }
        return boundary
    }

    /// Advances the PEER's delivered watermark (msg.ack-delivered from the
    /// peer: they received this device's outgoing messages); lower values
    /// are ignored. `atMs` is the receipt time the UI lines carry (F6);
    /// the default 0 keeps a call site that cannot know it — the line
    /// then falls back to the message time.
    public func markPeerDelivered(
        conversation: String, uptoSeq: Int64, atMs: Int64 = 0
    ) {
        markPeer(conversation: conversation, uptoSeq: uptoSeq, atMs: atMs, isRead: false)
    }

    /// Advances the PEER's read watermark (msg.ack-read: they read this
    /// device's outgoing messages), delivered along with it; lower values
    /// are ignored. Never touches this device's own read watermark.
    /// `atMs` is the receipt time the UI lines carry (F6).
    public func markPeerRead(
        conversation: String, uptoSeq: Int64, atMs: Int64 = 0
    ) {
        markPeer(conversation: conversation, uptoSeq: uptoSeq, atMs: atMs, isRead: true)
    }

    /// Advances this device's own read watermark for the conversation's
    /// INCOMING messages (the conversation was opened); lower values are
    /// ignored. Never touches the peer's receipt watermarks — the two
    /// progress marks are independent.
    public func markMyRead(conversation: String, uptoSeq: Int64) {
        _ = try? queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO conversation_receipts
                    (conversation, peer_delivered_seq, peer_read_seq, my_read_seq)
                VALUES (?, 0, 0, ?)
                ON CONFLICT(conversation) DO UPDATE SET
                    my_read_seq = MAX(my_read_seq, excluded.my_read_seq)
                """,
                arguments: [conversation, uptoSeq]
            )
        }
    }

    /// The peer's receipt snapshot for the OUTGOING stored message with
    /// `messageId`; nil when no such message exists.
    public func peerReceipt(messageId: String) -> ReceiptState? {
        struct Snapshot {
            let seq: Int64
            let deliveredSeq: Int64
            let deliveredTs: Int64
            let readSeq: Int64
            let readTs: Int64
        }
        // Typed closure pins the synchronous GRDB overload (the async one
        // would need `await` and has no place in an actor method).
        let fetch: (Database) throws -> Snapshot? = { db in
            try Row.fetchOne(
                db,
                sql: """
                SELECT m.seq AS seq,
                       COALESCE(c.peer_delivered_seq, 0) AS delivered_seq,
                       COALESCE(c.peer_delivered_ts, 0) AS delivered_ts,
                       COALESCE(c.peer_read_seq, 0) AS read_seq,
                       COALESCE(c.peer_read_ts, 0) AS read_ts
                FROM messages m
                LEFT JOIN conversation_receipts c ON c.conversation = m.conversation
                WHERE m.id = ?
                """,
                arguments: [messageId]
            ).map { row in
                Snapshot(
                    seq: row["seq"] ?? 0,
                    deliveredSeq: row["delivered_seq"] ?? 0,
                    deliveredTs: row["delivered_ts"] ?? 0,
                    readSeq: row["read_seq"] ?? 0,
                    readTs: row["read_ts"] ?? 0
                )
            }
        }
        let snapshot: Snapshot? = (try? queue.read(fetch)) ?? nil
        guard let snapshot else { return nil }
        // A watermark without a timestamp (0) is a row an older build
        // wrote: the flags stay, the receipt time stays unknown.
        return ReceiptState(
            delivered: snapshot.seq <= snapshot.deliveredSeq,
            read: snapshot.seq <= snapshot.readSeq,
            deliveredAtMs: snapshot.seq <= snapshot.deliveredSeq && snapshot.deliveredTs > 0
                ? snapshot.deliveredTs : nil,
            readAtMs: snapshot.seq <= snapshot.readSeq && snapshot.readTs > 0
                ? snapshot.readTs : nil
        )
    }

    /// This device's read watermark for the conversation's INCOMING
    /// messages: the unread badge counts incoming seqs above it. 0 when
    /// the conversation was never opened here.
    public func myReadSeq(conversation: String) -> Int64 {
        let highest: Int64? = try? queue.read { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT my_read_seq FROM conversation_receipts WHERE conversation = ?",
                arguments: [conversation]
            )
        }
        return highest ?? 0
    }

    /// Every conversation the store knows about, sorted.
    public func conversations() -> [String] {
        (try? queue.read { (db: Database) -> [String] in
            try String.fetchAll(
                db, sql: "SELECT DISTINCT conversation FROM messages ORDER BY conversation"
            )
        }) ?? []
    }

    // MARK: - Internals

    private func seqs(conversation: String) -> [Int64] {
        (try? queue.read { (db: Database) -> [Int64] in
            try Int64.fetchAll(
                db,
                sql: "SELECT seq FROM messages WHERE conversation = ? ORDER BY seq",
                arguments: [conversation]
            )
        }) ?? []
    }

    /// Loads the conversation into the core's ConversationHistory and asks
    /// it — gap semantics live in the core, not here.
    private func withHistory(
        conversation: String,
        _ body: (HRLConversationHistory) -> Bool
    ) -> Bool {
        let messages = history(conversation: conversation)
        let history = HRLConversationHistory()
        for message in messages {
            history.add(message.record)
        }
        return body(history)
    }

    private func markPeer(
        conversation: String, uptoSeq: Int64, atMs: Int64, isRead: Bool
    ) {
        _ = try? queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO conversation_receipts
                    (conversation, peer_delivered_seq, peer_delivered_ts,
                     peer_read_seq, peer_read_ts, my_read_seq)
                VALUES (?, ?, ?, ?, ?, 0)
                ON CONFLICT(conversation) DO UPDATE SET
                    peer_delivered_seq = MAX(peer_delivered_seq, excluded.peer_delivered_seq),
                    peer_delivered_ts = CASE
                        WHEN excluded.peer_delivered_seq > peer_delivered_seq
                        THEN excluded.peer_delivered_ts ELSE peer_delivered_ts END,
                    peer_read_seq = MAX(peer_read_seq, excluded.peer_read_seq),
                    peer_read_ts = CASE
                        WHEN excluded.peer_read_seq > peer_read_seq
                        THEN excluded.peer_read_ts ELSE peer_read_ts END
                """,
                arguments: [
                    conversation, uptoSeq, atMs,
                    isRead ? uptoSeq : 0, isRead ? atMs : 0
                ]
            )
        }
    }
}
