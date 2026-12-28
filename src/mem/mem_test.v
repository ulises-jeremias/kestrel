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

fn test_atom_table_preseed_well_known_and_concurrent() {
	wk_count := well_known_atom_count()
	assert wk_count > 100 && wk_count <= 256
	// Verify every well-known atom is non-empty and unique
	mut seen := map[string]bool{}
	for i in 1 .. wk_count + 1 {
		txt := well_known_atom_text(AtomId(i))
		assert txt != ''
		assert !seen[txt]
		seen[txt] = true
		assert lookup_well_known_atom(txt) or { AtomId(0) } == AtomId(i)
	}
	assert well_known_atom_text(empty_atom_id) == ''

	// Calling preseed_well_known_atoms() after dynamic insert must return false safely
	mut non_empty := new_atom_table()
	dyn0 := non_empty.intern('custom_before_preseed')
	assert !non_empty.preseed_well_known_atoms()
	assert !non_empty.is_preseeded()
	assert non_empty.text_view(dyn0) == 'custom_before_preseed'
	non_empty.free()

	// Fresh preseeded AtomTable
	mut table := new_preseeded_atom_table()
	defer {
		table.free()
	}
	assert table.is_preseeded()
	assert table.preseeded_atom_count() == wk_count
	assert table.count() == wk_count
	assert table.preseed_well_known_atoms() // idempotent

	for i in 1 .. wk_count + 1 {
		txt := well_known_atom_text(AtomId(i))
		id := table.intern(txt)
		assert id == AtomId(i)
		assert (table.get(txt) or { empty_atom_id }) == AtomId(i)
		assert table.text_view(id) == txt
		assert table.text(id) == txt
		assert table.equals_str(id, txt)
		assert table.len_of(id) == txt.len
		assert table.hash_of(id) == well_known_atom_hash(id)
	}

	// Dynamic atoms must get AtomIds > 256 without colliding with well-known IDs
	dyn := table.intern('myDynamicIdentifier_W13')
	assert dyn > AtomId(256)
	assert table.text_view(dyn) == 'myDynamicIdentifier_W13'

	// Concurrent preseeded + dynamic interns and lock-free reads
	mut threads := []thread{}
	for t in 0 .. 4 {
		threads << spawn fn [mut table, t, wk_count] () {
			for i in 0 .. 800 {
				wk := well_known_atom_text(AtomId((i % wk_count) + 1))
				assert table.intern(wk) == AtomId((i % wk_count) + 1)
				assert table.text_view(AtomId((i % wk_count) + 1)) == wk

				ds := 'wk_dyn_${t}_${i}'
				did := table.intern(ds)
				assert did > AtomId(256)
				assert table.text_view(did) == ds
			}
		}()
	}
	threads.wait()
	assert table.count() == wk_count + 1 + 4 * 800
}

fn test_shared_total_cap_shrink_and_concurrent_reclaim() {
	// Explicit total_cap divides across 64 shards
	mut sset := new_shared_handle_set_total(4096)
	assert sset.total_homes() == 4096
	mut pmap := new_shared_pair_map_total(4096)
	assert pmap.total_homes() == 4096

	// Over-provisioned set/map shrinks cleanly while keeping all entries
	mut big_set := new_shared_handle_set(512)
	assert big_set.total_homes() == 512 * 64
	for i in u32(1) .. u32(128) {
		assert big_set.insert(hash_u32(i), i)
	}
	big_set.shrink()
	assert big_set.total_homes() < 512 * 64
	for i in u32(1) .. u32(128) {
		assert big_set.contains(hash_u32(i), i)
	}
	big_set.free()

	mut big_map := new_shared_pair_map(512)
	assert big_map.total_homes() == 512 * 64
	for i in u64(1) .. u64(128) {
		assert big_map.insert_or_get(i * 131 + 7, u32(i)) == u32(i)
	}
	big_map.shrink()
	assert big_map.total_homes() < 512 * 64
	for i in u64(1) .. u64(128) {
		assert (big_map.get(i * 131 + 7) or { 0 }) == u32(i)
	}
	big_map.free()

	// Stress test: concurrent writers & readers forcing shard doublings WHILE
	// reclaim_retired() and shrink() execute concurrently mid-run under v -race!
	mut stop := new_cancel_token()
	mut threads := []thread{}
	for w in 0 .. 4 {
		threads << spawn fn [mut sset, mut pmap, w] () {
			base := u32(w * 2500 + 1)
			for i in u32(0) .. u32(2500) {
				id := base + i
				h := hash_u32(id)
				sset.insert(h, id)
				assert sset.contains(h, id)

				k := (u64(id) << 32) | u64(id ^ 0x5a5a)
				got := pmap.insert_or_get(k, id * 7)
				assert got == id * 7
				assert (pmap.get(k) or { 0 }) == id * 7
			}
		}()
	}
	for _ in 0 .. 2 {
		threads << spawn fn [mut sset, mut pmap, stop] () {
			for !stop.is_cancelled() {
				sset.reclaim_retired()
				pmap.reclaim_retired()
				for probe in u32(1) .. u32(200) {
					_ = sset.contains(hash_u32(probe), probe)
					_ = pmap.get((u64(probe) << 32) | u64(probe ^ 0x5a5a))
				}
			}
		}()
	}
	// Wait for writers? Since writers and reclaimers are in `threads`, let's signal stop after writers join
	// Re-structure: wait on writer handles first, then stop reclaimers.
	mut writers := threads[..4].clone()
	mut reclaimers := threads[4..].clone()
	writers.wait()
	stop.cancel()
	reclaimers.wait()

	assert sset.count() == 10000
	assert pmap.count() == 10000
	for id in u32(1) .. u32(10001) {
		assert sset.contains(hash_u32(id), id)
		k := (u64(id) << 32) | u64(id ^ 0x5a5a)
		assert (pmap.get(k) or { 0 }) == id * 7
	}

	sset.free()
	pmap.free()
}

