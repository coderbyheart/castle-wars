#!/usr/bin/env bash
#
# End-to-end test against a DEPLOYED gaming-protocol server (AWS: API Gateway
# WebSocket + Lambda + DynamoDB) instead of the local dev server.
#
#   serverless/scripts/e2e-deployed.sh wss://<api-id>.execute-api.<region>.amazonaws.com/prod
#
# or:  E2E_URL=wss://… serverless/scripts/e2e-deployed.sh
#
# Runs the protocol smoke test and a complete headless match between two real
# game clients against the given server. Exits non-zero on any failure.

set -euo pipefail
cd "$(dirname "$0")/.."

URL="${1:-${E2E_URL:-}}"
[[ -n "$URL" ]] || { echo "usage: $0 wss://…   (or set E2E_URL)" >&2; exit 1; }
[[ "$URL" == wss://* || "$URL" == ws://* ]] || { echo "not a ws(s):// URL: $URL" >&2; exit 1; }

GODOT_BIN="${GODOT:-$(command -v godot || true)}"
[[ -n "$GODOT_BIN" && -x "$GODOT_BIN" ]] || { echo "godot not found (set GODOT=…)" >&2; exit 1; }
# Node.js 26+ runs TypeScript natively (type stripping) — no tsx needed
command -v node >/dev/null 2>&1 || { echo "node not found (Node.js 26+ required)" >&2; exit 1; }
[[ -d node_modules ]] || { echo "run 'npm install' first" >&2; exit 1; }

# log directory; created (not assumed) so this also runs on CI runners
LOG_DIR="${E2E_LOG_DIR:-/tmp/opencode}"
mkdir -p "$LOG_DIR"

fail() { printf '\033[1;31mE2E FAILED:\033[0m %s\n' "$*" >&2; exit 1; }

echo "==> protocol smoke test against $URL"
SMOK_URL="$URL" node scripts/protocol-smoke.ts || fail "protocol smoke test failed"

echo "==> headless match against $URL (two real game clients)"
rm -f "$LOG_DIR/pb-e2e-code"
# a fresh checkout has no .godot/ import cache — without this first import,
# class_name types (Figure, Forts, Projectile…) do not resolve headlessly
"$GODOT_BIN" --headless --path "$PWD/.." --import > "$LOG_DIR/e2e-import.log" 2>&1 \
  || { tail -20 "$LOG_DIR/e2e-import.log" >&2; fail "godot --import failed"; }
timeout -k 5 180 "$GODOT_BIN" --headless --path "$PWD/.." res://tests/online_e2e.tscn -- --role=host --server="$URL" > "$LOG_DIR/e2e-host.log" 2>&1 &
HOST_PID=$!
sleep 3
timeout -k 5 180 "$GODOT_BIN" --headless --path "$PWD/.." res://tests/online_e2e.tscn -- --role=guest --server="$URL" > "$LOG_DIR/e2e-guest.log" 2>&1 &
GUEST_PID=$!

HOST_RC=0
GUEST_RC=0
wait $HOST_PID || HOST_RC=$?
wait $GUEST_PID || GUEST_RC=$?

if [[ $HOST_RC -ne 0 || $GUEST_RC -ne 0 ]]; then
  tail -40 "$LOG_DIR/e2e-host.log" >&2 || true
  tail -40 "$LOG_DIR/e2e-guest.log" >&2 || true
  fail "headless match failed (host=$HOST_RC guest=$GUEST_RC)"
fi

echo
echo "E2E PASSED against $URL — smoke test and a full headless online match on the deployed backend."
