# Noraebang Night — global game state (autoload "GameState"), v0.4.
# Content (hand, leaks) and tunables live in data/; this file is rules only.
#
# Writer's rule: every dialogue choice calls at most ONE of
#   GameState.add_nunchi(1)  or  GameState.lose_secret("card_id")
#
# SPDX-License-Identifier: AGPL-3.0-or-later
extends Node

signal hearts_changed(halves: int)
signal nunchi_changed(value: int)
signal ddeok_changed(value: int)
signal secret_lost(card: String, by: String)
signal player_died
signal nunchi_lost(points: int)
signal fight_lost
signal state_reset
signal inventory_changed
## The wallet answered a claim_ddeok(); the claimed units are already out of the pocket.
signal ddeok_claim_finished(result: Dictionary)

const STATE_VERSION := "0.4"
const SAVE_VERSION := 6
const GAME_ID := "noraebang-night"
const OUTCOMES: Array[String] = ["revenge", "survival"]

## What the party checkpoint (Build 6a) keeps: the state a party death puts back.
const PARTY_KEYS: Array[String] = [
	"hearts_halves", "nunchi", "secrets_held", "secrets_known_by", "inventory", "notes",
	"destroyed_notes", "talked", "collected", "dropped", "ddeok_picked",
]

## Fields listed here survive death_reset(). Empty for now.
const PERSISTS_THROUGH_DEATH: Array[String] = []

## The save slots (Build 7a): SAVES_DIR/slot_<n>.json, each with its own .bak.
const SAVES_DIR := "user://saves"
const DEFAULT_SAVE_SLOTS := 3
## The single save from before the slots; moved to slot 1 (migrate_legacy_save).
const LEGACY_SAVE_PATH := "user://noraebang_night_save.json"
## Throwaway saves: --sandbox, a dev arg that changes the game (SANDBOX_ARGS), any --capture* mode and
## any `-s` script run (the test runner) use these and never read or write the real saves.
const SANDBOX_PATH := "user://sandbox/noraebang_night_save.json"
## Where the title's slots are in a sandbox run.
const SANDBOX_SAVES_DIR := "user://sandbox/saves"
const SANDBOX_ARGS: Array[String] = [
	"--sandbox", "--fight-auto", "--check-song", "--mark-song",
	"--skip-to", "--fight", "--hearts", "--nunchi", "--known", "--give", "--heal-order",
]

const TUNING_PATH := "res://data/config/tuning.json"
const HAND_PATH := "res://data/secrets/act1_hand.json"
const LEAKS_PATH := "res://data/secrets/act1_leaks.json"

const DEFAULT_MAP_DAY := "sat"
const DEFAULT_HEARTS_MAX_HALVES := 10
const DEFAULT_NUNCHI_CAP := 7
const DEFAULT_HAND: Array[String] = [
	"dad_country", "dad_story", "our_home", "mom_job", "mom_salary", "dad_drinking", "pride",
]

# ── Tunables and content (loaded from data/, never saved) ──────────────
var hearts_max_halves: int = DEFAULT_HEARTS_MAX_HALVES
var nunchi_cap: int = DEFAULT_NUNCHI_CAP
var hand: Array[String] = DEFAULT_HAND.duplicate()
## person id -> Array[String] of people who learn what that person learns (one hop).
var leaks: Dictionary = {}

# ── State (saved) ──────────────────────────────────────────────────────
var hearts_halves: int = DEFAULT_HEARTS_MAX_HALVES
var nunchi: int = 0
## DDEOK held: the number of units in the pocket (inventory["pocket"], one source id each).
var ddeok: int:
	get:
		return inventory.get("pocket", []).size()
## DDEOK sources picked up in this save, spent or not: the dealer never puts them out again.
var ddeok_picked: Array[String] = []
var secrets_held: Array[String] = []
var secrets_known_by: Dictionary = {}  # card -> Array[String] of person ids
var spawn_seed: int = 0
var map_day: String = DEFAULT_MAP_DAY  # "sat" | "mon"; picks the day's spot budget
## "<map>:<day>" -> Array[String] of "<spot_id>:<kind>" (kind: ddeok, note, health, trap, empty).
var collected: Dictionary = {}
## The notes kept in the notebook, in page order (one per page). Empty without a notebook.
var notes: Array[String] = []
## Containers and what is in them (see Inventory). Starts empty: Boram owns no bag and no notebook.
var inventory: Dictionary = Inventory.empty()
## Notes thrown away (던져버린다) or left lying when the day changed: never dealt again in this save.
var destroyed_notes: Array[String] = []
## Items put down from the inventory: [{"kind": "item" | "note", "id", "room", "x"}]. They vanish
## when Boram leaves the map (leave_map).
var dropped: Array = []
## shop id -> {item id: quantity left}. Per save: a reload never restocks; a death reset and a
## migrated old save start from the shop files' quantities (Store.starting_stock_all).
var shop_stock: Dictionary = {}
var talked: Array[String] = []
var owned_items: Array[String] = []
var scores: Dictionary = {}            # boss -> int (best)
var outcomes: Dictionary = {}          # boss -> "revenge" | "survival"
var progress: String = ""
var codex: Array[String] = []
var current_boss: String = ""
var in_fight: bool = false
var fight_snapshot: Dictionary = {}    # {"hearts_halves": int, "nunchi": int, "inventory": Dictionary, "notes": Array}
## The party checkpoint taken at party start (03-A): PARTY_KEYS -> value, or {} outside the party.
var party_snapshot: Dictionary = {}
## Items the last end_fight handed over (ids), for the result card. Not saved.
var last_rewards: Array[String] = []

