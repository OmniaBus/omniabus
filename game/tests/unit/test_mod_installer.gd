extends "res://tests/framework/test_case.gd"
## ModInstaller (mods/mod_installer.gd): download → sha256 → safe unpack → validation → atomic
## install into user://vehicles, rollback, update, uninstall and withdrawals — against a local
## HTTP fixture server and packages built from the default bus package.

const Http := preload("res://tests/framework/http_fixture.gd")
const Zip := preload("res://tests/framework/zip_fixture.gd")
const WORK := "user://installer-test"

var server: Node
var base := ""
var installer: ModInstaller
var packages := {}  # index packages


func before_each() -> void:
	for dir in [VehicleCatalog.USER_ROOT, "user://mods", WORK]:
		PackageArchive.remove_tree(ProjectSettings.globalize_path(dir))
	DirAccess.make_dir_recursive_absolute(WORK)
	server = add_to_tree(Http.new())
	base = server.start()
	installer = add_to_tree(ModInstaller.new())
	packages = {}


func after_each() -> void:
	for dir in [VehicleCatalog.USER_ROOT, "user://mods", WORK]:
		PackageArchive.remove_tree(ProjectSettings.globalize_path(dir))


func _index_url() -> String:
	return base + "/v0/index.json"


func _index() -> Dictionary:
	var parsed := ModIndex.parse(JSON.stringify({ "index_version": "0.1", "release": 10,
			"generated": "2026-12-04T05:00:00Z", "packages": packages }))
	assert_false(parsed.has("error"), str(parsed.get("error", "")))
	return parsed.get("index", {})


## Serves `files` as an archive and lists it in the index; returns the index entry.
func _publish(id: String, version: String, files: Dictionary, deps := {}, entry_extra := {}) -> Dictionary:
	var path := WORK.path_join("%s-%s.zip" % [id, version])
	var d := Zip.pack(path, files)
	return _serve(id, version, path, d, deps, entry_extra)


func _serve(id: String, version: String, path: String, d: Dictionary, deps := {}, entry_extra := {}) -> Dictionary:
	var e := { "sha256": d.sha256, "size": d.size, "manifest_sha256": d.manifest_sha256, "format_version": "0.1",
			"name": "Test bus " + id, "type": "vehicle", "kind": "bus", "license": "CC0-1.0", "authors": ["Test"],
			"dependencies": deps, "game_version": ">=0.1" }
	e.merge(entry_extra, true)
	if not packages.has(id):
		packages[id] = { "versions": {} }
	packages[id].versions[version] = e
	server.routes["/v0/packages/%s.zip" % d.sha256] = { "code": 200, "body": FileAccess.get_file_as_bytes(path) }
	return e


func _pkg(id: String, version: String, deps := {}) -> Dictionary:
	return _publish(id, version, Zip.package_files(id, version, deps), deps)


func _installed_version(id: String) -> String:
	return ModInstaller.installed_packages().get(id, {}).get("version", "")


func test_install_with_dependency() -> void:
	_pkg("test.lib", "1.0.0")
	_pkg("test.lib", "1.1.0")
	_pkg("test.app", "1.0.0", { "test.lib": "^1" })
	var fractions := []
	installer.progress.connect(func(_t, f): fractions.append(f))
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.ok, r.error)
	assert_eq(r.changed, ["test.lib", "test.app"])
	assert_eq(_installed_version("test.app"), "1.0.0")
	assert_eq(_installed_version("test.lib"), "1.1.0")
	var info: Dictionary = ModInstaller.installed_packages()["test.lib"]
	assert_eq(info.sha256, packages["test.lib"].versions["1.1.0"].sha256, "stamp records the archive")
	assert_false(info.bundled)
	assert_false(fractions.is_empty())
	assert_false(DirAccess.dir_exists_absolute(ModInstaller.STAGING), "staging cleaned")
	assert_false(DirAccess.dir_exists_absolute(ModInstaller.DOWNLOADS), "downloads deleted")
	var ids := VehicleCatalog.packages().map(func(p): return p.id)
	assert_true("test.app" in ids and "test.lib" in ids, "the bus menu sees them")
	for req in server.requests:
		assert_eq(req.headers.get("user-agent"), ModHttp.user_agent())


