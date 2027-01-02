// ServerFileTransfer (Plan 4 Task 11): the server transport fallback.
// Upload streams the file from disk (digest computed in 64 KiB chunks, body
// handed to URLSession as an InputStream) and verifies the server's digest;
// download streams the body to a staging file next to the destination,
// verifies the X-Herald-Sha256 header over that file, and only then moves
// it onto the destination — the bytes never sit in memory as one Data and
// nothing is left behind unless the digest verified. Files over the
// server's 100 MB cap are rejected before any network call. Each direction
// also has a progress-capable variant that reports the body's bytes as
// they move. Nothing is logged except what FilesClient already logs
// (method/URL/status).

import CryptoKit
import Foundation
import ServerAPI

/// The server's upload caps (herald-server config.hpp defaults): 100 MB per
/// file, 1 GB per-user quota, 30-day TTL — enforced server-side; the
/// per-file cap is also checked client-side before any network call.
public enum FileLimits {
    public static let maxUploadBytes: Int64 = 100 * 1024 * 1024
}

/// Reports nothing: the reporter of the plain paths.
private let noProgress: HTTPProgress = { _, _ in }

/// Streaming upload/download against `PUT /api/v1/files` and
/// `GET /api/v1/files/{id}` with SHA-256 verification on both paths.
public struct ServerFileTransfer: Sendable {
    private let files: FilesClient
    private let maxFileBytes: Int64

    public init(files: FilesClient, maxFileBytes: Int64 = FileLimits.maxUploadBytes) {
        self.files = files
        self.maxFileBytes = maxFileBytes
    }

    /// Uploads the file and verifies the server's digest against the one
    /// computed while streaming the file from disk. Over-cap files are
    /// rejected before any network call.
    public func upload(fileURL: URL) async throws -> FileUploadReply {
        try await upload(fileURL: fileURL, progress: noProgress)
    }

    /// As `upload(fileURL:)`, reporting the body's bytes while they are sent.
    public func upload(fileURL: URL, progress: @escaping HTTPProgress) async throws -> FileUploadReply {
        let size = try Self.fileSize(fileURL)
        guard size <= maxFileBytes else {
            throw TransferError.tooLarge(bytes: size, cap: maxFileBytes)
        }
        let digest = try FileDigest.sha256Hex(fileURL: fileURL)
        let reply = try await files.upload(fileURL: fileURL, progress: progress)
        guard reply.sha256 == digest else {
            throw TransferError.digestMismatch(expected: digest, actual: reply.sha256)
        }
        return reply
    }

    /// Downloads `fileId` to `destination`, streaming the bytes to disk the
    /// whole way: a staging file next to the destination receives the body,
    /// the X-Herald-Sha256 header is verified over that file, and only then
    /// is it moved onto the destination — the destination is not touched
    /// unless the bytes are verified, and nothing is left behind on any
    /// failure. A response without the header is unverifiable and therefore
    /// an error. Returns the verified header digest, so the caller can
    /// check the file is the one its message declared.
    @discardableResult
    public func download(fileId: String, destination: URL) async throws -> String {
        try await download(fileId: fileId, destination: destination, progress: { _ in })
    }

    /// As `download(fileId:destination:)`, reporting the received bytes
    /// under `fileId` as they arrive; returns the verified header digest.
    @discardableResult
    public func download(
        fileId: String,
        destination: URL,
        progress: @escaping TransferProgressReport
    ) async throws -> String {
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent("herald-staging-\(UUID().uuidString)", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        let (header, _) = try await files.download(fileId: fileId, to: staging) { transferred, total in
            progress(TransferProgress(fileId: fileId, bytesTransferred: transferred, totalBytes: total))
        }
        guard let expected = header else {
            throw TransferError.digestMissing
        }
        let actual = try FileDigest.sha256Hex(fileURL: staging)
        guard actual == expected else {
            throw TransferError.digestMismatch(expected: expected, actual: actual)
        }
        // Overwrite the way the buffered path's data.write(to:) did; the
        // move inside the destination's directory is an atomic rename.
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: staging, to: destination)
        return expected
    }

    private static func fileSize(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = attributes[.size] as? NSNumber else {
            throw TransferError.unreadable
        }
        return number.int64Value
    }
}

/// Streaming SHA-256 (module-internal): the upload path digests the file in
/// 64 KiB chunks from disk, the download path the staged file.
enum FileDigest {
    static func sha256Hex(fileURL: URL) throws -> String {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw TransferError.unreadable
        }
        defer { try? handle.close() }
        do {
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            return Self.hex(hasher.finalize())
        } catch {
            throw TransferError.unreadable
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
