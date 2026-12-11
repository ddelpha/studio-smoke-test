#!/usr/bin/env bash
# Bonita Studio smoke test — Linux.
#
# Installs Studio from its .run installer, starts it on a virtual display, and
# checks that it is healthy. Does not depend on any CI system: run it on any
# Linux box with Xvfb + GTK3 + WebKitGTK, or through ./run-linux.sh (Docker).
#
# Usage: smoke-linux.sh <installer.run> <results-dir>
# Env:   STARTUP_TIMEOUT (s, default 300)   STABILITY_WAIT (s, default 30)
# Exit:  0 = all checks passed, 1 = a check failed, 2 = bad usage

set -uo pipefail

INSTALLER="${1:-}"; OUT="${2:-}"
if [[ ! -f "$INSTALLER" || -z "$OUT" ]]; then
  echo "usage: $0 <installer.run> <results-dir>" >&2; exit 2
fi
STARTUP_TIMEOUT="${STARTUP_TIMEOUT:-300}"
STABILITY_WAIT="${STABILITY_WAIT:-30}"

mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"; PREFIX="$WORK/studio"
LOG="$PREFIX/workspace/.metadata/.log"
export SMOKE_BROWSER_LOG="$OUT/browser-urls.log"; : > "$SMOKE_BROWSER_LOG"

source "$(dirname "$0")/lib/report.sh"

STUDIO_PID=""; XVFB_PID=""
cleanup() {
  [[ -n "$STUDIO_PID" ]] && kill "$STUDIO_PID" 2>/dev/null
  pkill -f "$PREFIX/jre/bin/java" 2>/dev/null
  [[ -n "$XVFB_PID" ]] && kill "$XVFB_PID" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

finish() { # copy evidence, write reports, exit
  [[ -n "${DISPLAY:-}" ]] && import -window root "$OUT/screenshot.png" 2>/dev/null
  [[ -f "$LOG" ]] && cp "$LOG" "$OUT/workspace.log"
  if write_reports linux "$INSTALLER" "$OUT"; then echo "SMOKE TEST PASSED"; exit 0; else echo "SMOKE TEST FAILED"; exit 1; fi
}

# --- 1. Install -------------------------------------------------------------
t0=$(now)
cp "$INSTALLER" "$WORK/installer.run" && chmod +x "$WORK/installer.run"
if "$WORK/installer.run" --mode unattended --prefix "$PREFIX" > "$OUT/install.log" 2>&1 \
   && [[ -x "$PREFIX/BonitaStudioCommunity" || -x "$PREFIX/BonitaStudioSubscription" ]]; then
  record install PASS "installed to $PREFIX" $(( $(now)-t0 ))
else
  record install FAIL "installer failed or launcher missing (see install.log)" $(( $(now)-t0 )); finish
fi
LAUNCHER="$(ls "$PREFIX"/BonitaStudio{Community,Subscription} 2>/dev/null | head -1)"

# --- 2. Start Studio and wait for the health endpoint -------------------------
if [[ -z "${DISPLAY:-}" ]]; then
  Xvfb :99 -screen 0 1600x1000x24 > /dev/null 2>&1 & XVFB_PID=$!
  export DISPLAY=:99; sleep 2
fi
t0=$(now)
( cd "$PREFIX" && exec dbus-launch --exit-with-session "$LAUNCHER" ) > "$OUT/studio-console.log" 2>&1 &
STUDIO_PID=$!

STATUS=""; PORT=""
while (( $(now)-t0 < STARTUP_TIMEOUT )); do
  if ! pgrep -f "$PREFIX/jre/bin/java" > /dev/null && (( $(now)-t0 > 20 )); then
    record startup FAIL "Studio process exited during startup (see studio-console.log)" $(( $(now)-t0 )); finish
  fi
  PORT="$(grep -oE 'Healthcheck server started on port [0-9]+' "$LOG" 2>/dev/null | grep -oE '[0-9]+$' | tail -1)"
  [[ -n "$PORT" ]] && STATUS="$(curl -s -m 5 "http://localhost:$PORT/api/workspace/status/")"
  [[ "$STATUS" == *alive* ]] && break
  sleep 5
done
if [[ "$STATUS" == *alive* ]]; then
  record startup PASS "health endpoint on port $PORT answered '$STATUS'" $(( $(now)-t0 ))
else
  record startup FAIL "no healthy answer within ${STARTUP_TIMEOUT}s (port='$PORT', answer='$STATUS')" $(( $(now)-t0 )); finish
fi

# --- 3. Still alive after a short wait (catches crash-after-startup) ----------
sleep "$STABILITY_WAIT"
STATUS="$(curl -s -m 5 "http://localhost:$PORT/api/workspace/status/")"
if [[ "$STATUS" == *alive* ]]; then
  record stability PASS "still healthy after ${STABILITY_WAIT}s" "$STABILITY_WAIT"
else
  record stability FAIL "health endpoint stopped answering after ${STABILITY_WAIT}s" "$STABILITY_WAIT"
fi

# --- 4. No errors in the workspace log ----------------------------------------
# Eclipse log severity: 1=INFO 2=WARNING 4=ERROR. Only errors fail the test.
ERRORS="$(grep -cE '^!ENTRY [^ ]+ 4 ' "$LOG" 2>/dev/null)"; ERRORS="${ERRORS:-0}"
if [[ "$ERRORS" == 0 ]]; then
  record no-log-errors PASS "no ERROR entries in workspace log"
else
  record no-log-errors FAIL "$ERRORS ERROR entries in workspace log (see workspace.log)"
fi

finish
