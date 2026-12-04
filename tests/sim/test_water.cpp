// Unit tests for the water part parser and mesher (src/water/water_mesher.{h,cpp}).

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <set>
#include <string>

#include "terrain/terrain_mesher.h"
#include "water/water_mesher.h"

#include "check.h"
#include "suites.h"

using namespace omnia::water;
using namespace omnia::sim::test;
namespace ot = omnia::terrain;

namespace {

std::vector<float> ring(std::initializer_list<std::array<double, 3>> pts) {
	std::vector<float> r;
	for (const auto &p : pts) {
		r.insert(r.end(), { float(p[0]), float(p[1]), float(p[2]) });
	}
	return r;
}

// Axis-aligned rectangle ring x0..x1, z0..z1 at height y (counter-clockwise from above).
std::vector<float> rect(double x0, double z0, double x1, double z1, double y) {
	return ring({ { x0, y, z0 }, { x0, y, z1 }, { x1, y, z1 }, { x1, y, z0 } });
}

Area area(uint8_t kind, std::vector<std::vector<float>> rings) {
	Area a;
	a.kind = kind;
	a.osm_type = 1;
	a.osm_id = 4242;
	a.rings = std::move(rings);
	return a;
}

Line line(uint8_t kind, uint8_t flags, float width, std::vector<float> pts) {
	Line l;
	l.kind = kind;
	l.flags = flags;
	l.osm_type = 1;
	l.osm_id = 77;
	l.width = width;
	l.points = std::move(pts);
	return l;
}

struct Totals {
	double area = 0.0; // m² seen from above
	size_t triangles = 0;
	size_t cw = 0; // clockwise from above (Godot front face up)
	size_t vertices = 0;
};

Totals totals(const std::vector<WaterChunk> &chunks, bool strips) {
	Totals t;
	for (const WaterChunk &c : chunks) {
		if (c.strip != strips) {
			continue;
		}
		t.vertices += c.vertex_count();
		const float *p = c.positions.data();
		for (size_t i = 0; i + 2 < c.indices.size(); i += 3) {
			const int32_t a = c.indices[i], b = c.indices[i + 1], d = c.indices[i + 2];
			const double cross = (double(p[b * 3]) - p[a * 3]) * (double(p[d * 3 + 2]) - p[a * 3 + 2]) -
					(double(p[b * 3 + 2]) - p[a * 3 + 2]) * (double(p[d * 3]) - p[a * 3]);
			t.area += std::fabs(cross) * 0.5;
			t.cw += cross > 0.0 ? 1 : 0;
			++t.triangles;
		}
	}
	return t;
}

// Calls f(x, y, z, colour[4], uv[2]) for every vertex in tile coordinates.
template <typename F> void each_vertex(const std::vector<WaterChunk> &chunks, bool strips, F f) {
	for (const WaterChunk &c : chunks) {
		if (c.strip != strips) {
			continue;
		}
		for (size_t i = 0; i < c.vertex_count(); ++i) {
			f(c.positions[i * 3] + c.centre_x, double(c.positions[i * 3 + 1]), c.positions[i * 3 + 2] + c.centre_z,
					&c.colours[i * 4], &c.uvs[i * 2]);
		}
	}
}

// Longest triangle edge seen from above.
double longest_edge(const std::vector<WaterChunk> &chunks) {
	double longest = 0.0;
	for (const WaterChunk &c : chunks) {
		for (size_t i = 0; i < c.indices.size(); i += 3) {
			for (int k = 0; k < 3; ++k) {
				const size_t a = size_t(c.indices[i + k]), b = size_t(c.indices[i + (k + 1) % 3]);
				longest = std::max(longest, std::hypot(double(c.positions[a * 3]) - c.positions[b * 3],
													double(c.positions[a * 3 + 2]) - c.positions[b * 3 + 2]));
			}
		}
	}
	return longest;
}

// A tile quad x0..x1, z0..z1 (NW, NE, SE, SW).
omnia::terrain::ClipQuad quad(double x0, double z0, double x1, double z1) {
	omnia::terrain::ClipQuad q;
	q.xz = { x0, z0, x1, z0, x1, z1, x0, z1 };
	return q;
}

bool parses(const std::vector<uint8_t> &bytes, std::string *why = nullptr) {
	WaterData d;
	const std::string err = parse(bytes.data(), bytes.size(), d);
	if (why) {
		*why = err;
	}
	return err.empty();
}

WaterData sample_data() {
	WaterData d;
	d.areas.push_back(area(AREA_LAKE, { rect(0, 0, 100, 80, 5.0), rect(40, 30, 60, 50, 5.0) }));
	d.lines.push_back(line(LINE_STREAM, FLAG_INTERMITTENT, 2.5f, ring({ { 0, 1, 0 }, { 10, 0.9, 5 }, { 20, 0.8, 5 } })));
	return d;
}

void test_round_trip() {
	std::printf("water: serialize / parse round trip\n");
	const WaterData d = sample_data();
	const std::vector<uint8_t> bytes = serialize(d);
	check(bytes.size() == 16 + (16 + 4 + 48 + 4 + 48) + (20 + 36), "packed layout size");
	WaterData back;
	check(parse(bytes.data(), bytes.size(), back).empty(), "parses");
	check(back.areas.size() == 1 && back.lines.size() == 1, "counts");
	check(back.areas[0].rings == d.areas[0].rings && back.areas[0].osm_id == 4242 && back.areas[0].osm_type == 1,
			"area rings and ids");
	check(back.lines[0].points == d.lines[0].points && back.lines[0].width == 2.5f &&
					back.lines[0].flags == FLAG_INTERMITTENT && back.lines[0].kind == LINE_STREAM,
			"line points, width, flags, kind");
}

void test_parse_rejects() {
	std::printf("water: parser refuses broken parts\n");
	const std::vector<uint8_t> good = serialize(sample_data());
	auto broken = [&](const char *what, auto edit) {
		std::vector<uint8_t> b = good;
		edit(b);
		std::string why;
		check(!parses(b, &why), std::string("refuses ") + what + (why.empty() ? "" : " (" + why + ")"));
	};
	auto set_u32 = [](std::vector<uint8_t> &b, size_t at, uint32_t v) { std::memcpy(b.data() + at, &v, 4); };
	auto set_f32 = [](std::vector<uint8_t> &b, size_t at, float v) { std::memcpy(b.data() + at, &v, 4); };
	const size_t area0 = 16, ring0 = area0 + 16, line0 = area0 + 16 + 4 + 48 + 4 + 48;
	broken("empty input", [](std::vector<uint8_t> &b) { b.clear(); });
	broken("a wrong magic", [](std::vector<uint8_t> &b) { b[0] = 'X'; });
	broken("another version", [&](std::vector<uint8_t> &b) { set_u32(b, 4, 2); });
	broken("a truncated part", [](std::vector<uint8_t> &b) { b.resize(b.size() - 1); });
	broken("trailing bytes", [](std::vector<uint8_t> &b) { b.push_back(0); });
	broken("an absurd area count", [&](std::vector<uint8_t> &b) { set_u32(b, 8, 0xFFFFFFFFu); });
	broken("an absurd line count", [&](std::vector<uint8_t> &b) { set_u32(b, 12, 0x10000000u); });
	broken("an unknown area kind", [&](std::vector<uint8_t> &b) { b[area0] = AREA_KINDS; });
	broken("an area without rings", [&](std::vector<uint8_t> &b) { set_u32(b, area0 + 4, 0); });
	broken("too many rings", [&](std::vector<uint8_t> &b) { set_u32(b, area0 + 4, uint32_t(MAX_RINGS + 1)); });
	broken("a ring of 2 vertices", [&](std::vector<uint8_t> &b) { set_u32(b, ring0, 2); });
	broken("a huge ring", [&](std::vector<uint8_t> &b) { set_u32(b, ring0, 0x7FFFFFFFu); });
	broken("a NaN vertex", [&](std::vector<uint8_t> &b) { set_f32(b, ring0 + 4, std::nanf("")); });
	broken("an infinite height", [&](std::vector<uint8_t> &b) {
		set_f32(b, ring0 + 8, std::numeric_limits<float>::infinity());
	});
	broken("a vertex beyond 50 km", [&](std::vector<uint8_t> &b) { set_f32(b, ring0 + 12, 60000.0f); });
	broken("a height beyond 10 km", [&](std::vector<uint8_t> &b) { set_f32(b, ring0 + 8, 20000.0f); });
	broken("an unknown line kind", [&](std::vector<uint8_t> &b) { b[line0] = LINE_KINDS; });
	broken("a line of 1 point", [&](std::vector<uint8_t> &b) { set_u32(b, line0 + 4, 1); });
	broken("a line of width 0", [&](std::vector<uint8_t> &b) { set_f32(b, line0 + 16, 0.0f); });
	broken("a line of NaN width", [&](std::vector<uint8_t> &b) { set_f32(b, line0 + 16, std::nanf("")); });
	broken("a line wider than 500 m", [&](std::vector<uint8_t> &b) { set_f32(b, line0 + 16, 501.0f); });
	WaterData none;
	check(parses(serialize(none)), "accepts a part without areas and lines");
	WaterData big;
	std::vector<float> r;
	for (size_t i = 0; i <= MAX_VERTICES_PER_AREA; ++i) {
		const double a = 6.283185307 * double(i) / double(MAX_VERTICES_PER_AREA + 1);
		r.insert(r.end(), { float(800.0 * std::cos(a)), 0.0f, float(800.0 * std::sin(a)) });
	}
	big.areas.push_back(area(AREA_LAKE, { r }));
	std::string why;
	const bool big_refused = !parses(serialize(big), &why);
	check(big_refused, "refuses an area above MAX_VERTICES_PER_AREA (" + why + ")");
	big.areas[0].rings[0].resize(MAX_VERTICES_PER_AREA * 3);
	check(parses(serialize(big)), "accepts an area of exactly MAX_VERTICES_PER_AREA");
	// Worst allowed outlines: 8 convex areas of MAX_VERTICES_PER_AREA vertices (earcut's bad case).
	WaterData circles;
	for (int k = 0; k < 8; ++k) {
		std::vector<float> c;
		for (size_t i = 0; i < MAX_VERTICES_PER_AREA; ++i) {
			const double a = 6.283185307 * double(i) / double(MAX_VERTICES_PER_AREA);
			c.insert(c.end(), { float(k * 3000.0 + 1400 * std::cos(a)), 0.0f, float(1400 * std::sin(a)) });
		}
		circles.areas.push_back(area(AREA_LAKE, { c }));
	}
	const bool circles_ok = parses(serialize(circles), &why);
	check(circles_ok, "accepts 8 areas of MAX_VERTICES_PER_AREA vertices " + why);
	const auto tc = std::chrono::steady_clock::now();
	const bool circles_meshed = !mesh_water(circles, MeshParams()).empty();
	const double cms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - tc).count();
	check(circles_meshed && cms < 2000.0, "... meshed in " + std::to_string(int(cms)) + " ms");
	// Islands: earcut bridges each hole into the outline. The worst allowed tile (4 areas of 1023
	// small holes each) must mesh quickly; one more ring in the tile is refused.
	WaterData holes;
	for (int k = 0; k < 4; ++k) {
		Area a = area(AREA_LAKE, { rect(k * 2000.0, 0, k * 2000.0 + 1600, 1600, 0.0) });
		for (int i = 0; i < 1023; ++i) {
			const double x = k * 2000.0 + 20 + (i % 32) * 48, z = 20 + (i / 32) * 48;
			a.rings.push_back(ring({ { x, 0, z }, { x + 10, 0, z }, { x, 0, z + 10 } }));
		}
		holes.areas.push_back(a);
	}
	const bool holes_ok = parses(serialize(holes), &why);
	check(holes_ok, "accepts 4 areas of 1023 islands " + why);
	const auto th = std::chrono::steady_clock::now();
	MeshStats hs;
	const auto holed = mesh_water(holes, MeshParams(), &hs);
	const double hms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - th).count();
	check(!holed.empty() && hs.areas_failed == 0 && hms < 2000.0, "... meshed in " + std::to_string(int(hms)) + " ms");
	holes.areas.push_back(area(AREA_POND, { rect(-100, -100, -50, -50, 0.0) }));
	const bool too_many = !parses(serialize(holes), &why);
	check(too_many, "refuses a tile above MAX_RINGS_TILE (" + why + ")");
	WaterData gap;
	gap.lines.push_back(line(LINE_STREAM, 0, 2.0f, ring({ { 0, 0, 0 }, { 30, 0, 40 }, { 30, 0, 90.5 } })));
	const bool gap_refused = !parses(serialize(gap), &why);
	check(gap_refused, "refuses line points more than 50 m apart (" + why + ")");
	gap.lines[0].points[7] = 1.0f;  // 50 m exactly, height changed
	gap.lines[0].points[8] = 90.0f;
	check(parses(serialize(gap)), "accepts 50 m");
}

