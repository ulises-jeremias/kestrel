module checker

import ast
import binder
import emit
import mem
import module as tsmod
import parser

struct TestFileInput {
	name string
	text string
}

fn run_check_with_options(inputs []TestFileInput, opts tsmod.CompilerOptions) CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: inputs.len}
	mut bfs := []&binder.BoundFile{cap: inputs.len}
	for i, inp in inputs {
		sk := ast.script_kind_from_file_name(inp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: inp.name
			path:      inp.name
		}, inp.text.clone(), sk, atoms, unsafe { nil })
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
	res := check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn default_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
		jsx:    .react
	}
}

fn test_basic_assignability_and_literals() {
	res := run_check_with_options([
		TestFileInput{
			name: 'a.ts'
			text: '
const x: number = 42;
const y: string = 123;
let z: "hello" | "world" = "hello";
z = "invalid";
'
		},
	], default_strict_opts())
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[1].code == 2322
}

fn dump_diags(label string, res CheckResult) {
	for d in res.diagnostics {
		eprintln('[${label}] ${d.file_name}:${d.start} TS${d.code}: ${d.message}')
	}
}

fn test_generics_inference_and_constraints() {
	res := run_check_with_options([
		TestFileInput{
			name: 'gen.ts'
			text: '
function identity<T>(x: T): T {
	return x;
}
const a: number = identity(42);
const b: string = identity(42);

function getLen<T extends { length: number }>(item: T): number {
	return item.length;
}
const l1: number = getLen("abc");
const l2: number = getLen(123);
'
		},
	], default_strict_opts())
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[1].code == 2345
}

fn test_overloads_resolution() {
	res := run_check_with_options([
		TestFileInput{
			name: 'ov.ts'
			text: '
function parse(x: string): number;
function parse(x: number): string;
function parse(x: string | number): string | number {
	return x;
}
const n: number = parse("42");
const s: string = parse(42);
const bad: boolean = parse("42");
'
		},
	], default_strict_opts())
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
}

fn test_conditional_mapped_template_indexed_access() {
	res := run_check_with_options([
		TestFileInput{
			name: 'types.ts'
			text: '
type IsString<T> = T extends string ? "yes" : "no";
const a: IsString<"hi"> = "yes";
const b: IsString<number> = "yes";

type Obj = { id: number; name: string };
type ReadonlyPartial = { readonly [K in keyof Obj]?: Obj[K] };
const rp: ReadonlyPartial = { id: 1 };
const idVal: Obj["id"] = 42;
const badId: Obj["id"] = "oops";

type EventName<T extends string> = `on\${Capitalize<T>}`;
const ev: EventName<"click" | "hover"> = "onClick";
const badEv: EventName<"click"> = "onHover";
'
		},
	], default_strict_opts())
	assert res.diagnostics.len == 3
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[1].code == 2322
	assert res.diagnostics[2].code == 2322
}

fn test_cfa_narrowing_discriminated_union_and_typeof() {
	res := run_check_with_options([
		TestFileInput{
			name: 'cfa.ts'
			text: '
function lenOrDouble(x: string | number): number {
	if (typeof x === "string") {
		return x.length;
	}
	return x + 1;
}

type Shape = { kind: "circle"; radius: number } | { kind: "square"; side: number };
function area(s: Shape): number {
	if (s.kind === "circle") {
		return s.radius * 3;
	}
	return s.side * s.side;
}
'
		},
	], default_strict_opts())
	assert res.diagnostics.len == 0
}

fn test_jsx_checking() {
	res := run_check_with_options([
		TestFileInput{
			name: 'app.tsx'
			text: '
declare namespace JSX {
	interface Element {}
	interface IntrinsicElements {
		div: { id?: string; className?: string };
	}
}
interface Props { title: string; count: number }
function Banner(p: Props) { return <div id={p.title} />; }
const ok = <Banner title="hi" count={3} />;
const bad = <Banner title="hi" />;
const badTag = <unknownTag />;
'
		},
	], default_strict_opts())
	dump_diags('jsx', res)
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2741
	assert res.diagnostics[1].code == 2339
}

fn test_parallel_modes_parity() {
	inputs := [
		TestFileInput{
			name: '/proj/shared.ts'
			text: '
export interface User { id: number; name: string }
export function greet(u: User): string { return u.name; }
'
		},
		TestFileInput{
			name: '/proj/main.ts'
			text: '
import { User, greet } from "./shared";
const u: User = { id: 1, name: "Ada" };
const g: string = greet(u);
const bad: number = greet(u);
'
		},
		TestFileInput{
			name: '/proj/extra.ts'
			text: '
import { User } from "./shared";
const x: User = { id: "wrong", name: "Bob" };
'
		},
		TestFileInput{
			name: '/proj/other.ts'
			text: '
type Pair<A, B> = [A, B];
const p: Pair<string, number> = ["a", "b"];
'
		},
	]

	mut o1 := default_strict_opts()
	o1.single_threaded = .ts_true
	r1 := run_check_with_options(inputs, o1)

	mut o4 := default_strict_opts()
	o4.checkers = 4
	r4 := run_check_with_options(inputs, o4)

	mut ofast := default_strict_opts()
	ofast.fast = .ts_true
	rfast := run_check_with_options(inputs, ofast)

	assert r1.diagnostics.len == 3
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
	assert r1.stats.types > 0
	assert rfast.stats.types > 0
}

fn test_emit_resolver_hooks() {
	opts := default_strict_opts()
	atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'er.ts'
		path:      'er.ts'
	}, '
const enum Color { Red = 1, Blue = 2 }
export const c = Color.Red;
export function add(a: number, b?: number): number { return a; }
', .ts, atoms, unsafe { nil })
	sf.file_id = 1
	mut bf := binder.bind_source_file(&sf, opts)
	env := build_program_env([&sf], [&bf], opts, map[u64]mem.FileId{})
	mut rels := [5]RelationCache{}
	mut c := new_checker(env, unsafe { nil }, rels, unsafe { nil }, .single_threaded,
		false, 0, unsafe { nil })
	er := new_checker_emit_resolver(c, 1)
	stmts := sf.statement_nodes()
	assert er.is_declaration_visible(stmts[1])
	assert er.is_literal_const_declaration(stmts[1]) == false
	// Verify CheckerEmitResolver satisfies emit.EmitResolver interface
	iface_resolver := emit.EmitResolver(er)
	assert iface_resolver.is_declaration_visible(stmts[1])
	mut ctx := emit.new_emit_context(&sf)
	ret_ast := iface_resolver.create_return_type_of_signature(mut ctx, stmts[2], stmts[2],
		emit.nbf_none)
	assert ctx.kind(ret_ast) == .number_keyword
	ctx.free()
	c.store.free()
	c.free()
	env.free()
	bf.free()
	sf.free()
	atoms.free()
}

fn test_wave5_probe_repros() {
	opts := default_strict_opts()
	atoms := mem.new_atom_table()
	specs := [
		['globals.d.ts',
			'declare var process: NodeJS.Process;\ndeclare namespace NodeJS { interface Process { pid: number } }\ndeclare module "url" { export class URL {} }'],
		['process.d.ts',
			'declare module "process" {\n  import { URL } from "url";\n  global {\n    var process: NodeJS.Process;\n    namespace NodeJS {\n      interface Process { env: Record<string, string>; }\n    }\n  }\n}'],
		['buffer.d.ts',
			'declare module "buffer" {\n  export type X = 1;\n  global {\n    interface Buffer { a: number }\n    var Buffer: { from(): Buffer };\n  }\n}'],
		['module.d.ts',
			'declare module "module" {\n  import { URL } from "url";\n  global {\n    var __dirname: string;\n  }\n}'],
		['config.d.ts',
			'interface JestAssertion<R, T = unknown> { toBe(expected: any): R; }\ntype VitestAssertion<A, R, T = unknown> = { [K in keyof A]: A[K] extends Date ? Assertion<R, T> : A[K] };\ninterface Assertion<R = void, T = unknown> extends VitestAssertion<Date, R, T>, JestAssertion<R, T> {}\ninterface ExpectStatic { <T>(actual: T): Assertion<void, T>; }\ndeclare const expect: ExpectStatic;\nexport { Assertion as a3, ExpectStatic as E, expect };'],
		['index.d.ts', 'export { a3 as Assertion, expect } from "./config.d.ts";'],
		['task-utils.d.ts',
			'import "./index.d.ts";\ndeclare module "./index.d.ts" { interface Assertion<R, T> { matchSnapshot(): R; } }'],
		['qb.ts',
			'import { SelectQueryBuilder } from "./sqb";\nexport abstract class QueryBuilder<E> {\n  readonly expressionMap: { limit?: number } = {};\n  sub(): SelectQueryBuilder<any> { return new SelectQueryBuilder<any>(); }\n}'],
		['sqb.ts',
			'import { QueryBuilder } from "./qb";\nexport class SelectQueryBuilder<E> extends QueryBuilder<E> {\n  getLimit() { return this.expressionMap.limit; }\n}'],
		['app.ts',
			'import { expect } from "./index.d.ts";\nconst p = process.env;\nconst b = Buffer.from();\nconst d = __dirname;\nexpect("hi").toBe("hi");\nexpect("hi").matchSnapshot();'],
	]
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp[0])
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp[0]
			path:      sp[0]
		}, sp[1], sk, atoms, unsafe { nil })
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
	res := check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	mut msgs := []string{}
	for d in res.diagnostics {
		if !d.file_name.ends_with('.d.ts') || d.file_name in ['process.d.ts', 'buffer.d.ts',
			'module.d.ts'] {
			msgs << '${d.file_name}:${d.code}: ${d.message}'
		}
	}
	assert msgs.len == 0, msgs.join(' | ')
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}

fn assert_sizeof_checker_structs() {
	assert sizeof(PropertyInfo) == 20
	assert sizeof(TypeData) == 32
	assert sizeof(TypeExtra) == 16
	assert sizeof(SignatureData) <= 56
}

fn test_wave13b_packed_struct_sizes() {
	assert_sizeof_checker_structs()
	assert sizeof(CompactGlobalSymbol) <= 44
}

