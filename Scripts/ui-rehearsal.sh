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
# survives another relaunch).
#
# Requirements: the rehearsal server already running on 8443
# (~/herald-local/start-rehearsal.sh); the herald-server checkout beside
# herald-apple in the workspace; one available iPhone simulator (Xcode 27:
# boot it through Device Hub or let simctl boot it headlessly here).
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

[ -x "$SERVER_BIN" ] || { echo "ERROR: server binary missing at $SERVER_BIN (runbook §2 step 1)" >&2; exit 1; }
grep -q "listening" "$HOME/herald-local/logs/server-run.log" 2>/dev/null \
  || { echo "ERROR: the rehearsal server is not running - run ~/herald-local/start-rehearsal.sh first" >&2; exit 1; }

mkdir -p "$RUN_DIR"
cd "$APPLE"

echo "== 1. generate + build (app + UI tests) for the simulator"
mise exec -- tuist generate --no-open
if [ -z "$UDID" ]; then
  UDID=$(xcrun simctl list devices available | sed -n 's/^ *iPhone[^)]* (\([0-9A-F-]*\)) (Shutdown)/\1/p' | head -1)
fi
[ -n "$UDID" ] || { echo "ERROR: no available iPhone simulator (create one in Device Hub)" >&2; exit 1; }
echo "simulator UDID: $UDID"
xcrun simctl boot "$UDID" 2>/dev/null || true
# The UI-test scheme: its build action builds the test target and, through
# the dependency, the app — building the app's own scheme would leave the
# UI-test runner unbuilt.
xcodebuild build-for-testing \
  -workspace Herald.xcworkspace -scheme HeraldiOSUITests \
  -destination "id=$UDID" -derivedDataPath "$RUN_DIR/DerivedData" -quiet

APP_BUNDLE="$RUN_DIR/DerivedData/Build/Products/Debug-iphonesimulator/HeraldiOS.app"
[ -d "$APP_BUNDLE" ] || { echo "ERROR: app bundle missing at $APP_BUNDLE" >&2; exit 1; }

echo "== 2. fresh app install"
# Uninstall first: an install over an existing bundle keeps the container, and
# a registered app skips the onboarding this rehearsal drives.
xcrun simctl uninstall "$UDID" "$BUNDLE" 2>/dev/null || true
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
python3 "$SERVER/scripts/acceptance/peer-drive.py" \
  --port 8443 --cert "$HOME/herald-local/certs/server.crt" \
  --code "$PEER_CODE" --user "$PEER_USER" --to "$APP_USER" --messages 3

echo "== 5. scenarios 2+3: F1 (backlog visible) and F2 (history survives relaunch)"
TEST_RUNNER_HERALD_PEER="$PEER_USER" \
xcodebuild test-without-building \
  -workspace Herald.xcworkspace -scheme HeraldiOSUITests \
  -destination "id=$UDID" -derivedDataPath "$RUN_DIR/DerivedData" \
  -only-testing:HeraldiOSUITests/HeraldUIRehearsalTests/test_backlog_sent_while_closed_is_visible_after_launch \
  -only-testing:HeraldiOSUITests/HeraldUIRehearsalTests/test_history_survives_relaunch \
  -quiet
assert_nothing_skipped

echo
echo "== UI rehearsal finished green: items 1, 2 (relaunch form), F1/F2 regressions."
echo "Run artifacts under $RUN_DIR (invites stay here, never in a repository)."