void test_lake_with_island() {
	std::printf("water: lake with an island\n");
	WaterData d = sample_data();
	d.lines.clear();
	MeshStats stats;
	const std::vector<WaterChunk> chunks = mesh_water(d, MeshParams(), &stats);
	const Totals t = totals(chunks, false);
	check_near(t.area, 100.0 * 80.0 - 20.0 * 20.0, 1e-3, "area = outer - island");
	check(t.cw == t.triangles && t.triangles > 0, "every triangle faces up (clockwise from above)");
	check(stats.areas_failed == 0, "triangulated");
	bool flat = true, inside = true, still = true;
	each_vertex(chunks, false, [&](double x, double y, double z, const float *col, const float *) {
		flat = flat && std::fabs(y - 5.0) < 1e-5;
		inside = inside && x >= -1e-4 && x <= 100.0001 && z >= -1e-4 && z <= 80.0001 &&
				!(x > 40.001 && x < 59.999 && z > 30.001 && z < 49.999);
		still = still && col[0] == 0.5f && col[1] == 0.5f && col[2] == 0.0f && col[3] == 1.0f;
	});
	check(flat, "surface at the lake level");
	check(inside, "no vertex outside the lake or inside the island");
	check(still, "a lake does not flow, does not freeze, is opaque");
	check(longest_edge(chunks) > 32.0, "standing water keeps earcut's triangles (not refined)");
	WaterData river = d;
	river.areas[0].kind = AREA_RIVER;
	check_near(longest_edge(mesh_water(river, MeshParams())), 16.0, 16.0, "flowing water: no edge longer than 32 m");
	const std::vector<WaterChunk> again = mesh_water(d, MeshParams());
	bool same = again.size() == chunks.size();
	for (size_t i = 0; same && i < chunks.size(); ++i) {
		same = again[i].positions == chunks[i].positions && again[i].indices == chunks[i].indices &&
				again[i].colours == chunks[i].colours;
	}
	check(same, "deterministic");
}

