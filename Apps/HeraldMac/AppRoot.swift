// AppRoot (Plan 4 Task 13 part 2, LNK-39): the macOS composition root.
// The app builds exactly one session graph (one DefaultCallEngine, one
// SignalingClient, one CallCoordinator) per registered session — every
// dependency injected by initializer, no container, no try!/force unwraps.
// Reporting goes through MacCallPresenter (incoming-call window +
// notifications, spec §4.3) — there is no CallKit and no AVAudioSession on
// macOS, so the audio-route surface is absent by platform design.
// During a call the window keeps its shell: the chats list and the
// conversation become sidebars around the call (spec §4.7; the layout
// rules live in MacShellLayout, the panes in InCallPanes).

import Call
import CallEngine
import CallKitIntegration
import Calls
import Chats
import Conversation
import DesignSystem
import Onboarding
import ServerAPI
import Settings
import SwiftUI

@main
struct HeraldMacApp: App {
    @State private var root = RootState()

    var body: some Scene {
        WindowGroup {
            RootView(root: root)
                .frame(minWidth: 640, minHeight: 480)
        }
    }
}

/// The app's root state: onboarding or the composed session.
@MainActor
@Observable
final class RootState {
    enum Phase: Equatable {
        case onboarding
        case chats
    }

    /// The launched app's instance — the launch smoke test reads it (the
    /// test host runs in the app's process).
    static var shared: RootState?

    private(set) var phase: Phase = .onboarding
    private(set) var onboarding: OnboardingViewModel?
    private(set) var graph: SessionGraph?
    private(set) var conversationViewModel: ConversationViewModel?
    /// The selection's part in the in-call rules: which conversation the
    /// sidebar holds as a call starts, is answered and ends (spec §4.7).
    private var callSelection = InCallSelection()

    private let inviteBox = InvitePinBox()
    /// The session's defaults: the user's real ones, or a process-private
    /// store under a test host (the smoke session must never reach the
    /// user's defaults — see LaunchDefaults).
    let defaults: any DefaultsWriting = LaunchDefaults.store(
        isRunningUnderTestHost: RootState.isRunningUnderTestHost
    )

    private var configStore: SessionConfigStore {
        SessionConfigStore(defaults: defaults)
    }

    init() {
        Self.shared = self
        if Self.isRunningUnderTestHost {
            Self.seedTestSession(defaults: defaults)
        }
    }

    static var isRunningUnderTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// The smoke-test session: a synthetic config (an unroutable host — the
    /// signaling client's background reconnect loop is harmless) so the
    /// test host boots straight to the chats screen.
    static func seedTestSession(defaults: any DefaultsWriting) {
        let store = SessionConfigStore(defaults: defaults)
        try? store.persist(SessionConfig(
            host: "smoke.herald.test",
            port: 443,
            pin: "c21va2Rldg==",
            username: "smoke-user"
        ))
        store.persistDeviceId(42)
    }

    /// Builds the session graph when a config + device id exist. Safe to
    /// call again; a failed build (malformed config, unopenable store)
    /// leaves the app on onboarding.
    func bootstrap() async {
        guard graph == nil, phase == .onboarding else { return }
        guard let config = configStore.load(), let deviceId = configStore.loadDeviceId() else {
            onboarding = makeOnboarding()
            return
        }
        graph = await SessionGraph.build(
            config: config,
            deviceId: deviceId,
            defaults: defaults,
            configStore: configStore,
            makeReporting: makePlatformReporting
        )
        if graph != nil {
            phase = .chats
        } else {
            onboarding = makeOnboarding()
        }
    }

    /// Registration succeeded: rebuild the graph from the fresh config.
    func registered() async {
        onboarding = nil
        await bootstrap()
    }

    private func makeOnboarding() -> OnboardingViewModel {
        OnboardingViewModel(
            register: RegisterService(transport: InvitePinnedTransport(box: inviteBox)),
            tokens: LaunchTokenStore.store(isRunningUnderTestHost: RootState.isRunningUnderTestHost),
            configStore: configStore
        )
    }

    /// The onboarding view model parsed an invite: its pin becomes the
    /// bootstrap transport's trust anchor.
    func noteInviteParsed() {
        inviteBox.set(onboarding?.parsedInvite?.pin)
    }

    /// The selected conversation's peer; nil when the chats list is what
    /// the window shows.
    var selectedPeer: String? {
        callSelection.peer
    }

    func select(peer: String) {
        callSelection.select(peer: peer)
        showConversation(peer: peer)
    }

