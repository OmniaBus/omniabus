// Hard ground surfaces for lit_surface.gdshader (contract/ground): a raster of palette indices per
// tile, mapped by surface_type[] to surface types (world/surface_map.gd: 0 grass, 1 paved, 2 paving,
// 3 gravel, 4 sand), replaces the grass look by the look of the type. Looks live in the arrays
// below, indexed by the type (0 unused). The raster is read cell by cell (nearest filtering, no
// blending between types), so narrow courtyards and strips stay sharp; the staircase of diagonal
// edges is smoothed by the coverage of the four nearest cells (hard_type_smooth).

uniform sampler2D surface_map : hint_default_black, filter_nearest, repeat_disable;
uniform float surface_type[32];  // surface type per palette index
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

int hard_type_of(int idx) {
	return idx < 32 ? int(surface_type[idx] + 0.5) : 0;
}

// Surface type at raster uv, shifted by `wobble` (m), with the staircase of the 2 m cells
// smoothed: a bilinear coverage of "not grass" over the four nearest cells decides hard or grass
// (diagonal edges come out straight), the type is that of the heaviest hard cell among them.
int hard_type_smooth(vec2 uv, vec2 wobble) {
	ivec2 size = textureSize(surface_map, 0);
	vec2 tc = (uv + wobble * surface_rect.zw) * vec2(size) - 0.5;
	ivec2 i0 = ivec2(floor(tc));
	vec2 f = tc - vec2(i0);
	ivec2 hi = size - 1;
	float coverage = 0.0;
	float best_w = 0.0;
	int best = 0;
	for (int k = 0; k < 4; k++) {
		ivec2 o = ivec2(k % 2, k / 2);
		int t = hard_type_of(int(texelFetch(surface_map, clamp(i0 + o, ivec2(0), hi), 0).r * 255.0 + 0.5));
		float w = (o.x == 0 ? 1.0 - f.x : f.x) * (o.y == 0 ? 1.0 - f.y : f.y);
		if (t > 0) {
			coverage += w;
			if (w > best_w) {
				best_w = w;
				best = t;
			}
		}
	}
	return coverage > 0.5 ? best : 0;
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
