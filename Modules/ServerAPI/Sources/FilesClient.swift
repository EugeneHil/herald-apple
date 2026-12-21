// FilesClient (Plan 4 Task 11): the two server file endpoints —
// PUT /api/v1/files (the reply is {"fileId","sha256","size"}; the server
// caps uploads at 100 MB / per-user quota / 30-day TTL) and
// GET /api/v1/files/{id} (the bytes plus the digest in X-Herald-Sha256).
// Both are Bearer-authenticated like every other ServerAPI client. Neither
// direction buffers the file in memory: uploads stream from disk (the
// body rides an InputStream) and downloads stream to disk (the session's
// download task hands over its temp file, which is moved to the
// destination). Each endpoint also has a progress-capable variant that
// reports the body's bytes while it moves.

import Foundation

/// Reports nothing: the reporter of the plain paths.
private let noProgress: HTTPProgress = { _, _ in }

/// The server's upload reply: the server-assigned 32-hex-char file id, the
/// digest it computed over the stored bytes and the stored size.
public struct FileUploadReply: Equatable, Sendable {
    public let fileId: String
    public let sha256: String
    public let size: Int64

    public init(fileId: String, sha256: String, size: Int64) {
        self.fileId = fileId
        self.sha256 = sha256
        self.size = size
    }
}

/// File upload and download over the pinned HTTP transport.
public struct FilesClient: Sendable {
    private let baseURL: URL
    private let transport: HTTPTransport
    private let tokens: TokenStoring

    public init(baseURL: URL, transport: HTTPTransport, tokens: TokenStoring) {
        self.baseURL = baseURL
        self.transport = transport
        self.tokens = tokens
    }

    /// PUTs the file's bytes, streamed from disk, and decodes the upload
    /// reply. The digest verification is the caller's (ServerFileTransfer)
    /// — the client only carries bytes and headers.
    public func upload(fileURL: URL) async throws -> FileUploadReply {
        try await upload(fileURL: fileURL, progress: noProgress)
    }

    /// As `upload(fileURL:)`, reporting the body's bytes while they are
    /// sent: `transferred` never exceeds the file and `total` is its size.
    public func upload(fileURL: URL, progress: @escaping HTTPProgress) async throws -> FileUploadReply {
        let token = try await token()
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard let number = attributes[.size] as? NSNumber, let stream = InputStream(url: fileURL) else {
            throw APIError.malformedResponse
        }
        let size = number.int64Value

        var request = URLRequest(url: baseURL.appendingPathComponent("api/v1/files"))
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // The upload handler answers 411 without a length (Plan 3 Task 8);
        // for a body stream the explicit length is what makes URLSession
        // send one instead of chunked transfer encoding.
        request.setValue("\(size)", forHTTPHeaderField: "Content-Length")
        request.httpBodyStream = stream

        // The transport's raw count includes the request headers and may
        // start before a total is known; the caller hears about the file only.
        let (data, response) = try await transport.data(for: request) { sent, _ in
            progress(min(sent, size), size)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.malformedResponse
        }
        guard http.statusCode == 201 else {
            throw APIError.server(http.statusCode)
        }
        struct UploadReply: Decodable {
            let fileId: String
            let sha256: String
            let size: Int64
        }
        guard let reply = try? JSONDecoder().decode(UploadReply.self, from: data) else {
            throw APIError.malformedResponse
        }
        return FileUploadReply(fileId: reply.fileId, sha256: reply.sha256, size: reply.size)
    }

    /// GETs the stored bytes straight to a file on disk; `sha256` is the
    /// server's X-Herald-Sha256 value (nil when the header is absent,
    /// which callers treat as an error). The transport's finished file is
    /// moved to `destination`, so the body never sits in memory as one
    /// Data and nothing is left behind.
    public func download(fileId: String, to destination: URL) async throws -> (sha256: String?, byteCount: Int64) {
        try await download(fileId: fileId, to: destination, progress: noProgress)
    }

    /// As `download(fileId:to:)`, reporting the body's bytes while they arrive.
    public func download(
        fileId: String,
        to destination: URL,
        progress: @escaping HTTPProgress
    ) async throws -> (sha256: String?, byteCount: Int64) {
        let token = try await token()
        var request = URLRequest(
            url: baseURL
                .appendingPathComponent("api/v1/files")
                .appendingPathComponent(fileId)
        )
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (fileURL, response) = try await transport.file(for: request, progress: progress)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        guard let http = response as? HTTPURLResponse else {
            throw APIError.malformedResponse
        }
        guard http.statusCode == 200 else {
            throw APIError.server(http.statusCode)
        }
        // Overwrite the way the buffered path's data.write(to:) did.
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: fileURL, to: destination)
        } catch {
            // The temp file may live on another volume: a rename cannot
            // cross, a copy can.
            try FileManager.default.copyItem(at: fileURL, to: destination)
        }
        let byteCount = (try? FileManager.default.attributesOfItem(atPath: destination.path))
            .flatMap { $0[.size] as? NSNumber }?.int64Value ?? 0
        return (http.value(forHTTPHeaderField: "X-Herald-Sha256"), byteCount)
    }

    private func token() async throws -> String {
        guard let token = try await tokens.load() else {
            throw APIError.notAuthenticated
        }
        return token
    }
}
