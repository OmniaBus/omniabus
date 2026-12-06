#include "water/water_mesher.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <tuple>
#include <unordered_map>

#include <mapbox/earcut.hpp>

namespace omnia::water {

namespace {

constexpr char MAGIC[4] = { 'O', 'B', 'W', 'T' };
constexpr uint32_t VERSION = 1;

class Reader {
public:
	Reader(const uint8_t *data, size_t size) : data_(data), size_(size) {}
	bool ok() const { return ok_; }
	size_t left() const { return size_ - pos_; }
	template <typename T> T get() {
		T v{};
		if (!ok_ || left() < sizeof(T)) {
			ok_ = false;
			return v;
		}
		std::memcpy(&v, data_ + pos_, sizeof(T)); // little-endian hosts only (all targets)
		pos_ += sizeof(T);
		return v;
	}

private:
	const uint8_t *data_;
	size_t size_;
	size_t pos_ = 0;
	bool ok_ = true;
};

template <typename T> void put(std::vector<uint8_t> &out, T v) {
	const size_t at = out.size();
	out.resize(at + sizeof(T));
	std::memcpy(out.data() + at, &v, sizeof(T));
}

// Reads n points (x, y, z) and checks their range.
bool read_points(Reader &r, uint32_t n, std::vector<float> &out) {
	if (r.left() / 12 < n) {
		return false;
	}
	out.resize(size_t(n) * 3);
	for (size_t i = 0; i < out.size(); ++i) {
		out[i] = r.get<float>();
	}
	for (size_t i = 0; i < out.size(); i += 3) {
		if (!std::isfinite(out[i]) || !std::isfinite(out[i + 1]) || !std::isfinite(out[i + 2]) ||
				std::fabs(out[i]) > MAX_EXTENT || std::fabs(out[i + 2]) > MAX_EXTENT ||
				std::fabs(out[i + 1]) > MAX_HEIGHT) {
			return false;
		}
	}
	return true;
}

std::string at(const char *what, size_t index) {
	return std::string(what) + " " + std::to_string(index) + ": ";
}

// ---- flow field ------------------------------------------------------------------------

// Segments of the centrelines (lines with FLAG_IN_AREA) in a coarse grid; direction at a point
// = the direction along the nearest segment, interpolated between its end points' directions
// (mean of the adjacent segments) so it turns smoothly at the joints.
class FlowField {
public:
	explicit FlowField(const WaterData &data) {
		for (const Line &l : data.lines) {
			if (!(l.flags & FLAG_IN_AREA) || l.points.size() < 6) {
				continue;
			}
			// Resampled to points >= RESAMPLE apart: the importer writes <= 10 m, flow directions
			// need far less, and fewer segments keep the lookups cheap.
			std::vector<float> pts(l.points.begin(), l.points.begin() + 3);
			double run = 0.0;
			for (size_t i = 3; i < l.points.size(); i += 3) {
				run += std::hypot(double(l.points[i]) - l.points[i - 3], double(l.points[i + 2]) - l.points[i - 1]);
				if (run >= RESAMPLE || i + 3 == l.points.size()) {
					pts.insert(pts.end(), l.points.begin() + std::ptrdiff_t(i), l.points.begin() + std::ptrdiff_t(i) + 3);
					run = 0.0;
				}
			}
			const size_t n = pts.size() / 3;
			std::vector<std::array<double, 2>> dirs(n, { 0.0, 0.0 }); // per point, mean of adjacent segments
			for (size_t i = 0; i + 1 < n; ++i) {
				double dx = double(pts[i * 3 + 3]) - pts[i * 3], dz = double(pts[i * 3 + 5]) - pts[i * 3 + 2];
				const double len = std::hypot(dx, dz);
				if (len < 1e-6) {
					continue;
				}
				dx /= len;
				dz /= len;
				dirs[i][0] += dx;
				dirs[i][1] += dz;
				dirs[i + 1][0] += dx;
				dirs[i + 1][1] += dz;
			}
			for (auto &d : dirs) {
				const double len = std::hypot(d[0], d[1]);
				if (len > 1e-9) {
					d[0] /= len;
					d[1] /= len;
				}
			}
			for (size_t i = 0; i + 1 < n; ++i) {
				Seg s;
				s.ax = pts[i * 3];
				s.az = pts[i * 3 + 2];
				s.bx = pts[i * 3 + 3];
				s.bz = pts[i * 3 + 5];
				s.da = dirs[i];
				s.db = dirs[i + 1];
				// Parsed points are at most MAX_LINE_SEGMENT apart, so resampled segments are shorter
				// than RESAMPLE + MAX_LINE_SEGMENT < CELL and cover at most 2 x 2 grid cells; longer
				// ones (unparsed data) are left out.
				const double seg_len = std::hypot(s.bx - s.ax, s.bz - s.az);
				if (seg_len < 1e-6 || seg_len > CELL) {
					continue;
				}
				segs_.push_back(s);
			}
		}
		for (size_t i = 0; i < segs_.size(); ++i) {
			const Seg &s = segs_[i];
			const int64_t c0 = cell_of(std::min(s.ax, s.bx)), c1 = cell_of(std::max(s.ax, s.bx));
			const int64_t r0 = cell_of(std::min(s.az, s.bz)), r1 = cell_of(std::max(s.az, s.bz));
			for (int64_t r = r0; r <= r1; ++r) {
				for (int64_t c = c0; c <= c1; ++c) {
					std::vector<size_t> &cell = grid_[key(r, c)];
					if (cell.size() < MAX_PER_CELL) { // a lookup scans at most (2 rings + 1)² cells of these
						cell.push_back(i);
					}
				}
			}
		}
	}

