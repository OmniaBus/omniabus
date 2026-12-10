#include "surface_cover.h"

namespace omnia::terrain {

std::vector<uint8_t> surface_cover(const uint8_t *cells, size_t count, const uint8_t *types, size_t type_count) {
	std::vector<uint8_t> out(count * 4, 0);
	for (size_t i = 0; i < count; ++i) {
		const uint8_t t = cells[i] < type_count ? types[cells[i]] : 0;
		if (t >= 1 && t <= 4) {
			out[i * 4 + (t - 1)] = 255;
		}
	}
	return out;
}

} // namespace omnia::terrain
