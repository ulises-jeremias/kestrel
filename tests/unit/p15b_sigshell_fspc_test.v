module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync

struct SigShellCtx {
	env         &checker.ProgramEnv         = unsafe { nil }
	store       &checker.TypeStore          = unsafe { nil }
	sym_cache   &checker.SharedSymbolCache  = unsafe { nil }
	rels        [5]checker.RelationCache
	s1_simple   mem.SignatureId
	s1_prunable mem.SignatureId
	m2_simple   checker.MapperId
	m2_prunable checker.MapperId
	tkey_simple u64
	canon_smp   u32
mut:
	out_simple   [8]u32
	out_prunable [8]u32
}

fn make_empty_sigshell_env() (&checker.ProgramEnv, &ast.SourceFileData, &binder.BoundFile, &mem.AtomTable) {
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/proj/empty.ts'
		path:      '/proj/empty.ts'
	}, 'export const x = 1;'.clone(), .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	sfs := [sf_ptr]
	bfs := [bf_ptr]
	resolved_imports := map[u64]mem.FileId{}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return env, sf_ptr, bf_ptr, atoms
}

fn make_non_generic_sig(mut st checker.TypeStore, ret_ty mem.TypeId, decl_id u32) mem.SignatureId {
	return st.alloc_signature(checker.SignatureData{
		kind:              .call
		file_id:           mem.FileId(1)
		decl_node:         mem.NodeId(decl_id)
		resolved_ret_type: ret_ty
	})
}

fn sigshell_worker(ctx &SigShellCtx, wid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut mc := unsafe { ctx }
	mut c := checker.new_checker(mc.env, mc.store, mc.rels, mc.sym_cache, .fast, false,
		wid, unsafe { nil })
	defer {
		c.free()
		unsafe {
			free(c)
		}
	}
	// Run enough calls with distinct dummy shells to guarantee L1 eviction and exercise
	// both promoted_sig_bits 2nd-touch promotion and shared_sig_inst_cache hits concurrently.
	mut dummy_shells := []mem.SignatureId{cap: 64}
	defer {
		unsafe {
			dummy_shells.free()
		}
	}
	tp_d := mc.store.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	for i in 0 .. 64 {
		ds := make_non_generic_sig(mut mc.store, tp_d, u32(10_000 + wid * 1000 + i))
		dummy_shells << ds
	}
	mut res_s := mem.SignatureId(0)
	mut res_p := mem.SignatureId(0)
	for round in 0 .. 4 {
		r_s := c.instantiate_signature(mc.s1_simple, mc.m2_simple)
		r_p := c.instantiate_signature(mc.s1_prunable, mc.m2_prunable)
		if round == 0 {
			res_s = r_s
			res_p = r_p
		} else {
			assert r_s == res_s
			assert r_p == res_p
		}
		for ds in dummy_shells {
			_ = c.instantiate_signature(ds, mc.m2_simple)
		}
	}
	assert res_s != mem.nil_signature_id
	assert res_p != mem.nil_signature_id
	if mc.canon_smp != 0 {
		assert u32(res_s) == mc.canon_smp
	}
	unsafe {
		mc.out_simple[wid] = u32(res_s)
		mc.out_prunable[wid] = u32(res_p)
	}
}

