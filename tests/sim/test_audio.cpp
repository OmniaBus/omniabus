// Procedural vehicle sounds (src/audio/): no clipping, no clicks, seamless loops, the engine
// pitch follows the rpm and the level follows the load. Nobody listens in CI, so these numbers
// are what keeps the sounds sane.

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

#include "audio/bus_diesel_voice.h"
#include "audio/diesel_voice.h"
#include "audio/vehicle_synth.h"

#include "check.h"
#include "suites.h"

using namespace omnia::audio;
using omnia::sim::test::check;

namespace {

constexpr float RATE = 48000.0f;

float peak(const std::vector<float> &x, std::size_t from = 0, std::size_t to = SIZE_MAX) {
	float m = 0.0f;
	for (std::size_t i = from; i < std::min(to, x.size()); ++i) {
		m = std::max(m, std::abs(x[i]));
	}
	return m;
}

double rms(const std::vector<float> &x, std::size_t from = 0, std::size_t to = SIZE_MAX) {
	double s = 0.0;
	std::size_t n = 0;
	for (std::size_t i = from; i < std::min(to, x.size()); ++i, ++n) {
		s += static_cast<double>(x[i]) * x[i];
	}
	return n ? std::sqrt(s / static_cast<double>(n)) : 0.0;
}

bool finite(const std::vector<float> &x) {
	for (float v : x) {
		if (!std::isfinite(v)) {
			return false;
		}
	}
	return true;
}

// Worst click: the largest second difference relative to the RMS second difference in the 20 ms
// around it. Smooth signals and noise stay below ~12; a step or a cut-off wave goes far above.
double click_ratio(const std::vector<float> &x) {
	const std::size_t w = static_cast<std::size_t>(0.01f * RATE);
	std::vector<float> d2(x.size(), 0.0f);
	for (std::size_t i = 2; i < x.size(); ++i) {
		d2[i] = x[i] - 2.0f * x[i - 1] + x[i - 2];
	}
	// Running RMS of d2 over +-w (prefix sums).
	std::vector<double> sum(d2.size() + 1, 0.0);
	for (std::size_t i = 0; i < d2.size(); ++i) {
		sum[i + 1] = sum[i] + static_cast<double>(d2[i]) * d2[i];
	}
	double worst = 0.0;
	for (std::size_t i = w; i + w < d2.size(); ++i) {
		const double local = std::sqrt((sum[i + w] - sum[i - w]) / static_cast<double>(2 * w));
		if (local > 1e-5) {
			worst = std::max(worst, std::abs(d2[i]) / local);
		}
	}
	return worst;
}

// Goertzel magnitude of `hz` over the buffer (Hann window).
double tone(const std::vector<float> &x, double hz, std::size_t from, std::size_t len) {
	const double w = 2.0 * M_PI * hz / RATE;
	const double c = 2.0 * std::cos(w);
	double s1 = 0.0, s2 = 0.0;
	for (std::size_t i = 0; i < len; ++i) {
		const double hann = 0.5 - 0.5 * std::cos(2.0 * M_PI * static_cast<double>(i) / static_cast<double>(len - 1));
		const double s = x[from + i] * hann + c * s1 - s2;
		s2 = s1;
		s1 = s;
	}
	return std::sqrt(s1 * s1 + s2 * s2 - c * s1 * s2) / static_cast<double>(len);
}

std::vector<float> engine_steady(float rpm, float load, float seconds, uint32_t seed = 1) {
	EngineVoice v;
	EngineConfig c;
	c.seed = seed;
	v.configure(c, RATE);
	EngineParams p;
	p.rpm = rpm;
	p.load = load;
	std::vector<float> out(static_cast<std::size_t>(seconds * RATE));
	v.render(p, out.data(), static_cast<int>(out.size()));
	return out;
}

void test_engine_levels_and_pitch() {
	const std::size_t settle = static_cast<std::size_t>(0.5f * RATE); // smoothing and filters
	const auto idle = engine_steady(600.0f, 0.3f, 2.0f);
	const auto pull = engine_steady(1500.0f, 1.0f, 2.0f);
	const auto overrun = engine_steady(1500.0f, 0.0f, 2.0f);
	const auto part = engine_steady(1500.0f, 0.3f, 2.0f);
	check(finite(idle) && finite(pull) && finite(overrun), "engine: finite output");
	const double r_pull = rms(pull, settle), r_part = rms(part, settle), r_over = rms(overrun, settle);
	std::printf("         rms idle %.3f, 1500 rpm: full %.3f part %.3f overrun %.3f\n", rms(idle, settle), r_pull,
			r_part, r_over);
	check(r_pull > 1.4 * r_part && r_part > 1.2 * r_over, "engine: louder with load (full > part > overrun)");
	check(rms(idle, settle) > 0.03, "engine: idle is audible");
	check(peak(pull) < 0.95f, "engine: full load stays below clipping");

	// The firing frequency dominates its neighbourhood: pitch follows the rpm.
	for (float rpm : { 600.0f, 1200.0f, 2100.0f }) {
		const auto x = engine_steady(rpm, 0.6f, 2.0f);
		const double f = rpm / 60.0 * 3.0;
		const double at = tone(x, f, settle, 48000);
		const double off = std::max(tone(x, f * 1.37, settle, 48000), tone(x, f * 0.71, settle, 48000));
		check(at > 2.0 * off, "engine: firing frequency " + std::to_string(static_cast<int>(f)) + " Hz stands out at " +
				std::to_string(static_cast<int>(rpm)) + " rpm");
	}
}

void test_engine_no_clicks() {
	// A drive in fast-forward with abrupt changes: idle, full load, shift drops, fuel cut, compressor.
	EngineVoice v;
	v.configure(EngineConfig(), RATE);
	std::vector<float> out(static_cast<std::size_t>(12.0f * RATE));
	const int step = 480; // 10 ms per parameter update (more often than the 120 Hz physics would)
	EngineParams p;
	for (std::size_t i = 0; i < out.size(); i += step) {
		const float t = static_cast<float>(i) / RATE;
		p.load = t < 1.0f ? 0.3f : (t < 7.0f ? 1.0f : (t < 9.0f ? 0.0f : 0.3f));
		p.rpm = t < 1.0f ? 600.0f : (t < 7.0f ? 900.0f + std::fmod((t - 1.0f) * 900.0f, 1300.0f) : 1400.0f - 300.0f * (t - 7.0f));
		p.turbine_rpm = std::max(0.0f, p.rpm - 300.0f);
		p.axle_rpm = p.turbine_rpm / 6.0f;
		p.drive_torque = p.load;
		p.converter_slip = t < 3.0f ? 0.8f : 0.0f;
		p.compressor = t > 4.0f && t < 10.0f ? 1.0f : 0.0f;
		p.running = t < 11.0f ? 1.0f : 0.0f;
		v.render(p, out.data() + i, static_cast<int>(std::min<std::size_t>(step, out.size() - i)));
	}
	check(finite(out), "engine drive: finite");
	check(peak(out) < 0.97f, "engine drive: no clipping (peak " + std::to_string(peak(out)) + ")");
	const double c = click_ratio(out);
	check(c < 14.0, "engine drive: no clicks (worst second difference " + std::to_string(c) + "x local rms)");
	check(peak(out, out.size() - 4800) < 0.02f, "engine off: fades to silence");
}

void test_smoothing_arrives() {
	Smoothed s;
	s.time(0.01f, RATE);
	s.value = 1.0f;
	for (int i = 0; i < 48000; ++i) {
		s.step(0.0f);
	}
	check(s.value == 0.0f, "smoothing reaches its target exactly (no subnormal tail)");
}

void test_engine_deterministic() {
	const auto a = engine_steady(1000.0f, 0.5f, 0.5f, 3);
	const auto b = engine_steady(1000.0f, 0.5f, 0.5f, 3);
	const auto c = engine_steady(1000.0f, 0.5f, 0.5f, 4);
	check(a == b, "engine: same seed, same sound");
	check(a != c, "engine: another seed, another engine");
}

void test_road() {
	RoadVoice v;
	v.configure(RoadConfig(), RATE);
	RoadParams p;
	std::vector<float> still(static_cast<std::size_t>(1.0f * RATE));
	v.render(p, still.data(), static_cast<int>(still.size()));
	check(peak(still) < 1e-4f, "road: silent at a standstill");
	auto at = [&](float speed, float wet) {
		RoadVoice r;
		r.configure(RoadConfig(), RATE);
		RoadParams q;
		q.speed = speed;
		q.wet = wet;
		std::vector<float> x(static_cast<std::size_t>(2.0f * RATE));
		r.render(q, x.data(), static_cast<int>(x.size()));
		return x;
	};
	const std::size_t settle = static_cast<std::size_t>(0.8f * RATE);
	const auto slow = at(5.0f, 0.0f), fast = at(20.0f, 0.0f), wet = at(20.0f, 1.0f), max = at(40.0f, 1.0f);
	std::printf("         road rms 18 km/h %.3f, 72 km/h %.3f (wet %.3f)\n", rms(slow, settle), rms(fast, settle),
			rms(wet, settle));
	check(rms(fast, settle) > 2.5 * rms(slow, settle), "road: louder with speed");
	check(rms(wet, settle) > 1.1 * rms(fast, settle), "road: wet roads hiss");
	check(peak(max) < 0.95f && finite(max), "road: 144 km/h on a wet road stays below clipping");

	// Squeal on and off quickly: no clicks.
	RoadVoice r;
	r.configure(RoadConfig(), RATE);
	std::vector<float> x(static_cast<std::size_t>(3.0f * RATE));
	RoadParams q;
	q.speed = 10.0f;
	for (std::size_t i = 0; i < x.size(); i += 400) {
		q.slip = (i / 24000) % 2 ? 0.6f : 0.0f;
		r.render(q, x.data() + i, static_cast<int>(std::min<std::size_t>(400, x.size() - i)));
	}
	check(click_ratio(x) < 14.0, "road: squeal comes and goes without clicks");
}

void test_effects() {
	for (const auto &[name, loop] : effect_names()) {
		const auto x = render_effect(name, RATE);
		const bool ok = !x.empty() && finite(x) && peak(x) <= 0.901f && peak(x) > 0.1f;
		check(ok, "effect " + name + ": renders, peak " + std::to_string(peak(x)));
		if (loop) {
			// The seam must look like any other sample step.
			double typical = 0.0;
			for (std::size_t i = 1; i < x.size(); ++i) {
				typical = std::max(typical, static_cast<double>(std::abs(x[i] - x[i - 1])));
			}
			const double seam = std::abs(x.front() - x.back());
			check(seam <= typical, "effect " + name + ": loop seam no larger than the largest step inside");
			std::vector<float> twice(x);
			twice.insert(twice.end(), x.begin(), x.end());
			check(click_ratio(twice) < 16.0, "effect " + name + ": no click when looping");
		} else {
			check(std::abs(x.back()) < 1e-3f, "effect " + name + ": ends in silence");
			check(std::abs(x.front()) < 0.05f, "effect " + name + ": starts without a step");
		}
	}
	check(render_effect("no_such_effect", RATE).empty(), "effect: unknown name renders nothing");
	check(render_effect("door_closed", RATE, 5) == render_effect("door_closed", RATE, 5), "effect: deterministic");
}

std::vector<float> diesel_steady(float rpm, float pedal, int gear, float fuel, bool adapted, float rate, float seconds) {
	DieselVoice v;
	DieselConfig c;
	c.adapted = adapted;
	v.configure(c, rate);
	DieselParams p;
	p.rpm = rpm;
	p.pedal = pedal;
	p.gear = gear;
	p.fuel = fuel;
	std::vector<float> out(static_cast<std::size_t>(seconds * rate));
	for (std::size_t i = 0; i < out.size(); i += 256) {
		v.render(p, out.data() + i, static_cast<int>(std::min<std::size_t>(256, out.size() - i)));
	}
	return out;
}

void test_diesel_voice() {
	const std::size_t settle = static_cast<std::size_t>(0.5f * RATE);
	const auto idle = diesel_steady(600.0f, 0.0f, 1, 0.3f, false, RATE, 2.0f);
	const auto full = diesel_steady(2000.0f, 1.0f, 3, 1.0f, false, RATE, 2.0f);
	check(finite(idle) && finite(full), "diesel: finite output");
	check(rms(full, settle) > 2.0 * rms(idle, settle), "diesel: full load louder than idle");
	check(peak(full) <= 0.892f, "diesel: limiter ceiling -1 dBFS holds");
	// Same character at 22.05 and 48 kHz: RMS within 1 dB (noise scaled by sqrt(rate)).
	const auto lo = diesel_steady(1500.0f, 0.53f, 2, 0.5f, false, 22050.0f, 4.0f);
	const auto hi = diesel_steady(1500.0f, 0.53f, 2, 0.5f, false, 48000.0f, 4.0f);
	const double d = 20.0 * std::log10(rms(hi, 48000) / rms(lo, 22050));
	check(std::abs(d) < 1.0, "diesel: level at 48 kHz within 1 dB of 22.05 kHz (" + std::to_string(d) + " dB)");
	// Adapted: overrun at speed (no fuel) is quieter than the original, which sounds like idle.
	const auto orig_over = diesel_steady(1600.0f, 0.0f, 4, 0.0f, false, RATE, 2.0f);
	const auto adap_over = diesel_steady(1600.0f, 0.0f, 4, 0.0f, true, RATE, 2.0f);
	check(rms(adap_over, settle) < 0.6 * rms(orig_over, settle), "diesel adapted: overrun quieter than the original");
	// No clicks through gear changes, pedal steps and fuel cut.
	DieselVoice v;
	DieselConfig c;
	c.adapted = true;
	v.configure(c, RATE);
	std::vector<float> out(static_cast<std::size_t>(8.0f * RATE));
	DieselParams p;
	for (std::size_t i = 0; i < out.size(); i += 480) {
		const float t = static_cast<float>(i) / RATE;
		p.pedal = t < 1.0f ? 0.0f : (t < 5.0f ? 1.0f : 0.0f);
		p.fuel = p.pedal > 0.0f ? 1.0f : (t < 1.0f ? 0.3f : 0.0f);
		p.gear = t < 1.0f ? 1 : 1 + static_cast<int>((t - 1.0f) / 1.3f) % 5;
		p.rpm = t < 1.0f ? 600.0f : 900.0f + std::fmod((t - 1.0f) * 900.0f, 1200.0f);
		p.compressor = t > 3.0f ? 1.0f : 0.0f;
		v.render(p, out.data() + i, static_cast<int>(std::min<std::size_t>(480, out.size() - i)));
	}
	check(finite(out), "diesel drive: finite");
	const double cr = click_ratio(out);
	check(cr < 16.0, "diesel drive: no clicks (worst " + std::to_string(cr) + "x local rms)");
	check(diesel_steady(900.0f, 0.4f, 1, 0.4f, true, RATE, 0.5f) == diesel_steady(900.0f, 0.4f, 1, 0.4f, true, RATE, 0.5f),
			"diesel: deterministic");
}

// The city-bus voice: the firing order is a tone in soft noise (DieselVoice has no tone at all,
// the first procedural voice was nothing but tone), nothing hammers, and the 600 rpm step of the
// lock-up clutch is heard as a glide.
void test_bus_diesel_voice() {
	auto steady = [](const BusDieselConfig &c, float rpm, float pedal, float fuel, float seconds, float rate) {
		BusDieselVoice v;
		v.configure(c, rate);
		DieselParams p;
		p.rpm = rpm;
		p.pedal = pedal;
		p.fuel = fuel;
		p.gear = 1;
		std::vector<float> out(static_cast<std::size_t>(seconds * rate));
		v.render(p, out.data(), static_cast<int>(out.size()));
		return out;
	};
	const std::size_t settle = 48000;
	for (const bool calm : { true, false }) {
		const std::string n = calm ? "bus diesel calm: " : "bus diesel character: ";
		const BusDieselConfig c = calm ? BusDieselConfig::calm() : BusDieselConfig::character();
		const auto idle = steady(c, 600.0f, 0.0f, 0.3f, 4.0f, RATE);
		const auto full = steady(c, 1800.0f, 1.0f, 1.0f, 4.0f, RATE);
		const auto coast = steady(c, 1200.0f, 0.0f, 0.0f, 4.0f, RATE);
		const auto part = steady(c, 1200.0f, 0.35f, 0.35f, 4.0f, RATE);
		check(finite(idle) && finite(full) && finite(coast), n + "finite");
		check(peak(full, settle) < 0.95f, n + "no clipping at full load");
		check(rms(full, settle) > 1.8 * rms(idle, settle), n + "full load clearly louder than idle");
		check(rms(coast, settle) < 0.6 * rms(part, settle), n + "coasting is quiet");
		// Average over windows: tone against the noise beside it.
		double on = 0.0, off = 0.0;
		for (std::size_t w = 0; w < 5; ++w) {
			const std::size_t from = settle + w * 24000;
			on += std::pow(tone(part, 60.0, from, 48000), 2.0);
			off += 0.5 * (std::pow(tone(part, 52.0, from, 48000), 2.0) + std::pow(tone(part, 69.0, from, 48000), 2.0));
		}
		const double db = 10.0 * std::log10(on / off);
		check(db > 8.0 && db < 35.0, n + "firing order stands " + std::to_string(db) + " dB out of the noise");
		const auto slow = steady(c, 1200.0f, 0.35f, 0.35f, 4.0f, 22050.0f);
		const double d = 20.0 * std::log10(rms(slow, 22050) / rms(part, settle));
		check(std::abs(d) < 1.5, n + "same level at 22.05 kHz (" + std::to_string(d) + " dB)");
		BusDieselVoice v;
		v.configure(c, RATE);
		DieselParams p;
		p.pedal = p.fuel = 1.0f;
		std::vector<float> out(static_cast<std::size_t>(3.0f * RATE));
		for (std::size_t i = 0; i < out.size(); i += 400) {
			const bool late = i > out.size() / 2;
			p.gear = late ? 2 : 1;
			p.rpm = late ? 1350.0f : 2000.0f; // one-tick step, as the lock-up makes it
			v.render(p, out.data() + i, static_cast<int>(std::min<std::size_t>(400, out.size() - i)));
		}
		const double cr = click_ratio(out);
		check(cr < 14.0, n + "no click at a 650 rpm step (" + std::to_string(cr) + ")");
	}
}

} // namespace

void run_audio_tests() {
	test_bus_diesel_voice();
	test_diesel_voice();
	test_engine_levels_and_pitch();
	test_engine_no_clicks();
	test_engine_deterministic();
	test_smoothing_arrives();
	test_road();
	test_effects();
}
