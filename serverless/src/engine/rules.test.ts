import { describe, expect, it } from "vitest"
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
  expect(s.phase).toBe("battle")
  return s
}

describe("session creation & joining", () => {
  it("creates a session with a 6-char code and player 1", () => {
    const s = lobby()
    expect(s.sessionId).toMatch(/^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{6}$/)
    expect(s.players[1]!.name).toBe("Ann")
    expect(s.players[1]!.connected).toBe(true)
  })

  it("rejects a second join", () => {
    const s = lobby()
    const r = joinSession(
      s,
      input(
        null,
        { type: "join_session", code: s.sessionId, name: "Eve", hair: 0, shirt: 0 },
        "c3",
      ),
    )
    expect(r.error?.code).toBe("session_full")
  })

  it("rejects joining a started game", () => {
    const s = battle()
    const r = joinSession(
      s,
      input(
        null,
        { type: "join_session", code: s.sessionId, name: "Eve", hair: 0, shirt: 0 },
        "c3",
      ),
    )
    expect(r.error?.code).toBe("game_in_progress")
  })

  it("rejects invalid names and palette indices", () => {
    const r = createSession(
      input(null, { type: "create_session", name: "", hair: 0, shirt: 0 }, "c1"),
    )
    expect(r.error?.code).toBe("bad_request")
    const r2 = createSession(
      input(null, { type: "create_session", name: "X", hair: 9, shirt: 0 }, "c1"),
    )
    expect(r2.error?.code).toBe("bad_request")
  })
})

describe("start_game", () => {
  it("requires both players connected", () => {
    const s = lobby()
    handleDisconnect(s, 2, "c2", now())
    const r = handleMessage(s, input(1, { type: "start_game" }, "c1"))
    expect(r.error?.code).toBe("no_opponent")
  })

  it("only works from the lobby once, and broadcasts round_started", () => {
    const s = lobby()
    const r = handleMessage(s, input(2, { type: "start_game" }, "c2")) // joiner may start it too
    expect(r.error).toBeUndefined()
    expect(s.phase).toBe("build")
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    expect(types).toEqual(["round_started"])
    const r2 = handleMessage(s, input(1, { type: "start_game" }, "c1"))
    expect(r2.error?.code).toBe("wrong_phase")
  })
})

