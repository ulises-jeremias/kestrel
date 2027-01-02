module mem

import sync
import sync.stdatomic

$if linux && !freestanding && !syscalls {
	#include <dlfcn.h>

	fn C.dlopen(filename &char, flags int) voidptr
	fn C.dlsym(handle voidptr, symbol &char) voidptr
	fn C.getenv(name &char) &char
	fn C.snprintf(buf &char, size uint, fmt &char, ...voidptr) int
}

type JeMallctlFn = fn (&char, voidptr, &uint, voidptr, uint) int

@[noalloc]
fn C.kestrel_claim_thread_arena_pin() bool

struct JemallocCtlState {
mut:
	init_state  i64 // 0 = uninit, 2 = resolved
	mu          sync.Mutex
	fn_ptr      voidptr
	compact_cap u32
	arena_rr    u64
}

const je_ctl_state = &JemallocCtlState{}

fn resolve_je_mallctl() voidptr {
	$if linux && !freestanding && !syscalls {
		mut st := unsafe { je_ctl_state }
		if stdatomic.load_i64(&st.init_state) != 2 {
			st.mu.lock()
			if stdatomic.load_i64(&st.init_state) != 2 {
				dlh := unsafe { C.dlopen(nil, C.RTLD_LAZY) }
				if !isnil(dlh) {
					st.fn_ptr = unsafe { C.dlsym(dlh, c'mallctl') }
				}
				stdatomic.store_i64(&st.init_state, 2)
			}
			st.mu.unlock()
		}
		return st.fn_ptr
	}
	return nil
}

// configure_allocator_decay updates jemalloc default and per-arena dirty/muzzy decay timers.
// Returns true if jemalloc's `mallctl` is active and updated, false otherwise.
pub fn configure_allocator_decay(dirty_ms i64, muzzy_ms i64) bool {
	$if linux && !freestanding && !syscalls {
		fptr := resolve_je_mallctl()
		if isnil(fptr) {
			return false
		}
		mc := unsafe { JeMallctlFn(fptr) }
		mut d := dirty_ms
		mut m := muzzy_ms
		unsafe {
			mc(c'arenas.dirty_decay_ms', nil, nil, &d, sizeof(d))
			mc(c'arenas.muzzy_decay_ms', nil, nil, &m, sizeof(m))
		}
		mut narenas := u32(0)
		mut sz := uint(sizeof(narenas))
		if unsafe { mc(c'arenas.narenas', &narenas, &sz, nil, 0) } == 0 {
			mut key := [64]u8{}
			for i in u32(0) .. narenas {
				unsafe {
					C.snprintf(&char(&key[0]), 64, c'arena.%u.dirty_decay_ms', i)
					mc(&char(&key[0]), nil, nil, &d, sizeof(d))
					C.snprintf(&char(&key[0]), 64, c'arena.%u.muzzy_decay_ms', i)
					mc(&char(&key[0]), nil, nil, &m, sizeof(m))
				}
			}
		}
		return true
	}
	return false
}

// configure_allocator_decay_if_unset updates jemalloc default and per-arena decay
// timers only when MALLOC_CONF is unset in the environment, preserving explicit
// operator overrides on long-lived watch/LSP/API entry points.
pub fn configure_allocator_decay_if_unset(dirty_ms i64, muzzy_ms i64) bool {
	$if linux && !freestanding && !syscalls {
		if !isnil(unsafe { C.getenv(c'MALLOC_CONF') }) {
			return false
		}
	}
	return configure_allocator_decay(dirty_ms, muzzy_ms)
}

// purge_allocator_pages flushes the caller's tcache and unused dirty pages across all jemalloc arenas.
pub fn purge_allocator_pages() bool {
	$if linux && !freestanding && !syscalls {
		fptr := resolve_je_mallctl()
		if isnil(fptr) {
			return false
		}
		mc := unsafe { JeMallctlFn(fptr) }
		unsafe {
			_ = mc(c'thread.tcache.flush', nil, nil, nil, 0)
			return mc(c'arena.4096.purge', nil, nil, nil, 0) == 0
		}
	}
	return false
}

// flush_caller_tcache flushes the calling thread's jemalloc tcache bins.
@[inline]
pub fn flush_caller_tcache() bool {
	$if linux && !freestanding && !syscalls {
		fptr := resolve_je_mallctl()
		if isnil(fptr) {
			return false
		}
		mc := unsafe { JeMallctlFn(fptr) }
		return unsafe { mc(c'thread.tcache.flush', nil, nil, nil, 0) == 0 }
	}
	return false
}

