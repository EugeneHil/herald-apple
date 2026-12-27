// SessionGraphBuild (Plan 4 Task 13 part 2, LNK-39): the construction half
// of the composition root — services, the coordinator assembly (fan-outs
// plus the platform reporting composite) and the view models, then the
// SessionGraph that ties them together. Fail-soft: malformed URLs or an
// unopenable store build no graph (the app stays on onboarding).

import Call
import CallEngine
import CallKitIntegration
import Calls
import Chats
import Conversation
import FileTransfer
import Foundation
import Messaging
import ServerAPI
import Settings
import Signaling

/// The long-lived services one session runs on (no UI objects).
struct GraphServices {
    let apiBase: URL
    let tokens: any TokenStoring
    let transport: PinnedHTTPClient
    let outbox: Outbox
    let store: MessageStore
    let signaling: SignalingClient
    let messaging: MessagingService
    let transfers: TransferCoordinator
    /// The server file endpoint, shared by uploads and downloads.
    let serverFiles: ServerFileTransfer
    /// The files this device received and keeps for opening.
    let receivedFiles: any ReceivedFileStoring
    let engine: DefaultCallEngine
    let users: UsersClient
}

/// UsersClient already matches the Chats search seam point-for-point
/// (`search(prefix:)` over GET /api/v1/users?prefix=…, sorted ≤ 20).
extension UsersClient: @retroactive UserSearching {}

/// The signaling branches the session loops consume (F1, 2026-12-22
/// rehearsal): subscribed synchronously at assembly construction - before
/// the signaling client's connect loop can produce anything - so the
/// connect-time backlog finds its consumers in place. The multiplexer
/// replays state to late branches, never news: a branch subscribed inside
/// start()'s tasks missed every envelope the server pushed during the
/// startup window, which is how the backlog was lost 3/3 on the simulator.
struct SessionSignalingBranches {
    let messaging: AsyncStream<SignalingEvent>
    let transfers: AsyncStream<SignalingEvent>

    /// Subscribes both branches; call synchronously right after the
    /// signaling multiplexer exists, before anything can await.
    static func subscribed(
        to fanout: EventMultiplexer<SignalingEvent>
    ) -> SessionSignalingBranches {
        SessionSignalingBranches(
            messaging: fanout.subscribe(),
            transfers: fanout.subscribe()
        )
    }
}

/// The coordinator's wiring: the fan-outs feeding it and the reporter.
struct CoordinatorAssembly {
    let coordinator: CallCoordinator
    let missedRecorder: MissedCallRecorder
    let split: SignalingEventSplit
    let signalingFanout: EventMultiplexer<SignalingEvent>
    /// The pre-subscribed messaging and transfer signaling branches
    /// SessionGraph.start consumes (F1).
    let signalingBranches: SessionSignalingBranches
    let messagesFanout: EventMultiplexer<Data>
    let statesFanout: EventMultiplexer<Bool>
}

/// The registration-scoped values the view models need at construction.
struct SessionBuildContext {
    let config: SessionConfig
    let configStore: SessionConfigStore
    let deviceId: String
    let defaults: any DefaultsWriting
}

/// The UI wiring over the assembly's streams.
struct GraphFans {
    let callViewModel: CallViewModel
    let chatsViewModel: ChatsViewModel
    let settingsViewModel: SettingsViewModel
    let callStateFanout: EventMultiplexer<CallState>
    let messagingFanout: EventMultiplexer<MessagingEvent>
    let transferFanout: EventMultiplexer<TransferEvent>
}

extension SessionGraph {
    /// Builds the graph, or nil when the environment cannot support a
    /// session (malformed host/port, unopenable store) — the app then stays
    /// on onboarding rather than crashing.
    @MainActor
    static func build(
        config: SessionConfig,
        deviceId: String,
        defaults: any DefaultsWriting,
        configStore: SessionConfigStore,
        makeReporting: @escaping @MainActor (CallCoordinator) -> any CallReporting
    ) async -> SessionGraph? {
        guard let services = await makeServices(config: config, deviceId: deviceId) else {
            return nil
        }
        let context = SessionBuildContext(
            config: config,
            configStore: configStore,
            deviceId: deviceId,
            defaults: defaults
        )
        let assembly = await makeAssembly(services: services, makeReporting: makeReporting)
        let fans = await makeViewModels(services: services, assembly: assembly, context: context)
        let graph = SessionGraph(
            config: config,
            deviceId: deviceId,
            configStore: configStore,
            defaults: defaults,
            engine: services.engine,
            signaling: services.signaling,
            store: services.store,
            outbox: services.outbox,
            messaging: services.messaging,
            transfers: services.transfers,
            fileReceiving: LiveFileReceiving(
                store: services.receivedFiles,
                server: services.serverFiles
            ),
            coordinator: assembly.coordinator,
            chatsViewModel: fans.chatsViewModel,
            settingsViewModel: fans.settingsViewModel,
            callViewModel: fans.callViewModel,
            split: assembly.split,
            signalingBranches: assembly.signalingBranches,
            messagingEventsMultiplexer: fans.messagingFanout,
            transferEventsMultiplexer: fans.transferFanout,
            signalingEventsMultiplexer: assembly.signalingFanout,
            dataChannelMessagesMultiplexer: assembly.messagesFanout,
            dataChannelStatesMultiplexer: assembly.statesFanout
        )
        graph.start(layoutBranch: fans.callStateFanout.subscribe())
        return graph
    }

