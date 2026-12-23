module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.emit
import src.mem
import src.module as tsmod
import src.parser

struct FileSpec {
	name string
	text string
}

fn check_files(specs []FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path: sp.name
		}, sp.text, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
		jsx: .react
	}
}

fn has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_excess_property_weak_type_and_exact_optional() {
	mut opts := strict_opts()
	opts.exact_optional_property_types = .ts_true
	res := check_files([
		FileSpec{
			name: 'rel.ts'
			text: '
interface Config { host: string; port?: number }
const ok: Config = { host: "localhost" };
const excess: Config = { host: "localhost", extra: true };
const exactOpt: Config = { host: "localhost", port: undefined };

interface WeakOpts { debug?: boolean; verbose?: boolean }
const weakBad: WeakOpts = { unrelated: 1 };
'
		},
	], opts)
	assert has_code(res, 2353)
	assert has_code(res, 2322)
	assert has_code(res, 2559)
}

fn test_strict_function_types_and_readonly() {
	res := check_files([
		FileSpec{
			name: 'fn_ro.ts'
			text: '
type Handler = (x: string | number) => void;
const badHandler: Handler = (x: string) => {};
const okHandler: Handler = (x: unknown) => {};

interface Box { readonly value: number }
const b: Box = { value: 1 };
b.value = 2;
'
		},
	], strict_opts())
	assert has_code(res, 2322)
	assert has_code(res, 2540)
}

fn test_const_type_params_and_no_infer() {
	res := check_files([
		FileSpec{
			name: 'const_tp.ts'
			text: '
function makeReadonly<const T>(x: T): T { return x; }
const r = makeReadonly({ a: "hello", b: 123 });
const okStr: "hello" = r.a;
const badStr: "world" = r.a;

function pickDefault<T>(items: T[], dflt: NoInfer<T>): T { return dflt; }
const picked: string = pickDefault(["a", "b"], "c");
const badPicked: string = pickDefault(["a", "b"], 42);
'
		},
	], strict_opts())
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[1].code == 2345
}

fn test_mapped_types_key_remapping_and_distributive_conditional() {
	res := check_files([
		FileSpec{
			name: 'mapped.ts'
			text: '
type Getters<T> = {
	[K in keyof T as `get\${Capitalize<string & K>}`]: () => T[K];
};
interface Person { name: string; age: number }
declare const g: Getters<Person>;
const n: string = g.getName();
const a: number = g.getAge();
const bad: boolean = g.getAge();

type Boxed<T> = T extends any ? { value: T } : never;
const bx: Boxed<string | number> = { value: "hi" };
const badBx: Boxed<string> = { value: 123 };
'
		},
	], strict_opts())
	assert res.diagnostics.len == 2
}

fn test_cfa_type_predicates_asserts_definite_assign_and_strict_prop_init() {
	res := check_files([
		FileSpec{
			name: 'cfa_adv.ts'
			text: '
function isString(x: unknown): x is string {
	return typeof x === "string";
}
function assertDefined<T>(x: T | undefined): asserts x is T {
	if (x === undefined) throw new Error("missing");
}
function testGuards(v: string | number | undefined) {
	if (isString(v)) {
		const s: string = v;
	}
	assertDefined(v);
	const nonUndef: string | number = v;
}

function uninitUse(): number {
	let x: number;
	return x;
}

class Holder {
	a: number;
	b: string = "ok";
	constructor() {}
}
'
		},
	], strict_opts())
	assert has_code(res, 2454)
	assert has_code(res, 2564)
}

fn test_strict_flags_family() {
	mut opts := strict_opts()
	opts.no_implicit_override = .ts_true
	opts.no_unchecked_indexed_access = .ts_true
	opts.no_property_access_from_index_signature = .ts_true
	opts.isolated_declarations = .ts_true
	opts.erasable_syntax_only = .ts_true
	opts.no_implicit_returns = .ts_true
	opts.no_fallthrough_cases_in_switch = .ts_true

	res := check_files([
		FileSpec{
			name: 'strict_all.ts'
			text: '
class Base { greet(): void {} }
class Sub extends Base {
	greet(): void {}
}
interface Dict { [k: string]: number }
declare const d: Dict;
const v1: number = d["foo"];
const v2 = d.bar;

export function missingRet(x: number) {
	if (x > 0) return x;
}
enum E { A = 1 }
function sw(n: number): number {
	switch (n) {
		case 1:
			n = 2;
		case 2:
			return 3;
		default:
			return 0;
	}
}
'
		},
	], opts)
	assert has_code(res, 4114) // noImplicitOverride
	assert has_code(res, 2322) // noUncheckedIndexedAccess
	assert has_code(res, 4111) // noPropertyAccessFromIndexSignature
	assert has_code(res, 9007) // isolatedDeclarations
	assert has_code(res, 1294) // erasableSyntaxOnly
	assert has_code(res, 7030) // noImplicitReturns
	assert has_code(res, 7029) // noFallthroughCasesInSwitch
}

