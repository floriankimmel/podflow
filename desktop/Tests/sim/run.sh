#!/bin/bash
# Run a command with every outside service of an episode simulated on this Mac:
#
#   Tests/sim/run.sh <command...>
#
# Starts the service simulator and a real podflow backend with an empty
# database, sets the environment `Simulation.swift` reads, and stops both when
# the command ends. Nothing reaches Auphonic, YouTube, WordPress, the podcast
# FTP or the shared backend. KEEP_SIM=1 keeps the working folder.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DESKTOP="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/podflow-sim.XXXXXX")"
pids=()
cleanup() {
  [ "${#pids[@]}" -eq 0 ] || { kill "${pids[@]}"; wait "${pids[@]}"; } 2>/dev/null || true
  # Settings of the simulated Macs (Simulation.swift).
  for plist in "$HOME"/Library/Preferences/at.laufendentdecken.podflow.simulation."$(basename "$WORK")".*.plist; do
    [ -e "$plist" ] && defaults delete "$(basename "$plist" .plist)" 2>/dev/null || true
    rm -f "$plist"
  done
  if [ -n "${KEEP_SIM:-}" ]; then echo "Simulation kept in $WORK" >&2; else rm -rf "$WORK"; fi
}
trap cleanup EXIT

mkdir -p "$WORK/episodes"
(cd "$DESKTOP/.." && go build -o "$WORK/sim" ./desktop/Tests/sim) & sim_build=$!
(cd "$DESKTOP/../backend" && go build -o "$WORK/backend" .) & backend_build=$!
wait "$sim_build"
wait "$backend_build"

wait_for() { # wait_for <what> <command...>
  local what="$1"
  shift
  for _ in $(seq 1 100); do "$@" >/dev/null 2>&1 && return; sleep 0.1; done
  echo "sim: $what did not start" >&2
  cat "$WORK"/*.log >&2
  exit 1
}

"$WORK/sim" "$WORK" > "$WORK/sim.log" 2>&1 &
pids+=($!)
wait_for "service simulator" test -f "$WORK/services.env"

backend_port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
WORKSPACE_KEY=sim-workspace PORT="$backend_port" DATABASE_PATH="$WORK/backend.db" "$WORK/backend" > "$WORK/backend.log" 2>&1 &
pids+=($!)
wait_for "backend" curl -sf "http://127.0.0.1:$backend_port/health"

set -a
# shellcheck disable=SC1091
. "$WORK/services.env"
PODFLOW_SIMULATION="$WORK"
PODFLOW_SIM_CLAUDE="$HERE/claude"
PODFLOW_BACKEND_URL="http://127.0.0.1:$backend_port"
PODFLOW_WORKSPACE_KEY=sim-workspace
set +a

echo "Simulated website: $PODFLOW_SITE" >&2
"$@"
