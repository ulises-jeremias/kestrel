module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct S2cEnvBundle {
mut:
	atoms &mem.AtomTable      = unsafe { nil }
	sf    &ast.SourceFileData = unsafe { nil }
	bf    &binder.BoundFile   = unsafe { nil }
	env   &checker.ProgramEnv = unsafe { nil }
}

fn new_s2c_env(src string) S2cEnvBundle {
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 's2c.ts'
		path:      's2c.ts'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	sfs := [sf_ptr]
	bfs := [bf_ptr]
	resolved := map[u64]mem.FileId{}
	env := checker.build_program_env(sfs, bfs, opts, resolved)
	return S2cEnvBundle{
		atoms: atoms
		sf:    sf_ptr
		bf:    bf_ptr
		env:   env
	}
}

fn (mut b S2cEnvBundle) free() {
	b.env.free()
	b.bf.free()
	unsafe {
		free(b.bf)
	}
	b.sf.free()
	unsafe {
		free(b.sf)
	}
	b.atoms.free()
}

fn new_s2c_tp(mut st checker.TypeStore, sym_id u32) mem.TypeId {
	return st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_type_parameter
		kind:   .type_parameter
		symbol: checker.GlobalSymbolId(sym_id)
	})
}

fn new_s2c_checker(env &checker.ProgramEnv, st &checker.TypeStore, worker_id int) &checker.Checker {
	return checker.new_checker(env, st, [5]checker.RelationCache{}, unsafe { nil }, .fast,
		true, worker_id, unsafe { nil })
}

fn make_s2c_obj(mut st checker.TypeStore, props []checker.PropertyInfo) mem.TypeId {
	ty, _ := unsafe {
		st.get_or_create_anon_obj_raw(checker.of_anonymous, &checker.PropertyInfo(props.data),
			props.len, nil, 0, nil, 0, nil, 0)
	}
	if st.get_members(ty) == none {
		st.publish_members(ty, props, []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{})
	}
	return ty
}

fn test_p14_s2c_resolve_conditional_members_slow_lazy() {
	mut b := new_s2c_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2c_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	shared_atom := b.atoms.intern('shared')
	only_t_atom := b.atoms.intern('only_t')
	only_f_atom := b.atoms.intern('only_f')

	obj_t := make_s2c_obj(mut st, [
		st.make_prop(shared_atom, checker.nil_global_symbol_id, st.number_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
		st.make_prop(only_t_atom, checker.nil_global_symbol_id, st.string_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
	])
	obj_f := make_s2c_obj(mut st, [
		st.make_prop(shared_atom, checker.nil_global_symbol_id, st.boolean_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
		st.make_prop(only_f_atom, checker.nil_global_symbol_id, st.number_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
	])

	tp_t := new_s2c_tp(mut st, 9801)
	tp_u := new_s2c_tp(mut st, 9802)
	tp_v := new_s2c_tp(mut st, 9803)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_u, tp_v, 0, 0)
	m_objs := st.create_type_mapper([tp_u, tp_v], [obj_t, obj_f])
	lazy_cond := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_objs))

	assert st.cond_branch_raw(st.get(lazy_cond), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_cond), false) == mem.nil_type_id

	rm := c.resolve_structured_type_members(lazy_cond)
	assert st.cond_branch_raw(st.get(lazy_cond), true) == obj_t
	assert st.cond_branch_raw(st.get(lazy_cond), false) == obj_f

	expected_shared := c.get_union_type_2(st.number_type, st.boolean_type)
	shared_prop := st.find_property_in_members(rm, shared_atom) or {
		panic('expected shared property on resolved lazy conditional members')
	}
	assert c.is_type_identical_to(shared_prop.prop_type, expected_shared)
	assert st.find_property_in_members(rm, only_t_atom) == none
	assert st.find_property_in_members(rm, only_f_atom) == none

	// Two-hop lazy conditional chain materializes both hops cleanly.
	m_id := st.create_simple_type_mapper(tp_t, st.number_type)
	hop1 := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id, mem.nil_type_id,
		u32(root), u32(m_objs))
	hop2 := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id, mem.nil_type_id,
		u32(hop1), u32(m_id))
	assert st.cond_branch_raw(st.get(hop1), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(hop2), true) == mem.nil_type_id
	rm2 := c.resolve_structured_type_members(hop2)
	assert st.cond_branch_raw(st.get(hop1), true) == obj_t
	assert st.cond_branch_raw(st.get(hop1), false) == obj_f
	assert st.cond_branch_raw(st.get(hop2), true) == obj_t
	assert st.cond_branch_raw(st.get(hop2), false) == obj_f
	shared_prop2 := st.find_property_in_members(rm2, shared_atom) or {
		panic('expected shared property on two-hop lazy conditional members')
	}
	assert c.is_type_identical_to(shared_prop2.prop_type, expected_shared)

	// Non-rooted conditional with missing true branch short-circuits cleanly to empty members.
	partial_cond := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id, obj_f, 0,
		0)
	rm_partial := c.resolve_structured_type_members(partial_cond)
	assert st.find_property_in_members(rm_partial, shared_atom) == none
}

