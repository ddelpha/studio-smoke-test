#!/usr/bin/env bash
# Bonita Studio smoke test — macOS.
#
# Same checks as smoke-linux.sh: install from the .dmg, start Studio, wait for its
# health endpoint, check it stays up, check the workspace log has no errors.
# Needs a logged-in GUI session (true on GitHub macos-* runners and on a Mac mini).
# Written for bash 3.2 (macOS default).
#
# Usage: smoke-macos.sh <installer.dmg> <results-dir>
# Env:   STARTUP_TIMEOUT (s, default 300)   STABILITY_WAIT (s, default 30)
# Exit:  0 = all checks passed, 1 = a check failed, 2 = bad usage

set -uo pipefail

INSTALLER="${1:-}"; OUT="${2:-}"
if [ ! -f "$INSTALLER" ] || [ -z "$OUT" ]; then
  echo "usage: $0 <installer.dmg> <results-dir>" >&2; exit 2
fi
STARTUP_TIMEOUT="${STARTUP_TIMEOUT:-300}"
STABILITY_WAIT="${STABILITY_WAIT:-30}"
source "$(dirname "$0")/lib/report.sh"

mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"; MNT="$WORK/mnt"; PREFIX="$WORK/Applications"
mkdir -p "$MNT" "$PREFIX"
APP=""; LOG=""

cleanup() {
  [ -n "$APP" ] && pkill -f "$APP/" 2>/dev/null
  hdiutil detach "$MNT" -quiet 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

find_log() { # Studio's workspace may live inside the bundle or under $HOME
  find "$APP" "$HOME/Library" "$HOME" -maxdepth 6 -path '*/.metadata/.log' -newer "$WORK" 2>/dev/null | head -1
}

finish() {
  screencapture -x "$OUT/screenshot.png" 2>/dev/null
  [ -n "$LOG" ] && [ -f "$LOG" ] && cp "$LOG" "$OUT/workspace.log"
  if write_reports macos "$INSTALLER" "$OUT"; then echo "SMOKE TEST PASSED"; exit 0; else echo "SMOKE TEST FAILED"; exit 1; fi
}

# Studio is shipped for x86_64; Apple Silicon Macs run it through Rosetta, like customers do.
if [ "$(uname -m)" = arm64 ] && ! /usr/bin/pgrep -q oahd; then
  softwareupdate --install-rosetta --agree-to-license > "$OUT/rosetta.log" 2>&1
fi

# --- 1. Install: mount the dmg and copy the .app, as a user would -----------------
t0=$(now)
if hdiutil attach "$INSTALLER" -nobrowse -readonly -mountpoint "$MNT" > "$OUT/install.log" 2>&1; then
  SRC="$(find "$MNT" -maxdepth 1 -name 'BonitaStudio*.app' | head -1)"
  [ -n "$SRC" ] && cp -R "$SRC" "$PREFIX/" >> "$OUT/install.log" 2>&1
  APP="$PREFIX/$(basename "${SRC:-none}")"
  hdiutil detach "$MNT" -quiet
fi
BIN="$(find "$APP/Contents/MacOS" -maxdepth 1 -type f -perm -u+x 2>/dev/null | head -1)"
if [ -n "$BIN" ]; then
  record install PASS "copied $(basename "$APP") to $PREFIX" $(( $(now)-t0 ))
else
  record install FAIL "could not mount the dmg or find the .app launcher (see install.log)" $(( $(now)-t0 )); finish
fi

# Gatekeeper: the shipped app must be signed and notarized, or users get a warning.
if spctl --assess --type execute "$APP" >> "$OUT/install.log" 2>&1; then
  record gatekeeper PASS "app is signed and accepted by Gatekeeper"
else
  record gatekeeper FAIL "Gatekeeper rejects the app: users would see an 'unidentified developer' warning"
fi

# --- 2. Start Studio and wait for the health endpoint -----------------------------
t0=$(now)
"$BIN" > "$OUT/studio-console.log" 2>&1 &

STATUS=""; PORT=""
while [ $(( $(now)-t0 )) -lt "$STARTUP_TIMEOUT" ]; do
  if ! pgrep -f "$APP/" > /dev/null && [ $(( $(now)-t0 )) -gt 20 ]; then
    record startup FAIL "Studio process exited during startup (see studio-console.log)" $(( $(now)-t0 )); finish
  fi
  [ -z "$LOG" ] && LOG="$(find_log)"
  if [ -n "$LOG" ]; then
    PORT="$(grep -oE 'Healthcheck server started on port [0-9]+' "$LOG" | grep -oE '[0-9]+$' | tail -1)"
    [ -n "$PORT" ] && STATUS="$(curl -s -m 5 "http://localhost:$PORT/api/workspace/status/")"
  fi
  case "$STATUS" in *alive*) break ;; esac
  sleep 5
done
case "$STATUS" in
  *alive*) record startup PASS "health endpoint on port $PORT answered '$STATUS'" $(( $(now)-t0 )) ;;
  *) record startup FAIL "no healthy answer within ${STARTUP_TIMEOUT}s (log='$LOG', port='$PORT', answer='$STATUS')" $(( $(now)-t0 )); finish ;;
esac

# --- 3. Still alive after a short wait ---------------------------------------------
sleep "$STABILITY_WAIT"
STATUS="$(curl -s -m 5 "http://localhost:$PORT/api/workspace/status/")"
case "$STATUS" in
  *alive*) record stability PASS "still healthy after ${STABILITY_WAIT}s" "$STABILITY_WAIT" ;;
  *) record stability FAIL "health endpoint stopped answering after ${STABILITY_WAIT}s" "$STABILITY_WAIT" ;;
esac

# --- 4. No errors in the workspace log (Eclipse severity 4 = ERROR) ----------------
ERRORS="$(grep -cE '^!ENTRY [^ ]+ 4 ' "$LOG" 2>/dev/null)"; ERRORS="${ERRORS:-0}"
if [ "$ERRORS" = 0 ]; then
  record no-log-errors PASS "no ERROR entries in workspace log"
else
  record no-log-errors FAIL "$ERRORS ERROR entries in workspace log (see workspace.log)"
fi

finish
