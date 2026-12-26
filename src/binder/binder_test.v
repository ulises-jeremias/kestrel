module binder

import ast
import mem
import module as mod
import os
import parser

fn parse_and_bind(file_name string, src string, sk ast.ScriptKind) (ast.SourceFileData, BoundFile) {
	mut atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: file_name
		path:      '/${file_name}'
	}, src, sk, atoms, unsafe { nil })
	bf := bind_source_file(&sf, mod.CompilerOptions{})
	return sf, bf
}

fn has_diag_code(bf &BoundFile, code u32) bool {
	for d in bf.bind_diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn count_diag_code(bf &BoundFile, code u32) int {
	mut n := 0
	for d in bf.bind_diagnostics {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_declaration_merging_and_redeclaration_diagnostics() {
	// Valid merges: interface+interface, namespace+function, namespace+class, enum+enum, var+var, get+set
	valid_src := '
interface Box { a: number; }
interface Box { b: string; }

function fnMerged() {}
namespace fnMerged { export const v = 1; }

class ClsMerged {}
namespace ClsMerged { export const k = 2; }

enum Color { Red }
enum Color { Green = 1 }

var x = 1;
var x = 2;

const obj = {
	get p() { return 1; },
	set p(v: number) {}
};
'
	mut sf1, mut bf1 := parse_and_bind('valid.ts', valid_src, .ts)
	assert sf1.parse_diagnostics.len == 0
	assert bf1.bind_diagnostics.len == 0

	box_sym := bf1.lookup_local(sf1.root, 'Box')
	assert box_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(box_sym).flags & sym_interface) != 0
	assert bf1.symbol_decls(box_sym).len == 2

	fn_sym := bf1.lookup_local(sf1.root, 'fnMerged')
	assert fn_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(fn_sym).flags & (sym_function | sym_value_module)) == (sym_function | sym_value_module)

	cls_sym := bf1.lookup_local(sf1.root, 'ClsMerged')
	assert cls_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(cls_sym).flags & (sym_class | sym_value_module)) == (sym_class | sym_value_module)
	assert bf1.lookup_export(cls_sym, 'prototype') != mem.nil_symbol_id

	color_sym := bf1.lookup_local(sf1.root, 'Color')
	assert color_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(color_sym).flags & sym_regular_enum) != 0
	assert bf1.lookup_export(color_sym, 'Red') != mem.nil_symbol_id
	assert bf1.lookup_export(color_sym, 'Green') != mem.nil_symbol_id

	x_sym := bf1.lookup_local(sf1.root, 'x')
	assert x_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(x_sym).flags & sym_function_scoped_variable) != 0
	assert bf1.symbol_decls(x_sym).len == 2

	bf1.free()
	sf1.free()

	// Invalid redeclarations: TS2451, TS2300, TS2567, TS2528
	err_src := '
let a = 1;
let a = 2;
const b = 1;
var b = 2;
enum E { A }
class E {}
type T = number;
type T = string;
'
	mut sf2, mut bf2 := parse_and_bind('errs.ts', err_src, .ts)
	assert count_diag_code(&bf2, 2451) >= 2 // let a / const b
	assert count_diag_code(&bf2, 2567) >= 2 // enum E + class E
	assert count_diag_code(&bf2, 2300) >= 2 // type T
	bf2.free()
	sf2.free()

	// Multiple default exports: TS2528 with related info TS2752/TS2753
	def_src := '
export default class C1 {}
export default class C2 {}
'
	mut sf3, mut bf3 := parse_and_bind('def.ts', def_src, .ts)
	assert count_diag_code(&bf3, 2528) >= 2
	mut has_related := false
	for d in bf3.bind_diagnostics {
		if d.code == 2528 && d.related.len > 0 {
			has_related = true
		}
	}
	assert has_related
	bf3.free()
	sf3.free()

	def_src2 := '
export default 1;
export default 2;
'
	mut sf4, mut bf4 := parse_and_bind('def2.ts', def_src2, .ts)
	assert count_diag_code(&bf4, 2528) >= 2
	bf4.free()
	sf4.free()
}

