module m1_acceptance

import src.mem
import sync.stdatomic

fn default_kind_fn(b []u8) u16 {
	return u16(b.len)
}

fn test_atom_table_and_name_cache_size_buckets_and_unicode() {
	mut table := mem.new_atom_table()
	mut nc := mem.new_name_cache()
	defer {
		nc.free()
		table.free()
	}

	assert table.intern('') == mem.empty_atom_id
	assert table.intern_bytes([]u8{}) == mem.empty_atom_id
	assert table.text(mem.empty_atom_id) == ''
	assert (table.get('') or { mem.AtomId(999) }) == mem.empty_atom_id
	assert table.equals_bytes(mem.empty_atom_id, []u8{})
	assert table.len_of(mem.empty_atom_id) == 0
	assert table.hash_of(mem.empty_atom_id) == 0

	// Short (1..16B), Long (17..32B), Very Long (>32B), plus Unicode across all buckets
	cases := [
		'a',
		'ab',
		'abc',
		'abcd',
		'abcdefg',
		'abcdefgh', // exact 8B
		'abcdefghi',
		'0123456789abcde', // 15B
		'0123456789abcdef', // exact 16B
		'0123456789abcdefg', // 17B (long bucket start)
		'0123456789abcdef0123456', // 23B
		'0123456789abcdef01234567', // exact 24B
		'0123456789abcdef012345678', // 25B
		'0123456789abcdef0123456789abcde', // 31B
		'0123456789abcdef0123456789abcdef', // exact 32B
		'0123456789abcdef0123456789abcdefX', // 33B (>32B bucket start)
		'long_identifier_name_with_64_bytes_total_padding_0123456789abcde', // 64B
		'very_long_'.repeat(30) + 'end', // 303B
		'αβγ', // 6B UTF-8
		'变量名称_🚀', // 17B UTF-8 (long bucket)
		'unicode_identifier_αβγδεζηθικλμνξοπρστυφχψω_😀🚀🔥', // >32B UTF-8
	]

	mut ids := []mem.AtomId{cap: cases.len}
	for s in cases {
		// Test near buffer end (pos + len == buf.len) as well as padded buffer
		buf := s.bytes()
		id1, k1 := nc.get_or_intern(mut table, buf, 0, buf.len, default_kind_fn)
		assert id1 != mem.empty_atom_id
		assert k1 == u16(buf.len)
		assert table.text(id1) == s
		assert table.equals_bytes(id1, buf)
		assert table.len_of(id1) == buf.len
		assert (table.get(s) or { mem.empty_atom_id }) == id1
		assert (table.get_bytes(buf) or { mem.empty_atom_id }) == id1

		// Second lookup from cache
		id2, k2 := nc.get_or_intern(mut table, buf, 0, buf.len, default_kind_fn)
		assert id2 == id1
		assert k2 == k1

		// Padded buffer with offset > 0 and trailing bytes
		mut padded := '___'.bytes()
		padded << buf
		padded << '______trailing_padding______'.bytes()
		id3, k3 := nc.get_or_intern(mut table, padded, 3, buf.len, default_kind_fn)
		assert id3 == id1
		assert k3 == k1

		// Direct table intern must match
		assert table.intern(s) == id1
		assert table.intern_bytes(buf) == id1
		ids << id1
	}

	// Ensure all distinct strings yielded distinct AtomIds
	mut seen := map[u32]bool{}
	for id in ids {
		assert u32(id) !in seen
		seen[u32(id)] = true
	}
	assert table.count() == cases.len

	// Reset NameCache and re-intern via cache miss -> AtomTable hit
	nc.reset()
	for idx, s in cases {
		buf := s.bytes()
		id_after, _ := nc.get_or_intern(mut table, buf, 0, buf.len, default_kind_fn)
		assert id_after == ids[idx]
	}

	// Direct lookup_short / insert_short API & empty BumpArena push_bytes edge
	nc.insert_short(0x1234, 0, 2, ids[1], 42)
	lk_id, lk_kind, lk_ok := nc.lookup_short(0x1234, 0, 2)
	assert lk_ok && lk_id == ids[1] && lk_kind == 42
}

