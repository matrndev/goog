extends Node
## Autoload "PhoneLink": connects to the Flask server's /game WebSocket and turns
## its JSON events into signals. Reconnects automatically.
##
## Settings come from res://phone_link.cfg (copy phone_link.cfg.example; it's
## gitignored so the token stays out of the repo). Env vars GOOG_WS_URL and
## GOOG_GAME_TOKEN override the file.

signal joined(call_sid: String, who: String, hue: float)  # hue: 0..1, stable per phone number
signal key_pressed(call_sid: String, key: String)
signal left(call_sid: String)
signal said(call_sid: String, text: String)  # a message the caller just sent
signal connection_changed(connected: bool)
signal channels_received(channels: Array)  # [{id, name}] from GET /api/channels

const CONFIG_PATH := "res://phone_link.cfg"
const RETRY_SECONDS := 2.0
const CLOSE_POLICY_VIOLATION := 1008  # server's "bad token"

var url := ""
var token := ""
var connected := false

var _ws := WebSocketPeer.new()
var _retry_in := 0.0
var _http: HTTPRequest


func _ready() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) == OK:
		url = cfg.get_value("server", "url", "")
		token = cfg.get_value("server", "token", "")
	if OS.has_environment("GOOG_WS_URL"):
		url = OS.get_environment("GOOG_WS_URL")
	if OS.has_environment("GOOG_GAME_TOKEN"):
		token = OS.get_environment("GOOG_GAME_TOKEN")
	if url.is_empty():
		push_warning("PhoneLink: no server url (create %s); phone control disabled" % CONFIG_PATH)
		set_process(false)
		return
	_open()


## Browsers can't put custom headers on a WebSocket handshake (Godot drops
## handshake_headers on Web), and a custom header on HTTP forces a CORS
## preflight; so on Web the token goes in the query string instead.
func _with_token(u: String) -> String:
	if not OS.has_feature("web"):
		return u
	return u + ("&" if "?" in u else "?") + "token=" + token.uri_encode()


func _token_headers() -> PackedStringArray:
	if OS.has_feature("web"):
		return PackedStringArray()
	return PackedStringArray(["X-Game-Token: " + token])


func _open() -> void:
	_ws = WebSocketPeer.new()
	_ws.handshake_headers = _token_headers()
	if _ws.connect_to_url(_with_token(url)) != OK:
		_retry_in = RETRY_SECONDS


func _process(delta: float) -> void:
	if _retry_in > 0.0:
		_retry_in -= delta
		if _retry_in <= 0.0:
			_open()
		return

	_ws.poll()
	match _ws.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not connected:
				connected = true
				print("PhoneLink: connected to ", url)
				connection_changed.emit(true)
				fetch_channels()
			while _ws.get_available_packet_count() > 0:
				_handle(_ws.get_packet().get_string_from_utf8())
		WebSocketPeer.STATE_CLOSED:
			if connected:
				connected = false
				connection_changed.emit(false)
			if _ws.get_close_code() == CLOSE_POLICY_VIOLATION:
				push_error("PhoneLink: server rejected the token; not retrying")
				set_process(false)
				return
			_retry_in = RETRY_SECONDS


## Ask the server for the allowed Slack channels; answers with channels_received.
## Runs on every (re)connect so channels added with /goog-add-channel show up.
func fetch_channels() -> void:
	if _http == null:
		_http = HTTPRequest.new()
		add_child(_http)
		_http.request_completed.connect(_on_channels_response)
	_http.cancel_request()
	# wss://host/game -> https://host/api/channels
	var api := url.replace("wss://", "https://").replace("ws://", "http://")
	api = api.substr(0, api.rfind("/")) + "/api/channels"
	if _http.request(_with_token(api), _token_headers()) != OK:
		push_warning("PhoneLink: could not request " + api)


func _on_channels_response(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		push_warning("PhoneLink: /api/channels failed (result %d, HTTP %d)" % [result, code])
		return
	var data = JSON.parse_string(body.get_string_from_utf8())
	if typeof(data) == TYPE_DICTIONARY and typeof(data.get("channels")) == TYPE_ARRAY:
		channels_received.emit(data["channels"])


## Send a JSON event to the server (dropped if not connected).
func send(ev: Dictionary) -> void:
	if connected:
		_ws.send_text(JSON.stringify(ev))


## Tell the server which Slack channel this caller now speaks into.
## channel_id: a channel ID, or null when the caller isn't in any room (logs only).
func set_room(call_sid: String, channel_id) -> void:
	send({"type": "room", "call": call_sid, "channel": channel_id})


func _handle(text: String) -> void:
	var ev = JSON.parse_string(text)
	if typeof(ev) != TYPE_DICTIONARY:
		return
	var sid: String = ev.get("call", "")
	match ev.get("type", ""):
		"join":
			joined.emit(sid, ev.get("who", "?"), float(ev.get("hue", randf())))
		"key":
			key_pressed.emit(sid, ev.get("key", ""))
		"leave":
			left.emit(sid)
		"say":
			said.emit(sid, str(ev.get("text", "")))
