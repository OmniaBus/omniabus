class_name SmokeRun
extends Node
## "--smoke" (ADR 0021 §3): proves that an exported package runs on this computer. Lets the main
## menu come up, then drives the default bus for a few seconds on the test track, and quits
## with 0 or 1. Works without a display (--headless) and without network: the menu gets no map
## data. Result line: "smoke: OK" or "smoke: FAILED: <what>". The caller also needs a timeout
## (a game without its extension cannot even get here) and looks for SCRIPT ERROR in the log
## (tools/release/smoke.py).

const FLAG := "--smoke"
const MENU_FRAMES := 30
const WAIT_S := 60.0
const SETTLE_S := 1.0
const DRIVE_S := 5.0
const MIN_SPEED := 2.0  # m/s after DRIVE_S


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var problem := await _run()
	print("smoke: %s (%s, %s)" % ["OK" if problem.is_empty() else "FAILED: " + problem, InstallInfo.version_text(),
			InstallInfo.read().get("platform", "no package")])
	get_tree().quit(0 if problem.is_empty() else 1)


## "" or what went wrong.
func _run() -> String:
	if not ClassDB.class_exists("OmniaCore"):
		return "the extension is not loaded"
	for i in MENU_FRAMES:
		await get_tree().process_frame
	var menu := get_tree().current_scene
	if menu == null or menu.scene_file_path != Game.MENU_SCENE or menu.get("home") == null or not menu.home.is_visible_in_tree():
		return "the main menu did not come up"
	# The scene of every real drive; running it would need map data.
	var world: PackedScene = load(Game.WORLD_SCENE)
	if world == null or not world.can_instantiate():
		return "the world cannot be loaded"
	if get_tree().change_scene_to_file(Game.TEST_TRACK_SCENE) != OK:
		return "the test track cannot be loaded"
	var bus: BusVehicle = null
	var deadline := Time.get_ticks_msec() + int(WAIT_S * 1000.0)
	while bus == null:
		if Time.get_ticks_msec() > deadline:
			return "no bus on the test track"
		await get_tree().process_frame
		var scene := get_tree().current_scene
		bus = scene.get_node_or_null("Bus") if scene != null and scene != menu else null
	if bus.scripts == null or bus.scripts.get_script_count() == 0:
		return "the scripts of the bus are missing"
	bus.external_control = true
	bus.brake = 1.0
	await _physics(SETTLE_S)
	var start := bus.global_position
	bus.selector = 1
	bus.parking_brake = false
	bus.brake = 0.0
	bus.throttle = 0.6
	await _physics(DRIVE_S)
	if bus.get_speed() < MIN_SPEED or bus.global_position.distance_to(start) < MIN_SPEED:
		return "the bus does not drive (%.1f m/s)" % bus.get_speed()
	for i in bus.scripts.get_script_count():
		if not bus.scripts.is_script_enabled(i):
			return "%s: %s" % [bus.scripts.get_script_name(i), bus.scripts.get_script_error(i)]
	return ""


func _physics(seconds: float) -> void:
	for i in int(seconds * Engine.physics_ticks_per_second):
		await get_tree().physics_frame
