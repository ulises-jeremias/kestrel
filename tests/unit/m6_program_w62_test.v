module main

import os
import strings
import src.fs
import src.module as tsmod
import src.program

fn test_w62_sharded_dir_cache_split_dir_views_and_absent_ancestors() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w62_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	deep := os.join_path(tmp, 'a', 'b', 'c', 'd', 'e', 'f')
	os.mkdir_all(deep) or { panic(err) }
	file_a := os.join_path(deep, 'alpha.ts')
	file_b := os.join_path(deep, 'beta.d.ts')
	sub_dir := os.join_path(deep, 'nested')
	os.mkdir_all(sub_dir) or { panic(err) }
	os.write_file(file_a, 'export const alpha = 42;\n') or { panic(err) }
	os.write_file(file_b, 'export declare const beta: string;\n') or { panic(err) }

	osfs := fs.new_os_fs_with_case(true)
	mut cache := program.new_sharded_dir_cache(osfs)
	defer {
		cache.free()
	}

	// Populate dir_views + dir_idx entries via get_accessible_entries
	entries := cache.get_accessible_entries(deep)
	assert 'alpha.ts' in entries.files
	assert 'beta.d.ts' in entries.files
	assert 'nested' in entries.directories

	// Split lookup_kind hits after dir_views interning
	assert cache.file_exists(file_a)
	assert cache.file_exists(file_b)
	assert !cache.directory_exists(file_a)
	assert cache.directory_exists(sub_dir)
	assert !cache.file_exists(sub_dir)
	assert !cache.file_exists(os.join_path(deep, 'missing_w62.ts'))
	assert !cache.directory_exists(os.join_path(deep, 'missing_dir_w62'))

	// Deep absent ancestor probe (`is_parent_known_absent` up to 6 hops)
	missing_root := os.join_path(tmp, 'no_such_dir_w62')
	assert !cache.directory_exists(missing_root)
	deep_missing := os.join_path(missing_root, 'l1', 'l2', 'l3', 'l4', 'l5', 'target.ts')
	assert !cache.file_exists(deep_missing)
	assert !cache.directory_exists(os.join_path(missing_root, 'l1', 'l2', 'l3', 'l4', 'l5',
		'sub'))

	// read_file must return owned strings (calling free on the caller copy must not corrupt cache)
	c1 := cache.read_file(file_a) or { panic('expected read_file hit for ${file_a}') }
	assert c1 == 'export const alpha = 42;\n'
	unsafe {
		c1.free()
	}
	c2 := cache.read_file(file_a) or { panic('expected second read_file hit for ${file_a}') }
	assert c2 == 'export const alpha = 42;\n'
	unsafe {
		c2.free()
	}
	assert cache.read_file(os.join_path(missing_root, 'l1', 'l2', 'pkg.json')) == none

	// read_file cold hit on a file not yet probed via lookup_kind caches vfs_kind_file
	cold_file := os.join_path(tmp, 'a', 'cold_read.ts')
	os.write_file(cold_file, 'export const cold = 1;\n') or { panic(err) }
	c_cold := cache.read_file(cold_file) or { panic('expected cold read_file hit') }
	assert c_cold == 'export const cold = 1;\n'
	unsafe {
		c_cold.free()
	}
	assert cache.file_exists(cold_file)
	assert !cache.directory_exists(cold_file)

	// Invalidation and clear drop arena + dir_views cleanly and allow fresh repopulation
	cache.invalidate(file_a)
	os.write_file(file_a, 'export const alpha = 99;\n') or { panic(err) }
	c3 := cache.read_file(file_a) or { panic('expected post-invalidate read_file hit') }
	assert c3 == 'export const alpha = 99;\n'
	unsafe {
		c3.free()
	}

	cache.clear()
	assert cache.file_exists(file_a)
	assert cache.directory_exists(sub_dir)
}

fn test_w62_klib_large_es5_early_fstat_mmap_load_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w62_klib_${os.getpid()}')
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

	mut sb := strings.new_builder(256 * 1024)
	sb.write_string('interface Object {}\ninterface Function {}\ninterface String {}\ninterface Number {}\ninterface Boolean {}\ninterface RegExp {}\ninterface IArguments {}\ninterface Array<T> { length: number; [n: number]: T; }\n')
	for i in 0 .. 6000 {
		sb.write_string('declare const w62_klib_${i}: number;\n')
	}
	es5_text := sb.str()
	os.write_file(os.join_path(lib_dir, 'lib.es5.d.ts'), es5_text) or { panic(err) }

	entry := os.join_path(src_dir, 'index.ts')
	os.write_file(entry, 'export const ok: number = w62_klib_5999;\nexport const bad: string = w62_klib_0;\n') or {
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

	// 1) Cold run populates *.v7.klib > 256 KiB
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
	res1 := prog1.check_and_emit(true)
	prog1.free()

	mut klib_size := u64(0)
	cache_files := os.ls(cache_dir) or { panic(err) }
	for f in cache_files {
		if f.starts_with('lib.es5.d.ts') && f.ends_with('.klib') {
			klib_size = os.file_size(os.join_path(cache_dir, f))
		}
	}
	assert klib_size > 262144

	// 2) Warm run loads >256 KiB lib.es5 snapshot via early fstat + mmap path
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
	res2 := prog2.check_and_emit(true)
	prog2.free()

	assert res1.len == 1
	assert res2.len == 1
	assert res1[0].code == 2322
	assert res2[0].code == 2322
	assert res1[0].start == res2[0].start
}

fn test_w62_drain_bfs_queue_smaller_batch_determinism() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w62_bfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	src_dir := os.join_path(tmp, 'src')
	os.mkdir_all(src_dir) or { panic(err) }

	mut entry_sb := strings.new_builder(4096)
	for i in 0 .. 96 {
		mod_path := os.join_path(src_dir, 'm_${i:03d}.ts')
		next := i + 1
		if next < 96 {
			os.write_file(mod_path, 'import { v${next:03d} } from "./m_${next:03d}";\nexport const v${i:03d}: number = v${next:03d} + 1;\n') or {
				panic(err)
			}
		} else {
			os.write_file(mod_path, 'export const v${i:03d}: number = 1;\n') or { panic(err) }
		}
		if i % 8 == 0 {
			entry_sb.write_string('import { v${i:03d} } from "./m_${i:03d}";\n')
		}
	}
	entry_sb.write_string('export const bad: string = v000;\n')
	entry := os.join_path(src_dir, 'entry.ts')
	os.write_file(entry, entry_sb.str()) or { panic(err) }

	osfs := fs.new_os_fs_with_case(true)
	base_opts := tsmod.CompilerOptions{
		target:            .es2022
		module_resolution: .bundler
		strict:            .ts_true
		no_emit:           .ts_true
		pretty:            .ts_false
		no_lib:            .ts_true
	}
	mut st_opts := base_opts
	st_opts.single_threaded = .ts_true

	mut p_st := program.create_program(program.ProgramOptions{
		root_names:  [entry]
		options:     st_opts
		fsys:        osfs
		current_dir: tmp
	})
	st_len := p_st.files.len
	r_st := p_st.check_and_emit(true)
	p_st.free()

	mut p_mt := program.create_program(program.ProgramOptions{
		root_names:  [entry]
		options:     base_opts
		fsys:        osfs
		current_dir: tmp
	})
	mt_len := p_mt.files.len
	r_mt := p_mt.check_and_emit(true)
	p_mt.free()

	assert st_len == 97
	assert mt_len == st_len
	assert r_st.len == 1
	assert r_mt.len == 1
	assert r_st[0].code == 2322
	assert r_mt[0].code == 2322
}