fn test_recursive_type_depth_guard() {
	res := check_files([
		FileSpec{
			name: 'rec.ts'
			text: '
type Wrap<T, N extends any[]> = N["length"] extends 1000 ? T : Wrap<{ v: T }, [...N, 1]>;
type Deep = Wrap<string, []>;
const d: Deep = "x";
'
		},
	], strict_opts())
	// Must terminate cleanly without stack overflow
	assert res.stats.types > 0
}

fn test_cross_file_global_merging_and_augmentation() {
	res := check_files([
		FileSpec{
			name: '/app/global1.ts'
			text: '
interface GlobalBag { a: string }
'
		},
		FileSpec{
			name: '/app/global2.ts'
			text: '
interface GlobalBag { b: number }
const bag: GlobalBag = { a: "ok", b: 1 };
const badBag: GlobalBag = { a: "ok", b: "nope" };
'
		},
		FileSpec{
			name: '/app/mod.ts'
			text: '
export interface Item { id: number }
'
		},
		FileSpec{
			name: '/app/aug.ts'
			text: '
import { Item } from "./mod";
declare module "./mod" {
	interface Item { label: string }
}
const item: Item = { id: 1, label: "tag" };
const badItem: Item = { id: 1 };
'
		},
	], strict_opts())
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[1].code == 2741
}

fn test_cancel_token_and_large_fast_check_parity() {
	// Verify cancellation stops promptly
	mut tok := mem.new_cancel_token()
	tok.cancel()
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'c.ts'
		path: 'c.ts'
	}, 'const x: number = "bad";', .ts, atoms, tok)
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = 1
	opts := strict_opts()
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	cancelled_res := checker.check_program([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{},
		tok)
	assert cancelled_res.cancelled
	bf_ptr.free()
	sf_ptr.free()
	atoms.free()

	// Large multi-file parity across --singleThreaded, 4c, and --fast
	mut specs := []FileSpec{cap: 12}
	specs << FileSpec{
		name: '/big/base.ts'
		text: 'export interface Entity { id: number; name: string }\nexport type Box<T> = { val: T };'
	}
	for i in 0 .. 11 {
		mut body := 'import { Entity, Box } from "./base";\n'
		for j in 0 .. 20 {
			body += 'export const v_${i}_${j}: Box<Entity> = { val: { id: ${j}, name: "n" } };\n'
		}
		if i % 3 == 0 {
			body += 'export const err_${i}: number = "bad_${i}";\n'
		}
		specs << FileSpec{
			name: '/big/mod_${i}.ts'
			text: body
		}
	}

	mut o1 := strict_opts()
	o1.single_threaded = .ts_true
	r1 := check_files(specs, o1)

	mut o4 := strict_opts()
	o4.checkers = 4
	r4 := check_files(specs, o4)

	mut ofast := strict_opts()
	ofast.fast = .ts_true
	rfast := check_files(specs, ofast)

	assert r1.diagnostics.len == 4
	assert r4.diagnostics.len == r1.diagnostics.len
	assert rfast.diagnostics.len == r1.diagnostics.len
	for i in 0 .. r1.diagnostics.len {
		assert r1.diagnostics[i].file_id == r4.diagnostics[i].file_id
		assert r1.diagnostics[i].code == r4.diagnostics[i].code
		assert r1.diagnostics[i].start == r4.diagnostics[i].start
		assert r1.diagnostics[i].message == r4.diagnostics[i].message

		assert r1.diagnostics[i].file_id == rfast.diagnostics[i].file_id
		assert r1.diagnostics[i].code == rfast.diagnostics[i].code
		assert r1.diagnostics[i].start == rfast.diagnostics[i].start
		assert r1.diagnostics[i].message == rfast.diagnostics[i].message
	}
}

fn test_emit_resolver_with_emitter() {
	opts := strict_opts()
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'api.ts'
		path: 'api.ts'
	}, '
export const answer = 42;
export function double(n: number) { return n * 2; }
', .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = 1
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	mut rels := [5]checker.RelationCache{}
	mut c := checker.new_checker(env, unsafe { nil }, rels, unsafe { nil }, .single_threaded,
		false, 0, unsafe { nil })
	er := checker.new_checker_emit_resolver(c, 1)
	iface := emit.EmitResolver(er)
	mut ctx := emit.new_emit_context(sf_ptr)
	stmts := sf_ptr.statement_nodes()
	// Verify inferred declaration type (`number`) and inferred return type (`number`)
	decl_list := sf_ptr.tree.get_node_field(stmts[0], ast.slot_declaration_list[..])
	var_decl := sf_ptr.tree.list_at(sf_ptr.tree.get_list_field(decl_list, ast.slot_declarations[..]),
		0)
	t_var := iface.create_type_of_declaration(mut ctx, var_decl, stmts[0], emit.nbf_none)
	assert ctx.kind(t_var) == .literal_type
	t_ret := iface.create_return_type_of_signature(mut ctx, stmts[1], stmts[1], emit.nbf_none)
	assert ctx.kind(t_ret) == .number_keyword
	ctx.free()
	c.store.free()
	c.free()
	env.free()
	bf_ptr.free()
	sf_ptr.free()
	atoms.free()
}

