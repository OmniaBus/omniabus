#include "rail/rail_mesher.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <map>
#include <utility>
#include <tuple>

namespace omnia::rail {

namespace {

struct V3 {
	double x = 0.0, y = 0.0, z = 0.0;
	V3() = default;
	V3(double x_, double y_, double z_) :
			x(x_), y(y_), z(z_) {}
	explicit V3(const Vec3 &v) :
			x(v.x), y(v.y), z(v.z) {}
	V3 operator+(const V3 &o) const { return { x + o.x, y + o.y, z + o.z }; }
	V3 operator-(const V3 &o) const { return { x - o.x, y - o.y, z - o.z }; }
	V3 operator*(double s) const { return { x * s, y * s, z * s }; }
	double dot(const V3 &o) const { return x * o.x + y * o.y + z * o.z; }
	V3 cross(const V3 &o) const { return { y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x }; }
	double length() const { return std::sqrt(dot(*this)); }
	double length_xz() const { return std::hypot(x, z); }
	V3 normalized() const {
		const double l = length();
		return l > 1e-12 ? *this * (1.0 / l) : V3(0.0, 1.0, 0.0);
	}
};

const V3 UP(0.0, 1.0, 0.0);

V3 lerp(const V3 &a, const V3 &b, double t) {
	return a + (b - a) * t;
}

// Horizontal unit vector of a heading (rad about +y, 0 = -z).
V3 heading_dir(double h) {
	return { -std::sin(h), 0.0, -std::cos(h) };
}

// Right-hand horizontal perpendicular of a direction (x, z).
V3 right_of(const V3 &d) {
	const double l = d.length_xz();
	return l > 1e-12 ? V3(-d.z / l, 0.0, d.x / l) : V3(1.0, 0.0, 0.0);
}

// Cross-section frame at a point of a track: `right` is the horizontal unit perpendicular,
// `miter` the factor that keeps lateral offsets parallel through a bend.
struct Frame {
	V3 p;
	V3 right;
	double miter = 1.0;
	double s = 0.0; // chainage
};

constexpr size_t SIMPLIFY_WINDOW = 64;

std::vector<Frame> simplify(const std::vector<Frame> &in, double tolerance);

// A track centreline with chainage per point.
struct Polyline {
	std::vector<V3> p;
	std::vector<double> s;

	double begin() const { return s.front(); }
	double end() const { return s.back(); }

	// Segment index containing chainage `at` (clamped).
	size_t segment(double at) const {
		const auto it = std::upper_bound(s.begin(), s.end(), at);
		const size_t i = it == s.begin() ? 0 : size_t(it - s.begin()) - 1;
		return std::min(i, p.size() - 2);
	}

	V3 point(double at) const {
		const size_t i = segment(at);
		const double len = s[i + 1] - s[i];
		return lerp(p[i], p[i + 1], len > 0.0 ? (at - s[i]) / len : 0.0);
	}

	V3 direction(size_t i) const { return p[i + 1] - p[i]; }

	// Frame at point i: mitred between the neighbouring segments, perpendicular to the segment
	// at either end (so a piece cut at a tile edge ends square, like its neighbour starts).
	Frame frame(size_t i) const {
		Frame f;
		f.p = p[i];
		f.s = s[i];
		if (i == 0 || i + 1 == p.size()) {
			f.right = right_of(direction(i == 0 ? 0 : i - 1));
			return f;
		}
		const V3 a = right_of(direction(i - 1)), b = right_of(direction(i));
		const V3 m = a + b;
		if (m.length_xz() < 1e-6) { // reversal: keep the incoming side
			f.right = a;
			return f;
		}
		f.right = V3(m.x, 0.0, m.z) * (1.0 / m.length_xz()); // bisector of both sides
		f.miter = std::min(2.0, 1.0 / std::max(0.5, f.right.dot(a)));
		return f;
	}

