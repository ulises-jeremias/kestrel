module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p21d_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2015
		module:                .commonjs
	}
}

fn p21d_check(name string, src string) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	opts := p21d_strict_opts()
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved)
	mut res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	mut out := []diag.Diagnostic{len: res.diagnostics.len}
	for i, d in res.diagnostics {
		out[i] = d
	}
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return out
}

fn p21d_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn p21d_fmt_diags(diags []diag.Diagnostic) string {
	mut parts := []string{cap: diags.len}
	for d in diags {
		parts << 'TS${d.code}@${d.start}'
	}
	return parts.join(', ')
}

fn test_p21d_two_param_memo_hits_misses_contra_and_prior() {
	assert checker.wim_key_parity_check_for_test()

	src := '
interface PairBox<A, B> {
	left: { val: A; deep: { list: A[] } };
	right: { val: B; deep: { fn: (x: B) => void } };
}
interface PairContra<A, B> {
	cb: (ev: { a: A; b: B; extra: { tag: string } }) => void;
}
interface Nested1<T> {
	head: { x: T; tail: { y: T } };
}

declare function unwrapPair<A, B>(p: PairBox<A, B>): [A, B];
declare function unwrapPairAlt<X, Y>(p: PairBox<X, Y>): [X, Y];
declare function unwrapPairContra<A, B>(p: PairContra<A, B>): [A, B];
declare function unwrapPairPrior<A, B>(seed: A, p: PairBox<A, B>, q: PairBox<A, B>): [A, B];
declare function unwrapPairNoParam<A, B>(v: { a: { b: { c: number } } }): [A, B];
declare function unwrapOne<T>(v: Nested1<T>): T;

const pNS = {
	left: { val: 1, deep: { list: [2] } },
	right: { val: "ok", deep: { fn: (x: string) => {} } },
};
const pSN = {
	left: { val: "ok", deep: { list: ["a"] } },
	right: { val: 1, deep: { fn: (x: number) => {} } },
};
const pcNS = { cb: (ev: { a: number; b: string; extra: { tag: string } }) => {} };
const pcSN = { cb: (ev: { a: string; b: number; extra: { tag: string } }) => {} };
const n1 = { head: { x: 1, tail: { y: 2 } } };
const plain = { a: { b: { c: 42 } } };

// Repeated n_inf == 2 no-prior/no-fixed calls exercise miss + commit + hit.
const r1: [number, string] = unwrapPair(pNS);
const r2: [number, string] = unwrapPair(pNS);
const r3: [string, number] = unwrapPair(pSN);
const r4: [string, number] = unwrapPair(pSN);
const r5: [number, string] = unwrapPairAlt(pNS);
const r6: [number, string] = unwrapPairAlt(pNS);

// Contravariant n_inf == 2 repeated calls + contra candidate push/dedup.
const c1: [number, string] = unwrapPairContra(pcNS);
const c2: [number, string] = unwrapPairContra(pcNS);
const c3: [string, number] = unwrapPairContra(pcSN);
const c4: [string, number] = unwrapPairContra(pcSN);

// Prior candidates on n_inf == 2 must fall through to general path (no false blind hit).
const pr1: [number, string] = unwrapPairPrior(10, pNS, pNS);
const pr2: [number, string] = unwrapPairPrior(20, pNS, pNS);

// Zero-delta n_inf == 2 hit.
const z1 = unwrapPairNoParam<boolean, string>(plain);
const z2 = unwrapPairNoParam<boolean, string>(plain);
const zok1: [boolean, string] = z1;
const zok2: [boolean, string] = z2;

// n_inf == 1 path still exact.
const o1: number = unwrapOne(n1);
const o2: number = unwrapOne(n1);

// Negative checks verify no cross-contamination across source, tp0/tp1, contra, or prior.
const bad1: [string, number] = unwrapPair(pNS);
const bad2: [number, string] = unwrapPair(pSN);
const bad3: [string, number] = unwrapPairContra(pcNS);
const bad4: [number, string] = unwrapPairContra(pcSN);
const bad5: string = unwrapOne(n1);
'
	diags := p21d_check('p21d_2arg.ts', src)
	assert p21d_count_code(diags, 2322) == 5, p21d_fmt_diags(diags)
	bad_start := src.index('// Negative checks') or { 0 }
	for d in diags {
		assert d.start >= bad_start, 'unexpected diag before negative block: TS${d.code}@${d.start} in ${p21d_fmt_diags(diags)}'
	}
}

fn test_p21d_lazy_signature_repeated_params_and_ret_cache() {
	src := '
interface Wrapper<T> {
	value: T;
	tag: string;
}
interface Builder<S, T> {
	// Multiple parameters and return share identical lazy instantiated target types.
	combine: (
		a: Wrapper<T>,
		b: Wrapper<T>,
		c: Wrapper<T>,
		d: S,
		e: S
	) => Wrapper<T>;
	withRest: (
		a: Wrapper<T>,
		b: Wrapper<T>,
		...rest: S[]
	) => Wrapper<T>;
}

declare function useBuilder<T>(
	b: Builder<string, T>
): (
	fn: (
		a: Wrapper<T>,
		b: Wrapper<T>,
		c: Wrapper<T>,
		d: string,
		e: string
	) => Wrapper<T>
) => T;
declare function inferFromBuilder<T>(
	b: Builder<number, T>
): T;
declare function acceptNum(fn: (
	a: Wrapper<number>,
	b: Wrapper<number>,
	c: Wrapper<number>,
	d: string,
	e: string
) => Wrapper<number>): void;

declare const bNum: Builder<string, number>;
declare const bStr: Builder<string, string>;
declare const bMixed: Builder<number, boolean>;

const v1: number = useBuilder(bNum)((a, b, c, d, e) => a);
const v2: string = useBuilder(bStr)((a, b, c, d, e) => b);
const v3: boolean = inferFromBuilder(bMixed);

// Repeated lazy instantiated signature with many distinct repeated slots (also >8 params).
interface Wide<T> {
	f: (
		p0: Wrapper<T>,
		p1: Wrapper<T>,
		p2: Wrapper<T>,
		p3: Wrapper<T>,
		p4: Wrapper<T>,
		p5: Wrapper<T>,
		p6: Wrapper<T>,
		p7: Wrapper<T>,
		p8: T,
		p9: T
	) => Wrapper<T>;
}
declare function runWide<T>(
	w: Wide<T>,
	fn: (
		p0: Wrapper<T>,
		p1: Wrapper<T>,
		p2: Wrapper<T>,
		p3: Wrapper<T>,
		p4: Wrapper<T>,
		p5: Wrapper<T>,
		p6: Wrapper<T>,
		p7: Wrapper<T>,
		p8: T,
		p9: T
	) => Wrapper<T>
): T;
declare const wNum: Wide<number>;
const w1: number = runWide(wNum, (p0, p1, p2, p3, p4, p5, p6, p7, p8, p9) => p0);

// Negative checks
const bad1: string = useBuilder(bNum)((a, b, c, d, e) => a);
const bad2: number = useBuilder(bStr)((a, b, c, d, e) => b);
const bad3: string = runWide(wNum, (p0, p1, p2, p3, p4, p5, p6, p7, p8, p9) => p0);
'
	diags := p21d_check('p21d_lazy.ts', src)
	assert p21d_count_code(diags, 2322) == 3, p21d_fmt_diags(diags)
	bad_start := src.index('// Negative checks') or { 0 }
	for d in diags {
		assert d.start >= bad_start, 'unexpected diag before negative block: TS${d.code}@${d.start} in ${p21d_fmt_diags(diags)}'
	}
}
