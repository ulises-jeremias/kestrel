module checker_store_test

import src.checker
import src.mem
import src.scanner
import sync

fn test_w54_inline_tp_var_bits_parity() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	for is_shared in [false, true] {
		mut st := checker.new_type_store_sized(is_shared, atoms, 10_000)
		// Concrete signature -> extra_u8 fast-path sets tp_var_bits == 5
		sig_conc := st.alloc_signature(checker.SignatureData{
			kind:              .call
			resolved_ret_type: st.string_type
		})
		fn_conc := st.get_or_create_function_type(sig_conc, checker.of_anonymous)
		assert st.get_tp_var_bits(fn_conc) == 5
		st.set_tp_var_bits(fn_conc, 5)
		assert st.get_tp_var_bits(fn_conc) == 5

		// Type parameter -> side-table remains 0 until resolved
		tp := st.alloc_raw_type(checker.TypeData{
			flags:    checker.tf_type_parameter
			kind:     .type_parameter
			extra_u8: 2 // is_const bit must stay untouched in low bits 0..2
		})
		assert (st.get(tp).extra_u8 & 0x07) == 2
		assert st.get_tp_var_bits(tp) == 0

		sig_gen := st.alloc_signature(checker.SignatureData{
			kind:              .call
			resolved_ret_type: tp
		})
		fn_gen := st.get_or_create_function_type(sig_gen, checker.of_anonymous)
		assert st.get_tp_var_bits(fn_gen) == 0

		// Derived concrete types get inline tp_var_bits == 5
		u2 := st.get_union_type_pair(st.string_type, st.number_type)
		assert st.get_tp_var_bits(u2) == 5

		i2 := st.get_intersection_type_pair(fn_conc, st.boolean_type)
		assert st.get_tp_var_bits(i2) == 5

		ix := st.get_index_type_raw(st.string_type, checker.idx_none)
		assert st.get_tp_var_bits(ix) == 5

		ia0 := st.get_indexed_access_type_raw(st.string_type, st.number_type, checker.acc_none)
		ia_ex := st.get_indexed_access_type_raw(st.string_type, st.number_type, checker.acc_expression_position)
		assert ia0 != ia_ex
		assert st.get_tp_var_bits(ia0) == 5
		assert st.get_tp_var_bits(ia_ex) == 5

		sm := st.get_string_mapping_type_raw(.uppercase, st.string_type)
		assert st.get_tp_var_bits(sm) == 5

		sub := st.get_substitution_type_raw(st.string_type, st.any_type)
		assert st.get_tp_var_bits(sub) == 5

		tup := st.create_tuple_type([
			checker.TupleElementInfo{
				flags:        checker.elem_required
				element_type: st.string_type
			},
			checker.TupleElementInfo{
				flags:        checker.elem_optional
				element_type: st.number_type
			},
		], false, mem.nil_type_id)
		assert st.get_tp_var_bits(tup) == 5

		// Union with type param stays 0
		u_tp := st.get_union_type_pair(st.string_type, tp)
		assert st.get_tp_var_bits(u_tp) == 0
		st.set_tp_var_bits(u_tp, 7)
		assert st.get_tp_var_bits(u_tp) == 7

		st.free()
		unsafe {
			free(st)
		}
	}
}

