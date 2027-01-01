#pragma once
// Terrain of a tile (format 0.4, docs/formats/tile-v0.md): decoding of the int16 heightfield,
// ground-cover lookup, street-light glow and the chunked LOD mesher.
// Pure C++ without Godot includes, so it stays unit-testable (scons tests).

#include <array>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <vector>

namespace omnia::terrain {

// Undoes the 2-D predictor of `terrain.bin`: residual = q - (W + N - NW), missing neighbours
// count as 0, all arithmetic modulo 2^16. `residuals` holds width * depth values, row-major.
std::vector<int16_t> unpredict(const int16_t *residuals, int width, int depth);

// The predictor itself (the importer's side; used by tests and the fixture generator check).
std::vector<int16_t> predict(const int16_t *q, int width, int depth);

// Regular height grid: row 0 is the northern edge (smallest z), `width` columns along +x.
struct Heightfield {
	int width = 0;
	int depth = 0;
	double spacing = 1.0; // m between samples
	double min_x = 0.0;
	double min_z = 0.0;
	std::vector<float> h; // metres, width * depth

	float at(int row, int col) const { return h[size_t(row) * size_t(width) + size_t(col)]; }
	// Bilinear height at (x, z), clamped onto the grid.
	double sample(double x, double z) const;
};

// A tile's ownership area (format 0.7 `corners`): the quadrilateral of its four geodetic
// corners NW, NE, SE, SW at ellipsoidal height 0 in the tile frame (x east, z south). Its edges
// are nearly axis-aligned.
struct ClipQuad {
	// Mean Earth radius: the edge of a tile rises along the ellipsoid normals, which lean
	// outwards by (x, z) / R against the tile's up. Clipping vertically at the corners instead
	// would leave a gap of height * tilt between neighbours (~8 cm at 300 m for z14 tiles).
	static constexpr double EARTH_RADIUS = 6371000.0;
	static constexpr double MAX_COORD = 1e7; // m; corners beyond that are not a tile
	static constexpr double MIN_EDGE = 1.0; // m; narrower quads are not a tile either
	std::array<double, 8> xz{}; // x, z of NW, NE, SE, SW

	// Whether the corners form such a quad: finite, within MAX_COORD, NW/NE north of SW/SE and
	// NW/SW west of NE/SE by at least MIN_EDGE.
	bool valid() const;
	// Moves (x, z) at height y onto the nearest point of the quad (raised to that height) along
	// the axes; points inside stay.
	void clamp(double &x, double &z, double y) const;
};

// Ground-cover classes as point samples (row 0 north); the last row/column may sit closer than
// `spacing` to its neighbour (it is clamped onto the tile edge).
struct GroundCover {
	int width = 0;
	int depth = 0;
	double spacing = 4.0;
	double min_x = 0.0;
	double min_z = 0.0;
	// Tile edge: the last column/row sits at min(min + (n - 1) * spacing, max) (format 0.4).
	double max_x = std::numeric_limits<double>::infinity();
	double max_z = std::numeric_limits<double>::infinity();
	std::vector<uint8_t> classes;
	std::vector<std::array<float, 3>> palette; // colour per class index (sRGB 0..1)

	// Colour of the nearest sample; indices beyond the palette get palette[0].
	std::array<float, 3> colour_at(double x, double z) const;
};

// Street-light illumination on the ground, as the importer baked it for 0.3 terrain and still
// bakes it for roads (importer lighting.py): point lights with the cosine law,
// E = sum((h / r)^3) over lamps within `reach` (horizontal) and more than 0.5 m above the point,
// normalised by `max_level` and clipped to 0..1.
class LampLight {
public:
	static constexpr double REACH = 30.0; // m
	static constexpr double MAX_LEVEL = 1.5;

