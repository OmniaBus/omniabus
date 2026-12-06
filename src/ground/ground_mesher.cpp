#include "ground/ground_mesher.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <exception>
#include <map>
#include <memory>
#include <new>
#include <thread>
#include <unordered_map>

#include <CDT.h>

namespace omnia::ground {

namespace {


uint32_t rd_u32(const uint8_t *p) {
	return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
}

int32_t rd_i32(const uint8_t *p) {
	const uint32_t u = rd_u32(p);
	int32_t v;
	std::memcpy(&v, &u, 4);
	return v;
}

uint64_t edge_key(uint32_t a, uint32_t b) {
	return a < b ? (uint64_t(a) << 32 | b) : (uint64_t(b) << 32 | a);
}

// One ring edge of a face: the edge from ring position `pos` to the next vertex of its ring.
struct EdgeUse {
	uint64_t key;
	uint32_t face;
	uint32_t pos;
};

struct Edges {
	std::vector<EdgeUse> uses; // sorted by key, then face, then pos

	std::pair<size_t, size_t> range(uint64_t key) const {
		const auto lo = std::lower_bound(uses.begin(), uses.end(), key,
				[](const EdgeUse &u, uint64_t k) { return u.key < k; });
		auto hi = lo;
		while (hi != uses.end() && hi->key == key) {
			++hi;
		}
		return { size_t(lo - uses.begin()), size_t(hi - uses.begin()) };
	}
};

size_t next_pos(const Face &f, size_t pos) {
	size_t r = 0;
	while (f.ring_start[r + 1] <= pos) {
		++r;
	}
	return pos + 1 < f.ring_start[r + 1] ? pos + 1 : f.ring_start[r];
}

struct P2 {
	double x, z;
};

// Points where the segment a-b crosses the grid lines of `step` samples (x = min_x + k * d,
// z = min_z + k * d), strictly between its ends, ordered from a to b. Computed from the end with
// the smaller vertex index so both faces along an edge get bit-identical points.
void split_points(const P2 &a, const P2 &b, bool reversed, const terrain::Heightfield &hf, double d,
		std::vector<P2> &out) {
	out.clear();
	const P2 &p = reversed ? b : a;
	const P2 &q = reversed ? a : b;
	std::vector<std::pair<double, P2>> cut;
	const double dx = q.x - p.x, dz = q.z - p.z;
	if (dx != 0.0) {
		const double lo = std::min(p.x, q.x), hi = std::max(p.x, q.x);
		for (double k = std::floor((lo - hf.min_x) / d) - 1;; k += 1.0) {
			const double x = hf.min_x + k * d;
			if (x >= hi) {
				break;
			}
			if (x <= lo) {
				continue;
			}
			const double t = (x - p.x) / dx;
			cut.push_back({ t, { x, p.z + t * dz } });
		}
	}
	if (dz != 0.0) {
		const double lo = std::min(p.z, q.z), hi = std::max(p.z, q.z);
		for (double k = std::floor((lo - hf.min_z) / d) - 1;; k += 1.0) {
			const double z = hf.min_z + k * d;
			if (z >= hi) {
				break;
			}
			if (z <= lo) {
				continue;
			}
			const double t = (z - p.z) / dz;
			cut.push_back({ t, { p.x + t * dx, z } });
		}
	}
	std::sort(cut.begin(), cut.end(), [](const auto &u, const auto &v) {
		return u.first < v.first || (u.first == v.first && (u.second.x < v.second.x || (u.second.x == v.second.x && u.second.z < v.second.z)));
	});
	for (const auto &c : cut) {
		// A grid corner on the segment is crossed by both families: keep it once. Points within
		// 1 mm of an end or of each other would make slivers.
		const double len = std::sqrt(dx * dx + dz * dz);
		const double min_t = 1e-3 / std::max(len, 1e-9);
		if (c.first < min_t || c.first > 1.0 - min_t) {
			continue;
		}
		if (!out.empty()) {
			const P2 &last = out.back();
			if (std::hypot(c.second.x - last.x, c.second.z - last.z) < 1e-3) {
				continue;
			}
		}
		out.push_back(c.second);
	}
	if (reversed) {
		std::reverse(out.begin(), out.end());
	}
}

double seg_dist2(const P2 &p, const P2 &a, const P2 &b) {
	const double dx = b.x - a.x, dz = b.z - a.z;
	const double l2 = dx * dx + dz * dz;
	double t = l2 > 0 ? ((p.x - a.x) * dx + (p.z - a.z) * dz) / l2 : 0.0;
	t = std::clamp(t, 0.0, 1.0);
	const double ex = a.x + t * dx - p.x, ez = a.z + t * dz - p.z;
	return ex * ex + ez * ez;
}

// Triangulated face: local vertices with heights, triangles (counter-clockwise in x/z = front
// up in Godot) and the face's tile-edge sub-segments for the skirts.
struct FaceMesh {
	std::vector<P2> p;
	std::vector<double> y;
	std::vector<uint8_t> from_hf; // the height comes from the heightfield (gradient normal)
	std::vector<uint32_t> tris;
	std::vector<std::pair<uint32_t, uint32_t>> boundary;
};

struct Key {
	int64_t x, z, y;
	bool operator==(const Key &o) const { return x == o.x && z == o.z && y == o.y; }
};

struct KeyHash {
	size_t operator()(const Key &k) const {
		uint64_t h = uint64_t(k.x) * 0x9E3779B97F4A7C15ull;
		h ^= uint64_t(k.z) + 0x7F4A7C159E3779B9ull + (h << 6) + (h >> 2);
		h ^= uint64_t(k.y) + 0x94D049BB133111EBull + (h << 6) + (h >> 2);
		return size_t(h);
	}
};

// Builder of one surface: welds vertices by position (0.1 mm) so normals are smooth within it.
struct SurfaceBuilder {
	Surface *s = nullptr;
	double cx = 0, cz = 0;
	std::unordered_map<Key, int32_t, KeyHash> weld;
	std::vector<double> acc; // area-weighted normal sums
	std::vector<uint8_t> grad; // gradient normal from the heightfield instead

	int32_t vertex(double x, double y, double z, bool from_hf, const std::array<float, 4> &rgba) {
		const Key k{ std::llround(x * 1e4), std::llround(z * 1e4), std::llround(y * 1e4) };
		const auto it = weld.find(k);
		if (it != weld.end()) {
			if (!from_hf) {
				grad[size_t(it->second)] = 0; // a pinned vertex takes the normal of its triangles
			}
			return it->second;
		}
		const int32_t i = int32_t(s->vertex_count());
		weld.emplace(k, i);
		push(x, y, z, rgba);
		acc.insert(acc.end(), { 0.0, 0.0, 0.0 });
		grad.push_back(from_hf ? 1 : 0);
		return i;
	}

	// A vertex outside the weld (walls, skirts) with its own normal.
	int32_t loose(double x, double y, double z, const std::array<double, 3> &n, const std::array<float, 4> &rgba) {
		const int32_t i = int32_t(s->vertex_count());
		push(x, y, z, rgba);
		acc.insert(acc.end(), { n[0], n[1], n[2] });
		grad.push_back(2); // fixed
		return i;
	}

	void push(double x, double y, double z, const std::array<float, 4> &rgba) {
		s->positions.insert(s->positions.end(), { float(x - cx), float(y), float(z - cz) });
		s->normals.insert(s->normals.end(), { 0.0f, 1.0f, 0.0f });
		s->colours.insert(s->colours.end(), rgba.begin(), rgba.end());
	}

	void triangle(int32_t a, int32_t b, int32_t c) {
		if (a == b || b == c || a == c) {
			return;
		}
		s->indices.insert(s->indices.end(), { a, b, c });
		const float *pa = &s->positions[size_t(a) * 3], *pb = &s->positions[size_t(b) * 3],
					*pc = &s->positions[size_t(c) * 3];
		// Godot's front normal: (c - a) x (b - a).
		const double ux = pc[0] - pa[0], uy = pc[1] - pa[1], uz = pc[2] - pa[2];
		const double vx = pb[0] - pa[0], vy = pb[1] - pa[1], vz = pb[2] - pa[2];
		const double n[3] = { uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx };
		for (int32_t v : { a, b, c }) {
			if (grad[size_t(v)] != 2) {
				for (int k = 0; k < 3; ++k) {
					acc[size_t(v) * 3 + k] += n[k];
				}
			}
		}
	}