fn test_regression_const_enum_member_access_and_emit_resolver() {
	mut opts := strict_opts()
	res := check_files([
		FileSpec{
			name: 'enum_ok.ts'
			text: '
const enum Direction {
	Up = 1,
	Down,
	Label = "lbl",
}
const move: Direction = Direction.Up;
const down: Direction = Direction.Down;
const lbl: string = Direction.Label;
const inferred_up = Direction.Up;
export { move, down, lbl, inferred_up };
'
		},
	], opts)
	assert res.diagnostics.len == 0

	err_res := check_files([
		FileSpec{
			name: 'enum_err.ts'
			text: '
const enum Direction { Up = 1, Down = 2 }
const bad: Direction = "nope";
export { bad };
'
		},
	], opts)
	assert err_res.diagnostics.len > 0

	// Verify CheckerEmitResolver.get_constant_value on Direction.Up initializer without stack overflow
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'const_enum.ts'
		path: 'const_enum.ts'
	}, '
const enum Direction {
	Up = 1,
	Down,
}
export const move = Direction.Up;
', .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = 1
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	mut rels := [5]checker.RelationCache{}
	mut c := checker.new_checker(env, unsafe { nil }, rels, unsafe { nil }, .single_threaded,
		false, 0, unsafe { nil })
	er := checker.new_checker_emit_resolver(c, 1)
	iface := emit.EmitResolver(er)
	stmts := sf_ptr.statement_nodes()
	// stmts[0] = enum Direction, stmts[1] = export const move = Direction.Up
	decl_list := sf_ptr.tree.get_node_field(stmts[1], ast.slot_declaration_list[..])
	var_decl := sf_ptr.tree.list_at(sf_ptr.tree.get_list_field(decl_list, ast.slot_declarations[..]),
		0)
	init_expr := sf_ptr.tree.initializer_of(var_decl)
	cv := iface.get_constant_value(init_expr)
	assert cv.kind == .number_val
	assert cv.num_val == 1.0
	assert cv.raw == '1'

	ed := sf_ptr.tree.as_enum_decl(stmts[0])
	down_member := sf_ptr.tree.list_at(ed.members, 1)
	cv_down := iface.get_enum_member_value(down_member)
	assert cv_down.kind == .number_val
	assert cv_down.num_val == 2.0
	assert cv_down.raw == '2'

	c.store.free()
	c.free()
	env.free()
	bf_ptr.free()
	sf_ptr.free()
	atoms.free()
}

fn test_regression_jsx_class_component_this_props_in_render() {
	mut opts := strict_opts()
	opts.jsx = .react_jsx
	ok := check_files([
		FileSpec{
			name: 'panel.tsx'
			text: '
declare namespace JSX {
	interface Element {}
	interface ElementAttributesProperty {
		props: {};
	}
	interface IntrinsicElements {
		span: { title?: string };
	}
}
class Panel {
	props: { heading: string };
	constructor(props: { heading: string }) {
		this.props = props;
	}
	render() {
		return <span title={this.props.heading} />;
	}
}
class Rec {
	a(): number { return this.b(); }
	b() { return this.a(); }
}
const okEl = <Panel heading="hello" />;
'
		},
	], opts)
	assert ok.diagnostics.len == 0, ok.diagnostics.map('${it.code}:${it.message}').join('; ')

	bad := check_files([
		FileSpec{
			name: 'panel_bad.tsx'
			text: '
declare namespace JSX {
	interface Element {}
	interface ElementAttributesProperty {
		props: {};
	}
	interface IntrinsicElements {
		span: { title?: string };
	}
}
class Panel {
	props: { heading: string };
	constructor(props: { heading: string }) {
		this.props = props;
	}
	render() {
		return <span title={this.props.heading} />;
	}
}
const badEl = <Panel heading={42} />;
'
		},
	], opts)
	assert bad.diagnostics.len > 0
}

fn test_regression_branch_assigned_local_no_ts2454() {
	opts := strict_opts()
	ok := check_files([
		FileSpec{
			name: 'cfa_branch.ts'
			text: '
export function pick(flag: boolean): number {
	let b: number;
	if (flag) {
		b = 10;
	} else {
		b = 20;
	}
	return b;
}
'
		},
	], opts)
	assert ok.diagnostics.len == 0, ok.diagnostics.map('${it.code}:${it.message}').join('; ')

	err_res := check_files([
		FileSpec{
			name: 'cfa_uninit.ts'
			text: '
export function maybe(flag: boolean): number {
	let u: number;
	if (flag) {
		u = 10;
	}
	return u;
}
'
		},
	], opts)
	assert err_res.diagnostics.any(it.code == 2454)
}

