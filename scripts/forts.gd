class_name Forts
extends RefCounted
## The destructible pixel world (pure data — rendering happens in main.gd).
##
## One grid cell == one paintable "unit". Neighbouring cells (4-connectivity,
## any owner) form connected components that act as rigid bodies:
##   - a component carried (transitively) by the floor, another resting
##     component, or a soldier stays put — so overhangs and arches are
##     perfectly legal and need no support from below,
##   - an uncarried component falls as a whole, preserving its shape,
##   - a resting component whose centre of mass lies outside the span of
##     its supporting contact cells TOPPLES, pivoting around the edge of
##     its support (corners may crumble when they grind against matter).
## None of this runs during the build phase: while drawing, pixels float.

const CELL := 8          # screen pixels per grid cell
const GW := 160          # grid width  (GW * CELL = 1280)
const GH := 90           # grid height (GH * CELL = 720)
const FLOOR_ROW := 80    # rows >= FLOOR_ROW form the destructible ground
const TOPPLE_STEP := 0.21        # ~12° of toppling rotation per physics pass
const BALANCE_EPS := 0.25        # tolerance beyond the contact span (in cells)
const SNOW_MAX := 4              # deepest decorative snow cover, in screen px per cell

var sol: PackedByteArray       # 1 = solid
var own: PackedByteArray       # 0 = nobody, 1 = player one, 2 = player two
var charge: PackedInt32Array   # build-units paid per painted cell (eraser refunds)
var rock: PackedByteArray      # 1 = indestructible neutral rock cell
var barrel_id: PackedInt32Array  # 0 = none, >0 = oil barrel group id
var snow: PackedByteArray       # December ambience: snow depth (0..SNOW_MAX px) per air cell

# RNG used for the random map layout (boulders + barrels). In online rounds
# the server dictates the seed so both clients generate the identical map;
# locally it is unseeded.
var _rng := RandomNumberGenerator.new()

# scratch buffers reused by every settle() pass
var _comp_of := PackedInt32Array()
var _claims := PackedByteArray()


func _init(rng: RandomNumberGenerator = null) -> void:
	if rng != null:
		_rng = rng
	var n := GW * GH
	sol.resize(n)
	own.resize(n)
	charge.resize(n)
	rock.resize(n)
	barrel_id.resize(n)
	snow.resize(n)
	# The ground is destructible fortification matter too (neutral owner 0).
	for y in range(FLOOR_ROW, GH):
		for x in range(GW):
			sol[y * GW + x] = 1
	_generate_rocks()
	_generate_barrels()


## Spawns 0..3 random large, indestructible boulders sitting on the ground,
## keeping clear of both soldier spawn positions and of each other.
func _generate_rocks() -> void:
	var count := _rng.randi_range(0, 3)
	var placed: Array[Rect2i] = []
	var spawn_reserved: Array[Rect2i] = [
		Rect2i(int(GW * 0.25) - 4, 0, 9, GH),
		Rect2i(int(GW * 0.75) - 4, 0, 9, GH),
	]
	for _i in range(count):
		for _attempt in range(80):
			var half_w := _rng.randi_range(4, 6)     # 9..13 cells wide
			var height := _rng.randi_range(5, 8)     # 5..8 cells tall
			var cx := _rng.randi_range(half_w + 1, GW - half_w - 2)
			var bottom := FLOOR_ROW - 1
			var rect := Rect2i(cx - half_w - 1, bottom - height, half_w * 2 + 3, height + 1)
			var blocked := false
			for r in spawn_reserved:
				if r.intersects(rect):
					blocked = true
					break
			if not blocked:
				for r in placed:
					if r.grow(2).intersects(rect):
						blocked = true
						break
			if blocked:
				continue
			_carve_rock(cx, bottom, half_w, height)
			placed.append(rect)
			break


## Spawns the same random number (0..3) of oil barrels on each side.
## Barrels are 2x3-cell dynamic objects that can fall into ground holes.
func _generate_barrels() -> void:
	var count := _rng.randi_range(0, 3)
	var next_id := 1
	for _b in range(count):
		var left_id := _try_place_barrel(next_id, 0)
		if left_id == 0:
			break
		next_id += 1
		var right_id := _try_place_barrel(next_id, 1)
		if right_id == 0:
			remove_barrel(left_id)
			break
		next_id += 1


