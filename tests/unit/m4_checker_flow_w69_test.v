module m4_checker_flow_w69_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W69TestFile {
	path string
	src  string
}

fn w69_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		module:                .esnext
	}
}

fn w69_build_files(spec []W69TestFile, opts tsmod.CompilerOptions) ([]&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable) {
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

fn test_w69_merge_fast_pure_local_and_slow_edges_roundtrip() {
	opts := w69_strict_opts()
	mut spec := []W69TestFile{cap: 150}
	spec << W69TestFile{
		path: '/w69_overloads.ts'
		src:  '
export function ov(a: number): number;
export function ov(a: string): string;
export function ov(a: number | string): number | string {
	const localA = a;
	if (typeof localA === "number") {
		return localA + 1;
	}
	return localA;
}
'
	}
	mut bulk := ''
	for i in 0 .. 180 {
		bulk += 'export interface W69Iface${i} { v: number; }\n'
	}
	for fi in 0 .. 140 {
		spec << W69TestFile{
			path: '/w69_mod_${fi}.ts'
			src:  bulk + 'export function calc${fi}(p: number): number { const q = p + ${fi}; const r = q * 2; return r; }\n'
		}
	}
	sfs, bfs, atoms := w69_build_files(spec, opts)
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
		atoms.free()
	}

	// Overloaded function (d_len > 1) via slow path
	ov_mod := env.module_symbols[0]
	assert ov_mod != checker.nil_global_symbol_id
	ov_sym := env.get_export(ov_mod, atoms.intern('ov')) or { panic('missing ov export') }
	assert env.symbol_decl_count(ov_sym) == 3

	// Pure-local d_len == 1 symbols inside no-edge bulk module file
	last_bf := bfs[spec.len - 1]
	last_sf := sfs[spec.len - 1]
	mut checked_local := false
	for s_i in 1 .. last_bf.symbols.items.len {
		lsym := last_bf.symbols.items[s_i]
		if lsym.name_atom == atoms.intern('q') {
			gid := env.get_global_id(last_sf.file_id, mem.SymbolId(s_i))
			assert gid != checker.nil_global_symbol_id
			cs := env.get_symbol_compact(gid)
			assert cs.decl_inline
			assert cs.decl_len == 1
			assert cs.first_member == 0
			assert cs.first_export == 0
			d0 := env.symbol_decl_first(gid) or { panic('missing local symbol decl') }
			assert d0.file_id == last_sf.file_id
			checked_local = true
			break
		}
	}
	assert checked_local
}

fn test_w69_flow_label_bloom_complex_cond_and_cycle_guard() {
	opts := w69_strict_opts()
	mut mid_branches := ''
	for i in 0 .. 12 {
		if i % 3 == 0 {
			mid_branches += '	else if (mode === ${i}) { stateVal = "a"; }\n'
		} else if i % 3 == 1 {
			mid_branches += '	else if (mode === ${i}) { stateVal = "b"; }\n'
		} else {
			mid_branches += '	else if (mode === ${i}) { stateVal = "a"; }\n'
		}
	}
	src := '
interface ItemBox {
	kind: "one" | "two";
	meta?: { label?: string };
}

function isBoxReady(box: ItemBox, idx: number, extra: boolean[]): boolean {
	return box.meta?.label !== undefined && (extra[0] ? box.kind === "one" : idx > 0);
}

function branchManyAndMid(mode: number, box: ItemBox, extra: boolean[]): number {
	let stateVal: string | number | boolean = 0;
	if (mode < 0) {
		stateVal = "a";
	}
' + mid_branches + '
	else {
		stateVal = "b";
	}

	// Uses flow_depth nesting + complex bloom (conditional_expression + property_access + element_access)
	let target: string | number = "ok";
	if (isBoxReady(box, 1, extra) && (box.meta?.label ? extra[0] : false)) {
		target = 10;
	} else if (box.kind === "two") {
		target = 20;
	} else {
		target = "done";
	}
	const inner = (useNum: boolean): number => {
		if (typeof target === "number" && useNum) {
			return target + stateVal.length;
		}
		return typeof target === "string" ? target.length : target;
	};
	return inner(typeof target === "number");
}

function branchErrorCaught(mode: number): number {
	let v: string | number = 1;
	if (mode === 1) {
		v = "one";
	} else if (mode === 2) {
		v = "two";
	} else if (mode === 3) {
		v = "three";
	} else {
		v = "four";
	}
	return v;
}
'
	sfs, bfs, atoms := w69_build_files([
		W69TestFile{
			path: '/w69_flow.ts'
			src:  src
		},
	], opts)
	defer {
		atoms.free()
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 1, 'expected 1 TS2322 diagnostic, got: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
	assert res.diagnostics[0].code == 2322
}
