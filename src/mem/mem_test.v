module mem

import strings
import sync
import sync.stdatomic

fn test_handles_and_id_allocator() {
	assert is_nil_node(nil_node_id)
	assert is_empty_node_list(nil_node_list_id)
	assert is_empty_node_list(empty_node_list_id)
	assert !is_empty_node_list(NodeListId(2))
	assert is_empty_atom(empty_atom_id)

	mut alloc := new_id_allocator(1)
	assert alloc.alloc() == 1
	assert alloc.alloc() == 2
	assert alloc.count() == 2
	alloc.reset()
	assert alloc.count() == 0
	assert alloc.alloc() == 1

	mut atomic_alloc := new_atomic_id_allocator(1)
	mut threads := []thread{}
	for _ in 0 .. 4 {
		threads << spawn fn [mut atomic_alloc] () {
			for _ in 0 .. 500 {
				id := atomic_alloc.alloc()
				assert id >= 1
			}
		}()
	}
	threads.wait()
	assert atomic_alloc.count() == 2000
}

fn test_bump_arena_and_slab_pool() {
	mut arena := new_bump_arena(4096)
	off1, len1 := arena.push_string('hello')
	_ := off1
	_ := len1
	o, l := arena.push_string('kestrel')
	assert arena.slice(o, l).bytestr() == 'kestrel'

	w_off := arena.alloc_u32_slice(4)
	arena.set_u32(w_off, 0xdeadbeef)
	arena.set_u32(w_off + 3, 42)
	assert arena.get_u32(w_off) == 0xdeadbeef
	assert arena.get_u32(w_off + 3) == 42

	arena.reset()
	assert arena.used_bytes() == 0
	arena.free()

	mut pool := new_slab_pool[u64](16)
	assert pool.get(0) == 0
	id1 := pool.push(111)
	id2 := pool.push(222)
	assert id1 == 1 && id2 == 2
	assert pool.get(id1) == 111
	assert pool.get(id2) == 222
	assert pool.active_count() == 2
	pool.reset()
	assert pool.active_count() == 0
	pool.free()

	mut npool := new_node_slab_pool(64)
	assert npool.kind(nil_node_id) == 0
	assert npool.parent(nil_node_id) == 0
	nid := npool.alloc_node(NodeHeader{
		kind:   42
		class:  3
		bits:   7
		flags:  0x10
		parent: nil_node_id
		pos:    10
		end:    25
		id:     1
	}, 2)
	npool.set_slot(nid, 0, 99)
	npool.set_slot(nid, 1, 100)
	h := npool.get_header(nid)
	assert h.kind == 42 && h.class == 3 && h.bits == 7
	assert h.flags == 0x10 && h.pos == 10 && h.end == 25 && h.id == 1
	assert npool.get_slot(nid, 0) == 99
	assert npool.get_slot(nid, 1) == 100
	npool.reset()
	assert npool.count == 0
	npool.free()
}

fn test_flat_map_u32_and_generic() {
	mut m := new_flat_map_u32(8)
	// Test all keys including sentinel values 0xffff_ffff and 0xffff_fffe
	m.set(0, 10)
	m.set(0xffff_ffff, 20)
	m.set(0xffff_fffe, 30)
	for i in u32(1) .. u32(500) {
		m.set(i * 7, i * 13)
	}
	assert (m.get(0) or { 0 }) == 10
	assert (m.get(0xffff_ffff) or { 0 }) == 20
	assert (m.get(0xffff_fffe) or { 0 }) == 30
	for i in u32(1) .. u32(500) {
		assert (m.get(i * 7) or { 0 }) == i * 13
	}
	assert m.delete(0xffff_ffff)
	assert !m.contains(0xffff_ffff)
	assert m.delete(7)
	assert !m.contains(7)
	m.clear()
	assert m.count() == 0
	m.free()

	mut gm := new_flat_map[i64](8)
	gm.set(1, -100)
	gm.set(2, 9999999999)
	assert (gm.get(1) or { 0 }) == -100
	assert (gm.get(2) or { 0 }) == 9999999999
	assert gm.delete(1)
	assert gm.get(1) == none
	gm.free()
}

