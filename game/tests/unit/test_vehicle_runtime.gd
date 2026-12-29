extends "res://tests/framework/test_case.gd"
## External vehicle packages at runtime: discovery (VehicleCatalog), the headless package check
## (PackageCheck, --check-package), the package's own glTF model (PackageModel) and the runtime
## APIs of format 0.2 (kneeling, route inputs, script displays, sounds, lamp nodes, DriverEye).

const DEFAULT_DIR := "res://vehicles/default"
const LINZ_MODEL := "res://assets/vehicles/bus-linz-ag/model.glb"
const BUS_SCENE := preload("res://bus/bus.tscn")
const ID := "test.runtime-bus"
const USER_VEHICLES := "user://vehicles"
const PKG := USER_VEHICLES + "/" + ID

const SCRIPT := """
function on_event(name, value)
	if name == "switch.kneel" and value then
		vehicle.set("kneel", not vehicle.get("kneel"))
	elseif name == "switch.doors" and value then
		vehicle.set("sound.door_buzzer", not vehicle.get("sound.door_buzzer"))
	elseif name == "switch.stop_request" and value then
		vehicle.set("lamp.hazard", (vehicle.get("lamp.hazard") or 0) > 0 and 0 or 1)
	elseif name == "passenger.stop_request" then
		vehicle.set("lamp.stop_request", 1)
		vehicle.set("sound.stop_chime", true)
	elseif name == "route.changed" then
		local line = vehicle.get("route.line") or ""
		vehicle.set("display.front", line .. "  " .. (vehicle.get("route.destination") or ""))
		vehicle.set("display.rear", line)
	end
end

function on_tick(dt)
	vehicle.set("lamp.kneel", (vehicle.get("kneel.position") or 0) > 0.99 and 1 or 0)
end
"""

const EXTRA_DEFINITION := """
[[lights]]
name = "kneel"
kind = "telltale"

[[lights]]
name = "hazard"
kind = "hazard"
nodes = ["Indicator_FL", "Indicator_FR"]

[[displays]]
name = "rear"
kind = "rear"
node = "Display_Rear"
text = ""

[[sounds]]
name = "door_buzzer"
kind = "buzzer"

[[sounds]]
name = "stop_chime"
kind = "chime"
node = "Cab"

[[switches]]
name = "kneel"
kind = "push"
key = "K"
"""


func after_each() -> void:
	_remove_tree(USER_VEHICLES)


func _remove_tree(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for d in DirAccess.get_directories_at(dir):
		_remove_tree(dir.path_join(d))
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)


func _write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)


func _write_bytes(path: String, data: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(data)


## A package with the Linz model, kneeling, sounds and script displays in `dir`. `edit` may
## change vehicle.toml, `manifest_edit` package.toml.
func _make_package(dir := PKG, edit := Callable(), manifest_edit := Callable(), script := SCRIPT) -> String:
	var manifest := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("package.toml"))
	manifest = manifest.replace('id = "omniabus.default-bus"', 'id = "%s"' % ID)
	manifest = manifest.replace('name = "OmniaBus default bus"', 'name = "Runtime test bus"')
	manifest = manifest.replace('# model = "model.glb"', 'model = "model.glb"')
	if manifest_edit.is_valid():
		manifest = manifest_edit.call(manifest)
	var vehicle := FileAccess.get_file_as_string(DEFAULT_DIR.path_join("vehicle.toml"))
	vehicle = vehicle.replace("damping_ratio = 0.3",
			"damping_ratio = 0.3\n[suspension.kneeling]\nside = \"right\"\nlowering = 0.07\nlower_time = 1.0\nraise_time = 1.5")
	vehicle = vehicle.replace('name = "front"\nkind = "destination"\ntext = ""',
			'name = "front"\nkind = "destination"\nnode = "Display_Front"\ntext = ""')
	vehicle = vehicle.replace("# Lua scripts, each in its own sandbox", EXTRA_DEFINITION + "\n# Lua scripts, each in its own sandbox")
	vehicle = vehicle.replace('files = ["scripts/doors.lua"]', 'files = ["scripts/runtime.lua"]')
	# The default bus has a stop_chime of its own; this one sits at a model node.
	vehicle = vehicle.replace('[[sounds]]\nname = "stop_chime"\nkind = "chime"\n\n# Switches', "# Switches")
	if edit.is_valid():
		vehicle = edit.call(vehicle)
	_write(dir.path_join("package.toml"), manifest)
	_write(dir.path_join("vehicle.toml"), vehicle)
	_write(dir.path_join("scripts/runtime.lua"), script)
	var model := FileAccess.get_file_as_bytes(LINZ_MODEL)
	assert_true(model.size() > 1000, "the Linz model (LFS) is checked out")
	var f := FileAccess.open(dir.path_join("model.glb"), FileAccess.WRITE)
	f.store_buffer(model)
	f.close()
	return dir


