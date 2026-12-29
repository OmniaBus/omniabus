#pragma once
// Origin: derived from "diesel_synth" by Peter Buchegger (see diesel_voice.h and CREDITS.md),
// GPL-3.0-or-later with the author's permission.
//
// City-bus voice built on the same parts (firing clock, combustion noise, mechanical noise, body
// rumble, turbo, shift dip), rebalanced from "machine next to you" to "silenced inline six at the
// far end of a bus". What changed against DieselVoice (measured with tools/sound_drive.sh):
// - A tonal hum: the exhaust note as engine orders (3rd = firing, 6th, 9th, ... plus weak half
//   orders), read from wavetables of one engine cycle. DieselVoice is noise only: its firing
//   order does not stand out from the noise beside it.
// - Combustion noise swells instead of hammering: soft attack, longer overlapping tails.
// - A silencer (low-pass) for combustion noise; separate steady fan/intake noise.
// - The rpm glides (the simulation steps by ~600 rpm in one tick when the lock-up closes).
//
// Pure C++, no Godot includes, no allocation while rendering.

#include <cstdint>

#include "audio/diesel_voice.h"
#include "audio/dsp.h"

namespace omnia::audio {

struct BusDieselConfig {
	int cylinders = 6;
	float idle_rpm = 600.0f, max_rpm = 2300.0f;
	float gain = 1.0f, turbo_volume = 1.0f, drivetrain_gain = 1.0f; // [sound.engine] / [sound.drivetrain]
	uint32_t seed = 1;
	// Character (defaults = calm variant, see calm() / character()).
	float hum = 0.30f; // order hum level
	float growl = 0.10f; // half orders and upper orders under load
	float combustion = 0.085f; // combustion noise level
	float combustion_lp = 480.0f; // Hz, silencer on the combustion noise
	float mech = 0.02f; // valve train / injection rustle, 0.4-2 kHz
	float rumble = 6.0f; // 38 Hz body
	float fan = 0.1f; // cooling fan + intake, steady noise
	float turbo = 0.005f; // turbo whistle
	float whine = 0.004f; // gearbox and final-drive whine
	float jitter = 0.07f; // firing-time drift, share of a firing interval
	float drive = 1.0f; // saturation of the hum under load (warm upper harmonics)
	float top_lp = 2600.0f; // Hz, everything passes the engine bay cladding
	float level = 0.66f; // full load as loud (K-weighted) as DieselVoice adapted, so the mix keeps its balance

	static BusDieselConfig calm() { return BusDieselConfig(); }
	static BusDieselConfig character();
};

class BusDieselVoice {
public:
	void configure(const BusDieselConfig &config, float rate);
	void render(const DieselParams &p, float *out, int frames);

private:
	static constexpr int TABLE = 2048; // one engine cycle (two crank turns)
	float table(const float *t, float phase) const;
	static float gauss_unit(Noise &n);
	float gauss(Noise &n);

	BusDieselConfig c_;
	float rate_ = 48000.0f, noise_scale_ = 1.0f;
	float hum_table_[TABLE + 1] = {}, growl_table_[TABLE + 1] = {};
	Noise comb_noise_{ 1 }, mech_noise_{ 2 }, low_noise_{ 3 }, fan_noise_{ 4 }, var_noise_{ 5 },
			jitter_noise_{ 6 };
	float cycle_ = 0.0f; // 0..1 over one engine cycle
	int last_cyl_ = 0;
	float fire_gain_ = 1.0f;
	Smoothed rpm1_, rpm2_, load_, running_, fuel_, boost_, comp_, slip_, torque_, whine_hz_, axle_hz_, fire_smooth_, dip_;
	OnePole jitter_[2];
	float wander_gain_ = 1.0f, jitter_gain_ = 1.0f;
	OnePole wander_, fan_hi_, comb_attack_, churn_lp_;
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
