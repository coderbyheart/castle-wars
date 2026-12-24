import { describe, it } from "node:test"
import assert from "node:assert/strict"
import {
  createSession,
  handleMessage,
  handleDisconnect,
  joinSession,
  parseClientMessage,
  rejoinSession,
  resumedState,
} from "./rules.ts"
import {
  type ClientMessage,
  type EngineInput,
  MOVE_BUDGET,
  PICK_COST,
  type PlayerNum,
  type Session,
} from "./types.ts"

let rngCounter = 7
const rng = () => {
  rngCounter = (rngCounter * 1103515245 + 12345) % 2147483647
  return (rngCounter >>> 1) / 2147483647
}
const clock = 1_000_000
const now = () => clock

/** per-player stream sequence numbers (mirrors the game client) */
const sqCounters: Record<number, number> = { 1: 0, 2: 0 }
const nextSq = (p: number) => ++sqCounters[p]!

const input = (from: PlayerNum | null, msg: ClientMessage, connId: string): EngineInput => ({
  from,
  msg,
  connId,
  rng,
  now: now(),
})

const PAINT = (cells: [number, number][]): ClientMessage => ({ type: "paint", cells })
const ERASE = (cells: [number, number][]): ClientMessage => ({ type: "erase", cells })
const MOVE = (dist: number): ClientMessage => ({ type: "move", dist })
const JET = (dt: number): ClientMessage => ({ type: "jet", dt })
const FIRE = (p: PlayerNum): ClientMessage => ({
  type: "fire",
  sq: nextSq(p),
  w: 0,
  ang: 45,
  pwr: 70,
  o: [10, 10],
  fc: 1,
})
const PICK = (p: PlayerNum, cell: [number, number] | null): ClientMessage => ({
  type: "pickaxe",
  sq: nextSq(p),
  cell,
})
const SNAP = (p: PlayerNum): ClientMessage => ({
  type: "snapshot",
  sq: nextSq(p),
  t: 1,
  st: "COMBAT",
  figs: [{}, {}],
})
const WORLD = (p: PlayerNum, world: unknown): ClientMessage => ({
  type: "sync_world",
  sq: nextSq(p),
  world,
})

const other = (p: PlayerNum): PlayerNum => (p === 1 ? 2 : 1)

/** map a column index (0..79) into the given player's half */
const halfX = (s: Session, p: PlayerNum, i: number): number => (s.sides[p] === 0 ? i : 159 - i)

/** drive a session to the lobby with both players connected */
const lobby = (): Session => {
  const c = createSession(
    input(null, { type: "create_session", name: "Ann", hair: 0, shirt: 1 }, "c1"),
  )
  const s = c.session!
  joinSession(
    s,
    input(null, { type: "join_session", code: s.sessionId, name: "Bob", hair: 1, shirt: 3 }, "c2"),
  )
  return s
}

/** drive a session all the way to the battle phase, starter's turn active */
const battle = (): Session => {
  const s = lobby()
  handleMessage(s, input(1, { type: "start_game" }, "c1"))
  const starter = s.starter
  const second = other(starter)
  // both players build at the same time — any completion order works
  handleMessage(s, input(starter, PAINT([[halfX(s, starter, 5), 10]]), "c" + starter))
  handleMessage(s, input(second, { type: "build_done", figPos: [600, 640] }, "c" + second))
  handleMessage(s, input(starter, { type: "build_done", figPos: [40, 640] }, "c" + starter))
  assert.equal(s.phase, "battle")
  return s
}

