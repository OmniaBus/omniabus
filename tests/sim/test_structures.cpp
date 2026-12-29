// Unit tests for bridges and tunnels (src/structures/structures.{h,cpp}) and the terrain holes
// at tunnel portals (src/terrain/terrain_mesher.{h,cpp}).

#include <chrono>
#include <cmath>
#include <cstdio>
#include <limits>
#include <string>

#include "structures/structures.h"
#include "terrain/terrain_mesher.h"

#include "check.h"
#include "suites.h"

using namespace omnia::structures;
using namespace omnia::sim::test;

namespace {

// A 60 m concrete beam bridge east-west at 10 m, 8 m wide, railings, two piers and abutments;
// a 120 m arched road tunnel north-south; a hole at its south portal.
Structures sample() {
	Structures s;
	Deck d;
	d.osm_id = 4242;
	d.osm_type = 1;
	d.parapet[0] = RAILING;
	d.parapet[1] = CONCRETE_WALL;
	for (int i = 0; i <= 30; ++i) {
		d.points.push_back({ float(-30 + 2 * i), 10.0f, 5.0f, 4.0f, 4.0f, 1.5f });
	}
	d.supports.push_back({ COLUMN, CONCRETE, -10, 8.5f, 5, 0, 0.0f, 1.2f, 1.2f });
	d.supports.push_back({ WALL_PIER, CONCRETE, 10, 8.5f, 5, 0, 1.5708f, 8.0f, 1.5f });
	d.supports.push_back({ ABUTMENT, CONCRETE, -30, 8.5f, 5, 0, 1.5708f, 8.0f, 2.0f });
	s.decks.push_back(d);
	Tunnel t;
	t.osm_id = 77;
	t.shape = ARCHED;
	t.width = 9;
	t.height = 6;
	for (int i = 0; i <= 12; ++i) {
		t.points.push_back({ 100.0f, 0.0f, float(-60 + 10 * i) });
	}
	s.tunnels.push_back(t);
	Hole h;
	h.xz = { 94, 50, 106, 50, 106, 70, 94, 70 };
	s.holes.push_back(h);
	return s;
}

bool parse_bytes(const std::vector<uint8_t> &b, Structures &out, std::string &err) {
	return parse(b.data(), b.size(), out, err);
}

void test_round_trip() {
	std::printf("structures: parse / serialize\n");
	const Structures s = sample();
	const std::vector<uint8_t> bytes = serialize(s);
	const size_t expected = 20 + (32 + 31 * 24 + 4 + 3 * 32) + (28 + 13 * 12) + (4 + 4 * 8);
	check(bytes.size() == expected, std::to_string(bytes.size()) + " bytes: " + "record sizes: header 20, deck 32 + 24/point + 4 + 32/support, tunnel 28 + 12/point, hole 4 + 8/vertex");
	Structures back;
	std::string err;
	check(parse_bytes(bytes, back, err), "the serialised sample parses (" + err + ")");
	check(back.decks.size() == 1 && back.decks[0].points.size() == 31 && back.decks[0].supports.size() == 3,
			"deck with its points and supports");
	check(back.decks[0].parapet[0] == RAILING && back.decks[0].parapet[1] == CONCRETE_WALL && back.decks[0].osm_id == 4242,
			"deck header fields");
	check(back.tunnels.size() == 1 && back.tunnels[0].shape == ARCHED && back.tunnels[0].points.size() == 13,
			"tunnel");
	check(back.holes.size() == 1 && back.holes[0].xz.size() == 8, "hole");
	check(serialize(back) == bytes, "serialise(parse(b)) == b");

	auto refuses = [&](std::vector<uint8_t> b, const std::string &what) {
		Structures o;
		std::string e;
		check(!parse_bytes(b, o, e) && !e.empty(), "refuses " + what + " (" + e + ")");
	};
	refuses({}, "empty data");
	{
		auto b = bytes;
		b[0] = 'X';
		refuses(b, "a wrong magic");
	}
	{
		auto b = bytes;
		b[4] = 2;
		refuses(b, "version 2");
	}
	{
		auto b = bytes;
		b.pop_back();
		refuses(b, "a truncated part");
	}
	{
		auto b = bytes;
		b.push_back(0);
		refuses(b, "trailing bytes");
	}
	{
		auto b = bytes;
		b[8] = 0xFF;
		b[9] = 0xFF;
		b[10] = 0xFF;
		b[11] = 0x7F;
		refuses(b, "a huge deck count");
	}
	auto mutate = [&](auto f, const std::string &what) {
		Structures m = sample();
		f(m);
		refuses(serialize(m), what);
	};
	mutate([](Structures &m) { m.decks[0].points.resize(1); }, "a deck with one point");
	mutate([](Structures &m) { m.decks[0].points[3].x = std::numeric_limits<float>::quiet_NaN(); }, "a NaN point");
	mutate([](Structures &m) { m.decks[0].points[3].x = 60000.0f; }, "a point 60 km away");
	mutate([](Structures &m) { m.decks[0].points[3].y = 20000.0f; }, "a point 20 km high");
	mutate([](Structures &m) { m.decks[0].points[3].w_left = 0.0f; }, "a deck of width 0");
	mutate([](Structures &m) { m.decks[0].points[3].depth = 0.1f; }, "a deck 0.1 m deep");
	mutate([](Structures &m) { m.decks[0].carries = 4; }, "a deck carrying water");
	mutate([](Structures &m) { m.decks[0].supports[0].y_bottom = 20.0f; }, "a support with its foot above its top");
	mutate([](Structures &m) { m.decks[0].supports[0].kind = 9; }, "an unknown support kind");
	mutate([](Structures &m) { m.tunnels[0].width = 1.0f; }, "a road tunnel 1 m wide");
	mutate([](Structures &m) { m.tunnels[0].shape = 3; }, "an unknown tunnel shape");
	mutate([](Structures &m) { m.holes[0].xz.resize(4); }, "a hole with two vertices");
	mutate([](Structures &m) { m.holes.resize(MAX_HOLES + 1, m.holes[0]); }, "more than MAX_HOLES holes");
	mutate([](Structures &m) { m.decks[0].structure = 6; }, "an unknown deck structure");
	mutate([](Structures &m) { m.decks[0].material = 5; }, "an unknown deck material");
	mutate([](Structures &m) { m.decks[0].parapet[1] = 6; }, "an unknown parapet type");
	mutate([](Structures &m) { m.decks[0].flags = 8; }, "unknown deck flags");
	mutate([](Structures &m) { m.decks[0].supports[0].material = 7; }, "an unknown support material");
	mutate([](Structures &m) { m.tunnels[0].flags = 16; }, "unknown tunnel flags");
	mutate([](Structures &m) { m.tunnels[0].shape = PIPE; }, "a road tunnel shaped as a pipe");
	mutate([](Structures &m) { m.decks[0].points.resize(MAX_ITEM_POINTS + 1, m.decks[0].points.back()); },
			"a deck with more than MAX_ITEM_POINTS points");
	mutate([](Structures &m) { m.decks[0].supports.resize(MAX_DECK_SUPPORTS + 1, m.decks[0].supports[0]); },
			"a deck with more than MAX_DECK_SUPPORTS supports");
	mutate([](Structures &m) {
		m.holes[0].xz.clear();
		for (size_t k = 0; k <= MAX_HOLE_VERTICES; ++k) {
			const double ang = 6.283185307 * double(k) / double(MAX_HOLE_VERTICES + 1);
			m.holes[0].xz.insert(m.holes[0].xz.end(), { float(10 * std::cos(ang)), float(10 * std::sin(ang)) });
		}
	}, "a hole with more than MAX_HOLE_VERTICES vertices");
	{
		Structures m = sample();
		m.tunnels[0].carries = WATER;
		m.tunnels[0].shape = PIPE;
		m.tunnels[0].width = 0.6f;
		m.tunnels[0].height = 0.6f;
		Structures o;
		std::string e;
		check(parse_bytes(serialize(m), o, e), "accepts a 0.6 m culvert (carries water)");
		m.tunnels[0].shape = BOX;
		m.tunnels[0].width = 6.0f;
		m.tunnels[0].height = 2.0f;
		check(parse_bytes(serialize(m), o, e), "accepts a box culvert 6 m wide, 2 m high");
	}
}

// Every triangle of every mesh: finite, unit normals, the stored normal matches the winding
// (clockwise seen from the front, Godot).
bool meshes_sane(const Built &b, std::string &why) {
	for (const MeshPart &m : b.meshes) {
		if (m.indices.size() % 3 != 0 || m.normals.size() != m.positions.size() ||
				m.colours.size() != m.vertex_count() * 4) {
			why = "array sizes";
			return false;
		}
		for (float v : m.positions) {
			if (!std::isfinite(v)) {
				why = "non-finite position";
				return false;
			}
		}
		for (size_t t = 0; t < m.indices.size(); t += 3) {
			const float *a = &m.positions[m.indices[t] * 3], *bb = &m.positions[m.indices[t + 1] * 3],
						*c = &m.positions[m.indices[t + 2] * 3];
			const double e1[3] = { c[0] - a[0], c[1] - a[1], c[2] - a[2] };
			const double e2[3] = { bb[0] - a[0], bb[1] - a[1], bb[2] - a[2] };
			const double n[3] = { e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2], e1[0] * e2[1] - e1[1] * e2[0] };
			const float *sn = &m.normals[m.indices[t] * 3];
			const double len = std::sqrt(sn[0] * sn[0] + sn[1] * sn[1] + sn[2] * sn[2]);
			if (std::fabs(len - 1.0) > 1e-3) {
				why = "normal not unit";
				return false;
			}
			if (n[0] * sn[0] + n[1] * sn[1] + n[2] * sn[2] < 0.0) {
				why = "winding against the normal";
				return false;
			}
		}
	}
	return true;
}

