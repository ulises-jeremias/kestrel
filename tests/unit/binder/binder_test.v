module binder_test

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn test_frozen_source_file_immutability_and_parallel_determinism() {
	mut atoms := mem.new_atom_table()
	sources := [
		'export const a = 1; export function fa(x: number) { if (x > 0) return x; return 0; }',
		'export class C { #p = 1; m() { return this.#p; } } export namespace C { export const tag = "c"; }',
		'interface I { a: number; } interface I { b: string; } let x = 1; let x = 2;',
		'const m = require("./m"); /** @typedef {string} S */ exports.v = m;',
		'export type Infer<T> = T extends Array<infer U> ? U : never; export type Map<T> = { [K in keyof T]: T[K] };',
		'export function assertStr(v: unknown): asserts v is string { if (typeof v !== "string") throw new Error("e"); }',
		'export const f = (a: number | null) => { const y = a?.toString(); return y ?? "none"; };',
		'export enum E { A = 1, B = 2 } export const enum CE { X = 0 }',
	]
	kinds := [ast.ScriptKind.ts, .ts, .ts, .js, .ts, .ts, .ts, .ts]
	names := ['a.ts', 'b.ts', 'c.ts', 'd.js', 'e.ts', 'f.ts', 'g.ts', 'h.ts']

	mut parsed := []ast.SourceFileData{cap: sources.len}
	for i in 0 .. sources.len {
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: names[i]
			path:      '/proj/${names[i]}'
		}, sources[i], kinds[i], atoms, unsafe { nil })
		assert sf.is_frozen()
		parsed << sf
	}

	mut ptrs := []&ast.SourceFileData{cap: parsed.len}
	for i in 0 .. parsed.len {
		ptrs << unsafe { &parsed[i] }
	}

	opts := mod.CompilerOptions{}
	mut serial := binder.bind_source_files_parallel(ptrs, opts, 1)
	mut parallel := binder.bind_source_files_parallel(ptrs, opts, 8)

	assert serial.len == parallel.len
	for i in 0 .. serial.len {
		assert serial[i].symbol_count == parallel[i].symbol_count
		assert serial[i].flow_count == parallel[i].flow_count
		assert serial[i].bind_diagnostics.len == parallel[i].bind_diagnostics.len
		for j in 0 .. serial[i].bind_diagnostics.len {
			assert serial[i].bind_diagnostics[j].code == parallel[i].bind_diagnostics[j].code
			assert serial[i].bind_diagnostics[j].start == parallel[i].bind_diagnostics[j].start
		}
		assert parsed[i].is_frozen()
	}

	// Verify file c.ts produced TS2451 for duplicate `let x`
	assert parallel[2].bind_diagnostics.len == 2
	assert parallel[2].bind_diagnostics[0].code == 2451
	assert parallel[2].bind_diagnostics[1].code == 2451

	for i in 0 .. serial.len {
		serial[i].free()
		parallel[i].free()
	}
	for i in 0 .. parsed.len {
		parsed[i].free()
	}
	atoms.free()
}

fn test_strict_mode_and_switch_exhaustiveness_flow() {
	src := '
"use strict";
function f(eval: number) {
	delete eval;
	with ({}) {}
	lbl: const k = 1;
	return k;
}
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'strict.ts'
		path:      '/strict.ts'
	}, src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})

	mut codes := []u32{}
	for d in bf.bind_diagnostics {
		codes << d.code
	}
	assert 1100 in codes || 1215 in codes // eval parameter in strict mode
	assert 1102 in codes // delete on identifier in strict mode
	assert 1101 in codes // with statement in strict mode
	assert 1344 in codes // label on declaration

	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_imports_exports_global_umd_and_errors() {
	dts_src := '
import def, * as ns from "./ns";
import { a, b as c } from "./ab";
import eq = require("./eq");
export { a, c as d };
export * from "./star";
export * as starNs from "./star2";
export as namespace MyGlobalLib;
export declare module "bad" { export const x: number; }
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'umd.d.ts'
		path:      '/umd.d.ts'
	}, dts_src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})

	assert bf.is_external_module()
	assert bf.global_exports != binder.nil_symbol_table_id
	assert bf.lookup_symbol(bf.global_exports, 'MyGlobalLib') != mem.nil_symbol_id
	assert bf.lookup_local(sf.root, 'def') != mem.nil_symbol_id
	assert bf.lookup_local(sf.root, 'ns') != mem.nil_symbol_id
	assert bf.lookup_local(sf.root, 'a') != mem.nil_symbol_id
	assert bf.lookup_local(sf.root, 'c') != mem.nil_symbol_id
	assert bf.lookup_local(sf.root, 'eq') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'd') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'starNs') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, binder.internal_symbol_name_export_star) != mem.nil_symbol_id

	mut codes := []u32{}
	for d in bf.bind_diagnostics {
		codes << d.code
	}
	assert 2668 in codes // export modifier on ambient module

	bf.free()
	mut sf_mut := sf
	sf_mut.free()

	// Script ambient file: multiple '*' in pattern triggers TS5061
	pat_sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'badpat.d.ts'
		path:      '/badpat.d.ts'
	}, 'declare module "a*b*c" { export const y: number; }', .ts)
	mut pat_bf := binder.bind_source_file(&pat_sf, mod.CompilerOptions{})
	mut pat_codes := []u32{}
	for d in pat_bf.bind_diagnostics {
		pat_codes << d.code
	}
	assert 5061 in pat_codes
	pat_bf.free()
	mut pat_sf_mut := pat_sf
	pat_sf_mut.free()
}