void describe("session creation & joining", () => {
  void it("creates a session with a 6-char code and player 1", () => {
    const s = lobby()
    assert.match(s.sessionId, /^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{6}$/)
    assert.equal(s.players[1]!.name, "Ann")
    assert.equal(s.players[1]!.connected, true)
  })

  void it("rejects a second join", () => {
    const s = lobby()
    const r = joinSession(
      s,
      input(
        null,
        { type: "join_session", code: s.sessionId, name: "Eve", hair: 0, shirt: 0 },
        "c3",
      ),
    )
    assert.equal(r.error?.code, "session_full")
  })

  void it("rejects joining a started game", () => {
    const s = battle()
    const r = joinSession(
      s,
      input(
        null,
        { type: "join_session", code: s.sessionId, name: "Eve", hair: 0, shirt: 0 },
        "c3",
      ),
    )
    assert.equal(r.error?.code, "game_in_progress")
  })

  void it("rejects invalid names and palette indices", () => {
    const r = createSession(
      input(null, { type: "create_session", name: "", hair: 0, shirt: 0 }, "c1"),
    )
    assert.equal(r.error?.code, "bad_request")
    const r2 = createSession(
      input(null, { type: "create_session", name: "X", hair: 9, shirt: 0 }, "c1"),
    )
    assert.equal(r2.error?.code, "bad_request")
  })
})

void describe("start_game", () => {
  void it("requires both players connected", () => {
    const s = lobby()
    handleDisconnect(s, 2, "c2", now())
    const r = handleMessage(s, input(1, { type: "start_game" }, "c1"))
    assert.equal(r.error?.code, "no_opponent")
  })

  void it("only works from the lobby once, and broadcasts round_started", () => {
    const s = lobby()
    const r = handleMessage(s, input(2, { type: "start_game" }, "c2")) // joiner may start it too
    assert.equal(r.error, undefined)
    assert.equal(s.phase, "build")
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    assert.deepEqual(types, ["round_started"])
    const r2 = handleMessage(s, input(1, { type: "start_game" }, "c1"))
    assert.equal(r2.error?.code, "wrong_phase")
  })
})

void describe("build phase rules", () => {
  void it("both players paint at the same time, but not after build_done", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    // both players paint concurrently — each against their own half and budget
    for (const me of [1, 2] as PlayerNum[]) {
      const r = handleMessage(s, input(me, PAINT([[halfX(s, me, 1), 1]]), "c" + me))
      assert.equal(r.error, undefined)
      assert.equal(s.build!.budget[me], 99)
    }
    // once a player hands their fort in, painting is over for them
    handleMessage(s, input(1, { type: "build_done", figPos: [40, 640] }, "c1"))
    const r = handleMessage(s, input(1, PAINT([[halfX(s, 1, 3), 3]]), "c1"))
    assert.equal(r.error?.code, "already_done")
    // the other player is still free to build
    const r2 = handleMessage(s, input(2, PAINT([[halfX(s, 2, 3), 3]]), "c2"))
    assert.equal(r2.error, undefined)
  })

  void it("rejects painting outside the own half and on the ground rows", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    const oppHalfX = halfX(s, other(me), 10) // a column in the *opponent's* half
    let r = handleMessage(s, input(me, PAINT([[oppHalfX, 10]]), "c" + me))
    assert.equal(r.error?.code, "bad_request")
    r = handleMessage(s, input(me, PAINT([[halfX(s, me, 10), 80]]), "c" + me))
    assert.equal(r.error?.code, "bad_request")
  })

  void it("charges one unit per new cell and repaints are free", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    const x = halfX(s, me, 1)
    const r = handleMessage(
      s,
      input(
        me,
        PAINT([
          [x, 1],
          [x + 1, 1],
          [x, 1],
        ]),
        "c" + me,
      ),
    )
    assert.equal(r.error, undefined)
    assert.equal(s.build!.cells[me].length, 2)
    assert.equal(s.build!.budget[me], 98)
    assert.partialDeepStrictEqual(r.effects[0]!.msg, { type: "build_state", budget: 98 })
  })

  void it("enforces the 100-unit budget", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    // 100 unique cells across two rows of the own half
    const cells: [number, number][] = []
    for (let i = 0; i < 70; i++) cells.push([halfX(s, me, i), 5])
    for (let i = 0; i < 30; i++) cells.push([halfX(s, me, i), 6])
    let r = handleMessage(s, input(me, PAINT(cells), "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.build!.budget[me], 0)
    r = handleMessage(s, input(me, PAINT([[halfX(s, me, 40), 7]]), "c" + me))
    assert.equal(r.error?.code, "out_of_budget")
  })

  void it("erase only removes own cells, refunds 1 each and caps at 25", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    const x = halfX(s, me, 1)
    handleMessage(
      s,
      input(
        me,
        PAINT([
          [x, 1],
          [x + 1, 1],
          [x + 2, 1],
        ]),
        "c" + me,
      ),
    )
    let r = handleMessage(s, input(me, ERASE([[x, 1]]), "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.build!.budget[me], 98)
    assert.equal(s.build!.cells[me].length, 2)
    // cannot erase cells that were never painted
    r = handleMessage(s, input(me, ERASE([[halfX(s, me, 50), 1]]), "c" + me))
    assert.equal(r.error?.code, "bad_request")
    // undo limit: 24 more left, asking for 30 is rejected atomically
    const many = Array.from({ length: 30 }, (_, i): [number, number] => [halfX(s, me, i + 10), 2])
    r = handleMessage(s, input(me, ERASE(many), "c" + me))
    assert.equal(r.error?.code, "undo_limit")
    assert.equal(s.build!.undoUsed[me], 1)
  })

  void it("starts the battle once both forts are handed in — any order", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    // the first build_done only announces it — the other player keeps building
    let r = handleMessage(s, input(1, { type: "build_done", figPos: [40, 640] }, "c1"))
    assert.equal((r.effects[0]!.msg as { type: string }).type, "build_done")
    assert.equal((r.effects[0]!.msg as { player: number }).player, 1)
    assert.equal(s.phase, "build")
    // a repeat build_done is an idempotent no-op
    r = handleMessage(s, input(1, { type: "build_done", figPos: [40, 640] }, "c1"))
    assert.equal(r.error, undefined)
    assert.deepEqual(r.effects, [])
    // the second one starts the battle
    r = handleMessage(s, input(2, { type: "build_done", figPos: [900, 640] }, "c2"))
    assert.equal(s.phase, "battle")
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    assert.deepEqual(types, ["build_done", "battle_start", "turn_start"])
    assert.equal((r.effects[2]!.msg as { player: number }).player, s.starter)
    assert.equal(s.battle!.turn, s.starter)
    assert.equal(s.battle!.movesLeft, 230)
  })
})

