module p26_wp1_mapper_l1_test

import src.checker
import src.mem
import sync

fn make_tp(mut st checker.TypeStore) mem.TypeId {
	return st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
}

fn make_raw_array_mapper(mut st checker.TypeStore, sources []mem.TypeId, targets []mem.TypeId) checker.MapperId {
	assert sources.len == targets.len
	p_st := st.mapper_pairs.alloc_zeroed(sources.len)
	mut mask := u64(0)
	for i in 0 .. sources.len {
		s := sources[i]
		mask |= u64(1) << (u32(s) & 63)
		unsafe {
			st.mapper_pairs.base[p_st + u32(i)] = checker.MapperPair{
				source: s
				target: targets[i]
			}
		}
	}
	return st.alloc_mapper(checker.make_mapper_data(.array, p_st, u32(sources.len), mask))
}

fn test_p26_wp1_flatten_simple_and_precedence() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	for shared in [false, true] {
		mut st := checker.new_type_store_sized(shared, atoms, 1024)
		tp1 := make_tp(mut st)
		tp2 := make_tp(mut st)
		tp3 := make_tp(mut st)

		// simple + simple -> single flat .array
		m1 := st.create_simple_type_mapper(tp1, st.string_type)
		m2 := st.create_simple_type_mapper(tp2, st.number_type)
		comb := st.combine_type_mappers(m1, m2)
		assert st.mappers.get(u32(comb)).kind() == .array
		assert st.mappers.get(u32(comb)).list_len() == 2
		assert st.map_type_param(comb, tp1) == st.string_type
		assert st.map_type_param(comb, tp2) == st.number_type
		assert st.map_type_param(comb, tp3) == tp3

		// first-match precedence: m1 overrides m2 on tp1
		m1_hi := st.create_simple_type_mapper(tp1, st.boolean_type)
		over := st.combine_type_mappers(m1_hi, comb)
		assert st.mappers.get(u32(over)).kind() == .array
		assert st.mappers.get(u32(over)).list_len() == 2
		assert st.map_type_param(over, tp1) == st.boolean_type
		assert st.map_type_param(over, tp2) == st.number_type

		// reuse m1 directly when m2 adds no unshadowed non-identity pairs
		m_shadow := st.create_simple_type_mapper(tp1, st.void_type)
		reuse_m1 := st.combine_type_mappers(comb, m_shadow)
		assert reuse_m1 == comb

		// chained combine flattens into single .array (depth 0)
		m3 := st.create_simple_type_mapper(tp3, st.boolean_type)
		comb3 := st.combine_type_mappers(comb, m3)
		assert st.mappers.get(u32(comb3)).kind() == .array
		assert st.mappers.get(u32(comb3)).list_len() == 3
		assert st.map_type_param(comb3, tp1) == st.string_type
		assert st.map_type_param(comb3, tp2) == st.number_type
		assert st.map_type_param(comb3, tp3) == st.boolean_type

		// repeated simple/array lookups confirm zero-init without redundant memset
		assert st.create_simple_type_mapper(tp1, st.string_type) == m1
		assert st.create_type_mapper([tp1, tp2], [st.string_type, st.number_type]) == comb

		st.free()
		unsafe {
			free(st)
		}
	}
}

