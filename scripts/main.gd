extends Node2D
## PIXEL BLASTER — a two-player fort-building artillery duel on one screen.
##
## Phase 1 (BUILD): players take turns secretly painting fortifications with
##   100 pixel-units each, restricted to their half of the screen. The
##   opponent's half is curtained off and nothing falls while drawing.
## Phase 2 (COMBAT): the pixels turn into solid matter (unsupported pixels
##   crumble downwards, so build supported structures!). Turn-based duel:
##   straight-flying rockets and gravity-driven cannonballs blow holes into
##   the forts. Any projectile (or its blast) that touches a soldier ends
##   the game — the other player wins.

const OverlayGd := preload("res://scripts/overlay.gd")

enum State { HANDOFF, BUILD, COMBAT, FLYING, GAMEOVER }

# ----------------------------- tuning ---------------------------------------
const BUILD_BUDGET := 100         # pixel-units per player for the build phase
const UNDO_LIMIT := 25            # max pixels each player may erase while building
const START_LIVES := 3            # each player survives 2 hits, dies on the 3rd
const MOVE_BUDGET := 230.0        # px each soldier may walk per turn
const WALK_SPEED := 150.0         # px / s
const AIM_SPEED := 45.0           # degrees / s
const POWER_SPEED := 35.0         # power units / s
const FIRE_HOLD_TIME := 0.7       # seconds Space must be held before firing
const ROCKET_SPEED := 430.0       # px / s, flies dead straight
const CANNON_K := 13.0            # cannonball launch speed = power * K (px/s)
const CANNON_G := 900.0           # cannonball gravity (px/s^2)
const MUZZLE_GRACE := 26.0        # ignore self-collision this close to the muzzle
const TURN_END_DELAY := 0.9       # seconds of calm after a shot resolves
const END_CONFIRM_TIME := 1.0     # lockout before confirming end turn without firing
const SETTLE_INTERVAL := 0.045    # seconds between falling-pixel passes
const PREVIEW_DIST := 320.0       # px of aim preview shown
const BLAST_DUR := 0.4            # explosion visual duration (s)
const DAMAGE_SHOW_DUR := 4.0      # destroyed fort cells blink red this long (s)
const STAR_SPIN_SPEED := 0.012    # radians/s — slow galaxy-like starfield rotation
const BARREL_FUSE := 1.5          # seconds a hit barrel burns before exploding
const BARREL_BLAST_RADIUS := 44.0 # same as a cannonball blast
const BARREL_LAUNCH_SPEED := 300.0
const BARREL_LAUNCH_LIFT := 210.0
const BARREL_GRAVITY := 900.0

# ----------------------------- state ----------------------------------------
var state: State = State.HANDOFF
var pending: State = State.BUILD
var current_player := 1
var budgets := [0, BUILD_BUDGET, BUILD_BUDGET]   # index 1 = player one, 2 = player two
var undos_left := [0, UNDO_LIMIT, UNDO_LIMIT]    # remaining erase/undo pixels per player
var lives := [0, START_LIVES, START_LIVES]       # hits remaining (shown as hearts)
var brush := 1                    # brush size in cells (1/2/3), cost = size^2
var forts: Forts
var sfx: Sfx
var figs: Array = []
var _step_acc := 0.0
var _move_lock := false           # ignore held move keys until released after a turn switch
var _jet_lock := false            # ignore held jetpack key until released after a turn switch
var _fire_hold := 0.0             # how long Space has been held this press
var _fire_lock := false           # ignore held fire key until released after firing/switching turns
var projectiles: Array = []
var burning_barrels: Array = []    # hit barrels flying/burning until they explode
var effects: Array = []            # {"kind": "blast"/"spark"/"damage", ...}
var end_timer := -1.0
var _end_confirm_timer := -1.0    # >=0 while end-turn-without-firing prompt is open
var enter_lock := 0.0
var loser := 0
var last_mouse := Vector2.ZERO
var mouse_has := false
var settle_acc := 0.0
var stars := PackedVector2Array()
var star_angle := 0.0

# ----------------------------- scene nodes -----------------------------------
var overlay_node                 # untyped on purpose: overlay.gd reads `.main`
var fort_shown := [false, false, false]   # per-player drawing visibility (privacy)
var ui_hud: CanvasLayer
var hud_title: Label
var hud_info: Label
var hud_help: Label
var hud_confirm: Label
var ui_overlay: CanvasLayer
var ui_dim: ColorRect
var ui_text: Label


func _ready() -> void:
	randomize()
	forts = Forts.new()
	sfx = Sfx.new()
	add_child(sfx)

	# starfield: a wide rotating disk centred on the sky so it covers the
	# whole screen at any angle
	var star_pivot := Vector2(screen_w() * 0.5, Forts.FLOOR_ROW * Forts.CELL * 0.5)
	for i in range(180):
		var sa := randf() * TAU
		var sr := sqrt(randf()) * 740.0
		stars.append(star_pivot + Vector2(cos(sa), sin(sa)) * sr)

	# on-top overlay renderer (z_index keeps it above the soldiers)
	overlay_node = OverlayGd.new()
	overlay_node.main = self
	overlay_node.z_index = 100
	add_child(overlay_node)

	build_ui()

	spawn_figures()      # the soldiers exist from the start: each player
	# builds their fort around their own soldier at the centre of their half
	current_player = 1
	enter_handoff(
		"PIXEL BLASTER\n\n" +
		"PLAYER 1 — grab the mouse and paint your fort.\n" +
		"PLAYER 2 — look away from the screen now!\n\n" +
		"Each player has 100 pixel-units.\n" +
		"Your soldier stands at the centre of your half —\n" +
		"build the fort around it (blocks painted on it lift it up).\n\n" +
		"F11 / Alt+Enter toggles fullscreen.\n\n" +
		"[ENTER] start building", State.BUILD)
	queue_redraw()


