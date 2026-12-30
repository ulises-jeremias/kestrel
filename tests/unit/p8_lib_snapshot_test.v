module main

import os
import src.ast
import src.binder
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn p8_make_temp_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel_p8_libio_${tag}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return dir
}

fn p8_build_and_save_lib(mut store program.LibSnapshotStore, lib_name string, lib_path string, lib_txt string, target int) {
	atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: lib_path
		path:      lib_path
	}, lib_txt, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	bf_val := binder.bind_source_file(sf, tsmod.CompilerOptions{})
	mut bf := &binder.BoundFile{}
	unsafe {
		*bf = bf_val
	}
	store.save_snapshot_with_stat(lib_name, lib_path, lib_txt, 'h_${lib_name}', target,
		sf, bf)
	bf.free()
	sf.free()
}

fn test_klib_symlink_eloop_fallback_and_truncated_klib() {
	$if !linux || freestanding || syscalls {
		return
	}
	tmp := p8_make_temp_dir('symlink')
	defer {
		os.rmdir_all(tmp) or {}
	}
	cache_dir := os.join_path(tmp, 'cache')
	real_cache := os.join_path(tmp, 'real_cache')
	os.mkdir_all(cache_dir) or { panic(err) }
	os.mkdir_all(real_cache) or { panic(err) }

	target := int(tsmod.ScriptTarget.es2022)
	// Small lib (< 4096 B .klib) and medium lib (> 4096 B .klib)
	small_name := 'lib.p8small.d.ts'
	small_path := os.join_path(tmp, small_name)
	small_txt := 'declare const P8_SMALL: number;\n'
	os.write_file(small_path, small_txt) or { panic(err) }

	big_name := 'lib.p8big.d.ts'
	big_path := os.join_path(tmp, big_name)
	mut big_sb := ''
	for i in 0 .. 220 {
		big_sb += 'declare function p8Fn${i}(x: number): string;\n'
	}
	os.write_file(big_path, big_sb) or { panic(err) }

	// Tiny sibling named lib.dom.p8tiny.d.ts (<= 32 KiB source, hits st_size guard)
	tiny_dom_name := 'lib.dom.p8tiny.d.ts'
	tiny_dom_path := os.join_path(tmp, tiny_dom_name)
	tiny_dom_txt := 'declare interface P8TinyDom { ok: boolean; }\n'
	os.write_file(tiny_dom_path, tiny_dom_txt) or { panic(err) }

	mut writer := &program.LibSnapshotStore{
		cache_dir:      real_cache
		enabled:        true
		keep_in_memory: false
	}
	p8_build_and_save_lib(mut writer, small_name, small_path, small_txt, target)
	p8_build_and_save_lib(mut writer, big_name, big_path, big_sb, target)
	p8_build_and_save_lib(mut writer, tiny_dom_name, tiny_dom_path, tiny_dom_txt, target)

	// Symlink every .klib from real_cache into cache_dir so O_NOFOLLOW triggers ELOOP fallback
	for name in [small_name, big_name, tiny_dom_name] {
		entries := os.ls(real_cache) or { panic(err) }
		mut found := ''
		for e in entries {
			if e.starts_with(name + '.') && e.ends_with('.klib') {
				found = e
				break
			}
		}
		assert found != ''
		os.symlink(os.join_path(real_cache, found), os.join_path(cache_dir, found)) or {
			panic(err)
		}
	}

	mut reader := &program.LibSnapshotStore{
		cache_dir:      cache_dir
		enabled:        true
		keep_in_memory: false
	}
	atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	// Small symlinked .klib hit with skip_text=true and skip_flows=true
	sf_s, bf_s, txt_s, _ := reader.try_instantiate_fast_ex(small_name, small_path, small_path,
		target, atoms, mem.FileId(1), false, true, true) or {
		panic('expected ELOOP fallback hit for small symlinked .klib')
	}
	assert txt_s == ''
	assert sf_s.line_starts.len > 0
	assert bf_s.lookup_symbol(bf_s.locals, 'P8_SMALL') != mem.nil_symbol_id
	mut sf_sm := unsafe { sf_s }
	mut bf_sm := unsafe { bf_s }
	bf_sm.free()
	sf_sm.free()

	// Larger (>4096 B) symlinked .klib hit
	sf_b, bf_b, txt_b, _ := reader.try_instantiate_fast_ex(big_name, big_path, big_path,
		target, atoms, mem.FileId(2), false, true, true) or {
		panic('expected ELOOP fallback hit for >4KB symlinked .klib')
	}
	assert txt_b == ''
	assert sf_b.line_starts.len >= 220
	assert bf_b.lookup_symbol(bf_b.locals, 'p8Fn219') != mem.nil_symbol_id
	mut sf_bm := unsafe { sf_b }
	mut bf_bm := unsafe { bf_b }
	bf_bm.free()
	sf_bm.free()

	// Tiny lib.dom.* sibling bypasses fstat+mmap guard and still loads cleanly
	sf_d, bf_d, txt_d, _ := reader.try_instantiate_fast_ex(tiny_dom_name, tiny_dom_path,
		tiny_dom_path, target, atoms, mem.FileId(3), false, true, false) or {
		panic('expected hit for tiny lib.dom.* sibling')
	}
	assert txt_d == ''
	assert bf_d.lookup_symbol(bf_d.locals, 'P8TinyDom') != mem.nil_symbol_id
	mut sf_dm := unsafe { sf_d }
	mut bf_dm := unsafe { bf_d }
	bf_dm.free()
	sf_dm.free()

	// Truncated (<= 40 B) .klib cleanly returns none
	trunc_name := 'lib.p8trunc.d.ts'
	trunc_path := os.join_path(tmp, trunc_name)
	os.write_file(trunc_path, 'declare const P8_TRUNC: number;\n') or { panic(err) }
	os.write_file(os.join_path(cache_dir, '${trunc_name}.${target}.v7.klib'), 'KLIBshort') or {
		panic(err)
	}
	assert reader.try_instantiate_fast_ex(trunc_name, trunc_path, trunc_path, target, atoms,
		mem.FileId(4), false, true, true) == none
}

