#!/usr/bin/env bash
# test/http/exporter/run.sh — start the exporter stub, run the API reference,
# stop the stub.
#
# The stub lives in the plugin repo (it implements PROTOCOL.md); these .http
# files are the CLI repo's readable API documentation. Override the stub's
# location with KWIK5_EXPORTER_DIR, its port with KWIK_EXPORTER_PORT.
#
# Requires: bun, curl, and httpyac (`npx --yes httpyac` is used as a fallback).

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXPORTER_DIR="${KWIK5_EXPORTER_DIR:-$HOME/GitHub/kwik5-exporter}"
PORT="${KWIK_EXPORTER_PORT:-8790}"
BASE="http://127.0.0.1:$PORT"
STUB="$EXPORTER_DIR/dev/rest-stub/server.ts"

if [[ ! -f "$STUB" ]]; then
  echo "run.sh: stub not found at $STUB" >&2
  echo "        set KWIK5_EXPORTER_DIR to the kwik5-exporter checkout" >&2
  exit 1
fi
command -v bun >/dev/null 2>&1 || { echo "run.sh: bun is required" >&2; exit 1; }

if [[ -n "${HTTPYAC:-}" ]]; then
  read -r -a HTTPYAC_CMD <<< "$HTTPYAC"
elif command -v httpyac >/dev/null 2>&1; then
  HTTPYAC_CMD=(httpyac)
else
  HTTPYAC_CMD=(npx --yes httpyac)
fi

stub_pid=""
cleanup() {
  if [[ -n "$stub_pid" ]]; then kill "$stub_pid" 2>/dev/null || true; wait "$stub_pid" 2>/dev/null || true; fi
  stub_pid=""
}
trap cleanup EXIT

LOG="$(mktemp -t kwik-exporter-stub.XXXXXX.log)"
bun run "$STUB" --port "$PORT" --quiet >"$LOG" 2>&1 &
stub_pid=$!

for _ in $(seq 1 50); do
  if curl -sf -o /dev/null "$BASE/exporter/health"; then break; fi
  sleep 0.1
done
if ! curl -sf -o /dev/null "$BASE/exporter/health"; then
  echo "run.sh: stub did not come up on $PORT; log:" >&2
  cat "$LOG" >&2
  exit 1
fi

fails=0
for file in "$HERE"/*.http; do
  name="$(basename "$file")"
  out="$("${HTTPYAC_CMD[@]}" send "$file" --all --var "baseUrl=$BASE" 2>&1 || true)"
  printf '%-22s %s\n' "$name" "$(echo "$out" | grep -E 'requests processed' || echo 'no result')"
  if echo "$out" | grep -qE '[0-9]+ failed'; then fails=$((fails + 1)); fi
done

if [[ "$fails" -gt 0 ]]; then
  echo "run.sh: $fails file(s) had failures" >&2
  exit 1
fi
echo "run.sh: all reference files passed"
