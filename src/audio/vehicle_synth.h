#pragma once
// Procedural vehicle sounds besides the engine (audio/engine_voice.h), no recordings: a road voice
// that runs continuously from live parameters, and one-shot / loop effects rendered once.
// Pure C++ without Godot includes (tests/sim/test_audio.cpp). Voices never allocate while
// rendering; parameters are targets that the voice approaches smoothly (no zipper noise, no
// clicks when the simulation jumps, e.g. at a gear change).

#include <cstdint>
#include <string>
#include <vector>

#include "audio/dsp.h"

namespace omnia::audio {

// Live inputs of the road voice.
struct RoadParams {
	float speed = 0.0f; // m/s, magnitude
	float wet = 0.0f; // road wetness 0..1
	float slip = 0.0f; // tyre slip 0..1 (squeal from ~0.15)
	float wind = 0.0f; // extra wind speed of the weather against the bus, m/s
};

struct RoadConfig {
	float tyre_gain = 1.0f;
	float wind_gain = 1.0f;
	uint32_t seed = 7;
};

class RoadVoice {
public:
	void configure(const RoadConfig &config, float rate);
	void render(const RoadParams &p, float *out, int frames);

private:
	RoadConfig c_;
	float rate_ = 48000.0f;
	Noise n1_{ 11 }, n2_{ 12 }, n3_{ 13 }, n4_{ 14 }, n5_{ 15 };
	Smoothed speed_, wet_, slip_, wind_;
	Biquad tyre_bp_, tyre_lp_, rumble_lp_, wet_hp_, wind_bp_, wind_lp_;
	OnePole squeal_fm_, gust_lp_;
	float squeal_phase_ = 0.0f;
	int block_ = 0;
};

// Effects rendered once (mono, peak <= 0.9). Loops ("loop" in effect_names) are seamless.
// Unknown names return an empty buffer.
std::vector<float> render_effect(const std::string &name, float rate, uint32_t seed = 1);
// Names accepted by render_effect, and whether each is a loop.
const std::vector<std::pair<std::string, bool>> &effect_names();

} // namespace omnia::audio
