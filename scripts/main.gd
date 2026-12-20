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
const ColorChoiceGd := preload("res://scripts/color_choice.gd")
const CharacterPreviewGd := preload("res://scripts/character_preview.gd")
const BattleMovePadGd := preload("res://scripts/battle_move_pad.gd")
const BattleActionWheelGd := preload("res://scripts/battle_action_wheel.gd")
const BuildWheelGd := preload("res://scripts/build_wheel.gd")
const TurnIndicatorGd := preload("res://scripts/turn_indicator.gd")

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
const DAMAGE_FLASH_COUNT := 3     # destroyed fort cells blink red this many times
const DAMAGE_FLASH_RATE := 6.0    # on/off toggles per second (3 blinks per second)
const DAMAGE_SHOW_DUR := 1.0      # duration of DAMAGE_FLASH_COUNT blinks (s)
const STAR_SPIN_SPEED := 0.012    # radians/s — slow galaxy-like starfield rotation
const BARREL_FUSE := 1.5          # seconds a hit barrel burns before exploding
const BARREL_BLAST_RADIUS := 44.0 # same as a cannonball blast
const BARREL_LAUNCH_SPEED := 300.0
const BARREL_LAUNCH_LIFT := 210.0
const BARREL_GRAVITY := 900.0
const HAIR_OPTIONS := [
	{"name": "Brown", "color": Color(0.25, 0.18, 0.12)},
	{"name": "Black", "color": Color(0.08, 0.07, 0.09)},
	{"name": "Blonde", "color": Color(0.95, 0.82, 0.38)},
	{"name": "Ginger", "color": Color(0.78, 0.28, 0.12)},
	{"name": "Silver", "color": Color(0.82, 0.84, 0.90)},
]
const SHIRT_OPTIONS := [
	{"name": "Red", "color": Color(0.86, 0.25, 0.22)},
	{"name": "Blue", "color": Color(0.29, 0.72, 0.95)},
	{"name": "Orange", "color": Color(1.0, 0.52, 0.25)},
	{"name": "Green", "color": Color(0.35, 0.78, 0.38)},
	{"name": "Purple", "color": Color(0.68, 0.45, 0.92)},
	{"name": "Black", "color": Color(0.08, 0.08, 0.10)},
]

# ----------------------------- state ----------------------------------------
# These static values survive the scene reload used to start a new round.
static var _next_starter := 1
static var _next_player_sides := [0, 0, 1]   # per player: 0 = left, 1 = right
static var _saved_names := ["", "Player 1", "Player 2"]
static var _saved_hair := [0, 0, 0]
static var _saved_shirt := [0, 1, 2]
static var _has_saved_setup := false
static var _saved_pad_position := Vector2(-1.0, -1.0)
static var _saved_wheel_position := Vector2(-1.0, -1.0)
static var _saved_brush_wheel_position := Vector2(-1.0, -1.0)
static var _saved_tool_wheel_position := Vector2(-1.0, -1.0)

var state: State = State.HANDOFF
var pending: State = State.BUILD
var starting_player := 1
var current_player := 1
var player_sides := [0, 0, 1]
var player_names := ["", "Player 1", "Player 2"]
var player_hair := [0, 0, 0]
var player_shirt := [0, 1, 2]
var _on_start_screen := false
var _pending_turn_player := 0   # >0 when the handoff dialog confirms a battle turn change
var budgets := [0, BUILD_BUDGET, BUILD_BUDGET]   # index 1 = player one, 2 = player two
var undos_left := [0, UNDO_LIMIT, UNDO_LIMIT]    # remaining erase/undo pixels per player
var lives := [0, START_LIVES, START_LIVES]       # hits remaining (shown as hearts)
var brush := 1                    # brush size in cells (1/2/3), cost = size^2
var build_erase := false          # on-screen erase toggle for touch play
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
var effects: Array = []            # {"kind": "blast"/"spark"/"ember"/"damage", ...}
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
var ui_start: VBoxContainer
var start_title: Label
var start_info: Label
var p1_name_edit: LineEdit
var p2_name_edit: LineEdit
var hair_choices := [null, null, null]
var shirt_choices := [null, null, null]
var previews := [null, null, null]
var ui_controls: CanvasLayer
var build_controls: Control
var combat_controls: Control
var brush_wheel = null
var tool_wheel = null
var move_pad = null
var action_wheel = null
var turn_indicator = null
var ui_top_controls: HBoxContainer
var done_btn: Button
var end_turn_btn: Button
var fullscreen_btn: Button
var quit_btn: Button
var ui_continue_btn: Button
var start_btn: Button
var _ui_blockers: Array[Control] = []
# held on-screen combat controls (filled by button_down / button_up)
var hold_left := false
var hold_right := false
var hold_aim_up := false
var hold_aim_down := false
var hold_power_up := false
var hold_power_down := false
var hold_jet := false
var hold_fire := false


