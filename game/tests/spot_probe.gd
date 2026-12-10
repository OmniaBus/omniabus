# Frame cost at one spot, per quality knob and per scene part: where does the time go?
# Run on a display without VSync: tools/spot_probe.sh (see there for the environment).
# The bus stands where the session starts (OMNIABUS_START=line:... = first stop of the
# direction); the camera is the normal chase (or OMNIABUS_CAMERA=driver) view.
# Every variant starts from the settings the game loaded (settings.cfg + OMNIABUS_PRESET /
# OMNIABUS_SETTINGS) and changes one thing:
#   preset:<name>          a whole preset
#   set:<key>=<value>      one setting
#   hide:<category>        hides one category of scene geometry (see _category); a trailing *
#                          hides every category starting with the rest ("hide:Rail/*")
#   lamps_off              street-lamp spot lights off
#   shader:<res path>      the ground shader (lit_surface.gdshader) replaced by another one, e.g.
#                          a copy with a part switched off: compare shader versions in one run
#   priority:<n>           render_priority of the ground materials (draw order)
#   <variant>+<variant>    several at once ("shader:res://x.gdshader+set:ssao=false")
# SPOT_VARIANTS="current,preset:low,…" picks the list (default: DEFAULT_VARIANTS + every category
# found; "none" = no variants). SPOT_SHOTS=<dir> saves a screenshot per variant. Per variant it
# prints the frame interval, the CPU and GPU render time, the process and physics time of the
# frame (Performance monitors), draw calls, primitives and objects of the colour and the shadow pass.
# SPOT_GLIDE=<m/s> then moves the bus along route 0 at that speed to its end (the region streams
# as when driving; no physics, so no autopilot can get stuck) and prints the frame times every
# 5 s: streaming and tile joins show up as frames over 50 ms.
# SPOT_ROUTE_M=<m>[,<m>…] runs the variants at these distances along route 0 instead of the start
# (the bus is frozen and set onto the route there, facing along it; streaming settles first).
# SPOT_AT=<x>,<z>,<heading deg> instead puts it at a scene position (heading 0 = north, 90 = east)
# on the ground below, e.g. a view the route does not pass. The scene frame is the start tile's.
extends SceneTree

const DEFAULT_VARIANTS := ["current", "preset:low", "preset:medium", "preset:high", "preset:ultra",
	"set:msaa=0", "set:shadows=0", "set:shadow_distance=60", "set:ssao=false", "set:aa_post=off",
	"set:render_scale=0.75", "set:view_distance=1200", "set:tree_quality=0", "set:terrain_quality=0",
	"set:water_quality=0", "lamps_off"]
const GPU_CLOCK_FILE := "/sys/class/drm/card0/gt_act_freq_mhz"
const SETTLE := 45  # frames after a change before measuring
const PLACE_TIMEOUT := 1200  # frames a spot may wait for ground below it
const MEASURE := 120

var _scene: Node
var _world: Node
var _game: Node
var _base := {}
var _variants: Array = []
var _v := -1
var _frame := 0
var _acc := {}
var _last_us := 0
var _shots := ""
var _hidden: Array[Node3D] = []
var _swapped: Array = []  # [ShaderMaterial, its own shader] replaced by a shader: variant
var _prioritised: Array = []  # [ShaderMaterial, its own render_priority] changed by a priority: variant
var _rows: Array = []
var _glide := 0.0  # m/s, 0 = no glide
var _glide_d := 0.0  # m along route 0
var _glide_acc := {}
var _glide_started := false
var _spots: Array = []  # m along route 0 (SPOT_ROUTE_M); empty = the start place
var _spot := 0
var _placed_frames := 0  # frames since the bus was put on the current spot
var _at := Vector3.INF  # SPOT_AT: x, heading (deg), z


func _initialize() -> void:
	_shots = OS.get_environment("SPOT_SHOTS")
	change_scene_to_file("res://linz.tscn")


