extends "res://tests/framework/test_case.gd"
## Hint about newer versions (game/updates/, ADR 0021 §4/§5/§7). The signed files are vectors of the
## release tools: tests/fixtures/updates/make_vectors.py.

const TEST_112 := {"build": 112, "channel": "test", "platform": "linux-x86_64"}

var _v: Dictionary
var _answers := {}  # file name -> body String, or int = HTTP error, or null = no connection
var _asked: Array[String] = []
var _settings := {"update_channel": "", "update_check": true}


func before_each() -> void:
	var path := ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/updates/vectors.json").simplify_path()
	_v = JSON.parse_string(FileAccess.get_file_as_string(path))
	_answers = {"keys.json": _v.keys.same}
	PackageArchive.remove_tree(ProjectSettings.globalize_path("user://updates-test"))


func _fetch(url: String, max_bytes: int) -> Dictionary:
	assert_eq(max_bytes, UpdateFeed.MAX_BYTES)
	_asked.append(url.trim_prefix(UpdateCheck.BASE_URL))
	await tree.process_frame
	var a: Variant = _answers.get(url.trim_prefix(UpdateCheck.BASE_URL), 404)
	if a == null:
		return {"code": 0, "body": PackedByteArray(), "headers": {}, "error": "keine Verbindung zum Server"}
	if a is int:
		return {"code": a, "body": PackedByteArray(), "headers": {}, "error": ""}
	return {"code": 200, "body": (a as String).to_utf8_buffer(), "headers": {}, "error": ""}


func _make(install := TEST_112, trusted: Variant = null) -> UpdateCheck:
	var u := UpdateCheck.new()
	u.fetch = _fetch
	u.settings = _settings
	u.cache_dir = "user://updates-test"
	add_to_tree(u)
	u.setup(install, _v.trusted if trusted == null else trusted)
	return u


## The state after one check with this feed in the channel Test.
func _after(feed: Variant, file := "test.json") -> UpdateCheck:
	_answers[file] = _v.feeds[feed] if feed is String and _v.feeds.has(feed) else feed
	var u := _make()
	await u.check()
	return u


func test_newer_build() -> void:
	var u := await _after("newer")
	assert_eq(u.status, UpdateCheck.AVAILABLE)
	assert_eq(u.latest.version, "0.4.0-test.113")
	assert_eq(u.latest.notes, "- Türen schließen leiser (#90)\n- Zweite Zeile")
	assert_eq(u.page(), "https://github.com/OmniaBus/omniabus/releases/tag/test-113")
	assert_eq(_asked, ["keys.json", "test.json"] as Array[String])


func test_same_or_older_build_is_never_offered() -> void:
	for feed in ["same", "older"]:
		assert_eq((await _after(feed)).status, UpdateCheck.CURRENT, feed)


func test_untrusted_files_give_a_visible_hint_without_their_content() -> void:
	for feed in ["stranger", "tampered", "new_key", "schema_2"]:
		var u := await _after(feed)
		assert_eq(u.status, UpdateCheck.UNVERIFIABLE, feed)
		assert_eq(u.latest, {}, feed)
		assert_eq(u.page(), UpdateCheck.DOWNLOAD_PAGE, feed)


func test_signed_but_wrong_content() -> void:
	for feed in ["wrong_channel", "foreign_page", "page_trick", "build_text", "build_fraction"]:
		assert_eq((await _after(feed)).status, UpdateCheck.FAILED, feed)


func test_offline_and_broken_answers_are_silent() -> void:
	for feed in [null, 500, 404, "", "<html>Bitte anmelden</html>", "[]", "{\"payload\": \"???\", \"sigs\": []}"]:
		var u := await _after(feed)
		assert_eq(u.status, UpdateCheck.FAILED, str(feed))
		assert_true(u.reason.length() > 10, "says why: %s" % u.reason)


func test_the_test_key_is_never_accepted_for_stable() -> void:
	_settings.update_channel = "stable"
	for feed in ["stable_by_test_key", "stable_by_test_key_renamed"]:
		assert_eq((await _after(feed, "stable.json")).status, UpdateCheck.UNVERIFIABLE, feed)


func test_changing_to_stable_never_goes_back() -> void:
	_settings.update_channel = "stable"
	assert_eq((await _after("stable_older", "stable.json")).status, UpdateCheck.WAITING)
	assert_eq((await _after("stable_newer", "stable.json")).status, UpdateCheck.AVAILABLE)