fn test_p15b_is_med_tier_sizing_and_xl_caps() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// is_small (<= 110K)
	mut st_sm := checker.new_type_store_sized(true, atoms, 50_000)
	assert st_sm.shared_inst_cache.alloc_bytes() == u64(16_384) * 16
	assert st_sm.shared_single_tr_cache.alloc_bytes() == u64(65_536) * 16
	assert st_sm.fast_merged_mapper.alloc_bytes() == u64(16_384) * 16
	st_sm.free()
	unsafe {
		free(st_sm)
	}

	// is_med_lo (110K < size_hint <= 185K)
	mut st_lo := checker.new_type_store_sized(true, atoms, 150_000)
	assert st_lo.shared_inst_cache.alloc_bytes() == u64(32_768) * 16
	assert st_lo.shared_single_tr_cache.alloc_bytes() == u64(65_536) * 16
	assert st_lo.fast_merged_mapper.alloc_bytes() == u64(32_768) * 16
	st_lo.free()
	unsafe {
		free(st_lo)
	}

	// is_med (185K < size_hint <= 600K): no longer inverted below is_med_lo.
	for hint in [250_000, 600_000] {
		mut st_med := checker.new_type_store_sized(true, atoms, hint)
		assert st_med.shared_inst_cache.alloc_bytes() == u64(32_768) * 16
		assert st_med.shared_single_tr_cache.alloc_bytes() == u64(65_536) * 16
		assert st_med.fast_merged_mapper.alloc_bytes() == u64(65_536) * 16
		st_med.free()
		unsafe {
			free(st_med)
		}
	}

	// large (600K < size_hint <= 850K)
	mut st_lg := checker.new_type_store_sized(true, atoms, 700_000)
	assert st_lg.shared_inst_cache.alloc_bytes() == u64(32_768) * 16
	assert st_lg.shared_single_tr_cache.alloc_bytes() == u64(131_072) * 16
	assert st_lg.fast_merged_mapper.alloc_bytes() == u64(65_536) * 16
	st_lg.free()
	unsafe {
		free(st_lg)
	}

	// xl (> 850K): bumped overflowing shared_single_tr_cache & fast_merged_mapper.
	mut st_xl := checker.new_type_store_sized(true, atoms, 1_000_000)
	assert st_xl.shared_inst_cache.alloc_bytes() == u64(65_536) * 16
	assert st_xl.shared_single_tr_cache.alloc_bytes() == u64(262_144) * 16
	assert st_xl.fast_merged_mapper.alloc_bytes() == u64(262_144) * 16
	st_xl.free()
	unsafe {
		free(st_xl)
	}
}

