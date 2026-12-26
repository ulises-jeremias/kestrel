module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_w45_flat_slab_init_and_zeroed_alloc() {
	for is_shared in [false, true] {
		mut s := checker.new_flat_slab_init[u64](is_shared, 16 * 1024 * 1024, 65536,
			262144)
		assert s.committed_bytes == 65536
		assert s.step_bytes == 262144
		idx := s.alloc_zeroed(16)
		assert idx == 1
		for k in 0 .. u32(16) {
			assert *s.get(idx + k) == 0
		}
		// Force ensure_committed_sync past initial 64 KiB (8192 u64s)
		s.ensure_committed_sync(9000)
		assert s.committed_bytes >= 262144
		assert s.committed_items >= 9000
		unsafe {
			mut p := &u64(s.get(8999))
			*p = 0xdead_beef
		}
		assert *s.get(8999) == 0xdead_beef
		s.free()
	}
}

fn test_w45_side_tables_and_mappers_noinline() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 750_000)
		if is_shared {
			assert st.types.committed_bytes >= 65536
			assert st.types.step_bytes == 262144
		} else {
			assert st.types.committed_bytes >= 4096
			assert st.types.step_bytes == 65536
		}

		// Test side-table writers across small and far IDs (exercising ensure_committed_sync)
		t_near := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t_far := mem.TypeId(150_000)
		assert st.set_rm_plain_layout_if_empty(10, 0x1234) == 0x1234
		assert st.set_rm_plain_layout_if_empty(10, 0x5678) == 0x1234
		assert st.get_rm_plain_layout(10) == 0x1234

		assert st.set_lazy_members_id_if_empty(t_near, 42) == 42
		assert st.set_lazy_members_id_if_empty(t_near, 99) == 42
		assert st.get_lazy_members_id(t_near) == 42
		assert st.set_lazy_members_id_if_empty(t_far, 77) == 77
		assert st.get_lazy_members_id(t_far) == 77

		slot := st.lazy_prop_types.alloc_zeroed(2)
		res1 := st.cas_lazy_prop_slot(slot, st.string_type, st.number_type)
		res2 := st.cas_lazy_prop_slot(slot, st.boolean_type, st.void_type)
		assert res1 == res2
		assert st.get_lazy_prop_slot(slot) == res1

		st.set_tp_var_bits(t_near, 0x5)
		st.set_tp_var_bits(t_near, 0x2)
		assert st.get_tp_var_bits(t_near) == 0x7
		st.set_tp_var_bits(t_far, 0x3)
		assert st.get_tp_var_bits(t_far) == 0x3

		sig := st.alloc_signature(checker.SignatureData{})
		st.set_sig_tp_var_bits(sig, 0x2)
		assert st.get_sig_tp_var_bits(sig) == 0x2

		assert !st.has_this_type(t_near)
		st.set_has_this_type(t_near)
		st.set_has_this_type(t_far)
		assert st.has_this_type(t_near)
		assert st.has_this_type(t_far)

		// Exercise create_type_mapper 1, 2, 3, and 4+ (create_type_mapper_many)
		mut tps := []mem.TypeId{cap: 6}
		for _ in 0 .. 6 {
			tps << st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_type_parameter
				kind:  .type_parameter
			})
		}
		m1 := st.create_type_mapper([tps[0]], [st.string_type])
		assert st.map_type_param(m1, tps[0]) == st.string_type

		m2a := st.create_type_mapper([tps[0], tps[1]], [st.string_type, st.number_type])
		m2b := st.create_type_mapper([tps[0], tps[1]], [st.string_type, st.number_type])
		assert m2a == m2b
		assert st.map_type_param(m2a, tps[1]) == st.number_type

		m3a := st.create_type_mapper([tps[0], tps[1], tps[2]], [
			st.string_type,
			st.number_type,
			st.boolean_type,
		])
		m3b := st.create_type_mapper([tps[0], tps[1], tps[2]], [
			st.string_type,
			st.number_type,
			st.boolean_type,
		])
		assert m3a == m3b
		assert st.map_type_param(m3a, tps[2]) == st.boolean_type

		m4a := st.create_type_mapper([tps[0], tps[1], tps[2], tps[3]], [
			st.string_type,
			st.number_type,
			st.boolean_type,
			st.void_type,
		])
		m4b := st.create_type_mapper([tps[0], tps[1], tps[2], tps[3]], [
			st.string_type,
			st.number_type,
			st.boolean_type,
			st.void_type,
		])
		assert m4a == m4b
		assert st.map_type_param(m4a, tps[3]) == st.void_type

		mc := st.combine_type_mappers(m3a, st.create_type_mapper([tps[4]], [st.any_type]))
		assert st.map_type_param(mc, tps[0]) == st.string_type
		assert st.map_type_param(mc, tps[4]) == st.any_type

		unsafe {
			tps.free()
		}
		st.free()
		atoms.free()
	}
}

fn test_w45_parallel_fast_vs_single_threaded_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	atoms := mem.new_atom_table()
	dts := '
export type RecordPair<K extends string, V, T, U> = {
	[P in K]: V;
} & { tag: T; extra: U };
export interface Repo<A, B, C, D> {
	get(id: A): RecordPair<"val", B, C, D>;
	map<X>(fn: (v: B) => X): Repo<A, X, C, D>;
}
export declare function makeRepo<A, B, C, D>(a: A, b: B, c: C, d: D): Repo<A, B, C, D>;
'
	mut names := ['w45_defs.d.ts']
	mut srcs := [dts]
	for wi in 0 .. 4 {
		names << 'w45_w${wi}.ts'
		srcs << '
import { makeRepo } from "./w45_defs";
const r${wi} = makeRepo("id", ${wi}, true, "extra").map((n) => n.toFixed());
const item${wi} = r${wi}.get("k");
export const ok_${wi}: string = item${wi}.val;
export const tag_${wi}: boolean = item${wi}.tag;
export const bad_${wi}: number = item${wi}.val;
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
	r_fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert r_1t.diagnostics.len == 4
	assert r_fast.diagnostics.len == 4
	for i in 0 .. 4 {
		assert r_1t.diagnostics[i].code == 2322
		assert r_fast.diagnostics[i].code == 2322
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
