module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_w46_publish_members_and_with_prop_types() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 750_000)

		// 1-prop dedup & fast_members_cache hit/miss
		a0 := atoms.intern('w46_x')
		p0 := st.make_prop(a0, checker.GlobalSymbolId(11), st.string_type, mem.nil_type_id,
			0, mem.FileId(1), mem.NodeId(101))
		t1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm1 := st.publish_single_prop_member(t1, p0)
		rm2 := st.publish_single_prop_member(t2, p0)
		assert rm1.props_len == 1 && rm2.props_len == 1
		assert st.get_members_id(t1) == st.get_members_id(t2)

		// 2..4 props (publish_small_props_member_fresh + _miss)
		mut p3 := []checker.PropertyInfo{cap: 3}
		for i in 0 .. 3 {
			pa := atoms.intern('w46_s_${i}')
			p3 << st.make_prop(pa, checker.GlobalSymbolId(20 + i), st.number_type, mem.nil_type_id,
				0, mem.FileId(1), mem.NodeId(200 + i))
		}
		t3a := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t3b := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm3a := st.publish_members(t3a, p3, []mem.SignatureId{}, []mem.SignatureId{},
			[]checker.IndexInfo{})
		rm3b := st.publish_members(t3b, p3, []mem.SignatureId{}, []mem.SignatureId{},
			[]checker.IndexInfo{})
		assert rm3a.props_len == 3 && rm3b.props_len == 3
		assert st.get_members_id(t3a) == st.get_members_id(t3b)

		// 5+ props (find_or_alloc_members_raw + _miss_slow + alloc_members_raw_unconditional)
		mut p6 := []checker.PropertyInfo{cap: 6}
		for i in 0 .. 6 {
			pa := atoms.intern('w46_b_${i}')
			p6 << st.make_prop(pa, checker.GlobalSymbolId(40 + i), st.boolean_type, mem.nil_type_id,
				0, mem.FileId(1), mem.NodeId(300 + i))
		}
		t6a := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t6b := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm6a := st.publish_members(t6a, p6, []mem.SignatureId{}, []mem.SignatureId{},
			[]checker.IndexInfo{})
		rm6b := st.publish_members(t6b, p6, []mem.SignatureId{}, []mem.SignatureId{},
			[]checker.IndexInfo{})
		assert rm6a.props_len == 6 && rm6b.props_len == 6
		assert st.get_members_id(t6a) == st.get_members_id(t6b)

		// with_prop_types fast path vs write slow path roundtrip
		pw_fast := st.with_prop_types(p0, st.number_type, st.number_type)
		assert !pw_fast.has_write()
		assert pw_fast.prop_type == st.number_type
		assert st.prop_write_type(pw_fast) == st.number_type
		assert st.prop_decl_node(pw_fast) == mem.NodeId(101)

		pw_div := st.with_prop_types(p0, st.string_type, st.number_type)
		assert pw_div.has_write()
		assert pw_div.prop_type == st.string_type
		assert st.prop_write_type(pw_div) == st.number_type
		assert st.prop_decl_node(pw_div) == mem.NodeId(101)

		pw_clear := st.with_prop_types(pw_div, st.boolean_type, st.boolean_type)
		assert !pw_clear.has_write()
		assert pw_clear.prop_type == st.boolean_type
		assert st.prop_decl_node(pw_clear) == mem.NodeId(101)

		unsafe {
			p3.free()
			p6.free()
		}
		st.free()
		atoms.free()
	}
}

fn test_w46_intersections_unions_and_type_refs() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 750_000)

		mut objs := []mem.TypeId{cap: 4}
		for _ in 0 .. 4 {
			objs << st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
		}

		// 2-elem pair cache hit/miss & 3-elem slow path
		assert st.get_intersection_type_raw([]mem.TypeId{}) == st.unknown_type
		assert st.get_intersection_type_raw([objs[0]]) == objs[0]
		i2a := st.get_intersection_type_raw([objs[0], objs[1]])
		i2b := st.get_intersection_type_raw([objs[0], objs[1]])
		assert i2a == i2b
		i3a := st.get_intersection_type_raw([objs[0], objs[1], objs[2]])
		i3b := st.get_intersection_type_raw([objs[0], objs[1], objs[2]])
		assert i3a == i3b

		assert st.get_union_type_raw([]mem.TypeId{}, mem.nil_type_id) == st.never_type
		u2a := st.get_union_type_raw([objs[0], objs[1]], mem.nil_type_id)
		u2b := st.get_union_type_raw([objs[0], objs[1]], mem.nil_type_id)
		assert u2a == u2b
		u3a := st.get_union_type_raw([objs[0], objs[1], objs[2]], mem.nil_type_id)
		u3b := st.get_union_type_raw([objs[0], objs[1], objs[2]], mem.nil_type_id)
		assert u3a == u3b

		// 1-arg, 2-arg, 3-arg create_type_reference
		tr1a := st.create_type_reference(objs[0], [st.string_type])
		tr1b := st.create_type_reference(objs[0], [st.string_type])
		assert tr1a == tr1b
		tr2a := st.create_type_reference(objs[0], [st.string_type, st.number_type])
		tr2b := st.create_type_reference(objs[0], [st.string_type, st.number_type])
		assert tr2a == tr2b
		tr3a := st.create_type_reference(objs[0], [st.string_type, st.number_type, st.boolean_type])
		tr3b := st.create_type_reference(objs[0], [st.string_type, st.number_type, st.boolean_type])
		assert tr3a == tr3b

		unsafe {
			objs.free()
		}
		st.free()
		atoms.free()
	}
}

fn test_w46_parallel_fast_vs_single_threaded_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	atoms := mem.new_atom_table()
	dts := '
export interface Left<T> {
	left: T;
	set value(v: T | number);
	get value(): T;
}
export interface Right<U> {
	right: U;
	meta: { id: string; ok: boolean; count: number; tag: U };
}
export type Combo<T, U> = Left<T> & Right<U>;
export declare function makeCombo<T, U>(l: T, r: U): Combo<T, U>;
'
	mut names := ['w46_defs.d.ts']
	mut srcs := [dts]
	for wi in 0 .. 4 {
		names << 'w46_w${wi}.ts'
		srcs << '
import { makeCombo } from "./w46_defs";
const c${wi} = makeCombo("s${wi}", ${wi});
export const ok_l_${wi}: string = c${wi}.left;
export const ok_r_${wi}: number = c${wi}.right;
export const ok_m_${wi}: number = c${wi}.meta.tag;
export const bad_${wi}: boolean = c${wi}.left;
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