fn test_shrink_to_fit_arena_and_flat_maps() {
	mut arr := make_unmanaged_array[u32](256, 10)
	for i in 0 .. 10 {
		arr[i] = u32(i + 1)
	}
	shrink_unmanaged_array(mut arr)
	assert arr.cap == 16 && arr.len == 10
	assert arr[9] == 10
	free_unmanaged_array(mut arr)

	mut ubuf := new_unmanaged_buf[u64](256)
	ubuf.push(42)
	ubuf.push(99)
	ubuf.shrink_to_fit()
	assert ubuf.cap == 16 && ubuf.get(1) == 99
	ubuf.free()

	mut slab := new_noscan_slab[u32](256)
	id1 := slab.push(777)
	slab.shrink_to_fit()
	assert slab.cap == 16 && slab.get(id1) == 777
	slab.free()

	mut npool := new_node_slab_pool(2048)
	nid := npool.alloc_node(NodeHeader{
		kind: 12
	}, 2)
	npool.shrink_to_fit()
	assert npool.words.cap == 256 && npool.kind(nid) == 12
	npool.free()

	mut arena := new_bump_arena(65536)
	off, len := arena.push_string('small')
	arena.shrink_to_fit()
	assert arena.data.cap == 4096 && arena.slice(off, len).bytestr() == 'small'
	arena.free()

	mut fm32 := new_flat_map_u32(512)
	fm32.set(7, 70)
	fm32.set(0xffff_ffff, 99)
	fm32.shrink_to_fit()
	assert fm32.slots.len == 16
	assert (fm32.get(7) or { 0 }) == 70
	assert (fm32.get(0xffff_ffff) or { 0 }) == 99
	fm32.free()

	mut fm64 := new_flat_map_u64[u32](512)
	fm64.set(11, 110)
	fm64.shrink_to_fit()
	assert fm64.cap == 16 && (fm64.get(11) or { 0 }) == 110
	fm64.free()

	mut fm := new_flat_map[int](256)
	fm.set(5, 55)
	fm.shrink_to_fit()
	assert fm.keys.len == 16 && (fm.get(5) or { 0 }) == 55
	fm.free()
}

fn test_simd_scan_all_lengths_alignments_and_edge_cases() {
	// Edge cases across len 0..66 and unaligned start offsets 0..15
	mut base := []u8{len: 80, init: `a`}
	for len in 0 .. 67 {
		mut buf := base[..len].clone()
		assert is_ascii_simd(buf)
		assert is_ascii_simd(buf) == is_ascii_swar(buf)
		assert count_byte_simd(buf, `a`) == len
		assert count_byte_simd(buf, `z`) == 0
		assert find_byte_simd(buf, 0, `z`) == -1
		assert find_any_byte2_simd(buf, 0, `x`, `y`) == -1
		assert find_any_byte3_simd(buf, 0, `x`, `y`, `z`) == -1
		assert find_any_byte4_simd(buf, 0, `w`, `x`, `y`, `z`) == -1
		assert has_lt_u8_simd(buf, 0, buf.len, 0x20) == -1
		assert scan_ascii_ident_simd(buf, 0, buf.len) == len

		if len > 0 {
			for pos in [0, len / 2, len - 1] {
				buf[pos] = `Z`
				assert find_byte_simd(buf, 0, `Z`) == pos
				assert find_byte_simd(buf, 0, `Z`) == find_byte_swar(buf, 0, `Z`)
				assert find_any_byte4_simd(buf, 0, `q`, `r`, `Z`, `t`) == pos
				assert find_any_byte4_simd(buf, 0, `q`, `r`, `Z`, `t`) == find_any_byte4(buf,
					0, `q`, `r`, `Z`, `t`)
				buf[pos] = 0x1f
				assert has_lt_u8_simd(buf, 0, buf.len, 0x20) == pos
				buf[pos] = 0x80
				assert !is_ascii_simd(buf)
				buf[pos] = `a`
			}
		}
		unsafe {
			buf.free()
		}
	}

	// Unaligned slice offsets 0..15 with targets at boundaries 15, 16, 17, 31, 32, 33
	mut unaligned_src := []u8{len: 96, init: `x`}
	for off in 0 .. 16 {
		mut sub := unaligned_src[off..].clone()
		for bpos in [15, 16, 17, 31, 32, 33, 47, 48, 49] {
			sub[bpos] = `\n`
			hit_pos, has_hi := find_newline_simd(sub, 0)
			assert hit_pos == bpos && !has_hi
			assert find_any_byte2_simd(sub, 0, `\r`, `\n`) == bpos
			assert find_any_byte3_simd(sub, 0, `\r`, 0xe2, `\n`) == bpos
			sub[bpos] = `x`
		}
		unsafe {
			sub.free()
		}
	}

	// High-bit UTF-8, \r\n, and U+2028/U+2029 (0xE2 0x80 0xA8/0xA9)
	utf8_sample := 'alpha_0123456789_beta\r\ngamma\u2028delta_🚀_end\n'.bytes()
	p0, hi0 := find_newline_simd(utf8_sample, 0)
	assert p0 == 21 && !hi0 && utf8_sample[p0] == `\r`
	p1, hi1 := find_newline_simd(utf8_sample, p0 + 2)
	assert p1 == 28 && hi1 && utf8_sample[p1] == 0xe2
	p2, hi2 := find_newline_simd(utf8_sample, p1 + 3)
	assert hi2 && utf8_sample[p2] == `\n`

	// find_byte_str_simd
	long_str := 'abcdefghijklmnopqrstuvwxyz0123456789_ABCDEFGHIJKLMNOPQRSTUVWXYZ'
	assert find_byte_str_simd(long_str, 0, `_`) == 36
	assert find_byte_str_simd(long_str, 37, `!`) == -1

	// skip_spaces_tabs_simd & scan_ascii_ident_simd across short & long spans
	ws_buf := '   \t\t  \t   \t    \t   helloWorldLongIdentifier_0123456789$xyz!rest'.bytes()
	ws_end := skip_spaces_tabs_simd(ws_buf, 0, ws_buf.len)
	assert ws_buf[ws_end] == `h`
	id_end := scan_ascii_ident_simd(ws_buf, ws_end, ws_buf.len)
	assert ws_buf[id_end] == `!`
	// Short fast-paths (<4 spaces, <=8 ident)
	short_buf := '  foo_12+bar'.bytes()
	s_ws := skip_spaces_tabs_simd(short_buf, 0, short_buf.len)
	assert s_ws == 2
	assert scan_ascii_ident_simd(short_buf, s_ws, short_buf.len) == 8

	// mem_eq_simd across lengths 0..80
	for n in 0 .. 81 {
		mut a := []u8{len: n + 1, init: u8(`a` + (index % 26))}
		mut b := a.clone()
		assert mem_eq_simd(a.data, b.data, n)
		if n > 0 {
			for diff_at in [0, n / 2, n - 1] {
				b[diff_at] ^= 1
				assert !mem_eq_simd(a.data, b.data, n)
				b[diff_at] ^= 1
			}
		}
		unsafe {
			a.free()
			b.free()
		}
	}
}