fn test_regression_object_literal_freshness_widening_and_nested_string_mapping() {
	opts := strict_opts()
	ok := check_files([
		FileSpec{
			name: 'fresh_and_str.ts'
			text: '
interface Point { x: number; y: number }
const raw = { x: 1, y: 2, z: 3 };
const p1: Point = raw;
let raw2 = { x: 1, y: 2, z: 3 };
const p2: Point = raw2;

type LU = Lowercase<Uppercase<"HeLLo">>;
const lu: LU = "hello";

function compose<T extends string>(x: Lowercase<Uppercase<T>>): Lowercase<T> {
	return x;
}

export { p1, p2, lu, compose };
'
		},
	], opts)
	assert ok.diagnostics.len == 0, ok.diagnostics.map('${it.code}:${it.message}').join('; ')

	err_direct := check_files([
		FileSpec{
			name: 'direct_excess.ts'
			text: '
interface Point { x: number; y: number }
const p: Point = { x: 1, y: 2, z: 3 };
export { p };
'
		},
	], opts)
	assert err_direct.diagnostics.any(it.code == 2353)

	err_str := check_files([
		FileSpec{
			name: 'str_bad.ts'
			text: '
type LU = Lowercase<Uppercase<"HeLLo">>;
const bad: LU = "HELLO";
export { bad };
'
		},
	], opts)
	assert err_str.diagnostics.len > 0

	// Also verify type_to_string formats nested generic string mapping cleanly (not "object")
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'str_fmt.ts'
		path: 'str_fmt.ts'
	}, '
export type Fmt<T extends string> = Lowercase<Uppercase<T>>;
', .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = 1
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	mut rels := [5]checker.RelationCache{}
	mut c := checker.new_checker(env, unsafe { nil }, rels, unsafe { nil }, .single_threaded,
		false, 0, unsafe { nil })
	stmts := sf_ptr.statement_nodes()
	prev_sf, prev_bf, prev_idx := c.enter_file(1)
	sym_id := c.get_resolved_symbol(stmts[0])
	dt := c.get_declared_type_of_symbol(sym_id)
	assert c.type_to_string(dt) == 'Lowercase<T>'
	c.restore_file(prev_sf, prev_bf, prev_idx)
	c.store.free()
	c.free()
	env.free()
	bf_ptr.free()
	sf_ptr.free()
	atoms.free()
}

fn test_regression_flow_call_and_type_guard_mutual_recursion() {
	opts := strict_opts()
	res := check_files([
		FileSpec{
			name: 'flow_rec.ts'
			text: '
interface Guarded {
	ok: boolean;
	isOk(): boolean;
	assertValid(): void;
}
function checkChain(obj: Guarded | null, cond: boolean) {
	if (!obj) {
		return 0;
	}
	obj.assertValid();
	if (obj.isOk() && cond) {
		return obj.ok ? 1 : 2;
	}
	return 3;
}
function cyclicGuard(x: unknown) {
	const isStr = (v: unknown): v is string => typeof v === "string";
	if (isStr(x)) {
		return x.length;
	}
	return 0;
}
export { checkChain, cyclicGuard };
'
		},
	], opts)
	assert res.diagnostics.len == 0
}

fn test_regression_cross_file_namespace_intl_merging_and_export_assignment() {
	opts := strict_opts()
	res := check_files([
		FileSpec{
			name: 'lib.es2020.intl.d.ts'
			text: '
declare namespace Intl {
	type LocalesArgument = string | string[];
	interface CollatorOptions { sensitivity?: string; }
	type NumberFormatPartTypes = "integer" | "fraction";
}
'
		},
		FileSpec{
			name: 'lib.es2025.intl.d.ts'
			text: '
declare namespace Intl {
	interface NumberFormat {
		format(v: number): string;
		resolvedOptions(): { locale: LocalesArgument; part?: NumberFormatPartTypes };
	}
	function getCanonicalLocales(locales?: LocalesArgument, opts?: CollatorOptions): string[];
}
'
		},
		FileSpec{
			name: 'use_intl.ts'
			text: '
const locs: Intl.LocalesArgument = Intl.getCanonicalLocales("en-US", { sensitivity: "base" });
export { locs };
'
		},
	], opts)
	assert res.diagnostics.len == 0

	// `export = InterfaceName;` must not emit TS2693
	exp_res := check_files([
		FileSpec{
			name: 'iface_export.ts'
			text: '
interface c {
	q3: number;
}
export = c;
'
		},
	], opts)
	assert exp_res.diagnostics.len == 0
}