func test_game_version_is_semver_and_matches_the_default_package() -> void:
	var v := BusPackage.get_game_version()
	assert_eq(v, ProjectSettings.get_setting("application/config/version"))
	assert_true(BusPackage.version_matches("=" + v, v), "game version %s is a SemVer version" % v)
	assert_true(BusPackage.version_matches(">=0.1", v), "the built-in package's requirement holds")
	assert_false(BusPackage.version_matches(">=0.1", "0.2.0-beta.1"), "pre-releases need an explicit requirement")


func test_package_for_a_newer_game_is_refused() -> void:
	_make_package(PKG, Callable(), func(m: String) -> String: return m.replace('game_version = ">=0.1"', 'game_version = ">=9.0"'))
	var pkg := BusPackage.new()
	assert_eq(pkg.load(PKG), ERR_UNAVAILABLE)
	assert_true("\n".join(pkg.get_errors()).contains("needs game version >=9.0, this game is %s" % BusPackage.get_game_version()),
			"\n".join(pkg.get_errors()))


func test_catalog_lists_builtin_and_installed_packages() -> void:
	set_env("OMNIABUS_BUS", "")
	_make_package()
	var list := VehicleCatalog.packages()
	var ids := list.map(func(p: Dictionary) -> String: return p.id)
	assert_true(ids.has(VehicleCatalog.DEFAULT_ID), "built-in default bus: %s" % [ids])
	var i := ids.find(ID)
	assert_true(i >= 0, "installed package under user://vehicles/<id>")
	assert_true(list[i].installed and list[i].dir == PKG, "installed, with its directory")
	assert_eq(VehicleCatalog.resolve(ID, list), PKG, "chosen by id")
	var automatic := VehicleCatalog.resolve("", list)
	assert_eq(VehicleCatalog.resolve("someone.gone", list), VehicleCatalog.BUILTIN_ROOT.path_join("default"),
			"a bus that is not installed falls back to the default bus (ADR 0019 §7)")
	assert_true(automatic != PKG, "installed packages are never picked automatically")
	set_env("OMNIABUS_BUS", "/somewhere/else")
	assert_eq(VehicleCatalog.resolve(ID, list), "/somewhere/else", "OMNIABUS_BUS wins")


func test_missing_bus_falls_back_to_the_default_even_with_the_linz_bus_installed() -> void:
	set_env("OMNIABUS_BUS", "")
	var list: Array[Dictionary] = [
		{"id": "omniabus.bus-linz-ag", "dir": "user://vehicles/omniabus.bus-linz-ag"},
		{"id": VehicleCatalog.DEFAULT_ID, "dir": "res://vehicles/default"}]
	assert_eq(VehicleCatalog.resolve("", list), "user://vehicles/omniabus.bus-linz-ag", "automatic: preferred bus")
	assert_eq(VehicleCatalog.resolve("someone.gone", list), "res://vehicles/default",
			"a chosen bus that is gone: the default bus, not the preferred one (ADR 0019 §7)")


func test_catalog_skips_a_directory_not_named_like_the_id() -> void:
	set_env("OMNIABUS_BUS", "")
	_make_package(USER_VEHICLES + "/wrong-name")
	var ids := VehicleCatalog.packages().map(func(p: Dictionary) -> String: return p.id)
	assert_false(ids.has(ID), "user://vehicles/<dir> must be the package id")


func test_check_package_accepts_a_valid_package() -> void:
	var r := PackageCheck.run(ProjectSettings.globalize_path(_make_package()))
	assert_eq(r.code, PackageCheck.EXIT_OK, "\n".join(r.errors))
	assert_eq(r.id, ID)
	assert_eq(r.version, "0.2.0")
	assert_eq(PackageCheck.run(DEFAULT_DIR).code, PackageCheck.EXIT_OK, "the built-in package")