	bool empty() const { return segs_.empty(); }

	// Unit flow direction at (x, z), or zero beyond `reach` from every centreline.
	std::array<double, 2> at(double x, double z, double reach) const {
		double best = reach * reach;
		std::array<double, 2> dir = { 0.0, 0.0 };
		const int64_t cx = cell_of(x), cz = cell_of(z);
		const int64_t rings = int64_t(std::ceil(reach / CELL)) + 1;
		for (int64_t ring = 0; ring <= rings; ++ring) {
			// Everything in this ring is at least (ring - 1) cells away.
			if (ring > 1 && double(ring - 1) * CELL * double(ring - 1) * CELL > best) {
				break;
			}
			for (int64_t r = cz - ring; r <= cz + ring; ++r) {
				for (int64_t c = cx - ring; c <= cx + ring; ++c) {
					if (std::max(std::llabs(r - cz), std::llabs(c - cx)) != ring) {
						continue;
					}
					const auto it = grid_.find(key(r, c));
					if (it == grid_.end()) {
						continue;
					}
					for (size_t i : it->second) {
						const Seg &s = segs_[i];
						const double ex = s.bx - s.ax, ez = s.bz - s.az;
						const double t = std::clamp(((x - s.ax) * ex + (z - s.az) * ez) / (ex * ex + ez * ez), 0.0, 1.0);
						const double px = s.ax + t * ex - x, pz = s.az + t * ez - z;
						const double d2 = px * px + pz * pz;
						if (d2 < best) {
							best = d2;
							dir = { s.da[0] * (1.0 - t) + s.db[0] * t, s.da[1] * (1.0 - t) + s.db[1] * t };
						}
					}
				}
			}
		}
		const double len = std::hypot(dir[0], dir[1]);
		return len > 1e-9 ? std::array<double, 2>{ dir[0] / len, dir[1] / len } : std::array<double, 2>{ 0.0, 0.0 };
	}

private:
	static constexpr double CELL = 100.0;
	static constexpr double RESAMPLE = 25.0; // m, shortest centreline segment kept
	// Segments per grid cell: a straight centreline crosses a cell in ~4-6; hostile data piling
	// thousands into one cell must not make every vertex lookup scan them all.
	static constexpr size_t MAX_PER_CELL = 16;
	struct Seg {
		double ax, az, bx, bz;
		std::array<double, 2> da, db;
	};
	static int64_t cell_of(double v) { return int64_t(std::floor(v / CELL)); }
	static uint64_t key(int64_t r, int64_t c) { return (uint64_t(uint32_t(int32_t(r))) << 32) | uint32_t(int32_t(c)); }
	std::vector<Seg> segs_;
	std::unordered_map<uint64_t, std::vector<size_t>> grid_;
};

// ---- chunks ----------------------------------------------------------------------------

struct Builder {
	const MeshParams &params;
	std::map<std::tuple<bool, int, int>, WaterChunk> chunks;
	size_t vertices = 0;
	size_t refine_left = MAX_REFINE_VERTICES_TILE; // refinement vertices left for this tile
	bool over_budget = false;