// Distance along the ray from `o` in direction `d` (unit) to the nearest collision face, or inf.
double ray(const Built &b, const double o[3], const double d[3]) {
	double best = std::numeric_limits<double>::infinity();
	for (const CollisionPart &c : b.collision) {
		for (size_t k = 0; k + 8 < c.faces.size(); k += 9) {
			const float *p = &c.faces[k];
			const double e1[3] = { p[3] - p[0], p[4] - p[1], p[5] - p[2] };
			const double e2[3] = { p[6] - p[0], p[7] - p[1], p[8] - p[2] };
			const double h[3] = { d[1] * e2[2] - d[2] * e2[1], d[2] * e2[0] - d[0] * e2[2], d[0] * e2[1] - d[1] * e2[0] };
			const double a = e1[0] * h[0] + e1[1] * h[1] + e1[2] * h[2];
			if (std::fabs(a) < 1e-12) {
				continue;
			}
			const double s[3] = { o[0] - p[0], o[1] - p[1], o[2] - p[2] };
			const double u = (s[0] * h[0] + s[1] * h[1] + s[2] * h[2]) / a;
			const double q[3] = { s[1] * e1[2] - s[2] * e1[1], s[2] * e1[0] - s[0] * e1[2], s[0] * e1[1] - s[1] * e1[0] };
			const double v = (d[0] * q[0] + d[1] * q[1] + d[2] * q[2]) / a;
			const double t = (e2[0] * q[0] + e2[1] * q[1] + e2[2] * q[2]) / a;
			if (u >= -1e-9 && v >= -1e-9 && u + v <= 1.0 + 1e-9 && t > 0.0 && t < best) {
				best = t;
			}
		}
	}
	return best;
}

