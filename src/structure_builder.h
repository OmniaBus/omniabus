#pragma once

#include <string>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#include "structures/structures.h"

namespace godot {

// Bridges and tunnels of a tile (part structures.bin, src/structures/structures.h): parses the
// part, meshes it (per 256 m chunk and material), its collision faces, covered areas, tunnel
// lamps and terrain holes.
class StructureBuilder : public RefCounted {
	GDCLASS(StructureBuilder, RefCounted)

protected:
	static void _bind_methods();

public:
	// Parses `structures.bin`; false with an error (get_error()) if it is malformed.
	bool parse(const PackedByteArray &bytes);
	String get_error() const { return error; }
	// {decks, tunnels, holes}: counts of the parsed part (checked against tile.json).
	Dictionary counts() const;

	// Meshes: one Dictionary per chunk, material and detail flag: name
	// ("structures_<material>_<cx>_<cz>", detail parts "structdetail_…"), material (0 concrete,
	// 1 steel, 2 stone, 3 brick, 4 wood, 5 tunnel lining, 6 lamp), detail, position (chunk
	// centre), mesh (ArrayMesh with vertex colours: tint, alpha = tunnel lamp light).
	// `heights` + `terrain` (tile.json grid, optional): portal facades reach up to the terrain.
	Array build(const PackedFloat32Array &heights = PackedFloat32Array(), const Dictionary &terrain = Dictionary());
	// Collision after build(): one Dictionary per chunk: name ("structcol_<cx>_<cz>"),
	// faces (PackedVector3Array, three vertices per triangle, tile frame).
	Array get_collision() const { return collision; }
	// Floats per cover quad: x, z of four corners, cover underside y, tunnel 0/1, lamp light,
	// tunnel clear height (negative: part of the outer roof or walls is left out there).
	static constexpr int64_t COVER_FLOATS = 12;
	// Covered areas after build(): COVER_FLOATS each, tile frame.
	PackedFloat32Array get_cover() const { return cover; }
	// Tunnel lamps after build(): 5 floats each (x, y, z, direction x, z), tile frame.
	PackedFloat32Array get_lamps() const { return lamps; }
	// Terrain holes of the parsed part: Array of PackedFloat32Array (x, z per vertex).
	Array get_holes() const;
	// Timing and size of the last build: mesh_ms, upload_ms, meshes, triangles.
	Dictionary get_last_stats() const { return last_stats; }

	// `heights` (row-major, tile.json `terrain` grid) with NaN at every sample inside one of
	// `holes` or within one sample spacing of it: Jolt's heightfield leaves out the triangles
	// that touch such a sample.
	static PackedFloat32Array collision_heights(const PackedFloat32Array &heights, const Dictionary &terrain,
			const Array &holes);
	// Rasterises cover quads (COVER_FLOATS each, see get_cover()) into `size` x `size` cells of
	// `cell` m from (x0, z0): 4 floats per cell (highest cover underside y or `none_y`, tunnel
	// 0/1, lamp light, tunnel clear height, see get_cover()), row 0 at z0 — the data of an RGBAF image.
	static PackedFloat32Array rasterize_cover(const PackedFloat32Array &quads, double x0, double z0, double cell,
			int64_t size, double none_y);

private:
	omnia::structures::Structures parsed;
	bool ok = false;
	String error;
	Array collision;
	PackedFloat32Array cover, lamps;
	Dictionary last_stats;
};

} // namespace godot
