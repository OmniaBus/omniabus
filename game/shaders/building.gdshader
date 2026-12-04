// Buildings: wall/roof colours from the tile (vertex colours, sRGB) on plaster and roof-tile
// textures, plus procedural facade detail: windows with frame, reveal, mullion and sill,
// a plinth at the bottom and a cornice under the eave.
// Per-building facade data comes in UV (see importer buildings.facade_uv):
//   u = storeys * 1000 + (ground height + 500), v = eave height (glTF V arrives as 1 - v).
// Window rows start at the ground floor, one per OSM storey; gables stay blank.
// Vertex colour alpha 0 marks shop-front walls: their ground floor gets shop windows with a
// sign band above, lit in the evening. At night a deterministic share of windows is lit.
shader_type spatial;
render_mode cull_back;

global uniform float night_level;
global uniform float weather_wetness;  // rain darkens walls a little and makes roofs glossy
global uniform float weather_snow;  // snow on roofs (flat ones first)

uniform float bay = 2.6;  // m between window axes
uniform float lit_share = 0.3;
uniform sampler2D plaster_color : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D plaster_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D plaster_roughness : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D roof_color : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D roof_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D roof_roughness : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;

const vec3 PLASTER_MEAN = vec3(0.68, 0.653, 0.63);
const vec3 ROOF_MEAN = vec3(0.182, 0.061, 0.028);

varying vec3 local_pos;  // chunk-local position (meshes are chunk-centred): small numbers, no jitter
varying vec2 facade;
varying flat vec3 face_normal;  // flat: no interpolation noise within a face

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

// Box mask with edges filtered by the pixel footprint `w`.
float band(float x, float a, float b, float w) {
	return clamp(smoothstep(a - w, a + w, x) - smoothstep(b - w, b + w, x), 0.0, 1.0);
}

// Integral from 0 to x of a pulse train that is 1 on [a, b] in every unit period (0 <= a <= b <= 1).
float pulse_integral(float x, float a, float b) {
	return floor(x) * (b - a) + clamp(fract(x) - a, 0.0, b - a);
}

// Pulse train [a, b] (period 1) box-filtered over the pixel footprint `w` (in periods, i.e.
// cycles per pixel along this axis). Exact coverage: crisp edges up close, the mean (b - a)
// once a pixel spans a whole period. Between ~0.2 and 0.5 cycles/pixel a box filter still
// lets the pattern alias, so it fades to the mean there. `x` should be the fract() of the
// pattern coordinate to keep the subtraction precise.
float pulse(float x, float a, float b, float w) {
	float hw = 0.5 * max(w, 1e-4);
	float p = (pulse_integral(x + hw, a, b) - pulse_integral(x - hw, a, b)) / (2.0 * hw);
	return mix(p, b - a, smoothstep(0.2, 0.5, w));
}

vec3 tangent_normal(vec3 nm, vec3 t, vec3 b, vec3 n, float strength) {
	return normalize(n + (t * nm.x - b * nm.y) * strength);
}

void vertex() {
	local_pos = VERTEX;
	facade = vec2(UV.x, 1.0 - UV.y);
	face_normal = NORMAL;
}