describe("build phase rules", () => {
  it("both players paint at the same time, but not after build_done", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    // both players paint concurrently — each against their own half and budget
    for (const me of [1, 2] as PlayerNum[]) {
      const r = handleMessage(s, input(me, PAINT([[halfX(s, me, 1), 1]]), "c" + me))
      expect(r.error).toBeUndefined()
      expect(s.build!.budget[me]).toBe(99)
    }
    // once a player hands their fort in, painting is over for them
    handleMessage(s, input(1, { type: "build_done", figPos: [40, 640] }, "c1"))
    const r = handleMessage(s, input(1, PAINT([[halfX(s, 1, 3), 3]]), "c1"))
    expect(r.error?.code).toBe("already_done")
    // the other player is still free to build
    const r2 = handleMessage(s, input(2, PAINT([[halfX(s, 2, 3), 3]]), "c2"))
    expect(r2.error).toBeUndefined()
  })

  it("rejects painting outside the own half and on the ground rows", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    const oppHalfX = halfX(s, other(me), 10) // a column in the *opponent's* half
    let r = handleMessage(s, input(me, PAINT([[oppHalfX, 10]]), "c" + me))
    expect(r.error?.code).toBe("bad_request")
    r = handleMessage(s, input(me, PAINT([[halfX(s, me, 10), 80]]), "c" + me))
    expect(r.error?.code).toBe("bad_request")
  })

  it("charges one unit per new cell and repaints are free", () => {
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
    expect(r.error).toBeUndefined()
    expect(s.build!.cells[me]).toHaveLength(2)
    expect(s.build!.budget[me]).toBe(98)
    expect(r.effects[0]!.msg).toMatchObject({ type: "build_state", budget: 98 })
  })

  it("enforces the 100-unit budget", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    // 100 unique cells across two rows of the own half
    const cells: [number, number][] = []
    for (let i = 0; i < 70; i++) cells.push([halfX(s, me, i), 5])
    for (let i = 0; i < 30; i++) cells.push([halfX(s, me, i), 6])
    let r = handleMessage(s, input(me, PAINT(cells), "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.build!.budget[me]).toBe(0)
    r = handleMessage(s, input(me, PAINT([[halfX(s, me, 40), 7]]), "c" + me))
    expect(r.error?.code).toBe("out_of_budget")
  })

  it("erase only removes own cells, refunds 1 each and caps at 25", () => {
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
    expect(r.error).toBeUndefined()
    expect(s.build!.budget[me]).toBe(98)
    expect(s.build!.cells[me]).toHaveLength(2)
    // cannot erase cells that were never painted
    r = handleMessage(s, input(me, ERASE([[halfX(s, me, 50), 1]]), "c" + me))
    expect(r.error?.code).toBe("bad_request")
    // undo limit: 24 more left, asking for 30 is rejected atomically
    const many = Array.from({ length: 30 }, (_, i): [number, number] => [halfX(s, me, i + 10), 2])
    r = handleMessage(s, input(me, ERASE(many), "c" + me))
    expect(r.error?.code).toBe("undo_limit")
    expect(s.build!.undoUsed[me]).toBe(1)
  })

  it("starts the battle once both forts are handed in — any order", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    // the first build_done only announces it — the other player keeps building
    let r = handleMessage(s, input(1, { type: "build_done", figPos: [40, 640] }, "c1"))
    expect((r.effects[0]!.msg as { type: string }).type).toBe("build_done")
    expect((r.effects[0]!.msg as { player: number }).player).toBe(1)
    expect(s.phase).toBe("build")
    // a repeat build_done is an idempotent no-op
    r = handleMessage(s, input(1, { type: "build_done", figPos: [40, 640] }, "c1"))
    expect(r.error).toBeUndefined()
    expect(r.effects).toEqual([])
    // the second one starts the battle
    r = handleMessage(s, input(2, { type: "build_done", figPos: [900, 640] }, "c2"))
    expect(s.phase).toBe("battle")
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    expect(types).toEqual(["build_done", "battle_start", "turn_start"])
    expect((r.effects[2]!.msg as { player: number }).player).toBe(s.starter)
    expect(s.battle!.turn).toBe(s.starter)
    expect(s.battle!.movesLeft).toBe(230)
  })
})