func _ready() -> void:
	randomize()
	if _has_saved_setup:
		player_names = _saved_names.duplicate()
		player_hair = _saved_hair.duplicate()
		player_shirt = _saved_shirt.duplicate()
	player_sides = _next_player_sides.duplicate()
	_next_player_sides = [0, int(player_sides[2]), int(player_sides[1])]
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
	starting_player = _next_starter
	_next_starter = 3 - starting_player   # alternate the starter next game
	current_player = starting_player
	start_info.text = (
		"PLAYER %d — paint your fort (drag with mouse or finger) first.\n" % starting_player +
		"PLAYER %d — look away from the screen now!\n\n" % (3 - starting_player) +
		"Each player has 100 pixel-units.\n" +
		"Your soldier stands at the centre of your half —\n" +
		"build the fort around it (blocks painted on it lift it up).\n\n" +
		"F11 / Alt+Enter or FULLSCREEN toggles fullscreen."
	)
	var version := str(ProjectSettings.get_setting("application/config/version", "dev"))
	start_title.text = "PIXEL BLASTER v%s" % version
	enter_handoff("", State.BUILD, true)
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
		elif e["kind"] == "ember":
			_update_ember(e, dt)
	effects = effects.filter(func(e):
		if e["kind"] == "ember":
			if bool(e.get("landed", false)):
				return float(e["cool"]) < float(e["cool_dur"])
			return float(e["t"]) < 4.0
		return float(e["t"]) < float(e["dur"]))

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
						end_turn()
					else:
						state = State.COMBAT
		_:
			pass


func _spawn_ember(pos: Vector2, vel: Vector2, cool_dur: float) -> void:
	effects.append({
		"kind": "ember",
		"pos": pos,
		"vel": vel,
		"t": 0.0,
		"dur": 0.0,
		"landed": false,
		"cool": 0.0,
		"cool_dur": cool_dur,
	})


func _update_ember(e: Dictionary, dt: float) -> void:
	if bool(e.get("landed", false)):
		e["cool"] = float(e["cool"]) + dt
		return
	e["vel"] = e["vel"] + Vector2(0.0, 700.0) * dt
	var move: Vector2 = e["vel"] * dt
	var steps := maxi(1, int(ceil(move.length() / 2.0)))
	var svec := move / float(steps)
	for _i in range(steps):
		var next_pos: Vector2 = e["pos"] + svec
		if forts.is_solid_at(next_pos.x, next_pos.y) or next_pos.y >= screen_h() - 1.5:
			var ground_y := screen_h() - 1.5
			if next_pos.y < screen_h() - 1.5:
				ground_y = float(int(next_pos.y / Forts.CELL) * Forts.CELL) - 1.5
			e["pos"] = Vector2(clampf(next_pos.x, 2.0, screen_w() - 2.0), ground_y)
			e["vel"] = Vector2.ZERO
			e["landed"] = true
			break
		e["pos"] = next_pos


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
	hud_help = make_label(ui_hud, 12.0, 70.0, 14)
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

	build_start_screen()
	build_touch_controls()


func build_start_screen() -> void:
	ui_start = VBoxContainer.new()
	ui_start.position = Vector2(140.0, 42.0)
	ui_start.custom_minimum_size = Vector2(1000.0, 0.0)
	ui_start.add_theme_constant_override("separation", 14)
	ui_overlay.add_child(ui_start)
	ui_start.visible = false

	start_title = Label.new()
	start_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	start_title.add_theme_font_size_override("font_size", 44)
	ui_start.add_child(start_title)

	start_info = Label.new()
	start_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	start_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	start_info.add_theme_font_size_override("font_size", 20)
	ui_start.add_child(start_info)

	var names_row := HBoxContainer.new()
	names_row.alignment = BoxContainer.ALIGNMENT_CENTER
	names_row.add_theme_constant_override("separation", 40)
	ui_start.add_child(names_row)

	p1_name_edit = make_player_column(names_row, 1)
	p2_name_edit = make_player_column(names_row, 2)

	start_btn = make_ui_button("START BUILDING", Vector2(320.0, 62.0), 24)
	start_btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	start_btn.pressed.connect(_on_start_pressed)
	ui_start.add_child(start_btn)

	var hint := Label.new()
	hint.text = "[ENTER] / START BUILDING    (Tab selects fields; arrows or Up/Down change colors)"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 18)
	ui_start.add_child(hint)


