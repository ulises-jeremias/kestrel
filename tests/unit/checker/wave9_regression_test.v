module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W9FileSpec {
	name string
	text string
}

fn w9_check_files(specs []W9FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: specs.len}
	mut bfs := []&binder.BoundFile{cap: specs.len}
	for i, sp in specs {
		sk := ast.script_kind_from_file_name(sp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: sp.name
			path:      sp.name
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn w9_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn test_w9_exact_optional_values_and_empty_object() {
	src := '
interface ObjectConstructor {
  values<T>(o: { [s: string]: T } | ArrayLike<T>): T[];
  values(o: {}): any[];
}
declare var Object: ObjectConstructor;
declare const lp: Partial<Record<"a" | "b", "x" | "y">>;
const vals: ("x" | "y")[] = Object.values(lp);
declare const s: string;
if (s === undefined) {}
if (s === null) {}
const emptyIntersection: {} & {} = { a: 1 };
'
	res := w9_check_files([W9FileSpec{ name: 'test.ts', text: src }], w9_strict_opts(),
		.single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w9_yield_contextual_and_branded_postfix() {
	src := '
interface AsyncIterable<T, TReturn = any, TNext = any> {}
type ChunkIndex = number & { __chunkIndex: true };
type Chunk = [ChunkIndex, 1, string];
declare function reg(cb: (idx: ChunkIndex) => AsyncIterable<Chunk, void>): void;
let counter = 0 as ChunkIndex;
reg(async function* (idx) {
  const i = counter++;
  yield [i as ChunkIndex, 1, "ok"];
});
'
	res := w9_check_files([W9FileSpec{ name: 'test.ts', text: src }], w9_strict_opts(),
		.single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w9_instance_type_indexed_access() {
	src := '
type MyInstanceType<T extends abstract new (...args: any) => any> = T extends abstract new (...args: any) => infer R ? R : any;
interface Instance { addEventListener(t: string): void; close(): void; }
type AnyCtor = new (u: string) => Instance;
interface Cfg { EventSource: AnyCtor; }
function f<T extends Cfg>(es: MyInstanceType<T["EventSource"]>, raw: Instance) {
  es.addEventListener("a");
  const x = raw as MyInstanceType<T["EventSource"]>;
  return x;
}
'
	res := w9_check_files([W9FileSpec{ name: 'test.ts', text: src }], w9_strict_opts(),
		.single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w9_base_entity_this_ctor_and_static_props() {
	src := '
class BaseEntity {
  static repoName = "base";
  static getRepo(): string { return BaseEntity.repoName; }
  static create<T extends BaseEntity>(this: { new (): T } & typeof BaseEntity): T {
    this.getRepo();
    return new this();
  }
}
class Post extends BaseEntity {
  id: number = 0;
}
const p = Post.create();
const n: number = p.id;
'
	res := w9_check_files([W9FileSpec{ name: 'test.ts', text: src }], w9_strict_opts(),
		.single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w9_const_conditional_literal_and_aliased_boolean_cfa() {
	src := '
declare const c1: boolean;
declare const c2: boolean;
const st = c1 ? "draft" : c2 ? "open" : "closed";
const okSt: "draft" | "open" | "closed" = st;

function aliased(a: { x: number } | null, b: { y: number } | null) {
  const ok = a && b;
  return ok ? a.x + b.y : 0;
}

function unknownObj(x: unknown): object | null {
  if (!x || typeof x !== "object") {
    return null;
  }
  const o: object = x;
  return o;
}

function loopLet(re: RegExp, s: string) {
  let m;
  while ((m = re.exec(s)) !== null) {
    const first: string = m[0];
    if (!first) break;
  }
}
'
	lib_stub := '
interface RegExpExecArray { [n: number]: string; }
interface RegExp { exec(string: string): RegExpExecArray | null; }
'
	res := w9_check_files([
		W9FileSpec{ name: 'lib.d.ts', text: lib_stub },
		W9FileSpec{ name: 'test.ts', text: src },
	], w9_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w9_generic_overloads_throw_never_and_tuple_length() {
	src := '
type GP = [number, number] & { _b: "g" };
type LP = [number, number] & { _b: "l" };
export function pointFrom<P extends GP | LP>(x: number, y: number): P;
export function pointFrom<P extends GP | LP>(coords: { x: number; y: number }): P;
export function pointFrom<P extends GP | LP>(a: number | { x: number; y: number }, b?: number): P {
  return (typeof a === "object" ? [a.x, a.y] : [a, b!]) as P;
}

const thrower: () => never = () => { throw new Error("boom"); };
const tup: [string?, number?] = [];
tup.length = 0;

interface IteratorObject<T, TReturn = any, TNext = any> { next(): { value: T }; }
type BuiltinIteratorReturn = any;
interface SetIterator<T> extends IteratorObject<T, BuiltinIteratorReturn, unknown> {}
class MySet<T> {
  *values(): SetIterator<T> {
    yield null as any as T;
  }
}
'
	lib_stub := '
interface Error { message: string; }
declare var Error: { new(msg?: string): Error; };
'
	res := w9_check_files([
		W9FileSpec{ name: 'lib.d.ts', text: lib_stub },
		W9FileSpec{ name: 'test.ts', text: src },
	], w9_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w9_enum_bitwise_overloads_and_fast_parity() {
	f_enum := '
export const enum Status {
  Idle = 1,
  Error = 1 << 1,
  InProgress = (1 << 3) | (1 << 4),
}
export type Svc = {
  get<T>(x: string): T;
  get(x: string): unknown { return 0; }
};
'
	f_use := '
import { Status, Svc } from "./defs";
export interface Box { status: Status; }
const b: Box = { status: Status.Idle };
const b2: Box = { status: Status.InProgress };
declare const svc: Svc;
const n: number = svc.get<number>("a");

interface EntryReadonlyMap<K, V> { size: number; }
interface EntryMapCtor { new <K, V>(entries?: readonly (readonly [K, V])[] | null): EntryReadonlyMap<K, V>; }
declare var MyMap: EntryMapCtor;
const mp: EntryReadonlyMap<string, number> = new MyMap([["k", 1]]);

type PredFn<T> = (x: unknown) => x is T;
declare function filterArr<T, S extends T>(xs: T[], pred: (x: T) => x is S): S[];
const nums: string[] = filterArr<string | number, string>(["a", 1], (x): x is string => typeof x === "string");
'
	specs := [
		W9FileSpec{ name: 'defs.ts', text: f_enum },
		W9FileSpec{ name: 'use.ts', text: f_use },
	]
	r_1t := w9_check_files(specs, w9_strict_opts(), .single_threaded, 1)
	r_fast := w9_check_files(specs, w9_strict_opts(), .fast, 4)
	assert r_1t.diagnostics.len == 0, '1T unexpected diagnostics: ${r_1t.diagnostics}'
	assert r_fast.diagnostics.len == 0, 'fast unexpected diagnostics: ${r_fast.diagnostics}'
}

fn test_w9_discriminant_union_prop_split_and_haskey_literals() {
	src := '
type Action = { type: "a"; v: number } | { type: "b"; v: number };
declare const kind: "a" | "b";
const act: Action = { type: kind, v: 1 };

type KeysOf<T> = T extends unknown ? keyof T : never;
type OptTrue<T> = T extends unknown ? { [K in keyof T]?: true } : never;
declare function hasKey<T extends object, K extends OptTrue<T>>(x: T, keys: K): x is T & Record<Extract<keyof K, KeysOf<T>>, unknown>;
declare const obj: { a: number } | { b: string };
if (hasKey(obj, { a: true })) {
  const n: number = obj.a;
}
'
	lib_stub := '
type Record<K extends keyof any, T> = { [P in K]: T };
type Extract<T, U> = T extends U ? T : never;
'
	res := w9_check_files([
		W9FileSpec{ name: 'lib.d.ts', text: lib_stub },
		W9FileSpec{ name: 'test.ts', text: src },
	], w9_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
