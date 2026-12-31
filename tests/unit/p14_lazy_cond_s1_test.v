module p14_lazy_cond_s1_test

import src.checker
import src.mem

struct U32CasWorker {
mut:
	slot   &u32 = unsafe { nil }
	wins   &u64 = unsafe { nil }
	val    u32
	winner bool
}

fn run_u32_cas_worker(mut w U32CasWorker) {
	if mem.atomic_cas_acq_rel_u32(w.slot, 0, w.val) {
		w.winner = true
		mem.atomic_fetch_add_rlx_u64(w.wins, 1)
	}
	seen := mem.atomic_load_acq_u32(w.slot)
	assert seen != 0
	assert !mem.atomic_cas_acq_rel_u32(w.slot, 0, w.val + 1000)
}

fn test_p14_atomic_u32_load_and_cas() {
	mut slot := u32(0)
	assert mem.atomic_load_acq_u32(&slot) == 0
	assert mem.atomic_cas_acq_rel_u32(&slot, 0, 42)
	assert mem.atomic_load_acq_u32(&slot) == 42
	assert !mem.atomic_cas_acq_rel_u32(&slot, 0, 99)
	assert mem.atomic_load_acq_u32(&slot) == 42
	assert mem.atomic_cas_acq_rel_u32(&slot, 42, 7)
	assert mem.atomic_load_acq_u32(&slot) == 7

	mut race_slot := u32(0)
	mut wins := u64(0)
	n_workers := 8
	mut workers := []&U32CasWorker{cap: n_workers}
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		mut w := &U32CasWorker{
			slot: &race_slot
			wins: &wins
			val:  u32(100 + wi)
		}
		workers << w
		threads << spawn run_u32_cas_worker(mut w)
	}
	threads.wait()
	assert mem.atomic_load_acq_u64(&wins) == 1
	final_val := mem.atomic_load_acq_u32(&race_slot)
	assert final_val >= 100 && final_val < u32(100 + n_workers)
	mut win_count := 0
	for w in workers {
		if w.winner {
			win_count++
			assert w.val == final_val
		}
	}
	assert win_count == 1
}

