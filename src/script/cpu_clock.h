#pragma once
// CPU time of the calling thread, for the time budgets of vehicle scripts (lua_sandbox.h).
// Wall-clock time also counts what the script has no part in: a busy machine that takes the
// thread off its core for 50 ms would disable a healthy script.

namespace omnia::script {

// Where a CpuStopwatch reads its times (ms since any fixed point). Tests pass their own.
struct CpuClock {
	double (*wall_ms)();
	double (*cpu_ms)(); // of the calling thread; negative = not available
	// How much less than the true CPU time a difference of two readings may show: 0 where the
	// clock is fine (Linux, macOS), one timer interrupt on Windows.
	double cpu_error_ms;

	static const CpuClock &thread();
};

// Measures on one thread: start() and the reads must come from the same one.
//
// The result is never below the CPU time used (up to cpu_error_ms, which is added) and never above
// the wall-clock time: with a coarse or missing CPU clock it is stricter, not more generous.
class CpuStopwatch {
public:
	explicit CpuStopwatch(const CpuClock &clock = CpuClock::thread()) : clock_(&clock) { start(); }
	void start();
	double ms() const;
	// ms() > limit_ms, but asks the slower CPU clock only once the wall clock is over the limit.
	bool over(double limit_ms) const;

private:
	const CpuClock *clock_;
	double wall_start_ = 0.0;
	double cpu_start_ = 0.0;
};

} // namespace omnia::script