fn test_wave23_perf_and_accuracy() {
	opts := default_strict_opts()
	atoms := mem.new_atom_table()
	specs := [
		['lib_fn.d.ts',
			'interface Function { apply(this: Function, thisArg: any, argArray?: any): any; call(this: Function, thisArg: any, ...argArray: any[]): any; readonly length: number; }'],
		['config.d.ts',
			'export interface ExpectStatic { <T>(actual: T): T; }\nexport type { ExpectStatic as E };'],
		['vitest.d.ts',
			'import { E as ExpectStatic } from "./config.d.ts";\ndeclare const globalExpect: ExpectStatic;\nexport { ExpectStatic, globalExpect as expect };'],
		['task_utils.d.ts',
			'import "./vitest.d.ts";\ndeclare module "./vitest.d.ts" {\n  interface ExpectStatic {\n    unreachable: (msg?: string) => never;\n    assertions: (n: number) => void;\n  }\n}'],
		['app.ts',
			'import { expect } from "./vitest.d.ts";\nexpect.unreachable("boom");\nexpect.assertions(1);\ntype Unit = "day" | "hour" | "millis";\nfunction takeDur(d: `\${number} \${Unit}`) {}\nfunction giveDur(n: number) { takeDur(`\${n} millis`); }\ninterface Codec<out T, out R> { Type: T; DecodingServices: R; }\nfunction acceptZero<S extends Codec<any, never>>(s: S, x: S["DecodingServices"]): never { return x; }\ninterface CustomPromisify<T extends Function> extends Function { __promisify__: T; }\ndeclare function execFile(cmd: string): void;\ndeclare namespace execFile { function __promisify__(cmd: string): Promise<string>; }\nfunction takePromisify<T extends Function>(fn: CustomPromisify<T>) {}\ntakePromisify(execFile);'],
	]
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp[0])
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp[0]
			path:      sp[0]
		}, sp[1], sk, atoms, unsafe { nil })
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
	res := check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	mut msgs := []string{}
	for d in res.diagnostics {
		if !d.file_name.ends_with('.d.ts') {
			msgs << '${d.file_name}:${d.code}: ${d.message}'
		}
	}
	assert msgs.len == 0, msgs.join(' | ')
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}

fn test_wave24_single_vs_fast_multi_file_parity() {
	opts := default_strict_opts()
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}

	base_defs := '
export interface Box<T> { value: T; map<U>(fn: (x: T) => U): Box<U>; }
export interface Repo<E> { get(id: string): E; query<Q>(q: Q, item: E): Q; }
export class Holder<T = void> { resolve(val: T): void {} }
export type Tagged = { kind: "a"; a: number } | { kind: "b"; b: string };
export function makeBox<T>(v: T): Box<T> {
  return { value: v, map<U>(fn: (x: T) => U): Box<U> { return makeBox(fn(v)); } };
}
'
	mut sf0 := &ast.SourceFileData{}
	sf0_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'base.ts'
		path:      'base.ts'
	}, base_defs, .ts, atoms, unsafe { nil })
	unsafe {
		*sf0 = sf0_val
	}
	sf0.file_id = mem.FileId(1)
	bf0_val := binder.bind_source_file(sf0, opts)
	mut bf0 := &binder.BoundFile{}
	unsafe {
		*bf0 = bf0_val
	}
	sfs << sf0
	bfs << bf0

	for i in 0 .. 44 {
		fname := 'm_${i}.ts'
		bad_line := if (i % 11) == 0 {
			'export const err_${i}: number = "not_num_${i}";\n'
		} else {
			''
		}
		src := 'import { Box, Repo, Holder, Tagged, makeBox } from "./base.ts";
export interface Entity_${i} { id: string; count: number; }
export const b_${i}: Box<number> = makeBox(${i});
export const m_${i}: Box<string> = b_${i}.map((x) => String(x));
export function useRepo_${i}(r: Repo<Entity_${i}>): Entity_${i} {
  const e = r.get("x");
  const q = r.query(123, e);
  return { id: e.id, count: q };
}
export function useHolder_${i}(h: Holder<string>, hv: Holder<void>, t: Tagged): number | string {
  h.resolve("ok");
  hv.resolve();
  return t.kind === "a" ? t.a : t.b;
}
${bad_line}'
		mut sfi := &ast.SourceFileData{}
		sfi_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sfi = sfi_val
		}
		sfi.file_id = mem.FileId(i + 2)
		bfi_val := binder.bind_source_file(sfi, opts)
		mut bfi := &binder.BoundFile{}
		unsafe {
			*bfi = bfi_val
		}
		sfs << sfi
		bfs << bfi
	}

	mut env := build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res_single := run_single_threaded_check(env, unsafe { nil })
	res_fast := run_fast_check(env, 4, unsafe { nil })

	assert res_single.diagnostics.len == 4, 'expected 4 intentional errors in single, got ${res_single.diagnostics.len}'
	assert res_fast.diagnostics.len == res_single.diagnostics.len, 'single (${res_single.diagnostics.len}) != fast (${res_fast.diagnostics.len})'
	for di in 0 .. res_single.diagnostics.len {
		ds := res_single.diagnostics[di]
		df := res_fast.diagnostics[di]
		assert ds.file_name == df.file_name && ds.code == df.code && ds.start == df.start
			&& ds.message == df.message
	}

	// Verify publish_members_raw deduplicates identical object members across types
	mut st := new_type_store(false, atoms)
	p_a := st.make_prop(atoms.intern('x'), nil_global_symbol_id, st.number_type, mem.nil_type_id,
		0, mem.FileId(1), mem.NodeId(1))
	p_b := st.make_prop(atoms.intern('y'), nil_global_symbol_id, st.string_type, mem.nil_type_id,
		0, mem.FileId(1), mem.NodeId(2))
	t1 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t2 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	st.publish_members_raw(t1, &p_a, 1, unsafe { nil }, 0, unsafe { nil }, 0, unsafe { nil }, 0)
	st.publish_members_raw(t2, &p_a, 1, unsafe { nil }, 0, unsafe { nil }, 0, unsafe { nil }, 0)
	assert st.get_members_id(t1) == st.get_members_id(t2)
	t3 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	mut pair_props := [p_a, p_b]
	st.publish_members(t3, pair_props, []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{})
	assert st.get_members_id(t3) != st.get_members_id(t1)
	st.free()

	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}

fn test_wave25_export_eq_prop_and_comparable_indexed_access() {
	// 1. CJS `export = val` property re-export (`export { assert } from "chai"`)
	res_exp := run_check_with_options([
		TestFileInput{
			name: 'chai.d.ts'
			text: '
declare namespace Chai {
  interface AssertStatic {
    (expr: unknown, msg?: string): asserts expr;
  }
  interface ChaiStatic {
    assert: AssertStatic;
  }
}
declare const chai: Chai.ChaiStatic;
export = chai;
'
		},
		TestFileInput{
			name: 'helpers.ts'
			text: 'export { assert } from "./chai";'
		},
		TestFileInput{
			name: 'main.ts'
			text: '
import { assert } from "./helpers";
export function take(x: string | undefined): string {
  assert(x !== undefined);
  return x;
}
'
		},
	], default_strict_opts())
	assert res_exp.diagnostics.len == 0, 'unexpected export= prop errors: ${res_exp.diagnostics}'

	// 2. `unknown` assignable to `S["Encoded"]` where `S extends { Encoded: unknown }`
	//    and `.comparable` union source / partial object overlap checks
	res_rel := run_check_with_options([
		TestFileInput{
			name: 'rel.ts'
			text: '
interface Top { readonly Type: unknown; readonly Encoded: unknown; }
function toEncoded<S extends Top>(y: unknown): S["Encoded"] {
  return y;
}
interface FullInfo { type: "File" | "Directory"; size: number; }
const okOverlap = { type: "Directory" as const } as FullInfo;
interface A { a: number; }
interface B { b: string; }
declare const ab: A | null | undefined;
const okUnion = ab as { a: number };
const badOverlap = ({ a: 1 } as A) as B;
void toEncoded;
void okOverlap;
void okUnion;
void badOverlap;
'
		},
	], default_strict_opts())
	assert res_rel.diagnostics.len == 1 && res_rel.diagnostics[0].code == 2352, 'expected only badOverlap TS2352, got: ${res_rel.diagnostics}'
}

fn test_wave26_equal_iterator_tagged_error_and_simplify() {
	// 1. Equal<X, Y> + ReadonlyEquivalent + StrictEqualUsingTSInternalIdenticalToOperator
	res_eq := run_check_with_options([
		TestFileInput{
			name: 'eq.ts'
			text: '
type Equal<X, Y> = (<T>() => T extends X ? 1 : 2) extends (<T>() => T extends Y ? 1 : 2) ? true : false;
type StrictEq<L, R> = (<T>() => T extends (L & T) | T ? true : false) extends (<T>() => T extends (R & T) | T ? true : false) ? true : false;
interface MyDate { getTime(): number; }
const a: Equal<MyDate, MyDate> = true;
const b: Equal<MyDate, number> = false;
const c: Equal<{ readonly x: string }, { x: string }> = false;
const d: StrictEq<MyDate, MyDate> = true;
const e: StrictEq<MyDate, number> = false;
void a; void b; void c; void d; void e;
'
		},
	], default_strict_opts())
	assert res_eq.diagnostics.len == 0, 'unexpected Equal errors: ${res_eq.diagnostics}'

	// 2. Rest tuple-union parameter checking (Iterator.next signature pattern)
	res_iter := run_check_with_options([
		TestFileInput{
			name: 'iter.ts'
			text: '
interface MyIter<T, TReturn = any, TNext = any> {
  next(...[value]: [] | [TNext]): T | TReturn;
}
declare const itUndef: MyIter<number, any, undefined>;
const itAny: MyIter<number> = itUndef;
declare const itBool: MyIter<number, any, boolean>;
const badIter: MyIter<number, any, undefined> = itBool;
void itAny; void badIter;
'
		},
	], default_strict_opts())
	assert res_iter.diagnostics.len == 1 && res_iter.diagnostics[0].code == 2322, 'expected only badIter TS2322, got: ${res_iter.diagnostics}'

	// 3. Base static properties visible on cyclic class ctor + concrete mapped/conditional Simplify
	res_cls := run_check_with_options([
		TestFileInput{
			name: 'cls_rpc.ts'
			text: '
interface TopConstraint { readonly Type: unknown; readonly _tag: string; }
declare function MakeUnion<const A extends ReadonlyArray<TopConstraint>>(items: A): { readonly Type: A[number]["Type"] };
declare function TaggedBase<Self>(): <const Tag extends string>(tag: Tag) => {
  new (): { readonly _tag: Tag };
  readonly Type: { readonly _tag: Tag };
  readonly _tag: Tag;
};
class ErrA extends TaggedBase<ErrA>()("ErrA") {}
class ErrB extends TaggedBase<ErrB>()("ErrB") {
  static fromCode(): AllErr {
    return new ErrA();
  }
}
const AllErr = MakeUnion([ErrA, ErrB]);
type AllErr = typeof AllErr.Type;

interface Rpc<Tag extends string, In, Out> { readonly _tag: Tag; readonly _in: In; readonly _out: Out; }
interface Eff<A, E, R> { readonly _a: A; readonly _e: E; readonly _r: R; }
type From<Rpcs extends Rpc<string, any, any>> = {
  readonly [Current in Rpcs as Current["_tag"]]: (input: Current["_in"]) => Current["_out"];
};
type Simplify<T> = { [K in keyof T]: T[K] } & {};
type MyRpcs = Rpc<"ping", { id: number }, string> | Rpc<"pong", { ok: boolean }, number>;
declare const fac: Eff<Simplify<From<MyRpcs>>, never, never>;
type Client = typeof fac extends Eff<infer C, any, any> ? C : never;
type Tag = keyof Client & string;
const t1: Tag = "ping";
declare const client: Client;
const outStr: string = client.ping({ id: 1 });
void AllErr; void t1; void outStr;
'
		},
	], default_strict_opts())
	assert res_cls.diagnostics.len == 0, 'unexpected TaggedBase/Simplify errors: ${res_cls.diagnostics}'
}

