module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_w42_mapper_sources_mask_and_unified_store_access() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 65536)

		assert st.mapper_sources_mask(checker.nil_mapper_id) == u64(0)
		tp1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tp2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tp3 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		m1 := st.create_simple_type_mapper(tp1, st.string_type)
		assert st.mapper_sources_mask(m1) == (u64(1) << (u32(tp1) & 63))
		m12 := st.create_type_mapper([tp1, tp2], [st.string_type, st.number_type])
		assert st.mapper_sources_mask(m12) == ((u64(1) << (u32(tp1) & 63)) | (u64(1) << (u32(tp2) & 63)))
		m3 := st.create_simple_type_mapper(tp3, st.boolean_type)
		m123 := st.combine_type_mappers(m12, m3)
		expected_123 := (u64(1) << (u32(tp1) & 63)) | (u64(1) << (u32(tp2) & 63)) | (u64(1) << (u32(tp3) & 63))
		assert st.mapper_sources_mask(m123) == expected_123

		// Test slice access across multiple 1024-item slab pages
		mut elems := []mem.TypeId{cap: 1100}
		for _ in 0 .. 1100 {
			elems << st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
		}
		last_id := elems[elems.len - 1]
		assert st.get(last_id).kind == .object
		assert st.type_list_slice(0, 0).len == 0
		assert st.sig_list_slice(0, 0).len == 0

		unsafe {
			elems.free()
		}
		st.free()
		atoms.free()
	}
}

fn test_w42_parallel_member_publish_and_mappers_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	atoms := mem.new_atom_table()
	dts := '
export interface TupleWrap<A, B, C> {
	a: A;
	b: B;
	c: C;
	swap(): TupleWrap<C, B, A>;
}
export declare function wrap3<A, B, C>(a: A, b: B, c: C): TupleWrap<A, B, C>;
'
	mut names := ['w42_defs.d.ts']
	mut srcs := [dts]
	for wi in 0 .. 4 {
		names << 'w42_w${wi}.ts'
		srcs << '
import { wrap3 } from "./w42_defs";
const x${wi} = wrap3("s", ${wi}, true).swap();
export const ok_${wi}: boolean = x${wi}.a;
export const bad_${wi}: number = x${wi}.a;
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
