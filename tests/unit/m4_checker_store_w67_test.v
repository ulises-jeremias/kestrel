module m4_checker_store_w67_test

import src.checker
import src.mem
import sync

fn w67_lazy32k_worker(mut c checker.FastSharedPairCache, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in u64(1) .. u64(250) {
		k := u64(w + 1) * 10_000 + i
		got := c.insert_or_get(k, u32(k))
		assert got == u32(k)
		if i % 3 == 0 {
			c.put_hashed(k + 900_000, checker.fast_pair_hash(k + 900_000), u32(k + 900_000))
		}
	}
	for i in u64(1) .. u64(250) {
		k := u64(w + 1) * 10_000 + i
		assert (c.get(k) or { u32(0) }) == u32(k)
		if i % 3 == 0 {
			assert (c.get(k + 900_000) or { u32(0) }) == u32(k + 900_000)
		}
	}
}

fn test_w67_lazy32k_fast_shared_pair_cache_concurrency() {
	mut c32 := checker.new_fast_shared_pair_cache_with_overflow(32_768)
	assert c32.alloc_bytes() == u64(32_768) * 16
	assert c32.get(42) == none
	assert c32.count() == 0
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w67_lazy32k_worker(mut c32, w, mut wg)
	}
	wg.wait()
	c32.reclaim_retired()
	for w in 0 .. 4 {
		for i in u64(1) .. u64(250) {
			k := u64(w + 1) * 10_000 + i
			assert (c32.get(k) or { u32(0) }) == u32(k)
		}
	}
	assert c32.count() == u64(4 * (249 + 83))
	c32.free()
	unsafe {
		free(c32)
		free(wg)
	}
}

fn test_w67_find_property_simd_borderline_and_teardown() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	// Borderline 47-prop object tests SIMD prop_map_packed lookup + miss + index lookup
	mut st := checker.new_type_store_sized(true, atoms, 150_000)
	mut props := []checker.PropertyInfo{cap: 47}
	mut prop_atoms := []mem.AtomId{cap: 47}
	for i in 0 .. 47 {
		pname := 'w67_prop_${i}'
		pa := atoms.intern(pname)
		unsafe {
			pname.free()
		}
		prop_atoms << pa
		props << checker.PropertyInfo{
			name_atom: pa
			prop_type: st.number_type
		}
	}
	mid := unsafe {
		st.find_or_alloc_members_raw(props.data, 47, unsafe { nil }, 0, unsafe { nil },
			0, unsafe { nil }, 0)
	}
	rm := st.members.get(mid)
	for i in 0 .. 47 {
		pa := prop_atoms[i]
		p := st.find_property_in_members(rm, pa) or { panic('missing prop ${i}') }
		assert p.name_atom == pa
		assert st.find_property_index_in_members(rm, pa) == i
	}
	miss_atom := atoms.intern('w67_missing_prop')
	assert st.find_property_in_members(rm, miss_atom) == none
	assert st.find_property_index_in_members(rm, miss_atom) == -1
	unsafe {
		props.free()
		prop_atoms.free()
	}
	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}

	// LSP-style repeated TypeStore create -> populate -> reclaim -> free cycle
	for round in 0 .. 20 {
		mut lsp_st := checker.new_type_store_sized(true, atoms, 60_000)
		for j in 0 .. 64 {
			k := u64(round * 100 + j + 1)
			_ = lsp_st.shared_resolved_sym_cache.insert_or_get(k, u32(j + 1))
			_ = lsp_st.shared_inst_cache.insert_or_get(k, u32(j + 2))
		}
		lsp_st.reclaim_retired()
		lsp_st.free()
		unsafe {
			free(lsp_st)
		}
	}
}

fn w67_cmp_type_id(a mem.TypeId, b mem.TypeId, _ voidptr) int {
	if u32(a) < u32(b) {
		return -1
	}
	if u32(a) > u32(b) {
		return 1
	}
	return 0
}

fn test_w67_merge_sorted_union_runs_heap_and_compact() {
	for k in [1, 2, 5, 16, 48] {
		mut items := []mem.TypeId{}
		mut runs := []checker.UnionRunSpan{}
		for r in 0 .. k {
			if r % 7 == 3 {
				// Empty run edge case
				runs << checker.UnionRunSpan{
					start: u32(items.len)
					len:   0
				}
				continue
			}
			st := items.len
			// Overlapping sorted values with occasional duplicates
			for step in 0 .. 5 {
				v := mem.TypeId(u32((r % 4) + step * 3 + 1))
				items << v
				if step == 2 {
					items << v
				}
			}
			runs << checker.UnionRunSpan{
				start: u32(st)
				len:   u32(items.len - st)
			}
		}
		mut out := []mem.TypeId{cap: items.len}
		checker.merge_sorted_union_runs(runs, items, w67_cmp_type_id, unsafe { nil }, mut
			out)
		mut prev := u32(0)
		for v in out {
			assert u32(v) > prev
			prev = u32(v)
		}
		// Verify every input element appears in out
		for v in items {
			assert v in out
		}
		unsafe {
			items.free()
			runs.free()
			out.free()
		}
	}
}