fn test_cfa_optional_chain_iife_assertion_and_containers() {
	src := '
function assertIsStr(x: unknown): asserts x is string {
	if (typeof x !== "string") throw new Error("not str");
}

function complexCfa(obj: { a?: { b?: string } } | null, x: unknown) {
	assertIsStr(x);
	const val = obj?.a?.b;
	let y: number | undefined;
	(() => {
		y = 123;
	})();
	do {
		if (!val) continue;
	} while (false);
	outer: for (const item of ["a", "b"]) {
		if (item === "a") break outer;
	}
	if (y ?? false) {
		y = 456;
	}
	return (y ?? 0) + val.length;
}

function implicitRet(x: number) {
	if (x > 0) return x;
}
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'complex_cfa.ts'
		path:      '/complex_cfa.ts'
	}, src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	mut has_call_flow := false
	mut has_non_nullish := false
	mut all_have_container := true
	for i in 1 .. bf.flows.nodes.len {
		f := bf.flows.nodes[i]
		if (f.flags & binder.flow_call) != 0 {
			has_call_flow = true
		}
		if (f.flags & binder.flow_non_nullish) != 0 {
			has_non_nullish = true
		}
		if (f.flags & binder.flow_unreachable) == 0 && f.flow_container == mem.nil_node_id {
			all_have_container = false
		}
	}
	assert has_call_flow
	assert has_non_nullish
	assert all_have_container

	// Verify end_flow_of & implicit/explicit return flags
	stmts := sf.statement_nodes()
	fn_node := stmts[1]
	assert bf.end_flow_of(fn_node) == mem.nil_flow_id
	assert (bf.node_flags_of(fn_node) & ast.nf_has_implicit_return) == 0

	fn_implicit := stmts[2]
	assert bf.end_flow_of(fn_implicit) != mem.nil_flow_id
	assert (bf.node_flags_of(fn_implicit) & ast.nf_has_implicit_return) != 0
	assert (bf.node_flags_of(fn_implicit) & ast.nf_has_explicit_return) != 0

	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_reserved_private_constructor_and_static_prototype_errors() {
	src := '
namespace Bad {
	export const prototype = 1;
}
class Bad {
	#constructor() {}
}
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'bad_cls.ts'
		path:      '/bad_cls.ts'
	}, src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	mut codes := []u32{}
	for d in bf.bind_diagnostics {
		codes << d.code
	}
	assert 2300 in codes // Duplicate identifier 'prototype'
	assert 18012 in codes // '#constructor' is a reserved word

	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_nested_namespace_implicit_export_in_class_and_module() {
	src := '
class Shape {
	id: number = 0;
}
namespace Shape.Utils {
	export function convert(): Shape { return new Shape(); }
}
namespace A.B.C {
	export const z = 1;
}
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'nested_ns.ts'
		path:      '/nested_ns.ts'
	}, src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})

	shape_sym := bf.lookup_local(sf.root, 'Shape')
	assert shape_sym != mem.nil_symbol_id
	utils_sym := bf.lookup_export(shape_sym, 'Utils')
	assert utils_sym != mem.nil_symbol_id
	assert bf.lookup_local(sf.root, 'Utils') == mem.nil_symbol_id
	assert bf.lookup_export(utils_sym, 'convert') != mem.nil_symbol_id

	a_sym := bf.lookup_local(sf.root, 'A')
	assert a_sym != mem.nil_symbol_id
	b_sym := bf.lookup_export(a_sym, 'B')
	assert b_sym != mem.nil_symbol_id
	c_sym := bf.lookup_export(b_sym, 'C')
	assert c_sym != mem.nil_symbol_id
	assert bf.lookup_export(c_sym, 'z') != mem.nil_symbol_id

	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_strict_mode_future_reserved_and_arguments_eval_diagnostics() {
	src1 := '
interface IArguments {
	fn(i: number, ...arguments: any[]): void;
	(arguments: number): void;
}
export {}
'
	sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ctx_args.ts'
		path:      '/ctx_args.ts'
	}, src1, .ts)
	assert sf1.parse_diagnostics.len == 0
	mut bf1 := binder.bind_source_file(&sf1, mod.CompilerOptions{})
	mut codes1 := []u32{}
	for d in bf1.bind_diagnostics {
		codes1 << d.code
	}
	assert 1215 in codes1 // arguments parameter in module

	src2 := '