func _process(_d: float) -> bool:
	var now := Time.get_ticks_usec()
	var dt := (now - _last_us) / 1000.0
	_last_us = now
	if _scene == null:
		var s := current_scene
		if s == null or not s.has_node("TileWorld") or s.get_node("TileWorld").loading:
			return false
		_scene = s
		_world = s.get_node("TileWorld")
		_game = root.get_node("Game")
		_base = _game.settings.duplicate()
		var bus: Node = s.get_node("Bus")
		bus.external_control = true
		bus.brake = 1.0
		RenderingServer.viewport_set_measure_render_time(root.get_viewport_rid(), true)
		for m in OS.get_environment("SPOT_ROUTE_M").split(",", false):
			_spots.append(float(m))
		var at := OS.get_environment("SPOT_AT").split(",", false)
		if at.size() == 3:
			_spots = [-1.0]  # one spot, placed by _place()
			_at = Vector3(float(at[0]), float(at[2]), float(at[1]))
		if not _spots.is_empty():
			_freeze_bus()
		print("spot probe: %s, %s, %dx%d, settings %s" % [RenderingServer.get_video_adapter_name(),
			_game.active_renderer(), root.size.x, root.size.y, _game.current_preset()])
		return false
	if _glide_started:
		_glide_step(_d, dt)
		return false
	_placed_frames += 1
	var placed := true
	if not _spots.is_empty() and _v < 0:
		# Again every frame until it settles: tiles joining under a far spot bring its ground
		# (collision) and the stitched route only now.
		placed = _place(_spot)
	if _world.ground_masks_pending() or _world.stream_status().downloading or _world.stream_busy() or _world.ground_pending() \
			or (not _spots.is_empty() and (_placed_frames < 2 * SETTLE or not placed and _placed_frames < PLACE_TIMEOUT)):
		_frame = 0
		return false
	if _v < 0:
		if not placed:
			push_warning("spot probe: no ground below SPOT_AT %s after %d frames, the bus keeps its height" % [_at, PLACE_TIMEOUT])
		# The census and the default hide: list from where the bus stands now (each spot).
		_variants = _variant_list()
		_census()
		_next()
		return false
	_frame += 1
	if _frame > SETTLE:
		var vp := root.get_viewport_rid()
		_add("frame", dt)
		_add("cpu", RenderingServer.viewport_get_measured_render_time_cpu(vp))
		_add("gpu", RenderingServer.viewport_get_measured_render_time_gpu(vp))
		_add("process", Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0)
		_add("physics", Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
		_add("clock", _gpu_clock())
		for pass_name in ["vis", "shd"]:
			var t := RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE if pass_name == "vis" \
				else RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW
			_add(pass_name + "_draws", RenderingServer.viewport_get_render_info(vp, t, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME))
			_add(pass_name + "_prims", RenderingServer.viewport_get_render_info(vp, t, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME))
			_add(pass_name + "_objs", RenderingServer.viewport_get_render_info(vp, t, RenderingServer.VIEWPORT_RENDER_INFO_OBJECTS_IN_FRAME))
	if _frame == SETTLE + MEASURE:
		_report()
		if not _shots.is_empty():
			var img := root.get_texture().get_image()
			img.save_png(_shots.path_join("%s%02d_%s.png" % ["" if _spots.is_empty() or _at != Vector3.INF else "m%05.0f_" % _spots[_spot], _v, String(_variants[_v]).replace(":", "_").replace("=", "-").replace("/", "-")]))
		_next()
	return false


## One glide frame: move the bus `delta` * speed along route 0 (re-read every frame: it grows and
## is re-stitched while tiles stream in), log every 5 s, quit at the end of the route.
func _glide_step(delta: float, frame_ms: float) -> void:
	_glide_d += _glide * delta
	var end := _place_on_route(_glide_d)
	var vp := root.get_viewport_rid()
	var g := _glide_acc
	if g.is_empty():
		g.merge({"start": Time.get_ticks_usec(), "n": 0, "sum": 0.0, "max": 0.0, "slow": 0, "gpu": 0.0, "phys": 0.0})
	g.n += 1
	g.sum += frame_ms
	g.max = maxf(g.max, frame_ms)
	g.slow += 1 if frame_ms > 50.0 else 0
	g.gpu += RenderingServer.viewport_get_measured_render_time_gpu(vp)
	g.phys += Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	if Time.get_ticks_usec() - int(g.start) >= 5000000 or end:
		var st: Dictionary = _world.stream_status()
		print("glide %5.0f m  %5.1f fps  frame mean %5.1f max %6.1f ms  >50 ms %3d  gpu %5.1f  phys %4.1f  tiles %d%s" % [
			_glide_d, g.n / ((Time.get_ticks_usec() - int(g.start)) / 1e6), g.sum / g.n, g.max, g.slow,
			g.gpu / g.n, g.phys / g.n, _world.find_children("Tile_*", "", false, false).size(),
			"  downloading %d" % st.tiles if st.downloading else ""])
		_glide_acc = {}
	if end and str(_world.tile.routes[0].get("end", "end")) != "open":
		print("glide: end of the route")
		quit()


## Puts the bus `d` m along route 0 (re-read every call: it grows and is re-stitched while tiles
## stream in), facing along it. True at the end of the route.
func _place_on_route(d: float) -> bool:
	var pts: Array = _world.tile.routes[0].points
	var a := 0
	var along := 0.0
	while a < pts.size() - 2:
		var seg := Vector3(pts[a + 1][0] - pts[a][0], 0, pts[a + 1][2] - pts[a][2]).length()
		if along + seg >= d:
			break
		along += seg
		a += 1
	var p0 := Vector3(pts[a][0], pts[a][1], pts[a][2])
	var p1 := Vector3(pts[a + 1][0], pts[a + 1][1], pts[a + 1][2])
	var seg_len := maxf(Vector2(p1.x - p0.x, p1.z - p0.z).length(), 0.001)
	var at := p0.lerp(p1, clampf((d - along) / seg_len, 0.0, 1.0))
	var bus: Node3D = _scene.get_node("Bus")
	bus.global_transform = Transform3D(Basis(Vector3.UP, atan2(-(p1.x - p0.x), -(p1.z - p0.z))), at + Vector3.UP * 0.5)
	return a >= pts.size() - 2 and d >= along + seg_len


## Puts the bus on spot `i`; false if SPOT_AT found no ground below (it keeps its height).
func _place(i: int) -> bool:
	if _at == Vector3.INF:
		_place_on_route(_spots[i])
		return true
	var space := (_scene as Node3D).get_world_3d().direct_space_state
	var bus: Node3D = _scene.get_node("Bus")
	var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(_at.x, 3000.0, _at.z),
			Vector3(_at.x, -1000.0, _at.z), 0xFFFFFFFF, [bus.get_rid()]))
	var y: float = hit.position.y + 0.5 if not hit.is_empty() else bus.global_position.y
	var h := deg_to_rad(_at.y)
	bus.global_transform = Transform3D(Basis(Vector3.UP, atan2(-sin(h), cos(h))), Vector3(_at.x, y, _at.z))
	return not hit.is_empty()


