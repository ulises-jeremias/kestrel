module p15_mapper_anon_slab_test

import src.checker
import src.mem
import sync

struct SimpleRaceCtx {
mut:
	st      &checker.TypeStore = unsafe { nil }
	ready   &u64               = unsafe { nil }
	start_flag &u64               = unsafe { nil }
	srcs    []mem.TypeId
	tgts    []mem.TypeId
	out     &u32 = unsafe { nil }
	n_pairs int
	tid     int
}

fn simple_mapper_race_worker(mut ctx SimpleRaceCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mem.atomic_fetch_add_rlx_u64(ctx.ready, 1)
	for mem.atomic_load_acq_u64(ctx.start_flag) == 0 {
	}
	for i in 0 .. ctx.n_pairs {
		m := ctx.st.create_simple_type_mapper(ctx.srcs[i], ctx.tgts[i])
		unsafe {
			ctx.out[ctx.tid * ctx.n_pairs + i] = u32(m)
		}
	}
}

struct MergedRaceCtx {
mut:
	st      &checker.TypeStore = unsafe { nil }
	ready   &u64               = unsafe { nil }
	start_flag &u64               = unsafe { nil }
	m1s     []checker.MapperId
	m2s     []checker.MapperId
	out     &u32 = unsafe { nil }
	n_pairs int
	tid     int
}

fn merged_mapper_race_worker(mut ctx MergedRaceCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mem.atomic_fetch_add_rlx_u64(ctx.ready, 1)
	for mem.atomic_load_acq_u64(ctx.start_flag) == 0 {
	}
	for i in 0 .. ctx.n_pairs {
		m := ctx.st.combine_type_mappers(ctx.m1s[i], ctx.m2s[i])
		unsafe {
			ctx.out[ctx.tid * ctx.n_pairs + i] = u32(m)
		}
	}
}

struct ArrayRaceCtx {
mut:
	st      &checker.TypeStore = unsafe { nil }
	ready   &u64               = unsafe { nil }
	start_flag &u64               = unsafe { nil }
	srcs    [][]mem.TypeId
	tgts    [][]mem.TypeId
	out     &u32 = unsafe { nil }
	n_cases int
	tid     int
}

fn array_mapper_race_worker(mut ctx ArrayRaceCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mem.atomic_fetch_add_rlx_u64(ctx.ready, 1)
	for mem.atomic_load_acq_u64(ctx.start_flag) == 0 {
	}
	// Repeat each call 3 times so array_mapper_l1 hits are also exercised under TSan.
	for rep in 0 .. 3 {
		for i in 0 .. ctx.n_cases {
			m := ctx.st.create_type_mapper(ctx.srcs[i], ctx.tgts[i])
			if rep == 0 {
				unsafe {
					ctx.out[ctx.tid * ctx.n_cases + i] = u32(m)
				}
			} else {
				prev := unsafe { ctx.out[ctx.tid * ctx.n_cases + i] }
				assert u32(m) == prev
			}
		}
	}
}

struct CollisionWorkerCtx {
mut:
	st  &checker.TypeStore = unsafe { nil }
	src []mem.TypeId
	tgt []mem.TypeId
	out u32
}

fn collision_worker(mut ctx CollisionWorkerCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	ctx.out = u32(ctx.st.create_type_mapper(ctx.src, ctx.tgt))
}

fn array_mapper_hash2(s0 mem.TypeId, t0 mem.TypeId, s1 mem.TypeId, t1 mem.TypeId) u64 {
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(2)
	h ^= (u64(s0) << 32) | u64(t0)
	h *= u64(0xbf58_476d_1ce4_e5b9)
	h ^= (u64(s1) << 32) | u64(t1)
	h *= u64(0xbf58_476d_1ce4_e5b9)
	h ^= h >> 31
	if h <= 1 {
		h ^= u64(0x9e37_79b9_7f4a_7c15)
	}
	return h
}

