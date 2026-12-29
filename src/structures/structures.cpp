#include "structures/structures.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <map>
#include <tuple>

namespace omnia::structures {

namespace {

// ---------------------------------------------------------------------------------------------
// Parsing

class Reader {
public:
	Reader(const uint8_t *data, size_t size) :
			data_(data), size_(size) {}

	bool ok() const { return ok_; }
	size_t left() const { return size_ - pos_; }

	template <typename T>
	T get() {
		T v{};
		if (!ok_ || size_ - pos_ < sizeof(T)) {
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

bool finite_coord(float x, float y, float z) {
	return std::isfinite(x) && std::isfinite(y) && std::isfinite(z) && std::fabs(x) <= MAX_COORD &&
			std::fabs(z) <= MAX_COORD && std::fabs(y) <= MAX_HEIGHT;
}

bool in_range(float v, double lo, double hi) {
	return std::isfinite(v) && v >= lo && v <= hi;
}

} // namespace

bool parse(const uint8_t *data, size_t size, Structures &out, std::string &error) {
	out = Structures();
	Reader r(data, size);
	char magic[4];
	for (char &c : magic) {
		c = static_cast<char>(r.get<uint8_t>());
	}
	const uint32_t version = r.get<uint32_t>();
	const uint32_t deck_count = r.get<uint32_t>();
	const uint32_t tunnel_count = r.get<uint32_t>();
	const uint32_t hole_count = r.get<uint32_t>();
	if (!r.ok() || std::memcmp(magic, "OBST", 4) != 0) {
		error = "not a structures part (magic OBST)";
		return false;
	}
	if (version != 1) {
		error = "structures version " + std::to_string(version) + ", expected 1";
		return false;
	}
	if (deck_count > MAX_ITEMS || tunnel_count > MAX_ITEMS || hole_count > MAX_HOLES) {
		error = "more than 65535 decks or tunnels, or more than 1024 holes";
		return false;
	}
	// Every record needs at least its header: refuse counts the data cannot hold before
	// reserving anything.
	if (uint64_t(deck_count) * 32 + uint64_t(tunnel_count) * 28 + uint64_t(hole_count) * 4 > r.left()) {
		error = "counts exceed the data";
		return false;
	}
	size_t deck_points = 0, supports = 0, tunnel_points = 0, hole_points = 0;
	out.decks.resize(deck_count);
	for (uint32_t i = 0; i < deck_count; ++i) {
		Deck &d = out.decks[i];
		d.structure = r.get<uint8_t>();
		d.material = r.get<uint8_t>();
		d.carries = r.get<uint8_t>();
		d.flags = r.get<uint8_t>();
		d.parapet[0] = r.get<uint8_t>();
		d.parapet[1] = r.get<uint8_t>();
		d.osm_type = r.get<uint8_t>();
		const uint8_t reserved = r.get<uint8_t>();
		const uint32_t n = r.get<uint32_t>();
		d.osm_id = r.get<uint64_t>();
		d.parapet_height[0] = r.get<float>();
		d.parapet_height[1] = r.get<float>();
		d.super_height = r.get<float>();
		const std::string what = "deck " + std::to_string(i);
		if (!r.ok()) {
			error = what + ": truncated";
			return false;
		}
		if (reserved != 0 || d.osm_type > 2 || d.carries > MIXED || d.structure > TIED_ARCH || d.material > WOOD ||
				d.parapet[0] > WOOD_RAILING || d.parapet[1] > WOOD_RAILING || d.flags > (START_OPEN | END_OPEN | NO_DECK_TOP)) {
			error = what + ": reserved byte, osm_type, carries, structure, material, parapet or flags out of range";
			return false;
		}
		if (!in_range(d.parapet_height[0], 0.0, 10.0) || !in_range(d.parapet_height[1], 0.0, 10.0) ||
				!in_range(d.super_height, 0.0, 200.0)) {
			error = what + ": parapet or super height out of range";
			return false;
		}
		if (n < 2 || n > MAX_ITEM_POINTS || n > MAX_POINTS - deck_points || uint64_t(n) * 24 > r.left()) {
			error = what + ": point count " + std::to_string(n) + " invalid";
			return false;
		}
		deck_points += n;
		d.points.resize(n);
		for (DeckPoint &p : d.points) {
			p.x = r.get<float>();
			p.y = r.get<float>();
			p.z = r.get<float>();
			p.w_left = r.get<float>();
			p.w_right = r.get<float>();
			p.depth = r.get<float>();
			if (!finite_coord(p.x, p.y, p.z) || !in_range(p.w_left, 1e-3, 100.0) ||
					!in_range(p.w_right, 1e-3, 100.0) || !in_range(p.depth, 0.2, 30.0)) {
				error = what + ": point out of range";
				return false;
			}
		}
		const uint32_t ns = r.get<uint32_t>();
		if (!r.ok() || ns > MAX_DECK_SUPPORTS || ns > MAX_POINTS - supports || uint64_t(ns) * 32 > r.left()) {
			error = what + ": support count invalid";
			return false;
		}
		supports += ns;
		d.supports.resize(ns);
		for (Support &s : d.supports) {
			s.kind = r.get<uint8_t>();
			s.material = r.get<uint8_t>();
			const uint16_t res = r.get<uint16_t>();
			s.x = r.get<float>();
			s.y_top = r.get<float>();
			s.z = r.get<float>();
			s.y_bottom = r.get<float>();
			s.heading = r.get<float>();
			s.length = r.get<float>();
			s.width = r.get<float>();
			if (res != 0 || s.kind > PYLON || s.material > WOOD || !finite_coord(s.x, s.y_top, s.z) ||
					!finite_coord(s.x, s.y_bottom, s.z) || s.y_bottom > s.y_top || !std::isfinite(s.heading) ||
					!in_range(s.length, 0.1, 200.0) || !in_range(s.width, 0.1, 100.0)) {
				error = what + ": support out of range";
				return false;
			}
		}
	}
	out.tunnels.resize(tunnel_count);
	for (uint32_t i = 0; i < tunnel_count; ++i) {
		Tunnel &t = out.tunnels[i];
		t.shape = r.get<uint8_t>();
		t.carries = r.get<uint8_t>();
		t.flags = r.get<uint8_t>();
		t.osm_type = r.get<uint8_t>();
		const uint32_t n = r.get<uint32_t>();
		t.osm_id = r.get<uint64_t>();
		t.width = r.get<float>();
		t.height = r.get<float>();
		const uint32_t reserved = r.get<uint32_t>();
		const std::string what = "tunnel " + std::to_string(i);
		if (!r.ok()) {
			error = what + ": truncated";
			return false;
		}
		const bool water = t.carries == WATER;
		if (reserved != 0 || t.osm_type > 2 || t.carries > WATER || t.shape > PIPE || t.flags > 15 ||
				(t.shape == PIPE && !water) ||
				!in_range(t.width, water ? 0.3 : 3.0, 60.0) || !in_range(t.height, water ? 0.3 : 2.5, 15.0)) {
			error = what + ": header out of range";
			return false;
		}
		if (n < 2 || n > MAX_ITEM_POINTS || n > MAX_POINTS - tunnel_points || uint64_t(n) * 12 > r.left()) {
			error = what + ": point count " + std::to_string(n) + " invalid";
			return false;
		}
		tunnel_points += n;
		t.points.resize(n);
		for (auto &p : t.points) {
			p = { r.get<float>(), r.get<float>(), r.get<float>() };
			if (!finite_coord(p[0], p[1], p[2])) {
				error = what + ": point out of range";
				return false;
			}
		}
	}
	out.holes.resize(hole_count);
	for (uint32_t i = 0; i < hole_count; ++i) {
		const uint32_t n = r.get<uint32_t>();
		if (!r.ok() || n < 3 || n > MAX_HOLE_VERTICES || n > MAX_TOTAL_HOLE_VERTICES - hole_points ||
				uint64_t(n) * 8 > r.left()) {
			error = "hole " + std::to_string(i) + ": vertex count invalid";
			return false;
		}
		hole_points += n;
		Hole &h = out.holes[i];
		h.xz.resize(size_t(n) * 2);
		for (float &v : h.xz) {
			v = r.get<float>();
			if (!std::isfinite(v) || std::fabs(v) > MAX_COORD) {
				error = "hole " + std::to_string(i) + ": vertex out of range";
				return false;
			}
		}
	}
	if (!r.ok()) {
		error = "truncated";
		return false;
	}
	if (r.left() != 0) {
		error = std::to_string(r.left()) + " trailing bytes";
		return false;
	}
	return true;
}

namespace {

class Writer {
public:
	std::vector<uint8_t> bytes;
	template <typename T>
	void put(T v) {
		const size_t at = bytes.size();
		bytes.resize(at + sizeof(T));
		std::memcpy(bytes.data() + at, &v, sizeof(T));
	}
};

} // namespace

std::vector<uint8_t> serialize(const Structures &s) {
	Writer w;
	for (char c : { 'O', 'B', 'S', 'T' }) {
		w.put<uint8_t>(static_cast<uint8_t>(c));
	}
	w.put<uint32_t>(1);
	w.put<uint32_t>(static_cast<uint32_t>(s.decks.size()));
	w.put<uint32_t>(static_cast<uint32_t>(s.tunnels.size()));
	w.put<uint32_t>(static_cast<uint32_t>(s.holes.size()));
	for (const Deck &d : s.decks) {
		for (uint8_t b : { d.structure, d.material, d.carries, d.flags, d.parapet[0], d.parapet[1], d.osm_type, uint8_t(0) }) {
			w.put<uint8_t>(b);
		}
		w.put<uint32_t>(static_cast<uint32_t>(d.points.size()));
		w.put<uint64_t>(d.osm_id);
		w.put<float>(d.parapet_height[0]);
		w.put<float>(d.parapet_height[1]);
		w.put<float>(d.super_height);
		for (const DeckPoint &p : d.points) {
			for (float f : { p.x, p.y, p.z, p.w_left, p.w_right, p.depth }) {
				w.put<float>(f);
			}
		}
		w.put<uint32_t>(static_cast<uint32_t>(d.supports.size()));
		for (const Support &p : d.supports) {
			w.put<uint8_t>(p.kind);
			w.put<uint8_t>(p.material);
			w.put<uint16_t>(0);
			for (float f : { p.x, p.y_top, p.z, p.y_bottom, p.heading, p.length, p.width }) {
				w.put<float>(f);
			}
		}
	}
	for (const Tunnel &t : s.tunnels) {
		for (uint8_t b : { t.shape, t.carries, t.flags, t.osm_type }) {
			w.put<uint8_t>(b);
		}
		w.put<uint32_t>(static_cast<uint32_t>(t.points.size()));
		w.put<uint64_t>(t.osm_id);
		w.put<float>(t.width);
		w.put<float>(t.height);
		w.put<uint32_t>(0);
		for (const auto &p : t.points) {
			for (float f : p) {
				w.put<float>(f);
			}
		}
	}
	for (const Hole &h : s.holes) {
		w.put<uint32_t>(static_cast<uint32_t>(h.xz.size() / 2));
		for (float f : h.xz) {
			w.put<float>(f);
		}
	}
	return w.bytes;
}

float default_parapet_height(uint8_t parapet) {
	switch (parapet) {
		case RAILING:
		case WOOD_RAILING:
			return 1.1f;
		case CONCRETE_WALL:
			return 0.9f;
		case STONE_WALL:
			return 1.0f;
		case NOISE_WALL:
			return 3.0f;
		default:
			return 0.0f;
	}
}

// ---------------------------------------------------------------------------------------------
// Geometry helpers

namespace {

struct V {
	double x = 0, y = 0, z = 0;
};
V operator+(V a, V b) { return { a.x + b.x, a.y + b.y, a.z + b.z }; }
V operator-(V a, V b) { return { a.x - b.x, a.y - b.y, a.z - b.z }; }
V operator*(V a, double s) { return { a.x * s, a.y * s, a.z * s }; }
double dot(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
V cross(V a, V b) { return { a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x }; }
double length(V a) { return std::sqrt(dot(a, a)); }
V normalized(V a) {
	const double l = length(a);
	return l > 1e-12 ? a * (1.0 / l) : V{ 0, 0, 0 };
}
const V UP{ 0, 1, 0 };

// Cheap deterministic hash of an OSM id -> 0..1 (tint variation per structure).
float hash01(uint64_t id) {
	id ^= id >> 33;
	id *= 0xff51afd7ed558ccdULL;
	id ^= id >> 33;
	id *= 0xc4ceb9fe1a85ec53ULL;
	id ^= id >> 33;
	return static_cast<float>((id >> 40) & 0xFFFFFF) / float(0xFFFFFF);
}

class Emitter {
public:
	explicit Emitter(const BuildParams &p) :
			params_(p) {}

	float tint = 1.0f;
	float light = 0.0f; // vertex alpha: tunnel lamp light

	void set_chunk(double x, double z) {
		cx_ = static_cast<int>(std::floor(x / params_.chunk_size));
		cz_ = static_cast<int>(std::floor(z / params_.chunk_size));
	}

	// Whether the triangle budget is used up (everything after that is dropped).
	bool full() const { return triangles >= MAX_TRIANGLES; }

	// A planar quad p0..p3 (in order around it) facing `hint` (flipped if needed).
	void quad(V p0, V p1, V p2, V p3, V hint, int mat, bool detail, bool collide) {
		if (full()) {
			return;
		}
		V n = cross(p2 - p0, p1 - p0);
		if (length(n) < 1e-9) {
			n = cross(p3 - p0, p2 - p0);
			if (length(n) < 1e-9) {
				return; // degenerate
			}
		}
		if (dot(n, hint) < 0.0) {
			std::swap(p1, p3);
			n = n * -1.0;
		}
		n = normalized(n);
		MeshPart &m = part(mat, detail);
		const int32_t base = static_cast<int32_t>(m.vertex_count());
		for (const V &p : { p0, p1, p2, p3 }) {
			add_vertex(m, p, n);
		}
		m.indices.insert(m.indices.end(), { base, base + 1, base + 2, base, base + 2, base + 3 });
		triangles += 2;
		if (collide) {
			add_faces({ p0, p1, p2, p0, p2, p3 });
		}
	}

	void tri(V p0, V p1, V p2, V hint, int mat, bool detail, bool collide) {
		if (full()) {
			return;
		}
		V n = cross(p2 - p0, p1 - p0);
		if (length(n) < 1e-9) {
			return;
		}
		if (dot(n, hint) < 0.0) {
			std::swap(p1, p2);
			n = n * -1.0;
		}
		n = normalized(n);
		MeshPart &m = part(mat, detail);
		const int32_t base = static_cast<int32_t>(m.vertex_count());
		for (const V &p : { p0, p1, p2 }) {
			add_vertex(m, p, n);
		}
		m.indices.insert(m.indices.end(), { base, base + 1, base + 2 });
		triangles += 1;
		if (collide) {
			add_faces({ p0, p1, p2 });
		}
	}

	// A box beam from a to b with cross-section `w` x `h` (h along the beam's "up").
	void beam(V a, V b, double w, double h, int mat, bool detail, bool caps = false) {
		const V u = normalized(b - a);
		if (length(u) == 0.0) {
			return;
		}
		V side = cross(u, std::fabs(u.y) > 0.95 ? V{ 1, 0, 0 } : UP);
		side = normalized(side);
		const V up = normalized(cross(side, u));
		const V s = side * (w * 0.5), v = up * (h * 0.5);
		const V c[4] = { s + v, s * -1.0 + v, s * -1.0 - v, s - v };
		for (int k = 0; k < 4; ++k) {
			const V p = c[k], q = c[(k + 1) % 4];
			quad(a + p, b + p, b + q, a + q, (p + q), mat, detail, false);
		}
		if (caps) {
			quad(a + c[0], a + c[1], a + c[2], a + c[3], u * -1.0, mat, detail, false);
			quad(b + c[0], b + c[1], b + c[2], b + c[3], u, mat, detail, false);
		}
	}

	// A vertical prism over the closed outline `xz` (absolute) from y0 up to y1, with a top cap.
	void prism(const std::vector<std::array<double, 2>> &xz, double y0, double y1, int mat, bool detail, bool collide) {
		V c{ 0, 0, 0 };
		for (const auto &p : xz) {
			c = c + V{ p[0], 0, p[1] };
		}
		c = c * (1.0 / double(xz.size()));
		const size_t n = xz.size();
		for (size_t k = 0; k < n; ++k) {
			const auto &p = xz[k], &q = xz[(k + 1) % n];
			const V mid{ (p[0] + q[0]) * 0.5 - c.x, 0, (p[1] + q[1]) * 0.5 - c.z };
			quad({ p[0], y0, p[1] }, { q[0], y0, q[1] }, { q[0], y1, q[1] }, { p[0], y1, p[1] }, mid, mat, detail,
					collide);
		}
		for (size_t k = 0; k < n; ++k) {
			const auto &p = xz[k], &q = xz[(k + 1) % n];
			tri({ c.x, y1, c.z }, { p[0], y1, p[1] }, { q[0], y1, q[1] }, UP, mat, detail, collide);
		}
	}

	void add_faces(std::initializer_list<V> ps) {
		if (collision_faces >= MAX_COLLISION_FACES) {
			return;
		}
		collision_faces += ps.size() / 3;
		CollisionPart &c = collision_[{ cz_, cx_ }];
		c.chunk_x = cx_;
		c.chunk_z = cz_;
		for (const V &p : ps) {
			c.faces.insert(c.faces.end(), { float(p.x), float(p.y), float(p.z) });
		}
	}

	size_t triangles = 0;
	size_t collision_faces = 0;

	void finish(Built &out) {
		for (auto &kv : parts_) {
			out.meshes.push_back(std::move(kv.second));
		}
		for (auto &kv : collision_) {
			out.collision.push_back(std::move(kv.second));
		}
		out.triangles = triangles;
		out.truncated = out.truncated || full() || collision_faces >= MAX_COLLISION_FACES;
	}

private:
	MeshPart &part(int mat, bool detail) {
		MeshPart &m = parts_[{ cz_, cx_, mat, detail }];
		if (m.positions.empty()) {
			m.material = mat;
			m.detail = detail;
			m.chunk_x = cx_;
			m.chunk_z = cz_;
			m.centre_x = (cx_ + 0.5) * params_.chunk_size;
			m.centre_z = (cz_ + 0.5) * params_.chunk_size;
		}
		return m;
	}

	void add_vertex(MeshPart &m, V p, V n) {
		m.positions.insert(m.positions.end(),
				{ float(p.x - m.centre_x), float(p.y), float(p.z - m.centre_z) });
		m.normals.insert(m.normals.end(), { float(n.x), float(n.y), float(n.z) });
		m.colours.insert(m.colours.end(), { tint, tint, tint, light });
	}

	const BuildParams &params_;
	int cx_ = 0, cz_ = 0;
	std::map<std::tuple<int, int, int, bool>, MeshPart> parts_;
	std::map<std::pair<int, int>, CollisionPart> collision_;
};

int material_of(uint8_t m) {
	switch (m) {
		case STEEL:
			return M_STEEL;
		case STONE:
			return M_STONE;
		case BRICK:
			return M_BRICK;
		case WOOD:
			return M_WOOD;
		default:
			return M_CONCRETE;
	}
}

// Horizontal unit tangents of a polyline (mean of the adjacent segments) and arc lengths.
template <typename P>
void frames(const std::vector<P> &pts, std::vector<V> &tangent, std::vector<double> &arc,
		V (*pos)(const P &)) {
	const size_t n = pts.size();
	tangent.assign(n, V{ 1, 0, 0 });
	arc.assign(n, 0.0);
	std::vector<V> seg(n > 1 ? n - 1 : 0);
	for (size_t i = 0; i + 1 < n; ++i) {
		V d = pos(pts[i + 1]) - pos(pts[i]);
		arc[i + 1] = arc[i] + length(d);
		d.y = 0;
		seg[i] = normalized(d);
	}
	for (size_t i = 0; i < n; ++i) {
		V t{ 0, 0, 0 };
		if (i > 0) {
			t = t + seg[i - 1];
		}
		if (i + 1 < n) {
			t = t + seg[i];
		}
		t = normalized(t);
		if (length(t) == 0.0) { // vertical or doubled point: keep the neighbour's direction
			t = i > 0 ? tangent[i - 1] : V{ 1, 0, 0 };
		}
		tangent[i] = t;
	}
}

V deck_pos(const DeckPoint &p) { return { p.x, p.y, p.z }; }
V tunnel_pos(const std::array<float, 3> &p) { return { p[0], p[1], p[2] }; }

// Left of a horizontal tangent (x east, z south): (t.z, 0, -t.x).
V left_of(V t) { return { t.z, 0, -t.x }; }

// Extrudes a cross-section edge (lateral s, vertical v per point; s > 0 = left) along a
// polyline: one quad per segment facing `hs` * left + `hv` * up.
struct Section {
	std::vector<V> origin, left;
};

void extrude(Emitter &e, const Section &sec, const std::vector<std::array<double, 4>> &edge, double hs, double hv,
		int mat, bool detail, bool collide) {
	// edge[i] = s0, v0, s1, v1 at point i
	for (size_t i = 0; i + 1 < sec.origin.size(); ++i) {
		auto at = [&](size_t k, double s, double v) { return sec.origin[k] + sec.left[k] * s + UP * v; };
		const auto &a = edge[i], &b = edge[i + 1];
		const V hint = (sec.left[i] + sec.left[i + 1]) * (0.5 * hs) + UP * hv;
		e.quad(at(i, a[0], a[1]), at(i, a[2], a[3]), at(i + 1, b[2], b[3]), at(i + 1, b[0], b[1]), hint, mat, detail,
				collide);
	}
}

// Cover quads for the segment from `a` to `b` (cover underside heights at the ends; left
// vectors and widths per end), cut into pieces of at most 4 m so the conservative per-piece
// height (the lower end) stays within a few dm of a sloped cover.
void add_cover(Built &out, V a, V b, V la, V lb, double wla, double wra, double wlb, double wrb, bool tunnel,
		float light, float height, const std::vector<std::array<double, 2>> &buried = {}) {
	const double len = std::hypot(b.x - a.x, b.z - a.z);
	const int pieces = static_cast<int>(std::clamp(std::ceil(len / 4.0), 1.0, 4096.0));
	for (int k = 0; k < pieces && out.cover.size() < MAX_COVER_QUADS; ++k) {
		const double t0 = double(k) / pieces, t1 = double(k + 1) / pieces;
		auto at = [&](double t, double side) {
			const V o = a * (1.0 - t) + b * t;
			const V l = normalized(la * (1.0 - t) + lb * t);
			const double w = side > 0 ? wla * (1.0 - t) + wlb * t : wra * (1.0 - t) + wrb * t;
			return o + l * (side * w);
		};
		const V p0 = at(t0, 1), p1 = at(t1, 1), p2 = at(t1, -1), p3 = at(t0, -1);
		CoverQuad q;
		q.xz = { float(p0.x), float(p0.z), float(p1.x), float(p1.z), float(p2.x), float(p2.z), float(p3.x), float(p3.z) };
		q.y = float(std::min(a.y * (1.0 - t0) + b.y * t0, a.y * (1.0 - t1) + b.y * t1));
		q.tunnel = tunnel;
		q.light = light;
		q.height = height;
		for (const auto &b : buried) {
			q.buried = q.buried || (b[0] < t1 && b[1] > t0);
		}
		out.cover.push_back(q);
	}
	if (out.cover.size() >= MAX_COVER_QUADS) {
		out.truncated = true;
	}
}

// ---------------------------------------------------------------------------------------------
// Decks

void build_deck(Emitter &e, const Deck &d, const BuildParams &bp, Built &out) {
	const size_t n = d.points.size();
	std::vector<V> tan;
	std::vector<double> arc;
	frames<DeckPoint>(d.points, tan, arc, deck_pos);
	const double off = d.carries == RAIL ? 0.0 : bp.road_top_offset;
	Section sec;
	for (size_t i = 0; i < n; ++i) {
		sec.origin.push_back(deck_pos(d.points[i]) - UP * off);
		sec.left.push_back(left_of(tan[i]));
	}
	e.set_chunk(d.points[0].x, d.points[0].z);
	e.tint = 0.92f + 0.16f * hash01(d.osm_id);
	e.light = 0.0f;
	const int mat = material_of(d.material);
	// Solid (spandrel) section for arches and masonry/timber; otherwise a slab on a narrower
	// girder (cantilevers of up to 2.5 m each side).
	const bool solid = d.structure == ARCH || d.material == STONE || d.material == BRICK || d.material == WOOD;
	std::vector<double> wl(n), wr(n), slab(n), depth(n), gl(n), gr(n);
	for (size_t i = 0; i < n; ++i) {
		const DeckPoint &p = d.points[i];
		wl[i] = p.w_left;
		wr[i] = p.w_right;
		depth[i] = std::max(double(p.depth) - off, 0.1);
		slab[i] = solid ? depth[i] : std::min(depth[i], 0.45);
		gl[i] = solid ? wl[i] : wl[i] - std::min(0.3 * wl[i], 2.5);
		gr[i] = solid ? wr[i] : wr[i] - std::min(0.3 * wr[i], 2.5);
	}
	auto edges = [&](auto f) {
		std::vector<std::array<double, 4>> v(n);
		for (size_t i = 0; i < n; ++i) {
			v[i] = f(i);
		}
		return v;
	};
	if (!(d.flags & NO_DECK_TOP)) {
		extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ wl[i], 0, -wr[i], 0 }; }), 0, 1, mat, false, true);
	}
	// Outer edge faces (slab), slab undersides to the girder, girder sides, soffit.
	extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ wl[i], 0, wl[i], -slab[i] }; }), 1, 0, mat, false, true);
	extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ -wr[i], 0, -wr[i], -slab[i] }; }), -1, 0, mat, false, true);
	if (!solid) {
		extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ wl[i], -slab[i], gl[i], -slab[i] }; }), 0, -1, mat, false, false);
		extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ -wr[i], -slab[i], -gr[i], -slab[i] }; }), 0, -1, mat, false, false);
		extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ gl[i], -slab[i], gl[i], -depth[i] }; }), 1, 0, mat, false, true);
		extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ -gr[i], -slab[i], -gr[i], -depth[i] }; }), -1, 0, mat, false, true);
	}
	extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ gl[i], -depth[i], -gr[i], -depth[i] }; }), 0, -1, mat, false, true);
	// End faces where the deck really ends (not cut at a tile edge).
	for (int end = 0; end < 2; ++end) {
		if (d.flags & (end == 0 ? START_OPEN : END_OPEN)) {
			continue;
		}
		const size_t i = end == 0 ? 0 : n - 1;
		const V o = sec.origin[i], l = sec.left[i], out_dir = tan[i] * (end == 0 ? -1.0 : 1.0);
		auto at = [&](double s, double v) { return o + l * s + UP * v; };
		e.quad(at(wl[i], 0), at(-wr[i], 0), at(-wr[i], -slab[i]), at(wl[i], -slab[i]), out_dir, mat, false, true);
		if (!solid) {
			e.quad(at(gl[i], -slab[i]), at(-gr[i], -slab[i]), at(-gr[i], -depth[i]), at(gl[i], -depth[i]), out_dir, mat,
					false, true);
		}
	}

	// Parapets.
	for (int side = 0; side < 2; ++side) {
		const uint8_t type = d.parapet[side];
		if (type == NO_PARAPET) {
			continue;
		}
		const double sg = side == 0 ? 1.0 : -1.0;
		const double h = d.parapet_height[side] > 0.0f ? d.parapet_height[side] : default_parapet_height(type);
		auto w = [&](size_t i) { return side == 0 ? wl[i] : wr[i]; };
		auto wall = [&](double thick, double v0, double v1, int m, bool detail, bool collide) {
			// inner face, top, outer face (s along +sg towards the outside)
			extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ sg * (w(i) - thick), v0, sg * (w(i) - thick), v1 }; }), -sg, 0, m, detail, collide);
			extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ sg * (w(i) - thick), v1, sg * w(i), v1 }; }), 0, 1, m, detail, collide);
			extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ sg * w(i), v1, sg * w(i), v0 }; }), sg, 0, m, detail, collide);
			for (int end = 0; end < 2; ++end) {
				if (d.flags & (end == 0 ? START_OPEN : END_OPEN)) {
					continue;
				}
				const size_t i = end == 0 ? 0 : n - 1;
				const V o = sec.origin[i], l = sec.left[i];
				auto at = [&](double s, double v) { return o + l * s + UP * v; };
				e.quad(at(sg * (w(i) - thick), v0), at(sg * w(i), v0), at(sg * w(i), v1), at(sg * (w(i) - thick), v1),
						tan[i] * (end == 0 ? -1.0 : 1.0), m, detail, collide);
			}
		};
		switch (type) {
			case CONCRETE_WALL:
				wall(0.35, 0.0, h, M_CONCRETE, false, true);
				break;
			case STONE_WALL:
				wall(0.45, 0.0, h, d.material == BRICK ? M_BRICK : M_STONE, false, true);
				break;
			case NOISE_WALL:
				wall(0.4, 0.0, std::min(1.0, h), M_CONCRETE, false, true);
				if (h > 1.0) {
					wall(0.3, 1.0, h, M_STEEL, false, true);
				}
				break;
			default: { // railings: an edge beam, posts and two rails
				const bool wood = type == WOOD_RAILING;
				const int m = wood ? M_WOOD : M_STEEL;
				wall(0.45, 0.0, 0.25, M_CONCRETE, false, false);
				const double post = wood ? 0.12 : 0.07;
				const double inset = 0.2;
				auto at_arc = [&](double s_arc, double s, double v) {
					size_t k = std::upper_bound(arc.begin(), arc.end(), s_arc) - arc.begin();
					k = std::clamp<size_t>(k, 1, n - 1);
					const double t = arc[k] > arc[k - 1] ? (s_arc - arc[k - 1]) / (arc[k] - arc[k - 1]) : 0.0;
					const V o = sec.origin[k - 1] * (1.0 - t) + sec.origin[k] * t;
					const V l = normalized(sec.left[k - 1] * (1.0 - t) + sec.left[k] * t);
					const double wv = w(k - 1) * (1.0 - t) + w(k) * t;
					return o + l * (sg * (wv - s)) + UP * v;
				};
				const double total = arc.back();
				const int64_t posts = std::clamp<int64_t>(int64_t(std::floor(total / bp.post_spacing)), 1, int64_t(MAX_TRIANGLES));
				for (int64_t k = 0; k <= posts && !e.full(); ++k) {
					const double s_arc = total * k / posts;
					e.beam(at_arc(s_arc, inset, 0.25), at_arc(s_arc, inset, h), post, post, m, true, true);
				}
				for (double rail_v : { h - 0.04, 0.25 + (h - 0.25) * 0.5 }) {
					const double size = rail_v > h - 0.1 ? (wood ? 0.12 : 0.08) : 0.05;
					extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ sg * (w(i) - inset - size * 0.5), rail_v + size * 0.5, sg * (w(i) - inset + size * 0.5), rail_v + size * 0.5 }; }), 0, 1, m, true, false);
					extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ sg * (w(i) - inset - size * 0.5), rail_v - size * 0.5, sg * (w(i) - inset - size * 0.5), rail_v + size * 0.5 }; }), -sg, 0, m, true, false);
					extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ sg * (w(i) - inset + size * 0.5), rail_v - size * 0.5, sg * (w(i) - inset + size * 0.5), rail_v + size * 0.5 }; }), sg, 0, m, true, false);
					extrude(e, sec, edges([&](size_t i) { return std::array<double, 4>{ sg * (w(i) - inset - size * 0.5), rail_v - size * 0.5, sg * (w(i) - inset + size * 0.5), rail_v - size * 0.5 }; }), 0, -1, m, true, false);
				}
				// Collision: one thin wall where the railing stands.
				for (size_t i = 0; i + 1 < n; ++i) {
					auto at = [&](size_t k, double v) { return sec.origin[k] + sec.left[k] * (sg * (w(k) - inset)) + UP * v; };
					e.add_faces({ at(i, 0), at(i + 1, 0), at(i + 1, h), at(i, 0), at(i + 1, h), at(i, h) });
				}
				break;
			}
		}
	}

	// Through truss above the deck along both edges.
	if (d.structure == TRUSS && d.super_height > 0.5f) {
		const double H = d.super_height;
		const double panel = std::clamp(H, 3.0, 12.0);
		const double total = arc.back();
		const int panels = static_cast<int>(std::clamp(std::round(total / panel), 1.0, 1e5));
		auto node = [&](double s_arc, int side, double v) {
			size_t k = std::upper_bound(arc.begin(), arc.end(), s_arc) - arc.begin();
			k = std::clamp<size_t>(k, 1, n - 1);
			const double t = arc[k] > arc[k - 1] ? (s_arc - arc[k - 1]) / (arc[k] - arc[k - 1]) : 0.0;
			const V o = sec.origin[k - 1] * (1.0 - t) + sec.origin[k] * t;
			const V l = normalized(sec.left[k - 1] * (1.0 - t) + sec.left[k] * t);
			const double wv = side == 0 ? wl[k - 1] * (1.0 - t) + wl[k] * t : wr[k - 1] * (1.0 - t) + wr[k] * t;
			return o + l * ((side == 0 ? 1.0 : -1.0) * (wv - 0.4)) + UP * v;
		};
		for (int side = 0; side < 2; ++side) {
			for (int k = 0; k < panels; ++k) {
				const double a = total * k / panels, b = total * (k + 1) / panels;
				e.beam(node(a, side, 0.3), node(b, side, 0.3), 0.5, 0.6, M_STEEL, false);
				e.beam(node(a, side, H), node(b, side, H), 0.5, 0.5, M_STEEL, false);
				e.beam(node(a, side, 0.3), node(a, side, H), 0.35, 0.35, M_STEEL, false);
				e.beam(k % 2 == 0 ? node(a, side, 0.3) : node(a, side, H), k % 2 == 0 ? node(b, side, H) : node(b, side, 0.3),
						0.3, 0.3, M_STEEL, false);
			}
			e.beam(node(total, side, 0.3), node(total, side, H), 0.35, 0.35, M_STEEL, false);
		}
		for (int k = 0; k <= panels; ++k) {
			const double a = total * k / panels;
			e.beam(node(a, 0, H), node(a, 1, H), 0.3, 0.4, M_STEEL, false);
		}
	}

	// Cables of cable-stayed bridges (fans from each pylon top to both deck edges) and arches of
	// tied-arch bridges (over each span between two supports of this piece).
	auto edge_node = [&](double s_arc, int side, double inset, double v) {
		s_arc = std::clamp(s_arc, 0.0, arc.back());
		size_t k = std::upper_bound(arc.begin(), arc.end(), s_arc) - arc.begin();
		k = std::clamp<size_t>(k, 1, n - 1);
		const double t = arc[k] > arc[k - 1] ? (s_arc - arc[k - 1]) / (arc[k] - arc[k - 1]) : 0.0;
		const V o = sec.origin[k - 1] * (1.0 - t) + sec.origin[k] * t;
		const V l = normalized(sec.left[k - 1] * (1.0 - t) + sec.left[k] * t);
		const double wv = side == 0 ? wl[k - 1] * (1.0 - t) + wl[k] * t : wr[k - 1] * (1.0 - t) + wr[k] * t;
		return o + l * ((side == 0 ? 1.0 : -1.0) * (wv - inset)) + UP * v;
	};
	// Arc position of the centreline point nearest to (x, z).
	auto project = [&](double x, double z) {
		double best = 0.0, best_d = std::numeric_limits<double>::infinity();
		for (size_t i = 0; i + 1 < n; ++i) {
			const V a = sec.origin[i], b = sec.origin[i + 1];
			const double dx = b.x - a.x, dz = b.z - a.z, len2 = dx * dx + dz * dz;
			const double t = len2 > 0.0 ? std::clamp(((x - a.x) * dx + (z - a.z) * dz) / len2, 0.0, 1.0) : 0.0;
			const double ex = a.x + dx * t - x, ez = a.z + dz * t - z, dd = ex * ex + ez * ez;
			if (dd < best_d) {
				best_d = dd;
				best = arc[i] + (arc[i + 1] - arc[i]) * t;
			}
		}
		return best;
	};
	if (d.structure == CABLE_STAYED) {
		// At most 64 supports are projected onto the centreline (O(points) each).
		for (size_t sk = 0; sk < std::min<size_t>(d.supports.size(), 64); ++sk) {
			const Support &p = d.supports[sk];
			if (p.kind != PYLON) {
				continue;
			}
			const double h = std::max(double(d.super_height), 25.0);
			const double at = project(p.x, p.z);
			const V top{ p.x, p.y_top + h - 2.0, p.z };
			for (int side = 0; side < 2; ++side) {
				for (int dir : { -1, 1 }) {
					for (double off = 10.0; off <= 2.2 * h && !e.full(); off += 8.0) {
						const double s_arc = at + dir * off;
						if (s_arc < 0.0 || s_arc > arc.back()) {
							break;
						}
						e.beam(top, edge_node(s_arc, side, 0.6, 0.1), 0.12, 0.12, M_STEEL, false);
					}
				}
			}
		}
	}
	if (d.structure == TIED_ARCH && d.super_height > 2.0f) {
		std::vector<double> stops;
		for (size_t k = 0; k < std::min<size_t>(d.supports.size(), 64); ++k) {
			const Support &p = d.supports[k];
			stops.push_back(project(p.x, p.z));
		}
		std::sort(stops.begin(), stops.end());
		const double H = d.super_height;
		for (size_t k = 0; k + 1 < stops.size(); ++k) {
			const double a = stops[k], b = stops[k + 1], span = b - a;
			if (span < 20.0) {
				continue;
			}
			for (int side = 0; side < 2; ++side) {
				const int segs = 16;
				auto rib = [&](int j) {
					const double t = double(j) / segs;
					return edge_node(a + span * t, side, 0.5, 0.3 + H * 4.0 * t * (1.0 - t));
				};
				for (int j = 0; j < segs; ++j) {
					e.beam(rib(j), rib(j + 1), 0.7, 0.9, M_STEEL, false);
				}
				for (double s_h = a + 6.0; s_h < b - 3.0 && !e.full(); s_h += 6.0) {
					const double t = (s_h - a) / span;
					e.beam(edge_node(s_h, side, 0.5, 0.3), edge_node(s_h, side, 0.5, 0.3 + H * 4.0 * t * (1.0 - t)), 0.08,
							0.08, M_STEEL, true);
				}
			}
		}
	}

	// Supports.
	for (const Support &s : d.supports) {
		e.set_chunk(s.x, s.z);
		const int m = material_of(s.material);
		const double ca = std::cos(s.heading), sa = std::sin(s.heading);
		// Long axis direction in x/z: heading about +y from +x towards -z.
		const V along{ ca, 0, -sa }, across{ sa, 0, ca };
		std::vector<std::array<double, 2>> outline;
		auto add = [&](double a, double b) {
			const V p = V{ s.x, 0, s.z } + along * a + across * b;
			outline.push_back({ p.x, p.z });
		};
		double top = s.y_top;
		const double hl = s.length * 0.5, hw = s.width * 0.5;
		switch (s.kind) {
			case COLUMN:
				for (int k = 0; k < 12; ++k) {
					const double ang = 2.0 * M_PI * k / 12.0;
					add(std::cos(ang) * hl, std::sin(ang) * hw);
				}
				break;
			case WALL_PIER: // rounded ends
				for (int k = 0; k <= 4; ++k) {
					const double ang = -M_PI / 2 + M_PI * k / 4.0;
					add(hl - hw + std::cos(ang) * hw, std::sin(ang) * hw);
				}
				for (int k = 0; k <= 4; ++k) {
					const double ang = M_PI / 2 + M_PI * k / 4.0;
					add(-hl + hw + std::cos(ang) * hw, std::sin(ang) * hw);
				}
				break;
			case PYLON:
				top = s.y_top + std::max(double(d.super_height), 25.0);
				[[fallthrough]];
			default:
				add(hl, hw);
				add(-hl, hw);
				add(-hl, -hw);
				add(hl, -hw);
				break;
		}
		if (s.kind == PYLON && s.length > 3.0 * s.width) {
			// A wide pylon (across the deck) is an H: two legs at its ends, a crossbeam near the top.
			const double leg = std::max(double(s.width), 1.0);
			for (double side : { -1.0, 1.0 }) {
				std::vector<std::array<double, 2>> foot;
				const double c = side * (hl - leg * 0.5);
				for (const auto &q : { std::array<double, 2>{ c + leg * 0.5, hw }, std::array<double, 2>{ c - leg * 0.5, hw },
							 std::array<double, 2>{ c - leg * 0.5, -hw }, std::array<double, 2>{ c + leg * 0.5, -hw } }) {
					const V p = V{ s.x, 0, s.z } + along * q[0] + across * q[1];
					foot.push_back({ p.x, p.z });
				}
				e.prism(foot, s.y_bottom, top, m, false, true);
			}
			const V a = V{ s.x, top - 4.0, s.z } + along * (hl - leg);
			const V b = V{ s.x, top - 4.0, s.z } - along * (hl - leg);
			e.beam(a, b, s.width, 3.0, m, false, true);
			// and a cross girder carrying the deck, just below its underside
			const double drop = top - 4.0 - (s.y_top - 1.0);
			e.beam(a - UP * drop, b - UP * drop, s.width, 2.0, m, false, true);
			continue;
		}
		e.prism(outline, s.y_bottom, top, m, false, true);
	}
	e.set_chunk(d.points[0].x, d.points[0].z);

	// Covered area below the slab.
	for (size_t i = 0; i + 1 < n; ++i) {
		add_cover(out, sec.origin[i] - UP * slab[i], sec.origin[i + 1] - UP * slab[i + 1], sec.left[i], sec.left[i + 1],
				wl[i], wr[i], wl[i + 1], wr[i + 1], false, 0.0f, 0.0f);
	}
}

