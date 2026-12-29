#pragma once
// Sound files of vehicle packages (sounds/*.wav, *.ogg). The files come from mods and are
// untrusted: every size is checked against the bytes that are really there, and the limits below
// are checked before anything is decoded or allocated. Pure C++, no Godot includes.
//
// WAV (PCM 16 or 24 bit) is decoded here. For Ogg Vorbis only the container is read: channels,
// rate and length, so an over-long file never reaches the decoder (Godot's libvorbis).

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace omnia::audio {

// The same numbers stand in docs/formats/bus-package-v0.md and tools/validate_bus_package.py.
constexpr std::size_t MAX_SOUND_FILE_BYTES = 8u << 20;
constexpr int MIN_SOUND_RATE = 22050, MAX_SOUND_RATE = 48000; // Hz
constexpr double MIN_LOOP_SECONDS = 0.5, MAX_LOOP_SECONDS = 20.0, MAX_SHOT_SECONDS = 10.0;
constexpr std::size_t MAX_DECODED_BYTES = 64u << 20; // all sounds of a package together, as floats

struct SoundInfo {
	enum class Format { WAV, OGG_VORBIS };
	Format format = Format::WAV;
	int channels = 0;
	int rate = 0; // Hz
	int bits = 0; // WAV only
	uint64_t frames = 0;
	double seconds() const { return rate > 0 ? static_cast<double>(frames) / rate : 0.0; }
};

// Reads the header of a WAV or Ogg Vorbis file (told apart by content, not by name) and checks it
// against the limits. `loop` picks the length limits. False + a message for the modder if refused.
bool probe_sound(const uint8_t *data, std::size_t size, bool loop, SoundInfo &out, std::string &error);

// Decodes a WAV that probe_sound() accepted to mono floats in [-1, 1].
bool decode_wav(const uint8_t *data, std::size_t size, std::vector<float> &out, std::string &error);

// How a loop's end meets its start: the step across the seam relative to the largest step inside.
// Up to ~1 is seamless; clearly above that it clicks once per turn.
float loop_seam(const std::vector<float> &x);
// Blends the end of a loop into its start (`fade` frames, shortens it by as much).
void crossfade_loop(std::vector<float> &x, std::size_t fade);
constexpr float MAX_LOOP_SEAM = 1.5f; // above it the game crossfades the loop and the checker warns

} // namespace omnia::audio
