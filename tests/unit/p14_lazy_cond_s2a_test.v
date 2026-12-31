module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct S2aEnvBundle {
mut:
	atoms &mem.AtomTable     = unsafe { nil }
	sf    &ast.SourceFileData = unsafe { nil }
	bf    &binder.BoundFile   = unsafe { nil }
	env   &checker.ProgramEnv = unsafe { nil }
}

fn new_s2a_env() S2aEnvBundle {
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 's2a.ts'
		path:      's2a.ts'
	}, 'export const __s2a_ok = 1;\n', .ts, atoms, unsafe { nil })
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
	return S2aEnvBundle{
		atoms: atoms
		sf:    sf_ptr
		bf:    bf_ptr
		env:   env
	}
}

fn (mut b S2aEnvBundle) free() {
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

fn new_s2a_tp(mut st checker.TypeStore, sym_id u32) mem.TypeId {
	return st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_type_parameter
		kind:   .type_parameter
		symbol: checker.GlobalSymbolId(sym_id)
	})
}

fn new_s2a_checker(env &checker.ProgramEnv, st &checker.TypeStore, worker_id int) &checker.Checker {
	return checker.new_checker(env, st, [5]checker.RelationCache{}, unsafe { nil }, .fast,
		true, worker_id, unsafe { nil })
}

fn test_p14_s2a_cond_branch_lazy_and_guards() {
	mut b := new_s2a_env()
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2a_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	tp_t := new_s2a_tp(mut st, 9001)
	tp_u := new_s2a_tp(mut st, 9002)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_t, tp_u, 0, 0)
	m1 := st.create_type_mapper([tp_t, tp_u], [st.number_type, st.boolean_type])
	lazy := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m1))
	assert st.cond_branch_raw(st.get(lazy), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy), false) == mem.nil_type_id

	// suppress_errors computes the branch without CAS-publishing it.
	c.suppress_errors = true
	assert c.cond_true_type(lazy) == st.number_type
	assert st.cond_branch_raw(st.get(lazy), true) == mem.nil_type_id
	assert c.cond_false_type(lazy) == st.boolean_type
	assert st.cond_branch_raw(st.get(lazy), false) == mem.nil_type_id
	c.suppress_errors = false

	// Materialize true branch only; false branch stays lazy.
	assert c.cond_true_type(lazy) == st.number_type
	assert st.cond_branch_raw(st.get(lazy), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy), false) == mem.nil_type_id
	assert c.cond_true_type(lazy) == st.number_type

	// Now materialize false branch; both stay idempotent.
	assert c.cond_false_type(lazy) == st.boolean_type
	assert st.cond_branch_raw(st.get(lazy), false) == st.boolean_type
	assert c.cond_false_type(lazy) == st.boolean_type

	// Multi-hop lazy chain: lazy2 -> lazy1 -> root.
	tp_v := new_s2a_tp(mut st, 9003)
	m_hop1 := st.create_type_mapper([tp_t, tp_u], [tp_v, st.void_type])
	lazy1 := st.alloc_conditional_type(tp_v, st.string_type, mem.nil_type_id, mem.nil_type_id,
		u32(root), u32(m_hop1))
	m_hop2 := st.create_simple_type_mapper(tp_v, st.null_type)
	lazy2 := st.alloc_conditional_type(st.null_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(lazy1), u32(m_hop2))
	assert c.cond_true_type(lazy2) == st.null_type
	assert c.cond_false_type(lazy2) == st.void_type
	assert st.cond_branch_raw(st.get(lazy1), true) == tp_v
	assert st.cond_branch_raw(st.get(lazy1), false) == st.void_type
	assert st.cond_branch_raw(st.get(lazy2), true) == st.null_type
	assert st.cond_branch_raw(st.get(lazy2), false) == st.void_type

	// Self-loop, missing root, missing mapper, and non-cond root safely return nil_type_id.
	self_cond := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, 0, u32(m1))
	unsafe {
		mut sd := &checker.TypeData(st.get(self_cond))
		sd.scalar0 = u32(self_cond)
	}
	assert c.cond_true_type(self_cond) == mem.nil_type_id
	assert c.cond_false_type(self_cond) == mem.nil_type_id

	no_root := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, 0, u32(m1))
	assert c.cond_true_type(no_root) == mem.nil_type_id

	no_map := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), 0)
	assert c.cond_true_type(no_map) == mem.nil_type_id

	bad_root := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, u32(st.string_type), u32(m1))
	assert c.cond_true_type(bad_root) == mem.nil_type_id

	// type_to_string forces both branches via write_type_to_builder.
	lazy_fmt := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m1))
	assert st.cond_branch_raw(st.get(lazy_fmt), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_fmt), false) == mem.nil_type_id
	formatted := c.type_to_string(lazy_fmt)
	assert formatted == 'number extends string ? number : boolean'
	assert st.cond_branch_raw(st.get(lazy_fmt), true) == st.number_type
	assert st.cond_branch_raw(st.get(lazy_fmt), false) == st.boolean_type
}

