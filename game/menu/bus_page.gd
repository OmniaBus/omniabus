extends MenuScreen
## Bus page (ADR 0019 §5.3): the installed buses (VehicleCatalog: the bundled default bus and
## user://vehicles/*) on the left, the chosen one's package.toml name, description, authors,
## license and version, and a turntable: the package model rotating slowly in a studio light
## without a world (drag to turn; the right stick turns it on a gamepad). "Mehr Busse …" opens
## the mod browser; the primary "Losfahren" starts the drive at `place` (the first stop of the
## line direction chosen on the line page; the loading screen waits for the needed tiles).

const ModBrowser := preload("res://menu/mod_browser.gd")
const BUILTIN_MODEL := "res://assets/vehicles/bus-linz-ag/model.glb"  # bus.gd's default model_scene
const SPIN := 0.35  # rad/s while nobody turns it
const MISSING_BUS := "Bus nicht installiert — unter Mods herunterladen. Bis dahin fährt der Standardbus."
const WITHDRAWN_BUS := "Der gewählte Bus wurde aus dem Mod-Index zurückgezogen und ist deaktiviert (Details unter Mods). Bis dahin fährt der Standardbus."
const DRAG_TURN := 0.01  # rad per px
const STICK_TURN := 2.5  # rad/s at full deflection

var start := func(place: Dictionary) -> void: Game.start_at(place)
## Start place (line_page.gd start_place()).
var place := {}

var list: ItemList
var name_label: Label
var meta_label: Label
var description: Label
var turntable: SubViewportContainer
var viewport: SubViewport
var pivot: Node3D
var camera: Camera3D
var go_button: Button  # = primary_button

var vehicles: Array[Dictionary] = []
var _model: Node3D
var _model_key := ""  # dir@version of the model on the turntable
var _dragging := false
var _idle := 0.0  # s since the last manual turn


func _build() -> void:
	title = "Bus wählen"
	var body := HBoxContainer.new()
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", UiStyle.GAP * 2)
	content.add_child(body)
	list = ItemList.new()
	list.custom_minimum_size = Vector2(280, 0)
	list.item_selected.connect(show_vehicle)
	list.item_activated.connect(func(_i): go())
	body.add_child(list)

	var detail := VBoxContainer.new()
	detail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	detail.add_theme_constant_override("separation", 8)
	body.add_child(detail)
	turntable = SubViewportContainer.new()
	turntable.stretch = true
	turntable.size_flags_vertical = Control.SIZE_EXPAND_FILL
	turntable.custom_minimum_size = Vector2(320, 220)
	turntable.mouse_filter = Control.MOUSE_FILTER_STOP
	turntable.gui_input.connect(_on_turntable_input)
	detail.add_child(turntable)
	viewport = SubViewport.new()
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_4X
	turntable.add_child(viewport)
	_build_studio()
	name_label = Label.new()
	name_label.theme_type_variation = "HeadingLabel"
	name_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail.add_child(name_label)
	meta_label = Label.new()
	meta_label.theme_type_variation = "MutedLabel"
	meta_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	detail.add_child(meta_label)
	description = Label.new()
	description.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	description.custom_minimum_size = Vector2(200, 0)
	detail.add_child(description)

	add_action("Mehr Busse …", open_mods)
	go_button = set_primary("Losfahren", go)
	_fill()


func default_focus() -> Control:
	return list


## Back from the mod browser a bus may have been installed or deleted.
func on_shown() -> void:
	_fill()


