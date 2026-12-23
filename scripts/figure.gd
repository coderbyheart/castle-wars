class_name Figure
extends Node2D
## A tiny pixel soldier. All movement is resolved manually against the
## Forts grid — no rigid bodies, no physics engine, pure pixel collisions.
##
## `pos` is the FEET position in screen coordinates (the node's `position`
## is synced from it every frame). Walking sets the facing direction, so a
## soldier can aim, shoot and swing the pickaxe either way.

const BODY_HALF_W := 5.0
const BODY_H := 24.0
const JUMP_SPEED := 380.0   # px/s launch speed — jumps ~48 px ≈ 6 cells high
const JETPACK_FUEL_TIME := 4.0   # seconds of continuous jetpack thrust per turn
const JETPACK_SPEED := 300.0     # px/s upward thrust while the jetpack is firing
const PICK_REACH := 26.0    # px the pickaxe reaches from the soldier's chest
const PICK_CONE_COS := 0.42 # target must lie within ~65° of the aim direction
const PICK_COST := 10.0     # move-budget spent per pickaxe swing
const KNOCKBACK_SPEED := 280.0   # horizontal/radial launch speed from a blast (px/s)
const KNOCKBACK_LIFT := 320.0    # extra upward launch speed from a blast (px/s)
const HURT_DURATION := 2.0       # seconds of hit reaction
const HURT_FLASH_COUNT := 3      # red flashes during a hit reaction

var player := 1
var display_name := ""
var hair_color := Color(0.25, 0.18, 0.12)
var shirt_color := Color(0.29, 0.72, 0.95)
var facing := 1        # +1 right, -1 left
var pos := Vector2()
var vx := 0.0          # horizontal velocity from blast knockback
var vy := 0.0
var aim := 45.0         # elevation in degrees, -85..85 (negative aims downward)
var power := 70.0       # 10..100, drives the cannonball launch speed
var weapon := 0         # 0 = rocket, 1 = cannon, 2 = pickaxe
var moves_left := 0.0   # walking budget for the current turn (px)
var has_fired := false  # already used the weapon this turn?
var active := false
var grounded := true    # feet on solid matter?
var just_jumped := false
var just_landed := false
var jet_fuel := JETPACK_FUEL_TIME   # remaining jetpack fuel in seconds
var jet_active := false             # is the jetpack thrusting this frame?
var hurt_timer := 0.0               # brief post-hit flash timer


static func screen_w() -> float:
	return Forts.GW * Forts.CELL


static func screen_h() -> float:
	return Forts.GH * Forts.CELL


func center() -> Vector2:
	return pos + Vector2(0.0, -BODY_H * 0.5)


func aim_dir() -> Vector2:
	var r := deg_to_rad(aim)
	return Vector2(cos(r) * facing, -sin(r))


func muzzle() -> Vector2:
	return pos + Vector2(0.0, -16.0) + aim_dir() * 14.0


func hit_test(p: Vector2) -> bool:
	return absf(p.x - pos.x) <= 8.0 and p.y >= pos.y - BODY_H - 2.0 and p.y <= pos.y + 3.0


## Can the soldier's body carry solid matter at this point? (support height
## matches the visible head-top, so resting pixels hover right on the hair)
func supports(p: Vector2) -> bool:
	return absf(p.x - pos.x) <= 8.0 and p.y >= pos.y - 28.0 and p.y <= pos.y + 2.0


## Is the soldier's body free of solids if its feet were at (cx, cy)?
func body_free(f: Forts, cx: float, cy: float) -> bool:
	if cx < BODY_HALF_W or cx > screen_w() - BODY_HALF_W:
		return false
	for sx in [-4.0, 0.0, 4.0]:
		for sy in [1.0, 6.0, 12.0, 18.0, 23.0]:
			if f.is_solid_at(cx + sx, cy - sy):
				return false
	return true


## Turn to face `dir` (+1/-1) without moving or spending move budget.
## Returns true when the facing direction actually changed.
func turn(dir: float) -> bool:
	if dir == 0.0:
		return false
	var nd := 1 if dir > 0.0 else -1
	if nd == facing:
		return false
	facing = nd
	return true


## Walk `dist` pixels in `dir` (+1/-1); single-cell ledges are climbed
## automatically — but only while standing on solid ground, so cliffs and
## walls must be jumped over. Returns the distance actually walked.
func walk(dir: float, dist: float, f: Forts) -> float:
	if dir != 0.0:
		facing = 1 if dir > 0.0 else -1
	var remaining := dist
	while remaining > 0.0:
		var s := minf(2.0, remaining)
		var cx := clampf(pos.x + dir * s, BODY_HALF_W, screen_w() - BODY_HALF_W)
		if body_free(f, cx, pos.y):
			pos.x = cx
			remaining -= s
		elif grounded:
			var climbed := false
			for lift in [4.0, 8.0]:
				if body_free(f, cx, pos.y - lift):
					pos.y -= lift
					pos.x = cx
					remaining -= s
					climbed = true
					break
			if not climbed:
				break
		else:
			break
	return dist - remaining


