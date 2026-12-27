module m4_checker_acceptance_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w60_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_w60_relation_errors_and_deep_nested_recursion() {
	src := '
interface Box<T> {
	readonly value: T;
	readonly next?: Box<Box<T>>;
}

interface Payload {
	readonly a: number;
	readonly b: string;
}

export function testRelErrors(bNum: Box<number>, bStr: Box<string>) {
	const okBox: Box<number | string> = bNum;
	const badBox: Box<number> = bStr;
	const missingProp: Payload = { a: 1 };
	const excessProp: Payload = { a: 1, b: "ok", extra: true };
	const nestedOk: Box<Box<Box<number>>> = { value: { value: bNum } };
	const nestedBad: Box<Box<Box<number>>> = { value: { value: bStr } };
	void [okBox, badBox, missingProp, excessProp, nestedOk, nestedBad];
}
'
	r_st := w60_check_files({
		'w60_rel.ts': src
	}, .single_threaded, 1)
	assert r_st.diagnostics.len == 4, 'expected 4 errors in singleThreaded, got ${r_st.diagnostics.len}: ${r_st.diagnostics}'
	r_fast := w60_check_files({
		'w60_rel.ts': src
	}, .fast, 4)
	assert r_fast.diagnostics.len == 4, 'expected 4 errors in fast mode, got ${r_fast.diagnostics.len}: ${r_fast.diagnostics}'
}

fn test_w60_visited_spill_mapped_and_base_inference() {
	src := '
type MyRecord<K extends keyof any, T> = { [P in K]: T };
interface BaseA<X> {
	readonly x: X;
}
interface SubB<X, Y> extends BaseA<X> {
	readonly y: Y;
}
interface DeepObj<A, B, C, D> {
	readonly f1: A;
	readonly f2: B;
	readonly f3: C;
	readonly f4: D;
	readonly f5: { readonly k1: A; readonly k2: B };
	readonly f6: { readonly k3: C; readonly k4: D };
	readonly f7: [A, B, C, D];
}

declare function inferFromBase<X>(v: BaseA<X>): X;
declare function inferMany<A, B, C, D>(d: DeepObj<A, B, C, D>): [A, B, C, D];
declare function inferRecord<K extends string, V>(r: MyRecord<K, V>): [K, V];
declare function inferMappedWrap<K extends string, V>(
	r: { [P in K]: { readonly tag: P; readonly val: V } }
): [K, V];
declare function retCtxDefault<T, U = T[]>(x: T): { readonly item: T; readonly list: U };

export function testInferencePaths(
	sub: SubB<number, string>,
	deep: DeepObj<number, string, boolean, bigint>,
	rec: { readonly foo: number; readonly bar: number }
) {
	const bx: number = inferFromBase(sub);
	const badBx: string = inferFromBase(sub);
	const tup: [number, string, boolean, bigint] = inferMany(deep);
	const [rk, rv] = inferRecord(rec);
	const checkRk: "foo" | "bar" = rk;
	const checkRv: number = rv;
	const mw = inferMappedWrap({
		alpha: { tag: "alpha" as const, val: 10 },
		beta: { tag: "beta" as const, val: 20 },
	});
	const checkMwK: "alpha" | "beta" = mw[0];
	const checkMwV: number = mw[1];
	const rc: { readonly item: string; readonly list: string[] } = retCtxDefault("hi");
	const badRc: { readonly item: number; readonly list: string[] } = retCtxDefault("hi");
	void [bx, badBx, tup, checkRk, checkRv, checkMwK, checkMwV, rc, badRc];
}
'
	r_st := w60_check_files({
		'w60_inf.ts': src
	}, .single_threaded, 1)
	assert r_st.diagnostics.len == 2, 'expected 2 errors (badBx, badRc), got ${r_st.diagnostics.len}: ${r_st.diagnostics}'
	r_fast := w60_check_files({
		'w60_inf.ts': src
	}, .fast, 4)
	assert r_fast.diagnostics.len == 2, 'expected 2 errors in fast mode, got ${r_fast.diagnostics.len}: ${r_fast.diagnostics}'
}

fn test_w60_shared_l1_4way_multi_worker_relations() {
	src_types := '
export interface ItemA { readonly id: number; readonly label: string; }
export interface ItemB { readonly id: number; readonly label: string; readonly flag: boolean; }
export interface Boxed<T> { readonly get: () => T; readonly tag: string; }
'
	src_w1 := '
import { ItemA, ItemB, Boxed } from "./types";
export function use1(b: ItemB, boxB: Boxed<ItemB>) {
	const a: ItemA = b;
	const boxA: Boxed<ItemA> = boxB;
	const bad: Boxed<ItemB> = ({ get: () => ({ id: 1, label: "x" }), tag: "t" });
	void [a, boxA, bad];
}
'
	src_w2 := '
import { ItemA, ItemB, Boxed } from "./types";
export function use2(b: ItemB, boxB: Boxed<ItemB>) {
	const a: ItemA = b;
	const boxA: Boxed<ItemA> = boxB;
	const bad: Boxed<ItemB> = ({ get: () => ({ id: 1, label: "x" }), tag: "t" });
	void [a, boxA, bad];
}
'
	r := w60_check_files({
		'types.ts': src_types
		'w1.ts':    src_w1
		'w2.ts':    src_w2
	}, .fast, 4)
	assert r.diagnostics.len == 4, 'expected 4 errors across workers, got ${r.diagnostics.len}: ${r.diagnostics}'
}