fn test_atom_table_and_name_cache_multithreaded_collision_and_resize_stress() {
	mut table := mem.new_atom_table()
	defer {
		table.free()
	}

	// Pre-build a shared corpus spanning short, long, >32B, and Unicode keys
	// Enough distinct entries (>5000) to force multiple shard rehashes (>64 homes/shard)
	// and multiple 64 KiB byte chunks in AtomTable, plus cache slot collisions in NameCache.
	total_unique := 6000
	mut corpus := []string{cap: total_unique}
	for i in 0 .. total_unique {
		match i % 4 {
			0 {
				corpus << 's_${i}'
			}
			1 {
				// 17..32B
				corpus << 'long_ident_${i:06}_xy'
			}
			2 {
				// >32B
				corpus << 'very_long_identifier_prefix_${i:08}_suffix_padding_extra'
			}
			else {
				corpus << 'uni_${i}_αβ_🚀'
			}
		}
	}

	thread_count := 8
	mut threads := []thread{cap: thread_count}
	mut per_thread_ids := [][]mem.AtomId{len: thread_count, init: []mem.AtomId{len: total_unique}}

	for t in 0 .. thread_count {
		threads << spawn fn [mut table, corpus, mut per_thread_ids, t, total_unique] () {
			mut nc := mem.new_name_cache()
			defer {
				nc.free()
			}
			// Vary traversal stride per thread to induce concurrent collisions & growths
			stride := (t * 2 + 1)
			mut idx := (t * 7919) % total_unique
			// Make sure stride is coprime or just visit every index in permutation
			if stride % 2 == 0 {
				idx = 0
			}
			_ = idx
			for step in 0 .. total_unique {
				i := if t % 2 == 0 {
					(step * 7 + t * 131) % total_unique
				} else {
					(total_unique - 1 - ((step * 11 + t * 97) % total_unique))
				}
				s := corpus[i]
				b := s.bytes()
				id, k := nc.get_or_intern(mut table, b, 0, b.len, default_kind_fn)
				assert id != mem.empty_atom_id
				assert k == u16(b.len)
				per_thread_ids[t][i] = id
			}
			// Re-verify all lookups hit identical IDs
			for i in 0 .. total_unique {
				b := corpus[i].bytes()
				id2, _ := nc.get_or_intern(mut table, b, 0, b.len, default_kind_fn)
				assert id2 == per_thread_ids[t][i]
			}
		}()
	}
	threads.wait()

	// Note: because step*7 % 6000 and step*11 % 6000 cover all 6000 elements (gcd(7,6000)=1, gcd(11,6000)=1),
	// every thread interned all 6000 strings and must agree on every single AtomId.
	assert table.count() == total_unique
	for i in 0 .. total_unique {
		expected := per_thread_ids[0][i]
		assert expected != mem.empty_atom_id
		assert table.text(expected) == corpus[i]
		for t in 1 .. thread_count {
			assert per_thread_ids[t][i] == expected
		}
	}
}

