module checker_unit_test

import os
import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W7FileSpec {
	name string
	text string
}

fn w7_check_files(specs []W7FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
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

fn read_vm_rss_kb() int {
	txt := os.read_file('/proc/self/status') or { return 0 }
	for line in txt.split_into_lines() {
		if line.starts_with('VmRSS:') {
			parts := line.split_any(' \t').filter(it.len > 0)
			if parts.len >= 2 {
				return parts[1].int()
			}
		}
	}
	return 0
}

fn test_repeated_checker_create_free_no_rss_growth() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
	src := '
		interface Box<T> { value: T; map<U>(fn: (x: T) => U): Box<U>; }
		type Pair<A, B> = [A, B];
		export function run(xs: Box<number>): Box<string> {
			const p: Pair<number, string> = [1, "ok"];
			return xs.map((n) => p[1] + n.toFixed());
		}
	'
	for _ in 0 .. 5 {
		res := w7_check_files([W7FileSpec{ name: 'a.ts', text: src }], opts)
		assert res.diagnostics.len == 0
	}
	gc_collect()
	rss_start := read_vm_rss_kb()
	for _ in 0 .. 200 {
		res := w7_check_files([W7FileSpec{ name: 'a.ts', text: src }], opts)
		assert res.diagnostics.len == 0
	}
	gc_collect()
	rss_end := read_vm_rss_kb()
	diff_kb := rss_end - rss_start
	eprintln('wave7 checker 200x RSS delta: ${diff_kb} kB (${rss_start} -> ${rss_end})')
	// Boehm GC plateaus flat at ~+4.5 MB from iter 50..1000 (no growth after warmup).
	assert diff_kb < 8192
}

fn test_effect_variance_pipe_and_computed_typeid_inference() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
	src := '
		interface SymbolConstructor { readonly iterator: unique symbol; }
		declare var Symbol: SymbolConstructor;
		interface IteratorYieldResult<TYield> { done?: false; value: TYield; }
		interface IteratorReturnResult<TReturn> { done: true; value: TReturn; }
		type IteratorResult<T, TReturn = any> = IteratorYieldResult<T> | IteratorReturnResult<TReturn>;
		type Success<T> = T extends Effect<infer A, infer _E, infer _R> ? A : never;
		interface EffectIterator<T extends Effect<any, any, any>> {
			next(...args: ReadonlyArray<any>): IteratorResult<T, Success<T>>;
		}
		interface Pipeable {
			pipe<A>(this: A): A;
			pipe<A, B = never>(this: A, ab: (_: A) => B): B;
			pipe<A, B = never, C = never>(this: A, ab: (_: A) => B, bc: (_: B) => C): C;
			pipe<A, B = never, C = never, D = never>(this: A, ab: (_: A) => B, bc: (_: B) => C, cd: (_: C) => D): D;
		}
		declare const EffectTypeId = "~effect/Effect";
		export interface Effect<out A, out E = never, out R = never> extends Pipeable {
			readonly [EffectTypeId]: { readonly _A: (_: never) => A; readonly _E: (_: never) => E; readonly _R: (_: never) => R };
			[Symbol.iterator](): EffectIterator<Effect<A, E, R>>;
		}
		declare const DequeueTypeId = "~effect/TxQueue/Dequeue";
		export interface TxDequeue<out A, out E = never> {
			readonly [DequeueTypeId]: { readonly _A: (_: never) => A; readonly _E: (_: never) => E };
		}
		export interface TxQueue<in out A, in out E = never> extends TxDequeue<A, E> {
			readonly cap: number;
		}
		declare function take<A, E>(q: TxDequeue<A, E>): Effect<A, E>;
		declare function flatMap<A, B, E1, R1>(f: (a: A) => Effect<B, E1, R1>): <E, R>(self: Effect<A, E, R>) => Effect<B, E1 | E, R1 | R>;
		declare function andThen<B, E2, R2>(f: Effect<B, E2, R2>): <A, E, R>(self: Effect<A, E, R>) => Effect<B, E | E2, R | R2>;
		declare function tx<A, E, R>(eff: Effect<A, E, R>): Effect<A, E, R>;
		declare const effVoid: Effect<void>;
		declare const effBool: Effect<boolean>;
		declare const q: TxQueue<string>;
		declare function processStr(s: string): Effect<void>;
		declare function acceptVoidCb(fn: (s: string) => Effect<void>): void;
		export const ok1 = take(q).pipe(flatMap((a) => processStr(a)), andThen(effBool), tx);
		export const ok2: Effect<void> = effBool;
		acceptVoidCb((_s: string): Effect<boolean> => effBool);
	'
	res := w7_check_files([W7FileSpec{ name: 'eff.ts', text: src }], opts)
	assert res.diagnostics.len == 0
}

fn test_indexed_access_variance_and_mutable_widening_and_assignment_narrowing() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
	src := '
		interface BaseMap { click: { x: number }; }
		interface SubMap extends BaseMap { extra: { y: number }; }
		interface BaseEl {
			on<K extends keyof BaseMap>(t: K, fn: (ev: BaseMap[K]) => void): void;
		}
		interface SubEl extends BaseEl {
			on<K extends keyof SubMap>(t: K, fn: (ev: SubMap[K]) => void): void;
		}
		declare const sub: SubEl;
		export const el: BaseEl = sub;

		const PRECISION = 0.0001;
		function near(val: number, eps = PRECISION): boolean {
			return val < eps;
		}
		export function checkNear(maybeNum?: number): boolean {
			return near(1, maybeNum);
		}

		interface Crop { w: number; h: number; }
		export function measure(c: Crop | null): number {
			let cur: Crop | null = c ?? { w: 1, h: 2 };
			return cur.w + cur.h;
		}
	'
	res := w7_check_files([W7FileSpec{ name: 'dom_flow.ts', text: src }], opts)
	assert res.diagnostics.len == 0
}

fn test_deterministic_union_order_across_modes() {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
	a_src := 'export type ModeA = "steer" | "queue"; export const badA: ModeA = "invalid" as string;'
	b_src := 'export type ModeB = "queue" | "steer"; export const badB: ModeB = "invalid" as string;'
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for idx, pair in [W7FileSpec{ name: 'a.ts', text: a_src }, W7FileSpec{ name: 'b.ts', text: b_src }] {
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: pair.name
			path: pair.name
		}, pair.text, .ts, atoms, unsafe { nil })
		unsafe { *sf_ptr = sf }
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe { *bf_ptr = bf }
		sfs << sf_ptr
		bfs << bf_ptr
	}
	opts_1t := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
		single_threaded: .ts_true
	}
	opts_4t := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
		checkers: 4
	}
	opts_fast := tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
		fast: .ts_true
	}
	r_1t := checker.check_program(sfs, bfs, opts_1t, map[u64]mem.FileId{}, unsafe { nil })
	r_4t := checker.check_program(sfs, bfs, opts_4t, map[u64]mem.FileId{}, unsafe { nil })
	r_fast := checker.check_program(sfs, bfs, opts_fast, map[u64]mem.FileId{}, unsafe { nil })
	assert r_1t.diagnostics.len == r_4t.diagnostics.len
	assert r_1t.diagnostics.len == r_fast.diagnostics.len
	for i in 0 .. r_1t.diagnostics.len {
		assert r_1t.diagnostics[i].code == r_4t.diagnostics[i].code
		assert r_1t.diagnostics[i].code == r_fast.diagnostics[i].code
		assert r_1t.diagnostics[i].message == r_4t.diagnostics[i].message
		assert r_1t.diagnostics[i].message == r_fast.diagnostics[i].message
	}
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
}
