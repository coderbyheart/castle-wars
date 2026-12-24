extends Node
## Online multiplayer session manager (autoload singleton — survives scene
## reloads, so a match continues across rounds). Speaks the gaming protocol
## from /PROTOCOL.md through a Net socket and re-emits every server message
## as a signal. main.gd holds the game simulation; this node only manages the
## session, rule-bound actions and the last known server state.

signal socket_connected
signal socket_disconnected
signal session_created(session_id: String)
signal session_joined(session_id: String)
signal resumed(state: Dictionary)
signal player_joined(info: Dictionary)
signal player_left
signal player_back
signal round_started
signal peer_build_done(player: int)
signal build_state(budget: int, undo_used: int)
signal battle_start(forts: Dictionary, figs: Dictionary)
signal turn_end(ended_by: int)
signal turn_offer(player: int, world: Dictionary)
signal turn_start(player: int)
signal peer_fired(msg: Dictionary)
signal peer_pickaxed(msg: Dictionary)
signal peer_snapshot(msg: Dictionary)
signal peer_exploded(msg: Dictionary)
signal peer_world(world: Dictionary)
signal world_requested
signal game_over(loser: int, winner: int)
signal rematch_waiting
signal protocol_error(code: String, message: String)

const SAVE_PATH := "user://online-session.json"

## the socket
var net: Net
var socket_up := false

## session identity
var session_id := ""
var token := ""
var my_player := 0          # 1 or 2; 0 = not in a session
var saved_session := {}      # {sessionId, token, player} for rejoin

## latest server-known game state (kept up to date on every message so a
## reloaded scene can pick up where the server is)
var phase := "lobby"
var round := 0
var seed := 0
var starter := 0
var sides := {1: 0, 2: 1}
var players := {}            # {1: {name, hair, shirt}, 2: {...}}
var build_done_me := false  # both players build at the same time
var build_done_peer := false
var battle_started := false
var forts := {}              # {p1: [[x,y],...], p2: [...]}
var battle_figs := {}        # {p1: [x,y] | null, p2: ...}
var turn_player := 0
var awaiting_confirm := false
var rematch_asked := false
var game_loser := 0
## what we sent with create/join — the session_created reply does not echo it
var my_info := {}
## stream sequence number for our outgoing updates (fire/pickaxe/snapshot/
## explode/sync_world) — strictly increasing per round; the server drops any
## update that arrives out of order
var send_sq := 0
## highest applied sequence number per opponent... per *sender* (relayed
## updates carry the sender's number — stale ones are discarded on arrival)
var peer_sq := {1: 0, 2: 0}


func _ready() -> void:
	net = Net.new()
	net.connected_changed.connect(_on_connected_changed)
	net.message.connect(_on_message)
	_load_saved_session()


func _process(delta: float) -> void:
	net.poll(delta)


# ---------------------------------------------------------------------------
# connection / identity
# ---------------------------------------------------------------------------

func connect_to_server() -> void:
	if socket_up or not net.url.is_empty():
		return
	var u := Net.resolve_url()
	if u.is_empty():
		protocol_error.emit("no_server", "No game server configured for this build.")
		return
	net.url = u
	net.start(u)


func _on_connected_changed(up: bool) -> void:
	socket_up = up
	if up:
		socket_connected.emit()
		# a live session survives a drop — resume it automatically
		if my_player > 0 and not session_id.is_empty():
			send({"type": "rejoin", "sessionId": session_id, "token": token})
	else:
		socket_disconnected.emit()


func _load_saved_session() -> void:
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if f == null:
		return
	var parsed = JSON.parse_string(f.get_as_text())
	if parsed is Dictionary and parsed.has("sessionId") and parsed.has("token"):
		saved_session = parsed


func _save_session_file() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify({
			"sessionId": session_id, "token": token, "player": my_player}))


func clear_saved_session() -> void:
	saved_session = {}
	_reset_session_state()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))


func has_saved_session() -> bool:
	return not saved_session.is_empty()


## True when a round is in progress (used by main.gd on scene (re)load).
func round_active() -> bool:
	return my_player > 0 and (phase == "build" or phase == "battle" or phase == "gameover")


## May I paint right now? Both players build at the same time — this is
## true from round start until I hand my fort in with build_done.
func can_build() -> bool:
	return phase == "build" and my_player > 0 and not build_done_me


## Is it my battle turn, confirmed and running (not awaiting confirmation)?
func my_battle_turn() -> bool:
	return phase == "battle" and battle_started and turn_player == my_player and not awaiting_confirm


## Am I the active player (simulation authority) right now?
func is_my_active_turn() -> bool:
	return can_build() or my_battle_turn()


func opponent_player() -> int:
	return 3 - my_player


