module m4_checker_flow_w68_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W68TestFile {
	path string
	src  string
}

fn w68_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		module:                .esnext
	}
}

fn w68_build_files(spec []W68TestFile, opts tsmod.CompilerOptions) ([]&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: spec.len}
	for i, item in spec {
		sk := if item.path.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: item.path
			path:      item.path
		}, item.src, sk, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(i + 1)
		sfs << sf
	}
	batoms := binder.init_binder_atoms(atoms)
	mut bfs := []&binder.BoundFile{cap: spec.len}
	for sf in sfs {
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		bfs << bf
	}
	return sfs, bfs, atoms
}

fn test_w68_parallel_merge_no_arena_and_pass1_filter() {
	opts := w68_strict_opts()
	mut spec := []W68TestFile{cap: 150}
	// Script globals (must be detected by parallel needs_pass1 and merged deterministically)
	spec << W68TestFile{
		path: '/w68_script_globals.d.ts'
		src:  '
declare var W68GlobalFlag: boolean;
declare function w68GlobalFn(a: number): string;
interface W68GlobalIface {
	a: number;
}
'
	}
	// Script ambient module (`bf.ambient_modules`)
	spec << W68TestFile{
		path: '/w68_ambient.d.ts'
		src:  '
declare module "w68-pkg" {
	export interface PkgItem {
		id: number;
	}
}
'
	}
	// External module with `declare global` augmentation
	spec << W68TestFile{
		path: '/w68_global_aug.ts'
		src:  '
declare global {
	interface W68GlobalIface {
		b: string;
	}
}
export {};
'
	}
	// External module augmentation referencing w68-pkg + overloaded local function (decl_arena.len > 0)
	spec << W68TestFile{
		path: '/w68_aug_consumer.ts'
		src:  '
declare module "w68-pkg" {
	export interface PkgItem {
		label: string;
	}
}
function overloadHelper(x: number): number;
function overloadHelper(x: string): string;
function overloadHelper(x: number | string): number | string {
	return x;
}
export const okOverload: number = overloadHelper(1);
export const globalCheck: string = w68GlobalFn(okOverload);
'
	}
	// >128 external modules with no decl_arena and no Pass-1 work (exercises no-arena worker loop + parallel threshold)
	mut bulk := ''
	for s in 0 .. 185 {
		bulk += 'export interface W68BulkIface${s} { v: number; }\n'
	}
	for fi in 0 .. 140 {
		spec << W68TestFile{
			path: '/w68_mod_${fi}.ts'
			src:  bulk + 'export function modFn${fi}(x: number): number { const localV = x + ${fi}; return localV; }\n'
		}
	}
	sfs, bfs, atoms := w68_build_files(spec, opts)
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
		atoms.free()
	}

	assert env.module_symbols[0] == checker.nil_global_symbol_id
	assert env.module_symbols[1] == checker.nil_global_symbol_id
	assert env.module_symbols[2] != checker.nil_global_symbol_id
	assert env.module_symbols[3] != checker.nil_global_symbol_id
	assert env.module_symbols[4] != checker.nil_global_symbol_id

	// Verify script global interface merged with declare global augmentation
	iface_gid := env.lookup_global('W68GlobalIface')
	assert iface_gid != checker.nil_global_symbol_id
	assert env.symbol_decl_count(iface_gid) >= 2
	assert env.get_member(iface_gid, atoms.intern('a')) != none
	assert env.get_member(iface_gid, atoms.intern('b')) != none

	// Verify ambient module merged with external module augmentation
	pkg_gid := env.ambient_modules['w68-pkg'] or { checker.nil_global_symbol_id }
	assert pkg_gid != checker.nil_global_symbol_id
	pkg_item := env.get_export(pkg_gid, atoms.intern('PkgItem')) or { checker.nil_global_symbol_id }
	assert pkg_item != checker.nil_global_symbol_id
	assert env.symbol_decl_count(pkg_item) == 2
	assert env.get_member(pkg_item, atoms.intern('id')) != none
	assert env.get_member(pkg_item, atoms.intern('label')) != none

	// Verify inline d_len == 1 symbols in no-arena bulk module files round-trip cleanly
	last_bf := bfs[spec.len - 1]
	exp_tbl := if last_bf.symbol != mem.nil_symbol_id {
		last_bf.symbols.get(last_bf.symbol).exports
	} else {
		last_bf.locals
	}
	mod_fn_lsym := last_bf.symbol_tables.get(exp_tbl, atoms.intern('modFn139'))
	assert mod_fn_lsym != mem.nil_symbol_id
	mod_fn_gid := env.get_global_id(sfs[spec.len - 1].file_id, mod_fn_lsym)
	assert mod_fn_gid != checker.nil_global_symbol_id
	assert env.symbol_decl_count(mod_fn_gid) == 1
	assert env.get_symbol_compact(mod_fn_gid).decl_inline
	d0 := env.symbol_decl_first(mod_fn_gid) or { panic('missing inline decl for modFn139') }
	assert d0.file_id == sfs[spec.len - 1].file_id

	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
}

fn test_w68_flow_single_antecedent_loop_and_warm_arena() {
	opts := w68_strict_opts()
	mut spec := []W68TestFile{}
	mut big_branches := ''
	for i in 0 .. 72 {
		big_branches += '	if (n === ${i}) { v = "k${i}"; }\n'
	}
	spec << W68TestFile{
		path: '/w68_flow_paths.ts'
		src:  '
function singleAntecedentBranch(c: boolean): number {
	let x: string | number = 1;
	if (c) {
		x = 2;
	} else {
		return 0;
	}
	return x;
}

function singleAntecedentLoop(items: number[], cond: boolean): number {
	let n: string | number = 42;
	while (cond) {
		if (items.length === 0) break;
	}
	return n;
}

function nestedArenaRewind(n: number): number {
	let v: string | number = 0;
' + big_branches + '
	const inner = (flag: boolean): number => {
		let m: number | string = typeof v === "number" ? v : 1;
		if (flag) { m = 2; }
		return typeof m === "number" ? m : m.length;
	};
	return inner(typeof v === "number");
}

function badLoopError(cond: boolean): number {
	let s: string | number = "hello";
	while (cond) {
		if (cond) break;
	}
	return s;
}
'
	}
	sfs, bfs, atoms := w68_build_files(spec, opts)
	defer {
		atoms.free()
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 1, 'expected 1 TS2322 diagnostic, got: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
	assert res.diagnostics[0].code == 2322
}
