// Unit tests for the constrained ground part (src/ground/ground_mesher.{h,cpp}, ADR 0018).

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "ground/ground_mesher.h"
#include "terrain/terrain_mesher.h"

#include "check.h"
#include "suites.h"

using namespace omnia::ground;
using namespace omnia::sim::test;
namespace ot = omnia::terrain;

namespace {

const std::vector<std::string> NAMES = { "ground", "road", "sidewalk", "path", "paved", "paving", "gravel", "sand",
	"rail", "water", "hole" };

std::vector<ClassInfo> infos() {
	std::vector<ClassInfo> c;
	for (const std::string &n : NAMES) {
		c.push_back(class_info(n));
	}
	return c;
}

uint8_t cls(const std::string &name) {
	return uint8_t(std::find(NAMES.begin(), NAMES.end(), name) - NAMES.begin());
}

struct RingSpec {
	std::vector<uint32_t> idx;
	std::vector<int32_t> h;
};

struct FaceSpec {
	uint8_t cls;
	std::vector<RingSpec> rings;
};

void put32(std::vector<uint8_t> &b, uint32_t v) {
	for (int i = 0; i < 4; ++i) {
		b.push_back(uint8_t(v >> (8 * i)));
	}
}

// The writer side of ground.bin v1 (the importer's GroundPart.encode).
std::vector<uint8_t> encode(const std::vector<int32_t> &xz, const std::vector<FaceSpec> &faces, uint32_t version = 1) {
	std::vector<uint8_t> b = { 'O', 'B', 'G', 'D' };
	put32(b, version);
	put32(b, uint32_t(xz.size() / 2));
	put32(b, uint32_t(faces.size()));
	for (int32_t v : xz) {
		put32(b, uint32_t(v));
	}
	for (const FaceSpec &f : faces) {
		b.push_back(f.cls);
		b.push_back(0);
		b.push_back(uint8_t(f.rings.size()));
		b.push_back(uint8_t(f.rings.size() >> 8));
		for (const RingSpec &r : f.rings) {
			put32(b, uint32_t(r.idx.size()));
		}
		for (const RingSpec &r : f.rings) {
			for (uint32_t i : r.idx) {
				put32(b, i);
			}
			for (int32_t h : r.h) {
				put32(b, uint32_t(h));
			}
		}
	}
	return b;
}

// Terrain: a tilted plane (bilinear interpolation reproduces it exactly).
double plane(double x, double z) {
	return 300.0 + 0.01 * x + 0.005 * z;
}

ot::Heightfield field() {
	ot::Heightfield hf;
	hf.spacing = 1.6;
	hf.min_x = -16.0;
	hf.min_z = -16.0;
	hf.width = 181;
	hf.depth = 181;
	hf.h.resize(size_t(hf.width) * hf.depth);
	for (int r = 0; r < hf.depth; ++r) {
		for (int c = 0; c < hf.width; ++c) {
			hf.h[size_t(r) * hf.width + c] = float(plane(hf.min_x + c * hf.spacing, hf.min_z + r * hf.spacing));
		}
	}
	return hf;
}

int32_t mm(double m) {
	return int32_t(std::llround(m * 1000.0));
}

// One 256 m chunk: a ground face over the tile quad with a hole for a road (40..140 m x
// 100..108 m) and the sidewalk beside it (108..111 m, 12 cm higher: a kerb).
struct Scene {
	std::vector<int32_t> xz;
	std::vector<FaceSpec> faces;
	std::vector<std::array<double, 3>> road_ring; // x, y, z of the road's ring vertices
};

Scene scene() {
	Scene s;
	const double P[][2] = { { 0, 0 }, { 256, 0 }, { 256, 256 }, { 0, 256 }, // Q0-Q3
		{ 40, 100 }, { 140, 100 }, { 140, 108 }, { 40, 108 }, // R0-R3
		{ 140, 111 }, { 40, 111 } }; // S2, S3
	for (const auto &p : P) {
		s.xz.push_back(mm(p[0]));
		s.xz.push_back(mm(p[1]));
	}
	auto road_h = [&](uint32_t i) { return mm(plane(P[i][0], P[i][1])); };
	auto walk_h = [&](uint32_t i) { return mm(plane(P[i][0], P[i][1]) + 0.12); };
	const int32_t HF = HEIGHTFIELD;
	s.faces.push_back({ cls("ground"), { { { 0, 1, 2, 3 }, { HF, HF, HF, HF } },
										 { { 4, 7, 9, 8, 6, 5 }, { road_h(4), walk_h(7), walk_h(9), walk_h(8), walk_h(6), road_h(5) } } } });
	s.faces.push_back({ cls("road"), { { { 4, 5, 6, 7 }, { road_h(4), road_h(5), road_h(6), road_h(7) } } } });
	s.faces.push_back({ cls("sidewalk"), { { { 7, 6, 8, 9 }, { walk_h(7), walk_h(6), walk_h(8), walk_h(9) } } } });
	for (uint32_t i : { 4u, 5u, 6u, 7u }) {
		s.road_ring.push_back({ P[i][0], road_h(i) * 1e-3, P[i][1] });
	}
	return s;
}

// x/z area of a surface's triangles whose normal points up (skirts and walls excluded).
double up_area(const Surface &s, double *min_ny = nullptr) {
	double a = 0.0;
	double lowest = 1.0;
	for (size_t t = 0; t + 2 < s.indices.size(); t += 3) {
		const float *p[3];
		for (int k = 0; k < 3; ++k) {
			p[k] = &s.positions[size_t(s.indices[t + k]) * 3];
		}
		// Godot's front normal (c - a) x (b - a); its y is twice the x/z area seen from above.
		const double ux = p[2][0] - p[0][0], uz = p[2][2] - p[0][2];
		const double vx = p[1][0] - p[0][0], vz = p[1][2] - p[0][2];
		const double ny = uz * vx - ux * vz;
		if (std::abs(ny) < 1e-9) {
			continue; // vertical (wall, skirt)
		}
		lowest = std::min(lowest, ny);
		a += ny * 0.5;
	}
	if (min_ny) {
		*min_ny = lowest;
	}
	return a;
}

void test_decode() {
	std::printf("ground: decode\n");
	const Scene s = scene();
	const std::vector<ClassInfo> c = infos();
	Part part;
	std::string err;
	std::vector<uint8_t> b = encode(s.xz, s.faces);
	check(decode(b.data(), b.size(), c, part, err), "a valid part decodes (" + err + ")");
	check(part.vertex_count() == 10 && part.faces.size() == 3, "10 vertices, 3 faces");
	check(part.faces[0].rings() == 2 && part.faces[0].h[0] == HEIGHTFIELD, "ground face: 2 rings, heightfield outer ring");

	auto refused = [&](std::vector<uint8_t> bytes, const std::string &what) {
		Part p;
		std::string e;
		check(!decode(bytes.data(), bytes.size(), c, p, e) && !e.empty(), "refused: " + what + " (" + e + ")");
	};
	std::vector<uint8_t> bad = b;
	bad[0] = 'X';
	refused(bad, "bad magic");
	refused(encode(s.xz, s.faces, 2), "version 2");
	bad = b;
	bad.push_back(0);
	refused(bad, "trailing byte");
	refused(std::vector<uint8_t>(b.begin(), b.end() - 1), "truncated");
	refused(std::vector<uint8_t>(b.begin(), b.begin() + 10), "truncated header");
	std::vector<FaceSpec> f = s.faces;
	f[1].cls = uint8_t(NAMES.size());
	refused(encode(s.xz, f), "class beyond the class list");
	f = s.faces;
	f[1].rings[0].idx = { 4, 5 };
	f[1].rings[0].h = { 0, 0 };
	refused(encode(s.xz, f), "ring with 2 vertices");
	f = s.faces;
	f[1].rings[0].idx[0] = 10;
	refused(encode(s.xz, f), "vertex index out of range");
	f = s.faces;
	f[1].rings[0].h[0] = HEIGHTFIELD;
	refused(encode(s.xz, f), "heightfield height on a road");
	f = s.faces;
	f[1].rings.clear();
	refused(encode(s.xz, f), "face without rings");
	// A huge face count with no bytes behind it must not allocate.
	bad = encode(s.xz, {});
	bad[12] = 0xff;
	bad[13] = 0xff;
	bad[14] = 0xff;
	bad[15] = 0x7f;
	refused(bad, "absurd face count");

	// check(): vertices must lie on the terrain, and the point estimate stays bounded.
	const ot::Heightfield hf = field();
	Params params;
	std::string e;
	check(omnia::ground::check(part, hf, params, e), "the scene fits its terrain (" + e + ")");
	Part far = part;
	far.xz[0] = 2000000000; // 2000 km east
	check(!omnia::ground::check(far, hf, params, e) && !e.empty(), "a vertex far off the terrain is refused (" + e + ")");
	// Overlapping copies of a tile-sized face: each gets its own samples, so the estimate counts per face.
	std::vector<FaceSpec> many(3000, s.faces[0]);
	std::vector<uint8_t> big_part = encode(s.xz, many);
	Part overlap;
	check(decode(big_part.data(), big_part.size(), c, overlap, e), "3000 overlapping faces decode");
	e.clear();
	check(!omnia::ground::check(overlap, hf, params, e) && !e.empty(), "overlapping faces exceed the point budget (" + e + ")");
	// Ring orientation: outer positive, holes negative.
	std::vector<FaceSpec> f2 = s.faces;
	std::reverse(f2[1].rings[0].idx.begin(), f2[1].rings[0].idx.end());
	std::reverse(f2[1].rings[0].h.begin(), f2[1].rings[0].h.end());
	refused(encode(s.xz, f2), "clockwise outer ring");
	f2 = s.faces;
	std::reverse(f2[0].rings[1].idx.begin(), f2[0].rings[1].idx.end());
	std::reverse(f2[0].rings[1].h.begin(), f2[0].rings[1].h.end());
	refused(encode(s.xz, f2), "counter-clockwise hole");
}

void test_mesh() {
	std::printf("ground: mesh\n");
	const Scene s = scene();
	const std::vector<ClassInfo> c = infos();
	Part part;
	std::string err;
	const std::vector<uint8_t> b = encode(s.xz, s.faces);
	decode(b.data(), b.size(), c, part, err);
	const ot::Heightfield hf = field();
	Params params;
	Stats st;
	const std::vector<Chunk> chunks = mesh_ground(part, c, hf, nullptr, nullptr, params, 1, &st);
	check(chunks.size() == 3, "one chunk, three LODs (" + std::to_string(chunks.size()) + ")");
	if (chunks.size() != 3) {
		return;
	}
	check(chunks[0].row == 0 && chunks[0].col == 0 && chunks[0].lod == 0, "chunk 0/0 LOD 0 first");
	check_near(chunks[0].centre_x, 128.0, 1e-9, "chunk centre x");
	check(st.faces == 3 && st.faces_failed == 0, "3 faces meshed, none failed");
	check(st.nonmanifold_edges == 0 && st.boundary_edges == 4, "4 boundary edges (the quad), no non-manifold edge");
	check(st.walls == 3, "3 walls: the kerb and the two road ends (" + std::to_string(st.walls) + ")");
	check(st.steiner > 2000, "heightfield samples inside the ground face (" + std::to_string(st.steiner) + ")");
	check(st.step_mismatches == 0, "no terrain step without a wall");

	const Chunk &c0 = chunks[0];
	double min_ny = 0.0;
	const double area = up_area(c0.surfaces[KIND_TERRAIN], &min_ny) + up_area(c0.surfaces[KIND_ROAD]) +
			up_area(c0.surfaces[KIND_SIDEWALK]);
	check_near(area, 256.0 * 256.0, 0.5, "the faces cover the quad exactly once");
	check(min_ny > 0.0, "every ground triangle faces up");
	check_near(up_area(c0.surfaces[KIND_ROAD]), 800.0, 1e-3, "road area 100 x 8 m");
	check_near(up_area(c0.surfaces[KIND_SIDEWALK]), 300.0, 1e-3, "sidewalk area 100 x 3 m");

	// Terrain vertices follow the plane (skirts excepted), road vertices keep their heights.
	const Surface &t = c0.surfaces[KIND_TERRAIN];
	double worst = 0.0;
	size_t below = 0;
	for (size_t i = 0; i < t.vertex_count(); ++i) {
		const double x = t.positions[i * 3] + c0.centre_x, y = t.positions[i * 3 + 1], z = t.positions[i * 3 + 2] + c0.centre_z;
		const double e = y - plane(x, z);
		if (e < -1.0) {
			++below; // skirt
			continue;
		}
		if (x > 39.9 && x < 140.1 && z > 99.9 && z < 111.1) {
			continue; // pinned to the road / sidewalk
		}
		worst = std::max(worst, std::abs(e));
	}
	check(worst < 1e-3, "terrain vertices on the heightfield (worst " + std::to_string(worst) + " m)");
	check(below > 0, "skirts hang below the tile edge");
	// The ground meets the road edge: every road ring vertex is also a terrain vertex at the same height.
	size_t met = 0;
	for (const auto &r : s.road_ring) {
		for (size_t i = 0; i < t.vertex_count(); ++i) {
			if (std::abs(t.positions[i * 3] + c0.centre_x - r[0]) < 1e-4 &&
					std::abs(t.positions[i * 3 + 2] + c0.centre_z - r[2]) < 1e-4 &&
					std::abs(t.positions[i * 3 + 1] - r[1]) < 1e-4) {
				++met;
				break;
			}
		}
	}
	check(met == 2, "the ground meets both road corners away from the sidewalk at road height (" + std::to_string(met) + ")");

	// Walls face the lower side: the kerb (z = 108) faces the road (-z).
	const Surface &w = c0.surfaces[KIND_WALL];
	check(w.triangle_count() == 4, "kerb quad + two end triangles = 4 wall triangles (" + std::to_string(w.triangle_count()) + ")");
	bool kerb_faces_road = false;
	for (size_t i = 0; i < w.vertex_count(); ++i) {
		if (std::abs(w.positions[i * 3 + 2] + c0.centre_z - 108.0) < 1e-4 && std::abs(w.positions[i * 3] + c0.centre_x - 90.0) > 49.0) {
			kerb_faces_road = kerb_faces_road || w.normals[i * 3 + 2] < -0.99f;
		}
	}
	check(kerb_faces_road, "the kerb wall faces the road");
	for (size_t tri = 0; tri + 2 < w.indices.size(); tri += 3) {
		const float *p[3];
		for (int k = 0; k < 3; ++k) {
			p[k] = &w.positions[size_t(w.indices[tri + k]) * 3];
		}
		const double u[3] = { p[2][0] - p[0][0], p[2][1] - p[0][1], p[2][2] - p[0][2] };
		const double v[3] = { p[1][0] - p[0][0], p[1][1] - p[0][1], p[1][2] - p[0][2] };
		const double n[3] = { u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0] };
		const float *vn = &w.normals[size_t(w.indices[tri]) * 3];
		check(n[0] * vn[0] + n[1] * vn[1] + n[2] * vn[2] > 0.0, "wall triangle " + std::to_string(tri / 3) + " is wound towards its normal");
	}

