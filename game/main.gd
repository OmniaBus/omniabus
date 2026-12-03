extends Node3D
## Test-track scene: bus, camera, HUD. Shows build info in the window title.


func _ready() -> void:
	var core = ClassDB.instantiate("OmniaCore") if ClassDB.class_exists("OmniaCore") else null
	var core_version: String = core.get_version() if core else "NOT LOADED"
	var world := "Linz" if has_node("TileWorld") else "Teststrecke"
	get_window().title = "OmniaBus %s — %s" % [core_version, world]
	if not has_node("TileWorld") and has_node("Bus"):
		$Bus.set_destination("", "Testfahrt")