// compact_arena_cap_for_opt_narenas returns the compact arena cap when jemalloc's
// configured opt.narenas exceeds 8 (e.g., unbounded 4*ncpus builds), or 0 when
// opt.narenas is already bounded (<= 8) so jemalloc's native arena chooser runs
// without stranding arena.opt_narenas or forcing arena.0 contention.
pub fn compact_arena_cap_for_opt_narenas(opt_narenas u32) u32 {
	if opt_narenas > 8 {
		return u32(8)
	}
	return u32(0)
}

// compact_arena_slot maps a round-robin thread index onto [0, cap) for any cap > 0.
@[inline]
pub fn compact_arena_slot(idx u64, cap u32) u32 {
	if cap == 0 {
		return u32(0)
	}
	return u32(idx % u64(cap))
}

// pin_compact_arena binds each worker thread once to one of the first 8 jemalloc
// arenas (0..7) when opt.narenas > 8 and MALLOC_CONF is unset, cutting per-arena slab
// and dirty-page fragmentation without serializing worker threads onto 4 arenas.
@[noinline]
pub fn pin_compact_arena() {
	$if linux && !freestanding && !syscalls {
		if !C.kestrel_claim_thread_arena_pin() {
			return
		}
		mut st := unsafe { je_ctl_state }
		if st.compact_cap == 0 {
			return
		}
		fptr := resolve_je_mallctl()
		if isnil(fptr) {
			return
		}
		mc := unsafe { JeMallctlFn(fptr) }
		idx := atomic_fetch_add_rlx_u64(&st.arena_rr, 1)
		mut next_arena := compact_arena_slot(idx, st.compact_cap)
		mut old_arena := u32(0)
		mut sz := uint(sizeof(old_arena))
		unsafe {
			_ = mc(c'thread.arena', &old_arena, &sz, &next_arena, sizeof(next_arena))
		}
	}
}

// allocator_mem_stats returns (allocated, active, resident) bytes from jemalloc, or (0,0,0).
pub fn allocator_mem_stats() (u64, u64, u64) {
	$if linux && !freestanding && !syscalls {
		fptr := resolve_je_mallctl()
		if isnil(fptr) {
			return u64(0), u64(0), u64(0)
		}
		mc := unsafe { JeMallctlFn(fptr) }
		mut epoch := u64(1)
		mut esz := uint(sizeof(epoch))
		mut allocated := uint(0)
		mut active := uint(0)
		mut resident := uint(0)
		mut sz1 := uint(sizeof(allocated))
		mut sz2 := uint(sizeof(active))
		mut sz3 := uint(sizeof(resident))
		unsafe {
			_ = mc(c'epoch', &epoch, &esz, &epoch, esz)
			_ = mc(c'stats.allocated', &allocated, &sz1, nil, 0)
			_ = mc(c'stats.active', &active, &sz2, nil, 0)
			_ = mc(c'stats.resident', &resident, &sz3, nil, 0)
		}
		return u64(allocated), u64(active), u64(resident)
	}
	return u64(0), u64(0), u64(0)
}

fn init() {
	// Respect explicit MALLOC_CONF overrides; otherwise enable bounded dirty decay (250ms)
	// and disable muzzy retention (0ms) so freed phase buffers return to the OS before peak
	// RSS without 10ms mid-check MADV_DONTNEED + #PF refault churn.
	$if linux && !freestanding && !syscalls {
		if !isnil(unsafe { C.getenv(c'MALLOC_CONF') }) {
			return
		}
		fptr := resolve_je_mallctl()
		if !isnil(fptr) {
			mc := unsafe { JeMallctlFn(fptr) }
			mut opt_narenas := u32(0)
			mut nsz := uint(sizeof(opt_narenas))
			// Query opt.narenas rather than arenas.narenas because jemalloc 5.4 reports
			// arenas.narenas == opt.narenas + 1 (arena.0 bootstrap + auto arenas 1..N).
			if unsafe { mc(c'opt.narenas', &opt_narenas, &nsz, nil, 0) } == 0 {
				mut st := unsafe { je_ctl_state }
				st.compact_cap = compact_arena_cap_for_opt_narenas(opt_narenas)
			}
			mut cur_d := i64(0)
			mut cur_m := i64(0)
			mut dsz := uint(sizeof(cur_d))
			mut msz := uint(sizeof(cur_m))
			if unsafe {
				mc(c'arenas.dirty_decay_ms', &cur_d, &dsz, nil, 0) == 0
					&& mc(c'arenas.muzzy_decay_ms', &cur_m, &msz, nil, 0) == 0
					&& cur_d == 250 && cur_m == 0
			} {
				pin_compact_arena()
				return
			}
		}
	}
	_ = configure_allocator_decay(250, 0)
	pin_compact_arena()
}
