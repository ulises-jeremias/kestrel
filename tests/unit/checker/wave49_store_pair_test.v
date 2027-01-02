module checker_unit_test

import src.checker
import src.mem

fn test_w49_fast_shared_pair_cache_nospill_4way_and_drop() {
	mut cache := checker.new_fast_shared_pair_cache_nospill(4) // 1 bucket of fspc_ways=5 slots, spill disabled
	for i in 0 .. 5 {
		k := u64(i + 10)
		assert cache.insert_or_get(k, u32(100 + i)) == u32(100 + i)
	}
	for i in 0 .. 5 {
		k := u64(i + 10)
		assert cache.get(k) or { panic('missing key ${i}') } == u32(100 + i)
		// Duplicate insert must return original winner
		assert cache.insert_or_get(k, u32(999)) == u32(100 + i)
	}
	// 6th key in single-bucket nospill returns candidate without evicting existing entries
	assert cache.insert_or_get(u64(9999), u32(777)) == u32(777)
	assert cache.get(u64(9999)) == none
	assert cache.count() == 5
	cache.free()
}

fn fspc_race_worker(mut c checker.FastSharedPairCache, base u32) u32 {
	mut checksum := u32(0)
	for round in 0 .. 4 {
		for i in 0 .. 32 {
			k := u64(i + 1) | (u64(round + 1) << 32)
			got := c.insert_or_get(k, base + u32(i))
			if v := c.get(k) {
				assert v == got
			}
			checksum ^= got
		}
	}
	return checksum
}

fn test_w49_fast_shared_pair_cache_concurrent_consistency() {
	for nospill in [false, true] {
		mut cache := if nospill {
			checker.new_fast_shared_pair_cache_nospill(256)
		} else {
			checker.new_fast_shared_pair_cache(256)
		}
		mut ths := []thread u32{cap: 8}
		for t in 0 .. 8 {
			ths << spawn fspc_race_worker(mut cache, u32((t + 1) * 1000))
		}
		for th in ths {
			_ = th.wait()
		}
		// Every inserted key must observe the exact same winner across get() and insert_or_get()
		for round in 0 .. 4 {
			for i in 0 .. 32 {
				k := u64(i + 1) | (u64(round + 1) << 32)
				if v := cache.get(k) {
					assert cache.insert_or_get(k, u32(999_999)) == v
				}
			}
		}
		cache.free()
	}
}

fn test_w49_type_store_tiers_and_union_isect_raw() {
	for hint in [50_000, 150_000, 300_000, 800_000] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(true, atoms, hint)
		t0 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		u2 := st.get_union_type_raw([t0, t1], mem.nil_type_id)
		assert st.get_union_type_raw([t0, t1], mem.nil_type_id) == u2
		u3 := st.get_union_type_raw([t0, t1, t2], mem.nil_type_id)
		assert st.get_union_type_raw([t0, t1, t2], mem.nil_type_id) == u3

		i2 := st.get_intersection_type_raw([t0, t1])
		assert st.get_intersection_type_raw([t0, t1]) == i2
		i3 := st.get_intersection_type_raw([t0, t1, t2])
		assert st.get_intersection_type_raw([t0, t1, t2]) == i3
		assert i2 != i3 && u2 != i2
		st.free()
		atoms.free()
	}
}
