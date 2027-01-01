#pragma once
// Constrained ground surface of a tile (ADR 0018 stage 2, optional part `ground.bin`,
// docs/formats/tile-v0.md "ground.bin"): decoding and the mesher. The importer decides a planar
// arrangement of faces covering the tile quad (roads, sidewalks, paths with decided heights,
// terrain classes following the heightfield, tunnel-portal holes); the game triangulates every
// face with a constrained Delaunay triangulation (vendored artem-ogre/CDT), adds the heightfield
// samples of the LOD step inside terrain faces, closes height steps between faces with vertical
// walls (kerbs) and returns render surfaces per 256 m chunk and LOD plus the LOD 0 triangles as
// collision.
// Pure C++ without Godot includes, so it stays unit-testable (scons tests).

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "terrain/terrain_mesher.h"

namespace omnia::ground {

// Sign of a * b - c * d, exact for factors up to 2^33 although the products need more than 64
// bits. (No compiler-specific 128-bit type: MSVC has none.)
inline int compare_products(int64_t a, int64_t b, int64_t c, int64_t d) {
	// a = high * 2^16 + low with 0 <= low < 2^16, c alike: the two halves of the difference fit.
	const auto floor16 = [](int64_t v) { return (v - (v & 0xffff)) / 65536; };
	const int64_t low = (a & 0xffff) * b - (c & 0xffff) * d;
	const int64_t high = floor16(a) * b - floor16(c) * d + floor16(low);
	return high != 0 ? (high > 0 ? 1 : -1) : ((low & 0xffff) != 0 ? 1 : 0);
}

constexpr uint32_t PART_VERSION = 1;
constexpr int32_t HEIGHTFIELD = INT32_MIN; // height sentinel: the vertex follows the heightfield
constexpr double QUANT = 1e-3; // m per unit of coordinates and heights (millimetres)
constexpr double EPS_Y = 1e-3; // m: faces closer than this at a shared vertex meet without a wall

// How a face class is meshed.
enum class Role : uint8_t {
	TERRAIN, // heightfield samples inside, ring edges follow the terrain (unless shared with a decided face)
	DECIDED, // ring vertices only, heights linear inside (roads, sidewalks, paths)
	HOLE, // not meshed (tunnel portals)
};

// Render surface a face goes to (one mesh per chunk, LOD and kind).
enum Kind : uint8_t {
	KIND_TERRAIN = 0, // ground-cover colours, lit_surface grass
	KIND_ROAD = 1, // asphalt
	KIND_SIDEWALK = 2, // paving
	KIND_WALL = 3, // kerbs and other steps between faces
	KIND_COUNT = 4,
};

struct ClassInfo {
	Role role = Role::TERRAIN;
	Kind kind = KIND_TERRAIN;
};

// The game's look of the class names the importer writes (tile.json ground.classes). Unknown
// names are terrain (a newer importer's class still gets a closed, drawable ground).
ClassInfo class_info(const std::string &name);

struct Face {
	uint8_t cls = 0;
	std::vector<uint32_t> ring_start; // offsets into idx / h, one per ring plus the end
	std::vector<uint32_t> idx; // vertex indices of all rings
	std::vector<int32_t> h; // mm per ring vertex, or HEIGHTFIELD

	size_t rings() const { return ring_start.size() - 1; }
};

struct Part {
	std::vector<int32_t> xz; // mm, tile frame, two per vertex
	std::vector<Face> faces;

	size_t vertex_count() const { return xz.size() / 2; }
};

// Parses a decompressed `ground.bin` v1. Every count is checked against the bytes left; a bad
// magic or version, a class >= classes.size(), a face without rings, a ring with fewer than 3
// vertices, an index >= the vertex count, an outer ring without positive or a hole without
// negative x/z area, a HEIGHTFIELD height on a DECIDED face, a coordinate
// or trailing bytes refuse the whole part (false, `error` says why).
bool decode(const uint8_t *data, size_t size, const std::vector<ClassInfo> &classes, Part &out, std::string &error);

struct Params {
	double chunk_size = 256.0; // m, faces never cross the lines x, z = k * chunk_size
	int lods = 3;
	std::array<int, 3> lod_step = { 3, 10, 40 }; // heightfield samples between Steiner points (4.8 / 16 / 64 m at 1.6 m)
	std::array<double, 3> skirt_depth = { 2.0, 6.0, 15.0 }; // m below tile-edge rings (neighbours without the part)
	int lit_lods = 2; // LODs below this get the street-light glow in the colour alpha
	int wall_lods = 1; // LODs below this get the walls
	int own_lods = 2; // LODs below this mesh every face; from this LOD on a chunk is its outline filled with samples
	double steiner_margin = 0.1; // of the LOD step: samples closer to a ring edge are left out (no slivers)
	// From this LOD on, ring chains (runs of edges between the same faces) are simplified
	// (Douglas-Peucker within simplify_xz across and simplify_y in height; tile edges, junctions
	// and anything that would make two outlines cross keep every vertex).
	int simplify_from = 1;
	double simplify_xz = 0.25; // m
	double simplify_y = 0.05; // m
	// Bounds of the crossing check on untrusted data: a 32 m cell with more simplified segments
	// keeps its chains whole; beyond this many pair tests (all rounds) nothing is simplified.
	size_t simplify_max_cell = 4096;
	size_t simplify_max_tests = size_t(64) * 1000 * 1000;
	// LOD 0 on flat ground: a sample off the coarse grid (every coarse_step samples) farther than
	// coarse_near from the face's rings is left out where it lies within coarse_tol of the coarse
	// grid's bilinear height. coarse_step <= lod_step[0] keeps every sample.
	int coarse_step = 6;
	double coarse_near = 10.0; // m
	double coarse_tol = 0.05; // m
	// The tile quad (tile.json corners NW, NE, SE, SW) and which of its sides (bit k: corner k to
	// k + 1) meet a neighbour with its own ground part: tile-edge rings there get no skirt at LOD 0.
	bool has_quad = false;
	std::array<std::array<double, 2>, 4> quad = {};
	uint8_t seamless = 0;
};

// Upper bound of the points mesh_ground() creates at LOD 0 (ring vertices, edge splits at the grid
// lines, heightfield samples); a tile is ~0.2-0.4 M.
constexpr size_t MAX_POINTS = 8 * 1000 * 1000;
constexpr double EXTENT_MARGIN = 16.0; // m around the heightfield a vertex may lie

// Whether the part fits the heightfield: every vertex within EXTENT_MARGIN of it and the LOD 0
// point estimate within MAX_POINTS (a hostile part cannot make the mesher split long edges into
// millions of points). Call before mesh_ground(); false with `error`.
bool check(const Part &part, const terrain::Heightfield &hf, const Params &params, std::string &error);

// One render surface: positions relative to the chunk centre; triangles clockwise seen from
// their front (Godot's convention).
struct Surface {
	std::vector<float> positions; // x, y, z
	std::vector<float> normals; // x, y, z
	std::vector<float> colours; // r, g, b, a (a = street-light glow)
	std::vector<int32_t> indices;

