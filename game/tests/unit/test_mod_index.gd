extends "res://tests/framework/test_case.gd"
## ModIndex (mods/mod_index.gd): strict validation of the compact index
## (docs/formats/mod-index-v0/index.schema.json), the offline cache and ETag refreshes against a
## local HTTP fixture server.

const Http := preload("res://tests/framework/http_fixture.gd")
const SHA := "84f0b5ae128cf328a295acb553d196fb3a55ed2548011b1e9483d9b975b57754"
const MSHA := "0000000000000000000000000000000000000000000000000000000000000001"


static func version_entry(extra := {}) -> Dictionary:
	var e := { "sha256": SHA, "size": 1234, "manifest_sha256": MSHA, "format_version": "0.1",
			"name": "Linz AG city bus", "type": "vehicle", "kind": "bus", "license": "CC-BY-SA-4.0",
			"authors": ["OmniaBus contributors"], "dependencies": {}, "game_version": ">=0.1" }
	e.merge(extra, true)
	return e


static func index_dict(packages: Dictionary, release := 1764800000) -> Dictionary:
	return { "index_version": "0.1", "release": release, "generated": "2026-12-04T05:00:00Z", "packages": packages }


static func one(entry: Dictionary, id := "omniabus.bus-linz-ag", version := "0.1.0") -> Dictionary:
	return index_dict({ id: { "versions": { version: entry } } })


func before_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path(ModIndex.CACHE_DIR))


func after_each() -> void:
	PackageArchive.remove_tree(ProjectSettings.globalize_path(ModIndex.CACHE_DIR))


func _err(d: Dictionary) -> String:
	return ModIndex.parse(JSON.stringify(d)).get("error", "")


func test_valid_index_parses() -> void:
	var d := one(version_entry())
	d["expires"] = "later"  # unknown top-level keys are ignored (phase 2)
	var r := ModIndex.parse(JSON.stringify(d))
	assert_false(r.has("error"), str(r.get("error")))
	var e: Dictionary = r.index.packages["omniabus.bus-linz-ag"].versions["0.1.0"]
	assert_eq(e.size, 1234, "sizes become int")
	assert_eq(r.index.release, 1764800000)


func test_withdrawn_and_yanked_entries() -> void:
	var withdrawn := { "sha256": SHA, "size": 5, "manifest_sha256": MSHA, "format_version": "0.1",
			"withdrawn": true, "withdrawn_reason": "licence claim" }
	assert_eq(_err(one(withdrawn)), "")
	assert_eq(_err(one(version_entry({ "yanked": true }))), "")
	withdrawn["name"] = "x"
	assert_true(_err(one(withdrawn)).contains("withdrawn"), "a withdrawn version carries only hashes and the reason")
	withdrawn.erase("name")
	withdrawn.erase("withdrawn_reason")
	assert_true(_err(one(withdrawn)).contains("withdrawn"))
	assert_true(_err(one(version_entry({ "yanked": false }))).contains("yanked"))
	assert_true(_err(one(version_entry({ "withdrawn_reason": "x" }))).contains("withdrawn"))
	withdrawn["withdrawn_reason"] = "x".repeat(501)
	assert_true(_err(one(withdrawn)).contains("500"))


