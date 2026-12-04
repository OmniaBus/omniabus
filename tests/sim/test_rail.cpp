// Unit tests for the rail part parser and mesher (src/rail/rail_data.h, src/rail/rail_mesher.h).

#include <algorithm>
#include <chrono>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <string>
#include <vector>

#include "rail/rail_data.h"
#include "rail/rail_mesher.h"

#include "check.h"
#include "suites.h"

using namespace omnia::rail;
using namespace omnia::sim::test;

namespace {

// Writes rail.bin (the layout of docs/formats/tile-v0.md) for the tests.
class Writer {
public:
	std::vector<uint8_t> bytes;

	void u8(uint8_t v) { bytes.push_back(v); }
	void u16(uint16_t v) {
		u8(uint8_t(v));
		u8(uint8_t(v >> 8));
	}
	void u32(uint32_t v) {
		for (int i = 0; i < 4; ++i) {
			u8(uint8_t(v >> (8 * i)));
		}
	}
	void u64(uint64_t v) {
		u32(uint32_t(v));
		u32(uint32_t(v >> 32));
	}
	void f32(float v) {
		uint32_t b;
		std::memcpy(&b, &v, 4);
		u32(b);
	}
	void vec3(const Vec3 &v) {
		f32(v.x);
		f32(v.y);
		f32(v.z);
	}