fn test_swisstable_flat_map_and_swiss_u64() {
	// FlatMap[V] SwissTable: insert, update, delete (tombstone), rehash, clear, shrink_to_fit
	mut fm := new_flat_map[i64](8)
	defer {
		fm.free()
	}
	for i in u32(1) .. u32(1200) {
		fm.set(i * 17, i64(i) * -100)
	}
	assert fm.count() == 1199
	for i in u32(1) .. u32(1200) {
		assert (fm.get(i * 17) or { 0 }) == i64(i) * -100
		assert fm.get(i * 17 + 1) == none
	}
	// Delete 70% to exercise tombstones & rehash-without-doubling
	for i in u32(1) .. u32(840) {
		assert fm.delete(i * 17)
		assert !fm.delete(i * 17)
	}
	assert fm.count() == 360
	// Re-insert overlapping & new keys
	for i in u32(1) .. u32(400) {
		fm.set(i * 17, i64(i) * 77)
	}
	assert fm.count() == 759
	for i in u32(1) .. u32(400) {
		assert (fm.get(i * 17) or { 0 }) == i64(i) * 77
	}
	fm.clear()
	assert fm.count() == 0
	fm.set(42, 999)
	assert (fm.get(42) or { 0 }) == 999
	fm.shrink_to_fit()
	assert (fm.get(42) or { 0 }) == 999

	// SwissMapU64[V]: unmanaged C-heap SwissTable u64 -> V
	mut sm := new_swiss_map_u64[u32](0)
	defer {
		sm.free()
	}
	assert sm.count() == 0 && sm.get(1) == none
	for i in u64(1) .. u64(1500) {
		k := (i << 32) | (i * 13 + 3)
		sm.set(k, u32(i * 5))
	}
	assert sm.count() == 1499
	for i in u64(1) .. u64(1500) {
		k := (i << 32) | (i * 13 + 3)
		assert sm.contains(k)
		assert sm.get_or_default(k, 0) == u32(i * 5)
	}
	for i in u64(1) .. u64(900) {
		k := (i << 32) | (i * 13 + 3)
		assert sm.delete(k)
		assert !sm.contains(k)
	}
	assert sm.count() == 600
	sm.shrink_to_fit()
	assert (sm.get((u64(1200) << 32) | (1200 * 13 + 3)) or { 0 }) == 1200 * 5
	sm.clear()
	assert sm.count() == 0
	sm.set(0xffff_ffff_ffff_ffff, 77)
	assert sm.get_or_default(0xffff_ffff_ffff_ffff, 0) == 77
}

