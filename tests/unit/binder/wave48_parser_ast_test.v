module binder_test

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn test_jsdoc_cache_lifecycle_free_tree_only_and_free_ts_and_js() {
	mut atoms := mem.new_atom_table()

	// TS file without JSDoc cache entries: empty_jsdoc_cache path must free safely without VMapData struct eq.
	ts_src := 'export interface Item { id: number; }\nexport const x: Item = { id: 1 };\n'
	mut sf_ts := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'plain.ts'
		path:      '/proj/plain.ts'
	}, ts_src, .ts, atoms, unsafe { nil })
	assert sf_ts.parse_diagnostics.len == 0
	assert sf_ts.jsdoc_cache.len == 0
	sf_ts.free_post_check_leaf(false)
	assert sf_ts.jsdoc_cache.len == 0
	sf_ts.free()

	// JS file with @typedef, @import, @throws JSDoc: exercises set_jsdoc_cache + reparser + map cleanup.
	js_src := '
/** @import { Foo } from "./foo" */
/** @typedef {{ a: number }} Box */
/**
 * @param {Box} b
 * @throws {Error}
 */
export function take(b) {
	if (!b) throw new Error("bad");
	return b.a;
}
'
	mut sf_js := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'doc.js'
		path:      '/proj/doc.js'
	}, js_src, .js, atoms, unsafe { nil })
	assert sf_js.parse_diagnostics.len == 0
	assert sf_js.jsdoc_cache.len > 0

	mut bf_js := binder.bind_source_file(&sf_js, mod.CompilerOptions{})
	assert bf_js.js_doc_throws.len == 1
	assert bf_js.lookup_export(bf_js.symbol, 'take') != mem.nil_symbol_id
	bf_js.free()

	sf_js.free_post_check_leaf(false)
	assert sf_js.jsdoc_cache.len == 0
	sf_js.free()

	atoms.free()
}

fn test_bind_children_with_kind_outlined_flows_and_bound_file_freeze() {
	mut atoms := mem.new_atom_table()
	src := '
export function compute(
	a: number | null,
	{ b = 1 }: { b?: number },
	...rest: number[]
) {
	const [head = 0] = rest;
	let sum = head + b;
	const opt = a?.toFixed(2);
	const forced = opt!;
	const res = (sum > 0 && forced.length > 0) ? ++sum : sum--;
	if (res > 10) {
		return hoisted(res);
	} else {
		sum += 1;
	}
	function hoisted(v: number) { return v * 2; }
	return sum;
}
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'flows.ts'
		path:      '/proj/flows.ts'
	}, src, .ts, atoms, unsafe { nil })
	assert sf.parse_diagnostics.len == 0

	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	fn_sym := bf.lookup_export(bf.symbol, 'compute')
	assert fn_sym != mem.nil_symbol_id
	stmts := sf.statement_nodes()
	assert stmts.len == 1
	fn_node := stmts[0]
	assert bf.lookup_local(fn_node, 'a') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'b') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'rest') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'head') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'opt') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'forced') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'hoisted') != mem.nil_symbol_id
	assert bf.flow_count > 10

	bf.free()
	sf.free()
	atoms.free()
}

fn test_declare_symbol_ex_across_module_class_and_interface() {
	mut atoms := mem.new_atom_table()
	src := '
export module M {
	export interface I { x: number; }
	export class C implements I { x = 1; m() { return this.x; } }
}
export namespace M {
	export const y = 2;
}
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'decls.ts'
		path:      '/proj/decls.ts'
	}, src, .ts, atoms, unsafe { nil })
	assert sf.parse_diagnostics.len == 0
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	m_sym := bf.lookup_export(bf.symbol, 'M')
	assert m_sym != mem.nil_symbol_id
	assert bf.decl_count(m_sym) == 2
	assert bf.lookup_export(m_sym, 'I') != mem.nil_symbol_id
	assert bf.lookup_export(m_sym, 'C') != mem.nil_symbol_id
	assert bf.lookup_export(m_sym, 'y') != mem.nil_symbol_id
	bf.free()
	sf.free()
	atoms.free()
}