# ── The wallet (not saved with the game; one per install, user://wallet.json) ──
var wallet: Wallet = null

# ── Settings (not saved with the game; user://settings.cfg) ────────────
var settings_path: String = Settings.PATH
## "lowest_first" (bandage until none are left, then red medicine) or "highest_first".
var quick_heal_order: String = Settings.DEFAULT_HEAL_ORDER

## Where save_game()/load_game() read and write. set_active_slot() sets it; tests override it.
var save_path: String = SAVES_DIR + "/slot_1.json"
var saves_dir: String = SAVES_DIR
var save_slots: int = DEFAULT_SAVE_SLOTS
## The slot in use (1..save_slots); 0 for the single sandbox save.
var active_slot: int = 0
## The launch is over (a title or a world has been up): launch args apply only before this.
var booted := false


func _ready() -> void:
	# A pad is read only while the game window has focus.
	Input.ignore_joypad_on_unfocused_application = true
	var user_args := OS.get_cmdline_user_args()
	var sandbox := wants_sandbox(user_args, OS.get_cmdline_args())
	settings_path = Settings.SANDBOX_PATH if sandbox else Settings.PATH
	quick_heal_order = Settings.load_heal_order(settings_path)
	wallet = Wallet.Virtual.new(Wallet.SANDBOX_PATH if sandbox else Wallet.PATH)
	load_data()
	if sandbox:
		saves_dir = SANDBOX_SAVES_DIR
		save_path = SANDBOX_PATH
	else:
		migrate_legacy_save()
		set_active_slot(slot_arg(user_args, save_slots))
	new_game()


# ── Save path ──────────────────────────────────────────────────────────

## True when these launch args ask for a throwaway save.
static func wants_sandbox(user_args: PackedStringArray, engine_args: PackedStringArray = PackedStringArray()) -> bool:
	for a in user_args:
		if SANDBOX_ARGS.has(a) or a.begins_with("--capture"):
			return true
	return engine_args.has("-s") or engine_args.has("--script")


## The save file a launch with these args uses (see SANDBOX_PATH).
static func resolve_save_path(user_args: PackedStringArray, engine_args: PackedStringArray = PackedStringArray()) -> String:
	return SANDBOX_PATH if wants_sandbox(user_args, engine_args) else slot_path(slot_arg(user_args, slot_count()))


static func slot_path(n: int, dir: String = SAVES_DIR) -> String:
	return dir.path_join("slot_%d.json" % n)


## `save_slots` from tuning.json.
static func slot_count() -> int:
	var data = JSON.parse_string(FileAccess.get_file_as_string(TUNING_PATH))
	var v = data.get("save_slots") if typeof(data) == TYPE_DICTIONARY else null
	return int(v) if (typeof(v) == TYPE_FLOAT or typeof(v) == TYPE_INT) and int(v) >= 1 else DEFAULT_SAVE_SLOTS


## --slot N (1..count): the slot of a non-sandbox dev launch; 1 without it.
static func slot_arg(user_args: PackedStringArray, count: int) -> int:
	var at := user_args.find("--slot")
	if at == -1:
		return 1
	if at + 1 < user_args.size() and user_args[at + 1].is_valid_int() and int(user_args[at + 1]) >= 1 and int(user_args[at + 1]) <= count:
		return int(user_args[at + 1])
	push_warning("GameState: --slot needs a number from 1 to %d; using 1" % count)
	return 1


## Moves the pre-slot save (and its .bak) into slot 1, only if slot 1 has no file. True if it moved.
static func migrate_legacy_save(legacy: String = LEGACY_SAVE_PATH, dir: String = SAVES_DIR) -> bool:
	var target := slot_path(1, dir)
	if FileAccess.file_exists(target) or FileAccess.file_exists(target + ".bak"):
		return false
	var moved := false
	for suffix in ["", ".bak"]:
		if not FileAccess.file_exists(legacy + suffix):
			continue
		DirAccess.make_dir_recursive_absolute(dir)
		var err := DirAccess.rename_absolute(legacy + suffix, target + suffix)
		if err != OK:
			push_error("GameState: could not move %s to slot 1 (error %d)" % [legacy + suffix, err])
		else:
			moved = true
	return moved


# ── Slots ──────────────────────────────────────────────────────────────

func set_active_slot(n: int) -> void:
	active_slot = clampi(n, 1, save_slots)
	save_path = slot_path(active_slot, saves_dir)