func test_sha_mismatch_installs_nothing() -> void:
	var e := _pkg("test.app", "1.0.0")
	e.sha256 = "f".repeat(64)
	server.routes["/v0/packages/%s.zip" % e.sha256] = server.routes.values()[0]
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_false(r.ok)
	assert_true(r.error.contains("Prüfsumme"), r.error)
	assert_eq(_installed_version("test.app"), "")


func test_size_mismatch_installs_nothing() -> void:
	var e := _pkg("test.app", "1.0.0")
	e.size += 1
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_false(r.ok)
	assert_true(r.error.contains("Bytes"), r.error)
	assert_eq(_installed_version("test.app"), "")


func test_missing_archive() -> void:
	var e := _pkg("test.app", "1.0.0")
	server.routes.erase("/v0/packages/%s.zip" % e.sha256)
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.error.contains("HTTP 404"), r.error)


func test_manifest_hash_must_match_the_index() -> void:
	var e := _pkg("test.app", "1.0.0")
	e.manifest_sha256 = "0".repeat(64)
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.error.contains("manifest_sha256"), r.error)
	assert_eq(_installed_version("test.app"), "")


func test_manifest_must_name_the_indexed_package() -> void:
	_publish("test.app", "1.0.0", Zip.package_files("test.other", "1.0.0"))
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.error.contains("package.toml nennt"), r.error)


func test_unsafe_archive_is_refused() -> void:
	var path := WORK.path_join("evil.zip")
	var manifest := Zip.manifest("test.app", "1.0.0")
	Zip.write(path, [{ "name": "package.toml", "data": manifest }, { "name": "../../evil.lua", "data": "x" }])
	_serve("test.app", "1.0.0", path, Zip.describe(path, manifest.to_utf8_buffer()))
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.error.contains("unsicher"), r.error)
	assert_false(FileAccess.file_exists("user://mods/evil.lua"))
	assert_false(FileAccess.file_exists("user://evil.lua"))
	assert_eq(_installed_version("test.app"), "")


func test_invalid_package_is_refused() -> void:
	var files := Zip.package_files("test.app", "1.0.0")
	files["vehicle.toml"] = "this is = not [ a vehicle".to_utf8_buffer()
	_publish("test.app", "1.0.0", files)
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.error.contains("ungültiges Paket"), r.error)
	assert_eq(_installed_version("test.app"), "")


func test_failed_update_keeps_the_old_versions() -> void:
	_pkg("test.lib", "1.0.0")
	_pkg("test.app", "1.0.0", { "test.lib": "^1" })
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.ok, r.error)
	# app 2.0.0 needs lib 2.0.0, whose archive turns out broken: neither may change.
	var files := Zip.package_files("test.lib", "2.0.0")
	files.erase("vehicle.toml")
	_publish("test.lib", "2.0.0", files)
	_pkg("test.app", "2.0.0", { "test.lib": "^2" })
	r = await installer.install(_index(), _index_url(), "test.app", "2.0.0")
	assert_false(r.ok)
	assert_eq(_installed_version("test.app"), "1.0.0")
	assert_eq(_installed_version("test.lib"), "1.0.0")
	assert_eq(BusPackage.new().load(ProjectSettings.globalize_path("user://vehicles/test.lib")), OK, "old copy intact")