fn count_written_mappers(st &checker.TypeStore) u32 {
	mut n := u32(0)
	total := st.mappers.count()
	for id := u32(1); id <= total; id++ {
		md := st.mappers.get(id)
		if md.val0() != 0 || md.val1 != 0 {
			n++
		}
	}
	return n
}

fn test_p15_simple_and_merged_mappers_canonical_race() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	defer {
		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}

	n_workers := 8
	n_simple := 64
	mut srcs := []mem.TypeId{cap: n_simple}
	mut tgts := []mem.TypeId{cap: n_simple}
	for i in 0 .. n_simple {
		srcs << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		tgts << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		_ = i
	}

	before_simple := count_written_mappers(st)
	mut ready := u64(0)
	mut start_flag := u64(0)
	mut simple_out := []u32{len: n_workers * n_simple}
	mut wg := sync.new_waitgroup()
	wg.add(n_workers)
	for tid in 0 .. n_workers {
		mut ctx := &SimpleRaceCtx{
			st:      st
			ready:   &ready
			start_flag: &start_flag
			srcs:    srcs
			tgts:    tgts
			out:     unsafe { &simple_out[0] }
			n_pairs: n_simple
			tid:     tid
		}
		spawn simple_mapper_race_worker(mut ctx, mut wg)
	}
	for mem.atomic_load_acq_u64(&ready) < u64(n_workers) {
	}
	mem.atomic_store_rel_u64(&start_flag, 1)
	wg.wait()

	after_simple := count_written_mappers(st)
	// insert_or_get_hashed is kept on simple/merged mappers after ABBA showed
	// reserve_or_get_hashed regressed all 4 repos by +1.0%..+2.1% to save ~45 KB.
	// Verify every racing thread observes the same canonical MapperId per key.
	assert after_simple - before_simple >= u32(n_simple)
	for i in 0 .. n_simple {
		canon := simple_out[i]
		assert canon != 0
		for tid in 1 .. n_workers {
			assert simple_out[tid * n_simple + i] == canon
		}
		assert st.map_type_param(checker.MapperId(canon), srcs[i]) == tgts[i]
	}

	// Race combine_type_mappers across 8 threads on 32 distinct pairs.
	n_merged := 32
	mut m1s := []checker.MapperId{cap: n_merged}
	mut m2s := []checker.MapperId{cap: n_merged}
	for i in 0 .. n_merged {
		m1s << checker.MapperId(simple_out[i * 2])
		m2s << checker.MapperId(simple_out[i * 2 + 1])
	}
	before_merged := count_written_mappers(st)
	ready = 0
	start_flag = 0
	mut merged_out := []u32{len: n_workers * n_merged}
	wg.add(n_workers)
	for tid in 0 .. n_workers {
		mut ctx := &MergedRaceCtx{
			st:      st
			ready:   &ready
			start_flag: &start_flag
			m1s:     m1s
			m2s:     m2s
			out:     unsafe { &merged_out[0] }
			n_pairs: n_merged
			tid:     tid
		}
		spawn merged_mapper_race_worker(mut ctx, mut wg)
	}
	for mem.atomic_load_acq_u64(&ready) < u64(n_workers) {
	}
	mem.atomic_store_rel_u64(&start_flag, 1)
	wg.wait()

	after_merged := count_written_mappers(st)
	assert after_merged - before_merged >= u32(n_merged)
	for i in 0 .. n_merged {
		canon := merged_out[i]
		assert canon != 0
		for tid in 1 .. n_workers {
			assert merged_out[tid * n_merged + i] == canon
		}
		assert st.map_type_param(checker.MapperId(canon), srcs[i * 2]) == tgts[i * 2]
		assert st.map_type_param(checker.MapperId(canon), srcs[i * 2 + 1]) == tgts[i * 2 + 1]
	}
}

