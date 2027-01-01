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
	// The plane is flat for the coarse grid: away from the road only every 6th sample stays.
	check(st.steiner > 600 && st.steiner < 1500, "heightfield samples inside the ground face, the coarse grid on flat ground (" +
					std::to_string(st.steiner) + ")");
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
	check(chunks[1].surfaces[KIND_ROAD].triangle_count() > 0 && chunks[1].surfaces[KIND_WALL].triangle_count() == 0,
			"LOD 1 keeps roads, walls only at LOD 0");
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
	{
		// Chunk jobs one by one, in another order and on several threads, equal the whole tile.
		TileMesher tm;
		Params p3 = params;
		p3.lods = 3;
		const std::vector<Chunk> all = mesh_ground(part, c, hf, nullptr, nullptr, p3, 2);
		check(tm.init(part, c, hf, nullptr, nullptr, p3), "TileMesher prepares the two chunks");
		const std::vector<Chunk> shuffled = tm.mesh({ { 0, 1, 2 }, { 0, 0, 0 }, { 0, 1, 0 }, { 0, 0, 2 }, { 0, 1, 1 }, { 0, 0, 1 } }, 3);
		bool same = all.size() == 6 && shuffled.size() == 6;
		for (const Chunk &a : shuffled) {
			for (const Chunk &b : all) {
				if (a.col == b.col && a.lod == b.lod) {
					same = same && a.collision == b.collision;
					for (int k = 0; k < KIND_COUNT; ++k) {
						same = same && a.surfaces[size_t(k)].positions == b.surfaces[size_t(k)].positions &&
								a.surfaces[size_t(k)].indices == b.surfaces[size_t(k)].indices &&
								a.surfaces[size_t(k)].normals == b.surfaces[size_t(k)].normals;
					}
				}
			}
		}
		check(same, "two chunks x three LODs meshed as shuffled single jobs on 3 threads equal mesh_ground");
	}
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