	void finish_normals(const terrain::Heightfield &hf, double d) {
		for (size_t i = 0; i < grad.size(); ++i) {
			double n[3] = { acc[i * 3], acc[i * 3 + 1], acc[i * 3 + 2] };
			if (grad[i] == 1) {
				const double x = s->positions[i * 3] + cx, z = s->positions[i * 3 + 2] + cz;
				const double dhdx = (hf.sample(x + d, z) - hf.sample(x - d, z)) / (2 * d);
				const double dhdz = (hf.sample(x, z + d) - hf.sample(x, z - d)) / (2 * d);
				n[0] = -dhdx;
				n[1] = 1.0;
				n[2] = -dhdz;
			}
			const double len = std::sqrt(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
			if (len > 1e-12) {
				for (int k = 0; k < 3; ++k) {
					s->normals[i * 3 + k] = float(n[k] / len);
				}
			}
		}
	}
};

struct Job {
	int row, col, lod;
	std::vector<uint32_t> faces;
};

class Mesher {
public:
	Mesher(const Part &part, const std::vector<ClassInfo> &classes, const terrain::Heightfield &hf,
			const terrain::GroundCover *ground, const terrain::LampLight *lamps, const Params &params) :
			part_(part), classes_(classes), hf_(hf), ground_(ground), lamps_(lamps), params_(params) {
		for (uint32_t f = 0; f < part.faces.size(); ++f) {
			const Face &face = part.faces[f];
			for (uint32_t pos = 0; pos < face.idx.size(); ++pos) {
				edges_.uses.push_back({ edge_key(face.idx[pos], face.idx[next_pos(face, pos)]), f, pos });
			}
		}
		std::sort(edges_.uses.begin(), edges_.uses.end(), [](const EdgeUse &a, const EdgeUse &b) {
			return a.key < b.key || (a.key == b.key && (a.face < b.face || (a.face == b.face && a.pos < b.pos)));
		});
		for (size_t i = 0; i < edges_.uses.size();) {
			size_t j = i;
			while (j < edges_.uses.size() && edges_.uses[j].key == edges_.uses[i].key) {
				++j;
			}
			global_.nonmanifold_edges += j - i > 2 ? 1 : 0;
			global_.boundary_edges += j - i == 1 ? 1 : 0;
			i = j;
		}
		chunk_of_.reserve(part.faces.size());
		for (const Face &f : part.faces) {
			chunk_of_.push_back(chunk_key(f));
		}
		// Per vertex: the highest explicit height of the faces using it, and whether it lies on a
		// tile edge (an edge used once).
		vmax_h_.assign(part.vertex_count(), HEIGHTFIELD);
		for (const Face &f : part.faces) {
			for (size_t pos = 0; pos < f.idx.size(); ++pos) {
				if (f.h[pos] != HEIGHTFIELD) {
					vmax_h_[f.idx[pos]] = std::max(vmax_h_[f.idx[pos]], f.h[pos]);
				}
			}
		}
		on_edge_.assign(part.vertex_count(), 0);
		for (size_t i = 0; i < edges_.uses.size();) {
			const auto r = edges_.range(edges_.uses[i].key);
			if (r.second - r.first == 1) {
				on_edge_[size_t(edges_.uses[i].key >> 32)] = 1;
				on_edge_[size_t(edges_.uses[i].key & 0xffffffffu)] = 1;
			}
			i = r.second;
		}
		if (params.simplify_from < params.lods) {
			simplify();
		}
	}

	// One edge of a ring at some LOD: from ring position `a` to ring position `b` (consecutive at
	// full detail; with simplified outlines the vertices between them are left out). `rng`: the
	// uses of the first original edge after `a` — every edge of a simplified run has the same faces.
	struct Step {
		size_t a, b;
		std::pair<size_t, size_t> rng;
	};

	void lod_rings(const Face &f, int lod, std::vector<std::vector<Step>> &rings) const {
		rings.assign(f.rings(), {});
		const bool simplified = lod >= params_.simplify_from && !keep_.empty();
		for (size_t r = 0; r < f.rings(); ++r) {
			const size_t begin = f.ring_start[r], end = f.ring_start[r + 1];
			auto nxt = [&](size_t pos) { return pos + 1 < end ? pos + 1 : begin; };
			size_t first = begin;
			if (simplified) {
				while (first < end && !keep_[f.idx[first]]) {
					++first;
				}
			}
			if (!simplified || first == end) {
				for (size_t pos = begin; pos < end; ++pos) {
					rings[r].push_back({ pos, nxt(pos), edges_.range(edge_key(f.idx[pos], f.idx[nxt(pos)])) });
				}
				continue;
			}
			size_t a = first;
			do {
				size_t b = nxt(a);
				const auto rng = edges_.range(edge_key(f.idx[a], f.idx[b]));
				while (!keep_[f.idx[b]]) {
					b = nxt(b);
				}
				rings[r].push_back({ a, b, rng });
				a = b;
			} while (a != first);
		}
	}

	// A tile-edge ring edge whose ends both carry decided heights (stage 3: both neighbours have
	// the same vertices there): kept straight at every LOD, so the tiles meet exactly.
	bool fixed_edge(const Face &f, const Step &s) const {
		return s.rng.second - s.rng.first == 1 && f.h[s.a] != HEIGHTFIELD && f.h[s.b] != HEIGHTFIELD;
	}

	// Whether the tile-edge segment a-b (heights ya, yb in the tile frame) lies on a side of the
	// quad whose neighbour has its own ground part (no skirt there). The quad's corners are at
	// ellipsoidal height 0; at height y the shared edge leans outwards by about y * d / R (d: the
	// distance from the tile centre), so the tolerance grows with height.
	bool seamless(const P2 &a, const P2 &b, double ya, double yb) const {
		if (!params_.has_quad || params_.seamless == 0) {
			return false;
		}
		const double lean = std::max(std::abs(ya) * std::hypot(a.x, a.z), std::abs(yb) * std::hypot(b.x, b.z)) /
				terrain::ClipQuad::EARTH_RADIUS;
		const double tol = SIDE_TOL + lean;
		for (int k = 0; k < 4; ++k) {
			const P2 p{ params_.quad[size_t(k)][0], params_.quad[size_t(k)][1] };
			const P2 q{ params_.quad[size_t(k + 1) % 4][0], params_.quad[size_t(k + 1) % 4][1] };
			if (seg_dist2(a, p, q) < tol * tol && seg_dist2(b, p, q) < tol * tol) {
				return (params_.seamless >> k) & 1;
			}
		}
		return false;
	}

	static constexpr double SIDE_TOL = 0.5; // m, plus the lean at height: a tile-edge segment this close to a quad side lies on it

	size_t simplified_removed() const { return removed_; }
	size_t simplified_reverted() const { return reverted_; }
	size_t memory() const {
		return edges_.uses.capacity() * sizeof(EdgeUse) + chunk_of_.capacity() * 8 + vmax_h_.capacity() * 4 +
				on_edge_.capacity() + keep_.capacity();
	}

	// Chunk (row, col) of a face: the centre of its outer ring's bounds (faces never cross a chunk line).
	std::pair<int, int> chunk_of(const Face &f) const {
		double x0 = 1e300, x1 = -1e300, z0 = 1e300, z1 = -1e300;
		for (size_t pos = 0; pos < f.ring_start[1]; ++pos) {
			const P2 p = vert(f.idx[pos]);
			x0 = std::min(x0, p.x);
			x1 = std::max(x1, p.x);
			z0 = std::min(z0, p.z);
			z1 = std::max(z1, p.z);
		}
		return { int(std::floor((z0 + z1) * 0.5 / params_.chunk_size)), int(std::floor((x0 + x1) * 0.5 / params_.chunk_size)) };
	}

	int64_t chunk_key(const Face &f) const {
		const auto rc = chunk_of(f);
		return int64_t(rc.first) * 0x100000000ll + int64_t(uint32_t(rc.second));
	}

	// Whether the ring edge with uses `r` of face `fi` ends the face's chunk region: a tile edge, a
	// hole, or a face in another chunk. `hole` tells which.
	bool outline_edge(uint32_t fi, std::pair<size_t, size_t> r, bool &hole) const {
		hole = false;
		if (r.second - r.first == 1) {
			return true;
		}
		if (r.second - r.first != 2) {
			return false;
		}
		const EdgeUse &o = edges_.uses[edges_.uses[r.first].face == fi ? r.first + 1 : r.first];
		if (classes_[part_.faces[o.face].cls].role == Role::HOLE) {
			hole = true;
			return true;
		}
		return chunk_of_[o.face] != chunk_of_[fi];
	}

	const Stats &global() const { return global_; }

	P2 vert(uint32_t i) const { return { part_.xz[size_t(i) * 2] * QUANT, part_.xz[size_t(i) * 2 + 1] * QUANT }; }

	const ClassInfo &info(const Face &f) const { return classes_[f.cls]; }

	// Height of face `f` at ring position `pos`.
	double ring_height(const Face &f, size_t pos) const {
		if (f.h[pos] == HEIGHTFIELD) {
			const P2 p = vert(f.idx[pos]);
			return hf_.sample(p.x, p.z);
		}
		return f.h[pos] * QUANT;
	}

	// The edge (uses `r`) is shared with a decided face (then it stays straight: no splits).
	bool shared_with_decided(uint32_t face, std::pair<size_t, size_t> r) const {
		for (size_t i = r.first; i < r.second; ++i) {
			const EdgeUse &u = edges_.uses[i];
			if (u.face != face && classes_[part_.faces[u.face].cls].role == Role::DECIDED) {
				return true;
			}
		}
		return false;
	}

