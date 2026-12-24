# Pixel Blaster

A two-player fort-building artillery duel for **Godot 4** (4.2 or newer), rendered
in chunky 2D pixels. Play it as a shared-screen hotseat game, or **online —
each player on their own device** — through the serverless gaming protocol
backend in [`serverless/`](serverless/) (see [PROTOCOL.md](PROTOCOL.md)).

Both players have 100 pixel-units of budget. In a hotseat game Player 2 looks
away while Player 1 builds; online, each player's fort stays private by
construction — the server never forwards it to the opponent until the battle
starts.

## How it works

### Phase 1 — Building (turn based, hidden)

- Each player has **100 pixel-units** of budget. One grid cell costs 1 unit
  (any brush size — the brush is just a convenience), erasing refunds what a
  cell cost, but each player may undo/erase at most **25 pixels**.
- Your **soldier stands at the centre of your half** from the start — build
  the fort around it. A block painted directly on the soldier's feet lifts the
  soldier so it stands on top of that block. Blocks painted above the soldier
  do not move it, so you can build a roof over its head.
- Players take turns painting fortifications **on their own half of the screen**
  while the opponent's half is covered by an opaque curtain and the opponent's
  drawing and soldier are completely hidden. Each new round keeps the entered
  names and color customizations, flips the players' left/right sides, and
  alternates the starting player.
- While drawing, **no gravity is in effect** — pixels float freely in mid-air.

### Phase 2 — Combat

- The instant the battle starts, the drawings become **rigid solid matter**:
  - Neighbouring pixels (4-connectivity) form connected components that hold
    together — **overhangs, arches and towers need no support from below**,
    only a connection to grounded matter.
  - A piece cut loose from the ground **falls as one rigid body**, keeping
    its shape.
  - A resting piece whose **centre of mass lies outside its support span
    topples over** — pivoting around the edge of its base. Build balanced
    structures, or use balance as a weapon: blast one side of a tower and
    watch it tip.
  - Physical matter can even pile up on a soldier's head (it just rests there).
- Each player commands their soldier to:
  - **Rocket** — flies in a dead-straight line, explosive,
  - **Cannonball** — launched ballistically and follows gravity, bigger blast,
  - **Pickaxe** — aimed digging tool: each swing destroys **exactly one
    fortification block** in the direction you aim and costs **10 moves** from
    your turn's move budget (it does not end your turn — dig a few blocks and
    still fire). The block about to be broken is highlighted. Handy for
    tunnelling out of your own fort or chipping into a neighbour's.
- Hold **J** to fire your soldier's **jetpack** and fly upward. Fuel is limited
  to **4 seconds** of continuous thrust per turn (shown as a vertical red
  gauge beside the soldier while firing) and refills at the start of each
  turn.
- Every match randomly spawns **0–3 large boulders** on the map. They block
  movement, shots and blasts like solid terrain but are **indestructible** —
  neither explosions nor the pickaxe can break them. Like fortifications they
  fall (and can topple) into holes if the ground under them is blasted away.
- **In December it snows** (purely decorative): flakes drift down all match
  long and a soft white cover slowly builds up on every exposed top surface —
  ground, fortifications, rocks and barrels alike. Explosions melt a round
  patch out of it and soldiers shovel it aside as they walk, kicking up
  little flurries; the snowfall slowly fills the craters back in. It has no
  effect on the rules whatsoever.
- Each side also gets the **same random number (0–3) of oil barrels**. A
  projectile hitting a barrel explodes normally, and the blast catapults the
  barrel away and sets it burning; it explodes **1.5 seconds later** with a
  cannonball-sized blast that hurts soldiers and fortifications and can ignite
  more barrels in a chain reaction. Barrels can fall into ground holes just
  like rocks, and stop rotating once they come to rest.
- The **ground is destructible fortification matter** too: projectiles blast
  real holes into it, and soldiers or loose fortification pieces can fall into
  those holes (the pickaxe can dig into the ground as well).
- Fortification blocks destroyed by an explosion blink red **three times**
  afterwards, showing the damage and how the hit landed.
- Both weapons blast holes into the fortifications on impact. Fortification
  pixels absorb blast: each pixel a blast passes through halves its remaining
  strength (and radius), so thick walls shield soldiers behind them — a
  3-pixel-thick wall destroys 2 pixels on a hit and its owner survives the
  first hit, but the second hit breaks through and kills.
