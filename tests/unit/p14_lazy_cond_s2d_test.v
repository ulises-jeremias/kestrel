module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct S2dEnvBundle {
mut:
	atoms &mem.AtomTable      = unsafe { nil }
	sfs   []&ast.SourceFileData
	bfs   []&binder.BoundFile
	env   &checker.ProgramEnv = unsafe { nil }
}

struct S2dFileSpec {
	name string
	src  string
}

fn new_s2d_env(files []S2dFileSpec, opts tsmod.CompilerOptions) S2dEnvBundle {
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	return S2dEnvBundle{
		atoms: atoms
		sfs:   sfs
		bfs:   bfs
		env:   env
	}
}

fn new_s2d_single_env(src string) S2dEnvBundle {
	return new_s2d_env([S2dFileSpec{
		name: 's2d.ts'
		src:  src
	}], tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	})
}

fn (mut b S2dEnvBundle) free() {
	b.env.free()
	for bf_ptr in b.bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in b.sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	b.atoms.free()
}

fn new_s2d_tp(mut st checker.TypeStore, sym_id u32) mem.TypeId {
	return st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_type_parameter
		kind:   .type_parameter
		symbol: checker.GlobalSymbolId(sym_id)
	})
}

fn new_s2d_checker(env &checker.ProgramEnv, st &checker.TypeStore, worker_id int) &checker.Checker {
	return checker.new_checker(env, st, [5]checker.RelationCache{}, unsafe { nil }, .fast,
		true, worker_id, unsafe { nil })
}

fn make_s2d_obj(mut st checker.TypeStore, props []checker.PropertyInfo) mem.TypeId {
	ty, _ := unsafe {
		st.get_or_create_anon_obj_raw(checker.of_anonymous, &checker.PropertyInfo(props.data),
			props.len, nil, 0, nil, 0, nil, 0)
	}
	if st.get_members(ty) == none {
		st.publish_members(ty, props, []mem.SignatureId{}, []mem.SignatureId{}, []checker.IndexInfo{})
	}
	return ty
}

fn make_s2d_single_prop_obj(mut st checker.TypeStore, atom mem.AtomId, prop_ty mem.TypeId) mem.TypeId {
	return make_s2d_obj(mut st, [
		st.make_prop(atom, checker.nil_global_symbol_id, prop_ty, mem.nil_type_id, 0,
			mem.FileId(1), mem.nil_node_id),
	])
}

