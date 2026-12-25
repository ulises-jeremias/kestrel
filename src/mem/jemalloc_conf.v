module mem

import sync
import sync.stdatomic

$if linux && !freestanding && !syscalls {
	#include <dlfcn.h>

	fn C.dlopen(filename &char, flags int) voidptr
	fn C.dlsym(handle voidptr, symbol &char) voidptr
	fn C.snprintf(buf &char, size uint, fmt &char, ...voidptr) int
}

type JeMallctlFn = fn (&char, voidptr, &uint, voidptr, uint) int

struct JemallocCtlState {
mut:
	init_state i64 // 0 = uninit, 2 = resolved
	mu         sync.Mutex
	fn_ptr     voidptr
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
	return unsafe { nil }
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
	// Reclaim freed dirty extents at 20 ms across multi-arena AST/binder bursts while
	// keeping muzzy_decay_ms=0 so freed pages return directly via MADV_DONTNEED.
	// 20 ms sits right at the empirical RSS-vs-speed knee (-169M resident vs 40 ms on t3-server
	// while avoiding 10 ms decay thrash on fast runs).
	_ = configure_allocator_decay(20, 0)
}