func _process(dt: float) -> void:
	enter_lock = maxf(0.0, enter_lock - dt)
	star_angle = fmod(star_angle + STAR_SPIN_SPEED * dt, TAU)
	overlay_node.queue_redraw()
	queue_redraw()
	update_hud()


func _physics_process(dt: float) -> void:
	for e in effects:
		e["t"] = float(e["t"]) + dt
		if e["kind"] == "spark":
			e["vel"] = e["vel"] + Vector2(0.0, 700.0) * dt
			e["pos"] = e["pos"] + e["vel"] * dt
	effects = effects.filter(func(e): return float(e["t"]) < float(e["dur"]))

	# pixel gravity only exists after the drawings have "turned solid"
	if state == State.COMBAT or state == State.FLYING or state == State.GAMEOVER:
		settle_acc += dt
		if settle_acc >= SETTLE_INTERVAL:
			settle_acc = 0.0
			if forts.settle(figs):
				sfx.play("debris", -10.0, randf_range(0.85, 1.1), 170)

	if state == State.COMBAT or state == State.FLYING:
		update_burning_barrels(dt)

	for f in figs:
		f.jet_active = false
		f.gravitate(dt, forts)
		if f.just_jumped:
			f.just_jumped = false
			sfx.play("jump", -4.0, randf_range(0.95, 1.05))
			for i in range(4):
				var a := randf() * TAU
				effects.append({"kind": "spark", "pos": f.pos + Vector2((randf() - 0.5) * 12.0, -3.0 + (randf() - 0.5) * 3.0), "vel": Vector2(cos(a), sin(a) * -0.5) * 70.0, "t": 0.0, "dur": 0.35})
		if f.just_landed:
			f.just_landed = false
			sfx.play("land", -3.0, randf_range(0.95, 1.05))
			for i in range(6):
				var a := randf() * 0.7 - 0.35
				effects.append({"kind": "spark", "pos": f.pos + Vector2((randf() - 0.5) * 14.0, -2.0), "vel": Vector2(signf(randf() - 0.5) * (50.0 + randf() * 60.0), -absf(sin(a)) * 60.0), "t": 0.0, "dur": 0.3})

	match state:
		State.BUILD:
			build_stroke()
		State.COMBAT:
			combat_input(dt)
		State.FLYING:
			update_projectiles(dt)
			if projectiles.is_empty() and end_timer >= 0.0:
				end_timer -= dt
				if end_timer <= 0.0:
					end_timer = -1.0
					if figs[current_player - 1].moves_left <= 0.0:
						start_turn(3 - current_player)
					else:
						state = State.COMBAT
		_:
			pass


# ---------------------------------------------------------------------------
# static background (drawn beneath everything)
# ---------------------------------------------------------------------------
func _draw() -> void:
	var w := screen_w()
	var h := screen_h()
	var floor_y := Forts.FLOOR_ROW * Forts.CELL
	draw_rect(Rect2(0.0, 0.0, w, h), Color(0.07, 0.08, 0.14))          # night sky
	var star_pivot := Vector2(w * 0.5, floor_y * 0.5)
	var sc := cos(star_angle)
	var ss := sin(star_angle)
	for s in stars:
		var d := s - star_pivot
		var sp := star_pivot + Vector2(d.x * sc - d.y * ss, d.x * ss + d.y * sc)
		if sp.x >= 0.0 and sp.x < w and sp.y >= 0.0 and sp.y < floor_y:
			draw_rect(Rect2(sp.x, sp.y, 2.0, 2.0), Color(1.0, 1.0, 1.0, 0.45))
	# destructible ground: remaining ground cells are earth/grass, destroyed
	# ones stay empty so the dark background shows through as a hole
	for y in range(Forts.FLOOR_ROW, Forts.GH):
		for x in range(Forts.GW):
			var gi := y * Forts.GW + x
			if forts.sol[gi] != 1 or forts.own[gi] != 0 or forts.rock[gi] == 1 or forts.barrel_id[gi] > 0:
				continue
			draw_rect(Rect2(x * Forts.CELL, y * Forts.CELL, Forts.CELL, Forts.CELL), Color(0.33, 0.24, 0.17))
			if y == Forts.FLOOR_ROW:
				draw_rect(Rect2(x * Forts.CELL, y * Forts.CELL, Forts.CELL, 3.0), Color(0.36, 0.55, 0.25))
	# indestructible neutral rocks: always visible map terrain
	for y in range(Forts.GH):
		for x in range(Forts.GW):
			var ri := y * Forts.GW + x
			if forts.rock[ri] != 1:
				continue
			var shade := 0.40 + 0.05 * float((x * 13 + y * 7) % 3)
			draw_rect(Rect2(x * Forts.CELL, y * Forts.CELL, Forts.CELL, Forts.CELL), Color(shade + 0.02, shade + 0.03, shade + 0.07))
	# oil barrels: neutral red striped cells (dynamic, can fall into holes)
	for y in range(Forts.GH):
		for x in range(Forts.GW):
			var bi := y * Forts.GW + x
			if forts.barrel_id[bi] == 0:
				continue
			draw_rect(Rect2(x * Forts.CELL, y * Forts.CELL, Forts.CELL, Forts.CELL), Color(0.68, 0.25, 0.12))
			draw_rect(Rect2(x * Forts.CELL, y * Forts.CELL + 3.0, Forts.CELL, 2.0), Color(0.20, 0.13, 0.10))
			draw_rect(Rect2(x * Forts.CELL, y * Forts.CELL, 1.0, Forts.CELL), Color(1.0, 0.55, 0.25, 0.55))
	# the painted fortifications: one chunky rect per grid cell; cells of
	# hidden players are skipped, which is how the build-phase privacy works
	for y in range(Forts.GH):
		for x in range(Forts.GW):
			var o: int = forts.own[y * Forts.GW + x]
			if o == 0 or not fort_shown[o]:
				continue
			draw_rect(Rect2(x * Forts.CELL, y * Forts.CELL, Forts.CELL, Forts.CELL), Forts.color_for(o))


