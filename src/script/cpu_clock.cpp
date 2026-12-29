#include "cpu_clock.h"

#include <algorithm>
#include <chrono>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <time.h>
#endif

namespace omnia::script {

namespace {

double steady_ms() {
	return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

#ifdef _WIN32

// GetThreadTimes only advances with the timer interrupt (usually every 15.6 ms), see
// cpu_error_ms. QueryThreadCycleTime is finer, but its cycles have no fixed length: Microsoft's
// documentation says not to convert them to time.
double thread_cpu_ms() {
	FILETIME created, exited, kernel, user;
	if (!GetThreadTimes(GetCurrentThread(), &created, &exited, &kernel, &user)) {
		return -1.0;
	}
	const auto ms = [](const FILETIME &t) {
		return static_cast<double>((static_cast<unsigned long long>(t.dwHighDateTime) << 32) | t.dwLowDateTime) / 1e4;
	};
	return ms(kernel) + ms(user);
}

double thread_cpu_error_ms() {
	DWORD adjustment = 0, increment = 0; // increment: 100 ns between two timer interrupts
	BOOL disabled = FALSE;
	const double ms = GetSystemTimeAdjustment(&adjustment, &increment, &disabled) ? increment / 1e4 : 0.0;
	return std::max(ms, 16.0);
}

#else

// Linux and macOS: nanoseconds, read from the scheduler's own accounting.
double thread_cpu_ms() {
	timespec t;
	if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t) != 0) {
		return -1.0;
	}
	return static_cast<double>(t.tv_sec) * 1e3 + static_cast<double>(t.tv_nsec) / 1e6;
}

double thread_cpu_error_ms() {
	return 0.0;
}

#endif

} // namespace

const CpuClock &CpuClock::thread() {
	static const CpuClock clock{ &steady_ms, &thread_cpu_ms, thread_cpu_error_ms() };
	return clock;
}

void CpuStopwatch::start() {
	wall_start_ = clock_->wall_ms();
	cpu_start_ = clock_->cpu_ms();
}

double CpuStopwatch::ms() const {
	const double cpu = clock_->cpu_ms();
	const double wall = clock_->wall_ms() - wall_start_;
	if (cpu_start_ < 0.0 || cpu < 0.0) {
		return wall;
	}
	return std::min(wall, cpu - cpu_start_ + clock_->cpu_error_ms);
}

bool CpuStopwatch::over(double limit_ms) const {
	return clock_->wall_ms() - wall_start_ > limit_ms && ms() > limit_ms;
}

} // namespace omnia::script
