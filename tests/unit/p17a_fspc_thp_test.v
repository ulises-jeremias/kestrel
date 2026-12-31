module main

import src.checker
import src.mem
import sync

struct P17aReserveCtx {
mut:
	calls u64
	val   u32
}

fn p17a_reserve_cb(raw voidptr) u32 {
	mut ctx := unsafe { &P17aReserveCtx(raw) }
	mem.atomic_fetch_add_rlx_u64(&ctx.calls, 1)
	return ctx.val
}

struct P17aReserveRaceCtx {
	keys []u64
mut:
	cache   &checker.FastSharedPairCache = unsafe { nil }
	creates u64
	ok      u64
}

struct P17aWorkerCbCtx {
	val u32
mut:
	creates &u64 = unsafe { nil }
}

fn p17a_race_create_cb(raw voidptr) u32 {
	ctx := unsafe { &P17aWorkerCbCtx(raw) }
	mem.atomic_fetch_add_rlx_u64(ctx.creates, 1)
	return ctx.val
}

fn p17a_reserve_worker(ctx &P17aReserveRaceCtx, wid u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut c := unsafe { ctx }
	mut local_ok := true
	for round in 0 .. 4 {
		for idx, k in c.keys {
			h := checker.fast_pair_hash(k)
			mut cb_ctx := P17aWorkerCbCtx{
				val:     (wid << 16) | u32(idx + 1)
				creates: &c.creates
			}
			w1 := c.cache.reserve_or_get_hashed(k, h, voidptr(&cb_ctx), p17a_race_create_cb)
			if g1 := c.cache.get_with_hash(k, h) {
				if g1 != w1 {
					local_ok = false
				}
			} else {
				local_ok = false
			}
			if round > 0 {
				w2 := c.cache.reserve_or_get_hashed(k, h, voidptr(&cb_ctx), p17a_race_create_cb)
				if w2 != w1 {
					local_ok = false
				}
			}
		}
	}
	if local_ok {
		mem.atomic_fetch_add_rlx_u64(&c.ok, 1)
	}
}

fn test_p17a_reserve_or_get_spill_and_overflow_state() {
	// 8 slots = 2 buckets * 5 ways = 10 fast slots; 32 keys guarantees b1, b2 spill, and overflow.
	mut cache := checker.new_fast_shared_pair_cache_with_overflow(8)
	defer {
		cache.free()
		unsafe {
			free(cache)
		}
	}

	// Sentinel value puts overflow_state in state 3; normal reserves must still coexist cleanly.
	assert cache.insert_or_get(999, u32(0xFFFF_FFFD)) == u32(0xFFFF_FFFD)
	mut sentinel_ctx := P17aReserveCtx{
		val: 123
	}
	h999 := checker.fast_pair_hash(999)
	assert cache.reserve_or_get_hashed(999, h999, voidptr(&sentinel_ctx), p17a_reserve_cb) == u32(0xFFFF_FFFD)
	assert sentinel_ctx.calls == 0

	mut keys := []u64{cap: 32}
	for i in 0 .. 32 {
		keys << u64(i + 1)
	}
	mut first_vals := []u32{len: 32}
	for i, k in keys {
		h := checker.fast_pair_hash(k)
		mut cb := P17aReserveCtx{
			val: u32(1000 + i)
		}
		got := cache.reserve_or_get_hashed(k, h, voidptr(&cb), p17a_reserve_cb)
		assert got == u32(1000 + i)
		assert cb.calls == 1
		first_vals[i] = got

		// Second call must hit inline fast path (or spill/overflow) without calling create.
		mut cb2 := P17aReserveCtx{
			val: u32(9000 + i)
		}
		assert cache.reserve_or_get_hashed(k, h, voidptr(&cb2), p17a_reserve_cb) == got
		assert cb2.calls == 0
	}

	// Concurrent 8-thread race on a fresh cache exercising inline hits + slow CAS + spill + overflow.
	mut rcache := checker.new_fast_shared_pair_cache_with_overflow(8)
	defer {
		rcache.free()
		unsafe {
			free(rcache)
		}
	}
	rctx := &P17aReserveRaceCtx{
		keys:  keys
		cache: rcache
	}
	mut wg := sync.new_waitgroup()
	workers := 8
	wg.add(workers)
	for w in 0 .. workers {
		spawn p17a_reserve_worker(rctx, u32(w + 1), mut wg)
	}
	wg.wait()
	assert mem.atomic_load_acq_u64(&rctx.ok) == u64(workers)
	assert rcache.count() == u64(keys.len)
	for k in keys {
		w := rcache.get(k) or { panic('missing reserved key ${k}') }
		h := checker.fast_pair_hash(k)
		mut cb := P17aReserveCtx{
			val: u32(0x4321)
		}
		assert rcache.reserve_or_get_hashed(k, h, voidptr(&cb), p17a_reserve_cb) == w
		assert cb.calls == 0
	}
	unsafe {
		keys.free()
		first_vals.free()
	}
}

fn test_p17a_simple_mapper_and_union_pair_slot_handoff_canonical() {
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

	mut tps := []mem.TypeId{cap: 64}
	for i in 0 .. 64 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags:  checker.tf_type_parameter
			kind:   .type_parameter
			symbol: checker.GlobalSymbolId(500 + i)
		})
	}
	for i in 0 .. 64 {
		m1 := st.create_simple_type_mapper(tps[i], st.string_type)
		m2 := st.create_simple_type_mapper(tps[i], st.string_type)
		assert m1 != checker.nil_mapper_id
		assert m1 == m2
		assert st.fast_simple_mapper.get((u64(tps[i]) << 32) | u64(st.string_type)) or {
			u32(0)
		} == u32(m1)

		u1 := st.get_union_type_pair(tps[i], st.number_type)
		u2 := st.get_union_type_pair(tps[i], st.number_type)
		u3 := st.get_union_type_raw([tps[i], st.number_type], mem.nil_type_id)
		assert u1 == u2 && u1 == u3
		assert st.fast_pair_union_cache.get((u64(tps[i]) << 32) | u64(st.number_type)) or {
			u32(0)
		} == u32(u1)
	}
	unsafe {
		tps.free()
	}
}

fn test_p17a_array_mapper_2way_lru_local_dedup() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
		atoms.free()
	}

	mut tps := []mem.TypeId{cap: 8}
	for i in 0 .. 8 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags:  checker.tf_type_parameter
			kind:   .type_parameter
			symbol: checker.GlobalSymbolId(800 + i)
		})
	}
	mut mids := []checker.MapperId{cap: 16}
	for i in 0 .. 16 {
		s0 := tps[i & 3]
		s1 := tps[((i >> 2) & 3) + 4]
		t0 := if (i & 1) == 0 { st.string_type } else { st.number_type }
		t1 := if (i & 2) == 0 { st.boolean_type } else { st.null_type }
		m := st.create_type_mapper([s0, s1], [t0, t1])
		assert m != checker.nil_mapper_id
		mids << m
	}
	// Repeat lookups in alternating order to hit way-0, way-1 promotion, and 3-way eviction fallback.
	for _ in 0 .. 3 {
		for i in 0 .. 16 {
			s0 := tps[i & 3]
			s1 := tps[((i >> 2) & 3) + 4]
			t0 := if (i & 1) == 0 { st.string_type } else { st.number_type }
			t1 := if (i & 2) == 0 { st.boolean_type } else { st.null_type }
			assert st.create_type_mapper([s0, s1], [t0, t1]) == mids[i]
		}
	}
	unsafe {
		tps.free()
		mids.free()
	}
}
