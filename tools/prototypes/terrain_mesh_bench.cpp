// PROTOTYPE (ADR 0012 measurements) — not part of the GDExtension.
//
// Rough C++ counterpart of terrain_mesh_bench.gd: builds the same terrain chunk arrays
// (positions, normals, colours, indices; 256 m chunks, LOD 4/16/64 m, skirts) from a tile-v0
// terrain.bin, without Godot. GPU upload is not included (see the .gd bench for that).
//
// g++ -O2 -std=c++17 terrain_mesh_bench.cpp -o /tmp/terrain_mesh_bench
// /tmp/terrain_mesh_bench <terrain.bin> <width> <depth> <spacing>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <vector>

struct V3 { float x, y, z; };

int main(int argc, char **argv) {
	if (argc < 5) { std::fprintf(stderr, "usage: %s terrain.bin width depth spacing\n", argv[0]); return 1; }
	const int w = std::atoi(argv[2]), d = std::atoi(argv[3]);
	const float s = std::atof(argv[4]);
	std::vector<float> h(size_t(w) * d);
	std::ifstream(argv[1], std::ios::binary).read(reinterpret_cast<char *>(h.data()), h.size() * 4);
	const int chunk = int(std::lround(256.0 / s));
	const float lod_spacing[3] = {4, 16, 64}, skirt[3] = {2, 6, 15};
	size_t verts = 0, tris = 0, meshes = 0;
	double checksum = 0;
	auto t0 = std::chrono::steady_clock::now();
	for (int r0 = 0; r0 < d - 1; r0 += chunk)
		for (int c0 = 0; c0 < w - 1; c0 += chunk) {
			int r1 = std::min(r0 + chunk, d - 1), c1 = std::min(c0 + chunk, w - 1);
			for (int lod = 0; lod < 3; ++lod) {
				int step = std::max(1, int(std::lround(lod_spacing[lod] / s)));
				std::vector<int> rr, cc;
				for (int r = r0; r <= r1; r += step) rr.push_back(r);
				for (int c = c0; c <= c1; c += step) cc.push_back(c);
				if (rr.back() != r1) rr.push_back(r1);
				if (cc.back() != c1) cc.push_back(c1);
				int nr = rr.size(), nc = cc.size(), n = nr * nc, ring_len = 2 * (nr + nc) - 4;
				std::vector<V3> pos(n + ring_len), nrm(n + ring_len);
				std::vector<uint32_t> col(n + ring_len, 0xff4c8c66u);
				for (int a = 0; a < nr; ++a)
					for (int b = 0; b < nc; ++b) {
						int r = rr[a], c = cc[b];
						int rn = std::max(r - 1, 0), rs = std::min(r + 1, d - 1);
						int cw = std::max(c - 1, 0), ce = std::min(c + 1, w - 1);
						float dx = (h[size_t(r) * w + ce] - h[size_t(r) * w + cw]) / ((ce - cw) * s);
						float dz = (h[size_t(rs) * w + c] - h[size_t(rn) * w + c]) / ((rs - rn) * s);
						float l = 1.0f / std::sqrt(dx * dx + 1 + dz * dz);
						pos[a * nc + b] = {c * s, h[size_t(r) * w + c], r * s};
						nrm[a * nc + b] = {-dx * l, l, -dz * l};
					}
				std::vector<int> ring;
				for (int b = 0; b < nc; ++b) ring.push_back(b);
				for (int a = 1; a < nr; ++a) ring.push_back(a * nc + nc - 1);
				for (int b = nc - 2; b >= 0; --b) ring.push_back((nr - 1) * nc + b);
				for (int a = nr - 2; a > 0; --a) ring.push_back(a * nc);
				for (size_t k = 0; k < ring.size(); ++k) {
					pos[n + k] = pos[ring[k]];
					pos[n + k].y -= skirt[lod];
					nrm[n + k] = nrm[ring[k]];
				}
				std::vector<uint32_t> idx;
				idx.reserve((nr - 1) * (nc - 1) * 6 + ring.size() * 6);
				for (int a = 0; a < nr - 1; ++a)
					for (int b = 0; b < nc - 1; ++b) {
						uint32_t p = a * nc + b;
						idx.insert(idx.end(), {p, p + 1, p + nc, p + 1, p + nc + 1, p + nc});
					}
				for (size_t k = 0; k < ring.size(); ++k) {
					uint32_t k2 = (k + 1) % ring.size();
					idx.insert(idx.end(), {uint32_t(ring[k]), uint32_t(n + k), uint32_t(ring[k2]),
										   uint32_t(ring[k2]), uint32_t(n + k), uint32_t(n + k2)});
				}
				verts += pos.size();
				tris += idx.size() / 3;
				meshes++;
				checksum += pos.back().y + nrm[0].y + idx.back();
			}
		}
	double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
	std::printf("meshed %zu chunk-LODs (%zu verts, %zu tris) in %.1f ms (C++, checksum %.1f)\n", meshes, verts, tris, ms,
				checksum);
	return 0;
}
