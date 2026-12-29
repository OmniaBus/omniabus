// The route line (world/route_line.gd): an amber band with arrowheads in driving direction. UV.x = -1..1
// across, UV.y = metres along the route. It fades in ahead of the bus and out at its far end.
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled;

global uniform float night_level;

uniform vec3 tint : source_color = vec3(1.0, 0.71, 0.15);
uniform float start_m = 0.0;
uniform float visible_m = 400.0;
uniform float spacing = 6.0;  // m between arrowheads

void fragment() {
	float x = abs(UV.x);
	float edge = 1.0 - smoothstep(0.7, 1.0, x);
	// A dark arrowhead across the band; far away the pattern is below a pixel and fades to its mean.
	float s = fract((UV.y + x * 0.35) / spacing) * spacing;
	float w = fwidth(UV.y);
	float head = smoothstep(0.0, 0.1 + w, s) * (1.0 - smoothstep(0.35, 0.45 + w, s));
	head = mix(head, 0.06, clamp(w / 0.6, 0.0, 1.0));
	float shown = smoothstep(start_m, start_m + 8.0, UV.y)
		* (1.0 - smoothstep(start_m + visible_m * 0.7, start_m + visible_m, UV.y));
	ALBEDO = tint * mix(1.0, 0.6, night_level) * mix(1.0, 0.35, head);
	ALPHA = 0.7 * edge * shown;
}
