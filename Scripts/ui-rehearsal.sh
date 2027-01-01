#!/usr/bin/env bash
#
# The iOS UI-rehearsal orchestrator (the 2026-12-26 idle run, item 9): replays
# the iOS half of e2e-checklist items 1, 2 and 7 against the local rehearsal
# server without GUI permissions and without the owner.
#
# What it does: builds the app + the UI-test bundle for the simulator, mints
# two invites (the app user and the peer), installs and registers the app
# through the real onboarding UI (xcodebuild test, scenario 1), then sends a
# backlog of messages from the peer while the app is closed (the server repo's
# acceptance peer-drive.py, which reuses audit.Client), then replays the F1
# regression (backlog visible after launch) and the F2 regression (history
# survives another relaunch). Step 6 adds the two-way dialogue scenario: on a
# freshly erased simulator the app registers again and talks to a peer that
# answers between its steps (Scripts/ui-peer.py as a step server on the
# loopback — the UI-test runner is an iOS process and cannot spawn it).
#
# Requirements: the rehearsal server already running on 8443
# (~/herald-local/start-rehearsal.sh); the herald-server checkout beside
# herald-apple in the workspace; UDID=<iPhone simulator> — a throwaway one,
# the script erases it (Xcode 27: no Simulator.app, simctl boots it headlessly).
#
# UI_REHEARSAL_ONLY=dialogue runs step 6 alone (a fresh registration on the
# erased simulator; needs no earlier step) - the quick loop while iterating on
# the dialogue scenario. Without it every step runs. Assertions carry their
# diagnostics in the failure message (the test runner's stdout does not reach
# this log).
#
# Invite codes and tokens live only in this script's run directory
# (~/herald-local/ui-rehearsal) — never in a repository.
set -euo pipefail

HERALD_ROOT="$HOME/Mine/git/herald"
APPLE="$(cd "$(dirname "$0")/.." && pwd)"  # the checkout this script lives in
SERVER="$HERALD_ROOT/herald-server"
SERVER_BIN="$SERVER/build/macos/herald-server"
CONFIG="$HOME/herald-local/config.json"
RUN_DIR="$HOME/herald-local/ui-rehearsal"
BUNDLE="io.github.eugenehil.herald"
APP_USER="ui-app"
PEER_USER="ui-peer"
UDID="${UDID:-}"
ONLY="${UI_REHEARSAL_ONLY:-}"

[ -x "$SERVER_BIN" ] || { echo "ERROR: server binary missing at $SERVER_BIN (runbook §2 step 1)" >&2; exit 1; }
grep -q "listening" "$HOME/herald-local/logs/server-run.log" 2>/dev/null \
  || { echo "ERROR: the rehearsal server is not running - run ~/herald-local/start-rehearsal.sh first" >&2; exit 1; }