func test_check_package_reports_problems() -> void:
	_make_package(PKG, func(t: String) -> String: return t.replace('node = "Display_Rear"', 'node = "Display_Back"'))
	var r := PackageCheck.run(PKG)
	assert_eq(r.code, PackageCheck.EXIT_INVALID)
	assert_true("\n".join(r.errors).contains('displays[1].node: no node "Display_Back" in the model'), "\n".join(r.errors))

	_make_package(PKG, Callable(), Callable(), "function on_event(name, value)\n\tif name == 'switch.kneel' then error('boom') end\nend\n")
	r = PackageCheck.run(PKG)
	assert_eq(r.code, PackageCheck.EXIT_INVALID, "a script failing on a switch press")
	assert_true("\n".join(r.errors).contains("boom"), "\n".join(r.errors))

	_make_package(PKG, func(t: String) -> String: return t.replace("[[sounds]]", "[[soundz]]"))
	r = PackageCheck.run(PKG)
	assert_eq(r.code, PackageCheck.EXIT_INVALID, "definition errors")

	# One of two scripts unreadable (over 256 KiB): the game would skip it, the check must fail.
	_make_package(PKG, func(t: String) -> String: return t.replace('files = ["scripts/runtime.lua"]',
			'files = ["scripts/runtime.lua", "scripts/big.lua"]'))
	_write(PKG.path_join("scripts/big.lua"), "-- " + "x".repeat(300 * 1024))
	r = PackageCheck.run(PKG)
	assert_eq(r.code, PackageCheck.EXIT_INVALID, "an unreadable script fails the check")
	assert_true("\n".join(r.errors).contains("scripts/big.lua: cannot be read"), "\n".join(r.errors))

	# Displays and lamps need meshes.
	_make_package(PKG, func(t: String) -> String: return t.replace('node = "Display_Rear"', 'node = "Interior"'))
	r = PackageCheck.run(PKG)
	assert_true("\n".join(r.errors).contains('node "Interior" must be a mesh'), "\n".join(r.errors))

	assert_eq(PackageCheck.run("user://no/such/package").code, PackageCheck.EXIT_USAGE, "missing directory")
	assert_eq(PackageCheck.run("").code, PackageCheck.EXIT_USAGE, "no directory")


func test_check_package_command_line() -> void:
	assert_eq(PackageCheck.requested_dir(PackedStringArray(["--headless"])), "", "not a check run")
	assert_eq(PackageCheck.requested_dir(PackedStringArray(["--check-package", "/p"])), "/p")
	assert_eq(PackageCheck.requested_dir(PackedStringArray(["--check-package"])), null, "flag without directory")
	assert_eq(PackageCheck.requested_dir(PackedStringArray(["--check-package", "--verbose"])), null)
	set_env("PWD", "/work")
	assert_eq(PackageCheck.absolute_dir("pkg/x"), "/work/pkg/x", "relative to the shell's directory")
	assert_eq(PackageCheck.absolute_dir("/abs"), "/abs")


func test_model_uris_must_stay_inside_the_package() -> void:
	_make_package()
	var bad := {
		'{"images":[{"uri":"../../secret.png"}]}': "must be a file inside the package",
		'{"buffers":[{"uri":"%2e%2e/x.bin","byteLength":4}]}': "inside the package",
		'{"images":[{"uri":"/etc/passwd"}]}': "inside the package",
		'{"images":[{"uri":"textures/missing.png"}]}': "missing.png",
		'{"images":[{"uri":"textures/evil.tres"}]}': "only png",
		'{"buffers":[{"uri":"textures/ok.png","byteLength":1}]}': "only bin",
	}
	for json in bad:
		var r := PackageModel.inline_glb(_glb(json), PKG, "")
		assert_true(r.get("error", "").contains(bad[json]), "%s -> %s" % [json, r])
	assert_true(PackageModel.inline_glb("not a model".to_utf8_buffer(), PKG, "").error.contains("not a binary glTF"))


func test_model_files_are_inlined_as_data_uris() -> void:
	_make_package()
	var png := Image.create(2, 2, false, Image.FORMAT_RGBA8).save_png_to_buffer()
	_write_bytes(PKG.path_join("textures/a+b.png"), png)
	_write(PKG.path_join("textures/a b.png"), "other")
	var inline_uri := "data:image/png;base64," + Marshalls.raw_to_base64(png)
	var r := PackageModel.inline_glb(_glb(JSON.stringify({ "images": [{ "uri": "textures/a+b.png" }, { "uri": inline_uri }],
			"x": 0.1234567890123 }, "", false, true)), PKG, "")
	assert_false(r.has("error"), str(r))
	var bytes: PackedByteArray = r.data
	assert_eq(bytes.decode_u32(8), bytes.size(), "glb length")
	assert_eq(bytes.decode_u32(12) % 4, 0, "JSON chunk aligned")
	var json: Dictionary = JSON.parse_string(bytes.slice(20, 20 + bytes.decode_u32(12)).get_string_from_utf8())
	assert_eq(json.images[0].uri, "data:image/png;base64," + Marshalls.raw_to_base64(png),
			"'+' kept like Godot's own file decoding; no path left for the ResourceLoader")
	assert_eq(json.images[1].uri, inline_uri, "data: URIs stay")
	assert_eq(json.x, 0.1234567890123, "full float precision")