func test_schema_violations_refuse_the_index() -> void:
	var cases := {
		"index_version": index_dict({}).merged({ "index_version": "1.0" }, true),
		"release": index_dict({}).merged({ "release": 1.5 }, true),
		"generated": index_dict({}).merged({ "generated": "yesterday" }, true),
		"packages must": index_dict({}).merged({ "packages": [] }, true),
		"not a package id": index_dict({ "NoPublisher": { "versions": {} } }),
		"semantic version": one(version_entry(), "omniabus.x", "1.0"),
		"semantic version ": one(version_entry(), "omniabus.x", "1.0.0+build"),
		"unknown key": one(version_entry({ "repository": "https://github.com/x/y" })),
		"sha256": one(version_entry({ "sha256": "ABC" })),
		"manifest_sha256": one(version_entry({ "manifest_sha256": SHA.to_upper() })),
		"size": one(version_entry({ "size": 0 })),
		"format_version": one(version_entry({ "format_version": "1" })),
		"authors": one(version_entry({ "authors": [1] })),
		"name must": one(version_entry({ "name": 5 })),
		"version requirement": one(version_entry({ "dependencies": { "omniabus.y": "not a req" } })),
		"dependency": one(version_entry({ "dependencies": { "Bad": "^1" } })),
		"game_version": one(version_entry({ "game_version": "soon" })),
		"missing key \"license\"": one(version_entry().merged({}, true).duplicate()),
	}
	cases["missing key \"license\""].packages["omniabus.bus-linz-ag"].versions["0.1.0"].erase("license")
	for what in cases:
		var err := _err(cases[what])
		assert_true(err.contains(what.strip_edges()), "%s -> %s" % [what, err])
	assert_true(ModIndex.parse("{not json").error.contains("JSON"))
	assert_true(ModIndex.parse("[]").error.contains("object"))
	var missing := index_dict({})
	missing.erase("packages")
	assert_true(_err(missing).contains("packages"))


func test_archive_url_is_next_to_the_index() -> void:
	assert_eq(ModIndex.archive_url(ModIndex.DEFAULT_URL, SHA), "https://cdn-mods.omniabus.org/v0/packages/%s.zip" % SHA)
	assert_eq(ModIndex.archive_url("file:///tmp/idx/index.json", "ab"), "file:///tmp/idx/packages/ab.zip")


func test_url_policy() -> void:
	assert_eq(ModHttp.url_problem("https://cdn-mods.omniabus.org/v0/index.json"), "")
	assert_eq(ModHttp.url_problem("http://127.0.0.1:8080/v0/index.json"), "")
	assert_eq(ModHttp.url_problem("http://localhost/x"), "")
	assert_false(ModHttp.url_problem("http://cdn-mods.omniabus.org/v0/index.json").is_empty(), "no plain http")
	assert_false(ModHttp.url_problem("http://127.0.0.1.evil.org/x").is_empty())
	assert_false(ModHttp.url_problem("ftp://x/y").is_empty())
	assert_eq(ModHttp.user_agent(), "OmniaBus/" + BusPackage.get_game_version())


func test_url_from_settings() -> void:
	assert_eq(ModIndex.url_from_settings({ "mods_index_url": "" }), ModIndex.DEFAULT_URL)
	assert_eq(ModIndex.url_from_settings({ "mods_index_url": " http://localhost/i.json " }), "http://localhost/i.json")


func test_refresh_caches_and_uses_etag() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	var http: ModHttp = add_to_tree(ModHttp.new())
	server.routes["/v0/index.json"] = { "code": 200, "body": JSON.stringify(one(version_entry())), "etag": "\"v1\"" }
	var url := base + "/v0/index.json"
	var r: Dictionary = await ModIndex.refresh(http, url, true)
	assert_eq(r.source, "network", r.warning)
	assert_true(r.index.packages.has("omniabus.bus-linz-ag"))
	assert_eq(server.requests[0].headers.get("user-agent"), ModHttp.user_agent(), "plain User-Agent")
	assert_false(server.requests[0].headers.has("cookie"))
	assert_false(server.requests[0].headers.has("if-none-match"))
	r = await ModIndex.refresh(http, url, true)
	assert_eq(server.requests[1].headers.get("if-none-match"), "\"v1\"", "conditional request")
	assert_eq(r.source, "network", r.warning)
	assert_true(r.index.packages.has("omniabus.bus-linz-ag"), "304 keeps the cached index")


func test_offline_falls_back_to_the_cache() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	var http: ModHttp = add_to_tree(ModHttp.new())
	var url := base + "/v0/index.json"
	server.routes["/v0/index.json"] = { "code": 200, "body": JSON.stringify(one(version_entry())) }
	await ModIndex.refresh(http, url, true)
	server.stop()
	var r: Dictionary = await ModIndex.refresh(http, url, true)
	assert_eq(r.source, "cache")
	assert_false(r.warning.is_empty())
	assert_true(r.index.packages.has("omniabus.bus-linz-ag"))


