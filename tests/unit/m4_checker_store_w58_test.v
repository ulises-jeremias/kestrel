module m4_checker_store_w58_test

import src.checker
import src.mem
import sync

fn w58_fspc_worker(mut cache checker.FastSharedPairCache, base u64, n int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. n {
		k := base + u64(i) + 1
		got := cache.insert_or_get(k, u32(k * 7))
		assert got == u32(k * 7)
		if v := cache.get(k) {
			assert v == got
		}
	}
}

fn test_w58_typestore_single_arena_and_free() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		// Allocate enough types & properties to exercise mprotect growth inside the single arena
		mut last_tid := mem.nil_type_id
		for i in 0 .. 2000 {
			tid := st.alloc_raw_type(checker.TypeData{
				flags:   checker.tf_object
				kind:    .object
				scalar0: u32(i + 1)
			})
			last_tid = tid
		}
		assert st.get(last_tid).scalar0 == 2000

		// Exercise prop_map_bufs allocation + teardown path (>= 24 props triggers SIMD prop map)
		mut props := []checker.PropertyInfo{cap: 32}
		for i in 0 .. 32 {
			pa := atoms.intern('w58_prop_${i}')
			props << st.make_prop(pa, checker.nil_global_symbol_id, st.number_type,
				mem.nil_type_id, 0, mem.FileId(1), mem.NodeId(i + 1))
		}
		rm := st.publish_members(last_tid, props, [], [], [])
		assert rm.props_len == 32
		hit := st.find_property_in_members(rm, atoms.intern('w58_prop_19')) or {
			panic('missing w58_prop_19')
		}
		assert hit.prop_type == st.number_type
		assert st.find_property_in_members(rm, atoms.intern('w58_prop_missing')) == none
		unsafe {
			props.free()
		}

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_w58_fast_shared_pair_cache_decoupled_spill_and_race() {
	// 1. Verify decoupled spill works at 2-bucket (8-slot) minimal capacity and larger 1024-slot capacity
	mut small_cache := checker.new_fast_shared_pair_cache(8)
	for k in u64(1) .. u64(7) {
		assert small_cache.insert_or_get(k, u32(k * 13)) == u32(k * 13)
	}
	assert small_cache.count() == 6
	for k in u64(1) .. u64(7) {
		assert small_cache.get(k) or { panic('missing key ${k}') } == u32(k * 13)
	}
	small_cache.free()
	unsafe {
		free(small_cache)
	}

	// 2. Concurrent multi-worker stress at ~60% load across decoupled spill buckets
	mut cache := checker.new_fast_shared_pair_cache(1024)
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w58_fspc_worker(mut cache, u64(w) * 150, 150, mut wg)
	}
	wg.wait()
	assert cache.count() <= 1024
	// Re-verify overlapping keys return canonical winner
	for k in u64(1) .. u64(100) {
		if v := cache.get(k) {
			assert v == u32(k * 7)
			assert cache.insert_or_get(k, u32(999_999)) == u32(k * 7)
		}
	}
	cache.free()
	unsafe {
		free(cache)
	}
}