func make_player_column(parent: Node, p: int) -> LineEdit:
	var card := HBoxContainer.new()
	card.add_theme_constant_override("separation", 12)
	parent.add_child(card)

	var preview: Control = CharacterPreviewGd.new()
	preview.setup(p, player_name(p), player_hair_color(p), player_shirt_color(p), 1 if player_on_left(p) else -1)
	card.add_child(preview)
	previews[p] = preview

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	card.add_child(col)
	var label := Label.new()
	label.text = "PLAYER %d NAME — %s" % [p, "LEFT" if player_on_left(p) else "RIGHT"]
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", Forts.color_for(p))
	col.add_child(label)
	var edit := LineEdit.new()
	edit.placeholder_text = "Player %d" % p
	if _has_saved_setup:
		edit.text = player_name(p)
	edit.max_length = 16
	edit.custom_minimum_size = Vector2(280.0, 42.0)
	edit.add_theme_font_size_override("font_size", 22)
	edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	edit.virtual_keyboard_enabled = true
	edit.text_submitted.connect(_on_name_submitted.bind(p))
	edit.text_changed.connect(_on_name_changed.bind(p))
	edit.focus_entered.connect(_on_name_focus_entered.bind(edit))
	edit.gui_input.connect(_on_name_gui_input.bind(edit))
	col.add_child(edit)

	var hair: Control = ColorChoiceGd.new()
	hair.setup("HAIR", HAIR_OPTIONS, player_hair[p])
	hair.selection_changed.connect(_on_style_changed.bind(p))
	col.add_child(hair)
	hair_choices[p] = hair

	var shirt: Control = ColorChoiceGd.new()
	shirt.setup("T-SHIRT", SHIRT_OPTIONS, player_shirt[p])
	shirt.selection_changed.connect(_on_style_changed.bind(p))
	col.add_child(shirt)
	shirt_choices[p] = shirt
	return edit


func make_ui_button(text: String, min_size: Vector2, font_size: int = 18) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = min_size
	b.focus_mode = Control.FOCUS_NONE
	b.mouse_filter = Control.MOUSE_FILTER_STOP
	b.add_theme_font_size_override("font_size", font_size)
	b.add_theme_color_override("font_color", Color(0.95, 0.96, 1.0))
	b.add_theme_color_override("font_hover_color", Color(1.0, 1.0, 1.0))
	b.add_theme_color_override("font_pressed_color", Color(1.0, 1.0, 1.0))
	b.add_theme_color_override("font_focus_color", Color(1.0, 1.0, 1.0))
	b.add_theme_color_override("font_disabled_color", Color(0.55, 0.57, 0.64))
	b.add_theme_stylebox_override("normal", make_button_style(Color(0.10, 0.13, 0.22, 0.95), Color(0.32, 0.38, 0.55, 0.95)))
	b.add_theme_stylebox_override("hover", make_button_style(Color(0.15, 0.19, 0.31, 0.98), Color(0.48, 0.58, 0.82, 1.0)))
	b.add_theme_stylebox_override("pressed", make_button_style(Color(0.20, 0.48, 0.78, 0.98), Color(0.78, 0.92, 1.0, 1.0)))
	b.add_theme_stylebox_override("hover_pressed", make_button_style(Color(0.24, 0.54, 0.86, 0.98), Color(0.85, 0.95, 1.0, 1.0)))
	b.add_theme_stylebox_override("disabled", make_button_style(Color(0.08, 0.09, 0.14, 0.75), Color(0.22, 0.25, 0.34, 0.75)))
	b.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	_ui_blockers.append(b)
	return b


