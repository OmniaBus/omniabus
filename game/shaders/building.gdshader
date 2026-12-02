// Buildings: wall/roof colours from the tile (vertex colours, sRGB) plus procedural windows.
// Per-building facade data comes in UV (see importer buildings.facade_uv):
//   u = storeys * 1000 + (ground height + 500), v = eave height (glTF V arrives as 1 - v).
// Window rows start at the ground floor, one per OSM storey; gables (above the eave) stay
// blank. At night a deterministic share of the windows is lit.
// Vertex colour alpha 0 marks shop-front walls: their ground floor gets shop windows with a
// sign band above, brightly lit in the evening.
shader_type spatial;
render_mode cull_back;

global uniform float night_level;

uniform float bay = 2.6;  // m between window axes
uniform float lit_share = 0.3;

varying vec3 local_pos;  // chunk-local position (meshes are chunk-centred): small numbers, no jitter
varying vec2 facade;

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void vertex() {
	local_pos = VERTEX;
	facade = vec2(UV.x, 1.0 - UV.y);
}

void fragment() {
	vec3 base_colour = srgb_to_linear(COLOR.rgb);
	ALBEDO = base_colour;
	ROUGHNESS = 0.9;

	// Wall direction from the geometry (derivatives of the chunk-local position), snapped to
	// 0.25 deg so derivative noise cannot shift the window grid. (Godot shaders allow no
	// early `return` in fragment(), hence the nested conditions.)
	vec3 n = normalize(cross(dFdy(local_pos), dFdx(local_pos)));
	float storeys = max(floor(facade.x / 1000.0), 1.0);
	float ground = mod(facade.x, 1000.0) - 500.0;
	float eave = facade.y;
	float storey = max((eave - ground) / storeys, 2.4);
	float rel = local_pos.y - ground;
	float row = floor(rel / storey);
	bool on_wall = abs(n.y) < 0.3;
	bool in_storeys = row >= 0.0 && row < storeys && local_pos.y < eave - 0.2;
	if (on_wall && in_storeys) {
		float wall_angle = round(degrees(atan(n.z, n.x)) * 4.0) / 4.0;
		vec2 tangent = vec2(-sin(radians(wall_angle)), cos(radians(wall_angle)));
		float gx = dot(local_pos.xz, tangent) / bay;  // window grid coordinates (continuous)
		float gy = rel / storey;
		// Pixel footprint of the grid: filter window edges with it, and fade the whole pattern
		// to its average once a window covers only a few pixels (prevents shimmering).
		float wx = fwidth(gx);
		float wy = fwidth(gy);
		float fx = fract(gx);
		float fy = fract(gy);
		bool shop = COLOR.a < 0.5 && row < 0.5;
		// Window opening in grid units: regular windows, or wide shop windows with narrow
		// mullions and a sign band above them.
		vec4 opening = shop ? vec4(0.05, 0.95, 0.10, 0.74) : vec4(0.28, 0.72, 0.30, 0.80);
		float mask_x = smoothstep(opening.x - wx, opening.x + wx, fx) - smoothstep(opening.y - wx, opening.y + wx, fx);
		float mask_y = smoothstep(opening.z - wy, opening.z + wy, fy) - smoothstep(opening.w - wy, opening.w + wy, fy);
		float COVERAGE = (opening.y - opening.x) * (opening.w - opening.z);  // share of glass
		float fade = smoothstep(0.18, 0.45, max(wx, wy));
		float glass = mix(clamp(mask_x * mask_y, 0.0, 1.0), COVERAGE, fade);
		ALBEDO = mix(base_colour, vec3(0.04, 0.05, 0.06), glass);
		ROUGHNESS = mix(0.9, 0.15, glass);
		if (shop) {
			// Sign band: one colour per building, from a small palette.
			float sign_band = smoothstep(0.80 - wy, 0.80 + wy, fy) - smoothstep(0.94 - wy, 0.94 + wy, fy);
			float pick = hash(vec2(ground * 1.3, eave * 2.9));
			vec3 sign_colour = pick < 0.25 ? vec3(0.55, 0.06, 0.05) : pick < 0.5 ? vec3(0.05, 0.18, 0.45)
				: pick < 0.75 ? vec3(0.08, 0.32, 0.12) : vec3(0.85, 0.85, 0.82);
			base_colour = mix(base_colour, sign_colour, sign_band * (1.0 - smoothstep(0.18, 0.45, wy)));
			ALBEDO = mix(base_colour, vec3(0.04, 0.05, 0.06), glass);
		}
		float h = hash(vec2(floor(gx), row) + vec2(ground * 3.1, eave * 1.7));
		vec3 lit = shop ? vec3(1.0, 0.86, 0.66) * 0.5
			: (h < lit_share)
			? mix(vec3(1.0, 0.75, 0.45), vec3(0.85, 0.9, 1.0), step(0.8 * lit_share, h)) * (0.45 + 0.35 * fract(h * 17.0))
			: vec3(0.0);
		vec3 average_lit = vec3(0.95, 0.78, 0.55) * 0.6 * lit_share;
		EMISSION = mix(lit * clamp(mask_x * mask_y, 0.0, 1.0), average_lit * COVERAGE, fade) * night_level;
	}
}
