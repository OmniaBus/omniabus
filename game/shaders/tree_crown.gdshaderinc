// Tree crowns made of alpha-tested foliage cards (atlas from tools/textures/make_foliage.py).
// Included by tree_crown.gdshader (the cards) and tree_crown_core.gdshader (defines CORE).
// Card normals are bent to the crown's sphere/cone so the crown shades as one volume.
// Deciduous crowns follow the season (global uniforms from the sky clock): each card loses
// its leaves at its own time (atlas right half = bare twigs), leaves are fresh in spring and
// turn yellow/orange/brown in autumn — varied per tree via the MultiMesh instance colour.
// UV2: x = per-card random, y = ambient occlusion (inner cards and twig ends darker).
// Cores draw a solid dark inner volume so the crown never looks hollow; towards their outline
// they turn into clumps of foliage (a blurred atlas level), so no faceted edge shows. Broadleaf
// cores turn clump by clump in autumn and lose their leaves in blotches while the cards lose
// theirs; bare blotches vanish, except on the
// `far` core (the whole crown of the most distant LOD), which shows bare twigs there.
// Cards and cores are separate shaders, not a uniform switch: the leaner variants are
// measurably faster on Intel GPUs.

global uniform float season_leaves;
global uniform float season_spring;
global uniform float season_autumn;

uniform bool conifer = false;
uniform sampler2D foliage_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform vec2 texture_size = vec2(1024.0, 512.0);
#ifdef CORE
uniform bool far = false;
uniform float u_wrap = 2.0;  // U at which the core's faces wrap around (sides * 0.5)
#endif

varying float seed;
varying float card;
varying float occlusion;
varying vec3 bent_normal;

