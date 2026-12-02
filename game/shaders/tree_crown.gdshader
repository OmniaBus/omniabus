// Tree crowns. Deciduous crowns follow the season (global uniforms from the sky clock):
// bare in winter (thin, see-through, grey-brown), light green in spring, green in summer,
// yellow/orange/brown in autumn — varied per tree via the instance colour.
shader_type spatial;
render_mode cull_back;

global uniform float season_leaves;
global uniform float season_spring;
global uniform float season_autumn;

uniform bool conifer = false;
uniform vec3 summer_color : source_color = vec3(0.24, 0.40, 0.16);

varying float seed;
varying vec3 crown_pos;

float hash3(vec3 p) {
	return fract(sin(dot(p, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
}

void vertex() {
	seed = fract(COLOR.r * 7.31 + COLOR.b * 3.17);  // per-tree random from the instance colour
	crown_pos = VERTEX;
	if (!conifer) {
		// Bare trees: the crown shrinks towards the top of the trunk.
		float size = mix(0.72, 1.0, season_leaves);
		vec3 top = vec3(0.0, 0.4, 0.0);
		VERTEX = top + (VERTEX - top) * size;
	}
}

void fragment() {
	vec3 col = summer_color * COLOR.rgb;
	if (conifer) {
		ALBEDO = col;
	} else {
		vec3 spring_col = vec3(0.42, 0.58, 0.20);
		vec3 autumn_col = seed < 0.4 ? vec3(0.80, 0.58, 0.12) : seed < 0.75 ? vec3(0.78, 0.36, 0.08) : vec3(0.45, 0.30, 0.14);
		col = mix(col, spring_col, season_spring);
		// Trees turn at slightly different times.
		col = mix(col, autumn_col, clamp(season_autumn * 1.6 - seed * 0.6, 0.0, 1.0));
		vec3 branches = vec3(0.30, 0.26, 0.22);
		ALBEDO = mix(branches, col, season_leaves);
		// Without leaves the crown becomes a sparse twig mesh: discard most fragments.
		float density = mix(0.32, 1.0, smoothstep(0.0, 0.9, season_leaves));
		ALPHA = hash3(floor(crown_pos * 40.0)) < density ? 1.0 : 0.0;
		ALPHA_SCISSOR_THRESHOLD = 0.5;
	}
	ROUGHNESS = 0.9;
}