func _try_place_barrel(id: int, side: int) -> int:
	var half := GW / 2
	var spawn_reserved: Array[Rect2i] = [
		Rect2i(int(GW * 0.25) - 4, 0, 9, GH),
		Rect2i(int(GW * 0.75) - 4, 0, 9, GH),
	]
	var xmin := 2 if side == 0 else half + 2
	var xmax := half - 3 if side == 0 else GW - 4
	var xs: Array[int] = []
	for cx in range(xmin, xmax + 1):
		xs.append(cx)
	# deterministic shuffle via the (possibly seeded) instance RNG — the
	# global Array.shuffle() would use the per-client random seed
	for i in range(xs.size() - 1, 0, -1):
		var j := _rng.randi_range(0, i)
		var tmp := xs[i]
		xs[i] = xs[j]
		xs[j] = tmp
	for cx in xs:
		var rect := Rect2i(cx, FLOOR_ROW - 3, 2, 3)
		var blocked := false
		for r in spawn_reserved:
			if r.intersects(rect.grow(2)):
				blocked = true
				break
		if blocked:
			continue
		# Keep a one-cell clearance from rocks, other barrels and edges.
		for yy in range(FLOOR_ROW - 4, FLOOR_ROW):
			for xx in range(cx - 1, cx + 3):
				if xx < 0 or xx >= GW or yy < 0:
					continue
				if sol[idx(xx, yy)] == 1:
					blocked = true
					break
			if blocked:
				break
		if blocked:
			continue
		for yy in range(FLOOR_ROW - 3, FLOOR_ROW):
			for xx in range(cx, cx + 2):
				var i := idx(xx, yy)
				sol[i] = 1
				own[i] = 0
				charge[i] = 0
				barrel_id[i] = id
		return id
	return 0


func _carve_rock(cx: int, bottom: int, half_w: int, height: int) -> void:
	for row in range(height):
		var t := float(row) / float(maxi(1, height - 1))   # 0 = base, 1 = top
		var r := int(round(float(half_w) * sqrt(maxf(0.0, 1.0 - t * t))))
		if row == height - 1:
			r = maxi(1, r / 2)
		var shift := 0 if row == 0 or row == height - 1 else _rng.randi_range(-1, 1)
		var y := bottom - row
		for dx in range(-r, r + 1):
			# rough, jagged side edges
			if absi(dx) == r and row > 0 and row < height - 1 and _rng.randf() < 0.35:
				continue
			var x := cx + shift + dx
			if x < 0 or x >= GW or y < 0 or y >= FLOOR_ROW:
				continue
			var i := idx(x, y)
			sol[i] = 1
			own[i] = 0
			charge[i] = 0
			rock[i] = 1


static func color_for(player: int) -> Color:
	return Color(0.29, 0.72, 0.95) if player == 1 else Color(1.0, 0.52, 0.25)


static func idx(x: int, y: int) -> int:
	return y * GW + x


static func in_bounds(x: int, y: int) -> bool:
	return x >= 0 and x < GW and y >= 0 and y < GH


func is_cell_solid(x: int, y: int) -> bool:
	return in_bounds(x, y) and sol[idx(x, y)] == 1


func is_rock_cell(x: int, y: int) -> bool:
	return in_bounds(x, y) and rock[idx(x, y)] == 1


func is_barrel_cell(x: int, y: int) -> bool:
	return in_bounds(x, y) and barrel_id[idx(x, y)] > 0


## Barrel group id at a screen-space point, or 0 when there is none.
@warning_ignore("integer_division")
func barrel_at(px: float, py: float) -> int:
	if px < 0.0 or py < 0.0 or px >= GW * CELL or py >= GH * CELL:
		return 0
	return barrel_id[idx(int(px / CELL), int(py / CELL))]


func barrel_cells_of(id: int) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for i in range(GW * GH):
		if barrel_id[i] == id:
			cells.append(Vector2i(i % GW, i / GW))
	return cells