func make_button_style(bg: Color, border: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(8)
	sb.content_margin_left = 5.0
	sb.content_margin_right = 5.0
	sb.content_margin_top = 2.0
	sb.content_margin_bottom = 2.0
	return sb


func make_control_spacer(width: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(width, 1.0)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return c


func build_touch_controls() -> void:
	ui_controls = CanvasLayer.new()
	ui_controls.layer = 30
	add_child(ui_controls)

	# --- build controls -----------------------------------------------------
	build_controls = Control.new()
	build_controls.position = Vector2.ZERO
	build_controls.size = Vector2(screen_w(), screen_h())
	build_controls.mouse_filter = Control.MOUSE_FILTER_IGNORE
	build_controls.visible = false
	ui_controls.add_child(build_controls)

	brush_wheel = BuildWheelGd.new()
	brush_wheel.position = _saved_brush_wheel_position if _saved_brush_wheel_position.x >= 0.0 else Vector2(12.0, 470.0)
	brush_wheel.size = Vector2(236.0, 236.0)
	brush_wheel.setup("brush", [
		{"label": "1x1", "value": 1},
		{"label": "2x2", "value": 2},
		{"label": "3x3", "value": 3},
	], brush)
	brush_wheel.value_chosen.connect(_on_brush_wheel_chosen)
	brush_wheel.drag_finished.connect(_on_brush_wheel_moved)
	build_controls.add_child(brush_wheel)
	_ui_blockers.append(brush_wheel)

	tool_wheel = BuildWheelGd.new()
	tool_wheel.position = _saved_tool_wheel_position if _saved_tool_wheel_position.x >= 0.0 else Vector2(screen_w() - 248.0, 470.0)
	tool_wheel.size = Vector2(236.0, 236.0)
	tool_wheel.setup("tool", [
		{"label": "PAINT", "value": 0},
		{"label": "ERASE", "value": 1},
	], 0)
	tool_wheel.value_chosen.connect(_on_tool_wheel_chosen)
	tool_wheel.drag_finished.connect(_on_tool_wheel_moved)
	build_controls.add_child(tool_wheel)
	_ui_blockers.append(tool_wheel)

	# Done sits in the top-right corner during building.
	done_btn = make_ui_button("DONE", Vector2(164.0, 42.0), 18)
	done_btn.position = Vector2(screen_w() - 176.0, 8.0)
	done_btn.pressed.connect(_on_done_pressed)
	done_btn.visible = false
	ui_controls.add_child(done_btn)

	# --- combat controls ----------------------------------------------------
	combat_controls = Control.new()
	combat_controls.position = Vector2.ZERO
	combat_controls.size = Vector2(screen_w(), screen_h())
	combat_controls.mouse_filter = Control.MOUSE_FILTER_IGNORE
	combat_controls.visible = false
	ui_controls.add_child(combat_controls)

	turn_indicator = TurnIndicatorGd.new()
	turn_indicator.position = Vector2(16.0, 120.0)
	turn_indicator.size = Vector2(88.0, 110.0)
	turn_indicator.mouse_filter = Control.MOUSE_FILTER_IGNORE
	combat_controls.add_child(turn_indicator)

	move_pad = BattleMovePadGd.new()
	move_pad.position = _saved_pad_position if _saved_pad_position.x >= 0.0 else Vector2(6.0, 464.0)
	move_pad.size = Vector2(292.0, 248.0)
	move_pad.hold_changed.connect(_on_hold_changed)
	move_pad.drag_finished.connect(_on_move_pad_moved)
	combat_controls.add_child(move_pad)

	action_wheel = BattleActionWheelGd.new()
	action_wheel.position = _saved_wheel_position if _saved_wheel_position.x >= 0.0 else Vector2(screen_w() - 250.0, 464.0)
	action_wheel.size = Vector2(244.0, 244.0)
	action_wheel.weapon_chosen.connect(_select_weapon)
	action_wheel.jump_requested.connect(_on_jump_pressed)
	action_wheel.jet_changed.connect(_on_jet_changed)
	action_wheel.fire_down.connect(_on_fire_down)
	action_wheel.fire_up.connect(_on_fire_up)
	action_wheel.drag_finished.connect(_on_action_wheel_moved)
	combat_controls.add_child(action_wheel)

	# End turn sits in the top-right corner during battle.
	end_turn_btn = make_ui_button("END TURN", Vector2(164.0, 42.0), 18)
	end_turn_btn.position = Vector2(screen_w() - 176.0, 8.0)
	end_turn_btn.pressed.connect(_on_end_turn_pressed)
	end_turn_btn.visible = false
	ui_controls.add_child(end_turn_btn)

	# --- always-available utility buttons (top right) -----------------------
	ui_top_controls = HBoxContainer.new()
	ui_top_controls.position = Vector2(screen_w() - 396.0, 8.0)
	ui_top_controls.add_theme_constant_override("separation", 8)
	ui_controls.add_child(ui_top_controls)

	fullscreen_btn = make_ui_button("FULLSCREEN", Vector2(128.0, 34.0), 13)
	fullscreen_btn.pressed.connect(_toggle_fullscreen)
	ui_top_controls.add_child(fullscreen_btn)
	quit_btn = make_ui_button("QUIT", Vector2(72.0, 34.0), 13)
	quit_btn.pressed.connect(get_tree().quit)
	ui_top_controls.add_child(quit_btn)

	# --- continue / game-over action button --------------------------------
	ui_continue_btn = make_ui_button("CONTINUE", Vector2(340.0, 68.0), 26)
	ui_continue_btn.position = Vector2((screen_w() - 340.0) * 0.5, 540.0)
	ui_continue_btn.visible = false
	ui_continue_btn.pressed.connect(_on_continue_pressed)
	ui_overlay.add_child(ui_continue_btn)


func _set_build_erase(erase: bool) -> void:
	build_erase = erase
	if tool_wheel != null:
		tool_wheel.set_selected_value(1 if erase else 0)


func _select_brush(size: int) -> void:
	brush = size
	if brush_wheel != null:
		brush_wheel.set_selected_value(size)
	sfx.play("brush", -10.0)


func _on_brush_wheel_chosen(value: int) -> void:
	if state != State.BUILD or value < 1 or value > 3:
		return
	_select_brush(value)


func _on_tool_wheel_chosen(value: int) -> void:
	if state != State.BUILD:
		return
	_set_build_erase(value == 1)


func _on_brush_wheel_moved(pos: Vector2) -> void:
	_saved_brush_wheel_position = pos


func _on_tool_wheel_moved(pos: Vector2) -> void:
	_saved_tool_wheel_position = pos


func _select_weapon(index: int) -> void:
	if state != State.COMBAT:
		return
	_dismiss_end_confirm()
	figs[current_player - 1].weapon = index
	_fire_hold = 0.0
	sfx.play("weapon", -10.0)
	_sync_weapon_buttons()


func _sync_weapon_buttons() -> void:
	if action_wheel == null or figs.is_empty() or current_player < 1 or current_player > 2:
		return
	var w: int = figs[current_player - 1].weapon
	action_wheel.set_selected_weapon(w)


func _update_turn_indicator() -> void:
	if turn_indicator == null or current_player < 1 or current_player > 2:
		return
	var on_left := player_on_left(current_player)
	var x: float = 16.0 if on_left else screen_w() - float(turn_indicator.size.x) - 16.0
	turn_indicator.position = Vector2(x, 120.0)
	turn_indicator.setup(
		current_player,
		player_name(current_player),
		player_hair_color(current_player),
		player_shirt_color(current_player),
		1 if on_left else -1)


func _on_jet_changed(held: bool) -> void:
	_on_hold_changed("jet", held)


func _on_move_pad_moved(pos: Vector2) -> void:
	_saved_pad_position = pos


func _on_action_wheel_moved(pos: Vector2) -> void:
	_saved_wheel_position = pos


func _on_hold_changed(key: String, value: bool) -> void:
	if state != State.COMBAT and value:
		return
	if value and state == State.COMBAT:
		_dismiss_end_confirm()
		if key == "left" or key == "right":
			_move_lock = false   # a fresh on-screen press is never a stale held key
		elif key == "jet":
			_jet_lock = false
	match key:
		"left":
			hold_left = value
		"right":
			hold_right = value
		"aim_up":
			hold_aim_up = value
		"aim_down":
			hold_aim_down = value
		"power_up":
			hold_power_up = value
		"power_down":
			hold_power_down = value
		"jet":
			hold_jet = value


func _on_fire_down() -> void:
	if state != State.COMBAT:
		return
	_dismiss_end_confirm()
	_fire_lock = false   # a fresh on-screen press is never a stale held key
	hold_fire = true
	if figs[current_player - 1].weapon == 2:
		fire()


func _on_fire_up() -> void:
	hold_fire = false


func _on_jump_pressed() -> void:
	if state != State.COMBAT:
		return
	_dismiss_end_confirm()
	figs[current_player - 1].try_jump(forts)


func _on_end_turn_pressed() -> void:
	if state != State.COMBAT:
		return
	_try_end_turn()


func _on_done_pressed() -> void:
	if state == State.BUILD and enter_lock <= 0.0:
		finish_build()


func _on_start_pressed() -> void:
	if _on_start_screen and state == State.HANDOFF and enter_lock <= 0.0:
		leave_handoff()


func _on_continue_pressed() -> void:
	if enter_lock > 0.0:
		return
	if state == State.GAMEOVER:
		get_tree().reload_current_scene()
	elif state == State.HANDOFF:
		leave_handoff()


func clear_touch_holds() -> void:
	hold_left = false
	hold_right = false
	hold_aim_up = false
	hold_aim_down = false
	hold_power_up = false
	hold_power_down = false
	hold_jet = false
	hold_fire = false


func show_phase_controls(phase: String) -> void:
	build_controls.visible = phase == "build"
	combat_controls.visible = phase == "combat"
	end_turn_btn.visible = phase == "combat"
	done_btn.visible = phase == "build"
	if brush_wheel != null:
		brush_wheel.cancel()
	if tool_wheel != null:
		tool_wheel.cancel()
	if move_pad != null:
		move_pad.cancel()
	if action_wheel != null:
		action_wheel.cancel()
	if phase != "combat":
		clear_touch_holds()


func pointer_over_ui(pt: Vector2) -> bool:
	for c in _ui_blockers:
		if is_instance_valid(c) and c.is_visible_in_tree() and c.get_global_rect().has_point(pt):
			return true
	return false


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
			hud_title.text = "BUILDING — %s" % player_name(current_player)
			hud_title.add_theme_color_override("font_color", Forts.color_for(current_player))
			hud_info.text = "pixels left: %d    undo left: %d    brush: %dx%d (1 unit per pixel)" % [budgets[current_player], undos_left[current_player], brush, brush]
			hud_help.text = "drag on your half to draw    left wheel: brush size    right wheel: PAINT/ERASE (erase max %d)    DONE top right" % UNDO_LIMIT
		State.COMBAT:
			var f: Figure = figs[current_player - 1]
			hud_title.text = "BATTLE — %s" % player_name(current_player)
			hud_title.add_theme_color_override("font_color", Forts.color_for(current_player))
			var wname := "ROCKET (straight)"
			if f.weapon == 1:
				wname = "CANNON (arc)"
			elif f.weapon == 2:
				wname = "PICKAXE (10 moves/swing)"
			hud_info.text = "angle %d    power %d    weapon: %s    moves left: %d" % [int(f.aim), int(f.power), wname, int(f.moves_left)]
			hud_help.text = "Left circle: move/aim + outer power buttons    Right wheel: actions + FIRE/SWING    END TURN top right"
			if _end_confirm_timer >= 0.0:
				if _end_confirm_timer > 0.0:
					hud_confirm.text = "END TURN WITHOUT FIRING?    wait %.1f s" % _end_confirm_timer
				else:
					hud_confirm.text = "END TURN WITHOUT FIRING?    press END TURN / ENTER again to confirm"
					if end_turn_btn != null:
						end_turn_btn.text = "CONFIRM?"
			if end_turn_btn != null and end_turn_btn.text == "CONFIRM?" and _end_confirm_timer < 0.0:
				end_turn_btn.text = "END TURN"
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
func enter_handoff(text: String, next: State, show_start := false, turn_change := false) -> void:
	state = State.HANDOFF
	pending = next
	_pending_turn_player = 3 - current_player if turn_change else 0
	_on_start_screen = show_start
	enter_lock = 0.35
	ui_overlay.visible = true
	ui_dim.color = Color(0.02, 0.02, 0.05, 0.92)
	ui_start.visible = show_start
	ui_text.visible = not show_start
	ui_text.position = Vector2(140.0, 120.0)
	ui_text.text = "" if show_start else text
	if ui_continue_btn != null:
		ui_continue_btn.visible = not show_start
		if turn_change:
			ui_continue_btn.text = "CONFIRM TURN"
		else:
			ui_continue_btn.text = "START BATTLE" if next == State.COMBAT else "CONTINUE"
	if build_controls != null:
		show_phase_controls("")
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	for f in figs:
		f.visible = false   # no soldier leaks during handoffs
	if next == State.COMBAT and not turn_change:
		sfx.play("battle", -5.0)
	else:
		sfx.play("handoff", -5.0)


func player_name(p: int) -> String:
	return str(player_names[p])


func player_on_left(p: int) -> bool:
	return int(player_sides[p]) == 0


func player_hair_color(p: int) -> Color:
	return HAIR_OPTIONS[int(player_hair[p])]["color"]


func player_shirt_color(p: int) -> Color:
	return SHIRT_OPTIONS[int(player_shirt[p])]["color"]


func _apply_start_options() -> void:
	var n1 := p1_name_edit.text.strip_edges()
	var n2 := p2_name_edit.text.strip_edges()
	player_names[1] = n1 if not n1.is_empty() else "Player 1"
	player_names[2] = n2 if not n2.is_empty() else "Player 2"
	for p in [1, 2]:
		player_hair[p] = hair_choices[p].get_selected_index()
		player_shirt[p] = shirt_choices[p].get_selected_index()
		var f: Figure = figs[p - 1]
		f.display_name = player_name(p)
		f.hair_color = player_hair_color(p)
		f.shirt_color = player_shirt_color(p)
	_saved_names = player_names.duplicate()
	_saved_hair = player_hair.duplicate()
	_saved_shirt = player_shirt.duplicate()
	_has_saved_setup = true


func _on_name_changed(text: String, p: int) -> void:
	if previews[p] == null:
		return
	var shown := text.strip_edges()
	if shown.is_empty():
		shown = "Player %d" % p
	previews[p].set_display_name(shown)


func _on_style_changed(_index: int, p: int) -> void:
	if previews[p] == null:
		return
	previews[p].set_colors(hair_choices[p].get_selected_color(), shirt_choices[p].get_selected_color())


func _show_virtual_keyboard(edit: LineEdit) -> void:
	if edit == null or not edit.is_visible_in_tree() or not edit.has_focus():
		return
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD) or OS.has_feature("mobile") or OS.has_feature("web"):
		var rect := Rect2(edit.global_position, edit.size)
		DisplayServer.virtual_keyboard_show(
			edit.text,
			rect,
			DisplayServer.KEYBOARD_TYPE_DEFAULT,
			edit.max_length,
			edit.caret_column,
			edit.caret_column)


func _hide_virtual_keyboard() -> void:
	if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD) or OS.has_feature("mobile") or OS.has_feature("web"):
		DisplayServer.virtual_keyboard_hide()