fn test_p14_s2d_jsx_lma_false_branch_is_identity_lazy() {
	mut b := new_s2d_single_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2d_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	dp_atom := b.atoms.intern('defaultProps')
	pt_atom := b.atoms.intern('propTypes')
	tt_atom := b.atoms.intern('$$typeof')
	foo_atom := b.atoms.intern('foo')

	obj_dp := make_s2d_single_prop_obj(mut st, dp_atom, st.any_type)
	obj_pt := make_s2d_single_prop_obj(mut st, pt_atom, st.any_type)
	obj_foo := make_s2d_single_prop_obj(mut st, foo_atom, st.any_type)

	c_tp := new_s2d_tp(mut st, 10101)
	p_tp := new_s2d_tp(mut st, 10102)
	other_tp := new_s2d_tp(mut st, 10103)
	u_tp := new_s2d_tp(mut st, 10104)
	v_tp := new_s2d_tp(mut st, 10105)

	// suppress_errors computes identity check without CAS-publishing false branch.
	root_id := st.alloc_conditional_type(c_tp, obj_dp, u_tp, v_tp, 0, 0)
	m_id := st.create_type_mapper([u_tp, v_tp], [st.number_type, p_tp])
	lazy_sup := st.alloc_conditional_type(c_tp, obj_dp, mem.nil_type_id, mem.nil_type_id,
		u32(root_id), u32(m_id))
	c.suppress_errors = true
	assert c.jsx_lma_false_branch_is_identity(lazy_sup, c_tp, p_tp, dp_atom, pt_atom, tt_atom, 0)
	assert st.cond_branch_raw(st.get(lazy_sup), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_sup), false) == mem.nil_type_id
	c.suppress_errors = false

	// Single-hop lazy identity forces false branch only; true branch stays lazy.
	assert c.jsx_lma_false_branch_is_identity(lazy_sup, c_tp, p_tp, dp_atom, pt_atom, tt_atom, 0)
	assert st.cond_branch_raw(st.get(lazy_sup), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_sup), false) == p_tp

	// Two-hop nested lazy managed-member conditional forces both false branches only.
	inner_root := st.alloc_conditional_type(c_tp, obj_pt, u_tp, v_tp, 0, 0)
	inner_lazy := st.alloc_conditional_type(c_tp, obj_pt, mem.nil_type_id, mem.nil_type_id,
		u32(inner_root), u32(m_id))
	m_outer := st.create_type_mapper([u_tp, v_tp], [st.boolean_type, inner_lazy])
	outer_lazy := st.alloc_conditional_type(c_tp, obj_dp, mem.nil_type_id, mem.nil_type_id,
		u32(root_id), u32(m_outer))
	assert c.jsx_lma_false_branch_is_identity(outer_lazy, c_tp, p_tp, dp_atom, pt_atom,
		tt_atom, 0)
	assert st.cond_branch_raw(st.get(outer_lazy), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(outer_lazy), false) == inner_lazy
	assert st.cond_branch_raw(st.get(inner_lazy), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(inner_lazy), false) == p_tp

	// Non-identity false branch forces false branch and returns false.
	m_non_id := st.create_type_mapper([u_tp, v_tp], [st.number_type, st.string_type])
	lazy_non_id := st.alloc_conditional_type(c_tp, obj_dp, mem.nil_type_id, mem.nil_type_id,
		u32(root_id), u32(m_non_id))
	assert !c.jsx_lma_false_branch_is_identity(lazy_non_id, c_tp, p_tp, dp_atom, pt_atom,
		tt_atom, 0)
	assert st.cond_branch_raw(st.get(lazy_non_id), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_non_id), false) == st.string_type

	// Mismatched check_t or non-managed extends_t returns false WITHOUT forcing false branch.
	lazy_bad_check := st.alloc_conditional_type(other_tp, obj_dp, mem.nil_type_id,
		mem.nil_type_id, u32(root_id), u32(m_id))
	assert !c.jsx_lma_false_branch_is_identity(lazy_bad_check, c_tp, p_tp, dp_atom, pt_atom,
		tt_atom, 0)
	assert st.cond_branch_raw(st.get(lazy_bad_check), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_bad_check), false) == mem.nil_type_id

	lazy_bad_ext := st.alloc_conditional_type(c_tp, obj_foo, mem.nil_type_id, mem.nil_type_id,
		u32(root_id), u32(m_id))
	assert !c.jsx_lma_false_branch_is_identity(lazy_bad_ext, c_tp, p_tp, dp_atom, pt_atom,
		tt_atom, 0)
	assert st.cond_branch_raw(st.get(lazy_bad_ext), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_bad_ext), false) == mem.nil_type_id

	// Malformed lazy conditionals return false cleanly.
	no_root := st.alloc_conditional_type(c_tp, obj_dp, mem.nil_type_id, mem.nil_type_id, 0,
		u32(m_id))
	no_map := st.alloc_conditional_type(c_tp, obj_dp, mem.nil_type_id, mem.nil_type_id,
		u32(root_id), 0)
	mut self_cond := st.alloc_conditional_type(c_tp, obj_dp, mem.nil_type_id, mem.nil_type_id,
		0, u32(m_id))
	unsafe {
		mut sd := &checker.TypeData(st.get(self_cond))
		sd.scalar0 = u32(self_cond)
	}
	assert !c.jsx_lma_false_branch_is_identity(no_root, c_tp, p_tp, dp_atom, pt_atom, tt_atom, 0)
	assert !c.jsx_lma_false_branch_is_identity(no_map, c_tp, p_tp, dp_atom, pt_atom, tt_atom, 0)
	assert !c.jsx_lma_false_branch_is_identity(self_cond, c_tp, p_tp, dp_atom, pt_atom,
		tt_atom, 0)
}

