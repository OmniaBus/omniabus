#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

namespace omnia::terrain {

// Hard ground surfaces (tile part surface.bin, contract/ground): one RGBA8 texel per raster cell,
// channel k = 255 where the cell's surface type is k + 1 (1 paved, 2 paving, 3 gravel, 4 sand),
// else 0; grass (type 0) and unknown types leave all four at 0. Linearly filtered and mipmapped,
// the channels are each type's coverage around a point, so the ground shader gets the type
// (largest coverage) and the averaged look far away from one texture fetch.
// `cells`: palette index per cell; `types`: surface type per palette index (indices beyond it are
// grass). Returns 4 bytes per cell in the order of `cells`.
std::vector<uint8_t> surface_cover(const uint8_t *cells, size_t count, const uint8_t *types, size_t type_count);

} // namespace omnia::terrain
