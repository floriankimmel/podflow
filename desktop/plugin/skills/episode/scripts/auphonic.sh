#!/bin/bash
# Auphonic API calls for the episode flow. bash + curl + jq only.
#
#   auphonic.sh create <title> <output-basename>   create production from preset, held for review; prints uuid
#                                                  (once per episode folder: a second call prints the same uuid)
#   auphonic.sh upload <uuid> <file> [max-seconds] upload the input video in the background and wait for it;
#                                                  exit 0 uploaded, 3 still uploading (call again), 1 error
#   auphonic.sh start <uuid>                       start processing
#   auphonic.sh wait <uuid> [max-seconds]          poll until done; exit 0 done, 3 still running, 1 error
#   auphonic.sh transcript <uuid> <out-file>       download the speech-recognition transcript (txt)
#   auphonic.sh metadata <uuid> <title> <summary-file> <tags-csv>
#   auphonic.sh cover <uuid> <image-file>           set the cover (artwork of audio files and YouTube video)
#   auphonic.sh ready <uuid> [max-seconds]         before publish: restart processing if metadata/cover changed the
#                                                  production (status 15), then wait; exit 0 done, 3 running, 1 error
#   auphonic.sh publish <uuid>                     release the held production (once: a second call does nothing)
#   auphonic.sh youtube-url <uuid> [max-seconds]   print the YouTube URL once released; with max-seconds poll
#                                                  for it, exit 3 when it is still missing
#   auphonic.sh details <uuid>                     print production JSON
#
# Env: AUPHONIC_API_KEY (bearer) or AUPHONIC_USER + AUPHONIC_PWD (basic),
#      AUPHONIC_PRESET (preset uuid), AUPHONIC_BASE (default https://auphonic.com).
#
# The preset must carry the outgoing services (YouTube, audio server) and, for
# interview compilations, speech recognition with a transcript (txt) output file.
set -euo pipefail

BASE="${AUPHONIC_BASE:-https://auphonic.com}"

auth() {
  if [ -n "${AUPHONIC_API_KEY:-}" ]; then
    AUTH=(-H "Authorization: bearer ${AUPHONIC_API_KEY}")
  elif [ -n "${AUPHONIC_USER:-}" ] && [ -n "${AUPHONIC_PWD:-}" ]; then
    AUTH=(-u "${AUPHONIC_USER}:${AUPHONIC_PWD}")
  else
    echo "auphonic: set AUPHONIC_API_KEY or AUPHONIC_USER/AUPHONIC_PWD" >&2
    exit 2
  fi
}

# api <method> <path> [curl args...] -> response body; fails on HTTP >= 400.
api() {
  local method="$1" path="$2"
  shift 2
  local out code
  out="$(mktemp)"
  if ! code="$(curl -sS -L -o "$out" -w '%{http_code}' -X "$method" "${AUTH[@]}" "$@" "${BASE}${path}")"; then
    echo "auphonic: ${method} ${path} failed (network error)" >&2
    rm -f "$out"
    return 1
  fi
  if [ "$code" -ge 400 ]; then
    echo "auphonic: ${method} ${path} failed (HTTP ${code}): $(head -c 500 "$out")" >&2
    rm -f "$out"
    return 1
  fi
  cat "$out"
  rm -f "$out"
}

POLL="${AUPHONIC_POLL_SECONDS:-20}"

cmd="${1:-}"
[ -n "$cmd" ] || { sed -n '2,25p' "$0" >&2; exit 2; }
shift
auth

