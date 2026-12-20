extends Control
## Circular right-hand battle action wheel for touch play.
## Five ring segments choose/trigger jump, jetpack, rocket, cannon and
## pickaxe; the centre button fires or swings. Supports multiple
## simultaneous touches, so the jetpack can run while the left pad walks.

signal weapon_chosen(index: int)
signal jump_requested()
signal jet_changed(held: bool)
signal fire_down()
signal fire_up()
signal drag_finished(pos: Vector2)

const OUTER_RADIUS := 116.0
const INNER_RADIUS := 48.0
const HANDLE_SIZE := Vector2(96.0, 24.0)
const SEGMENTS := [
	{"name": "JUMP", "kind": "jump"},
	{"name": "JETPACK", "kind": "jet"},
	{"name": "ROCKET", "kind": "weapon", "weapon": 0},
	{"name": "CANNON", "kind": "weapon", "weapon": 1},
	{"name": "PICKAXE", "kind": "weapon", "weapon": 2},
]

# Source ids: -1 = mouse, >= 0 = raw touch index. Each source is tracked
# independently so releasing one finger never cancels another.
var _sources := {}          # source -> {"kind", "seg", "weapon", "key"}
var _active_counts := {}    # key -> active source count
var _drag_sources := {}     # source -> local press offset while dragging
var _dragging := false
var _selected_weapon := 0
var _jet_active := false
var _fire_active := false
var _jump_active := false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	queue_redraw()


func _handle_rect() -> Rect2:
	return Rect2(size.x * 0.5 - HANDLE_SIZE.x * 0.5, 1.0, HANDLE_SIZE.x, HANDLE_SIZE.y)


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
	var st := event as InputEventScreenTouch
	if st != null:
		if st.pressed:
			if get_global_rect().has_point(st.position):
				_press_source(st.index, st.position - global_position)
		else:
			_end_source(st.index)
		return
	var sd := event as InputEventScreenDrag
	if sd != null:
		_move_source(sd.index, sd.position)
		return
	var mb := event as InputEventMouseButton
	if mb != null and mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			if get_global_rect().has_point(mb.position):
				_press_source(-1, mb.position - global_position)
		else:
			_end_source(-1)
		return
	var mm := event as InputEventMouseMotion
	if mm != null:
		_move_source(-1, mm.position)


func _action_at(local: Vector2) -> Dictionary:
	var c := size * 0.5
	var v := local - c
	var d := v.length()
	if d <= INNER_RADIUS:
		return {"kind": "fire", "seg": -1, "weapon": -1, "key": "fire"}
	if d > OUTER_RADIUS:
		return {}
	var idx := _segment_at(v.angle())
	var seg: Dictionary = SEGMENTS[idx]
	var kind := str(seg["kind"])
	if kind == "weapon":
		var w := int(seg["weapon"])
		return {"kind": "weapon", "seg": idx, "weapon": w, "key": "weapon_%d" % w}
	return {"kind": kind, "seg": idx, "weapon": -1, "key": kind}


func _press_source(source: int, local: Vector2) -> void:
	if _handle_rect().has_point(local):
		_remove_source_action(source)
		_drag_sources[source] = local
		_dragging = true
		queue_redraw()
		return
	if _drag_sources.has(source):
		_drag_sources.erase(source)
		_dragging = not _drag_sources.is_empty()
	var info := _action_at(local)
	if info.is_empty():
		_remove_source_action(source)
	else:
		_set_source_action(source, info)


func _move_source(source: int, global_pos: Vector2) -> void:
	if _drag_sources.has(source):
		position = _clamp_position(global_pos - _drag_sources[source])
		queue_redraw()


func _end_source(source: int) -> void:
	if _drag_sources.has(source):
		_drag_sources.erase(source)
		_dragging = not _drag_sources.is_empty()
		if not _dragging:
			position = _clamp_position(position)
			drag_finished.emit(position)
		queue_redraw()
		return
	_remove_source_action(source)


func _set_source_action(source: int, info: Dictionary) -> void:
	var new_key := str(info.get("key", ""))
	if _sources.has(source) and str(_sources[source]["key"]) == new_key:
		return
	if _sources.has(source):
		_remove_source_action(source)
	if info.is_empty():
		return
	_sources[source] = info
	var c := int(_active_counts.get(new_key, 0))
	_active_counts[new_key] = c + 1
	if c == 0:
		_on_action_pressed(info)
	queue_redraw()


func _remove_source_action(source: int) -> void:
	if not _sources.has(source):
		return
	var info: Dictionary = _sources[source]
	_sources.erase(source)
	var key := str(info["key"])
	var c := int(_active_counts.get(key, 0)) - 1
	if c <= 0:
		_active_counts.erase(key)
		_on_action_released(info)
	else:
		_active_counts[key] = c
	queue_redraw()


func _on_action_pressed(info: Dictionary) -> void:
	match str(info["kind"]):
		"fire":
			_fire_active = true
			fire_down.emit()
		"jet":
			_jet_active = true
			jet_changed.emit(true)
		"jump":
			_jump_active = true
			jump_requested.emit()
		"weapon":
			_selected_weapon = int(info["weapon"])
			weapon_chosen.emit(_selected_weapon)
	queue_redraw()


