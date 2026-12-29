#include "structure_builder.h"

#include <chrono>
#include <cmath>
#include <cstring>
#include <limits>

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

using namespace godot;
namespace os = omnia::structures;

namespace {

double ms_since(std::chrono::steady_clock::time_point t) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t).count();
}

const char *MATERIAL_NAMES[os::M_COUNT] = { "concrete", "steel", "stone", "brick", "wood", "lining", "lamp" };

} // namespace

void StructureBuilder::_bind_methods() {
	ClassDB::bind_method(D_METHOD("parse", "bytes"), &StructureBuilder::parse);
	ClassDB::bind_method(D_METHOD("get_error"), &StructureBuilder::get_error);
	ClassDB::bind_method(D_METHOD("counts"), &StructureBuilder::counts);
	ClassDB::bind_method(D_METHOD("build", "heights", "terrain"), &StructureBuilder::build,
			DEFVAL(PackedFloat32Array()), DEFVAL(Dictionary()));
	ClassDB::bind_method(D_METHOD("get_collision"), &StructureBuilder::get_collision);
	ClassDB::bind_method(D_METHOD("get_cover"), &StructureBuilder::get_cover);
	ClassDB::bind_method(D_METHOD("get_lamps"), &StructureBuilder::get_lamps);
	ClassDB::bind_method(D_METHOD("get_holes"), &StructureBuilder::get_holes);
	ClassDB::bind_method(D_METHOD("get_last_stats"), &StructureBuilder::get_last_stats);
	ClassDB::bind_static_method("StructureBuilder", D_METHOD("collision_heights", "heights", "terrain", "holes"),
			&StructureBuilder::collision_heights);
	ClassDB::bind_static_method("StructureBuilder",
			D_METHOD("rasterize_cover", "quads", "x0", "z0", "cell", "size", "none_y"),
			&StructureBuilder::rasterize_cover);
}

bool StructureBuilder::parse(const PackedByteArray &bytes) {
	std::string err;
	ok = os::parse(bytes.ptr(), size_t(bytes.size()), parsed, err);
	error = ok ? String() : String::utf8(err.c_str());
	if (!ok) {
		parsed = os::Structures();
	}
	return ok;
}

Dictionary StructureBuilder::counts() const {
	Dictionary d;
	d["decks"] = int64_t(parsed.decks.size());
	d["tunnels"] = int64_t(parsed.tunnels.size());
	d["holes"] = int64_t(parsed.holes.size());
	return d;
}

Array StructureBuilder::build(const PackedFloat32Array &heights, const Dictionary &terrain) {
	const auto start = std::chrono::steady_clock::now();
	omnia::terrain::Heightfield hf;
	hf.width = int(int64_t(terrain.get("width", 0)));
	hf.depth = int(int64_t(terrain.get("depth", 0)));
	hf.spacing = terrain.get("spacing", 0.0);
	hf.min_x = terrain.get("min_x", 0.0);
	hf.min_z = terrain.get("min_z", 0.0);
	const bool has_ground = hf.width >= 2 && hf.depth >= 2 && hf.spacing > 0.0 && std::isfinite(hf.min_x) &&
			std::isfinite(hf.min_z) && heights.size() == int64_t(hf.width) * hf.depth;
	if (has_ground) {
		hf.h.assign(heights.ptr(), heights.ptr() + heights.size());
	}
	const os::Built built = os::build(parsed, os::BuildParams(), has_ground ? &hf : nullptr);
	const double mesh_ms = ms_since(start);
	const auto upload = std::chrono::steady_clock::now();
	Array out;
	for (const os::MeshPart &m : built.meshes) {
		const int64_t n = int64_t(m.vertex_count());
		PackedVector3Array pos, nrm;
		PackedColorArray col;
		PackedInt32Array idx;
		pos.resize(n);
		nrm.resize(n);
		col.resize(n);
		idx.resize(int64_t(m.indices.size()));
		Vector3 *p = pos.ptrw();
		Vector3 *q = nrm.ptrw();
		Color *k = col.ptrw();
		for (int64_t i = 0; i < n; ++i) {
			p[i] = Vector3(m.positions[i * 3], m.positions[i * 3 + 1], m.positions[i * 3 + 2]);
			q[i] = Vector3(m.normals[i * 3], m.normals[i * 3 + 1], m.normals[i * 3 + 2]);
			k[i] = Color(m.colours[i * 4], m.colours[i * 4 + 1], m.colours[i * 4 + 2], m.colours[i * 4 + 3]);
		}
		std::memcpy(idx.ptrw(), m.indices.data(), m.indices.size() * sizeof(int32_t));
		Array arrays;
		arrays.resize(Mesh::ARRAY_MAX);
		arrays[Mesh::ARRAY_VERTEX] = pos;
		arrays[Mesh::ARRAY_NORMAL] = nrm;
		arrays[Mesh::ARRAY_COLOR] = col;
		arrays[Mesh::ARRAY_INDEX] = idx;
		Ref<ArrayMesh> mesh;
		mesh.instantiate();
		mesh->add_surface_from_arrays(Mesh::PRIMITIVE_TRIANGLES, arrays);
		Dictionary d;
		d["name"] = vformat("%s_%s_%d_%d", m.detail ? "structdetail" : "structures", MATERIAL_NAMES[m.material],
				m.chunk_x, m.chunk_z);
		d["material"] = m.material;
		d["detail"] = m.detail;
		d["position"] = Vector3(real_t(m.centre_x), 0.0, real_t(m.centre_z));
		d["mesh"] = mesh;
		out.push_back(d);
	}
	collision.clear();
	for (const os::CollisionPart &c : built.collision) {
		PackedVector3Array faces;
		faces.resize(int64_t(c.faces.size() / 3));
		Vector3 *f = faces.ptrw();
		for (size_t i = 0; i + 2 < c.faces.size(); i += 3) {
			f[i / 3] = Vector3(c.faces[i], c.faces[i + 1], c.faces[i + 2]);
		}
		Dictionary d;
		d["name"] = vformat("structcol_%d_%d", c.chunk_x, c.chunk_z);
		d["faces"] = faces;
		collision.push_back(d);
	}
	cover.resize(int64_t(built.cover.size() * COVER_FLOATS));
	float *cv = cover.ptrw();
	for (size_t i = 0; i < built.cover.size(); ++i) {
		const os::CoverQuad &q = built.cover[i];
		float *o = cv + i * COVER_FLOATS;
		for (int k = 0; k < 8; ++k) {
			o[k] = q.xz[k];
		}
		o[8] = q.y;
		o[9] = q.tunnel ? 1.0f : 0.0f;
		o[10] = q.light;
		o[11] = q.buried ? -q.height : q.height;
	}
	lamps.resize(int64_t(built.lamps.size() * 5));
	float *lv = lamps.ptrw();
	for (size_t i = 0; i < built.lamps.size(); ++i) {
		const os::Lamp &l = built.lamps[i];
		for (int k = 0; k < 5; ++k) {
			lv[i * 5 + k] = (&l.x)[k];
		}
	}
	last_stats["mesh_ms"] = mesh_ms;
	last_stats["upload_ms"] = ms_since(upload);
	last_stats["meshes"] = int64_t(built.meshes.size());
	last_stats["triangles"] = int64_t(built.triangles);
	last_stats["truncated"] = built.truncated;
	return out;
}

