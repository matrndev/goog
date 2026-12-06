extends Node2D
## Spawns one player per phone call and moves it with DTMF keys from PhoneLink.
## Walkable = a TileMapLayer cell that has a tile with no collision polygon.
## For testing without a phone, number keys 2/4/6/8/5 drive a "local" player.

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

var PlayerScene: PackedScene = preload("res://scenes/player.tscn")
var players := {}  # call sid -> player node

@onready var map: TileMapLayer = $TileMapLayer


func _ready() -> void:
	PhoneLink.joined.connect(_on_joined)
	PhoneLink.key_pressed.connect(_on_key)
	PhoneLink.left.connect(_on_left)
	PhoneLink.connection_changed.connect(_on_connection_changed)


func _on_joined(sid: String, who: String) -> void:
	if players.has(sid):
		return
	var rect := map.get_used_rect()
	var cell := _free_cell_near(rect.position + rect.size / 2)
	var p = PlayerScene.instantiate()
	p.who = who
	p.sid = sid
	p.color = Color.from_hsv(float(hash(sid) % 360) / 360.0, 0.6, 0.95)
	p.place(cell, _pixel(cell))
	add_child(p)
	players[sid] = p


func _on_key(sid: String, key: String) -> void:
	var p = players.get(sid)
	if p == null:
		return
	if DIRS.has(key):
		var target: Vector2i = p.grid_pos + DIRS[key]
		if _walkable(target) and not _occupied(target):
			p.move_to(target, _pixel(target))
	elif key == "5":
		p.action()
	# "#" sends the caller's speech to Slack on the server; "*", 0-9 others are free for later.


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
	if event is InputEventKey and event.pressed and not event.echo and DEV_KEYS.has(event.keycode):
		if not players.has(LOCAL_ID):
			_on_joined(LOCAL_ID, "local")
		_on_key(LOCAL_ID, DEV_KEYS[event.keycode])


func _walkable(cell: Vector2i) -> bool:
	var td := map.get_cell_tile_data(cell)
	return td != null and td.get_collision_polygons_count(0) == 0


func _occupied(cell: Vector2i) -> bool:
	for p in players.values():
		if p.grid_pos == cell:
			return true
	return false


func _pixel(cell: Vector2i) -> Vector2:
	return map.to_global(map.map_to_local(cell))


## Nearest free floor tile to `start`, searching outward ring by ring.
func _free_cell_near(start: Vector2i) -> Vector2i:
	var rect := map.get_used_rect()
	for r in range(max(rect.size.x, rect.size.y) + 1):
		for y in range(start.y - r, start.y + r + 1):
			for x in range(start.x - r, start.x + r + 1):
				var c := Vector2i(x, y)
				if _walkable(c) and not _occupied(c):
					return c
	return start
