extends "res://tests/framework/test_case.gd"
## The constrained ground (optional part ground.bin, ADR 0018; tile_world.gd _build_ground, C++
## GroundBuilder) on the synthetic fixture region tests/fixtures/tiles/ground-region: the west
## tile carries the part (a road z = -3..3 m, a sidewalk z = 3..5 m 12 cm higher, ground around;
## make_ground_region.py), the east tile does not.

const TILE_WORLD := preload("res://world/tile_world.gd")
const WEST := "18/141475/90765"
const EAST := "18/141476/90765"
const COPY := "user://test_ground_region"

var _world: Node3D


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir("ground-region"))


func after_each() -> void:
	game().start_place = {}
	_remove_tree(ProjectSettings.globalize_path(COPY))


func _remove_tree(path: String) -> void:
	var d := DirAccess.open(path)
	if d == null:
		return
	for sub in d.get_directories():
		_remove_tree(path.path_join(sub))
	for f in d.get_files():
		d.remove(f)
	DirAccess.remove_absolute(path)


func _load() -> Node3D:
	var root := Node3D.new()
	var bus := Node3D.new()
	bus.name = "Bus"
	root.add_child(bus)
	_world = TILE_WORLD.new()
	_world.name = "World"
	_world.bus_path = NodePath("../Bus")
	root.add_child(_world)
	add_to_tree(root)
	return _world


func _tile(id: String) -> Node3D:
	return _world.get_node("Tile_" + id.replace("/", "_"))


func _meshes(tile: Node3D, pattern: String) -> Array:
	return tile.find_children(pattern, "MeshInstance3D", true, false)


## Scene position of a west-tile frame point (x east, z south) at height y.
func _west(x: float, y: float, z: float) -> Vector3:
	return _tile(WEST).global_transform * Vector3(x, y, z)


func _hit(from: Vector3, to: Vector3) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to)
	return _world.get_world_3d().direct_space_state.intersect_ray(q)


## Height (west tile frame) of the collision below (x, z).
func _ground_y(x: float, z: float) -> float:
	var hit := _hit(_west(x, 400.0, z), _west(x, 200.0, z))
	return (_tile(WEST).global_transform.affine_inverse() * hit.position).y if hit.has("position") else NAN


func test_ground_tile_draws_one_mesh_instead_of_terrain_and_roads() -> void:
	_load()
	var west := _tile(WEST)
	var east := _tile(EAST)
	assert_true(west.get_meta("ground_mesh", false), "the west tile uses its ground part")
	assert_false(east.get_meta("ground_mesh", false), "the east tile has none")
	for kind in ["terrain_*_lod0", "terrain_*_lod2", "roads_ground_*_lod0", "sidewalks_ground_*_lod0", "kerbs_ground_*_lod0"]:
		assert_true(_meshes(west, kind).size() > 0, "west tile has %s meshes" % kind)
	var layer0 := _meshes(west, "roads*").filter(func(m: Node) -> bool: return not String(m.name).contains("_ground_"))
	assert_eq(layer0.size(), 0, "meshes.glb's ground-level roads are dropped on the ground tile")
	assert_true(_meshes(east, "roads*").size() > 0, "the east tile keeps its road meshes")
	assert_eq(_meshes(east, "roads_ground*").size(), 0)
	# The four quadrants are four chunks (rows/cols -1 and 0 of the tile frame).
	var chunks := {}
	for m: Node in _meshes(west, "terrain_*_lod0"):
		chunks[String(m.name)] = true
	assert_eq(chunks.size(), 4, "one terrain chunk per quadrant: %s" % [chunks.keys()])
	var road: MeshInstance3D = _meshes(west, "roads_ground_*_lod0")[0]
	assert_eq(road.material_override, _world._materials.roads, "roads take the asphalt material")
	assert_eq(road.visibility_range_end, TILE_WORLD.LOD_RANGES.lod0.y, "road LOD 0 switches with the terrain")
	var g := game()
	var keep: int = g.settings.terrain_quality
	g.settings.terrain_quality = 0
	g.apply_terrain_quality(_world)
	var q: Dictionary = g.TERRAIN_QUALITY[0]
	assert_eq(road.visibility_range_end, float(q.lod0), "graphics settings move its LOD distance too")
	var road1: MeshInstance3D = _meshes(west, "roads_ground_*_lod1")[0]
	assert_eq(road1.visibility_range_begin, float(q.lod0), "LOD 1 roads follow the same setting")
	g.settings.terrain_quality = keep
	g.apply_terrain_quality(_world)