fn test_skip_lib_text_on_emit_and_cli_skip_lib_check_false() {
	tmp := p8_make_temp_dir('skiplib')
	defer {
		os.rmdir_all(tmp) or {}
	}
	lib_dir := os.join_path(tmp, 'libs')
	cache_dir := os.join_path(tmp, 'cache')
	os.mkdir_all(lib_dir) or { panic(err) }
	os.mkdir_all(cache_dir) or { panic(err) }

	lib_path := os.join_path(lib_dir, 'lib.es5.d.ts')
	lib_txt := 'declare const P8_GLOBAL: string;\n'
	os.write_file(lib_path, lib_txt) or { panic(err) }

	entry := os.join_path(tmp, 'index.ts')
	os.write_file(entry, 'export const out: string = P8_GLOBAL;\n') or { panic(err) }

	mut store := &program.LibSnapshotStore{
		cache_dir:      cache_dir
		enabled:        true
		keep_in_memory: false
	}
	// Warm the .klib cache first via create_program (miss -> parse/bind -> save)
	opts_emit := tsmod.CompilerOptions{
		target:         tsmod.ScriptTarget.es2022
		no_emit:        tsmod.Tristate.ts_false
		skip_lib_check: tsmod.Tristate.ts_true
		lib:            ['lib.es5.d.ts']
	}
	mut prog1 := program.create_program(program.ProgramOptions{
		root_names: [entry]
		options:    opts_emit
		fsys:       fs.VFS(fs.new_os_fs_with_case(true))
		lib_dir:    lib_dir
		lib_cache:  store
	})
	assert prog1.files.len == 2
	prog1.free()

	// Second run hits .klib with no_emit=false & skip_lib_check=true -> lib sf.text stays empty
	mut prog2 := program.create_program(program.ProgramOptions{
		root_names: [entry]
		options:    opts_emit
		fsys:       fs.VFS(fs.new_os_fs_with_case(true))
		lib_dir:    lib_dir
		lib_cache:  store
	})
	defer {
		prog2.free()
	}
	lib_sf := prog2.get_source_file(lib_path) or { panic('expected lib source file') }
	assert lib_sf.text == ''
	assert lib_sf.line_starts.len > 0

	// CLI-style no_emit + skip_lib_check=false also skips eager lib text read on .klib hit
	opts_check_lib := tsmod.CompilerOptions{
		target:         tsmod.ScriptTarget.es2022
		no_emit:        tsmod.Tristate.ts_true
		skip_lib_check: tsmod.Tristate.ts_false
		lib:            ['lib.es5.d.ts']
	}
	mut prog3 := program.create_program(program.ProgramOptions{
		root_names:                    [entry]
		options:                       opts_check_lib
		fsys:                          fs.VFS(fs.new_os_fs_with_case(true))
		lib_dir:                       lib_dir
		lib_cache:                     store
		release_no_emit_text_for_cli:  true
	})
	defer {
		prog3.free()
	}
	lib_sf3 := prog3.get_source_file(lib_path) or { panic('expected lib source file in prog3') }
	assert lib_sf3.text == ''
	assert lib_sf3.line_starts.len > 0

	// Program with no_emit=true, skip_lib_check=false, and release flags false keeps lib text
	mut prog4 := program.create_program(program.ProgramOptions{
		root_names: [entry]
		options:    opts_check_lib
		fsys:       fs.VFS(fs.new_os_fs_with_case(true))
		lib_dir:    lib_dir
		lib_cache:  store
	})
	defer {
		prog4.free()
	}
	lib_sf4 := prog4.get_source_file(lib_path) or { panic('expected lib source file in prog4') }
	assert lib_sf4.text == lib_txt
}

