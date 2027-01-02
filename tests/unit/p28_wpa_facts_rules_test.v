module main

import src.checker
import src.mem
import time

fn p28_wpa_hash(fact u64) u64 {
	return (fact * u64(0x9e3779b97f4a7c15)) >> 40
}

fn p28_wpa_find_bloom_collision(base u64) u64 {
	target := p28_wpa_hash(base) & u64(131071)
	mut cand := base + 1
	for {
		if (p28_wpa_hash(cand) & u64(131071)) == target {
			return cand
		}
		cand++
	}
	return 0
}

fn p28_wpa_find_exact_bucket_collisions(bucket u64, need int) []u64 {
	mut out := []u64{cap: need}
	mut cand := u64(1)
	for out.len < need {
		if (p28_wpa_hash(cand) & u64(2047)) == bucket {
			out << cand
		}
		cand++
	}
	return out
}

fn test_shared_rules_rel_cycle_and_outer_taint() {
	mut r_fast := checker.new_shared_rules(.fast, false)
	assert r_fast.enabled
	assert r_fast.rel_cycle_seq == 0
	assert r_fast.cycle_seq == 0
	assert r_fast.limit_seq == 0

	// note_rel_cycle increments rel_cycle_seq independently of cycle_seq/limit_seq.
	r_fast.note_rel_cycle()
	assert r_fast.rel_cycle_seq == 1
	assert r_fast.cycle_seq == 0
	assert r_fast.limit_seq == 0
	assert r_fast.saw_cycle == true
	assert r_fast.saw_limit == false

	// reset_for_file clears per-file flags while preserving monotonic sequence counters.
	r_fast.reset_for_file()
	assert r_fast.saw_cycle == false
	assert r_fast.rel_cycle_seq == 1

	// note_limit preserves compatibility by advancing both cycle_seq and limit_seq.
	r_fast.note_limit()
	assert r_fast.cycle_seq == 1
	assert r_fast.limit_seq == 1
	assert r_fast.rel_cycle_seq == 1
	assert r_fast.saw_limit == true

	// Disabled SharedRules still tracks monotonic rel_cycle_seq without setting saw_cycle.
	mut r_off := checker.new_shared_rules(.single_threaded, false)
	assert !r_off.enabled
	r_off.note_rel_cycle()
	assert r_off.rel_cycle_seq == 1
	assert r_off.cycle_seq == 0
	assert r_off.saw_cycle == false

	// Outer-cycle taint helper models tsrs sharedresults.rs (reentry_depth < entry_depth).
	assert checker.outer_cycle_tainted(0, 1) == true
	assert checker.outer_cycle_tainted(2, 3) == true
	assert checker.outer_cycle_tainted(3, 3) == false
	assert checker.outer_cycle_tainted(4, 3) == false
	assert checker.outer_cycle_tainted(checker.no_reentry_depth, 5) == false
	assert checker.outer_cycle_tainted(checker.no_reentry_depth, checker.no_reentry_depth) == false

	assert r_fast.is_outer_cycle_tainted(checker.no_reentry_depth, 2, 1) == false
	assert r_fast.is_outer_cycle_tainted(2, 2, 1) == false
	assert r_fast.is_outer_cycle_tainted(1, 2, 1) == true
	assert r_fast.is_outer_cycle_tainted(checker.no_reentry_depth, 2, 0) == true
}

fn test_facts_exact_private_no_bloom_collateral_damage() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	me1 := u64(1) << 40
	me2 := u64(2) << 40
	fact_a := u64(0x10001)
	fact_b := p28_wpa_find_bloom_collision(fact_a)
	assert fact_b != 0 && fact_b != fact_a
	assert (p28_wpa_hash(fact_a) & u64(131071)) == (p28_wpa_hash(fact_b) & u64(131071))

	assert fw.begin(fact_a, me1, cancel) == true
	fw.end(fact_a, true)
	// fact_a itself is permanently blocked.
	assert fw.begin(fact_a, me2, cancel) == false
	// fact_b shares the exact same 131072-bit Bloom position, yet must NOT be blocked.
	assert fw.begin(fact_b, me2, cancel) == true
	fw.end(fact_b, false)
	// Re-acquiring fact_b after publish still works cleanly (no stale slot).
	assert fw.begin(fact_b, me1, cancel) == true
	fw.end(fact_b, false)

	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}

fn test_facts_end_transient_wakes_and_allows_retry_publish() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	fact := u64(0x54321)
	me1 := u64(1) << 40
	me2 := u64(2) << 40

	assert fw.begin(fact, me1, cancel) == true
	th := spawn fn (mut f checker.FactsInWork, k u64, m u64, tok &mem.CancelToken) (bool, i64) {
		t0 := time.ticks()
		got := f.begin(k, m, tok)
		return got, time.ticks() - t0
	}(mut fw, fact, me2, cancel)
	time.sleep(60 * time.millisecond)
	fw.end_transient(fact)
	got, elapsed := th.wait()
	assert got == true
	assert elapsed >= 40
	assert elapsed < 2000
	fw.end(fact, false)
	// Not poisoned permanently after end_transient.
	assert fw.begin(fact, me1, cancel) == true
	fw.end(fact, false)

	// Invalid keys are safely ignored.
	fw.end_transient(0)
	fw.end_transient(u64(1) << 40)
	fw.end(0, true)
	fw.end(u64(1) << 40, true)

	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}

fn test_facts_private_overflow_fallback_blocks_all() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	me := u64(1) << 40
	// Force 18 distinct facts onto the exact same priv_exact start bucket (probe cap = 16).
	colliding := p28_wpa_find_exact_bucket_collisions(7, 18)
	for fval in colliding {
		assert fw.begin(fval, me, cancel) == true
		fw.end(fval, true)
	}
	for fval in colliding {
		assert fw.begin(fval, me, cancel) == false
	}
	unsafe {
		colliding.free()
	}

	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}

fn test_facts_concurrent_mixed_publish_transient_private_leave() {
	mut fw := checker.new_facts_in_work()
	cancel := mem.new_cancel_token()
	mut threads := []thread{cap: 8}
	for w in 0 .. 8 {
		me := u64(w + 1) << 40
		threads << spawn fn (mut f checker.FactsInWork, id int, m u64, tok &mem.CancelToken) {
			for iter in 0 .. 64 {
				k := u64(0x9000 + (iter % 12))
				if f.begin(k, m, tok) {
					if k == 0x900b {
						f.end(k, true)
					} else if iter % 3 == 0 {
						f.end_transient(k)
					} else {
						f.end(k, false)
					}
				}
				if iter == 31 && id % 2 == 1 {
					f.leave(m)
				}
			}
			f.leave(m)
		}(mut fw, w, me, cancel)
	}
	for th in threads {
		th.wait()
	}
	// Permanent private fact must remain blocked; all other slots must be clean.
	assert fw.begin(u64(0x900b), u64(1) << 40, cancel) == false
	for k in u64(0x9000) .. u64(0x900b) {
		assert fw.begin(k, u64(1) << 40, cancel) == true
		fw.end(k, false)
	}

	fw.free()
	$if !gcboehm ? {
		unsafe {
			free(fw)
			free(cancel)
		}
	}
}
