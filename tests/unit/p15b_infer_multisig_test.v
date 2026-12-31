module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

fn p15b_strict_opts() tsmod.CompilerOptions {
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

fn p15b_check(name string, src string) []diag.Diagnostic {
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
	opts := p15b_strict_opts()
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

fn p15b_fmt_diags(diags []diag.Diagnostic) string {
	mut parts := []string{cap: diags.len}
	for d in diags {
		parts << 'TS${d.code}@${d.start}'
	}
	return parts.join(', ')
}

fn p15b_count_code(diags []diag.Diagnostic, code int) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn p15b_ref_dedup(sigs []u32) []u32 {
	mut out := []u32{cap: sigs.len}
	for i, s in sigs {
		mut dup := false
		for j in 0 .. i {
			if sigs[j] == s {
				dup = true
				break
			}
		}
		if !dup {
			out << s
		}
	}
	return out
}

fn test_p15b_wim_key_fast_vs_slow_parity_n0_to_6() {
	assert checker.wim_key_parity_check_for_test()

	src := '
interface Box1<A> { a: A; x: number; y: string; z: boolean; }
interface Box2<A, B> { a: A; b: B; x: number; y: string; }
interface Box3<A, B, C> { a: A; b: B; c: C; x: number; y: string; }
interface Box4<A, B, C, D> { a: A; b: B; c: C; d: D; x: number; y: string; }
interface Box5<A, B, C, D, E> { a: A; b: B; c: C; d: D; e: E; x: number; }
interface Box6<A, B, C, D, E, F> { a: A; b: B; c: C; d: D; e: E; f: F; }

declare function f0(v: { x: number; y: string; z: boolean }): number;
declare function f1<A>(v: Box1<A>): A;
declare function f1b<A>(v: Box1<A>, w: { a: A }): A;
declare function f2<A, B>(v: Box2<A, B>): [A, B];
declare function f3<A, B, C>(v: Box3<A, B, C>): [A, B, C];
declare function f3b<A, B, C>(v: Box3<A, B, C>): [C, B, A];
declare function f4<A, B, C, D>(v: Box4<A, B, C, D>): [A, B, C, D];
declare function f4b<A, B, C, D>(v: Box4<A, B, C, D>): [D, C, B, A];
declare function f5<A, B, C, D, E>(v: Box5<A, B, C, D, E>): [A, B, C, D, E];
declare function f6<A, B, C, D, E, F>(v: Box6<A, B, C, D, E, F>): [A, B, C, D, E, F];

const obj1 = { a: 1, x: 2, y: "hi", z: true };
const obj2 = { a: 1, b: "s", x: 2, y: "hi" };
const obj3 = { a: 1, b: "s", c: true, x: 2, y: "hi" };
const obj4 = { a: 1, b: "s", c: true, d: { k: 1 }, x: 2, y: "hi" };
const obj5 = { a: 1, b: "s", c: true, d: 4, e: "e", x: 2 };
const obj6 = { a: 1, b: "s", c: true, d: 4, e: "e", f: false };

const r0: number = f0(obj1);
const r1_1: number = f1(obj1);
const r1_2: number = f1(obj1);
const r1p: number = f1b(obj1, obj1);
const r1pBad: number = f1b(obj1, { a: "alt" });
const r2_1: [number, string] = f2(obj2);
const r2_2: [number, string] = f2(obj2);
const r3_1: [number, string, boolean] = f3(obj3);
const r3_2: [number, string, boolean] = f3(obj3);
const r3b_1: [boolean, string, number] = f3b(obj3);
const r3b_2: [boolean, string, number] = f3b(obj3);
const r4_1: [number, string, boolean, { k: number }] = f4(obj4);
const r4_2: [number, string, boolean, { k: number }] = f4(obj4);
const r4b_1: [{ k: number }, boolean, string, number] = f4b(obj4);
const r4b_2: [{ k: number }, boolean, string, number] = f4b(obj4);
const r5_1: [number, string, boolean, number, string] = f5(obj5);
const r5_2: [number, string, boolean, number, string] = f5(obj5);
const r6_1: [number, string, boolean, number, string, boolean] = f6(obj6);
const r6_2: [number, string, boolean, number, string, boolean] = f6(obj6);

// Negative checks verify exact inferred tuples (no false-positive memo hits).
const bad3: [string, number, boolean] = f3(obj3);
const bad4: [number, string, number, { k: number }] = f4(obj4);
const bad6: [number, string, boolean, number, string, number] = f6(obj6);
'
	diags := p15b_check('wim_parity.ts', src)
	assert p15b_count_code(diags, 2322) == 4, p15b_fmt_diags(diags)
	assert p15b_count_code(diags, 2345) == 0, p15b_fmt_diags(diags)
}

fn test_p15b_infer_from_signature_non_lazy_and_lazy_parity() {
	src := '
interface Tag { tag: string; extra: number; }
interface Wrap<U> { value: U; }
interface Pair<A, B> {
	apply(t: Tag, n: number, s: string): Tag;
	zero(): Tag;
	one(x: A): A;
	two(x: A, y: B): [A, B];
	rest(x: A, ...ys: B[]): [A, B[]];
}

declare function callNonLazy<T>(p: {
	apply(t: Tag, n: number, s: string): Tag;
	zero(): Tag;
	pick(v: T): T;
}): T;

declare function callLazy<T>(p: Pair<T, string>): T;
declare function callRestSrc<T>(cb: (a: T, b: number) => void): T;
declare function callFixedThenUnfixed<T>(fn: (t: Tag) => Tag, a: T, b: (x: T) => void): T;
declare function callTwoCtx<T>(fn: (t: Tag, u: number) => Tag, g: (x: T) => T): T;

declare const nonLazyObj: {
	apply(t: Tag, n: number, s: string): Tag;
	zero(): Tag;
	pick(v: number): number;
};

declare const lazyObj: Pair<boolean, string>;

const ok1: number = callNonLazy(nonLazyObj);
const ok2: number = callNonLazy(nonLazyObj);
const ok3: boolean = callLazy(lazyObj);
const ok4: boolean = callLazy(lazyObj);
const ok5: string = callRestSrc((...args: [string, number]) => {});
const ok6: string = callTwoCtx((t: Tag, u: number) => t, (x: string) => x);
const ok7: number = callFixedThenUnfixed((t: Tag) => t, 123, (x: number) => {});

const bad1: string = callNonLazy(nonLazyObj);
const bad2: number = callLazy(lazyObj);
const bad3: boolean = callFixedThenUnfixed((t: Tag) => t, 123, (x: number) => {});

// Soundness: same generic signature used first with T constrained/fixed by context and then unfixed.
declare function sameTp<T>(a: (t: Tag) => Tag, b: (x: T) => void, c: (x: T) => T): T;
const s1: number = sameTp((t: Tag) => t, (x: number) => {}, (x: number) => x);
const s2: string = sameTp((t: Tag) => t, (x: string) => {}, (x: string) => x);
const sBad: number = sameTp((t: Tag) => t, (x: string) => {}, (x: string) => x);
'
	diags := p15b_check('infer_sig_parity.ts', src)
	assert p15b_count_code(diags, 2322) == 4, p15b_fmt_diags(diags)
	assert p15b_count_code(diags, 2345) == 0, p15b_fmt_diags(diags)
}

fn test_p15b_resolve_call_multi_sig_dedup_order_over_8_and_over_64() {
	// 1. Direct open-set dedup order verification for >8, >64, and >320 including nil (0).
	mut s12 := [u32(5), 2, 5, 0, 9, 2, 11, 0, 7, 9, 13, 5]
	assert checker.ovl_seen_dedup_check_for_test(s12) == p15b_ref_dedup(s12)

	mut s80 := []u32{cap: 80}
	for i in 0 .. 80 {
		s80 << u32((i * 7) % 29)
	}
	assert checker.ovl_seen_dedup_check_for_test(s80) == p15b_ref_dedup(s80)

	mut s360 := []u32{cap: 360}
	for i in 0 .. 360 {
		s360 << u32((i * 13) % 107)
	}
	assert checker.ovl_seen_dedup_check_for_test(s360) == p15b_ref_dedup(s360)

	// 2. End-to-end merged interface overload resolution with >8 (16) and >64 (80) and >320 (340) overloads.
	mut b := 'interface Ov16 {\n'
	for i in 0 .. 12 {
		b += '  (x: "m${i}"): ${i};\n'
	}
	// Duplicate identical signatures plus winner followed by a conflicting later return type.
	b += '  (x: "dup"): string;\n'
	b += '  (x: "dup"): string;\n'
	b += '  (x: "dup"): number;\n'
	b += '  (x: "last"): boolean;\n'
	b += '}\n'
	b += 'declare const ov16: Ov16;\n'
	b += 'const v16_a: string = ov16("dup");\n'
	b += 'const v16_b: number = ov16("dup");\n' // TS2322: first-occurrence order must win
	b += 'const v16_c: boolean = ov16("last");\n'
	b += 'declare const anyVal: any;\n'
	b += 'const v16_any: 0 = ov16(anyVal);\n'

	b += 'interface Ov80 {\n'
	for i in 0 .. 72 {
		b += '  (x: "k${i}"): "r${i}";\n'
	}
	b += '  (x: "k0"): "r0";\n'
	b += '  (x: "k35"): "r35";\n'
	b += '  (x: "k71"): "r71";\n'
	b += '  (x: "k71"): "WRONG";\n'
	b += '  (x: "k10", extra: number): number;\n'
	b += '  (x: "tail"): { ok: true };\n'
	b += '  (x: "tail"): { ok: false };\n'
	b += '  <const T extends string>(x: T, tag: 1): T;\n'
	b += '}\n'
	b += 'declare const ov80: Ov80;\n'
	b += 'const v80_a: "r71" = ov80("k71");\n'
	b += 'const v80_b: "WRONG" = ov80("k71");\n' // TS2322
	b += 'const v80_c: { ok: true } = ov80("tail");\n'
	b += 'const v80_d: { ok: false } = ov80("tail");\n' // TS2322
	b += 'const v80_e: "abc" = ov80("abc", 1);\n'
	b += 'const v80_f: "r0" = ov80(anyVal);\n'

	b += 'interface Ov340 {\n'
	for i in 0 .. 336 {
		b += '  (x: "q${i}"): "w${i}";\n'
	}
	b += '  (x: "q335"): "w335";\n'
	b += '  (x: "q335"): "NO";\n'
	b += '  (x: "end"): 42;\n'
	b += '  (x: "end"): 99;\n'
	b += '}\n'
	b += 'declare const ov340: Ov340;\n'
	b += 'const v340_a: "w335" = ov340("q335");\n'
	b += 'const v340_b: "NO" = ov340("q335");\n' // TS2322
	b += 'const v340_c: 42 = ov340("end");\n'
	b += 'const v340_d: 99 = ov340("end");\n' // TS2322

	diags := p15b_check('multi_sig_dedup.ts', b)
	assert p15b_count_code(diags, 2322) == 5, p15b_fmt_diags(diags)
	assert p15b_count_code(diags, 2345) == 0, p15b_fmt_diags(diags)
}
