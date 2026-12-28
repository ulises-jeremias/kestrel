module main

import os
import strings
import src.fs
import src.module as tsmod
import src.program

fn test_w63_sharded_dir_cache_absent_entries_and_realpath_missing() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w63_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	sub := os.join_path(tmp, 'pkg', 'src')
	os.mkdir_all(sub) or { panic(err) }
	target := os.join_path(sub, 'index.ts')
	os.write_file(target, 'export const w63 = 1;\n') or { panic(err) }

	osfs := fs.new_os_fs_with_case(true)
	mut cache := program.new_sharded_dir_cache(osfs)
	defer {
		cache.free()
	}

	// 1) get_accessible_entries on missing dir records vfs_kind_missing in parent shard
	missing_dir := os.join_path(tmp, 'missing_w63')
	ent_miss := cache.get_accessible_entries(missing_dir)
	assert ent_miss.files.len == 0
	assert ent_miss.directories.len == 0
	assert !cache.directory_exists(missing_dir)
	assert !cache.file_exists(missing_dir)

	// 2) Child under known-absent ancestor hits is_parent_known_absent inside get_accessible_entries
	deep_miss := os.join_path(missing_dir, 'a', 'b', 'c')
	ent_deep := cache.get_accessible_entries(deep_miss)
	assert ent_deep.files.len == 0
	assert ent_deep.directories.len == 0

	// 3) realpath on missing path caches vfs_kind_missing without breaking fallback result
	missing_file := os.join_path(sub, 'does_not_exist.ts')
	rp_miss := cache.realpath(missing_file)
	assert rp_miss == missing_file
	assert !cache.file_exists(missing_file)
	assert !cache.directory_exists(missing_file)

	// 4) Real file & symlink resolution still works identically
	rp_hit := cache.realpath(target)
	assert rp_hit == os.real_path(target)
	txt := cache.read_file(target) or { panic('expected read_file hit') }
	assert txt == 'export const w63 = 1;\n'
	unsafe {
		txt.free()
	}
	assert cache.file_exists(target)
}

fn test_w63_klib_es5_scratch_read_and_dom_mmap_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w63_klib_${os.getpid()}')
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

	// lib.es5.d.ts (~300-650 KiB .v7.klib -> hits scratch_read <= 768 KiB path without mmap/munmap)
	mut es5_sb := strings.new_builder(256 * 1024)
	es5_sb.write_string('interface Object {}\ninterface Function {}\ninterface String {}\ninterface Number {}\ninterface Boolean {}\ninterface RegExp {}\ninterface IArguments {}\ninterface Array<T> { length: number; [n: number]: T; }\n')
	for i in 0 .. 1600 {
		es5_sb.write_string('declare const w63_es5_${i}: number;\n')
	}
	os.write_file(os.join_path(lib_dir, 'lib.es5.d.ts'), es5_sb.str()) or { panic(err) }

	// lib.dom.d.ts (> 1 MiB .v7.klib -> hits early fstat + mmap path)
	mut dom_sb := strings.new_builder(256 * 1024)
	for i in 0 .. 4500 {
		dom_sb.write_string('declare const w63_dom_${i}: string;\n')
	}
	os.write_file(os.join_path(lib_dir, 'lib.dom.d.ts'), dom_sb.str()) or { panic(err) }

	entry := os.join_path(src_dir, 'index.ts')
	os.write_file(entry, 'export const a: number = w63_es5_1599;\nexport const b: string = w63_dom_4499;\nexport const bad: string = w63_es5_0;\n') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		lib:                    ['es5', 'dom']
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}

	// Cold build populates both .v7.klib snapshots on disk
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

	mut es5_sz := u64(0)
	mut dom_sz := u64(0)
	for f in os.ls(cache_dir) or { panic(err) } {
		p := os.join_path(cache_dir, f)
		if f.starts_with('lib.es5.d.ts') && f.ends_with('.klib') {
			es5_sz = os.file_size(p)
		} else if f.starts_with('lib.dom.d.ts') && f.ends_with('.klib') {
			dom_sz = os.file_size(p)
		}
	}
	assert es5_sz > 262144
	assert es5_sz <= 786432
	assert dom_sz > 1048576

	// Warm run loads es5 via klib_scratch (0 mmap/munmap) and dom via early fstat + mmap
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

	assert d1.len == 1
	assert d2.len == 1
	assert d1[0].code == 2322
	assert d2[0].code == 2322
	assert d1[0].start == d2[0].start
}
