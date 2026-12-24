# Pixel Blaster Online — Gaming Protocol v1

A **server-authoritative session protocol** for two-player online matches, carried
over a single WebSocket connection per player. The backend is 100 % serverless
(API Gateway WebSocket + Lambda + DynamoDB) and enforces every _discrete_ game
rule, so clients cannot play out of turn, overspend budgets, fire twice, or peek
at the opponent's fort while building.

## Model of authority

| Concern                                                            | Authority                                                                                       |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------- |
| Sessions, join flow, reconnection                                  | **Server**                                                                                      |
| Round setup (starter, sides, map seed)                             | **Server** (random, same values broadcast to both)                                              |
| Build rules (budget, undo limit, own half, done flag)              | **Server** (validates every paint/erase)                                                        |
| Turn order, move budget, jetpack fuel, one shot/turn, pickaxe cost | **Server** (validates every action)                                                             |
| Lives / game over                                                  | **Server** (updated from validated `event` messages)                                            |
| Continuous physics (walking, projectiles, falling pieces, barrels) | **Active player's client** — it simulates and streams; the opponent's client renders the stream |

### Update sequencing

Every **streamed update** from the active player — `fire`, `pickaxe`,
`snapshot`, `event`, `sync_world` — carries a `sq` field: a sequence number
that increases monotonically per player (starting over each round). Because
each WebSocket frame is a separate, concurrent Lambda invocation, updates can
be processed and delivered out of order:

- **State-replacement updates** (`snapshot`, `sync_world`) are gated per
  sender on both sides: an update whose `sq` is not higher than the newest
  applied one from the same player is discarded — never relayed by the
  server, never applied by the spectator. This is what keeps the rendered
  stream smooth.
- **Snapshots are relay-only**: the server persists nothing for them (the
  persisted `sync_world` marks the high-water `sq`). A 15 Hz stream that
  wrote the session on every frame would contend on the session's
  optimistic lock and could starve rare stateful messages of their retries.
- **Discrete events** (`fired`, `pickaxed`, `exploded`) are always relayed
  and applied: they are idempotent, and dropping one to a cross-kind ordering
  race would lose a shot or a blast entirely.
- Order-independent accounting (move/fuel sums, pickaxe budget, monotonic
  life minimums) is processed by the server regardless of arrival order.
- **Rejoin**: `session_resumed` carries the per-player `relaySq` high-water
  mark; a rejoining client continues numbering from its own mark so its
  stream is never mistaken for stale.

The active player also sends a full `sync_world` when a shot resolves, which
promptly heals any state an out-of-order delivery could have left behind.

The client whose turn it is ("active player") runs the physics simulation
locally (zero input latency) and streams lightweight world updates to the
other client ("spectator"), which renders them. Discrete actions are validated
by the server before they are relayed, so a modified client can only cheat
within physics outcomes (positions it reports), never against the rules of
flow, budgets and turns. This trade-off is deliberate: the float/dt physics
cannot run on Lambda, and the game is a duel, so the only party a cheating
active client could wrong is its opponent — the server still guarantees the
structural rules.

## Transport & framing

- Client connects to `wss://<api-id>.execute-api.<region>.amazonaws.com/prod`.
- Every frame is a single JSON text message: `{"v":1,"type":"<type>",...}`.
- Clients may include `"rid": <number>` on a request; error replies echo it.
- The server answers an idle connection with `pong` (clients ping every 30 s;
  API Gateway closes idle sockets after 10 minutes).
- All coordinate values are in **grid cells** (`x` 0–159, `y` 0–89, ground rows
  start at `y = 80`) unless clearly screen-space (projectile origins, blast
  positions — pixels). Player numbers are `1` or `2`. Sides are `0` = left,
  `1` = right.

## Sessions

- `create_session` → server generates a **random 6-character code**
  (alphabet `ABCDEFGHJKLMNPQRSTUVWXYZ23456789`, no ambiguous glyphs), the
  caller becomes **player 1**, and receives a secret **player token**.
- `join_session {code}` (case-insensitive) → caller becomes **player 2**, if
  the session exists, is in the lobby, and player 2 is not taken.
- A player is identified by their token, not by the socket: after a
  disconnect they can `rejoin {sessionId, token}` from any device and the
  game resumes. Sessions expire after **2 h of inactivity** (DynamoDB TTL).
- No authentication of any other kind is involved — knowing the 6-character
  code is the only way to join.

## Message reference

### Client → server