fn test_shared_handle_set_and_pair_map_concurrent_resize_and_race() {
	// Start very small (1 -> clamped to 64 homes/shard) and insert enough entries
	// across 64 shards (>16_000) to guarantee multiple shard growths under contention.
	mut sset := mem.new_shared_handle_set(16)
	mut spair := mem.new_shared_pair_map(16)
	defer {
		sset.free()
		spair.free()
	}

	assert !sset.contains(0, 0)
	assert !sset.insert(0, 0)
	assert spair.get(0) == none

	total_items := 20000
	thread_count := 8
	mut threads := []thread{cap: thread_count}

	// Contend on key 0 and shared keys + disjoint keys concurrently
	for t in 0 .. thread_count {
		threads << spawn fn [mut sset, mut spair, t, total_items] () {
			// Contend on key 0 in SharedPairMap
			z := spair.insert_or_get(0, u32(100 + t))
			assert z >= 100 && z < u32(100 + 8)

			for i in u32(1) .. u32(total_items + 1) {
				// Mix traversal direction across threads
				id := if (t & 1) == 0 { i } else { u32(total_items + 1) - i }
				h := mem.hash_u32(id)
				_ = sset.insert(h, id)
				key := (u64(id) << 32) | u64(id ^ u32(0xa5a5))
				got := spair.insert_or_get(key, id * 7 + 3)
				assert got == id * 7 + 3
			}

			// Concurrent lookups during/after inserts
			for i in u32(1) .. u32(total_items + 1) {
				h := mem.hash_u32(i)
				assert sset.contains(h, i)
				key := (u64(i) << 32) | u64(i ^ u32(0xa5a5))
				assert (spair.get(key) or { 0 }) == i * 7 + 3
			}
		}()
	}
	threads.wait()

	assert sset.count() == total_items
	assert spair.count() == total_items + 1 // +1 for key 0

	// Test find_or_insert under contention with atomic ID allocator
	mut id_alloc := mem.new_atomic_id_allocator(100000)
	mut find_threads := []thread{cap: thread_count}
	shared_keys := 500
	mut won_ids := [][]u32{len: thread_count, init: []u32{len: shared_keys}}
	for t in 0 .. thread_count {
		find_threads << spawn fn [mut sset, mut id_alloc, mut won_ids, t, shared_keys] () {
			for k in 0 .. shared_keys {
				target_hash := mem.hash_u32(u32(k + 500000))
				// Note: eq checks if id matches expected bucket encoding via low bits
				// Here each k has unique hash so matching hash is unique in our test
				won := sset.find_or_insert(target_hash, fn (_ u32) bool {
					return true
				}, fn [mut id_alloc] () u32 {
					return id_alloc.alloc()
				})
				won_ids[t][k] = won
			}
		}()
	}
	find_threads.wait()

	for k in 0 .. shared_keys {
		winner := won_ids[0][k]
		assert winner >= 100000
		for t in 1 .. thread_count {
			assert won_ids[t][k] == winner
		}
	}
	assert sset.count() == total_items + shared_keys

	// Forced 32-bit hash collision in SharedHandleSet.find_or_insert (eq returns false for wrong id)
	col_hash := u32(0xdead_beef)
	id_a := sset.find_or_insert(col_hash, fn (id u32) bool {
		return id == 900001
	}, fn () u32 {
		return 900001
	})
	id_b := sset.find_or_insert(col_hash, fn (id u32) bool {
		return id == 900002
	}, fn () u32 {
		return 900002
	})
	assert id_a == 900001 && id_b == 900002
	assert sset.contains(col_hash, 900001)
	assert sset.contains(col_hash, 900002)
	_ = stdatomic.load_u64(&id_alloc.next)
}

fn test_flat_map_u32_boundary_keys_and_tombstones() {
	mut m := mem.new_flat_map_u32(8)
	defer {
		m.free()
	}

	boundary_keys := [u32(0), u32(1), u32(0xffff_fffe), u32(0xffff_ffff)]
	for idx, k in boundary_keys {
		assert !m.contains(k)
		assert m.get(k) == none
		m.set(k, u32(1000 + idx))
		assert m.contains(k)
		assert (m.get(k) or { 0 }) == u32(1000 + idx)
	}
	assert m.count() == 4

	// Overwrite boundary keys
	for idx, k in boundary_keys {
		m.set(k, u32(2000 + idx))
		assert (m.get(k) or { 0 }) == u32(2000 + idx)
	}
	assert m.count() == 4

	// Trigger multiple rehashes while boundary keys are present
	for i in u32(2) .. u32(2000) {
		m.set(i, i ^ u32(0x1234_5678))
	}
	assert m.count() == 4 + 1998 - 0 // keys 2..1999 are 1998 keys, disjoint from 0,1,fffe,ffff
	for idx, k in boundary_keys {
		assert (m.get(k) or { 0 }) == u32(2000 + idx)
	}

	// Delete half the regular keys (tombstone churn) and re-verify boundary keys
	for i in u32(2) .. u32(1000) {
		assert m.delete(i)
		assert !m.delete(i)
		assert m.get(i) == none
	}
	for idx, k in boundary_keys {
		assert (m.get(k) or { 0 }) == u32(2000 + idx)
	}

	// Delete boundary keys and re-insert them
	for k in boundary_keys {
		assert m.delete(k)
		assert !m.delete(k)
		assert !m.contains(k)
		assert m.get(k) == none
	}
	for idx, k in boundary_keys {
		m.set(k, u32(3000 + idx))
		assert (m.get(k) or { 0 }) == u32(3000 + idx)
	}
	for i in u32(1000) .. u32(2000) {
		assert (m.get(i) or { 0 }) == (i ^ u32(0x1234_5678))
	}

	m.clear()
	assert m.count() == 0
	for k in boundary_keys {
		assert !m.contains(k)
	}
}

