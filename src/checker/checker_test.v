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
		}, inp.text, sk, atoms, unsafe { nil })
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
	assert sizeof(TypeData) == 48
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
