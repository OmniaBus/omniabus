// Tree crowns made of alpha-tested foliage cards (atlas from tools/textures/make_foliage.py).
// Card normals are bent to the crown's sphere/cone so the crown shades as one volume.
// Deciduous crowns follow the season (global uniforms from the sky clock): each card loses
// its leaves at its own time (atlas right half = bare twigs), leaves are fresh in spring and
// turn yellow/orange/brown in autumn — varied per tree via the MultiMesh instance colour.
// UV2: x = per-card random, y = ambient occlusion (inner cards darker).
// `core` materials draw a solid dark inner volume so the crown never looks hollow.
shader_type spatial;
render_mode cull_disabled;

global uniform float season_leaves;
global uniform float season_spring;
global uniform float season_autumn;

uniform bool conifer = false;
uniform bool core = false;
uniform sampler2D foliage_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform vec2 texture_size = vec2(1024.0, 512.0);

varying float seed;
varying float card;
varying float occlusion;
varying vec3 bent_normal;

void vertex() {
	seed = fract(COLOR.r * 7.31 + COLOR.b * 3.17);  // per-tree random from the instance colour
	card = UV2.x;
	occlusion = UV2.y;
	bent_normal = (MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz;
}

void fragment() {
	vec2 uv = UV;
	float leaf_side = 1.0;
	if (!conifer) {
		// Cards drop their leaves one by one: show the bare-twig half of the atlas instead.
		bool bare = card >= season_leaves;
		uv.x += bare ? 0.5 : 0.0;
		leaf_side = bare ? 0.0 : 1.0;
	}
	vec4 tex = texture(foliage_tex, core ? fract(uv) * vec2(conifer ? 1.0 : 0.5, 1.0) : uv);
	if (core) {
		// Inner volume: shaded foliage green, mottled by the atlas coverage.
		tex = vec4((conifer ? vec3(0.03, 0.06, 0.025) : vec3(0.08, 0.15, 0.04)) * (0.5 + tex.a), 1.0);
	}
	vec3 col = tex.rgb * mix(0.85, 1.15, seed);
	if (!conifer) {
		// Tint only the leaves, not the twigs.
		float leaf = clamp((tex.g - tex.r) * 12.0, 0.0, 1.0) * leaf_side;
		float lum = dot(tex.rgb, vec3(0.3, 0.59, 0.11));
		vec3 summer = tex.rgb * vec3(0.78, 0.82, 0.62);  // source leaves are a bright maple green
		vec3 spring = tex.rgb * vec3(0.95, 1.05, 0.65);
		vec3 autumn_col = seed < 0.4 ? vec3(1.9, 1.25, 0.25) : seed < 0.75 ? vec3(1.8, 0.75, 0.18) : vec3(1.0, 0.62, 0.30);
		vec3 leaves = mix(summer, spring, season_spring);
		// Trees turn at slightly different times.
		leaves = mix(leaves, autumn_col * lum, clamp(season_autumn * 1.6 - seed * 0.6, 0.0, 1.0));
		col = mix(col, leaves * mix(0.85, 1.15, seed), leaf);
	}
	ALBEDO = col * mix(0.45, 1.0, occlusion);
	// Keep the cards from thinning out in lower mip levels (alpha averages away).
	vec2 texel = uv * texture_size;
	float lod = max(0.0, 0.5 * log2(max(dot(dFdx(texel), dFdx(texel)), dot(dFdy(texel), dFdy(texel)))));
	ALPHA = tex.a * (1.0 + lod * 0.3);
	// Cards seen edge-on would show as streaks: fade them out.
	vec3 face = normalize(cross(dFdx(VERTEX), dFdy(VERTEX)));
	ALPHA *= core ? 1.0 : smoothstep(0.08, 0.3, abs(dot(face, normalize(VERTEX))));
	if (core && !conifer) {
		ALPHA = season_leaves > 0.55 ? 1.0 : 0.0;  // the leafy core goes with the leaves
	}
	ALPHA_SCISSOR_THRESHOLD = 0.5;
	NORMAL = normalize(bent_normal);
	ROUGHNESS = 0.85;
	SPECULAR = 0.3;
	BACKLIGHT = col * 0.35;  // light shining through the leaves
}
