module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w46_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		kind := if name.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, kind, atoms, unsafe { nil })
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

fn test_w46_ctx_has_tp_and_infer_types_inner_generic_sig_safety() {
	src := '
interface Box<T> { value: T }
type ConcreteNested = Box<Box<{ a: string; b: number | boolean }>>;
function id<T>(x: Box<T>, cb: <V>(v: V) => V): [T, typeof cb] {
	return [x.value, cb];
}
function outer<U>(u: U): Box<U> { return { value: u }; }
const b1: ConcreteNested = { value: { value: { a: "hi", b: true } } };
const [r1, rcb1] = id({ value: 42 }, <V>(v: V) => v);
const okNum: number = r1;
const fnCheck: number = rcb1(7);
const badStr: string = r1;
const badOuter: ConcreteNested = outer("nope");
'
	res_s := w46_check_files({
		'infer_safety.ts': src
	}, .single_threaded, 1)
	res_f := w46_check_files({
		'infer_safety.ts': src
	}, .fast, 2)
	assert res_s.diagnostics.len == 2, 'expected 2 errors, got ${res_s.diagnostics.map(it.message)}'
	assert res_f.diagnostics.len == 2, 'expected 2 errors in fast mode, got ${res_f.diagnostics.map(it.message)}'
}

fn test_w46_lazy_source_prop_and_unbox_sig_large_interface() {
	src := '
interface LargeApi<T> {
	f01: number; f02: string; f03: boolean; f04: number;
	f05: string; f06: boolean; f07: number; f08: string;
	f09: boolean; f10: number; f11: string; f12: boolean;
	f13: number; f14: string; f15: boolean; f16: number;
	f17: string; f18: boolean; f19: number; f20: string;
	f21: boolean; f22: number; f23: string; f24: boolean;
	ping(): number;
	pong(s: string): boolean;
	get(): T;
	set(v: T): void;
	map<U>(fn: (x: T) => U): U;
}
declare const srcOk: LargeApi<number>;
const tgtOk: LargeApi<number> = srcOk;
const tgtBad: LargeApi<string> = srcOk;
'
	res_s := w46_check_files({
		'lazy_large.ts': src
	}, .single_threaded, 1)
	res_f := w46_check_files({
		'lazy_large.ts': src
	}, .fast, 2)
	assert res_s.diagnostics.len == 1, 'expected 1 error, got ${res_s.diagnostics.map(it.message)}'
	assert res_f.diagnostics.len == 1, 'expected 1 error in fast mode, got ${res_f.diagnostics.map(it.message)}'
}

fn test_w46_identifier_resolve_miss_scopes_and_modules() {
	a_ts := '
export const sharedVal = 123;
export type OnlyType = { x: number };
'
	b_ts := '
import { sharedVal, OnlyType } from "./a";
namespace Outer {
	export const inner = "ok";
}
function run(param: number) {
	const local = param + sharedVal;
	const n = Outer.inner;
	const bad = OnlyType;
	const missing = unknownIdent999;
	return [local, n, bad, missing];
}
'
	res_s := w46_check_files({
		'a.ts': a_ts
		'b.ts': b_ts
	}, .single_threaded, 1)
	res_f := w46_check_files({
		'a.ts': a_ts
		'b.ts': b_ts
	}, .fast, 2)
	assert res_s.diagnostics.len == 2, 'expected 2 errors, got ${res_s.diagnostics.map(it.message)}'
	assert res_f.diagnostics.len == 2, 'expected 2 errors in fast mode, got ${res_f.diagnostics.map(it.message)}'
}
