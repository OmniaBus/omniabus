#include "audio/vehicle_synth.h"

#include <algorithm>
#include <cmath>

namespace omnia::audio {

namespace {

constexpr int BLOCK = 32; // filter coefficients follow the parameters every BLOCK samples

} // namespace

// ---------------------------------------------------------------------------------------------
// Road: tyres, wind

void RoadVoice::configure(const RoadConfig &config, float rate) {
	c_ = config;
	rate_ = rate;
	n1_ = Noise(c_.seed * 31u + 1u);
	n2_ = Noise(c_.seed * 37u + 2u);
	n3_ = Noise(c_.seed * 41u + 3u);
	n4_ = Noise(c_.seed * 43u + 4u);
	n5_ = Noise(c_.seed * 47u + 5u);
	speed_.time(0.1f, rate);
	wet_.time(0.5f, rate);
	slip_.time(0.04f, rate);
	wind_.time(0.5f, rate);
	tyre_bp_.bandpass(850.0f, 0.7f, rate);
	tyre_lp_.lowpass(2500.0f, 0.7f, rate);
	rumble_lp_.lowpass(160.0f, 0.7f, rate);
	wet_hp_.highpass(2500.0f, 0.7f, rate);
	wind_bp_.bandpass(300.0f, 0.5f, rate);
	wind_lp_.lowpass(1200.0f, 0.7f, rate);
	squeal_fm_.set(9.0f, rate);
	gust_lp_.set(0.4f, rate);
	block_ = 0;
}

void RoadVoice::render(const RoadParams &p, float *out, int frames) {
	const DenormalGuard denormals;
	const float inv_rate = 1.0f / rate_;
	for (int i = 0; i < frames; ++i) {
		const float v = speed_.step(std::min(std::abs(p.speed), 40.0f));
		const float wet = wet_.step(clamp01(p.wet));
		const float slip = slip_.step(clamp01(p.slip));
		const float wind_extra = wind_.step(std::clamp(p.wind, 0.0f, 30.0f));
		const float air = v + wind_extra;
		const bool refresh = block_ == 0;
		block_ = (block_ + 1) % BLOCK; // wraps: a free-running int would overflow after ~12 h
		if (refresh) {
			tyre_bp_.bandpass(650.0f + 18.0f * v, 0.7f, rate_);
			wind_bp_.bandpass(180.0f + 22.0f * air, 0.5f, rate_);
		}
		const float rel = v / 15.0f; // ~54 km/h = 1
		// Tyre roar: band-limited noise, roughly +9 dB per doubling of speed; rumble from the
		// road texture below 160 Hz.
		float x = 0.2f * std::pow(std::min(rel, 2.0f), 1.5f) * tyre_lp_.run(tyre_bp_.run(n1_.next()) * 2.0f);
		x += 0.3f * std::min(rel, 2.0f) * rumble_lp_.run(n2_.next());
		// Wet road: spray hiss.
		x += 0.16f * wet * std::min(v / 12.0f, 1.8f) * wet_hp_.run(n3_.next());
		x *= c_.tyre_gain * smoothstep(0.05f, 1.5f, v);
		// Tyre squeal at high slip: a wavering tone.
		const float squeal = smoothstep(0.15f, 0.4f, slip) * smoothstep(0.5f, 3.0f, v);
		if (squeal > 0.0f) {
			squeal_phase_ += (920.0f + 60.0f * squeal_fm_.run(n4_.next() * 8.0f)) * inv_rate;
			squeal_phase_ -= std::floor(squeal_phase_);
			x += 0.12f * squeal * c_.tyre_gain * std::sin(TWO_PI * squeal_phase_);
		}
		// Wind: noise whose band rises with the air speed, gusting slowly.
		const float a = std::min(air / 22.0f, 1.6f);
		const float gust = 1.0f + 0.6f * gust_lp_.run(n5_.next() * 6.0f);
		x += c_.wind_gain * 0.32f * a * a * std::sqrt(a) * gust * wind_lp_.run(wind_bp_.run(n4_.next()) * 1.6f);
		out[i] = soft_clip(x);
	}
}

// ---------------------------------------------------------------------------------------------
// Effects

namespace {

struct Effect {
	std::vector<float> s;
	float rate;
	explicit Effect(float seconds, float r) : s(static_cast<std::size_t>(seconds * r), 0.0f), rate(r) {}
	std::size_t n() const { return s.size(); }
	float t(std::size_t i) const { return static_cast<float>(i) / rate; }
};

// Attack-hold-decay envelope, 0..1.
float ahd(float t, float attack, float hold, float tau) {
	if (t < attack) {
		const float u = t / attack;
		return u * u * (3.0f - 2.0f * u);
	}
	if (t < attack + hold) {
		return 1.0f;
	}
	return std::exp(-(t - attack - hold) / tau);
}

// Fades the last `fade` seconds to zero (one-shots must end in silence, not mid-wave).
void fade_out(Effect &e, float fade) {
	const std::size_t m = std::min(e.n(), static_cast<std::size_t>(fade * e.rate));
	for (std::size_t i = 0; i < m; ++i) {
		const float u = static_cast<float>(i) / static_cast<float>(m);
		e.s[e.n() - 1 - i] *= u * u;
	}
}

void normalise(Effect &e, float peak) {
	float m = 0.0f;
	for (float v : e.s) {
		m = std::max(m, std::abs(v));
	}
	if (m > 0.0f) {
		for (float &v : e.s) {
			v *= peak / m;
		}
	}
}

// Air escaping through a valve: high-passed noise, band moving from `fc0` to `fc1`.
void air(Effect &e, Noise &n, float start, float gain, float attack, float hold, float tau, float fc0, float fc1) {
	Biquad bp, hp;
	hp.highpass(900.0f, 0.7f, e.rate);
	for (std::size_t i = 0; i < e.n(); ++i) {
		const float t = e.t(i) - start;
		if (t < 0.0f) {
			continue;
		}
		if (i % BLOCK == 0) {
			const float env = std::exp(-t / (tau + hold + attack));
			bp.bandpass(fc1 + (fc0 - fc1) * env, 0.6f, e.rate);
		}
		e.s[i] += gain * ahd(t, attack, hold, tau) * hp.run(bp.run(n.next()) * 1.5f);
	}
}

// A decaying low tone (thump of a door leaf or a gear engaging).
void thump(Effect &e, Noise &n, float start, float gain, float hz, float tau) {
	Biquad bp;
	bp.bandpass(hz, 3.0f, e.rate);
	for (std::size_t i = 0; i < e.n(); ++i) {
		const float t = e.t(i) - start;
		if (t < 0.0f) {
			continue;
		}
		const float env = ahd(t, 0.002f, 0.0f, tau);
		e.s[i] += gain * env * (std::sin(TWO_PI * hz * t) * 0.8f + bp.run(n.next()) * 1.5f);
	}
}

// A short mechanical click: noise burst into a resonance.
void click(Effect &e, Noise &n, float start, float gain, float hz, float tau) {
	Biquad bp;
	bp.bandpass(hz, 6.0f, e.rate);
	for (std::size_t i = 0; i < e.n(); ++i) {
		const float t = e.t(i) - start;
		if (t < 0.0f) {
			continue;
		}
		// The burst lasts `tau`; the resonance rings out by itself (no gate: a gate would click).
		const float burst = t < tau ? n.next() * (1.0f - t / tau) * smoothstep(0.0f, 0.0004f, t) : 0.0f;
		e.s[i] += gain * (bp.run(burst * 8.0f) + burst * 0.3f);
	}
}

// Makes a buffer of length n + xfade loop seamlessly: the tail is cross-faded (equal power,
// uncorrelated noise) into the head, then dropped.
void make_loop(Effect &e, float xfade_s) {
	const std::size_t xf = static_cast<std::size_t>(xfade_s * e.rate);
	const std::size_t len = e.n() - xf;
	for (std::size_t i = 0; i < xf; ++i) {
		const float u = static_cast<float>(i) / static_cast<float>(xf);
		e.s[i] = e.s[i] * std::sin(0.5f * PI * u) + e.s[len + i] * std::cos(0.5f * PI * u);
	}
	e.s.resize(len);
}

} // namespace

const std::vector<std::pair<std::string, bool>> &effect_names() {
	static const std::vector<std::pair<std::string, bool>> names = {
		{ "brake_release", false }, { "brake_apply", false }, { "parking_brake_on", false },
		{ "parking_brake_off", false }, { "air_purge", false }, { "door_open", false }, { "door_close", false },
		{ "door_closed", false }, { "door_opened", false }, { "relay_on", false }, { "relay_off", false },
		{ "selector", false }, { "shift", false }, { "thunder", false },
		{ "air_flow", true }, { "rain", true }, { "reverse_beep", true },
	};
	return names;
}

std::vector<float> render_effect(const std::string &name, float rate, uint32_t seed) {
	const DenormalGuard denormals; // decaying tails: ~45 ms -> ~27 ms for all effects
	Noise n(seed * 2654435761u + static_cast<uint32_t>(name.size()) * 97u + 13u);
	auto done = [](Effect &e, float peak, float fade) {
		fade_out(e, fade);
		normalise(e, peak);
		return std::move(e.s);
	};
	if (name == "brake_release") { // service brake released at a stop: short "pst"
		Effect e(0.7f, rate);
		air(e, n, 0.0f, 1.0f, 0.006f, 0.05f, 0.12f, 5200.0f, 3200.0f);
		thump(e, n, 0.0f, 0.15f, 90.0f, 0.02f);
		return done(e, 0.7f, 0.15f);
	}
	if (name == "brake_apply") { // air flowing into the brake chambers (quiet)
		Effect e(0.45f, rate);
		air(e, n, 0.0f, 1.0f, 0.04f, 0.04f, 0.09f, 2600.0f, 1800.0f);
		return done(e, 0.3f, 0.12f);
	}
	if (name == "parking_brake_on") { // spring brakes vented: the long "PSSSHT"
		Effect e(1.6f, rate);
		click(e, n, 0.0f, 0.4f, 2400.0f, 0.004f);
		air(e, n, 0.03f, 1.0f, 0.008f, 0.25f, 0.32f, 6000.0f, 3000.0f);
		thump(e, n, 0.03f, 0.2f, 70.0f, 0.04f);
		return done(e, 0.85f, 0.3f);
	}
	if (name == "parking_brake_off") { // chambers filled: a click and a softer hiss
		Effect e(0.8f, rate);
		click(e, n, 0.0f, 0.5f, 2400.0f, 0.004f);
		air(e, n, 0.02f, 0.6f, 0.03f, 0.12f, 0.15f, 3200.0f, 2200.0f);
		return done(e, 0.55f, 0.2f);
	}
	if (name == "air_purge") { // governor cut-out: air dryer blows off under the floor
		Effect e(1.2f, rate);
		air(e, n, 0.0f, 1.0f, 0.003f, 0.08f, 0.22f, 7000.0f, 2800.0f);
		thump(e, n, 0.0f, 0.3f, 60.0f, 0.03f);
		return done(e, 0.9f, 0.3f);
	}
	if (name == "door_open") { // valve hiss, then the leaves swinging out
		Effect e(1.4f, rate);
		air(e, n, 0.0f, 1.0f, 0.01f, 0.08f, 0.16f, 4200.0f, 2600.0f);
		OnePole lp;
		lp.set(140.0f, rate);
		for (std::size_t i = 0; i < e.n(); ++i) {
			const float t = e.t(i);
			e.s[i] += 0.9f * smoothstep(0.05f, 0.25f, t) * (1.0f - smoothstep(0.9f, 1.35f, t)) * lp.run(n.next());
		}
		return done(e, 0.6f, 0.2f);
	}
	if (name == "door_close") { // valve hiss as the leaves start to close
		Effect e(0.9f, rate);
		air(e, n, 0.0f, 1.0f, 0.01f, 0.05f, 0.12f, 3800.0f, 2400.0f);
		return done(e, 0.5f, 0.2f);
	}
	if (name == "door_closed") { // leaves meeting the seals: thump + rattle
		Effect e(0.5f, rate);
		thump(e, n, 0.0f, 1.0f, 75.0f, 0.06f);
		thump(e, n, 0.004f, 0.4f, 160.0f, 0.03f);
		click(e, n, 0.0f, 0.5f, 1800.0f, 0.006f);
		click(e, n, 0.05f, 0.2f, 2300.0f, 0.004f);
		click(e, n, 0.09f, 0.1f, 2100.0f, 0.004f);
		return done(e, 0.8f, 0.15f);
	}
	if (name == "door_opened") { // leaves reaching the end stops
		Effect e(0.3f, rate);
		thump(e, n, 0.0f, 0.6f, 95.0f, 0.04f);
		click(e, n, 0.0f, 0.2f, 1500.0f, 0.005f);
		return done(e, 0.45f, 0.1f);
	}
	if (name == "relay_on" || name == "relay_off") { // indicator relay: tick / tock
		const bool on = name == "relay_on";
		Effect e(0.08f, rate);
		click(e, n, 0.0f, 1.0f, on ? 2100.0f : 1600.0f, on ? 0.004f : 0.005f);
		thump(e, n, 0.0f, 0.15f, on ? 420.0f : 340.0f, 0.006f);
		return done(e, on ? 0.6f : 0.45f, 0.03f);
	}
	if (name == "selector") { // push button of the gear selector
		Effect e(0.08f, rate);
		click(e, n, 0.0f, 1.0f, 3200.0f, 0.003f);
		click(e, n, 0.025f, 0.5f, 2700.0f, 0.003f);
		return done(e, 0.4f, 0.03f);
	}
	if (name == "shift") { // gear engaging in the gearbox
		Effect e(0.25f, rate);
		thump(e, n, 0.0f, 1.0f, 55.0f, 0.05f);
		click(e, n, 0.0f, 0.15f, 900.0f, 0.008f);
		return done(e, 0.5f, 0.08f);
	}
	if (name == "thunder") { // distant rumble with a few rolling bursts
		Effect e(7.0f, rate);
		OnePole lp1, lp2, env_lp;
		lp1.set(260.0f, rate);
		lp2.set(110.0f, rate);
		env_lp.set(3.0f, rate);
		float bursts[5];
		for (float &b : bursts) {
			b = 0.2f + 3.5f * n.uniform01();
		}
		for (std::size_t i = 0; i < e.n(); ++i) {
			const float t = e.t(i);
			float env = 0.0f;
			for (float b : bursts) {
				env += t > b ? std::exp(-(t - b) / 0.9f) * smoothstep(b, b + 0.08f, t) : 0.0f;
			}
			const float roll = 0.6f + 0.4f * env_lp.run(n.next() * 4.0f);
			const float crack = t < 0.6f ? std::exp(-t / 0.15f) * 0.35f : 0.0f;
			e.s[i] = lp2.run(lp1.run(n.next() * 3.0f)) * env * roll + lp1.y * crack;
		}
		return done(e, 0.9f, 1.5f);
	}
	if (name == "air_flow") { // continuous air flow (kneeling): loop
		Effect e(1.0f + 0.2f, rate);
		Biquad bp, hp;
		bp.bandpass(3000.0f, 0.6f, rate);
		hp.highpass(900.0f, 0.7f, rate);
		for (std::size_t i = 0; i < e.n(); ++i) {
			e.s[i] = hp.run(bp.run(n.next()));
		}
		make_loop(e, 0.2f);
		normalise(e, 0.6f);
		return std::move(e.s);
	}
	if (name == "rain") { // rain on the road and the roof: dense patter, loop
		Effect e(2.0f + 0.3f, rate);
		Biquad lp, drop;
		lp.lowpass(5000.0f, 0.7f, rate);
		drop.bandpass(2800.0f, 4.0f, rate);
		OnePole hum;
		hum.set(400.0f, rate);
		for (std::size_t i = 0; i < e.n(); ++i) {
			const float impulse = n.uniform01() < 600.0f / rate ? n.next() * 6.0f : 0.0f;
			e.s[i] = 0.5f * lp.run(n.next()) + drop.run(impulse) + 0.6f * hum.run(n.next());
		}
		make_loop(e, 0.3f);
		normalise(e, 0.5f);
		return std::move(e.s);
	}
	if (name == "reverse_beep") { // reversing beeper: 0.5 s tone, 0.5 s pause, loop
		Effect e(1.0f, rate);
		for (std::size_t i = 0; i < e.n(); ++i) {
			const float t = e.t(i);
			const float env = smoothstep(0.0f, 0.012f, t) * (1.0f - smoothstep(0.488f, 0.5f, t));
			const float ph = TWO_PI * 1250.0f * t;
			e.s[i] = env * (std::sin(ph) + 0.25f * std::sin(3.0f * ph));
		}
		normalise(e, 0.6f);
		return std::move(e.s);
	}
	return {};
}

} // namespace omnia::audio
