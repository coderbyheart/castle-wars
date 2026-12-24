extends Node
## End-to-end test of the online multiplayer integration: runs the real game
## scene headless against the local dev server (serverless/src/dev/server.ts)
## and drives a complete match — lobby, build, battle turns, explosion relay,
## game over and rematch — exactly through main.gd's online code paths.
##
##   godot --headless --path . res://tests/online_e2e.tscn -- --role=host   --server=ws://localhost:8080
##   godot --headless --path . res://tests/online_e2e.tscn -- --role=guest --server=ws://localhost:8080
##
## Run both together via:  serverless/scripts/e2e-local.sh

const MAIN_SCENE := preload("res://scenes/main.tscn")
const CODE_FILE := "/tmp/opencode/pb-e2e-code"

var role := ""
var failures := 0
var started_at := 0
var got_peer_exploded := false
var got_peer_fired := false
var battle_turn_started := false
var round1_sides := {}


func _ready() -> void:
	started_at = Time.get_ticks_msec()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--role="):
			role = arg.substr("--role=".length())
	if role != "host" and role != "guest":
		push_error("e2e: missing --role=host|guest")
		get_tree().quit(1)
		return
	DirAccess.make_dir_recursive_absolute("/tmp/opencode")

	Online.peer_fired.connect(func(_m): got_peer_fired = true)
	Online.peer_exploded.connect(func(_m): got_peer_exploded = true)
	Online.turn_start.connect(func(_p): battle_turn_started = true)
	Online.net.connected_changed.connect(func(up):
		print("e2e[%s]: socket %s" % [role, "UP" if up else "DOWN"]))
	if OS.get_environment("E2E_TRACE") != "":
		Online.peer_fired.connect(func(m):
			print("e2e[%s] << fired sq=%s from=%s" % [role, str(m.get("sq", "?")), str(m.get("from", "?"))]))
		Online.peer_exploded.connect(func(m):
			print("e2e[%s] << exploded sq=%s from=%s" % [role, str(m.get("sq", "?")), str(m.get("from", "?"))]))
		Online.peer_world.connect(func(_w):
			print("e2e[%s] << world relay" % role))
		Online.protocol_error.connect(func(code, msg):
			fail("protocol error %s: %s" % [code, msg]))
	if OS.get_environment("E2E_TRACE") != "":
		Online.net.message.connect(func(m):
			var t := str(m.get("type", "?"))
			if t != "snapshot" and t != "pong" and t != "world":
				print("e2e[%s] << %s   (my_player=%d, ac=%s, tp=%d)" % [
					role, t, Online.my_player, str(Online.awaiting_confirm), Online.turn_player]))

	_run.call_deferred()


func fail(msg: String) -> void:
	push_error("e2e[%s]: FAIL — %s" % [role, msg])
	failures += 1


func check(cond: bool, msg: String) -> void:
	if cond:
		print("e2e[%s]: ok — %s" % [role, msg])
	else:
		fail(msg)


func main() -> Node:
	return get_tree().current_scene


func wait_until(cond: Callable, timeout_ms: int = 20000) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	var iter := 0
	while not cond.call():
		if Time.get_ticks_msec() > deadline:
			return false
		if failures > 0:
			return false
		await get_tree().create_timer(0.05).timeout
		iter += 1
		if OS.get_environment("E2E_TRACE") != "" and iter % 10 == 0:
			print("e2e[%s]: still waiting (iter %d, my_player=%d, phase=%s)" % [role, iter, Online.my_player, Online.phase])
	return true


func my_fig() -> Node:
	return main().figs[Online.my_player - 1]


func opp_fig() -> Node:
	return main().figs[Online.opponent_player() - 1]


