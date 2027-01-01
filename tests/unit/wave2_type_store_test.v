module wave2_type_store_test

import src.checker
import src.mem
import sync

fn make_w2c_sig(mut st checker.TypeStore, ret mem.TypeId, node_id u32) mem.SignatureId {
	return mem.SignatureId(st.signatures.alloc_one(checker.SignatureData{
		kind:              .call
		file_id:           mem.FileId(1)
		decl_node:         mem.NodeId(node_id)
		resolved_ret_type: ret
	}))
}

fn w2c_sig_worker(mut st checker.TypeStore, tids []mem.TypeId, sig mem.SignatureId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for tid in tids {
		rm := st.get_members(tid) or { panic('missing single-sig members') }
		assert rm.call_sigs_len == 1
		assert st.sig_list_at(rm.call_sigs_start) == sig
	}
}

fn test_w2c_sig_members_by_sig_canonical_dedup() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		sig := make_w2c_sig(mut st, st.string_type, 11)
		tid_anon := st.get_or_create_function_type(sig, checker.of_anonymous)
		tid_inst := st.get_or_create_function_type(sig, checker.of_anonymous | checker.of_instantiated)
		// Goes through get_or_create_fn_type_ex (not stored in fn_types_by_sig).
		tid_ex := st.get_or_create_function_type(sig, checker.of_none)
		tid_ex_inst := st.get_or_create_function_type(sig, checker.of_instantiated)

		rm_anon := st.get_members(tid_anon) or { panic('missing tid_anon members') }
		members_after_first := st.members.count()
		sig_lists_after_first := st.sig_lists.count()
		rm_inst := st.get_members(tid_inst) or { panic('missing tid_inst members') }
		rm_ex := st.get_members(tid_ex) or { panic('missing tid_ex members') }
		rm_ex_inst := st.get_members(tid_ex_inst) or { panic('missing tid_ex_inst members') }

		assert rm_inst == rm_anon
		assert rm_ex == rm_anon
		assert rm_ex_inst == rm_anon
		assert st.get_members_id(tid_inst) == st.get_members_id(tid_anon)
		assert st.get_members_id(tid_ex) == st.get_members_id(tid_anon)
		assert st.get_members_id(tid_ex_inst) == st.get_members_id(tid_anon)
		assert st.members.count() == members_after_first
		assert st.sig_lists.count() == sig_lists_after_first
		if is_shared {
			assert st.fast_members_cache.count() == 0
		}

		// Concurrent get_members across sibling + ex + raw single-sig types.
		sig2 := make_w2c_sig(mut st, st.number_type, 22)
		mut tids := []mem.TypeId{cap: 12}
		tids << st.get_or_create_function_type(sig2, checker.of_anonymous)
		tids << st.get_or_create_function_type(sig2, checker.of_anonymous | checker.of_instantiated)
		tids << st.get_or_create_function_type(sig2, checker.of_none)
		tids << st.get_or_create_function_type(sig2, checker.of_instantiated)
		for i in 0 .. 8 {
			tids << st.alloc_raw_type(checker.TypeData{
				flags:        checker.tf_object
				object_flags: checker.of_single_signature_type
				kind:         .object
				scalar0:      u32(sig2)
				scalar1:      u32(i + 1)
			})
		}
		if is_shared {
			mut wg := sync.new_waitgroup()
			wg.add(6)
			for _ in 0 .. 6 {
				spawn w2c_sig_worker(mut st, tids, sig2, mut wg)
			}
			wg.wait()
			unsafe {
				free(wg)
			}
		} else {
			for tid in tids {
				_ = st.get_members(tid) or { panic('missing local sig2 members') }
			}
		}
		first_mid := st.get_members_id(tids[0])
		assert first_mid != 0
		for tid in tids {
			assert st.get_members_id(tid) == first_mid
		}
		// Non-of_single_signature_type reuses canonical entry via sig_members_by_sig without polluting fast_members_cache.
		raw_obj := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm_raw := st.publish_single_call_sig_member(raw_obj, sig2)
		assert st.get_members_id(raw_obj) == first_mid
		assert rm_raw.call_sigs_len == 1
		if is_shared {
			assert st.fast_members_cache.count() == 0
		}

		unsafe {
			tids.free()
		}
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_w2c_small_props_dedup_via_fast_members_cache() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 50_000)

	pa := atoms.intern('w2c_a')
	pb := atoms.intern('w2c_b')
	pc := atoms.intern('w2c_c')
	pd := atoms.intern('w2c_d')
	for cnt in [2, 3, 4] {
		mut props := []checker.PropertyInfo{cap: cnt}
		prop_atoms := [pa, pb, pc, pd]
		for i in 0 .. cnt {
			props << checker.make_simple_prop(prop_atoms[i], checker.GlobalSymbolId(i + 1),
				st.string_type, u8(0), mem.FileId(1), mem.NodeId(cnt * 10 + i))
		}
		t1 := st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(cnt * 100 + 1)
		})
		rma := unsafe { st.publish_small_props_member(t1, &props[0], u32(cnt)) }
		mid1 := st.get_members_id(t1)
		members_before := st.members.count()
		props_before := st.props.count()

		t2 := st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(cnt * 100 + 2)
		})
		rmb := unsafe { st.publish_small_props_member(t2, &props[0], u32(cnt)) }
		assert rma == rmb
		assert st.get_members_id(t2) == mid1
		assert st.members.count() == members_before
		assert st.props.count() == props_before

		unsafe {
			props.free()
		}
	}
	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
	atoms.free()
}