void test_chunks() {
	std::printf("water: chunks of 256 m in the tile frame\n");
	WaterData d;
	d.areas.push_back(area(AREA_RIVER, { rect(-300, -10, 300, 10, 1.0) }));
	const std::vector<WaterChunk> chunks = mesh_water(d, MeshParams());
	std::set<int> cols;
	bool in_chunk = true;
	for (const WaterChunk &c : chunks) {
		cols.insert(c.col);
		for (size_t i = 0; i < c.indices.size(); i += 3) {
			double x = 0.0, z = 0.0;
			for (int k = 0; k < 3; ++k) {
				x += c.positions[size_t(c.indices[i + k]) * 3] / 3.0;
				z += c.positions[size_t(c.indices[i + k]) * 3 + 2] / 3.0;
			}
			in_chunk = in_chunk && std::fabs(x) <= 128.0 + 1e-3 && std::fabs(z) <= 128.0 + 1e-3;
		}
	}
	check(cols == std::set<int>{ -2, -1, 0, 1 }, "columns -2..1 (x = -300..300)");
	check(chunks.size() == 8, "rows -1 and 0 (z = -10..10)");
	check(in_chunk, "every triangle centroid within its chunk");
	check_near(totals(chunks, false).area, 600.0 * 20.0, 1e-3, "area kept");
}

