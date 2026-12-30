module main

import os
import src.fs
import src.module as tsmod
import src.program
import sync.stdatomic
import time

fn C.pipe2(fds &i32, flags i32) i32
fn C.open(path &char, flags i32, mode i32) i32
fn C.close(fd i32) i32
fn C.syscall(num i64, ...) i64

fn p4_noop_sigalrm(_ int) {}

struct P4PipeWriterCtx {
	wfd    i32
	chunk1 string
	chunk2 string
mut:
	done i64
}

fn p4_pipe_writer(mut ctx P4PipeWriterCtx) {
	for chunk in [ctx.chunk1, ctx.chunk2] {
		mut off := 0
		for off < chunk.len {
			nw := unsafe {
				C.syscall(C.SYS_write, i64(ctx.wfd), voidptr(chunk.str + off),
					i64(chunk.len - off))
			}
			if nw <= 0 {
				break
			}
			off += int(nw)
		}
		time.sleep(10 * time.millisecond)
	}
	unsafe {
		C.close(ctx.wfd)
	}
	stdatomic.store_i64(&ctx.done, 1)
}

fn test_local_io_classification_and_symlink_safety() {
	$if !linux || freestanding || syscalls {
		return
	}
	tmp := os.join_path(os.temp_dir(), 'kestrel_p4_local_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	reg_path := os.join_path(tmp, 'a.ts')
	os.write_file(reg_path, 'export const a = 1;\n') or { panic(err) }

	// Pseudo/system/boot paths must never opt into single-read/single-getdents
	assert !program.can_use_single_local_io('/proc/self/mounts')
	assert !program.can_use_single_local_io('/sys/devices/system/cpu')
	assert !program.can_use_single_local_io('/dev/null')
	assert !program.can_use_single_local_io('/run/user/1000/foo.ts')
	assert !program.can_use_single_local_io('/boot/vmlinuz')
	assert !program.can_use_single_local_io('relative/path.ts')
	// Lookalike prefixes must not be falsely excluded when host mounts are local
	if program.can_use_single_local_io(reg_path) {
		assert program.can_use_single_local_io('/runner/app/index.ts')
		assert program.can_use_single_local_io('/development/src/a.ts')
	}

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		cache.free()
	}
	assert cache.file_exists(reg_path)

	// Replacing a cached regular file with a symlink must still read cleanly via O_NOFOLLOW -> ELOOP fallback
	target_path := os.join_path(tmp, 'target.ts')
	os.write_file(target_path, 'export const replaced = 42;\n') or { panic(err) }
	os.rm(reg_path) or { panic(err) }
	os.symlink(target_path, reg_path) or { panic(err) }
	got := cache.read_file(reg_path) or { panic('expected ELOOP fallback read to succeed') }
	assert got == 'export const replaced = 42;\n'

	// Program path also handles the ELOOP fallback seamlessly
	entry := os.join_path(tmp, 'entry.ts')
	os.write_file(entry, 'export * from "./a";\n') or { panic(err) }
	opts := tsmod.CompilerOptions{
		no_emit: tsmod.Tristate.ts_true
		no_lib:  tsmod.Tristate.ts_true
	}
	mut prog := program.create_program(program.ProgramOptions{
		root_names: [entry]
		options:    opts
		fsys:       fs.VFS(fs.new_os_fs_with_case(true))
	})
	defer {
		prog.free()
	}
	assert prog.program_diagnostics.len == 0
	assert prog.files.len == 2
}

fn test_read_fd_single_or_eintr_boundaries_and_pipe_fallback() {
	$if !linux || freestanding || syscalls {
		return
	}
	tmp := os.join_path(os.temp_dir(), 'kestrel_p4_read_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	// Empty, small, exact-cap (buffer full), and >cap reads on a regular file
	cases := [0, 37, 1024, 2048]
	for sz in cases {
		p := os.join_path(tmp, 'f_${sz}.ts')
		data := 'k'.repeat(sz)
		os.write_file(p, data) or { panic(err) }
		fd := unsafe { C.open(&char(p.str), C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW, 0) }
		assert fd >= 0
		mut buf := []u8{len: 1024}
		n, hit_eof, err_no := unsafe {
			program.read_fd_single_or_eintr(int(fd), &buf[0], buf.len, true)
		}
		unsafe {
			C.close(fd)
		}
		assert err_no == 0
		if sz < 1024 {
			assert hit_eof
			assert n == sz
		} else {
			assert !hit_eof
			assert n == 1024
		}
	}

	// single_read_local=false must keep looping over multi-chunk pipe short reads to EOF
	mut fds := [2]i32{}
	assert unsafe { C.pipe2(&fds[0], 0) } == 0
	c1 := 'first-' + 'a'.repeat(64)
	c2 := '-second-' + 'b'.repeat(96)
	expected := c1 + c2
	mut ctx := &P4PipeWriterCtx{
		wfd:    fds[1]
		chunk1: c1
		chunk2: c2
	}
	th := spawn p4_pipe_writer(mut ctx)
	mut pbuf := []u8{len: 1024}
	pn, peof, perr := unsafe {
		program.read_fd_single_or_eintr(int(fds[0]), &pbuf[0], pbuf.len, false)
	}
	unsafe {
		C.close(fds[0])
	}
	th.wait()
	assert perr == 0
	assert peof
	assert pn == expected.len
	assert pbuf[..pn].bytestr() == expected

	// Ensure EINTR handler registration compiles and doesn't break regular-file single read
	mut act := C.sigaction{}
	mut old_act := C.sigaction{}
	act.sa_handler = p4_noop_sigalrm
	act.sa_flags = 0
	assert unsafe { C.sigaction(C.SIGALRM, &act, &old_act) } == 0
	defer {
		unsafe {
			C.sigaction(C.SIGALRM, &old_act, nil)
		}
	}
	rp := os.join_path(tmp, 'f_37.ts')
	rfd := unsafe { C.open(&char(rp.str), C.O_RDONLY | C.O_CLOEXEC | C.O_NOFOLLOW, 0) }
	assert rfd >= 0
	rn, reof, rerr := unsafe {
		program.read_fd_single_or_eintr(int(rfd), &pbuf[0], pbuf.len, true)
	}
	unsafe {
		C.close(rfd)
	}
	assert rerr == 0 && reof && rn == 37
}
