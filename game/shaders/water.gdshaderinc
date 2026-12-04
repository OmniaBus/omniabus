// Water surfaces of the tile water part (format 0.8): lakes, rivers, ponds and stream strips
// meshed by the C++ WaterBuilder. Three variants (like the tree crowns: separate shaders, not
// uniform branches; costs measured with tools/water_perf.sh on the UHD 630, docs/graphics-settings.md):
//   water.gdshader         #define SSR: transparent; screen-space reflections of the shore,
//                          refraction from the screen texture, depth tint and shore fade from the
//                          depth buffer (water_quality 1-2; +13-20 ms with MSAA 4x on the UHD 630)
//   water_opaque.gdshader  #define OPAQUE: lakes and rivers as an opaque murky surface with the
//                          sky reflection (water_quality 0; free: it hides the riverbed)
//   water_simple.gdshader  transparent without screen or depth texture: stream strips
// All: fresnel, two layers of normal-mapped waves driven by the global `wind` (calm water is a
// mirror, wind roughens it), flow along the river (two-phase flow map from the vertex colour),
// rain ripples (`weather_rain`), sun and street light highlights from Godot's lights (no shadows
// received: they cost ~3 ms), ice on ponds in a cold spell (`water_ice`, snow on top). Below a
// bridge deck (cover map, shaders/cover.gdshaderinc) there are no rain ripples or snow, and the
// water gets less sky light and no sun glint.
// Vertex colour (WaterBuilder): rg = flow velocity x/z in the tile frame (v / FLOW_SCALE + 0.5),
// b = 1 for water that may freeze, a = 0 on the banks of strips. UV.y = metres along a strip.

render_mode blend_mix, cull_back, specular_schlick_ggx, shadows_disabled;

global uniform float night_level;
global uniform float weather_rain;  // 0 dry .. 1 heavy rain
global uniform float weather_snow;  // snow cover (snow on ice)
global uniform float water_ice;  // 0 open water .. 1 ponds frozen solid
global uniform vec4 wind;  // xy = direction (world x/z), z = mean speed, w = speed incl. gust (m/s)

#include "res://shaders/cover.gdshaderinc"

uniform sampler2D wave_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D ice_noise : hint_default_white, filter_linear_mipmap, repeat_enable;
#ifdef SSR
// Reading depth alone cost 2-4 ms with MSAA (resolve): only the SSR variant uses it.
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear;  // no mipmaps: generating them cost ms
uniform int ssr_steps : hint_range(4, 64) = 16;
#endif
uniform vec3 deep_colour : source_color = vec3(0.2, 0.26, 0.21);  // scattered light, deep water
uniform vec3 shallow_colour : source_color = vec3(0.28, 0.31, 0.22);
uniform vec3 absorption = vec3(0.6, 0.3, 0.32);  // per metre of path (red fades first)
uniform float turbidity = 0.8;  // 0 clear .. 1 opaque within a metre (the Danube is murky)
uniform float shore_fade = 0.5;  // m of water path over which the edge fades in
uniform bool strip = false;  // stream strips: no depth fade (they float a few cm above the bed)
uniform float strip_opacity = 0.8;
uniform float view_bias = 0.0;  // fraction of the distance strips move towards the camera
uniform float flow_scale = 8.0;  // = WaterBuilder FLOW_SCALE

const float WAVE_SCALE_A = 1.0 / 9.0;  // normal map repeats per metre
const float WAVE_SCALE_B = 1.0 / 23.0;
const float FLOW_PERIOD = 2.0;  // s per flow map phase

varying vec3 v_world;
varying vec2 v_flow;  // m/s in world x/z

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 f = (COLOR.rg - 0.5) * flow_scale;
	v_flow = (MODEL_MATRIX * vec4(f.x, 0.0, f.y, 0.0)).xz;
	// Strips: pulled towards the camera a little (no z-fighting with coarser terrain LODs). Once
	// a shader writes POSITION, Godot no longer computes it: write it for every vertex.
	vec4 view = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	view.xyz *= 1.0 - view_bias;
	POSITION = PROJECTION_MATRIX * view;
}

// Tangent-space slope (dh/dx, dh/dz) of the normal map at world position p (metres).
vec2 slope(vec2 p) {
	vec2 n = texture(wave_normal, p).xy * 2.0 - 1.0;
	return vec2(n.x, -n.y);
}

// Rain: rings spreading from random points, one per cell and period; returns a slope.
vec2 ripples(vec2 p, float t) {
	vec2 cell = floor(p);
	vec2 f = fract(p) - 0.5;
	vec2 h = fract(sin(vec2(dot(cell, vec2(127.1, 311.7)), dot(cell, vec2(269.5, 183.3)))) * 43758.5453);
	float age = fract(t * 1.3 + h.x);
	vec2 d = f - (h - 0.5) * 0.5;
	float r = length(d) + 1e-4;
	float ring = r - age * 0.45;
	float wave = sin(ring * 55.0) * exp(-ring * ring * 900.0) * (1.0 - age);
	return d / r * wave;
}