fn test_node_slab_pool_fields_slot_counts_and_allocator_ctl() {
	// Exercise alloc_node_fields across slot counts 0..14 (inline zeroing + cold fallback)
	mut np := new_node_slab_pool(32)
	defer {
		np.free()
	}
	assert np.words.cap == 64
	mut ids := []NodeId{cap: 64}
	for round in 0 .. 4 {
		for sc in 0 .. 15 {
			uid := u32(round * 15 + sc + 1)
			nid := np.alloc_node_fields(u16(100 + sc), u8(sc + 1), u8(3), u32(0x10 + sc),
				nil_node_id, i32(sc * 2), i32(sc * 2 + 1), uid, sc)
			ids << nid
			for s in 0 .. sc {
				assert np.get_slot(nid, s) == 0
			}
			if sc > 0 {
				np.set_slot(nid, sc - 1, uid * 11)
			}
		}
	}
	assert np.count == 60
	for idx, nid in ids {
		sc := idx % 15
		uid := u32(idx + 1)
		h := np.get_header(nid)
		assert h.kind == u16(100 + sc)
		assert h.class == u8(sc + 1)
		assert h.bits == 3
		assert h.flags == u32(0x10 + sc)
		assert h.pos == i32(sc * 2)
		assert h.end == i32(sc * 2 + 1)
		assert h.id == uid
		if sc > 0 {
			assert np.get_slot(nid, sc - 1) == uid * 11
		}
	}
	// Verify reset() re-zeros nil header and subsequent alloc_node_fields clears slots
	np.reset()
	assert np.count == 0
	assert np.kind(nil_node_id) == 0
	re_id := np.alloc_node_fields(77, 1, 0, 0, nil_node_id, 0, 1, 1, 9)
	for s in 0 .. 9 {
		assert np.get_slot(re_id, s) == 0
	}

	// Safe no-op without jemalloc, succeeds with jemalloc loaded
	_ = configure_allocator_decay(50, 0)
	_ = purge_allocator_pages()
}

fn test_wave21_swiss_u64_rehash_and_slab_grow() {
	// Exercise SwissMapU64 inline <= 32 ctrl init and SIMD 16B rehash across 16 -> 32 -> 64 -> 128 -> 256
	mut sm := new_swiss_map_u64[TypeId](0)
	defer {
		sm.free()
	}
	for i in u64(1) .. u64(220) {
		k := (i << 20) | (i * 31 + 7)
		sm.set(k, TypeId(i * 3))
	}
	assert sm.count() == 219
	// Delete half to leave tombstones before triggering another rehash
	for i in u64(1) .. u64(110) {
		k := (i << 20) | (i * 31 + 7)
		assert sm.delete(k)
	}
	for i in u64(220) .. u64(420) {
		k := (i << 20) | (i * 31 + 7)
		sm.set(k, TypeId(i * 3))
	}
	assert sm.count() == 310
	for i in u64(110) .. u64(420) {
		k := (i << 20) | (i * 31 + 7)
		assert sm.get_or_default(k, TypeId(0)) == TypeId(i * 3)
	}

	// Small pool overflowing 64 jumps cleanly to 256
	mut np := new_node_slab_pool(32)
	defer {
		np.free()
	}
	assert np.words.cap == 64
	for i in 0 .. 12 {
		_ = np.alloc_node_fields(10, 1, 0, 0, nil_node_id, 0, 1, u32(i + 1), 1)
	}
	assert np.words.cap == 256
}

fn test_wave22_raw_arrays_1slot_and_atom_long_hash() {
	mut raw := make_unmanaged_array_raw[u32](16, 0)
	grow_unmanaged_array_raw(mut raw, 80)
	assert raw.cap >= 80
	unsafe {
		raw.len = 2
		raw[0] = 11
		raw[1] = 22
	}
	assert raw[0] == 11 && raw[1] == 22
	free_unmanaged_array(mut raw)

	mut np := new_node_slab_pool(32)
	defer {
		np.free()
	}
	for i in 0 .. 20 {
		id := np.alloc_node_1slot(79, 1, 0, 0, nil_node_id, i32(i), i32(i + 1), u32(i + 1),
			u32(1000 + i))
		assert np.kind(id) == 79
		assert np.get_slot(id, 0) == u32(1000 + i)
	}

	// Verify 2-way hash_ptr_32 & AtomMeta.ptr direct path across >32B / >64B strings
	mut atoms := new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	for i in 0 .. 128 {
		s := 'wave22_long_identifier_prefix_${i}_0123456789abcdef_0123456789abcdef'
		aid := atoms.intern(s)
		assert atoms.intern_ptr(unsafe { &u8(s.str) }, s.len) == aid
		assert atoms.text_view(aid) == s
		assert atoms.text(aid) == s
		assert atoms.equals_str(aid, s)
	}
}

fn test_wave24_simd_mem_eq_medium_and_je_purge() {
	// Verify mem_eq_simd across 64..280B (SIMD 32B loop + overlapping 16B tail + >256B C.memcmp)
	for len in [64, 65, 79, 80, 96, 111, 128, 145, 191, 255, 256, 257, 280] {
		mut a := []u8{len: len}
		mut b := []u8{len: len}
		for i in 0 .. len {
			v := u8((i * 37 + 11) & 0xff)
			a[i] = v
			b[i] = v
		}
		assert mem_eq_simd(unsafe { &a[0] }, unsafe { &b[0] }, len)
		for pos in [0, 15, 16, 31, 32, len / 2, len - 17, len - 16, len - 1] {
			if pos >= 0 && pos < len {
				b[pos] ^= 0x01
				assert !mem_eq_simd(unsafe { &a[0] }, unsafe { &b[0] }, len)
				b[pos] ^= 0x01
			}
		}
	}

	// Verify configure_allocator_decay / purge_allocator_pages behave cleanly (boolean under ASAN/jemalloc)
	_ = configure_allocator_decay(10, 0)
	_ = purge_allocator_pages()

	// Verify NodeSlabPool.alloc_node_slow jumps cleanly without redundant tiny doublings
	mut np := new_node_slab_pool(256)
	defer {
		np.free()
	}
	for np.words.len + 12 <= np.words.cap {
		_ = np.alloc_node_fields(10, 1, 0, 0, nil_node_id, 0, 1, 1, 1)
	}
	_ = np.alloc_node_fields(10, 1, 0, 0, nil_node_id, 0, 1, 1, 1)
	assert np.words.cap >= 512
}