fn test_bump_arena_slab_pool_and_node_slab_pool_growth_reset_free() {
	// BumpArena growth across multiple doublings + alignments + reset + free
	mut arena := mem.new_bump_arena(64) // clamps to 4096
	a0 := arena.alloc_bytes(3, 1)
	assert a0 == 0
	a1 := arena.alloc_bytes(5, 8)
	assert a1 == 8
	a2 := arena.alloc_bytes(16, 16)
	assert a2 == 16
	a3 := arena.alloc_zeroed(32, 32)
	assert a3 == 32
	zero_slice := arena.slice(a3, 32)
	for b in zero_slice {
		assert b == 0
	}

	// Grow past initial 4096 capacity to >40 KiB
	mut offsets := []u32{}
	for i in 0 .. 100 {
		off, ln := arena.push_string('block_${i:04}_' + 'x'.repeat(500))
		assert ln == 511
		offsets << off
	}
	assert arena.used_bytes() > 50000
	assert arena.slice(offsets[0], 11).bytestr() == 'block_0000_'
	assert arena.slice(offsets[99], 11).bytestr() == 'block_0099_'

	// Reset and reuse
	arena.reset()
	assert arena.used_bytes() == 0
	w_idx := arena.alloc_u32_slice(8)
	assert w_idx == 0
	arena.set_u32(w_idx, 0x11223344)
	arena.set_u32(w_idx + 7, 0xdeadc0de)
	assert arena.get_u32(w_idx) == 0x11223344
	assert arena.get_u32(w_idx + 7) == 0xdeadc0de
	arena.free()

	// SlabPool growth + reset + free
	mut pool := mem.new_slab_pool[u64](16)
	assert pool.len() == 1
	assert pool.active_count() == 0
	assert pool.get(0) == 0
	for i in 1 .. 500 {
		id := pool.push(u64(i * 101))
		assert id == u32(i)
	}
	assert pool.active_count() == 499
	for i in 1 .. 500 {
		assert pool.get(u32(i)) == u64(i * 101)
	}
	z_id := pool.alloc_zero()
	assert pool.get(z_id) == 0
	pool.set(z_id, 987654321)
	assert pool.get(z_id) == 987654321
	pool.reset()
	assert pool.active_count() == 0
	assert pool.len() == 1
	assert pool.push(42) == 1
	pool.free()

	// NodeSlabPool growth + reset + free
	mut npool := mem.new_node_slab_pool(32) // clamps to 256 words
	assert npool.kind(mem.nil_node_id) == 0
	assert npool.flags(mem.nil_node_id) == 0
	assert npool.parent(mem.nil_node_id) == mem.nil_node_id

	mut node_ids := []mem.NodeId{}
	for i in 0 .. 200 {
		slots := i % 7
		nid := npool.alloc_node(mem.NodeHeader{
			kind: u16(100 + (i % 50))
			class: u8(i % 128)
			bits: u8(i & 0xff)
			flags: u32(i * 3)
			parent: if i == 0 { mem.nil_node_id } else { node_ids[i - 1] }
			pos: i * 10
			end: i * 10 + 5
			id: u32(i + 1)
		}, slots)
		for s in 0 .. slots {
			npool.set_slot(nid, s, u32(i * 100 + s))
		}
		node_ids << nid
	}
	assert npool.count == 200
	for i, nid in node_ids {
		h := npool.get_header(nid)
		assert h.kind == u16(100 + (i % 50))
		assert h.class == u8(i % 128)
		assert h.bits == u8(i & 0xff)
		assert h.flags == u32(i * 3)
		assert h.pos == i * 10
		assert h.end == i * 10 + 5
		assert h.id == u32(i + 1)
		slots := i % 7
		for s in 0 .. slots {
			assert npool.get_slot(nid, s) == u32(i * 100 + s)
		}
	}
	npool.set_flags(node_ids[0], 0xabcdef01)
	npool.set_parent(node_ids[0], node_ids[1])
	assert npool.flags(node_ids[0]) == 0xabcdef01
	assert npool.parent(node_ids[0]) == node_ids[1]

	npool.reset()
	assert npool.count == 0
	assert npool.kind(mem.nil_node_id) == 0
	n_after := npool.alloc_node(mem.NodeHeader{
		kind: 999
	}, 1)
	assert n_after == mem.NodeId(mem.node_header_words)
	npool.free()
}