#ifdef SSR
// Linear distance (view space, metres) of the opaque scene at uv.
float scene_distance(vec2 uv, mat4 inv_proj) {
	float depth = textureLod(depth_tex, uv, 0.0).r;
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, depth, 1.0);
	return -v.z / v.w;
}

// Marches the reflected ray in view space with growing steps; rgb = scene colour at the hit,
// a = confidence (0: no hit, fall back to the sky reflection).
vec4 reflect_screen(vec3 origin, vec3 dir, mat4 proj, mat4 inv_proj) {
	float step_len = 1.0;  // 16 steps reach ~1.3 km, 28 steps further with finer steps near
	vec3 p = origin;
	vec3 prev = origin;
	for (int i = 0; i < ssr_steps; i++) {
		prev = p;
		p += dir * step_len;
		step_len *= ssr_steps > 20 ? 1.28 : 1.5;
		vec4 clip = proj * vec4(p, 1.0);
		if (clip.w <= 0.0) {
			break;
		}
		vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
		if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
			break;
		}
		float scene = scene_distance(uv, inv_proj);
		float ray = -p.z;
		if (ray > scene && ray - scene < step_len * 1.5 + 2.0) {
			// Refine between the last two points.
			vec3 a = prev;
			vec3 b = p;
			for (int k = 0; k < 3; k++) {
				vec3 m = (a + b) * 0.5;
				vec4 c = proj * vec4(m, 1.0);
				vec2 muv = c.xy / c.w * 0.5 + 0.5;
				if (-m.z > scene_distance(muv, inv_proj)) {
					b = m;
				} else {
					a = m;
				}
			}
			vec4 c = proj * vec4(b, 1.0);
			uv = c.xy / c.w * 0.5 + 0.5;
			if (textureLod(depth_tex, uv, 0.0).r <= 1e-6) {
				break;  // the sky (reversed Z: far plane at 0)
			}
			vec2 edge = smoothstep(vec2(0.0), vec2(0.08), uv) * (1.0 - smoothstep(vec2(0.92), vec2(1.0), uv));
			float fade = edge.x * edge.y * (1.0 - smoothstep(0.75, 1.0, float(i) / float(ssr_steps)));
			return vec4(textureLod(screen_tex, uv, 0.0).rgb, fade);
		}
	}
	return vec4(0.0);
}
#endif

void fragment() {
	vec2 p = v_world.xz;
	float t = TIME;
	vec4 covered = cover_at(v_world);
	float under = under_cover(v_world, covered);
	vec2 wdir = length(wind.xy) > 0.01 ? normalize(wind.xy) : vec2(1.0, 0.0);
	float gust = wind.w;
	// Calm water is nearly a mirror; at ~8 m/s the waves are fully developed.
	float rough = smoothstep(0.3, 8.0, gust);
	vec2 s = vec2(0.0);
	// Wind waves: two layers drifting downwind at different speeds and angles.
	vec2 drift = wdir * t * (0.15 + 0.35 * rough);
	vec2 across = vec2(-wdir.y, wdir.x);
	s += slope(p * WAVE_SCALE_A - drift * WAVE_SCALE_A * 3.0) * 0.6;
	s += slope(p * WAVE_SCALE_B + across * 0.13 - drift * WAVE_SCALE_B * 2.0) * 0.25;
	float speed = length(v_flow);
	if (speed > 0.02) {
		// Flow map: two phases of the texture moved along the flow, cross-faded.
		float ph0 = fract(t / FLOW_PERIOD);
		float ph1 = fract(t / FLOW_PERIOD + 0.5);
		float w = abs(1.0 - 2.0 * ph0);
		vec2 q = p * 0.31;
		vec2 f0 = slope(q - v_flow * ph0 * FLOW_PERIOD * 0.31);
		vec2 f1 = slope(q + vec2(0.37, 0.71) - v_flow * ph1 * FLOW_PERIOD * 0.31);
		float k = smoothstep(0.02, 0.6, speed);
		s = mix(s, mix(f1, f0, w) * 1.1 + s * 0.3, k);
	}
	s *= mix(0.3, 0.8, rough) + (strip ? 0.25 : 0.0);
	// Distant water: smoother (the normal map's mip levels average out, keep some sparkle).
	float dist = length(VERTEX);
	s *= mix(1.0, 0.5, smoothstep(150.0, 900.0, dist));
	if (weather_rain > 0.01) {
		float fade = (1.0 - smoothstep(20.0, 70.0, dist)) * weather_rain * (1.0 - under);
		if (fade > 0.0) {
			vec2 r = ripples(p * 2.3, t) + ripples(p * 3.1 + 17.0, t * 1.17 + 0.4);
			s += r * 0.35 * fade;
		}
	}
	vec3 n_world = normalize(vec3(-s.x, 1.0, -s.y));

	// Ice on ponds after a cold spell: whiter, rough, opaque; snow on it in a snowy winter.
	float ice = 0.0;
	if (COLOR.b > 0.5 && water_ice > 0.05) {  // ponds only; skips the noise fetch elsewhere
		ice = smoothstep(0.25, 0.65, water_ice + (texture(ice_noise, p * 0.05).r - 0.5) * 0.4);
	}

	vec3 n_view = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
	vec3 n_flat = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	float ndv = clamp(dot(n_view, VIEW), 0.0, 1.0);
	float fresnel = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);

	// Water path through to the opaque scene behind (metres); without the depth buffer: deep.