	bool triangulate(uint32_t fi, int lod, FaceMesh &m, Stats &st) const {
		const Face &f = part_.faces[fi];
		const bool terrain = info(f).role == Role::TERRAIN;
		const double d = params_.lod_step[size_t(lod)] * hf_.spacing;
		std::vector<CDT::V2d<double>> verts;
		std::vector<CDT::Edge> cons;
		std::map<uint32_t, uint32_t> local; // global vertex -> local (a ring may touch another at a vertex)
		std::vector<P2> splits;
		auto add = [&](const P2 &p, double y, bool hf) {
			m.p.push_back(p);
			m.y.push_back(y);
			m.from_hf.push_back(hf ? 1 : 0);
			verts.push_back(CDT::V2d<double>(p.x, p.z));
			return uint32_t(m.p.size() - 1);
		};
		auto ring_vertex = [&](size_t pos) {
			const uint32_t g = f.idx[pos];
			const auto it = local.find(g);
			if (it != local.end()) {
				return it->second;
			}
			const uint32_t l = add(vert(g), ring_height(f, pos), f.h[pos] == HEIGHTFIELD);
			local.emplace(g, l);
			return l;
		};
		std::vector<std::vector<Step>> rings;
		lod_rings(f, lod, rings);
		for (const auto &ring : rings) {
			for (const Step &s : ring) {
				const uint32_t a = ring_vertex(s.a);
				bool hole = false;
				const P2 pa = vert(f.idx[s.a]), pb = vert(f.idx[s.b]);
				// Skirts against other tiles and chunks, not where a neighbour tile meets this one exactly.
				// At LOD 0 both neighbours have the same vertices and walls; coarser LODs drop the walls
				// and may meet another LOD, so they keep a skirt.
				const bool boundary = outline_edge(fi, s.rng, hole) && !hole && !(lod == 0 && fixed_edge(f, s) && seamless(pa, pb, ring_height(f, s.a), ring_height(f, s.b)));
				splits.clear();
				if (terrain && !fixed_edge(f, s) && !shared_with_decided(fi, s.rng)) {
					split_points(pa, pb, f.idx[s.a] > f.idx[s.b], hf_, d, splits);
				}
				uint32_t prev = a;
				for (const P2 &q : splits) {
					const uint32_t l = add(q, hf_.sample(q.x, q.z), true);
					cons.emplace_back(prev, l);
					if (boundary) {
						m.boundary.emplace_back(prev, l);
					}
					prev = l;
				}
				const uint32_t b = ring_vertex(s.b);
				cons.emplace_back(prev, b);
				if (boundary) {
					m.boundary.emplace_back(prev, b);
				}
			}
		}
		if (terrain) {
			steiner(f, rings, lod, d, m, verts, st);
		}
		// Constraint edges never cross in a valid part (the importer nodes the arrangement once):
		// a face whose rings do fails (and the tile falls back) instead of being resolved, which
		// could add ~n²/4 vertices per face.
		try {
			CDT::Triangulation<double> cdt(CDT::VertexInsertionOrder::Auto,
					CDT::IntersectingConstraintEdges::NotAllowed, 0.0);
			cdt.insertVertices(verts);
			cdt.insertEdges(cons);
			cdt.eraseOuterTrianglesAndHoles();
			m.tris.reserve(cdt.triangles.size() * 3);
			for (const CDT::Triangle &t : cdt.triangles) {
				m.tris.insert(m.tris.end(), { uint32_t(t.vertices[0]), uint32_t(t.vertices[1]), uint32_t(t.vertices[2]) });
			}
			return true;
		} catch (const std::bad_alloc &) {
			throw; // out of memory aborts the whole mesh (mesh_ground)
		} catch (const std::exception &) {
			m.tris.clear();
		}
		return false;
	}

	// Coarse LODs: the chunk's faces as one region (its outline: tile edges, holes, chunk lines)
	// filled with the samples of the step, heights from the heightfield only — the decided
	// faces are narrower than the step there. Skirts on the outline except at holes.
	bool outline(const Job &job, FaceMesh &m, Stats &st) const {
		const double d = params_.lod_step[size_t(job.lod)] * hf_.spacing;
		std::vector<CDT::V2d<double>> verts;
		std::vector<CDT::Edge> cons;
		std::vector<std::pair<P2, P2>> segs;
		std::map<uint32_t, uint32_t> local;
		std::vector<P2> splits;
		auto add = [&](const P2 &p) {
			m.p.push_back(p);
			m.y.push_back(hf_.sample(p.x, p.z));
			m.from_hf.push_back(1);
			verts.push_back(CDT::V2d<double>(p.x, p.z));
			return uint32_t(m.p.size() - 1);
		};
		auto ring_vertex = [&](uint32_t g) {
			const auto it = local.find(g);
			if (it != local.end()) {
				return it->second;
			}
			const uint32_t l = add(vert(g));
			if (on_edge_[g] && vmax_h_[g] != HEIGHTFIELD) {
				m.y[l] = vmax_h_[g] * QUANT; // as the neighbour tile has it
				m.from_hf[l] = 0;
			}
			local.emplace(g, l);
			return l;
		};
		std::vector<std::vector<Step>> rings;
		for (uint32_t fi : job.faces) {
			const Face &f = part_.faces[fi];
			lod_rings(f, job.lod, rings);
			for (const auto &ring : rings) {
				for (const Step &s : ring) {
					bool hole = false;
					if (!outline_edge(fi, s.rng, hole)) {
						continue;
					}
					const P2 a = vert(f.idx[s.a]), b = vert(f.idx[s.b]);
					const bool fixed = fixed_edge(f, s);
					const bool skirt = !hole; // LOD 2: see triangulate(), skirts at coarse LODs stay
					segs.push_back({ a, b });
					splits.clear();
					if (!fixed) {
						split_points(a, b, f.idx[s.a] > f.idx[s.b], hf_, d, splits);
					}
					uint32_t prev = ring_vertex(f.idx[s.a]);
					for (const P2 &p : splits) {
						const uint32_t l = add(p);
						cons.emplace_back(prev, l);
						if (skirt) {
							m.boundary.emplace_back(prev, l);
						}
						prev = l;
					}
					const uint32_t l = ring_vertex(f.idx[s.b]);
					cons.emplace_back(prev, l);
					if (skirt) {
						m.boundary.emplace_back(prev, l);
					}
				}
			}
		}
		if (segs.empty()) {
			return false;
		}
		steiner_in(segs, job.lod, d, m, verts, st);
		const size_t inputs = verts.size();
		try {
			CDT::Triangulation<double> cdt(CDT::VertexInsertionOrder::Auto,
					CDT::IntersectingConstraintEdges::NotAllowed, 0.0);
			cdt.insertVertices(verts);
			cdt.insertEdges(cons);
			cdt.eraseOuterTrianglesAndHoles();
			for (size_t i = inputs; i < cdt.vertices.size(); ++i) {
				const P2 p{ cdt.vertices[i].x, cdt.vertices[i].y };
				m.p.push_back(p);
				m.y.push_back(hf_.sample(p.x, p.z));
				m.from_hf.push_back(1);
			}
			for (const CDT::Triangle &t : cdt.triangles) {
				m.tris.insert(m.tris.end(), { uint32_t(t.vertices[0]), uint32_t(t.vertices[1]), uint32_t(t.vertices[2]) });
			}
			return true;
		} catch (const std::bad_alloc &) {
			throw;
		} catch (const std::exception &) {
			++st.outlines_failed;
			m = FaceMesh();
			return false;
		}
	}

	// The heightfield samples of the LOD step strictly inside face `f` and farther than the margin
	// from its rings.
	void steiner(const Face &f, const std::vector<std::vector<Step>> &rings, int lod, double d, FaceMesh &m,
			std::vector<CDT::V2d<double>> &verts, Stats &st) const {
		std::vector<std::pair<P2, P2>> segs;
		segs.reserve(f.idx.size());
		for (const auto &ring : rings) {
			for (const Step &s : ring) {
				segs.push_back({ vert(f.idx[s.a]), vert(f.idx[s.b]) });
			}
		}
		steiner_in(segs, lod, d, m, verts, st, lod == 0);
	}

