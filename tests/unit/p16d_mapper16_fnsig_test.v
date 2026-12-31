module p16d_mapper16_fnsig_test

import src.checker
import src.mem
import sync

fn make_p16d_sig(mut st checker.TypeStore, ret mem.TypeId, node_id u32) mem.SignatureId {
	return mem.SignatureId(st.signatures.alloc_one(checker.SignatureData{
		kind:              .call
		file_id:           mem.FileId(1)
		decl_node:         mem.NodeId(node_id)
		resolved_ret_type: ret
	}))
}

fn test_p16d_mapper_data_16b_packing() {
	assert sizeof(checker.MapperData) == 16

	kinds := [checker.MapperKind.simple, .array, .merged, .function]
	val0s := [u32(0), u32(1), u32(42), u32(0x1234_5678), checker.mapper_val0_mask]
	val1s := [u32(0), u32(7), u32(0x8000_0001), u32(0xffff_ffff)]
	masks := [u64(0), u64(1), u64(0x0123_4567_89ab_cdef), ~u64(0)]

	for k in kinds {
		for v0 in val0s {
			for v1 in val1s {
				for mask in masks {
					md := checker.make_mapper_data(k, v0, v1, mask)
					assert md.kind() == k
					assert md.val0() == v0
					assert md.val1 == v1
					assert md.sources_mask == mask
					assert md.source() == mem.TypeId(v0)
					assert md.target() == mem.TypeId(v1)
					assert md.list_start() == v0
					assert md.list_len() == v1
					assert md.mapper1() == checker.MapperId(v0)
					assert md.mapper2() == checker.MapperId(v1)
				}
			}
		}
	}

	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(false, atoms, 10_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}

	tp1 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	tp2 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	m_s1 := st.alloc_mapper(checker.make_mapper_data(.simple, u32(tp1), u32(st.string_type),
		0))
	assert st.mapper_sources_mask(m_s1) == (u64(1) << (u32(tp1) & 63))
	assert st.map_type_param(m_s1, tp1) == st.string_type
	assert st.map_type_param(m_s1, tp2) == tp2

	m_s2 := st.alloc_mapper(checker.make_mapper_data(.simple, u32(tp2), u32(st.number_type),
		0))
	m_mrg := st.alloc_mapper(checker.make_mapper_data(.merged, u32(m_s1), u32(m_s2), 0))
	assert st.mapper_sources_mask(m_mrg) == ((u64(1) << (u32(tp1) & 63)) | (u64(1) << (u32(tp2) & 63)))
	assert st.map_type_param(m_mrg, tp1) == st.string_type
	assert st.map_type_param(m_mrg, tp2) == st.number_type

	m_arr := st.create_type_mapper([tp1, tp2], [st.boolean_type, st.void_type])
	md_arr := st.mappers.get(u32(m_arr))
	assert md_arr.kind() == .array
	assert md_arr.list_len() == 2
	m_arr_re := st.alloc_mapper(checker.make_mapper_data(.array, md_arr.list_start(),
		md_arr.list_len(), 0))
	assert st.mapper_sources_mask(m_arr_re) == ((u64(1) << (u32(tp1) & 63)) | (u64(1) << (u32(tp2) & 63)))

	m_fn := st.alloc_mapper(checker.make_mapper_data(.function, checker.mapper_val0_mask,
		99, 0))
	md_fn := st.mappers.get(u32(m_fn))
	assert md_fn.kind() == .function
	assert md_fn.val0() == checker.mapper_val0_mask
	assert md_fn.val1 == 99
	assert md_fn.sources_mask == ~u64(0)
	assert st.map_type_param(m_fn, tp1) == tp1
}