	// Frames from chainage a to b: interpolated ends plus every point in between.
	// `tolerance`: see simplify().
	std::vector<Frame> frames(double a, double b, double tolerance = SIMPLIFY_TOLERANCE) const {
		std::vector<Frame> out;
		const size_t ia = segment(a), ib = segment(b);
		auto at = [&](double c, size_t seg) {
			Frame f;
			f.p = point(c);
			f.s = c;
			f.right = right_of(direction(seg));
			return f;
		};
		out.push_back(std::abs(a - s[ia]) < 1e-9 ? frame(ia) : at(a, ia));
		for (size_t i = ia + 1; i <= ib; ++i) {
			if (s[i] > a + 1e-9 && s[i] < b - 1e-9) {
				out.push_back(frame(i));
			}
		}
		const size_t last = ib + 1;
		// An end exactly on a point gets that point's (mitred) frame, like a start there does.
		out.push_back(std::abs(b - s[ib]) < 1e-9 && ib > ia ? frame(ib)
				: std::abs(b - s[last]) < 1e-9 ? frame(last) : at(b, ib));
		return simplify(out, tolerance);
	}
};

// Drops frames that a straight piece between their neighbours reproduces within `tolerance`
// (Douglas-Peucker on the centreline, ends kept, pieces at most SIMPLIFY_MAX_SPAN long): the
// importer densifies tracks to <= 5 m, which straight track does not need.
std::vector<Frame> simplify(const std::vector<Frame> &in, double tolerance) {
	if (in.size() < 3) {
		return in;
	}
	std::vector<bool> keep(in.size(), false);
	keep.front() = keep.back() = true;
	// Windows of at most SIMPLIFY_WINDOW frames (window ends kept) bound the cost on hostile input.
	std::vector<std::pair<size_t, size_t>> stack;
	for (size_t a = 0; a + 1 < in.size(); a += SIMPLIFY_WINDOW) {
		const size_t b = std::min(a + SIMPLIFY_WINDOW, in.size() - 1);
		keep[b] = true;
		stack.push_back({ a, b });
	}
	while (!stack.empty()) {
		const auto [a, b] = stack.back();
		stack.pop_back();
		if (b <= a + 1) {
			continue;
		}
		const V3 chord = in[b].p - in[a].p;
		const double len2 = chord.dot(chord);
		double worst = -1.0;
		size_t at = a + 1;
		for (size_t i = a + 1; i < b; ++i) {
			const V3 d = in[i].p - in[a].p;
			const double t = len2 > 0.0 ? std::clamp(d.dot(chord) / len2, 0.0, 1.0) : 0.0;
			const double dist = (d - chord * t).length();
			if (dist > worst) {
				worst = dist;
				at = i;
			}
		}
		if (worst <= tolerance && in[b].s - in[a].s > SIMPLIFY_MAX_SPAN) {
			at = (a + b) / 2; // straight but too long: halve it
		}
		if (worst > tolerance || in[b].s - in[a].s > SIMPLIFY_MAX_SPAN) {
			keep[at] = true;
			stack.push_back({ a, at });
			stack.push_back({ at, b });
		}
	}
	std::vector<Frame> out;
	for (size_t i = 0; i < in.size(); ++i) {
		if (keep[i]) {
			out.push_back(in[i]);
		}
	}
	return out;
}

Polyline make_polyline(const Track &t) {
	Polyline pl;
	double s = t.start_m;
	for (const Vec3 &v : t.points) {
		const V3 q(v);
		if (!pl.p.empty()) {
			const double d = (q - pl.p.back()).length();
			if (d < 1e-3) {
				// Keep the exact end point (a cut point shared with the neighbour tile): it
				// replaces a near-duplicate before it, so both pieces end on the same segment.
				if (&v == &t.points.back() && pl.p.size() > 1) {
					pl.p.back() = q;
					pl.s.back() += d;
				}
				continue;
			}
			s += d;
		}
		pl.p.push_back(q);
		pl.s.push_back(s);
	}
	return pl;
}

// One profile point of a cross-section: lateral offset, height below the rail top, texture u.
struct ProfilePoint {
	double u, v, tex;
};

using Profile = std::vector<ProfilePoint>;

using MeshKey = std::tuple<std::string, int, int>;

class Builder {
public:
	MeshData &mesh(const std::string &layer, const V3 &at) {
		const int col = int(std::floor(at.x / CHUNK)), row = int(std::floor(at.z / CHUNK));
		MeshData &m = meshes_[MeshKey(layer, row, col)];
		if (m.layer.empty()) {
			++chunk_count_;
			m.layer = layer;
			m.row = row;
			m.col = col;
			m.cx = (col + 0.5) * CHUNK;
			m.cz = (row + 0.5) * CHUNK;
		}
		return m;
	}

	void instance(const std::string &layer, const V3 &origin, const V3 &bx, const V3 &by, const V3 &bz) {
		const int col = int(std::floor(origin.x / CHUNK)), row = int(std::floor(origin.z / CHUNK));
		InstanceData &d = instances_[MeshKey(layer, row, col)];
		if (d.layer.empty()) {
			++chunk_count_;
			d.layer = layer;
			d.row = row;
			d.col = col;
			d.cx = (col + 0.5) * CHUNK;
			d.cz = (row + 0.5) * CHUNK;
		}
		const float v[12] = { float(bx.x), float(by.x), float(bz.x), float(origin.x - d.cx), float(bx.y), float(by.y),
			float(bz.y), float(origin.y), float(bx.z), float(by.z), float(bz.z), float(origin.z - d.cz) };
		d.xf.insert(d.xf.end(), v, v + 12);
		++instance_count_;
	}

