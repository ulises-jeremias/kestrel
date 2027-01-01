module p22b_fspc_ttas_sigmem_test

import src.checker
import src.mem
import sync

struct P22bFspcCtx {
	keys []u64
mut:
	cache &checker.FastSharedPairCache = unsafe { nil }
	ok    u64
}

fn p22b_fspc_ttas_worker(ctx &P22bFspcCtx, wid u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut c := unsafe { ctx }
	mut local_ok := true
	for round in 0 .. 16 {
		for idx, k in c.keys {
			h := checker.fast_pair_hash(k)
			proposed := (wid << 20) | u32(round << 12) | u32(idx + 1)
			w := c.cache.insert_or_get_hashed(k, h, proposed)
			if g := c.cache.get_with_hash(k, h) {
				if g != w {
					local_ok = false
				}
			} else {
				local_ok = false
			}
			// Exercise put_hashed_slow on already-claimed slot (must not overwrite canonical winner).
			c.cache.put_hashed(k, h, proposed ^ u32(0x7a5a))
			if g2 := c.cache.get_with_hash(k, h) {
				if g2 != w {
					local_ok = false
				}
			} else {
				local_ok = false
			}
		}
	}
	if local_ok {
		mem.atomic_fetch_add_rlx_u64(&c.ok, 1)
	}
}

fn test_p22b_fspc_ttas_insert_and_put_concurrency() {
	// Small 8-slot cache (2 buckets x 5 ways) with 48 keys forces heavy start_p contention,
	// spill, and overflow under TSan.
	mut cache := checker.new_fast_shared_pair_cache_with_overflow(8)
	defer {
		cache.free()
		unsafe {
			free(cache)
		}
	}
	mut keys := []u64{cap: 48}
	for i in 0 .. 48 {
		keys << u64(0x100 + i * 7)
	}
	ctx := &P22bFspcCtx{
		keys:  keys
		cache: cache
	}
	workers := 8
	mut wg := sync.new_waitgroup()
	wg.add(workers)
	for w in 0 .. workers {
		spawn p22b_fspc_ttas_worker(ctx, u32(w + 1), mut wg)
	}
	wg.wait()
	unsafe {
		free(wg)
	}
	assert mem.atomic_load_acq_u64(&ctx.ok) == u64(workers)
	assert cache.count() == u64(keys.len)
	for k in keys {
		w := cache.get(k) or { panic('missing key ${k}') }
		assert cache.insert_or_get(k, u32(0xdead)) == w
	}
	unsafe {
		keys.free()
	}
}

fn p22b_sigmem_worker(mut st checker.TypeStore, tids []mem.TypeId, sig mem.SignatureId, out &u32, idx int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut first := u32(0)
	for tid in tids {
		rm := st.publish_single_call_sig_member(tid, sig)
		assert rm.call_sigs_len == 1
		assert rm.props_len == 0
		assert rm.ctor_sigs_len == 0
		assert rm.indices_len == 0
		assert st.sig_list_at(rm.call_sigs_start) == sig
		mid := st.get_members_id(tid)
		assert mid != 0
		if first == 0 {
			first = mid
		} else {
			assert mid == first
		}
	}
	unsafe {
		(&u32(out))[idx] = first
	}
}

fn test_p22b_publish_single_call_sig_member_direct_sigmem_no_fmc() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		sig := st.alloc_signature(checker.SignatureData{
			resolved_ret_type: st.string_type
		})
		t_single := st.alloc_raw_type(checker.TypeData{
			flags:        checker.tf_object
			object_flags: checker.of_single_signature_type
			kind:         .object
			scalar0:      u32(sig)
		})
		rm_s := st.publish_single_call_sig_member(t_single, sig)
		first_mid := st.get_members_id(t_single)
		assert first_mid != 0
		assert rm_s.call_sigs_len == 1
		assert st.sig_list_at(rm_s.call_sigs_start) == sig

		// Non-of_single_signature_type objects reuse sig_members_by_sig directly without touching fast_members_cache.
		t_plain1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t_plain2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm1 := st.publish_single_call_sig_member(t_plain1, sig)
		rm2 := st.publish_single_call_sig_member(t_plain2, sig)
		assert rm1 == rm_s
		assert rm2 == rm_s
		assert st.get_members_id(t_plain1) == first_mid
		assert st.get_members_id(t_plain2) == first_mid
		if is_shared {
			assert st.fast_members_cache.count() == 0
		}

		// nil_signature_id still publishes a 1-call-sig entry safely without polluting fast_members_cache.
		t_nil := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm_nil := st.publish_single_call_sig_member(t_nil, mem.nil_signature_id)
		assert rm_nil.call_sigs_len == 1
		assert st.sig_list_at(rm_nil.call_sigs_start) == mem.nil_signature_id
		if is_shared {
			assert st.fast_members_cache.count() == 0
		}

		// Concurrent race on non-of_single_signature_type objects sharing a fresh signature.
		sig2 := st.alloc_signature(checker.SignatureData{
			resolved_ret_type: st.number_type
		})
		mut tids := []mem.TypeId{cap: 16}
		for _ in 0 .. 16 {
			tids << st.alloc_raw_type(checker.TypeData{
				flags: checker.tf_object
				kind:  .object
			})
		}
		if is_shared {
			mut out := [8]u32{}
			mut wg := sync.new_waitgroup()
			wg.add(8)
			for w in 0 .. 8 {
				spawn p22b_sigmem_worker(mut st, tids, sig2, &out[0], w, mut wg)
			}
			wg.wait()
			unsafe {
				free(wg)
			}
			canon := out[0]
			assert canon != 0
			for w in 1 .. 8 {
				assert out[w] == canon
			}
			for tid in tids {
				assert st.get_members_id(tid) == canon
			}
			assert st.fast_members_cache.count() == 0
		} else {
			mut canon := u32(0)
			for tid in tids {
				rm := st.publish_single_call_sig_member(tid, sig2)
				assert rm.call_sigs_len == 1
				mid := st.get_members_id(tid)
				if canon == 0 {
					canon = mid
				} else {
					assert mid == canon
				}
			}
		}

		unsafe {
			tids.free()
		}
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_p22b_store_cache_tier_bounds() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	hints := [50_000, 130_000, 250_000, 700_000, 979_000, 1_500_000]
	exp_fmc := [u64(16_384), 131_072, 131_072, 262_144, 524_288, 524_288]
	exp_dts := [u64(131_072), 131_072, 262_144, 262_144, 262_144, 262_144]
	exp_rsym := [u64(131_072), 131_072, 262_144, 262_144, 262_144, 262_144]
	for i, h in hints {
		mut st := checker.new_type_store_sized(true, atoms, h)
		assert st.shared_members_cache_bytes() == exp_fmc[i] * 16
		assert st.shared_dts_node_types_bytes() == exp_dts[i] * 16
		assert st.shared_resolved_sym_cache.alloc_bytes() == exp_rsym[i] * 16
		st.free()
		unsafe {
			free(st)
		}
	}
}
