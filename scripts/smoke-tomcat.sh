#!/usr/bin/env bash
# Bonita Tomcat bundle smoke test.
#
# Unzips the bundle, starts it with its default (H2) configuration, logs in as the
# technical user, calls a few REST APIs, checks the logs and stops it. Does not
# depend on any CI system: run it on any Linux box with the right Java, or through
# ./run-tomcat.sh (Docker).
#
# Usage: smoke-tomcat.sh <bundle.zip> <results-dir>
# Env:   STARTUP_TIMEOUT (s, default 300)   STABILITY_WAIT (s, default 30)
#        BONITA_PORT (default 8080)
#        TECH_USER / TECH_PASSWORD (default install/install, the bundle's defaults)
# Exit:  0 = all checks passed, 1 = a check failed, 2 = bad usage

set -uo pipefail

BUNDLE="${1:-}"; OUT="${2:-}"
if [[ ! -f "$BUNDLE" || -z "$OUT" ]]; then
  echo "usage: $0 <bundle.zip> <results-dir>" >&2; exit 2
fi
STARTUP_TIMEOUT="${STARTUP_TIMEOUT:-300}"
STABILITY_WAIT="${STABILITY_WAIT:-30}"
PORT="${BONITA_PORT:-8080}"
TECH_USER="${TECH_USER:-install}"; TECH_PASSWORD="${TECH_PASSWORD:-install}"
URL="http://localhost:$PORT/bonita"

mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d)"; COOKIES="$WORK/cookies"; HOME_DIR=""

source "$(dirname "$0")/lib/report.sh"

