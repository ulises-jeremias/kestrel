module m4_checker_store_w59_test

import src.checker
import src.mem
import sync

fn make_test_props(mut atoms mem.AtomTable, mut st checker.TypeStore, prefix string, count int, all_optional bool) []checker.PropertyInfo {
	mut props := []checker.PropertyInfo{cap: count}
	for i in 0 .. count {
		pa := atoms.intern('${prefix}_${i}')
		flags := if all_optional || (i % 2 == 1) { checker.prop_flag_optional } else { u8(0) }
		props << checker.make_simple_prop(pa, checker.nil_global_symbol_id, st.number_type,
			flags, mem.FileId(1), mem.NodeId(i + 1))
	}
	return props
}

fn make_test_sig(mut st checker.TypeStore, ret mem.TypeId, node_id u32) mem.SignatureId {
	return mem.SignatureId(st.signatures.alloc_one(checker.SignatureData{
		kind:              .call
		file_id:           mem.FileId(1)
		decl_node:         mem.NodeId(node_id)
		resolved_ret_type: ret
	}))
}

fn test_w59_alloc_members_direct_write_simple_and_complex() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		// 1. Simple props-only (<= 16 props, all optional -> has_required_prop == false)
		t_opt := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		mut props_opt := make_test_props(mut atoms, mut st, 'w59_opt', 6, true)
		rm_opt := st.publish_members(t_opt, props_opt, [], [], [])
		assert rm_opt.props_len == 6
		assert rm_opt.call_sigs_len == 0
		assert rm_opt.ctor_sigs_len == 0
		assert rm_opt.indices_len == 0
		assert !rm_opt.has_required_prop
		assert !rm_opt.has_string_index
		assert !rm_opt.has_number_index
		assert rm_opt.prop_map_packed == 0

		// 2. Simple props-only (> 16 props, mixed required/optional -> has_required_prop == true, bypasses fast_members_cache)
		t_big := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		mut props_big := make_test_props(mut atoms, mut st, 'w59_big', 20, false)
		rm_big := st.publish_members(t_big, props_big, [], [], [])
		assert rm_big.props_len == 20
		assert rm_big.call_sigs_len == 0
		assert rm_big.ctor_sigs_len == 0
		assert rm_big.indices_len == 0
		assert rm_big.has_required_prop
		assert !rm_big.has_string_index
		assert !rm_big.has_number_index
		hit := st.find_property_in_members(rm_big, atoms.intern('w59_big_14')) or {
			panic('missing w59_big_14')
		}
		assert hit.prop_type == st.number_type

		// 3. Complex members (props + call_sigs + ctor_sigs + string & number indices)
		t_cpx := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		mut props_cpx := make_test_props(mut atoms, mut st, 'w59_cpx', 3, false)
		sig_call := make_test_sig(mut st, st.string_type, 101)
		sig_ctor := make_test_sig(mut st, st.number_type, 102)
		calls := [sig_call]
		ctors := [sig_ctor]
		indices := [
			checker.IndexInfo{
				key_type:    st.string_type
				value_type:  st.number_type
				is_readonly: true
				decl_file:   mem.FileId(1)
				decl_node:   mem.NodeId(201)
			},
			checker.IndexInfo{
				key_type:    st.number_type
				value_type:  st.boolean_type
				is_readonly: false
				decl_file:   mem.FileId(1)
				decl_node:   mem.NodeId(202)
			},
		]
		rm_cpx := st.publish_members(t_cpx, props_cpx, calls, ctors, indices)
		assert rm_cpx.props_len == 3
		assert rm_cpx.call_sigs_len == 1
		assert rm_cpx.ctor_sigs_len == 1
		assert rm_cpx.indices_len == 2
		assert rm_cpx.has_required_prop
		assert rm_cpx.has_string_index
		assert rm_cpx.string_index_ty == st.number_type
		assert rm_cpx.string_readonly
		assert rm_cpx.has_number_index
		assert rm_cpx.number_index_ty == st.boolean_type
		assert !rm_cpx.number_readonly

		unsafe {
			props_opt.free()
			props_big.free()
			props_cpx.free()
		}
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_w59_fast_members_cache_gate_and_dedup() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 100_000)

	// <= 16 props: fast_members_cache + shared_members_set dedup
	mut props_small := make_test_props(mut atoms, mut st, 'w59_dedup_sm', 6, false)
	rm_sm1 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_small[0], u32(props_small.len), nil,
			0, nil, 0, nil, 0)
	}
	rm_sm2 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_small[0], u32(props_small.len), nil,
			0, nil, 0, nil, 0)
	}
	assert rm_sm1 == rm_sm2

	// > 16 props: skips fast_members_cache but still deduplicates via shared_members_set
	mut props_big := make_test_props(mut atoms, mut st, 'w59_dedup_bg', 20, false)
	rm_bg1 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_big[0], u32(props_big.len), nil, 0,
			nil, 0, nil, 0)
	}
	rm_bg2 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_big[0], u32(props_big.len), nil, 0,
			nil, 0, nil, 0)
	}
	assert rm_bg1 == rm_bg2

	// > 2 call sigs: skips fast_members_cache, deduplicates via shared_members_set
	calls3 := [
		make_test_sig(mut st, st.string_type, 301),
		make_test_sig(mut st, st.number_type, 302),
		make_test_sig(mut st, st.boolean_type, 303),
	]
	rm_c1 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_small[0], 2, &calls3[0], u32(calls3.len),
			nil, 0, nil, 0)
	}
	rm_c2 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_small[0], 2, &calls3[0], u32(calls3.len),
			nil, 0, nil, 0)
	}
	assert rm_c1 == rm_c2

	// indices_len > 0: skips fast_members_cache, deduplicates via shared_members_set
	idxs := [
		checker.IndexInfo{
			key_type:   st.string_type
			value_type: st.number_type
			decl_file:  mem.FileId(1)
			decl_node:  mem.NodeId(401)
		},
	]
	rm_i1 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_small[0], 2, nil, 0, nil, 0, &idxs[0],
			u32(idxs.len))
	}
	rm_i2 := unsafe {
		st.alloc_temp_members_for_cycle_raw(&props_small[0], 2, nil, 0, nil, 0, &idxs[0],
			u32(idxs.len))
	}
	assert rm_i1 == rm_i2
	assert rm_i1.has_string_index

	unsafe {
		props_small.free()
		props_big.free()
	}
	st.free()
	unsafe {
		free(st)
	}
	atoms.free()
}