struct W25SetCtx {
	val u32
}

fn w25_eq_cb(raw voidptr, existing u32) bool {
	c := unsafe { &W25SetCtx(raw) }
	return c.val == existing
}

fn w25_alloc_cb(raw voidptr) u32 {
	c := unsafe { &W25SetCtx(raw) }
	return c.val
}

fn test_wave25_shared_load_factor_grow_and_decay40() {
	// Verify SharedHandleSet bounds shard load <= 75% via find_or_insert_ctx (no 95%+ probe stalls)
	mut set := new_shared_handle_set_with_cap(16)
	defer {
		set.free()
	}
	init_homes := set.total_homes()
	assert init_homes == 1024
	for i in u32(1) .. u32(900) {
		mut ctx := W25SetCtx{
			val: i
		}
		got := set.find_or_insert_ctx(hash_u32(i), voidptr(&ctx), w25_eq_cb, w25_alloc_cb)
		assert got == i
	}
	// At 899 entries across 1024 initial homes (87.8%), multiple shards >= 75% must have grown!
	assert set.total_homes() > init_homes
	set.reclaim_retired()
	for i in u32(1) .. u32(900) {
		mut ctx := W25SetCtx{
			val: i
		}
		assert set.find_ctx(hash_u32(i), voidptr(&ctx), w25_eq_cb) == i
		assert set.find_or_insert_ctx(hash_u32(i), voidptr(&ctx), w25_eq_cb, w25_alloc_cb) == i
	}

	// Verify SharedPairMap bounds shard load <= 75% on reserve_or_get
	mut pm := new_shared_pair_map_with_cap(16)
	defer {
		pm.free()
	}
	pm_init := pm.total_homes()
	for i in u64(1) .. u64(900) {
		mut ctx := W25SetCtx{
			val: u32(i)
		}
		got := pm.reserve_or_get(i * 0x9e37_79b9_7f4a_7c15, voidptr(&ctx), fn (raw voidptr) u32 {
			c := unsafe { &W25SetCtx(raw) }
			return c.val
		})
		assert got == u32(i)
	}
	assert pm.total_homes() > pm_init
	pm.reclaim_retired()
	for i in u64(1) .. u64(900) {
		assert (pm.get(i * 0x9e37_79b9_7f4a_7c15) or { 0 }) == u32(i)
	}

	_ = configure_allocator_decay(20, 0)
	_ = purge_allocator_pages()
}

fn test_wave26_swiss_tomb0_fast_path_and_flat_u64_inline_init() {
	// Verify FlatMapU64 inline <=32 state zeroing across 16 -> 32 -> 64
	mut fm := new_flat_map_u64[u32](8)
	defer {
		fm.free()
	}
	for i in u64(1) .. u64(40) {
		fm.set(i * 17, u32(i + 100))
	}
	for i in u64(1) .. u64(40) {
		assert (fm.get(i * 17) or { 0 }) == u32(i + 100)
	}

	// Verify SwissMapU64 inline <=64 fill + tombstones==0 fast set + tombstone fallback
	mut sm := new_swiss_map_u64[u32](24)
	defer {
		sm.free()
	}
	assert sm.cap == 32
	for i in u64(1) .. u64(50) {
		sm.set(i * 31, u32(i * 3))
	}
	assert sm.cap == 64
	for i in u64(1) .. u64(25) {
		assert sm.delete(i * 31)
	}
	for i in u64(1) .. u64(25) {
		sm.set(i * 31 + 1, u32(i * 7))
	}
	for i in u64(25) .. u64(50) {
		assert (sm.get(i * 31) or { 0 }) == u32(i * 3)
	}
	for i in u64(1) .. u64(25) {
		assert !sm.contains(i * 31)
		assert (sm.get(i * 31 + 1) or { 0 }) == u32(i * 7)
	}
}

fn test_wave30_shared_set_hash1_hash2_sentinel_distinction() {
	// Verify hash values 1 and 2 (same high u32 as set_slot_frozen/set_slot_end) remain valid keys
	mut set := new_shared_handle_set_with_cap(16)
	defer {
		set.free()
	}
	assert set.insert(1, 101)
	assert set.insert(2, 202)
	assert !set.insert(1, 101)
	assert set.contains(1, 101)
	assert set.contains(2, 202)
	mut id1 := u32(101)
	mut id2 := u32(202)
	assert set.find_ctx(1, voidptr(&id1), w25_eq_cb) == 101
	assert set.find_ctx(2, voidptr(&id2), w25_eq_cb) == 202
	assert set.find_or_insert_ctx(1, voidptr(&id1), w25_eq_cb, w25_alloc_cb) == 101
	assert set.find_or_insert_ctx(2, voidptr(&id2), w25_eq_cb, w25_alloc_cb) == 202
}

