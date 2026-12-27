module m4_checker_store_w61_test

import src.checker
import src.mem
import sync

fn w61_fspc_worker(mut cache checker.FastSharedPairCache, shared_keys []u64, worker_id int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	// Mix shared-bucket hits (first-phase read-only check) and fresh inserts
	for k in shared_keys {
		v := cache.insert_or_get(k, u32(k * 17))
		if existing := cache.get(k) {
			assert v == existing
		}
	}
	base := u64(worker_id + 1) * 100_000
	for i in 0 .. 128 {
		k := base + u64(i) + 1
		v := cache.insert_or_get(k, u32(k ^ 0x55))
		assert v == u32(k ^ 0x55)
		if stored := cache.get(k) {
			assert stored == v
		}
	}
}

fn test_w61_fast_shared_pair_cache_read_check_and_spill() {
	// Test both nospill (bucket_mask == 0 and multi-bucket) and spill modes
	mut nospill := checker.new_fast_shared_pair_cache_nospill(8)
	for i in u64(1) .. u64(16) {
		_ = nospill.insert_or_get(i, u32(i * 3))
	}
	// Re-inserting existing keys returns canonical values via read-only 4-slot check
	for i in u64(1) .. u64(16) {
		if v := nospill.get(i) {
			assert v == u32(i * 3)
			assert nospill.insert_or_get(i, u32(999_999)) == u32(i * 3)
		}
	}
	nospill.free()
	unsafe {
		free(nospill)
	}

	mut cache := checker.new_fast_shared_pair_cache(64)
	mut shared_keys := []u64{cap: 24}
	for i in u64(1) .. u64(25) {
		shared_keys << i * 13
	}
	for k in shared_keys {
		assert cache.insert_or_get(k, u32(k * 17)) == u32(k * 17)
	}
	// Re-check all stored 4-slot hits + spill bucket hits without mutating canonical winner
	mut stored_hits := 0
	for k in shared_keys {
		if existing := cache.get(k) {
			assert existing == u32(k * 17)
			assert cache.insert_or_get(k, u32(12345)) == u32(k * 17)
			stored_hits++
		}
	}
	assert stored_hits >= 16

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w61_fspc_worker(mut cache, shared_keys, w, mut wg)
	}
	wg.wait()
	cache.free()
	unsafe {
		free(cache)
	}
}

fn w61_slab_worker(mut st checker.TypeStore, mut atoms mem.AtomTable, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	// Cross multiple 64-item TypeData batches via alloc_one -> alloc_slot_batched_slow
	mut ids := []mem.TypeId{cap: 200}
	for i in 0 .. 200 {
		tid := st.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(w * 1000 + i + 1)
		})
		ids << tid
	}
	for i, tid in ids {
		assert st.get(tid).scalar0 == u32(w * 1000 + i + 1)
	}

	// Verify 1-prop alloc_slot_id direct-write path in publish_members_raw & publish_single_prop_member
	for i in 0 .. 16 {
		pa := atoms.intern('w61_p_${w}_${i}')
		p := checker.make_simple_prop(pa, checker.nil_global_symbol_id, st.number_type,
			if i % 2 == 0 { u8(0) } else { checker.prop_flag_optional }, mem.FileId(1),
			mem.NodeId(w * 100 + i + 1))
		t1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm1 := unsafe {
			st.publish_members_raw(t1, &p, 1, nil, 0, nil, 0, nil, 0)
		}
		assert rm1.props_len == 1
		assert rm1.has_required_prop == (i % 2 == 0)

		t2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm2 := unsafe {
			st.alloc_temp_members_for_cycle_raw(&p, 1, nil, 0, nil, 0, nil, 0)
		}
		assert rm2.props_len == 1
		assert rm2.has_required_prop == (i % 2 == 0)
		_ = t2
	}
}

fn test_w61_flatslab_alloc_slot_batched_and_single_prop_direct_write() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 200_000)

		if is_shared {
			assert st.types.lane_batch == 64
			mut wg := sync.new_waitgroup()
			wg.add(4)
			for w in 0 .. 4 {
				spawn w61_slab_worker(mut st, mut atoms, w, mut wg)
			}
			wg.wait()
		} else {
			mut ids := []mem.TypeId{cap: 300}
			for i in 0 .. 300 {
				ids << st.alloc_raw_type(checker.TypeData{
					flags:   checker.tf_object
					kind:    .object
					scalar0: u32(i + 1)
				})
			}
			for i, tid in ids {
				assert st.get(tid).scalar0 == u32(i + 1)
			}
			pa := atoms.intern('w61_local_1p')
			p := checker.make_simple_prop(pa, checker.nil_global_symbol_id, st.string_type,
				u8(0), mem.FileId(1), mem.NodeId(7))
			t := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
			rm := st.publish_members(t, [p], [], [], [])
			assert rm.props_len == 1
			assert rm.has_required_prop
		}

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}
