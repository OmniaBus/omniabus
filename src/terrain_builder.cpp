#include "terrain_builder.h"

#include <chrono>
#include <cmath>
#include <cstring>
#include <thread>

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/mesh.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "terrain/surface_cover.h"
#include "terrain/terrain_mesher.h"

using namespace godot;
namespace ot = omnia::terrain;

namespace {

double ms_since(std::chrono::steady_clock::time_point start) {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
}

bool valid_grid(const Dictionary &d, const char *what) {
	const int64_t w = d.get("width", 0), h = d.get("depth", 0);
	const double s = d.get("spacing", 0.0), x = d.get("min_x", 0.0), z = d.get("min_z", 0.0);
	if (w < 2 || h < 2 || w > TerrainBuilder::MAX_SIDE || h > TerrainBuilder::MAX_SIDE || !(s >= 0.01 && s <= 1000.0) ||
			!(std::abs(x) <= 1e7) || !(std::abs(z) <= 1e7)) {
		UtilityFunctions::push_error(String("terrain: invalid ") + what + " grid " + Variant(d).stringify());
		return false;
	}
	return true;
}

} // namespace

void TerrainBuilder::_bind_methods() {
	ClassDB::bind_static_method("TerrainBuilder", D_METHOD("decode_heights", "file", "width", "depth", "offset", "step"),
			&TerrainBuilder::decode_heights);
	ClassDB::bind_method(D_METHOD("build", "heights", "terrain", "classes", "ground", "palette", "lamp_heads"),
			&TerrainBuilder::build);
	ClassDB::bind_method(D_METHOD("get_last_stats"), &TerrainBuilder::get_last_stats);
	ClassDB::bind_static_method("TerrainBuilder", D_METHOD("check_grid", "terrain"), &TerrainBuilder::check_grid);
	ClassDB::bind_static_method("TerrainBuilder", D_METHOD("flat_normals", "vertices", "indices"),
			&TerrainBuilder::flat_normals);
	ClassDB::bind_static_method("TerrainBuilder", D_METHOD("indexed_faces", "vertices", "indices"),
			&TerrainBuilder::indexed_faces);
	ClassDB::bind_static_method("TerrainBuilder", D_METHOD("faces_aabb", "points"), &TerrainBuilder::faces_aabb);
	ClassDB::bind_static_method("TerrainBuilder", D_METHOD("surface_cover", "cells", "types"),
			&TerrainBuilder::surface_cover);
}

PackedByteArray TerrainBuilder::surface_cover(const PackedByteArray &cells, const PackedByteArray &types) {
	const std::vector<uint8_t> c = ot::surface_cover(cells.ptr(), static_cast<size_t>(cells.size()), types.ptr(),
			static_cast<size_t>(types.size()));
	PackedByteArray out;
	out.resize(static_cast<int64_t>(c.size()));
	if (!c.empty()) {
		std::memcpy(out.ptrw(), c.data(), c.size());
	}
	return out;
}

PackedVector3Array TerrainBuilder::flat_normals(const PackedVector3Array &vertices, const PackedInt32Array &indices) {
	const int64_t vertex_count = vertices.size();
	const bool indexed = indices.size() > 0;
	const int64_t corners = indexed ? indices.size() : vertex_count;
	PackedVector3Array normals;
	normals.resize(vertex_count);
	normals.fill(Vector3(0, 1, 0));
	const Vector3 *v = vertices.ptr();
	const int32_t *idx = indices.ptr();
	Vector3 *out = normals.ptrw();
	for (int64_t i = 0; i + 2 < corners; i += 3) {
		const int64_t k[3] = { indexed ? idx[i] : i, indexed ? idx[i + 1] : i + 1, indexed ? idx[i + 2] : i + 2 };
		if (k[0] < 0 || k[1] < 0 || k[2] < 0 || k[0] >= vertex_count || k[1] >= vertex_count || k[2] >= vertex_count) {
			continue;
		}
		Vector3 n = (v[k[2]] - v[k[0]]).cross(v[k[1]] - v[k[0]]);
		const real_t len = n.length();
		n = len > 1e-12 ? n / len : Vector3(0, 1, 0);
		out[k[0]] = n;
		out[k[1]] = n;
		out[k[2]] = n;
	}
	return normals;
}