    /// The long-lived services: transport, outbox, store, signaling,
    /// messaging, transfers and the one engine per app.
    private static func makeServices(
        config: SessionConfig,
        deviceId: String
    ) async -> GraphServices? {
        guard let apiBase = URL(string: "https://\(config.host):\(config.port)"),
              let wsURL = URL(string: "wss://\(config.host):\(config.port)/ws")
        else {
            return nil
        }
        let tokens = LaunchTokenStore.store()
        let transport = PinnedHTTPClient(expectedPin: config.pin)
        let outbox = Outbox()
        // F2: the store lives on disk under Application Support (the
        // ReceivedFileStore.live() location's sibling). An in-memory store
        // empties on every relaunch, and the history cannot be re-fetched:
        // the client syncs only conversations it already has and the
        // server replays only above the delivered watermark.
        // Fail-soft: an unopenable store cannot back chats or messaging.
        guard let store = try? MessageStore(path: messagesStorePath()) else {
            return nil
        }
        let signaling = SignalingClient(
            url: wsURL,
            expectedPin: config.pin,
            user: config.username,
            deviceId: deviceId,
            tokenProvider: { try? await tokens.load() }
        )
        let messaging = MessagingService(
            localUser: config.username,
            store: store,
            outbox: outbox,
            signaling: signaling
        )
        let files = FilesClient(baseURL: apiBase, transport: transport, tokens: tokens)
        let users = UsersClient(baseURL: apiBase, transport: transport, tokens: tokens)
        let serverFiles = ServerFileTransfer(files: files)
        let receivedFiles = ReceivedFileStore.live()
        let transfers = makeTransfers(
            files: serverFiles,
            signaling: signaling,
            outbox: outbox,
            receivedFiles: receivedFiles
        )
        let engine = await makeEngine(apiBase: apiBase, transport: transport, tokens: tokens)
        return GraphServices(
            apiBase: apiBase,
            tokens: tokens,
            transport: transport,
            outbox: outbox,
            store: store,
            signaling: signaling,
            messaging: messaging,
            transfers: transfers,
            serverFiles: serverFiles,
            receivedFiles: receivedFiles,
            engine: engine,
            users: users
        )
    }

    /// The transfer stack over the shared files client (data channel +
    /// server fallback, spec §4.2).
    private static func makeTransfers(
        files: ServerFileTransfer,
        signaling: SignalingClient,
        outbox: Outbox,
        receivedFiles: any ReceivedFileStoring
    ) -> TransferCoordinator {
        TransferCoordinator(
            signaling: signaling,
            recorder: OutboxTransferRecorder(outbox: outbox, signaling: signaling),
            server: files,
            receivedFiles: receivedFiles
        )
    }

    /// The one engine per app; a refused TURN fetch yields an empty relay
    /// list — ICE still works host-to-host, relayed calls degrade
    /// (disclosed).
    private static func makeEngine(
        apiBase: URL,
        transport: PinnedHTTPClient,
        tokens: any TokenStoring
    ) async -> DefaultCallEngine {
        let turn = try? await TurnClient(baseURL: apiBase, transport: transport, tokens: tokens)
            .credentials()
        return DefaultCallEngine(credentials: turn ?? TurnCredentials(
            username: "",
            credential: "",
            ttlSec: 0,
            urls: []
        ))
    }

