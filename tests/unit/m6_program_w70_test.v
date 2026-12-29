module main

import os
import src.ast
import src.binder
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_w70_sharded_dir_cache_scan_then_get_accessible_entries_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w70_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	sub_dir := os.join_path(tmp, 'sub')
	empty_dir := os.join_path(tmp, 'empty_dir')
	os.mkdir_all(sub_dir) or { panic(err) }
	os.mkdir_all(empty_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	os.write_file(os.join_path(tmp, 'package.json'), '{"name":"w70"}') or { panic(err) }
	os.write_file(os.join_path(tmp, 'a.ts'), 'export const a = 1;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'b.ts'), 'export const b = 2;\n') or { panic(err) }
	os.write_file(os.join_path(sub_dir, 'inner.ts'), 'export const inner = 3;\n') or { panic(err) }

	$if linux {
		os.symlink(os.join_path(tmp, 'a.ts'), os.join_path(tmp, 'link_a.ts')) or { panic(err) }
		os.symlink(sub_dir, os.join_path(tmp, 'link_sub')) or { panic(err) }
		os.symlink(os.join_path(tmp, 'does_not_exist.ts'), os.join_path(tmp, 'broken_link')) or {
			panic(err)
		}
	}

	os_vfs := fs.new_os_fs()
	mut c_cold := program.new_sharded_dir_cache(os_vfs)
	defer {
		c_cold.free()
	}
	entries_cold := c_cold.get_accessible_entries(tmp)
	assert entries_cold.files == ['a.ts', 'b.ts', 'link_a.ts', 'package.json']
	assert entries_cold.directories == ['empty_dir', 'link_sub', 'sub']
	$if linux {
		assert entries_cold.symlinks == ['broken_link', 'link_a.ts', 'link_sub']
	}

	mut c_warm := program.new_sharded_dir_cache(os_vfs)
	defer {
		c_warm.free()
	}
	// Probe package.json first (creates dir_idx == 0 slot before full dir scan).
	assert c_warm.file_exists(os.join_path(tmp, 'package.json'))
	assert !c_warm.file_exists(os.join_path(tmp, 'missing_probe.ts'))
	// Probe a symlink target so kind_ has both resolved (sym_dir) and unresolved (symlink) slots.
	$if linux {
		assert c_warm.directory_exists(os.join_path(tmp, 'link_sub'))
		assert !c_warm.file_exists(os.join_path(tmp, 'broken_link'))
		st_broken := c_warm.stat(os.join_path(tmp, 'broken_link'))
		assert st_broken.exists && st_broken.is_symlink
	}
	// Empty dir scan first, then get_accessible_entries.
	assert !c_warm.file_exists(os.join_path(empty_dir, 'nope.ts'))
	assert c_warm.get_accessible_entries(empty_dir) == fs.AccessibleEntries{}

	// Add a new file on disk AFTER scan_and_lookup_kind populated dirs_scanned == 1.
	// Reconstructing from kind_ must NOT re-open the directory on disk.
	hidden_path := os.join_path(tmp, 'z_after_scan.ts')
	os.write_file(hidden_path, 'export const z = 99;\n') or { panic(err) }

	entries_warm := c_warm.get_accessible_entries(tmp)
	assert entries_warm.files == entries_cold.files
	assert entries_warm.directories == entries_cold.directories
	assert entries_warm.symlinks == entries_cold.symlinks
	assert 'z_after_scan.ts' !in entries_warm.files

	// Second call hits extra.entries_ cache directly.
	entries_warm2 := c_warm.get_accessible_entries(tmp)
	assert entries_warm2 == entries_warm

	// After invalidate, directory must re-scan and observe the new file.
	c_warm.invalidate(hidden_path)
	entries_after_inv := c_warm.get_accessible_entries(tmp)
	assert 'z_after_scan.ts' in entries_after_inv.files
}

fn test_w70_node_next_ancestor_mode_propagation_and_boundaries() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w70_mod_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	esm_root := os.join_path(tmp, 'esm_pkg')
	deep1 := os.join_path(esm_root, 'src', 'feat', 'nested')
	deep2 := os.join_path(esm_root, 'src', 'other', 'sub')
	cjs_sub := os.join_path(esm_root, 'cjs_override', 'deep')
	nm_pkg := os.join_path(esm_root, 'node_modules', 'untyped_nm', 'deep')
	cjs_nm_pkg := os.join_path(esm_root, 'node_modules', 'cjs_nm_pkg', 'deep')
	os.mkdir_all(deep1) or { panic(err) }
	os.mkdir_all(deep2) or { panic(err) }
	os.mkdir_all(cjs_sub) or { panic(err) }
	os.mkdir_all(nm_pkg) or { panic(err) }
	os.mkdir_all(cjs_nm_pkg) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	os.write_file(os.join_path(esm_root, 'package.json'), '{"name":"esm-root","type":"module"}') or {
		panic(err)
	}
	os.write_file(os.join_path(esm_root, 'cjs_override', 'package.json'), '{"name":"cjs-sub","type":"commonjs"}') or {
		panic(err)
	}
	os.write_file(os.join_path(esm_root, 'node_modules', 'cjs_nm_pkg', 'package.json'), '{"name":"cjs-nm","type":"commonjs"}') or {
		panic(err)
	}
	f_deep1 := os.join_path(deep1, 'a.ts')
	f_deep2 := os.join_path(deep2, 'b.ts')
	f_cts := os.join_path(deep2, 'c.cts')
	f_cjs := os.join_path(cjs_sub, 'd.ts')
	f_nm := os.join_path(nm_pkg, 'e.ts')
	f_cjs_nm := os.join_path(cjs_nm_pkg, 'f.ts')
	os.write_file(f_deep1, 'export const a = 1;\n') or { panic(err) }
	os.write_file(f_deep2, 'export const b = 2;\n') or { panic(err) }
	os.write_file(f_cts, 'export const c = 3;\n') or { panic(err) }
	os.write_file(f_cjs, 'export const d = 4;\n') or { panic(err) }
	os.write_file(f_nm, 'export const e = 5;\n') or { panic(err) }
	os.write_file(f_cjs_nm, 'export const f = 6;\n') or { panic(err) }

	os_vfs := fs.new_os_fs()
	mut cache := program.new_sharded_dir_cache(os_vfs)
	defer {
		cache.free()
	}
	opts := tsmod.CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		target:            .es2022
		no_lib:            .ts_true
		no_emit:           .ts_true
	}
	pkg_cache := tsmod.new_package_json_cache(tmp, true)
	mut mr := tsmod.new_module_resolver_with_options(cache, tmp, opts, '', '', [], pkg_cache)
	m1, s1 := mr.get_default_resolution_mode_and_scope_dir(f_deep1)
	assert m1 == .esnext
	assert s1 == fs.normalize_path(esm_root)
	m2, s2 := mr.get_default_resolution_mode_and_scope_dir(f_cts)
	assert m2 == .commonjs
	assert s2 == ''
	m3, s3 := mr.get_default_resolution_mode_and_scope_dir(f_cjs)
	assert m3 == .commonjs
	assert s3 == fs.normalize_path(os.join_path(esm_root, 'cjs_override'))
	m4, s4 := mr.get_default_resolution_mode_and_scope_dir(f_nm)
	assert m4 == .esnext
	assert s4 == fs.normalize_path(esm_root)
	m5, s5 := mr.get_default_resolution_mode_and_scope_dir(f_cjs_nm)
	assert m5 == .commonjs
	assert s5 == fs.normalize_path(os.join_path(esm_root, 'node_modules', 'cjs_nm_pkg'))

	root_files := [f_deep1, f_deep2, f_cts, f_cjs]
	n_deep1 := fs.normalize_path(f_deep1)
	n_deep2 := fs.normalize_path(f_deep2)
	n_cts := fs.normalize_path(f_cts)
	n_cjs := fs.normalize_path(f_cjs)
	for st in [true, false] {
		mut sc := program.new_sharded_dir_cache(os_vfs)
		mut p_opts := opts
		p_opts.single_threaded = if st { .ts_true } else { .ts_false }
		mut prog := program.create_program(program.ProgramOptions{
			root_names:       root_files
			options:          p_opts
			fsys:             sc
			current_dir:      tmp
			sharded_fs_cache: sc
		})
		fid1 := u32(prog.files[prog.file_by_path[n_deep1] or { -1 }].file_id)
		fid2 := u32(prog.files[prog.file_by_path[n_deep2] or { -1 }].file_id)
		fid_cts := u32(prog.files[prog.file_by_path[n_cts] or { -1 }].file_id)
		fid_cjs := u32(prog.files[prog.file_by_path[n_cjs] or { -1 }].file_id)
		assert (prog.file_implied_formats[fid1] or { tsmod.ResolutionMode.commonjs }) == .esnext
		assert (prog.file_implied_formats[fid2] or { tsmod.ResolutionMode.commonjs }) == .esnext
		assert (prog.file_implied_formats[fid_cts] or { tsmod.ResolutionMode.commonjs }) == .commonjs
		assert (prog.file_implied_formats[fid_cjs] or { tsmod.ResolutionMode.commonjs }) == .commonjs
		prog.free()
		sc.free()
	}
}

