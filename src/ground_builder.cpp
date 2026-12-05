#include "ground_builder.h"

#include <chrono>
#include <cmath>
#include <cstring>
#include <string>
#include <thread>

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "ground/ground_mesher.h"
#include "terrain/terrain_mesher.h"
#include "terrain_builder.h"

using namespace godot;
namespace og = omnia::ground;
namespace ot = omnia::terrain;

namespace {

double ms_since(std::chrono::steady_clock::time_point start) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
}

Ref<ArrayMesh> make_mesh(const og::Surface &s) {
	const int64_t n = int64_t(s.vertex_count());
	PackedVector3Array pos, nrm;
	PackedColorArray col;
	PackedInt32Array idx;
	pos.resize(n);
	nrm.resize(n);
	col.resize(n);
	idx.resize(int64_t(s.indices.size()));
	Vector3 *p = pos.ptrw();
	Vector3 *q = nrm.ptrw();
	Color *k = col.ptrw();
	for (int64_t i = 0; i < n; ++i) {
		p[i] = Vector3(s.positions[i * 3], s.positions[i * 3 + 1], s.positions[i * 3 + 2]);
		q[i] = Vector3(s.normals[i * 3], s.normals[i * 3 + 1], s.normals[i * 3 + 2]);
		k[i] = Color(s.colours[i * 4], s.colours[i * 4 + 1], s.colours[i * 4 + 2], s.colours[i * 4 + 3]);
	}
	std::memcpy(idx.ptrw(), s.indices.data(), s.indices.size() * sizeof(int32_t));
	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = pos;
	arrays[Mesh::ARRAY_NORMAL] = nrm;
	arrays[Mesh::ARRAY_COLOR] = col;
	arrays[Mesh::ARRAY_INDEX] = idx;
	Ref<ArrayMesh> mesh;
	mesh.instantiate();
	mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
	return mesh;
}

const char *const KIND_NAMES[og::KIND_COUNT] = { "terrain", "roads_ground", "sidewalks_ground", "kerbs_ground" };

} // namespace

void GroundBuilder::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build", "ground", "meta", "heights", "terrain", "classes", "cover", "palette",
								 "lamp_heads"),
			&GroundBuilder::build);
	ClassDB::bind_method(D_METHOD("get_last_stats"), &GroundBuilder::get_last_stats);
}