void describe("battle rules", () => {
  void it("rejects actions from the non-active player", () => {
    const s = battle()
    const notMe = other(s.battle!.turn)
    const r = handleMessage(s, input(notMe, MOVE(10), "c" + notMe))
    assert.equal(r.error?.code, "not_your_turn")
  })

  void it("tracks the move budget with tolerance", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, MOVE(229.6), "c" + me))
    assert.equal(r.error, undefined)
    assert.ok(Math.abs(s.battle!.movesLeft - 0.4) < 10 ** -5 / 2)
    r = handleMessage(s, input(me, MOVE(1.0), "c" + me))
    assert.equal(r.error, undefined) // within the 1px tolerance
    r = handleMessage(s, input(me, MOVE(1.0), "c" + me))
    assert.equal(r.error?.code, "out_of_moves")
  })

  void it("tracks jetpack fuel with tolerance", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, JET(3.96), "c" + me))
    assert.equal(r.error, undefined)
    r = handleMessage(s, input(me, JET(0.04), "c" + me))
    assert.equal(r.error, undefined)
    r = handleMessage(s, input(me, JET(0.06), "c" + me))
    assert.equal(r.error?.code, "out_of_fuel")
  })

  void it("allows exactly one shot per turn and relays it", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, FIRE(me), "c" + me))
    assert.equal(r.error, undefined)
    assert.equal((r.effects[0]!.msg as { type: string }).type, "fired")
    r = handleMessage(s, input(me, FIRE(me), "c" + me))
    assert.equal(r.error?.code, "already_fired")
  })

  void it("pickaxe costs 10 px; whiffs are free", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, PICK(me, null), "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.battle!.movesLeft, 230)
    r = handleMessage(s, input(me, PICK(me, [10, 10]), "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.battle!.movesLeft, 220)
    // exhaust the budget, then the pickaxe is denied
    for (let i = 0; i < 22; i++) handleMessage(s, input(me, PICK(me, [11, 10]), "c" + me))
    r = handleMessage(s, input(me, PICK(me, [12, 10]), "c" + me))
    assert.equal(r.error?.code, "out_of_moves")
  })

  void it("end_turn offers the turn; confirm_turn resets budgets and starts the turn", () => {
    const s = battle()
    const me = s.battle!.turn
    const nxt = other(me)
    handleMessage(s, input(me, MOVE(50), "c" + me))
    handleMessage(s, input(me, FIRE(me), "c" + me))
    // the non-active player cannot end the turn
    let r = handleMessage(s, input(nxt, { type: "end_turn", world: {} }, "c" + nxt))
    assert.equal(r.error?.code, "not_your_turn")
    // active player ends it
    r = handleMessage(s, input(me, { type: "end_turn", world: { cp: nxt } }, "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.battle!.awaitingConfirm, true)
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    assert.deepEqual(types, ["turn_end", "turn_offer"])
    // actions are silently dropped while awaiting the confirm (trailing
    // in-flight accounting from the ender — the end_turn world is authoritative)
    r = handleMessage(s, input(me, MOVE(10), "c" + me))
    assert.equal(r.error, undefined)
    assert.deepEqual(r.effects, [])
    // the previous player cannot confirm
    r = handleMessage(s, input(me, { type: "confirm_turn" }, "c" + me))
    assert.equal(r.error?.code, "not_your_turn")
    // the offered player confirms
    r = handleMessage(s, input(nxt, { type: "confirm_turn" }, "c" + nxt))
    assert.equal(r.error, undefined)
    assert.equal(s.battle!.turn, nxt)
    assert.equal(s.battle!.movesLeft, 230)
    assert.equal(s.battle!.fired, false)
    assert.equal((r.effects[0]!.msg as { player: number }).player, nxt)
    // double confirm rejected
    r = handleMessage(s, input(nxt, { type: "confirm_turn" }, "c" + nxt))
    assert.equal(r.error?.code, "not_your_turn")
  })

  void it("rejects actions outside the battle phase", () => {
    const s = lobby()
    const r = handleMessage(s, input(1, MOVE(10), "c1"))
    assert.equal(r.error?.code, "wrong_phase")
  })

  void it("relays snapshots and stores sync_world for rejoins", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, SNAP(me), "c" + me))
    assert.equal((r.effects[0]!.msg as { type: string }).type, "snapshot")
    r = handleMessage(s, input(me, WORLD(me, { cp: me, sol: "x" }), "c" + me))
    assert.deepEqual(s.battle!.world, { cp: me, sol: "x" })
    assert.equal((r.effects[0]!.msg as { type: string }).type, "world")
  })
})