	// The samples strictly inside the region bounded by `segs` (even-odd), see steiner(). With
	// `coarse`, flat ground away from the rings takes only the coarse grid (Params::coarse_step).
	void steiner_in(const std::vector<std::pair<P2, P2>> &segs, int lod, double d, FaceMesh &m,
			std::vector<CDT::V2d<double>> &verts, Stats &st, bool coarse = false) const {
		const int step = params_.lod_step[size_t(lod)];
		const double margin = params_.steiner_margin * d;
		const int cs = params_.coarse_step;
		coarse = coarse && cs > step && cs % step == 0;
		const double far = params_.coarse_near;
		std::vector<const std::pair<P2, P2> *> near_far;
		// Whether coarse cell (R, C) is flat: every sample of the step in it (edges included) lies
		// within coarse_tol of both diagonal planes of its corners (a twisted cell is not flat).
		std::unordered_map<int64_t, bool> flat_cells;
		auto cell_flat = [&](int R, int C) {
			if (R < 0 || C < 0 || (R + 1) * cs > hf_.depth - 1 || (C + 1) * cs > hf_.width - 1) {
				return false; // the grid's last partial cell keeps its samples
			}
			const int64_t key = int64_t(R) * 0x100000 + C;
			const auto it = flat_cells.find(key);
			if (it != flat_cells.end()) {
				return it->second;
			}
			const int ra = R * cs, ca = C * cs, rb = ra + cs, cb = ca + cs;
			const double a = hf_.at(ra, ca), b = hf_.at(ra, cb), cc = hf_.at(rb, ca), d = hf_.at(rb, cb);
			bool flat = true;
			for (int r = ra; r <= rb && flat; r += step) {
				for (int c = ca; c <= cb && flat; c += step) {
					const double tz = double(r - ra) / cs, tx = double(c - ca) / cs;
					const double bc = tx + tz <= 1.0 ? a + tx * (b - a) + tz * (cc - a) : d + (1.0 - tx) * (cc - d) + (1.0 - tz) * (b - d);
					const double ad = tx >= tz ? a + tx * (b - a) + tz * (d - b) : a + tz * (cc - a) + tx * (d - cc);
					const double h = hf_.at(r, c);
					flat = std::abs(h - bc) < params_.coarse_tol && std::abs(h - ad) < params_.coarse_tol;
				}
			}
			flat_cells.emplace(key, flat);
			return flat;
		};
		// A sample off the coarse grid may go if every coarse cell it belongs to is flat.
		auto coarse_flat = [&](int r, int c) {
			const int R0 = (r % cs == 0) ? r / cs - 1 : r / cs, R1 = r / cs;
			const int C0 = (c % cs == 0) ? c / cs - 1 : c / cs, C1 = c / cs;
			for (int R = R0; R <= R1; ++R) {
				for (int C = C0; C <= C1; ++C) {
					if (!cell_flat(R, C)) {
						return false;
					}
				}
			}
			return true;
		};
		double z0 = 1e300, z1 = -1e300;
		for (const auto &e : segs) {
			z0 = std::min({ z0, e.first.z, e.second.z });
			z1 = std::max({ z1, e.first.z, e.second.z });
		}
		const double s = hf_.spacing;
		const int r0 = std::max(0, int(std::ceil((z0 - hf_.min_z) / (s * step))) * step);
		const int r1 = std::min(hf_.depth - 1, int(std::floor((z1 - hf_.min_z) / s)));
		std::vector<double> cross;
		std::vector<const std::pair<P2, P2> *> near;
		for (int r = r0; r <= r1; r += step) {
			const double z = hf_.min_z + r * s;
			cross.clear();
			near.clear();
			near_far.clear();
			for (const auto &e : segs) {
				const double lo = std::min(e.first.z, e.second.z), hi = std::max(e.first.z, e.second.z);
				if (z >= lo && z < hi) {
					cross.push_back(e.first.x + (z - e.first.z) / (e.second.z - e.first.z) * (e.second.x - e.first.x));
				}
				if (z >= lo - margin && z <= hi + margin) {
					near.push_back(&e);
				}
				if (coarse && z >= lo - far && z <= hi + far) {
					near_far.push_back(&e);
				}
			}
			std::sort(cross.begin(), cross.end());
			for (size_t k = 0; k + 1 < cross.size(); k += 2) {
				const int c0 = std::max(0, int(std::ceil((cross[k] - hf_.min_x) / (s * step))) * step);
				for (int c = c0; c < hf_.width; c += step) {
					const double x = hf_.min_x + c * s;
					if (x >= cross[k + 1]) {
						break;
					}
					if (x <= cross[k]) {
						continue;
					}
					const P2 p{ x, z };
					if (coarse && (r % cs != 0 || c % cs != 0) && coarse_flat(r, c)) {
						bool close = false;
						for (const auto *e : near_far) {
							if (seg_dist2(p, e->first, e->second) < far * far) {
								close = true;
								break;
							}
						}
						if (!close) {
							continue; // flat and away from the outlines: the coarse grid carries it
						}
					}
					bool clear = true;
					for (const auto *e : near) {
						if (seg_dist2(p, e->first, e->second) < margin * margin) {
							clear = false;
							break;
						}
					}
					if (!clear) {
						continue;
					}
					m.p.push_back(p);
					m.y.push_back(hf_.at(r, c));
					m.from_hf.push_back(1);
					verts.push_back(CDT::V2d<double>(x, z));
					if (lod == 0) {
						++st.steiner;
					}
				}
			}
		}
	}

	std::array<float, 4> colour(Kind kind, double x, double y, double z, int lod) const {
		std::array<float, 4> c = { 1.0f, 1.0f, 1.0f, 0.0f };
		if (kind == KIND_TERRAIN) {
			const std::array<float, 3> rgb = ground_ ? ground_->colour_at(x, z) : terrain::DEFAULT_GROUND;
			c = { rgb[0], rgb[1], rgb[2], 0.0f };
		}
		if (lamps_ && lod < params_.lit_lods) {
			c[3] = lamps_->at(x, y, z);
		}
		return c;
	}

	void run(const Job &job, Chunk &out, Stats &st) const {
		out.row = job.row;
		out.col = job.col;
		out.lod = job.lod;
		out.centre_x = (job.col + 0.5) * params_.chunk_size;
		out.centre_z = (job.row + 0.5) * params_.chunk_size;
		std::array<SurfaceBuilder, KIND_COUNT> sb;
		for (int k = 0; k < KIND_COUNT; ++k) {
			sb[size_t(k)].s = &out.surfaces[size_t(k)];
			sb[size_t(k)].cx = out.centre_x;
			sb[size_t(k)].cz = out.centre_z;
		}
		const double d = params_.lod_step[size_t(job.lod)] * hf_.spacing;
		struct Skirt {
			Kind kind;
			P2 a, b;
			double ya, yb;
		};
		std::vector<Skirt> skirts;
		if (job.lod >= params_.own_lods) {
			FaceMesh m;
			if (outline(job, m, st)) {
				SurfaceBuilder &b = sb[KIND_TERRAIN];
				std::vector<int32_t> ids(m.p.size(), -1);
				auto id = [&](uint32_t l) {
					if (ids[l] < 0) {
						ids[l] = b.vertex(m.p[l].x, m.y[l], m.p[l].z, true,
								colour(KIND_TERRAIN, m.p[l].x, m.y[l], m.p[l].z, job.lod));
					}
					return ids[l];
				};
				for (size_t t = 0; t + 2 < m.tris.size(); t += 3) {
					b.triangle(id(m.tris[t]), id(m.tris[t + 1]), id(m.tris[t + 2]));
				}
				for (const auto &e : m.boundary) {
					skirts.push_back({ KIND_TERRAIN, m.p[e.first], m.p[e.second], m.y[e.first], m.y[e.second] });
				}
			}
		}
		for (uint32_t fi : job.lod >= params_.own_lods ? std::vector<uint32_t>() : job.faces) {
			const Face &f = part_.faces[fi];
			const ClassInfo &ci = info(f);
			FaceMesh m;
			if (!triangulate(fi, job.lod, m, st)) {
				++st.faces_failed; // at any LOD: a hole there too
				continue;
			}
			if (job.lod == 0) {
				++st.faces;
			}
			const Kind kind = ci.kind;
			SurfaceBuilder &b = sb[kind];
			std::vector<int32_t> ids(m.p.size(), -1);
			auto id = [&](uint32_t l) {
				if (ids[l] < 0) {
					ids[l] = b.vertex(m.p[l].x, m.y[l], m.p[l].z, m.from_hf[l] != 0,
							colour(kind, m.p[l].x, m.y[l], m.p[l].z, job.lod));
				}
				return ids[l];
			};
			for (size_t t = 0; t + 2 < m.tris.size(); t += 3) {
				b.triangle(id(m.tris[t]), id(m.tris[t + 1]), id(m.tris[t + 2]));
			}
			for (const auto &e : m.boundary) {
				skirts.push_back({ kind, m.p[e.first], m.p[e.second], m.y[e.first], m.y[e.second] });
			}
		}
		for (SurfaceBuilder &b : sb) {
			b.finish_normals(hf_, d);
		}
		if (job.lod < params_.wall_lods) {
			walls(job, sb[KIND_WALL], st);
		}
		if (job.lod == 0) {
			for (const Surface &s : out.surfaces) {
				for (int32_t i : s.indices) {
					out.collision.insert(out.collision.end(), s.positions.begin() + size_t(i) * 3,
							s.positions.begin() + size_t(i) * 3 + 3);
				}
			}
		}
		const double depth = params_.skirt_depth[size_t(job.lod)];
		for (const Skirt &k : skirts) {
			const double dx = k.b.x - k.a.x, dz = k.b.z - k.a.z;
			const double len = std::sqrt(dx * dx + dz * dz);
			if (len < 1e-6) {
				continue;
			}
			// The face lies left of a -> b (x/z counter-clockwise): the skirt faces right, outwards.
			const std::array<double, 3> n = { dz / len, 0.0, -dx / len };
			SurfaceBuilder &b = sb[k.kind];
			const std::array<float, 4> rgba = colour(k.kind, k.a.x, k.ya, k.a.z, job.lod);
			const int32_t a0 = b.loose(k.a.x, k.ya, k.a.z, n, rgba), b0 = b.loose(k.b.x, k.yb, k.b.z, n, rgba);
			const int32_t a1 = b.loose(k.a.x, k.ya - depth, k.a.z, n, rgba), b1 = b.loose(k.b.x, k.yb - depth, k.b.z, n, rgba);
			quad(b, a0, b0, b1, a1, n);
		}
		for (SurfaceBuilder &b : sb) { // the fixed normals of walls and skirts
			for (size_t i = 0; i < b.grad.size(); ++i) {
				if (b.grad[i] == 2) {
					for (int k = 0; k < 3; ++k) {
						b.s->normals[i * 3 + k] = float(b.acc[i * 3 + k]);
					}
				}
			}
		}
	}

