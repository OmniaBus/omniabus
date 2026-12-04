#pragma once

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>

namespace godot {

// Tile tracks, level crossings and overhead wires (part `rail.bin`, src/rail/rail_mesher.h):
// parses the decompressed part and meshes it.
class RailBuilder : public RefCounted {
	GDCLASS(RailBuilder, RefCounted)

protected:
	static void _bind_methods();

public:
	// {meshes: [{name, layer, position (chunk centre), mesh (ArrayMesh)}],
	//  instances: [{name, layer, position, count, buffer (MultiMesh TRANSFORM_3D floats)}],
	//  stats: {tracks, switches, crossings, supports, wires, vertices, instances,
	//          unmatched_crossings, mesh_ms, upload_ms}}.
	// Empty with an error if the part is malformed or too large.
	static Dictionary build(const PackedByteArray &raw);
};

} // namespace godot
