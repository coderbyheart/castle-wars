class_name Projectile
extends RefCounted
## One flying munition. Kinematics are integrated by main.gd in small
## sub-steps and checked against the Forts grid and both soldiers.

const BLAST := [30.0, 44.0]   # explosion radius in px: [rocket, cannonball]

var kind := 0       # 0 = rocket (straight line), 1 = cannonball (gravity arc)
var pos := Vector2()
var vel := Vector2()
var shooter := 1
var start := Vector2()
var life := 0.0
var dead := false
# --- spectator-only fields (online): the authoritative explosion arrives as
# an event; locally the shot just freezes at its impact point until then.
var impacted := false
var impact_life := 0.0


func _init(k: int, p: Vector2, v: Vector2, s: int) -> void:
	kind = k
	pos = p
	vel = v
	shooter = s
	start = p


func blast_radius() -> float:
	return float(BLAST[kind])