// ---------------------------------------------------------------------------------------------
// Tunnels

// Inner cross-section of a tube: (s, v) from the floor on the left, over the top, to the floor
// on the right (pipes: a full circle).
std::vector<std::array<double, 2>> tube_profile(const Tunnel &t, double grow) {
	std::vector<std::array<double, 2>> p;
	const double hw = t.width * 0.5 + grow;
	if (t.shape == PIPE) {
		const double r = t.width * 0.5 + grow;
		for (int k = 0; k <= 16; ++k) { // from the bottom, via the left (+s), over the top, back down
			const double ang = -M_PI / 2 + 2.0 * M_PI * k / 16.0;
			p.push_back({ std::cos(ang) * r, t.width * 0.5 + std::sin(ang) * r });
		}
		return p;
	}
	if (t.shape == ARCHED) {
		const double rv = std::min(hw, (t.height + grow) * 0.6);
		const double spring = t.height + grow - rv; // where the vault starts
		p.push_back({ hw, -grow });
		for (int k = 0; k <= 10; ++k) {
			const double ang = M_PI * k / 10.0;
			p.push_back({ std::cos(ang) * hw, spring + std::sin(ang) * rv });
		}
		p.push_back({ -hw, -grow });
		return p;
	}
	return { { hw, -grow }, { hw, t.height + grow }, { -hw, t.height + grow }, { -hw, -grow } };
}

