/**
 * The one Lambda behind every WebSocket route ($connect / $disconnect /
 * $default). It is a thin adapter: parse → load → apply the pure rules
 * engine → persist (optimistic lock, retry on race) → post effects.
 * See ../../PROTOCOL.md for the protocol.
 */

import {
  ApiGatewayManagementApiClient,
  PostToConnectionCommand,
  GoneException,
} from "@aws-sdk/client-apigatewaymanagementapi"
import { DynamoDBClient } from "@aws-sdk/client-dynamodb"
import { ConnectionStore, SessionStore } from "../aws/db.ts"
import {
  createSession,
  handleMessage,
  handleDisconnect,
  joinSession,
  parseClientMessage,
  rejoinSession,
} from "../engine/rules.ts"
import type { Effect, EngineInput, EngineResult, PlayerNum, Session } from "../engine/types.ts"

const dynamo = new DynamoDBClient({})
const sessions = new SessionStore(process.env.SESSIONS_TABLE ?? "", dynamo)
const connections = new ConnectionStore(process.env.CONNECTIONS_TABLE ?? "", dynamo)

const MAX_BODY_BYTES = 100_000
const RETRIES = 4

type WsEvent = {
  requestContext: {
    routeKey: string
    connectionId: string
    domainName: string
    stage: string
  }
  body?: string
}

const ok = { statusCode: 200 }

// ---------------------------------------------------------------------------
// posting to sockets
// ---------------------------------------------------------------------------

const postClients = new Map<string, ApiGatewayManagementApiClient>()
const postClient = (endpoint: string): ApiGatewayManagementApiClient => {
  let c = postClients.get(endpoint)
  if (!c) {
    c = new ApiGatewayManagementApiClient({ endpoint })
    postClients.set(endpoint, c)
  }
  return c
}

/** Returns false when the connection is gone (410). */
const post = async (
  endpoint: string,
  connectionId: string,
  msg: Record<string, unknown>,
): Promise<boolean> => {
  try {
    await postClient(endpoint).send(
      new PostToConnectionCommand({ ConnectionId: connectionId, Data: JSON.stringify(msg) }),
    )
    return true
  } catch (e) {
    if (e instanceof GoneException || (e as { name?: string })?.name === "GoneException") {
      return false
    }
    // transient problems (throttling, 5xx): drop the frame — the protocol is
    // idempotent at turn boundaries and snapshots are high-frequency anyway
    console.error("post failed", e)
    return true
  }
}

const connectionOf = (session: Session, p: PlayerNum | null): string | null => {
  if (p === null) return null
  const pl = session.players[p]
  return pl?.connected === true ? pl.conn : null
}

const recipients = (session: Session, effect: Effect, from: PlayerNum | null): string[] => {
  switch (effect.to) {
    case "sender":
      return [connectionOf(session, from)].filter((c): c is string => c !== null)
    case "peer":
      return from === null
        ? []
        : [connectionOf(session, from === 1 ? 2 : 1)].filter((c): c is string => c !== null)
    case "both":
      return [connectionOf(session, 1), connectionOf(session, 2)].filter(
        (c): c is string => c !== null,
      )
    default:
      return []
  }
}

/** Deliver effects; returns the connections that turned out to be gone. */
const postEffects = async (
  endpoint: string,
  session: Session,
  from: PlayerNum | null,
  effects: Effect[],
): Promise<string[]> => {
  const gone: string[] = []
  for (const e of effects) {
    for (const connId of recipients(session, e, from)) {
      if (!(await post(endpoint, connId, e.msg))) gone.push(connId)
    }
  }
  return gone
}

/**
 * A socket that API Gateway reports gone while we still deliver to it: mark
 * that player disconnected (peer gets player_left) and drop the binding.
 */
const reapPlayer = async (endpoint: string, sessionId: string, connId: string): Promise<void> => {
  await connections.delete(connId)
  for (let attempt = 0; attempt < RETRIES; attempt++) {
    const current = await sessions.get(sessionId)
    if (!current) return
    const player = ([1, 2] as PlayerNum[]).find((p) => current.session.players[p]?.conn === connId)
    if (!player) return
    const r = handleDisconnect(current.session, player, connId, Date.now())
    if (!r.session) return
    if (await sessions.save(r.session, current.rev, r.session.expireAt)) {
      await postEffects(endpoint, r.session, player, r.effects)
      return
    }
  }
}

// ---------------------------------------------------------------------------
// engine glue
// ---------------------------------------------------------------------------

const rng = () => Math.random()

const engineInput = (
  from: PlayerNum | null,
  msg: EngineInput["msg"],
  connId: string,
): EngineInput => {
  return { from, msg, connId, rng, now: Date.now() }
}

// ---------------------------------------------------------------------------
// load → apply → save with optimistic locking and retry
// ---------------------------------------------------------------------------

type ApplyResult = EngineResult & {
  /** write the sending connection into the Connections table as this player */
  bind?: { sessionId: string; player: PlayerNum }
}

