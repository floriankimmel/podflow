#!/bin/bash
# Print the published episodes of the podcast, one per line, newest first:
#
#   <number> – <title>      e.g. "392 – Ein Gespräch mit Julia Mayer"
#
#   episodes.sh [max-pages]   reads up to max-pages pages of 100 (default 10)
#
# The shownotes prompt uses the list to link earlier episodes and to spell
# recurring names the way they were published. Reads the public WordPress REST
# API, no credentials. Env: PODFLOW_SITE (default https://laufendentdecken-podcast.at).
# Exit 1 if not even the first page could be read.
set -euo pipefail

SITE="${PODFLOW_SITE:-https://laufendentdecken-podcast.at}"
max_pages="${1:-10}"

page=1
while [ "$page" -le "$max_pages" ]; do
  # WordPress answers HTTP 400 past the last page.
  if ! body="$(curl -sSf "${SITE}/wp-json/wp/v2/episodes?per_page=100&page=${page}&_fields=title" 2>/dev/null)"; then
    [ "$page" -gt 1 ] && exit 0
    echo "episodes: could not read ${SITE}" >&2
    exit 1
  fi
  count="$(jq 'length' <<<"$body")"
  [ "$count" -eq 0 ] && exit 0
  jq -r '.[].title.rendered' <<<"$body" | sed \
    -e 's/&#8211;/–/g' -e 's/&#8212;/—/g' -e 's/&#8217;/’/g' -e 's/&#8216;/‘/g' \
    -e 's/&#8220;/“/g' -e 's/&#8221;/”/g' -e 's/&#8222;/„/g' -e 's/&#038;/\&/g' \
    -e 's/&quot;/"/g' -e 's/&#039;/'"'"'/g' -e 's/&amp;/\&/g' \
    -e 's/^LEP *#0*\([^ –-]*\)[ –-]*/\1 – /'
  [ "$count" -lt 100 ] && exit 0
  page=$((page + 1))
done