	// Collision: the LOD 0 triangles of every surface, walls included, skirts left out.
	size_t skirt_tris = 0;
	for (size_t tri = 0; tri + 2 < t.indices.size(); tri += 3) {
		bool low = false;
		for (int k = 0; k < 3; ++k) {
			const size_t i = size_t(t.indices[tri + k]);
			low = low || t.positions[i * 3 + 1] - plane(t.positions[i * 3] + c0.centre_x, t.positions[i * 3 + 2] + c0.centre_z) < -1.0;
		}
		skirt_tris += low ? 1 : 0;
	}
	size_t all = 0;
	for (const Surface &sf : c0.surfaces) {
		all += sf.triangle_count();
	}
	check(c0.collision.size() == (all - skirt_tris) * 9, "collision = LOD 0 triangles without skirts");
	check(chunks[1].collision.empty() && chunks[2].collision.empty(), "no collision for LOD 1/2");

	// Coarser LODs: fewer triangles; LOD 2 draws the road inside the terrain surface, no walls.
	check(st.triangles[1] < st.triangles[0] && st.triangles[2] < st.triangles[1], "LOD 1 and 2 are coarser");
	check(chunks[1].surfaces[KIND_ROAD].triangle_count() > 0 && chunks[1].surfaces[KIND_WALL].triangle_count() > 0,
			"LOD 1 keeps roads and walls");
	check(chunks[2].surfaces[KIND_ROAD].triangle_count() == 0 && chunks[2].surfaces[KIND_WALL].triangle_count() == 0,
			"LOD 2 merges roads into the terrain, no walls");
	check_near(up_area(chunks[2].surfaces[KIND_TERRAIN]), 256.0 * 256.0, 0.5, "LOD 2 terrain covers the whole quad");
	check(chunks[2].surfaces[KIND_TERRAIN].triangle_count() < 200, "LOD 2 is the outline filled with 64 m samples (" +
					std::to_string(chunks[2].surfaces[KIND_TERRAIN].triangle_count()) + " triangles)");

