// InCallPanes (spec 4.7, the Mac window during a call): the chats list as
// a sidebar on the left, the call in the middle — the same overlay and
// tray as a call that fills the screen — and the conversation as a
// sidebar on the right. MacShellLayout sizes the panes; a toggle above
// each sidebar's edge of the window shows and hides it. Generic over the
// pane contents so the previews stand placeholders in; RootView supplies
// the real views.

import DesignSystem
import SwiftUI

struct InCallPanes<Chats: View, Call: View, Conversation: View>: View {
    let layout: MacShellLayout
    /// Whom the right-hand conversation is with; nil when no conversation
    /// is selected, in which case that sidebar has no toggle either.
    let conversationTitle: String?
    let onToggle: (MacShellLayout.Sidebar) -> Void
    let chats: Chats
    let call: Call
    let conversation: Conversation

    var body: some View {
        VStack(spacing: 0) {
            toggleBar
            HStack(spacing: 0) {
                // The call keeps its place between two optional slots:
                // toggling a sidebar never rebuilds it.
                if let width = layout.chatsWidth {
                    chats
                        .frame(width: width)
                    Divider()
                }
                call
                if let width = layout.conversationWidth {
                    Divider()
                    conversationSidebar(width: width)
                }
            }
        }
    }

    // MARK: - Panes

    /// The two sidebar toggles, each above its sidebar's edge of the
    /// window (the idiom of the chats list's Settings button).
    private var toggleBar: some View {
        HStack(spacing: HRLTokens.Spacing.s4) {
            toggleButton(.chats, symbol: "sidebar.leading", name: "chats")
            Spacer()
            toggleButton(.conversation, symbol: "sidebar.trailing", name: "conversation")
        }
        .padding(.horizontal, HRLTokens.Spacing.s4)
    }

    private func toggleButton(_ sidebar: MacShellLayout.Sidebar, symbol: String, name: String) -> some View {
        let shown = layout.shows(sidebar)
        return Button {
            onToggle(sidebar)
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(shown ? Color.primary : Color.secondary)
                .padding(HRLTokens.Spacing.s8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(sidebar == .conversation && conversationTitle == nil)
        .help("\(shown ? "Hide" : "Show") the \(name)")
        .accessibilityLabel("\(shown ? "Hide" : "Show") the \(name)")
    }

    /// The conversation names whom it is with: without a Back button, and
    /// with the chats list possibly hidden, the title is what ties the
    /// pane to a row.
    private func conversationSidebar(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(conversationTitle ?? "")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, HRLTokens.Spacing.s8)
            Divider()
            conversation
        }
        .frame(width: width)
    }
}

/// A stand-in pane for the previews.
private struct PanePlaceholder: View {
    let title: String
    var color = Color(nsColor: .windowBackgroundColor)

    var body: some View {
        ZStack {
            color
            Text(title)
                .foregroundStyle(.secondary)
        }
    }
}

#Preview("Light") {
    InCallPanes(
        layout: .inCall(width: 1000, sidebars: [.conversation, .chats], hasConversation: true),
        conversationTitle: "bob",
        onToggle: { _ in },
        chats: PanePlaceholder(title: "Chats"),
        call: PanePlaceholder(title: "Call", color: .black),
        conversation: PanePlaceholder(title: "Conversation")
    )
    .frame(width: 1000, height: 540)
    .environment(\.colorScheme, .light)
}

#Preview("Dark") {
    // The minimum window width: one sidebar fits beside the call.
    InCallPanes(
        layout: .inCall(width: 640, sidebars: [.conversation, .chats], hasConversation: true),
        conversationTitle: "bob",
        onToggle: { _ in },
        chats: PanePlaceholder(title: "Chats"),
        call: PanePlaceholder(title: "Call", color: .black),
        conversation: PanePlaceholder(title: "Conversation")
    )
    .frame(width: 640, height: 480)
    .environment(\.colorScheme, .dark)
}
