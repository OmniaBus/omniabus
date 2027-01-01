class_name UpdateCheck
extends Node
## Is there a newer build in the player's channel (ADR 0021 §7, step 1: a hint with a link)?
## Node `Game.updates`. Asks at most every CHECK_EVERY_S from the main menu, or on the button in the
## settings. The last signed answer is kept in user://updates/ and checked again at every start.
## Only packages have updates: a build from source, or one without built-in keys, is OFF.

signal changed

enum {OFF, UNKNOWN, CHECKING, CURRENT, AVAILABLE, WAITING, UNVERIFIABLE, FAILED}

const BASE_URL := "https://cdn-game.omniabus.org/v1/"
const DOWNLOAD_PAGE := "https://omniabus.org/download"
const TRUSTED_KEYS := "res://updates/trusted_keys.json"
const CHECK_EVERY_S := 6 * 3600
const TIMEOUT_S := 15.0
const UNREADABLE := "Die Antwort des Servers ist unlesbar."

## State, one of the constants above. WAITING: the player changed from Test to Stabil and plays a
## newer build than the newest Stabil release; an older one is never offered (ADR 0021 §1).
var status := OFF
var reason := ""  # FAILED: why, for the settings
var latest := {}  # shown() is AVAILABLE: UpdateFeed.read_feed of the newer build
var settings := {}  # Game.settings
var cache_dir := "user://updates"
## Transfer with the signature of ModHttp.fetch; tests replace it.
var fetch: Callable

var _install := {}
var _trusted := {}  # {backup: PEM, list: envelope}
var _keys := {}  # UpdateFeed.read_keys, the newest list seen
var _last_check := 0
var _running := false
var _before := UNKNOWN  # `status` before the running check
var _envelope := PackedByteArray()  # the signed file behind `latest`


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if fetch.is_null():
		var http := ModHttp.new()
		http.stall_timeout = TIMEOUT_S
		add_child(http)
		fetch = http.fetch
	setup(InstallInfo.read(), load_trusted(TRUSTED_KEYS))


static func load_trusted(path: String) -> Dictionary:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d if d is Dictionary else {}


## `install`: InstallInfo.read(); `trusted`: content of trusted_keys.json ({} = no keys yet).
func setup(install: Dictionary, trusted: Dictionary) -> void:
	_install = install
	_trusted = trusted
	_keys = {}
	status = OFF
	if install.is_empty() or not trusted.get("backup") is String or not trusted.get("list") is Dictionary:
		return
	var built_in := UpdateFeed.read_keys(JSON.stringify(trusted.list).to_utf8_buffer(), trusted.backup)
	if built_in.has("error"):
		push_error("updates: the built-in key list is not valid")
		return
	_keys = built_in
	_take_keys(_read_cache("keys.json"))
	status = UNKNOWN
	var cfg := ConfigFile.new()
	if cfg.load(cache_dir.path_join("check.cfg")) == OK:
		var t: Variant = cfg.get_value("check", channel(), 0)
		_last_check = t if t is int else 0
	var cached := _read_cache(channel() + ".json")
	if not cached.is_empty() and not _evaluate(cached):
		_last_check = 0  # e.g. signed by a key that is no longer valid: ask again


## Whether this game can have updates at all (the settings show the category only then).
func enabled() -> bool:
	return status != OFF


## The state to show: what was known before, while a check is running.
func shown() -> int:
	return _before if status == CHECKING else status


## The channel looked at: the player's choice, else the one of the package.
func channel() -> String:
	var chosen: String = settings.get("update_channel", "")
	return chosen if chosen in UpdateFeed.CHANNELS else _install.get("channel", "stable")


## The main menu came up: checks if that is allowed and due.
func check_if_due() -> void:
	var age := int(Time.get_unix_time_from_system()) - _last_check
	if enabled() and settings.get("update_check", true) and (age < 0 or age >= CHECK_EVERY_S):
		check()


## Asks now. Ends with `changed`; an answer that does not count leaves what was known before.
func check() -> void:
	if not enabled() or _running:
		return
	_running = true
	_before = status
	status = CHECKING
	changed.emit()
	var asked := channel()
	var r := await _ask(asked)
	while asked != channel():  # changed in the settings meanwhile
		_forget()
		asked = channel()
		r = await _ask(asked)
	_running = false
	if r.error == UpdateFeed.UNTRUSTED:
		status = UNVERIFIABLE
		reason = ""
		latest = {}
		# The next start must neither show the older answer nor wait: it may be a newer game.
		DirAccess.remove_absolute(cache_dir.path_join(asked + ".json"))
	elif r.error.is_empty():
		_evaluate(r.body)
		_write_cache(asked + ".json", r.body)
	else:
		_keep_known(r.error)
	if not r.answered:
		changed.emit()
		return
	_last_check = int(Time.get_unix_time_from_system())
	var cfg := ConfigFile.new()
	cfg.set_value("check", asked, 0 if status == UNVERIFIABLE else _last_check)
	DirAccess.make_dir_recursive_absolute(cache_dir)
	cfg.save(cache_dir.path_join("check.cfg"))
	changed.emit()