fn test_w54_union_prop_cache_local_and_shared() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	name_a := atoms.intern('alpha')
	name_b := atoms.intern('beta')

	for is_shared in [false, true] {
		mut st := checker.new_type_store_sized(is_shared, atoms, 10_000)
		u := st.get_union_type_pair(st.string_type, st.number_type)

		// Initially unpopulated -> returns none with zero side allocation
		assert st.get_union_property_cached(u, name_a, false) == none

		p1 := checker.make_simple_prop(name_a, 101, st.string_type, 0, 1, 10)
		p2 := checker.make_simple_prop(name_a, 102, st.number_type, checker.prop_flag_optional,
			1, 20)
		p3 := checker.make_simple_prop(name_b, 103, st.boolean_type, checker.prop_flag_readonly,
			1, 30)

		w1 := st.set_union_property_cached(u, name_a, false, p1)
		assert w1.symbol == 101 && w1.prop_type == st.string_type

		// Different without_augment flag is a distinct key
		assert st.get_union_property_cached(u, name_a, true) == none
		w2 := st.set_union_property_cached(u, name_a, true, p2)
		assert w2.symbol == 102 && w2.is_optional()

		// Winner stays first-writer on duplicate set
		w1_dup := st.set_union_property_cached(u, name_a, false, p3)
		assert w1_dup.symbol == 101

		w3 := st.set_union_property_cached(u, name_b, false, p3)
		assert w3.symbol == 103 && w3.is_readonly()

		got1 := st.get_union_property_cached(u, name_a, false) or {
			assert false
			checker.PropertyInfo{}
		}
		assert got1.symbol == 101
		got2 := st.get_union_property_cached(u, name_a, true) or {
			assert false
			checker.PropertyInfo{}
		}
		assert got2.symbol == 102

		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
	}
}

fn cmp_u32_type_id(a mem.TypeId, b mem.TypeId, _ voidptr) int {
	if u32(a) < u32(b) {
		return -1
	}
	if u32(a) > u32(b) {
		return 1
	}
	return 0
}

fn test_w54_union_runs_view_and_merge() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	mut st := checker.new_type_store_sized(false, atoms, 10_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}

	assert st.union_members_view(st.string_type).len == 0
	u := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type], mem.nil_type_id)
	uv := st.union_members_view(u)
	assert uv.len == 3
	assert uv[0] == st.string_type
	assert uv[1] == st.number_type
	assert uv[2] == st.boolean_type

	// 1-run merge with duplicates
	items := [mem.TypeId(1), 2, 2, 5, 2, 3, 5, 8, 3, 9]
	mut out := []mem.TypeId{}
	checker.merge_sorted_union_runs([checker.UnionRunSpan{
		start: 0
		len:   4
	}], items, cmp_u32_type_id, unsafe { nil }, mut out)
	assert out == [mem.TypeId(1), 2, 5]

	// 2-run merge
	checker.merge_sorted_union_runs([
		checker.UnionRunSpan{
			start: 0
			len:   4
		},
		checker.UnionRunSpan{
			start: 4
			len:   4
		},
	], items, cmp_u32_type_id, unsafe { nil }, mut out)
	assert out == [mem.TypeId(1), 2, 3, 5, 8]

	// 3-run merge (<= 32 stack cursor path)
	checker.merge_sorted_union_runs([
		checker.UnionRunSpan{
			start: 0
			len:   4
		},
		checker.UnionRunSpan{
			start: 4
			len:   4
		},
		checker.UnionRunSpan{
			start: 8
			len:   2
		},
	], items, cmp_u32_type_id, unsafe { nil }, mut out)
	assert out == [mem.TypeId(1), 2, 3, 5, 8, 9]

	// >32-run merge (heap cursor path, no leaks under -gc none)
	mut big_items := []mem.TypeId{}
	mut big_runs := []checker.UnionRunSpan{}
	for r in 0 .. 36 {
		s := u32(big_items.len)
		big_items << mem.TypeId(r + 1)
		big_items << mem.TypeId(r + 2)
		big_runs << checker.UnionRunSpan{
			start: s
			len:   2
		}
	}
	checker.merge_sorted_union_runs(big_runs, big_items, cmp_u32_type_id, unsafe { nil }, mut
		out)
	assert out.len == 37
	assert out[0] == mem.TypeId(1) && out[36] == mem.TypeId(37)
}

