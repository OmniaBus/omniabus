// Ground and road surfaces. Street-light illumination is baked into the vertex colour alpha
// by the importer and shown as emitted light at night (global `night_level`).
shader_type spatial;
render_mode cull_back;

global uniform float night_level;

uniform vec3 albedo_color : source_color = vec3(1.0);
uniform bool use_vertex_rgb = false;  // ground cover colours from the tile (sRGB)
uniform float roughness_value = 0.9;
uniform vec3 lamp_color : source_color = vec3(1.0, 0.82, 0.58);
uniform float lamp_strength = 0.9;

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void fragment() {
	vec3 base = use_vertex_rgb ? srgb_to_linear(COLOR.rgb) : albedo_color;
	ALBEDO = base;
	ROUGHNESS = roughness_value;
	// Lit surfaces look like their own colour under warm light; a small floor keeps dark
	// asphalt from swallowing the light completely.
	EMISSION = (base * 0.8 + vec3(0.025)) * lamp_color * COLOR.a * lamp_strength * night_level;
}
