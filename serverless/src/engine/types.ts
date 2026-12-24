/**
 * Pixel Blaster Online — protocol & session types (see ../../PROTOCOL.md).
 *
 * These types describe the session document stored in DynamoDB and the
 * messages exchanged over the WebSocket. The rules engine in rules.ts is a
 * pure function over these types — no AWS anywhere — which makes every game
 * rule unit-testable.
 */

export const PROTOCOL_VERSION = 1

// ---- rule constants — must match scripts/main.gd / scripts/forts.gd ---------
export const GRID_W = 160
export const GRID_H = 90
export const FLOOR_ROW = 80
export const BUILD_BUDGET = 100
export const UNDO_LIMIT = 25
export const MOVE_BUDGET = 230
export const JET_FUEL = 4.0
export const PICK_COST = 10
export const START_LIVES = 3
export const MOVE_TOLERANCE = 1.0 // px of float slack per turn
export const FUEL_TOLERANCE = 0.05 // seconds of float slack per turn
export const JUMP_LIMIT = 30 // sanity rate limit per turn
export const SESSION_TTL_MS = 2 * 60 * 60 * 1000 // 2 h idle expiry
export const ID_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

export type PlayerNum = 1 | 2
export type Side = 0 | 1
export type Phase = "lobby" | "build" | "battle" | "gameover"

export interface PlayerPublic {
  name: string
  hair: number // index into HAIR_OPTIONS (0..4)
  shirt: number // index into SHIRT_OPTIONS (0..5)
}

export interface Player extends PlayerPublic {
  token: string // secret rejoin token
  conn: string | null // API Gateway connection id of the live socket
  connected: boolean
}

export interface BuildState {
  /** fort cells painted per player, as [x, y] pairs */
  cells: Record<PlayerNum, [number, number][]>
  budget: Record<PlayerNum, number>
  undoUsed: Record<PlayerNum, number>
  /** final soldier position (lifted onto painted blocks) after build_done */
  figPos: Record<PlayerNum, [number, number] | null>
  /** per-player build_done flags: both players build at the same time; the
   *  battle starts when both flags are set */
  done: Record<PlayerNum, boolean>
}

export interface BattleState {
  turn: PlayerNum
  /** true between end_turn and the next player's confirm_turn */
  awaitingConfirm: boolean
  /** server-side mirror of the active player's remaining walking budget (px) */
  movesLeft: number
  /** remaining jetpack fuel this turn (s) */
  fuelLeft: number
  /** shot used this turn? */
  fired: boolean
  /** sanity counter for free jumps */
  jumps: number
  lives: Record<PlayerNum, number>
  /** latest full world snapshot (for turn_offer / rejoin) */
  world: unknown
  /**
   * Highest streamed-update sequence number accepted per player (the update
   * stream — fire/pickaxe/snapshot/explode/sync_world — is numbered by the
   * sending client; stale updates are dropped, never relayed or stored).
   */
  relaySq: Record<PlayerNum, number>
}

export interface Session {
  v: number
  sessionId: string
  players: Record<PlayerNum, Player | null>
  phase: Phase
  round: number
  /** map seed for boulders + barrels (identical on both clients) */
  seed: number
  starter: PlayerNum
  /** side per player: 0 = left half, 1 = right half */
  sides: Record<PlayerNum, Side>
  build: BuildState | null
  battle: BattleState | null
  rematch: Record<PlayerNum, boolean>
  /** set when the round ended (phase gameover) */
  loser: PlayerNum | null
  rev: number // optimistic-locking version
  expireAt: number // DynamoDB TTL epoch ms
}

// ---- client → server messages ----------------------------------------------
export type ClientMessage =
  | { type: "ping"; rid?: number }
  | { type: "create_session"; name: string; hair: number; shirt: number; rid?: number }
  | { type: "join_session"; code: string; name: string; hair: number; shirt: number; rid?: number }
  | { type: "rejoin"; sessionId: string; token: string; rid?: number }
  | { type: "start_game"; rid?: number }
  | { type: "paint"; cells: [number, number][]; rid?: number }
  | { type: "erase"; cells: [number, number][]; rid?: number }
  | { type: "build_done"; figPos: [number, number]; rid?: number }
  | { type: "move"; dist: number; rid?: number }
  | { type: "jet"; dt: number; rid?: number }
  | { type: "jump"; rid?: number }
  | {
      type: "fire"
      sq: number
      w: 0 | 1
      ang: number
      pwr: number
      o: [number, number]
      fc: number
      rid?: number
    }
  | { type: "pickaxe"; sq: number; cell: [number, number] | null; rid?: number }
  | { type: "snapshot"; sq: number; t: number; st: string; figs: unknown[]; rid?: number }
  | {
      type: "event"
      sq: number
      kind: "explode"
      pos: [number, number]
      radius: number
      destroyed: [number, number][]
      victims: unknown[]
      ignited: unknown[]
      rid?: number
    }
  | { type: "sync_world"; sq: number; world: unknown; rid?: number }
  | { type: "end_turn"; world: unknown; rid?: number }
  | { type: "confirm_turn"; rid?: number }
  | { type: "rematch"; rid?: number }
  | { type: "leave"; rid?: number }

// ---- server → client messages ----------------------------------------------
export type Target = "sender" | "peer" | "both"

export interface Effect {
  to: Target
  msg: Record<string, unknown>
}

export interface ErrorCodes {
  code: string
  message: string
}

export const errorCodes = {
  bad_request: "malformed message or invalid values",
  not_in_session: "you are not in a session yet",
  session_not_found: "no session with that code",
  session_full: "that session already has two players",
  game_in_progress: "that session has already started — rejoin with your token instead",
  no_opponent: "waiting for the opponent to (re)connect",
  superseded: "another socket has taken over this player",
  wrong_phase: "not allowed in the current game phase",
  not_your_turn: "it is not your turn",
  already_done: "you already handed your fort in",
  out_of_budget: "build budget exhausted",
  undo_limit: "erase/undo limit reached",
  already_fired: "the shot for this turn is already used",
  out_of_moves: "move budget exhausted",
  out_of_fuel: "jetpack fuel exhausted",
  rate_limited: "too many of these",
} as const satisfies Record<string, string>

export interface EngineInput {
  /** the sending player, or null if the socket has no session binding yet */
  from: PlayerNum | null
  /** the sending connection id (must match the session binding) */
  connId: string | null
  msg: ClientMessage
  /** fresh randomness + clock, injectable for tests */
  rng: () => number
  now: number
}

export interface EngineResult {
  /** new session state to persist (same object identity when rejected) */
  session?: Session
  /** messages to deliver */
  effects: Effect[]
  /** set when the message was rejected — reply error, persist nothing */
  error?: { code: string; message: string }
  /** for create/join: connection-table binding to write */
  binding?: { sessionId: string; player: PlayerNum }
  /** for create_session collisions: retry with a fresh id */
  retryCreate?: boolean
  /**
   * high-frequency relay-only messages (snapshots) persist nothing — this
   * keeps the 15 Hz stream from contending on the session's optimistic lock
   * (which silently dropped rare stateful messages like sync_world) and from
   * wearing the sequence counter that orders them
   */
  noSave?: boolean
}