	// `heads`: x, y, z per lamp. Only lamps that can light the area `min_x..max_x`,
	// `min_z..max_z` are kept (others and non-finite ones are ignored).
	LampLight(const std::vector<float> &heads, double min_x, double min_z, double max_x, double max_z);
	float at(double x, double y, double z) const;
	bool empty() const { return heads_.empty(); }

private:
	std::vector<float> heads_;
	double cell_ = REACH;
	int64_t min_cx_ = 0, min_cz_ = 0;
	int64_t cols_ = 0, rows_ = 0;
	std::vector<size_t> cell_start_; // lamps sorted by cell (counting sort)
	std::vector<size_t> order_;
};

struct MeshParams {
	double chunk_size = 256.0; // m
	std::array<double, 3> lod_spacing = { 4.0, 16.0, 64.0 }; // m between vertices
	std::array<double, 3> skirt_depth = { 2.0, 6.0, 15.0 }; // m, hides cracks between LODs
	int lit_lods = 2; // LODs below this get the street-light glow in the colour alpha
	// Format 0.7: the heightfield overlaps the neighbours; vertices outside the tile's quad are
	// moved onto its edge (heights sampled there), so neighbouring tiles meet without overlap.
	bool clip = false;
	ClipQuad quad;
	// Terrain holes (tunnel portals, structures.bin): polygons of x, z per vertex. Triangles of
	// the LODs below `hole_lods` whose centroid lies inside one are left out (coarser LODs are
	// beyond the portals' view range and keep the ground closed).
	std::vector<std::vector<float>> holes;
	int hole_lods = 2;
};

// One chunk at one LOD. Positions are relative to (centre_x, 0, centre_z). Triangles are
// clockwise seen from their front (Godot's convention). The skirt hangs below the border ring.
struct ChunkMesh {
	int row = 0; // chunk row / column (name terrain_<row>_<col>_lod<lod>)
	int col = 0;
	int lod = 0;
	double centre_x = 0.0;
	double centre_z = 0.0;
	int grid_rows = 0; // top grid size (vertices), the skirt follows
	int grid_cols = 0;
	std::vector<float> positions; // x, y, z
	std::vector<float> normals; // x, y, z
	std::vector<float> colours; // r, g, b, a (a = street-light glow)
	std::vector<int32_t> indices;

	size_t vertex_count() const { return positions.size() / 3; }
};

// Upper bound of the lamp lookup grid; larger areas get coarser cells.
constexpr int64_t MAX_LAMP_CELLS = int64_t(1) << 22;

// Number of vertices mesh_terrain() would create (all chunks and LODs, incl. skirts); callers
// refuse grids above a budget before meshing.
size_t estimate_vertices(const Heightfield &hf, const MeshParams &params);

// Meshes every chunk and LOD. `ground` and `lamps` may be null (default grass colour, no glow).
// Uses up to `threads` worker threads (<= 1: on the calling thread). Deterministic: the
// result does not depend on the number of threads. Chunks come ordered by row, column, LOD.
std::vector<ChunkMesh> mesh_terrain(const Heightfield &hf, const GroundCover *ground, const LampLight *lamps,
		const MeshParams &params, int threads);

// Height of the terrain mesh of LOD `lod` (as mesh_terrain builds it, without the clip at the
// tile edge) at (x, z): the triangles between its grid vertices, not the bilinear raster.
// Things drawn just above the ground (water strips) use it so the mesh never covers them.
double mesh_height(const Heightfield &hf, const MeshParams &params, int lod, double x, double z);

// The higher of the two triangulations of the grid of every `step`-th sample (from the first) at
// (x, z): whatever diagonal a mesh of those samples takes, it is not above this.
double grid_envelope(const Heightfield &hf, int step, double x, double z);

// Upper bound for a constrained ground mesh of the heightfield (ADR 0018) around (x, z): the
// highest of grid_envelope over the full sample grid and every `step`-th and `coarse`-th sample
// (LOD 0 and its coarse grid on flat ground: ground::Params lod_step[0], coarse_step), plus `tol`. Things drawn just above the
// ground (water strips) use it. Not covered: triangles at face rings (decided heights, and split
// points on ring edges at fine heightfield heights between the LOD 0 samples).
double ground_ceiling(const Heightfield &hf, int step, int coarse, double tol, double x, double z);

// Edges of a polygon (x, z per vertex) sorted for a scanline fill along increasing z.
struct EdgeTable {
	struct Edge {
		double z0, z1, x0, dxdz; // z0 < z1; x at z0; slope
	};
	std::vector<Edge> edges; // by z0
	double min_x = 0, max_x = 0, min_z = 0, max_z = 0;
	explicit EdgeTable(const std::vector<float> &xz);
};

// Scanline fill over an EdgeTable for NON-DECREASING z (active edge list): crossings(z) gives
// the sorted x where the line at z crosses the polygon; points between crossings 0-1, 2-3, …
// lie inside (even-odd rule). Cost per query: the edges active at z (2 for a convex polygon).
class Sweep {
public:
	explicit Sweep(const EdgeTable &t) :
			t_(t) {}
	void crossings(double z, std::vector<double> &out);

private:
	const EdgeTable &t_;
	size_t next_ = 0;
	std::vector<size_t> active_;
};

// Default ground colour (no land use), sRGB.
constexpr std::array<float, 3> DEFAULT_GROUND = { 0.36f, 0.48f, 0.27f };

} // namespace omnia::terrain