func _on_action_released(info: Dictionary) -> void:
	match str(info["kind"]):
		"fire":
			_fire_active = false
			fire_up.emit()
		"jet":
			_jet_active = false
			jet_changed.emit(false)
		"jump":
			_jump_active = false
		"weapon":
			pass
	queue_redraw()


func cancel() -> void:
	if not _drag_sources.is_empty():
		_drag_sources.clear()
		_dragging = false
		drag_finished.emit(position)
	for s in _sources.keys():
		_remove_source_action(int(s))
	_sources.clear()
	_active_counts.clear()
	_fire_active = false
	_jet_active = false
	_jump_active = false
	queue_redraw()


func set_selected_weapon(index: int) -> void:
	_selected_weapon = index
	queue_redraw()


func _segment_at(ang: float) -> int:
	var best := 0
	var best_diff := 1.0e9
	for i in range(SEGMENTS.size()):
		var center_ang := -PI * 0.5 + float(i) * TAU / float(SEGMENTS.size())
		var diff := absf(wrapf(ang - center_ang, -PI, PI))
		if diff < best_diff:
			best_diff = diff
			best = i
	return best


func _draw_wedge(center: Vector2, a0: float, a1: float, color: Color) -> void:
	var pts := PackedVector2Array([center])
	var steps := 14
	for i in range(steps + 1):
		var a := lerpf(a0, a1, float(i) / float(steps))
		pts.append(center + Vector2(cos(a), sin(a)) * (OUTER_RADIUS - 3.0))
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
	var dot_col := Color(1.0, 1.0, 1.0, 0.9)
	var cy := r.position.y + r.size.y * 0.5
	for dx in [-20.0, -12.0, -4.0]:
		for dy in [-4.0, 4.0]:
			draw_circle(Vector2(r.position.x + 27.0 + dx, cy + dy), 1.7, dot_col)
	var font := ThemeDB.fallback_font
	var label := "DRAG"
	var tw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	draw_string(font, Vector2(r.position.x + 60.0 - tw * 0.5, cy + 3.2), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Color(0.92, 0.95, 1.0, 0.95))


func _draw() -> void:
	var c := size * 0.5
	var font := ThemeDB.fallback_font

	draw_circle(c, OUTER_RADIUS + 4.0, Color(0.03, 0.05, 0.10, 0.74))
	var count := SEGMENTS.size()
	for i in range(count):
		var seg: Dictionary = SEGMENTS[i]
		var center_ang := -PI * 0.5 + float(i) * TAU / float(count)
		var a0 := center_ang - PI / float(count)
		var a1 := center_ang + PI / float(count)
		var highlight := false
		match str(seg["kind"]):
			"weapon":
				highlight = int(seg["weapon"]) == _selected_weapon
			"jet":
				highlight = _jet_active
			"jump":
				highlight = _jump_active
		var base_col := Color(0.10, 0.14, 0.24, 0.94) if i % 2 == 0 else Color(0.08, 0.11, 0.20, 0.94)
		_draw_wedge(c, a0, a1, Color(0.20, 0.55, 0.88, 0.98) if highlight else base_col)
	for i in range(count):
		var boundary := -PI * 0.5 - PI / float(count) + float(i) * TAU / float(count)
		var d := Vector2(cos(boundary), sin(boundary))
		draw_line(c + d * INNER_RADIUS, c + d * (OUTER_RADIUS - 3.0), Color(0.03, 0.05, 0.10, 0.95), 2.5, true)
	draw_arc(c, OUTER_RADIUS + 2.0, 0.0, TAU, 72, Color(0.38, 0.48, 0.70, 0.95), 2.5, true)

	# segment labels
	var label_radius := (INNER_RADIUS + OUTER_RADIUS) * 0.5
	for i in range(count):
		var seg: Dictionary = SEGMENTS[i]
		var center_ang := -PI * 0.5 + float(i) * TAU / float(count)
		var pos := c + Vector2(cos(center_ang), sin(center_ang)) * label_radius
		var selected := false
		if str(seg["kind"]) == "weapon":
			selected = int(seg["weapon"]) == _selected_weapon
		elif str(seg["kind"]) == "jet":
			selected = _jet_active
		elif str(seg["kind"]) == "jump":
			selected = _jump_active
		_draw_text_centered(str(seg["name"]), pos, 11, Color(1.0, 1.0, 1.0) if selected else Color(0.82, 0.87, 0.97, 0.95))

	# centre fire / swing button
	var center_bg := Color(0.90, 0.46, 0.14, 0.98) if _fire_active else Color(0.10, 0.12, 0.22, 0.99)
	var center_border := Color(1.0, 0.84, 0.45, 1.0) if _fire_active else Color(0.55, 0.70, 0.95, 0.95)
	var inner_r := INNER_RADIUS - 3.0
	draw_circle(c, inner_r, center_bg)
	draw_arc(c, inner_r, 0.0, TAU, 48, center_border, 2.5, true)
	var fire_label := "SWING" if _selected_weapon == 2 else "FIRE"
	var sub_label := "TAP" if _selected_weapon == 2 else "HOLD"
	_draw_text_centered(fire_label, c + Vector2(0.0, -6.0), 15, Color(1.0, 1.0, 1.0))
	_draw_text_centered(sub_label, c + Vector2(0.0, 11.0), 9, Color(0.85, 0.88, 0.96, 0.85))
	_draw_handle()