fn test_p14_s2d_jsx_lma_is_standard_react_sym_lazy() {
	src := '
type LmaStd<C, P> = C extends { defaultProps: any } ? P : P;
type LmaBadExt<C, P> = C extends { foo: any } ? P : P;
'
	mut b := new_s2d_single_env(src)
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2d_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	lma_sym := b.env.lookup_global('LmaStd')
	assert lma_sym != checker.nil_global_symbol_id
	eager := c.get_declared_type_of_symbol(lma_sym)
	ed := st.get(eager)
	assert ed.kind == .conditional
	c_tp := ed.type0
	managed_ext := ed.type1
	p_tp := c.cond_false_type(eager)

	u_tp := new_s2d_tp(mut st, 10201)
	v_tp := new_s2d_tp(mut st, 10202)
	root := st.alloc_conditional_type(c_tp, managed_ext, u_tp, v_tp, 0, 0)

	// Identity lazy declared_type returns true and materializes false branch only.
	m_id := st.create_type_mapper([u_tp, v_tp], [st.number_type, p_tp])
	lazy_id := st.alloc_conditional_type(c_tp, managed_ext, mem.nil_type_id, mem.nil_type_id,
		u32(root), u32(m_id))
	mut links := c.symbol_links.get_or_default(u64(lma_sym), checker.SymbolLinks{})
	links.declared_type = lazy_id
	c.symbol_links.set(u64(lma_sym), links)
	assert c.jsx_lma_is_standard_react_sym(lma_sym, 0)
	assert st.cond_branch_raw(st.get(lazy_id), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_id), false) == p_tp

	// Non-identity lazy declared_type returns false and materializes false branch only.
	m_non_id := st.create_type_mapper([u_tp, v_tp], [st.number_type, st.string_type])
	lazy_non_id := st.alloc_conditional_type(c_tp, managed_ext, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_non_id))
	links.declared_type = lazy_non_id
	c.symbol_links.set(u64(lma_sym), links)
	assert !c.jsx_lma_is_standard_react_sym(lma_sym, 0)
	assert st.cond_branch_raw(st.get(lazy_non_id), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_non_id), false) == st.string_type

	// Non-managed extends_t returns false WITHOUT forcing false branch.
	bad_sym := b.env.lookup_global('LmaBadExt')
	assert bad_sym != checker.nil_global_symbol_id
	bad_eager := c.get_declared_type_of_symbol(bad_sym)
	bd := st.get(bad_eager)
	assert bd.kind == .conditional
	bad_root := st.alloc_conditional_type(bd.type0, bd.type1, u_tp, v_tp, 0, 0)
	bad_lazy := st.alloc_conditional_type(bd.type0, bd.type1, mem.nil_type_id,
		mem.nil_type_id, u32(bad_root), u32(m_id))
	mut bad_links := c.symbol_links.get_or_default(u64(bad_sym), checker.SymbolLinks{})
	bad_links.declared_type = bad_lazy
	c.symbol_links.set(u64(bad_sym), bad_links)
	assert !c.jsx_lma_is_standard_react_sym(bad_sym, 0)
	assert st.cond_branch_raw(st.get(bad_lazy), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(bad_lazy), false) == mem.nil_type_id
}