fn test_p15_array_mapper_l1_shared_race_and_collision_dedup() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	defer {
		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}

	mut tps := []mem.TypeId{cap: 32}
	mut objs := []mem.TypeId{cap: 32}
	for _ in 0 .. 32 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		objs << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
	}

	// Build cases for n=2, n=3, and n=5 (create_type_mapper_many).
	mut srcs := [][]mem.TypeId{}
	mut tgts := [][]mem.TypeId{}
	for k in 0 .. 12 {
		n := if k < 4 {
			2
		} else if k < 8 {
			3
		} else {
			5
		}
		mut s := []mem.TypeId{cap: n}
		mut t := []mem.TypeId{cap: n}
		for j in 0 .. n {
			s << tps[(k + j) % 24]
			t << objs[(k + j * 2) % 24]
		}
		srcs << s
		tgts << t
	}

	before := count_written_mappers(st)
	assert isnil(st.shared_array_mapper)
	n_workers := 8
	mut ready := u64(0)
	mut start_flag := u64(0)
	mut out := []u32{len: n_workers * srcs.len}
	mut wg := sync.new_waitgroup()
	wg.add(n_workers)
	for tid in 0 .. n_workers {
		mut ctx := &ArrayRaceCtx{
			st:      st
			ready:   &ready
			start_flag: &start_flag
			srcs:    srcs
			tgts:    tgts
			out:     unsafe { &out[0] }
			n_cases: srcs.len
			tid:     tid
		}
		spawn array_mapper_race_worker(mut ctx, mut wg)
	}
	for mem.atomic_load_acq_u64(&ready) < u64(n_workers) {
	}
	mem.atomic_store_rel_u64(&start_flag, 1)
	wg.wait()

	assert count_written_mappers(st) - before == u32(srcs.len)
	assert isnil(st.shared_array_mapper)
	for i in 0 .. srcs.len {
		canon := out[i]
		assert canon != 0
		for tid in 1 .. n_workers {
			assert out[tid * srcs.len + i] == canon
		}
		for j in 0 .. srcs[i].len {
			assert st.map_type_param(checker.MapperId(canon), srcs[i][j]) == tgts[i][j]
		}
	}

	// Simulate an exact 64-bit hash collision in fast_array_mapper and verify
	// two cold worker lanes deduplicate via lazy shared_array_mapper instead of leaking.
	dummy_src := [tps[25], tps[26]]
	dummy_tgt := [objs[25], objs[26]]
	dummy_mid := st.create_type_mapper(dummy_src, dummy_tgt)
	col_src := [tps[27], tps[28]]
	col_tgt := [objs[27], objs[28]]
	col_h := array_mapper_hash2(col_src[0], col_tgt[0], col_src[1], col_tgt[1])
	prev_val := st.fast_array_mapper.insert_or_get_hashed(col_h, checker.fast_pair_hash(col_h),
		u32(dummy_mid))
	assert prev_val == u32(dummy_mid)

	before_col := count_written_mappers(st)
	mut c1 := &CollisionWorkerCtx{
		st:  st
		src: col_src
		tgt: col_tgt
	}
	mut c2 := &CollisionWorkerCtx{
		st:  st
		src: col_src
		tgt: col_tgt
	}
	// Run sequentially on two fresh threads so both have cold array_mapper_l1 slots.
	wg.add(1)
	spawn collision_worker(mut c1, mut wg)
	wg.wait()
	wg.add(1)
	spawn collision_worker(mut c2, mut wg)
	wg.wait()

	assert !isnil(st.shared_array_mapper)
	assert c1.out != 0
	assert c1.out != u32(dummy_mid)
	assert c2.out == c1.out
	assert count_written_mappers(st) - before_col == 1
	assert st.map_type_param(checker.MapperId(c1.out), col_src[0]) == col_tgt[0]
	assert st.map_type_param(checker.MapperId(c1.out), col_src[1]) == col_tgt[1]
	assert st.map_type_param(dummy_mid, dummy_src[0]) == dummy_tgt[0]
	assert st.map_type_param(dummy_mid, dummy_src[1]) == dummy_tgt[1]
}

struct SlabCopyWorkerCtx {
mut:
	slab &checker.FlatSlab[checker.PropertyInfo] = unsafe { nil }
	tid  u32
}

