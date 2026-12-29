module m4_checker_store_w71_test

import src.checker
import src.mem
import sync

fn w71_slab_worker(mut st checker.TypeStore, base_val u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. 1200 {
		_ = st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: base_val + u32(i)
		})
	}
}

fn w71_cache_worker(mut st checker.TypeStore, tids []mem.TypeId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for r in 0 .. 10 {
		for i in 0 .. tids.len {
			t0 := tids[i]
			t1 := tids[(i + r + 1) % tids.len]
			ix0 := st.get_indexed_access_type_raw(t0, t1, 0)
			ix1 := st.get_indexed_access_type_raw(t0, t1, 0)
			assert ix0 == ix1
			ix_ex := st.get_indexed_access_type_raw(t0, t1, 16)
			assert ix_ex != ix0

			u0 := st.get_union_type_pair(t0, t1)
			u1 := st.get_union_type_pair(t0, t1)
			assert u0 == u1

			k := (u64(t0) << 32) | u64(t1)
			v_ev := st.shared_evaluated_mapped.insert_or_get(k, u32(t0))
			assert (st.shared_evaluated_mapped.get(k) or { u32(0) }) == v_ev

			v_th := st.shared_this_types.insert_or_get(u64(t0), u32(t1))
			assert v_th != 0
			assert (st.shared_this_types.get(u64(t0)) or { u32(0) }) == v_th

			v_sm := st.shared_sig_mat_map.insert_or_get(u64(i + 1), u32(i + 100))
			assert v_sm != 0
			assert (st.shared_sig_mat_map.get(u64(i + 1)) or { u32(0) }) == v_sm
		}
		m2a := st.create_type_mapper([tids[0], tids[1]], [tids[2], tids[3]])
		m2b := st.create_type_mapper([tids[0], tids[1]], [tids[2], tids[3]])
		assert m2a == m2b && m2a != checker.nil_mapper_id

		m3a := st.create_type_mapper([tids[0], tids[1], tids[2]], [tids[3], tids[4], tids[0]])
		m3b := st.create_type_mapper([tids[0], tids[1], tids[2]], [tids[3], tids[4], tids[0]])
		assert m3a == m3b && m3a != checker.nil_mapper_id

		m5a := st.create_type_mapper(tids, [tids[1], tids[2], tids[3], tids[4], tids[0]])
		m5b := st.create_type_mapper(tids, [tids[1], tids[2], tids[3], tids[4], tids[0]])
		assert m5a == m5b && m5a != checker.nil_mapper_id
	}
}

fn w71_fspc_spill_worker(mut c checker.FastSharedPairCache, tid_bias u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for round in 0 .. 4 {
		for k in u64(1) .. u64(160) {
			v := u32(k * 7) + tid_bias
			got := if (k & 1) == 0 {
				c.insert_or_get(k, v)
			} else {
				c.insert_or_get_hashed(k, checker.fast_pair_hash(k), v)
			}
			got2 := c.get(k) or { u32(0) }
			assert got2 == got
			assert (got - u32(k * 7)) < 10
		}
		_ = round
	}
}

fn test_w71_flatslab_populate_write_and_types_batch() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}

	mut st_small := checker.new_type_store_sized(true, atoms, 80_000)
	assert !st_small.types.use_populate
	assert st_small.types.populated_bytes == 0
	assert st_small.types.lane_batch == 16
	st_small.free()
	unsafe {
		free(st_small)
	}

	mut st_med := checker.new_type_store_sized(true, atoms, 200_000)
	assert !st_med.types.use_populate
	assert st_med.types.lane_batch == 64
	st_med.free()
	unsafe {
		free(st_med)
	}

	mut st_big := checker.new_type_store_sized(true, atoms, 300_000)
	assert !st_big.types.use_populate
	assert st_big.types.lane_batch == 256
	// Exercise opt-in lock-free MADV_POPULATE_WRITE advancement under concurrency
	if st_big.types.no_mprotect {
		st_big.types.populated_bytes = 65536
		st_big.types.use_populate = true
		st_big.type_lists.populated_bytes = 65536
		st_big.type_lists.use_populate = true
	}

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w71_slab_worker(mut st_big, u32(w * 10_000), mut wg)
	}
	wg.wait()

	if st_big.types.no_mprotect {
		assert st_big.types.populated_bytes >= 262144
		assert st_big.types.populated_bytes % 262144 == 0
	}

	mut big_slice := []u32{len: 20_000, init: u32(index + 1)}
	ls, ln := st_big.type_lists.alloc_slice(big_slice)
	assert ls > 0 && ln == 20_000
	if st_big.type_lists.no_mprotect {
		assert st_big.type_lists.populated_bytes >= 262144
	}

	st_big.free()
	unsafe {
		free(st_big)
	}
}

fn test_w71_lockfree_caches_array_mapper_and_union2() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}

	mut st := checker.new_type_store_sized(true, atoms, 150_000)
	mut tids := []mem.TypeId{cap: 5}
	for i in 0 .. 5 {
		tids << mem.TypeId(st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(500 + i)
		}))
	}

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for _ in 0 .. 4 {
		spawn w71_cache_worker(mut st, tids, mut wg)
	}
	wg.wait()

	assert st.shared_indexed_access.count() >= 5
	assert st.shared_evaluated_mapped.count() >= 5
	assert st.shared_this_types.count() == 5
	assert st.shared_sig_mat_map.count() == 5
	assert st.fast_array_mapper.count() >= 3

	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
}

fn test_w71_inline_insert_or_get_concurrent_spill_and_overflow() {
	mut fc := checker.new_fast_shared_pair_cache_with_overflow(64)
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w71_fspc_spill_worker(mut fc, u32(w + 1), mut wg)
	}
	wg.wait()

	assert fc.count() == 159
	for k in u64(1) .. u64(160) {
		v := fc.get(k) or { u32(0) }
		assert (v - u32(k * 7)) >= 1 && (v - u32(k * 7)) <= 4
	}
	fc.reclaim_retired()
	fc.free()
	unsafe {
		free(fc)
	}
}