fn worker_w54_store_race(mut st checker.TypeStore, base_atom mem.AtomId, u mem.TypeId, wid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. 200 {
		sig := st.alloc_signature(checker.SignatureData{
			kind:              .call
			resolved_ret_type: st.string_type
		})
		ft := st.get_or_create_function_type(sig, checker.of_anonymous)
		assert st.get_tp_var_bits(ft) == 5

		p := checker.make_simple_prop(mem.AtomId(u32(base_atom) + u32(i % 16)), checker.GlobalSymbolId(1000 + wid),
			st.number_type, 0, 1, u32(i + 1))
		got := st.set_union_property_cached(u, mem.AtomId(u32(base_atom) + u32(i % 16)),
			(i & 1) == 1, p)
		assert got.prop_type == st.number_type
	}
}

fn test_w54_concurrent_shared_store() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	base_atom := atoms.intern('w54_prop_0')
	for i in 1 .. 16 {
		atoms.intern('w54_prop_${i}')
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	u := st.get_union_type_pair(st.string_type, st.number_type)

	mut fc := checker.new_fast_shared_pair_cache(256)
	fc.prefetch_read(12345)
	fc.prefetch_write(12345)
	assert fc.insert_or_get(12345, 77) == 77
	assert fc.get(12345) or { u32(0) } == 77
	fc.free()
	unsafe {
		free(fc)
	}

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn worker_w54_store_race(mut st, base_atom, u, w, mut wg)
	}
	wg.wait()

	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
}

fn worker_w55_lazy_maps_race(mut st checker.TypeStore, base_atom mem.AtomId, wid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. 40 {
		atom := mem.AtomId(u32(base_atom) + u32(i % 8))
		fs := st.get_string_literal_type_atom(atom, true)
		assert st.known_tp_var_mask_with_flags(fs, st.flags(fs)) == 5
		fn_num := st.get_number_literal_type(f64(i % 8), true)
		assert st.known_tp_var_mask_with_flags(fn_num, st.flags(fn_num)) == 5
		bi := st.get_big_int_literal_type(scanner.PseudoBigInt{
			base10_value: '${i % 8}'
		}, false)
		assert bi != mem.nil_type_id
		ix := st.get_index_type_raw(st.string_type, checker.IndexFlags(i % 3))
		assert ix != mem.nil_type_id
		ia := st.get_indexed_access_type_raw(st.string_type, st.number_type, checker.acc_expression_position)
		assert ia != mem.nil_type_id
		sm := st.get_string_mapping_type_raw(.uppercase, st.string_type)
		assert sm != mem.nil_type_id
		sub := st.get_substitution_type_raw(st.string_type, st.any_type)
		assert sub != mem.nil_type_id

		// Generic signature skips compute_fn_tp_bits_slow cleanly
		sig_gen := st.alloc_signature_with_pred(checker.SignatureData{
			kind:              .call
			type_params_len:   1
			resolved_ret_type: st.boolean_type
		}, (i & 1) == 0, checker.TypePredicate{
			kind:        .this
			target_type: st.string_type
		})
		ft := st.get_or_create_function_type(sig_gen, checker.of_anonymous)
		assert st.get_tp_var_bits(ft) == 0
		if (i & 1) == 0 {
			p := st.sig_predicate(sig_gen)
			assert p.target_type == st.string_type
		} else {
			assert st.sig_predicate(sig_gen).target_type == mem.nil_type_id
		}
		_ = wid
	}
}

fn test_w55_lazy_cold_maps_generic_fn_and_fspc_spill() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	base_atom := atoms.intern('w55_lit_0')
	for i in 1 .. 8 {
		atoms.intern('w55_lit_${i}')
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)

	// Reclaim & free while lazy maps are still nil (zero crash / zero leak)
	st.reclaim_retired()

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn worker_w55_lazy_maps_race(mut st, base_atom, w, mut wg)
	}
	wg.wait()

	// Test FastSharedPairCache insert_or_get + spill with k==0-first order
	mut fc := checker.new_fast_shared_pair_cache(8)
	for k in u64(2) .. u64(30) {
		got := fc.insert_or_get(k, u32(k + 500))
		if v := fc.get(k) {
			assert v == got
		}
	}
	fc.free()
	unsafe {
		free(fc)
	}

	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
}

