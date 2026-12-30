module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W2bFile {
	name string
	src  string
}

fn w2b_check_files(files []W2bFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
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
	atoms.free()
	return res
}

fn w2b_diag_codes(res checker.CheckResult) []int {
	mut codes := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		codes << d.code
	}
	codes.sort()
	return codes
}

fn w2b_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn w2b_check_all_modes(src string, expected_codes []int) {
	opts := w2b_strict_opts()
	for mode in [checker.CheckExecutionMode.single_threaded, .parallel, .fast] {
		workers := if mode == .single_threaded { 1 } else { 4 }
		res := w2b_check_files([
			W2bFile{
				name: '/w2b_case.ts'
				src:  src
			},
		], opts, mode, workers)
		codes := w2b_diag_codes(res)
		assert codes == expected_codes, 'mode=${mode}: got ${codes}, expected ${expected_codes} (diags=${res.diagnostics})'
	}
}

fn test_w2b_non_nullable_conditional_fast_path() {
	src := '
type MyNN<T> = T extends null | undefined ? never : T;
type StripNull<T> = T extends null ? never : T;
type StripUndef<T> = T extends undefined ? never : T;

const ok1: string | number = null as unknown as MyNN<string | number | null | undefined>;
const ok2: void = null as unknown as MyNN<void | null | undefined>;
const ok3: undefined = null as unknown as StripNull<null | undefined>;
const ok4: null = null as unknown as StripUndef<null | undefined>;
const ok5: never = null as unknown as MyNN<null | undefined>;
const ok6: any = null as unknown as MyNN<any>;
const ok7: unknown = null as unknown as MyNN<unknown>;
const ok8: "a" | (string & {}) = null as unknown as MyNN<"a" | (string & {}) | undefined>;
const bad1: null = null as unknown as MyNN<string | null | undefined>;
const bad2: undefined = null as unknown as MyNN<string | null | undefined>;
'
	w2b_check_all_modes(src, [2322, 2322])
}

fn test_w2b_fallback_mapped_fast_path_intersection_and_cond() {
	src := '
type NNInter<T> = T & {};
type NNCond<T> = T extends null | undefined ? never : T;
type FallbackInter<T> = { [P in keyof T]: T[P] | readonly NNInter<T[P]>[] };
type FallbackCond<T> = { [P in keyof T]: T[P] | readonly NNCond<T[P]>[] };
type OnlyNN<T> = { [P in keyof T]: NNCond<T[P]> };

interface CSSLike {
	color?: "red" | "blue" | (string & {}) | undefined;
	width: number | null;
	label: string;
}

const ok1: FallbackInter<CSSLike> = {
	color: ["red", "green"],
	width: [10, 20],
	label: "hi",
};
const ok2: FallbackCond<CSSLike> = {
	color: "blue",
	width: null,
	label: ["a", "b"],
};
const ok3: OnlyNN<CSSLike> = {
	color: "red",
	width: 42,
	label: "x",
};
const bad1a: FallbackInter<CSSLike> = {
	color: [undefined],
	width: 1,
	label: "ok",
};
const bad1b: FallbackInter<CSSLike> = {
	color: "red",
	width: [null],
	label: "ok",
};
const bad2: OnlyNN<CSSLike> = {
	width: null,
	label: "ok",
};
'
	w2b_check_all_modes(src, [2322, 2322, 2322])
}

fn test_w2b_fallback_does_not_fold_user_shadowed_non_nullable() {
	src := '
type NonNullable<T> = string;
type FakeFallback<T> = { [P in keyof T]: T[P] | readonly NonNullable<T[P]>[] };
interface S { a: number | null; }
const ok1: FakeFallback<S> = { a: ["hello"] };
const bad1: FakeFallback<S> = { a: [123] };
'
	w2b_check_all_modes(src, [2322])
}

fn test_w2b_parallel_cond_shadow_and_sig_inst_determinism() {
	mut files := []W2bFile{}
	files << W2bFile{
		name: '/defs.d.ts'
		src:  '
export type DeepCond<T> = T extends { a: infer U }
	? U extends { b: infer V }
		? V extends string ? { tag: V; ok: true } : { tag: number; ok: false }
		: never
	: never;
export declare function wrap<T>(x: T): { val: T; res: DeepCond<T> };
'
	}
	for i in 0 .. 12 {
		files << W2bFile{
			name: '/use_${i}.ts'
			src:  '
import { wrap } from "./defs";
export const v_${i} = wrap({ a: { b: "hello" as const } });
export const ok_${i}: "hello" = v_${i}.res.tag;
export const bad_${i}: number = v_${i}.res.tag;
'
		}
	}
	opts := w2b_strict_opts()
	expected := []int{len: 12, init: 2322}
	for _ in 0 .. 3 {
		res := w2b_check_files(files, opts, .fast, 6)
		codes := w2b_diag_codes(res)
		assert codes == expected, 'got ${codes}, expected ${expected}'
	}
}

fn test_w2b_anon_obj_dedup_preserves_distinct_props_and_optional() {
	src := '
type Box<T> = { value: T; opt?: string };
type A = Box<number>;
type B = Box<number>;
type C = Box<string>;
const ok1: A = { value: 1 };
const ok2: B = ok1;
const ok3: A = { value: 2, opt: "x" };
const bad1: C = ok1;
const bad2: A = { value: "oops" };
'
	w2b_check_all_modes(src, [2322, 2322])
}