## A minimal .glb with the given JSON chunk (and BIN chunk).
func _glb(json: String, bin := PackedByteArray()) -> PackedByteArray:
	var j := json.to_utf8_buffer()
	while j.size() % 4 != 0:
		j.append(0x20)
	var out := PackedByteArray()
	out.resize(20)
	out.encode_u32(0, PackageModel.GLB_MAGIC)
	out.encode_u32(4, 2)
	out.encode_u32(8, 20 + j.size())
	out.encode_u32(12, j.size())
	out.encode_u32(16, PackageModel.CHUNK_JSON)
	out.append_array(j)
	if not bin.is_empty():
		var header := PackedByteArray()
		header.resize(8)
		header.encode_u32(0, bin.size())
		header.encode_u32(4, PackageModel.CHUNK_BIN)
		out.append_array(header)
		out.append_array(bin)
		out.encode_u32(8, out.size())
	return out


func _bus_in_tree(dir: String) -> BusVehicle:
	set_env("OMNIABUS_BUS", dir)
	var root := Node3D.new()
	var ground := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = WorldBoundaryShape3D.new()
	ground.add_child(shape)
	root.add_child(ground)
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	root.add_child(bus)
	add_to_tree(root)
	return bus


func _frames(n: int) -> void:
	for i in n:
		await tree.physics_frame


func test_bus_uses_the_package_model_and_its_driver_eye() -> void:
	var bus := _bus_in_tree(_make_package())
	assert_true(bus.package != null and bus.package.get_manifest().id == ID, "package loaded")
	assert_true(bus._package_model != null and bus.model == bus._package_model, "the package's own glTF model")
	assert_true(bus.model.find_child("Wheel_FL") != null, "with its wheels")
	assert_vec_near(bus.driver_eye, Vector3(-0.75, 1.95, -4.65), 1e-3, "eye from the model's DriverEye node")
	assert_true(bus._doors[0].leaves.size() == 2, "door leaves of the package model are animated")


func test_builtin_model_has_a_driver_eye() -> void:
	var bus := _bus_in_tree(DEFAULT_DIR)
	assert_true(bus._package_model == null, "the default package has no model")
	assert_vec_near(bus.driver_eye, Vector3(-0.75, 1.95, -4.65), 1e-3, "DriverEye of the built-in Linz model")


func test_route_inputs_drive_script_displays() -> void:
	var bus := _bus_in_tree(_make_package())
	bus.set_destination("38", "Jäger im Tal")
	await _frames(2)
	var front := bus.model.find_child("Display_Front_Text", true, false) as Label3D
	var rear := bus.model.find_child("Display_Rear_Text", true, false) as Label3D
	assert_true(front != null and front.text == "38  Jäger im Tal", "front display from display.front")
	assert_true(rear != null and rear.text == "38", "rear display from display.rear")
	assert_true(bus.model.find_child("Display_Side_Text", true, false) == null,
			"no built-in text on displays the package does not bind")
	assert_vec_near(-front.global_basis.z, Vector3.BACK, 1e-3, "front label faces forward (Label3D shows +z)")
	assert_vec_near(-rear.global_basis.z, Vector3.FORWARD, 1e-3, "rear label faces backward")
	bus.set_destination("", "")
	await _frames(2)
	assert_false(front.visible, "empty text turns it dark")


func test_model_uri_count_and_repeats_are_bounded() -> void:
	_make_package()
	_write_bytes(PKG.path_join("textures/a.png"), Image.create(2, 2, false, Image.FORMAT_RGBA8).save_png_to_buffer())
	var r := PackageModel.inline_glb(_glb('{"images":[{"uri":"textures/a.png"},{"uri":"textures/a.png"}]}'), PKG, "")
	var json: Dictionary = JSON.parse_string(r.data.slice(20, 20 + r.data.decode_u32(12)).get_string_from_utf8())
	assert_eq(json.images[0].uri, json.images[1].uri, "a file referenced twice is inlined from one read")
	var many := []
	for i in PackageModel.MAX_EXTERNAL_URIS + 1:
		many.append({ "uri": "textures/a.png" })
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "images": many })), PKG, "")
	assert_true(r.get("error", "").contains("more than %d external URIs" % PackageModel.MAX_EXTERNAL_URIS), str(r.get("error")))


static func ktx_header() -> PackedByteArray:
	var ktx := PackedByteArray([0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A])
	ktx.resize(32)
	ktx.encode_u32(20, 512)
	ktx.encode_u32(24, 256)
	return ktx


