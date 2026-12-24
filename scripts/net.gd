class_name Net
extends RefCounted
## Thin WebSocketPeer wrapper for the gaming protocol (see /PROTOCOL.md).
##
## Poll() must be called every frame (Online does that). Handles JSON
## encode/decode, a ping keep-alive (API Gateway drops idle sockets after
## 10 minutes) and reconnects with exponential back-off. A connection that
## stops delivering frames — not even pongs — is treated as dead and
## re-established (a TCP link can die without a close frame; without this
## the client would send into the void forever and never auto-rejoin).

signal connected_changed(up: bool)
signal connection_failed(reason: String)
signal message(msg: Dictionary)

## Set this to the deployed wss:// URL after `serverless/scripts/deploy.sh`
## (it is only the last-resort default — see resolve_url()).
const DEFAULT_URL := ""

const PING_INTERVAL := 5.0
const MAX_BACKOFF := 15.0
## two full ping cycles without a single inbound frame (a pong is due after
## every ping) — that connection is a zombie. 10 s keeps well inside the
## e2e's 20 s waits so a dead link heals (reconnect + auto-rejoin) in time.
const DEAD_AFTER := 2.0 * PING_INTERVAL

var url := ""
var connected := false

var _peer := WebSocketPeer.new()
var _started := false
var _ping_acc := 0.0
var _silent := 0.0
var _backoff := 0.0
var _backoff_acc := 0.0


## Server URL discovery order:
##   1. --server=<url> command line argument
##   2. user://server.json                 {"url": "..."} (player override)
##   3. server.json next to the executable (desktop override)
##   4. res://server.json                 (baked in at build time)
##   5. Net.DEFAULT_URL                   (baked in at build time)
static func resolve_url() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--server="):
			return arg.substr("--server=".length()).strip_edges()
	for path in ["user://server.json",
			OS.get_executable_path().get_base_dir().path_join("server.json"),
			"res://server.json"]:
		if path.begins_with("res://") and not FileAccess.file_exists(path):
			continue
		if not FileAccess.file_exists(path):
			continue
		var f := FileAccess.open(path, FileAccess.READ)
		if f == null:
			continue
		var parsed = JSON.parse_string(f.get_as_text())
		if parsed is Dictionary and str(parsed.get("url", "")).begins_with("ws"):
			return str(parsed["url"])
	return DEFAULT_URL


func start(u: String = "") -> void:
	if u != "":
		url = u
	if url.is_empty():
		connection_failed.emit("No server URL configured — see PROTOCOL.md / README")
		return
	_started = true
	_backoff = 0.0
	_connect()


func stop() -> void:
	_started = false
	_peer.close()
	_set_connected(false)


func _connect() -> void:
	var err := _peer.connect_to_url(url)
	if err != OK:
		connection_failed.emit("Cannot open a connection to %s" % url)
		_schedule_backoff()
		return
	_backoff_acc = 0.0


func poll(delta: float) -> void:
	if not _started:
		return
	_peer.poll()
	match _peer.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not connected:
				_set_connected(true)
			_silent += delta
			if _silent >= DEAD_AFTER:
				# zombie link: nothing received for two ping cycles (every ping
				# is answered with a pong) — drop it and let the reconnect +
				# auto-rejoin below recover the session
				_peer.close()
				_set_connected(false)
				_schedule_backoff()
				return
			_ping_acc += delta
			if _ping_acc >= PING_INTERVAL:
				_ping_acc = 0.0
				send({"type": "ping"})
			_drain_packets()
		WebSocketPeer.STATE_CONNECTING:
			if connected:
				_set_connected(false)
		WebSocketPeer.STATE_CLOSING:
			pass
		_:
			# STATE_CLOSED: retry with back-off unless deliberately stopped
			if connected:
				_set_connected(false)
			if _backoff > 0.0:
				_backoff_acc += delta
				if _backoff_acc < _backoff:
					return
			_connect()
			_schedule_backoff()


func _schedule_backoff() -> void:
	_backoff = 0.0 if _backoff <= 0.01 else minf(_backoff * 2.0, MAX_BACKOFF)
	if _backoff <= 0.01:
		_backoff = 1.0
	_backoff_acc = 0.0


func _set_connected(up: bool) -> void:
	connected = up
	if up:
		_backoff = 0.0
		_silent = 0.0
	connected_changed.emit(up)


func _drain_packets() -> void:
	if _peer.get_available_packet_count() > 0:
		_silent = 0.0   # any frame (a pong counts) proves the link is alive
	while _peer.get_available_packet_count() > 0:
		var text := _peer.get_packet().get_string_from_utf8()
		var parsed = JSON.parse_string(text)
		if parsed is Dictionary:
			message.emit(parsed)


func send(d: Dictionary) -> bool:
	if not connected:
		return false
	d["v"] = 1
	var text := JSON.stringify(d)
	_peer.send_text(text)
	return true
