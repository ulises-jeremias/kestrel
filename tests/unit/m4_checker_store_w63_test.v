module m4_checker_store_w63_test

import src.checker
import src.mem
import sync

fn w63_fspc_put_hashed_worker(mut cache checker.FastSharedPairCache, shared_keys []u64, worker_id int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for k in shared_keys {
		fh := checker.fast_pair_hash(k)
		// Attempt duplicate insert with a competing value; original canonical value must win.
		cache.put_hashed(k, fh, u32(worker_id + 10_000))
		if existing := cache.get_with_hash(k, fh) {
			assert existing == u32(k * 23 + 7)
		}
	}
	base := u64(worker_id + 1) * 200_000
	for i in 0 .. 192 {
		k := base + u64(i) + 1
		fh := checker.fast_pair_hash(k)
		val := u32(k ^ 0x3c)
		cache.put_hashed(k, fh, val)
		if stored := cache.get_with_hash(k, fh) {
			assert stored == val
		}
		if stored2 := cache.get(k) {
			assert stored2 == val
		}
	}
}

fn test_w63_fspc_get_with_hash_put_hashed_and_concurrency() {
	mut nospill := checker.new_fast_shared_pair_cache_nospill(8)
	for i in u64(1) .. u64(16) {
		fh := checker.fast_pair_hash(i)
		nospill.put_hashed(i, fh, u32(i * 11))
		if got := nospill.get_with_hash(i, fh) {
			assert got == u32(i * 11)
			// Duplicate put_hashed must preserve original value.
			nospill.put_hashed(i, fh, u32(999_999))
			assert nospill.get_with_hash(i, fh) or { 0 } == u32(i * 11)
		}
	}
	nospill.free()
	unsafe {
		free(nospill)
	}

	mut cache := checker.new_fast_shared_pair_cache(64)
	mut shared_keys := []u64{cap: 28}
	for i in u64(1) .. u64(29) {
		shared_keys << i * 17
	}
	for k in shared_keys {
		fh := checker.fast_pair_hash(k)
		cache.put_hashed(k, fh, u32(k * 23 + 7))
	}
	mut hits := 0
	for k in shared_keys {
		fh := checker.fast_pair_hash(k)
		if existing := cache.get_with_hash(k, fh) {
			assert existing == u32(k * 23 + 7)
			cache.put_hashed(k, fh, u32(888_888))
			assert cache.get(k) or { 0 } == existing
			assert cache.insert_or_get(k, u32(777_777)) == existing
			hits++
		}
	}
	assert hits >= 16

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w63_fspc_put_hashed_worker(mut cache, shared_keys, w, mut wg)
	}
	wg.wait()
	cache.free()
	unsafe {
		free(cache)
	}
}

fn w63_prop_map_worker(mut st checker.TypeStore, rm &checker.ResolvedMembers, prop_atoms []mem.AtomId, missing_atom mem.AtomId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for iter in 0 .. 8 {
		for idx, pa in prop_atoms {
			got := st.find_property_in_members(rm, pa) or {
				panic('missing property at ${idx} iter ${iter}')
			}
			assert got.name_atom == pa
			assert got.prop_type == st.number_type
		}
		assert st.find_property_in_members(rm, missing_atom) == none
	}
}

