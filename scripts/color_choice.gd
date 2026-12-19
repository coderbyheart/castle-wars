extends Control
## A focusable start-screen selector that cycles through named colors with
## Up/Down. Draws its label and a swatch of the currently selected color.

signal selection_changed(index: int)

var prefix := ""
var options: Array = []
var selected := 0


func setup(prefix_text: String, color_options: Array, initial_index: int) -> void:
	prefix = prefix_text
	options = color_options
	selected = clampi(initial_index, 0, maxi(0, options.size() - 1))
	custom_minimum_size = Vector2(280.0, 36.0)
	focus_mode = Control.FOCUS_ALL
	mouse_filter = Control.MOUSE_FILTER_STOP
	queue_redraw()


func get_selected_index() -> int:
	return selected


func get_selected_color() -> Color:
	return options[selected]["color"]


func set_selected(index: int) -> void:
	if options.is_empty():
		return
	selected = posmod(index, options.size())
	queue_redraw()
	selection_changed.emit(selected)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			grab_focus()
			accept_event()
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
			set_selected(selected - 1)
			accept_event()
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			set_selected(selected + 1)
			accept_event()
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_UP:
			set_selected(selected - 1)
			accept_event()
		elif event.keycode == KEY_DOWN:
			set_selected(selected + 1)
			accept_event()


func _notification(what: int) -> void:
	if what == NOTIFICATION_FOCUS_ENTER or what == NOTIFICATION_FOCUS_EXIT:
		queue_redraw()


func _draw() -> void:
	if options.is_empty():
		return
	var rect := Rect2(Vector2.ZERO, size)
	draw_rect(rect, Color(0.10, 0.11, 0.18, 0.95))
	var focused := has_focus()
	var border_color := Color(1.0, 0.78, 0.30) if focused else Color(0.32, 0.36, 0.50, 0.85)
	draw_rect(rect.grow(-1.0), border_color, false, 2.0 if focused else 1.0)

	var font := ThemeDB.fallback_font
	var font_size := 18
	var option: Dictionary = options[selected]
	var label_text := "%s: %s" % [prefix, str(option["name"])]
	var text_y := (size.y + font.get_ascent(font_size) - font.get_descent(font_size)) * 0.5
	draw_string(font, Vector2(12.0, text_y), label_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.95, 0.96, 1.0))

	var swatch_size := 20.0
	var swatch_pos := Vector2(size.x - swatch_size - 10.0, (size.y - swatch_size) * 0.5)
	var swatch_rect := Rect2(swatch_pos, Vector2(swatch_size, swatch_size))
	draw_rect(swatch_rect, option["color"])
	draw_rect(swatch_rect, Color(1.0, 1.0, 1.0, 0.65), false, 1.0)
