module main

import src.checker
import src.mem

fn test_thp_guard_parsing_and_policy() {
	assert checker.thp_parse_selected_mode('always [madvise] never\n') == 'madvise'
	assert checker.thp_parse_selected_mode('[always] madvise never\n') == 'always'
	assert checker.thp_parse_selected_mode('always madvise [never]\n') == 'never'
	assert checker.thp_parse_selected_mode('always madvise never') == ''
	assert checker.thp_parse_selected_mode('[unclosed') == ''
	assert checker.thp_parse_selected_mode('unopened]') == ''

	buddy := 'Node 0, zone      DMA      0      1      0      0      1      1      1      1      0      1      2\n' +
		'Node 0, zone   Normal 616681 607866 455781 337376 229283 129647  50350  16747   2527    477     10\n' +
		'Node 1, zone   Normal      5      0      0      0      0      0      0      0      0      0      0\n'
	got := checker.thp_parse_buddyinfo_free_huge_bytes(buddy) or {
		panic('expected valid buddyinfo total')
	}
	assert got == u64((478 * 2 + 12 * 4) << 20)
	assert checker.thp_parse_buddyinfo_free_huge_bytes('') == none
	assert checker.thp_parse_buddyinfo_free_huge_bytes('Node 0, zone Normal 10 20 30\n') == none
	assert checker.thp_parse_buddyinfo_free_huge_bytes('Node 0, zone Normal 0 0 0 0 0 0 0 0 0 bad 0\n') == none

	limit := u64(64 * 1024 * 1024)
	req := u64(2 * 1024 * 1024)
	for en in ['always', 'madvise', 'never'] {
		for df in ['always', 'defer', 'defer+madvise', 'madvise', 'never'] {
			en_t := 'a [${en}] b\n'
			df_t := 'a [${df}] b\n'
			waits := en != 'never' && df != 'defer' && df != 'never'
			expect_low := en != 'never' && !waits
			expect_high := en != 'never'
			assert checker.thp_policy_allows_hugepage(en_t, df_t, '', limit + req - 1,
				req) == expect_low
			assert checker.thp_policy_allows_hugepage(en_t, df_t, '', limit + req, req) == expect_high
			assert checker.thp_policy_allows_hugepage(en_t, df_t, '-1\n', limit + req,
				req) == expect_high
			assert checker.thp_policy_allows_hugepage(en_t, df_t, '11\n', limit + req,
				req) == expect_high
			assert !checker.thp_policy_allows_hugepage(en_t, df_t, '9\n', limit + req,
				req)
			assert !checker.thp_policy_allows_hugepage(en_t, df_t, '0\n', limit + req,
				req)
		}
	}
	// Overflow safety: free_bytes = max_u64 passes cleanly, req == free_bytes fails cleanly.
	assert checker.thp_policy_allows_hugepage('always [madvise] never\n', 'always [madvise] never\n',
		'', max_u64, req)
	assert !checker.thp_policy_allows_hugepage('always [madvise] never\n', 'always [madvise] never\n',
		'', limit, limit)

	// Smoke-test live guard reader (result depends on host THP/buddyinfo state).
	_ = checker.thp_guard_allows_hugepage(req)
}

