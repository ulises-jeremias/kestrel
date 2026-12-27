module checker_unit_test

import src.checker
import src.mem
import sync

fn test_w51_map_type_param_sources_mask_pruning_and_chains() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	for shared in [false, true] {
		mut st := checker.new_type_store(shared, atoms)
		mut tps := []mem.TypeId{}
		mut tgts := []mem.TypeId{}
		for i in 0 .. 70 {
			tp := st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_type_parameter
				kind:  .type_parameter
			})
			tgt := st.get_string_literal_type('t_${i}', false)
			tps << tp
			tgts << tgt
		}
		unmapped_tp := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})

		// Simple mapper
		m_simple := st.create_simple_type_mapper(tps[0], tgts[0])
		assert st.map_type_param(m_simple, tps[0]) == tgts[0]
		assert st.map_type_param(m_simple, unmapped_tp) == unmapped_tp
		assert st.map_type_param(m_simple, tps[64]) == tps[64]

		// Array mapper <= 64
		m_arr3 := st.create_type_mapper(tps[1..4], tgts[1..4])
		assert st.map_type_param(m_arr3, tps[1]) == tgts[1]
		assert st.map_type_param(m_arr3, tps[2]) == tgts[2]
		assert st.map_type_param(m_arr3, tps[3]) == tgts[3]
		assert st.map_type_param(m_arr3, unmapped_tp) == unmapped_tp

		// Merged mapper precedence + pruning
		m_override := st.create_simple_type_mapper(tps[2], tgts[10])
		m_merged := st.combine_type_mappers(m_override, st.combine_type_mappers(m_simple,
			m_arr3))
		assert st.map_type_param(m_merged, tps[0]) == tgts[0]
		assert st.map_type_param(m_merged, tps[2]) == tgts[10]
		assert st.map_type_param(m_merged, tps[3]) == tgts[3]
		assert st.map_type_param(m_merged, unmapped_tp) == unmapped_tp
		assert st.map_type_param(m_merged, tps[64]) == tps[64]

		// Array mapper > 64 (sources_mask == ~u64(0))
		m_big := st.create_type_mapper(tps, tgts)
		assert st.mapper_sources_mask(m_big) == ~u64(0)
		assert st.map_type_param(m_big, tps[0]) == tgts[0]
		assert st.map_type_param(m_big, tps[64]) == tgts[64]
		assert st.map_type_param(m_big, tps[69]) == tgts[69]
		assert st.map_type_param(m_big, unmapped_tp) == unmapped_tp

		unsafe {
			tps.free()
			tgts.free()
		}
		st.free()
	}
}

fn w51_mapper_worker(st &checker.TypeStore, m checker.MapperId, tps &[]mem.TypeId, tgts &[]mem.TypeId, unmapped mem.TypeId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for iter in 0 .. 500 {
		idx := iter % tps.len
		got := st.map_type_param(m, unsafe { (*tps)[idx] })
		assert got == unsafe { (*tgts)[idx] }
		assert st.map_type_param(m, unmapped) == unmapped
	}
}

fn test_w51_map_type_param_concurrent_race() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 250_000)
	defer {
		st.free()
	}
	mut tps := []mem.TypeId{}
	mut tgts := []mem.TypeId{}
	for i in 0 .. 12 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tgts << st.get_string_literal_type('c_${i}', false)
	}
	unmapped := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	m1 := st.create_type_mapper(tps[0..6], tgts[0..6])
	m2 := st.create_type_mapper(tps[6..12], tgts[6..12])
	merged := st.combine_type_mappers(m1, m2)

	mut wg := sync.new_waitgroup()
	wg.add(8)
	for _ in 0 .. 8 {
		spawn w51_mapper_worker(st, merged, &tps, &tgts, unmapped, mut wg)
	}
	wg.wait()
	unsafe {
		tps.free()
		tgts.free()
	}
}

fn w51_fspc_worker(mut cache checker.FastSharedPairCache, tid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 1 .. 4000 {
		key := (u64(i & 511) << 32) | u64((i * 17 + (tid & 1)) | 1)
		val := u32(key ^ (key >> 32))
		winner := cache.insert_or_get(key, val)
		assert winner == val
		if got := cache.get(key) {
			assert got == val
		}
	}
}

fn test_w51_fast_shared_pair_cache_concurrent() {
	mut cache := checker.new_fast_shared_pair_cache(4096)
	defer {
		cache.free()
	}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for t in 0 .. 8 {
		spawn w51_fspc_worker(mut cache, t, mut wg)
	}
	wg.wait()
}
