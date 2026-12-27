module checker_unit_test

import src.checker
import src.mem
import sync

fn test_w53_tiered_store_cache_sizing_contracts() {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// Preserve wave47/checker_test contracts + new tier balances
	mut st_lo := checker.new_type_store_sized(true, atoms, 150_000)
	assert st_lo.shared_dts_node_types_bytes() == u64(131_072) * 16
	assert st_lo.shared_members_cache_bytes() == u64(131_072) * 16
	st_lo.free()

	mut st_med := checker.new_type_store_sized(true, atoms, 250_000)
	assert st_med.shared_dts_node_types_bytes() == u64(262_144) * 16
	assert st_med.shared_members_cache_bytes() == u64(262_144) * 16
	st_med.free()

	mut st_web := checker.new_type_store_sized(true, atoms, 700_000)
	assert st_web.shared_dts_node_types_bytes() == u64(524_288) * 16
	assert st_web.shared_members_cache_bytes() == u64(524_288) * 16
	st_web.free()

	mut st_srv := checker.new_type_store_sized(true, atoms, 1_000_000)
	assert st_srv.shared_dts_node_types_bytes() == u64(524_288) * 16
	assert st_srv.shared_members_cache_bytes() == u64(1_048_576) * 16
	st_srv.free()
}

fn test_w53_fn_type_nested_generic_param_preserves_any_tv_bits() {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 150_000)
	defer {
		st.free()
	}
	u_tp := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	inner_sig := st.signatures.alloc_one(checker.SignatureData{
		type_params_len:   1
		resolved_ret_type: u_tp
	})
	inner_fn_ty := st.get_or_create_function_type(inner_sig, checker.of_anonymous)
	// Outer non-generic signature whose param has a nested generic function type
	p_st := st.sig_params.alloc_one(checker.SignatureParam{
		param_type: inner_fn_ty
	})
	outer_sig := st.signatures.alloc_one(checker.SignatureData{
		params_start:      p_st
		params_len:        1
		resolved_ret_type: st.void_type
	})
	st.set_sig_tp_var_bits(outer_sig, 1) // no outer free tv, but param holds nested generic <U>
	outer_fn_ty := st.get_or_create_function_type(outer_sig, checker.of_anonymous)
	// Must NOT claim no_any_tv (bit 2 & 3 == 4), because inner_fn_ty contains <U>
	assert (st.get_tp_var_bits(outer_fn_ty) & 12) != 4
}

fn w53_worker(mut st checker.TypeStore, sigs &[]mem.SignatureId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. sigs.len {
		sid := unsafe { (*sigs)[i] }
		t := st.get_or_create_function_type(sid, checker.of_anonymous)
		assert t != mem.nil_type_id
		m := st.create_simple_type_mapper(st.string_type, t)
		assert m != checker.nil_mapper_id
	}
}

fn test_w53_concurrent_fn_type_and_simple_mapper_tier() {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 150_000)
	defer {
		st.free()
	}
	mut sigs := []mem.SignatureId{}
	for i in 0 .. 64 {
		sigs << st.signatures.alloc_one(checker.SignatureData{
			resolved_ret_type: if (i & 1) == 0 { st.string_type } else { st.number_type }
		})
	}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for _ in 0 .. 8 {
		spawn w53_worker(mut st, &sigs, mut wg)
	}
	wg.wait()
	unsafe {
		sigs.free()
	}
}
