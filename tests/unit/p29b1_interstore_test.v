module p29b1_interstore_test

import src.checker
import src.mem
import sync

struct InterPropRaceCtx {
mut:
	st          &checker.TypeStore = unsafe { nil }
	start_gate  u64
	shared_ty   mem.TypeId
	shared_atom u32
	n_workers   int
	per_worker  int
	errors      u64
	win_sym     u64
}

fn props_equal(a checker.PropertyInfo, b checker.PropertyInfo) bool {
	return a.name_atom == b.name_atom && a.symbol == b.symbol && a.prop_type == b.prop_type
		&& a.decl_file_and_flags == b.decl_file_and_flags && a.aux_id == b.aux_id
}

fn inter_prop_race_worker(ctx_ptr &InterPropRaceCtx, worker_id int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut ctx := unsafe { ctx_ptr }
	mut st := ctx.st
	_ = mem.atomic_fetch_add_rlx_u64(&ctx.start_gate, 1)
	for mem.atomic_load_acq_u64(&ctx.start_gate) < u64(ctx.n_workers) {
		mem.cpu_pause()
	}

	// 1) All 8 threads race on lazy-init and the exact same (ty, atom) key.
	sym_mine := checker.GlobalSymbolId(10_000 + worker_id)
	p_shared := st.make_prop(mem.AtomId(ctx.shared_atom), sym_mine, st.string_type,
		st.number_type, checker.prop_flag_readonly, 3, mem.NodeId(100 + worker_id))
	st.set_intersection_property_cached(ctx.shared_ty, ctx.shared_atom, p_shared)
	hit0, got0 := st.get_intersection_property_cached(ctx.shared_ty, ctx.shared_atom)
	if !hit0 || got0.symbol < 10_000 || got0.symbol >= u32(10_000 + ctx.n_workers)
		|| got0.name_atom != mem.AtomId(ctx.shared_atom) || got0.prop_type != st.string_type
		|| st.prop_write_type(got0) != st.number_type || !got0.is_readonly() {
		_ = mem.atomic_fetch_add_rlx_u64(&ctx.errors, 1)
	}
	prev_win := mem.atomic_load_acq_u64(&ctx.win_sym)
	if prev_win == 0 {
		_ = mem.atomic_cas_acq_rel_u64(&ctx.win_sym, 0, u64(got0.symbol))
	} else if prev_win != u64(got0.symbol) {
		_ = mem.atomic_fetch_add_rlx_u64(&ctx.errors, 1)
	}

	// 2) Concurrent writers on overlapping + disjoint keys, interleaved with readers.
	for i in 0 .. ctx.per_worker {
		// Disjoint per-worker key (exercises TLS slab lanes and ensure_committed_sync)
		ty_d := mem.TypeId(1000 + worker_id * 1000 + i)
		atom_d := u32(2000 + i)
		pd := if (i & 3) == 0 {
			st.make_prop(mem.AtomId(atom_d), u32(worker_id * 10000 + i + 1), st.boolean_type,
				st.string_type, checker.prop_flag_optional, mem.FileId(worker_id + 1),
				mem.NodeId(500 + i))
		} else {
			checker.make_simple_prop(mem.AtomId(atom_d), u32(worker_id * 10000 + i + 1),
				st.number_type, checker.prop_flag_readonly, mem.FileId(worker_id + 1),
				mem.NodeId(500 + i))
		}
		st.set_intersection_property_cached(ty_d, atom_d, pd)
		hd, gd := st.get_intersection_property_cached(ty_d, atom_d)
		if hd {
			if !props_equal(gd, pd) || st.prop_write_type(gd) != st.prop_write_type(pd)
				|| st.prop_decl_node(gd) != st.prop_decl_node(pd) {
				_ = mem.atomic_fetch_add_rlx_u64(&ctx.errors, 1)
			}
		}

		// Overlapping key raced by all workers
		ty_o := mem.TypeId(500_000 + (i % 64))
		atom_o := u32(700_000 + (i % 64))
		po := checker.make_simple_prop(mem.AtomId(atom_o), u32(900_000 + worker_id * 100 + (i % 64)),
			st.string_type, 0, 5, mem.NodeId(800 + (i % 64)))
		st.set_intersection_property_cached(ty_o, atom_o, po)
		ho, got_o := st.get_intersection_property_cached(ty_o, atom_o)
		if ho {
			if got_o.name_atom != mem.AtomId(atom_o) || got_o.prop_type != st.string_type
				|| got_o.decl_file() != 5
				|| st.prop_decl_node(got_o) != mem.NodeId(800 + (i % 64))
				|| got_o.symbol < 900_000 {
				_ = mem.atomic_fetch_add_rlx_u64(&ctx.errors, 1)
			}
		}
	}
}

