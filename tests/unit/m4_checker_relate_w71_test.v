module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w71_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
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

fn test_w71_inference_large_graph_and_object_unit_mismatch() {
	mut props := []string{}
	for i in 0 .. 40 {
		props << 'p${i}: { sub: Box<T, ${i}>; val: T };'
	}
	mut src_props := []string{}
	for i in 0 .. 40 {
		src_props << 'p${i}: { sub: Box<string, ${i}>; val: string };'
	}
	mut files := map[string]string{}
	files['large_inf.ts'] = '
		interface Box<A, K> { readonly a: A; readonly k: K; }
		interface Deep<T> {
			${props.join('\n\t\t\t')}
			(arg: T): void;
		}
		interface TagA { kind: "a"; value: number; (x: number): void; }
		interface TagB { kind: "b"; value: string; (x: string): void; }

		declare function matchDeep<T>(x: Deep<T>): T;
		declare function matchTag<T>(u: TagA | { kind: "c"; payload: T }): T;

		declare const d: { ${src_props.join(' ')} (arg: string): void; };
		declare const tb: TagB;

		export const s: string = matchDeep(d);
		export const bad: number = matchDeep(d);
		export const badTag: string = matchTag(tb);
	'
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.fast] {
		workers := if mode == .fast { 2 } else { 1 }
		res := w71_check_files(files, mode, workers)
		assert res.diagnostics.len == 2
		assert res.diagnostics.any(it.code == 2322)
		assert res.diagnostics.any(it.code == 2345)
	}
}

fn test_w71_plain_lit_union_disjoint_and_structured_fast_exits() {
	mut files := map[string]string{}
	files['lit_struct.ts'] = '
		type SmallStr = "a" | "b" | "c" | "d" | "e" | "f";
		type SmallNum = 1 | 2 | 3 | 4 | 5 | 6;
		type MixedPrim = "x" | "y" | number | boolean;

		export const ok1: SmallStr = "c";
		export const ok2: SmallNum = 4;
		export const ok3: MixedPrim = 99;
		export const bad1: SmallStr = 123 as const;
		export const bad2: SmallNum = "a";
		export const bad3: SmallStr = "z";

		interface CallableObj { a: number; b: number; c: number; d: number; (x: string): number; }
		interface PlainObj { a: number; b: number; c: number; d: number; }
		interface NeedReq { a: number; b: number; c: number; missingReq: string; }

		declare function needCall(cb: CallableObj | PlainObj): number;
		declare function checkReq(v: NeedReq | number): void;

		declare const p: PlainObj;
		export const n: number = needCall(p);
		checkReq({ a: 1, b: 2, c: 3, extra: 4 });
	'
	for mode in [checker.CheckExecutionMode.single_threaded, checker.CheckExecutionMode.fast] {
		workers := if mode == .fast { 2 } else { 1 }
		res := w71_check_files(files, mode, workers)
		assert res.diagnostics.len == 4
	}
}

fn test_w71_shared_variance_publish_under_nested_sigs() {
	mut files := map[string]string{}
	for idx in 0 .. 4 {
		files['mod_${idx}.ts'] = '
			export interface Cov<out T> { get(): T; }
			export interface Pipe<T, R> {
				apply(fn: (v: Cov<T>) => R): Cov<R>;
				nested(fn: (cb: (x: T) => void) => R): R;
			}
			declare const p1: Pipe<string, number>;
			export const p2: Pipe<string | number, number | boolean> = p1;
		'
	}
	res_st := w71_check_files(files, .single_threaded, 1)
	res_fast := w71_check_files(files, .fast, 4)
	assert res_st.diagnostics.len == res_fast.diagnostics.len
}
