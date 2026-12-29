module m4_checker_store_w69_test

import src.checker
import src.mem
import sync

fn w69_mapper_worker(mut st checker.TypeStore, tids []mem.TypeId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for round in 0 .. 20 {
		for i in 0 .. tids.len {
			src := tids[i]
			tgt := tids[(i + round) % tids.len]
			m1 := st.create_simple_type_mapper(src, tgt)
			m2 := st.create_simple_type_mapper(src, tgt)
			assert m1 == m2
			assert st.map_type_param(m1, src) == tgt
			if i + 1 < tids.len {
				m3 := st.create_simple_type_mapper(tids[i + 1], st.string_type)
				mm1 := st.combine_type_mappers(m1, m3)
				mm2 := st.combine_type_mappers(m1, m3)
				assert mm1 == mm2
			}
		}
		_ = st.get_union_type_pair(st.string_type, st.number_type)
		_ = st.get_intersection_type_pair(st.string_type, st.boolean_type)
		_ = st.create_type_reference(tids[0], [st.number_type])
		_ = st.create_type_reference(tids[0], [st.string_type, st.number_type])
	}
}

fn test_w69_flat_slab_no_mprotect_and_selective_thp() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}

	mut st_small := checker.new_type_store_sized(true, atoms, 50_000)
	$if linux && !freestanding && !syscalls {
		assert st_small.types.no_mprotect == true
		assert st_small.types.use_thp == false
		assert st_small.props.use_thp == false
	}
	st_small.free()
	unsafe {
		free(st_small)
	}

	mut st_big := checker.new_type_store_sized(true, atoms, 750_000)
	defer {
		st_big.free()
		unsafe {
			free(st_big)
		}
	}
	$if linux && !freestanding && !syscalls {
		assert st_big.types.no_mprotect == true
		assert st_big.types.use_thp == true
		assert st_big.props.use_thp == true
		assert st_big.members.use_thp == false
		assert st_big.signatures.use_thp == false
	}
	// Grow types past 2 MiB (48B * 46,000 > 2 MiB) without mprotect syscalls
	for _ in 0 .. 46_000 {
		_ = st_big.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
	}
	assert st_big.types.committed_bytes >= mem.thp_page_bytes
}

fn test_w69_concurrent_mappers_and_pair_caches() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	mut st := checker.new_type_store_sized(true, atoms, 150_000)
	mut tids := []mem.TypeId{cap: 16}
	for _ in 0 .. 16 {
		tids << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
	}
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for _ in 0 .. 4 {
		spawn w69_mapper_worker(mut st, tids, mut wg)
	}
	wg.wait()
	st.reclaim_retired()

	// Verify deterministic canonical mappers across sequential checks
	for i in 0 .. tids.len {
		tgt := tids[(i + 3) % tids.len]
		m := st.create_simple_type_mapper(tids[i], tgt)
		assert st.map_type_param(m, tids[i]) == tgt
	}
	// Verify function type shared miss path
	sig := st.alloc_signature(checker.SignatureData{
		resolved_ret_type: st.string_type
	})
	f1 := st.get_or_create_function_type(sig, checker.of_anonymous)
	f2 := st.get_or_create_function_type(sig, checker.of_anonymous)
	assert f1 == f2 && f1 != mem.nil_type_id

	unsafe {
		tids.free()
		free(wg)
	}
	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
}
