class_name InstallInfo
## What a package says about itself (ADR 0021 §2): install.json beside the executable, on macOS
## in the Resources folder of the app. Builds from source have none: no build number, no updates.
##   {"build": 112, "channel": "test" | "stable", "platform": "windows-x86_64"}

const FILE := "install.json"
const CHANNELS: Array[String] = ["test", "stable"]

static var _cached = null  # Dictionary once read


## {build: int, channel, platform}, or {} for a build from source (or an unreadable file).
static func read() -> Dictionary:
	if _cached == null:
		_cached = parse(_read_file(_path()))
	return _cached


static func parse(text: String) -> Dictionary:
	var json := JSON.new()  # parse_string would log an error for an empty text
	if text.is_empty() or json.parse(text) != OK or not json.data is Dictionary:
		return {}
	var d: Dictionary = json.data
	var build: Variant = d.get("build")
	if not (build is float or build is int) or build < 1 or build != floorf(build) \
			or not d.get("channel") in CHANNELS or not d.get("platform") is String:
		return {}
	return {"build": int(build), "channel": d.channel, "platform": d.platform}


## The version shown to the player: "0.4.0", a Test build "0.4.0-test.112" (ADR 0021 §1).
## BusPackage.get_game_version() stays the plain one, which mods and map data are compared with.
static func version_text(info := read()) -> String:
	var version: String = ProjectSettings.get_setting("application/config/version", "")
	return "%s-test.%d" % [version, info.build] if info.get("channel", "") == "test" else version


static func _path() -> String:
	var dir := OS.get_executable_path().get_base_dir()
	if OS.has_feature("macos"):
		dir = dir.get_base_dir().path_join("Resources")
	return dir.path_join(FILE)


static func _read_file(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_buffer(4096).get_string_from_utf8() if f != null else ""