func barrel_center(id: int) -> Vector2:
	var cells := barrel_cells_of(id)
	if cells.is_empty():
		return Vector2.ZERO
	var sum := Vector2.ZERO
	for c in cells:
		sum += Vector2((c.x + 0.5) * CELL, (c.y + 0.5) * CELL)
	return sum / float(cells.size())


func remove_barrel(id: int) -> void:
	for c in barrel_cells_of(id):
		var i := idx(c.x, c.y)
		sol[i] = 0
		own[i] = 0
		charge[i] = 0
		rock[i] = 0
		barrel_id[i] = 0


func barrel_ids_in_radius(center: Vector2, radius: float) -> Array[int]:
	var ids: Array[int] = []
	var seen := {}
	var rc := int(ceil(radius / CELL)) + 1
	var cxi := int(center.x / CELL)
	var cyi := int(center.y / CELL)
	for y in range(maxi(0, cyi - rc), mini(GH - 1, cyi + rc) + 1):
		for x in range(maxi(0, cxi - rc), mini(GW - 1, cxi + rc) + 1):
			var i := idx(x, y)
			var bid := barrel_id[i]
			if bid <= 0 or seen.has(bid):
				continue
			var cc := Vector2((x + 0.5) * CELL, (y + 0.5) * CELL)
			if cc.distance_to(center) <= radius:
				seen[bid] = true
				ids.append(bid)
	return ids


## True for the static neutral terrain cells in the ground rows. Destroyed
## ground cells are holes (sol == 0); fallen fortification pieces keep their
## player owner and are dynamic even when they end up inside a hole.
@warning_ignore("integer_division")
func _is_ground_idx(i: int) -> bool:
	# Fallen rocks/barrels keep their flags and must never be mistaken for static ground.
	return sol[i] == 1 and rock[i] == 0 and barrel_id[i] == 0 and own[i] == 0 and i / GW >= FLOOR_ROW


## Static neutral ground stays fixed; rocks behave like fortification matter
## (they fall/topple) but keep their indestructible flag while moving.
func _is_static_idx(i: int) -> bool:
	return _is_ground_idx(i)


@warning_ignore("integer_division")
func _is_dynamic_idx(i: int) -> bool:
	return sol[i] == 1 and not _is_static_idx(i)


## Solid test in screen coordinates (includes remaining ground cells).
func is_solid_at(px: float, py: float) -> bool:
	if py >= GH * CELL:
		return true
	if py < 0.0 or px < 0.0 or px >= GW * CELL:
		return false
	return is_cell_solid(int(px / CELL), int(py / CELL))


## Paint one cell for `player`, memorising the build-units it cost.
func paint(x: int, y: int, player: int, unit_cost: int) -> bool:
	if not in_bounds(x, y) or y >= FLOOR_ROW:
		return false
	var i := idx(x, y)
	if sol[i] == 1:
		return false
	sol[i] = 1
	own[i] = player
	charge[i] = unit_cost
	return true


## Erase one cell belonging to `player`. Returns the refunded build-units.
func erase(x: int, y: int, player: int) -> int:
	if not in_bounds(x, y):
		return 0
	var i := idx(x, y)
	if sol[i] == 0 or own[i] != player:
		return 0
	var refund := charge[i]
	clear_cell(x, y)
	return refund


func clear_cell(x: int, y: int) -> void:
	if not in_bounds(x, y):
		return
	var i := idx(x, y)
	if rock[i] == 1 or barrel_id[i] > 0:
		return   # rocks are indestructible; barrels only leave via ignition
	sol[i] = 0
	own[i] = 0
	charge[i] = 0


# ---------------------------------------------------------------------------
# December snow — purely decorative: never serialized, never validated by the
# server, and each client simulates its own little layer.
# ---------------------------------------------------------------------------