	// Two triangles a-b-c, a-c-d, wound so their front faces along `n`.
	static void quad(SurfaceBuilder &b, int32_t a, int32_t bb, int32_t c, int32_t dd, const std::array<double, 3> &n) {
		tri(b, a, bb, c, n);
		tri(b, a, c, dd, n);
	}

	static void tri(SurfaceBuilder &b, int32_t a, int32_t c1, int32_t c2, const std::array<double, 3> &n) {
		const float *pa = &b.s->positions[size_t(a) * 3], *pb = &b.s->positions[size_t(c1) * 3],
					*pc = &b.s->positions[size_t(c2) * 3];
		const double ux = pc[0] - pa[0], uy = pc[1] - pa[1], uz = pc[2] - pa[2];
		const double vx = pb[0] - pa[0], vy = pb[1] - pa[1], vz = pb[2] - pa[2];
		const double fn[3] = { uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx };
		const double area2 = fn[0] * fn[0] + fn[1] * fn[1] + fn[2] * fn[2];
		if (area2 < 1e-12) {
			return; // zero height at this end
		}
		if (fn[0] * n[0] + fn[1] * n[1] + fn[2] * n[2] >= 0) {
			b.triangle(a, c1, c2);
		} else {
			b.triangle(a, c2, c1);
		}
	}

	// Vertical walls along the edges where this chunk's faces meet a neighbour at another height.
	// Each edge is closed once, by the face with the smaller index.
	void walls(const Job &job, SurfaceBuilder &b, Stats &st) const {
		for (uint32_t fi : job.faces) {
			const Face &f = part_.faces[fi];
			if (info(f).role == Role::HOLE) {
				continue;
			}
			for (size_t pos = 0; pos < f.idx.size(); ++pos) {
				const size_t nxt = next_pos(f, pos);
				const auto rng = edges_.range(edge_key(f.idx[pos], f.idx[nxt]));
				if (rng.second - rng.first != 2) {
					continue;
				}
				const EdgeUse &o = edges_.uses[edges_.uses[rng.first].face == fi && edges_.uses[rng.first].pos == pos
								? rng.first + 1
								: rng.first];
				if (o.face <= fi) {
					continue;
				}
				const Face &g = part_.faces[o.face];
				const Role rf = info(f).role, rg = info(g).role;
				if (rg == Role::HOLE) {
					continue;
				}
				// The other face's heights at this edge's ends a (= f.idx[pos]) and b.
				const size_t onext = next_pos(g, o.pos);
				const bool same = g.idx[o.pos] == f.idx[pos];
				const double fa = ring_height(f, pos), fb = ring_height(f, nxt);
				const double ga = ring_height(g, same ? o.pos : onext), gb = ring_height(g, same ? onext : o.pos);
				const double da = fa - ga, db = fb - gb;
				if (std::abs(da) <= EPS_Y && std::abs(db) <= EPS_Y) {
					continue;
				}
				if (rf != Role::DECIDED && rg != Role::DECIDED) {
					++st.step_mismatches; // both follow the terrain along the edge: no straight wall
					continue;
				}
				const P2 a = vert(f.idx[pos]), c = vert(f.idx[nxt]);
				const double dx = c.x - a.x, dz = c.z - a.z;
				const double len = std::sqrt(dx * dx + dz * dz);
				if (len < 1e-6) {
					continue;
				}
				// f lies left of a -> c: a wall facing g (lower f) faces left, else right.
				const std::array<double, 3> left = { -dz / len, 0.0, dx / len };
				const std::array<double, 3> right = { dz / len, 0.0, -dx / len };
				const std::array<float, 4> rgba = colour(KIND_WALL, a.x, std::max(fa, ga), a.z, job.lod);
				if (job.lod == 0) {
					++st.walls;
				}
				if (da * db >= 0 || std::abs(da) <= EPS_Y || std::abs(db) <= EPS_Y) {
					const auto &n = (da + db < 0) ? left : right; // f lower: face towards f
					const int32_t ab = b.loose(a.x, std::min(fa, ga), a.z, n, rgba), at = b.loose(a.x, std::max(fa, ga), a.z, n, rgba);
					const int32_t cb = b.loose(c.x, std::min(fb, gb), c.z, n, rgba), ct = b.loose(c.x, std::max(fb, gb), c.z, n, rgba);
					quad(b, ab, cb, ct, at, n);
				} else {
					// The step changes sides along the edge: two triangles meeting where f = g.
					const double t = da / (da - db);
					const P2 m{ a.x + t * dx, a.z + t * dz };
					const double ym = fa + t * (fb - fa);
					const auto &na = da < 0 ? left : right;
					const auto &nc = db < 0 ? left : right;
					tri(b, b.loose(a.x, std::min(fa, ga), a.z, na, rgba), b.loose(m.x, ym, m.z, na, rgba),
							b.loose(a.x, std::max(fa, ga), a.z, na, rgba), na);
					tri(b, b.loose(m.x, ym, m.z, nc, rgba), b.loose(c.x, std::min(fb, gb), c.z, nc, rgba),
							b.loose(c.x, std::max(fb, gb), c.z, nc, rgba), nc);
				}
			}
		}
	}

private:
	// Outline simplification for the coarse LODs (Params::simplify_from): keep_[v] says whether
	// vertex v stays. Runs of edges between kept vertices with the same faces on both sides
	// (chains) are simplified by Douglas-Peucker, the same way for both faces; tile edges,
	// junctions, nonmanifold and one-face edges, and changes between decided and heightfield
	// heights keep their vertices. A simplified chain that would cross or touch another outline
	// (or itself) is reverted to its full detail, until no crossing is left.
	void simplify() {
		const size_t nv = part_.vertex_count();
		keep_.assign(nv, 0);
		struct UEdge {
			uint32_t a, b;
			size_t lo, hi;
		};
		std::vector<UEdge> ue;
		for (size_t i = 0; i < edges_.uses.size();) {
			const auto r = edges_.range(edges_.uses[i].key);
			ue.push_back({ uint32_t(edges_.uses[i].key >> 32), uint32_t(edges_.uses[i].key & 0xffffffffu), r.first, r.second });
			i = r.second;
		}
		std::vector<uint32_t> start(nv + 1, 0);
		for (const UEdge &e : ue) {
			++start[e.a + 1];
			++start[e.b + 1];
		}
		for (size_t v = 0; v < nv; ++v) {
			start[v + 1] += start[v];
		}
		std::vector<uint32_t> adj(start[nv]);
		{
			std::vector<uint32_t> fill(start.begin(), start.end() - 1);
			for (uint32_t i = 0; i < ue.size(); ++i) {
				adj[fill[ue[i].a]++] = i;
				adj[fill[ue[i].b]++] = i;
			}
		}
		auto two_faces = [&](const UEdge &e) {
			return e.hi - e.lo == 2 && edges_.uses[e.lo].face != edges_.uses[e.lo + 1].face;
		};
		auto same_faces = [&](const UEdge &x, const UEdge &y) {
			return edges_.uses[x.lo].face == edges_.uses[y.lo].face && edges_.uses[x.lo + 1].face == edges_.uses[y.lo + 1].face;
		};
		for (size_t v = 0; v < nv; ++v) {
			if (start[v + 1] - start[v] != 2) {
				keep_[v] = 1;
				continue;
			}
			const UEdge &e0 = ue[adj[start[v]]], &e1 = ue[adj[start[v] + 1]];
			if (!two_faces(e0) || !two_faces(e1) || !same_faces(e0, e1)) {
				keep_[v] = 1;
			}
		}
		for (const Face &f : part_.faces) {
			for (size_t r = 0; r < f.rings(); ++r) {
				const size_t begin = f.ring_start[r], end = f.ring_start[r + 1];
				for (size_t pos = begin; pos < end; ++pos) {
					const size_t prev = pos > begin ? pos - 1 : end - 1;
					const size_t nxt = pos + 1 < end ? pos + 1 : begin;
					const bool hf = f.h[pos] == HEIGHTFIELD;
					if (hf != (f.h[prev] == HEIGHTFIELD) || hf != (f.h[nxt] == HEIGHTFIELD)) {
						keep_[f.idx[pos]] = 1;
					}
				}
			}
		}
		// Chains from every kept vertex; edges left over form closed loops without a kept vertex:
		// those stay whole.
		struct Chain {
			std::vector<uint32_t> v;
			std::vector<uint8_t> kept;
			bool changed = false;
		};
		std::vector<Chain> chains;
		std::vector<uint8_t> done(ue.size(), 0);
		for (uint32_t v = 0; v < nv; ++v) {
			if (!keep_[v]) {
				continue;
			}
			for (uint32_t k = start[v]; k < start[v + 1]; ++k) {
				uint32_t e = adj[k];
				if (done[e]) {
					continue;
				}
				Chain c;
				c.v.push_back(v);
				std::vector<uint32_t> ce;
				uint32_t cur = v;
				while (true) {
					done[e] = 1;
					ce.push_back(e);
					const uint32_t n = ue[e].a == cur ? ue[e].b : ue[e].a;
					c.v.push_back(n);
					if (keep_[n]) {
						break;
					}
					e = adj[start[n]] == e ? adj[start[n] + 1] : adj[start[n]];
					cur = n;
				}
				c.kept.assign(c.v.size(), 1);
				if (c.v.size() > 2 && two_faces(ue[ce[0]])) {
					dp(c.v, ce, ue.data(), c.kept);
					for (uint8_t kk : c.kept) {
						c.changed |= kk == 0;
					}
				}
				chains.push_back(std::move(c));
			}
		}
		std::vector<std::pair<uint32_t, uint32_t>> loose; // edges of whole loops (never simplified)
		for (uint32_t i = 0; i < ue.size(); ++i) {
			if (!done[i]) {
				keep_[ue[i].a] = 1;
				keep_[ue[i].b] = 1;
				loose.push_back({ ue[i].a, ue[i].b });
			}
		}
		// Crossing check on the simplified outlines (exact, integer millimetres).
		struct Seg {
			uint32_t a, b;
			int32_t chain; // -1: a loop edge
		};
		size_t tests = 0; // pair tests over all rounds (Params::simplify_max_tests)
		for (int round = 0; round < 64; ++round) {
			std::vector<Seg> segs;
			for (int32_t ci = 0; ci < int32_t(chains.size()); ++ci) {
				const Chain &c = chains[size_t(ci)];
				size_t last = 0;
				for (size_t i = 1; i < c.v.size(); ++i) {
					if (c.kept[i]) {
						segs.push_back({ c.v[last], c.v[i], ci });
						last = i;
					}
				}
			}
			for (const auto &e : loose) {
				segs.push_back({ e.first, e.second, -1 });
			}
			const int64_t cell = 32000; // mm
			std::unordered_map<int64_t, std::vector<uint32_t>> grid;
			for (uint32_t i = 0; i < segs.size(); ++i) {
				const Seg &s = segs[i];
				if (s.chain < 0 || !chains[size_t(s.chain)].changed) {
					continue; // unchanged outlines never cross each other (the importer nodes them)
				}
				const int64_t x0 = std::min(part_.xz[size_t(s.a) * 2], part_.xz[size_t(s.b) * 2]);
				const int64_t x1 = std::max(part_.xz[size_t(s.a) * 2], part_.xz[size_t(s.b) * 2]);
				const int64_t z0 = std::min(part_.xz[size_t(s.a) * 2 + 1], part_.xz[size_t(s.b) * 2 + 1]);
				const int64_t z1 = std::max(part_.xz[size_t(s.a) * 2 + 1], part_.xz[size_t(s.b) * 2 + 1]);
				for (int64_t cx = floordiv(x0, cell); cx <= floordiv(x1, cell); ++cx) {
					for (int64_t cz = floordiv(z0, cell); cz <= floordiv(z1, cell); ++cz) {
						grid[cx * 0x100000ll + cz].push_back(i);
					}
				}
			}
			// Unchanged segments are tested against the changed ones in the cells they touch.
			std::vector<uint8_t> revert(chains.size(), 0);
			bool any = false;
			const size_t max_tests = params_.simplify_max_tests;
			auto test = [&](uint32_t i, uint32_t j) {
				if (++tests > max_tests) {
					return; // over budget: the round ends below and nothing is simplified
				}
				const Seg &s = segs[i], &t = segs[j];
				if (s.chain >= 0 && s.chain == t.chain && (s.a == t.b || s.b == t.a) && !(s.a == t.b && s.b == t.a)) {
					if (!collinear_overlap(s, t)) {
						return; // neighbours along one chain
					}
				} else if (!cross(s.a, s.b, t.a, t.b)) {
					return;
				}
				for (const Seg *x : { &s, &t }) {
					if (x->chain >= 0 && chains[size_t(x->chain)].changed) {
						revert[size_t(x->chain)] = 1;
						any = true;
					}
				}
			};
			for (const auto &kv : grid) {
				if (tests > max_tests) {
					break;
				}
				const auto &ids = kv.second;
				if (ids.size() > params_.simplify_max_cell) { // a hostile or absurdly dense cell: keep its chains whole
					for (uint32_t i : ids) {
						revert[size_t(segs[i].chain)] = 1;
						any = true;
					}
					continue;
				}
				for (size_t i = 0; i < ids.size() && tests <= max_tests; ++i) {
					for (size_t j = i + 1; j < ids.size(); ++j) {
						test(ids[i], ids[j]);
					}
				}
			}
			for (uint32_t i = 0; i < segs.size() && tests <= max_tests; ++i) {
				const Seg &s = segs[i];
				if (s.chain >= 0 && chains[size_t(s.chain)].changed) {
					continue;
				}
				const int64_t x0 = std::min(part_.xz[size_t(s.a) * 2], part_.xz[size_t(s.b) * 2]);
				const int64_t x1 = std::max(part_.xz[size_t(s.a) * 2], part_.xz[size_t(s.b) * 2]);
				const int64_t z0 = std::min(part_.xz[size_t(s.a) * 2 + 1], part_.xz[size_t(s.b) * 2 + 1]);
				const int64_t z1 = std::max(part_.xz[size_t(s.a) * 2 + 1], part_.xz[size_t(s.b) * 2 + 1]);
				for (int64_t cx = floordiv(x0, cell); cx <= floordiv(x1, cell); ++cx) {
					for (int64_t cz = floordiv(z0, cell); cz <= floordiv(z1, cell); ++cz) {
						const auto it = grid.find(cx * 0x100000ll + cz);
						if (it == grid.end() || it->second.size() > params_.simplify_max_cell) {
							continue; // none, or reverted whole above
						}
						for (uint32_t j : it->second) {
							test(i, j);
						}
					}
				}
			}
			if (tests > max_tests) { // hostile or absurd density: no simplification at all
				for (Chain &c : chains) {
					reverted_ += c.changed ? 1 : 0;
					c.kept.assign(c.v.size(), 1);
					c.changed = false;
				}
				break;
			}
			if (!any) {
				break;
			}
			for (size_t ci = 0; ci < chains.size(); ++ci) {
				if (revert[ci]) {
					chains[ci].kept.assign(chains[ci].v.size(), 1);
					chains[ci].changed = false;
					++reverted_;
				}
			}
			if (round == 63) { // not settled: keep every vertex
				for (Chain &c : chains) {
					c.kept.assign(c.v.size(), 1);
				}
			}
		}
		for (const Chain &c : chains) {
			for (size_t i = 1; i + 1 < c.v.size(); ++i) {
				keep_[c.v[i]] = c.kept[i];
				removed_ += c.kept[i] ? 0 : 1;
			}
		}
	}