## The studio: neutral background, key + fill light, a camera looking at the pivot.
func _build_studio() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = UiStyle.ASPHALT
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.75, 0.78, 0.82)
	env.ambient_light_energy = 0.6
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	var we := WorldEnvironment.new()
	we.environment = env
	viewport.add_child(we)
	var key := DirectionalLight3D.new()
	key.rotation_degrees = Vector3(-40, 35, 0)
	key.light_energy = 1.4
	key.shadow_enabled = true
	viewport.add_child(key)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-15, -140, 0)
	fill.light_energy = 0.45
	viewport.add_child(fill)
	var floor_mesh := MeshInstance3D.new()
	var disc := CylinderMesh.new()
	disc.top_radius = 7.5
	disc.bottom_radius = 7.5
	disc.height = 0.05
	var mat := StandardMaterial3D.new()
	mat.albedo_color = UiStyle.SHELTER_HI
	mat.roughness = 0.9
	disc.material = mat
	floor_mesh.mesh = disc
	floor_mesh.position.y = -0.025
	viewport.add_child(floor_mesh)
	pivot = Node3D.new()
	pivot.name = "Pivot"
	viewport.add_child(pivot)
	camera = Camera3D.new()
	camera.fov = 35.0
	viewport.add_child(camera)
	_aim_camera(Vector3(12.0, 3.2, 2.6))


## Frames a model of size `extent` (m) from a slightly raised side view.
func _aim_camera(extent: Vector3) -> void:
	var reach := maxf(extent.x, maxf(extent.z, extent.y * 2.0))
	var dist := reach / (2.0 * tan(deg_to_rad(camera.fov) * 0.5)) * 0.95
	camera.position = Vector3(0.0, extent.y * 0.6 + dist * 0.22, dist)
	camera.look_at_from_position(camera.position, Vector3(0.0, extent.y * 0.4, 0.0))


func _fill() -> void:
	var keep: String = vehicles[list.get_selected_items()[0]].id if not list.get_selected_items().is_empty() else ""
	vehicles = VehicleCatalog.packages()
	list.clear()
	var chosen := VehicleCatalog.resolve(keep if not keep.is_empty() else str(Game.settings.vehicle), vehicles)
	var pick := 0
	for i in vehicles.size():
		var v: Dictionary = vehicles[i]
		list.add_item("%s  (%s)" % [ModText.plain(v.name, 80), v.version])
		if v.dir == chosen:
			pick = i
	if vehicles.is_empty():
		go_button.disabled = true
		set_status("Kein Bus installiert.", "error")
		return
	list.select(pick)
	show_vehicle(pick)
	var saved := str(Game.settings.vehicle)
	if not saved.is_empty() and not vehicles.any(func(v: Dictionary) -> bool: return v.id == saved):
		# ADR 0019 §7: resolve() falls back to the default bus. A withdrawn version is installed but
		# disabled (ModInstaller.apply_withdrawals): say so instead of "not installed".
		var withdrawn := VehicleCatalog.packages(true).any(func(v: Dictionary) -> bool: return v.id == saved)
		set_status(WITHDRAWN_BUS if withdrawn else MISSING_BUS, "warn")
	var forced := OS.has_environment("OMNIABUS_BUS")
	list.mouse_filter = Control.MOUSE_FILTER_IGNORE if forced else Control.MOUSE_FILTER_STOP
	if forced:
		set_status("Der Bus ist durch OMNIABUS_BUS festgelegt.")


func show_vehicle(i: int) -> void:
	if i < 0 or i >= vehicles.size():
		return
	var v: Dictionary = vehicles[i]
	name_label.text = ModText.plain(v.name, 120)
	var authors: Array = v.get("authors", [])
	meta_label.text = "Version %s · Lizenz %s · %s" % [v.version, ModText.plain(str(v.license), 80),
		", ".join(authors.map(func(a): return ModText.plain(str(a), 60))) if not authors.is_empty() else "Autor unbekannt"]
	if not v.installed:
		meta_label.text += " · im Spiel enthalten"
	description.text = ModText.plain(str(v.get("description", "")), 2000, true)
	go_button.disabled = false
	if not OS.has_environment("OMNIABUS_BUS"):
		set_status("Start: %s" % _place_text())
	_show_model(v.dir, "%s@%s" % [v.dir, v.version])