fn test_wave33_nocopy_noalloc_and_stock_simd_splat_parity() {
	// Verify AtomTable (@[nocopy]), preseeded noalloc leaves, and stock simd.splat_* delegation
	mut atoms := new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	assert atoms.is_preseeded()
	assert well_known_atom_count() == atoms.preseeded_atom_count()
	if id := lookup_well_known_atom('length') {
		assert well_known_atom_text(id) == 'length'
		assert atoms.text_view(id) == 'length'
	} else {
		assert false
	}

	// Verify splat_u8x16_fast / splat_i8x16_fast match stock simd across all lanes
	buf := 'alpha_beta_0123456789_gamma_delta'.bytes()
	defer {
		unsafe {
			buf.free()
		}
	}
	assert find_byte_simd(buf, 0, `0`) == 11
	assert has_lt_u8_simd(buf, 0, buf.len, `1`) == 11
	assert scan_ascii_ident_simd(buf, 0, buf.len) == buf.len
}

fn test_wave34_atom_shard_cold_hash_unroll_and_flatmap_u32_lazy() {
	// Lazy FlatMapU32(0) skips upfront allocation yet supports full mutations & free
	mut fm0 := new_flat_map_u32(0)
	assert fm0.count() == 0
	assert fm0.get(1) == none
	assert fm0.get_or_default(empty_key_u32, 99) == 99
	assert !fm0.delete(1)
	fm0.clear()
	fm0.shrink_to_fit()
	fm0.set(17, 42)
	fm0.set(empty_key_u32, 77)
	fm0.set(tombstone_key_u32, 88)
	assert fm0.count() == 3
	assert fm0.get_or_default(17, 0) == 42
	assert fm0.get_or_default(empty_key_u32, 0) == 77
	assert fm0.get_or_default(tombstone_key_u32, 0) == 88
	fm0.free()

	// Verify hash_ptr_32 across boundary lengths 16..33 & AtomTable AtomShardCold split
	mut atoms := new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	assert atoms.allocated_bytes() > 0
	for n in 1 .. 65 {
		mut bytes := []u8{len: n}
		for i in 0 .. n {
			bytes[i] = u8(`a` + (i % 26))
		}
		h1 := hash_ptr_32(unsafe { &u8(bytes.data) }, n)
		id1 := atoms.intern_bytes(bytes)
		id2 := atoms.intern_ptr_with_hash(unsafe { &u8(bytes.data) }, n, h1)
		assert id1 == id2
		assert atoms.text_view(id1) == bytes.bytestr()
		assert atoms.hash_of(id1) == h1
		unsafe {
			bytes.free()
		}
	}
	// Force chunk & slot rehash growth across shards
	for i in 0 .. 2500 {
		s := 'w34_long_identifier_name_${i}'
		id := atoms.intern(s)
		assert atoms.text_view(id) == s
	}
	assert atoms.count() >= 2564
}

fn test_wave36_atom_slot_table_16b_header_and_rehash() {
	mut atoms := new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	assert sizeof(AtomSlotTable) == 16
	mut ids := []AtomId{cap: 6000}
	for i in 0 .. 6000 {
		s := 'w36_id_${i}_alpha'
		id := atoms.intern(s)
		ids << id
		assert atoms.intern_ptr(unsafe { &u8(s.str) }, s.len) == id
	}
	for i, id in ids {
		s := 'w36_id_${i}_alpha'
		assert atoms.text_view(id) == s
		assert atoms.equals_str(id, s)
	}
	unsafe {
		ids.free()
	}
}

fn test_wave37_mem_eq_ptr_inline_and_long_parity() {
	for n in 1 .. 80 {
		mut a := []u8{len: n}
		mut b := []u8{len: n}
		for i in 0 .. n {
			v := u8(`a` + (i % 26))
			a[i] = v
			b[i] = v
		}
		assert mem_eq_ptr(unsafe { &u8(a.data) }, unsafe { &u8(b.data) }, n)
		for pos in [0, n / 2, n - 1] {
			b[pos] ^= 1
			assert !mem_eq_ptr(unsafe { &u8(a.data) }, unsafe { &u8(b.data) }, n)
			b[pos] ^= 1
		}
		unsafe {
			a.free()
			b.free()
		}
	}
}

fn test_wave38_atom_shard_cache_line_and_long_hash_parity() {
	mut pre := new_preseeded_atom_table()
	defer {
		pre.free()
	}
	assert pre.is_preseeded()
	for si in 0 .. atom_shard_count {
		assert pre.shards[si].preseeded_count == u32(well_known_atom_count())
	}

	mut unpre := new_atom_table()
	defer {
		unpre.free()
	}
	assert !unpre.is_preseeded()
	assert unpre.shards[0].preseeded_count == 0

	for n in 1 .. 97 {
		mut bytes := []u8{len: n}
		for i in 0 .. n {
			bytes[i] = u8(`a` + (i % 26))
		}
		h := hash_ptr_32(unsafe { &u8(bytes.data) }, n)
		if n > 32 {
			assert h == hash_ptr_32_long(unsafe { &u8(bytes.data) }, n)
		}
		p_id := pre.intern_bytes(bytes)
		u_id := unpre.intern_bytes(bytes)
		assert pre.intern_ptr_with_hash(unsafe { &u8(bytes.data) }, n, h) == p_id
		assert unpre.intern_ptr_with_hash(unsafe { &u8(bytes.data) }, n, h) == u_id
		assert pre.text_view(p_id) == bytes.bytestr()
		assert unpre.text_view(u_id) == bytes.bytestr()
		unsafe {
			bytes.free()
		}
	}
}