fn test_regression_f_bounded_type_parameter_and_intersection_limits() {
	opts := strict_opts()
	res := check_files([
		FileSpec{
			name: 'fbound.ts'
			text: '
export interface Comparable<T extends Comparable<T>> {
	compareTo(other: T): number;
}
export interface CyclicNode {
	id: number;
	next?: CyclicNode;
}
export type InferCyclic<T> = T extends { next?: infer U } ? U : never;
export type Res = InferCyclic<CyclicNode>;

type U1 = { a: 1 } | { a: 2 };
type U2 = { b: 1 } | { b: 2 };
type U3 = { c: 1 } | { c: 2 };
type U4 = { d: 1 } | { d: 2 };
type U5 = { e: 1 } | { e: 2 };
type U6 = { f: 1 } | { f: 2 };
type U7 = { g: 1 } | { g: 2 };
type U8 = { h: 1 } | { h: 2 };
export type BigInter = U1 & U2 & U3 & U4 & U5 & U6 & U7 & U8;
export function take(x: BigInter) { return x; }
'
		},
	], opts)
	assert res.diagnostics.len == 0
}

fn test_regression_p1_parity_tuple_constraint_ts2366_ts2352_ts2353_ts2322_ts2391() {
	opts := strict_opts()
	ok := check_files([
		FileSpec{
			name: 'p1_ok.ts'
			text: '
export type BuildTuple<N extends number, Acc extends unknown[] = []> =
	Acc["length"] extends N ? Acc : BuildTuple<N, [...Acc, unknown]>;
export type Add<A extends number, B extends number> =
	[...BuildTuple<A>, ...BuildTuple<B>]["length"];
export const seven: Add<3, 4> = 7;

export function asUnknown(x: number): string {
	return x as unknown as string;
}

export function assertNum(x: unknown): asserts x is number {
	if (typeof x !== "number") throw new Error("nope");
}

type Shape = { kind: "a"; a: number } | { kind: "b"; b: string };
export function exhaustive(s: Shape): number {
	switch (s.kind) {
		case "a": return s.a;
		case "b": return s.b.length;
	}
}

interface IAnimal { name: string; }
class Giraffe { name = "G"; neck = 10; }
class Elephant { name = "E"; trunk = 5; }
function takeAnimals(xs: IAnimal[]) { return xs.length; }
const arr = [new Giraffe(), new Elephant()];
export const count: number = takeAnimals(arr);
'
		},
	], opts)
	assert ok.diagnostics.len == 0

	errs := check_files([
		FileSpec{
			name: 'p1_errs.ts'
			text: '
export type BuildTuple<N extends number, Acc extends unknown[] = []> =
	Acc["length"] extends N ? Acc : BuildTuple<N, [...Acc, unknown]>;
export type Add<A extends number, B extends number> =
	[...BuildTuple<A>, ...BuildTuple<B>]["length"];
export const wrongSeven: Add<3, 4> = 8;

type Shape = { kind: "a"; a: number } | { kind: "b"; b: string };
export function missingBranch(s: Shape): number {
	switch (s.kind) {
		case "a": return s.a;
	}
}

interface Point { x: number; y: number; }
function norm(p: Point) { return p.x + p.y; }
export const badCall = norm({ x: 3, y: 4, z: 5 });

export const badLit: number = "bad";

export class MissingImpl {
	foo(): void;
}
'
		},
	], opts)
	assert errs.diagnostics.any(it.code == 2322 && it.message == "Type '8' is not assignable to type '7'.")
	assert errs.diagnostics.any(it.code == 2366)
	assert errs.diagnostics.any(it.code == 2353)
	assert errs.diagnostics.any(it.code == 2322 && it.message == "Type 'string' is not assignable to type 'number'.")
	assert errs.diagnostics.any(it.code == 2391)
}

