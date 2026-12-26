import CoreBridge
import Foundation
import GRDB

// The raw messages-table row; file metadata rides as base64 JSON in
// file_meta. Never logged. Internal: the store's history query maps it.

/// Raw row for the messages table; file metadata rides as base64 JSON in
/// file_meta. Never logged.
struct MessageRow {
    let message: StoredMessage

    init(row: Row) {
        let stored: String? = row["file_meta"]
        let fileMeta: FileMeta? = stored.flatMap { encoded -> FileMeta? in
            guard let data = Data(base64Encoded: encoded) else { return nil }
            return try? JSONDecoder().decode(FileMeta.self, from: data)
        }
        message = StoredMessage(
            id: row["id"] ?? "",
            conversation: row["conversation"] ?? "",
            from: row["sender"] ?? "",
            to: row["recipient"] ?? "",
            text: row["body_text"],
            file: fileMeta,
            seq: row["seq"] ?? 0,
            ts: row["ts"] ?? 0
        )
    }
}

// Module-internal: the store's gap logic reads the core record view.
extension StoredMessage {
    /// The core record view of this message (for gap decisions).
    var record: HRLMessageRecord {
        HRLMessageRecord(
            identifier: id,
            from: from,
            to: to,
            text: text ?? "",
            file: file.map {
                HRLFileMeta(
                    name: $0.name, size: $0.size, sha256: $0.sha256,
                    transport: $0.transport, fileId: $0.fileId
                )
            },
            seq: seq,
            ts: ts
        )
    }
}
