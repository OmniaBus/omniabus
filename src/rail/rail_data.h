#pragma once
// Railway and tram tracks of a tile: the `rail.bin` part (docs/formats/tile-v0.md, "rail.bin").
// Pure C++ (no Godot includes) so the parser stays unit-testable.

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace omnia::rail {

constexpr uint32_t VERSION = 1; // part_version this parser reads

// Limits: a part above them is refused (bounds what a hostile file makes the game allocate).
constexpr size_t MAX_TRACKS = 65535;
constexpr size_t MAX_ITEMS = 65535; // switches, crossings, supports, wires each
constexpr size_t MAX_POINTS = 1000000; // track points per tile
constexpr size_t MAX_WIRE_POINTS = 1000000; // wire points per tile
constexpr double MAX_EXTENT = 50000.0; // m from the tile origin (x, z)
constexpr double MAX_HEIGHT = 10000.0; // m (y)
constexpr int MIN_GAUGE_MM = 300;
constexpr int MAX_GAUGE_MM = 2000;
constexpr double MAX_SUPPORT_HEIGHT = 20.0; // m
// Geometry the meshers expand per metre (sleepers, droppers) is bounded by these: the importer
// densifies tracks to <= 5 m and spans wires <= ~70 m; Linz Hbf holds < 100 km of track.
constexpr double MAX_SEGMENT = 1000.0; // m between consecutive track or wire points
constexpr double MAX_TOTAL_LENGTH = 500000.0; // m of track, and of wire, per tile

enum Kind : uint8_t { RAIL = 0, LIGHT_RAIL, TRAM, NARROW_GAUGE, SUBWAY, FUNICULAR, KIND_COUNT };
enum Bed : uint8_t { BALLAST = 0, EMBEDDED, GRASS, PAVED, DECK, BED_COUNT };
enum TrackFlag : uint8_t { ELECTRIFIED = 1, TUNNEL = 2, BRIDGE = 4, SERVICE = 8, WOODEN = 16 };
enum SwitchFlag : uint8_t { SWITCH_EMBEDDED = 1, SWITCH_MOTORISED = 2 };
enum CrossingKind : uint8_t { ROAD_CROSSING = 0, PATH_CROSSING, CROSSING_KIND_COUNT };
enum CrossingFlag : uint8_t { FULL_BARRIERS = 1, HALF_BARRIERS = 2, LIGHTS = 4, CROSS_BUCK = 8, BELLS = 16 };
enum SupportKind : uint8_t { MAST = 0, SPAN_POLE, WALL_ANCHOR, CENTRE_POLE, SUPPORT_KIND_COUNT };
enum SupportFlag : uint8_t { SHARED_WITH_LAMP = 1, TROLLEYBUS = 2 };
enum WireKind : uint8_t { CONTACT_WIRE = 0, CATENARY, TROLLEYBUS_PAIR, WIRE_KIND_COUNT };

struct Vec3 {
	float x = 0.0f, y = 0.0f, z = 0.0f;
};

struct Track {
	uint8_t kind = RAIL, bed = BALLAST, flags = 0;
	uint16_t gauge_mm = 1435;
	uint64_t osm_id = 0, road_osm_id = 0;
	float start_m = 0.0f; // distance along the whole OSM way to points[0]
	std::vector<Vec3> points; // centreline at top of rail, tile frame
};

struct Switch {
	uint8_t kind = 0, flags = 0;
	uint16_t gauge_mm = 1435;
	uint64_t osm_id = 0;
	Vec3 pos;
	float heading = 0.0f; // rad about +y, 0 = -z (north)
};

struct Crossing {
	uint8_t kind = ROAD_CROSSING, flags = 0;
	uint16_t gauge_mm = 1435;
	uint64_t osm_id = 0;
	Vec3 pos; // road surface at the track centreline
	float track_heading = 0.0f, road_heading = 0.0f;
	float road_width = 0.0f; // 0 = unknown
};

struct Support {
	uint8_t kind = MAST, flags = 0;
	uint64_t osm_id = 0;
	Vec3 foot; // ground or wall point
	float height = 0.0f; // pole or anchor height above the foot
	Vec3 attach; // contact wire support point
};

struct Wire {
	uint8_t kind = CONTACT_WIRE, flags = 0;
	uint64_t track_osm_id = 0;
	float system_height = 0.0f; // messenger above the contact wire at the supports (catenary)
	std::vector<Vec3> points; // contact wire at consecutive supports
};

struct RailData {
	std::vector<Track> tracks;
	std::vector<Switch> switches;
	std::vector<Crossing> crossings;
	std::vector<Support> supports;
	std::vector<Wire> wires;
};

// Parses a decompressed rail.bin. False with a message in `error` if it is malformed, has
// another version or exceeds a limit; `out` is then unspecified.
bool parse(const uint8_t *data, size_t size, RailData &out, std::string &error);

} // namespace omnia::rail
