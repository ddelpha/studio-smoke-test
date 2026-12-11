#!/usr/bin/env bash
# Bonita Tomcat bundle smoke test.
#
# Unzips the bundle, starts it on H2 (its default) or on PostgreSQL, logs in as the
# technical user, calls a few REST APIs, checks the logs and stops it. Does not
# depend on any CI system: run it on any Linux box with the right Java (and psql for
# PostgreSQL), or through ./run-tomcat.sh (Docker).
#
# Usage: smoke-tomcat.sh <bundle.zip> <results-dir>
# Env:   STARTUP_TIMEOUT (s, default 300)   STABILITY_WAIT (s, default 30)
#        BONITA_PORT (default 8080)
#        TECH_USER / TECH_PASSWORD (default install/install, the bundle's defaults)
#        DB_VENDOR: h2 (default) or postgres. For postgres:
#          DB_HOST (required), DB_PORT (5432), DB_USER (bonita), DB_PASSWORD (bpm),
#          DB_NAME (bonita), BDM_DB_NAME (business_data). Both databases must exist and
#          the server must allow prepared transactions (max_prepared_transactions > 0).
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
DB_VENDOR="${DB_VENDOR:-h2}"
DB_HOST="${DB_HOST:-}"; DB_PORT="${DB_PORT:-5432}"
DB_USER="${DB_USER:-bonita}"; DB_PASSWORD="${DB_PASSWORD:-bpm}"
DB_NAME="${DB_NAME:-bonita}"; BDM_DB_NAME="${BDM_DB_NAME:-business_data}"
case "$DB_VENDOR" in
  h2) ;;
  postgres) [[ -n "$DB_HOST" ]] || { echo "DB_HOST is required with DB_VENDOR=postgres" >&2; exit 2; } ;;
  *) echo "unsupported DB_VENDOR: $DB_VENDOR (h2 or postgres)" >&2; exit 2 ;;
esac
SUITE="tomcat-$DB_VENDOR"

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
  if write_reports "$SUITE" "$BUNDLE" "$OUT"; then echo "SMOKE TEST PASSED"; exit 0; else echo "SMOKE TEST FAILED"; exit 1; fi
}

# Authenticated REST call: api <path>  -> sets BODY and HTTP_CODE
BODY=""; HTTP_CODE=000
api() {
  local token; token="$(awk '/X-Bonita-API-Token/{print $7}' "$COOKIES" 2>/dev/null)"
  HTTP_CODE="$(curl -s -m 10 -b "$COOKIES" -H "X-Bonita-API-Token: $token" -o "$WORK/body" -w '%{http_code}' "$URL/$1")"
  BODY="$(cat "$WORK/body" 2>/dev/null)"
}
json_field() { grep -oE "\"$1\":\"[^\"]*\"" | head -1 | cut -d'"' -f4; }