func test_the_ground_collides_with_the_same_triangles() -> void:
	_load()
	await tree.physics_frame
	await tree.physics_frame
	var west := _tile(WEST)
	var col: Node = west.get_node("TerrainCollision")
	var heightmaps := col.find_children("*", "CollisionShape3D", false, false).filter(
		func(c: Node) -> bool: return (c as CollisionShape3D).shape is HeightMapShape3D)
	assert_eq(heightmaps.size(), 0, "no heightfield collision on the ground tile")
	assert_eq(col.get_child_count(), 4, "one ground collision piece per chunk")
	assert_true(_tile(EAST).get_node("TerrainCollision").get_child_count() > 0, "the east tile keeps its heightfield")
	var road := _ground_y(-30.0, 1.5)
	var walk := _ground_y(-30.0, 4.0)
	var beside := _ground_y(-30.0, -20.0)
	assert_false(is_nan(road) or is_nan(walk) or is_nan(beside), "rays hit the ground")
	assert_near(walk - road, 0.12 + (4.0 - 1.5) * _slope_z(), 0.01, "the sidewalk is a kerb height above the road")
	# The kerb wall stops a horizontal ray from the road towards the sidewalk at z = 3 m.
	var y := road + 0.06
	var hit := _hit(_west(-30.0, y, 2.0), _west(-30.0, y, 4.5))
	assert_true(hit.has("position"), "the kerb is a wall")
	if hit.has("position"):
		assert_near((west.global_transform.affine_inverse() * hit.position).z, 3.0, 0.01, "at the road edge")
	# The ground meets the road edge: no step between the road and the ground at its north edge.
	assert_near(_ground_y(-30.0, -2.99) - _ground_y(-30.0, -3.01), 0.0, 0.01, "the ground meets the road flush")


## Height change per metre south in the west tile (fixture terrain: 2 cm per m north).
func _slope_z() -> float:
	return -0.02