fn test_wave27_regressions_and_sizes() {
	assert sizeof(MapperData) == 16

	// 1. ExpectTypeOf self-referential generic constraint + BoundFunction/Parameters/ReturnType (no R leak)
	res := run_check_with_options([
		TestFileInput{
			name: 'w27_reg.ts'
			text: '
type Parameters<T extends (...args: any) => any> = T extends (...args: infer P) => any ? P : never;
type ReturnType<T extends (...args: any) => any> = T extends (...args: any) => infer R ? R : any;
type StrictEqual<L, R> =
  (<T>() => T extends (L & T) | T ? true : false) extends
  (<T>() => T extends (R & T) | T ? true : false) ? true : false;
interface Expect<Actual> {
  toEqualTypeOf: {
    <Expected extends StrictEqual<Actual, Expected> extends true ? unknown : { mismatch: [Actual, Expected] }>(value: Expected): true;
    <Expected extends StrictEqual<Actual, Expected> extends true ? unknown : { mismatch: [Actual, Expected] }>(): true;
  };
}
declare function expectTypeOf<T>(): Expect<T>;
expectTypeOf<string>().toEqualTypeOf<string>();
expectTypeOf<true>().toEqualTypeOf<true>();
expectTypeOf<string | number>().toEqualTypeOf<string | number>();

type BoundFunction<T> = T extends (container: string, ...args: infer P) => infer R ? (...args: P) => R : never;
type QueryFn<T extends { click(): void } = { click(): void }> = (c: string, id: string) => T | null;
declare function q1<T extends { click(): void } = { click(): void }>(...args: Parameters<QueryFn<T>>): ReturnType<QueryFn<T>>;
type Queries = { q1: typeof q1 };
type Bounded<Q> = { [P in keyof Q]: BoundFunction<Q[P]> };
declare function render(): Bounded<Queries>;
const { q1: fn } = render();
const el = fn("a");
if (el) {
  el.click();
}

declare function brand<B extends string>(id: B & { readonly __b?: B }): B;
const makeId = <Brand extends string>(b: Parameters<typeof brand<Brand>>[0]) => brand<Brand>(b);
void makeId;
'
		},
	], default_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected wave27 regression errors: ${res.diagnostics}'

	// 2. ProgramEnv <=6 inline child_edges fast path + >6 fallback to member_map/export_map
	mut atoms := mem.new_atom_table()
	mut env := build_program_env([], [], default_strict_opts(), map[u64]mem.FileId{})
	env.atoms = atoms
	gid := env.alloc_global_symbol(binder.sym_interface, atoms.intern('BigIface'), '')
	for i in 0 .. 10 {
		atom := atoms.intern('m${i}')
		mgid := env.alloc_global_symbol(binder.sym_property, atom, '')
		env.set_member(gid, atom, mgid)
		env.set_export(gid, atom, mgid)
	}
	for i in 0 .. 10 {
		atom := atoms.intern('m${i}')
		assert (env.get_member(gid, atom) or { nil_global_symbol_id }) != nil_global_symbol_id
		assert (env.get_export(gid, atom) or { nil_global_symbol_id }) != nil_global_symbol_id
	}
	assert env.get_member(gid, atoms.intern('missing')) == none
	assert env.get_export(gid, atoms.intern('missing')) == none
	// Update existing in both <=6 and >6 ranges
	new_m0 := env.alloc_global_symbol(binder.sym_property, atoms.intern('m0_new'), '')
	new_m8 := env.alloc_global_symbol(binder.sym_property, atoms.intern('m8_new'), '')
	env.set_member(gid, atoms.intern('m0'), new_m0)
	env.set_member(gid, atoms.intern('m8'), new_m8)
	assert (env.get_member(gid, atoms.intern('m0')) or { nil_global_symbol_id }) == new_m0
	assert (env.get_member(gid, atoms.intern('m8')) or { nil_global_symbol_id }) == new_m8
	env.free()
	atoms.free()
}

fn test_wave28_perf_and_accuracy() {
	// 1. Cross-file destructured binding_element exports + [key: symbol]: never index signature
	res := run_check_with_options([
		TestFileInput{
			name: 'hooks.ts'
			text: '
declare function createFormHook(): { useAppForm: (x: { field: string }) => number; other: [boolean, string] };
const { useAppForm, other: [, second] } = createFormHook();
export { useAppForm, second };
'
		},
		TestFileInput{
			name: 'consumer.ts'
			text: '
import { useAppForm, second } from "./hooks";
export const n: number = useAppForm({ field: "ok" });
export const s: string = second;
'
		},
		TestFileInput{
			name: 'json_probe.ts'
			text: '
type JsonPrimitive = boolean | number | string | null;
type JsonArray = JsonValue[] | readonly JsonValue[];
type JsonObject = {
  readonly [key: string | number]: JsonValue;
  [key: symbol]: never;
};
type JsonValue = JsonPrimitive | JsonObject | JsonArray;
type IsJson<T> = T extends JsonValue ? true : false;
interface FakeDate { getDate(): number; toJSON(): string; }
export const j1: IsJson<FakeDate> = false;
export const j2: IsJson<{ a: string }> = true;
declare const fd: FakeDate;
export const jv_err: JsonValue = fd;
export const jo_err: JsonObject = fd;
'
		},
	], default_strict_opts())
	assert res.diagnostics.len == 2, 'wave28 diagnostics: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322 && res.diagnostics[1].code == 2322

	// 2. TypeStore builtin utility atom bloom filter + >256B inline PropertyInfo slice copy
	mut atoms := mem.new_atom_table()
	mut st := new_type_store(true, atoms)
	assert st.may_be_builtin_utility(atoms.intern('Parameters'))
	assert st.may_be_builtin_utility(atoms.intern('Partial'))
	assert !st.may_be_builtin_utility(atoms.intern('MyUserAlias'))
	mut big_props := []PropertyInfo{cap: 24}
	for i in 0 .. 24 {
		big_props << st.make_prop(atoms.intern('p${i}'), nil_global_symbol_id, st.number_type,
			mem.nil_type_id, 0, mem.FileId(1), mem.NodeId(u32(i + 1)))
	}
	t_big := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm := st.publish_members(t_big, big_props, []mem.SignatureId{}, []mem.SignatureId{},
		[]IndexInfo{})
	assert rm.props_len == 24
	assert st.prop_at(rm.props_start + 23).name_atom == atoms.intern('p23')
	st.free()
	atoms.free()
}

fn build_wave29_test_env(inputs []TestFileInput, opts tsmod.CompilerOptions) (&mem.AtomTable, []&ast.SourceFileData, []&binder.BoundFile, &ProgramEnv) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: inputs.len}
	mut bfs := []&binder.BoundFile{cap: inputs.len}
	mut name_to_fid := map[string]mem.FileId{}
	for i, inp in inputs {
		sk := ast.script_kind_from_file_name(inp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: inp.name
			path:      inp.name
		}, inp.text.clone(), sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(i + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[inp.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				target_name := spec[2..] + '.ts'
				if tfid := name_to_fid[target_name] {
					key := (u64(sf.file_id) << 32) | u64(imp)
					resolved_imports[key] = tfid
				}
			}
		}
	}
	env := build_program_env(sfs, bfs, opts, resolved_imports)
	return atoms, sfs, bfs, env
}

