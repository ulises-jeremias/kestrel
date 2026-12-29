module main

import os
import src.ast
import src.binder
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_w69_nodenext_dir_mode_cache_and_node_modules_probe_parity() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w69_prog_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	esm_dir := os.join_path(tmp, 'esm_pkg')
	cjs_dir := os.join_path(tmp, 'cjs_pkg')
	nm_pkg_dir := os.join_path(tmp, 'node_modules', 'w69-dep')
	os.mkdir_all(esm_dir) or { panic(err) }
	os.mkdir_all(cjs_dir) or { panic(err) }
	os.mkdir_all(nm_pkg_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	os.write_file(os.join_path(esm_dir, 'package.json'), '{"name":"esm-pkg","type":"module"}') or {
		panic(err)
	}
	os.write_file(os.join_path(cjs_dir, 'package.json'), '{"name":"cjs-pkg","type":"commonjs"}') or {
		panic(err)
	}
	os.write_file(os.join_path(nm_pkg_dir, 'package.json'), '{"name":"w69-dep","main":"./index.js","types":"./index.d.ts"}') or {
		panic(err)
	}
	os.write_file(os.join_path(nm_pkg_dir, 'index.d.ts'), 'export declare const depVal: number;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(esm_dir, 'helper.ts'), 'export const esmHelper = 1;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(esm_dir, 'entry.ts'), 'import { depVal } from "w69-dep";\nimport { esmHelper } from "./helper.js";\nexport const outEsm = depVal + esmHelper;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(esm_dir, 'forced_cjs.cts'), 'export const c = 3;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(cjs_dir, 'entry.ts'), 'import { depVal } from "w69-dep";\nexport const outCjs = depVal;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(cjs_dir, 'forced_esm.mts'), 'export const m = 4;\n') or {
		panic(err)
	}

	root_files := [
		os.join_path(esm_dir, 'entry.ts'),
		os.join_path(esm_dir, 'helper.ts'),
		os.join_path(esm_dir, 'forced_cjs.cts'),
		os.join_path(cjs_dir, 'entry.ts'),
		os.join_path(cjs_dir, 'forced_esm.mts'),
	]
	opts := tsmod.CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		target:            .es2022
		no_lib:            .ts_true
		no_emit:           .ts_true
	}
	mut sc := program.new_sharded_dir_cache(fs.new_os_fs())
	mut prog := program.create_program(program.ProgramOptions{
		root_names:       root_files
		options:          opts
		fsys:             sc
		current_dir:      tmp
		sharded_fs_cache: sc
	})

	norm_esm := fs.normalize_path(os.join_path(esm_dir, 'entry.ts'))
	norm_cts := fs.normalize_path(os.join_path(esm_dir, 'forced_cjs.cts'))
	norm_cjs := fs.normalize_path(os.join_path(cjs_dir, 'entry.ts'))
	norm_mts := fs.normalize_path(os.join_path(cjs_dir, 'forced_esm.mts'))
	norm_dep := fs.normalize_path(os.join_path(nm_pkg_dir, 'index.d.ts'))
	assert prog.file_by_path[norm_dep] or { -1 } >= 0
	fid_esm := u32(prog.files[prog.file_by_path[norm_esm] or { -1 }].file_id)
	fid_cts := u32(prog.files[prog.file_by_path[norm_cts] or { -1 }].file_id)
	fid_cjs := u32(prog.files[prog.file_by_path[norm_cjs] or { -1 }].file_id)
	fid_mts := u32(prog.files[prog.file_by_path[norm_mts] or { -1 }].file_id)
	assert (prog.file_implied_formats[fid_esm] or { tsmod.ResolutionMode.commonjs }) == .esnext
	assert (prog.file_implied_formats[fid_cts] or { tsmod.ResolutionMode.commonjs }) == .commonjs
	assert (prog.file_implied_formats[fid_cjs] or { tsmod.ResolutionMode.commonjs }) == .commonjs
	assert (prog.file_implied_formats[fid_mts] or { tsmod.ResolutionMode.commonjs }) == .esnext

	// Also verify get_accessible_entries with trailing slash retains an owned map key cleanly.
	with_slash := esm_dir + '/'
	ent := sc.get_accessible_entries(with_slash)
	assert 'entry.ts' in ent.files
	assert 'helper.ts' in ent.files

	prog.free()
	sc.free()
}

fn test_w69_binder_declare_symbol_ex_and_flow_flags() {
	mut atoms := mem.new_preseeded_atom_table()
	opts := tsmod.CompilerOptions{}
	ts_src := '
export default function main(a: number, b: string) {
  const localVal = a + b.length;
  return localVal;
}
'
	mut sf_ts := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w69/main.ts'
		path:      '/w69/main.ts'
	}, ts_src, .ts, atoms, unsafe { nil })
	mut bf_ts := binder.BoundFile{}
	binder.bind_source_file_into(mut bf_ts, &sf_ts, opts)
	assert bf_ts.bind_diagnostics.len == 0
	assert (bf_ts.lazy_init_mask & binder.bf_has_default_export) != 0
	assert bf_ts.symbol_tables.get(bf_ts.locals, atoms.intern('main')) != mem.nil_symbol_id
	mod_exports := bf_ts.symbols.get(bf_ts.symbol).exports
	assert bf_ts.symbol_tables.get(mod_exports, atoms.intern('default')) != mem.nil_symbol_id
	assert bf_ts.flows.count() > 1
	bf_ts.free()
	sf_ts.free()

	dts_src := 'export declare function foo(x: number): string;\nexport declare const bar: number;\n'
	mut sf_dts := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w69/types.d.ts'
		path:      '/w69/types.d.ts'
	}, dts_src, .ts, atoms, unsafe { nil })
	mut bf_dts := binder.BoundFile{}
	binder.bind_source_file_into(mut bf_dts, &sf_dts, opts)
	assert bf_dts.bind_diagnostics.len == 0
	assert bf_dts.symbol_tables.get(bf_dts.locals, atoms.intern('foo')) != mem.nil_symbol_id
	assert bf_dts.symbol_tables.get(bf_dts.locals, atoms.intern('bar')) != mem.nil_symbol_id
	bf_dts.free()
	sf_dts.free()
}