	// Cylinder of radius r from a to b (unit cylinder along +y, centred).
	void tube(const std::string &layer, const V3 &a, const V3 &b, double r) {
		const V3 axis = b - a;
		if (axis.length() < 1e-3) {
			return;
		}
		const V3 dir = axis.normalized();
		const V3 side = std::abs(dir.y) < 0.9 ? dir.cross(UP).normalized() : V3(1.0, 0.0, 0.0).cross(dir).normalized();
		const V3 other = side.cross(dir).normalized();
		instance(layer, (a + b) * 0.5, side * r, axis, other * r);
	}

	// Axis-aligned box (unit cube) rotated about +y so its local -z points along `dir`.
	void box(const std::string &layer, const V3 &centre, const V3 &dir, double sx, double sy, double sz) {
		const V3 fwd = V3(dir.x, 0.0, dir.z).normalized();
		const V3 right = right_of(fwd);
		instance(layer, centre, right * sx, UP * sy, fwd * -sz);
	}

	size_t add_vertex(MeshData &m, const V3 &p, const V3 &n, double u, double v) {
		m.pos.insert(m.pos.end(), { float(p.x - m.cx), float(p.y), float(p.z - m.cz) });
		m.nrm.insert(m.nrm.end(), { float(n.x), float(n.y), float(n.z) });
		m.uv.insert(m.uv.end(), { float(u), float(v) });
		++vertex_count_;
		return m.vertex_count() - 1;
	}

	// Extrudes `prof` along `frames` (flat across faces, smooth along the track). Faces run
	// from profile point k to k+1 and face outwards on the right of that direction (the profile
	// goes around clockwise seen along the track); chunk by segment midpoint.
	void extrude(const std::string &layer, const std::vector<Frame> &frames, const Profile &prof) {
		if (frames.size() < 2 || prof.size() < 2) {
			return;
		}
		const size_t faces = prof.size() - 1;
		MeshData *prev = nullptr;
		size_t ring_a = 0;
		for (size_t i = 0; i + 1 < frames.size() && !full(); ++i) {
			MeshData &m = mesh(layer, (frames[i].p + frames[i + 1].p) * 0.5);
			if (&m != prev) {
				ring_a = ring(m, frames[i], prof);
			}
			const size_t ring_b = ring(m, frames[i + 1], prof);
			for (size_t k = 0; k < faces; ++k) {
				const int32_t a = int32_t(ring_a + 2 * k), b = a + 1;
				const int32_t c = int32_t(ring_b + 2 * k), d = c + 1;
				m.idx.insert(m.idx.end(), { a, c, b, b, c, d });
			}
			ring_a = ring_b;
			prev = &m;
		}
	}

	// Camera-facing ribbon along `pts` (see rail_mesher.h, rail_wires).
	void ribbon(const std::vector<V3> &pts, double radius) {
		MeshData *prev = nullptr;
		size_t a0 = 0;
		auto tangent = [&](size_t j) {
			const size_t lo = j == 0 ? 0 : j - 1, hi = std::min(j + 1, pts.size() - 1);
			return (pts[hi] - pts[lo]).normalized();
		};
		for (size_t j = 0; j + 1 < pts.size(); ++j) {
			if ((pts[j + 1] - pts[j]).length() < 1e-4) {
				continue;
			}
			MeshData &m = mesh("rail_wires", pts[j]);
			if (&m != prev) {
				a0 = add_vertex(m, pts[j], tangent(j), -1.0, radius);
				add_vertex(m, pts[j], tangent(j), 1.0, radius);
			}
			const size_t b0 = add_vertex(m, pts[j + 1], tangent(j + 1), -1.0, radius);
			add_vertex(m, pts[j + 1], tangent(j + 1), 1.0, radius);
			const int32_t a = int32_t(a0), b = a + 1, c = int32_t(b0), d = c + 1;
			m.idx.insert(m.idx.end(), { a, c, b, b, c, d });
			a0 = b0;
			prev = &m;
		}
	}

	// Over MAX_VERTICES, MAX_INSTANCES or MAX_CHUNK_ITEMS: callers stop adding (checked per
	// cross-section, track, crossing, support, wire span and sleeper, so a hostile part cannot make it allocate much beyond).
	bool full() const {
		return vertex_count_ > MAX_VERTICES || instance_count_ > MAX_INSTANCES || chunk_count_ > MAX_CHUNK_ITEMS;
	}

	void finish(RailMeshes &out) {
		for (auto &e : meshes_) {
			if (!e.second.idx.empty()) {
				out.meshes.push_back(std::move(e.second));
			}
		}
		for (auto &e : instances_) {
			out.instances.push_back(std::move(e.second));
		}
	}

private:
	size_t ring(MeshData &m, const Frame &f, const Profile &prof) {
		const size_t first = m.vertex_count();
		for (size_t k = 0; k + 1 < prof.size(); ++k) {
			const double du = prof[k + 1].u - prof[k].u, dv = prof[k + 1].v - prof[k].v;
			const double l = std::hypot(du, dv);
			// Outward normal on the right of (du, dv) in the (lateral, up) plane is (-dv, du).
			const V3 n = (f.right * (-dv / l) + UP * (du / l)).normalized();
			for (size_t q = k; q <= k + 1; ++q) {
				add_vertex(m, f.p + f.right * (prof[q].u * f.miter) + UP * prof[q].v, n, prof[q].tex, f.s);
			}
		}
		return first;
	}

