// ConversationViewModel files (e2e item 7): the transfer half of the
// conversation state — files picked here from the pick until their message
// lands, and opening received files. A server upload and a server download
// report their bytes to this view model directly and move the same bar the
// data-channel events move. An extension so the view model's own file stays
// inside the lint budgets; the stored properties it drives live with the
// class.

import FileTransfer
import Foundation
import Messaging

public extension ConversationViewModel {
    func handle(_ event: TransferEvent) {
        fileProgress.handle(event)
        switch event {
        case let .progress(progress):
            update(fileId: progress.fileId) { $0.advance(to: progress) }
        case let .completed(completed):
            // Recorded as a message: the history shows the file from now on.
            finish(fileId: completed.fileId)
        case let .failed(_, fileId, _):
            update(fileId: fileId) { $0.state = .failed }
        case let .cancelled(_, fileId):
            finish(fileId: fileId)
        }
    }

    // MARK: - Files picked here

    /// The user picked a file: stage a copy (a pick is security-scoped and
    /// may live in the cloud) and send it to the peer. A pick that cannot
    /// be read surfaces as a failed entry.
    func sendFile(at pickedURL: URL) async {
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
        // A server upload has no transfer events of its own: its bytes are
        // reported to the sender's caller and shown on the entry picked here.
        let reports = ProgressRelay { [weak self] progress in
            self?.show(progress, on: entry.id)
        }
        do {
            switch try await sender.send(fileURL: staged.url, to: peer, progress: reports.report) {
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
        await reports.close()
    }

    /// Spec 4.2: a data-channel send that failed goes through the server
    /// instead (the same staged file).
    func resendViaServer(id: String) async {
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
        let reports = ProgressRelay { [weak self] progress in
            self?.show(progress, on: id)
        }
        do {
            try await sender.sendViaServer(fileURL: url, to: peer, progress: reports.report)
            finish(id)
        } catch {
            if Task.isCancelled {
                finish(id)
            } else {
                update(id) { $0.state = .failed }
            }
        }
        await reports.close()
    }

    /// Shows a server upload's progress on the entry picked here with `id`:
    /// the same clamped, never-backward fraction the events carry.
    func show(_ progress: TransferProgress, on id: String) {
        update(id) { $0.advance(to: progress) }
    }

    /// Forgets a failed entry and its staged copy.
    func dismissOutgoing(id: String) {
        guard let entry = outgoing.first(where: { $0.id == id }) else { return }
        FileStaging.discard(entry.stagedURL)
        outgoing.removeAll { $0.id == id }
    }

    /// Updates the entry picked with `id`.
    internal func update(_ id: String, _ change: (inout OutgoingFile) -> Void) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        change(&outgoing[index])
    }

    /// Updates the entry offered under `fileId`.
    internal func update(fileId: String, _ change: (inout OutgoingFile) -> Void) {
        guard let index = outgoing.firstIndex(where: { $0.fileId == fileId }) else { return }
        change(&outgoing[index])
    }

    /// Drops the entry and its staged copy: nothing is left to show or
    /// resend.
    internal func finish(_ id: String) {
        guard let entry = outgoing.first(where: { $0.id == id }) else { return }
        FileStaging.discard(entry.stagedURL)
        outgoing.removeAll { $0.id == id }
    }

    internal func finish(fileId: String) {
        guard let entry = outgoing.first(where: { $0.fileId == fileId }) else { return }
        finish(entry.id)
    }

    // MARK: - Opening received files

    /// The user tapped a file bubble: open the copy this device has, or
    /// fetch a server file first.
    func open(_ file: FileMeta) async {
        fileFailure = nil
        if let kept = receiving.localCopy(of: file) {
            preview(kept)
            return
        }
        guard file.transport == "server" else {
            // The bytes of a data-channel file exist on the two devices
            // only; there is nothing to fetch.
            fileFailure = FileOpenFailure(fileId: file.fileId, message: "This file is not on this device")
            return
        }
        fetching.insert(file.fileId)
        // The download's bytes move the bubble's bar the way a data-channel
        // transfer's do; every report is applied before the bar is cleared.
        let reports = ProgressRelay { [weak self] progress in
            self?.handle(.progress(progress))
        }
        defer {
            fetching.remove(file.fileId)
            fileProgress.clear(file.fileId)
        }
        do {
            let fetched = try await receiving.download(file, progress: reports.report)
            preview(fetched)
        } catch {
            fileFailure = FileOpenFailure(fileId: file.fileId, message: "The file could not be fetched")
        }
        await reports.close()
    }

    /// Shows `url` in the preview. The copy shown before is let go — unless
    /// it is the same copy, opened again.
    func preview(_ url: URL) {
        if let shown = previewURL, shown != url {
            receiving.previewEnded(for: shown)
        }
        previewURL = url
    }

    /// The preview was dismissed: the copy it showed is let go.
    func dismissPreview() {
        if let shown = previewURL {
            receiving.previewEnded(for: shown)
        }
        previewURL = nil
    }
}