func delete_slot(n: int) -> void:
	var path := slot_path(n, saves_dir)
	for suffix in ["", ".bak", ".tmp"]:
		if FileAccess.file_exists(path + suffix):
			DirAccess.remove_absolute(path + suffix)


## What the title shows for slot n, without loading it: {"used": a file is there, "loadable": bool,
## "day": map_day, "saved_at": ISO local time}. A save from before v5 has no saved_at: the file's
## time stands in.
func slot_summary(n: int) -> Dictionary:
	var out := {"used": false, "loadable": false, "day": "", "saved_at": ""}
	var path := slot_path(n, saves_dir)
	for p in [path, path + ".bak"]:
		if not FileAccess.file_exists(p):
			continue
		out["used"] = true
		var env := _read_envelope(p)
		if env.is_empty():
			continue
		if env["version"] > SAVE_VERSION:
			return out
		out["loadable"] = true
		out["day"] = str(env["state"].get("map_day", DEFAULT_MAP_DAY))
		out["saved_at"] = env["saved_at"]
		if out["saved_at"] == "":
			var bias: int = Time.get_time_zone_from_system()["bias"]
			out["saved_at"] = Time.get_datetime_string_from_unix_time(FileAccess.get_modified_time(p) + bias * 60)
		return out
	return out


# ── Data loading ───────────────────────────────────────────────────────

func load_data(tuning_path: String = TUNING_PATH, hand_path: String = HAND_PATH, leaks_path: String = LEAKS_PATH) -> void:
	hearts_max_halves = DEFAULT_HEARTS_MAX_HALVES
	nunchi_cap = DEFAULT_NUNCHI_CAP
	hand = DEFAULT_HAND.duplicate()
	leaks = {}

	save_slots = slot_count()
	var tuning = _read_json(tuning_path)
	if typeof(tuning) != TYPE_DICTIONARY:
		push_error("GameState: could not read tuning from %s, using defaults" % tuning_path)
	else:
		hearts_max_halves = _tuning_int(tuning, "hearts_max_halves", 1, DEFAULT_HEARTS_MAX_HALVES)
		nunchi_cap = _tuning_int(tuning, "nunchi_cap", 1, DEFAULT_NUNCHI_CAP)

	var hand_data = _read_json(hand_path)
	if typeof(hand_data) != TYPE_ARRAY or hand_data.is_empty():
		push_error("GameState: could not read hand from %s, using built-in Act 1 hand" % hand_path)
	else:
		hand = _str_array(hand_data)

	var leaks_data = _read_json(leaks_path)
	if typeof(leaks_data) != TYPE_DICTIONARY:
		push_error("GameState: could not read leaks from %s, using none" % leaks_path)
	else:
		for person in leaks_data:
			if typeof(leaks_data[person]) == TYPE_ARRAY:
				leaks[str(person)] = _str_array(leaks_data[person])


func _read_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	return JSON.parse_string(FileAccess.get_file_as_string(path))


func _tuning_int(data: Dictionary, key: String, min_value: int, fallback: int) -> int:
	var v = data.get(key)
	if (typeof(v) == TYPE_INT or typeof(v) == TYPE_FLOAT) and float(v) == floorf(float(v)) and int(v) >= min_value:
		return int(v)
	push_error("GameState: tuning key '%s' missing or invalid, using %d" % [key, fallback])
	return fallback


# ── ❤️ Hearts ──────────────────────────────────────────────────────────

func damage(halves: int) -> void:
	if halves <= 0:
		push_warning("GameState.damage: halves must be > 0 (got %d)" % halves)
		return
	var before := hearts_halves
	hearts_halves = clampi(hearts_halves - halves, 0, hearts_max_halves)
	if hearts_halves != before:
		hearts_changed.emit(hearts_halves)
	if before > 0 and hearts_halves == 0:
		if in_fight:
			fight_lost.emit()
		else:
			player_died.emit()


func heal(halves: int) -> void:
	if halves <= 0:
		push_warning("GameState.heal: halves must be > 0 (got %d)" % halves)
		return
	var before := hearts_halves
	hearts_halves = clampi(hearts_halves + halves, 0, hearts_max_halves)
	if hearts_halves != before:
		hearts_changed.emit(hearts_halves)


# ── 👀 눈치 and 떡 ─────────────────────────────────────────────────────

## Returns the points that did not fit under the cap. They are simply lost (no DDEOK; 눈치 is
## never converted), and nunchi_lost tells the UI.
func add_nunchi(n: int) -> int:
	if n <= 0:
		push_warning("GameState.add_nunchi: n must be > 0 (got %d)" % n)
		return 0
	var filled := mini(n, nunchi_cap - nunchi)
	var overflow := n - filled
	if filled > 0:
		nunchi += filled
		nunchi_changed.emit(nunchi)
	if overflow > 0:
		nunchi_lost.emit(overflow)
	return overflow


func spend_nunchi(n: int) -> bool:
	if n <= 0:
		push_warning("GameState.spend_nunchi: n must be > 0 (got %d)" % n)
		return false
	if nunchi < n:
		return false
	nunchi -= n
	nunchi_changed.emit(nunchi)
	return true