# psql query: pg <database> <sql>  -> single value on stdout
pg() { PGPASSWORD="$DB_PASSWORD" psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$1" -tAX -c "$2" 2>>"$OUT/psql.log"; }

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

# --- 2. PostgreSQL only: database ready, bundle pointed at it -----------------------
if [[ "$DB_VENDOR" == postgres ]]; then
  t0=$(now)
  until pg "$DB_NAME" 'select 1' > /dev/null && pg "$BDM_DB_NAME" 'select 1' > /dev/null; do
    if (( $(now)-t0 > 120 )); then
      record database FAIL "cannot connect to $DB_NAME and $BDM_DB_NAME on $DB_HOST:$DB_PORT within 120s (see psql.log)" $(( $(now)-t0 ))
      finish
    fi
    sleep 2
  done
  pg_version="$(pg "$DB_NAME" 'show server_version' | cut -d' ' -f1)"
  prepared="$(pg "$DB_NAME" 'show max_prepared_transactions')"
  if [[ "${prepared:-0}" -eq 0 ]]; then
    record database FAIL "PostgreSQL $pg_version has max_prepared_transactions=0: Bonita needs prepared transactions" $(( $(now)-t0 ))
    finish
  fi
  # Point the bundle at PostgreSQL, for both the engine and the business data (BDM).
  props="$HOME_DIR/setup/database.properties"
  set_prop() { sed -i "s|^$1=.*|$1=$2|" "$props"; }
  for prefix in db bdm.db; do
    set_prop "$prefix.vendor" postgres
    set_prop "$prefix.server.name" "$DB_HOST"
    set_prop "$prefix.server.port" "$DB_PORT"
    set_prop "$prefix.user" "$DB_USER"
    set_prop "$prefix.password" "$DB_PASSWORD"
  done
  set_prop db.database.name "$DB_NAME"
  set_prop bdm.db.database.name "$BDM_DB_NAME"
  cp "$props" "$OUT/database.properties"
fi

# --- 3. Setup + start --------------------------------------------------------------
# -Dh2.noconfirm: accept the default H2 database without the interactive prompt
# (ignored on PostgreSQL).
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

# --- 4. Login as the technical user ------------------------------------------------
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

# --- 5. PostgreSQL only: the engine really runs on it (not a silent H2 fallback) ------
if [[ "$DB_VENDOR" == postgres ]]; then
  tables="$(pg "$DB_NAME" "select count(*) from information_schema.tables where table_schema='public'")"
  tenants="$(pg "$DB_NAME" 'select count(*) from tenant')"
  h2_files="$(find "$HOME_DIR" -name '*.mv.db' 2>/dev/null | wc -l)"
  if [[ "${tables:-0}" -gt 0 && "${tenants:-0}" -gt 0 && "$h2_files" -eq 0 ]]; then
    record database PASS "engine schema in PostgreSQL $pg_version on $DB_HOST ($tables tables, $tenants tenant), BDM database $BDM_DB_NAME reachable, no H2 files"
  else
    record database FAIL "PostgreSQL $DB_NAME has ${tables:-?} tables and ${tenants:-?} tenants, $h2_files H2 files in the bundle (see psql.log)"
  fi
fi

# --- 6. The bundle is the version its file name says -------------------------------
reported="$(json_field branding_version_with_date <<<"$session")"
expected="$(basename "$BUNDLE" .zip | sed -E 's/^Bonita[A-Za-z]*-//')"
if [[ -n "$reported" && "$reported" == "$expected" ]]; then
  record version PASS "bundle reports $reported (engine $(json_field version <<<"$session"))"
else
  record version FAIL "bundle reports '$reported', file name says '$expected'"
fi

# --- 7. Engine and REST API work ---------------------------------------------------
api API/system/tenant/unusedId; tenant="$BODY"; tenant_code=$HTTP_CODE
api 'API/living/application?p=0&c=50'; apps="$BODY"; apps_code=$HTTP_CODE
n_apps="$(grep -o '"token":' <<<"$apps" | wc -l)"
if [[ "$tenant_code" == 200 && "$(json_field paused <<<"$tenant")" == false && "$apps_code" == 200 && "$n_apps" -gt 0 ]]; then
  record rest-api PASS "tenant running, $n_apps applications installed ($(grep -oE '"displayName":"[^"]*"' <<<"$apps" | cut -d'"' -f4 | paste -sd, -))"
else
  record rest-api FAIL "tenant API $tenant_code (paused=$(json_field paused <<<"$tenant")), applications API $apps_code ($n_apps apps)"
fi

# --- 8. Still alive after a short wait ---------------------------------------------
sleep "$STABILITY_WAIT"
api API/system/session/unusedId
if [[ "$HTTP_CODE" == 200 ]]; then record stability PASS "still answering after ${STABILITY_WAIT}s" "$STABILITY_WAIT"
else record stability FAIL "session API answered $HTTP_CODE after ${STABILITY_WAIT}s" "$STABILITY_WAIT"; fi

# --- 9. No errors in the logs ------------------------------------------------------
LOGS="$HOME_DIR/server/logs"
errors="$(grep -cE '\| (ERROR|SEVERE) +\|' "$LOGS/bonita.log" 2>/dev/null)"; errors="${errors:-0}"
incidents="$(wc -c < "$LOGS/incidents.log" 2>/dev/null || echo 0)"
if [[ "$errors" -eq 0 && "$incidents" -eq 0 ]]; then
  record no-log-errors PASS "no ERROR entries in bonita.log, incidents.log empty"
else
  record no-log-errors FAIL "$errors ERROR entries in bonita.log, incidents.log is $incidents bytes (see logs/)"
fi

# --- 10. Clean shutdown -------------------------------------------------------------
t0=$(now)
"$HOME_DIR/stop-bonita.sh" > "$OUT/stop-bonita.log" 2>&1
while pgrep -f "catalina.base=$HOME_DIR/server" > /dev/null && (( $(now)-t0 < 60 )); do sleep 2; done
if pgrep -f "catalina.base=$HOME_DIR/server" > /dev/null; then
  record shutdown FAIL "Tomcat still running 60s after stop-bonita.sh" $(( $(now)-t0 ))
else
  record shutdown PASS "stopped cleanly" $(( $(now)-t0 ))
fi

finish