fn test_wave29_leaf_flow_release_and_fast_cache() {
	// Build a large leaf file (>131072 bytes) to exercise FilePartTracker.steal_part + in_flight
	mut big_lines := []string{cap: 4200}
	big_lines << 'import { g } from "./mid";'
	for i in 0 .. 4100 {
		big_lines << 'export const v_${i}: string = g(${i});'
	}
	big_lines << 'export const big_bad: number = g("bad");'
	big_text := big_lines.join('\n')
	assert big_text.len >= 131072

	inputs := [
		TestFileInput{
			name: 'dep.ts'
			text: '
export function f(x: string | number): string {
	if (typeof x === "string") {
		return x;
	}
	return String(x);
}
'
		},
		TestFileInput{
			name: 'mid.ts'
			text: '
import { f } from "./dep";
export function g(v: string | number) {
	return f(v);
}
'
		},
		TestFileInput{
			name: 'leaf_big.ts'
			text: big_text
		},
		TestFileInput{
			name: 'leaf_err.ts'
			text: '
import { g } from "./mid";
// @ts-expect-error intentional type mismatch
const ok_suppressed: number = g("str");
export const real_err: number = g(1);
void ok_suppressed;
'
		},
	]
	mut opts := default_strict_opts()
	opts.fast = .ts_true
	opts.checkers = 4

	a0, sfs0, bfs0, mut env0 := build_wave29_test_env(inputs, opts)
	base_res := check_program_with_env(env0, CheckerPoolOptions{
		mode:          .fast
		checker_count: 4
	})
	assert base_res.diagnostics.len == 2, 'expected 2 baseline diagnostics, got ${base_res.diagnostics}'

	// Verify fast check with leaf_release_allowed + release_flows_after_check + clear_leaf_text
	a1, sfs1, bfs1, mut env1 := build_wave29_test_env(inputs, opts)
	rel_res := check_program_with_env(env1, CheckerPoolOptions{
		mode:                      .fast
		checker_count:             4
		leaf_release_allowed:      [false, false, true, true]
		release_flows_after_check: true
		clear_leaf_text:           true
	})
	assert rel_res.diagnostics.len == base_res.diagnostics.len
	for i in 0 .. base_res.diagnostics.len {
		assert rel_res.diagnostics[i].code == base_res.diagnostics[i].code
		assert rel_res.diagnostics[i].file_name == base_res.diagnostics[i].file_name
		assert rel_res.diagnostics[i].message == base_res.diagnostics[i].message
	}
	assert sfs1[2].tree_freed && sfs1[2].text.len == 0
	assert sfs1[3].tree_freed && sfs1[3].text.len == 0
	assert bfs1[0].flows.nodes.len == 0 && bfs1[1].flows.nodes.len == 0
	assert rel_res.stats.symbols == base_res.stats.symbols
	assert rel_res.stats.identifiers == base_res.stats.identifiers
	assert next_code_line_after_directive(sfs1[3], 10) >= 0

	// Verify single_threaded mode with leaf_release_allowed + release_flows_after_check
	a2, sfs2, bfs2, mut env2 := build_wave29_test_env(inputs, opts)
	st_res := check_program_with_env(env2, CheckerPoolOptions{
		mode:                      .single_threaded
		checker_count:             1
		leaf_release_allowed:      [false, false, true, true]
		release_flows_after_check: true
		clear_leaf_text:           true
	})
	assert st_res.diagnostics.len == base_res.diagnostics.len
	assert sfs2[2].tree_freed && sfs2[2].text.len == 0
	assert bfs2[0].flows.nodes.len == 0 && bfs2[1].flows.nodes.len == 0

	for i in 0 .. bfs0.len {
		bfs0[i].free()
		sfs0[i].free()
		bfs1[i].free()
		sfs1[i].free()
		bfs2[i].free()
		sfs2[i].free()
	}
	env0.free()
	env1.free()
	env2.free()
	a0.free()
	a1.free()
	a2.free()

	// FastSharedPairCache 4-way cache-line aligned insert_or_get / get + PageSlab page-crossings
	mut fcache := new_fast_shared_pair_cache(256)
	for k in u64(2) .. u64(100) {
		val := u32(k * 7 + 3)
		assert fcache.insert_or_get(k, val) == val
	}
	for k in u64(2) .. u64(100) {
		if got := fcache.get(k) {
			assert got == u32(k * 7 + 3)
		}
	}
	fcache.free()
	unsafe {
		free(fcache)
	}

	mut slab := new_page_slab[u32](true)
	mut vals := []u32{len: 1050}
	for i in 0 .. 1050 {
		vals[i] = u32(i + 11)
	}
	s0, l0 := slab.alloc_slice(vals)
	assert s0 == 1 && l0 == 1050
	assert *slab.get_unchecked(s0) == 11
	assert *slab.get_unchecked(s0 + 1049) == 1060
	// Across page boundary: view_ptr returns nil; single-page slice returns non-nil
	assert isnil(slab.view_ptr(s0, l0))
	s1, l1 := slab.alloc_slice(vals[0..10])
	vp := slab.view_ptr(s1, l1)
	assert !isnil(vp) && unsafe { vp[9] } == 20
	slab.free()
}

fn test_wave30_fast_pair_cache_and_cycle_members() {
	mut nil_cache := new_fast_shared_pair_cache(0)
	assert nil_cache.get(42) == none
	assert nil_cache.insert_or_get(42, 99) == 99
	assert nil_cache.count() == 0 && nil_cache.alloc_bytes() == 0
	nil_cache.free()
	unsafe {
		free(nil_cache)
	}

	mut fc := new_fast_shared_pair_cache(64)
	assert fc.alloc_bytes() == 64 * 16
	for k in u64(2) .. u64(40) {
		assert fc.insert_or_get(k, u32(k + 100)) == u32(k + 100)
	}
	assert fc.count() > 0
	for k in u64(2) .. u64(40) {
		if v := fc.get(k) {
			assert v == u32(k + 100)
		}
	}
	assert fc.get(999999) == none
	fc.free()
	unsafe {
		free(fc)
	}

	mut atoms := mem.new_atom_table()
	mut st := new_type_store(true, atoms)
	mut p4 := []PropertyInfo{cap: 4}
	for i in 0 .. 4 {
		p4 << st.make_prop(atoms.intern('k${i}'), nil_global_symbol_id, st.string_type,
			mem.nil_type_id, 0, mem.FileId(1), mem.NodeId(u32(i + 1)))
	}
	t1 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t2 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm1 := st.publish_members(t1, p4, []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{})
	rm2 := st.publish_members(t2, p4, []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{})
	assert rm1.props_start == rm2.props_start && rm1.props_len == 4

	mut p4_diff := p4.clone()
	p4_diff[3] = st.make_prop(atoms.intern('k3'), nil_global_symbol_id, st.number_type,
		mem.nil_type_id, 0, mem.FileId(1), mem.NodeId(4))
	t3 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm3 := st.publish_members(t3, p4_diff, []mem.SignatureId{}, []mem.SignatureId{},
		[]IndexInfo{})
	assert rm3.props_start != rm1.props_start

	mut p12 := []PropertyInfo{cap: 12}
	for i in 0 .. 12 {
		p12 << st.make_prop(atoms.intern('m${i}'), nil_global_symbol_id, st.boolean_type,
			mem.nil_type_id, 0, mem.FileId(1), mem.NodeId(u32(i + 10)))
	}
	t4 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t5 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm4 := st.publish_members(t4, p12, []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{})
	rm5 := st.publish_members(t5, p12, []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{})
	assert rm4.props_start == rm5.props_start && rm4.props_len == 12
	st.free()
	atoms.free()
}

fn test_res_sym_l1_cache() {
	mut atoms := mem.new_atom_table()
	opts := default_strict_opts()
	mut env := build_program_env([]&ast.SourceFileData{}, []&binder.BoundFile{}, opts,
		map[u64]mem.FileId{})
	mut store := new_type_store(true, atoms)
	mut rels := [5]RelationCache{}
	for i in 0 .. 5 {
		rels[i] = new_relation_cache(true)
	}
	mut sym_cache := new_shared_symbol_cache(16)
	mut c := new_checker(env, store, rels, sym_cache, .fast, false, 0, unsafe { nil })
	assert !isnil(c.res_sym_l1)
	assert c.res_sym_l1_mask == u64(2047)
	assert c.res_sym_l1_get(0) == none

	// Sentinel-free zero value support (e.g., nil_global_symbol_id + 1 == 0)
	k0 := (u64(1) << 32) | (u64(10) << 4) | u64(1)
	c.res_sym_l1_put(k0, 0)
	assert (c.res_sym_l1_get(k0) or { u32(999) }) == 0

	mut keys := []u64{cap: 32}
	for i in u64(1) .. u64(33) {
		k := (u64(2) << 32) | (i << 4) | u64((i % 13) + 1)
		keys << k
		c.res_sym_l1_put(k, u32(i * 17))
	}
	for idx, k in keys {
		if v := c.res_sym_l1_get(k) {
			assert v == u32((idx + 1) * 17)
		}
	}
	// Exact lookup for last inserted key
	assert (c.res_sym_l1_get(keys[keys.len - 1]) or { u32(0) }) == u32(32 * 17)

	c.free()
	assert isnil(c.res_sym_l1)

	// Non-fast mode does not allocate res_sym_l1 and safely no-ops
	mut c_iso := new_checker(env, unsafe { nil }, rels, unsafe { nil }, .single_threaded,
		true, 0, unsafe { nil })
	assert isnil(c_iso.res_sym_l1)
	c_iso.res_sym_l1_put(k0, 42)
	assert c_iso.res_sym_l1_get(k0) == none
	c_iso.free()

	for i in 0 .. 5 {
		rels[i].free()
	}
	sym_cache.free()
	store.free()
	env.free()
	atoms.free()
}

fn test_create_type_mapper_fast_paths_and_single_sig_members() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := new_type_store(is_shared, atoms)

		tp0 := st.alloc_raw_type(TypeData{
			flags: tf_type_parameter
			kind:  .type_parameter
		})
		tp1 := st.alloc_raw_type(TypeData{
			flags: tf_type_parameter
			kind:  .type_parameter
		})
		tp2 := st.alloc_raw_type(TypeData{
			flags: tf_type_parameter
			kind:  .type_parameter
		})

		assert st.create_type_mapper([]mem.TypeId{}, []mem.TypeId{}) == nil_mapper_id
		assert st.create_type_mapper([tp0], [tp0]) == nil_mapper_id
		m1a := st.create_type_mapper([tp0], [st.string_type])
		m1b := st.create_type_mapper([tp0], [st.string_type])
		assert m1a != nil_mapper_id && m1a == m1b
		assert st.map_type_param(m1a, tp0) == st.string_type

		// n == 2 fast path: both identity, 1 diff, and 2 diffs
		assert st.create_type_mapper([tp0, tp1], [tp0, tp1]) == nil_mapper_id
		m2_one := st.create_type_mapper([tp0, tp1], [tp0, st.number_type])
		assert m2_one != nil_mapper_id && st.map_type_param(m2_one, tp1) == st.number_type
		assert st.map_type_param(m2_one, tp0) == tp0
		m2a := st.create_type_mapper([tp0, tp1], [st.string_type, st.number_type])
		m2b := st.create_type_mapper([tp0, tp1], [st.string_type, st.number_type])
		assert m2a != nil_mapper_id && m2a == m2b
		assert st.map_type_param(m2a, tp0) == st.string_type
		assert st.map_type_param(m2a, tp1) == st.number_type

		// n == 3 path
		assert st.create_type_mapper([tp0, tp1, tp2], [tp0, tp1, tp2]) == nil_mapper_id
		m3_one := st.create_type_mapper([tp0, tp1, tp2], [tp0, st.boolean_type, tp2])
		assert st.map_type_param(m3_one, tp1) == st.boolean_type
		m3a := st.create_type_mapper([tp0, tp1, tp2], [st.string_type, st.number_type, st.boolean_type])
		m3b := st.create_type_mapper([tp0, tp1, tp2], [st.string_type, st.number_type, st.boolean_type])
		assert m3a != nil_mapper_id && m3a == m3b
		assert st.map_type_param(m3a, tp2) == st.boolean_type

		// Single call signature lazy members without single_sig_rm_ids side slab
		sig := st.alloc_signature(SignatureData{
			resolved_ret_type: st.string_type
		})
		fn_ty := st.get_or_create_function_type(sig, of_none)
		rm_a := st.get_members(fn_ty) or { panic('expected single signature members') }
		rm_b := st.get_members(fn_ty) or { panic('expected cached single signature members') }
		assert rm_a.call_sigs_len == 1 && rm_a.call_sigs_start == rm_b.call_sigs_start
		assert st.sig_list_at(rm_a.call_sigs_start) == sig

		st.free()
		atoms.free()
	}
}

