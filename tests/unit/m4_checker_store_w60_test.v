module m4_checker_store_w60_test

import src.checker
import src.mem
import sync

fn make_w60_sig(mut st checker.TypeStore, ret mem.TypeId, node_id u32) mem.SignatureId {
	return mem.SignatureId(st.signatures.alloc_one(checker.SignatureData{
		kind:              .call
		file_id:           mem.FileId(1)
		decl_node:         mem.NodeId(node_id)
		resolved_ret_type: ret
	}))
}

fn make_w60_props(mut atoms mem.AtomTable, mut st checker.TypeStore, prefix string, count int, all_optional bool) []checker.PropertyInfo {
	mut props := []checker.PropertyInfo{cap: count}
	for i in 0 .. count {
		pa := atoms.intern('${prefix}_${i}')
		flags := if all_optional || (i % 2 == 1) { checker.prop_flag_optional } else { u8(0) }
		props << checker.make_simple_prop(pa, checker.nil_global_symbol_id, st.number_type,
			flags, mem.FileId(1), mem.NodeId(i + 1))
	}
	return props
}

fn test_w60_single_call_sig_member_of_single_sig_and_sibling_reuse() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		sig := make_w60_sig(mut st, st.string_type, 10)
		tid_anon := st.get_or_create_function_type(sig, checker.of_anonymous)
		tid_inst := st.get_or_create_function_type(sig, checker.of_anonymous | checker.of_instantiated)
		assert tid_anon != mem.nil_type_id
		assert tid_inst != mem.nil_type_id
		assert tid_anon != tid_inst

		rm_anon := st.get_members(tid_anon) or { panic('missing tid_anon members') }
		assert rm_anon.props_len == 0
		assert rm_anon.call_sigs_len == 1
		assert rm_anon.ctor_sigs_len == 0
		assert rm_anon.indices_len == 0
		assert st.sig_list_at(rm_anon.call_sigs_start) == sig
		if is_shared {
			// Single-signature types bypass fast_members_cache to prevent cache pollution.
			assert st.fast_members_cache.count() == 0
		}

		rm_inst := st.get_members(tid_inst) or { panic('missing tid_inst members') }
		assert rm_inst.call_sigs_len == 1
		assert st.sig_list_at(rm_inst.call_sigs_start) == sig
		if is_shared {
			// Sibling half in fn_types_by_sig reuses the exact ResolvedMembers entry.
			assert rm_inst == rm_anon
			assert st.get_members_id(tid_inst) == st.get_members_id(tid_anon)
		}

		// Non-of_single_signature_type objects deduplicate via sig_members_by_sig without polluting fast_members_cache.
		t1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm1 := st.publish_single_call_sig_member(t1, sig)
		rm2 := st.publish_single_call_sig_member(t2, sig)
		assert rm1.call_sigs_len == 1
		if is_shared {
			assert rm1 == rm2
			assert st.fast_members_cache.count() == 0
		}

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_w60_publish_single_and_small_props_direct_write() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		// 1-prop optional & required
		pa1 := atoms.intern('w60_opt1')
		p_opt := checker.make_simple_prop(pa1, checker.nil_global_symbol_id, st.number_type,
			checker.prop_flag_optional, mem.FileId(1), mem.NodeId(1))
		t_opt := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm_opt := st.publish_single_prop_member(t_opt, p_opt)
		assert rm_opt.props_len == 1
		assert !rm_opt.has_required_prop
		assert rm_opt.call_sigs_len == 0
		assert rm_opt.ctor_sigs_len == 0
		assert rm_opt.indices_len == 0
		assert rm_opt.prop_map_packed == 0

		pa2 := atoms.intern('w60_req1')
		p_req := checker.make_simple_prop(pa2, checker.nil_global_symbol_id, st.string_type,
			u8(0), mem.FileId(1), mem.NodeId(2))
		t_req1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t_req2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm_req1 := st.publish_single_prop_member(t_req1, p_req)
		rm_req2 := st.publish_single_prop_member(t_req2, p_req)
		assert rm_req1.props_len == 1
		assert rm_req1.has_required_prop
		assert rm_req1 == rm_req2

		// Small 2..4 props (mixed & all optional)
		for cnt in [2, 3, 4] {
			mut props := make_w60_props(mut atoms, mut st, 'w60_sm_${cnt}', cnt, cnt == 2)
			ta := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
			tb := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
			rma := unsafe { st.publish_small_props_member(ta, &props[0], u32(cnt)) }
			rmb := unsafe { st.publish_small_props_member(tb, &props[0], u32(cnt)) }
			assert rma.props_len == u32(cnt)
			assert rma.has_required_prop == (cnt != 2)
			assert rma.call_sigs_len == 0
			assert rma.ctor_sigs_len == 0
			assert rma.indices_len == 0
			assert rma.prop_map_packed == 0
			assert rma == rmb
			unsafe {
				props.free()
			}
		}

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn w60_race_worker(mut st checker.TypeStore, sig mem.SignatureId, tid_anon mem.TypeId, tid_inst mem.TypeId, t_raw mem.TypeId, small_props &checker.PropertyInfo, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	rm_a := st.get_members(tid_anon) or { panic('missing tid_anon') }
	rm_i := st.get_members(tid_inst) or { panic('missing tid_inst') }
	assert rm_a.call_sigs_len == 1 && rm_i.call_sigs_len == 1

	rm_r := st.publish_single_call_sig_member(t_raw, sig)
	assert rm_r.call_sigs_len == 1

	for i in 0 .. 16 {
		tl := st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(w * 100 + i + 1)
		})
		rm_s := unsafe { st.publish_small_props_member(tl, small_props, 3) }
		assert rm_s.props_len == 3
		m1 := st.create_simple_type_mapper(st.string_type, st.number_type)
		assert m1 != checker.nil_mapper_id
	}
}

fn test_w60_mapper_cache_sizing_and_concurrent_race() {
	mut atoms := mem.new_atom_table()
	mut st_web := checker.new_type_store_sized(true, atoms, 700_000)
	assert st_web.fast_simple_mapper.alloc_bytes() == u64(524_288) * 16
	assert st_web.fast_array_mapper.alloc_bytes() == u64(262_144) * 16
	st_web.free()
	unsafe {
		free(st_web)
	}

	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	sig := make_w60_sig(mut st, st.number_type, 99)
	tid_anon := st.get_or_create_function_type(sig, checker.of_anonymous)
	tid_inst := st.get_or_create_function_type(sig, checker.of_anonymous | checker.of_instantiated)
	t_raw := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	mut small_props := make_w60_props(mut atoms, mut st, 'w60_race_sm', 3, false)

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w60_race_worker(mut st, sig, tid_anon, tid_inst, t_raw, unsafe { &small_props[0] },
			w, mut wg)
	}
	wg.wait()

	unsafe {
		small_props.free()
	}
	st.free()
	unsafe {
		free(st)
	}
	atoms.free()
}
