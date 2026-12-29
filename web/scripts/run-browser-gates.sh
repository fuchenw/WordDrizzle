#!/usr/bin/env bash
# Run synthetic browser gates with correct server mode. Caller installs bundled
# Chromium (npx playwright install --with-deps chromium) and runs make web first.
set -euo pipefail
cd "$(dirname "$0")/.."
export BROWSER_CHANNEL="${BROWSER_CHANNEL:-bundled}"
suite_tmp=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/worddrizzle-browser.XXXXXX")
server=""
stop_server() {
  if [[ -n "$server" ]]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
    server=""
  fi
}
cleanup() { stop_server; rm -rf -- "$suite_tmp"; }
trap cleanup EXIT
start_server() {
  local mode=$1 port=$2
  stop_server
  if [[ "$mode" == preview ]]; then
    node node_modules/vite/bin/vite.js preview --host 127.0.0.1 --port "$port" --strictPort &
  else
    node node_modules/vite/bin/vite.js --host 127.0.0.1 --port "$port" --strictPort &
  fi
  server=$!
  export APP_URL="http://127.0.0.1:$port"
  for _ in $(seq 1 40); do
    kill -0 "$server" 2>/dev/null || { echo "$mode server exited" >&2; return 1; }
    if curl -fsS "$APP_URL/" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  echo "$mode server not ready" >&2
  return 1
}

# User-facing tests exercise the same built asset files that will be delivered.
start_server preview "${WD_PREVIEW_PORT:-3000}"
node scripts/test-browser.mjs
node scripts/test-corpus-browser.mjs
node scripts/test-sentence-review-browser.mjs

# These additional tests explicitly import production storage modules via
# Vite dev to seed synthetic IndexedDB, inspect state and inject failures.
# They do not bypass browser security, use real private data or replace the
# production-preview UI gates above.
start_server dev "${WD_DEV_PORT:-3001}"
node scripts/test-learning-browser.mjs
node scripts/test-v3-exchange-browser.mjs
node scripts/test-roundtrip13.mjs "$suite_tmp/synthetic-roundtrip"
WD_REVIEW_LOADING_PROBE=1 node scripts/test-sentence-review-browser.mjs
