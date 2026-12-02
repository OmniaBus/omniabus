# GDScript unit test runner. Runs every `test_*` method of res://tests/unit/test_*.gd.
#   godot --headless --path game --script res://tests/run_unit_tests.gd [-- <filter>]
# <filter> keeps only tests whose "file::method" contains it. Exit code 1 on any failure.
# A test also fails on unexpected engine/script errors logged while it runs (see
# test_case.gd expect_error()). Tests write and delete in user:// (settings.cfg, tiles/), so
# the runner refuses to start unless XDG_DATA_HOME points to a scratch directory, confirmed by
# OMNIABUS_TEST_SCRATCH=1 (tools/run_tests.sh sets both) — real user data must never be touched.
extends SceneTree

const TEST_DIR := "res://tests/unit"


class ErrorCapture extends Logger:
	var errors: PackedStringArray = []
	var _mutex := Mutex.new()

	func _log_error(_function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_WARNING:
			return
		_mutex.lock()
		errors.append("%s %s (%s:%d)" % [code, rationale, file.get_file(), line])
		_mutex.unlock()

	func take() -> PackedStringArray:
		_mutex.lock()
		var out := errors
		errors = []
		_mutex.unlock()
		return out


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var xdg := OS.get_environment("XDG_DATA_HOME").simplify_path().trim_suffix("/")
	var default_xdg := OS.get_environment("HOME").path_join(".local/share").simplify_path()
	if xdg.is_empty() or xdg == default_xdg or OS.get_environment("OMNIABUS_TEST_SCRATCH") != "1":
		printerr("Refusing to run: tests write user://. Use tools/run_tests.sh, or set XDG_DATA_HOME "
			+ "to a scratch directory and OMNIABUS_TEST_SCRATCH=1 to confirm it is one")
		quit(2)
		return
	var filter := ""
	for arg in OS.get_cmdline_user_args():
		filter = arg
	var capture := ErrorCapture.new()
	OS.add_logger(capture)
	var started := Time.get_ticks_msec()
	var passed := 0
	var known := 0
	var failed: PackedStringArray = []
	var checks := 0
	for file in _test_files():
		var script := load(TEST_DIR.path_join(file)) as GDScript
		if script == null or not script.can_instantiate():
			failed.append("%s (does not load)" % file)
			print("FAIL %s: script does not load" % file)
			continue
		for method in _test_methods(script):
			var id := "%s::%s" % [file.get_basename(), method]
			if filter and not id.contains(filter):
				continue
			capture.take()
			var t0 := Time.get_ticks_usec()
			var test = script.new()
			test.tree = self
			await test.before_each()
			await test.call(method)
			await test.after_each()
			test._cleanup()
			await process_frame  # let queued frees and deferred calls settle inside this test
			var problems: PackedStringArray = test._failures.duplicate()
			for err in capture.take():
				if not _expected(err, test._expected_errors):
					problems.append("unexpected error: " + err)
			checks += test._checks
			var ms := (Time.get_ticks_usec() - t0) / 1000.0
			if test._known_bug and problems.is_empty():
				failed.append(id)
				print("  FAIL %s: passes now, remove known_bug(\"%s\")" % [id, test._known_bug])
			elif test._known_bug and Array(problems).all(func(p: String) -> bool: return p.contains(test._known_bug_symptom)):
				known += 1
				print("  BUG  %s: known bug: %s" % [id, test._known_bug])
				for p in problems:
					print("         " + p)
			elif problems.is_empty():
				passed += 1
				print("  ok   %s (%.0f ms)" % [id, ms])
			else:
				failed.append(id)
				print("  FAIL %s" % id)
				for p in problems:
					print("         " + p)
	OS.remove_logger(capture)
	print("\n%d passed, %d failed, %d known bugs, %d checks in %.1f s" % [passed, failed.size(), known, checks,
		(Time.get_ticks_msec() - started) / 1000.0])
	if passed + known == 0 and failed.is_empty():
		print("no tests matched")
		failed.append("<none>")
	print("UNIT TESTS ", "PASSED" if failed.is_empty() else "FAILED")
	quit(0 if failed.is_empty() else 1)


func _test_files() -> PackedStringArray:
	var out: PackedStringArray = []
	for f in DirAccess.get_files_at(TEST_DIR):
		if f.begins_with("test_") and f.ends_with(".gd"):
			out.append(f)
	out.sort()
	return out


func _test_methods(script: GDScript) -> PackedStringArray:
	var out: PackedStringArray = []
	for m in script.get_script_method_list():
		var name: String = m.name
		if name.begins_with("test_") and not out.has(name):
			out.append(name)
	return out


func _expected(err: String, fragments: PackedStringArray) -> bool:
	for f in fragments:
		if err.contains(f):
			return true
	return false