Array StructureBuilder::get_holes() const {
	Array out;
	for (const os::Hole &h : parsed.holes) {
		PackedFloat32Array xz;
		xz.resize(int64_t(h.xz.size()));
		std::memcpy(xz.ptrw(), h.xz.data(), h.xz.size() * sizeof(float));
		out.push_back(xz);
	}
	return out;
}

PackedFloat32Array StructureBuilder::collision_heights(const PackedFloat32Array &heights, const Dictionary &terrain,
		const Array &holes) {
	const int64_t width = terrain.get("width", 0), depth = terrain.get("depth", 0);
	const double spacing = terrain.get("spacing", 0.0), min_x = terrain.get("min_x", 0.0),
				 min_z = terrain.get("min_z", 0.0);
	if (width <= 0 || depth <= 0 || heights.size() != width * depth || !(spacing > 0.0)) {
		UtilityFunctions::push_error("collision_heights: heights do not match the terrain grid");
		return heights;
	}
	std::vector<os::Hole> hs;
	for (int64_t i = 0; i < holes.size(); ++i) {
		const Variant v = holes[i];
		if (v.get_type() != Variant::PACKED_FLOAT32_ARRAY) {
			continue;
		}
		const PackedFloat32Array xz = v;
		os::Hole h;
		h.xz.assign(xz.ptr(), xz.ptr() + xz.size());
		hs.push_back(std::move(h));
	}
	std::vector<float> h(heights.ptr(), heights.ptr() + heights.size());
	os::punch_holes(h, int(width), int(depth), spacing, min_x, min_z, hs, spacing);
	PackedFloat32Array out;
	out.resize(int64_t(h.size()));
	std::memcpy(out.ptrw(), h.data(), h.size() * sizeof(float));
	return out;
}

PackedFloat32Array StructureBuilder::rasterize_cover(const PackedFloat32Array &quads, double x0, double z0,
		double cell, int64_t size, double none_y) {
	PackedFloat32Array out;
	if (size <= 0 || size > 4096 || !(cell > 0.0)) {
		UtilityFunctions::push_error("rasterize_cover: size must be 1..4096 and cell > 0");
		return out;
	}
	std::vector<os::CoverQuad> qs;
	const float *q = quads.ptr();
	for (int64_t i = 0; i + COVER_FLOATS <= quads.size(); i += COVER_FLOATS) {
		os::CoverQuad c;
		for (int k = 0; k < 8; ++k) {
			c.xz[k] = q[i + k];
		}
		c.y = q[i + 8];
		c.tunnel = q[i + 9] > 0.5f;
		c.light = q[i + 10];
		c.height = std::fabs(q[i + 11]);
		c.buried = q[i + 11] < 0.0f;
		qs.push_back(c);
	}
	const std::vector<float> r = os::rasterize_cover(qs, x0, z0, cell, int(size), float(none_y));
	out.resize(int64_t(r.size()));
	std::memcpy(out.ptrw(), r.data(), r.size() * sizeof(float));
	return out;
}
