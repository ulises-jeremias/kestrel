module main

import bench.micro.core
import os
import time

struct HeapNode {
mut:
	kind   u16
	class  u8
	bits   u8
	flags  u32
	parent &HeapNode = unsafe { nil }
	pos    i32
	end    i32
	id     u32
	child0 &HeapNode = unsafe { nil }
	child1 &HeapNode = unsafe { nil }
}

fn read_vm_hwm_kib() i64 {
	txt := os.read_file('/proc/self/status') or { return -1 }
	for line in txt.split_into_lines() {
		if line.starts_with('VmHWM:') {
			fields := line.fields()
			if fields.len >= 2 {
				return fields[1].i64()
			}
		}
	}
	return -1
}

@[noinline]
fn bench_slab_pool(n int, rounds int) (f64, u64) {
	mut checksum := u64(0)
	sw := time.new_stopwatch()
	for _ in 0 .. rounds {
		mut pool := core.new_node_slab_pool(n + 1)
		for i in 0 .. n {
			idx := pool.push(core.FlatNode{
				kind: u16(i & 255)
				parent: if i > 0 { u32(i) } else { u32(0) }
				pos: i32(i * 4)
				end: i32(i * 4 + 3)
				id: u32(i)
				slot0: u32(i ^ 0x55aa)
				slot1: u32(i + 1)
			})
			checksum += u64(idx)
		}
		for i in 1 .. pool.nodes.len {
			checksum += u64(pool.nodes[i].kind) + u64(pool.nodes[i].slot0)
		}
		pool.free()
	}
	return f64(sw.elapsed().microseconds()) / 1000.0, checksum
}

@[noinline]
fn bench_heap_nodes(n int, rounds int) (f64, u64) {
	mut checksum := u64(0)
	sw := time.new_stopwatch()
	for _ in 0 .. rounds {
		mut nodes := []&HeapNode{cap: n}
		for i in 0 .. n {
			parent := if i > 0 { nodes[i - 1] } else { unsafe { nil } }
			node := &HeapNode{
				kind: u16(i & 255)
				parent: parent
				pos: i32(i * 4)
				end: i32(i * 4 + 3)
				id: u32(i)
			}
			nodes << node
			checksum += u64(node.id)
		}
		for node in nodes {
			checksum += u64(node.kind) + u64(node.pos)
		}
		$if gc_none ? {
			for node in nodes {
				unsafe { free(node) }
			}
			unsafe { nodes.free() }
		}
	}
	return f64(sw.elapsed().microseconds()) / 1000.0, checksum
}

@[noinline]
fn bench_flat_map(n int, rounds int) (f64, u64) {
	mut checksum := u64(0)
	sw := time.new_stopwatch()
	for _ in 0 .. rounds {
		mut m := core.new_flat_map_u32(n)
		for i in u32(1) .. u32(n + 1) {
			m.set(i * 2654435761, i)
		}
		for i in u32(1) .. u32(n + 1) {
			if v := m.get(i * 2654435761) {
				checksum += u64(v)
			}
		}
		m.free()
	}
	return f64(sw.elapsed().microseconds()) / 1000.0, checksum
}

@[noinline]
fn bench_v_map(n int, rounds int) (f64, u64) {
	mut checksum := u64(0)
	sw := time.new_stopwatch()
	for _ in 0 .. rounds {
		mut m := map[u32]u32{}
		for i in u32(1) .. u32(n + 1) {
			m[i * 2654435761] = i
		}
		for i in u32(1) .. u32(n + 1) {
			checksum += u64(m[i * 2654435761])
		}
		$if gc_none ? {
			unsafe { m.free() }
		}
	}
	return f64(sw.elapsed().microseconds()) / 1000.0, checksum
}

@[noinline]
fn bench_arena_bytes(n int, rounds int) (f64, u64) {
	mut checksum := u64(0)
	sample := 'identifierNameToken123'.bytes()
	sw := time.new_stopwatch()
	for _ in 0 .. rounds {
		mut arena := core.new_bump_arena(u64(n) * 32)
		for i in 0 .. n {
			off := arena.alloc_bytes(u64(sample.len), 1)
			unsafe {
				C.memcpy(&arena.data[off], sample.data, sample.len)
			}
			checksum += u64(arena.data[off + u32(i & 7)])
		}
		arena.free()
	}
	unsafe {
		sample.free()
	}
	return f64(sw.elapsed().microseconds()) / 1000.0, checksum
}

fn main() {
	leak_only := '--leak-check' in os.args
	if leak_only {
		// Run strictly arena/pool/FlatMapU32 operations with explicit .free() to verify 0 leaks under -gc none -fsanitize=leak
		_, c1 := bench_slab_pool(100_000, 2)
		_, c2 := bench_flat_map(100_000, 2)
		_, c3 := bench_arena_bytes(100_000, 2)
		chk := c1 ^ c2 ^ c3
		C.printf(c'leak_check_ok checksum=%llu\n', chk)
		return
	}

	n_nodes := 500_000
	rounds := 5
	slab_ms, c1 := bench_slab_pool(n_nodes, rounds)
	rss_after_slab := read_vm_hwm_kib()

	heap_ms, c2 := bench_heap_nodes(n_nodes, rounds)
	rss_after_heap := read_vm_hwm_kib()

	fmap_ms, c3 := bench_flat_map(300_000, rounds)
	vmap_ms, c4 := bench_v_map(300_000, rounds)
	arena_ms, c5 := bench_arena_bytes(300_000, rounds)
	rss_final := read_vm_hwm_kib()

	println('slab_pool_ms=${slab_ms:.2f} heap_nodes_ms=${heap_ms:.2f} flat_map_ms=${fmap_ms:.2f} v_map_ms=${vmap_ms:.2f} arena_bytes_ms=${arena_ms:.2f} rss_slab_kib=${rss_after_slab} rss_heap_kib=${rss_after_heap} rss_final_kib=${rss_final} chk=${c1 ^ c2 ^ c3 ^ c4 ^ c5}')
}
