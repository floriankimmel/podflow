#!/bin/bash
# Remote log of the Podflow desktop apps (backend GET /events), newest last.
#   scripts/logs.sh                 last 50 events
#   scripts/logs.sh -e              errors only, with log tail / crash report
#   scripts/logs.sh -n 200 -p 393   200 events of episode 393
# Key: $PODFLOW_WORKSPACE_KEY, else the Podflow Keychain item (macOS may ask once).
set -euo pipefail
URL="${PODFLOW_BACKEND_URL:-https://podflow.withalm-pi.cc}"
limit=50 level="" episode="" detail=0
while getopts "n:p:ewd" o; do
  case $o in
    n) limit=$OPTARG ;; p) episode=$OPTARG ;; e) level=error detail=1 ;;
    w) level=warning ;; d) detail=1 ;; *) sed -n 2,6p "$0"; exit 1 ;;
  esac
done
key="${PODFLOW_WORKSPACE_KEY:-$(security find-generic-password -s at.laufendentdecken.podflow -a PODFLOW_WORKSPACE_KEY -w)}"
curl -fsS -H "X-Workspace-Key: $key" \
  "$URL/events?limit=$limit&level=$level&episode=$episode" |
  jq -r --argjson d "$detail" 'reverse[] |
    "\(.time | sub("T"; " ") | sub("Z"; "")) \(.level | ascii_upcase | .[0:4]) \(.host) v\(.appVersion) \(if .episode then "#" + .episode + " " else "" end)\(.kind): \(.message)"
    + (if $d == 1 and (.detail // "") != "" then "\n" + (.detail | split("\n") | map("    " + .) | join("\n")) else "" end)'
