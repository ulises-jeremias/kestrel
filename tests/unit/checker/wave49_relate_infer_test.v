module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w49_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_wave49_relation_cache_l1_only_and_shared_isolation() {
	mut rc := checker.new_relation_cache_sized(true, 1024)
	rc.init_l1(64)
	s1 := mem.TypeId(101)
	t1 := mem.TypeId(202)
	rc.set_l1_only(s1, t1, .true_)
	assert rc.get_l1_only(s1, t1) == .true_
	assert rc.get_shared_only(s1, t1) == .unknown
	assert rc.get(s1, t1) == .true_

	s2 := mem.TypeId(103)
	t2 := mem.TypeId(204)
	rc.set(s2, t2, .true_)
	assert rc.get_l1_only(s2, t2) == .true_
	assert rc.get_shared_only(s2, t2) == .true_

	rc.free_l1()
	rc.free()
}

fn test_wave49_large_discriminated_union_and_literal_union_match() {
	src := '
interface V0 { kind: "k0"; a: number; }
interface V1 { kind: "k1"; a: number; }
interface V2 { kind: "k2"; a: number; }
interface V3 { kind: "k3"; a: number; }
interface V4 { kind: "k4"; a: number; }
interface V5 { kind: "k5"; a: number; }
interface V6 { kind: "k6"; a: number; }
interface V7 { kind: "k7"; a: number; }
interface V8 { kind: "k8"; a: number; }
interface V9 { kind: "k9"; a: number; }
interface V10 { kind: "k10"; a: number; }
interface V11 { kind: "k11"; payload: string; }
type LargeUnion = V0 | V1 | V2 | V3 | V4 | V5 | V6 | V7 | V8 | V9 | V10 | V11;

declare const ok11: V11;
export const u11: LargeUnion = ok11;
export const uLit: LargeUnion = { kind: "k11", payload: "hi" };
export const uBad: LargeUnion = { kind: "k11", payload: 123 };

type PrimLitUnion = "alpha" | "beta" | "gamma" | "delta" | "epsilon" | number | boolean;
export const pOk: PrimLitUnion = "delta";
export const pNumOk: PrimLitUnion = 42;
export const pBad: PrimLitUnion = "omega";
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w49_check_files({
			'w49_union.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 2
		assert res.diagnostics.any(it.code == 2322)
	}
}

fn test_wave49_generic_infer_pass2_skip_base_types_and_overload_fail() {
	src := '
interface Box<T> { readonly value: T; }
interface BaseEff<A, E> { readonly a: A; readonly e: E; }
interface SubEff<A, E, R> extends BaseEff<A, E> { readonly r: R; }
interface PlainObj<X, Y> { readonly x: X; readonly y: Y; }

function unwrapBox<T>(b: Box<T>): T { return b.value; }
function unwrapBase<A, E>(b: BaseEff<A, E>): [A, E] { return [b.a, b.e]; }
function pairApply<T, U>(items: Box<T>, fn: (x: T) => U): U { return fn(items.value); }
function constrained<T extends { id: number }>(x: T): number { return x.id; }

function ovl(a: string, b: string): string;
function ovl(a: number, b: number): number;
function ovl(a: any, b: any): any { return a; }

declare const bx: Box<string>;
declare const sub: SubEff<number, boolean, string>;
declare const plain: PlainObj<number, boolean>;

export const r1: string = unwrapBox(bx);
export const r2: [number, boolean] = unwrapBase(sub);
export const r3 = unwrapBase(plain);
export const r4: number = pairApply(bx, (s) => s.length);
export const r5: number = constrained({ id: 7 });
export const r6: number = constrained({ name: "no-id" });
export const r7 = ovl(true);
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		workers := if mode == .fast { 4 } else { 1 }
		res := w49_check_files({
			'w49_infer.ts': src
		}, mode, workers)
		assert res.diagnostics.len == 3
		assert res.diagnostics.any(it.code == 2345)
		assert res.diagnostics.any(it.code == 2769)
	}
}

fn test_wave49_property_lookup_and_array_length_and_intersection() {
	src := '
interface Named { readonly name: string; }
interface Aged { readonly age: number; }
export function checkProps(a: Named & Aged, arr: readonly number[]): [string, number, number] {
	return [a.name, a.age, arr.length];
}
'
	res := w49_check_files({
		'w49_props.ts': src
	}, .fast, 2)
	assert res.diagnostics.len == 0
}
