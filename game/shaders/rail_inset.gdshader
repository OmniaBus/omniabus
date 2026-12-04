// Flush track parts lying on the road surface (rail_mesher.h): grooved rails of embedded tram
// track and crossings (`mode` 0, UV.x 0 at the rail's inner edge .. 1 at its outer edge) and
// level-crossing panels (`mode` 1, UV = lateral m, chainage m). The geometry sits 3 mm above
// the road; on top every vertex moves towards the camera along its view ray (same pixel, closer
// depth), so the road never shows through at a distance and nothing fights with it.
shader_type spatial;
render_mode cull_back;

global uniform float weather_wetness;
global uniform float weather_snow;

uniform int mode = 0;
uniform float bias = 0.02;  // m towards the camera
uniform float bias_per_m = 0.0015;  // plus this per m of distance (depth precision falls off)
uniform vec3 steel : source_color = vec3(0.56, 0.56, 0.57);
uniform vec3 groove : source_color = vec3(0.05, 0.045, 0.04);
uniform vec3 panel : source_color = vec3(0.30, 0.30, 0.29);
uniform vec3 seam : source_color = vec3(0.12, 0.12, 0.12);
uniform float panel_length = 1.2;  // m along the track

// Grooved rail across its width (m from the inner edge): guard lip, groove, head (rail_mesher.h).
const float LIP = 0.015;
const float GROOVE = 0.042;
const float WIDTH = 0.112;

varying float dist;

void vertex() {
	vec3 vp = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	dist = length(vp);
	vp -= vp / max(dist, 1e-3) * min(bias + bias_per_m * dist, 0.5 * dist);
	POSITION = PROJECTION_MATRIX * vec4(vp, 1.0);
}

// 1 inside [a, b], antialiased over the pixel footprint `w`.
float band(float x, float a, float b, float w) {
	return clamp((x - a) / w + 0.5, 0.0, 1.0) * clamp((b - x) / w + 0.5, 0.0, 1.0);
}

void fragment() {
	vec3 colour;
	float rough;
	float metal = 0.0;
	if (mode == 0) {
		float x = UV.x * WIDTH;
		float w = max(fwidth(x), 1e-4);
		float g = band(x, LIP, LIP + GROOVE, w);
		// Far away the bands are below a pixel: their mean (band() already averages them).
		colour = mix(steel, groove, g);
		rough = mix(0.3, 0.9, g);
		metal = 0.8 * (1.0 - g);
		// Snow and slush collect in the groove; the running surface stays clear.
		colour = mix(colour, vec3(0.8), g * smoothstep(0.3, 0.8, weather_snow));
	} else {
		float s = fract(UV.y / panel_length);
		float w = max(fwidth(UV.y) / panel_length, 1e-4);
		float joint = 1.0 - band(s, 0.015, 0.985, w);
		colour = mix(panel, seam, joint * clamp(1.5 - w * 30.0, 0.0, 1.0));
		rough = 0.85;
	}
	float wet = weather_wetness;
	ALBEDO = colour * (1.0 - 0.3 * wet * (1.0 - metal));
	ROUGHNESS = mix(rough, rough * 0.4, wet);
	METALLIC = metal;
}