## Hands over `n` units that came from no map (dev/<i>): spendable, never claimable.
func add_ddeok(n: int) -> void:
	if n <= 0:
		if n < 0:
			push_warning("GameState.add_ddeok: n must be >= 0 (got %d)" % n)
		return
	var pocket: Array = inventory["pocket"]
	var i := 0
	for k in n:
		while pocket.has("dev/%d" % i):
			i += 1
		pocket.append("dev/%d" % i)
	ddeok_changed.emit(ddeok)


## Dev only (--ddeok): the pocket becomes exactly `n` dev units.
func set_dev_ddeok(n: int) -> void:
	inventory["pocket"] = []
	add_ddeok(n)
	if n <= 0:
		ddeok_changed.emit(ddeok)


## DDEOK found on the map: one unit per source id.
func pick_up_ddeok(sources: Array) -> void:
	for s in sources:
		var id := str(s)
		if not inventory["pocket"].has(id):
			inventory["pocket"].append(id)
		if not ddeok_picked.has(id):
			ddeok_picked.append(id)
	ddeok_changed.emit(ddeok)


## Pays `n` DDEOK. False (and nothing changes) if n <= 0 or there is not enough. Only Store.buy calls this.
## Units that cannot be claimed go first, then the claimable ones; newest first within each.
func spend_ddeok(n: int) -> bool:
	if n <= 0:
		push_warning("GameState.spend_ddeok: n must be > 0 (got %d)" % n)
		return false
	if ddeok < n:
		return false
	var pocket: Array = inventory["pocket"]
	var claimable := claimable_ddeok()
	var left := n
	for keep_claimable in [true, false]:
		for i in range(pocket.size() - 1, -1, -1):
			if left > 0 and not (keep_claimable and claimable.has(pocket[i])):
				pocket.remove_at(i)
				left -= 1
	ddeok_changed.emit(ddeok)
	return true


## The pocket's units the wallet would take now.
func claimable_ddeok() -> Array:
	var claimed := wallet.claimed_sources() if wallet != null else PackedStringArray()
	return inventory.get("pocket", []).filter(func(s): return Wallet.is_claimable_source(s) and not claimed.has(s))


## Sends the claimable units to the wallet. False when there are none. ddeok_claim_finished follows:
## the wallet has written by then, and the claimed units have left the pocket.
func claim_ddeok() -> bool:
	var send := claimable_ddeok()
	if send.is_empty() or wallet == null:
		return false
	wallet.claim_finished.connect(_on_claim_finished, CONNECT_ONE_SHOT)
	wallet.claim(send)
	return true


func _on_claim_finished(result: Dictionary) -> void:
	var claimed: Array = result.get("claimed", [])
	if not claimed.is_empty():
		inventory["pocket"] = inventory["pocket"].filter(func(s): return not claimed.has(s))
		ddeok_changed.emit(ddeok)
		inventory_changed.emit()
	ddeok_claim_finished.emit(result)


## Sets what a shop has left of one item. Only Store.buy calls this.
func set_shop_stock(shop_id: String, item_id: String, left: int) -> void:
	if not shop_stock.has(shop_id):
		shop_stock[shop_id] = {}
	shop_stock[shop_id][item_id] = maxi(left, 0)


# ── 🔒 Secrets ─────────────────────────────────────────────────────────

## Returns true only when a held card was lost by this call.
func lose_secret(card: String, by: String = "") -> bool:
	if not hand.has(card):
		push_error("GameState.lose_secret: unknown card '%s'" % card)
		return false
	var held := secrets_held.has(card)
	if held:
		secrets_held.erase(card)
	var who := by if by != "" else current_boss
	if who != "":
		_teach(card, who)
		for other in leaks.get(who, []):
			_teach(card, other)
	if held:
		secret_lost.emit(card, who)
	return held


func _teach(card: String, person: String) -> void:
	if not secrets_known_by.has(card):
		secrets_known_by[card] = _str_array([])
	var people: Array = secrets_known_by[card]
	if not people.has(person):
		people.append(person)


func has_secret(card: String) -> bool:
	return secrets_held.has(card)


func knows(person: String, card: String) -> bool:
	return secrets_known_by.has(card) and secrets_known_by[card].has(person)


## In hand order.
func cards_known_by(person: String) -> Array[String]:
	var result: Array[String] = []
	for card in hand:
		if knows(person, card):
			result.append(card)
	return result


func set_boss(id: String) -> void:
	current_boss = id


# ── ⚔️ Fights ─────────────────────────────────────────────────────────

func begin_fight(boss_id: String) -> void:
	current_boss = boss_id
	in_fight = true
	fight_snapshot = {"hearts_halves": hearts_halves, "nunchi": nunchi,
			"inventory": inventory.duplicate(true), "notes": notes.duplicate()}