export const x = 1;
const y = await;
'
	sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'ctx_await.ts'
		path:      '/ctx_await.ts'
	}, src2, .ts)
	assert sf2.parse_diagnostics.len == 0
	mut bf2 := binder.bind_source_file(&sf2, mod.CompilerOptions{})
	mut codes2 := []u32{}
	for d in bf2.bind_diagnostics {
		codes2 << d.code
	}
	assert 1262 in codes2 // await at top-level of module

	bf1.free()
	bf2.free()
	mut sf1_mut := sf1
	mut sf2_mut := sf2
	sf1_mut.free()
	sf2_mut.free()
}

fn test_always_strict_false_non_strict_and_explicit_strict_scopes() {
	src := '
interface IArgs {
	(i: number, ...arguments: any[]): void;
	new (arguments: number): void;
	foo(arguments: number): void;
}
function sloppyFn(arguments: number) {
	delete arguments;
	with ({}) {}
	return arguments;
}
function strictBodyFn() {
	"use strict";
	return function inner(arguments: number) {
		with ({}) {}
		return arguments;
	};
}
class StrictClass {
	m(arguments: number) {
		return arguments;
	}
}
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'sloppy.ts'
		path:      '/sloppy.ts'
	}, src, .ts)

	// With always_strict: false, sloppy top-level / interface / sloppyFn omit TS1100/TS1101/TS1102,
	// while function with "use strict" prologue and class method still emit strict errors.
	non_strict_opts := mod.CompilerOptions{
		always_strict: .ts_false
	}
	mut bf_sloppy := binder.bind_source_file(&sf, non_strict_opts)
	mut codes_sloppy := []u32{}
	for d in bf_sloppy.bind_diagnostics {
		codes_sloppy << d.code
	}
	// Only strictBodyFn (1100 arguments, 1101 with) and StrictClass (1210 arguments) report errors
	assert bf_sloppy.bind_diagnostics.len == 3
	assert 1100 in codes_sloppy
	assert 1101 in codes_sloppy
	assert 1210 in codes_sloppy
	assert 1102 !in codes_sloppy

	// With default always_strict (.unknown / .ts_true), interface members & sloppyFn also report strict errors
	mut bf_strict := binder.bind_source_file(&sf, mod.CompilerOptions{})
	assert bf_strict.bind_diagnostics.len == 9

	bf_sloppy.free()
	bf_strict.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_nested_global_in_ambient_module_and_module_augmentations() {
	// 1. Bare `global { ... }` nested inside ambient module declarations (`@types/node` pattern)
	node_dts := '
declare module "node:buffer" {
	import { BinaryLike } from "node:crypto";
	export type WithImplicit = BinaryLike;
	global {
		namespace NodeJS {
			export { BufferEncoding };
		}
		type BufferEncoding = "utf8" | "ascii";
		interface Buffer {
			length: number;
		}
		var Buffer: { new (str: string): Buffer };
	}
}
declare module "node:module" {
	export class Module {}
	global {
		var __dirname: string;
		var require: (id: string) => any;
	}
}
declare module "pkg-with-namespace-global" {
	namespace global {
		export const notGlobalAug: number;
	}
}
'
	sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'node_like.d.ts'
		path:      '/node_like.d.ts'
	}, node_dts, .ts)
	assert sf1.parse_diagnostics.len == 0
	mut bf1 := binder.bind_source_file(&sf1, mod.CompilerOptions{})
	assert bf1.bind_diagnostics.len == 0
	assert !bf1.is_external_module()
	assert bf1.ambient_modules.len == 3
	assert bf1.module_augmentations.len == 2

	mut found_buffer := false
	mut found_dirname := false
	for aug_node in bf1.module_augmentations {
		assert binder.is_global_scope_augmentation(&sf1, aug_node)
		gs := bf1.symbol_of(aug_node)
		assert gs != mem.nil_symbol_id
		assert bf1.symbol_name(gs) == binder.internal_symbol_name_global
		if bf1.lookup_export(gs, 'Buffer') != mem.nil_symbol_id {
			found_buffer = true
			assert bf1.lookup_export(gs, 'BufferEncoding') != mem.nil_symbol_id
			assert bf1.lookup_export(gs, 'NodeJS') != mem.nil_symbol_id
		}
		if bf1.lookup_export(gs, '__dirname') != mem.nil_symbol_id {
			found_dirname = true
			assert bf1.lookup_export(gs, 'require') != mem.nil_symbol_id
		}
	}
	assert found_buffer
	assert found_dirname

	// `namespace global` must NOT be treated as a global scope augmentation
	pkg_sym := bf1.ambient_modules[2].symbol
	pkg_global := bf1.lookup_local(bf1.ambient_modules[2].node, 'global')
	pkg_global_exp := bf1.lookup_export(pkg_sym, 'global')
	assert pkg_sym != mem.nil_symbol_id
	assert pkg_global != mem.nil_symbol_id
	assert pkg_global_exp != mem.nil_symbol_id
	assert bf1.symbol_name(pkg_global) == 'global'
	assert bf1.get_symbol(pkg_global).export_symbol == pkg_global_exp
	assert bf1.lookup_export(pkg_global_exp, 'notGlobalAug') != mem.nil_symbol_id

	// 2. `@types/express` UMD pattern: `export = e; declare namespace e`
	express_dts := '
