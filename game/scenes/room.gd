@tool
class_name Room2D
extends Node2D
## One room. main.gd works out which room a player stands in from the room's floor
## tiles and tells the server that room's Slack channel (lobby / no channel = logs only).
##
## Chat rooms get a channel from the server's /api/channels list, in tree order,
## unless channel_id is set here. The lobby (chat = false) never gets one.
## open_* close the room's door openings by showing the wall overlay layers.

@export var chat := true  ## false for the lobby
@export var channel_id := ""  ## pin a Slack channel ID instead of taking one from the server's list
@export var title := ""  ## label for rooms without a channel (e.g. "lobby")

@export var open_up := true:
	set(v):
		open_up = v
		_apply_walls()
@export var open_down := true:
	set(v):
		open_down = v
		_apply_walls()
@export var open_left := true:
	set(v):
		open_left = v
		_apply_walls()
@export var open_right := true:
	set(v):
		open_right = v
		_apply_walls()

var channel := ""  ## the channel in use at runtime ("" = logs only)
var channel_name := ""

var _label: Label


func _ready() -> void:
	_apply_walls()
	if Engine.is_editor_hint():
		return
	var r := pixel_rect()
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 20)
	_label.add_theme_color_override("font_color","#eed8f3")
	_label.add_theme_color_override("font_outline","#000")
	_label.add_theme_constant_override("outline_size", 5)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_label.position = r.position - global_position
	_label.size = Vector2(r.size.x, 256)  # the two black rows above the top wall
	add_child(_label)
	_refresh_label()


func set_channel(id: String, name_: String) -> void:
	channel = id
	channel_name = name_
	_refresh_label()


func _refresh_label() -> void:
	if _label == null:
		return
	if channel != "":
		_label.text = "#" + (channel_name if channel_name != "" else channel)
	elif chat:
		_label.text = title if title != "" else "(no channel)"
	else:
		_label.text = title


func _apply_walls() -> void:
	if not is_node_ready():
		return
	$Up.visible = not open_up
	$Down.visible = not open_down
	$Left.visible = not open_left
	$Right.visible = not open_right


## Floor tiles' extent in world grid cells. Rooms must sit on the 16px grid.
func cell_rect() -> Rect2i:
	var floor_layer: TileMapLayer = $TileMapLayer
	var r := floor_layer.get_used_rect()
	var ts := floor_layer.tile_set.tile_size
	return Rect2i(Vector2i(global_position) / ts + r.position, r.size)


func pixel_rect() -> Rect2:
	var ts := Vector2($TileMapLayer.tile_set.tile_size)
	var r := cell_rect()
	return Rect2(Vector2(r.position) * ts, Vector2(r.size) * ts)


func center_cell() -> Vector2i:
	var r := cell_rect()
	return r.position + r.size / 2
