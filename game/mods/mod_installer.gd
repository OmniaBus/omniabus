class_name ModInstaller
extends Node
## Installs, updates and removes packages from the mod index (ADR 0015, section 8) in
## user://vehicles/<id>/ (one version per id, where VehicleCatalog finds them):
## resolve dependencies → download each archive by hash → check size and sha256 BEFORE opening
## it → unpack with PackageArchive's safety rules into a staging directory → check that
## package.toml matches the index (hash, id, version, type) and run the --check-package checks →
## move every package into place (the old copy is kept until all moves succeeded, and restored
## on any failure). Nothing from a package runs before its archive passed these checks.
## Bundled packages (res://vehicles) ship with the game and cannot be removed or replaced.

signal progress(text: String, fraction: float)

const STAGING := "user://mods/staging"
const DOWNLOADS := "user://mods/downloads"
const BACKUP := "user://mods/backup"
## In every package installed from the index: archive sha256, version, index URL.
const STAMP := ".omniabus-index.cfg"
## Installed versions the index withdrew (legal/security removal): disabled, with the reason.
const WITHDRAWN := "user://mods/withdrawn.cfg"

var http: ModHttp
var busy := false
var _current := ""  # text of the running step (progress)
var _thread: Thread  # running worker (hashing / unpacking)


func _ready() -> void:
	http = ModHttp.new()
	add_child(http)
	http.progress.connect(func(got: int, total: int):
		if total > 0:
			progress.emit(_current, clampf(float(got) / total, 0.0, 1.0)))


## Every package the game has, by id: {id, name, version, dir, bundled, dependencies, license,
## authors, description, sha256 (from the stamp, "" if not installed from the index), disabled
## (withdrawal reason or "")}. Withdrawn packages are included (marked).
static func installed_packages() -> Dictionary:
	var out := {}
	var withdrawn := withdrawn_versions()
	for p in VehicleCatalog.packages(true):
		var info: Dictionary = p.duplicate()
		info.bundled = not p.installed
		info.sha256 = ""
		var stamp := ConfigFile.new()
		if p.installed and stamp.load(p.dir.path_join(STAMP)) == OK:
			info.sha256 = str(stamp.get_value("package", "sha256", ""))
		info.disabled = withdrawn.get("%s@%s" % [p.id, p.version], "")
		info.broken = false
		out[p.id] = info
	# Installed directories that no longer load (game update, damaged files) stay visible, so they
	# can be removed or replaced.
	var d := DirAccess.open(VehicleCatalog.USER_ROOT)
	if d != null:
		for sub in d.get_directories():
			if out.has(sub) or not FileAccess.file_exists(VehicleCatalog.USER_ROOT.path_join(sub).path_join("package.toml")):
				continue
			var stamp := ConfigFile.new()
			stamp.load(VehicleCatalog.USER_ROOT.path_join(sub).path_join(STAMP))
			out[sub] = { "id": sub, "name": sub, "version": str(stamp.get_value("package", "version", "?")),
					"dir": VehicleCatalog.USER_ROOT.path_join(sub), "installed": true, "bundled": false,
					"license": "", "authors": [], "description": "", "dependencies": {},
					"sha256": str(stamp.get_value("package", "sha256", "")), "disabled": "", "broken": true }
	return out


## Puts back old versions an interrupted install left in BACKUP (crash between the renames).
static func recover() -> void:
	var d := DirAccess.open(BACKUP)
	if d == null:
		return
	for sub in d.get_directories():
		var backup := _abs(BACKUP.path_join(sub))
		var target := _abs(VehicleCatalog.USER_ROOT.path_join(sub))
		if not sub.ends_with(".removed") and not DirAccess.dir_exists_absolute(target):
			DirAccess.make_dir_recursive_absolute(_abs(VehicleCatalog.USER_ROOT))
			DirAccess.rename_absolute(backup, target)
		else:
			PackageArchive.remove_tree(backup)


## "<id>@<version>" -> withdrawal reason.
static func withdrawn_versions() -> Dictionary:
	var cfg := ConfigFile.new()
	var out := {}
	if cfg.load(WITHDRAWN) != OK:
		return out
	for key in cfg.get_sections():
		out[key] = str(cfg.get_value(key, "reason", ""))
	return out


## Disables installed versions the index marks as withdrawn (final, ADR 0015 section 7).
## Returns the ids newly disabled.
static func apply_withdrawals(index: Dictionary) -> Array:
	var cfg := ConfigFile.new()
	cfg.load(WITHDRAWN)
	var added := []
	for p in VehicleCatalog.packages(true):
		var e: Dictionary = index.packages.get(p.id, {}).get("versions", {}).get(p.version, {})
		var key := "%s@%s" % [p.id, p.version]
		if e.get("withdrawn", false) and not cfg.has_section(key):
			cfg.set_value(key, "reason", e.withdrawn_reason)
			added.append(p.id)
	if not added.is_empty():
		DirAccess.make_dir_recursive_absolute(WITHDRAWN.get_base_dir())
		cfg.save(WITHDRAWN)
	return added