# ---------------------------------------------------------------------------
# UI construction
# ---------------------------------------------------------------------------
func build_ui() -> void:
	ui_hud = CanvasLayer.new()
	ui_hud.layer = 10
	add_child(ui_hud)
	hud_title = make_label(ui_hud, 12.0, 8.0, 26)
	hud_info = make_label(ui_hud, 12.0, 44.0, 18)
	hud_help = make_label(ui_hud, 12.0, 688.0, 16)
	hud_confirm = make_label(ui_hud, 0.0, 648.0, 18)
	hud_confirm.custom_minimum_size = Vector2(screen_w(), 24.0)
	hud_confirm.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud_confirm.add_theme_color_override("font_color", Color(1.0, 0.78, 0.30))

	ui_overlay = CanvasLayer.new()
	ui_overlay.layer = 20
	ui_overlay.visible = false
	add_child(ui_overlay)
	ui_dim = ColorRect.new()
	ui_dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_dim.size = Vector2(screen_w(), screen_h())
	ui_dim.color = Color(0.02, 0.02, 0.05, 0.92)
	ui_overlay.add_child(ui_dim)
	ui_text = make_label(ui_overlay, 140.0, 220.0, 30)
	ui_text.custom_minimum_size = Vector2(1000.0, 300.0)
	ui_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	ui_text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	ui_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART


func make_label(parent: Node, x: float, y: float, px: int) -> Label:
	var l := Label.new()
	l.position = Vector2(x, y)
	l.add_theme_font_size_override("font_size", px)
	parent.add_child(l)
	return l


func update_hud() -> void:
	hud_confirm.text = ""
	match state:
		State.BUILD:
			hud_title.text = "BUILDING — PLAYER %d" % current_player
			hud_title.add_theme_color_override("font_color", Forts.color_for(current_player))
			hud_info.text = "pixels left: %d    undo left: %d    brush: %dx%d (1 unit per pixel)" % [budgets[current_player], undos_left[current_player], brush, brush]
			hud_help.text = "left mouse: paint    right mouse: erase (max %d)    keys 1/2/3: brush size    ENTER: done" % UNDO_LIMIT
		State.COMBAT:
			var f: Figure = figs[current_player - 1]
			hud_title.text = "BATTLE — PLAYER %d" % current_player
			hud_title.add_theme_color_override("font_color", Forts.color_for(current_player))
			var wname := "ROCKET (straight)"
			if f.weapon == 1:
				wname = "CANNON (arc)"
			elif f.weapon == 2:
				wname = "PICKAXE (10 moves/swing)"
			elif f.weapon == 3:
				wname = "TOY GUN (silly noise, ends turn)"
			hud_info.text = "angle %d    power %d    weapon: %s    moves left: %d" % [int(f.aim), int(f.power), wname, int(f.moves_left)]
			hud_help.text = "A/D move    W/S aim    Q/E power    1 rocket    2 cannon    3 pickaxe    4 toy gun    SHIFT jump    J jetpack    hold SPACE fire/use    ENTER end turn"
			if _end_confirm_timer >= 0.0:
				if _end_confirm_timer > 0.0:
					hud_confirm.text = "END TURN WITHOUT FIRING?    wait %.1f s    (ENTER)" % _end_confirm_timer
				else:
					hud_confirm.text = "END TURN WITHOUT FIRING?    press ENTER again to confirm"
		State.FLYING:
			hud_title.text = "INCOMING..." if not projectiles.is_empty() else "TURN OVER..."
			hud_info.text = ""
			hud_help.text = ""
		State.HANDOFF:
			hud_title.text = ""
			hud_info.text = ""
			hud_help.text = ""
		State.GAMEOVER:
			hud_title.text = "GAME OVER"
			hud_info.text = ""
			hud_help.text = ""


# ---------------------------------------------------------------------------
# phase transitions
# ---------------------------------------------------------------------------
func enter_handoff(text: String, next: State) -> void:
	state = State.HANDOFF
	pending = next
	enter_lock = 0.35
	ui_overlay.visible = true
	ui_dim.color = Color(0.02, 0.02, 0.05, 0.92)
	ui_text.text = text
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	for f in figs:
		f.visible = false   # no soldier leaks during handoffs
	if next == State.COMBAT:
		sfx.play("battle", -5.0)
	else:
		sfx.play("handoff", -5.0)