fn test_fast_shared_pair_cache_5way_spill_and_sentinel_overflow() {
	// pow2_slots = 8 => 2 buckets * 5 ways = 10 fast slots inside 128 bytes (2 * 64B cache lines).
	mut cache := checker.new_fast_shared_pair_cache(8)
	assert cache.alloc_bytes() == u64(8) * 16
	mut b0_keys := []u64{}
	mut k := u64(2)
	for b0_keys.len < 7 {
		if (checker.fast_pair_hash(k) & 1) == 0 {
			b0_keys << k
		}
		k++
	}
	// First 5 fill bucket 0; keys 5 and 6 spill into bucket 1 without dropping or allocating overflow.
	for i, key in b0_keys {
		val := if i == 0 { u32(0) } else if i == 4 { u32(0xFFFF_FFFC) } else { u32(i + 100) }
		assert cache.insert_or_get(key, val) == val
	}
	assert cache.count() == 7
	assert cache.alloc_bytes() == u64(128)
	for i, key in b0_keys {
		expected := if i == 0 { u32(0) } else if i == 4 { u32(0xFFFF_FFFC) } else { u32(i + 100) }
		assert cache.get(key) or { panic('missing key ${i}') } == expected
		h := checker.fast_pair_hash(key)
		assert cache.get_with_hash(key, h) or { panic('missing hashed key ${i}') } == expected
		mut out_h := u64(0)
		assert cache.get_and_hash(key, mut &out_h) or { panic('missing get_and_hash ${i}') } == expected
		assert out_h == h
		// Re-insert returns original winner.
		assert cache.insert_or_get(key, u32(7777)) == expected
	}
	unsafe {
		b0_keys.free()
	}
	cache.free()
	unsafe {
		free(cache)
	}

	// Verify val == 0 works in nospill mode (never treated as empty/publishing sentinel).
	mut ns := checker.new_fast_shared_pair_cache_nospill(4)
	assert ns.insert_or_get(10, 0) == 0
	assert ns.insert_or_get(11, u32(0xFFFF_FFFC)) == u32(0xFFFF_FFFC)
	assert ns.get(10) or { panic('missing zero val') } == 0
	assert ns.get(11) or { panic('missing max fast val') } == u32(0xFFFF_FFFC)
	assert ns.count() == 2
	ns.free()
	unsafe {
		free(ns)
	}

	// Verify sentinel/overflow values (>= 0xFFFF_FFFD) fall back safely to SharedPairMap
	// even when primary bucket still has empty slots (k == 0).
	mut ov := checker.new_fast_shared_pair_cache(64)
	assert ov.insert_or_get(101, u32(0xFFFF_FFFD)) == u32(0xFFFF_FFFD)
	assert ov.insert_or_get(102, u32(0xFFFF_FFFE)) == u32(0xFFFF_FFFE)
	assert ov.insert_or_get(103, u32(0xFFFF_FFFF)) == u32(0xFFFF_FFFF)
	assert ov.insert_or_get(104, u32(0)) == u32(0)
	h105 := checker.fast_pair_hash(105)
	ov.put_hashed(105, h105, u32(0xFFFF_FFFE))
	assert ov.get(101) or { panic('missing 0xFFFF_FFFD') } == u32(0xFFFF_FFFD)
	assert ov.get(102) or { panic('missing 0xFFFF_FFFE') } == u32(0xFFFF_FFFE)
	assert ov.get(103) or { panic('missing 0xFFFF_FFFF') } == u32(0xFFFF_FFFF)
	assert ov.get(104) or { panic('missing 0') } == u32(0)
	assert ov.get_with_hash(105, h105) or { panic('missing put_hashed overflow') } == u32(0xFFFF_FFFE)
	assert ov.get(99999) == none
	// Existing overflow winner must beat subsequent insert_or_get with a normal value.
	assert ov.insert_or_get(102, u32(42)) == u32(0xFFFF_FFFE)
	assert ov.count() == 5
	ov.free()
	unsafe {
		free(ov)
	}
}

fn conc_fspc_worker(mut cache checker.FastSharedPairCache, wid u32, n_keys int) []u32 {
	mut out := []u32{len: n_keys}
	for i in 0 .. n_keys {
		k := u64(i + 1)
		proposed := if i % 17 == 0 {
			u32(0)
		} else if i % 31 == 0 {
			u32(0xFFFF_FFFD + (u32(i) % 3))
		} else {
			(wid << 20) | u32(i + 1)
		}
		h := checker.fast_pair_hash(k)
		w := if (i & 1) == 0 {
			cache.insert_or_get(k, proposed)
		} else {
			cache.insert_or_get_hashed(k, h, proposed)
		}
		out[i] = w
		if g := cache.get_with_hash(k, h) {
			assert g == w
		} else {
			panic('concurrent missing key ${k}')
		}
	}
	return out
}

