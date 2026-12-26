module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_w44_mapper_intersection_and_members_parity() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 750_000)

		// >64-param array mapper and 2/3-param bitwise match paths
		mut tps := []mem.TypeId{cap: 70}
		mut vals := []mem.TypeId{cap: 70}
		for i in 0 .. 70 {
			tp := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_type_parameter
				kind:  .type_parameter
			})
			tps << tp
			vals << if (i & 1) == 0 { st.string_type } else { st.number_type }
		}
		m_big_a := st.create_type_mapper(tps, vals)
		m_big_b := st.create_type_mapper(tps, vals)
		assert m_big_a == m_big_b
		assert st.mapper_sources_mask(m_big_a) == ~u64(0)
		assert st.map_type_param(m_big_a, tps[0]) == st.string_type
		assert st.map_type_param(m_big_a, tps[69]) == st.number_type

		m2_a := st.create_type_mapper([tps[0], tps[1]], [st.boolean_type, st.void_type])
		m2_b := st.create_type_mapper([tps[0], tps[1]], [st.boolean_type, st.void_type])
		assert m2_a == m2_b
		m3_a := st.create_type_mapper([tps[0], tps[1], tps[2]], [
			st.boolean_type,
			st.void_type,
			st.string_type,
		])
		m3_b := st.create_type_mapper([tps[0], tps[1], tps[2]], [
			st.boolean_type,
			st.void_type,
			st.string_type,
		])
		assert m3_a == m3_b
		assert st.map_type_param(m3_a, tps[2]) == st.string_type

		// Combine mappers
		mc1 := st.combine_type_mappers(m2_a, m3_a)
		mc2 := st.combine_type_mappers(m2_a, m3_a)
		assert mc1 == mc2
		assert st.map_type_param(mc1, tps[0]) == st.boolean_type
		assert st.map_type_param(mc1, tps[2]) == st.string_type

		// Intersections (2, 3, 4 members)
		i2a := st.get_intersection_type_raw([tps[0], tps[1]])
		i2b := st.get_intersection_type_raw([tps[0], tps[1]])
		assert i2a == i2b
		i4a := st.get_intersection_type_raw([tps[0], tps[1], tps[2], tps[3]])
		i4b := st.get_intersection_type_raw([tps[0], tps[1], tps[2], tps[3]])
		assert i4a == i4b
		assert st.type_list_slice(st.get(i4a).scalar0, st.get(i4a).scalar1).len == 4

		// Members (0, 1, 3, 6 props + call sig)
		empty_tid := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm0 := unsafe {
			st.publish_members_raw(empty_tid, nil, 0, nil, 0, nil, 0, nil, 0)
		}
		assert rm0.props_len == 0

		mut props := []checker.PropertyInfo{cap: 6}
		for i in 0 .. 6 {
			pa := atoms.intern('w44_p_${i}')
			props << st.make_prop(pa, checker.GlobalSymbolId(i + 1), st.string_type, mem.nil_type_id,
				0, mem.FileId(1), mem.NodeId(i + 10))
		}
		obj1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		obj2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm1 := st.publish_members(obj1, props, [], [], [])
		rm2 := st.publish_members(obj2, props, [], [], [])
		assert rm1.props_len == 6 && rm2.props_len == 6
		assert st.get_members_id(obj1) == st.get_members_id(obj2)

		unsafe {
			props.free()
			tps.free()
			vals.free()
		}
		st.free()
		atoms.free()
	}
}

fn test_w44_parallel_mappers_and_intersections() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	atoms := mem.new_atom_table()
	dts := '
export interface Box<A, B, C> {
	readonly a: A;
	readonly b: B;
	readonly c: C;
	remap<X, Y>(x: X, y: Y): Box<X, Y, C> & { tag: A };
}
export declare function mkBox<A, B, C>(a: A, b: B, c: C): Box<A, B, C>;
'
	mut names := ['w44_defs.d.ts']
	mut srcs := [dts]
	for wi in 0 .. 4 {
		names << 'w44_w${wi}.ts'
		srcs << '
import { mkBox } from "./w44_defs";
const b${wi} = mkBox("k", ${wi}, true).remap(false, "v");
export const ok_${wi}: boolean = b${wi}.a;
export const tag_${wi}: string = b${wi}.tag;
export const bad_${wi}: number = b${wi}.b;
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