fn test_swar_helpers() {
	text := 'const alpha = "hello\\nworld";\n// line 2\r\nconst beta = 123;'
	buf := text.bytes()
	assert find_byte_swar(buf, 0, `=`) == 12
	assert find_byte_swar(buf, 0, `z`) == -1
	assert find_any_byte2(buf, 0, `"`, `'`) == 14
	assert find_any_byte3(buf, 0, `\n`, `\r`, `;`) == 28
	assert find_newline_swar(buf, 0) == 29
	assert count_byte_swar(buf, `\n`) == 2
	assert is_ascii_swar(buf)

	utf8_buf := 'const x = "\u2028hi";'.bytes()
	assert !is_ascii_swar(utf8_buf)
	assert find_newline_swar(utf8_buf, 0) == 11
	assert bytes_equal_swar('abcdefghi'.bytes(), 'abcdefghi'.bytes())
	assert !bytes_equal_swar('abcdefghi'.bytes(), 'abcdefghj'.bytes())
}

fn test_atom_table_and_name_cache() {
	mut table := new_atom_table()
	assert table.intern('') == empty_atom_id
	assert table.text(empty_atom_id) == ''

	a1 := table.intern('identifier')
	a2 := table.intern('identifier')
	a3 := table.intern('anotherLongIdentifierExceedingThirtyTwoBytes_12345')
	assert a1 == a2
	assert a1 != a3
	assert table.text(a1) == 'identifier'
	assert table.text(a3) == 'anotherLongIdentifierExceedingThirtyTwoBytes_12345'

	mut nc := new_name_cache()
	kind_fn := fn (s []u8) u16 {
		if s.len == 5 && s[0] == `c` && s[1] == `o` && s[2] == `n` && s[3] == `s` && s[4] == `t` {
			return 77
		}
		return 1
	}
	src := 'const shortName mediumLengthIdentifierName_24 veryLongIdentifierExceedingThirtyTwoBytes_ABCDEF'.bytes()
	id_c, k_c := nc.get_or_intern(mut table, src, 0, 5, kind_fn)
	assert k_c == 77
	assert table.text(id_c) == 'const'
	// Second lookup hits NameCache
	id_c2, k_c2 := nc.get_or_intern(mut table, src, 0, 5, kind_fn)
	assert id_c2 == id_c && k_c2 == 77

	id_m, _ := nc.get_or_intern(mut table, src, 16, 29, kind_fn)
	assert table.text(id_m) == 'mediumLengthIdentifierName_24'
	id_m2, _ := nc.get_or_intern(mut table, src, 16, 29, kind_fn)
	assert id_m2 == id_m

	id_v, _ := nc.get_or_intern(mut table, src, 46, 48, kind_fn)
	assert table.text(id_v) == 'veryLongIdentifierExceedingThirtyTwoBytes_ABCDEF'
	id_v2, _ := nc.get_or_intern(mut table, src, 46, 48, kind_fn)
	assert id_v2 == id_v

	nc.free()
	table.free()
}

fn test_atom_table_concurrent() {
	mut table := new_atom_table()
	mut threads := []thread{}
	for t in 0 .. 8 {
		threads << spawn fn [mut table, t] () {
			mut nc := new_name_cache()
			kind_fn := fn (_ []u8) u16 {
				return 1
			}
			for i in 0 .. 400 {
				s := 'sym_${i % 100}_${t % 2}'
				b := s.bytes()
				id, _ := nc.get_or_intern(mut table, b, 0, b.len, kind_fn)
				assert table.text(id) == s
			}
			nc.free()
		}()
	}
	threads.wait()
	assert table.count() == 200
	table.free()
}

