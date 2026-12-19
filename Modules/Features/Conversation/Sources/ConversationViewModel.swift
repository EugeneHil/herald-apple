// ConversationViewModel (Plan 4 Task 12): the conversation state — ordered
// messages with receipt lines, sends through the MessagingService outbox,
// opening marks read, file bubble transport labels and transfer progress,
// the offline banner, and file sends from the pick until the message
// lands (e2e item 7).

import FileTransfer
import Foundation
import Messaging

/// One receipt line under an outgoing bubble ("Sent/Delivered/Read HH:MM");
/// the view maps it onto DesignSystem's ReceiptLabel (state + timestamp).
public struct ConversationReceipt: Equatable {
    public let delivered: Bool
    public let read: Bool
    /// The "HH:mm" time under the line (the message's own timestamp).
    public let timestamp: String
    /// The composed line, for tests and accessibility.
    public let label: String

    public init(delivered: Bool, read: Bool, timestamp: String, label: String) {
        self.delivered = delivered
        self.read = read
        self.timestamp = timestamp
        self.label = label
    }
}

/// One conversation row: a text bubble or a file bubble.
public struct ConversationRow: Equatable, Identifiable {
    public let id: String
    public let text: String?
    public let file: FileMeta?
    public let outgoing: Bool
    public let timestamp: String
    public let receipt: ConversationReceipt?

    /// "peer-to-peer" / "via server" for file rows (spec 4.7); nil for text.
    public var transportLabel: String? {
        guard let file else { return nil }
        return file.transport == "p2p" ? "peer-to-peer" : "via server"
    }

    public init(
        id: String,
        text: String?,
        file: FileMeta?,
        outgoing: Bool,
        timestamp: String,
        receipt: ConversationReceipt?
    ) {
        self.id = id
        self.text = text
        self.file = file
        self.outgoing = outgoing
        self.timestamp = timestamp
        self.receipt = receipt
    }
}

@MainActor
@Observable
public final class ConversationViewModel {
    public private(set) var rows: [ConversationRow] = []
    public private(set) var online = true
    public var draft = ""

    public var showOfflineBanner: Bool {
        !online
    }

    private let localUser: String
    private let peer: String
    private let conversation: String
    private let store: MessageStore
    private let messaging: MessagingService
    private let makeEvents: @Sendable () -> AsyncStream<MessagingEvent>
    private let makeTransfers: @Sendable () -> AsyncStream<TransferEvent>
    private let fileProgress: FileBubbleProgress
    private let sender: any FileSending
    private var eventsTask: Task<Void, Never>?
    private var transfersTask: Task<Void, Never>?

    /// Files picked in this conversation whose message has not landed in
    /// the history yet.
    public private(set) var outgoing: [OutgoingFile] = []

    public init(
        localUser: String,
        peer: String,
        store: MessageStore,
        messaging: MessagingService,
        events: @escaping @Sendable () -> AsyncStream<MessagingEvent>,
        transfers: @escaping @Sendable () -> AsyncStream<TransferEvent>,
        sender: any FileSending
    ) {
        self.localUser = localUser
        self.peer = peer
        conversation = ConversationKey.key(localUser, peer)
        self.store = store
        self.messaging = messaging
        makeEvents = events
        makeTransfers = transfers
        self.sender = sender
        fileProgress = FileBubbleProgress()
    }

    /// Subscribes a fresh stream per start and consumes it until stop():
    /// the composition's multiplexer hands out a new branch each call, so
    /// stop/start cycles (the app root swapping screens) never strand the
    /// view model on a finished one-shot stream — read-on-delivery and the
    /// live receipt refresh keep working on every reopen. Safe to call
    /// again.
    public func start() {
        if eventsTask == nil {
            eventsTask = Task { [weak self] in
                guard let stream = self?.makeEvents() else { return }
                for await event in stream {
                    guard let self else { break }
                    await handle(event)
                }
            }
        }
        if transfersTask == nil {
            transfersTask = Task { [weak self] in
                guard let stream = self?.makeTransfers() else { return }
                for await event in stream {
                    guard let self else { break }
                    handle(event)
                }
            }
        }
    }

    public func stop() {
        eventsTask?.cancel()
        transfersTask?.cancel()
        eventsTask = nil
        transfersTask = nil
    }

    /// Rebuilds the rows from the store (history is seq-ordered) with the
    /// receipt watermarks folded in.
    public func refresh() async {
        let history = await store.history(conversation: conversation)
        var built: [ConversationRow] = []
        for message in history {
            let outgoing = message.from == localUser
            let receipt: ConversationReceipt? = outgoing
                ? await Self.receipt(for: message, store: store)
                : nil
            built.append(ConversationRow(
                id: message.id,
                text: message.text,
                file: message.file,
                outgoing: outgoing,
                timestamp: Self.time(message.ts),
                receipt: receipt
            ))
        }
        rows = built
    }

    public func handle(_ event: MessagingEvent) async {
        switch event {
        case let .messageStored(message):
            await refresh()
            // Read-on-delivery: an INCOMING message landing in the chat
            // that is open on screen is read at once — tell the peer
            // immediately (the rehearsal found the receipt stalling at
            // Delivered until a reopen otherwise). The sender's own
            // msg.stored must NOT open the conversation: that acked read
            // for messages nobody had read (the false-Read bug, the
            // rehearsal's 5th finding). The VM's stream lives only while
            // the chat is on screen, so "incoming while this stream is
            // alive" is exactly "read while open".
            if message.from != localUser {
                await markOpened()
            }
        case let .receiptsUpdated(conversation):
            // The peer's ack advanced the watermarks: refresh the outgoing
            // receipt lines live (Sent → Delivered → Read) instead of
            // waiting for the next reopen.
            if conversation == self.conversation {
                await refresh()
            }
        case let .connectionChanged(isOnline):
            online = isOnline
        case .presenceChanged, .sessionError:
            break // receipts and banners do not depend on these
        }
    }