func leave_handoff() -> void:
	ui_overlay.visible = false
	enter_lock = 0.35
	match pending:
		State.BUILD:
			start_build()
		State.COMBAT:
			start_battle()
		_:
			pass


func fort_visible(p: int, v: bool) -> void:
	fort_shown[p] = v


func start_build() -> void:
	state = State.BUILD
	fort_visible(current_player, true)
	fort_visible(3 - current_player, false)   # the opponent sees NOTHING
	figs[current_player - 1].visible = true  # your own soldier, in your half
	figs[2 - current_player].visible = false  # the enemy soldier stays hidden
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
	mouse_has = false


func finish_build() -> void:
	fort_visible(current_player, false)       # hide the drawing before the handoff
	enter_lock = 0.35
	if current_player == 1:
		current_player = 2
		enter_handoff("FORTS DRAWN\n\nPLAYER 2 — your turn at the mouse.\nPLAYER 1 — your fort is hidden while Player 2 builds.\n\n[ENTER] continue", State.BUILD)
	else:
		enter_handoff("FORTS COMPLETE\n\nThe drawings have become rigid solid matter.\nAnything unattached falls; anything off balance topples!\n\nBATTLE — PLAYER 1 fires first.\n\n[ENTER] to battle", State.COMBAT)


func start_battle() -> void:
	fort_visible(1, true)
	fort_visible(2, true)
	for f in figs:
		f.visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	start_turn(1)


func start_turn(p: int) -> void:
	current_player = p
	for f in figs:
		f.active = (f.player == p)
		f.jet_active = false
	figs[p - 1].moves_left = MOVE_BUDGET
	figs[p - 1].has_fired = false
	figs[p - 1].jet_fuel = Figure.JETPACK_FUEL_TIME
	_move_lock = true   # a key held during the previous player's move must be released first
	_jet_lock = true    # same for the jetpack key: cancel any carry-over thrust
	_fire_hold = 0.0
	_fire_lock = true   # same for the fire key: don't fire from a stale held Space
	_end_confirm_timer = -1.0
	sfx.stop_loop("flight")
	sfx.stop_loop("jetpack")
	end_timer = -1.0
	state = State.COMBAT
	sfx.play("handoff", -9.0, 1.18)   # new turn ping


func game_over(p_loser: int) -> void:
	loser = p_loser
	state = State.GAMEOVER
	projectiles.clear()
	sfx.stop_loop("flight")
	sfx.stop_loop("jetpack")
	for f in figs:
		f.jet_active = false
	end_timer = -1.0
	ui_dim.color = Color(0.02, 0.02, 0.05, 0.72)
	ui_text.text = "PLAYER %d IS HIT — PLAYER %d WINS!\n\n[ENTER] play again" % [p_loser, 3 - p_loser]
	ui_overlay.visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	sfx.play("win", -3.0)


# ---------------------------------------------------------------------------
# soldiers (spawned once, hidden during the other player's build turn)
# ---------------------------------------------------------------------------
func spawn_figures() -> void:
	for p in [1, 2]:
		var f := Figure.new()
		f.player = p
		f.facing = 1 if p == 1 else -1
		# dead centre of each player's half, standing on the ground
		f.pos = Vector2(screen_w() * (0.25 if p == 1 else 0.75), Forts.FLOOR_ROW * Forts.CELL)
		f.visible = false
		add_child(f)
		figs.append(f)


## Lift a soldier only when a block is placed directly on its feet cell — so
## it stands on top of that block. Cells painted above the soldier (roofs)
## are left alone. Repeats for stacks created by a single brush stamp.
func lift_fig_onto_forts(f: Figure) -> void:
	var changed := true
	while changed:
		changed = false
		var foot_row := int((f.pos.y - 0.001) / Forts.CELL)
		if foot_row < 0 or foot_row >= Forts.FLOOR_ROW:
			break
		var left := f.pos.x - Figure.BODY_HALF_W
		var right := f.pos.x + Figure.BODY_HALF_W
		var x0 := maxi(0, int(left / Forts.CELL))
		var x1 := mini(Forts.GW - 1, int((right - 0.001) / Forts.CELL))
		for x in range(x0, x1 + 1):
			var cell_left := float(x * Forts.CELL)
			var cell_right := float((x + 1) * Forts.CELL)
			if cell_right <= left or cell_left >= right:
				continue
			if forts.is_cell_solid(x, foot_row):
				f.pos.y = float(foot_row) * Forts.CELL
				f.position = f.pos
				changed = true
				break


# ---------------------------------------------------------------------------
# build phase input
# ---------------------------------------------------------------------------
func build_stroke() -> void:
	var m := get_viewport().get_mouse_position()
	var painting := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var erasing := (not painting) and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	if painting or erasing:
		if not mouse_has:
			mouse_has = true
			last_mouse = m
			stamp_at(m, erasing)
		else:
			var steps := maxi(1, int(last_mouse.distance_to(m) / 4.0))
			for i in range(1, steps + 1):
				stamp_at(last_mouse.lerp(m, float(i) / float(steps)), erasing)
			last_mouse = m
	else:
		mouse_has = false


