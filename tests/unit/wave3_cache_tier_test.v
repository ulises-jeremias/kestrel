module wave3_cache_tier_test

import src.checker
import src.mem
import sync

fn w3c_anon_worker(mut st checker.TypeStore, props []checker.PropertyInfo, flags checker.ObjectFlags, out &u32, idx int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut first := mem.TypeId(0)
	for _ in 0 .. 16 {
		tid, _ := unsafe {
			st.get_or_create_anon_obj_raw(flags, &props[0], props.len, &mem.SignatureId(nil),
				0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
		}
		if first == 0 {
			first = tid
		} else {
			assert tid == first
		}
	}
	unsafe {
		out[idx] = u32(first)
	}
}

fn test_w3c_tier_sizing_and_med_lo_rsym_trim() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st_sm := checker.new_type_store_sized(true, atoms, 50_000)
	assert st_sm.shared_sig_inst_cache.alloc_bytes() == u64(8_192) * 16
	assert st_sm.shared_resolved_sym_cache.alloc_bytes() == u64(131_072) * 16
	assert st_sm.shared_anon_obj_cache.alloc_bytes() == u64(16_384) * 16
	st_sm.free()
	unsafe {
		free(st_sm)
	}

	mut st_med_lo := checker.new_type_store_sized(true, atoms, 130_000)
	assert st_med_lo.shared_sig_inst_cache.alloc_bytes() == u64(32_768) * 16
	assert st_med_lo.shared_resolved_sym_cache.alloc_bytes() == u64(131_072) * 16
	assert st_med_lo.shared_anon_obj_cache.alloc_bytes() == u64(16_384) * 16
	st_med_lo.free()
	unsafe {
		free(st_med_lo)
	}

	mut st_med := checker.new_type_store_sized(true, atoms, 250_000)
	assert st_med.shared_sig_inst_cache.alloc_bytes() == u64(65_536) * 16
	assert st_med.shared_resolved_sym_cache.alloc_bytes() == u64(262_144) * 16
	assert st_med.shared_anon_obj_cache.alloc_bytes() == u64(65_536) * 16
	st_med.free()
	unsafe {
		free(st_med)
	}

	mut st_large := checker.new_type_store_sized(true, atoms, 700_000)
	assert st_large.shared_sig_inst_cache.alloc_bytes() == u64(262_144) * 16
	assert st_large.shared_anon_obj_cache.alloc_bytes() == u64(131_072) * 16
	st_large.free()
	unsafe {
		free(st_large)
	}
}

fn test_w3c_shared_anon_obj_cache_dedup_and_flags_isolation() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	a_id := atoms.intern('a')
	b_id := atoms.intern('b')
	props := [
		checker.PropertyInfo{
			name_atom: a_id
			prop_type: st.string_type
		},
		checker.PropertyInfo{
			name_atom: b_id
			prop_type: st.number_type
		},
	]
	reg_flags := checker.of_anonymous | checker.of_members_resolved
	fresh_flags := reg_flags | checker.of_fresh_literal

	mut outs := [4]u32{}
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w3c_anon_worker(mut st, props, reg_flags, &outs[0], w, mut wg)
	}
	wg.wait()
	for w in 1 .. 4 {
		assert outs[w] == outs[0]
	}

	// Distinct object_flags (of_fresh_literal vs regular) MUST NOT collide.
	fresh_tid, created_fresh := unsafe {
		st.get_or_create_anon_obj_raw(fresh_flags, &props[0], props.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	assert created_fresh
	assert u32(fresh_tid) != outs[0]
	fresh_tid2, created_fresh2 := unsafe {
		st.get_or_create_anon_obj_raw(fresh_flags, &props[0], props.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	assert !created_fresh2
	assert fresh_tid2 == fresh_tid

	// props_len > 24 now also deduplicates in shared_anon_obj_cache (canonical TypeId
	// and canonical members_id) once multi-union object distribution is bounded.
	mut big_props := []checker.PropertyInfo{cap: 25}
	for i in 0 .. 25 {
		big_props << checker.PropertyInfo{
			name_atom: atoms.intern('p${i}')
			prop_type: st.number_type
		}
	}
	bt1, bc1 := unsafe {
		st.get_or_create_anon_obj_raw(reg_flags, &big_props[0], big_props.len,
			&mem.SignatureId(nil), 0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	bt2, bc2 := unsafe {
		st.get_or_create_anon_obj_raw(reg_flags, &big_props[0], big_props.len,
			&mem.SignatureId(nil), 0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	assert bc1 && !bc2
	assert bt1 == bt2
	assert st.get_members_id(bt1) == st.get_members_id(bt2)
	unsafe {
		big_props.free()
		props.free()
	}

	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
}