    public func handle(_ event: TransferEvent) {
        fileProgress.handle(event)
        switch event {
        case let .progress(progress):
            let fraction = progress.totalBytes > 0
                ? Double(progress.bytesTransferred) / Double(progress.totalBytes)
                : nil
            update(fileId: progress.fileId) { $0.state = .sending(progress: fraction) }
        case let .completed(completed):
            // Recorded as a message: the history shows the file from now on.
            finish(fileId: completed.fileId)
        case let .failed(_, fileId, _):
            update(fileId: fileId) { $0.state = .failed }
        case let .cancelled(_, fileId):
            finish(fileId: fileId)
        }
    }

    /// Sends the draft through the MessagingService (which queues it in the
    /// outbox until msg.stored confirms it) and clears it.
    public func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        await messaging.send(to: peer, text: text)
    }

    /// The UI opened the conversation: read everything and tell the peer.
    public func markOpened() async {
        try? await messaging.open(conversation: conversation)
    }

    /// The in-flight transfer fraction for a file bubble; nil when idle.
    public func progress(for fileId: String) -> Double? {
        fileProgress.progress(for: fileId)
    }

    // MARK: - Files picked here

    /// The user picked a file: stage a copy (a pick is security-scoped and
    /// may live in the cloud) and send it to the peer. A pick that cannot
    /// be read surfaces as a failed entry.
    public func sendFile(at pickedURL: URL) async {
        let staged: FileStaging.Staged
        do {
            staged = try FileStaging.stage(pickedURL)
        } catch {
            outgoing.append(OutgoingFile(
                id: UUID().uuidString,
                name: pickedURL.lastPathComponent,
                size: 0,
                stagedURL: nil,
                state: .failed
            ))
            return
        }
        let entry = OutgoingFile(
            id: UUID().uuidString,
            name: staged.url.lastPathComponent,
            size: staged.size,
            stagedURL: staged.url,
            state: .sending(progress: nil)
        )
        outgoing.append(entry)
        do {
            switch try await sender.send(fileURL: staged.url, to: peer) {
            case let .peerToPeer(_, fileId):
                // Progress and the outcome arrive as transfer events.
                update(entry.id) { file in
                    file.isPeerToPeer = true
                    file.fileId = fileId
                }
            case .server:
                // Uploaded and recorded as a message: the history shows it.
                finish(entry.id)
            }
        } catch {
            if Task.isCancelled {
                // The conversation went away mid-upload; nothing is left to show.
                finish(entry.id)
            } else {
                update(entry.id) { $0.state = .failed }
            }
        }
    }

    /// Spec 4.2: a data-channel send that failed goes through the server
    /// instead (the same staged file).
    public func resendViaServer(id: String) async {
        guard let entry = outgoing.first(where: { $0.id == id }),
              entry.canSendViaServer,
              let url = entry.stagedURL
        else {
            return
        }
        update(id) { file in
            file.state = .sending(progress: nil)
            file.isPeerToPeer = false
        }
        do {
            try await sender.sendViaServer(fileURL: url, to: peer)
            finish(id)
        } catch {
            if Task.isCancelled {
                finish(id)
            } else {
                update(id) { $0.state = .failed }
            }
        }
    }

    /// Forgets a failed entry and its staged copy.
    public func dismissOutgoing(id: String) {
        guard let entry = outgoing.first(where: { $0.id == id }) else { return }
        FileStaging.discard(entry.stagedURL)
        outgoing.removeAll { $0.id == id }
    }

    /// Updates the entry picked with `id`.
    private func update(_ id: String, _ change: (inout OutgoingFile) -> Void) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        change(&outgoing[index])
    }

    /// Updates the entry offered under `fileId`.
    private func update(fileId: String, _ change: (inout OutgoingFile) -> Void) {
        guard let index = outgoing.firstIndex(where: { $0.fileId == fileId }) else { return }
        change(&outgoing[index])
    }

    /// Drops the entry and its staged copy: nothing is left to show or
    /// resend.
    private func finish(_ id: String) {
        guard let entry = outgoing.first(where: { $0.id == id }) else { return }
        FileStaging.discard(entry.stagedURL)
        outgoing.removeAll { $0.id == id }
    }

    private func finish(fileId: String) {
        guard let entry = outgoing.first(where: { $0.fileId == fileId }) else { return }
        finish(entry.id)
    }

    // MARK: - Internals

    private static func receipt(
        for message: StoredMessage,
        store: MessageStore
    ) async -> ConversationReceipt {
        let snapshot = await store.peerReceipt(messageId: message.id)
        let delivered = snapshot?.delivered ?? false
        let read = snapshot?.read ?? false
        let time = time(message.ts)
        let word = read ? "Read" : delivered ? "Delivered" : "Sent"
        return ConversationReceipt(
            delivered: delivered,
            read: read,
            timestamp: time,
            label: "\(word) \(time)"
        )
    }

    /// Wire timestamps are ms since epoch; the v0.1 UI pins UTC + the POSIX
    /// hour/minute form so labels are deterministic (device-local formatting
    /// is a later polish).
    private static func time(_ ts: Int64) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let date = Date(timeIntervalSince1970: Double(ts) / 1000)
        return String(
            format: "%02d:%02d",
            calendar.component(.hour, from: date),
            calendar.component(.minute, from: date)
        )
    }
}
