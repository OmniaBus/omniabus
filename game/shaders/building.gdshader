// Buildings: wall/roof colours from the tile (vertex colours, sRGB) plus procedural windows
// on walls, laid out from the world position (3 m storeys, 2.6 m window rhythm).
// At night a deterministic share of the windows is lit.
shader_type spatial;
render_mode cull_back;

global uniform float night_level;

uniform float storey = 3.0;
uniform float bay = 2.6;
uniform float lit_share = 0.3;

varying vec3 local_pos;  // chunk-local position (meshes are chunk-centred): small numbers, no jitter

vec3 srgb_to_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453);
}

void vertex() {
	local_pos = VERTEX;
}

void fragment() {
	// Wall direction from the geometry itself (screen-space derivatives of the chunk-local
	// position), with the wall angle snapped to 0.25 deg so derivative noise cannot shift the
	// window grid. Vertex normals are not used: they proved unreliable after import.
	vec3 world_pos = local_pos;
	vec3 world_normal = normalize(cross(dFdy(local_pos), dFdx(local_pos)));
	float wall_angle = round(degrees(atan(world_normal.z, world_normal.x)) * 4.0) / 4.0;
	if (abs(world_normal.y) < 0.3) {
		world_normal = vec3(cos(radians(wall_angle)), 0.0, sin(radians(wall_angle)));
	}
	vec3 base = srgb_to_linear(COLOR.rgb);
	ALBEDO = base;
	ROUGHNESS = 0.9;
	if (abs(world_normal.y) < 0.01) {
		vec2 tangent = normalize(vec2(-world_normal.z, world_normal.x));
		float u = dot(world_pos.xz, tangent);
		float fx = fract(u / bay);
		float fy = fract(world_pos.y / storey);
		if (fx > 0.28 && fx < 0.72 && fy > 0.32 && fy < 0.80) {
			ALBEDO = vec3(0.04, 0.05, 0.06);
			ROUGHNESS = 0.15;
			METALLIC = 0.2;
			vec2 cell = vec2(floor(u / bay), floor(world_pos.y / storey));
			float h = hash(cell + floor(world_normal.xz * 7.0));
			if (h < lit_share) {
				EMISSION = mix(vec3(1.0, 0.75, 0.45), vec3(0.85, 0.9, 1.0), step(0.8 * lit_share, h))
					* (0.45 + 0.35 * fract(h * 17.0)) * night_level;
			}
		}
	}
}