// Where the full-detail ground hides a tube from outside: above it by COVER_MARGIN, and drawn there
// at all (it is not inside a terrain hole). Look-ups are budgeted per tile: once they are used up,
// everything counts as bare and is drawn (hostile input must not cost endless work).
class GroundCoverTest {
public:
	GroundCoverTest(const omnia::terrain::Heightfield *ground, const std::vector<Hole> &holes) :
			ground_(ground), holes_(holes) {
		if (ground == nullptr) {
			return;
		}
		step_ = std::max(ground->spacing, 1.0);
		max_x_ = ground->min_x + (ground->width - 1) * ground->spacing;
		max_z_ = ground->min_z + (ground->depth - 1) * ground->spacing;
		for (const Hole &h : holes) {
			std::array<double, 4> b{ 1e18, 1e18, -1e18, -1e18 };
			for (size_t i = 0; i + 1 < h.xz.size(); i += 2) {
				b = { std::min(b[0], double(h.xz[i])), std::min(b[1], double(h.xz[i + 1])),
					std::max(b[2], double(h.xz[i])), std::max(b[3], double(h.xz[i + 1])) };
			}
			boxes_.push_back(b);
		}
	}

	// Side length (m) of the cells a face is tested in: one ground sample.
	double step() const { return step_; }

