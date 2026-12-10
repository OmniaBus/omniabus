// Hard ground surfaces for lit_surface.gdshader (contract/ground): per tile a coverage texture of
// the surface types (world/surface_map.gd cover_image: channel k = type k + 1, i.e. paved, paving,
// gravel, sand; none = grass) replaces the grass look by the look of the type. Looks live in the
// arrays below, indexed by the type (0 unused). Read filtered and mipmapped in one fetch: near by
// the bilinear coverage of the four nearest 2 m cells decides hard or grass (diagonal edges come
// out straight, narrow courtyards and strips stay sharp) and its largest channel the type; far
// away the mip levels hold the averaged coverage, which weights the looks' colours.

uniform sampler2D surface_cover : hint_default_transparent, filter_linear_mipmap_anisotropic, repeat_disable;
uniform mat4 surface_from_world = mat4(1.0);  // world -> tile frame of the raster
uniform vec4 surface_rect = vec4(0.0);  // tile frame x, z of the corner; 1 / size in x, z (z = 0: no raster)

uniform sampler2D paved_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D paved_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D paving_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D paving_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D gravel_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D gravel_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D sand_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D sand_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;

uniform vec4 hard_colour[5];  // rgb: linear tint, a: brightness variation from the noise
uniform vec4 hard_mean[5];  // rgb: average linear colour of the texture, a: its mean roughness
uniform vec4 hard_tex[5];  // x: metres per repeat, y: normal strength, z: texture contrast, w: 1 = rotated second scale
uniform vec4 hard_wet[5];  // x: wet response, y: puddles, z: snow cover level where it turns white, w: lamp light

// Surface type of a coverage texel: hard where the types together cover more than half, then the
// one covering most.
int hard_type_of(vec4 cover) {
	if (cover.r + cover.g + cover.b + cover.a <= 0.5) {
		return 0;
	}
	int t = 1;
	float most = cover.r;
	if (cover.g > most) {
		t = 2;
		most = cover.g;
	}
	if (cover.b > most) {
		t = 3;
		most = cover.b;
	}
	return cover.a > most ? 4 : t;
}

// Entry `t` (1..4) of a look array. Picked from constant indices: indexing a uniform array with a
// per-pixel value makes every read a memory request on some GPUs.
vec4 hard_pick(int t, vec4 a1, vec4 a2, vec4 a3, vec4 a4) {
	return t == 1 ? a1 : (t == 2 ? a2 : (t == 3 ? a3 : a4));
}

// Colour of the ground averaged over a coverage texel: the hard looks' tints and `grass` for the rest.
vec3 hard_average_colour(vec4 cover, vec3 grass) {
	float total = min(cover.r + cover.g + cover.b + cover.a, 1.0);
	return cover.r * hard_colour[1].rgb + cover.g * hard_colour[2].rgb + cover.b * hard_colour[3].rgb
			+ cover.a * hard_colour[4].rgb + grass * (1.0 - total);
}

vec3 hard_albedo_fetch(int t, vec2 uv, vec2 dx, vec2 dy) {
	if (t == 1) {
		return textureGrad(paved_albedo, uv, dx, dy).rgb;
	} else if (t == 2) {
		return textureGrad(paving_albedo, uv, dx, dy).rgb;
	} else if (t == 3) {
		return textureGrad(gravel_albedo, uv, dx, dy).rgb;
	}
	return textureGrad(sand_albedo, uv, dx, dy).rgb;
}

vec3 hard_normal_fetch(int t, vec2 uv, vec2 dx, vec2 dy) {
	if (t == 1) {
		return textureGrad(paved_normal, uv, dx, dy).rgb;
	} else if (t == 2) {
		return textureGrad(paving_normal, uv, dx, dy).rgb;
	} else if (t == 3) {
		return textureGrad(gravel_normal, uv, dx, dy).rgb;
	}
	return textureGrad(sand_normal, uv, dx, dy).rgb;
}