func _activate_name_edit(edit: LineEdit, select_all_text: bool = false) -> void:
	if not _on_start_screen or state != State.HANDOFF:
		return
	if not edit.has_focus():
		edit.grab_focus()
	if select_all_text:
		edit.select_all()
	_show_virtual_keyboard(edit)


func _on_name_focus_entered(edit: LineEdit) -> void:
	if _on_start_screen and state == State.HANDOFF:
		_show_virtual_keyboard(edit)


func _on_name_gui_input(event: InputEvent, edit: LineEdit) -> void:
	var pressed := false
	if event is InputEventMouseButton:
		pressed = event.pressed and event.button_index == MOUSE_BUTTON_LEFT
	elif event is InputEventScreenTouch:
		pressed = event.pressed
	if pressed:
		_activate_name_edit(edit, false)


func _on_name_submitted(_text: String, p: int) -> void:
	if not _on_start_screen or state != State.HANDOFF:
		return
	if p == 1:
		p2_name_edit.grab_focus()
		p2_name_edit.select_all()
		_show_virtual_keyboard(p2_name_edit)
	elif enter_lock <= 0.0:
		leave_handoff()


func leave_handoff() -> void:
	if _on_start_screen:
		_apply_start_options()
	_hide_virtual_keyboard()
	_on_start_screen = false
	ui_overlay.visible = false
	ui_start.visible = false
	ui_text.visible = true
	if ui_continue_btn != null:
		ui_continue_btn.visible = false
	p1_name_edit.release_focus()
	p2_name_edit.release_focus()
	for p in [1, 2]:
		if hair_choices[p] != null:
			hair_choices[p].release_focus()
		if shirt_choices[p] != null:
			shirt_choices[p].release_focus()
	enter_lock = 0.35
	var turn_player := _pending_turn_player
	_pending_turn_player = 0
	match pending:
		State.BUILD:
			start_build()
		State.COMBAT:
			if turn_player > 0:
				fort_visible(1, true)
				fort_visible(2, true)
				for f in figs:
					f.visible = true
				Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
				start_turn(turn_player)
			else:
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
	build_erase = false
	if tool_wheel != null:
		tool_wheel.set_selected_value(0)
	if brush_wheel != null:
		brush_wheel.set_selected_value(brush)
	show_phase_controls("build")