func _freeze_bus() -> void:
	var bus: RigidBody3D = _scene.get_node("Bus")
	bus.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	bus.freeze = true


func _add(key: String, value: float) -> void:
	_acc[key] = _acc.get(key, 0.0) + value


func _variant_list() -> Array:
	var env := OS.get_environment("SPOT_VARIANTS")
	if env == "none":
		return []
	if not env.is_empty():
		return Array(env.split(",", false))
	var out: Array = DEFAULT_VARIANTS.duplicate()
	var cats := {}
	for gi in _geometry():
		cats[_category(gi)] = true
	var keys := cats.keys()
	keys.sort()
	for c in keys:
		out.append("hide:" + c)
	return out


func _geometry() -> Array:
	return _world.find_children("*", "GeometryInstance3D", true, false)


## "Meshes/buildings" style key: the container below the Tile_* node and the node name without
## its chunk/LOD numbers, so all chunks of one kind fall together.
func _category(gi: Node) -> String:
	var n := String(gi.name)
	var re := RegEx.create_from_string("([_-]?[0-9].*|_+)$")
	var stem := re.sub(n, "")
	var parent := gi.get_parent()
	var container := ""
	while parent != null and parent != _world:
		var pn := String(parent.name)
		if pn.begins_with("Tile_"):
			break
		container = re.sub(pn, "")
		parent = parent.get_parent()
	if gi is MultiMeshInstance3D and gi.has_meta("tree_lod"):
		stem = "trees"
	return (container + "/" if not container.is_empty() else "") + (stem if not stem.is_empty() else "?")


func _census() -> void:
	var count := {}
	var tris := {}
	for gi in _geometry():
		var c := _category(gi)
		count[c] = count.get(c, 0) + 1
		var inst := 1
		var mesh: Mesh = null
		if gi is MeshInstance3D:
			mesh = (gi as MeshInstance3D).mesh
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh:
			mesh = (gi as MultiMeshInstance3D).multimesh.mesh
			inst = (gi as MultiMeshInstance3D).multimesh.instance_count
		var t := 0
		if mesh is ArrayMesh:
			for s in (mesh as ArrayMesh).get_surface_count():
				t += _surface_tris(mesh as ArrayMesh, s)
		tris[c] = tris.get(c, 0) + t * inst
	print("scene census (nodes, triangles incl. instances, all LODs):")
	var keys := count.keys()
	keys.sort()
	for c in keys:
		print("  %-34s %6d nodes %9.0f k tris" % [c, count[c], tris[c] / 1000.0])


func _surface_tris(mesh: ArrayMesh, s: int) -> int:
	var n := mesh.surface_get_array_index_len(s)
	if n <= 0:
		n = mesh.surface_get_array_len(s)
	return n / 3


func _next() -> void:
	_restore()
	_v += 1
	_frame = 0
	_acc = {}
	if _v >= _variants.size() and _spot + 1 < _spots.size():
		_summary()
		_rows.clear()
		_spot += 1
		_v = -1
		_placed_frames = 0
		return
	if _v >= _variants.size():
		_summary()
		_glide = float(OS.get_environment("SPOT_GLIDE"))
		if _glide > 0.0:
			_glide_started = true
			_freeze_bus()
			print("glide along %s at %.1f m/s" % [_world.tile.routes[0].get("name", "route 0"), _glide])
			return
		quit()
		return
	_apply(String(_variants[_v]))


