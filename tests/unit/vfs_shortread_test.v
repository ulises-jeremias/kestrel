module main

import os
import src.fs
import src.module as tsmod
import src.program
import sync.stdatomic
import time

fn C.pipe2(fds &i32, flags i32) i32
fn C.close(fd i32) i32
fn C.syscall(num i64, ...) i64

fn noop_sigalrm(_ int) {}

struct PipeWriterCtx {
	wfd        i32
	pid        i64
	reader_tid i64
	with_eintr bool
	chunk1     string
	chunk2     string
	chunk3     string
mut:
	done i64
}

fn pipe_writer_proc(mut ctx PipeWriterCtx) {
	if ctx.with_eintr {
		// Interrupt the reader while it is blocked in SYS_read (SA_RESTART disabled).
		time.sleep(25 * time.millisecond)
		$if linux && !freestanding && !syscalls {
			unsafe {
				C.syscall(C.SYS_tgkill, ctx.pid, ctx.reader_tid, i64(C.SIGALRM))
			}
		}
		time.sleep(15 * time.millisecond)
	}
	for chunk in [ctx.chunk1, ctx.chunk2, ctx.chunk3] {
		if chunk.len > 0 {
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
	}
	unsafe {
		C.close(ctx.wfd)
	}
	stdatomic.store_i64(&ctx.done, 1)
}

fn test_vfs_sharded_dir_cache_multihundred_and_overflow_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_vfs_sr_dir_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	med_dir := os.join_path(tmp, 'med_400')
	big_dir := os.join_path(tmp, 'big_2200')
	sub_dir := os.join_path(med_dir, 'nested_sub')
	os.mkdir_all(sub_dir) or { panic(err) }
	os.mkdir_all(big_dir) or { panic(err) }

	for i in 0 .. 400 {
		os.write_file(os.join_path(med_dir, 'm_${i:04d}.ts'), 'export const m${i} = ${i};\n') or {
			panic(err)
		}
	}
	for i in 0 .. 2200 {
		os.write_file(os.join_path(big_dir, 'overflow_entry_file_${i:04d}_pad.ts'),
			'export const b${i} = ${i};\n') or { panic(err) }
	}
	sym_target := os.join_path(med_dir, 'm_0000.ts')
	sym_ok := os.join_path(med_dir, 'link_ok.ts')
	sym_broken := os.join_path(med_dir, 'link_broken.ts')
	os.symlink(sym_target, sym_ok) or { panic(err) }
	os.symlink(os.join_path(tmp, 'no_such_target.ts'), sym_broken) or { panic(err) }

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		cache.free()
	}

	med_entries := cache.get_accessible_entries(med_dir)
	assert med_entries.files.len == 401
	assert med_entries.directories.len == 1
	assert med_entries.directories[0] == 'nested_sub'
	assert cache.file_exists(os.join_path(med_dir, 'm_0000.ts'))
	assert cache.file_exists(os.join_path(med_dir, 'm_0399.ts'))
	assert cache.file_exists(sym_ok)
	assert !cache.file_exists(sym_broken)
	assert cache.directory_exists(sub_dir)
	assert !cache.file_exists(os.join_path(med_dir, 'm_0400.ts'))

	big_entries := cache.get_accessible_entries(big_dir)
	assert big_entries.files.len == 2200
	assert big_entries.directories.len == 0
	assert cache.file_exists(os.join_path(big_dir, 'overflow_entry_file_0000_pad.ts'))
	assert cache.file_exists(os.join_path(big_dir, 'overflow_entry_file_1099_pad.ts'))
	assert cache.file_exists(os.join_path(big_dir, 'overflow_entry_file_2199_pad.ts'))
	assert !cache.file_exists(os.join_path(big_dir, 'overflow_entry_file_2200_pad.ts'))

	empty_dir := os.join_path(tmp, 'empty')
	os.mkdir_all(empty_dir) or { panic(err) }
	empty_ent := cache.get_accessible_entries(empty_dir)
	assert empty_ent.files.len == 0
	assert empty_ent.directories.len == 0
}

