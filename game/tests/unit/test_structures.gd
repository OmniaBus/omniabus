extends "res://tests/framework/test_case.gd"
## Bridges and tunnels (world/structures.gd, C++ StructureBuilder) on the synthetic fixture region
## tests/fixtures/tiles/structures-region: a road bridge over a valley, cut at the shared tile
## edge, and an arched road tunnel with portals and terrain holes (make_structures_region.py).

const TILE_WORLD := preload("res://world/tile_world.gd")
const WEST := "17/70737/45382"
const EAST := "17/70738/45382"
const COPY := "user://test_structures_region"
const BRIDGE := [-30.0, 10.0]  # m east of the shared edge (fixture)
const TUNNEL := [55.0, 95.0]
const VALLEY := -10.0

var _world: Node3D
var _seam_x := 0.0
var _road_y := 0.0
var _road_z := 0.0


func before_each() -> void:
	game().start_place = {}
	set_env("OMNIABUS_TILE", fixture_tile_dir("structures-region"))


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


## Loads the fixture region; the road runs east along the centre parallel of the west tile at
## 300 m ellipsoidal height (scene y ~ _road_y, z ~ _road_z).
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
	var corners: Array = _world.region.meta(WEST).corners
	_seam_x = (float(corners[1][0]) + float(corners[2][0])) * 0.5
	var p: Array = _world.tile.routes[0].points[0]
	_road_y = p[1]
	_road_z = p[2]
	return _world


## Scene position `de` m east of the shared edge, `dn` m north of the road, `up` m above it.
func _at(de: float, dn := 0.0, up := 0.0) -> Vector3:
	return Vector3(_seam_x + de, _road_y + up, _road_z - dn)


func _ray(from: Vector3, to: Vector3) -> Dictionary:
	var q := PhysicsRayQueryParameters3D.create(from, to)
	return _world.get_world_3d().direct_space_state.intersect_ray(q)


func _hit_y(from: Vector3, to: Vector3) -> float:
	var hit := _ray(from, to)
	return hit.position.y if hit.has("position") else NAN


func test_structures_load_with_their_counts() -> void:
	_load()
	var st: StructureLayer = _world.structures
	assert_eq(st.stats.decks, 2, "one deck piece per tile (cut at the shared edge)")
	assert_eq(st.stats.tunnels, 1)
	assert_eq(st.stats.holes, 2, "a terrain hole at each portal")
	assert_true(st.stats.triangles > 300, "meshed (%d triangles)" % st.stats.triangles)
	var east := _world.get_node("Tile_" + EAST.replace("/", "_"))
	var names := {}
	for mi: Node in east.get_node("Structures").get_children():
		names[String(mi.name).get_slice("_", 0) + "_" + String(mi.name).get_slice("_", 1)] = true
	for n in ["structures_concrete", "structdetail_steel", "structures_lining", "structdetail_lamp"]:
		assert_true(names.has(n), "mesh %s in the east tile (%s)" % [n, names.keys()])


func test_bridge_deck_carries_the_bus_over_the_valley() -> void:
	_load()
	await tree.physics_frame
	var deck := _hit_y(_at(VALLEY, 0.0, 5.0), _at(VALLEY, 0.0, -30.0))
	assert_near(deck, _road_y, 0.08, "ray down over the valley stops on the road/deck, not 12 m below")
	var beside := _hit_y(_at(VALLEY, 4.0, 5.0), _at(VALLEY, 4.0, -30.0))
	assert_near(beside, _road_y - 0.05, 0.08, "deck top beside the road (sidewalk area)")
	var off := _hit_y(_at(VALLEY, 12.0, 5.0), _at(VALLEY, 12.0, -30.0))
	assert_true(off < _road_y - 8.0, "beside the bridge the valley floor is far below (%.1f)" % (off - _road_y))


func test_deck_is_continuous_across_the_tile_edge() -> void:
	_load()
	await tree.physics_frame
	for dn in [-4.0, 4.0]:
		var w := _hit_y(_at(-0.3, dn, 5.0), _at(-0.3, dn, -30.0))
		var e := _hit_y(_at(0.3, dn, 5.0), _at(0.3, dn, -30.0))
		assert_near(e, w, 0.01, "no step in the deck at the seam (dn %s)" % dn)


