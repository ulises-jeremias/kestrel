module m4_checker_flow_w67_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W67TestFile {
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

fn test_w67_compact_global_symbol_size_and_inline_decl_roundtrip() {
	assert sizeof(checker.CompactGlobalSymbol) <= 44, 'CompactGlobalSymbol grew beyond 44 bytes: ${sizeof(checker.CompactGlobalSymbol)}'

	mut files := []W67TestFile{cap: 142}
	files << W67TestFile{
		path: '/w67_a.d.ts'
		src:  '
export interface W67SingleIface {
	a: number;
}
export const W67SingleConst: string;
'
	}
	files << W67TestFile{
		path: '/w67_b.d.ts'
		src:  '
export interface W67SingleIface {
	b: string;
}
export interface W67Target {
	x: number;
}
'
	}
	mut bulk := ''
	for s in 0 .. 190 {
		bulk += 'export interface W67Bulk${s} { k: number; }\n'
	}
	for fi in 0 .. 140 {
		files << W67TestFile{
			path: '/w67_m_${fi}.ts'
			src:  bulk + 'export const tag_${fi}: number = ${fi};\n'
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

	assert env.identity_local_to_global
	assert env.file_idx_for_global_sym(checker.nil_global_symbol_id) == -1

	mod0 := env.module_symbols[0]
	mod1 := env.module_symbols[1]
	mod100 := env.module_symbols[102]
	assert env.file_idx_for_global_sym(mod0) == 0
	assert env.file_idx_for_global_sym(mod1) == 1
	assert env.file_idx_for_global_sym(mod100) == 102

	gid_const := env.get_export(mod0, atoms.intern('W67SingleConst')) or {
		assert false, 'missing W67SingleConst'
		return
	}
	expected_d0 := env.symbol_decl_first(gid_const) or {
		assert false, 'missing expected_d0'
		return
	}
	// Simulate Phase 2 inline d_len == 1 encoding directly and verify all accessors match.
	unsafe {
		mut cs := &env.symbols[gid_const]
		cs.decl_start = u32(expected_d0.node)
		cs.decl_len = 1
		cs.decl_inline = true
	}
	got_first := env.symbol_decl_first(gid_const) or {
		assert false, 'inline symbol_decl_first returned none'
		return
	}
	assert got_first == expected_d0
	assert env.symbol_decl_at(gid_const, 0) or { checker.SymbolDecl{} } == expected_d0
	assert env.symbol_decl_at(gid_const, 1) == none
	assert env.symbol_file_index(gid_const) == 0
	assert env.symbol_file_id(gid_const) == sfs[0].file_id

	mut into_buf := []checker.SymbolDecl{cap: 4}
	env.symbol_decls_into(gid_const, mut into_buf)
	assert into_buf == [expected_d0]
	decls_slice := env.symbol_decls(gid_const)
	assert decls_slice == [expected_d0]
	assert env.get_symbol(gid_const).declarations == [expected_d0]

	// Verify merging two inline d_len == 1 symbols materializes into decl_arena cleanly.
	gid_if_a := env.get_export(mod0, atoms.intern('W67SingleIface')) or {
		assert false, 'missing W67SingleIface A'
		return
	}
	gid_if_b := env.get_export(mod1, atoms.intern('W67SingleIface')) or {
		assert false, 'missing W67SingleIface B'
		return
	}
	da := env.symbol_decl_first(gid_if_a) or { return }
	db := env.symbol_decl_first(gid_if_b) or { return }
	unsafe {
		env.symbols[gid_if_a].decl_start = u32(da.node)
		env.symbols[gid_if_a].decl_len = 1
		env.symbols[gid_if_a].decl_inline = true
		env.symbols[gid_if_b].decl_start = u32(db.node)
		env.symbols[gid_if_b].decl_len = 1
		env.symbols[gid_if_b].decl_inline = true
	}
	env.merge_symbol_data(gid_if_a, gid_if_b, false)
	assert !env.symbols[gid_if_a].decl_inline
	assert env.symbol_decl_count(gid_if_a) == 2
	env.symbol_decls_into(gid_if_a, mut into_buf)
	assert into_buf == [da, db]
}

fn test_w67_flow_mark_rewind_nested_huge_and_switch() {
	mut src := '
function smallLabelLeaf(cond: boolean): string {
	let x: string | number = "ok";
	if (cond) {
		x = "yes";
	}
	return x;
}

function nestedHugeAndSwitch(flag: number, mode: number): number {
	let acc: number | string | boolean = 0;
'
	for i in 0 .. 70 {
		src += '	if (flag === ${i}) { acc = ${i}; }\n'
	}
	src += '
	const pair: ["n", number] | ["s", string] = mode > 0 ? ["n", 1] : ["s", "abc"];
	const [tag, val] = pair;
	switch (tag) {
'
	for i in 0 .. 20 {
		if i == 0 {
			src += '		case "n":\n			return typeof acc === "number" ? acc + val : val;\n'
		} else {
			src += '		case "s":\n			return val.length + ${i};\n'
		}
	}
	src += '
	}
	return 0;
}

function badNarrow(flag: number): number {
	let v: string | number = 1;
'
	for i in 0 .. 68 {
		src += '	if (flag === ${i}) { v = "x${i}"; }\n'
	}
	src += '
	if (typeof v === "string") {
		return v;
	}
	return v;
}
'
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w67_flow.ts'
		path:      '/w67_flow.ts'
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
	assert res.diagnostics.len == 1, 'expected 1 TS2322 diagnostic, got: ${res.diagnostics.map('TS${it.code}:${it.message}')}'
	assert res.diagnostics[0].code == 2322
}
