extends CharacterBody2D
## One caller's avatar. Moves tile by tile; main.gd decides whether a move is allowed
## (walls from the TileMapLayer, other players) and passes the target's pixel position.

const STEP_TIME := 0.12
const SIZE := 12.0  # drawn square, a bit smaller than a 16px tile

var grid_pos := Vector2i.ZERO
var color := Color.WHITE
var who := ""
var sid := ""  # call SID, the id the server knows this caller by
var room: Node = null  # Room2D the player is standing in (null = corridor/outside)
var channel := ""  # Slack channel last reported to the server for this player

var _tween: Tween


func _ready() -> void:
	add_to_group("player")
	var label := Label.new()
	label.text = who
	label.add_theme_font_size_override("font_size", 8)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.size = Vector2(60, 10)
	label.position = Vector2(-30, -SIZE / 2 - 12)
	add_child(label)


## Jump straight to a tile (spawning, going through a door).
func place(cell: Vector2i, pixel: Vector2) -> void:
	grid_pos = cell
	if _tween:
		_tween.kill()  # or an unfinished step would drag it back
	position = pixel


## Slide to a tile. grid_pos updates immediately so quick presses chain
## instead of being dropped mid-animation.
func move_to(cell: Vector2i, pixel: Vector2) -> void:
	grid_pos = cell
	if _tween:
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(self, "position", pixel, STEP_TIME) \
		.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)


## Key 5. Placeholder pulse; put interactions here.
func action() -> void:
	var t := create_tween()
	t.tween_property(self, "scale", Vector2(1.4, 1.4), 0.08)
	t.tween_property(self, "scale", Vector2.ONE, 0.12)


func _draw() -> void:
	var r := Rect2(-SIZE / 2, -SIZE / 2, SIZE, SIZE)
	draw_rect(r, color)
	draw_rect(r, Color.BLACK, false, 1.0)