func test_parapets_and_piers_are_solid() -> void:
	_load()
	await tree.physics_frame
	var north := _ray(_at(-15.0, 0.0, 0.8), _at(-15.0, 8.0, 0.8))
	assert_true(north.has("position"), "railing on the left (north)")
	if north.has("position"):
		assert_near(_road_z - north.position.z, 4.8, 0.1, "railing 4.8 m from the centre line")
	assert_true(_ray(_at(-15.0, 0.0, 0.8), _at(-15.0, -8.0, 0.8)).has("position"), "parapet on the right (south)")
	assert_false(_ray(_at(-15.0, 0.0, 1.4), _at(-15.0, -8.0, 1.4)).has("position"),
		"the 0.9 m parapet is lower than 1.4 m")
	var pier := _ray(_at(-16.0, 0.0, -6.0), _at(-4.0, 0.0, -6.0))
	assert_true(pier.has("position"), "the pier below the deck stops a horizontal ray")


func test_tunnel_has_floor_and_ceiling_below_the_hill() -> void:
	_load()
	await tree.physics_frame
	var floor_y := _hit_y(_at(75.0, 0.0, 3.0), _at(75.0, 0.0, -10.0))
	assert_near(floor_y, _road_y, 0.08, "road/floor in the tunnel")
	var ceiling := _hit_y(_at(75.0, 0.0, 1.0), _at(75.0, 0.0, 40.0))
	assert_near(ceiling, _road_y + 5.95, 0.1, "crown 6 m above the road, not the hill 25 m up")
	var wall := _ray(_at(75.0, 0.0, 2.0), _at(75.0, 10.0, 2.0))
	assert_true(wall.has("position"), "tunnel wall")
	if wall.has("position"):
		assert_near(_road_z - wall.position.z, 4.5, 0.15, "wall 4.5 m from the axis")


func test_portals_open_into_the_hill() -> void:
	_load()
	await tree.physics_frame
	for portal: Array in [[TUNNEL[0], 1.0], [TUNNEL[1], -1.0]]:
		var outside: float = portal[0] - portal[1] * 12.0
		var inside: float = portal[0] + portal[1] * 6.0
		assert_false(_ray(_at(outside, 0.0, 2.5), _at(inside, 0.0, 2.5)).has("position"),
			"the way into the portal at %s is free (terrain cut out)" % portal[0])
		assert_true(_ray(_at(outside, 7.0, 2.5), _at(inside, 7.0, 2.5)).has("position"),
			"the facade beside the opening at %s is solid" % portal[0])
	for de in [TUNNEL[0] - 2.0, TUNNEL[0] - 0.3, TUNNEL[1] + 0.3, TUNNEL[1] + 2.0]:
		assert_near(_hit_y(_at(de, 0.0, 3.0), _at(de, 0.0, -10.0)), _road_y, 0.08,
			"the road carries the bus over the terrain hole at %s" % de)
	var hill := _hit_y(_at(75.0, 0.0, 60.0), _at(75.0, 0.0, 7.0))
	assert_true(hill > _road_y + 20.0, "the hill above the tunnel keeps its terrain (%.1f)" % (hill - _road_y))


func test_cover_below_the_deck_and_in_the_tunnel() -> void:
	_load()
	var st: StructureLayer = _world.structures
	var under := st.cover_at(_at(VALLEY, 0.0, -5.0))
	assert_true(under.under and not under.tunnel, "below the bridge: covered, no tunnel")
	assert_false(st.cover_at(_at(VALLEY, 0.0, 0.5)).under, "on the deck: open sky")
	var inside := st.cover_at(_at(75.0, 0.0, 1.0))
	assert_true(inside.under and inside.tunnel and inside.light > 0.5, "in the tunnel: covered, lit")
	assert_false(st.cover_at(_at(75.0, 0.0, 26.0)).under, "on the hill above: open sky")
	assert_false(st.cover_at(_at(150.0, 0.0, 1.0)).under, "on the open road: open sky")


