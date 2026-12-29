#pragma once
// Origin: derived from "diesel_synth" by Peter Buchegger (C++ port of his Python reference,
// v7.8 baseline tuning, hand-tuned by ear). Used and published here under GPL-3.0-or-later with
// the author's permission (2026-12-29); see CREDITS.md.
//
// Heavy-diesel engine voice: firing oscillator + firing envelope, combustion
// knock (accumulating burst envelope x low-passed Gaussian noise), exhaust resonator (resonant
// low-pass tracking 1.8 x the firing frequency), mechanical noise (narrow/wide band-pass by
// load, pulsed by the firing envelope), body rumble (35 Hz resonance), turbo whine, shift dip,
// mixer with a soft-knee limiter. Starter and reverse beep are not part of the engine voice.
//
// Differences to the original, all for the game: our own noise generator (Irwin-Hall Gaussian
// from xorshift instead of mt19937), noise scaled by sqrt(rate / 22050) so band-limited noise
// keeps its level at 48 kHz (the original runs at 22.05 kHz), no RPM tracker / powertrain /
// state machines (the simulation provides rpm, load and gear). `adapted` adds what the bus
// needs on top of the original tuning (see DieselConfig::adapted).
//
// Pure C++, no Godot includes, no allocation while rendering.

#include <cstdint>

#include "audio/dsp.h"

namespace omnia::audio {

struct DieselConfig {
	int cylinders = 6;
	// The original tuning (diesel_synth config.hpp, v7.8 baseline).
	float firing_am_tau = 0.015f, firing_am_baseline = 0.20f;
	float shift_dip_depth = 0.22f, shift_attack_s = 0.050f, shift_hold_s = 0.080f, shift_release_s = 0.080f;
	float turbo_base_hz = 1500.0f, turbo_max_hz = 3500.0f, turbo_spool_threshold = 0.05f, turbo_gain = 0.11f;
	float knock_decay_tau = 0.028f, knock_noise_cutoff = 1500.0f, knock_q = 0.70710678f;
	float mech_low = 350.0f, mech_high_idle = 1250.0f, mech_high_full = 2200.0f, mech_q = 0.70710678f;
	float mech_gain_idle = 0.050f, mech_gain_full = 1.5f, mech_gate_low = 100.0f, mech_gate_high = 400.0f;
	float rumble_fc = 35.0f, rumble_q = 2.0f, rumble_noise_lp = 80.0f, rumble_load_exp = 1.5f, rumble_gain = 0.78f;
	float exhaust_fc_mult = 1.8f, exhaust_fc_min = 60.0f, exhaust_fc_max = 600.0f, exhaust_fc_tau = 0.050f,
		  exhaust_q = 1.5f;
	int exhaust_block = 64;
	float mix_knock_idle = 0.64f, mix_knock_full = 1.07f, mix_exhaust = 0.55f, mix_mech = 0.32f, mix_turbo = 0.27f,
		  mix_rumble = 0.78f;
	float gear_knock_boost = 1.18f, exhaust_load_boost = 0.4f, on_gate_offset = 30.0f, on_gate_span = 60.0f;
	float fixed_gain = 0.19f, load_curve_exp = 1.5f, peak_dbfs = -1.0f, knee_ratio = 0.85f;
	// Game adaptation (false = the original behaviour, only fed from the simulation):
	// - per-cylinder unevenness of the knock (the Python reference has it, the C++ port dropped it),
	// - the turbo spools with lag and its pitch also rises with rpm, its gate is smooth (no step),
	// - overrun (fuel cut at speed) takes knock and exhaust down instead of sounding like idle,
	// - drivetrain whine, converter churn and the air compressor from the game's model are added.
	bool adapted = false;
	float cylinder_variation = 0.12f; // adapted: knock amplitude spread between cylinders
	float overrun_knock = 0.45f; // adapted: knock/exhaust level at full overrun (rpm well above idle)
	float idle_rpm = 600.0f, max_rpm = 2300.0f;
	// Top-end low-pass at rates above 30 kHz: one 2nd-order stage at 6.5 kHz keeps every 1/3-octave
	// band from 160 Hz to 6.3 kHz within 0.5 dB of the original at 22.05 kHz (measured).
	float top_fc = 6500.0f, top_q = 0.6f;
	// The original's powertrain: load = pedal x drive_load_max in gear, x free_rev_load in neutral.
	float drive_load_max = 0.75f, free_rev_load = 0.20f;
	float gain = 1.0f; // [sound.engine] volume
	// adapted: level match to the game's previous engine voice over the scripted drive (the original
	// is ~3.4 LU louder, and its limiter then works on every full-load peak).
	float adapted_level = 0.68f;
	float turbo_volume = 1.0f; // [sound.engine] turbo
	float drivetrain_gain = 1.0f;
	uint32_t seed = 1;
};

struct DieselParams {
	float rpm = 600.0f;
	float pedal = 0.0f; // accelerator after the speed limiter and governor cut, 0..1
	float running = 1.0f;
	int gear = 0; // 0 neutral, else in gear (shift dip on a change between forward gears)
	float fuel = 0.0f; // adapted: fuel after the governors (overrun = 0 at speed)
	float turbine_rpm = 0.0f, axle_rpm = 0.0f, drive_torque = 0.0f, converter_slip = 0.0f, compressor = 0.0f;
};

class DieselVoice {
public:
	void configure(const DieselConfig &config, float rate);
	void render(const DieselParams &p, float *out, int frames);

private:
	float gauss(Noise &n);

	DieselConfig c_;
	float rate_ = 48000.0f;
	float noise_scale_ = 1.0f;
	Noise knock_noise_{ 1 }, mech_noise_{ 2 }, rumble_noise_{ 3 }, var_noise_{ 4 }, drive_noise_{ 5 };
	float phase_ = 0.0f;
	int cyl_ = 0;
	float cyl_gain_[16] = {};
	float env_samples_ = 0.0f, env_tau_samples_ = 1.0f;
	bool env_started_ = false;
	float knock_env_ = 0.0f, knock_decay_ = 0.0f, knock_amp_ = 1.0f;
	Biquad knock_lp_, exhaust_lp_, mech_narrow_, mech_wide_, rumble_lp_;
	float mech_wide_load_ = -1.0f;
	float exhaust_fc_ = 0.0f, exhaust_sa_ = 0.0f;
	int exhaust_counter_ = 0;
	float rumble_noise_state_ = 0.0f, rumble_alpha_ = 0.0f;
	float turbo_phase_ = 0.0f;
	int shift_t_ = -1, shift_attack_ = 1, shift_hold_ = 0, shift_release_ = 1;
	int last_gear_ = 0;
	float ceiling_ = 1.0f, knee_ = 0.85f;
	Smoothed rpm_, load_, running_, fuel_, boost_, turbo_amp_, comp_, slip_, torque_, whine_hz_, axle_hz_;
	float whine_phase_ = 0.0f, axle_phase_ = 0.0f, comp_phase_ = 0.0f, comp_env_ = 0.0f, comp_decay_ = 0.0f;
	Biquad comp_bp_;
	OnePole churn_lp_;
	Biquad top_lp_; // above 30 kHz rates: the original's darker top end (its filters fold at 11 kHz)
	bool top_ = false;
};

} // namespace omnia::audio
