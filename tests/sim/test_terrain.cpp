// Unit tests for the terrain decoder and mesher (src/terrain/terrain_mesher.{h,cpp}).

#include <algorithm>
#include <cmath>
#include <limits>
#include <cstdio>
#include <random>
#include <string>

#include "terrain/surface_cover.h"
#include "terrain/terrain_mesher.h"

#include "check.h"
#include "suites.h"

using namespace omnia::terrain;
using namespace omnia::sim::test;

namespace {

// Planar test terrain like the fixture tile: rises to the east and north.
double plane(double x, double z) {
	return 0.05 * x - 0.02 * z;
}

Heightfield make_plane(int width, int depth, double spacing = 2.0, double min_x = -100.0, double min_z = -50.0) {
	Heightfield hf;
	hf.width = width;
	hf.depth = depth;
	hf.spacing = spacing;
	hf.min_x = min_x;
	hf.min_z = min_z;
	for (int r = 0; r < depth; ++r) {
		for (int c = 0; c < width; ++c) {
			hf.h.push_back(static_cast<float>(plane(min_x + c * spacing, min_z + r * spacing)));
		}
	}
	return hf;
}

const ChunkMesh *find(const std::vector<ChunkMesh> &v, int row, int col, int lod) {
	for (const ChunkMesh &m : v) {
		if (m.row == row && m.col == col && m.lod == lod) {
			return &m;
		}
	}
	return nullptr;
}

void test_predictor() {
	std::printf("heightfield predictor\n");
	// Hand-computed 3 x 2 example: q = [10 12 15 / 11 14 20].
	const int16_t q[] = { 10, 12, 15, 11, 14, 20 };
	const std::vector<int16_t> res = predict(q, 3, 2);
	// pred: [0, 10, 12 / 10, 11+12-10=13, 14+15-12=17]
	check(res[0] == 10 && res[1] == 2 && res[2] == 3 && res[3] == 1 && res[4] == 1 && res[5] == 3,
			"residuals of a hand-computed example");
	const std::vector<int16_t> back = unpredict(res.data(), 3, 2);
	check(std::equal(back.begin(), back.end(), q), "unpredict restores the example");

	// Extremes wrap modulo 2^16 and still round-trip.
	std::mt19937 rng(38);
	std::uniform_int_distribution<int> dist(-32768, 32767);
	std::vector<int16_t> big(97 * 41);
	for (int16_t &v : big) {
		v = static_cast<int16_t>(dist(rng));
	}
	big[0] = 32767;
	big[1] = -32768;
	big[97] = -32768;
	const std::vector<int16_t> r2 = predict(big.data(), 97, 41);
	check(unpredict(r2.data(), 97, 41) == big, "random int16 grid with extremes round-trips");
}

void test_chunks_and_vertices() {
	std::printf("chunking and vertex counts\n");
	// 300 x 200 samples at 2 m: chunks of 128 samples -> 3 columns (0-128, 128-256, 256-299),
	// 2 rows (0-128, 128-199).
	const Heightfield hf = make_plane(300, 200);
	const MeshParams p;
	const std::vector<ChunkMesh> m = mesh_terrain(hf, nullptr, nullptr, p, 1);
	check(m.size() == 2 * 3 * 3, "3 LODs for each of 2 x 3 chunks");
	const ChunkMesh *full = find(m, 0, 0, 0);
	check(full != nullptr && full->grid_rows == 65 && full->grid_cols == 65, "full chunk LOD 0: 65 x 65 vertices (4 m)");
	check(full != nullptr && full->vertex_count() == 65 * 65 + 4 * 64, "plus a skirt ring of 256 vertices");
	check(full != nullptr && full->indices.size() == 64 * 64 * 6 + 256 * 6, "2 triangles per cell and skirt segment");
	const ChunkMesh *l1 = find(m, 0, 0, 1);
	const ChunkMesh *l2 = find(m, 0, 0, 2);
	check(l1 != nullptr && l1->grid_rows == 17, "LOD 1: 17 vertices per side (16 m)");
	check(l2 != nullptr && l2->grid_rows == 5, "LOD 2: 5 vertices per side (64 m)");
	const ChunkMesh *edge = find(m, 1, 2, 0);
	// Rows 128..198 step 2 plus 199: 37; columns 256..298 step 2 plus 299: 23.
	check(edge != nullptr && edge->grid_rows == 37 && edge->grid_cols == 23, "partial edge chunk ends on the last sample");
	if (edge != nullptr) {
		const size_t last = size_t(edge->grid_rows) * edge->grid_cols - 1;
		check_near(edge->positions[last * 3] + edge->centre_x, hf.min_x + 299 * 2.0, 1e-4, "last vertex x on the tile edge");
		check_near(edge->positions[last * 3 + 2] + edge->centre_z, hf.min_z + 199 * 2.0, 1e-4, "last vertex z on the tile edge");
	}
	check(find(m, 0, 1, 0) != nullptr && std::abs(find(m, 0, 1, 0)->centre_x - (hf.min_x + 192 * 2.0)) < 1e-9,
			"chunk centre in the middle of its samples");
}

void test_heights_normals_winding() {
	std::printf("heights, normals, winding, skirts\n");
	const Heightfield hf = make_plane(300, 200);
	const MeshParams p;
	const std::vector<ChunkMesh> m = mesh_terrain(hf, nullptr, nullptr, p, 1);
	double worst_h = 0.0, worst_n = 0.0;
	bool clockwise = true, skirt_ok = true;
	const double nl = std::sqrt(0.05 * 0.05 + 1.0 + 0.02 * 0.02);
	for (const ChunkMesh &c : m) {
		const size_t top = size_t(c.grid_rows) * c.grid_cols;
		for (size_t k = 0; k < top; ++k) {
			const double x = c.positions[k * 3] + c.centre_x, z = c.positions[k * 3 + 2] + c.centre_z;
			worst_h = std::max(worst_h, std::abs(c.positions[k * 3 + 1] - plane(x, z)));
			worst_n = std::max({ worst_n, std::abs(c.normals[k * 3] + 0.05 / nl), std::abs(c.normals[k * 3 + 1] - 1.0 / nl),
					std::abs(c.normals[k * 3 + 2] - 0.02 / nl) });
		}
		for (size_t k = top; k < c.vertex_count(); ++k) {
			const double x = c.positions[k * 3] + c.centre_x, z = c.positions[k * 3 + 2] + c.centre_z;
			skirt_ok = skirt_ok && std::abs(c.positions[k * 3 + 1] - (plane(x, z) - p.skirt_depth[c.lod])) < 1e-4;
		}
		// Top triangles: clockwise seen from above (Godot front faces) -> cross product points down.
		const size_t top_tris = size_t(c.grid_rows - 1) * (c.grid_cols - 1) * 2;
		for (size_t t = 0; t < top_tris; ++t) {
			const float *a = &c.positions[c.indices[t * 3] * 3];
			const float *b = &c.positions[c.indices[t * 3 + 1] * 3];
			const float *d = &c.positions[c.indices[t * 3 + 2] * 3];
			const double ux = b[0] - a[0], uz = b[2] - a[2], vx = d[0] - a[0], vz = d[2] - a[2];
			clockwise = clockwise && (uz * vx - ux * vz) < 0.0;
		}
	}
	check(worst_h < 1e-4, "vertex heights equal the heightfield at every sample point");
	check(worst_n < 1e-5, "normals of a plane are exact, also on chunk borders");
	check(skirt_ok, "skirt vertices hang skirt_depth below the border ring");
	check(clockwise, "top triangles are clockwise seen from above");
}

void test_seams() {
	std::printf("LOD seams\n");
	// A bumpy terrain: border vertices of neighbouring chunks must coincide, and every
	// coarse-LOD border vertex must be a fine-LOD border vertex at the same height.
	Heightfield hf = make_plane(300, 200);
	for (int r = 0; r < hf.depth; ++r) {
		for (int c = 0; c < hf.width; ++c) {
			hf.h[size_t(r) * hf.width + c] = static_cast<float>(3.0 * std::sin(r * 0.05) * std::cos(c * 0.07));
		}
	}
	const std::vector<ChunkMesh> m = mesh_terrain(hf, nullptr, nullptr, MeshParams(), 1);
	bool shared = true;
	for (int lod = 0; lod < 3; ++lod) {
		const ChunkMesh *a = find(m, 0, 0, lod), *b = find(m, 0, 1, lod);
		for (int i = 0; i < a->grid_rows; ++i) {
			const size_t ka = size_t(i) * a->grid_cols + a->grid_cols - 1, kb = size_t(i) * b->grid_cols;
			for (int k = 0; k < 3; ++k) {
				const double wa = a->positions[ka * 3 + k] + (k == 0 ? a->centre_x : k == 2 ? a->centre_z : 0.0);
				const double wb = b->positions[kb * 3 + k] + (k == 0 ? b->centre_x : k == 2 ? b->centre_z : 0.0);
				shared = shared && std::abs(wa - wb) < 1e-4;
			}
		}
	}
	check(shared, "east border of chunk 0_0 = west border of chunk 0_1 at every LOD");
	// The skirt reaches below the largest height difference along a fine border edge that
	// a coarser neighbour skips (otherwise cracks show).
	const ChunkMesh *l0 = find(m, 0, 0, 0), *l2 = find(m, 0, 1, 2);
	double gap = 0.0;
	for (int i = 0; i < l0->grid_rows; ++i) {
		const size_t k = size_t(i) * l0->grid_cols + l0->grid_cols - 1;
		const double z = l0->positions[k * 3 + 2] + l0->centre_z;
		// Linear interpolation of the coarse border at z.
		const double t = (z - (l2->positions[2] + l2->centre_z)) / 64.0;
		const int i0 = std::min(static_cast<int>(std::floor(t)), l2->grid_rows - 2);
		const double f = t - i0;
		const double y = (1 - f) * l2->positions[size_t(i0) * l2->grid_cols * 3 + 1] +
				f * l2->positions[size_t(i0 + 1) * l2->grid_cols * 3 + 1];
		gap = std::max(gap, std::abs(y - l0->positions[k * 3 + 1]));
	}
	std::printf("    largest LOD 0 / LOD 2 border gap %.2f m (skirts %.0f / %.0f m)\n", gap, 2.0, 15.0);
	check(gap < 15.0, "the LOD 2 skirt covers the LOD 0 / LOD 2 gap on hilly terrain");
}

void test_ground_and_glow() {
	std::printf("ground cover and street-light glow\n");
	const Heightfield hf = make_plane(129, 129, 2.0, 0.0, 0.0);
	GroundCover g;
	g.width = g.depth = 65; // 4 m samples over 256 m
	g.spacing = 4.0;
	g.classes.assign(65 * 65, 0);
	g.classes[size_t(10) * 65 + 20] = 1; // x = 80, z = 40
	g.classes[size_t(11) * 65 + 20] = 7; // beyond the palette -> default
	g.palette = { { 0.36f, 0.48f, 0.27f }, { 0.20f, 0.32f, 0.16f } };
	check(g.colour_at(80.0, 40.0)[0] == 0.20f, "nearest sample decides the class");
	check(g.colour_at(81.9, 38.1)[0] == 0.20f, "within half a sample still the same class");
	check(g.colour_at(80.0, 44.0)[0] == 0.36f, "class beyond the palette falls back to index 0");
	check(g.colour_at(-500.0, 9999.0)[0] == 0.36f, "outside the raster clamps to the edge");

	// A 130 m span: 34 samples, the last one clamped onto x = 130 (not 132).
	GroundCover e;
	e.width = 34;
	e.depth = 2;
	e.spacing = 4.0;
	e.max_x = 130.0;
	e.classes.assign(68, 0);
	e.classes[33] = 1; // last column, row 0
	e.palette = g.palette;
	check(e.colour_at(129.5, 0.0)[0] == 0.20f, "edge strip: 129.5 m is nearest to the clamped last sample at 130 m");
	check(e.colour_at(128.9, 0.0)[0] == 0.36f, "128.9 m is nearest to the sample at 128 m");
	check(e.colour_at(200.0, 0.0)[0] == 0.20f && e.colour_at(-1e300, 0.0)[0] == 0.36f, "beyond the edges");

	const std::vector<float> heads = { 80.0f, static_cast<float>(plane(80.0, 40.0)) + 8.0f, 40.0f };
	const LampLight light(heads, 0.0, 0.0, 256.0, 256.0);
	check_near(light.at(80.0, plane(80.0, 40.0), 40.0), 1.0 / 1.5, 1e-6, "right below a lamp: 1 / MAX_LEVEL");
	check(light.at(80.0 + 30.5, 0.0, 40.0) == 0.0f, "nothing beyond 30 m");
	check(light.at(80.0, 100.0, 40.0) == 0.0f, "nothing from a lamp below the point");

	// Grid lookup equals brute force over random lamps.
	std::mt19937 rng(7);
	std::uniform_real_distribution<float> pos(-200.0f, 200.0f), hgt(-5.0f, 12.0f);
	std::vector<float> many;
	for (int i = 0; i < 300; ++i) {
		many.insert(many.end(), { pos(rng), hgt(rng), pos(rng) });
	}
	const LampLight grid(many, -240.0, -240.0, 240.0, 240.0);
	double worst = 0.0;
	for (int i = 0; i < 2000; ++i) {
		const double x = pos(rng) * 1.2, z = pos(rng) * 1.2, y = 0.0;
		double e = 0.0;
		for (size_t k = 0; k < many.size(); k += 3) {
			const double dx = many[k] - x, dh = many[k + 1] - y, dz = many[k + 2] - z;
			if (dx * dx + dz * dz <= 30.0 * 30.0 && dh > 0.5) {
				e += std::pow(dh / std::sqrt(dx * dx + dh * dh + dz * dz), 3.0);
			}
		}
		worst = std::max(worst, std::abs(grid.at(x, y, z) - std::min(e / 1.5, 1.0)));
	}
	check(worst < 1e-6, "lamp grid gives the brute-force result");

	const std::vector<ChunkMesh> m = mesh_terrain(hf, &g, &light, MeshParams(), 2);
	const ChunkMesh *l0 = find(m, 0, 0, 0), *l1 = find(m, 0, 0, 1), *l2 = find(m, 0, 0, 2);
	const size_t k = size_t(10) * l0->grid_cols + 20; // vertex at x = 80, z = 40
	check(std::abs(l0->colours[k * 4] - std::floor(0.20 * 255.0) / 255.0) < 1e-7, "LOD 0 vertex colour from the class, quantised like 0.3");
	check(std::abs(l0->colours[k * 4 + 3] - std::floor(255.0 / 1.5) / 255.0) < 1e-7, "LOD 0 glow under the lamp");
	const size_t k1 = size_t(10 / 4) * l1->grid_cols + 20 / 4; // x = 80, z = 32 (16 m grid)
	check(l1->colours[k1 * 4 + 3] > 0.0f, "LOD 1 is lit");
	bool dark = true;
	for (size_t v = 0; v < l2->vertex_count(); ++v) {
		dark = dark && l2->colours[v * 4 + 3] == 0.0f;
	}
	check(dark, "LOD 2 has no glow (like 0.3)");
	const std::vector<ChunkMesh> unlit = mesh_terrain(hf, nullptr, nullptr, MeshParams(), 1);
	check(std::abs(unlit[0].colours[0] - std::floor(0.36 * 255.0) / 255.0) < 1e-7 && unlit[0].colours[3] == 0.0f,
			"without ground cover and lamps: default grass, no glow");
}

void test_determinism_and_errors() {
	std::printf("determinism, bad input\n");
	Heightfield hf = make_plane(300, 200);
	const LampLight light({ 0.0f, 20.0f, 0.0f, 50.0f, 15.0f, 30.0f }, -100.0, -50.0, 500.0, 350.0);
	const std::vector<ChunkMesh> a = mesh_terrain(hf, nullptr, &light, MeshParams(), 1);
	const std::vector<ChunkMesh> b = mesh_terrain(hf, nullptr, &light, MeshParams(), 5);
	bool same = a.size() == b.size();
	for (size_t i = 0; same && i < a.size(); ++i) {
		same = a[i].positions == b[i].positions && a[i].normals == b[i].normals && a[i].colours == b[i].colours &&
				a[i].indices == b[i].indices && a[i].row == b[i].row && a[i].col == b[i].col && a[i].lod == b[i].lod;
	}
	check(same, "1 and 5 threads give identical chunks in the same order");
	hf.h.pop_back();
	check(mesh_terrain(hf, nullptr, nullptr, MeshParams(), 1).empty(), "wrong sample count -> no chunks");
	check(mesh_terrain(make_plane(1, 5), nullptr, nullptr, MeshParams(), 1).empty(), "grid narrower than 2 samples -> no chunks");
	size_t real = 0;
	for (const ChunkMesh &c : mesh_terrain(make_plane(300, 200), nullptr, nullptr, MeshParams(), 1)) {
		real += c.vertex_count();
	}
	const size_t est = estimate_vertices(make_plane(300, 200), MeshParams());
	std::printf("    estimated %zu vertices, meshed %zu\n", est, real);
	check(est >= real && est < real * 1.3, "vertex estimate is an upper bound close to the real count");
	Heightfield big;
	big.width = big.depth = 8193;
	big.spacing = 4.0;
	check(estimate_vertices(big, MeshParams()) > 60000000, "8193² samples at 4 m: ~67 M vertices estimated (refused by callers)");
	Heightfield tiny = make_plane(40, 30, 1e-9);
	check(mesh_terrain(tiny, nullptr, nullptr, MeshParams(), 1).size() == 3, "absurdly small spacing: step clamped, one chunk");
	tiny.spacing = 0.0;
	check(mesh_terrain(tiny, nullptr, nullptr, MeshParams(), 1).empty(), "zero spacing -> no chunks");

	const float inf = std::numeric_limits<float>::infinity(), nan = std::numeric_limits<float>::quiet_NaN();
	const LampLight odd({ nan, 10.0f, 0.0f, 0.0f, inf, 0.0f, 1e30f, 10.0f, 1e30f, -1e30f, 10.0f, 0.0f, 5.0f, 10.0f, 5.0f },
			0.0, 0.0, 100.0, 100.0);
	check_near(odd.at(5.0, 0.0, 5.0), 1.0 / 1.5, 1e-6, "non-finite and far-away lamps are ignored, the valid one lights");
	check(odd.at(nan, 0.0, 5.0) == 0.0f && odd.at(1e300, 0.0, 5.0) == 0.0f, "non-finite or far query points are dark");
	const LampLight huge({ 0.0f, 10.0f, 0.0f, 9.0e6f, 10.0f, 9.0e6f }, -1.0e7, -1.0e7, 1.0e7, 1.0e7);
	check_near(huge.at(9.0e6, 0.0, 9.0e6 + 3.0), std::pow(10.0 / std::sqrt(109.0), 3.0) / 1.5, 1e-4,
			"a 20 000 km area gets a bounded grid and still finds its lamps");
}

void test_clip_to_quad() {
	std::printf("clip to the tile quad (format 0.7)\n");
	// A slightly trapezoid, slightly turned quad inside a 300 x 200 m plane (like a z14 tile in
	// its ENU frame, exaggerated): narrower in the north, west edge leaning.
	ClipQuad q;
	q.xz = { -80.0, -40.0, 79.0, -41.0, 81.0, 240.0, -79.5, 241.0 };
	check(q.valid(), "a trapezoid with NW, NE, SE, SW corners is valid");
	ClipQuad bad = q;
	std::swap(bad.xz[0], bad.xz[2]);
	check(!bad.valid(), "corners in the wrong order are refused");
	bad = q;
	bad.xz[5] = std::numeric_limits<double>::quiet_NaN();
	check(!bad.valid(), "a non-finite corner is refused");
	bad = q;
	bad.xz[2] = 1e9;
	check(!bad.valid(), "a corner farther than 10 000 km is refused");
	bad = q;
	bad.xz[0] = 0.0;
	bad.xz[2] = 1e-300; // NW and NE a hair apart
	check(!bad.valid(), "an edge narrower than a metre is refused (no inf/NaN in clamp)");

	// Edges that cross when extended (a strongly skewed quad): far points still land on the quad.
	ClipQuad skew;
	skew.xz = { -10.0, -10.0, 10.0, 10.0, 10.0, 11.0, -10.0, 10.0 };
	check(skew.valid(), "skewed but ordered corners are valid");
	double sx = 100.0, sz = 50.0;
	skew.clamp(sx, sz, 0.0);
	check(std::isfinite(sx) && std::isfinite(sz) && sx >= -10.0 && sx <= 10.0 && sz >= -10.0 && sz <= 11.0,
			"a point beyond crossing edges ends inside the quad's bounds");

	double x = 0.0, z = 0.0;
	q.clamp(x, z, 0.0);
	check(x == 0.0 && z == 0.0, "a point inside stays where it is");
	x = -200.0;
	z = 100.0;
	q.clamp(x, z, 0.0);
	const double west = -80.0 + (100.0 + 40.0) * (0.5 / 281.0);
	check_near(x, west, 1e-9, "a point west of the quad moves onto the west edge");
	check_near(z, 100.0, 1e-9, "... along x only");
	x = -200.0;
	z = 0.0;
	q.clamp(x, z, 637.1);
	check_near(x, (-80.0 + 40.0 * (0.5 / 281.0)) * 1.0001, 1e-9, "higher up the edge leans outwards (ellipsoid normal)");

	Heightfield hf = make_plane(161, 151, 2.0, -110.0, -50.0);
	check(std::isfinite(hf.sample(std::numeric_limits<double>::quiet_NaN(), 0.0)),
			"sampling at NaN stays inside the grid (no out-of-bounds read)");
	MeshParams params;
	params.clip = true;
	params.quad = q;
	const std::vector<ChunkMesh> m = mesh_terrain(hf, nullptr, nullptr, params, 2);
	bool inside = true, heights = true;
	double max_x = -1e9, min_x = 1e9;
	for (const ChunkMesh &c : m) {
		const size_t top = size_t(c.grid_rows) * c.grid_cols;
		for (size_t k = 0; k < top; ++k) {
			double vx = c.positions[k * 3] + c.centre_x, vz = c.positions[k * 3 + 2] + c.centre_z;
			const double y = c.positions[k * 3 + 1];
			double cx = vx, cz = vz;
			q.clamp(cx, cz, y);
			inside = inside && std::abs(cx - vx) < 1e-4 && std::abs(cz - vz) < 1e-4;
			heights = heights && std::abs(y - plane(vx, vz)) < 1e-4;
			max_x = std::max(max_x, vx);
			min_x = std::min(min_x, vx);
		}
	}
	check(inside, "every vertex lies inside or on the quad");
	check(heights, "moved vertices take the height at their new place");
	check(max_x > 80.9 && min_x < -79.9, "the mesh reaches the quad's corners");
	const std::vector<ChunkMesh> open = mesh_terrain(hf, nullptr, nullptr, MeshParams(), 2);
	check(open.size() == m.size(), "clipping keeps the chunk layout");
}

} // namespace

