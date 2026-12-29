module m4_checker_store_w68_test

import src.checker
import src.mem
import sync

fn w68_fspc_worker(mut c checker.FastSharedPairCache, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in u64(1) .. u64(300) {
		k := u64(w + 1) * 100_000 + i
		got := c.insert_or_get(k, u32(k))
		assert got == u32(k)
		if i % 2 == 0 {
			hk := k + 5_000_000
			fh := checker.fast_pair_hash(hk)
			c.put_hashed(hk, fh, u32(hk))
		}
		if i % 5 == 0 {
			// Exercise contended shared key path across all workers
			sk := u64(777_000) + i
			fh := checker.fast_pair_hash(sk)
			sv := c.insert_or_get_hashed(sk, fh, u32(sk))
			assert sv == u32(sk)
		}
	}
	for i in u64(1) .. u64(300) {
		k := u64(w + 1) * 100_000 + i
		assert (c.get(k) or { u32(0) }) == u32(k)
		if i % 2 == 0 {
			hk := k + 5_000_000
			fh := checker.fast_pair_hash(hk)
			assert (c.get_with_hash(hk, fh) or { u32(0) }) == u32(hk)
		}
	}
}

fn test_w68_mmap_fast_shared_pair_cache_thresholds_and_concurrency() {
	for cap_slots in [2048, 4096, 32_768, 262_144, 524_288] {
		mut c := checker.new_fast_shared_pair_cache_with_overflow(cap_slots)
		assert c.alloc_bytes() == u64(cap_slots) * 16
		assert c.get(0) == none
		assert c.get(12345) == none
		assert c.count() == 0

		mut wg := sync.new_waitgroup()
		wg.add(4)
		for w in 0 .. 4 {
			spawn w68_fspc_worker(mut c, w, mut wg)
		}
		wg.wait()
		c.reclaim_retired()

		for w in 0 .. 4 {
			for i in u64(1) .. u64(300) {
				k := u64(w + 1) * 100_000 + i
				assert (c.get(k) or { u32(0) }) == u32(k)
				if i % 2 == 0 {
					hk := k + 5_000_000
					assert (c.get(hk) or { u32(0) }) == u32(hk)
				}
			}
		}
		// 4 workers * (299 unique + 149 put_hashed) + 59 shared keys
		assert c.count() == u64(4 * (299 + 149) + 59)
		c.free()
		unsafe {
			free(c)
			free(wg)
		}
	}

	// Verify nospill path at mmap threshold (4096 slots)
	mut ns := checker.new_fast_shared_pair_cache_nospill(4096)
	assert ns.alloc_bytes() == u64(4096) * 16
	assert ns.get(99) == none
	assert ns.insert_or_get(99, 42) == 42
	assert (ns.get(99) or { u32(0) }) == 42
	assert ns.count() == 1
	ns.free()
	unsafe {
		free(ns)
	}
}

fn w68_cmp_type_id(a mem.TypeId, b mem.TypeId, _ voidptr) int {
	if u32(a) < u32(b) {
		return -1
	}
	if u32(a) > u32(b) {
		return 1
	}
	return 0
}

fn test_w68_merge_sorted_union_runs_edge_cases() {
	// Empty runs slice & all-empty runs
	mut out := []mem.TypeId{}
	checker.merge_sorted_union_runs([]checker.UnionRunSpan{}, []mem.TypeId{}, w68_cmp_type_id,
		unsafe { nil }, mut out)
	assert out.len == 0

	empty_runs := [
		checker.UnionRunSpan{
			start: 0
			len:   0
		},
		checker.UnionRunSpan{
			start: 0
			len:   0
		},
		checker.UnionRunSpan{
			start: 0
			len:   0
		},
	]
	checker.merge_sorted_union_runs(empty_runs, []mem.TypeId{}, w68_cmp_type_id, unsafe { nil }, mut
		out)
	assert out.len == 0
	unsafe {
		empty_runs.free()
		out.free()
	}

	for k in [1, 2, 3, 6, 7, 32, 48] {
		mut items := []mem.TypeId{}
		mut runs := []checker.UnionRunSpan{}
		for r in 0 .. k {
			if r % 5 == 2 {
				runs << checker.UnionRunSpan{
					start: u32(items.len)
					len:   0
				}
				continue
			}
			st := items.len
			for step in 0 .. 4 {
				v := mem.TypeId(u32((r % 3) + step * 2 + 10))
				items << v
				if step == 1 {
					items << v // intra-run duplicate
				}
			}
			runs << checker.UnionRunSpan{
				start: u32(st)
				len:   u32(items.len - st)
			}
		}
		mut merged := []mem.TypeId{cap: items.len}
		checker.merge_sorted_union_runs(runs, items, w68_cmp_type_id, unsafe { nil }, mut
			merged)
		mut prev := u32(0)
		for v in merged {
			assert u32(v) > prev
			prev = u32(v)
		}
		for v in items {
			assert v in merged
		}
		unsafe {
			items.free()
			runs.free()
			merged.free()
		}
	}
}

fn w68_bits_worker(mut st checker.TypeStore, tids []mem.TypeId, sigs []mem.SignatureId, base_prop mem.AtomId, mid u32, w int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. tids.len {
		tid := tids[i]
		if (i + w) % 2 == 0 {
			st.set_tp_var_bits(tid, u8(1 << (i & 3)))
		}
		_ = st.get_tp_var_bits(tid)
		st.set_has_this_type(tid)
		_ = st.has_this_type(tid)
	}
	for i in 0 .. sigs.len {
		sid := sigs[i]
		if (i + w) % 2 == 0 {
			st.set_sig_tp_var_bits(sid, u8(1 << (i & 1)))
		}
		_ = st.get_sig_tp_var_bits(sid)
	}
	rm := st.members.get(mid)
	for _ in 0 .. 20 {
		p := st.find_property_in_members(rm, base_prop) or { panic('missing property') }
		assert p.name_atom == base_prop
	}
}

fn test_w68_concurrent_tp_var_bits_and_prop_lookup() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
		unsafe {
			free(atoms)
		}
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	mut tids := []mem.TypeId{cap: 64}
	mut sigs := []mem.SignatureId{cap: 32}
	for _ in 0 .. 64 {
		tid := st.alloc_raw_type(checker.TypeData{
			flags: .object
		})
		tids << tid
	}
	for _ in 0 .. 32 {
		sid := st.alloc_signature(checker.SignatureData{})
		sigs << sid
	}
	mut props := []checker.PropertyInfo{cap: 40}
	for i in 0 .. 40 {
		pname := 'w68_p_${i}'
		pa := atoms.intern(pname)
		unsafe {
			pname.free()
		}
		props << checker.PropertyInfo{
			name_atom: pa
			prop_type: st.string_type
		}
	}
	mid := unsafe {
		st.find_or_alloc_members_raw(props.data, 40, unsafe { nil }, 0, unsafe { nil },
			0, unsafe { nil }, 0)
	}
	base_prop := props[19].name_atom
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w68_bits_worker(mut st, tids, sigs, base_prop, mid, w, mut wg)
	}
	wg.wait()
	for i in 0 .. tids.len {
		assert st.get_tp_var_bits(tids[i]) == u8(1 << (i & 3))
		assert st.has_this_type(tids[i])
	}
	for i in 0 .. sigs.len {
		assert st.get_sig_tp_var_bits(sigs[i]) == u8(1 << (i & 1))
	}
	unsafe {
		tids.free()
		sigs.free()
		props.free()
		free(wg)
	}
	st.reclaim_retired()
	st.free()
	unsafe {
		free(st)
	}
}
