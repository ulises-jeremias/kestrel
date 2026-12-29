module m4_checker_store_w66_test

import src.checker
import src.mem
import sync

fn w66_overflow_worker(mut c checker.FastSharedPairCache, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in u64(1) .. u64(160) {
		k := u64(w + 1) * 1000 + i
		got := c.insert_or_get(k, u32(k))
		assert got == u32(k)
		if i % 2 == 0 {
			c.put_hashed(k + 500_000, checker.fast_pair_hash(k + 500_000), u32(k + 500_000))
		}
	}
	for i in u64(1) .. u64(160) {
		k := u64(w + 1) * 1000 + i
		assert (c.get(k) or { u32(0) }) == u32(k)
		if i % 2 == 0 {
			assert (c.get(k + 500_000) or { u32(0) }) == u32(k + 500_000)
		}
	}
}

fn test_w66_fast_shared_pair_cache_overflow_no_drop() {
	// 1. Even bucket_mask == 0 (4-slot cache) spills cleanly into SharedPairMap overflow
	mut c4 := checker.new_fast_shared_pair_cache_with_overflow(4)
	for i in u64(1) .. u64(65) {
		got := c4.insert_or_get(i, u32(i * 17))
		assert got == u32(i * 17)
	}
	for i in u64(65) .. u64(97) {
		fh := checker.fast_pair_hash(i)
		c4.prefetch_read_hashed(fh)
		got := c4.insert_or_get_hashed(i, fh, u32(i * 17))
		assert got == u32(i * 17)
	}
	for i in u64(97) .. u64(129) {
		fh := checker.fast_pair_hash(i)
		c4.put_hashed(i, fh, u32(i * 17))
	}
	assert c4.count() == 128
	for i in u64(1) .. u64(129) {
		assert (c4.get(i) or { u32(0) }) == u32(i * 17)
		assert (c4.get_with_hash(i, checker.fast_pair_hash(i)) or { u32(0) }) == u32(i * 17)
	}
	assert c4.get(999_999) == none
	c4.reclaim_retired()
	c4.free()
	unsafe {
		free(c4)
	}

	// 2. Concurrent multi-writer saturation across 16-slot cache + SharedPairMap overflow
	mut c16 := checker.new_fast_shared_pair_cache_with_overflow(16)
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w66_overflow_worker(mut c16, w, mut wg)
	}
	wg.wait()
	c16.reclaim_retired()
	for w in 0 .. 4 {
		for i in u64(1) .. u64(160) {
			k := u64(w + 1) * 1000 + i
			assert (c16.get(k) or { u32(0) }) == u32(k)
		}
	}
	c16.free()
	unsafe {
		free(c16)
	}
}

fn test_w66_type_store_overflow_and_union_prefetch() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// Compact small store preserves pinned sizing + wires overflow on 5 core caches
	mut st_sm := checker.new_type_store_sized(true, atoms, 50_000)
	assert st_sm.shared_inst_cache.alloc_bytes() == u64(16384) * 16
	assert st_sm.shared_sig_inst_cache.alloc_bytes() == u64(8192) * 16
	assert st_sm.fast_pair_union_cache_bytes() == u64(8192) * 16
	assert st_sm.shared_members_cache_bytes() == u64(16384) * 16
	st_sm.free()
	unsafe {
		free(st_sm)
	}

	// Huge store preserves alloc_bytes contracts via lazy 8 KiB chunks + wires overflow on 5 core caches
	mut st_big := checker.new_type_store_sized(true, atoms, 1_000_000)
	assert st_big.shared_inst_cache.alloc_bytes() == u64(131_072) * 16
	assert st_big.shared_sig_inst_cache.alloc_bytes() == u64(65_536) * 16
	assert st_big.fast_pair_union_cache_bytes() == u64(524_288) * 16
	assert st_big.shared_members_cache_bytes() == u64(1_048_576) * 16
	assert st_big.shared_dts_node_types_bytes() == u64(524_288) * 16

	// 3. Lazy-chunked (>= 524_288 slots, 64 KiB chunks) FastSharedPairCache concurrency + count() verification
	mut c524 := checker.new_fast_shared_pair_cache_with_overflow(524_288)
	assert c524.get(42) == none
	assert c524.count() == 0
	mut wg2 := sync.new_waitgroup()
	wg2.add(4)
	for w in 0 .. 4 {
		spawn w66_overflow_worker(mut c524, w, mut wg2)
	}
	wg2.wait()
	c524.reclaim_retired()
	for w in 0 .. 4 {
		for i in u64(1) .. u64(160) {
			k := u64(w + 1) * 1000 + i
			assert (c524.get(k) or { u32(0) }) == u32(k)
		}
	}
	assert c524.count() == u64(4 * (159 + 79))
	c524.free()
	unsafe {
		free(c524)
	}

	// Exercise union/intersection prefetch paths (> 2 members)
	mut ms := []mem.TypeId{cap: 6}
	for i in 0 .. 6 {
		t := st_big.alloc_raw_type(checker.TypeData{
			flags:   checker.tf_object
			kind:    .object
			scalar0: u32(i + 1)
		})
		st_big.prefetch_type(t)
		ms << t
	}
	u := st_big.get_union_type_raw(ms, mem.nil_type_id)
	assert st_big.member_mask(u) == checker.tf_object
	isec := st_big.get_intersection_type_raw(ms)
	assert st_big.member_mask(isec) == checker.tf_object

	st_big.reclaim_retired()
	st_big.free()
	unsafe {
		free(st_big)
	}
}