## One snowfall pass, run every few seconds while a round is going: the
## existing cover is validated against the current world (snow falls when its
## support is blasted away and is crushed when matter moves into its cell),
## then fresh flakes settle on every exposed top surface — ground,
## fortifications, rocks and barrels alike — each cell gaining up to SNOW_MAX.
func snow_step(gain_chance: float) -> void:
	# validate + fall, bottom rows first so a whole column settles in one pass
	for y in range(GH - 1, -1, -1):
		for x in range(GW):
			var i := y * GW + x
			var d := snow[i]
			if d == 0:
				continue
			if sol[i] == 1:
				snow[i] = 0   # matter moved into the cell — the cover is crushed
				continue
			if y == GH - 1 or sol[i + GW] == 1 or snow[i + GW] > 0:
				continue   # still resting on a surface (or a pile) below
			# support gone: fall to the first free cell above the next surface
			var ny := y + 1
			while ny < GH and sol[ny * GW + x] == 0 and snow[ny * GW + x] == 0:
				ny += 1
			var li := (ny - 1) * GW + x
			if ny < GH and snow[ny * GW + x] > 0:
				# pile onto the existing cover, the overflow stacks on top of it
				var take := mini(SNOW_MAX - snow[ny * GW + x], d)
				snow[ny * GW + x] += take
				d -= take
				if d > 0:
					snow[li] = d
			else:
				snow[li] = d
			snow[i] = 0
	# fresh flakes settle on every exposed top surface
	for y in range(GH):
		for x in range(GW):
			var i := y * GW + x
			if snow[i] >= SNOW_MAX or sol[i] == 1:
				continue
			if y > 0 and sol[i - GW] == 1:
				continue   # roofed over — no flakes settle inside pockets
			if (y == GH - 1 or sol[i + GW] == 1) and randf() < gain_chance:
				snow[i] += 1


## Explosions give off heat: every snow cell in (and just past) the blast
## melts away. The crater slowly whites over again as the snowfall continues.
func melt_snow(center: Vector2, radius: float) -> void:
	var rr := radius + CELL
	var rc := int(ceil(rr / CELL)) + 1
	var cxi := int(center.x / CELL)
	var cyi := int(center.y / CELL)
	for x in range(maxi(0, cxi - rc), mini(GW - 1, cxi + rc) + 1):
		for y in range(maxi(0, cyi - rc), mini(GH - 1, cyi + rc) + 1):
			var i := y * GW + x
			if snow[i] == 0:
				continue
			var dx := (x + 0.5) * CELL - center.x
			var dy := (y + 0.5) * CELL - center.y
			if sqrt(dx * dx + dy * dy) <= rr:
				snow[i] = 0


## A soldier moving through the cover: the snow cells in the foot span are
## shovelled aside and piled up just OUTSIDE the span, so it never lands back
## under the soldier's feet — towards `dir` when walking (ploughing a bank
## along the path), split to both sides when `dir` is 0 (a landing). Piles are
## capped at SNOW_MAX; whatever does not fit is kicked into the air by the
## caller. Returns the displaced depth in px, for the flurry effect.
@warning_ignore("integer_division")
func snow_plough(cx: float, foot_y: float, dir: int) -> int:
	var row := int(foot_y / CELL) - 1
	if row < 0 or row >= GH:
		return 0
	var x0 := maxi(0, int((cx - 9.0) / CELL))
	var x1 := mini(GW - 1, int((cx + 9.0) / CELL))
	var total := 0
	var left_amt := 0
	var right_amt := 0
	for x in range(x0, x1 + 1):
		var i := row * GW + x
		var d := snow[i]
		if d == 0 or sol[i] == 1:
			continue
		snow[i] = 0
		total += d
		if dir == 0:
			# landing: shove both ways evenly
			left_amt += (d + 1) / 2
			right_amt += d - (d + 1) / 2
		elif dir > 0:
			# walking: two thirds heap up ahead of the boots
			left_amt += (d + 1) / 3
			right_amt += d - (d + 1) / 3
		else:
			right_amt += (d + 1) / 3
			left_amt += d - (d + 1) / 3
	if total > 0:
		var rest := _snow_deposit(x0 - 1, row, left_amt)
		_snow_deposit(x0 - 2, row, rest)
		rest = _snow_deposit(x1 + 1, row, right_amt)
		_snow_deposit(x1 + 2, row, rest)
	return total


## Pile `amount` px of snow onto cell (x, row). Returns what did not fit.
func _snow_deposit(x: int, row: int, amount: int) -> int:
	if x < 0 or x >= GW or amount <= 0:
		return amount
	var i := row * GW + x
	if sol[i] == 1:
		return amount
	var take := mini(SNOW_MAX - snow[i], amount)
	if take > 0:
		snow[i] += take
	return amount - take