func retry_fight() -> bool:
	if not in_fight or fight_snapshot.is_empty():
		push_error("GameState.retry_fight: no fight in progress")
		return false
	hearts_halves = int(fight_snapshot["hearts_halves"])
	nunchi = int(fight_snapshot["nunchi"])
	if fight_snapshot.has("inventory"):
		inventory = Inventory.normalize(fight_snapshot["inventory"])
		notes = _str_array(fight_snapshot.get("notes", []))
		inventory_changed.emit()
	hearts_changed.emit(hearts_halves)
	nunchi_changed.emit(nunchi)
	ddeok_changed.emit(ddeok)
	return true


func end_fight(boss_id: String, outcome: String, score: int) -> bool:
	if not OUTCOMES.has(outcome):
		push_error("GameState.end_fight: unknown outcome '%s'" % outcome)
		return false
	in_fight = false
	fight_snapshot = {}
	if not scores.has(boss_id) or score > int(scores[boss_id]):
		scores[boss_id] = score
	if outcome == "revenge" or not outcomes.has(boss_id):
		outcomes[boss_id] = outcome
	if outcome == "revenge" and hearts_halves < hearts_max_halves:
		heal(hearts_max_halves - hearts_halves)
	last_rewards = []
	for reward in Items.rewards(boss_id, outcome):
		var unless: String = reward["unless_equipped_kind"]
		if unless != "" and equipped_of_kind(unless) != "":
			continue
		if give_item(reward["item"]):
			last_rewards.append(reward["item"])
	return true


# ── Small helpers ──────────────────────────────────────────────────────

func add_note(id: String) -> void:
	if not notes.has(id):
		notes.append(id)


func has_note(id: String) -> bool:
	return notes.has(id)


# ── Items ──────────────────────────────────────────────────────────────

func has_bag() -> bool:
	return Inventory.has_bag(inventory)


func has_notebook() -> bool:
	return Inventory.has_notebook(inventory)


## The equipped item of this kind ("bag" or "notebook"), or "".
func equipped_of_kind(kind: String) -> String:
	match kind:
		"bag":
			return str(inventory["bag"])
		"notebook":
			return str(inventory["notebook"])
	return ""


## Hands over a container (see Inventory.give_result: equip, nest or upgrade) or stores a health
## item. False when nothing changed (already carried, no room, unknown id). A swap needs a choice
## of what to drop, so it is not done here (see Inventory.swap).
func give_item(id: String) -> bool:
	var done := false
	if Items.is_heal(id):
		done = Inventory.store(inventory, id) != ""
	else:
		done = Inventory.give(inventory, id)
	if done:
		inventory_changed.emit()
	return done


## Puts a health item in a container with room: the container's key ("bag" / "case"), or "" if none has.
func store_heal(id: String) -> String:
	var key := Inventory.store(inventory, id)
	if key != "":
		inventory_changed.emit()
	return key


func can_keep_note() -> bool:
	return has_notebook() and notes.size() < Inventory.notebook_pages(inventory)


## Writes a note on the next page. False if there is no notebook or no page left.
func keep_note(id: String) -> bool:
	if not can_keep_note() or notes.has(id):
		return false
	notes.append(id)
	inventory_changed.emit()
	return true


## Takes a note off its page (the caller drops or destroys it).
func remove_note(id: String) -> bool:
	if not notes.has(id):
		return false
	notes.erase(id)
	inventory_changed.emit()
	return true


## The note is destroyed and is never dealt again in this save.
func destroy_note(id: String) -> void:
	notes.erase(id)
	if not destroyed_notes.has(id):
		destroyed_notes.append(id)
	inventory_changed.emit()


## Takes one health item out of container `key` (to use it or put it down).
func take_out_item(key: String, id: String) -> bool:
	var ok := Inventory.remove_unit(inventory, key, id)
	if ok:
		inventory_changed.emit()
	return ok


## Heals by a health item's amount. False (and nothing happens) at full hearts or for a non-health id.
func apply_heal_item(id: String) -> bool:
	if not Items.is_heal(id) or hearts_halves >= hearts_max_halves:
		return false
	heal(Items.heal_halves(id))
	return true


## Uses one health item from any container, by quick_heal_order. {"result": "healed" | "full" | "none",
## "item": id, "halves": int}: "full" = hearts were full (nothing used), "none" = nothing to use.
func quick_heal() -> Dictionary:
	if hearts_halves >= hearts_max_halves:
		return {"result": "full"}
	var best := {}
	for e in Inventory.heal_entries(inventory):
		var h := Items.heal_halves(e["id"])
		if best.is_empty():
			best = e
		elif quick_heal_order == "highest_first" and h > Items.heal_halves(best["id"]):
			best = e
		elif quick_heal_order != "highest_first" and h < Items.heal_halves(best["id"]):
			best = e
	if best.is_empty():
		return {"result": "none"}
	take_out_item(best["key"], best["id"])
	var halves := Items.heal_halves(best["id"])
	heal(halves)
	return {"result": "healed", "item": best["id"], "halves": halves}


