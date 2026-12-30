module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct B9FileSpec {
	name string
	src  string
}

fn b9_check_files(files []B9FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	return checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
}

fn b9_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_id}:${d.start}:${d.code}'
	}
	out.sort()
	return out
}

fn test_second_walk_pipe_and_same_subtree_replay() {
	src := '
export {};
interface Effect<A, E, R> {
	readonly _A: () => A;
	readonly _E: () => E;
	readonly _R: () => R;
}
declare function succeed<A>(a: A): Effect<A, never, never>;
declare function map<A, B>(f: (a: A) => B): <E, R>(self: Effect<A, E, R>) => Effect<B, E, R>;
declare function flatMap<A, B, E2, R2>(f: (a: A) => Effect<B, E2, R2>): <E1, R1>(self: Effect<A, E1, R1>) => Effect<B, E1 | E2, R1 | R2>;
declare function pipe<A, B, C, D, F>(
	a: A,
	ab: (a: A) => B,
	bc: (b: B) => C,
	cd: (c: C) => D,
	df: (d: D) => F
): F;

interface Err1 { readonly _tag: "E1"; msg: string }
interface Err2 { readonly _tag: "E2"; code: number }
interface Svc1 { readonly id: 1; a: string; b: number; c: boolean }
interface Svc2 { readonly id: 2; x: string; y: number; z: boolean }

declare const base: Effect<number, Err1, Svc1>;
declare function step2(n: number): Effect<string, Err2, Svc2>;

const okPipe: Effect<boolean, Err1 | Err2, Svc1 | Svc2> = pipe(
	base,
	map((n) => n + 1),
	flatMap((n) => step2(n)),
	map((s) => s.length > 0),
	map((b) => !b),
);

const badPipe: Effect<number, Err1 | Err2, Svc1 | Svc2> = pipe(
	base,
	map((n) => n + 1),
	flatMap((n) => step2(n)),
	map((s) => s.length > 0),
	map((b) => !b),
);
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	files := [B9FileSpec{
		name: 'pipe.ts'
		src:  src
	}]
	r_st := b9_check_files(files, opts, .single_threaded, 1)
	r_mt := b9_check_files(files, opts, .parallel, 4)
	assert r_st.diagnostics.len == 1
	assert b9_diag_sig(r_st) == b9_diag_sig(r_mt)
}

fn test_generic_prepare_skip_sound_with_outer_constraint() {
	src := '
export {};
interface Box<T> { value: T }
declare function wrap<T>(
	fn1: <U>(x: U) => U,
	fn2: <U extends Box<T>>(x: U) => void,
	sample: Box<T>,
): T;

const okNum: number = wrap(
	<V>(v: V) => v,
	(b) => { const _: number = b.value; },
	{ value: 42 },
);

const badStr: string = wrap(
	<V>(v: V) => v,
	(b) => { const _: number = b.value; },
	{ value: 42 },
);
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	r := b9_check_files([B9FileSpec{
		name: 'gen_skip.ts'
		src:  src
	}], opts, .single_threaded, 1)
	assert r.diagnostics.len == 1
}

fn test_parallel_variance_and_keyof_constraint_consistency() {
	mut files := []B9FileSpec{cap: 6}
	shared := '
export interface CovBox<T> { get(): T }
export interface KeyPicked<T, K extends keyof T> { pick(k: K): T[K] }
export interface RecNode<T> { self: RecNode<T>; val: T }
'
	files << B9FileSpec{
		name: 'shared.ts'
		src:  shared
	}
	for i in 0 .. 5 {
		files << B9FileSpec{
			name: 'w_${i}.ts'
			src:  '
import type { CovBox, KeyPicked, RecNode } from "./shared";
interface Sub { a: number; b: string; c: boolean }
interface Sup { a: number; b: string }
declare const subBox: CovBox<Sub>;
const okBox: CovBox<Sup> = subBox;
declare const supBox: CovBox<Sup>;
const badBox: CovBox<Sub> = supBox;
declare const recSub: RecNode<Sub>;
const okRec: RecNode<Sup> = recSub;
declare const kp: KeyPicked<Sub, "a">;
const okVal: number = kp.pick("a");
const badVal: string = kp.pick("a");
'
		}
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	r_st := b9_check_files(files, opts, .single_threaded, 1)
	r_mt := b9_check_files(files, opts, .parallel, 4)
	assert r_st.diagnostics.len == 10
	assert b9_diag_sig(r_st) == b9_diag_sig(r_mt)
}