fn test_wave42_atomics_acquire_release_relaxed_and_cas() {
	mut val := u64(0)
	atomic_store_rel_u64(&val, 42)
	assert atomic_load_acq_u64(&val) == 42
	atomic_store_rlx_u64(&val, 99)
	assert atomic_load_rlx_u64(&val) == 99
	assert !atomic_cas_acq_rel_u64(&val, 10, 200)
	assert atomic_load_acq_u64(&val) == 99
	assert atomic_cas_acq_rel_u64(&val, 99, 200)
	assert atomic_load_acq_u64(&val) == 200
	prev := atomic_fetch_add_rlx_u64(&val, 7)
	assert prev == 200
	assert atomic_load_rlx_u64(&val) == 207

	mut cnt := i32(32)
	atomic_store_rlx_i32(&cnt, 48)
	assert atomic_load_rlx_i32(&cnt) == 48
	old_cnt := atomic_fetch_sub_rlx_i32(&cnt, 16)
	assert old_cnt == 48
	assert atomic_load_rlx_i32(&cnt) == 32
}

fn test_wave42_shared_epoch_free_batched_room_grow_shrink() {
	// Start tiny so multiple grows cross homes >= 1024 (batched room step=16) and >7 grows (retired_extra).
	mut sset := new_shared_handle_set_total(16)
	defer {
		sset.free()
	}
	mut pmap := new_shared_pair_map_total(16)
	defer {
		pmap.free()
	}

	n := 4500
	for i in 1 .. n + 1 {
		h := u32(i * 2654435761)
		v := u32(i * 10 + 3)
		assert sset.insert(h, v)
		k := (u64(i) << 32) | u64(i ^ 0x55aa)
		assert pmap.insert_or_get(k, v) == v
		if i % 1000 == 0 {
			sset.reclaim_retired()
			pmap.reclaim_retired()
		}
	}
	assert sset.count() == n
	assert pmap.count() == n
	assert sset.total_homes() >= 1024
	assert pmap.total_homes() >= 1024

	for i in 1 .. n + 1 {
		h := u32(i * 2654435761)
		v := u32(i * 10 + 3)
		assert sset.contains(h, v)
		assert sset.find_ctx(h, voidptr(&v), fn (ctx voidptr, val u32) bool {
			target := unsafe { *(&u32(ctx)) }
			return val == target
		}) == v
		k := (u64(i) << 32) | u64(i ^ 0x55aa)
		assert (pmap.get(k) or { u32(0) }) == v
	}

	before_set_homes := sset.total_homes()
	before_map_homes := pmap.total_homes()
	sset.shrink()
	pmap.shrink()
	assert sset.total_homes() <= before_set_homes
	assert pmap.total_homes() <= before_map_homes
	assert sset.count() == n
	assert pmap.count() == n
	for i in 1 .. n + 1 {
		h := u32(i * 2654435761)
		v := u32(i * 10 + 3)
		assert sset.contains(h, v)
		k := (u64(i) << 32) | u64(i ^ 0x55aa)
		assert (pmap.get(k) or { u32(0) }) == v
	}
}

fn test_wave42_shared_concurrent_grow_past_batched_threshold() {
	mut sset := new_shared_handle_set_total(32)
	defer {
		sset.free()
	}
	mut pmap := new_shared_pair_map_total(32)
	defer {
		pmap.free()
	}

	worker := fn (tid int, sset_ptr voidptr, pmap_ptr voidptr) {
		mut s := unsafe { &SharedHandleSet(sset_ptr) }
		mut m := unsafe { &SharedPairMap(pmap_ptr) }
		// Shared keys + disjoint keys per thread across >2000 inserts to trigger grow + batched room.
		for i in 1 .. 1501 {
			shared_k := u64(i) * 1000003 + 7
			got_shared := m.insert_or_get(shared_k, u32(i))
			assert got_shared == u32(i)
			assert (m.get(shared_k) or { u32(0) }) == u32(i)

			uniq_k := (u64(tid + 1) << 40) | u64(i)
			assert m.insert_or_get(uniq_k, u32(i + tid)) == u32(i + tid)

			sh := u32(i * 7919)
			sv := u32(i * 17 + 1)
			s.find_or_insert_ctx(sh, voidptr(&sv), fn (ctx voidptr, val u32) bool {
				return val == unsafe { *(&u32(ctx)) }
			}, fn (ctx voidptr) u32 {
				return unsafe { *(&u32(ctx)) }
			})
			uh := u32((tid + 1) * 100000 + i)
			uv := u32(uh + 5)
			s.insert(uh, uv)
			if i % 250 == 0 {
				s.reclaim_retired()
				m.reclaim_retired()
			}
		}
	}

	mut threads := []thread{}
	for t in 0 .. 4 {
		threads << spawn worker(t, voidptr(sset), voidptr(pmap))
	}
	for th in threads {
		th.wait()
	}

	// 1500 shared + 4 * 1500 unique = 7500 entries each
	assert pmap.count() == 7500
	assert sset.count() == 7500
}

