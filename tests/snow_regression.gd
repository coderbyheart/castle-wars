extends Node
## Regression test for the December snowfall ambience. The flakes must keep
## drifting down the screen for as long as the match runs — each one settles
## on the first surface it meets, then a fresh flake drifts in overhead.
## They must never wander off the visible screen, which a bad modulo wrap
## once made them do: flakes appeared once at the start of a round, moved
## straight up and out through the top, and were never seen again while the
## snow cover quietly built up below.

const FLAKES := 60
const FRAMES := 420   # ~7 s at 60 fps — the old bug emptied the sky in < 5 s

var errors := 0


func _ready() -> void:
	_test.call_deferred()


func _test() -> void:
	var game := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(game)
	await get_tree().process_frame
	await get_tree().process_frame
	var main: Node = game

	# force the ambience on regardless of the month, with known flakes
	main.snow_month = true
	var flakes: Array = []
	for i in range(FLAKES):
		flakes.append({
			"x": randf() * 1280.0,
			"y": randf() * 720.0,
			"speed": randf_range(24.0, 52.0),
			"amp": randf_range(5.0, 16.0),
			"phase": randf_range(0.4, 1.3),
			"seed": randf() * TAU,
			"s": 1.5,
		})
	# the watched flake: parked just above an open stretch of flat ground, no
	# drift — it must settle there and respawn overhead shortly after
	var ground_col := _open_ground_column(main)
	if ground_col < 0:
		_fail("no open ground column found on this map")
		_finish()
		return
	flakes[0] = {"x": (ground_col + 0.5) * Forts.CELL, "y": 635.0, "speed": 40.0, "amp": 0.0, "phase": 1.0, "seed": 0.0, "s": 1.5}
	main.snow_flakes = flakes

	var settled := false
	for i in range(FRAMES):
		await get_tree().process_frame
		# settling is only provable early: the flake starts 5 px above the
		# ground and could not reach the screen bottom for ~130 frames
		if i < 40 and float(flakes[0]["y"]) < 0.0:
			settled = true
		for fl in flakes:
			var fy: float = fl["y"]
			var fx: float = fl["x"]
			if fy < -20.01 or fy > 724.01 or fx < 0.0 or fx >= 1280.0:
				_fail("flake out of the visible area at frame %d: x=%.1f y=%.1f" % [i, fx, fy])
				if errors > 3:
					break
	if not settled:
		_fail("the flake above the flat ground never settled and respawned overhead")
	_finish()


func _open_ground_column(main: Node) -> int:
	for x in range(4, Forts.GW - 4):
		if main.forts.is_cell_solid(x, Forts.FLOOR_ROW - 1):
			continue
		if main.forts.is_barrel_cell(x, Forts.FLOOR_ROW - 1):
			continue
		if not main.forts.is_cell_solid(x, Forts.FLOOR_ROW):
			continue
		return x
	return -1


func _fail(msg: String) -> void:
	errors += 1
	push_error("SNOW: " + msg)


func _finish() -> void:
	if errors > 0:
		print("SNOW-TEST FAILED — %d" % errors)
		get_tree().quit(1)
	else:
		print("SNOW-TEST PASSED")
		get_tree().quit(0)