| type             | fields                                                                        | valid when                          | server validates                                                                                           |
| ---------------- | ----------------------------------------------------------------------------- | ----------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `ping`           | –                                                                             | always                              | –                                                                                                          |
| `create_session` | `name`, `hair` (0–4), `shirt` (0–5)                                           | not in a session                    | name length 1–16 → player 1 + new 6-char code                                                              |
| `join_session`   | `code`, `name`, `hair`, `shirt`                                               | not in a session                    | session exists, phase `lobby`, slot free → player 2                                                        |
| `rejoin`         | `sessionId`, `token`                                                          | not in a session                    | token matches → rebinding to the new socket                                                                |
| `start_game`     | –                                                                             | `lobby`, both connected             | → round 1                                                                                                  |
| `paint`          | `cells: [[x,y],...]`                                                          | build phase, before my `build_done` | each cell: in bounds, `y < 80`, **own half**, not already mine; `budget ≥ 1` per new cell                  |
| `erase`          | `cells: [[x,y],...]`                                                          | build phase, before my `build_done` | cells are my own painted cells; `undoUsed + n ≤ 25`; refund 1/cell                                         |
| `build_done`     | `figPos: [x,y]` (lifted soldier position)                                     | build phase, not already done       | announced to both; the second one starts the battle                                                        |
| `move`           | `dist` (px walked, > 0)                                                       | battle, my turn, no pending confirm | accumulated `≤ 230 px` (+1 px tolerance)                                                                   |
| `jet`            | `dt` (seconds of thrust)                                                      | battle, my turn                     | accumulated `≤ 4 s` (+0.05 s tolerance)                                                                    |
| `jump`           | –                                                                             | battle, my turn                     | rate-limited (30/turn)                                                                                     |
| `fire`           | `sq`, `w` (0 rocket / 1 cannon), `ang`, `pwr`, `o` (muzzle px), `fc` (facing) | battle, my turn, not fired yet      | **one shot per turn** → relayed to opponent                                                                |
| `pickaxe`        | `sq`, `cell: [x,y] \| null`                                                   | battle, my turn                     | swing costs **10 px** of the move budget; `null` = free whiff → relayed                                    |
| `snapshot`       | `sq`, `t`, `st`, `figs` (both soldiers' transient state)                      | battle, my turn                     | relayed to the opponent (~15 Hz)                                                                           |
| `event`          | `sq`, `kind: "explode"`, `pos`, `radius`, `destroyed`, `victims`, `ignited`   | battle, my turn                     | lives updated monotonically (a life total never goes back up); **0 → game over** broadcast → relayed       |
| `sync_world`     | `sq`, `world` (full serialized world)                                         | battle, my turn                     | relayed (sent in reply to `world_request` and when a shot resolves)                                        |
| `end_turn`       | `world` (full serialized world)                                               | battle, my turn                     | stores world, offers turn to opponent                                                                      |
| `confirm_turn`   | –                                                                             | battle, I am the offered player     | sent automatically on `turn_offer` (no user-facing dialog) → my turn starts (budgets reset by server rule) |
| `rematch`        | –                                                                             | `gameover`                          | both players must send it → new round (sides swap, starter alternates, new map seed)                       |
| `leave`          | –                                                                             | in a session                        | marks me disconnected, peer notified                                                                       |

Violations are answered with `error {code, message, rid}` and **no state
change** — with one deliberate exception: trailing `move`/`jet`/`jump`/
`pickaxe`/`snapshot`/`sync_world` messages from the player who just ended
their turn (still in flight while `end_turn` was processed) are **silently
dropped** — the `end_turn` world snapshot is authoritative, so the leftovers
are moot. Because each WebSocket frame is a separate concurrent Lambda
invocation, per-turn accounting is also order-independent on the server
(sums for moves/fuel, the minimum for life totals). Codes: `not_your_turn`, `wrong_phase`, `bad_request`,
`session_not_found`, `session_full`, `game_in_progress`, `no_opponent`,
`out_of_budget`, `undo_limit`, `not_in_session`, `already_fired`,
`out_of_moves`, `out_of_fuel`, `superseded`.

### Server → client

| type                          | fields                                                                                       | to                                          |
| ----------------------------- | -------------------------------------------------------------------------------------------- | ------------------------------------------- |
| `pong`                        | –                                                                                            | sender                                      |
| `session_created`             | `sessionId`, `token`, `player: 1`                                                            | creator                                     |
| `session_joined`              | `sessionId`, `token`, `player: 2`, `opponent`                                                | joiner                                      |
| `session_resumed`             | full state (see below)                                                                       | rejoining player                            |
| `player_joined`               | `player: 2`, `info {name, hair, shirt}`                                                      | player 1                                    |
| `player_left` / `player_back` | `player`                                                                                     | peer                                        |
| `round_started`               | `round`, `seed`, `starter`, `sides {"1": 0\|1, "2": 0\|1}`, `players {"1": info, "2": info}` | both                                        |
| `build_done`                  | `player` (who finished their fort)                                                           | both                                        |
| `build_state`                 | `budget`, `undoUsed`                                                                         | acting builder (ack after each paint/erase) |
| `battle_start`                | `forts {p1: [[x,y],...], p2: [...]}`, `figs {p1: [x,y], p2: [x,y]}`                          | both                                        |
| `turn_end`                    | `endedBy`                                                                                    | both                                        |
| `turn_offer`                  | `player` (you), `world`                                                                      | offered (next) player                       |
| `turn_start`                  | `player`                                                                                     | both                                        |
| `fired`                       | `from`, `w`, `ang`, `pwr`, `o`, `fc`                                                         | opponent (spectator spawns the projectile)  |
| `pickaxed`                    | `from`, `cell`                                                                               | opponent                                    |
| `exploded`                    | `from`, `pos`, `radius`, `destroyed`, `victims`, `ignited`                                   | opponent                                    |
| `snapshot`                    | `from`, `t`, `st`, `figs`                                                                    | opponent                                    |
| `world`                       | `from`, `world`                                                                              | opponent                                    |
| `world_request`               | –                                                                                            | active player (send `sync_world` back)      |
| `game_over`                   | `loser`, `winner`                                                                            | both                                        |
| `rematch_waiting`             | `from`                                                                                       | peer                                        |
| `error`                       | `code`, `message`, `rid?`                                                                    | sender                                      |

`session_resumed` contains: `phase`, `round`, `seed`, `starter`, `sides`,
`players`, and — depending on the phase — the player's **own** build cells +
budget + undo count + both players' build-done flags (never the opponent's
cells; forts stay hidden until battle), the battle turn/awaiting-confirm
state with the full `world` (public during battle), or the game-over result +
rematch flags.

