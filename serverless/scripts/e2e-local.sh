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
# log + handshake-file directory; created (not assumed) so this also runs on
# CI runners, where /tmp/opencode does not exist
LOG_DIR="${E2E_LOG_DIR:-/tmp/opencode}"
mkdir -p "$LOG_DIR"
GODOT_BIN="${GODOT:-$(command -v godot || true)}"
[[ -n "$GODOT_BIN" && -x "$GODOT_BIN" ]] || { echo "godot not found (set GODOT=/path/to/godot)" >&2; exit 1; }
# Node.js 26+ runs TypeScript natively (type stripping) — no tsx needed
command -v node >/dev/null 2>&1 || { echo "node not found (Node.js 26+ required)" >&2; exit 1; }
[[ -d node_modules ]] || { echo "run 'npm install' first" >&2; exit 1; }

fail() { printf '\033[1;31mE2E FAILED:\033[0m %s\n' "$*" >&2; exit 1; }

echo "==> typecheck + rules engine tests"
npm run --silent typecheck || fail "typecheck failed"
npm run --silent test || fail "engine unit tests failed"

echo "==> protocol smoke test (two scripted ws clients)"
PORT=$PORT DEV_DEBUG=1 node src/dev/server.ts > "$LOG_DIR/e2e-server.log" 2>&1 &
SERVER_PID=$!
trap 'kill $SERVER_PID 2>/dev/null || true' EXIT
# wait for the port instead of a fixed sleep — server boot time varies (CI runners)
for _ in $(seq 1 40); do
	if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then exec 3>&- 3<&-; break; fi
	sleep 0.25
done
SMOK_URL="ws://localhost:$PORT" node scripts/protocol-smoke.ts || fail "protocol smoke test failed"

echo "==> headless match: two real game clients"
rm -f "$LOG_DIR/pb-e2e-code"
# a fresh checkout has no .godot/ import cache — without this first import,
# class_name types (Figure, Forts, Projectile…) do not resolve headlessly
"$GODOT_BIN" --headless --path "$PWD/.." --import > "$LOG_DIR/e2e-import.log" 2>&1 \
  || { tail -20 "$LOG_DIR/e2e-import.log" >&2; fail "godot --import failed"; }
GAME_URL="ws://localhost:$PORT"
E2E_TRACE=1 timeout -k 5 150 "$GODOT_BIN" --headless --path "$PWD/.." res://tests/online_e2e.tscn -- --role=host --server="$GAME_URL" > "$LOG_DIR/e2e-host.log" 2>&1 &
HOST_PID=$!
sleep 2
E2E_TRACE=1 timeout -k 5 150 "$GODOT_BIN" --headless --path "$PWD/.." res://tests/online_e2e.tscn -- --role=guest --server="$GAME_URL" > "$LOG_DIR/e2e-guest.log" 2>&1 &
GUEST_PID=$!

HOST_RC=0
GUEST_RC=0
wait $HOST_PID || HOST_RC=$?
wait $GUEST_PID || GUEST_RC=$?

if [[ $HOST_RC -ne 0 || $GUEST_RC -ne 0 ]]; then
  tail -80 "$LOG_DIR/e2e-host.log" >&2 || true
  tail -80 "$LOG_DIR/e2e-guest.log" >&2 || true
  echo "---- server (protocol-relevant lines) ----" >&2
  grep -E "end_turn|turn_end|turn_offer|turn_start|confirm|ERR |error|closed|disconnected" "$LOG_DIR/e2e-server.log" 2>/dev/null | tail -40 >&2 || true
  echo "---- server (last lines) ----" >&2
  tail -15 "$LOG_DIR/e2e-server.log" >&2 || true
  fail "headless match failed (host=$HOST_RC guest=$GUEST_RC)"
fi

echo
echo "E2E PASSED — typecheck, engine unit tests, protocol smoke test and a full headless online match."