fn test_p14_s2d_jsx_type_mentions_param_lazy_non_forcing() {
	mut b := new_s2d_single_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s2d_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	tp_t := new_s2d_tp(mut st, 10301)
	tp_u := new_s2d_tp(mut st, 10302)
	tp_v := new_s2d_tp(mut st, 10303)
	tp_w := new_s2d_tp(mut st, 10304)
	tp_z := new_s2d_tp(mut st, 10305)
	root := st.alloc_conditional_type(tp_t, st.string_type, tp_u, tp_v, 0, 0)

	// Unrelated param returns false without forcing either branch.
	m_clean := st.create_type_mapper([tp_u, tp_v], [st.number_type, st.boolean_type])
	lazy_clean := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_clean))
	assert !c.jsx_type_mentions_param(lazy_clean, tp_w, 0, true)
	assert st.cond_branch_raw(st.get(lazy_clean), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_clean), false) == mem.nil_type_id

	// Target in true branch mapper returns true without forcing.
	m_hit_t := st.create_type_mapper([tp_u, tp_v], [tp_w, st.boolean_type])
	lazy_hit_t := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_hit_t))
	assert c.jsx_type_mentions_param(lazy_hit_t, tp_w, 0, true)
	assert !c.jsx_type_mentions_param(lazy_hit_t, tp_z, 0, true)
	assert st.cond_branch_raw(st.get(lazy_hit_t), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_hit_t), false) == mem.nil_type_id

	// Target in false branch mapper returns true without forcing.
	m_hit_f := st.create_type_mapper([tp_u, tp_v], [st.number_type, tp_w])
	lazy_hit_f := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_hit_f))
	assert c.jsx_type_mentions_param(lazy_hit_f, tp_w, 0, true)
	assert !c.jsx_type_mentions_param(lazy_hit_f, tp_z, 0, true)
	assert st.cond_branch_raw(st.get(lazy_hit_f), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_hit_f), false) == mem.nil_type_id

	// Param appearing in uninstantiated template returns conservative true without forcing.
	assert c.jsx_type_mentions_param(lazy_clean, tp_u, 0, true)
	assert st.cond_branch_raw(st.get(lazy_clean), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_clean), false) == mem.nil_type_id

	// Two-hop lazy chain (root_branch == 0) returns conservative true without forcing either hop.
	hop1 := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m_clean))
	hop2 := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(hop1), u32(m_clean))
	assert c.jsx_type_mentions_param(hop2, tp_w, 0, true)
	assert st.cond_branch_raw(st.get(hop1), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(hop1), false) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(hop2), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(hop2), false) == mem.nil_type_id

	// Unrooted lazy conditional (tmpl == 0) returns conservative true without forcing.
	unrooted := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, 0, u32(m_clean))
	assert c.jsx_type_mentions_param(unrooted, tp_w, 0, true)
	assert st.cond_branch_raw(st.get(unrooted), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(unrooted), false) == mem.nil_type_id

	// .function mapper returns conservative true without forcing.
	fn_mapper := st.alloc_mapper(checker.MapperData{
		kind:         .function
		sources_mask: ~u64(0)
	})
	lazy_fn := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(fn_mapper))
	assert c.jsx_type_mentions_param(lazy_fn, tp_w, 0, true)
	assert st.cond_branch_raw(st.get(lazy_fn), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_fn), false) == mem.nil_type_id

	// Nested .merged mapper with depth >= 8 returns conservative true without forcing.
	mut deep_m := st.create_simple_type_mapper(tp_u, st.number_type)
	base_m := st.create_simple_type_mapper(tp_v, st.boolean_type)
	for _ in 0 .. 8 {
		deep_m = st.alloc_mapper(checker.MapperData{
			kind:         .merged
			val0:         u32(deep_m)
			val1:         u32(base_m)
			sources_mask: st.mapper_sources_mask(deep_m) | st.mapper_sources_mask(base_m)
		})
	}
	lazy_deep := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(deep_m))
	assert c.jsx_type_mentions_param(lazy_deep, tp_w, 0, true)
	assert st.cond_branch_raw(st.get(lazy_deep), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_deep), false) == mem.nil_type_id

	// > 16 targets in .array mapper returns conservative true without forcing.
	mut srcs17 := []mem.TypeId{cap: 17}
	mut tgts17 := []mem.TypeId{cap: 17}
	for i in 0 .. 17 {
		srcs17 << new_s2d_tp(mut st, u32(10400 + i))
		tgts17 << st.number_type
	}
	m17 := st.create_type_mapper(srcs17, tgts17)
	lazy_m17 := st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m17))
	assert c.jsx_type_mentions_param(lazy_m17, tp_w, 0, true)
	assert st.cond_branch_raw(st.get(lazy_m17), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(lazy_m17), false) == mem.nil_type_id
}

