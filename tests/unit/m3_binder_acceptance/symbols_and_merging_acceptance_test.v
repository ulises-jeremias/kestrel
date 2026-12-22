module m3_binder_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn parse_and_bind_sym(file_name string, src string, sk ast.ScriptKind) (ast.SourceFileData, binder.BoundFile, &mem.AtomTable) {
	mut atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: file_name
		path:      '/proj/${file_name}'
	}, src, sk, atoms, unsafe { nil })
	bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	return sf, bf, atoms
}

fn test_declaration_merging_function_interface_class_enum_namespace() {
	src := '
export function build(x: number): number;
export function build(x: string): string;
export function build(x: number | string) { return x; }
export namespace build {
	export const version = "1.0";
	export interface Options { strict: boolean; }
}

interface Config {
	host: string;
}
interface Config {
	port: number;
	secure?: boolean;
}

class Service {
	run() { return 1; }
}
namespace Service {
	export const defaultTimeout = 5000;
	export type Mode = "fast" | "safe";
}

enum Status {
	Idle = 0,
	Running = 1,
}
enum Status {
	Done = 2,
}
namespace Status {
	export function isTerminal(s: Status): boolean { return s === Status.Done; }
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_sym('merging.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0
	assert bf.is_external_module()

	// Function + Namespace merging (exported -> local + export symbol)
	build_local := bf.lookup_local(sf.root, 'build')
	assert build_local != mem.nil_symbol_id
	build_exp := bf.get_symbol(build_local).export_symbol
	assert build_exp != mem.nil_symbol_id
	build_flags := bf.get_symbol(build_exp).flags
	assert (build_flags & binder.sym_function) != 0
	assert (build_flags & binder.sym_value_module) != 0
	assert bf.lookup_export(build_exp, 'version') != mem.nil_symbol_id
	assert bf.lookup_export(build_exp, 'Options') != mem.nil_symbol_id

	// Interface + Interface merging
	cfg_sym := bf.lookup_local(sf.root, 'Config')
	assert cfg_sym != mem.nil_symbol_id
	assert (bf.get_symbol(cfg_sym).flags & binder.sym_interface) != 0
	assert bf.get_symbol(cfg_sym).declarations.len == 2
	assert bf.lookup_member(cfg_sym, 'host') != mem.nil_symbol_id
	assert bf.lookup_member(cfg_sym, 'port') != mem.nil_symbol_id
	sec_sym := bf.lookup_member(cfg_sym, 'secure')
	assert sec_sym != mem.nil_symbol_id
	assert (bf.get_symbol(sec_sym).flags & binder.sym_optional) != 0

	// Class + Namespace merging
	svc_sym := bf.lookup_local(sf.root, 'Service')
	assert svc_sym != mem.nil_symbol_id
	svc_flags := bf.get_symbol(svc_sym).flags
	assert (svc_flags & binder.sym_class) != 0
	assert (svc_flags & binder.sym_value_module) != 0
	assert bf.lookup_member(svc_sym, 'run') != mem.nil_symbol_id
	assert bf.lookup_export(svc_sym, 'prototype') != mem.nil_symbol_id
	assert bf.lookup_export(svc_sym, 'defaultTimeout') != mem.nil_symbol_id
	assert bf.lookup_export(svc_sym, 'Mode') != mem.nil_symbol_id

	// Enum + Enum + Namespace merging
	st_sym := bf.lookup_local(sf.root, 'Status')
	assert st_sym != mem.nil_symbol_id
	st_flags := bf.get_symbol(st_sym).flags
	assert (st_flags & binder.sym_regular_enum) != 0
	assert (st_flags & binder.sym_value_module) != 0
	assert bf.get_symbol(st_sym).declarations.len == 3
	assert bf.lookup_export(st_sym, 'Idle') != mem.nil_symbol_id
	assert bf.lookup_export(st_sym, 'Running') != mem.nil_symbol_id
	assert bf.lookup_export(st_sym, 'Done') != mem.nil_symbol_id
	assert bf.lookup_export(st_sym, 'isTerminal') != mem.nil_symbol_id

	bf.free()
	sf.free()
	atoms.free()
}

fn test_ambient_modules_declare_global_and_pattern_modules() {
	// Script .d.ts: ambient modules and pattern ambient modules
	script_dts := '
declare module "exact-pkg" {
	export const version: string;
	export function init(): void;
}
declare module "*.css" {
	const classes: Record<string, string>;
	export default classes;
}
declare module "assets/*" {
	const url: string;
	export default url;
}
'
	mut sf1, mut bf1, mut atoms1 := parse_and_bind_sym('ambient.d.ts', script_dts, .ts)
	assert sf1.parse_diagnostics.len == 0
	assert bf1.bind_diagnostics.len == 0
	assert !bf1.is_external_module()
	assert bf1.ambient_modules.len == 3
	assert bf1.pattern_ambient_modules.len == 2

	mut matched_css := false
	mut matched_assets := false
	for pm in bf1.pattern_ambient_modules {
		if pm.pattern.text == '*.css' {
			matched_css = true
			assert pm.pattern.matches('styles/main.css')
			assert pm.pattern.matches('main.css')
			assert !pm.pattern.matches('main.scss')
			assert pm.symbol != mem.nil_symbol_id
		} else if pm.pattern.text == 'assets/*' {
			matched_assets = true
			assert pm.pattern.matches('assets/logo.png')
			assert !pm.pattern.matches('other/logo.png')
		}
	}
	assert matched_css
	assert matched_assets

	// Ambient module symbol lookup in root locals
	exact_sym := bf1.lookup_local(sf1.root, '"exact-pkg"')
	assert exact_sym != mem.nil_symbol_id
	assert (bf1.get_symbol(exact_sym).flags & binder.sym_value_module) != 0
	assert bf1.lookup_export(exact_sym, 'version') != mem.nil_symbol_id

	bf1.free()
	sf1.free()
	atoms1.free()

	// External module with `declare global` and module augmentation
	ext_dts := '
export interface LocalThing { id: number; }

declare module "./dep" {
	interface DepConfig {
		extra: boolean;
	}
}

declare global {
	interface Array<T> {
		firstOrUndefined(): T | undefined;
	}
	var __GLOBAL_FLAG__: boolean;
}
'
	mut sf2, mut bf2, mut atoms2 := parse_and_bind_sym('augment.d.ts', ext_dts, .ts)
	assert sf2.parse_diagnostics.len == 0
	assert bf2.bind_diagnostics.len == 0
	assert bf2.is_external_module()
	assert bf2.module_augmentations.len == 2

	// `declare global` augmentation node should have a symbol named internal_symbol_name_global
	mut found_global := false
	for aug_node in bf2.module_augmentations {
		aug_sym := bf2.symbol_of(aug_node)
		assert aug_sym != mem.nil_symbol_id
		if bf2.symbol_name(aug_sym) == binder.internal_symbol_name_global {
			found_global = true
			arr_sym := bf2.lookup_export(aug_sym, 'Array')
			assert arr_sym != mem.nil_symbol_id
			assert bf2.lookup_member(arr_sym, 'firstOrUndefined') != mem.nil_symbol_id
		}
	}
	assert found_global

	bf2.free()
	sf2.free()
	atoms2.free()
}

fn test_export_aliases_and_reference_resolver() {
	src := '
import defImp, { a as aliasA, b } from "./modA";
import * as nsA from "./modA";
import eqImp = require("./eq");

const localVal = 10;
function localFn() { return localVal + aliasA; }

export { localVal as renamedVal, localFn };
export { b as reexportedB } from "./modA";
export * from "./star1";
export * as starNs from "./star2";
export default localFn;
'
	mut sf, mut bf, mut atoms := parse_and_bind_sym('aliases.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0
	assert bf.is_external_module()

	// Imported bindings are aliases in locals
	for local_name in ['defImp', 'aliasA', 'b', 'nsA', 'eqImp'] {
		sym := bf.lookup_local(sf.root, local_name)
		assert sym != mem.nil_symbol_id
		assert (bf.get_symbol(sym).flags & binder.sym_alias) != 0
	}

	// Exports table entries
	assert bf.lookup_export(bf.symbol, 'renamedVal') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'localFn') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'reexportedB') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, 'starNs') != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, binder.internal_symbol_name_export_star) != mem.nil_symbol_id
	assert bf.lookup_export(bf.symbol, binder.internal_symbol_name_default) != mem.nil_symbol_id

	// ReferenceResolver resolves import declarations and local value declarations
	rr := binder.new_reference_resolver(&bf, mod.CompilerOptions{}, binder.nil_symbol_table_id)
	stmts := sf.statement_nodes()
	// `function localFn() { return localVal + aliasA; }` is statement index 4
	fn_node := stmts[4]
	fn_body := sf.tree.body_of(fn_node)
	ret_stmt := sf.tree.list_at(sf.tree.statements_of(fn_body), 0)
	bin_expr := sf.tree.expression_of(ret_stmt)
	left_ident := sf.tree.get_node_field(bin_expr, ast.slot_left[..])
	right_ident := sf.tree.get_node_field(bin_expr, ast.slot_right[..])

	val_decl := rr.get_referenced_value_declaration(left_ident)
	assert val_decl != mem.nil_node_id
	assert sf.kind(val_decl) == .variable_declaration

	imp_decl := rr.get_referenced_import_declaration(right_ident)
	assert imp_decl != mem.nil_node_id
	assert sf.kind(imp_decl) == .import_specifier

	bf.free()
	sf.free()
	atoms.free()
}

