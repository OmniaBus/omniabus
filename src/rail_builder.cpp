#include "rail_builder.h"

#include <chrono>
#include <cstring>
#include <string>

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "rail/rail_data.h"
#include "rail/rail_mesher.h"

using namespace godot;
namespace orl = omnia::rail;

namespace {

double ms_since(std::chrono::steady_clock::time_point start) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
}

} // namespace

void RailBuilder::_bind_methods() {
	ClassDB::bind_static_method("RailBuilder", D_METHOD("build", "raw"), &RailBuilder::build);
}

Dictionary RailBuilder::build(const PackedByteArray &raw) {
	const auto start = std::chrono::steady_clock::now();
	orl::RailData data;
	std::string error;
	if (!orl::parse(raw.ptr(), size_t(raw.size()), data, error)) {
		UtilityFunctions::push_error(String::utf8(error.c_str()));
		return {};
	}
	orl::RailMeshes built = orl::mesh_rail(data);
	if (built.over_budget) {
		UtilityFunctions::push_error(vformat("rail.bin: geometry above the budget (%d vertices, %d instances or %d chunk items)",
				int64_t(orl::MAX_VERTICES), int64_t(orl::MAX_INSTANCES), int64_t(orl::MAX_CHUNK_ITEMS)));
		return {};
	}
	const double mesh_ms = ms_since(start);

	const auto upload = std::chrono::steady_clock::now();
	Array meshes;
	int64_t vertices = 0;
	for (orl::MeshData &m : built.meshes) {
		const int64_t n = int64_t(m.vertex_count());
		PackedVector3Array pos, nrm;
		PackedVector2Array uv;
		PackedInt32Array idx;
		pos.resize(n);
		nrm.resize(n);
		uv.resize(n);
		idx.resize(int64_t(m.idx.size()));
		Vector3 *p = pos.ptrw();
		Vector3 *q = nrm.ptrw();
		Vector2 *t = uv.ptrw();
		for (int64_t i = 0; i < n; ++i) {
			p[i] = Vector3(m.pos[i * 3], m.pos[i * 3 + 1], m.pos[i * 3 + 2]);
			q[i] = Vector3(m.nrm[i * 3], m.nrm[i * 3 + 1], m.nrm[i * 3 + 2]);
			t[i] = Vector2(m.uv[i * 2], m.uv[i * 2 + 1]);
		}
		std::memcpy(idx.ptrw(), m.idx.data(), m.idx.size() * sizeof(int32_t));
		Array arrays;
		arrays.resize(Mesh::ARRAY_MAX);
		arrays[Mesh::ARRAY_VERTEX] = pos;
		arrays[Mesh::ARRAY_NORMAL] = nrm;
		arrays[Mesh::ARRAY_TEX_UV] = uv;
		arrays[Mesh::ARRAY_INDEX] = idx;
		Ref<ArrayMesh> mesh;
		mesh.instantiate();
		mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
		Dictionary d;
		d["name"] = String::utf8(m.name().c_str());
		d["layer"] = String::utf8(m.layer.c_str());
		d["position"] = Vector3(real_t(m.cx), 0.0, real_t(m.cz));
		d["mesh"] = mesh;
		meshes.push_back(d);
		vertices += n;
		m = orl::MeshData(); // release the C++ copy now: peak memory stays ~1x
	}
	Array instances;
	int64_t count = 0;
	for (orl::InstanceData &m : built.instances) {
		PackedFloat32Array buffer;
		buffer.resize(int64_t(m.xf.size()));
		std::memcpy(buffer.ptrw(), m.xf.data(), m.xf.size() * sizeof(float));
		Dictionary d;
		d["name"] = String::utf8(m.name().c_str());
		d["layer"] = String::utf8(m.layer.c_str());
		d["position"] = Vector3(real_t(m.cx), 0.0, real_t(m.cz));
		d["count"] = int64_t(m.count());
		d["buffer"] = buffer;
		count += int64_t(m.count());
		instances.push_back(d);
		m = orl::InstanceData();
	}
	Dictionary stats;
	stats["tracks"] = int64_t(data.tracks.size());
	stats["switches"] = int64_t(data.switches.size());
	stats["crossings"] = int64_t(data.crossings.size());
	stats["supports"] = int64_t(data.supports.size());
	stats["wires"] = int64_t(data.wires.size());
	stats["vertices"] = vertices;
	stats["instances"] = count;
	stats["unmatched_crossings"] = int64_t(built.unmatched_crossings);
	stats["mesh_ms"] = mesh_ms;
	stats["upload_ms"] = ms_since(upload);
	Dictionary out;
	out["meshes"] = meshes;
	out["instances"] = instances;
	out["stats"] = stats;
	return out;
}