## Notes the spot dealer must not deal: kept, thrown away, or lying on the ground.
func notes_unavailable() -> Array:
	var out: Array = notes.duplicate()
	for id in destroyed_notes:
		if not out.has(id):
			out.append(id)
	for d in dropped:
		if d.get("kind") == "note" and not out.has(d.get("id")):
			out.append(d.get("id"))
	return out


## Boram leaves Map 01 (the day changes): what lies on the ground is gone for good.
func leave_map() -> void:
	for d in dropped:
		if d.get("kind") == "note" and not destroyed_notes.has(d.get("id")):
			destroyed_notes.append(d.get("id"))
	if not dropped.is_empty():
		dropped = []
		inventory_changed.emit()


func unlock_codex(id: String) -> void:
	if not codex.has(id):
		codex.append(id)


func mark_collected(map_key: String, id: String) -> void:
	if not collected.has(map_key):
		collected[map_key] = _str_array([])
	if not collected[map_key].has(id):
		collected[map_key].append(id)


func is_collected(map_key: String, id: String) -> bool:
	return collected.has(map_key) and collected[map_key].has(id)


func mark_talked(id: String) -> void:
	if not talked.has(id):
		talked.append(id)


func has_talked(id: String) -> bool:
	return talked.has(id)


func add_item(id: String) -> void:
	if not owned_items.has(id):
		owned_items.append(id)


func owns_item(id: String) -> bool:
	return owned_items.has(id)


func set_progress(id: String) -> void:
	progress = id


# ── Resets ─────────────────────────────────────────────────────────────

func _default_state() -> Dictionary:
	return {
		"hearts_halves": hearts_max_halves,
		"nunchi": 0,
		"secrets_held": hand.duplicate(),
		"secrets_known_by": {},
		"spawn_seed": 0,
		"map_day": DEFAULT_MAP_DAY,
		"collected": {},
		"notes": _str_array([]),
		"inventory": Inventory.empty(),
		"destroyed_notes": _str_array([]),
		"dropped": [],
		"ddeok_picked": _str_array([]),
		"shop_stock": Store.starting_stock_all(),
		"talked": _str_array([]),
		"owned_items": _str_array([]),
		"scores": {},
		"outcomes": {},
		"progress": "",
		"codex": _str_array([]),
		"current_boss": "",
		"in_fight": false,
		"fight_snapshot": {},
		"party_snapshot": {},
	}


func _current_state() -> Dictionary:
	var state := {}
	for key in _default_state():
		state[key] = _deep_copy(get(key))
	return state


func _apply_state(state: Dictionary) -> void:
	for key in state:
		set(key, state[key])


func new_game() -> void:
	_apply_state(_default_state())
	progress = "scene_01"


## A death in the party (progress "party" with a checkpoint) puts the party-start state back and
## stays in the party; a death anywhere else is the usual reset to Scene 01.
func death_reset() -> void:
	if in_party():
		restore_party_snapshot()
		state_reset.emit()
		inventory_changed.emit()
		return
	_death_reset_keeping(PERSISTS_THROUGH_DEATH)


func in_party() -> bool:
	return progress == "party" and not party_snapshot.is_empty()


## Remembers the state at party start (03-A). Everything in PARTY_KEYS, deep-copied.
func take_party_snapshot() -> void:
	party_snapshot = {}
	for key in PARTY_KEYS:
		party_snapshot[key] = _deep_copy(get(key))


## Puts the checkpoint back (a party death, or a relaunch inside the party). False without one.
func restore_party_snapshot() -> bool:
	if party_snapshot.is_empty():
		return false
	for key in PARTY_KEYS:
		set(key, _deep_copy(party_snapshot[key]))
	in_fight = false
	fight_snapshot = {}
	hearts_changed.emit(hearts_halves)
	nunchi_changed.emit(nunchi)
	ddeok_changed.emit(ddeok)
	inventory_changed.emit()
	return true


func _death_reset_keeping(keep: Array[String]) -> void:
	var kept := {}
	for key in keep:
		kept[key] = _deep_copy(get(key))
	_apply_state(_default_state())
	_apply_state(kept)
	progress = "scene_01"
	state_reset.emit()
	inventory_changed.emit()


func _deep_copy(v: Variant) -> Variant:
	return v.duplicate(true) if v is Array or v is Dictionary else v


# ── Saving ─────────────────────────────────────────────────────────────

## A save or its backup is there (load_game falls back to the .bak).
func has_save() -> bool:
	return FileAccess.file_exists(save_path) or FileAccess.file_exists(save_path + ".bak")


func save_game() -> Error:
	var envelope := {
		"game": GAME_ID,
		"save_version": SAVE_VERSION,
		"state_version": STATE_VERSION,
		"saved_at": Time.get_datetime_string_from_system(),
		"slot": active_slot,
		"state": _current_state(),
	}
	var dir := save_path.get_base_dir()
	if not DirAccess.dir_exists_absolute(dir):
		var made := DirAccess.make_dir_recursive_absolute(dir)
		if made != OK:
			return made
	var tmp_path := save_path + ".tmp"
	var file := FileAccess.open(tmp_path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(envelope, "\t"))
	var write_err := file.get_error()
	file.close()
	if write_err != OK:
		DirAccess.remove_absolute(tmp_path)
		return write_err
	if FileAccess.file_exists(save_path):
		var copied := DirAccess.copy_absolute(save_path, save_path + ".bak")
		if copied != OK:
			DirAccess.remove_absolute(tmp_path)
			return copied
	var renamed := DirAccess.rename_absolute(tmp_path, save_path)
	if renamed != OK:
		DirAccess.remove_absolute(tmp_path)
	return renamed


