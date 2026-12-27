module mem_diag_fs

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser
import src.scanner

fn test_wave49_scanner_scan_other_loop_and_dispatch() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	src := '#!/usr/bin/env node\n// cmt\nfoo /* block */ .bar?.5 >>> 1 << 2;\n'
	mut sc := scanner.new_scanner(src, ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
		atoms)
	defer {
		sc.free()
	}
	mut kinds := []ast.SyntaxKind{}
	for {
		k := sc.scan()
		kinds << k
		if k == .end_of_file {
			break
		}
	}
	assert kinds == [
		ast.SyntaxKind.identifier, // foo
		.dot_token,
		.identifier, // bar
		.question_token,
		.numeric_literal, // .5
		.greater_than_greater_than_greater_than_token,
		.numeric_literal, // 1
		.less_than_less_than_token,
		.numeric_literal, // 2
		.semicolon_token,
		.end_of_file,
	]

	// Also verify skip_trivia = false hits scan_other trivia branches cleanly
	mut sc_tr := scanner.new_scanner('  /*a*/\nfoo', ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
		atoms)
	sc_tr.skip_trivia = false
	defer {
		sc_tr.free()
	}
	assert sc_tr.scan() == .whitespace_trivia
	assert sc_tr.scan() == .multi_line_comment_trivia
	assert sc_tr.scan() == .new_line_trivia
	assert sc_tr.scan() == .identifier
	assert sc_tr.scan() == .end_of_file
}

fn test_wave49_parser_outlined_types_and_missing_nodes() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	ts := '
		type A = { readonly x: number; y?: string };
		type B<T> = { readonly [K in keyof T as string]-?: T[K][] };
		type C = [head: string, ...tail?: number[]];
		type D = typeof import("./mod").default<string>;
		type E<T extends string> = `prefix_\${T}`;
		type F = ;
	'
	opts := ast.SourceFileParseOptions{
		file_name: 'types_w49.ts'
		path:      'types_w49.ts'
	}
	mut sf := parser.parse_source_file_with(opts, ts, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	assert sf.node_count > 30
	assert sf.parse_diagnostics.len > 0

	mut bf := binder.BoundFile{}
	cached := binder.init_binder_atoms(atoms)
	binder.bind_source_file_with_atoms_into(mut bf, &sf, mod.CompilerOptions{}, atoms,
		cached)
	defer {
		bf.free()
	}
	assert bf.symbol_count > 0
}

fn test_wave49_binder_flow_presizing_unmanaged_map_and_js_container() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	cached := binder.init_binder_atoms(atoms)

	// 1. UnmanagedMapU32 across <=32, 64..2048, and >2048 capacities + key 0 + set_returning_inserted
	mut um := binder.new_unmanaged_map_u32(8)
	defer {
		um.free()
	}
	assert um.set_returning_inserted(0, 42)
	assert !um.set_returning_inserted(0, 99)
	assert um.get_or_zero(0) == 99
	for i in u32(1) .. u32(2500) {
		assert um.set_returning_inserted(i * 4, i * 10)
	}
	for i in u32(1) .. u32(2500) {
		assert um.get_or_zero(i * 4) == i * 10
	}
	um.set(4, 777)
	assert um.get_or_zero(4) == 777

	// 2. Bind TS file with decorators, JSDoc, identifiers, loops, and flows
	mut ts_code := 'function dec(_t: any) {}\n@dec\nexport class Box {\n\t/** doc */\n\tval: number = 1;\n\tcompute(arr: number[]): number {\n\t\tlet acc = this.val;\n\t\tfor (const x of arr) {\n'
	for i in 0 .. 40 {
		ts_code += '\t\t\tconst v${i} = acc + x + ${i};\n\t\t\tacc = v${i};\n'
	}
	ts_code += '\t\t}\n\t\treturn acc;\n\t}\n}\n'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'box.ts'
		path:      'box.ts'
	}, ts_code, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	mut bf := binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, &sf, mod.CompilerOptions{}, atoms,
		cached)
	defer {
		bf.free()
	}
	assert bf.u_flow.count() > 80
	bf.freeze()
	assert bf.u_flow.count() > 80

	// 3. Bind JS file with CommonJS module.exports & @typedef (bind_container_js_source_post)
	js_code := '/** @typedef {{ id: number }} Item */\nconst x = 1;\nmodule.exports = { x };\n'
	mut js_sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'cjs.js'
		path:      'cjs.js'
	}, js_code, .js, atoms, unsafe { nil })
	defer {
		js_sf.free()
	}
	mut js_bf := binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut js_bf, &js_sf, mod.CompilerOptions{
		allow_js: .ts_true
	}, atoms, cached)
	defer {
		js_bf.free()
	}
	assert js_bf.locals_of(js_sf.root) != binder.nil_symbol_table_id
}