	bool available() const { return ground_ != nullptr && work_ < MAX_WORK; }

	// Whether the ground hides the planar cell a, b, c, d (in order around it).
	bool hides(V a, V b, V c, V d) {
		if (!available()) {
			return false;
		}
		// Corners, edge middles and the centre: at most half a ground sample apart.
		for (int i = 0; i <= 2; ++i) {
			for (int k = 0; k <= 2; ++k) {
				const V p = (a * (1.0 - i * 0.5) + b * (i * 0.5)) * (1.0 - k * 0.5) + (d * (1.0 - i * 0.5) + c * (i * 0.5)) * (k * 0.5);
				if (!hides(p)) {
					return false;
				}
			}
		}
		return true;
	}

private:
	static constexpr double COVER_MARGIN = 0.1; // m
	static constexpr size_t MAX_WORK = 20000000; // ground samples + hole vertices looked at

	bool hides(V p) {
		++work_;
		if (!(p.x >= ground_->min_x && p.x <= max_x_ && p.z >= ground_->min_z && p.z <= max_z_)) {
			return false; // the heightfield says nothing about this place
		}
		if (!(ground_->sample(p.x, p.z) >= p.y + COVER_MARGIN)) {
			return false;
		}
		for (size_t i = 0; i < holes_.size(); ++i) {
			++work_;
			const auto &b = boxes_[i];
			if (p.x < b[0] || p.z < b[1] || p.x > b[2] || p.z > b[3]) {
				continue;
			}
			work_ += holes_[i].xz.size() / 2;
			if (inside(holes_[i].xz, p.x, p.z)) {
				return false;
			}
		}
		return true;
	}

