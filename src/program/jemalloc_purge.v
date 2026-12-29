module program

import sync
import sync.stdatomic

$if linux && !freestanding && !syscalls {
	#include <dlfcn.h>

	fn C.dlopen(filename &char, flags int) voidptr
	fn C.dlsym(handle voidptr, symbol &char) voidptr
}

type MallctlFn = fn (&char, voidptr, &uint, voidptr, uint) int

struct JemallocPurgeHandle {
mut:
	mu         sync.Mutex
	init_state i64 // 0 = uninit, 2 = resolved
	fn_ptr     voidptr
}

const je_purge_handle = &JemallocPurgeHandle{}

// purge_allocator_pages flushes unused dirty pages back to the OS when jemalloc is active.
// Returns true if jemalloc's `mallctl("arena.4096.purge", ...)` succeeded, false if no-op.
pub fn purge_allocator_pages() bool {
	$if linux && !freestanding && !syscalls {
		mut h := unsafe { je_purge_handle }
		if stdatomic.load_i64(&h.init_state) != 2 {
			h.mu.lock()
			if stdatomic.load_i64(&h.init_state) != 2 {
				dlh := unsafe { C.dlopen(nil, C.RTLD_LAZY) }
				if !isnil(dlh) {
					h.fn_ptr = unsafe { C.dlsym(dlh, c'mallctl') }
				}
				stdatomic.store_i64(&h.init_state, 2)
			}
			h.mu.unlock()
		}
		fptr := h.fn_ptr
		if isnil(fptr) {
			return false
		}
		mc := unsafe { MallctlFn(fptr) }
		unsafe {
			_ = mc(c'thread.tcache.flush', nil, nil, nil, 0)
			return mc(c'arena.4096.purge', nil, nil, nil, 0) == 0
		}
	}
	return false
}
