/**
 * End-to-end smoke test of the gaming protocol against the local dev server
 * (npm run dev in another terminal, then: node scripts/protocol-smoke.ts).
 * Plays a complete match between two scripted clients.
 */
import WebSocket from "ws"
import type { RawData } from "ws"

const URL = process.env.SMOK_URL ?? "ws://localhost:8080"

/** Decode a ws frame (Buffer | ArrayBuffer | Buffer[]) to text safely. */
const messageText = (d: RawData): string =>
  Array.isArray(d)
    ? Buffer.concat(d).toString()
    : Buffer.isBuffer(d)
      ? d.toString()
      : Buffer.from(d).toString()
const log = (...a: unknown[]) => console.log("   ", ...a)
/** generous per-message wait: right after a deploy the first Lambda
 *  invocations are cold starts and can take seconds */
const WAIT_MS = 10_000

class TestClient {
  sock: WebSocket
  nextId = 1
  sq = 0 // stream sequence number (fire/pickaxe/snapshot/event/sync_world)
  player = 0
  token = ""
  sessionId = ""
  pending: Array<{
    resolve: (m: Record<string, unknown>) => void
    matches: (m: Record<string, unknown>) => boolean
  }> = []
  inbox: Record<string, unknown>[] = []

  name: string

  constructor(name: string) {
    this.name = name
  }

  private makeSocket(): void {
    this.sock = new WebSocket(URL)
    if (process.env.SMOK_DEBUG !== undefined) {
      this.sock.on("open", () => console.log(`   [${this.name}] socket OPEN`))
      this.sock.on("error", (e) => console.log(`   [${this.name}] socket ERROR ${e.message}`))
      this.sock.on("close", (c, r) =>
        console.log(`   [${this.name}] socket CLOSE ${c} ${r.toString()}`),
      )
      this.sock.on("unexpected-response", (_req, res) =>
        console.log(`   [${this.name}] unexpected-response HTTP ${res.statusCode}`),
      )
    }
    this.sock.on("message", (d) => {
      const m = JSON.parse(messageText(d)) as Record<string, unknown>
      if (process.env.SMOK_DEBUG !== undefined)
        console.log(`   [${this.name}] <<`, JSON.stringify(m))
      const hit = this.pending.find((p) => p.matches(m))
      if (hit) {
        this.pending.splice(this.pending.indexOf(hit), 1)
        hit.resolve(m) // consumed by a waiting caller — never enters the inbox
      } else {
        this.inbox.push(m)
      }
    })
  }

  /** connect with timeout + retries — transient network stalls must not
   *  leave the suite hanging on a silent TCP connect */
  async open(): Promise<void> {
    for (let attempt = 1; attempt <= 3; attempt++) {
      this.makeSocket()
      try {
        await new Promise<void>((res, rej) => {
          const timer = setTimeout(() => {
            this.sock.terminate()
            rej(new Error("connect timeout"))
          }, 10000)
          this.sock.once("open", () => {
            clearTimeout(timer)
            res()
          })
          this.sock.once("error", (e) => {
            clearTimeout(timer)
            rej(e)
          })
        })
        return
      } catch (e) {
        if (attempt === 3) throw e
        console.log(
          `   [${this.name}] connect attempt ${attempt} failed (${(e as Error).message}) — retrying`,
        )
        await new Promise((r) => setTimeout(r, 500))
      }
    }
  }

  send(msg: Record<string, unknown>): void {
    // streamed updates are numbered; everything else goes out as-is
    if (["fire", "pickaxe", "snapshot", "event", "sync_world"].includes(String(msg.type))) {
      msg.sq = ++this.sq
    }
    this.sock.send(JSON.stringify({ v: 1, rid: this.nextId++, ...msg }))
  }

