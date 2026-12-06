class_name Room2D
extends Node2D
## A room tied to a Slack channel. When a caller's avatar walks into the Area2D,
## the server is told to post their speech into channel_id (plus the logs channel);
## walking out sends them back to logs only.

@export var channel_id := ""  ## Slack channel ID, must be in channel_ids.txt on the server


func _ready() -> void:
	$Area2D.body_entered.connect(_on_body_entered)
	$Area2D.body_exited.connect(_on_body_exited)


func _on_body_entered(body: Node2D) -> void:
	if not "sid" in body:
		return
	body.room = self
	PhoneLink.set_room(body.sid, channel_id if channel_id != "" else null)


func _on_body_exited(body: Node2D) -> void:
	# If it already entered a neighbouring room, that room has taken over.
	if not "sid" in body or body.room != self:
		return
	body.room = null
	PhoneLink.set_room(body.sid, null)
