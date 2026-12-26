module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_w48_indexed_access_flags_isolation() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 128_916)

		obj := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		idx := st.string_type

		// Reverse order: expression-position inserted BEFORE type-position (acc_none)
		ia_expr := st.get_indexed_access_type_raw(obj, idx, checker.acc_expression_position)
		ia_none := st.get_indexed_access_type_raw(obj, idx, checker.acc_none)
		ia_write := st.get_indexed_access_type_raw(obj, idx, checker.acc_writing)
		ia_both := st.get_indexed_access_type_raw(obj, idx, checker.acc_expression_position | checker.acc_include_undefined)

		assert ia_expr != ia_none
		assert ia_expr != ia_write
		assert ia_none != ia_write
		assert ia_both != ia_expr && ia_both != ia_none

		assert st.get(ia_expr).scalar0 == u32(checker.acc_expression_position)
		assert st.get(ia_none).scalar0 == u32(checker.acc_none)
		assert st.get(ia_write).scalar0 == u32(checker.acc_writing)
		assert st.get(ia_both).scalar0 == u32(checker.acc_expression_position | checker.acc_include_undefined)

		// Re-lookup must return the exact same canonical ID for each flag
		assert st.get_indexed_access_type_raw(obj, idx, checker.acc_none) == ia_none
		assert st.get_indexed_access_type_raw(obj, idx, checker.acc_expression_position) == ia_expr
		assert st.get_indexed_access_type_raw(obj, idx, checker.acc_writing) == ia_write
		assert st.get_indexed_access_type_raw(obj, idx, checker.acc_expression_position | checker.acc_include_undefined) == ia_both

		st.free()
		atoms.free()
	}
}

fn indexed_access_race_worker(mut st checker.TypeStore, obj mem.TypeId, idx mem.TypeId) (mem.TypeId, mem.TypeId) {
	mut a0 := mem.nil_type_id
	mut a1 := mem.nil_type_id
	for _ in 0 .. 200 {
		t1 := st.get_indexed_access_type_raw(obj, idx, checker.acc_expression_position)
		t0 := st.get_indexed_access_type_raw(obj, idx, checker.acc_none)
		assert t0 != t1
		assert st.get(t0).scalar0 == u32(checker.acc_none)
		assert st.get(t1).scalar0 == u32(checker.acc_expression_position)
		a0 = t0
		a1 = t1
	}
	return a0, a1
}

fn test_w48_indexed_access_concurrent_no_poison() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 128_916)
	obj := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	idx := st.string_type

	mut ths := []thread (mem.TypeId, mem.TypeId){cap: 8}
	for _ in 0 .. 8 {
		ths << spawn indexed_access_race_worker(mut st, obj, idx)
	}
	f0_a, f0_b := ths[0].wait()
	for ti in 1 .. 8 {
		g_a, g_b := ths[ti].wait()
		assert g_a == f0_a
		assert g_b == f0_b
	}
	st.free()
	atoms.free()
}

fn test_w48_nounchecked_indexed_access_parallel_parity() {
	opts := tsmod.CompilerOptions{
		strict:                      .ts_true
		strict_null_checks:          .ts_true
		no_unchecked_indexed_access: .ts_true
	}
	atoms := mem.new_atom_table()
	dts := '
export type MyRecord<K extends string, T> = { [P in K]: T };
export type MyReadonly<T> = { readonly [P in keyof T]: T[P] };
export interface Dict<T> { [key: string]: T; }
export declare function useDict<K extends string>(d: MyReadonly<MyRecord<K, string>>, k: K): string;
'
	mut names := ['w48_defs.d.ts']
	mut srcs := [dts]
	for wi in 0 .. 8 {
		names << 'w48_w${wi}.ts'
		srcs << '
import { MyReadonly, MyRecord, Dict, useDict } from "./w48_defs";
export function probeExpr${wi}<K extends string>(obj: MyRecord<K, string>, k: K): string | undefined {
	return obj[k];
}
export function probeType${wi}<K extends string>(obj: MyReadonly<MyRecord<K, string>>, k: K): string {
	return useDict(obj, k);
}
export const dictOk${wi}: MyReadonly<MyRecord<string, string>> = { hello: "world" };
export const dictIdx${wi} = (d: Dict<number>, k: string): number | undefined => d[k];
'
	}
	mut sfs := []&ast.SourceFileData{cap: names.len}
	mut bfs := []&binder.BoundFile{cap: names.len}
	for i, name in names {
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, srcs[i], .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	r_1t := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	assert r_1t.diagnostics.len == 0
	for _ in 0 .. 5 {
		r_fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .fast
			checker_count:         8
			has_explicit_checkers: true
		})
		assert r_fast.diagnostics.len == 0
	}
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
		unsafe {
			free(bfs[i])
			free(sfs[i])
		}
	}
	atoms.free()
}