// Stage 3: outline simplification for LOD 1, the coarse LOD 0 grid, tile edges that neighbours
// share exactly, and meshing chunk by chunk.
void test_stage3() {
	std::printf("ground: stage 3 (simplified outlines, coarse grid, shared tile edges, chunk jobs)\n");
	const std::vector<ClassInfo> c = infos();
	const int32_t HF = HEIGHTFIELD;
	// A road R (x 20..230, z 100..) whose lower edge has a vertex every 5 m and whose upper edge
	// A'-K-B' bumps up to K (70, 110.4); above it a sidewalk strip S up to the edge A-U1-U2-U3-B
	// (z 110.3 / 110.5 / 110.3 / 110.5 / 110.3) and a paved area P above that. Simplifying S's
	// upper edge to its chord A-B (z = 110.3) would pass below K: it must be reverted. The road's
	// straight lower edge collapses to one segment.
	std::vector<int32_t> xz;
	auto vtx = [&](double x, double z) {
		xz.push_back(mm(x));
		xz.push_back(mm(z));
		return uint32_t(xz.size() / 2 - 1);
	};
	const uint32_t q0 = vtx(0, 0), q1 = vtx(256, 0), q2 = vtx(256, 256), q3 = vtx(0, 256);
	std::vector<uint32_t> bottom;
	for (int x = 20; x <= 230; x += 5) {
		bottom.push_back(vtx(x, 100));
	}
	const uint32_t b1 = vtx(230, 108), k = vtx(70, 110.4), a1 = vtx(20, 108);
	const uint32_t bb = vtx(230, 110.3), u3 = vtx(180, 110.5), u2 = vtx(125, 110.3), u1 = vtx(70, 110.5), aa = vtx(20, 110.3);
	const uint32_t p2 = vtx(230, 120), p3 = vtx(20, 120);
	auto h = [&](uint32_t i) { return mm(plane(xz[i * 2] * 1e-3, xz[i * 2 + 1] * 1e-3)); };
	auto ring = [&](const std::vector<uint32_t> &idx) {
		RingSpec r;
		r.idx = idx;
		for (uint32_t i : idx) {
			r.h.push_back(i == p2 || i == p3 ? HF : h(i));
		}
		return r;
	};
	std::vector<uint32_t> road_idx = bottom, outline = bottom;
	road_idx.insert(road_idx.end(), { b1, k, a1 });
	outline.insert(outline.end(), { b1, bb, p2, p3, aa, a1 });
	const RingSpec road = ring(road_idx), strip = ring({ a1, k, b1, bb, u3, u2, u1, aa }),
				   paved = ring({ aa, u1, u2, u3, bb, p2, p3 }), hole = ring(std::vector<uint32_t>(outline.rbegin(), outline.rend()));
	std::vector<FaceSpec> faces = { { cls("ground"), { { { q0, q1, q2, q3 }, { HF, HF, HF, HF } }, hole } },
		{ cls("road"), { road } }, { cls("sidewalk"), { strip } }, { cls("paved"), { paved } } };
	Part part;
	std::string err;
	std::vector<uint8_t> b = encode(xz, faces);
	check(decode(b.data(), b.size(), c, part, err), "stage-3 scene decodes (" + err + ")");
	const ot::Heightfield hf = field();
	Params params;
	Stats st;
	std::vector<Chunk> chunks = mesh_ground(part, c, hf, nullptr, nullptr, params, 1, &st);
	check(chunks.size() == 3 && st.faces_failed == 0 && st.outlines_failed == 0, "three LODs, nothing failed");
	check(st.simplified_removed >= 41, "the straight road edge loses its 41 inner vertices at LOD 1 (" +
					std::to_string(st.simplified_removed) + ")");
	check(st.simplified_reverted >= 1, "the strip edge that would cross the road's bump is reverted (" +
					std::to_string(st.simplified_reverted) + ")");
	if (chunks.size() == 3) {
		check(chunks[1].surfaces[KIND_ROAD].vertex_count() < chunks[0].surfaces[KIND_ROAD].vertex_count() / 4,
				"LOD 1 road has far fewer vertices (" + std::to_string(chunks[1].surfaces[KIND_ROAD].vertex_count()) + " vs " +
						std::to_string(chunks[0].surfaces[KIND_ROAD].vertex_count()) + ")");
		bool u2_kept = false;
		const Surface &sw = chunks[1].surfaces[KIND_SIDEWALK];
		for (size_t i = 0; i < sw.vertex_count(); ++i) {
			u2_kept = u2_kept || (std::abs(sw.positions[i * 3] + 128.0 - 125.0) < 1e-3 && std::abs(sw.positions[i * 3 + 2] + 128.0 - 110.3) < 1e-3);
		}
		check(u2_kept, "LOD 1 keeps the strip's upper edge whole (the reverted chain)");
		check_near(up_area(chunks[1].surfaces[KIND_ROAD]) + up_area(chunks[1].surfaces[KIND_SIDEWALK]) +
						up_area(chunks[1].surfaces[KIND_TERRAIN]),
				256.0 * 256.0, 0.5, "LOD 1 still covers the chunk exactly");
	}

	// The crossing check's bounds: past them nothing is simplified (the output is full detail).
	for (int bound = 0; bound < 2; ++bound) {
		Params tight = params;
		Params none = params;
		none.simplify_from = 3; // no simplification at all
		if (bound == 0) {
			tight.simplify_max_tests = 1;
		} else {
			tight.simplify_max_cell = 1;
		}
		Stats ts2, ns;
		const std::vector<Chunk> t2 = mesh_ground(part, c, hf, nullptr, nullptr, tight, 1, &ts2);
		const std::vector<Chunk> n2 = mesh_ground(part, c, hf, nullptr, nullptr, none, 1, &ns);
		const std::string what = bound == 0 ? "pair-test budget" : "per-cell cap";
		bool same = t2.size() == n2.size();
		for (size_t i = 0; same && i < t2.size(); ++i) {
			for (int k = 0; k < KIND_COUNT; ++k) {
				same = same && t2[i].surfaces[size_t(k)].positions == n2[i].surfaces[size_t(k)].positions;
			}
		}
		check(ts2.simplified_removed == 0 && ts2.faces_failed == 0 && same,
				what + " exceeded: nothing simplified, output equals full detail (removed " + std::to_string(ts2.simplified_removed) + ")");
	}

	// Chunk jobs: one chunk meshed alone equals the same chunk of the whole tile.
	TileMesher tm;
	Stats ts;
	check(tm.init(part, c, hf, nullptr, nullptr, params, &ts) && tm.ready() && tm.chunks().size() == 1, "TileMesher prepares one chunk");
	const std::vector<Chunk> alone = tm.mesh({ { 0, 0, 1 }, { 0, 0, 0 }, { 5, 5, 0 } }, 2, &ts);
	check(alone.size() == 2 && alone[0].lod == 1 && alone[1].lod == 0, "jobs come back in the order asked, empty chunks left out");
	if (alone.size() == 2 && chunks.size() == 3) {
		bool same = alone[1].collision == chunks[0].collision && alone[0].surfaces[KIND_TERRAIN].indices == chunks[1].surfaces[KIND_TERRAIN].indices;
		for (int kk = 0; kk < KIND_COUNT; ++kk) {
			same = same && alone[1].surfaces[size_t(kk)].positions == chunks[0].surfaces[size_t(kk)].positions;
		}
		check(same, "a chunk meshed alone is bit-identical to the whole-tile mesh");
	}
	check(tm.memory() > 0, "TileMesher reports its memory");

	// The coarse grid keeps every sample where the ground is not flat.
	ot::Heightfield bumpy = field();
	for (int r = 0; r < bumpy.depth; ++r) {
		for (int cc = 0; cc < bumpy.width; ++cc) {
			bumpy.h[size_t(r) * bumpy.width + cc] += float(0.5 * std::sin(r * 0.9) * std::cos(cc * 1.3));
		}
	}
	Stats flat_st, bumpy_st, full_st;
	mesh_ground(part, c, hf, nullptr, nullptr, params, 1, &flat_st);
	mesh_ground(part, c, bumpy, nullptr, nullptr, params, 1, &bumpy_st);
	Params full = params;
	full.coarse_step = 0;
	mesh_ground(part, c, hf, nullptr, nullptr, full, 1, &full_st);
	check(flat_st.steiner * 2 < full_st.steiner, "flat ground: the coarse grid needs far fewer samples (" +
					std::to_string(flat_st.steiner) + " vs " + std::to_string(full_st.steiner) + ")");
	check(bumpy_st.steiner > full_st.steiner * 8 / 10, "bumpy ground keeps (nearly) every sample (" + std::to_string(bumpy_st.steiner) + " vs " +
					std::to_string(full_st.steiner) + ")");

	// Water strips on a ground tile lie on the envelope of both diagonals of the LOD 0 grid.
	bool above = true, touches = false;
	for (int i = 0; i < 400; ++i) {
		const double x = 3.0 + i * 0.61, z = 7.0 + i * 0.37;
		const double e = ot::grid_envelope(bumpy, 3, x, z);
		const double d = 3 * bumpy.spacing;
		const int c0 = int(std::floor((x - bumpy.min_x) / d)) * 3, r0 = int(std::floor((z - bumpy.min_z) / d)) * 3;
		const double tx = (x - bumpy.min_x - c0 * bumpy.spacing) / d, tz = (z - bumpy.min_z - r0 * bumpy.spacing) / d;
		const double a = bumpy.at(r0, c0), b2 = bumpy.at(r0, c0 + 3), c2 = bumpy.at(r0 + 3, c0), dd = bumpy.at(r0 + 3, c0 + 3);
		const double bc = tx + tz <= 1 ? a + tx * (b2 - a) + tz * (c2 - a) : dd + (1 - tx) * (c2 - dd) + (1 - tz) * (b2 - dd);
		const double ad = tx >= tz ? a + tx * (b2 - a) + tz * (dd - b2) : a + tz * (c2 - a) + tx * (dd - c2);
		above = above && e >= bc - 1e-9 && e >= ad - 1e-9;
		touches = touches || std::abs(e - std::max(bc, ad)) < 1e-9;
	}
	check(above && touches, "grid_envelope lies on the higher of both diagonals of the sample grid");

	// ... and the meshed LOD 0 ground never rises above ground_ceiling (bumps and twisted cells:
	// a saddle), away from rings (decided heights; edge split points at fine heightfield heights).
	ot::Heightfield rough = bumpy;
	for (int r = 0; r < rough.depth; ++r) {
		for (int cc = 0; cc < rough.width; ++cc) {
			const double x = rough.min_x + cc * rough.spacing, z = rough.min_z + r * rough.spacing;
			rough.h[size_t(r) * rough.width + cc] += float(0.0004 * (x - 128.0) * (z - 60.0)); // saddle: every cell twisted
		}
	}
	Stats rs;
	const std::vector<Chunk> rc = mesh_ground(part, c, rough, nullptr, nullptr, params, 1, &rs);
	double worst = -1e9;
	size_t tested = 0;
	for (const Chunk &ch : rc) {
		if (ch.lod != 0) {
			continue;
		}
		const Surface &t = ch.surfaces[KIND_TERRAIN];
		for (size_t tri = 0; tri + 2 < t.indices.size(); tri += 3) {
			double px[3], py[3], pz[3];
			bool near_decided = false;
			for (int k = 0; k < 3; ++k) {
				const size_t i = size_t(t.indices[tri + k]) * 3;
				px[k] = t.positions[i] + ch.centre_x;
				py[k] = t.positions[i + 1];
				pz[k] = t.positions[i + 2] + ch.centre_z;
				// Beside the road (decided heights) or on the tile edge (split points at fine heights).
				near_decided = near_decided || (px[k] > 15 && px[k] < 235 && pz[k] > 95 && pz[k] < 125) || px[k] < 5 ||
						px[k] > 251 || pz[k] < 5 || pz[k] > 251;
			}
			if (near_decided || py[0] < ot::ground_ceiling(rough, params.lod_step[0], params.coarse_step, 0.0, px[0], pz[0]) - 1.0) {
				continue; // beside the road (decided heights), or a skirt
			}
			for (const double w : { 1.0 / 3.0, 0.5 }) { // centroid and an edge midpoint
				const double x = w == 0.5 ? (px[0] + px[1]) * 0.5 : (px[0] + px[1] + px[2]) / 3.0;
				const double y = w == 0.5 ? (py[0] + py[1]) * 0.5 : (py[0] + py[1] + py[2]) / 3.0;
				const double z = w == 0.5 ? (pz[0] + pz[1]) * 0.5 : (pz[0] + pz[1] + pz[2]) / 3.0;
				const double e = y - ot::ground_ceiling(rough, params.lod_step[0], params.coarse_step, params.coarse_tol, x, z);
				worst = std::max(worst, e);
				++tested;
			}
		}
	}
	check(tested > 1000 && worst <= 1e-4, "the meshed LOD 0 ground stays below ground_ceiling (" + std::to_string(tested) +
					" points, worst " + std::to_string(worst) + " m)");

	{
		// A high tile far from its frame origin: at 4000 m the shared edge leans ~1 m off the
		// quad's corner lines (y * d / R), more than the 0.5 m base tolerance. It is still
		// recognised as the seamless north side (no skirt at LOD 0).
		const double R = 6371000.0, H = 4000.0, X0 = 1000.0;
		ot::Heightfield high;
		high.spacing = 1.6;
		high.min_x = high.min_z = X0 - 16.0;
		high.width = high.depth = 181;
		high.h.assign(size_t(high.width) * high.depth, float(H));
		std::vector<int32_t> hx;
		auto hv = [&](double x, double z) {
			hx.push_back(mm(x));
			hx.push_back(mm(z));
			return uint32_t(hx.size() / 2 - 1);
		};
		RingSpec ring;
		for (int x = 0; x <= 256; x += 32) {
			const double px = X0 + x, d = std::hypot(px, X0);
			ring.idx.push_back(hv(px, X0 - 0.3 - H * d / R)); // outside the corner line by 0.3 m + the lean
			ring.h.push_back(mm(H));
		}
		ring.idx.push_back(hv(X0 + 256, X0 + 256));
		ring.h.push_back(HF);
		ring.idx.push_back(hv(X0, X0 + 256));
		ring.h.push_back(HF);
		std::vector<uint8_t> hb = encode(hx, { { cls("ground"), { ring } } });
		Part hp;
		check(decode(hb.data(), hb.size(), c, hp, err), "high tile decodes (" + err + ")");
		Params ph;
		ph.chunk_size = 2048.0; // one chunk
		ph.lods = 1;
		ph.has_quad = true;
		ph.quad = { { { X0, X0 }, { X0 + 256, X0 }, { X0 + 256, X0 + 256 }, { X0, X0 + 256 } } };
		ph.seamless = 1;
		Stats hs;
		const std::vector<Chunk> hc = mesh_ground(hp, c, high, nullptr, nullptr, ph, 1, &hs);
		size_t north_skirt = 0;
		if (hc.size() == 1) {
			const Surface &t = hc[0].surfaces[KIND_TERRAIN];
			for (size_t i = 0; i < t.vertex_count(); ++i) {
				const double x = t.positions[i * 3] + hc[0].centre_x, y = t.positions[i * 3 + 1], z = t.positions[i * 3 + 2] + hc[0].centre_z;
				north_skirt += (y < H - 1.0 && z < X0 + 1.0 && x > X0 + 1.0 && x < X0 + 255.0) ? 1 : 0;
			}
		}
		check(hc.size() == 1 && hs.faces_failed == 0 && north_skirt == 0,
				"a high tile's leaning shared edge is still seamless (" + std::to_string(north_skirt) + " skirt vertices)");
	}

	// Shared tile edges: the north side (z = 0) carries decided heights every 32 m (as the importer
	// writes them when both tiles have the part), 0.5 m above the terrain to tell them apart.
	xz.clear();
	std::vector<uint32_t> north;
	for (int x = 0; x <= 256; x += 32) {
		north.push_back(vtx(x, 0));
	}
	const uint32_t e2 = vtx(256, 256), e3 = vtx(0, 256);
	RingSpec outer;
	outer.idx = north;
	outer.idx.push_back(e2);
	outer.idx.push_back(e3);
	for (uint32_t i : outer.idx) {
		outer.h.push_back(xz[i * 2 + 1] == 0 ? h(i) + 500 : HF);
	}
	b = encode(xz, { { cls("ground"), { outer } } });
	check(decode(b.data(), b.size(), c, part, err), "tile-edge scene decodes (" + err + ")");
	params.has_quad = true;
	params.quad = { { { 0, 0 }, { 256, 0 }, { 256, 256 }, { 0, 256 } } };
	params.seamless = 1; // the north side meets a neighbour with its own ground
	Stats es;
	chunks = mesh_ground(part, c, hf, nullptr, nullptr, params, 1, &es);
	check(chunks.size() == 3 && es.faces_failed == 0 && es.outlines_failed == 0, "tile-edge scene meshes");
	for (const Chunk &ch : chunks) {
		const Surface &t = ch.surfaces[KIND_TERRAIN];
		size_t on = 0, bad_x = 0, skirt_n = 0, skirt_s = 0, bad_y = 0;
		for (size_t i = 0; i < t.vertex_count(); ++i) {
			const double x = t.positions[i * 3] + ch.centre_x, y = t.positions[i * 3 + 1], z = t.positions[i * 3 + 2] + ch.centre_z;
			if (y < plane(x, z) - 1.0) {
				skirt_n += std::abs(z) < 1e-3 && x > 1.0 && x < 255.0 ? 1 : 0; // the side skirts end at the corners
				skirt_s += std::abs(z - 256.0) < 1e-3 ? 1 : 0;
				continue;
			}
			if (std::abs(z) < 1e-3) {
				++on;
				bad_x += std::abs(std::fmod(x, 32.0)) > 1e-3 ? 1 : 0;
				bad_y += std::abs(y - plane(x, z) - 0.5) > 2e-3 ? 1 : 0;
			}
		}
		const std::string lod = "LOD " + std::to_string(ch.lod);
		check(on >= 9 && bad_x == 0, lod + ": the shared edge keeps exactly its own vertices, no grid splits (" +
						std::to_string(on) + " on it, " + std::to_string(bad_x) + " extra)");
		check(bad_y == 0, lod + ": the shared edge keeps its decided heights (" + std::to_string(bad_y) + " off)");
		// LOD 0 meets the neighbour exactly; coarser LODs drop the walls and keep a skirt everywhere.
		check((ch.lod == 0 ? skirt_n == 0 : skirt_n > 0) && skirt_s > 0,
				lod + (ch.lod == 0 ? ": no skirt on the seamless side at LOD 0" : ": skirts on every side") + " (" +
						std::to_string(skirt_n) + " / " + std::to_string(skirt_s) + ")");
	}
}