import * as core from "express-serve-static-core";
declare function e(): core.Express;
declare namespace e {
	export type Request = core.Request;
	export interface Application {}
}
export = e;
'
	sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'express.d.ts'
		path:      '/express.d.ts'
	}, express_dts, .ts)
	assert sf2.parse_diagnostics.len == 0
	mut bf2 := binder.bind_source_file(&sf2, mod.CompilerOptions{})
	assert bf2.bind_diagnostics.len == 0
	assert bf2.is_external_module()
	eq_sym := bf2.lookup_export(bf2.symbol, 'export=')
	e_sym := bf2.lookup_local(sf2.root, 'e')
	assert eq_sym != mem.nil_symbol_id
	assert (bf2.get_symbol(eq_sym).flags & binder.sym_alias) != 0
	assert e_sym != mem.nil_symbol_id
	assert (bf2.get_symbol(e_sym).flags & (binder.sym_function | binder.sym_namespace_module)) != 0
	assert bf2.lookup_export(e_sym, 'Request') != mem.nil_symbol_id
	assert bf2.lookup_export(e_sym, 'Application') != mem.nil_symbol_id

	bf1.free()
	bf2.free()
	mut sf1_mut := sf1
	mut sf2_mut := sf2
	sf1_mut.free()
	sf2_mut.free()
}