## Count distinct solid fortification cells crossed by the segment from -> to.
## Cells in `exclude` (used for the target cell itself) are ignored.
func _solid_cells_between(from: Vector2, to: Vector2, exclude := Vector2i(-1, -1)) -> int:
	var dist := from.distance_to(to)
	if dist <= 0.01:
		return 0
	var steps := maxi(1, int(ceil(dist / 0.5)))
	var seen := {}
	var count := 0
	for i in range(steps + 1):
		var t := float(i) / float(steps)
		var p := from.lerp(to, t)
		if p.x < 0.0 or p.x >= GW * CELL or p.y < 0.0 or p.y >= GH * CELL:
			continue
		var cx := int(p.x / CELL)
		var cy := int(p.y / CELL)
		if cx == exclude.x and cy == exclude.y:
			continue
		var ci := cy * GW + cx
		if seen.has(ci):
			continue
		seen[ci] = true
		# Ground is destructible, but (as before) it does not shield or
		# attenuate blasts; only fortification pieces do.
		if sol[ci] == 1 and not _is_ground_idx(ci):
			count += 1
	return count


## Blast radius remaining at `target` after each fortification pixel between
## `center` and `target` halves the blast (50% attenuation per pixel).
func attenuated_radius(center: Vector2, target: Vector2, radius: float) -> float:
	return radius * pow(0.5, _solid_cells_between(center, target))


## Destroy every cell within `radius` screen-pixels of `center`. Solid cells
## between the blast and a target absorb 50% of the blast each, so thick walls
## stop the blast from reaching cells (and soldiers) behind them.
func explode_screen(center: Vector2, radius: float) -> int:
	return explode_screen_cells(center, radius).size()


## Same as `explode_screen`, but returns the cells that were destroyed so the
## caller can highlight the damage.
func explode_screen_cells(center: Vector2, radius: float) -> Array[Vector2i]:
	var to_destroy: Array[Vector2i] = []
	var rc := int(ceil(radius / CELL)) + 1
	var cxi := int(center.x / CELL)
	var cyi := int(center.y / CELL)
	for x in range(cxi - rc, cxi + rc + 1):
		for y in range(cyi - rc, cyi + rc + 1):
			if not in_bounds(x, y):
				continue
			var dx := (x + 0.5) * CELL - center.x
			var dy := (y + 0.5) * CELL - center.y
			var dist := sqrt(dx * dx + dy * dy)
			if dist > radius or sol[idx(x, y)] != 1 or rock[idx(x, y)] == 1 or barrel_id[idx(x, y)] > 0:
				continue
			var target := Vector2((x + 0.5) * CELL, (y + 0.5) * CELL)
			var blockers := _solid_cells_between(center, target, Vector2i(x, y))
			if dist <= radius * pow(0.5, float(blockers)):
				to_destroy.append(Vector2i(x, y))
	var destroyed_cells: Array[Vector2i] = []
	for c in to_destroy:
		clear_cell(c.x, c.y)
		destroyed_cells.append(c)
	return destroyed_cells


## True when a soldier's body covers the cell (x, y).
func _fig_covers(figs: Array, x: int, y: int) -> bool:
	var pt := Vector2((x + 0.5) * CELL, (y + 0.5) * CELL)
	for f in figs:
		if f.supports(pt):
			return true
	return false


## Is the cell at (x, y) a load-bearing contact for component `id`?
@warning_ignore("integer_division")
func _is_contact(x: int, y: int, id: int, resting: PackedByteArray, figs: Array) -> bool:
	if y + 1 >= GH:
		return true
	var j := idx(x, y + 1)
	if sol[j] == 1:
		if _is_static_idx(j):
			return true
		return _comp_of[j] != id and resting[_comp_of[j]] == 1
	return _fig_covers(figs, x, y + 1)