struct S2dRaceWorker {
	env         &checker.ProgramEnv
	st          &checker.TypeStore
	lma_cids    []mem.TypeId
	exp_id      []bool
	exp_f       []mem.TypeId
	pure_cids   []mem.TypeId
	exp_mention []bool
	c_tp        mem.TypeId
	p_tp        mem.TypeId
	probe_tp    mem.TypeId
	dp_atom     mem.AtomId
	pt_atom     mem.AtomId
	tt_atom     mem.AtomId
	worker_id   int
}

fn run_s2d_race_worker(w &S2dRaceWorker) {
	mut c := new_s2d_checker(w.env, w.st, w.worker_id)
	defer {
		c.free()
	}
	for i, cid in w.lma_cids {
		// Race non-forcing acquire reads against forcing CAS materialization on the same slot.
		if (i + w.worker_id) % 2 == 0 {
			_ = c.jsx_type_mentions_param(cid, w.probe_tp, 0, true)
			got := c.jsx_lma_false_branch_is_identity(cid, w.c_tp, w.p_tp, w.dp_atom,
				w.pt_atom, w.tt_atom, 0)
			assert got == w.exp_id[i]
		} else {
			got := c.jsx_lma_false_branch_is_identity(cid, w.c_tp, w.p_tp, w.dp_atom,
				w.pt_atom, w.tt_atom, 0)
			assert got == w.exp_id[i]
			_ = c.jsx_type_mentions_param(cid, w.probe_tp, 0, true)
		}
		assert w.st.cond_branch_raw(w.st.get(cid), false) == w.exp_f[i]
		assert w.st.cond_branch_raw(w.st.get(cid), true) == mem.nil_type_id
	}
	for i, cid in w.pure_cids {
		assert c.jsx_type_mentions_param(cid, w.probe_tp, 0, true) == w.exp_mention[i]
		assert w.st.cond_branch_raw(w.st.get(cid), true) == mem.nil_type_id
		assert w.st.cond_branch_raw(w.st.get(cid), false) == mem.nil_type_id
	}
}

