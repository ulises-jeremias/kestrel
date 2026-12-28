module m4_checker_store_w64_test

import src.checker
import src.mem
import sync

fn w64_prop_worker(mut st checker.TypeStore, rm &checker.ResolvedMembers, prop_atoms []mem.AtomId, missing []mem.AtomId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for _ in 0 .. 4 {
		for idx, pa in prop_atoms {
			got := st.find_property_in_members(rm, pa) or {
				panic('missing prop at ${idx}')
			}
			assert got.name_atom == pa
			assert got.prop_type == st.number_type
			assert st.find_property_index_in_members(rm, pa) == idx
		}
		for ma in missing {
			assert st.find_property_in_members(rm, ma) == none
			assert st.find_property_index_in_members(rm, ma) == -1
		}
	}
}

fn test_w64_group_aligned_simd_prop_map_and_index() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		mut missing := []mem.AtomId{cap: 16}
		for i in 0 .. 16 {
			missing << atoms.intern('w64_missing_${i}')
		}
		for prop_n in [25, 80, 300] {
			mut props := []checker.PropertyInfo{cap: prop_n}
			mut prop_atoms := []mem.AtomId{cap: prop_n}
			for i in 0 .. prop_n {
				pa := atoms.intern('w64_p_${prop_n}_${i}')
				prop_atoms << pa
				props << checker.make_simple_prop(pa, checker.nil_global_symbol_id,
					st.number_type, if (i & 1) == 0 {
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
					spawn w64_prop_worker(mut st, rm, prop_atoms, missing, mut wg)
				}
				wg.wait()
			} else {
				for idx, pa in prop_atoms {
					got := st.find_property_in_members(rm, pa) or {
						panic('missing local prop ${idx}')
					}
					assert got.name_atom == pa
					assert st.find_property_index_in_members(rm, pa) == idx
				}
				for ma in missing {
					assert st.find_property_in_members(rm, ma) == none
					assert st.find_property_index_in_members(rm, ma) == -1
				}
			}
			ptr_val := rm.prop_map_packed & ((u64(1) << 58) - 1)
			assert ptr_val > 0
			assert (ptr_val & u64(0x0f)) == 0
		}

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
}

fn w64_fspc_worker(mut c checker.FastSharedPairCache, wid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 1 .. 65 {
		k := u64(wid + 1) * 1000 + u64(i)
		assert c.insert_or_get(k, u32(k * 7)) == u32(k * 7)
		assert c.get(k) or { 0 } == u32(k * 7)
	}
}

fn test_w64_aligned_fspc_and_pair_tr_sizing() {
	for sz in [8, 64, 256, 4096] {
		mut c := checker.new_fast_shared_pair_cache(sz)
		mut ns := checker.new_fast_shared_pair_cache_nospill(sz)
		for i in u64(1) .. u64(12) {
			_ = c.insert_or_get(i, u32(i + 5))
			_ = ns.insert_or_get(i, u32(i + 9))
		}
		mut ns_hits := 0
		for i in u64(1) .. u64(12) {
			if v := c.get(i) {
				assert v == u32(i + 5)
			}
			if v := ns.get(i) {
				assert v == u32(i + 9)
				ns_hits++
			}
		}
		assert ns_hits >= 4
		if sz == 4096 {
			mut wg := sync.new_waitgroup()
			wg.add(4)
			for w in 0 .. 4 {
				spawn w64_fspc_worker(mut c, w, mut wg)
			}
			wg.wait()
		}
		c.free()
		ns.free()
		unsafe {
			free(c)
			free(ns)
		}
	}

	atoms := mem.new_atom_table()
	mut st_huge := checker.new_type_store_sized(true, atoms, 1_500_000)
	assert st_huge.shared_pair_tr_cache.alloc_bytes() == u64(131_072) * 16
	st_huge.free()
	unsafe {
		free(st_huge)
	}
	atoms.free()
	unsafe {
		free(atoms)
	}
}

fn w64_cmp_cb(a mem.TypeId, b mem.TypeId, _ voidptr) int {
	return if u32(a) < u32(b) {
		-1
	} else if u32(a) > u32(b) {
		1
	} else {
		0
	}
}

fn test_w64_union_view_and_merge_runs_heap_and_intersections() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		u2 := st.get_union_type_pair(st.string_type, st.number_type)
		assert st.get_union_type_raw([st.string_type, st.number_type], mem.nil_type_id) == u2
		mv := st.union_members_view(u2)
		assert mv.len == 2
		assert mv[0] == st.string_type
		assert mv[1] == st.number_type

		u3 := st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type],
			mem.nil_type_id)
		assert st.get_union_type_raw([st.string_type, st.number_type, st.boolean_type],
			mem.nil_type_id) == u3
		assert st.union_members_view(u3).len == 3

		i2 := st.get_intersection_type_pair(st.string_type, st.number_type)
		assert st.get_intersection_type_raw([st.string_type, st.number_type]) == i2
		i3 := st.get_intersection_type_raw([st.string_type, st.number_type, st.boolean_type])
		assert st.get_intersection_type_raw([st.string_type, st.number_type, st.boolean_type]) == i3

		// Exercise merge_sorted_union_runs with > 32 runs (merge_sorted_union_runs_heap)
		mut runs := []checker.UnionRunSpan{cap: 39}
		mut items := []mem.TypeId{cap: 78}
		mut tids := []mem.TypeId{cap: 40}
		for i in 0 .. 40 {
			a := atoms.intern('w64_u_${i}')
			tids << st.get_string_literal_type_atom(a, false)
		}
		for r in 0 .. 39 {
			runs << checker.UnionRunSpan{
				start: u32(items.len)
				len:   2
			}
			items << tids[r]
			items << tids[r + 1]
		}
		mut merged := []mem.TypeId{cap: 40}
		checker.merge_sorted_union_runs(runs, items, w64_cmp_cb, unsafe { nil }, mut merged)
		assert merged.len == 40

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
}
