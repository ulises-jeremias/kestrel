module main

import src.checker
import src.mem
import time

fn wpd_hash(fact u64) u64 {
	return (fact * u64(0x9e3779b97f4a7c15)) >> 40
}

fn wpd_find_collision(base u64, mask u64) u64 {
	target := wpd_hash(base) & mask
	mut cand := base + 1
	for {
		if (wpd_hash(cand) & mask) == target {
			return cand
		}
		cand++
	}
	return 0
}

fn test_wpd_cond_work_exact_private_zero_false_positives() {
	mut cw := checker.new_cond_work_table()
	cancel := mem.new_cancel_token()
	fact_a := u64(0x12345)
	// Collides in both the legacy 131072-bit Bloom array and the 16384-slot exact table.
	fact_bloom_coll := wpd_find_collision(fact_a, u64(131071))
	fact_slot_coll := wpd_find_collision(fact_a, u64(16383))
	assert fact_bloom_coll != fact_a
	assert fact_slot_coll != fact_a
	assert (wpd_hash(fact_a) & u64(131071)) == (wpd_hash(fact_bloom_coll) & u64(131071))
	assert (wpd_hash(fact_a) & u64(16383)) == (wpd_hash(fact_slot_coll) & u64(16383))

	assert cw.begin(fact_a, 0, cancel) == true
	cw.end(fact_a, true)

	// Exact match is blocked.
	assert cw.begin(fact_a, 1, cancel) == false
	// Legacy Bloom collision and exact-slot collision must NOT be falsely blocked.
	assert cw.begin(fact_bloom_coll, 1, cancel) == true
	cw.end(fact_bloom_coll, false)
	assert cw.begin(fact_slot_coll, 1, cancel) == true
	cw.end(fact_slot_coll, true)

	// Overwriting the direct-mapped slot with fact_slot_coll evicts fact_a cleanly without FP.
	assert cw.begin(fact_slot_coll, 0, cancel) == false
	assert cw.begin(fact_a, 0, cancel) == true
	cw.end(fact_a, true)
	assert cw.begin(fact_a, 1, cancel) == false
	assert cw.begin(fact_slot_coll, 1, cancel) == true
	cw.end(fact_slot_coll, false)

	cw.free()
	$if !gcboehm ? {
		unsafe {
			free(cw)
			free(cancel)
		}
	}
}

fn test_wpd_cond_work_wait_wake_priv_and_pub() {
	mut cw := checker.new_cond_work_table()
	cancel := mem.new_cancel_token()
	fact_priv := u64(0x23456)
	fact_pub := u64(0x34567)

	assert cw.begin(fact_priv, 0, cancel) == true
	th_priv := spawn fn (mut t checker.CondWorkTable, k u64, tok &mem.CancelToken) bool {
		return t.begin(k, 1, tok)
	}(mut cw, fact_priv, cancel)
	time.sleep(20 * time.millisecond)
	cw.end(fact_priv, true)
	got_priv := th_priv.wait()
	assert got_priv == false

	assert cw.begin(fact_pub, 0, cancel) == true
	th_pub := spawn fn (mut t checker.CondWorkTable, k u64, tok &mem.CancelToken) bool {
		return t.begin(k, 1, tok)
	}(mut cw, fact_pub, cancel)
	time.sleep(20 * time.millisecond)
	cw.end(fact_pub, false)
	got_pub := th_pub.wait()
	assert got_pub == true
	cw.end(fact_pub, false)

	cw.free()
	$if !gcboehm ? {
		unsafe {
			free(cw)
			free(cancel)
		}
	}
}

fn test_wpd_cond_work_concurrent_stress() {
	mut cw := checker.new_cond_work_table()
	cancel := mem.new_cancel_token()
	mut threads := []thread{cap: 8}
	for w in 0 .. 8 {
		threads << spawn fn (mut t checker.CondWorkTable, id int, tok &mem.CancelToken) {
			for iter in 0 .. 128 {
				k := u64(0x40000 + (iter % 24))
				if t.begin(k, id, tok) {
					t.end(k, (iter + id) % 3 == 0)
				}
			}
		}(mut cw, w, cancel)
	}
	for th in threads {
		th.wait()
	}
	cw.free()
	$if !gcboehm ? {
		unsafe {
			free(cw)
			free(cancel)
		}
	}
}

fn test_wpd_relation_cache_512_drops_dead_shared_map() {
	mut rc := checker.new_relation_cache_sized(true, 512)
	assert isnil(rc.shared_map)
	assert !isnil(rc.overflow_map)
	assert rc.overflow_map.alloc_bytes() == u64(65536) * 16
	rc.init_l1(512)
	rc.set(mem.TypeId(10), mem.TypeId(20), .true_)
	assert rc.get(mem.TypeId(10), mem.TypeId(20)) == .true_
	rc.set(mem.TypeId(11), mem.TypeId(21), .false_)
	assert rc.get_shared_only(mem.TypeId(11), mem.TypeId(21)) == .false_
	rc.set_l1_only(mem.TypeId(12), mem.TypeId(22), .false_)
	assert rc.get_l1_only(mem.TypeId(12), mem.TypeId(22)) == .false_
	assert rc.count() == 2
	rc.free()
}