// Whether a horizontal ray at height y from (x, z0) to (x, z1) hits a collision face.
bool wall_between(const Built &b, double x, double y, double z0, double z1) {
	const double o[3] = { x, y, z0 }, d[3] = { 0, 0, z1 > z0 ? 1.0 : -1.0 };
	return ray(b, o, d) <= std::fabs(z1 - z0);
}

// Highest collision face point above (x, z) below `below` (ray straight down), or -inf.
double collision_height(const Built &b, double x, double z, double below = 1e9) {
	double best = -std::numeric_limits<double>::infinity();
	for (const CollisionPart &c : b.collision) {
		for (size_t k = 0; k + 8 < c.faces.size(); k += 9) {
			const float *p = &c.faces[k];
			// Barycentric test in x/z.
			const double x0 = p[0], z0 = p[2], x1 = p[3], z1 = p[5], x2 = p[6], z2 = p[8];
			const double det = (z1 - z2) * (x0 - x2) + (x2 - x1) * (z0 - z2);
			if (std::fabs(det) < 1e-12) {
				continue;
			}
			const double l0 = ((z1 - z2) * (x - x2) + (x2 - x1) * (z - z2)) / det;
			const double l1 = ((z2 - z0) * (x - x2) + (x0 - x2) * (z - z2)) / det;
			const double l2 = 1.0 - l0 - l1;
			if (l0 < -1e-9 || l1 < -1e-9 || l2 < -1e-9) {
				continue;
			}
			const double y = l0 * p[1] + l1 * p[4] + l2 * p[7];
			if (y < below && y > best) {
				best = y;
			}
		}
	}
	return best;
}

// Highest drawn concrete face above (x, z) with its y above `floor`, or -inf.
double drawn_roof(const Built &b, double x, double z, double floor = 0.5) {
	double best = -std::numeric_limits<double>::infinity();
	for (const MeshPart &m : b.meshes) {
		for (size_t t = 0; m.material == M_CONCRETE && t < m.indices.size(); t += 3) {
			double p[3][3];
			for (int k = 0; k < 3; ++k) {
				const float *v = &m.positions[m.indices[t + k] * 3];
				p[k][0] = v[0] + m.centre_x;
				p[k][1] = v[1];
				p[k][2] = v[2] + m.centre_z;
			}
			const double det = (p[1][2] - p[2][2]) * (p[0][0] - p[2][0]) + (p[2][0] - p[1][0]) * (p[0][2] - p[2][2]);
			if (std::fabs(det) < 1e-9) {
				continue;
			}
			const double l0 = ((p[1][2] - p[2][2]) * (x - p[2][0]) + (p[2][0] - p[1][0]) * (z - p[2][2])) / det;
			const double l1 = ((p[2][2] - p[0][2]) * (x - p[2][0]) + (p[0][0] - p[2][0]) * (z - p[2][2])) / det;
			const double l2 = 1.0 - l0 - l1;
			const double y = l0 * p[0][1] + l1 * p[1][1] + l2 * p[2][1];
			if (l0 >= -1e-6 && l1 >= -1e-6 && l2 >= -1e-6 && y > floor) {
				best = std::max(best, y);
			}
		}
	}
	return best;
}

// Whether a vertical concrete face at x = `x` (a tube's outer wall) covers (y, z).
bool drawn_wall(const Built &b, double x, double y, double z) {
	for (const MeshPart &m : b.meshes) {
		for (size_t t = 0; m.material == M_CONCRETE && t < m.indices.size(); t += 3) {
			double p[3][2];
			bool on = true;
			for (int k = 0; k < 3; ++k) {
				const float *v = &m.positions[m.indices[t + k] * 3];
				on = on && std::fabs(v[0] + m.centre_x - x) < 1e-3;
				p[k][0] = v[1];
				p[k][1] = v[2] + m.centre_z;
			}
			const double det = (p[1][1] - p[2][1]) * (p[0][0] - p[2][0]) + (p[2][0] - p[1][0]) * (p[0][1] - p[2][1]);
			if (!on || std::fabs(det) < 1e-9) {
				continue;
			}
			const double l0 = ((p[1][1] - p[2][1]) * (y - p[2][0]) + (p[2][0] - p[1][0]) * (z - p[2][1])) / det;
			const double l1 = ((p[2][1] - p[0][1]) * (y - p[2][0]) + (p[0][0] - p[2][0]) * (z - p[2][1])) / det;
			if (l0 >= -1e-6 && l1 >= -1e-6 && l0 + l1 <= 1.0 + 1e-6) {
				return true;
			}
		}
	}
	return false;
}