func test_lining_takes_the_plain_shader_while_the_camera_is_in_a_tunnel() -> void:
	_load()
	var st: StructureLayer = _world.structures
	var cam := Camera3D.new()
	_world.add_child(cam)
	cam.make_current()
	var lining: ShaderMaterial = st._materials[StructureLayer.MATERIAL_NAMES.find("lining")]
	for place: Array in [["on the open road", _at(20.0, 0.0, 1.0), false], ["in the tunnel", _at(75.0, 0.0, 1.0), true],
			["on the hill above it", _at(75.0, 0.0, 26.0), false], ["below its floor", _at(75.0, 0.0, -8.0), false]]:
		cam.global_position = place[1]
		st._update_cover(Vector2(cam.global_position.x, cam.global_position.z))
		st._process(0.0)
		assert_eq(st.in_tunnel(cam.global_position), place[2], place[0])
		assert_eq(lining.shader, StructureLayer.OUTSIDE_SHADER if place[2] else StructureLayer.INSIDE_SHADER, place[0])
		var linings := tree.get_nodes_in_group(StructureLayer.LINING_GROUP)
		assert_true(linings.size() > 0, "the tunnel has a lining")
		for mi: MeshInstance3D in linings:
			assert_eq(mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_DOUBLE_SIDED, place[2],
				"the lining stops the sun only for a camera in the tunnel: " + place[0])
	# A bridge deck 14 m above the road, over the tunnel: below it the camera is still in the tunnel.
	var at := _at(75.0, 0.0, 1.0)
	st._cover.append_array([at.x - 4.0, at.z - 4.0, at.x + 4.0, at.z - 4.0, at.x + 4.0, at.z + 4.0, at.x - 4.0, at.z + 4.0,
		_road_y + 14.0, 0.0, 0.0, 0.0])
	st._update_cover(Vector2(at.x, at.z))
	assert_true(st.in_tunnel(at), "in the tunnel, below a bridge over it")


func test_in_tunnel_at_the_tube_wall() -> void:
	# A tube to x 0.4 and z 10.4, ceiling 5 m above its floor at y 0: the cells x 0..1 and z 10..11 are
	# uncovered (their centres lie outside), but the tube reaches into them, as at slanted walls and kinks.
	_load()
	var st: StructureLayer = _world.structures
	st._cover = PackedFloat32Array([-10.0, -10.0, 0.4, -10.0, 0.4, 10.4, -10.0, 10.4, 5.0, 1.0, 0.7, 5.0])
	st._update_cover(Vector2.ZERO)
	assert_true(st.in_tunnel(Vector3(-5.0, 2.0, 0.2)), "in the middle")
	assert_true(st.in_tunnel(Vector3(0.2, 2.0, 0.2)), "at the wall, own cell uncovered")
	assert_false(st.in_tunnel(Vector3(0.8, 2.0, 0.2)), "beyond the wall, next to the open")
	assert_false(st.in_tunnel(Vector3(0.2, 7.0, 0.2)), "above the roof")
	assert_true(st.in_tunnel(Vector3(-5.0, 2.0, 10.2)), "at the end, only the next cell in z covered")
	assert_false(st.in_tunnel(Vector3(-5.0, 2.0, 10.8)), "beyond the end")
	assert_true(st.in_tunnel(Vector3(0.2, 2.0, 10.2)), "in the corner, only the diagonal cell covered")


func test_cover_raster() -> void:
	# A deck quad 10 x 10 m at underside y 5 and a 6 m high tunnel quad beside it.
	var quads := PackedFloat32Array([0, 0, 10, 0, 10, 10, 0, 10, 5.0, 0.0, 0.0, 0.0,
		20, 0, 30, 0, 30, 10, 20, 10, 8.0, 1.0, 0.7, 6.0])
	var cells := StructureBuilder.rasterize_cover(quads, 0.0, 0.0, 1.0, 32, -1e4)
	assert_eq(cells.size(), 32 * 32 * 4)
	assert_near(cells[(5 * 32 + 5) * 4], 5.0, 1e-6, "deck underside")
	assert_near(cells[(5 * 32 + 25) * 4 + 1], 1.0, 1e-6, "tunnel flag")
	assert_near(cells[(5 * 32 + 25) * 4 + 2], 0.7, 1e-6, "tunnel light")
	assert_near(cells[(5 * 32 + 25) * 4 + 3], 6.0, 1e-6, "tunnel height")
	assert_near(cells[(20 * 32 + 5) * 4], -1e4, 1e-3, "outside: no cover")