mkdir -p "$RUN_DIR"
# Result bundles of earlier runs would be read as this run's outcomes.
rm -rf "$RUN_DIR"/DerivedData/Logs/Test/*.xcresult
cd "$APPLE"

echo "== 1. generate + build (app + UI tests) for the simulator"
mise exec -- tuist generate --no-open
# The simulator is a throwaway of this rehearsal: it is ERASED below, so it
# is never picked implicitly. `simctl uninstall` is not enough — on the
# simulator it leaves the app's Keychain item behind, and the reinstalled
# app then lands on onboarding again after its next launch (seen 2026-12-27).
[ -n "$UDID" ] || { echo "ERROR: pass UDID=<simulator UDID> of a throwaway iPhone (it gets erased)" >&2; exit 1; }
echo "simulator UDID: $UDID"
xcrun simctl shutdown "$UDID" 2>/dev/null || true
xcrun simctl erase "$UDID"
xcrun simctl boot "$UDID"
# Until SpringBoard is up: a launch before that fails to acquire its assertion.
xcrun simctl bootstatus "$UDID" -b >/dev/null
# The UI-test scheme: its build action builds the test target and, through
# the dependency, the app — building the app's own scheme would leave the
# UI-test runner unbuilt.
xcodebuild build-for-testing \
  -workspace Herald.xcworkspace -scheme HeraldiOSUITests \
  -destination "id=$UDID" -derivedDataPath "$RUN_DIR/DerivedData" -quiet

APP_BUNDLE="$RUN_DIR/DerivedData/Build/Products/Debug-iphonesimulator/HeraldiOS.app"
[ -d "$APP_BUNDLE" ] || { echo "ERROR: app bundle missing at $APP_BUNDLE" >&2; exit 1; }

echo "== 2. fresh app install"
xcrun simctl install "$UDID" "$APP_BUNDLE"

# A skipped test also exits 0 (the target skips itself without the run
# environment), so the exit code alone proves nothing: read the bundle.
assert_nothing_skipped() {
  local bundle
  bundle=$(ls -td "$RUN_DIR"/DerivedData/Logs/Test/*.xcresult | head -1)
  local skipped
  skipped=$(xcrun xcresulttool get test-results summary --path "$bundle" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("skippedTests", 1))')
  [ "$skipped" = "0" ] || { echo "ERROR: $skipped UI test(s) skipped - the run environment did not reach the test runner" >&2; exit 1; }
}

mint_invite() {
  local user=$1
  "$SERVER_BIN" --config "$CONFIG" invite create \
    --host 127.0.0.1 --port 8443 --cert "$HOME/herald-local/certs/server.crt" \
    --user "$user" > "$RUN_DIR/$user-invite.txt" 2>&1
  grep -o 'herald://join[^"]*' "$RUN_DIR/$user-invite.txt" | head -1
}

[ "$ONLY" = "dialogue" ] || [ -z "$ONLY" ] || { echo "ERROR: unknown UI_REHEARSAL_ONLY='$ONLY' (expected: dialogue)" >&2; exit 1; }
if [ "$ONLY" != "dialogue" ]; then
echo "== 3. scenario 1: register through the real onboarding"
APP_LINK=$(mint_invite "$APP_USER")
[ -n "$APP_LINK" ] || { echo "ERROR: the app user's invite failed" >&2; exit 1; }
PEER_LINK=$(mint_invite "$PEER_USER")
[ -n "$PEER_LINK" ] || { echo "ERROR: the peer user's invite failed" >&2; exit 1; }
TEST_RUNNER_HERALD_INVITE_LINK="$APP_LINK" \
TEST_RUNNER_HERALD_USERNAME="$APP_USER" \
TEST_RUNNER_HERALD_PEER="$PEER_USER" \
xcodebuild test-without-building \
  -workspace Herald.xcworkspace -scheme HeraldiOSUITests \
  -destination "id=$UDID" -derivedDataPath "$RUN_DIR/DerivedData" \
  -only-testing:HeraldiOSUITests/HeraldUIRehearsalTests/test_register_through_invite_reaches_chats \
  -quiet
assert_nothing_skipped

echo "== 4. the peer sends the backlog while the app is closed"
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
PEER_CODE=$(printf '%s' "$PEER_LINK" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p')
[ -n "$PEER_CODE" ] || { echo "ERROR: no code in the peer invite" >&2; exit 1; }
# The server stores a send idempotently by its client id, and the driver
# derives ids and texts from the marker: a fixed marker would replay the
# messages of an earlier run against the same server as already-stored and
# deliver nothing. Every run gets its own marker, shared with the UI test.
MARKER="ui-rehearsal-$(date +%Y%m%d-%H%M%S)-$$"
python3 "$SERVER/scripts/acceptance/peer-drive.py" \
  --port 8443 --cert "$HOME/herald-local/certs/server.crt" \
  --code "$PEER_CODE" --user "$PEER_USER" --to "$APP_USER" --messages 3 \
  --marker "$MARKER"

echo "== 5. scenarios 2+3: F1 (backlog visible) and F2 (history survives relaunch)"
TEST_RUNNER_HERALD_PEER="$PEER_USER" \
TEST_RUNNER_HERALD_BACKLOG_MARKER="$MARKER" \
xcodebuild test-without-building \
  -workspace Herald.xcworkspace -scheme HeraldiOSUITests \
  -destination "id=$UDID" -derivedDataPath "$RUN_DIR/DerivedData" \
  -only-testing:HeraldiOSUITests/HeraldUIRehearsalTests/test_backlog_sent_while_closed_is_visible_after_launch \
  -only-testing:HeraldiOSUITests/HeraldUIRehearsalTests/test_history_survives_relaunch \
  -quiet
assert_nothing_skipped
fi

echo "== 6. scenario 4: a two-way dialogue with the peer, receipts, and a relaunch"
# A fresh registration: the dialogue registers through the onboarding itself,
# so the simulator starts erased again (see step 1 for why erase, not uninstall).
xcrun simctl shutdown "$UDID" 2>/dev/null || true
xcrun simctl erase "$UDID"
xcrun simctl boot "$UDID"
# Until SpringBoard is up: a launch before that fails to acquire its assertion.
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP_BUNDLE"
# Both parties register anew: the step-3 invites are spent. The peer's code
# goes to the peer tool's register step from a file, and its device token is
# written to a file the tool reads — neither appears on a command line.
DIALOGUE_APP_LINK=$(mint_invite "$APP_USER")
[ -n "$DIALOGUE_APP_LINK" ] || { echo "ERROR: the dialogue app user's invite failed" >&2; exit 1; }
PEER_CODE_FILE="$RUN_DIR/$PEER_USER-dialogue-code.txt"
mint_invite "$PEER_USER" | sed -n 's/.*[?&]code=\([^&]*\).*/\1/p' > "$PEER_CODE_FILE"
[ -s "$PEER_CODE_FILE" ] || { echo "ERROR: no code in the dialogue peer invite" >&2; exit 1; }
PEER_TOOL=(python3 "$APPLE/Scripts/ui-peer.py" --port 8443
  --audit-dir "$SERVER/scripts/acceptance" --token-file "$RUN_DIR/$PEER_USER-dialogue.token")