void test_class_info() {
	std::printf("ground: classes\n");
	check(class_info("road").role == Role::DECIDED && class_info("road").kind == KIND_ROAD, "road: decided asphalt");
	check(class_info("path").role == Role::DECIDED && class_info("path").kind == KIND_SIDEWALK, "path: decided paving");
	check(class_info("paved").role == Role::TERRAIN && class_info("paved").kind == KIND_ROAD, "paved: terrain heights, asphalt");
	check(class_info("hole").role == Role::HOLE, "hole");
	check(class_info("lava").role == Role::TERRAIN && class_info("lava").kind == KIND_TERRAIN, "unknown name: terrain");
}

void test_compare_products() {
	std::printf("ground: exact comparison of products\n");
	const int64_t big = (int64_t(1) << 32) - 1; // the largest difference of two int32
	check(compare_products(big, big, big, big) == 0 && compare_products(big, big, big, big - 1) == 1 &&
					compare_products(big, big - 1, big, big) == -1,
			"one apart beyond 64 bits");
	// (n - 1)(n + 1) = n * n - 1
	check(compare_products(big - 2, big, big - 1, big - 1) == -1 && compare_products(big - 1, big - 1, big - 2, big) == 1,
			"difference of exactly 1");
	check(compare_products(-big, big, big, big) == -1 && compare_products(-big, -big, big, big) == 0 &&
					compare_products(-big, big, -big, big) == 0 && compare_products(-big, big, big, -(big - 1)) == -1,
			"signs at the limit");
	int wrong = 0;
	uint32_t seed = 1;
	const auto next = [&seed]() {
		seed = seed * 1664525u + 1013904223u;
		return int64_t(seed >> 8) % 2001 - 1000;
	};
	for (int i = 0; i < 100000; ++i) {
		// Small factors times 2^k: the plain difference of the small ones is the truth.
		const int64_t a = next(), b = next(), c = next(), d = next();
		const int64_t truth = a * b - c * d, scale = int64_t(1) << (i % 23);
		const int got = compare_products(a * scale, b * scale, c * scale, d * scale);
		wrong += got != (truth > 0) - (truth < 0);
	}
	check(wrong == 0, "100000 random cases");
}

} // namespace

void run_ground_tests() {
	test_compare_products();
	test_decode();
	test_mesh();
	test_stage3();
	test_chunks_and_bad_faces();
	test_class_info();
}