	static int64_t floordiv(int64_t a, int64_t b) { return a >= 0 ? a / b : -((-a + b - 1) / b); }

	int64_t ix(uint32_t v) const { return part_.xz[size_t(v) * 2]; }
	int64_t iz(uint32_t v) const { return part_.xz[size_t(v) * 2 + 1]; }

	int orient(uint32_t a, uint32_t b, uint32_t c) const {
		// 128-bit: millimetre differences reach 2^32 and their products overflow 64 bits.
		const __int128 o = __int128(ix(b) - ix(a)) * (iz(c) - iz(a)) - __int128(iz(b) - iz(a)) * (ix(c) - ix(a));
		return o > 0 ? 1 : (o < 0 ? -1 : 0);
	}

	// c lies on segment a-b (collinear, within its bounds).
	bool on_segment(uint32_t a, uint32_t b, uint32_t c) const {
		return orient(a, b, c) == 0 && std::min(ix(a), ix(b)) <= ix(c) && ix(c) <= std::max(ix(a), ix(b)) &&
				std::min(iz(a), iz(b)) <= iz(c) && iz(c) <= std::max(iz(a), iz(b));
	}

	template <typename S>
	bool collinear_overlap(const S &s, const S &t) const {
		// Two segments sharing one end overlap if the other end of one lies on the other.
		const uint32_t shared = (s.a == t.a || s.a == t.b) ? s.a : s.b;
		const uint32_t so = s.a == shared ? s.b : s.a, to = t.a == shared ? t.b : t.a;
		return (so != shared && on_segment(shared, so, to)) || (to != shared && on_segment(shared, to, so));
	}

	// Whether segments a-b and c-d intersect anywhere except a shared end (by vertex index):
	// proper crossings, an end on the other segment, collinear overlaps, identical segments.
	bool cross(uint32_t a, uint32_t b, uint32_t c, uint32_t d) const {
		const int shared = int(a == c) + int(a == d) + int(b == c) + int(b == d);
		if (shared >= 2) {
			return true; // the same segment twice (two chains collapsed onto one chord)
		}
		if (shared == 1) {
			struct S {
				uint32_t a, b;
			};
			return collinear_overlap(S{ a, b }, S{ c, d });
		}
		const int o1 = orient(a, b, c), o2 = orient(a, b, d), o3 = orient(c, d, a), o4 = orient(c, d, b);
		if (o1 * o2 < 0 && o3 * o4 < 0) {
			return true;
		}
		return on_segment(a, b, c) || on_segment(a, b, d) || on_segment(c, d, a) || on_segment(c, d, b);
	}