"${PEER_TOOL[@]}" register --code-file "$PEER_CODE_FILE" --user "$PEER_USER"
PEER_HTTP_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
"${PEER_TOOL[@]}" serve --http-port "$PEER_HTTP_PORT" > "$RUN_DIR/ui-peer-serve.log" 2>&1 &
PEER_SERVER_PID=$!
trap 'kill "$PEER_SERVER_PID" 2>/dev/null || true' EXIT
for _ in $(seq 1 50); do
  grep -q "step server" "$RUN_DIR/ui-peer-serve.log" 2>/dev/null && break
  kill -0 "$PEER_SERVER_PID" 2>/dev/null || { echo "ERROR: the peer step server exited early:" >&2; cat "$RUN_DIR/ui-peer-serve.log" >&2; exit 1; }
  sleep 0.2
done
# Per-run marker: the peer's message ids derive from it and the server stores
# a send idempotently by client id (see step 4).
TEST_RUNNER_HERALD_INVITE_LINK="$DIALOGUE_APP_LINK" \
TEST_RUNNER_HERALD_USERNAME="$APP_USER" \
TEST_RUNNER_HERALD_PEER="$PEER_USER" \
TEST_RUNNER_HERALD_DIALOGUE_MARKER="ui-dialogue-$(date +%Y%m%d-%H%M%S)-$$" \
TEST_RUNNER_HERALD_PEER_URL="http://127.0.0.1:$PEER_HTTP_PORT" \
xcodebuild test-without-building \
  -workspace Herald.xcworkspace -scheme HeraldiOSUITests \
  -destination "id=$UDID" -derivedDataPath "$RUN_DIR/DerivedData" \
  -only-testing:HeraldiOSUITests/HeraldUIDialogueTests \
  -quiet
assert_nothing_skipped

echo
echo "== UI rehearsal finished green: items 1, 2 (relaunch form), F1/F2 regressions, the two-way dialogue."
echo "Run artifacts under $RUN_DIR (invites stay here, never in a repository)."
