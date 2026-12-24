/**
 * Local development server — the exact same rules engine as the Lambda
 * (src/engine/rules.ts), served over plain `ws` with in-memory state.
 *
 *   npm run dev            # ws://localhost:8080
 *
 * Point the game at it with:  godot -- --server=ws://localhost:8080
 * (or put {"url": "ws://localhost:8080"} into user://server.json).
 */

import { WebSocketServer, WebSocket } from "ws"
import type { RawData } from "ws"
import {
  createSession,
  handleMessage,
  handleDisconnect,
  joinSession,
  parseClientMessage,
  rejoinSession,
} from "../engine/rules.ts"
import type { ClientMessage, Effect, EngineInput, PlayerNum, Session } from "../engine/types.ts"

const PORT = Number(process.env.PORT ?? 8080)

const sessions = new Map<string, Session>()
const bindings = new Map<WebSocket, { sessionId: string; player: PlayerNum }>()

const rng = () => Math.random()

/** Decode a ws frame (Buffer | ArrayBuffer | Buffer[]) to text safely. */
const messageText = (data: RawData): string =>
  Array.isArray(data)
    ? Buffer.concat(data).toString()
    : Buffer.isBuffer(data)
      ? data.toString()
      : Buffer.from(data).toString()
const engineInput = (from: PlayerNum | null, msg: ClientMessage, connId: string): EngineInput => ({
  from,
  msg,
  connId,
  rng,
  now: Date.now(),
})

const connOf = (session: Session, p: PlayerNum | null): WebSocket | null => {
  if (p === null) return null
  const pl = session.players[p]
  if (!pl || !pl.connected || pl.conn === null) return null
  for (const [sock, b] of bindings) {
    if (b.sessionId === session.sessionId && b.player === p) return sock
  }
  return null
}

const deliver = (session: Session, effect: Effect, from: PlayerNum | null): void => {
  const targets: (WebSocket | null)[] = []
  switch (effect.to) {
    case "sender":
      targets.push(connOf(session, from))
      break
    case "peer":
      targets.push(connOf(session, from === 1 ? 2 : 1))
      break
    case "both":
      targets.push(connOf(session, 1), connOf(session, 2))
      break
  }
  for (const sock of targets) {
    if (sock && sock.readyState === WebSocket.OPEN) {
      sock.send(JSON.stringify(effect.msg))
    }
  }
}

const handle = (socket: WebSocket, raw: string): void => {
  const msg = parseClientMessage(raw)
  if (msg === null) {
    socket.send(JSON.stringify({ type: "error", code: "bad_request", message: "malformed frame" }))
    return
  }
  const binding = bindings.get(socket)
  const input = engineInput(binding?.player ?? null, msg, "dev")

  if (msg.type === "ping") {
    socket.send(JSON.stringify({ type: "pong" }))
    return
  }

  if (msg.type === "create_session") {
    const r = createSession(input)
    if (r.error || !r.session) {
      socket.send(JSON.stringify({ type: "error", ...r.error }))
      return
    }
    sessions.set(r.session.sessionId, r.session)
    bindings.set(socket, { sessionId: r.session.sessionId, player: 1 })
    for (const e of r.effects) deliver(r.session, e, 1)
    console.log(`[dev] session ${r.session.sessionId} created by ${r.session.players[1]!.name}`)
    return
  }

  if (msg.type === "join_session" || msg.type === "rejoin") {
    const code = (msg.type === "join_session" ? msg.code : msg.sessionId).trim().toUpperCase()
    const session = sessions.get(code)
    if (!session) {
      socket.send(
        JSON.stringify({
          type: "error",
          code: "session_not_found",
          message: "no session with that code",
        }),
      )
      return
    }
    const r =
      msg.type === "join_session" ? joinSession(session, input) : rejoinSession(session, input)
    if (r.error) {
      socket.send(JSON.stringify({ type: "error", ...r.error }))
      return
    }
    bindings.set(socket, { sessionId: session.sessionId, player: r.binding?.player ?? 2 })
    for (const e of r.effects) deliver(session, e, bindings.get(socket)!.player)
    console.log(`[dev] ${msg.type} ${session.sessionId} as player ${bindings.get(socket)!.player}`)
    return
  }

  if (!binding) {
    socket.send(
      JSON.stringify({
        type: "error",
        code: "not_in_session",
        message: "create or join a session first",
      }),
    )
    return
  }

  const session = sessions.get(binding.sessionId)
  if (!session) {
    socket.send(
      JSON.stringify({ type: "error", code: "session_not_found", message: "session expired" }),
    )
    return
  }
  const r = handleMessage(session, engineInput(binding.player, msg, "dev"))
  if (process.env.DEV_DEBUG !== undefined)
    console.log(
      `[dev] p${binding.player} ${msg.type} →`,
      r.error
        ? `ERR ${r.error.code}`
        : r.effects.map((e) => (e.msg as { type: string }).type).join(",") || "(no effects)",
    )
  if (r.error) {
    socket.send(JSON.stringify({ type: "error", ...r.error }))
    return
  }
  for (const e of r.effects) deliver(session, e, binding.player)
}

const wss = new WebSocketServer({ port: PORT })
wss.on("connection", (socket) => {
  console.log("[dev] client connected")
  socket.on("message", (data) => {
    try {
      handle(socket, messageText(data))
    } catch (e) {
      console.error("[dev] error handling message", e)
    }
  })
  socket.on("close", (code: number, reason: Buffer) => {
    const binding = bindings.get(socket)
    console.log(`[dev] socket closed (code=${code} reason=${reason.toString()})`)
    bindings.delete(socket)
    if (!binding) return
    const session = sessions.get(binding.sessionId)
    if (!session) return
    const r = handleDisconnect(session, binding.player, "dev", Date.now())
    for (const e of r.effects) deliver(session, e, binding.player)
    console.log(`[dev] player ${binding.player} disconnected from ${binding.sessionId}`)
  })
  socket.on("error", (e) => {
    console.log("[dev] socket error:", e instanceof Error ? e.message : e)
    bindings.delete(socket)
  })
})

// reap idle sessions just like the DynamoDB TTL would
setInterval(() => {
  const now = Date.now()
  for (const [id, s] of sessions) {
    if (s.expireAt < now) {
      sessions.delete(id)
      console.log(`[dev] reaped idle session ${id}`)
    }
  }
}, 60_000)

console.log(`[dev] Pixel Blaster gaming protocol server listening on ws://localhost:${PORT}`)
