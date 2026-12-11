#!/usr/bin/env bash
# Run the Windows smoke test locally in a Windows 11 VM (dockur/windows, needs KVM).
#
# First run: installs Windows once into docker/windows/golden (~15-20 min, ~8 GB download).
# Every run: copies the golden disk (fresh Windows each time), boots it, runs
#            scripts/smoke-windows.ps1 on the installer, collects results/windows.
#
# Usage: ./run-windows.sh [installer.exe]   (default: the .exe file in binaries/)
# Watch the VM live at http://localhost:8006 while it runs.
set -euo pipefail
cd "$(dirname "$0")"

INSTALLER="${1:-$(ls binaries/*.exe | head -1)}"
GOLDEN=docker/windows/golden
RUN=docker/windows/run
SHARED=docker/windows/shared
RESULTS=results/windows
IMAGE=docker.io/dockurr/windows
TIMEOUT_MIN="${TIMEOUT_MIN:-40}"
WIN_VERSION="${WIN_VERSION:-11}"

start_vm() { # $1 = storage dir
  docker rm -f studio-smoke-windows > /dev/null 2>&1 || true
  docker run -d --name studio-smoke-windows \
    -e VERSION="$WIN_VERSION" -e RAM_SIZE=8G -e CPU_CORES=4 \
    -p 8006:8006 --device=/dev/kvm --device=/dev/net/tun --cap-add NET_ADMIN \
    -v "$PWD/$1:/storage" -v "$PWD/docker/windows/oem:/oem:ro" -v "$PWD/$SHARED:/shared" \
    --stop-timeout 120 "$IMAGE" > /dev/null
  echo "VM started — watch it at http://localhost:8006"
}

wait_for() { # $1 = file in shared/results that means "done"
  local deadline=$(( $(date +%s) + TIMEOUT_MIN*60 ))
  until [[ -f "$SHARED/results/$1" ]]; do
    if (( $(date +%s) > deadline )); then echo "timeout after ${TIMEOUT_MIN} min" >&2; return 1; fi
    if ! docker ps -q -f name=studio-smoke-windows | grep -q .; then echo "VM stopped unexpectedly" >&2; return 1; fi
    sleep 20
  done
  docker stop studio-smoke-windows > /dev/null 2>&1 || true   # agent already shut Windows down
}

reset_shared() {
  rm -rf "$SHARED"; mkdir -p "$SHARED/job" "$SHARED/results" "$SHARED/scripts"
  cp scripts/smoke-windows.ps1 "$SHARED/scripts/"
}

# --- 1. Golden image (only once) ----------------------------------------------
if [[ ! -f "$GOLDEN/.ready" ]]; then
  echo "== Preparing golden Windows $WIN_VERSION image (one time, ~15-20 min)"
  TIMEOUT_MIN=$(( TIMEOUT_MIN > 60 ? TIMEOUT_MIN : 60 ))
  mkdir -p "$GOLDEN"; reset_shared; touch "$SHARED/job/prepare"
  start_vm "$GOLDEN"
  wait_for ready
  docker rm -f studio-smoke-windows > /dev/null 2>&1 || true
  touch "$GOLDEN/.ready"
  echo "== Golden image ready"
fi

# --- 2. Fresh copy of the golden disk ------------------------------------------
echo "== Copying golden disk (fresh Windows for this run)"
rm -rf "$RUN"; mkdir -p "$RUN"
cp -a --sparse=always "$GOLDEN"/. "$RUN"/

# --- 3. Run the smoke test -------------------------------------------------------
reset_shared
ln "$INSTALLER" "$SHARED/job/" 2>/dev/null || cp "$INSTALLER" "$SHARED/job/"
touch "$SHARED/job/run"
start_vm "$RUN"
echo "== Running smoke test on $(basename "$INSTALLER")"
STATUS=0; wait_for exit-code || STATUS=1
docker rm -f studio-smoke-windows > /dev/null 2>&1 || true

rm -rf "$RESULTS"; mkdir -p "$RESULTS"; cp -a "$SHARED/results"/. "$RESULTS"/
rm -rf "$RUN"
if [[ $STATUS == 0 ]]; then
  grep -E '"(name|result)"' "$RESULTS/summary.json" | paste - - | sed 's/[",]//g'
  exit "$(cat "$RESULTS/exit-code" | tr -dc 0-9)"
fi
exit 1
