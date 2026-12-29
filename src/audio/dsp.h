#pragma once
// Small DSP building blocks for the procedural vehicle sounds (src/audio/). Pure C++, no Godot
// includes, no allocation: every voice owns these by value and runs them per sample.

#include <cmath>
#include <cstdint>

#if defined(__SSE__) || defined(_M_X64) || (defined(_M_IX86_FP) && _M_IX86_FP >= 1)
#include <xmmintrin.h>
#define OMNIA_AUDIO_SSE 1
#endif

namespace omnia::audio {

constexpr float PI = 3.14159265358979f;
constexpr float TWO_PI = 6.28318530717959f;

// xorshift32 white noise, uniform in [-1, 1). Deterministic for a given seed.
struct Noise {
	uint32_t state = 0x9e3779b9u;
	explicit Noise(uint32_t seed = 0x9e3779b9u) : state(seed ? seed : 0x9e3779b9u) {}
	float next() {
		state ^= state << 13;
		state ^= state >> 17;
		state ^= state << 5;
		return static_cast<float>(static_cast<int32_t>(state)) * (1.0f / 2147483648.0f);
	}
	float uniform01() { return next() * 0.5f + 0.5f; }
};

// One-pole low-pass, coefficient from a cut-off frequency.
struct OnePole {
	float a = 1.0f, y = 0.0f;
	void set(float cutoff_hz, float rate) { a = 1.0f - std::exp(-TWO_PI * cutoff_hz / rate); }
	float run(float x) {
		y += a * (x - y);
		return y;
	}
};

// First-order high-pass (removes DC of unipolar pulse trains).
struct HighPass1 {
	float r = 0.995f, x1 = 0.0f, y1 = 0.0f;
	void set(float cutoff_hz, float rate) { r = std::exp(-TWO_PI * cutoff_hz / rate); }
	float run(float x) {
		const float y = x - x1 + r * y1;
		x1 = x;
		y1 = y;
		return y;
	}
};

// Biquad (RBJ cookbook), transposed direct form II: coefficients may change between samples
// without clicks as long as they change smoothly.
struct Biquad {
	float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f, a1 = 0.0f, a2 = 0.0f;
	float z1 = 0.0f, z2 = 0.0f;

	// Band-pass with 0 dB peak gain.
	void bandpass(float fc, float q, float rate) {
		const float w = TWO_PI * clamp_fc(fc, rate) / rate;
		const float alpha = std::sin(w) / (2.0f * q);
		const float a0 = 1.0f + alpha;
		b0 = alpha / a0;
		b1 = 0.0f;
		b2 = -alpha / a0;
		a1 = -2.0f * std::cos(w) / a0;
		a2 = (1.0f - alpha) / a0;
	}
	void lowpass(float fc, float q, float rate) {
		const float w = TWO_PI * clamp_fc(fc, rate) / rate;
		const float alpha = std::sin(w) / (2.0f * q);
		const float c = std::cos(w);
		const float a0 = 1.0f + alpha;
		b0 = (1.0f - c) * 0.5f / a0;
		b1 = (1.0f - c) / a0;
		b2 = b0;
		a1 = -2.0f * c / a0;
		a2 = (1.0f - alpha) / a0;
	}
	void highpass(float fc, float q, float rate) {
		const float w = TWO_PI * clamp_fc(fc, rate) / rate;
		const float alpha = std::sin(w) / (2.0f * q);
		const float c = std::cos(w);
		const float a0 = 1.0f + alpha;
		b0 = (1.0f + c) * 0.5f / a0;
		b1 = -(1.0f + c) / a0;
		b2 = b0;
		a1 = -2.0f * c / a0;
		a2 = (1.0f - alpha) / a0;
	}
	float run(float x) {
		const float y = b0 * x + z1;
		z1 = b1 * x - a1 * y + z2;
		z2 = b2 * x - a2 * y;
		return y;
	}
	static float clamp_fc(float fc, float rate) {
		const float hi = rate * 0.45f;
		return fc < 10.0f ? 10.0f : (fc > hi ? hi : fc);
	}
};

// Exponential approach of a parameter to its target (per-sample smoothing, no zipper noise).
struct Smoothed {
	float value = 0.0f, k = 1.0f;
	void time(float seconds, float rate) { k = seconds <= 0.0f ? 1.0f : 1.0f - std::exp(-1.0f / (seconds * rate)); }
	float step(float target) {
		const float d = target - value;
		// Snap when close: an exponential approach never arrives and would settle in subnormal
		// numbers (measured 3-16x slower synthesis at idle and standstill).
		value = std::fabs(d) < 1e-6f ? target : value + k * d;
		return value;
	}
};

// Flushes subnormal floats to zero while it lives (filter tails decaying towards silence are
// otherwise many times slower on x86 and ARM). Restores the previous mode on exit.
class DenormalGuard {
public:
	DenormalGuard() {
#if defined(OMNIA_AUDIO_SSE)
		saved_ = _mm_getcsr();
		_mm_setcsr(saved_ | 0x8040u); // FTZ + DAZ
#elif defined(__aarch64__)
		uint64_t fpcr;
		__asm__ __volatile__("mrs %0, fpcr" : "=r"(fpcr));
		saved_ = fpcr;
		fpcr |= (uint64_t(1) << 24); // FZ
		__asm__ __volatile__("msr fpcr, %0" : : "r"(fpcr));
#endif
	}
	~DenormalGuard() {
#if defined(OMNIA_AUDIO_SSE)
		_mm_setcsr(static_cast<unsigned int>(saved_));
#elif defined(__aarch64__)
		const uint64_t fpcr = saved_;
		__asm__ __volatile__("msr fpcr, %0" : : "r"(fpcr));
#endif
	}
	DenormalGuard(const DenormalGuard &) = delete;
	DenormalGuard &operator=(const DenormalGuard &) = delete;

private:
	uint64_t saved_ = 0;
};

// Soft limiter: transparent below ~0.5, saturates smoothly towards +-1.
inline float soft_clip(float x) {
	if (x > 3.0f) {
		return 1.0f;
	}
	if (x < -3.0f) {
		return -1.0f;
	}
	const float x2 = x * x;
	return x * (27.0f + x2) / (27.0f + 9.0f * x2);
}

// Last step of a voice: limited, and never past +-1 (soft_clip() rounds to 1.0000001 just below 3).
inline float to_output(float x) {
	const float y = soft_clip(x);
	return y > 1.0f ? 1.0f : (y < -1.0f ? -1.0f : y);
}

inline float clamp01(float x) { return x < 0.0f ? 0.0f : (x > 1.0f ? 1.0f : x); }

inline float smoothstep(float e0, float e1, float x) {
	const float t = clamp01((x - e0) / (e1 - e0));
	return t * t * (3.0f - 2.0f * t);
}

} // namespace omnia::audio