fn test_fast_shared_pair_cache_concurrent_5way_and_overflow() {
	// 64 slots = 16 buckets * 5 ways = 80 fast slots for 256 keys => heavy 5-way, spill, and overflow!
	mut cache := checker.new_fast_shared_pair_cache_with_overflow(64)
	n_keys := 256
	n_threads := 8
	mut threads := []thread []u32{cap: n_threads}
	for wi in 0 .. n_threads {
		threads << spawn conc_fspc_worker(mut cache, u32(wi + 1), n_keys)
	}
	mut results := [][]u32{cap: n_threads}
	for th in threads {
		results << th.wait()
	}
	assert cache.count() == u64(n_keys)
	for i in 0 .. n_keys {
		w0 := results[0][i]
		for wi in 1 .. n_threads {
			assert results[wi][i] == w0
		}
		if i % 17 == 0 {
			assert w0 == 0
		} else if i % 31 == 0 {
			assert w0 == u32(0xFFFF_FFFD + (u32(i) % 3))
		}
		assert cache.get(u64(i + 1)) or { panic('final missing key ${i + 1}') } == w0
	}
	for i in 0 .. n_threads {
		unsafe {
			results[i].free()
		}
	}
	unsafe {
		results.free()
		threads.free()
	}
	cache.free()
	unsafe {
		free(cache)
	}
}

fn test_type_list_matches_simd_lengths_0_to_20() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(false, atoms, 16_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
	assert st.type_list_matches_ptr(0, unsafe { nil }, 0)
	assert !st.type_list_matches_ptr(0, unsafe { nil }, 1)
	assert !st.type_list_matches(0, []mem.TypeId{})

	for n in 0 .. 21 {
		mut raw_vals := []u32{len: n}
		mut items := []mem.TypeId{len: n}
		for i in 0 .. n {
			v := u32(100 + i * 7 + n)
			raw_vals[i] = v
			items[i] = mem.TypeId(v)
		}
		start := if n == 0 {
			u32(1)
		} else {
			s, _ := st.type_lists.alloc_slice(raw_vals)
			s
		}
		assert st.type_list_matches(start, items)
		ptr := if n > 0 { unsafe { &items[0] } } else { unsafe { &mem.TypeId(nil) } }
		assert st.type_list_matches_ptr(start, ptr, n)

		for bad_pos in 0 .. n {
			mut bad := items.clone()
			bad[bad_pos] = mem.TypeId(u32(bad[bad_pos]) ^ u32(0x100))
			assert !st.type_list_matches(start, bad)
			assert !st.type_list_matches_ptr(start, unsafe { &bad[0] }, n)
			unsafe {
				bad.free()
			}
		}
		unsafe {
			raw_vals.free()
			items.free()
		}
	}
}

fn test_shared_cache_arena_tiers_right_sized() {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st_large := checker.new_type_store_sized(true, atoms, 700_000)
	assert st_large.fast_simple_mapper.alloc_bytes() == u64(524_288) * 16
	assert st_large.fast_array_mapper.alloc_bytes() == u64(262_144) * 16
	assert st_large.shared_dts_node_types_bytes() == u64(524_288) * 16
	st_large.free()
	unsafe {
		free(st_large)
	}

	mut st_xl := checker.new_type_store_sized(true, atoms, 979_000)
	assert st_xl.fast_simple_mapper.alloc_bytes() == u64(524_288) * 16
	assert st_xl.fast_array_mapper.alloc_bytes() == u64(1_048_576) * 16
	assert st_xl.shared_resolved_sym_cache.alloc_bytes() == u64(262_144) * 16
	assert st_xl.shared_dts_node_types_bytes() == u64(262_144) * 16
	assert st_xl.shared_sig_inst_cache.alloc_bytes() == u64(524_288) * 16
	assert st_xl.fast_members_cache.alloc_bytes() == u64(524_288) * 16
	assert st_xl.shared_anon_obj_cache.alloc_bytes() == u64(262_144) * 16
	st_xl.free()
	unsafe {
		free(st_xl)
	}

	mut st_xxl := checker.new_type_store_sized(true, atoms, 1_500_000)
	assert st_xxl.shared_pair_tr_cache.alloc_bytes() == u64(131_072) * 16
	assert st_xxl.fast_simple_mapper.alloc_bytes() == u64(262_144) * 16
	assert st_xxl.fast_array_mapper.alloc_bytes() == u64(262_144) * 16
	assert st_xxl.shared_resolved_sym_cache.alloc_bytes() == u64(524_288) * 16
	assert st_xxl.shared_sig_inst_cache.alloc_bytes() == u64(524_288) * 16
	assert st_xxl.fast_members_cache.alloc_bytes() == u64(524_288) * 16
	assert st_xxl.shared_anon_obj_cache.alloc_bytes() == u64(262_144) * 16
	st_xxl.free()
	unsafe {
		free(st_xxl)
	}
}