	static std::vector<uint8_t> encode(const RailData &d, uint32_t version = VERSION) {
		Writer w;
		for (char c : std::string("OBRL")) {
			w.u8(uint8_t(c));
		}
		w.u32(version);
		w.u32(uint32_t(d.tracks.size()));
		w.u32(uint32_t(d.switches.size()));
		w.u32(uint32_t(d.crossings.size()));
		w.u32(uint32_t(d.supports.size()));
		w.u32(uint32_t(d.wires.size()));
		for (const Track &t : d.tracks) {
			w.u8(t.kind);
			w.u8(t.bed);
			w.u8(t.flags);
			w.u8(0);
			w.u16(t.gauge_mm);
			w.u16(0);
			w.u32(uint32_t(t.points.size()));
			w.u64(t.osm_id);
			w.u64(t.road_osm_id);
			w.f32(t.start_m);
			for (const Vec3 &p : t.points) {
				w.vec3(p);
			}
		}
		for (const Switch &s : d.switches) {
			w.u8(s.kind);
			w.u8(s.flags);
			w.u16(s.gauge_mm);
			w.u32(0);
			w.u64(s.osm_id);
			w.vec3(s.pos);
			w.f32(s.heading);
		}
		for (const Crossing &c : d.crossings) {
			w.u8(c.kind);
			w.u8(c.flags);
			w.u16(c.gauge_mm);
			w.u32(0);
			w.u64(c.osm_id);
			w.vec3(c.pos);
			w.f32(c.track_heading);
			w.f32(c.road_heading);
			w.f32(c.road_width);
			w.f32(0.0f);
		}
		for (const Support &s : d.supports) {
			w.u8(s.kind);
			w.u8(s.flags);
			w.u16(0);
			w.u64(s.osm_id);
			w.vec3(s.foot);
			w.f32(s.height);
			w.vec3(s.attach);
		}
		for (const Wire &x : d.wires) {
			w.u8(x.kind);
			w.u8(x.flags);
			w.u16(0);
			w.u32(uint32_t(x.points.size()));
			w.u64(x.track_osm_id);
			w.f32(x.system_height);
			w.f32(0.0f);
			for (const Vec3 &p : x.points) {
				w.vec3(p);
			}
		}
		return w.bytes;
	}
};

// A gently curved standard-gauge track along -z with a slope, `n` points 2 m apart.
Track curved_track(int n, float start_m = 100.0f) {
	Track t;
	t.osm_id = 4001;
	t.start_m = start_m;
	t.flags = ELECTRIFIED;
	for (int i = 0; i < n; ++i) {
		const double a = i * 0.01;
		t.points.push_back({ float(200.0 * (1.0 - std::cos(a))), float(10.0 + 0.02 * i * 5.0),
				float(-200.0 * std::sin(a)) });
	}
	return t;
}

RailData sample() {
	RailData d;
	d.tracks.push_back(curved_track(40));
	Track tram;
	tram.kind = TRAM;
	tram.bed = EMBEDDED;
	tram.gauge_mm = 900;
	tram.osm_id = 4002;
	tram.road_osm_id = 2001;
	tram.flags = ELECTRIFIED;
	for (int i = 0; i <= 20; ++i) {
		tram.points.push_back({ 50.0f + 2.0f * i, 5.0f, 40.0f });
	}
	d.tracks.push_back(tram);
	d.switches.push_back({ 0, SWITCH_MOTORISED, 1435, 5001, { 0.0f, 10.0f, 0.0f }, 0.0f });
	Crossing c;
	c.flags = HALF_BARRIERS | LIGHTS | CROSS_BUCK;
	c.osm_id = 6001;
	c.pos = d.tracks[0].points[20];
	c.track_heading = -0.2f; // the track's own direction there: x = 200 (1 - cos a), z = -200 sin a
	c.road_heading = 1.57f;
	c.road_width = 6.0f;
	d.crossings.push_back(c);
	d.supports.push_back({ MAST, 0, 0, { 4.0f, 10.0f, -30.0f }, 7.0f, { 0.3f, 15.5f, -30.0f } });
	d.supports.push_back({ SPAN_POLE, 0, 0, { 60.0f, 5.0f, 47.0f }, 8.0f, { 60.0f, 11.0f, 40.0f } });
	d.supports.push_back({ WALL_ANCHOR, 0, 0, { 60.0f, 5.0f, 33.0f }, 6.5f, { 60.0f, 11.0f, 40.0f } });
	Wire cat;
	cat.kind = CATENARY;
	cat.track_osm_id = 4001;
	cat.system_height = 1.4f;
	cat.points = { { 0.3f, 15.5f, -30.0f }, { -0.3f, 15.5f, -90.0f } };
	d.wires.push_back(cat);
	Wire trolley;
	trolley.track_osm_id = 4002;
	trolley.points = { { 50.0f, 11.0f, 40.0f }, { 60.0f, 11.0f, 40.0f }, { 90.0f, 11.0f, 40.2f } };
	d.wires.push_back(trolley);
	return d;
}

bool parses(const std::vector<uint8_t> &b, std::string *err = nullptr) {
	RailData d;
	std::string e;
	const bool ok = parse(b.data(), b.size(), d, e);
	if (err) {
		*err = e;
	}
	return ok;
}

const MeshData *find_mesh(const RailMeshes &m, const std::string &layer) {
	for (const MeshData &x : m.meshes) {
		if (x.layer == layer) {
			return &x;
		}
	}
	return nullptr;
}

size_t vertices_of(const RailMeshes &m, const std::string &layer) {
	size_t n = 0;
	for (const MeshData &x : m.meshes) {
		if (x.layer == layer) {
			n += x.vertex_count();
		}
	}
	return n;
}

size_t instances_of(const RailMeshes &m, const std::string &layer) {
	size_t n = 0;
	for (const InstanceData &x : m.instances) {
		if (x.layer == layer) {
			n += x.count();
		}
	}
	return n;
}

void test_parse() {
	std::printf("rail.bin parser\n");
	const RailData d = sample();
	const std::vector<uint8_t> bytes = Writer::encode(d);
	RailData back;
	std::string err;
	check(parse(bytes.data(), bytes.size(), back, err), "sample parses (" + err + ")");
	check(back.tracks.size() == 2 && back.switches.size() == 1 && back.crossings.size() == 1 &&
					back.supports.size() == 3 && back.wires.size() == 2,
			"record counts round-trip");
	check(back.tracks[1].kind == TRAM && back.tracks[1].bed == EMBEDDED && back.tracks[1].gauge_mm == 900 &&
					back.tracks[1].road_osm_id == 2001 && back.tracks[1].points.size() == 21,
			"tram track fields round-trip");
	check(back.tracks[0].start_m == 100.0f && back.tracks[0].points[39].z == d.tracks[0].points[39].z,
			"start_m and points round-trip");
	check(back.crossings[0].flags == d.crossings[0].flags && back.crossings[0].road_width == 6.0f,
			"crossing fields round-trip");
	check(back.supports[1].kind == SPAN_POLE && back.supports[1].height == 8.0f && back.supports[1].attach.y == 11.0f,
			"support fields round-trip");
	check(back.wires[0].kind == CATENARY && back.wires[0].system_height == 1.4f, "wire fields round-trip");

	RailData empty;
	check(parses(Writer::encode(empty)), "a part without records is valid");

	std::vector<uint8_t> b = bytes;
	b[0] = 'X';
	check(!parses(b, &err) && err.find("magic") != std::string::npos, "wrong magic refused");
	check(!parses(Writer::encode(d, 2), &err) && err.find("version") != std::string::npos, "other version refused");
	for (size_t cut : { size_t(3), size_t(20), size_t(40), bytes.size() - 1 }) {
		check(!parses(std::vector<uint8_t>(bytes.begin(), bytes.begin() + long(cut))),
				"truncated at " + std::to_string(cut) + " bytes refused");
	}
	b = bytes;
	b.push_back(0);
	check(!parses(b, &err) && err.find("after the last record") != std::string::npos, "trailing bytes refused");

	RailData bad = d;
	bad.tracks[0].points[3].y = std::numeric_limits<float>::quiet_NaN();
	check(!parses(Writer::encode(bad)), "NaN point refused");
	bad = d;
	bad.tracks[0].points[3].x = 60000.0f;
	check(!parses(Writer::encode(bad)), "point beyond 50 km refused");
	bad = d;
	bad.tracks[0].gauge_mm = 100;
	check(!parses(Writer::encode(bad)), "gauge 100 mm refused");
	bad = d;
	bad.tracks[0].kind = KIND_COUNT;
	check(!parses(Writer::encode(bad)), "unknown track kind refused");
	bad = d;
	bad.tracks[0].bed = BED_COUNT;
	check(!parses(Writer::encode(bad)), "unknown bed refused");
	bad = d;
	bad.tracks[0].points.resize(1);
	check(!parses(Writer::encode(bad)), "track with one point refused");
	bad = d;
	bad.supports[0].height = 50.0f;
	check(!parses(Writer::encode(bad)), "support 50 m high refused");
	bad = d;
	bad.wires[0].kind = WIRE_KIND_COUNT;
	check(!parses(Writer::encode(bad)), "unknown wire kind refused");
	bad = d;
	bad.tracks[0].points[5].x += 1001.0f;
	check(!parses(Writer::encode(bad)), "track points 1 km apart refused (sleepers per metre stay bounded)");
	bad = d;
	bad.wires[1].points[2].x += 1500.0f;
	check(!parses(Writer::encode(bad)), "wire span over 1 km refused (droppers per metre stay bounded)");
	bad = RailData();
	Track zig;
	for (int i = 0; i < 1200; ++i) { // 600 x 2 x 999 m > 500 km of track
		zig.points.push_back({ i % 2 ? 499.0f : -500.0f, 0.0f, 0.0f });
	}
	bad.tracks.push_back(zig);
	check(!parses(Writer::encode(bad), &err), "more than 500 km of track in a tile refused");
	bad = d;
	bad.crossings[0].road_width = -1.0f;
	check(!parses(Writer::encode(bad)), "negative road width refused");

	// A header claiming huge counts without the data must fail before allocating them.
	Writer w;
	for (char c : std::string("OBRL")) {
		w.u8(uint8_t(c));
	}
	w.u32(VERSION);
	w.u32(1);
	w.u32(0);
	w.u32(0);
	w.u32(0);
	w.u32(0);
	w.u8(0);
	w.u8(0);
	w.u8(0);
	w.u8(0);
	w.u16(1435);
	w.u16(0);
	w.u32(0xFFFFFFFFu); // points
	w.u64(1);
	w.u64(0);
	w.f32(0.0f);
	check(!parses(w.bytes), "track claiming 4 G points refused");
	Writer h;
	for (char c : std::string("OBRL")) {
		h.u8(uint8_t(c));
	}
	h.u32(VERSION);
	h.u32(70000);
	for (int i = 0; i < 4; ++i) {
		h.u32(0);
	}
	check(!parses(h.bytes, &err) && err.find("too many") != std::string::npos, "70000 tracks refused");
}

void test_sleepers_across_a_cut() {
	std::printf("sleepers continue across a tile edge\n");
	const Track whole = curved_track(40, 1000.3f);
	const std::vector<double> all = sleeper_chainages(whole);
	// Cut at a point on segment 17 (like the importer at a tile edge): both pieces hold it.
	const Vec3 a = whole.points[17], b = whole.points[18];
	const Vec3 cut = { a.x + 0.37f * (b.x - a.x), a.y + 0.37f * (b.y - a.y), a.z + 0.37f * (b.z - a.z) };
	Track first = whole, second = whole;
	first.points.assign(whole.points.begin(), whole.points.begin() + 18);
	first.points.push_back(cut);
	second.points.assign(whole.points.begin() + 18, whole.points.end());
	second.points.insert(second.points.begin(), cut);
	double len = 0.0;
	for (size_t i = 0; i + 1 < first.points.size(); ++i) {
		const Vec3 &p = first.points[i], &q = first.points[i + 1];
		len += std::sqrt(double(q.x - p.x) * (q.x - p.x) + double(q.y - p.y) * (q.y - p.y) +
				double(q.z - p.z) * (q.z - p.z));
	}
	second.start_m = float(whole.start_m + len); // float32 like in the file
	std::vector<double> joined = sleeper_chainages(first);
	const std::vector<double> rest = sleeper_chainages(second);
	joined.insert(joined.end(), rest.begin(), rest.end());
	check(joined.size() == all.size(), "pieces hold as many sleepers as the whole track (" +
					std::to_string(joined.size()) + " vs " + std::to_string(all.size()) + ")");
	bool same = joined.size() == all.size();
	for (size_t i = 0; same && i < all.size(); ++i) {
		same = std::abs(joined[i] - all[i]) < 1e-6;
	}
	check(same, "same chainages, none twice");
	check(!all.empty() && std::abs(all[1] - all[0] - SLEEPER_SPACING) < 1e-9, "spacing 0.6 m");
	check(std::abs(sleeper_length(1435) - 2.6) < 1e-9, "standard-gauge sleeper 2.6 m");
}

// Positions (in tile coordinates) of the vertices of `layer` with chainage `s` (uv.y).
std::vector<std::array<float, 3>> ring_at(const RailMeshes &m, const std::string &layer, double s) {
	std::vector<std::array<float, 3>> out;
	for (const MeshData &x : m.meshes) {
		if (x.layer != layer) {
			continue;
		}
		for (size_t i = 0; i < x.vertex_count(); ++i) {
			if (std::abs(x.uv[i * 2 + 1] - s) < 1e-3) {
				out.push_back({ float(x.pos[i * 3] + x.cx), x.pos[i * 3 + 1], float(x.pos[i * 3 + 2] + x.cz) });
			}
		}
	}
	std::sort(out.begin(), out.end());
	out.erase(std::unique(out.begin(), out.end()), out.end());
	return out;
}

void test_seams() {
	std::printf("track geometry meets at a cut\n");
	Track whole = curved_track(40, 0.0f);
	const Vec3 a = whole.points[17], b = whole.points[18];
	const Vec3 cut = { a.x + 0.5f * (b.x - a.x), a.y + 0.5f * (b.y - a.y), a.z + 0.5f * (b.z - a.z) };
	Track first = whole, second = whole;
	first.points.assign(whole.points.begin(), whole.points.begin() + 18);
	first.points.push_back(cut);
	second.points.assign(whole.points.begin() + 18, whole.points.end());
	second.points.insert(second.points.begin(), cut);
	RailData d1, d2;
	d1.tracks.push_back(first);
	d2.tracks.push_back(second);
	const RailMeshes m1 = mesh_rail(d1), m2 = mesh_rail(d2);
	double end_s = 0.0;
	for (size_t i = 0; i + 1 < first.points.size(); ++i) {
		const Vec3 &p = first.points[i], &q = first.points[i + 1];
		end_s += std::sqrt(double(q.x - p.x) * (q.x - p.x) + double(q.y - p.y) * (q.y - p.y) +
				double(q.z - p.z) * (q.z - p.z));
	}
	// The second piece's chainage restarts at its own start_m (0 here): compare the end ring of
	// the first with the start ring of the second.
	for (const std::string layer : { "rail_rails", "rail_ballast" }) {
		const auto e = ring_at(m1, layer, end_s), s = ring_at(m2, layer, 0.0);
		bool same = !e.empty() && e.size() == s.size();
		float worst = 0.0f;
		for (size_t i = 0; same && i < e.size(); ++i) {
			for (int k = 0; k < 3; ++k) {
				worst = std::max(worst, std::abs(e[i][k] - s[i][k]));
			}
		}
		check(same && worst < 1e-3f, layer + ": end ring of one piece = start ring of the next (" +
						std::to_string(e.size()) + " vertices, max diff " + std::to_string(worst) + " m)");
	}
}

void test_layers() {
	std::printf("layers per bed\n");
	const RailData d = sample();
	const RailMeshes m = mesh_rail(d);
	check(!m.over_budget && m.unmatched_crossings == 0, "within budget, crossing on its track");
	check(find_mesh(m, "rail_ballast") && find_mesh(m, "rail_rails") && find_mesh(m, "rail_inset") &&
					find_mesh(m, "rail_crossing") && find_mesh(m, "rail_wires"),
			"ballast, rails, inset rails, crossing panels and wires built");
	check(instances_of(m, "rail_sleepers_concrete") > 100, "concrete sleepers on the ballasted track (" +
					std::to_string(instances_of(m, "rail_sleepers_concrete")) + ")");
	check(instances_of(m, "rail_sleepers_wood") == 0, "no wooden sleepers");
	check(instances_of(m, "rail_signs") == 2, "two cross-buck posts at the crossing");
	check(instances_of(m, "rail_poles") == 2, "mast + span pole (wall anchor has none)");
	check(instances_of(m, "rail_boxes") == 1 + 2 + 1, "switch machine, two crossing lights, wall rosette");

	// Embedded tram: inset rails only, flush with the surface.
	RailData tram;
	tram.tracks.push_back(d.tracks[1]);
	const RailMeshes t = mesh_rail(tram);
	check(!find_mesh(t, "rail_rails") && !find_mesh(t, "rail_ballast") && t.instances.empty(),
			"embedded track: no profile rails, ballast or sleepers");
	const MeshData *inset = find_mesh(t, "rail_inset");
	bool flush = inset != nullptr;
	float min_x = 1e9f, max_x = -1e9f;
	for (size_t i = 0; inset && i < inset->vertex_count(); ++i) {
		flush = flush && std::abs(inset->pos[i * 3 + 1] - (5.0f + float(INSET_LIFT))) < 1e-5f;
	}
	for (size_t i = 0; inset && i < inset->vertex_count(); ++i) {
		const float z = float(inset->pos[i * 3 + 2] + inset->cz);
		min_x = std::min(min_x, z);
		max_x = std::max(max_x, z);
	}
	check(flush, "inset rails lie 3 mm above the road surface");
	// Track along +x at z = 40: rails span 40 -+ (0.45 + 0.055) m.
	check(std::abs(min_x - (40.0f - 0.505f)) < 1e-3f && std::abs(max_x - (40.0f + 0.505f)) < 1e-3f,
			"grooved rails at the 900 mm gauge");

	RailData grass;
	grass.tracks.push_back(d.tracks[1]);
	grass.tracks[0].bed = GRASS;
	grass.tracks[0].flags |= WOODEN;
	const RailMeshes g = mesh_rail(grass);
	check(find_mesh(g, "rail_bed_grass") && find_mesh(g, "rail_inset") && !find_mesh(g, "rail_bed_paved"),
			"grass track: grass bed + inset rails");

	RailData deck;
	deck.tracks.push_back(d.tracks[0]);
	deck.tracks[0].bed = DECK;
	deck.tracks[0].flags |= WOODEN;
	const RailMeshes k = mesh_rail(deck);
	float lowest = 1e9f;
	for (const MeshData &x : k.meshes) {
		if (x.layer == "rail_ballast") {
			for (size_t i = 0; i < x.vertex_count(); ++i) {
				lowest = std::min(lowest, x.pos[i * 3 + 1]);
			}
		}
	}
	check(lowest > 10.0f + float(FORMATION) - 0.01f, "deck: ballast trough without the skirt");
	check(instances_of(k, "rail_sleepers_wood") > 100 && instances_of(k, "rail_sleepers_concrete") == 0,
			"wooden sleepers on the deck");
}

void test_review_round1_cases() {
	std::printf("skirt, paved bed, exact ends, chunk budget\n");
	const RailData d = sample();
	// Bed 0: the ballast skirt reaches FORMATION - SKIRT below the rail top.
	RailData ballast;
	ballast.tracks.push_back(d.tracks[0]);
	const RailMeshes bm = mesh_rail(ballast);
	float lowest = 1e9f;
	for (const MeshData &x : bm.meshes) {
		for (size_t i = 0; x.layer == "rail_ballast" && i < x.vertex_count(); ++i) {
			lowest = std::min(lowest, x.pos[i * 3 + 1]);
		}
	}
	check(std::abs(lowest - float(10.0 + FORMATION - SKIRT)) < 1e-3f, "bed 0: ballast skirt below the toe");

	RailData paved;
	paved.tracks.push_back(d.tracks[1]);
	paved.tracks[0].bed = PAVED;
	const RailMeshes pm = mesh_rail(paved);
	check(find_mesh(pm, "rail_bed_paved") && find_mesh(pm, "rail_inset") && !find_mesh(pm, "rail_ballast"),
			"bed 3: paved bed + inset rails, no ballast");

	// A cut point 0.5 mm after a bend vertex: the piece still ends exactly on the cut point,
	// square to the segment the neighbour starts with.
	Track bend;
	bend.points = { { 0.0f, 0.0f, 0.0f }, { 0.0f, 0.0f, -10.0f }, { 5.0f, 0.0f, -15.0f }, { 5.0004f, 0.0f, -15.0003f } };
	RailData e;
	e.tracks.push_back(bend);
	const RailMeshes em = mesh_rail(e);
	// Centroid of the rail ring at the end chainage (both rails are symmetric about the centreline).
	const double end_s = 10.0 + std::sqrt(50.0) + 0.0005; // incl. the dropped 0.5 mm
	double cx = 0.0, cz = 0.0;
	int n = 0;
	for (const MeshData &x : em.meshes) {
		for (size_t i = 0; x.layer == "rail_rails" && i < x.vertex_count(); ++i) {
			if (std::abs(x.uv[i * 2 + 1] - end_s) < 1e-3) {
				cx += x.pos[i * 3] + x.cx;
				cz += x.pos[i * 3 + 2] + x.cz;
				++n;
			}
		}
	}
	const bool exact = n > 0 && std::abs(cx / n - 5.0004) < 2e-4 && std::abs(cz / n + 15.0003) < 2e-4;
	check(exact, "near-duplicate end point: the exact cut point is kept");

	// Track points scattered over many chunks stop at the chunk budget.
	RailData spread;
	for (int i = 0; i < 30000; ++i) {
		Track t;
		const float x = -45000.0f + 300.0f * float(i % 300), z = -45000.0f + 300.0f * float(i / 300);
		t.points = { { x, 0.0f, z }, { x + 1.0f, 0.0f, z } };
		t.bed = EMBEDDED;
		spread.tracks.push_back(t);
	}
	const RailMeshes sm = mesh_rail(spread);
	check(sm.over_budget, "more (layer, chunk) items than MAX_CHUNK_ITEMS refused");
}

void test_crossing_cuts_rails() {
	std::printf("level crossing\n");
	const RailData d = sample();
	const RailMeshes m = mesh_rail(d);
	RailData plain = d;
	plain.crossings.clear();
	const RailMeshes p = mesh_rail(plain);
	const size_t with = instances_of(m, "rail_sleepers_concrete"), without = instances_of(p, "rail_sleepers_concrete");
	check(with < without && without - with > 5, "no sleepers under the crossing panels (" + std::to_string(with) +
					" vs " + std::to_string(without) + ")");
	// No profile-rail vertex inside the crossing (chainage 100 + 20 * 2 m = 140 m -+ ~3.5 m).
	bool clear = true;
	for (const MeshData &x : m.meshes) {
		if (x.layer != "rail_rails") {
			continue;
		}
		for (size_t i = 0; i < x.vertex_count(); ++i) {
			const float s = x.uv[i * 2 + 1];
			clear = clear && !(s > 137.0f && s < 143.0f);
		}
	}
	check(clear, "profile rails stop at the crossing panels (flush inset rails there)");

	// Crossing signs stand beside the road, clear of the track, for any crossing angle.
	for (const float road : { 1.57f, 0.6f, -0.9f, 2.9f }) {
		RailData x = d;
		x.crossings[0].road_heading = road;
		const RailMeshes xm = mesh_rail(x);
		size_t posts = 0;
		bool clear_of_track = true;
		for (const InstanceData &i : xm.instances) {
			if (i.layer != "rail_signs") {
				continue;
			}
			for (size_t k = 0; k < i.count(); ++k) {
				++posts;
				const double px = i.xf[k * 12 + 3] + i.cx, pz = i.xf[k * 12 + 11] + i.cz;
				double nearest = 1e30; // to every track's polyline
				for (const Track &t : x.tracks) {
					for (size_t j = 0; j + 1 < t.points.size(); ++j) {
						const double ax = t.points[j].x, az = t.points[j].z;
						const double dx = t.points[j + 1].x - ax, dz = t.points[j + 1].z - az;
						const double l2 = dx * dx + dz * dz;
						const double u = l2 > 0.0 ? std::clamp(((px - ax) * dx + (pz - az) * dz) / l2, 0.0, 1.0) : 0.0;
						nearest = std::min(nearest, std::hypot(ax + u * dx - px, az + u * dz - pz));
					}
				}
				clear_of_track = clear_of_track && nearest >= 2.2 - 1e-3; // POST_CLEARANCE
			}
		}
		clear_of_track = clear_of_track && posts >= 1 && posts <= 2;
		check(clear_of_track, "crossing signs >= 2.2 m from the track (road heading " + std::to_string(road) + ")");
	}

	// The way split at the crossing (ballast / short embedded piece / ballast, one osm_id): the
	// panel interval also cuts the neighbouring pieces' profile rails and sleepers.
	{
		RailData split = d;
		Track whole = split.tracks[0];
		split.tracks.erase(split.tracks.begin());
		double s0 = whole.start_m;
		const int cuts[] = { 0, 19, 21, 39 };
		for (int k = 0; k < 3; ++k) {
			Track piece = whole;
			piece.points.assign(whole.points.begin() + cuts[k], whole.points.begin() + cuts[k + 1] + 1);
			piece.start_m = float(s0);
			piece.bed = k == 1 ? EMBEDDED : BALLAST;
			for (size_t i = 0; i + 1 < piece.points.size(); ++i) {
				const Vec3 &a = piece.points[i], &b = piece.points[i + 1];
				s0 += std::sqrt(double(b.x - a.x) * (b.x - a.x) + double(b.y - a.y) * (b.y - a.y) +
						double(b.z - a.z) * (b.z - a.z));
			}
			split.tracks.push_back(piece);
		}
		const RailMeshes sp = mesh_rail(split);
		bool cut = true;
		for (const MeshData &x : sp.meshes) {
			for (size_t i = 0; x.layer == "rail_rails" && i < x.vertex_count(); ++i) {
				const float s = x.uv[i * 2 + 1];
				cut = cut && !(s > 137.0f && s < 143.0f);
			}
		}
		check(cut, "crossing on a split way: neighbouring pieces' rails stop at the panels too");
	}

	// Double track: two parallel records of one way (tracks=2), each with its own crossing of a
	// road along x. Each panel interval stays on its own record; posts stand clear of both
	// tracks and are drawn once per road side.
	{
		RailData two;
		for (int k = 0; k < 2; ++k) {
			Track t;
			t.osm_id = 9001;
			t.start_m = k == 0 ? 0.0f : 3.0f; // offset records: their own chainage
			for (int i = 0; i <= 40; ++i) {
				t.points.push_back({ 4.0f * k, 0.0f, 40.0f - 2.0f * i });
			}
			two.tracks.push_back(t);
			Crossing c;
			c.flags = CROSS_BUCK | HALF_BARRIERS;
			c.pos = { 4.0f * k, 0.0f, 0.0f };
			c.track_heading = 0.0f;
			c.road_heading = -1.5707963f; // road along +x
			c.road_width = 6.0f;
			two.crossings.push_back(c);
		}
		const RailMeshes tm = mesh_rail(two);
		bool own = true;
		for (const MeshData &x : tm.meshes) {
			for (size_t i = 0; x.layer == "rail_rails" && i < x.vertex_count(); ++i) {
				const double vz = x.pos[i * 3 + 2] + x.cz;
				own = own && std::abs(vz) > 3.0; // panels: |z| <= 3.5 m on both tracks
			}
		}
		check(own && tm.unmatched_crossings == 0, "double track: each record keeps its own panel, rails cut at the road");
		size_t posts = 0;
		bool clear = true;
		for (const InstanceData &i : tm.instances) {
			for (size_t k = 0; i.layer == "rail_signs" && k < i.count(); ++k) {
				const double px = i.xf[k * 12 + 3] + i.cx;
				clear = clear && std::abs(px) >= 2.2 - 1e-3 && std::abs(px - 4.0) >= 2.2 - 1e-3;
				++posts;
			}
		}
		check(clear && posts == 2, "double track: 2 posts (" + std::to_string(posts) + "), clear of both tracks");
	}

	// A tram along the road centreline does not take the crossing of the railway across it.
	{
		RailData cross = d;
		Track along_road;
		along_road.kind = TRAM;
		along_road.bed = EMBEDDED;
		along_road.gauge_mm = 900;
		const Vec3 cp = cross.crossings[0].pos;
		const double rh = cross.crossings[0].road_heading;
		for (int i = -10; i <= 10; ++i) {
			along_road.points.push_back({ float(cp.x - std::sin(rh) * i), cp.y, float(cp.z - std::cos(rh) * i) });
		}
		cross.tracks.insert(cross.tracks.begin(), along_road); // index 0 would win a tie
		const RailMeshes cm = mesh_rail(cross);
		bool railway_cut = true;
		for (const MeshData &x : cm.meshes) {
			for (size_t i = 0; x.layer == "rail_rails" && i < x.vertex_count(); ++i) {
				const float sv = x.uv[i * 2 + 1];
				railway_cut = railway_cut && !(sv > 137.0f && sv < 143.0f);
			}
		}
		check(railway_cut, "crossing matched by heading: the railway, not the tram along the road");
	}

	// Two different ways meeting at the crossing node, and a closed way whose closing node is the
	// crossing: both sides of the node are cut.
	{
		auto rail_verts_near = [](const RailMeshes &m, double radius) {
			size_t n = 0;
			for (const MeshData &x : m.meshes) {
				for (size_t i = 0; x.layer == "rail_rails" && i < x.vertex_count(); ++i) {
					n += std::abs(x.pos[i * 3 + 2] + x.cz) < radius && std::abs(x.pos[i * 3] + x.cx) < 5.0 ? 1 : 0;
				}
			}
			return n;
		};
		Crossing c;
		c.pos = { 0.0f, 0.0f, 0.0f };
		c.road_heading = -1.5707963f; // road along x, track along z
		c.road_width = 6.0f;
		RailData twoways;
		for (int k = 0; k < 2; ++k) {
			Track t;
			t.osm_id = 9100 + k;
			for (int i = 0; i <= 20; ++i) {
				t.points.push_back({ 0.0f, 0.0f, (k == 0 ? -40.0f : 0.0f) + 2.0f * i });
			}
			twoways.tracks.push_back(t);
		}
		twoways.crossings.push_back(c);
		const RailMeshes tw = mesh_rail(twoways);
		check(!tw.over_budget && rail_verts_near(tw, 3.0) == 0 && rail_verts_near(tw, 40.0) > 0 &&
						tw.unmatched_crossings == 0,
				"crossing on the node of two ways: both ways' rails stop at the panels");
		RailData loop;
		Track ring;
		ring.osm_id = 9200;
		for (int i = 0; i <= 64; ++i) { // closed: last point = first point, on the crossing
			const double a = 2.0 * 3.14159265358979 * i / 64;
			ring.points.push_back({ float(-30.0 + 30.0 * std::cos(a)), 0.0f, float(-30.0 * std::sin(a)) });
		}
		loop.tracks.push_back(ring);
		loop.crossings.push_back(c);
		const RailMeshes lm = mesh_rail(loop);
		check(!lm.over_budget && lm.unmatched_crossings == 0 && rail_verts_near(lm, 2.5) == 0 &&
						rail_verts_near(lm, 30.0) > 0,
				"closed way: both sides of its closing node are cut");

		// A tight curve (R 20 m) through a skewed 10 m road: rails stay cut over the whole panel.
		RailData curve;
		Track bend;
		bend.osm_id = 9300;
		for (int i = -30; i <= 30; ++i) {
			const double a = i * 0.05; // 1 m steps on R = 20 m, through (0, 0) heading -z
			bend.points.push_back({ float(20.0 * (1.0 - std::cos(a))), 0.0f, float(-20.0 * std::sin(a)) });
		}
		curve.tracks.push_back(bend);
		Crossing skew = c;
		skew.road_heading = -0.7853982f; // 45 degrees to the track
		skew.road_width = 10.0f;
		curve.crossings.push_back(skew);
		const RailMeshes cm = mesh_rail(curve);
		size_t inside = 0, total = 0;
		for (const MeshData &x : cm.meshes) {
			for (size_t i = 0; x.layer == "rail_rails" && i < x.vertex_count(); ++i) {
				const double sv = x.uv[i * 2 + 1];
				inside += std::abs(sv - 30.0) < 7.0 ? 1 : 0; // start_m 0, crossing at chainage 30
				++total;
			}
		}
		check(total > 0 && inside == 0, "tight curve: the panel cuts the rails over its whole length");

		// A sloped track 6 m below the crossing (in a cutting) is not cut, a steep one at it is.
		RailData below;
		Track deep;
		for (int i = 0; i <= 2; ++i) {
			deep.points.push_back({ 0.0f, -6.0f + 5.0f * float(i == 0), -20.0f + 20.0f * float(i) });
		}
		below.tracks.push_back(deep);
		below.crossings.push_back(c);
		check(mesh_rail(below).unmatched_crossings == 1, "track 6 m below the crossing is not cut");
	}

	RailData lone;
	Crossing c = d.crossings[0];
	c.pos = { 500.0f, 0.0f, 500.0f };
	lone.crossings.push_back(c);
	const RailMeshes l = mesh_rail(lone);
	check(l.unmatched_crossings == 1 && find_mesh(l, "rail_crossing"), "crossing without a track: panel only");
}

void test_winding_and_normals() {
	std::printf("winding (clockwise from the front) and normals\n");
	const RailMeshes m = mesh_rail(sample());
	size_t bad = 0, total = 0;
	for (const MeshData &x : m.meshes) {
		if (x.layer == "rail_wires") {
			continue; // camera-facing, drawn double-sided
		}
		for (size_t t = 0; t < x.idx.size(); t += 3) {
			float p[3][3];
			for (int k = 0; k < 3; ++k) {
				std::memcpy(p[k], &x.pos[size_t(x.idx[t + k]) * 3], sizeof(p[k]));
			}
			const float u[3] = { p[1][0] - p[0][0], p[1][1] - p[0][1], p[1][2] - p[0][2] };
			const float v[3] = { p[2][0] - p[0][0], p[2][1] - p[0][1], p[2][2] - p[0][2] };
			const float c[3] = { u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0] };
			const float *n = &x.nrm[size_t(x.idx[t]) * 3];
			const float area = std::sqrt(c[0] * c[0] + c[1] * c[1] + c[2] * c[2]);
			if (area < 1e-9f) {
				continue;
			}
			++total;
			// Clockwise seen from the front: the right-handed cross product points away from it.
			if (c[0] * n[0] + c[1] * n[1] + c[2] * n[2] > 0.0f) {
				++bad;
			}
		}
	}
	check(total > 500 && bad == 0, "all " + std::to_string(total) + " triangles face their normal (" +
					std::to_string(bad) + " wrong)");
	bool rotations = true;
	for (const InstanceData &x : m.instances) {
		for (size_t i = 0; i < x.count(); ++i) {
			const float *f = &x.xf[i * 12];
			// basis columns: (f0, f4, f8), (f1, f5, f9), (f2, f6, f10)
			const double det = f[0] * (double(f[5]) * f[10] - double(f[9]) * f[6]) -
					f[1] * (double(f[4]) * f[10] - double(f[8]) * f[6]) + f[2] * (double(f[4]) * f[9] - double(f[8]) * f[5]);
			rotations = rotations && det > 0.0;
		}
	}
	check(rotations, "instance bases are not mirrored (back faces would show)");
}