fn slab_copy_worker(mut ctx SlabCopyWorkerCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	lens := [1, 2, 3, 4, 5, 7, 8, 16, 32, 64, 102, 103, 128, 257]
	mut buf := []checker.PropertyInfo{len: 257}
	for iter, n in lens {
		seed := ctx.tid * u32(10000) + u32(iter) * u32(500) + u32(1)
		for i in 0 .. n {
			buf[i] = checker.PropertyInfo{
				name_atom:           mem.AtomId(seed + u32(i))
				symbol:              checker.GlobalSymbolId(ctx.tid + u32(10))
				prop_type:           mem.TypeId(seed + u32(i) + u32(13))
				decl_file_and_flags: u32(i) ^ (ctx.tid << 16)
				aux_id:              (seed + u32(i)) ^ u32(0xa5a5_3c3c)
			}
		}
		start, ln := unsafe { ctx.slab.alloc_slice_raw(&buf[0], n) }
		assert ln == u32(n)
		for i in 0 .. n {
			got := ctx.slab.get(start + u32(i))
			exp := buf[i]
			assert got.name_atom == exp.name_atom
			assert got.symbol == exp.symbol
			assert got.prop_type == exp.prop_type
			assert got.decl_file_and_flags == exp.decl_file_and_flags
			assert got.aux_id == exp.aux_id
		}
	}
}

fn test_p15_flat_slab_alloc_slice_raw_memcpy_and_tiers() {
	lens := [0, 1, 2, 3, 4, 5, 7, 8, 16, 32, 64, 102, 103, 128, 257]
	mut buf := []checker.PropertyInfo{len: 257}
	for i in 0 .. 257 {
		buf[i] = checker.PropertyInfo{
			name_atom:           mem.AtomId(i + 1)
			symbol:              checker.GlobalSymbolId(i + 100)
			prop_type:           mem.TypeId(i + 1000)
			decl_file_and_flags: u32(i * 3)
			aux_id:              u32(i) ^ u32(0x1234_5678)
		}
	}
	mut local_slab := checker.new_flat_slab[checker.PropertyInfo](false, 4 * 1024 * 1024,
		64 * 1024)
	defer {
		local_slab.free()
	}
	for n in lens {
		st_idx, ln := unsafe { local_slab.alloc_slice_raw(&buf[0], n) }
		assert ln == u32(n)
		if n == 0 {
			assert st_idx == 0
			continue
		}
		for i in 0 .. n {
			got := local_slab.get(st_idx + u32(i))
			exp := buf[i]
			assert got.name_atom == exp.name_atom
			assert got.symbol == exp.symbol
			assert got.prop_type == exp.prop_type
			assert got.decl_file_and_flags == exp.decl_file_and_flags
			assert got.aux_id == exp.aux_id
		}
	}

	mut shared_slab := checker.new_flat_slab[checker.PropertyInfo](true, 16 * 1024 * 1024,
		64 * 1024)
	defer {
		shared_slab.free()
	}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for tid in 0 .. 8 {
		mut ctx := &SlabCopyWorkerCtx{
			slab: &shared_slab
			tid:  u32(tid)
		}
		spawn slab_copy_worker(mut ctx, mut wg)
	}
	wg.wait()

	// Verify med (excalidraw) and xl (t3-server) tiers remain right-sized at 131K / 262K.
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st_med := checker.new_type_store_sized(true, atoms, 250_000)
	assert st_med.fast_members_cache.alloc_bytes() == u64(131_072) * 16
	assert st_med.shared_resolved_sym_cache.alloc_bytes() == u64(262_144) * 16
	st_med.free()
	unsafe {
		free(st_med)
	}
	mut st_xl := checker.new_type_store_sized(true, atoms, 979_000)
	assert st_xl.shared_anon_obj_cache.alloc_bytes() == u64(262_144) * 16
	st_xl.free()
	unsafe {
		free(st_xl)
	}
}
