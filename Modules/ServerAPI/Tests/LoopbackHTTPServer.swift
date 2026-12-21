// A loopback HTTP/1.1 server for the tests that need the real loading
// system (a URLProtocol stub does not move a streamed upload's byte
// counter): answers every request with a canned status/headers/body once
// the whole request has arrived, and records the bodies it received.

import Foundation
import Network

final class LoopbackHTTPServer: @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var body = Data()
        var headers: [String: String] = [:]
        /// When positive, the body is sent in chunks of this size with
        /// `chunkDelay` between them — a drip-feed the client observes
        /// while the response is still streaming.
        var chunkSize = 0
        var chunkDelay: TimeInterval = 0
    }

    private static let queue = DispatchQueue(label: "herald.loopback-http")

    private let listener: NWListener
    private let bodies: BodyRecorder

    /// The port it listens on (loopback only).
    let port: UInt16

    private init(listener: NWListener, port: UInt16, bodies: BodyRecorder) {
        self.listener = listener
        self.port = port
        self.bodies = bodies
    }

    /// Starts listening and waits (bounded) until connections are accepted.
    static func start(answer: Answer) async throws -> LoopbackHTTPServer {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let bodies = BodyRecorder()
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            receive(connection, answer: answer, bodies: bodies, buffer: Data())
        }
        listener.start(queue: queue)
        let deadline = Date().addingTimeInterval(5)
        while listener.state != .ready, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let port = listener.port?.rawValue else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        return LoopbackHTTPServer(listener: listener, port: port, bodies: bodies)
    }

    func stop() {
        listener.cancel()
    }

    /// The body bytes of every request, in arrival order.
    var requestBodies: [Data] {
        bodies.recorded
    }

    private static func receive(
        _ connection: NWConnection,
        answer: Answer,
        bodies: BodyRecorder,
        buffer: Data
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, error in
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if let body = completedBody(in: buffer) {
                bodies.record(body)
                respond(to: connection, answer: answer)
            } else if error == nil {
                receive(connection, answer: answer, bodies: bodies, buffer: buffer)
            } else {
                connection.cancel()
            }
        }
    }

    private static func respond(to connection: NWConnection, answer: Answer) {
        var head = "HTTP/1.1 \(answer.status) X\r\n"
        for (name, value) in answer.headers {
            head += "\(name): \(value)\r\n"
        }
        head += "Content-Length: \(answer.body.count)\r\nConnection: close\r\n\r\n"
        var parts = [Data(head.utf8)]
        if answer.chunkSize > 0 {
            var offset = 0
            while offset < answer.body.count {
                let end = min(offset + answer.chunkSize, answer.body.count)
                parts.append(answer.body.subdata(in: offset ..< end))
                offset = end
            }
        } else {
            parts.append(answer.body)
        }
        // The head goes out at once; body chunks (when drip-feeding) wait
        // `chunkDelay` between sends while the connection stays open.
        sendPart(0, parts: parts, answer: answer, connection: connection)
    }

    private static func sendPart(_ index: Int, parts: [Data], answer: Answer, connection: NWConnection) {
        guard index < parts.count else {
            connection.cancel()
            return
        }
        let delay: TimeInterval = index == 0 ? 0 : answer.chunkDelay
        // The closure crosses into `queue`, so it is `@Sendable` by
        // annotation: a bare `let` infers a plain function type that the CI
        // toolchain refuses to convert at the `asyncAfter` call.
        let deliver: @Sendable () -> Void = {
            connection.send(content: parts[index], completion: .contentProcessed { _ in
                sendPart(index + 1, parts: parts, answer: answer, connection: connection)
            })
        }
        if delay > 0 {
            queue.asyncAfter(deadline: .now() + delay, execute: deliver)
        } else {
            deliver()
        }
    }

    /// The request body, once the headers and the declared body have arrived.
    private static func completedBody(in request: Data) -> Data? {
        guard let headerEnd = request.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(data: request[request.startIndex ..< headerEnd.lowerBound], encoding: .utf8) ?? ""
        var length = 0
        for line in head.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "content-length" {
                length = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let bodyStart = headerEnd.upperBound
        let received = request.distance(from: bodyStart, to: request.endIndex)
        guard received >= length else { return nil }
        return Data(request[bodyStart ..< request.index(bodyStart, offsetBy: length)])
    }
}

/// Lock-guarded record of the bodies the server received.
private final class BodyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [Data] = []

    var recorded: [Data] {
        lock.withLock { bodies }
    }

    func record(_ body: Data) {
        lock.withLock { bodies.append(body) }
    }
}