fn test_hoisting_block_scoping_destructuring_and_private_names() {
	src := '
function outer(p: number, { a, b: [c, ...rest] }: { a: number; b: string[] }) {
	var hoisted = 1;
	{
		let blockOnly = 2;
		using res = getRes();
		await using ares = getAsyncRes();
		var hoisted = 3;
	}
	try {
		throw new Error("x");
	} catch (err) {
		const msg = err;
	}
	return hoisted;
}

class Secret {
	#val = 10;
	constructor(public id: number, private tag?: string) {}
	getVal() { return this.#val; }
}
'
	mut sf, mut bf := parse_and_bind('scopes.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	stmts := sf.statement_nodes()
	fn_node := stmts[0]
	cls_node := stmts[1]

	// var hoisted goes to function locals; let/using/await using go to block locals
	assert bf.lookup_local(fn_node, 'hoisted') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'a') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'c') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'rest') != mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'blockOnly') == mem.nil_symbol_id

	// Parameter properties go onto class members
	cls_sym := bf.symbol_of(cls_node)
	assert cls_sym != mem.nil_symbol_id
	id_sym := bf.lookup_member(cls_sym, 'id')
	tag_sym := bf.lookup_member(cls_sym, 'tag')
	assert id_sym != mem.nil_symbol_id
	assert tag_sym != mem.nil_symbol_id
	assert (bf.get_symbol(tag_sym).flags & sym_optional) != 0

	// Private #val is mangled with containing class symbol id
	priv_name := get_symbol_name_for_private_identifier(cls_sym, '#val')
	priv_sym := bf.lookup_member(cls_sym, priv_name)
	assert priv_sym != mem.nil_symbol_id
	assert bf.symbol_display_name(priv_sym) == '#val'

	bf.free()
	sf.free()
}

fn test_exports_ambient_modules_and_global_augmentation() {
	src := '
export const exportedVal = 42;
export function exportedFn() {}
export type ExportedType = string;
declare module "custom/*" {
	export const x: number;
}
declare global {
	interface Window { myApp: boolean; }
}
'
	mut sf, mut bf := parse_and_bind('mod.d.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.is_external_module()
	assert bf.symbol != mem.nil_symbol_id

	// Exported declaration gets both local (sym_export_value) and export symbol
	exp_val_local := bf.lookup_local(sf.root, 'exportedVal')
	assert exp_val_local != mem.nil_symbol_id
	assert (bf.get_symbol(exp_val_local).flags & sym_export_value) != 0
	exp_val_export := bf.get_symbol(exp_val_local).export_symbol
	assert exp_val_export != mem.nil_symbol_id
	assert (bf.get_symbol(exp_val_export).flags & sym_block_scoped_variable) != 0

	// Ambient module augmentation tracked in BoundFile
	assert bf.module_augmentations.len == 2

	bf.free()
	sf.free()

	// Script ambient module & wildcard pattern
	script_src := '
declare module "my-pkg" {
	export const v: number;
}
declare module "*.css" {
	const styles: Record<string, string>;
	export default styles;
}
'
	mut sf2, mut bf2 := parse_and_bind('ambient.d.ts', script_src, .ts)
	assert !bf2.is_external_module()
	assert bf2.ambient_modules.len == 2
	assert bf2.pattern_ambient_modules.len == 1
	assert bf2.pattern_ambient_modules[0].pattern.text == '*.css'
	assert bf2.pattern_ambient_modules[0].pattern.star_index == 0
	assert bf2.pattern_ambient_modules[0].pattern.matches('styles.css')

	bf2.free()
	sf2.free()
}

fn test_commonjs_and_jsdoc_bindings() {
	js_src := '
const dep = require("./dep");
/**
 * @typedef {{ id: number }} User
 * @callback OnDone
 * @import { Helper } from "./helper"
 * @throws {TypeError}
 */
function run(x) {
	return x;
}
run.version = 1;
exports.run = run;
Object.defineProperty(exports, "extra", { value: 2 });
void (module.exports = { run });
'
	mut sf, mut bf := parse_and_bind('index.js', js_src, .js)
	assert sf.parse_diagnostics.len == 0
	assert bf.is_external_or_commonjs_module()
	assert bf.common_js_module_indicator != mem.nil_node_id
	assert bf.has_expando_assignments
	assert bf.js_doc_throws.len == 1

	// require(...) creates an alias symbol
	dep_sym := bf.lookup_local(sf.root, 'dep')
	assert dep_sym != mem.nil_symbol_id
	assert (bf.get_symbol(dep_sym).flags & sym_alias) != 0

	// module and exports variables declared
	mod_sym := bf.lookup_local(sf.root, 'module')
	assert mod_sym != mem.nil_symbol_id
	assert (bf.get_symbol(mod_sym).flags & sym_module_exports) != 0
	assert bf.lookup_member(mod_sym, 'exports') != mem.nil_symbol_id
	assert bf.lookup_local(sf.root, 'exports') != mem.nil_symbol_id

	// @import { Helper } bound as alias
	helper_sym := bf.lookup_local(sf.root, 'Helper')
	assert helper_sym != mem.nil_symbol_id
	assert (bf.get_symbol(helper_sym).flags & sym_alias) != 0

	// @typedef User & @callback OnDone bound as type aliases & exported on CJS module
	user_sym := bf.lookup_local(sf.root, 'User')
	assert user_sym != mem.nil_symbol_id
	user_exp := bf.get_symbol(user_sym).export_symbol
	assert user_exp != mem.nil_symbol_id
	assert (bf.get_symbol(user_exp).flags & sym_type_alias) != 0
	assert bf.lookup_export(bf.symbol, 'OnDone') != mem.nil_symbol_id

	// Expando run.version bound onto run symbol exports
	run_sym := bf.lookup_local(sf.root, 'run')
	assert run_sym != mem.nil_symbol_id
	assert bf.lookup_export(run_sym, 'version') != mem.nil_symbol_id

	// exports.run, Object.defineProperty(exports, "extra", ...), and module.exports = ...
	assert bf.lookup_export(bf.symbol, 'run') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'extra') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, internal_symbol_name_export_equals) != mem.nil_symbol_id

	bf.free()
	sf.free()
}

