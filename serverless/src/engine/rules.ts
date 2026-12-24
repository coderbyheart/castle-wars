/**
 * Pixel Blaster Online — the pure rules engine.
 *
 * Every function here is a pure transition over the Session document:
 * `(session, message) → (session', effects)`. No AWS, no I/O, no clock —
 * randomness and time are injected. The Lambda handler and the local dev
 * server are thin adapters around this module (see ../../PROTOCOL.md).
 */

import {
  type BattleState,
  type BuildState,
  type ClientMessage,
  type Effect,
  type EngineInput,
  type EngineResult,
  errorCodes,
  GRID_H,
  GRID_W,
  FLOOR_ROW,
  ID_ALPHABET,
  JET_FUEL,
  JUMP_LIMIT,
  MOVE_BUDGET,
  MOVE_TOLERANCE,
  FUEL_TOLERANCE,
  PICK_COST,
  type PlayerNum,
  PROTOCOL_VERSION,
  type PlayerPublic,
  type Session,
  START_LIVES,
  UNDO_LIMIT,
  BUILD_BUDGET,
  SESSION_TTL_MS,
} from "./types.ts"

export const other = (p: PlayerNum): PlayerNum => (p === 1 ? 2 : 1)

const err = (code: keyof typeof errorCodes, rid?: number): EngineResult => ({
  effects: rid === undefined ? [] : [],
  error: { code, message: errorCodes[code] },
})

const effect = (to: Effect["to"], msg: Record<string, unknown>): Effect => ({ to, msg })

const isPlayer = (p: unknown): p is PlayerNum => p === 1 || p === 2

const finite = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v)

const isCell = (c: unknown): c is [number, number] =>
  Array.isArray(c) &&
  c.length === 2 &&
  Number.isInteger(c[0]) &&
  Number.isInteger(c[1]) &&
  c[0] >= 0 &&
  c[0] < GRID_W &&
  c[1] >= 0 &&
  c[1] < GRID_H

const cellKey = (c: [number, number]): number => c[1] * GRID_W + c[0]

// ---------------------------------------------------------------------------
// public info of a player (name/hair/shirt), as broadcast in messages
// ---------------------------------------------------------------------------
const publicInfo = (s: Session, p: PlayerNum): PlayerPublic | null => {
  const pl = s.players[p]
  if (!pl) return null
  return { name: pl.name, hair: pl.hair, shirt: pl.shirt }
}

const touch = (s: Session, now: number): void => {
  s.expireAt = now + SESSION_TTL_MS
}

// ---------------------------------------------------------------------------
// session creation / joining / rejoining
// ---------------------------------------------------------------------------

export const randomSessionId = (rng: () => number): string => {
  let id = ""
  for (let i = 0; i < 6; i++) id += ID_ALPHABET[Math.floor(rng() * ID_ALPHABET.length)]
  return id
}

const randomToken = (rng: () => number): string => {
  let t = ""
  for (let i = 0; i < 22; i++) t += ID_ALPHABET[Math.floor(rng() * ID_ALPHABET.length)]
  return t
}

const cleanInfo = (name: unknown, hair: unknown, shirt: unknown): PlayerPublic | null => {
  if (typeof name !== "string") return null
  const n = name.trim().slice(0, 16)
  if (n.length < 1) return null
  if (typeof hair !== "number" || !Number.isInteger(hair) || hair < 0 || hair > 4) return null
  if (typeof shirt !== "number" || !Number.isInteger(shirt) || shirt < 0 || shirt > 5) return null
  return { name: n, hair, shirt }
}

export const createSession = (input: EngineInput): EngineResult => {
  const { msg, rng, now, connId } = input
  if (msg.type !== "create_session") return err("bad_request")
  const info = cleanInfo(msg.name, msg.hair, msg.shirt)
  if (info === null || connId === null || connId === "") return err("bad_request", msg.rid)
  const token = randomToken(rng)
  const session: Session = {
    v: PROTOCOL_VERSION,
    sessionId: randomSessionId(rng),
    players: {
      1: { ...info, token, conn: connId, connected: true },
      2: null,
    },
    phase: "lobby",
    round: 0,
    seed: 0,
    starter: 1,
    sides: { 1: 0, 2: 1 },
    build: null,
    battle: null,
    rematch: { 1: false, 2: false },
    loser: null,
    rev: 0,
    expireAt: now + SESSION_TTL_MS,
  }
  return {
    session,
    binding: { sessionId: session.sessionId, player: 1 },
    effects: [
      effect("sender", { type: "session_created", sessionId: session.sessionId, token, player: 1 }),
    ],
  }
}

