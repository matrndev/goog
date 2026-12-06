class_name Door2D
extends Node2D
@export var other: Door2D:
	get: return other
	set(val):
		val.other = self
		other = val
@export_range(0,3,1) var rot: int:
	get: return rot
	set(val):
		print(str(name)+" "+str(val))
		$D.global_rotation_degrees = 90*val
		rot = val
@export var room: Room2D

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	await get_tree().create_timer(0.1).timeout
	$D.body_entered.connect(_on_enter)

func _on_enter(body: Node2D) -> void:
	if body.is_in_group("player"):
		print(str(body)+" entered door "+str(name)+", going to "+str(other.name))
		body.global_position = other.global_position

# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta: float) -> void:
	pass