fn test_regression_wave2_super_arguments_abstract_fuzz_jsx_limits_inference() {
	mut opts := strict_opts()
	opts.jsx = .react

	// 1. super(), arguments + evolving [], generic callback inference, yield*, async promise unwrap, tail-recursive T<120>
	ok := check_files([
		FileSpec{
			name: 'w2_ok.ts'
			text: '
class Base {
	constructor(f: () => string) {}
	public blah(): string { return ""; }
}
class Derived extends Base {
	constructor() {
		super(() => super.blah());
	}
}

function collectArgs(x: number, y: number): [any, any] {
	let result = [];
	for (const a of arguments) {
		result.push(a + a);
	}
	return <[any, any]>result;
}

interface Result<T, E> {
	[Symbol.iterator](): Generator<E, T, unknown>;
}
type Author = { id: string; name: string };
declare const authorPromise: Promise<Result<Author, "NOT_FOUND_AUTHOR">>;
declare const mapper: <T>(result: Result<T, "NOT_FOUND_AUTHOR">) => Result<T, "NOT_FOUND_AUTHOR">;
declare const g: <T, U, V>() => AsyncGenerator<T, U, V>;

async function* genFn(): AsyncGenerator<"NOT_FOUND_AUTHOR", Author, unknown> {
	const t1 = await authorPromise.then(mapper);
	const t2: Author = yield* await authorPromise.then(mapper);
	const x2: number = yield* g();
	return t2;
}

declare function fanAll(cb: () => Promise<{ ok: boolean }>): Promise<{ ok: boolean }>;
export async function b(n: number): Promise<{ ok: boolean }> {
	if (n > 0) return fanAll(() => b(n - 1));
	return { ok: true };
}
'
		},
	], opts)
	assert ok.diagnostics.len == 0

	// 2. Abstract instantiation/inheritance (TS2511/TS2515/TS2416), TS2872, TS1360, TS2322 callable vs object + readonly format, TS2769 chain, T<120>
	errs := check_files([
		FileSpec{
			name: 'w2_errs.ts'
			text: '
abstract class AbsIter {
	abstract next(): { value: number };
}
new AbsIter();
class BadConcrete extends AbsIter {}
class BadOverride extends AbsIter {
	next(): { value: string } { return { value: "x" }; }
}

export const badTruthy: { readonly k2: string } = (({ k0: 0 } satisfies boolean) ? 12 : "hello");
export const badFnObj: { readonly k3: undefined } = (v: null) => null;

function ov(a: 0): 0;
function ov(a: 1): 1;
function ov(a: any): any { return a; }
ov("a");

type TupleN<N, A extends 1[] = []> = A["length"] extends N ? A : TupleN<N, [1, ...A]>;
export const tup120: TupleN<120> = 1;

declare function fan(cb: () => number): number;
export function cyc(n: number) {
	return fan(() => cyc(n));
}
'
		},
		FileSpec{
			name: 'w2_jsx.tsx'
			text: 'export const elem = <a>1</a>;'
		},
	], opts)
	assert errs.diagnostics.any(it.code == 2511)
	assert errs.diagnostics.any(it.code == 2515 && it.message.contains("BadConcrete") && it.message.contains("next"))
	assert errs.diagnostics.any(it.code == 2416 && it.message.contains("next"))
	assert errs.diagnostics.any(it.code == 2872)
	assert errs.diagnostics.any(it.code == 1360)
	assert errs.diagnostics.any(it.code == 2322 && it.message.contains("{ readonly k2: string; }"))
	assert errs.diagnostics.any(it.code == 2322 && it.message.contains("{ readonly k3: undefined; }"))
	assert !errs.diagnostics.any(it.code == 2741 && it.message.contains("k3"))
	assert errs.diagnostics.any(it.code == 2769 && it.message_chain.len == 1 && it.message_chain[0].code == 2770)
	assert errs.diagnostics.any(it.code == 2322 && it.message.contains("1, 1, 1"))
	assert !errs.diagnostics.any(it.code == 2589)
	assert errs.diagnostics.any(it.code == 7023 && it.message.contains("cyc"))
	assert errs.diagnostics.any(it.code == 7024)
	assert errs.diagnostics.filter(it.code == 7026 && it.message.contains("JSX.IntrinsicElements")).len == 2
	assert !errs.diagnostics.any(it.code == 7026 && it.message.contains("JSX.a"))
	assert errs.diagnostics.any(it.code == 2874 && it.message.contains("React"))
}

fn test_regression_wave3_resolved_imports_mod_spec_key_and_ts2307() {
	opts := strict_opts()
	pkg_src := 'export function greet(name: string): string { return "hi " + name; }\nexport type Greeting = string;\n'
	idx_src := '
import { greet } from "pkg";
import styles from "./app.css";
export const ok: string = greet("kestrel");
export const bad: number = greet("kestrel");
export const tbad: number = ("" as import("pkg").Greeting);
export { missing } from "./nope";
import "missing-side-effect";
export const css: any = styles;
'
	amb_src := 'declare module "*.css" { const content: string; export default content; }\n'
	specs := [
		FileSpec{ name: 'node_modules/pkg/dist/index.d.ts', text: pkg_src },
		FileSpec{ name: 'src/ambient.d.ts', text: amb_src },
		FileSpec{ name: 'src/index.ts', text: idx_src },
	]
	atoms := mem.new_atom_table()
	mut files := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	mut resolved_imports := map[u64]mem.FileId{}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path: sp.name
		}, sp.text, sk, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		files << sf_ptr
		bfs << bf_ptr
	}
	// Key resolved_imports strictly by mod_spec / literal NodeId just as src/program/program.v does
	idx_sf := files[2]
	pkg_fid := files[0].file_id
	for imp_node in idx_sf.imports {
		if idx_sf.kind(imp_node) == .string_literal && idx_sf.tree.literal_text(imp_node) == 'pkg' {
			resolved_imports[(u64(idx_sf.file_id) << 32) | u64(imp_node)] = pkg_fid
		}
	}
	res := checker.check_program(files, bfs, opts, resolved_imports, unsafe { nil })
	for i in 0 .. bfs.len {
		bfs[i].free()
		files[i].free()
	}
	atoms.free()
	assert res.diagnostics.any(it.code == 2322 && it.message.contains("Type 'string' is not assignable to type 'number'"))
	assert res.diagnostics.any(it.code == 2307 && it.message.contains("./nope"))
	assert res.diagnostics.any(it.code == 2882 && it.message.contains("missing-side-effect"))
	assert !res.diagnostics.any(it.code == 2307 && it.message.contains("pkg"))
	assert !res.diagnostics.any(it.code == 2307 && it.message.contains("./app.css"))
}

