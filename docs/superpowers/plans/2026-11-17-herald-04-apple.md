# Herald Apple Implementation Plan (Plan 4 of 4)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the `herald-apple` workspace — the iOS and macOS apps: Tuist project wired to the C++17 core, signaling and API clients on the server's wire contract, messaging with local storage and offline send, calls driven by the core state machine through WebRTC with CallKit, file transfer in-call (P2P) and via the server, the design system, and the v0.1 end-to-end acceptance run.

**Architecture:** One Tuist workspace, every module a framework with its own test target, built for iOS and macOS unless noted (spec §4.3). The `herald-core` submodule is built by a CMake script into a static library that only `CoreBridge` (Objective-C++, the single Swift↔C++ seam) links; everything above is Swift. DI via protocols and initializer injection, a composition root per app. Callback/delegate Apple APIs (WebRTC, CallKit, `URLSessionWebSocketTask`, `NWPathMonitor`, `AVAudioSession`) are wrapped once at the boundary into `AsyncStream`s (spec §7); where an API demands a synchronous answer (CallKit actions), the boundary adapter does exactly that and nothing more.

**Tech Stack:** Swift 6 language mode (strict concurrency `complete`), SwiftUI, Tuist 4.212.0 via mise, Xcode 27, `stasel/WebRTC` 155.0.0 (SPM binary, exact pin), GRDB (pinned), `URLSession`/`URLSessionWebSocketTask`, CallKit, `AVAudioSession`, XCTest; `herald-core` C++17 via submodule + CMake; SwiftLint `--strict` + SwiftFormat `--lint`.

**Spec:** `docs/superpowers/specs/2026-10-25-herald-design.md` (§2 goals, §3 constraints, §4.3 modules, §4.4 WebRTC, §4.5 endpoints, §4.6 TURN, §4.7 UI, §4.8 design system, §7 quality gates, §10 acceptance).

**Plan series:** 1 Foundation (done) → 2 herald-core (done) → 3 herald-server (done) → **4 herald-apple (this)**.

**Tickets:** this plan document is LNK-26; Tasks 1–15 are LNK-27…LNK-41.

## Global Constraints

