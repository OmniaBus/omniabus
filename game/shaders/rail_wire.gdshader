// Overhead wires (contact wire, messenger, droppers, span wires; rail_mesher.h layer rail_wires).
// Each wire is a ribbon of two vertices per point at the wire centre; NORMAL carries the wire
// direction, UV = (side -1/+1, real radius). The ribbon turns to the camera and is widened to at
// least ~1.4 px, with its alpha scaled by the real width it covers: a 12 mm wire stays a thin,
// faint line far away instead of breaking up into flickering dashes.
shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;

global uniform float night_level;

uniform vec3 day_color : source_color = vec3(0.10, 0.10, 0.09);
uniform vec3 night_color : source_color = vec3(0.015, 0.015, 0.02);
uniform float min_half_pixels = 0.7;  // half width in pixels at least

varying float coverage;

void vertex() {
	vec3 centre = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 dir = normalize((MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 side = cross(dir, normalize(-centre));
	float len = length(side);
	side = len > 1e-4 ? side / len : vec3(1.0, 0.0, 0.0);
	// Pixels per metre across the wire there: project a 1 m step sideways.
	vec4 c0 = PROJECTION_MATRIX * vec4(centre, 1.0);
	vec4 c1 = PROJECTION_MATRIX * vec4(centre + side, 1.0);
	float px_per_m = length((c1.xy / c1.w - c0.xy / c0.w) * 0.5 * VIEWPORT_SIZE);
	float radius = UV.y;
	float half_width = max(radius, min_half_pixels / max(px_per_m, 1e-6));
	coverage = radius / half_width;
	vec3 p = centre + side * UV.x * half_width;
	POSITION = PROJECTION_MATRIX * vec4(p, 1.0);
}

void fragment() {
	ALBEDO = mix(day_color, night_color, night_level);
	ALPHA = clamp(coverage, 0.0, 1.0);
}
