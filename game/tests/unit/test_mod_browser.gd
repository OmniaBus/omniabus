extends "res://tests/framework/test_case.gd"
## Mod browser UI (menu/mod_browser.gd) against a local fixture index: list, search, details,
## install, filter, remove, no leaving mid-install; and the "Mods" entry of the main menu.

const Http := preload("res://tests/framework/http_fixture.gd")
const Zip := preload("res://tests/framework/zip_fixture.gd")
const BROWSER := preload("res://menu/mod_browser.gd")
const WORK := "user://browser-test"

var _saved := {}


func before_each() -> void:
	_saved = game().settings.duplicate()
	# The main menu syncs the map data at start: an in-memory data layer keeps the real WorldSync
	# (network) out of these tests — a quick "no data" failure would push "Kartendaten fehlen".
	var world: WorldData = preload("res://tests/framework/fake_world_data.gd").new()
	world.add_tiles([Vector2i(8842, 5674)], "current")
	WorldData.override = world
	for dir in [VehicleCatalog.USER_ROOT, "user://mods", WORK]:
		PackageArchive.remove_tree(ProjectSettings.globalize_path(dir))
	DirAccess.make_dir_recursive_absolute(WORK)


func after_each() -> void:
	WorldData.override = null
	for key in ["mods_index_url", "mods_allow_network", "mods_prerelease", "vehicle"]:
		game().set_setting(key, _saved[key])
	for dir in [VehicleCatalog.USER_ROOT, "user://mods", WORK]:
		PackageArchive.remove_tree(ProjectSettings.globalize_path(dir))


func _serve_index(server: Node) -> void:
	var path := WORK.path_join("app.zip")
	var files := Zip.package_files("test.app", "1.0.0")
	var d := Zip.pack(path, files)
	var e := { "sha256": d.sha256, "size": d.size, "manifest_sha256": d.manifest_sha256, "format_version": "0.1",
			"name": "Fixture Bus", "type": "vehicle", "kind": "bus", "license": "CC0-1.0",
			"authors": ["Ann Author"], "dependencies": {}, "description": "A [b]plain[/b] text\nwith two lines." }
	var index := { "index_version": "0.1", "release": 10, "generated": "2026-12-04T05:00:00Z",
			"packages": { "test.app": { "versions": { "1.0.0": e } } } }
	server.routes["/v0/index.json"] = { "code": 200, "body": JSON.stringify(index) }
	server.routes["/v0/packages/%s.zip" % d.sha256] = { "code": 200, "body": FileAccess.get_file_as_bytes(path) }


func _wait_loaded(b: Node) -> void:
	for i in 300:
		if not b._status.text.is_empty() and not b._status.text.contains("geladen"):
			return
		await tree.process_frame
	fail("the index never finished loading")


func _row_names(b: Node) -> Array:
	var out := []
	for i in b._list.item_count:
		out.append(b._list.get_item_text(i))
	return out


func test_browse_install_and_remove() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	_serve_index(server)
	game().set_setting("mods_index_url", base + "/v0/index.json")
	game().set_setting("mods_allow_network", true)
	var b: Node = BROWSER.new()
	add_to_tree(b)
	await _wait_loaded(b)
	assert_true(b._status.text.begins_with("Index aktuell"), b._status.text)
	var names := _row_names(b)
	assert_true(names.has("Fixture Bus"), str(names))
	assert_true(names.any(func(n): return n.contains("[im Spiel]")), "bundled default bus listed")
	b._search.text = "ann author"
	b._fill_list()
	assert_eq(_row_names(b), ["Fixture Bus"], "search finds authors")
	b._list.select(0)
	b._show_details()
	assert_eq(b._detail_labels.license.text, "Lizenz: CC0-1.0")
	assert_true(b._detail_labels.description.text.contains("[b]plain[/b]"), "plain text, no BBCode")
	assert_true(b._install.visible and b._install.text == "Herunterladen")
	assert_false(b._remove.visible)
	b._install.grab_focus()
	var backs := [0]
	b.back_requested.connect(func(): backs[0] += 1)
	b._install.pressed.emit()  # runs until the download awaits
	assert_false(b.can_go_back(), "no leaving mid-install")
	assert_true(b.back_button.disabled, "back button disabled mid-install")
	b.go_back()  # what Esc / B do
	assert_eq(backs[0], 0, "back refused mid-install")
	for i in 600:
		if not b.installer.busy:
			break
		await tree.process_frame
	await tree.process_frame
	assert_true(b.can_go_back() and not b.back_button.disabled, "back allowed again")
	assert_true(b._message.text.begins_with("Heruntergeladen"), b._message.text)
	var f: Control = tree.root.gui_get_focus_owner()
	assert_true(f != null and f.is_visible_in_tree(), "focus kept after the install hid its button")
	assert_eq(ModInstaller.installed_packages().get("test.app", {}).get("version"), "1.0.0")
	b._filter.select(1)
	b._fill_list()
	assert_true(_row_names(b).has("Fixture Bus  [installiert]"), str(_row_names(b)))
	b._search.text = ""
	b._fill_list()
	var i := _row_names(b).find("Fixture Bus  [installiert]")
	b._list.select(i)
	b._show_details()
	assert_true(b._remove.visible)
	assert_false(b._install.visible, "nothing newer to install")
	game().set_setting("vehicle", "test.app")
	b._remove.grab_focus()
	b._on_remove()
	assert_true(b._message.text.begins_with("Gelöscht"), b._message.text)
	assert_true(tree.root.gui_get_focus_owner() == b._list, "focus on the list after removing")
	assert_eq(game().settings.vehicle, VehicleCatalog.DEFAULT_ID, "deleting the chosen bus selects the default bus")
	assert_false(ModInstaller.installed_packages().has("test.app"))