func finish_build() -> void:
	fort_visible(current_player, false)       # hide the drawing before the handoff
	enter_lock = 0.35
	if current_player == starting_player:
		var first: int = starting_player
		current_player = 3 - first
		enter_handoff(
			"FORTS DRAWN\n\n%s — your turn to build.\n%s — your fort is hidden while %s builds.\n\n[ENTER] / CONTINUE" % [
				player_name(current_player), player_name(first), player_name(current_player)],
			State.BUILD)
	else:
		enter_handoff(
			"FORTS COMPLETE\n\nThe drawings have become rigid solid matter.\nAnything unattached falls; anything off balance topples!\n\nBATTLE — %s fires first.\n\n[ENTER] / START BATTLE" % player_name(starting_player),
			State.COMBAT)


func start_battle() -> void:
	fort_visible(1, true)
	fort_visible(2, true)
	for f in figs:
		f.visible = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	start_turn(starting_player)


func start_turn(p: int) -> void:
	current_player = p
	clear_touch_holds()
	if end_turn_btn != null:
		end_turn_btn.text = "END TURN"
	show_phase_controls("combat")
	_sync_weapon_buttons()
	_update_turn_indicator()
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
	_on_start_screen = false
	_pending_turn_player = 0
	projectiles.clear()
	sfx.stop_loop("flight")
	sfx.stop_loop("jetpack")
	for f in figs:
		f.jet_active = false
	end_timer = -1.0
	ui_start.visible = false
	ui_text.visible = true
	ui_text.position = Vector2(140.0, 220.0)
	ui_dim.color = Color(0.02, 0.02, 0.05, 0.72)
	ui_text.text = "%s IS HIT — %s WINS!\n\n[ENTER] / PLAY AGAIN" % [player_name(p_loser), player_name(3 - p_loser)]
	ui_overlay.visible = true
	if ui_continue_btn != null:
		ui_continue_btn.visible = true
		ui_continue_btn.text = "PLAY AGAIN"
	show_phase_controls("")
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	sfx.play("win", -3.0)