fn test_shared_handle_set_and_pair_map_concurrent() {
	mut set := new_shared_handle_set(16)
	mut pmap := new_shared_pair_map(16)
	mut cancel := new_cancel_token()
	assert !cancel.is_cancelled()

	// Insert key 0 explicitly
	assert pmap.insert_or_get(0, 42) == 42
	assert (pmap.get(0) or { 0 }) == 42

	mut threads := []thread{}
	for t in 0 .. 8 {
		threads << spawn fn [mut set, mut pmap, t] () {
			for i in u32(1) .. u32(2000) {
				h := hash_u32(i)
				set.insert(h, i)
				key := (u64(i) << 32) | u64(i + 10)
				val := pmap.insert_or_get(key, i * 3)
				assert val == i * 3
			}
			// Lookup pass
			for i in u32(1) .. u32(500) {
				h := hash_u32(i + u32(t))
				_ = set.contains(h, i + u32(t))
				key := (u64(i) << 32) | u64(i + 10)
				assert (pmap.get(key) or { 0 }) == i * 3
			}
		}()
	}
	threads.wait()
	assert set.count() == 1999
	assert pmap.count() == 2000

	cancel.cancel()
	assert cancel.is_cancelled()
	cancel.reset()
	assert !cancel.is_cancelled()
	_ = stdatomic.load_u64(&cancel.flag)

	set.free()
	pmap.free()
}

struct TestNoscanPage {
mut:
	items [1024]u64
}

struct SetCtx {
mut:
	key    u32
	allocs &AtomicIdAllocator
	vals   &NoscanSlab[u32]
	mu     &sync.Mutex
}

fn test_noscan_helpers_and_slab() {
	raw := alloc_noscan_zero(128)
	assert raw != unsafe { nil }
	unsafe {
		p := &u64(raw)
		assert p[0] == 0 && p[15] == 0
		p[0] = 0x1234_5678_9abc_def0
		assert p[0] == 0x1234_5678_9abc_def0
	}
	free_noscan(raw)
	free_noscan(unsafe { nil })

	mut pg := alloc_noscan_item[TestNoscanPage]()
	assert pg.items[0] == 0 && pg.items[1023] == 0
	pg.items[512] = 999
	assert pg.items[512] == 999
	free_noscan(pg)

	mut slab := new_noscan_slab[u64](16)
	assert slab.active_count() == 0
	assert slab.get(0) == 0
	for i in u64(1) .. u64(300) {
		id := slab.push(i * 17)
		assert id == u32(i)
	}
	assert slab.active_count() == 299
	assert slab.get(299) == 299 * 17
	z := slab.alloc_zero()
	assert z == 300 && slab.get(z) == 0
	slab.set(z, 42)
	assert *slab.get_ptr(z) == 42
	slab.reset()
	assert slab.active_count() == 0
	slab.free()
}

fn test_flat_map_u64_operations_and_reuse() {
	// Start lazy (cap = 0)
	mut m := new_flat_map_u64[u8](0)
	assert m.count() == 0
	assert m.get(123) == none
	assert m.get_or_default(123, 7) == 7
	assert !m.contains(123)
	assert !m.delete(123)

	// Insert edge keys and many regular keys forcing growth
	m.set(0, 1)
	m.set(0xffff_ffff_ffff_ffff, 2)
	m.set(0xffff_ffff_ffff_fffe, 3)
	for i in u64(1) .. u64(1500) {
		m.set((i << 32) | (i * 3), u8(i & 0xff))
	}
	assert m.count() == 1502
	assert (m.get(0) or { 0 }) == 1
	assert (m.get(0xffff_ffff_ffff_ffff) or { 0 }) == 2
	assert (m.get(0xffff_ffff_ffff_fffe) or { 0 }) == 3
	for i in u64(1) .. u64(1500) {
		assert m.get_or_default((i << 32) | (i * 3), 255) == u8(i & 0xff)
	}

	// Delete half to exercise tombstones & rehash-without-doubling
	for i in u64(1) .. u64(750) {
		assert m.delete((i << 32) | (i * 3))
	}
	assert m.count() == 753
	for i in u64(750) .. u64(1500) {
		m.set((i << 32) | (i * 7 + 1), 99)
	}
	assert m.count() == 1503

	// Fast clear in place without freeing, then reuse
	m.clear()
	assert m.count() == 0
	assert m.get(0) == none
	m.set(42, 77)
	assert m.count() == 1
	assert m.get_or_default(42, 0) == 77
	m.free()
}