Dictionary GroundBuilder::build(const PackedByteArray &ground, const Dictionary &meta, const PackedFloat32Array &heights,
		const Dictionary &terrain, const PackedByteArray &classes, const Dictionary &cover,
		const PackedColorArray &palette, const PackedFloat32Array &lamp_heads) {
	last_stats = Dictionary();
	if (String(meta.get("encoding", "")) != "ground-v1") {
		UtilityFunctions::push_error("ground: encoding " + String(meta.get("encoding", "")) + ", expected ground-v1");
		return {};
	}
	const Variant cv = meta.get("classes", Variant());
	const Array names = cv.get_type() == Variant::ARRAY ? Array(cv) : Array();
	if (names.is_empty() || names.size() > MAX_CLASSES) {
		UtilityFunctions::push_error("ground: classes must be a list of 1..255 names");
		return {};
	}
	std::vector<og::ClassInfo> infos;
	for (int64_t i = 0; i < names.size(); ++i) {
		if (names[i].get_type() != Variant::STRING) {
			UtilityFunctions::push_error("ground: class " + String::num_int64(i) + " is not a name");
			return {};
		}
		infos.push_back(og::class_info(String(names[i]).utf8().get_data()));
	}
	og::Params params;
	const double chunk = meta.get("chunk", 256.0);
	if (!(chunk >= 16.0 && chunk <= 4096.0)) {
		UtilityFunctions::push_error(vformat("ground: chunk %f m out of range", chunk));
		return {};
	}
	params.chunk_size = chunk;

	og::Part part;
	std::string error;
	if (!og::decode(ground.ptr(), size_t(ground.size()), infos, part, error)) {
		UtilityFunctions::push_error(String("ground.bin: ") + error.c_str());
		return {};
	}
	if (int64_t(meta.get("faces", -1)) != int64_t(part.faces.size()) ||
			int64_t(meta.get("vertices", -1)) != int64_t(part.vertex_count())) {
		UtilityFunctions::push_error(vformat("ground.bin: %d faces / %d vertices, tile.json says %s / %s",
				int64_t(part.faces.size()), int64_t(part.vertex_count()), meta.get("faces", "?"), meta.get("vertices", "?")));
		return {};
	}

	ot::Heightfield hf;
	if (!TerrainBuilder::make_heightfield(heights, terrain, hf)) {
		return {};
	}
	if (!og::check(part, hf, params, error)) {
		UtilityFunctions::push_error(String("ground.bin: ") + error.c_str());
		return {};
	}
	ot::GroundCover gc;
	const bool has_cover = !cover.is_empty();
	if (has_cover && !TerrainBuilder::make_ground_cover(cover, classes, palette, hf, gc)) {
		return {};
	}
	const ot::LampLight lamps(std::vector<float>(lamp_heads.ptr(), lamp_heads.ptr() + lamp_heads.size()), hf.min_x,
			hf.min_z, hf.min_x + (hf.width - 1) * hf.spacing, hf.min_z + (hf.depth - 1) * hf.spacing);

	const auto start = std::chrono::steady_clock::now();
	const int threads = int(std::max(1u, std::thread::hardware_concurrency()));
	og::Stats st;
	const std::vector<og::Chunk> chunks =
			og::mesh_ground(part, infos, hf, has_cover ? &gc : nullptr, &lamps, params, threads, &st);
	const double mesh_ms = ms_since(start);
	if (st.aborted) {
		UtilityFunctions::push_error("ground.bin: meshing aborted (out of memory or no worker threads)");
		return {};
	}
	if (st.faces_failed > 0 || st.outlines_failed > 0) {
		// The caller falls back to the old terrain (a failed face would be a hole): no meshes to upload.
		last_stats["mesh_ms"] = mesh_ms;
		last_stats["faces_failed"] = int64_t(st.faces_failed);
		last_stats["outlines_failed"] = int64_t(st.outlines_failed);
		return {};
	}

	const auto upload = std::chrono::steady_clock::now();
	Array meshes, collision;
	int64_t collision_triangles = 0, vertices = 0;
	for (const og::Chunk &c : chunks) {
		const Vector3 centre(real_t(c.centre_x), 0.0, real_t(c.centre_z));
		for (int k = 0; k < og::KIND_COUNT; ++k) {
			const og::Surface &s = c.surfaces[size_t(k)];
			if (s.indices.empty()) {
				continue;
			}
			Dictionary d;
			d["name"] = vformat("%s_%d_%d_lod%d", KIND_NAMES[k], c.row, c.col, c.lod);
			d["kind"] = k;
			d["lod"] = c.lod;
			d["position"] = centre;
			d["mesh"] = make_mesh(s);
			meshes.push_back(d);
			vertices += int64_t(s.vertex_count());
		}
		if (!c.collision.empty()) {
			PackedVector3Array faces;
			faces.resize(int64_t(c.collision.size() / 3));
			Vector3 *f = faces.ptrw();
			for (size_t i = 0; i + 2 < c.collision.size(); i += 3) {
				f[i / 3] = Vector3(c.collision[i], c.collision[i + 1], c.collision[i + 2]);
			}
			Dictionary d;
			d["name"] = vformat("groundcol_%d_%d", c.row, c.col);
			d["position"] = centre;
			d["faces"] = faces;
			collision.push_back(d);
			collision_triangles += faces.size() / 3;
		}
	}
	last_stats["mesh_ms"] = mesh_ms;
	last_stats["upload_ms"] = ms_since(upload);
	last_stats["threads"] = threads;
	last_stats["chunks"] = int64_t(chunks.size());
	last_stats["vertices"] = vertices;
	last_stats["faces"] = int64_t(st.faces);
	last_stats["faces_failed"] = int64_t(st.faces_failed);
	last_stats["steiner"] = int64_t(st.steiner);
	last_stats["walls"] = int64_t(st.walls);
	last_stats["boundary_edges"] = int64_t(st.boundary_edges);
	last_stats["nonmanifold_edges"] = int64_t(st.nonmanifold_edges);
	last_stats["step_mismatches"] = int64_t(st.step_mismatches);
	last_stats["outlines_failed"] = int64_t(st.outlines_failed);
	last_stats["triangles_lod0"] = int64_t(st.triangles[0]);
	last_stats["triangles_lod1"] = int64_t(st.triangles[1]);
	last_stats["triangles_lod2"] = int64_t(st.triangles[2]);
	last_stats["collision_triangles"] = collision_triangles;
	Dictionary out;
	out["meshes"] = meshes;
	out["collision"] = collision;
	return out;
}
