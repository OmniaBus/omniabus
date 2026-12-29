#include "audio/loop_voice.h"

#include <algorithm>
#include <cmath>

namespace omnia::audio {

namespace {

// Loop `x` at `share` (0..1) of its length, Catmull-Rom.
float at_share(const std::vector<float> &x, double share) {
	const std::size_t n = x.size();
	const double p = share * static_cast<double>(n);
	const std::size_t i = std::min(static_cast<std::size_t>(p), n - 1);
	const float t = static_cast<float>(p - static_cast<double>(i));
	const float a = x[(i + n - 1) % n], b = x[i], c = x[(i + 1) % n], d = x[(i + 2) % n];
	return b + 0.5f * t * (c - a + t * (2.0f * a - 5.0f * b + 4.0f * c - d + t * (3.0f * (b - c) + d - a)));
}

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
	std::vector<float> ring(n + 2 * REACH); // the loop with its neighbours on both sides
	for (std::size_t i = 0; i < ring.size(); ++i) {
		ring[i] = x[(i + n - REACH) % n];
	}
	std::vector<float> y(n / 2);
	for (std::size_t i = 0; i < y.size(); ++i) {
		const float *c = ring.data() + REACH + 2 * i;
		float v = h[0] * c[0];
		for (int k = 1; k <= REACH; ++k) {
			v += h[k] * (c[k] + c[-k]);
		}
		y[i] = v / sum;
	}
	return y;
}

// The loop stretched to the next multiple of 4 samples, for the octave copies: they must cover
// exactly the same loop, and cutting samples off would open the seam.
std::vector<float> stretched(const std::vector<float> &x) {
	const std::size_t n = x.size(), m = (n + 3) / 4 * 4;
	if (m == n) {
		return x;
	}
	std::vector<float> y(m);
	for (std::size_t i = 0; i < m; ++i) {
		y[i] = at_share(x, static_cast<double>(i) / static_cast<double>(m));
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
		p.level[1] = half(stretched(l.samples));
		p.level[2] = half(p.level[1]);
		loops_.push_back(std::move(p));
	}
	// A loop for every load plays in both layers, unless a loop for that load has the same rpm.
	const auto fill = [&](std::vector<int> &layer, bool loaded) {
		const auto own = [&](const Loop &l) { return l.load >= 0.0f && (l.load >= 0.5f) == loaded; };
		for (int i = 0; i < static_cast<int>(loops_.size()); ++i) {
			const Loop &l = loops_[static_cast<std::size_t>(i)];
			const bool replaced = l.load < 0.0f &&
					std::any_of(loops_.begin(), loops_.end(), [&](const Loop &o) { return own(o) && o.rpm == l.rpm; });
			if (own(l) || (l.load < 0.0f && !replaced)) {
				layer.push_back(i);
			}
		}
		std::sort(layer.begin(), layer.end(),
				[&](int a, int b) { return loops_[static_cast<std::size_t>(a)].rpm < loops_[static_cast<std::size_t>(b)].rpm; });
	};
	fill(idle_, false);
	fill(load_, true);
	load_only_ = idle_.empty();
	if (load_.empty()) {
		load_ = idle_;
	}
	if (idle_.empty()) {
		idle_ = load_;
	}
	for (int i : idle_) {
		loops_[static_cast<std::size_t>(i)].both = std::find(load_.begin(), load_.end(), i) != load_.end();
	}
	for (int i : load_) {
		loops_[static_cast<std::size_t>(i)].both = std::find(idle_.begin(), idle_.end(), i) != idle_.end();
	}
	for (int i : load_) { // also a loop for every load that has a no-load neighbour at its rpm
		Loop &l = loops_[static_cast<std::size_t>(i)];
		l.follows = l.both || l.load < 0.0f;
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
	const auto level = [&](int k) { return at_share(l.level[k], at); };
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
	// Neighbours in rpm, chosen again as soon as the smoothed rpm leaves the stretch between them.
	struct Pair {
		int low = 0, high = 0;
		float from = 1.0f, inv_width = 0.0f; // rpm of `low`, 1 / log distance to `high`
		float begin = 0.0f, end = INFINITY; // valid for begin <= rpm < end
	};
	const auto loop_at = [&](int l) -> const LoopSet::Loop & { return set_->loops_[static_cast<std::size_t>(l)]; };
	const auto neighbours = [&](const std::vector<int> &layer, float rpm) {
		Pair p{ layer.front(), layer.front() };
		for (int l : layer) {
			p.high = l;
			if (loop_at(l).rpm > rpm) {
				p.end = loop_at(l).rpm;
				break;
			}
			p.low = l;
			p.begin = loop_at(l).rpm;
		}
		if (p.low != p.high) {
			p.from = loop_at(p.low).rpm;
			p.inv_width = 1.0f / std::log(loop_at(p.high).rpm / p.from);
		}
		return p;
	};
	Pair idle = neighbours(set_->idle_, rpm2_.value), loaded = neighbours(set_->load_, rpm2_.value);
	const bool same = set_->idle_ == set_->load_;
	const float inv_rate = 1.0f / rate_;
	const int count = static_cast<int>(set_->loops_.size());
	dull_.set(900.0f + 12000.0f * load_.value * load_.value, rate_);
	for (int i = 0; i < frames; ++i) {
		const float rpm = rpm2_.step(rpm1_.step(target_rpm));
		const float load = load_.step(clamp01(target_load));
		if (rpm < idle.begin || rpm >= idle.end) {
			idle = neighbours(set_->idle_, rpm);
		}
		if (rpm < loaded.begin || rpm >= loaded.end) {
			loaded = neighbours(set_->load_, rpm);
		}
		// `apart` = recorded for this load, `follow` = the accelerator has to be added. A recording that
		// plays with and without load is one signal: its two shares add up linearly.
		float apart = 0.0f, follow = 0.0f;
		const auto add = [&](int l, float share, float power, float linear) {
			const LoopSet::Loop &q = loop_at(l);
			(q.follows ? follow : apart) += share * (q.both ? linear : power) * play(l, rpm);
		};
		const auto mix = [&](const Pair &p, float power, float linear) {
			if (p.low == p.high) {
				add(p.low, 1.0f, power, linear);
				return;
			}
			const float u = clamp01(std::log(std::max(rpm, 1.0f) / p.from) * p.inv_width);
			// Equal power: the recordings are not in phase with each other.
			add(p.low, std::cos(0.5f * PI * u), power, linear);
			add(p.high, std::sin(0.5f * PI * u), power, linear);
		};
		if (same) {
			mix(idle, 1.0f, 1.0f);
		} else {
			mix(idle, std::cos(0.5f * PI * load), 1.0f - load);
			mix(loaded, std::sin(0.5f * PI * load), load);
		}
		if (set_->load_only_) {
			// Recorded under load only: softer and duller off the accelerator.
			follow = dull_.run(follow) * (0.5f + 0.5f * load);
		} else {
			// No recording of its own under load: louder, and saturation adds the bite that is
			// missing (+8 dB, as the synthesized engine).
			const float drive = 1.0f + 2.0f * load;
			follow = soft_clip(follow * drive) * (1.0f + 0.35f * load) / std::sqrt(drive);
		}
		const float x = apart + follow;
		for (int l = 0; l < count; ++l) {
			const LoopSet::Loop &q = loop_at(l);
			position_[l] += static_cast<double>(rpm / q.rpm * q.rate * inv_rate) / static_cast<double>(q.level[0].size());
			position_[l] -= std::floor(position_[l]);
		}
		// Off or stalled: a loop cannot slow down to nothing, so it fades below ~150 rpm.
		out[i] = to_output(x * running_.step(running > 0.5f ? 1.0f : 0.0f) * smoothstep(60.0f, 150.0f, rpm));
	}
}

} // namespace omnia::audio