// The outer roof and walls of a tube are drawn only where the full-detail ground leaves them bare
// (coarser ground LODs cut below a buried roof edge: it would stick out of the meadow).
void test_buried_tubes() {
	std::printf("structures: buried tubes\n");
	// A 120 m box tube along z at x = 100: roof y = 6.45, outer walls at x = 95 and 105.
	Structures s;
	Tunnel t = sample().tunnels[0];
	t.shape = BOX;
	t.flags = START_OPEN | END_OPEN;
	s.tunnels.push_back(t);
	const double roof = 6.45;
	auto ground = [](auto height) {
		omnia::terrain::Heightfield hf;
		hf.width = hf.depth = 126;
		hf.spacing = 1.6;
		hf.min_x = 0.0;
		hf.min_z = -100.0;
		for (int r = 0; r < hf.depth; ++r) {
			for (int c = 0; c < hf.width; ++c) {
				hf.h.push_back(float(height(hf.min_x + c * hf.spacing, hf.min_z + r * hf.spacing)));
			}
		}
		return hf;
	};
	auto same_meshes = [](const Built &a, const Built &b) {
		bool same = a.meshes.size() == b.meshes.size();
		for (size_t i = 0; same && i < a.meshes.size(); ++i) {
			same = a.meshes[i].positions == b.meshes[i].positions && a.meshes[i].indices == b.meshes[i].indices;
		}
		return same;
	};
	const Built bare = build(s);
	check_near(drawn_roof(bare, 100.0, 0.0), roof, 1e-3, "without a ground the roof is drawn");
	check(drawn_wall(bare, 95.0, 3.0, 0.0) && drawn_wall(bare, 105.0, 3.0, 0.0), "without a ground the walls are drawn");
	std::string why;

	const auto hill = ground([](double, double) { return 8.0; });
	const Built buried = build(s, BuildParams(), &hill);
	bool any = false;
	for (double z = -59.5; z < 60.0; z += 1.0) {
		for (double x = 95.1; x < 105.0; x += 0.7) {
			any = any || std::isfinite(drawn_roof(buried, x, z));
		}
		any = any || drawn_wall(buried, 95.0, 3.0, z) || drawn_wall(buried, 105.0, 3.0, z);
	}
	check(!any, "a buried tube has no outer roof or walls");
	size_t lining = 0, lining_bare = 0;
	for (const MeshPart &m : buried.meshes) {
		lining += m.material == M_LINING ? m.indices.size() : 0;
	}
	for (const MeshPart &m : bare.meshes) {
		lining_bare += m.material == M_LINING ? m.indices.size() : 0;
	}
	check(lining == lining_bare && lining > 0, "the lining of a buried tube stays");
	bool same = buried.collision.size() == bare.collision.size() && buried.cover.size() == bare.cover.size() &&
			buried.lamps.size() == bare.lamps.size();
	for (size_t i = 0; same && i < bare.collision.size(); ++i) {
		same = buried.collision[i].faces == bare.collision[i].faces;
	}
	check(same, "collision, cover and lamps do not depend on the ground");

	const auto low = ground([](double, double) { return 3.0; });
	check(same_meshes(build(s, BuildParams(), &low), bare), "an exposed tube is drawn unchanged (walls down to their foot)");
	const auto flush = ground([&](double, double) { return roof; });
	check(same_meshes(build(s, BuildParams(), &flush), bare), "ground level with the roof does not cover it");

	// Rolling ground: every bare spot of roof and wall edge stays covered by a face, most of the
	// buried part goes, and below a bare roof edge the wall reaches down to its foot.
	const auto rolling = ground([](double x, double z) { return 6.4 + 1.5 * std::sin(x * 0.45) + 1.5 * std::sin(z * 0.17); });
	const Built mixed = build(s, BuildParams(), &rolling);
	int missing = 0, buried_drawn = 0, buried_all = 0;
	for (double z = -59.9; z < 60.0; z += 0.37) {
		for (double x = 95.05; x < 105.0; x += 0.31) {
			const bool drawn = std::fabs(drawn_roof(mixed, x, z) - roof) < 1e-3;
			const double g = rolling.sample(x, z);
			missing += g < roof && !drawn;
			buried_all += g > roof + 0.8;
			buried_drawn += g > roof + 0.8 && drawn;
		}
		for (double x : { 95.0, 105.0 }) {
			if (rolling.sample(x, z) < roof) {
				missing += !drawn_wall(mixed, x, 6.3, z) || !drawn_wall(mixed, x, 0.0, z);
			}
		}
	}
	check(missing == 0, "no gap in the bare part of a partly buried tube (" + std::to_string(missing) + ")");
	check(buried_all > 1000 && buried_drawn * 20 < buried_all, "the buried part of it is left out (" +
			std::to_string(buried_drawn) + " of " + std::to_string(buried_all) + " spots drawn)");
	check(meshes_sane(mixed, why), "partly buried tube: triangles sane " + why);

	// The ground is not drawn inside a terrain hole (portals): the tube stays there.
	Structures holed = s;
	Hole h;
	h.xz = { 92, 40, 108, 40, 108, 70, 92, 70 };
	holed.holes.push_back(h);
	const Built bh = build(holed, BuildParams(), &hill);
	check(std::isfinite(drawn_roof(bh, 100.0, 40.5)) && std::isfinite(drawn_roof(bh, 100.0, 59.0)) &&
			drawn_wall(bh, 95.0, 3.0, 50.0), "the tube stays drawn inside a terrain hole");
	check(!std::isfinite(drawn_roof(bh, 100.0, 30.0)), "and is left out beyond it");

	// The cover map tells where the outside is left out (negative clear height), for the shaders.
	const std::vector<float> map = rasterize_cover(bh.cover, 64.0, -64.0, 1.0, 128, -1e4f);
	auto clear = [&](double x, double z) { return map[(size_t(z + 64.0) * 128 + size_t(x - 64.0)) * 4 + 3]; };
	check(clear(100.5, 0.5) == -6.0f && clear(100.5, 30.5) == -6.0f, "cover map: outside left out");
	check(clear(100.5, 50.5) == 6.0f && clear(100.5, 59.5) == 6.0f, "cover map: outside drawn in the terrain hole");
	std::vector<CoverQuad> crossing(2, bh.cover[0]);
	crossing[0].xz = crossing[1].xz = { 0, 0, 4, 0, 4, 4, 0, 4 };
	crossing[0].buried = false;
	crossing[1].buried = true;
	for (int order = 0; order < 2; ++order) {
		check(rasterize_cover(crossing, 0.0, 0.0, 1.0, 4, -1e4f)[3] == 6.0f, "where tubes cross, a drawn outside counts");
		std::swap(crossing[0], crossing[1]);
	}
	// A deck (underside y 12) or a second tube above it: the map reaches down to the lower tube's floor (y 0).
	std::vector<CoverQuad> stacked(2, crossing[0]);
	stacked[0].buried = true;
	stacked[0].y = 6.0f;
	stacked[0].height = 6.0f;
	stacked[1].y = 12.0f;
	for (int k = 0; k < 4; ++k) {
		stacked[1].tunnel = k >= 2;
		stacked[1].buried = k >= 2;
		stacked[1].height = k >= 2 ? 5.0f : 0.0f;
		const std::vector<float> m = rasterize_cover(stacked, 0.0, 0.0, 1.0, 4, -1e4f);
		check(m[0] == 12.0f && m[1] == 1.0f && m[3] == -12.0f, "stacked covers: from the highest down to the lowest floor");
		std::swap(stacked[0], stacked[1]);
		const std::vector<float> n = rasterize_cover(stacked, 0.0, 0.0, 1.0, 4, -1e4f);
		check(n[0] == m[0] && n[3] == m[3], "stacked covers: in either order");
		std::swap(stacked[0], stacked[1]);
	}

	// Beyond the heightfield nothing is known to be covered.
	Structures far = s;
	for (auto &p : far.tunnels[0].points) {
		p[0] += 1000.0f;
	}
	check(same_meshes(build(far, BuildParams(), &hill), build(far)), "beyond the heightfield the tube stays drawn");

	// A vault whose crown is bare keeps its sides: seen from the side it must not be open.
	Structures vault = s;
	vault.tunnels[0].shape = ARCHED;
	const auto shoulder = ground([](double, double) { return 5.8; });
	check(same_meshes(build(vault, BuildParams(), &shoulder), build(vault)), "a vault with a bare crown keeps its sides");
	const Built bv = build(vault, BuildParams(), &hill);
	check(!std::isfinite(drawn_roof(bv, 100.0, 0.0)) && !drawn_wall(bv, 95.0, 1.0, 0.0), "a buried vault is left out");
}

