module p20f_ts_ndts_test

import src.checker
import src.mem
import sync

fn test_p20f_ndts_fpu_rsym_monotonic_tiers() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	hints := [50_000, 130_000, 250_000, 700_000, 979_000, 1_500_000]
	exp_dts := [u64(131_072), 131_072, 262_144, 262_144, 262_144, 262_144]
	exp_fpu := [u64(8_192), 65_536, 65_536, 131_072, 262_144, 262_144]
	exp_rsym := [u64(131_072), 131_072, 262_144, 262_144, 262_144, 262_144]

	mut prev_dts := u64(0)
	mut prev_fpu := u64(0)
	mut prev_rsym := u64(0)
	for i, h in hints {
		mut st := checker.new_type_store_sized(true, atoms, h)
		dts_b := st.shared_dts_node_types_bytes()
		fpu_b := st.fast_pair_union_cache_bytes()
		rsym_b := st.shared_resolved_sym_cache.alloc_bytes()
		assert dts_b == exp_dts[i] * 16, 'hint=${h}: dts=${dts_b} != ${exp_dts[i] * 16}'
		assert fpu_b == exp_fpu[i] * 16, 'hint=${h}: fpu=${fpu_b} != ${exp_fpu[i] * 16}'
		assert rsym_b == exp_rsym[i] * 16, 'hint=${h}: rsym=${rsym_b} != ${exp_rsym[i] * 16}'
		assert dts_b >= prev_dts, 'hint=${h}: n_dts must be monotonic'
		assert fpu_b >= prev_fpu, 'hint=${h}: n_fpu must be monotonic'
		assert rsym_b >= prev_rsym, 'hint=${h}: n_rsym must be monotonic'
		prev_dts = dts_b
		prev_fpu = fpu_b
		prev_rsym = rsym_b
		st.free()
		unsafe {
			free(st)
		}
	}
}

fn test_p20f_array_mapper_local_pair_inline_l1_and_lru_swap() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}

	mut tps := []mem.TypeId{cap: 16}
	for i in 0 .. 16 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags:  checker.tf_type_parameter
			kind:   .type_parameter
			symbol: checker.GlobalSymbolId(4000 + i)
		})
	}
	s_ty := st.string_type
	n_ty := st.number_type
	b_ty := st.boolean_type
	u_ty := st.undefined_type

	// Exercise inline n == 2 L1 hit, way-1 promotion, and distinct-target isolation.
	mut pair_ids := []checker.MapperId{cap: 64}
	for i in 0 .. 8 {
		for j in 0 .. 8 {
			if i == j {
				pair_ids << checker.nil_mapper_id
				continue
			}
			m1 := st.create_type_mapper([tps[i], tps[j]], [s_ty, n_ty])
			m2 := st.create_type_mapper([tps[i], tps[j]], [s_ty, n_ty])
			assert m1 != checker.nil_mapper_id
			assert m1 == m2
			assert st.map_type_param(m1, tps[i]) == s_ty
			assert st.map_type_param(m1, tps[j]) == n_ty
			pair_ids << m1
		}
	}
	// Re-probe all pairs (hits both way-0, way-1 swap, and SwissMap fallback).
	for i in 0 .. 8 {
		for j in 0 .. 8 {
			if i == j {
				continue
			}
			m := st.create_type_mapper([tps[i], tps[j]], [s_ty, n_ty])
			assert m == pair_ids[i * 8 + j]
			m_sw := st.create_type_mapper([tps[i], tps[j]], [n_ty, s_ty])
			assert m_sw != m
			assert st.map_type_param(m_sw, tps[i]) == n_ty
			assert st.map_type_param(m_sw, tps[j]) == s_ty
		}
	}
	// Exercise n == 3 and n == 4 direct ST dispatch.
	m3a := st.create_type_mapper([tps[0], tps[1], tps[2]], [s_ty, n_ty, b_ty])
	m3b := st.create_type_mapper([tps[0], tps[1], tps[2]], [s_ty, n_ty, b_ty])
	assert m3a != checker.nil_mapper_id && m3a == m3b
	m4a := st.create_type_mapper([tps[0], tps[1], tps[2], tps[3]], [s_ty, n_ty, b_ty, u_ty])
	m4b := st.create_type_mapper([tps[0], tps[1], tps[2], tps[3]], [s_ty, n_ty, b_ty, u_ty])
	assert m4a != checker.nil_mapper_id && m4a == m4b
	assert m3a != m4a

	// Ensure identity/single-diff short-circuits remain exact.
	assert st.create_type_mapper([tps[0], tps[1]], [tps[0], tps[1]]) == checker.nil_mapper_id
	ms := st.create_type_mapper([tps[0], tps[1]], [tps[0], n_ty])
	assert ms == st.create_simple_type_mapper(tps[1], n_ty)

	unsafe {
		pair_ids.free()
		tps.free()
	}
}

fn p20f_dts_worker(mut st checker.TypeStore, fid mem.FileId, base_node u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in u32(0) .. u32(64) {
		nid := mem.NodeId(base_node + i)
		w := st.insert_dts_node_type(fid, nid, st.number_type)
		assert w == st.number_type
		got := st.get_dts_node_type(fid, nid) or { panic('missing dts node ${nid}') }
		assert got == st.number_type
	}
}

fn test_p20f_shared_dts_and_fpu_concurrent() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 1_500_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	assert st.shared_dts_node_types_bytes() == u64(262_144) * 16
	assert st.fast_pair_union_cache_bytes() == u64(262_144) * 16
	assert st.shared_resolved_sym_cache.alloc_bytes() == u64(262_144) * 16

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn p20f_dts_worker(mut st, mem.FileId(w + 1), u32(100), mut wg)
	}
	wg.wait()
}