@warning_ignore("integer_division")
func settle(figs: Array) -> bool:
	var moved_any := false
	var n_total := GW * GH
	if _comp_of.size() != n_total:
		_comp_of.resize(n_total)
		_claims.resize(n_total)
	_comp_of.fill(-1)

	# ---- 1. connected components (4-connectivity, any owner) -------------
	# Static ground cells are not part of dynamic rigid bodies; dynamic
	# fortification pieces may however fall into holes in the ground rows.
	var comps: Array = []
	for y0 in range(GH):
		for x0 in range(GW):
			var start := y0 * GW + x0
			if sol[start] == 0 or _is_static_idx(start) or _comp_of[start] != -1:
				continue
			var id := comps.size()
			var stack := [start]
			_comp_of[start] = id
			var cells := PackedInt32Array()
			var sum_x := 0.0
			var bottom := -1
			while stack.size() > 0:
				var i: int = stack.pop_back()
				cells.append(i)
				var cy := i / GW
				var cx := i - cy * GW
				sum_x += cx + 0.5
				if cy > bottom:
					bottom = cy
				if cx > 0 and _is_dynamic_idx(i - 1) and _comp_of[i - 1] == -1:
					_comp_of[i - 1] = id
					stack.append(i - 1)
				if cx < GW - 1 and _is_dynamic_idx(i + 1) and _comp_of[i + 1] == -1:
					_comp_of[i + 1] = id
					stack.append(i + 1)
				if cy > 0 and _is_dynamic_idx(i - GW) and _comp_of[i - GW] == -1:
					_comp_of[i - GW] = id
					stack.append(i - GW)
				if cy < GH - 1 and _is_dynamic_idx(i + GW) and _comp_of[i + GW] == -1:
					_comp_of[i + GW] = id
					stack.append(i + GW)
			comps.append({"id": id, "cells": cells, "com_x": sum_x / cells.size(), "bottom": bottom})
	if comps.is_empty():
		return false

	# ---- 2. what is carried? (floor, resting neighbour, or a soldier) -----
	var resting := PackedByteArray()
	resting.resize(comps.size())
	var changed := true
	while changed:
		changed = false
		for id in comps.size():
			if resting[id] == 1:
				continue
			var cells: PackedInt32Array = comps[id]["cells"]
			var carried := false
			for i in cells:
				var cy := i / GW
				if cy + 1 >= GH:
					carried = true
					break
				var j := i + GW
				if sol[j] == 1:
					if _is_static_idx(j):
						carried = true
						break
					if _comp_of[j] != id and resting[_comp_of[j]] == 1:
						carried = true
						break
				elif _fig_covers(figs, i - cy * GW, cy + 1):
					carried = true
					break
			if carried:
				resting[id] = 1
				changed = true

	# ---- 3. uncarried components fall as rigid bodies ---------------------
	var falling: Array = []
	for id in comps.size():
		if resting[id] == 0:
			falling.append(comps[id])
	if falling.size() > 0:
		falling.sort_custom(func(a, b): return a["bottom"] > b["bottom"])
		for c in falling:
			var cells: PackedInt32Array = c["cells"]
			var cid: int = c["id"]
			var can := true
			for i in cells:
				var cy := i / GW
				if cy + 1 >= GH:
					can = false
					break
				var j := i + GW
				if sol[j] == 1 and (_is_static_idx(j) or _comp_of[j] != _comp_of[i]):
					can = false
					break
			if not can:
				continue
			var ow := PackedByteArray()
			var ch := PackedInt32Array()
			var rk := PackedByteArray()
			var br := PackedInt32Array()
			for i in cells:
				ow.append(own[i])
				ch.append(charge[i])
				rk.append(rock[i])
				br.append(barrel_id[i])
				sol[i] = 0
				own[i] = 0
				charge[i] = 0
				rock[i] = 0
				barrel_id[i] = 0
				_comp_of[i] = -1
			for k in cells.size():
				var j := cells[k] + GW
				sol[j] = 1
				own[j] = ow[k]
				charge[j] = ch[k]
				rock[j] = rk[k]
				barrel_id[j] = br[k]
				_comp_of[j] = cid
			moved_any = true

	# ---- 4. resting components topple when off balance -------------------
	for id in comps.size():
		if resting[id] == 1 and _topple(comps[id], resting, figs):
			moved_any = true
	return moved_any


