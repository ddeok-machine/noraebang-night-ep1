# 보람: A/D walk, W/S step between lanes (depth layers along z). No physics.
# The interaction check is an Area3D that overlaps Interactables.
# The body is a flat 4-view sprite described by a character JSON (an outfit is a view set).
# A view with walk frames in the JSON plays them while she moves along x; one without bobs.
#
# SPDX-License-Identifier: AGPL-3.0-or-later
extends Node3D

const TuningScript := preload("res://scripts/tuning.gd")

@export var walk_speed := 4.5
@export var lane_speed := 8.0
@export_file("*.json") var character_path := "res://data/characters/boram.json"

## Dialogue (later) sets this; it blocks walking, lane steps and the interaction cue.
var movement_locked := false
var walk_min_x := -INF
var walk_max_x := INF
var lane := 0
var lane_count := TuningScript.DEFAULT_LANE_COUNT
var lane_spacing := TuningScript.DEFAULT_LANE_SPACING
var lane_origin_z := -3.0
var current_interactable: Node3D = null
## The view shown: "front", "back", "left" or "right". Change it with set_facing().
var facing: String:
	get:
		return _facing

var _facing := "front"
var _views := {}
## view -> Array of textures; only the views that have walk frames.
var _walk_frames := {}
## view -> the frame indices of its cycle, for the views in _walk_frames.
var _walk_orders := {}
var _walk_fps := 0.0
var _walk_time := 0.0
## The view whose walk cycle is running ("" = none).
var _walking := ""
var _rest_y := 0.0
var _bob_m := 0.0
var _bob_hz := 0.0
var _bob_time := 0.0
var _near: Array[Node3D] = []

@onready var _area: Area3D = $InteractArea
@onready var _sprite: Sprite3D = $Sprite


## Pure: keeps a lane index inside 0..lane_count-1.
static func clamp_lane(lane_index: int, count: int) -> int:
	return clampi(lane_index, 0, maxi(count - 1, 0))


## Pure: the lane after stepping `step` lanes (+1 = deeper, away from the camera).
static func stepped_lane(lane_index: int, step: int, count: int) -> int:
	return clamp_lane(lane_index + step, count)


func _ready() -> void:
	var config := TuningScript.lane_config()
	lane_count = config["lane_count"]
	lane_spacing = config["lane_spacing"]
	_build_sprite()
	_area.area_entered.connect(func(a: Area3D): _near.append(a))
	_area.area_exited.connect(func(a: Area3D): _near.erase(a))


## Flat, facing +Z, lit by the room; soles at the player's y = 0.
func _build_sprite() -> void:
	var data = JSON.parse_string(FileAccess.get_file_as_string(character_path))
	if typeof(data) != TYPE_DICTIONARY:
		push_error("Player: could not read %s" % character_path)
		return
	for view in data["views"]:
		_views[view] = load(data["views"][view])
	var walk_data: Dictionary = data.get("walk", {})
	var global_order: Array = data.get("walk_order", [])
	var orders: Dictionary = data.get("walk_orders", {})
	for view in walk_data:
		var frames: Array = walk_data[view].map(func(path): return load(path))
		var order: Array = orders.get(view, global_order)
		# A view whose order shows fewer than 2 distinct frames is not a walk: still plus hop.
		var distinct := {}
		var valid := true
		for i in order:
			distinct[int(i)] = true
			valid = valid and int(i) >= 0 and int(i) < frames.size()
		if not valid:
			push_error("Player: walk order of '%s' points outside its frames" % view)
		elif distinct.size() >= 2:
			_walk_frames[view] = frames
			_walk_orders[view] = order
	_walk_fps = data.get("walk_fps", 0.0)
	_bob_m = data["walk_bob_m"]
	_bob_hz = data["walk_bob_hz"]
	_sprite.pixel_size = float(data["height_m"]) / float(data["body_px"])
	_rest_y = (float(data["canvas_px"][1]) / 2.0 - float(data["sole_pad_px"])) * _sprite.pixel_size
	_sprite.position.y = _rest_y
	_sprite.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	_sprite.shaded = true
	_sprite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	_sprite.alpha_cut = SpriteBase3D.ALPHA_CUT_OPAQUE_PREPASS
	_sprite.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	set_facing(_facing)


func set_facing(view: String) -> void:
	if not _views.has(view):
		push_warning("Player: no view '%s'" % view)
		return
	_facing = view
	_sprite.texture = _views[view]


## Loops the walk frames of the facing view, from the first one each time a walk starts;
## otherwise shows the standing still.
func _animate_walk(moving: bool, delta: float) -> void:
	if not moving or not _walk_frames.has(_facing):
		_walking = ""
		if _views.has(_facing):
			_sprite.texture = _views[_facing]
		return
	if _walking != _facing:
		_walking = _facing
		_walk_time = 0.0
	var order: Array = _walk_orders[_facing]
	var step := int(_walk_time * _walk_fps) % order.size()
	_sprite.texture = _walk_frames[_facing][int(order[step])]
	_walk_time += delta


## A hop per step, upward only so the soles never sink into the floor.
func _bob(moving: bool, delta: float) -> void:
	_bob_time = _bob_time + delta if moving else 0.0
	_sprite.position.y = _rest_y + _bob_m * absf(sin(PI * _bob_hz * _bob_time))


func lane_z(lane_index: int) -> float:
	return lane_origin_z - clamp_lane(lane_index, lane_count) * lane_spacing


func configure_room(room: Node3D) -> void:
	walk_min_x = room.bounds_left
	walk_max_x = room.bounds_right
	lane_origin_z = room.lane_origin_z


func place(x: float, lane_index: int) -> void:
	lane = clamp_lane(lane_index, lane_count)
	position = Vector3(clampf(x, walk_min_x, walk_max_x), 0.0, lane_z(lane))
	current_interactable = null
	set_facing("front")
	_walking = ""
	_bob(false, 0.0)


func walk(axis: float, delta: float) -> void:
	if movement_locked:
		return
	if axis != 0.0:
		set_facing("right" if axis > 0.0 else "left")
	position.x = clampf(position.x + axis * walk_speed * delta, walk_min_x, walk_max_x)


func step_lane(step: int) -> void:
	if movement_locked:
		return
	if step != 0:
		set_facing("back" if step > 0 else "front")
	lane = stepped_lane(lane, step, lane_count)


func _process(delta: float) -> void:
	var before := position
	if not movement_locked:
		if Input.is_action_just_pressed("move_up"):
			step_lane(1)
		if Input.is_action_just_pressed("move_down"):
			step_lane(-1)
		# After the lane steps, so a held A/D keeps the side facing through a W/S press.
		walk(Input.get_axis("move_left", "move_right"), delta)
	position.z = move_toward(position.z, lane_z(lane), lane_speed * delta)
	var moved_x := not movement_locked and position.x != before.x
	var moved_z := not movement_locked and position.z != before.z
	_animate_walk(moved_x or moved_z, delta)
	# Walk frames carry their own motion; the views without them hop.
	_bob((moved_x or moved_z) and not _walk_frames.has(_facing), delta)
	_update_interactable()


func _update_interactable() -> void:
	current_interactable = null
	var best := INF
	_near = _near.filter(func(a): return is_instance_valid(a) and a.is_inside_tree())
	for it in _near:
		var d := absf(it.global_position.x - global_position.x)
		if d < best:
			best = d
			current_interactable = it