func _run() -> void:
	# ---- watchdog -----------------------------------------------------------
	get_tree().create_timer(120.0).timeout.connect(func():
		fail("watchdog timeout — aborting")
		_finish())

	# ---- boot the real game and make it the current scene --------------------
	# (so its own reload_current_scene() calls — used on round changes — work)
	var game := MAIN_SCENE.instantiate()
	get_tree().root.add_child(game)
	get_tree().current_scene = game

	# ---- lobby --------------------------------------------------------------
	main()._set_start_mode(true)
	check(true, "switched to online mode")
	Online.connect_to_server()
	var connect_t := 0.0
	var ol := Online   # captured for the lambdas below (see note in wait_until)
	while not Online.socket_up:
		await get_tree().create_timer(0.1).timeout
		connect_t += 0.1
		if fmod(connect_t, 1.0) < 0.05:
			print("e2e[%s]: connecting… t=%.1f peer_state=%d net_url=%s" % [
				role, connect_t, Online.net._peer.get_ready_state(), Online.net.url])
		if connect_t > 10.0 or failures > 0:
			break
	if not Online.socket_up:
		fail("could not connect to the dev server")
		_finish()
		return
	check(true, "socket connected")

	if role == "host":
		Online.create_session("Ann E2E", 0, 1)
		if not await wait_until(func(): return ol.my_player == 1):
			fail("no session created")
			_finish()
			return
		var f := FileAccess.open(CODE_FILE, FileAccess.WRITE)
		f.store_string(Online.session_id)
		f.close()
		print("e2e[host]: session %s — waiting for guest" % Online.session_id)
		check(true, "session created as player 1")
	else:
		var code := ""
		while code.is_empty():
			await get_tree().create_timer(0.05).timeout
			if FileAccess.file_exists(CODE_FILE):
				var rf := FileAccess.open(CODE_FILE, FileAccess.READ)
				code = rf.get_as_text().strip_edges()
				rf.close()
			if Time.get_ticks_msec() - started_at > 20000:
				fail("guest: no session code appeared")
				_finish()
				return
		Online.join_session(code, "Bob E2E", 1, 3)
		if not await wait_until(func(): return ol.my_player == 2):
			fail("could not join the session")
			_finish()
			return
		check(true, "joined session as player 2")

	if not await wait_until(func(): return ol.players.has(1) and ol.players.has(2)):
		fail("both players never showed up in the lobby")
		_finish()
		return
	check(true, "both players present")

	# either player may press START GAME; the server tolerates a double press
	# from the other one by answering a benign wrong_phase error — the host
	# sends it here so the guest does not race it
	if role == "host":
		Online.start_game()
	if not await wait_until(func(): return ol.phase == "build"):
		fail("round never started")
		_finish()
		return
	round1_sides = {1: Online.side_of(1), 2: Online.side_of(2)}
	var round1_starter := Online.starter
	check(true, "round 1 started (build)")

	# ---- build phase: both players build at the same time ----------------------
	if not await wait_until(func(): return main().online_mode, 10000):
		fail("game did not enter online mode after round start")
		_finish()
		return

	if not await wait_until(func(): return ol.can_build(), 10000):
		fail("building never became possible")
		_finish()
		return
	check(true, "building is possible right away")
	if not await wait_until(func(): return main().state == main().State.BUILD, 10000):
		fail("build phase never became active locally")
		_finish()
		return
	# paint a small wall through the real input path
	var base := Vector2(320.0, 200.0) if main().player_on_left(Online.my_player) else Vector2(960.0, 200.0)
	for i in range(10):
		main().stamp_at(base + Vector2(i * 8.0, 0.0), false)
	main().stamp_at(base + Vector2(40.0, 0.0), true)   # undo one cell
	await get_tree().create_timer(0.6).timeout   # let the batch flush
	check(int(main().budgets[Online.my_player]) == 100 - 9, "build budget tracked (91 after 10 painted, 1 erased)")
	main().finish_build()
	check(true, "build_done sent")

	if not await wait_until(func(): return ol.phase == "battle"):
		fail("battle never started after both builds")
		_finish()
		return
	check(true, "battle started")

	# battle_start already flips phase/turn_player optimistically — but only
	# turn_start sends the baseline sync_world and arms the real turn. Acting
	# before it arrives made `fired` consume sq 1 instead of the baseline.
	if not await wait_until(func(): return battle_turn_started, 20000):
		fail("turn_start never arrived for the first turn")
		_finish()
		return

	# ---- battle: the starter takes the first turn ------------------------------
	var starter := Online.turn_player
	check(starter == Online.starter, "first turn belongs to the starter")
	if not await wait_until(func(): return main().figs != null and main().figs.size() == 2):
		fail("figures missing")
		_finish()
		return

	if Online.my_battle_turn():
		check(true, "I fire the first shot")
		if not await wait_until(func(): return main().state == main().State.COMBAT, 15000):
			fail("my turn never became active")
			_finish()
			return
		var f: Node = my_fig()
		f.weapon = 0
		f.aim = 15.0   # flat enough to always exit at a screen edge → guaranteed blast relay
		f.facing = 1 if not main().player_on_left(Online.my_player) else -1
		main().fire()
		check(not main().projectiles.is_empty(), "projectile is flying")
		# walk a bit through the real path so the move budget is reported
		var walked: float = f.walk(f.facing, 40.0, main().forts)
		if walked > 0.0:
			Online.move(walked)
		# wait for the shot to resolve and the turn to settle
		await wait_until(func(): return main().projectiles.is_empty() and main().state != main().State.FLYING, 15000)
		await get_tree().create_timer(1.2).timeout
		main().end_turn()
		check(true, "end_turn sent with the world")
	else:
		check(true, "spectating the first turn")
		if not await wait_until(func(): return got_peer_fired, 20000):
			fail("never saw the opponent's fire relay")
			_finish()
			return
		check(true, "received the fire relay (projectile spawned)")

	# ---- the second turn: the non-starter confirms and forces the game over --
	var i_started: bool = starter == Online.my_player
	if i_started:
		# I fired turn 1 — the opponent now takes their turn. awaiting_confirm
		# can flash by in milliseconds (turn_end arrives, the opponent may
		# confirm_turn almost instantly and turn_start clears it again), so the
		# acknowledgement wait must watch the STABLE follow-up state: the turn
		# actually passing to the opponent.
		if not await wait_until(func(): return ol.turn_player == Online.opponent_player() and not ol.awaiting_confirm, 20000):
			fail("my end_turn was never acknowledged / opponent's turn never started")
			_finish()
			return
		check(true, "opponent takes the second turn")
		# their lethal blasts end the round — the server broadcasts game over
		if not await wait_until(func(): return ol.phase == "gameover", 30000):
			fail("game never ended after the opponent's blasts")
			_finish()
			return
		check(true, "game over broadcast received (loser=%d)" % Online.game_loser)
	else:
		# I spectated turn 1 — the turn offer is mine: confirm it
		if not await wait_until(func(): return ol.awaiting_confirm, 20000):
			fail("never offered the turn")
			_finish()
			return
		Online.confirm_turn()
		if not await wait_until(func(): return ol.my_battle_turn(), 20000):
			fail("my second turn never started")
			_finish()
			return
		check(true, "second turn is mine")
		if not await wait_until(func(): return main().state == main().State.COMBAT, 15000):
			fail("second turn never became active")
			_finish()
			return
		# a blast right on the opponent — the authoritative game-over path
		var target: Node = opp_fig()
		for i in range(3):
			if Online.game_loser > 0:
				break
			main().explode_at(target.pos + Vector2(0.0, -12.0), 44.0)
			await get_tree().create_timer(0.3).timeout
		if not await wait_until(func(): return ol.phase == "gameover", 20000):
			fail("game never ended after lethal blasts")
			_finish()
			return
		check(true, "game over broadcast received (loser=%d)" % Online.game_loser)
	# (both roles were spectator for exactly one turn — each received the
	# other's blast relays)
	if i_started and Online.game_loser != Online.my_player:
		fail("starter should have lost this scripted match")
		_finish()
		return
	check(main().state == main().State.GAMEOVER, "game-over screen shown locally")

	# both sides received explosion relays while spectating
	check(got_peer_exploded, "explosion relay arrived")

	# ---- rematch -----------------------------------------------------------
	Online.rematch()
	if not await wait_until(func(): return ol.phase == "build" and ol.round == 2, 20000):
		fail("rematch round never started")
		_finish()
		return
	check(true, "round 2 started after both rematches")
	check(Online.side_of(1) == int(round1_sides[2]) and Online.side_of(2) == int(round1_sides[1]),
		"sides swapped on rematch")
	check(Online.starter != round1_starter, "starter alternates on rematch")

	_finish()


func _finish() -> void:
	await get_tree().create_timer(0.5).timeout
	if failures > 0:
		push_error("e2e[%s]: FAILED with %d failure(s)" % [role, failures])
		get_tree().quit(1)
	else:
		print("e2e[%s]: PASSED" % role)
		get_tree().quit(0)