- Platforms iOS 18+ / macOS 15+ (spec §3). Swift 6 language mode, strict concurrency `complete`, warnings are errors; Swift Concurrency only — no GCD, `OperationQueue`, Combine or completion handlers in our code (spec §7). SwiftLint `--strict` and SwiftFormat `--lint` gate every PR.
- Tuist 4.212.0 pinned via mise (`.mise.toml`), Xcode 27 (ADR-0001 spike-proven). No new dependency without an ADR; versions pinned exactly. New here: `stasel/WebRTC` 155.0.0 (SPM binary, exact pin + binary-artifact checksum recorded — closes ADR-0001's "not recorded"), GRDB, Tuist → ADR-0004.
- `herald-core` as submodule `external/herald-core` pinned to tag `v0.1.0` (same pattern as herald-server, ADR-0002/0003 dependency set comes with it).
- Wire contract (spec §4.2, §4.5 + herald-server README "Wire contract notes"): JSON envelopes ≤ 64 KiB (SDP ≤ 32 KiB), lowercase hex digests everywhere; SPKI pin = `base64(SHA-256(SPKI DER))`; endpoints `POST /api/v1/register`, `GET /ws` (`Authorization: Bearer`), `GET /api/v1/turn`, `PUT /api/v1/files` / `GET /api/v1/files/{id}`, `POST /api/v1/calls/{callId}/report`, `GET /api/v1/users?prefix=`; register replies `201 {"user","device","token"}`; TURN reply `{"username","credential","ttlSec","urls"}` (REST scheme, spec §4.6); invite link `herald://join?host=…&port=…&pin=…&code=…`.
- TDD: the failing test is written and watched first (CLAUDE.md). Coverage gate: ≥ 80 % lines of Swift logic — view models, coordinators, repositories, adaptation policy, stats derivation (spec §7).
- Secrets (spec §6): the device token lives only in the Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, not synchronizable); the SPKI pin must come from the invite link — no trust-on-first-use; never log tokens, invite codes, `Authorization`, message bodies, SDP or ICE credentials; no certificate/key files committed (the guard hook blocks `*.cer`/`*.pem` — test KATs embed public DER bytes as source constants, never keys).
- Free Personal Team signing only (spec §3): no PushKit/APNs; incoming calls reach the iPhone only while the app holds its WebSocket — the `IncomingCallSource` abstraction (spec §2) keeps PushKit pluggable; `voip` background mode next to `audio` is declared (spike-proven, ADR-0001); profiles expire after 7 days and are refreshed by rebuilding.
- Scope cuts applied (spec §1 order + repo reality): adaptation beyond the cellular/Low-Data-Mode bitrate cap (cut #3, spec); Mac ↔ Mac calls as a tested scenario (cut #4, spec); app-side device management (no client-facing devices endpoint exists in herald-server v0.1 — management stays CLI); H.264 hardware path and QR scanning are cut candidates below.
- Branches `feature/LNK-<n>-<slug>` → PR to `develop`; Conventional Commits; never commit to `main`/`develop`; repository text in English; anything on the VPS or the owner's iPhone happens only with the owner (Plan 1 Global Constraints).

## Review Focus

1. Hostile invite links and registration responses — malformed `herald://join` (missing pin, missing code, bad port, junk host), unexpected register bodies (malformed 201 JSON, wrong types) — rejected with typed errors before any network call or without crashing; username validated client-side exactly like the server. *(Task 5: `test_invite_link_without_pin_rejected`, `test_invite_link_missing_code_rejected`, `test_register_unexpected_response_is_error`)*
2. Hostile server envelopes on the wire — oversized frames (> 64 KiB), malformed JSON, unknown `type`, `v` mismatch — surfaced as errors or reconnects, never a crash, never reaching view models or the call coordinator raw. *(Task 2: `test_envelope_errors_carry_paths`; Task 4: `test_malformed_envelope_surfaces_error`, `test_oversized_frame_surfaces_error`, `test_unsupported_version_surfaces_error`)*
3. Duplicates, late messages and crossed calls on the client — duplicate `msg.deliver` ids, a second accept, glare (the lexicographically smaller `callId` survives), events for another call — no message duplicated or lost, exactly one call survives. *(Task 6: `test_duplicate_deliver_ignored`, `test_append_is_idempotent_by_id`; Task 9: `test_crossed_calls_smaller_id_survives`, `test_events_for_other_call_ignored`)*
4. Corrupt, duplicated or gapped file chunks and downloads — bit-flipped chunk, missing chunk, digest mismatch on a server download — integrity fails loudly, resume continues from the last acknowledged chunk, nothing silently accepted. *(Task 11: `test_corrupt_chunk_fails_sha256_loudly`, `test_missing_chunk_never_completes`, `test_download_verifies_digest`)*
5. Secret and pin hygiene under failure — a pin mismatch fails closed (no fallback, no TOFU), the device token never lands in `UserDefaults` or logs, `Authorization` never logged, SDP/ICE credentials never logged. *(Task 4: `test_pin_mismatch_fails_closed`; Task 5: `test_token_never_written_to_defaults`, `test_http_client_never_logs_authorization`)*

---

### Task 1: Workspace skeleton, toolchain pins, herald-core integration, ADR-0004 (LNK-27)

**Files:**
- Create: `.mise.toml`, `Workspace.swift`, `Project.swift`, `.swiftlint.yml`, `.swiftformat`, `Scripts/build-core.sh`, `Scripts/ci-local.sh`, `Modules/CoreBridge/Sources/LKEnvelope.{h,m}`, minimal app stubs `Apps/HeraldiOS/`, `Apps/HeraldMac/`
- Create: `docs/adr/0004-apple-dependencies.md`
- Test: `Modules/CoreBridge/Tests/` (iOS-simulator and macOS test targets)
- Modify: `README.md` (skeleton note), `CLAUDE.md` (stack section appended), `.gitmodules` (submodule add), `.gitignore` (nothing new — `Derived/` already covered)

**Interfaces:**
- Produces: mise pin `tuist = "4.212.0"`; Tuist workspace `Herald` with app targets `HeraldiOS` (iOS 18) and `HeraldMac` (macOS 15), bundle IDs `io.github.eugenehil.herald` / `io.github.eugenehil.herald.mac`, automatic signing with the owner's Personal Team (as in the spike); framework targets `CoreBridge` and per-module test targets (added by later tasks); Swift 6 + strict concurrency `complete` + warnings-as-errors on every target.
- `Scripts/build-core.sh <destination>` — configures and builds `external/herald-core` (git submodule, tag `v0.1.0`) with CMake for `macosx` / `iphoneos` / `iphonesimulator` (explicit `-DCMAKE_OSX_SYSROOT`/`-DCMAKE_OSX_ARCHITECTURES`, arm64) into `Derived/core/<destination>/libherald_core.a`; wired as a Tuist pre-build action on `CoreBridge`; `CoreBridge` links the static library with header search path `external/herald-core/include`. Decision (xcframework alternative rejected: three-platform artifact assembly with no benefit over two apps) recorded in ADR-0004.
- ADR-0004 `docs/adr/0004-apple-dependencies.md` — Context (what the apps need beyond core: WebRTC binary, SQLite access, Tuist build system); Decision: `stasel/WebRTC` 155.0.0 (SPM binary target, revision `44f36788…`, exact pin + binary-artifact checksum read from the pinned revision's `Package.swift` — closes the gap ADR-0001 left), GRDB (latest stable, pinned exactly, verified in this step), Tuist 4.212.0 via mise, core consumption via pre-build script + static library; Consequences: upgrades via PR + ADR note.
- `Scripts/ci-local.sh` — SwiftFormat `--lint`, SwiftLint `--strict`, `tuist generate` + test both platforms (extendable by Task 14 with coverage).

- [x] **Step 1: Write the failing smoke test** — `Modules/CoreBridge/Tests/CoreBridgeSmokeTests.swift`: `test_envelope_roundtrip_through_core_bridge` (parse the spec §4.2 example envelope `{"v":1,"type":"call.offer",…}` through `LKEnvelope`, assert fields, serialize, parse again, assert equality); one test target per platform.
- [ ] **Step 2: Run** — `mise exec -- tuist generate` then test the CoreBridge schemes (iOS simulator + macOS) → Expected: FAIL (no workspace/targets).
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement the skeleton** — `git submodule add https://github.com/EugeneHil/herald-core.git external/herald-core`, checkout `v0.1.0`; `.mise.toml`; `Workspace.swift` + `Project.swift` (apps boot to a placeholder SwiftUI screen; `CoreBridge` with the minimal `LKEnvelope` wrapper; SPM packages WebRTC 155.0.0 exact + GRDB declared now, unused until their tasks); `Scripts/build-core.sh`; lint configs.
  - As shipped: Submodule pinned at tag v0.1.0 then; today external/herald-core is pinned to a herald-core develop commit (re-pinned in #34, #39 and #45); the current pin is the "Core" bullet in `CLAUDE.md`.
- [x] **Step 4: Run** — both CoreBridge test targets PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Write ADR-0004** and append the stack section to `CLAUDE.md` (tuist commands, `Scripts/build-core.sh`, submodule update, lint, ADR-0004 pointer).
- [x] **Step 6: Commit and PR** — branch `feature/LNK-27-workspace-core`; `git add -A && git commit -m "build: Tuist workspace with herald-core submodule and pinned dependencies"`; PR to `develop`.
  - As shipped: Subject uses the pre-rename "linko" naming.

### Task 2: CoreBridge complete — state machine, chunking, sync helpers (LNK-28)

**Files:**
- Create: `Modules/CoreBridge/Sources/LKCallStateMachine.{h,m}`, `LKFileTransfer.{h,m}`, `LKConversationHistory.{h,m}`, `LKMessages.{h,m}`, `LKTypes.h`
- Modify: `Project.swift` (test target wiring only)
- Test: `Modules/CoreBridge/Tests/`

**Interfaces:**
- Consumes: core headers via Objective-C++ — `parseEnvelope`/`serialize`/`ParseResult`, `applyEvent`/`CallState`/`CallEvent`/`Effect` and `kRingTimeoutMs`/`kConnectTimeoutMs`/`kReconnectTimeoutMs`, `frameChunk`/`parseChunkFrame`/`Reassembler`/`AckTracker`/`makeManifest`, `ConversationHistory`, `MessageRecord`, `kType*` constants.
- Produces (Objective-C types visible to Swift; the only Obj-C++ surface in the repo): `LKEnvelope {v, type, id, ts, bodyJSON}` + `LKParseResult {envelope?, errors [{path, message}], unsupportedVersion}` · `LKCallStateMachine` — value wrapper with `state {kind, callId, peer, video, endReason}` and `apply(event: LKCallEvent) -> [LKEffect]` (`effect {kind, messageType, timeoutMs}`) · `LKFileManifest` + `LKFileChunker` (framing), `LKFileReassembler` (`addChunk → accepted/duplicate/unexpected`, `takeIfCompleteAndValid`), `LKAckTracker` · `LKConversationHistory` — `add`, `afterSeq`, `hasGapAfter`, `markDelivered`, `markRead`, `receiptFor` · `LKMessageRecord` + typed body accessors for `msg.*`/`call.*`/`file.*`/`session.*` bodies · `LKTypes` — all `kType*` names as `static let`. Every C++ error path returns nil/error values; no C++ exception ever crosses the boundary.

- [x] **Step 1: Write the failing tests** (the boundary re-proves the core contracts end-to-end): `test_envelope_errors_carry_paths` (`body.sdp: missing` surfaces as path + message), `test_unsupported_version_flagged`, `test_outgoing_happy_path_effects` (LocalInvite → SendMessage call.invite + StartTimer ring), `test_glare_smaller_call_id_survives`, `test_no_effects_after_ended`, `test_events_for_other_call_ignored`, `test_chunk_framing_roundtrip`, `test_reassembler_corrupt_payload_fails`, `test_ack_tracker_resume_point`, `test_history_orders_by_seq`, `test_history_receipts_never_regress`, `test_history_gap_detected`.
- [x] **Step 2: Run** — CoreBridge test targets → Expected: FAIL (headers missing).
- [x] **Step 3: Implement** — thin Obj-C++ wrappers, total conversions only; no business logic here (the machine's semantics stay in core, exhaustively tested there).
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-28-core-bridge`; `feat: complete CoreBridge over core state machine, chunking and sync`.

### Task 3: DesignSystem — generated tokens and components (LNK-29)

**Files:**
- Create: `Modules/DesignSystem/Sources/Tokens.swift` (generated, committed), `Avatar.swift`, `ChatRow.swift`, `MessageBubble.swift`, `FileBubble.swift`, `ReceiptLabel.swift`, `CallControlsTray.swift`, `CallControlButton.swift`, `StatsOverlay.swift`, `Banner.swift`, `LKButton.swift` — each with `#Preview` in light and dark
- Create: `Scripts/check-tokens.sh`
- Test: `Modules/DesignSystem/Tests/`

**Interfaces:**
- Consumes: `external/herald-core/design-tokens/tokens.json` + its stdlib generator (`generate.py --swift-out PATH --check`).
- Produces: `enum Tokens` (generated — `Colors.Light/Dark`, `Spacing`, `Radii`, `ControlSizes`, `Typography`) committed at `Modules/DesignSystem/Sources/Tokens.swift`; the ten SwiftUI components above; the call-controls tray honors spec §4.7 rules — ≥ 24 pt buttons, ≥ 8 pt gaps, ≥ 12 pt from screen edges and above the home indicator — driven by `Tokens.ControlSizes`.
- Honest UI testing (no snapshot dependency): geometry/token unit tests + render-smoke tests that build each component in both color schemes on the simulator and assert non-zero layout.

- [x] **Step 1: Write the failing tests** — `test_generated_tokens_fresh` (runs `Scripts/check-tokens.sh`: `python3 external/herald-core/design-tokens/generate.py --swift-out Modules/DesignSystem/Sources/Tokens.swift --check`), `test_tray_rules_match_tokens` (ControlSizes ≥ 24 / gap ≥ 8 / edge ≥ 12), `test_every_component_renders_light_and_dark` (one entry per component name — a list is the contract: Avatar, ChatRow, MessageBubble, FileBubble, ReceiptLabel, CallControlsTray, CallControlButton, StatsOverlay, Banner, LKButton).
  - As shipped: The freshness test runs Scripts/check-tokens.sh only under canImport(AppKit); on the iOS simulator it throws XCTSkip.
- [x] **Step 2: Run** → Expected: FAIL (no Tokens.swift, no components).
- [x] **Step 3: Implement** — generate `Tokens.swift` from the submodule (committed), implement components against tokens only (no hard-coded colors/sizes).
  - As shipped: Previews set the scheme via .environment(\.colorScheme); the .colorScheme preview trait is gone from the Xcode 27 SDK.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green (it now includes the token check).
  - As shipped: iOS simulator 3 tests with 1 skip (the freshness test); macOS 3/3.
- [x] **Step 5: Commit** — branch `feature/LNK-29-design-system`; `feat: design system with generated tokens and call controls tray`.

### Task 4: Signaling — WSS client, SPKI pinning, heartbeat, reconnect (LNK-30)

**Files:**
- Create: `Modules/Signaling/Sources/SignalingClient.swift`, `SPKIPinValidator.swift`, `ReconnectPolicy.swift`, `SignalingEvent.swift`
- Test: `Modules/Signaling/Tests/`

**Interfaces:**
- Consumes: `URLSessionWebSocketTask` (wrapped once behind an internal `WebSocketSession` protocol seam so tests inject a fake), CoreBridge `LKEnvelope`/`LKTypes`, CryptoKit SHA-256.
- Produces: `actor SignalingClient` — `init(url: URL, expectedPin: String, tokenProvider: @Sendable () async -> String?)`; `func send(_ envelope: LKEnvelope) async throws`; `var events: AsyncStream<SignalingEvent>` where `SignalingEvent = .connected | .disconnected(code: Int) | .envelope(LKEnvelope) | .error(SignalingError)`; sends `session.hello{user, device}` right after connect (server answers hello mismatch with an error + close 4003); heartbeat `session.ping` every 60 s (server idle timeout is 300 s), pong timing out → treated as disconnect; reconnect with jittered exponential backoff (base 1 s, cap 30 s, full jitter) until cancelled; malformed or oversized (> `LKMaxEnvelopeBytes`) server frames surface as `.error`, the socket stays until the server closes it.
- `SPKIPinValidator` — `URLSessionDelegate` TLS challenge handler: leaf-certificate SPKI DER → SHA-256 → base64 → compare with the expected pin; mismatch (or no pin) → fail closed (`CancelAuthenticationChallenge`), never a fallback, never trust-on-first-use.
- `ReconnectPolicy` — pure `nextDelay(attempt: Int, random: Double) -> Duration` (testable without clocks).

- [x] **Step 1: Write the failing tests** — `test_spki_pin_matches_known_answer` (a small self-signed test certificate embedded as public DER bytes in a source constant — no key material — with its pin precomputed once via `openssl x509` and hardcoded as the expected value), `test_pin_mismatch_fails_closed`, `test_hello_sent_after_connect`, `test_ping_sent_periodically` (injected clock), `test_pong_timeout_treated_as_disconnect`, `test_reconnect_backoff_jittered_and_capped` (injected random), `test_malformed_envelope_surfaces_error`, `test_oversized_frame_surfaces_error`, `test_unsupported_version_surfaces_error`, `test_send_uses_bearer_token` (fake session asserts the `Authorization` header, and that the header value never appears in logs — Review Focus 5).
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — delegate/`URLSessionWebSocketTask` callbacks wrapped once into `AsyncStream`s; logging via `Logger` (subsystem `io.github.eugenehil.herald`) that never emits tokens, SDP or ICE credentials (spec §4.3).
  - As shipped: URLSessionWebSocketTask is wrapped in an extra file, Modules/Signaling/Sources/RealWebSocketSession.swift.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-30-signaling`; `feat: signaling client with SPKI pinning, heartbeat and backoff reconnect`.

### Task 5: Server API client, invite link, Keychain token store (LNK-31)

**Files:**
- Create: `Modules/ServerAPI/Sources/PinnedHTTPClient.swift`, `InviteLink.swift`, `RegisterService.swift`, `UsersClient.swift`, `TurnClient.swift`, `KeychainTokenStore.swift`, `SessionConfig.swift`
- Test: `Modules/ServerAPI/Tests/`

**Interfaces:**
- Consumes: `SPKIPinValidator` (Signaling, Task 4); wire shapes pinned in Global Constraints.
- Produces: `struct InviteLink {host, port, pin, code}` — `InviteLink.parse(String) -> Result<InviteLink, InviteLinkError>`; unknown query parameters ignored, but `pin` and `code` are mandatory and `port` must parse — **no TOFU**: a link without `pin` is rejected. `RegisterService.register(link, username) async throws -> Session {user, deviceId, token}` — client-side username validation mirrors the server (1–32 chars of `[a-z0-9_.-]`, rejected before any network call); server error JSON `{"error": …}` mapped to typed `RegisterError` (`invalidUsername`/`inviteInvalid`/`throttled`/`unexpected`).
- `PinnedHTTPClient` — pinned `URLSession` shared by all API clients; never logs `Authorization` or token values.
- `UsersClient.search(prefix) async throws -> [String]` (≤ 20 sorted matches); `TurnClient.credentials() async throws -> TurnCredentials {username, credential, ttlSec, urls}` — these feed CallEngine (Task 7); tokens via `TokenStoring` protocol.
- `KeychainTokenStore` — save/load/clear the device token: `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, `kSecAttrSynchronizable = false`; never `UserDefaults`, never files (spec §6).

- [x] **Step 1: Write the failing tests** — `test_invite_link_parses_all_fields`, `test_invite_link_without_pin_rejected`, `test_invite_link_missing_code_rejected`, `test_invite_link_bad_port_rejected`, `test_invite_link_unknown_params_ignored`, `test_username_validated_before_network` (fake transport asserts zero requests), `test_register_maps_invite_invalid_403`, `test_register_maps_throttled_429`, `test_register_unexpected_response_is_error` (malformed 201 JSON → `.unexpected`, no crash), `test_users_search_encodes_prefix`, `test_turn_credentials_decode_shape`, `test_token_roundtrip_through_seam`, `test_token_never_written_to_defaults` (the fake `DefaultsWriting` seam records writes — assert none), `test_http_client_never_logs_authorization` (injected `Logger`-seam records messages — assert none contains the token), macOS-host keychain integration test `test_keychain_roundtrip_real_store` (`#if os(macOS)`).
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — `URLSession` async/await APIs only; errors decoded from the `{"error": code}` body shape.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-31-server-api`; `feat: pinned HTTP client, invite links, registration and keychain token store`.

### Task 6: Messaging — GRDB store, outbox, sync, receipts (LNK-32)

**Files:**
- Create: `Modules/Messaging/Sources/MessageStore.swift`, `MessagingService.swift`, `Outbox.swift`, `ConversationKey.swift`
- Test: `Modules/Messaging/Tests/`

**Interfaces:**
- Consumes: GRDB (ADR-0004 pin), CoreBridge `LKConversationHistory`/`LKMessageRecord`/`LKTypes`, `SignalingClient` events.
- Produces: `struct StoredMessage {id, conversation, from, to, text?, fileMeta?, seq, ts}` — `conversation` computed by `conversationKey(a, b)` (lexicographic `min + "\u{1f}" + max`, matching the server's ordering); `actor MessageStore` — `append(StoredMessage) -> Bool` (false on duplicate id — idempotent), `history(conversation, afterSeq: Int64 = 0) -> [StoredMessage]` in seq order, `highestSeq(conversation)`, `markDelivered/markRead(conversation, uptoSeq: Int64)` (monotonic, read implies delivered), `receipt(messageId) -> ReceiptState?`; gap detection delegated to `LKConversationHistory.hasGapAfter`.
- `Outbox` — pending `msg.send` envelopes with client-generated UUID ids; every reconnect re-attempts sends until `msg.stored` confirms (idempotent server-side); `MessagingService` consumes `SignalingEvent`: `msg.deliver` → store + send `msg.ack-delivered`, opening a conversation → `msg.ack-read` up to the highest seq, `.connected` → `msg.sync` per conversation when a gap is detected (server also pushes the backlog above the receipt watermarks on connect), `presence.changed` → surfaced for the chats list, `session.error` → surfaced (never swallowed).

- [x] **Step 1: Write the failing tests** — `test_append_is_idempotent_by_id`, `test_history_orders_by_seq`, `test_conversation_key_matches_server_ordering`, `test_deliver_envelope_persisted_and_acked`, `test_duplicate_deliver_ignored`, `test_receipts_never_regress`, `test_read_implies_delivered`, `test_gap_triggers_sync_request` (fake signaling asserts one `msg.sync` with `afterSeq` = highest contiguous), `test_outbox_resends_after_reconnect`, `test_outbox_stops_after_stored`, `test_store_survives_reopen` (in-memory → file-backed reopen in a temp dir).
  - As shipped: test_receipts_never_regress and test_read_implies_delivered were renamed test_peer_* in 45318d2 (receipt watermarks split per direction).
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — GRDB with WAL; message bodies never logged.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-32-messaging`; `feat: GRDB-backed messaging with outbox, sync and receipts`.

### Task 7: CallEngine — WebRTC wrapper behind a protocol (LNK-33)

**Files:**
- Create: `Modules/CallEngine/Sources/CallMediaEngine.swift` (protocol), `DefaultCallEngine.swift`, `CallMedia.swift`, `ManualAudioControlling.swift`
- Test: `Modules/CallEngine/Tests/`

**Interfaces:**
- Consumes: `stasel/WebRTC` 155.0.0 (ADR-0004); `TurnCredentials` (Task 5) for `RTCIceServer` construction; codecs Opus + VP8 default (H.264 is a cut candidate, see Task 13).
- Produces: `protocol CallMediaEngine: Sendable` — `func prepare(media: CallMedia) async throws` (peer connection, tracks, camera capture where available); `func startCall() / accept()` → offer/answer SDP strings; `func setRemoteSDP(_ sdp: String, isAnswer: Bool) async throws`; `func addIceCandidate(candidate: String, sdpMid: String?, lineIndex: Int32)`; `func hangup()`; `var iceCandidates: AsyncStream<IceCandidate>`; `var connectionStates: AsyncStream<IceConnectionState>` (mapped to `IceConnected`/`IceFailed` machine events); `var dataChannelMessages: AsyncStream<Data>`; `func sendOverDataChannel(_ data: Data) async throws`; `var statistics: AsyncStream<RawStatsReport>` (1 s cadence feeds Task 8); `func applyBitratePlan(_ plan: BitratePlan)` (through `RTCRtpSender` encoding parameters); `func setMuted(Bool)`; `localVideoTrack/remoteVideoTrack` for the UI. Every WebRTC delegate callback is wrapped exactly once into an `AsyncStream` (spec §7); `ManualAudioControlling` seams `RTCAudioSession` (`useManualAudio`/`isAudioEnabled`) so CallKit activation (Task 10) is testable.
- Bitrate/resolution application is separated from RTC types so tests run without WebRTC objects; WebRTC-internal behavior (real capture, DTLS) is covered by the device e2e (Task 15), per ADR-0001's spike proof.

- [x] **Step 1: Write the failing tests** — `test_turn_credentials_become_ice_servers`, `test_media_flags_select_tracks` (audio-only vs video), `test_bitrate_plan_applied_to_fake_sender`, `test_mute_routes_to_audio_track` (fake track seam), `test_candidates_and_states_stream_from_fake_delegate`, `test_data_channel_send_and_receive_roundtrip` (fake channel), `test_hangup_releases_tracks_and_capturer` (anti-goal: capture left running — the fake asserts the capturer stopped).
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — `DefaultCallEngine` owns one `RTCPeerConnectionFactory` (shared, expensive); configuration: continuous ICE, VP8 preferred, Opus; simulator has no camera — capture starts only when a real device is detected (`RTCCameraVideoCapturer` availability check).
  - As shipped: The live WebRTC layer lives in two extra files, LiveRTC.swift and LiveRTCMedia.swift.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-33-call-engine`; `feat: CallEngine WebRTC wrapper behind CallMediaEngine protocol`.

### Task 8: CallStats — derivation, adaptation policy, report upload (LNK-34) *(cut candidate #1 applied here)*

**Files:**
- Create: `Modules/CallStats/Sources/StatsDeriver.swift`, `AdaptationPolicy.swift`, `CallReport.swift`, `StatsPoller.swift`
- Modify: `Modules/ServerAPI/Sources/ReportsClient.swift`, `Modules/ServerAPI/Tests/`
- Test: `Modules/CallStats/Tests/`

**Interfaces:**
- Consumes: `CallMediaEngine.statistics` (Task 7), `NWPathMonitor`/`ProcessInfo.thermalState`/Low-Data-Mode inputs provided by the coordinator (Task 9), `ReportsClient` → `POST /api/v1/calls/{callId}/report` (Bearer; body ≤ 8 KiB).
- Produces: `struct CallStatsSample {bitrateBps, rttMs, lossPercent, jitterMs, fps?, resolution?, codec?, pairType?}` · `StatsDeriver.derive(previous: RawStatsReport?, current: RawStatsReport) -> CallStatsSample?` — pure: nominated succeeded candidate-pair selection, bitrate from byte deltas over the poll interval, codec/resolution from outbound/inbound video stats; nil when the pair is not yet nominated. `AdaptationPolicy.plan(state: NetworkState) -> BitratePlan` — pure function; **cut #3 applied**: only the cellular / Low-Data-Mode bitrate cap is implemented (Wi-Fi: uncapped default; cellular or constrained: capped at 500 kbps video [builder-tunable constant]); thermal resolution drop and audio-only fallback stay roadmap — the `BitratePlan` shape keeps room for them.
- `CallReport` — `asJSON() -> String` (callId, setupMs, endReason, avg/peak RTT, loss, bitrate, candidate pair type); `ReportsClient.post(callId, report) async throws`.

- [x] **Step 1: Write the failing tests** — `test_deriver_selects_nominated_pair`, `test_deriver_bitrate_from_byte_delta`, `test_deriver_handles_missing_video_stats`, `test_deriver_nil_before_nominated_pair`, `test_policy_caps_bitrate_on_cellular`, `test_policy_caps_on_low_data_mode`, `test_policy_uncapped_on_wifi`, `test_report_json_shape_and_size` (≤ 8 KiB for any realistic call), `test_report_sends_bearer_and_returns_void_on_204` (fake transport; 4xx → typed error, never retried blindly).
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — deriver and policy are pure (no RTC types inside); poller is a `Task`-based 1 s loop that cancels with the call.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-34-call-stats`; `feat: call stats derivation, adaptation policy and report upload`.

### Task 9: Calls — CallCoordinator on the core state machine (LNK-35)

**Files:**
- Create: `Modules/Calls/Sources/CallCoordinator.swift`, `CallTimer.swift`, `CallReporting.swift`, `IncomingCallSource.swift`
- Test: `Modules/Calls/Tests/`

**Interfaces:**
- Consumes: CoreBridge `LKCallStateMachine` (ring 45 s / connect 20 s / reconnect 15 s constants), `SignalingClient`, `CallMediaEngine`, `CallStats`, `NWPathMonitor`.
- Produces: `@MainActor final class CallCoordinator` — exactly one active call (its `CallState` comes from the machine); `func invite(peer: String, media: CallMedia)`, `func accept()`, `func reject()`, `func hangup()`, `func toggleMute()`, `var callState: AsyncStream<CallState>` for the UI. Mapping: signaling `call.*` envelopes → machine events (`RemoteRinging`…`RemoteHangup`), engine states → `IceConnected`/`IceFailed`, `NWPathMonitor` change → `NetworkChanged`; machine `LKEffect` vector executed: `SendMessage` → envelope through Signaling **and** through the data channel when it is open (in-call control fallback, spec §4.2: `call.hangup` and `file.*` keep working while the server is down), `StartTimer`/`CancelTimer` → `CallTimer` actor (injected clock; `TimerRingExpired`/`TimerConnectExpired`/`TimerReconnectExpired`), `StartRinging`/`StopRinging`/`ReportIncoming`/`ReportEnded` → the `CallReporting` protocol (implemented by CallKit on iOS, Task 10; by the Mac presenter), `StartIceRestart` → engine.
- `protocol IncomingCallSource { var calls: AsyncStream<IncomingCall> }` — v0.1 implementation `ForegroundWebSocketSource` (foreground WebSocket only; PushKit plugs in later, spec §2); `CallCoordinator` drives end-of-call report upload via `CallStats` before releasing capture.

- [x] **Step 1: Write the failing tests** (fakes for signaling, engine, reporting, stats, timers) — `test_outgoing_invite_sends_and_rings`, `test_incoming_accept_connects_and_stops_ringing`, `test_remote_hangup_ends_and_reports` (report uploaded exactly once), `test_busy_received_ends_call`, `test_ring_timer_missed_sends_cancel`, `test_connect_timeout_ends_call`, `test_reconnect_timeout_ends_call`, `test_network_change_triggers_ice_restart_effect`, `test_hangup_sent_over_data_channel_when_open` (fake signaling receives nothing; fake channel receives the envelope), `test_hangup_goes_to_server_without_channel`, `test_crossed_calls_smaller_call_id_survives` (two invites wired through the real bridge machine), `test_events_for_other_call_ignored`, `test_only_one_active_call` (second invite rejected at coordinator level), `test_capture_released_after_end`.
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — the coordinator holds no protocol knowledge of its own: every transition goes through the machine; effects are the only outputs.
  - As shipped: The coordinator is split into CallCoordinator.swift and CallCoordinator+Wire.swift; CallEngine gained a restartIce seam.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-35-call-coordinator`; `feat: CallCoordinator driving the core state machine with timers and fallbacks`.

### Task 10: CallKit integration, audio session, Mac call presentation (LNK-36)

**Files:**
- Create: `Modules/CallKitIntegration/Sources/ProviderAdapter.swift`, `AudioSessionCoordinator.swift`, `RouteChangeMonitor.swift`, `MacCallPresenter.swift`, `ForegroundWebSocketSource.swift`
- Test: `Modules/CallKitIntegration/Tests/` (iOS + macOS targets)

**Interfaces:**
- Consumes: CallKit (`CXProvider`/`CXCallController`), `AVAudioSession`, WebRTC `RTCAudioSession` via `ManualAudioControlling` (Task 7), `CallReporting` (Task 9), `ForegroundWebSocketSource` (Task 9).
- Produces (iOS): `ProviderAdapter` — implements `CallReporting`: reports incoming calls (through `IncomingCallSource`), fulfills/fails each `CXCallAction` synchronously in the delegate (the boundary adapter does exactly that and nothing more, spec §7); answer → coordinator `accept()` + audio activation; mute via `CXSetMutedCallAction` → `toggleMute()`; remote end → `CXCallController` transaction + `ReportEnded`. `AudioSessionCoordinator` — category `.playAndRecord`, mode `.videoChat`/`.voiceChat`, options `.allowBluetoothHFP` + `.allowBluetoothA2DP` + `.defaultToSpeaker` (never the deprecated `.allowBluetooth` — ADR-0001); `provider(_:didActivate:)` → `RTCAudioSession.useManualAudio = true` + `isAudioEnabled = true`, `didDeactivate:` → disabled + session deactivated (microphone-indicator anti-goal); route changes and interruptions observed as `AsyncStream`s and surfaced to the call screen (speaker/Bluetooth switching per spec §10 item 6).
- Produces (macOS): `MacCallPresenter` — implements `CallReporting` with an own incoming-call window and a user notification when the window is not key (spec §4.3); accept/reject/mute buttons route into `CallCoordinator`.

- [x] **Step 1: Write the failing tests** — iOS: `test_incoming_call_reported_and_answer_fulfills_action`, `test_reject_fails_incoming_action`, `test_mute_action_routes_to_coordinator`, `test_did_activate_enables_manual_audio` (fake `ManualAudioControlling`), `test_did_deactivate_disables_and_deactivates`, `test_audio_session_options_video_chat`, `test_audio_session_options_voice_chat` (assert the exact option set incl. HFP, A2DP, defaultToSpeaker), `test_route_change_surfaced`, `test_interruption_surfaced`; macOS: `test_mac_presenter_reports_incoming_window`, `test_mac_presenter_notification_when_not_key`.
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — `CXProviderDelegate` callbacks wrapped once; `AVAudioSession` notifications via a seamed center for tests.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-36-callkit-audio`; `feat: CallKit provider adapter, audio session coordination and Mac call presentation`.

### Task 11: FileTransfer — data channel P2P and server transport (LNK-37)

**Files:**
- Create: `Modules/FileTransfer/Sources/P2PFileSender.swift`, `P2PFileReceiver.swift`, `TransferFrames.swift`, `TransferCoordinator.swift`, `ServerFileTransfer.swift`
- Modify: `Modules/ServerAPI/Sources/FilesClient.swift`, `Modules/ServerAPI/Tests/`
- Test: `Modules/FileTransfer/Tests/`

**Interfaces:**
- Consumes: CoreBridge `LKFileChunker`/`LKFileReassembler`/`LKAckTracker`/`LKFileManifest`/`makeManifest` (16 KiB chunks), `CallMediaEngine` data channel, `FilesClient` → `PUT /api/v1/files` / `GET /api/v1/files/{id}` (Bearer; server caps 100 MB / per-user quota / 30-day TTL; upload reply `{"fileId","sha256","size"}`, download carries `X-Herald-Sha256`).
- Produces: `TransferFrames` — app-side ack framing over the data channel (core defines chunk frames only): `frameAck(fileId, uptoIndex)` / `parseAckFrame(Data)`; `P2PFileSender` — reads the file in 16 KiB chunks, frames them, applies backpressure by awaiting `bufferedAmount` below a low-water mark, tracks acks via `LKAckTracker`, resume continues from the last acknowledged chunk within the same call; `P2PFileReceiver` — feeds the reassembler, verifies SHA-256 (`takeIfCompleteAndValid`), emits progress; `ServerFileTransfer` — streams upload/download from disk computing SHA-256, verifies the server digest, rejects files > 100 MB before any network call; `TransferCoordinator` — per `callId` + `fileId`, one transfer at a time per direction; `file.offer`/`file.accept`/`file.cancel` envelopes over both Signaling and the data channel; progress `AsyncStream` for `FileBubble`; a failed mid-call transfer surfaces an error the UI turns into "Send via server" (spec §4.2); **every completed transfer is recorded as a normal message** (`msg.send` with `FileMeta{name, size, sha256, transport: "p2p"|"server", fileId}`) so it lands in history with `seq` and receipts.
- In-call control fallback: `file.*` also flows over the data channel while it is open (Task 9 sends the envelopes).

- [x] **Step 1: Write the failing tests** — `test_ack_frame_roundtrip`, `test_p2p_roundtrip_small_file` (fake channel loopback, digests equal), `test_backpressure_awaits_buffered_amount`, `test_corrupt_chunk_fails_sha256_loudly`, `test_duplicate_chunk_ignored`, `test_missing_chunk_never_completes`, `test_resume_from_last_acked`, `test_cancel_sends_file_cancel_and_stops` (anti-goal: transfer continuing after cancel), `test_upload_streams_and_verifies_digest`, `test_download_verifies_digest`, `test_download_digest_mismatch_is_error`, `test_file_over_cap_rejected_before_network`, `test_completed_transfer_recorded_as_message` (fake store asserts the `FileMeta` record with `transport`).
- [ ] **Step 2: Run** → Expected: FAIL.
  - No commit message records the failing run; left unticked.
- [x] **Step 3: Implement** — chunk reading and digest computation stream from disk (no whole-file buffering); nothing logged except file name/size/progress.
  - As shipped: The coordinator is split into TransferCoordinator.swift and TransferCoordinatorLifecycle.swift; shared types sit in TransferTypes.swift.
  - As shipped (streaming download follow-up): the server download streams end to end — PinnedHTTPClient's `file` path hands the session's own download-task temp file over (the body lands on disk as it arrives, never buffered whole in memory), ServerFileTransfer stages it next to the destination, verifies `X-Herald-Sha256` over the file in 64 KiB chunks, then moves it onto the destination; `ReceivedFileStoring.save(fileAt:)` moves a fetched file into the store without reading it back. The buffered `download(fileId:) -> Data` path is gone.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-37-file-transfer`; `feat: file transfer over data channel with backpressure and server fallback`.

### Task 12: Features — Onboarding, Chats, Conversation, Settings (LNK-38)

**Files:**
- Create: `Modules/Features/Onboarding/Sources/OnboardingView.swift`, `OnboardingViewModel.swift`; `Modules/Features/Chats/Sources/ChatsView.swift`, `ChatsViewModel.swift`; `Modules/Features/Conversation/Sources/ConversationView.swift`, `ConversationViewModel.swift`, `FileBubbleProgress.swift`; `Modules/Features/Settings/Sources/SettingsView.swift`, `SettingsViewModel.swift`
- Test: one test target per feature module

**Interfaces:**
- Consumes: `InviteLink`/`RegisterService`/`UsersClient` (Task 5), `MessageStore`/`Outbox`/`MessagingService` (Task 6), `SignalingClient` events, DesignSystem components (Task 3), `SessionConfig` (host, port, pin, username — non-secret; `UserDefaults`/JSON file).
- Produces: `OnboardingViewModel` — accepts only the invite link (paste on both platforms; QR scan is a cut candidate), validates the username client-side, registers, stores the token in the Keychain, persists `SessionConfig`; states: invite invalid/expired (typed `RegisterError`), permission denied (local network/mic/camera), offline. `ChatsViewModel` — conversations with last message or "Missed call" preview (a missed incoming call recorded locally from `Ended(Missed)`), unread badge from receipt watermarks, presence dot from `presence.changed`. `ConversationViewModel` — ordered messages, receipts ("Delivered 14:02"/"Read 14:02" via `ReceiptLabel`), send through the outbox, opening marks read, file bubbles with progress and "peer-to-peer"/"via server" labels (spec §4.7), offline/reconnecting banner. `SettingsViewModel` — server, SPKI pin, account, stats overlay on/off; the devices row shows the local device id only (no client-facing devices endpoint in server v0.1 — cut, see below).
- View models: `@Observable @MainActor`, all dependencies injected by initializer; views are thin.

- [x] **Step 1: Write the failing tests** — `test_onboarding_rejects_invalid_username_before_network`, `test_onboarding_invite_invalid_state_shown`, `test_onboarding_success_persists_config_and_token` (seams), `test_chats_last_message_preview`, `test_chats_missed_call_preview`, `test_chats_unread_badge_counts`, `test_chats_presence_dot_updates`, `test_conversation_messages_ordered_with_receipts`, `test_send_goes_through_outbox`, `test_opening_marks_read`, `test_file_bubble_labels_transport`, `test_file_bubble_progress_binds_transfer_stream`, `test_offline_banner_on_disconnect_event`, `test_settings_shows_pin_and_account`, `test_stats_overlay_toggle_persists`.
- [x] **Step 2: Run** → Expected: FAIL.
- [x] **Step 3: Implement** — shared views with platform-specific details only where the platforms differ (spec §4.3); permission-denied and offline states in every feature.
- [x] **Step 4: Run** — Expected: PASS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-38-features-chat`; `feat: onboarding, chats, conversation and settings features`.

### Task 13: Call UI and composition roots for both apps (LNK-39) *(cut candidates #3–#5 decided here)*

**Files:**
- Create: `Modules/Features/Call/Sources/CallScreen.swift`, `CallViewModel.swift`, `StatsOverlayBinding.swift`, `IncomingCallView.swift` (macOS)
- Create: `Apps/HeraldiOS/HeraldApp.swift`, `Apps/HeraldiOS/AppRoot.swift`; `Apps/HeraldMac/HeraldApp.swift`, `Apps/HeraldMac/AppRoot.swift` (replace Task 1 stubs)
- Modify: `Project.swift` (Info.plist usage descriptions: camera, microphone, local network; background modes `audio` + `voip`; Mac entitlements per the spike-proven configuration: sandbox off, camera/mic, hardened runtime off — ADR-0001)
- Test: `Modules/Features/Call/Tests/`, app smoke test targets

**Interfaces:**
- Produces: `CallScreen` — remote video full screen, local preview top right, `StatsOverlay` top left (hidden when Settings says off), `CallControlsTray` bottom (mute, camera toggle, hangup; tray geometry from Task 3); audio route switching (speaker/Bluetooth) surfaced in-call (spec §10 item 6); `CallViewModel` binds `CallCoordinator.callState` + `CallStatsSample` stream. Composition roots: each `AppRoot` wires KeychainTokenStore → SignalingClient (pin from `SessionConfig`) → MessagingService/MessageStore/Outbox → CallCoordinator (with `ProviderAdapter` on iOS / `MacCallPresenter` on macOS, `ForegroundWebSocketSource`) → TransferCoordinator → features; DI by initializer injection, no container (spec §4.3). The Mac window: sidebar with chats, call view center, conversation sidebar during a call (spec §4.7).
- Cut candidates decided in this task: **#3 H.264** — VP8-only codec configuration ships; the H.264 hardware path stays roadmap pending on-device battery measurement (spec §4.4). **#4 QR scanning in Onboarding** — paste-only ships; AVFoundation camera scanning is simulator-untestable surface (spec §4.5 "paste or scan" reduced to paste, flagged to the owner in the release notes). **#5 Mac ↔ Mac as a tested scenario** — the Mac call stack ships fully but e2e rows cover iPhone ↔ Mac only (spec §1 cut order item 4).

- [x] **Step 1: Write the failing tests** — `test_call_view_model_binds_state_and_stats`, `test_tray_actions_route_to_coordinator`, `test_stats_overlay_hidden_when_disabled`, `test_incoming_call_mac_window_shown`, `test_ios_root_builds_full_graph` (composition smoke: every protocol satisfied, no force unwrap in the root — asserted by compilation plus a launch test), `test_app_launches_and_shows_chats` (iOS simulator launch smoke; Mac equivalent on macOS).
  - As shipped: test_incoming_call_mac_window_shown never existed by name; test_incoming_call_view_routes_actions_to_coordinator covers it.
- [x] **Step 2: Run** → Expected: FAIL.
- [x] **Step 3: Implement** — views and roots; keep `try!`/force unwraps out (CLAUDE.md).
  - As shipped: No HeraldApp.swift — @main lives in each AppRoot.swift; the Mac app is one window (Chats -> Conversation -> CallScreen), no sidebar.
  - As shipped (in-call layout, #48): the Mac half of spec §4.7 landed later. During a call the window keeps its shell — the chats list as a sidebar on the left, the call in the middle with the same overlay and tray, the conversation as a sidebar on the right (`MacShellLayout` decides the panes, `InCallPanes` draws them; outside a call the shell is unchanged, and iOS keeps the full-screen call). A call that starts with no conversation open shows the caller's; once the call is answered it stays as the selection, unanswered it closes with the call. Below 768 pt the call keeps its 288 pt minimum and one sidebar shows beside it — the conversation first; the toggles above the panes pick which.
- [x] **Step 4: Run** — Expected: PASS; both apps boot in simulator and on macOS; `Scripts/ci-local.sh` green.
- [x] **Step 5: Commit** — branch `feature/LNK-39-call-ui-roots`; `feat: call UI and composition roots for both apps`.
  - As shipped: Landed as two commits — 6868853 (call UI module) and 0a99d39 (composition roots).

### Task 14: CI, coverage gate, README and the app-side e2e checklist (LNK-40)

**Files:**
- Create: `.github/workflows/ci.yml`, `docs/e2e-checklist.md`
- Modify: `README.md` (full rewrite), `Scripts/ci-local.sh` (coverage)

**Interfaces:**
- Consumes: `Scripts/ci-local.sh` (Task 1), the token check (Task 3), all test targets (Tasks 2–13).
- Produces: `ci.yml` — jobs on `pull_request` to `develop`/`main` only (minutes budget, spec §8): `macos` (mise tuist, `tuist generate`, xcodebuild tests on the iOS simulator and macOS, `tuist graph` uploaded as artifact), `coverage` (macOS, `xccov` line coverage of the logic targets — view models, coordinators, repositories, policy, stats derivation — fail under 80 %), `lint` (`ubuntu-latest`: SwiftLint `--strict`, SwiftFormat `--lint`), `tokens` (`ubuntu-latest`: the token freshness check). The existing gitleaks workflow stays untouched.
- `docs/e2e-checklist.md` — the app-side rows of every spec §10 item (1–10), complementing the server-side page; each row states what the operator sees on the device and what gets recorded.

- [x] **Step 1: Write `ci.yml`** and extend `Scripts/ci-local.sh` with the coverage invocation.
- [x] **Step 2: Verify locally** — `Scripts/ci-local.sh` fully green; push the branch, open a draft PR, confirm all jobs green, mark ready.
- [x] **Step 3: Write `docs/e2e-checklist.md`** and rewrite `README.md` — purpose, architecture text diagram (spec §4, apps side), module map mirroring spec §4.3 (+ the added `ServerAPI` module), build/test/coverage commands, the `IncomingCallSource`/PushKit note, roadmap (PushKit, adaptation beyond the cap, H.264, Mac ↔ Mac e2e, QR onboarding, multi-device), links to the spec and ADRs.
  - As shipped: Checklist and README landed as two commits ahead of the CI commit.
- [x] **Step 4: Commit and PR** — branch `feature/LNK-40-ci-readme`; `ci: macos builds, coverage gate, lint and token freshness`; PR to `develop`.

### Task 15: On-device e2e scenario and the v0.1 release (LNK-41) *(owner-in-loop)*

**Files:**
- Modify: `docs/e2e-checklist.md` (outcomes recorded), `README.md` (only if the scenario surfaces a correction)
- Release: PR `develop → main` + tag `v0.1.0` in `herald-apple`

**Interfaces:**
- Consumes: the released `herald-server` on the VPS (Plan 3, incl. `docs/deploy.md` and its server-side checklist rows), `docs/turn-setup.md`, the §10 checklist from Task 14.
- Produces: the recorded v0.1 acceptance run; the herald-apple release tag. **The VPS steps and the real-device steps are executed together with the owner; nothing here auto-touches the VPS or installs anything on the iPhone without the owner.**

- [ ] **Step 1: Simulator rehearsal (owner runs the server locally)** — owner builds `herald-server` on macOS (`cmake --preset macos`), generates a throwaway cert + SPKI pin, creates an invite locally (`invite create --host 127.0.0.1 --port … --cert …`); both apps (iOS Simulator + Mac) register against it; items 1, 2, 7 pass (chat, receipts, file via server; no calls — the Simulator has no camera, spec §3).
  - As shipped: the rehearsal ran owner-led on 2026-12-22 against a local server. Item 1 passed (after trimming the invite link); items 2 and 7 failed in the relaunch form — the connect-time backlog was lost in the app's startup window (F1) — and passed in the reconnect form; item 7 also failed above 1 MiB (the server dropped uploads over Beast's header-time body limit, F8). The same session surfaced F2 (in-memory store), F3 (false Read), F4 (invite newline) and F6 (receipt line showed the message time). F1–F4, F6 and F8 are fixed on `develop` in the 2026-12-26 idle run; the step stays unticked until a re-verified rehearsal passes items 1, 2 and 7. Run notes: `~/herald-local/evidence/rehearsal-2026-12-22/run-notes.md`.
- [ ] **Step 2: Real-device setup (owner)** — the VPS runs the released server + coturn; owner runs `invite create` twice on the VPS; the iOS app is installed on the owner's iPhone from Xcode with the Personal Team (owner trusts the developer profile); profile expiry/refresh recorded in the checklist.
- [ ] **Step 3: Execute spec §10 items 1–10** with the owner (iPhone on LTE, Mac on Wi-Fi): offline delivery, CallKit cellular call with relay/direct stats, in-call chat + 20 MB P2P file, network change ≤ 5 s, audio route switching + mute + microphone indicator, file via server, server-failure mid-call, analytics via `calls list`, code walkthrough rows. Record every row in `docs/e2e-checklist.md`; failures loop back through fix branches (`fix/LNK-<n>-…`) before the release.
- [ ] **Step 4: Release** — PR `develop → main` (`chore: release herald-apple v0.1.0`); after the owner approves, merge and tag `v0.1.0`.
  - Ordering: execute Step 5 first — its outcomes PR merges before this release PR (the step numbers list Release fourth, the merge order is outcomes → release; see Step 5's note and runbook Phase E).
- [ ] **Step 5: Commit the recorded outcomes** — branch `feature/LNK-41-e2e-release`; `docs: record v0.1 e2e scenario results`; PR to `develop` (merged before the release PR).

---

## Self-review notes

- Spec coverage: §4.3 module table — every row has a task: `HeraldCore` + integration (T1), `CoreBridge` (T1–T2), `Signaling` (T4), `Messaging` (T6), `CallEngine` (T7), `Calls`/`CallCoordinator` (T9), `CallKitIntegration` + `AudioSession` + Mac presenter (T10), `CallStats` + adaptation (T8), `FileTransfer` (T11), `DesignSystem` (T3), features Onboarding/Chats/Conversation/Call/Settings (T12–T13), apps `HeraldiOS`/`HeraldMac` (T1 stubs, T13 roots). §4.4 WebRTC pin + codecs (T1 ADR-0004, T7, cut #3 in T13). §4.5 endpoints — register/invite link (T5), `/ws` client (T4), turn (T5 → T7), files (T11), report (T8), users (T5); one-device-revocation consequence is server-side (Plan 3) and shows up client-side as a 4001 close → reconnect (T4 `.disconnected`). §4.6 TURN REST consumption (T5/T7). §4.7 UI incl. tray rules and states (T3, T12, T13). §4.8 design system with freshness check (T3). §2 goals — receipts/outbox/sync (T6), P2P + server files (T11), in-call control fallback (T9/T11), `IncomingCallSource` PushKit abstraction (T9). §3 free-provisioning constraints (Global Constraints, T15). §7 Swift-6/TDD/coverage/logging (Global Constraints, T1, T14). §10 acceptance (T14 checklist, T15 run). §11 builder items — CMake↔Tuist decided in ADR-0004 (T1); Settings/Onboarding/Mac layout in T12–T13; versions pinned in T1; bundle IDs `io.github.eugenehil.herald(.mac)`.
- Cut candidates (with justification): **#1** adaptation beyond the cellular/Low-Data-Mode bitrate cap — spec §1 cut order item 3, applied in T8, `BitratePlan` keeps the shape; **#2** Mac ↔ Mac as a tested scenario — spec §1 item 4, decided in T13, stack still ships; **#3** H.264 hardware path — spec §4.4 asks for a battery measurement that only a real-device run can give; VP8-only ships; **#4** QR scanning in Onboarding — simulator-untestable camera surface, paste-only ships; **#5** app-side device management — herald-server v0.1 exposes no client-facing devices endpoint (its CLI manages devices), so Settings shows local device info only.
- Cross-repo contracts verified against the actual server code while writing this plan: `GET /api/v1/users?prefix=`, register `201 {"user","device","token"}`, TURN reply shape, invite link fields, close codes 4001/4003. One doc discrepancy found: herald-server `docs/e2e-checklist.md` writes `GET /api/v1/users?q=...` while the handler reads `prefix` — cosmetic, worth a one-line fix in that repo (not done here).
- Modules beyond the spec §4.3 table: `ServerAPI` (the HTTP half of Signaling's pinning world) and the five feature modules laid out as in spec §4's diagram; both are layout decisions inside the plan's freedom, recorded here.
- Owner-in-loop work is concentrated in T15 (server-on-Mac rehearsal, VPS actions, iPhone install, release approval); everything else is simulator/Mac-host verifiable.
- Proportion: interfaces, test names and wire shapes are the contract; bodies stay with the implementers.
