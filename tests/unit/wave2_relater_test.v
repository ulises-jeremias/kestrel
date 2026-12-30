module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W2AFileSpec {
	name string
	src  string
}

fn w2a_check_files(files []W2AFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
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
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	return res
}

fn w2a_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn w2a_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_id}:${d.start}:${d.code}'
	}
	out.sort()
	return out
}

fn test_intersection_skip_weak_does_not_poison_direct_check() {
	src := '
export interface Weak { a?: number; }
export interface Extra { b: string; }
export type Both = Weak & Extra;
export interface Src { b: string; c: number; }
declare const x: Src;
const ok: Both = x;
const bad: Weak = x;
void ok;
void bad;
'
	files := [W2AFileSpec{
		name: 'weak_poison.ts'
		src:  src
	}]
	r_st := w2a_check_files(files, w2a_strict_opts(), .single_threaded, 1)
	st_codes := r_st.diagnostics.map(it.code)
	assert st_codes == [u32(2559)], 'ST expected [2559], got ${r_st.diagnostics}'

	for _ in 0 .. 3 {
		r_mt := w2a_check_files(files, w2a_strict_opts(), .parallel, 4)
		assert w2a_diag_sig(r_mt) == w2a_diag_sig(r_st), 'MT mismatch: ${r_mt.diagnostics} vs ${r_st.diagnostics}'
	}
}

fn test_parallel_weak_type_cache_isolation_across_files() {
	mut files := []W2AFileSpec{}
	files << W2AFileSpec{
		name: 'types.ts'
		src:  '
export interface Weak { a?: number; opt?: boolean; }
export interface Extra { b: string; }
export type Both = Weak & Extra;
export interface Src { b: string; c: number; }
export declare const x: Src;
'
	}
	for i in 0 .. 16 {
		if i % 2 == 0 {
			files << W2AFileSpec{
				name: 'ok_${i}.ts'
				src:  'import { Both, x } from "./types"; export const v${i}: Both = x;'
			}
		} else {
			files << W2AFileSpec{
				name: 'bad_${i}.ts'
				src:  'import { Weak, x } from "./types"; export const v${i}: Weak = x;'
			}
		}
	}
	r_st := w2a_check_files(files, w2a_strict_opts(), .single_threaded, 1)
	assert r_st.diagnostics.len == 8, 'ST expected 8 TS2559 diagnostics, got ${r_st.diagnostics}'
	for d in r_st.diagnostics {
		assert d.code == 2559, 'expected TS2559, got ${d}'
	}
	st_sig := w2a_diag_sig(r_st)
	for run in 0 .. 3 {
		r_mt := w2a_check_files(files, w2a_strict_opts(), .parallel, 4)
		assert w2a_diag_sig(r_mt) == st_sig, 'run ${run} MT mismatch: ${r_mt.diagnostics} vs ${r_st.diagnostics}'
	}
}

fn test_string_number_bigint_empty_object_intersection_fast_path() {
	src := '
interface Empty {}
type CssStr = "red" | "blue" | (string & {});
type CssNum = 0 | 1 | (number & {});
type CssBig = 0n | (bigint & {});
type BrandStr = string & { __brand: "x" };
declare function cssColor(c: CssStr): void;
declare function cssNum(n: CssNum): void;
declare function cssBig(b: CssBig): void;
declare const sOpt: string | undefined;
declare const brand: BrandStr;

const ok1: string & {} = "hello";
const ok2: string & {} = brand;
const ok3: string & Empty = "world";
const ok4: {} & {} = "ok";
const ok5: {} & {} = { a: 1 };
cssColor("purple");
cssNum(42);
cssBig(10n);

const bad1: string & {} = 42;
const bad2: number & {} = "hello";
const bad3: string & {} = null;
const bad4: string & {} = undefined;
const bad5: string & {} = sOpt;
const bad6: string & {} = { a: 1 };
const bad7: {} & {} = null;
const bad8: {} & {} = undefined;
const bad9: string & Empty = null;
const bad10: string & Empty = 123;
cssColor(123);
cssColor(null);
cssNum("oops");
cssBig(123);
'
	files := [W2AFileSpec{
		name: 'csstype_empty_obj.ts'
		src:  src
	}]
	r := w2a_check_files(files, w2a_strict_opts(), .single_threaded, 1)
	codes := r.diagnostics.map(it.code)
	expected := [u32(2322), 2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322, 2345, 2345, 2345,
		2345]
	assert codes == expected, 'expected ${expected}, got ${r.diagnostics}'

	mut non_strict := w2a_strict_opts()
	non_strict.strict = .ts_false
	non_strict.strict_null_checks = .ts_false
	r_ns := w2a_check_files([
		W2AFileSpec{
			name: 'ns_empty_obj.ts'
			src:  'const a: string & {} = null; const b: string & {} = undefined; const c: {} & {} = null; void a; void b; void c;'
		},
	], non_strict, .single_threaded, 1)
	assert r_ns.diagnostics.len == 0, 'non-strictNullChecks expected 0 diagnostics, got ${r_ns.diagnostics}'
}

