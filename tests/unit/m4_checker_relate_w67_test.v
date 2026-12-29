module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w67_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int, strict_null bool) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    if strict_null {
			tsmod.Tristate.ts_true
		} else {
			tsmod.Tristate.ts_false
		}
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut src_files := []&ast.SourceFileData{}
	mut bound_files := []&binder.BoundFile{}
	mut fid := u32(1)
	for path, content in files {
		sk := if path.ends_with('.tsx') {
			ast.ScriptKind.tsx
		} else {
			ast.ScriptKind.ts
		}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: path
			path:      path
		}, content, sk, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid)
		fid++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		src_files << sf_ptr
		bound_files << bf_ptr
	}
	mut env := checker.build_program_env(src_files, bound_files, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bound_files {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in src_files {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w67_inference_scratch_mark_large_unions_intersections_and_many_tparams() {
	mut files := map[string]string{}
	files['large_infer.ts'] = '
		type BigLit = "a1" | "a2" | "a3" | "a4" | "a5" | "a6" | "a7" | "a8" | "a9" | "a10" | "a11" | "a12" | "a13" | "a14" | "a15" | "a16" | "a17" | "a18";
		type SrcUnion = "a1" | "a2" | "x" | "y" | { k: number } | { m: string };
		declare function splitUnion<T>(v: T | BigLit | { k: number }): T;
		declare const srcU: SrcUnion;
		export const inferredUnion = splitUnion(srcU);
		export const okU: "x" | "y" | { m: string } = inferredUnion;
		export const badU: number = inferredUnion;

		declare function manyTP<T0, T1, T2, T3, T4, T5, T6, T7, T8, T9>(
			fnArg: (a0: T0, a1: T1, a2: T2, a3: T3, a4: T4, a5: T5, a6: T6, a7: T7, a8: T8, a9: T9) => T9,
			seed: T0
		): [T0, T1, T8, T9];
		export const manyOut = manyTP((p0: number, p1: string, p2: boolean, p3: bigint, p4: symbol, p5: object, p6: 6, p7: 7, p8: "eight", p9: "nine") => p9, 1);
		export const okMany: [number, string, "eight", "nine"] = manyOut;
		export const badMany: [number, number, "eight", "nine"] = manyOut;

		interface OuterBox<U> {
			apply<T>(cb: (fixed: number, opt: U | undefined, val: T) => boolean, x: T): T;
		}
		declare const ob: OuterBox<string>;
		export const resApply = ob.apply((f, o, v) => f > 0 && v.length > 0, "hello");
		export const badApply: number = resApply;
	'

	res_st := w67_check_files(files, .single_threaded, 1, true)
	res_fast := w67_check_files(files, .fast, 4, true)
	assert res_st.diagnostics.len == 3
	assert res_fast.diagnostics.len == res_st.diagnostics.len
	for d in res_st.diagnostics {
		assert d.code == 2322
	}
}

fn test_w67_relation_fast_intrinsic_shortcircuit_and_symbol_decl_helpers() {
	mut files := map[string]string{}
	files['a.ts'] = '
		export interface EmptyBase<T> { item: T; tag: string }
		export interface EmptyAlias<T> extends EmptyBase<T> {}
		export interface Merged<T> { left: T }
		export interface Merged<T> { right: T }
		export interface Cov<out T> { get: () => T }
	'
	files['b.ts'] = '
		import { EmptyBase, EmptyAlias, Merged, Cov } from "./a";
		declare const ea: EmptyAlias<number>;
		export const okBase: EmptyBase<number> = ea;
		export const badBase: EmptyBase<string> = ea;

		declare const mg: Merged<number>;
		export const badMerged: Merged<string> = mg;

		declare const cov: Cov<"lit">;
		export const okCov: Cov<string> = cov;
		export const badCov: Cov<number> = cov;

		declare const uVal: unknown;
		declare const nVal: never;
		declare const aVal: any;
		export const okAny: string = aVal;
		export const okNever: number = nVal;
		export const badUnk: string = uVal;
		export const badPrim: number = "str";
		export const okUndefPrim: number = undefined;
	'

	// Strict null checks enabled: 6 TS2322 errors (badBase, badMerged, badCov, badUnk, badPrim, okUndefPrim)
	res_strict_st := w67_check_files(files, .single_threaded, 1, true)
	res_strict_fast := w67_check_files(files, .fast, 4, true)
	assert res_strict_st.diagnostics.len == 6
	assert res_strict_fast.diagnostics.len == 6

	// Non-strict null checks: okUndefPrim passes -> 5 TS2322 errors
	res_loose_st := w67_check_files(files, .single_threaded, 1, false)
	res_loose_fast := w67_check_files(files, .fast, 4, false)
	assert res_loose_st.diagnostics.len == 5
	assert res_loose_fast.diagnostics.len == 5
}