func test_rollback_when_a_move_fails() -> void:
	_pkg("test.lib", "1.0.0")
	_pkg("test.app", "1.0.0", { "test.lib": "^1" })
	assert_true((await installer.install(_index(), _index_url(), "test.app", "1.0.0")).ok)
	var todo := [{ "id": "test.lib" }, { "id": "test.app" }]
	# Stage a new lib but nothing for app: the second move fails, the first must be undone.
	DirAccess.make_dir_recursive_absolute(ModInstaller.STAGING.path_join("test.lib"))
	FileAccess.open(ModInstaller.STAGING.path_join("test.lib/package.toml"), FileAccess.WRITE).store_string("new")
	var problem: String = installer._commit(todo)
	assert_false(problem.is_empty())
	assert_eq(_installed_version("test.lib"), "1.0.0", "the old lib is back")
	assert_eq(_installed_version("test.app"), "1.0.0")


func test_update_replaces_the_installed_version() -> void:
	_pkg("test.app", "1.0.0")
	assert_true((await installer.install(_index(), _index_url(), "test.app", "1.0.0")).ok)
	_pkg("test.app", "1.2.0")
	var index := _index()
	assert_eq(ModInstaller.best_version(index, "test.app"), "1.2.0")
	var r: Dictionary = await installer.install(index, _index_url(), "test.app", "1.2.0")
	assert_true(r.ok, r.error)
	assert_eq(_installed_version("test.app"), "1.2.0")
	assert_false(DirAccess.dir_exists_absolute(ModInstaller.BACKUP.path_join("test.app")), "backup removed")


func test_best_version_skips_yanked_and_prereleases() -> void:
	_pkg("test.app", "1.0.0")
	_publish("test.app", "1.1.0", Zip.package_files("test.app", "1.1.0"), {}, { "yanked": true })
	_pkg("test.app", "2.0.0-beta.1")
	var index := _index()
	assert_eq(ModInstaller.best_version(index, "test.app"), "1.0.0")
	assert_eq(ModInstaller.best_version(index, "test.app", true), "2.0.0-beta.1")


func test_uninstall() -> void:
	_pkg("test.lib", "1.0.0")
	_pkg("test.app", "1.0.0", { "test.lib": "^1" })
	assert_true((await installer.install(_index(), _index_url(), "test.app", "1.0.0")).ok)
	assert_true(ModInstaller.uninstall("test.lib").contains("gebraucht"), "still needed by test.app")
	assert_eq(ModInstaller.uninstall("test.app"), "")
	assert_eq(ModInstaller.uninstall("test.lib"), "")
	assert_eq(_installed_version("test.lib"), "")
	assert_false(DirAccess.dir_exists_absolute("user://vehicles/test.lib"))
	assert_true(ModInstaller.uninstall("test.lib").contains("nicht installiert"))


func test_bundled_packages_are_protected() -> void:
	assert_true(ModInstaller.installed_packages()[VehicleCatalog.DEFAULT_ID].bundled)
	assert_true(ModInstaller.uninstall(VehicleCatalog.DEFAULT_ID).contains("im Spiel enthalten"))
	_pkg(VehicleCatalog.DEFAULT_ID, "9.0.0")
	var r: Dictionary = await installer.install(_index(), _index_url(), VehicleCatalog.DEFAULT_ID, "9.0.0")
	assert_true(r.error.contains("im Spiel enthalten"), r.error)


func test_withdrawn_versions_are_disabled() -> void:
	_pkg("test.app", "1.0.0")
	assert_true((await installer.install(_index(), _index_url(), "test.app", "1.0.0")).ok)
	var e: Dictionary = packages["test.app"].versions["1.0.0"]
	packages["test.app"].versions["1.0.0"] = { "sha256": e.sha256, "size": e.size, "manifest_sha256": e.manifest_sha256,
			"format_version": "0.1", "withdrawn": true, "withdrawn_reason": "licence claim upheld" }
	expect_error("withdrawn from the mod index")
	assert_eq(ModInstaller.apply_withdrawals(_index()), ["test.app"])
	assert_eq(ModInstaller.apply_withdrawals(_index()), [], "only once")
	assert_eq(ModInstaller.installed_packages()["test.app"].disabled, "licence claim upheld")
	assert_false(VehicleCatalog.packages().any(func(p): return p.id == "test.app"), "not offered as a bus")
	assert_eq(ModInstaller.uninstall("test.app"), "", "can still be removed")


