// Server transfer progress in the conversation (post-v0.1 polish): a server
// upload and a server download move the bubble's bar exactly as a
// data-channel transfer does — bytes over total, clamped, never backward —
// and leave no bar behind once they land or fail.

import FileTransfer
import Foundation
import Messaging
import XCTest

@MainActor
final class ConversationServerProgressTests: XCTestCase {
    private let contents = Data("hello file".utf8)
    private let fileId = "ff01"

    private func makePickedFile(name: String = "notes.txt") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("picked-\(UUID().uuidString)")
            .appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try contents.write(to: url)
        return url
    }

    private func removePickedFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func serverFile() -> FileMeta {
        FileMeta(
            name: "notes.txt",
            size: 400,
            sha256: String(repeating: "ab", count: 32),
            transport: "server",
            fileId: fileId
        )
    }

    private func uploaded(_ bytes: Int64, of total: Int64 = 400) -> TransferProgress {
        TransferProgress(fileId: "upload", bytesTransferred: bytes, totalBytes: total)
    }

    private func received(_ bytes: Int64, of total: Int64 = 400) -> TransferProgress {
        TransferProgress(fileId: fileId, bytesTransferred: bytes, totalBytes: total)
    }

    /// Lets a report that must have no effect reach the view model.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    // MARK: - Server uploads

    func test_server_send_shows_the_uploads_progress_until_it_lands() async throws {
        let picked = try makePickedFile()
        defer { removePickedFile(picked) }
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.files.parksUploads = true
        context.files.uploadProgress = [uploaded(100)]

        let sending = Task { await context.viewModel.sendFile(at: picked) }
        let quarter = await waitFor(context.viewModel.outgoing.first?.state == .sending(progress: 0.25))
        XCTAssertTrue(quarter, "the bubble follows the upload")

        context.files.reportUpload(uploaded(300))
        let further = await waitFor(context.viewModel.outgoing.first?.state == .sending(progress: 0.75))
        XCTAssertTrue(further, "every further report moves the bar")

        context.files.releaseUploads()
        await sending.value
        XCTAssertTrue(context.viewModel.outgoing.isEmpty, "the recorded message replaces the pending bubble")
    }

    func test_server_resend_shows_the_uploads_progress() async throws {
        let picked = try makePickedFile()
        defer { removePickedFile(picked) }
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.files.route = .peerToPeer(callId: "call-1", fileId: fileId)
        context.viewModel.start()
        await context.viewModel.sendFile(at: picked)
        let id = try XCTUnwrap(context.viewModel.outgoing.first?.id)
        context.transfers.yield(.failed(callId: "call-1", fileId: fileId, reason: .channelClosed))
        let failed = await waitFor(context.viewModel.outgoing.first?.state == .failed)
        XCTAssertTrue(failed)

        context.files.parksUploads = true
        context.files.uploadProgress = [uploaded(200)]
        let resending = Task { await context.viewModel.resendViaServer(id: id) }
        let half = await waitFor(context.viewModel.outgoing.first?.state == .sending(progress: 0.5))
        XCTAssertTrue(half, "the resend follows the upload too")

        context.files.releaseUploads()
        await resending.value
        XCTAssertTrue(context.viewModel.outgoing.isEmpty, "the resent message lands in the history")
        context.viewModel.stop()
    }

    func test_upload_progress_is_clamped_and_never_moves_backward() async throws {
        let picked = try makePickedFile()
        defer { removePickedFile(picked) }
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.files.parksUploads = true
        context.files.uploadProgress = [uploaded(360)]

        let sending = Task { await context.viewModel.sendFile(at: picked) }
        let ninetieth = await waitFor(context.viewModel.outgoing.first?.state == .sending(progress: 0.9))
        XCTAssertTrue(ninetieth)

        context.files.reportUpload(uploaded(120))
        await settle()
        XCTAssertEqual(
            context.viewModel.outgoing.first?.state,
            .sending(progress: 0.9),
            "a lower report never moves the bar back"
        )

        context.files.reportUpload(uploaded(600))
        let whole = await waitFor(context.viewModel.outgoing.first?.state == .sending(progress: 1))
        XCTAssertTrue(whole, "an overshoot stops at the whole file")

        context.files.releaseUploads()
        await sending.value
    }

    func test_upload_progress_without_a_total_stays_indeterminate() async throws {
        let picked = try makePickedFile()
        defer { removePickedFile(picked) }
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.files.parksUploads = true
        context.files.uploadProgress = [uploaded(50, of: 0)]

        let sending = Task { await context.viewModel.sendFile(at: picked) }
        let started = await waitFor(context.files.sends.count == 0 && !context.viewModel.outgoing.isEmpty)
        XCTAssertTrue(started, "the entry is pending while the upload runs")
        await settle()
        XCTAssertEqual(
            context.viewModel.outgoing.first?.state,
            .sending(progress: nil),
            "no total yet: the bubble stays indeterminate instead of showing a wrong fraction"
        )

        context.files.releaseUploads()
        await sending.value
    }

    func test_failed_upload_leaves_no_progress() async throws {
        let picked = try makePickedFile()
        defer { removePickedFile(picked) }
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.files.error = TransferError.tooLarge(bytes: 200_000_000, cap: 100_000_000)
        context.files.uploadProgress = [uploaded(200)]

        await context.viewModel.sendFile(at: picked)

        let entry = try XCTUnwrap(context.viewModel.outgoing.first)
        XCTAssertEqual(entry.state, .failed)
        XCTAssertNil(entry.progress, "a failed upload shows no bar")
    }

    func test_a_report_landing_after_a_failed_upload_does_not_revive_it() async throws {
        let picked = try makePickedFile()
        defer { removePickedFile(picked) }
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.files.error = TransferError.tooLarge(bytes: 200_000_000, cap: 100_000_000)
        await context.viewModel.sendFile(at: picked)
        let id = try XCTUnwrap(context.viewModel.outgoing.first?.id)

        context.viewModel.show(uploaded(300), on: id)

        XCTAssertEqual(context.viewModel.outgoing.first?.state, .failed, "a late report leaves a failed upload failed")
    }

    // MARK: - Server downloads

    func test_fetch_shows_the_downloads_progress() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.receiving.parksDownloads = true
        context.receiving.downloadProgress = [received(0)]

        let opening = Task { await context.viewModel.open(serverFile()) }
        let zero = await waitFor(context.viewModel.progress(for: fileId) == 0)
        XCTAssertTrue(zero, "the bar is determinate from the first report")
        XCTAssertNil(context.viewModel.previewURL, "nothing opens before the bytes arrive")

        context.receiving.reportDownload(received(300))
        let moved = await waitFor(context.viewModel.progress(for: fileId) == 0.75)
        XCTAssertTrue(moved, "the bubble follows the download")

        context.receiving.releaseDownloads()
        await opening.value
        XCTAssertEqual(context.viewModel.previewURL, URL(fileURLWithPath: "/tmp/fetched-ff01"))
        XCTAssertNil(context.viewModel.progress(for: fileId), "no bar is left behind once the file opened")
    }

    func test_failed_fetch_leaves_no_progress_bar() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.receiving.parksDownloads = true
        context.receiving.error = URLError(.notConnectedToInternet)
        context.receiving.downloadProgress = [received(300)]

        let opening = Task { await context.viewModel.open(serverFile()) }
        let moved = await waitFor(context.viewModel.progress(for: fileId) == 0.75)
        XCTAssertTrue(moved)

        context.receiving.releaseDownloads()
        await opening.value
        XCTAssertEqual(context.viewModel.fileFailure?.fileId, fileId)
        XCTAssertNil(context.viewModel.progress(for: fileId), "the failure leaves no bar behind")
    }

    func test_download_progress_is_clamped_and_never_moves_backward() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.receiving.parksDownloads = true

        let opening = Task { await context.viewModel.open(serverFile()) }
        let started = await waitFor(context.receiving.downloads.count == 1)
        XCTAssertTrue(started)

        context.receiving.reportDownload(received(360))
        let ninetieth = await waitFor(context.viewModel.progress(for: fileId) == 0.9)
        XCTAssertTrue(ninetieth)

        context.receiving.reportDownload(received(120))
        await settle()
        XCTAssertEqual(context.viewModel.progress(for: fileId), 0.9, "a lower report never moves the bar back")

        context.receiving.reportDownload(received(600))
        let whole = await waitFor(context.viewModel.progress(for: fileId) == 1)
        XCTAssertTrue(whole, "an overshoot stops at the whole file")

        context.receiving.releaseDownloads()
        await opening.value
    }

    // MARK: - Data-channel progress follows the same rules

    func test_data_channel_progress_is_clamped_and_never_moves_backward() async throws {
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.viewModel.start()

        context.transfers.yield(.progress(received(360)))
        let ninetieth = await waitFor(context.viewModel.progress(for: fileId) == 0.9)
        XCTAssertTrue(ninetieth)

        context.transfers.yield(.progress(received(120)))
        await settle()
        XCTAssertEqual(context.viewModel.progress(for: fileId), 0.9, "a lower report never moves the bar back")

        context.transfers.yield(.progress(received(600)))
        let whole = await waitFor(context.viewModel.progress(for: fileId) == 1)
        XCTAssertTrue(whole, "an overshoot stops at the whole file")
        context.viewModel.stop()
    }

    func test_a_progress_event_landing_after_a_failure_does_not_revive_the_entry() async throws {
        let picked = try makePickedFile()
        defer { removePickedFile(picked) }
        let context = try Scenario.context(store: Fixtures.inMemoryStore())
        context.files.route = .peerToPeer(callId: "call-1", fileId: fileId)
        context.viewModel.start()
        await context.viewModel.sendFile(at: picked)
        context.transfers.yield(.failed(callId: "call-1", fileId: fileId, reason: .channelClosed))
        let failed = await waitFor(context.viewModel.outgoing.first?.state == .failed)
        XCTAssertTrue(failed)

        context.transfers.yield(.progress(received(300)))
        await settle()

        XCTAssertEqual(context.viewModel.outgoing.first?.state, .failed, "a late progress event leaves the failure shown")
        context.viewModel.stop()
    }
}