fn test_list_only_single_read_small_lib_with_imports() {
	$if !linux || freestanding || syscalls {
		return
	}
	tmp := p8_make_temp_dir('listonly')
	defer {
		os.rmdir_all(tmp) or {}
	}
	lib_dir := os.join_path(tmp, 'libs')
	cache_dir := os.join_path(tmp, 'cache')
	os.mkdir_all(lib_dir) or { panic(err) }
	os.mkdir_all(cache_dir) or { panic(err) }

	lib_path := os.join_path(lib_dir, 'lib.es5.d.ts')
	os.write_file(lib_path, '/// <reference lib="es2022.array" />\n') or { panic(err) }
	arr_path := os.join_path(lib_dir, 'lib.es2022.array.d.ts')
	os.write_file(arr_path, 'declare const P8_ARR: number[];\n') or { panic(err) }
	entry := os.join_path(tmp, 'entry.ts')
	os.write_file(entry, 'export const n = P8_ARR.length;\n') or { panic(err) }

	mut store := &program.LibSnapshotStore{
		cache_dir:      cache_dir
		enabled:        true
		keep_in_memory: false
	}
	opts := tsmod.CompilerOptions{
		target:   tsmod.ScriptTarget.es2022
		no_check: tsmod.Tristate.ts_true
		no_emit:  tsmod.Tristate.ts_true
		lib:      ['lib.es5.d.ts']
	}
	mut dc1 := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		dc1.free()
	}
	mut prog1 := program.create_program(program.ProgramOptions{
		root_names:       [entry]
		options:          opts
		fsys:             fs.VFS(fs.new_os_fs_with_case(true))
		lib_dir:          lib_dir
		lib_cache:        store
		sharded_fs_cache: dc1
	})
	assert prog1.files.len == 3
	prog1.free()

	mut dc2 := program.new_sharded_dir_cache(fs.new_os_fs_with_case(true))
	defer {
		dc2.free()
	}
	mut prog2 := program.create_program(program.ProgramOptions{
		root_names:       [entry]
		options:          opts
		fsys:             fs.VFS(fs.new_os_fs_with_case(true))
		lib_dir:          lib_dir
		lib_cache:        store
		sharded_fs_cache: dc2
	})
	defer {
		prog2.free()
	}
	assert prog2.files.len == 3
	assert prog2.program_diagnostics.len == 0
}