fn test_p14_s2d_concurrent_jsx_lazy_cond_tsan_race() {
	mut b := new_s2d_single_env('export const __ok = 1;\n')
	mut st := checker.new_type_store(true, b.atoms)
	defer {
		st.free()
		b.free()
	}

	dp_atom := b.atoms.intern('defaultProps')
	pt_atom := b.atoms.intern('propTypes')
	tt_atom := b.atoms.intern('$$typeof')
	obj_dp := make_s2d_single_prop_obj(mut st, dp_atom, st.any_type)

	c_tp := new_s2d_tp(mut st, 10501)
	p_tp := new_s2d_tp(mut st, 10502)
	u_tp := new_s2d_tp(mut st, 10503)
	v_tp := new_s2d_tp(mut st, 10504)
	probe_tp := new_s2d_tp(mut st, 10505)

	root_lma := st.alloc_conditional_type(c_tp, obj_dp, u_tp, v_tp, 0, 0)
	root_pure := st.alloc_conditional_type(st.number_type, st.string_type, u_tp, v_tp, 0, 0)
	non_id_cands := [st.number_type, st.string_type, st.boolean_type, st.void_type]

	n_conds := 48
	mut lma_cids := []mem.TypeId{cap: n_conds}
	mut exp_id := []bool{cap: n_conds}
	mut exp_f := []mem.TypeId{cap: n_conds}
	mut pure_cids := []mem.TypeId{cap: n_conds}
	mut exp_mention := []bool{cap: n_conds}

	for i in 0 .. n_conds {
		is_id := (i % 2) == 0
		ft := if is_id { p_tp } else { non_id_cands[i % non_id_cands.len] }
		m_lma := st.create_type_mapper([u_tp, v_tp], [non_id_cands[(i + 1) % non_id_cands.len], ft])
		lma_cids << st.alloc_conditional_type(c_tp, obj_dp, mem.nil_type_id, mem.nil_type_id,
			u32(root_lma), u32(m_lma))
		exp_id << is_id
		exp_f << ft

		should_mention := (i % 3) == 0
		pt := if should_mention { probe_tp } else { st.boolean_type }
		m_pure := st.create_type_mapper([u_tp, v_tp], [non_id_cands[i % non_id_cands.len], pt])
		pure_cids << st.alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
			mem.nil_type_id, u32(root_pure), u32(m_pure))
		exp_mention << should_mention
	}

	n_workers := 8
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		w := &S2dRaceWorker{
			env:         b.env
			st:          st
			lma_cids:    lma_cids
			exp_id:      exp_id
			exp_f:       exp_f
			pure_cids:   pure_cids
			exp_mention: exp_mention
			c_tp:        c_tp
			p_tp:        p_tp
			probe_tp:    probe_tp
			dp_atom:     dp_atom
			pt_atom:     pt_atom
			tt_atom:     tt_atom
			worker_id:   wi
		}
		threads << spawn run_s2d_race_worker(w)
	}
	threads.wait()

	for i, cid in lma_cids {
		assert st.cond_branch_raw(st.get(cid), false) == exp_f[i]
		assert st.cond_branch_raw(st.get(cid), true) == mem.nil_type_id
	}
	for cid in pure_cids {
		assert st.cond_branch_raw(st.get(cid), true) == mem.nil_type_id
		assert st.cond_branch_raw(st.get(cid), false) == mem.nil_type_id
	}
}

fn test_p14_s2d_tsx_standard_react_lma_end_to_end() {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		target:                .es2022
		module:                .commonjs
		jsx:                   .react_jsx
	}
	files := [
		S2dFileSpec{
			name: 'jsx.d.ts'
			src:  '
declare namespace JSX {
	interface Element { readonly _el: true; }
	interface IntrinsicAttributes { key?: string | number; }
	type LibraryManagedAttributes<C, P> = C extends { propTypes: infer T }
		? P
		: C extends { defaultProps: infer D }
		? P
		: P;
	interface IntrinsicElements {
		div: { id?: string; children?: any };
	}
}
'
		},
		S2dFileSpec{
			name: 'app.tsx'
			src:  '
export declare function Card<T extends string>(props: { value: T; onChange: (v: T) => void }): JSX.Element;
export const ok = <Card value="hi" onChange={(v) => { const s: string = v; void s; }} />;
export const bad1 = <Card value="hi" onChange={(v) => { const n: number = v; void n; }} />;
export const bad2 = <Card value="hi" extra={1} onChange={(v) => { void v; }} />;
'
		},
	]
	mut b := new_s2d_env(files, opts)
	defer {
		b.free()
	}
	res_st := checker.check_program_with_env(b.env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	res_fast := checker.check_program_with_env(b.env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert res_st.diagnostics.len == 2
	assert res_fast.diagnostics.len == 2
	mut saw_2322 := false
	mut saw_2353 := false
	for d in res_st.diagnostics {
		if d.code == 2322 {
			saw_2322 = true
		} else if d.code == 2353 {
			saw_2353 = true
		}
	}
	assert saw_2322 && saw_2353
	for i in 0 .. res_st.diagnostics.len {
		assert res_st.diagnostics[i].code == res_fast.diagnostics[i].code
		assert res_st.diagnostics[i].start == res_fast.diagnostics[i].start
		assert res_st.diagnostics[i].message == res_fast.diagnostics[i].message
	}
}