fn worker_w56_batched_overflow_race(mut st checker.TypeStore, atoms []mem.AtomId, wid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. 40 {
		mut sparams := [2]checker.SignatureParam{}
		sparams[0] = checker.SignatureParam{
			name_atom:  atoms[0]
			param_type: st.string_type
		}
		sparams[1] = checker.SignatureParam{
			name_atom:  atoms[1]
			param_type: st.number_type
		}
		p_start, _ := st.sig_params.alloc_slice_raw(&sparams[0], 2)
		sig := st.alloc_signature(checker.SignatureData{
			kind:              .call
			params_start:      p_start
			params_len:        2
			resolved_ret_type: st.boolean_type
		})
		ft0 := st.get_or_create_function_type(sig, checker.of_anonymous)
		ft1 := st.get_or_create_function_type(sig, checker.of_anonymous | checker.of_instantiated)
		assert ft0 != mem.nil_type_id && ft1 != mem.nil_type_id && ft0 != ft1
		assert st.get_tp_var_bits(ft0) == 5
		assert st.get_tp_var_bits(ft1) == 5

		m := st.create_simple_type_mapper(st.string_type, st.number_type)
		assert m != checker.nil_mapper_id

		obj := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		mut p_arr := [2]checker.PropertyInfo{}
		p_arr[0] = checker.make_simple_prop(atoms[wid % atoms.len], checker.GlobalSymbolId(2000 + i),
			st.string_type, 0, 1, u32(i + 1))
		p_arr[1] = checker.make_simple_prop(atoms[(wid + 1) % atoms.len], checker.GlobalSymbolId(3000 + i),
			st.number_type, 0, 1, u32(i + 2))
		rm := unsafe {
			st.publish_members_raw(obj, &p_arr[0], 2, &mem.SignatureId(nil), 0, &mem.SignatureId(nil),
				0, &checker.IndexInfo(nil), 0)
		}
		found := st.find_property_in_members(rm, atoms[wid % atoms.len]) or {
			checker.PropertyInfo{}
		}
		assert found.prop_type == st.string_type
		assert st.find_property_index_in_members(rm, atoms[(wid + 1) % atoms.len]) == 1
	}
}

fn test_w56_batched_slabs_more_than_32_threads_and_fn_shift_race() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	mut prop_atoms := []mem.AtomId{cap: 8}
	for i in 0 .. 8 {
		prop_atoms << atoms.intern('w56_p_${i}')
	}
	defer {
		unsafe {
			prop_atoms.free()
		}
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)

	// Spawn 40 concurrent workers (>32 max_slab_tls_lanes) to test both TLS lanes and fallback path
	mut wg := sync.new_waitgroup()
	wg.add(40)
	for w in 0 .. 40 {
		spawn worker_w56_batched_overflow_race(mut st, prop_atoms, w, mut wg)
	}
	wg.wait()

	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
}

