// Sound files of packages (untrusted: hostile headers, cut-off files, limits) and the engine from
// recorded loops (pitch follows the rpm everywhere, no clicks, load is audible).

#include <algorithm>
#include <cmath>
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

void ogg_page(Bytes &b, int flags, uint64_t granule, uint32_t serial, const Bytes &body) {
	text(b, "OggS");
	put(b, 0, 1);
	put(b, static_cast<uint64_t>(flags), 1);
	put(b, granule, 8);
	put(b, serial, 4);
	put(b, 0, 8); // sequence, checksum
	put(b, body.size() / 255 + 1, 1);
	for (std::size_t left = body.size(); left >= 255; left -= 255) {
		put(b, 255, 1);
	}
	put(b, body.size() % 255, 1);
	b.insert(b.end(), body.begin(), body.end());
}

Bytes ogg(int channels, int rate, uint64_t frames, const char *codec = "vorbis") {
	Bytes id{ 1 };
	text(id, codec);
	put(id, 0, 4);
	put(id, static_cast<uint64_t>(channels), 1);
	put(id, static_cast<uint64_t>(rate), 4);
	id.resize(30);
	Bytes b;
	ogg_page(b, 2, 0, 7, id);
	ogg_page(b, 4, frames, 7, Bytes(300, 1));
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
	b = ogg(1, 48000, 96000);
	check(probe_sound(b.data(), b.size(), true, info, error) && info.format == SoundInfo::Format::OGG_VORBIS &&
					info.seconds() == 2.0,
			"Ogg Vorbis: channels, rate and length read without decoding");
	check(says(refused(wav(1, 48000, 8, 48000)), "16 or 24"), "WAV 8 bit refused");
	check(says(refused(wav(1, 48000, 32, 48000, 3)), "PCM"), "WAV float refused");
	check(says(refused(wav(6, 48000, 16, 48000)), "channels"), "six channels refused");
	check(says(refused(wav(1, 8000, 16, 8000)), "sample rate") && says(refused(wav(1, 96000, 16, 96000)), "sample rate"), "sample rates");
	check(says(refused(wav(1, 22050, 16, 22050 * 11)), "long") && says(refused(wav(1, 22050, 16, 1000), true), "long"), "too long, too short for a loop");
	check(says(refused(wav(1, 22050, 16, 0)), "long"), "no samples");
	check(says(refused(ogg(1, 48000, uint64_t(48000) * 3600)), "long"), "Ogg: an hour in a small file is refused before decoding");
	check(says(refused(ogg(1, 48000, 48000, "opusxx")), "not Vorbis"), "Ogg with another codec");
	check(says(refused(Bytes(64, 0)), "neither"), "something else");
	check(!refused(Bytes()).empty(), "an empty file");
	check(says(refused(Bytes((8u << 20) + 1, 0)), "MiB"), "file size");
	Bytes two = ogg(1, 48000, 48000);
	const Bytes again = ogg(1, 48000, 48000);
	two.insert(two.end(), again.begin(), again.end());
	check(says(refused(two), "more than one"), "Ogg: chained streams refused (the length would lie)");
	Bytes lie = wav(1, 48000, 16, 1000);
	lie[40] = lie[41] = lie[42] = lie[43] = 0xff; // data chunk of 4 GiB
	check(says(refused(lie), "cut off"), "WAV: a chunk longer than the file");
}

// Every cut-off and every single-byte change of a small file: no crash, no read past the end
// (run with -fsanitize=address to prove the latter), and whatever is accepted also decodes.
void test_broken_files() {
	int accepted = 0;
	for (const Bytes &good : { wav(2, 22050, 24, 40), ogg(2, 22050, 11025) }) {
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
				if (probe_sound(b.data(), b.size(), false, info, error) && info.format == SoundInfo::Format::WAV) {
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