func test_second_install_while_busy_is_refused() -> void:
	_pkg("test.app", "1.0.0")
	var index := _index()
	installer.install(index, _index_url(), "test.app", "1.0.0")  # runs on while we go on
	assert_true(installer.busy)
	var r: Dictionary = await installer.install(index, _index_url(), "test.app", "1.0.0")
	assert_true(r.error.contains("bereits"), r.error)
	while installer.busy:
		await tree.process_frame
	assert_eq(_installed_version("test.app"), "1.0.0")


func test_broken_installed_package_is_listed_and_removable() -> void:
	var dir := ProjectSettings.globalize_path("user://vehicles/test.broken")
	DirAccess.make_dir_recursive_absolute(dir)
	FileAccess.open(dir.path_join("package.toml"), FileAccess.WRITE).store_string("not = [ toml")
	expect_error("not loadable")
	var info: Dictionary = ModInstaller.installed_packages().get("test.broken", {})
	assert_true(info.get("broken", false), str(info))
	assert_eq(ModInstaller.uninstall("test.broken"), "")
	assert_false(DirAccess.dir_exists_absolute(dir))


func test_recover_puts_back_an_interrupted_update() -> void:
	_pkg("test.app", "1.0.0")
	assert_true((await installer.install(_index(), _index_url(), "test.app", "1.0.0")).ok)
	# Simulate a crash after the old copy went to BACKUP and before the new one arrived.
	DirAccess.make_dir_recursive_absolute(ModInstaller.BACKUP)
	DirAccess.rename_absolute(ProjectSettings.globalize_path("user://vehicles/test.app"),
			ProjectSettings.globalize_path(ModInstaller.BACKUP.path_join("test.app")))
	assert_eq(_installed_version("test.app"), "")
	ModInstaller.recover()
	assert_eq(_installed_version("test.app"), "1.0.0")
	assert_false(DirAccess.dir_exists_absolute(ModInstaller.BACKUP.path_join("test.app")))


func test_concurrent_fetches_do_not_cancel_each_other() -> void:
	server.routes["/a"] = { "code": 200, "body": "aaa" }
	server.routes["/b"] = { "code": 200, "body": "bbbb" }
	var results := {}
	var run := func(path: String) -> void:
		results[path] = await installer.http.fetch(base + path, 100)
	run.call("/a")
	run.call("/b")
	for i in 300:
		if results.size() == 2:
			break
		await tree.process_frame
	assert_eq(results.get("/a", {}).get("body", PackedByteArray()).get_string_from_utf8(), "aaa")
	assert_eq(results.get("/b", {}).get("body", PackedByteArray()).get_string_from_utf8(), "bbbb")


func test_reinstalling_a_broken_package_replaces_it() -> void:
	_pkg("test.app", "1.0.0")
	assert_true((await installer.install(_index(), _index_url(), "test.app", "1.0.0")).ok)
	FileAccess.open("user://vehicles/test.app/vehicle.toml", FileAccess.WRITE).store_string("broken = [")
	expect_error("not loadable")
	assert_true(ModInstaller.installed_packages()["test.app"].broken)
	var r: Dictionary = await installer.install(_index(), _index_url(), "test.app", "1.0.0")
	assert_true(r.ok, r.error)
	assert_eq(r.changed, ["test.app"], "a broken copy is replaced, not kept")
	assert_false(ModInstaller.installed_packages()["test.app"].get("broken", false))