fn w59_members_worker(mut st checker.TypeStore, tid_small mem.TypeId, tid_big mem.TypeId, tid_cpx mem.TypeId, shared_props &checker.PropertyInfo, big_props &checker.PropertyInfo, cpx_sig mem.SignatureId, cpx_idx &checker.IndexInfo, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	// Concurrent publish on shared target types
	rm_sm := unsafe {
		st.publish_members_raw(tid_small, shared_props, 6, nil, 0, nil, 0, nil, 0)
	}
	assert rm_sm.props_len == 6
	rm_bg := unsafe {
		st.publish_members_raw(tid_big, big_props, 20, nil, 0, nil, 0, nil, 0)
	}
	assert rm_bg.props_len == 20
	rm_cpx := unsafe {
		st.publish_members_raw(tid_cpx, shared_props, 3, &cpx_sig, 1, nil, 0, cpx_idx,
			1)
	}
	assert rm_cpx.has_string_index

	// Concurrent cycle-member dedup (small + big + complex)
	for iter in 0 .. 16 {
		_ = unsafe {
			st.alloc_temp_members_for_cycle_raw(shared_props, 6, nil, 0, nil, 0, nil,
				0)
		}
		_ = unsafe {
			st.alloc_temp_members_for_cycle_raw(big_props, 20, nil, 0, nil, 0, nil, 0)
		}
		t_local := st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(w * 100 + iter + 1)
		})
		rm_loc := unsafe {
			st.publish_members_raw(t_local, big_props, 20, nil, 0, nil, 0, nil, 0)
		}
		assert rm_loc.props_len == 20
	}
}

fn test_w59_alloc_members_and_fspc_concurrent_race() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 100_000)

	mut small_props := make_test_props(mut atoms, mut st, 'w59_race_sm', 6, false)
	mut big_props := make_test_props(mut atoms, mut st, 'w59_race_bg', 20, false)
	cpx_sig := make_test_sig(mut st, st.string_type, 501)
	cpx_idx := checker.IndexInfo{
		key_type:   st.string_type
		value_type: st.number_type
		decl_file:  mem.FileId(1)
		decl_node:  mem.NodeId(502)
	}
	t_sm := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	t_bg := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	t_cpx := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w59_members_worker(mut st, t_sm, t_bg, t_cpx, unsafe { &small_props[0] },
			unsafe { &big_props[0] }, cpx_sig, &cpx_idx, w, mut wg)
	}
	wg.wait()

	rm_sm_final := st.get_members(t_sm) or { panic('missing t_sm members') }
	rm_bg_final := st.get_members(t_bg) or { panic('missing t_bg members') }
	rm_cpx_final := st.get_members(t_cpx) or { panic('missing t_cpx members') }
	assert rm_sm_final.props_len == 6
	assert rm_bg_final.props_len == 20
	assert rm_cpx_final.indices_len == 1

	unsafe {
		small_props.free()
		big_props.free()
	}
	st.free()
	unsafe {
		free(st)
	}
	atoms.free()
}