fn test_recursive_and_variance_probe_determinism() {
	src := '
interface RecA { next: RecA; value: string; }
interface RecB { next: RecB; value: number; }
interface RecA2 { next: RecA2; value: string; }
type Deep<T> = { self: Deep<T>; v: T };
interface Wrap<T> { get(): Wrap<T>; leaf: T; }

declare let ra: RecA;
declare let rb: RecB;
declare let ra2: RecA2;
declare let ds: Deep<string>;
declare let dn: Deep<number>;
declare let ws: Wrap<string>;
declare let wn: Wrap<number>;

ra = ra2;
ra = rb;
rb = ra;
ds = dn;
ws = wn;
'
	files := [W2AFileSpec{
		name: 'rec_var.ts'
		src:  src
	}]
	r_st := w2a_check_files(files, w2a_strict_opts(), .single_threaded, 1)
	assert r_st.diagnostics.len == 4, 'ST expected 4 TS2322, got ${r_st.diagnostics}'
	for d in r_st.diagnostics {
		assert d.code == 2322, 'expected TS2322, got ${d}'
	}
	st_sig := w2a_diag_sig(r_st)
	for run in 0 .. 3 {
		r_mt := w2a_check_files(files, w2a_strict_opts(), .parallel, 4)
		assert w2a_diag_sig(r_mt) == st_sig, 'run ${run} MT mismatch: ${r_mt.diagnostics} vs ${r_st.diagnostics}'
	}
}

fn test_variance_probe_does_not_poison_promise_or_set_to_independent() {
	src := '
interface MySet<T> {
  add(value: T): this;
  has(value: T): boolean;
  values(): MySetIter<T>;
}
interface MySetIter<T> {
  next(): { done: false; value: T } | { done: true; value: undefined };
}
interface MyPromiseLike<T> {
  then<TResult1 = T, TResult2 = never>(
    onfulfilled?: ((value: T) => TResult1 | MyPromiseLike<TResult1>) | undefined | null,
    onrejected?: ((reason: any) => TResult2 | MyPromiseLike<TResult2>) | undefined | null
  ): MyPromiseLike<TResult1 | TResult2>;
}
declare const ss: MySet<string>;
const sn: MySet<number> = ss;
declare const ps: MyPromiseLike<string>;
const pn: MyPromiseLike<number> = ps;
void sn;
void pn;
'
	files := [W2AFileSpec{
		name: 'var_poison.ts'
		src:  src
	}]
	r_st := w2a_check_files(files, w2a_strict_opts(), .single_threaded, 1)
	assert r_st.diagnostics.len == 2, 'ST expected 2 TS2322 (MySet and MyPromiseLike), got ${r_st.diagnostics}'
	for d in r_st.diagnostics {
		assert d.code == 2322, 'expected TS2322, got ${d}'
	}
	st_sig := w2a_diag_sig(r_st)
	for run in 0 .. 3 {
		r_mt := w2a_check_files(files, w2a_strict_opts(), .parallel, 4)
		assert w2a_diag_sig(r_mt) == st_sig, 'run ${run} MT mismatch: ${r_mt.diagnostics} vs ${r_st.diagnostics}'
	}
}

fn test_effect_iterator_variance_under_nested_signature_depth() {
	src := '
type Covariant<A> = (_: never) => A;
declare const TypeId: unique symbol;
declare const iterSym: unique symbol;
interface Variance<A, E, R> { _A: Covariant<A>; _E: Covariant<E>; _R: Covariant<R>; }
type Success<T> = T extends Eff<infer A, any, any> ? A : never;
type IterResult<T, TReturn> = { done: false; value: T } | { done: true; value: TReturn };
interface EffIter<T extends Eff<any, any, any>> {
  next(...args: readonly any[]): IterResult<T, Success<T>>;
}
interface Eff<out A, out E = never, out R = never> {
  readonly [TypeId]: Variance<A, E, R>;
  [iterSym](): EffIter<Eff<A, E, R>>;
}
interface Worker<A> {
  readonly enqueue: (item: A) => Eff<void>;
}
declare function mkBad<A>(): Eff<{ enqueue: (element: A) => Eff<boolean> }>;
const ok: Eff<Worker<string>> = mkBad<string>();
void ok;
'
	files := [W2AFileSpec{
		name: 'eff_iter_sigdepth.ts'
		src:  src
	}]
	r_st := w2a_check_files(files, w2a_strict_opts(), .single_threaded, 1)
	assert r_st.diagnostics.len == 0, 'ST expected 0 diagnostics, got ${r_st.diagnostics}'
	for run in 0 .. 3 {
		r_mt := w2a_check_files(files, w2a_strict_opts(), .parallel, 4)
		assert r_mt.diagnostics.len == 0, 'run ${run} MT expected 0 diagnostics, got ${r_mt.diagnostics}'
	}
}