fn test_control_flow_graph_and_narrowing() {
	src := '
function cfa(x: string | number | null, arr: string[]) {
	if (typeof x === "string") {
		arr.push(x);
		return x.length;
	} else if (x ?? false) {
		arr[0] = "ok";
	}
	for (let i = 0; i < 2; i++) {
		if (i === 1) break;
	}
	try {
		x = "reset";
	} catch (e) {
		x = null;
	} finally {
		void x;
	}
	switch (x) {
		case "reset":
			return 1;
		default:
			return 0;
	}
	const dead = 1;
}
'
	mut sf, mut bf := parse_and_bind('cfa.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.flow_count > 0

	mut has_start := false
	mut has_branch := false
	mut has_loop := false
	mut has_assign := false
	mut has_cond := false
	mut has_switch := false
	mut has_array_mut := false
	mut has_reduce := false
	mut has_unreachable := false

	for i in 1 .. bf.flows.nodes.len {
		f := bf.flows.nodes[i]
		if (f.flags & flow_start) != 0 {
			has_start = true
		}
		if (f.flags & flow_branch_label) != 0 {
			has_branch = true
		}
		if (f.flags & flow_loop_label) != 0 {
			has_loop = true
		}
		if (f.flags & flow_assignment) != 0 {
			has_assign = true
		}
		if (f.flags & flow_condition) != 0 {
			has_cond = true
		}
		if (f.flags & flow_switch_clause) != 0 {
			has_switch = true
		}
		if (f.flags & flow_array_mutation) != 0 {
			has_array_mut = true
		}
		if (f.flags & flow_reduce_label) != 0 {
			has_reduce = true
		}
		if (f.flags & flow_unreachable) != 0 {
			has_unreachable = true
		}
	}

	assert has_start
	assert has_branch
	assert has_loop
	assert has_assign
	assert has_cond
	assert has_switch
	assert has_array_mut
	assert has_reduce
	assert has_unreachable

	// Verify `const dead = 1;` is marked unreachable
	stmts := sf.statement_nodes()
	fn_node := stmts[0]
	fn_body := sf.tree.body_of(fn_node)
	body_stmts := sf.tree.list_slice(sf.tree.statements_of(fn_body))
	dead_stmt := body_stmts[body_stmts.len - 1]
	assert (bf.node_flags_of(dead_stmt) & ast.nf_unreachable) != 0

	bf.free()
	sf.free()
}

fn test_name_and_reference_resolver() {
	src := '
export function helper() { return 1; }
export function caller() {
	const v = helper();
	return v;
}
'
	mut sf, mut bf := parse_and_bind('res.ts', src, .ts)
	rr := new_reference_resolver(&bf, mod.CompilerOptions{}, nil_symbol_table_id)
	stmts := sf.statement_nodes()
	caller_fn := stmts[1]
	body := sf.tree.body_of(caller_fn)
	body_stmts := sf.tree.list_slice(sf.tree.statements_of(body))
	ret_stmt := body_stmts[1]
	ret_expr := sf.tree.expression_of(ret_stmt)
	v_decl := rr.get_referenced_value_declaration(ret_expr)
	assert v_decl != mem.nil_node_id
	assert sf.kind(v_decl) == .variable_declaration

	bf.free()
	sf.free()
}

fn test_bind_source_file_into_zeroed() {
	src := '
export interface Foo { a: number; }
export function bar(x: Foo): number {
	if (x.a > 0) {
		return x.a;
	}
	return 0;
}
'
	mut sf := unsafe { &ast.SourceFileData(malloc(int(sizeof(ast.SourceFileData)))) }
	parser.parse_source_file_into(mut sf, ast.SourceFileParseOptions{
		file_name: 'm.ts'
		path:      '/m.ts'
	}, src, .ts, unsafe { nil }, unsafe { nil })
	mut bf := unsafe { &BoundFile(vcalloc(int(sizeof(BoundFile)))) }
	bind_source_file_into_zeroed(mut bf, sf, mod.CompilerOptions{})
	assert bf.sf == sf
	assert bf.bind_diagnostics.len == 0
	assert bf.lookup_symbol(bf.locals, 'Foo') != mem.nil_symbol_id
	assert bf.lookup_symbol(bf.locals, 'bar') != mem.nil_symbol_id
	assert bf.flow_count > 0

	bf.free()
	sf.free()
}

fn test_wave27_shrink_readonly_and_post_merge_cleanup() {
	mut m_empty := new_unmanaged_map_u32(16)
	m_empty.shrink_to_fit_readonly()
	assert m_empty.alloc_bytes() == 0
	assert m_empty.get_or_zero(42) == 0
	m_empty.free()

	mut m := new_unmanaged_map_u32(128)
	m.set(0, 999)
	for i in u32(1) .. u32(41) {
		m.set(i * 3, i * 10)
	}
	before_b := m.alloc_bytes()
	m.shrink_to_fit_readonly()
	assert m.alloc_bytes() < before_b
	assert m.get_or_zero(0) == 999
	for i in u32(1) .. u32(41) {
		assert m.get_or_zero(i * 3) == i * 10
	}
	m.free()

	src := '
interface BigType { a: string; b: number; }
function f(x: string | number) {
	if (typeof x === "string") {
		interface Inner { [k: string]: typeof x; }
		type T = typeof x;
		return x;
	}
	return 0;
}
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'w27.ts'
		path:      '/w27.ts'
	}, src, .ts)
	mut bf := bind_source_file(&sf, mod.CompilerOptions{})
	stmts := sf.statement_nodes()
	assert stmts.len == 2
	// Interface children should not allocate u_flow entries, while typeof x inside if-block does.
	iface_decl := stmts[0]
	assert bf.flow_of(iface_decl) == mem.nil_flow_id
	bf.free_post_merge_tables()
	// Symbol tables & locals must remain intact for NameResolver
	assert bf.lookup_symbol(bf.locals, 'BigType') != mem.nil_symbol_id
	assert bf.lookup_symbol(bf.locals, 'f') != mem.nil_symbol_id
	bf.free()
	sf.free()
}

