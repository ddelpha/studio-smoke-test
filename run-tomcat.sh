#!/usr/bin/env bash
# Run the Tomcat bundle smoke test locally in a clean Docker container.
# Usage: ./run-tomcat.sh [bundle.zip]   (default: the Bonita*.zip bundle in binaries/)
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE="${1:-$(ls binaries/Bonita*.zip | grep -v Studio | head -1)}"
RESULTS="results/tomcat"
rm -rf "$RESULTS"; mkdir -p "$RESULTS"
chmod a+rwx "$RESULTS"   # the container runs as its own user (tester), whatever the host uid is

# The bundle refuses any Java but the one it was built for: read it from start-bonita.sh.
JAVA_VERSION="$( (unzip -p "$BUNDLE" '*/start-bonita.sh' | grep -oE 'java_version" != "[0-9]+"' | grep -oE '[0-9]+' | head -1) 2>/dev/null || true)"
JAVA_VERSION="${JAVA_VERSION:-17}"
echo "Bundle $(basename "$BUNDLE") needs Java $JAVA_VERSION"

docker build -q --build-arg JAVA_VERSION="$JAVA_VERSION" -t "bonita-smoke-tomcat:java$JAVA_VERSION" docker/tomcat > /dev/null
docker run --rm \
  -e STARTUP_TIMEOUT -e STABILITY_WAIT -e TECH_USER -e TECH_PASSWORD \
  -v "$PWD/scripts:/scripts:ro" \
  -v "$(cd "$(dirname "$BUNDLE")" && pwd):/bundle:ro" \
  -v "$PWD/$RESULTS:/results" \
  "bonita-smoke-tomcat:java$JAVA_VERSION" \
  /scripts/smoke-tomcat.sh "/bundle/$(basename "$BUNDLE")" /results