	// Same result on several threads.
	const std::vector<Chunk> again = mesh_ground(part, c, hf, nullptr, nullptr, params, 4);
	bool same = again.size() == chunks.size();
	for (size_t i = 0; same && i < chunks.size(); ++i) {
		for (int k = 0; same && k < KIND_COUNT; ++k) {
			same = again[i].surfaces[size_t(k)].positions == chunks[i].surfaces[size_t(k)].positions &&
					again[i].surfaces[size_t(k)].indices == chunks[i].surfaces[size_t(k)].indices;
		}
		same = same && again[i].collision == chunks[i].collision;
	}
	check(same, "deterministic across thread counts");
}

void test_chunks_and_bad_faces() {
	std::printf("ground: chunk lines, holes, broken faces\n");
	// Two ground faces split by the chunk line x = 256 and a hole face: the shared edge is split
	// at the same grid points on both sides, the hole is not meshed and gets no skirt.
	const double P[][2] = { { 0, 0 }, { 256, 0 }, { 512, 0 }, { 512, 256 }, { 256, 256 }, { 0, 256 }, // 0-5
		{ 50, 50 }, { 60, 50 }, { 60, 60 }, { 50, 60 } }; // hole 6-9
	std::vector<int32_t> xz;
	for (const auto &p : P) {
		xz.push_back(mm(p[0]));
		xz.push_back(mm(p[1]));
	}
	const int32_t HF = HEIGHTFIELD;
	std::vector<FaceSpec> faces = {
		{ cls("ground"), { { { 0, 1, 4, 5 }, { HF, HF, HF, HF } }, { { 6, 9, 8, 7 }, { HF, HF, HF, HF } } } },
		{ cls("gravel"), { { { 1, 2, 3, 4 }, { HF, HF, HF, HF } } } },
		{ cls("hole"), { { { 6, 7, 8, 9 }, { HF, HF, HF, HF } } } },
	};
	const std::vector<ClassInfo> c = infos();
	Part part;
	std::string err;
	std::vector<uint8_t> b = encode(xz, faces);
	check(decode(b.data(), b.size(), c, part, err), "decodes");
	ot::Heightfield hf = field();
	hf.width = 341; // up to 528 m
	hf.h.resize(size_t(hf.width) * hf.depth);
	for (int r = 0; r < hf.depth; ++r) {
		for (int k = 0; k < hf.width; ++k) {
			hf.h[size_t(r) * hf.width + k] = float(plane(hf.min_x + k * hf.spacing, hf.min_z + r * hf.spacing));
		}
	}
	Params params;
	params.lods = 1;
	Stats st;
	const std::vector<Chunk> chunks = mesh_ground(part, c, hf, nullptr, nullptr, params, 2, &st);
	check(chunks.size() == 2 && chunks[0].col == 0 && chunks[1].col == 1, "two chunks side by side");
	check(st.boundary_edges == 6, "the outer edges only are boundary (" + std::to_string(st.boundary_edges) + ")");
	if (chunks.size() != 2) {
		return;
	}
	const double a0 = up_area(chunks[0].surfaces[KIND_TERRAIN]), a1 = up_area(chunks[1].surfaces[KIND_TERRAIN]);
	check_near(a0, 256.0 * 256.0 - 100.0, 0.5, "left chunk covers its square minus the hole");
	check_near(a1, 256.0 * 256.0, 0.5, "right chunk covers its square");
	// Vertices on x = 256: the same z values on both sides (no T-junction, no crack).
	auto on_line = [](const Chunk &ch) {
		std::vector<long long> z;
		const Surface &s = ch.surfaces[KIND_TERRAIN];
		for (size_t i = 0; i < s.vertex_count(); ++i) {
			if (std::abs(s.positions[i * 3] + ch.centre_x - 256.0) < 1e-4 && s.normals[i * 3 + 1] > 0.5f &&
					s.positions[i * 3 + 1] > plane(256.0, s.positions[i * 3 + 2] + ch.centre_z) - 1.0) {
				z.push_back(std::llround((s.positions[i * 3 + 2] + ch.centre_z) * 1e4));
			}
		}
		std::sort(z.begin(), z.end());
		z.erase(std::unique(z.begin(), z.end()), z.end());
		return z;
	};
	const auto l0 = on_line(chunks[0]), l1 = on_line(chunks[1]);
	check(l0 == l1 && l0.size() > 50, "the chunk line has the same split points on both sides (" +
					std::to_string(l0.size()) + " / " + std::to_string(l1.size()) + ")");
	// Both chunks hang a skirt below the shared line (neighbours may be at another LOD).
	for (const Chunk &ch : chunks) {
		const Surface &sf = ch.surfaces[KIND_TERRAIN];
		bool skirt = false;
		for (size_t i = 0; i < sf.vertex_count(); ++i) {
			skirt = skirt || (std::abs(sf.positions[i * 3] + ch.centre_x - 256.0) < 1e-4 &&
									 sf.positions[i * 3 + 1] < plane(256.0, sf.positions[i * 3 + 2] + ch.centre_z) - 1.0);
		}
		check(skirt, "chunk " + std::to_string(ch.col) + " has a skirt on the chunk line");
	}

	// A self-intersecting road ring (a bow tie) fails — never resolved, never a crash.
	const double Q[][2] = { { 0, 0 }, { 256, 0 }, { 256, 256 }, { 0, 256 }, { 100, 100 }, { 120, 120 }, { 120, 100 }, { 100, 130 } };
	xz.clear();
	for (const auto &p : Q) {
		xz.push_back(mm(p[0]));
		xz.push_back(mm(p[1]));
	}
	faces = { { cls("ground"), { { { 0, 1, 2, 3 }, { HF, HF, HF, HF } } } },
		{ cls("road"), { { { 4, 5, 6, 7 }, { 300000, 300000, 300000, 300000 } } } } };
	b = encode(xz, faces);
	check(decode(b.data(), b.size(), c, part, err), "a bow tie with positive net area decodes (" + err + ")");
	Stats bad;
	const std::vector<Chunk> out = mesh_ground(part, c, hf, nullptr, nullptr, params, 1, &bad);
	check(bad.faces == 1 && bad.faces_failed == 1, "the crossing ring fails, the other face meshes (" +
					std::to_string(bad.faces) + " meshed, " + std::to_string(bad.faces_failed) + " failed)");
	// Many crossing faces cost nothing extra: each fails at the first try.
	std::vector<FaceSpec> stars(400, faces[1]);
	stars.insert(stars.begin(), faces[0]);
	b = encode(xz, stars);
	check(decode(b.data(), b.size(), c, part, err), "400 crossing faces decode");
	Stats many;
	mesh_ground(part, c, hf, nullptr, nullptr, params, 1, &many);
	check(many.faces_failed == 400, "all 400 crossing faces fail (" + std::to_string(many.faces_failed) + ")");
}

void test_class_info() {
	std::printf("ground: classes\n");
	check(class_info("road").role == Role::DECIDED && class_info("road").kind == KIND_ROAD, "road: decided asphalt");
	check(class_info("path").role == Role::DECIDED && class_info("path").kind == KIND_SIDEWALK, "path: decided paving");
	check(class_info("paved").role == Role::TERRAIN && class_info("paved").kind == KIND_ROAD, "paved: terrain heights, asphalt");
	check(class_info("hole").role == Role::HOLE, "hole");
	check(class_info("lava").role == Role::TERRAIN && class_info("lava").kind == KIND_TERRAIN, "unknown name: terrain");
}

} // namespace

void run_ground_tests() {
	test_decode();
	test_mesh();
	test_chunks_and_bad_faces();
	test_class_info();
}
