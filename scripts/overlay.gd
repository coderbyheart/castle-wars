extends Node2D
## Renders everything that must sit visually ON TOP of the battlefield:
## the build-phase privacy curtain and brush cursor, the aim preview, the
## active-turn marker, projectiles and explosions.
## State is read straight from `main` (kept untyped on purpose).

var main = null

const HEART_ROWS := [
	"0110110",
	"1111111",
	"1111111",
	"0111110",
	"0011100",
	"0001000",
]


func _draw() -> void:
	if main == null:
		return
	var w: float = main.screen_w()
	var h: float = main.screen_h()

	if main.is_build():
		# opaque curtain over the opponent's half
		var active_left: bool = main.player_on_left(main.current_player)
		var tint_from := w * 0.5 if active_left else 0.0
		draw_rect(Rect2(tint_from, 0.0, w * 0.5, h), Color(0.01, 0.01, 0.04, 0.85))
		# brush cursor
		var cur: Vector2 = get_viewport().get_mouse_position()
		if not main.pointer_over_ui(cur):
			var bcell := Vector2i(int(cur.x / Forts.CELL), int(cur.y / Forts.CELL))
			var b: int = main.brush
			var hb := b / 2
			var origin := Vector2(bcell.x - hb, bcell.y - hb) * Forts.CELL
			var in_half := false
			if active_left:
				in_half = bcell.x >= 0 and bcell.x < Forts.GW / 2
			else:
				in_half = bcell.x >= Forts.GW / 2 and bcell.x < Forts.GW
			var erasing := Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT) or bool(main.build_erase)
			var can_paint: bool = int(main.budgets[main.current_player]) >= 1
			var can_erase: bool = int(main.undos_left[main.current_player]) > 0
			var good: bool = in_half and bcell.y < Forts.FLOOR_ROW and (can_erase if erasing else can_paint)
			var ccol := Color(1.0, 1.0, 1.0, 0.75) if good else Color(1.0, 0.25, 0.25, 0.8)
			draw_rect(Rect2(origin.x, origin.y, b * Forts.CELL, b * Forts.CELL), ccol, false, 2.0)

	if main.is_combat():
		var f = main.figs[main.current_player - 1]
		# dotted aim preview
		var pcol := Forts.color_for(main.current_player)
		pcol.a = 0.55
		for pt in main.preview_points():
			draw_rect(Rect2(pt.x - 1.0, pt.y - 1.0, 2.0, 2.0), pcol)
		# pickaxe: highlight the block that the next swing would break
		if f.weapon == 2:
			var tc: Vector2i = main.pickaxe_target()
			if tc.x >= 0:
				var rr := Rect2(tc.x * Forts.CELL, tc.y * Forts.CELL, Forts.CELL, Forts.CELL)
				draw_rect(rr.grow(-2.0), Color(1.0, 0.95, 0.6, 0.22))
				draw_rect(rr, Color(1.0, 0.95, 0.6, 0.9), false, 2.0)
		# moves-left bar above the active soldier
		var bar_w := 30.0
		var bar_x: float = f.pos.x - bar_w * 0.5
		var bar_y: float = f.pos.y - 44.0
		var ratio := clampf(float(f.moves_left) / float(main.MOVE_BUDGET), 0.0, 1.0)
		draw_rect(Rect2(bar_x - 1.0, bar_y - 1.0, bar_w + 2.0, 6.0), Color(0.04, 0.04, 0.08, 0.85))
		draw_rect(Rect2(bar_x, bar_y, bar_w * ratio, 4.0), Color(0.3, 0.9, 0.35))
		# Space-hold charge bar + countdown above the moves bar while charging
		var charge: float = main.fire_hold_ratio()
		if charge > 0.0:
			var cy := bar_y - 9.0
			draw_rect(Rect2(bar_x - 1.0, cy - 1.0, bar_w + 2.0, 6.0), Color(0.04, 0.04, 0.08, 0.85))
			draw_rect(Rect2(bar_x, cy, bar_w * charge, 4.0), Color(1.0, 0.65, 0.15))
			var remaining: float = main.fire_hold_remaining()
			var countdown := "%.1f" % remaining
			var tw := ThemeDB.fallback_font.get_string_size(countdown, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
			draw_string(ThemeDB.fallback_font, Vector2(f.pos.x - tw * 0.5, cy - 4.0), countdown, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(1.0, 0.85, 0.4))
		# vertical red jetpack fuel gauge, visible only while it is firing
		if f.jet_active:
			var g_w := 4.0
			var g_h := 24.0
			var g_x: float = f.pos.x + 14.0
			var g_y: float = f.pos.y - 38.0
			var fuel_ratio := clampf(f.jet_fuel / Figure.JETPACK_FUEL_TIME, 0.0, 1.0)
			draw_rect(Rect2(g_x - 1.0, g_y - 1.0, g_w + 2.0, g_h + 2.0), Color(0.04, 0.04, 0.08, 0.85))
			draw_rect(Rect2(g_x, g_y + g_h * (1.0 - fuel_ratio), g_w, g_h * fuel_ratio), Color(0.95, 0.15, 0.12))

	# burning / catapulted oil barrels
	for b in main.burning_barrels:
		var bp: Vector2 = b["pos"]
		var ba: float = float(b["angle"])
		draw_set_transform(bp, ba, Vector2.ONE)
		draw_rect(Rect2(-8.0, -12.0, 16.0, 24.0), Color(0.66, 0.20, 0.10))
		draw_rect(Rect2(-8.0, -9.0, 16.0, 3.0), Color(0.20, 0.12, 0.10))
		draw_rect(Rect2(-8.0, 5.0, 16.0, 3.0), Color(0.20, 0.12, 0.10))
		draw_rect(Rect2(-6.0, -11.0, 2.0, 22.0), Color(1.0, 0.55, 0.25, 0.5))
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		var now := Time.get_ticks_msec() * 0.001
		var flick := sin(now * 23.0 + bp.x) * 1.5
		draw_circle(bp + Vector2(-3.0, -14.0), 4.0 + flick * 0.3, Color(1.0, 0.42, 0.08, 0.85))
		draw_circle(bp + Vector2(3.0, -15.0), 4.5 - flick * 0.25, Color(1.0, 0.52, 0.10, 0.85))
		draw_circle(bp + Vector2(0.0, -17.0), 3.2, Color(1.0, 0.88, 0.35, 0.95))

	# projectiles
	for pr in main.projectiles:
		var ang: float = pr.vel.angle()
		draw_set_transform(pr.pos, ang, Vector2.ONE)
		if pr.kind == 0:
			draw_rect(Rect2(-8.0, -2.0, 12.0, 4.0), Color(0.85, 0.85, 0.9, 0.95))
			draw_rect(Rect2(4.0, -3.0, 4.0, 6.0), Color(0.95, 0.3, 0.2))
			draw_rect(Rect2(-12.0, -2.0, 4.0, 4.0), Color(1.0, 0.7, 0.2, 0.8))
		else:
			draw_circle(Vector2.ZERO, 4.5, Color(0.22, 0.22, 0.28))
			draw_circle(Vector2(-1.0, -1.5), 1.5, Color(0.5, 0.5, 0.55))
		draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

	# explosion effects
	for e in main.effects:
		var k := float(e["t"]) / float(e["dur"])
		if e["kind"] == "blast":
			var r: float = float(e["r"]) * (0.4 + 0.7 * k)
			draw_circle(e["pos"], r, Color(1.0, 0.45, 0.15, (1.0 - k) * 0.5))
			draw_circle(e["pos"], r * 0.55, Color(1.0, 0.95, 0.6, (1.0 - k) * 0.85))
		elif e["kind"] == "swing":
			var sc: Vector2 = e["pos"]
			var sa: float = float(e["ang"])
			draw_arc(sc, 17.0, sa - 0.55, sa - 0.55 + 1.1 * k, 7, Color(1.0, 0.97, 0.85, 1.0 - k * 0.6), 2.0)
		elif e["kind"] == "damage":
			# blink destroyed fortification cells red three times
			if int(float(e["t"]) * main.DAMAGE_FLASH_RATE) % 2 == 0:
				for c in e["cells"]:
					var cr := Rect2(c.x * Forts.CELL, c.y * Forts.CELL, Forts.CELL, Forts.CELL)
					draw_rect(cr, Color(1.0, 0.12, 0.10, 0.55))
					draw_rect(cr, Color(1.0, 0.35, 0.28, 0.95), false, 1.0)
		elif e["kind"] == "ember":
			var pp: Vector2 = e["pos"]
			if bool(e.get("landed", false)):
				var cool := clampf(float(e["cool"]) / float(e["cool_dur"]), 0.0, 1.0)
				var col := Color(1.0, 0.62, 0.18).lerp(Color(0.36, 0.34, 0.38), cool)
				col.a = 1.0 - cool * cool
				draw_rect(Rect2(pp.x - 1.5, pp.y - 1.5, 3.0, 3.0), col)
			else:
				draw_rect(Rect2(pp.x - 1.5, pp.y - 1.5, 3.0, 3.0), Color(1.0, 0.78, 0.35, 1.0))
		elif e["kind"] == "snow":
			# flurry kicked up by soldiers ploughing through the cover
			var fp: Vector2 = e["pos"]
			var fs: float = float(e.get("s", 2.0))
			draw_rect(Rect2(fp.x - fs * 0.5, fp.y - fs * 0.5, fs, fs), Color(0.95, 0.98, 1.0, (1.0 - k) * 0.9))
		else:
			var pp: Vector2 = e["pos"]
			draw_rect(Rect2(pp.x - 1.5, pp.y - 1.5, 3.0, 3.0), Color(1.0, 0.8, 0.4, 1.0 - k))

	# December ambience: snowflakes drifting across the whole screen
	for fl in main.snow_flakes:
		var fls: float = fl["s"]
		draw_rect(Rect2(float(fl["x"]), float(fl["y"]), fls, fls), Color(0.95, 0.97, 1.0, 0.7))

	_draw_hearts(w)


func _draw_hearts(w: float) -> void:
	var s := 3.0
	var hw := 7.0 * s
	var gap := 5.0
	var label_w := 22.0
	var group_w := label_w + hw * 3.0 + gap * 2.0
	var group_gap := 30.0
	var x0 := (w - (group_w * 2.0 + group_gap)) * 0.5
	var y0 := 10.0
	var left_player: int = 1 if main.player_on_left(1) else 2
	for slot in [0, 1]:
		var p: int = left_player if slot == 0 else 3 - left_player
		var gx := x0 + float(slot) * (group_w + group_gap)
		draw_string(ThemeDB.fallback_font, Vector2(gx, y0 + 6.0 * s - 2.0), "P%d" % p, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Forts.color_for(p))
		for i in range(3):
			var hx := gx + label_w + float(i) * (hw + gap)
			var filled: bool = i < int(main.lives[p])
			var col := Color(0.96, 0.16, 0.20, 0.95) if filled else Color(0.22, 0.20, 0.26, 0.75)
			for r in range(HEART_ROWS.size()):
				var row: String = HEART_ROWS[r]
				for c in range(row.length()):
					if row[c] == "1":
						draw_rect(Rect2(hx + c * s, y0 + r * s, s, s), col)
