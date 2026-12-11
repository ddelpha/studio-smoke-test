#!/usr/bin/env bash
# Run the Linux smoke test locally in a clean Docker container.
# Usage: ./run-linux.sh [installer.run]   (default: the .run file in binaries/)
set -euo pipefail
cd "$(dirname "$0")"

INSTALLER="${1:-$(ls binaries/*.run | head -1)}"
RESULTS="results/linux"
rm -rf "$RESULTS"; mkdir -p "$RESULTS"
chmod a+rwx "$RESULTS"   # the container runs as its own user (tester), whatever the host uid is

docker build -q -t studio-smoke-linux docker/linux > /dev/null
docker run --rm \
  -e HOME=/tmp/home \
  -e STARTUP_TIMEOUT -e STABILITY_WAIT \
  -v "$PWD/scripts:/scripts:ro" \
  -v "$(cd "$(dirname "$INSTALLER")" && pwd):/installer:ro" \
  -v "$PWD/$RESULTS:/results" \
  studio-smoke-linux \
  bash -c "mkdir -p \$HOME && /scripts/smoke-linux.sh /installer/$(basename "$INSTALLER") /results" \
  2> >(grep -viE 'xkb|keysym|not fatal' >&2)