// Hostile input: endless buried tubes must not cost endless ground look-ups.
void test_buried_budget() {
	Structures s;
	omnia::terrain::Heightfield hf;
	hf.width = hf.depth = 1025;
	hf.spacing = 90.0;
	hf.min_x = hf.min_z = -46000.0;
	hf.h.assign(1025 * 1025, 100.0f);
	for (int i = 0; i < 3000; ++i) {
		Tunnel t;
		t.flags = START_OPEN | END_OPEN | UNLIT;
		t.width = 60.0f;
		t.height = 6.0f;
		t.points = { { -45000.0f, 0.0f, float(i) }, { 45000.0f, 0.0f, float(i) } };
		s.tunnels.push_back(t);
	}
	Hole h;
	for (int k = 0; k < 4096; ++k) {
		const double a = 2.0 * M_PI * k / 4096.0;
		h.xz.push_back(float(45900.0 * std::cos(a)));
		h.xz.push_back(float(45900.0 * std::sin(a)));
	}
	s.holes.assign(16, h);
	hf.spacing = 0.09; // absurdly fine
	hf.min_x = hf.min_z = -46.0;
	const auto t0 = std::chrono::steady_clock::now();
	const Built b = build(s, BuildParams(), &hf);
	hf.spacing = 90.0;
	hf.min_x = hf.min_z = -46000.0;
	const Built c = build(s, BuildParams(), &hf);
	const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	check(ms < 20000.0 && b.triangles > 0 && c.triangles > 0, "3000 buried tubes of 90 km below 16 huge holes: " +
			std::to_string(int(ms)) + " ms");
}

