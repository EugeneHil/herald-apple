// MacShellLayout tests (spec 4.7, the Mac window during a call): the pure
// decisions behind the three-pane shell — which panes the window shows and
// how wide, which sidebar a narrow window keeps, and which conversation
// the right-hand sidebar holds as the call starts, is answered and ends.

@testable import Calls
import DesignSystem
@testable import HeraldMac
import XCTest

final class MacShellLayoutTests: XCTestCase {
    // MARK: - Outside a call

    func test_outside_a_call_the_shell_is_unchanged() {
        let chats = MacShellLayout.regular(hasConversation: false)
        XCTAssertEqual(chats.mode, .chats, "nothing selected: the chats list fills the window")
        XCTAssertFalse(chats.showsCall)

        let conversation = MacShellLayout.regular(hasConversation: true)
        XCTAssertEqual(conversation.mode, .conversation, "a selected conversation fills the window")
        XCTAssertFalse(conversation.showsCall)
    }

    // MARK: - During a call

    func test_wide_window_shows_both_sidebars_at_their_ideal_widths() {
        let layout = MacShellLayout.inCall(
            width: 1024,
            sidebars: [.conversation, .chats],
            hasConversation: true
        )
        XCTAssertEqual(layout.mode, .call)
        XCTAssertEqual(layout.chatsWidth, MacShellLayout.Metrics.chatsIdeal)
        XCTAssertEqual(layout.conversationWidth, MacShellLayout.Metrics.conversationIdeal)
    }

    func test_the_second_sidebar_takes_what_is_left_down_to_its_minimum() {
        // 768 is the narrowest window that fits the conversation's ideal
        // width, the chats minimum and the call's minimum side by side.
        let layout = MacShellLayout.inCall(
            width: 768,
            sidebars: [.conversation, .chats],
            hasConversation: true
        )
        XCTAssertEqual(layout.conversationWidth, MacShellLayout.Metrics.conversationIdeal)
        XCTAssertEqual(layout.chatsWidth, MacShellLayout.Metrics.chatsMin)
    }

    func test_narrow_window_shows_the_preferred_sidebar_only() {
        // The minimum window (640) fits one sidebar beside the call: the
        // one asked for first.
        let conversation = MacShellLayout.inCall(
            width: 640,
            sidebars: [.conversation, .chats],
            hasConversation: true
        )
        XCTAssertEqual(conversation.conversationWidth, MacShellLayout.Metrics.conversationIdeal)
        XCTAssertNil(conversation.chatsWidth, "the chats list gives way")

        let chats = MacShellLayout.inCall(
            width: 640,
            sidebars: [.chats, .conversation],
            hasConversation: true
        )
        XCTAssertEqual(chats.chatsWidth, MacShellLayout.Metrics.chatsIdeal)
        XCTAssertNil(chats.conversationWidth, "the conversation gives way")
    }

    func test_the_call_always_keeps_its_minimum_width() {
        // Below the call minimum plus the conversation minimum the
        // conversation does not fit beside the call, and the call gets
        // the whole window.
        let tooNarrow = MacShellLayout.Metrics.callMin + MacShellLayout.Metrics.conversationMin - 1
        let layout = MacShellLayout.inCall(width: tooNarrow, sidebars: [.conversation], hasConversation: true)
        XCTAssertTrue(layout.showsCall)
        XCTAssertNil(layout.conversationWidth)

        // Exactly the threshold: the conversation at its minimum.
        let atThreshold = MacShellLayout.inCall(
            width: MacShellLayout.Metrics.callMin + MacShellLayout.Metrics.conversationMin,
            sidebars: [.conversation],
            hasConversation: true
        )
        XCTAssertEqual(atThreshold.conversationWidth, MacShellLayout.Metrics.conversationMin)
    }

    func test_a_sidebar_that_does_not_fit_gives_its_place_to_the_next_one() {
        // The conversation (asked for first) does not fit in this width;
        // the chats list does and shows in its place.
        let width = MacShellLayout.Metrics.callMin + MacShellLayout.Metrics.conversationMin - 1
        let layout = MacShellLayout.inCall(width: width, sidebars: [.conversation, .chats], hasConversation: true)
        XCTAssertNil(layout.conversationWidth)
        XCTAssertEqual(layout.chatsWidth, width - MacShellLayout.Metrics.callMin)
    }

    func test_a_sidebar_can_shrink_below_its_ideal_width_when_it_is_not_first() {
        // The chats list asked for second takes what is left between its
        // minimum and its ideal width.
        let width = MacShellLayout.Metrics.callMin
            + MacShellLayout.Metrics.conversationIdeal
            + MacShellLayout.Metrics.chatsMin
            + HRLTokens.Spacing.s32
        let layout = MacShellLayout.inCall(width: width, sidebars: [.conversation, .chats], hasConversation: true)
        XCTAssertEqual(
            layout.chatsWidth,
            MacShellLayout.Metrics.chatsMin + HRLTokens.Spacing.s32,
            "the leftover goes to the chats list, not to the call"
        )
    }