  /** send and wait for the given reply type (errors are rejected) */
  async call<T extends Record<string, unknown>>(
    msg: Record<string, unknown>,
    reply: string,
    pred?: (m: Record<string, unknown>) => boolean,
  ): Promise<T> {
    const replyP = this.wait<T>(reply, WAIT_MS, pred)
    this.send(msg)
    const r = await replyP
    if ((r as { type?: string }).type === "error")
      throw new Error(`${this.name}: ${JSON.stringify(r)}`)
    return r
  }

  /** wait for a message of the given type (optionally matching a predicate —
   *  crucial for types the server emits more than once per round) */
  async wait<T extends Record<string, unknown>>(
    type: string,
    ms = WAIT_MS,
    pred?: (m: Record<string, unknown>) => boolean,
  ): Promise<T> {
    const matches = (m: Record<string, unknown>) => m.type === type && (pred ? pred(m) : true)
    const hit = this.inbox.find(matches)
    if (hit) {
      this.inbox.splice(this.inbox.indexOf(hit), 1)
      return Promise.resolve(hit as T)
    }
    return new Promise((resolve, reject) => {
      const p = {
        resolve: resolve as (m: Record<string, unknown>) => void,
        matches,
      }
      this.pending.push(p)
      setTimeout(() => {
        const i = this.pending.indexOf(p)
        if (i >= 0) {
          this.pending.splice(i, 1)
          reject(new Error(`${this.name}: timed out waiting for ${type}`))
        }
      }, ms)
    })
  }
}