void fragment() {
	vec3 base_colour = srgb_to_linear(COLOR.rgb);
	// Face normal from the mesh: the game gives the building meshes flat normals at load
	// (tile_world._flatten_normals), so it is exact on every pixel of a face. It used to come
	// from screen-space derivatives of the position; those carry per-pixel noise on some GPUs
	// (black speckle on facades and shop fronts on an AMD Vega iGPU): the noise flipped the
	// snapped wall angle, and with it u = dot(local_pos, wt) up to 180 m from the chunk origin,
	// so the window grid jumped by decimetres from pixel to pixel. Grid and normals live in
	// object space like local_pos; only the lighting normal goes to view space through
	// MODEL_MATRIX (tiles are rotated against each other, so object space is not world space).
	vec3 n = normalize(face_normal);
	float storeys = max(floor(facade.x / 1000.0), 1.0);
	float ground = mod(facade.x, 1000.0) - 500.0;
	float eave = facade.y;
	float storey = max((eave - ground) / storeys, 2.4);
	float rel = local_pos.y - ground;
	vec3 albedo = base_colour;
	float rough = 0.9;
	float metal = 0.0;
	vec3 emission = vec3(0.0);
	vec3 n_ws = n;

	if (abs(n.y) < 0.3) {
		// ---- wall ----
		float wall_angle = round(degrees(atan(n.z, n.x)) * 4.0) / 4.0;
		vec3 wn = vec3(cos(radians(wall_angle)), 0.0, sin(radians(wall_angle)));
		vec3 wt = vec3(-wn.z, 0.0, wn.x);
		float u = dot(local_pos, wt);
		vec2 puv = vec2(u, local_pos.y) / 4.5;
		vec3 ptex = texture(plaster_color, puv).rgb;
		float plum = dot(ptex, vec3(0.3, 0.6, 0.1)) / dot(PLASTER_MEAN, vec3(0.3, 0.6, 0.1));
		albedo = base_colour * mix(1.0, plum, 0.35);
		rough = texture(plaster_roughness, puv).r;
		vec3 pn = texture(plaster_normal, puv).rgb * 2.0 - 1.0;
		n_ws = tangent_normal(pn, wt, vec3(0.0, 1.0, 0.0), wn, 0.35);

		// Plinth (bottom 0.6 m, darker and rougher) and cornice (band under the eave).
		float wy0 = fwidth(local_pos.y);
		float plinth = 1.0 - smoothstep(0.55 - wy0, 0.6 + wy0, rel);
		albedo = mix(albedo, albedo * 0.62, plinth);
		float cornice = band(local_pos.y, eave - 0.35, eave - 0.1, wy0);
		albedo = mix(albedo, min(base_colour * 1.25, vec3(1.0)), cornice);

		float row = floor(rel / storey);
		if (row >= 0.0 && row < storeys && local_pos.y < eave - 0.4) {
			// Windows are separable pulse trains along the wall (gx) and up (gy), each
			// box-filtered with its own footprint: at grazing angles gx compresses far more
			// than gy, so columns average out while the storey rows stay crisp.
			float gx = u / bay;
			float gy = rel / storey;
			float wx = fwidth(gx);
			float wy = fwidth(gy);
			float fx = fract(gx);
			float fy = fract(gy);
			bool shop = COLOR.a < 0.5 && row < 0.5;
			// Opening in grid units (x0, x1, y0, y1).
			vec4 o = shop ? vec4(0.05, 0.95, 0.10, 0.74) : vec4(0.30, 0.70, 0.32, 0.80);
			float frame_w = shop ? 0.012 : 0.03;
			float opening = pulse(fx, o.x, o.y, wx) * pulse(fy, o.z, o.w, wy);
			float glass_x = pulse(fx, o.x + frame_w, o.y - frame_w, wx);
			// Mullion for ordinary windows (inside the glass), narrow posts for shop fronts.
			glass_x = shop ? glass_x * (1.0 - pulse(fract(gx * 3.0), 0.0, 0.02, wx * 3.0))
				: max(glass_x - pulse(fx, 0.495, 0.505, wx), 0.0);
			float glass = glass_x * pulse(fy, o.z + frame_w * 1.6, o.w - frame_w * 1.6, wy);
			float frame = max(opening - glass, 0.0);
			// Sill below the opening and its shadow on the wall below the sill.
			float sill_x = shop ? 0.0 : pulse(fx, o.x - 0.03, o.y + 0.03, wx);
			float sill = sill_x * pulse(fy, o.z - 0.045, o.z, wy);
			float sill_shadow = sill_x * pulse(fy, o.z - 0.09, o.z - 0.045, wy);
			// Reveal shadow: the glass sits back in the wall; top and one side darker. These
			// ramps are narrow, so they fade to their mean over the glass before they can alias.
			float reveal = smoothstep(o.w - frame_w - 0.07, o.w - frame_w, fy) * 0.5
				+ (1.0 - smoothstep(o.x + frame_w, o.x + frame_w + 0.05, fx)) * 0.3;
			reveal = mix(reveal, shop ? 0.03 : 0.045, smoothstep(0.03, 0.1, max(wx, wy)));

			if (shop) {
				float sign_band = pulse(fy, 0.80, 0.94, wy);
				float pick = hash(vec2(ground * 1.3, eave * 1.7));
				vec3 sign_colour = pick < 0.25 ? vec3(0.55, 0.06, 0.05) : pick < 0.5 ? vec3(0.05, 0.18, 0.45)
					: pick < 0.75 ? vec3(0.08, 0.32, 0.12) : vec3(0.85, 0.85, 0.82);
				albedo = mix(albedo, sign_colour, sign_band);
			}
			vec3 frame_colour = shop ? vec3(0.12, 0.12, 0.13) : vec3(0.85, 0.85, 0.83);
			vec3 glass_colour = mix(vec3(0.05, 0.06, 0.07), vec3(0.02, 0.025, 0.03), reveal);

			// Area-weighted mix of disjoint parts: stays the true average when filtered.
			albedo = albedo * (1.0 - opening - sill - 0.45 * sill_shadow)
				+ frame_colour * frame + glass_colour * glass + vec3(0.75, 0.74, 0.72) * sill;
			// Glass reflections are view dependent and sub-pixel glass would sparkle: keep
			// them only while windows are a few pixels wide.
			float shiny = glass * (1.0 - smoothstep(0.18, 0.45, max(wx, wy)));
			rough = mix(rough, 0.08, shiny);
			metal = 0.3 * shiny;
			n_ws = normalize(mix(n_ws, wn, opening));

			// Lit windows are picked per window; once a pixel covers several windows the
			// pick would flicker, so blend to the average light.
			float h = hash(vec2(floor(gx), row) + vec2(ground * 3.1, eave * 1.7));
			vec3 lit = shop ? vec3(1.0, 0.86, 0.66) * 0.5
				: (h < lit_share)
				? mix(vec3(1.0, 0.75, 0.45), vec3(0.85, 0.9, 1.0), step(0.8 * lit_share, h)) * (0.45 + 0.35 * fract(h * 17.0))
				: vec3(0.0);
			vec3 average_lit = shop ? lit : vec3(0.95, 0.78, 0.55) * 0.6 * lit_share;
			emission = mix(lit, average_lit, smoothstep(0.15, 0.4, max(wx, wy))) * glass * night_level;
		}
	} else if (n.y < 0.97) {
		// ---- pitched roof: tiles running down the slope ----
		vec2 down = normalize(n.xz);
		vec2 across = vec2(-down.y, down.x);
		vec2 ruv = vec2(dot(local_pos.xz, across), dot(local_pos.xz, down) / max(n.y, 0.3)) / 2.0;
		vec3 rtex = texture(roof_color, ruv).rgb;
		float rl = dot(rtex, vec3(0.3, 0.6, 0.1)) / dot(ROOF_MEAN, vec3(0.3, 0.6, 0.1));
		albedo = base_colour * clamp(mix(vec3(rl), rtex / ROOF_MEAN, 0.25), 0.0, 2.0);
		rough = texture(roof_roughness, ruv).r;
		vec3 rn = texture(roof_normal, ruv).rgb * 2.0 - 1.0;
		vec3 t3 = vec3(across.x, 0.0, across.y);
		vec3 b3 = normalize(cross(n, t3));
		n_ws = tangent_normal(rn, t3, -b3, n, 0.9);
	} else {
		// ---- flat roof: gravel/bitumen ----
		vec2 fuv = local_pos.xz / 3.0;
		float g = dot(texture(plaster_color, fuv * 2.3).rgb, vec3(0.33)) / 0.65;
		albedo = base_colour * mix(1.0, g, 0.5);
		rough = 0.95;
	}
	if (weather_wetness > 0.0) {
		bool wall = abs(n.y) < 0.3;
		albedo *= 1.0 - weather_wetness * (wall ? 0.12 : 0.3);
		rough = mix(rough, wall ? rough : 0.25, weather_wetness);
	}
	if (weather_snow > 0.0 && n.y > 0.3) {
		// Steeper roofs shed snow.
		float hold = smoothstep(0.3, 0.75, n.y);
		float s = smoothstep(0.0, 0.2, weather_snow * hold - 0.08);
		albedo = mix(albedo, vec3(0.8, 0.82, 0.86), s);
		rough = mix(rough, 0.7, s);
		n_ws = normalize(mix(n_ws, n, s));
	}
	ALBEDO = albedo;
	ROUGHNESS = rough;
	METALLIC = metal;
	EMISSION = emission;
	NORMAL = normalize((VIEW_MATRIX * MODEL_MATRIX * vec4(n_ws, 0.0)).xyz);  // n_ws is in object space
}