fn test_p29b1_lazy_zero_alloc_and_st_mode() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// Non-shared ST mode: never allocates on reads or writes.
	mut st_local := checker.new_type_store_sized(false, atoms, 1024)
	p := checker.make_simple_prop(mem.AtomId(42), 11, st_local.string_type, 0, 1, 10)
	hit0, _ := st_local.get_intersection_property_cached(mem.TypeId(7), 42)
	assert !hit0
	assert !st_local.inter_prop_store_allocated()
	assert st_local.inter_prop_store_bytes() == 0
	st_local.set_intersection_property_cached(mem.TypeId(7), 42, p)
	assert !st_local.inter_prop_store_allocated()
	assert st_local.inter_prop_store_bytes() == 0
	assert st_local.inter_prop_store_count() == 0
	hit1, _ := st_local.get_intersection_property_cached(mem.TypeId(7), 42)
	assert !hit1
	st_local.free()
	unsafe {
		free(st_local)
	}

	// Shared mode: zero allocation before first write (including after misses and (0,0) sentinel).
	mut st := checker.new_type_store_sized(true, atoms, 1024)
	assert !st.inter_prop_store_allocated()
	assert st.inter_prop_store_bytes() == 0
	hm0, _ := st.get_intersection_property_cached(mem.TypeId(7), 42)
	assert !hm0
	assert !st.inter_prop_store_allocated()
	st.set_intersection_property_cached(mem.TypeId(0), 0, p)
	assert !st.inter_prop_store_allocated()

	// First real write allocates exactly 1 MiB (65536 slots -> 16384 buckets * 64B).
	st.set_intersection_property_cached(mem.TypeId(7), 42, p)
	assert st.inter_prop_store_allocated()
	assert st.inter_prop_store_bytes() == 1048576
	assert st.inter_prop_store_count() == 1

	st.free()
	unsafe {
		free(st)
	}
}

fn test_p29b1_hit_miss_write_once_and_write_type() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 1024)
	ty := mem.TypeId(123)
	atom := atoms.intern('propA')

	h0, _ := st.get_intersection_property_cached(ty, atom)
	assert !h0

	p1 := checker.make_simple_prop(atom, 101, st.string_type, checker.prop_flag_optional,
		2, 55)
	p2 := checker.make_simple_prop(atom, 202, st.number_type, checker.prop_flag_readonly,
		3, 66)
	props_before := st.props.count()
	st.set_intersection_property_cached(ty, atom, p1)
	props_after_p1 := st.props.count()
	assert props_after_p1 >= props_before + 1

	h1, g1 := st.get_intersection_property_cached(ty, atom)
	assert h1
	assert props_equal(g1, p1)

	// Duplicate set follows FastSharedPairCache write-once semantics (first writer wins)
	// and allocates zero additional st.props slots (even across > props_batch=64 retries).
	for _ in 0 .. 100 {
		st.set_intersection_property_cached(ty, atom, p2)
	}
	assert st.props.count() == props_after_p1
	h2, g2 := st.get_intersection_property_cached(ty, atom)
	assert h2
	assert props_equal(g2, p1)

	// Property with distinct write_type round-trips through st.prop_extras intact.
	atom_rw := atoms.intern('propRW')
	p_rw := st.make_prop(atom_rw, 303, st.string_type, st.number_type, checker.prop_flag_readonly,
		4, 77)
	assert p_rw.has_write()
	st.set_intersection_property_cached(ty, atom_rw, p_rw)
	hrw, grw := st.get_intersection_property_cached(ty, atom_rw)
	assert hrw
	assert props_equal(grw, p_rw)
	assert st.prop_write_type(grw) == st.number_type
	assert st.prop_decl_node(grw) == 77

	st.free()
	unsafe {
		free(st)
	}
}

