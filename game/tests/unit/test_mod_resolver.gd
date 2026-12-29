extends "res://tests/framework/test_case.gd"
## ModResolver (mods/mod_resolver.gd): dependency resolution with ADR 0015 semantics.

const GAME := "0.1.0"


static func v(deps := {}, extra := {}) -> Dictionary:
	var e := { "sha256": "0".repeat(64), "size": 1, "manifest_sha256": "0".repeat(64), "format_version": "0.1",
			"name": "x", "type": "vehicle", "kind": "bus", "license": "CC0-1.0", "authors": ["a"],
			"dependencies": deps }
	e.merge(extra, true)
	return e


func _resolve(index: Dictionary, id: String, version: String, installed := {}, pre := false) -> Dictionary:
	return ModResolver.resolve(index, id, version, installed, pre, GAME)


func _plan(r: Dictionary) -> Array:
	assert_false(r.has("error"), str(r.get("error", "")))
	return r.get("plan", []).map(func(s): return "%s@%s:%s" % [s.id, s.version, s.action])


func test_picks_highest_matching_dependency_first() -> void:
	var index := {
		"p.app": { "versions": { "1.0.0": v({ "p.lib": "^1.2" }) } },
		"p.lib": { "versions": { "1.1.0": v(), "1.2.0": v(), "1.3.5": v(), "2.0.0": v() } },
	}
	assert_eq(_plan(_resolve(index, "p.app", "1.0.0")), ["p.lib@1.3.5:install", "p.app@1.0.0:install"])


func test_skips_yanked_withdrawn_prerelease_and_incompatible() -> void:
	var index := {
		"p.app": { "versions": { "1.0.0": v({ "p.lib": ">=1" }) } },
		"p.lib": { "versions": {
			"1.0.0": v(),
			"1.1.0": v({}, { "yanked": true }),
			"1.2.0": { "sha256": "0".repeat(64), "size": 1, "manifest_sha256": "0".repeat(64), "format_version": "0.1",
				"withdrawn": true, "withdrawn_reason": "no" },
			"1.3.0-beta.1": v(),
			"1.4.0": v({}, { "game_version": ">=0.2" }),
			"1.5.0": v({}, { "format_version": "1.0" }),
			"1.6.0": v({}, { "type": "asset-pack" }),
		} },
	}
	assert_eq(_plan(_resolve(index, "p.app", "1.0.0")), ["p.lib@1.0.0:install", "p.app@1.0.0:install"])
	assert_eq(_plan(_resolve(index, "p.app", "1.0.0", {}, true)), ["p.lib@1.0.0:install", "p.app@1.0.0:install"],
			"a requirement without a pre-release never matches one (Cargo/npm rule), opt-in or not")
	assert_eq(_plan(_resolve(index, "p.lib", "1.3.0-beta.1", {}, true)), ["p.lib@1.3.0-beta.1:install"],
			"a pre-release the player picked")


func test_backtracks_over_candidates() -> void:
	# The newest a needs c ^2, but b needs c ^1: the resolver must fall back to a 1.0.0.
	var index := {
		"p.root": { "versions": { "1.0.0": v({ "p.a": "^1", "p.b": "^1" }) } },
		"p.a": { "versions": { "1.0.0": v({ "p.c": "^1" }), "1.1.0": v({ "p.c": "^2" }) } },
		"p.b": { "versions": { "1.0.0": v({ "p.c": "^1" }) } },
		"p.c": { "versions": { "1.0.0": v(), "2.0.0": v() } },
	}
	var plan := _plan(_resolve(index, "p.root", "1.0.0"))
	assert_true("p.a@1.0.0:install" in plan, str(plan))
	assert_true("p.c@1.0.0:install" in plan, str(plan))
	assert_eq(plan.back(), "p.root@1.0.0:install")


func test_conflict_names_the_requirements() -> void:
	var index := {
		"p.root": { "versions": { "1.0.0": v({ "p.a": "^1", "p.c": "^2" }) } },
		"p.a": { "versions": { "1.0.0": v({ "p.c": "^1" }) } },
		"p.c": { "versions": { "1.0.0": v(), "2.0.0": v() } },
	}
	var r := _resolve(index, "p.root", "1.0.0")
	assert_true(r.has("error"))
	assert_true(r.error.contains("p.c"), r.error)