## JSON object keys arrive as STRINGS ("1", "2") — normalize them to int keys
## so players.has(1), players[p] etc. work everywhere.
func _int_keyed(d: Dictionary) -> Dictionary:
	var out := {}
	for k in d:
		out[int(k)] = d[k]
	return out


## Side (0 = left half, 1 = right half) of a player this round.
func side_of(p: int) -> int:
	if p == 1 or p == 2:
		return int(sides.get(p, 1 if p == 2 else 0))
	return 0


func player_name(p: int) -> String:
	if players.has(p) and players[p] is Dictionary:
		return str(players[p].get("name", "Player %d" % p))
	return "Player %d" % p


func send(d: Dictionary) -> bool:
	return net.send(d)


func _next_sq() -> int:
	send_sq += 1
	return send_sq


## Relay-gate: state-replacement updates from the active player (snapshot,
## sync_world) carry that player's sequence number. Updates can be delivered
## out of order (each is a separate server invocation) — an update older than
## the newest applied one from the same sender is stale and discarded on
## arrival. Discrete events (fired/pickaxed/exploded) are always applied:
## they are idempotent and must never be lost to an ordering race.
func _relay_is_fresh(m: Dictionary) -> bool:
	var t := str(m.get("type", ""))
	if t != "snapshot" and t != "world":
		return true   # discrete event — apply it
	var from := int(m.get("from", 0))
	if from != 1 and from != 2:
		return true
	var sq := int(m.get("sq", 0))
	if sq <= int(peer_sq.get(from, 0)):
		return false   # stale or duplicate state — discard
	peer_sq[from] = sq
	return true


# ---------------------------------------------------------------------------
# session lifecycle
# ---------------------------------------------------------------------------

func create_session(name: String, hair: int, shirt: int) -> void:
	my_info = {"name": name, "hair": hair, "shirt": shirt}
	send({"type": "create_session", "name": name, "hair": hair, "shirt": shirt})


func join_session(code: String, name: String, hair: int, shirt: int) -> void:
	my_info = {"name": name, "hair": hair, "shirt": shirt}
	send({"type": "join_session", "code": code.to_upper(), "name": name, "hair": hair, "shirt": shirt})


func rejoin_saved() -> void:
	if saved_session.is_empty():
		return
	send({"type": "rejoin", "sessionId": str(saved_session.sessionId), "token": str(saved_session.token)})


func start_game() -> void:
	send({"type": "start_game"})


func leave() -> void:
	send({"type": "leave"})
	_reset_session_state()


func _reset_session_state() -> void:
	phase = "lobby"
	round = 0
	seed = 0
	starter = 0
	players = {}
	build_done_me = false
	build_done_peer = false
	battle_started = false
	forts = {}
	battle_figs = {}
	turn_player = 0
	awaiting_confirm = false
	rematch_asked = false
	game_loser = 0
	session_id = ""
	token = ""
	my_player = 0


# ---------------------------------------------------------------------------
# game actions (validated by the server — see PROTOCOL.md)
# ---------------------------------------------------------------------------

func paint(cells: Array) -> void:
	send({"type": "paint", "cells": cells})


func erase(cells: Array) -> void:
	send({"type": "erase", "cells": cells})


func build_done(fig_pos: Vector2) -> void:
	send({"type": "build_done", "figPos": [fig_pos.x, fig_pos.y]})


func move(dist: float) -> void:
	send({"type": "move", "dist": dist})


func jet(dt: float) -> void:
	send({"type": "jet", "dt": dt})


func jump() -> void:
	send({"type": "jump"})


func fire(weapon: int, angle_deg: float, power: float, origin: Vector2, facing: int) -> void:
	send({"type": "fire", "sq": _next_sq(), "w": weapon, "ang": angle_deg, "pwr": power, "o": [origin.x, origin.y], "fc": facing})


func pickaxe(cell: Vector2i) -> void:
	if cell.x >= 0:
		send({"type": "pickaxe", "sq": _next_sq(), "cell": [cell.x, cell.y]})
	else:
		send({"type": "pickaxe", "sq": _next_sq(), "cell": null})


func snapshot(t_msec: float, st: String, figs: Array) -> void:
	send({"type": "snapshot", "sq": _next_sq(), "t": t_msec, "st": st, "figs": figs})


func event_explode(payload: Dictionary) -> void:
	var msg := {"type": "event", "sq": _next_sq(), "kind": "explode"}
	msg.merge(payload)
	send(msg)


func sync_world(world: Dictionary) -> void:
	send({"type": "sync_world", "sq": _next_sq(), "world": world})


func end_turn(world: Dictionary) -> void:
	send({"type": "end_turn", "world": world})


func confirm_turn() -> void:
	send({"type": "confirm_turn"})