fn test_p16d_fn_types_by_sig_lo_hi_and_dual() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		sig_lo := make_p16d_sig(mut st, st.string_type, 1)
		sig_hi := make_p16d_sig(mut st, st.number_type, 2)
		sig_dual_lh := make_p16d_sig(mut st, st.boolean_type, 3)
		sig_dual_hl := make_p16d_sig(mut st, st.void_type, 4)

		lo_only := st.get_or_create_function_type(sig_lo, checker.of_anonymous)
		assert lo_only != mem.nil_type_id
		assert st.get_or_create_function_type(sig_lo, checker.of_anonymous) == lo_only
		w_lo := unsafe { st.fn_types_by_sig.base[u32(sig_lo)] }
		assert (w_lo & checker.fn_sig_inst_bit) == 0
		assert (w_lo & checker.fn_sig_tid_mask) == u32(lo_only)

		hi_only := st.get_or_create_function_type(sig_hi, checker.of_anonymous | checker.of_instantiated)
		assert hi_only != mem.nil_type_id
		assert st.get_or_create_function_type(sig_hi, checker.of_anonymous | checker.of_instantiated) == hi_only
		w_hi := unsafe { st.fn_types_by_sig.base[u32(sig_hi)] }
		assert (w_hi & checker.fn_sig_inst_bit) != 0
		assert (w_hi & checker.fn_sig_tid_mask) == u32(hi_only)

		if is_shared {
			// Zero dual-entry allocation overhead when no signature has both flag variants.
			assert isnil(st.shared_fn_type_by_sig)
		}

		// Dual: lo first, then hi.
		lh_lo := st.get_or_create_function_type(sig_dual_lh, checker.of_anonymous)
		lh_hi := st.get_or_create_function_type(sig_dual_lh, checker.of_anonymous | checker.of_instantiated)
		assert lh_lo != lh_hi
		assert st.get_or_create_function_type(sig_dual_lh, checker.of_anonymous) == lh_lo
		assert st.get_or_create_function_type(sig_dual_lh, checker.of_anonymous | checker.of_instantiated) == lh_hi
		w_lh := unsafe { st.fn_types_by_sig.base[u32(sig_dual_lh)] }
		assert (w_lh & checker.fn_sig_inst_bit) == 0
		assert (w_lh & checker.fn_sig_tid_mask) == u32(lh_lo)
		d_lh_lo := st.get(lh_lo)
		d_lh_hi := st.get(lh_hi)
		assert d_lh_lo.scalar0 == u32(sig_dual_lh)
		assert d_lh_hi.scalar0 == u32(sig_dual_lh)
		assert (d_lh_lo.object_flags & (checker.of_anonymous | checker.of_instantiated)) == checker.of_anonymous
		assert (d_lh_hi.object_flags & (checker.of_anonymous | checker.of_instantiated)) == (checker.of_anonymous | checker.of_instantiated)
		if is_shared {
			assert !isnil(st.shared_fn_type_by_sig)
			assert st.get_members_id(lh_lo) == st.get_members_id(lh_hi)
		}

		// Dual: hi first, then lo.
		hl_hi := st.get_or_create_function_type(sig_dual_hl, checker.of_anonymous | checker.of_instantiated)
		hl_lo := st.get_or_create_function_type(sig_dual_hl, checker.of_anonymous)
		assert hl_hi != hl_lo
		assert st.get_or_create_function_type(sig_dual_hl, checker.of_anonymous | checker.of_instantiated) == hl_hi
		assert st.get_or_create_function_type(sig_dual_hl, checker.of_anonymous) == hl_lo
		w_hl := unsafe { st.fn_types_by_sig.base[u32(sig_dual_hl)] }
		assert (w_hl & checker.fn_sig_inst_bit) != 0
		assert (w_hl & checker.fn_sig_tid_mask) == u32(hl_hi)
		d_hl_lo := st.get(hl_lo)
		d_hl_hi := st.get(hl_hi)
		assert d_hl_lo.scalar0 == u32(sig_dual_hl)
		assert d_hl_hi.scalar0 == u32(sig_dual_hl)
		assert (d_hl_lo.object_flags & (checker.of_anonymous | checker.of_instantiated)) == checker.of_anonymous
		assert (d_hl_hi.object_flags & (checker.of_anonymous | checker.of_instantiated)) == (checker.of_anonymous | checker.of_instantiated)
		if is_shared {
			assert st.get_members_id(hl_lo) == st.get_members_id(hl_hi)
		}

		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

struct FnSigRaceCtx {
mut:
	st         &checker.TypeStore = unsafe { nil }
	ready      &u64               = unsafe { nil }
	start_flag &u64               = unsafe { nil }
	sigs       []mem.SignatureId
	out_lo     &u32 = unsafe { nil }
	out_hi     &u32 = unsafe { nil }
	tid        int
}