	std::map<MeshKey, MeshData> meshes_;
	std::map<MeshKey, InstanceData> instances_;
	size_t vertex_count_ = 0, instance_count_ = 0, chunk_count_ = 0;
};

// Rail profile (UIC 60-like), lateral u around the rail centre: foot, web, head, mirrored.
Profile rail_profile(double centre) {
	const double pts[][2] = { { -0.075, -0.15 }, { -0.075, -0.135 }, { -0.008, -0.12 }, { -0.008, -0.05 },
		{ -0.036, -0.04 }, { -0.036, 0.0 }, { 0.036, 0.0 }, { 0.036, -0.04 }, { 0.008, -0.05 }, { 0.008, -0.12 },
		{ 0.075, -0.135 }, { 0.075, -0.15 } };
	Profile p;
	for (const auto &q : pts) {
		// tex: 1 on the running surface (top), 0 on the sides (rust)
		p.push_back({ centre + q[0], q[1], q[1] == 0.0 ? 1.0 : 0.0 });
	}
	return p;
}

// Flat strip of a grooved rail flush with the surface; tex 0 at the inner edge, 1 at the outer.
Profile inset_profile(double gauge, int side) {
	const double inner = gauge / 2.0 - GROOVE_LIP - GROOVE, outer = gauge / 2.0 + GROOVE_HEAD;
	if (side < 0) {
		return { { -outer, INSET_LIFT, 1.0 }, { -inner, INSET_LIFT, 0.0 } };
	}
	return { { inner, INSET_LIFT, 0.0 }, { outer, INSET_LIFT, 1.0 } };
}

Profile ballast_profile(double gauge, bool skirt) {
	const double w = sleeper_length(uint16_t(gauge * 1000.0 + 0.5)) / 2.0 + 0.4;
	const double toe = w + (BALLAST_TOP - FORMATION) * 1.5;
	Profile p;
	if (skirt) {
		p.push_back({ -toe, FORMATION - SKIRT, -toe });
	}
	p.push_back({ -toe, FORMATION, -toe });
	p.push_back({ -w, BALLAST_TOP, -w });
	p.push_back({ w, BALLAST_TOP, w });
	p.push_back({ toe, FORMATION, toe });
	if (skirt) {
		p.push_back({ toe, FORMATION - SKIRT, toe });
	}
	return p;
}

Profile bed_profile(double gauge) {
	const double b = gauge / 2.0 + 0.7;
	return { { -b, -0.35, -b }, { -b, -0.02, -b }, { b, -0.02, b }, { b, -0.35, b } };
}

// Crossing panels on both sides of and between the rails (gaps for the inset rails).
std::vector<Profile> panel_profiles(double gauge) {
	const double g = gauge / 2.0, out = g + 0.7, in = g - GROOVE_LIP - GROOVE, head = g + GROOVE_HEAD;
	const double y = 0.001;
	return { { { -out, y, -out }, { -head, y, -head } }, { { -in, y, -in }, { in, y, in } },
		{ { head, y, head }, { out, y, out } } };
}

double wire_sag(double span, double factor, double cap) {
	return std::min(cap, span * span / factor);
}

void mesh_wire(Builder &b, const Wire &w) {
	std::vector<V3> pts;
	for (const Vec3 &v : w.points) {
		pts.emplace_back(v);
	}
	for (size_t i = 0; i + 1 < pts.size() && !b.full(); ++i) {
		const V3 a = pts[i], c = pts[i + 1];
		const double span = (c - a).length();
		if (span < 0.05) {
			continue;
		}
		if (w.kind == CATENARY) {
			b.ribbon({ a, c }, 0.006); // contact wire: level between the supports (droppers hold it)
			const double h = std::max(0.3, double(w.system_height));
			const double sag = wire_sag(span, 4000.0, 0.75 * h);
			const int n = std::clamp(int(std::ceil(span / 4.0)), 2, 16);
			std::vector<V3> messenger;
			for (int k = 0; k <= n; ++k) {
				const double t = double(k) / n;
				messenger.push_back(lerp(a, c, t) + UP * (h - 4.0 * sag * t * (1.0 - t)));
			}
			b.ribbon(messenger, 0.0045);
			const int droppers = std::clamp(int(span / 6.0), 1, 16);
			for (int k = 0; k < droppers; ++k) {
				const double t = (k + 0.5) / droppers;
				const V3 base = lerp(a, c, t);
				b.ribbon({ base, base + UP * (h - 4.0 * sag * t * (1.0 - t)) }, 0.002);
			}
			continue;
		}
		const double sag = wire_sag(span, 12000.0, 0.3);
		const int n = std::clamp(int(std::ceil(span / 4.0)), 1, 12);
		const V3 side = right_of(c - a) * 0.3;
		const int count = w.kind == TROLLEYBUS_PAIR ? 2 : 1;
		for (int wire = 0; wire < count; ++wire) {
			const V3 off = count == 2 ? side * (wire == 0 ? -1.0 : 1.0) : V3();
			std::vector<V3> line;
			for (int k = 0; k <= n; ++k) {
				const double t = double(k) / n;
				line.push_back(lerp(a, c, t) + off - UP * (4.0 * sag * t * (1.0 - t)));
			}
			b.ribbon(line, 0.006);
		}
	}
}

void mesh_support(Builder &b, const Support &s) {
	const V3 foot(s.foot), attach(s.attach);
	const V3 top = foot + UP * s.height;
	switch (s.kind) {
		case MAST:
		case CENTRE_POLE: {
			if (!(s.flags & SHARED_WITH_LAMP)) {
				b.tube("rail_poles", foot, top, 0.11);
			}
			const V3 arm(foot.x, std::min(attach.y + 0.05, top.y), foot.z);
			b.tube("rail_arms", arm, attach, 0.035);
			const V3 stay(foot.x, std::min(attach.y + 1.3, top.y), foot.z);
			if (stay.y - arm.y > 0.3) {
				b.tube("rail_arms", stay, attach + UP * 0.05, 0.03);
			}
			break;
		}
		case SPAN_POLE:
			if (!(s.flags & SHARED_WITH_LAMP)) {
				b.tube("rail_poles", foot, top, 0.13);
			}
			b.ribbon({ top - UP * 0.25, attach + UP * 0.15 }, 0.005);
			b.ribbon({ attach + UP * 0.15, attach }, 0.004);
			break;
		case WALL_ANCHOR:
			b.box("rail_boxes", top, attach - top, 0.16, 0.16, 0.06);
			b.ribbon({ top, attach + UP * 0.15 }, 0.005);
			b.ribbon({ attach + UP * 0.15, attach }, 0.004);
			break;
		default:
			break;
	}
}

// Nearest point on the polyline to `p` (horizontal distance): chainage and distance.
struct Hit {
	double s = 0.0, dist = 1e30, y = 0.0;
	V3 dir; // horizontal direction of the segment hit
};

Hit project(const Polyline &pl, const V3 &p) {
	Hit h;
	h.s = pl.begin();
	for (size_t i = 0; i + 1 < pl.p.size(); ++i) {
		const V3 a = pl.p[i], d = pl.direction(i);
		const double len2 = d.x * d.x + d.z * d.z;
		double t = len2 > 0.0 ? ((p.x - a.x) * d.x + (p.z - a.z) * d.z) / len2 : 0.0;
		t = std::clamp(t, 0.0, 1.0);
		const double dist = std::hypot(a.x + d.x * t - p.x, a.z + d.z * t - p.z);
		if (dist < h.dist) {
			h.dist = dist;
			h.s = pl.s[i] + t * (pl.s[i + 1] - pl.s[i]);
			h.y = a.y + d.y * t;
			h.dir = V3(d.x, 0.0, d.z).normalized();
		}
	}
	return h;
}

constexpr double PANEL_HALF_WIDTH = 1.0; // m across the track: the part of a track a crossing panel cuts

// Half the panel length along the track for a crossing.
double crossing_half_length(const Crossing &c) {
	const double width = c.road_width > 0.0f ? c.road_width : (c.kind == PATH_CROSSING ? 3.0 : 6.0);
	const V3 t = heading_dir(c.track_heading), r = heading_dir(c.road_heading);
	const double sine = std::max(0.25, std::abs(t.x * r.z - t.z * r.x));
	return std::clamp(width / (2.0 * sine) + 0.5, 1.0, 20.0);
}

// Horizontal cross product (x, z) of two directions: the signed sine between them.
double cross_xz(const V3 &a, const V3 &b) {
	return a.x * b.z - a.z * b.x;
}

// Placeholder signs at a road level crossing: per traffic direction a cross-buck post at the
// right road edge before the track (>= 3 m from the rails), lights and a raised barrier boom.
// Whether a post at `foot` keeps POST_CLEARANCE from every track centreline (tracks whose box is
// out of reach are skipped); every test counts against `work`, over MAX_MATCH_WORK it says no.
constexpr double POST_CLEARANCE = 2.2; // m, like the importer's catenary poles

struct TrackIndex {
	const std::vector<Polyline> &lines;
	const std::vector<std::array<double, 4>> &boxes; // min x, max x, min z, max z
	size_t &work;