    func deselect() {
        conversationViewModel = nil
        callSelection.deselect()
    }

    /// Hands the newest call layout over (the root view's change hook). A
    /// call that starts with no conversation open shows the caller's in
    /// its sidebar; an answered call leaves it open, an unanswered one
    /// closes it (InCallSelection's rules).
    func callLayoutChanged(_ layout: CallLayoutState) {
        switch callSelection.callChanged(kind: layout.kind, peer: layout.peer) {
        case let .open(peer):
            showConversation(peer: peer)
        case .close:
            deselect()
        case nil:
            break
        }
    }

    private func showConversation(peer: String) {
        guard let graph else { return }
        conversationViewModel = graph.makeConversationViewModel(peer: peer)
    }
}

struct RootView: View {
    let root: RootState
    @State private var settingsPresented = false
    /// The sidebars asked for beside a call (spec §4.7); they keep the
    /// user's toggles from one call to the next.
    @State private var sidebars = InCallSidebars()

    var body: some View {
        Group {
            if let graph = root.graph, root.phase == .chats {
                if graph.callLayout.showsCallScreen {
                    inCallShell(graph)
                } else if let conversation = root.conversationViewModel {
                    conversationView(conversation)
                } else {
                    chatsView(graph)
                }
            } else if let onboarding = root.onboarding {
                onboardingView(onboarding)
            } else {
                // The pre-bootstrap frame (and the failed-build frame).
                Text("Herald")
            }
        }
        .task {
            await root.bootstrap()
        }
        .onChange(of: root.graph?.callLayout.kind) { _, _ in
            // The call's effect on the selection: which conversation the
            // sidebar shows (spec §4.7).
            if let layout = root.graph?.callLayout {
                root.callLayoutChanged(layout)
            }
        }
    }

    /// The window during a call (spec §4.7): the chats sidebar, the call,
    /// the conversation sidebar — MacShellLayout sizes them for the
    /// window's width.
    private func inCallShell(_ graph: SessionGraph) -> some View {
        GeometryReader { proxy in
            let conversation = root.conversationViewModel
            let layout = sidebars.layout(width: proxy.size.width, hasConversation: conversation != nil)
            InCallPanes(
                layout: layout,
                conversationTitle: root.selectedPeer,
                onToggle: { sidebars.toggle($0, shown: !layout.shows($0)) },
                chats: chatsView(graph, selectedPeer: root.selectedPeer),
                call: CallScreen(viewModel: graph.callViewModel),
                conversation: conversationSidebar(conversation)
            )
        }
        .onChange(of: root.selectedPeer) { _, _ in
            // A conversation picked from the list during the call: its
            // sidebar is the one to show where only one of them fits.
            sidebars.prefer(.conversation)
        }
    }

    private func chatsView(_ graph: SessionGraph, selectedPeer: String? = nil) -> some View {
        var chats = ChatsView(viewModel: graph.chatsViewModel)
        chats.onSelect = { peer in root.select(peer: peer) }
        chats.selectedPeer = selectedPeer
        return chats
            .safeAreaInset(edge: .top) {
                HStack {
                    Spacer()
                    Button {
                        settingsPresented = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Settings")
                    .padding(HRLTokens.Spacing.s12)
                }
            }
            .sheet(isPresented: $settingsPresented) {
                SettingsView(viewModel: graph.settingsViewModel)
            }
    }

    private func conversationView(_ conversation: ConversationViewModel) -> some View {
        VStack(spacing: 0) {
            Button {
                root.deselect()
            } label: {
                Label("Back", systemImage: "chevron.left")
                    .padding(HRLTokens.Spacing.s12)
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
            ConversationView(viewModel: conversation)
        }
    }

    /// The conversation pane of a call: titled by the layout, without a
    /// Back button (the chats list is one toggle away). A new identity per
    /// selection — a view keeps the view model it was created with, so a
    /// row tapped while the pane stays on screen must replace it.
    @ViewBuilder
    private func conversationSidebar(_ conversation: ConversationViewModel?) -> some View {
        if let conversation {
            ConversationView(viewModel: conversation)
                .id(root.selectedPeer)
        }
    }

    private func onboardingView(_ onboarding: OnboardingViewModel) -> some View {
        OnboardingView(viewModel: onboarding)
            .onChange(of: onboarding.phase) { _, phase in
                // The invite's pin arms the bootstrap transport the moment
                // the link parses; registration success composes the app.
                root.noteInviteParsed()
                if phase == .registered {
                    Task { await root.registered() }
                }
            }
    }
}