fn test_wave29_compact_symbol_table_and_free_flows_after_check() {
	assert sizeof(SymbolTableData) <= 16

	// Verify in-place tail extension (4 -> 8) & tail rewind on 8 -> overflow promotion
	mut pool := new_symbol_table_pool_ex(4, 16, true)
	t1 := pool.alloc(0)
	for i in 1 .. 9 {
		pool.set(t1, mem.AtomId(i), mem.SymbolId(i + 10))
	}
	// Growing 0->4->8 in-place at arena tail must occupy exactly 8 arena slots (not 4+8=12)
	assert pool.arena_keys.len == 8
	assert !pool.has_large_table(t1)
	// Promoting t1 from 8 -> 9 at arena tail must rewind the 8 dead arena slots
	pool.add(t1, mem.AtomId(9), mem.SymbolId(19))
	assert pool.has_large_table(t1)
	assert pool.arena_keys.len == 0
	assert pool.arena_vals.len == 0
	assert pool.len(t1) == 9
	for i in 1 .. 10 {
		assert pool.get(t1, mem.AtomId(i)) == mem.SymbolId(i + 10)
	}
	pool.freeze()
	assert pool.overflow.len == 1
	assert pool.overflow[0].u_keys.cap == 9
	pool.free()

	// Verify legacy non-use_small SymbolTablePool path via legacy_overflow
	mut lpool := new_symbol_table_pool(4)
	lt := lpool.alloc(4)
	for i in 1 .. 12 {
		lpool.set(lt, mem.AtomId(i), mem.SymbolId(i + 50))
	}
	lpool.add(lt, mem.AtomId(5), mem.SymbolId(999))
	assert lpool.len(lt) == 11
	assert lpool.get(lt, mem.AtomId(5)) == mem.SymbolId(55)
	assert lpool.keys(lt).len == 11
	assert lpool.values(lt).len == 11
	assert lpool.has_large_table(lt)
	lpool.each_entry(lt, fn (a mem.AtomId, s mem.SymbolId) {
		assert u32(s) == u32(a) + 50
	})
	lpool.free()

	// Verify BoundFile.free_flows_after_check() + subsequent free() is leak-free & ASAN/-race safe
	src := '
export function cfaCheck(x: string | number | null) {
	if (typeof x === "string") {
		return x.length;
	}
	let y = 1;
	y = 2;
}
'
	mut sf, mut bf := parse_and_bind('w29_flows.ts', src, .ts)
	assert bf.flow_count > 0
	stmts := sf.statement_nodes()
	fn_node := stmts[0]
	assert bf.end_flow_of(fn_node) != mem.nil_flow_id
	assert (bf.node_flags_of(fn_node) & ast.nf_has_implicit_return) != 0

	bf.free_flows_after_check()
	assert bf.flow_count == 0
	assert bf.flows.nodes.len == 0
	assert bf.flows.list_buf.len == 0
	assert bf.end_flow_of(fn_node) == mem.nil_flow_id
	assert bf.get_flow(mem.FlowId(1)).flags == flow_none
	// Symbols and symbol tables remain valid after free_flows_after_check()
	assert bf.lookup_symbol(bf.locals, 'cfaCheck') != mem.nil_symbol_id
	// Calling free_flows_after_check() again and then free() must not double-free
	bf.free_flows_after_check()
	bf.free()
	sf.free()
}

