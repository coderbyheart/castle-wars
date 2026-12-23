#!/usr/bin/env bash
#
# End-to-end test of the online multiplayer flow: starts the local gaming
# protocol server (the same rules engine the Lambda runs) and plays a
# complete match between two headless Godot clients.
#
#   serverless/scripts/e2e-local.sh
#
# Exits non-zero if the typecheck, the engine unit tests, the protocol smoke
# test or the headless match fail.

set -euo pipefail
cd "$(dirname "$0")/.."

PORT="${E2E_PORT:-8080}"
GODOT_BIN="${GODOT:-$(command -v godot || true)}"
[[ -n "$GODOT_BIN" && -x "$GODOT_BIN" ]] || { echo "godot not found (set GODOT=/path/to/godot)" >&2; exit 1; }
TSX="./node_modules/.bin/tsx"
[[ -x "$TSX" ]] || { echo "run 'npm install' first" >&2; exit 1; }

fail() { printf '\033[1;31mE2E FAILED:\033[0m %s\n' "$*" >&2; exit 1; }

echo "==> typecheck + rules engine tests"
npm run --silent typecheck || fail "typecheck failed"
npm test -- --silent || fail "engine unit tests failed"

echo "==> protocol smoke test (two scripted ws clients)"
PORT=$PORT "$TSX" src/dev/server.ts > /tmp/opencode/e2e-server.log 2>&1 &
SERVER_PID=$!
trap 'kill $SERVER_PID 2>/dev/null || true' EXIT
sleep 1.5
SMOK_URL="ws://localhost:$PORT" "$TSX" scripts/protocol-smoke.ts || fail "protocol smoke test failed"

echo "==> headless match: two real game clients"
rm -f /tmp/opencode/pb-e2e-code
GAME_URL="ws://localhost:$PORT"
timeout -k 5 150 "$GODOT_BIN" --headless --path "$PWD/.." res://tests/online_e2e.tscn -- --role=host --server="$GAME_URL" > /tmp/opencode/e2e-host.log 2>&1 &
HOST_PID=$!
sleep 2
timeout -k 5 150 "$GODOT_BIN" --headless --path "$PWD/.." res://tests/online_e2e.tscn -- --role=guest --server="$GAME_URL" > /tmp/opencode/e2e-guest.log 2>&1 &
GUEST_PID=$!

HOST_RC=0
GUEST_RC=0
wait $HOST_PID || HOST_RC=$?
wait $GUEST_PID || GUEST_RC=$?

if [[ $HOST_RC -ne 0 || $GUEST_RC -ne 0 ]]; then
  tail -40 /tmp/opencode/e2e-host.log >&2 || true
  tail -40 /tmp/opencode/e2e-guest.log >&2 || true
  fail "headless match failed (host=$HOST_RC guest=$GUEST_RC)"
fi

echo
echo "E2E PASSED — typecheck, engine unit tests, protocol smoke test and a full headless online match."