func stamp_at(pt: Vector2, erase_mode: bool) -> void:
	var half_w := Forts.GW / 2
	var base := Vector2i(int(pt.x / Forts.CELL), int(pt.y / Forts.CELL))
	var h := brush / 2
	for ox in range(brush):
		for oy in range(brush):
			var x := base.x + ox - h
			var y := base.y + oy - h
			var ok := false
			if current_player == 1:
				ok = x >= 0 and x < half_w
			else:
				ok = x >= half_w and x < Forts.GW
			if not ok:
				continue
			if erase_mode:
				if undos_left[current_player] <= 0:
					continue
				var refund: int = forts.erase(x, y, current_player)
				if refund > 0:
					undos_left[current_player] -= 1
					budgets[current_player] += refund
					sfx.play("erase", -6.0, randf_range(0.95, 1.08), 45)
			elif budgets[current_player] >= 1 and forts.paint(x, y, current_player, 1):
				budgets[current_player] -= 1
				sfx.play("paint", -6.0, randf_range(0.95, 1.08), 45)
				lift_fig_onto_forts(figs[current_player - 1])


# ---------------------------------------------------------------------------
# combat phase input
# ---------------------------------------------------------------------------
func combat_input(dt: float) -> void:
	var f: Figure = figs[current_player - 1]
	if _end_confirm_timer >= 0.0:
		_end_confirm_timer = maxf(0.0, _end_confirm_timer - dt)
	var left_down := Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT)
	var right_down := Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT)
	if _move_lock:
		if not left_down and not right_down:
			_move_lock = false
		left_down = false
		right_down = false
	var dir := 0.0
	if left_down:
		dir -= 1.0
	if right_down:
		dir += 1.0
	if dir != 0.0:
		if f.turn(dir):
			pass   # turning in place is free: no movement this frame
		elif f.moves_left > 0.0:
			var moved := f.walk(dir, minf(WALK_SPEED * dt, f.moves_left), forts)
			f.moves_left = maxf(0.0, f.moves_left - moved)
			_step_acc += moved
			if _step_acc >= 22.0:
				_step_acc = 0.0
				sfx.play("step", -9.0, randf_range(0.85, 1.15), 90)
			if f.moves_left <= 0.0 and f.has_fired:
				end_turn()
				return
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		f.aim = minf(85.0, f.aim + AIM_SPEED * dt)
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		f.aim = maxf(-85.0, f.aim - AIM_SPEED * dt)
	if Input.is_key_pressed(KEY_Q):
		f.power = minf(100.0, f.power + POWER_SPEED * dt)
	if Input.is_key_pressed(KEY_E):
		f.power = maxf(10.0, f.power - POWER_SPEED * dt)
	var jet_down := Input.is_key_pressed(KEY_J)
	if _jet_lock:
		if not jet_down:
			_jet_lock = false
		jet_down = false
	f.use_jetpack(jet_down, dt)
	if f.jet_active:
		sfx.start_loop("jetpack", "jetpack", -14.0, 1.0)
	else:
		sfx.stop_loop("jetpack")
	# Space must be held down for FIRE_HOLD_TIME before weapons trigger;
	# the pickaxe swings instantly on key press instead.
	var space_down := Input.is_key_pressed(KEY_SPACE)
	if f.weapon == 2:
		_fire_hold = 0.0
		if not space_down:
			_fire_lock = false
	else:
		if _fire_lock:
			if not space_down:
				_fire_lock = false
			space_down = false
		if space_down:
			_fire_hold += dt
			if _fire_hold >= FIRE_HOLD_TIME:
				_fire_hold = 0.0
				_fire_lock = true
				fire()
		else:
			_fire_hold = 0.0


func end_turn() -> void:
	if state != State.COMBAT and state != State.FLYING:
		return
	start_turn(3 - current_player)


func fire() -> void:
	if state != State.COMBAT:
		return
	_end_confirm_timer = -1.0   # firing cancels any pending end-turn prompt
	var f: Figure = figs[current_player - 1]
	if f.weapon == 2:
		swing_pickaxe(f)   # the pickaxe is a tool, not a weapon: usable after firing
		return
	if f.has_fired:
		sfx.play("deny", -8.0)
		return
	if f.weapon == 3:
		fire_toy_gun(f)
		return
	f.has_fired = true
	var dir := f.aim_dir()
	var speed := ROCKET_SPEED
	if f.weapon == 1:
		speed = f.power * CANNON_K
	var p0 := f.muzzle() + dir * 8.0
	projectiles.append(Projectile.new(f.weapon, p0, dir * speed, current_player))
	state = State.FLYING
	f.jet_active = false
	sfx.stop_loop("jetpack")
	if f.weapon == 0:
		sfx.play("fire_rocket", -3.0, randf_range(0.95, 1.05))
		sfx.start_loop("flight", "rocket_fly", -12.0, 1.0)
	else:
		sfx.play("fire_cannon", -2.0, 0.85 + 0.25 * (f.power / 100.0))
		sfx.start_loop("flight", "cannon_fall", -12.0, 1.0)
	# small muzzle sparks
	for i in range(4):
		var a := randf() * TAU
		var sp := 40.0 + randf() * 90.0
		effects.append({"kind": "spark", "pos": p0, "vel": Vector2(cos(a), sin(a)) * sp, "t": 0.0, "dur": 0.3 + randf() * 0.2})