fn test_vfs_large_file_read_boundaries_and_program_roundtrip() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_vfs_sr_files_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	sizes := [0, 42, 65535, 65536, 65537, 131072, 262143, 262144, 262145, 280000]
	mut cache := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		cache.free()
	}

	for sz in sizes {
		p := os.join_path(tmp, 'sz_${sz}.ts')
		mut body := ''
		if sz > 0 {
			prefix := 'export const v${sz} = "'
			suffix := '";\n'
			if sz > prefix.len + suffix.len {
				body = prefix + 'x'.repeat(sz - prefix.len - suffix.len) + suffix
			} else {
				body = 'a'.repeat(sz)
			}
		}
		assert body.len == sz
		os.write_file(p, body) or { panic(err) }
		got_cache := cache.read_file(p) or { panic('cache.read_file failed for size ${sz}') }
		assert got_cache.len == sz
		assert got_cache == body
		got_direct := program.read_os_file_direct(p) or {
			panic('read_os_file_direct failed for size ${sz}')
		}
		assert got_direct.len == sz
		assert got_direct == body
	}

	// Verify UTF-8 BOM stripping across the >256 KiB slow-fd path
	bom_path := os.join_path(tmp, 'bom_big.ts')
	bom_payload := 'export const bomVal: string = "' + 'z'.repeat(270000) + '";\n'
	os.write_file(bom_path, '\xEF\xBB\xBF' + bom_payload) or { panic(err) }
	got_bom := cache.read_file(bom_path) or { panic('cache.read_file BOM failed') }
	assert got_bom == bom_payload

	// Full Program round-trip across small, 64 KiB, and >256 KiB files
	small_ts := os.join_path(tmp, 'entry.ts')
	mid_ts := os.join_path(tmp, 'sz_65536.ts')
	big_ts := os.join_path(tmp, 'bom_big.ts')
	os.write_file(small_ts, 'export * from "./sz_65536";\nexport * from "./bom_big";\n') or {
		panic(err)
	}
	mut opts := tsmod.CompilerOptions{
		no_emit: tsmod.Tristate.ts_true
		no_lib:  tsmod.Tristate.ts_true
	}
	mut prog := program.create_program(program.ProgramOptions{
		root_names: [small_ts]
		options:    opts
		fsys:       fs.VFS(fs.new_os_fs_with_case(true))
	})
	defer {
		prog.free()
	}
	assert prog.program_diagnostics.len == 0
	assert prog.files.len == 3
	mut found_big := false
	mut found_mid := false
	for sf in prog.files {
		if sf.file_name == big_ts {
			found_big = true
			assert sf.text == bom_payload
		}
		if sf.file_name == mid_ts {
			found_mid = true
			assert sf.text.len == 65536
		}
	}
	assert found_big
	assert found_mid
}

fn test_read_fd_into_buf_eintr_short_reads_and_signals() {
	$if !linux || freestanding || syscalls {
		return
	}
	// 1) Multi-chunk short reads over a pipe until EOF
	mut fds := [2]i32{}
	assert unsafe { C.pipe2(&fds[0], 0) } == 0
	c1 := 'chunk-one-' + 'a'.repeat(120)
	c2 := '-chunk-two-' + 'b'.repeat(240)
	c3 := '-chunk-three!'
	expected := c1 + c2 + c3
	mut ctx := &PipeWriterCtx{
		wfd:    fds[1]
		chunk1: c1
		chunk2: c2
		chunk3: c3
	}
	th := spawn pipe_writer_proc(mut ctx)
	mut buf := []u8{len: 4096}
	nread, hit_eof, err_no := unsafe {
		program.read_fd_into_buf_eintr(int(fds[0]), &buf[0], buf.len)
	}
	unsafe {
		C.close(fds[0])
	}
	th.wait()
	assert err_no == 0
	assert hit_eof
	assert nread == expected.len
	assert buf[..nread].bytestr() == expected

	// 2) Buffer-full boundary leaves trailing bytes unread without claiming EOF
	mut fds2 := [2]i32{}
	assert unsafe { C.pipe2(&fds2[0], 0) } == 0
	full_msg := '0123456789abcdef'
	assert unsafe {
		C.syscall(C.SYS_write, i64(fds2[1]), voidptr(full_msg.str), i64(full_msg.len))
	} == full_msg.len
	unsafe {
		C.close(fds2[1])
	}
	mut small_buf := []u8{len: 10}
	n1, eof1, err1 := unsafe {
		program.read_fd_into_buf_eintr(int(fds2[0]), &small_buf[0], small_buf.len)
	}
	assert err1 == 0
	assert !eof1
	assert n1 == 10
	assert small_buf[..n1].bytestr() == '0123456789'
	n2, eof2, err2 := unsafe {
		program.read_fd_into_buf_eintr(int(fds2[0]), &small_buf[0], small_buf.len)
	}
	unsafe {
		C.close(fds2[0])
	}
	assert err2 == 0
	assert eof2
	assert n2 == 6
	assert small_buf[..n2].bytestr() == 'abcdef'

	// 3) Real EINTR retry using SIGALRM with SA_RESTART cleared
	mut act := C.sigaction{}
	mut old_act := C.sigaction{}
	act.sa_handler = noop_sigalrm
	act.sa_flags = 0
	assert unsafe { C.sigaction(C.SIGALRM, &act, &old_act) } == 0
	defer {
		unsafe {
			C.sigaction(C.SIGALRM, &old_act, nil)
		}
	}
	mut fds3 := [2]i32{}
	assert unsafe { C.pipe2(&fds3[0], 0) } == 0
	mut ctx3 := &PipeWriterCtx{
		wfd:        fds3[1]
		pid:        i64(os.getpid())
		reader_tid: unsafe { C.syscall(C.SYS_gettid) }
		with_eintr: true
		chunk1:     'after-'
		chunk2:     'eintr-'
		chunk3:     'complete'
	}
	th3 := spawn pipe_writer_proc(mut ctx3)
	mut buf3 := []u8{len: 1024}
	n3, eof3, err3 := unsafe {
		program.read_fd_into_buf_eintr(int(fds3[0]), &buf3[0], buf3.len)
	}
	unsafe {
		C.close(fds3[0])
	}
	th3.wait()
	assert err3 == 0
	assert eof3
	assert buf3[..n3].bytestr() == 'after-eintr-complete'

	// 4) Non-EINTR error propagation (EBADF)
	n4, eof4, err4 := unsafe {
		program.read_fd_into_buf_eintr(-1, &buf3[0], buf3.len)
	}
	assert n4 == 0
	assert !eof4
	assert err4 == C.EBADF
}
