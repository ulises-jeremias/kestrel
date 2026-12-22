module main

import bench.micro.core

fn test_bump_arena_and_slab_pool() {
	mut arena := core.new_bump_arena(4096)
	defer {
		arena.free()
	}
	off1 := arena.alloc_bytes(13, 8)
	off2 := arena.alloc_bytes(4, 8)
	assert off1 == 0
	assert off2 == 16
	u32_idx := arena.alloc_u32_slice(10)
	assert u32_idx == 5 // 20 / 4

	mut pool := core.new_node_slab_pool(16)
	defer {
		pool.free()
	}
	id1 := pool.push(core.FlatNode{ kind: 42, pos: 10, end: 20 })
	id2 := pool.push(core.FlatNode{ kind: 99, pos: 20, end: 30 })
	assert id1 == 1
	assert id2 == 2
	assert pool.nodes[id1].kind == 42
	assert pool.nodes[id2].kind == 99
}

fn test_flat_map_u32() {
	mut m := core.new_flat_map_u32(16)
	defer {
		m.free()
	}
	for i in u32(1) .. u32(500) {
		m.set(i * 7, i * 13)
	}
	for i in u32(1) .. u32(500) {
		v := m.get(i * 7) or { panic('missing key') }
		assert v == i * 13
	}
	assert m.get(u32(123456)) == none
	// Update existing key
	m.set(7, 999)
	assert m.get(7) or { 0 } == 999
}

fn test_simd_vs_swar_scanners() {
	sample := 'const x = "hello world \\"escaped\\"";\n/* block comment * not end */ let y = 1;\n// line 3\nident_123$foo + bar\n'.bytes()
	assert core.scan_newlines_swar(sample) == 4
	assert core.scan_newlines_simd(sample) == 4

	q_pos := sample.index(`"`)
	assert q_pos >= 0
	assert core.find_string_end_swar(sample, q_pos + 1) == core.find_string_end_simd(sample, q_pos + 1)

	bc_pos := sample.index(`*`)
	assert bc_pos >= 0
	assert core.find_block_comment_end_swar(sample, bc_pos + 1) == core.find_block_comment_end_simd(sample, bc_pos + 1)

	tbl := core.make_ident_table()
	id_pos := 80 // inside "ident_123$foo"
	assert core.scan_ident_table(sample, id_pos, &tbl) == core.scan_ident_swar(sample, id_pos, &tbl)
}

fn test_concurrent_raw_atomic_and_sharded_mutex() {
	mut raw := core.new_raw_atomic_slots(1024)
	defer {
		raw.free()
	}
	mut threads := []thread{}
	for t in 0 .. 4 {
		tid := u32(t + 1)
		threads << spawn fn [mut raw, tid] () {
			for i in u32(1) .. u32(101) {
				key := tid * 1000 + i
				got := raw.insert_or_get(key, key * 3)
				assert got == key * 3
			}
		}()
	}
	threads.wait()
	for t in 0 .. 4 {
		tid := u32(t + 1)
		for i in u32(1) .. u32(101) {
			key := tid * 1000 + i
			assert raw.lookup(key) == key * 3
		}
	}

	mut sm := core.new_sharded_mutex_map(32)
	mut threads2 := []thread{}
	for t in 0 .. 4 {
		tid := u32(t + 1)
		threads2 << spawn fn [mut sm, tid] () {
			for i in u32(1) .. u32(101) {
				key := tid * 1000 + i
				got := sm.insert_or_get(key, key * 5)
				assert got == key * 5
			}
		}()
	}
	threads2.wait()
	for t in 0 .. 4 {
		tid := u32(t + 1)
		for i in u32(1) .. u32(101) {
			key := tid * 1000 + i
			assert sm.lookup(key) == key * 5
		}
	}
}