func test_image_sizes_from_headers() -> void:
	var img := Image.create(5, 3, false, Image.FORMAT_RGBA8)
	assert_eq(PackageModel.image_size(img.save_png_to_buffer()), Vector2i(5, 3), "PNG")
	assert_eq(PackageModel.image_size(img.save_jpg_to_buffer()), Vector2i(5, 3), "JPEG")
	assert_eq(PackageModel.image_size(img.save_webp_to_buffer(false)), Vector2i(5, 3), "WebP lossless")
	assert_eq(PackageModel.image_size(img.save_webp_to_buffer(true)), Vector2i(5, 3), "WebP lossy")
	var ktx := PackedByteArray([0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A])
	ktx.resize(32)
	ktx.encode_u32(20, 512)
	ktx.encode_u32(24, 256)
	assert_eq(PackageModel.image_size(ktx), Vector2i.ZERO, "KTX2 is refused (layers inflate before the header is checked)")
	assert_eq(PackageModel.image_size("GIF89a......".to_utf8_buffer()), Vector2i.ZERO, "unknown formats")


func test_decoded_image_size_is_bounded() -> void:
	_make_package()
	# A PNG header claiming 20000 x 20000 px: refused before anything is decoded.
	var png := Image.create(4, 4, false, Image.FORMAT_RGBA8).save_png_to_buffer()
	var huge := png.duplicate()
	for at in [16, 20]:
		huge[at] = 0
		huge[at + 1] = 0
		huge[at + 2] = 0x4E
		huge[at + 3] = 0x20
	var uri := "data:image/png;base64," + Marshalls.raw_to_base64(huge)
	var r := PackageModel.inline_glb(_glb(JSON.stringify({ "images": [{ "uri": uri }] })), PKG, "")
	assert_true(r.get("error", "").contains("20000x20000 is larger than 4096"), str(r.get("error")))
	# The same small image referenced by too many entries.
	var ok_uri := "data:image/png;base64," + Marshalls.raw_to_base64(png)
	var many := []
	for i in PackageModel.MAX_IMAGES + 1:
		many.append({ "uri": ok_uri })
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "images": many })), PKG, "")
	assert_true(r.get("error", "").contains("more than %d images" % PackageModel.MAX_IMAGES), str(r.get("error")))
	# Images in the BIN chunk (bufferView) are measured too; garbage is refused.
	var bin := png.duplicate()
	while bin.size() % 4 != 0:
		bin.append(0)
	var json := { "buffers": [{ "byteLength": bin.size() }], "bufferViews": [{ "buffer": 0, "byteLength": png.size() }],
			"images": [{ "bufferView": 0, "mimeType": "image/png" }] }
	r = PackageModel.inline_glb(_glb(JSON.stringify(json), bin), PKG, "")
	assert_false(r.has("error"), "a 4x4 PNG in the BIN chunk: %s" % r.get("error"))
	json.bufferViews[0].byteOffset = 4
	r = PackageModel.inline_glb(_glb(JSON.stringify(json), bin), PKG, "")
	assert_true(r.get("error", "").contains("not a readable PNG"), str(r.get("error")))
	# Malformed bufferView fields are refused without script errors.
	for bad in [{ "buffer": {} }, { "byteOffset": [1] }, { "byteLength": "9" }, { "byteOffset": 1e300 }]:
		var broken := json.duplicate(true)
		broken.bufferViews[0].byteOffset = 0
		broken.bufferViews[0].merge(bad, true)
		r = PackageModel.inline_glb(_glb(JSON.stringify(broken), bin), PKG, "")
		assert_true(r.get("error", "").contains("not a readable PNG"), "%s -> %s" % [bad, r.get("error")])
	_write_bytes(PKG.path_join("textures/t.ktx2"), ktx_header())
	r = PackageModel.inline_glb(_glb('{"images":[{"uri":"textures/t.ktx2"}]}'), PKG, "")
	assert_true(r.get("error", "").contains("only png"), "KTX2 files are not inlined: %s" % r.get("error"))