void test_build() {
	std::printf("structures: mesher\n");
	const Structures s = sample();
	const Built b = build(s);
	std::string why;
	check(!b.meshes.empty() && b.triangles > 0, "meshes built (" + std::to_string(b.triangles) + " triangles)");
	check(meshes_sane(b, why), "all triangles finite, unit normals, clockwise from the front " + why);
	const Built again = build(s);
	bool same = again.meshes.size() == b.meshes.size();
	for (size_t i = 0; same && i < b.meshes.size(); ++i) {
		same = again.meshes[i].positions == b.meshes[i].positions && again.meshes[i].indices == b.meshes[i].indices;
	}
	check(same, "deterministic");
	bool has[M_COUNT] = {};
	for (const MeshPart &m : b.meshes) {
		has[m.material] = true;
	}
	check(has[M_CONCRETE] && has[M_STEEL] && has[M_LINING] && has[M_LAMP], "concrete, steel railing, tunnel lining, lamps");
	// Deck top: 5 cm below the road surface y = 10 across the whole width.
	check_near(collision_height(b, 0.0, 5.0), 9.95, 1e-4, "deck top collision at the centre");
	check_near(collision_height(b, 0.0, 5.0 - 3.9), 9.95, 1e-4, "deck top collision near the left (north) edge");
	check_near(collision_height(b, 0.0, 5.0 + 3.6), 9.95, 1e-4, "deck top collision inside the right (south) parapet");
	// Left = north (points run east): railing on the north side, concrete wall on the south.
	check(wall_between(b, 0.0, 9.95 + 1.0, 5.0, 0.0) && !wall_between(b, 0.0, 9.95 + 1.2, 5.0, 0.0),
			"railing collision on the left, 1.1 m high");
	check_near(collision_height(b, 0.0, 5.0 + 3.8), 9.95 + 0.9, 1e-3, "concrete parapet 0.9 m high on the right");
	check(wall_between(b, 0.0, 9.95 + 0.5, 5.0, 10.0), "concrete parapet collision on the right");
	// Piers are solid.
	check_near(collision_height(b, -10.0, 5.0, 9.0), 8.5, 1e-3, "pier top collision under the deck");
	// Tunnel: floor 5 cm below the road, ceiling 6 m above it.
	check_near(collision_height(b, 100.0, 0.0, 1.0), -0.05, 1e-4, "tunnel floor");
	check_near(collision_height(b, 100.0, 0.0), 5.95, 0.05, "tunnel crown 6 m above the road");
	check(b.lamps.size() == 10, "a lamp every 12 m in the 120 m tunnel (" + std::to_string(b.lamps.size()) + ")");
	size_t tunnel_cover = 0, deck_cover = 0;
	for (const CoverQuad &q : b.cover) {
		(q.tunnel ? tunnel_cover : deck_cover) += 1;
	}
	// Straight, even centrelines are simplified to their end points (one segment each).
	// Cover quads are at most 4 m long (sloped covers stay accurate): 60 m deck, 120 m tunnel.
	check(deck_cover == 15 && tunnel_cover == 30, "cover quads of at most 4 m (" + std::to_string(deck_cover) + ", " +
			std::to_string(tunnel_cover) + ")");
	Structures curved = s;
	for (size_t i = 0; i < curved.decks[0].points.size(); ++i) {
		const double t = double(i) / 30.0;
		curved.decks[0].points[i].z = float(5.0 + 20.0 * t * (1.0 - t)); // a bend (5 m off at mid-span)
		curved.decks[0].points[i].y = float(10.0 + 2.0 * std::sin(3.0 * t)); // and a vertical curve
	}
	// Straight, even centrelines are simplified to their end points; a curved one keeps its points.
	auto faces = [](const Built &bb) {
		size_t f = 0;
		for (const CollisionPart &c : bb.collision) {
			f += c.faces.size() / 9;
		}
		return f;
	};
	Structures straight_deck = s, curved_deck = curved;
	straight_deck.tunnels.clear();
	curved_deck.tunnels.clear();
	const size_t fs = faces(build(straight_deck)), fc = faces(build(curved_deck));
	check(fc > 5 * fs, "straight deck simplified, curved deck keeps its points (" + std::to_string(fs) + " vs " +
			std::to_string(fc) + " collision faces)");
	// Lining vertices carry the lamp light, the outer shell none.
	bool lining_lit = false;
	for (const MeshPart &m : b.meshes) {
		if (m.material == M_LINING) {
			lining_lit = m.colours[3] > 0.5f;
		}
	}
	check(lining_lit, "tunnel lining carries the lamp light in the vertex alpha");

	// Open ends: no portal or end faces there.
	Structures open = s;
	open.tunnels[0].flags = START_OPEN | END_OPEN;
	open.decks[0].flags = START_OPEN | END_OPEN;
	open.decks[0].supports.clear();
	const Built bo = build(open);
	check(bo.triangles < b.triangles, "open ends: fewer triangles (no portals, end faces)");
	check(collision_height(bo, 100.0, -63.0, 20.0) == -std::numeric_limits<double>::infinity(),
			"no portal collision beyond an open tunnel end");
	check(wall_between(b, 106.0, 2.0, -65.0, -55.0), "portal facade collision beside the opening");
	// The arched tunnel (9 m wide, vault from 2.4 m): the facade closes above every vault edge.
	for (double dx = -4.45; dx <= 4.45; dx += 0.05) {
		if (!wall_between(b, 100.0 + dx, 7.5, -65.0, -55.0)) {
			check(false, "facade above the vault at " + std::to_string(dx));
			break;
		}
	}
	check(!wall_between(b, 100.0, 2.0, -65.0, -55.0), "the portal opening is free");
	check(!wall_between(bo, 106.0, 2.0, -65.0, -55.0), "no facade at an open end");

	// With the ground: the facade reaches up to a hill 20 m above the road.
	omnia::terrain::Heightfield hill;
	hill.width = hill.depth = 101;
	hill.spacing = 2.0;
	hill.min_x = 0.0;
	hill.min_z = -100.0;
	hill.h.assign(101 * 101, 20.0f);
	const Built bh = build(s, BuildParams(), &hill);
	check(wall_between(bh, 106.0, 19.0, -65.0, -55.0) && !wall_between(b, 106.0, 19.0, -65.0, -55.0),
			"portal facade reaches up to the terrain (19 m) only when the ground is known");

	// NO_DECK_TOP: no top surface (and no collision there), the rest of the deck stays.
	Structures nt = s;
	nt.decks[0].flags = NO_DECK_TOP;
	const Built bnt = build(nt);
	check(collision_height(bnt, 0.0, 5.0, 12.0) < 9.0 && bnt.triangles > 0, "NO_DECK_TOP: no deck top collision");

	// A tunnel rising 7 % stays covered along its whole length (cover per piece of <= 4 m).
	Structures slope;
	Tunnel up = s.tunnels[0];
	up.points = { { 0.0f, 0.0f, 0.0f }, { 0.0f, 7.0f, -100.0f } }; // north, 7 m up over 100 m
	slope.tunnels.push_back(up);
	const Built bsl = build(slope);
	bool covered = true;
	for (double zz = -2.0; zz > -98.0; zz -= 3.0) {
		const double road = 7.0 * (-zz) / 100.0;
		const std::vector<float> c = rasterize_cover(bsl.cover, -16.0, zz - 0.5, 1.0, 32, -1e4f);
		const float cy = c[(size_t(0) * 32 + 16) * 4];
		covered = covered && cy > road + 1.0 && cy < road + 6.5;
	}
	check(covered, "a 7 % tunnel: cover between road + 1 m and the ceiling all along");

	// Culverts: a pipe with headwalls, no lamps or cover.
	Structures c;
	Tunnel pipe;
	pipe.carries = WATER;
	pipe.shape = PIPE;
	pipe.width = 1.0f;
	pipe.height = 1.0f;
	pipe.points = { { 0, 0, 0 }, { 0, 0, 12 } };
	c.tunnels.push_back(pipe);
	const Built bc = build(c);
	check(bc.lamps.empty() && bc.cover.empty() && bc.triangles > 0, "culvert: pipe without lamps or cover");
	check(meshes_sane(bc, why), "culvert triangles sane " + why);
	Structures lc = c;
	lc.tunnels[0].points = { { 0, 0, 0 }, { 0, 0, 20 }, { 0, 0, 40 } };
	bool middle = false, ends = false;
	for (const MeshPart &m : build(lc).meshes) {
		for (size_t v = 0; v < m.vertex_count(); ++v) {
			const double z = m.positions[v * 3 + 2] + m.centre_z;
			middle = middle || std::fabs(z - 20.0) < 10.0;
			ends = ends || z < 1.0 || z > 39.0;
		}
	}
	check(ends && !middle, "a long culvert is meshed only near its headwalls (buried in between)");

	// Truss bridge: steel members above the deck.
	Structures tr = s;
	tr.decks[0].structure = TRUSS;
	tr.decks[0].super_height = 6.0f;
	const Built bt = build(tr);
	check(bt.triangles > b.triangles && meshes_sane(bt, why), "truss bridge adds steel members " + why);

	// Cable-stayed: cables fan out from a pylon; tied arch: arch ribs over the span.
	Structures cs = s;
	cs.decks[0].structure = CABLE_STAYED;
	cs.decks[0].supports.push_back({ PYLON, CONCRETE, 0, 8.5f, 5, 0, 1.5708f, 3.0f, 2.0f });
	const Built bcs = build(cs);
	Structures plain_pylon = cs;
	plain_pylon.decks[0].structure = BEAM;
	check(bcs.triangles > build(plain_pylon).triangles && meshes_sane(bcs, why), "cable-stayed: cables " + why);
	// A pylon 12 m across the deck is an H: legs at its ends, the roadway between them free.
	Structures hp = cs;
	hp.decks[0].supports.back() = { PYLON, CONCRETE, 0, 8.5f, 5, 0, 1.5708f, 12.0f, 2.0f };
	const Built bh2 = build(hp);
	check(meshes_sane(bh2, why) && wall_between(bh2, 0.0, 11.0, -10.0, 20.0) == true,
			"H pylon: a leg blocks across the deck " + why);
	const double from[3] = { -8.0, 11.0, 5.0 }, east[3] = { 1.0, 0.0, 0.0 };
	check(ray(bh2, from, east) > 16.0, "H pylon: the roadway between the legs stays free above the deck");
	Structures ta = s;
	ta.decks[0].structure = TIED_ARCH;
	ta.decks[0].super_height = 8.0f;
	ta.decks[0].supports = { { ABUTMENT, CONCRETE, -30, 8.5f, 5, 0, 1.5708f, 8.0f, 2.0f },
		{ ABUTMENT, CONCRETE, 30, 8.5f, 5, 0, 1.5708f, 8.0f, 2.0f } };
	const Built bta = build(ta);
	check(meshes_sane(bta, why), "tied arch triangles sane " + why);
	// The rib crown (8 m over the 60 m span) is steel above the deck edge at the middle.
	bool crown = false;
	for (const MeshPart &m : bta.meshes) {
		for (size_t v = 0; m.material == M_STEEL && v < m.vertex_count(); ++v) {
			const double x = m.positions[v * 3] + m.centre_x, y = m.positions[v * 3 + 1];
			crown = crown || (std::fabs(x) < 2.5 && y > 9.95 + 7.5);
		}
	}
	check(crown, "tied arch: rib crown 8 m above the deck at mid-span");
}

