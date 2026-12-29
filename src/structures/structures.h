#pragma once
// Bridges and tunnels of a tile (part `structures.bin`, encoding omniabus-structures-v1,
// docs/formats/tile-v0.md): parser and the deterministic structure mesher (deck bodies,
// parapets, supports, tunnel tubes and portals), their collision, the covered areas (no rain or
// snow below a deck or inside a tunnel) and the terrain holes at tunnel portals.
// Pure C++ without Godot includes, so it stays unit-testable (scons tests).

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "terrain/terrain_mesher.h"

namespace omnia::structures {

enum DeckStructure : uint8_t { BEAM = 0, ARCH = 1, TRUSS = 2, SUSPENSION = 3, CABLE_STAYED = 4, TIED_ARCH = 5 };
enum Material : uint8_t { CONCRETE = 0, STEEL = 1, STONE = 2, BRICK = 3, WOOD = 4 };
enum Carries : uint8_t { ROAD = 0, RAIL = 1, PATH = 2, MIXED = 3, WATER = 4 }; // WATER: culverts
enum Parapet : uint8_t { NO_PARAPET = 0, RAILING = 1, CONCRETE_WALL = 2, STONE_WALL = 3, NOISE_WALL = 4, WOOD_RAILING = 5 };
enum SupportKind : uint8_t { COLUMN = 0, WALL_PIER = 1, ABUTMENT = 2, PYLON = 3 };
enum TunnelShape : uint8_t { BOX = 0, ARCHED = 1, PIPE = 2 }; // PIPE: round, diameter = width

// Deck and tunnel flags.
constexpr uint8_t START_OPEN = 1; // continues in the neighbour tile: no end face / portal at point 0
constexpr uint8_t END_OPEN = 2; // the same at the last point
constexpr uint8_t NO_DECK_TOP = 4; // deck: no top surface
constexpr uint8_t UNLIT = 4; // tunnel: no lamps (OSM lit=no)
constexpr uint8_t GALLERY = 8; // tunnel: open on the right side (pillars)

// Limits of one tile (the game refuses the part above them).
constexpr size_t MAX_ITEMS = 65535; // decks, tunnels each
constexpr size_t MAX_HOLES = 1024; // holes per tile (Linz: <= 22)
constexpr size_t MAX_POINTS = 1000000; // deck points, supports, tunnel points (each, in total)
constexpr size_t MAX_ITEM_POINTS = 16384; // points of one deck or tunnel
constexpr size_t MAX_DECK_SUPPORTS = 1024; // supports of one deck
constexpr size_t MAX_HOLE_VERTICES = 4096; // vertices of one hole
constexpr size_t MAX_TOTAL_HOLE_VERTICES = 65536; // hole vertices in total
// Meshing budget per tile: beyond it build() stops adding geometry and sets Built::truncated
// (bounds memory and time for hostile but well-formed input).
constexpr size_t MAX_TRIANGLES = 4000000;
constexpr size_t MAX_COVER_QUADS = 1000000;
constexpr size_t MAX_LAMPS = 10000;
constexpr size_t MAX_COLLISION_FACES = 4000000; // collision triangles per tile
// Work budgets (cell visits) of punch_holes() and rasterize_cover(): beyond them the rest is
// skipped (hostile input; real tiles stay far below).
constexpr size_t MAX_HOLE_WORK = 64000000;
constexpr size_t MAX_COVER_WORK = 16000000;
constexpr double MAX_COORD = 50000.0; // m from the tile origin
constexpr double MAX_HEIGHT = 10000.0; // m

struct DeckPoint {
	float x, y, z; // centreline; y = road surface (deck top drawn 5 cm below) or rail formation level
	float w_left, w_right; // centreline -> outer deck edge, left/right relative to point order
	float depth; // top -> soffit
};

struct Support {
	uint8_t kind = COLUMN;
	uint8_t material = CONCRETE;
	float x = 0, y_top = 0, z = 0, y_bottom = 0;
	float heading = 0; // rad about +y, direction of the long axis
	float length = 1, width = 1;
};

struct Deck {
	uint8_t structure = BEAM;
	uint8_t material = CONCRETE;
	uint8_t carries = ROAD;
	uint8_t flags = 0;
	uint8_t parapet[2] = { NO_PARAPET, NO_PARAPET }; // left, right
	uint8_t osm_type = 0;
	uint64_t osm_id = 0;
	float parapet_height[2] = { 0, 0 }; // 0: default per type
	float super_height = 0;
	std::vector<DeckPoint> points;
	std::vector<Support> supports;
};

struct Tunnel {
	uint8_t shape = BOX;
	uint8_t carries = ROAD;
	uint8_t flags = 0;
	uint8_t osm_type = 0;
	uint64_t osm_id = 0;
	float width = 7, height = 4.5; // clear width wall to wall, clear height road -> ceiling
	std::vector<std::array<float, 3>> points; // road surface / rail formation / culvert bed on the centreline
};

struct Hole {
	std::vector<float> xz; // x, z per vertex (>= 3)
};

struct Structures {
	std::vector<Deck> decks;
	std::vector<Tunnel> tunnels;
	std::vector<Hole> holes;
};

// Parses `structures.bin`. On failure returns false with `error` set and `out` unspecified.
// Checks the layout exactly (no trailing bytes) and every limit and value range of the format.
bool parse(const uint8_t *data, size_t size, Structures &out, std::string &error);

// The importer's side (tests and fixture generator check): the exact bytes of `s`.
std::vector<uint8_t> serialize(const Structures &s);

// Material groups of the meshes (the game picks the look).
enum MeshMaterial : int {
	M_CONCRETE = 0,
	M_STEEL = 1,
	M_STONE = 2,
	M_BRICK = 3,
	M_WOOD = 4,
	M_LINING = 5, // tunnel walls and ceiling (inside)
	M_LAMP = 6, // tunnel lamp fixtures (emissive)
	M_COUNT = 7
};

// Flat-shaded triangles of one material in one 256 m chunk. Positions relative to the chunk
// centre (centre_x, 0, centre_z). Triangles are clockwise seen from their front (Godot).
// colours: r, g, b tint (sRGB 0..1), a = tunnel lamp light (0..1) on that vertex.
struct MeshPart {
	int material = M_CONCRETE;
	bool detail = false; // small parts (railings, lamps): shorter view distance
	int chunk_x = 0, chunk_z = 0;
	double centre_x = 0, centre_z = 0;
	std::vector<float> positions, normals, colours;
	std::vector<int32_t> indices;
	size_t vertex_count() const { return positions.size() / 3; }
};

// Collision triangles of one chunk, 9 floats per triangle (tile frame, not chunk-relative).
struct CollisionPart {
	int chunk_x = 0, chunk_z = 0;
	std::vector<float> faces;
};

// A covered area: quad (x, z of four corners, tile frame), the height of the cover's underside
// (deck soffit, tunnel ceiling), whether it is a tunnel, its lamp light on the floor (0..1) and
// the tunnel's clear height (ceiling - floor; 0 for decks).
struct CoverQuad {
	std::array<float, 8> xz;
	float y;
	bool tunnel;
	float light;
	float height;
	bool buried = false; // tunnels: part of the outer roof or walls is left out here (build(), ground)
};

// A tunnel lamp: position below the ceiling (tile frame) and the tunnel direction there.
struct Lamp {
	float x, y, z, dir_x, dir_z;
};

struct Built {
	std::vector<MeshPart> meshes; // ordered by chunk (z, x), then material, then detail
	std::vector<CollisionPart> collision; // ordered by chunk
	std::vector<CoverQuad> cover;
	std::vector<Lamp> lamps;
	size_t triangles = 0;
	bool truncated = false; // a budget (MAX_TRIANGLES, MAX_COVER_QUADS, MAX_LAMPS) was reached
};

struct BuildParams {
	double chunk_size = 256.0;
	double road_top_offset = 0.05; // m: road decks/tube floors are drawn this far below y (rail: at y)
	double lamp_spacing = 12.0; // m between tunnel lamps
	double post_spacing = 2.0; // m between railing posts
	double culvert_visible = 8.0; // m of culvert pipe meshed behind each headwall (the rest is buried)
};

// Meshes everything. Deterministic (no randomness, no threads; the same input gives the same
// bytes). Centrelines are simplified first (points within 2 cm of the polyline through their
// neighbours are dropped). Items are assigned to the chunk of their first point (supports: of their position).
// `ground` (the tile's heightfield, may be null): portal facades reach up to the terrain above
// them, so no gap opens between a facade and the hill behind its terrain hole.
// A tube's outer roof and walls are left out where that ground hides them (its coarser render
// LODs cut below a buried roof edge); collision, cover, lamps and lining do not depend on it.
Built build(const Structures &s, const BuildParams &params = BuildParams(),
		const omnia::terrain::Heightfield *ground = nullptr);

// Default parapet height (m above the deck top) for a parapet type.
float default_parapet_height(uint8_t parapet);

// Terrain holes for the heightfield collision: marks with NaN every sample of `heights`
// (width x depth, row 0 north, `spacing` apart from min_x/min_z) that lies inside a hole or
// within `grow` metres of one (so collision never covers a place where the render mesh has a
// hole; the heightfield drops every triangle touching a NaN sample). Returns the count marked.
size_t punch_holes(std::vector<float> &heights, int width, int depth, double spacing, double min_x, double min_z,
		const std::vector<Hole> &holes, double grow);

// Whether (x, z) lies inside polygon `xz` (even-odd rule).
bool inside(const std::vector<float> &xz, double x, double z);

// Rasterises cover quads into a `size` x `size` grid of `cell` m cells starting at (x0, z0)
// (row 0 at z0, the smallest z): 4 floats per cell — the highest cover underside y (or
// `none_y` if uncovered), 1 if a tunnel covers the cell, the tunnel lamp light there and how far
// the lowest tunnel floor lies below that y (one tunnel alone: its clear height; no tunnel: 0),
// negative where every tunnel there is `buried`.
std::vector<float> rasterize_cover(const std::vector<CoverQuad> &quads, double x0, double z0, double cell, int size,
		float none_y);

} // namespace omnia::structures