PackedVector3Array TerrainBuilder::indexed_faces(const PackedVector3Array &vertices, const PackedInt32Array &indices) {
	const int64_t vertex_count = vertices.size();
	if (indices.size() == 0) {
		return vertices.slice(0, vertex_count - vertex_count % 3);
	}
	const int64_t corners = indices.size() - indices.size() % 3;
	PackedVector3Array faces;
	faces.resize(corners);
	const Vector3 *v = vertices.ptr();
	const int32_t *idx = indices.ptr();
	Vector3 *out = faces.ptrw();
	int64_t n = 0;
	for (int64_t i = 0; i < corners; i += 3) {
		const int32_t a = idx[i], b = idx[i + 1], c = idx[i + 2];
		if (a < 0 || b < 0 || c < 0 || a >= vertex_count || b >= vertex_count || c >= vertex_count) {
			continue;
		}
		out[n++] = v[a];
		out[n++] = v[b];
		out[n++] = v[c];
	}
	faces.resize(n);
	return faces;
}

AABB TerrainBuilder::faces_aabb(const PackedVector3Array &points) {
	const int64_t n = points.size();
	if (n == 0) {
		return AABB();
	}
	const Vector3 *p = points.ptr();
	Vector3 lo = p[0], hi = p[0];
	for (int64_t i = 1; i < n; ++i) {
		lo = lo.min(p[i]);
		hi = hi.max(p[i]);
	}
	return AABB(lo, hi - lo);
}

bool TerrainBuilder::parse_clip(const Variant &v, ot::ClipQuad &quad) {
	// Format 0.7: the tile's corner quad NW, NE, SE, SW as [[x, z], ...] (tile `corners`).
	const Array corners = v.get_type() == Variant::ARRAY ? Array(v) : Array();
	bool ok = corners.size() == 4;
	for (int64_t i = 0; ok && i < 4; ++i) {
		const Variant c = corners[i];
		const Array xz = c.get_type() == Variant::ARRAY ? Array(c) : Array();
		ok = xz.size() == 2 && (xz[0].get_type() == Variant::FLOAT || xz[0].get_type() == Variant::INT) &&
				(xz[1].get_type() == Variant::FLOAT || xz[1].get_type() == Variant::INT);
		if (ok) {
			quad.xz[size_t(i * 2)] = double(xz[0]);
			quad.xz[size_t(i * 2 + 1)] = double(xz[1]);
		}
	}
	if (!ok || !quad.valid()) {
		UtilityFunctions::push_error("terrain: invalid tile corners " + v.stringify());
		return false;
	}
	return true;
}

bool TerrainBuilder::check_grid(const Dictionary &terrain) {
	if (!valid_grid(terrain, "terrain")) {
		return false;
	}
	ot::Heightfield hf;
	hf.width = int(int64_t(terrain["width"]));
	hf.depth = int(int64_t(terrain["depth"]));
	hf.spacing = terrain["spacing"];
	const size_t budget = ot::estimate_vertices(hf, ot::MeshParams());
	if (budget > MAX_VERTICES) {
		UtilityFunctions::push_error(vformat("terrain: %d x %d samples at %f m would need ~%d vertices (limit %d)",
				hf.width, hf.depth, hf.spacing, int64_t(budget), MAX_VERTICES));
		return false;
	}
	return true;
}