func _place_text() -> String:
	var parts := PackedStringArray()
	if not str(place.get("name", "")).is_empty():
		parts.append(str(place.name))
	if not str(place.get("ref", "")).is_empty():
		parts.append("Linie %s" % place.ref)
	if not str(place.get("towards", "")).is_empty():
		parts.append("Richtung %s" % place.towards)
	return ", ".join(parts)


## Puts the package's model on the turntable (the built-in model for packages without one).
func _show_model(dir: String, key: String) -> void:
	if key == _model_key and _model != null:
		return  # already on the turntable (back from the mod browser, same bus and version)
	_model_key = key
	if _model != null:
		_model.queue_free()
		_model = null
	var pkg := BusPackage.new()
	var root: Node3D = null
	if pkg.load(dir) == OK and not str(pkg.get_manifest().model).is_empty():
		var loaded := PackageModel.load_model(pkg)
		if loaded.has("scene"):
			root = loaded.scene
		else:
			push_warning("Bus page: model of %s not loaded: %s" % [dir, loaded.error])
	if root == null:
		var packed := load(BUILTIN_MODEL) as PackedScene
		root = packed.instantiate() as Node3D if packed != null else null
	if root == null:
		return
	_hide_lod_doubles(root)
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		if (mi as MeshInstance3D).mesh != null:
			PackageModel.use_vertex_colours((mi as MeshInstance3D).mesh)  # like the bus in the game
	_model = Node3D.new()
	_model.add_child(root)
	pivot.add_child(_model)
	pivot.rotation.y = deg_to_rad(-60.0)  # front (−z) three-quarter towards the camera
	_idle = 0.0
	var box := _bounds(root)
	if box.size != Vector3.ZERO:
		root.position = -Vector3(box.get_center().x, box.position.y, box.get_center().z)
		_aim_camera(box.size)


## The model carries far LODs and a shadow proxy next to the detail mesh (README of the model):
## only the nearest level and nothing tagged as a proxy is shown on the turntable.
static func _hide_lod_doubles(node: Node) -> void:
	for c in node.get_children():
		var n := str(c.name).to_lower()
		if c is Node3D and (n.contains("shadowproxy") or n.ends_with("_lod1") or n.ends_with("_lod2")):
			(c as Node3D).visible = false
		_hide_lod_doubles(c)


static func _bounds(node: Node3D) -> AABB:
	var box := AABB()
	var first := true
	for mi in node.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		if not m.is_visible_in_tree() or m.mesh == null:
			continue
		var b := (node.global_transform.affine_inverse() * m.global_transform) * m.get_aabb() \
				if node.is_inside_tree() else _local_transform(node, m) * m.get_aabb()
		box = b if first else box.merge(b)
		first = false
	return box


static func _local_transform(root: Node3D, node: Node3D) -> Transform3D:
	var t := Transform3D.IDENTITY
	var n: Node = node
	while n != null and n != root:
		if n is Node3D:
			t = (n as Node3D).transform * t
		n = n.get_parent()
	return t


func _process(delta: float) -> void:
	if pivot == null:
		return
	var stick := Input.get_joy_axis(0, JOY_AXIS_RIGHT_X)
	if absf(stick) > 0.2:
		pivot.rotate_y(stick * STICK_TURN * delta)
		_idle = 0.0
	elif not _dragging:
		_idle += delta
		if _idle > 1.5:
			pivot.rotate_y(SPIN * delta)


func _on_turntable_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and (event as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
		_dragging = event.pressed
		_idle = 0.0
	elif event is InputEventMouseMotion and _dragging:
		pivot.rotate_y((event as InputEventMouseMotion).relative.x * DRAG_TURN)
		_idle = 0.0


func open_mods() -> MenuScreen:
	return stack.push(ModBrowser.new())


## Remembers the chosen bus and starts the drive.
func go() -> void:
	var sel := list.get_selected_items()
	if sel.is_empty() or go_button.disabled:
		return
	if not OS.has_environment("OMNIABUS_BUS"):
		Game.set_setting("vehicle", vehicles[sel[0]].id)
	start.call(place)