func test_recover_drops_stale_backups() -> void:
	DirAccess.make_dir_recursive_absolute(ModInstaller.BACKUP.path_join("x.y.removed"))
	DirAccess.make_dir_recursive_absolute(ModInstaller.BACKUP.path_join("test.kept"))
	DirAccess.make_dir_recursive_absolute("user://vehicles/test.kept")
	ModInstaller.recover()
	assert_false(DirAccess.dir_exists_absolute(ModInstaller.BACKUP.path_join("x.y.removed")))
	assert_false(DirAccess.dir_exists_absolute(ModInstaller.BACKUP.path_join("test.kept")), "the installed copy wins")
	assert_true(DirAccess.dir_exists_absolute("user://vehicles/test.kept"))



func test_stalled_download_times_out() -> void:
	server.routes["/hang"] = { "hang": true }
	installer.http.stall_timeout = 0.5
	var r: Dictionary = await installer.http.fetch(base + "/hang", 100)
	assert_eq(r.error, "Zeitüberschreitung")


func test_broken_bodies_are_transport_errors() -> void:
	server.routes["/short"] = { "raw": "HTTP/1.1 200 OK\r\nContent-Length: 100\r\nConnection: close\r\n\r\nonly a part" }
	server.routes["/chunked"] = { "raw": "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\n{\"a\":\r\n" }
	server.routes["/chunked-size"] = { "raw": "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nhello\r\n1" }
	server.routes["/chunked-between"] = { "raw": "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nhello\r\n" }
	for path in ["/short", "/chunked", "/chunked-size", "/chunked-between"]:
		var r: Dictionary = await installer.http.fetch(base + path, 1000)
		assert_true(r.error.begins_with("Übertragung abgebrochen"), "%s: %s" % [path, r.error])
		assert_eq(r.body.size(), 0, "no partial body")
	server.routes["/ok-chunked"] = { "raw": "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nhello\r\n0\r\n\r\n" }
	var ok: Dictionary = await installer.http.fetch(base + "/ok-chunked", 1000)
	assert_eq(ok.error, "")
	assert_eq(ok.body.get_string_from_utf8(), "hello")


func test_body_less_answers_end_with_the_headers() -> void:
	# Cloudflare answers If-None-Match with a bare 304 (no Content-Length, not chunked) and closes.
	server.routes["/304"] = { "raw": "HTTP/1.1 304 Not Modified\r\nETag: \"g1\"\r\nConnection: close\r\n\r\n" }
	server.routes["/204"] = { "raw": "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n" }
	for path in ["/304", "/204"]:
		var r: Dictionary = await installer.http.fetch(base + path, 1000)
		assert_eq(r.error, "", path)
		assert_eq(r.code, int(path.substr(1)), path)
		assert_eq(r.body.size(), 0, path)
	var r304: Dictionary = await installer.http.fetch(base + "/304", 1000)
	assert_eq(r304.headers.get("etag"), "\"g1\"", "headers of a 304 are kept")


func test_body_until_close_without_length() -> void:
	server.routes["/eof"] = { "raw": "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhello, world" }
	var r: Dictionary = await installer.http.fetch(base + "/eof", 1000)
	assert_eq(r.error, "")
	assert_eq(r.body.get_string_from_utf8(), "hello, world", "a close ends a body without length")
	server.routes["/eof-empty"] = { "raw": "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" }
	r = await installer.http.fetch(base + "/eof-empty", 1000)
	assert_eq(r.error, "")
	assert_eq(r.body.size(), 0)
	server.routes["/eof-big"] = { "raw": "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" + "x".repeat(2000) }
	r = await installer.http.fetch(base + "/eof-big", 1000)
	assert_true(r.error.begins_with("die Antwort ist größer"), "the size cap holds without a length: %s" % r.error)
	# With a length, a close before it is still truncation.
	server.routes["/cut"] = { "raw": "HTTP/1.1 200 OK\r\nContent-Length: 20\r\nConnection: close\r\n\r\nhello" }
	r = await installer.http.fetch(base + "/cut", 1000)
	assert_eq(r.error, "Übertragung abgebrochen (5 von 20 Bytes)")
	assert_eq(r.body.size(), 0)
