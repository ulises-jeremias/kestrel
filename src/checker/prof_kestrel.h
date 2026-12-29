#ifndef KESTREL_PROF_H
#define KESTREL_PROF_H

#include <stdint.h>
#if defined(__linux__) || defined(__APPLE__)
#include <time.h>
#endif

static inline void* kestrel_prof_state_slot(void* next_ptr, int set_mode) {
	static void* g_kestrel_prof_state = (void*)0;
	if (set_mode) {
		g_kestrel_prof_state = next_ptr;
	}
	return g_kestrel_prof_state;
}

static inline uint64_t kestrel_prof_mono_ns(void) {
#if defined(__linux__) || defined(__APPLE__)
	struct timespec ts;
	if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
		return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
	}
#endif
	return 0ULL;
}

#endif