const main = async () => {
  console.log("==> connecting two clients")
  const ann = new TestClient("Ann")
  const bob = new TestClient("Bob")
  await ann.open()
  await bob.open()

  console.log("==> create/join session")
  const created = await ann.call<Record<string, unknown>>(
    { type: "create_session", name: "Ann", hair: 0, shirt: 1 },
    "session_created",
  )
  ann.sessionId = created.sessionId as string
  ann.token = created.token as string
  ann.player = 1
  log(`session ${ann.sessionId}, Ann is player 1`)
  const joined = await bob.call<Record<string, unknown>>(
    { type: "join_session", code: ann.sessionId, name: "Bob", hair: 1, shirt: 3 },
    "session_joined",
  )
  bob.player = joined.player as number
  bob.token = joined.token as string
  await ann.wait("player_joined")

  console.log("==> start game")
  ann.send({ type: "start_game" })
  const rs = await Promise.all([
    ann.wait<Record<string, unknown>>("round_started"),
    bob.wait<Record<string, unknown>>("round_started"),
  ])
  const starter = rs[0].starter as number
  const sides = rs[0].sides as Record<string, number>
  log(`round ${String(rs[0].round)}, starter=${starter}, sides=${JSON.stringify(sides)}`)

  const halfX = (p: number, i: number) => (sides[String(p)] === 0 ? i : 159 - i)
  const second = starter === 1 ? 2 : 1

  console.log("==> build phase (both players build at the same time)")
  const builders = { 1: ann, 2: bob } as Record<number, TestClient>
  // both paint concurrently — each in their own half, against their own budget
  const paints = await Promise.all([
    builders[starter].call<Record<string, unknown>>(
      {
        type: "paint",
        cells: [
          [halfX(starter, 5), 10],
          [halfX(starter, 6), 10],
        ],
      },
      "build_state",
    ),
    builders[second].call<Record<string, unknown>>(
      {
        type: "paint",
        cells: [
          [halfX(second, 5), 10],
          [halfX(second, 6), 10],
        ],
      },
      "build_state",
    ),
  ])
  log(
    `budgets after simultaneous paint: starter=${String(paints[0].budget)}, second=${String(paints[1].budget)}`,
  )
  // the starter hands their fort in — announced to both, no turn handover
  builders[starter].send({ type: "build_done", figPos: [100, 640] })
  await Promise.all([
    ann.wait("build_done", WAIT_MS, (m) => m.player === starter),
    bob.wait("build_done", WAIT_MS, (m) => m.player === starter),
  ])
  // painting after build_done is rejected…
  builders[starter].send({ type: "paint", cells: [[halfX(starter, 8), 10]] })
  await builders[starter].wait<Record<string, unknown>>(
    "error",
    WAIT_MS,
    (m) => m.code === "already_done",
  )
  log("paint after build_done correctly rejected")
  // …while the other player keeps painting freely
  await builders[second].call<Record<string, unknown>>(
    { type: "paint", cells: [[halfX(second, 8), 10]] },
    "build_state",
  )
  builders[second].send({ type: "build_done", figPos: [900, 640] })
  const bs = await Promise.all([
    ann.wait<Record<string, unknown>>("battle_start"),
    bob.wait<Record<string, unknown>>("battle_start"),
  ])
  if (bs[0].forts === undefined || bs[0].forts === null)
    throw new Error("battle_start missing forts")
  await Promise.all([ann.wait("turn_start"), bob.wait("turn_start")])

  console.log("==> battle: starter walks, fires, explodes the opponent to 2 lives")
  const act = builders[starter]
  act.send({ type: "move", dist: 30 })
  await new Promise((r) => setTimeout(r, 100))
  act.send({ type: "fire", w: 0, ang: 45, pwr: 70, o: [10, 10], fc: 1 })
  await builders[second].wait("fired")
  act.send({ type: "move", dist: 30 })
  try {
    act.send({ type: "fire", w: 0, ang: 45, pwr: 70, o: [10, 10], fc: 1 })
    await act.wait("error")
    log("second fire correctly rejected")
  } catch {
    throw new Error("double fire was not rejected")
  }

  console.log("==> end turn + confirm")
  act.send({ type: "end_turn", world: { cp: second } })
  await Promise.all([ann.wait("turn_end"), bob.wait("turn_end")])
  const offer = await builders[second].wait<Record<string, unknown>>("turn_offer")
  if (offer.world === undefined || offer.world === null) throw new Error("turn_offer missing world")
  builders[second].send({ type: "confirm_turn" })
  await Promise.all([ann.wait("turn_start"), bob.wait("turn_start")])

  console.log("==> second player explodes the starter to 0 lives → game over")
  const act2 = builders[second]
  act2.send({
    type: "event",
    kind: "explode",
    pos: [1, 1],
    radius: 20,
    destroyed: [],
    victims: [{ p: starter, lives: 0, vx: 1, vy: -2 }],
    ignited: [],
  })
  await Promise.all([ann.wait("game_over"), bob.wait("game_over")])
  log("game over broadcast received by both")

  console.log("==> rematch from both")
  ann.send({ type: "rematch" })
  await bob.wait("rematch_waiting")
  bob.send({ type: "rematch" })
  const rs2 = await Promise.all([
    ann.wait<Record<string, unknown>>("round_started"),
    bob.wait<Record<string, unknown>>("round_started"),
  ])
  const sides2 = rs2[0].sides as Record<string, number>
  log(
    `sides round1=${JSON.stringify(sides)} round2=${JSON.stringify(sides2)} round2.round=${String(rs2[0].round)}`,
  )
  if (sides2["1"] !== sides["2"]) throw new Error("sides did not swap on rematch")
  log(`round ${String(rs2[0].round)} started, sides swapped to ${JSON.stringify(sides2)}`)

  console.log("==> reconnection")
  ann.sock.close()
  await bob.wait("player_left")
  const ann2 = new TestClient("Ann-rejoined")
  await ann2.open()
  const resumed = await ann2.call<Record<string, unknown>>(
    { type: "rejoin", sessionId: ann.sessionId, token: ann.token },
    "session_resumed",
  )
  if (resumed.player !== 1) throw new Error("rejoin did not restore player 1")
  await bob.wait("player_back")
  log("rejoin restored the session")

  ann2.sock.close()
  bob.sock.close()
  console.log("==> SMOKE TEST PASSED")
}

main().catch((e) => {
  console.error("==> SMOKE TEST FAILED:", e)
  process.exit(1)
})
