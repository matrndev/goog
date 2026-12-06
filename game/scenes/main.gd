extends Node2D
## Spawns one player per phone call in the lobby and moves it with DTMF keys from PhoneLink.
## Walkable = some visible room layer has a tile there and none of the visible tiles there
## has a collision polygon (so the closed-door overlays block their openings).
## Walking into a door's cell goes through to its paired door.
## Whenever a player's room changes, the server is told which Slack channel they speak in.
## For testing without a phone, number keys 2/4/6/8/5 drive a "local" player and
## Enter makes it say a sample message.

const DIRS := {
	"2": Vector2i.UP,
	"8": Vector2i.DOWN,
	"4": Vector2i.LEFT,
	"6": Vector2i.RIGHT,
}
const LOCAL_ID := "local"
const DEV_KEYS := {
	KEY_2: "2", KEY_KP_2: "2",
	KEY_8: "8", KEY_KP_8: "8",
	KEY_4: "4", KEY_KP_4: "4",
	KEY_6: "6", KEY_KP_6: "6",
	KEY_5: "5", KEY_KP_5: "5",
}
const SPAWN_SEARCH_LIMIT := 2000  # cells; enough for any room
const DEV_LINES := ["hi", "hello everyone!", "is anyone in this room?",
	"this is a really long message that will not fit in the speech bubble so it gets cut off"]

var PlayerScene: PackedScene = preload("res://scenes/player.tscn")
var players := {}  # call sid -> player node
var rooms: Array[Room2D] = []
var doors := {}  # world cell -> Door2D
var layers: Array[TileMapLayer] = []

@onready var map: TileMapLayer = $TileMapLayer  # empty; used only for cell <-> pixel maths
@onready var lobby: Room2D = $Lobby
@onready var camera := Camera2D.new()
@onready var actors := Node2D.new()  # players; y-sorted so lower ones stand in front


func _ready() -> void:
	for n in find_children("*", "", true, false):
		if n is Room2D:
			rooms.append(n)
		elif n is Door2D:
			doors[_cell_of(n.global_position)] = n
			if n.other == null:
				push_warning("door %s has no `other`; it will act as a wall" % n.get_path())
		if n is TileMapLayer and n != map:
			layers.append(n)

	actors.y_sort_enabled = true
	actors.z_index = 3  # above the rooms' wall overlays (z 2)
	add_child(actors)
	add_child(camera)
	camera.make_current()
	_fit_camera()
	get_viewport().size_changed.connect(_fit_camera)

	PhoneLink.joined.connect(_on_joined)
	PhoneLink.key_pressed.connect(_on_key)
	PhoneLink.left.connect(_on_left)
	PhoneLink.said.connect(_on_said)
	PhoneLink.connection_changed.connect(_on_connection_changed)
	PhoneLink.channels_received.connect(_on_channels)


## hue comes from the server, keyed on the phone number with a secret: the same caller
## always gets the same colour, but the colour doesn't reveal the number.
func _on_joined(sid: String, who: String, hue: float) -> void:
	if players.has(sid):
		return
	var cell := _free_cell_near(lobby.center_cell())
	var p = PlayerScene.instantiate()
	p.who = who
	p.sid = sid
	p.color = Color.from_hsv(hue, 0.65, 0.9)
	p.place(cell, _pixel(cell))
	actors.add_child(p)
	players[sid] = p
	_update_room(p)


func _on_key(sid: String, key: String) -> void:
	var p = players.get(sid)
	if p == null:
		return
	if DIRS.has(key):
		var target: Vector2i = p.grid_pos + DIRS[key]
		var door: Door2D = doors.get(target)
		if door != null and door.other != null:
			_go_through(p, door.other)
		elif _walkable(target) and not _occupied(target):
			p.move_to(target, _pixel(target))
			_update_room(p)
	elif key == "5":
		p.action()
	# "#" sends the caller's speech to Slack on the server; "*", 0-9 others are free for later.


## Put the player one step inside `dest`'s room (or the nearest free cell to that).
func _go_through(p, dest: Door2D) -> void:
	var cell := _free_cell_near(_cell_of(dest.global_position) + dest.inward())
	p.place(cell, _pixel(cell))
	_update_room(p)


