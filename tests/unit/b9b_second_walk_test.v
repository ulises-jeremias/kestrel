module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct B9bFileSpec {
	name string
	src  string
}

fn b9b_check_files(files []B9bFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn b9b_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_id}:${d.start}:${d.code}'
	}
	out.sort()
	return out
}

fn test_second_walk_large_prior_replay_and_parity() {
	// Exceed wim_max_prior_cands (24) so repeated calls to the same deep structural
	// target exercise the SecondWalk recorder (call 2) and replayer (calls 3+).
	src := '
export {};
interface DeepLeaf {
	a: string;
	b: number;
	c: boolean;
	d: { x: string; y: number; z: { p: boolean; q: string } };
	e: { m: number; n: string };
}
interface Rich<T> {
	leaf: DeepLeaf;
	meta: { k1: string; k2: number; k3: boolean; nested: { r: number; s: string } };
	value: T;
}
declare function pick<T>(
	c0: T, c1: T, c2: T, c3: T, c4: T, c5: T, c6: T, c7: T,
	c8: T, c9: T, c10: T, c11: T, c12: T, c13: T, c14: T, c15: T,
	c16: T, c17: T, c18: T, c19: T, c20: T, c21: T, c22: T, c23: T,
	c24: T, c25: T,
	tail: Rich<T>,
): T;

interface A0 { readonly k: 0 }
interface A1 { readonly k: 1 }
interface A2 { readonly k: 2 }
interface A3 { readonly k: 3 }
interface A4 { readonly k: 4 }
interface A5 { readonly k: 5 }
interface A6 { readonly k: 6 }
interface A7 { readonly k: 7 }
interface A8 { readonly k: 8 }
interface A9 { readonly k: 9 }
interface A10 { readonly k: 10 }
interface A11 { readonly k: 11 }
interface A12 { readonly k: 12 }
interface A13 { readonly k: 13 }
interface A14 { readonly k: 14 }
interface A15 { readonly k: 15 }
interface A16 { readonly k: 16 }
interface A17 { readonly k: 17 }
interface A18 { readonly k: 18 }
interface A19 { readonly k: 19 }
interface A20 { readonly k: 20 }
interface A21 { readonly k: 21 }
interface A22 { readonly k: 22 }
interface A23 { readonly k: 23 }
interface A24 { readonly k: 24 }
interface A25 { readonly k: 25 }

declare const a0: A0;
declare const a1: A1;
declare const a2: A2;
declare const a3: A3;
declare const a4: A4;
declare const a5: A5;
declare const a6: A6;
declare const a7: A7;
declare const a8: A8;
declare const a9: A9;
declare const a10: A10;
declare const a11: A11;
declare const a12: A12;
declare const a13: A13;
declare const a14: A14;
declare const a15: A15;
declare const a16: A16;
declare const a17: A17;
declare const a18: A18;
declare const a19: A19;
declare const a20: A20;
declare const a21: A21;
declare const a22: A22;
declare const a23: A23;
declare const a24: A24;
declare const a25: A25;

declare const richNum: Rich<number>;
declare const richStr: Rich<string>;
declare const richBool: Rich<boolean>;

type AnyA = A0 | A1 | A2 | A3 | A4 | A5 | A6 | A7 | A8 | A9 | A10 | A11 | A12 | A13 | A14 | A15 | A16 | A17 | A18 | A19 | A20 | A21 | A22 | A23 | A24 | A25;

// Call 1 (seeds sw_seen)
const r1 = pick(a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13,a14,a15,a16,a17,a18,a19,a20,a21,a22,a23,a24,a25, richNum);
// Call 2 (records SecondWalk)
const r2 = pick(a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13,a14,a15,a16,a17,a18,a19,a20,a21,a22,a23,a24,a25, richNum);
// Call 3 (replays SecondWalk, same value type)
const r3 = pick(a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13,a14,a15,a16,a17,a18,a19,a20,a21,a22,a23,a24,a25, richNum);
// Call 4 (replays SecondWalk, different tail value type)
const r4 = pick(a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13,a14,a15,a16,a17,a18,a19,a20,a21,a22,a23,a24,a25, richStr);
// Call 5 (replays SecondWalk, boolean tail value type)
const r5 = pick(a0,a1,a2,a3,a4,a5,a6,a7,a8,a9,a10,a11,a12,a13,a14,a15,a16,a17,a18,a19,a20,a21,a22,a23,a24,a25, richBool);

const ok1: AnyA | number = r1;
const ok2: AnyA | number = r2;
const ok3: AnyA | number = r3;
const bad3: AnyA | string = r3;
const ok4: AnyA | string = r4;
const bad4: AnyA | number = r4;
const ok5: AnyA | boolean = r5;
const bad5: AnyA | number = r5;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	files := [B9bFileSpec{
		name: 'sw_replay.ts'
		src:  src
	}]
	r_st := b9b_check_files(files, opts, .single_threaded, 1)
	r_mt := b9b_check_files(files, opts, .parallel, 4)
	// Matches tsc-7.1.2 getCommonSupertype behavior (5 diagnostics, identical ST vs MT)
	assert r_st.diagnostics.len == 5
	assert b9b_diag_sig(r_st) == b9b_diag_sig(r_mt)
}