## OK; ERR_FILE_NOT_FOUND; ERR_FILE_CORRUPT (state untouched);
## ERR_UNAVAILABLE (save written by a newer version; file untouched).
func load_game() -> Error:
	var candidates: Array[String] = []
	for path in [save_path, save_path + ".bak"]:
		if FileAccess.file_exists(path):
			candidates.append(path)
	if candidates.is_empty():
		return ERR_FILE_NOT_FOUND
	for path in candidates:
		var env := _read_envelope(path)
		if env.is_empty():
			continue
		var version: int = env["version"]
		var state: Dictionary = env["state"]
		if version > SAVE_VERSION:
			return ERR_UNAVAILABLE
		while version < SAVE_VERSION:
			state = _migrate(state, version)
			version += 1
		_apply_state(_normalize(state))
		return OK
	return ERR_FILE_CORRUPT


## {"version": int, "state": Dictionary, "saved_at": String} from a save file, or {} if it is not one.
func _read_envelope(path: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(path)) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return {}
	var parsed: Dictionary = json.data
	if not parsed.has("save_version"):
		return {"version": 0, "state": parsed, "saved_at": ""}
	if parsed.get("game") != GAME_ID or typeof(parsed["save_version"]) != TYPE_FLOAT \
			or typeof(parsed.get("state")) != TYPE_DICTIONARY or int(parsed["save_version"]) < 0:
		return {}
	return {"version": int(parsed["save_version"]), "state": parsed["state"], "saved_at": str(parsed.get("saved_at", ""))}


func _migrate(state: Dictionary, from_version: int) -> Dictionary:
	match from_version:
		0:
			return _migrate_0_to_1(state)
		1:
			return _migrate_1_to_2(state)
		2:
			return _migrate_2_to_3(state)
		3:
			return _migrate_3_to_4(state)
		4:
			return _migrate_4_to_5(state)
		5:
			return _migrate_5_to_6(state)
	push_error("GameState: no migration from save version %d" % from_version)
	return state


## Version 0 was a bare state dictionary with no envelope. The field set is
## unchanged, so this only unwraps; renames from later versions go in their own step.
func _migrate_0_to_1(state: Dictionary) -> Dictionary:
	return state


## Version 2 added the item system. Old saves get an empty inventory: no bag, no notebook, so no
## kept notes (notes now means the notes in the notebook), nothing destroyed, nothing on the ground.
func _migrate_1_to_2(state: Dictionary) -> Dictionary:
	state["inventory"] = Inventory.empty()
	state["notes"] = []
	state["destroyed_notes"] = []
	state["dropped"] = []
	return state


## Version 3 added the shop: old saves get every shop's full starting stock.
func _migrate_2_to_3(state: Dictionary) -> Dictionary:
	state["shop_stock"] = Store.starting_stock_all()
	return state


## Version 4 added the party checkpoint: old saves have none (outside the party there is none).
func _migrate_3_to_4(state: Dictionary) -> Dictionary:
	state["party_snapshot"] = {}
	return state


## Version 5 added the save slots: saved_at and slot, beside the state in the file. The state is
## unchanged; the next save writes both.
func _migrate_4_to_5(state: Dictionary) -> Dictionary:
	return state


## Version 6 made DDEOK units in the pocket: a balance of N becomes N units legacy/<i> (spendable,
## never claimable), in the live inventory and in both snapshots. A v5 fight snapshot did not hold
## DDEOK (none can be spent in a fight), so it gets the live pocket.
func _migrate_5_to_6(state: Dictionary) -> Dictionary:
	var pocket := _legacy_units(state.get("ddeok", 0))
	if typeof(state.get("inventory")) != TYPE_DICTIONARY:
		state["inventory"] = Inventory.empty()
	state["inventory"]["pocket"] = pocket
	var fight = state.get("fight_snapshot")
	if typeof(fight) == TYPE_DICTIONARY and typeof(fight.get("inventory")) == TYPE_DICTIONARY:
		fight["inventory"]["pocket"] = pocket.duplicate()
	var party = state.get("party_snapshot")
	if typeof(party) == TYPE_DICTIONARY and typeof(party.get("inventory")) == TYPE_DICTIONARY:
		party["inventory"]["pocket"] = _legacy_units(party.get("ddeok", 0))
		party.erase("ddeok")
	state.erase("ddeok")
	return state


func _legacy_units(balance: Variant) -> Array:
	var out: Array = []
	for i in maxi(_as_int(balance, 0), 0):
		out.append("legacy/%d" % i)
	return out


