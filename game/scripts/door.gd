@tool
class_name Door2D
extends Node2D
## A doorway, sitting on the wall cell of a room's opening. main.gd sends a player
## who walks into this cell through to `other`, one step inside the other door's room.
## `rot` says which way "inside" is: 0 down, 1 left, 2 up, 3 right. The marker strip
## ($D) sits on that edge, so in the editor it should face into the room.

const INWARD: Array[Vector2i] = [Vector2i.DOWN, Vector2i.LEFT, Vector2i.UP, Vector2i.RIGHT]

## The door this one leads to. Setting it also links the other door back.
@export var other: Door2D:
	set(val):
		if other == val:
			return
		other = val
		if val != null and val.other != self:
			val.other = self

@export_range(0, 3, 1) var rot := 0:
	set(val):
		rot = val
		# During scene loading the setter runs before $D exists; _ready applies it then.
		if is_node_ready():
			_apply_rot()

@export var room: Room2D


func _ready() -> void:
	_apply_rot()


func _apply_rot() -> void:
	$D.rotation_degrees = 90 * rot


## Grid direction from this doorway into its room.
func inward() -> Vector2i:
	return INWARD[rot]