## Hold-to-fly jetpack. It only fires while `held` and fuel remains, draining
## JETPACK_FUEL_TIME over the course of four seconds of continuous use.
func use_jetpack(held: bool, dt: float) -> bool:
	if not held or jet_fuel <= 0.0:
		jet_active = false
		return false
	jet_active = true
	jet_fuel = maxf(0.0, jet_fuel - dt)
	vy = -JETPACK_SPEED
	grounded = false
	return true


## Jump straight up (≈6 cells). Only possible while standing on matter —
## this is how a soldier leaves its own fortification.
func try_jump(f: Forts) -> bool:
	if not grounded:
		return false
	if not (f.is_solid_at(pos.x - 4.0, pos.y + 0.2) or f.is_solid_at(pos.x, pos.y + 0.2) or f.is_solid_at(pos.x + 4.0, pos.y + 0.2)):
		return false
	vy = -JUMP_SPEED
	grounded = false
	just_jumped = true
	return true


## Throw the soldier in a blast/impact direction, like a hit oil barrel.
func knockback(push: Vector2) -> void:
	var dir := push.normalized() if push.length() > 0.001 else Vector2(0.0, -1.0)
	# A near-vertical hit still gets a sideways shove so the soldier visibly
	# tumbles off rather than just popping straight up.
	if absf(dir.x) < 0.15:
		dir.x = randf_range(0.35, 0.8) * (1.0 if randf() < 0.5 else -1.0)
		dir = dir.normalized()
	vx = dir.x * KNOCKBACK_SPEED
	vy = minf(dir.y * KNOCKBACK_SPEED, 0.0) - KNOCKBACK_LIFT
	grounded = false
	jet_active = false


## Throw the soldier away from an explosion centre.
func knockback_from(origin: Vector2) -> void:
	knockback(center() - origin)


## The fortification cell the pickaxe would break right now: the solid cell
## (any owner) within PICK_REACH of the chest that best matches the aim
## direction. Returns (-1, -1) when the swing would hit nothing.
@warning_ignore("integer_division")
func pick_cell(f: Forts) -> Vector2i:
	var origin := Vector2(pos.x, pos.y - 12.0)
	var d := aim_dir()
	var best := Vector2i(-1, -1)
	var best_dot := PICK_CONE_COS
	var best_dist := 1.0e9
	var y0 := maxi(0, int((origin.y - PICK_REACH) / Forts.CELL))
	var y1 := mini(Forts.GH - 1, int((origin.y + PICK_REACH) / Forts.CELL))
	var x0 := maxi(0, int((origin.x - PICK_REACH) / Forts.CELL))
	var x1 := mini(Forts.GW - 1, int((origin.x + PICK_REACH) / Forts.CELL))
	for y in range(y0, y1 + 1):
		for x in range(x0, x1 + 1):
			if not f.is_cell_solid(x, y) or f.is_rock_cell(x, y) or f.is_barrel_cell(x, y):
				continue
			var cc := Vector2((x + 0.5) * Forts.CELL, (y + 0.5) * Forts.CELL)
			var to := cc - origin
			var dist := to.length()
			if dist > PICK_REACH:
				continue
			var dot := 1.0 if dist < 0.5 else to.dot(d) / dist
			if dot < PICK_CONE_COS:
				continue
			var better := false
			if dot > best_dot + 0.0001:
				better = true
			elif absf(dot - best_dot) <= 0.0001 and dist < best_dist:
				better = true
			if better:
				best_dot = dot
				best_dist = dist
				best = Vector2i(x, y)
	return best


## Gravity with pixel-perfect landing (no tunneling through thin floors)
## and a ceiling check so roofs stop an ascending soldier dead.
@warning_ignore("integer_division")
func gravitate(dt: float, f: Forts) -> void:
	var was_air := not grounded
	grounded = false
	# horizontal knockback with wall bounces
	if absf(vx) > 0.01:
		var rem_x := absf(vx) * dt
		var dir_x := signf(vx)
		while rem_x > 0.0:
			var sx := minf(2.0, rem_x)
			rem_x -= sx
			var nx := pos.x + dir_x * sx
			if body_free(f, nx, pos.y):
				pos.x = nx
			else:
				vx = -vx * 0.35
				if absf(vx) < 30.0:
					vx = 0.0
				break
	vy += 1500.0 * dt
	vy = minf(vy, 1200.0)
	var rem := absf(vy) * dt
	while rem > 0.0:
		var s := minf(2.0, rem)
		rem -= s
		if vy >= 0.0:
			var ny := pos.y + s
			if f.is_solid_at(pos.x - 4.0, ny + 0.1) or f.is_solid_at(pos.x, ny + 0.1) or f.is_solid_at(pos.x + 4.0, ny + 0.1):
				var fast := vy > 250.0
				pos.y = float(int((ny + 0.1) / Forts.CELL) * Forts.CELL)
				vy = 0.0
				grounded = true
				# ground friction bleeds off horizontal knockback
				vx *= 0.7
				if absf(vx) < 20.0:
					vx = 0.0
				if was_air and fast:
					just_landed = true
				return
			pos.y = ny
		else:
			var ny := pos.y - s
			if f.is_solid_at(pos.x - 4.0, ny - 28.0) or f.is_solid_at(pos.x, ny - 28.0) or f.is_solid_at(pos.x + 4.0, ny - 28.0):
				vy = 0.0
				return
			pos.y = ny