fn test_wave31_export_equals_namespace_reexport_augmentation_binding() {
	fastify_src := '
import { FastifyInstance } from "./types/instance";
declare namespace fastify {
	export type { FastifyInstance };
}
declare function fastify(): FastifyInstance;
export = fastify;
'
	mut sf1, mut bf1 := parse_and_bind('fastify.d.ts', fastify_src, .ts)
	assert sf1.parse_diagnostics.len == 0
	assert bf1.is_external_module()
	assert bf1.symbol != mem.nil_symbol_id

	eq_sym := bf1.lookup_export(bf1.symbol, internal_symbol_name_export_equals)
	assert eq_sym != mem.nil_symbol_id
	ns_local := bf1.lookup_local(sf1.root, 'fastify')
	assert ns_local != mem.nil_symbol_id
	assert (bf1.get_symbol(ns_local).flags & (sym_function | sym_value_module)) != 0
	reexp_fi := bf1.lookup_export(ns_local, 'FastifyInstance')
	assert reexp_fi != mem.nil_symbol_id
	assert (bf1.get_symbol(reexp_fi).flags & sym_alias) != 0
	imp_fi := bf1.lookup_local(sf1.root, 'FastifyInstance')
	assert imp_fi != mem.nil_symbol_id
	assert imp_fi != reexp_fi

	aug_src := '
import * as fastify from "fastify";
declare module "fastify" {
	interface FastifyInstance { websocketServer: number; }
}
export {};
'
	mut sf2, mut bf2 := parse_and_bind('ws.d.ts', aug_src, .ts)
	assert sf2.parse_diagnostics.len == 0
	assert bf2.module_augmentations.len == 1
	aug_sym := bf2.symbol_of(bf2.module_augmentations[0])
	assert aug_sym != mem.nil_symbol_id
	assert bf2.lookup_export(aug_sym, 'FastifyInstance') != mem.nil_symbol_id

	bf2.free()
	sf2.free()
	bf1.free()
	sf1.free()
}

