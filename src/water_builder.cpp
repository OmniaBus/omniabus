#include "water_builder.h"

#include <chrono>
#include <cstring>

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "terrain/terrain_mesher.h"
#include "terrain_builder.h"
#include "water/water_mesher.h"

using namespace godot;
namespace ow = omnia::water;
namespace ot = omnia::terrain;

namespace {

double ms_since(std::chrono::steady_clock::time_point start) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
}

} // namespace

void WaterBuilder::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build", "water", "areas", "lines", "heights", "terrain"), &WaterBuilder::build);
	ClassDB::bind_method(D_METHOD("get_last_stats"), &WaterBuilder::get_last_stats);
}

Array WaterBuilder::build(const PackedByteArray &water, int64_t areas, int64_t lines, const PackedFloat32Array &heights,
		const Dictionary &terrain) {
	last_stats = Dictionary();
	const auto start = std::chrono::steady_clock::now();
	ow::WaterData data;
	const std::string err = ow::parse(water.ptr(), size_t(water.size()), data);
	if (!err.empty()) {
		UtilityFunctions::push_error(String("water.bin: ") + err.c_str());
		return {};
	}
	if (int64_t(data.areas.size()) != areas || int64_t(data.lines.size()) != lines) {
		UtilityFunctions::push_error(vformat("water.bin: %d areas and %d lines, tile.json says %d and %d",
				int64_t(data.areas.size()), int64_t(data.lines.size()), areas, lines));
		return {};
	}
	ow::MeshParams params;
	if (terrain.has("clip")) { // the tile's corners: area edges on them get no extra vertices
		if (!TerrainBuilder::parse_clip(terrain["clip"], params.quad)) {
			return {};
		}
		params.clip = true;
	}
	ot::Heightfield hf;
	if (!heights.is_empty()) {
		if (!TerrainBuilder::check_grid(terrain)) {
			return {};
		}
		hf.width = int(int64_t(terrain["width"]));
		hf.depth = int(int64_t(terrain["depth"]));
		hf.spacing = terrain["spacing"];
		hf.min_x = terrain["min_x"];
		hf.min_z = terrain["min_z"];
		if (heights.size() != int64_t(hf.width) * hf.depth) {
			UtilityFunctions::push_error(vformat("water: %d heights for a %d x %d grid", heights.size(), hf.width, hf.depth));
			return {};
		}
		hf.h.assign(heights.ptr(), heights.ptr() + heights.size());
		params.terrain = &hf;
		params.ground_step = int(int64_t(terrain.get("ground_step", 0)));
		params.ground_coarse = int(int64_t(terrain.get("ground_coarse", 0)));
		params.ground_tol = double(terrain.get("ground_tol", 0.0));
	}
	ow::MeshStats stats;
	const std::vector<ow::WaterChunk> chunks = ow::mesh_water(data, params, &stats);
	if (stats.over_budget) {
		UtilityFunctions::push_error(vformat("water.bin: would need more than %d vertices", int64_t(ow::MAX_OUTPUT_VERTICES)));
		return {};
	}
	if (stats.areas_failed > 0) {
		UtilityFunctions::push_warning(vformat("water.bin: %d areas could not be triangulated", int64_t(stats.areas_failed)));
	}
	const double mesh_ms = ms_since(start);

	const auto upload = std::chrono::steady_clock::now();
	Array out;
	int64_t vertices = 0, triangles = 0;
	for (const ow::WaterChunk &c : chunks) {
		const int64_t n = int64_t(c.vertex_count());
		PackedVector3Array pos, nrm;
		PackedColorArray col;
		PackedVector2Array uv;
		PackedInt32Array idx;
		pos.resize(n);
		nrm.resize(n);
		col.resize(n);
		uv.resize(n);
		idx.resize(int64_t(c.indices.size()));
		Vector3 *p = pos.ptrw();
		Vector3 *q = nrm.ptrw();
		Color *k = col.ptrw();
		Vector2 *t = uv.ptrw();
		for (int64_t i = 0; i < n; ++i) {
			p[i] = Vector3(c.positions[i * 3], c.positions[i * 3 + 1], c.positions[i * 3 + 2]);
			q[i] = Vector3(0, 1, 0);
			k[i] = Color(c.colours[i * 4], c.colours[i * 4 + 1], c.colours[i * 4 + 2], c.colours[i * 4 + 3]);
			t[i] = Vector2(c.uvs[i * 2], c.uvs[i * 2 + 1]);
		}
		std::memcpy(idx.ptrw(), c.indices.data(), c.indices.size() * sizeof(int32_t));
		Array arrays;
		arrays.resize(Mesh::ARRAY_MAX);
		arrays[Mesh::ARRAY_VERTEX] = pos;
		arrays[Mesh::ARRAY_NORMAL] = nrm;
		arrays[Mesh::ARRAY_COLOR] = col;
		arrays[Mesh::ARRAY_TEX_UV] = uv;
		arrays[Mesh::ARRAY_INDEX] = idx;
		Ref<ArrayMesh> mesh;
		mesh.instantiate();
		mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
		Dictionary d;
		d["name"] = vformat("%s_%d_%d", c.strip ? "stream" : "water", c.row, c.col);
		d["strip"] = c.strip;
		d["position"] = Vector3(real_t(c.centre_x), 0.0, real_t(c.centre_z));
		d["mesh"] = mesh;
		out.push_back(d);
		vertices += n;
		triangles += int64_t(c.indices.size() / 3);
	}
	last_stats["mesh_ms"] = mesh_ms;
	last_stats["upload_ms"] = ms_since(upload);
	last_stats["areas"] = int64_t(data.areas.size());
	last_stats["lines"] = int64_t(data.lines.size());
	last_stats["chunks"] = int64_t(chunks.size());
	last_stats["vertices"] = vertices;
	last_stats["triangles"] = triangles;
	last_stats["areas_failed"] = int64_t(stats.areas_failed);
	return out;
}