## Highest version of `id` worth offering (compatible, not yanked/withdrawn, no pre-release
## unless allowed), or "".
static func best_version(index: Dictionary, id: String, allow_prerelease := false) -> String:
	var best := ""
	for v in index.packages.get(id, {}).get("versions", {}):
		var e: Dictionary = index.packages[id].versions[v]
		if e.get("withdrawn", false) or e.get("yanked", false) or ("-" in v and not allow_prerelease):
			continue
		if not ModResolver.compatible(e):
			continue
		if best.is_empty() or BusPackage.compare_versions(v, best) > 0:
			best = v
	return best


## Installs `id` `version` with its dependencies. Returns {"ok": bool, "error": String,
## "changed": [ids installed or updated]}.
func install(index: Dictionary, index_url: String, id: String, version: String, allow_prerelease := false) -> Dictionary:
	if busy:
		return { "ok": false, "error": "Es läuft bereits eine Installation.", "changed": [] }
	busy = true
	var result := await _install(index, index_url, id, version, allow_prerelease)
	busy = false
	_clean(STAGING)
	_clean(DOWNLOADS)
	return result


func _install(index: Dictionary, index_url: String, id: String, version: String, allow_prerelease: bool) -> Dictionary:
	var fail := func(msg: String) -> Dictionary: return { "ok": false, "error": msg, "changed": [] }
	recover()
	var installed := installed_packages()
	if installed.get(id, {}).get("bundled", false):
		return fail.call("%s ist im Spiel enthalten und wird mit dem Spiel aktualisiert." % id)
	var resolved := ModResolver.resolve(index.packages, id, version, installed, allow_prerelease)
	if resolved.has("error"):
		return fail.call(resolved.error)
	var todo: Array = resolved.plan.filter(func(s): return s.action != "keep")
	if todo.is_empty():
		return { "ok": true, "error": "", "changed": [] }
	_clean(STAGING)
	_clean(DOWNLOADS)
	for dir in [STAGING, DOWNLOADS, BACKUP, VehicleCatalog.USER_ROOT]:
		DirAccess.make_dir_recursive_absolute(dir)
	for i in todo.size():
		var step: Dictionary = todo[i]
		var e: Dictionary = index.packages[step.id].versions[step.version]
		_current = "%s %s wird heruntergeladen …" % [step.id, step.version]
		progress.emit(_current, 0.0)
		var problem: String = await _fetch_and_stage(index_url, step.id, step.version, e)
		if not problem.is_empty():
			return fail.call("%s %s: %s" % [step.id, step.version, problem])
	_current = "Installation wird abgeschlossen …"
	progress.emit(_current, 1.0)
	var problem := _commit(todo)
	if not problem.is_empty():
		return fail.call(problem)
	return { "ok": true, "error": "", "changed": todo.map(func(s): return s.id) }


## Download, verify, unpack and validate one package into STAGING/<id>. Returns "" or the problem.
func _fetch_and_stage(index_url: String, id: String, version: String, e: Dictionary) -> String:
	if e.size > PackageArchive.MAX_ARCHIVE:
		return "das Archiv ist größer als %d Bytes" % PackageArchive.MAX_ARCHIVE
	var zip := DOWNLOADS.path_join(e.sha256 + ".zip")
	var r: Dictionary = await http.fetch(ModIndex.archive_url(index_url, e.sha256), e.size, PackedStringArray(), zip)
	if not r.error.is_empty():
		return "Download fehlgeschlagen: " + r.error
	if r.code != 200:
		return "Download fehlgeschlagen: HTTP %d" % r.code
	if not FileAccess.file_exists(zip):
		return "Download fehlgeschlagen: keine Datei"
	var size := FileAccess.open(zip, FileAccess.READ).get_length()
	if size != e.size:
		return "das Archiv hat %d statt %d Bytes" % [size, e.size]
	var digest: String = await _in_thread(file_sha256.bind(zip))
	if digest != e.sha256:
		return "Prüfsumme stimmt nicht (sha256 %s statt %s) — das Archiv wird nicht geöffnet" % [digest, e.sha256]
	var stage := STAGING.path_join(id)
	var problem: String = await _in_thread(PackageArchive.unpack.bind(zip, stage))
	DirAccess.remove_absolute(zip)
	if not problem.is_empty():
		return "unsicheres oder beschädigtes Archiv: " + problem
	# The model load and the Lua drive need the scene tree: main thread. Show the step first.
	_current = "%s %s wird geprüft …" % [id, version]
	progress.emit(_current, 1.0)
	await get_tree().process_frame
	problem = validate_staged(stage, id, version, e)
	if not problem.is_empty():
		return problem
	var stamp := ConfigFile.new()
	stamp.set_value("package", "sha256", e.sha256)
	stamp.set_value("package", "version", version)
	stamp.set_value("package", "index", index_url)
	stamp.save(stage.path_join(STAMP))
	return ""


