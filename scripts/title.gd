# The title screen (Build 7a), the main scene: 시작하기 / 이어하기 / 설정 / 종료, the save slot list and
# the overwrite confirm. W/S or Up/Down + Enter/Space, or click; Esc goes back. Every string comes
# from data/ui/menu.json.
#   A dev launch (any user arg after --, --headless or -s) skips the title and goes straight to the
#   map. Capture the three screens (real window, sandboxed, fake slots):
#     godot --path . -- --capture-title
#
# SPDX-License-Identifier: AGPL-3.0-or-later
extends Control

const MENU_PATH := "res://data/ui/menu.json"
const MAP_SCENE := "res://scenes/map_01.tscn"
const FONT_SIZE := 40
const COLOR_SELECTED := Color(1.0, 0.85, 0.4)
const COLOR_NORMAL := Color(0.92, 0.92, 0.92)
const COLOR_DIM := Color(0.45, 0.45, 0.5)

## "main" | "new" (slot list after 시작하기) | "load" (after 이어하기) | "confirm".
var page := ""
## The rows of the page, top to bottom: {"id": String, "text": String, "disabled": bool, "button": Button}.
var rows: Array[Dictionary] = []
var selected := 0
var text: Dictionary = {}

var _box: VBoxContainer
var _prompt: Label
## The slot the confirm page asks about.
var _confirm_slot := 0
var _leaving := false


## Pure: false for a dev launch, which goes straight to the map.
static func wants_title(user_args: PackedStringArray, engine_args: PackedStringArray, display_driver: String) -> bool:
	if not user_args.is_empty() or display_driver == "headless":
		return false
	return not (engine_args.has("--headless") or engine_args.has("-s") or engine_args.has("--script"))


func _ready() -> void:
	var user_args := OS.get_cmdline_user_args()
	var capturing: bool = not GameState.booted and "--capture-title" in user_args
	if not GameState.booted and not capturing and not wants_title(user_args, OS.get_cmdline_args(), DisplayServer.get_name()):
		_leaving = true
		get_tree().change_scene_to_file.call_deferred(MAP_SCENE)
		return
	GameState.booted = true
	var data = JSON.parse_string(FileAccess.get_file_as_string(MENU_PATH))
	if typeof(data) != TYPE_DICTIONARY:
		push_error("Title: could not read %s" % MENU_PATH)
		return
	text = data
	_build()
	show_main()
	if capturing:
		_run_capture()


func _build() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var black := ColorRect.new()
	black.color = Color.BLACK
	black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	black.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(black)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 24)
	center.add_child(column)
	_prompt = Label.new()
	_prompt.add_theme_font_size_override("font_size", FONT_SIZE)
	_prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	column.add_child(_prompt)
	_box = VBoxContainer.new()
	_box.add_theme_constant_override("separation", 8)
	_box.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(_box)


# ── Pages ──────────────────────────────────────────────────────────────

func show_main() -> void:
	var any_save := false
	for n in range(1, GameState.save_slots + 1):
		any_save = any_save or GameState.slot_summary(n)["loadable"]
	_show_page("main", "", [
		["start", text["start"], false],
		["continue", text["continue"], not any_save],
		["settings", text["settings"], true],  # Build 7c
		["quit", text["quit"], false],
	])


## The slot list; `kind` is "new" (any slot can be picked) or "load" (only a save that loads).
func show_slots(kind: String, select := 0) -> void:
	var list: Array = []
	for n in range(1, GameState.save_slots + 1):
		var info := GameState.slot_summary(n)
		list.append(["slot_%d" % n, slot_text(n, info), kind == "load" and not info["loadable"]])
	list.append(["back", text["back"], false])
	_show_page(kind, "", list, select)


## Starts on 아니요.
func _show_confirm(slot: int) -> void:
	_confirm_slot = slot
	_show_page("confirm", text["overwrite"], [["yes", text["yes"], false], ["no", text["no"], false]], 1)


## 「저장 n」 + the in-game day + the save time, or 「저장 n」 · 「비어 있음」. A file that cannot be
## read (damaged, or from a newer version) shows only 「저장 n」.
func slot_text(n: int, info: Dictionary) -> String:
	var parts: Array[String] = [str(text["slot"]).format({"n": n})]
	if not info["used"]:
		parts.append(text["empty"])
	elif info["loadable"]:
		var day := str(text["days"].get(info["day"], ""))
		if day != "":
			parts.append(day)
		parts.append(str(info["saved_at"]).replace("T", " ").left(16))
	return str(text["separator"]).join(parts)


