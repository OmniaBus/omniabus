// Bridges and tunnels (world/structures.gd, meshed by the C++ StructureBuilder): concrete, steel,
// stone, brick, timber, tunnel lining and tunnel lamps. Textured in world space (triplanar, no
// UVs), tinted per structure by the vertex colour; the vertex alpha carries the tunnel lamp light
// (emitted, day and night). Rain makes it darker and glossier, snow settles on surfaces facing
// up — but neither below a deck or inside a tunnel (cover map); tunnels lose the sky's ambient
// light and the sun.
// Included by structure.gdshader (outside faces) and structure_inside.gdshader (#define INSIDE: the
// lining and lamps of tunnels).
#include "res://shaders/cover.gdshaderinc"

global uniform float night_level;
global uniform float weather_wetness;
global uniform float weather_snow;

uniform vec3 albedo_color : source_color = vec3(0.6);
uniform bool use_texture = true;
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tile_size = 3.0;  // m per texture repeat
uniform vec3 texture_mean = vec3(0.35);  // average linear colour of the texture (for tinting)
uniform float detail_amount = 0.7;
uniform float roughness_value = 0.85;
uniform float metallic_value = 0.0;
uniform int pattern = 0;  // 0 none, 1 masonry courses, 2 bricks, 3 planks, 4 tunnel lining
uniform vec3 lamp_color : source_color = vec3(1.0, 0.93, 0.8);
uniform float lamp_strength = 0.7;  // tunnel lamp light on lit surfaces
uniform float emissive = 0.0;  // lamp fixtures glow themselves

varying vec3 world_pos;
varying vec3 world_normal;
#ifdef INSIDE
varying flat float camera_outside;  // 1 if the camera is in no tunnel
#endif

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
#ifdef INSIDE
	camera_outside = 1.0 - step(0.5, tube_at(CAMERA_POSITION_WORLD).g);
#endif
}

vec3 triplanar(vec3 p, vec3 n) {
	vec3 w = pow(abs(n), vec3(4.0));
	w /= w.x + w.y + w.z;
	vec3 c = texture(albedo_tex, p.zy / tile_size).rgb * w.x;
	c += texture(albedo_tex, p.xz / tile_size).rgb * w.y;
	c += texture(albedo_tex, p.xy / tile_size).rgb * w.z;
	return c;
}

// Mortar joints of courses `h` high and blocks `l` long (offset every other course).
float joints(vec3 p, vec3 n, float h, float l) {
	float along = abs(n.x) > abs(n.z) ? p.z : p.x;
	float row = floor(p.y / h);
	float u = fract(along / l + 0.5 * mod(row, 2.0));
	float v = fract(p.y / h);
	float gap_u = 0.03 / l, gap_v = 0.03 / h;
	return max(1.0 - step(gap_u, u) * step(u, 1.0 - gap_u), 1.0 - step(gap_v, v) * step(v, 1.0 - gap_v));
}

void fragment() {
#ifdef INSIDE
	if (camera_outside > 0.5 && seen_through_skin(world_pos, CAMERA_POSITION_WORLD)) {
		discard;
	}
#endif
	vec3 n = normalize(world_normal);
	vec3 base = albedo_color * COLOR.rgb;
	if (use_texture) {
		vec3 t = triplanar(world_pos, n) / max(texture_mean, vec3(0.01));
		base *= mix(vec3(1.0), t, detail_amount);
	}
	if (pattern == 1 && abs(n.y) < 0.7) {
		base *= 1.0 - 0.35 * joints(world_pos, n, 0.45, 0.9);
	} else if (pattern == 2 && abs(n.y) < 0.7) {
		base *= 1.0 - 0.4 * joints(world_pos, n, 0.075, 0.25);
	} else if (pattern == 4) {
		// Lining: a dark, sooty vault; light panels on the lower walls.
		vec4 cov = cover_at(world_pos);
		float wall_h = world_pos.y - (cov.r - abs(cov.a));  // height above the floor
		base *= n.y < -0.25 ? 0.45 : mix(1.15, 0.6, smoothstep(3.0, 4.0, wall_h));
	} else if (pattern == 3) {
		float along = abs(n.x) > abs(n.z) ? world_pos.z : world_pos.x;
		base *= 0.85 + 0.15 * fract(sin(floor((abs(n.y) > 0.7 ? along : world_pos.y) / 0.18) * 12.9898) * 43758.5);
	}
	float rough = roughness_value;
	vec4 cover = cover_at(world_pos);
	float under = under_cover(world_pos, cover);
	float tunnel = under * cover.g;
	if (weather_wetness > 0.0) {
		float wet = weather_wetness * (1.0 - under) * 0.8;
		base *= mix(1.0, 0.65, wet);
		rough = mix(rough, 0.25, wet);
	}
	if (weather_snow > 0.0) {
		float s = smoothstep(0.75, 0.95, n.y) * smoothstep(0.2, 0.6, weather_snow) * (1.0 - under);
		base = mix(base, vec3(0.8, 0.82, 0.86), s);
		rough = mix(rough, 0.7, s);
	}
	ALBEDO = base;
	ROUGHNESS = rough;
	METALLIC = metallic_value;
	// Inside a tunnel: almost no sky light and no sun (also without shadow maps).
	AO = mix(1.0, 0.08, tunnel);
	AO_LIGHT_AFFECT = tunnel;
	EMISSION = (base * 0.8 + vec3(0.02)) * lamp_color * COLOR.a * lamp_strength
		+ albedo_color * emissive * (0.6 + 0.4 * night_level);
}
