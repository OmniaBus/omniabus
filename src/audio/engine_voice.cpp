// Derived from "diesel_synth" by Peter Buchegger, GPL-3.0-or-later with the author's permission
// (see engine_voice.h and CREDITS.md).
#include "audio/engine_voice.h"

#include <algorithm>
#include <cmath>

namespace omnia::audio {

namespace {

constexpr int BLOCK = 32;
constexpr float TONE_REF = 0.30f; // the hum level the saturation was tuned at

struct Partial {
	float order; // per crank revolution
	float amp;
};

// Even-firing six: energy sits on 3, 6, 9, ...; the half orders between them are what is left of
// the cylinders' differences.
constexpr Partial HUM[] = { { 1.5f, 0.05f }, { 3.0f, 1.0f }, { 4.5f, 0.05f }, { 6.0f, 0.62f }, { 9.0f, 0.36f },
	{ 12.0f, 0.22f }, { 15.0f, 0.12f }, { 18.0f, 0.07f } };
constexpr Partial GROWL[] = { { 1.5f, 0.35f }, { 4.5f, 0.55f }, { 6.0f, 0.40f }, { 7.5f, 0.50f }, { 9.0f, 0.45f },
	{ 10.5f, 0.32f }, { 12.0f, 0.38f }, { 13.5f, 0.20f }, { 15.0f, 0.28f }, { 18.0f, 0.22f }, { 21.0f, 0.15f },
	{ 24.0f, 0.10f } };

template <std::size_t N>
void fill(float *t, int n, const Partial (&partials)[N], float order_scale, Noise phases) {
	for (int i = 0; i <= n; ++i) {
		t[i] = 0.0f;
	}
	for (const Partial &q : partials) {
		// Whole harmonics of the cycle (half orders of the crank), so the table loops exactly.
		const float h = std::max(1.0f, std::round(2.0f * q.order * order_scale));
		const float ph = TWO_PI * phases.uniform01(); // spread phases: a hum, not a pulse train
		for (int i = 0; i <= n; ++i) {
			t[i] += q.amp * std::sin(TWO_PI * h * static_cast<float>(i % n) / static_cast<float>(n) + ph);
		}
	}
}

} // namespace

EngineCharacter EngineCharacter::shaped(const EngineTraits &t) const {
	EngineCharacter c = *this;
	c.hum *= t.hum;
	const float saturated = std::min(t.growl, 1.0f);
	c.growl *= saturated;
	c.drive = 1.0f + (drive - 1.0f) * saturated;
	c.growl_extra = growl * std::max(t.growl - 1.0f, 0.0f);
	c.combustion *= t.clatter;
	c.mech *= t.clatter;
	c.jitter *= t.roughness;
	c.fire_spread *= t.roughness;
	const float open = std::exp2(1.0f - t.muffling); // every step of muffling halves the cut-offs
	c.combustion_lp *= open;
	c.top_lp *= open;
	c.fan *= t.fan;
	c.whine *= t.whine * t.whine; // the default is close to inaudible: 2 = +12 dB, 4 = +24 dB
	return c;
}

EngineCharacter EngineCharacter::without_engine() const {
	EngineCharacter c = *this;
	c.hum = c.growl = c.growl_extra = c.combustion = c.mech = c.rumble = c.fan = 0.0f;
	return c;
}

void EngineVoice::configure(const EngineConfig &config, float rate) {
	*this = EngineVoice();
	c_ = config;
	c_.cylinders = std::clamp(c_.cylinders, 1, 16);
	c_.max_rpm = std::max(c_.max_rpm, c_.idle_rpm + 100.0f);
	const EngineCharacter &k = c_.character;
	rate_ = rate;
	noise_scale_ = std::sqrt(rate / 22050.0f);
	comb_noise_ = Noise(c_.seed * 2654435761u + 0xDE5E11u);
	mech_noise_ = Noise(c_.seed * 2246822519u + 0xDE5E12u);
	low_noise_ = Noise(c_.seed * 3266489917u + 0xDE5E15u);
	fan_noise_ = Noise(c_.seed * 374761393u + 0xDE5E17u);
	jitter_noise_ = Noise(c_.seed * 1299709u + 0xDE5E18u);
	var_noise_ = Noise(c_.seed * 668265263u + 0xDE5E16u);
	const float scale = static_cast<float>(c_.cylinders) / 6.0f; // the firing order is cylinders / 2
	fill(hum_table_, TABLE, HUM, scale, Noise(c_.seed * 7919u + 3u));
	fill(growl_table_, TABLE, GROWL, scale, Noise(c_.seed * 104729u + 5u));
	rpm1_.time(0.07f, rate);
	rpm2_.time(0.07f, rate);
	rpm1_.value = rpm2_.value = c_.idle_rpm;
	load_.time(0.15f, rate);
	fuel_.time(0.15f, rate);
	running_.time(0.4f, rate);
	running_.value = 1.0f;
	boost_.time(0.9f, rate);
	comp_.time(0.3f, rate);
	slip_.time(0.2f, rate);
	torque_.time(0.15f, rate);
	whine_hz_.time(0.10f, rate);
	axle_hz_.time(0.05f, rate);
	fire_smooth_.time(0.012f, rate);
	fire_smooth_.value = 1.0f;
	dip_.time(0.05f, rate);
	dip_.value = 1.0f;
	wander_.set(4.0f, rate);
	jitter_[0].set(6.0f, rate);
	jitter_[1].set(6.0f, rate);
	// Unit-variance drift whatever the rate: a one-pole passes a / (2 - a) of white noise power.
	wander_gain_ = std::sqrt((2.0f - wander_.a) / wander_.a);
	const float ja = jitter_[0].a, jb = 1.0f - ja;
	jitter_gain_ = std::sqrt(std::pow(1.0f - jb * jb, 3.0f) / (std::pow(ja, 4.0f) * (1.0f + jb * jb)));
	comb_attack_.set(45.0f, rate); // ~3.5 ms: a swell, not a hit
	comb_decay_ = std::exp(-1.0f / (0.045f * rate));
	comb_lp_[0].lowpass(k.combustion_lp, 0.6f, rate);
	comb_lp_[1].lowpass(k.combustion_lp * 1.6f, 0.6f, rate);
	mech_bp_.bandpass(900.0f, 0.6f, rate);
	top_lp_.lowpass(k.top_lp, 0.6f, rate);
	silencer_.lowpass(260.0f, 0.7f, rate);
	body_[0].bandpass(82.0f, 1.6f, rate);
	body_[1].bandpass(150.0f, 1.8f, rate);
	rumble_lp_.lowpass(38.0f, 1.4f, rate);
	fan_lp_.lowpass(700.0f, 0.6f, rate);
	fan_hi_.set(140.0f, rate);
	turbo_bp_.bandpass(2500.0f, 14.0f, rate);
	comp_bp_.bandpass(210.0f, 1.2f, rate);
	comp_decay_ = std::exp(-1.0f / (0.02f * rate));
	churn_lp_.set(220.0f, rate);
	dc_.set(18.0f, rate);
}

float EngineVoice::table(const float *t, float phase) {
	const float x = phase * static_cast<float>(TABLE);
	const int i = std::min(static_cast<int>(x), TABLE - 1);
	return t[i] + (x - static_cast<float>(i)) * (t[i + 1] - t[i]);
}

float EngineVoice::gauss_unit(Noise &n) {
	return (n.next() + n.next() + n.next() + n.next()) * 0.8660254f;
}

// Level-true at every rate once it is band-limited (white noise power per Hz falls with
// the rate; the levels were tuned at 22.05 kHz).
float EngineVoice::gauss(Noise &n) const {
	return gauss_unit(n) * noise_scale_;
}

void EngineVoice::render(const EngineParams &p, float *out, int frames) {
	const DenormalGuard denormals;
	const EngineCharacter &k = c_.character;
	const float inv_rate = 1.0f / rate_;
	const float cyl = static_cast<float>(c_.cylinders);
	if (p.gear != last_gear_) {
		if (p.gear > 0 && last_gear_ > 0) {
			dip_left_ = 0.22f; // torque reduction while the clutches change over
		}
		last_gear_ = p.gear;
	}
	const float target_load = clamp01(p.pedal) * (p.gear != 0 ? 1.0f : 0.25f);
	const float span = c_.max_rpm - c_.idle_rpm;
	const float rpm_limit = 1.3f * c_.max_rpm; // over-revving stays audible, nonsense does not
	for (int i = 0; i < frames; ++i) {
		const float rpm = rpm2_.step(rpm1_.step(std::clamp(p.rpm, 0.0f, rpm_limit)));
		const float load = load_.step(target_load);
		const float fuel = fuel_.step(clamp01(p.fuel));
		const float running = running_.step(p.running > 0.5f ? 1.0f : 0.0f);
		const float r = clamp01((rpm - c_.idle_rpm) / span);
		// 1 = fuel cut well above idle: combustion is gone, only the machine turns.
		const float overrun = clamp01((rpm - c_.idle_rpm - 100.0f) / 250.0f) * (1.0f - clamp01(fuel * 8.0f));
		dip_left_ -= dip_left_ > 0.0f ? inv_rate : 0.0f;
		const float dip = dip_.step(dip_left_ > 0.0f ? 0.7f : 1.0f);
		const float burn = (1.0f - 0.55f * overrun) * dip;

		if (block_ == 0) {
			// The silencer opens with exhaust flow; the turbo tone follows the boost.
			silencer_.lowpass(190.0f + 60.0f * r + 170.0f * load, 0.7f, rate_);
			turbo_bp_.bandpass(1900.0f + 1900.0f * std::sqrt(boost_.value) + 500.0f * r, 14.0f, rate_);
		}
		block_ = (block_ + 1) % BLOCK;

		// Firing clock: one table pass per engine cycle.
		cycle_ += rpm / 120.0f * inv_rate;
		const bool wrapped = cycle_ >= 1.0f; // a single cylinder fires here and nowhere else
		cycle_ -= std::floor(cycle_);
		const int cyl_now = static_cast<int>(cycle_ * cyl);
		if (wrapped || cyl_now != last_cyl_) {
			last_cyl_ = cyl_now;
			fire_gain_ = 1.0f + k.fire_spread * var_noise_.next(); // small, no limping
			comb_env_ += rpm > 60.0f ? 1.0f : 0.0f;
		}
		const float fire = fire_smooth_.step(fire_gain_);

		// Exhaust note.
		// Combustion never repeats exactly: timing and strength drift by a few percent, which
		// spreads each order into a narrow band (a perfectly periodic note sounds like an organ).
		const float wander = 1.0f + 0.10f * wander_.run(gauss_unit(var_noise_)) * wander_gain_;
		float pos = cycle_ + k.jitter / cyl * jitter_[1].run(jitter_[0].run(gauss_unit(jitter_noise_))) * jitter_gain_;
		pos -= std::floor(pos);
		float hum = k.hum / TONE_REF * table(hum_table_, pos) * (0.32f + 0.68f * load) * (1.0f - 0.25f * r);
		const float growl = table(growl_table_, pos);
		hum += k.growl / TONE_REF * growl * load * (0.5f + 0.5f * r) * 2.0f;
		hum *= fire * wander * burn;
		const float d = 1.0f + (k.drive - 1.0f) * load;
		hum = soft_clip(hum * d) / std::sqrt(d);
		hum += 0.6f / TONE_REF * k.growl_extra * growl * load * (0.5f + 0.5f * r) * fire * wander * burn;
		float x = TONE_REF * (silencer_.run(hum) + 0.5f * body_[0].run(hum) + 0.35f * body_[1].run(hum));

		// Combustion noise: overlapping swells, level independent of the firing rate.
		comb_env_ *= comb_decay_;
		const float per_fire = rpm * cyl / 120.0f * 0.045f; // mean of the envelope
		const float env = comb_attack_.run(comb_env_) / std::max(per_fire, 0.3f);
		const float comb = comb_lp_[1].run(comb_lp_[0].run(gauss(comb_noise_)));
		x += k.combustion * comb * env * (0.5f + 0.9f * load) * (0.8f + 0.5f * r) * burn * 4.0f;

		// Mechanical rustle, steady; fan and intake grow with the rpm.
		x += k.mech * mech_bp_.run(gauss(mech_noise_)) * (0.6f + 0.8f * r + 0.6f * load) * 2.0f;
		const float fan = fan_lp_.run(gauss(fan_noise_));
		x += k.fan * (fan - fan_hi_.run(fan)) * (0.35f + 0.65f * r * r + 0.5f * load * r) * 2.0f;
		x += k.rumble * rumble_lp_.run(gauss(low_noise_)) * (0.4f + 0.8f * load) * burn;

		// Turbo: a breathy whistle, spooling with exhaust flow.
		const float boost = boost_.step(load * (0.3f + 0.7f * r));
		turbo_phase_ += (1900.0f + 1900.0f * std::sqrt(boost) + 500.0f * r) * inv_rate;
		turbo_phase_ -= std::floor(turbo_phase_);
		x += k.turbo * c_.turbo_gain * boost *
				(0.6f * std::sin(TWO_PI * turbo_phase_) + 1.6f * turbo_bp_.run(gauss(fan_noise_)));

		// Gearbox and final drive, converter, air compressor.
		const float torque = torque_.step(clamp01(p.drive_torque));
		const float wh = whine_hz_.step(std::fabs(p.turbine_rpm) / 60.0f * 29.0f);
		whine_phase_ += wh * inv_rate;
		whine_phase_ -= std::floor(whine_phase_);
		const float ah = axle_hz_.step(std::fabs(p.axle_rpm) / 60.0f * 41.0f);
		axle_phase_ += ah * inv_rate;
		axle_phase_ -= std::floor(axle_phase_);
		const float slip = slip_.step(clamp01(p.converter_slip));
		float g = k.whine * smoothstep(200.0f, 900.0f, wh) * (0.35f + torque) * std::sin(TWO_PI * whine_phase_);
		g += 1.3f * k.whine * smoothstep(60.0f, 300.0f, ah) * (0.35f + torque) * std::sin(TWO_PI * axle_phase_);
		g += 0.10f * slip * churn_lp_.run(low_noise_.next()) * noise_scale_;
		x += c_.drivetrain_gain * g;
		const float comp = comp_.step(clamp01(p.compressor));
		comp_phase_ += rpm / 60.0f * inv_rate;
		if (comp_phase_ >= 1.0f) {
			comp_phase_ -= 1.0f;
			comp_env_ += 1.0f;
		}
		comp_env_ *= comp_decay_;
		x += 0.05f * c_.compressor_gain * comp * comp_bp_.run(comp_env_);

		x = top_lp_.run(dc_.run(x)) * running;
		out[i] = to_output(x * c_.engine_gain * k.level);
	}
}

} // namespace omnia::audio
