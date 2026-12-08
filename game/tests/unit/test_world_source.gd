extends "res://tests/framework/test_case.gd"
## WorldSource (world/cdn/world_source.gd): the CDN or a developer source (ADR 0019 §4.1).


func test_default_is_the_cdn() -> void:
	set_env("OMNIABUS_WORLD_SOURCE", "")
	var s := WorldSource.configured()
	assert_eq(s.url, "https://cdn.omniabus.org/")
	assert_false(s.dev)
	assert_eq(s.root, "user://world/1")


func test_developer_source_has_its_own_cache() -> void:
	set_env("OMNIABUS_WORLD_SOURCE", "file:///tmp/my-cdn")
	var s := WorldSource.configured()
	assert_true(s.dev, "debug build: honoured")
	assert_eq(s.url, "file:///tmp/my-cdn/")
	assert_eq(s.root, "user://world-dev/%s/1" % "file:///tmp/my-cdn/".sha256_text().left(12))
	set_env("OMNIABUS_WORLD_SOURCE", "http://localhost:8000")
	assert_true(WorldSource.configured().dev)
	assert_true(WorldSource.configured().root != s.root, "another source, another cache")


func test_other_schemes_are_ignored() -> void:
	for url in ["http://example.com/", "ftp://x/", "relative/dir"]:
		set_env("OMNIABUS_WORLD_SOURCE", url)
		var s := WorldSource.configured()
		assert_false(s.dev, url)
		assert_eq(s.url, WorldSource.CDN_URL)
		assert_false(s.note.is_empty(), "logged why")
