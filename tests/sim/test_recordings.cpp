// Sound files of packages (untrusted: hostile headers, cut-off files, limits) and the engine from
// recorded loops (pitch follows the rpm everywhere, no clicks, load is audible).

#include <algorithm>
#include <cmath>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>

#include "audio/loop_voice.h"
#include "audio/sample_file.h"

#include "check.h"
#include "suites.h"

using namespace omnia::audio;
using omnia::sim::test::check;

namespace {

constexpr float RATE = 48000.0f;
using Bytes = std::vector<uint8_t>;

void put(Bytes &b, uint64_t v, int n) {
	for (int i = 0; i < n; ++i) {
		b.push_back(static_cast<uint8_t>(v >> (8 * i)));
	}
}

void text(Bytes &b, const char *s) {
	while (*s) {
		b.push_back(static_cast<uint8_t>(*s++));
	}
}

Bytes wav(int channels, int rate, int bits, std::size_t frames, int tag = 1) {
	Bytes b;
	const std::size_t bytes = frames * static_cast<std::size_t>(channels * bits / 8);
	text(b, "RIFF");
	put(b, 36 + bytes, 4);
	text(b, "WAVEfmt ");
	put(b, 16, 4);
	put(b, static_cast<uint64_t>(tag), 2);
	put(b, static_cast<uint64_t>(channels), 2);
	put(b, static_cast<uint64_t>(rate), 4);
	put(b, static_cast<uint64_t>(rate * channels * bits / 8), 4);
	put(b, static_cast<uint64_t>(channels * bits / 8), 2);
	put(b, static_cast<uint64_t>(bits), 2);
	text(b, "data");
	put(b, bytes, 4);
	b.resize(b.size() + bytes);
	return b;
}

std::string refused(const Bytes &b, bool loop = false) {
	SoundInfo info;
	std::string error;
	return probe_sound(b.data(), b.size(), loop, info, error) ? "" : (error.empty() ? "no message" : error);
}

bool says(const std::string &error, const char *part) {
	return error.find(part) != std::string::npos;
}

void test_probe() {
	SoundInfo info;
	std::string error;
	Bytes b = wav(2, 44100, 24, 44100);
	check(probe_sound(b.data(), b.size(), true, info, error) && info.channels == 2 && info.rate == 44100 && info.bits == 24 &&
					info.frames == 44100,
			"WAV 24 bit stereo accepted");
	check(says(refused(wav(1, 48000, 8, 48000)), "16 or 24"), "WAV 8 bit refused");
	check(says(refused(wav(1, 48000, 32, 48000, 3)), "PCM"), "WAV float refused");
	check(says(refused(wav(6, 48000, 16, 48000)), "channels"), "six channels refused");
	check(says(refused(wav(1, 8000, 16, 8000)), "sample rate") && says(refused(wav(1, 96000, 16, 96000)), "sample rate"), "sample rates");
	check(says(refused(wav(1, 22050, 16, 22050 * 11)), "long") && says(refused(wav(1, 22050, 16, 1000), true), "long"), "too long, too short for a loop");
	check(says(refused(wav(1, 22050, 16, 0)), "long"), "no samples");
	Bytes other(64, 0);
	std::memcpy(other.data(), "OggS", 4);
	check(says(refused(other), "export as WAV"), "another sound format: export as WAV");
	check(says(refused(Bytes(64, 0)), "not a WAV"), "something else");
	check(!refused(Bytes()).empty(), "an empty file");
	check(says(refused(Bytes((8u << 20) + 1, 0)), "MiB"), "file size");
	Bytes lie = wav(1, 48000, 16, 1000);
	lie[40] = lie[41] = lie[42] = lie[43] = 0xff; // data chunk of 4 GiB
	check(says(refused(lie), "cut off"), "WAV: a chunk longer than the file");
	Bytes cut_off = wav(1, 48000, 16, 48000);
	cut_off.resize(cut_off.size() - 1);
	check(says(refused(cut_off), "cut off"), "WAV: truncated by one byte");
	Bytes huge_rate = wav(1, 48000, 16, 1000);
	huge_rate[24] = huge_rate[25] = huge_rate[26] = huge_rate[27] = 0xff;
	check(says(refused(huge_rate), "sample rate"), "WAV: sample rate 2^32-1");
	Bytes wide = wav(1, 48000, 16, 1000);
	wide[22] = wide[23] = 0xff; // 65535 channels
	check(!refused(wide).empty(), "WAV: 65535 channels");
	Bytes chunks;
	text(chunks, "RIFF....WAVE");
	while (chunks.size() < (8u << 20) - 8) {
		text(chunks, "junk");
		put(chunks, 0, 4);
	}
	check(says(refused(chunks), "no sound data"), "WAV: a million empty chunks");
}

// Every cut-off and every single-byte change of a small file: no crash, no read past the end
// (run with -fsanitize=address to prove the latter), and whatever is accepted also decodes.
void test_broken_files() {
	int accepted = 0;
	for (const Bytes &good : { wav(2, 22050, 24, 40), wav(1, 48000, 16, 40) }) {
		for (std::size_t cut = 0; cut < good.size(); ++cut) {
			const Bytes b(good.begin(), good.begin() + static_cast<std::ptrdiff_t>(cut));
			refused(b);
			refused(b, true);
		}
		for (std::size_t at = 0; at < std::min<std::size_t>(good.size(), 120); ++at) {
			for (int v : { 0x00, 0x01, 0x7f, 0x80, 0xff }) {
				Bytes b = good;
				b[at] = static_cast<uint8_t>(v);
				SoundInfo info;
				std::string error;
				if (probe_sound(b.data(), b.size(), false, info, error)) {
					std::vector<float> x;
					accepted += decode_wav(b.data(), b.size(), x, error) && x.size() == info.frames ? 1 : 1000000;
				}
			}
		}
	}
	check(accepted > 0 && accepted < 1000000, "broken files: refused or decoded to the announced length");
}

void test_decode() {
	Bytes b = wav(2, 48000, 16, 3);
	const int16_t v[] = { 32767, 32767, -32768, -32768, 16384, 0 };
	for (int i = 0; i < 6; ++i) {
		b[44 + 2 * i] = static_cast<uint8_t>(v[i] & 0xff);
		b[45 + 2 * i] = static_cast<uint8_t>((v[i] >> 8) & 0xff);
	}
	std::vector<float> x;
	std::string error;
	check(decode_wav(b.data(), b.size(), x, error) && x.size() == 3 && std::abs(x[0] - 1.0f) < 1e-3f && x[1] == -1.0f && x[2] == 0.25f,
			"WAV: stereo mixed to mono, full scale");
	std::vector<float> ring(4800), cut(5000);
	for (std::size_t i = 0; i < cut.size(); ++i) {
		cut[i] = std::sin(TWO_PI * 100.0f * static_cast<float>(i) / RATE);
	}
	std::copy_n(cut.begin(), ring.size(), ring.begin()); // ten whole periods
	check(loop_seam(ring) < 1.5f && loop_seam(cut) > 5.0f, "loop seam: whole periods are seamless, a cut wave is not");
	crossfade_loop(cut, 480);
	check(cut.size() == 4520 && loop_seam(cut) < 1.5f, "crossfade closes the seam");
}

double tone(const std::vector<float> &x, double hz, std::size_t from, std::size_t n) {
	const double c = 2.0 * std::cos(2.0 * M_PI * hz / RATE);
	double a = 0.0, b = 0.0;
	for (std::size_t i = 0; i < n; ++i) {
		const double w = 0.5 - 0.5 * std::cos(2.0 * M_PI * static_cast<double>(i) / static_cast<double>(n - 1));
		const double s = x[from + i] * w + c * a - b;
		b = a;
		a = s;
	}
	return std::sqrt(std::max(0.0, a * a + b * b - c * a * b)) / static_cast<double>(n);
}

double rms(const std::vector<float> &x, std::size_t from) {
	double s = 0.0;
	for (std::size_t i = from; i < x.size(); ++i) {
		s += static_cast<double>(x[i]) * x[i];
	}
	return std::sqrt(s / static_cast<double>(x.size() - from));
}

// A one-second "recording": the firing order as a tone, plus its double.
EngineLoop loop(float rpm, float load, float amplitude = 0.3f, float rate = RATE) {
	EngineLoop l;
	l.rpm = rpm;
	l.load = load;
	l.rate = rate;
	const float hz = std::round(rpm / 20.0f);
	l.rpm = hz * 20.0f;
	l.samples.resize(static_cast<std::size_t>(rate));
	for (std::size_t i = 0; i < l.samples.size(); ++i) {
		const float p = TWO_PI * hz * static_cast<float>(i) / rate;
		l.samples[i] = amplitude * (std::sin(p) + 0.3f * std::sin(2.0f * p));
	}
	return l;
}

std::vector<float> steady(const std::shared_ptr<const LoopSet> &set, float rpm, float load, float seconds = 2.0f) {
	LoopVoice v;
	v.configure(set, RATE);
	std::vector<float> out(static_cast<std::size_t>(seconds * RATE));
	for (std::size_t i = 0; i < out.size(); i += 256) {
		v.render(rpm, load, 1.0f, out.data() + i, static_cast<int>(std::min<std::size_t>(256, out.size() - i)));
	}
	return out;
}

void test_loop_voice() {
	const auto one = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ loop(600.0f, -1.0f) });
	for (float rpm : { 300.0f, 600.0f, 1000.0f, 2250.0f, 3000.0f }) {
		const auto x = steady(one, rpm, 0.0f);
		const double hz = rpm / 20.0;
		check(tone(x, hz, 48000, 48000) > 5.0 * tone(x, hz * 0.8, 48000, 48000) && rms(x, 48000) > 0.1,
				"one loop: the pitch follows the rpm at " + std::to_string(static_cast<int>(rpm)));
	}
	check(rms(steady(one, 1200.0f, 1.0f), 48000) > 1.4 * rms(steady(one, 1200.0f, 0.0f), 48000), "one loop: full throttle is heard");
	const auto loaded = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ loop(1200.0f, 1.0f) });
	check(rms(steady(loaded, 1200.0f, 1.0f), 48000) > 1.4 * rms(steady(loaded, 1200.0f, 0.0f), 48000), "only a loop with load: quieter without");

	const auto many = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ loop(2000.0f, 1.0f, 0.5f), loop(600.0f, 0.0f, 0.1f),
			loop(1200.0f, 0.0f, 0.15f), loop(1200.0f, 1.0f, 0.4f), loop(2000.0f, 0.0f, 0.2f, 22050.0f), loop(600.0f, 1.0f, 0.3f, 44100.0f) });
	check(rms(steady(many, 1200.0f, 1.0f), 48000) > 2.0 * rms(steady(many, 1200.0f, 0.0f), 48000), "loops with and without load");
	const auto x = steady(many, 1550.0f, 1.0f);
	check(tone(x, 77.5, 48000, 48000) > 5.0 * tone(x, 62.0, 48000, 48000), "between two loops both play at the current rpm");

	// A drive: idle, full throttle through the rpm range with one-tick drops, off the throttle.
	for (const auto &set : { one, many, loaded }) {
		LoopVoice v;
		v.configure(set, RATE);
		std::vector<float> out(static_cast<std::size_t>(8.0f * RATE));
		for (std::size_t i = 0; i < out.size(); i += 400) {
			const float t = static_cast<float>(i) / RATE;
			const float rpm = t < 1.0f ? 600.0f : (t < 7.0f ? 700.0f + std::fmod((t - 1.0f) * 800.0f, 1700.0f) : 600.0f);
			v.render(rpm, t >= 1.0f && t < 6.0f ? 1.0f : 0.0f, t < 7.5f ? 1.0f : 0.0f, out.data() + i, 400);
		}
		float peak = 0.0f, step = 0.0f;
		bool ok = true;
		for (std::size_t i = 1; i < out.size(); ++i) {
			ok = ok && std::isfinite(out[i]);
			peak = std::max(peak, std::fabs(out[i]));
			step = std::max(step, std::fabs(out[i] - out[i - 1]));
		}
		// The steepest slope of the highest tone in it: 230 Hz at full scale moves 0.03 per sample.
		check(ok && peak <= 1.0f && step < 0.07f, "loop drive: no clicks (peak " + std::to_string(peak) + ", largest step " + std::to_string(step) + ")");
	}

	// Loops for every load beside loops for full load.
	const auto mixed = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ loop(600.0f, -1.0f, 0.1f), loop(1200.0f, -1.0f, 0.1f),
			loop(1200.0f, 1.0f, 0.5f), loop(2000.0f, 1.0f, 0.5f) });
	const double below = rms(steady(mixed, 1199.0f, 1.0f), 48000), above = rms(steady(mixed, 1201.0f, 1.0f), 48000);
	check(std::abs(above / below - 1.0) < 0.05, "a loop for this load replaces the one for every load at the same rpm");
	{
		LoopVoice v;
		v.configure(mixed, RATE);
		std::vector<float> out(static_cast<std::size_t>(2.0f * RATE));
		float step = 0.0f;
		for (std::size_t i = 0; i < out.size(); i += 240) {
			v.render(1100.0f + 100.0f * static_cast<float>(i) / RATE, 1.0f, 1.0f, out.data() + i, 240);
		}
		for (std::size_t i = 1; i < out.size(); ++i) {
			step = std::max(step, std::fabs(out[i] - out[i - 1]));
		}
		check(step < 0.02f, "sweep across that rpm: no jump (" + std::to_string(step) + ")");
	}
	double last = 0.0;
	bool rises = true;
	for (float load : { 0.0f, 0.25f, 0.5f, 0.75f, 1.0f }) {
		const double level = rms(steady(mixed, 600.0f, load), 48000);
		rises = rises && level > 1.05 * last;
		last = level;
	}
	check(rises && last > 2.0 * rms(steady(mixed, 600.0f, 0.0f), 48000), "the loop for every load still follows the accelerator");

	// Fast sweeps and the drop at the lock-up: the block size of the caller must not be heard, although
	// the rpm passes several loops inside a block.
	const auto three = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ loop(600.0f, -1.0f, 0.2f), loop(1200.0f, -1.0f, 0.2f),
			loop(2000.0f, -1.0f, 0.2f) });
	for (bool up : { true, false }) {
		std::vector<float> by_block[2];
		for (int b = 0; b < 2; ++b) {
			LoopVoice v;
			v.configure(three, RATE);
			std::vector<float> &out = by_block[b];
			out.resize(48000);
			for (std::size_t i = 0; i < out.size(); i += 240) {
				// The same target within 240 samples, rendered at once or one by one.
				const float t = static_cast<float>(i) / RATE;
				const float rpm = up ? 600.0f + 1700.0f * std::min(1.0f, 2.0f * t) : (t < 0.3f ? 1500.0f : 900.0f);
				for (std::size_t k = 0; k < 240; k += b == 0 ? 240 : 1) {
					v.render(rpm, 0.5f, 1.0f, out.data() + i + k, b == 0 ? 240 : 1);
				}
			}
		}
		float apart = 0.0f;
		for (std::size_t i = 0; i < by_block[0].size(); ++i) {
			apart = std::max(apart, std::fabs(by_block[0][i] - by_block[1][i]));
		}
		check(apart < 1e-5f, std::string(up ? "fast sweep" : "lock-up drop") + ": the same in one block or sample by sample (" + std::to_string(apart) + ")");
	}

	// The same with a loop without load at that rpm: the other one is then the loop for the accelerator.
	const auto pair = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ loop(600.0f, 0.0f, 0.1f), loop(600.0f, -1.0f, 0.1f) });
	last = 0.0;
	rises = true;
	for (float load : { 0.0f, 0.25f, 0.5f, 0.75f, 1.0f }) {
		const double level = rms(steady(pair, 600.0f, load), 48000);
		rises = rises && level > 1.05 * last;
		last = level;
	}
	check(rises && last > 2.0 * rms(steady(pair, 600.0f, 0.0f), 48000), "a loop for every load beside one without load follows the accelerator");

	// Loops of any length stay seamless, also in the octave copies (played at 1, 1.4, 2 and 4 times the pitch).
	for (std::size_t n : { 48000u, 48001u, 48002u, 48003u }) {
		EngineLoop l;
		l.rpm = 600.0f;
		l.samples.resize(n);
		for (std::size_t i = 0; i < n; ++i) {
			l.samples[i] = 0.1f * static_cast<float>(std::sin(2.0 * M_PI * 1000.0 * static_cast<double>(i) / static_cast<double>(n)));
		}
		const auto set = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ l });
		for (float pitch : { 1.0f, 1.4f, 2.0f, 4.0f }) {
			const auto s = steady(set, 600.0f * pitch, 0.0f, 2.5f);
			// The second difference shows a step in a smooth wave: at most amplitude x (2 pi f / rate)^2.
			float bend = 0.0f;
			for (std::size_t i = 2; i < s.size(); ++i) {
				bend = std::max(bend, std::fabs(s[i] - 2.0f * s[i - 1] + s[i - 2]));
			}
			const float w = TWO_PI * 1000.0f * pitch / RATE;
			check(bend < 1.3f * 0.1f * w * w, "a loop of " + std::to_string(n) + " samples has no seam at pitch " + std::to_string(pitch) +
					" (" + std::to_string(bend / (0.1f * w * w)) + ")");
		}
	}

	// Pitched up 3.75 times, high content must not fold back: 9 kHz would come out as 14.25 kHz.
	EngineLoop bright = loop(600.0f, -1.0f, 0.1f);
	for (std::size_t i = 0; i < bright.samples.size(); ++i) {
		bright.samples[i] += 0.3f * std::sin(TWO_PI * 9000.0f * static_cast<float>(i) / RATE);
	}
	const auto y = steady(std::make_shared<const LoopSet>(std::vector<EngineLoop>{ bright }), 2250.0f, 0.0f);
	check(tone(y, 48000.0 - 9000.0 * 3.75, 48000, 48000) < 0.05 * tone(y, 112.5, 48000, 48000), "no aliasing when pitched up");

	LoopVoice v;
	v.configure(std::make_shared<const LoopSet>(std::vector<EngineLoop>{}), RATE);
	std::vector<float> z(256, 1.0f);
	v.render(900.0f, 1.0f, 1.0f, z.data(), 256);
	check(std::all_of(z.begin(), z.end(), [](float s) { return s == 0.0f; }), "no loops: silence");
	const auto twins = std::make_shared<const LoopSet>(std::vector<EngineLoop>{ loop(1200.0f, -1.0f), loop(1200.0f, 1.0f), loop(1200.0f, 1.0f) });
	const auto w = steady(twins, 1200.0f, 1.0f);
	check(std::all_of(w.begin(), w.end(), [](float s) { return std::isfinite(s); }) && rms(w, 48000) > 0.05, "the same rpm more than once is harmless");
}

} // namespace

void run_recording_tests() {
	test_probe();
	test_broken_files();
	test_decode();
	test_loop_voice();
}