fn test_p26_wp1_flatten_identity_and_guards() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	for shared in [false, true] {
		mut st := checker.new_type_store_sized(shared, atoms, 1024)
		tp1 := make_tp(mut st)
		tp2 := make_tp(mut st)

		// Identity pair in m1 must NOT shadow m2 mapping tp1 -> number.
		m_id_mix := make_raw_array_mapper(mut st, [tp1, tp2], [tp1, st.string_type])
		m2 := st.create_simple_type_mapper(tp1, st.number_type)
		comb := st.combine_type_mappers(m_id_mix, m2)
		assert st.mappers.get(u32(comb)).kind() == .array
		assert st.mappers.get(u32(comb)).list_len() == 2
		assert st.map_type_param(comb, tp1) == st.number_type
		assert st.map_type_param(comb, tp2) == st.string_type

		// Pure identity mapper combined with pure identity mapper -> nil_mapper_id.
		m_id1 := make_raw_array_mapper(mut st, [tp1], [tp1])
		m_id2 := make_raw_array_mapper(mut st, [tp2], [tp2])
		assert st.combine_type_mappers(m_id1, m_id2) == checker.nil_mapper_id

		// Pure identity m1 combined with m2 reuses m2 directly.
		assert st.combine_type_mappers(m_id1, m2) == m2

		// Duplicate source inside SAME .array where earlier entry is identity (tp1 -> tp1)
		// followed by (tp1 -> number) must fall back to .merged so map_type_param falls
		// through to m2 (tp1 -> boolean) identically to unflattened semantics.
		m_id_dup := make_raw_array_mapper(mut st, [tp1, tp1], [tp1, st.number_type])
		m_bool := st.create_simple_type_mapper(tp1, st.boolean_type)
		comb_dup := st.combine_type_mappers(m_id_dup, m_bool)
		assert st.mappers.get(u32(comb_dup)).kind() == .merged
		assert st.map_type_param(comb_dup, tp1) == st.boolean_type

		// > 8 unique non-identity sources falls back to .merged and stays exact.
		mut tps := []mem.TypeId{cap: 9}
		for _ in 0 .. 9 {
			tps << make_tp(mut st)
		}
		m_a := st.create_type_mapper(tps[0..5], [st.string_type, st.number_type, st.boolean_type,
			st.void_type, st.any_type])
		m_b := st.create_type_mapper(tps[5..9], [st.string_type, st.number_type, st.boolean_type,
			st.void_type])
		comb9 := st.combine_type_mappers(m_a, m_b)
		assert st.mappers.get(u32(comb9)).kind() == .merged
		assert st.map_type_param(comb9, tps[0]) == st.string_type
		assert st.map_type_param(comb9, tps[4]) == st.any_type
		assert st.map_type_param(comb9, tps[5]) == st.string_type
		assert st.map_type_param(comb9, tps[8]) == st.void_type
		unsafe {
			tps.free()
		}

		// .function mapper must NOT be flattened and preserves ~u64(0) mask.
		m_fn := st.alloc_mapper(checker.make_mapper_data(.function, 1, 0, 0))
		comb_fn := st.combine_type_mappers(m2, m_fn)
		assert st.mappers.get(u32(comb_fn)).kind() == .merged
		assert st.mapper_sources_mask(comb_fn) == ~u64(0)

		// Exactly 8 unique non-identity sources flattens into a single .array.
		mut tps8 := []mem.TypeId{cap: 8}
		for _ in 0 .. 8 {
			tps8 << make_tp(mut st)
		}
		m8_a := st.create_type_mapper(tps8[0..4], [st.string_type, st.number_type, st.boolean_type,
			st.void_type])
		m8_b := st.create_type_mapper(tps8[4..8], [st.any_type, st.string_type, st.number_type,
			st.boolean_type])
		comb8 := st.combine_type_mappers(m8_a, m8_b)
		assert st.mappers.get(u32(comb8)).kind() == .array
		assert st.mappers.get(u32(comb8)).list_len() == 8
		assert st.map_type_param(comb8, tps8[0]) == st.string_type
		assert st.map_type_param(comb8, tps8[4]) == st.any_type
		assert st.map_type_param(comb8, tps8[7]) == st.boolean_type
		unsafe {
			tps8.free()
		}

		st.free()
		unsafe {
			free(st)
		}
	}
}

fn shared_mapper_worker(mut st checker.TypeStore, tps []mem.TypeId, out &u32, idx int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut last := checker.nil_mapper_id
	for _ in 0 .. 64 {
		m0 := st.create_simple_type_mapper(tps[0], st.string_type)
		m1 := st.create_simple_type_mapper(tps[1], st.number_type)
		m2 := st.create_simple_type_mapper(tps[2], st.boolean_type)
		m01 := st.combine_type_mappers(m0, m1)
		m012 := st.combine_type_mappers(m01, m2)
		assert st.mappers.get(u32(m012)).kind() == .array
		assert st.map_type_param(m012, tps[0]) == st.string_type
		assert st.map_type_param(m012, tps[1]) == st.number_type
		assert st.map_type_param(m012, tps[2]) == st.boolean_type
		last = m012
	}
	unsafe {
		out[idx] = u32(last)
	}
}

fn test_p26_wp1_shared_concurrent_flatten_and_l1() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 1024)
	tps := [make_tp(mut st), make_tp(mut st), make_tp(mut st)]
	mut outs := [4]u32{}
	mut wg := sync.new_waitgroup()
	wg.add(4)
	mut threads := []thread{cap: 4}
	for i in 0 .. 4 {
		threads << spawn shared_mapper_worker(mut st, tps, unsafe { &outs[0] }, i, mut wg)
	}
	wg.wait()
	threads.wait()
	for i in 0 .. 4 {
		assert outs[i] != 0
		assert st.map_type_param(checker.MapperId(outs[i]), tps[0]) == st.string_type
		assert st.map_type_param(checker.MapperId(outs[i]), tps[2]) == st.boolean_type
	}
	unsafe {
		tps.free()
	}
	st.free()
	unsafe {
		free(st)
	}
}