- Each player has **3 lives**, shown as hearts along the top of the screen.
  A projectile or explosion touching a soldier costs one life, flashes the
  soldier red three times, and throws them away from the blast; the player
  survives the first two hits and the game ends on the third (the opponent
  wins, including when you blow yourself up).
- Combat is turn based; each turn you get a small walking budget to reposition.
  Firing uses up your shot for the turn. If you have moves left afterwards you
  can keep walking and/or press `Enter` to end your turn; the turn also ends
  automatically once your moves are gone. A bar above your soldier shows the
  remaining moves. When a turn ends, the next turn begins: in a local hotseat
  game a handoff dialog asks the next player to confirm with `Enter` or the
  on-screen `CONFIRM TURN` button; online the turn changes automatically —
  your controls are hidden while the opponent plays and return when your turn
  starts.

## Running

1. Install [Godot 4.2+](https://godotengine.org/download).
2. Open this folder as a project (_Project → Open_ / _Import_).
3. Press **F5**.

Hotseat play needs nothing else. For **online play** the game needs the URL of
a deployed gaming-protocol server (below); without one, the PLAY ONLINE panel
simply says so and hotseat keeps working. A server URL is picked up from (in
order): the `--server=wss://…` command line argument, `user://server.json`, a
`server.json` next to the executable, `res://server.json` (baked in at build
time by `build.sh` from `PIXELBLASTER_SERVER` or `./server.url`), and finally
the constant in `scripts/net.gd`.

Window is 1280×720 and scales to the full screen at launch (F11 / Alt+Enter,
or the on-screen `FULLSCREEN` button, toggles windowed mode). On the start
screen you can tap/click each player's name field (or press `Tab` to move
through both players' name, hair color, and T-shirt color fields). Use the ◀/▶
buttons on each color selector, `Up`/`Down`, or the mouse wheel to pick one of
five hair colors and six T-shirt colors. Each player column shows a live
character preview with their name above it. Blank name fields fall back to
“Player 1” and “Player 2”. Tap `START BUILDING` (or press `Enter`) to begin.
Names are used in turn prompts, the HUD, soldier labels, and the winner screen.
Grid constants live in `scripts/forts.gd` (`CELL`, `GW`, `GH`, `FLOOR_ROW`) —
keep `GW * CELL` = window width.

## Online multiplayer

Two players on their own devices play through the **gaming protocol** in
[PROTOCOL.md](PROTOCOL.md) over a WebSocket. On the start screen choose
**PLAY ONLINE**: one player presses `CREATE SESSION` and gets a random
6-character code, the other enters it with `JOIN` — no accounts, no login.
Either player presses `START GAME` once both are in. The connection survives
reloads and disconnects: clients keep a session token and can **REJOIN LAST
SESSION** for up to two hours after going idle.

### How it works

- **The server is the rules authority.** Every discrete rule is enforced
  server-side before anything is relayed: build budget (100) and undo limit
  (25), painting only on your own half, build/battle turn order, one shot per
  turn, the 230-px move budget, 4-second jetpack fuel, pickaxe costs, 3 lives,
  turn confirmation and the rematch flow. A modified client can lie about
  physics outcomes, but never about whose turn it is or what it may spend.
- **The active player's client simulates the physics.** The player whose turn
  it is plays with zero input latency exactly like the hotseat game, and
  streams the world (~15 Hz snapshots plus shot/explosion events) to the
  opponent, whose client renders the stream as a spectator (with its own
  local approximation of falling debris for smoothness, corrected by the full
  world snapshot that travels with every turn handoff).
- **Forts stay secret while building.** The server stores each player's
  painted cells and only broadcasts both forts with `battle_start` — the
  opponent's client physically never receives them during the build phase.
- Both clients generate the identical random map (boulders, oil barrels) from
  a server-dictated seed; rounds alternate the starting player and swap sides.

### Deploying the backend (AWS, 100 % serverless)

The backend lives in [`serverless/`](serverless/) — TypeScript throughout,
defined with the AWS CDK and deployed as one stack:

| resource                            | purpose                                                            |
| ----------------------------------- | ------------------------------------------------------------------ |
| API Gateway WebSocket               | the `wss://` endpoint the game speaks to                           |
| Lambda (`SocketHandler`)            | thin adapter around the pure rules engine (`src/engine/rules.ts`)  |
| DynamoDB `Sessions` + `Connections` | session state with optimistic locking; idle sessions reaped by TTL |
| S3 + CloudFront                     | hosts the browser build of the game                                |

```bash
cd serverless
npm install
npm run deploy        # cdk deploy + web build + S3 upload + CDN invalidation
```

`npm run deploy` bootstraps nothing itself — first time in a fresh account
run `npx cdk bootstrap aws://ACCOUNT/REGION` once. It prints the WebSocket
URL and the web URL, rebuilds the browser game with the server URL baked in
and syncs it to the CDN. The same URL can be baked into desktop builds with
`PIXELBLASTER_SERVER=wss://… ./build.sh`.

### Testing

- `serverless/` unit tests: the rules engine has full unit coverage
  (`npm test` — every budget/turn/life rule).
- `serverless/scripts/protocol-smoke.ts`: two scripted WebSocket clients play
  a complete match.
- `tests/online_e2e.gd` + `serverless/scripts/e2e-local.sh`: two **real
  headless game clients** play a full online match through the local dev
  server (`npm run dev` — the same rules engine, no AWS needed).
- `serverless/scripts/e2e-deployed.sh wss://…`: the same match against a
  deployed backend.
- CI runs all of the above on every push (`.github/workflows/serverless.yml`).

### Touch / Android tablet play

Every game action has a large visual button on screen, so the game can be
played entirely by touch on an Android tablet (only the name fields use the
on-screen keyboard):- **Start / handoff / game over:** `START BUILDING`, `CONTINUE` / `START BATTLE`,
and `PLAY AGAIN` buttons.

- **Building:** drag on your half to paint. The circular brush wheel on the
  left selects `1x1` / `2x2` / `3x3`, and the circular tool wheel on the right
  selects `PAINT` or `ERASE` mode. Tap `DONE` in the top-right corner to hand
  over.
- **Combat:** a circular movement pad sits on the left screen edge,
  vertically centered: hold its left/right wedges to walk and its up/down
  wedges to aim. Two round outer buttons, `PWR -` / `PWR +`, control cannon
  power. The circular action wheel on the right screen edge (also vertically
  centered) has five segments — `JUMP` (tap), `JETPACK` (hold), `ROCKET`,
  `CANNON`, and `PICKAXE` (tap to select) — with a central `FIRE` button (hold
  to charge and fire; it becomes `SWING` for the pickaxe). `END TURN` is in
  the top-right corner.
- **Moving controls:** both build wheels and both combat controls have a
  `DRAG` handle along their top edge. Drag the handle to reposition that
  control anywhere on screen; the positions are remembered for later turns and
  rounds.
- **Multi-touch combat:** the left pad and right action wheel accept separate
  touches at the same time, so you can walk or aim while holding `JETPACK`,
  `FIRE`, or another action.
- **Turn indicator:** during battle a large portrait of the active soldier
  appears on that player's side of the screen (left or right), matching their
  name and customizations.
- **Anywhere:** `FULLSCREEN` and `QUIT` sit along the top-right area.

## Build a standalone binary

```bash
./build.sh          # -> build/pixel-blaster, a single executable with the game embedded
```

On first run the script downloads Godot's official Linux _release_ template
(streams just the one required file out of the template package, ~100 MB) and
caches it in `~/.cache/pixel-blaster/<version>/` for future builds. If you
already have export templates installed (e.g. Arch's `godot-export-templates`
package, or via _Editor → Manage Export Templates_), they are used as-is.

- `./build.sh --web` — build the browser (WASM) version instead, into `build/web/`
- `./build.sh --no-fetch` — never download anything
- `./build.sh --template /path/to/linux_release.x86_64` — use a specific template
- `GODOT=/other/godot ./build.sh` — use a specific editor binary

The script runs a headless smoke test on the produced binary automatically.

## Build a browser version

```bash
./build.sh --web                            # -> build/web/ (index.html + WebAssembly)
(cd build/web && python3 -m http.server)     # local preview at http://localhost:8000/
```

The Web export is built _without_ thread support, so it also runs on hosts that
cannot send the cross-origin-isolation (`COOP`/`COEP`) HTTP headers that
threaded Godot builds require.

### Automated releases and GitHub Pages

Every push to `saga` runs the
[`release`](.github/workflows/release.yml) workflow. It uses
[semantic-release](https://semantic-release.gitbook.io/semantic-release/) with
Conventional Commits to determine the next version, writes that version into
`project.godot` (so the start screen shows it), builds the Linux and Web
exports, and publishes them as GitHub release assets. The Web export is also
deployed to **https://coderbyheart.github.io/castle-wars/**.

One-time setup in the repository: _Settings → Pages → Build and deployment →
Source: GitHub Actions_.

## Controls

### Building (mouse, touch, or circular wheels)

| Input                                                                     | Action                                                             |
| ------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| Drag (left mouse / finger)                                                | paint pixels (spends budget)                                       |
| Right mouse, or the right tool wheel's `ERASE` segment + drag             | erase own pixels (refunds budget; max 25 pixels erased per player) |
| The right tool wheel's `PAINT` segment                                    | switch back from erasing to painting                               |
| `1` / `2` / `3`, or the left brush wheel's `1x1` / `2x2` / `3x3` segments | brush size (1×1 / 2×2 / 3×3)                                       |
| `Enter` or the top-right `DONE` button                                    | finish your drawing, hand over                                     |

### Combat (keyboard or touch wheel/pad, hotseat — active player uses the controls)

| Input                                                           | Action                                                                                                                                                                                                                |
| --------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `A` / `D` (or arrows), or hold the left pad's left/right wedges | turn to face that way (free, even with no moves left), then walk while held (limited per turn, auto-climbs 1-cell steps)                                                                                              |
| `Shift` or the action wheel's `JUMP` segment                    | **jump** (~6 cells high — hop out of your fort, over walls)                                                                                                                                                           |
| `J` (hold) or hold the `JETPACK` segment                        | **jetpack** — fly upward for up to 4 seconds of fuel per turn (red vertical gauge while in use)                                                                                                                       |
| `W` / `S` (or arrows), or hold the left pad's up/down wedges    | aim up / down (including below horizontal)                                                                                                                                                                            |
| `Q` / `E`, or hold the outer `PWR +` / `PWR -` buttons          | increase / decrease power (cannonball)                                                                                                                                                                                |
| `1` or the `ROCKET` segment                                     | select rocket                                                                                                                                                                                                         |
| `2` or the `CANNON` segment                                     | select cannon                                                                                                                                                                                                         |
| `3` or the `PICKAXE` segment                                    | select pickaxe (aim with W/S, tap the centre `SWING` button / press Space instantly — no countdown; 1 block / 10 moves per swing)                                                                                     |
| `Space` (hold 0.7 s) or hold the centre `FIRE` button           | charge and fire the selected rocket/cannon (countdown and progress bar above the soldier); the pickaxe swings instantly                                                                                               |
| `Enter` or the top-right `END TURN` button                      | end your turn (if you have not fired yet, asks for confirmation with a 1 s lockout before a second press confirms); the next turn then starts automatically online, or via `Enter` / `CONFIRM TURN` in a hotseat game |
| `F11` (or Alt+Enter) or `FULLSCREEN` button                     | toggle fullscreen                                                                                                                                                                                                     |
| `Esc` or `QUIT` button                                          | quit game; `Enter` / `PLAY AGAIN` on the end screen restarts                                                                                                                                                          |

## Tuning

Everything interesting is a constant at the top of `scripts/main.gd`
(budget, walk distance, rocket speed, cannonball launch/gravity, blast sizes in
`scripts/projectile.gd`, settle speed, preview length...).

## Tips

- **Sound**: all effects are synthesised procedurally at startup (retro
  square/noise blips — no audio asset files): painting, erasing, brush and
  weapon clicks, handoffs, the battle fanfare, jump/land/footsteps, rocket
  and cannon launches, looping in-flight rocket and ascending cannonball-fall
  whistles, explosions, pickaxe swishes and digs, crumbling debris, and the
  victory jingle.- Anything **connected to the ground holds** — bridges and roofs supported at
  one end stand fine. But mind your **balance**: a heavy off-centre mass on a
  narrow base will tip over when the fighting starts.
- Cut a structure loose and it falls **as one piece**; topple it onto its
  neighbours by blasting the columns on one side.
- A dotted trajectory preview shows the first ~320 px of your shot. It disappears once you have fired for the turn; the pickaxe target highlight stays visible as long as you have enough moves to swing it.
- **Jump with Shift** to pop out of your own fort or over a wall — but note
  mid-air walking can't climb, and roofs will stop your head. Leave yourself
  an exit (or dig one with your cannon), or hold **J** to fly out with the
  jetpack (4 seconds of fuel per turn, red gauge shows what's left).
- Trapped behind your own wall? Whip out the **pickaxe** (`3`) and tunnel out
  block by block — each swing costs 10 of your 230 move points per turn.
- Rockets explode on **any** solid contact — don't fire from inside your own wall.
- Cannonballs fly above the top of the screen and come back down. Use the walls.
