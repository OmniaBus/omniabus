#include "terrain/terrain_mesher.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <thread>

namespace omnia::terrain {

namespace {

// int16 arithmetic modulo 2^16 (well defined through uint16_t).
inline int16_t wrap(uint32_t v) {
	return static_cast<int16_t>(static_cast<uint16_t>(v & 0xFFFFu));
}

inline uint32_t u(int16_t v) {
	return static_cast<uint16_t>(v);
}

inline uint32_t prediction(const int16_t *q, int width, int r, int c) {
	const uint32_t w = c > 0 ? u(q[size_t(r) * width + c - 1]) : 0u;
	const uint32_t n = r > 0 ? u(q[size_t(r - 1) * width + c]) : 0u;
	const uint32_t nw = (r > 0 && c > 0) ? u(q[size_t(r - 1) * width + c - 1]) : 0u;
	return w + n - nw;
}

// Index of the sample nearest to `v` on a grid from `lo` every `spacing` with `n` samples whose
// last one is clamped onto `hi`.
size_t nearest_sample(double v, double lo, double spacing, int n, double hi) {
	const double t = std::round((v - lo) / spacing);
	size_t i = std::isfinite(t) ? static_cast<size_t>(std::clamp(t, 0.0, double(n - 1))) : 0;
	if (n >= 2 && i + 2 >= size_t(n)) { // the last two samples may be closer than `spacing`
		const double last = std::min(lo + (n - 1) * spacing, hi), before = lo + (n - 2) * spacing;
		i = std::abs(v - last) < std::abs(v - before) ? size_t(n - 1) : size_t(n - 2);
	}
	return i;
}

// A distance in whole samples, at least 1 and at most `limit`.
int samples_for(double metres, double spacing, int limit) {
	const double n = std::round(metres / spacing);
	return std::isfinite(n) ? static_cast<int>(std::clamp(n, 1.0, double(std::max(limit, 1)))) : 1;
}

// Vertex rows (or columns) of a chunk from sample i0 to i1 (inclusive) every `step` samples,
// always ending exactly on i1 (like the 0.3 importer).
std::vector<int> grid_lines(int i0, int i1, int step) {
	std::vector<int> v;
	for (int i = i0; i <= i1; i += step) {
		v.push_back(i);
	}
	if (v.back() != i1) {
		v.push_back(i1);
	}
	return v;
}

// Importer colours were stored as uint8 by truncation; keep the exact same values.
inline float quantise(double v) {
	return static_cast<float>(std::floor(std::clamp(v, 0.0, 1.0) * 255.0) / 255.0);
}

ChunkMesh mesh_chunk(const Heightfield &hf, const GroundCover *ground, const LampLight *lamps,
		const MeshParams &params, const std::vector<EdgeTable> &hole_tables, int r0, int r1, int c0, int c1,
		int chunk_samples, int lod) {
	const double s = hf.spacing;
	const int step = samples_for(params.lod_spacing[lod], s, std::max(hf.width, hf.depth));
	const std::vector<int> rows = grid_lines(r0, r1, step);
	const std::vector<int> cols = grid_lines(c0, c1, step);
	const int nr = static_cast<int>(rows.size());
	const int nc = static_cast<int>(cols.size());

	ChunkMesh m;
	m.row = r0 / chunk_samples;
	m.col = c0 / chunk_samples;
	m.lod = lod;
	m.grid_rows = nr;
	m.grid_cols = nc;
	m.centre_x = hf.min_x + (c0 + c1) * 0.5 * s;
	m.centre_z = hf.min_z + (r0 + r1) * 0.5 * s;

	// Border ring (clockwise in index space: top row, right column, bottom row, left column).
	std::vector<int> ring;
	for (int j = 0; j < nc; ++j) {
		ring.push_back(j);
	}
	for (int i = 1; i < nr; ++i) {
		ring.push_back(i * nc + nc - 1);
	}
	for (int j = nc - 2; j >= 0; --j) {
		ring.push_back((nr - 1) * nc + j);
	}
	for (int i = nr - 2; i > 0; --i) {
		ring.push_back(i * nc);
	}
	const size_t n_top = size_t(nr) * nc;
	const size_t n_all = n_top + ring.size();
	m.positions.resize(n_all * 3);
	m.normals.resize(n_all * 3);
	m.colours.resize(n_all * 4);

	for (int i = 0; i < nr; ++i) {
		const int r = rows[i];
		// Normals from central differences over one LOD step on the whole raster, so they
		// match across chunk borders.
		const int ra = std::max(r - step, 0), rb = std::min(r + step, hf.depth - 1);
		for (int j = 0; j < nc; ++j) {
			const int c = cols[j];
			const int ca = std::max(c - step, 0), cb = std::min(c + step, hf.width - 1);
			const double dhdx = (hf.at(r, cb) - hf.at(r, ca)) / ((cb - ca) * s);
			const double dhdz = (hf.at(rb, c) - hf.at(ra, c)) / ((rb - ra) * s);
			const double len = std::sqrt(dhdx * dhdx + 1.0 + dhdz * dhdz);
			const size_t k = size_t(i) * nc + j;
			double x = hf.min_x + c * s, y = hf.at(r, c), z = hf.min_z + r * s;
			if (params.clip) {
				const double gx = x, gz = z;
				params.quad.clamp(x, z, y); // y of the grid sample: close enough for the tilt
				if (x != gx || z != gz) {
					y = hf.sample(x, z);
				}
			}
			m.positions[k * 3 + 0] = static_cast<float>(x - m.centre_x);
			m.positions[k * 3 + 1] = static_cast<float>(y);
			m.positions[k * 3 + 2] = static_cast<float>(z - m.centre_z);
			m.normals[k * 3 + 0] = static_cast<float>(-dhdx / len);
			m.normals[k * 3 + 1] = static_cast<float>(1.0 / len);
			m.normals[k * 3 + 2] = static_cast<float>(-dhdz / len);
		}
	}
	// Skirt: the ring lowered by the skirt depth, with the normals of the ring above.
	for (size_t k = 0; k < ring.size(); ++k) {
		const size_t src = ring[k], dst = n_top + k;
		for (int a = 0; a < 3; ++a) {
			m.positions[dst * 3 + a] = m.positions[src * 3 + a];
			m.normals[dst * 3 + a] = m.normals[src * 3 + a];
		}
		m.positions[dst * 3 + 1] -= static_cast<float>(params.skirt_depth[lod]);
	}
	const bool lit = lamps != nullptr && !lamps->empty() && lod < params.lit_lods;
	for (size_t k = 0; k < n_all; ++k) {
		const double x = m.positions[k * 3 + 0] + m.centre_x;
		const double y = m.positions[k * 3 + 1];
		const double z = m.positions[k * 3 + 2] + m.centre_z;
		const std::array<float, 3> rgb = ground != nullptr ? ground->colour_at(x, z) : DEFAULT_GROUND;
		for (int a = 0; a < 3; ++a) {
			m.colours[k * 4 + a] = quantise(rgb[a]);
		}
		m.colours[k * 4 + 3] = lit ? quantise(lamps->at(x, y, z)) : 0.0f;
	}

	// Holes that reach into this chunk (bounding boxes against the chunk's).
	std::vector<const EdgeTable *> holes;
	if (lod < params.hole_lods) {
		const double x0 = hf.min_x + c0 * s, x1 = hf.min_x + c1 * s, z0 = hf.min_z + r0 * s, z1 = hf.min_z + r1 * s;
		for (const EdgeTable &h : hole_tables) {
			if (!h.edges.empty() && h.max_x >= x0 && h.min_x <= x1 && h.max_z >= z0 && h.min_z <= z1) {
				holes.push_back(&h);
			}
		}
	}
	// Triangles to drop, filled row by row: per grid row, the two centroid lines (triangle a-b-c
	// at 1/3 and b-d-c at 2/3 of the row, measured on the unclipped grid) against each hole's
	// edges, so the cost is O(rows x hole vertices), not O(triangles x hole vertices).
	std::vector<uint8_t> drop;
	if (!holes.empty()) {
		drop.assign(size_t(nr - 1) * size_t(nc - 1) * 2, 0);
		std::vector<double> cx[2];
		for (int t = 0; t < 2; ++t) {
			for (int j = 0; j + 1 < nc; ++j) {
				const double xa = hf.min_x + cols[j] * s, xb = hf.min_x + cols[j + 1] * s;
				cx[t].push_back(t == 0 ? (2.0 * xa + xb) / 3.0 : (xa + 2.0 * xb) / 3.0); // ascending
			}
		}
		std::vector<double> cross;
		std::vector<Sweep> sweeps;
		for (const EdgeTable *h : holes) {
			sweeps.emplace_back(*h);
		}
		for (int i = 0; i + 1 < nr; ++i) {
			const double za = hf.min_z + rows[i] * s, zb = hf.min_z + rows[i + 1] * s;
			for (int t = 0; t < 2; ++t) { // z increases: row i at 1/3, at 2/3, then row i + 1
				const double z = t == 0 ? (2.0 * za + zb) / 3.0 : (za + 2.0 * zb) / 3.0;
				for (Sweep &sw : sweeps) {
					sw.crossings(z, cross);
					for (size_t k = 0; k + 1 < cross.size(); k += 2) {
						auto lo = std::lower_bound(cx[t].begin(), cx[t].end(), cross[k]);
						auto hi = std::lower_bound(cx[t].begin(), cx[t].end(), cross[k + 1]);
						for (auto it = lo; it != hi; ++it) {
							drop[(size_t(i) * (nc - 1) + size_t(it - cx[t].begin())) * 2 + t] = 1;
						}
					}
				}
			}
		}
	}

	// Two triangles per grid cell, clockwise seen from above, then the skirt walls.
	m.indices.reserve(size_t(nr - 1) * (nc - 1) * 6 + ring.size() * 6);
	for (int i = 0; i + 1 < nr; ++i) {
		for (int j = 0; j + 1 < nc; ++j) {
			const int32_t a = i * nc + j, b = a + 1, c = a + nc, d = c + 1;
			if (holes.empty()) {
				m.indices.insert(m.indices.end(), { a, b, c, b, d, c });
				continue;
			}
			const size_t cell = (size_t(i) * (nc - 1) + j) * 2;
			if (!drop[cell]) {
				m.indices.insert(m.indices.end(), { a, b, c });
			}
			if (!drop[cell + 1]) {
				m.indices.insert(m.indices.end(), { b, d, c });
			}
		}
	}
	const int32_t nring = static_cast<int32_t>(ring.size());
	for (int32_t k = 0; k < nring; ++k) {
		const int32_t nxt = (k + 1) % nring;
		const int32_t top = ring[k], top_n = ring[nxt];
		const int32_t low = static_cast<int32_t>(n_top) + k, low_n = static_cast<int32_t>(n_top) + nxt;
		m.indices.insert(m.indices.end(), { top, low, top_n, top_n, low, low_n });
	}
	return m;
}

} // namespace

EdgeTable::EdgeTable(const std::vector<float> &xz) {
	const size_t n = xz.size() / 2;
	for (size_t i = 0, j = n ? n - 1 : 0; i < n; j = i++) {
		double xa = xz[j * 2], za = xz[j * 2 + 1], xb = xz[i * 2], zb = xz[i * 2 + 1];
		if (i == 0) {
			min_x = max_x = xb;
			min_z = max_z = zb;
		}
		min_x = std::min(min_x, xb);
		max_x = std::max(max_x, xb);
		min_z = std::min(min_z, zb);
		max_z = std::max(max_z, zb);
		if (za == zb || !std::isfinite(xa) || !std::isfinite(za) || !std::isfinite(xb) || !std::isfinite(zb)) {
			continue; // horizontal (never crossed, half-open rule below) or broken
		}
		if (za > zb) {
			std::swap(xa, xb);
			std::swap(za, zb);
		}
		edges.push_back({ za, zb, xa, (xb - xa) / (zb - za) });
	}
	std::sort(edges.begin(), edges.end(), [](const Edge &a, const Edge &b) { return a.z0 < b.z0; });
}

void Sweep::crossings(double z, std::vector<double> &out) {
	out.clear();
	while (next_ < t_.edges.size() && t_.edges[next_].z0 <= z) {
		active_.push_back(next_++);
	}
	size_t keep = 0;
	for (size_t k : active_) {
		const EdgeTable::Edge &e = t_.edges[k];
		if (e.z1 <= z) {
			continue; // ended: z0 <= z < z1 is the crossing rule
		}
		active_[keep++] = k;
		out.push_back(e.x0 + (z - e.z0) * e.dxdz);
	}
	active_.resize(keep);
	std::sort(out.begin(), out.end());
}

double Heightfield::sample(double x, double z) const {
	if (!std::isfinite(x) || !std::isfinite(z)) { // std::clamp keeps NaN: int(NaN) would index anywhere
		x = min_x;
		z = min_z;
	}
	const double fx = std::clamp((x - min_x) / spacing, 0.0, double(width - 1));
	const double fz = std::clamp((z - min_z) / spacing, 0.0, double(depth - 1));
	const int c = std::min(int(fx), width - 2), r = std::min(int(fz), depth - 2);
	const double tx = fx - c, tz = fz - r;
	const double north = at(r, c) * (1.0 - tx) + at(r, c + 1) * tx;
	const double south = at(r + 1, c) * (1.0 - tx) + at(r + 1, c + 1) * tx;
	return north * (1.0 - tz) + south * tz;
}

namespace {

// The value on the line through (a0, b0) and (a1, b1) at a (b as a function of a).
double on_line(double a, double a0, double b0, double a1, double b1) {
	return b0 + (a - a0) * (b1 - b0) / (a1 - a0);
}

} // namespace

bool ClipQuad::valid() const {
	for (double v : xz) {
		if (!std::isfinite(v) || std::fabs(v) > MAX_COORD) {
			return false;
		}
	}
	const double nw_x = xz[0], nw_z = xz[1], ne_x = xz[2], ne_z = xz[3];
	const double se_x = xz[4], se_z = xz[5], sw_x = xz[6], sw_z = xz[7];
	// Edges at least MIN_EDGE long along their axis: on_line divides by these differences.
	return ne_x - nw_x >= MIN_EDGE && se_x - sw_x >= MIN_EDGE && sw_z - nw_z >= MIN_EDGE && se_z - ne_z >= MIN_EDGE;
}

void ClipQuad::clamp(double &x, double &z, double y) const {
	// The quad at height y is the quad at height 0 scaled by 1 + y / R about the tile origin.
	const double scale = 1.0 + y / EARTH_RADIUS;
	x /= scale;
	z /= scale;
	const double nw_x = xz[0], nw_z = xz[1], ne_x = xz[2], ne_z = xz[3];
	const double se_x = xz[4], se_z = xz[5], sw_x = xz[6], sw_z = xz[7];
	// Twice: clamping one axis moves the edge of the other only by a tiny amount (the edges
	// are almost axis-aligned), the second pass catches that.
	for (int pass = 0; pass < 2; ++pass) {
		// max/min, not std::clamp: far outside a skewed quad the extended edges cross (lo > hi).
		z = std::max(on_line(x, nw_x, nw_z, ne_x, ne_z), std::min(z, on_line(x, sw_x, sw_z, se_x, se_z)));
		x = std::max(on_line(z, nw_z, nw_x, sw_z, sw_x), std::min(x, on_line(z, ne_z, ne_x, se_z, se_x)));
	}
	x *= scale;
	z *= scale;
}

std::vector<int16_t> unpredict(const int16_t *residuals, int width, int depth) {
	std::vector<int16_t> q(size_t(width) * size_t(depth));
	for (int r = 0; r < depth; ++r) {
		for (int c = 0; c < width; ++c) {
			const size_t k = size_t(r) * width + c;
			q[k] = wrap(u(residuals[k]) + prediction(q.data(), width, r, c));
		}
	}
	return q;
}

std::vector<int16_t> predict(const int16_t *q, int width, int depth) {
	std::vector<int16_t> res(size_t(width) * size_t(depth));
	for (int r = 0; r < depth; ++r) {
		for (int c = 0; c < width; ++c) {
			const size_t k = size_t(r) * width + c;
			res[k] = wrap(u(q[k]) - prediction(q, width, r, c));
		}
	}
	return res;
}

std::array<float, 3> GroundCover::colour_at(double x, double z) const {
	if (width <= 0 || depth <= 0 || palette.empty()) {
		return DEFAULT_GROUND;
	}
	const size_t c = nearest_sample(x, min_x, spacing, width, max_x);
	const size_t r = nearest_sample(z, min_z, spacing, depth, max_z);
	const uint8_t k = classes[r * size_t(width) + c];
	return k < palette.size() ? palette[k] : palette[0];
}

LampLight::LampLight(const std::vector<float> &heads, double min_x, double min_z, double max_x, double max_z) {
	if (!(std::isfinite(min_x) && std::isfinite(min_z) && std::isfinite(max_x) && std::isfinite(max_z)) ||
			max_x < min_x || max_z < min_z) {
		return;
	}
	min_x -= REACH;
	min_z -= REACH;
	max_x += REACH;
	max_z += REACH;
	for (size_t i = 0; i + 2 < heads.size(); i += 3) {
		const float x = heads[i], y = heads[i + 1], z = heads[i + 2];
		if (std::isfinite(x) && std::isfinite(y) && std::isfinite(z) && x >= min_x && x <= max_x && z >= min_z &&
				z <= max_z) {
			heads_.insert(heads_.end(), { x, y, z });
		}
	}
	const size_t n = heads_.size() / 3;
	if (n == 0) {
		return;
	}
	// Cells at least REACH wide (at() looks at the 3 x 3 cells around a point), coarser if the
	// area would need more than MAX_LAMP_CELLS.
	const double area = (max_x - min_x) * (max_z - min_z);
	cell_ = std::max(REACH, std::sqrt(area / double(MAX_LAMP_CELLS)) * 1.01);
	min_cx_ = static_cast<int64_t>(std::floor(min_x / cell_));
	min_cz_ = static_cast<int64_t>(std::floor(min_z / cell_));
	cols_ = static_cast<int64_t>(std::floor(max_x / cell_)) - min_cx_ + 1;
	rows_ = static_cast<int64_t>(std::floor(max_z / cell_)) - min_cz_ + 1;
	std::vector<size_t> cell_of(n);
	cell_start_.assign(size_t(cols_ * rows_) + 1, 0);
	for (size_t i = 0; i < n; ++i) {
		const int64_t cx = std::clamp<int64_t>(static_cast<int64_t>(std::floor(heads_[i * 3] / cell_)) - min_cx_, 0, cols_ - 1);
		const int64_t cz = std::clamp<int64_t>(static_cast<int64_t>(std::floor(heads_[i * 3 + 2] / cell_)) - min_cz_, 0, rows_ - 1);
		cell_of[i] = size_t(cz * cols_ + cx);
		++cell_start_[cell_of[i] + 1];
	}
	for (size_t k = 1; k < cell_start_.size(); ++k) {
		cell_start_[k] += cell_start_[k - 1];
	}
	order_.resize(n);
	std::vector<size_t> fill(cell_start_.begin(), cell_start_.end() - 1);
	for (size_t i = 0; i < n; ++i) {
		order_[fill[cell_of[i]]++] = i;
	}
}

float LampLight::at(double x, double y, double z) const {
	if (heads_.empty() || !std::isfinite(x) || !std::isfinite(z)) {
		return 0.0f;
	}
	const int64_t cx = static_cast<int64_t>(std::floor(x / cell_)) - min_cx_;
	const int64_t cz = static_cast<int64_t>(std::floor(z / cell_)) - min_cz_;
	if (cx < -1 || cz < -1 || cx > cols_ || cz > rows_) {
		return 0.0f; // farther than one cell (>= REACH) from every lamp
	}
	double e = 0.0;
	for (int64_t gz = std::max<int64_t>(cz - 1, 0); gz <= std::min<int64_t>(cz + 1, rows_ - 1); ++gz) {
		for (int64_t gx = std::max<int64_t>(cx - 1, 0); gx <= std::min<int64_t>(cx + 1, cols_ - 1); ++gx) {
			const size_t cell = size_t(gz * cols_ + gx);
			for (size_t k = cell_start_[cell]; k < cell_start_[cell + 1]; ++k) {
				const float *p = &heads_[size_t(order_[k]) * 3];
				const double dx = p[0] - x, dh = p[1] - y, dz = p[2] - z;
				const double horizontal = dx * dx + dz * dz;
				if (horizontal > REACH * REACH || dh <= 0.5) {
					continue;
				}
				const double ratio = dh / std::sqrt(horizontal + dh * dh);
				e += ratio * ratio * ratio;
			}
		}
	}
	return static_cast<float>(std::clamp(e / MAX_LEVEL, 0.0, 1.0));
}

size_t estimate_vertices(const Heightfield &hf, const MeshParams &params) {
	if (hf.width < 2 || hf.depth < 2 || !(hf.spacing > 0.0) || !std::isfinite(hf.spacing)) {
		return 0;
	}
	const int limit = std::max(hf.width, hf.depth);
	const int chunk = samples_for(params.chunk_size, hf.spacing, limit);
	size_t total = 0;
	for (double spacing : params.lod_spacing) {
		const int step = samples_for(spacing, hf.spacing, limit);
		// Vertex lines per axis summed over the chunks (an upper bound: + 2 for the end line).
		auto lines = [&](int n, size_t &chunks) {
			size_t sum = 0;
			chunks = 0;
			for (int i0 = 0; i0 < n - 1; i0 += chunk, ++chunks) {
				sum += size_t(std::min(chunk, n - 1 - i0) / step + 2);
			}
			return sum;
		};
		size_t cx = 0, cz = 0;
		const size_t lx = lines(hf.width, cx), lz = lines(hf.depth, cz);
		total += lx * lz + 2 * (lx * cz + lz * cx); // top grids + skirt rings
	}
	return total;
}

double grid_envelope(const Heightfield &hf, int step, double x, double z) {
	if (hf.width < 2 || hf.depth < 2 || hf.h.size() != size_t(hf.width) * size_t(hf.depth) || step < 1 ||
			!(hf.spacing > 0.0) || !std::isfinite(x) || !std::isfinite(z)) {
		return 0.0;
	}
	auto cell = [&](double f, int n, int &lo, int &hi) {
		f = std::clamp(f, 0.0, double(n - 1));
		lo = std::min(int(f) / step * step, (n - 2) / step * step);
		hi = std::min(lo + step, n - 1);
		return std::clamp((f - lo) / (hi - lo), 0.0, 1.0);
	};
	int ra, rb, ca, cb;
	const double tz = cell((z - hf.min_z) / hf.spacing, hf.depth, ra, rb);
	const double tx = cell((x - hf.min_x) / hf.spacing, hf.width, ca, cb);
	const double a = hf.at(ra, ca), b = hf.at(ra, cb), c = hf.at(rb, ca), d = hf.at(rb, cb);
	const double bc = tx + tz <= 1.0 ? a + tx * (b - a) + tz * (c - a) : d + (1.0 - tx) * (c - d) + (1.0 - tz) * (b - d);
	const double ad = tx >= tz ? a + tx * (b - a) + tz * (d - b) : a + tz * (c - a) + tx * (d - c);
	return std::max(bc, ad);
}

double ground_ceiling(const Heightfield &hf, int step, int coarse, double tol, double x, double z) {
	return std::max({ grid_envelope(hf, 1, x, z), grid_envelope(hf, step, x, z), grid_envelope(hf, std::max(coarse, 1), x, z) }) + tol;
}

double mesh_height(const Heightfield &hf, const MeshParams &params, int lod, double x, double z) {
	if (hf.width < 2 || hf.depth < 2 || hf.h.size() != size_t(hf.width) * size_t(hf.depth) || lod < 0 ||
			lod >= static_cast<int>(params.lod_spacing.size()) || !(hf.spacing > 0.0) || !std::isfinite(hf.spacing)) {
		return 0.0;
	}
	if (!std::isfinite(x) || !std::isfinite(z)) {
		x = hf.min_x;
		z = hf.min_z;
	}
	const int limit = std::max(hf.width, hf.depth);
	const int chunk = samples_for(params.chunk_size, hf.spacing, limit);
	const int step = samples_for(params.lod_spacing[size_t(lod)], hf.spacing, limit);
	// The grid lines of the chunk around a fractional sample position f (one axis): chunks start
	// every `chunk` samples, their lines every `step` from there and always on the chunk's end.
	auto cell = [&](double f, int n, int &lo, int &hi) {
		f = std::clamp(f, 0.0, double(n - 1));
		const int i0 = std::min(int(f) / chunk * chunk, (n - 2) / chunk * chunk);
		const int i1 = std::min(i0 + chunk, n - 1);
		lo = std::min(i0 + int((f - i0) / step) * step, i1 - 1);
		lo = std::max(lo - (lo - i0) % step, i0);
		hi = std::min(lo + step, i1);
		return std::clamp((f - lo) / (hi - lo), 0.0, 1.0);
	};
	int ra, rb, ca, cb;
	const double tz = cell((z - hf.min_z) / hf.spacing, hf.depth, ra, rb);
	const double tx = cell((x - hf.min_x) / hf.spacing, hf.width, ca, cb);
	// Cell a b / c d split along b-c, as mesh_chunk does.
	const double a = hf.at(ra, ca), b = hf.at(ra, cb), c = hf.at(rb, ca), d = hf.at(rb, cb);
	if (tx + tz <= 1.0) {
		return a + tx * (b - a) + tz * (c - a);
	}
	return d + (1.0 - tx) * (c - d) + (1.0 - tz) * (b - d);
}

std::vector<ChunkMesh> mesh_terrain(const Heightfield &hf, const GroundCover *ground, const LampLight *lamps,
		const MeshParams &params, int threads) {
	struct Job {
		int r0, r1, c0, c1, lod;
	};
	std::vector<Job> jobs;
	if (hf.width < 2 || hf.depth < 2 || hf.h.size() != size_t(hf.width) * size_t(hf.depth) ||
			!(hf.spacing > 0.0) || !std::isfinite(hf.spacing)) {
		return {};
	}
	const int chunk = samples_for(params.chunk_size, hf.spacing, std::max(hf.width, hf.depth));
	for (int r0 = 0; r0 < hf.depth - 1; r0 += chunk) {
		for (int c0 = 0; c0 < hf.width - 1; c0 += chunk) {
			const int r1 = std::min(r0 + chunk, hf.depth - 1), c1 = std::min(c0 + chunk, hf.width - 1);
			for (int lod = 0; lod < static_cast<int>(params.lod_spacing.size()); ++lod) {
				jobs.push_back({ r0, r1, c0, c1, lod });
			}
		}
	}
	std::vector<EdgeTable> hole_tables;
	for (const std::vector<float> &h : params.holes) {
		if (h.size() >= 6) {
			hole_tables.emplace_back(h);
		}
	}
	std::vector<ChunkMesh> out(jobs.size());
	std::atomic<size_t> next{ 0 };
	auto work = [&]() {
		for (size_t k = next++; k < jobs.size(); k = next++) {
			const Job &j = jobs[k];
			out[k] = mesh_chunk(hf, ground, lamps, params, hole_tables, j.r0, j.r1, j.c0, j.c1, chunk, j.lod);
		}
	};
	const int n = std::clamp(threads, 1, 64);
	std::vector<std::thread> pool;
	for (int t = 1; t < n; ++t) {
		pool.emplace_back(work);
	}
	work();
	for (std::thread &t : pool) {
		t.join();
	}
	return out;
}

} // namespace omnia::terrain
