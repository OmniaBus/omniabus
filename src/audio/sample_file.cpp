#include "audio/sample_file.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

namespace omnia::audio {

namespace {

uint32_t u16(const uint8_t *p) {
	return static_cast<uint32_t>(p[0]) | static_cast<uint32_t>(p[1]) << 8;
}

uint32_t u32(const uint8_t *p) {
	return u16(p) | u16(p + 2) << 16;
}

uint64_t u64(const uint8_t *p) {
	return static_cast<uint64_t>(u32(p)) | static_cast<uint64_t>(u32(p + 4)) << 32;
}

bool fail(std::string &error, const std::string &message) {
	error = message;
	return false;
}

std::string seconds_text(double s) {
	char b[32];
	std::snprintf(b, sizeof b, "%.2f s", s);
	return b;
}

struct WavChunks {
	const uint8_t *data = nullptr;
	std::size_t bytes = 0;
	int channels = 0, bits = 0, rate = 0;
};

bool parse_wav(const uint8_t *d, std::size_t size, WavChunks &w, std::string &error) {
	bool have_format = false;
	std::size_t pos = 12;
	while (size - pos >= 8) {
		const uint8_t *chunk = d + pos;
		const std::size_t length = u32(chunk + 4);
		pos += 8;
		if (length > size - pos) {
			return fail(error, "WAV: cut off (a chunk is longer than the file)");
		}
		if (std::memcmp(chunk, "fmt ", 4) == 0) {
			if (length < 16) {
				return fail(error, "WAV: broken format chunk");
			}
			const uint8_t *f = d + pos;
			uint32_t tag = u16(f);
			if (tag == 0xfffe && length >= 40) {
				tag = u16(f + 24); // WAVE_FORMAT_EXTENSIBLE: the real format is in the sub-format
			}
			w.channels = static_cast<int>(u16(f + 2));
			w.rate = static_cast<int>(std::min<uint32_t>(u32(f + 4), 1u << 30));
			w.bits = static_cast<int>(u16(f + 14));
			if (tag != 1 || (w.bits != 16 && w.bits != 24)) {
				return fail(error, "WAV: only PCM with 16 or 24 bit is supported");
			}
			if (u16(f + 12) != static_cast<uint32_t>(w.channels * w.bits / 8)) {
				return fail(error, "WAV: broken format chunk");
			}
			have_format = true;
		} else if (std::memcmp(chunk, "data", 4) == 0) {
			if (!have_format) {
				return fail(error, "WAV: no format before the data");
			}
			w.data = d + pos;
			w.bytes = length;
			return true;
		}
		pos += length;
		pos += (length & 1) != 0 && pos < size ? 1 : 0; // chunks are padded to even length
	}
	return fail(error, "WAV: no sound data");
}

bool parse_ogg(const uint8_t *d, std::size_t size, SoundInfo &out, std::string &error) {
	std::size_t pos = 0;
	uint32_t serial = 0;
	bool first = true, last = false;
	uint64_t end = 0;
	while (pos < size) {
		if (size - pos < 27 || std::memcmp(d + pos, "OggS", 4) != 0 || d[pos + 4] != 0) {
			return fail(error, "Ogg: broken page");
		}
		const uint8_t *page = d + pos;
		const std::size_t segments = page[26];
		if (size - pos - 27 < segments) {
			return fail(error, "Ogg: cut off");
		}
		std::size_t body = 0;
		for (std::size_t i = 0; i < segments; ++i) {
			body += page[27 + i];
		}
		if (size - pos - 27 - segments < body) {
			return fail(error, "Ogg: cut off");
		}
		const uint8_t *b = page + 27 + segments;
		if (first) {
			// Vorbis identification header: 1 "vorbis", version 0, channels, rate, ...
			if (body < 30 || b[0] != 1 || std::memcmp(b + 1, "vorbis", 6) != 0 || u32(b + 7) != 0) {
				return fail(error, "Ogg: not Vorbis (Opus, FLAC and others are not supported)");
			}
			serial = u32(page + 14);
			out.channels = b[11];
			out.rate = static_cast<int>(std::min<uint32_t>(u32(b + 12), 1u << 30));
			first = false;
		} else if (last || u32(page + 14) != serial) {
			return fail(error, "Ogg: more than one stream in the file");
		}
		const uint64_t granule = u64(page + 6);
		if (granule != UINT64_MAX) { // -1: no packet ends on this page
			if (granule < end) {
				return fail(error, "Ogg: broken time stamps");
			}
			end = granule;
		}
		last = (page[5] & 4) != 0;
		pos += 27 + segments + body;
	}
	if (first || !last) {
		return fail(error, "Ogg: cut off");
	}
	out.frames = end;
	return true;
}

} // namespace

bool probe_sound(const uint8_t *data, std::size_t size, bool loop, SoundInfo &out, std::string &error) {
	out = SoundInfo();
	if (size > MAX_SOUND_FILE_BYTES) {
		return fail(error, "larger than " + std::to_string(MAX_SOUND_FILE_BYTES >> 20) + " MiB");
	}
	if (size >= 12 && std::memcmp(data, "RIFF", 4) == 0 && std::memcmp(data + 8, "WAVE", 4) == 0) {
		WavChunks w;
		if (!parse_wav(data, size, w, error)) {
			return false;
		}
		out.format = SoundInfo::Format::WAV;
		out.channels = w.channels;
		out.rate = w.rate;
		out.bits = w.bits;
		out.frames = w.channels > 0 ? w.bytes / static_cast<std::size_t>(w.channels * w.bits / 8) : 0;
	} else if (size >= 4 && std::memcmp(data, "OggS", 4) == 0) {
		out.format = SoundInfo::Format::OGG_VORBIS;
		if (!parse_ogg(data, size, out, error)) {
			return false;
		}
	} else {
		return fail(error, "neither WAV nor Ogg Vorbis");
	}
	if (out.channels != 1 && out.channels != 2) {
		return fail(error, std::to_string(out.channels) + " channels (mono or stereo only)");
	}
	if (out.rate < MIN_SOUND_RATE || out.rate > MAX_SOUND_RATE) {
		return fail(error, "sample rate " + std::to_string(out.rate) + " Hz (" + std::to_string(MIN_SOUND_RATE) + " to " +
				std::to_string(MAX_SOUND_RATE) + " Hz)");
	}
	const double max = loop ? MAX_LOOP_SECONDS : MAX_SHOT_SECONDS;
	const double min = loop ? MIN_LOOP_SECONDS : 0.0;
	if (out.frames == 0 || out.seconds() < min || out.seconds() > max) {
		return fail(error, seconds_text(out.seconds()) + " long (" + (loop ? "loops: " + seconds_text(min) + " to " : "at most ") +
				seconds_text(max) + ")");
	}
	return true;
}

bool decode_wav(const uint8_t *data, std::size_t size, std::vector<float> &out, std::string &error) {
	out.clear();
	WavChunks w;
	if (size < 12 || !parse_wav(data, size, w, error)) {
		return size < 12 ? fail(error, "WAV: cut off") : false;
	}
	if (w.channels < 1 || w.channels > 2) {
		return fail(error, "WAV: mono or stereo only");
	}
	const std::size_t width = static_cast<std::size_t>(w.bits / 8);
	const std::size_t frames = w.bytes / (width * static_cast<std::size_t>(w.channels));
	out.resize(frames);
	const uint8_t *p = w.data;
	for (std::size_t i = 0; i < frames; ++i) {
		float sum = 0.0f;
		for (int c = 0; c < w.channels; ++c, p += width) {
			const uint32_t top = width == 2 ? u16(p) << 16 : (u16(p) | static_cast<uint32_t>(p[2]) << 16) << 8;
			sum += static_cast<float>(static_cast<int32_t>(top)) * (1.0f / 2147483648.0f);
		}
		out[i] = sum / static_cast<float>(w.channels);
	}
	return true;
}

float loop_seam(const std::vector<float> &x) {
	if (x.size() < 2) {
		return 0.0f;
	}
	float inside = 1e-4f;
	for (std::size_t i = 1; i < x.size(); ++i) {
		inside = std::max(inside, std::fabs(x[i] - x[i - 1]));
	}
	return std::fabs(x.front() - x.back()) / inside;
}

void crossfade_loop(std::vector<float> &x, std::size_t fade) {
	fade = std::min(fade, x.size() / 4);
	const std::size_t length = x.size() - fade;
	for (std::size_t i = 0; i < fade; ++i) {
		const float u = static_cast<float>(i) / static_cast<float>(fade);
		x[i] = x[i] * u + x[length + i] * (1.0f - u);
	}
	x.resize(length);
}

} // namespace omnia::audio
