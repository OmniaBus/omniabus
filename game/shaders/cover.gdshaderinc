// Covered places (world/structures.gd): below a bridge deck or inside a tunnel no rain or snow
// reaches the ground, and tunnels are dark except for their lamps. The cover map is a top-down
// raster around the camera (1 m cells): r = highest cover underside y (or -1e4), g = 1 in a
// tunnel, b = tunnel lamp light 0..1, a = the tunnel's clear height, negative where its outer roof
// or walls are not drawn (buried). cover_rect = world x, z of cell (0, 0), cell size, cells per side
// (0: no map).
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

// Whether the camera looks at `world` (below the cover `cover`) through a tunnel's roof or wall. They
// are not drawn where the ground buries them (src/structures, tube_skin), but the coarser ground LODs
// dip into the tube there: that ground lies in the open, and lining and lamps must not show. The view
// ray leaves the tube through the roof (a few steps, as it may slope or step along the ray) or beside
// it: through a wall if the outside is left out at that place, else through a portal.
bool seen_through_skin(vec3 world, vec3 camera, vec4 cover) {
	const float ROOF = 0.5;  // m from the ceiling to the top of the roof
	vec3 d = camera - world;
	float y = cover.r + ROOF;
	float t_in = 0.0;
	for (int i = 0; i < 4; i++) {
		if (world.y >= y) {
			return false;
		}
		float t = d.y > 0.0 ? min((y - world.y) / d.y, 1.0) : 1.0;
		vec4 at = cover_at(world + d * t);
		if (at.g < 0.5) {  // beside the tube: find where the ray left it
			float t_out = t;
			for (int k = 0; k < 8; k++) {
				float mid = (t_in + t_out) * 0.5;
				vec4 c = cover_at(world + d * mid);
				if (c.g < 0.5) {
					t_out = mid;
				} else {
					t_in = mid;
					at = c;
				}
			}
			return (at.g < 0.5 ? cover.a : at.a) < 0.0;
		}
		if (t >= 1.0) {
			return false;  // the camera is in the tube
		}
		if (at.r + ROOF <= y + 0.01) {
			return at.a < 0.0;
		}
		t_in = t;
		y = at.r + ROOF;
	}
	return false;
}