fn test_wave32_assignments_order_and_zero_module_export_alloc() {
	src := '
export const a = 1;
export const b = 2;
export { a as aAlias, b as bAlias };
let x = 0;
x = 1;
x += 2;
x++;
'
	mut sf, mut bf := parse_and_bind('w32_assign.ts', src, .ts)
	assert bf.module_export_symbols.len == 0
	assert bf.module_export_symbols.cap == 0
	assert bf.assignments.len >= 4
	for i in 1 .. bf.assignments.len {
		assert bf.assignments[i].pos >= bf.assignments[i - 1].pos
	}
	bf.free_post_merge_tables()
	bf.free_flows_after_check()
	bf.free()
	sf.free()
}

fn test_wave33_noalloc_readers_and_closure_condition_flows() {
	src := '
export function outer(flag: boolean) {
	let captured: string | null = flag ? "ok" : null;
	const arrow = (localParam: number | string) => {
		if (typeof localParam === "string") {
			return localParam.length + (captured ? captured.length : 0);
		}
		if (captured !== null && flag) {
			return localParam + captured.length;
		}
		return localParam;
	};
	return arrow;
}
'
	mut sf, mut bf := parse_and_bind('w33_flow.ts', src, .ts)
	assert bf.symbols.count() > 0
	outer_sym := bf.lookup_symbol(bf.locals, 'outer')
	assert outer_sym != mem.nil_symbol_id
	assert bf.decl_count(outer_sym) == 1
	assert bf.first_decl(outer_sym) != mem.nil_node_id
	assert bf.decl_at(outer_sym, 0) == bf.first_decl(outer_sym)
	assert bf.decl_at(outer_sym, 1) == mem.nil_node_id
	assert bf.get_symbol(outer_sym).flags != sym_none

	mut cond_nodes := map[u32]int{}
	for i in 1 .. bf.flows.nodes.len {
		f := unsafe { &bf.flows.nodes[i] }
		if (f.flags & flow_condition) != 0 && f.node != mem.nil_node_id {
			cond_nodes[u32(f.node)] = cond_nodes[u32(f.node)] + 1
		}
	}
	assert cond_nodes.len >= 2
	bf.free()
	sf.free()
}

fn test_wave44_binder_fast_paths_ts_and_js() {
	// Verify contextual keyword diagnostic still fires cleanly when inline check_contextual_identifier
	// fast-path hits a keyword atom, plus JS expando calls.
	ts_src := 'export function f() { return implements; }\nfunction g() { return 1; f(); }\n'
	mut sf_ts, mut bf_ts := parse_and_bind('w44_ctx.ts', ts_src, .ts)
	assert sf_ts.parse_diagnostics.len == 0
	assert bf_ts.bind_diagnostics.any(it.code == 1214)
	bf_ts.free()
	sf_ts.free()

	js_src := 'function F() {}\nObject.defineProperty(F, "b", { value: 2 });\n'
	mut sf_js, mut bf_js := parse_and_bind('w44_js.js', js_src, .js)
	assert bf_js.has_expando_assignments
	bf_js.free()
	sf_js.free()
}

