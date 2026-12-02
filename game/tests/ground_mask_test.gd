# Renders the road mask (world/ground_mask.gd) for a few synthetic road/sidewalk planes and
# checks orientation, world offset, strips and linear coverage. Needs a renderer (display :0);
# on the headless display server it is skipped (the game builds no mask there either).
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
		print("GROUND MASK TEST FAILED (no texture)")
		quit(1)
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
	print("GROUND MASK TEST %s" % ("FAILED" if _failed else "PASSED"))
	quit(1 if _failed else 0)
