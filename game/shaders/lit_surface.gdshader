// Ground and road surfaces. Textured in world space (two scales blended to hide tiling),
// tinted per material or by the tile's ground-cover vertex colours. Street-light illumination
// is baked into the vertex colour alpha by the importer and shown as emitted light at night.
shader_type spatial;
render_mode cull_back;

global uniform float night_level;
global uniform float season_dormant;
global uniform float season_spring;

uniform vec3 albedo_color : source_color = vec3(1.0);
uniform bool use_vertex_rgb = false;  // ground cover colours from the tile (sRGB)
uniform float roughness_value = 0.9;
uniform vec3 lamp_color : source_color = vec3(1.0, 0.82, 0.58);
uniform float lamp_strength = 0.9;

uniform bool use_texture = false;
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rough_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tile_size = 4.0;  // metres per texture repeat
uniform vec3 texture_mean = vec3(0.35);  // average linear colour of the texture (for tinting)
uniform float normal_strength = 0.8;
uniform float detail_amount = 1.0;  // 0 = flat material colour, 1 = full texture contrast

varying vec3 world_pos;

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 base = use_vertex_rgb ? srgb_to_linear(COLOR.rgb) : albedo_color;
	if (use_vertex_rgb) {
		// Green ground cover follows the season: dull grey-brown in winter, fresh in spring.
		float green = clamp((base.g - max(base.r, base.b)) * 8.0, 0.0, 1.0);
		vec3 winter = vec3(dot(base, vec3(0.35, 0.45, 0.2))) * vec3(1.05, 0.98, 0.85);
		base = mix(base, winter, green * season_dormant * 0.85);
		base = mix(base, base * vec3(1.05, 1.12, 0.9), green * season_spring);
	}
	float rough = roughness_value;
	if (use_texture) {
		vec2 uv = world_pos.xz / tile_size;
		vec2 uv2 = world_pos.xz / (tile_size * 3.7) + vec2(0.37, 0.71);
		// Two scales blended by a slow variation: breaks up visible repetition.
		float w = 0.5 + 0.5 * sin(world_pos.x * 0.031 + 1.3) * sin(world_pos.z * 0.027 + 0.4);
		vec3 tex = mix(texture(albedo_tex, uv).rgb, texture(albedo_tex, uv2).rgb, w * 0.6);
		// Detail ~1 on average, so the material/ground colour is kept: mostly the brightness
		// variation of the texture, with a little of its own hue.
		float lum_ratio = dot(tex, vec3(0.3, 0.6, 0.1)) / dot(texture_mean, vec3(0.3, 0.6, 0.1));
		vec3 detail = clamp(mix(vec3(lum_ratio), tex / max(texture_mean, vec3(0.02)), 0.3), 0.0, 2.5);
		base = clamp(base * mix(vec3(1.0), detail, detail_amount), 0.0, 1.0);
		rough = mix(rough, texture(rough_tex, uv).r, 0.7);
		vec3 nm = texture(normal_tex, uv).rgb * 2.0 - 1.0;
		vec3 n_ws = normalize(vec3(nm.x * normal_strength, 1.0, -nm.y * normal_strength));
		NORMAL = normalize((VIEW_MATRIX * vec4(n_ws, 0.0)).xyz);
	}
	ALBEDO = base;
	ROUGHNESS = rough;
	// Lit surfaces look like their own colour under warm light; a small floor keeps dark
	// asphalt from swallowing the light completely.
	EMISSION = (base * 0.8 + vec3(0.025)) * lamp_color * COLOR.a * lamp_strength * night_level;
}