void test_wires() {
	std::printf("overhead wires\n");
	RailData d;
	Wire cat;
	cat.kind = CATENARY;
	cat.system_height = 1.4f;
	cat.points = { { 0.0f, 6.0f, 0.0f }, { 0.0f, 6.0f, -60.0f } };
	d.wires.push_back(cat);
	const RailMeshes m = mesh_rail(d);
	const MeshData *w = find_mesh(m, "rail_wires");
	float lowest_messenger = 1e9f, highest = -1e9f, min_radius = 1e9f;
	for (size_t i = 0; w && i < w->vertex_count(); ++i) {
		const float y = w->pos[i * 3 + 1], r = w->uv[i * 2 + 1];
		if (std::abs(r - 0.0045f) < 1e-6f) {
			lowest_messenger = std::min(lowest_messenger, y);
		}
		highest = std::max(highest, y);
		min_radius = std::min(min_radius, r);
	}
	check(w != nullptr, "catenary meshed");
	check(std::abs(highest - 7.4f) < 1e-4f, "messenger at system height above the supports");
	check(lowest_messenger > 6.0f + 0.25f * 1.4f - 1e-4f && lowest_messenger < 7.4f - 0.5f,
			"messenger sags but stays above the contact wire (" + std::to_string(lowest_messenger) + ")");
	check(min_radius > 0.0f, "every ribbon vertex carries its real radius");
	check(w && w->vertex_count() % 2 == 0, "two vertices per wire point");

	RailData t;
	Wire trolley;
	trolley.points = { { 0.0f, 6.0f, 0.0f }, { 30.0f, 6.0f, 0.0f } };
	t.wires.push_back(trolley);
	const RailMeshes tm = mesh_rail(t);
	const MeshData *tw = find_mesh(tm, "rail_wires");
	float low = 1e9f;
	for (size_t i = 0; tw && i < tw->vertex_count(); ++i) {
		low = std::min(low, tw->pos[i * 3 + 1]);
	}
	check(tw && low < 6.0f && low > 5.85f, "tram trolley wire sags a few cm over 30 m");
	t.wires[0].kind = TROLLEYBUS_PAIR;
	const RailMeshes pm = mesh_rail(t);
	check(tw && vertices_of(pm, "rail_wires") == 2 * tw->vertex_count(), "trolleybus pair: two wires");
}