bool TerrainBuilder::make_heightfield(const PackedFloat32Array &heights, const Dictionary &terrain, ot::Heightfield &hf) {
	if (!check_grid(terrain)) {
		return false;
	}
	hf.width = int(int64_t(terrain["width"]));
	hf.depth = int(int64_t(terrain["depth"]));
	hf.spacing = terrain["spacing"];
	hf.min_x = terrain["min_x"];
	hf.min_z = terrain["min_z"];
	if (heights.size() != int64_t(hf.width) * hf.depth) {
		UtilityFunctions::push_error(vformat("terrain: %d heights for a %d x %d grid", heights.size(), hf.width, hf.depth));
		return false;
	}
	hf.h.assign(heights.ptr(), heights.ptr() + heights.size());
	return true;
}

bool TerrainBuilder::make_ground_cover(const Dictionary &ground, const PackedByteArray &classes,
		const PackedColorArray &palette, const ot::Heightfield &hf, ot::GroundCover &gc) {
	if (!valid_grid(ground, "ground-cover")) {
		return false;
	}
	gc.width = int(int64_t(ground["width"]));
	gc.depth = int(int64_t(ground["depth"]));
	gc.spacing = ground["spacing"];
	gc.min_x = ground["min_x"];
	gc.min_z = ground["min_z"];
	gc.max_x = hf.min_x + (hf.width - 1) * hf.spacing; // last sample clamped onto the tile edge
	gc.max_z = hf.min_z + (hf.depth - 1) * hf.spacing;
	if (classes.size() != int64_t(gc.width) * gc.depth || palette.is_empty() || palette.size() > 256) {
		UtilityFunctions::push_error(vformat("terrain: %d ground-cover classes for a %d x %d grid, palette of %d",
				classes.size(), gc.width, gc.depth, palette.size()));
		return false;
	}
	gc.classes.assign(classes.ptr(), classes.ptr() + classes.size());
	for (int64_t i = 0; i < palette.size(); ++i) {
		const Color c = palette[i];
		gc.palette.push_back({ c.r, c.g, c.b });
	}
	return true;
}

PackedFloat32Array TerrainBuilder::decode_heights(const PackedByteArray &file, int64_t width, int64_t depth,
		double offset, double step) {
	if (width < 2 || depth < 2 || width > MAX_SIDE || depth > MAX_SIDE || !(step > 0.0 && step <= 1.0) ||
			!(std::abs(offset) <= 1e5)) {
		UtilityFunctions::push_error(vformat("terrain.bin: invalid size %d x %d, offset %f or step %f", width, depth,
				offset, step));
		return {};
	}
	const int64_t bytes = width * depth * 2;
	const PackedByteArray raw = file.decompress(bytes, FileAccess::COMPRESSION_ZSTD);
	if (raw.size() != bytes) {
		UtilityFunctions::push_error(vformat("terrain.bin: zstd data decodes to %d bytes, expected %d (%d x %d int16)",
				raw.size(), bytes, width, depth));
		return {};
	}
	std::vector<int16_t> residuals(size_t(width * depth));
	std::memcpy(residuals.data(), raw.ptr(), size_t(bytes)); // little-endian hosts only (all targets)
	const std::vector<int16_t> q = ot::unpredict(residuals.data(), int(width), int(depth));
	PackedFloat32Array out;
	out.resize(width * depth);
	float *h = out.ptrw();
	for (size_t i = 0; i < q.size(); ++i) {
		h[i] = static_cast<float>(offset + q[i] * step);
	}
	return out;
}

