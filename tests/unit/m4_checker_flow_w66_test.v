module m4_checker_flow_w66_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W66TestFile {
	path string
	src  string
}

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn check_single_file(path string, src string) []string {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: path
		path:      path
	}, src, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
	bf.freeze()
	res := checker.check_program([sf], [bf], opts, map[u64]mem.FileId{}, unsafe { nil })
	mut out := []string{}
	for d in res.diagnostics {
		out << 'TS${d.code}:${d.message}'
	}
	return out
}

fn test_w66_symbol_decl_first_into_and_file_lookup() {
	mut files := []W66TestFile{cap: 140}
	files << W66TestFile{
		path: '/w66_merged_iface.d.ts'
		src:  '
interface W66Merged {
	a: number;
}
interface W66Merged {
	b: string;
}
declare const W66Single: number;
'
	}
	mut bulk := ''
	for s in 0 .. 190 {
		bulk += 'export interface B${s} { k: number; }\n'
	}
	for fi in 0 .. 138 {
		files << W66TestFile{
			path: '/w66_mod_${fi}.ts'
			src:  bulk + 'export type T${fi} = B0;\nexport const c${fi}: number = ${fi};\n'
		}
	}
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, entry in files {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: entry.path
			path:      entry.path
		}, entry.src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(idx + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
	}

	assert env.symbol_decl_first(checker.nil_global_symbol_id) == none
	assert env.symbol_file_index(checker.nil_global_symbol_id) == -1
	assert env.symbol_file_id(checker.nil_global_symbol_id) == mem.nil_file_id

	merged_gid := env.globals[atoms.intern('W66Merged')] or { checker.nil_global_symbol_id }
	assert merged_gid != checker.nil_global_symbol_id
	first_m := env.symbol_decl_first(merged_gid) or {
		assert false, 'missing first decl for W66Merged'
		return
	}
	assert first_m.file_id == sfs[0].file_id
	assert env.symbol_decl_count(merged_gid) == 2
	d_at1 := env.symbol_decl_at(merged_gid, 1) or {
		assert false, 'missing decl 1 for W66Merged'
		return
	}
	assert d_at1.file_id == sfs[0].file_id
	assert env.symbol_decl_at(merged_gid, 2) == none

	mut buf := []checker.SymbolDecl{cap: 8}
	env.symbol_decls_into(merged_gid, mut buf)
	assert buf.len == 2
	assert buf == env.symbol_decls(merged_gid)

	single_gid := env.globals[atoms.intern('W66Single')] or { checker.nil_global_symbol_id }
	assert single_gid != checker.nil_global_symbol_id
	env.symbol_decls_into(single_gid, mut buf)
	assert buf.len == 1
	assert env.symbol_file_index(single_gid) == 0
	assert env.symbol_file_id(single_gid) == sfs[0].file_id

	// Verify file index lookup on interface/type-only symbol (value_file == nil_file_id -> binary search)
	mod_100_gid := env.module_symbols[101]
	assert mod_100_gid != checker.nil_global_symbol_id
	b0_gid := env.get_export(mod_100_gid, atoms.intern('B0')) or {
		assert false, 'missing B0 export in module 100'
		return
	}
	assert env.symbol_file_index(b0_gid) == 101
	assert env.symbol_file_id(b0_gid) == sfs[101].file_id
}

fn test_w66_flow_arena_huge_label_and_switch_overflow() {
	// Generate >68 branches to exercise resolve_flow_label_huge + FlowAnalysisState.flow_arena
	// and >18 switch case clauses to exercise narrow_type_by_switch_clause arena overflow.
	mut src := '
type Tagged = { kind: "k0"; v: number } | { kind: "k1"; v: string };
function hugeIfChain(flag: number, x: string | number | boolean): string {
	let y: string | number | boolean = x;
'
	for i in 0 .. 70 {
		src += '	if (flag === ${i}) { y = "s${i}"; }\n'
	}
	src += '
	if (typeof y === "string") {
		return y;
	}
	if (typeof y === "number") {
		return y.toFixed(1);
	}
	return y ? "t" : "f";
}

function manySwitchCases(n: number): number {
	const pair: ["a", number] | ["b", string] = n > 0 ? ["a", n] : ["b", "z"];
	const [tag, val] = pair;
	switch (tag) {
'
	for i in 0 .. 20 {
		if i == 0 {
			src += '		case "a":\n			return val + 1;\n'
		} else {
			src += '		case "b":\n			return val.length + ${i};\n'
		}
	}
	src += '
	}
	return 0;
}

function loopManyBreaks(limit: number): number {
	let acc: number | string = 0;
	for (let i = 0; i < limit; i++) {
		if (i === 1) { acc = 1; continue; }
		if (i === 2) { acc = 2; continue; }
		if (i === 3) { acc = 3; continue; }
		if (i === 4) { acc = 4; continue; }
		if (i === 5) { acc = 5; continue; }
		if (i === 6) { acc = 6; continue; }
		if (i === 7) { acc = 7; continue; }
		if (i === 8) { acc = 8; continue; }
		if (i === 9) { acc = 9; continue; }
		if (i === 10) { acc = 10; break; }
	}
	return typeof acc === "number" ? acc : acc.length;
}
'
	diags := check_single_file('/w66_flow_arena.ts', src)
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}
