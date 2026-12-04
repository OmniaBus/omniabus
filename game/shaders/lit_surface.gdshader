// Ground and road surfaces. Textured in world space (two scales, rotated against each other, to
// hide tiling), tinted per material or by the tile's ground-cover vertex colours, varied at large
// scale by a seamless noise (meadow patches, worn asphalt) and faded to that variation far away.
// A top-down road mask (world/ground_mask.gd) adds gravel verges beside roads, worn path edges,
// dusty road edges and gutters along kerbs. Street-light illumination is baked into the vertex
// colour alpha by the importer and shown as emitted light at night.
// Weather (globals set by the sky clock): wet surfaces get darker and glossy with puddles in
// noise "low spots" and along gutters. Snow (snow_mode): open ground turns white with the snow
// cover in noise patches (slopes and forest floor last, verges first: the plough throws snow
// there); carriageways stay cleared — dark and wet from salt slush, a white berm along the edges
// and slush in the gutter, a fresh layer only in heavy snowfall (weather_road_snow); sidewalks
// are shovelled and trampled, only partly white.
shader_type spatial;
render_mode cull_back;

#include "res://shaders/cover.gdshaderinc"

global uniform float night_level;
global uniform float season_dormant;
global uniform float season_spring;
global uniform float season_autumn;
global uniform float weather_wetness;  // 0 dry .. 1 soaked
global uniform float weather_snow;  // 0 none .. 1 closed snow cover on open ground
global uniform float weather_road_snow;  // 0 cleared .. 1 fresh layer on the roads (heavy snowfall)
global uniform float weather_road_wet;  // 0 dry .. 1 wet roads (rain, salt slush, melt water)

uniform vec3 albedo_color : source_color = vec3(1.0);
uniform bool use_vertex_rgb = false;  // ground cover colours from the tile (sRGB)
uniform float roughness_value = 0.9;
uniform vec3 lamp_color : source_color = vec3(1.0, 0.82, 0.58);
uniform float lamp_strength = 0.9;

uniform bool use_texture = false;
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tile_size = 4.0;  // metres per texture repeat
uniform vec3 texture_mean = vec3(0.35);  // average linear colour of the texture (for tinting)
uniform float texture_roughness = 0.5;  // average of its roughness map (varied by the colour, no extra fetch)
uniform float normal_strength = 0.8;
uniform float detail_amount = 1.0;  // 0 = flat material colour, 1 = full texture contrast
uniform bool rotate_second_scale = true;  // off for patterns with a grid (paving stones)

// Seamless greyscale noise (world/ground_noise.tres) for large-scale variation.
uniform sampler2D ground_noise : filter_linear_mipmap, repeat_enable;
uniform float macro_amount = 0.0;  // brightness variation from the noise (0 = off)
uniform float macro_hue = 0.0;  // green ground cover: lush <-> dry patches

// Road mask: r = carriageway, g = sidewalk/path coverage, mipmapped.
uniform sampler2D road_mask : hint_default_black, filter_linear_mipmap, repeat_disable;
uniform vec4 road_mask_rect = vec4(0.0);  // world x, z of the mask corner; 1 / size in x, z (0 = no mask)
uniform float road_mask_texel = 1.0;  // m per mask pixel
uniform int edge_mode = 0;  // 0 none, 1 ground (verges, worn path edges), 2 carriageway (dusty edges, gutters)
uniform vec3 verge_color : source_color = vec3(0.44, 0.42, 0.38);  // gravel and dirt

uniform float wet_response = 0.0;  // how much rain darkens and smooths it (asphalt 1, grass ~0.3)
uniform float puddle_amount = 0.0;  // puddles on paved, textured surfaces
uniform float salted = 0.0;  // how much the road wetness (salt slush) applies (carriageway 1)
// 0 generic (white from the cover level snow_from), 1 open ground, 2 cleared carriageway,
// 3 shovelled sidewalk, 4 road markings (follow the carriageway's fresh layer).
uniform int snow_mode = 0;
uniform float snow_from = 0.0;  // snow_mode 0: snow cover level where this surface starts to turn white

