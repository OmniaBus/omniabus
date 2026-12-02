# Headless smoke test: verifies that the GDExtension loads and the physics
# backend is Jolt. Run via tools/smoke_test.sh.
extends SceneTree


func _initialize() -> void:
	var failures := 0

	if not ClassDB.class_exists("OmniaCore"):
		push_error("GDExtension not loaded: class OmniaCore missing")
		failures += 1
	else:
		var core = ClassDB.instantiate("OmniaCore")
		print("OmniaCore version: ", core.get_version())

	var engine: String = ProjectSettings.get_setting("physics/3d/physics_engine")
	print("3D physics engine: ", engine)
	if engine != "Jolt Physics":
		push_error("Expected Jolt Physics, got '%s'" % engine)
		failures += 1

	var tick: int = ProjectSettings.get_setting("physics/common/physics_ticks_per_second")
	print("Physics ticks per second: ", tick)

	print("SMOKE TEST ", "PASSED" if failures == 0 else "FAILED")
	quit(1 if failures > 0 else 0)
