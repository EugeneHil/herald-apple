// ConversationView (Plan 4 Task 12): the thin conversation — DesignSystem
// MessageBubble / FileBubble / ReceiptLabel rows, a send bar with the
// attach affordance, the files picked here while they are on their way,
// and the offline banner, scrolled to the newest message (the rehearsal's
// 6th finding). All state lives in ConversationViewModel; the view only
// maps it.

import DesignSystem
import FileTransfer
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

public struct ConversationView: View {
    @State private var viewModel: ConversationViewModel
    /// The newest row the view scrolled to. Rows are rebuilt on EVERY
    /// messaging event (receipt label flips included) — scrolling on each
    /// rebuild would yank the reader away from history; only a NEW newest
    /// row (a message just sent or delivered) scrolls.
    @State private var lastScrolledRowID: String?
    @State private var isPickingFile = false

    public init(viewModel: ConversationViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    public var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: HRLTokens.Spacing.s8) {
                if viewModel.showOfflineBanner {
                    Banner(message: "Offline — messages send when you are back")
                }
                ScrollView {
                    // A plain VStack, NOT LazyVStack: scrollTo cannot reach
                    // rows the lazy layout has not rendered (it misses
                    // silently — the rehearsal's 6th finding's first fix
                    // did exactly that). v0.1 histories are small; revisit
                    // laziness only if they grow.
                    VStack(alignment: .leading, spacing: HRLTokens.Spacing.s12) {
                        ForEach(viewModel.rows) { row in
                            rowView(row)
                                .id(row.id)
                        }
                        // Files picked in this conversation whose message
                        // has not landed yet: newest, so below the history.
                        ForEach(viewModel.outgoing) { file in
                            outgoingView(file)
                                .id(file.id)
                        }
                    }
                    .padding(HRLTokens.Spacing.s16)
                }
                // Open at the newest message even before the first
                // programmatic scroll lands.
                .defaultScrollAnchor(.bottom)
                sendBar
            }
            .task {
                viewModel.start()
                await viewModel.refresh()
                await viewModel.markOpened()
                scrollToNewest(rows: viewModel.rows, proxy: proxy)
            }
            .onChange(of: viewModel.rows) { _, rows in
                scrollToNewest(rows: rows, proxy: proxy)
            }
            .onChange(of: viewModel.outgoing) { _, files in
                // A picked file is the newest thing in the conversation.
                if let lastID = files.last?.id {
                    scrollAfterLayout(to: lastID, proxy: proxy)
                }
            }
            .onDisappear {
                viewModel.stop()
            }
            // A tapped file previews through Quick Look.
            .quickLookPreview($viewModel.previewURL)
        }
    }

    private func scrollToNewest(rows: [ConversationRow], proxy: ScrollViewProxy) {
        guard let lastID = rows.last?.id, lastID != lastScrolledRowID else { return }
        lastScrolledRowID = lastID
        scrollAfterLayout(to: lastID, proxy: proxy)
    }

    private func scrollAfterLayout(to id: String, proxy: ScrollViewProxy) {
        // The scroll must run AFTER the new row's layout pass: calling it
        // inside the same transaction as the rows change reads a frame
        // that does not exist yet and silently no-ops.
        DispatchQueue.main.async {
            proxy.scrollTo(id, anchor: .bottom)
        }
    }

    private var sendBar: some View {
        HStack(spacing: HRLTokens.Spacing.s8) {
            Button {
                isPickingFile = true
            } label: {
                Image(systemName: "paperclip")
                    .font(.title3)
                    .padding(HRLTokens.Spacing.s8)
            }
            .accessibilityLabel("Attach file")
            TextField("Message", text: $viewModel.draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
            HRLButton(title: "Send") {
                Task { await viewModel.send() }
            }
        }
        .padding(HRLTokens.Spacing.s12)
        .fileImporter(
            isPresented: $isPickingFile,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            Task { await viewModel.sendFile(at: url) }
        }
    }

    // MARK: - Files picked here

    private func outgoingView(_ file: OutgoingFile) -> some View {
        VStack(alignment: .trailing, spacing: HRLTokens.Spacing.s4) {
            FileBubble(
                fileName: file.name,
                sizeText: ByteCountFormatter().string(fromByteCount: file.size),
                progress: file.progress,
                transport: file.isPeerToPeer ? .peerToPeer : .server
            )
            outgoingStatus(file)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder
    private func outgoingStatus(_ file: OutgoingFile) -> some View {
        switch file.state {
        case let .sending(progress):
            // The transport reported no fraction yet.
            if progress == nil {
                statusText("Sending…")
            }
        case .failed:
            HStack(spacing: HRLTokens.Spacing.s8) {
                statusText("Not sent")
                if file.canSendViaServer {
                    Button("Send via server") {
                        Task { await viewModel.resendViaServer(id: file.id) }
                    }
                }
                Button {
                    viewModel.dismissOutgoing(id: file.id)
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Dismiss")
            }
        }
    }

    private func statusText(_ text: String) -> some View {
        // Typography tokens are not part of the public token surface yet;
        // the system caption style keeps the line secondary without a
        // hard-coded size.
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func rowView(_ row: ConversationRow) -> some View {
        VStack(alignment: row.outgoing ? .trailing : .leading, spacing: HRLTokens.Spacing.s4) {
            if let file = row.file {
                // A tap opens the file: the copy this device has, or a
                // server download first.
                Button {
                    Task { await viewModel.open(file) }
                } label: {
                    FileBubble(
                        fileName: file.name,
                        sizeText: ByteCountFormatter().string(fromByteCount: file.size),
                        progress: viewModel.progress(for: file.fileId),
                        transport: FileBubble.Transport(transport: file.transport)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(file.name)")
                if viewModel.fetching.contains(file.fileId) {
                    statusText("Fetching…")
                }
                if let failure = viewModel.fileFailure, failure.fileId == file.fileId {
                    statusText(failure.message)
                }
            } else {
                MessageBubble(
                    text: row.text ?? "",
                    timestamp: row.timestamp,
                    outgoing: row.outgoing
                )
            }
            if let receipt = row.receipt {
                ReceiptLabel(
                    state: ReceiptLabel.State(receipt: receipt),
                    timestamp: receipt.timestamp
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: row.outgoing ? .trailing : .leading)
    }
}

extension FileBubble.Transport {
    /// Maps the wire's transport string ("p2p"/"server") onto the bubble.
    init(transport: String) {
        self = transport == "p2p" ? .peerToPeer : .server
    }
}

extension ReceiptLabel.State {
    /// Maps the row's receipt onto the label's states.
    init(receipt: ConversationReceipt) {
        if receipt.read {
            self = .read
        } else if receipt.delivered {
            self = .delivered
        } else {
            self = .sent
        }
    }
}