export const joinSession = (s: Session, input: EngineInput): EngineResult => {
  const { msg, now, connId } = input
  if (msg.type !== "join_session") return err("bad_request")
  const info = cleanInfo(msg.name, msg.hair, msg.shirt)
  if (info === null || connId === null || connId === "") return err("bad_request", msg.rid)
  if (s.phase !== "lobby") return err("game_in_progress", msg.rid)
  if (s.players[2]) return err("session_full", msg.rid)
  const token = randomToken(input.rng)
  s.players[2] = { ...info, token, conn: connId, connected: true }
  touch(s, now)
  return {
    session: s,
    binding: { sessionId: s.sessionId, player: 2 },
    effects: [
      effect("sender", {
        type: "session_joined",
        sessionId: s.sessionId,
        token,
        player: 2,
        opponent: publicInfo(s, 1),
      }),
      effect("peer", { type: "player_joined", player: 2, info: publicInfo(s, 2) }),
    ],
  }
}

/** Everything a client needs to (re)build its view of the session. */
export const resumedState = (s: Session, p: PlayerNum): Record<string, unknown> => {
  const out: Record<string, unknown> = {
    type: "session_resumed",
    sessionId: s.sessionId,
    player: p,
    phase: s.phase,
    round: s.round,
    seed: s.seed,
    starter: s.starter,
    sides: s.sides,
    players: { 1: publicInfo(s, 1), 2: publicInfo(s, 2) },
    rematch: { ...s.rematch },
    loser: s.loser,
  }
  if (s.phase === "build" && s.build) {
    // forts stay secret while building: only your own cells come back —
    // but each player's done flag, so a rejoiner knows who is still painting
    out.build = {
      yourCells: s.build.cells[p],
      budget: s.build.budget[p],
      undoUsed: s.build.undoUsed[p],
      done: { 1: s.build.done[1], 2: s.build.done[2] },
    }
  }
  if (s.phase === "battle" && s.battle) {
    // during battle everything is public
    out.battle = {
      turn: s.battle.turn,
      awaitingConfirm: s.battle.awaitingConfirm,
      lives: s.battle.lives,
      world: s.battle.world,
      // the rejoining player continues streaming from this sequence number
      relaySq: s.battle.relaySq,
      // needed to reconstruct the round's initial world on rejoin
      forts: s.build ? { p1: s.build.cells[1], p2: s.build.cells[2] } : null,
      figs: s.build ? { p1: s.build.figPos[1], p2: s.build.figPos[2] } : null,
    }
  }
  return out
}

export const rejoinSession = (s: Session, input: EngineInput): EngineResult => {
  const { msg, now, connId } = input
  if (msg.type !== "rejoin") return err("bad_request")
  if (
    typeof msg.sessionId !== "string" ||
    typeof msg.token !== "string" ||
    connId === null ||
    connId === ""
  ) {
    return err("bad_request", msg.rid)
  }
  const p = [1, 2].find((n) => s.players[n as PlayerNum]?.token === msg.token) as
    | PlayerNum
    | undefined
  if (p === undefined) return err("session_not_found", msg.rid)
  const pl = s.players[p]!
  pl.conn = connId
  pl.connected = true
  touch(s, now)

  const effects: Effect[] = [
    effect("sender", resumedState(s, p)),
    effect("peer", { type: "player_back", player: p }),
  ]
  // If a battle turn is in flight, ask the active player for a fresh world
  // so the rejoiner's view is current.
  if (s.phase === "battle" && s.battle && !s.battle.awaitingConfirm && s.battle.turn !== p) {
    effects.push(effect("peer", { type: "world_request" }))
  }
  return { session: s, binding: { sessionId: s.sessionId, player: p }, effects }
}