func test_accessor_sizes_are_bounded() -> void:
	var accessor := { "componentType": 5126, "type": "VEC3", "count": 20000000 }
	var r := PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [accessor] })), PKG, "")
	assert_true(r.get("error", "").contains("without a bufferView"), "20 M zero-filled positions: %s" % r.get("error"))
	accessor.bufferView = 0
	accessor.count = 4000000
	var many := []
	for i in 3:
		many.append(accessor)  # 3 x 12 M elements of one bufferView
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": many })), PKG, "")
	assert_true(r.get("error", "").contains("elements together"), "shared bufferView counted per accessor: %s" % r.get("error"))
	for bad in [{ "type": "VEC5" }, { "count": -1 }, { "count": "3" }, { "type": 3 }]:
		var broken := { "componentType": 5126, "type": "VEC3", "count": 3, "bufferView": 0 }
		broken.merge(bad, true)
		r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [broken] })), PKG, "")
		assert_true(r.get("error", "").contains("invalid count or type"), "%s -> %s" % [bad, r.get("error")])
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [{ "type": "SCALAR", "count": 8, "sparse": { "count": 9 } }] })), PKG, "")
	assert_true(r.get("error", "").contains("sparse count"), str(r.get("error")))
	# One accessor referenced by many primitives is decoded for each of them.
	var positions := { "componentType": 5126, "type": "VEC3", "count": 333000 }
	var prims := []
	for i in 1000:
		prims.append({ "attributes": { "POSITION": 0 } })
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [positions], "meshes": [{ "primitives": prims }] })), PKG, "")
	assert_true(r.get("error", "").contains("over all references"), "1000 references: %s" % r.get("error"))
	prims.resize(PackageModel.MAX_PRIMITIVES + 1)
	prims.fill({ "attributes": {} })
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "meshes": [{ "primitives": prims }] })), PKG, "")
	assert_true(r.get("error", "").contains("mesh primitives"), str(r.get("error")))
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [positions],
			"skins": [{ "inverseBindMatrices": 7 }] })), PKG, "")
	assert_true(r.get("error", "").contains("out of range"), str(r.get("error")))
	# Every animation channel decodes its sampler again.
	var channels := []
	for i in 1000:
		channels.append({ "sampler": 0, "target": { "node": 0, "path": "translation" } })
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [positions], "nodes": [{}],
			"animations": [{ "samplers": [{ "input": 0, "output": 0 }], "channels": channels }] })), PKG, "")
	assert_true(r.get("error", "").contains("over all references"), "1000 channels on one sampler: %s" % r.get("error"))
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [positions],
			"animations": [{ "samplers": [], "channels": [{ "sampler": 3 }] }] })), PKG, "")
	assert_true(r.get("error", "").contains("sampler 3 out of range"), str(r.get("error")))
	# Structure: entries per top-level array, joints.
	var nodes := []
	nodes.resize(PackageModel.MAX_ENTRIES + 1)
	nodes.fill({})
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "nodes": nodes })), PKG, "")
	assert_true(r.get("error", "").contains("nodes: more than"), str(r.get("error")))
	# Node hierarchy: a tree.
	var tree_cases := {
		[{ "children": [1, 1] }, {}]: "more than one parent",
		[{ "children": [1] }, { "children": [2] }, { "children": [1] }]: "more than one parent",
		[{ "children": [1] }, { "children": [0] }]: "cycle",
		[{ "children": [0] }]: "invalid child",
		[{ "children": [5] }]: "invalid child",
	}
	for case in tree_cases:
		r = PackageModel.inline_glb(_glb(JSON.stringify({ "nodes": case })), PKG, "")
		assert_true(r.get("error", "").contains(tree_cases[case]), "%s -> %s" % [case, r.get("error")])
	# The doubling graph from the review: 24 levels of two references to the same child.
	var doubling := []
	for i in 24:
		doubling.append({ "children": [i + 1, i + 1] })
	doubling.append({})
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "nodes": doubling, "scenes": [{ "nodes": [0] }] })), PKG, "")
	assert_true(r.get("error", "").contains("more than one parent"), str(r.get("error")))
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "nodes": [{ "children": [1] }, {}], "scenes": [{ "nodes": [1] }] })), PKG, "")
	assert_true(r.get("error", "").contains("root node"), "a child as scene root: %s" % r.get("error"))
	# Animation channels together.
	var many_channels := []
	for i in PackageModel.MAX_CHANNELS / 2 + 1:
		many_channels.append({ "sampler": 0 })
	var anim := { "samplers": [{ "input": 0, "output": 0 }], "channels": many_channels }
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [{ "type": "SCALAR", "count": 1, "bufferView": 0 }],
			"animations": [anim, anim] })), PKG, "")
	assert_true(r.get("error", "").contains("more than %d animation channels" % PackageModel.MAX_CHANNELS), str(r.get("error")))
	var joints := []
	joints.resize(PackageModel.MAX_JOINTS / 2 + 1)
	joints.fill(0)
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "skins": [{ "joints": joints }, { "joints": joints }] })), PKG, "")
	assert_true(r.get("error", "").contains("joints together"), str(r.get("error")))
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [positions], "nodes": [{}], "meshes": [{ "primitives": [
			{ "attributes": { "POSITION": 0, "NORMAL": 0 }, "targets": [{ "POSITION": 0 }] }] }],
			"animations": [{ "samplers": [{ "input": 0, "output": 0 }],
				"channels": [{ "sampler": 0, "target": { "node": 0, "path": "translation" } }] }] })), PKG, "")
	assert_true(r.get("error", "").contains("animations are not supported"),
			"a few references pass the size checks, then animations are refused: %s" % r.get("error"))
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [positions], "nodes": [{}], "meshes": [{ "primitives": [
			{ "attributes": { "POSITION": 0, "NORMAL": 0 }, "targets": [{}] }] }] })), PKG, "")
	assert_true(r.get("error", "").contains("morph targets"), str(r.get("error")))
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [positions], "nodes": [{}], "meshes": [{ "primitives": [
			{ "attributes": { "POSITION": 0, "NORMAL": 0 } }] }] })), PKG, "")
	assert_false(r.has("error"), "a mesh with a few references passes: %s" % r.get("error"))
	# Extensions: an allow-list, also for extension objects that are not declared.
	for doc in [{ "extensionsUsed": ["OMI_collider"] }, { "extensionsRequired": ["EXT_meshopt_compression"] },
			{ "nodes": [{ "extensions": { "OMI_collider": { "collider": 0 } } }] },
			{ "materials": [{ "extensions": { "KHR_materials_unlit": {}, "KHR_x": {} } }] }]:
		r = PackageModel.inline_glb(_glb(JSON.stringify(doc)), PKG, "")
		assert_true(r.get("error", "").contains("is not supported"), "%s -> %s" % [doc, r.get("error")])
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "extensionsUsed": ["KHR_materials_emissive_strength"],
			"materials": [{ "extensions": { "KHR_materials_emissive_strength": { "emissiveStrength": 2.0 } } }] })), PKG, "")
	assert_false(r.has("error"), "allowed extensions pass: %s" % r.get("error"))
	r = PackageModel.inline_glb(_glb(JSON.stringify({ "accessors": [{ "type": "MAT4", "count": 100, "bufferView": 0 }] })), PKG, "")
	assert_false(r.has("error"), "normal accessors pass: %s" % r.get("error"))


