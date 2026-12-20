// Shared fixtures and fakes for the Conversation test target (Plan 4
// Task 12): the recording signaling fake (offline-aware), an in-memory
// store, message fixtures and fresh streams. The real MessagingService
// drives sends and open-reads; TransferEvents ride the injected stream
// (composition fan-out from TransferCoordinator.events, LNK-39).

@testable import Conversation
import CoreBridge
import FileTransfer
import Foundation
import Messaging
import XCTest

/// Records every envelope handed to the signaling seam and models the
/// connection state: sends while offline throw, like the real client.
final class SignalingSendingFake: SignalingSending, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [HRLEnvelope] = []
    private var online = true

    func send(_ envelope: HRLEnvelope) async throws {
        let up: Bool = lock.withLock {
            online
        }
        guard up else {
            throw URLError(.notConnectedToInternet)
        }
        lock.withLock {
            recorded.append(envelope)
        }
    }

    var envelopes: [HRLEnvelope] {
        lock.withLock {
            recorded
        }
    }

    var types: [String] {
        lock.withLock {
            recorded.map(\.type)
        }
    }
}

enum Fixtures {
    static func inMemoryStore() throws -> MessageStore {
        try MessageStore(path: nil)
    }

    static func message(
        id: String,
        conversation: String,
        from: String,
        to: String,
        seq: Int64,
        text: String? = "hello",
        file: FileMeta? = nil,
        ts: Int64 = 1000
    ) -> StoredMessage {
        StoredMessage(
            id: id,
            conversation: conversation,
            from: from,
            to: to,
            text: text,
            file: file,
            seq: seq,
            ts: ts
        )
    }

    static func fileMeta(name: String = "notes.txt", transport: String = "p2p") -> FileMeta {
        FileMeta(
            name: name,
            size: 2048,
            sha256: String(repeating: "ab", count: 32),
            transport: transport,
            fileId: "ff01"
        )
    }
}

/// One conversation scenario: the view model over a real MessagingService,
/// plus the handles the tests assert against.
/// A controllable event source: every subscribe() hands out a FRESH stream
/// (mirroring the composition's multiplexer branches — the stop/start
/// regression this pins), and yields reach the latest subscriber, queued
/// until the first subscribe arrives.
final class EventSource<Event: Sendable>: @unchecked Sendable {
    /// A class box around the (struct) continuation: the retirement handler
    /// needs identity to only retire its own stream.
    private final class Box: @unchecked Sendable {
        let continuation: AsyncStream<Event>.Continuation
        init(_ continuation: AsyncStream<Event>.Continuation) {
            self.continuation = continuation
        }
    }

    private let lock = NSLock()
    private var box: Box?
    private var pending: [Event] = []

    func subscribe() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        let holder = Box(continuation)
        // A cancelled consumer finishes the stream: retire the handle so
        // later yields queue up for the next subscriber instead of falling
        // into the finished one.
        continuation.onTermination = { [weak self] _ in
            self?.retire(holder)
        }
        lock.withLock {
            box = holder
            for event in pending {
                continuation.yield(event)
            }
            pending = []
        }
        return stream
    }

    func yield(_ event: Event) {
        lock.withLock {
            if let box {
                box.continuation.yield(event)
            } else {
                pending.append(event)
            }
        }
    }

    /// Finishes the current stream (the next subscribe() starts a new one).
    func finish() {
        lock.withLock {
            box?.continuation.finish()
            box = nil
        }
    }

    private func retire(_ retired: Box) {
        lock.withLock {
            if box === retired {
                box = nil
            }
        }
    }
}

/// The conversation's file-send seam: records every send and answers with
/// the route (or the error) the test picked. The progress-capable sends
/// report `uploadProgress` first and, while `parksUploads`, hold their
/// answer until `releaseUploads()` so a test can watch the bubble move.
final class FileSendingFake: FileSending, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedSends: [(url: URL, peer: String)] = []
    private var recordedServerSends: [(url: URL, peer: String)] = []
    /// What each send read from the staged file at send time (the view
    /// model may discard the copy right after).
    private var recordedBytes: [Data] = []
    /// The reporter of the progress-capable send in flight.
    private var uploadReporter: TransferProgressReport?
    private let uploadGate = AsyncStream<Void>.makeStream()

    /// What `send` answers while `error` is nil.
    var route: FileSendRoute = .server
    /// Thrown by `send` when set.
    var error: Error?
    /// Thrown by `sendViaServer` when set.
    var serverError: Error?
    /// Reported by the progress-capable sends before they answer.
    var uploadProgress: [TransferProgress] = []
    /// While true, the progress-capable sends park until `releaseUploads()`.
    var parksUploads = false

    func send(fileURL: URL, to peer: String) async throws -> FileSendRoute {
        let bytes = (try? Data(contentsOf: fileURL)) ?? Data()
        lock.withLock {
            recordedSends.append((fileURL, peer))
            recordedBytes.append(bytes)
        }
        if let error {
            throw error
        }
        return route
    }

    func sendViaServer(fileURL: URL, to peer: String) async throws {
        let bytes = (try? Data(contentsOf: fileURL)) ?? Data()
        lock.withLock {
            recordedServerSends.append((fileURL, peer))
            recordedBytes.append(bytes)
        }
        if let serverError {
            throw serverError
        }
    }

    func send(
        fileURL: URL,
        to peer: String,
        progress: @escaping TransferProgressReport
    ) async throws -> FileSendRoute {
        await holdUploads(progress)
        return try await send(fileURL: fileURL, to: peer)
    }

    func sendViaServer(
        fileURL: URL,
        to peer: String,
        progress: @escaping TransferProgressReport
    ) async throws {
        await holdUploads(progress)
        try await sendViaServer(fileURL: fileURL, to: peer)
    }

    /// Hands one more report to the send in flight ("the bytes moved").
    func reportUpload(_ progress: TransferProgress) {
        lock.withLock { uploadReporter }?(progress)
    }

    /// Lets a parked send answer.
    func releaseUploads() {
        uploadGate.continuation.yield(())
    }

    private func holdUploads(_ progress: @escaping TransferProgressReport) async {
        lock.withLock { uploadReporter = progress }
        for report in uploadProgress {
            progress(report)
        }
        if parksUploads {
            for await _ in uploadGate.stream {
                break
            }
        }
        lock.withLock { uploadReporter = nil }
    }

    var sends: [(url: URL, peer: String)] {
        lock.withLock { recordedSends }
    }

    var serverSends: [(url: URL, peer: String)] {
        lock.withLock { recordedServerSends }
    }

    /// The bytes of every send, in call order.
    var sentBytes: [Data] {
        lock.withLock { recordedBytes }
    }
}

