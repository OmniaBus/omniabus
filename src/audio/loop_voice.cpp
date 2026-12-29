#include "audio/loop_voice.h"

#include <algorithm>
#include <cmath>

namespace omnia::audio {

namespace {

// Half-band low-pass and decimation of a loop (windowed sinc, circular: the copy loops as well).
std::vector<float> half(const std::vector<float> &x) {
	constexpr int REACH = 15;
	float h[REACH + 1];
	float sum = 0.0f;
	for (int k = 0; k <= REACH; ++k) {
		const float sinc = k == 0 ? 0.45f : std::sin(0.45f * PI * static_cast<float>(k)) / (PI * static_cast<float>(k));
		h[k] = sinc * (0.5f + 0.5f * std::cos(PI * static_cast<float>(k) / static_cast<float>(REACH + 1)));
		sum += k == 0 ? h[k] : 2.0f * h[k];
	}
	const std::size_t n = x.size();
	std::vector<float> y(n / 2);
	for (std::size_t i = 0; i < y.size(); ++i) {
		const std::size_t c = 2 * i + n;
		float v = h[0] * x[c % n];
		for (std::size_t k = 1; k <= REACH; ++k) {
			v += h[k] * (x[(c + k) % n] + x[(c - k) % n]);
		}
		y[i] = v / sum;
	}
	return y;
}

} // namespace

LoopSet::LoopSet(const std::vector<EngineLoop> &loops) {
	for (const EngineLoop &l : loops) {
		const bool twice = std::any_of(loops_.begin(), loops_.end(), [&](const Loop &o) { return o.rpm == l.rpm && o.load == l.load; });
		if (twice || l.samples.size() < 256 || !(l.rpm > 0.0f) || static_cast<int>(loops_.size()) >= LoopVoice::MAX_LOOPS) {
			continue;
		}
		Loop p;
		p.rate = l.rate;
		p.rpm = l.rpm;
		p.volume = l.volume;
		p.load = l.load;
		p.level[0] = l.samples;
		if (p.level[0].size() % 4 != 0) { // the octave copies must cover exactly the same loop
			p.level[0].resize(p.level[0].size() / 4 * 4);
		}
		p.level[1] = half(p.level[0]);
		p.level[2] = half(p.level[1]);
		const int index = static_cast<int>(loops_.size());
		loops_.push_back(std::move(p));
		if (l.load < 0.0f || l.load < 0.5f) {
			idle_.loops.push_back(index);
		}
		if (l.load < 0.0f || l.load >= 0.5f) {
			load_.loops.push_back(index);
		}
	}
	const bool any_load = std::any_of(loops.begin(), loops.end(), [](const EngineLoop &l) { return l.load < 0.0f; });
	idle_only_ = load_.loops.empty() || (any_load && idle_.loops == load_.loops);
	load_only_ = idle_.loops.empty();
	if (load_.loops.empty()) {
		load_ = idle_;
	}
	if (idle_.loops.empty()) {
		idle_ = load_;
	}
	for (Layer *layer : { &idle_, &load_ }) {
		std::stable_sort(layer->loops.begin(), layer->loops.end(), [&](int a, int b) { return loops_[a].rpm < loops_[b].rpm; });
	}
}

void LoopVoice::configure(std::shared_ptr<const LoopSet> set, float rate) {
	set_ = std::move(set);
	rate_ = rate;
	for (int i = 0; i < MAX_LOOPS; ++i) {
		position_[i] = std::fmod(0.37 * i, 1.0); // loops of one engine must not start in step
	}
	rpm1_.time(0.05f, rate); // the simulation steps by ~600 rpm when the lock-up clutch closes
	rpm2_.time(0.05f, rate);
	load_.time(0.12f, rate);
	running_.time(0.4f, rate);
	running_.value = 1.0f;
	started_ = false;
}

// One sample of a loop at its position. Pitched up, it comes from an octave copy that does not
// alias; the copies blend into each other, so a rising rpm never switches the timbre.
float LoopVoice::play(int loop, float rpm) const {
	const LoopSet::Loop &l = set_->loops_[static_cast<std::size_t>(loop)];
	const float step = rpm / l.rpm * l.rate / rate_;
	const double at = position_[loop];
	const auto level = [&](int k) {
		const std::vector<float> &x = l.level[k];
		const std::size_t n = x.size();
		const double p = at * static_cast<double>(n);
		const std::size_t i = std::min(static_cast<std::size_t>(p), n - 1);
		const float t = static_cast<float>(p - static_cast<double>(i));
		const float a = x[(i + n - 1) % n], b = x[i], c = x[(i + 1) % n], d = x[(i + 2) % n];
		// Catmull-Rom.
		return b + 0.5f * t * (c - a + t * (2.0f * a - 5.0f * b + 4.0f * c - d + t * (3.0f * (b - c) + d - a)));
	};
	const auto blend = [&](int k, float from, float to) {
		const float u = clamp01((step - from) / (to - from));
		return u <= 0.0f ? level(k) : (u >= 1.0f ? level(k + 1) : level(k) + u * (level(k + 1) - level(k)));
	};
	return l.volume * (step < 2.0f ? blend(0, 1.2f, 1.6f) : blend(1, 2.4f, 3.2f));
}

void LoopVoice::render(float target_rpm, float target_load, float running, float *out, int frames) {
	if (!set_ || set_->empty()) {
		std::fill(out, out + frames, 0.0f);
		return;
	}
	const DenormalGuard denormals;
	target_rpm = std::clamp(target_rpm, 0.0f, 12000.0f);
	if (!started_) {
		rpm1_.value = rpm2_.value = target_rpm;
		load_.value = clamp01(target_load);
		started_ = true;
	}
	// Neighbours in rpm, from the smoothed rpm at the start of the block (blocks are ~5 ms).
	struct Pair {
		int low = 0, high = 0;
	};
	const float centre = rpm2_.value;
	const auto neighbours = [&](const LoopSet::Layer &layer) {
		Pair p{ layer.loops.front(), layer.loops.front() };
		for (int l : layer.loops) {
			p.high = l;
			if (set_->loops_[static_cast<std::size_t>(l)].rpm > centre) {
				break;
			}
			p.low = l;
		}
		return p;
	};
	const Pair idle = neighbours(set_->idle_), loaded = neighbours(set_->load_);
	const bool two_layers = !set_->idle_only_ && !set_->load_only_;
	const float inv_rate = 1.0f / rate_;
	const auto mix = [&](const Pair &p, float rpm) {
		if (p.low == p.high) {
			return play(p.low, rpm);
		}
		const float a = set_->loops_[static_cast<std::size_t>(p.low)].rpm, b = set_->loops_[static_cast<std::size_t>(p.high)].rpm;
		if (b <= a) { // the same rpm twice (a loop for every load beside one for this load)
			return play(p.high, rpm);
		}
		const float u = clamp01(std::log(std::max(rpm, 1.0f) / a) / std::log(b / a));
		// Equal power: the recordings are not in phase with each other.
		return std::cos(0.5f * PI * u) * play(p.low, rpm) + std::sin(0.5f * PI * u) * play(p.high, rpm);
	};
	const int count = static_cast<int>(set_->loops_.size());
	dull_.set(900.0f + 12000.0f * load_.value * load_.value, rate_);
	for (int i = 0; i < frames; ++i) {
		const float rpm = rpm2_.step(rpm1_.step(target_rpm));
		const float load = load_.step(clamp01(target_load));
		float x;
		if (two_layers) {
			x = std::cos(0.5f * PI * load) * mix(idle, rpm) + std::sin(0.5f * PI * load) * mix(loaded, rpm);
		} else {
			x = mix(idle, rpm);
		}
		if (set_->load_only_) {
			// Recorded under load only: softer and duller off the accelerator.
			x = dull_.run(x) * (0.5f + 0.5f * load);
		} else if (set_->idle_only_) {
			// Recorded without load only: louder, and saturation adds the bite that is missing.
			const float drive = 1.0f + 2.0f * load;
			x = soft_clip(x * drive) * (1.0f + 0.35f * load) / std::sqrt(drive); // +8 dB, as the synthesized engine
		}
		for (int l = 0; l < count; ++l) {
			const LoopSet::Loop &q = set_->loops_[static_cast<std::size_t>(l)];
			position_[l] += static_cast<double>(rpm / q.rpm * q.rate * inv_rate) / static_cast<double>(q.level[0].size());
			position_[l] -= std::floor(position_[l]);
		}
		// Off or stalled: a loop cannot slow down to nothing, so it fades below ~150 rpm.
		out[i] = to_output(x * running_.step(running > 0.5f ? 1.0f : 0.0f) * smoothstep(60.0f, 150.0f, rpm));
	}
}

} // namespace omnia::audio
