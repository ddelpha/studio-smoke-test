#!/usr/bin/env bash
# Run the Tomcat bundle smoke test locally in a clean Docker container.
# Usage: [DB=h2|postgres] [PG_VERSION=15] ./run-tomcat.sh [bundle.zip]
#        (default bundle: the Bonita*.zip bundle in binaries/; default DB: h2)
# With DB=postgres, a PostgreSQL container is started next to the test on a private
# network, and removed afterwards.
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE="${1:-$(ls binaries/Bonita*.zip | grep -v Studio | head -1)}"
DB="${DB:-h2}"
PG_VERSION="${PG_VERSION:-15}"
RESULTS="results/tomcat-$DB"
rm -rf "$RESULTS"; mkdir -p "$RESULTS"
chmod a+rwx "$RESULTS"   # the container runs as its own user (tester), whatever the host uid is

# The bundle refuses any Java but the one it was built for: read it from start-bonita.sh.
JAVA_VERSION="$( (unzip -p "$BUNDLE" '*/start-bonita.sh' | grep -oE 'java_version" != "[0-9]+"' | grep -oE '[0-9]+' | head -1) 2>/dev/null || true)"
JAVA_VERSION="${JAVA_VERSION:-17}"
echo "Bundle $(basename "$BUNDLE") needs Java $JAVA_VERSION, database: $DB"

docker build -q --build-arg JAVA_VERSION="$JAVA_VERSION" -t "bonita-smoke-tomcat:java$JAVA_VERSION" docker/tomcat > /dev/null

DB_ARGS=()
if [[ "$DB" == postgres ]]; then
  NET="bonita-smoke-$$"; PG="bonita-smoke-pg-$$"
  trap 'docker rm -f "$PG" > /dev/null 2>&1; docker network rm "$NET" > /dev/null 2>&1' EXIT
  docker network create "$NET" > /dev/null
  # max_prepared_transactions: Bonita uses XA transactions and won't start without it.
  docker run -d --name "$PG" --network "$NET" \
    -e POSTGRES_USER=bonita -e POSTGRES_PASSWORD=bpm -e POSTGRES_DB=bonita \
    -v "$PWD/docker/tomcat/postgres-init.sql:/docker-entrypoint-initdb.d/init.sql:ro" \
    "postgres:$PG_VERSION" -c max_prepared_transactions=100 > /dev/null
  DB_ARGS=(--network "$NET" -e DB_VENDOR=postgres -e DB_HOST="$PG")
  echo "PostgreSQL $PG_VERSION started"
fi

status=0
docker run --rm "${DB_ARGS[@]}" \
  -e STARTUP_TIMEOUT -e STABILITY_WAIT -e TECH_USER -e TECH_PASSWORD \
  -v "$PWD/scripts:/scripts:ro" \
  -v "$(cd "$(dirname "$BUNDLE")" && pwd):/bundle:ro" \
  -v "$PWD/$RESULTS:/results" \
  "bonita-smoke-tomcat:java$JAVA_VERSION" \
  /scripts/smoke-tomcat.sh "/bundle/$(basename "$BUNDLE")" /results || status=$?
[[ "$DB" == postgres ]] && docker logs "$PG" > "$RESULTS/postgres.log" 2>&1
exit $status
