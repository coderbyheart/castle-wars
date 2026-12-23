extends Node
## Regression test: changing the online panel's hair/shirt choice must update
## the character preview (the handler must accept the signal's index argument).

func _ready() -> void:
	_test.call_deferred()

func _test() -> void:
	var game := (load("res://scenes/main.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(game)
	await get_tree().process_frame

	var main: Node = game
	# enter the online start screen panel as the UI would
	main._set_start_mode(true)
	var preview: Node = main.online_preview
	var hair: Node = main.online_hair

	var before: Color = preview.hair_color
	# pick a different palette index through the widget's own API
	var idx: int = hair.get_selected_index()
	hair.set_selected(idx + 1)
	await get_tree().process_frame
	var after: Color = preview.hair_color

	if after == before:
		push_error("preview did not change: %s == %s" % [before, after])
		print("PREVIEW-TEST FAILED")
		get_tree().quit(1)
	else:
		print("PREVIEW-TEST PASSED (hair %s -> %s)" % [before, after])
		get_tree().quit(0)