fn test_unmanaged_map_and_symbol_table_promotion_lifecycle() {
	// 1. UnmanagedMapU32: key 0 sentinel, set_if_absent, clear_val, collisions, rehash, free
	mut um := binder.new_unmanaged_map_u32(4)
	assert um.get_or_zero(0) == 0
	assert um.set_if_absent(0, 77)
	assert !um.set_if_absent(0, 88)
	assert um.get_or_zero(0) == 77
	um.set(0, 99)
	assert um.get_or_zero(0) == 99
	um.clear_val(0)
	assert um.get_or_zero(0) == 0

	for i in u32(1) .. u32(130) {
		assert um.set_if_absent(i * 17, i * 3 + 1)
	}
	assert um.count() == 129
	for i in u32(1) .. u32(130) {
		assert um.get_or_zero(i * 17) == i * 3 + 1
	}
	um.clear_val(17)
	assert um.get_or_zero(17) == 0
	um.free()
	assert um.count() == 0
	assert um.get_or_zero(34) == 0

	// 2. SymbolTablePool small-table arena (<=8) + automatic promotion (>8) to UnmanagedMapU32
	mut pool := binder.new_symbol_table_pool_ex(4, 32, true)
	t_small := pool.alloc(4)
	t_promoted := pool.alloc(4)
	for i in u32(1) .. u32(7) {
		pool.set(t_small, mem.AtomId(i), mem.SymbolId(i + 100))
	}
	assert pool.len(t_small) == 6
	assert pool.get(t_small, mem.AtomId(3)) == mem.SymbolId(103)

	// Crossing 8 entries promotes t_promoted to UnmanagedMapU32 cleanly
	for i in u32(1) .. u32(25) {
		pool.set(t_promoted, mem.AtomId(i + 100), mem.SymbolId(i + 500))
	}
	assert pool.len(t_promoted) == 24
	assert pool.get(t_promoted, mem.AtomId(120)) == mem.SymbolId(520)
	assert pool.keys(t_promoted).len == 24
	assert pool.values(t_promoted).len == 24
	// Verify small table wasn't clobbered during promotion
	assert pool.get(t_small, mem.AtomId(6)) == mem.SymbolId(106)
	pool.free()

	// 3. BoundFile unmanaged map + decl_arena 1->N promotion + unreachable flow delete lifecycle
	mut lines := []string{}
	for i in 0 .. 20 {
		lines << 'export const v${i} = ${i};'
	}
	lines << 'export function merged(a: number): void;'
	lines << 'export function merged(a: string): void;'
	lines << 'export function merged(a: number | string): void {}'
	lines << 'export function flowDead(): number { return 1; const dead = 2; return dead; }'
	src := lines.join('\n')
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'unmanaged_life.ts'
		path:      '/unmanaged_life.ts'
	}, src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	assert bf.use_unmanaged_maps
	assert bf.lookup_local(sf.root, 'v19') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'v19') != mem.nil_symbol_id
	merged_sym := bf.lookup_export(bf.symbol, 'merged')
	assert merged_sym != mem.nil_symbol_id
	assert bf.symbol_decls(merged_sym).len == 3
	// Verify free_unmanaged() releases 100% of unmanaged C-heap slabs and is idempotent
	bf.free_unmanaged()
	assert bf.symbols.items.len == 0
	assert bf.flows.nodes.len == 0
	assert bf.symbol_tables.tables.len == 0
	assert bf.symbol_tables.overflow.len == 0
	assert bf.decl_arena.len == 0
	assert !bf.unmanaged_decl_arena
	bf.free_unmanaged()
	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_compact_flow_node_freeze_and_resolve_atom() {
	assert sizeof(binder.FlowNode) <= 48

	src := '
export function compute(flag: boolean): number {
	let x = 1;
	try {
		if (flag) {
			x = 2;
		} else {
			x = 3;
		}
		return x;
	} finally {
		x = x + 1;
	}
}
export default function defaultFn() { return compute(true); }
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'flow_freeze.ts'
		path:      '/flow_freeze.ts'
	}, src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	assert bf.flows.nodes.cap >= bf.flows.nodes.len
	assert bf.symbols.items.cap >= bf.symbols.items.len
	assert bf.flows.antecedents_slice(bf.unreachable_flow).len == 0

	// Verify FlowPool list_buf growth, unique append, reduce copy & freeze idempotency
	mut fp := binder.new_flow_pool(4)
	lbl := fp.alloc(binder.flow_branch_label, sf.root)
	f1 := fp.alloc(binder.flow_assignment, sf.root)
	f2 := fp.alloc(binder.flow_assignment, sf.root)
	assert fp.append_antecedent_unique(lbl, f1)
	assert !fp.append_antecedent_unique(lbl, f1)
	assert fp.append_antecedent_unique(lbl, f2)
	assert fp.antecedent_len(lbl) == 2
	assert fp.antecedent_at(lbl, 0) == f1
	assert fp.antecedent_at(lbl, 1) == f2
	red := fp.alloc_reduce_label_from(lbl, lbl, f2, sf.root)
	assert fp.reduce_antecedent_len(red) == 2
	assert fp.reduce_antecedent_at(red, 1) == f2
	fp.clear_antecedents(lbl)
	assert fp.antecedent_len(lbl) == 0
	fp.free()

	// Verify AtomId-native NameResolver.resolve_atom matches string NameResolver.resolve
	nr := binder.new_name_resolver(&bf, mod.CompilerOptions{}, binder.nil_symbol_table_id)
	mut a := unsafe { bf.atoms }
	comp_atom := a.get('compute') or { mem.empty_atom_id }
	def_atom := a.get('defaultFn') or { mem.empty_atom_id }
	assert comp_atom != mem.empty_atom_id
	assert def_atom != mem.empty_atom_id
	assert nr.resolve_atom(sf.root, comp_atom, binder.sym_function) == nr.resolve(sf.root,
		'compute', binder.sym_function)
	assert nr.resolve_atom(sf.root, def_atom, binder.sym_function) == nr.resolve(sf.root,
		'defaultFn', binder.sym_function)

	// Verify infer R inside conditional_type resolves via nr_scope_flags_by_kind
	infer_src := 'type Unwrap<T> = T extends Promise<infer R> ? R : never;'
	isf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'infer_nr.ts'
		path:      '/infer_nr.ts'
	}, infer_src, .ts)
	mut ibf := binder.bind_source_file(&isf, mod.CompilerOptions{})
	inr := binder.new_name_resolver(&ibf, mod.CompilerOptions{}, binder.nil_symbol_table_id)
	mut ia := unsafe { ibf.atoms }
	r_atom := ia.get('R') or { mem.empty_atom_id }
	assert r_atom != mem.empty_atom_id
	stmt := isf.tree.list_at(isf.tree.statements_of(isf.root), 0)
	cond_node := isf.tree.get_node_field(stmt, ast.slot_type[..])
	assert isf.kind(cond_node) == .conditional_type
	true_type := isf.tree.get_node_field(cond_node, ast.slot_true_type[..])
	assert inr.resolve_atom(true_type, r_atom, binder.sym_type) != mem.nil_symbol_id
	ibf.free()
	mut isf_mut := isf
	isf_mut.free()

	bf.freeze()
	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_dts_zero_flow_small_tables_and_free_flows() {
	dts_src := '
interface Window {
	document: Document;
	alert(message?: any): void;
}
declare var window: Window;
declare function setTimeout(handler: () => void, timeout?: number): number;
declare namespace Intl {
	interface DateTimeFormat {
		format(date?: number): string;
	}
}
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'lib.test.d.ts'
		path:      '/lib.test.d.ts'
	}, dts_src, .ts)
	assert sf.is_declaration_file
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	assert bf.use_unmanaged_maps
	assert bf.symbol_tables.use_small
	assert bf.u_flow.count() == 0
	assert bf.flow_count == 0
	assert bf.flows.nodes.len == 0
	assert bf.flows.nodes.cap == 0
	assert bf.unreachable_flow == mem.nil_flow_id
	assert bf.get_flow(mem.nil_flow_id).flags == binder.flow_none

	win_sym := bf.lookup_local(sf.root, 'Window')
	assert win_sym != mem.nil_symbol_id
	assert bf.symbol_name(win_sym) == 'Window'

	bf.free_flows()
	assert bf.flow_count == 0
	assert bf.flows.nodes.len == 0
	assert bf.lookup_local(sf.root, 'setTimeout') != mem.nil_symbol_id
	bf.free_flows()
	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_wave16_binder_simd_cached_atoms_and_module_state() {
	// Verify SIMD-accelerated ASCII helpers across short (<16B) and long (>=16B) inputs
	assert binder.range_contains_ascii('declare global {}', 0, 14, 'namespace') == false
	assert binder.range_contains_ascii('declare /* a long comment */ namespace global {}',
		0, 39, 'namespace') == true
	assert binder.range_contains_ascii('declare namespace global {}', 0, 18, 'namespace') == true
	assert binder.range_contains_ascii('abcdef', 1, 5, 'cde') == true
	assert binder.range_contains_ascii('abcdef', 1, 4, 'cde') == false
	assert binder.slice_eq_ascii('  "use strict";', 2, 14, '"use strict"') == true
	assert binder.slice_eq_ascii('  "use strict";', 2, 13, '"use strict"') == false

	// Verify cached NameResolver atoms + preseeded AtomTable + alias module instance state
	src := '
const value = [1, 2] as const;
export default function main() { return value; }
namespace TypeOnly {
	export interface Foo { a: number; }
	type Hidden = string;
	export { Hidden };
}
namespace Instantiated {
	export const x = 1;
	export { x as y };
}
'
	mut pre_atoms := mem.new_preseeded_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w16.ts'
		path:      '/w16.ts'
	}, src, .ts, pre_atoms, unsafe { nil })
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	assert (bf.lazy_init_mask & binder.bf_atoms_cached) != 0
	assert bf.cached_default_atom != mem.empty_atom_id
	assert bf.cached_const_atom != mem.empty_atom_id

	nr := binder.new_name_resolver(&bf, mod.CompilerOptions{}, binder.nil_symbol_table_id)
	assert nr.default_atom == bf.cached_default_atom
	assert nr.const_atom == bf.cached_const_atom
	assert nr.resolve(sf.root, 'main', binder.sym_function) != mem.nil_symbol_id
	assert nr.resolve(sf.root, 'const', binder.sym_value) == mem.nil_symbol_id

	stmts := sf.statement_nodes()
	type_only_ns := stmts[2]
	inst_ns := stmts[3]
	assert binder.get_module_instance_state(&sf, type_only_ns) == .non_instantiated
	assert binder.get_module_instance_state(&sf, inst_ns) == .instantiated

	bf.free()
	mut sf_mut := sf
	sf_mut.free()
	pre_atoms.free()
}

