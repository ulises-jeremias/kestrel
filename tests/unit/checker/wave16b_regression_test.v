module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W16bFileSpec {
	name string
	text string
}

fn w16b_check_files(specs []W16bFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w16b_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                        .ts_true
		strict_null_checks:            .ts_true
		no_implicit_any:               .ts_true
		strict_function_types:         .ts_true
		no_emit:                       .ts_true
		skip_lib_check:                .ts_true
		exact_optional_property_types: .ts_true
	}
}

fn w16b_check(text string) checker.CheckResult {
	return w16b_check_files([
		W16bFileSpec{
			name: 'w16b.ts'
			text: text
		},
	], w16b_strict_opts(), .single_threaded, 1)
}

fn test_wave16b_effect_and_promise_like_zero_param_inference_parity() {
	defs := '
export interface Effect<out A, out E = never, out R = never> {
	readonly _A: A;
	readonly _E: E;
	readonly _R: R;
}
export declare const effVoid: Effect<void>;
export interface Promise<T> {
	then<TResult1 = T>(onfulfilled?: ((value: T) => TResult1) | null): Promise<TResult1>;
}
export interface PromiseLike<T> {
	then<TResult1 = T>(onfulfilled?: ((value: T) => TResult1) | null): PromiseLike<TResult1>;
}
export declare function tryPromise<A>(evaluate: () => PromiseLike<A>): Effect<A>;
export declare function runEff<A, E, R>(fn: () => Effect<A, E, R>): Effect<A, E, R>;
export declare function withSpan<A, E, R>(name: string, fn: () => Effect<A, E, R>): Effect<A, E, R>;
export declare function gen<Eff, AEff>(f: () => Generator<Eff, AEff, never>): Effect<AEff, never, never>;
export declare function flatMap<A, B, E2, R2>(f: (a: A) => Effect<B, E2, R2>): <E, R>(self: Effect<A, E, R>) => Effect<B, E | E2, R | R2>;
export declare function pipe<A, B>(a: A, ab: (a: A) => B): B;
export interface Generator<T, TReturn = any, TNext = unknown> { next(): unknown; }
'
	use1 := "
import * as E from './defs';
declare function lookupAll(): E.Promise<string[]>;
const pEff: E.Effect<string[]> = E.tryPromise(() => lookupAll());
const spanned: E.Effect<void> = E.withSpan('span', () => E.effVoid);
const nested = E.runEff(() => E.pipe(pEff, E.flatMap((xs) => E.withSpan('inner', () => E.effVoid))));
const checkNested: E.Effect<void> = nested;
"
	use2 := "
import * as E from './defs';
interface Builder<TInput, TOutput> { _in: TInput; _out: TOutput; }
declare function step<I, O>(fn: () => Builder<I, O>): Builder<I, O>;
declare function makeBuilder(): Builder<string, number>;
const b: Builder<string, number> = step(() => makeBuilder());
"
	specs := [
		W16bFileSpec{
			name: '/w16b/defs.d.ts'
			text: defs
		},
		W16bFileSpec{
			name: '/w16b/use1.ts'
			text: use1
		},
		W16bFileSpec{
			name: '/w16b/use2.ts'
			text: use2
		},
	]
	r_st := w16b_check_files(specs, w16b_strict_opts(), .single_threaded, 1)
	assert r_st.diagnostics.len == 0
	r_mt := w16b_check_files(specs, w16b_strict_opts(), .parallel, 4)
	assert r_mt.diagnostics.len == 0
	r_fast := w16b_check_files(specs, w16b_strict_opts(), .fast, 4)
	assert r_fast.diagnostics.len == 0
}

fn test_wave16b_discriminated_contextual_union_object_literal() {
	ok_res := w16b_check("
interface IteratorYieldResult<TYield> { done?: false; value: TYield; }
interface IteratorReturnResult<TReturn> { done: true; value: TReturn; }
type IteratorResult<T, TReturn = any> = IteratorYieldResult<T> | IteratorReturnResult<TReturn>;

function yieldEntry<K, V>(k: K, v: V): IteratorResult<[K, V]> {
	return { value: [k, v], done: false };
}

type Item =
	| { kind: 'pair'; payload: [string, number] }
	| { kind: 'list'; payload: number[] };

function takeItem(x: Item): Item { return x; }
const good = takeItem({ kind: 'pair', payload: ['ok', 1] });
")
	assert ok_res.diagnostics.len == 0

	bad_res := w16b_check("
type Item =
	| { kind: 'pair'; payload: [string, number] }
	| { kind: 'list'; payload: number[] };
const bad: Item = { kind: 'pair', payload: ['ok', 'wrong'] };
")
	assert bad_res.diagnostics.len > 0
}

fn test_wave16b_flow_skip_deep_cfg_and_spread_overload() {
	res := w16b_check("
declare function pairCall(a: number, ...rest: string[]): number;
declare function pairCall(a: string): string;
const restArgs: string[] = ['a', 'b'];
const r: number = pairCall(1, ...restArgs);

function deepFlow(x: string | null, a: boolean, b: boolean, c: boolean, d: boolean, e: boolean, f: boolean, g: boolean): number {
	let y = 0;
	if (a) { y += 1; } else { y += 2; }
	if (b) { y += 1; } else { y += 2; }
	if (c) { y += 1; } else { y += 2; }
	if (d) { y += 1; } else { y += 2; }
	if (e) { y += 1; } else { y += 2; }
	if (f) { y += 1; } else { y += 2; }
	if (g) { y += 1; } else { y += 2; }
	if (x === null) { return y; }
	return x.length + y;
}
")
	assert res.diagnostics.len == 0
}
