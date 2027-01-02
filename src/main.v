module main

import cli
import os

$if !gcboehm ? {
	#include "@VMODROOT/src/cli/je_conf.h"
	$if !tinyc ? {
		#flag linux -Wl,--export-dynamic-symbol=malloc_conf -Wl,--export-dynamic-symbol=je_malloc_conf
	}
}

$if !gcboehm ?&& !pgo_train ?&& linux && !freestanding && !syscalls && (amd64 || arm64) {
	#include <fcntl.h>
	#include <sched.h>
	#include <signal.h>
	#include <sys/mman.h>
	#include <sys/syscall.h>
	#include <unistd.h>
	#include "@VMODROOT/src/cli/san_detect.h"
	#include "@VMODROOT/src/mem/atomics.h"
	fn C.kestrel_is_sanitizer_build() int
	fn C.syscall(number i64, args ...voidptr) i64
	fn C.clone(f fn (voidptr) i32, stack voidptr, flags i32, arg voidptr, ...) i32
	fn C.pipe2(fds &i32, flags i32) i32
	fn C.mmap(addr voidptr, len uint, prot int, flags int, fd int, offset i64) voidptr
	fn C.getenv(name &char) &char
	fn C.strstr(haystack &char, needle &char) &char
	fn C.open(&char, i32, ...int) i32
	fn C.read(int, voidptr, u32) int
	fn C.close(int) int
}

$if gcboehm ? {
	fn C.GC_set_free_space_divisor(u32)
}

fn C.fflush(stream voidptr) int
fn C._exit(status int)

const async_unmap_min_rss_kb = i64(16 * 1024)
const async_unmap_stack_size = 65536