	WaterChunk &chunk(bool strip, double x, double z) {
		const int col = int(std::floor(x / params.chunk_size)), row = int(std::floor(z / params.chunk_size));
		WaterChunk &c = chunks[{ strip, row, col }];
		if (c.positions.empty() && c.indices.empty()) {
			c.row = row;
			c.col = col;
			c.strip = strip;
			c.centre_x = (col + 0.5) * params.chunk_size;
			c.centre_z = (row + 0.5) * params.chunk_size;
		}
		return c;
	}

	int32_t vertex(WaterChunk &c, double x, double y, double z, const std::array<float, 4> &colour, float u, float v) {
		++vertices;
		if (vertices > MAX_OUTPUT_VERTICES) {
			over_budget = true;
		}
		c.positions.insert(c.positions.end(),
				{ float(x - c.centre_x), float(y), float(z - c.centre_z) });
		c.colours.insert(c.colours.end(), colour.begin(), colour.end());
		c.uvs.insert(c.uvs.end(), { u, v });
		return int32_t(c.vertex_count() - 1);
	}

	// Adds triangle (a, b, c) clockwise seen from above.
	static void triangle(WaterChunk &c, int32_t a, int32_t b, int32_t d) {
		const float *p = c.positions.data();
		const double cross = (double(p[b * 3]) - p[a * 3]) * (double(p[d * 3 + 2]) - p[a * 3 + 2]) -
				(double(p[b * 3 + 2]) - p[a * 3 + 2]) * (double(p[d * 3]) - p[a * 3]);
		if (cross > 0.0) {
			c.indices.insert(c.indices.end(), { a, b, d });
		} else if (cross < 0.0) {
			c.indices.insert(c.indices.end(), { a, d, b });
		} // degenerate: dropped
	}
};

std::array<float, 4> flow_colour(double fx, double fz, float freeze, float alpha) {
	return { float(std::clamp(fx / FLOW_SCALE + 0.5, 0.0, 1.0)), float(std::clamp(fz / FLOW_SCALE + 0.5, 0.0, 1.0)),
		freeze, alpha };
}

struct P3 {
	double x, y, z;
};

// Whether the edge a-b lies on a side of the tile's quad (within `eps` m). The importer clips
// areas there with the same vertices on both sides, so such edges must not get extra vertices:
// the neighbour would not have them (T-junctions leave pinholes). The tile's edges lean outwards
// with the ellipsoid normal, so heights are taken out first.
bool on_tile_edge(const terrain::ClipQuad &q, const P3 &a, const P3 &b, double eps) {
	auto flat = [](const P3 &p) {
		const double k = 1.0 / (1.0 + p.y / terrain::ClipQuad::EARTH_RADIUS);
		return std::array<double, 2>{ p.x * k, p.z * k };
	};
	const auto fa = flat(a), fb = flat(b);
	for (int side = 0; side < 4; ++side) {
		const double ax = q.xz[size_t(side * 2)], az = q.xz[size_t(side * 2 + 1)];
		const double bx = q.xz[size_t((side + 1) % 4 * 2)], bz = q.xz[size_t((side + 1) % 4 * 2 + 1)];
		const double ex = bx - ax, ez = bz - az, len = std::hypot(ex, ez);
		auto dist = [&](const std::array<double, 2> &p) { return std::fabs((p[0] - ax) * ez - (p[1] - az) * ex) / len; };
		if (dist(fa) <= eps && dist(fb) <= eps) {
			return true;
		}
	}
	return false;
}

// Splits triangles until no edge is longer than `max_edge` (seen from above), except edges on
// the tile's edge. Conforming: a split edge gets one shared midpoint, so no T-junctions inside.
// Stops early (keeping a valid, coarser mesh) before `v` would exceed `budget` vertices: earcut
// fans of long shorelines can need a lot of splits, which only cost flow resolution if left out.
void refine(std::vector<P3> &v, std::vector<std::array<uint32_t, 3>> &tris, double max_edge,
		const terrain::ClipQuad *quad, size_t budget) {
	auto key = [](uint32_t a, uint32_t b) { return a < b ? (uint64_t(a) << 32) | b : (uint64_t(b) << 32) | a; };
	auto len2 = [&](uint32_t a, uint32_t b) {
		const double dx = v[b].x - v[a].x, dz = v[b].z - v[a].z;
		return dx * dx + dz * dz;
	};
	std::unordered_map<uint64_t, bool> fixed; // edge -> lies on the tile edge
	auto splittable = [&](uint32_t a, uint32_t b) {
		if (quad == nullptr) {
			return true;
		}
		const uint64_t k = key(a, b);
		auto it = fixed.find(k);
		if (it == fixed.end()) {
			it = fixed.emplace(k, on_tile_edge(*quad, v[a], v[b], 0.1)).first;
		}
		return !it->second;
	};
	const double limit = max_edge * max_edge;
	for (int pass = 0; pass < 64; ++pass) {
		// Mark the longest too-long edge of every triangle.
		std::unordered_map<uint64_t, uint32_t> mid; // marked edge -> midpoint index
		std::vector<uint64_t> order; // marked edges in a deterministic order
		for (const auto &t : tris) {
			double best = limit;
			int pick = -1;
			for (int e = 0; e < 3; ++e) {
				const uint32_t a = t[size_t(e)], b = t[size_t((e + 1) % 3)];
				const double l = len2(a, b);
				if (l > best && splittable(a, b)) {
					best = l;
					pick = e;
				}
			}
			if (pick >= 0) {
				const uint64_t k = key(t[size_t(pick)], t[size_t((pick + 1) % 3)]);
				if (mid.emplace(k, 0).second) {
					order.push_back(k);
				}
			}
		}
		if (order.empty() || v.size() + order.size() > budget) {
			return;
		}
		for (uint64_t k : order) {
			const uint32_t a = uint32_t(k >> 32), b = uint32_t(k & 0xFFFFFFFFu);
			mid[k] = uint32_t(v.size());
			v.push_back({ (v[a].x + v[b].x) * 0.5, (v[a].y + v[b].y) * 0.5, (v[a].z + v[b].z) * 0.5 });
		}
		std::vector<std::array<uint32_t, 3>> next;
		next.reserve(tris.size() * 2);
		for (const auto &t : tris) {
			std::array<int64_t, 3> m; // midpoint of edge e (t[e], t[e+1]) or -1
			int marked = 0;
			for (int e = 0; e < 3; ++e) {
				const auto it = mid.find(key(t[size_t(e)], t[size_t((e + 1) % 3)]));
				m[size_t(e)] = it == mid.end() ? -1 : int64_t(it->second);
				marked += it == mid.end() ? 0 : 1;
			}
			if (marked == 0) {
				next.push_back(t);
				continue;
			}
			if (marked == 3) {
				const uint32_t a = t[0], b = t[1], c = t[2];
				const uint32_t ab = uint32_t(m[0]), bc = uint32_t(m[1]), ca = uint32_t(m[2]);
				next.push_back({ a, ab, ca });
				next.push_back({ ab, b, bc });
				next.push_back({ ca, bc, c });
				next.push_back({ ab, bc, ca });
				continue;
			}
			// Rotate so that edge 0 (a-b) is marked; with two marked, edge 1 or 2 is the other.
			int r = m[0] >= 0 ? 0 : (m[1] >= 0 ? 1 : 2);
			if (marked == 2 && m[size_t(r)] >= 0 && m[size_t((r + 2) % 3)] >= 0) {
				r = (r + 2) % 3; // marked edges r+2 and r: start at r+2 so that the next one is marked too
			}
			const uint32_t a = t[size_t(r)], b = t[size_t((r + 1) % 3)], c = t[size_t((r + 2) % 3)];
			const uint32_t ab = uint32_t(m[size_t(r)]);
			if (marked == 1) {
				next.push_back({ a, ab, c });
				next.push_back({ ab, b, c });
				continue;
			}
			const uint32_t bc = uint32_t(m[size_t((r + 1) % 3)]);
			next.push_back({ ab, b, bc });
			// Quad a, ab, bc, c: split along the shorter diagonal.
			if (len2(a, bc) <= len2(ab, c)) {
				next.push_back({ a, ab, bc });
				next.push_back({ a, bc, c });
			} else {
				next.push_back({ a, ab, c });
				next.push_back({ ab, bc, c });
			}
		}
		tris.swap(next);
	}
}

void mesh_area(const Area &area, const FlowField &flow, Builder &b, MeshStats *stats) {
	using Point = std::array<double, 2>;
	std::vector<std::vector<Point>> polygon;
	std::vector<P3> verts;
	for (const auto &ring : area.rings) {
		std::vector<Point> r;
		for (size_t i = 0; i < ring.size(); i += 3) {
			r.push_back({ ring[i], ring[i + 2] });
			verts.push_back({ ring[i], ring[i + 1], ring[i + 2] });
		}
		polygon.push_back(std::move(r));
	}
	const std::vector<uint32_t> idx = mapbox::earcut<uint32_t>(polygon);
	if (idx.empty()) {
		if (stats) {
			++stats->areas_failed;
		}
		return;
	}
	std::vector<std::array<uint32_t, 3>> tris;
	for (size_t t = 0; t + 2 < idx.size(); t += 3) {
		tris.push_back({ idx[t], idx[t + 1], idx[t + 2] });
	}
	const float speed = area_speed(area.kind) * ((area.flags & FLAG_INTERMITTENT) ? 0.3f : 1.0f);
	// Only flowing water needs the finer mesh (flow direction per vertex); standing water keeps
	// earcut's triangles (its waves are in world space).
	if (speed > 0.0f) {
		const size_t before = verts.size();
		refine(verts, tris, b.params.cell, b.params.clip ? &b.params.quad : nullptr,
				before + std::min(MAX_REFINE_VERTICES, b.refine_left));
		b.refine_left -= std::min(b.refine_left, verts.size() - before);
	}
	const float freeze = area.kind == AREA_POND ? 1.0f : 0.0f;
	std::vector<std::array<float, 4>> colours(verts.size());
	for (size_t i = 0; i < verts.size(); ++i) {
		std::array<double, 2> f = { 0.0, 0.0 };
		if (speed > 0.0f) {
			f = flow.at(verts[i].x, verts[i].z, b.params.flow_reach);
		}
		colours[i] = flow_colour(f[0] * speed, f[1] * speed, freeze, 1.0f);
	}
	// Triangles go to the chunk of their centroid; vertices are shared within a chunk.
	std::map<WaterChunk *, std::unordered_map<uint32_t, int32_t>> local;
	for (const auto &t : tris) {
		const P3 &p0 = verts[t[0]], &p1 = verts[t[1]], &p2 = verts[t[2]];
		WaterChunk &ch = b.chunk(false, (p0.x + p1.x + p2.x) / 3.0, (p0.z + p1.z + p2.z) / 3.0);
		auto &map = local[&ch];
		std::array<int32_t, 3> k;
		for (int i = 0; i < 3; ++i) {
			const uint32_t vi = t[size_t(i)];
			auto it = map.find(vi);
			if (it == map.end()) {
				const P3 &p = verts[vi];
				it = map.emplace(vi, b.vertex(ch, p.x, p.y, p.z, colours[vi], 0.0f, 0.0f)).first;
			}
			k[size_t(i)] = it->second;
		}
		Builder::triangle(ch, k[0], k[1], k[2]);
	}
}

void mesh_strip(const Line &line, Builder &b) {
	struct D {
		double x, y, z, s;
	};
	// Densified points (at most strip_step apart), with the distance along the line. Counted
	// first: three vertices per point must fit the output budget before anything is allocated.
	const size_t n = line.points.size() / 3;
	size_t rows = 1;
	for (size_t i = 1; i < n; ++i) {
		const double len = std::hypot(double(line.points[i * 3]) - line.points[i * 3 - 3],
				double(line.points[i * 3 + 2]) - line.points[i * 3 - 1]);
		rows += size_t(std::ceil(std::min(len, 1e6) / b.params.strip_step)) + 1;
	}
	if (b.vertices + rows * 6 > MAX_OUTPUT_VERTICES) { // rows are emitted twice at chunk borders
		b.over_budget = true;
		return;
	}
	std::vector<D> pts;
	pts.reserve(rows);
	double s = 0.0;
	for (size_t i = 0; i < n; ++i) {
		const double x = line.points[i * 3], y = line.points[i * 3 + 1], z = line.points[i * 3 + 2];
		if (i == 0) {
			pts.push_back({ x, y, z, 0.0 });
			continue;
		}
		const D a = pts.back();
		const double len = std::hypot(x - a.x, z - a.z);
		if (len < 1e-4) {
			continue;
		}
		const int steps = std::max(1, int(std::ceil(len / b.params.strip_step)));
		for (int k = 1; k <= steps; ++k) {
			const double t = double(k) / steps;
			pts.push_back({ a.x + (x - a.x) * t, a.y + (y - a.y) * t, a.z + (z - a.z) * t, s + len * t });
		}
		s += len;
	}
	if (pts.size() < 2) {
		return;
	}
	const float speed = line_speed(line.kind) * ((line.flags & FLAG_INTERMITTENT) ? 0.3f : 1.0f);
	const double half = line.width * 0.5;
	// Tangent per point: the adjacent segment at the ends (strips end square to it, so two
	// halves cut at a tile edge meet), else the mean of both segments.
	auto seg_dir = [&](size_t i) {
		const double dx = pts[i + 1].x - pts[i].x, dz = pts[i + 1].z - pts[i].z, len = std::hypot(dx, dz);
		return std::array<double, 2>{ dx / len, dz / len };
	};
	WaterChunk *prev_chunk = nullptr;
	int32_t prev_row = -1; // first vertex of row i in prev_chunk
	std::array<std::array<double, 3>, 3> row_pos{}; // left, centre, right of row i
	std::array<double, 2> row_dir{};
	auto make_row = [&](size_t i) {
		std::array<double, 2> t;
		if (i == 0) {
			t = seg_dir(0);
		} else if (i + 1 == pts.size()) {
			t = seg_dir(i - 1);
		} else {
			const auto a = seg_dir(i - 1), c = seg_dir(i);
			t = { a[0] + c[0], a[1] + c[1] };
			const double len = std::hypot(t[0], t[1]);
			t = len > 1e-6 ? std::array<double, 2>{ t[0] / len, t[1] / len } : c;
		}
		const double rx = -t[1], rz = t[0]; // right of the flow, seen from above
		for (int k = 0; k < 3; ++k) {
			const double off = (k - 1) * half;
			const double x = pts[i].x + rx * off, z = pts[i].z + rz * off;
			double y = pts[i].y;
			if (b.params.terrain != nullptr) {
				const double ground = b.params.ground_step > 0
						? terrain::ground_ceiling(*b.params.terrain, b.params.ground_step, b.params.ground_coarse, b.params.ground_tol, x, z)
						: terrain::mesh_height(*b.params.terrain, b.params.terrain_params, 0, x, z);
				y = std::max(y, ground + b.params.lift);
			}
			row_pos[size_t(k)] = { x, y, z };
		}
		row_dir = t;
	};
	auto emit_row = [&](WaterChunk &c, size_t i) {
		int32_t first = -1;
		for (int k = 0; k < 3; ++k) {
			const auto &p = row_pos[size_t(k)];
			const int32_t v = b.vertex(c, p[0], p[1], p[2],
					flow_colour(row_dir[0] * speed, row_dir[1] * speed, 0.0f, k == 1 ? 1.0f : 0.0f), 0.5f * k,
					float(pts[i].s));
			if (k == 0) {
				first = v;
			}
		}
		return first;
	};
	make_row(0);
	for (size_t i = 0; i + 1 < pts.size() && !b.over_budget; ++i) {
		WaterChunk &c = b.chunk(true, (pts[i].x + pts[i + 1].x) * 0.5, (pts[i].z + pts[i + 1].z) * 0.5);
		const int32_t a = (&c == prev_chunk) ? prev_row : emit_row(c, i);
		make_row(i + 1);
		const int32_t n1 = emit_row(c, i + 1);
		for (int32_t k = 0; k < 2; ++k) {
			Builder::triangle(c, a + k, a + k + 1, n1 + k);
			Builder::triangle(c, a + k + 1, n1 + k + 1, n1 + k);
		}
		prev_chunk = &c;
		prev_row = n1;
	}
}

} // namespace

float area_speed(uint8_t kind) {
	switch (kind) {
		case AREA_RIVER:
			return 1.2f;
		case AREA_CANAL:
			return 0.3f;
		default:
			return 0.0f; // lakes, ponds, sea: wind only
	}
}

float line_speed(uint8_t kind) {
	switch (kind) {
		case LINE_RIVER:
			return 1.0f;
		case LINE_STREAM:
			return 0.7f;
		case LINE_CANAL:
			return 0.3f;
		default:
			return 0.2f;
	}
}

std::string parse(const uint8_t *data, size_t size, WaterData &out) {
	out = WaterData();
	Reader r(data, size);
	char magic[4];
	for (char &m : magic) {
		m = r.get<char>();
	}
	const uint32_t version = r.get<uint32_t>(), n_areas = r.get<uint32_t>(), n_lines = r.get<uint32_t>();
	if (!r.ok() || std::memcmp(magic, MAGIC, 4) != 0) {
		return "not a water part (magic OBWT)";
	}
	if (version != VERSION) {
		return "water part version " + std::to_string(version) + ", expected 1";
	}
	// Every area needs at least 16 + 4 + 36 bytes, every line 20 + 24: bounds the counts before
	// anything is reserved.
	if (n_areas > r.left() / 56 || n_lines > r.left() / 44) {
		return "more areas/lines than the part can hold";
	}
	size_t area_vertices = 0, line_points = 0, ring_count = 0;
	out.areas.resize(n_areas);
	for (size_t i = 0; i < n_areas; ++i) {
		Area &a = out.areas[i];
		a.kind = r.get<uint8_t>();
		a.flags = r.get<uint8_t>();
		a.osm_type = r.get<uint8_t>();
		r.get<uint8_t>();
		const uint32_t rings = r.get<uint32_t>();
		a.osm_id = r.get<uint64_t>();
		if (!r.ok()) {
			return at("area", i) + "truncated";
		}
		if (a.kind >= AREA_KINDS) {
			return at("area", i) + "unknown kind " + std::to_string(a.kind);
		}
		ring_count += rings;
		if (ring_count > MAX_RINGS_TILE) {
			return "more than " + std::to_string(MAX_RINGS_TILE) + " rings";
		}
		if (rings < 1 || rings > MAX_RINGS || rings > r.left() / 40) {
			return at("area", i) + "invalid ring count " + std::to_string(rings);
		}
		a.rings.resize(rings);
		size_t own = 0;
		for (size_t k = 0; k < rings; ++k) {
			const uint32_t n = r.get<uint32_t>();
			if (!r.ok() || n < 3) {
				return at("area", i) + "ring with fewer than 3 vertices";
			}
			area_vertices += n;
			own += n;
			if (area_vertices > MAX_AREA_VERTICES) {
				return "more than " + std::to_string(MAX_AREA_VERTICES) + " area vertices";
			}
			if (own > MAX_VERTICES_PER_AREA) {
				return at("area", i) + "more than " + std::to_string(MAX_VERTICES_PER_AREA) + " vertices";
			}
			if (!read_points(r, n, a.rings[k])) {
				return at("area", i) + "truncated or out-of-range vertices";
			}
		}
	}
	out.lines.resize(n_lines);
	for (size_t i = 0; i < n_lines; ++i) {
		Line &l = out.lines[i];
		l.kind = r.get<uint8_t>();
		l.flags = r.get<uint8_t>();
		l.osm_type = r.get<uint8_t>();
		r.get<uint8_t>();
		const uint32_t n = r.get<uint32_t>();
		l.osm_id = r.get<uint64_t>();
		l.width = r.get<float>();
		if (!r.ok()) {
			return at("line", i) + "truncated";
		}
		if (l.kind >= LINE_KINDS) {
			return at("line", i) + "unknown kind " + std::to_string(l.kind);
		}
		if (!(l.width > 0.0f && l.width <= MAX_WIDTH)) {
			return at("line", i) + "width out of range";
		}
		if (n < 2) {
			return at("line", i) + "fewer than 2 points";
		}
		line_points += n;
		if (line_points > MAX_LINE_POINTS) {
			return "more than " + std::to_string(MAX_LINE_POINTS) + " line points";
		}
		if (!read_points(r, n, l.points)) {
			return at("line", i) + "truncated or out-of-range points";
		}
		for (size_t k = 3; k < l.points.size(); k += 3) {
			const double dx = double(l.points[k]) - l.points[k - 3], dz = double(l.points[k + 2]) - l.points[k - 1];
			if (dx * dx + dz * dz > MAX_LINE_SEGMENT * MAX_LINE_SEGMENT) {
				return at("line", i) + "points more than " + std::to_string(int(MAX_LINE_SEGMENT)) + " m apart";
			}
		}
	}
	if (r.left() != 0) {
		return std::to_string(r.left()) + " bytes after the last line";
	}
	return {};
}

std::vector<uint8_t> serialize(const WaterData &data) {
	std::vector<uint8_t> out;
	for (char m : MAGIC) {
		put(out, m);
	}
	put(out, VERSION);
	put(out, uint32_t(data.areas.size()));
	put(out, uint32_t(data.lines.size()));
	for (const Area &a : data.areas) {
		put(out, a.kind);
		put(out, a.flags);
		put(out, a.osm_type);
		put(out, uint8_t(0));
		put(out, uint32_t(a.rings.size()));
		put(out, a.osm_id);
		for (const auto &ring : a.rings) {
			put(out, uint32_t(ring.size() / 3));
			for (float v : ring) {
				put(out, v);
			}
		}
	}
	for (const Line &l : data.lines) {
		put(out, l.kind);
		put(out, l.flags);
		put(out, l.osm_type);
		put(out, uint8_t(0));
		put(out, uint32_t(l.points.size() / 3));
		put(out, l.osm_id);
		put(out, l.width);
		for (float v : l.points) {
			put(out, v);
		}
	}
	return out;
}

std::vector<WaterChunk> mesh_water(const WaterData &data, const MeshParams &params, MeshStats *stats) {
	if (!(params.cell > 0.0) || !(params.chunk_size >= params.cell) || !(params.strip_step > 0.0)) {
		return {};
	}
	const FlowField flow(data);
	Builder b{ params };
	for (const Area &a : data.areas) {
		if (b.over_budget) {
			break;
		}
		mesh_area(a, flow, b, stats);
	}
	for (const Line &l : data.lines) {
		if (b.over_budget) {
			break;
		}
		if (!(l.flags & FLAG_IN_AREA)) {
			mesh_strip(l, b);
		}
	}
	if (b.over_budget) { // a hostile part must not make the game allocate gigabytes
		if (stats) {
			stats->over_budget = true;
		}
		return {};
	}
	std::vector<WaterChunk> out;
	for (auto &kv : b.chunks) {
		if (!kv.second.indices.empty()) {
			out.push_back(std::move(kv.second));
		}
	}
	// Areas before strips (the map key starts with `strip`), then row, column.
	return out;
}

} // namespace omnia::water