struct PairCreateCtx {
mut:
	calls u64
	val   u32
}

fn test_shared_speculative_avoidance_and_reservation_race() {
	mut pmap := new_shared_pair_map(16)
	defer {
		pmap.free()
	}

	// Test special keys with reserve_or_get & get_or_insert
	mut ctx0 := PairCreateCtx{
		val: 101
	}
	v0 := pmap.reserve_or_get(0, &ctx0, fn (raw voidptr) u32 {
		mut c := unsafe { &PairCreateCtx(raw) }
		stdatomic.add_u64(&c.calls, 1)
		return c.val
	})
	assert v0 == 101 && ctx0.calls == 1
	// Hit must NOT call create again
	v0_again := pmap.reserve_or_get(0, &ctx0, fn (raw voidptr) u32 {
		mut c := unsafe { &PairCreateCtx(raw) }
		stdatomic.add_u64(&c.calls, 1)
		return 999
	})
	assert v0_again == 101 && ctx0.calls == 1

	assert pmap.insert_or_get(pair_frozen_key, 202) == 202
	assert pmap.insert_or_get(pair_end_key, 303) == 303
	assert (pmap.get(pair_frozen_key) or { 0 }) == 202
	assert (pmap.get(pair_end_key) or { 0 }) == 303

	// Multi-threaded reserve_or_get: 8 threads hammer the same 256 keys across shard growths
	mut total_creates := &PairCreateCtx{}
	mut threads := []thread{}
	for _ in 0 .. 8 {
		threads << spawn fn [mut pmap, mut total_creates] () {
			for round in 0 .. 4 {
				for k in u64(1) .. u64(257) {
					key := (k << 32) | u64(k * 13 + 7)
					expected := u32(k * 11 + 3)
					// Pack create counter + value in stack context
					mut local := PairCreateCtx{
						val: expected
					}
					got := pmap.reserve_or_get(key, &local, fn (raw voidptr) u32 {
						mut c := unsafe { &PairCreateCtx(raw) }
						c.calls++
						return c.val
					})
					assert got == expected
					if local.calls > 0 {
						stdatomic.add_u64(&total_creates.calls, int(local.calls))
					}
					// get_or_insert_ctx hit must never call create
					got2 := pmap.get_or_insert_ctx(key, &local, fn (raw voidptr) u32 {
						panic('should not create on cached key')
					})
					assert got2 == expected
					_ = round
				}
			}
		}()
	}
	threads.wait()
	// Because reserve_or_get claims the slot BEFORE calling create(), create runs AT MOST ONCE per key!
	assert stdatomic.load_u64(&total_creates.calls) == 256
	assert pmap.count() == 259

	// SharedHandleSet find_or_insert_ctx concurrent deduplication + hit avoidance
	mut set := new_shared_handle_set(16)
	defer {
		set.free()
	}
	mut vals := []u64{len: 512}
	mut id_gen := u64(1)
	mut set_threads := []thread{}
	for _ in 0 .. 8 {
		set_threads << spawn fn [mut set, mut vals, mut id_gen] () {
			for k in u32(1) .. u32(300) {
				h := hash_u32(k)
				id := set.find_or_insert_ctx(h, unsafe { voidptr(&k) }, fn (raw voidptr, existing u32) bool {
					kp := unsafe { &u32(raw) }
					return existing == *kp
				}, fn (raw voidptr) u32 {
					kp := unsafe { &u32(raw) }
					return *kp
				})
				assert id == k
				found := set.find_ctx(h, unsafe { voidptr(&k) }, fn (raw voidptr, existing u32) bool {
					kp := unsafe { &u32(raw) }
					return existing == *kp
				})
				assert found == k
			}
		}()
	}
	set_threads.wait()
	assert set.count() == 299
	_ = vals
	_ = id_gen
}