fn test_p14_s2a_pure_predicates_distributive_and_union_cmp() {
	mut b := new_s2a_env()
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2a_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	tp_t := new_s2a_tp(mut st, 9101)
	tp_u := new_s2a_tp(mut st, 9102)
	tp_v := new_s2a_tp(mut st, 9103)
	tp_w := new_s2a_tp(mut st, 9104)

	// Pure read-only predicates during unrelated instantiate_type / get_conditional_type
	// must NOT force lazy branches from 0.
	root_pure := st.alloc_conditional_type(tp_t, st.string_type, tp_u, tp_v, 0, 0)
	m_pure := st.create_type_mapper([tp_u, tp_v], [st.number_type, st.boolean_type])
	lazy_pure := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_pure), u32(m_pure))
	m_unrelated := st.create_simple_type_mapper(tp_w, st.null_type)
	_ = c.instantiate_type(c.get_union_type_2(lazy_pure, st.void_type), m_unrelated)
	_ = c.get_conditional_type(lazy_pure, st.empty_object_type, st.string_type, st.never_type)
	assert st.cond_branch_raw(st.get(lazy_pure), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_pure), false) == mem.nil_type_id

	// Distributive union instantiation on lazy conditional with disjoint mapper targets
	// computes exact union WITHOUT forcing intermediate branches (test both shadow-enabled
	// and disable_cond_shadow=true so instantiate_conditional_distributive_union itself runs).
	u_sn := c.get_union_type_2(st.string_type, st.number_type)
	m_dist := st.create_simple_type_mapper(tp_t, u_sn)
	dist_res := c.instantiate_type(lazy_pure, m_dist)
	assert dist_res == c.get_union_type_2(st.number_type, st.boolean_type)
	assert st.cond_branch_raw(st.get(lazy_pure), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_pure), false) == mem.nil_type_id
	lazy_pure_direct := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_pure), u32(m_pure))
	st.disable_cond_shadow = true
	dist_res_direct := c.instantiate_type(lazy_pure_direct, m_dist)
	st.disable_cond_shadow = false
	assert dist_res_direct == c.get_union_type_2(st.number_type, st.boolean_type)
	assert st.cond_branch_raw(st.get(lazy_pure_direct), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_pure_direct), false) == mem.nil_type_id

	// Mapper-chaining overlap case: root has true=tp_u, lazy has tm={tp_u -> tp_w},
	// outer mapper has {tp_w -> string, tp_t -> string | number}.
	// Naive combine_type_mappers(tm, outer) would stop at tp_w instead of resolving to string.
	m_chain_inner := st.create_simple_type_mapper(tp_u, tp_w)
	lazy_chain := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_pure), u32(m_chain_inner))
	m_chain_outer := st.create_type_mapper([tp_t, tp_w], [u_sn, st.string_type])
	chain_res := c.instantiate_type(lazy_chain, m_chain_outer)
	assert chain_res == c.get_union_type_2(st.string_type, tp_v)
	assert st.cond_branch_raw(st.get(lazy_chain), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_chain), false) == mem.nil_type_id
	// With disable_cond_shadow=true and a fresh conditional/mapper (avoiding inst cache),
	// distributive union directly runs cond_template_combine_safe:
	// tm target tp_w overlaps outer mapper's tp_w, so it falls back safely to materialization.
	lazy_chain_direct := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root_pure), u32(m_chain_inner))
	st.disable_cond_shadow = true
	chain_res_direct := c.instantiate_type(lazy_chain_direct, m_chain_outer)
	st.disable_cond_shadow = false
	assert chain_res_direct == c.get_union_type_2(st.string_type, tp_v)
	assert st.cond_branch_raw(st.get(lazy_chain_direct), true) == tp_w
	assert st.cond_branch_raw(st.get(lazy_chain_direct), false) == tp_v

	// Union ordering consistency before and after materializing rooted lazy conditionals.
	r1 := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id, mem.nil_type_id,
		u32(root_pure), u32(m_pure))
	m_pure2 := st.create_type_mapper([tp_u, tp_v], [st.void_type, st.null_type])
	r2 := st.alloc_conditional_type(tp_t, st.string_type, mem.nil_type_id, mem.nil_type_id,
		u32(root_pure), u32(m_pure2))
	u1 := st.alloc_conditional_type(tp_t, st.string_type, st.number_type, st.boolean_type, 0,
		0)
	u2 := st.alloc_conditional_type(tp_t, st.string_type, st.void_type, st.null_type, 0, 0)

	u_before_a := c.get_union_type([r2, u2, r1, u1])
	u_before_b := c.get_union_type([u1, r1, u2, r2])
	assert st.cond_branch_raw(st.get(r1), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(r2), true) == mem.nil_type_id
	assert u_before_a == u_before_b

	db := st.get(u_before_a)
	before_members := st.type_list_slice(db.scalar0, db.scalar1).clone()

	// Materialize all rooted conditionals, then rebuild union in both orders.
	assert c.cond_true_type(r1) == st.number_type
	assert c.cond_false_type(r1) == st.boolean_type
	assert c.cond_true_type(r2) == st.void_type
	assert c.cond_false_type(r2) == st.null_type

	u_after_a := c.get_union_type([r2, u2, r1, u1])
	u_after_b := c.get_union_type([u1, r1, u2, r2])
	assert u_after_a == u_after_b
	da := st.get(u_after_a)
	after_members := st.type_list_slice(da.scalar0, da.scalar1)
	assert after_members == before_members
}