fn test_destructuring_parameter_properties_and_private_mangling() {
	src := '
function unpack(
	{ x, y: [y0, { z: renamedZ = 1 }, ...tail] }: any,
	[first, ...others]: number[]
) {
	var { vx, vy: [vy0] } = { vx: 1, vy: [2] };
	{
		const { cx, cy = 3 } = { cx: 10 };
		var hoistedFromBlock = cx + cy;
	}
	return x + y0 + renamedZ + tail.length + first + others.length + vx + vy0 + hoistedFromBlock;
}

class Account {
	#balance = 0;
	static #instanceCount = 0;
	constructor(
		public readonly id: string,
		protected level: number,
		private note?: string
	) {
		Account.#instanceCount++;
	}
	get #secret() { return this.#balance; }
	set #secret(v: number) { this.#balance = v; }
	#compute() { return this.#secret; }
}

class OtherAccount {
	#balance = 99;
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_sym('bindings.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	stmts := sf.statement_nodes()
	fn_node := stmts[0]
	cls1 := stmts[1]
	cls2 := stmts[2]

	// Parameter & var destructuring bindings live in function locals
	for name in ['x', 'y0', 'renamedZ', 'tail', 'first', 'others', 'vx', 'vy0', 'hoistedFromBlock'] {
		sym := bf.lookup_local(fn_node, name)
		assert sym != mem.nil_symbol_id
		assert (bf.get_symbol(sym).flags & binder.sym_function_scoped_variable) != 0
	}
	// Block-scoped const destructured names do NOT leak to function locals
	assert bf.lookup_local(fn_node, 'cx') == mem.nil_symbol_id
	assert bf.lookup_local(fn_node, 'cy') == mem.nil_symbol_id

	// Parameter properties added to class members
	cls1_sym := bf.symbol_of(cls1)
	cls2_sym := bf.symbol_of(cls2)
	assert cls1_sym != mem.nil_symbol_id
	assert cls2_sym != mem.nil_symbol_id
	assert cls1_sym != cls2_sym

	for prop in ['id', 'level', 'note'] {
		psym := bf.lookup_member(cls1_sym, prop)
		assert psym != mem.nil_symbol_id
		assert (bf.get_symbol(psym).flags & binder.sym_property) != 0
	}
	note_sym := bf.lookup_member(cls1_sym, 'note')
	assert (bf.get_symbol(note_sym).flags & binder.sym_optional) != 0

	// #private member mangling isolates classes with identical private names
	priv_bal_1 := binder.get_symbol_name_for_private_identifier(cls1_sym, '#balance')
	priv_bal_2 := binder.get_symbol_name_for_private_identifier(cls2_sym, '#balance')
	assert priv_bal_1 != priv_bal_2

	bal_sym_1 := bf.lookup_member(cls1_sym, priv_bal_1)
	bal_sym_2 := bf.lookup_member(cls2_sym, priv_bal_2)
	assert bal_sym_1 != mem.nil_symbol_id
	assert bal_sym_2 != mem.nil_symbol_id
	assert bal_sym_1 != bal_sym_2
	assert bf.lookup_member(cls1_sym, priv_bal_2) == mem.nil_symbol_id
	assert bf.symbol_display_name(bal_sym_1) == '#balance'
	assert bf.symbol_display_name(bal_sym_2) == '#balance'

	// Private accessor & method & static private field
	priv_secret := binder.get_symbol_name_for_private_identifier(cls1_sym, '#secret')
	secret_sym := bf.lookup_member(cls1_sym, priv_secret)
	assert secret_sym != mem.nil_symbol_id
	assert (bf.get_symbol(secret_sym).flags & binder.sym_accessor) == binder.sym_accessor

	priv_compute := binder.get_symbol_name_for_private_identifier(cls1_sym, '#compute')
	assert bf.lookup_member(cls1_sym, priv_compute) != mem.nil_symbol_id

	priv_static := binder.get_symbol_name_for_private_identifier(cls1_sym, '#instanceCount')
	assert bf.lookup_export(cls1_sym, priv_static) != mem.nil_symbol_id

	bf.free()
	sf.free()
	atoms.free()
}
