class_name SpeechBubble
extends Node2D
## One line of speech above a player. Built from three pieces: the left end (with the
## tail), a 1px middle slice stretched to fit the text, and the right end. The node's
## origin is the tip of the tail, so place it where the bubble should point.
## Text wider than MAX_TEXT_WIDTH is cut and ends in "…".

const LEFT: Texture2D = preload("res://assets/bubble_left.png")  # 23x25: body rows 0-17, tail below
const MID: Texture2D = preload("res://assets/bubble_mid.png")  # 1x18, stretched
const RIGHT: Texture2D = preload("res://assets/bubble_right.png")  # 13x18

const BODY_H := 18.0
const TEXT_LEFT := 8.0  # where text may start inside the left piece
const TEXT_RIGHT_IN_RIGHT := 9.0  # where text must end inside the right piece
const MAX_TEXT_WIDTH := 110.0
const FONT_SIZE := 8
const ELLIPSIS := "…"

var _mid_w := 0.0
var _label: Label
var _tween: Tween


func _ready() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST  # crisp pixel-art pieces
	visible = false
	_label = Label.new()
	_label.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR  # smooth text, like the name label
	_label.add_theme_font_size_override("font_size", FONT_SIZE)
	_label.add_theme_color_override("font_color", Color.BLACK)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	add_child(_label)


## Show `text` for a few seconds (longer messages stay up a bit longer).
func say(text: String) -> void:
	text = text.strip_edges().replace("\n", " ")
	if text.is_empty():
		return
	var font := _label.get_theme_font("font")
	var shown := _fit(text, font)
	var text_w := ceilf(font.get_string_size(shown, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x)

	# the two ends alone leave room for (LEFT width - TEXT_LEFT) + TEXT_RIGHT_IN_RIGHT of text
	var room_without_mid := LEFT.get_width() - TEXT_LEFT + TEXT_RIGHT_IN_RIGHT
	_mid_w = maxf(0.0, text_w + 2.0 - room_without_mid)

	var top := -float(LEFT.get_height())
	_label.text = shown
	_label.position = Vector2(TEXT_LEFT, top + 1.0)
	_label.size = Vector2(room_without_mid + _mid_w, BODY_H - 2.0)
	queue_redraw()

	var hold := clampf(2.5 + 0.06 * text.length(), 3.0, 8.0)
	if _tween:
		_tween.kill()
	visible = true
	modulate.a = 0.0
	_tween = create_tween()
	_tween.tween_property(self, "modulate:a", 1.0, 0.1)
	_tween.tween_interval(hold)
	_tween.tween_property(self, "modulate:a", 0.0, 0.3)
	_tween.tween_callback(hide)


## Longest prefix of `text` (plus "…" when cut) no wider than MAX_TEXT_WIDTH.
func _fit(text: String, font: Font) -> String:
	if font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x <= MAX_TEXT_WIDTH:
		return text
	var lo := 0
	var hi := text.length()
	while lo < hi:  # binary search for the longest prefix that still fits
		var mid := (lo + hi + 1) / 2
		var candidate := text.left(mid).strip_edges(false, true) + ELLIPSIS
		if font.get_string_size(candidate, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x <= MAX_TEXT_WIDTH:
			lo = mid
		else:
			hi = mid - 1
	return text.left(lo).strip_edges(false, true) + ELLIPSIS


func _draw() -> void:
	var top := -float(LEFT.get_height())
	var x := float(LEFT.get_width())
	draw_texture(LEFT, Vector2(0, top))
	if _mid_w > 0.0:
		draw_texture_rect(MID, Rect2(x, top, _mid_w, BODY_H), false)
	draw_texture(RIGHT, Vector2(x + _mid_w, top))