# ---------------------------------------------------------------------------
# soldiers (spawned once, hidden during the other player's build turn)
# ---------------------------------------------------------------------------
func spawn_figures() -> void:
	for p in [1, 2]:
		var f := Figure.new()
		f.player = p
		f.display_name = player_name(p)
		f.hair_color = player_hair_color(p)
		f.shirt_color = player_shirt_color(p)
		var on_left := player_on_left(p)
		f.facing = 1 if on_left else -1
		# dead centre of each player's half, standing on the ground
		f.pos = Vector2(screen_w() * (0.25 if on_left else 0.75), Forts.FLOOR_ROW * Forts.CELL)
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
	if pointer_over_ui(m):
		mouse_has = false
		return
	var left_down := Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var right_down := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	var painting := left_down and not build_erase
	var erasing := right_down or (left_down and build_erase)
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
	var on_left := player_on_left(current_player)
	for ox in range(brush):
		for oy in range(brush):
			var x := base.x + ox - h
			var y := base.y + oy - h
			var ok := false
			if on_left:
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
	var left_down := Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT) or hold_left
	var right_down := Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT) or hold_right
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
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP) or hold_aim_up:
		f.aim = minf(85.0, f.aim + AIM_SPEED * dt)
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN) or hold_aim_down:
		f.aim = maxf(-85.0, f.aim - AIM_SPEED * dt)
	if Input.is_key_pressed(KEY_Q) or hold_power_up:
		f.power = minf(100.0, f.power + POWER_SPEED * dt)
	if Input.is_key_pressed(KEY_E) or hold_power_down:
		f.power = maxf(10.0, f.power - POWER_SPEED * dt)
	var jet_down := Input.is_key_pressed(KEY_J) or hold_jet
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
	var space_down := Input.is_key_pressed(KEY_SPACE) or hold_fire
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