void describe("explosions, lives and game over", () => {
  const explode = (lives: number, victim: PlayerNum, sq?: number) =>
    ({
      type: "event",
      sq: sq ?? nextSq(victim === 1 ? 2 : 1),
      kind: "explode",
      pos: [1, 1],
      radius: 20,
      destroyed: [],
      victims: [{ p: victim, lives, vx: 1, vy: -2 }],
      ignited: [],
    }) as ClientMessage

  void it("applies victim lives and broadcasts game_over at zero", () => {
    const s = battle()
    const me = s.battle!.turn
    const victim = other(me)
    // hit once: 3 → 2
    let r = handleMessage(s, input(me, explode(2, victim), "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.battle!.lives[victim], 2)
    assert.equal(s.phase, "battle")
    // hit to zero → game over
    r = handleMessage(s, input(me, explode(0, victim), "c" + me))
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    assert.deepEqual(types, ["exploded", "game_over"])
    assert.equal(s.phase, "gameover")
    assert.equal(s.loser, victim)
    assert.equal((r.effects[1]!.msg as { winner: number }).winner, me)
    // no further battle actions
    const r2 = handleMessage(s, input(me, MOVE(1), "c" + me))
    assert.equal(r2.error?.code, "wrong_phase")
  })

  void it("rejects nonsense victim data", () => {
    const s = battle()
    const me = s.battle!.turn
    const bad = {
      type: "event",
      kind: "explode",
      pos: [1, 1],
      radius: 20,
      destroyed: [],
      victims: [{ p: 3, lives: 2 }],
      ignited: [],
    } as unknown as ClientMessage
    const r = handleMessage(s, input(me, bad, "c" + me))
    assert.equal(r.error?.code, "bad_request")
  })

  void it("lives are monotonic: a delayed blast reporting stale lives never restores them", () => {
    const s = battle()
    const me = s.battle!.turn
    const victim = other(me)
    // the newer blast (1 life left) is applied first…
    handleMessage(s, input(me, explode(1, victim), "c" + me))
    assert.equal(s.battle!.lives[victim], 1)
    // …then an older delayed blast reporting 2 lives arrives out of order
    const r = handleMessage(s, input(me, explode(2, victim), "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.battle!.lives[victim], 1) // never goes back up
  })

  void it("rematch needs both players and swaps sides + alternates the starter", () => {
    const s = battle()
    const me = s.battle!.turn
    const victim = other(me)
    handleMessage(s, input(me, explode(0, victim), "c" + me))
    const oldSides = { ...s.sides }
    const oldStarter = s.starter
    const loser = s.loser!
    let r = handleMessage(s, input(loser, { type: "rematch" }, "c" + loser))
    assert.equal(r.error, undefined)
    assert.equal((r.effects[0]!.msg as { type: string }).type, "rematch_waiting")
    assert.equal(s.phase, "gameover")
    r = handleMessage(s, input(me, { type: "rematch" }, "c" + me))
    assert.equal(r.error, undefined)
    assert.equal(s.phase, "build")
    assert.equal(s.round, 2)
    assert.equal(s.sides[1], oldSides[2])
    assert.equal(s.sides[2], oldSides[1])
    assert.equal(s.starter, other(oldStarter))
    assert.equal(s.build!.budget[1], 100)
  })
})

void describe("connection lifecycle", () => {
  void it("notifies the peer on disconnect and marks the player gone", () => {
    const s = lobby()
    const r = handleDisconnect(s, 2, "c2", now())
    assert.equal(r.error, undefined)
    assert.equal(s.players[2]!.connected, false)
    assert.equal((r.effects[0]!.msg as { type: string }).type, "player_left")
    // a stale socket disconnecting later changes nothing
    const r2 = handleDisconnect(s, 2, "c2", now())
    assert.deepEqual(r2.effects, [])
  })

  void it("rejoin rebinds, resumes state privately during build", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    const otherP = other(me)
    handleMessage(s, input(me, PAINT([[halfX(s, me, 3), 3]]), "c" + me))
    handleDisconnect(s, otherP, "c" + otherP, now())
    const token = s.players[otherP]!.token
    const r = rejoinSession(s, input(null, { type: "rejoin", sessionId: s.sessionId, token }, "c9"))
    assert.equal(r.error, undefined)
    const resumed = r.effects[0]!.msg
    assert.equal(resumed.type, "session_resumed")
    const build = resumed.build as {
      yourCells: unknown
      budget: number
      done: Record<string, boolean>
    }
    assert.deepEqual(build.yourCells, []) // no fort leak of the builder
    assert.equal(build.budget, 100)
    assert.deepEqual(build.done, { 1: false, 2: false })
  })

  void it("battle rejoin includes the world and requests a fresh one when a turn is in flight", () => {
    const s = battle()
    const active = s.battle!.turn
    const spectator = other(active)
    handleDisconnect(s, spectator, "c" + spectator, now())
    const token = s.players[spectator]!.token

    // case 1: turn in flight (no pending confirm) → the active player is asked
    const r1 = rejoinSession(
      s,
      input(null, { type: "rejoin", sessionId: s.sessionId, token }, "c9"),
    )
    const types1 = r1.effects.map((e) => (e.msg as { type: string }).type)
    assert.ok(types1.includes("world_request"))
    assert.ok(types1.includes("player_back"))
    const resumed1 = r1.effects[0]!.msg as { battle: { turn: number } }
    assert.equal(resumed1.battle.turn, active)

    // case 2: awaiting confirm → the offer's world is already stored
    handleMessage(s, input(active, { type: "end_turn", world: { cp: spectator } }, "c" + active))
    const r2 = rejoinSession(
      s,
      input(null, { type: "rejoin", sessionId: s.sessionId, token }, "c9b"),
    )
    const types2 = r2.effects.map((e) => (e.msg as { type: string }).type)
    assert.ok(!types2.includes("world_request"))
    const resumed2 = r2.effects[0]!.msg as { battle: { world: unknown } }
    assert.deepEqual(resumed2.battle.world, { cp: spectator })
  })

  void it("rejects a wrong token", () => {
    const s = lobby()
    const r = rejoinSession(
      s,
      input(null, { type: "rejoin", sessionId: s.sessionId, token: "WRONG" }, "c9"),
    )
    assert.equal(r.error?.code, "session_not_found")
  })

  void it("superseded sockets are locked out", () => {
    const s = battle()
    const me = s.battle!.turn
    const token = s.players[me]!.token
    // player rejoins from a new socket
    rejoinSession(s, input(null, { type: "rejoin", sessionId: s.sessionId, token }, "c-new"))
    // the old socket may no longer act
    const r = handleMessage(s, input(me, MOVE(10), "c" + me))
    assert.equal(r.error?.code, "superseded")
    // the new one can
    const r2 = handleMessage(s, input(me, MOVE(10), "c-new"))
    assert.equal(r2.error, undefined)
  })

  void it("leave notifies the peer", () => {
    const s = battle()
    const r = handleMessage(s, input(1, { type: "leave" }, "c1"))
    assert.equal((r.effects[0]!.msg as { type: string }).type, "player_left")
    assert.equal(s.players[1]!.connected, false)
  })
})

void describe("stream ordering (sequence numbers)", () => {
  const snapWith = (me: PlayerNum, sq: number): ClientMessage => ({
    type: "snapshot",
    sq,
    t: 1,
    st: "COMBAT",
    figs: [{}, {}],
  })

  void it("snapshots relay without persisting; ones older than the stored world are dropped", () => {
    const s = battle()
    const me = s.battle!.turn
    // a fresh snapshot relays and persists nothing (noSave) — the 15 Hz
    // stream must not contend on the session's optimistic lock
    let r = handleMessage(s, input(me, snapWith(me, 5), "c" + me))
    assert.equal(r.effects.length, 1)
    assert.equal(r.noSave, true)
    assert.equal(s.battle!.relaySq[me], 0) // snapshots never wear the counter
    // sync_world persists and advances the high-water mark
    r = handleMessage(s, input(me, { type: "sync_world", sq: 9, world: { v: "new" } }, "c" + me))
    assert.equal(r.noSave, undefined)
    assert.equal(s.battle!.relaySq[me], 9)
    // a snapshot older than the stored world is stale — dropped, still relay-only
    r = handleMessage(s, input(me, snapWith(me, 8), "c" + me))
    assert.equal(r.error, undefined)
    assert.deepEqual(r.effects, [])
    assert.equal(r.noSave, true)
    // newer — relayed
    r = handleMessage(s, input(me, snapWith(me, 10), "c" + me))
    assert.equal((r.effects[0]!.msg as { sq: number }).sq, 10)
  })

  void it("a stale pickaxe still costs the move budget and is still relayed", () => {
    const s = battle()
    const me = s.battle!.turn
    handleMessage(s, input(me, WORLD(me, { v: "new" }), "c" + me)) // advance the persisted stream
    const stale = s.battle!.relaySq[me]
    const r = handleMessage(
      s,
      input(me, { type: "pickaxe", sq: stale - 1, cell: [10, 10] }, "c" + me),
    )
    assert.equal(r.error, undefined)
    assert.equal(r.effects.length, 1) // discrete event — always relayed
    assert.equal((r.effects[0]!.msg as { type: string }).type, "pickaxed")
    assert.equal(s.battle!.movesLeft, MOVE_BUDGET - PICK_COST) // budget always applied
  })

  void it("a stale explosion still updates lives, is relayed, and ends the game", () => {
    const s = battle()
    const me = s.battle!.turn
    const victim = other(me)
    handleMessage(s, input(me, WORLD(me, { v: "new" }), "c" + me))
    const stale = s.battle!.relaySq[me]
    const r = handleMessage(
      s,
      input(
        me,
        {
          type: "event",
          sq: stale - 1,
          kind: "explode",
          pos: [1, 1],
          radius: 20,
          destroyed: [],
          victims: [{ p: victim, lives: 0, vx: 0, vy: 0 }],
          ignited: [],
        } as unknown as ClientMessage,
        "c" + me,
      ),
    )
    assert.equal(r.error, undefined)
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    assert.deepEqual(types, ["exploded", "game_over"]) // discrete events are never dropped
    assert.equal(s.phase, "gameover")
  })

  void it("a stale sync_world never overwrites the newer stored world", () => {
    const s = battle()
    const me = s.battle!.turn
    handleMessage(s, input(me, WORLD(me, { v: "new" }), "c" + me))
    const last = s.battle!.relaySq[me]
    const r = handleMessage(
      s,
      input(me, { type: "sync_world", sq: last - 1, world: { v: "old" } }, "c" + me),
    )
    assert.equal(r.error, undefined)
    assert.deepEqual(r.effects, [])
    assert.deepEqual(s.battle!.world, { v: "new" })
    handleMessage(
      s,
      input(me, { type: "sync_world", sq: last + 1, world: { v: "newer" } }, "c" + me),
    )
    assert.deepEqual(s.battle!.world, { v: "newer" })
  })

  void it("sequence numbers are per player: the next turn starts a fresh stream", () => {
    const s = battle()
    const a = s.battle!.turn
    const b = other(a)
    // player A streams a lot…
    handleMessage(s, input(a, SNAP(a), "c" + a))
    handleMessage(s, input(a, SNAP(a), "c" + a))
    handleMessage(s, input(a, SNAP(a), "c" + a))
    // …the turn passes to B…
    handleMessage(s, input(a, { type: "end_turn", world: { cp: b } }, "c" + a))
    handleMessage(s, input(b, { type: "confirm_turn" }, "c" + b))
    // …and B's first update (sq 1) must not be treated as stale
    const r = handleMessage(s, input(b, SNAP(b), "c" + b))
    assert.equal(r.error, undefined)
    assert.equal(r.effects.length, 1)
  })

  void it("rejects missing or invalid sequence numbers", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(
      s,
      input(
        me,
        { type: "snapshot", t: 1, st: "COMBAT", figs: [{}, {}] } as unknown as ClientMessage,
        "c" + me,
      ),
    )
    assert.equal(r.error?.code, "bad_request")
    r = handleMessage(
      s,
      input(
        me,
        {
          type: "snapshot",
          sq: -2,
          t: 1,
          st: "COMBAT",
          figs: [{}, {}],
        } as unknown as ClientMessage,
        "c" + me,
      ),
    )
    assert.equal(r.error?.code, "bad_request")
  })

  void it("session_resumed carries the relay sequence so a rejoining player can continue", () => {
    const s = battle()
    const me = s.battle!.turn
    handleMessage(s, input(me, WORLD(me, { v: "new" }), "c" + me))
    const resumed = resumedState(s, other(me))
    const battleInfo = resumed.battle as { relaySq: Record<string, number> }
    assert.ok(battleInfo.relaySq[String(me)]! > 0)
  })
})

void describe("parsing", () => {
  void it("requires the protocol envelope", () => {
    assert.equal(parseClientMessage("nonsense"), null)
    assert.equal(parseClientMessage('{"type":"ping"}'), null) // missing v
    assert.deepEqual(parseClientMessage('{"v":1,"type":"ping"}'), { v: 1, type: "ping" })
  })
})
