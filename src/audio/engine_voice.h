#pragma once
// The bus engine: a silenced even-firing diesel at the far end of a city bus.
//
// Origin: derived from "diesel_synth" by Peter Buchegger (C++ port of his Python reference, v7.8):
// firing clock, combustion noise, mechanical noise, body rumble, turbo, torque dip at the shifts.
// Published here under GPL-3.0-or-later with the author's permission (2026-12-29), see CREDITS.md.
//
// How it is built (each point answers something measured in earlier versions, see the numbers in
// tests/sim/test_audio.cpp):
// - The exhaust note is a hum of engine orders (3rd = firing for six cylinders, 6th, 9th, ... and
//   weak half orders), read from wavetables of one engine cycle. Without it the engine is noise
//   chopped at the firing rate, which reads as an excavator. Timing and strength drift by a few
//   percent: a perfectly periodic note sounds like an organ.
// - Combustion noise swells instead of hitting and passes a silencer; fan and intake are steady.
// - The rpm glides: the simulation steps by ~600 rpm in one tick when the lock-up clutch closes.
//
// Pure C++, no Godot includes, no allocation while rendering.

#include <cstdint>

#include "audio/dsp.h"

namespace omnia::audio {

// What a package may say about its engine ([sound.engine] / [sound.drivetrain]): how much of each
// trait, 1 = the default bus, 0 = none. EngineCharacter::shaped() turns it into DSP values.
struct EngineTraits {
	float hum = 1.0f; // the low, even engine note
	float growl = 1.0f; // rough edge while pulling
	float clatter = 1.0f; // combustion and valve-train noise
	float roughness = 1.0f; // how unevenly it fires
	float muffling = 1.0f; // silencer and engine bay cladding
	float fan = 1.0f; // cooling fan and intake
	float whine = 1.0f; // gearbox and final drive
};

// Everything that makes this engine sound like this engine, in DSP terms. The defaults were chosen
// by ear by the maintainer.
struct EngineCharacter {
	float hum = 0.30f; // order hum level
	float growl = 0.26f; // half orders and upper orders under load
	float growl_extra = 0.0f; // more of them, past the saturation (which would eat the hum instead)
	float jitter = 0.07f; // firing-time drift, share of a firing interval
	float drive = 1.8f; // saturation of the hum under load (warm upper harmonics)
	float combustion = 0.12f; // combustion noise level
	float combustion_lp = 650.0f; // Hz, silencer on the combustion noise
	float mech = 0.034f; // valve train / injection rustle, 0.4-2 kHz
	float rumble = 0.30f; // 38 Hz body
	float fan = 0.11f; // cooling fan + intake, steady noise
	float turbo = 0.018f; // turbo whistle
	float whine = 0.013f; // gearbox and final-drive whine
	float top_lp = 4200.0f; // Hz, everything passes the engine bay cladding
	float level = 0.645f; // balance against tyres and air
	float fire_spread = 0.05f; // strength differences from firing to firing

	EngineCharacter shaped(const EngineTraits &t) const;
	// Only what a recording of the engine leaves to the game: turbo, gearbox, converter, compressor.
	EngineCharacter without_engine() const;
};

// Per-vehicle settings of the engine voice ([engine], [sound.engine], [sound.drivetrain]).
struct EngineConfig {
	int cylinders = 6; // 4-stroke, even firing
	float idle_rpm = 600.0f, max_rpm = 2300.0f; // idle and governed speed
	float engine_gain = 1.0f, turbo_gain = 1.0f, drivetrain_gain = 1.0f, compressor_gain = 1.0f;
	uint32_t seed = 1;
	EngineCharacter character;
};

// Live inputs of the engine voice (targets, set every physics tick).
struct EngineParams {
	float rpm = 600.0f; // crankshaft
	float fuel = 0.3f; // after the governors: 0 = fuel cut .. 1
	float running = 1.0f; // 0 = engine off (fades out), 1 = running
	float turbine_rpm = 0.0f; // gearbox input (converter turbine), signed
	float axle_rpm = 0.0f; // driven axle, signed (final-drive whine)
	float drive_torque = 0.0f; // |axle torque| / its rough maximum, 0..1 (gear whine level)
	float converter_slip = 0.0f; // 0 locked/coupled .. 1 stalled, weighted by pump load
	float compressor = 0.0f; // 0 off .. 1 air compressor pumping
	int gear = 0; // -1 reverse, 0 neutral, 1.. forward (torque dip at the shifts)
	float pedal = 0.0f; // accelerator after speed limiter and governor, 0..1
};

class EngineVoice {
public:
	void configure(const EngineConfig &config, float rate);
	// Overwrites `out` with `frames` mono samples in [-1, 1].
	void render(const EngineParams &p, float *out, int frames);

private:
	static constexpr int TABLE = 2048; // one engine cycle (two crank turns)
	static float table(const float *t, float phase);
	static float gauss_unit(Noise &n);
	float gauss(Noise &n) const;

	EngineConfig c_;
	float rate_ = 48000.0f, noise_scale_ = 1.0f;
	float hum_table_[TABLE + 1] = {}, growl_table_[TABLE + 1] = {};
	Noise comb_noise_{ 1 }, mech_noise_{ 2 }, low_noise_{ 3 }, fan_noise_{ 4 }, var_noise_{ 5 }, jitter_noise_{ 6 };
	float cycle_ = 0.0f; // 0..1 over one engine cycle
	int last_cyl_ = 0;
	float fire_gain_ = 1.0f;
	Smoothed rpm1_, rpm2_, load_, running_, fuel_, boost_, comp_, slip_, torque_, whine_hz_, axle_hz_, fire_smooth_, dip_;
	OnePole jitter_[2], wander_, fan_hi_, comb_attack_, churn_lp_;
	float wander_gain_ = 1.0f, jitter_gain_ = 1.0f;
	float comb_env_ = 0.0f, comb_decay_ = 0.0f;
	Biquad comb_lp_[2], mech_bp_, silencer_, top_lp_, body_[2], rumble_lp_, fan_lp_, turbo_bp_, comp_bp_;
	HighPass1 dc_;
	float turbo_phase_ = 0.0f, whine_phase_ = 0.0f, axle_phase_ = 0.0f, comp_phase_ = 0.0f;
	float comp_env_ = 0.0f, comp_decay_ = 0.0f;
	int last_gear_ = 0;
	float dip_left_ = 0.0f;
	int block_ = 0;
};

} // namespace omnia::audio