## The checks after unpacking: package.toml is the one the index describes, and the package
## passes the --check-package checks (manifest, definition, model, Lua in the sandbox).
static func validate_staged(dir: String, id: String, version: String, e: Dictionary) -> String:
	if file_sha256(dir.path_join("package.toml")) != e.manifest_sha256:
		return "package.toml stimmt nicht mit dem Index überein (manifest_sha256)"
	var pkg := BusPackage.new()
	if pkg.load(dir) != OK:
		return "ungültiges Paket: " + "; ".join(pkg.get_errors().slice(0, 5))
	var m: Dictionary = pkg.get_manifest()
	if m.id != id or m.version != version:
		return "package.toml nennt %s %s statt %s %s" % [m.id, m.version, id, version]
	if m.type != e.get("type", "") or m.kind != e.get("kind", m.kind):
		return "package.toml nennt einen anderen Pakettyp als der Index"
	var check := PackageCheck.run(dir)
	if check.code != PackageCheck.EXIT_OK:
		return "Paketprüfung fehlgeschlagen: " + "; ".join(check.errors.slice(0, 5))
	return ""


## Moves every staged package into user://vehicles/<id>. All or nothing: an older copy goes to
## BACKUP first and comes back if any move fails.
func _commit(todo: Array) -> String:
	var done := []  # [id, had_old]
	var problem := ""
	for step in todo:
		var target := _abs(VehicleCatalog.USER_ROOT.path_join(step.id))
		var backup := _abs(BACKUP.path_join(step.id))
		var had_old := DirAccess.dir_exists_absolute(target)
		if had_old:
			PackageArchive.remove_tree(backup)
			var err := DirAccess.rename_absolute(target, backup)
			if err != OK:
				problem = "kann die alte Version von %s nicht beiseitelegen (%s)" % [step.id, error_string(err)]
				break
		var err := DirAccess.rename_absolute(_abs(STAGING.path_join(step.id)), target)
		if err != OK:
			if had_old:
				DirAccess.rename_absolute(backup, target)
			problem = "kann %s nicht installieren (%s)" % [step.id, error_string(err)]
			break
		done.append([step.id, had_old])
	if problem.is_empty():
		for d in done:
			PackageArchive.remove_tree(_abs(BACKUP.path_join(d[0])))
		return ""
	# Roll back what was already moved.
	for i in range(done.size() - 1, -1, -1):
		var target := _abs(VehicleCatalog.USER_ROOT.path_join(done[i][0]))
		PackageArchive.remove_tree(target)
		if done[i][1]:
			DirAccess.rename_absolute(_abs(BACKUP.path_join(done[i][0])), target)
	return problem


## Removes an installed package. Refused for bundled packages and while another installed
## package depends on it. Returns "" or the problem.
static func uninstall(id: String) -> String:
	var installed := installed_packages()
	if not installed.has(id):
		return "%s ist nicht installiert." % id
	if installed[id].bundled:
		return "%s ist im Spiel enthalten und kann nicht entfernt werden." % id
	var users := []
	for other in installed.values():
		if other.id != id and other.dependencies.has(id):
			users.append(other.name)
	if not users.is_empty():
		return "%s wird noch gebraucht von: %s" % [installed[id].name, ", ".join(users)]
	var target := _abs(installed[id].dir)
	var trash := _abs(BACKUP.path_join(id + ".removed"))
	DirAccess.make_dir_recursive_absolute(BACKUP)
	PackageArchive.remove_tree(trash)
	# Rename first: the package disappears at once even if deleting its files fails half-way.
	var err := DirAccess.rename_absolute(target, trash)
	if err != OK:
		return "kann %s nicht entfernen (%s)" % [id, error_string(err)]
	PackageArchive.remove_tree(trash)
	return ""


## Runs `job` on a worker thread (hashing and unpacking hundreds of MiB would freeze the menu)
## and returns its result once done.
func _in_thread(job: Callable) -> Variant:
	_thread = Thread.new()
	_thread.start(job)
	while _thread.is_alive():
		await get_tree().process_frame
	var result = _thread.wait_to_finish()
	_thread = null
	return result


func _exit_tree() -> void:
	# Never leave a worker thread writing into user:// behind.
	if _thread != null:
		_thread.wait_to_finish()
		_thread = null


static func file_sha256(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	while f.get_position() < f.get_length():
		ctx.update(f.get_buffer(1 << 20))
	return ctx.finish().hex_encode()


static func _abs(path: String) -> String:
	return ProjectSettings.globalize_path(path)


static func _clean(dir: String) -> void:
	PackageArchive.remove_tree(_abs(dir))