    /// The coordinator over the fan-outs, the missed-call recorder and the
    /// late-bound platform reporter.
    private static func makeAssembly(
        services: GraphServices,
        makeReporting: @escaping @MainActor (CallCoordinator) -> any CallReporting
    ) async -> CoordinatorAssembly {
        let network = LiveNetworkMonitor()
        let reports = ReportsClient(
            baseURL: services.apiBase,
            transport: services.transport,
            tokens: services.tokens
        )

        // Fan the single-consumer signaling stream: the ForegroundWebSocket
        // split (coordinator copy + invite source) and the transfers branch.
        let signalingFanout = await EventMultiplexer(services.signaling.events)
        let split = ForegroundWebSocketSource.split(signalingFanout.subscribe())
        // F1: the messaging and transfer branches subscribe here,
        // synchronously - creating the multiplexer starts the client's
        // connect loop, and a branch that arrives later only sees news
        // published from then on. The server pushes the undelivered
        // backlog right at connect, so the branches must already be in
        // place before any await can let the connection establish.
        let signalingBranches = SessionSignalingBranches.subscribed(to: signalingFanout)

        // The data-channel split: the coordinator reads branches through the
        // decorator; the transfers pump reads its own branches.
        let messagesFanout = EventMultiplexer(services.engine.dataChannelMessages)
        let statesFanout = EventMultiplexer(services.engine.dataChannelStates)
        let splitEngine = SplitDataChannelEngine(
            inner: services.engine,
            messages: messagesFanout.subscribe(),
            states: statesFanout.subscribe()
        )

        let missedRecorder = MissedCallRecorder()
        let coordinator = CallCoordinator(
            signaling: services.signaling,
            signalingEvents: split.events,
            engine: splitEngine,
            reporting: missedRecorder,
            source: split.source,
            network: network,
            uploader: ReportsUploader(client: reports)
        )
        let reporting = makeReporting(coordinator)
        missedRecorder.setPrimary(reporting)

        return CoordinatorAssembly(
            coordinator: coordinator,
            missedRecorder: missedRecorder,
            split: split,
            signalingFanout: signalingFanout,
            signalingBranches: signalingBranches,
            messagesFanout: messagesFanout,
            statesFanout: statesFanout
        )
    }

    /// The UI wiring over the call-state, messaging-events and
    /// transfer-events fan-outs; the missed-call stream maps into the
    /// chats stream.
    private static func makeViewModels(
        services: GraphServices,
        assembly: CoordinatorAssembly,
        context: SessionBuildContext
    ) async -> GraphFans {
        // The fan-outs: every view model subscribes a fresh branch per
        // start() (stop/start cycles must not strand it on a finished
        // one-shot stream — the LNK-41 rehearsal finding).
        let callStateFanout = EventMultiplexer(assembly.coordinator.callState)
        let coordinatorStatsFanout = EventMultiplexer(assembly.coordinator.stats)
        let callViewModel = CallViewModel(
            coordinator: assembly.coordinator,
            defaults: context.defaults,
            stateStream: { callStateFanout.subscribe() },
            statsStream: { coordinatorStatsFanout.subscribe() }
        )
        // The connection state is state, not news: a view model that starts
        // after a disconnect (a conversation opened while offline, the chats
        // screen resumed after one) begins from the current state.
        let messagingFanout = await EventMultiplexer(
            services.messaging.events,
            replayLatestWhere: Self.isConnectionState
        )
        let missedFanout = EventMultiplexer(fanoutMap(assembly.missedRecorder.calls) { notice in
            MissedCallEvent(peer: notice.peer, ts: notice.ts)
        })
        let chatsViewModel = ChatsViewModel(
            localUser: context.config.username,
            store: services.store,
            events: { messagingFanout.subscribe() },
            missedCalls: { missedFanout.subscribe() },
            users: services.users
        )
        let settingsViewModel = SettingsViewModel(
            configStore: context.configStore,
            defaults: context.defaults,
            deviceId: context.deviceId,
            events: { messagingFanout.subscribe() }
        )
        let transferFanout = await EventMultiplexer(services.transfers.events)

        return GraphFans(
            callViewModel: callViewModel,
            chatsViewModel: chatsViewModel,
            settingsViewModel: settingsViewModel,
            callStateFanout: callStateFanout,
            messagingFanout: messagingFanout,
            transferFanout: transferFanout
        )
    }

    /// The messaging event that carries state rather than news: the
    /// connection lifecycle behind the offline banners (spec 4.7).
    private nonisolated static func isConnectionState(_ event: MessagingEvent) -> Bool {
        if case .connectionChanged = event {
            return true
        }
        return false
    }

    /// The on-disk message store's location (F2): Application Support's
    /// Herald directory — the ReceivedFileStore.live() directory's
    /// sibling — falling back to a temporary directory when the sandbox
    /// provides none. The directory is created on demand.
    private static func messagesStorePath() -> String {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let directory = support.appendingPathComponent("Herald", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("messages.sqlite3", isDirectory: false).path
    }
}