void test_determinism_and_budget() {
	std::printf("determinism and budget\n");
	const RailMeshes a = mesh_rail(sample()), b = mesh_rail(sample());
	bool same = a.meshes.size() == b.meshes.size() && a.instances.size() == b.instances.size();
	for (size_t i = 0; same && i < a.meshes.size(); ++i) {
		same = a.meshes[i].pos == b.meshes[i].pos && a.meshes[i].idx == b.meshes[i].idx &&
				a.meshes[i].name() == b.meshes[i].name();
	}
	for (size_t i = 0; same && i < a.instances.size(); ++i) {
		same = a.instances[i].xf == b.instances[i].xf;
	}
	check(same, "same data, same meshes");
	bool sorted = true;
	for (size_t i = 1; i < a.meshes.size(); ++i) {
		sorted = sorted && a.meshes[i - 1].name() != a.meshes[i].name();
	}
	check(sorted, "one mesh per layer and chunk");

	// A straight, evenly sloped track densified to 5 m needs few cross-sections; a curve keeps them.
	RailData straight;
	Track st;
	for (int i = 0; i <= 100; ++i) {
		st.points.push_back({ 0.0f, 0.01f * i, -5.0f * i });
	}
	straight.tracks.push_back(st);
	const size_t few = vertices_of(mesh_rail(straight), "rail_rails");
	RailData bent;
	bent.tracks.push_back(curved_track(101));
	const size_t many = vertices_of(mesh_rail(bent), "rail_rails");
	check(few > 0 && few * 3 < many, "straight track meshed with fewer cross-sections (" + std::to_string(few) +
					" vs " + std::to_string(many) + " vertices on a curve)");

	// Many crossings away from every track: matching skips them by bounding box, stays fast.
	RailData far = sample();
	for (int i = 0; i < 20000; ++i) {
		Crossing c = far.crossings[0];
		c.pos = { 3000.0f + float(i % 100), 0.0f, 3000.0f + float(i / 100) };
		far.crossings.push_back(c);
	}
	const auto t0 = std::chrono::steady_clock::now();
	const RailMeshes fm = mesh_rail(far);
	const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	check(fm.unmatched_crossings == 20000 && ms < 5000.0,
			"20000 crossings off the tracks: unmatched, meshed in " + std::to_string(int(ms)) + " ms");

	// Sleepers count against the instance budget while they are placed.
	RailData sleepers;
	Track longest;
	for (int i = 0; i <= 2000; ++i) {
		longest.points.push_back({ 0.0f, 0.0f, -999.0f * float(i % 2) });
	}
	sleepers.tracks.push_back(longest); // 2000 km would be 3.3 M sleepers (the parser stops it at 500 km)
	const RailMeshes sm = mesh_rail(sleepers);
	check(sm.over_budget && sm.instances.empty(), "instance budget stops absurd sleeper counts");

	RailData big;
	Track t = curved_track(2, 0.0f);
	t.points.clear();
	for (int i = 0; i < 200000; ++i) {
		t.points.push_back({ float((i % 2) * 0.5), 0.0f, -float(i) * 0.2f });
	}
	for (int k = 0; k < 4; ++k) {
		big.tracks.push_back(t);
	}
	const RailMeshes over = mesh_rail(big);
	check(over.over_budget && over.meshes.empty() && over.instances.empty(), "vertex budget refuses absurd parts");
}

} // namespace

void run_rail_tests() {
	test_parse();
	test_sleepers_across_a_cut();
	test_seams();
	test_layers();
	test_review_round1_cases();
	test_crossing_cuts_rails();
	test_winding_and_normals();
	test_wires();
	test_determinism_and_budget();
}
