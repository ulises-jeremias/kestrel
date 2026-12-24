module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W12FileSpec {
	name string
	text string
}

fn w12_check_files(specs []W12FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w12_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn w12_check(src string) checker.CheckResult {
	return w12_check_files([W12FileSpec{
		name: 'w12_test.ts'
		text: src
	}], w12_strict_opts(), .single_threaded, 1)
}

fn test_w12_object_spread_any_union_and_contextual() {
	src := '
interface Target { a: "a"; b?: number; }
const t: Target = { ...{ a: "a" } };
declare const dyn: any;
const s1 = { x: 1, ...dyn };
const n1: string = s1.missingProp;
declare const condObj: { flag: boolean } | undefined;
const s2 = { ...(condObj ? condObj : undefined), ok: true };
const b2: boolean | undefined = s2.flag;
const k2: boolean = s2.ok;
'
	res := w12_check(src)
	assert res.diagnostics.len == 0, 'unexpected spread diags: ${res.diagnostics}'
}

fn test_w12_promise_then_catch_default_type_params() {
	src := '
interface PromiseLike<T> {
	then<TResult1 = T, TResult2 = never>(onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | undefined | null, onrejected?: ((reason: any) => TResult2 | PromiseLike<TResult2>) | undefined | null): PromiseLike<TResult1 | TResult2>;
}
interface Promise<T> extends PromiseLike<T> {
	then<TResult1 = T, TResult2 = never>(onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | undefined | null, onrejected?: ((reason: any) => TResult2 | PromiseLike<TResult2>) | undefined | null): Promise<TResult1 | TResult2>;
	catch<TResult = never>(onrejected?: ((reason: any) => TResult | PromiseLike<TResult>) | undefined | null): Promise<T | TResult>;
}
interface Response { text(): Promise<string>; }
declare function fetchUrl(): Promise<Response>;
const p1: Promise<string> = fetchUrl().then(r => r.text());
const p2: Promise<Response | undefined> = fetchUrl().catch(() => undefined);
'
	res := w12_check(src)
	assert res.diagnostics.len == 0, 'unexpected Promise diags: ${res.diagnostics}'
}

fn test_w12_private_static_deferred_methods() {
	src := '
class Debug {
	private static frameId: number | null = null;
	private static schedule = () => {
		Debug.frameId = 1;
	};
	static logTimeWrap = Debug.logWrapper((x: number) => x + 1);
	private static logWrapper<TArgs extends unknown[]>(fn: (...args: TArgs) => number) {
		return (...args: TArgs) => fn(...args);
	}
	static trigger() {
		Debug.schedule();
	}
}
const n: number = Debug.logTimeWrap(41);
'
	res := w12_check(src)
	assert res.diagnostics.len == 0, 'unexpected private static diags: ${res.diagnostics}'
}

fn test_w12_tagged_enum_and_data_tagged_error() {
	src := '
type VoidIfEmpty<S> = keyof S extends never ? void : S;
type Simplify<T> = { [K in keyof T]: T[K] } & {};
type Extract<T, U> = T extends U ? T : never;
type Record<K extends keyof any, T> = { [P in K]: T };
type ConstructorFrom<A, Tag extends keyof A = never> = (args: VoidIfEmpty<{
	readonly [P in keyof A as P extends Tag ? never : P]: A[P];
}>) => A;
type Constructor<A extends { readonly _tag: string }> = Simplify<{
	readonly [Tag in A["_tag"]]: ConstructorFrom<Extract<A, { readonly _tag: Tag }>, "_tag">;
}>;
declare function taggedEnum<A extends { readonly _tag: string }>(): Constructor<A>;
type Sig =
	| { readonly _tag: "Export"; readonly url: string; readonly protocol: string }
	| { readonly _tag: "Off" };
const OtelSignal = taggedEnum<Sig>();
const e1: Sig = OtelSignal.Export({ url: "https://x", protocol: "http/json" });
const e2: Sig = OtelSignal.Off();

declare function taggedError<Tag extends string>(tag: Tag): new <A extends Record<string, any> = {}>(
	args: keyof A extends never ? void : A
) => { readonly _tag: Tag } & Readonly<A>;
class MyErr extends taggedError("MyErr")<{ readonly code: number }> {
	constructor(code: number) {
		super({ code });
	}
}
const err = new MyErr(42);
const code: number = err.code;
'
	res := w12_check(src)
	assert res.diagnostics.len == 0, 'unexpected TaggedEnum/TaggedError diags: ${res.diagnostics}'
}

fn test_w12_readonly_literal_and_omit_partial_and_reduce() {
	src := '
type Partial<T> = { [P in keyof T]?: T[P] };
type Pick<T, K extends keyof T> = { [P in K]: T[P] };
type Exclude<T, U> = T extends U ? never : T;
type Omit<T, K extends keyof any> = Pick<T, Exclude<keyof T, K>>;

interface Span {
	readonly _tag: "Span";
	readonly traceId: string;
}
declare class NativeSpan implements Span {
	readonly _tag = "Span";
	get traceId(): string;
}
const sp: Span = new NativeSpan();

interface Base { id: string; x: number; y: number; }
type Update<T extends Base> = Omit<Partial<T>, "id">;
function sumUpdate<T extends Base>(u: Update<T>): number {
	return (u.x ?? 0) + (u.y ?? 0);
}

interface Arr<T> {
	reduce<U>(callbackfn: (acc: U, cur: T) => U, initialValue: U): U;
}
function total(xs: Arr<number>): number {
	return xs.reduce((acc, x) => acc + x, 0);
}
'
	res := w12_check(src)
	assert res.diagnostics.len == 0, 'unexpected span/omit/reduce diags: ${res.diagnostics}'
}

fn test_w12_mapped_as_inference_and_return_type_generic() {
	src := '
type GroupMap<Groups extends string> = {
	[G in Groups as `prefix_\${G}`]: (arg: G) => void;
};
declare function makeClient<Groups extends string>(fn: (g: GroupMap<Groups>) => void): Groups;
const g = makeClient<"auth">(m => m.prefix_auth("auth"));

declare function transformInner<TRouter, TOutput>(x: TRouter, y: TOutput): { ok: true; data: TOutput } | { ok: false; err: string };
type ReturnType<T extends (...args: any) => any> = T extends (...args: any) => infer R ? R : any;
type Ret = ReturnType<typeof transformInner>;
function useRet(r: Ret) {
	let res = r;
	if (res.ok) {
		const d: unknown = res.data;
		return d;
	}
	return res.err;
}
'
	res := w12_check(src)
	assert res.diagnostics.len == 0, 'unexpected mapped-as/ReturnType diags: ${res.diagnostics}'
}

fn test_w12_non_lib_overload_order_and_node_reexport() {
	files := [
		W12FileSpec{
			name: 'lib.dom.d.ts'
			text: 'declare function setTimeout(handler: () => void, timeout?: number): number;'
		},
		W12FileSpec{
			name: 'node_modules/@types/node/timers.d.ts'
			text: 'declare namespace NodeJS { interface Timeout { ref(): this; } }
declare function setTimeout(callback: () => void, ms?: number): NodeJS.Timeout;
declare module "buffer" {
	export interface BufferConstructor { readonly poolSize: number; }
	export const Buffer: BufferConstructor;
}
declare module "node:buffer" {
	export * from "buffer";
}'
		},
		W12FileSpec{
			name: 'main.ts'
			text: 'import { Buffer } from "node:buffer";
const t: NodeJS.Timeout = setTimeout(() => {}, 10);
const ps: number = Buffer.poolSize;
'
		},
	]
	res := w12_check_files(files, w12_strict_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 0, 'unexpected overload/node:buffer diags: ${res.diagnostics}'
}

fn test_w12_fast_cyclic_determinism() {
	files := [
		W12FileSpec{
			name: 'a.ts'
			text: 'export type Branded<T, B extends string> = T & { readonly __brand: B };
export interface EventMap<T extends EventMap<T>> { [K: string]: (...args: any[]) => void; }
export class Emitter<T extends EventMap<T>> {
	on<K extends keyof T>(ev: K, fn: T[K]): void {}
}
export type NonDeleted<T> = T & { readonly isDeleted: false };'
		},
		W12FileSpec{
			name: 'b.ts'
			text: 'import { Emitter, NonDeleted, Branded } from "./a";
interface MyEvents { change: (v: NonDeleted<{ id: Branded<string, "Id"> }>) => void; }
const em = new Emitter<MyEvents>();
em.on("change", v => { const s: string = v.id; });
'
		},
	]
	res_1t := w12_check_files(files, w12_strict_opts(), .single_threaded, 1)
	res_fast := w12_check_files(files, w12_strict_opts(), .fast, 4)
	assert res_1t.diagnostics.len == 0, '1T cyclic failed: ${res_1t.diagnostics}'
	assert res_fast.diagnostics.len == res_1t.diagnostics.len, 'fast cyclic mismatch: 1T=${res_1t.diagnostics.len} fast=${res_fast.diagnostics.len}'
}