struct W2cReserveCtx {
mut:
	calls &u64 = unsafe { nil }
	val   u32
}

fn w2c_reserve_create_cb(raw voidptr) u32 {
	mut ctx := unsafe { &W2cReserveCtx(raw) }
	_ = mem.atomic_fetch_add_rlx_u64(ctx.calls, 1)
	return ctx.val
}

fn w2c_reserve_worker(mut cache checker.FastSharedPairCache, calls_arr &u64, n_keys int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. n_keys {
		k := u64(i + 1)
		h := checker.fast_pair_hash(k)
		mut ctx := W2cReserveCtx{
			calls: unsafe { calls_arr + i }
			val:   u32(k * 13)
		}
		got := cache.reserve_or_get_hashed(k, h, voidptr(&ctx), w2c_reserve_create_cb)
		assert got == u32(k * 13)
		assert (cache.get_with_hash(k, h) or { u32(0) }) == u32(k * 13)
	}
}

fn test_w2c_fspc_reserve_or_get_hashed_runs_once_per_key() {
	// 16 slots = 4 buckets * 5 ways = 20 fast slots for 96 keys => heavy spill + overflow!
	mut cache := checker.new_fast_shared_pair_cache_with_overflow(16)
	n_keys := 96
	mut call_counts := []u64{len: n_keys}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for _ in 0 .. 8 {
		spawn w2c_reserve_worker(mut cache, unsafe { &call_counts[0] }, n_keys, mut wg)
	}
	wg.wait()
	assert cache.count() == u64(n_keys)
	for i in 0 .. n_keys {
		assert call_counts[i] == 1, 'expected exactly 1 create call for key ${i + 1}, got ${call_counts[i]}'
		assert (cache.get(u64(i + 1)) or { u32(0) }) == u32((i + 1) * 13)
	}
	unsafe {
		free(wg)
		call_counts.free()
	}
	cache.reclaim_retired()
	cache.free()
	unsafe {
		free(cache)
	}
}

fn w2c_mapper_worker(mut st checker.TypeStore, tids []mem.TypeId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for round in 0 .. 20 {
		m2 := st.create_type_mapper([tids[0], tids[1]], [tids[2], tids[3]])
		assert m2 != checker.nil_mapper_id
		m3 := st.create_type_mapper([tids[0], tids[1], tids[2]], [tids[3], tids[4], tids[0]])
		assert m3 != checker.nil_mapper_id
		m5 := st.create_type_mapper(tids, [tids[1], tids[2], tids[3], tids[4], tids[0]])
		assert m5 != checker.nil_mapper_id
		_ = round
	}
}

fn test_w2c_create_type_mapper_concurrent_single_alloc() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	mut tids := []mem.TypeId{cap: 5}
	for i in 0 .. 5 {
		tids << st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(700 + i)
		})
	}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for _ in 0 .. 8 {
		spawn w2c_mapper_worker(mut st, tids, mut wg)
	}
	wg.wait()
	assert st.fast_array_mapper.count() == 3
	assert st.mapper_pairs.count() == 2 + 3 + 5
	unsafe {
		free(wg)
		tids.free()
	}
	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
	atoms.free()
}