func test_runtime_textures_get_mipmaps() -> void:
	_make_package()
	var mesh := MeshInstance3D.new()
	mesh.mesh = BoxMesh.new()
	var mat := StandardMaterial3D.new()
	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.5, 1.0))
	mat.albedo_texture = ImageTexture.create_from_image(img)
	mat.normal_enabled = true
	mat.normal_texture = ImageTexture.create_from_image(img)
	mesh.mesh.material = mat
	var root := Node3D.new()
	root.add_child(mesh)
	mesh.owner = root
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	assert_eq(doc.append_from_scene(root, state), OK)
	assert_eq(doc.write_to_filesystem(state, ProjectSettings.globalize_path(PKG.path_join("model.glb"))), OK)
	root.free()
	var pkg := BusPackage.new()
	assert_eq(pkg.load(PKG), OK)
	var loaded := PackageModel.load_model(pkg)
	assert_true(loaded.has("scene"), str(loaded.get("error")))
	var textures := 0
	for m in loaded.scene.find_children("*", "MeshInstance3D", true, false):
		var surface_mat := (m as MeshInstance3D).mesh.surface_get_material(0) as BaseMaterial3D
		for t in [BaseMaterial3D.TEXTURE_ALBEDO, BaseMaterial3D.TEXTURE_NORMAL]:
			var tex := surface_mat.get_texture(t) if surface_mat else null
			if tex:
				textures += 1
				assert_true(tex.get_image().has_mipmaps(), "texture %d has mipmaps" % t)
	assert_eq(textures, 2, "albedo and normal map survived the round trip")
	loaded.scene.free()


func test_lamps_sharing_a_mesh() -> void:
	# indicator and hazard both on Indicator_FL: the mesh glows while either is lit and gets its
	# own material back only when both are off, whatever the order.
	var bus_script := preload("res://bus/bus.gd")
	var mesh := MeshInstance3D.new()
	var own := StandardMaterial3D.new()
	mesh.material_override = own
	var state := { "mesh": mesh, "original": null, "lit": {} }
	var indicator := StandardMaterial3D.new()
	var hazard := StandardMaterial3D.new()
	bus_script._set_lamp_mesh(state, indicator, true)
	bus_script._set_lamp_mesh(state, hazard, true)
	assert_true(mesh.material_override == hazard, "lit by the last lamp")
	bus_script._set_lamp_mesh(state, indicator, false)
	assert_true(mesh.material_override == hazard, "still lit while hazard is on")
	bus_script._set_lamp_mesh(state, hazard, false)
	assert_true(mesh.material_override == own, "own material back")
	mesh.free()


