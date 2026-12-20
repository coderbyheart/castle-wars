extends Control
## Draggable circular selector used during the build phase.
## It can show a configurable ring of segments (brush sizes or paint/erase
## mode) and emits the selected value when a segment is tapped.

signal value_chosen(value: int)
signal drag_finished(pos: Vector2)

const OUTER_RADIUS := 108.0
const INNER_RADIUS := 48.0
const HANDLE_SIZE := Vector2(96.0, 24.0)

var kind := "brush"            # "brush" or "tool"
var segments := []             # [{"label": "1x1", "value": 1}, ...]
var selected_value := 1
var _dragging := false
var _drag_offset := Vector2.ZERO
var _pressed_index := -1


func setup(wheel_kind: String, wheel_segments: Array, initial_value: int) -> void:
	kind = wheel_kind
	segments = wheel_segments
	selected_value = initial_value
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	queue_redraw()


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
	var mb := event as InputEventMouseButton
	if mb != null and mb.button_index == MOUSE_BUTTON_LEFT:
		if mb.pressed:
			if get_global_rect().has_point(mb.position):
				var local := mb.position - global_position
				if _handle_rect().has_point(local):
					_dragging = true
					_drag_offset = local
					_pressed_index = -1
					queue_redraw()
				else:
					_press_at(local)
		elif _dragging:
			_dragging = false
			position = _clamp_position(position)
			queue_redraw()
			drag_finished.emit(position)
		elif _pressed_index >= 0:
			_pressed_index = -1
			queue_redraw()
		return
	var mm := event as InputEventMouseMotion
	if mm != null and _dragging:
		position = _clamp_position(mm.position - _drag_offset)
		queue_redraw()


func _press_at(p: Vector2) -> void:
	if segments.is_empty():
		return
	var c := size * 0.5
	var v := p - c
	var d := v.length()
	if d <= INNER_RADIUS or d > OUTER_RADIUS:
		return
	var idx := _segment_at(v.angle())
	_pressed_index = idx
	selected_value = int(segments[idx]["value"])
	value_chosen.emit(selected_value)
	queue_redraw()


func _segment_at(ang: float) -> int:
	var count := segments.size()
	var best := 0
	var best_diff := 1.0e9
	for i in range(count):
		var center_ang := -PI * 0.5 + float(i) * TAU / float(count)
		var diff := absf(wrapf(ang - center_ang, -PI, PI))
		if diff < best_diff:
			best_diff = diff
			best = i
	return best


func cancel() -> void:
	if _dragging:
		_dragging = false
		drag_finished.emit(position)
	_pressed_index = -1
	queue_redraw()


func set_selected_value(value: int) -> void:
	selected_value = value
	queue_redraw()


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
	draw_circle(c, OUTER_RADIUS + 4.0, Color(0.03, 0.05, 0.10, 0.74))
	var count := segments.size()
	for i in range(count):
		var seg: Dictionary = segments[i]
		var center_ang := -PI * 0.5 + float(i) * TAU / float(count)
		var a0 := center_ang - PI / float(count)
		var a1 := center_ang + PI / float(count)
		var selected: bool = int(seg["value"]) == selected_value
		var highlight_col := Color(0.20, 0.55, 0.88, 0.98)
		if kind == "tool" and selected_value == 1:
			highlight_col = Color(0.86, 0.34, 0.25, 0.98)
		var base_col := Color(0.10, 0.14, 0.24, 0.94) if i % 2 == 0 else Color(0.08, 0.11, 0.20, 0.94)
		_draw_wedge(c, a0, a1, highlight_col if selected else base_col)
	for i in range(count):
		var boundary := -PI * 0.5 - PI / float(count) + float(i) * TAU / float(count)
		var d := Vector2(cos(boundary), sin(boundary))
		draw_line(c + d * INNER_RADIUS, c + d * (OUTER_RADIUS - 3.0), Color(0.03, 0.05, 0.10, 0.95), 2.5, true)
	draw_arc(c, OUTER_RADIUS + 2.0, 0.0, TAU, 72, Color(0.38, 0.48, 0.70, 0.95), 2.5, true)

	var label_radius := (INNER_RADIUS + OUTER_RADIUS) * 0.5
	for i in range(count):
		var seg: Dictionary = segments[i]
		var center_ang := -PI * 0.5 + float(i) * TAU / float(count)
		var pos := c + Vector2(cos(center_ang), sin(center_ang)) * label_radius
		var selected: bool = int(seg["value"]) == selected_value
		_draw_text_centered(str(seg["label"]), pos, 12, Color(1.0, 1.0, 1.0) if selected else Color(0.82, 0.87, 0.97, 0.95))

	# centre status circle
	var inner_r := INNER_RADIUS - 3.0
	draw_circle(c, inner_r, Color(0.10, 0.12, 0.22, 0.99))
	draw_arc(c, inner_r, 0.0, TAU, 48, Color(0.55, 0.70, 0.95, 0.95), 2.5, true)
	var caption := "BRUSH" if kind == "brush" else "MODE"
	var current := ""
	for seg in segments:
		if int(seg["value"]) == selected_value:
			current = str(seg["label"])
			break
	_draw_text_centered(caption, c + Vector2(0.0, -8.0), 9, Color(0.78, 0.84, 0.96, 0.9))
	_draw_text_centered(current, c + Vector2(0.0, 8.0), 14, Color(1.0, 1.0, 1.0))
	_draw_handle()