func _dismiss_end_confirm() -> void:
	if _end_confirm_timer >= 0.0:
		_end_confirm_timer = -1.0


func _try_end_turn() -> void:
	if figs[current_player - 1].has_fired:
		end_turn()
	elif _end_confirm_timer < 0.0:
		_end_confirm_timer = END_CONFIRM_TIME
	elif _end_confirm_timer <= 0.0:
		_end_confirm_timer = -1.0
		end_turn()
	else:
		sfx.play("deny", -10.0)   # still locked out for a moment


func end_turn() -> void:
	if state != State.COMBAT and state != State.FLYING:
		return
	var next_player := 3 - current_player
	enter_handoff(
		"TURN OVER\n\n%s has finished the turn.\nIt is now %s's turn.\n\n%s — press ENTER or CONFIRM TURN when ready." % [
			player_name(current_player), player_name(next_player), player_name(next_player)],
		State.COMBAT, false, true)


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
			var hit_fig: Figure = null
			for f in figs:
				if f.hit_test(pr.pos):
					if f.player == pr.shooter and pr.pos.distance_to(pr.start) < MUZZLE_GRACE:
						continue
					hit_fig = f as Figure
					break
			if hit_fig != null:
				explode_at(pr.pos, pr.blast_radius())
				# A direct impact throws the struck soldier along the shot,
				# even if the impact point is right next to their centre.
				hit_fig.knockback(pr.vel)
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
		_spawn_ember(center + Vector2(randf() - 0.5, randf() - 0.5) * 6.0, Vector2(cos(a), sin(a)) * sp, 0.4 + randf() * 0.3)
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
			f.hurt_timer = Figure.HURT_DURATION
			f.knockback_from(center)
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
		_spawn_ember(center, Vector2(cos(a), sin(a)) * sp, 0.35 + randf() * 0.25)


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
			_spawn_ember(fp, Vector2(randf_range(-25.0, 25.0), randf_range(-90.0, -35.0)), 0.45 + randf() * 0.25)
		if timer <= 0.0:
			b["dead"] = true
			explosions.append(pos)
	burning_barrels = burning_barrels.filter(func(b): return not b.get("dead", false))
	for ep in explosions:
		if loser != 0:
			break
		explode_at(ep, BARREL_BLAST_RADIUS)


# ---------------------------------------------------------------------------
# input events (touch/name field focus and discrete actions)
# ---------------------------------------------------------------------------
func _input(event: InputEvent) -> void:
	if not _on_start_screen or state != State.HANDOFF:
		return
	var st := event as InputEventScreenTouch
	if st == null or not st.pressed:
		return
	for edit in [p1_name_edit, p2_name_edit]:
		if edit != null and edit.is_visible_in_tree() and edit.get_global_rect().has_point(st.position):
			_activate_name_edit(edit, false)
			break


func _unhandled_key_input(event: InputEvent) -> void:
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	# Pressing any key other than Enter dismisses the end-turn confirmation,
	# so a later Enter starts the confirmation prompt (and lockout) again.
	if state == State.COMBAT and _end_confirm_timer >= 0.0 and not is_enter(k):
		_end_confirm_timer = -1.0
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
				_select_brush(1)
			elif k.keycode == KEY_2:
				_select_brush(2)
			elif k.keycode == KEY_3:
				_select_brush(3)
		State.COMBAT:
			if is_enter(k):
				_try_end_turn()
			elif k.keycode == KEY_SPACE and figs[current_player - 1].weapon == 2:
				fire()   # pickaxe swings instantly, no charge countdown
			elif k.keycode == KEY_SHIFT or k.physical_keycode == KEY_SHIFT:
				figs[current_player - 1].try_jump(forts)
			elif k.keycode == KEY_1:
				_select_weapon(0)
			elif k.keycode == KEY_2:
				_select_weapon(1)
			elif k.keycode == KEY_3:
				_select_weapon(2)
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
	if f.weapon == 2:
		return pts   # pickaxe highlights a cell instead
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
