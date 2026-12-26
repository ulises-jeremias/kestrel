module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W37TestFile {
	name string
	src  string
}

fn w37_check_files(files []W37TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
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
	unsafe {
		bfs.free()
		sfs.free()
	}
	atoms.free()
	return res
}

fn test_w37_mutually_recursive_indexed_conditional_alias_stability() {
	link_dts := '
export interface ParseResult<Req, Opt, Rest> {
  required: Req;
  optional: Opt;
  rest: Rest;
}
export type ParseEscapeStart<T extends string> =
  T extends `\${infer TLeft}[\${infer TRight}`
    ? ParseResult<ParsePath<TLeft>["required"] | ParsePath<TRight>["required"], ParsePath<TLeft>["optional"] | ParsePath<TRight>["optional"], ParsePath<TRight>["rest"]>
    : never;
export type ParseSymbol<T extends string> =
  T extends `\${string}\$\${infer TRight}`
    ? TRight extends `\${infer TParam}/\${infer TRest}`
      ? TParam extends ""
        ? ParseResult<ParsePath<TRest>["required"], "_splat" | ParsePath<TRest>["optional"], ParsePath<TRest>["rest"]>
        : ParseResult<TParam | ParsePath<TRest>["required"], ParsePath<TRest>["optional"], ParsePath<TRest>["rest"]>
      : ParseResult<TRight, never, never>
    : never;
export type ParsePath<T extends string> =
  T extends `\${string}[\${string}`
    ? ParseEscapeStart<T>
    : T extends `\${string}\$\${string}`
      ? ParseSymbol<T>
      : never;
'
	mut files := [
		W37TestFile{
			name: 'link.d.ts'
			src:  link_dts
		},
	]
	for i in 0 .. 12 {
		files << W37TestFile{
			name: 'route_${i}.ts'
			src:  'import { ParsePath } from "./link";
export type R${i} = ParsePath<"/users/\$id/posts">;
export const v${i}: R${i}["required"] = "id";
'
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_st := w37_check_files(files, opts, .single_threaded, 1)
	assert res_st.diagnostics.len == 0
	res_fast := w37_check_files(files, opts, .fast, 4)
	assert res_fast.diagnostics.len == 0
	assert res_fast.stats.types <= res_st.stats.types * 2 + 64
}

fn test_w37_infer_param_and_lazy_multi_prop_inference() {
	src := '
export interface Effect<A, E, R> {
  readonly _A: () => A;
  readonly _E: () => E;
  readonly _R: () => R;
}
export type Success<T> = [T] extends [Effect<infer A, any, any>] ? A : never;
declare const eff: Effect<number, string, boolean>;
export const okNum: Success<typeof eff> = 42;

export interface SixProps<A, B, C, D, E, F> {
  p1: A;
  p2: B;
  p3: C;
  p4: D;
  p5: E;
  p6: F;
  extra: string;
}
export interface SourceBox<X, Y> {
  p1: X;
  p2: Y;
  p3: boolean;
  p4: number;
  p5: string;
  p6: symbol;
  extra: string;
  methodA(v: X): Y;
  methodB(): X;
}
declare function takeSix<A, B, C, D, E, F>(x: SixProps<A, B, C, D, E, F>): [A, B, C, D, E, F];
declare const box: SourceBox<number, string>;
export const tup = takeSix(box);
export const checkA: number = tup[0];
export const checkB: string = tup[1];
export const checkC: boolean = tup[2];
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res := w37_check_files([W37TestFile{
		name: 'infer_lazy.ts'
		src:  src
	}], opts, .fast, 2)
	assert res.diagnostics.len == 0
}

fn test_w37_sig_compose_and_mapped_dedup() {
	src := '
export interface Box<T> {
  map<U>(fn: (value: T, idx: number, a3: string, a4: boolean, a5: number, a6: number, a7: number, a8: number, a9: number, a10: number) => U): Box<U>;
}
declare const b: Box<number>;
export const b2 = b.map((x) => x.toFixed());
export const b3: Box<string> = b2;

export type ReadonlyClone<T> = { readonly [K in keyof T]: T[K] };
export interface Pair { a: number; b: string; }
export const p1: ReadonlyClone<Pair> = { a: 1, b: "ok" };
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	res_st := w37_check_files([W37TestFile{
		name: 'sig_mapped.ts'
		src:  src
	}], opts, .single_threaded, 1)
	assert res_st.diagnostics.len == 0
	res_fast := w37_check_files([W37TestFile{
		name: 'sig_mapped.ts'
		src:  src
	}], opts, .fast, 2)
	assert res_fast.diagnostics.len == 0
}