void test_surface_cover() {
	// Palette: 0 grass, 1 paved, 2 gravel, 3 sand, 4 paving, 5 unknown type 9; index 7 is beyond it.
	const uint8_t types[] = { 0, 1, 3, 4, 2, 9 };
	const uint8_t cells[] = { 0, 1, 2, 3, 4, 5, 7 };
	const std::vector<uint8_t> c = surface_cover(cells, 7, types, 6);
	check(c.size() == 28, "four bytes per cell");
	auto texel = [&](int i) { return std::vector<uint8_t>(c.begin() + i * 4, c.begin() + i * 4 + 4); };
	using V = std::vector<uint8_t>;
	check(texel(0) == V{ 0, 0, 0, 0 }, "grass covers no channel");
	check(texel(1) == V{ 255, 0, 0, 0 }, "paved -> r");
	check(texel(4) == V{ 0, 255, 0, 0 }, "paving -> g");
	check(texel(2) == V{ 0, 0, 255, 0 }, "gravel -> b");
	check(texel(3) == V{ 0, 0, 0, 255 }, "sand -> a");
	check(texel(5) == V{ 0, 0, 0, 0 }, "unknown type is grass");
	check(texel(6) == V{ 0, 0, 0, 0 }, "index beyond the palette is grass");
	check(surface_cover(cells, 0, types, 6).empty(), "empty raster");
}

void run_terrain_tests() {
	test_surface_cover();
	test_predictor();
	test_chunks_and_vertices();
	test_heights_normals_winding();
	test_seams();
	test_ground_and_glow();
	test_determinism_and_errors();
	test_clip_to_quad();
}