## The setting `update_channel` changed: forget the other channel's answer and ask.
func channel_changed() -> void:
	if enabled():
		_forget()
		changed.emit()
		check()


## Text and tone for the settings.
func describe() -> Dictionary:
	match status:
		CHECKING:
			return {"text": "Es wird nachgesehen …", "tone": "normal"}
		CURRENT:
			return {"text": "Das Spiel ist aktuell.", "tone": "ok"}
		AVAILABLE:
			return {"text": "Version %s ist da.%s" % [latest.version, " " + reason if not reason.is_empty() else ""], "tone": "ok"}
		WAITING:
			return {"text": "Dein Stand ist neuer als die letzte Stabil-Version. Die nächste wird dir angeboten." if channel() == "stable"
				else "Dein Stand ist neuer als die letzte Test-Version. Die nächste wird dir angeboten.", "tone": "normal"}
		UNVERIFIABLE:
			return {"text": "Das Update kann nicht geprüft werden. Bitte auf der Download-Seite nachsehen.", "tone": "warn"}
		FAILED:
			return {"text": "Nicht nachgesehen: %s" % reason, "tone": "warn"}
	return {"text": "", "tone": "normal"}


## Where the button of the hint leads.
func page() -> String:
	return latest.page if shown() == AVAILABLE else DOWNLOAD_PAGE


## The two files for one channel: {error: "", UpdateFeed.UNTRUSTED or a sentence, body, answered:
## whether this counts as asked, so that the next time is in CHECK_EVERY_S}.
func _ask(asked: String) -> Dictionary:
	# Without the current key list nothing counts: a stolen key must not live on because
	# somebody removed the list that withdraws it.
	var list: Dictionary = await fetch.call(BASE_URL + "keys.json", UpdateFeed.MAX_BYTES)
	var problem := _transfer_problem(list)
	if problem.is_empty():
		var taken := _take_keys(list.body)
		if taken == UpdateFeed.UNTRUSTED:
			return {"error": taken, "answered": true}
		problem = UNREADABLE if not taken.is_empty() else ""
	if not problem.is_empty():
		return {"error": problem, "answered": false}
	var answer: Dictionary = await fetch.call(BASE_URL + asked + ".json", UpdateFeed.MAX_BYTES)
	if answer.error.is_empty() and answer.code == 404:
		return {"error": "In diesem Kanal gibt es noch keine Version.", "answered": true}
	problem = _transfer_problem(answer)
	if not problem.is_empty():
		return {"error": problem, "answered": false}
	var error: String = UpdateFeed.read_feed(answer.body, _keys.keys[asked], asked).get("error", "")
	if error == UpdateFeed.GARBAGE:
		error = UNREADABLE
	return {"error": error, "body": answer.body, "answered": error != UNREADABLE}


func _forget() -> void:
	latest = {}
	reason = ""
	_last_check = 0
	_before = UNKNOWN
	if not _running:
		status = UNKNOWN


## No answer that counts. A hint that was shown stays: the newer build is still there, unless the
## key that signed it was withdrawn just now.
func _keep_known(problem: String) -> void:
	var stays := _before == UNVERIFIABLE or _before == AVAILABLE and _evaluate(_envelope)
	if stays:
		status = _before
	else:
		status = FAILED
		latest = {}
	reason = problem


## Takes a signed file of the current channel; false (and no change) if it does not count.
func _evaluate(bytes: PackedByteArray) -> bool:
	var d := UpdateFeed.read_feed(bytes, _keys.keys[channel()], channel())
	if d.has("error"):
		return false
	reason = ""
	latest = {}
	if d.build > _install.build:
		status = AVAILABLE
		latest = d
		_envelope = bytes
	elif d.build < _install.build and channel() != _install.channel:
		status = WAITING
	else:
		status = CURRENT
	return true


## "" if the transfer brought a file, else a sentence.
static func _transfer_problem(r: Dictionary) -> String:
	if not r.error.is_empty():
		return "Keine Verbindung zum Update-Server."
	return "" if r.code == 200 else "Der Update-Server antwortet mit Fehler %d." % r.code


## Accepts a key list with a higher number. "" or the UpdateFeed error; an older list is no error
## (a cache on the way), it just does not count.
func _take_keys(bytes: PackedByteArray) -> String:
	if bytes.is_empty():
		return UpdateFeed.GARBAGE
	var d := UpdateFeed.read_keys(bytes, _trusted.backup)
	if d.has("error"):
		return d.error
	if d.number > _keys.number:
		_keys = d
		_write_cache("keys.json", bytes)
	return ""


func _read_cache(file: String) -> PackedByteArray:
	var path := cache_dir.path_join(file)
	return FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()


func _write_cache(file: String, bytes: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(cache_dir)
	var f := FileAccess.open(cache_dir.path_join(file), FileAccess.WRITE)
	if f != null:
		f.store_buffer(bytes)
