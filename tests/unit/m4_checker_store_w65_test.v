module m4_checker_store_w65_test

import src.checker
import src.mem
import sync

fn test_w65_2m_aligned_arena_and_thp_slabs() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// Small store: no 2 MiB THP over-commit
	mut st_small := checker.new_type_store_sized(true, atoms, 50_000)
	$if (linux || macos) && !freestanding && !syscalls {
		assert (u64(st_small.types.base) & (mem.thp_page_bytes - 1)) == 0
		assert (u64(st_small.members.base) & (mem.thp_page_bytes - 1)) == 0
	}
	assert st_small.types.thp_chunk_bytes == 0
	assert st_small.types.committed_bytes <= 65536
	st_small.free()
	unsafe {
		free(st_small)
	}

	// Active large shared store: 2 MiB-aligned slab arena + zero-memset FSPC mmap arena
	mut st_big := checker.new_type_store_sized(true, atoms, 750_000)
	defer {
		st_big.free()
		unsafe {
			free(st_big)
		}
	}
	$if (linux || macos) && !freestanding && !syscalls {
		assert (u64(st_big.types.base) & (mem.thp_page_bytes - 1)) == 0
		assert (u64(st_big.signatures.base) & (mem.thp_page_bytes - 1)) == 0
		assert (u64(st_big.type_lists.base) & (mem.thp_page_bytes - 1)) == 0
		assert (u64(st_big.props.base) & (mem.thp_page_bytes - 1)) == 0
		assert (u64(st_big.members.base) & (mem.thp_page_bytes - 1)) == 0
		assert st_big.types.committed_bytes == mem.thp_page_bytes
		assert st_big.types.step_bytes == 524_288
		// Grow past initial 2 MiB (43690 TypeData items * 48B = 2,097,120B)
		for _ in 0 .. 45000 {
			_ = st_big.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
		}
		assert st_big.types.committed_bytes >= mem.thp_page_bytes
	}
}

fn test_w65_union_and_intersection_member_mask() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		assert st.member_mask(st.string_type) == checker.tf_string
		assert st.member_mask(mem.nil_type_id) == checker.tf_none

		// 2-member union (shared uses alloc_union_pair_cb, local uses get_union_type_raw_local)
		u2 := st.get_union_type_pair(st.string_type, st.number_type)
		assert st.member_mask(u2) == (checker.tf_string | checker.tf_number)

		// N-member union
		u3 := st.get_union_type_raw([st.string_type, st.boolean_type, st.undefined_type],
			mem.nil_type_id)
		assert st.member_mask(u3) == (checker.tf_string | checker.tf_boolean | checker.tf_undefined)

		// 2-member intersection + nested union inside intersection
		obj := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		i2 := st.get_intersection_type_pair(st.string_type, obj)
		assert st.member_mask(i2) == (checker.tf_string | checker.tf_object)

		i3 := st.get_intersection_type_raw([u2, obj, st.null_type])
		assert st.member_mask(i3) == (checker.tf_string | checker.tf_number | checker.tf_object | checker.tf_null)

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn w65_bloom_worker(st &checker.TypeStore, rm &checker.ResolvedMembers, prop_atoms []mem.AtomId, missing []mem.AtomId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for _ in 0 .. 4 {
		for i, a in prop_atoms {
			got := st.find_property_in_members(rm, a) or { panic('bloom false negative at ${i}') }
			assert got.name_atom == a
			assert st.find_property_index_in_members(rm, a) == i
		}
		for ma in missing {
			assert st.find_property_in_members(rm, ma) == none
			assert st.find_property_index_in_members(rm, ma) == -1
		}
	}
}

fn test_w65_prop_bloom_hits_misses_and_concurrency() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		mut missing := []mem.AtomId{cap: 16}
		for i in 0 .. 16 {
			missing << atoms.intern('w65_miss_${i}')
		}

		for count in [3, 12, 20, 32] {
			mut props := []checker.PropertyInfo{cap: count}
			mut p_atoms := []mem.AtomId{cap: count}
			for i in 0 .. count {
				pa := atoms.intern('w65_prop_${count}_${i}')
				p_atoms << pa
				props << checker.make_simple_prop(pa, checker.GlobalSymbolId(100 + i), st.string_type,
					0, mem.nil_file_id, mem.nil_node_id)
			}
			obj := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
			rm := st.publish_members(obj, props, [], [], [])
			if count >= 6 && count < 24 {
				assert rm.prop_bloom != 0
			} else {
				assert rm.prop_bloom == 0
			}
			assert sizeof(checker.ResolvedMembers) == 56

			// Complex members path (with call sig) also sets prop_bloom
			sig := st.alloc_signature(checker.SignatureData{
				kind:              .call
				resolved_ret_type: st.void_type
			})
			obj_cx := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
			rm_cx := st.publish_members(obj_cx, props, [sig], [], [])
			assert rm_cx.prop_bloom == rm.prop_bloom

			if is_shared {
				mut wg := sync.new_waitgroup()
				wg.add(4)
				for _ in 0 .. 4 {
					spawn w65_bloom_worker(st, rm, p_atoms, missing, mut wg)
				}
				wg.wait()
			} else {
				for i, pa in p_atoms {
					got := st.find_property_in_members(rm, pa) or {
						panic('local bloom false negative')
					}
					assert got.name_atom == pa
					assert st.find_property_index_in_members(rm, pa) == i
					assert st.find_property_in_members(rm_cx, pa) != none
				}
				for ma in missing {
					assert st.find_property_in_members(rm, ma) == none
					assert st.find_property_index_in_members(rm, ma) == -1
				}
			}
		}

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_w65_union_prop_store_and_huge_inst_cache() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 1_000_000)
		if is_shared {
			assert st.shared_inst_cache.alloc_bytes() == u64(65_536) * 16
			assert st.shared_sig_inst_cache.alloc_bytes() == u64(524_288) * 16
		}
		u := st.get_union_type_pair(st.string_type, st.number_type)
		pa := atoms.intern('toString')
		assert st.get_union_property_cached(u, pa, false) == none
		prop := checker.make_simple_prop(pa, checker.GlobalSymbolId(77), st.string_type, 0,
			mem.nil_file_id, mem.nil_node_id)
		stored := st.set_union_property_cached(u, pa, false, prop)
		assert stored.name_atom == pa
		got := st.get_union_property_cached(u, pa, false) or {
			panic('expected cached union prop')
		}
		assert got.name_atom == pa && got.symbol == prop.symbol

		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}