fn test_swar_alignment_utf8_and_crlf_boundary_edge_cases() {
	// 1. Alignment 0..7 and sub-8B / exact-8B / >8B lengths
	for align in 0 .. 8 {
		mut buf := []u8{len: 40, init: `a`}
		target_pos := 16 + align
		buf[target_pos] = `X`
		// Search starting at every offset 0..8
		for start in 0 .. 8 {
			assert mem.find_byte_swar(buf, start, `X`) == target_pos
			assert mem.find_byte_swar(buf, start, `Z`) == -1
			assert mem.find_any_byte2(buf, start, `Y`, `X`) == target_pos
			assert mem.find_any_byte3(buf, start, `Y`, `Z`, `X`) == target_pos
			assert mem.find_any_byte4(buf, start, `W`, `Y`, `Z`, `X`) == target_pos
		}
		assert mem.count_byte_swar(buf, `X`) == 1
		assert mem.count_byte_swar(buf, `a`) == 39
	}

	// Short buffers (lengths 0..15)
	for len in 0 .. 16 {
		mut b := []u8{len: len, init: `a`}
		if len > 0 {
			b[len - 1] = `\n`
			assert mem.find_byte_swar(b, 0, `\n`) == len - 1
			assert mem.find_newline_swar(b, 0) == len - 1
			assert mem.count_byte_swar(b, `\n`) == 1
		} else {
			assert mem.find_byte_swar(b, 0, `\n`) == -1
			assert mem.find_newline_swar(b, 0) == -1
			assert mem.count_byte_swar(b, `\n`) == 0
		}
	}

	// 2. \r\n straddling 8-byte boundaries (offsets 7/8, 15/16, 23/24)
	for boundary in [8, 16, 24] {
		mut buf := []u8{len: 36, init: `x`}
		buf[boundary - 1] = `\r`
		buf[boundary] = `\n`
		assert mem.find_newline_swar(buf, 0) == boundary - 1
		assert mem.find_byte_swar(buf, 0, `\n`) == boundary
		assert mem.find_newline_swar(buf, boundary) == boundary
		assert mem.find_newline_swar(buf, boundary + 1) == -1
		assert mem.count_byte_swar(buf, `\r`) == 1
		assert mem.count_byte_swar(buf, `\n`) == 1
	}

	// 3. Multi-byte UTF-8 high-bit detection across offsets 0..17
	for pos in 0 .. 18 {
		mut buf := []u8{len: 24, init: `a`}
		assert mem.is_ascii_swar(buf)
		buf[pos] = 0xc3
		assert !mem.is_ascii_swar(buf)
	}

	// 4. bytes_equal_swar across lengths 0..25 with single-byte tail diffs
	for len in 0 .. 26 {
		a := []u8{len: len, init: `k`}
		mut b := a.clone()
		assert mem.bytes_equal_swar(a, b)
		if len > 0 {
			b[len - 1] = `q`
			assert !mem.bytes_equal_swar(a, b)
		}
	}
	assert !mem.bytes_equal_swar([u8(`a`)], [u8(`a`), `b`])
}
