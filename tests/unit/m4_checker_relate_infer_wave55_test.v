module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w55_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptrs := []&ast.SourceFileData{}
	mut bf_ptrs := []&binder.BoundFile{}
	mut fid_idx := u32(1)
	for name, src in files {
		kind := if name.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, kind, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid_idx)
		fid_idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sf_ptrs << sf_ptr
		bf_ptrs << bf_ptr
	}
	mut env := checker.build_program_env(sf_ptrs, bf_ptrs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bf_ptrs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sf_ptrs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w55_covariant_contravariant_visited_and_base_type_inference() {
	src := '
interface BaseBox<T> {
	readonly val: T;
}

class DerivedBox<A, B> implements BaseBox<A> {
	readonly val: A;
	readonly extra: B;
	constructor(v: A, e: B) {
		this.val = v;
		this.extra = e;
	}
}

interface EffectLike<out A, out E, in R> {
	readonly _A: () => A;
	readonly _E: () => E;
	readonly _R: (_: R) => void;
}

declare function matchOpt<A, B1, B2>(opts: {
	readonly onNone: () => B1;
	readonly onSome: (a: A) => B2;
}): (opt: A | undefined) => B1 | B2;

declare function flatMapEff<A, E, R, B, E2, R2>(
	eff: EffectLike<A, E, R>,
	f: (a: A) => EffectLike<B, E2, R2>
): EffectLike<B, E | E2, R & R2>;

declare function extractBase<T>(b: BaseBox<T>): T;
declare function useOther(x: DerivedBox<number, string>): number;

function runTest<A, E, R>(
	eff: EffectLike<A, E, R>,
	flag: string | undefined,
	eff2: EffectLike<number, E, R>
): EffectLike<A | number, E, R> {
	const db = new DerivedBox<number, string>(42, "hi");
	const v1: number = extractBase(db);
	const v2: number = useOther(db);
	void v1;
	void v2;
	return flatMapEff(eff, (a) =>
		matchOpt({
			onNone: () => eff,
			onSome: () => eff2,
		})(flag ? a : undefined)
	);
}
'
	r_st := w55_check_files({
		'w55_infer.ts': src
	}, .single_threaded, 1)
	assert r_st.diagnostics.len == 0, 'expected 0 errors in single_threaded, got ${r_st.diagnostics.len}: ${r_st.diagnostics}'
	r_fast := w55_check_files({
		'w55_infer.ts': src
	}, .fast, 2)
	assert r_fast.diagnostics.len == 0, 'expected 0 errors in fast, got ${r_fast.diagnostics.len}: ${r_fast.diagnostics}'
}

fn test_w55_base_miss_cache_does_not_suppress_valid_class_inference() {
	src := '
interface TagA<T> { readonly a: T; }
interface TagB<T> { readonly b: T; }

class BaseImpl<X> {
	readonly a: X;
	constructor(a: X) { this.a = a; }
}

class SubImpl<X, Y> extends BaseImpl<X> implements TagA<X> {
	readonly y: Y;
	constructor(a: X, y: Y) {
		super(a);
		this.y = y;
	}
}

declare function needB<T>(v: TagB<T>): T;
declare function needBase<T>(v: BaseImpl<T>): T;

export function checkMissThenHit() {
	const s = new SubImpl<string, number>("ok", 1);
	// Negative check against unrelated TagB populates miss cache; subsequent BaseImpl hit must still infer string.
	const bad = s as unknown as TagB<boolean>;
	const b1: boolean = needB(bad);
	const x1: string = needBase(s);
	return [b1, x1];
}
'
	r := w55_check_files({
		'w55_base_miss.ts': src
	}, .single_threaded, 1)
	assert r.diagnostics.len == 0, 'expected 0 errors, got ${r.diagnostics.len}: ${r.diagnostics}'
}

fn test_w55_rest_param_source_signature_unwrap_and_subscribable_variance_determinism() {
	sub_src := '
type Partial<T> = { [P in keyof T]?: T[P] };
export interface Observer<TValue, TError> {
	next: (value: TValue) => void;
	error: (err: TError) => void;
	complete: () => void;
}
export interface Subscribable<TValue, TError> {
	subscribe(observer?: Partial<Observer<TValue, TError>>): void;
}
export type Operator<TValueBefore, TErrorBefore, TValueAfter, TErrorAfter> = (
	obs: Subscribable<TValueBefore, TErrorBefore>
) => Subscribable<TValueAfter, TErrorAfter>;
export interface Observable<TValue, TError> extends Subscribable<TValue, TError> {
	pipe<A, AE>(op1: Operator<TValue, TError, A, AE>): Observable<A, AE>;
	pipe<A, AE, B, BE>(
		op1: Operator<TValue, TError, A, AE>,
		op2: Operator<A, AE, B, BE>
	): Observable<B, BE>;
}
export declare function tap<TValue, TError>(
	observer: Partial<Observer<TValue, TError>>
): Operator<TValue, TError, TValue, TError>;
export declare function share<TValue, TError>(): Operator<TValue, TError, TValue, TError>;
export declare function observable<TValue, TError>(
	init: (observer: Observer<TValue, TError>) => void
): Observable<TValue, TError>;
declare function mockFn(): (...args: any[]) => any;

export function runTap() {
	const taps = {
		next: mockFn(),
		complete: mockFn(),
		error: mockFn(),
	};
	const obs = observable<number, Error>((observer) => {
		observer.next(1);
	}).pipe(share(), tap(taps));
	const s1: Subscribable<number, Error> = obs;
	void s1;
	return obs;
}
'
	// Also test nested callback triggering sig_rel_depth >= 1 before touching Subscribable variance
	outer_src := '
import { Observable, Subscribable, observable, share, tap } from "./sub";
declare function wrapCb(fn: (a: (x: (y: Subscribable<number, Error>) => void) => void) => void): void;
declare function mockFn(): (...args: any[]) => any;

export function nestedTrigger() {
	wrapCb((inner) => {
		inner((s) => {
			const x: Observable<number, Error> = s as Observable<number, Error>;
			void x;
		});
	});
	const taps = { next: mockFn(), complete: mockFn(), error: mockFn() };
	return observable<number, Error>((o) => o.next(1)).pipe(share(), tap(taps));
}
'
	for _ in 0 .. 4 {
		r1 := w55_check_files({
			'sub.ts':   sub_src
			'outer.ts': outer_src
		}, .single_threaded, 1)
		assert r1.diagnostics.len == 0, 'expected 0 errors in single_threaded, got ${r1.diagnostics.len}: ${r1.diagnostics}'
		r2 := w55_check_files({
			'outer.ts': outer_src
			'sub.ts':   sub_src
		}, .fast, 2)
		assert r2.diagnostics.len == 0, 'expected 0 errors in fast, got ${r2.diagnostics.len}: ${r2.diagnostics}'
	}
}

fn test_w56_nested_variance_probe_preserves_sig_rel_depth() {
	src := '
interface ChainA<T> {
	step(cb: (b: ChainB<T>) => void): ChainB<ChainA<T>>;
}
interface ChainB<T> {
	next(cb: (a: ChainA<T>) => void): ChainA<ChainB<T>>;
}
interface Outer<T> {
	run(a: ChainA<T>): ChainB<T>;
}

export function checkNestedVariance(
	o1: Outer<string>,
	o2: Outer<string | number>,
	c1: ChainA<string>
): Outer<string | number> {
	const x: ChainA<string | number> = c1;
	void x;
	return o1 as Outer<string | number> | typeof o2;
}
'
	r_st := w55_check_files({
		'w56_nested_var.ts': src
	}, .single_threaded, 1)
	assert r_st.diagnostics.len == 0, 'expected 0 errors in single_threaded, got ${r_st.diagnostics.len}: ${r_st.diagnostics}'
	r_fast := w55_check_files({
		'w56_nested_var.ts': src
	}, .fast, 2)
	assert r_fast.diagnostics.len == 0, 'expected 0 errors in fast, got ${r_fast.diagnostics.len}: ${r_fast.diagnostics}'
}