func _restore() -> void:
	for gi in _hidden:
		if is_instance_valid(gi):
			gi.visible = true
	_hidden.clear()
	for ms: Array in _swapped:
		(ms[0] as ShaderMaterial).shader = ms[1]
	_swapped.clear()
	for mp: Array in _prioritised:
		(mp[0] as ShaderMaterial).render_priority = mp[1]
	_prioritised.clear()
	_game.settings.merge(_base, true)
	_apply_settings()


func _apply(v: String) -> void:
	if "+" in v:
		for part in v.split("+", false):
			_apply(part)
		return
	if v.begins_with("priority:"):
		for m: ShaderMaterial in _ground_materials():
			if not _prioritised.any(func(mp: Array) -> bool: return mp[0] == m):
				_prioritised.append([m, m.render_priority])
			m.render_priority = int(v.substr(9))
	elif v.begins_with("shader:"):
		var shader := load(v.substr(7)) as Shader
		if shader == null:
			push_error("spot probe: %s is not a shader, variant skipped" % v.substr(7))
			return
		for m: ShaderMaterial in _ground_materials():
			if not _swapped.any(func(ms: Array) -> bool: return ms[0] == m):
				_swapped.append([m, m.shader])
			m.shader = shader
	elif v.begins_with("preset:"):
		_game.settings.merge(_game.PRESETS[v.substr(7)], true)
	elif v.begins_with("set:"):
		var kv := v.substr(4).split("=")
		var old = _game.settings[kv[0]]
		match typeof(old):
			TYPE_BOOL: _game.settings[kv[0]] = kv[1] in ["1", "true", "on"]
			TYPE_INT: _game.settings[kv[0]] = int(kv[1])
			TYPE_FLOAT: _game.settings[kv[0]] = float(kv[1])
			_: _game.settings[kv[0]] = kv[1]
	elif v.begins_with("hide:"):
		var cat := v.substr(5)
		var prefix := cat.ends_with("*")
		cat = cat.trim_suffix("*")
		for gi in _geometry():
			var c := _category(gi)
			if (c.begins_with(cat) if prefix else c == cat) and gi.visible:
				gi.visible = false
				_hidden.append(gi)
	elif v == "lamps_off":
		for l in _world.find_children("*", "Light3D", true, false):
			if (l as Light3D).visible:
				(l as Light3D).visible = false
				_hidden.append(l)
	_apply_settings()


## The ShaderMaterials of the scene that use the ground shader (each once), also those a
## shader: variant has swapped to another one (so "shader:…+priority:…" reaches them).
func _ground_materials() -> Array:
	var out := []
	for gi in _geometry():
		var m := (gi as GeometryInstance3D).material_override as ShaderMaterial
		if m == null or m in out:
			continue
		if (m.shader != null and m.shader.resource_path == "res://shaders/lit_surface.gdshader") \
				or _swapped.any(func(ms: Array) -> bool: return ms[0] == m):
			out.append(m)
	return out


func _apply_settings() -> void:
	_game.apply_graphics(root)
	_game.apply_world(_scene)


func _report() -> void:
	var n := float(MEASURE)
	var r := {}
	for k in _acc:
		r[k] = _acc[k] / n
	r.name = ("@%.0f " % _spots[_spot] if not _spots.is_empty() and _at == Vector3.INF else "") + String(_variants[_v])
	_rows.append(r)
	print("%-26s frame %6.1f ms (%5.1f fps)  cpu %5.1f  gpu %6.1f  proc %5.1f  phys %5.1f | color %5.0f draws %6.0f k prims %5.0f objs | shadow %5.0f draws %6.0f k prims %5.0f objs" % [
		r.name, r.frame, 1000.0 / r.frame, r.cpu, r.gpu, r.process, r.physics,
		r.vis_draws, r.vis_prims / 1000.0, r.vis_objs, r.shd_draws, r.shd_prims / 1000.0, r.shd_objs]
		+ (" | gpu clock %4.0f MHz" % r.clock if r.clock > 0.0 else ""))


## The GPU's actual clock (MHz) where the driver tells it (Linux i915), else 0. A busy CPU takes
## an integrated GPU's power budget: compare GPU times at their clocks.
func _gpu_clock() -> float:
	var f := FileAccess.open(GPU_CLOCK_FILE, FileAccess.READ)
	return float(f.get_line()) if f else 0.0


func _summary() -> void:
	if _rows.is_empty():
		return
	var base: Dictionary = _rows[0]
	print("summary vs %s (GPU / frame ms deltas):" % base.name)
	for r: Dictionary in _rows:
		print("  %-26s gpu %6.1f (%+6.1f)  frame %6.1f (%+6.1f)" % [r.name, r.gpu, r.gpu - base.gpu, r.frame, r.frame - base.frame])