export const handleDisconnect = (
  s: Session,
  player: PlayerNum,
  connId: string,
  now: number,
): EngineResult => {
  const pl = s.players[player]
  if (!pl || pl.conn !== connId) return { effects: [] } // stale socket — nothing to do
  pl.connected = false
  pl.conn = null
  touch(s, now)
  return {
    session: s,
    effects: [effect("peer", { type: "player_left", player })],
  }
}

// ---------------------------------------------------------------------------
// round setup
// ---------------------------------------------------------------------------

const newBuild = (): BuildState => {
  return {
    cells: { 1: [], 2: [] },
    budget: { 1: BUILD_BUDGET, 2: BUILD_BUDGET },
    undoUsed: { 1: 0, 2: 0 },
    figPos: { 1: null, 2: null },
    done: { 1: false, 2: false },
  }
}

const newBattle = (starter: PlayerNum): BattleState => {
  return {
    turn: starter,
    awaitingConfirm: false,
    movesLeft: MOVE_BUDGET,
    fuelLeft: JET_FUEL,
    fired: false,
    jumps: 0,
    lives: { 1: START_LIVES, 2: START_LIVES },
    world: null,
    relaySq: { 1: 0, 2: 0 },
  }
}

const startRound = (
  s: Session,
  input: EngineInput,
  round: number,
  starter: PlayerNum,
): Effect[] => {
  s.phase = "build"
  s.round = round
  s.starter = starter
  s.build = newBuild()
  s.battle = null
  s.rematch = { 1: false, 2: false }
  s.loser = null
  s.seed = Math.floor(input.rng() * 0x7fffffff)
  touch(s, input.now)
  // both players build at the same time — no build_turn handover
  return [
    effect("both", {
      type: "round_started",
      round,
      seed: s.seed,
      starter,
      sides: s.sides,
      players: { 1: publicInfo(s, 1), 2: publicInfo(s, 2) },
    }),
  ]
}

// ---------------------------------------------------------------------------
// the main message handler (session-bound messages)
// ---------------------------------------------------------------------------

