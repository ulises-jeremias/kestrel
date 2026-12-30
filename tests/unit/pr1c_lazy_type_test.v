module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct Pr1cFile {
	name string
	src  string
}

fn pr1c_check_files(files []Pr1cFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn pr1c_diag_codes(res checker.CheckResult) []int {
	mut codes := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		codes << d.code
	}
	codes.sort()
	return codes
}

fn pr1c_default_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn test_pr1c_cond_shadow_alias_sym_isolation() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 1000)
	args := [st.string_type, st.number_type]
	root_ty := mem.TypeId(42)
	h := u64(0xdeadbeef_12345678)
	sym_a := checker.GlobalSymbolId(11)
	sym_b := checker.GlobalSymbolId(22)

	id_a := st.store_cond_shadow(h, root_ty, sym_a, 0, &args[0], 2, st.string_type, 25)
	assert id_a != 0
	assert st.lookup_cond_shadow(h, root_ty, sym_a, 0, &args[0], 2) == id_a
	assert st.lookup_cond_shadow(h, root_ty, sym_b, 0, &args[0], 2) == 0

	id_b := st.store_cond_shadow(h, root_ty, sym_b, 0, &args[0], 2, st.number_type, 25)
	assert id_b != 0
	assert id_b != id_a
	assert st.lookup_cond_shadow(h, root_ty, sym_a, 0, &args[0], 2) == id_a
	assert st.lookup_cond_shadow(h, root_ty, sym_b, 0, &args[0], 2) == id_b
	assert st.get_cond_shadow(id_a).result == st.string_type
	assert st.get_cond_shadow(id_b).result == st.number_type

	st.free()
	atoms.free()
}

fn test_pr1c_union_prop_store_hashed_parity() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	name := atoms.intern('kind')
	u1 := mem.TypeId(101)
	u2 := mem.TypeId(102)
	p1 := checker.PropertyInfo{
		name_atom: name
		prop_type: st.string_type
	}
	p2 := checker.PropertyInfo{
		name_atom: name
		prop_type: st.number_type
	}

	r1 := st.set_union_property_cached(u1, name, false, p1)
	assert r1.prop_type == st.string_type
	r1_dup := st.set_union_property_cached(u1, name, false, p2)
	assert r1_dup.prop_type == st.string_type
	g1 := st.get_union_property_cached(u1, name, false) or { panic('missing u1 prop') }
	assert g1.prop_type == st.string_type

	r2 := st.set_union_property_cached(u2, name, false, p2)
	assert r2.prop_type == st.number_type
	g2 := st.get_union_property_cached(u2, name, false) or { panic('missing u2 prop') }
	assert g2.prop_type == st.number_type

	st.free()
	atoms.free()
}

fn test_pr1c_lazy_cond_mapper_chained_parity() {
	src := '
export {};
type Step1<A, B, C> = A extends string
	? (B extends number ? (C extends boolean ? [A, B, C] : "c_fail") : "b_fail")
	: "a_fail";
type PartiallyBound<B, C> = Step1<B extends 1 ? "one" : number, B, C>;
type FinalGood = PartiallyBound<1, true>;
type FinalBadB = PartiallyBound<2, true>;
type FinalBadC = PartiallyBound<1, false>;

const ok1: FinalGood = ["one", 1, true];
const ok2: FinalBadB = "a_fail";
const ok3: FinalBadC = "c_fail";
const err1: FinalGood = "c_fail";
const err2: FinalBadB = "b_fail";
const err3: FinalBadC = ["one", 1, false];
'
	mut files := []Pr1cFile{}
	for i in 0 .. 4 {
		files << Pr1cFile{
			name: '/pr1c_lazy_${i}.ts'
			src:  src
		}
	}
	res_st := pr1c_check_files(files, pr1c_default_opts(), .single_threaded, 1)
	res_fast := pr1c_check_files(files, pr1c_default_opts(), .fast, 4)
	assert pr1c_diag_codes(res_st) == pr1c_diag_codes(res_fast)
	assert pr1c_diag_codes(res_st) == [2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322,
		2322, 2322]
}

fn test_pr1c_deep_dts_budget_and_concrete_alias_parity() {
	dts_src := '
export interface DeepNode<T> {
	v: T;
	n1?: { a: { b: { c: { d: { e: { f: { g: { h: { i: { j: { k: { l: { m: { n: { o: { p: { q: { r: { s: T } } } } } } } } } } } } } } } } } } };
}
export type WrapReadonly<T> = { readonly [K in keyof T]: T[K] };
export type ConcreteBox = WrapReadonly<{ x: number; y: string }>;
export type PickDeep<T> = T extends DeepNode<infer U> ? U : never;
export declare function makeDeep<T>(v: T): DeepNode<T>;
'
	use_src := '
import type { ConcreteBox, PickDeep } from "./deep";
import { makeDeep } from "./deep";
const d = makeDeep(42);
const okVal: PickDeep<typeof d> = 99;
const badVal: PickDeep<typeof d> = "nope";
const okBox: ConcreteBox = { x: 1, y: "hi" };
const badBox: ConcreteBox = { x: "bad", y: "hi" };
'
	mut files := [Pr1cFile{
		name: '/deep.d.ts'
		src:  dts_src
	}]
	for i in 0 .. 4 {
		files << Pr1cFile{
			name: '/use_deep_${i}.ts'
			src:  use_src
		}
	}
	res_st := pr1c_check_files(files, pr1c_default_opts(), .single_threaded, 1)
	res_fast := pr1c_check_files(files, pr1c_default_opts(), .fast, 4)
	assert pr1c_diag_codes(res_st) == pr1c_diag_codes(res_fast)
	assert pr1c_diag_codes(res_st) == [2322, 2322, 2322, 2322, 2322, 2322, 2322, 2322]
}

fn test_pr1c_long_compares_large_union_tuple_parity() {
	// Construct a >70-element tuple inside normalized unions so union_cmp_struct_top exceeds 64 steps.
	mut tup_a := '['
	mut tup_b := '['
	for i in 0 .. 72 {
		if i > 0 {
			tup_a += ', '
			tup_b += ', '
		}
		tup_a += if i == 70 { 'string' } else { 'number' }
		tup_b += if i == 70 { 'boolean' } else { 'number' }
	}
	tup_a += ']'
	tup_b += ']'
	src := '
export {};
type TupA = ${tup_a};
type TupB = ${tup_b};
type BigU1 = TupA | TupB | { tag: "a"; payload: TupA } | { tag: "b"; payload: TupB };
type BigU2 = TupB | { tag: "b"; payload: TupB } | TupA | { tag: "a"; payload: TupA };
declare let u1: BigU1;
declare let u2: BigU2;
const checkSame1: BigU2 = u1;
const checkSame2: BigU1 = u2;
const badAssign: BigU1 = { tag: "c" };
'
	mut files := []Pr1cFile{}
	for i in 0 .. 4 {
		files << Pr1cFile{
			name: '/long_u_${i}.ts'
			src:  src
		}
	}
	res_st := pr1c_check_files(files, pr1c_default_opts(), .single_threaded, 1)
	res_fast := pr1c_check_files(files, pr1c_default_opts(), .fast, 4)
	assert pr1c_diag_codes(res_st) == pr1c_diag_codes(res_fast)
	assert pr1c_diag_codes(res_st) == [2322, 2322, 2322, 2322]
}
