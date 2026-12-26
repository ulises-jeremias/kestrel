module mem_diag_fs

import src.mem

fn test_wave42_shared_set_and_map_high_contention_epoch_free() {
	mut sset := mem.new_shared_handle_set_total(32)
	defer {
		sset.free()
	}
	mut pmap := mem.new_shared_pair_map_total(32)
	defer {
		pmap.free()
	}
	mut cancel := mem.new_cancel_token()

	worker := fn (tid int, sset_ptr voidptr, pmap_ptr voidptr, cancel_ptr voidptr) {
		mut s := unsafe { &mem.SharedHandleSet(sset_ptr) }
		mut m := unsafe { &mem.SharedPairMap(pmap_ptr) }
		mut c := unsafe { &mem.CancelToken(cancel_ptr) }
		assert !c.is_cancelled()

		// Interleave reserve_or_get, get_or_insert_ctx, insert_or_get, find_or_insert_ctx across 8 threads.
		for i in 1 .. 1401 {
			key := u64(i) * 2654435761 + 17
			res_v := u32(i + 10)
			got_r := m.reserve_or_get(key, voidptr(&res_v), fn (ctx voidptr) u32 {
				return unsafe { *(&u32(ctx)) }
			})
			assert got_r == res_v

			ctx_k := key ^ u64(0x9e3779b97f4a7c15)
			got_c := m.get_or_insert_ctx(ctx_k, voidptr(&res_v), fn (ctx voidptr) u32 {
				return unsafe { *(&u32(ctx)) } + 5
			})
			assert got_c == res_v + 5

			uniq_k := (u64(tid + 1) << 44) | u64(i)
			assert m.insert_or_get(uniq_k, u32(i)) == u32(i)
			assert (m.get(uniq_k) or { u32(0) }) == u32(i)

			sh := u32(i * 1315423911)
			sv := u32(i * 13 + 9)
			assert s.find_or_insert_ctx(sh, voidptr(&sv), fn (ctx voidptr, val u32) bool {
				return val == unsafe { *(&u32(ctx)) }
			}, fn (ctx voidptr) u32 {
				return unsafe { *(&u32(ctx)) }
			}) == sv
			assert s.contains(sh, sv)

			uh := u32(((tid + 1) << 20) | i)
			uv := u32(uh ^ 0x5a5a5a5a)
			s.insert(uh, uv)

			if i % 300 == 0 {
				s.reclaim_retired()
				m.reclaim_retired()
			}
		}
	}

	mut threads := []thread{}
	for t in 0 .. 8 {
		threads << spawn worker(t, voidptr(sset), voidptr(pmap), voidptr(cancel))
	}
	for th in threads {
		th.wait()
	}

	cancel.cancel()
	assert cancel.is_cancelled()
	cancel.reset()
	assert !cancel.is_cancelled()

	// PairMap: 1400 shared (key) + 1400 shared (ctx_k) + 8*1400 unique = 14000
	assert pmap.count() == 14000
	// HandleSet: 1400 shared + 8*1400 unique = 12600
	assert sset.count() == 12600
	assert pmap.total_homes() >= 1024
	assert sset.total_homes() >= 1024

	pmap.shrink()
	sset.shrink()
	assert pmap.count() == 14000
	assert sset.count() == 12600
}

fn test_wave42_map_fast_and_slow_probe_stress() {
	mut sm := mem.new_swiss_map_u64[u64](32)
	defer {
		sm.free()
	}
	mut fm64 := mem.new_flat_map_u64[u64](32)
	defer {
		fm64.free()
	}
	mut fm32 := mem.new_flat_map_u32(32)
	defer {
		fm32.free()
	}
	mut fms := mem.new_flat_map[u32](32)
	defer {
		fms.free()
	}

	n := 400
	for i in 1 .. n + 1 {
		k64 := u64(i) * 64 + 7
		v64 := u64(i) * 97 + 1
		sm.set(k64, v64)
		fm64.set(k64, v64)
		fm32.set(u32(i * 32 + 3), u32(i * 19 + 2))
		fms.set(u32(i * 32 + 9), u32(i * 23 + 4))
	}
	// Delete odd keys to exercise tombstones in slow/probe paths, then reinsert a subset.
	for i := 1; i <= n; i += 2 {
		k64 := u64(i) * 64 + 7
		assert sm.delete(k64)
		assert fm64.delete(k64)
		assert fm32.delete(u32(i * 32 + 3))
		assert fms.delete(u32(i * 32 + 9))
	}
	for i := 1; i <= n; i += 4 {
		k64 := u64(i) * 64 + 7
		v64 := u64(i) * 101 + 11
		sm.set(k64, v64)
		fm64.set(k64, v64)
		fm32.set(u32(i * 32 + 3), u32(i * 29 + 5))
		fms.set(u32(i * 32 + 9), u32(i * 31 + 6))
	}

	for i in 1 .. n + 1 {
		k64 := u64(i) * 64 + 7
		k32 := u32(i * 32 + 3)
		ks := u32(i * 32 + 9)
		if i % 2 == 0 {
			exp64 := u64(i) * 97 + 1
			assert (sm.get(k64) or { u64(0) }) == exp64
			assert fm64.contains(k64)
			assert (fm64.get(k64) or { u64(0) }) == exp64
			assert fm64.get_or_default(k64, 0) == exp64
			assert (fm32.get(k32) or { u32(0) }) == u32(i * 19 + 2)
			assert fm32.get_or_default(k32, 0) == u32(i * 19 + 2)
			assert (fms.get(ks) or { u32(0) }) == u32(i * 23 + 4)
		} else if i % 4 == 1 {
			exp64 := u64(i) * 101 + 11
			assert (sm.get(k64) or { u64(0) }) == exp64
			assert fm64.contains(k64)
			assert (fm64.get(k64) or { u64(0) }) == exp64
			assert fm64.get_or_default(k64, 0) == exp64
			assert (fm32.get(k32) or { u32(0) }) == u32(i * 29 + 5)
			assert fm32.get_or_default(k32, 0) == u32(i * 29 + 5)
			assert (fms.get(ks) or { u32(0) }) == u32(i * 31 + 6)
		} else {
			assert sm.get(k64) == none
			assert !fm64.contains(k64)
			assert fm64.get(k64) == none
			assert fm64.get_or_default(k64, 99999) == 99999
			assert fm32.get(k32) == none
			assert fm32.get_or_default(k32, 99999) == 99999
			assert fms.get(ks) == none
		}
	}
}