case "$cmd" in
  create)
    title="$1"; basename="$2"
    # A run that died after creating must not create a second production.
    if [ -s .auphonic-production ]; then cat .auphonic-production; exit 0; fi
    [ -n "${AUPHONIC_PRESET:-}" ] || { echo "auphonic: AUPHONIC_PRESET not set" >&2; exit 2; }
    body="$(jq -n --arg preset "$AUPHONIC_PRESET" --arg title "$title" --arg base "$basename" \
      '{preset: $preset, metadata: {title: $title}, output_basename: $base, review_before_publishing: true}')"
    uuid="$(api POST /api/productions.json -H "Content-Type: application/json" --data "$body" | jq -er '.data.uuid')"
    echo "$uuid" > .auphonic-production
    echo "$uuid"
    ;;

  upload)
    # Large videos take longer than one command may run, so curl runs in the
    # background and later calls wait for the same transfer. The code file
    # holds "<http code> <bytes sent> <seconds>".
    uuid="$1"; file="$2"; max="${3:-540}"; waited=0
    [ -f "$file" ] || { echo "auphonic: no such file: $file" >&2; exit 2; }
    pidfile=".auphonic-upload-${uuid}.pid"; codefile=".auphonic-upload-${uuid}.code"; outfile=".auphonic-upload-${uuid}.json"
    running() { [ -s "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; }
    if [ ! -f "$codefile" ] && ! running; then
      rm -f "$outfile"
      ( trap '' HUP
        code="$(curl -sS -L -o "$outfile" -w '%{http_code} %{size_upload} %{time_total}' -X POST "${AUTH[@]}" \
          --form "input_file=@\"${file}\"" "${BASE}/api/production/${uuid}/upload.json" 2>/dev/null)" || code="000"
        echo "$code" > "${codefile}.tmp" && mv "${codefile}.tmp" "$codefile"
      ) < /dev/null > /dev/null 2>&1 &
      echo $! > "$pidfile"
    fi
    while [ ! -f "$codefile" ]; do
      if ! running; then
        sleep 1
        [ -f "$codefile" ] && break
        rm -f "$pidfile"
        echo "auphonic: upload stopped without a result" >&2; exit 1
      fi
      if [ "$waited" -ge "$max" ]; then echo "uploading"; exit 3; fi
      sleep "$POLL"; waited=$((waited + POLL))
    done
    read -r code bytes seconds < "$codefile"
    rm -f "$codefile" "$pidfile"
    if [ "$code" -lt 200 ] || [ "$code" -ge 400 ]; then
      echo "auphonic: upload failed (HTTP ${code}): $(head -c 500 "$outfile" 2>/dev/null)" >&2
      rm -f "$outfile"; exit 1
    fi
    jq -er '.data.uuid' "$outfile" > /dev/null || { echo "auphonic: unexpected upload response" >&2; rm -f "$outfile"; exit 1; }
    rm -f "$outfile"
    # The app logs size and speed from these; never fail a finished upload over them.
    if [ -n "$bytes" ] && [ -n "$seconds" ]; then
      state="$(dirname "$0")/state.sh"
      { bash "$state" put auphonic_upload bytes "$bytes" && bash "$state" put auphonic_upload seconds "$seconds"; } || true
    fi
    echo "uploaded"
    ;;

  start)
    api POST "/api/production/$1/start.json" | jq -er '.data.status_string'
    ;;

  wait)
    uuid="$1"; max="${2:-540}"; waited=0
    while :; do
      json="$(api GET "/api/production/${uuid}.json")"
      status="$(echo "$json" | jq -r '.data.status')"
      label="$(echo "$json" | jq -r '.data.status_string')"
      case "$status" in
        3) echo "done"; exit 0 ;;
        2|9|11) echo "auphonic: ${label}: $(echo "$json" | jq -r '.data.error_message // ""')" >&2; exit 1 ;;
      esac
      if [ "$waited" -ge "$max" ]; then
        echo "running: ${label}"
        exit 3
      fi
      sleep "$POLL"
      waited=$((waited + POLL))
    done
    ;;

  transcript)
    uuid="$1"; out="$2"
    url="$(api GET "/api/production/${uuid}.json" | jq -r '
      [.data.output_files[]? | select((.format == "transcript" or .format == "speech") and .ending == "txt")]
      | (.[0].download_url // empty)')"
    [ -n "$url" ] || { echo "auphonic: production has no txt transcript output (check preset: speech recognition + transcript txt)" >&2; exit 1; }
    code="$(curl -sS -L -o "$out" -w '%{http_code}' "${AUTH[@]}" "$url")"
    [ "$code" -lt 400 ] && [ -s "$out" ] || { echo "auphonic: transcript download failed (HTTP ${code})" >&2; exit 1; }
    echo "$out"
    ;;

  metadata)
    uuid="$1"; title="$2"; summary_file="$3"; tags="${4:-}"
    body="$(jq -n --arg title "$title" --rawfile summary "$summary_file" --arg tags "$tags" \
      '{metadata: {title: $title, summary: ($summary | sub("\\s+$"; "")),
                   tags: ($tags | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != "")))}}')"
    api POST "/api/production/${uuid}.json" -H "Content-Type: application/json" --data "$body" | jq -er '.data.uuid' > /dev/null
    echo "metadata updated"
    ;;

  cover)
    uuid="$1"; file="$2"
    [ -f "$file" ] || { echo "auphonic: no such file: $file" >&2; exit 2; }
    api POST "/api/production/${uuid}/upload.json" --form "image=@\"${file}\"" | jq -er '.data.uuid' > /dev/null
    echo "cover uploaded"
    ;;

  ready)
    # Auphonic publishes only in status 3 (Done). Changing metadata or the
    # cover of a held production moves it to 15 (Production Changed), and
    # only a new processing run brings it back to Done.
    uuid="$1"; max="${2:-540}"
    if [ -f ".auphonic-published-${uuid}" ]; then echo "already published"; exit 0; fi
    status="$(api GET "/api/production/${uuid}.json" | jq -r '.data.status')"
    if [ "$status" = "15" ]; then api POST "/api/production/${uuid}/start.json" > /dev/null; fi
    exec bash "$0" wait "$uuid" "$max"
    ;;

  publish)
    # Releasing twice fails at Auphonic. A retry skips it after a successful
    # call, also when the marker is missing: a released production is no
    # longer in review. The publish reply has no status, so HTTP 2xx is success.
    uuid="$1"; marker=".auphonic-published-${uuid}"
    if [ -f "$marker" ]; then echo "already published"; exit 0; fi
    json="$(api GET "/api/production/${uuid}.json")"
    if [ "$(echo "$json" | jq -r '.data.in_review')" = "false" ]; then
      case "$(echo "$json" | jq -r '.data.status')" in
        3|6) touch "$marker"; echo "already published"; exit 0 ;;
        *) echo "auphonic: production not ready to publish: $(echo "$json" | jq -r '.data.status_string')" >&2; exit 1 ;;
      esac
    fi
    api POST "/api/production/${uuid}/publish.json" > /dev/null
    touch "$marker"
    echo "published"
    ;;

  youtube-url)
    uuid="$1"; max="${2:-}"; waited=0
    while :; do
      url="$(api GET "/api/production/${uuid}.json" \
        | jq -r '[.data | .. | strings | select(test("^https?://(www\\.)?(youtube\\.com/watch|youtu\\.be/)"))] | (.[0] // empty)')"
      if [ -n "$url" ]; then echo "$url"; exit 0; fi
      [ -n "$max" ] || exit 0
      if [ "$waited" -ge "$max" ]; then exit 3; fi
      sleep "$POLL"; waited=$((waited + POLL))
    done
    ;;

  details)
    api GET "/api/production/$1.json"
    ;;

  *)
    echo "auphonic: unknown command: $cmd" >&2
    exit 2
    ;;
esac