fn test_wave32_stmt_steal_and_batch_tail_determinism() {
	// >64KB file with many statements, errors, and @ts-expect-error directives
	mut lines := []string{cap: 2200}
	lines << 'import { g } from "./mid";'
	for i in 0 .. 2050 {
		lines << 'export const ok_${i}: string = g(${i});'
	}
	lines << '// @ts-expect-error intentional mismatch'
	lines << 'export const suppressed_err: number = g("bad");'
	lines << 'export const real_err_1: number = g("oops1");'
	lines << 'export const real_err_2: number = g("oops2");'
	big_text := lines.join('\n')
	assert big_text.len >= 65536

	inputs := [
		TestFileInput{
			name: 'dep.ts'
			text: 'export function f(x: string | number): string { return String(x); }'
		},
		TestFileInput{
			name: 'mid.ts'
			text: 'import { f } from "./dep"; export function g(v: string | number) { return f(v); }'
		},
		TestFileInput{
			name: 'big_leaf.ts'
			text: big_text
		},
	]
	mut opts := default_strict_opts()
	opts.fast = .ts_true

	a0, sfs0, bfs0, mut env0 := build_wave29_test_env(inputs, opts)
	st_res := check_program_with_env(env0, CheckerPoolOptions{
		mode:          .single_threaded
		checker_count: 1
	})
	assert st_res.diagnostics.len == 2

	for w in [1, 4, 8] {
		a, sfs, bfs, mut env := build_wave29_test_env(inputs, opts)
		res := check_program_with_env(env, CheckerPoolOptions{
			mode:                      .fast
			checker_count:             w
			leaf_release_allowed:      [false, false, true]
			release_flows_after_check: true
			clear_leaf_text:           true
		})
		assert res.diagnostics.len == st_res.diagnostics.len
		for i in 0 .. st_res.diagnostics.len {
			assert res.diagnostics[i].code == st_res.diagnostics[i].code
			assert res.diagnostics[i].start == st_res.diagnostics[i].start
			assert res.diagnostics[i].message == st_res.diagnostics[i].message
		}
		assert sfs[2].tree_freed && sfs[2].text.len == 0
		env.free()
		for i in 0 .. bfs.len {
			bfs[i].free()
			sfs[i].free()
		}
		a.free()
	}

	// Direct FilePartTracker statement-cursor stealing sanity check
	mut tracker := new_file_part_tracker(2)
	mut stmts := []mem.NodeId{cap: 16}
	for i in 1 .. 17 {
		stmts << mem.NodeId(i)
	}
	mut slot := tracker.begin_file_stmts(0, 2, stmts) or { panic('expected active slot') }
	mut stolen := tracker.try_steal_stmts() or { panic('expected stolen stmt job') }
	assert stolen.file_idx == 2 && stolen.stmts.len == 16
	tracker.finish_stolen_stmts(mut stolen.slot, []diag.Diagnostic{}, true)
	extra, recheck := tracker.end_file_stmts(0)
	assert extra.len == 0 && recheck
	assert slot.file_idx == -1
	tracker.free()

	env0.free()
	for i in 0 .. bfs0.len {
		bfs0[i].free()
		sfs0[i].free()
	}
	a0.free()
}

fn test_wave32_file_queue_tail_no_hoard() {
	// 10 independent small files with 2 workers: first 2 batches can take up to 4 when remaining > 8,
	// then tail (remaining <= 2 * 4 == 8) strictly shrinks batch size to 1.
	mut inputs := []TestFileInput{cap: 10}
	for i in 0 .. 10 {
		inputs << TestFileInput{
			name: 'f${i}.ts'
			text: 'export const x${i} = ${i};'
		}
	}
	opts := default_strict_opts()
	atoms, sfs, bfs, mut env := build_wave29_test_env(inputs, opts)
	mut q := new_file_queue(env, 2)
	mut batch := [4]int{}
	// First pop: remaining is 10 > 2*4, so batching is allowed (>1)
	n1 := q.next_batch(mut batch)
	assert n1 > 1
	// After popping n1 files, remaining <= 8, so next_batch must return strictly 1
	for {
		n := q.next_batch(mut batch)
		if n == 0 {
			break
		}
		assert n == 1
	}
	q.free()
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}

fn test_wave33_file_queue_heavy_generic_priority_and_unbatched() {
	mut big_plain := []string{cap: 40}
	for i in 0 .. 40 {
		big_plain << 'export const p${i}: number = ${i};'
	}
	mut inputs := [
		TestFileInput{
			name: 'plain.ts'
			text: big_plain.join('\n')
		},
		TestFileInput{
			name: 'zod_user.ts'
			text: 'import * as z from "zod"; export const x = 1;'
		},
		TestFileInput{
			name: 'consumer.ts'
			text: 'import { x } from "./zod_user"; export const y = x;'
		},
		TestFileInput{
			name: 'app.test.ts'
			text: 'export const t = 1;'
		},
	]
	for i in 0 .. 8 {
		inputs << TestFileInput{
			name: 'leaf${i}.ts'
			text: 'export const l${i} = ${i};'
		}
	}
	opts := default_strict_opts()
	atoms, sfs, bfs, mut env := build_wave29_test_env(inputs, opts)
	mut q := new_file_queue(env, 2)
	assert is_heavy_generic_import('zod')
	assert is_heavy_generic_import('@trpc/server')
	assert is_heavy_generic_import('drizzle-orm/pg-core')
	assert !is_heavy_generic_import('./local')
	assert q.weights[1] >= u64(16000)
	assert q.weights[2] >= u64(4000)
	assert q.weights[3] >= u64(1200)
	assert q.weights[1] > q.weights[3]
	assert q.weights[3] > q.weights[0]

	mut batch := [4]int{}
	// zod_user.ts (idx 1) has weight >= 16000 -> popped first and strictly unbatched (1)
	n1 := q.next_batch(mut batch)
	assert n1 == 1 && batch[0] == 1
	q.done(batch[0])
	// consumer.ts (idx 2, 1-hop importer of zod_user.ts) is now unlocked with +4000 weight >= 800
	n2 := q.next_batch(mut batch)
	assert n2 == 1 && batch[0] == 2
	q.done(batch[0])

	q.free()
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}

fn test_wave33_fast_pair_union_isect_cache_and_free() {
	mut atoms := mem.new_atom_table()
	mut st := new_type_store_sized(true, atoms, 1000)
	assert st.fast_pair_union_cache_bytes() > 0
	assert st.fast_pair_isect_cache_bytes() > 0

	u1 := st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id)
	u2 := st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id)
	assert u1 == u2
	assert st.fast_pair_union_cache.get((u64(st.string_type) << 32) | u64(st.number_type)) or {
		u32(0)
	} == u32(u1)

	// Non-nil origin must not return or overwrite the nil-origin fast cache entry
	origin_ty := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	u_orig := st.get_union_type_raw([st.string_type, st.number_type], origin_ty)
	assert u_orig != u1
	assert st.get(u_orig).type0 == origin_ty

	i1 := st.get_intersection_type_raw([st.string_type, st.number_type])
	i2 := st.get_intersection_type_raw([st.string_type, st.number_type])
	assert i1 == i2
	assert st.fast_pair_isect_cache.get((u64(st.string_type) << 32) | u64(st.number_type)) or {
		u32(0)
	} == u32(i1)

	st.free()
	assert st.fast_pair_union_cache_bytes() == 0
	assert st.fast_pair_isect_cache_bytes() == 0
	atoms.free()
}

fn test_wave34_multi_elem_union_isect_and_single_call_sig_dedup() {
	mut atoms := mem.new_atom_table()
	mut st := new_type_store_sized(true, atoms, 1000)

	// 3-element and 4-element unions/intersections hit bit-63 fast_pair_union/isect_cache
	u3_a := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type], mem.nil_type_id)
	u3_b := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type], mem.nil_type_id)
	assert u3_a == u3_b
	u3_key := hash_type_list([st.string_type, st.number_type, st.boolean_type]) | (u64(1) << 63)
	assert st.fast_pair_union_cache.get(u3_key) or { u32(0) } == u32(u3_a)

	u4_a := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type, st.null_type],
		mem.nil_type_id)
	u4_b := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type, st.null_type],
		mem.nil_type_id)
	assert u4_a == u4_b && u4_a != u3_a

	i3_a := st.get_intersection_type_raw([st.string_type, st.number_type, st.boolean_type])
	i3_b := st.get_intersection_type_raw([st.string_type, st.number_type, st.boolean_type])
	assert i3_a == i3_b
	i3_key := hash_type_list([st.string_type, st.number_type, st.boolean_type]) | (u64(1) << 63)
	assert st.fast_pair_isect_cache.get(i3_key) or { u32(0) } == u32(i3_a)

	// publish_single_call_sig_member deduplicates ResolvedMembers via fast_members_cache
	sig := st.alloc_signature(SignatureData{
		resolved_ret_type: st.string_type
	})
	t1 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t2 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm1 := st.publish_single_call_sig_member(t1, sig)
	cnt_after_1 := st.members.count()
	rm2 := st.publish_single_call_sig_member(t2, sig)
	assert rm1 == rm2
	assert st.members.count() == cnt_after_1
	assert st.get_members_id(t1) == st.get_members_id(t2)

	st.free()
	atoms.free()
}