fn test_p14_s2c_get_property_of_conditional_ex_lazy() {
	mut b := new_s2c_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2c_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	shared_atom := b.atoms.intern('shared')
	only_t_atom := b.atoms.intern('only_t')
	only_f_atom := b.atoms.intern('only_f')

	obj_t := make_s2c_obj(mut st, [
		st.make_prop(shared_atom, checker.nil_global_symbol_id, st.number_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
		st.make_prop(only_t_atom, checker.nil_global_symbol_id, st.string_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
	])
	obj_f := make_s2c_obj(mut st, [
		st.make_prop(shared_atom, checker.nil_global_symbol_id, st.boolean_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
		st.make_prop(only_f_atom, checker.nil_global_symbol_id, st.number_type, mem.nil_type_id,
			0, mem.FileId(1), mem.nil_node_id),
	])

	tp_t := new_s2c_tp(mut st, 9811)
	tp_u := new_s2c_tp(mut st, 9812)
	tp_v := new_s2c_tp(mut st, 9813)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_u, tp_v, 0, 0)
	m_objs := st.create_type_mapper([tp_u, tp_v], [obj_t, obj_f])
	expected_shared := c.get_union_type_2(st.number_type, st.boolean_type)

	// Fresh lazy conditional: get_property_of_type materializes both branches and returns shared prop.
	lazy_prop := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_objs))
	assert st.cond_branch_raw(st.get(lazy_prop), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_prop), false) == mem.nil_type_id
	got_prop := c.get_property_of_type(lazy_prop, shared_atom) or {
		panic('expected shared property via get_property_of_conditional_ex')
	}
	assert c.is_type_identical_to(got_prop.prop_type, expected_shared)
	assert st.cond_branch_raw(st.get(lazy_prop), true) == obj_t
	assert st.cond_branch_raw(st.get(lazy_prop), false) == obj_f

	// Fresh lazy conditional: missing property exercises the cond_true_type/cond_false_type fallback path.
	lazy_miss := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_objs))
	assert st.cond_branch_raw(st.get(lazy_miss), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_miss), false) == mem.nil_type_id
	assert c.get_property_of_type(lazy_miss, only_t_atom) == none
	assert st.cond_branch_raw(st.get(lazy_miss), true) == obj_t
	assert st.cond_branch_raw(st.get(lazy_miss), false) == obj_f

	// Conditional with infer param whose constraint is `any` causes base constraint to be `any`,
	// forcing get_property_of_conditional_ex into its cond_true_type/cond_false_type fallback directly.
	tp_inf := st.alloc_raw_type(checker.TypeData{
		flags:    checker.tf_type_parameter
		kind:     .type_parameter
		symbol:   checker.GlobalSymbolId(9814)
		type0:    st.any_type
		extra_u8: 1 // infer type parameter bit
	})
	inter_t := c.get_intersection_type_2(obj_t, tp_inf)
	root_inf := st.alloc_conditional_type(tp_t, tp_inf, tp_u, tp_v, 0, 0)
	m_inf := st.create_type_mapper([tp_u, tp_v], [inter_t, obj_f])
	lazy_inf := st.alloc_conditional_type(tp_t, tp_inf, mem.nil_type_id, mem.nil_type_id,
		u32(root_inf), u32(m_inf))
	assert st.cond_branch_raw(st.get(lazy_inf), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_inf), false) == mem.nil_type_id
	got_inf := c.get_property_of_type(lazy_inf, shared_atom) or {
		panic('expected shared property via get_property_of_conditional_ex infer fallback')
	}
	assert c.is_type_identical_to(got_inf.prop_type, expected_shared)
	assert st.cond_branch_raw(st.get(lazy_inf), true) == inter_t
	assert st.cond_branch_raw(st.get(lazy_inf), false) == obj_f

	// Non-rooted conditional with missing true branch returns none cleanly.
	partial_cond := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id, obj_f, 0,
		0)
	assert c.get_property_of_type(partial_cond, shared_atom) == none
}

struct S2cRaceWorker {
	env         &checker.ProgramEnv
	st          &checker.TypeStore
	cids        []mem.TypeId
	exp_t       []mem.TypeId
	exp_f       []mem.TypeId
	exp_shared  []mem.TypeId
	shared_atom mem.AtomId
	only_t_atom mem.AtomId
	worker_id   int
}