struct S2aRaceWorker {
	env       &checker.ProgramEnv
	st        &checker.TypeStore
	cids      []mem.TypeId
	exp_t     []mem.TypeId
	exp_f     []mem.TypeId
	worker_id int
}

fn run_s2a_race_worker(w &S2aRaceWorker) {
	mut c := new_s2a_checker(w.env, w.st, w.worker_id)
	defer {
		c.free()
	}
	for i, cid in w.cids {
		// Interleave pure union ordering reads with concurrent lazy materialization.
		if i > 0 {
			_ = c.get_union_type([cid, w.cids[i - 1]])
		}
		got_t := c.cond_true_type(cid)
		got_f := c.cond_false_type(cid)
		assert got_t == w.exp_t[i]
		assert got_f == w.exp_f[i]
		assert w.st.cond_branch_raw(w.st.get(cid), true) == w.exp_t[i]
		assert w.st.cond_branch_raw(w.st.get(cid), false) == w.exp_f[i]
	}
}

fn test_p14_s2a_concurrent_cond_branch_materialization_race() {
	mut b := new_s2a_env()
	mut st := checker.new_type_store(true, b.atoms)
	defer {
		st.free()
		b.free()
	}

	tp_t := new_s2a_tp(mut st, 9201)
	tp_u := new_s2a_tp(mut st, 9202)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_t, tp_u, 0, 0)
	cands := [st.number_type, st.boolean_type, st.void_type, st.undefined_type, st.null_type,
		st.never_type, st.unknown_type, st.big_int_type]
	n_conds := 64
	mut cids := []mem.TypeId{cap: n_conds}
	mut exp_t := []mem.TypeId{cap: n_conds}
	mut exp_f := []mem.TypeId{cap: n_conds}
	for i in 0 .. n_conds {
		tt := cands[i % cands.len]
		ft := cands[(i + 3) % cands.len]
		ck := st.get_number_literal_type(f64(i + 1), false)
		m := st.create_type_mapper([tp_t, tp_u], [tt, ft])
		cids << st.alloc_conditional_type(ck, st.string_type, mem.nil_type_id,
			mem.nil_type_id, u32(root), u32(m))
		exp_t << tt
		exp_f << ft
	}

	n_workers := 8
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		w := &S2aRaceWorker{
			env:       b.env
			st:        st
			cids:      cids
			exp_t:     exp_t
			exp_f:     exp_f
			worker_id: wi
		}
		threads << spawn run_s2a_race_worker(w)
	}
	threads.wait()

	for i, cid in cids {
		assert st.cond_branch_raw(st.get(cid), true) == exp_t[i]
		assert st.cond_branch_raw(st.get(cid), false) == exp_f[i]
	}
}