	bool clear(const V3 &foot) const {
		for (size_t i = 0; i < lines.size(); ++i) {
			const auto &box = boxes[i];
			if (++work > MAX_MATCH_WORK) {
				return false;
			}
			if (lines[i].p.size() < 2 || foot.x < box[0] - POST_CLEARANCE || foot.x > box[1] + POST_CLEARANCE ||
					foot.z < box[2] - POST_CLEARANCE || foot.z > box[3] + POST_CLEARANCE) {
				continue;
			}
			work += lines[i].p.size();
			if (work > MAX_MATCH_WORK || project(lines[i], foot).dist < POST_CLEARANCE) {
				return false;
			}
		}
		return true;
	}
};

// Placeholder signs at a road level crossing: per traffic direction a cross-buck post at the
// right road edge before the track, lights and a raised barrier boom. Posts move further from the
// crossing until they keep POST_CLEARANCE from every track (multi-track crossings: past the
// outermost one) and are drawn once where several crossing records put the same post.
void mesh_crossing_signs(Builder &b, const Crossing &c, const TrackIndex &tracks,
		std::map<std::pair<long long, long long>, std::vector<V3>> &posts) {
	const bool signs = (c.flags & (CROSS_BUCK | LIGHTS | FULL_BARRIERS | HALF_BARRIERS)) != 0;
	if (c.kind != ROAD_CROSSING || !signs) {
		return;
	}
	const V3 p(c.pos);
	const V3 t = heading_dir(c.track_heading), r = heading_dir(c.road_heading);
	const double width = c.road_width > 0.0f ? c.road_width : 6.0;
	const double side = width / 2.0 + 0.8; // post beside the carriageway
	const double clear = c.gauge_mm / 2000.0 + 3.0; // post distance from this track's centreline
	constexpr double SAME_POST = 3.0; // m: posts closer than this are one post
	for (int dir = -1; dir <= 1; dir += 2) {
		const V3 d = r * dir; // traffic direction
		const V3 right = right_of(d);
		// Distance of p - d * along + right * side from the track line, signed:
		// -cross(t, d) * along + cross(t, right) * side; choose `along` so it is >= `clear`.
		const double a = cross_xz(t, d), k = cross_xz(t, right);
		const double sa = a < 0.0 ? -1.0 : 1.0;
		double along = std::clamp((clear + sa * k * side) / std::max(0.3, std::abs(a)), 1.0, 25.0);
		V3 foot = p - d * along + right * side;
		while (!tracks.clear(foot) && along < 25.0) {
			along += 0.5;
			foot = p - d * along + right * side;
		}
		if (along >= 25.0 && !tracks.clear(foot)) {
			continue; // no room for a post
		}
		const auto key = std::make_pair((long long)std::floor(foot.x / SAME_POST), (long long)std::floor(foot.z / SAME_POST));
		bool duplicate = false;
		for (long long dx = -1; dx <= 1 && !duplicate; ++dx) {
			for (long long dz = -1; dz <= 1 && !duplicate; ++dz) {
				const auto it = posts.find({ key.first + dx, key.second + dz });
				if (it != posts.end()) {
					for (const V3 &q : it->second) {
						duplicate = duplicate || (q - foot).length_xz() < SAME_POST;
					}
				}
			}
		}
		if (duplicate) {
			continue;
		}
		posts[key].push_back(foot);
		const V3 face = d * -1.0; // the sign faces the oncoming traffic
		const V3 fwd = d;
		b.instance("rail_signs", foot, right_of(fwd), UP, face);
		if (c.flags & LIGHTS) {
			b.box("rail_boxes", foot + UP * 1.75 + face * 0.1, fwd, 0.6, 0.25, 0.12);
		}
		if (c.flags & (FULL_BARRIERS | HALF_BARRIERS)) { // boom raised (static placeholder)
			const V3 pivot = foot + right * -0.5 + UP * 1.0;
			b.tube("rail_arms", pivot, pivot + UP * std::min(8.0, width / 2.0 + 0.5), 0.05);
		}
	}
}

void mesh_track(Builder &b, const Track &t, const std::vector<std::pair<double, double>> &crossings) {
	const Polyline pl = make_polyline(t);
	if (pl.p.size() < 2) {
		return;
	}
	const double gauge = t.gauge_mm / 1000.0;
	const double rail_centre = gauge / 2.0 + HEAD_WIDTH / 2.0;
	const bool sleepered = t.bed == BALLAST || t.bed == DECK;

	// Pieces between and on the crossings: [a, b, on_crossing].
	std::vector<std::tuple<double, double, bool>> pieces;
	double at = pl.begin();
	for (const auto &c : crossings) {
		const double a = std::max(c.first, at), e = std::min(c.second, pl.end());
		if (e <= a) {
			continue;
		}
		if (a > at + 1e-6) {
			pieces.emplace_back(at, a, false);
		}
		pieces.emplace_back(a, e, true);
		at = e;
	}
	if (pl.end() > at + 1e-6) {
		pieces.emplace_back(at, pl.end(), false);
	}

	if (sleepered) {
		b.extrude("rail_ballast", pl.frames(pl.begin(), pl.end()), ballast_profile(gauge, t.bed == BALLAST));
	}
	for (const auto &piece : pieces) {
		const bool crossing = std::get<2>(piece);
		// Flush parts follow the road surface closely (it is triangulated finer than 2 cm).
		const bool flush = crossing || !sleepered;
		const std::vector<Frame> frames = pl.frames(std::get<0>(piece), std::get<1>(piece),
				flush ? FLUSH_TOLERANCE : SIMPLIFY_TOLERANCE);
		if (crossing) {
			for (const Profile &p : panel_profiles(gauge)) {
				b.extrude("rail_crossing", frames, p);
			}
		}
		if (sleepered && !crossing) {
			b.extrude("rail_rails", frames, rail_profile(-rail_centre));
			b.extrude("rail_rails", frames, rail_profile(rail_centre));
		} else {
			if (t.bed == GRASS || t.bed == PAVED) {
				b.extrude(t.bed == GRASS ? "rail_bed_grass" : "rail_bed_paved", frames, bed_profile(gauge));
			}
			b.extrude("rail_inset", frames, inset_profile(gauge, -1));
			b.extrude("rail_inset", frames, inset_profile(gauge, 1));
		}
	}

	if (!sleepered) {
		return;
	}
	const double len = sleeper_length(t.gauge_mm);
	const bool wood = (t.flags & WOODEN) != 0;
	const double thick = wood ? 0.16 : 0.2, width = wood ? 0.25 : 0.26;
	size_t c = 0;
	for (const double s : sleeper_chainages(t)) {
		if (b.full()) {
			return;
		}
		while (c < crossings.size() && crossings[c].second <= s) {
			++c;
		}
		if (c < crossings.size() && crossings[c].first <= s) {
			continue; // under the crossing panels
		}
		const size_t seg = pl.segment(s);
		const V3 fwd = V3(pl.direction(seg).x, 0.0, pl.direction(seg).z).normalized();
		const V3 centre = pl.point(s) + UP * (-RAIL_HEIGHT - thick / 2.0);
		b.instance(wood ? "rail_sleepers_wood" : "rail_sleepers_concrete", centre, right_of(fwd) * len, UP * thick,
				fwd * -width);
	}
}

} // namespace

std::string MeshData::name() const {
	return layer + "_" + std::to_string(row) + "_" + std::to_string(col);
}

std::string InstanceData::name() const {
	return layer + "_" + std::to_string(row) + "_" + std::to_string(col);
}

double sleeper_length(uint16_t gauge_mm) {
	return gauge_mm / 1000.0 + 1.165;
}

std::vector<double> sleeper_chainages(const Track &t) {
	std::vector<double> out;
	const Polyline pl = make_polyline(t);
	if (pl.p.size() < 2) {
		return out;
	}
	// The chainage is float32 in the file: round to 0.1 mm so both pieces of a cut agree.
	const double first = std::round(pl.begin() * 1e4) / 1e4, last = std::round(pl.end() * 1e4) / 1e4;
	// More than MAX_INSTANCES sleepers in one piece cannot be meshed anyway: stop there.
	for (double k = std::ceil(first / SLEEPER_SPACING - 1e-9);
			k * SLEEPER_SPACING < last - 1e-9 && out.size() <= MAX_INSTANCES; k += 1.0) {
		out.push_back(k * SLEEPER_SPACING);
	}
	return out;
}

RailMeshes mesh_rail(const RailData &data) {
	Builder b;
	RailMeshes out;

	// Crossings cut the tracks geometrically: every track segment running along the crossing's
	// track heading (and at its height) inside the panel rectangle — centred on the crossing,
	// half_length along the track, PANEL_HALF_WIDTH across — gets a panel interval in its own
	// chainage. That covers a way split at the crossing, two ways meeting there and closed ways
	// alike, and leaves parallel tracks (>= 3 m apart) to their own crossing records. Tracks whose
	// bounding box is out of reach are skipped; the work is bounded (MAX_MATCH_WORK, beyond that
	// crossings are left uncut and get a panel along their heading only).
	std::vector<Polyline> lines;
	std::vector<std::array<double, 4>> boxes; // min x, max x, min z, max z
	for (const Track &t : data.tracks) {
		lines.push_back(make_polyline(t));
		std::array<double, 4> box = { 1e30, -1e30, 1e30, -1e30 };
		for (const V3 &q : lines.back().p) {
			box = { std::min(box[0], q.x), std::max(box[1], q.x), std::min(box[2], q.z), std::max(box[3], q.z) };
		}
		boxes.push_back(box);
	}
	size_t work = 0;
	const TrackIndex index{ lines, boxes, work };
	std::map<std::pair<long long, long long>, std::vector<V3>> posts;
	std::vector<std::vector<std::pair<double, double>>> intervals(data.tracks.size());
	for (const Crossing &c : data.crossings) {
		if (b.full()) {
			break;
		}
		const V3 p(c.pos);
		const V3 u = heading_dir(c.track_heading), v = right_of(u);
		const double half = crossing_half_length(c);
		const double reach = half + PANEL_HALF_WIDTH;
		bool cut = false;
		for (size_t i = 0; i < data.tracks.size() && work <= MAX_MATCH_WORK; ++i) {
			const auto &box = boxes[i];
			++work;
			if (lines[i].p.size() < 2 || p.x < box[0] - reach || p.x > box[1] + reach || p.z < box[2] - reach ||
					p.z > box[3] + reach) {
				continue;
			}
			const Polyline &pl = lines[i];
			work += pl.p.size();
			for (size_t k = 0; k + 1 < pl.p.size(); ++k) {
				const V3 a = pl.p[k] - p, d = pl.direction(k);
				const V3 dh = V3(d.x, 0.0, d.z).normalized();
				if (std::abs(dh.dot(u)) < 0.9) {
					continue; // across the crossing (a tram along the road)
				}
				// Liang-Barsky: the part of the segment with |along| <= half and |across| <= width.
				double t0 = 0.0, t1 = 1.0;
				const double pa[2] = { a.dot(u), a.dot(v) }, pd[2] = { d.dot(u), d.dot(v) };
				// Across: wider further out so a curve (R >= ~20 m) stays inside up to half_length;
				// still < 3 m, the closest parallel tracks.
				const double lim[2] = { half, std::min(2.5, PANEL_HALF_WIDTH + half * half / 40.0) };
				for (int axis = 0; axis < 2 && t0 <= t1; ++axis) {
					for (const double sgn : { -1.0, 1.0 }) { // sgn * (pa + t pd) <= lim
						const double num = lim[axis] - sgn * pa[axis], den = sgn * pd[axis];
						if (std::abs(den) < 1e-12) {
							if (num < 0.0) {
								t1 = -1.0;
							}
						} else if (den > 0.0) {
							t1 = std::min(t1, num / den);
						} else {
							t0 = std::max(t0, num / den);
						}
					}
				}
				// At the crossing's height on the clipped part (not a tunnel or bridge track).
				const double y0 = a.y + t0 * d.y, y1 = a.y + t1 * d.y;
				const double dy = (y0 < 0.0) != (y1 < 0.0) ? 0.0 : std::min(std::abs(y0), std::abs(y1));
				if (t0 < t1 && dy <= 1.5) {
					const double s0 = pl.s[k], len = pl.s[k + 1] - pl.s[k];
					intervals[i].emplace_back(s0 + t0 * len, s0 + t1 * len);
					cut = true;
				}
			}
		}
		if (!cut) { // no track here: a straight panel along the crossing's own heading
			++out.unmatched_crossings;
			Track t;
			t.bed = EMBEDDED;
			t.gauge_mm = c.gauge_mm;
			const V3 d = u * half;
			for (const V3 &q : { p - d, p + d }) {
				t.points.push_back({ float(q.x), float(q.y), float(q.z) });
			}
			const Polyline pl = make_polyline(t);
			for (const Profile &prof : panel_profiles(c.gauge_mm / 1000.0)) {
				b.extrude("rail_crossing", pl.frames(pl.begin(), pl.end()), prof);
			}
		}
		mesh_crossing_signs(b, c, index, posts);
	}
	for (size_t i = 0; i < data.tracks.size(); ++i) {
		auto &iv = intervals[i];
		std::sort(iv.begin(), iv.end());
		std::vector<std::pair<double, double>> merged;
		for (const auto &e : iv) {
			if (!merged.empty() && e.first <= merged.back().second) {
				merged.back().second = std::max(merged.back().second, e.second);
			} else {
				merged.push_back(e);
			}
		}
		mesh_track(b, data.tracks[i], merged);
		if (b.full()) {
			break;
		}
	}

	for (const Switch &s : data.switches) {
		if (b.full()) {
			break;
		}
		if (s.flags & SWITCH_EMBEDDED) {
			continue;
		}
		const V3 d = heading_dir(s.heading);
		const V3 centre = V3(s.pos) + right_of(d) * (s.gauge_mm / 2000.0 + 0.75) + d * 1.0 + UP * -0.05;
		b.box("rail_boxes", centre, d, 0.35, 0.3, 1.2);
	}
	for (size_t i = 0; i < data.supports.size() && !b.full(); ++i) {
		mesh_support(b, data.supports[i]);
	}
	for (size_t i = 0; i < data.wires.size() && !b.full(); ++i) {
		mesh_wire(b, data.wires[i]);
	}
	if (b.full()) {
		out = RailMeshes();
		out.over_budget = true;
		return out;
	}
	b.finish(out);
	return out;
}

} // namespace omnia::rail
