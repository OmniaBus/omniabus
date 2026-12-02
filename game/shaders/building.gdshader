// Buildings: wall/roof colours from the tile (vertex colours, sRGB) plus procedural windows.
// Per-building facade data comes in UV (see importer buildings.facade_uv):
//   u = storeys * 1000 + (ground height + 500), v = eave height (glTF V arrives as 1 - v).
// Window rows start at the ground floor, one per OSM storey; gables (above the eave) stay
// blank. At night a deterministic share of the windows is lit.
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
		float mask_x = smoothstep(0.28 - wx, 0.28 + wx, fx) - smoothstep(0.72 - wx, 0.72 + wx, fx);
		float mask_y = smoothstep(0.30 - wy, 0.30 + wy, fy) - smoothstep(0.80 - wy, 0.80 + wy, fy);
		const float COVERAGE = 0.44 * 0.50;  // share of the facade that is glass
		float fade = smoothstep(0.18, 0.45, max(wx, wy));
		float glass = mix(clamp(mask_x * mask_y, 0.0, 1.0), COVERAGE, fade);
		ALBEDO = mix(base_colour, vec3(0.04, 0.05, 0.06), glass);
		ROUGHNESS = mix(0.9, 0.15, glass);
		float h = hash(vec2(floor(gx), row) + vec2(ground * 3.1, eave * 1.7));
		vec3 lit = (h < lit_share)
			? mix(vec3(1.0, 0.75, 0.45), vec3(0.85, 0.9, 1.0), step(0.8 * lit_share, h)) * (0.45 + 0.35 * fract(h * 17.0))
			: vec3(0.0);
		vec3 average_lit = vec3(0.95, 0.78, 0.55) * 0.6 * lit_share;
		EMISSION = mix(lit * clamp(mask_x * mask_y, 0.0, 1.0), average_lit * COVERAGE, fade) * night_level;
	}
}
