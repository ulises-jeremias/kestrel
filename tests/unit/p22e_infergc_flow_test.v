module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn p22e_check(src string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
		target:                .es2022
	}
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'p22e.ts'
		path:      'p22e.ts'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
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
	return res
}

fn p22e_diag_codes(res checker.CheckResult) []u32 {
	mut codes := []u32{cap: res.diagnostics.len}
	for d in res.diagnostics {
		codes << d.code
	}
	codes.sort()
	return codes
}

fn test_p22e_call_arg_cache_gc_safety_and_overloads() {
	mut sb := []u8{}
	sb << 'declare function pick(x: { kind: "a"; n: number }, fn: (v: number) => string): string;\n'.bytes()
	sb << 'declare function pick<T>(x: { kind: "b"; v: T }, fn: (v: T) => number): T;\n'.bytes()
	sb << 'declare function pick<T>(x: { kind: "c"; v: T }, fn: (v: T) => boolean, tag?: string): T;\n'.bytes()
	for i in 0 .. 48 {
		// Alternate valid overloaded callback args and failing overload args so CallArgCache
		// stores both fn_param_types slices and cloned Diagnostic slices across >32 entries.
		if i % 3 == 0 {
			sb << 'export const ok_${i} = pick({ kind: "b", v: ${i} }, (v) => v + 1);\n'.bytes()
		} else if i % 3 == 1 {
			sb << 'export const ok2_${i} = pick({ kind: "a", n: ${i} }, (v) => String(v));\n'.bytes()
		} else {
			sb << 'export const bad_${i} = pick({ kind: "c", v: "hi" }, (v) => v.length);\n'.bytes()
		}
	}
	src := sb.bytestr()
	res_st := p22e_check(src, .single_threaded, 1)
	res_fast := p22e_check(src, .fast, 4)
	codes_st := p22e_diag_codes(res_st)
	codes_fast := p22e_diag_codes(res_fast)
	assert codes_st.len == 16, 'expected 16 overload errors, got ${codes_st.len}: ${codes_st}'
	assert codes_fast == codes_st, 'ST vs fast mismatch: st=${codes_st} fast=${codes_fast}'
}

fn test_p22e_infer_dispatch_and_lazy_sig_slots() {
	src := '
interface EmptyBox {}
interface Box<T> { value: T }
interface Pair<A, B> { first: A; second: B }
interface Rec<T> { next: Rec<T>; value: T }
interface LazyApi<A> {
	primOnly(s: string, n: number, flag: "ok"): void;
	mixed<B>(tag: "ok", x: A, y: B, fixed: number): Pair<A, B>;
	noInf<B>(x: NoInfer<B>, y: B): B;
}
declare function matchEmpty(x: EmptyBox): string;
declare function matchBox<T>(x: Box<T>, y: Box<T>): T;
declare function matchPair<A, B>(x: Pair<A, B>, y: Pair<A, B>): [A, B];
declare function matchRec<T>(x: Rec<T>): T;
declare function matchFn(fn: (a: string, b: number) => boolean): boolean;
declare function takeLazy<A>(api: LazyApi<A>): A;

declare const e: EmptyBox;
declare const bNum: Box<number>;
declare const pSN: Pair<string, number>;
declare const rStr: Rec<string>;
declare const apiNum: LazyApi<number>;
declare const plainFn: (a: string, b: number) => boolean;

export const r1: string = matchEmpty(e);
export const r2: number = matchBox(bNum, bNum);
export const r3: [string, number] = matchPair(pSN, pSN);
export const r4: string = matchRec(rStr);
export const r5: boolean = matchFn(plainFn);
export const r6: number = takeLazy(apiNum);
export const bad1: string = matchBox(bNum, bNum);
export const bad2: string = takeLazy(apiNum);
export const badNoInf1: number = apiNum.noInf("wrong", 42);
export const badNoInf2: string = apiNum.noInf(1, 2);
'
	res_st := p22e_check(src, .single_threaded, 1)
	res_fast := p22e_check(src, .fast, 4)
	codes_st := p22e_diag_codes(res_st)
	codes_fast := p22e_diag_codes(res_fast)
	assert codes_st.len >= 3, 'expected at least 3 errors (bad1, bad2, badNoInf), got ${codes_st}'
	assert codes_fast == codes_st, 'ST vs fast mismatch: st=${codes_st} fast=${codes_fast}'
}

fn test_p22e_flow_walk_bloom_assign_call_and_closure() {
	src := '
function assertStr(x: unknown): asserts x is string {
	if (typeof x !== "string") throw new Error("nope");
}
function noop(n: number): number {
	return n + 1;
}
function walkBranches(x: string | number | null, obj: { a: number; b: number }): number {
	let a = 1;
	let b = 2;
	let c = 3;
	const { a: da, b: db } = obj;
	a = noop(a);
	b = noop(b);
	c = noop(c);
	let res = da + db + a + b + c;
	const readCaptured = () => {
		if (x === null) return 0;
		return typeof x === "string" ? x.length : x;
	};
	if (typeof x === "string") {
		a = 10;
		b = 20;
		c = 30;
		res += noop(res) + x.length;
	} else {
		assertStr(x);
		a = 40;
		res += x.length;
	}
	return res + readCaptured();
}
export const out: number = walkBranches("abc", { a: 1, b: 2 });
export const badOut: string = walkBranches("abc", { a: 1, b: 2 });
'
	res_st := p22e_check(src, .single_threaded, 1)
	res_fast := p22e_check(src, .fast, 4)
	codes_st := p22e_diag_codes(res_st)
	codes_fast := p22e_diag_codes(res_fast)
	assert codes_st == [u32(2322)], 'expected [2322], got ${codes_st}'
	assert codes_fast == codes_st, 'ST vs fast mismatch: st=${codes_st} fast=${codes_fast}'
}