@warning_ignore("integer_division")
func _topple(c, resting: PackedByteArray, figs: Array) -> bool:
	var cells: PackedInt32Array = c["cells"]
	var id: int = c["id"]
	# support span = columns of the load-bearing contact cells
	var cmin := 1 << 30
	var cmax := -(1 << 30)
	var have_contact := false
	for i in cells:
		var cy := i / GW
		var cx := i - cy * GW
		if _is_contact(cx, cy, id, resting, figs):
			have_contact = true
			if cx < cmin:
				cmin = cx
			if cx > cmax:
				cmax = cx
	if not have_contact:
		return false
	var com_x: float = c["com_x"]
	var span_left := cmin + 0.5 - BALANCE_EPS
	var span_right := cmax + 0.5 + BALANCE_EPS
	var tip := 0
	if com_x > span_right:
		tip = 1      # tip clockwise (fall over to the right)
	elif com_x < span_left:
		tip = -1     # tip counter-clockwise (fall over to the left)
	else:
		return false

	# pivot corner: bottom corner of the extreme contact cell on the tipping side
	var pw := cmax if tip > 0 else cmin
	var py_row := -1
	for i in cells:
		var cy := i / GW
		var cx := i - cy * GW
		if cx == pw and cy > py_row and _is_contact(cx, cy, id, resting, figs):
			py_row = cy
	if py_row < 0:
		return false
	var px := float((pw + 1) * CELL) if tip > 0 else float(pw * CELL)
	var py := float((py_row + 1) * CELL)

	# rotate every cell TOPPLE_STEP radians around the pivot corner
	var ca := cos(TOPPLE_STEP)
	var sa := sin(TOPPLE_STEP)
	var src := PackedInt32Array()
	var dst := PackedInt32Array()
	var keep := PackedByteArray()
	var ideal := PackedVector2Array()
	for i in cells:
		var cy := i / GW
		var cx := i - cy * GW
		var dx := (cx + 0.5) * CELL - px
		var dy := (cy + 0.5) * CELL - py
		var rx: float
		var ry: float
		if tip > 0:
			rx = dx * ca - dy * sa
			ry = dx * sa + dy * ca
		else:
			rx = dx * ca + dy * sa
			ry = -dx * sa + dy * ca
		var vx := px + rx
		var vy := py + ry
		src.append(i)
		dst.append(clampi(floori(vy / CELL), 0, GH - 1) * GW + clampi(floori(vx / CELL), 0, GW - 1))
		ideal.append(Vector2(vx, vy))
		keep.append(1)

	# resolve collisions and aliasing (several cells may rotate into one)
	_claims.fill(0)
	for k in src.size():
		var tx := dst[k] % GW
		var ty := dst[k] / GW
		if _claims[dst[k]] == 1:
			# alias: shove this cell into the nearest free neighbour
			var j := _free_near(dst[k], id, ideal[k], figs)
			if j == -1:
				keep[k] = 0   # nowhere to go — the corner crumbles off
				continue
			dst[k] = j
		else:
			if (sol[dst[k]] == 1 and _comp_of[dst[k]] != id) or _fig_covers(figs, tx, ty):
				return false   # propped against something — it stays leaning there
		_claims[dst[k]] = 1

	# Indestructible rock / unignited barrel cells must never crumble off during
	# alias resolution; if one has nowhere to go, abort the whole rotation.
	for k in src.size():
		if keep[k] == 0 and (rock[src[k]] == 1 or barrel_id[src[k]] > 0):
			return false

	# A rotation that maps the component onto itself is a no-op: the piece is
	# wedged (grid rounding leaves it nowhere to go) even though the balance
	# check still wants it to tip. Treat it as at rest — without this guard
	# the physics would "move" forever and the debris sound would never stop.
	var same_set := true
	for k in src.size():
		if keep[k] == 0 or _claims[src[k]] == 0:
			same_set = false
			break
	if same_set:
		return false

	# commit the rotation
	var ow := PackedByteArray()
	var ch := PackedInt32Array()
	var rk := PackedByteArray()
	var br := PackedInt32Array()
	for k in src.size():
		var i := src[k]
		ow.append(own[i])
		ch.append(charge[i])
		rk.append(rock[i])
		br.append(barrel_id[i])
		sol[i] = 0
		own[i] = 0
		charge[i] = 0
		rock[i] = 0
		barrel_id[i] = 0
		_comp_of[i] = -1
	for k in src.size():
		if keep[k] == 0:
			continue
		var j := dst[k]
		sol[j] = 1
		own[j] = ow[k]
		charge[j] = ch[k]
		rock[j] = rk[k]
		barrel_id[j] = br[k]
		_comp_of[j] = id
	return true


