module m4_checker_store_w70_test

import src.checker
import src.mem
import sync

fn w70_worker(mut st checker.TypeStore, tids []mem.TypeId, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for round in 0 .. 15 {
		for i in 0 .. tids.len {
			t0 := tids[i]
			t1 := tids[(i + round + 1) % tids.len]
			u1 := st.get_union_type_pair(t0, t1)
			u2 := st.get_union_type_pair(t0, t1)
			assert u1 == u2
			ix1 := st.get_intersection_type_pair(t0, t1)
			ix2 := st.get_intersection_type_pair(t0, t1)
			assert ix1 == ix2
			tr1 := st.create_type_reference(t0, [t1])
			tr2 := st.create_type_reference(t0, [t1])
			assert tr1 == tr2
		}
		// Exercise shared_dts_node_types inline insert_or_get + spill
		k := u64(w + 1) * 10_000 + u64(round + 1)
		_ = st.shared_resolved_sym_cache.insert_or_get(k, u32(k))
		assert (st.shared_resolved_sym_cache.get(k) or { u32(0) }) == u32(k)
	}
}

fn test_w70_is_small_and_med_lo_cache_scaling() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}

	// is_small (size_hint = 80_000) scaled caches
	mut st_sm := checker.new_type_store_sized(true, atoms, 80_000)
	assert st_sm.shared_single_tr_cache.alloc_bytes() == u64(65536) * 16
	assert st_sm.shared_pair_tr_cache.alloc_bytes() == u64(65536) * 16
	assert st_sm.fast_pair_isect_cache_bytes() == u64(32768) * 16
	assert st_sm.fast_simple_mapper.alloc_bytes() == u64(65536) * 16
	assert st_sm.fast_merged_mapper.alloc_bytes() == u64(16384) * 16
	assert st_sm.fast_array_mapper.alloc_bytes() == u64(32768) * 16
	assert st_sm.shared_resolved_sym_cache.alloc_bytes() == u64(131072) * 16
	assert st_sm.shared_dts_node_types_bytes() == u64(131072) * 16
	st_sm.free()
	unsafe {
		free(st_sm)
	}

	// is_med_lo (size_hint = 150_000) scaled caches
	mut st_lo := checker.new_type_store_sized(true, atoms, 150_000)
	assert st_lo.shared_single_tr_cache.alloc_bytes() == u64(65536) * 16
	assert st_lo.shared_pair_tr_cache.alloc_bytes() == u64(65536) * 16
	assert st_lo.fast_pair_union_cache_bytes() == u64(65536) * 16
	assert st_lo.fast_pair_isect_cache_bytes() == u64(65536) * 16
	assert st_lo.fast_merged_mapper.alloc_bytes() == u64(32768) * 16
	assert st_lo.fast_array_mapper.alloc_bytes() == u64(65536) * 16
	assert st_lo.shared_resolved_sym_cache.alloc_bytes() == u64(262144) * 16
	st_lo.free()
	unsafe {
		free(st_lo)
	}
}

fn test_w70_inline_fast_pair_insert_and_pair_interning_race() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	mut st := checker.new_type_store_sized(true, atoms, 80_000)
	mut tids := []mem.TypeId{cap: 12}
	for _ in 0 .. 12 {
		tids << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
	}
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w70_worker(mut st, tids, w, mut wg)
	}
	wg.wait()
	st.reclaim_retired()

	// Exercise spill & overflow directly via put_hashed + insert_or_get_hashed on small 4-slot cache
	mut c4 := checker.new_fast_shared_pair_cache_with_overflow(4)
	for i in u64(1) .. u64(25) {
		fh := checker.fast_pair_hash(i)
		if i % 2 == 0 {
			c4.put_hashed(i, fh, u32(i + 50))
		} else {
			assert c4.insert_or_get_hashed(i, fh, u32(i + 50)) == u32(i + 50)
		}
	}
	for i in u64(1) .. u64(25) {
		assert (c4.get(i) or { u32(0) }) == u32(i + 50)
	}
	assert c4.count() == 24
	c4.free()
	unsafe {
		free(c4)
		tids.free()
		free(wg)
	}
	st.free()
	unsafe {
		free(st)
	}
}
