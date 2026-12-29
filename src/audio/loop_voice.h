#pragma once
// Engine sound from recordings: loops taken at fixed rpm, with and without load. The voice
// crossfades between neighbouring rpm and by load and pitches every loop to the current rpm.
// Below the lowest and above the highest loop the pitch keeps following the rpm.
// Pure C++, no Godot includes; no allocation while rendering.

#include <cstdint>
#include <memory>
#include <vector>

#include "audio/dsp.h"

namespace omnia::audio {

struct EngineLoop {
	std::vector<float> samples; // mono, seamless
	float rate = 48000.0f; // Hz
	float rpm = 600.0f; // of the recording
	float load = -1.0f; // 0 without, 1 with full load, < 0 = used for every load
	float volume = 1.0f;
};

// Loops prepared for playback (octave copies against aliasing when pitched up). Immutable: the
// audio thread only reads it.
class LoopSet {
public:
	explicit LoopSet(const std::vector<EngineLoop> &loops);
	bool empty() const { return loops_.empty(); }

private:
	friend class LoopVoice;
	static constexpr int LEVELS = 3; // full rate, 1/2, 1/4
	struct Loop {
		std::vector<float> level[LEVELS];
		float rate = 48000.0f, rpm = 600.0f, volume = 1.0f, load = -1.0f;
		bool both = false; // plays with and without load
		bool follows = false; // not recorded for the load it plays at: gets louder / softer with the accelerator
	};
	std::vector<Loop> loops_;
	std::vector<int> idle_, load_; // loops used without / with load, by rising rpm
	bool load_only_ = false; // nothing recorded without load
};

class LoopVoice {
public:
	void configure(std::shared_ptr<const LoopSet> set, float rate);
	// `load` 0..1 = accelerator. Overwrites `out` with `frames` mono samples in [-1, 1].
	void render(float rpm, float load, float running, float *out, int frames);
	static constexpr int MAX_LOOPS = 24;

private:
	float play(int loop, float rpm) const;

	std::shared_ptr<const LoopSet> set_;
	float rate_ = 48000.0f;
	double position_[MAX_LOOPS] = {}; // share of the loop, 0..1 (the same place in every octave copy)
	Smoothed rpm1_, rpm2_, load_, running_;
	OnePole dull_;
	bool started_ = false;
};

} // namespace omnia::audio