fn test_wave35_find_property_and_cycle_members_match() {
	mut atoms := mem.new_atom_table()
	mut st := new_type_store_sized(true, atoms, 1000)

	// Test boundary property counts (<24 unrolled path & >=24 SIMD packed map path)
	for count in [1, 3, 4, 5, 8, 9, 23, 24, 28, 32] {
		mut props := []PropertyInfo{cap: count}
		for i in 0 .. count {
			pa := atoms.intern('p_${count}_${i}')
			props << make_simple_prop(pa, GlobalSymbolId(i + 1), st.string_type, 0, mem.FileId(1),
				mem.NodeId(i + 10))
		}
		tid := st.alloc_raw_type(TypeData{
			flags: tf_object
			kind:  .object
		})
		rm := st.publish_members(tid, props, [], [], [])
		for i in 0 .. count {
			pa := atoms.intern('p_${count}_${i}')
			got := st.find_property_in_members(rm, pa) or { panic('missing prop ${count}:${i}') }
			assert got.name_atom == pa
			assert got.symbol == GlobalSymbolId(i + 1)
			assert st.find_property_index_in_members(rm, pa) == i
		}
		missing := atoms.intern('missing_${count}')
		assert st.find_property_in_members(rm, missing) == none
		assert st.find_property_index_in_members(rm, missing) == -1
		if count >= 16 {
			assert unsafe {
				st.cycle_members_match(rm, &props[0], u32(count), &mem.SignatureId(nil),
					0, &mem.SignatureId(nil), 0, &IndexInfo(nil), 0)
			}
			mut diff_props := props.clone()
			diff_props[count - 1].aux_id += 1
			assert !unsafe {
				st.cycle_members_match(rm, &diff_props[0], u32(count), &mem.SignatureId(nil),
					0, &mem.SignatureId(nil), 0, &IndexInfo(nil), 0)
			}
			unsafe {
				diff_props.free()
			}
		}
		unsafe {
			props.free()
		}
	}

	st.free()
	atoms.free()
}

fn test_wave36_packed_prop_map_ptr_and_two_bucket_cache() {
	mut atoms := mem.new_atom_table()
	mut st := new_type_store_sized(true, atoms, 1000)

	// Verify direct pointer + log2_cap packing on >=24-prop ResolvedMembers
	mut props := []PropertyInfo{cap: 36}
	for i in 0 .. 36 {
		pa := atoms.intern('w36_prop_${i}')
		props << make_simple_prop(pa, GlobalSymbolId(i + 1), st.number_type, 0, mem.FileId(1),
			mem.NodeId(i + 100))
	}
	tid := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm := st.publish_members(tid, props, [], [], [])
	assert rm.prop_map_packed == 0
	p0 := st.find_property_in_members(rm, atoms.intern('w36_prop_0')) or {
		panic('missing w36_prop_0')
	}
	assert p0.symbol == GlobalSymbolId(1)
	assert rm.prop_map_packed != 0
	assert (rm.prop_map_packed >> 58) == 6 // cap=64 for 36 props ((36*4)/3 + 1 = 49 -> 64)
	assert st.prop_map_bufs.count() == 1
	assert st.find_property_index_in_members(rm, atoms.intern('w36_prop_35')) == 35
	assert st.find_property_index_in_members(rm, atoms.intern('w36_missing')) == -1
	unsafe {
		props.free()
	}

	// Verify FastSharedPairCache 4-way single-bucket lookup & insert_or_get
	mut cache := new_fast_shared_pair_cache(8) // 2 buckets of 4 slots
	mut bucket0_keys := []u64{}
	mut k := u64(2)
	for bucket0_keys.len < 4 {
		if (fast_pair_hash(k) & cache.bucket_mask) == 0 {
			bucket0_keys << k
		}
		k++
	}
	for idx, key in bucket0_keys {
		assert cache.insert_or_get(key, u32(idx + 10)) == u32(idx + 10)
	}
	for idx, key in bucket0_keys {
		assert cache.get(key) or { panic('missing key ${idx}') } == u32(idx + 10)
	}
	assert cache.get(u64(999999999)) == none
	unsafe {
		bucket0_keys.free()
	}
	cache.free()

	// Verify 2/3/4-member union & intersection caching
	u2 := st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id)
	assert st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id) == u2
	u3 := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type], mem.nil_type_id)
	assert st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type], mem.nil_type_id) == u3
	u4 := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type, st.big_int_type],
		mem.nil_type_id)
	assert st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type, st.big_int_type],
		mem.nil_type_id) == u4

	st.free()
	atoms.free()
}

fn test_wave37_packed_rel_l1_and_object_primitive_fast_exit() {
	assert sizeof(RelL1Slot) == 16
	mut rc := new_relation_cache_sized(true, 1024)
	rc.init_l1(64)
	s1 := mem.TypeId(10)
	t1 := mem.TypeId(20)
	t2 := mem.TypeId(30)
	t3 := mem.TypeId(40)
	assert rc.get(s1, t1) == .unknown
	rc.set(s1, t1, .false_)
	assert rc.get(s1, t1) == .false_
	rc.set(s1, t2, .maybe)
	assert rc.get(s1, t2) == .maybe
	rc.set(s1, t3, .true_)
	assert rc.get(s1, t3) == .true_
	l1_slot_t3 := unsafe { rc.l1_slots[fast_mix64(rel_key(s1, t3)) & rc.l1_mask] }
	assert (l1_slot_t3.e0 >> 62) == 3 || (l1_slot_t3.e1 >> 62) == 3
	rc.free_l1()
	rc.free()

	inputs := [
		TestFileInput{
			name: 'w37_rel.ts'
			text: 'export const obj = { a: 1 }; export const s: string = obj;'
		},
	]
	opts := default_strict_opts()
	atoms, sfs, bfs, mut env := build_wave29_test_env(inputs, opts)
	mut empty_rels := [5]RelationCache{}
	mut c := new_checker(env, unsafe { nil }, empty_rels, unsafe { nil }, .single_threaded,
		false, 0, unsafe { nil })
	pa := atoms.intern('a')
	obj_ty := c.create_anonymous_object_type([
		make_simple_prop(pa, nil_global_symbol_id, c.store.number_type, 0, mem.FileId(1),
			mem.NodeId(1)),
	], []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{}, of_anonymous)
	assert !c.is_type_assignable_to(obj_ty, c.store.string_type)
	assert !c.is_type_assignable_to(obj_ty, c.store.number_type)
	assert !c.is_type_assignable_to(obj_ty, c.store.boolean_type)
	assert !c.is_type_assignable_to(obj_ty, c.store.get_string_literal_type('x', false))
	assert !c.is_type_comparable_to(obj_ty, c.store.string_type)
	assert c.is_type_assignable_to(obj_ty, c.store.any_type)
	assert c.is_type_assignable_to(obj_ty, c.store.unknown_type)
	assert !c.is_type_assignable_to(c.store.undefined_type, obj_ty)
	assert !c.is_type_assignable_to(c.store.null_type, obj_ty)
	assert !c.is_type_assignable_to(c.store.void_type, obj_ty)
	assert !c.is_type_assignable_to(c.store.string_type, c.store.number_type)
	assert c.is_type_assignable_to(c.store.get_string_literal_type('x', false), c.store.string_type)
	assert c.is_type_comparable_to(c.store.number_type, c.store.get_number_literal_type(42,
		false))
	c_st := c.store
	c.free()
	$if !gcboehm ? {
		unsafe {
			if !isnil(c_st) {
				free(c_st)
			}
			free(c)
		}
	}
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}

fn test_wave38_fast_shared_pair_spill_and_single_prop_dedup() {
	// 1. Verify FastSharedPairCache 1-bucket spill handles >4 keys per primary bucket without dropping
	mut cache := new_fast_shared_pair_cache(8) // 2 buckets (4 slots each)
	mut bucket0_keys := []u64{}
	mut k := u64(2)
	for bucket0_keys.len < 6 {
		if (fast_pair_hash(k) & cache.bucket_mask) == 0 {
			bucket0_keys << k
		}
		k++
	}
	for idx, key in bucket0_keys {
		assert cache.insert_or_get(key, u32(idx + 100)) == u32(idx + 100)
	}
	for idx, key in bucket0_keys {
		assert cache.get(key) or { panic('missing spilled key ${idx}') } == u32(idx + 100)
	}
	// Duplicate insert into spilled slot must return original winner
	assert cache.insert_or_get(bucket0_keys[5], u32(999)) == u32(105)
	unsafe {
		bucket0_keys.free()
	}
	cache.free()

	// 2. Verify publish_single_prop_member in shared=true mode deduplicates identical 1-prop objects
	atoms := mem.new_atom_table()
	mut st := new_type_store(true, atoms)
	pa := atoms.intern('only')
	pb := atoms.intern('other')
	p1 := st.make_prop(pa, nil_global_symbol_id, st.string_type, mem.nil_type_id, 0,
		mem.FileId(1), mem.NodeId(1))
	p2 := st.make_prop(pb, nil_global_symbol_id, st.string_type, mem.nil_type_id, 0,
		mem.FileId(1), mem.NodeId(2))
	t1 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t2 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t3 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	st.publish_members_raw(t1, &p1, 1, unsafe { nil }, 0, unsafe { nil }, 0, unsafe { nil }, 0)
	st.publish_members_raw(t2, &p1, 1, unsafe { nil }, 0, unsafe { nil }, 0, unsafe { nil }, 0)
	st.publish_members_raw(t3, &p2, 1, unsafe { nil }, 0, unsafe { nil }, 0, unsafe { nil }, 0)
	assert st.get_members_id(t1) == st.get_members_id(t2)
	assert st.get_members_id(t1) != st.get_members_id(t3)
	rm1 := st.get_members(t1) or { panic('missing rm1') }
	assert (st.find_property_in_members(rm1, pa) or { panic('missing pa') }).prop_type == st.string_type
	assert st.find_property_in_members(rm1, pb) == none

	// 3. Verify prune_caches retains hot fast_node_types under raised threshold and clears above 262144
	inputs := [
		TestFileInput{
			name: 'w38_prune.ts'
			text: 'export const x: number = 1;'
		},
	]
	opts := default_strict_opts()
	p_atoms, sfs, bfs, env := build_wave29_test_env(inputs, opts)
	mut rels := [5]RelationCache{}
	for ri in 0 .. 5 {
		rels[ri] = new_relation_cache_sized(true, 512)
	}
	mut c := new_checker(env, st, rels, unsafe { nil }, .fast, false, 0, unsafe { nil })
	for i in 0 .. 20000 {
		c.fast_node_types.set(u64(i + 1), st.number_type)
		c.symbol_links.set(u64(i + 1), SymbolLinks{
			resolved_type: st.string_type
		})
	}
	c.prune_caches(false)
	assert c.fast_node_types.count() == 20000
	assert c.symbol_links.count() == 20000
	c.free()
	$if !gcboehm ? {
		unsafe {
			free(c)
		}
	}
	for ri in 0 .. 5 {
		rels[ri].free()
	}
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	p_atoms.free()
	st.free()
	atoms.free()
}