cleanup() {
  [[ -n "$HOME_DIR" ]] && pkill -f "catalina.base=$HOME_DIR/server" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

finish() { # copy evidence, write reports, exit
  if [[ -n "$HOME_DIR" && -d "$HOME_DIR/server/logs" ]]; then
    mkdir -p "$OUT/logs"; cp "$HOME_DIR"/server/logs/* "$OUT/logs/" 2>/dev/null
  fi
  chmod -R a+rX "$OUT" 2>/dev/null   # Tomcat's logs are owner-only; the host must read the results
  if write_reports tomcat "$BUNDLE" "$OUT"; then echo "SMOKE TEST PASSED"; exit 0; else echo "SMOKE TEST FAILED"; exit 1; fi
}

# Authenticated REST call: api <path>  -> sets BODY and HTTP_CODE
BODY=""; HTTP_CODE=000
api() {
  local token; token="$(awk '/X-Bonita-API-Token/{print $7}' "$COOKIES" 2>/dev/null)"
  HTTP_CODE="$(curl -s -m 10 -b "$COOKIES" -H "X-Bonita-API-Token: $token" -o "$WORK/body" -w '%{http_code}' "$URL/$1")"
  BODY="$(cat "$WORK/body" 2>/dev/null)"
}
json_field() { grep -oE "\"$1\":\"[^\"]*\"" | head -1 | cut -d'"' -f4; }

# --- 1. Unpack --------------------------------------------------------------------
t0=$(now)
if ! unzip -q "$BUNDLE" -d "$WORK/bundle" 2> "$OUT/unzip.log"; then
  record unpack FAIL "bundle is not a valid zip (see unzip.log)" $(( $(now)-t0 )); finish
fi
HOME_DIR="$(dirname "$(find "$WORK/bundle" -maxdepth 2 -name start-bonita.sh | head -1)")"
if [[ ! -x "$HOME_DIR/start-bonita.sh" ]]; then
  record unpack FAIL "no start-bonita.sh in the bundle" $(( $(now)-t0 )); finish
fi
record unpack PASS "unpacked $(basename "$HOME_DIR")" $(( $(now)-t0 ))

# --- 2. Setup + start --------------------------------------------------------------
# -Dh2.noconfirm: accept the default H2 database without the interactive prompt.
t0=$(now)
"$HOME_DIR/start-bonita.sh" -Dh2.noconfirm > "$OUT/start-bonita.log" 2>&1
rc=$?
if [[ $rc -ne 0 ]]; then
  record start FAIL "start-bonita.sh exit code $rc: $(grep -E 'ERROR|Invalid' "$OUT/start-bonita.log" | head -1)" $(( $(now)-t0 ))
  finish
fi
code=000
while (( $(now)-t0 < STARTUP_TIMEOUT )); do
  code="$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$URL/")"
  [[ "$code" == 200 ]] && break
  sleep 3
done
if [[ "$code" == 200 ]]; then
  record start PASS "$URL/ answered 200" $(( $(now)-t0 ))
else
  record start FAIL "$URL/ did not answer 200 within ${STARTUP_TIMEOUT}s (last: $code)" $(( $(now)-t0 ))
  finish
fi

# --- 3. Login as the technical user ------------------------------------------------
code="$(curl -s -m 10 -c "$COOKIES" -o /dev/null -w '%{http_code}' \
  --data-urlencode "username=$TECH_USER" --data-urlencode "password=$TECH_PASSWORD" \
  -d redirect=false "$URL/loginservice")"
api API/system/session/unusedId; session="$BODY"
if [[ "$code" == 204 && "$HTTP_CODE" == 200 && "$(json_field user_name <<<"$session")" == "$TECH_USER" ]]; then
  record login PASS "logged in as $TECH_USER"
else
  record login FAIL "login answered $code, session API answered $HTTP_CODE"
  finish
fi

# --- 4. The bundle is the version its file name says -------------------------------
reported="$(json_field branding_version_with_date <<<"$session")"
expected="$(basename "$BUNDLE" .zip | sed -E 's/^Bonita[A-Za-z]*-//')"
if [[ -n "$reported" && "$reported" == "$expected" ]]; then
  record version PASS "bundle reports $reported (engine $(json_field version <<<"$session"))"
else
  record version FAIL "bundle reports '$reported', file name says '$expected'"
fi

# --- 5. Engine and REST API work ---------------------------------------------------
api API/system/tenant/unusedId; tenant="$BODY"; tenant_code=$HTTP_CODE
api 'API/living/application?p=0&c=50'; apps="$BODY"; apps_code=$HTTP_CODE
n_apps="$(grep -o '"token":' <<<"$apps" | wc -l)"
if [[ "$tenant_code" == 200 && "$(json_field paused <<<"$tenant")" == false && "$apps_code" == 200 && "$n_apps" -gt 0 ]]; then
  record rest-api PASS "tenant running, $n_apps applications installed ($(grep -oE '"displayName":"[^"]*"' <<<"$apps" | cut -d'"' -f4 | paste -sd, -))"
else
  record rest-api FAIL "tenant API $tenant_code (paused=$(json_field paused <<<"$tenant")), applications API $apps_code ($n_apps apps)"
fi

# --- 6. Still alive after a short wait ---------------------------------------------
sleep "$STABILITY_WAIT"
api API/system/session/unusedId
if [[ "$HTTP_CODE" == 200 ]]; then record stability PASS "still answering after ${STABILITY_WAIT}s" "$STABILITY_WAIT"
else record stability FAIL "session API answered $HTTP_CODE after ${STABILITY_WAIT}s" "$STABILITY_WAIT"; fi

# --- 7. No errors in the logs ------------------------------------------------------
LOGS="$HOME_DIR/server/logs"
errors="$(grep -cE '\| (ERROR|SEVERE) +\|' "$LOGS/bonita.log" 2>/dev/null)"; errors="${errors:-0}"
incidents="$(wc -c < "$LOGS/incidents.log" 2>/dev/null || echo 0)"
if [[ "$errors" -eq 0 && "$incidents" -eq 0 ]]; then
  record no-log-errors PASS "no ERROR entries in bonita.log, incidents.log empty"
else
  record no-log-errors FAIL "$errors ERROR entries in bonita.log, incidents.log is $incidents bytes (see logs/)"
fi

# --- 8. Clean shutdown -------------------------------------------------------------
t0=$(now)
"$HOME_DIR/stop-bonita.sh" > "$OUT/stop-bonita.log" 2>&1
while pgrep -f "catalina.base=$HOME_DIR/server" > /dev/null && (( $(now)-t0 < 60 )); do sleep 2; done
if pgrep -f "catalina.base=$HOME_DIR/server" > /dev/null; then
  record shutdown FAIL "Tomcat still running 60s after stop-bonita.sh" $(( $(now)-t0 ))
else
  record shutdown PASS "stopped cleanly" $(( $(now)-t0 ))
fi

finish