Array TerrainBuilder::build(const PackedFloat32Array &heights, const Dictionary &terrain, const PackedByteArray &classes,
		const Dictionary &ground, const PackedColorArray &palette, const PackedFloat32Array &lamp_heads) {
	last_stats = Dictionary();
	ot::Heightfield hf;
	if (!make_heightfield(heights, terrain, hf)) {
		return {};
	}
	ot::GroundCover gc;
	const bool has_ground = !ground.is_empty();
	if (has_ground && !make_ground_cover(ground, classes, palette, hf, gc)) {
		return {};
	}
	const double min_x = hf.min_x, min_z = hf.min_z; // finite, checked by valid_grid()
	const ot::LampLight lamps(std::vector<float>(lamp_heads.ptr(), lamp_heads.ptr() + lamp_heads.size()), min_x, min_z,
			min_x + (hf.width - 1) * hf.spacing, min_z + (hf.depth - 1) * hf.spacing);

	ot::MeshParams params;
	if (terrain.has("clip")) {
		if (!parse_clip(terrain["clip"], params.quad)) {
			return {};
		}
		params.clip = true;
	}
	if (terrain.has("holes")) {
		// Terrain holes at tunnel portals (structures.bin): [PackedFloat32Array x, z, ...].
		const Variant v = terrain["holes"];
		const Array holes = v.get_type() == Variant::ARRAY ? Array(v) : Array();
		for (int64_t i = 0; i < holes.size(); ++i) {
			const Variant h = holes[i];
			if (h.get_type() != Variant::PACKED_FLOAT32_ARRAY) {
				UtilityFunctions::push_error("terrain: hole " + String::num_int64(i) + " is not a PackedFloat32Array");
				return {};
			}
			const PackedFloat32Array xz = h;
			bool finite = xz.size() >= 6 && xz.size() % 2 == 0 && xz.size() <= 2 * 4096 && i < 1024;
			for (int64_t k = 0; finite && k < xz.size(); ++k) {
				finite = std::isfinite(xz[k]) && std::fabs(xz[k]) <= 1e7;
			}
			if (!finite) {
				UtilityFunctions::push_error("terrain: hole " + String::num_int64(i) +
						" must have 3..4096 finite vertices (and at most 1024 holes)");
				return {};
			}
			params.holes.emplace_back(xz.ptr(), xz.ptr() + xz.size());
		}
	}
	const auto start = std::chrono::steady_clock::now();
	const int threads = int(std::max(1u, std::thread::hardware_concurrency()));
	const std::vector<ot::ChunkMesh> chunks = ot::mesh_terrain(hf, has_ground ? &gc : nullptr, &lamps, params, threads);
	const double mesh_ms = ms_since(start);

	const auto upload = std::chrono::steady_clock::now();
	Array out;
	int64_t vertices = 0, triangles = 0;
	for (const ot::ChunkMesh &c : chunks) {
		const int64_t n = int64_t(c.vertex_count());
		PackedVector3Array pos, nrm;
		PackedColorArray col;
		PackedInt32Array idx;
		pos.resize(n);
		nrm.resize(n);
		col.resize(n);
		idx.resize(int64_t(c.indices.size()));
		Vector3 *p = pos.ptrw();
		Vector3 *q = nrm.ptrw();
		Color *k = col.ptrw();
		for (int64_t i = 0; i < n; ++i) {
			p[i] = Vector3(c.positions[i * 3], c.positions[i * 3 + 1], c.positions[i * 3 + 2]);
			q[i] = Vector3(c.normals[i * 3], c.normals[i * 3 + 1], c.normals[i * 3 + 2]);
			k[i] = Color(c.colours[i * 4], c.colours[i * 4 + 1], c.colours[i * 4 + 2], c.colours[i * 4 + 3]);
		}
		std::memcpy(idx.ptrw(), c.indices.data(), c.indices.size() * sizeof(int32_t));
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
		d["name"] = vformat("terrain_%d_%d_lod%d", c.row, c.col, c.lod);
		d["lod"] = c.lod;
		d["position"] = Vector3(real_t(c.centre_x), 0.0, real_t(c.centre_z));
		d["mesh"] = mesh;
		out.push_back(d);
		vertices += n;
		triangles += int64_t(c.indices.size() / 3);
	}
	last_stats["mesh_ms"] = mesh_ms;
	last_stats["upload_ms"] = ms_since(upload);
	last_stats["threads"] = threads;
	last_stats["chunks"] = int64_t(chunks.size());
	last_stats["vertices"] = vertices;
	last_stats["triangles"] = triangles;
	return out;
}
