// Procedural vehicle sounds (src/audio/): no clipping, no clicks, seamless loops, the engine
// pitch follows the rpm and the level follows the load. Nobody listens in CI, so these numbers
// are what keeps the sounds sane.

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>

#include "audio/engine_voice.h"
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

std::vector<float> engine_steady(float rpm, float pedal, float fuel, float seconds, const EngineConfig &c = {},
		float rate = RATE) {
	EngineVoice v;
	v.configure(c, rate);
	EngineParams p;
	p.rpm = rpm;
	p.pedal = pedal;
	p.fuel = fuel;
	p.gear = 1;
	std::vector<float> out(static_cast<std::size_t>(seconds * rate));
	v.render(p, out.data(), static_cast<int>(out.size()));
	return out;
}

// How far a tone stands out of the noise on both sides, dB (mean of five overlapping seconds).
double tone_over_noise(const std::vector<float> &x, double hz) {
	double on = 0.0, off = 0.0;
	for (std::size_t from = 48000; from <= 48000 + 4 * 24000; from += 24000) {
		on += std::pow(tone(x, hz, from, 48000), 2.0);
		off += 0.5 * (std::pow(tone(x, hz * 0.87, from, 48000), 2.0) + std::pow(tone(x, hz * 1.15, from, 48000), 2.0));
	}
	return 10.0 * std::log10(on / off);
}

void test_engine_levels() {
	const std::size_t settle = 48000; // smoothing, turbo lag
	const auto idle = engine_steady(600.0f, 0.0f, 0.3f, 4.0f);
	const auto pull = engine_steady(1500.0f, 1.0f, 1.0f, 4.0f);
	const auto part = engine_steady(1500.0f, 0.3f, 0.3f, 4.0f);
	const auto coast = engine_steady(1500.0f, 0.0f, 0.0f, 4.0f);
	check(finite(idle) && finite(pull) && finite(coast), "engine: finite output");
	const double r_pull = rms(pull, settle), r_part = rms(part, settle), r_coast = rms(coast, settle);
	std::printf("         rms idle %.3f, 1500 rpm: full %.3f part %.3f coasting %.3f\n", rms(idle, settle), r_pull,
			r_part, r_coast);
	check(r_pull > 1.25 * r_part && r_part > 1.4 * r_coast, "engine: louder with load (full > part > coasting)");
	check(r_pull > 1.8 * rms(idle, settle) && rms(idle, settle) > 0.03, "engine: calm but audible idle");
	check(peak(pull) < 0.95f, "engine: full load stays below clipping");
	const auto low = engine_steady(1500.0f, 0.3f, 0.3f, 4.0f, EngineConfig(), 22050.0f);
	const double d = 20.0 * std::log10(rms(low, 22050) / r_part);
	check(std::abs(d) < 1.5, "engine: same level at 22.05 kHz (" + std::to_string(d) + " dB)");
}

// The firing order is a tone in soft noise. Less than ~8 dB and the engine is only noise chopped at
// the firing rate (an excavator); far more and it is an organ. The pitch follows the rpm.
void test_engine_hum() {
	for (float rpm : { 600.0f, 1200.0f, 1800.0f }) {
		const double db = tone_over_noise(engine_steady(rpm, 0.35f, 0.35f, 4.0f), rpm / 20.0);
		check(db > 8.0 && db < 35.0, "engine: firing order at " + std::to_string(static_cast<int>(rpm)) + " rpm stands " +
				std::to_string(db) + " dB out of the noise");
	}
}