#ifdef CORE
float hash(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

// Smooth 0..1 value noise: round blotches instead of square patches. Cells repeat every
// `period` along x (the core's U wraps around), `offset` varies the pattern per tree.
float blotches(vec2 p, float period, float offset) {
	vec2 i = floor(p);
	vec2 f = smoothstep(0.0, 1.0, fract(p));
	// Sample mod() half a cell away from the wrap, so rounding can't miss it on any GPU.
	float x0 = floor(mod(i.x + 0.5, period));
	float x1 = floor(mod(i.x + 1.5, period));
	float n = mix(mix(hash(vec2(x0, i.y) + offset), hash(vec2(x1, i.y) + offset), f.x),
		mix(hash(vec2(x0, i.y + 1.0) + offset), hash(vec2(x1, i.y + 1.0) + offset), f.x), f.y);
	// Spread out (mixing pulls values to 0.5) without clamping: a clamp would make whole
	// areas flip at once on the first and last day of the leaf change.
	return smoothstep(0.0, 1.0, n);
}
#endif

void vertex() {
	seed = fract(COLOR.r * 7.31 + COLOR.b * 3.17);  // per-tree random from the instance colour
	card = UV2.x;
	occlusion = UV2.y;
	bent_normal = (MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz;
}

void fragment() {
#ifdef CORE
	// Cores repeat one image over their faces: the mip level comes from the unwrapped UV
	// (fract() would select the smallest mip along every seam). textureLod, not textureGrad:
	// much cheaper on Intel GPUs.
	vec2 scale = vec2(conifer ? 1.0 : 0.5, 1.0);
	vec2 tdx = dFdx(UV) * scale * texture_size;
	vec2 tdy = dFdy(UV) * scale * texture_size;
	float lod = max(0.0, 0.5 * log2(max(dot(tdx, tdx), dot(tdy, tdy))));
	// Broadleaf cores lose their leaves in blotches (noise only while the leaves change).
	bool bare = false;
	if (!conifer && season_leaves < 1.0) {
		bare = season_leaves <= 0.0 || blotches(UV * 6.0, u_wrap * 6.0, seed * 17.0) >= season_leaves;
	}
	vec2 uv = fract(UV) * scale;
	uv.x += bare ? 0.5 : 0.0;  // bare-twig half of the atlas
	// Leafy cores sample a blurrier level: clumps of foliage rather than single leaves.
	vec4 tex = textureLod(foliage_tex, uv, bare ? lod : lod + 1.5);
	// Leafy: the atlas' leaves/needles in the crown's shade over a dark gap colour (depth
	// between the leaves), tinted like the leaves below (base colours are before the summer tint).
	float leaf = bare ? 0.0 : 1.0;
	float edge = tex.a;
	vec3 gap = conifer ? vec3(0.03, 0.05, 0.022) : vec3(0.05, 0.09, 0.03);
	tex = bare ? tex : vec4(mix(gap, tex.rgb * 0.85, clamp(tex.a * 2.0, 0.0, 1.0)), 1.0);
#else
	// Card UVs are atlas coordinates (broadleaf: left half; the atlas has a transparent
	// gutter so mip levels don't blend the halves).
	vec2 texel = UV * texture_size;
	vec2 tdx = dFdx(texel);
	vec2 tdy = dFdy(texel);
	// Mip level of the sharpest axis, for the alpha boost below: with the blurriest one,
	// cards seen at a slant smeared into streaks.
	float lod = max(0.0, 0.5 * log2(min(dot(tdx, tdx), dot(tdy, tdy))));
	bool bare = !conifer && card >= season_leaves;  // cards drop their leaves one by one
	vec4 tex = texture(foliage_tex, UV + vec2(bare ? 0.5 : 0.0, 0.0));
	float leaf = bare ? 0.0 : clamp((tex.g - tex.r) * 12.0, 0.0, 1.0);  // only leaves, not twigs
#endif
	vec3 col = tex.rgb * mix(0.85, 1.15, seed);
	if (conifer) {
		col *= mix(vec3(0.95, 1.0, 1.08), vec3(1.12, 1.06, 0.9), fract(seed * 5.3));  // bluish to yellowish
	}
	if (!conifer) {
		float lum = dot(tex.rgb, vec3(0.3, 0.59, 0.11));
		vec3 summer = tex.rgb * vec3(0.78, 0.82, 0.62);  // source leaves are a bright maple green
		vec3 spring = tex.rgb * vec3(0.95, 1.05, 0.65);
		vec3 autumn_col = seed < 0.4 ? vec3(1.9, 1.25, 0.25) : seed < 0.75 ? vec3(1.8, 0.75, 0.18) : vec3(1.0, 0.62, 0.30);
		vec3 leaves = mix(summer, spring, season_spring);
		float turn = season_autumn * 1.6 - seed * 0.6;  // trees turn at slightly different times
#ifdef CORE
		turn += (edge - 0.3) * 0.8 * season_autumn;  // inner foliage turns clump by clump (noise costs ~1.5 ms)
#endif
		leaves = mix(leaves, autumn_col * lum, clamp(turn, 0.0, 1.0));
		col = mix(col, leaves * mix(0.85, 1.15, seed), leaf);
	}
	ALBEDO = col * mix(0.45, 1.0, occlusion);
#ifdef CORE
	// Bare parts vanish, except the twigs on the far core (alpha boosted like on the cards
	// below, a bit more to keep a visible crown).
	// Leafy parts are solid inside and break up into leaf shapes towards the outline.
	float facing = abs(dot(normalize(bent_normal), normalize(VERTEX)));
	float leafy = edge * mix(1.2, 4.0, facing);
	ALPHA = !bare ? leafy : far ? tex.a * (1.0 + lod * 0.65) : 0.0;
#else
	// Keep the cards from thinning out in lower mip levels (alpha averages away).
	ALPHA = tex.a * (1.0 + lod * 0.3);
	// Cards seen edge-on would show as streaks: fade them out.
	vec3 face = normalize(cross(dFdx(VERTEX), dFdy(VERTEX)));
	ALPHA *= smoothstep(0.2, 0.5, abs(dot(face, normalize(VERTEX))));
#endif
	ALPHA_SCISSOR_THRESHOLD = 0.5;
#ifdef CORE
	// Through gaps in a core its inside shows: light it as the hollow it is, not as the
	// unlit back of the volume (that showed as black holes).
	NORMAL = normalize(bent_normal) * (FRONT_FACING ? 1.0 : -1.0);
#else
	NORMAL = normalize(bent_normal);
#endif
	ROUGHNESS = 0.85;
	SPECULAR = 0.3;
	BACKLIGHT = col * 0.35;  // light shining through the leaves
}