func test_network_off_makes_no_request() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	var http: ModHttp = add_to_tree(ModHttp.new())
	var r: Dictionary = await ModIndex.refresh(http, base + "/v0/index.json", false)
	assert_eq(r.source, "none")
	assert_eq(r.index, null)
	for i in 3:
		await tree.process_frame
	assert_eq(server.requests.size(), 0)


func test_older_or_invalid_index_keeps_the_cache() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	var http: ModHttp = add_to_tree(ModHttp.new())
	var url := base + "/v0/index.json"
	server.routes["/v0/index.json"] = { "code": 200, "body": JSON.stringify(one(version_entry(), "omniabus.new", "1.0.0")) }
	await ModIndex.refresh(http, url, true)
	var older := one(version_entry(), "omniabus.old", "1.0.0")
	older.release = 5
	server.routes["/v0/index.json"] = { "code": 200, "body": JSON.stringify(older) }
	var r: Dictionary = await ModIndex.refresh(http, url, true)
	assert_eq(r.source, "cache", "no rollback to an older index")
	assert_true(r.index.packages.has("omniabus.new"))
	server.routes["/v0/index.json"] = { "code": 200, "body": "{\"index_version\": \"0.1\"}" }
	r = await ModIndex.refresh(http, url, true)
	assert_eq(r.source, "cache")
	assert_true(r.warning.contains("ungültig"))
	assert_true(ModIndex.load_cache().index.packages.has("omniabus.new"), "the cache is not overwritten")


func test_oversized_index_is_refused() -> void:
	var server: Node = add_to_tree(Http.new())
	var base: String = server.start()
	var http: ModHttp = add_to_tree(ModHttp.new())
	var big := PackedByteArray()
	big.resize(ModIndex.MAX_BYTES + 10)
	server.routes["/big.json"] = { "code": 200, "body": big }
	var r: Dictionary = await http.fetch(base + "/big.json", ModIndex.MAX_BYTES)
	assert_true(r.error.contains("größer"), r.error)


func test_cache_is_per_url() -> void:
	ModIndex.save_cache(JSON.stringify(one(version_entry())), "http://localhost:1/a.json", "")
	var http: ModHttp = add_to_tree(ModHttp.new())
	var r: Dictionary = await ModIndex.refresh(http, "http://localhost:1/b.json", false)
	assert_eq(r.index, null, "an override URL never shows the other index's cache")
	r = await ModIndex.refresh(http, "http://localhost:1/a.json", false)
	assert_eq(r.source, "cache")


func test_file_url_for_development() -> void:
	var dir := ProjectSettings.globalize_path("user://mods-file-index")
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(dir.path_join("index.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(one(version_entry())))
	f.close()
	var http: ModHttp = add_to_tree(ModHttp.new())
	var r: Dictionary = await ModIndex.refresh(http, "file://" + dir.path_join("index.json"), true)
	assert_eq(r.source, "network", r.warning)
	PackageArchive.remove_tree(dir)


func test_split_url() -> void:
	assert_eq(ModHttp._split_url("https://cdn-mods.omniabus.org/v0/index.json"),
			{ "tls": true, "host": "cdn-mods.omniabus.org", "port": 443, "path": "/v0/index.json" })
	assert_eq(ModHttp._split_url("http://127.0.0.1:8080/i.json#frag").path, "/i.json", "fragment dropped")
	assert_eq(ModHttp._split_url("http://127.0.0.1:8080/i.json").port, 8080)
	var v6 := ModHttp._split_url("https://[::1]:8443/x")
	assert_eq([v6.host, v6.port, v6.path], ["::1", 8443, "/x"])
	assert_eq(ModHttp._split_url("https://[2001:db8::1]/x").port, 443)
	for bad in ["https://user@evil.org/x", "https://h:0/x", "https://h:99999/x", "https://h:abc/x",
			"https://[::1/x", "https://:443/x"]:
		assert_true(ModHttp._split_url(bad).has("error"), bad)
		assert_false(ModHttp.url_problem(bad).is_empty(), "refused: " + bad)
