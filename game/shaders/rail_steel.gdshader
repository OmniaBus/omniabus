// Rails on sleepers (rail_mesher.h layer rail_rails): UV.x is 1 on the running surface, 0 on
// the rusty sides, web and foot.
shader_type spatial;
render_mode cull_back;

global uniform float weather_wetness;

uniform vec3 rust : source_color = vec3(0.27, 0.17, 0.11);
uniform vec3 steel : source_color = vec3(0.62, 0.62, 0.63);

void fragment() {
	float top = clamp(UV.x, 0.0, 1.0);
	ALBEDO = mix(rust, steel, top) * (1.0 - 0.25 * weather_wetness * (1.0 - top));
	METALLIC = mix(0.15, 0.6, top);
	ROUGHNESS = mix(0.85, 0.35, top) * (1.0 - 0.35 * weather_wetness);
}
