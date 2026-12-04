// Traffic-sign plates of placed objects (world/objects/object_layer.gd): one quad per sign, the
// sign drawn from the atlas cell in INSTANCE_CUSTOM.r (alpha-tested outline), grey metal on the
// back. Signs are retroreflective: at night they keep a little of their colour.
shader_type spatial;
render_mode cull_disabled;

uniform sampler2D atlas : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform float grid = 8.0;
global uniform float night_level;

varying vec2 cell_uv;

void vertex() {
	float cell = INSTANCE_CUSTOM.r;
	vec2 cell_xy = vec2(mod(cell, grid), floor(cell / grid));
	cell_uv = (cell_xy + UV) / grid;
}

void fragment() {
	vec4 s = texture(atlas, cell_uv);
	ALPHA = s.a;
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	if (FRONT_FACING) {
		ALBEDO = s.rgb;
		ROUGHNESS = 0.45;
		EMISSION = s.rgb * 0.08 * night_level;
	} else {
		ALBEDO = vec3(0.42, 0.43, 0.44);
		METALLIC = 0.5;
		ROUGHNESS = 0.5;
	}
}