## Copies the fixture to COPY; `edit_manifest` changes the manifest, `edit_meta` the east tile.json.
func _copy(edit_manifest: Callable, edit_meta := Callable()) -> String:
	var src := fixture_tile_dir("structures-region")
	for id in [WEST, EAST]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(COPY.path_join(id)))
		for f in DirAccess.get_files_at(src.path_join(id)):
			DirAccess.copy_absolute(src.path_join(id).path_join(f), ProjectSettings.globalize_path(COPY.path_join(id).path_join(f)))
	var manifest: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(src.path_join("manifest.json")))
	edit_manifest.call(manifest)
	if edit_meta.is_valid():
		var path := COPY.path_join(EAST).path_join("tile.json.zst")
		var p: Dictionary = manifest.tiles[EAST].parts["tile.json"]
		var meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_bytes(path).decompress(int(p.raw_size),
			FileAccess.COMPRESSION_ZSTD).get_string_from_utf8())
		edit_meta.call(meta)
		var raw := JSON.stringify(meta).to_utf8_buffer()
		var stored := raw.compress(FileAccess.COMPRESSION_ZSTD)
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_buffer(stored)
		f.close()
		p.sha256 = FileAccess.get_sha256(path)
		p.size = stored.size()
		p.raw_size = raw.size()
	var out := FileAccess.open(COPY.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest))
	out.close()
	return COPY


func test_newer_part_version_is_skipped() -> void:
	var dir := _copy(func(m: Dictionary) -> void: m.tiles[EAST].parts["structures.bin"].part_version = 2)
	set_env("OMNIABUS_TILE", ProjectSettings.globalize_path(dir))
	var world: Node3D = TILE_WORLD.new()
	add_to_tree(world)
	assert_true(world.region != null and not world.tile.is_empty(), "the region still loads")
	var east := world.get_node("Tile_" + EAST.replace("/", "_"))
	var west := world.get_node("Tile_" + WEST.replace("/", "_"))
	assert_false(east.has_node("Structures"), "the east tile's newer structures part is not built")
	assert_true(east.find_children("terrain_*", "MeshInstance3D", true, false).size() > 0, "its other parts load")
	assert_true(west.has_node("Structures"), "the west tile keeps its structures")


func test_count_mismatch_is_refused() -> void:
	expect_error("structures.bin has")
	var dir := _copy(func(_m: Dictionary) -> void: pass, func(meta: Dictionary) -> void: meta.structures.decks = 2)
	var world: Node3D = TILE_WORLD.new()
	add_to_tree(world)
	assert_eq(world.load_region(dir), ERR_FILE_CORRUPT, "tile.json counts must match the part")


func test_part_without_header_is_refused() -> void:
	expect_error("structures encoding")
	var dir := _copy(func(_m: Dictionary) -> void: pass, func(meta: Dictionary) -> void: meta.erase("structures"))
	var world: Node3D = TILE_WORLD.new()
	add_to_tree(world)
	assert_eq(world.load_region(dir), ERR_FILE_UNRECOGNIZED, "a structures part needs its tile.json header")


func test_region_without_structures_still_loads() -> void:
	set_env("OMNIABUS_TILE", fixture_tile_dir("mini-region"))
	var root := Node3D.new()
	var world: Node3D = TILE_WORLD.new()
	root.add_child(world)
	add_to_tree(root)
	assert_eq(world.structures.stats.decks, 0, "no structures part: nothing built, no error")


func test_cover_map_is_cleared_when_the_layer_leaves() -> void:
	var layer := StructureLayer.new()
	add_to_tree(layer)
	layer.add_tile(Node3D.new(), StructureBuilder.new(), Transform3D.IDENTITY)  # no quads yet
	layer._cover = PackedFloat32Array([0, 0, 10, 0, 10, 10, 0, 10, 5.0, 0.0, 0.0, 0.0])
	layer._update_cover(Vector2.ZERO)
	assert_true(StructureLayer.published_rect.w > 0.0, "the cover map is published while the layer lives")
	layer.get_parent().remove_child(layer)
	layer.free()
	assert_eq(StructureLayer.published_rect.w, 0.0, "leaving the region switches the cover map off")
