extends Control
## Draws a live, enlarged preview of a player's soldier for the start screen,
## with the player's name above it.

var player := 1
var display_name := ""
var hair_color := Color(0.25, 0.18, 0.12)
var shirt_color := Color(0.29, 0.72, 0.95)
var facing := 1


func setup(player_num: int, name_text: String, hair: Color, shirt: Color, facing_dir: int) -> void:
	player = player_num
	display_name = name_text
	hair_color = hair
	shirt_color = shirt
	facing = facing_dir
	custom_minimum_size = Vector2(108.0, 128.0)
	size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	queue_redraw()


func set_display_name(name_text: String) -> void:
	display_name = name_text
	queue_redraw()


func set_colors(hair: Color, shirt: Color) -> void:
	hair_color = hair
	shirt_color = shirt
	queue_redraw()


func _fit_name(font: Font, text: String, font_size: int, max_width: float) -> String:
	if font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= max_width:
		return text
	var shortened := text
	while not shortened.is_empty():
		shortened = shortened.left(shortened.length() - 1)
		var candidate := shortened + "…"
		if font.get_string_size(candidate, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= max_width:
			return candidate
	return ""


func _draw() -> void:
	var rect := Rect2(Vector2.ZERO, size)
	draw_rect(rect, Color(0.06, 0.07, 0.12, 0.85))
	draw_rect(rect.grow(-1.0), Color(0.25, 0.28, 0.38, 0.85), false, 1.0)

	# Name above the character.
	var font := ThemeDB.fallback_font
	var name_size := 13
	var tag := display_name if not display_name.is_empty() else "P%d" % player
	tag = _fit_name(font, tag, name_size, size.x - 6.0)
	if not tag.is_empty():
		var tag_w := font.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1, name_size).x
		draw_string(font, Vector2((size.x - tag_w) * 0.5, 17.0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, name_size, Color(1.0, 1.0, 1.0, 0.92))

	# Enlarged soldier matching Figure._draw, standing above the bottom edge.
	var skin := Color(0.98, 0.80, 0.62)
	var dark := Color(0.12, 0.12, 0.16)
	var scale := 3.0
	var origin := Vector2(size.x * 0.5, size.y - 8.0)
	draw_set_transform(origin, 0.0, Vector2(scale, scale))
	# legs
	draw_rect(Rect2(-4.0, -8.0, 3.0, 8.0), dark)
	draw_rect(Rect2(1.0, -8.0, 3.0, 8.0), dark)
	# torso + belt (T-shirt color)
	draw_rect(Rect2(-5.0, -18.0, 10.0, 10.0), shirt_color)
	draw_rect(Rect2(-5.0, -10.0, 10.0, 1.0), Color(0.08, 0.08, 0.08))
	# head + hair + eye
	draw_rect(Rect2(-4.0, -26.0, 8.0, 8.0), skin)
	draw_rect(Rect2(-4.0, -28.0, 8.0, 3.0), hair_color)
	var eye_x := 2.0 if facing > 0 else -3.0
	draw_rect(Rect2(eye_x, -22.0, 2.0, 2.0), Color(0.05, 0.05, 0.08))
	# weapon barrel
	var r := deg_to_rad(45.0)
	var aim_dir := Vector2(cos(r) * facing, -sin(r))
	var shoulder := Vector2(0.0, -14.0)
	draw_line(shoulder, shoulder + aim_dir * 13.0, dark, 3.0)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