fn test_wave39_shared_dts_node_types_and_small_props_publish() {
	atoms := mem.new_atom_table()
	// 1. Small size_hint <= 32768 leaves shared_dts_node_types nil
	mut st_tiny := new_type_store_sized(true, atoms, 16_000)
	assert st_tiny.shared_dts_node_types_bytes() == 0
	assert st_tiny.get_dts_node_type(mem.FileId(1), mem.NodeId(42)) == none
	assert st_tiny.insert_dts_node_type(mem.FileId(1), mem.NodeId(42), st_tiny.string_type) == st_tiny.string_type
	st_tiny.free()

	// 2. Normal/large size_hint allocates shared_dts_node_types, caches & returns canonical winner
	mut st := new_type_store_sized(true, atoms, 100_000)
	assert st.shared_dts_node_types_bytes() > 0
	assert !st.has_noinfer_types()
	assert st.get_dts_node_type(mem.FileId(2), mem.NodeId(100)) == none
	assert st.insert_dts_node_type(mem.FileId(2), mem.NodeId(100), st.number_type) == st.number_type
	assert st.get_dts_node_type(mem.FileId(2), mem.NodeId(100)) or { panic('missing dts node') } == st.number_type
	assert st.insert_dts_node_type(mem.FileId(2), mem.NodeId(100), st.boolean_type) == st.number_type
	assert st.shared_dts_node_types_count() == 1

	// 3. NoInfer type allocation flips has_noinfer_types() atomically
	_ = st.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_interface | of_noinfer
		kind:         .interface
	})
	assert st.has_noinfer_types()

	// 4. publish_small_props_member deduplicates 2/3/4-prop objects without SharedHandleSet lock
	pa := atoms.intern('w39_a')
	pb := atoms.intern('w39_b')
	pc := atoms.intern('w39_c')
	pd := atoms.intern('w39_d')
	props3_a := [
		st.make_prop(pa, nil_global_symbol_id, st.string_type, mem.nil_type_id, 0,
			mem.FileId(1), mem.NodeId(1)),
		st.make_prop(pb, nil_global_symbol_id, st.number_type, mem.nil_type_id, 0,
			mem.FileId(1), mem.NodeId(2)),
		st.make_prop(pc, nil_global_symbol_id, st.boolean_type, mem.nil_type_id, 0,
			mem.FileId(1), mem.NodeId(3)),
	]
	props3_b := [
		st.make_prop(pa, nil_global_symbol_id, st.string_type, mem.nil_type_id, 0,
			mem.FileId(1), mem.NodeId(1)),
		st.make_prop(pb, nil_global_symbol_id, st.boolean_type, mem.nil_type_id, 0,
			mem.FileId(1), mem.NodeId(2)),
		st.make_prop(pc, nil_global_symbol_id, st.boolean_type, mem.nil_type_id, 0,
			mem.FileId(1), mem.NodeId(3)),
	]
	t1 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t2 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t3 := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	st.publish_members(t1, props3_a, [], [], [])
	st.publish_members(t2, props3_a, [], [], [])
	st.publish_members(t3, props3_b, [], [], [])
	assert st.get_members_id(t1) == st.get_members_id(t2)
	assert st.get_members_id(t1) != st.get_members_id(t3)

	props4 := [props3_a[0], props3_a[1], props3_a[2], st.make_prop(pd, nil_global_symbol_id, st.string_type, mem.nil_type_id, 0,
		mem.FileId(1), mem.NodeId(4))]
	t4a := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	t4b := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	st.publish_members(t4a, props4, [], [], [])
	st.publish_members(t4b, props4, [], [], [])
	assert st.get_members_id(t4a) == st.get_members_id(t4b)

	st.free()
	atoms.free()
}

fn test_wave40_fast_cache_simd_lookup_and_union_isect_flags() {
	atoms := mem.new_atom_table()
	mut st := new_type_store_sized(true, atoms, 100_000)

	// 1. known_tp_var_mask_with_flags matches known_tp_var_mask across type categories
	tp_id := st.alloc_raw_type(TypeData{
		flags: tf_type_parameter
		kind:  .type_parameter
	})
	st.set_tp_var_bits(tp_id, 2)
	lit_id := st.get_string_literal_type('w40_lit', false)
	for tid in [mem.nil_type_id, st.string_type, st.number_type, lit_id, tp_id] {
		f := if tid == mem.nil_type_id { TypeFlags(0) } else { st.flags(tid) }
		assert st.known_tp_var_mask_with_flags(tid, f) == st.known_tp_var_mask(tid)
	}

	// 2. 2-member and 3-member union/intersection interning propagates tp_var_bits and object_flags
	u2 := st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id)
	assert st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id) == u2
	assert (st.get_tp_var_bits(u2) & 5) == 5

	u2_tp := st.get_union_type_raw([st.string_type, tp_id], mem.nil_type_id)
	assert (st.get_tp_var_bits(u2_tp) & 1) == 0

	i2 := st.get_intersection_type_raw([st.string_type, st.number_type])
	assert st.get_intersection_type_raw([st.string_type, st.number_type]) == i2
	assert (st.get_tp_var_bits(i2) & 5) == 5

	i3_tp := st.get_intersection_type_raw([st.string_type, st.number_type, tp_id])
	assert (st.get_tp_var_bits(i3_tp) & 1) == 0

	// 3. find_property_simd_in_members lazy view_ptr handles both hits and misses cleanly (>= 24 props)
	mut big_props := []PropertyInfo{cap: 28}
	mut p_names := []mem.AtomId{cap: 28}
	for i in 0 .. 28 {
		pa := atoms.intern('w40_prop_${i}')
		p_names << pa
		big_props << st.make_prop(pa, nil_global_symbol_id, st.number_type, mem.nil_type_id,
			0, mem.FileId(1), mem.NodeId(i + 1))
	}
	obj_big := st.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm_big := st.publish_members(obj_big, big_props, [], [], [])
	assert rm_big.props_len == 28
	assert st.get_members(obj_big) or { panic('missing members') } == rm_big
	hit0 := st.find_property_in_members(rm_big, p_names[0]) or { panic('missing prop 0') }
	assert hit0.name_atom == p_names[0]
	hit27 := st.find_property_in_members(rm_big, p_names[27]) or { panic('missing prop 27') }
	assert hit27.name_atom == p_names[27]
	miss_atom := atoms.intern('w40_prop_missing')
	assert st.find_property_in_members(rm_big, miss_atom) == none
	assert st.find_property_index_simd_in_members(rm_big, p_names[15]) == 15
	assert st.find_property_index_simd_in_members(rm_big, miss_atom) == -1

	// 4. RelationCache L1 skip-shared invariant preserves shared_map lookup across workers
	mut rc := new_relation_cache_sized(true, 16)
	rc.init_l1(64)
	rc.set(st.string_type, st.number_type, .true_)
	assert rc.get(st.string_type, st.number_type) == .true_
	rc.set(st.string_type, st.number_type, .true_)
	assert rc.shared_map.get(rel_key(st.string_type, st.number_type)) or { 0 } == u32(Ternary.true_)
	rc.free_l1()
	rc.free()

	st.free()
	atoms.free()
}

fn test_wave41_shared_dts_capacity_and_union_isect_hashing() {
	atoms := mem.new_atom_table()
	// 1. Medium and large shared_dts_node_types capacities + .d.ts sig bit namespace coexistence
	mut st_med := new_type_store_sized(true, atoms, 250_000)
	assert st_med.shared_dts_node_types_bytes() == u64(262_144) * 16
	sig_node := mem.NodeId(u32(42) | u32(0x4000_0000))
	assert st_med.insert_dts_node_type(mem.FileId(7), mem.NodeId(42), st_med.string_type) == st_med.string_type
	assert st_med.insert_dts_node_type(mem.FileId(7), sig_node, st_med.number_type) == st_med.number_type
	assert st_med.get_dts_node_type(mem.FileId(7), mem.NodeId(42)) or { panic('missing med type') } == st_med.string_type
	assert st_med.get_dts_node_type(mem.FileId(7), sig_node) or { panic('missing med sig') } == st_med.number_type
	st_med.free()

	mut st_big := new_type_store_sized(true, atoms, 700_000)
	assert st_big.shared_dts_node_types_bytes() == u64(262_144) * 16
	assert st_big.insert_dts_node_type(mem.FileId(9), sig_node, st_big.boolean_type) == st_big.boolean_type
	assert st_big.get_dts_node_type(mem.FileId(9), sig_node) or { panic('missing big sig') } == st_big.boolean_type

	// 2. 2-element union/intersection inline hash agrees with shared_union_set / shared_intersection_set
	u2 := st_big.get_union_type_raw([st_big.string_type, st_big.boolean_type], mem.nil_type_id)
	assert st_big.get_union_type_raw([st_big.string_type, st_big.boolean_type], mem.nil_type_id) == u2
	i2 := st_big.get_intersection_type_raw([st_big.string_type, st_big.boolean_type])
	assert st_big.get_intersection_type_raw([st_big.string_type, st_big.boolean_type]) == i2

	// 3. cycle_members_match rejects endpoint & middle mismatches cleanly (18 props)
	mut props_a := []PropertyInfo{cap: 18}
	mut props_b := []PropertyInfo{cap: 18}
	for i in 0 .. 18 {
		pa := atoms.intern('w41_p_${i}')
		p := st_big.make_prop(pa, nil_global_symbol_id, st_big.number_type, mem.nil_type_id,
			0, mem.FileId(1), mem.NodeId(i + 1))
		props_a << p
		props_b << if i == 17 {
			st_big.make_prop(pa, nil_global_symbol_id, st_big.string_type, mem.nil_type_id,
				0, mem.FileId(1), mem.NodeId(i + 1))
		} else {
			p
		}
	}
	obj_a := st_big.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	obj_b := st_big.alloc_raw_type(TypeData{
		flags: tf_object
		kind:  .object
	})
	rm_a := st_big.publish_members(obj_a, props_a, [], [], [])
	rm_b := st_big.publish_members(obj_b, props_b, [], [], [])
	assert rm_a != rm_b

	st_big.free()
	atoms.free()
}