### `world` (full serialized world)

Emitted by the active client with `end_turn`/`sync_world`:

```json
{
  "cp": 1, "st": "COMBAT",
  "sol": "<base64: bit-packed 160×90 solid grid>",
  "p1": [[x,y], ...], "p2": [[x,y], ...],   // fortification cells per owner
  "rock": [[x,y], ...],                      // boulder cells
  "bar": [[id,x,y], ...],                    // oil barrel cells
  "figs": [ {...}, {...} ],                  // per player, full soldier state
  "burn": [ {...} ],                         // burning/flying barrels
  "lives": [3, 3]
}
```

The spectator applies it verbatim (it also gets the same map `seed` at
`round_started` so both clients generate identical boulders/barrels — the
server itself never needs to know the map layout).

### `figs` snapshot (transient, ~15 Hz)

```json
{"t": 1234, "st": "COMBAT", "figs": [
  {"p":[x,y], "v":[vx,vy], "aim":45.0, "pw":70.0, "wp":0, "fc":1,
   "mv":230.0, "fired":false, "jet":false, "jf":4.0, "hurt":0.0, "vis":true},
  ...]}
```

## Round flow

1. **Lobby** — both players connected; either sends `start_game`.
2. **`round_started`** — server picks starter (alternates each round), sides
   (swap each round), and a 31-bit map seed (same on both clients).
3. **Build** — **both players build at the same time**: each may `paint`/
   `erase` from `round_started` until they send `build_done` (the server
   tracks each player's cells; the opponent receives **nothing** about the
   fort, so privacy holds by construction). Each `build_done` is announced
   to both (`build_done {player}`); the second one triggers
   **`battle_start`** (both fort cell lists + each soldier's final
   position) followed immediately by **`turn_start {starter}`** — the
   first turn needs no confirmation.
4. **Battle** — turns alternate. The active player simulates, streams
   `snapshot`/`fire`/`event`/`pickaxe`, and ends with `end_turn {world}`.
   The next player gets `turn_offer {world}`, replies `confirm_turn` (sent
   automatically by the client — no confirm dialog), and
   both receive `turn_start`. Explosions carry the affected cells, victims
   (with updated lives) and ignited barrels; the server applies lives and
   broadcasts `game_over` when a life total reaches 0.
5. **Game over** — both players send `rematch`; when both have, a new
   `round_started` begins (sides swapped, starter alternated, fresh seed).

## Reconnection

- The client persists `sessionId` + `token` locally and offers **rejoin**.
- On `rejoin`, the server rebinds the player to the new socket, notifies the
  peer (`player_back`), and delivers `session_resumed` with everything
  needed to continue. If a battle turn was in flight, the server asks the
  active player for a fresh `world` (`world_request` → `sync_world`) and
  relays it to the rejoiner.
- If the active player disconnects mid-turn, the turn simply stalls (the
  spectator sees `player_left`) until they rejoin.

## Rule constants (must match `scripts/main.gd` / `scripts/forts.gd`)

| constant         | value                                   |
| ---------------- | --------------------------------------- |
| grid             | 160 × 90 cells, ground starts at row 80 |
| build budget     | 100 cells per player per round          |
| undo/erase limit | 25 cells per player per round           |
| move budget      | 230 px per turn                         |
| jetpack fuel     | 4.0 s per turn                          |
| pickaxe cost     | 10 px per swing                         |
| lives            | 3 per player per round                  |
| rocket / cannon  | one shot per turn                       |
| session expiry   | 2 h idle (server-side TTL)              |