	const omnia::terrain::Heightfield *ground_;
	const std::vector<Hole> &holes_;
	std::vector<std::array<double, 4>> boxes_; // min x, min z, max x, max z per hole
	double step_ = 1.0, max_x_ = 0.0, max_z_ = 0.0;
	size_t work_ = 0;
};

// The outer roof and walls of a tube, left out where the ground hides them: the coarser ground
// meshes cut below a buried roof edge, so it would stick out of the meadow. Tested in cells of one
// ground sample. A wall (or vault side) goes only where everything above it on its side is hidden
// too: below a bare roof edge it stays down to its foot, or one could look into the tube there.
// Returns the stretches (fractions of each segment) where anything is left out.
std::vector<std::vector<std::array<double, 2>>> tube_skin(Emitter &e, const Section &sec, const std::vector<std::array<double, 2>> &profile, double centre_v,
		GroundCoverTest &cover) {
	// The profile (left foot, over the top, right foot) with its flat parts cut into cells.
	struct Strip {
		std::array<double, 2> a, b; // s, v
		double hs, hv; // outward
	};
	std::vector<Strip> strips;
	std::vector<size_t> edge_of;
	for (size_t k = 0; k + 1 < profile.size(); ++k) {
		const auto a = profile[k], b = profile[k + 1];
		const double ms = (a[0] + b[0]) * 0.5, mv = (a[1] + b[1]) * 0.5 - centre_v;
		const double len = std::max(std::sqrt(ms * ms + mv * mv), 1e-6);
		const int cells = std::max(1, int(std::ceil(std::fabs(a[0] - b[0]) / cover.step() - 1e-9)));
		for (int c = 0; c < cells; ++c) {
			const double f = double(c) / cells, g = double(c + 1) / cells;
			strips.push_back({ { a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f },
					{ a[0] + (b[0] - a[0]) * g, a[1] + (b[1] - a[1]) * g }, ms / len, mv / len });
			edge_of.push_back(k);
		}
	}
	const size_t m = strips.size();
	std::vector<std::vector<std::array<double, 2>>> buried(sec.origin.size());
	for (size_t i = 0; i + 1 < sec.origin.size() && !e.full(); ++i) {
		// Point (s, v) of the cross-section at fraction f of this segment.
		auto at = [&](double f, const std::array<double, 2> &p) {
			return (sec.origin[i] + sec.left[i] * p[0]) * (1.0 - f) + (sec.origin[i + 1] + sec.left[i + 1] * p[0]) * f + UP * p[1];
		};
		auto emit = [&](double f, double g, const std::array<double, 2> &a, const std::array<double, 2> &b, const Strip &s) {
			const V hint = (sec.left[i] + sec.left[i + 1]) * (0.5 * s.hs) + UP * s.hv;
			e.quad(at(f, a), at(f, b), at(g, b), at(g, a), hint, M_CONCRETE, false, false);
		};
		const double length_i = length(sec.origin[i + 1] - sec.origin[i]);
		const int rows = std::max(1, int(std::ceil(length_i / cover.step() - 1e-9)));
		// Rows with the same drawn strips make one block: neighbouring faces share their corners.
		struct Block {
			int from, to;
			std::vector<bool> drawn;
		};
		std::vector<Block> blocks;
		bool hidden_any = false;
		for (int r = 0; r < rows; ++r) {
			if (!cover.available()) {
				blocks.push_back({ r, rows, std::vector<bool>(m, true) });
				break;
			}
			const double f = double(r) / rows, g = double(r + 1) / rows;
			std::vector<bool> drawn(m);
			for (size_t k = 0; k < m; ++k) {
				drawn[k] = !cover.hides(at(f, strips[k].a), at(f, strips[k].b), at(g, strips[k].b), at(g, strips[k].a));
			}
			// Down both sides from the top: what lies lower than a drawn strip is drawn.
			auto mid = [&](size_t k) { return strips[k].a[1] + strips[k].b[1]; };
			for (size_t k = m / 2 + 1; k < m; ++k) {
				drawn[k] = drawn[k] || (drawn[k - 1] && mid(k) < mid(k - 1) - 1e-6);
			}
			for (size_t k = (m - 1) / 2; k-- > 0;) {
				drawn[k] = drawn[k] || (drawn[k + 1] && mid(k) < mid(k + 1) - 1e-6);
			}
			hidden_any = hidden_any || std::find(drawn.begin(), drawn.end(), false) != drawn.end();
			if (!blocks.empty() && blocks.back().drawn == drawn) {
				blocks.back().to = r + 1;
			} else {
				blocks.push_back({ r, r + 1, std::move(drawn) });
			}
		}
		if (!hidden_any) { // bare all along: one face per edge of the profile
			for (size_t k = 0; k < m; ++k) {
				if (k == 0 || edge_of[k] != edge_of[k - 1]) {
					emit(0.0, 1.0, profile[edge_of[k]], profile[edge_of[k] + 1], strips[k]);
				}
			}
			continue;
		}
		for (const Block &b : blocks) {
			if (std::find(b.drawn.begin(), b.drawn.end(), false) != b.drawn.end()) {
				buried[i].push_back({ double(b.from) / rows, double(b.to) / rows });
			}
			for (size_t k = 0; k < m; ++k) {
				if (b.drawn[k]) {
					emit(double(b.from) / rows, double(b.to) / rows, strips[k].a, strips[k].b, strips[k]);
				}
			}
		}
	}
	return buried;
}

