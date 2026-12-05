#pragma once
// Water of a tile (format 0.8 part `water.bin`, docs/formats/tile-v0.md): parsing, and meshing of
// water areas (lakes, rivers, ...) and narrow waterways (streams as strips) into 256 m chunks.
// Pure C++ without Godot includes, so it stays unit-testable (scons tests).

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "terrain/terrain_mesher.h"

namespace omnia::water {

enum AreaKind : uint8_t { AREA_LAKE = 0, AREA_POND = 1, AREA_RIVER = 2, AREA_CANAL = 3, AREA_SEA = 4 };
enum LineKind : uint8_t { LINE_RIVER = 0, LINE_STREAM = 1, LINE_CANAL = 2, LINE_DITCH = 3 };
constexpr uint8_t AREA_KINDS = 5;
constexpr uint8_t LINE_KINDS = 4;
constexpr uint8_t FLAG_INTERMITTENT = 1;
constexpr uint8_t FLAG_IN_AREA = 2; // lines: centreline inside an area, only for its flow direction

// Limits of one tile's part (format 0.8); the parser refuses anything above.
// earcut is near-quadratic on convex rings (16k vertices ~0.3 s, 50k ~5.5 s): bounded per area
// and per tile so that a whole tile triangulates in about a second at worst. Real tiles are far
// below (Linz: at most 153 vertices per area, 2572 in all 24 tiles).
constexpr size_t MAX_AREA_VERTICES = 65536; // all rings of all areas
constexpr size_t MAX_VERTICES_PER_AREA = 8192; // all rings of one area
// earcut bridges every hole into the outline (cost ~ holes x vertices): islands are bounded too.
constexpr size_t MAX_RINGS = 1024; // per area (outline + holes)
constexpr size_t MAX_RINGS_TILE = 4096; // all areas of a tile
constexpr size_t MAX_LINE_POINTS = 262144; // all lines
constexpr double MAX_LINE_SEGMENT = 50.0; // m between line points (the importer writes <= 10 m)
constexpr double MAX_EXTENT = 50000.0; // m from the tile origin (x, z)
constexpr double MAX_HEIGHT = 10000.0; // m (y)
constexpr double MAX_WIDTH = 500.0; // m, line width

struct Area {
	uint8_t kind = AREA_LAKE;
	uint8_t flags = 0;
	uint8_t osm_type = 0;
	uint64_t osm_id = 0;
	std::vector<std::vector<float>> rings; // x, y, z per vertex; ring 0 outer, then holes
};

struct Line {
	uint8_t kind = LINE_STREAM;
	uint8_t flags = 0;
	uint8_t osm_type = 0;
	uint64_t osm_id = 0;
	float width = 2.0f; // m
	std::vector<float> points; // x, y, z in flow direction
};

struct WaterData {
	std::vector<Area> areas;
	std::vector<Line> lines;
};

// Parses a decompressed `water.bin`. Returns an empty string on success, else why it failed
// (then `out` is unspecified).
std::string parse(const uint8_t *data, size_t size, WaterData &out);

// The inverse of parse() (fixtures and tests).
std::vector<uint8_t> serialize(const WaterData &data);

// Flow speed (m/s) the game assumes per kind; standing water does not flow.
float area_speed(uint8_t kind);
float line_speed(uint8_t kind);

struct MeshParams {
	double chunk_size = 256.0; // m, chunks aligned to the tile origin
	double cell = 32.0; // m, longest triangle edge of flowing areas (flow resolution), not on the tile edge
	double strip_step = 2.0; // m, longest strip segment (half the finest terrain LOD spacing)
	double lift = 0.05; // m, strips at least this far above the finest terrain mesh
	double flow_reach = 400.0; // m, area vertices farther from every centreline do not flow
	// The tile's quad (format 0.7 `corners`): area edges on it are never split (the neighbour
	// has the same vertices there).
	bool clip = false;
	terrain::ClipQuad quad;
	// Finest terrain mesh, so strips stay above it (null: strips at their given height).
	const terrain::Heightfield *terrain = nullptr;
	terrain::MeshParams terrain_params;
	// > 0: the tile's ground is the constrained ground mesh (ADR 0018) with heightfield samples
	// every `ground_step` samples (every `ground_coarse` on flat ground within ground_tol): strips
	// stay above terrain::ground_ceiling instead of the terrain mesh.
	int ground_step = 0;
	int ground_coarse = 0; // the coarse LOD 0 grid on flat ground (ground::Params::coarse_step)
	double ground_tol = 0.0;
};

// One chunk of water. Positions relative to (centre_x, 0, centre_z), triangles clockwise seen
// from above (Godot's front face), facing up.
// colours per vertex: r, g = flow velocity x, z (m/s) as v / FLOW_SCALE + 0.5; b = 1 for water
// that may freeze (ponds); a = 1 inside, 0 on the banks of strips (fades their edges).
// uvs: strips u across (0..1), v metres along the flow; areas 0.
struct WaterChunk {
	int row = 0; // floor(z / chunk_size), floor(x / chunk_size) of the chunk
	int col = 0;
	bool strip = false; // waterways drawn as strips (else areas)
	double centre_x = 0.0;
	double centre_z = 0.0;
	std::vector<float> positions;
	std::vector<float> colours;
	std::vector<float> uvs;
	std::vector<int32_t> indices;

	size_t vertex_count() const { return positions.size() / 3; }
};

constexpr double FLOW_SCALE = 8.0; // m/s per unit of colour (|v| <= 4 m/s fits 0..1)

struct MeshStats {
	size_t areas_failed = 0; // areas earcut could not triangulate (degenerate rings)
	bool over_budget = false; // the output would exceed MAX_OUTPUT_VERTICES: nothing was meshed
};

constexpr size_t MAX_OUTPUT_VERTICES = 4000000; // per tile, all chunks
// Refinement of one flowing area adds at most this many vertices (a 1.6 km river piece needs a
// few thousand); beyond, it stops and keeps the coarser mesh.
constexpr size_t MAX_REFINE_VERTICES = 65536;
// ... and all flowing areas of a tile together at most this many (keeps hostile tiles with many
// large rivers to well under a second of refinement on the loading thread).
constexpr size_t MAX_REFINE_VERTICES_TILE = 131072;

// Meshes every area and strip (empty if over budget). Deterministic; chunks ordered by kind
// (areas first), row, column.
std::vector<WaterChunk> mesh_water(const WaterData &data, const MeshParams &params, MeshStats *stats = nullptr);

} // namespace omnia::water
