class_name Sfx
extends Node
## Tiny procedural retro sound engine. Every effect is synthesised at startup
## into a 16-bit mono AudioStreamWAV — the game ships with no audio assets.
## A small pool of AudioStreamPlayer voices allows overlapping playback.

const RATE := 22050      # sample rate (Hz)
const VOICES := 10       # simultaneous sounds
const MASTER_DB := -2.0  # global trim

var streams := {}        # name -> AudioStreamWAV
var _players: Array = []
var _next := 0
var _last_ms := {}       # name -> last time played (rate limiting)
var _loops := {}         # loop key -> AudioStreamPlayer (continuous sounds)


func _ready() -> void:
	for i in range(VOICES):
		var p := AudioStreamPlayer.new()
		add_child(p)
		_players.append(p)
	_build()


## Play a named effect. `min_gap_ms` throttles rapid repeats of noisy sounds.
func play(sound: String, vol_db := 0.0, pitch := 1.0, min_gap_ms := 0) -> void:
	if not streams.has(sound):
		return
	var now := int(Time.get_ticks_msec())
	if min_gap_ms > 0 and now - int(_last_ms.get(sound, -1000000)) < min_gap_ms:
		return
	_last_ms[sound] = now
	var p: AudioStreamPlayer = _players[_next]
	_next = (_next + 1) % VOICES
	p.stream = streams[sound]
	p.volume_db = vol_db + MASTER_DB
	p.pitch_scale = pitch
	p.play()


## Start (or retune) a continuous looping effect identified by `key`.
func start_loop(key: String, sound: String, vol_db := 0.0, pitch := 1.0) -> void:
	if not streams.has(sound):
		return
	var p: AudioStreamPlayer
	if _loops.has(key):
		p = _loops[key]
	else:
		p = AudioStreamPlayer.new()
		add_child(p)
		_loops[key] = p
	if p.stream != streams[sound]:
		p.stream = streams[sound]
		p.play()
	p.volume_db = vol_db + MASTER_DB
	p.pitch_scale = pitch
	if not p.playing:
		p.play()


## Adjust the pitch of a running loop without restarting it.
func set_loop_pitch(key: String, pitch: float) -> void:
	if _loops.has(key):
		_loops[key].pitch_scale = pitch


func stop_loop(key: String) -> void:
	if _loops.has(key):
		_loops[key].stop()


# ---------------------------------------------------------------------------
# synthesis primitives
# ---------------------------------------------------------------------------
## Oscillator with exponential pitch sweep f0 -> f1.
## wave: 0 square, 1 triangle, 2 sine, 3 saw.
func _tone(dur: float, f0: float, f1: float, wave: int, vol: float, decay := 1.4, attack := 0.004) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var phase := 0.0
	var att_n := maxf(1.0, attack * RATE)
	for i in range(n):
		var k := float(i) / float(n)
		var f := f0 * pow(f1 / f0, k)
		phase += f / float(RATE)
		phase -= floorf(phase)
		var v := 0.0
		if wave == 0:
			v = 1.0 if phase < 0.5 else -1.0
		elif wave == 1:
			v = 4.0 * absf(phase - 0.5) - 1.0
		elif wave == 2:
			v = sin(phase * TAU)
		else:
			v = phase * 2.0 - 1.0
		var env := pow(1.0 - k, decay)
		if i < att_n:
			env *= float(i) / att_n
		out[i] = v * env * vol
	return out


## Decaying noise burst. `smooth` 1.0 = raw white noise, lower = muffled.
func _noise(dur: float, vol: float, decay := 2.0, smooth := 1.0, attack := 0.002) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var lp := 0.0
	var att_n := maxf(1.0, attack * RATE)
	for i in range(n):
		var k := float(i) / float(n)
		lp += ((randf() * 2.0 - 1.0) - lp) * smooth
		var env := pow(1.0 - k, decay)
		if i < att_n:
			env *= float(i) / att_n
		out[i] = lp * env * vol
	return out


## Adds `b` onto `a` starting at `at_sec` (extending `a` if needed).
func _mix(a: PackedFloat32Array, b: PackedFloat32Array, at_sec := 0.0) -> PackedFloat32Array:
	var off := int(at_sec * RATE)
	var need := off + b.size()
	if need > a.size():
		a.resize(need)
	for i in range(b.size()):
		a[off + i] += b[i]
	return a


func _store(sound: String, samples: PackedFloat32Array, loop := false) -> void:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in range(samples.size()):
		data.encode_s16(i * 2, int(clampf(samples[i], -1.0, 1.0) * 32000.0))
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = RATE
	w.stereo = false
	w.data = data
	if loop:
		w.loop_mode = AudioStreamWAV.LOOP_FORWARD
		w.loop_begin = 0
		w.loop_end = samples.size()
	streams[sound] = w


## Steady filtered noise for a seamless loop (tail crossfaded over the start).
func _loop_noise(dur: float, vol: float, smooth: float, fade_sec := 0.03) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var fade := mini(n / 2, int(fade_sec * RATE))
	var raw := PackedFloat32Array()
	raw.resize(n + fade)
	var lp := 0.0
	for i in range(n + fade):
		lp += ((randf() * 2.0 - 1.0) - lp) * smooth
		raw[i] = lp * vol
	var out := PackedFloat32Array()
	out.resize(n)
	for i in range(n):
		out[i] = raw[i]
	for i in range(fade):
		var k := float(i) / float(fade)
		out[i] = raw[i] * k + raw[n + i] * (1.0 - k)
	return out