	size_t vertex_count() const { return positions.size() / 3; }
	size_t triangle_count() const { return indices.size() / 3; }
};

struct Chunk {
	int row = 0; // floor(z / chunk_size) of the tile frame (may be negative)
	int col = 0; // floor(x / chunk_size)
	int lod = 0;
	double centre_x = 0.0;
	double centre_z = 0.0;
	std::array<Surface, KIND_COUNT> surfaces;
	std::vector<float> collision; // LOD 0 only: x, y, z per triangle corner (no skirts), relative to the centre
	bool failed = false; // a face or the outline of this chunk failed to triangulate (a hole)
};

struct Stats {
	size_t faces = 0; // meshed faces (all LODs count once)
	size_t faces_failed = 0; // face triangulations that failed at any LOD (e.g. crossing ring edges): a hole
	size_t steiner = 0; // heightfield samples added (LOD 0)
	size_t walls = 0; // wall quads (LOD 0)
	size_t nonmanifold_edges = 0; // edges used by more than two face rings
	size_t boundary_edges = 0; // edges used once (the tile quad: they get skirts)
	size_t step_mismatches = 0; // terrain-terrain edges whose ends differ (no wall; should be 0)
	bool aborted = false; // out of memory or no threads: no chunks at all
	size_t outlines_failed = 0; // coarse-LOD chunk outlines the CDT could not triangulate (chunk left empty)
	size_t triangles[3] = { 0, 0, 0 }; // per LOD, all surfaces incl. walls and skirts
	double ms[3] = { 0.0, 0.0, 0.0 }; // CPU time per LOD summed over the chunk jobs
	size_t simplified_removed = 0; // ring vertices left out from Params::simplify_from on
	size_t simplified_reverted = 0; // chains kept whole because their simplification crossed another outline
};

// Meshes every face in chunks of `params.chunk_size` and `params.lods` LODs. `ground` and
// `lamps` may be null. Deterministic and independent of `threads` (<= 1: calling thread).
// Chunks come ordered by row, column, LOD; chunks without any face are left out. Nothing is
// thrown: if meshing aborts (out of memory, no threads) the result is empty and stats->aborted.
// The prepared ground of one tile: decoded part, heightfield and everything the chunk jobs share
// (edges, the simplified outlines), kept so chunks can be meshed one by one as they are needed
// (LOD 0 and collision near the bus, the rest at load). Owns copies of its inputs. Not copyable.
class TileMesher {
public:
	TileMesher();
	~TileMesher();
	TileMesher(const TileMesher &) = delete;
	TileMesher &operator=(const TileMesher &) = delete;

	// Prepares the shared state; false if that runs out of memory (nothing is thrown).
	bool init(Part part, std::vector<ClassInfo> classes, terrain::Heightfield hf, const terrain::GroundCover *ground,
			const terrain::LampLight *lamps, const Params &params, Stats *stats = nullptr);
	bool ready() const;
	// Frees the prepared state (ready() is false until the next init).
	void reset();
	// Chunks with at least one face, as (row, col), ordered.
	std::vector<std::array<int, 2>> chunks() const;
	// Meshes the chunk jobs (row, col, lod) on `threads` threads, in the order given; jobs of a
	// chunk without faces give nothing. Deterministic: a chunk comes out the same whether meshed
	// alone or with the whole tile. Stats are added to `stats`. Empty and stats->aborted on out of
	// memory.
	std::vector<Chunk> mesh(const std::vector<std::array<int, 3>> &jobs, int threads, Stats *stats = nullptr) const;
	// Approximate heap bytes held.
	size_t memory() const;

private:
	struct Impl;
	Impl *impl_ = nullptr;
};

std::vector<Chunk> mesh_ground(const Part &part, const std::vector<ClassInfo> &classes, const terrain::Heightfield &hf,
		const terrain::GroundCover *ground, const terrain::LampLight *lamps, const Params &params, int threads,
		Stats *stats = nullptr);

} // namespace omnia::ground