func fire_toy_gun(f: Figure) -> void:
	## Harmless toy gun: makes a silly noise, deals no damage, counts as the
	## turn's shot. The turn ends once the soldier has no moves left, or on Enter.
	f.has_fired = true
	var p0 := f.muzzle()
	sfx.play("toy_gun", -3.0, randf_range(0.95, 1.05))
	for i in range(3):
		var a := randf() * TAU
		var sp := 20.0 + randf() * 45.0
		effects.append({"kind": "spark", "pos": p0, "vel": Vector2(cos(a), sin(a)) * sp, "t": 0.0, "dur": 0.25 + randf() * 0.15})
	if f.moves_left <= 0.0:
		end_turn()


func swing_pickaxe(f: Figure) -> void:
	## Pickaxe: an aimed melee dig. Destroys exactly ONE fortification cell
	## per use and costs 10 move-budget. It does not end the turn.
	var cell := f.pick_cell(forts)
	var center := Vector2(f.pos.x, f.pos.y - 12.0)
	var ang := f.aim_dir().angle()
	if cell.x < 0:
		# whiff: nothing within the pick's reach and cone — free swing animation
		sfx.play("swing", -5.0, randf_range(0.9, 1.1))
		effects.append({"kind": "swing", "pos": center, "ang": ang, "t": 0.0, "dur": 0.18})
		return
	if f.moves_left < Figure.PICK_COST:
		sfx.play("deny", -8.0)
		return   # not enough move-budget left this turn
	forts.clear_cell(cell.x, cell.y)
	f.moves_left = maxf(0.0, f.moves_left - Figure.PICK_COST)
	sfx.play("swing", -5.0, randf_range(0.9, 1.1))
	sfx.play("dig", -3.0, randf_range(0.92, 1.08))
	effects.append({"kind": "swing", "pos": center, "ang": ang, "t": 0.0, "dur": 0.18})
	var cc := Vector2((cell.x + 0.5) * Forts.CELL, (cell.y + 0.5) * Forts.CELL)
	for i in range(7):
		var a := randf() * TAU
		var sp := 40.0 + randf() * 90.0
		effects.append({"kind": "spark", "pos": cc, "vel": Vector2(cos(a), sin(a)) * sp, "t": 0.0, "dur": 0.3 + randf() * 0.2})
	if f.moves_left <= 0.0 and f.has_fired:
		end_turn()


# ---------------------------------------------------------------------------
# projectiles
# ---------------------------------------------------------------------------
func update_projectiles(dt: float) -> void:
	var any_resolved := false
	for pr in projectiles:
		if pr.dead:
			continue
		pr.life += dt
		if pr.kind == 1:
			pr.vel.y += CANNON_G * dt
		var path: float = pr.vel.length() * dt
		var steps := maxi(1, int(ceil(path / 2.0)))
		var svec: Vector2 = pr.vel * (dt / float(steps))
		for i in range(steps):
			pr.pos += svec
			# direct hit on a soldier?
			var hit := false
			for f in figs:
				if f.hit_test(pr.pos):
					if f.player == pr.shooter and pr.pos.distance_to(pr.start) < MUZZLE_GRACE:
						continue
					hit = true
					break
			if hit:
				explode_at(pr.pos, pr.blast_radius())
				pr.dead = true
				if loser != 0:
					projectiles.clear()
					return
				break
			# impact on fort pixels, oil barrels or the ground?
			if forts.is_solid_at(pr.pos.x, pr.pos.y):
				explode_at(pr.pos, pr.blast_radius())
				pr.dead = true
				if loser != 0:
					projectiles.clear()
					return
				break
			# screen edges detonate the projectile
			if pr.pos.x < 0.0 or pr.pos.x > screen_w():
				explode_at(Vector2(clampf(pr.pos.x, 0.0, screen_w()), pr.pos.y), pr.blast_radius())
				pr.dead = true
				if loser != 0:
					projectiles.clear()
					return
				break
			if pr.pos.y > screen_h() + 300.0 or (pr.kind == 0 and pr.life > 8.0):
				pr.dead = true
				break
		if pr.dead:
			any_resolved = true
	projectiles = projectiles.filter(func(p): return not p.dead)
	# flying sound: rocket keeps a constant pitch; the cannonball's whistle
	# rises as it picks up downward speed
	if projectiles.is_empty():
		sfx.stop_loop("flight")
	else:
		var live: Projectile = projectiles[0]
		if live.kind == 0:
			sfx.set_loop_pitch("flight", 1.0)
		else:
			sfx.set_loop_pitch("flight", 1.0 + clampf(maxf(0.0, live.vel.y) / 500.0, 0.0, 1.4))
	if any_resolved and projectiles.is_empty() and loser == 0:
		end_timer = TURN_END_DELAY


