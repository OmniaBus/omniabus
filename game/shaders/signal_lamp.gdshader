// Lenses of traffic-light heads (world/objects/object_layer.gd). Vertex colour = which lamp of
// the head (r red, g amber, b green); INSTANCE_CUSTOM.rgb = which lamps are lit (red, amber,
// green), set per head by world/objects/traffic_signals.gd. UV picks the lens mask in the sign
// atlas (a disc, or the pedestrian figures). Lit lamps glow by day and by night.
shader_type spatial;

uniform sampler2D atlas : source_color, filter_linear_mipmap, repeat_disable;
uniform float grid = 8.0;
uniform float day_energy = 9.0;
uniform float night_energy = 3.0;
global uniform float night_level;

varying vec3 slot;
varying float lit;
varying vec2 mask_uv;

void vertex() {
	slot = COLOR.rgb;
	lit = dot(COLOR.rgb, INSTANCE_CUSTOM.rgb);
	mask_uv = UV;
}

void fragment() {
	float mask = texture(atlas, mask_uv).a;
	vec3 colour = slot.r * vec3(1.0, 0.06, 0.02) + slot.g * vec3(1.0, 0.5, 0.0) + slot.b * vec3(0.1, 1.0, 0.6);
	ALBEDO = mix(vec3(0.02), colour * 0.12, mask);
	ROUGHNESS = 0.15;
	SPECULAR = 0.7;
	EMISSION = colour * mask * lit * mix(day_energy, night_energy, night_level);
}