fn test_p15b_sigshell_deferred_promote_shared_hit_and_8_thread_race() {
	mut env, sf_ptr, bf_ptr, atoms := make_empty_sigshell_env()
	defer {
		env.free()
		bf_ptr.free()
		sf_ptr.free()
		unsafe {
			free(bf_ptr)
			free(sf_ptr)
		}
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	mut sym_cache := checker.new_shared_symbol_cache(env.symbols.len)
	rings := mem.alloc_noscan_array[checker.UnionCallRing](8)
	sym_cache.tags[1] = u64(rings)
	sym_cache.tags[2] = u64(8)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache_sized(true, 256)
	}
	defer {
		for i in 0 .. 5 {
			rels[i].free()
		}
		mem.free_noscan(rings)
		sym_cache.free()
		unsafe {
			free(sym_cache)
		}
		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
	}

	tp1 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	tp2 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	tp3 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_type_parameter
		kind:  .type_parameter
	})
	// Non-generic signature whose return type mentions tp1 (so m1 creates a lazy shell,
	// and composing m1 with m2 yields comp = [tp1 -> tp2, tp2 -> string] -> non-generic shell target).
	base_sig := make_non_generic_sig(mut st, tp1, 101)
	m1 := st.create_simple_type_mapper(tp1, tp2)
	m2 := st.create_simple_type_mapper(tp2, st.string_type)
	comp_expected := st.create_type_mapper([tp1, tp2], [st.string_type, st.string_type])
	tkey := (u64(base_sig) << 32) | u64(comp_expected)

	// Also build a prunable .array mapper case (tp3 is unused in base_sig2).
	base_sig2 := make_non_generic_sig(mut st, tp1, 102)
	m1_p := st.create_simple_type_mapper(tp1, tp2)
	m2_p := st.create_type_mapper([tp2, tp3], [st.number_type, st.boolean_type])

	// Worker 0: 1st touch creates s1 and composed shell locally (deferred, NOT yet in shared cache).
	mut c0 := checker.new_checker(env, st, rels, sym_cache, .fast, false, 0, unsafe { nil })
	s1 := c0.instantiate_signature(base_sig, m1)
	s1_p := c0.instantiate_signature(base_sig2, m1_p)
	composed0 := c0.instantiate_signature(s1, m2)
	composed_p0 := c0.instantiate_signature(s1_p, m2_p)
	assert composed0 != mem.nil_signature_id && composed0 != base_sig && composed0 != s1
	assert composed_p0 != mem.nil_signature_id && composed_p0 != base_sig2 && composed_p0 != s1_p
	assert st.shared_sig_inst_cache.get(tkey) == none

	// Build distinct lazy-shell aliases pointing to the exact same (base_sig, m1) / (base_sig2, m1_p)
	// so worker 0 re-enters instantiate_non_generic_shell_target with the same tkey after L1 eviction.
	mut s1_alts := []mem.SignatureId{cap: 64}
	mut s1_p_alts := []mem.SignatureId{cap: 64}
	for i in 0 .. 64 {
		s1_alts << st.alloc_signature(checker.SignatureData{
			kind:              .call
			sig_bits:          checker.sig_bit_lazy_shell
			file_id:           mem.FileId(1)
			decl_node:         mem.NodeId(u32(2000 + i))
			resolved_ret_type: tp1
			target:            base_sig
			mapper:            m1
		})
		s1_p_alts << st.alloc_signature(checker.SignatureData{
			kind:              .call
			sig_bits:          checker.sig_bit_lazy_shell
			file_id:           mem.FileId(1)
			decl_node:         mem.NodeId(u32(3000 + i))
			resolved_ret_type: tp1
			target:            base_sig2
			mapper:            m1_p
		})
	}
	defer {
		unsafe {
			s1_alts.free()
			s1_p_alts.free()
		}
	}
	// Evict tkey from c0.sig_inst_l1 using dummy shells, then invoke a fresh alias s1_alts[k]
	// so sig_inst_cache.get(tkey) hits and promotes tkey via promoted_sig_bits.
	mut promoted := false
	for k in 0 .. 64 {
		for j in 0 .. 64 {
			ds := make_non_generic_sig(mut st, tp1, u32(5000 + k * 100 + j))
			_ = c0.instantiate_signature(ds, m2)
		}
		got_s := c0.instantiate_signature(s1_alts[k], m2)
		assert got_s == composed0
		_ = c0.instantiate_signature(s1_p_alts[k], m2_p)
		if got := st.shared_sig_inst_cache.get(tkey) {
			assert mem.SignatureId(got) == composed0
			promoted = true
			break
		}
	}
	assert promoted, 'expected 2nd local hit in instantiate_non_generic_shell_target to promote tkey'
	c0.free()
	unsafe {
		free(c0)
	}

	// Worker 1 (empty local L1 + sig_inst_cache) MUST hit shared_sig_inst_cache without allocating.
	sigs_before := st.signatures.count()
	mut c1 := checker.new_checker(env, st, rels, sym_cache, .fast, false, 1, unsafe { nil })
	composed1 := c1.instantiate_signature(s1, m2)
	sigs_after := st.signatures.count()
	assert composed1 == composed0
	assert sigs_after == sigs_before, 'expected shared_sig_inst_cache hit to avoid allocating duplicate signature (${sigs_before} -> ${sigs_after})'
	c1.free()
	unsafe {
		free(c1)
	}

	// 8-thread concurrent stress under TSan on both simple and prunable composed lazy shells.
	// Note: s1_prunable races directly across workers; assert every worker returns a valid
	// non-nil lazy shell pointing to base_sig2 (and identical to its own repeated calls).
	ctx := &SigShellCtx{
		env:         env
		store:       st
		sym_cache:   sym_cache
		rels:        rels
		s1_simple:   s1
		s1_prunable: s1_p
		m2_simple:   m2
		m2_prunable: m2_p
		tkey_simple: tkey
		canon_smp:   u32(composed0)
	}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for w in 0 .. 8 {
		spawn sigshell_worker(ctx, w, mut wg)
	}
	wg.wait()
	for w in 0 .. 8 {
		assert ctx.out_simple[w] == u32(composed0)
		assert ctx.out_prunable[w] != 0
		sd_p := st.get_sig(mem.SignatureId(ctx.out_prunable[w]))
		assert sd_p.is_lazy_shell()
		assert sd_p.target == base_sig2
	}
}