void test_cover_and_holes() {
	std::printf("structures: cover raster, terrain holes\n");
	const Built b = build(sample());
	// 256 m x 256 m from (-128, -128) at 1 m.
	const std::vector<float> cover = rasterize_cover(b.cover, -128.0, -128.0, 1.0, 256, -1e4f);
	auto at = [&](double x, double z, int k) {
		const int c = int(std::floor(x + 128.0)), r = int(std::floor(z + 128.0));
		return cover[(size_t(r) * 256 + c) * 4 + k];
	};
	check_near(at(0.0, 5.0, 0), 9.95 - 0.45, 1e-3, "below the bridge: cover at the slab underside");
	check(at(0.0, 5.0, 1) == 0.0f, "a bridge is no tunnel");
	check(at(0.0, 30.0, 0) == -1e4f, "beside the bridge: uncovered");
	check_near(at(100.0, 0.0, 0), 5.95, 1e-3, "in the tunnel: cover at the ceiling");
	check(at(100.0, 0.0, 1) == 1.0f && at(100.0, 0.0, 2) > 0.5f, "tunnel flag and lamp light");
	check(at(100.0, 0.0, 3) == 6.0f && at(0.0, 5.0, 3) == 0.0f, "tunnel clear height (decks: 0)");

	std::vector<float> heights(21 * 21, 1.0f);
	// Grid of 21 x 21 samples 2 m apart from (-20, -20); a 4 m square hole in the middle.
	std::vector<Hole> holes(1);
	holes[0].xz = { -2, -2, 2, -2, 2, 2, -2, 2 };
	const size_t marked = punch_holes(heights, 21, 21, 2.0, -20.0, -20.0, holes, 2.0);
	// 3 x 3 samples on or in the square, plus those within 2 m of it: a 5 x 5 block without
	// its corners (2.83 m away).
	check(marked == 21, "collision hole: samples inside plus one spacing around (" + std::to_string(marked) + ")");
	check(std::isnan(heights[10 * 21 + 10]) && !std::isnan(heights[0]), "NaN inside, heights elsewhere");

	// Render holes: triangles whose centroid lies in the hole are dropped (LOD 0 and 1 only).
	omnia::terrain::Heightfield hf;
	hf.width = hf.depth = 65;
	hf.spacing = 2.0;
	hf.min_x = hf.min_z = -64.0;
	hf.h.assign(65 * 65, 0.0f);
	omnia::terrain::MeshParams p;
	p.lod_spacing = { 2.0, 8.0, 32.0 };
	const auto plain = omnia::terrain::mesh_terrain(hf, nullptr, nullptr, p, 1);
	p.holes = { { -10, -10, 10, -10, 10, 10, -10, 10 } };
	const auto holed = omnia::terrain::mesh_terrain(hf, nullptr, nullptr, p, 1);
	size_t lost[3] = {};
	for (size_t i = 0; i < plain.size(); ++i) {
		lost[plain[i].lod] += (plain[i].indices.size() - holed[i].indices.size()) / 3;
	}
	check(lost[0] == 200, "LOD 0 loses the 20 m x 20 m hole: 100 cells, 200 triangles (" + std::to_string(lost[0]) + ")");
	check(lost[1] > 0 && lost[2] == 0, "LOD 1 has the hole too, LOD 2 stays closed");

	// The scanline fills agree with a brute-force point test: a concave polygon with horizontal
	// edges, partly outside the grid, straddling chunk borders.
	{
		const std::vector<float> poly = { -30, -30, 10, -30, 10, -10, -10, -10, -10, 10, 40, 10, 40, 70, -30, 70 };
		std::vector<Hole> hs(1);
		hs[0].xz = poly;
		std::vector<float> g(65 * 65, 0.0f);
		punch_holes(g, 65, 65, 2.0, -64.0, -64.0, hs, 0.0);
		bool same = true;
		for (int r = 0; r < 65 && same; ++r) {
			for (int c = 0; c < 65 && same; ++c) {
				const double x = -64.0 + c * 2.0, z = -64.0 + r * 2.0;
				const bool on_edge = std::fmod(std::fabs(x) + 1e-9, 10.0) < 1e-6 || std::fmod(std::fabs(z) + 1e-9, 10.0) < 1e-6;
				same = on_edge || std::isnan(g[size_t(r) * 65 + c]) == inside(poly, x, z);
			}
		}
		check(same, "punch_holes inside = point-in-polygon (concave, horizontal edges, partly outside)");
		omnia::terrain::Heightfield chf;
		chf.width = chf.depth = 65;
		chf.spacing = 2.0;
		chf.min_x = chf.min_z = -64.0;
		chf.h.assign(65 * 65, 0.0f);
		omnia::terrain::MeshParams cp;
		cp.lod_spacing = { 2.0, 8.0, 32.0 };
		cp.chunk_size = 32.0; // 4 x 4 chunks: the polygon straddles chunk borders
		const auto full_mesh = omnia::terrain::mesh_terrain(chf, nullptr, nullptr, cp, 1);
		cp.holes = { poly };
		const auto holed_mesh = omnia::terrain::mesh_terrain(chf, nullptr, nullptr, cp, 1);
		size_t dropped = 0, expected = 0;
		for (size_t i = 0; i < full_mesh.size(); ++i) {
			if (full_mesh[i].lod == 0) {
				dropped += (full_mesh[i].indices.size() - holed_mesh[i].indices.size()) / 3;
			}
		}
		for (int r = 0; r < 64; ++r) {
			for (int c = 0; c < 64; ++c) {
				const double x0 = -64.0 + c * 2.0, z0 = -64.0 + r * 2.0;
				expected += inside(poly, x0 + 2.0 / 3.0, z0 + 2.0 / 3.0) ? 1 : 0;
				expected += inside(poly, x0 + 4.0 / 3.0, z0 + 4.0 / 3.0) ? 1 : 0;
			}
		}
		check(dropped == expected, "mesher drops exactly the triangles whose centroid is inside (" +
				std::to_string(dropped) + " / " + std::to_string(expected) + ")");
	}

	// Hostile but valid holes stay fast: 16 holes of MAX_HOLE_VERTICES vertices covering a
	// 1025 x 1025 grid (scanline fill, linear in rows x vertices).
	std::vector<Hole> big(16);
	for (Hole &h : big) {
		for (size_t k = 0; k < MAX_HOLE_VERTICES; ++k) {
			const double ang = 6.283185307 * double(k) / double(MAX_HOLE_VERTICES);
			h.xz.insert(h.xz.end(), { float(900 * std::cos(ang)), float(900 * std::sin(ang)) });
		}
	}
	std::vector<float> grid(1025 * 1025, 0.0f);
	const auto t0 = std::chrono::steady_clock::now();
	const size_t punched = punch_holes(grid, 1025, 1025, 1.6, -820.0, -820.0, big, 1.6);
	omnia::terrain::Heightfield bighf;
	bighf.width = bighf.depth = 1025;
	bighf.spacing = 1.6;
	bighf.min_x = bighf.min_z = -820.0;
	bighf.h.assign(1025 * 1025, 0.0f);
	omnia::terrain::MeshParams bp2;
	for (const Hole &h : big) {
		bp2.holes.push_back(h.xz);
	}
	const auto meshed = omnia::terrain::mesh_terrain(bighf, nullptr, nullptr, bp2, 1);
	const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	check(punched > 800000 && !meshed.empty() && ms < 3000.0,
			"16 holes x 4096 vertices over a 1025^2 grid: " + std::to_string(int(ms)) + " ms");
}

// The meshing budget caps hostile but valid input (very long decks with railings).
void test_budget() {
	std::printf("structures: budget\n");
	Structures s;
	for (int d = 0; d < 20; ++d) {
		Deck deck;
		deck.parapet[0] = deck.parapet[1] = RAILING;
		deck.structure = TRUSS;
		deck.super_height = 8.0f;
		for (int i = 0; i < 2; ++i) {
			deck.points.push_back({ float(-49000 + 98000 * i), 10.0f, float(d * 20), 4.0f, 4.0f, 1.5f });
		}
		s.decks.push_back(deck);
	}
	const auto t0 = std::chrono::steady_clock::now();
	const Built b = build(s);
	const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	check(b.truncated && b.triangles <= MAX_TRIANGLES + 16, "20 decks of 98 km with railings hit the triangle budget (" +
			std::to_string(b.triangles) + " triangles, " + std::to_string(int(ms)) + " ms)");
	check(!build(sample()).truncated, "normal input is not truncated");
}

} // namespace

void run_structures_tests() {
	test_budget();
	test_round_trip();
	test_build();
	test_buried_tubes();
	test_buried_budget();
	test_cover_and_holes();
}
