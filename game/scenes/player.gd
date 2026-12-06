extends CharacterBody2D
## One caller's avatar. Moves tile by tile; main.gd decides whether a move is allowed
## (walls from the TileMapLayer, other players) and passes the target's pixel position.

const STEP_TIME := 0.12
const PERSON: Texture2D = preload("res://assets/person.png")  # 15x34, feet on the bottom row
const SHIRT := Color8(18, 22, 79)  # these two pixel colours in person.png take the player's colour
const SHIRT_EDGE := Color8(15, 18, 64)
const FEET_Y := 8.0  # bottom edge of the tile the player stands on

var grid_pos := Vector2i.ZERO
var color := Color.WHITE  # shirt colour; set before adding to the tree
var who := ""
var sid := ""  # call SID, the id the server knows this caller by
var room: Node = null  # Room2D the player is standing in (null = corridor/outside)
var channel := ""  # Slack channel last reported to the server for this player

var _tween: Tween
var _bubble: SpeechBubble


func _ready() -> void:
	add_to_group("player")
	var sprite := Sprite2D.new()
	sprite.texture = _tinted_person()
	sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	sprite.centered = false
	sprite.position = Vector2(-floorf(PERSON.get_width() / 2.0), FEET_Y - PERSON.get_height())
	add_child(sprite)
	var head_y := sprite.position.y

	# name and speech go above everyone's sprites (players are y-sorted with each other)
	var overlay := Node2D.new()
	overlay.z_index = 1
	add_child(overlay)
	var label := Label.new()
	label.text = who
	label.add_theme_font_size_override("font_size", 8)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.size = Vector2(60, 10)
	label.position = Vector2(-30, head_y - 11)
	overlay.add_child(label)
	_bubble = SpeechBubble.new()
	_bubble.position = Vector2(2, head_y - 12)  # tail tip just above the name
	overlay.add_child(_bubble)


## Show a speech bubble with a message the caller just sent.
func say(text: String) -> void:
	_bubble.say(text)


## person.png with the shirt recoloured to `color`.
func _tinted_person() -> Texture2D:
	var img := PERSON.get_image()
	if img.is_compressed():
		img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	var edge := color.darkened(0.4)
	for y in img.get_height():
		for x in img.get_width():
			var c := img.get_pixel(x, y).to_rgba32()  # compare as 8-bit, exact
			if c == SHIRT.to_rgba32():
				img.set_pixel(x, y, color)
			elif c == SHIRT_EDGE.to_rgba32():
				img.set_pixel(x, y, edge)
	return ImageTexture.create_from_image(img)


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