## Fill missing keys with defaults, drop unknown keys, check types, clamp, dedupe.
func _normalize(raw: Dictionary) -> Dictionary:
	var out := _default_state()
	for key in out:
		if not raw.has(key):
			continue
		var v = raw[key]
		match key:
			"hearts_halves":
				out[key] = clampi(_as_int(v, out[key]), 0, hearts_max_halves)
			"nunchi":
				out[key] = clampi(_as_int(v, out[key]), 0, nunchi_cap)
			"spawn_seed":
				out[key] = _as_int(v, out[key])
			"progress", "current_boss":
				if typeof(v) == TYPE_STRING:
					out[key] = v
			"map_day":
				if typeof(v) == TYPE_STRING and v != "":
					out[key] = v
			"in_fight":
				if typeof(v) == TYPE_BOOL:
					out[key] = v
			"secrets_held":
				if typeof(v) == TYPE_ARRAY:
					out[key] = _only_hand(_str_array(v))
			"notes", "talked", "owned_items", "codex", "destroyed_notes", "ddeok_picked":
				if typeof(v) == TYPE_ARRAY:
					out[key] = _str_array(v)
			"inventory":
				out[key] = Inventory.normalize(v)
			"shop_stock":
				if typeof(v) == TYPE_DICTIONARY:
					for shop in v:
						if typeof(v[shop]) == TYPE_DICTIONARY:
							out[key][str(shop)] = out[key].get(str(shop), {})
							for item in v[shop]:
								if typeof(v[shop][item]) == TYPE_INT or typeof(v[shop][item]) == TYPE_FLOAT:
									out[key][str(shop)][str(item)] = maxi(int(v[shop][item]), 0)
			"dropped":
				if typeof(v) == TYPE_ARRAY:
					for d in v:
						if typeof(d) == TYPE_DICTIONARY and ["item", "note"].has(d.get("kind")) \
								and typeof(d.get("id")) == TYPE_STRING and typeof(d.get("room")) == TYPE_STRING \
								and (typeof(d.get("x")) == TYPE_FLOAT or typeof(d.get("x")) == TYPE_INT):
							out[key].append({"kind": d["kind"], "id": d["id"], "room": d["room"], "x": float(d["x"])})
			"secrets_known_by":
				if typeof(v) == TYPE_DICTIONARY:
					for card in v:
						if hand.has(card) and typeof(v[card]) == TYPE_ARRAY:
							out[key][card] = _str_array(v[card])
			"collected":
				if typeof(v) == TYPE_DICTIONARY:
					for map_key in v:
						if typeof(v[map_key]) == TYPE_ARRAY:
							out[key][str(map_key)] = _str_array(v[map_key])
			"scores":
				if typeof(v) == TYPE_DICTIONARY:
					for boss in v:
						if typeof(v[boss]) == TYPE_INT or typeof(v[boss]) == TYPE_FLOAT:
							out[key][str(boss)] = int(v[boss])
			"outcomes":
				if typeof(v) == TYPE_DICTIONARY:
					for boss in v:
						if OUTCOMES.has(v[boss]):
							out[key][str(boss)] = v[boss]
			"party_snapshot":
				if typeof(v) == TYPE_DICTIONARY and v.has("hearts_halves") and v.has("inventory"):
					var inner := _normalize(_party_raw(v))
					for pk in PARTY_KEYS:
						out[key][pk] = inner[pk]
			"fight_snapshot":
				if typeof(v) == TYPE_DICTIONARY and v.has("hearts_halves") and v.has("nunchi"):
					out[key] = {
						"hearts_halves": clampi(_as_int(v["hearts_halves"], hearts_max_halves), 0, hearts_max_halves),
						"nunchi": clampi(_as_int(v["nunchi"], 0), 0, nunchi_cap),
					}
					if v.has("inventory"):
						out[key]["inventory"] = Inventory.normalize(v["inventory"])
						out[key]["notes"] = _str_array(v["notes"]) if typeof(v.get("notes")) == TYPE_ARRAY else _str_array([])
	if out["in_fight"] and out["fight_snapshot"].is_empty():
		out["in_fight"] = false
	if not out["in_fight"]:
		out["fight_snapshot"] = {}
	return out


## Only the party keys of a stored snapshot, for _normalize to check like a full state.
func _party_raw(v: Dictionary) -> Dictionary:
	var raw := {}
	for pk in PARTY_KEYS:
		if v.has(pk):
			raw[pk] = v[pk]
	return raw


func _as_int(v: Variant, fallback: int) -> int:
	if typeof(v) == TYPE_INT:
		return v
	if typeof(v) == TYPE_FLOAT and v == floorf(v):
		return int(v)
	return fallback


func _only_hand(cards: Array[String]) -> Array[String]:
	var result: Array[String] = []
	for card in cards:
		if hand.has(card):
			result.append(card)
	return result


## Strings only, first occurrence wins.
func _str_array(source: Array) -> Array[String]:
	var result: Array[String] = []
	for item in source:
		if typeof(item) == TYPE_STRING and not result.has(item):
			result.append(item)
	return result
