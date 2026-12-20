extends Control
## Circular left-hand battle control for touch play.
## Four wedges: left/right walk, up/down aim. Two round buttons on the
## outer edge adjust cannon power.

signal hold_changed(action: String, value: bool)
signal drag_finished(pos: Vector2)

const PAD_RADIUS := 104.0
const HUB_RADIUS := 34.0
const POWER_RADIUS := 28.0
const POWER_OFFSET_Y := 56.0
const HANDLE_SIZE := Vector2(96.0, 24.0)
const PAD_SECTORS := [
	{"a0": -135.0, "a1": -45.0, "action": "aim_up"},
	{"a0": -45.0, "a1": 45.0, "action": "right"},
	{"a0": 45.0, "a1": 135.0, "action": "aim_down"},
	{"a0": 135.0, "a1": 225.0, "action": "left"},
]

var _active := ""
var _dragging := false
var _drag_offset := Vector2.ZERO
var _pad_center := Vector2.ZERO
var _power_up_center := Vector2.ZERO
var _power_down_center := Vector2.ZERO


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layout()
	queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_layout()
		queue_redraw()


func _layout() -> void:
	_pad_center = Vector2(size.x - PAD_RADIUS - 8.0, size.y * 0.52)
	_power_up_center = Vector2(40.0, _pad_center.y - POWER_OFFSET_Y)
	_power_down_center = Vector2(40.0, _pad_center.y + POWER_OFFSET_Y)


func _handle_rect() -> Rect2:
	return Rect2(_pad_center.x - HANDLE_SIZE.x * 0.5, 1.0, HANDLE_SIZE.x, HANDLE_SIZE.y)


func _clamp_position(pos: Vector2) -> Vector2:
	var bounds := Vector2(1280.0, 720.0)
	if get_parent() is Control:
		bounds = (get_parent() as Control).size
	return Vector2(
		clampf(pos.x, 0.0, maxf(0.0, bounds.x - size.x)),
		clampf(pos.y, 0.0, maxf(0.0, bounds.y - size.y)))


func _input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	var mb := event as InputEventMouseButton
	if mb != null and mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			if get_global_rect().has_point(mb.position):
				var local := mb.position - global_position
				if _handle_rect().has_point(local):
					_release()
					_dragging = true
					_drag_offset = local
					queue_redraw()
				else:
					_press_at(local)
		elif _dragging:
			_dragging = false
			position = _clamp_position(position)
			queue_redraw()
			drag_finished.emit(position)
		elif _active != "":
			_release()
		return
	var mm := event as InputEventMouseMotion
	if mm == null:
		return
	if _dragging:
		position = _clamp_position(mm.position - _drag_offset)
		queue_redraw()
	elif _active != "" and _is_pad_action(_active):
		_update_drag(mm.position - global_position)


func _press_at(p: Vector2) -> void:
	if p.distance_to(_power_up_center) <= POWER_RADIUS:
		_set_active("power_up")
	elif p.distance_to(_power_down_center) <= POWER_RADIUS:
		_set_active("power_down")
	elif p.distance_to(_pad_center) <= PAD_RADIUS:
		_set_active(_sector_at(p))


func _sector_at(p: Vector2) -> String:
	var v := p - _pad_center
	if v.length() < HUB_RADIUS:
		return ""
	var ang := rad_to_deg(v.angle())
	if ang >= -135.0 and ang < -45.0:
		return "aim_up"
	if ang >= -45.0 and ang < 45.0:
		return "right"
	if ang >= 45.0 and ang < 135.0:
		return "aim_down"
	return "left"


func _update_drag(p: Vector2) -> void:
	var d := p.distance_to(_pad_center)
	if d > PAD_RADIUS * 1.3:
		return   # keep the current direction while dragging past the rim
	var act := _sector_at(p)
	if act != "":
		_set_active(act)


func _is_pad_action(act: String) -> bool:
	return act == "left" or act == "right" or act == "aim_up" or act == "aim_down"


func _set_active(act: String) -> void:
	if act == _active:
		return
	if _active != "":
		hold_changed.emit(_active, false)
	_active = act
	if _active != "":
		hold_changed.emit(_active, true)
	queue_redraw()


func _release() -> void:
	_set_active("")


func cancel() -> void:
	if _dragging:
		_dragging = false
		drag_finished.emit(position)
	if _active != "":
		hold_changed.emit(_active, false)
		_active = ""
		queue_redraw()


func _draw_wedge(a0: float, a1: float, color: Color) -> void:
	var pts := PackedVector2Array([_pad_center])
	var steps := 12
	for i in range(steps + 1):
		var a := lerpf(a0, a1, float(i) / float(steps))
		pts.append(_pad_center + Vector2(cos(a), sin(a)) * (PAD_RADIUS - 3.0))
	draw_colored_polygon(pts, color)


func _draw_triangle(center: Vector2, dir: Vector2, size: float, color: Color) -> void:
	var perp := Vector2(-dir.y, dir.x)
	var pts := PackedVector2Array([
		center + dir * size,
		center - dir * size * 0.65 + perp * size * 0.75,
		center - dir * size * 0.65 - perp * size * 0.75,
	])
	draw_colored_polygon(pts, color)