fn test_w56_find_property_and_sig_concrete_params() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	mut patoms := []mem.AtomId{cap: 12}
	for i in 0 .. 12 {
		patoms << atoms.intern('w56_f_${i}')
	}
	defer {
		unsafe {
			patoms.free()
		}
	}
	mut st := checker.new_type_store_sized(false, atoms, 8192)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}

	assert st.is_sig_concrete_type(mem.nil_type_id)
	assert st.is_sig_concrete_type(st.string_type)
	assert !st.is_sig_concrete_type(st.error_type)
	assert !st.is_sig_concrete_type(st.resolving_type)
	iface := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .interface
	})
	assert !st.is_sig_concrete_type(iface)

	// <= 8 concrete params sets sig_bit_no_free_tv, > 8 leaves it clear
	mut p_arr := [9]checker.SignatureParam{}
	for i in 0 .. 9 {
		p_arr[i] = checker.SignatureParam{
			name_atom:  patoms[0]
			param_type: st.number_type
		}
	}
	p8, _ := st.sig_params.alloc_slice_raw(&p_arr[0], 8)
	sig8 := st.alloc_signature(checker.SignatureData{
		kind:              .call
		params_start:      p8
		params_len:        8
		resolved_ret_type: st.string_type
	})
	assert (st.get_sig(sig8).sig_bits & checker.sig_bit_no_free_tv) != 0

	p9, _ := st.sig_params.alloc_slice_raw(&p_arr[0], 9)
	sig9 := st.alloc_signature(checker.SignatureData{
		kind:              .call
		params_start:      p9
		params_len:        9
		resolved_ret_type: st.string_type
	})
	assert (st.get_sig(sig9).sig_bits & checker.sig_bit_no_free_tv) == 0

	// Direct property lookup across 0..5 properties and start==0 boundary
	assert st.find_property(0, 0, patoms[0]) == none
	assert st.find_property(0, 2, patoms[0]) == none
	obj := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	mut props := [5]checker.PropertyInfo{}
	for i in 0 .. 5 {
		props[i] = checker.make_simple_prop(patoms[i], checker.GlobalSymbolId(4000 + i),
			st.string_type, 0, 1, u32(i + 1))
	}
	rm := unsafe {
		st.publish_members_raw(obj, &props[0], 5, &mem.SignatureId(nil), 0, &mem.SignatureId(nil),
			0, &checker.IndexInfo(nil), 0)
	}
	assert st.find_property_index_in_members(rm, patoms[4]) == 4
	assert st.find_property_index_in_members(rm, patoms[9]) == -1
	fp := st.find_property_in_members(rm, patoms[3]) or { checker.PropertyInfo{} }
	assert fp.name_atom == patoms[3]
	assert st.find_property_in_members(rm, patoms[9]) == none
}

fn test_w57_alloc_members_complex_and_rightsized_inst_caches() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	p_a := atoms.intern('w57_a')
	p_b := atoms.intern('w57_b')

	// Small store vs large store right-sized inst caches
	mut st_small := checker.new_type_store_sized(true, atoms, 10_000)
	assert st_small.shared_inst_cache.alloc_bytes() == u64(16384) * 16
	assert st_small.shared_sig_inst_cache.alloc_bytes() == u64(8192) * 16
	st_small.free()
	unsafe {
		free(st_small)
	}

	mut st := checker.new_type_store_sized(true, atoms, 700_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	assert st.shared_inst_cache.alloc_bytes() == u64(32_768) * 16
	assert st.shared_sig_inst_cache.alloc_bytes() == u64(262_144) * 16

	sig_call := st.alloc_signature(checker.SignatureData{
		kind:              .call
		resolved_ret_type: st.string_type
	})
	sig_ctor := st.alloc_signature(checker.SignatureData{
		kind:              .construct
		resolved_ret_type: st.number_type
	})
	mut props := [2]checker.PropertyInfo{}
	props[0] = checker.make_simple_prop(p_a, checker.GlobalSymbolId(5001), st.string_type,
		0, 1, 1)
	props[1] = checker.make_simple_prop(p_b, checker.GlobalSymbolId(5002), st.number_type,
		0, 1, 2)
	mut calls := [1]mem.SignatureId{init: sig_call}
	mut ctors := [1]mem.SignatureId{init: sig_ctor}
	mut idxs := [2]checker.IndexInfo{}
	idxs[0] = checker.IndexInfo{
		key_type:   st.string_type
		value_type: st.any_type
	}
	idxs[1] = checker.IndexInfo{
		key_type:    st.number_type
		value_type:  st.string_type
		is_readonly: true
	}

	obj := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	rm := unsafe {
		st.publish_members_raw(obj, &props[0], 2, &calls[0], 1, &ctors[0], 1, &idxs[0],
			2)
	}
	assert rm.props_len == 2
	assert rm.call_sigs_len == 1
	assert rm.ctor_sigs_len == 1
	assert rm.indices_len == 2
	assert rm.has_string_index && rm.string_index_ty == st.any_type && !rm.string_readonly
	assert rm.has_number_index && rm.number_index_ty == st.string_type && rm.number_readonly
	assert rm.has_required_prop
}