fn test_wave16b_compact_nameresolver_shrink_and_dts_passthrough() {
	// NameResolver must NOT carry the ~1.2KB mod.CompilerOptions struct by value
	assert sizeof(binder.NameResolver) <= 48

	// UnmanagedMapU32.shrink_to_fit() shrinks oversized maps while preserving entries
	mut um := binder.new_unmanaged_map_u32(128)
	um.set(0, 99)
	um.set(42, 77)
	um.shrink_to_fit()
	assert um.get_or_zero(0) == 99
	assert um.get_or_zero(42) == 77
	um.free()

	// File without export default leaves bf_has_default_export unset
	no_def_src := 'export const a: number = 1;\nexport function f(): typeof a { return a; }'
	sf_nd := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'no_default.ts'
		path:      '/no_default.ts'
	}, no_def_src, .ts)
	mut bf_nd := binder.bind_source_file(&sf_nd, mod.CompilerOptions{})
	assert (bf_nd.lazy_init_mask & binder.bf_has_default_export) == 0
	nr_nd := binder.new_name_resolver(&bf_nd, mod.CompilerOptions{}, binder.nil_symbol_table_id)
	assert nr_nd.resolve(sf_nd.root, 'a', binder.sym_variable) != mem.nil_symbol_id
	bf_nd.free()
	mut sf_nd_mut := sf_nd
	sf_nd_mut.free()

	// File with export default sets bf_has_default_export and resolves default name cleanly
	def_src := 'export default interface Foo { x: number; }\nexport type Bar = Foo;'
	sf_d := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'with_default.ts'
		path:      '/with_default.ts'
	}, def_src, .ts)
	mut bf_d := binder.bind_source_file(&sf_d, mod.CompilerOptions{})
	assert (bf_d.lazy_init_mask & binder.bf_has_default_export) != 0
	nr_d := binder.new_name_resolver(&bf_d, mod.CompilerOptions{}, binder.nil_symbol_table_id)
	assert nr_d.resolve(sf_d.root, 'Foo', binder.sym_interface) != mem.nil_symbol_id
	bf_d.free()
	mut sf_d_mut := sf_d
	sf_d_mut.free()

	// .d.ts passthrough fast-path preserves variable/qualified/this bindings with 0 flows
	dts_src := '
