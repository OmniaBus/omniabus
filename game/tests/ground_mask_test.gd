# Renders the road mask (world/ground_mask.gd) for a few synthetic road/sidewalk planes and
# checks orientation, world offset, strips and linear coverage; then loads the fixture tile
# (tests/fixtures/tiles/mini) through tile_world.gd under an offset parent and checks the wiring.
# Needs a renderer (display :0); on the headless display server it is skipped (the game builds
# no mask there either).
# Run: godot --path game --script res://tests/ground_mask_test.gd
extends SceneTree

const ORIGIN := Vector3(1000.0, 0.0, -500.0)  # parent offset: the mask works in world space
var _rect := Rect2(ORIGIN.x - 20.0, ORIGIN.z - 100.0, 40.0, 1200.0)  # > 2 strips of 512 rows
var _mat := ShaderMaterial.new()
var _failed := false


func _initialize() -> void:
	if DisplayServer.get_name() == "headless":
		print("GROUND MASK TEST SKIPPED (headless)")
		quit(0)
		return
	_setup.call_deferred()  # the root is not inside the tree yet during _initialize
	# Watchdog: a read-back that never arrives fails clearly instead of hanging.
	create_timer(60.0).timeout.connect(func() -> void:
		print("GROUND MASK TEST FAILED (timeout)")
		quit(1))


func _setup() -> void:
	var parent := Node3D.new()
	parent.position = ORIGIN
	root.add_child(parent)
	# Carriageway x -1.5..2.5 (edges cut pixel columns in half), z -50..50.
	_plane(parent, "roads_0", Vector3(0.5, 0.0, 0.0), Vector2(4.0, 100.0))
	# Sidewalk x 8..10 near the far end (third strip), z 900..1000.
	_plane(parent, "sidewalks_0", Vector3(9.0, 0.0, 950.0), Vector2(2.0, 100.0))
	# Not part of the mask (terrain).
	_plane(parent, "terrain_0_0_lod0", Vector3(0.0, -1.0, 0.0), Vector2(40.0, 40.0))
	var mask: Node = preload("res://world/ground_mask.gd").new(parent, _rect, [_mat])
	mask.finished.connect(_check)
	root.add_child(mask)


func _plane(parent: Node3D, n: String, at: Vector3, extent: Vector2) -> void:
	var mi := MeshInstance3D.new()
	mi.name = n
	var mesh := PlaneMesh.new()
	mesh.size = extent
	mi.mesh = mesh
	mi.position = at
	parent.add_child(mi)


## Mask value at a world position (x, z), sampled at the pixel centre.
func _at(img: Image, x: float, z: float) -> Color:
	return img.get_pixel(int(x - _rect.position.x), int(z - _rect.position.y))


func _expect(what: String, value: float, lo: float, hi: float) -> void:
	var ok := value >= lo and value <= hi
	print("  [%s] %s = %.3f (%.2f..%.2f)" % ["ok" if ok else "FAIL", what, value, lo, hi])
	_failed = _failed or not ok


func _check(tex: ImageTexture) -> void:
	if tex == null:
		print("  [FAIL] no texture")
		_finish(true)
		return
	var img := tex.get_image()
	_expect("width px", img.get_width(), 40, 40)
	_expect("height px", img.get_height(), 1200, 1200)
	var ox := ORIGIN.x
	var oz := ORIGIN.z
	_expect("road centre r", _at(img, ox + 0.5, oz).r, 0.95, 1.0)
	_expect("road centre g", _at(img, ox + 0.5, oz).g, 0.0, 0.05)
	_expect("half-covered edge pixel r (linear)", _at(img, ox + 2.5, oz).r, 0.35, 0.65)
	_expect("beside road r", _at(img, ox + 5.5, oz).r, 0.0, 0.05)
	_expect("beyond road end r", _at(img, ox + 0.5, oz + 60.5).r, 0.0, 0.05)
	_expect("sidewalk (third strip) g", _at(img, ox + 9.0, oz + 950.0).g, 0.95, 1.0)
	_expect("sidewalk r", _at(img, ox + 9.0, oz + 950.0).r, 0.0, 0.05)
	_expect("north of sidewalk g", _at(img, ox + 9.0, oz + 890.5).g, 0.0, 0.05)
	_expect("material texel", _mat.get_shader_parameter("road_mask_texel"), 1.0, 1.0)
	var r: Vector4 = _mat.get_shader_parameter("road_mask_rect")
	_expect("material rect x", r.x, _rect.position.x, _rect.position.x)
	_expect("material rect z", r.y, _rect.position.y, _rect.position.y)
	_load_tile()


## The game's own wiring: tile bounds + parent offset -> mask rect on the grass and asphalt
## materials. Fixture: a 6 m wide road along z (x -3..3, z -60..60) on a 128 m tile.
const MARGIN := 30.0  # tile_world.gd GROUND_MASK_MARGIN


func _load_tile() -> void:
	var tw: Node3D = load("res://world/tile_world.gd").new()  # load: autoloads exist at run time
	tw.position = ORIGIN
	OS.set_environment("OMNIABUS_TILE", ProjectSettings.globalize_path("res://").path_join("../tests/fixtures/tiles/mini"))
	root.add_child(tw)  # _ready loads the tile; the GroundMask follows once the bus is placed
	await process_frame
	var mask := tw.get_node_or_null("GroundMask")
	if mask == null:
		print("  [FAIL] tile_world added no GroundMask")
		_finish(true)
		return
	mask.finished.connect(_check_tile.bind(tw))


func _check_tile(tex: ImageTexture, tw: Node3D) -> void:
	if tex == null:
		print("  [FAIL] tile mask: no texture")
		_finish(true)
		return
	var img := tex.get_image()
	var mats: Array = []
	for n in ["terrain_0_0_lod0", "roads_0_0"]:
		var mi := tw.find_child(n, true, false) as MeshInstance3D
		mats.append(mi.material_override as ShaderMaterial)
	for m: ShaderMaterial in mats:
		var r: Vector4 = m.get_shader_parameter("road_mask_rect")
		# The tile plus the margin in which the mask also shows neighbouring tiles' roads.
		_expect("tile rect x", r.x, ORIGIN.x - 64.0 - MARGIN, ORIGIN.x - 64.0 - MARGIN)
		_expect("tile rect z", r.y, ORIGIN.z - 64.0 - MARGIN, ORIGIN.z - 64.0 - MARGIN)
		_expect("tile rect 1/size", r.z * (128.0 + 2.0 * MARGIN), 0.9999, 1.0001)
		_expect("tile mask set", 1.0 if m.get_shader_parameter("road_mask") == tex else 0.0, 1.0, 1.0)
	# Pixel (x, z) in tile coordinates (rect corner at -64 - MARGIN, 1 m/px).
	var o := 64 + int(MARGIN)
	_expect("tile road r", img.get_pixel(o, o + 30).r, 0.95, 1.0)
	_expect("tile beside road r", img.get_pixel(o + 10, o + 30).r, 0.0, 0.05)
	_finish(_failed)


func _finish(failed: bool) -> void:
	print("GROUND MASK TEST %s" % ("FAILED" if failed else "PASSED"))
	quit(1 if failed else 0)
