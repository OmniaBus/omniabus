extends RefCounted
## Base class of the GDScript unit tests (runner: res://tests/run_unit_tests.gd).
## Every `test_*` method runs on a fresh instance; it may `await` (e.g. physics frames).
## Optional hooks: `before_each()` / `after_each()` (may await as well).

## Set by the runner before each test.
var tree: SceneTree
var _failures: PackedStringArray = []
var _checks := 0
var _expected_errors: PackedStringArray = []
var _nodes: Array[Node] = []
var _env := {}  # name -> previous value ("" = unset)
var _known_bug := ""
var _known_bug_symptom := ""


func before_each() -> void:
	pass


func after_each() -> void:
	pass


## Adds `node` to the scene tree root; it is freed after the test.
func add_to_tree(node: Node) -> Node:
	tree.root.add_child(node)
	_nodes.append(node)
	return node


## Sets an environment variable for this test only (restored afterwards).
func set_env(name: String, value: String) -> void:
	if not _env.has(name):
		_env[name] = OS.get_environment(name) if OS.has_environment(name) else null
	if value.is_empty():
		OS.unset_environment(name)
	else:
		OS.set_environment(name, value)


## The autoload "Game" (autoload names are unknown when test scripts compile).
func game() -> Node:
	return tree.root.get_node("Game")


## Absolute path of a committed fixture tile in tests/fixtures/tiles/ (outside the Godot project).
static func fixture_tile_dir(name := "mini") -> String:
	return ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/tiles").path_join(name).simplify_path()


## Marks this test as documenting a known, not yet fixed bug: if every problem of the test
## contains `symptom` (e.g. the message of the assertion that shows the bug), the runner reports
## it as "known bug" without failing the run. Any other problem still fails it, and so does a
## passing test (then remove the mark).
func known_bug(description: String, symptom: String) -> void:
	_known_bug = description
	_known_bug_symptom = symptom


## True on the dummy renderer (--headless): it keeps no MultiMesh/texture data.
func headless() -> bool:
	return DisplayServer.get_name() == "headless"


## Declares that an engine/script error containing `fragment` is expected in this test
## (e.g. a push_error on a failure path). Unexpected errors fail the test.
func expect_error(fragment: String) -> void:
	_expected_errors.append(fragment)


func assert_true(condition: bool, what := "") -> void:
	_check(condition, what if what else "expected true")


func assert_false(condition: bool, what := "") -> void:
	_check(not condition, what if what else "expected false")


func assert_eq(actual: Variant, expected: Variant, what := "") -> void:
	_check(typeof(actual) == typeof(expected) and actual == expected,
		"%s: got %s (%s), expected %s (%s)" % [what if what else "assert_eq", var_to_str(actual),
			type_string(typeof(actual)), var_to_str(expected), type_string(typeof(expected))])


func assert_near(actual: float, expected: float, tolerance: float, what := "") -> void:
	_check(absf(actual - expected) <= tolerance,
		"%s: got %.6f, expected %.6f ± %s" % [what if what else "assert_near", actual, expected, tolerance])


func assert_vec_near(actual: Vector3, expected: Vector3, tolerance: float, what := "") -> void:
	_check(actual.distance_to(expected) <= tolerance,
		"%s: got %s, expected %s ± %s" % [what if what else "assert_vec_near", actual, expected, tolerance])


func assert_between(actual: float, low: float, high: float, what := "") -> void:
	_check(actual >= low and actual <= high,
		"%s: got %.6f, expected within [%s, %s]" % [what if what else "assert_between", actual, low, high])


func fail(what: String) -> void:
	_check(false, what)


func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failures.append(message)


## Called by the runner after after_each(): frees added nodes, restores the environment.
func _cleanup() -> void:
	for node in _nodes:
		if is_instance_valid(node):
			node.queue_free()
	for name in _env:
		if _env[name] == null:
			OS.unset_environment(name)
		else:
			OS.set_environment(name, _env[name])