fn test_w63_prop_map_bytes_arena_alignment_lookup_and_concurrency() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)
		base_count := st.prop_map_bytes.count()
		assert base_count == 15

		missing := atoms.intern('w63_missing_prop')
		for prop_n in [28, 64] {
			mut props := []checker.PropertyInfo{cap: prop_n}
			mut prop_atoms := []mem.AtomId{cap: prop_n}
			for i in 0 .. prop_n {
				pa := atoms.intern('w63_pm_${prop_n}_${i}')
				prop_atoms << pa
				props << checker.make_simple_prop(pa, checker.nil_global_symbol_id,
					st.number_type, if i % 3 == 0 {
						u8(0)
					} else {
						checker.prop_flag_optional
					}, mem.FileId(1), mem.NodeId(i + 1))
			}
			t := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
			rm := st.publish_members(t, props, [], [], [])
			assert rm.props_len == u32(prop_n)

			if is_shared {
				mut wg := sync.new_waitgroup()
				wg.add(4)
				for _ in 0 .. 4 {
					spawn w63_prop_map_worker(mut st, rm, prop_atoms, missing, mut wg)
				}
				wg.wait()
			} else {
				for idx, pa in prop_atoms {
					got := st.find_property_in_members(rm, pa) or {
						panic('missing local property ${idx}')
					}
					assert got.name_atom == pa
					assert got.prop_type == st.number_type
				}
				assert st.find_property_in_members(rm, missing) == none
			}
			ptr_val := rm.prop_map_packed & ((u64(1) << 58) - 1)
			assert (ptr_val & u64(0x0f)) == 0
			assert ptr_val > 0
		}

		// Arena slab prop_map_bytes must have grown cleanly without malloc/free leaks.
		assert st.prop_map_bytes.count() > base_count
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_w63_single_probe_reserve_or_get_dedup() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		s_atom := atoms.intern('w63_lit')
		sl1 := st.get_string_literal_type_atom(s_atom, false)
		sl2 := st.get_string_literal_type_atom(s_atom, false)
		sl_fresh := st.get_string_literal_type_atom(s_atom, true)
		assert sl1 == sl2
		assert sl_fresh != sl1
		assert st.get_string_literal_type_atom(s_atom, true) == sl_fresh

		nl1 := st.get_number_literal_type(42.5, false)
		nl2 := st.get_number_literal_type(42.5, false)
		nl_fresh := st.get_number_literal_type(42.5, true)
		assert nl1 == nl2
		assert nl_fresh != nl1
		assert st.get_number_literal_type(42.5, true) == nl_fresh

		sig := mem.SignatureId(st.signatures.alloc_one(checker.SignatureData{
			kind:              .call
			file_id:           mem.FileId(1)
			decl_node:         mem.NodeId(77)
			resolved_ret_type: st.string_type
		}))
		fn1 := st.get_or_create_function_type(sig, checker.of_none)
		fn2 := st.get_or_create_function_type(sig, checker.of_none)
		assert fn1 != mem.nil_type_id
		assert fn1 == fn2

		tp1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tp2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		m1 := st.create_simple_type_mapper(tp1, st.string_type)
		m2 := st.create_simple_type_mapper(tp1, st.string_type)
		m3 := st.create_simple_type_mapper(tp2, st.number_type)
		assert m1 != checker.nil_mapper_id
		assert m1 == m2
		assert m3 != m1

		cm1 := st.combine_type_mappers(m1, m3)
		cm2 := st.combine_type_mappers(m1, m3)
		assert cm1 != checker.nil_mapper_id
		assert cm1 == cm2

		ix1 := st.get_index_type_raw(st.string_type, checker.idx_none)
		ix2 := st.get_index_type_raw(st.string_type, checker.idx_none)
		assert ix1 == ix2

		ia0_a := st.get_indexed_access_type_raw(st.string_type, st.number_type, checker.acc_none)
		ia0_b := st.get_indexed_access_type_raw(st.string_type, st.number_type, checker.acc_none)
		ia_ex_a := st.get_indexed_access_type_raw(st.string_type, st.number_type, checker.acc_expression_position)
		ia_ex_b := st.get_indexed_access_type_raw(st.string_type, st.number_type, checker.acc_expression_position)
		assert ia0_a == ia0_b
		assert ia_ex_a == ia_ex_b
		assert ia0_a != ia_ex_a

		sm1 := st.get_string_mapping_type_raw(.uppercase, st.string_type)
		sm2 := st.get_string_mapping_type_raw(.uppercase, st.string_type)
		assert sm1 == sm2

		sub1 := st.get_substitution_type_raw(st.string_type, st.any_type)
		sub2 := st.get_substitution_type_raw(st.string_type, st.any_type)
		assert sub1 == sub2

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_w63_tiered_cache_sizing_contracts() {
	atoms := mem.new_atom_table()

	mut st_med := checker.new_type_store_sized(true, atoms, 250_000)
	assert st_med.fast_simple_mapper.alloc_bytes() == u64(131_072) * 16
	assert st_med.fast_array_mapper.alloc_bytes() == u64(131_072) * 16
	assert st_med.shared_dts_node_types_bytes() == u64(262_144) * 16
	assert st_med.shared_members_cache_bytes() == u64(262_144) * 16
	st_med.free()
	unsafe {
		free(st_med)
	}

	mut st_big := checker.new_type_store_sized(true, atoms, 750_000)
	assert st_big.types.step_bytes == 524_288
	assert st_big.fast_pair_union_cache_bytes() == u64(262_144) * 16
	assert st_big.fast_merged_mapper.alloc_bytes() == u64(131_072) * 16
	st_big.free()
	unsafe {
		free(st_big)
	}

	mut st_huge := checker.new_type_store_sized(true, atoms, 1_000_000)
	assert st_huge.fast_pair_union_cache_bytes() == u64(524_288) * 16
	assert st_huge.fast_merged_mapper.alloc_bytes() == u64(262_144) * 16
	u := st_huge.get_union_type_pair(st_huge.string_type, st_huge.number_type)
	assert u != mem.nil_type_id
	assert st_huge.get_union_type_pair(st_huge.string_type, st_huge.number_type) == u
	st_huge.free()
	unsafe {
		free(st_huge)
	}

	atoms.free()
}
