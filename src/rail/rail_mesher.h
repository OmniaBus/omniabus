#pragma once
// Render geometry for a tile's tracks, crossings and overhead wires (rail.bin, rail_data.h).
// Pure C++ (no Godot includes), deterministic: the same data always gives the same meshes.
//
// Layers (mesh or instance list per 256 m chunk, named "<layer>_<row>_<col>"):
//   meshes:    rail_ballast (bed 0 with a hidden skirt, bed 4 without), rail_bed_grass,
//              rail_bed_paved (beds 2, 3), rail_rails (rail profile, beds 0 and 4),
//              rail_inset (flush grooved rails: beds 1-3 and level crossings; drawn with a depth
//              bias so they never fight the road), rail_crossing (crossing panels, same bias),
//              rail_wires (camera-facing ribbons: vertex = wire centre, normal = wire direction,
//              uv = (side -1/+1, real radius); the shader widens them to >= 1 px and fades by
//              coverage, so thin wires do not alias)
//   instances: rail_sleepers_concrete, rail_sleepers_wood, rail_boxes (unit cube centred on the
//              origin), rail_poles, rail_arms (unit cylinder along +y, centred, radius 1),
//              rail_signs (crossing sign model, origin at the post foot, faces +z)
// Geometry seams: a track cut at a tile edge ends in a cross-section perpendicular to its last
// segment (the neighbour starts with the same one), sleepers sit at multiples of the sleeper
// spacing in way chainage (start_m), half-open per piece, so they continue across the edge.

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "rail/rail_data.h"

namespace omnia::rail {

constexpr double CHUNK = 256.0; // m, like the terrain chunks
constexpr double SLEEPER_SPACING = 0.6; // m along the track
constexpr double RAIL_HEIGHT = 0.15; // m, rail top to sleeper top
constexpr double HEAD_WIDTH = 0.072; // m, rail head (UIC 60)
constexpr double BALLAST_TOP = -0.2; // m below the rail top, between the sleepers
constexpr double FORMATION = -0.65; // m below the rail top: ballast toe (importer shapes the terrain to it)
constexpr double SKIRT = 1.5; // m the ballast continues below its toe (hides terrain mismatch)
// Grooved rail (embedded track), from the rail's inner edge outwards: guard lip, groove, head.
constexpr double GROOVE_LIP = 0.015, GROOVE = 0.042, GROOVE_HEAD = 0.055;
constexpr double INSET_LIFT = 0.003; // m above the road surface (plus the shader's depth bias)
constexpr double SIMPLIFY_TOLERANCE = 0.02; // m: straight runs are meshed with fewer cross-sections
constexpr double FLUSH_TOLERANCE = 0.003; // m, the same for flush parts on the road surface
constexpr double SIMPLIFY_MAX_SPAN = 60.0; // m between cross-sections at most
constexpr size_t MAX_VERTICES = 3 * 1000 * 1000; // per tile, all layers (Linz Hbf tile: ~0.3 M)
constexpr size_t MAX_INSTANCES = 2 * 1000 * 1000; // per tile, all instance layers
constexpr size_t MAX_CHUNK_ITEMS = 20000; // (layer, chunk) meshes + instance lists per tile
constexpr size_t MAX_MATCH_WORK = 5 * 1000 * 1000; // crossing/sign-to-track tests per tile (Linz worst ~0.13 M)

struct MeshData {
	std::string layer;
	int row = 0, col = 0;
	double cx = 0.0, cz = 0.0; // chunk centre; positions are relative to it
	std::vector<float> pos, nrm, uv;
	std::vector<int32_t> idx;
	size_t vertex_count() const { return pos.size() / 3; }
	std::string name() const;
};

struct InstanceData {
	std::string layer;
	int row = 0, col = 0;
	double cx = 0.0, cz = 0.0;
	// 12 floats per instance, Godot MultiMesh TRANSFORM_3D layout: basis row 0, origin x,
	// basis row 1, origin y, basis row 2, origin z (origin relative to the chunk centre).
	std::vector<float> xf;
	size_t count() const { return xf.size() / 12; }
	std::string name() const;
};

struct RailMeshes {
	std::vector<MeshData> meshes; // sorted by layer, row, col
	std::vector<InstanceData> instances;
	size_t unmatched_crossings = 0; // crossings with no track within reach: panel along their heading
	bool over_budget = false; // a MAX_* budget exceeded: nothing was built
};

// Sleeper length (m) for a gauge: 2.6 m for standard gauge.
double sleeper_length(uint16_t gauge_mm);

// Chainage of every sleeper of a track piece: multiples of SLEEPER_SPACING in [first, last)
// of the piece's chainage (start_m + length along the points).
std::vector<double> sleeper_chainages(const Track &t);

RailMeshes mesh_rail(const RailData &data);

} // namespace omnia::rail