## Nearest unclaimed, unoccupied cell to `j` for a crumble-resolve.
@warning_ignore("integer_division")
func _free_near(j: int, id: int, ideal: Vector2, figs: Array) -> int:
	var jy := j / GW
	var jx := j - jy * GW
	var best := -1
	var best_d := 1.0e12
	for oy in range(-2, 3):
		for ox in range(-2, 3):
			if ox == 0 and oy == 0:
				continue
			var nx := jx + ox
			var ny := jy + oy
			if nx < 0 or nx >= GW or ny < 0 or ny >= GH:
				continue
			var q := ny * GW + nx
			if _claims[q] == 1:
				continue
			if sol[q] == 1 and _comp_of[q] != id:
				continue
			if _fig_covers(figs, nx, ny):
				continue
			var d: float = Vector2((nx + 0.5) * CELL, (ny + 0.5) * CELL).distance_squared_to(ideal)
			if d < best_d:
				best_d = d
				best = q
	if best != -1:
		_claims[best] = 1
	return best


# ---------------------------------------------------------------------------
# online multiplayer: world serialization (see /PROTOCOL.md — "world")
# ---------------------------------------------------------------------------

## The solid grid, bit-packed and base64'd (14400 bits → 1800 bytes).
@warning_ignore("integer_division")
func pack_sol() -> String:
	var n := GW * GH
	var packed := PackedByteArray()
	packed.resize((n + 7) / 8)
	for i in range(n):
		if sol[i] == 1:
			packed[i / 8] = packed[i / 8] | (1 << (i % 8))
	return Marshalls.raw_to_base64(packed)


@warning_ignore("integer_division")
static func unpack_sol(b64: String) -> PackedByteArray:
	var packed := Marshalls.base64_to_raw(b64)
	var n := GW * GH
	var out := PackedByteArray()
	out.resize(n)
	if packed.size() * 8 < n:
		return out
	for i in range(n):
		out[i] = 1 if (packed[i / 8] & (1 << (i % 8))) != 0 else 0
	return out


## Fortification cells owned by `player` (includes fallen pieces).
@warning_ignore("integer_division")
func own_cells(p: int) -> Array:
	var cells := []
	for i in range(GW * GH):
		if own[i] == p:
			cells.append([i % GW, i / GW])
	return cells


@warning_ignore("integer_division")
func rock_cells() -> Array:
	var cells := []
	for i in range(GW * GH):
		if rock[i] == 1:
			cells.append([i % GW, i / GW])
	return cells


## Oil barrel cells as [id, x, y] rows.
@warning_ignore("integer_division")
func barrel_cells() -> Array:
	var cells := []
	for i in range(GW * GH):
		if barrel_id[i] > 0:
			cells.append([barrel_id[i], i % GW, i / GW])
	return cells


## Replace the whole world from a serialized `world` message (authoritative —
## it comes from the active player's client via the server).
func apply_world(w: Dictionary) -> void:
	if w.has("sol"):
		sol = unpack_sol(str(w.sol))
	own.fill(0)
	rock.fill(0)
	barrel_id.fill(0)
	charge.fill(0)
	for key in ["p1", "p2"]:
		if w.has(key) and w[key] is Array:
			var p := 1 if key == "p1" else 2
			for c in w[key]:
				var i := idx(int(c[0]), int(c[1]))
				if i >= 0 and i < GW * GH:
					own[i] = p
					charge[i] = 1
	if w.has("rock") and w.rock is Array:
		for c in w.rock:
			var i := idx(int(c[0]), int(c[1]))
			if i >= 0 and i < GW * GH:
				rock[i] = 1
	if w.has("bar") and w.bar is Array:
		for c in w.bar:
			var i := idx(int(c[1]), int(c[2]))
			if i >= 0 and i < GW * GH:
				barrel_id[i] = int(c[0])
	_comp_of = PackedInt32Array()   # force a settle-scratch rebuild
