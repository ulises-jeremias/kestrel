module main

import os
import runtime
import src.fs
import src.module as tsmod
import src.program

fn test_w65_physical_cpu_count_and_sibling_parsing() {
	phys := runtime.nr_cpus()
	assert phys >= 1
	// Ensure OsFS & ShardedDirCache handle non-NUL slices safely on real directories
	tmp := os.join_path(os.temp_dir(), 'kestrel_w65_cpu_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	f1 := os.join_path(tmp, 'alpha.ts')
	os.write_file(f1, 'export const a = 1;\n') or { panic(err) }

	padded := f1 + '_EXTRA_SUFFIX'
	sliced := unsafe { padded[..f1.len] }
	dir_padded := tmp + '/subdir_extra'
	dir_sliced := unsafe { dir_padded[..tmp.len] }

	mut os_fs := fs.new_os_fs()
	assert os_fs.file_exists(sliced)
	assert !os_fs.directory_exists(sliced)
	assert os_fs.directory_exists(dir_sliced)
	assert !os_fs.file_exists(dir_sliced)
	st := os_fs.stat(sliced)
	assert st.exists && st.is_file && !st.is_dir && !st.is_symlink
	entries := os_fs.get_accessible_entries(dir_sliced)
	assert entries.files == ['alpha.ts']
}

fn test_w65_sharded_stat_dirs_scanned_and_symlinks() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w65_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(os.join_path(tmp, 'target_dir')) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	real_f := os.join_path(tmp, 'target_dir', 'index.ts')
	os.write_file(real_f, 'export const x = 42;\n') or { panic(err) }
	sym_f := os.join_path(tmp, 'sym_file.ts')
	sym_d := os.join_path(tmp, 'sym_dir')
	broken_sym := os.join_path(tmp, 'broken.ts')
	os.symlink(real_f, sym_f) or { panic(err) }
	os.symlink(os.join_path(tmp, 'target_dir'), sym_d) or { panic(err) }
	os.symlink(os.join_path(tmp, 'does_not_exist.ts'), broken_sym) or { panic(err) }

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs())
	// Trigger directory scan of tmp so dirs_scanned is populated before stat()
	assert !cache.file_exists(os.join_path(tmp, 'missing_probe.ts'))
	st_missing := cache.stat(os.join_path(tmp, 'never_created.ts'))
	assert !st_missing.exists

	// Pre-known symlink via directory scan -> stat skips lstat and checks target cleanly
	st_sf := cache.stat(sym_f)
	assert st_sf.exists && st_sf.is_symlink && st_sf.is_file && !st_sf.is_dir
	assert st_sf.size == u64('export const x = 42;\n'.len)
	assert cache.realpath(sym_f) == fs.normalize_path(real_f)

	st_sd := cache.stat(sym_d)
	assert st_sd.exists && st_sd.is_symlink && st_sd.is_dir && !st_sd.is_file
	assert cache.realpath(sym_d) == fs.normalize_path(os.join_path(tmp, 'target_dir'))

	// Broken symlink keeps exists=true & is_symlink=true across repeated stat calls
	st_broken1 := cache.stat(broken_sym)
	assert st_broken1.exists && st_broken1.is_symlink && !st_broken1.is_file && !st_broken1.is_dir
	st_broken2 := cache.stat(broken_sym)
	assert st_broken2.exists && st_broken2.is_symlink

	// Non-NUL-terminated slice on symlink realpath + OsFS accessible entries with symlinks
	sym_padded := sym_f + '_TAIL'
	sym_sliced := unsafe { sym_padded[..sym_f.len] }
	assert cache.realpath(sym_sliced) == fs.normalize_path(real_f)

	mut os_fs := fs.new_os_fs()
	os_entries := os_fs.get_accessible_entries(tmp)
	assert 'sym_file.ts' in os_entries.files
	assert 'sym_dir' in os_entries.directories
	assert 'sym_file.ts' in os_entries.symlinks
	assert 'sym_dir' in os_entries.symlinks
	assert 'broken.ts' in os_entries.symlinks
}

fn test_w65_large_lib_es5_klib_snapshot_and_create_program() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w65_klib_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	lib_dir := os.join_path(tmp, 'libs')
	cache_dir := os.join_path(tmp, 'kcache')
	os.mkdir_all(lib_dir) or { panic(err) }
	os.mkdir_all(cache_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	// Build a > 256 KiB lib.es5.d.ts to exercise the mmap >256 KiB path & BoundFile calloc
	mut lib_src := 'interface Object {}\ninterface Function {}\ninterface CallableFunction extends Function {}\ninterface NewableFunction extends Function {}\ninterface String {}\ninterface Boolean {}\ninterface Number {}\ninterface IArguments {}\ninterface RegExp {}\ninterface Array<T> { length: number; }\n'
	for i in 0 .. 4500 {
		lib_src += 'declare function __kestrel_es5_fn_${i}(a: number, b: string): { idx: number; ok: boolean };\n'
	}
	es5_path := os.join_path(lib_dir, 'lib.es5.d.ts')
	os.write_file(es5_path, lib_src) or { panic(err) }
	main_path := os.join_path(tmp, 'main.ts')
	os.write_file(main_path, 'export const v = __kestrel_es5_fn_4499(1, "ok");\nexport const bad: number = v.ok;\n') or {
		panic(err)
	}

	opts := tsmod.CompilerOptions{
		target:                 .es2022
		lib:                    ['es5']
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}

	mut store := program.new_lib_snapshot_store(cache_dir)
	store.keep_in_memory = false

	// Cold run populates lib.es5*.v6.klib
	mut p1 := program.create_program(program.ProgramOptions{
		root_names:  [main_path]
		options:     opts
		current_dir: tmp
		lib_dir:     lib_dir
		lib_cache:   store
	})
	diags1 := p1.check_and_emit(false)
	p1.free()

	// Warm run hits mmap/klib fast instantiate
	mut store2 := program.new_lib_snapshot_store(cache_dir)
	store2.keep_in_memory = false
	mut p2 := program.create_program(program.ProgramOptions{
		root_names:  [main_path]
		options:     opts
		current_dir: tmp
		lib_dir:     lib_dir
		lib_cache:   store2
	})
	diags2 := p2.check_and_emit(false)
	p2.free()

	assert diags1.len == 1
	assert diags2.len == 1
	assert diags1[0].code == 2322
	assert diags2[0].code == 2322
	assert diags1[0].start == diags2[0].start
}
