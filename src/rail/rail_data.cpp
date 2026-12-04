#include "rail/rail_data.h"

#include <cmath>
#include <cstring>

namespace omnia::rail {

namespace {

// Little-endian reader over a byte buffer; every read checks the remaining size.
class Reader {
public:
	Reader(const uint8_t *data, size_t size) :
			data_(data), size_(size) {}

	size_t left() const { return size_ - pos_; }

	bool u8(uint8_t &v) { return raw(&v, 1); }
	bool u16(uint16_t &v) {
		uint8_t b[2];
		if (!raw(b, 2)) {
			return false;
		}
		v = uint16_t(b[0] | (b[1] << 8));
		return true;
	}
	bool u32(uint32_t &v) {
		uint8_t b[4];
		if (!raw(b, 4)) {
			return false;
		}
		v = uint32_t(b[0]) | (uint32_t(b[1]) << 8) | (uint32_t(b[2]) << 16) | (uint32_t(b[3]) << 24);
		return true;
	}
	bool u64(uint64_t &v) {
		uint32_t lo, hi;
		if (!u32(lo) || !u32(hi)) {
			return false;
		}
		v = uint64_t(lo) | (uint64_t(hi) << 32);
		return true;
	}
	bool f32(float &v) {
		uint32_t bits;
		if (!u32(bits)) {
			return false;
		}
		std::memcpy(&v, &bits, 4);
		return true;
	}
	bool vec3(Vec3 &v) { return f32(v.x) && f32(v.y) && f32(v.z); }
	bool skip(size_t n) {
		if (left() < n) {
			return false;
		}
		pos_ += n;
		return true;
	}

private:
	bool raw(void *dst, size_t n) {
		if (left() < n) {
			return false;
		}
		std::memcpy(dst, data_ + pos_, n);
		pos_ += n;
		return true;
	}