// Two neighbouring tiles' pieces of one river, sharing the edge x = 100 with the importer's
// densified clip vertices: the mesher adds no vertices there, so the edges coincide exactly.
void test_seam() {
	std::printf("water: seam between two tiles' pieces\n");
	WaterData west, east;
	west.areas.push_back(area(AREA_RIVER,
			{ ring({ { 30, 2, 10 }, { 100, 2, 0 }, { 100, 2, 37.5 }, { 100, 2, 90 }, { 20, 2, 70 } }) }));
	east.areas.push_back(area(AREA_RIVER,
			{ ring({ { 100, 2, 0 }, { 180, 2, 15 }, { 170, 2, 95 }, { 100, 2, 90 }, { 100, 2, 37.5 } }) }));
	auto edge = [](const std::vector<WaterChunk> &chunks) {
		std::set<long> zs; // z (mm) of vertices on the shared edge
		each_vertex(chunks, false, [&](double x, double, double z, const float *, const float *) {
			if (std::fabs(x - 100.0) < 1e-4) {
				zs.insert(std::lround(z * 1000.0));
			}
		});
		return zs;
	};
	MeshParams pw, pe;
	pw.clip = pe.clip = true;
	pw.quad = quad(-100, -20, 100, 120);
	pe.quad = quad(100, -20, 300, 120);
	const auto ww = mesh_water(west, pw), ee = mesh_water(east, pe);
	const auto a = edge(ww), b = edge(ee);
	check(a == b && a == std::set<long>{ 0, 37500, 90000 }, "only the importer's vertices on the shared edge");
	check(longest_edge(ww) > 50.0 && longest_edge(ww) < 52.6, "the 52.5 m edge piece stays whole");
	auto ring_area = [](const std::vector<float> &r) {
		double sum = 0.0;
		for (size_t i = 0; i < r.size(); i += 3) {
			const size_t j = (i + 3) % r.size();
			sum += double(r[i]) * r[j + 2] - double(r[j]) * r[i + 2];
		}
		return std::fabs(sum) * 0.5;
	};
	check_near(totals(ww, false).area, ring_area(west.areas[0].rings[0]), 1e-3, "west area kept");
	check_near(totals(ee, false).area, ring_area(east.areas[0].rings[0]), 1e-3, "east area kept");
	// Without the quad the long edges are split like any other.
	const auto a2 = edge(mesh_water(west, MeshParams()));
	check(a2.size() > 3, "split without a tile quad");
	// Edges lean outwards with height (ellipsoid normal): at y = 640 m the edge x = 100 is at
	// 100 * (1 + 640 / R), still recognised.
	WaterData high = west;
	const float lean = float(100.0 * (1.0 + 640.0 / omnia::terrain::ClipQuad::EARTH_RADIUS));
	for (auto &r : high.areas[0].rings) {
		for (size_t i = 0; i < r.size(); i += 3) {
			r[i + 1] = 640.0f;
			if (r[i] == 100.0f) {
				r[i] = lean;
			}
		}
	}
	std::set<long> zs;
	each_vertex(mesh_water(high, pw), false, [&](double x, double, double z, const float *, const float *) {
		if (std::fabs(x - lean) < 1e-3) {
			zs.insert(std::lround(z * 1000.0));
		}
	});
	check(zs == std::set<long>{ 0, 37500, 90000 }, "a leaning edge is still the tile edge");
}