func test_key_list_replaces_a_key() -> void:
	_answers["keys.json"] = _v.keys.newer
	assert_eq((await _after("new_key")).status, UpdateCheck.AVAILABLE)
	# The old key counts no more, also after a restart and when an old list is served again.
	_answers["keys.json"] = _v.keys.same
	assert_eq((await _after("newer")).status, UpdateCheck.UNVERIFIABLE)


func test_no_check_without_a_key_list() -> void:
	for keys in [null, 404, "garbage"]:
		_answers["keys.json"] = keys
		assert_eq((await _after("newer")).status, UpdateCheck.FAILED, str(keys))
	_answers["keys.json"] = _v.keys.foreign
	assert_eq((await _after("newer")).status, UpdateCheck.UNVERIFIABLE)


func test_known_update_survives_restart_and_offline() -> void:
	await _after("newer")
	_answers = {"keys.json": null}
	_asked.clear()
	var u := _make()
	assert_eq(u.status, UpdateCheck.AVAILABLE, "from the cache")
	u.check_if_due()
	assert_eq(_asked.size(), 0, "not again within six hours")
	await u.check()
	assert_eq(u.status, UpdateCheck.AVAILABLE, "still there when offline")
	# The cache is no way around the signature.
	var f := FileAccess.open("user://updates-test/test.json", FileAccess.WRITE)
	f.store_string(_v.feeds.stranger)
	f.close()
	assert_eq(_make().status, UpdateCheck.UNKNOWN)


func test_automatic_check() -> void:
	_answers["test.json"] = _v.feeds.newer
	_settings.update_check = false
	var u := _make()
	u.check_if_due()
	assert_eq(_asked.size(), 0, "switched off")
	_settings.update_check = true
	u.check_if_due()
	u.check_if_due()
	await u.changed
	assert_eq(_asked.size(), 2, "one check at a time")


func test_channel_changed_while_asking() -> void:
	_answers["test.json"] = _v.feeds.newer
	_answers["stable.json"] = _v.feeds.stable_older
	var u := _make()
	u.check()
	_settings.update_channel = "stable"
	while u.status == UpdateCheck.CHECKING:
		await tree.process_frame
	assert_eq(u.status, UpdateCheck.WAITING)


## Like the settings: a failed check must not bring back the answer of the other channel.
func test_channel_changed_during_a_check_that_fails() -> void:
	for broken: Variant in [null, 404]:
		_settings.update_channel = "test"
		_answers = {"keys.json": _v.keys.same, "test.json": _v.feeds.newer, "stable.json": _v.feeds.stable_older}
		var u := _make()
		await u.check()
		assert_eq(u.status, UpdateCheck.AVAILABLE)
		_answers["test.json"] = broken
		u.check()
		_asked.clear()
		_settings.update_channel = "stable"
		u.channel_changed()
		assert_eq(u.latest, {})
		while u.status == UpdateCheck.CHECKING:
			await tree.process_frame
		assert_eq(u.status, UpdateCheck.WAITING, str(broken))
		assert_true("stable.json" in _asked)


func test_text_of_waiting_names_the_channel() -> void:
	_settings.update_channel = "test"
	_answers["test.json"] = _v.feeds.older
	var u := _make({"build": 112, "channel": "stable", "platform": "linux-x86_64"})
	await u.check()
	assert_eq(u.status, UpdateCheck.WAITING)
	assert_true("Test-Version" in u.describe().text)


func test_unreadable_answer_keeps_what_is_known() -> void:
	var u := await _after("newer")
	u._last_check = 0
	for answer in ["<html>Bitte anmelden</html>", "wrong_channel"]:
		_answers["test.json"] = _v.feeds.get(answer, answer)
		await u.check()
		assert_eq(u.status, UpdateCheck.AVAILABLE, answer)
		assert_eq(u.latest.build, 113)
		assert_eq(u._last_check, 0, "asks again at the next visit")


func test_withdrawn_key_ends_the_hint_without_a_feed() -> void:
	var u := await _after("newer")
	_answers = {"keys.json": _v.keys.newer, "test.json": null}
	await u.check()
	assert_eq(u.status, UpdateCheck.FAILED)
	assert_eq(u.latest, {})