fn test_p14_cond_branch_helpers_and_guards() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
		atoms.free()
	}

	// Non-conditional types safely return nil_type_id
	assert st.cond_branch_raw(st.get(st.string_type), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(st.string_type), false) == mem.nil_type_id
	assert st.cond_branch_cas(st.string_type, true, st.number_type) == mem.nil_type_id
	t_nc, m_nc := st.cond_branch_uninst_template(st.get(st.empty_object_type), true)
	assert t_nc == mem.nil_type_id && m_nc == checker.nil_mapper_id

	// Mapped type has extra_u8 bit set, must still be ignored by cond_branch_*
	mapped := st.get_mapped_type_raw(checker.of_mapped, checker.nil_global_symbol_id,
		st.string_type, st.number_type, st.boolean_type, st.undefined_type, 0, 1, 1)
	assert st.cond_branch_raw(st.get(mapped), true) == mem.nil_type_id
	assert st.cond_branch_cas(mapped, true, st.number_type) == mem.nil_type_id

	// Root conditional with populated branches
	root := st.alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
		st.null_type, 0, 0)
	root_d := st.get(root)
	assert st.cond_branch_raw(root_d, true) == st.boolean_type
	assert st.cond_branch_raw(root_d, false) == st.null_type
	rt_t, rm_t := st.cond_branch_uninst_template(root_d, true)
	assert rt_t == st.boolean_type && rm_t == checker.nil_mapper_id
	rt_f, rm_f := st.cond_branch_uninst_template(root_d, false)
	assert rt_f == st.null_type && rm_f == checker.nil_mapper_id

	// Lazy rooted conditional (0, 0) pointing to root with real mapper
	mapper := st.create_simple_type_mapper(st.string_type, st.number_type)
	lazy := st.alloc_conditional_type(st.number_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(mapper))
	lazy_d := st.get(lazy)
	assert st.cond_branch_raw(lazy_d, true) == mem.nil_type_id
	assert st.cond_branch_raw(lazy_d, false) == mem.nil_type_id
	lt_t, lm_t := st.cond_branch_uninst_template(lazy_d, true)
	assert lt_t == st.boolean_type && lm_t == mapper
	lt_f, lm_f := st.cond_branch_uninst_template(lazy_d, false)
	assert lt_f == st.null_type && lm_f == mapper

	// CAS with nil_type_id leaves unset slot empty
	assert st.cond_branch_cas(lazy, true, mem.nil_type_id) == mem.nil_type_id
	assert st.cond_branch_raw(lazy_d, true) == mem.nil_type_id

	// CAS populates 0 -> val and refuses overwrite
	assert st.cond_branch_cas(lazy, true, st.void_type) == st.void_type
	assert st.cond_branch_cas(lazy, true, st.undefined_type) == st.void_type
	assert st.cond_branch_cas(lazy, true, mem.nil_type_id) == st.void_type
	assert st.cond_branch_raw(lazy_d, true) == st.void_type
	// Once populated, uninst_template returns (raw, 0)
	pt_t, pm_t := st.cond_branch_uninst_template(lazy_d, true)
	assert pt_t == st.void_type && pm_t == checker.nil_mapper_id
	// False branch remains lazy until CAS'd
	assert st.cond_branch_raw(lazy_d, false) == mem.nil_type_id
	assert st.cond_branch_cas(lazy, false, st.never_type) == st.never_type
	assert st.cond_branch_cas(lazy, false, st.unknown_type) == st.never_type
	assert st.cond_branch_raw(lazy_d, false) == st.never_type

	// Defensive termination guards: self-loop, missing root, missing mapper, non-cond root, empty root
	self_cond := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, 0, u32(mapper))
	unsafe {
		mut sd := &checker.TypeData(st.get(self_cond))
		sd.scalar0 = u32(self_cond)
	}
	st1, sm1 := st.cond_branch_uninst_template(st.get(self_cond), true)
	assert st1 == mem.nil_type_id && sm1 == checker.nil_mapper_id

	no_root := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, 0, u32(mapper))
	st2, sm2 := st.cond_branch_uninst_template(st.get(no_root), true)
	assert st2 == mem.nil_type_id && sm2 == checker.nil_mapper_id

	no_map := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), 0)
	st3, sm3 := st.cond_branch_uninst_template(st.get(no_map), true)
	assert st3 == mem.nil_type_id && sm3 == checker.nil_mapper_id

	bad_root := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, u32(st.string_type), u32(mapper))
	st4, sm4 := st.cond_branch_uninst_template(st.get(bad_root), true)
	assert st4 == mem.nil_type_id && sm4 == checker.nil_mapper_id

	nested_lazy := st.alloc_conditional_type(st.string_type, st.number_type, mem.nil_type_id,
		mem.nil_type_id, u32(no_root), u32(mapper))
	st5, sm5 := st.cond_branch_uninst_template(st.get(nested_lazy), true)
	assert st5 == mem.nil_type_id && sm5 == checker.nil_mapper_id
}

fn test_p14_rooted_cond_dedup_non_shared() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
		atoms.free()
	}

	root := st.alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
		st.null_type, 0, 0)
	root2 := st.alloc_conditional_type(st.string_type, st.number_type, st.void_type,
		st.never_type, 0, 0)
	m1 := st.create_simple_type_mapper(st.string_type, st.number_type)
	m2 := st.create_simple_type_mapper(st.string_type, st.boolean_type)
	m_fn := st.alloc_mapper(checker.make_mapper_data(.function, 0, 0, 0))

	// Rooted dedup ignores (true_t, false_t) when (ck, ext, root, mapper) match
	c1 := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.boolean_type,
		st.null_type, u32(root), u32(m1))
	c2 := st.get_or_alloc_conditional_type(st.number_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m1))
	c3 := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.void_type,
		st.undefined_type, u32(root), u32(m1))
	assert c1 == c2
	assert c1 == c3
	assert st.cond_branch_raw(st.get(c1), true) == st.boolean_type
	assert st.cond_branch_raw(st.get(c1), false) == st.null_type

	// Reverse order: lazy (0, 0) first, CAS populate, then eager lookup unifies & preserves CAS value
	z1 := st.get_or_alloc_conditional_type(st.void_type, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m1))
	assert z1 != c1
	assert st.cond_branch_cas(z1, true, st.number_type) == st.number_type
	z2 := st.get_or_alloc_conditional_type(st.void_type, st.string_type, st.unknown_type,
		st.never_type, u32(root), u32(m1))
	assert z2 == z1
	assert st.cond_branch_raw(st.get(z2), true) == st.number_type
	assert st.cond_branch_raw(st.get(z2), false) == mem.nil_type_id

	// Distinct root or mapper must not collide
	diff_root := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.boolean_type,
		st.null_type, u32(root2), u32(m1))
	diff_map := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.boolean_type,
		st.null_type, u32(root), u32(m2))
	assert diff_root != c1
	assert diff_map != c1

	// Unrooted (0, 0) must still distinguish (true_t, false_t)
	u1 := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.boolean_type,
		st.null_type, 0, 0)
	u2 := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.void_type,
		st.null_type, 0, 0)
	assert u1 != u2

	// Direct .function mapper must still distinguish (true_t, false_t)
	fn1 := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.boolean_type,
		st.null_type, u32(root), u32(m_fn))
	fn2 := st.get_or_alloc_conditional_type(st.number_type, st.string_type, st.void_type,
		st.null_type, u32(root), u32(m_fn))
	assert fn1 != fn2
}

