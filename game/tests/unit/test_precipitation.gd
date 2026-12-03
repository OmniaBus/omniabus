extends "res://tests/framework/test_case.gd"
## Precipitation (world/precipitation.gd): rain/snow particles around the camera.

const PRECIPITATION := preload("res://world/precipitation.gd")


func _make() -> Node3D:
	var p: Node3D = PRECIPITATION.new()
	add_to_tree(p)
	return p


func test_off_when_dry() -> void:
	var p := _make()
	p.set_weather(0.0, 0.0, Vector3.ZERO, 1.0)
	for n: String in ["Rain", "Snow"]:
		var gp := p.get_node(n) as GPUParticles3D
		assert_false(gp.emitting, n + " not emitting")
		assert_false(gp.visible, n + " hidden (no GPU cost)")


func test_intensity_sets_the_amount() -> void:
	var p := _make()
	p.set_weather(0.6, 0.0, Vector3.ZERO, 1.0)
	var rain := p.get_node("Rain") as GPUParticles3D
	assert_true(rain.emitting and rain.visible, "raining")
	assert_near(rain.amount_ratio, 0.6, 0.011, "amount follows the intensity")
	assert_false((p.get_node("Snow") as GPUParticles3D).emitting, "no snow")
	p.set_weather(0.0, 0.8, Vector3.ZERO, 1.0)
	assert_false(rain.emitting, "rain stops")
	assert_near((p.get_node("Snow") as GPUParticles3D).amount_ratio, 0.8, 0.011, "snow amount")


func test_rain_slants_downwind() -> void:
	var p := _make()
	p.set_weather(1.0, 0.0, Vector3(10.0, 0.0, 0.0), 1.0)
	var m := (p.get_node("Rain") as GPUParticles3D).process_material as ParticleProcessMaterial
	assert_true(m.direction.y < -0.5, "falls down")
	assert_true(m.direction.x > 0.3, "drifts east with an east-going wind")
	var snow := (p.get_node("Snow") as GPUParticles3D).process_material as ParticleProcessMaterial
	assert_true(snow.direction.x > absf(snow.direction.y), "light snow is blown more than it falls")