    func test_without_a_selected_conversation_the_right_sidebar_stays_closed() {
        let layout = MacShellLayout.inCall(width: 1024, sidebars: [.conversation, .chats], hasConversation: false)
        XCTAssertNil(layout.conversationWidth)
        XCTAssertEqual(layout.chatsWidth, MacShellLayout.Metrics.chatsIdeal)
    }

    func test_no_sidebar_asked_for_leaves_the_call_the_whole_window() {
        let layout = MacShellLayout.inCall(width: 1024, sidebars: [], hasConversation: true)
        XCTAssertNil(layout.chatsWidth)
        XCTAssertNil(layout.conversationWidth)
    }

    func test_shows_reads_back_the_widths() {
        let layout = MacShellLayout.inCall(width: 640, sidebars: [.conversation, .chats], hasConversation: true)
        XCTAssertTrue(layout.shows(.conversation))
        XCTAssertFalse(layout.shows(.chats))
        XCTAssertEqual(layout.width(of: .conversation), MacShellLayout.Metrics.conversationIdeal)
        XCTAssertNil(layout.width(of: .chats))
    }

    func test_metrics_are_spacing_token_multiples() {
        // The panes are sized in the design system's spacing rhythm (the
        // largest public spacing token), not in ad-hoc points.
        let unit = HRLTokens.Spacing.s32
        for width in [
            MacShellLayout.Metrics.chatsMin,
            MacShellLayout.Metrics.chatsIdeal,
            MacShellLayout.Metrics.conversationMin,
            MacShellLayout.Metrics.conversationIdeal,
            MacShellLayout.Metrics.callMin
        ] {
            XCTAssertEqual(width.truncatingRemainder(dividingBy: unit), 0, "\(width) is not a multiple of \(unit)")
            XCTAssertGreaterThan(width, 0)
        }
        XCTAssertLessThan(MacShellLayout.Metrics.chatsMin, MacShellLayout.Metrics.chatsIdeal)
        XCTAssertLessThan(MacShellLayout.Metrics.conversationMin, MacShellLayout.Metrics.conversationIdeal)
    }

    // MARK: - Which sidebars the user wants

    func test_a_call_starts_with_the_conversation_asked_for_first() {
        let sidebars = InCallSidebars()
        XCTAssertEqual(sidebars.preferred, [.conversation, .chats])
        let layout = sidebars.layout(width: 1024, hasConversation: true)
        XCTAssertTrue(layout.shows(.chats))
        XCTAssertTrue(layout.shows(.conversation))
    }

    func test_toggling_a_sidebar_hides_it_and_bringing_it_back_asks_for_it_first() {
        var sidebars = InCallSidebars()

        sidebars.toggle(.chats, shown: false)
        XCTAssertEqual(sidebars.preferred, [.conversation])

        sidebars.toggle(.chats, shown: true)
        XCTAssertEqual(sidebars.preferred, [.chats, .conversation], "the most recent request comes first")
    }

    func test_a_sidebar_asked_for_in_a_narrow_window_takes_the_other_ones_place() {
        // 640 wide: the conversation shows, the chats list gave way. The
        // user taps the chats toggle: the list shows and the conversation
        // gives way — one sidebar fits, the toggle picks which.
        var sidebars = InCallSidebars()
        XCTAssertFalse(sidebars.layout(width: 640, hasConversation: true).shows(.chats))

        sidebars.toggle(.chats, shown: true)
        let flipped = sidebars.layout(width: 640, hasConversation: true)
        XCTAssertTrue(flipped.shows(.chats))
        XCTAssertFalse(flipped.shows(.conversation))

        // Both still show in a wide window.
        XCTAssertTrue(sidebars.layout(width: 1024, hasConversation: true).shows(.conversation))
    }

    func test_preferring_the_conversation_after_a_selection_shows_it() {
        // The list was showing in a narrow window; a row tap picks a
        // conversation, which the user evidently wants to see.
        var sidebars = InCallSidebars()
        sidebars.toggle(.chats, shown: true)
        XCTAssertFalse(sidebars.layout(width: 640, hasConversation: true).shows(.conversation))

        sidebars.prefer(.conversation)
        let layout = sidebars.layout(width: 640, hasConversation: true)
        XCTAssertTrue(layout.shows(.conversation))
        XCTAssertFalse(layout.shows(.chats))
    }

