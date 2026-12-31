#ifndef KESTREL_MEM_ATOMICS_H
#define KESTREL_MEM_ATOMICS_H

#include <stdint.h>
#include <stdbool.h>

#if defined(__clang__) || defined(__GNUC__)
#if defined(__has_feature)
#if __has_feature(thread_sanitizer)
#define KESTREL_TSAN 1
#endif
#endif
#if !defined(KESTREL_TSAN) && defined(__SANITIZE_THREAD__)
#define KESTREL_TSAN 1
#endif
#if !defined(KESTREL_TSAN)
#define KESTREL_TSAN 0
#endif
#if defined(__linux__)
#include <sched.h>
#include <stdlib.h>
#include <pthread.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <linux/membarrier.h>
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
static inline uint32_t kestrel_atomic_load_acq_u32(const uint32_t* p) {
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
static inline bool kestrel_atomic_cas_acq_rel_u32(uint32_t* p, uint32_t expected, uint32_t desired) {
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
static inline void kestrel_cpu_pause(void) {
#if defined(__x86_64__) || defined(_M_X64) || defined(__i386__)
	__builtin_ia32_pause();
#elif defined(__aarch64__)
	__asm__ __volatile__("yield");
#endif
}
static inline void kestrel_prefetch_write(const void* p) {
	__builtin_prefetch(p, 1, 1);
}
#else
#include <stdatomic.h>
static inline void kestrel_cpu_pause(void) {
}
static inline void kestrel_prefetch_read(const void* p) {
	(void)p;
}
static inline void kestrel_prefetch_write(const void* p) {
	(void)p;
}
static inline uint64_t kestrel_atomic_load_acq_u64(const uint64_t* p) {
	return atomic_load_explicit((const _Atomic uint64_t*)p, memory_order_acquire);
}
static inline uint32_t kestrel_atomic_load_acq_u32(const uint32_t* p) {
	return atomic_load_explicit((const _Atomic uint32_t*)p, memory_order_acquire);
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
static inline bool kestrel_atomic_cas_acq_rel_u32(uint32_t* p, uint32_t expected, uint32_t desired) {
	return atomic_compare_exchange_strong_explicit((_Atomic uint32_t*)p, &expected, desired, memory_order_acq_rel, memory_order_acquire);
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

// ============================================================================
// Lightweight Thread-Local Epoch-Based Reclamation (EBR)
// Uses Linux sys_membarrier(MEMBARRIER_CMD_PRIVATE_EXPEDITED) so reader enter/exit
// has zero atomic RMWs and zero hardware memory fences in release builds.
// ============================================================================

#define KESTREL_EBR_MAX_SLOTS 1024

typedef struct KestrelEbrSlot {
	uint64_t epoch;
	uint32_t depth;
	uint32_t in_use;
	uint64_t pad[6];
} KestrelEbrSlot;

typedef struct KestrelEbrState {
	uint64_t global_epoch;
	uint32_t membarrier_ok;
	uint32_t slot_lock;
	uint32_t overflowed;
	uint32_t pad0_u32;
	uint64_t pad0[5];
	KestrelEbrSlot slots[KESTREL_EBR_MAX_SLOTS];
} KestrelEbrState;

#if (defined(__clang__) || defined(__GNUC__)) && defined(__linux__)
static _Thread_local KestrelEbrSlot* kestrel_ebr_tls_slot = NULL;
static pthread_key_t kestrel_ebr_pthread_key;
static pthread_once_t kestrel_ebr_key_once = PTHREAD_ONCE_INIT;

static void kestrel_ebr_thread_dtor(void* ptr) {
	KestrelEbrSlot* sl = (KestrelEbrSlot*)ptr;
	if (sl != NULL) {
		sl->depth = 0u;
		__atomic_store_n(&sl->epoch, UINT64_MAX, __ATOMIC_RELEASE);
		__atomic_store_n(&sl->in_use, 0u, __ATOMIC_RELEASE);
	}
}

static void kestrel_ebr_make_key(void) {
	pthread_key_create(&kestrel_ebr_pthread_key, kestrel_ebr_thread_dtor);
}

static inline KestrelEbrState* kestrel_ebr_alloc_state(void) {
	pthread_once(&kestrel_ebr_key_once, kestrel_ebr_make_key);
	KestrelEbrState* st = (KestrelEbrState*)calloc(1, sizeof(KestrelEbrState));
	if (st == NULL) {
		return NULL;
	}
	st->global_epoch = 1ULL;
	for (int i = 0; i < KESTREL_EBR_MAX_SLOTS; i++) {
		st->slots[i].epoch = UINT64_MAX;
	}
#if !KESTREL_TSAN
	if (syscall(SYS_membarrier, MEMBARRIER_CMD_REGISTER_PRIVATE_EXPEDITED, 0) == 0) {
		st->membarrier_ok = 1u;
	}
#endif
	return st;
}

__attribute__((noinline))
static KestrelEbrSlot* kestrel_ebr_register_slot(KestrelEbrState* st) {
	if (st == NULL) {
		return NULL;
	}
	pthread_once(&kestrel_ebr_key_once, kestrel_ebr_make_key);
	kestrel_spin_lock(&st->slot_lock);
	KestrelEbrSlot* found = NULL;
	for (int i = 0; i < KESTREL_EBR_MAX_SLOTS; i++) {
		if (__atomic_load_n(&st->slots[i].in_use, __ATOMIC_ACQUIRE) == 0u) {
			st->slots[i].depth = 0u;
			__atomic_store_n(&st->slots[i].epoch, UINT64_MAX, __ATOMIC_RELAXED);
			__atomic_store_n(&st->slots[i].in_use, 1u, __ATOMIC_RELEASE);
			found = &st->slots[i];
			break;
		}
	}
	if (found == NULL) {
		__atomic_store_n(&st->overflowed, 1u, __ATOMIC_RELEASE);
	}
	kestrel_spin_unlock(&st->slot_lock);
	if (found != NULL) {
		kestrel_ebr_tls_slot = found;
		pthread_setspecific(kestrel_ebr_pthread_key, found);
	}
	return found;
}

static inline bool kestrel_ebr_enter(KestrelEbrState* st) {
	KestrelEbrSlot* sl = kestrel_ebr_tls_slot;
	bool first = false;
	if (__builtin_expect(sl == NULL, 0)) {
		sl = kestrel_ebr_register_slot(st);
		if (__builtin_expect(sl == NULL, 0)) {
			return false;
		}
		first = true;
	}
	if (__builtin_expect(sl->depth++ == 0u, 1)) {
		uint64_t g = __atomic_load_n(&st->global_epoch, __ATOMIC_RELAXED);
		__atomic_store_n(&sl->epoch, g, __ATOMIC_RELAXED);
#if KESTREL_TSAN
		__atomic_thread_fence(__ATOMIC_SEQ_CST);
#else
		if (__builtin_expect(st->membarrier_ok == 1u, 1)) {
			__asm__ volatile("" ::: "memory");
		} else {
			__atomic_thread_fence(__ATOMIC_SEQ_CST);
		}
#endif
	}
	return first;
}

static inline void kestrel_ebr_exit(void) {
	KestrelEbrSlot* sl = kestrel_ebr_tls_slot;
	if (__builtin_expect(sl != NULL && --sl->depth == 0u, 1)) {
		__atomic_store_n(&sl->epoch, UINT64_MAX, __ATOMIC_RELEASE);
	}
}

static inline bool kestrel_ebr_is_pinned(void) {
	KestrelEbrSlot* sl = kestrel_ebr_tls_slot;
	return sl != NULL && sl->depth > 0u;
}

static inline bool kestrel_ebr_is_supported(void) {
	return true;
}

static _Thread_local uint8_t kestrel_arena_pinned = 0;

static inline bool kestrel_claim_thread_arena_pin(void) {
	if (__builtin_expect(kestrel_arena_pinned != 0, 1)) {
		return false;
	}
	kestrel_arena_pinned = 1;
	return true;
}

static inline uint64_t kestrel_ebr_current_epoch(KestrelEbrState* st) {
	__atomic_thread_fence(__ATOMIC_SEQ_CST);
	return __atomic_load_n(&st->global_epoch, __ATOMIC_ACQUIRE);
}

static inline uint64_t kestrel_ebr_quiesce(KestrelEbrState* st, uint64_t* out_cur_epoch) {
	if (st == NULL || __atomic_load_n(&st->overflowed, __ATOMIC_ACQUIRE) != 0u) {
		*out_cur_epoch = 0ULL;
		return 0ULL;
	}
	uint64_t prev = __atomic_fetch_add(&st->global_epoch, 1ULL, __ATOMIC_SEQ_CST);
	*out_cur_epoch = prev;
#if !KESTREL_TSAN
	if (st->membarrier_ok == 1u) {
		syscall(SYS_membarrier, MEMBARRIER_CMD_PRIVATE_EXPEDITED, 0);
	} else {
		__atomic_thread_fence(__ATOMIC_SEQ_CST);
	}
#else
	__atomic_thread_fence(__ATOMIC_SEQ_CST);
#endif
	uint64_t min_ep = UINT64_MAX;
	for (int i = 0; i < KESTREL_EBR_MAX_SLOTS; i++) {
		if (__atomic_load_n(&st->slots[i].in_use, __ATOMIC_ACQUIRE) != 0u) {
			uint64_t ep = __atomic_load_n(&st->slots[i].epoch, __ATOMIC_ACQUIRE);
			if (ep < min_ep) {
				min_ep = ep;
			}
		}
	}
	return min_ep;
}
#else
#include <stdlib.h>
static inline KestrelEbrState* kestrel_ebr_alloc_state(void) {
	return (KestrelEbrState*)calloc(1, sizeof(KestrelEbrState));
}
static inline bool kestrel_ebr_enter(KestrelEbrState* st) { (void)st; return false; }
static inline void kestrel_ebr_exit(void) {}
static inline bool kestrel_ebr_is_pinned(void) { return false; }
static inline bool kestrel_ebr_is_supported(void) { return false; }
static inline bool kestrel_claim_thread_arena_pin(void) { return false; }
static inline uint64_t kestrel_ebr_current_epoch(KestrelEbrState* st) {
	return st ? st->global_epoch : 1ULL;
}
static inline uint64_t kestrel_ebr_quiesce(KestrelEbrState* st, uint64_t* out_cur_epoch) {
	(void)st;
	*out_cur_epoch = 0ULL;
	return 0ULL;
}
#endif

#endif
