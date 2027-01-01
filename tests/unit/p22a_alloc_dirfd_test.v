module main

import os
import src.fs
import src.mem
import src.module as tsmod
import src.program

struct FreeingMockStatVfs {
mut:
	stat_calls int
}

fn (f &FreeingMockStatVfs) read_file(path string) ?string {
	_ = path
	return none
}

fn (mut f FreeingMockStatVfs) write_file(path string, contents string) ! {
	_ = path
	_ = contents
}

fn (mut f FreeingMockStatVfs) remove(path string) ! {
	_ = path
}

fn (f &FreeingMockStatVfs) file_exists(path string) bool {
	return path.ends_with('.ts')
}

fn (f &FreeingMockStatVfs) directory_exists(path string) bool {
	_ = path
	return false
}

fn (mut f FreeingMockStatVfs) get_accessible_entries(dir string) fs.AccessibleEntries {
	_ = dir
	return fs.AccessibleEntries{}
}

fn (f &FreeingMockStatVfs) realpath(path string) string {
	return path
}

fn (f &FreeingMockStatVfs) stat(path string) fs.FileStat {
	unsafe {
		mut mf := &FreeingMockStatVfs(f)
		mf.stat_calls++
	}
	return fs.FileStat{
		exists:    path.ends_with('.ts')
		is_file:   path.ends_with('.ts')
		is_dir:    false
		size:      42
		mtime_sec: 123456
	}
}

fn (f &FreeingMockStatVfs) use_case_sensitive_file_names() bool {
	return true
}

fn count_open_fds() int {
	$if linux {
		entries := os.ls('/proc/self/fd') or { return -1 }
		return entries.len
	}
	return 0
}

fn test_p22a_direct_syscalls_symlinks_and_zero_fd_leak() {
	$if linux {
		tmp := os.join_path(os.temp_dir(), 'kestrel_p22a_direct_${os.getpid()}')
		os.rmdir_all(tmp) or {}
		os.mkdir_all(tmp) or { panic(err) }
		defer {
			os.rmdir_all(tmp) or {}
		}

		for i in 0 .. 8 {
			d := os.join_path(tmp, 'd${i}')
			os.mkdir_all(d) or { panic(err) }
			body := if i == 0 {
				'import { v1 } from "./d1/f";\nexport const sum = v1;\n'
			} else {
				'export const v${i} = ${i};\n'
			}
			fname := if i == 0 { 'entry.ts' } else { 'f.ts' }
			os.write_file(os.join_path(d, fname), body) or { panic(err) }
		}
		// Ensure symlinked parent and symlinked leaf resolve cleanly with zero leaked fds.
		d0 := os.join_path(tmp, 'd0')
		os.symlink(os.join_path(tmp, 'd1'), os.join_path(d0, 'd1')) or { panic(err) }
		os.write_file(os.join_path(tmp, 'target.ts'), 'export const t: number = 7;\n') or {
			panic(err)
		}
		os.symlink(os.join_path(tmp, 'target.ts'), os.join_path(d0, 'sym_leaf.ts')) or {
			panic(err)
		}

		// Symlink loop must not leak descriptors or hang.
		loop_a := os.join_path(tmp, 'loop_a')
		loop_b := os.join_path(tmp, 'loop_b')
		os.symlink(loop_b, loop_a) or { panic(err) }
		os.symlink(loop_a, loop_b) or { panic(err) }

		base_fds := count_open_fds()
		assert base_fds > 0

		mut prog := program.create_program(program.ProgramOptions{
			root_names: [os.join_path(d0, 'entry.ts'), os.join_path(d0, 'sym_leaf.ts')]
			options:    tsmod.CompilerOptions{
				target:  .es2022
				module:  .commonjs
				no_lib:  .ts_true
				no_emit: .ts_true
			}
		})
		diags := prog.check_and_emit(false)
		assert diags.len == 0
		prog.free()

		// Direct read_fd_single_or_eintr / read_fd_into_buf_eintr path via open fd.
		f := os.open(os.join_path(tmp, 'target.ts')) or { panic(err) }
		buf := unsafe { &u8(mem.alloc_noscan_raw(128)) }
		n, hit_eof, err_no := program.read_fd_single_or_eintr(f.fd, buf, 128, true)
		assert err_no == 0
		assert hit_eof
		assert n == 'export const t: number = 7;\n'.len
		unsafe {
			mem.free_noscan(buf)
		}
		mut f_mut := f
		f_mut.close()

		// Verify ShardedDirCache raw OS read/dir/ELOOP paths close every fd cleanly.
		mut sc := program.new_sharded_dir_cache(fs.new_os_fs())
		sc.enable()
		txt := sc.read_file(os.join_path(d0, 'sym_leaf.ts')) or { panic('missing sym_leaf.ts') }
		assert txt == 'export const t: number = 7;\n'
		assert !sc.file_exists(os.join_path(loop_a, 'x.ts'))
		ent := sc.get_accessible_entries(d0)
		assert ent.files.len >= 2
		sc.free()

		assert count_open_fds() == base_fds
	}
}

fn test_p22a_vfs_cache_non_os_stat_clones_key() {
	mut mock := &FreeingMockStatVfs{}
	mut sc := program.new_sharded_dir_cache(fs.VFS(mock))
	sc.enable()
	defer {
		sc.free()
	}

	mut key_copy := '/virtual/proj/src/cloned_key_target.ts'.clone()
	st1 := sc.stat(key_copy)
	assert st1.exists
	assert st1.size == 42
	assert mock.stat_calls == 1

	unsafe {
		for i in 0 .. key_copy.len {
			key_copy.str[i] = `z`
		}
		key_copy.free()
	}

	probe := '/virtual/proj/src/cloned_key_target.ts'.clone()
	st2 := sc.stat(probe)
	assert st2.exists
	assert st2.size == 42
	assert mock.stat_calls == 1
	unsafe {
		probe.free()
	}
}
