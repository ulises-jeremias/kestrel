module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w63_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, .ts, atoms, unsafe { nil })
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

fn test_w63_effect_fn_rest_args_no_cyclic_args_leak() {
	src := '
interface Effect<A, E = never, R = never> {
	readonly _A: () => A;
	readonly _E: () => E;
	readonly _R: () => R;
}
interface Generator<Y, R, N> {
	next(v: N): { done: true; value: R } | { done: false; value: Y };
}
declare function makeFn<Eff extends Effect<any, any, any>, AEff, Args extends Array<any>>(
	body: (...args: Args) => Generator<Eff, AEff, never>
): (...args: Args) => Effect<AEff, never, never>;

type RpcTag = "a" | "b";
type RpcInput<T extends RpcTag> = T extends "a" ? { x: number } : { y: string };
type RpcSuccess<T extends RpcTag> = T extends "a" ? { okA: true } : { okB: true };

declare function callRpc<T extends RpcTag>(tag: T, input: RpcInput<T>): Effect<RpcSuccess<T>>;

export const requestGuarded = makeFn(function* <TTag extends RpcTag>(
	tag: TTag,
	input: RpcInput<TTag>
): Generator<Effect<RpcSuccess<TTag>>, RpcSuccess<TTag>, never> {
	return (yield (callRpc(tag, input) as any)) as unknown as RpcSuccess<TTag>;
});

export function invoke<T extends RpcTag>(tag: T, input: RpcInput<T>): Effect<any> {
	return requestGuarded(tag, input);
}
'
	mut files := map[string]string{}
	files['effect_fn.ts'] = src
	res_st := w63_check_files(files, .single_threaded, 1)
	res_fast := w63_check_files(files, .fast, 2)
	assert res_st.diagnostics.len == 0
	assert res_fast.diagnostics.len == 0
}

fn test_w63_open_visited_table_spill_and_pool_reuse() {
	src := '
interface ManyProps<T> {
	p01: T; p02: T; p03: T; p04: T; p05: T; p06: T; p07: T; p08: T;
	p09: T; p10: T; p11: T; p12: T; p13: T; p14: T; p15: T; p16: T;
	p17: { inner: T }; p18: { inner2: T };
}
declare function inferMany<T>(v: ManyProps<T>): T;

declare const s1: ManyProps<string>;
declare const s2: ManyProps<number>;
declare const s3: ManyProps<boolean>;
export const r1: string = inferMany(s1);
export const r2: number = inferMany(s2);
export const r3: boolean = inferMany(s3);
export const r4: string = inferMany(s2);
'
	mut files := map[string]string{}
	files['visited_spill.ts'] = src
	res_st := w63_check_files(files, .single_threaded, 1)
	res_fast := w63_check_files(files, .fast, 2)
	assert res_st.diagnostics.len == 1
	assert res_fast.diagnostics.len == 1
	assert res_fast.diagnostics[0].code == 2322
}

fn test_w63_union_fallback_skip_shared_depth_parity() {
	src := '
interface U1 { kind: "k1"; a: string; }
interface U2 { kind: "k2"; b: number; }
interface U3 { kind: "k3"; c: boolean; }
interface U4 { kind: "k4"; d: string; }
interface U5 { kind: "k5"; e: number; }
interface U6 { kind: "k6"; f: boolean; }
type BigUnion = U1 | U2 | U3 | U4 | U5 | U6;

export const okVal: BigUnion = { kind: "k5", e: 123 };
export const badVal: BigUnion = { kind: "k6", f: 123 };
'
	mut files := map[string]string{}
	files['u_a.ts'] = src
	files['u_b.ts'] = src.replace('okVal', 'okVal2').replace('badVal', 'badVal2')
	res_st := w63_check_files(files, .single_threaded, 1)
	res_fast := w63_check_files(files, .fast, 4)
	assert res_st.diagnostics.len == 2
	assert res_fast.diagnostics.len == 2
	for d in res_fast.diagnostics {
		assert d.code == 2322
	}
}