fn test_wave44b_ts_call_expression_flow_and_optional_chain() {
	src := '
class Base { constructor(x: number) {} }
class Derived extends Base {
	items: string[] = [];
	check(booleanSet: Set<string> | undefined, rest: string) {
		super(1);
		this.items.push(rest);
		if (booleanSet?.has(rest)) {
			return 1;
		}
		if (booleanSet?.has("other")) {
			return 2;
		}
		return 0;
	}
}
'
	mut sf, mut bf := parse_and_bind('w44b_call_flow.ts', src, .ts)
	mut has_arr_mut := false
	mut has_call_flow := false
	mut cond_count := 0
	for i in 1 .. bf.flows.nodes.len {
		f := unsafe { &bf.flows.nodes[i] }
		if (f.flags & flow_array_mutation) != 0 {
			has_arr_mut = true
		}
		if (f.flags & flow_call) != 0 {
			has_call_flow = true
		}
		if (f.flags & flow_condition) != 0 {
			cond_count++
		}
	}
	assert has_arr_mut
	assert has_call_flow
	assert cond_count >= 2
	// Ensure optional-chain short-circuiting produces branch labels without leaking unreachable flow.
	mut label_count := 0
	mut unreachable_count := 0
	for i in 1 .. bf.flows.nodes.len {
		f := unsafe { &bf.flows.nodes[i] }
		if (f.flags & flow_unreachable) != 0 && mem.FlowId(i) != bf.unreachable_flow {
			unreachable_count++
		}
		if (f.flags & flow_label) != 0 {
			label_count++
		}
	}
	assert label_count >= 1
	assert unreachable_count == 0
	bf.free()
	sf.free()

	mut sf_cjs, mut bf_cjs := parse_and_bind('w44b_cjs.ts', 'const mod = require("pkg");\n',
		.ts)
	assert bf_cjs.common_js_module_indicator != mem.nil_node_id
	bf_cjs.free()
	sf_cjs.free()
}

fn test_wave45_error_text_cache_window_pread() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w45_err_win_${os.getpid()}.ts')
	pad := 'export const pad_val_line_w45 = 1234567890;\n'
	src := pad.repeat(140) +
		'class W45 {\n  /* leading */ constructor() {}\n  check() {\n    /* ret */ return 42;\n  }\n}\n'
	os.write_file(tmp, src) or { panic(err) }
	defer {
		os.rm(tmp) or {}
	}

	atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp
		path:      tmp
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}

	stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
	assert stmts.len >= 2
	cls_node := stmts[stmts.len - 1]
	members := sf.tree.list_slice(sf.tree.members_of(cls_node))
	assert members.len >= 2
	ctor_node := members[0]
	meth_node := members[1]
	meth_body := fast_body_of(&sf, meth_node)
	ret_stmt := sf.tree.list_slice(sf.tree.statements_of(meth_body))[0]

	mut mem_cache := ErrorTextCache{}
	r_src_exp := get_error_range_for_node_cached(&sf, sf.root, mut mem_cache)
	r_ctor_exp := get_error_range_for_node_cached(&sf, ctor_node, mut mem_cache)
	r_ret_exp := get_error_range_for_node_cached(&sf, ret_stmt, mut mem_cache)
	mem_cache.free()

	// Release sf.text like Program.release_non_pretty_source_texts and verify bounded pread window parity.
	sf.text_len_cached = u32(src.len)
	sf.text = ''

	mut disk_cache := ErrorTextCache{}
	defer {
		disk_cache.free()
	}
	r_src_got := get_error_range_for_node_cached(&sf, sf.root, mut disk_cache)
	r_ctor_got := get_error_range_for_node_cached(&sf, ctor_node, mut disk_cache)
	r_ret_got := get_error_range_for_node_cached(&sf, ret_stmt, mut disk_cache)

	assert disk_cache.text == ''
	assert disk_cache.win_len > 0 && disk_cache.win_len <= 4096
	assert r_src_got == r_src_exp
	assert r_ctor_got == r_ctor_exp
	assert r_ret_got == r_ret_exp

	// Also verify >4KB leading comment fallback matches full-file reading cleanly.
	tmp_fb := os.join_path(os.temp_dir(), 'kestrel_w45_err_fb_${os.getpid()}.ts')
	src_fb := ('// ' + 'x'.repeat(120) + '\n').repeat(45) + 'export const ok = 1;\n'
	os.write_file(tmp_fb, src_fb) or { panic(err) }
	defer {
		os.rm(tmp_fb) or {}
	}
	mut sf_fb := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_fb
		path:      tmp_fb
	}, src_fb, .ts, atoms, unsafe { nil })
	defer {
		sf_fb.free()
	}
	mut mc2 := ErrorTextCache{}
	r_fb_exp := get_error_range_for_node_cached(&sf_fb, sf_fb.root, mut mc2)
	mc2.free()
	sf_fb.text_len_cached = u32(src_fb.len)
	sf_fb.text = ''
	mut dc2 := ErrorTextCache{}
	defer {
		dc2.free()
	}
	r_fb_got := get_error_range_for_node_cached(&sf_fb, sf_fb.root, mut dc2)
	assert r_fb_got == r_fb_exp
}