func test_missing_dependency() -> void:
	var index := { "p.root": { "versions": { "1.0.0": v({ "p.gone": "^1" }) } } }
	var r := _resolve(index, "p.root", "1.0.0")
	assert_true(r.get("error", "").contains("p.gone ist nicht im Index"), str(r))
	assert_true(r.error.contains("p.root 1.0.0"), "names who needs it: " + r.error)


func test_cycles_are_refused() -> void:
	var index := {
		"p.a": { "versions": { "1.0.0": v({ "p.b": "^1" }) } },
		"p.b": { "versions": { "1.0.0": v({ "p.a": "^1" }) } },
	}
	var r := _resolve(index, "p.a", "1.0.0")
	assert_true(r.get("error", "").contains("zyklus"), str(r))


func test_installed_versions_are_kept_when_they_fit() -> void:
	var index := {
		"p.app": { "versions": { "1.0.0": v({ "p.lib": "^1" }) } },
		"p.lib": { "versions": { "1.0.0": v(), "1.5.0": v() } },
	}
	var installed := { "p.lib": { "version": "1.0.0", "bundled": false, "dependencies": {} } }
	assert_eq(_plan(_resolve(index, "p.app", "1.0.0", installed)), ["p.lib@1.0.0:keep", "p.app@1.0.0:install"])
	installed["p.lib"].version = "0.9.0"
	assert_eq(_plan(_resolve(index, "p.app", "1.0.0", installed)), ["p.lib@1.5.0:update", "p.app@1.0.0:install"])


func test_bundled_packages_cannot_be_replaced() -> void:
	var index := {
		"p.app": { "versions": { "1.0.0": v({ "omniabus.default-bus": "^2" }) } },
		"omniabus.default-bus": { "versions": { "2.0.0": v() } },
	}
	var installed := { "omniabus.default-bus": { "version": "0.1.0", "bundled": true, "dependencies": {} } }
	var r := _resolve(index, "p.app", "1.0.0", installed)
	assert_true(r.get("error", "").contains("im Spiel enthalten"), str(r))


func test_explicit_choice_of_a_withdrawn_or_incompatible_version() -> void:
	var index := { "p.app": { "versions": {
		"1.0.0": { "sha256": "0".repeat(64), "size": 1, "manifest_sha256": "0".repeat(64), "format_version": "0.1",
			"withdrawn": true, "withdrawn_reason": "malware" },
		"2.0.0": v({}, { "game_version": ">=9" }) } } }
	assert_true(_resolve(index, "p.app", "1.0.0").error.contains("zurückgezogen"))
	assert_true(_resolve(index, "p.app", "2.0.0").error.contains("Spielversion"))


func test_compatible() -> void:
	assert_true(ModResolver.compatible(v(), GAME))
	assert_true(ModResolver.compatible(v({}, { "format_version": "0.2" }), GAME))
	assert_true(ModResolver.compatible(v({}, { "format_version": "0.3" }), GAME))
	assert_false(ModResolver.compatible(v({}, { "format_version": "0.4" }), GAME))
	assert_false(ModResolver.compatible(v({}, { "kind": "tram" }), GAME))
	assert_false(ModResolver.compatible(v({}, { "game_version": "<0.1" }), GAME))


func test_update_respects_installed_dependents() -> void:
	var index := { "p.lib": { "versions": { "1.0.0": v(), "1.5.0": v(), "2.0.0": v() } } }
	var installed := {
		"p.lib": { "version": "1.0.0", "bundled": false, "dependencies": {} },
		"p.app": { "version": "1.0.0", "bundled": false, "dependencies": { "p.lib": "^1" } },
	}
	var r := _resolve(index, "p.lib", "2.0.0", installed)
	assert_true(r.get("error", "").contains("p.app 1.0.0 (installiert)"), str(r))
	assert_eq(_plan(_resolve(index, "p.lib", "1.5.0", installed)), ["p.lib@1.5.0:update"])


func test_withdrawn_installed_version_is_not_kept() -> void:
	var index := {
		"p.app": { "versions": { "1.0.0": v({ "p.lib": "^1" }) } },
		"p.lib": { "versions": { "1.0.0": { "sha256": "0".repeat(64), "size": 1, "manifest_sha256": "0".repeat(64),
			"format_version": "0.1", "withdrawn": true, "withdrawn_reason": "x" }, "1.0.1": v() } },
	}
	var installed := { "p.lib": { "version": "1.0.0", "bundled": false, "dependencies": {}, "disabled": "x" } }
	assert_eq(_plan(_resolve(index, "p.app", "1.0.0", installed)), ["p.lib@1.0.1:update", "p.app@1.0.0:install"])