fn test_regression_wave4_page_slab_growth_and_shared_inst_cache() {
	// Exercise PageSlab directory growth across > slab_init_dir_cap * slab_page_size items
	// (> 16 * 1024 = 16,384 items) in shared mode without hitting any fixed cap.
	mut atoms := mem.new_atom_table()
	mut slab := checker.new_page_slab[u32](true)
	total := u32(70000)
	for i in u32(1) .. total {
		id := slab.alloc_one(i * 3)
		assert *slab.get(id) == i * 3
	}
	assert *slab.get(1) == 3
	assert *slab.get(total - 1) == (total - 1) * 3
	slab.free()

	mut store := checker.new_type_store(true, atoms)
	assert store.shared_inst_cache != unsafe { nil }
	assert store.shared_sig_inst_cache != unsafe { nil }
	store.free()
	atoms.free()
}

fn test_regression_wave4_effect_callable_ns_overloads_defaults_and_heritage() {
	specs := [
		FileSpec{
			name: '/w4/eff.d.ts'
			text: '
export interface Effect<A, E = never> {
  readonly _A: A;
  readonly _E: E;
}
export declare const gen: {
  <T>(f: () => T): Effect<T>;
};
export declare namespace gen {
  export interface Adapter { ok: boolean }
}
export interface Pipeable {
  pipe<A>(a: (v: this) => A): A;
  pipe<A, B>(a: (v: this) => A, b: (a: A) => B): B;
}
export declare function make<A, E = never>(): Effect<A, E>;
export interface BaseBox<A, B = string, C = number> { a: A; b: B; c: C }
export interface SubBox extends BaseBox<boolean> {}
'
		},
		FileSpec{
			name: '/w4/use.ts'
			text: '
import * as Eff from "./eff";
declare const p: Eff.Pipeable;
const r1 = Eff.gen(() => 42);
const r2 = Eff.make<string>();
const r3: number = p.pipe((x) => "hi", (s) => s.length);
const sub: Eff.SubBox = { a: true, b: "ok", c: 1 };
let maybeNum: number | undefined;
const useMaybe = maybeNum;
'
		},
	]
	res := check_files(specs, strict_opts())
	assert res.diagnostics.len == 0
}

fn test_regression_wave4_react_umd_jsx_globalthis_mapped_and_deep_arrows() {
	mut arrow_expr := '1'
	for _ in 0 .. 400 {
		arrow_expr = '() => ' + arrow_expr
	}
	specs := [
		FileSpec{
			name: '/w4/react.d.ts'
			text: '
export = React;
export as namespace React;
declare namespace React {
  type FC<P = {}> = (props: P) => JSX.Element | null;
  class Component<P = {}, S = {}> {
    props: Readonly<P>;
    state: Readonly<S>;
    setState(s: Partial<S>): void;
  }
  namespace JSX {
    interface Element {}
    interface IntrinsicElements {
      div: { id?: string; children?: any };
    }
  }
}
'
		},
		FileSpec{
			name: '/w4/app.tsx'
			text: '
import React from "./react";
type MyFC = React.FC<{ title: string }>;
const el: JSX.Element = <div id="root" />;
class MyComp extends React.Component<{ name: string }, { count: number }> {
  read = () => this.state.count + this.props.name.length;
  render() { return <div id={this.props.name} />; }
}
type IterInput<T> = T[];
type ZipPad<T extends readonly IterInput<unknown>[] | []> = { readonly [K in keyof T]?: undefined };
function zip<T extends readonly IterInput<unknown>[] | [], P extends readonly unknown[] | [] = ZipPad<T>>(t: T, p?: P): P {
  return p!;
}
export const deepArrow = ${arrow_expr};
'
		},
	]
	mut opts := strict_opts()
	opts.jsx = .react_jsx
	res := check_files(specs, opts)
	assert res.diagnostics.len == 0
}

