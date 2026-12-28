module m4_checker_store_w62_test

import src.checker
import src.mem
import sync

fn w62_fspc_hashed_worker(mut cache checker.FastSharedPairCache, shared_keys []u64, worker_id int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for k in shared_keys {
		fh := checker.fast_pair_hash(k)
		cache.prefetch_write_hashed(fh)
		v := cache.insert_or_get_hashed(k, fh, u32(k * 19 + 1))
		if existing := cache.get(k) {
			assert v == existing
		}
	}
	base := u64(worker_id + 1) * 200_000
	for i in 0 .. 128 {
		k := base + u64(i) + 1
		fh := checker.fast_pair_hash(k)
		cache.prefetch_write_hashed(fh)
		v := cache.insert_or_get_hashed(k, fh, u32(k ^ 0x33))
		assert v == u32(k ^ 0x33)
		if stored := cache.get(k) {
			assert stored == v
		}
	}
}

fn test_w62_fast_shared_pair_cache_hashed_parity_and_concurrency() {
	mut nospill := checker.new_fast_shared_pair_cache_nospill(16)
	for i in u64(1) .. u64(17) {
		fh := checker.fast_pair_hash(i)
		nospill.prefetch_write_hashed(fh)
		v := nospill.insert_or_get_hashed(i, fh, u32(i * 7))
		assert v == u32(i * 7)
		if stored := nospill.get(i) {
			assert stored == v
			assert nospill.insert_or_get(i, u32(999_999)) == v
		}
	}
	nospill.free()
	unsafe {
		free(nospill)
	}

	mut cache := checker.new_fast_shared_pair_cache(64)
	mut shared_keys := []u64{cap: 24}
	for i in u64(1) .. u64(25) {
		shared_keys << i * 17
	}
	for k in shared_keys {
		fh := checker.fast_pair_hash(k)
		assert cache.insert_or_get_hashed(k, fh, u32(k * 19 + 1)) == u32(k * 19 + 1)
	}
	mut hits := 0
	for k in shared_keys {
		if existing := cache.get(k) {
			assert existing == u32(k * 19 + 1)
			fh := checker.fast_pair_hash(k)
			assert cache.insert_or_get_hashed(k, fh, u32(555_555)) == existing
			hits++
		}
	}
	assert hits >= 16

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w62_fspc_hashed_worker(mut cache, shared_keys, w, mut wg)
	}
	wg.wait()
	cache.free()
	unsafe {
		free(cache)
	}
}

fn test_w62_med_simple_mapper_sizing_and_dedup() {
	atoms := mem.new_atom_table()
	mut st_med_lo := checker.new_type_store_sized(true, atoms, 150_000)
	assert st_med_lo.fast_simple_mapper.alloc_bytes() == u64(65_536) * 16
	m_lo := st_med_lo.create_simple_type_mapper(st_med_lo.string_type, st_med_lo.number_type)
	assert m_lo != checker.nil_mapper_id
	assert st_med_lo.create_simple_type_mapper(st_med_lo.string_type, st_med_lo.number_type) == m_lo
	st_med_lo.free()
	unsafe {
		free(st_med_lo)
	}

	mut st_med := checker.new_type_store_sized(true, atoms, 250_000)
	assert st_med.fast_simple_mapper.alloc_bytes() == u64(131_072) * 16
	m1 := st_med.create_simple_type_mapper(st_med.string_type, st_med.boolean_type)
	assert m1 != checker.nil_mapper_id
	assert st_med.create_simple_type_mapper(st_med.string_type, st_med.boolean_type) == m1
	st_med.free()
	unsafe {
		free(st_med)
	}
	atoms.free()
}

fn w62_slice_worker(mut st checker.TypeStore, mut atoms mem.AtomTable, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for count in [1, 2, 3, 4, 8, 16, 120] {
		mut props := []checker.PropertyInfo{cap: count}
		for i in 0 .. count {
			pa := atoms.intern('w62_p_${w}_${count}_${i}')
			props << checker.make_simple_prop(pa, checker.nil_global_symbol_id, st.number_type,
				if i == 0 { u8(0) } else { checker.prop_flag_optional }, mem.FileId(1),
				mem.NodeId(w * 1000 + i + 1))
		}
		t := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm := st.publish_members(t, props, [], [], [])
		assert rm.props_len == u32(count)
		assert rm.has_required_prop
	}
}

fn test_w62_alloc_slice_raw_boundaries() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 200_000)
		if is_shared {
			mut wg := sync.new_waitgroup()
			wg.add(4)
			for w in 0 .. 4 {
				spawn w62_slice_worker(mut st, mut atoms, w, mut wg)
			}
			wg.wait()
		} else {
			mut props := []checker.PropertyInfo{cap: 110}
			for i in 0 .. 110 {
				pa := atoms.intern('w62_loc_${i}')
				props << checker.make_simple_prop(pa, checker.nil_global_symbol_id, st.string_type,
					u8(0), mem.FileId(1), mem.NodeId(i + 1))
			}
			t := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
			rm := st.publish_members(t, props, [], [], [])
			assert rm.props_len == 110
			assert rm.has_required_prop
		}
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}
