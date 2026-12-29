#pragma once
// Procedural vehicle sounds (no recordings): a diesel engine + drivetrain voice and a road voice
// that run continuously from live parameters, and one-shot / loop effects rendered once.
// Pure C++ without Godot includes (tests/sim/test_audio.cpp). Voices never allocate while
// rendering; parameters are targets that the voice approaches smoothly (no zipper noise, no
// clicks when the simulation jumps, e.g. at a gear change).

#include <cstdint>
#include <string>
#include <vector>

#include "audio/dsp.h"

namespace omnia::audio {

// Fixed per-vehicle character of the engine voice ([sound.engine] / [sound.drivetrain]).
struct EngineConfig {
	int cylinders = 6; // 4-stroke, even firing
	float idle_rpm = 600.0f; // only shapes the sound (clatter/lope are strongest near idle)
	float max_rpm = 2300.0f; // governed speed: scales the rpm-dependent parts
	float engine_gain = 1.0f;
	float turbo_gain = 1.0f;
	float drivetrain_gain = 1.0f;
	uint32_t seed = 1;
};

// Live inputs of the engine voice (targets, set every physics tick).
struct EngineParams {
	float rpm = 600.0f; // crankshaft
	float load = 0.1f; // fuel 0 (overrun, fuel cut) .. 1 (full load)
	float running = 1.0f; // 0 = engine off (fades out), 1 = running
	float turbine_rpm = 0.0f; // gearbox input (converter turbine), signed
	float axle_rpm = 0.0f; // driven axle, signed (final-drive whine)
	float drive_torque = 0.0f; // |axle torque| / its rough maximum, 0..1 (gear whine level)
	float converter_slip = 0.0f; // 0 locked/coupled .. 1 stalled, weighted by pump load
	float compressor = 0.0f; // 0 off .. 1 air compressor pumping
};

class EngineVoice {
public:
	void configure(const EngineConfig &config, float rate);
	// Adds nothing, overwrites `out` with `frames` mono samples in [-1, 1].
	void render(const EngineParams &p, float *out, int frames);
	float rate() const { return rate_; }

private:
	void fire(float load, float rpm);
	void update_filters(float load, float rpm);

	EngineConfig c_;
	float rate_ = 48000.0f;
	Noise noise_{ 1 }, noise2_{ 2 }, noise3_{ 3 };
	float cyl_gain_[16] = {};
	int cyl_ = 0;
	float phase_ = 0.0f, interval_ = 1.0f;
	// Exhaust pulse: an impulse into two leaky integrators (difference = smooth pulse).
	float pulse_d_ = 0.0f, pulse_r_ = 0.0f, decay_d_ = 0.0f, decay_r_ = 0.0f;
	float knock_ = 0.0f, knock_decay_ = 0.0f;
	Smoothed rpm_, load_, running_, boost_, comp_, slip_, torque_, whine_hz_, axle_hz_;
	float boost_up_k_ = 0.0f, boost_down_k_ = 0.0f;
	Biquad res_[3], direct_, knock_bp_, mech_bp_, hiss_hp_, comp_bp_;
	OnePole fan_lp_, churn_lp_;
	HighPass1 dc_;
	float turbo_phase_ = 0.0f, whine_phase_ = 0.0f, axle_phase_ = 0.0f, comp_phase_ = 0.0f;
	float comp_env_ = 0.0f, comp_decay_ = 0.0f;
	int block_ = 0;
};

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