export declare namespace Ns { export type Inner = string; }
export declare const refVal: Ns.Inner;
export declare interface WithThis { clone(): this; }
'
	sf_dts := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'passthrough.d.ts'
		path:      '/passthrough.d.ts'
	}, dts_src, .ts)
	mut bf_dts := binder.bind_source_file(&sf_dts, mod.CompilerOptions{})
	assert bf_dts.flow_count == 0
	assert bf_dts.flows.nodes.len == 0
	ns_sym := bf_dts.lookup_local(sf_dts.root, 'Ns')
	assert ns_sym != mem.nil_symbol_id
	assert bf_dts.lookup_local(sf_dts.root, 'refVal') != mem.nil_symbol_id
	bf_dts.free()
	mut sf_dts_mut := sf_dts
	sf_dts_mut.free()
}

fn test_wave17a_overflow_freeze_shrink_and_nr_class_value_skip() {
	// Verify SymbolTablePool.freeze() shrinks overflow u_keys/u_entries cleanly
	mut stp := binder.new_symbol_table_pool_ex(4, 16, true)
	t := stp.alloc(128)
	for i in 1 .. 15 {
		stp.set(t, mem.AtomId(i), mem.SymbolId(i + 100))
	}
	stp.freeze()
	for i in 1 .. 15 {
		assert stp.get(t, mem.AtomId(i)) == mem.SymbolId(i + 100)
	}
	assert stp.overflow.len == 1
	assert stp.overflow[0].u_keys.cap == 14
	stp.free()

	// Verify class/enum NameResolver value vs type lookup and overload declarations growth
	src := '
export const outerVal = 10;
class Box<T> {
	field: T;
	method(x: T): number {
		return outerVal;
	}
}
enum Kind { A, B }
'
	sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'w17a.ts'
		path:      '/w17a.ts'
	}, src, .ts)
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	nr := binder.new_name_resolver(&bf, mod.CompilerOptions{}, binder.nil_symbol_table_id)
	stmts := sf.statement_nodes()
	cls := stmts[1]
	members := sf.tree.list_slice(sf.tree.members_of(cls))
	meth := members[1]
	body := sf.tree.body_of(meth)
	assert nr.resolve(body, 'outerVal', binder.sym_value | binder.sym_export_value) != mem.nil_symbol_id
	assert nr.resolve(body, 'T', binder.sym_type) != mem.nil_symbol_id
	assert nr.resolve(body, 'T', binder.sym_value) == mem.nil_symbol_id

	bf.free_unmanaged()
	bf.free()
	mut sf_mut := sf
	sf_mut.free()
}

