module p19a_fsmp_simplel1_test

import src.checker
import src.mem
import sync

fn p19a_mapper_worker(mut st checker.TypeStore, srcs []mem.TypeId, tgts []mem.TypeId, expected []u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for _ in 0 .. 16 {
		for i in 0 .. srcs.len {
			m := st.create_simple_type_mapper(srcs[i], tgts[i])
			assert u32(m) == expected[i]
		}
	}
}

fn test_p19a_fsmp_and_sig_inst_monotonic_tiers() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	hints := [50_000, 130_000, 250_000, 700_000, 979_000, 1_500_000]
	exp_fsmp := [u64(65_536), 65_536, 131_072, 524_288, 524_288, 524_288]
	exp_sig_inst := [u64(8_192), 32_768, 32_768, 32_768, 65_536, 65_536]

	mut prev_fsmp := u64(0)
	mut prev_sig := u64(0)
	for i, h in hints {
		mut st := checker.new_type_store_sized(true, atoms, h)
		fsmp_b := st.fast_simple_mapper.alloc_bytes()
		sig_b := st.shared_sig_inst_cache.alloc_bytes()
		assert fsmp_b == exp_fsmp[i] * 16, 'hint=${h}: fsmp=${fsmp_b} != ${exp_fsmp[i] * 16}'
		assert sig_b == exp_sig_inst[i] * 16, 'hint=${h}: sig_inst=${sig_b} != ${exp_sig_inst[i] * 16}'
		assert fsmp_b >= prev_fsmp, 'hint=${h}: n_fsmp must be monotonic'
		assert sig_b >= prev_sig, 'hint=${h}: n_sig_inst must be monotonic'
		prev_fsmp = fsmp_b
		prev_sig = sig_b
		st.free()
		unsafe {
			free(st)
		}
	}
}

fn test_p19a_xxl_simple_mapper_canonical_dedup_and_race() {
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

	assert st.fast_simple_mapper.alloc_bytes() == u64(524_288) * 16
	assert st.shared_sig_inst_cache.alloc_bytes() == u64(65_536) * 16

	mut srcs := []mem.TypeId{cap: 128}
	mut tgts := []mem.TypeId{cap: 128}
	mut expected := []u32{cap: 128}
	for i in 0 .. 128 {
		tp := st.alloc_raw_type(checker.TypeData{
			flags:  checker.tf_type_parameter
			kind:   .type_parameter
			symbol: checker.GlobalSymbolId(9000 + i)
		})
		tgt := if (i & 1) == 0 { st.string_type } else { st.number_type }
		m1 := st.create_simple_type_mapper(tp, tgt)
		m2 := st.create_simple_type_mapper(tp, tgt)
		assert m1 != checker.nil_mapper_id
		assert m1 == m2
		// Confirm canonical global publication in fast_simple_mapper.
		key := (u64(tp) << 32) | u64(tgt)
		got := st.fast_simple_mapper.get(key) or {
			panic('expected canonical MapperId in fast_simple_mapper for key=${key}')
		}
		assert got == u32(m1)
		srcs << tp
		tgts << tgt
		expected << u32(m1)
	}

	mut wg := sync.new_waitgroup()
	wg.add(4)
	for _ in 0 .. 4 {
		spawn p19a_mapper_worker(mut st, srcs, tgts, expected, mut wg)
	}
	wg.wait()

	unsafe {
		srcs.free()
		tgts.free()
		expected.free()
	}
}
