#ifndef KESTREL_MEM_ATOMICS_H
#define KESTREL_MEM_ATOMICS_H

#include <stdint.h>
#include <stdbool.h>

#if defined(__clang__) || defined(__GNUC__)
#if defined(__linux__)
#include <sched.h>
#endif
static inline void kestrel_spin_lock(uint32_t* p) {
	if (__builtin_expect(__atomic_exchange_n(p, 1u, __ATOMIC_ACQUIRE) == 0u, 1)) {
		return;
	}
	unsigned spins = 0;
	for (;;) {
		while (__atomic_load_n(p, __ATOMIC_RELAXED) != 0u) {
#if defined(__x86_64__) || defined(__i386__)
			__builtin_ia32_pause();
#endif
			if ((++spins & 63u) == 0u) {
#if defined(__linux__)
				sched_yield();
#endif
			}
		}
		if (__atomic_exchange_n(p, 1u, __ATOMIC_ACQUIRE) == 0u) {
			return;
		}
	}
}
static inline void kestrel_spin_unlock(uint32_t* p) {
	__atomic_store_n(p, 0u, __ATOMIC_RELEASE);
}
static inline uint64_t kestrel_atomic_load_acq_u64(const uint64_t* p) {
	return __atomic_load_n(p, __ATOMIC_ACQUIRE);
}
static inline uint64_t kestrel_atomic_load_rlx_u64(const uint64_t* p) {
	return __atomic_load_n(p, __ATOMIC_RELAXED);
}
static inline void kestrel_atomic_store_rel_u64(uint64_t* p, uint64_t v) {
	__atomic_store_n(p, v, __ATOMIC_RELEASE);
}
static inline void kestrel_atomic_store_rlx_u64(uint64_t* p, uint64_t v) {
	__atomic_store_n(p, v, __ATOMIC_RELAXED);
}
static inline bool kestrel_atomic_cas_acq_rel_u64(uint64_t* p, uint64_t expected, uint64_t desired) {
	return __atomic_compare_exchange_n(p, &expected, desired, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}
static inline uint64_t kestrel_atomic_fetch_add_rlx_u64(uint64_t* p, uint64_t delta) {
	return __atomic_fetch_add(p, delta, __ATOMIC_RELAXED);
}
static inline int32_t kestrel_atomic_load_rlx_i32(const int32_t* p) {
	return __atomic_load_n(p, __ATOMIC_RELAXED);
}
static inline void kestrel_atomic_store_rlx_i32(int32_t* p, int32_t v) {
	__atomic_store_n(p, v, __ATOMIC_RELAXED);
}
static inline int32_t kestrel_atomic_fetch_sub_rlx_i32(int32_t* p, int32_t delta) {
	return __atomic_fetch_sub(p, delta, __ATOMIC_RELAXED);
}
static inline void kestrel_prefetch_read(const void* p) {
	__builtin_prefetch(p, 0, 1);
}
static inline void kestrel_prefetch_write(const void* p) {
	__builtin_prefetch(p, 1, 1);
}
#else
#include <stdatomic.h>
static inline void kestrel_prefetch_read(const void* p) {
	(void)p;
}
static inline void kestrel_prefetch_write(const void* p) {
	(void)p;
}
static inline uint64_t kestrel_atomic_load_acq_u64(const uint64_t* p) {
	return atomic_load_explicit((const _Atomic uint64_t*)p, memory_order_acquire);
}
static inline uint64_t kestrel_atomic_load_rlx_u64(const uint64_t* p) {
	return atomic_load_explicit((const _Atomic uint64_t*)p, memory_order_relaxed);
}
static inline void kestrel_atomic_store_rel_u64(uint64_t* p, uint64_t v) {
	atomic_store_explicit((_Atomic uint64_t*)p, v, memory_order_release);
}
static inline void kestrel_atomic_store_rlx_u64(uint64_t* p, uint64_t v) {
	atomic_store_explicit((_Atomic uint64_t*)p, v, memory_order_relaxed);
}
static inline bool kestrel_atomic_cas_acq_rel_u64(uint64_t* p, uint64_t expected, uint64_t desired) {
	return atomic_compare_exchange_strong_explicit((_Atomic uint64_t*)p, &expected, desired, memory_order_acq_rel, memory_order_acquire);
}
static inline uint64_t kestrel_atomic_fetch_add_rlx_u64(uint64_t* p, uint64_t delta) {
	return atomic_fetch_add_explicit((_Atomic uint64_t*)p, delta, memory_order_relaxed);
}
static inline int32_t kestrel_atomic_load_rlx_i32(const int32_t* p) {
	return atomic_load_explicit((const _Atomic int32_t*)p, memory_order_relaxed);
}
static inline void kestrel_atomic_store_rlx_i32(int32_t* p, int32_t v) {
	atomic_store_explicit((_Atomic int32_t*)p, v, memory_order_relaxed);
}
static inline int32_t kestrel_atomic_fetch_sub_rlx_i32(int32_t* p, int32_t delta) {
	return atomic_fetch_sub_explicit((_Atomic int32_t*)p, delta, memory_order_relaxed);
}
static inline void kestrel_spin_lock(uint32_t* p) {
	uint32_t zero = 0u;
	while (!atomic_compare_exchange_weak_explicit((_Atomic uint32_t*)p, &zero, 1u, memory_order_acquire, memory_order_relaxed)) {
		zero = 0u;
	}
}
static inline void kestrel_spin_unlock(uint32_t* p) {
	atomic_store_explicit((_Atomic uint32_t*)p, 0u, memory_order_release);
}
#endif

#endif