fn run_s2c_race_worker(w &S2cRaceWorker) {
	mut c := new_s2c_checker(w.env, w.st, w.worker_id)
	defer {
		c.free()
	}
	for i, cid in w.cids {
		if (i + w.worker_id) % 2 == 0 {
			rm := c.resolve_structured_type_members(cid)
			sp := w.st.find_property_in_members(rm, w.shared_atom) or {
				panic('worker ${w.worker_id} missing shared prop in members for idx ${i}')
			}
			assert c.is_type_identical_to(sp.prop_type, w.exp_shared[i])
			assert w.st.find_property_in_members(rm, w.only_t_atom) == none
		} else {
			sp := c.get_property_of_type(cid, w.shared_atom) or {
				panic('worker ${w.worker_id} missing shared prop in get_property_of_type for idx ${i}')
			}
			assert c.is_type_identical_to(sp.prop_type, w.exp_shared[i])
			assert c.get_property_of_type(cid, w.only_t_atom) == none
		}
		assert c.cond_true_type(cid) == w.exp_t[i]
		assert c.cond_false_type(cid) == w.exp_f[i]
		assert w.st.cond_branch_raw(w.st.get(cid), true) == w.exp_t[i]
		assert w.st.cond_branch_raw(w.st.get(cid), false) == w.exp_f[i]
	}
}

fn test_p14_s2c_concurrent_members_and_prop_race() {
	mut b := new_s2c_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(true, b.atoms)
	defer {
		st.free()
		b.free()
	}

	shared_atom := b.atoms.intern('shared')
	only_t_atom := b.atoms.intern('only_t')
	tag_atom := b.atoms.intern('tag')

	tp_t := new_s2c_tp(mut st, 9901)
	tp_u := new_s2c_tp(mut st, 9902)
	tp_v := new_s2c_tp(mut st, 9903)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_u, tp_v, 0, 0)

	cands := [st.number_type, st.boolean_type, st.string_type, st.void_type, st.undefined_type,
		st.null_type, st.unknown_type, st.big_int_type]
	n_conds := 48
	mut cids := []mem.TypeId{cap: n_conds}
	mut exp_t := []mem.TypeId{cap: n_conds}
	mut exp_f := []mem.TypeId{cap: n_conds}
	mut exp_shared := []mem.TypeId{cap: n_conds}

	mut setup_c := new_s2c_checker(b.env, st, 0)
	for i in 0 .. n_conds {
		tt := cands[i % cands.len]
		ft := cands[(i + 3) % cands.len]
		tag_lit := st.get_number_literal_type(f64(i + 1), false)
		obj_t := make_s2c_obj(mut st, [
			st.make_prop(shared_atom, checker.nil_global_symbol_id, tt, mem.nil_type_id, 0,
				mem.FileId(1), mem.nil_node_id),
			st.make_prop(only_t_atom, checker.nil_global_symbol_id, st.string_type,
				mem.nil_type_id, 0, mem.FileId(1), mem.nil_node_id),
			st.make_prop(tag_atom, checker.nil_global_symbol_id, tag_lit, mem.nil_type_id, 0,
				mem.FileId(1), mem.nil_node_id),
		])
		obj_f := make_s2c_obj(mut st, [
			st.make_prop(shared_atom, checker.nil_global_symbol_id, ft, mem.nil_type_id, 0,
				mem.FileId(1), mem.nil_node_id),
			st.make_prop(tag_atom, checker.nil_global_symbol_id, tag_lit, mem.nil_type_id, 0,
				mem.FileId(1), mem.nil_node_id),
		])
		m := st.create_type_mapper([tp_u, tp_v], [obj_t, obj_f])
		cids << st.alloc_conditional_type(tag_lit, st.string_type, mem.nil_type_id,
			mem.nil_type_id, u32(root), u32(m))
		exp_t << obj_t
		exp_f << obj_f
		exp_shared << setup_c.get_union_type_2(tt, ft)
	}
	setup_c.free()

	n_workers := 8
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		w := &S2cRaceWorker{
			env:         b.env
			st:          st
			cids:        cids
			exp_t:       exp_t
			exp_f:       exp_f
			exp_shared:  exp_shared
			shared_atom: shared_atom
			only_t_atom: only_t_atom
			worker_id:   wi
		}
		threads << spawn run_s2c_race_worker(w)
	}
	threads.wait()

	for i, cid in cids {
		assert st.cond_branch_raw(st.get(cid), true) == exp_t[i]
		assert st.cond_branch_raw(st.get(cid), false) == exp_f[i]
	}
}