#ifdef SSR
	float depth = texture(depth_tex, SCREEN_UV).r;
	vec4 behind = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	float path = max(-behind.z / behind.w + VERTEX.z, 0.0);
#else
	float path = 3.0;
#endif
	vec3 transmit = exp(-absorption * path * (1.0 + 4.0 * turbidity));
	float murk = 1.0 - exp(-path * turbidity * 2.0);
	vec3 scatter = mix(shallow_colour, deep_colour, murk);
	scatter *= 1.0 - 0.85 * night_level;
	float edge = strip ? smoothstep(0.0, 0.7, COLOR.a) : smoothstep(0.0, shore_fade, path);

	ROUGHNESS = mix(0.03, 0.09, rough);
	SPECULAR = 0.5;
	METALLIC = 0.0;
	NORMAL = n_view;
#ifdef SSR
	// Refraction: the scene behind, shifted by the waves, dimmed by the water path.
	vec2 ruv = clamp(SCREEN_UV + s * 0.04 * edge, vec2(0.0), vec2(1.0));
	if (texture(depth_tex, ruv).r > depth) {
		ruv = SCREEN_UV;  // the shifted sample lies in front of the water: no refraction there
	}
	vec3 refracted = textureLod(screen_tex, ruv, 0.0).rgb * transmit;
	if (strip) {
		refracted *= 1.0 - strip_opacity * 0.6;
	}
	vec3 rdir = reflect(-VIEW, n_view);
	vec4 hit = vec4(0.0);
	// Only where the reflection is strong enough to see (grazing views); looking down, the
	// sky reflection alone is enough and the march would cost the most (water fills the screen).
	if (rdir.z < 0.2 && fresnel > 0.06) {
		hit = reflect_screen(VERTEX, normalize(rdir), PROJECTION_MATRIX, INV_PROJECTION_MATRIX);
		hit.a *= smoothstep(0.2, -0.1, rdir.z) * smoothstep(0.06, 0.1, fresnel);
	}
	ALBEDO = scatter * (1.0 - transmit.g) * (1.0 - fresnel);
	EMISSION = refracted * (1.0 - fresnel) + hit.rgb * fresnel * hit.a;
	// Where the shore is reflected, the sky reflection (and the sun glint) is hidden behind it.
	SPECULAR = 0.5 * (1.0 - hit.a);
	ALPHA = edge;
#else
	ALBEDO = scatter;
#ifndef OPAQUE
	float opacity = strip ? strip_opacity : 1.0 - dot(transmit, vec3(0.333));
	ALPHA = max(opacity, fresnel) * edge;
#endif
#endif
	if (ice > 0.0) {
		float snow = smoothstep(0.1, 0.6, weather_snow) * (1.0 - under);
		vec3 ice_col = mix(vec3(0.55, 0.62, 0.66), vec3(0.85, 0.88, 0.9), snow) * (1.0 - 0.8 * night_level);
		ALBEDO = mix(ALBEDO, ice_col, ice);
		ROUGHNESS = mix(ROUGHNESS, mix(0.25, 0.9, snow), ice);
		NORMAL = normalize(mix(NORMAL, n_flat, ice * 0.85));
#ifdef SSR
		EMISSION *= 1.0 - ice;
		SPECULAR = mix(SPECULAR, 0.5, ice);
#endif
#ifndef OPAQUE
		ALPHA = mix(ALPHA, edge, ice);
#endif
	}
	// Below a deck: less sky light and reflection, no sun glint (water receives no shadows).
	AO = mix(1.0, mix(0.35, 0.08, covered.g), under);
	AO_LIGHT_AFFECT = 0.8 * under;
}