func is_hurt_flashing() -> bool:
	if hurt_timer <= 0.0:
		return false
	var elapsed := clampf((HURT_DURATION - hurt_timer) / HURT_DURATION, 0.0, 0.9999)
	return int(elapsed * float(HURT_FLASH_COUNT * 2)) % 2 == 0


# ---------------------------------------------------------------------------
# online multiplayer: (de)serialization (see /PROTOCOL.md — "figs")
# ---------------------------------------------------------------------------

## Full soldier state — used by the `world` messages at turn boundaries.
func to_dict() -> Dictionary:
	return {
		"p": [pos.x, pos.y],
		"v": [vx, vy],
		"aim": aim,
		"pw": power,
		"wp": weapon,
		"fc": facing,
		"mv": moves_left,
		"fired": has_fired,
		"jet": jet_active,
		"jf": jet_fuel,
		"hurt": hurt_timer,
		"vis": visible,
		"grnd": grounded,
	}


## Hard-apply a `world`-style state dict (teleports the soldier).
func from_dict(d: Dictionary) -> void:
	pos = Vector2(float(d.p[0]), float(d.p[1]))
	position = pos
	vx = float(d.v[0])
	vy = float(d.v[1])
	aim = float(d.aim)
	power = float(d.pw)
	weapon = int(d.wp)
	facing = int(d.fc)
	moves_left = float(d.mv)
	has_fired = bool(d.fired)
	jet_active = bool(d.jet)
	jet_fuel = float(d.jf)
	hurt_timer = float(d.hurt)
	visible = bool(d.vis)
	grounded = bool(d.grnd)


## Apply a high-frequency transient snapshot. Movement is *eased* toward the
## reported position so the spectator's view stays smooth; physics-ish values
## (velocity, budget, aim…) are taken verbatim from the active player.
func apply_transient(d: Dictionary, ease_factor: float) -> void:
	var target := Vector2(float(d.p[0]), float(d.p[1]))
	pos = pos.lerp(target, ease_factor)
	position = pos
	vx = float(d.v[0])
	vy = float(d.v[1])
	aim = float(d.aim)
	power = float(d.pw)
	weapon = int(d.wp)
	facing = int(d.fc)
	moves_left = float(d.mv)
	has_fired = bool(d.fired)
	jet_active = bool(d.jet)
	jet_fuel = float(d.jf)
	if d.has("hurt"):
		hurt_timer = float(d.hurt)
	if d.has("vis"):
		visible = bool(d.vis)


func _process(dt: float) -> void:
	if hurt_timer > 0.0:
		hurt_timer = maxf(0.0, hurt_timer - dt)
	position = pos
	queue_redraw()


func _draw() -> void:
	var flashing := is_hurt_flashing()
	var hurt_col := Color(1.0, 0.25, 0.22)
	var col := hurt_col if flashing else shirt_color
	var skin := hurt_col if flashing else Color(0.98, 0.80, 0.62)
	var hair_draw := hurt_col if flashing else hair_color
	var dark := hurt_col if flashing else Color(0.12, 0.12, 0.16)
	# legs
	draw_rect(Rect2(-4.0, -8.0, 3.0, 8.0), dark)
	draw_rect(Rect2(1.0, -8.0, 3.0, 8.0), dark)
	# torso + belt
	draw_rect(Rect2(-5.0, -18.0, 10.0, 10.0), col)
	draw_rect(Rect2(-5.0, -10.0, 10.0, 1.0), Color(0.08, 0.08, 0.08) if not flashing else hurt_col)
	# head + hair + eye
	draw_rect(Rect2(-4.0, -26.0, 8.0, 8.0), skin)
	draw_rect(Rect2(-4.0, -28.0, 8.0, 3.0), hair_draw)
	var ex := 2.0 if facing > 0 else -3.0
	draw_rect(Rect2(ex, -22.0, 2.0, 2.0), Color(0.05, 0.05, 0.08))
	# weapon barrel, pointing along the aim direction
	var sh := Vector2(0.0, -14.0)
	draw_line(sh, sh + aim_dir() * 13.0, dark, 3.0)
	if active:
		draw_circle(sh + aim_dir() * 14.0, 1.5, Color(1.0, 0.9, 0.4))
	# name tag
	var tag := display_name if not display_name.is_empty() else "P%d" % player
	var tag_w := ThemeDB.fallback_font.get_string_size(tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
	draw_string(ThemeDB.fallback_font, Vector2(-tag_w * 0.5, -34.0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Color(1.0, 1.0, 1.0, 0.8))
