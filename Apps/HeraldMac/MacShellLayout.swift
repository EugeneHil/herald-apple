// MacShellLayout (spec 4.7, the Mac window): the pure decisions behind the
// shell — which panes the window shows and how wide, which sidebar a
// narrow window keeps, and which conversation the right-hand sidebar
// holds as a call starts, is answered and ends. RootView only maps them;
// MacShellLayoutTests pins every rule.

import Calls
import DesignSystem
import SwiftUI

/// The panes the Mac window shows.
struct MacShellLayout: Equatable {
    enum Mode: Equatable {
        /// No call and nothing selected: the chats list fills the window.
        case chats
        /// No call and a conversation selected: it fills the window.
        case conversation
        /// A live call between the sidebars that are shown.
        case call
    }

    /// The panes flanking the call: the chats list on the left, the
    /// conversation on the right.
    enum Sidebar: CaseIterable, Hashable {
        case chats
        case conversation
    }

    enum Metrics {
        /// The unit the panes are sized in: the widest spacing token.
        private static let unit = HRLTokens.Spacing.s32

        static let chatsMin = unit * 6
        static let chatsIdeal = unit * 8
        static let conversationMin = unit * 7
        static let conversationIdeal = unit * 9
        /// The narrowest the call gets before a sidebar gives way.
        static let callMin = unit * 9
    }

    let mode: Mode
    /// The sidebar widths on screen during a call; nil when the pane is
    /// not shown.
    let chatsWidth: CGFloat?
    let conversationWidth: CGFloat?

    var showsCall: Bool {
        mode == .call
    }

    /// Outside a call: the conversation or the chats list, as before the
    /// in-call layout.
    static func regular(hasConversation: Bool) -> MacShellLayout {
        MacShellLayout(
            mode: hasConversation ? .conversation : .chats,
            chatsWidth: nil,
            conversationWidth: nil
        )
    }

    /// During a call, in a window `width` wide. The call keeps at least
    /// `Metrics.callMin`; every sidebar in `sidebars` — the first asked
    /// for first — takes its ideal width, or what is left down to its
    /// minimum, and is not shown when less than that fits. So a window
    /// too narrow for both shows the one asked for first.
    static func inCall(width: CGFloat, sidebars: [Sidebar], hasConversation: Bool) -> MacShellLayout {
        var left = max(0, width - Metrics.callMin)
        var widths: [Sidebar: CGFloat] = [:]
        for sidebar in sidebars where sidebar == .chats || hasConversation {
            guard left >= minWidth(of: sidebar) else { continue }
            let taken = min(idealWidth(of: sidebar), left)
            widths[sidebar] = taken
            left -= taken
        }
        return MacShellLayout(
            mode: .call,
            chatsWidth: widths[.chats],
            conversationWidth: widths[.conversation]
        )
    }

    func shows(_ sidebar: Sidebar) -> Bool {
        width(of: sidebar) != nil
    }

    func width(of sidebar: Sidebar) -> CGFloat? {
        switch sidebar {
        case .chats: chatsWidth
        case .conversation: conversationWidth
        }
    }

    private static func minWidth(of sidebar: Sidebar) -> CGFloat {
        switch sidebar {
        case .chats: Metrics.chatsMin
        case .conversation: Metrics.conversationMin
        }
    }

    private static func idealWidth(of sidebar: Sidebar) -> CGFloat {
        switch sidebar {
        case .chats: Metrics.chatsIdeal
        case .conversation: Metrics.conversationIdeal
        }
    }
}

/// The sidebars the user wants beside a call, the most recent request
/// first: a window too narrow for both keeps the first one. A call starts
/// with the conversation first — the conversation sidebar is the point of
/// the in-call layout (spec 4.7) and the list is one tap away.
struct InCallSidebars: Equatable {
    private(set) var preferred: [MacShellLayout.Sidebar] = [.conversation, .chats]

    /// The layout for a window `width` wide.
    func layout(width: CGFloat, hasConversation: Bool) -> MacShellLayout {
        MacShellLayout.inCall(width: width, sidebars: preferred, hasConversation: hasConversation)
    }

    /// A sidebar's toggle was tapped. A sidebar that is not on screen is
    /// asked for first, so where only one fits it takes the other's place.
    mutating func toggle(_ sidebar: MacShellLayout.Sidebar, shown: Bool) {
        preferred.removeAll { $0 == sidebar }
        if shown {
            preferred.insert(sidebar, at: 0)
        }
    }

    /// A conversation was picked from the list: show it, over the list
    /// where only one of them fits.
    mutating func prefer(_ sidebar: MacShellLayout.Sidebar) {
        toggle(sidebar, shown: true)
    }
}

/// The conversation the shell selects as the call state changes (spec
/// 4.7). A call that starts with no conversation open shows the caller's
/// in its sidebar; once the call is answered that conversation is the
/// user's own selection and stays after the call, while a call that ends
/// unanswered takes it back and leaves the shell where it was.
struct InCallSelection: Equatable {
    enum Change: Equatable {
        /// Open the conversation with the peer.
        case open(peer: String)
        /// Close the selected conversation.
        case close
    }

    /// The selected conversation's peer; nil when nothing is selected.
    private(set) var peer: String?
    /// Whether the call, not the user, opened the selection.
    private(set) var openedByCall = false

    /// The user picked a conversation.
    mutating func select(peer: String) {
        self.peer = peer
        openedByCall = false
    }

    /// The user closed the conversation.
    mutating func deselect() {
        peer = nil
        openedByCall = false
    }

    /// Feeds the newest call state in and returns what the shell is to do
    /// with the conversation view; nil when it stays as it is.
    mutating func callChanged(kind: CallState.Kind, peer callPeer: String) -> Change? {
        switch kind {
        case .incomingRinging, .outgoingRinging:
            // A call starting with no conversation open shows the
            // caller's.
            guard peer == nil, !callPeer.isEmpty else { return nil }
            peer = callPeer
            openedByCall = true
            return .open(peer: callPeer)
        case .connecting, .active, .reconnecting:
            if peer == nil {
                // First seen already answered (a window composed
                // mid-call): the conversation opens as the user's own.
                guard !callPeer.isEmpty else { return nil }
                peer = callPeer
                return .open(peer: callPeer)
            }
            // Answered: the conversation the call opened becomes the
            // user's own selection and outlives the call.
            openedByCall = false
            return nil
        case .ended:
            // Unanswered: the shell returns to where it was.
            guard openedByCall else { return nil }
            peer = nil
            openedByCall = false
            return .close
        case .idle:
            return nil
        }
    }
}