fn test_w70_binder_declare_symbol_ex_outlined_cold_and_fast_paths() {
	mut atoms := mem.new_preseeded_atom_table()
	opts := tsmod.CompilerOptions{}
	src_code := '
const k = "dyn";
const obj = { [k]: 42 };
const x = 10;
function localFn() { return x; }
class MyClass { method() { return localFn(); } }
export default function defFn() { return new MyClass().method() + obj[k]; }
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w70/w70_bind.ts'
		path:      '/w70/w70_bind.ts'
	}, src_code, .ts, atoms, unsafe { nil })
	assert sf.tree.texts.len > 0
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into(mut bf, &sf, opts)
	assert bf.bind_diagnostics.len == 0
	assert (bf.lazy_init_mask & binder.bf_has_default_export) != 0
	assert bf.symbol_tables.get(bf.locals, atoms.intern('localFn')) != mem.nil_symbol_id
	assert bf.symbol_tables.get(bf.locals, atoms.intern('MyClass')) != mem.nil_symbol_id
	assert bf.symbol_tables.get(bf.locals, atoms.intern('defFn')) != mem.nil_symbol_id
	mod_exports := bf.symbols.get(bf.symbol).exports
	assert bf.symbol_tables.get(mod_exports, atoms.intern('default')) != mem.nil_symbol_id
	bf.free()
	sf.free()

	src2 := 'export default class DefClass { m() {} }\n'
	mut sf2 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w70/w70_def_class.ts'
		path:      '/w70/w70_def_class.ts'
	}, src2, .ts, atoms, unsafe { nil })
	mut bf2 := binder.BoundFile{}
	binder.bind_source_file_into(mut bf2, &sf2, opts)
	assert bf2.bind_diagnostics.len == 0
	assert (bf2.lazy_init_mask & binder.bf_has_default_export) != 0
	mod_exports2 := bf2.symbols.get(bf2.symbol).exports
	assert bf2.symbol_tables.get(mod_exports2, atoms.intern('default')) != mem.nil_symbol_id
	bf2.free()
	sf2.free()

	src3 := 'const orig = 1;\nexport { orig as default };\n'
	mut sf3 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w70/w70_exp_spec.ts'
		path:      '/w70/w70_exp_spec.ts'
	}, src3, .ts, atoms, unsafe { nil })
	mut bf3 := binder.BoundFile{}
	binder.bind_source_file_into(mut bf3, &sf3, opts)
	assert bf3.bind_diagnostics.len == 0
	mod_exports3 := bf3.symbols.get(bf3.symbol).exports
	assert bf3.symbol_tables.get(mod_exports3, atoms.intern('default')) != mem.nil_symbol_id
	bf3.free()
	sf3.free()
}
