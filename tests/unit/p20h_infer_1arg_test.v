module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p20h_strict_opts() tsmod.CompilerOptions {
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

fn p20h_check(name string, src string) []diag.Diagnostic {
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
	opts := p20h_strict_opts()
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

fn p20h_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn p20h_fmt_diags(diags []diag.Diagnostic) string {
	mut parts := []string{cap: diags.len}
	for d in diags {
		parts << 'TS${d.code}@${d.start}'
	}
	return parts.join(', ')
}

fn test_p20h_single_param_memo_hits_misses_and_prior() {
	assert checker.wim_key_parity_check_for_test()

	src := '
interface Nested<T> {
	head: {
		value: T;
		meta: {
			list: T[];
			cb: (item: T) => void;
		};
	};
}
interface NestedContra<T> {
	handler: (ev: { payload: T; extra: { tag: string } }) => void;
}
interface Box1<T> {
	a: { x: T; y: { z: T } };
}

declare function unwrap1<T>(v: Nested<T>): T;
declare function unwrap2<U>(v: Nested<U>): U;
declare function unwrapContra<T>(v: NestedContra<T>): T;
declare function combine1<T>(seed: T, first: Box1<T>, second: Box1<T>): T;
declare function unwrapNoParam<T>(v: { a: { b: { c: number } } }): T;
declare function unwrapPair<A, B>(x: Box1<A>, y: Box1<B>): [A, B];

const nNum = { head: { value: 1, meta: { list: [2, 3], cb: (item: number) => {} } } };
const nStr = { head: { value: "hi", meta: { list: ["a"], cb: (item: string) => {} } } };
const ncNum = { handler: (ev: { payload: number; extra: { tag: string } }) => {} };
const ncStr = { handler: (ev: { payload: string; extra: { tag: string } }) => {} };
const bNum = { a: { x: 1, y: { z: 2 } } };
const bStr = { a: { x: "a", y: { z: "b" } } };
const plain = { a: { b: { c: 123 } } };

// Repeated calls exercise n_inf == 1 no-prior/no-fixed miss + commit + hit (non-zero delta).
const a1: number = unwrap1(nNum);
const a2: number = unwrap1(nNum);
const a3: string = unwrap1(nStr);
const a4: string = unwrap1(nStr);
const a5: number = unwrap2(nNum);
const a6: number = unwrap2(nNum);

// Contravariant n_inf == 1 repeated calls.
const c1: number = unwrapContra(ncNum);
const c2: number = unwrapContra(ncNum);
const c3: string = unwrapContra(ncStr);
const c4: string = unwrapContra(ncStr);

// Zero-delta hits (target does not contain T).
const z1 = unwrapNoParam<boolean>(plain);
const z2 = unwrapNoParam<boolean>(plain);
const zok: boolean = z1;
const zok2: boolean = z2;

// Prior candidates on n_inf == 1 must fall through to general path without false blind hit.
const p1: number = combine1(10, bNum, bNum);
const p2: number = combine1(20, bNum, bNum);

// n_inf == 2 no-prior/no-fixed exercises general -> miss_no_prior path.
const pair1: [number, string] = unwrapPair(bNum, bStr);
const pair2: [number, string] = unwrapPair(bNum, bStr);

// Negative checks verify no cross-contamination across source, tp0, contravariant, or prior cands.
const bad1: string = unwrap1(nNum);
const bad2: number = unwrap1(nStr);
const bad3: string = unwrapContra(ncNum);
const bad4: number = unwrapContra(ncStr);
const bad5: [string, number] = unwrapPair(bNum, bStr);
'
	diags := p20h_check('p20h_1arg.ts', src)
	assert p20h_count_code(diags, 2322) == 5, p20h_fmt_diags(diags)
	bad_start := src.index('// Negative checks') or { 0 }
	for d in diags {
		assert d.start >= bad_start, 'unexpected diag before negative block: TS${d.code}@${d.start} in ${p20h_fmt_diags(diags)}'
	}
}

fn test_p20h_mapped_type_key_atom_literal_inference() {
	src := '
type KeysOf<M extends { [k: string]: any }> = { [K in keyof M]: K };
type Tagged<M> = { [K in keyof M]: { key: K; value: M[K] } };

declare function inferKeys<T>(v: { [K in keyof T]: T[K] }): (keyof T);
declare function inferFromRecord<K extends string>(v: { [P in K]: P }): K;
declare function inferTagged<K extends string, V>(v: { [P in K]: { key: P; val: V } }): [K, V];
declare function inferTemplateMap<K extends string>(
	v: { [P in K]: { tag: P; len: number } }
): K;

const rk1: "alpha" | "beta" | "0" = inferFromRecord({ alpha: "alpha", beta: "beta", "0": "0" });
const rk2: "alpha" | "beta" | "0" = inferFromRecord({ alpha: "alpha", beta: "beta", "0": "0" });
const rt1: ["foo" | "bar", number] = inferTagged({
	foo: { key: "foo", val: 1 },
	bar: { key: "bar", val: 2 },
});
const rm1: "id" | "customProp" | "12" = inferTemplateMap({
	id: { tag: "id", len: 1 },
	customProp: { tag: "customProp", len: 2 },
	"12": { tag: "12", len: 3 },
});
const bad_k: "alpha" = inferFromRecord({ alpha: "alpha", beta: "beta" });
const bad_t: ["foo", number] = inferTagged({
	foo: { key: "foo", val: 1 },
	bar: { key: "bar", val: 2 },
});
const bad_m: "id" = inferTemplateMap({
	id: { tag: "id", len: 1 },
	customProp: { tag: "customProp", len: 2 },
});
'
	diags := p20h_check('p20h_mapped.ts', src)
	bad_start := src.index('const bad_k:') or { 0 }
	mut bad_count := 0
	for d in diags {
		assert d.start >= bad_start, 'unexpected diag before negative block: TS${d.code}@${d.start} in ${p20h_fmt_diags(diags)}'
		if d.code == 2322 {
			bad_count++
		}
	}
	assert bad_count == 3, 'expected 3 TS2322 diags, got ${bad_count}: ${p20h_fmt_diags(diags)}'
}