varying vec3 world_pos;

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = world_pos.xz;
	float dist = length(world_pos - CAMERA_POSITION_WORLD);
	// Two noise scales (patches of ~100 m and ~30 m), the second rotated so repeats never line up.
	float n_macro = texture(ground_noise, p / 800.0).r;
	float n_mid = texture(ground_noise, mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8)) * p / 210.0).r;
	float variation = (n_macro - 0.5) * 0.8 + (n_mid - 0.5) * 0.6;

	vec3 base = use_vertex_rgb ? srgb_to_linear(COLOR.rgb) : albedo_color;
	float green = 0.0;
	float forest = 0.0;  // dark green ground cover (forest, wood): less snow below the canopy
	if (use_vertex_rgb) {
		green = clamp((base.g - max(base.r, base.b)) * 8.0, 0.0, 1.0);
		forest = (1.0 - smoothstep(0.34, 0.39, COLOR.g)) * green;
		// Meadow patches: lusher, darker grass and drier, yellower grass.
		float dry = clamp(variation * 1.8 + 0.5, 0.0, 1.0);
		vec3 patches = mix(base * vec3(0.86, 1.0, 0.82), base * vec3(1.22, 1.1, 0.72), dry);
		base = mix(base, patches, green * macro_hue);
	}
	base *= 1.0 + macro_amount * variation;

	float rough = roughness_value;
	float lum_ratio = 1.0;
	vec3 n_ws = vec3(0.0, 1.0, 0.0);  // world normal; only written for textured surfaces
	if (use_texture) {
		vec2 uv = p / tile_size;
		vec2 uv2 = (rotate_second_scale ? mat2(vec2(0.6, -0.8), vec2(0.8, 0.6)) * p : p) / (tile_size * 3.7)
				+ vec2(0.37, 0.71);
		// Two scales blended by the noise: breaks up visible repetition.
		float w = smoothstep(0.3, 0.7, n_mid);
		vec3 tex = mix(texture(albedo_tex, uv).rgb, texture(albedo_tex, uv2).rgb, w * 0.7);
		// Detail ~1 on average, so the material/ground colour is kept: mostly the brightness
		// variation of the texture, with a little of its own hue.
		lum_ratio = dot(tex, vec3(0.3, 0.6, 0.1)) / dot(texture_mean, vec3(0.3, 0.6, 0.1));
		vec3 detail = clamp(mix(vec3(lum_ratio), tex / max(texture_mean, vec3(0.02)), 0.3), 0.0, 2.5);
		// Far away the texture's own repeats would show as a grid: fade its contrast, the noise
		// variation above remains.
		float far = smoothstep(40.0, 260.0, dist);
		base = clamp(base * mix(vec3(1.0), detail, detail_amount * (1.0 - 0.65 * far)), 0.0, 1.0);
		// Crevices are darker and rougher; patches from the noise (polished or damp spots).
		float tex_rough = texture_roughness - (lum_ratio - 1.0) * 0.05 + (n_mid - 0.5) * 0.12;
		rough = clamp(mix(rough, tex_rough, 0.7), 0.0, 1.0);
		vec3 nm = texture(normal_tex, uv).rgb * 2.0 - 1.0;
		n_ws = normalize(vec3(nm.x * normal_strength, 1.0, -nm.y * normal_strength));
	}
	if (use_vertex_rgb) {
		// Green ground cover follows the season (after the texture, whose own green would come
		// back otherwise): olive in autumn, dull brown-green in winter, fresh in spring. Lawns in
		// residential areas are only faintly green: any green tinge counts as plants.
		float veg = smoothstep(0.0, 0.04, base.g - max(base.r, base.b));
		float lum = dot(base, vec3(0.35, 0.45, 0.2));
		base = mix(base, lum * vec3(1.15, 1.04, 0.6), veg * season_autumn * 0.55);
		vec3 winter = mix(vec3(lum) * vec3(1.1, 1.0, 0.7), base, 0.2);
		base = mix(base, winter, veg * season_dormant * 0.85);
		base = mix(base, base * vec3(1.05, 1.12, 0.9), veg * season_spring);
	}
	float gutter = 0.0;  // kerbside edge of the carriageway (puddles collect here)
	float snow_edge = 0.0;  // carriageway edges, where snow lingers
	float n_fine = -1.0;  // fine noise, fetched by the edge code (reused for puddles and snow)
	float near_road = 0.0;  // ground: next to a carriageway (verge, where ploughed snow lands)
	float berm_t = 2.0;  // carriageway: < ~0.7 at its outer edge (where the berm lies)

	// Below bridges and in tunnels (cover map): dry, no snow, dark except for tunnel lamps. The
	// road mask leaves covered places out, so roads there skip the edge effects.
	vec4 covered = cover_at(world_pos);
	float under = under_cover(world_pos, covered);
	if (edge_mode != 0 && road_mask_rect.z > 0.0 && !(edge_mode == 2 && under > 0.5)) {
		vec2 muv = (p - road_mask_rect.xy) * road_mask_rect.zw;
		// Never sharper than the pixel footprint, so distant edges don't shimmer.
		float lod = log2(max(length(dFdx(p)), length(dFdy(p))) / road_mask_texel);
		vec2 near_mask = textureLod(road_mask, muv, max(lod, 0.6)).rg;  // ~1 m falloff
		vec2 wide_mask = textureLod(road_mask, muv, max(lod, 2.0)).rg;  // ~4 m falloff
		// Thresholds hold for the sharp levels only: fade the narrow bands out once the
		// prefiltered mask gets coarser than they are, the dusty grass a little later.
		float near_fade = 1.0 - smoothstep(1.5, 3.0, lod);
		float wide_fade = 1.0 - smoothstep(3.0, 4.5, lod);
		// Wobbly edges: fine noise plus the grain of the surface texture.
		n_fine = texture(ground_noise, p / 14.0).r;
		float wobble = (n_fine - 0.5) * 0.35 + (lum_ratio - 1.0) * 0.2;
		vec3 grit = verge_color * mix(1.0, lum_ratio, 0.4);
		if (edge_mode == 1) {
			// Gravel shoulder hugging the carriageway, a narrower worn strip along paths, and
			// a few metres of drier, dustier grass beyond.
			float shoulder = smoothstep(0.15, 0.3, near_mask.r + wobble * 0.6);
			float worn = smoothstep(0.25, 0.38, near_mask.g * 0.7 + wobble * 0.6) * 0.6;
			float dusty = smoothstep(0.02, 0.25, max(wide_mask.r, wide_mask.g * 0.4) + wobble * 0.3) * wide_fade;
			vec3 dried = mix(base, vec3(dot(base, vec3(0.4, 0.45, 0.15))) * vec3(1.15, 1.05, 0.85), 0.3);
			base = mix(base, dried, dusty * green);
			float bare = max(shoulder, worn) * near_fade;
			near_road = smoothstep(0.08, 0.35, near_mask.r + wobble * 0.5) * near_fade;
			base = mix(base, grit, bare);
			rough = mix(rough, 0.95, bare);
		} else {
			// Inside the carriageway the near mask is ~1 (also on narrow 3 m lanes) and drops
			// towards the edges. Along kerbs: a dark gutter; open edges: dust and grit.
			float edge = (1.0 - smoothstep(0.75, 0.97, near_mask.r + wobble * 0.2)) * near_fade;
			float kerbside = smoothstep(0.05, 0.3, wide_mask.g);
			base = mix(base, base * 0.72, edge * kerbside);
			gutter = edge * kerbside;
			snow_edge = edge;
			berm_t = mix(2.0, near_mask.r + wobble * 0.15, near_fade);
			base = mix(base, grit * 0.8, edge * (1.0 - kerbside) * 0.4);
			rough = mix(rough, 0.95, edge * 0.6);
		}
	}

	// Salt slush makes roads damp and dark, less glossy than rain; puddles only come from rain.
	float wetness = max(weather_wetness, weather_road_wet * salted * 0.75);
	if (wetness > 0.0 && wet_response > 0.0) {
		float wet = wetness * wet_response * (1.0 - under);
		// Water fills the pores: darker and much glossier (a salt film less so).
		base *= mix(1.0, 0.6, wet);
		rough = mix(rough, 0.2, max(weather_wetness, weather_road_wet * salted * 0.4) * wet_response * (1.0 - under));
		if (puddle_amount > 0.0 && use_texture && weather_wetness > 0.0 && under < 0.5) {
			// Puddles grow out of the low spots (fine noise) and the gutters as it gets wetter.
			float n_p = n_fine >= 0.0 ? n_fine : texture(ground_noise, p / 14.0).r;
			float level = n_p * 0.75 + n_mid * 0.25 + gutter * 0.3;
			float puddle = smoothstep(0.0, 0.03, level - (1.08 - 0.45 * weather_wetness)) * puddle_amount;
			base *= 1.0 - 0.2 * puddle;
			rough = mix(rough, 0.03, puddle);
			n_ws = normalize(mix(n_ws, vec3(0.0, 1.0, 0.0), puddle));
		}
	}
	if (weather_snow > 0.0 || weather_road_snow > 0.0) {
		// Patches from the fine noise (fetched by the edge code; else the mid-scale one, no extra fetch).
		float breakup = ((n_fine >= 0.0 ? n_fine : n_mid) - 0.5) * 0.5 + (n_macro - 0.5) * 0.3;
		// Only on surfaces facing up (face normal from derivatives; the tile's vertex normals
		// are not reliable for this): kerb sides and steep embankments stay dark.
		float up = abs(normalize(cross(dFdx(world_pos), dFdy(world_pos))).y);
		float s = 0.0;
		vec3 snow_col = vec3(0.8, 0.82, 0.86);
		if (snow_mode == 1) {
			// Thin cover: grass pokes through, slopes and the forest floor stay patchy longest;
			// the verges get the ploughed snow from the road.
			float cover = weather_snow * (1.0 + 0.6 * near_road) + breakup * 0.9 - (1.0 - up) * 1.5 - forest * 0.3;
			s = smoothstep(0.25, 0.5, cover) * mix(0.8, 1.0, weather_snow);
		} else if (snow_mode == 2) {
			// Cleared: only a fresh layer in heavy snowfall, broken up by the traffic.
			float layer = weather_road_snow * (1.0 + breakup);
			s = smoothstep(0.0, 0.5, layer) * 0.88;
			snow_col = vec3(0.64, 0.65, 0.68);  // trodden, grey
			// Ploughed snow piles up along the edges (a wider berm with more snow), and the salt
			// slush gathers just inside it.
			float there = smoothstep(0.0, 0.15, weather_snow);
			float b0 = mix(0.42, 0.6, weather_snow);
			float berm = (1.0 - smoothstep(b0 - 0.05, b0 + 0.03, berm_t)) * there;
			float slush = (1.0 - smoothstep(b0 + 0.02, b0 + 0.16, berm_t)) * (1.0 - berm) * there;
			base = mix(base, vec3(0.2, 0.19, 0.17), slush * 0.6);
			rough = mix(rough, 0.12, slush * weather_road_wet);
			n_ws = normalize(mix(n_ws, vec3(0.0, 1.0, 0.0), slush * 0.8));
			s = max(s, berm * (0.85 + 0.15 * breakup));
			snow_col = mix(snow_col, vec3(0.74, 0.75, 0.78), berm);  // piled up, grit and exhaust on it
		} else if (snow_mode == 3) {
			// Shovelled and trampled: patchy, greyish; a fresh layer while it snows hard.
			float cover = weather_snow * 0.7 + weather_road_snow * 0.5 + breakup * 1.2 - 0.35;
			s = smoothstep(0.05, 0.35, cover) * 0.9;
			snow_col = vec3(0.68, 0.69, 0.72);
		} else if (snow_mode == 4) {
			s = smoothstep(0.0, 0.5, weather_road_snow * (1.0 + breakup)) * 0.88;
			snow_col = vec3(0.64, 0.65, 0.68);
		} else {
			float cover = weather_snow - snow_from + breakup * 0.7 + snow_edge * 0.3;
			s = smoothstep(0.0, 0.25, cover);
		}
		s *= smoothstep(0.55, 0.85, up) * (1.0 - under);
		base = mix(base, snow_col * (0.93 + 0.07 * lum_ratio), s);
		rough = mix(rough, 0.7, s);
		n_ws = normalize(mix(n_ws, vec3(0.0, 1.0, 0.0), s * 0.7));
	}

	ALBEDO = base;
	ROUGHNESS = rough;
	if (use_texture) {
		NORMAL = normalize((VIEW_MATRIX * vec4(n_ws, 0.0)).xyz);
	}
	// Lit surfaces look like their own colour under warm light; a small floor keeps dark
	// asphalt from swallowing the light completely.
	EMISSION = (base * 0.8 + vec3(0.025)) * lamp_color * COLOR.a * lamp_strength * night_level;
	float tunnel = under * covered.g;
	AO = mix(1.0, 0.08, tunnel);
	AO_LIGHT_AFFECT = tunnel;
	EMISSION += (base * 0.8 + vec3(0.02)) * vec3(1.0, 0.93, 0.8) * covered.b * tunnel * 0.7;
}