void build_tunnel(Emitter &e, const Tunnel &t, const BuildParams &bp, const omnia::terrain::Heightfield *ground,
		GroundCoverTest &cover, Built &out) {
	const size_t n = t.points.size();
	std::vector<V> tan;
	std::vector<double> arc;
	frames<std::array<float, 3>>(t.points, tan, arc, tunnel_pos);
	const bool water = t.carries == WATER;
	const double off = (t.carries == RAIL || water) ? 0.0 : bp.road_top_offset;
	Section sec;
	for (size_t i = 0; i < n; ++i) {
		sec.origin.push_back(tunnel_pos(t.points[i]) - UP * off);
		sec.left.push_back(left_of(tan[i]));
	}
	e.set_chunk(t.points[0][0], t.points[0][2]);
	e.tint = 0.92f + 0.16f * hash01(t.osm_id);
	const bool lit = !water && !(t.flags & UNLIT);
	const float light = lit ? 0.7f : 0.0f;
	const double shell = water ? 0.15 : 0.5;
	const auto inner = tube_profile(t, 0.0);
	const auto outer = tube_profile(t, shell);
	const double centre_v = t.shape == PIPE ? t.width * 0.5 : t.height * 0.5;
	e.light = light;
	for (size_t k = 0; k + 1 < inner.size(); ++k) { // the lining, facing the tube axis
		const auto a = inner[k], b = inner[k + 1];
		const double ms = (a[0] + b[0]) * 0.5, mv = (a[1] + b[1]) * 0.5 - centre_v;
		const double len = std::max(std::sqrt(ms * ms + mv * mv), 1e-6);
		extrude(e, sec, std::vector<std::array<double, 4>>(n, { a[0], a[1], b[0], b[1] }), -ms / len, -mv / len,
				water ? M_CONCRETE : M_LINING, false, !water);
	}
	if (t.shape != PIPE) { // floor between the walls (below the road/track)
		std::vector<std::array<double, 4>> floor(n, { t.width * 0.5, 0.0, -t.width * 0.5, 0.0 });
		extrude(e, sec, floor, 0, 1, M_CONCRETE, false, true);
	}
	e.light = 0.0f;
	std::vector<std::vector<std::array<double, 2>>> buried;
	if (!water) { // culverts are buried
		buried = tube_skin(e, sec, outer, centre_v, cover);
	}

	// Portals (headwalls for culverts) where the tube really ends.
	for (int end = 0; end < 2; ++end) {
		if (t.flags & (end == 0 ? START_OPEN : END_OPEN)) {
			continue;
		}
		const size_t i = end == 0 ? 0 : n - 1;
		const V o_dir = tan[i] * (end == 0 ? -1.0 : 1.0);
		const double thick = water ? 0.4 : 0.6;
		const V back = sec.origin[i], front = back + o_dir * thick, l = sec.left[i];
		const double hw = t.width * 0.5;
		const double S = hw + (water ? 0.6 : shell + 3.0);
		double top = (t.shape == PIPE ? t.width : t.height) + (water ? 0.4 : shell + 2.0);
		if (ground != nullptr && !water) {
			// Up to the terrain along the facade and just behind it (at most 30 m).
			double highest = -1e9;
			for (double s = -S; s <= S + 1e-9; s += 1.0) {
				for (double in : { 0.0, 1.5 }) {
					const V p = back + l * s - o_dir * in;
					highest = std::max(highest, ground->sample(p.x, p.z));
				}
			}
			top = std::max(top, std::min(highest + 0.3 - back.y, 30.0)); // never below the default top
		}
		const double bottom = water ? -0.4 : -1.0;
		auto P = [&](V base, double s, double v) { return base + l * s + UP * v; };
		e.light = light;
		// Reveal: the inner profile from the tube end to the facade front.
		for (size_t k = 0; k + 1 < inner.size(); ++k) {
			const auto a = inner[k], b = inner[k + 1];
			const double ms = (a[0] + b[0]) * 0.5, mv = (a[1] + b[1]) * 0.5 - centre_v;
			e.quad(P(back, a[0], a[1]), P(back, b[0], b[1]), P(front, b[0], b[1]), P(front, a[0], a[1]),
					l * -ms + UP * -mv, water ? M_CONCRETE : M_LINING, false, !water);
		}
		e.light = 0.0f;
		for (V base : { front, back }) {
			const V facing = base.x == front.x && base.z == front.z ? o_dir : o_dir * -1.0;
			const bool collide = base.x == front.x && base.z == front.z;
			// Blocks left and right of the opening, then above/below each profile edge.
			e.quad(P(base, S, bottom), P(base, hw, bottom), P(base, hw, top), P(base, S, top), facing, M_CONCRETE, false, collide);
			e.quad(P(base, -hw, bottom), P(base, -S, bottom), P(base, -S, top), P(base, -hw, top), facing, M_CONCRETE, false, collide);
			for (size_t k = 0; k + 1 < inner.size(); ++k) {
				const auto a = inner[k], b = inner[k + 1];
				if (std::fabs(a[0] - b[0]) < 1e-9) {
					continue; // vertical wall edge: nothing between it and the blocks
				}
				// Box/arch: every edge but the floor goes up to the top; a pipe's lower half
				// goes down to the bottom of the headwall.
				const double edge_v = (a[1] + b[1]) * 0.5;
				if (t.shape != PIPE && std::max(a[1], b[1]) <= 1e-9) {
					continue; // floor: under the road
				}
				const double to = (t.shape != PIPE || edge_v >= centre_v) ? top : bottom;
				e.quad(P(base, a[0], a[1]), P(base, b[0], b[1]), P(base, b[0], to), P(base, a[0], to), facing, M_CONCRETE,
						false, collide);
			}
		}
		// Sides and top of the facade slab.
		e.quad(P(back, S, bottom), P(front, S, bottom), P(front, S, top), P(back, S, top), l, M_CONCRETE, false, false);
		e.quad(P(back, -S, bottom), P(front, -S, bottom), P(front, -S, top), P(back, -S, top), l * -1.0, M_CONCRETE, false, false);
		e.quad(P(back, S, top), P(front, S, top), P(front, -S, top), P(back, -S, top), UP, M_CONCRETE, false, false);
	}

	if (water) {
		return;
	}
	// Lamps under the ceiling and the covered area.
	const double ceiling = t.height; // ceiling, or the crown of the vault
	if (lit) {
		const double total = arc.back();
		for (double s = bp.lamp_spacing * 0.5; s < total && out.lamps.size() < MAX_LAMPS && !e.full();
				s += bp.lamp_spacing) {
			size_t k = std::upper_bound(arc.begin(), arc.end(), s) - arc.begin();
			k = std::clamp<size_t>(k, 1, n - 1);
			const double f = arc[k] > arc[k - 1] ? (s - arc[k - 1]) / (arc[k] - arc[k - 1]) : 0.0;
			const V o = sec.origin[k - 1] * (1.0 - f) + sec.origin[k] * f;
			const V d = normalized(tan[k - 1] * (1.0 - f) + tan[k] * f);
			const V p = o + UP * (ceiling - 0.12);
			e.set_chunk(p.x, p.z);
			e.light = 1.0f;
			e.beam(p - d * 0.6, p + d * 0.6, 0.25, 0.12, M_LAMP, true, true);
			out.lamps.push_back({ float(p.x), float(p.y - 0.1), float(p.z), float(d.x), float(d.z) });
		}
		e.light = 0.0f;
		out.truncated = out.truncated || out.lamps.size() >= MAX_LAMPS;
	}
	const double hw = t.width * 0.5 + shell;
	for (size_t i = 0; i + 1 < n; ++i) {
		add_cover(out, sec.origin[i] + UP * ceiling, sec.origin[i + 1] + UP * ceiling, sec.left[i], sec.left[i + 1], hw,
				hw, hw, hw, true, light, float(ceiling), buried[i]);
	}
}

