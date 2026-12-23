extends Node
## Layout regression test: on the start screen — in LOCAL and ONLINE mode —
## every visible control (buttons, name fields, color choices) must fit fully
## inside the 1280×720 window.

const W := 1280.0
const H := 720.0

func _ready() -> void:
	_test.call_deferred()

func _test() -> void:
	var game := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(game)
	await get_tree().process_frame
	await get_tree().process_frame
	var main: Node = game

	var bad := 0

	# LOCAL mode (default start screen)
	main._set_start_mode(false)
	await get_tree().process_frame
	bad += _check_mode(main, "local")

	# ONLINE mode with all the extra rows visible
	Online.saved_session = {"sessionId": "AAAAAA", "token": "T", "player": 1}   # show REJOIN
	main._set_start_mode(true)
	await get_tree().process_frame
	bad += _check_mode(main, "online")
	# simulate a created session (3-line status text — the tallest state)
	main._on_online_session_created("ABCDEF")
	await get_tree().process_frame
	bad += _check_mode(main, "online+session")

	if bad > 0:
		push_error("LAYOUT-TEST FAILED — %d control(s) outside the window" % bad)
		print("LAYOUT-TEST FAILED")
		get_tree().quit(1)
	else:
		print("LAYOUT-TEST PASSED")
		get_tree().quit(0)

func _check_mode(main: Node, mode: String) -> int:
	var bad := 0
	var stack: Array = [main]
	while not stack.is_empty():
		var c = stack.pop_back()
		if c is Control and c.is_visible_in_tree() and not c is CanvasLayer:
			var r: Rect2 = (c as Control).get_global_rect()
			if r.position.y + r.size.y > H or r.position.x + r.size.x > W or r.position.y < 0.0:
				var name: String = str(c.text).substr(0, 40) if c is Label else str(c.name)
				push_error("%s: control '%s' out of bounds: %s" % [mode, name, r])
				bad += 1
		for child in c.get_children():
			stack.push_back(child)
	print("layout[%s]: %d out-of-bounds controls" % [mode, bad])
	return bad