	// Douglas-Peucker over chain vertices `v` (edges `ce`, each with the same two faces): marks the
	// vertices to drop in `kept` (0). Error of a vertex against the chord of its run: the distance
	// across (x/z) over simplify_xz and the height difference of each face with decided heights
	// over simplify_y; heightfield vertices follow the terrain anyway.
	template <typename UE>
	void dp(const std::vector<uint32_t> &v, const std::vector<uint32_t> &ce, const UE *ue, std::vector<uint8_t> &kept) const {
		const size_t n = v.size();
		const uint32_t f0 = edges_.uses[ue[ce[0]].lo].face, f1 = edges_.uses[ue[ce[0]].lo + 1].face;
		std::vector<int32_t> h[2] = { std::vector<int32_t>(n, HEIGHTFIELD), std::vector<int32_t>(n, HEIGHTFIELD) };
		for (size_t k = 0; k < ce.size(); ++k) {
			for (size_t u = ue[ce[k]].lo; u < ue[ce[k]].hi; ++u) {
				const EdgeUse &use = edges_.uses[u];
				const Face &f = part_.faces[use.face];
				const int j = use.face == f0 ? 0 : (use.face == f1 ? 1 : -1);
				if (j < 0) {
					continue;
				}
				const int32_t ha = f.h[use.pos], hb = f.h[next_pos(f, use.pos)];
				if (f.idx[use.pos] == v[k]) {
					h[j][k] = ha;
					h[j][k + 1] = hb;
				} else {
					h[j][k] = hb;
					h[j][k + 1] = ha;
				}
			}
		}
		std::fill(kept.begin(), kept.end(), 0);
		kept[0] = kept[n - 1] = 1;
		std::vector<std::pair<size_t, size_t>> stack = { { 0, n - 1 } };
		while (!stack.empty()) {
			const auto [lo, hi] = stack.back();
			stack.pop_back();
			if (hi - lo < 2) {
				continue;
			}
			const P2 a = vert(v[lo]), b = vert(v[hi]);
			const double dx = b.x - a.x, dz = b.z - a.z, l2 = dx * dx + dz * dz;
			double worst = 0.0;
			size_t at = lo;
			for (size_t i = lo + 1; i < hi; ++i) {
				const P2 p = vert(v[i]);
				const double t = l2 > 0 ? std::clamp(((p.x - a.x) * dx + (p.z - a.z) * dz) / l2, 0.0, 1.0) : 0.0;
				double e = std::sqrt(seg_dist2(p, a, b)) / params_.simplify_xz;
				for (int j = 0; j < 2; ++j) {
					if (h[j][i] != HEIGHTFIELD && h[j][lo] != HEIGHTFIELD && h[j][hi] != HEIGHTFIELD) {
						const double y = h[j][lo] + t * double(h[j][hi] - h[j][lo]);
						e = std::max(e, std::abs(h[j][i] - y) * QUANT / params_.simplify_y);
					}
				}
				if (e > worst) {
					worst = e;
					at = i;
				}
			}
			if (worst > 1.0) {
				kept[at] = 1;
				stack.push_back({ lo, at });
				stack.push_back({ at, hi });
			}
		}
	}