/// The conversation's file-receive seam: answers with the local copies the
/// test registered, records downloads, can park them until released, and
/// records the copies the preview let go.
/// The progress-capable download reports `downloadProgress` first.
final class FileReceivingFake: FileReceiving, @unchecked Sendable {
    private let lock = NSLock()
    private var copies: [String: URL] = [:]
    private var recorded: [FileMeta] = []
    private var letGo: [URL] = []
    private let gate = AsyncStream<Void>.makeStream()
    /// The reporter of the progress-capable download in flight.
    private var downloadReporter: TransferProgressReport?

    /// Thrown by `download` when set.
    var error: Error?
    /// While true, every download parks until `releaseDownloads()`.
    var parksDownloads = false
    /// Reported by the progress-capable download before it parks and answers.
    var downloadProgress: [TransferProgress] = []

    /// Registers the copy this "device" already has for `sha256`.
    func hasCopy(_ url: URL, sha256: String) {
        lock.withLock { copies[sha256] = url }
    }

    func localCopy(of file: FileMeta) -> URL? {
        lock.withLock { copies[file.sha256] }
    }

    func download(_ file: FileMeta) async throws -> URL {
        lock.withLock { recorded.append(file) }
        if parksDownloads {
            for await _ in gate.stream {
                break
            }
        }
        if let error {
            throw error
        }
        return URL(fileURLWithPath: "/tmp/fetched-\(file.fileId)")
    }

    func download(_ file: FileMeta, progress: @escaping TransferProgressReport) async throws -> URL {
        lock.withLock { downloadReporter = progress }
        defer { lock.withLock { downloadReporter = nil } }
        for report in downloadProgress {
            progress(report)
        }
        return try await download(file)
    }

    /// Hands one more report to the download in flight ("the bytes arrived").
    func reportDownload(_ progress: TransferProgress) {
        lock.withLock { downloadReporter }?(progress)
    }

    /// Lets every parked download finish.
    func releaseDownloads() {
        gate.continuation.yield(())
    }

    func previewEnded(for url: URL) {
        lock.withLock { letGo.append(url) }
    }

    var downloads: [FileMeta] {
        lock.withLock { recorded }
    }

    /// The copies the preview let go, in order.
    var released: [URL] {
        lock.withLock { letGo }
    }
}

struct Context {
    let viewModel: ConversationViewModel
    let outbox: Outbox
    let signaling: SignalingSendingFake
    let events: EventSource<MessagingEvent>
    let transfers: EventSource<TransferEvent>
    let files: FileSendingFake
    let receiving: FileReceivingFake
}

enum Scenario {
    @MainActor
    static func context(
        store: MessageStore,
        localUser: String = "alice",
        peer: String = "bob",
        time: MessageTimeFormatter = Fixtures.fixedTime
    ) -> Context {
        let outbox = Outbox()
        let signaling = SignalingSendingFake()
        let messaging = MessagingService(
            localUser: localUser, store: store, outbox: outbox, signaling: signaling
        )
        let events = EventSource<MessagingEvent>()
        let transfers = EventSource<TransferEvent>()
        let files = FileSendingFake()
        let receiving = FileReceivingFake()
        let viewModel = ConversationViewModel(
            localUser: localUser,
            peer: peer,
            store: store,
            messaging: messaging,
            events: events.subscribe,
            transfers: transfers.subscribe,
            sender: files,
            receiving: receiving,
            time: time
        )
        return Context(
            viewModel: viewModel,
            outbox: outbox,
            signaling: signaling,
            events: events,
            transfers: transfers,
            files: files,
            receiving: receiving
        )
    }
}

/// Polls until `condition` holds (bounded); the pumped streams drain within
/// ticks because AsyncStream buffers. MainActor-isolated: view model state
/// the conditions read is MainActor-confined.
@MainActor
func waitFor(
    timeoutSeconds: Double = 2,
    _ condition: @autoclosure () async -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return await condition()
}