fn fn_sig_race_worker(mut ctx FnSigRaceCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	n := ctx.sigs.len
	mem.atomic_fetch_add_rlx_u64(ctx.ready, 1)
	for mem.atomic_load_acq_u64(ctx.start_flag) == 0 {
		mem.cpu_pause()
	}
	for i in 0 .. n {
		sig := ctx.sigs[i]
		if i < 16 {
			t := ctx.st.get_or_create_function_type(sig, checker.of_anonymous)
			unsafe {
				ctx.out_lo[ctx.tid * n + i] = u32(t)
			}
		} else if i < 32 {
			t := ctx.st.get_or_create_function_type(sig, checker.of_anonymous | checker.of_instantiated)
			unsafe {
				ctx.out_hi[ctx.tid * n + i] = u32(t)
			}
		} else if (ctx.tid & 1) == 0 {
			t_lo := ctx.st.get_or_create_function_type(sig, checker.of_anonymous)
			t_hi := ctx.st.get_or_create_function_type(sig, checker.of_anonymous | checker.of_instantiated)
			unsafe {
				ctx.out_lo[ctx.tid * n + i] = u32(t_lo)
				ctx.out_hi[ctx.tid * n + i] = u32(t_hi)
			}
		} else {
			t_hi := ctx.st.get_or_create_function_type(sig, checker.of_anonymous | checker.of_instantiated)
			t_lo := ctx.st.get_or_create_function_type(sig, checker.of_anonymous)
			unsafe {
				ctx.out_lo[ctx.tid * n + i] = u32(t_lo)
				ctx.out_hi[ctx.tid * n + i] = u32(t_hi)
			}
		}
	}
}

fn test_p16d_fn_types_by_sig_concurrent_dual_race() {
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

	n_sigs := 64
	n_threads := 8
	mut sigs := []mem.SignatureId{cap: n_sigs}
	for i in 0 .. n_sigs {
		sigs << make_p16d_sig(mut st, st.number_type, u32(100 + i))
	}

	mut out_lo := []u32{len: n_threads * n_sigs}
	mut out_hi := []u32{len: n_threads * n_sigs}
	mut ready := u64(0)
	mut start_flag := u64(0)
	mut wg := sync.new_waitgroup()
	wg.add(n_threads)
	for t in 0 .. n_threads {
		mut ctx := &FnSigRaceCtx{
			st:         st
			ready:      &ready
			start_flag: &start_flag
			sigs:       sigs
			out_lo:     unsafe { &out_lo[0] }
			out_hi:     unsafe { &out_hi[0] }
			tid:        t
		}
		spawn fn_sig_race_worker(mut ctx, mut wg)
	}
	for mem.atomic_load_acq_u64(&ready) < u64(n_threads) {
		mem.cpu_pause()
	}
	mem.atomic_store_rel_u64(&start_flag, 1)
	wg.wait()

	for i in 0 .. n_sigs {
		sig := sigs[i]
		if i < 16 {
			canon := out_lo[i]
			assert canon != 0
			for t in 1 .. n_threads {
				assert out_lo[t * n_sigs + i] == canon
			}
			w := unsafe { st.fn_types_by_sig.base[u32(sig)] }
			assert (w & checker.fn_sig_inst_bit) == 0
			assert (w & checker.fn_sig_tid_mask) == canon
		} else if i < 32 {
			canon := out_hi[i]
			assert canon != 0
			for t in 1 .. n_threads {
				assert out_hi[t * n_sigs + i] == canon
			}
			w := unsafe { st.fn_types_by_sig.base[u32(sig)] }
			assert (w & checker.fn_sig_inst_bit) != 0
			assert (w & checker.fn_sig_tid_mask) == canon
		} else {
			canon_lo := out_lo[i]
			canon_hi := out_hi[i]
			assert canon_lo != 0
			assert canon_hi != 0
			assert canon_lo != canon_hi
			for t in 1 .. n_threads {
				assert out_lo[t * n_sigs + i] == canon_lo
				assert out_hi[t * n_sigs + i] == canon_hi
			}
			d_lo := st.get(mem.TypeId(canon_lo))
			d_hi := st.get(mem.TypeId(canon_hi))
			assert d_lo.scalar0 == u32(sig)
			assert d_hi.scalar0 == u32(sig)
			assert (d_lo.object_flags & (checker.of_anonymous | checker.of_instantiated)) == checker.of_anonymous
			assert (d_hi.object_flags & (checker.of_anonymous | checker.of_instantiated)) == (checker.of_anonymous | checker.of_instantiated)
			assert st.get_members_id(mem.TypeId(canon_lo)) == st.get_members_id(mem.TypeId(canon_hi))
		}
	}
}
