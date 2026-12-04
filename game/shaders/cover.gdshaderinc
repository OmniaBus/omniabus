// Covered places (world/structures.gd): below a bridge deck or inside a tunnel no rain or snow
// reaches the ground, and tunnels are dark except for their lamps. The cover map is a top-down
// raster around the camera (1 m cells): r = highest cover underside y (or -1e4), g = 1 in a
// tunnel, b = tunnel lamp light 0..1, a = the tunnel's clear height. cover_rect = world x, z of cell (0, 0), cell size, cells
// per side (0: no map).
global uniform sampler2D cover_map;
global uniform vec4 cover_rect;

vec4 cover_at(vec3 world) {
	if (cover_rect.w <= 0.0) {
		return vec4(-1e4, 0.0, 0.0, 0.0);
	}
	vec2 cell = floor((world.xz - cover_rect.xy) / cover_rect.z);
	if (any(lessThan(cell, vec2(0.0))) || any(greaterThanEqual(cell, vec2(cover_rect.w)))) {
		return vec4(-1e4, 0.0, 0.0, 0.0);
	}
	return texelFetch(cover_map, ivec2(cell), 0);
}

// 1 below a cover (a little margin: surfaces just under a deck or the tunnel ceiling itself).
float under_cover(vec3 world, vec4 cover) {
	return step(world.y, cover.x - 0.05);
}