void test_river_flow_and_slope() {
	std::printf("water: river flow and slope\n");
	WaterData d;
	// River 600 m long falling 0.6 m to the east, centreline (IN_AREA) along it, bending north at the end.
	d.areas.push_back(area(AREA_RIVER, { ring({ { 0, 0.0, -40 }, { 0, 0.0, 40 }, { 600, -0.6, 40 }, { 600, -0.6, -40 } }) }));
	std::vector<float> centre; // points 50 m apart (the importer writes <= 10 m)
	for (int i = 0; i <= 12; ++i) {
		centre.insert(centre.end(), { float(i * 50.0), float(-0.05 * i), 0.0f });
	}
	d.lines.push_back(line(LINE_RIVER, FLAG_IN_AREA, 80.0f, centre));
	const std::vector<WaterChunk> chunks = mesh_water(d, MeshParams());
	check(totals(chunks, true).triangles == 0, "a centreline inside an area draws no strip");
	bool east = true, slope = true;
	each_vertex(chunks, false, [&](double x, double y, double, const float *col, const float *) {
		const double vx = (col[0] - 0.5) * FLOW_SCALE, vz = (col[1] - 0.5) * FLOW_SCALE;
		east = east && std::fabs(vx - area_speed(AREA_RIVER)) < 0.05 && std::fabs(vz) < 0.05;
		slope = slope && std::fabs(y - (-0.001 * x)) < 1e-4;
	});
	check(east, "flows east at the river speed");
	check(slope, "surface height interpolated along the river");

	WaterData lake = d;
	lake.areas[0].kind = AREA_POND;
	bool still = true, freeze = true;
	each_vertex(mesh_water(lake, MeshParams()), false, [&](double, double, double, const float *col, const float *) {
		still = still && col[0] == 0.5f && col[1] == 0.5f;
		freeze = freeze && col[2] == 1.0f;
	});
	check(still, "standing water ignores centrelines");
	check(freeze, "ponds are marked as freezing");

	WaterData far = d;
	for (size_t i = 2; i < far.lines[0].points.size(); i += 3) {
		far.lines[0].points[i] = 2000.0f;
	}
	bool none = true;
	each_vertex(mesh_water(far, MeshParams()), false, [&](double, double, double, const float *col, const float *) {
		none = none && col[0] == 0.5f && col[1] == 0.5f;
	});
	check(none, "no flow beyond flow_reach");
}