func test_restart_after_an_untrusted_answer_asks_again() -> void:
	for untrusted in [["same", "schema_2"], ["foreign", "same"]]:  # key list, feed
		_answers["keys.json"] = _v.keys.same
		assert_eq((await _after("same")).status, UpdateCheck.CURRENT)
		_answers["keys.json"] = _v.keys[untrusted[0]]
		assert_eq((await _after(untrusted[1])).status, UpdateCheck.UNVERIFIABLE)
		var u := _make()
		assert_eq(u.status, UpdateCheck.UNKNOWN, "does not claim to be up to date")
		_asked.clear()
		u.check_if_due()
		while u.status == UpdateCheck.CHECKING:
			await tree.process_frame
		assert_eq(u.status, UpdateCheck.UNVERIFIABLE)
		assert_true(_asked.size() > 0)


func test_restart_with_a_cached_file_that_no_longer_counts_asks_again() -> void:
	await _after("newer")
	var f := FileAccess.open("user://updates-test/test.json", FileAccess.WRITE)
	f.store_string(_v.feeds.stranger)
	f.close()
	var u := _make()
	_asked.clear()
	u.check_if_due()
	await u.changed
	assert_eq(u.status, UpdateCheck.AVAILABLE)


func test_answers_without_an_update_count_as_asked() -> void:
	for keys in ["same", "foreign"]:
		_answers = {"keys.json": _v.keys[keys]}  # no feed: 404
		var u := _make()
		await u.check()
		_asked.clear()
		u.check_if_due()
		assert_eq(_asked.size(), 0, keys)
		assert_true(u.status != UpdateCheck.CHECKING)
		PackageArchive.remove_tree(ProjectSettings.globalize_path("user://updates-test"))


func test_off_without_package_or_keys() -> void:
	for u: UpdateCheck in [_make({}), _make(TEST_112, {})]:
		assert_false(u.enabled())
		u.check_if_due()
		await u.check()
	assert_eq(_asked.size(), 0)


## The file in the game: {} until the keys exist, then a list that the backup key really signed.
func test_built_in_keys() -> void:
	var t := UpdateCheck.load_trusted(UpdateCheck.TRUSTED_KEYS)
	assert_true(t.is_empty() or not UpdateFeed.read_keys(JSON.stringify(t.list).to_utf8_buffer(), t.backup).has("error"))


func test_menu_shows_the_hint_and_the_notes() -> void:
	var g := game()
	var real: UpdateCheck = g.updates
	g.updates = await _after("newer")
	WorldData.override = WorldData.new()
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	assert_true(menu.home.update_button.is_visible_in_tree())
	assert_eq(menu.home.update_button.text, "Version 0.4.0-test.113 ist da")
	menu.home.update_button.pressed.emit()
	assert_eq(menu.stack.top_screen().title, "Version 0.4.0-test.113")
	assert_eq(menu.stack.top_screen().primary_button.text, "Zur Download-Seite")
	menu.stack.pop()
	var settings: MenuScreen = menu.open_settings()
	settings.show_category("updates")
	assert_eq(settings._rows.update_state.text, "Version 0.4.0-test.113 ist da.")
	assert_eq(settings._rows.update_channel.get_selected_metadata(), "test")
	menu.stack.pop()
	g.updates = real
	WorldData.override = null


func test_menu_during_a_check() -> void:
	var g := game()
	var real: UpdateCheck = g.updates
	WorldData.override = WorldData.new()
	g.updates = _make()
	g.updates.check()
	assert_eq(g.updates.status, UpdateCheck.CHECKING)
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	assert_false(menu.home.update_button.visible, "nothing known: no empty button")
	while g.updates.status == UpdateCheck.CHECKING:
		await tree.process_frame
	_answers["test.json"] = _v.feeds.newer
	await g.updates.check()
	g.updates.check()
	menu.home.update_hint()
	assert_eq(menu.home.update_button.text, "Version 0.4.0-test.113 ist da")
	menu.home.update_button.pressed.emit()
	var screen: MenuScreen = menu.stack.top_screen()
	assert_eq(screen.title, "Version 0.4.0-test.113", "known during the check")
	_answers["test.json"] = _v.feeds.stranger
	while g.updates.status == UpdateCheck.CHECKING:
		await tree.process_frame
	assert_eq(screen.title, "Update", "follows the end of the check")
	assert_true("nicht geprüft" in (screen.content.get_child(0) as Label).text)
	menu.stack.pop()
	g.updates = real
	WorldData.override = null


func test_source_build_shows_nothing() -> void:
	WorldData.override = WorldData.new()
	var menu: Control = load("res://menu/main_menu.tscn").instantiate()
	add_to_tree(menu)
	await tree.process_frame
	assert_false(menu.home.update_button.visible)
	assert_false(menu.open_settings()._tabs.has("updates"))
	WorldData.override = null