const withSessionRetry = async (
  endpoint: string,
  connId: string,
  sessionId: string,
  from: PlayerNum | null,
  apply: (current: { session: Session; rev: number }) => ApplyResult,
  rid?: number,
): Promise<void> => {
  for (let attempt = 0; attempt < RETRIES; attempt++) {
    const current = await sessions.get(sessionId)
    if (!current) return
    const result = apply(current)
    // who triggered this? For join/rejoin the engine tells us which player
    // the connection became; otherwise it is the bound player.
    const sender: PlayerNum | null = result.bind?.player ?? from
    if (result.error) {
      // the asking socket always deserves the error reply
      await post(endpoint, connId, { type: "error", ...result.error, rid })
      return
    }
    if (result.noSave === true) {
      // high-frequency relay-only message (snapshot): nothing is persisted,
      // so there is no lock to contend on — post the effects and be done.
      // Persisting these starved rare stateful messages of the retry budget.
      const gone = await postEffects(endpoint, current.session, sender, result.effects)
      for (const g of gone) await reapPlayer(endpoint, sessionId, g)
      return
    }
    const session = result.session ?? current.session
    if (result.bind) await connections.put(connId, result.bind, session.expireAt)
    if (!(await sessions.save(session, current.rev, session.expireAt))) {
      if (result.bind) await connections.delete(connId) // lost the race — rebind on retry
      await new Promise((r) => setTimeout(r, 25 * (attempt + 1))) // let the racing writer land
      continue
    }
    const gone = await postEffects(endpoint, session, sender, result.effects)
    for (const g of gone) await reapPlayer(endpoint, sessionId, g)
    return
  }
  console.error("gave up after retries on session", sessionId)
}

// ---------------------------------------------------------------------------
// routes
// ---------------------------------------------------------------------------

export const handler = async (event: WsEvent): Promise<{ statusCode: number }> => {
  const route = event.requestContext.routeKey
  const connId = event.requestContext.connectionId
  const endpoint = `https://${event.requestContext.domainName}/${event.requestContext.stage}`

  if (route === "$connect") {
    return ok // bindings are created on create/join/rejoin
  }

  if (route === "$disconnect") {
    const binding = await connections.get(connId)
    await connections.delete(connId)
    if (binding) {
      await withSessionRetry(endpoint, connId, binding.sessionId, binding.player, (current) =>
        handleDisconnect(current.session, binding.player, connId, Date.now()),
      )
    }
    return ok
  }

  // $default — a client frame
  const raw = event.body ?? ""
  if (raw.length > MAX_BODY_BYTES) {
    await post(endpoint, connId, { type: "error", code: "bad_request", message: "frame too large" })
    return ok
  }
  const msg = parseClientMessage(raw)
  if (msg === null) {
    await post(endpoint, connId, { type: "error", code: "bad_request", message: "malformed frame" })
    return ok
  }
  const rid =
    typeof (msg as { rid?: unknown }).rid === "number" ? (msg as { rid: number }).rid : undefined

  if (msg.type === "ping") {
    await post(endpoint, connId, { type: "pong" })
    return ok
  }

  // ---- messages that establish a binding ----------------------------------
  if (msg.type === "create_session") {
    for (let attempt = 0; attempt < 3; attempt++) {
      const r = createSession(engineInput(null, msg, connId))
      if (r.error) {
        await post(endpoint, connId, { type: "error", ...r.error, rid })
        return ok
      }
      const session = r.session!
      if (await sessions.create(session, session.expireAt)) {
        await connections.put(connId, r.binding!, session.expireAt)
        await postEffects(endpoint, session, 1, r.effects)
        return ok
      }
      // random id collision — try again with a fresh id
    }
    await post(endpoint, connId, {
      type: "error",
      code: "bad_request",
      message: "could not allocate a session id",
    })
    return ok
  }

  if (msg.type === "join_session" || msg.type === "rejoin") {
    const code = (
      msg.type === "join_session" ? String(msg.code ?? "") : String(msg.sessionId ?? "")
    )
      .trim()
      .toUpperCase()
    if (code.length === 0) {
      await post(endpoint, connId, {
        type: "error",
        code: "bad_request",
        message: "missing session id",
        rid,
      })
      return ok
    }
    const existing = await sessions.get(code)
    if (!existing) {
      await post(endpoint, connId, {
        type: "error",
        code: "session_not_found",
        message: "no session with that code",
        rid,
      })
      return ok
    }
    await withSessionRetry(
      endpoint,
      connId,
      code,
      null,
      (current) => {
        const r: EngineResult =
          msg.type === "join_session"
            ? joinSession(current.session, engineInput(null, msg, connId))
            : rejoinSession(current.session, engineInput(null, msg, connId))
        return r.session ? { ...r, bind: r.binding } : r
      },
      rid,
    )
    return ok
  }

  // ---- session-bound messages ----------------------------------------------
  const binding = await connections.get(connId)
  if (!binding) {
    await post(endpoint, connId, {
      type: "error",
      code: "not_in_session",
      message: "create or join a session first",
      rid,
    })
    return ok
  }
  await withSessionRetry(
    endpoint,
    connId,
    binding.sessionId,
    binding.player,
    (current) => handleMessage(current.session, engineInput(binding.player, msg, connId)),
    rid,
  )
  return ok
}
