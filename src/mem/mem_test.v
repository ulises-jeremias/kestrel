module mem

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
		kind: 42
		class: 3
		bits: 7
		flags: 0x10
		parent: nil_node_id
		pos: 10
		end: 25
		id: 1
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