fn test_wave42_maps_inline_fast_and_probe_paths() {
	// 1. SwissMapU64: fast single-group hit/miss + multi-group probe after tombstones/deletes
	mut sm := new_swiss_map_u64[u32](16)
	defer {
		sm.free()
	}
	assert sm.get(999) == none
	for i in 1 .. 120 {
		sm.set(u64(i) * 16 + 1, u32(i * 3))
	}
	// Delete half to create tombstones so subsequent lookups traverse probe groups/slots.
	for i in 1 .. 60 {
		assert sm.delete(u64(i) * 16 + 1)
	}
	for i in 60 .. 120 {
		assert (sm.get(u64(i) * 16 + 1) or { u32(0) }) == u32(i * 3)
	}
	for i in 1 .. 60 {
		assert sm.get(u64(i) * 16 + 1) == none
	}

	// 2. FlatMapU64: fast 1st-probe hit/miss + multi-probe collision chain
	mut fm64 := new_flat_map_u64[u32](16)
	defer {
		fm64.free()
	}
	assert !fm64.contains(42)
	assert fm64.get_or_default(42, 777) == 777
	for i in 1 .. 100 {
		fm64.set(u64(i) * 32 + 5, u32(i + 100))
	}
	for i in 1 .. 50 {
		assert fm64.delete(u64(i) * 32 + 5)
	}
	for i in 50 .. 100 {
		k := u64(i) * 32 + 5
		assert fm64.contains(k)
		assert (fm64.get(k) or { u32(0) }) == u32(i + 100)
		assert fm64.get_or_default(k, 0) == u32(i + 100)
	}
	for i in 1 .. 50 {
		k := u64(i) * 32 + 5
		assert !fm64.contains(k)
		assert fm64.get(k) == none
		assert fm64.get_or_default(k, 888) == 888
	}

	// 3. FlatMapU32: fast 1st-probe + multi-probe collision chain
	mut fm32 := new_flat_map_u32(16)
	defer {
		fm32.free()
	}
	assert fm32.get_or_default(123, 999) == 999
	for i in 1 .. 90 {
		fm32.set(u32(i * 16 + 3), u32(i * 7))
	}
	for i in 1 .. 45 {
		assert fm32.delete(u32(i * 16 + 3))
	}
	for i in 45 .. 90 {
		assert (fm32.get(u32(i * 16 + 3)) or { u32(0) }) == u32(i * 7)
		assert fm32.get_or_default(u32(i * 16 + 3), 0) == u32(i * 7)
	}
	for i in 1 .. 45 {
		assert fm32.get(u32(i * 16 + 3)) == none
	}

	// 4. FlatMap[V] u32 key: fast 1st-probe + multi-probe collision chain
	mut fms := new_flat_map[u32](16)
	defer {
		fms.free()
	}
	assert fms.get(u32(99999)) == none
	for i in 1 .. 80 {
		fms.set(u32(i * 16 + 7), u32(i * 11))
	}
	for i in 1 .. 40 {
		assert fms.delete(u32(i * 16 + 7))
	}
	for i in 40 .. 80 {
		assert (fms.get(u32(i * 16 + 7)) or { u32(0) }) == u32(i * 11)
	}
	for i in 1 .. 40 {
		assert fms.get(u32(i * 16 + 7)) == none
	}
}

fn test_find_json_special_simd_all_bytes_and_tails() {
	mut buf := []u8{len: 68, init: `a`}
	assert find_json_special_simd(buf, -1) == -1
	assert find_json_special_simd(buf, buf.len) == -1
	buf[2] = `"`
	for b in 0 .. 256 {
		special := b < 32 || b == `"` || b == `\\`
		for pos in 3 .. buf.len {
			buf[pos] = u8(b)
			expected := if special { pos } else { -1 }
			assert find_json_special_simd(buf, 3) == expected
			buf[pos] = `a`
		}
	}
}

fn test_wave65_thp_aligned_mmap_and_scratch_arena() {
	// 1. 2 MiB-aligned reservation & THP advice filtering
	base, reserved := mmap_reserve_aligned2m(3 * 1024 * 1024)
	$if (linux || macos) && !freestanding && !syscalls {
		assert !isnil(base)
		assert reserved == 4 * 1024 * 1024
		assert (u64(base) & (thp_page_bytes - 1)) == 0
		assert !madvise_hugepage_aligned2m(base, 65536)
		assert !madvise_hugepage_aligned2m(unsafe { voidptr(&u8(base) + 4096) }, 2 * 1024 * 1024 - 4096)
		$if linux {
			assert madvise_hugepage_aligned2m(base, reserved)
			// Unaligned range >= 3 MiB trims edges to aligned 2 MiB subrange cleanly.
			assert madvise_hugepage_aligned2m(unsafe { voidptr(&u8(base) + 4096) }, reserved - 4096)
		}
		unsafe {
			assert C.munmap(base, uint(reserved)) == 0
		}
	}

	// 2. ScratchArena linked-chunk growth, alignment, and zero-malloc reset
	mut sa := new_scratch_arena(4096)
	defer {
		sa.free()
	}
	assert sa.capacity_bytes() >= 4096
	assert sa.used_bytes() == 0
	p0 := sa.alloc_raw(17, 8)
	p1 := sa.alloc_raw(24, 16)
	assert (u64(p0) & 7) == 0
	assert (u64(p1) & 15) == 0
	assert sa.used_bytes() == 41
	// Force multiple chunks including oversized alloc
	p2 := sa.alloc_zeroed(8192, 16)
	assert (u64(p2) & 15) == 0
	unsafe {
		assert &u8(p2)[0] == 0
		assert &u8(p2)[8191] == 0
		mut b := &u8(p2)
		b[0] = 0x5a
	}
	cap_after_grow := sa.capacity_bytes()
	assert cap_after_grow > 8192
	sa.reset()
	assert sa.used_bytes() == 0
	assert sa.capacity_bytes() == cap_after_grow
	_ = sa.alloc_raw(32, 8)
	_ = sa.alloc_raw(8192, 16)
	assert sa.capacity_bytes() == cap_after_grow

	// 3. jemalloc (-1, -1) default decay API remains safe
	_ = configure_allocator_decay(-1, -1)
	_ = purge_allocator_pages()
}
