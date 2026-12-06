class_name Door2D
extends Node2D
@export var other: Door2D:
	get: return other
	set(val):
		val.other = self
		other = val
@export_range(0,3,1) var rot: int

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	pass # Replace with function body.


# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta: float) -> void:
	pass