fn test_unmanaged_array_buf_and_node_slab_growth() {
	mut arr := make_unmanaged_array[u32](16, 4)
	assert arr.len == 4 && arr.cap == 16
	for i in 0 .. 4 {
		assert arr[i] == 0
		arr[i] = u32(i + 10)
	}
	grow_unmanaged_array(mut arr, 100)
	assert arr.cap >= 100 && arr.len == 4
	assert arr[0] == 10 && arr[3] == 13
	// Ensure newly extended capacity is zero-initialized
	unsafe {
		arr.len = 100
	}
	for i in 4 .. 100 {
		assert arr[i] == 0
	}
	free_unmanaged_array(mut arr)
	assert arr.len == 0 && arr.cap == 0

	mut ubuf := new_unmanaged_buf[u64](0)
	for i in u64(0) .. u64(250) {
		ubuf.push(i * 5)
	}
	assert ubuf.len == 250
	assert ubuf.get(249) == 249 * 5
	ubuf.set(10, 999)
	assert *ubuf.get_ptr(10) == 999
	sl := ubuf.as_slice()
	assert sl.len == 250 && sl[10] == 999
	ubuf.clear()
	assert ubuf.len == 0
	ubuf.free()

	// Unmanaged NodeSlabPool multi-growth & zeroed slots
	mut npool := new_node_slab_pool(32)
	assert npool.unmanaged
	mut ids := []NodeId{cap: 120}
	for i in 0 .. 120 {
		nid := npool.alloc_node(NodeHeader{
			kind:   u16(i + 1)
			class:  2
			bits:   1
			flags:  0x20
			parent: nil_node_id
			pos:    i32(i * 3)
			end:    i32(i * 3 + 2)
			id:     u32(i + 1)
		}, 4)
		for s in 0 .. 4 {
			assert npool.get_slot(nid, s) == 0
		}
		npool.set_slot(nid, 2, u32(i + 77))
		ids << nid
	}
	assert npool.count == 120
	for i, nid in ids {
		assert npool.kind(nid) == u16(i + 1)
		assert npool.get_slot(nid, 2) == u32(i + 77)
	}
	npool.reset()
	assert npool.count == 0
	nid2 := npool.alloc_node(NodeHeader{
		kind: 55
	}, 2)
	assert npool.get_slot(nid2, 0) == 0 && npool.get_slot(nid2, 1) == 0
	npool.free()
}

fn test_atom_table_unmanaged_multi_chunk() {
	mut table := new_atom_table()
	defer {
		table.free()
	}
	// Intern >2000 distinct long strings to force multiple 64 KiB chunks & rehashes
	mut ids := []AtomId{cap: 2200}
	for i in 0 .. 2200 {
		s := 'atom_unmanaged_chunk_test_identifier_prefix_${i}_suffix_${i * 7}'
		id := table.intern(s)
		assert id != empty_atom_id
		assert table.text(id) == s
		assert hash_string_32(s) == table.hash_of(id)
		ids << id
	}
	assert table.count() == 2200
	for i in 0 .. 2200 {
		s := 'atom_unmanaged_chunk_test_identifier_prefix_${i}_suffix_${i * 7}'
		assert table.intern(s) == ids[i]
	}
}