// Terrain with bumps between its samples' grid lines, to catch strips below the mesh.
ot::Heightfield bumpy(int n, double spacing, double min_xz) {
	ot::Heightfield hf;
	hf.width = hf.depth = n;
	hf.spacing = spacing;
	hf.min_x = hf.min_z = min_xz;
	for (int r = 0; r < n; ++r) {
		for (int c = 0; c < n; ++c) {
			const double x = min_xz + c * spacing, z = min_xz + r * spacing;
			hf.h.push_back(float(0.3 * std::sin(x * 0.7) + 0.2 * std::cos(z * 1.3) + 0.01 * x));
		}
	}
	return hf;
}

void test_mesh_height() {
	std::printf("water: terrain mesh height matches the terrain mesher\n");
	const ot::Heightfield hf = bumpy(301, 1.6, -240.0); // 480 m, chunks of 160 samples, LOD 0 step 2-3
	ot::MeshParams mp;
	const auto chunks = ot::mesh_terrain(hf, nullptr, nullptr, mp, 1);
	double worst = 0.0;
	size_t n = 0;
	for (const auto &c : chunks) {
		if (c.lod != 0) {
			continue;
		}
		const size_t top = size_t(c.grid_rows) * c.grid_cols;
		for (size_t i = 0; i + 2 < c.indices.size(); i += 3) {
			if (size_t(c.indices[i]) >= top || size_t(c.indices[i + 1]) >= top || size_t(c.indices[i + 2]) >= top) {
				continue; // skirt
			}
			// Vertices and the centroid of every grid triangle lie on mesh_height.
			double cx = 0, cy = 0, cz = 0;
			for (int k = 0; k < 3; ++k) {
				const size_t v = size_t(c.indices[i + k]);
				const double x = c.positions[v * 3] + c.centre_x, y = c.positions[v * 3 + 1], z = c.positions[v * 3 + 2] + c.centre_z;
				worst = std::max(worst, std::fabs(ot::mesh_height(hf, mp, 0, x, z) - y));
				cx += x / 3;
				cy += y / 3;
				cz += z / 3;
			}
			worst = std::max(worst, std::fabs(ot::mesh_height(hf, mp, 0, cx, cz) - cy));
			++n;
		}
	}
	check(n > 1000, "LOD 0 triangles found");
	check_near(worst, 0.0, 1e-4, "mesh_height on every LOD 0 vertex and triangle centroid");
	const double lod1 = ot::mesh_height(hf, mp, 1, 10.3, -20.7);
	check(std::isfinite(lod1), "other LODs work too");
	check(std::isfinite(ot::mesh_height(hf, mp, 0, std::nan(""), 0.0)), "NaN input stays on the grid");
}