fn test_regression_wave5_homomorphic_noinfer_this_bivariance_and_loops() {
	mut specs := []FileSpec{}
	specs << FileSpec{
		name: 'wave5.ts'
		text: "
// 1. Homomorphic Pick/Omit optional preservation & Partial<Alias<T>> with conditional
type MyPick<T, K extends keyof T> = { [P in K]: T[P] };
type MyPartial<T> = { [P in keyof T]?: T[P] };
interface BaseCfg {
	requiredField: string;
	optionalField?: number;
}
const picked: MyPick<BaseCfg, 'requiredField' | 'optionalField'> = { requiredField: 'ok' };

type CondOpt<F, T> = F extends true ? MyPartial<T> : T;
type HandlerOpts<R> = { router: R; onError?: (err: string) => void } & CondOpt<true, { createContext: (x: number) => R }>;
function makeServer<R>(opts?: MyPartial<HandlerOpts<R>>) {
	const fn1 = opts?.onError;
	const fn2 = opts?.createContext;
	return { fn1, fn2 };
}

// 2. NoInfer<To['Encoded']> in pipe / contextual inference
type NoInfer<T> = intrinsic;
interface SchemaBox<A, E> { readonly Type: A; readonly Encoded: E; pipe<B>(fn: (s: SchemaBox<A, E>) => B): B; }
declare const StrSchema: SchemaBox<string, string>;
declare function decodeTo<To extends SchemaBox<any, any>>(
	to: To,
	t: { decode: (v: NoInfer<To['Encoded']>) => string },
): SchemaBox<To['Type'], string>;
const decoded = StrSchema.pipe((s) => decodeTo(StrSchema, { decode: (v) => v.toUpperCase() }));

// 3. Polymorphic this, static this, object literal method this, and obj.prop = function() this
interface Fluent<T> { clone(): this; value: T; }
interface SubFluent<T> extends Fluent<T> { tag: string; }
declare const sf: SubFluent<number>;
const sfClone: SubFluent<number> = sf.clone();

class BaseStatic {
	static build() { return new this(); }
}

const objWithMethod = {
	count: 1,
	inc(): number { return this.count + 1; },
};

interface ProtoTarget { innerHTML: string; append(s: string): void; replaceChildren?: (s: string) => void; }
const protoHolder: { prototype: ProtoTarget } = {
	prototype: { innerHTML: '', append(_s: string) {} },
};
protoHolder.prototype.replaceChildren = function (s: string) {
	this.innerHTML = '';
	this.append(s);
};

// 4. Method bivariance vs explicit variance annotations
interface EventTargetLike { addEventListener(type: string, cb: ((ev: object) => void) | null): void; }
interface ElementLike extends EventTargetLike { addEventListener(type: string, cb: ((ev: { tag: string }) => void) | null): void; }
declare const el: ElementLike;
const targetRef: EventTargetLike = el;

interface CovariantBox<out T> { readonly value: T; }
declare const numBox: CovariantBox<number>;
const unkBox: CovariantBox<unknown> = numBox;

// 5. Rest-tuple unpacking & useEffect empty return union & as const / array literal contextual typing
interface EventMap { ping: [code: number, msg: string]; }
declare function emit<K extends keyof EventMap>(k: K, ...args: EventMap[K]): void;
emit('ping', 200, 'ok');

declare function runEffect(eff: () => void | (() => void)): void;
runEffect(() => {
	if (Math.random() > 0.5) return;
	return () => {};
});

declare function takePairs(p?: readonly (readonly ['a' | 'b', number])[]): void;
takePairs([['a', 1], ['b', 2]] as const);

// 6. CFA loop narrowing preservation (never widens back to null or emits speculative TS18048)
interface CanvasCtx { fillStyle: string; fillRect(x: number): void; }
declare function getCanvasCtx(): CanvasCtx | null;
function paint(items: string[], cond: boolean) {
	const ctx = getCanvasCtx();
	if (!ctx) return;
	for (const item of items) {
		ctx.fillStyle = item;
		ctx.fillRect(1);
	}
	while (cond) {
		ctx.fillRect(2);
	}
}

// 7. Type-position resolution skips value-only parameter shadow & merged generic defaults
import * as nsAlias from './ns';
function useNs(nsAlias: number, x: nsAlias.Payload): number {
	return nsAlias + x.id;
}

interface MergedBuf<T extends { byteLength: number } = { byteLength: number; shared?: boolean }> {
	buf: T;
}
interface MergedBuf<T extends { byteLength: number }> {
	size(): number;
}
declare const concreteBuf: MergedBuf<{ byteLength: number }>;
function acceptDefaultBuf(b: MergedBuf) { return b.size(); }
acceptDefaultBuf(concreteBuf);

export { picked, makeServer, decoded, sfClone, BaseStatic, objWithMethod, targetRef, unkBox, paint, useNs };
"
	}
	specs << FileSpec{
		name: 'ns.ts'
		text: 'export interface Payload { id: number; }'
	}
	mut opts := strict_opts()
	opts.jsx = .react_jsx
	res := check_files(specs, opts)
	assert res.diagnostics.len == 0
}