## `list`: [id, text, disabled] per row. `select` is moved on to the next enabled row.
func _show_page(id: String, prompt: String, list: Array, select := 0) -> void:
	page = id
	_prompt.text = prompt
	_prompt.visible = prompt != ""
	for row in rows:
		_box.remove_child(row["button"])
		row["button"].queue_free()
	rows = []
	for i in list.size():
		var b := Button.new()
		b.focus_mode = Control.FOCUS_NONE
		b.flat = true
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.disabled = list[i][2]
		b.add_theme_font_size_override("font_size", FONT_SIZE)
		b.add_theme_color_override("font_disabled_color", COLOR_DIM)
		b.mouse_entered.connect(func(): _select(i))
		b.pressed.connect(func(): activate(i))
		_box.add_child(b)
		rows.append({"id": list[i][0], "text": list[i][1], "disabled": list[i][2], "button": b})
	selected = clampi(select, 0, rows.size() - 1)
	if rows[selected]["disabled"]:
		_step(1)
	_paint()


func _paint() -> void:
	for i in rows.size():
		var b: Button = rows[i]["button"]
		var on := i == selected
		b.text = ("▶ " if on else "    ") + str(rows[i]["text"])
		for key in ["font_color", "font_hover_color", "font_pressed_color"]:
			b.add_theme_color_override(key, COLOR_SELECTED if on else COLOR_NORMAL)


func _select(i: int) -> void:
	if not rows[i]["disabled"]:
		selected = i
		_paint()


## Moves the selection, skipping disabled rows.
func _step(by: int) -> void:
	for i in rows.size():
		selected = posmod(selected + by, rows.size())
		if not rows[selected]["disabled"]:
			break
	_paint()


# ── Input ──────────────────────────────────────────────────────────────

func _unhandled_input(event: InputEvent) -> void:
	if _leaving or rows.is_empty() or event.is_echo():
		return
	if event.is_action_pressed("ui_up"):
		_step(-1)
	elif event.is_action_pressed("ui_down"):
		_step(1)
	elif event.is_action_pressed("confirm"):
		activate(selected)
	elif event.is_action_pressed("ui_cancel"):
		_back()


## Esc: the slot list returns to the main menu, the confirm to the slot list (like 아니요).
func _back() -> void:
	if page == "confirm":
		show_slots("new", _confirm_slot - 1)
	elif page == "new" or page == "load":
		show_main()


## What Enter and a click do on row `i`.
func activate(i: int) -> void:
	if _leaving or i < 0 or i >= rows.size() or rows[i]["disabled"]:
		return
	var id: String = rows[i]["id"]
	if id.begins_with("slot_"):
		var n := int(id.trim_prefix("slot_"))
		if page == "new" and GameState.slot_summary(n)["used"]:
			_show_confirm(n)
		else:
			_enter_slot(n)
		return
	match id:
		"start":
			show_slots("new")
		"continue":
			show_slots("load")
		"quit":
			get_tree().quit()
		"back":
			show_main()
		"yes":
			GameState.delete_slot(_confirm_slot)
			_enter_slot(_confirm_slot)
		"no":
			_back()


## The world loads the slot's save, or starts a new game when the slot is empty.
func _enter_slot(n: int) -> void:
	_leaving = true
	GameState.set_active_slot(n)
	get_tree().change_scene_to_file(MAP_SCENE)


# ── Capture mode ───────────────────────────────────────────────────────

## title_main.png, title_slots_load.png (slot 1 used, the rest empty) and title_confirm.png.
func _run_capture() -> void:
	for n in range(1, GameState.save_slots + 1):
		GameState.delete_slot(n)
	GameState.set_active_slot(1)
	GameState.new_game()
	GameState.set_progress("party")
	GameState.map_day = "party"
	var ok := GameState.save_game() == OK
	var dir := Shots.dir()
	for shot in ["title_main", "title_slots_load", "title_confirm"]:
		match shot:
			"title_main":
				show_main()
			"title_slots_load":
				show_slots("load")
			"title_confirm":
				show_slots("new")
				activate(0)
		for i in 8:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var path := "%s/%s.png" % [dir, shot]
		ok = get_viewport().get_texture().get_image().save_png(path) == OK and ok
		print("%s  %s" % [shot, path])
	get_tree().quit(0 if ok else 1)