double segment_distance(double px, double pz, double ax, double az, double bx, double bz) {
	const double dx = bx - ax, dz = bz - az;
	const double len2 = dx * dx + dz * dz;
	double t = len2 > 0.0 ? ((px - ax) * dx + (pz - az) * dz) / len2 : 0.0;
	t = std::clamp(t, 0.0, 1.0);
	const double ex = ax + t * dx - px, ez = az + t * dz - pz;
	return std::sqrt(ex * ex + ez * ez);
}

// Indices of the points to keep so that every dropped point deviates by at most `tol` (in every
// component of `f`, linearly interpolated by arc length) from the kept polyline
// (Douglas-Peucker; first and last point always stay). Importers densify straight decks to 2 m
// for their vertical curves: straight, even stretches need no vertices in between.
template <typename P, typename F>
std::vector<size_t> simplify_window(const std::vector<P> &pts, F features, double tol);

// Douglas-Peucker on windows of at most SIMPLIFY_WINDOW points (window ends are kept), so the
// worst case is O(points x window) instead of O(points^2).
constexpr size_t SIMPLIFY_WINDOW = 256;
template <typename P, typename F>
std::vector<size_t> simplify(const std::vector<P> &pts, F features, double tol) {
	std::vector<size_t> out;
	for (size_t start = 0; start + 1 < pts.size(); start += SIMPLIFY_WINDOW - 1) {
		const size_t end = std::min(pts.size(), start + SIMPLIFY_WINDOW);
		const std::vector<P> window(pts.begin() + start, pts.begin() + end);
		for (size_t i : simplify_window(window, features, tol)) {
			if (out.empty() || out.back() != start + i) {
				out.push_back(start + i);
			}
		}
	}
	return out;
}

template <typename P, typename F>
std::vector<size_t> simplify_window(const std::vector<P> &pts, F features, double tol) {
	const size_t n = pts.size();
	std::vector<double> arc(n, 0.0);
	for (size_t i = 1; i < n; ++i) {
		const auto a = features(pts[i - 1]), b = features(pts[i]);
		arc[i] = arc[i - 1] + std::sqrt((b[0] - a[0]) * (b[0] - a[0]) + (b[2] - a[2]) * (b[2] - a[2]) + 1e-12);
	}
	std::vector<bool> keep(n, false);
	keep[0] = keep[n - 1] = true;
	std::vector<std::pair<size_t, size_t>> stack{ { 0, n - 1 } };
	while (!stack.empty()) {
		const auto [i0, i1] = stack.back();
		stack.pop_back();
		if (i1 <= i0 + 1) {
			continue;
		}
		const auto a = features(pts[i0]), b = features(pts[i1]);
		double worst = -1.0;
		size_t at = i0;
		for (size_t k = i0 + 1; k < i1; ++k) {
			const double t = arc[i1] > arc[i0] ? (arc[k] - arc[i0]) / (arc[i1] - arc[i0]) : 0.5;
			const auto c = features(pts[k]);
			double dev = 0.0;
			for (size_t j = 0; j < c.size(); ++j) {
				dev = std::max(dev, std::fabs(c[j] - (a[j] + (b[j] - a[j]) * t)));
			}
			if (dev > worst) {
				worst = dev;
				at = k;
			}
		}
		if (worst > tol) {
			keep[at] = true;
			stack.push_back({ i0, at });
			stack.push_back({ at, i1 });
		}
	}
	std::vector<size_t> out;
	for (size_t i = 0; i < n; ++i) {
		if (keep[i]) {
			out.push_back(i);
		}
	}
	return out;
}

// The part of a tunnel's centreline from arc length s0 to s1 (interpolated end points).
std::vector<std::array<float, 3>> cut(const std::vector<std::array<float, 3>> &pts, double s0, double s1) {
	std::vector<std::array<float, 3>> out;
	double at = 0.0;
	auto lerp = [](const std::array<float, 3> &a, const std::array<float, 3> &b, double t) {
		return std::array<float, 3>{ float(a[0] + (b[0] - a[0]) * t), float(a[1] + (b[1] - a[1]) * t),
			float(a[2] + (b[2] - a[2]) * t) };
	};
	for (size_t i = 0; i + 1 < pts.size(); ++i) {
		const double len = std::hypot(pts[i + 1][0] - pts[i][0], pts[i + 1][2] - pts[i][2]);
		const double a = at, b = at + len;
		at = b;
		if (b < s0 || a > s1 || len <= 0.0) {
			continue;
		}
		if (out.empty()) {
			out.push_back(lerp(pts[i], pts[i + 1], std::max(0.0, (s0 - a) / len)));
		}
		out.push_back(lerp(pts[i], pts[i + 1], std::min(1.0, (s1 - a) / len)));
		if (b >= s1) {
			break;
		}
	}
	return out;
}

} // namespace

Built build(const Structures &s, const BuildParams &params, const omnia::terrain::Heightfield *ground) {
	Built out;
	Emitter e(params);
	const double tol = 0.02; // m
	GroundCoverTest cover(ground, s.holes);
	for (const Deck &d : s.decks) {
		if (e.full()) {
			out.truncated = true;
			break; // the triangle budget is used up: no more work
		}
		Deck simple = d;
		simple.points.clear();
		for (size_t i : simplify(d.points, [](const DeckPoint &p) {
				 return std::array<double, 6>{ p.x, p.y, p.z, p.w_left, p.w_right, p.depth };
			 }, tol)) {
			simple.points.push_back(d.points[i]);
		}
		build_deck(e, simple, params, out);
	}
	for (const Tunnel &t : s.tunnels) {
		if (e.full()) {
			out.truncated = true;
			break;
		}
		Tunnel simple = t;
		simple.points.clear();
		for (size_t i : simplify(t.points, [](const std::array<float, 3> &p) {
				 return std::array<double, 3>{ p[0], p[1], p[2] };
			 }, tol)) {
			simple.points.push_back(t.points[i]);
		}
		if (t.carries != WATER) {
			build_tunnel(e, simple, params, ground, cover, out);
			continue;
		}
		// Culverts are buried: only the pipe near a headwall can be seen.
		double length = 0.0;
		for (size_t i = 0; i + 1 < simple.points.size(); ++i) {
			length += std::hypot(simple.points[i + 1][0] - simple.points[i][0], simple.points[i + 1][2] - simple.points[i][2]);
		}
		const double visible = params.culvert_visible;
		if (length <= 2.0 * visible) {
			build_tunnel(e, simple, params, ground, cover, out);
			continue;
		}
		if (!(t.flags & START_OPEN)) {
			Tunnel head = simple;
			head.points = cut(simple.points, 0.0, visible);
			head.flags |= END_OPEN;
			build_tunnel(e, head, params, ground, cover, out);
		}
		if (!(t.flags & END_OPEN)) {
			Tunnel tail = simple;
			tail.points = cut(simple.points, length - visible, length);
			tail.flags |= START_OPEN;
			build_tunnel(e, tail, params, ground, cover, out);
		}
	}
	e.finish(out);
	return out;
}