# ---------------------------------------------------------------------------
# the sound set
# ---------------------------------------------------------------------------
func _build() -> void:
	# --- building phase -----------------------------------------------------
	_store("paint", _tone(0.055, 640.0, 720.0, 0, 0.20, 2.2))            # soft blip
	_store("erase", _tone(0.06, 300.0, 190.0, 0, 0.22, 2.0))             # lower blip
	_store("brush", _tone(0.03, 900.0, 820.0, 1, 0.25, 2.0))             # tiny tick

	# handoff / next turn: two-note chime
	var h := _tone(0.09, 440.0, 440.0, 1, 0.30, 1.2)
	h = _mix(h, _tone(0.14, 660.0, 660.0, 1, 0.30, 1.6), 0.09)
	_store("handoff", h)

	# battle starts: three-note fanfare
	var b := _tone(0.10, 330.0, 330.0, 0, 0.20, 1.0)
	b = _mix(b, _tone(0.10, 440.0, 440.0, 0, 0.20, 1.0), 0.10)
	b = _mix(b, _tone(0.28, 660.0, 660.0, 0, 0.22, 1.8), 0.20)
	_store("battle", b)

	_store("deny", _tone(0.16, 180.0, 130.0, 0, 0.26, 0.8))             # refused action

	# --- soldier --------------------------------------------------------------
	_store("jump", _tone(0.16, 280.0, 760.0, 0, 0.22, 1.2))             # upward sweep
	var land := _tone(0.09, 130.0, 55.0, 2, 0.45, 1.5)
	land = _mix(land, _noise(0.05, 0.22, 2.5, 0.35), 0.0)
	_store("land", land)                                                  # soft thud
	_store("step", _noise(0.03, 0.10, 2.0, 0.25))                        # quiet footstep
	_store("hurt", _tone(0.18, 420.0, 120.0, 3, 0.34, 1.2))              # soldier takes a hit

	# --- weapons ----------------------------------------------------------------
	var rk := _tone(0.30, 620.0, 140.0, 3, 0.20, 1.0)
	rk = _mix(rk, _noise(0.30, 0.28, 1.4, 0.45), 0.0)
	_store("fire_rocket", rk)                                             # descending whoosh
	var cn := _tone(0.38, 150.0, 45.0, 3, 0.50, 1.3)
	cn = _mix(cn, _noise(0.30, 0.42, 2.2, 0.22), 0.0)
	_store("fire_cannon", cn)                                             # deep boom
	_store("weapon", _tone(0.035, 950.0, 600.0, 0, 0.20, 2.0))           # switch click
	var tg := _tone(0.11, 500.0, 1800.0, 1, 0.32, 0.8)                   # toy gun: squeaky wheeze
	tg = _mix(tg, _tone(0.22, 1700.0, 240.0, 1, 0.30, 1.4), 0.10)
	tg = _mix(tg, _noise(0.07, 0.16, 2.5, 0.20), 0.0)
	_store("toy_gun", tg)

	var ex := _noise(0.55, 0.55, 2.0, 0.30)                               # explosion
	ex = _mix(ex, _tone(0.45, 110.0, 32.0, 2, 0.60, 1.6), 0.0)
	_store("explosion", ex)

	var sw := _noise(0.11, 0.26, 1.6, 0.75)                               # pickaxe swish
	sw = _mix(sw, _tone(0.10, 900.0, 350.0, 2, 0.14, 1.2), 0.0)
	_store("swing", sw)
	var dg := _noise(0.06, 0.45, 2.6, 0.9)                                # pickaxe bites a block
	dg = _mix(dg, _tone(0.07, 240.0, 120.0, 0, 0.28, 1.8), 0.0)
	_store("dig", dg)

	# in-flight loops: rocket has a steady-pitch whoosh; the cannonball's
	# whistle pitch is raised dynamically in main.gd as it falls
	var rf := _loop_noise(0.30, 0.30, 0.18)
	rf = _mix(rf, _tone(0.30, 190.0, 190.0, 3, 0.09, 0.0, 0.0), 0.0)
	_store("rocket_fly", rf, true)
	var cf := _tone(0.25, 420.0, 420.0, 2, 0.24, 0.0, 0.0)
	cf = _mix(cf, _loop_noise(0.25, 0.10, 0.30), 0.0)
	_store("cannon_fall", cf, true)

	_store("debris", _noise(0.28, 0.40, 1.8, 0.08))                      # crumbling / toppling rumble

	var jp := _loop_noise(0.22, 0.26, 0.10)                               # jetpack hiss (loop)
	jp = _mix(jp, _loop_noise(0.22, 0.12, 0.45), 0.0)
	_store("jetpack", jp, true)

	# --- game over: victory jingle ------------------------------------------------
	var w := _tone(0.11, 523.0, 523.0, 1, 0.30, 1.2)
	w = _mix(w, _tone(0.11, 659.0, 659.0, 1, 0.30, 1.2), 0.11)
	w = _mix(w, _tone(0.11, 784.0, 784.0, 1, 0.30, 1.2), 0.22)
	w = _mix(w, _tone(0.40, 1047.0, 1047.0, 1, 0.34, 2.0), 0.33)
	_store("win", w)