fn test_flat_map_u64_generation_clear_wraparound() {
	mut m := new_flat_map_u64[u32](16)
	defer {
		m.free()
	}
	// Run 33,000 generation-tagged clears (> u16(32767) wraparound!) with inserts + deletes
	for round in 0 .. 33000 {
		k1 := u64(round) * 2654435761 + 1
		k2 := u64(round) * 11400714819323198485 + 7
		m.set(k1, u32(round))
		m.set(k2, u32(round + 100))
		if (round & 7) == 0 {
			assert m.delete(k1)
			assert !m.contains(k1)
			assert m.get_or_default(k2, 0) == u32(round + 100)
		} else {
			assert m.get_or_default(k1, 0) == u32(round)
		}
		// Previous round's keys must NEVER leak through after generation bump
		if round > 0 {
			prev_k2 := u64(round - 1) * 11400714819323198485 + 7
			if prev_k2 != k1 && prev_k2 != k2 {
				assert m.get(prev_k2) == none
			}
		}
		m.clear()
		assert m.count() == 0
		// Verify double-clear is a safe no-op
		m.clear()
		assert m.count() == 0
	}
	// Verify map still accepts inserts and rehashes cleanly after wraparound
	for i in u64(1) .. u64(200) {
		m.set(i * 13, u32(i * 5))
	}
	assert m.count() == 199
	for i in u64(1) .. u64(200) {
		assert (m.get(i * 13) or { 0 }) == u32(i * 5)
	}
}

fn test_flat_map_u32_tombstone_churn_and_clear() {
	mut m := new_flat_map_u32(8)
	defer {
		m.free()
	}
	for round in 0 .. 200 {
		base := u32(round * 32)
		for i in u32(0) .. u32(20) {
			m.set(base + i, base + i + 1)
		}
		for i in u32(0) .. u32(18) {
			assert m.delete(base + i)
		}
	}
	assert m.count() == 400
	m.clear()
	assert m.count() == 0
	m.clear()
	assert m.count() == 0
}

fn test_shared_with_cap_grow_and_reclaim_retired() {
	mut pmap := new_shared_pair_map_with_cap(16)
	defer {
		pmap.free()
	}
	// Force multiple shard doublings across shards
	for i in u64(1) .. u64(8000) {
		assert pmap.insert_or_get(i * 0x9e37_79b9_7f4a_7c15, u32(i)) == u32(i)
	}
	pmap.reclaim_retired()
	for i in u64(1) .. u64(8000) {
		assert (pmap.get(i * 0x9e37_79b9_7f4a_7c15) or { 0 }) == u32(i)
	}

	mut sset := new_shared_handle_set_with_cap(16)
	defer {
		sset.free()
	}
	for i in u32(1) .. u32(8000) {
		assert sset.insert(hash_u32(i), i)
	}
	sset.reclaim_retired()
	for i in u32(1) .. u32(8000) {
		assert sset.contains(hash_u32(i), i)
	}
}

fn test_atom_table_lockfree_reads_views_and_concurrent_segments() {
	mut table := new_atom_table()
	defer {
		table.free()
	}
	mut sb := strings.new_builder(64)
	// Concurrent writers and lock-free readers across meta segments (>5000 unique atoms)
	mut threads := []thread{}
	for t in 0 .. 4 {
		threads << spawn fn [mut table, t] () {
			for i in 0 .. 1500 {
				s := 'seg_atom_w${t}_idx_${i}'
				id := table.intern(s)
				assert id != empty_atom_id
				assert table.text(id) == s
				assert table.text_view(id) == s
				assert table.equals_str(id, s)
				assert table.len_of(id) == s.len
				assert table.hash_of(id) == hash_string_32(s)
			}
		}()
	}
	threads.wait()
	assert table.count() == 6000
	sample := table.intern('seg_atom_w2_idx_1234')
	table.write_to(sample, mut sb)
	assert sb.str() == 'seg_atom_w2_idx_1234'
	assert table.text_view(empty_atom_id) == ''
	assert table.equals_str(empty_atom_id, '')
	assert !table.equals_str(sample, 'wrong')
}