describe("battle rules", () => {
  it("rejects actions from the non-active player", () => {
    const s = battle()
    const notMe = other(s.battle!.turn)
    const r = handleMessage(s, input(notMe, MOVE(10), "c" + notMe))
    expect(r.error?.code).toBe("not_your_turn")
  })

  it("tracks the move budget with tolerance", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, MOVE(229.6), "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.battle!.movesLeft).toBeCloseTo(0.4, 5)
    r = handleMessage(s, input(me, MOVE(1.0), "c" + me))
    expect(r.error).toBeUndefined() // within the 1px tolerance
    r = handleMessage(s, input(me, MOVE(1.0), "c" + me))
    expect(r.error?.code).toBe("out_of_moves")
  })

  it("tracks jetpack fuel with tolerance", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, JET(3.96), "c" + me))
    expect(r.error).toBeUndefined()
    r = handleMessage(s, input(me, JET(0.04), "c" + me))
    expect(r.error).toBeUndefined()
    r = handleMessage(s, input(me, JET(0.06), "c" + me))
    expect(r.error?.code).toBe("out_of_fuel")
  })

  it("allows exactly one shot per turn and relays it", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, FIRE(me), "c" + me))
    expect(r.error).toBeUndefined()
    expect((r.effects[0]!.msg as { type: string }).type).toBe("fired")
    r = handleMessage(s, input(me, FIRE(me), "c" + me))
    expect(r.error?.code).toBe("already_fired")
  })

  it("pickaxe costs 10 px; whiffs are free", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, PICK(me, null), "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.battle!.movesLeft).toBe(230)
    r = handleMessage(s, input(me, PICK(me, [10, 10]), "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.battle!.movesLeft).toBe(220)
    // exhaust the budget, then the pickaxe is denied
    for (let i = 0; i < 22; i++) handleMessage(s, input(me, PICK(me, [11, 10]), "c" + me))
    r = handleMessage(s, input(me, PICK(me, [12, 10]), "c" + me))
    expect(r.error?.code).toBe("out_of_moves")
  })

  it("end_turn offers the turn; confirm_turn resets budgets and starts the turn", () => {
    const s = battle()
    const me = s.battle!.turn
    const nxt = other(me)
    handleMessage(s, input(me, MOVE(50), "c" + me))
    handleMessage(s, input(me, FIRE(me), "c" + me))
    // the non-active player cannot end the turn
    let r = handleMessage(s, input(nxt, { type: "end_turn", world: {} }, "c" + nxt))
    expect(r.error?.code).toBe("not_your_turn")
    // active player ends it
    r = handleMessage(s, input(me, { type: "end_turn", world: { cp: nxt } }, "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.battle!.awaitingConfirm).toBe(true)
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    expect(types).toEqual(["turn_end", "turn_offer"])
    // actions are silently dropped while awaiting the confirm (trailing
    // in-flight accounting from the ender — the end_turn world is authoritative)
    r = handleMessage(s, input(me, MOVE(10), "c" + me))
    expect(r.error).toBeUndefined()
    expect(r.effects).toEqual([])
    // the previous player cannot confirm
    r = handleMessage(s, input(me, { type: "confirm_turn" }, "c" + me))
    expect(r.error?.code).toBe("not_your_turn")
    // the offered player confirms
    r = handleMessage(s, input(nxt, { type: "confirm_turn" }, "c" + nxt))
    expect(r.error).toBeUndefined()
    expect(s.battle!.turn).toBe(nxt)
    expect(s.battle!.movesLeft).toBe(230)
    expect(s.battle!.fired).toBe(false)
    expect((r.effects[0]!.msg as { player: number }).player).toBe(nxt)
    // double confirm rejected
    r = handleMessage(s, input(nxt, { type: "confirm_turn" }, "c" + nxt))
    expect(r.error?.code).toBe("not_your_turn")
  })

  it("rejects actions outside the battle phase", () => {
    const s = lobby()
    const r = handleMessage(s, input(1, MOVE(10), "c1"))
    expect(r.error?.code).toBe("wrong_phase")
  })

  it("relays snapshots and stores sync_world for rejoins", () => {
    const s = battle()
    const me = s.battle!.turn
    let r = handleMessage(s, input(me, SNAP(me), "c" + me))
    expect((r.effects[0]!.msg as { type: string }).type).toBe("snapshot")
    r = handleMessage(s, input(me, WORLD(me, { cp: me, sol: "x" }), "c" + me))
    expect(s.battle!.world).toEqual({ cp: me, sol: "x" })
    expect((r.effects[0]!.msg as { type: string }).type).toBe("world")
  })
})

describe("explosions, lives and game over", () => {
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

  it("applies victim lives and broadcasts game_over at zero", () => {
    const s = battle()
    const me = s.battle!.turn
    const victim = other(me)
    // hit once: 3 → 2
    let r = handleMessage(s, input(me, explode(2, victim), "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.battle!.lives[victim]).toBe(2)
    expect(s.phase).toBe("battle")
    // hit to zero → game over
    r = handleMessage(s, input(me, explode(0, victim), "c" + me))
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    expect(types).toEqual(["exploded", "game_over"])
    expect(s.phase).toBe("gameover")
    expect(s.loser).toBe(victim)
    expect((r.effects[1]!.msg as { winner: number }).winner).toBe(me)
    // no further battle actions
    const r2 = handleMessage(s, input(me, MOVE(1), "c" + me))
    expect(r2.error?.code).toBe("wrong_phase")
  })

  it("rejects nonsense victim data", () => {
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
    expect(r.error?.code).toBe("bad_request")
  })

  it("lives are monotonic: a delayed blast reporting stale lives never restores them", () => {
    const s = battle()
    const me = s.battle!.turn
    const victim = other(me)
    // the newer blast (1 life left) is applied first…
    handleMessage(s, input(me, explode(1, victim), "c" + me))
    expect(s.battle!.lives[victim]).toBe(1)
    // …then an older delayed blast reporting 2 lives arrives out of order
    const r = handleMessage(s, input(me, explode(2, victim), "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.battle!.lives[victim]).toBe(1) // never goes back up
  })

  it("rematch needs both players and swaps sides + alternates the starter", () => {
    const s = battle()
    const me = s.battle!.turn
    const victim = other(me)
    handleMessage(s, input(me, explode(0, victim), "c" + me))
    const oldSides = { ...s.sides }
    const oldStarter = s.starter
    const loser = s.loser!
    let r = handleMessage(s, input(loser, { type: "rematch" }, "c" + loser))
    expect(r.error).toBeUndefined()
    expect((r.effects[0]!.msg as { type: string }).type).toBe("rematch_waiting")
    expect(s.phase).toBe("gameover")
    r = handleMessage(s, input(me, { type: "rematch" }, "c" + me))
    expect(r.error).toBeUndefined()
    expect(s.phase).toBe("build")
    expect(s.round).toBe(2)
    expect(s.sides[1]).toBe(oldSides[2])
    expect(s.sides[2]).toBe(oldSides[1])
    expect(s.starter).toBe(other(oldStarter))
    expect(s.build!.budget[1]).toBe(100)
  })
})

describe("connection lifecycle", () => {
  it("notifies the peer on disconnect and marks the player gone", () => {
    const s = lobby()
    const r = handleDisconnect(s, 2, "c2", now())
    expect(r.error).toBeUndefined()
    expect(s.players[2]!.connected).toBe(false)
    expect((r.effects[0]!.msg as { type: string }).type).toBe("player_left")
    // a stale socket disconnecting later changes nothing
    const r2 = handleDisconnect(s, 2, "c2", now())
    expect(r2.effects).toEqual([])
  })

  it("rejoin rebinds, resumes state privately during build", () => {
    const s = lobby()
    handleMessage(s, input(1, { type: "start_game" }, "c1"))
    const me = s.starter
    const otherP = other(me)
    handleMessage(s, input(me, PAINT([[halfX(s, me, 3), 3]]), "c" + me))
    handleDisconnect(s, otherP, "c" + otherP, now())
    const token = s.players[otherP]!.token
    const r = rejoinSession(s, input(null, { type: "rejoin", sessionId: s.sessionId, token }, "c9"))
    expect(r.error).toBeUndefined()
    const resumed = r.effects[0]!.msg
    expect(resumed.type).toBe("session_resumed")
    const build = resumed.build as {
      yourCells: unknown
      budget: number
      done: Record<string, boolean>
    }
    expect(build.yourCells).toEqual([]) // no fort leak of the builder
    expect(build.budget).toBe(100)
    expect(build.done).toEqual({ 1: false, 2: false })
  })

  it("battle rejoin includes the world and requests a fresh one when a turn is in flight", () => {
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
    expect(types1).toContain("world_request")
    expect(types1).toContain("player_back")
    const resumed1 = r1.effects[0]!.msg as { battle: { turn: number } }
    expect(resumed1.battle.turn).toBe(active)

    // case 2: awaiting confirm → the offer's world is already stored
    handleMessage(s, input(active, { type: "end_turn", world: { cp: spectator } }, "c" + active))
    const r2 = rejoinSession(
      s,
      input(null, { type: "rejoin", sessionId: s.sessionId, token }, "c9b"),
    )
    const types2 = r2.effects.map((e) => (e.msg as { type: string }).type)
    expect(types2).not.toContain("world_request")
    const resumed2 = r2.effects[0]!.msg as { battle: { world: unknown } }
    expect(resumed2.battle.world).toEqual({ cp: spectator })
  })

  it("rejects a wrong token", () => {
    const s = lobby()
    const r = rejoinSession(
      s,
      input(null, { type: "rejoin", sessionId: s.sessionId, token: "WRONG" }, "c9"),
    )
    expect(r.error?.code).toBe("session_not_found")
  })

  it("superseded sockets are locked out", () => {
    const s = battle()
    const me = s.battle!.turn
    const token = s.players[me]!.token
    // player rejoins from a new socket
    rejoinSession(s, input(null, { type: "rejoin", sessionId: s.sessionId, token }, "c-new"))
    // the old socket may no longer act
    const r = handleMessage(s, input(me, MOVE(10), "c" + me))
    expect(r.error?.code).toBe("superseded")
    // the new one can
    const r2 = handleMessage(s, input(me, MOVE(10), "c-new"))
    expect(r2.error).toBeUndefined()
  })

  it("leave notifies the peer", () => {
    const s = battle()
    const r = handleMessage(s, input(1, { type: "leave" }, "c1"))
    expect((r.effects[0]!.msg as { type: string }).type).toBe("player_left")
    expect(s.players[1]!.connected).toBe(false)
  })
})

describe("stream ordering (sequence numbers)", () => {
  const snapWith = (me: PlayerNum, sq: number): ClientMessage => ({
    type: "snapshot",
    sq,
    t: 1,
    st: "COMBAT",
    figs: [{}, {}],
  })

  it("snapshots relay without persisting; ones older than the stored world are dropped", () => {
    const s = battle()
    const me = s.battle!.turn
    // a fresh snapshot relays and persists nothing (noSave) — the 15 Hz
    // stream must not contend on the session's optimistic lock
    let r = handleMessage(s, input(me, snapWith(me, 5), "c" + me))
    expect(r.effects).toHaveLength(1)
    expect(r.noSave).toBe(true)
    expect(s.battle!.relaySq[me]).toBe(0) // snapshots never wear the counter
    // sync_world persists and advances the high-water mark
    r = handleMessage(s, input(me, { type: "sync_world", sq: 9, world: { v: "new" } }, "c" + me))
    expect(r.noSave).toBeUndefined()
    expect(s.battle!.relaySq[me]).toBe(9)
    // a snapshot older than the stored world is stale — dropped, still relay-only
    r = handleMessage(s, input(me, snapWith(me, 8), "c" + me))
    expect(r.error).toBeUndefined()
    expect(r.effects).toEqual([])
    expect(r.noSave).toBe(true)
    // newer — relayed
    r = handleMessage(s, input(me, snapWith(me, 10), "c" + me))
    expect((r.effects[0]!.msg as { sq: number }).sq).toBe(10)
  })

  it("a stale pickaxe still costs the move budget and is still relayed", () => {
    const s = battle()
    const me = s.battle!.turn
    handleMessage(s, input(me, WORLD(me, { v: "new" }), "c" + me)) // advance the persisted stream
    const stale = s.battle!.relaySq[me]
    const r = handleMessage(
      s,
      input(me, { type: "pickaxe", sq: stale - 1, cell: [10, 10] }, "c" + me),
    )
    expect(r.error).toBeUndefined()
    expect(r.effects).toHaveLength(1) // discrete event — always relayed
    expect((r.effects[0]!.msg as { type: string }).type).toBe("pickaxed")
    expect(s.battle!.movesLeft).toBe(MOVE_BUDGET - PICK_COST) // budget always applied
  })

  it("a stale explosion still updates lives, is relayed, and ends the game", () => {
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
    expect(r.error).toBeUndefined()
    const types = r.effects.map((e) => (e.msg as { type: string }).type)
    expect(types).toEqual(["exploded", "game_over"]) // discrete events are never dropped
    expect(s.phase).toBe("gameover")
  })

  it("a stale sync_world never overwrites the newer stored world", () => {
    const s = battle()
    const me = s.battle!.turn
    handleMessage(s, input(me, WORLD(me, { v: "new" }), "c" + me))
    const last = s.battle!.relaySq[me]
    const r = handleMessage(
      s,
      input(me, { type: "sync_world", sq: last - 1, world: { v: "old" } }, "c" + me),
    )
    expect(r.error).toBeUndefined()
    expect(r.effects).toEqual([])
    expect(s.battle!.world).toEqual({ v: "new" })
    handleMessage(
      s,
      input(me, { type: "sync_world", sq: last + 1, world: { v: "newer" } }, "c" + me),
    )
    expect(s.battle!.world).toEqual({ v: "newer" })
  })

  it("sequence numbers are per player: the next turn starts a fresh stream", () => {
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
    expect(r.error).toBeUndefined()
    expect(r.effects).toHaveLength(1)
  })

  it("rejects missing or invalid sequence numbers", () => {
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
    expect(r.error?.code).toBe("bad_request")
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
    expect(r.error?.code).toBe("bad_request")
  })

  it("session_resumed carries the relay sequence so a rejoining player can continue", () => {
    const s = battle()
    const me = s.battle!.turn
    handleMessage(s, input(me, WORLD(me, { v: "new" }), "c" + me))
    const resumed = resumedState(s, other(me))
    const battleInfo = resumed.battle as { relaySq: Record<string, number> }
    expect(battleInfo.relaySq[String(me)]).toBeGreaterThan(0)
  })
})

describe("parsing", () => {
  it("requires the protocol envelope", () => {
    expect(parseClientMessage("nonsense")).toBeNull()
    expect(parseClientMessage('{"type":"ping"}')).toBeNull() // missing v
    expect(parseClientMessage('{"v":1,"type":"ping"}')).toEqual({ v: 1, type: "ping" })
  })
})