	const uint8_t *data_;
	size_t size_;
	size_t pos_ = 0;
};

bool point_ok(const Vec3 &p) {
	return std::isfinite(p.x) && std::isfinite(p.y) && std::isfinite(p.z) && std::abs(p.x) <= MAX_EXTENT &&
			std::abs(p.z) <= MAX_EXTENT && std::abs(p.y) <= MAX_HEIGHT;
}

bool angle_ok(float a) {
	return std::isfinite(a) && std::abs(a) <= 100.0f;
}

bool gauge_ok(uint16_t g) {
	return g >= MIN_GAUGE_MM && g <= MAX_GAUGE_MM;
}

bool fail(std::string &error, const std::string &what) {
	error = "rail.bin: " + what;
	return false;
}

std::string at(const char *what, size_t i) {
	return std::string(what) + " " + std::to_string(i);
}

// Reads `n` points into `out` (bounded by the caller's running totals: points `total` <=
// `limit`, polyline length `length` <= MAX_TOTAL_LENGTH, every segment <= MAX_SEGMENT).
bool read_points(Reader &r, uint32_t n, size_t &total, size_t limit, double &length, std::vector<Vec3> &out) {
	if (n > limit - total || size_t(n) * 12 > r.left()) {
		return false;
	}
	total += n;
	out.resize(n);
	for (size_t i = 0; i < out.size(); ++i) {
		Vec3 &p = out[i];
		if (!r.vec3(p) || !point_ok(p)) {
			return false;
		}
		if (i > 0) {
			const Vec3 &q = out[i - 1];
			const double d = std::sqrt(double(p.x - q.x) * (p.x - q.x) + double(p.y - q.y) * (p.y - q.y) +
					double(p.z - q.z) * (p.z - q.z));
			length += d;
			if (d > MAX_SEGMENT || length > MAX_TOTAL_LENGTH) {
				return false;
			}
		}
	}
	return true;
}

} // namespace

bool parse(const uint8_t *data, size_t size, RailData &out, std::string &error) {
	out = RailData();
	Reader r(data, size);
	uint32_t version = 0, tracks = 0, switches = 0, crossings = 0, supports = 0, wires = 0;
	if (size < 4 || std::memcmp(data, "OBRL", 4) != 0) {
		return fail(error, "not a rail part (magic OBRL missing)");
	}
	r.skip(4);
	if (!r.u32(version) || !r.u32(tracks) || !r.u32(switches) || !r.u32(crossings) || !r.u32(supports) ||
			!r.u32(wires)) {
		return fail(error, "truncated header");
	}
	if (version != VERSION) {
		return fail(error, "version " + std::to_string(version) + ", expected " + std::to_string(VERSION));
	}
	if (tracks > MAX_TRACKS || switches > MAX_ITEMS || crossings > MAX_ITEMS || supports > MAX_ITEMS ||
			wires > MAX_ITEMS) {
		return fail(error, "too many records");
	}

	size_t points = 0;
	double track_length = 0.0;
	out.tracks.resize(tracks);
	for (size_t i = 0; i < tracks; ++i) {
		Track &t = out.tracks[i];
		uint8_t reserved8;
		uint16_t reserved16;
		uint32_t n;
		if (!r.u8(t.kind) || !r.u8(t.bed) || !r.u8(t.flags) || !r.u8(reserved8) || !r.u16(t.gauge_mm) ||
				!r.u16(reserved16) || !r.u32(n) || !r.u64(t.osm_id) || !r.u64(t.road_osm_id) || !r.f32(t.start_m)) {
			return fail(error, "truncated " + at("track", i));
		}
		if (t.kind >= KIND_COUNT || t.bed >= BED_COUNT || !gauge_ok(t.gauge_mm) || n < 2 ||
				!std::isfinite(t.start_m) || std::abs(t.start_m) > 1e7f) {
			return fail(error, at("track", i) + " has an invalid kind, bed, gauge, point count or start_m");
		}
		if (!read_points(r, n, points, MAX_POINTS, track_length, t.points)) {
			return fail(error, at("track", i) + ": points truncated, out of range, too far apart or above the limits");
		}
	}

	out.switches.resize(switches);
	for (size_t i = 0; i < switches; ++i) {
		Switch &s = out.switches[i];
		if (!r.u8(s.kind) || !r.u8(s.flags) || !r.u16(s.gauge_mm) || !r.skip(4) || !r.u64(s.osm_id) ||
				!r.vec3(s.pos) || !r.f32(s.heading)) {
			return fail(error, "truncated " + at("switch", i));
		}
		if (s.kind > 4 || !gauge_ok(s.gauge_mm) || !point_ok(s.pos) || !angle_ok(s.heading)) {
			return fail(error, at("switch", i) + " is invalid");
		}
	}

	out.crossings.resize(crossings);
	for (size_t i = 0; i < crossings; ++i) {
		Crossing &c = out.crossings[i];
		if (!r.u8(c.kind) || !r.u8(c.flags) || !r.u16(c.gauge_mm) || !r.skip(4) || !r.u64(c.osm_id) ||
				!r.vec3(c.pos) || !r.f32(c.track_heading) || !r.f32(c.road_heading) || !r.f32(c.road_width) ||
				!r.skip(4)) {
			return fail(error, "truncated " + at("crossing", i));
		}
		if (c.kind >= CROSSING_KIND_COUNT || !gauge_ok(c.gauge_mm) || !point_ok(c.pos) || !angle_ok(c.track_heading) ||
				!angle_ok(c.road_heading) || !std::isfinite(c.road_width) || c.road_width < 0.0f ||
				c.road_width > 100.0f) {
			return fail(error, at("crossing", i) + " is invalid");
		}
	}

	out.supports.resize(supports);
	for (size_t i = 0; i < supports; ++i) {
		Support &s = out.supports[i];
		if (!r.u8(s.kind) || !r.u8(s.flags) || !r.skip(2) || !r.u64(s.osm_id) || !r.vec3(s.foot) ||
				!r.f32(s.height) || !r.vec3(s.attach)) {
			return fail(error, "truncated " + at("support", i));
		}
		if (s.kind >= SUPPORT_KIND_COUNT || !point_ok(s.foot) || !point_ok(s.attach) || !std::isfinite(s.height) ||
				s.height < 0.0f || s.height > MAX_SUPPORT_HEIGHT) {
			return fail(error, at("support", i) + " is invalid");
		}
	}

	size_t wire_points = 0;
	double wire_length = 0.0;
	out.wires.resize(wires);
	for (size_t i = 0; i < wires; ++i) {
		Wire &w = out.wires[i];
		uint32_t n;
		if (!r.u8(w.kind) || !r.u8(w.flags) || !r.skip(2) || !r.u32(n) || !r.u64(w.track_osm_id) ||
				!r.f32(w.system_height) || !r.skip(4)) {
			return fail(error, "truncated " + at("wire", i));
		}
		if (w.kind >= WIRE_KIND_COUNT || n < 2 || !std::isfinite(w.system_height) || w.system_height < 0.0f ||
				w.system_height > 5.0f) {
			return fail(error, at("wire", i) + " has an invalid kind, point count or system height");
		}
		if (!read_points(r, n, wire_points, MAX_WIRE_POINTS, wire_length, w.points)) {
			return fail(error, at("wire", i) + ": points truncated, out of range, too far apart or above the limits");
		}
	}
	if (r.left() != 0) {
		return fail(error, std::to_string(r.left()) + " bytes after the last record");
	}
	return true;
}

} // namespace omnia::rail