// What a package sets in [sound.engine] / [sound.drivetrain] and [engine].
void test_engine_config() {
	EngineConfig four;
	four.cylinders = 4;
	const auto x = engine_steady(1200.0f, 0.35f, 0.35f, 4.0f, four);
	check(tone_over_noise(x, 40.0) > 8.0, "engine: four cylinders fire at 40 Hz at 1200 rpm");
	// 60 Hz is only a weak half order now (order 3 = 1.5 x the firing order).
	const double weak = tone(x, 60.0, 48000, 96000) / tone(x, 40.0, 48000, 96000);
	check(weak < 0.6, "engine: and clearly less at 60 Hz (" + std::to_string(weak) + " of it)");
	for (int n : { 1, 5, 12, 16 }) {
		EngineConfig c;
		c.cylinders = n;
		const auto y = engine_steady(2000.0f, 1.0f, 1.0f, 2.0f, c);
		check(finite(y) && peak(y) < 1.0f && rms(y, 48000) > 0.02, "engine: " + std::to_string(n) + " cylinders render");
	}
	for (int n : { 1, 2, 6 }) { // every cylinder count burns fuel, not only hums
		EngineConfig burning, silent;
		burning.cylinders = silent.cylinders = n;
		silent.character.combustion = 0.0f;
		auto a = engine_steady(1200.0f, 1.0f, 1.0f, 2.0f, burning);
		const auto b = engine_steady(1200.0f, 1.0f, 1.0f, 2.0f, silent);
		for (std::size_t i = 0; i < a.size(); ++i) {
			a[i] -= b[i];
		}
		check(rms(a, 48000) > 0.02, "engine: " + std::to_string(n) + " cylinders have combustion noise (" +
				std::to_string(rms(a, 48000)) + ")");
	}
	EngineConfig fast; // a small engine: the pitch follows beyond truck speeds
	fast.cylinders = 4;
	fast.max_rpm = 6000.0f;
	check(tone_over_noise(engine_steady(5400.0f, 0.35f, 0.35f, 4.0f, fast), 180.0) > 8.0, "engine: 5400 rpm fires at 180 Hz");
	const auto normal = engine_steady(1500.0f, 1.0f, 1.0f, 3.0f);
	EngineConfig half, quiet, loud;
	half.engine_gain = 0.5f;
	quiet.engine_gain = 0.0f;
	loud.engine_gain = 4.0f;
	const double ratio = rms(engine_steady(1500.0f, 1.0f, 1.0f, 3.0f, half), 48000) / rms(normal, 48000);
	check(ratio > 0.45 && ratio < 0.6, "engine: volume 0.5 halves the level");
	check(peak(engine_steady(1500.0f, 1.0f, 1.0f, 1.0f, quiet)) == 0.0f, "engine: volume 0 is silence");
	check(peak(engine_steady(1500.0f, 1.0f, 1.0f, 3.0f, loud)) <= 1.0f, "engine: volume 4 stays in range");
	// The whistle settles near 3.7 kHz at 1500 rpm and full load.
	auto whistle = [&](float gain) {
		EngineConfig c;
		c.turbo_gain = gain;
		const auto y = engine_steady(1500.0f, 1.0f, 1.0f, 5.0f, c);
		double best = 0.0;
		for (double hz = 3500.0; hz < 3900.0; hz += 1.0) {
			best = std::max(best, tone(y, hz, 192000, 48000));
		}
		return best;
	};
	const double off = whistle(0.0f), normal_turbo = whistle(1.0f), strong = whistle(4.0f);
	check(normal_turbo > 1.4 * off && strong > 3.0 * normal_turbo, "engine: turbo gain scales the whistle (" +
			std::to_string(normal_turbo / off) + "x, " + std::to_string(strong / off) + "x)");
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
		p.fuel = t < 1.0f ? 0.3f : (t < 7.0f ? 1.0f : (t < 9.0f ? 0.0f : 0.3f));
		p.pedal = t >= 1.0f && t < 7.0f ? 1.0f : 0.0f;
		p.gear = t < 1.0f ? 1 : 1 + static_cast<int>((t - 1.0f) * 900.0f / 1300.0f); // shifts at the rpm drops
		p.rpm = t < 1.0f ? 600.0f : (t < 7.0f ? 900.0f + std::fmod((t - 1.0f) * 900.0f, 1300.0f) : 1400.0f - 300.0f * (t - 7.0f));
		p.turbine_rpm = std::max(0.0f, p.rpm - 300.0f);
		p.axle_rpm = p.turbine_rpm / 6.0f;
		p.drive_torque = p.fuel;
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
	EngineConfig three, other;
	three.seed = 3;
	other.seed = 4;
	const auto a = engine_steady(1000.0f, 0.5f, 0.5f, 0.5f, three);
	const auto b = engine_steady(1000.0f, 0.5f, 0.5f, 0.5f, three);
	const auto c = engine_steady(1000.0f, 0.5f, 0.5f, 0.5f, other);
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

double band_energy(const std::vector<float> &x, double from_hz, double to_hz) {
	double e = 0.0;
	for (double hz = from_hz; hz < to_hz; hz += 4.0) {
		e += std::pow(tone(x, hz, 96000, 24000), 2.0);
	}
	return e;
}

// [sound.engine] hum, growl, ...: 1 is the default bus sample by sample, and every key does what
// its name says by an amount one can hear.
void test_engine_traits() {
	auto with = [](void (*change)(EngineTraits &), float rpm = 1500.0f, float pedal = 1.0f, float fuel = 1.0f) {
		EngineTraits t;
		change(t);
		EngineConfig c;
		c.character = EngineCharacter().shaped(t);
		return engine_steady(rpm, pedal, fuel, 4.0f, c);
	};
	const auto normal = engine_steady(1500.0f, 1.0f, 1.0f, 4.0f);
	check(with([](EngineTraits &) {}) == normal, "traits: all 1 = the default engine, bit for bit");
	const auto idle = [](EngineTraits &) {};
	const double tone_idle = tone_over_noise(with(idle, 600.0f, 0.0f, 0.3f), 30.0);
	check(tone_over_noise(with([](EngineTraits &t) { t.hum = 0.0f; }, 600.0f, 0.0f, 0.3f), 30.0) < tone_idle - 6.0, "traits: hum 0 leaves no tone at idle");
	check(rms(with([](EngineTraits &t) { t.hum = 2.0f; }, 600.0f, 0.0f, 0.3f), 48000) >
			1.4 * rms(with(idle, 600.0f, 0.0f, 0.3f), 48000), "traits: hum 2 is a fuller idle");
	const double half_order = band_energy(normal, 108.0, 116.0); // order 4.5 at 1500 rpm = 112.5 Hz
	check(half_order > 2.0 * band_energy(with([](EngineTraits &t) { t.growl = 0.0f; }), 108.0, 116.0), "traits: growl brings the half orders");
	const auto rough = with([](EngineTraits &t) { t.growl = 3.0f; });
	check(band_energy(rough, 108.0, 116.0) > 2.5 * half_order && band_energy(rough, 71.0, 79.0) > 0.7 * band_energy(normal, 71.0, 79.0),
			"traits: growl 3 adds to the half orders and leaves the firing note alone");
	const double noise = band_energy(normal, 400.0, 700.0);
	check(band_energy(with([](EngineTraits &t) { t.clatter = 2.0f; }), 400.0, 700.0) > 2.5 * noise, "traits: clatter 2");
	const double top = band_energy(normal, 1500.0, 2000.0);
	check(band_energy(with([](EngineTraits &t) { t.muffling = 2.0f; }), 1500.0, 2000.0) < 0.7 * top &&
			band_energy(with([](EngineTraits &t) { t.muffling = 0.0f; }), 1500.0, 2000.0) > 3.0 * top, "traits: muffling both ways");
	check(rms(with([](EngineTraits &t) { t.fan = 3.0f; }, 1500.0f, 0.0f, 0.0f), 48000) >
			1.2 * rms(with(idle, 1500.0f, 0.0f, 0.0f), 48000), "traits: fan is heard while coasting");
	check(tone_over_noise(with([](EngineTraits &t) { t.roughness = 0.0f; }, 600.0f, 0.0f, 0.3f), 30.0) > tone_idle + 3.0,
			"traits: roughness 0 fires like a machine");
	for (int cylinders : { 1, 6, 16 }) { // the loudest a package can ask for, and nothing at all
		for (const bool most : { false, true }) {
			EngineTraits t;
			t.hum = t.growl = t.clatter = t.roughness = t.fan = most ? 3.0f : 0.0f;
			t.whine = most ? 4.0f : 0.0f;
			t.muffling = most ? 0.0f : 3.0f;
			EngineConfig c;
			c.cylinders = cylinders;
			c.character = EngineCharacter().shaped(t);
			c.engine_gain = c.turbo_gain = c.drivetrain_gain = 4.0f;
			EngineVoice v;
			v.configure(c, RATE);
			EngineParams p;
			p.rpm = p.turbine_rpm = 2300.0f;
			p.axle_rpm = 400.0f;
			p.pedal = p.fuel = p.drive_torque = p.converter_slip = p.compressor = 1.0f;
			p.gear = 3;
			std::vector<float> x(96000);
			v.render(p, x.data(), 96000);
			check(finite(x) && peak(x) <= 1.0f, "traits: " + std::string(most ? "everything" : "nothing") + " with " +
					std::to_string(cylinders) + " cylinders stays in range");
		}
	}
	EngineVoice loud, plain; // gearbox whine at 1500 turbine rpm: 725 Hz
	EngineTraits t;
	t.whine = 4.0f;
	EngineConfig c;
	plain.configure(c, RATE);
	c.character = c.character.shaped(t);
	loud.configure(c, RATE);
	EngineParams p;
	p.rpm = p.turbine_rpm = 1500.0f;
	p.drive_torque = 0.5f;
	p.gear = 3;
	std::vector<float> a(192000), b(192000);
	loud.render(p, a.data(), 192000);
	plain.render(p, b.data(), 192000);
	check(tone(a, 725.0, 96000, 48000) > 6.0 * tone(b, 725.0, 96000, 48000), "traits: whine 4 is clearly there");
}

} // namespace

void run_audio_tests() {
	test_engine_levels();
	test_engine_hum();
	test_engine_config();
	test_engine_traits();
	test_engine_no_clicks();
	test_engine_deterministic();
	test_smoothing_arrives();
	test_road();
	test_effects();
}