func _draw_text_centered(text: String, center: Vector2, font_size: int, color: Color) -> void:
	var font := ThemeDB.fallback_font
	var tw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var y := center.y + (font.get_ascent(font_size) - font.get_descent(font_size)) * 0.5
	draw_string(font, Vector2(center.x - tw * 0.5, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)


func _draw_handle() -> void:
	var r := _handle_rect()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.92, 0.50, 0.15, 0.96) if _dragging else Color(0.11, 0.14, 0.24, 0.94)
	sb.border_color = Color(1.0, 0.84, 0.45, 1.0) if _dragging else Color(0.42, 0.52, 0.75, 0.95)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(12)
	draw_style_box(sb, r)
	# grip dots
	var dot_col := Color(1.0, 1.0, 1.0, 0.9)
	var cy := r.position.y + r.size.y * 0.5
	for dx in [-20.0, -12.0, -4.0]:
		for dy in [-4.0, 4.0]:
			draw_circle(Vector2(r.position.x + 27.0 + dx, cy + dy), 1.7, dot_col)
	# label
	var font := ThemeDB.fallback_font
	var label := "DRAG"
	var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	draw_string(font, Vector2(r.position.x + 60.0 - tw * 0.5, cy + 3.2), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Color(0.92, 0.95, 1.0, 0.95))


func _draw_power_button(center: Vector2, label: String, active: bool) -> void:
	var bg := Color(0.92, 0.50, 0.15, 0.98) if active else Color(0.17, 0.13, 0.10, 0.94)
	var border := Color(1.0, 0.84, 0.45, 1.0) if active else Color(0.78, 0.52, 0.24, 0.95)
	draw_circle(center, POWER_RADIUS, bg)
	draw_arc(center, POWER_RADIUS - 1.0, 0.0, TAU, 32, border, 2.0, true)
	_draw_text_centered(label, center, 10, Color(1.0, 0.96, 0.88))


func _draw() -> void:
	if _pad_center == Vector2.ZERO:
		_layout()

	_draw_power_button(_power_up_center, "PWR +", _active == "power_up")
	_draw_power_button(_power_down_center, "PWR -", _active == "power_down")

	# circular directional pad
	draw_circle(_pad_center, PAD_RADIUS + 4.0, Color(0.03, 0.05, 0.10, 0.78))
	var base_col := Color(0.10, 0.14, 0.24, 0.94)
	var active_col := Color(0.20, 0.55, 0.88, 0.98)
	for s in PAD_SECTORS:
		var active: bool = _active == s["action"]
		_draw_wedge(deg_to_rad(float(s["a0"])), deg_to_rad(float(s["a1"])), active_col if active else base_col)
	for boundary in [-135.0, -45.0, 45.0, 135.0]:
		var d := Vector2(cos(deg_to_rad(boundary)), sin(deg_to_rad(boundary)))
		draw_line(_pad_center + d * HUB_RADIUS, _pad_center + d * (PAD_RADIUS - 3.0), Color(0.03, 0.05, 0.10, 0.95), 2.5, true)
	draw_arc(_pad_center, PAD_RADIUS + 2.0, 0.0, TAU, 64, Color(0.38, 0.48, 0.70, 0.95), 2.5, true)

	# center hub
	draw_circle(_pad_center, HUB_RADIUS, Color(0.05, 0.07, 0.13, 0.98))
	draw_arc(_pad_center, HUB_RADIUS, 0.0, TAU, 40, Color(0.28, 0.36, 0.55, 0.95), 2.0, true)
	_draw_text_centered("MOVE", _pad_center + Vector2(0.0, -7.0), 9, Color(0.72, 0.80, 0.95, 0.9))
	_draw_text_centered("AIM", _pad_center + Vector2(0.0, 7.0), 9, Color(0.72, 0.80, 0.95, 0.9))

	var glyph_col := Color(0.95, 0.97, 1.0)
	var label_col := Color(0.80, 0.86, 0.97, 0.92)
	# up / down: aim
	_draw_triangle(_pad_center + Vector2(0.0, -76.0), Vector2(0.0, -1.0), 10.0, glyph_col)
	_draw_text_centered("AIM", _pad_center + Vector2(0.0, -52.0), 11, label_col)
	_draw_triangle(_pad_center + Vector2(0.0, 76.0), Vector2(0.0, 1.0), 10.0, glyph_col)
	_draw_text_centered("AIM", _pad_center + Vector2(0.0, 52.0), 11, label_col)
	# left / right: walk
	_draw_triangle(_pad_center + Vector2(-82.0, 0.0), Vector2(-1.0, 0.0), 9.0, glyph_col)
	_draw_text_centered("MOVE", _pad_center + Vector2(-59.0, 0.0), 9, label_col)
	_draw_triangle(_pad_center + Vector2(82.0, 0.0), Vector2(1.0, 0.0), 9.0, glyph_col)
	_draw_text_centered("MOVE", _pad_center + Vector2(59.0, 0.0), 9, label_col)
	_draw_handle()
