// Derived from "diesel_synth" by Peter Buchegger, GPL-3.0-or-later with his permission (see
// diesel_voice.h and CREDITS.md).
#include "audio/diesel_voice.h"

#include <algorithm>
#include <cmath>

namespace omnia::audio {

namespace {

constexpr float REFERENCE_RATE = 22050.0f; // the rate the original was tuned at

float soft_limit(float x, float knee, float ceiling) {
	const float range = ceiling - knee;
	const float a = std::fabs(x);
	if (a <= knee || range < 1e-9f) {
		return range < 1e-9f ? std::clamp(x, -ceiling, ceiling) : x;
	}
	return (x >= 0.0f ? 1.0f : -1.0f) * (knee + range * std::tanh((a - knee) / range));
}

} // namespace

void DieselVoice::configure(const DieselConfig &config, float rate) {
	c_ = config;
	c_.cylinders = std::clamp(c_.cylinders, 1, 16);
	rate_ = rate;
	// White noise through a low-/band-pass: output power scales with 1 / rate. The original ran at
	// 22.05 kHz; this keeps every noise band at the level it was tuned to.
	noise_scale_ = std::sqrt(rate / REFERENCE_RATE);
	knock_noise_ = Noise(c_.seed * 2654435761u + 0xDE5E11u);
	mech_noise_ = Noise(c_.seed * 2246822519u + 0xDE5E12u);
	rumble_noise_ = Noise(c_.seed * 3266489917u + 0xDE5E15u);
	var_noise_ = Noise(c_.seed * 668265263u + 0xDE5E16u);
	drive_noise_ = Noise(c_.seed * 374761393u + 0xDE5E17u);
	Noise spread(c_.seed * 15485863u + 11u);
	for (float &g : cyl_gain_) {
		g = 1.0f + (c_.adapted ? c_.cylinder_variation : 0.0f) * spread.next();
	}
	phase_ = 0.0f;
	cyl_ = 0;
	env_tau_samples_ = c_.firing_am_tau * rate;
	env_samples_ = 0.0f;
	env_started_ = false;
	knock_env_ = 0.0f;
	knock_decay_ = std::exp(-1.0f / (c_.knock_decay_tau * rate));
	knock_lp_ = Biquad();
	knock_lp_.lowpass(c_.knock_noise_cutoff, c_.knock_q, rate);
	exhaust_lp_ = Biquad();
	exhaust_lp_.lowpass(c_.exhaust_fc_min, c_.exhaust_q, rate);
	exhaust_sa_ = 1.0f - std::exp(-1.0f / (c_.exhaust_fc_tau * rate));
	exhaust_fc_ = 0.0f;
	exhaust_counter_ = 0;
	mech_narrow_ = Biquad();
	mech_narrow_.bandpass(0.5f * (c_.mech_low + c_.mech_high_idle), c_.mech_q, rate);
	mech_wide_ = Biquad();
	mech_wide_load_ = -1.0f;
	rumble_lp_ = Biquad();
	rumble_lp_.lowpass(c_.rumble_fc, c_.rumble_q, rate);
	rumble_alpha_ = 1.0f - std::exp(-TWO_PI * c_.rumble_noise_lp / rate);
	rumble_noise_state_ = 0.0f;
	turbo_phase_ = 0.0f;
	shift_attack_ = std::max(1, static_cast<int>(c_.shift_attack_s * rate));
	shift_hold_ = std::max(0, static_cast<int>(c_.shift_hold_s * rate));
	shift_release_ = std::max(1, static_cast<int>(c_.shift_release_s * rate));
	shift_t_ = -1;
	last_gear_ = 0;
	ceiling_ = std::pow(10.0f, c_.peak_dbfs / 20.0f);
	knee_ = ceiling_ * c_.knee_ratio;
	rpm_.time(0.03f, rate);
	load_.time(0.06f, rate);
	running_.time(0.4f, rate);
	fuel_.time(0.1f, rate);
	boost_.time(0.7f, rate);
	turbo_amp_.time(0.05f, rate);
	comp_.time(0.25f, rate);
	slip_.time(0.15f, rate);
	torque_.time(0.1f, rate);
	whine_hz_.time(0.05f, rate);
	axle_hz_.time(0.05f, rate);
	rpm_.value = c_.idle_rpm;
	running_.value = 1.0f;
	comp_decay_ = std::exp(-1.0f / (0.012f * rate));
	comp_bp_ = Biquad();
	comp_bp_.bandpass(320.0f, 2.0f, rate);
	churn_lp_.set(260.0f, rate);
	top_ = rate > 30000.0f;
	top_lp_ = Biquad();
	top_lp_.lowpass(c_.top_fc, c_.top_q, rate);
}

// Gaussian (sigma 1) from four uniforms (Irwin-Hall): white, cheap, bounded.
float DieselVoice::gauss(Noise &n) {
	return (n.next() + n.next() + n.next() + n.next()) * 0.8660254f;
}

void DieselVoice::render(const DieselParams &p, float *out, int frames) {
	const DenormalGuard denormals;
	const float inv_rate = 1.0f / rate_;
	const float half_cyl = 0.5f * static_cast<float>(c_.cylinders);
	const bool shift = p.gear != last_gear_ && p.gear > 0 && last_gear_ > 0;
	if (p.gear != last_gear_) {
		// A change between forward gears dips the fuelling briefly (the original dips on every gear
		// state change; in the bus D/N/R selections already have their own clunk).
		if (shift || !c_.adapted) {
			shift_t_ = 0;
		}
		last_gear_ = p.gear;
	}
	const float gear_coupled = p.gear != 0 ? 1.0f : 0.0f;
	const float rpm_span = std::max(c_.max_rpm - c_.idle_rpm, 100.0f);
	const float target_load = clamp01(p.pedal) * (p.gear != 0 ? c_.drive_load_max : c_.free_rev_load);
	for (int i = 0; i < frames; ++i) {
		const float rpm = rpm_.step(std::clamp(p.rpm, 0.0f, 4000.0f));
		const float load = load_.step(target_load);
		const float running = running_.step(p.running > 0.5f ? 1.0f : 0.0f);
		const float eff_load = std::pow(load, c_.load_curve_exp);

		// Firing oscillator: a trigger each time a cylinder fires.
		const float f_fire = rpm * half_cyl / 60.0f;
		phase_ += f_fire * inv_rate;
		bool trigger = false;
		if (phase_ >= 1.0f) {
			phase_ -= std::floor(phase_);
			trigger = running > 0.02f && rpm > 30.0f;
		}
		// Firing envelope: 1 at a firing, decaying to the baseline.
		if (trigger) {
			env_started_ = true;
			env_samples_ = 0.0f;
			cyl_ = (cyl_ + 1) % c_.cylinders;
		} else if (env_started_) {
			env_samples_ += 1.0f;
		}
		const float env_raw = env_started_ ? std::exp(-env_samples_ / env_tau_samples_) : 0.0f;
		const float f_env = c_.firing_am_baseline + (1.0f - c_.firing_am_baseline) * env_raw;

		// Knock: accumulating burst envelope x low-passed Gaussian noise.
		knock_env_ = knock_decay_ * knock_env_ + (trigger ? cyl_gain_[cyl_] : 0.0f);
		const float knock = knock_env_ * knock_lp_.run(gauss(knock_noise_) * noise_scale_);

		// Exhaust resonator: resonant low-pass on the knock, cut-off tracking the firing frequency.
		const float fc_raw = std::clamp(c_.exhaust_fc_mult * f_fire, c_.exhaust_fc_min, c_.exhaust_fc_max);
		exhaust_fc_ = exhaust_sa_ * fc_raw + (1.0f - exhaust_sa_) * exhaust_fc_;
		if (exhaust_counter_ == 0) {
			exhaust_lp_.lowpass(std::clamp(exhaust_fc_, c_.exhaust_fc_min, c_.exhaust_fc_max), c_.exhaust_q, rate_);
		}
		exhaust_counter_ = (exhaust_counter_ + 1) % std::max(c_.exhaust_block, 1);
		const float exhaust = exhaust_lp_.run(knock);

		// Mechanical noise: narrow band at idle, wide band under load, pulsed by the firing envelope.
		if (std::fabs(eff_load - mech_wide_load_) > 0.05f) {
			mech_wide_load_ = clamp01(eff_load);
			const float high = c_.mech_high_idle + (c_.mech_high_full - c_.mech_high_idle) * mech_wide_load_;
			mech_wide_.bandpass(0.5f * (c_.mech_low + high), c_.mech_q, rate_);
		}
		const float mn = gauss(mech_noise_) * noise_scale_;
		const float bp = mech_narrow_.run(mn) * (1.0f - eff_load) + mech_wide_.run(mn) * eff_load;
		const float gate = clamp01((rpm - c_.mech_gate_low) / (c_.mech_gate_high - c_.mech_gate_low));
		const float mech = bp * (c_.mech_gain_idle + (c_.mech_gain_full - c_.mech_gain_idle) * eff_load) * gate * f_env;

		// Body rumble: low-passed noise pulsed by the firing envelope through a 35 Hz resonance.
		rumble_noise_state_ += rumble_alpha_ * (gauss(rumble_noise_) * noise_scale_ - rumble_noise_state_);
		const float rumble = rumble_lp_.run(rumble_noise_state_ * f_env) * std::pow(load, c_.rumble_load_exp) *
				c_.rumble_gain;

		// Turbo whine.
		float turbo;
		if (c_.adapted) {
			// Spools with lag on exhaust flow (load x rpm), pitch from boost and rpm, smooth gate.
			const float target = clamp01(eff_load * (0.4f + 0.6f * clamp01((rpm - c_.idle_rpm) / rpm_span)));
			const float boost = boost_.step(target);
			const float amp = turbo_amp_.step(boost > c_.turbo_spool_threshold ? boost : 0.0f);
			const float freq = c_.turbo_base_hz + (c_.turbo_max_hz - c_.turbo_base_hz) * std::sqrt(boost);
			turbo_phase_ += freq * inv_rate;
			turbo_phase_ -= std::floor(turbo_phase_);
			turbo = c_.turbo_gain * c_.turbo_volume * amp * std::sin(TWO_PI * turbo_phase_);
		} else if (eff_load >= c_.turbo_spool_threshold) {
			const float freq = std::min(c_.turbo_max_hz,
					c_.turbo_base_hz + (c_.turbo_max_hz - c_.turbo_base_hz) * std::sqrt(eff_load));
			turbo_phase_ += freq * inv_rate;
			turbo_phase_ -= std::floor(turbo_phase_);
			turbo = c_.turbo_gain * eff_load * std::sin(TWO_PI * turbo_phase_);
		} else {
			turbo = 0.0f;
		}

		// Shift dip (trapezoid) on knock and exhaust.
		float s_env = 1.0f;
		if (shift_t_ >= 0) {
			const int t = shift_t_++;
			if (t < shift_attack_) {
				s_env = 1.0f - c_.shift_dip_depth * static_cast<float>(t) / static_cast<float>(shift_attack_);
			} else if (t < shift_attack_ + shift_hold_) {
				s_env = 1.0f - c_.shift_dip_depth;
			} else if (t < shift_attack_ + shift_hold_ + shift_release_) {
				const float u = static_cast<float>(t - shift_attack_ - shift_hold_) / static_cast<float>(shift_release_);
				s_env = 1.0f - c_.shift_dip_depth * (1.0f - u);
			} else {
				shift_t_ = -1;
			}
		}
		float combustion = s_env;
		if (c_.adapted) {
			// Overrun: fuel cut above idle takes the combustion down (at idle the governor fuels).
			const float fuel = fuel_.step(clamp01(p.fuel));
			const float overrun = clamp01((rpm - c_.idle_rpm - 150.0f) / 300.0f) * (1.0f - clamp01(fuel * 8.0f));
			combustion *= 1.0f - (1.0f - c_.overrun_knock) * overrun;
		}

		// Mixer (original weights).
		const float knock_mix = (c_.mix_knock_idle + (c_.mix_knock_full - c_.mix_knock_idle) * eff_load) *
				(1.0f + (c_.gear_knock_boost - 1.0f) * gear_coupled);
		const float on_gate = clamp01((rpm - c_.on_gate_offset) / c_.on_gate_span);
		float bus = knock_mix * knock * combustion + c_.mix_exhaust * (1.0f + c_.exhaust_load_boost * eff_load) * exhaust *
						combustion +
				c_.mix_mech * mech + c_.mix_turbo * turbo + c_.mix_rumble * rumble;
		bus *= on_gate * running;

		if (c_.adapted) {
			// Drivetrain and compressor from the game's model, at the level of the mix bus.
			const float comp = comp_.step(clamp01(p.compressor)) * running;
			comp_phase_ += rpm / 60.0f * inv_rate;
			if (comp_phase_ >= 1.0f) {
				comp_phase_ -= 1.0f;
				comp_env_ += 1.0f;
			}
			comp_env_ *= comp_decay_;
			float d = 2.0f * comp * comp_bp_.run(comp_env_ * (0.6f + 0.4f * drive_noise_.next()));
			const float torque = torque_.step(clamp01(p.drive_torque));
			const float whine_hz = whine_hz_.step(std::fabs(p.turbine_rpm) / 60.0f * 29.0f);
			whine_phase_ += whine_hz * inv_rate;
			whine_phase_ -= std::floor(whine_phase_);
			const float axle_hz = axle_hz_.step(std::fabs(p.axle_rpm) / 60.0f * 41.0f);
			axle_phase_ += axle_hz * inv_rate;
			axle_phase_ -= std::floor(axle_phase_);
			float w = smoothstep(200.0f, 900.0f, whine_hz) * (0.25f + torque) * 0.05f *
					(std::sin(TWO_PI * whine_phase_) + 0.35f * std::sin(2.0f * TWO_PI * whine_phase_));
			w += smoothstep(60.0f, 300.0f, axle_hz) * (0.3f + torque) * 0.04f * std::sin(TWO_PI * axle_phase_);
			const float slip = slip_.step(clamp01(p.converter_slip));
			w += churn_lp_.run(drive_noise_.next()) * 1.6f * slip * running;
			bus += d + c_.drivetrain_gain * w;
		}
		if (top_) {
			bus = top_lp_.run(bus);
		}
		out[i] = soft_limit(bus * c_.fixed_gain * c_.gain * (c_.adapted ? c_.adapted_level : 1.0f), knee_, ceiling_);
	}
}

} // namespace omnia::audio