fn test_p29b1_key_boundary_collision_resistance() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 1024)

	tys := [
		mem.TypeId(1),
		mem.TypeId(0),
		mem.TypeId(1),
		mem.TypeId(2),
		mem.TypeId(0xffff_ffff),
		mem.TypeId(0),
		mem.TypeId(0xffff_ffff),
		mem.TypeId(0x8000_0000),
		mem.TypeId(0),
		mem.TypeId(0x8000_0000),
		mem.TypeId(0x0001_0002),
		mem.TypeId(0x0003_0004),
	]
	atms := [
		u32(0),
		u32(1),
		u32(2),
		u32(1),
		u32(0),
		u32(0xffff_ffff),
		u32(0xffff_ffff),
		u32(0),
		u32(0x8000_0000),
		u32(0x8000_0000),
		u32(0x0003_0004),
		u32(0x0001_0002),
	]

	for i in 0 .. tys.len {
		p := checker.make_simple_prop(mem.AtomId(atms[i]), u32(500 + i), st.string_type,
			u8(i & 3), mem.FileId(i + 1), mem.NodeId(1000 + i))
		st.set_intersection_property_cached(tys[i], atms[i], p)
	}
	for i in 0 .. tys.len {
		h, g := st.get_intersection_property_cached(tys[i], atms[i])
		assert h
		assert g.symbol == u32(500 + i)
		assert g.name_atom == mem.AtomId(atms[i])
		assert g.decl_file() == mem.FileId(i + 1)
		assert st.prop_decl_node(g) == mem.NodeId(1000 + i)
	}
	// Key (0, 0) is the empty-slot sentinel and must always miss without poisoning others.
	p_zero := checker.make_simple_prop(mem.AtomId(0), 9999, st.number_type, 0, 9, 9999)
	st.set_intersection_property_cached(mem.TypeId(0), 0, p_zero)
	hz, _ := st.get_intersection_property_cached(mem.TypeId(0), 0)
	assert !hz

	unsafe {
		tys.free()
		atms.free()
	}
	st.free()
	unsafe {
		free(st)
	}
}