## Copies the fixture to COPY; `edit_manifest` changes the manifest, `ground` replaces the west
## tile's ground.bin (raw bytes; empty: keep it), `edit_meta` changes the west tile.json.
func _copy(edit_manifest: Callable, ground := PackedByteArray(), edit_meta := Callable()) -> String:
	var src := fixture_tile_dir("ground-region")
	for id in [WEST, EAST]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(COPY.path_join(id)))
		for f in DirAccess.get_files_at(src.path_join(id)):
			DirAccess.copy_absolute(src.path_join(id).path_join(f), ProjectSettings.globalize_path(COPY.path_join(id).path_join(f)))
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(src.path_join("manifest.json")))
	edit_manifest.call(manifest)
	if not ground.is_empty():
		var path := COPY.path_join(WEST).path_join("ground.bin.zst")
		var stored := ground.compress(FileAccess.COMPRESSION_ZSTD)
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_buffer(stored)
		f.close()
		var p: Dictionary = manifest.tiles[WEST].parts["ground.bin"]
		p.sha256 = FileAccess.get_sha256(path)
		p.size = stored.size()
		p.raw_size = ground.size()
	if edit_meta.is_valid():
		var path := COPY.path_join(WEST).path_join("tile.json.zst")
		var tp: Dictionary = manifest.tiles[WEST].parts["tile.json"]
		var meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_bytes(path).decompress(int(tp.raw_size),
			FileAccess.COMPRESSION_ZSTD).get_string_from_utf8())
		edit_meta.call(meta)
		var raw := JSON.stringify(meta).to_utf8_buffer()
		var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_buffer(stored)
		f.close()
		tp.sha256 = FileAccess.get_sha256(path)
		tp.size = stored.size()
		tp.raw_size = raw.size()
	var out := FileAccess.open(COPY.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()
	return ProjectSettings.globalize_path(COPY)


func test_broken_part_keeps_the_old_terrain_and_roads() -> void:
	expect_error("ground.bin: not a ground part")
	set_env("OMNIABUS_TILE", _copy(func(_m: Dictionary) -> void: pass, "XXXX garbage, no ground part".to_utf8_buffer()))
	_load()
	var west := _tile(WEST)
	assert_false(west.get_meta("ground_mesh", false), "the broken part is not used")
	assert_true(_meshes(west, "terrain_*_lod0").size() > 0, "the heightfield terrain is drawn")
	assert_eq(_meshes(west, "roads_ground*").size(), 0)
	assert_true(_meshes(west, "roads*").size() > 0, "meshes.glb's roads stay")


func test_newer_part_version_is_skipped() -> void:
	set_env("OMNIABUS_TILE", _copy(func(m: Dictionary) -> void: m.tiles[WEST].parts["ground.bin"].part_version = 2))
	_load()
	var west := _tile(WEST)
	assert_false(west.get_meta("ground_mesh", false), "a newer ground part is skipped")
	assert_true(_meshes(west, "roads*").size() > 0, "the tile loads with its old roads")


func test_debug_switch_turns_the_ground_off() -> void:
	set_env("OMNIABUS_DEBUG_NO_GROUND", "1")
	_load()
	assert_false(_tile(WEST).get_meta("ground_mesh", false))


func test_preview_part_is_left_to_meshes_glb() -> void:
	# importer --ground-preview: meshes.glb draws the reference mesh over a sunk heightfield.
	set_env("OMNIABUS_TILE", _copy(func(_m: Dictionary) -> void: pass, PackedByteArray(),
		func(meta: Dictionary) -> void: meta.ground.preview = true))
	_load()
	var west := _tile(WEST)
	assert_false(west.get_meta("ground_mesh", false), "a preview part is not meshed by the game")
	assert_true(_meshes(west, "roads*").size() > 0, "meshes.glb draws the tile")


## A ground part of one road face whose ring crosses itself (a bow tie with positive net area):
## it decodes, but its triangulation fails.
static func _bow_tie_part() -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.put_data("OBGD".to_ascii_buffer())
	b.put_u32(1)
	b.put_u32(4)
	b.put_u32(1)
	for p: Vector2i in [Vector2i(10000, 10000), Vector2i(12000, 12000), Vector2i(12000, 10000), Vector2i(10000, 13000)]:
		b.put_32(p.x)
		b.put_32(p.y)
	b.put_u8(1)  # road
	b.put_u8(0)
	b.put_u16(1)
	b.put_u32(4)
	for i in 4:
		b.put_u32(i)
	for i in 4:
		b.put_32(300000)
	return b.data_array


func test_failed_face_keeps_the_old_terrain_and_roads() -> void:
	set_env("OMNIABUS_TILE", _copy(func(_m: Dictionary) -> void: pass, _bow_tie_part(),
		func(meta: Dictionary) -> void:
			meta.ground.faces = 1
			meta.ground.vertices = 4))
	_load()
	var west := _tile(WEST)
	assert_false(west.get_meta("ground_mesh", false), "a part with a failed face is not used (it would leave a hole)")
	assert_eq(_meshes(west, "roads_ground*").size(), 0)
	assert_true(_meshes(west, "roads*").size() > 0, "meshes.glb's roads stay")
	assert_true(_meshes(west, "terrain_*_lod0").size() > 0, "the heightfield terrain is drawn")



func test_lod0_and_collision_stream_with_the_bus() -> void:
	_load()
	var west := _tile(WEST)
	var col: Node = west.get_node("TerrainCollision")
	assert_eq(_meshes(west, "terrain_*_lod0").size(), 4, "LOD 0 around the start")
	assert_eq(col.get_child_count(), 4, "collision around the start")
	var lod1: MeshInstance3D = _meshes(west, "terrain_*_lod1")[0]
	assert_eq(lod1.visibility_range_begin, TILE_WORLD.LOD_RANGES.lod1.x, "LOD 1 starts where LOD 0 ends")
	# The bus drives far away: LOD 0 and collision are freed, LOD 1 is drawn from 0 m.
	var bus: Node3D = _world.get_node(_world.bus_path)
	bus.position = Vector3(5000.0, 0.0, 0.0)
	_world._ground_update(true)
	await tree.process_frame
	assert_eq(_meshes(west, "terrain_*_lod0").size(), 0, "LOD 0 freed far from the bus")
	assert_eq(col.get_child_count(), 0, "collision freed far from the bus")
	assert_eq(lod1.visibility_range_begin, 0.0, "without LOD 0, LOD 1 is drawn from 0 m")
	assert_eq(_world.ground_stats().prepared, 0, "the tile's prepared ground is released")
	# Back: prepared again on the way, LOD 0 and collision rebuilt, the same as before.
	bus.position = Vector3.ZERO
	_world._ground_update()  # urgent: the bus stands on a chunk without collision
	assert_false(_world.ground_pending(), "nothing left to stream at the start")
	assert_eq(_meshes(west, "terrain_*_lod0").size(), 4, "LOD 0 back")
	assert_eq(col.get_child_count(), 4, "collision back")
	assert_eq(lod1.visibility_range_begin, TILE_WORLD.LOD_RANGES.lod1.x, "LOD 1 starts at the LOD 0 distance again")
	var road := _meshes(west, "roads_ground_*_lod0")[0] as MeshInstance3D
	assert_eq(road.material_override, _world._materials.roads, "streamed roads take the asphalt material")
	var road_y := _ground_y(-30.0, 1.5)
	assert_false(is_nan(road_y), "the rebuilt collision is hit")


func test_seamless_sides_follow_the_neighbours_with_ground() -> void:
	var has := func(id: String) -> bool: return id in ["14/10/19", "14/11/20"]
	# Sides: north (y - 1), east (x + 1), south (y + 1), west (x - 1).
	var all := [true, true, true, true]
	assert_eq(TILE_WORLD.seamless_sides("14/10/20", has, all), 0b0011, "north and east neighbours have ground")
	assert_eq(TILE_WORLD.seamless_sides("14/0/0", func(_id: String) -> bool: return false, all), 0)
	assert_eq(TILE_WORLD.seamless_sides("bad", has, all), 0)
	assert_eq(TILE_WORLD.seamless_sides("14/10/20", has), 0, "without shared_edges every side keeps its skirt")
	# tile.json ground.shared_edges: a side not decided with the tile beyond keeps its skirt.
	assert_eq(TILE_WORLD.seamless_sides("14/10/20", has, [false, true, true, true]), 0b0010, "shared_edges NW-NE false")
	assert_eq(TILE_WORLD.seamless_sides("14/10/20", has, [true, true]), 0, "a malformed shared_edges counts as not decided")


func test_ground_need() -> void:
	var pts := [[Vector2(0, 0), 100.0]]
	assert_true(TILE_WORLD.ground_need(Vector2(200, 0), 256.0, pts) < 0.0, "a chunk whose corner is within reach is needed")
	assert_true(TILE_WORLD.ground_need(Vector2(600, 0), 256.0, pts) > 0.0, "a far chunk is not")
	assert_eq(TILE_WORLD.ground_need(Vector2(0, 0), 256.0, []), INF, "nothing to follow: nothing needed")


func test_lod0_streams_on_a_worker_when_not_under_the_bus() -> void:
	_load()
	var west := _tile(WEST)
	var bus: Node3D = _world.get_node(_world.bus_path)
	bus.position = Vector3(5000.0, 0.0, 0.0)
	_world._ground_update(true)
	await tree.process_frame
	assert_eq(_meshes(west, "terrain_*_lod0").size(), 0, "LOD 0 freed")
	# 60 m beyond the chunks' west edge: wanted (collision reach), not under the bus (no sync meshing).
	var west_edge := INF
	for key: Vector2i in _world._ground[WEST].centres:
		west_edge = minf(west_edge, (_world._ground[WEST].centres[key] as Vector2).x - 128.0)
	bus.position = Vector3(west_edge - 60.0, 0.0, 0.0)
	_world._ground_update()
	assert_true(_world._ground_task >= 0, "a worker job meshes the chunks")
	assert_eq(_meshes(west, "terrain_*_lod0").size(), 0, "nothing meshed on the main thread yet")
	var frames := 0
	while _world.ground_pending() and frames < 600:
		_world._ground_update()
		while not _world._ground_col_jobs.is_empty():
			_world._ground_collision_job()
		await tree.process_frame
		frames += 1
	assert_false(_world.ground_pending(), "the worker finished (%d frames)" % frames)
	assert_true(_meshes(west, "terrain_*_lod0").size() > 0, "LOD 0 arrived from the worker")
	assert_true(west.get_node("TerrainCollision").get_child_count() > 0, "with its collision")