$if !gcboehm ?&& !pgo_train ?&& linux && !freestanding && !syscalls && (amd64 || arm64) {
	// Child entry for CLONE_VM async unmap (no CLONE_FILES/CLONE_THREAD/CLONE_SIGHAND).
	// Closes every fd except the read end of the exit pipe so callers observe EOF
	// immediately, then blocks until the parent exits and closes the write end.
	fn async_unmap_child(pipe voidptr) i32 {
		p := u32(uint(pipe))
		mut b := u8(0)
		unsafe {
			below := p == 0
				|| C.syscall(C.SYS_close_range, voidptr(i64(0)), voidptr(i64(p - 1)), voidptr(i64(0))) == 0
			above := p == u32(0xffffffff)
				|| C.syscall(C.SYS_close_range, voidptr(i64(p + 1)), voidptr(i64(0xffffffff)), voidptr(i64(0))) == 0
			if below && above {
				C.syscall(C.SYS_read, voidptr(i64(p)), &b, voidptr(i64(1)))
			}
		}
		return 0
	}

	fn async_unmap_read_fd(path &char, buf &u8, cap int) int {
		fd := unsafe { C.open(path, C.O_RDONLY | C.O_CLOEXEC) }
		if fd < 0 {
			return -1
		}
		mut total := 0
		for total < cap {
			n := unsafe { C.read(int(fd), buf + total, u32(cap - total)) }
			if n <= 0 {
				break
			}
			total += n
		}
		unsafe { C.close(int(fd)) }
		return total
	}

	fn async_unmap_bytes_eq(buf &u8, len int, lit string) bool {
		if len != lit.len {
			return false
		}
		for i in 0 .. len {
			if unsafe { buf[i] != lit.str[i] } {
				return false
			}
		}
		return true
	}

	fn async_unmap_bytes_starts_with(buf &u8, len int, prefix string) bool {
		if len < prefix.len {
			return false
		}
		for i in 0 .. prefix.len {
			if unsafe { buf[i] != prefix.str[i] } {
				return false
			}
		}
		return true
	}

	fn async_unmap_parse_i64(buf &u8, start int, end int) (i64, bool) {
		mut i := start
		for i < end && unsafe { buf[i] == ` ` || buf[i] == `\t` } {
			i++
		}
		if i >= end || unsafe { buf[i] < `0` || buf[i] > `9` } {
			return -1, false
		}
		mut val := i64(0)
		for i < end {
			ch := unsafe { buf[i] }
			if ch < `0` || ch > `9` {
				break
			}
			if val > (i64(0x7fffffffffffffff) - i64(ch - `0`)) / 10 {
				return -1, false
			}
			val = val * 10 + i64(ch - `0`)
			i++
		}
		return val, true
	}

	// Returns true when not under a ptrace tracer and VmRSS >= 16 MiB.
	fn async_unmap_proc_eligible() bool {
		mut buf := [4096]u8{}
		n := unsafe { async_unmap_read_fd(c'/proc/self/status', &buf[0], 4095) }
		if n <= 0 {
			return false
		}
		mut saw_tracer := false
		mut tracer_pid := i64(-1)
		mut saw_rss := false
		mut vm_rss_kb := i64(0)
		mut line_start := 0
		for i := 0; i <= n; i++ {
			if i < n && buf[i] != `\n` {
				continue
			}
			line_len := i - line_start
			if line_len > 0 {
				lp := unsafe { &buf[line_start] }
				if async_unmap_bytes_starts_with(lp, line_len, 'TracerPid:') {
					v, ok := async_unmap_parse_i64(lp, 10, line_len)
					if !ok {
						return false
					}
					tracer_pid = v
					saw_tracer = true
				} else if async_unmap_bytes_starts_with(lp, line_len, 'VmRSS:') {
					v, ok := async_unmap_parse_i64(lp, 6, line_len)
					if !ok {
						return false
					}
					vm_rss_kb = v
					saw_rss = true
				}
				if saw_tracer && saw_rss {
					break
				}
			}
			line_start = i + 1
		}
		return saw_tracer && tracer_pid == 0 && saw_rss && vm_rss_kb >= async_unmap_min_rss_kb
	}

	// Matches ts-rattle's reaper allowlist so orphaned CLONE_VM children never linger as zombies.
	fn async_unmap_orphans_are_reaped() bool {
		mut buf := [64]u8{}
		mut n := unsafe { async_unmap_read_fd(c'/proc/1/comm', &buf[0], 63) }
		if n <= 0 {
			return false
		}
		for n > 0 && (buf[n - 1] == `\n` || buf[n - 1] == `\r` || buf[n - 1] == ` `
			|| buf[n - 1] == `\t`) {
			n--
		}
		if n == 0 {
			return false
		}
		p := unsafe { &buf[0] }
		return async_unmap_bytes_starts_with(p, n, 'init') || async_unmap_bytes_eq(p, n, 'systemd')
			|| async_unmap_bytes_eq(p, n, 'docker-init') || async_unmap_bytes_eq(p, n, 'tini')
			|| async_unmap_bytes_eq(p, n, 'dumb-init') || async_unmap_bytes_eq(p, n, 'catatonit')
			|| async_unmap_bytes_eq(p, n, 'pause') || async_unmap_bytes_eq(p, n, 'bash')
			|| async_unmap_bytes_eq(p, n, 'sh') || async_unmap_bytes_eq(p, n, 'busybox')
	}

	// Spawns a tiny CLONE_VM helper that holds the mm_struct until after C._exit(code)
	// returns to wait4(), moving exit_mmap() page-table teardown off the caller's wall time.
	fn try_unmap_after_exit() {
		$if !tinyc ? {
			if C.kestrel_is_sanitizer_build() != 0 || int(C.KESTREL_TSAN) != 0 {
				return
			}
		}
		no_async := unsafe { C.getenv(c'KESTREL_NO_ASYNC_UNMAP') }
		if no_async != unsafe { nil } && unsafe { u8(no_async[0]) == `1` && no_async[1] == 0 } {
			return
		}
		preload := unsafe { C.getenv(c'LD_PRELOAD') }
		if preload != unsafe { nil } {
			if unsafe {
				C.strstr(preload, c'vgpreload') != nil
					|| C.strstr(preload, c'libasan') != nil
					|| C.strstr(preload, c'libtsan') != nil
			} {
				return
			}
		}
		if !async_unmap_proc_eligible() || !async_unmap_orphans_are_reaped() {
			return
		}
		// SYS_close_range (Linux 5.9+): no fd matches UINT_MAX.
		if C.syscall(C.SYS_close_range, voidptr(i64(0xffffffff)), voidptr(i64(0xffffffff)),
			voidptr(i64(0))) != 0 {
			return
		}
		mut fds := [2]i32{}
		if unsafe { C.pipe2(&fds[0], C.O_CLOEXEC) } != 0 {
			return
		}
		stack := C.mmap(unsafe { nil }, uint(async_unmap_stack_size), C.PROT_READ | C.PROT_WRITE,
			C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0)
		if stack == unsafe { voidptr(i64(-1)) } {
			unsafe {
				C.close(int(fds[0]))
				C.close(int(fds[1]))
			}
			return
		}
		// Block all signals before clone so no handler runs on the tiny child stack.
		all_sigs := ~u64(0)
		C.syscall(C.SYS_rt_sigprocmask, voidptr(i64(C.SIG_BLOCK)), &all_sigs, unsafe { nil },
			voidptr(i64(8)))
		stack_top := unsafe { voidptr(&(&u8(stack))[async_unmap_stack_size]) }
		_ = C.clone(async_unmap_child, stack_top, C.CLONE_VM, voidptr(uint(fds[0])))
	}
}

fn main() {
	$if gcboehm ? {
		unsafe {
			C.setenv(c'GC_FREE_SPACE_DIVISOR', c'1', 0)
		}
		$if !gcboehm_opt ? {
			cur_div := os.getenv('GC_FREE_SPACE_DIVISOR')
			if cur_div == '' || cur_div == '1' {
				C.GC_set_free_space_divisor(1)
			}
		}
	}
	code := cli.run(os.args)
	$if !gcboehm ?&& !pgo_train ?&& linux && !freestanding {
		unsafe {
			C.fflush(nil)
		}
		$if !syscalls && (amd64 || arm64) {
			try_unmap_after_exit()
		}
		unsafe {
			C._exit(code)
		}
	}
	exit(code)
}