## Tell the server when the channel the player speaks into changes.
func _update_room(p) -> void:
	var cell: Vector2i = p.grid_pos
	p.room = null
	for r in rooms:
		if r.cell_rect().has_point(cell):
			p.room = r
			break
	var channel: String = p.room.channel if p.room != null else ""
	if channel != p.channel:
		p.channel = channel
		PhoneLink.set_room(p.sid, channel if channel != "" else null)


## Server's allowed channels ({id, name}) -> chat rooms. Rooms with a pinned
## channel_id keep it; the rest take the remaining channels in tree order.
func _on_channels(channels: Array) -> void:
	var names := {}
	for ch in channels:
		names[ch.get("id", "")] = ch.get("name") if ch.get("name") != null else ""
	var pinned := rooms.map(func(r): return r.channel_id)
	var spare := channels.filter(func(ch): return not pinned.has(ch.get("id", "")))
	for r in rooms:
		if not r.chat:
			continue
		if r.channel_id != "":
			# a pinned channel the server doesn't allow would be rejected anyway
			r.set_channel(r.channel_id if names.has(r.channel_id) else "", names.get(r.channel_id, ""))
		elif not spare.is_empty():
			var ch = spare.pop_front()
			r.set_channel(ch.get("id", ""), names[ch.get("id", "")])
		else:
			r.set_channel("", "")
	for p in players.values():
		_update_room(p)


func _on_said(sid: String, text: String) -> void:
	var p = players.get(sid)
	if p != null:
		p.say(text)


func _on_left(sid: String) -> void:
	if players.has(sid):
		players[sid].queue_free()
		players.erase(sid)


## Lost the server: drop phone players. On reconnect the server re-sends a join
## for every call still live, so they come back (and ended calls don't linger).
func _on_connection_changed(up: bool) -> void:
	if up:
		return
	for sid in players.keys():
		if sid != LOCAL_ID:
			_on_left(sid)


func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	var say: bool = event.keycode in [KEY_ENTER, KEY_KP_ENTER]
	if not say and not DEV_KEYS.has(event.keycode):
		return
	if not players.has(LOCAL_ID):
		_on_joined(LOCAL_ID, "local", randf())
	if say:
		_on_said(LOCAL_ID, DEV_LINES.pick_random())
	else:
		_on_key(LOCAL_ID, DEV_KEYS[event.keycode])


## Show every room at once.
func _fit_camera() -> void:
	var bounds := Rect2()
	for r in rooms:
		bounds = r.pixel_rect() if not bounds.has_area() else bounds.merge(r.pixel_rect())
	if not bounds.has_area():
		return
	var view := get_viewport_rect().size
	var z: float = min(view.x / bounds.size.x, view.y / bounds.size.y)
	camera.position = bounds.get_center()
	camera.zoom = Vector2(z, z)


func _walkable(cell: Vector2i) -> bool:
	var pixel := _pixel(cell)
	var floor_found := false
	for layer in layers:
		if not layer.is_visible_in_tree():
			continue
		var td := layer.get_cell_tile_data(layer.local_to_map(layer.to_local(pixel)))
		if td == null:
			continue
		if td.get_collision_polygons_count(0) > 0:
			return false
		floor_found = true
	return floor_found


func _occupied(cell: Vector2i) -> bool:
	for p in players.values():
		if p.grid_pos == cell:
			return true
	return false


func _pixel(cell: Vector2i) -> Vector2:
	return map.to_global(map.map_to_local(cell))


func _cell_of(pixel: Vector2) -> Vector2i:
	return map.local_to_map(map.to_local(pixel))


## Nearest free floor cell reachable from `start` (breadth-first over walkable cells).
func _free_cell_near(start: Vector2i) -> Vector2i:
	var queue: Array[Vector2i] = [start]
	var seen := {start: true}
	while not queue.is_empty() and seen.size() < SPAWN_SEARCH_LIMIT:
		var c: Vector2i = queue.pop_front()
		if _walkable(c) and not _occupied(c):
			return c
		for d in DIRS.values():
			var n: Vector2i = c + d
			if not seen.has(n) and _walkable(n):
				seen[n] = true
				queue.append(n)
	return start