void test_strip() {
	std::printf("water: stream strip\n");
	const ot::Heightfield hf = bumpy(201, 1.6, -160.0);
	MeshParams mp;
	mp.terrain = &hf;
	WaterData d;
	// Surface well below the terrain: the strip must be lifted onto the mesh.
	d.lines.push_back(line(LINE_STREAM, 0, 2.0f, ring({ { -100, -5, 3 }, { -20, -5, 3 }, { 40, -5, 33 } })));
	const std::vector<WaterChunk> chunks = mesh_water(d, mp);
	const Totals t = totals(chunks, true);
	const double length = 80.0 + std::hypot(60.0, 30.0);
	check(t.cw == t.triangles && t.triangles > 0, "strip triangles face up");
	check(std::fabs(t.area - 2.0 * length) < 0.5, "area ~ width x length (" + std::to_string(t.area) + ")");
	check(totals(chunks, false).triangles == 0, "no area meshes");
	bool lifted = true, alpha = true, uv = true;
	double max_v = 0.0;
	each_vertex(chunks, true, [&](double x, double y, double z, const float *col, const float *tex) {
		lifted = lifted && y >= ot::mesh_height(hf, mp.terrain_params, 0, x, z) + mp.lift - 1e-4;
		alpha = alpha && (tex[0] == 0.5f ? col[3] == 1.0f : col[3] == 0.0f);
		uv = uv && (tex[0] == 0.0f || tex[0] == 0.5f || tex[0] == 1.0f);
		max_v = std::max(max_v, double(tex[1]));
	});
	check(lifted, "every vertex above the finest terrain mesh");
	check(alpha, "banks transparent, middle opaque");
	check(uv, "u across 0 / 0.5 / 1");
	check_near(max_v, length, 1e-3, "v = metres along the flow");
	// Triangle edges at most strip_step long along the flow (they follow the terrain).
	double longest = 0.0;
	for (const WaterChunk &c : chunks) {
		for (size_t i = 0; i < c.indices.size(); i += 3) {
			for (int k = 0; k < 3; ++k) {
				const size_t a = size_t(c.indices[i + k]), b = size_t(c.indices[i + (k + 1) % 3]);
				if (c.uvs[a * 2] == c.uvs[b * 2]) { // along the strip
					longest = std::max(longest, double(std::fabs(c.uvs[a * 2 + 1] - c.uvs[b * 2 + 1])));
				}
			}
		}
	}
	check(longest <= mp.strip_step + 1e-3, "segments at most strip_step long");
	bool flows = true;
	each_vertex(chunks, true, [&](double x, double, double, const float *col, const float *) {
		if (x < -30.0) {
			flows = flows && std::fabs((col[0] - 0.5) * FLOW_SCALE - line_speed(LINE_STREAM)) < 1e-2;
		}
	});
	check(flows, "flows along the line");
}

void test_strip_seam() {
	std::printf("water: a stream cut at a tile edge meets itself\n");
	WaterData west, east;
	// Cut at x = 50 on the segment (0,0)-(100,40): cut point (50, 20).
	west.lines.push_back(line(LINE_STREAM, 0, 3.0f, ring({ { -30, 1, -10 }, { 0, 1, 0 }, { 50, 1, 20 } })));
	east.lines.push_back(line(LINE_STREAM, 0, 3.0f, ring({ { 50, 1, 20 }, { 100, 1, 40 }, { 120, 1, 90 } })));
	auto end_row = [](const std::vector<WaterChunk> &chunks) {
		std::set<std::pair<long, long>> pts;
		each_vertex(chunks, true, [&](double x, double, double z, const float *, const float *) {
			if (std::hypot(x - 50.0, z - 20.0) < 1.6) {
				pts.insert({ std::lround(x * 1000), std::lround(z * 1000) });
			}
		});
		return pts;
	};
	const auto a = end_row(mesh_water(west, MeshParams())), b = end_row(mesh_water(east, MeshParams()));
	check(a.size() == 3 && a == b, "the same three vertices at the cut");
}

