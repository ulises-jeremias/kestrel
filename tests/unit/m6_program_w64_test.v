module main

import os
import strings
import src.fs
import src.module as tsmod
import src.program

fn test_w64_single_getdents_overflow_stat_kind_and_nonnul_paths() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w64_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	big_dir := os.join_path(tmp, 'big_dir')
	os.mkdir_all(big_dir) or { panic(err) }

	// 2,600 entries exceed 64 KiB getdents64 buffer so single-getdents fast path must NOT skip overflow
	for i in 0 .. 2600 {
		os.write_file(os.join_path(big_dir, 'entry_file_${i:04d}_with_longer_name.ts'),
			'export const x${i} = ${i};\n') or { panic(err) }
	}
	real_dir := os.join_path(tmp, 'real_pkg')
	os.mkdir_all(real_dir) or { panic(err) }
	real_file := os.join_path(real_dir, 'index.d.ts')
	os.write_file(real_file, 'export declare const ok: number;\n') or { panic(err) }
	sym_dir := os.join_path(tmp, 'sym_pkg')
	os.symlink(real_dir, sym_dir) or { panic(err) }

	osfs := fs.new_os_fs_with_case(true)
	mut cache := program.new_sharded_dir_cache(osfs)
	defer {
		cache.free()
	}

	// 1) Overflow directory enumeration & split lookup parity
	ent := cache.get_accessible_entries(big_dir)
	assert ent.files.len == 2600
	assert cache.file_exists(os.join_path(big_dir, 'entry_file_0000_with_longer_name.ts'))
	assert cache.file_exists(os.join_path(big_dir, 'entry_file_2599_with_longer_name.ts'))
	assert !cache.file_exists(os.join_path(big_dir, 'entry_file_9999_with_longer_name.ts'))

	// 2) stat() caches kind_ + missing fast path; resolve_realpath_fast_linux upgrades symlink kind & caches stat_
	miss_p := os.join_path(tmp, 'missing_w64.ts')
	assert !cache.file_exists(miss_p)
	st_miss := cache.stat(miss_p)
	assert !st_miss.exists

	fresh_f := os.join_path(real_dir, 'stat_first.ts')
	os.write_file(fresh_f, 'export const sf = 1;\n') or { panic(err) }
	st_hit := cache.stat(fresh_f)
	assert st_hit.exists
	assert st_hit.is_file
	assert !st_hit.is_dir
	assert cache.file_exists(fresh_f)

	// Populate symlink entry in tmp via directory_exists on unrelated file in tmp
	_ = cache.file_exists(os.join_path(tmp, 'probe_tmp.ts'))
	assert cache.realpath(sym_dir) == real_dir
	assert cache.directory_exists(sym_dir)
	assert !cache.file_exists(sym_dir)
	st_sym := cache.stat(sym_dir)
	assert st_sym.exists
	assert st_sym.is_dir
	assert st_sym.is_symlink

	// 3) Non-NUL-terminated string slices through linux_newfstatat_nonnul / linux_readlinkat_nonnul
	slice_src := '${sym_dir}_SUFFIX'
	sym_slice := slice_src[..sym_dir.len]
	assert sym_slice.len == sym_dir.len
	assert cache.realpath(sym_slice) == real_dir
	st_slice := cache.stat(sym_slice)
	assert st_slice.exists
	assert st_slice.is_dir

	file_slice_src := '${fresh_f}_TAIL'
	file_slice := file_slice_src[..fresh_f.len]
	assert cache.file_exists(file_slice)
	assert !cache.directory_exists(file_slice)
}

fn test_w64_klib_scratch_path_and_list_only_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w64_klib_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	lib_dir := os.join_path(tmp, 'libs')
	cache_dir := os.join_path(tmp, 'cache')
	src_dir := os.join_path(tmp, 'src')
	os.mkdir_all(lib_dir) or { panic(err) }
	os.mkdir_all(cache_dir) or { panic(err) }
	os.mkdir_all(src_dir) or { panic(err) }

	mut es5_sb := strings.new_builder(64 * 1024)
	es5_sb.write_string('interface Object {}\ninterface Function {}\ninterface String {}\ninterface Number {}\ninterface Boolean {}\ninterface RegExp {}\ninterface IArguments {}\ninterface Array<T> { length: number; [n: number]: T; }\n')
	for i in 0 .. 1200 {
		es5_sb.write_string('declare const w64_es5_${i}: number;\n')
	}
	os.write_file(os.join_path(lib_dir, 'lib.es5.d.ts'), es5_sb.str()) or { panic(err) }
	entry := os.join_path(src_dir, 'index.ts')
	os.write_file(entry, 'export const a: number = w64_es5_1199;\nexport const bad: string = w64_es5_0;\n') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		lib:                    ['es5']
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}

	mut store1 := program.new_lib_snapshot_store(cache_dir)
	store1.keep_in_memory = false
	mut prog1 := program.create_program(program.ProgramOptions{
		root_names:  [entry]
		options:     opts
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
		lib_cache:   store1
	})
	d1 := prog1.check_and_emit(true)
	prog1.free()

	mut store2 := program.new_lib_snapshot_store(cache_dir)
	store2.keep_in_memory = false
	mut prog2 := program.create_program(program.ProgramOptions{
		root_names:  [entry]
		options:     opts
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
		lib_cache:   store2
	})
	d2 := prog2.check_and_emit(true)
	prog2.free()

	mut lo_opts := opts
	lo_opts.list_files_only = .ts_true
	mut store3 := program.new_lib_snapshot_store(cache_dir)
	store3.keep_in_memory = false
	mut prog3 := program.create_program(program.ProgramOptions{
		root_names:  [entry]
		options:     lo_opts
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
		lib_cache:   store3
	})
	n_files := prog3.files.len
	prog3.free()

	assert d1.len == 1
	assert d2.len == 1
	assert d1[0].code == 2322
	assert d2[0].code == 2322
	assert d1[0].start == d2[0].start
	assert n_files == 2
}
