# GPU cost breakdown: renders fixed views with one feature disabled at a time and reports
# the GPU frame time. Run on a display without VSync: tools/perf_breakdown.sh
# The baseline follows the Game settings (OMNIABUS_PRESET=low|medium|high|ultra,
# OMNIABUS_SETTINGS="key=value,..."); a variant only removes a feature that is on in it.
extends SceneTree

const SPOTS := [0.05, 0.35]  # town, forest edge
const VARIANTS := ["baseline", "no_shadows", "no_msaa", "no_fog", "no_trees", "no_buildings",
	"no_terrain_lod0", "no_terrain_all", "no_roads", "no_lamp_lights", "no_sky_light", "no_post_aa", "bilinear_up", "full_scale", "all_off"]
var _scene: Node
var _spot := 0
var _variant := 0
var _frame := 0
var _gpu := 0.0
var _n := 0
var _results := {}


func _initialize() -> void:
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	if _scene == null:
		if current_scene == null or not current_scene.has_node("TileWorld"):
			return false
		_scene = current_scene
		# The sky clock sets shadows every frame; freeze it so variants stick.
		var clock := _scene.get_node_or_null("SkyClock")
		if clock:
			clock.set_process(false)
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		_place()
		_apply()
		return false
	if _scene.get_node("TileWorld").ground_masks_pending():  # strips and read-backs skew the first variants
		_frame = 0
		return false
	_frame += 1
	if _frame > 40:
		_gpu += RenderingServer.viewport_get_measured_render_time_gpu(root.get_viewport_rid())
		_n += 1
	if _frame >= 160:
		var key: String = VARIANTS[_variant]
		_results[key] = _results.get(key, []) + [_gpu / _n]
		_variant += 1
		if _variant >= VARIANTS.size():
			_variant = 0
			_spot += 1
			if _spot >= SPOTS.size():
				_report()
				quit()
				return false
			_place()
		_reset()
		_apply()
	return false


func _reset() -> void:
	_frame = 0
	_gpu = 0.0
	_n = 0


func _place() -> void:
	var bus: Node3D = _scene.get_node("Bus")
	bus.external_control = true
	bus.brake = 1.0
	var pts: Array = _scene.get_node("TileWorld").tile.routes[0].points
	var i := int(SPOTS[_spot] * (pts.size() - 1))
	var p: Array = pts[i]
	var q: Array = pts[mini(i + 1, pts.size() - 1)]
	bus.global_transform = Transform3D(Basis(Vector3.UP, atan2(-(q[0] - p[0]), -(q[2] - p[2]))), Vector3(p[0], p[1] + 0.5, p[2]))


func _apply() -> void:
	var v: String = VARIANTS[_variant]
	var off_all := v == "all_off"
	var world: Node = _scene.get_node("TileWorld")
	var game := root.get_node("Game")
	(_scene.get_node("Sun") as DirectionalLight3D).shadow_enabled = int(game.settings.shadows) > 0 and not (v == "no_shadows" or off_all)
	game.apply_graphics(root)
	if v == "no_msaa" or off_all:
		root.msaa_3d = Viewport.MSAA_DISABLED
	if v == "no_post_aa":
		root.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
		root.use_taa = false
	if v == "bilinear_up":
		root.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	if v == "full_scale":
		root.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
		root.scaling_3d_scale = 1.0
	var env: Environment = (_scene.get_node("WorldEnvironment") as WorldEnvironment).environment
	env.fog_enabled = not (v == "no_fog" or off_all)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR if (v == "no_sky_light" or off_all) else Environment.AMBIENT_SOURCE_SKY
	for node in world.find_children("*", "GeometryInstance3D", true, false):
		var gi := node as GeometryInstance3D
		var n := String(gi.name)
		var hide := false
		if gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh and (gi as MultiMeshInstance3D).multimesh.use_colors:
			hide = v == "no_trees" or off_all  # trees are the coloured multimeshes
		elif n.begins_with("buildings"):
			hide = v == "no_buildings" or off_all
		elif n.begins_with("terrain"):
			hide = v == "no_terrain_all" or off_all or (n.ends_with("_lod0") and v == "no_terrain_lod0")
		elif n.begins_with("roads"):
			hide = v == "no_roads" or off_all
		gi.visible = not hide
	var lights := world.get_node_or_null("StreetLights")
	if lights:
		for l in lights.find_children("*", "SpotLight3D", false, false):
			(l as SpotLight3D).light_energy = 0.0 if (v == "no_lamp_lights" or off_all) else (l as SpotLight3D).light_energy


func _report() -> void:
	print("GPU ms (town / forest), delta vs baseline:")
	var base: Array = _results["baseline"]
	for v in VARIANTS:
		var r: Array = _results[v]
		print("  %-16s %5.1f %+5.1f | %5.1f %+5.1f" % [v, r[0], r[0] - base[0], r[1], r[1] - base[1]])