void test_budget() {
	std::printf("water: output budget\n");
	WaterData d;
	d.areas.push_back(area(AREA_SEA, { rect(-49000, -49000, 49000, 49000, 0.0) }));
	MeshStats stats;
	const auto t0 = std::chrono::steady_clock::now();
	const std::vector<WaterChunk> chunks = mesh_water(d, MeshParams(), &stats);
	check(!stats.over_budget && totals(chunks, false).vertices <= 8, "a 98 km sea piece stays two triangles");
	WaterData river = d;
	river.areas[0].kind = AREA_RIVER;
	MeshStats s1;
	const std::vector<WaterChunk> capped = mesh_water(river, MeshParams(), &s1);
	const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	check(!s1.over_budget && !capped.empty() && totals(capped, false).vertices <= 4 * (MAX_REFINE_VERTICES + 4),
			"a 98 km river piece: refinement stops at its cap, the tile still loads");
	check(ms < 5000.0, "both within seconds (" + std::to_string(int(ms)) + " ms)");
	// Many large rivers: refinement shares one budget per tile.
	WaterData many;
	for (int i = 0; i < 40; ++i) {
		const double x0 = -40000.0 + i * 2000.0;
		many.areas.push_back(area(AREA_RIVER, { rect(x0, -40000, x0 + 1500, 40000, 0.0) }));
	}
	MeshStats s4;
	const auto t2 = std::chrono::steady_clock::now();
	const std::vector<WaterChunk> shared = mesh_water(many, MeshParams(), &s4);
	const double ms2 = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t2).count();
	check(!s4.over_budget && totals(shared, false).vertices <= 4 * (MAX_REFINE_VERTICES_TILE + 40 * 4),
			"40 large rivers: refinement stops at the tile budget (" + std::to_string(totals(shared, false).vertices) +
					" vertices)");
	check(ms2 < 3000.0, "... within " + std::to_string(int(ms2)) + " ms");
	// A centreline zigzagging 262 k times inside one 100 m cell next to a big river: the flow
	// lookups must not scan every segment for every vertex (took 185 s before the per-cell cap).
	WaterData dense;
	std::vector<float> outline;
	for (size_t i = 0; i < MAX_VERTICES_PER_AREA; ++i) {
		const double a = 6.283185307 * double(i) / double(MAX_VERTICES_PER_AREA);
		outline.insert(outline.end(), { float(50 + 2000 * std::cos(a)), 0.0f, float(50 + 2000 * std::sin(a)) });
	}
	dense.areas.push_back(area(AREA_RIVER, { outline }));
	std::vector<float> zig;
	for (int i = 0; i < 262143; ++i) {
		zig.insert(zig.end(), { float(10 + (i % 2) * 40), 0.0f, float(10 + 80 * std::fabs((i % 2000) / 1000.0 - 1.0)) });
	}
	dense.lines.push_back(line(LINE_RIVER, FLAG_IN_AREA, 10.0f, zig));
	std::string dense_why;
	const bool dense_ok = parses(serialize(dense), &dense_why);
	check(dense_ok, "the dense centreline is a valid part " + dense_why);
	const auto td = std::chrono::steady_clock::now();
	MeshStats ds;
	const bool dense_meshed = !mesh_water(dense, MeshParams(), &ds).empty();
	const double dms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - td).count();
	check(dense_meshed && dms < 3000.0, "a centreline piled into one grid cell meshes in " + std::to_string(int(dms)) + " ms");
	// A long hostile stream (200 k points 50 m apart = 10 000 km of 2 m strip rows) is refused
	// before the rows are allocated.
	WaterData stream;
	std::vector<float> pts;
	for (int i = 0; i < 200000; ++i) {
		const double a = i * 0.001;
		pts.insert(pts.end(), { float(std::fmod(i * 50.0, 90000.0) - 45000.0), 0.0f, float(std::sin(a) * 40000.0) });
	}
	stream.lines.push_back(line(LINE_STREAM, 0, 2.0f, pts));
	MeshStats s3;
	const auto t1 = std::chrono::steady_clock::now();
	check(mesh_water(stream, MeshParams(), &s3).empty() && s3.over_budget, "a hostile 10 000 km stream is refused");
	check(std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t1).count() < 1000.0,
			"... right away");
	WaterData degenerate;
	degenerate.areas.push_back(area(AREA_LAKE, { ring({ { 0, 0, 0 }, { 10, 0, 0 }, { 20, 0, 0 } }) }));
	MeshStats s2;
	check(mesh_water(degenerate, MeshParams(), &s2).empty(), "a degenerate ring yields nothing");
}

} // namespace

void run_water_tests() {
	test_round_trip();
	test_parse_rejects();
	test_lake_with_island();
	test_chunks();
	test_seam();
	test_river_flow_and_slope();
	test_mesh_height();
	test_strip();
	test_strip_seam();
	test_budget();
}
