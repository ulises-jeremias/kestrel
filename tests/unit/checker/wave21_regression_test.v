module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W21FileSpec {
	name string
	text string
}

fn w21_check_files(specs []W21FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		unsafe {
			free(bfs[i])
		}
	}
	for i in 0 .. sfs.len {
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res
}

fn w21_check_strict(src string) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
	}
	return w21_check_files([W21FileSpec{
		name: 'main.ts'
		text: src
	}], opts, .single_threaded, 1)
}

fn test_w21_manual_promise_default_void_resolve() {
	src := '
class ManualPromise<T = void> {
	resolve(value: T): void {}
}
const p1 = new ManualPromise();
p1.resolve();
const p2 = new ManualPromise<void>();
p2.resolve();
const p3 = new ManualPromise<string>();
p3.resolve("ok");
'
	res := w21_check_strict(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'

	err_src := '
class ManualPromise<T = void> {
	resolve(value: T): void {}
}
const p4 = new ManualPromise<string>();
p4.resolve();
'
	err_res := w21_check_strict(err_src)
	assert err_res.diagnostics.any(it.code == 2554), 'expected TS2554 for ManualPromise<string>.resolve(), got ${err_res.diagnostics}'
}

fn test_w21_object_literal_sizes_and_duplicates() {
	src := '
const x = 10;
const o0: {} = {};
const o1: { a: number } = { a: 1 };
const o2: { a: number; b: string } = { a: 1, b: "x" };
const o3: { a: number; b: string; c: boolean } = { a: 1, b: "x", c: true };
const o4: { a: number; b: string; c: boolean; x: number } = { a: 1, b: "x", c: true, x };
const o5: { a: number; b: number; c: number; d: number; e: number } = { a: 1, b: 2, c: 3, d: 4, e: 5 };
const o9: { a: number; b: number; c: number; d: number; e: number; f: number; g: number; h: number; i: number } = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, i: 9 };
const dup2 = { a: 1, a: "overwritten" };
const checkDup: string = dup2.a;
type U = { kind: "a"; val: number } | { kind: "b"; text: string };
const u1: U = { kind: "a", val: 42 };
const cond = true;
const sp: { base: number; extra?: string } = { base: 1, ...(cond ? { extra: "hi" } : {}) };
'
	res := w21_check_strict(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w21_curried_pipe_union_to_union_inference() {
	src := '
interface With<E, R = never> { readonly _e?: E; readonly _r?: R; }
interface Pipeable {
	pipe<A>(this: A): A;
	pipe<A, B = never>(this: A, ab: (_: A) => B): B;
	pipe<A, B = never, C = never>(this: A, ab: (_: A) => B, bc: (_: B) => C): C;
}
interface MyErr { readonly tag: string; }
declare const c: With<MyErr, never> & Pipeable;
declare function id<E, R>(s: With<E, R>): With<E, R>;
declare function tr<E, R, E1, R1>(f: (x: E) => E1): (self: With<E, R>) => With<E | E1, R | R1>;
const r1 = c.pipe(id, tr((e) => e.tag));
const r2 = c.pipe(tr((e) => e.tag));
'
	res := w21_check_strict(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w21_nested_conditional_alias_inside_intersection_property_lookup() {
	src := '
type Partial<T> = { [P in keyof T]?: T[P] };
type PartialIf<TCond extends boolean, TType> = TCond extends true ? Partial<TType> : TType;
interface RootTypes { ctx: object; }
interface AnyRouter { _def: { _config: { $types: RootTypes } }; }
type inferCtx<TRouter extends AnyRouter> = TRouter["_def"]["_config"]["$types"]["ctx"];
type Opts1<TRouter extends AnyRouter> = PartialIf<object extends inferCtx<TRouter> ? true : false, { createContext: () => inferCtx<TRouter> }>;
type Opts2<TRouter extends AnyRouter> = Opts1<TRouter> & { req: string; res: string };
type Opts3<TRouter extends AnyRouter> = Opts2<TRouter> & { path: string };
function handler<TRouter extends AnyRouter>(opts: Opts3<TRouter>) {
	return opts.createContext?.();
}
'
	res := w21_check_strict(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w21_discriminant_narrowing_preserves_conditional_instance_type() {
	src := '
type InstType<T extends abstract new (...args: any) => any> = T extends abstract new (...args: any) => infer R ? R : any;
type Params<T extends (...args: any) => any> = T extends (...args: infer P) => any ? P : never;
interface AnyCtorLike<TInit> { new (u: string, i?: TInit): Inst; }
interface Inst {
	readonly CLOSED: number;
	readyState: number;
	addEventListener(t: string, cb: (e: Ev) => void): void;
}
interface Ev {}
type AnyCtor = AnyCtorLike<any>;
type EvOf<T extends AnyCtor> = Params<Params<InstType<T>["addEventListener"]>[1]>[0];
interface Cfg { EventSource: AnyCtor; }
interface Base<T extends Cfg> { eventSource: InstType<T["EventSource"]> | null; }
interface D1<T extends Cfg> extends Base<T> { type: "connecting"; event: EvOf<T["EventSource"]> | null; }
interface D2<T extends Cfg> extends Base<T> { type: "ping"; }
type Res<T extends Cfg> = D1<T> | D2<T>;
function sse<T extends Cfg>(ctor: T["EventSource"], cb: (r: Res<T>) => void) {
	const eventSource = new ctor("") as InstType<T["EventSource"]>;
	eventSource.addEventListener("error", (event) => {
		if (eventSource.readyState === eventSource.CLOSED) {
			cb({ type: "ping", eventSource });
		} else {
			cb({ type: "connecting", eventSource, event });
		}
	});
}
'
	res := w21_check_strict(src)
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