struct SharedCondRaceWorker {
	st        &checker.TypeStore
	root      mem.TypeId
	mapper    checker.MapperId
	ck_base   []mem.TypeId
	cand_t    mem.TypeId
	cand_f    mem.TypeId
	worker_id int
mut:
	got_ids []mem.TypeId
	won_t   []mem.TypeId
	won_f   []mem.TypeId
}

fn run_shared_cond_race_worker(mut w SharedCondRaceWorker) {
	mut st := unsafe { w.st }
	for i, ck in w.ck_base {
		// Alternate between (0, 0) and (cand_t, cand_f) to stress dedup ignoring ex.type2/ex.type3
		pass_t := if ((w.worker_id + i) & 1) == 0 { mem.nil_type_id } else { w.cand_t }
		pass_f := if ((w.worker_id + i) & 1) == 0 { mem.nil_type_id } else { w.cand_f }
		cid := st.get_or_alloc_conditional_type(ck, st.string_type, pass_t, pass_f,
			u32(w.root), u32(w.mapper))
		wt := st.cond_branch_cas(cid, true, w.cand_t)
		wf := st.cond_branch_cas(cid, false, w.cand_f)
		assert wt != mem.nil_type_id
		assert wf != mem.nil_type_id
		assert st.cond_branch_raw(st.get(cid), true) == wt
		assert st.cond_branch_raw(st.get(cid), false) == wf
		w.got_ids << cid
		w.won_t << wt
		w.won_f << wf
	}
}

fn test_p14_shared_rooted_cond_dedup_and_branch_cas_race() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(true, atoms)
	defer {
		st.free()
		atoms.free()
	}

	root := st.alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
		st.null_type, 0, 0)
	mapper := st.create_simple_type_mapper(st.string_type, st.number_type)
	n_keys := 128
	mut ck_base := []mem.TypeId{cap: n_keys}
	for i in 0 .. n_keys {
		ck_base << st.get_number_literal_type(f64(i + 1), false)
	}
	cands := [st.number_type, st.boolean_type, st.void_type, st.undefined_type, st.null_type,
		st.never_type, st.unknown_type, st.any_type]

	n_workers := 8
	mut workers := []&SharedCondRaceWorker{cap: n_workers}
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		mut w := &SharedCondRaceWorker{
			st:        st
			root:      root
			mapper:    mapper
			ck_base:   ck_base
			cand_t:    cands[wi % cands.len]
			cand_f:    cands[(wi + 3) % cands.len]
			worker_id: wi
			got_ids:   []mem.TypeId{cap: n_keys}
			won_t:     []mem.TypeId{cap: n_keys}
			won_f:     []mem.TypeId{cap: n_keys}
		}
		workers << w
		threads << spawn run_shared_cond_race_worker(mut w)
	}
	threads.wait()

	for i in 0 .. n_keys {
		want_id := workers[0].got_ids[i]
		want_t := workers[0].won_t[i]
		want_f := workers[0].won_f[i]
		for wi in 1 .. n_workers {
			assert workers[wi].got_ids[i] == want_id
			assert workers[wi].won_t[i] == want_t
			assert workers[wi].won_f[i] == want_f
		}
		assert st.cond_branch_raw(st.get(want_id), true) == want_t
		assert st.cond_branch_raw(st.get(want_id), false) == want_f
	}
}