export const handleMessage = (s: Session, input: EngineInput): EngineResult => {
  const { from, connId, msg, rng, now } = input

  if (msg.type === "ping") {
    return { session: s, effects: [effect("sender", { type: "pong" })] }
  }
  if (from === null || !isPlayer(from)) return err("not_in_session", msg.rid)
  const me = s.players[from]
  if (!me) return err("not_in_session", msg.rid)
  if (connId !== null && me.conn !== null && me.conn !== connId) {
    return err("superseded", msg.rid)
  }
  touch(s, now)

  switch (msg.type) {
    // ---- lobby -------------------------------------------------------------
    case "start_game": {
      if (s.phase !== "lobby") return err("wrong_phase", msg.rid)
      const p1 = s.players[1]
      const p2 = s.players[2]
      if (p1?.connected !== true || p2?.connected !== true) return err("no_opponent", msg.rid)
      s.sides = rng() < 0.5 ? { 1: 0, 2: 1 } : { 1: 1, 2: 0 }
      const starter: PlayerNum = rng() < 0.5 ? 1 : 2
      return { session: s, effects: startRound(s, input, 1, starter) }
    }

    // ---- build phase ------------------------------------------------------
    case "paint":
    case "erase": {
      if (s.phase !== "build" || !s.build) return err("wrong_phase", msg.rid)
      const b = s.build
      // both players build at the same time, each against their own half and
      // their own budget — but once you handed your fort in, you are done
      if (b.done[from]) return err("already_done", msg.rid)
      if (!Array.isArray(msg.cells) || msg.cells.length === 0 || msg.cells.length > 900) {
        return err("bad_request", msg.rid)
      }
      const cells = msg.cells
      if (!cells.every(isCell)) return err("bad_request", msg.rid)

      const mySide = s.sides[from] // 0 = left half, 1 = right half
      const mine = new Set(b.cells[from].map(cellKey))

      if (msg.type === "paint") {
        const added: [number, number][] = []
        for (const c of cells) {
          // own half only, above the ground rows
          const halfOk = mySide === 0 ? c[0] < GRID_W / 2 : c[0] >= GRID_W / 2
          if (!halfOk || c[1] >= FLOOR_ROW) return err("bad_request", msg.rid)
          const key = cellKey(c)
          if (mine.has(key)) continue // repainting a cell is free & idempotent
          if (b.budget[from] < 1) return err("out_of_budget", msg.rid)
          b.budget[from] -= 1
          mine.add(key)
          added.push(c)
        }
        b.cells[from] = b.cells[from].concat(added)
      } else {
        if (b.undoUsed[from] + cells.length > UNDO_LIMIT) return err("undo_limit", msg.rid)
        for (const c of cells) {
          if (!mine.has(cellKey(c))) return err("bad_request", msg.rid)
          mine.delete(cellKey(c))
        }
        // one build-unit refunded per erased cell (every cell costs exactly 1)
        b.cells[from] = b.cells[from].filter((c) => mine.has(cellKey(c)))
        b.undoUsed[from] += cells.length
        b.budget[from] = Math.min(BUILD_BUDGET, b.budget[from] + cells.length)
      }
      return {
        session: s,
        effects: [
          effect("sender", {
            type: "build_state",
            budget: b.budget[from],
            undoUsed: b.undoUsed[from],
          }),
        ],
      }
    }

    case "build_done": {
      if (s.phase !== "build" || !s.build) return err("wrong_phase", msg.rid)
      const b = s.build
      if (b.done[from]) {
        // a repeat (e.g. a retry after a lost ack) — idempotent no-op
        return { session: s, effects: [] }
      }
      const fp = msg.figPos
      if (
        !Array.isArray(fp) ||
        fp.length !== 2 ||
        !finite(fp[0]) ||
        !finite(fp[1]) ||
        fp[0] < 0 ||
        fp[0] > GRID_W * 8 ||
        fp[1] < 0 ||
        fp[1] > GRID_H * 8
      ) {
        return err("bad_request", msg.rid)
      }
      b.figPos[from] = fp
      b.done[from] = true
      const effects: Effect[] = [effect("both", { type: "build_done", player: from })]
      const nxt = other(from)
      if (!b.done[nxt]) {
        // the other player is still painting — the battle starts once both
        // forts are complete
        return { session: s, effects }
      }
      // both forts complete → battle
      s.phase = "battle"
      s.battle = newBattle(s.starter)
      effects.push(
        effect("both", {
          type: "battle_start",
          forts: { p1: s.build.cells[1], p2: s.build.cells[2] },
          figs: { p1: s.build.figPos[1], p2: s.build.figPos[2] },
        }),
        effect("both", { type: "turn_start", player: s.starter }),
      )
      return { session: s, effects }
    }

    // ---- battle phase -----------------------------------------------------
    case "move":
    case "jet":
    case "jump":
    case "fire":
    case "pickaxe":
    case "snapshot":
    case "event":
    case "sync_world": {
      if (s.phase !== "battle" || !s.battle) return err("wrong_phase", msg.rid)
      const bt = s.battle
      if (bt.turn !== from) return err("not_your_turn", msg.rid)
      if (bt.awaitingConfirm) {
        // the turn is already handed over — a trailing move/jet/snapshot/pickaxe
        // from the same client (in-flight while end_turn was processed) is
        // silently dropped: the end_turn world snapshot is authoritative
        return { session: s, effects: [] }
      }

      /**
       * Streamed updates are numbered by the sending client (strictly
       * increasing per player). Because every WebSocket frame is a separate
       * concurrent Lambda invocation, updates can be processed out of order.
       * State-replacement updates (snapshot, sync_world) are gated per player:
       * a stale one is never relayed or stored. Discrete events (fire,
       * pickaxe, explode) are always relayed — they are idempotent, and
       * dropping one to a cross-kind ordering race would lose a shot or a
       * blast entirely. Order-independent accounting (lives, pickaxe budget)
       * is processed regardless of arrival order.
       */
      const readSq = (v: unknown, m: { rid?: number }): number | null => {
        if (typeof v !== "number" || !Number.isInteger(v) || v < 0 || v > 0x7fffffff) {
          return null
        }
        void m
        return v
      }

      switch (msg.type) {
        case "move": {
          if (!finite(msg.dist) || msg.dist <= 0 || msg.dist > 500)
            return err("bad_request", msg.rid)
          if (bt.movesLeft - msg.dist < -MOVE_TOLERANCE) return err("out_of_moves", msg.rid)
          bt.movesLeft -= msg.dist
          return { session: s, effects: [] }
        }
        case "jet": {
          if (!finite(msg.dt) || msg.dt <= 0 || msg.dt > 5) return err("bad_request", msg.rid)
          if (bt.fuelLeft - msg.dt < -FUEL_TOLERANCE) return err("out_of_fuel", msg.rid)
          bt.fuelLeft -= msg.dt
          return { session: s, effects: [] }
        }
        case "jump": {
          if (bt.jumps >= JUMP_LIMIT) return err("rate_limited", msg.rid)
          bt.jumps += 1
          return { session: s, effects: [] }
        }
        case "fire": {
          const sq = readSq(msg.sq, msg)
          if (sq === null) return err("bad_request", msg.rid)
          if (bt.fired) return err("already_fired", msg.rid)
          if (msg.w !== 0 && msg.w !== 1) return err("bad_request", msg.rid)
          if (!finite(msg.ang) || !finite(msg.pwr) || !Array.isArray(msg.o) || msg.o.length !== 2) {
            return err("bad_request", msg.rid)
          }
          bt.fired = true
          // discrete events are always relayed — they are idempotent and must
          // not be lost to cross-kind ordering races
          return {
            session: s,
            effects: [
              effect("peer", {
                type: "fired",
                sq,
                from,
                w: msg.w,
                ang: msg.ang,
                pwr: msg.pwr,
                o: msg.o,
                fc: msg.fc,
              }),
            ],
          }
        }
        case "pickaxe": {
          const sq = readSq(msg.sq, msg)
          if (sq === null) return err("bad_request", msg.rid)
          if (msg.cell !== null && !isCell(msg.cell)) return err("bad_request", msg.rid)
          if (msg.cell !== null) {
            if (bt.movesLeft < PICK_COST) return err("out_of_moves", msg.rid)
            bt.movesLeft -= PICK_COST // budget is order-independent — always applied
          }
          return {
            session: s,
            effects: [effect("peer", { type: "pickaxed", sq, from, cell: msg.cell })],
          }
        }
        case "snapshot": {
          const sq = readSq(msg.sq, msg)
          if (sq === null) return err("bad_request", msg.rid)
          if (sq <= bt.relaySq[from]) {
            return { session: s, effects: [], noSave: true } // stale — never relayed
          }
          if (!Array.isArray(msg.figs) || msg.figs.length !== 2) return err("bad_request", msg.rid)
          // relay-only: no session write — the spectator's client-side gate
          // orders snapshots by their sequence number, and persisting at 15 Hz
          // would starve rare stateful messages of the optimistic lock
          return {
            session: s,
            noSave: true,
            effects: [
              effect("peer", { type: "snapshot", sq, from, t: msg.t, st: msg.st, figs: msg.figs }),
            ],
          }
        }
        case "event": {
          const sq = readSq(msg.sq, msg)
          if (sq === null) return err("bad_request", msg.rid)
          if (msg.kind !== "explode") return err("bad_request", msg.rid)
          if (!Array.isArray(msg.victims) || !Array.isArray(msg.destroyed))
            return err("bad_request", msg.rid)
          const lives = { ...bt.lives }
          for (const v of msg.victims as Array<Record<string, unknown>>) {
            if (!isPlayer(v?.p)) return err("bad_request", msg.rid)
            const l = v.lives
            if (typeof l !== "number" || !Number.isInteger(l) || l < 0 || l > START_LIVES) {
              return err("bad_request", msg.rid)
            }
            // lives only ever decrease, and two rapid blasts (barrel chains)
            // may be processed out of order — the minimum is order-independent
            lives[v.p] = Math.min(lives[v.p], l)
          }
          bt.lives = lives
          const effects: Effect[] = [
            // discrete events are always relayed (idempotent on the spectator)
            effect("peer", {
              type: "exploded",
              sq,
              from,
              pos: msg.pos,
              radius: msg.radius,
              destroyed: msg.destroyed,
              victims: msg.victims,
              ignited: msg.ignited,
            }),
          ]
          const dead = ([1, 2] as PlayerNum[]).filter((p) => lives[p] <= 0)
          if (dead.length > 0) {
            // the client resolved the blast: nearest victim to the explosion loses
            const loser = (
              msg.victims.find((v) => lives[(v as Record<string, unknown>).p as PlayerNum] <= 0) as
                | Record<string, unknown>
                | undefined
            )?.p as PlayerNum | undefined
            s.phase = "gameover"
            s.loser = loser ?? dead[0]!
            effects.push(
              effect("both", { type: "game_over", loser: s.loser, winner: other(s.loser) }),
            )
          }
          return { session: s, effects }
        }
        case "sync_world": {
          const sq = readSq(msg.sq, msg)
          if (sq === null) return err("bad_request", msg.rid)
          if (sq <= bt.relaySq[from]) {
            return { session: s, effects: [] } // stale — must not overwrite the newer world
          }
          bt.relaySq[from] = sq
          if (typeof msg.world !== "object" || msg.world === null)
            return err("bad_request", msg.rid)
          bt.world = msg.world
          return {
            session: s,
            effects: [effect("peer", { type: "world", sq, from, world: msg.world })],
          }
        }
      }
      break // unreachable
    }

    case "end_turn": {
      if (s.phase !== "battle" || !s.battle) return err("wrong_phase", msg.rid)
      const bt = s.battle
      if (bt.turn !== from) return err("not_your_turn", msg.rid)
      if (bt.awaitingConfirm) return err("not_your_turn", msg.rid)
      if (typeof msg.world !== "object" || msg.world === null) return err("bad_request", msg.rid)
      bt.world = msg.world
      bt.awaitingConfirm = true
      return {
        session: s,
        effects: [
          effect("both", { type: "turn_end", endedBy: from }),
          effect("peer", { type: "turn_offer", player: other(from), world: msg.world }),
        ],
      }
    }

    case "confirm_turn": {
      if (s.phase !== "battle" || !s.battle) return err("wrong_phase", msg.rid)
      const bt = s.battle
      if (bt.awaitingConfirm !== true || bt.turn === from) return err("not_your_turn", msg.rid)
      bt.turn = from
      bt.awaitingConfirm = false
      bt.movesLeft = MOVE_BUDGET
      bt.fuelLeft = JET_FUEL
      bt.fired = false
      bt.jumps = 0
      return {
        session: s,
        effects: [effect("both", { type: "turn_start", player: from })],
      }
    }

    // ---- game over --------------------------------------------------------
    case "rematch": {
      if (s.phase !== "gameover") return err("wrong_phase", msg.rid)
      s.rematch[from] = true
      const nxt = other(from)
      if (s.players[nxt]?.connected !== true)
        return {
          session: s,
          effects: [
            effect("sender", {
              type: "error",
              code: "no_opponent",
              message: errorCodes.no_opponent,
            }),
          ],
        }
      if (s.rematch[nxt]) {
        // sides swap, starter alternates, fresh map seed
        s.sides = { 1: s.sides[2], 2: s.sides[1] }
        return { session: s, effects: startRound(s, input, s.round + 1, other(s.starter)) }
      }
      return { session: s, effects: [effect("peer", { type: "rematch_waiting", from })] }
    }

    case "leave": {
      me.connected = false
      me.conn = null
      return { session: s, effects: [effect("peer", { type: "player_left", player: from })] }
    }

    // session-lobby messages have their own entry points
    // (createSession / joinSession / rejoinSession) and are never
    // dispatched here — a session-bound socket must not send them
    case "create_session":
    case "join_session":
    case "rejoin":
      return err("bad_request", msg.rid)

    default:
      return err("bad_request")
  }
}

/** Parse a raw socket frame into a ClientMessage (structurally). */
export const parseClientMessage = (raw: string): ClientMessage | null => {
  let v: unknown
  try {
    v = JSON.parse(raw)
  } catch {
    return null
  }
  if (typeof v !== "object" || v === null) return null
  const m = v as Record<string, unknown>
  if (m.v !== PROTOCOL_VERSION || typeof m.type !== "string") return null
  return m as unknown as ClientMessage
}
