// Covered places (world/structures.gd): below a bridge deck or inside a tunnel no rain or snow
// reaches the ground, and tunnels are dark except for their lamps. The cover map is a top-down
// raster around the camera (1 m cells): r = highest cover underside y (or -1e4), g = 1 in a
// tunnel, b = tunnel lamp light 0..1, a = height of r above the (lowest) tunnel's floor, negative
// where its outer roof or walls are not drawn (buried). cover_rect = world x, z of cell (0, 0), cell size, cells per side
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

// The cover of the tunnel tube around `p`, r = -1e4 and g = 0 if there is none. Besides the cell of `p`
// it takes the three next nearest: cells at slanted walls and at kinks between merged pieces are
// uncovered although part of them lies in the tube.
vec4 tube_at(vec3 p) {
	vec2 side = step(0.5, fract((p.xz - cover_rect.xy) / cover_rect.z)) * 2.0 - 1.0;
	for (int i = 0; i < 4; i++) {
		vec2 o = vec2(float(i & 1), float(i >> 1)) * side * cover_rect.z;
		vec4 c = cover_at(p + vec3(o.x, 0.0, o.y));
		// From 1 m below the floor to the top of the roof (0.5 m above the ceiling).
		if (c.g > 0.5 && p.y <= c.r + 0.5 && p.y >= c.r - abs(c.a) - 1.0) {
			return c;
		}
	}
	return vec4(-1e4, 0.0, 0.0, 0.0);
}

// Whether the camera looks at `world`, in a tunnel, through the tube's missing roof or wall. They are
// not drawn where the ground buries them (src/structures, tube_skin), but the coarser ground LODs dip
// into the tube there: that ground lies in the open, and lining and lamps must not show. Follows the
// view ray to where it first leaves the tube: through missing skin if the outside is left out at that
// place, else through a portal. Only cells the ray passes at tube height count. Not for a camera in a
// tube: test that once per vertex (tube_at(camera), a flat varying), not per pixel.
// One loop with one lookup: the march, unrolled into the lining's shader more than once, cost ms.
bool seen_through_skin(vec3 world, vec3 camera) {
	vec4 last = cover_at(world);  // also for ground below the tube's floor
	float len = distance(world, camera);
	vec3 dir = (camera - world) / max(len, 0.001);
	float t_in = 0.0;  // m along the ray, still in the tube
	float reach = 0.0;  // m to the next look
	bool left = false;  // the ray leaves the tube before t_in + 2 * reach: halve the steps
	for (int i = 0; i < 48; i++) {
		float t = min(t_in + reach, len);
		vec4 c = tube_at(world + dir * t);
		if (c.g > 0.5) {
			if (t >= len) {
				return false;
			}
			last = c;
			t_in = t;
		} else if (i > 0) {
			left = true;
		}
		if (left) {
			reach *= 0.5;
			if (reach < 0.25) {
				return last.a < 0.0;
			}
		} else {
			reach = max(1.0, t_in * 0.15);
		}
	}
	return false;
}