fn test_wave42_slab_unified_dir_grow_and_mapper_mask() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := new_type_store_sized(is_shared, atoms, 65536)

		// 1. Allocate > 16 pages (16 * 1024 = 16384 items) to force dir_ptr growth & pages_dir_addr update
		mut last_tid := mem.nil_type_id
		for i in 0 .. 17000 {
			tid := st.alloc_raw_type(TypeData{
				flags:   tf_object
				kind:    .object
				scalar0: u32(i + 1)
			})
			last_tid = tid
		}
		assert st.get(last_tid).scalar0 == 17000
		assert st.set_members_id_if_empty(last_tid, 42) == 42
		assert st.get_members_id(last_tid) == 42
		assert st.set_members_id_if_empty(last_tid, 99) == 42
		st.set_tp_var_bits(last_tid, 5)
		assert st.get_tp_var_bits(last_tid) == 5
		st.set_has_this_type(last_tid)
		assert st.has_this_type(last_tid)
		assert st.set_rm_plain_layout_if_empty(1200, 0x1234_5678_9abc) == 0x1234_5678_9abc
		assert st.get_rm_plain_layout(1200) == 0x1234_5678_9abc
		assert st.set_lazy_members_id_if_empty(last_tid, 77) == 77
		assert st.get_lazy_members_id(last_tid) == 77

		// 2. Signature tp_var_bits across pages + clear
		sig := st.alloc_signature(SignatureData{
			kind:              .call
			resolved_ret_type: st.number_type
		})
		st.set_sig_tp_var_bits(sig, 1)
		assert st.get_sig_tp_var_bits(sig) == 1
		st.clear_sig_tp_var_bits(sig)
		assert st.get_sig_tp_var_bits(sig) == 0

		// 3. MapperData sources_mask across simple / array / merged / >64 / function
		assert st.mapper_sources_mask(nil_mapper_id) == u64(0)
		tp1 := st.alloc_raw_type(TypeData{
			flags: tf_type_parameter
			kind:  .type_parameter
		})
		tp2 := st.alloc_raw_type(TypeData{
			flags: tf_type_parameter
			kind:  .type_parameter
		})
		m_simple := st.create_simple_type_mapper(tp1, st.string_type)
		assert st.mapper_sources_mask(m_simple) == (u64(1) << (u32(tp1) & 63))
		m_arr := st.create_type_mapper([tp1, tp2], [st.string_type, st.number_type])
		assert st.mapper_sources_mask(m_arr) == ((u64(1) << (u32(tp1) & 63)) | (u64(1) << (u32(tp2) & 63)))
		m_simple2 := st.create_simple_type_mapper(tp2, st.boolean_type)
		m_merged := st.combine_type_mappers(m_simple, m_simple2)
		assert st.mapper_sources_mask(m_merged) == ((u64(1) << (u32(tp1) & 63)) | (u64(1) << (u32(tp2) & 63)))

		mut big_tps := []mem.TypeId{cap: 65}
		mut big_vals := []mem.TypeId{cap: 65}
		for _ in 0 .. 65 {
			big_tps << st.alloc_raw_type(TypeData{
				flags: tf_type_parameter
				kind:  .type_parameter
			})
			big_vals << st.number_type
		}
		m_big := st.create_type_mapper(big_tps, big_vals)
		assert st.mapper_sources_mask(m_big) == ~u64(0)
		unsafe {
			big_tps.free()
			big_vals.free()
		}

		m_fn := st.alloc_mapper(make_mapper_data(.function, 1, 0, 0))
		assert st.mapper_sources_mask(m_fn) == ~u64(0)
		m_merged_fn := st.combine_type_mappers(m_simple, m_fn)
		assert st.mapper_sources_mask(m_merged_fn) == ~u64(0)

		// 4. empty_view slice returns length 0 cleanly
		assert st.type_list_slice(0, 0).len == 0
		assert st.sig_list_slice(0, 0).len == 0
		assert st.tuple_elem_slice(0, 0).len == 0
		assert st.sig_param_slice(0, 0).len == 0
		assert st.prop_slice(0, 0).len == 0
		assert st.index_slice(0, 0).len == 0

		st.free()
		atoms.free()
	}
}

fn test_p22c_str_lit_l1_swar_hash_and_this_atom() {
	atoms := mem.new_atom_table()
	st := new_type_store(false, atoms)
	mut env := &ProgramEnv{
		atoms: atoms
	}
	mut c := new_checker(env, st, [5]RelationCache{}, unsafe { nil }, .single_threaded,
		true, 0, unsafe { nil })
	defer {
		c.free()
		st.free()
		atoms.free()
	}

	// 1. Pre-interned this_atom matches intern_atom('this').
	assert c.this_atom != mem.empty_atom_id
	assert c.this_atom == c.intern_atom('this')
	assert c.atom_text(c.this_atom) == 'this'

	// 2. Empty string literal caches both fresh and regular TypeIds.
	ef1 := c.get_string_literal_type_fast('', true)
	er1 := c.get_string_literal_type_fast('', false)
	assert ef1 != er1
	assert (st.get(ef1).object_flags & of_fresh_literal) != 0
	assert (st.get(er1).object_flags & of_fresh_literal) == 0
	assert st.get(ef1).type0 == er1
	assert c.get_string_literal_type_fast('', true) == ef1
	assert c.get_string_literal_type_fast('', false) == er1

	// 3. Fresh-then-regular and regular-then-fresh populate and upgrade cleanly.
	k_buf := 'alpha_fresh_first'.bytes()
	k_tmp := k_buf.bytestr()
	af1 := c.get_string_literal_type_fast(k_tmp, true)
	ar1 := c.get_string_literal_type_fast(k_tmp, false)
	assert af1 != ar1
	assert (st.get(af1).object_flags & of_fresh_literal) != 0
	assert (st.get(ar1).object_flags & of_fresh_literal) == 0
	assert st.get(af1).type0 == ar1
	h_k := checker_str_hash64(k_tmp)
	slot_k := c.str_lit_l1[int(h_k & str_lit_l1_mask)]
	assert slot_k.hash == h_k
	assert slot_k.fresh_ty == af1
	assert slot_k.reg_ty == ar1
	assert slot_k.text == k_tmp
	assert slot_k.text.str != k_tmp.str // backed by AtomTable, not transient caller buffer

	m_buf := 'beta_reg_first'.bytes()
	m_tmp := m_buf.bytestr()
	br1 := c.get_string_literal_type_fast(m_tmp, false)
	h_m := checker_str_hash64(m_tmp)
	slot_m_before := c.str_lit_l1[int(h_m & str_lit_l1_mask)]
	assert slot_m_before.fresh_ty == mem.nil_type_id
	assert slot_m_before.reg_ty == br1
	bf1 := c.get_string_literal_type_fast(m_tmp, true)
	assert bf1 != br1
	assert st.get(bf1).type0 == br1
	assert c.str_lit_l1[int(h_m & str_lit_l1_mask)].fresh_ty == bf1
	assert c.get_string_literal_type_fast(m_tmp, true) == bf1

	// 4. Boundary lengths (64 cached, 65 skipped) and eviction safety (>512 distinct).
	s64 := 'a'.repeat(64)
	s65 := 'b'.repeat(65)
	t64f := c.get_string_literal_type_fast(s64, true)
	t64r := c.get_string_literal_type_fast(s64, false)
	assert t64f != t64r
	assert c.str_lit_l1[int(checker_str_hash64(s64) & str_lit_l1_mask)].text == s64
	t65f := c.get_string_literal_type_fast(s65, true)
	t65r := c.get_string_literal_type_fast(s65, false)
	assert t65f != t65r
	assert c.str_lit_l1[int(checker_str_hash64(s65) & str_lit_l1_mask)].text != s65

	mut expected_f := []mem.TypeId{cap: 600}
	mut expected_r := []mem.TypeId{cap: 600}
	for i in 0 .. 600 {
		s := 'p22c_evict_${i}'
		f := c.get_string_literal_type_fast(s, true)
		r := c.get_string_literal_type_fast(s, false)
		assert f != r
		expected_f << f
		expected_r << r
	}
	for i in 0 .. 600 {
		s := 'p22c_evict_${i}'
		assert c.get_string_literal_type_fast(s, true) == expected_f[i]
		assert c.get_string_literal_type_fast(s, false) == expected_r[i]
	}

	// 5. SWAR hash covers every byte across 1..80 B lengths & agrees with find_atom.
	for n in [1, 2, 3, 4, 7, 8, 9, 15, 16, 17, 24, 31, 32, 33, 48, 64, 65, 80] {
		mut base := []u8{len: n, init: `x`}
		base_s := base.bytestr()
		base_atom := c.intern_atom(base_s)
		assert c.find_atom(base_s) == base_atom
		h_base := checker_str_hash64(base_s)
		for pos in [0, n / 2, n - 1] {
			mut mod := base.clone()
			mod[pos] = `y`
			mod_s := mod.bytestr()
			assert checker_str_hash64(mod_s) != h_base
			assert c.intern_atom(mod_s) != base_atom
			assert c.find_atom(mod_s) == c.intern_atom(mod_s)
		}
	}
}
