# The wallet layer (Build 7a-2): where claimed DDEOK goes. One interface, two backends: Virtual (a
# file per install, shared by every save slot) and Sui (a stub; not built yet).
#
# A DDEOK unit is a source id (act1/<map>/<day>/ddeok_<i>). A wallet takes each source once.
# claim() answers with the claim_finished signal, so an asynchronous on-chain backend fits later;
# connect before calling. This file must not name the GameState autoload (it is compiled before it).
#
# SPDX-License-Identifier: AGPL-3.0-or-later
class_name Wallet
extends RefCounted

## {"claimed": [source ids], "rejected": [source ids]}, plus "error" when the backend could not run.
signal claim_finished(result: Dictionary)

const PATH := "user://wallet.json"
const SANDBOX_PATH := "user://sandbox/wallet.json"
const VERSION := 1
## Units that were never dealt from a map: balances from old saves and --ddeok / dev hand-outs.
const UNCLAIMABLE_PREFIXES: Array[String] = ["legacy/", "dev/"]
const NOT_AVAILABLE := "not available"


## Could this source ever be claimed (by a wallet that has not taken it yet)?
static func is_claimable_source(source: String) -> bool:
	if source == "":
		return false
	for prefix in UNCLAIMABLE_PREFIXES:
		if source.begins_with(prefix):
			return false
	return true


func backend_name() -> String:
	return NOT_AVAILABLE


func claimed_sources() -> PackedStringArray:
	return PackedStringArray()


func balance() -> int:
	return 0


func claim(sources: Array) -> void:
	claim_finished.emit({"claimed": [], "rejected": sources.duplicate(), "error": NOT_AVAILABLE})


## {"version", "wallet_id", "balance", "claimed_sources"} in one JSON file, written atomically with a
## .bak like the save. Read from disk every time. A file that cannot be read (damaged with no good
## .bak, or from a newer version) is left untouched and nothing can be claimed.
class Virtual extends Wallet:
	var path: String


	func _init(file_path: String = Wallet.PATH) -> void:
		path = file_path


	func backend_name() -> String:
		return "virtual"


	func wallet_id() -> String:
		return str(_load().get("wallet_id", ""))


	func claimed_sources() -> PackedStringArray:
		return PackedStringArray(_load().get("claimed_sources", []))


	func balance() -> int:
		return int(_load().get("balance", 0))


	func claim(sources: Array) -> void:
		var data := _load()
		var claimed: Array = []
		var rejected: Array = []
		for s in sources:
			var id := str(s)
			if data.is_empty() or not Wallet.is_claimable_source(id) or data["claimed_sources"].has(id) or claimed.has(id):
				rejected.append(id)
			else:
				claimed.append(id)
		if not claimed.is_empty():
			data["claimed_sources"].append_array(claimed)
			data["balance"] = int(data["balance"]) + claimed.size()
			var err := _write(data)
			if err != OK:
				push_error("Wallet: could not write %s (error %d)" % [path, err])
				rejected.append_array(claimed)
				claimed = []
		claim_finished.emit({"claimed": claimed, "rejected": rejected})


	## The wallet's data; created (with a new random id) when there is no file yet. {} if unreadable.
	func _load() -> Dictionary:
		var found := false
		for p in [path, path + ".bak"]:
			if not FileAccess.file_exists(p):
				continue
			found = true
			var data := _parse(p)
			if data.is_empty():
				continue
			if int(data["version"]) > Wallet.VERSION:
				return {}
			return data
		if found:
			push_error("Wallet: %s cannot be read; it is left as it is" % path)
			return {}
		var made := {"version": Wallet.VERSION, "wallet_id": Crypto.new().generate_random_bytes(16).hex_encode(),
				"balance": 0, "claimed_sources": []}
		var err := _write(made)
		if err != OK:
			push_error("Wallet: could not create %s (error %d)" % [path, err])
		return made


	## The file's contents if they are a wallet, else {}.
	func _parse(p: String) -> Dictionary:
		var json := JSON.new()
		if json.parse(FileAccess.get_file_as_string(p)) != OK or typeof(json.data) != TYPE_DICTIONARY:
			return {}
		var d: Dictionary = json.data
		if typeof(d.get("version")) != TYPE_FLOAT or typeof(d.get("wallet_id")) != TYPE_STRING \
				or typeof(d.get("balance")) != TYPE_FLOAT or typeof(d.get("claimed_sources")) != TYPE_ARRAY:
			return {}
		d["version"] = int(d["version"])
		d["balance"] = int(d["balance"])
		return d


	func _write(data: Dictionary) -> Error:
		var dir := path.get_base_dir()
		if not DirAccess.dir_exists_absolute(dir):
			var made := DirAccess.make_dir_recursive_absolute(dir)
			if made != OK:
				return made
		var tmp := path + ".tmp"
		var file := FileAccess.open(tmp, FileAccess.WRITE)
		if file == null:
			return FileAccess.get_open_error()
		file.store_string(JSON.stringify(data, "\t"))
		var write_err := file.get_error()
		file.close()
		if write_err != OK:
			DirAccess.remove_absolute(tmp)
			return write_err
		# A damaged main file never replaces the good .bak.
		if FileAccess.file_exists(path) and not _parse(path).is_empty():
			var copied := DirAccess.copy_absolute(path, path + ".bak")
			if copied != OK:
				DirAccess.remove_absolute(tmp)
				return copied
		var renamed := DirAccess.rename_absolute(tmp, path)
		if renamed != OK:
			DirAccess.remove_absolute(tmp)
		return renamed


## The on-chain backend, not built yet: the base class's "not available" answers.
class Sui extends Wallet:
	pass