func explode_at(center: Vector2, radius: float) -> void:
	# blast lethality: touching a soldier means the game is over. Fortification
	# pixels between the blast and the soldier absorb 50% of the blast each,
	# so this must be checked against the walls before they are destroyed.
	var victims := []
	for f in figs:
		var reach := forts.attenuated_radius(center, f.center(), radius)
		if f.center().distance_to(center) <= reach + 8.0:
			victims.append(f)
	var damaged := forts.explode_screen_cells(center, radius)
	if not damaged.is_empty():
		effects.append({"kind": "damage", "cells": damaged, "t": 0.0, "dur": DAMAGE_SHOW_DUR})
	if radius >= 38.0:
		sfx.play("explosion", 0.0, randf_range(0.80, 0.90))     # cannon blast: deeper
	else:
		sfx.play("explosion", -2.0, randf_range(1.05, 1.20))    # rocket blast: snappier
	effects.append({"kind": "blast", "pos": center, "r": radius, "t": 0.0, "dur": BLAST_DUR})
	for i in range(10):
		var a := randf() * TAU
		var sp := 60.0 + randf() * 160.0
		effects.append({"kind": "spark", "pos": center + Vector2(randf() - 0.5, randf() - 0.5) * 6.0, "vel": Vector2(cos(a), sin(a)) * sp, "t": 0.0, "dur": 0.5 + randf() * 0.3})
	# chain reaction: the blast ignites every barrel within its radius
	for bid in forts.barrel_ids_in_radius(center, radius):
		var bc := forts.barrel_center(bid)
		var push := bc - center
		if push.length() < 0.01:
			push = Vector2(randf_range(-1.0, 1.0), -1.0)
		ignite_barrel(bid, push)
	if not victims.is_empty():
		var dead_loser := 0
		var dead_dist := 1.0e12
		for f in victims:
			var p: int = f.player
			lives[p] = maxi(0, lives[p] - 1)
			f.hurt_timer = 0.6
			sfx.play("hurt", -3.0, randf_range(0.95, 1.05))
			if lives[p] <= 0:
				var d: float = f.center().distance_to(center)
				if dead_loser == 0 or d < dead_dist:
					dead_loser = p
					dead_dist = d
		if dead_loser != 0:
			game_over(dead_loser)


# ---------------------------------------------------------------------------
# oil barrels
# ---------------------------------------------------------------------------
func ignite_barrel(id: int, push: Vector2) -> void:
	var cells := forts.barrel_cells_of(id)
	if cells.is_empty():
		return
	var center := Vector2.ZERO
	for c in cells:
		center += Vector2((c.x + 0.5) * Forts.CELL, (c.y + 0.5) * Forts.CELL)
	center /= float(cells.size())
	forts.remove_barrel(id)
	var dir := push.normalized() if push.length() > 0.001 else Vector2(0.0, -1.0)
	var vel := dir * BARREL_LAUNCH_SPEED + Vector2(0.0, -BARREL_LAUNCH_LIFT)
	burning_barrels.append({
		"pos": center,
		"vel": vel,
		"angle": randf() * TAU,
		"spin": randf_range(-7.0, 7.0),
		"timer": BARREL_FUSE,
		"fire_acc": 0.0,
	})
	sfx.play("fire_rocket", -8.0, 1.35)
	for i in range(6):
		var a := randf() * TAU
		var sp := 50.0 + randf() * 110.0
		effects.append({"kind": "spark", "pos": center, "vel": Vector2(cos(a), sin(a)) * sp, "t": 0.0, "dur": 0.35 + randf() * 0.25})


func _burning_barrel_hits_x(nx: float, y: float, vx: float) -> bool:
	var edge := nx + (6.0 if vx > 0.0 else -6.0)
	for oy in [-8.0, 0.0, 8.0]:
		if forts.is_solid_at(edge, y + oy):
			return true
	return false


func _burning_barrel_hits_y(x: float, ny: float, vy: float) -> bool:
	var edge := ny + (10.0 if vy > 0.0 else -10.0)
	for ox in [-6.0, 0.0, 6.0]:
		if forts.is_solid_at(x + ox, edge):
			return true
	return false


func update_burning_barrels(dt: float) -> void:
	if burning_barrels.is_empty():
		return
	var explosions: Array[Vector2] = []
	for b in burning_barrels:
		if b.get("dead", false):
			continue
		var pos: Vector2 = b["pos"]
		var vel: Vector2 = b["vel"]
		var timer := float(b["timer"]) - dt
		b["timer"] = timer
		vel.y += BARREL_GRAVITY * dt
		var steps := maxi(1, int(ceil(vel.length() * dt / 4.0)))
		var sdt := dt / float(steps)
		for _s in range(steps):
			if vel.x != 0.0:
				var nx := pos.x + vel.x * sdt
				if nx < 8.0 or nx > screen_w() - 8.0 or _burning_barrel_hits_x(nx, pos.y, vel.x):
					vel.x = -vel.x * 0.45
					if absf(vel.x) < 20.0:
						vel.x = 0.0
				else:
					pos.x = nx
			if vel.y != 0.0:
				var ny := pos.y + vel.y * sdt
				if _burning_barrel_hits_y(pos.x, ny, vel.y) or ny > screen_h() - 10.0:
					if vel.y > 0.0:
						vel.y = 0.0
						vel.x *= 0.7
						if absf(vel.x) < 20.0:
							vel.x = 0.0
					else:
						vel.y = -vel.y * 0.35
				else:
					pos.y = ny
		b["pos"] = pos
		b["vel"] = vel
		if vel.length_squared() > 1.0:
			b["angle"] = float(b["angle"]) + float(b["spin"]) * dt
		else:
			b["spin"] = 0.0   # resting barrel stops rotating
		# burning embers
		b["fire_acc"] = float(b["fire_acc"]) + dt
		while float(b["fire_acc"]) >= 0.045:
			b["fire_acc"] = float(b["fire_acc"]) - 0.045
			var fp := pos + Vector2(randf_range(-5.0, 5.0), randf_range(-11.0, 2.0))
			effects.append({"kind": "spark", "pos": fp, "vel": Vector2(randf_range(-25.0, 25.0), randf_range(-90.0, -35.0)), "t": 0.0, "dur": 0.3 + randf() * 0.25})
		if timer <= 0.0:
			b["dead"] = true
			explosions.append(pos)
	burning_barrels = burning_barrels.filter(func(b): return not b.get("dead", false))
	for ep in explosions:
		if loser != 0:
			break
		explode_at(ep, BARREL_BLAST_RADIUS)


