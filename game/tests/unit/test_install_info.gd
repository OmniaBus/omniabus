extends "res://tests/framework/test_case.gd"
## install.json of a package and the version text made from it (core/install_info.gd, ADR 0021).


func test_parse() -> void:
	var d := InstallInfo.parse('{"build": 112, "channel": "test", "platform": "linux-x86_64"}')
	assert_eq(d, {"build": 112, "channel": "test", "platform": "linux-x86_64"})
	assert_true(d.build is int, "build is an int")
	for bad in ["", "{}", "[]", "x", '{"build": "112", "channel": "test", "platform": "p"}',
			'{"build": 0, "channel": "test", "platform": "p"}', '{"build": 1.5, "channel": "test", "platform": "p"}',
			'{"build": 1, "channel": "nightly", "platform": "p"}', '{"build": 1, "channel": "test"}']:
		assert_eq(InstallInfo.parse(bad), {}, bad)


func test_version_text() -> void:
	var plain: String = ProjectSettings.get_setting("application/config/version")
	assert_eq(InstallInfo.version_text({}), plain)
	assert_eq(InstallInfo.version_text({"build": 112, "channel": "stable", "platform": "p"}), plain)
	assert_eq(InstallInfo.version_text({"build": 112, "channel": "test", "platform": "p"}), plain + "-test.112")


## config/version stays X.Y.Z: mods and map data are compared with it (ADR 0021 §1).
func test_project_version_is_plain() -> void:
	assert_true(RegEx.create_from_string("^\\d+\\.\\d+\\.\\d+$").search(BusPackage.get_game_version()) != null)


func test_source_build_has_no_install_json() -> void:
	assert_eq(InstallInfo.read(), {})