fn test_blind_memo_does_not_leak_across_prior_candidates_with_generic_arg() {
	// First call has no prior candidates when inferring `target` from `src`.
	// Second call already has a prior candidate for T from `first`, so a blind
	// memo entry with non-empty deltas must not be replayed instead of running
	// infer_from_sig_with_s_ctx with T populated.
	src := '
export {};
interface Deep {
	p1: string;
	p2: number;
	p3: { a: string; b: boolean; c: number };
}
interface Holder<T, R> {
	d: Deep;
	fn: (x: T) => R;
}
declare function noPrior<T, R>(h: Holder<T, R>): R;
declare function withPrior<T, R>(first: T, h: Holder<T, R>): R;
declare function genericFn<U>(x: U): { value: U; extra: string };

declare const h0: { d: Deep; fn: typeof genericFn };
const a = noPrior(h0);
const b = withPrior(42, h0);
const okB: { value: number; extra: string } = b;
const badB: { value: string; extra: string } = b;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	r_st := b9b_check_files([B9bFileSpec{
		name: 'blind_prior.ts'
		src:  src
	}], opts, .single_threaded, 1)
	// noPrior(h0) yields TS2345 (pre-existing); badB yields TS2322; okB must succeed.
	mut codes := []int{}
	for d in r_st.diagnostics {
		codes << d.code
	}
	codes.sort()
	assert codes == [2322, 2345]
}

fn test_second_walk_non_replayable_state_changes() {
	// Exercise contravariance flip, recursive target cycles, fixed contextual
	// type params, and generic-signature skip_identical toggling across repeats.
	src := '
export {};
interface Node<T> {
	label: string;
	meta: { a: number; b: string; c: boolean };
	next: Node<T>;
	val: T;
}
interface Wrap<T> {
	tag: string;
	info: { p: number; q: string; r: boolean };
	cb: (x: T) => void;
	out: () => T;
}
declare function flip<T>(
	w1: Wrap<T>,
	w2: { tag: string; info: { p: number; q: string; r: boolean }; cb: (x: string) => void; out: () => number },
): T;
declare function useNode<T>(n: Node<T>, extra: T): T;
declare function withCtx<T>(
	fixed: T,
	pair: { n: Node<T>; f: <U>(x: U, y: T) => U },
): T;

declare const nNum: Node<number>;
declare const nStr: Node<string>;
declare const gFn: <V>(x: V, y: string) => V;

// Repeated cyclic walks with different T candidates
const c1 = useNode(nNum, 1);
const c2 = useNode(nNum, 2);
const c3 = useNode(nStr, "ok");
const okC1: number = c1;
const okC3: string = c3;
const badC3: number = c3;

// Contextual/fixed T changes between calls
const f1 = withCtx(123, { n: nNum, f: <V>(x: V, y: number) => x });
const f2 = withCtx("hi", { n: nStr, f: gFn });
const okF1: number = f1;
const okF2: string = f2;
const badF2: number = f2;

// Contravariant vs covariant sites on same structural wrapper
const wOk = flip(
	{ tag: "t", info: { p: 1, q: "s", r: true }, cb: (x) => {}, out: () => 1 },
	{ tag: "t", info: { p: 1, q: "s", r: true }, cb: (x: string) => {}, out: () => 1 },
);
const badFlip: boolean = wOk;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	files := [B9bFileSpec{
		name: 'sw_states.ts'
		src:  src
	}]
	r_st := b9b_check_files(files, opts, .single_threaded, 1)
	r_mt := b9b_check_files(files, opts, .parallel, 4)
	assert r_st.diagnostics.len >= 3
	assert b9b_diag_sig(r_st) == b9b_diag_sig(r_mt)
}