bool inside(const std::vector<float> &xz, double x, double z) {
	bool in = false;
	const size_t n = xz.size() / 2;
	for (size_t i = 0, j = n - 1; i < n; j = i++) {
		const double xi = xz[i * 2], zi = xz[i * 2 + 1], xj = xz[j * 2], zj = xz[j * 2 + 1];
		if ((zi > z) != (zj > z) && x < (xj - xi) * (z - zi) / (zj - zi) + xi) {
			in = !in;
		}
	}
	return in;
}

size_t punch_holes(std::vector<float> &heights, int width, int depth, double spacing, double min_x, double min_z,
		const std::vector<Hole> &holes, double grow) {
	if (width <= 0 || depth <= 0 || heights.size() != size_t(width) * size_t(depth) || !(spacing > 0.0) ||
			!std::isfinite(min_x) || !std::isfinite(min_z) || !(grow >= 0.0)) {
		return 0;
	}
	size_t marked = 0, work = 0;
	// float -> int casts only of values clamped to the grid (huge or tiny ratios are UB).
	auto index = [](double v, int hi) { return static_cast<int>(std::clamp(v, -1.0, double(hi) + 1.0)); };
	auto mark = [&](int r, int c) {
		++work;
		float &v = heights[size_t(r) * width + c];
		if (!std::isnan(v)) {
			v = std::numeric_limits<float>::quiet_NaN();
			++marked;
		}
	};
	const double gx0 = min_x - grow, gz0 = min_z - grow;
	const double gx1 = min_x + (width - 1) * spacing + grow, gz1 = min_z + (depth - 1) * spacing + grow;
	std::vector<double> cross;
	for (const Hole &h : holes) {
		const size_t nv = h.xz.size() / 2;
		if (nv < 3) {
			continue;
		}
		// Inside: row by row (even-odd crossings), O(rows x vertices).
		double z0 = h.xz[1], z1 = h.xz[1];
		for (size_t k = 1; k < nv; ++k) {
			z0 = std::min<double>(z0, h.xz[k * 2 + 1]);
			z1 = std::max<double>(z1, h.xz[k * 2 + 1]);
		}
		if (work >= MAX_HOLE_WORK) {
			break; // work budget used up (hostile input): the remaining holes stay closed
		}
		const int r0 = std::max(0, index(std::ceil((z0 - min_z) / spacing), depth));
		const int r1 = std::min(depth - 1, index(std::floor((z1 - min_z) / spacing), depth));
		const omnia::terrain::EdgeTable table(h.xz);
		omnia::terrain::Sweep sweep(table);
		for (int r = r0; r <= r1; ++r) {
			sweep.crossings(min_z + r * spacing, cross);
			work += cross.size();
			for (size_t k = 0; k + 1 < cross.size(); k += 2) {
				const int c0 = std::max(0, index(std::ceil((cross[k] - min_x) / spacing), width));
				const int c1 = std::min(width - 1, index(std::floor((cross[k + 1] - min_x) / spacing), width));
				for (int c = c0; c <= c1 && work < MAX_HOLE_WORK; ++c) {
					mark(r, c);
				}
			}
		}
		// Within `grow` of an edge: walk each edge (clipped to the grid) in steps of half a
		// sample and mark the samples within `grow` around each step.
		const int reach = index(std::ceil(grow / spacing), 64) + 1;
		for (size_t k = 0; k < nv; ++k) {
			const size_t j = (k + 1) % nv;
			double ax = h.xz[k * 2], az = h.xz[k * 2 + 1], bx = h.xz[j * 2], bz = h.xz[j * 2 + 1];
			// Liang-Barsky clip of the segment to the grid area grown by `grow`.
			double t0 = 0.0, t1 = 1.0;
			const double dx = bx - ax, dz = bz - az;
			bool visible = true;
			for (const auto &pq : { std::pair<double, double>{ -dx, ax - gx0 }, { dx, gx1 - ax }, { -dz, az - gz0 },
						 { dz, gz1 - az } }) {
				if (pq.first == 0.0) {
					visible = visible && pq.second >= 0.0;
				} else {
					const double t = pq.second / pq.first;
					if (pq.first < 0.0) {
						t0 = std::max(t0, t);
					} else {
						t1 = std::min(t1, t);
					}
				}
			}
			if (!visible || t0 > t1) {
				continue;
			}
			const double sx = ax + dx * t0, sz = az + dz * t0, ex = ax + dx * t1, ez = az + dz * t1;
			const double len = std::hypot(ex - sx, ez - sz);
			const int steps = index(std::ceil(len / (spacing * 0.5)), 1 << 24) + 1;
			for (int st = 0; st <= steps && work < MAX_HOLE_WORK; ++st) {
				const double px = sx + (ex - sx) * st / steps, pz = sz + (ez - sz) * st / steps;
				const int pc = index(std::round((px - min_x) / spacing), width);
				const int pr = index(std::round((pz - min_z) / spacing), depth);
				for (int r = std::max(0, pr - reach); r <= std::min(depth - 1, pr + reach); ++r) {
					for (int c = std::max(0, pc - reach); c <= std::min(width - 1, pc + reach); ++c) {
						++work;
						const double x = min_x + c * spacing, z = min_z + r * spacing;
						if (segment_distance(x, z, ax, az, bx, bz) <= grow) {
							mark(r, c);
						}
					}
				}
			}
		}
	}
	return marked;
}

std::vector<float> rasterize_cover(const std::vector<CoverQuad> &quads, double x0, double z0, double cell, int size,
		float none_y) {
	if (size <= 0 || !(cell > 0.0)) {
		return {};
	}
	std::vector<float> out(size_t(size) * size_t(size) * 4, 0.0f);
	for (size_t k = 0; k < out.size(); k += 4) {
		out[k] = none_y;
	}
	std::vector<float> poly(8);
	size_t work = 0;
	const double wx1 = x0 + size * cell, wz1 = z0 + size * cell;
	for (const CoverQuad &q : quads) {
		double qx0 = q.xz[0], qx1 = q.xz[0], qz0 = q.xz[1], qz1 = q.xz[1];
		for (int k = 1; k < 4; ++k) {
			qx0 = std::min<double>(qx0, q.xz[k * 2]);
			qx1 = std::max<double>(qx1, q.xz[k * 2]);
			qz0 = std::min<double>(qz0, q.xz[k * 2 + 1]);
			qz1 = std::max<double>(qz1, q.xz[k * 2 + 1]);
		}
		if (qx1 < x0 || qz1 < z0 || qx0 >= wx1 || qz0 >= wz1 || !std::isfinite(qx0 + qx1 + qz0 + qz1)) {
			continue; // outside the window (also before any cast of far-away coordinates)
		}
		std::copy(q.xz.begin(), q.xz.end(), poly.begin());
		const int c0 = std::max(0, static_cast<int>(std::floor((qx0 - x0) / cell)));
		const int c1 = std::min(size - 1, static_cast<int>(std::floor((qx1 - x0) / cell)));
		const int r0 = std::max(0, static_cast<int>(std::floor((qz0 - z0) / cell)));
		const int r1 = std::min(size - 1, static_cast<int>(std::floor((qz1 - z0) / cell)));
		if (work >= MAX_COVER_WORK) {
			break; // work budget used up (hostile input): the rest of the window stays uncovered
		}
		work += size_t(r1 - r0 + 1) * size_t(c1 - c0 + 1);
		for (int r = r0; r <= r1; ++r) {
			for (int c = c0; c <= c1; ++c) {
				if (!inside(poly, x0 + (c + 0.5) * cell, z0 + (r + 0.5) * cell)) {
					continue;
				}
				float *t = &out[(size_t(r) * size + c) * 4];
				// Lowest floor of the tunnels so far: a deck or tube above must not hide the lower tube.
				float floor_y = q.tunnel ? q.y - q.height : std::numeric_limits<float>::infinity();
				if (t[1] > 0.0f) {
					floor_y = std::min(floor_y, t[0] - std::fabs(t[3]));
				}
				t[0] = std::max(t[0], q.y);
				const bool bare = q.tunnel ? !q.buried || (t[1] > 0.0f && t[3] >= 0.0f) : t[3] >= 0.0f;
				t[1] = std::max(t[1], q.tunnel ? 1.0f : 0.0f);
				t[2] = std::max(t[2], q.light);
				t[3] = std::isfinite(floor_y) ? (t[0] - floor_y) * (bare ? 1.0f : -1.0f) : 0.0f;
			}
		}
	}
	return out;
}

} // namespace omnia::structures