func test_route_set_before_the_bus_is_ready() -> void:
	# linz.tscn places the bus (and sets the route) before the bus's _ready ran.
	set_env("OMNIABUS_BUS", _make_package())
	var bus := BUS_SCENE.instantiate() as BusVehicle
	bus.external_control = true
	bus.set_destination("38", "Jäger im Tal")
	add_to_tree(bus)
	await _frames(2)
	var front := bus.model.find_child("Display_Front_Text", true, false) as Label3D
	assert_true(front != null and front.text == "38  Jäger im Tal", "route.changed reached the scripts after _ready")
	bus.set_destination("33", "Pleschinger See")
	await _frames(2)
	assert_eq(bus.model.find_child("Display_Front_Text", true, false), front, "the label is updated in place")
	assert_eq(front.text, "33  Pleschinger See")


func test_lamp_nodes_give_back_their_material() -> void:
	var bus := _bus_in_tree(_make_package())
	var indicator := bus.model.find_child("Indicator_FL") as MeshInstance3D
	var own := StandardMaterial3D.new()
	indicator.material_override = own
	bus.press_switch("stop_request")
	await _frames(2)
	assert_true(indicator.material_override != own and indicator.material_override is StandardMaterial3D and
			indicator.material_override.emission_enabled, "lit while lamp.hazard is on")
	bus.press_switch("stop_request")
	await _frames(2)
	assert_eq(indicator.material_override, own, "the material it had before comes back")


func test_stop_request_lamp_nodes_and_sounds() -> void:
	var bus := _bus_in_tree(_make_package())
	assert_true(bus.sounds != null, "warning sounds from [[sounds]]")
	bus.request_stop()
	await _frames(2)
	assert_eq(bus.lamp("stop_request"), 1.0, "passenger.stop_request reaches the scripts")
	assert_true(bus.sounds._sounds.stop_chime.on, "chime output on")
	bus.press_switch("doors")
	await _frames(2)
	assert_true(bus.sounds._sounds.door_buzzer.on, "buzzer on")
	bus.press_switch("doors")
	await _frames(2)
	assert_false(bus.sounds._sounds.door_buzzer.on, "buzzer off")
	var buzzer := preload("res://bus/warning_sounds.gd").buzzer_stream()
	assert_eq(buzzer.loop_mode, AudioStreamWAV.LOOP_FORWARD, "the buzzer loops")
	assert_true(buzzer.data.size() > 1000 and preload("res://bus/warning_sounds.gd").chime_stream().data.size() > 10000,
			"tones are synthesized")
	var player: AudioStreamPlayer3D = bus.sounds._sounds.stop_chime.player
	var cab := bus.model.find_child("Cab") as Node3D
	assert_vec_near(player.global_position, cab.global_position, 1e-3, "chime sits at its node")


func test_kneeling_lowers_the_door_side() -> void:
	var bus := _bus_in_tree(_make_package())
	assert_true(bus.can_kneel(), "[suspension.kneeling]")
	await _frames(240)  # settle on the ground
	var right_before := (bus.global_transform * Vector3(1.2, 0.5, -1.0)).y
	var left_before := (bus.global_transform * Vector3(-1.2, 0.5, -1.0)).y
	bus.press_switch("kneel")
	await _frames(60)
	assert_between(bus.get_kneel_position(), 0.3, 0.7, "lowers over lower_time (1 s)")
	await _frames(240)
	assert_near(bus.get_kneel_position(), 1.0, 1e-6, "fully lowered")
	assert_eq(bus.lamp("kneel"), 1.0, "script sees kneel.position")
	var right_drop := right_before - (bus.global_transform * Vector3(1.2, 0.5, -1.0)).y
	var left_drop := left_before - (bus.global_transform * Vector3(-1.2, 0.5, -1.0)).y
	assert_between(right_drop, 0.05, 0.09, "door side lowered by ~lowering (0.07 m)")
	assert_between(left_drop, -0.02, 0.02, "the other side stays")
	bus.press_switch("kneel")
	await _frames(400)
	assert_near(bus.get_kneel_position(), 0.0, 1e-6, "rises again")
	var back := right_before - (bus.global_transform * Vector3(1.2, 0.5, -1.0)).y
	assert_between(back, -0.01, 0.01, "back at ride height")
