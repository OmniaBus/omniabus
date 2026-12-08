class_name VehicleCatalog
## Vehicle packages available to the game (docs/formats/bus-package-v0.md, "Packages outside
## the game"): the bundled default bus under res://vehicles/default/ (ADR 0019 §7: the only
## bundled package) and installed packages (mods) under user://vehicles/<id>/ (the directory name
## must be the package id). OMNIABUS_BUS=<dir> overrides the choice for development.

const BUILTIN_ROOT := "res://vehicles"
const USER_ROOT := "user://vehicles"
const DEFAULT_ID := "omniabus.default-bus"
## Preferred when the player has not chosen a bus: the first one available.
const PREFERRED_IDS: Array[String] = ["omniabus.bus-linz-ag", DEFAULT_ID]

static var _warned := {}  # directories already reported (once per run)


## Every loadable package: [{id, name, version, dir, installed, license, authors, description,
## dependencies}], built-in ones first, sorted by name within each group. A package id appears
## once (built-in wins over an installed copy). Versions the mod index withdrew are left out
## (ModInstaller.apply_withdrawals) unless `include_withdrawn`.
static func packages(include_withdrawn := false) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var seen := {}
	var withdrawn := {} if include_withdrawn else ModInstaller.withdrawn_versions()
	for root in [BUILTIN_ROOT, USER_ROOT]:
		var group: Array[Dictionary] = []
		for dir in _package_dirs(root):
			var pkg := BusPackage.new()
			if pkg.load(dir) != OK:
				_warn_once(dir, "Vehicle package %s is not loadable:\n%s" % [dir, "\n".join(pkg.get_errors())])
				continue
			var m: Dictionary = pkg.get_manifest()
			if root == USER_ROOT and dir.get_file() != m.id:
				_warn_once(dir, "Vehicle package %s: the directory name must be the package id %s" % [dir, m.id])
				continue
			if seen.has(m.id):
				continue
			if withdrawn.has("%s@%s" % [m.id, m.version]):
				_warn_once(dir, "Vehicle package %s %s was withdrawn from the mod index: %s"
						% [m.id, m.version, withdrawn["%s@%s" % [m.id, m.version]]])
				continue
			seen[m.id] = true
			group.append({ "id": m.id, "name": m.name, "version": m.version, "dir": dir,
					"installed": root == USER_ROOT, "license": m.license, "authors": m.authors,
					"description": m.description, "dependencies": m.dependencies })
		group.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a.name.naturalnocasecmp_to(b.name) < 0)
		out.append_array(group)
	return out


## Package directory for `id` ("" = automatic: the first of PREFERRED_IDS that is available).
## OMNIABUS_BUS wins over everything; an id that is not installed (deleted, withdrawn) falls back
## to the default bus (ADR 0019 §7), not to the automatic choice.
static func resolve(id: String, available: Array[Dictionary] = []) -> String:
	var forced := OS.get_environment("OMNIABUS_BUS")
	if not forced.is_empty():
		return forced
	if available.is_empty():
		available = packages()
	var by_id := {}
	for p in available:
		by_id[p.id] = p.dir
	if by_id.has(id):
		return by_id[id]
	if not id.is_empty():
		return by_id.get(DEFAULT_ID, BUILTIN_ROOT.path_join("default"))
	for preferred in PREFERRED_IDS:
		if by_id.has(preferred):
			return by_id[preferred]
	return BUILTIN_ROOT.path_join("default")


static func _package_dirs(root: String) -> PackedStringArray:
	var dirs := PackedStringArray()
	var d := DirAccess.open(root)
	if d == null:
		return dirs
	var subs := d.get_directories()
	subs.sort()
	for sub in subs:
		if FileAccess.file_exists(root.path_join(sub).path_join("package.toml")):
			dirs.append(root.path_join(sub))
	return dirs


static func _warn_once(dir: String, message: String) -> void:
	if not _warned.has(dir):
		_warned[dir] = true
		push_warning(message)