fn test_p29b1_nospill_saturation_bucket_and_table() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 10_000)

	// Deterministic 5-way single-bucket saturation on bucket 0 (mask = 16383).
	bucket_mask := u64(16383)
	mut colliding_tys := []mem.TypeId{}
	mut colliding_atoms := []u32{}
	mut candidate := u32(1)
	for colliding_tys.len < 7 {
		ty := mem.TypeId(candidate)
		atom := u32(77)
		key := (u64(u32(ty)) << 32) | u64(atom)
		if (checker.fast_pair_hash(key) & bucket_mask) == 0 {
			colliding_tys << ty
			colliding_atoms << atom
		}
		candidate++
	}
	props_before := st.props.count()
	for i in 0 .. 5 {
		p := checker.make_simple_prop(mem.AtomId(colliding_atoms[i]), u32(700 + i),
			st.number_type, 0, 1, mem.NodeId(700 + i))
		st.set_intersection_property_cached(colliding_tys[i], colliding_atoms[i], p)
	}
	props_after_5 := st.props.count()
	assert props_after_5 >= props_before + 5
	assert st.inter_prop_store_count() == 5

	// Keys 6 and 7 hit the full 5-way bucket: must not spill and must not allocate
	// any st.props slots (repeat > props_batch=64 times to catch even batched leaks).
	for _ in 0 .. 40 {
		for i in 5 .. 7 {
			p := checker.make_simple_prop(mem.AtomId(colliding_atoms[i]), u32(700 + i),
				st.number_type, 0, 1, mem.NodeId(700 + i))
			st.set_intersection_property_cached(colliding_tys[i], colliding_atoms[i],
				p)
		}
	}
	assert st.inter_prop_store_count() == 5
	assert st.props.count() == props_after_5
	for i in 0 .. 5 {
		h, g := st.get_intersection_property_cached(colliding_tys[i], colliding_atoms[i])
		assert h
		assert g.symbol == u32(700 + i)
	}
	for i in 5 .. 7 {
		h, _ := st.get_intersection_property_cached(colliding_tys[i], colliding_atoms[i])
		assert !h
	}
	// Re-inserting accepted keys keeps first writer and allocates zero props.
	p_dup := checker.make_simple_prop(mem.AtomId(colliding_atoms[0]), 999, st.boolean_type,
		0, 2, 999)
	for _ in 0 .. 100 {
		st.set_intersection_property_cached(colliding_tys[0], colliding_atoms[0], p_dup)
	}
	assert st.props.count() == props_after_5
	h0, g0 := st.get_intersection_property_cached(colliding_tys[0], colliding_atoms[0])
	assert h0 && g0.symbol == 700

	// Table-wide saturation: inserting 150,000 keys stays capped at <= 81,920 slots
	// with zero spill and zero wasted st.props entries (allowing up to 1 TLS batch of 64).
	base_props := st.props.count()
	base_count := st.inter_prop_store_count()
	for i in 0 .. 150_000 {
		ty := mem.TypeId(100_000 + i)
		atom := u32(300_000 + (i & 0x7fff))
		p := checker.make_simple_prop(mem.AtomId(atom), u32(1000 + i), st.string_type,
			0, 1, mem.NodeId(i))
		st.set_intersection_property_cached(ty, atom, p)
	}
	final_count := st.inter_prop_store_count()
	props_after_pass1 := st.props.count()
	inserted := final_count - base_count
	assert final_count <= 81_920
	assert st.inter_prop_store_bytes() == 1048576
	assert props_after_pass1 - base_props <= u32(inserted + 64)
	// Second pass over all 150,000 keys (duplicates + saturated misses) allocates 0 props.
	for i in 0 .. 150_000 {
		ty := mem.TypeId(100_000 + i)
		atom := u32(300_000 + (i & 0x7fff))
		p := checker.make_simple_prop(mem.AtomId(atom), u32(9_000_000 + i), st.boolean_type,
			0, 2, mem.NodeId(i))
		st.set_intersection_property_cached(ty, atom, p)
	}
	assert st.props.count() == props_after_pass1
	assert st.inter_prop_store_count() == final_count
	mut hits := 0
	for i in 0 .. 150_000 {
		ty := mem.TypeId(100_000 + i)
		atom := u32(300_000 + (i & 0x7fff))
		h, g := st.get_intersection_property_cached(ty, atom)
		if h {
			assert g.symbol == u32(1000 + i)
			hits++
		}
	}
	assert u64(hits) == inserted
	unsafe {
		colliding_tys.free()
		colliding_atoms.free()
	}

	st.free()
	unsafe {
		free(st)
	}
}

fn test_p29b1_8thread_concurrent_rw_and_lazy_init() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 10_000)
	assert !st.inter_prop_store_allocated()

	n_workers := 8
	mut ctx := &InterPropRaceCtx{
		st:          st
		shared_ty:   mem.TypeId(4242)
		shared_atom: 8888
		n_workers:   n_workers
		per_worker:  500
	}
	mut wg := sync.new_waitgroup()
	wg.add(n_workers)
	for w in 0 .. n_workers {
		spawn inter_prop_race_worker(ctx, w, mut wg)
	}
	wg.wait()

	assert mem.atomic_load_acq_u64(&ctx.errors) == 0
	assert st.inter_prop_store_allocated()
	assert st.inter_prop_store_bytes() == 1048576
	win_sym := mem.atomic_load_acq_u64(&ctx.win_sym)
	assert win_sym >= 10_000 && win_sym < u64(10_000 + n_workers)
	h_sh, g_sh := st.get_intersection_property_cached(ctx.shared_ty, ctx.shared_atom)
	assert h_sh && u64(g_sh.symbol) == win_sym

	unsafe {
		free(ctx)
	}
	st.free()
	unsafe {
		free(st)
	}
}