	const Part &part_;
	const std::vector<ClassInfo> &classes_;
	const terrain::Heightfield &hf_;
	const terrain::GroundCover *ground_;
	const terrain::LampLight *lamps_;
	const Params &params_;
	Edges edges_;
	Stats global_;
	std::vector<int64_t> chunk_of_;
	std::vector<int32_t> vmax_h_;
	std::vector<uint8_t> on_edge_;
	std::vector<uint8_t> keep_;
	size_t removed_ = 0, reverted_ = 0;
};

} // namespace

ClassInfo class_info(const std::string &name) {
	ClassInfo c;
	if (name == "road") {
		c = { Role::DECIDED, KIND_ROAD };
	} else if (name == "sidewalk" || name == "path") {
		c = { Role::DECIDED, KIND_SIDEWALK };
	} else if (name == "paved") {
		c = { Role::TERRAIN, KIND_ROAD };
	} else if (name == "paving") {
		c = { Role::TERRAIN, KIND_SIDEWALK };
	} else if (name == "hole") {
		c.role = Role::HOLE;
	}
	return c; // ground, gravel, sand, rail, water and unknown names: terrain
}

namespace {

bool decode_part(const uint8_t *data, size_t size, const std::vector<ClassInfo> &classes, Part &out, std::string &error) {
	out = Part();
	size_t off = 0;
	auto need = [&](uint64_t n) {
		if (uint64_t(off) + n > uint64_t(size)) {
			error = "truncated ground part";
			return false;
		}
		return true;
	};
	if (!need(16)) {
		return false;
	}
	if (std::memcmp(data, "OBGD", 4) != 0) {
		error = "not a ground part (magic)";
		return false;
	}
	const uint32_t version = rd_u32(data + 4), nv = rd_u32(data + 8), nf = rd_u32(data + 12);
	if (version != PART_VERSION) {
		error = "ground part version " + std::to_string(version) + " is not supported";
		return false;
	}
	off = 16;
	if (!need(uint64_t(nv) * 8)) {
		return false;
	}
	out.xz.resize(size_t(nv) * 2);
	for (size_t i = 0; i < out.xz.size(); ++i) {
		out.xz[i] = rd_i32(data + off + i * 4);
	}
	off += size_t(nv) * 8;
	// Every face takes at least 4 + 4 + 3 * 8 bytes: refuse absurd counts before reserving.
	if (uint64_t(nf) * 32 > uint64_t(size - off)) {
		error = "truncated ground part (face count)";
		return false;
	}
	out.faces.reserve(nf);
	for (uint32_t fi = 0; fi < nf; ++fi) {
		if (!need(4)) {
			return false;
		}
		Face f;
		f.cls = data[off];
		const uint32_t nr = uint32_t(data[off + 2]) | uint32_t(data[off + 3]) << 8;
		off += 4;
		if (f.cls >= classes.size() || nr == 0) {
			error = "bad ground face " + std::to_string(fi) + " (class " + std::to_string(f.cls) + ", " +
					std::to_string(nr) + " rings)";
			return false;
		}
		if (!need(uint64_t(nr) * 4)) {
			return false;
		}
		std::vector<uint32_t> sizes(nr);
		uint64_t total = 0;
		for (uint32_t r = 0; r < nr; ++r) {
			sizes[r] = rd_u32(data + off + r * 4);
			total += sizes[r];
		}
		off += size_t(nr) * 4;
		if (!need(total * 8)) {
			return false;
		}
		const bool decided = classes[f.cls].role == Role::DECIDED;
		f.ring_start.push_back(0);
		f.idx.reserve(size_t(total));
		f.h.reserve(size_t(total));
		for (uint32_t r = 0; r < nr; ++r) {
			const uint32_t n = sizes[r];
			if (n < 3) {
				error = "ground ring with fewer than 3 vertices";
				return false;
			}
			for (uint32_t k = 0; k < n; ++k) {
				const uint32_t v = rd_u32(data + off + k * 4);
				if (v >= nv) {
					error = "ground vertex index out of range";
					return false;
				}
				f.idx.push_back(v);
			}
			off += size_t(n) * 4;
			// Outer ring: positive shoelace area in x/z, holes negative (walls and skirts face by it).
			double area = 0.0;
			const size_t first = f.idx.size() - n;
			for (size_t k = 0; k < n; ++k) {
				const size_t a = f.idx[first + k], b = f.idx[first + (k + 1) % n];
				area += double(out.xz[a * 2]) * double(out.xz[b * 2 + 1]) - double(out.xz[b * 2]) * double(out.xz[a * 2 + 1]);
			}
			if (r == 0 ? !(area > 0.0) : !(area < 0.0)) {
				error = "ground face " + std::to_string(fi) + " ring " + std::to_string(r) + " has the wrong orientation";
				return false;
			}
			for (uint32_t k = 0; k < n; ++k) {
				const int32_t h = rd_i32(data + off + k * 4);
				if (h == HEIGHTFIELD && decided) {
					error = "decided ground face with a heightfield height";
					return false;
				}
				f.h.push_back(h);
			}
			off += size_t(n) * 4;
			f.ring_start.push_back(uint32_t(f.idx.size()));
		}
		out.faces.push_back(std::move(f));
	}
	if (off != size) {
		error = "trailing bytes after the ground part";
		return false;
	}
	return true;
}

} // namespace

// The public entry points throw nothing (callers are built without exceptions): out of memory
// is reported as a refused part / an aborted mesh.
bool decode(const uint8_t *data, size_t size, const std::vector<ClassInfo> &classes, Part &out, std::string &error) {
	try {
		return decode_part(data, size, classes, out, error);
	} catch (...) {
		out = Part();
		error = "out of memory while decoding the ground part";
		return false;
	}
}

bool check(const Part &part, const terrain::Heightfield &hf, const Params &params, std::string &error) {
	const double x0 = hf.min_x - EXTENT_MARGIN, z0 = hf.min_z - EXTENT_MARGIN;
	const double x1 = hf.min_x + (hf.width - 1) * hf.spacing + EXTENT_MARGIN;
	const double z1 = hf.min_z + (hf.depth - 1) * hf.spacing + EXTENT_MARGIN;
	for (size_t i = 0; i < part.vertex_count(); ++i) {
		const double x = part.xz[i * 2] * QUANT, z = part.xz[i * 2 + 1] * QUANT;
		if (!(x >= x0 && x <= x1 && z >= z0 && z <= z1)) {
			error = "ground vertex " + std::to_string(i) + " lies outside the terrain";
			return false;
		}
	}
	// LOD 0 estimate: every ring vertex and grid-line crossing (both faces of an edge count it),
	// plus the samples of the step inside each face's bounds (per face: overlapping faces in a
	// hostile part each get their own samples).
	const double d = params.lod_step[0] * hf.spacing;
	double points = 0.0;
	for (const Face &f : part.faces) {
		double fx0 = 1e300, fx1 = -1e300, fz0 = 1e300, fz1 = -1e300;
		for (size_t pos = 0; pos < f.ring_start[1]; ++pos) {
			const double x = part.xz[size_t(f.idx[pos]) * 2] * QUANT, z = part.xz[size_t(f.idx[pos]) * 2 + 1] * QUANT;
			fx0 = std::min(fx0, x);
			fx1 = std::max(fx1, x);
			fz0 = std::min(fz0, z);
			fz1 = std::max(fz1, z);
		}
		points += (std::floor((fx1 - fx0) / d) + 1.0) * (std::floor((fz1 - fz0) / d) + 1.0);
		for (size_t pos = 0; pos < f.idx.size(); ++pos) {
			const size_t nxt = next_pos(f, pos);
			const double dx = (part.xz[size_t(f.idx[nxt]) * 2] - part.xz[size_t(f.idx[pos]) * 2]) * QUANT;
			const double dz = (part.xz[size_t(f.idx[nxt]) * 2 + 1] - part.xz[size_t(f.idx[pos]) * 2 + 1]) * QUANT;
			points += 1.0 + (std::abs(dx) + std::abs(dz)) / d;
		}
	}
	if (points > double(MAX_POINTS)) {
		error = "ground part would need ~" + std::to_string(size_t(points)) + " points (limit " +
				std::to_string(MAX_POINTS) + ")";
		return false;
	}
	return true;
}

// The shared state of TileMesher: copies of the inputs (the mesher keeps references to them).
struct TileMesher::Impl {
	Part part;
	std::vector<ClassInfo> classes;
	terrain::Heightfield hf;
	bool has_ground = false;
	terrain::GroundCover ground;
	std::unique_ptr<terrain::LampLight> lamps;
	Params params;
	std::unique_ptr<Mesher> mesher;
	std::map<std::pair<int, int>, std::vector<uint32_t>> by_chunk; // faces per chunk (row, col)
};

TileMesher::TileMesher() = default;

TileMesher::~TileMesher() {
	delete impl_;
}

bool TileMesher::init(Part part, std::vector<ClassInfo> classes, terrain::Heightfield hf, const terrain::GroundCover *ground,
		const terrain::LampLight *lamps, const Params &params, Stats *stats) {
	delete impl_;
	impl_ = nullptr;
	try {
		std::unique_ptr<Impl> im(new Impl());
		im->part = std::move(part);
		im->classes = std::move(classes);
		im->hf = std::move(hf);
		if (ground) {
			im->has_ground = true;
			im->ground = *ground;
		}
		if (lamps) {
			im->lamps.reset(new terrain::LampLight(*lamps));
		}
		im->params = params;
		im->params.lods = std::clamp(params.lods, 1, 3);
		im->mesher.reset(new Mesher(im->part, im->classes, im->hf, im->has_ground ? &im->ground : nullptr, im->lamps.get(),
				im->params));
		for (uint32_t fi = 0; fi < im->part.faces.size(); ++fi) {
			const Face &f = im->part.faces[fi];
			if (im->classes[f.cls].role != Role::HOLE) {
				im->by_chunk[im->mesher->chunk_of(f)].push_back(fi);
			}
		}
		if (stats) {
			*stats = im->mesher->global();
			stats->simplified_removed = im->mesher->simplified_removed();
			stats->simplified_reverted = im->mesher->simplified_reverted();
		}
		impl_ = im.release();
		return true;
	} catch (...) {
		if (stats) {
			*stats = Stats();
			stats->aborted = true;
		}
		return false;
	}
}

bool TileMesher::ready() const {
	return impl_ != nullptr;
}

void TileMesher::reset() {
	delete impl_;
	impl_ = nullptr;
}

std::vector<std::array<int, 2>> TileMesher::chunks() const {
	std::vector<std::array<int, 2>> out;
	if (impl_) {
		for (const auto &kv : impl_->by_chunk) {
			out.push_back({ kv.first.first, kv.first.second });
		}
	}
	return out;
}

size_t TileMesher::memory() const {
	if (!impl_) {
		return 0;
	}
	size_t n = impl_->part.xz.capacity() * 4 + impl_->hf.h.capacity() * 4 + impl_->ground.classes.capacity() +
			impl_->mesher->memory();
	for (const Face &f : impl_->part.faces) {
		n += sizeof(Face) + f.idx.capacity() * 4 + f.h.capacity() * 4 + f.ring_start.capacity() * 4;
	}
	for (const auto &kv : impl_->by_chunk) {
		n += 64 + kv.second.capacity() * 4;
	}
	return n;
}

std::vector<Chunk> TileMesher::mesh(const std::vector<std::array<int, 3>> &want, int threads, Stats *stats) const {
	if (!impl_) {
		if (stats) {
			stats->aborted = true;
		}
		return {};
	}
	try {
		const Mesher &mesher = *impl_->mesher;
		std::vector<Job> jobs;
		for (const auto &w : want) {
			const auto it = impl_->by_chunk.find({ w[0], w[1] });
			if (it != impl_->by_chunk.end() && w[2] >= 0 && w[2] < impl_->params.lods) {
				jobs.push_back({ w[0], w[1], w[2], it->second });
			}
		}
		std::vector<Chunk> out(jobs.size());
		std::vector<Stats> st(jobs.size());
		std::atomic<size_t> next{ 0 };
		std::atomic<bool> aborted{ false };
		// Nothing may escape into the extension (built without exceptions): out of memory or a failed
		// thread start abort the whole mesh, and the caller falls back to the old terrain.
		auto worker = [&]() {
			try {
				for (size_t i = next++; i < jobs.size() && !aborted; i = next++) {
					const auto t0 = std::chrono::steady_clock::now();
					mesher.run(jobs[i], out[i], st[i]);
					out[i].failed = st[i].faces_failed > 0 || st[i].outlines_failed > 0;
					st[i].ms[jobs[i].lod] += std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
				}
			} catch (...) {
				aborted = true;
			}
		};
		const int n = std::clamp(threads, 1, 64);
		if (n <= 1 || jobs.size() <= 1) {
			worker();
		} else {
			std::vector<std::thread> pool;
			try {
				for (int i = 0; i < std::min<int>(n, int(jobs.size())); ++i) {
					pool.emplace_back(worker);
				}
			} catch (...) {
				aborted = true;
			}
			for (std::thread &t : pool) {
				t.join();
			}
		}
		if (aborted) {
			if (stats) {
				stats->aborted = true;
			}
			return {};
		}
		if (stats) {
			for (size_t i = 0; i < jobs.size(); ++i) {
				stats->faces += st[i].faces;
				stats->faces_failed += st[i].faces_failed;
				stats->steiner += st[i].steiner;
				stats->walls += st[i].walls;
				stats->step_mismatches += jobs[i].lod == 0 ? st[i].step_mismatches : 0;
				stats->outlines_failed += st[i].outlines_failed;
				for (int k = 0; k < 3; ++k) {
					stats->ms[k] += st[i].ms[k];
				}
				for (const Surface &s : out[i].surfaces) {
					stats->triangles[out[i].lod] += s.triangle_count();
				}
			}
		}
		return out;
	} catch (...) {
		if (stats) {
			stats->aborted = true;
		}
		return {};
	}
}

std::vector<Chunk> mesh_ground(const Part &part, const std::vector<ClassInfo> &classes, const terrain::Heightfield &hf,
		const terrain::GroundCover *ground, const terrain::LampLight *lamps, const Params &params, int threads,
		Stats *stats) {
	Stats local;
	Stats *st = stats ? stats : &local;
	TileMesher tm;
	try {
		if (!tm.init(part, classes, hf, ground, lamps, params, st)) {
			return {};
		}
	} catch (...) { // copying the inputs ran out of memory
		*st = Stats();
		st->aborted = true;
		return {};
	}
	std::vector<std::array<int, 3>> jobs;
	for (const auto &c : tm.chunks()) {
		for (int lod = 0; lod < std::clamp(params.lods, 1, 3); ++lod) {
			jobs.push_back({ c[0], c[1], lod });
		}
	}
	std::vector<Chunk> out = tm.mesh(jobs, threads, st);
	if (st->aborted) {
		const bool a = true;
		*st = Stats();
		st->aborted = a;
		return {};
	}
	return out;
}

} // namespace omnia::ground
