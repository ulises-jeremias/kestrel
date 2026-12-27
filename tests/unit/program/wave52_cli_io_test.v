module program_unit_test

import os
import src.fs
import src.module as tsmod
import src.program
import strings

fn test_wave52_borrowed_ts_text_and_module_decl_materialization() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w52_borrow_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(tmp) or { panic(err) }

	// 1) Plain .ts file (borrowed & released immediately with zero sf.text copy)
	plain_p := os.join_path(tmp, 'plain.ts')
	plain_src := 'export const bad: number = "w52";\n'
	os.write_file(plain_p, plain_src) or { panic(err) }

	// 2) Large ~160 KB .ts file (fits inside 256 KiB read_scratch in one read)
	big_p := os.join_path(tmp, 'big160.ts')
	mut sb := strings.new_builder(170000)
	for i in 0 .. 6000 {
		sb.write_string('export const v_${i} = ${i};\n')
	}
	big_src := unsafe { sb.str_and_free() }
	assert big_src.len > 131072 && big_src.len < 262144
	os.write_file(big_p, big_src) or { panic(err) }

	// 3) .ts file with top-level `namespace global` (must materialize sf.text for binder_merge)
	ns_p := os.join_path(tmp, 'ns_global.ts')
	ns_src := 'namespace global { export const k = 42; }\nexport const g = global.k;\n'
	os.write_file(ns_p, ns_src) or { panic(err) }

	// 4) .ts file with @ts-expect-error (must materialize sf.text for comment directive)
	dir_p := os.join_path(tmp, 'dir.ts')
	dir_src := '// @ts-expect-error expected\nconst d: number = "ok";\n'
	os.write_file(dir_p, dir_src) or { panic(err) }

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	mut vfs := fs.VFS(sc)
	mut prog := program.create_program(program.ProgramOptions{
		root_names:                      [plain_p, big_p, ns_p, dir_p]
		options:                         tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			strict:         .ts_true
		}
		fsys:                            vfs
		sharded_fs_cache:                sc
		current_dir:                     tmp
		release_non_pretty_no_emit_text: true
	})
	defer {
		prog.free()
	}

	mut saw_plain := false
	mut saw_big := false
	mut saw_ns := false
	mut saw_dir := false
	for sf in prog.files {
		if sf.file_name == plain_p {
			saw_plain = true
			assert sf.text == ''
			assert sf.source_len() == plain_src.len
		} else if sf.file_name == big_p {
			saw_big = true
			assert sf.text == ''
			assert sf.source_len() == big_src.len
		} else if sf.file_name == ns_p {
			saw_ns = true
			assert sf.text == ns_src
		} else if sf.file_name == dir_p {
			saw_dir = true
			assert sf.text == dir_src
		}
	}
	assert saw_plain && saw_big && saw_ns && saw_dir

	diags := prog.check_and_emit(true)
	assert diags.len == 1
	assert diags[0].file_name == plain_p
	assert diags[0].code == 2322

	// Without release_non_pretty_no_emit_text (default false, e.g. LSP SnapshotManager),
	// non-lib .ts files keep sf.text intact under no_emit: .ts_true.
	mut prog_keep := program.create_program(program.ProgramOptions{
		root_names:       [plain_p]
		options:          tsmod.CompilerOptions{
			target:         .es2022
			module:         .commonjs
			no_lib:         .ts_true
			no_emit:        .ts_true
			skip_lib_check: .ts_true
			strict:         .ts_true
		}
		fsys:             vfs
		sharded_fs_cache: sc
		current_dir:      tmp
	})
	defer {
		prog_keep.free()
	}
	assert prog_keep.files.len == 1
	assert prog_keep.files[0].text == plain_src
}

fn test_wave52_sharded_cache_realpath_stat_and_compact_mod_res_cache() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w52_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	sub := os.join_path(tmp, 'sub')
	os.mkdir_all(sub) or { panic(err) }

	real_ts := os.join_path(sub, 'dep.ts')
	os.write_file(real_ts, 'export const depVal = 1;\n') or { panic(err) }
	sym_ts := os.join_path(tmp, 'link_dep.ts')
	os.symlink(real_ts, sym_ts) or { panic(err) }
	sym_sub := os.join_path(tmp, 'sym_sub')
	os.symlink(sub, sym_sub) or { panic(err) }
	js_mod := os.join_path(tmp, 'raw_js.js')
	os.write_file(js_mod, 'exports.x = 1;\n') or { panic(err) }
	entry_ts := os.join_path(tmp, 'entry.ts')
	os.write_file(entry_ts, 'import { depVal } from "./sub/dep";\nimport { x } from "./raw_js.js";\nexport const out = depVal + (x as number);\n') or {
		panic(err)
	}

	osfs := fs.new_os_fs_with_case(true)
	mut sc := program.new_sharded_dir_cache(osfs)
	defer {
		sc.free()
	}
	mut vfs := fs.VFS(sc)

	// Populate kind_ via file_exists, directory_exists & get_accessible_entries, then check realpath + stat
	assert vfs.file_exists(real_ts)
	assert vfs.directory_exists(sub + '/')
	assert vfs.directory_exists(sym_sub)
	_ = vfs.get_accessible_entries(tmp)
	assert vfs.directory_exists(sym_sub)
	assert !vfs.file_exists(os.join_path(tmp, 'missing.ts'))

	rp_real := fs.normalize_path(os.real_path(real_ts))
	assert vfs.realpath(real_ts) == rp_real
	assert vfs.realpath(sym_ts) == rp_real
	assert vfs.realpath(os.join_path(sym_sub, 'dep.ts')) == rp_real

	st_file := vfs.stat(real_ts)
	assert st_file.exists && st_file.is_file && !st_file.is_dir && !st_file.is_symlink
	assert st_file.size == u64('export const depVal = 1;\n'.len)

	st_sym := vfs.stat(sym_ts)
	assert st_sym.exists && st_sym.is_file && st_sym.is_symlink

	st_miss := vfs.stat(os.join_path(tmp, 'nope.ts'))
	assert !st_miss.exists

	mut prog := program.create_program(program.ProgramOptions{
		root_names:       [entry_ts]
		options:          tsmod.CompilerOptions{
			target:            .es2022
			module:            .commonjs
			module_resolution: .node10
			no_lib:            .ts_true
			no_emit:           .ts_true
			skip_lib_check:    .ts_true
			allow_js:          .ts_false
		}
		fsys:             vfs
		sharded_fs_cache: sc
		current_dir:      tmp
	})
	defer {
		prog.free()
	}
	_ = prog.check_and_emit(true)
	assert prog.files.len >= 2
}