fn test_wave17b_sym40_compact_layout_and_decl_arena_growth() {
	assert sizeof(binder.SymbolData) <= 40

	// Single-decl symbols must not allocate decl_arena at all
	single_src := 'export const a = 1;\nexport interface Solo { x: number; }\nexport function fn1() {}'
	sf1 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'sym40_single.ts'
		path:      '/sym40_single.ts'
	}, single_src, .ts)
	mut bf1 := binder.bind_source_file(&sf1, mod.CompilerOptions{})
	assert bf1.decl_arena.len == 0
	assert bf1.decl_arena.cap == 0
	assert !bf1.unmanaged_decl_arena
	a_sym := bf1.lookup_local(sf1.root, 'a')
	assert a_sym != mem.nil_symbol_id
	assert bf1.decl_count(a_sym) == 1
	assert bf1.first_decl(a_sym) != mem.nil_node_id
	assert bf1.symbol_decls(a_sym).len == 1
	assert bf1.symbol_decls(a_sym)[0] == bf1.first_decl(a_sym)
	bf1.free_unmanaged()
	bf1.free()
	mut sf1_mut := sf1
	sf1_mut.free()

	// Multi-decl symbols crossing 2 -> 4 -> 8 -> 10 buckets grow cleanly in decl_arena
	mut lines := []string{}
	for i in 0 .. 10 {
		lines << 'export interface Multi { p${i}: number; }'
	}
	multi_src := lines.join('\n')
	sf2 := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'sym40_multi.ts'
		path:      '/sym40_multi.ts'
	}, multi_src, .ts)
	mut bf2 := binder.bind_source_file(&sf2, mod.CompilerOptions{})
	m_local := bf2.lookup_local(sf2.root, 'Multi')
	m_exp := bf2.get_symbol(m_local).export_symbol
	assert bf2.decl_count(m_exp) == 10
	m_decls := bf2.symbol_decls(m_exp)
	assert m_decls.len == 10
	for i in 0 .. 10 {
		assert bf2.decl_at(m_exp, i) == m_decls[i]
		assert bf2.decl_at(m_exp, i) != mem.nil_node_id
	}
	assert bf2.decl_at(m_exp, 10) == mem.nil_node_id
	assert bf2.unmanaged_decl_arena
	assert bf2.decl_arena.len > 0
	bf2.free_unmanaged()
	assert bf2.decl_arena.len == 0
	assert !bf2.unmanaged_decl_arena
	bf2.free()
	mut sf2_mut := sf2
	sf2_mut.free()
}

fn test_wave20_byte_freeze_shrink_and_tight_estimates() {
	// Empty/barrel .d.ts freezes unused arena_keys/arena_vals to 0 and shrinks tables to exact len
	barrel_sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'barrel.d.ts'
		path:      '/barrel.d.ts'
	}, '/// <reference lib="es5" />\n', .ts)
	mut barrel_bf := binder.bind_source_file(&barrel_sf, mod.CompilerOptions{})
	assert barrel_bf.symbol_tables.tables.len == barrel_bf.symbol_tables.tables.cap
	assert barrel_bf.symbol_tables.arena_keys.len == 0
	assert barrel_bf.symbol_tables.arena_keys.cap == 0
	assert barrel_bf.symbol_tables.arena_vals.len == 0
	assert barrel_bf.symbol_tables.arena_vals.cap == 0
	barrel_bf.free_unmanaged()
	barrel_bf.free()
	mut barrel_sf_mut := barrel_sf
	barrel_sf_mut.free()

	// UnmanagedMapU32 shrinks 16 -> 8 when m.len <= 4
	mut um := binder.new_unmanaged_map_u32(8)
	um.set(1, 10)
	um.set(2, 20)
	um.shrink_to_fit()
	assert um.get_or_zero(1) == 10
	assert um.get_or_zero(2) == 20
	um.free()

	// Overflow pool shrinks 160B->80B slack on single export table
	exp_src := 'export const a = 1; export const b = 2; export function f() { const x = 1; return x; }'
	exp_sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: 'tight_tbls.ts'
		path:      '/tight_tbls.ts'
	}, exp_src, .ts)
	mut exp_bf := binder.bind_source_file(&exp_sf, mod.CompilerOptions{})
	assert exp_bf.symbol_tables.tables.cap == exp_bf.symbol_tables.tables.len
	assert exp_bf.symbols.items.cap - exp_bf.symbols.items.len <= 3
	exp_bf.free_unmanaged()
	exp_bf.free()
	mut exp_sf_mut := exp_sf
	exp_sf_mut.free()
}