## Serves an index with test.app in `versions` (each a real archive).
func _serve_versions(server: Node, versions: Array) -> void:
	var entries := {}
	for v: String in versions:
		var path := WORK.path_join("app-%s.zip" % v)
		var d := Zip.pack(path, Zip.package_files("test.app", v))
		entries[v] = { "sha256": d.sha256, "size": d.size, "manifest_sha256": d.manifest_sha256, "format_version": "0.1",
				"name": "Fixture Bus", "type": "vehicle", "kind": "bus", "license": "CC0-1.0",
				"authors": ["Ann Author"], "dependencies": {}, "description": "Fixture." }
		server.routes["/v0/packages/%s.zip" % d.sha256] = { "code": 200, "body": FileAccess.get_file_as_bytes(path) }
	var index := { "index_version": "0.1", "release": 10 + versions.size(), "generated": "2026-12-04T05:00:00Z",
			"packages": { "test.app": { "versions": entries } } }
	server.routes["/v0/index.json"] = { "code": 200, "body": JSON.stringify(index) }


func _wait_idle(b: Node) -> void:
	for i in 600:
		if not b.installer.busy:
			return
		await tree.process_frame
	fail("the install never ended")


func test_update_and_delete_with_confirmation() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	_serve_versions(server, ["1.0.0"])
	game().set_setting("mods_index_url", base + "/v0/index.json")
	game().set_setting("mods_allow_network", true)
	var stack := MenuStack.new()
	add_to_tree(stack)
	var b: MenuScreen = BROWSER.new()
	stack.push(b)
	await _wait_loaded(b)
	b._list.select(_row_names(b).find("Fixture Bus"))
	b._show_details()
	b._install.pressed.emit()
	await _wait_idle(b)
	assert_eq(b._filter.get_item_text(2), "Updates (0)")
	# A newer release appears in the index: "Aktualisieren".
	_serve_versions(server, ["1.0.0", "1.1.0"])
	b.refresh()
	await _wait_loaded(b)
	assert_eq(b._filter.get_item_text(2), "Updates (1)", "update count in the filter")
	b._filter.select(2)
	b._fill_list()
	assert_eq(_row_names(b), ["Fixture Bus  [Update]"])
	b._list.select(0)
	b._show_details()
	assert_eq(b._install.text, "Aktualisieren auf 1.1.0")
	b._install.pressed.emit()
	await _wait_idle(b)
	assert_eq(ModInstaller.installed_packages()["test.app"].version, "1.1.0")
	# "Löschen …" asks first; back cancels, "Löschen" deletes.
	b._filter.select(1)
	b._fill_list()
	b._list.select(0)
	b._show_details()
	assert_eq(b._remove.text, "Löschen …")
	var c: MenuScreen = b.ask_remove()
	await tree.process_frame
	assert_true(stack.top_screen() == c, "confirmation pushed")
	stack.pop()
	await tree.process_frame
	assert_true(ModInstaller.installed_packages().has("test.app"), "back cancels")
	game().set_setting("vehicle", "")  # automatic: test.app is not preferred, the default stays chosen
	c = b.ask_remove()
	await tree.process_frame
	assert_eq(c.primary_button.text, "Löschen")
	c.primary_button.pressed.emit()
	await tree.process_frame
	assert_true(stack.top_screen() == b, "back on the browser")
	assert_false(ModInstaller.installed_packages().has("test.app"), "deleted")
	assert_eq(game().settings.vehicle, "", "not the chosen bus: the choice stays")
	assert_true(b._message.text.begins_with("Gelöscht"), b._message.text)


func test_offline_without_cache() -> void:
	game().set_setting("mods_allow_network", false)
	var b: Node = BROWSER.new()
	add_to_tree(b)
	await _wait_loaded(b)
	assert_true(b._status.text.begins_with("Kein Index"), b._status.text)
	assert_true(_row_names(b).any(func(n): return n.contains("[im Spiel]")), "installed packages still shown")


func test_main_menu_opens_the_browser() -> void:
	game().set_setting("mods_allow_network", false)
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	var mods_button: Button = null
	for b in menu.find_children("*", "Button", true, false):
		if b.text == "Mods":
			mods_button = b
	assert_true(mods_button != null, "Mods button in the main menu")
	mods_button.pressed.emit()
	var mods: Node = menu.stack.top_screen()
	assert_true(mods.get_script() == BROWSER, "mod browser on top")
	assert_false(menu.home.visible)
	await _wait_loaded(mods)
	mods.back_button.pressed.emit()
	assert_true(menu.home.visible, "back returns to the home screen")


func test_back_while_the_index_loads_cancels_and_leaves() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	server.routes["/v0/index.json"] = { "hang": true }
	game().set_setting("mods_index_url", base + "/v0/index.json")
	game().set_setting("mods_allow_network", true)
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	var b: Node = menu.open_mods()
	for i in 30:
		await tree.process_frame
	assert_true(b._loading, "index still loading (server hangs)")
	b.back_button.pressed.emit()  # what Esc / B do
	assert_true(menu.stack.top_screen() == b, "not freed under the running fetch")
	for i in 120:
		if menu.stack.top_screen() != b:
			break
		await tree.process_frame
	assert_true(menu.stack.top_screen() == menu.home, "left once the cancelled fetch returned")
	for i in 3:
		await tree.process_frame  # the freed browser's coroutines must not resume (runner fails on errors)
