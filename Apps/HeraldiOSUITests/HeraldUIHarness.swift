// Shared driving code of the iOS UI-test scenarios: the run environment the
// orchestrator (Scripts/ui-rehearsal.sh) passes through the test-runner
// environment, the real onboarding, the conversation opener and the
// post-mortem helpers. Scenario files hold their assertions only.

import XCTest

@MainActor
enum HeraldUIHarness {
    enum Environment {
        static var inviteLink: String? {
            ProcessInfo.processInfo.environment["HERALD_INVITE_LINK"]
        }

        static var username: String? {
            ProcessInfo.processInfo.environment["HERALD_USERNAME"]
        }

        static var peer: String? {
            ProcessInfo.processInfo.environment["HERALD_PEER"]
        }

        static var backlogMarker: String {
            ProcessInfo.processInfo.environment["HERALD_BACKLOG_MARKER"] ?? "ui-rehearsal"
        }

        /// The dialogue scenario's per-run marker: every message the
        /// scenario sends or expects derives from it (the server stores a
        /// send idempotently by client id, so a rerun with the same marker
        /// would replay as already-stored and deliver nothing).
        static var dialogueMarker: String? {
            ProcessInfo.processInfo.environment["HERALD_DIALOGUE_MARKER"]
        }

        /// Where the dialogue scenario runs its peer steps (Scripts/ui-peer.py
        /// serve, started by the orchestrator on the host's loopback).
        static var peerToolURL: URL? {
            ProcessInfo.processInfo.environment["HERALD_PEER_URL"].flatMap(URL.init(string:))
        }
    }

    /// The invite link and username, or a skip: no run minted an invite.
    static func requireRegistrationEnvironment() throws -> (link: String, user: String) {
        guard let link = Environment.inviteLink, !link.isEmpty,
              let user = Environment.username, !user.isEmpty
        else {
            throw XCTSkip("no invite minted for this run - run Scripts/ui-rehearsal.sh")
        }
        return (link, user)
    }

    /// The peer's name, or a skip: no run minted a peer.
    static func requirePeer() throws -> String {
        guard let peer = Environment.peer, !peer.isEmpty else {
            throw XCTSkip("no peer named for this run - run Scripts/ui-rehearsal.sh")
        }
        return peer
    }

    @discardableResult
    static func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        return app
    }

    /// Drives the real onboarding: paste the invite, continue, pick the
    /// username, register — then wait for the chats screen.
    static func registerAndReachChats(_ app: XCUIApplication, link: String, user: String) {
        let inviteField = app.textFields["herald://join?…"]
        XCTAssertTrue(inviteField.waitForExistence(timeout: 15), "onboarding shows the invite field")
        inviteField.tap()
        inviteField.typeText(link)
        app.buttons["Continue"].tap()

        let usernameField = app.textFields["username"]
        XCTAssertTrue(usernameField.waitForExistence(timeout: 15), "a valid invite leads to the username step")
        usernameField.tap()
        usernameField.typeText(user)
        app.buttons["Register"].tap()

        let chats = app.textFields["Find a user…"]
        XCTAssertTrue(chats.waitForExistence(timeout: 25), "registration lands on the chats screen")
    }

    /// Opens the conversation with the peer through the real user search.
    static func openConversation(_ app: XCUIApplication, peer: String) {
        let search = app.textFields["Find a user…"]
        XCTAssertTrue(search.waitForExistence(timeout: 15), "the chats screen shows the search field")
        search.tap()
        search.typeText(peer)
        // The result row's element type is not stable across builds (seen as a
        // StaticText and as a Button with the same label), so match on the name.
        let namedPeer = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", peer))
        let peerRow = namedPeer.firstMatch
        XCTAssertTrue(peerRow.waitForExistence(timeout: 15), "the search finds the peer")
        peerRow.tap()
    }

    /// The conversation screen as the test saw it, for a post-mortem.
    static func attachConversationScreen(_ testCase: XCTestCase, _ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        testCase.add(attachment)
        print("UI-TEST-SCREEN \(XCUIApplication().debugDescription)")
    }
}