# ---------------------------------------------------------------------------
# keyboard events (discrete actions)
# ---------------------------------------------------------------------------
func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	if k.keycode == KEY_ESCAPE:
		get_tree().quit()
		return
	# scale the view to the full screen (and back) at any time, in any phase
	if k.keycode == KEY_F11 or (k.keycode == KEY_ENTER and k.alt_pressed):
		_toggle_fullscreen()
		return
	match state:
		State.HANDOFF:
			if is_enter(k) and enter_lock <= 0.0:
				leave_handoff()
		State.BUILD:
			if is_enter(k) and enter_lock <= 0.0:
				finish_build()
			elif k.keycode == KEY_1:
				brush = 1
				sfx.play("brush", -10.0)
			elif k.keycode == KEY_2:
				brush = 2
				sfx.play("brush", -10.0)
			elif k.keycode == KEY_3:
				brush = 3
				sfx.play("brush", -10.0)
		State.COMBAT:
			if is_enter(k):
				if figs[current_player - 1].has_fired:
					end_turn()
				elif _end_confirm_timer < 0.0:
					_end_confirm_timer = END_CONFIRM_TIME
				elif _end_confirm_timer <= 0.0:
					_end_confirm_timer = -1.0
					end_turn()
				else:
					sfx.play("deny", -10.0)   # still locked out for a moment
			elif k.keycode == KEY_SPACE and figs[current_player - 1].weapon == 2:
				fire()   # pickaxe swings instantly, no charge countdown
			elif k.keycode == KEY_SHIFT or k.physical_keycode == KEY_SHIFT:
				figs[current_player - 1].try_jump(forts)
			elif k.keycode == KEY_1:
				figs[current_player - 1].weapon = 0
				sfx.play("weapon", -10.0)
			elif k.keycode == KEY_2:
				figs[current_player - 1].weapon = 1
				sfx.play("weapon", -10.0)
			elif k.keycode == KEY_3:
				figs[current_player - 1].weapon = 2
				sfx.play("weapon", -10.0)
			elif k.keycode == KEY_4:
				figs[current_player - 1].weapon = 3
				sfx.play("weapon", -10.0)
		State.GAMEOVER:
			if is_enter(k) and enter_lock <= 0.0:
				get_tree().reload_current_scene()
		_:
			pass


func is_enter(k: InputEventKey) -> bool:
	return k.keycode == KEY_ENTER or k.keycode == KEY_KP_ENTER


## 0..1 progress of the current Space hold, for the on-screen charge bar.
func fire_hold_ratio() -> float:
	return clampf(_fire_hold / FIRE_HOLD_TIME, 0.0, 1.0)


## Seconds left until the held Space press fires.
func fire_hold_remaining() -> float:
	return maxf(0.0, FIRE_HOLD_TIME - _fire_hold)


func _toggle_fullscreen() -> void:
	var win := get_window()
	if win.mode == Window.MODE_FULLSCREEN:
		win.mode = Window.MODE_WINDOWED
	else:
		win.mode = Window.MODE_FULLSCREEN


# ---------------------------------------------------------------------------
# overlay support (overlay.gd draws; these answer its questions)
# ---------------------------------------------------------------------------
func is_build() -> bool:
	return state == State.BUILD


func is_combat() -> bool:
	return state == State.COMBAT


## Simulates the current soldier's shot and returns dotted preview points
## (the first PREVIEW_DIST px of the trajectory, stopping at solid matter).
func preview_points() -> PackedVector2Array:
	var pts := PackedVector2Array()
	if state != State.COMBAT or figs.is_empty():
		return pts
	var f: Figure = figs[current_player - 1]
	if f.has_fired:
		return pts   # shot already used: no aiming indicator
	if f.weapon == 2 or f.weapon == 3:
		return pts   # pickaxe highlights a cell; toy gun has no trajectory
	var speed := ROCKET_SPEED
	if f.weapon == 1:
		speed = f.power * CANNON_K
	var vel := f.aim_dir() * speed
	var origin := f.muzzle()
	var pt := origin
	var t := 0.0
	var next_dot := 0.0
	while t < 1.4 and pt.distance_to(origin) < PREVIEW_DIST:
		t += 0.02
		if f.weapon == 1:
			vel.y += CANNON_G * 0.02
		pt += vel * 0.02
		if pt.distance_to(origin) >= PREVIEW_DIST:
			break
		if forts.is_solid_at(pt.x, pt.y):
			break
		if t >= next_dot:
			next_dot += 0.04
			pts.append(pt)
	return pts


## The cell the active player's pickaxe would break right now, or (-1, -1).
func pickaxe_target() -> Vector2i:
	if state != State.COMBAT or figs.is_empty():
		return Vector2i(-1, -1)
	var f: Figure = figs[current_player - 1]
	if f.weapon != 2 or f.moves_left < Figure.PICK_COST:
		return Vector2i(-1, -1)
	return f.pick_cell(forts)


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
func screen_w() -> float:
	return Forts.GW * Forts.CELL


func screen_h() -> float:
	return Forts.GH * Forts.CELL