func rematch() -> void:
	rematch_asked = true
	send({"type": "rematch"})


# ---------------------------------------------------------------------------
# incoming messages
# ---------------------------------------------------------------------------

func _on_message(m: Dictionary) -> void:
	var t := str(m.get("type", ""))
	match t:
		"pong":
			pass
		"session_created":
			session_id = str(m.sessionId)
			token = str(m.token)
			my_player = int(m.player)
			phase = "lobby"
			players = {1: my_info}   # our own identity; player 2 arrives via player_joined
			saved_session = {"sessionId": session_id, "token": token, "player": my_player}
			_save_session_file()
			session_created.emit(session_id)
		"session_joined":
			session_id = str(m.sessionId)
			token = str(m.token)
			my_player = int(m.player)
			phase = "lobby"
			players = {1: m.opponent, 2: my_info}
			saved_session = {"sessionId": session_id, "token": token, "player": my_player}
			_save_session_file()
			session_joined.emit(session_id)
		"player_joined":
			players[2] = m.info
			player_joined.emit(m.info)
		"player_left":
			player_left.emit()
		"player_back":
			player_back.emit()
		"round_started":
			phase = "build"
			round = int(m.round)
			seed = int(m.seed)
			starter = int(m.starter)
			sides = _int_keyed(m.sides)
			players = _int_keyed(m.players)
			build_done_me = false
			build_done_peer = false
			battle_started = false
			forts = {}
			battle_figs = {}
			turn_player = 0
			awaiting_confirm = false
			rematch_asked = false
			send_sq = 0       # a fresh round restarts both update streams
			peer_sq = {1: 0, 2: 0}
			round_started.emit()
		"build_done":
			# either player handed their fort in — the battle starts when both
			# have (relayed to both so the still-building player can tell)
			var done_p := int(m.player)
			if done_p == my_player:
				build_done_me = true
			else:
				build_done_peer = true
			peer_build_done.emit(done_p)
		"build_state":
			build_state.emit(int(m.budget), int(m.undoUsed))
		"battle_start":
			phase = "battle"
			battle_started = true
			forts = m.forts
			battle_figs = m.figs
			turn_player = starter
			battle_start.emit(forts, battle_figs)
		"turn_end":
			awaiting_confirm = true
			turn_end.emit(int(m.endedBy))
		"turn_offer":
			awaiting_confirm = true
			turn_player = int(m.player)
			turn_offer.emit(turn_player, m.world)
		"turn_start":
			awaiting_confirm = false
			turn_player = int(m.player)
			turn_start.emit(turn_player)
		"fired":
			if _relay_is_fresh(m):
				peer_fired.emit(m)
		"pickaxed":
			if _relay_is_fresh(m):
				peer_pickaxed.emit(m)
		"snapshot":
			if _relay_is_fresh(m):
				peer_snapshot.emit(m)
		"exploded":
			if _relay_is_fresh(m):
				peer_exploded.emit(m)
		"world":
			if _relay_is_fresh(m):
				peer_world.emit(m.world)
		"world_request":
			world_requested.emit()
		"game_over":
			phase = "gameover"
			game_loser = int(m.loser)
			game_over.emit(int(m.loser), int(m.winner))
		"rematch_waiting":
			rematch_waiting.emit()
		"session_resumed":
			_apply_resumed(m)
		"error":
			protocol_error.emit(str(m.code), str(m.message))


func _apply_resumed(m: Dictionary) -> void:
	session_id = str(m.sessionId)
	my_player = int(m.player)
	phase = str(m.phase)
	round = int(m.round)
	seed = int(m.seed)
	starter = int(m.starter)
	sides = _int_keyed(m.sides)
	players = _int_keyed(m.players)
	battle_started = phase == "battle"
	if m.has("build"):
		var bd: Dictionary = m.build.get("done", {})
		build_done_me = bool(bd.get(str(my_player), bd.get(my_player, false)))
		var peer := opponent_player()
		build_done_peer = bool(bd.get(str(peer), bd.get(peer, false)))
	if m.has("battle"):
		var b: Dictionary = m.battle
		turn_player = int(b.turn)
		awaiting_confirm = bool(b.awaitingConfirm)
		forts = b.get("forts", {})
		battle_figs = b.get("figs", {})
		# continue our update stream from the server's last accepted number —
		# a fresh counter would be considered stale and dropped
		var rsq: Dictionary = b.get("relaySq", {})
		send_sq = int(rsq.get(str(my_player), rsq.get(my_player, 0)))
		if b.has("world") and b.world != null:
			peer_world.emit(b.world)
	saved_session = {"sessionId": session_id, "token": token, "player": my_player}
	_save_session_file()
	game_loser = int(m.get("loser", 0))
	resumed.emit(m)
