module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p17c_strict_opts() tsmod.CompilerOptions {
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

fn p17c_check(name string, src string) []diag.Diagnostic {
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
	opts := p17c_strict_opts()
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

fn p17c_fmt_diags(diags []diag.Diagnostic) string {
	mut parts := []string{cap: diags.len}
	for d in diags {
		parts << 'TS${d.code}@${d.start}'
	}
	return parts.join(', ')
}

fn p17c_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_p17c_wim_extended_le8_and_prior_key_reuse() {
	assert checker.wim_key_parity_check_for_test()

	src := '
interface B0 { tag: number; }
interface B1<A> { a: A; }
interface B2<A, B> { a: A; b: B; }
interface B5<A, B, C, D, E> { a: A; b: B; c: C; d: D; e: E; }
interface B6<A, B, C, D, E, F> { a: A; b: B; c: C; d: D; e: E; f: F; }
interface B7<A, B, C, D, E, F, G> { a: A; b: B; c: C; d: D; e: E; f: F; g: G; }
interface B8<A, B, C, D, E, F, G, H> { a: A; b: B; c: C; d: D; e: E; f: F; g: G; h: H; }
interface B9<A, B, C, D, E, F, G, H, I> { a: A; b: B; c: C; d: D; e: E; f: F; g: G; h: H; i: I; }
interface B10<A, B, C, D, E, F, G, H, I, J> { a: A; b: B; c: C; d: D; e: E; f: F; g: G; h: H; i: I; j: J; }

declare function f0(v: B0): number;
declare function f1<A>(v: B1<A>): A;
declare function f2<A, B>(v: B2<A, B>): [A, B];
declare function f5<A, B, C, D, E>(v: B5<A, B, C, D, E>): [A, B, C, D, E];
declare function f5p<A, B, C, D, E>(v: B5<A, B, C, D, E>, w: B5<A, B, C, D, E>): [A, B, C, D, E];
declare function f6<A, B, C, D, E, F>(v: B6<A, B, C, D, E, F>): [A, B, C, D, E, F];
declare function f7<A, B, C, D, E, F, G>(v: B7<A, B, C, D, E, F, G>): [A, B, C, D, E, F, G];
declare function f8<A, B, C, D, E, F, G, H>(v: B8<A, B, C, D, E, F, G, H>): [A, B, C, D, E, F, G, H];
declare function f8p<A, B, C, D, E, F, G, H>(
	seed: A,
	v: B8<A, B, C, D, E, F, G, H>,
	w: B8<A, B, C, D, E, F, G, H>
): [A, B, C, D, E, F, G, H];
declare function f9p<A, B, C, D, E, F, G, H, I>(
	seed: A,
	v: B9<A, B, C, D, E, F, G, H, I>,
	w: B9<A, B, C, D, E, F, G, H, I>
): [A, B, C, D, E, F, G, H, I];
declare function f10p<A, B, C, D, E, F, G, H, I, J>(
	seed: A,
	v: B10<A, B, C, D, E, F, G, H, I, J>,
	w: B10<A, B, C, D, E, F, G, H, I, J>
): [A, B, C, D, E, F, G, H, I, J];

const o0 = { tag: 1 };
const o1 = { a: 1 };
const o2 = { a: 1, b: "x" };
const o5 = { a: 1, b: "b", c: true, d: 4, e: "e" };
const o6 = { a: 1, b: "b", c: true, d: 4, e: "e", f: false };
const o7 = { a: 1, b: "b", c: true, d: 4, e: "e", f: false, g: 7 };
const o8 = { a: 1, b: "b", c: true, d: 4, e: "e", f: false, g: 7, h: "h" };
const o9 = { a: 1, b: "b", c: true, d: 4, e: "e", f: false, g: 7, h: "h", i: true };
const o10 = { a: 1, b: "b", c: true, d: 4, e: "e", f: false, g: 7, h: "h", i: true, j: 10 };

const r0: number = f0(o0);
const r1: number = f1(o1);
const r2: [number, string] = f2(o2);
const r5_1: [number, string, boolean, number, string] = f5(o5);
const r5_2: [number, string, boolean, number, string] = f5(o5);
const r5p_1: [number, string, boolean, number, string] = f5p(o5, o5);
const r5p_2: [number, string, boolean, number, string] = f5p(o5, o5);
const r6_1: [number, string, boolean, number, string, boolean] = f6(o6);
const r6_2: [number, string, boolean, number, string, boolean] = f6(o6);
const r7_1: [number, string, boolean, number, string, boolean, number] = f7(o7);
const r7_2: [number, string, boolean, number, string, boolean, number] = f7(o7);
const r8_1: [number, string, boolean, number, string, boolean, number, string] = f8(o8);
const r8_2: [number, string, boolean, number, string, boolean, number, string] = f8(o8);
const r8p_1: [number, string, boolean, number, string, boolean, number, string] = f8p(1, o8, o8);
const r8p_2: [number, string, boolean, number, string, boolean, number, string] = f8p(1, o8, o8);
const r9p_1: [number, string, boolean, number, string, boolean, number, string, boolean] = f9p(1, o9, o9);
const r9p_2: [number, string, boolean, number, string, boolean, number, string, boolean] = f9p(1, o9, o9);
const r10p_1: [number, string, boolean, number, string, boolean, number, string, boolean, number] = f10p(1, o10, o10);
const r10p_2: [number, string, boolean, number, string, boolean, number, string, boolean, number] = f10p(1, o10, o10);

// Negative checks verify exact inferred tuples (no false memo hits across arities or prior cands).
const bad5: [number, string, boolean, number, number] = f5(o5);
const bad7: [number, string, boolean, number, string, boolean, string] = f7(o7);
const bad8: [number, string, boolean, number, string, boolean, number, number] = f8(o8);
const bad9p: [number, string, boolean, number, string, boolean, number, string, number] = f9p(1, o9, o9);
const bad10p: [number, string, boolean, number, string, boolean, number, string, boolean, string] = f10p(1, o10, o10);
'
	diags := p17c_check('p17c_wim.ts', src)
	assert p17c_count_code(diags, 2322) == 5, p17c_fmt_diags(diags)
	assert p17c_count_code(diags, 2345) == 0, p17c_fmt_diags(diags)
}

fn test_p17c_contextual_union_property_lookup_and_cache() {
	src := '
type Action =
	| { kind: "inc"; amount: number; tag: "u" | "v"; readonly flag: boolean }
	| { kind: "dec"; step: number; tag: "u" | "v"; meta?: { code: "ok" | "err" } }
	| { kind: "reset"; tag: "w" }
	| undefined
	| null;

type DictOrObj =
	| { kind: "x"; mode: "fast" | "safe" }
	| { [key: string]: number };

type BigUnion =
	| { kind: "k0"; p: "a" }
	| { kind: "k1"; p: "a" }
	| { kind: "k2"; p: "b" }
	| { kind: "k3"; p: "c" }
	| { kind: "k4"; p: "d" }
	| { kind: "k5"; p: "e" }
	| { kind: "k6"; p: "f" }
	| { kind: "k7"; p: "g" }
	| { kind: "k8"; p: "h" }
	| { kind: "k9"; p: "i" };

declare function dispatch(a: Action): void;
declare function takeDict(v: DictOrObj): void;
declare function takeBig(v: BigUnion): void;

// Repeated discriminated union literals exercise ctx_prop_slots hits and null/undefined skipping.
dispatch({ kind: "inc", amount: 1, tag: "u", flag: true });
dispatch({ kind: "inc", amount: 2, tag: "v", flag: false });
dispatch({ kind: "dec", step: 3, tag: "u", meta: { code: "ok" } });
dispatch({ kind: "dec", step: 4, tag: "v", meta: { code: "err" } });
dispatch({ kind: "reset", tag: "w" });

// One arm has an explicit property, another has a string index signature.
takeDict({ kind: "x", mode: "fast" });
takeDict({ other: 42 });

// >8 union members exercises heap path, dedup, and caching.
takeBig({ kind: "k0", p: "a" });
takeBig({ kind: "k1", p: "a" });
takeBig({ kind: "k8", p: "h" });
takeBig({ kind: "k9", p: "i" });

// Invalid contextual property literals must still fail.
dispatch({ kind: "inc", amount: 1, tag: "bad", flag: true });
dispatch({ kind: "dec", step: 3, tag: "u", meta: { code: "nope" } });
takeBig({ kind: "k9", p: "zzz" });
'
	diags := p17c_check('p17c_ctx_prop.ts', src)
	assert p17c_count_code(diags, 2322) + p17c_count_code(diags, 2345) >= 3, p17c_fmt_diags(diags)
	// First 11 valid calls must stay error-free: verify only errors belong to the last 3 lines.
	bad_line_start := src.index('// Invalid contextual property literals') or { 0 }
	for d in diags {
		assert d.start >= bad_line_start, 'unexpected diag before negative block: TS${d.code}@${d.start} in ${p17c_fmt_diags(diags)}'
	}
}