    func test_layout_without_a_selected_conversation_never_shows_the_conversation_sidebar() {
        var sidebars = InCallSidebars()
        sidebars.toggle(.chats, shown: false)
        let layout = sidebars.layout(width: 1024, hasConversation: false)
        XCTAssertFalse(layout.shows(.conversation))
        XCTAssertFalse(layout.shows(.chats))
    }

    // MARK: - Which conversation the sidebar holds

    func test_a_call_with_no_conversation_open_opens_the_callers_conversation() {
        var selection = InCallSelection()
        XCTAssertNil(selection.peer)

        let change = selection.callChanged(kind: .incomingRinging, peer: "bob")
        XCTAssertEqual(change, .open(peer: "bob"))
        XCTAssertEqual(selection.peer, "bob")
        XCTAssertTrue(selection.openedByCall)
    }

    func test_a_call_keeps_the_conversation_the_user_selected() {
        var selection = InCallSelection()
        selection.select(peer: "alice")

        XCTAssertNil(selection.callChanged(kind: .incomingRinging, peer: "bob"))
        XCTAssertEqual(selection.peer, "alice")
        XCTAssertFalse(selection.openedByCall)
    }

    func test_an_answered_call_leaves_the_callers_conversation_open_for_good() {
        var selection = InCallSelection()
        _ = selection.callChanged(kind: .incomingRinging, peer: "bob")

        // The call is answered: the conversation becomes the user's own
        // selection...
        XCTAssertNil(selection.callChanged(kind: .connecting, peer: "bob"))
        XCTAssertFalse(selection.openedByCall)
        XCTAssertEqual(selection.peer, "bob")

        // ...so it stays when the call ends.
        XCTAssertNil(selection.callChanged(kind: .active, peer: "bob"))
        XCTAssertNil(selection.callChanged(kind: .ended, peer: "bob"))
        XCTAssertEqual(selection.peer, "bob")
    }

    func test_an_unanswered_call_closes_the_conversation_it_opened() {
        var selection = InCallSelection()
        _ = selection.callChanged(kind: .incomingRinging, peer: "bob")

        // Declined, missed or cancelled: the shell returns to where it was.
        XCTAssertEqual(selection.callChanged(kind: .ended, peer: "bob"), .close)
        XCTAssertNil(selection.peer)
        XCTAssertFalse(selection.openedByCall)
    }

    func test_a_conversation_picked_during_the_call_survives_it() {
        var selection = InCallSelection()
        _ = selection.callChanged(kind: .incomingRinging, peer: "bob")

        selection.select(peer: "alice")
        XCTAssertFalse(selection.openedByCall, "the user's choice is not the call's")

        XCTAssertNil(selection.callChanged(kind: .ended, peer: "bob"))
        XCTAssertEqual(selection.peer, "alice")
    }

    func test_the_caller_picked_during_the_call_becomes_the_users_selection() {
        var selection = InCallSelection()
        _ = selection.callChanged(kind: .incomingRinging, peer: "bob")

        selection.select(peer: "bob")
        XCTAssertFalse(selection.openedByCall)
        XCTAssertNil(selection.callChanged(kind: .ended, peer: "bob"))
        XCTAssertEqual(selection.peer, "bob", "tapping the caller's row keeps the conversation after the call")
    }

    func test_a_call_without_a_peer_opens_nothing() {
        var selection = InCallSelection()
        XCTAssertNil(selection.callChanged(kind: .incomingRinging, peer: ""))
        XCTAssertNil(selection.peer)
    }

    func test_an_answered_call_first_seen_as_answered_opens_the_peer_conversation_for_good() {
        // The ringing went by before the shell could react (a window
        // opened mid-call): the answered call still shows its conversation,
        // and as the user's selection it stays after the call.
        var selection = InCallSelection()

        XCTAssertEqual(selection.callChanged(kind: .active, peer: "bob"), .open(peer: "bob"))
        XCTAssertFalse(selection.openedByCall)
        XCTAssertNil(selection.callChanged(kind: .ended, peer: "bob"))
        XCTAssertEqual(selection.peer, "bob")
    }

    func test_the_idle_state_changes_nothing() {
        var selection = InCallSelection()
        selection.select(peer: "alice")
        XCTAssertNil(selection.callChanged(kind: .idle, peer: ""))
        XCTAssertEqual(selection.peer, "alice")
    }

    func test_a_new_call_after_an_unanswered_one_opens_its_own_conversation() {
        var selection = InCallSelection()
        _ = selection.callChanged(kind: .incomingRinging, peer: "bob")
        _ = selection.callChanged(kind: .ended, peer: "bob")

        XCTAssertEqual(selection.callChanged(kind: .incomingRinging, peer: "carol"), .open(peer: "carol"))
        XCTAssertEqual(selection.peer, "carol")
    }
}
