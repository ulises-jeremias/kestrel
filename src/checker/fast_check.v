module checker

import ast
import diag
import mem
import os
import sync
import time

fn C.pthread_cond_broadcast(voidptr) i32
fn C.pthread_cond_signal(voidptr) i32
fn C.pthread_cond_wait(voidptr, voidptr) i32
fn C.sched_yield() i32

// ============================================================================
// FactsInWork: 16-shard non-blocking/micro-timed dedup for heavy exports
// ============================================================================

const facts_places = 4096
const facts_words = 2048
const facts_priv_slots = 2048
const facts_priv_mask = u64(facts_priv_slots - 1)
const facts_priv_probe = 16
const facts_shards = 16
const facts_max_workers = 64
const facts_wait_stride = 8
const facts_fact_mask = (u64(1) << 40) - 1
const facts_thread_mask = ((u64(1) << 16) - 1) << 40
const facts_waited_bit = u64(1) << 63
const facts_wait_step_ns = i64(2_000_000)
const facts_longest_wait_ms = i64(5000)

const facts_trace_table_cap = 131072
const facts_trace_table_mask = u64(facts_trace_table_cap - 1)
const facts_trace_state_priv = u64(1) << 40
const facts_trace_state_pub = u64(1) << 41
const facts_trace_state_dup_priv = u64(1) << 42
const facts_trace_state_priv_after_pub = u64(1) << 43
const facts_trace_state_pub_after_priv = u64(1) << 44

struct FactsTrace {
mut:
	mu                     C.pthread_mutex_t
	table                  &u64 = unsafe { nil }
	table_overflow         u64
	exact_unique_priv      u64
	exact_unique_pub       u64
	exact_both             u64
	begin_calls            u64
	begin_won              u64
	begin_priv_hit         u64
	begin_priv_bloom_fp    u64
	begin_slot_coll        u64
	begin_self_reenter     u64
	wait_enter             u64
	wait_won               u64
	wait_lost_priv         u64
	wait_lost_priv_fp      u64
	wait_lost_other        u64
	wait_loops             u64
	wait_circles           u64
	wait_timeouts          u64
	wait_total_ms          u64
	wait_max_ms            u64
	end_pub                u64
	end_priv               u64
	end_transient          u64
	end_priv_dup           u64
	end_priv_bloom_already u64
	end_priv_after_pub     u64
	end_pub_after_priv     u64
	end_woke               u64
	leave_calls            u64
	leave_released         u64
	tag_begin              [5]u64
	tag_won                [5]u64
	tag_priv_hit           [5]u64
	tag_priv_fp            [5]u64
	tag_slot_coll          [5]u64
	tag_wait               [5]u64
	tag_wait_ms            [5]u64
	tag_end_pub            [5]u64
	tag_end_priv           [5]u64
	tag_end_priv_dup       [5]u64
}

@[inline]
fn fact_tag_idx(fact u64) int {
	return match fact >> 37 {
		0 { 0 }
		2 { 1 }
		4 { 2 }
		5 { 3 }
		6 { 4 }
		else { 0 }
	}
}

fn new_facts_trace() &FactsTrace {
	mut t := &FactsTrace{
		table: mem.alloc_noscan_array[u64](facts_trace_table_cap)
	}
	unsafe {
		C.pthread_mutex_init(&t.mu, nil)
	}
	return t
}

fn (mut t FactsTrace) free() {
	if !isnil(t.table) {
		unsafe {
			C.pthread_mutex_destroy(&t.mu)
			mem.free_noscan(t.table)
			t.table = nil
		}
	}
}

fn (mut t FactsTrace) is_exact_priv(fact u64) bool {
	C.pthread_mutex_lock(&t.mu)
	mut idx := ((fact * u64(0x9e3779b97f4a7c15)) >> 40) & facts_trace_table_mask
	mut found := false
	for _ in 0 .. 64 {
		entry := unsafe { t.table[idx] }
		if entry == 0 {
			break
		}
		if (entry & facts_fact_mask) == fact {
			found = (entry & facts_trace_state_priv) != 0
			break
		}
		idx = (idx + 1) & facts_trace_table_mask
	}
	C.pthread_mutex_unlock(&t.mu)
	return found
}

fn (mut t FactsTrace) note_end(fact u64, is_private bool) {
	C.pthread_mutex_lock(&t.mu)
	mut idx := ((fact * u64(0x9e3779b97f4a7c15)) >> 40) & facts_trace_table_mask
	mut stored := false
	for _ in 0 .. 64 {
		entry := unsafe { t.table[idx] }
		if entry == 0 {
			st := if is_private {
				t.exact_unique_priv++
				facts_trace_state_priv
			} else {
				t.exact_unique_pub++
				facts_trace_state_pub
			}
			unsafe {
				t.table[idx] = fact | st
			}
			stored = true
			break
		}
		if (entry & facts_fact_mask) == fact {
			mut next := entry
			had_priv := (entry & facts_trace_state_priv) != 0
			had_pub := (entry & facts_trace_state_pub) != 0
			if is_private {
				if had_priv {
					next |= facts_trace_state_dup_priv
					mem.atomic_fetch_add_rlx_u64(&t.end_priv_dup, 1)
					mem.atomic_fetch_add_rlx_u64(&t.tag_end_priv_dup[fact_tag_idx(fact)], 1)
				} else {
					t.exact_unique_priv++
					next |= facts_trace_state_priv
					if had_pub {
						t.exact_both++
						next |= facts_trace_state_priv_after_pub
						mem.atomic_fetch_add_rlx_u64(&t.end_priv_after_pub, 1)
					}
				}
			} else if !had_pub {
				t.exact_unique_pub++
				next |= facts_trace_state_pub
				if had_priv {
					t.exact_both++
					next |= facts_trace_state_pub_after_priv
					mem.atomic_fetch_add_rlx_u64(&t.end_pub_after_priv, 1)
				}
			}
			unsafe {
				t.table[idx] = next
			}
			stored = true
			break
		}
		idx = (idx + 1) & facts_trace_table_mask
	}
	if !stored {
		t.table_overflow++
	}
	C.pthread_mutex_unlock(&t.mu)
}

fn (mut t FactsTrace) update_max_wait(ms u64) {
	for {
		cur := mem.atomic_load_rlx_u64(&t.wait_max_ms)
		if ms <= cur {
			return
		}
		if mem.atomic_cas_acq_rel_u64(&t.wait_max_ms, cur, ms) {
			return
		}
	}
}

fn (f &FactsInWork) dump_trace() {
	if isnil(f.trace) {
		return
	}
	t := f.trace
	mut pop := u64(0)
	for i in 0 .. facts_words {
		mut w := mem.atomic_load_rlx_u64(unsafe { f.priv + i })
		for w != 0 {
			w &= w - 1
			pop++
		}
	}
	mut exact_used := u64(0)
	for i in 0 .. facts_priv_slots {
		if mem.atomic_load_rlx_u64(unsafe { f.priv_exact + i }) != 0 {
			exact_used++
		}
	}
	ovf := mem.atomic_load_rlx_u64(&f.priv_has_overflow)
	tot_bits := u64(facts_words * 64)
	fp_pct := if t.begin_priv_hit > 0 {
		f64(t.begin_priv_bloom_fp) * 100.0 / f64(t.begin_priv_hit)
	} else {
		0.0
	}
	fill_pct := f64(pop) * 100.0 / f64(tot_bits)
	eprintln('[FACTS_TRACE] begin=${t.begin_calls} won=${t.begin_won} priv_hit=${t.begin_priv_hit} priv_fp=${t.begin_priv_bloom_fp} (${fp_pct:.2f}%) slot_coll=${t.begin_slot_coll} self_reenter=${t.begin_self_reenter}')
	eprintln('[FACTS_TRACE] wait=${t.wait_enter} wait_won=${t.wait_won} wait_lost_priv=${t.wait_lost_priv} (fp=${t.wait_lost_priv_fp}) wait_lost_other=${t.wait_lost_other} loops=${t.wait_loops} circles=${t.wait_circles} timeouts=${t.wait_timeouts} total_ms=${t.wait_total_ms} max_ms=${t.wait_max_ms}')
	eprintln('[FACTS_TRACE] end_pub=${t.end_pub} end_priv=${t.end_priv} end_tr=${t.end_transient} dup_priv=${t.end_priv_dup} bloom_already=${t.end_priv_bloom_already} priv_after_pub=${t.end_priv_after_pub} pub_after_priv=${t.end_pub_after_priv} woke=${t.end_woke} leave=${t.leave_calls}/${t.leave_released}')
	eprintln('[FACTS_TRACE] priv_exact=${exact_used}/${facts_priv_slots} ovf=${ovf} priv_bits=${pop}/${tot_bits} (${fill_pct:.2f}%) uniq_priv=${t.exact_unique_priv} uniq_pub=${t.exact_unique_pub} both=${t.exact_both} overflow=${t.table_overflow}')
	names := ['sym', 'rm', 'ta', 'ret', 'sig']
	for i in 0 .. 5 {
		eprintln('[FACTS_TRACE] tag=${names[i]} begin=${t.tag_begin[i]} won=${t.tag_won[i]} priv_hit=${t.tag_priv_hit[i]} priv_fp=${t.tag_priv_fp[i]} slot_coll=${t.tag_slot_coll[i]} wait=${t.tag_wait[i]} wait_ms=${t.tag_wait_ms[i]} end_pub=${t.tag_end_pub[i]} end_priv=${t.tag_end_priv[i]} dup_priv=${t.tag_end_priv_dup[i]}')
	}
}

struct FactShard {
mut:
	mu   C.pthread_mutex_t
	cond C.pthread_cond_t
	pad  [5]u64
}

@[nocopy]
pub struct FactsInWork {
mut:
	places            &u64 = unsafe { nil }
	priv              &u64 = unsafe { nil }
	priv_exact        &u64 = unsafe { nil }
	priv_has_overflow u64
	shards            &FactShard  = unsafe { nil }
	trace             &FactsTrace = unsafe { nil }
	pad_hdr           [2]u64
	worker_wait       [facts_max_workers * facts_wait_stride]u64
}

@[inline]
fn atomic_swap_u64(ptr &u64, val u64) u64 {
	return mem.atomic_swap_acq_rel_u64(ptr, val)
}

@[inline]
fn atomic_fetch_or_u64(ptr &u64, bits u64) u64 {
	return mem.atomic_fetch_or_acq_rel_u64(ptr, bits)
}

pub fn new_facts_in_work() &FactsInWork {
	// `mem.alloc_noscan_array` uses `C.calloc`, so buffers are already zero-initialized.
	mut places := mem.alloc_noscan_array[u64](facts_places)
	mut priv := mem.alloc_noscan_array[u64](facts_words)
	mut priv_exact := mem.alloc_noscan_array[u64](facts_priv_slots)
	mut shards := mem.alloc_noscan_array[FactShard](facts_shards)
	unsafe {
		for i in 0 .. facts_shards {
			C.pthread_mutex_init(&shards[i].mu, nil)
			C.pthread_cond_init(&shards[i].cond, nil)
		}
	}
	trace := if os.getenv('KESTREL_TRACE_FACTS') == '1' {
		new_facts_trace()
	} else {
		unsafe { &FactsTrace(nil) }
	}
	return &FactsInWork{
		places:     places
		priv:       priv
		priv_exact: priv_exact
		shards:     shards
		trace:      trace
	}
}

pub fn (mut f FactsInWork) free() {
	if !isnil(f.trace) {
		f.trace.free()
		$if !gcboehm ? {
			unsafe {
				free(f.trace)
			}
		}
		f.trace = unsafe { nil }
	}
	if !isnil(f.shards) {
		unsafe {
			for i in 0 .. facts_shards {
				C.pthread_cond_destroy(&f.shards[i].cond)
				C.pthread_mutex_destroy(&f.shards[i].mu)
			}
			mem.free_noscan(f.shards)
			f.shards = nil
		}
	}
	if !isnil(f.places) {
		unsafe {
			mem.free_noscan(f.places)
			f.places = nil
		}
	}
	if !isnil(f.priv) {
		unsafe {
			mem.free_noscan(f.priv)
			f.priv = nil
		}
	}
	if !isnil(f.priv_exact) {
		unsafe {
			mem.free_noscan(f.priv_exact)
			f.priv_exact = nil
		}
	}
}

@[inline]
fn fact_hash(fact u64) u64 {
	return (fact * u64(0x9e3779b97f4a7c15)) >> 40
}

@[inline]
fn fact_slot_idx(fact u64) u64 {
	return fact_hash(fact) & u64(facts_places - 1)
}

@[inline]
fn (f &FactsInWork) place_ptr_slot(slot_idx u64) &u64 {
	return unsafe { f.places + slot_idx }
}

@[inline]
fn (f &FactsInWork) is_private(fact u64) bool {
	h := fact_hash(fact)
	mut idx := h & facts_priv_mask
	for _ in 0 .. facts_priv_probe {
		cur := mem.atomic_load_acq_u64(unsafe { f.priv_exact + idx })
		if cur == 0 {
			break
		}
		if cur == fact {
			return true
		}
		idx = (idx + 1) & facts_priv_mask
	}
	if mem.atomic_load_acq_u64(&f.priv_has_overflow) != 0 {
		widx := (h >> 6) & u64(facts_words - 1)
		bit := u64(1) << (h & 63)
		return (mem.atomic_load_rlx_u64(unsafe { f.priv + widx }) & bit) != 0
	}
	return false
}

@[noinline]
fn (mut f FactsInWork) mark_private(fact u64) {
	h := fact_hash(fact)
	mut idx := h & facts_priv_mask
	for _ in 0 .. facts_priv_probe {
		ptr := unsafe { f.priv_exact + idx }
		cur := mem.atomic_load_acq_u64(ptr)
		if cur == fact {
			return
		}
		if cur == 0 {
			if mem.atomic_cas_acq_rel_u64(ptr, 0, fact) {
				return
			}
			if mem.atomic_load_acq_u64(ptr) == fact {
				return
			}
		}
		idx = (idx + 1) & facts_priv_mask
	}
	// Probe chain full: set fallback Bloom bit first, then publish overflow flag.
	widx := (h >> 6) & u64(facts_words - 1)
	bit := u64(1) << (h & 63)
	pptr := unsafe { f.priv + widx }
	if (mem.atomic_load_rlx_u64(pptr) & bit) == 0 {
		atomic_fetch_or_u64(pptr, bit)
	}
	if mem.atomic_load_rlx_u64(&f.priv_has_overflow) == 0 {
		mem.atomic_store_rel_u64(&f.priv_has_overflow, 1)
	}
}

@[direct_array_access]
fn (f &FactsInWork) is_circle(fact u64, me u64) bool {
	mut cur_fact := fact
	for _ in 0 .. facts_max_workers {
		now := mem.atomic_load_acq_u64(f.place_ptr_slot(fact_slot_idx(cur_fact)))
		if (now & facts_fact_mask) != cur_fact {
			return false
		}
		holder := now & facts_thread_mask
		if holder == me {
			return true
		}
		hw := int(holder >> 40) - 1
		if hw < 0 || hw >= facts_max_workers {
			return false
		}
		next_fact := mem.atomic_load_acq_u64(unsafe { &f.worker_wait[0] + hw * facts_wait_stride })
		if next_fact == 0 {
			return false
		}
		cur_fact = next_fact
	}
	return true
}

@[noinline]
fn (mut f FactsInWork) trace_begin_call(fact u64) {
	mem.atomic_fetch_add_rlx_u64(&f.trace.begin_calls, 1)
	mem.atomic_fetch_add_rlx_u64(&f.trace.tag_begin[fact_tag_idx(fact)], 1)
}

@[noinline]
fn (mut f FactsInWork) trace_begin_priv(fact u64) {
	tag := fact_tag_idx(fact)
	mem.atomic_fetch_add_rlx_u64(&f.trace.begin_priv_hit, 1)
	mem.atomic_fetch_add_rlx_u64(&f.trace.tag_priv_hit[tag], 1)
	if !f.trace.is_exact_priv(fact) {
		mem.atomic_fetch_add_rlx_u64(&f.trace.begin_priv_bloom_fp, 1)
		mem.atomic_fetch_add_rlx_u64(&f.trace.tag_priv_fp[tag], 1)
	}
}

@[noinline]
fn (mut f FactsInWork) trace_wait_done(fact u64, start_ms i64, loops u64, hit_circle bool, hit_timeout bool, won bool, is_priv_after bool) {
	elapsed := u64(time.ticks() - start_ms)
	tag := fact_tag_idx(fact)
	mem.atomic_fetch_add_rlx_u64(&f.trace.wait_enter, 1)
	mem.atomic_fetch_add_rlx_u64(&f.trace.tag_wait[tag], 1)
	mem.atomic_fetch_add_rlx_u64(&f.trace.wait_loops, loops)
	mem.atomic_fetch_add_rlx_u64(&f.trace.wait_total_ms, elapsed)
	mem.atomic_fetch_add_rlx_u64(&f.trace.tag_wait_ms[tag], elapsed)
	f.trace.update_max_wait(elapsed)
	if hit_circle {
		mem.atomic_fetch_add_rlx_u64(&f.trace.wait_circles, 1)
	}
	if hit_timeout {
		mem.atomic_fetch_add_rlx_u64(&f.trace.wait_timeouts, 1)
	}
	if won {
		mem.atomic_fetch_add_rlx_u64(&f.trace.wait_won, 1)
	} else if is_priv_after {
		mem.atomic_fetch_add_rlx_u64(&f.trace.wait_lost_priv, 1)
		if !f.trace.is_exact_priv(fact) {
			mem.atomic_fetch_add_rlx_u64(&f.trace.wait_lost_priv_fp, 1)
		}
	} else {
		mem.atomic_fetch_add_rlx_u64(&f.trace.wait_lost_other, 1)
	}
}

@[noinline]
fn (mut f FactsInWork) trace_end(fact u64, is_private bool) {
	tag := fact_tag_idx(fact)
	if is_private {
		mem.atomic_fetch_add_rlx_u64(&f.trace.end_priv, 1)
		mem.atomic_fetch_add_rlx_u64(&f.trace.tag_end_priv[tag], 1)
		h := fact_hash(fact)
		widx := (h >> 6) & u64(facts_words - 1)
		bit := u64(1) << (h & 63)
		if (mem.atomic_load_rlx_u64(unsafe { f.priv + widx }) & bit) != 0 {
			mem.atomic_fetch_add_rlx_u64(&f.trace.end_priv_bloom_already, 1)
		}
		f.trace.note_end(fact, true)
	} else {
		mem.atomic_fetch_add_rlx_u64(&f.trace.end_pub, 1)
		mem.atomic_fetch_add_rlx_u64(&f.trace.tag_end_pub[tag], 1)
		f.trace.note_end(fact, false)
	}
}

@[noinline]
fn (mut f FactsInWork) wait(fact u64, me u64, slot_idx u64, cancel &mem.CancelToken) bool {
	w := int(me >> 40) - 1
	if w < 0 || w >= facts_max_workers {
		return false
	}
	mut prof_fw_t0 := u64(0)
	$if kestrel_prof ? {
		prof_fw_t0 = prof_now_ns()
	}
	_ = prof_fw_t0
	place_ptr := f.place_ptr_slot(slot_idx)
	mut prof_owner_w := -1
	$if kestrel_prof ? {
		now0 := mem.atomic_load_acq_u64(place_ptr)
		if (now0 & facts_fact_mask) == fact {
			prof_owner_w = int((now0 & facts_thread_mask) >> 40) - 1
		}
	}
	_ = prof_owner_w
	for _ in 0 .. 32 {
		now := mem.atomic_load_acq_u64(place_ptr)
		if (now & facts_fact_mask) != fact {
			$if kestrel_prof ? {
				if mut pw := prof_worker(w) {
					dt := prof_now_ns() - prof_fw_t0
					tag := fact_tag_idx(fact)
					pw.facts_wait_calls++
					pw.facts_wait_spin_hits++
					pw.facts_wait_ns += dt
					pw.facts_wait_tag_calls[tag]++
					pw.facts_wait_tag_ns[tag] += dt
				}
			}
			return !f.is_private(fact)
				&& mem.atomic_cas_acq_rel_u64(place_ptr, 0, fact | me)
		}
		if !isnil(cancel) && cancel.is_cancelled() {
			$if kestrel_prof ? {
				if mut pw := prof_worker(w) {
					dt := prof_now_ns() - prof_fw_t0
					tag := fact_tag_idx(fact)
					pw.facts_wait_calls++
					pw.facts_wait_spin_hits++
					pw.facts_wait_ns += dt
					pw.facts_wait_tag_calls[tag]++
					pw.facts_wait_tag_ns[tag] += dt
				}
			}
			return false
		}
		mem.cpu_pause()
	}
	shard := unsafe { &f.shards[slot_idx & u64(facts_shards - 1)] }
	ww_ptr := unsafe { &f.worker_wait[0] + w * facts_wait_stride }
	start_ms := time.ticks()
	C.pthread_mutex_lock(&shard.mu)
	mem.atomic_store_rel_u64(ww_ptr, fact)
	mut loops := u64(0)
	mut hit_circle := false
	mut hit_timeout := false
	for {
		now := mem.atomic_load_acq_u64(place_ptr)
		if (now & facts_fact_mask) != fact || (!isnil(cancel) && cancel.is_cancelled()) {
			break
		}
		if (time.ticks() - start_ms) >= facts_longest_wait_ms {
			hit_timeout = true
			break
		}
		if f.is_circle(fact, me) {
			hit_circle = true
			break
		}
		if !mem.atomic_cas_acq_rel_u64(place_ptr, now, now | facts_waited_bit) {
			continue
		}
		loops++
		mut ts := C.timespec{}
		C.clock_gettime(C.CLOCK_REALTIME, &ts)
		add_ns := ts.tv_nsec + facts_wait_step_ns
		if add_ns >= 1_000_000_000 {
			ts.tv_sec += add_ns / 1_000_000_000
			ts.tv_nsec = add_ns % 1_000_000_000
		} else {
			ts.tv_nsec = add_ns
		}
		C.pthread_cond_timedwait(&shard.cond, &shard.mu, &ts)
	}
	mem.atomic_store_rel_u64(ww_ptr, 0)
	C.pthread_mutex_unlock(&shard.mu)
	is_priv_after := f.is_private(fact)
	won := !is_priv_after && mem.atomic_cas_acq_rel_u64(place_ptr, 0, fact | me)
	$if kestrel_prof ? {
		if mut pw := prof_worker(w) {
			dt := prof_now_ns() - prof_fw_t0
			tag := fact_tag_idx(fact)
			pw.facts_wait_calls++
			pw.facts_wait_ns += dt
			pw.facts_wait_loops += loops
			if hit_circle {
				pw.facts_wait_circles++
			}
			if hit_timeout {
				pw.facts_wait_timeouts++
			}
			pw.facts_wait_tag_calls[tag]++
			pw.facts_wait_tag_ns[tag] += dt
			if dt >= 5_000_000 && pw.slow_facts_len < prof_slow_facts_cap {
				pw.slow_facts[pw.slow_facts_len] = ProfSlowFact{
					fact:     fact
					wait_ns:  dt
					loops:    loops
					owner_w:  prof_owner_w
					won:      won
					priv_end: is_priv_after
					circle:   hit_circle
					timeout:  hit_timeout
				}
				pw.slow_facts_len++
			}
		}
	}
	if !isnil(f.trace) {
		f.trace_wait_done(fact, start_ms, loops, hit_circle, hit_timeout, won, is_priv_after)
	}
	return won
}

pub fn (mut f FactsInWork) begin(fact u64, me u64, cancel &mem.CancelToken) bool {
	if me == 0 || fact == 0 || (fact & ~facts_fact_mask) != 0 {
		return false
	}
	// Skip FactsInWork waiting for type aliases (tag 2) and declaration signatures (tag 4):
	// matching ts-rattle's facts_in_work.rs (which only coordinates sym and ret), keeping rm
	// for t3-web stampede protection while breaking 2-hop sig/ta convoys (e.g. t3-mobile
	// useNavigation.d.ts:293, t3-web fileRoute.d.ts:1262 priv=true, excalidraw AppClassProperties).
	tag := fact_tag_idx(fact)
	if tag == 2 || tag == 4 {
		return false
	}
	if !isnil(f.trace) {
		f.trace_begin_call(fact)
	}
	if f.is_private(fact) {
		if !isnil(f.trace) {
			f.trace_begin_priv(fact)
		}
		return false
	}
	slot_idx := fact_slot_idx(fact)
	place_ptr := f.place_ptr_slot(slot_idx)
	if mem.atomic_cas_acq_rel_u64(place_ptr, 0, fact | me) {
		if !isnil(f.trace) {
			mem.atomic_fetch_add_rlx_u64(&f.trace.begin_won, 1)
			mem.atomic_fetch_add_rlx_u64(&f.trace.tag_won[tag], 1)
		}
		return true
	}
	now := mem.atomic_load_acq_u64(place_ptr)
	if (now & facts_fact_mask) == fact {
		if (now & facts_thread_mask) != me {
			return f.wait(fact, me, slot_idx, cancel)
		}
		if !isnil(f.trace) {
			mem.atomic_fetch_add_rlx_u64(&f.trace.begin_self_reenter, 1)
		}
		return false
	}
	if !isnil(f.trace) {
		mem.atomic_fetch_add_rlx_u64(&f.trace.begin_slot_coll, 1)
		mem.atomic_fetch_add_rlx_u64(&f.trace.tag_slot_coll[fact_tag_idx(fact)], 1)
	}
	return false
}

@[noinline]
fn (mut f FactsInWork) tell_shard(shard_idx u64) {
	shard := unsafe { &f.shards[shard_idx & u64(facts_shards - 1)] }
	C.pthread_mutex_lock(&shard.mu)
	C.pthread_cond_broadcast(&shard.cond)
	C.pthread_mutex_unlock(&shard.mu)
}

pub fn (mut f FactsInWork) end(fact u64, is_private bool) {
	if fact == 0 || (fact & ~facts_fact_mask) != 0 {
		return
	}
	if !isnil(f.trace) {
		f.trace_end(fact, is_private)
	}
	if is_private {
		f.mark_private(fact)
	}
	slot_idx := fact_slot_idx(fact)
	prev := atomic_swap_u64(f.place_ptr_slot(slot_idx), 0)
	if (prev & facts_waited_bit) != 0 {
		if !isnil(f.trace) {
			mem.atomic_fetch_add_rlx_u64(&f.trace.end_woke, 1)
		}
		f.tell_shard(slot_idx)
	}
}

// end_transient releases waiters on `fact` without permanently marking it private,
// so a subsequent worker outside a transient cycle or probe can retry publishing it.
pub fn (mut f FactsInWork) end_transient(fact u64) {
	if fact == 0 || (fact & ~facts_fact_mask) != 0 {
		return
	}
	if !isnil(f.trace) {
		mem.atomic_fetch_add_rlx_u64(&f.trace.end_transient, 1)
	}
	slot_idx := fact_slot_idx(fact)
	prev := atomic_swap_u64(f.place_ptr_slot(slot_idx), 0)
	if (prev & facts_waited_bit) != 0 {
		if !isnil(f.trace) {
			mem.atomic_fetch_add_rlx_u64(&f.trace.end_woke, 1)
		}
		f.tell_shard(slot_idx)
	}
}

pub fn (mut f FactsInWork) leave(me u64) {
	if me == 0 || isnil(f.places) {
		return
	}
	if !isnil(f.trace) {
		mem.atomic_fetch_add_rlx_u64(&f.trace.leave_calls, 1)
	}
	mut woke_mask := u32(0)
	for i in 0 .. facts_places {
		ptr := unsafe { f.places + i }
		now := mem.atomic_load_acq_u64(ptr)
		if (now & facts_thread_mask) == me {
			prev := atomic_swap_u64(ptr, 0)
			if !isnil(f.trace) {
				mem.atomic_fetch_add_rlx_u64(&f.trace.leave_released, 1)
			}
			if (prev & facts_waited_bit) != 0 {
				woke_mask |= u32(1) << u32(i & (facts_shards - 1))
			}
		}
	}
	if woke_mask != 0 {
		for s in 0 .. facts_shards {
			if (woke_mask & (u32(1) << u32(s))) != 0 {
				f.tell_shard(u64(s))
			}
		}
	}
}

// ============================================================================
// UnionCallRing: Per-worker direct-mapped memo for 2..4-member get_union_type
// ============================================================================

pub const union_ring_slots = 512
pub const union_ring_mask = 511

pub struct UnionCallSlot {
pub mut:
	t0     mem.TypeId
	t1     mem.TypeId
	t2     mem.TypeId
	t3     mem.TypeId
	len    u32
	result mem.TypeId
}

pub const tp_mask_cache_slots = 16384
pub const tp_mask_cache_mask = u64(16383)

pub struct TpMaskSlot {
pub mut:
	ty   u32
	flag u32
	mask u64
}

pub const sig_tp_mask_cache_slots = 8192
pub const sig_tp_mask_cache_mask = u64(8191)

pub const anon_obj_cache_slots = 4096
pub const anon_obj_cache_mask = u64(4095)

pub const promoted_inst_words = 2048
pub const promoted_inst_mask = u64((2048 * 64) - 1)
pub const promoted_sig_words = 1024
pub const promoted_sig_mask = u64((1024 * 64) - 1)
pub const promoted_rsym_words = 1024
pub const promoted_rsym_mask = u64((1024 * 64) - 1)
pub const bf_has_mod_words = 512

pub struct AnonObjSlot {
pub mut:
	hash      u64
	tid       u32
	obj_flags u32
}

pub struct UnionCallRing {
pub mut:
	bf_has_mod_bits       [bf_has_mod_words]u64
	cur_bf_atom_bloom     [8]u64
	cur_bf_atom_bloom_ptr voidptr
	cur_bf_atom_bloom_ok  bool
	cur_bf_bloom_lookups  u32
	xbf_atom_bloom        [8]u64
	xbf_atom_bloom_ptr    voidptr
	xbf_atom_bloom_ok     bool
	xbf_bloom_lookups     u32
	slots                 [union_ring_slots]UnionCallSlot
	tp_mask_slots         [tp_mask_cache_slots]TpMaskSlot
	sig_tp_mask_slots     [sig_tp_mask_cache_slots]TpMaskSlot
	anon_obj_slots        [anon_obj_cache_slots]AnonObjSlot
	promoted_inst_bits    [promoted_inst_words]u64
	promoted_sig_bits     [promoted_sig_words]u64
	promoted_rsym_bits    [promoted_rsym_words]u64
}

// ============================================================================
// ResSymL2Slot: Per-worker 32K direct-mapped L2 symbol resolution cache
// ============================================================================

pub const res_sym_l2_slots = 32768
pub const res_sym_l2_mask = u64(32767)

pub struct ResSymL2Slot {
pub mut:
	key u64
	val u32
	pad u32
}

// ============================================================================
// FileQueue: Dependency-aware & weight-prioritized work-stealing queue
// ============================================================================

@[nocopy]
pub struct FileQueue {
mut:
	mu                 sync.Mutex
	weights            []u64
	importers          [][]int
	open_imports       []int // -1 means already taken
	taken              []bool
	in_order           []int
	by_weight          []int
	weight_rank        []int
	ready_heap         []int
	order_cursor       int
	weight_cursor      int
	remaining          int
	left_weight        u64
	threads            u64
	left_weight_atomic u64
	remaining_atomic   u64
	top_ready_w_atomic u64
	top_down           bool
	scc_of_file        []int
	scc_member_offs    []int
	scc_members        []int
	scc_edge_offs      []int
	scc_out_edges      []int
	scc_open_in_deg    []int
	scc_active_rem     []int
	scc_cascaded       []bool
	ready_pushed       []bool
	cascade_stack      []int
	bu_rel             bool
	rel_ready_heap     []int
}

@[inline]
pub fn (q &FileQueue) remaining_cost_estimate() u64 {
	return mem.atomic_load_acq_u64(&q.left_weight_atomic)
}

@[inline]
pub fn (q &FileQueue) remaining_files_estimate() int {
	return int(mem.atomic_load_acq_u64(&q.remaining_atomic))
}

@[inline]
pub fn (q &FileQueue) top_ready_weight() u64 {
	return mem.atomic_load_acq_u64(&q.top_ready_w_atomic)
}

@[direct_array_access; inline]
fn (mut q FileQueue) rel_push(idx int) {
	q.rel_ready_heap << idx
	mut pos := q.rel_ready_heap.len - 1
	rank := q.weight_rank[idx]
	for pos > 0 {
		parent := (pos - 1) >> 1
		p_idx := q.rel_ready_heap[parent]
		if q.weight_rank[p_idx] <= rank {
			break
		}
		q.rel_ready_heap[pos] = p_idx
		pos = parent
	}
	q.rel_ready_heap[pos] = idx
}

@[direct_array_access; inline]
fn (mut q FileQueue) rel_pop() int {
	n := q.rel_ready_heap.len
	if n == 0 {
		return -1
	}
	top := q.rel_ready_heap[0]
	last := q.rel_ready_heap[n - 1]
	q.rel_ready_heap.delete_last()
	m := q.rel_ready_heap.len
	if m > 0 {
		mut pos := 0
		l_rank := q.weight_rank[last]
		for {
			left := (pos * 2) + 1
			if left >= m {
				break
			}
			mut best := left
			mut b_rank := q.weight_rank[q.rel_ready_heap[left]]
			right := left + 1
			if right < m {
				r_rank := q.weight_rank[q.rel_ready_heap[right]]
				if r_rank < b_rank {
					best = right
					b_rank = r_rank
				}
			}
			if l_rank <= b_rank {
				break
			}
			q.rel_ready_heap[pos] = q.rel_ready_heap[best]
			pos = best
		}
		q.rel_ready_heap[pos] = last
	}
	return top
}

@[direct_array_access; inline]
fn (mut q FileQueue) push_bu_ready(idx int) {
	if q.bu_rel && idx >= 0 && idx < q.scc_of_file.len {
		u := q.scc_of_file[idx]
		if u >= 0 && u < q.scc_open_in_deg.len && q.scc_open_in_deg[u] == 0
			&& !q.scc_cascaded[u] {
			q.rel_push(idx)
			return
		}
	}
	q.ready_push(idx)
}

@[direct_array_access; inline]
fn (mut q FileQueue) sync_atomics_locked() {
	mem.atomic_store_rel_u64(&q.left_weight_atomic, q.left_weight)
	mem.atomic_store_rel_u64(&q.remaining_atomic, u64(if q.remaining > 0 { q.remaining } else { 0 }))
	mut top_w := u64(0)
	if q.rel_ready_heap.len > 0 {
		top_idx := q.rel_ready_heap[0]
		if top_idx >= 0 && top_idx < q.weights.len && !q.taken[top_idx] {
			top_w = q.weights[top_idx]
		}
	} else if q.ready_heap.len > 0 {
		top_idx := q.ready_heap[0]
		if top_idx >= 0 && top_idx < q.weights.len && !q.taken[top_idx] {
			top_w = q.weights[top_idx]
		}
	}
	mem.atomic_store_rel_u64(&q.top_ready_w_atomic, top_w)
}

@[direct_array_access; inline]
fn (mut q FileQueue) ready_push(idx int) {
	q.ready_heap << idx
	mut pos := q.ready_heap.len - 1
	rank := q.weight_rank[idx]
	for pos > 0 {
		parent := (pos - 1) >> 1
		p_idx := q.ready_heap[parent]
		if q.weight_rank[p_idx] <= rank {
			break
		}
		q.ready_heap[pos] = p_idx
		pos = parent
	}
	q.ready_heap[pos] = idx
}

@[direct_array_access; inline]
fn (mut q FileQueue) ready_pop() int {
	n := q.ready_heap.len
	if n == 0 {
		return -1
	}
	top := q.ready_heap[0]
	last := q.ready_heap[n - 1]
	q.ready_heap.delete_last()
	m := q.ready_heap.len
	if m > 0 {
		mut pos := 0
		l_rank := q.weight_rank[last]
		for {
			left := (pos * 2) + 1
			if left >= m {
				break
			}
			mut best := left
			mut b_rank := q.weight_rank[q.ready_heap[left]]
			right := left + 1
			if right < m {
				r_rank := q.weight_rank[q.ready_heap[right]]
				if r_rank < b_rank {
					best = right
					b_rank = r_rank
				}
			}
			if l_rank <= b_rank {
				break
			}
			q.ready_heap[pos] = q.ready_heap[best]
			pos = best
		}
		q.ready_heap[pos] = last
	}
	return top
}

fn should_skip_queue_file(env &ProgramEnv, sf &ast.SourceFileData) bool {
	if cj := sf.check_js_directive {
		if !cj.enabled {
			return true
		}
	} else if sf.is_js() && env.options.check_js != .ts_true {
		return true
	}
	if sf.script_kind == .json {
		return true
	}
	if sf.is_declaration_file && env.options.skip_lib_check == .ts_true {
		return true
	}
	if sf.is_declaration_file && env.options.skip_default_lib_check == .ts_true
		&& sf.file_name.contains('lib.') {
		return true
	}
	return false
}

pub fn new_file_queue(env &ProgramEnv, worker_count int) &FileQueue {
	mut q := new_file_queue_internal(env, worker_count)
	return q
}

pub fn new_file_queue_with_plan(env &ProgramEnv, worker_count int, scc_plan &SccReleasePlan) &FileQueue {
	return new_file_queue_for_plan_mode(env, worker_count, scc_plan, false)
}

pub fn new_file_queue_with_top_down_for_test(env &ProgramEnv, worker_count int, scc_plan &SccReleasePlan) &FileQueue {
	return new_file_queue_for_plan_mode(env, worker_count, scc_plan, true)
}

@[direct_array_access]
fn (mut q FileQueue) unblock_scc_locked(start_u int) {
	if !q.top_down || start_u < 0 || start_u >= q.scc_open_in_deg.len {
		return
	}
	q.cascade_stack.clear()
	q.cascade_stack << start_u
	for q.cascade_stack.len > 0 {
		u := q.cascade_stack.pop()
		if u < 0 || u >= q.scc_open_in_deg.len || q.scc_open_in_deg[u] != 0 {
			continue
		}
		m_start := q.scc_member_offs[u]
		m_end := q.scc_member_offs[u + 1]
		for mi := m_start; mi < m_end; mi++ {
			fi := q.scc_members[mi]
			if fi >= 0 && fi < q.taken.len && !q.taken[fi] && !q.ready_pushed[fi] {
				q.ready_pushed[fi] = true
				q.ready_push(fi)
			}
		}
		if q.scc_active_rem[u] == 0 && !q.scc_cascaded[u] {
			q.scc_cascaded[u] = true
			e_start := q.scc_edge_offs[u]
			e_end := q.scc_edge_offs[u + 1]
			for ei := e_start; ei < e_end; ei++ {
				v := q.scc_out_edges[ei]
				if v >= 0 && v < q.scc_open_in_deg.len && q.scc_open_in_deg[v] > 0 {
					q.scc_open_in_deg[v]--
					if q.scc_open_in_deg[v] == 0 {
						q.cascade_stack << v
					}
				}
			}
		}
	}
}

@[inline]
fn is_heavy_generic_import(spec string) bool {
	return spec == 'zod' || spec.starts_with('zod/') || spec == 'effect'
		|| spec.starts_with('effect/') || spec.starts_with('@effect/')
		|| spec.starts_with('@trpc/') || spec.starts_with('drizzle-orm')
		|| spec.starts_with('@prisma/') || spec == 'valibot' || spec == 'arktype'
		|| spec.starts_with('@tanstack/') || spec == 'yup'
}

struct LibUsers {
mut:
	count u8
	u     [3]int
}

@[direct_array_access]
fn new_file_queue_internal(env &ProgramEnv, worker_count int) &FileQueue {
	return new_file_queue_for_plan(env, worker_count, unsafe { &SccReleasePlan(nil) })
}

@[direct_array_access]
fn new_file_queue_for_plan(env &ProgramEnv, worker_count int, scc_plan &SccReleasePlan) &FileQueue {
	return new_file_queue_for_plan_mode(env, worker_count, scc_plan, false)
}

@[direct_array_access]
fn new_file_queue_for_plan_mode(env &ProgramEnv, worker_count int, scc_plan &SccReleasePlan, force_top_down bool) &FileQueue {
	n := env.files.len
	has_plan := !isnil(scc_plan) && scc_plan.file_count == n && scc_plan.scc_count > 0
	mut weights := []u64{len: n}
	mut open_imports := []int{len: n}
	mut taken := []bool{len: n}
	mut in_order := []int{len: n}
	mut active_indices := []int{cap: n}
	mut skipped := []bool{len: n}
	mut is_heavy := []bool{len: n}
	mut left := u64(0)
	mut active_remaining := 0

	for i, sf in env.files {
		in_order[i] = i
		if should_skip_queue_file(env, sf) {
			skipped[i] = true
			taken[i] = true
			open_imports[i] = -1
		} else {
			active_indices << i
		}
	}

	mut min_fid := u32(0xffffffff)
	mut max_fid := u32(0)
	for sf in env.files {
		fid := u32(sf.file_id)
		if fid < min_fid {
			min_fid = fid
		}
		if fid > max_fid {
			max_fid = fid
		}
	}
	fid_span := if min_fid <= max_fid { u64(max_fid) - u64(min_fid) + 1 } else { u64(0) }
	use_fid_arr := fid_span > 0 && fid_span <= u64(n) * 4 + 1024
	mut fid_to_idx := if use_fid_arr {
		[]int{len: int(fid_span), init: -1}
	} else {
		[]int{}
	}
	if use_fid_arr {
		for i, sf in env.files {
			fid_to_idx[u32(sf.file_id) - min_fid] = i
		}
	}
	defer {
		if use_fid_arr {
			unsafe {
				fid_to_idx.free()
			}
		}
	}

	// Fast top-down check for large SCC-planned queues (>=2000 active files): avoid
	// allocating/populating per-file imports[][] and importers[][] adjacency lists that
	// top-down SCC scheduling immediately discards.
	mut skip_graph := false
	mut heavy_count := 0
	if has_plan && active_indices.len >= 2000 {
		mut base_heavy := 0
		mut base_left := u64(0)
		for i in active_indices {
			sf := env.files[i]
			tlen := if sf.text.len > 0 { sf.text.len } else { int(sf.text_len_cached) }
			mut w := if sf.node_count > 0 { u64(sf.node_count) } else { u64(tlen / 8 + 1) }
			mut has_heavy_imp := false
			if !sf.is_declaration_file {
				for imp_node in sf.imports {
					mod_spec := if sf.kind(imp_node) == .string_literal {
						sf.tree.literal_text(imp_node)
					} else {
						ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
						if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
					}
					if mod_spec != '' && is_heavy_generic_import(mod_spec) {
						has_heavy_imp = true
						break
					}
				}
				if has_heavy_imp {
					is_heavy[i] = true
					base_heavy++
					w += u64(16000)
				} else if sf.file_name.ends_with('.test.ts') || sf.file_name.ends_with('.test.tsx')
					|| sf.file_name.ends_with('.spec.ts') || sf.file_name.ends_with('.spec.tsx') {
					w += u64(1200)
				}
				if worker_count >= 6
					&& (sf.file_name.ends_with('.tsx') || sf.file_name.ends_with('.jsx')) {
					w += u64(sf.node_count >> 2) + u64(400)
				}
			}
			weights[i] = w
			base_left += w
		}
		if force_top_down || base_heavy * 16 < active_indices.len {
			mut one_hop := []int{}
			if base_heavy > 0 {
				if !isnil(env.resolved_import_pairs) && env.resolved_import_pairs_len > 0 {
					mut min_hfid := u32(0xffffffff)
					mut max_hfid := u32(0)
					for i in active_indices {
						if is_heavy[i] {
							fid := u32(env.files[i].file_id)
							if fid < min_hfid {
								min_hfid = fid
							}
							if fid > max_hfid {
								max_hfid = fid
							}
						}
					}
					span := u64(max_hfid) - u64(min_hfid) + 1
					use_bits := min_hfid <= max_hfid && span <= u64(n) * 4 + 1024
					mut hbits := if use_bits {
						[]u64{len: int((span + 63) >> 6)}
					} else {
						[]u64{}
					}
					if use_bits {
						for i in active_indices {
							if is_heavy[i] {
								off := u32(env.files[i].file_id) - min_hfid
								hbits[off >> 6] |= u64(1) << (off & 63)
							}
						}
					}
					mut marked_one_hop := []bool{len: n}
					pairs := env.resolved_import_pairs
					plen := env.resolved_import_pairs_len
					for pi in 0 .. plen {
						pair := unsafe { pairs[pi] }
						dst := u32(pair.dst)
						if use_bits {
							if dst < min_hfid || dst > max_hfid {
								continue
							}
							off := dst - min_hfid
							if (hbits[off >> 6] & (u64(1) << (off & 63))) == 0 {
								continue
							}
						} else {
							t_idx := if use_fid_arr && dst >= min_fid && dst <= max_fid {
								fid_to_idx[dst - min_fid]
							} else if !use_fid_arr {
								env.file_index(pair.dst)
							} else {
								-1
							}
							if t_idx < 0 || !is_heavy[t_idx] {
								continue
							}
						}
						from_fid_u := u32(pair.key >> 32)
						f_idx := if use_fid_arr {
							if from_fid_u >= min_fid && from_fid_u <= max_fid {
								fid_to_idx[from_fid_u - min_fid]
							} else {
								-1
							}
						} else {
							env.file_index(mem.FileId(from_fid_u))
						}
						if f_idx >= 0 && !skipped[f_idx] && !is_heavy[f_idx]
							&& !marked_one_hop[f_idx]
							&& !env.files[f_idx].is_declaration_file {
							marked_one_hop[f_idx] = true
							one_hop << f_idx
						}
					}
					unsafe {
						hbits.free()
						marked_one_hop.free()
					}
				} else {
					for i in active_indices {
						if is_heavy[i] {
							continue
						}
						sf := env.files[i]
						if sf.is_declaration_file {
							continue
						}
						for imp_node in sf.imports {
							mut target_fid := env.resolved_import_nodes.get_or_default((u64(sf.file_id) << 32) | u64(imp_node),
								mem.nil_file_id)
							if target_fid == mem.nil_file_id && !sf.tree_freed
								&& !isnil(sf.tree.pool.words.data) {
								if sf.kind(imp_node) != .string_literal {
									ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
									if ms != mem.nil_node_id {
										target_fid = env.resolved_import_nodes.get_or_default((u64(sf.file_id) << 32) | u64(ms),
											mem.nil_file_id)
									}
								} else {
									par := sf.tree.parent(imp_node)
									if par != mem.nil_node_id {
										target_fid = env.resolved_import_nodes.get_or_default((u64(sf.file_id) << 32) | u64(par),
											mem.nil_file_id)
									}
								}
							}
							if target_fid == mem.nil_file_id {
								continue
							}
							target_fid_u := u32(target_fid)
							t_idx := if use_fid_arr {
								if target_fid_u >= min_fid && target_fid_u <= max_fid {
									fid_to_idx[target_fid_u - min_fid]
								} else {
									-1
								}
							} else {
								env.file_index(target_fid)
							}
							if t_idx >= 0 && t_idx != i && is_heavy[t_idx] {
								one_hop << i
								break
							}
						}
					}
				}
				for idx in one_hop {
					is_heavy[idx] = true
					weights[idx] += u64(4000)
					base_left += u64(4000)
				}
			}
			total_heavy := base_heavy + one_hop.len
			unsafe {
				one_hop.free()
			}
			if force_top_down || total_heavy * 16 < active_indices.len {
				skip_graph = true
				active_remaining = active_indices.len
				left = base_left
				heavy_count = total_heavy
			} else {
				// Threshold crossed after 1-hop propagation; rebuild full graph cleanly below.
				for i in 0 .. n {
					weights[i] = 0
					is_heavy[i] = false
				}
			}
		} else {
			for i in 0 .. n {
				weights[i] = 0
				is_heavy[i] = false
			}
		}
	}

	mut imports := if skip_graph { [][]int{} } else { [][]int{len: n} }
	mut importers := if skip_graph { [][]int{} } else { [][]int{len: n} }
	if !skip_graph {
		mut seen_imp_stamp := []int{len: n}
		for i, sf in env.files {
			if skipped[i] {
				continue
			}
			active_remaining++
			tlen := if sf.text.len > 0 { sf.text.len } else { int(sf.text_len_cached) }
			mut w := if sf.node_count > 0 { u64(sf.node_count) } else { u64(tlen / 8 + 1) }
			mut has_heavy_imp := false
			stamp := i + 1

			for imp_node in sf.imports {
				mod_spec := if sf.kind(imp_node) == .string_literal {
					sf.tree.literal_text(imp_node)
				} else {
					ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
					if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
				}
				if mod_spec != '' {
					if !sf.is_declaration_file && !has_heavy_imp
						&& is_heavy_generic_import(mod_spec) {
						has_heavy_imp = true
					}
					target_fid := env.resolve_import_node(sf.file_id, imp_node, mod_spec)
					target_fid_u := u32(target_fid)
					t_idx := if use_fid_arr {
						if target_fid_u >= min_fid && target_fid_u <= max_fid {
							fid_to_idx[target_fid_u - min_fid]
						} else {
							-1
						}
					} else {
						env.file_index(target_fid)
					}
					if t_idx >= 0 && t_idx != i && !skipped[t_idx]
						&& seen_imp_stamp[t_idx] != stamp {
						seen_imp_stamp[t_idx] = stamp
						imports[i] << t_idx
						importers[t_idx] << i
					}
				}
			}
			if !sf.is_declaration_file {
				if has_heavy_imp {
					is_heavy[i] = true
					w += u64(16000)
				} else if sf.file_name.ends_with('.test.ts') || sf.file_name.ends_with('.test.tsx')
					|| sf.file_name.ends_with('.spec.ts') || sf.file_name.ends_with('.spec.tsx') {
					w += u64(1200)
				}
				if worker_count >= 6
					&& (sf.file_name.ends_with('.tsx') || sf.file_name.ends_with('.jsx')) {
					w += u64(sf.node_count >> 2) + u64(400)
				}
			}
			weights[i] = w
			left += w
			open_imports[i] = imports[i].len
		}
		unsafe {
			seen_imp_stamp.free()
		}
		for i in 0 .. n {
			if is_heavy[i] {
				for imp_idx in importers[i] {
					if !is_heavy[imp_idx] && !skipped[imp_idx]
						&& !env.files[imp_idx].is_declaration_file {
						is_heavy[imp_idx] = true
						weights[imp_idx] += u64(4000)
						left += u64(4000)
					}
				}
			}
		}
	}
	// Keep lib-user weighting capped at 800 active files (raising to 2000 regressed
	// t3-web and t3-server in both --fast and default by skewing heavy-generic DFS order).
	if active_remaining > 1 && active_remaining <= 800 && n > 0 {
		mut lib_users := []LibUsers{len: n}
		mut seen_stamp := []int{len: n}
		mut open := []int{cap: 64}
		for u_idx in active_indices {
			if env.files[u_idx].is_declaration_file {
				continue
			}
			stamp := u_idx + 1
			open.clear()
			open << u_idx
			for open.len > 0 {
				at := open.pop()
				at_sf := env.files[at]
				for imp_node in at_sf.imports {
					mod_spec := if at_sf.kind(imp_node) == .string_literal {
						at_sf.tree.literal_text(imp_node)
					} else {
						ms := at_sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
						if ms != mem.nil_node_id { at_sf.tree.literal_text(ms) } else { '' }
					}
					if mod_spec == '' {
						continue
					}
					target_fid := env.resolve_import_node(at_sf.file_id, imp_node, mod_spec)
					target_fid_u := u32(target_fid)
					t_idx := if use_fid_arr {
						if target_fid_u >= min_fid && target_fid_u <= max_fid {
							fid_to_idx[target_fid_u - min_fid]
						} else {
							-1
						}
					} else {
						env.file_index(target_fid)
					}
					if t_idx < 0 || t_idx == at || !skipped[t_idx] || seen_stamp[t_idx] == stamp {
						continue
					}
					lsf := env.files[t_idx]
					if is_default_lib_source_file(lsf) {
						continue
					}
					seen_stamp[t_idx] = stamp
					if lib_users[t_idx].count < 4 {
						if lib_users[t_idx].count < 3 {
							lib_users[t_idx].u[lib_users[t_idx].count] = u_idx
						}
						lib_users[t_idx].count++
						open << t_idx
					}
				}
			}
		}
		for lib_idx in 0 .. n {
			cnt := int(lib_users[lib_idx].count)
			if cnt > 0 && cnt <= 3 {
				lsf := env.files[lib_idx]
				ltlen := if lsf.text.len > 0 { lsf.text.len } else { int(lsf.text_len_cached) }
				lnodes := if lsf.node_count > 0 { u64(lsf.node_count) } else { u64(ltlen / 8 + 1) }
				bonus := lnodes / 3
				if bonus > 0 {
					for k in 0 .. cnt {
						uid := lib_users[lib_idx].u[k]
						weights[uid] += bonus
						left += bonus
					}
				}
			}
		}
		unsafe {
			open.free()
			seen_stamp.free()
			lib_users.free()
		}
	}
	// Choose release-aware scheduling strategy when a Tarjan-SCC plan is present:
	// - Low heavy-generic ratio (<25%): top-down SCC unpinned-first releases AST/BoundFile
	//   continuously from the first files onward without blowing up TypeStore.
	// - High heavy-generic ratio (>=25%): bottom-up post-order DFS with immediate-release
	//   priority keeps dependency exports cached before importers while freeing finished
	//   subtrees promptly.
	if has_plan && !skip_graph {
		for idx in active_indices {
			if is_heavy[idx] {
				heavy_count++
			}
		}
	}
	// Use top-down SCC order only for large low-generic repos (>=2000 active files, <6.25% heavy-generic)
	// where AST/BoundFile memory dominates Peak RSS (e.g. vscode). Smaller or tightly-typed repos
	// (e.g. excalidraw, t3-server, t3-web) use bottom-up DFS + immediate-release priority to preserve
	// dependency export memoization and avoid recursive top-down member-resolution blowups.
	use_top_down := skip_graph || (has_plan && ((force_top_down && active_remaining > 0)
		|| (active_remaining >= 2000 && heavy_count * 16 < active_remaining)))
	use_bu_rel := has_plan && active_remaining > 0 && !use_top_down

	if !use_top_down {
		mut scc_trans_pinned := []bool{}
		mut scc_open_in_deg := []int{}
		mut scc_cascaded := []bool{}
		mut scc_of_file := []int{}
		mut weight_rank := []int{len: n}

		active_indices.sort_with_compare(fn [weights] (a &int, b &int) int {
			wa := weights[*a]
			wb := weights[*b]
			if wa > wb {
				return -1
			}
			if wa < wb {
				return 1
			}
			return if *a < *b { -1 } else { 1 }
		})

		if use_bu_rel {
			scc_cnt := scc_plan.scc_count
			scc_of_file = scc_plan.scc_of_file.clone()
			scc_trans_pinned = []bool{len: scc_cnt}
			scc_open_in_deg = []int{len: scc_cnt}
			scc_cascaded = []bool{len: scc_cnt}
			mut pin_stack := []int{}
			for u in 0 .. scc_cnt {
				scc_open_in_deg[u] = int(scc_plan.scc_in_deg[u])
				if scc_plan.scc_pinned[u] {
					scc_trans_pinned[u] = true
					scc_cascaded[u] = true
					pin_stack << u
				}
			}
			for pin_stack.len > 0 {
				cur := pin_stack.pop()
				eb0 := scc_plan.scc_edge_offs[cur]
				eb1 := scc_plan.scc_edge_offs[cur + 1]
				for ei := eb0; ei < eb1; ei++ {
					v := scc_plan.scc_out_edges[ei]
					if v >= 0 && v < scc_cnt && !scc_trans_pinned[v] {
						scc_trans_pinned[v] = true
						scc_cascaded[v] = true
						pin_stack << v
					}
				}
			}
			unsafe {
				pin_stack.free()
			}
			// Post-order DFS seeded from unpinned in_deg==0 roots (heaviest first) so
			// dependency cones stay hot in cache and release immediately upon root finish.
			mut roots := []int{cap: active_remaining}
			for idx in active_indices {
				u := scc_of_file[idx]
				if u >= 0 && u < scc_cnt && !scc_trans_pinned[u] && scc_open_in_deg[u] == 0 {
					roots << idx
				}
			}
			for idx in active_indices {
				u := scc_of_file[idx]
				if !(u >= 0 && u < scc_cnt && !scc_trans_pinned[u] && scc_open_in_deg[u] == 0) {
					roots << idx
				}
			}
			mut visited := []bool{len: n}
			mut post_order := []int{cap: active_remaining}
			mut dfs_node := []int{cap: 128}
			mut dfs_edge := []int{cap: 128}
			for r in roots {
				if visited[r] {
					continue
				}
				visited[r] = true
				dfs_node << r
				dfs_edge << 0
				for dfs_node.len > 0 {
					top := dfs_node.len - 1
					v := dfs_node[top]
					ei := dfs_edge[top]
					if ei < imports[v].len {
						dfs_edge[top] = ei + 1
						w := imports[v][ei]
						if w >= 0 && w < n && !visited[w] && !skipped[w] {
							visited[w] = true
							dfs_node << w
							dfs_edge << 0
						}
					} else {
						dfs_node.delete_last()
						dfs_edge.delete_last()
						post_order << v
					}
				}
			}
			for r, idx in post_order {
				weight_rank[idx] = r
			}
			unsafe {
				roots.free()
				visited.free()
				post_order.free()
				dfs_node.free()
				dfs_edge.free()
				scc_trans_pinned.free()
			}
		} else {
			for r, idx in active_indices {
				weight_rank[idx] = r
			}
		}

		unsafe {
			for i in 0 .. n {
				imports[i].free()
			}
			imports.free()
			skipped.free()
			is_heavy.free()
		}

		mut q := &FileQueue{
			weights:         weights
			importers:       importers
			open_imports:    open_imports
			taken:           taken
			in_order:        in_order
			by_weight:       active_indices
			weight_rank:     weight_rank
			ready_heap:      []int{cap: active_remaining + 1}
			remaining:       active_remaining
			left_weight:     left
			threads:         u64(if worker_count > 0 { worker_count } else { 1 })
			bu_rel:          use_bu_rel
			scc_of_file:     scc_of_file
			scc_open_in_deg: scc_open_in_deg
			scc_cascaded:    scc_cascaded
			rel_ready_heap:  if use_bu_rel {
				[]int{cap: active_remaining + 1}
			} else {
				[]int{}
			}
		}
		for idx in active_indices {
			if q.open_imports[idx] == 0 {
				if use_bu_rel {
					q.push_bu_ready(idx)
				} else {
					q.ready_push(idx)
				}
			}
		}
		q.sync_atomics_locked()
		return q
	}

	unsafe {
		if !skip_graph {
			for i in 0 .. n {
				imports[i].free()
				importers[i].free()
			}
			imports.free()
			importers.free()
		}
		skipped.free()
		is_heavy.free()
	}
	// Top-down SCC unpinned-first priority queue (no per-file importer lists retained).
	scc_cnt := scc_plan.scc_count
	mut scc_of_file := scc_plan.scc_of_file.clone()
	mut scc_member_offs := scc_plan.scc_member_offs.clone()
	mut scc_members := scc_plan.scc_members.clone()
	mut scc_edge_offs := scc_plan.scc_edge_offs.clone()
	mut scc_out_edges := scc_plan.scc_out_edges.clone()
	mut scc_open_in_deg := []int{len: scc_cnt}
	mut scc_active_rem := []int{len: scc_cnt}
	mut scc_trans_pinned := []bool{len: scc_cnt}
	mut pin_stack := []int{}
	for u in 0 .. scc_cnt {
		scc_open_in_deg[u] = int(scc_plan.scc_in_deg[u])
		if scc_plan.scc_pinned[u] {
			scc_trans_pinned[u] = true
			pin_stack << u
		}
	}
	for pin_stack.len > 0 {
		cur := pin_stack.pop()
		eb0 := scc_edge_offs[cur]
		eb1 := scc_edge_offs[cur + 1]
		for ei := eb0; ei < eb1; ei++ {
			v := scc_out_edges[ei]
			if v >= 0 && v < scc_cnt && !scc_trans_pinned[v] {
				scc_trans_pinned[v] = true
				pin_stack << v
			}
		}
	}
	unsafe {
		pin_stack.free()
	}
	for idx in active_indices {
		u := scc_of_file[idx]
		if u >= 0 && u < scc_cnt {
			scc_active_rem[u]++
		}
	}

	active_indices.sort_with_compare(fn [weights] (a &int, b &int) int {
		wa := weights[*a]
		wb := weights[*b]
		if wa > wb {
			return -1
		}
		if wa < wb {
			return 1
		}
		return if *a < *b { -1 } else { 1 }
	})
	mut ranked_indices := active_indices.clone()
	ranked_indices.sort_with_compare(fn [scc_of_file, scc_trans_pinned, weights, scc_cnt] (a &int, b &int) int {
		ua := scc_of_file[*a]
		ub := scc_of_file[*b]
		pa := ua >= 0 && ua < scc_cnt && scc_trans_pinned[ua]
		pb := ub >= 0 && ub < scc_cnt && scc_trans_pinned[ub]
		if pa != pb {
			return if !pa { -1 } else { 1 }
		}
		wa := weights[*a]
		wb := weights[*b]
		if wa > wb {
			return -1
		}
		if wa < wb {
			return 1
		}
		return if *a < *b { -1 } else { 1 }
	})
	mut weight_rank := []int{len: n}
	for r, idx in ranked_indices {
		weight_rank[idx] = r
	}
	unsafe {
		ranked_indices.free()
		scc_trans_pinned.free()
	}

	mut q := &FileQueue{
		weights:         weights
		open_imports:    open_imports
		taken:           taken
		in_order:        in_order
		by_weight:       active_indices
		weight_rank:     weight_rank
		ready_heap:      []int{cap: active_remaining + 1}
		remaining:       active_remaining
		left_weight:     left
		threads:         u64(if worker_count > 0 { worker_count } else { 1 })
		top_down:        true
		scc_of_file:     scc_of_file
		scc_member_offs: scc_member_offs
		scc_members:     scc_members
		scc_edge_offs:   scc_edge_offs
		scc_out_edges:   scc_out_edges
		scc_open_in_deg: scc_open_in_deg
		scc_active_rem:  scc_active_rem
		scc_cascaded:    []bool{len: scc_cnt}
		ready_pushed:    []bool{len: n}
		cascade_stack:   []int{cap: 64}
	}
	for u in 0 .. scc_cnt {
		if q.scc_open_in_deg[u] == 0 {
			q.unblock_scc_locked(u)
		}
	}
	q.sync_atomics_locked()
	return q
}

pub fn (mut q FileQueue) next() ?int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	chosen := q.pop_one_locked()
	if chosen < 0 {
		return none
	}
	return chosen
}

// Minimum active queue size before allowing out-of-order straggler-first steals
// (mirrors setup_fast_check_shared's n >= 200 threshold; avoids tiny-repo contention
// and skips trpc-server's 108-file queue where out-of-order steals expose a pre-existing
// conditional-type race on @types/node EventEmitter Key<K, T>).
const straggler_first_min_files = 200

@[direct_array_access; inline]
fn (mut q FileQueue) pop_one_locked() int {
	if q.remaining <= 0 {
		return -1
	}
	mut chosen := -1
	// Straggler-first selection (matching ts-rattle file_queue.rs:103-112):
	// skip when using top-down SCC release order until the tail (< threads * 8 remaining)
	// to preserve AST/BoundFile HWM on large low-generic repos like vscode, and skip small
	// queues below straggler_first_min_files.
	allow_straggler := !q.top_down || (q.remaining > 0 && q.remaining < int(q.threads) * 8)
	if allow_straggler && q.by_weight.len >= straggler_first_min_files
		&& q.by_weight.len > int(q.threads) * 2 {
		for q.weight_cursor < q.by_weight.len && q.taken[q.by_weight[q.weight_cursor]] {
			q.weight_cursor++
		}
		if q.weight_cursor < q.by_weight.len {
			heaviest := q.by_weight[q.weight_cursor]
			if q.weights[heaviest] * q.threads * 3 >= q.left_weight {
				chosen = heaviest
				q.weight_cursor++
			}
		}
	}
	if chosen < 0 {
		for {
			cand := if q.rel_ready_heap.len > 0 { q.rel_pop() } else { q.ready_pop() }
			if cand < 0 {
				break
			}
			if !q.taken[cand] {
				chosen = cand
				break
			}
		}
	}
	if chosen < 0 {
		for q.order_cursor < q.in_order.len && q.taken[q.in_order[q.order_cursor]] {
			q.order_cursor++
		}
		if q.order_cursor < q.in_order.len {
			chosen = q.in_order[q.order_cursor]
		}
	}
	if chosen < 0 {
		return -1
	}
	q.taken[chosen] = true
	q.open_imports[chosen] = -1
	q.remaining--
	if q.left_weight >= q.weights[chosen] {
		q.left_weight -= q.weights[chosen]
	} else {
		q.left_weight = 0
	}
	q.sync_atomics_locked()
	return chosen
}

@[direct_array_access]
pub fn (mut q FileQueue) next_batch(mut out [4]int) int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	first := q.pop_one_locked()
	if first < 0 {
		return 0
	}
	out[0] = first
	mut cnt := 1
	mut wsum := q.weights[first]
	if wsum < 200 && q.remaining > int(q.threads) * 4 && q.ready_heap.len > int(q.threads) {
		for cnt < 4 && q.ready_heap.len > int(q.threads) {
			top := q.ready_heap[0]
			if q.taken[top] {
				q.ready_pop()
				continue
			}
			tw := q.weights[top]
			if tw >= 200 || wsum + tw > 600 {
				break
			}
			cand := q.ready_pop()
			if cand < 0 {
				break
			}
			q.taken[cand] = true
			q.open_imports[cand] = -1
			q.remaining--
			if q.left_weight >= tw {
				q.left_weight -= tw
			} else {
				q.left_weight = 0
			}
			out[cnt] = cand
			cnt++
			wsum += tw
		}
		q.sync_atomics_locked()
	}
	return cnt
}

pub fn (mut q FileQueue) done(file_idx int) {
	if q.top_down {
		if file_idx < 0 || file_idx >= q.scc_of_file.len {
			return
		}
		q.mu.lock()
		defer {
			q.mu.unlock()
		}
		u := q.scc_of_file[file_idx]
		if u >= 0 && u < q.scc_active_rem.len && q.scc_active_rem[u] > 0 {
			q.scc_active_rem[u]--
			if q.scc_active_rem[u] == 0 {
				q.unblock_scc_locked(u)
			}
		}
		q.sync_atomics_locked()
		return
	}
	if file_idx < 0 || file_idx >= q.importers.len || q.importers[file_idx].len == 0 {
		return
	}
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	for imp_idx in q.importers[file_idx] {
		if !q.taken[imp_idx] && q.open_imports[imp_idx] > 0 {
			q.open_imports[imp_idx]--
			if q.open_imports[imp_idx] == 0 {
				if q.bu_rel {
					q.push_bu_ready(imp_idx)
				} else {
					q.ready_push(imp_idx)
				}
			}
		}
	}
	q.sync_atomics_locked()
}

@[direct_array_access]
pub fn (mut q FileQueue) done_batch(fidxs &int, count int) {
	if q.top_down {
		if count <= 0 {
			return
		}
		q.mu.lock()
		defer {
			q.mu.unlock()
		}
		for i in 0 .. count {
			fidx := unsafe { fidxs[i] }
			if fidx < 0 || fidx >= q.scc_of_file.len {
				continue
			}
			u := q.scc_of_file[fidx]
			if u >= 0 && u < q.scc_active_rem.len && q.scc_active_rem[u] > 0 {
				q.scc_active_rem[u]--
				if q.scc_active_rem[u] == 0 {
					q.unblock_scc_locked(u)
				}
			}
		}
		q.sync_atomics_locked()
		return
	}
	mut need_lock := false
	for i in 0 .. count {
		fidx := unsafe { fidxs[i] }
		if fidx >= 0 && fidx < q.importers.len && q.importers[fidx].len > 0 {
			need_lock = true
			break
		}
	}
	if !need_lock {
		return
	}
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	for i in 0 .. count {
		fidx := unsafe { fidxs[i] }
		if fidx < 0 || fidx >= q.importers.len {
			continue
		}
		for imp_idx in q.importers[fidx] {
			if !q.taken[imp_idx] && q.open_imports[imp_idx] > 0 {
				q.open_imports[imp_idx]--
				if q.open_imports[imp_idx] == 0 {
					if q.bu_rel {
						q.push_bu_ready(imp_idx)
					} else {
						q.ready_push(imp_idx)
					}
				}
			}
		}
	}
	q.sync_atomics_locked()
}

// ============================================================================
// FilePartTracker: Large-file helper splitting for --fast tail latency
// ============================================================================

const byte_part_steal_min_bytes = i32(512)

pub struct ActiveBytePart {
pub mut:
	orig_start i32
	start_pos  i32
	end_pos    i32
	active     bool
	diags      []diag.Diagnostic
	recheck    bool
}

pub struct ActivePartJob {
pub mut:
	mu                    sync.Mutex
	done_mu               C.pthread_mutex_t
	done_cond             C.pthread_cond_t
	has_work              u64
	is_byte_slot          bool
	byte_max_rem          u64
	total_cost_atomic     u64
	half2_cost_atomic     u64
	start_ns              u64
	file_idx              int = -1
	start_pos             i32
	end_pos               i32
	helped                bool
	helper_parts          []ActiveBytePart
	stmts                 []mem.NodeId
	total_stmts           int
	next_stmt             u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenStmtJob {
pub mut:
	slot     &ActivePartJob = unsafe { nil }
	file_idx int            = -1
	stmts    []mem.NodeId
}

struct ActiveClassJob {
pub mut:
	mu                    sync.Mutex
	done_mu               C.pthread_mutex_t
	done_cond             C.pthread_cond_t
	has_work              u64
	total_cost_atomic     u64
	half2_cost_atomic     u64
	start_ns              u64
	file_idx              int = -1
	class_node            mem.NodeId
	base_type             mem.TypeId
	instance_ty           mem.TypeId
	is_abstract           bool
	members               []mem.NodeId
	total_members         int
	next_member           u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helped                bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenClassJob {
pub mut:
	slot        &ActiveClassJob = unsafe { nil }
	file_idx    int             = -1
	class_node  mem.NodeId
	base_type   mem.TypeId
	instance_ty mem.TypeId
	is_abstract bool
	members     []mem.NodeId
}

struct ActiveBlockJob {
pub mut:
	mu                    sync.Mutex
	done_mu               C.pthread_mutex_t
	done_cond             C.pthread_cond_t
	has_work              u64
	total_cost_atomic     u64
	half2_cost_atomic     u64
	start_ns              u64
	file_idx              int = -1
	ctx_fn_node           mem.NodeId
	ctx_fn_ty             mem.TypeId
	stmts                 []mem.NodeId
	total_stmts           int
	next_stmt             u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helped                bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenBlockJob {
pub mut:
	slot        &ActiveBlockJob = unsafe { nil }
	file_idx    int             = -1
	ctx_fn_node mem.NodeId
	ctx_fn_ty   mem.TypeId
	stmts       []mem.NodeId
}

pub struct DeferredCheckItem {
pub:
	node     mem.NodeId
	body     mem.NodeId
	ret_node mem.NodeId
	ctx_ty   mem.TypeId
	kind     u8
}

struct ActiveDeferredJob {
pub mut:
	mu                    sync.Mutex
	done_mu               C.pthread_mutex_t
	done_cond             C.pthread_cond_t
	has_work              u64
	total_cost_atomic     u64
	half2_cost_atomic     u64
	start_ns              u64
	file_idx              int = -1
	items                 []DeferredCheckItem
	total_items           int
	next_idx              u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helped                bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenDeferredJob {
pub mut:
	slot     &ActiveDeferredJob = unsafe { nil }
	file_idx int                = -1
	items    []DeferredCheckItem
}

pub enum StealWorkKind as u8 {
	stmts
	class_members
	block_stmts
	deferred_items
}

pub struct StolenWork {
pub mut:
	kind         StealWorkKind
	stmt_job     StolenStmtJob
	class_job    StolenClassJob
	block_job    StolenBlockJob
	deferred_job StolenDeferredJob
}

@[nocopy]
pub struct FilePartTracker {
pub mut:
	slots                  []&ActivePartJob
	active_stmt_jobs       u64
	active_byte_jobs       u64
	sub_slots              []&ActiveClassJob
	active_class_jobs      u64
	block_slots            []&ActiveBlockJob
	active_block_jobs      u64
	deferred_slots         []&ActiveDeferredJob
	active_deferred_jobs   u64
	in_flight              &u64        = unsafe { nil }
	env                    &ProgramEnv = unsafe { nil }
	queue                  &FileQueue  = unsafe { nil }
	pub_mu                 C.pthread_mutex_t
	pub_cond               C.pthread_cond_t
	total_workers          u64
	awake_workers          u64
	parked_helpers         u64
	publish_seq            u64
	all_done               u64
	tail_offer_threshold   u64
	active_max_cost_atomic u64
	ewma_cost              [4]u64
}

pub fn new_file_part_tracker(worker_count int) &FilePartTracker {
	eff_w := if worker_count > 0 { worker_count } else { 1 }
	mut slots := []&ActivePartJob{cap: eff_w}
	mut sub_slots := []&ActiveClassJob{cap: eff_w}
	mut block_slots := []&ActiveBlockJob{cap: eff_w}
	mut deferred_slots := []&ActiveDeferredJob{cap: eff_w}
	for _ in 0 .. eff_w {
		mut s0 := &ActivePartJob{}
		mut s1 := &ActiveClassJob{}
		mut s2 := &ActiveBlockJob{}
		mut s3 := &ActiveDeferredJob{}
		unsafe {
			C.pthread_mutex_init(&s0.done_mu, nil)
			C.pthread_cond_init(&s0.done_cond, nil)
			C.pthread_mutex_init(&s1.done_mu, nil)
			C.pthread_cond_init(&s1.done_cond, nil)
			C.pthread_mutex_init(&s2.done_mu, nil)
			C.pthread_cond_init(&s2.done_cond, nil)
			C.pthread_mutex_init(&s3.done_mu, nil)
			C.pthread_cond_init(&s3.done_cond, nil)
		}
		slots << s0
		sub_slots << s1
		block_slots << s2
		deferred_slots << s3
	}
	mut t := &FilePartTracker{
		slots:          slots
		sub_slots:      sub_slots
		block_slots:    block_slots
		deferred_slots: deferred_slots
		total_workers:  u64(eff_w)
		awake_workers:  u64(eff_w)
		ewma_cost:      [u64(1024), u64(1024), u64(1024), u64(1024)]!
	}
	unsafe {
		C.pthread_mutex_init(&t.pub_mu, nil)
		C.pthread_cond_init(&t.pub_cond, nil)
	}
	return t
}

pub fn (mut t FilePartTracker) set_env(env &ProgramEnv) {
	t.env = unsafe { env }
}

pub fn (mut t FilePartTracker) set_queue(queue &FileQueue) {
	t.queue = unsafe { queue }
	if !isnil(queue) {
		per_w := queue.left_weight / if t.total_workers > 0 { t.total_workers } else { u64(1) }
		t.tail_offer_threshold = if per_w > 4096 { per_w } else { u64(4096) }
	}
}

@[inline]
pub fn (t &FilePartTracker) has_parked_helpers() bool {
	return mem.atomic_load_acq_u64(&t.parked_helpers) > 0
}

@[inline]
pub fn (t &FilePartTracker) is_tail_or_parked() bool {
	if t.total_workers < 2 {
		return false
	}
	if mem.atomic_load_acq_u64(&t.parked_helpers) > 0 {
		return true
	}
	if !isnil(t.queue) {
		rem_f := t.queue.remaining_files_estimate()
		if rem_f <= int(t.total_workers) {
			return true
		}
	}
	return false
}

@[inline]
fn (mut t FilePartTracker) publish_work() {
	if mem.atomic_load_acq_u64(&t.parked_helpers) > 0 {
		mem.atomic_add_acq_rel_u64(&t.publish_seq, 1)
		C.pthread_mutex_lock(&t.pub_mu)
		C.pthread_cond_broadcast(&t.pub_cond)
		C.pthread_mutex_unlock(&t.pub_mu)
	}
}

pub fn (mut t FilePartTracker) signal_all_done() {
	C.pthread_mutex_lock(&t.pub_mu)
	mem.atomic_store_rel_u64(&t.all_done, 1)
	C.pthread_cond_broadcast(&t.pub_cond)
	C.pthread_mutex_unlock(&t.pub_mu)
}

@[inline]
fn (mut t FilePartTracker) bump_active_max_cost(cost u64) {
	if t.total_workers >= 2 && cost >= 16384 && cost > mem.atomic_load_rlx_u64(&t.active_max_cost_atomic) {
		mem.atomic_store_rlx_u64(&t.active_max_cost_atomic, cost)
	}
}

@[inline]
fn (mut t FilePartTracker) maybe_clear_active_max_cost() {
	if t.total_workers >= 2 && mem.atomic_load_rlx_u64(&t.active_max_cost_atomic) != 0
		&& mem.atomic_load_acq_u64(&t.active_stmt_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_byte_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_class_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_block_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_deferred_jobs) == 0 {
		mem.atomic_store_rlx_u64(&t.active_max_cost_atomic, 0)
	}
}

@[inline]
fn (t &FilePartTracker) has_stealable_work_fast() bool {
	if mem.atomic_load_acq_u64(&t.active_byte_jobs) > 0 {
		for s in t.slots {
			if mem.atomic_load_acq_u64(&s.byte_max_rem) >= u64(byte_part_steal_min_bytes) {
				return true
			}
		}
	}
	if mem.atomic_load_acq_u64(&t.active_stmt_jobs) > 0 {
		for s in t.slots {
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw > 0 {
				cur := mem.atomic_load_rlx_u64(&s.next_stmt)
				if hw > cur && (hw - cur >= 2 || (cur >= 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / hw >= 512)) {
					return true
				}
			}
		}
	}
	if mem.atomic_load_acq_u64(&t.active_class_jobs) > 0 {
		for s in t.sub_slots {
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw > 0 {
				cur := mem.atomic_load_rlx_u64(&s.next_member)
				if hw > cur && (hw - cur >= 2 || (cur >= 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / hw >= 512)) {
					return true
				}
			}
		}
	}
	if mem.atomic_load_acq_u64(&t.active_block_jobs) > 0 {
		for s in t.block_slots {
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw > 0 {
				cur := mem.atomic_load_rlx_u64(&s.next_stmt)
				if hw > cur && (hw - cur >= 2 || (cur >= 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / hw >= 512)) {
					return true
				}
			}
		}
	}
	if mem.atomic_load_acq_u64(&t.active_deferred_jobs) > 0 {
		for s in t.deferred_slots {
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw > 0 {
				cur := mem.atomic_load_rlx_u64(&s.next_idx)
				if hw > cur && (hw - cur >= 2 || (cur >= 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / hw >= 512)) {
					return true
				}
			}
		}
	}
	return false
}

@[noinline]
pub fn (mut t FilePartTracker) park_or_exit(last_seq u64, cancel &mem.CancelToken) (bool, u64) {
	return t.park_or_exit_worker(last_seq, cancel, -1)
}

@[noinline]
pub fn (mut t FilePartTracker) park_or_exit_worker(last_seq u64, cancel &mem.CancelToken, worker_id int) (bool, u64) {
	mut prof_pi_t0 := u64(0)
	$if kestrel_prof ? {
		prof_pi_t0 = prof_now_ns()
	}
	_ = prof_pi_t0
	if mem.atomic_load_acq_u64(&t.all_done) != 0 || (!isnil(cancel) && cancel.is_cancelled()) {
		return false, last_seq
	}
	if mem.atomic_load_acq_u64(&t.active_stmt_jobs) > 0
		|| mem.atomic_load_acq_u64(&t.active_byte_jobs) > 0
		|| mem.atomic_load_acq_u64(&t.active_class_jobs) > 0
		|| mem.atomic_load_acq_u64(&t.active_block_jobs) > 0
		|| mem.atomic_load_acq_u64(&t.active_deferred_jobs) > 0 {
		for sp in 0 .. 128 {
			if t.has_stealable_work_fast() {
				$if kestrel_prof ? {
					if worker_id >= 0 {
						if mut pw := prof_worker(worker_id) {
							pw.park_idle_calls++
							pw.park_idle_ns += prof_now_ns() - prof_pi_t0
						}
					}
				}
				return true, mem.atomic_load_acq_u64(&t.publish_seq)
			}
			if (sp & 31) == 31 {
				C.sched_yield()
			} else {
				mem.cpu_pause()
			}
		}
	}
	C.pthread_mutex_lock(&t.pub_mu)
	for {
		if mem.atomic_load_acq_u64(&t.all_done) != 0 || (!isnil(cancel) && cancel.is_cancelled()) {
			C.pthread_mutex_unlock(&t.pub_mu)
			$if kestrel_prof ? {
				if worker_id >= 0 {
					if mut pw := prof_worker(worker_id) {
						pw.park_idle_calls++
						pw.park_idle_ns += prof_now_ns() - prof_pi_t0
					}
				}
			}
			return false, last_seq
		}
		mem.atomic_add_acq_rel_u64(&t.parked_helpers, 1)
		cur_seq := mem.atomic_load_acq_u64(&t.publish_seq)
		if cur_seq != last_seq || t.has_stealable_work_fast() {
			mem.atomic_sub_acq_rel_u64(&t.parked_helpers, 1)
			C.pthread_mutex_unlock(&t.pub_mu)
			$if kestrel_prof ? {
				if worker_id >= 0 {
					if mut pw := prof_worker(worker_id) {
						pw.park_idle_calls++
						pw.park_idle_ns += prof_now_ns() - prof_pi_t0
					}
				}
			}
			return true, cur_seq
		}
		rem_awake := mem.atomic_sub_acq_rel_u64(&t.awake_workers, 1)
		if rem_awake == 0 {
			mem.atomic_sub_acq_rel_u64(&t.parked_helpers, 1)
			mem.atomic_store_rel_u64(&t.all_done, 1)
			C.pthread_cond_broadcast(&t.pub_cond)
			C.pthread_mutex_unlock(&t.pub_mu)
			$if kestrel_prof ? {
				if worker_id >= 0 {
					if mut pw := prof_worker(worker_id) {
						pw.park_idle_calls++
						pw.park_idle_ns += prof_now_ns() - prof_pi_t0
					}
				}
			}
			return false, cur_seq
		}
		mut prof_sl_t0 := u64(0)
		$if kestrel_prof ? {
			prof_sl_t0 = prof_now_ns()
		}
		_ = prof_sl_t0
		if !isnil(cancel) {
			mut ts := C.timespec{}
			C.clock_gettime(C.CLOCK_REALTIME, &ts)
			add_ns := ts.tv_nsec + 5_000_000
			if add_ns >= 1_000_000_000 {
				ts.tv_sec += add_ns / 1_000_000_000
				ts.tv_nsec = add_ns % 1_000_000_000
			} else {
				ts.tv_nsec = add_ns
			}
			C.pthread_cond_timedwait(&t.pub_cond, &t.pub_mu, &ts)
		} else {
			C.pthread_cond_wait(&t.pub_cond, &t.pub_mu)
		}
		$if kestrel_prof ? {
			if worker_id >= 0 {
				if mut pw := prof_worker(worker_id) {
					pw.park_idle_sleep_calls++
					pw.park_idle_sleep_ns += prof_now_ns() - prof_sl_t0
				}
			}
		}
		mem.atomic_add_acq_rel_u64(&t.awake_workers, 1)
		mem.atomic_sub_acq_rel_u64(&t.parked_helpers, 1)
		if mem.atomic_load_acq_u64(&t.all_done) != 0 || (!isnil(cancel) && cancel.is_cancelled()) {
			C.pthread_mutex_unlock(&t.pub_mu)
			$if kestrel_prof ? {
				if worker_id >= 0 {
					if mut pw := prof_worker(worker_id) {
						pw.park_idle_calls++
						pw.park_idle_ns += prof_now_ns() - prof_pi_t0
					}
				}
			}
			return false, cur_seq
		}
		new_seq := mem.atomic_load_acq_u64(&t.publish_seq)
		if new_seq != cur_seq || t.has_stealable_work_fast() {
			C.pthread_mutex_unlock(&t.pub_mu)
			$if kestrel_prof ? {
				if worker_id >= 0 {
					if mut pw := prof_worker(worker_id) {
						pw.park_idle_calls++
						pw.park_idle_ns += prof_now_ns() - prof_pi_t0
					}
				}
			}
			return true, new_seq
		}
	}
	C.pthread_mutex_unlock(&t.pub_mu)
	return false, last_seq
}

@[inline]
fn estimate_slot_rem_cost(total_cost u64, half2_cost u64, total_items u64, cur u64, ewma u64) u64 {
	if total_items == 0 || cur >= total_items {
		return 0
	}
	half := total_items >> 1
	mut rem_raw := u64(0)
	if cur >= half || half == 0 {
		h2_items := total_items - half
		rem_items := total_items - cur
		rem_raw = if h2_items > 0 { (half2_cost * rem_items) / h2_items } else { 0 }
	} else {
		half1_cost := if total_cost > half2_cost { total_cost - half2_cost } else { 0 }
		rem_h1 := (half1_cost * (half - cur)) / half
		rem_raw = rem_h1 + half2_cost
	}
	if rem_raw == 0 {
		rem_raw = (total_items - cur) * 64
	}
	return (rem_raw * ewma) >> 10
}

pub fn (mut t FilePartTracker) free_extra_part_slots() {
	for s in t.sub_slots {
		unsafe {
			C.pthread_cond_destroy(&s.done_cond)
			C.pthread_mutex_destroy(&s.done_mu)
		}
		$if !gcboehm ? {
			unsafe {
				s.helper_diags.free()
				free(s)
			}
		}
	}
	for s in t.block_slots {
		unsafe {
			C.pthread_cond_destroy(&s.done_cond)
			C.pthread_mutex_destroy(&s.done_mu)
		}
		$if !gcboehm ? {
			unsafe {
				s.helper_diags.free()
				free(s)
			}
		}
	}
	for s in t.deferred_slots {
		unsafe {
			C.pthread_cond_destroy(&s.done_cond)
			C.pthread_mutex_destroy(&s.done_mu)
		}
		$if !gcboehm ? {
			unsafe {
				s.helper_diags.free()
				free(s)
			}
		}
	}
	unsafe {
		t.sub_slots.free()
		t.block_slots.free()
		t.deferred_slots.free()
	}
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_class_members(worker_id int, file_idx int, class_node mem.NodeId, base_type mem.TypeId, instance_ty mem.TypeId, is_abstract bool, members []mem.NodeId) ?&ActiveClassJob {
	if worker_id < 0 || worker_id >= t.sub_slots.len {
		return none
	}
	mut s := t.sub_slots[worker_id]
	if mem.atomic_load_acq_u64(&s.has_work) != 0 {
		return none
	}
	s.mu.lock()
	if s.file_idx >= 0 {
		s.mu.unlock()
		return none
	}
	mut tot_c := u64(members.len) * 256
	if !isnil(t.env) && file_idx >= 0 && file_idx < t.env.files.len {
		sf := t.env.files[file_idx]
		sp := sf.end(class_node) - sf.pos(class_node)
		if sp > 0 && u64(sp) > tot_c {
			tot_c = u64(sp)
		}
	}
	h2_c := tot_c >> 1
	s.file_idx = file_idx
	s.class_node = class_node
	s.base_type = base_type
	s.instance_ty = instance_ty
	s.is_abstract = is_abstract
	s.members = members
	s.total_members = members.len
	mem.atomic_store_rel_u64(&s.next_member, 0)
	mem.atomic_store_rlx_u64(&s.total_cost_atomic, tot_c)
	mem.atomic_store_rlx_u64(&s.half2_cost_atomic, h2_c)
	s.active_helpers = 0
	mem.atomic_store_rel_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	mem.atomic_store_rel_u64(&s.has_work, u64(members.len))
	mem.atomic_add_acq_rel_u64(&t.active_class_jobs, 1)
	t.bump_active_max_cost(tot_c)
	s.mu.unlock()
	if members.len >= 2 {
		t.publish_work()
	}
	return s
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_class_members(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.sub_slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.sub_slots[worker_id]
	mem.atomic_sub_acq_rel_u64(&t.active_class_jobs, 1)
	mem.atomic_store_rel_u64(&s.has_work, 0)
	if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.members = []mem.NodeId{}
			s.total_members = 0
			s.helper_recheck = false
			s.mu.unlock()
			t.maybe_clear_active_max_cost()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	need_wait := mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0
	s.mu.unlock()
	if need_wait {
		for _ in 0 .. 32 {
			if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
				break
			}
		}
		if mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
			mut prof_pk_t0 := u64(0)
			$if kestrel_prof ? {
				prof_pk_t0 = prof_now_ns()
			}
			C.pthread_mutex_lock(&s.done_mu)
			for mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
				C.pthread_cond_wait(&s.done_cond, &s.done_mu)
			}
			C.pthread_mutex_unlock(&s.done_mu)
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.park_sleep_calls++
					pw.park_wait_ns += prof_now_ns() - prof_pk_t0
				}
			}
			_ = prof_pk_t0
		}
	}
	s.mu.lock()
	s.file_idx = -1
	out := s.helper_diags.clone()
	s.helper_diags.clear()
	recheck := s.helper_recheck
	s.helper_recheck = false
	s.mu.unlock()
	t.maybe_clear_active_max_cost()
	return out, recheck
}

@[direct_array_access; noinline]
pub fn (mut t FilePartTracker) try_steal_class_members() ?StolenClassJob {
	if mem.atomic_load_acq_u64(&t.active_class_jobs) == 0 {
		return none
	}
	ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[1])
	mut best_idx := -1
	mut best_score := u64(0)
	for i in 0 .. t.sub_slots.len {
		s := t.sub_slots[i]
		hw := mem.atomic_load_acq_u64(&s.has_work)
		if hw == 0 {
			continue
		}
		cur := mem.atomic_load_rlx_u64(&s.next_member)
		if cur >= hw {
			continue
		}
		rem := hw - cur
		tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
		if rem < 2 && !(cur >= 1 && tc >= 1024) {
			continue
		}
		sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
			hw, cur, ewma)
		if best_idx < 0 || sc > best_score {
			best_score = sc
			best_idx = i
		}
	}
	if best_idx < 0 {
		return none
	}
	mut s := t.sub_slots[best_idx]
	s.mu.lock()
	if s.file_idx < 0 || s.closing || int(mem.atomic_load_acq_u64(&s.next_member)) >= s.total_members {
		s.mu.unlock()
		return none
	}
	s.active_helpers++
	mem.atomic_add_acq_rel_u64(&s.active_helpers_atomic, 1)
	s.helped = true
	fidx := s.file_idx
	if !isnil(t.in_flight) && fidx >= 0 {
		mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
	}
	cnode := s.class_node
	bty := s.base_type
	ity := s.instance_ty
	is_abs := s.is_abstract
	mems := s.members
	s.mu.unlock()
	return StolenClassJob{
		slot:        s
		file_idx:    fidx
		class_node:  cnode
		base_type:   bty
		instance_ty: ity
		is_abstract: is_abs
		members:     mems
	}
}

pub fn (mut t FilePartTracker) finish_stolen_class_members(mut slot ActiveClassJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		mem.atomic_sub_acq_rel_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	if slot.active_helpers > 0 {
		slot.active_helpers--
	}
	slot.mu.unlock()
	if mem.atomic_sub_acq_rel_u64(&slot.active_helpers_atomic, 1) == 0 {
		C.pthread_mutex_lock(&slot.done_mu)
		C.pthread_cond_signal(&slot.done_cond)
		C.pthread_mutex_unlock(&slot.done_mu)
	}
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_block_stmts(worker_id int, file_idx int, ctx_fn_node mem.NodeId, ctx_fn_ty mem.TypeId, stmts []mem.NodeId) ?&ActiveBlockJob {
	if worker_id < 0 || worker_id >= t.block_slots.len {
		return none
	}
	mut s := t.block_slots[worker_id]
	if mem.atomic_load_acq_u64(&s.has_work) != 0 {
		return none
	}
	s.mu.lock()
	if s.file_idx >= 0 {
		s.mu.unlock()
		return none
	}
	mut tot_c := u64(stmts.len) * 256
	if !isnil(t.env) && file_idx >= 0 && file_idx < t.env.files.len && stmts.len > 0 {
		sf := t.env.files[file_idx]
		sp := sf.end(stmts[stmts.len - 1]) - sf.pos(stmts[0])
		if sp > 0 && u64(sp) > tot_c {
			tot_c = u64(sp)
		}
	}
	h2_c := tot_c >> 1
	s.file_idx = file_idx
	s.ctx_fn_node = ctx_fn_node
	s.ctx_fn_ty = ctx_fn_ty
	s.stmts = stmts
	s.total_stmts = stmts.len
	mem.atomic_store_rel_u64(&s.next_stmt, 0)
	mem.atomic_store_rlx_u64(&s.total_cost_atomic, tot_c)
	mem.atomic_store_rlx_u64(&s.half2_cost_atomic, h2_c)
	s.active_helpers = 0
	mem.atomic_store_rel_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	mem.atomic_store_rel_u64(&s.has_work, u64(stmts.len))
	mem.atomic_add_acq_rel_u64(&t.active_block_jobs, 1)
	t.bump_active_max_cost(tot_c)
	s.mu.unlock()
	if stmts.len >= 2 {
		t.publish_work()
	}
	return s
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_block_stmts(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.block_slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.block_slots[worker_id]
	mem.atomic_sub_acq_rel_u64(&t.active_block_jobs, 1)
	mem.atomic_store_rel_u64(&s.has_work, 0)
	if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.stmts = []mem.NodeId{}
			s.total_stmts = 0
			s.helper_recheck = false
			s.mu.unlock()
			t.maybe_clear_active_max_cost()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	need_wait := mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0
	s.mu.unlock()
	if need_wait {
		for _ in 0 .. 32 {
			if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
				break
			}
		}
		if mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
			mut prof_pk_t0 := u64(0)
			$if kestrel_prof ? {
				prof_pk_t0 = prof_now_ns()
			}
			C.pthread_mutex_lock(&s.done_mu)
			for mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
				C.pthread_cond_wait(&s.done_cond, &s.done_mu)
			}
			C.pthread_mutex_unlock(&s.done_mu)
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.park_sleep_calls++
					pw.park_wait_ns += prof_now_ns() - prof_pk_t0
				}
			}
			_ = prof_pk_t0
		}
	}
	s.mu.lock()
	s.file_idx = -1
	out := s.helper_diags.clone()
	s.helper_diags.clear()
	recheck := s.helper_recheck
	s.helper_recheck = false
	s.mu.unlock()
	t.maybe_clear_active_max_cost()
	return out, recheck
}

@[direct_array_access; noinline]
pub fn (mut t FilePartTracker) try_steal_block_stmts() ?StolenBlockJob {
	if mem.atomic_load_acq_u64(&t.active_block_jobs) == 0 {
		return none
	}
	ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[2])
	mut best_idx := -1
	mut best_score := u64(0)
	for i in 0 .. t.block_slots.len {
		s := t.block_slots[i]
		hw := mem.atomic_load_acq_u64(&s.has_work)
		if hw == 0 {
			continue
		}
		cur := mem.atomic_load_rlx_u64(&s.next_stmt)
		if cur >= hw {
			continue
		}
		rem := hw - cur
		tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
		if rem < 2 && !(cur >= 1 && tc >= 1024) {
			continue
		}
		sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
			hw, cur, ewma)
		if best_idx < 0 || sc > best_score {
			best_score = sc
			best_idx = i
		}
	}
	if best_idx < 0 {
		return none
	}
	mut s := t.block_slots[best_idx]
	s.mu.lock()
	if s.file_idx < 0 || s.closing || int(mem.atomic_load_acq_u64(&s.next_stmt)) >= s.total_stmts {
		s.mu.unlock()
		return none
	}
	s.active_helpers++
	mem.atomic_add_acq_rel_u64(&s.active_helpers_atomic, 1)
	s.helped = true
	fidx := s.file_idx
	if !isnil(t.in_flight) && fidx >= 0 {
		mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
	}
	cfn := s.ctx_fn_node
	cty := s.ctx_fn_ty
	stmts := s.stmts
	s.mu.unlock()
	return StolenBlockJob{
		slot:        s
		file_idx:    fidx
		ctx_fn_node: cfn
		ctx_fn_ty:   cty
		stmts:       stmts
	}
}

pub fn (mut t FilePartTracker) finish_stolen_block_stmts(mut slot ActiveBlockJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		mem.atomic_sub_acq_rel_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	if slot.active_helpers > 0 {
		slot.active_helpers--
	}
	slot.mu.unlock()
	if mem.atomic_sub_acq_rel_u64(&slot.active_helpers_atomic, 1) == 0 {
		C.pthread_mutex_lock(&slot.done_mu)
		C.pthread_cond_signal(&slot.done_cond)
		C.pthread_mutex_unlock(&slot.done_mu)
	}
}

fn (mut t FilePartTracker) set_in_flight(in_flight &u64) {
	t.in_flight = unsafe { in_flight }
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_byte_part(worker_id int, file_idx int, start_pos i32, end_pos i32) bool {
	if worker_id < 0 || worker_id >= t.slots.len || end_pos <= start_pos {
		return false
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	if s.file_idx >= 0 && !s.is_byte_slot {
		s.mu.unlock()
		return false
	}
	for i in 0 .. s.helper_parts.len {
		unsafe {
			s.helper_parts[i].diags.free()
		}
	}
	s.helper_parts.clear()
	s.file_idx = file_idx
	s.start_pos = start_pos
	s.end_pos = end_pos
	s.helped = false
	s.total_stmts = 0
	mem.atomic_store_rel_u64(&s.has_work, 0)
	s.active_helpers = 0
	mem.atomic_store_rel_u64(&s.active_helpers_atomic, 0)
	s.helper_recheck = false
	s.closing = false
	span := u64(end_pos - start_pos)
	if !s.is_byte_slot {
		s.is_byte_slot = true
		mem.atomic_add_acq_rel_u64(&t.active_byte_jobs, 1)
	}
	mem.atomic_store_rel_u64(&s.byte_max_rem, span)
	t.bump_active_max_cost(span)
	s.mu.unlock()
	if end_pos - start_pos >= byte_part_steal_min_bytes {
		t.publish_work()
	}
	return true
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_file(worker_id int, file_idx int, text_len i32) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return
	}
	if text_len > 0 {
		_ = t.begin_byte_part(worker_id, file_idx, 0, text_len)
		return
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	for i in 0 .. s.helper_parts.len {
		unsafe {
			s.helper_parts[i].diags.free()
		}
	}
	s.helper_parts.clear()
	s.file_idx = file_idx
	s.start_pos = 0
	s.end_pos = text_len
	s.helped = false
	s.total_stmts = 0
	mem.atomic_store_rel_u64(&s.has_work, 0)
	s.active_helpers = 0
	mem.atomic_store_rel_u64(&s.active_helpers_atomic, 0)
	s.helper_recheck = false
	s.closing = false
	if !s.is_byte_slot {
		s.is_byte_slot = true
		mem.atomic_add_acq_rel_u64(&t.active_byte_jobs, 1)
	}
	mem.atomic_store_rel_u64(&s.byte_max_rem, 0)
	s.mu.unlock()
}

@[direct_array_access]
pub fn (mut t FilePartTracker) advance_file_pos(worker_id int, cur_pos i32) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	if s.file_idx >= 0 && cur_pos > s.start_pos {
		s.start_pos = if cur_pos < s.end_pos { cur_pos } else { s.end_pos }
		_, _, _, _, best_sz := largest_byte_part_locked(s)
		mem.atomic_store_rel_u64(&s.byte_max_rem, u64(best_sz))
	}
	s.mu.unlock()
}

@[direct_array_access]
pub fn (mut t FilePartTracker) claim_file_stmt_pos(worker_id int, stmt_pos i32, stmt_end i32) bool {
	if worker_id < 0 || worker_id >= t.slots.len {
		return false
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	if s.file_idx < 0 || s.closing || stmt_pos >= s.end_pos {
		if s.start_pos < s.end_pos {
			s.start_pos = s.end_pos
			_, _, _, _, best_sz := largest_byte_part_locked(s)
			mem.atomic_store_rel_u64(&s.byte_max_rem, u64(best_sz))
		}
		s.mu.unlock()
		return false
	}
	mut next_start := if stmt_end > stmt_pos { stmt_end } else { stmt_pos + 1 }
	if next_start > s.end_pos {
		next_start = s.end_pos
	}
	if next_start > s.start_pos {
		s.start_pos = next_start
		_, _, _, _, best_sz := largest_byte_part_locked(s)
		mem.atomic_store_rel_u64(&s.byte_max_rem, u64(best_sz))
	}
	s.mu.unlock()
	return true
}

@[direct_array_access]
pub fn (mut t FilePartTracker) claim_stolen_part_stmt_pos(part StolenPart, stmt_pos i32, stmt_end i32) bool {
	if part.slot_idx < 0 || part.slot_idx >= t.slots.len || part.part_idx < 0 {
		return false
	}
	mut s := t.slots[part.slot_idx]
	s.mu.lock()
	// Do NOT bail on s.closing: once a helper owns [orig_start, end_pos), owner waiting
	// in end_file_with_diags expects the helper to finish checking its owned range.
	if s.file_idx != part.file_idx || part.part_idx >= s.helper_parts.len {
		s.mu.unlock()
		return false
	}
	mut hp := unsafe { &s.helper_parts[part.part_idx] }
	if !hp.active || stmt_pos >= hp.end_pos {
		if hp.active && hp.start_pos < hp.end_pos {
			hp.start_pos = hp.end_pos
			if !s.closing {
				_, _, _, _, best_sz := largest_byte_part_locked(s)
				mem.atomic_store_rel_u64(&s.byte_max_rem, u64(best_sz))
			}
		}
		s.mu.unlock()
		return false
	}
	mut next_start := if stmt_end > stmt_pos { stmt_end } else { stmt_pos + 1 }
	if next_start > hp.end_pos {
		next_start = hp.end_pos
	}
	if next_start > hp.start_pos {
		hp.start_pos = next_start
		if !s.closing {
			_, _, _, _, best_sz := largest_byte_part_locked(s)
			mem.atomic_store_rel_u64(&s.byte_max_rem, u64(best_sz))
		}
	}
	s.mu.unlock()
	return true
}

@[direct_array_access]
pub fn (mut t FilePartTracker) advance_stolen_part_pos(part StolenPart, cur_pos i32) bool {
	if part.slot_idx < 0 || part.slot_idx >= t.slots.len || part.part_idx < 0 {
		return false
	}
	mut s := t.slots[part.slot_idx]
	s.mu.lock()
	if s.file_idx != part.file_idx || s.closing || part.part_idx >= s.helper_parts.len {
		s.mu.unlock()
		return false
	}
	mut hp := unsafe { &s.helper_parts[part.part_idx] }
	if !hp.active {
		s.mu.unlock()
		return false
	}
	if cur_pos > hp.start_pos {
		hp.start_pos = if cur_pos < hp.end_pos { cur_pos } else { hp.end_pos }
		_, _, _, _, best_sz := largest_byte_part_locked(s)
		mem.atomic_store_rel_u64(&s.byte_max_rem, u64(best_sz))
	}
	keep_going := cur_pos < hp.end_pos
	s.mu.unlock()
	return keep_going
}

@[direct_array_access]
pub fn (mut t FilePartTracker) finish_stolen_part(part StolenPart, diags []diag.Diagnostic, needs_recheck bool) {
	if part.slot_idx < 0 || part.slot_idx >= t.slots.len || part.part_idx < 0 {
		return
	}
	mut s := t.slots[part.slot_idx]
	mut completed := false
	s.mu.lock()
	if s.file_idx == part.file_idx && part.part_idx < s.helper_parts.len {
		mut hp := unsafe { &s.helper_parts[part.part_idx] }
		if hp.active {
			hp.active = false
			for d in diags {
				hp.diags << d
			}
			hp.recheck = needs_recheck
			if !s.closing {
				_, _, _, _, best_sz := largest_byte_part_locked(s)
				mem.atomic_store_rel_u64(&s.byte_max_rem, u64(best_sz))
			}
			if !isnil(t.in_flight) && part.file_idx >= 0 {
				mem.atomic_sub_acq_rel_u64(unsafe { t.in_flight + part.file_idx }, 1)
			}
			if s.active_helpers > 0 {
				s.active_helpers--
			}
			completed = true
		}
	}
	s.mu.unlock()
	if completed && mem.atomic_sub_acq_rel_u64(&s.active_helpers_atomic, 1) == 0 {
		C.pthread_mutex_lock(&s.done_mu)
		C.pthread_cond_signal(&s.done_cond)
		C.pthread_mutex_unlock(&s.done_mu)
	}
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_file(worker_id int) i32 {
	if worker_id < 0 || worker_id >= t.slots.len {
		return -1
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	s.closing = true
	s.file_idx = -1
	end_p := s.end_pos
	for i in 0 .. s.helper_parts.len {
		unsafe {
			s.helper_parts[i].diags.free()
		}
	}
	s.helper_parts.clear()
	s.active_helpers = 0
	s.helper_recheck = false
	mem.atomic_store_rel_u64(&s.byte_max_rem, 0)
	if s.is_byte_slot {
		s.is_byte_slot = false
		mem.atomic_sub_acq_rel_u64(&t.active_byte_jobs, 1)
	}
	s.mu.unlock()
	t.maybe_clear_active_max_cost()
	return end_p
}

// end_file_with_diags waits for active byte-range helpers to finish, merges helper diagnostics
// deterministically in ascending byte-offset order, and resets the slot.
@[direct_array_access]
pub fn (mut t FilePartTracker) end_file_with_diags(worker_id int) (i32, []diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return -1, []diag.Diagnostic{}, false
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	s.closing = true
	mem.atomic_store_rel_u64(&s.byte_max_rem, 0)
	if !s.helped && s.active_helpers == 0 && mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
		end_p := s.end_pos
		s.file_idx = -1
		s.active_helpers = 0
		s.helper_recheck = false
		if s.is_byte_slot {
			s.is_byte_slot = false
			mem.atomic_sub_acq_rel_u64(&t.active_byte_jobs, 1)
		}
		s.mu.unlock()
		t.maybe_clear_active_max_cost()
		return end_p, []diag.Diagnostic{}, false
	}
	need_wait := mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0
	s.mu.unlock()
	if need_wait {
		for _ in 0 .. 32 {
			if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
				break
			}
		}
		if mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
			mut prof_pk_t0 := u64(0)
			$if kestrel_prof ? {
				prof_pk_t0 = prof_now_ns()
			}
			C.pthread_mutex_lock(&s.done_mu)
			for mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
				C.pthread_cond_wait(&s.done_cond, &s.done_mu)
			}
			C.pthread_mutex_unlock(&s.done_mu)
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.park_sleep_calls++
					pw.park_wait_ns += prof_now_ns() - prof_pk_t0
				}
			}
			_ = prof_pk_t0
		}
	}
	s.mu.lock()
	end_p := s.end_pos
	mut out := []diag.Diagnostic{}
	mut recheck := false
	n_parts := s.helper_parts.len
	if n_parts > 0 {
		mut order := []int{cap: n_parts}
		for i in 0 .. n_parts {
			order << i
		}
		// Insertion sort by (orig_start, part_idx) keeps diagnostic merge order deterministic
		// even when recursively split helper parts finish out of order or advance to adjacent ends.
		for i in 1 .. n_parts {
			key := order[i]
			key_pos := s.helper_parts[key].orig_start
			mut j := i - 1
			for j >= 0 {
				prev := order[j]
				prev_pos := s.helper_parts[prev].orig_start
				if prev_pos < key_pos || (prev_pos == key_pos && prev < key) {
					break
				}
				order[j + 1] = prev
				j--
			}
			order[j + 1] = key
		}
		for pi in order {
			for d in s.helper_parts[pi].diags {
				out << d
			}
			if s.helper_parts[pi].recheck {
				recheck = true
			}
		}
		unsafe {
			order.free()
		}
		for i in 0 .. n_parts {
			unsafe {
				s.helper_parts[i].diags.free()
			}
		}
		s.helper_parts.clear()
	}
	s.file_idx = -1
	s.active_helpers = 0
	s.helper_recheck = false
	if s.is_byte_slot {
		s.is_byte_slot = false
		mem.atomic_sub_acq_rel_u64(&t.active_byte_jobs, 1)
	}
	s.mu.unlock()
	t.maybe_clear_active_max_cost()
	return end_p, out, recheck
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_deferred_nodes(worker_id int, file_idx int, items []DeferredCheckItem) ?&ActiveDeferredJob {
	if worker_id < 0 || worker_id >= t.deferred_slots.len || items.len < 2 {
		return none
	}
	mut s := t.deferred_slots[worker_id]
	if mem.atomic_load_acq_u64(&s.has_work) != 0 {
		return none
	}
	s.mu.lock()
	if s.file_idx >= 0 {
		s.mu.unlock()
		return none
	}
	tot_c := u64(items.len) * 512
	h2_c := tot_c >> 1
	s.file_idx = file_idx
	s.items = items
	s.total_items = items.len
	mem.atomic_store_rel_u64(&s.next_idx, 0)
	mem.atomic_store_rlx_u64(&s.total_cost_atomic, tot_c)
	mem.atomic_store_rlx_u64(&s.half2_cost_atomic, h2_c)
	s.active_helpers = 0
	mem.atomic_store_rel_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	mem.atomic_store_rel_u64(&s.has_work, u64(items.len))
	mem.atomic_add_acq_rel_u64(&t.active_deferred_jobs, 1)
	t.bump_active_max_cost(tot_c)
	s.mu.unlock()
	t.publish_work()
	return s
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_deferred_nodes(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.deferred_slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.deferred_slots[worker_id]
	mem.atomic_sub_acq_rel_u64(&t.active_deferred_jobs, 1)
	mem.atomic_store_rel_u64(&s.has_work, 0)
	if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.items = []DeferredCheckItem{}
			s.total_items = 0
			s.helper_recheck = false
			s.mu.unlock()
			t.maybe_clear_active_max_cost()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	need_wait := mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0
	s.mu.unlock()
	if need_wait {
		for _ in 0 .. 32 {
			if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
				break
			}
		}
		if mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
			mut prof_pk_t0 := u64(0)
			$if kestrel_prof ? {
				prof_pk_t0 = prof_now_ns()
			}
			C.pthread_mutex_lock(&s.done_mu)
			for mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
				C.pthread_cond_wait(&s.done_cond, &s.done_mu)
			}
			C.pthread_mutex_unlock(&s.done_mu)
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.park_sleep_calls++
					pw.park_wait_ns += prof_now_ns() - prof_pk_t0
				}
			}
			_ = prof_pk_t0
		}
	}
	s.mu.lock()
	mut extra := []diag.Diagnostic{}
	if s.helped && s.helper_diags.len > 0 {
		extra = s.helper_diags
		s.helper_diags = []diag.Diagnostic{}
	}
	recheck := s.helper_recheck
	s.file_idx = -1
	s.items = []DeferredCheckItem{}
	s.total_items = 0
	s.helper_recheck = false
	s.mu.unlock()
	t.maybe_clear_active_max_cost()
	return extra, recheck
}

@[direct_array_access; noinline]
pub fn (mut t FilePartTracker) try_steal_deferred_nodes() ?StolenDeferredJob {
	if mem.atomic_load_acq_u64(&t.active_deferred_jobs) == 0 {
		return none
	}
	ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[3])
	mut best_idx := -1
	mut best_score := u64(0)
	for i in 0 .. t.deferred_slots.len {
		s := t.deferred_slots[i]
		hw := mem.atomic_load_acq_u64(&s.has_work)
		if hw <= 1 {
			continue
		}
		cur := mem.atomic_load_rlx_u64(&s.next_idx)
		if cur >= hw {
			continue
		}
		rem := hw - cur
		tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
		if rem < 2 && !(cur >= 1 && tc >= 1024) {
			continue
		}
		sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
			hw, cur, ewma)
		if best_idx < 0 || sc > best_score {
			best_score = sc
			best_idx = i
		}
	}
	if best_idx < 0 {
		return none
	}
	mut best := t.deferred_slots[best_idx]
	best.mu.lock()
	if best.file_idx >= 0 && !best.closing && best.total_items > 0 {
		cur := int(mem.atomic_load_acq_u64(&best.next_idx))
		rem := best.total_items - cur
		if rem >= 2 || (cur >= 1 && rem == 1 && mem.atomic_load_rlx_u64(&best.total_cost_atomic) >= 1024) {
			fidx := best.file_idx
			items := best.items
			best.active_helpers++
			mem.atomic_add_acq_rel_u64(&best.active_helpers_atomic, 1)
			best.helped = true
			if !isnil(t.in_flight) {
				mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
			}
			best.mu.unlock()
			return StolenDeferredJob{
				slot:     best
				file_idx: fidx
				items:    items
			}
		}
	}
	best.mu.unlock()
	return none
}

pub fn (mut t FilePartTracker) finish_stolen_deferred_nodes(mut slot ActiveDeferredJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		mem.atomic_sub_acq_rel_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	if slot.active_helpers > 0 {
		slot.active_helpers--
	}
	slot.mu.unlock()
	if mem.atomic_sub_acq_rel_u64(&slot.active_helpers_atomic, 1) == 0 {
		C.pthread_mutex_lock(&slot.done_mu)
		C.pthread_cond_signal(&slot.done_cond)
		C.pthread_mutex_unlock(&slot.done_mu)
	}
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_file_stmts(worker_id int, file_idx int, stmts []mem.NodeId) ?&ActivePartJob {
	if worker_id < 0 || worker_id >= t.slots.len {
		return none
	}
	mut s := t.slots[worker_id]
	if mem.atomic_load_acq_u64(&s.has_work) != 0 {
		return none
	}
	s.mu.lock()
	if s.file_idx >= 0 {
		s.mu.unlock()
		return none
	}
	mut tot_c := u64(stmts.len) * 256
	if !isnil(t.env) && file_idx >= 0 && file_idx < t.env.files.len && stmts.len > 0 {
		sf := t.env.files[file_idx]
		sp := sf.end(stmts[stmts.len - 1]) - sf.pos(stmts[0])
		if sp > 0 && u64(sp) > tot_c {
			tot_c = u64(sp)
		}
	}
	h2_c := tot_c >> 1
	s.file_idx = file_idx
	s.stmts = stmts
	s.total_stmts = stmts.len
	mem.atomic_store_rel_u64(&s.next_stmt, 0)
	mem.atomic_store_rlx_u64(&s.total_cost_atomic, tot_c)
	mem.atomic_store_rlx_u64(&s.half2_cost_atomic, h2_c)
	s.active_helpers = 0
	mem.atomic_store_rel_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	mem.atomic_store_rel_u64(&s.has_work, u64(stmts.len))
	mem.atomic_add_acq_rel_u64(&t.active_stmt_jobs, 1)
	t.bump_active_max_cost(tot_c)
	s.mu.unlock()
	if stmts.len >= 2 {
		t.publish_work()
	}
	return s
}

@[inline]
pub fn (t &FilePartTracker) slot_has_active_stmt_helpers(worker_id int) bool {
	if worker_id < 0 || worker_id >= t.slots.len {
		return false
	}
	return mem.atomic_load_acq_u64(&t.slots[worker_id].active_helpers_atomic) > 0
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_close_file_stmts(worker_id int) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return
	}
	mut s := t.slots[worker_id]
	mem.atomic_store_rel_u64(&s.has_work, 0)
	s.mu.lock()
	s.closing = true
	s.mu.unlock()
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_file_stmts(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.slots[worker_id]
	mem.atomic_sub_acq_rel_u64(&t.active_stmt_jobs, 1)
	mem.atomic_store_rel_u64(&s.has_work, 0)
	if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.stmts = []mem.NodeId{}
			s.total_stmts = 0
			s.helper_recheck = false
			s.mu.unlock()
			t.maybe_clear_active_max_cost()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	need_wait := mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0
	s.mu.unlock()
	if need_wait {
		for _ in 0 .. 32 {
			if mem.atomic_load_acq_u64(&s.active_helpers_atomic) == 0 {
				break
			}
		}
		if mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
			mut prof_pk_t0 := u64(0)
			$if kestrel_prof ? {
				prof_pk_t0 = prof_now_ns()
			}
			C.pthread_mutex_lock(&s.done_mu)
			for mem.atomic_load_acq_u64(&s.active_helpers_atomic) > 0 {
				C.pthread_cond_wait(&s.done_cond, &s.done_mu)
			}
			C.pthread_mutex_unlock(&s.done_mu)
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.park_sleep_calls++
					pw.park_wait_ns += prof_now_ns() - prof_pk_t0
				}
			}
			_ = prof_pk_t0
		}
	}
	s.mu.lock()
	mut extra := []diag.Diagnostic{}
	if s.helped && s.helper_diags.len > 0 {
		extra = s.helper_diags
		s.helper_diags = []diag.Diagnostic{}
	}
	recheck := s.helper_recheck
	s.file_idx = -1
	s.stmts = []mem.NodeId{}
	s.total_stmts = 0
	s.helper_recheck = false
	s.mu.unlock()
	t.maybe_clear_active_max_cost()
	return extra, recheck
}

@[direct_array_access; noinline]
pub fn (mut t FilePartTracker) try_steal_stmts() ?StolenStmtJob {
	if mem.atomic_load_acq_u64(&t.active_stmt_jobs) == 0 {
		return none
	}
	ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[0])
	mut best_idx := -1
	mut best_score := u64(0)
	for i in 0 .. t.slots.len {
		s := t.slots[i]
		hw := mem.atomic_load_acq_u64(&s.has_work)
		if hw <= 1 {
			continue
		}
		cur := mem.atomic_load_rlx_u64(&s.next_stmt)
		if cur >= hw {
			continue
		}
		rem := hw - cur
		tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
		if rem < 2 && !(cur >= 1 && tc >= 1024) {
			continue
		}
		sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
			hw, cur, ewma)
		if best_idx < 0 || sc > best_score {
			best_score = sc
			best_idx = i
		}
	}
	if best_idx < 0 {
		return none
	}
	mut best := t.slots[best_idx]
	best.mu.lock()
	if best.file_idx >= 0 && !best.closing && best.total_stmts > 0 {
		cur := int(mem.atomic_load_acq_u64(&best.next_stmt))
		rem := best.total_stmts - cur
		if rem >= 2 || (cur >= 1 && rem == 1 && mem.atomic_load_rlx_u64(&best.total_cost_atomic) >= 1024) {
			fidx := best.file_idx
			stmts := best.stmts
			best.active_helpers++
			mem.atomic_add_acq_rel_u64(&best.active_helpers_atomic, 1)
			best.helped = true
			if !isnil(t.in_flight) {
				mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
			}
			best.mu.unlock()
			return StolenStmtJob{
				slot:     best
				file_idx: fidx
				stmts:    stmts
			}
		}
	}
	best.mu.unlock()
	return none
}

pub fn (mut t FilePartTracker) finish_stolen_stmts(mut slot ActivePartJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		mem.atomic_sub_acq_rel_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	if slot.active_helpers > 0 {
		slot.active_helpers--
	}
	slot.mu.unlock()
	if mem.atomic_sub_acq_rel_u64(&slot.active_helpers_atomic, 1) == 0 {
		C.pthread_mutex_lock(&slot.done_mu)
		C.pthread_cond_signal(&slot.done_cond)
		C.pthread_mutex_unlock(&slot.done_mu)
	}
}

@[direct_array_access]
fn (mut t FilePartTracker) pick_best_work(min_score u64, require_under_subscribed bool, allow_single_tail bool, allow_stmts bool) (StealWorkKind, int, u64) {
	mut best_kind := StealWorkKind.stmts
	mut best_idx := -1
	mut best_score := min_score
	if mem.atomic_load_acq_u64(&t.active_deferred_jobs) > 0 {
		ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[3])
		for i in 0 .. t.deferred_slots.len {
			s := t.deferred_slots[i]
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw <= 1 {
				continue
			}
			cur := mem.atomic_load_rlx_u64(&s.next_idx)
			if cur >= hw {
				continue
			}
			rem := hw - cur
			tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
			if rem < 2 && !(allow_single_tail && cur >= 1 && tc / hw >= 512) {
				continue
			}
			if require_under_subscribed && rem <= mem.atomic_load_rlx_u64(&s.active_helpers_atomic) {
				continue
			}
			sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
				hw, cur, ewma)
			if sc > best_score {
				best_score = sc
				best_idx = i
				best_kind = .deferred_items
			}
		}
	}
	if mem.atomic_load_acq_u64(&t.active_block_jobs) > 0 {
		ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[2])
		for i in 0 .. t.block_slots.len {
			s := t.block_slots[i]
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw <= 1 {
				continue
			}
			cur := mem.atomic_load_rlx_u64(&s.next_stmt)
			if cur >= hw {
				continue
			}
			rem := hw - cur
			tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
			if rem < 2 && !(allow_single_tail && cur >= 1 && tc / hw >= 512) {
				continue
			}
			if require_under_subscribed && rem <= mem.atomic_load_rlx_u64(&s.active_helpers_atomic) {
				continue
			}
			sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
				hw, cur, ewma)
			if sc > best_score {
				best_score = sc
				best_idx = i
				best_kind = .block_stmts
			}
		}
	}
	if mem.atomic_load_acq_u64(&t.active_class_jobs) > 0 {
		ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[1])
		for i in 0 .. t.sub_slots.len {
			s := t.sub_slots[i]
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw <= 1 {
				continue
			}
			cur := mem.atomic_load_rlx_u64(&s.next_member)
			if cur >= hw {
				continue
			}
			rem := hw - cur
			tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
			if rem < 2 && !(allow_single_tail && cur >= 1 && tc / hw >= 512) {
				continue
			}
			if require_under_subscribed && rem <= mem.atomic_load_rlx_u64(&s.active_helpers_atomic) {
				continue
			}
			sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
				hw, cur, ewma)
			if sc > best_score {
				best_score = sc
				best_idx = i
				best_kind = .class_members
			}
		}
	}
	if allow_stmts && mem.atomic_load_acq_u64(&t.active_stmt_jobs) > 0 {
		ewma := mem.atomic_load_rlx_u64(&t.ewma_cost[0])
		for i in 0 .. t.slots.len {
			s := t.slots[i]
			hw := mem.atomic_load_acq_u64(&s.has_work)
			if hw <= 1 {
				continue
			}
			cur := mem.atomic_load_rlx_u64(&s.next_stmt)
			if cur >= hw {
				continue
			}
			rem := hw - cur
			tc := mem.atomic_load_rlx_u64(&s.total_cost_atomic)
			if rem < 2 && !(allow_single_tail && cur >= 1 && tc / hw >= 512) {
				continue
			}
			if require_under_subscribed && rem <= mem.atomic_load_rlx_u64(&s.active_helpers_atomic) {
				continue
			}
			sc := estimate_slot_rem_cost(tc, mem.atomic_load_rlx_u64(&s.half2_cost_atomic),
				hw, cur, ewma)
			if sc > best_score {
				best_score = sc
				best_idx = i
				best_kind = .stmts
			}
		}
	}
	return best_kind, best_idx, best_score
}

@[direct_array_access]
fn (mut t FilePartTracker) try_claim_work(kind StealWorkKind, idx int) ?StolenWork {
	match kind {
		.stmts {
			mut s := t.slots[idx]
			s.mu.lock()
			if s.file_idx >= 0 && !s.closing && s.total_stmts > 0 {
				cur := int(mem.atomic_load_acq_u64(&s.next_stmt))
				rem := s.total_stmts - cur
				if rem >= 2 || (cur >= 1 && rem == 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / u64(s.total_stmts) >= 512) {
					fidx := s.file_idx
					stmts := s.stmts
					s.active_helpers++
					mem.atomic_add_acq_rel_u64(&s.active_helpers_atomic, 1)
					s.helped = true
					if !isnil(t.in_flight) {
						mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
					}
					s.mu.unlock()
					return StolenWork{
						kind:     .stmts
						stmt_job: StolenStmtJob{
							slot:     s
							file_idx: fidx
							stmts:    stmts
						}
					}
				}
			}
			s.mu.unlock()
		}
		.class_members {
			mut s := t.sub_slots[idx]
			s.mu.lock()
			if s.file_idx >= 0 && !s.closing && s.total_members > 0 {
				cur := int(mem.atomic_load_acq_u64(&s.next_member))
				rem := s.total_members - cur
				if rem >= 2 || (cur >= 1 && rem == 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / u64(s.total_members) >= 512) {
					fidx := s.file_idx
					if !isnil(t.in_flight) && fidx >= 0 {
						mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
					}
					s.active_helpers++
					mem.atomic_add_acq_rel_u64(&s.active_helpers_atomic, 1)
					s.helped = true
					cnode := s.class_node
					bty := s.base_type
					ity := s.instance_ty
					is_abs := s.is_abstract
					mems := s.members
					s.mu.unlock()
					return StolenWork{
						kind:      .class_members
						class_job: StolenClassJob{
							slot:        s
							file_idx:    fidx
							class_node:  cnode
							base_type:   bty
							instance_ty: ity
							is_abstract: is_abs
							members:     mems
						}
					}
				}
			}
			s.mu.unlock()
		}
		.block_stmts {
			mut s := t.block_slots[idx]
			s.mu.lock()
			if s.file_idx >= 0 && !s.closing && s.total_stmts > 0 {
				cur := int(mem.atomic_load_acq_u64(&s.next_stmt))
				rem := s.total_stmts - cur
				if rem >= 2 || (cur >= 1 && rem == 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / u64(s.total_stmts) >= 512) {
					fidx := s.file_idx
					if !isnil(t.in_flight) && fidx >= 0 {
						mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
					}
					s.active_helpers++
					mem.atomic_add_acq_rel_u64(&s.active_helpers_atomic, 1)
					s.helped = true
					cfn := s.ctx_fn_node
					cty := s.ctx_fn_ty
					stmts := s.stmts
					s.mu.unlock()
					return StolenWork{
						kind:      .block_stmts
						block_job: StolenBlockJob{
							slot:        s
							file_idx:    fidx
							ctx_fn_node: cfn
							ctx_fn_ty:   cty
							stmts:       stmts
						}
					}
				}
			}
			s.mu.unlock()
		}
		.deferred_items {
			mut s := t.deferred_slots[idx]
			s.mu.lock()
			if s.file_idx >= 0 && !s.closing && s.total_items > 0 {
				cur := int(mem.atomic_load_acq_u64(&s.next_idx))
				rem := s.total_items - cur
				if rem >= 2 || (cur >= 1 && rem == 1 && mem.atomic_load_rlx_u64(&s.total_cost_atomic) / u64(s.total_items) >= 512) {
					fidx := s.file_idx
					items := s.items
					s.active_helpers++
					mem.atomic_add_acq_rel_u64(&s.active_helpers_atomic, 1)
					s.helped = true
					if !isnil(t.in_flight) {
						mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
					}
					s.mu.unlock()
					return StolenWork{
						kind:         .deferred_items
						deferred_job: StolenDeferredJob{
							slot:     s
							file_idx: fidx
							items:    items
						}
					}
				}
			}
			s.mu.unlock()
		}
	}
	return none
}

@[noinline]
pub fn (mut t FilePartTracker) try_steal_best() ?StolenWork {
	if mem.atomic_load_acq_u64(&t.active_stmt_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_class_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_block_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_deferred_jobs) == 0 {
		return none
	}
	for attempt in 0 .. 3 {
		require_under := attempt == 0
		kind, idx, _ := t.pick_best_work(0, require_under, true, true)
		if idx >= 0 {
			if w := t.try_claim_work(kind, idx) {
				return w
			}
		} else if require_under {
			continue
		} else {
			break
		}
	}
	return none
}

@[noinline]
pub fn (mut t FilePartTracker) try_steal_long_part(rem_q_cost u64, top_q_weight u64, threads u64) ?StolenWork {
	if threads <= 1 {
		return none
	}
	if mem.atomic_load_acq_u64(&t.active_stmt_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_class_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_block_jobs) == 0
		&& mem.atomic_load_acq_u64(&t.active_deferred_jobs) == 0 {
		return none
	}
	rem_files := if !isnil(t.queue) { t.queue.remaining_files_estimate() } else { 0 }
	node_floor := if rem_q_cost > 0 {
		f := rem_q_cost / (threads * 3)
		if f > top_q_weight { f } else { top_q_weight }
	} else {
		u64(0)
	}
	mut min_ast_score := node_floor << 4
	if rem_files > 2 {
		floor_score := if threads < 6 { u64(32768) } else { u64(16384) }
		if min_ast_score < floor_score {
			min_ast_score = floor_score
		}
	} else if min_ast_score < 4096 {
		min_ast_score = 4096
	}
	allow_stmts := true
	mut kind, mut idx, mut score := t.pick_best_work(min_ast_score, true, false, allow_stmts)
	if idx >= 0 && rem_files > 2 && kind == .stmts && score < 65536 {
		kind, idx, score = t.pick_best_work(min_ast_score, true, false, false)
	}
	if idx >= 0 && score > min_ast_score {
		if w := t.try_claim_work(kind, idx) {
			return w
		}
	}
	return none
}

pub struct StolenPart {
pub:
	file_idx  int
	start_pos i32
	end_pos   i32
	slot_idx  int = -1
	part_idx  int = -1
}

@[direct_array_access; inline]
fn largest_byte_part_locked(s &ActivePartJob) (bool, int, i32, i32, i32) {
	mut best_owner := true
	mut best_part_idx := -1
	mut best_start := s.start_pos
	mut best_end := s.end_pos
	mut best_size := if best_end > best_start { best_end - best_start } else { i32(0) }
	for pi in 0 .. s.helper_parts.len {
		hp := s.helper_parts[pi]
		if !hp.active {
			continue
		}
		hsz := if hp.end_pos > hp.start_pos { hp.end_pos - hp.start_pos } else { i32(0) }
		if hsz > best_size {
			best_owner = false
			best_part_idx = pi
			best_start = hp.start_pos
			best_end = hp.end_pos
			best_size = hsz
		}
	}
	return best_owner, best_part_idx, best_start, best_end, best_size
}

@[direct_array_access]
fn (mut t FilePartTracker) try_split_slot(si int, eff_min i32) ?StolenPart {
	mut s := t.slots[si]
	s.mu.lock()
	if s.file_idx >= 0 && !s.closing && s.total_stmts == 0 {
		best_owner, best_part_idx, best_start, best_end, best_size := largest_byte_part_locked(s)
		if best_size >= eff_min {
			mid := best_start + best_size / 2
			if mid > best_start && mid < best_end {
				if best_owner {
					s.end_pos = mid
				} else {
					s.helper_parts[best_part_idx].end_pos = mid
				}
				new_part_idx := s.helper_parts.len
				s.helper_parts << ActiveBytePart{
					orig_start: mid
					start_pos:  mid
					end_pos:    best_end
					active:     true
				}
				_, _, _, _, new_best_sz := largest_byte_part_locked(s)
				mem.atomic_store_rel_u64(&s.byte_max_rem, u64(new_best_sz))
				fidx := s.file_idx
				s.helped = true
				s.active_helpers++
				mem.atomic_add_acq_rel_u64(&s.active_helpers_atomic, 1)
				if !isnil(t.in_flight) {
					mem.atomic_fetch_add_rlx_u64(unsafe { t.in_flight + fidx }, 1)
				}
				s.mu.unlock()
				return StolenPart{
					file_idx:  fidx
					start_pos: mid
					end_pos:   best_end
					slot_idx:  si
					part_idx:  new_part_idx
				}
			}
		}
	}
	s.mu.unlock()
	return none
}

@[direct_array_access; noinline]
pub fn (mut t FilePartTracker) steal_part(min_bytes i32) ?StolenPart {
	if mem.atomic_load_acq_u64(&t.active_byte_jobs) == 0 {
		return none
	}
	eff_min := if min_bytes < 2 { i32(2) } else { min_bytes }
	// Pick the slot with the largest remaining byte part across owner and active helpers.
	mut best_slot := -1
	mut best_slot_size := i32(0)
	for si in 0 .. t.slots.len {
		s := t.slots[si]
		if mem.atomic_load_acq_u64(&s.byte_max_rem) < u64(eff_min) {
			continue
		}
		mut ms := unsafe { s }
		ms.mu.lock()
		if ms.file_idx >= 0 && !ms.closing && ms.total_stmts == 0 {
			_, _, _, _, sz := largest_byte_part_locked(ms)
			if sz >= eff_min && sz > best_slot_size {
				best_slot = si
				best_slot_size = sz
			}
		}
		ms.mu.unlock()
	}
	if best_slot >= 0 {
		if part := t.try_split_slot(best_slot, eff_min) {
			return part
		}
	}
	// Fallback scan if the chosen slot shrank concurrently before re-locking.
	for si in 0 .. t.slots.len {
		if si == best_slot {
			continue
		}
		if mem.atomic_load_acq_u64(&t.slots[si].byte_max_rem) < u64(eff_min) {
			continue
		}
		if part := t.try_split_slot(si, eff_min) {
			return part
		}
	}
	return none
}

pub fn (mut q FileQueue) free() {
	unsafe {
		q.weights.free()
		for i in 0 .. q.importers.len {
			q.importers[i].free()
		}
		q.importers.free()
		q.open_imports.free()
		q.taken.free()
		q.in_order.free()
		q.by_weight.free()
		q.weight_rank.free()
		q.ready_heap.free()
		if q.top_down {
			q.scc_of_file.free()
			q.scc_member_offs.free()
			q.scc_members.free()
			q.scc_edge_offs.free()
			q.scc_out_edges.free()
			q.scc_open_in_deg.free()
			q.scc_active_rem.free()
			q.scc_cascaded.free()
			q.ready_pushed.free()
			q.cascade_stack.free()
		} else if q.bu_rel {
			q.scc_of_file.free()
			q.scc_open_in_deg.free()
			q.scc_cascaded.free()
			if q.rel_ready_heap.cap > 0 {
				q.rel_ready_heap.free()
			}
		}
	}
}

pub fn (mut t FilePartTracker) free() {
	if t.sub_slots.len > 0 || t.block_slots.len > 0 || t.deferred_slots.len > 0 {
		t.free_extra_part_slots()
	}
	for mut s in t.slots {
		unsafe {
			C.pthread_cond_destroy(&s.done_cond)
			C.pthread_mutex_destroy(&s.done_mu)
			for i in 0 .. s.helper_parts.len {
				s.helper_parts[i].diags.free()
			}
			s.helper_parts.free()
			s.helper_diags.free()
		}
		$if !gcboehm ? {
			unsafe {
				free(s)
			}
		}
	}
	unsafe {
		C.pthread_cond_destroy(&t.pub_cond)
		C.pthread_mutex_destroy(&t.pub_mu)
		t.slots.free()
	}
}

// ============================================================================
// FastCheck Runner (--fast mode)
// ============================================================================

struct FastFileOutcome {
mut:
	diags         []diag.Diagnostic
	needs_recheck bool
}

fn trace_proc_rss_mb() f64 {
	if statm := os.read_file('/proc/self/statm') {
		parts := statm.trim_space().split(' ')
		if parts.len >= 2 {
			return f64(parts[1].u64() * 4096) / 1048576.0
		}
	}
	return 0.0
}

struct FastWorkerShared {
mut:
	env                  &ProgramEnv
	store                &TypeStore
	rels                 [5]RelationCache
	sym_cache            &SharedSymbolCache
	queue                &FileQueue
	tracker              &FilePartTracker
	cancel               &mem.CancelToken
	outcomes             []FastFileOutcome
	parts_helped         u64
	batches_done         u64
	trace_mem            bool
	w_sym_links          u64
	w_inst_cache         u64
	w_sig_cache          u64
	w_prop_cache         u64
	w_node_types         u64
	w_node_checks        u64
	w_flow_caches        u64
	w_other_caches       u64
	leaf_release_allowed []bool
	clear_leaf_text      bool
	has_release          bool
	skip_teardown        bool
	in_flight            &u64            = unsafe { nil }
	scc_plan             &SccReleasePlan = unsafe { nil }
}

// ============================================================================
// Tarjan-SCC Condensed DAG Progressive Release
// ============================================================================

@[nocopy]
pub struct SccReleasePlan {
pub mut:
	file_count           int
	scc_count            int
	pinned_scc_count     int
	eligible_file_count  int
	scc_of_file          []int
	releasable_file      []bool
	scc_member_offs      []int
	scc_members          []int
	scc_edge_offs        []int
	scc_out_edges        []int
	scc_in_deg           []u32
	scc_pinned           []bool
	scc_state            &u64 = unsafe { nil }
	file_settled_emitted &u64 = unsafe { nil }
	file_released        &u64 = unsafe { nil }
	released_count       u64
	released_non_leaf    u64
}

struct SccPlanRegEntry {
mut:
	env_key u64
	plan    voidptr
}

struct SccPlanRegistry {
mut:
	mu         C.pthread_mutex_t
	count      u64
	entries    &SccPlanRegEntry = unsafe { nil }
	gc_entries []SccPlanRegEntry
	cap        int
}

fn new_scc_plan_registry() &SccPlanRegistry {
	init_cap := 64
	mut r := &SccPlanRegistry{
		cap: init_cap
	}
	$if gcboehm ? {
		// Keep entries GC-scanned under Boehm so stored `plan` pointers remain rooted.
		r.gc_entries = []SccPlanRegEntry{len: init_cap}
	} $else {
		r.entries = mem.alloc_noscan_array[SccPlanRegEntry](init_cap)
	}
	unsafe {
		C.pthread_mutex_init(&r.mu, nil)
	}
	return r
}

const g_scc_plan_registry = new_scc_plan_registry()

@[inline; noalloc]
fn try_claim_bit_u64(bits &u64, idx int) bool {
	word_ptr := unsafe { bits + (idx >> 6) }
	mask := u64(1) << u64(idx & 63)
	return (mem.atomic_fetch_or_acq_rel_u64(word_ptr, mask) & mask) == 0
}

// register_scc_release_plan associates a Tarjan-SCC release plan with `env`
// for consumption by the immediately following fast-check run on `env`.
pub fn register_scc_release_plan(env &ProgramEnv, plan &SccReleasePlan) {
	if isnil(env) || isnil(plan) {
		return
	}
	key := u64(voidptr(env))
	mut reg := unsafe { g_scc_plan_registry }
	unsafe { C.pthread_mutex_lock(&reg.mu) }
	$if gcboehm ? {
		for i in 0 .. reg.gc_entries.len {
			if reg.gc_entries[i].env_key == key {
				reg.gc_entries[i].plan = voidptr(plan)
				unsafe { C.pthread_mutex_unlock(&reg.mu) }
				return
			}
		}
		for i in 0 .. reg.gc_entries.len {
			if reg.gc_entries[i].env_key == 0 {
				reg.gc_entries[i].env_key = key
				reg.gc_entries[i].plan = voidptr(plan)
				mem.atomic_add_acq_rel_u64(&reg.count, 1)
				unsafe { C.pthread_mutex_unlock(&reg.mu) }
				return
			}
		}
		old_cap := reg.gc_entries.len
		new_cap := old_cap * 2
		mut next_entries := []SccPlanRegEntry{len: new_cap}
		for i in 0 .. old_cap {
			next_entries[i] = reg.gc_entries[i]
		}
		next_entries[old_cap] = SccPlanRegEntry{
			env_key: key
			plan:    voidptr(plan)
		}
		reg.gc_entries = next_entries
		reg.cap = new_cap
		mem.atomic_add_acq_rel_u64(&reg.count, 1)
		unsafe { C.pthread_mutex_unlock(&reg.mu) }
	} $else {
		for i in 0 .. reg.cap {
			if unsafe { reg.entries[i].env_key == key } {
				unsafe {
					reg.entries[i].plan = voidptr(plan)
				}
				unsafe { C.pthread_mutex_unlock(&reg.mu) }
				return
			}
		}
		for i in 0 .. reg.cap {
			if unsafe { reg.entries[i].env_key == 0 } {
				unsafe {
					reg.entries[i].env_key = key
					reg.entries[i].plan = voidptr(plan)
				}
				mem.atomic_add_acq_rel_u64(&reg.count, 1)
				unsafe { C.pthread_mutex_unlock(&reg.mu) }
				return
			}
		}
		old_cap := reg.cap
		new_cap := old_cap * 2
		mut next_entries := mem.alloc_noscan_array[SccPlanRegEntry](new_cap)
		unsafe {
			C.memcpy(next_entries, reg.entries, u64(old_cap) * sizeof(SccPlanRegEntry))
			mem.free_noscan(reg.entries)
			reg.entries = next_entries
			reg.cap = new_cap
			reg.entries[old_cap].env_key = key
			reg.entries[old_cap].plan = voidptr(plan)
		}
		mem.atomic_add_acq_rel_u64(&reg.count, 1)
		unsafe { C.pthread_mutex_unlock(&reg.mu) }
	}
}

fn take_scc_release_plan(env &ProgramEnv) ?&SccReleasePlan {
	if isnil(env) || mem.atomic_load_acq_u64(&g_scc_plan_registry.count) == 0 {
		return none
	}
	key := u64(voidptr(env))
	mut reg := unsafe { g_scc_plan_registry }
	unsafe { C.pthread_mutex_lock(&reg.mu) }
	$if gcboehm ? {
		for i in 0 .. reg.gc_entries.len {
			if reg.gc_entries[i].env_key == key {
				ptr := reg.gc_entries[i].plan
				reg.gc_entries[i].env_key = 0
				reg.gc_entries[i].plan = unsafe { nil }
				mem.atomic_sub_acq_rel_u64(&reg.count, 1)
				unsafe { C.pthread_mutex_unlock(&reg.mu) }
				if isnil(ptr) {
					return none
				}
				return unsafe { &SccReleasePlan(ptr) }
			}
		}
	} $else {
		for i in 0 .. reg.cap {
			if unsafe { reg.entries[i].env_key == key } {
				ptr := unsafe { reg.entries[i].plan }
				unsafe {
					reg.entries[i].env_key = 0
					reg.entries[i].plan = nil
				}
				mem.atomic_sub_acq_rel_u64(&reg.count, 1)
				unsafe { C.pthread_mutex_unlock(&reg.mu) }
				if isnil(ptr) {
					return none
				}
				return unsafe { &SccReleasePlan(ptr) }
			}
		}
	}
	unsafe { C.pthread_mutex_unlock(&reg.mu) }
	return none
}

// clear_scc_release_plan removes any unconsumed plan registered for `env`.
// Returns true if an unconsumed plan was removed (caller retains ownership).
pub fn clear_scc_release_plan(env &ProgramEnv) bool {
	if _ := take_scc_release_plan(env) {
		return true
	}
	return false
}

// build_scc_release_plan runs iterative O(V+E) Tarjan SCC condensation over the
// forward import graph (edge_offs/edge_dsts, where u -> v means u imports/depends on v).
@[direct_array_access]
pub fn build_scc_release_plan(file_count int, edge_offs []int, edge_dsts []int, releasable_file []bool, global_emitter []bool) &SccReleasePlan {
	if file_count <= 0 || edge_offs.len < file_count + 1 {
		return &SccReleasePlan{}
	}
	n := file_count
	mut next_index := 0
	mut cur_scc := 0
	mut index_arr := []int{len: n, init: -1}
	mut lowlink := []int{len: n}
	mut on_stack := []bool{len: n}
	mut scc_of_file := []int{len: n, init: -1}
	mut tarjan_stack := []int{cap: n}
	mut call_node := []int{cap: 64}
	mut call_edge := []int{cap: 64}

	for root in 0 .. n {
		if index_arr[root] != -1 {
			continue
		}
		index_arr[root] = next_index
		lowlink[root] = next_index
		next_index++
		tarjan_stack << root
		on_stack[root] = true
		call_node << root
		call_edge << edge_offs[root]

		for call_node.len > 0 {
			top := call_node.len - 1
			v := call_node[top]
			ei := call_edge[top]
			e_end := edge_offs[v + 1]
			if ei < e_end {
				call_edge[top] = ei + 1
				w := edge_dsts[ei]
				if w < 0 || w >= n || w == v {
					continue
				}
				if index_arr[w] == -1 {
					index_arr[w] = next_index
					lowlink[w] = next_index
					next_index++
					tarjan_stack << w
					on_stack[w] = true
					call_node << w
					call_edge << edge_offs[w]
				} else if on_stack[w] && index_arr[w] < lowlink[v] {
					lowlink[v] = index_arr[w]
				}
			} else {
				call_node.delete_last()
				call_edge.delete_last()
				if lowlink[v] == index_arr[v] {
					for {
						w := tarjan_stack.pop()
						on_stack[w] = false
						scc_of_file[w] = cur_scc
						if w == v {
							break
						}
					}
					cur_scc++
				}
				if call_node.len > 0 {
					parent := call_node[call_node.len - 1]
					if lowlink[v] < lowlink[parent] {
						lowlink[parent] = lowlink[v]
					}
				}
			}
		}
	}
	unsafe {
		index_arr.free()
		lowlink.free()
		on_stack.free()
		tarjan_stack.free()
		call_node.free()
		call_edge.free()
	}

	scc_cnt := cur_scc
	mut scc_sizes := []int{len: scc_cnt}
	mut rel_copy := []bool{len: n}
	mut eligible_cnt := 0
	mut scc_pinned := []bool{len: scc_cnt}
	mut pinned_cnt := 0
	for fi in 0 .. n {
		u := scc_of_file[fi]
		scc_sizes[u]++
		if fi < releasable_file.len && releasable_file[fi] {
			rel_copy[fi] = true
			eligible_cnt++
		}
		if fi < global_emitter.len && global_emitter[fi] && !scc_pinned[u] {
			scc_pinned[u] = true
			pinned_cnt++
		}
	}
	mut scc_member_offs := []int{len: scc_cnt + 1}
	mut member_write := []int{len: scc_cnt}
	for u in 0 .. scc_cnt {
		scc_member_offs[u + 1] = scc_member_offs[u] + scc_sizes[u]
		member_write[u] = scc_member_offs[u]
	}
	mut scc_members := []int{len: n}
	for fi in 0 .. n {
		u := scc_of_file[fi]
		pos := member_write[u]
		scc_members[pos] = fi
		member_write[u] = pos + 1
	}
	unsafe {
		scc_sizes.free()
		member_write.free()
	}

	mut scc_edge_offs := []int{len: scc_cnt + 1}
	mut scc_out_edges := []int{cap: if edge_dsts.len < scc_cnt { edge_dsts.len } else { scc_cnt }}
	mut scc_in_deg := []u32{len: scc_cnt}
	mut seen_stamp := []int{len: scc_cnt}
	for u in 0 .. scc_cnt {
		scc_edge_offs[u] = scc_out_edges.len
		stamp := u + 1
		m_start := scc_member_offs[u]
		m_end := scc_member_offs[u + 1]
		for mi in m_start .. m_end {
			fi := scc_members[mi]
			e_start := edge_offs[fi]
			e_end := edge_offs[fi + 1]
			for ei in e_start .. e_end {
				dst_fi := edge_dsts[ei]
				if dst_fi < 0 || dst_fi >= n {
					continue
				}
				v := scc_of_file[dst_fi]
				if v != u && seen_stamp[v] != stamp {
					seen_stamp[v] = stamp
					scc_out_edges << v
					scc_in_deg[v]++
				}
			}
		}
	}
	scc_edge_offs[scc_cnt] = scc_out_edges.len
	unsafe {
		seen_stamp.free()
	}

	return &SccReleasePlan{
		file_count:          n
		scc_count:           scc_cnt
		pinned_scc_count:    pinned_cnt
		eligible_file_count: eligible_cnt
		scc_of_file:         scc_of_file
		releasable_file:     rel_copy
		scc_member_offs:     scc_member_offs
		scc_members:         scc_members
		scc_edge_offs:       scc_edge_offs
		scc_out_edges:       scc_out_edges
		scc_in_deg:          scc_in_deg
		scc_pinned:          scc_pinned
	}
}

fn (mut p SccReleasePlan) free_runtime() {
	unsafe {
		if !isnil(p.scc_state) {
			mem.free_noscan(p.scc_state)
			p.scc_state = nil
		}
		if !isnil(p.file_settled_emitted) {
			mem.free_noscan(p.file_settled_emitted)
			p.file_settled_emitted = nil
		}
		if !isnil(p.file_released) {
			mem.free_noscan(p.file_released)
			p.file_released = nil
		}
	}
}

@[direct_array_access]
fn (mut p SccReleasePlan) init_runtime(env &ProgramEnv) {
	p.free_runtime()
	p.released_count = 0
	p.released_non_leaf = 0
	if p.scc_count <= 0 || p.file_count <= 0 {
		return
	}
	p.scc_state = mem.alloc_noscan_array[u64](p.scc_count)
	words := (p.file_count + 63) >> 6
	p.file_settled_emitted = mem.alloc_noscan_array[u64](words)
	p.file_released = mem.alloc_noscan_array[u64](words)
	for u in 0 .. p.scc_count {
		mut unsettled := u64(0)
		if p.scc_pinned[u] {
			unsettled = 1
		} else {
			m_start := p.scc_member_offs[u]
			m_end := p.scc_member_offs[u + 1]
			for mi in m_start .. m_end {
				fi := p.scc_members[mi]
				if fi >= 0 && fi < env.files.len && !isnil(env.files[fi])
					&& !should_skip_queue_file(env, env.files[fi]) {
					unsettled++
				}
			}
		}
		unsafe {
			p.scc_state[u] = (u64(p.scc_in_deg[u]) << 32) | unsettled
		}
	}
}

pub fn (p &SccReleasePlan) is_file_released(fidx int) bool {
	if isnil(p) || isnil(p.file_released) || fidx < 0 || fidx >= p.file_count {
		return false
	}
	word := mem.atomic_load_acq_u64(unsafe { p.file_released + (fidx >> 6) })
	return (word & (u64(1) << u64(fidx & 63))) != 0
}

pub fn (mut p SccReleasePlan) free() {
	if isnil(p) {
		return
	}
	p.free_runtime()
	unsafe {
		if p.scc_of_file.cap > 0 {
			p.scc_of_file.free()
			p.scc_of_file = []int{}
		}
		if p.releasable_file.cap > 0 {
			p.releasable_file.free()
			p.releasable_file = []bool{}
		}
		if p.scc_member_offs.cap > 0 {
			p.scc_member_offs.free()
			p.scc_member_offs = []int{}
		}
		if p.scc_members.cap > 0 {
			p.scc_members.free()
			p.scc_members = []int{}
		}
		if p.scc_edge_offs.cap > 0 {
			p.scc_edge_offs.free()
			p.scc_edge_offs = []int{}
		}
		if p.scc_out_edges.cap > 0 {
			p.scc_out_edges.free()
			p.scc_out_edges = []int{}
		}
		if p.scc_in_deg.cap > 0 {
			p.scc_in_deg.free()
			p.scc_in_deg = []u32{}
		}
		if p.scc_pinned.cap > 0 {
			p.scc_pinned.free()
			p.scc_pinned = []bool{}
		}
	}
	p.file_count = 0
	p.scc_count = 0
	p.pinned_scc_count = 0
	p.eligible_file_count = 0
}

fn is_flow_release_eligible(env &ProgramEnv, i int) bool {
	if i < 0 || i >= env.bound_files.len || isnil(env.bound_files[i]) {
		return false
	}
	if i < env.files.len && !isnil(env.files[i]) {
		sf := env.files[i]
		if sf.is_declaration_file || should_skip_queue_file(env, sf) {
			return false
		}
	}
	return true
}

fn release_checked_file_in_env(env &ProgramEnv, fi int, clear_text bool) {
	if fi < 0 {
		return
	}
	if fi < env.bound_files.len {
		mut bf := env.bound_files[fi]
		if !isnil(bf) {
			bf.free()
		}
	}
	if fi < env.files.len {
		mut sf := env.files[fi]
		if !isnil(sf) && !sf.tree_freed {
			sf.free_post_check_leaf(clear_text)
		}
	}
}

fn release_file_flows_in_env(env &ProgramEnv, fi int) {
	if fi >= 0 && fi < env.bound_files.len {
		mut bf := env.bound_files[fi]
		if !isnil(bf) {
			bf.free_flows_after_check()
		}
	}
}

@[direct_array_access]
fn (mut s FastWorkerShared) cascade_release_scc_roots(roots []int) {
	if isnil(s.scc_plan) || roots.len == 0 {
		return
	}
	mut plan := s.scc_plan
	mut stack := roots.clone()
	defer {
		unsafe {
			stack.free()
		}
	}
	for stack.len > 0 {
		cur := stack.pop()
		if cur < 0 || cur >= plan.scc_count || plan.scc_pinned[cur] {
			continue
		}
		m_start := plan.scc_member_offs[cur]
		m_end := plan.scc_member_offs[cur + 1]
		for mi in m_start .. m_end {
			fi := plan.scc_members[mi]
			if fi >= 0 && fi < plan.file_count && plan.releasable_file[fi]
				&& try_claim_bit_u64(plan.file_released, fi) {
				release_checked_file_in_env(s.env, fi, s.clear_leaf_text)
				mem.atomic_fetch_add_rlx_u64(&plan.released_count, 1)
				is_leaf := fi < s.leaf_release_allowed.len && s.leaf_release_allowed[fi]
				if !is_leaf {
					mem.atomic_fetch_add_rlx_u64(&plan.released_non_leaf, 1)
				}
			}
		}
		e_start := plan.scc_edge_offs[cur]
		e_end := plan.scc_edge_offs[cur + 1]
		for ei in e_start .. e_end {
			v := plan.scc_out_edges[ei]
			if mem.atomic_sub_acq_rel_u64(unsafe { plan.scc_state + v }, u64(1) << 32) == 0 {
				stack << v
			}
		}
	}
}

fn (mut s FastWorkerShared) cascade_release_scc(start_u int) {
	mut roots := [start_u]
	s.cascade_release_scc_roots(roots)
	unsafe {
		roots.free()
	}
}

fn (mut s FastWorkerShared) release_initial_zero_sccs() {
	if isnil(s.scc_plan) {
		return
	}
	plan := s.scc_plan
	mut roots := []int{}
	for u in 0 .. plan.scc_count {
		if !plan.scc_pinned[u] && mem.atomic_load_acq_u64(unsafe { plan.scc_state + u }) == 0 {
			roots << u
		}
	}
	if roots.len > 0 {
		s.cascade_release_scc_roots(roots)
	}
	unsafe {
		roots.free()
	}
}

@[noinline]
fn (mut s FastWorkerShared) mark_file_settled(fidx int) {
	if fidx < 0 {
		return
	}
	if !isnil(s.scc_plan) {
		mut plan := s.scc_plan
		if fidx >= plan.file_count || !try_claim_bit_u64(plan.file_settled_emitted, fidx) {
			return
		}
		u := plan.scc_of_file[fidx]
		if u < 0 || u >= plan.scc_count {
			return
		}
		if mem.atomic_sub_acq_rel_u64(unsafe { plan.scc_state + u }, u64(1)) == 0 {
			s.cascade_release_scc(u)
		}
		return
	}
	s.release_file_resources(fidx)
}

fn (mut s FastWorkerShared) release_file_resources(fidx int) {
	if fidx < s.leaf_release_allowed.len && s.leaf_release_allowed[fidx] {
		release_checked_file_in_env(s.env, fidx, s.clear_leaf_text)
	}
}

@[noinline]
fn (mut s FastWorkerShared) release_after_file_settled(fidx int) {
	if s.outcomes[fidx].needs_recheck {
		return
	}
	s.mark_file_settled(fidx)
}

pub fn run_fast_check(env &ProgramEnv, worker_count int, cancel &mem.CancelToken) CheckResult {
	return run_fast_check_with_options(env, worker_count, CheckerPoolOptions{
		mode:          .fast
		checker_count: worker_count
		cancel:        unsafe { cancel }
	})
}

@[noinline]
fn setup_fast_check_shared(env &ProgramEnv, eff_workers int, pool_opts CheckerPoolOptions, trace_mem bool) (&FastWorkerShared, &FactsInWork, &UnionCallRing, &ResSymL2Slot, &u64, bool) {
	n := env.files.len
	size_hint := env.symbols.len
	mut store := new_type_store_sized(true, env.atoms, size_hint)
	rel0_cap := if size_hint > 0 && size_hint <= 180_000 {
		32768
	} else if size_hint > 0 && size_hint <= 600_000 {
		131072
	} else {
		262144
	}
	rel_other_cap := 512
	mut rels := [5]RelationCache{}
	rels[0] = new_relation_cache_sized(true, rel0_cap)
	for i in 1 .. 5 {
		rels[i] = new_relation_cache_sized(true, rel_other_cap)
	}
	mut sym_cache := new_shared_symbol_cache(env.symbols.len)
	sig_slots := if n < 300 {
		4096
	} else if n < 1500 {
		16384
	} else {
		32768
	}
	if eff_workers > 1 {
		sym_cache.sig_decl_cache = new_fast_shared_pair_cache(sig_slots)
	}
	mut facts := if eff_workers > 1 && n >= 200 {
		new_facts_in_work()
	} else {
		unsafe { &FactsInWork(nil) }
	}
	union_rings_ptr := mem.alloc_noscan_array[UnionCallRing](eff_workers)
	l2_slots := if n < 500 {
		4096
	} else if n < 2000 {
		8192
	} else {
		res_sym_l2_slots
	}
	res_sym_l2_ptr := mem.alloc_noscan_array[ResSymL2Slot](eff_workers * l2_slots)
	sym_cache.tags[0] = u64(voidptr(facts))
	sym_cache.tags[1] = u64(union_rings_ptr)
	sym_cache.tags[2] = u64(eff_workers)
	sym_cache.tags[3] = u64(res_sym_l2_ptr)
	sym_cache.tags[4] = u64(l2_slots)
	mut scc_plan := take_scc_release_plan(env) or { unsafe { &SccReleasePlan(nil) } }
	has_scc_plan := !isnil(scc_plan) && scc_plan.file_count == n && scc_plan.scc_count > 0
	if !isnil(scc_plan) && !has_scc_plan {
		scc_plan.free()
		$if !gcboehm ? {
			unsafe {
				free(scc_plan)
			}
		}
		scc_plan = unsafe { nil }
	}
	if has_scc_plan {
		scc_plan.init_runtime(env)
	}
	has_leaf_release := pool_opts.leaf_release_allowed.len == n
	has_release := has_leaf_release || has_scc_plan
	queue := new_file_queue_for_plan(env, eff_workers, scc_plan)
	mut tracker := new_file_part_tracker(eff_workers)
	tracker.set_env(env)
	tracker.set_queue(queue)
	in_flight := if has_release { mem.alloc_noscan_array[u64](n) } else { unsafe { &u64(nil) } }
	if has_release {
		tracker.set_in_flight(in_flight)
	}
	shared_state := &FastWorkerShared{
		env:                  unsafe { env }
		store:                store
		rels:                 rels
		sym_cache:            sym_cache
		queue:                queue
		tracker:              tracker
		cancel:               unsafe { pool_opts.cancel }
		outcomes:             []FastFileOutcome{len: n}
		trace_mem:            trace_mem
		leaf_release_allowed: pool_opts.leaf_release_allowed
		clear_leaf_text:      pool_opts.clear_leaf_text
		has_release:          has_release
		skip_teardown:        pool_opts.skip_teardown
		in_flight:            in_flight
		scc_plan:             scc_plan
	}
	return shared_state, facts, union_rings_ptr, res_sym_l2_ptr, in_flight, has_release
}

@[noinline]
fn teardown_fast_store_and_caches(mut shared_state FastWorkerShared, mut facts &FactsInWork, union_rings_ptr &UnionCallRing, res_sym_l2_ptr &ResSymL2Slot, trace_mem bool) {
	for i in 0 .. 5 {
		shared_state.rels[i].free()
	}
	shared_state.store.free()
	shared_state.sym_cache.tags[0] = 0
	shared_state.sym_cache.tags[1] = 0
	shared_state.sym_cache.tags[2] = 0
	shared_state.sym_cache.tags[3] = 0
	shared_state.sym_cache.tags[4] = 0
	if !isnil(facts) {
		facts.free()
		$if !gcboehm ? {
			unsafe {
				free(facts)
			}
		}
	}
	unsafe {
		mem.free_noscan(union_rings_ptr)
		mem.free_noscan(res_sym_l2_ptr)
	}
	shared_state.sym_cache.free()
	$if !gcboehm ? {
		unsafe {
			free(shared_state.store)
			free(shared_state.sym_cache)
		}
	}
	if trace_mem {
		eprintln('  rss_post_free=${trace_proc_rss_mb():.1f}MB')
	}
}

pub fn run_fast_check_with_options(env &ProgramEnv, worker_count int, pool_opts CheckerPoolOptions) CheckResult {
	cancel := pool_opts.cancel
	t0 := time.ticks()
	n := env.files.len
	if n == 0 {
		return CheckResult{
			diagnostics: env.merge_diagnostics.clone()
		}
	}
	trace_mem := os.getenv('KESTREL_TRACE_MEM') == '1'
	rss_pre := if trace_mem { trace_proc_rss_mb() } else { 0.0 }

	eff_workers := if worker_count < 1 { 1 } else { worker_count }
	$if kestrel_prof ? {
		prof_begin_session(if pool_opts.mode == .fast { 'fast' } else { 'parallel' },
			eff_workers, n)
	}
	has_leaf_release := pool_opts.leaf_release_allowed.len == n
	has_flow_release := pool_opts.release_flows_after_check
	mut shared_state, mut facts, union_rings_ptr, res_sym_l2_ptr, in_flight, has_release := setup_fast_check_shared(env,
		eff_workers, pool_opts, trace_mem)
	if !isnil(shared_state.scc_plan) {
		shared_state.release_initial_zero_sccs()
	}

	if eff_workers == 1 {
		fast_worker_loop(0, mut shared_state)
	} else {
		mut threads := []thread{cap: eff_workers - 1}
		for w in 1 .. eff_workers {
			threads << spawn fast_worker_loop(w, mut shared_state)
		}
		fast_worker_loop(0, mut shared_state)
		for th in threads {
			th.wait()
		}
	}

	// Re-check any files flagged by SharedRules in clean isolated order so diagnostics
	// are byte-identical to --singleThreaded and default 4c.
	mut rechecked := u64(0)
	mut recheck_indices := []int{}
	for i in 0 .. n {
		if shared_state.outcomes[i].needs_recheck {
			recheck_indices << i
		}
	}
	parts_helped_val := mem.atomic_load_rlx_u64(&shared_state.parts_helped)
	recheck_count := u64(recheck_indices.len)
	elapsed_shared := u64(time.ticks() - t0)
	if !pool_opts.skip_teardown || trace_mem {
		shared_state.store.reclaim_retired()
		shared_state.sym_cache.reclaim_retired()
	}
	if trace_mem {
		emit_fast_check_mem_trace(env, shared_state.store, shared_state.rels, shared_state.sym_cache,
			shared_state, eff_workers, rss_pre)
	}
	if !isnil(facts) && !isnil(facts.trace) {
		facts.dump_trace()
	}
	mut stats := collect_checker_stats(env, shared_state.store, shared_state.rels, elapsed_shared,
		u64(n), recheck_count, parts_helped_val)
	mut prof_types_cnt := u32(0)
	mut prof_inst_cnt := u64(0)
	$if kestrel_prof ? {
		prof_types_cnt = shared_state.store.types.count()
		prof_inst_cnt = shared_state.store.instantiation_count
	}
	if !pool_opts.skip_teardown {
		teardown_fast_store_and_caches(mut shared_state, mut facts, union_rings_ptr, res_sym_l2_ptr,
			trace_mem)
	}

	if recheck_indices.len > 0 && (isnil(cancel) || !cancel.is_cancelled()) {
		mut prof_rc_t0 := u64(0)
		$if kestrel_prof ? {
			prof_rc_t0 = prof_now_ns()
		}
		rechecked = run_fast_recheck_pass(env, cancel, recheck_indices, mut shared_state,
			has_release, eff_workers)
		$if kestrel_prof ? {
			if mut pw := prof_worker(0) {
				pw.recheck_files_cnt += rechecked
				pw.recheck_ns += prof_now_ns() - prof_rc_t0
			}
		}
		_ = prof_rc_t0
	}
	$if kestrel_prof ? {
		prof_end_session(env, prof_types_cnt, prof_inst_cnt)
	}
	_ = prof_types_cnt
	_ = prof_inst_cnt
	if trace_mem && !isnil(shared_state.scc_plan) {
		p := shared_state.scc_plan
		rel_tot := mem.atomic_load_acq_u64(&p.released_count)
		rel_nl := mem.atomic_load_acq_u64(&p.released_non_leaf)
		mut leaf_cnt := 0
		for b in pool_opts.leaf_release_allowed {
			if b {
				leaf_cnt++
			}
		}
		elig_nl := if p.eligible_file_count > leaf_cnt {
			p.eligible_file_count - leaf_cnt
		} else {
			0
		}
		eprintln('[TARJAN_SCC] files=${p.file_count} sccs=${p.scc_count} pinned_sccs=${p.pinned_scc_count} eligible_non_leaf=${elig_nl} released_total=${rel_tot} released_leaf=${rel_tot - rel_nl} released_non_leaf=${rel_nl}')
	}
	if has_flow_release {
		release_all_eligible_flows(env, n, has_leaf_release, pool_opts.leaf_release_allowed,
			shared_state.scc_plan)
	}

	all_diags := collect_fast_check_diags(env, n, mut shared_state)
	if !pool_opts.skip_teardown {
		if !isnil(shared_state.scc_plan) {
			shared_state.scc_plan.free()
			$if !gcboehm ? {
				unsafe {
					free(shared_state.scc_plan)
				}
			}
			shared_state.scc_plan = unsafe { nil }
		}
		unsafe {
			shared_state.outcomes.free()
			recheck_indices.free()
			if !isnil(in_flight) {
				mem.free_noscan(in_flight)
			}
		}
		shared_state.queue.free()
		shared_state.tracker.free_extra_part_slots()
		shared_state.tracker.free()
		$if !gcboehm ? {
			unsafe {
				free(shared_state.queue)
				free(shared_state.tracker)
				free(shared_state)
			}
		}
	}

	stats.check_time_ns = u64(time.ticks() - t0)
	stats.rechecked_alone_files = rechecked

	return CheckResult{
		diagnostics: all_diags
		stats:       stats
		cancelled:   !isnil(cancel) && cancel.is_cancelled()
	}
}

@[noinline]
fn release_all_eligible_flows(env &ProgramEnv, n int, has_leaf_release bool, leaf_release_allowed []bool, scc_plan &SccReleasePlan) {
	for i in 0 .. n {
		if !isnil(scc_plan) && scc_plan.is_file_released(i) {
			continue
		}
		if has_leaf_release && leaf_release_allowed[i] {
			continue
		}
		if is_flow_release_eligible(env, i) {
			release_file_flows_in_env(env, i)
		}
	}
}

struct RecheckShared {
	env           &ProgramEnv
	cancel        &mem.CancelToken
	indices       []int
	has_release   bool
	skip_teardown bool
mut:
	next_idx u64
	shared_s &FastWorkerShared
}

struct SoloRecheckShared {
	env           &ProgramEnv
	store         &TypeStore
	rels          [5]RelationCache
	sym_cache     &SharedSymbolCache
	tracker       &FilePartTracker
	cancel        &mem.CancelToken
	skip_teardown bool
}

fn run_solo_recheck_helper(worker_id int, s &SoloRecheckShared) {
	mut c := new_checker(s.env, s.store, s.rels, s.sym_cache, .fast, false, worker_id,
		s.cancel)
	c.instantiation_cache = mem.new_swiss_map_u64[mem.TypeId](1024)
	c.sig_inst_cache = mem.new_swiss_map_u64[mem.SignatureId](512)
	defer {
		if !s.skip_teardown {
			c.free()
			$if !gcboehm ? {
				unsafe {
					free(c)
				}
			}
		}
	}
	mut tr := unsafe { s.tracker }
	mut seen_pub_seq := u64(0)
	for {
		if !isnil(s.cancel) && s.cancel.is_cancelled() {
			break
		}
		if mut w := tr.try_steal_best() {
			mem.ebr_enter_scope()
			match w.kind {
				.stmts {
					c.check_source_file_stolen(w.stmt_job.file_idx, mut w.stmt_job.slot, tr)
				}
				.class_members {
					c.check_class_members_stolen(mut w.class_job, tr)
				}
				.block_stmts {
					c.check_block_stmts_stolen(mut w.block_job, tr)
				}
				.deferred_items {
					c.check_deferred_nodes_stolen(mut w.deferred_job, tr)
				}
			}
			mem.ebr_exit_scope()
		} else {
			should_cont, next_seq := tr.park_or_exit_worker(seen_pub_seq, s.cancel, worker_id)
			seen_pub_seq = next_seq
			if !should_cont {
				break
			}
		}
	}
}

fn run_fast_recheck_solo_parallel(env &ProgramEnv, cancel &mem.CancelToken, fidx int, mut shared_state FastWorkerShared, has_release bool, sub_w int) bool {
	sf := env.files[fidx]
	size_hint := if sf.node_count * 2 > 16384 { sf.node_count * 2 } else { 16384 }
	mut solo_store := new_type_store_sized(true, env.atoms, size_hint)
	mut solo_rels := [5]RelationCache{}
	solo_rels[0] = new_relation_cache_sized(true, 8192)
	for i in 1 .. 5 {
		solo_rels[i] = new_relation_cache_sized(true, 512)
	}
	mut solo_sym := new_shared_symbol_cache(env.symbols.len)
	solo_sym.sig_decl_cache = new_fast_shared_pair_cache(4096)
	union_rings := mem.alloc_noscan_array[UnionCallRing](sub_w)
	l2_slots := 4096
	res_l2 := mem.alloc_noscan_array[ResSymL2Slot](sub_w * l2_slots)
	solo_sym.tags[0] = 0
	solo_sym.tags[1] = u64(union_rings)
	solo_sym.tags[2] = u64(sub_w)
	solo_sym.tags[3] = u64(res_l2)
	solo_sym.tags[4] = u64(l2_slots)
	mut solo_tracker := new_file_part_tracker(sub_w)
	solo_tracker.set_env(env)
	mut srs := &SoloRecheckShared{
		env:           unsafe { env }
		store:         solo_store
		rels:          solo_rels
		sym_cache:     solo_sym
		tracker:       solo_tracker
		cancel:        unsafe { cancel }
		skip_teardown: shared_state.skip_teardown
	}
	mut threads := []thread{cap: sub_w - 1}
	for w in 1 .. sub_w {
		threads << spawn run_solo_recheck_helper(w, srs)
	}
	mut owner := new_checker(env, solo_store, solo_rels, solo_sym, .fast, false, 0, cancel)
	owner.instantiation_cache = mem.new_swiss_map_u64[mem.TypeId](1024)
	owner.sig_inst_cache = mem.new_swiss_map_u64[mem.SignatureId](512)
	mem.ebr_enter_scope()
	solo_diags := owner.check_source_file_with_tracker(fidx, 0, solo_tracker)
	mem.ebr_exit_scope()
	solo_needs_recheck := owner.rules.needs_recheck
	solo_tracker.signal_all_done()
	for th in threads {
		th.wait()
	}
	ok := !solo_needs_recheck && (isnil(cancel) || !cancel.is_cancelled())
	if ok {
		shared_state.outcomes[fidx].diags = solo_diags
		if has_release {
			shared_state.mark_file_settled(fidx)
		}
	} else if !shared_state.skip_teardown {
		unsafe {
			solo_diags.free()
		}
	}
	if !shared_state.skip_teardown {
		owner.free()
		for i in 0 .. 5 {
			solo_rels[i].free()
		}
		solo_store.free()
		solo_sym.tags[0] = 0
		solo_sym.tags[1] = 0
		solo_sym.tags[2] = 0
		solo_sym.tags[3] = 0
		solo_sym.tags[4] = 0
		unsafe {
			mem.free_noscan(union_rings)
			mem.free_noscan(res_l2)
		}
		solo_sym.free()
		solo_tracker.free_extra_part_slots()
		solo_tracker.free()
		$if !gcboehm ? {
			unsafe {
				free(owner)
				free(solo_store)
				free(solo_sym)
				free(solo_tracker)
				free(srs)
			}
		}
	}
	return ok
}

fn run_fast_recheck_worker(rs &RecheckShared) u64 {
	mut mrs := unsafe { rs }
	mut rechecked := u64(0)
	mut iso_rels := [5]RelationCache{}
	mut iso := new_checker(mrs.env, unsafe { nil }, iso_rels, unsafe { nil }, .single_threaded,
		true, 0, mrs.cancel)
	for {
		if !isnil(mrs.cancel) && mrs.cancel.is_cancelled() {
			break
		}
		idx := int(mem.atomic_add_acq_rel_u64(&mrs.next_idx, 1) - 1)
		if idx >= mrs.indices.len {
			break
		}
		fidx := mrs.indices[idx]
		mrs.shared_s.outcomes[fidx].diags = iso.check_source_file(fidx)
		if mrs.has_release {
			mrs.shared_s.mark_file_settled(fidx)
		}
		rechecked++
	}
	if !mrs.skip_teardown {
		iso_st := iso.store
		iso.free()
		$if !gcboehm ? {
			unsafe {
				if !isnil(iso_st) {
					free(iso_st)
				}
				free(iso)
			}
		}
	}
	return rechecked
}

@[noinline]
fn run_fast_recheck_pass(env &ProgramEnv, cancel &mem.CancelToken, recheck_indices []int, mut shared_state FastWorkerShared, has_release bool, eff_workers int) u64 {
	if eff_workers > 1 && recheck_indices.len == 1 {
		fidx := recheck_indices[0]
		if fidx >= 0 && fidx < env.files.len && !isnil(env.files[fidx]) {
			sf := env.files[fidx]
			if sf.node_count >= 4096 && !sf.is_declaration_file && !should_skip_queue_file(env, sf) {
				sub_w := if eff_workers < 4 { eff_workers } else { 4 }
				if run_fast_recheck_solo_parallel(env, cancel, fidx, mut shared_state,
					has_release, sub_w) {
					return 1
				}
			}
		}
	}
	if eff_workers <= 1 || recheck_indices.len <= 1 {
		mut rechecked := u64(0)
		mut iso_rels := [5]RelationCache{}
		mut iso := new_checker(env, unsafe { nil }, iso_rels, unsafe { nil }, .single_threaded,
			true, 0, cancel)
		for fidx in recheck_indices {
			if !isnil(cancel) && cancel.is_cancelled() {
				break
			}
			shared_state.outcomes[fidx].diags = iso.check_source_file(fidx)
			if has_release {
				shared_state.mark_file_settled(fidx)
			}
			rechecked++
		}
		if !shared_state.skip_teardown {
			iso_st := iso.store
			iso.free()
			$if !gcboehm ? {
				unsafe {
					if !isnil(iso_st) {
						free(iso_st)
					}
					free(iso)
				}
			}
		}
		return rechecked
	}
	n_w := if recheck_indices.len < eff_workers { recheck_indices.len } else { eff_workers }
	mut rs := &RecheckShared{
		env:           unsafe { env }
		cancel:        unsafe { cancel }
		indices:       recheck_indices
		has_release:   has_release
		skip_teardown: shared_state.skip_teardown
		shared_s:      unsafe { &shared_state }
	}
	mut threads := []thread u64{cap: n_w - 1}
	for _ in 1 .. n_w {
		threads << spawn run_fast_recheck_worker(rs)
	}
	mut total := run_fast_recheck_worker(rs)
	for th in threads {
		total += th.wait()
	}
	if !shared_state.skip_teardown {
		$if !gcboehm ? {
			unsafe {
				free(rs)
			}
		}
	}
	return total
}

@[noinline]
fn collect_fast_check_diags(env &ProgramEnv, n int, mut shared_state FastWorkerShared) []diag.Diagnostic {
	mut total_diags := env.merge_diagnostics.len
	for i in 0 .. n {
		total_diags += shared_state.outcomes[i].diags.len
	}
	mut all_diags := []diag.Diagnostic{cap: total_diags}
	for d in env.merge_diagnostics {
		all_diags << d
	}
	for i in 0 .. n {
		for d in shared_state.outcomes[i].diags {
			all_diags << d
		}
		unsafe {
			shared_state.outcomes[i].diags.free()
		}
	}
	sort_diagnostics_deterministically(mut all_diags, env)
	return deduplicate_sorted_diagnostics(all_diags)
}

@[noinline]
fn emit_mem_trace_type_details(store &TypeStore) {
	mut kind_cnts := [24]int{}
	mut obj_inst_lazy := 0
	mut obj_inst_mat := 0
	mut obj_single_sig := 0
	mut obj_anon_other := 0
	mut obj_named := 0
	n_t := store.types.count()
	for ti := u32(1); ti < n_t; ti++ {
		td := store.types.get(ti)
		ki := int(td.kind)
		if ki >= 0 && ki < 24 {
			kind_cnts[ki]++
		}
		if td.kind == .object {
			if (td.object_flags & of_single_signature_type) != 0 {
				obj_single_sig++
			} else if (td.object_flags & of_instantiated) != 0 {
				if store.get_members_id(mem.TypeId(ti)) == 0 {
					obj_inst_lazy++
				} else {
					obj_inst_mat++
				}
			} else if td.symbol != nil_global_symbol_id {
				obj_named++
			} else {
				obj_anon_other++
			}
		}
	}
	eprintln('  type_kinds: obj=${kind_cnts[3]}(single=${obj_single_sig},ilazy=${obj_inst_lazy},imat=${obj_inst_mat},anon=${obj_anon_other},named=${obj_named}) ref=${kind_cnts[4]} iface=${kind_cnts[5]} tup=${kind_cnts[6]} map=${kind_cnts[7]} tp=${kind_cnts[10]} uni=${kind_cnts[11]} isect=${kind_cnts[12]} idx=${kind_cnts[13]} ixacc=${kind_cnts[14]} cond=${kind_cnts[15]} subst=${kind_cnts[16]} tpl=${kind_cnts[17]} lit=${kind_cnts[1]}')
	mut anon_fresh := 0
	mut anon_node := 0
	mut anon_p0 := 0
	mut anon_p1 := 0
	mut anon_p2_4 := 0
	mut anon_p5p := 0
	mut anon_c1p := 0
	mut anon_ix := 0
	mut single_inst := 0
	mut anon_mids := map[u32]bool{}
	for ti := u32(1); ti < n_t; ti++ {
		td := store.types.get(ti)
		if td.kind == .object {
			if (td.object_flags & of_single_signature_type) != 0 {
				if (td.object_flags & of_instantiated) != 0 {
					single_inst++
				}
			} else if (td.object_flags & of_instantiated) == 0
				&& td.symbol == nil_global_symbol_id {
				if (td.object_flags & of_fresh_literal) != 0 {
					anon_fresh++
				}
				if (td.object_flags & of_from_type_node) != 0 {
					anon_node++
				}
				mid := store.get_members_id(mem.TypeId(ti))
				if mid != 0 {
					anon_mids[mid] = true
					rm := store.members.get(mid)
					if rm.indices_len > 0 {
						anon_ix++
					} else if rm.call_sigs_len > 0 || rm.ctor_sigs_len > 0 {
						anon_c1p++
					} else if rm.props_len == 0 {
						anon_p0++
					} else if rm.props_len == 1 {
						anon_p1++
					} else if rm.props_len <= 4 {
						anon_p2_4++
					} else {
						anon_p5p++
					}
				}
			}
		}
	}
	mut sig_lazy := 0
	mut sig_inst := 0
	mut dual_fn_sig := 0
	mut fn_sig_lo := 0
	mut fn_sig_hi := 0
	fn_sig_lim := store.fn_types_by_sig.committed_items
	n_s := store.signatures.count()
	for si := u32(1); si < n_s; si++ {
		sd := store.signatures.get(mem.SignatureId(si))
		if sd.is_lazy_shell() {
			sig_lazy++
		}
		if sd.target != mem.nil_signature_id {
			sig_inst++
		}
		if u64(si) < fn_sig_lim {
			w := unsafe { store.fn_types_by_sig.base[si] }
			if w != 0 {
				is_hi := (w & fn_sig_inst_bit) != 0
				mut lo := !is_hi
				mut hi := is_hi
				opp_flags := if is_hi { of_anonymous } else { of_anonymous | of_instantiated }
				opp_key := (u64(si) << 32) | u64(opp_flags)
				if store.shared {
					if !isnil(store.shared_fn_type_by_sig) {
						if _ := store.shared_fn_type_by_sig.get(opp_key) {
							lo = true
							hi = true
						}
					}
				} else if _ := store.fn_type_by_sig.get(opp_key) {
					lo = true
					hi = true
				}
				if lo {
					fn_sig_lo++
				}
				if hi {
					fn_sig_hi++
				}
				if lo && hi {
					dual_fn_sig++
				}
			}
		}
	}
	mut map_kinds := [6]int{}
	n_m := store.mappers.count()
	for mi := u32(1); mi < n_m; mi++ {
		mk := int(store.mappers.get(mi).kind())
		if mk >= 0 && mk < 6 {
			map_kinds[mk]++
		}
	}
	eprintln('  anon_detail: uniq_mids=${anon_mids.len} fresh=${anon_fresh} node=${anon_node} p0=${anon_p0} p1=${anon_p1} p2_4=${anon_p2_4} p5+=${anon_p5p} calls=${anon_c1p} ix=${anon_ix} | single_inst=${single_inst} | sig_lazy=${sig_lazy} sig_with_tgt=${sig_inst} dual_fn_sig=${dual_fn_sig}(lo=${fn_sig_lo},hi=${fn_sig_hi}) | mappers: smp=${map_kinds[0]} arr=${map_kinds[1]} mrg=${map_kinds[2]} fn=${map_kinds[3]}')
	anon_mids.clear()
}

@[noinline]
fn emit_mem_trace_slab_and_caches(store &TypeStore, rels [5]RelationCache, shared_state &FastWorkerShared) {
	eprintln('  signatures: cnt=${store.signatures.count()} allocMB=${f64(store.signatures.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(SignatureData)}B)')
	eprintln('  members:    cnt=${store.members.count()} allocMB=${f64(store.members.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(ResolvedMembers)}B)')
	eprintln('  props:      cnt=${store.props.count()} allocMB=${f64(store.props.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(PropertyInfo)}B)')
	eprintln('  sig_params: cnt=${store.sig_params.count()} allocMB=${f64(store.sig_params.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(SignatureParam)}B)')
	eprintln('  type_lists: cnt=${store.type_lists.count()} allocMB=${f64(store.type_lists.alloc_bytes()) / 1048576.0:.2f} sig_lists=${f64(store.sig_lists.alloc_bytes()) / 1048576.0:.2f}')
	eprintln('  tuple_elem: cnt=${store.tuple_elems.count()} allocMB=${f64(store.tuple_elems.alloc_bytes()) / 1048576.0:.2f} indices=${f64(store.indices.alloc_bytes()) / 1048576.0:.2f}')
	eprintln('  mappers:    cnt=${store.mappers.count()} pairs=${store.mapper_pairs.count()} allocMB=${f64(store.mappers.alloc_bytes() + store.mapper_pairs.alloc_bytes()) / 1048576.0:.2f}')
	eprintln('  side_slabs: mem_ids=${f64(store.members_ids.alloc_bytes()) / 1048576.0:.2f} plain=${f64(store.rm_plain_layouts.alloc_bytes() + store.plain_bit_words.alloc_bytes()) / 1048576.0:.2f} lazy=${f64(store.lazy_members.alloc_bytes() + store.lazy_members_ids.alloc_bytes() + store.lazy_prop_types.alloc_bytes()) / 1048576.0:.2f} fn_sig=${f64(store.fn_types_by_sig.alloc_bytes()) / 1048576.0:.2f} tp_bits=${f64(store.tp_var_bits.alloc_bytes() + store.sig_tp_var_bits.alloc_bytes() + store.has_this_type_bits.alloc_bytes()) / 1048576.0:.2f}')
	slabs_bytes := store.types.alloc_bytes() + store.signatures.alloc_bytes() + store.members.alloc_bytes() + store.props.alloc_bytes() + store.sig_params.alloc_bytes() + store.type_lists.alloc_bytes() + store.sig_lists.alloc_bytes() + store.tuple_elems.alloc_bytes() + store.indices.alloc_bytes() + store.mappers.alloc_bytes() + store.mapper_pairs.alloc_bytes() + store.alias_insts.alloc_bytes() + store.prop_extras.alloc_bytes() + store.prop_map_bufs.alloc_bytes() + store.sig_predicates.alloc_bytes() + store.members_ids.alloc_bytes() + store.rm_plain_layouts.alloc_bytes() + store.plain_bit_words.alloc_bytes() + store.lazy_members.alloc_bytes() + store.lazy_members_ids.alloc_bytes() + store.lazy_prop_types.alloc_bytes() + store.fn_types_by_sig.alloc_bytes() + store.tp_var_bits.alloc_bytes() + store.sig_tp_var_bits.alloc_bytes() + store.has_this_type_bits.alloc_bytes()
	eprintln('  ALL_SLABS_MB=${f64(slabs_bytes) / 1048576.0:.2f} prop_map_bufs_cnt=${store.prop_map_bufs.count()} alias_inst=${store.alias_insts.count()}')
	fast_caches_bytes := store.shared_single_tr_cache.alloc_bytes() + store.shared_pair_tr_cache.alloc_bytes() + store.shared_members_cache_bytes() + store.shared_inst_cache.alloc_bytes() + store.shared_sig_inst_cache.alloc_bytes() + store.fast_pair_union_cache_bytes() + store.fast_pair_isect_cache_bytes() + store.fast_simple_mapper.alloc_bytes() + store.fast_merged_mapper.alloc_bytes() + store.fast_array_mapper.alloc_bytes() + store.shared_resolved_sym_cache.alloc_bytes() + store.shared_dts_node_types_bytes()
	mut rel_bytes := u64(0)
	for ri in 0 .. 5 {
		if !isnil(rels[ri].shared_map) {
			rel_bytes += rels[ri].shared_map.alloc_bytes()
		}
		if !isnil(rels[ri].overflow_map) {
			rel_bytes += rels[ri].overflow_map.alloc_bytes()
		}
	}
	eprintln('  fast_pair_caches_MB=${f64(fast_caches_bytes) / 1048576.0:.2f} (inst=${store.shared_inst_cache.count()} sig_inst=${store.shared_sig_inst_cache.count()} rsym=${store.shared_resolved_sym_cache.count()} dts=${store.shared_dts_node_types_count()}) rel_caches_MB=${f64(rel_bytes) / 1048576.0:.2f}')
	eprintln('  shared_sets: type_ref=${store.shared_type_ref_set.count()} members=${store.shared_members_set.count()} union=${store.shared_union_set.count()} isect=${store.shared_intersection_set.count()} tuple=${store.shared_tuple_set.count()} alias=${store.shared_alias_inst_set.count()} mapped=${store.shared_mapped_set.count()} cond=${store.shared_cond_set.count()}')
	fn_cnt := if !isnil(store.shared_fn_type_by_sig) {
		store.shared_fn_type_by_sig.count()
	} else {
		0
	}
	eprintln('  shared_maps: ix=${store.shared_indexed_access.count()} fsmp=${store.fast_simple_mapper.count()} fmrg=${store.fast_merged_mapper.count()} evmap=${store.shared_evaluated_mapped.count()} fn=${fn_cnt}')
	eprintln('  worker_entries: sym_links=${shared_state.w_sym_links} inst=${shared_state.w_inst_cache} sig_inst=${shared_state.w_sig_cache} prop=${shared_state.w_prop_cache} node_types=${shared_state.w_node_types} node_checks=${shared_state.w_node_checks} flow=${shared_state.w_flow_caches} other=${shared_state.w_other_caches}')
}

@[noinline]
fn emit_mem_trace_env_stats(env &ProgramEnv, store &TypeStore, sym_cache &SharedSymbolCache) {
	mut decl_arena_bytes := u64(0)
	for dc in env.decl_arena.chunks {
		decl_arena_bytes += u64(dc.cap) * u64(sizeof(SymbolDecl))
	}
	mut text_bytes := u64(0)
	for fi in 0 .. env.files.len {
		text_bytes += u64(env.files[fi].text.len)
	}
	env_syms_bytes := u64(env.symbols.cap) * u64(sizeof(CompactGlobalSymbol))
	l2g_bytes := u64(env.local_to_global_cap) * 4
	ce_bytes := env.child_edges.alloc_bytes()
	sc_bytes := u64(sym_cache.len) * 8
	eprintln('  ProgramEnv: syms_MB=${f64(env_syms_bytes) / 1048576.0:.2f} l2g_MB=${f64(l2g_bytes) / 1048576.0:.2f} decls_MB=${f64(decl_arena_bytes) / 1048576.0:.2f} edges_MB=${f64(ce_bytes) / 1048576.0:.2f} mem_map=${env.member_map.count()} exp_map=${env.export_map.count()} sym_cache_MB=${f64(sc_bytes) / 1048576.0:.2f} text_MB=${f64(text_bytes) / 1048576.0:.2f}')
	eprintln('  inst_cnt=${store.instantiation_count}')
}

@[noinline]
fn emit_fast_check_mem_trace(env &ProgramEnv, store &TypeStore, rels [5]RelationCache, sym_cache &SharedSymbolCache, shared_state &FastWorkerShared, eff_workers int, rss_pre f64) {
	rss_peak := trace_proc_rss_mb()
	eprintln('[MEM_TRACE] files=${env.files.len} syms=${env.symbols.len} workers=${eff_workers} rss_pre=${rss_pre:.1f}MB rss_peak=${rss_peak:.1f}MB delta_check=${rss_peak - rss_pre:.1f}MB')
	eprintln('  types:      cnt=${store.types.count()} allocMB=${f64(store.types.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(TypeData)}B)')
	eprintln('  type_extras: cnt=${store.type_extras.count()} allocMB=${f64(store.type_extras.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(TypeExtra)}B)')
	emit_mem_trace_type_details(store)
	emit_mem_trace_slab_and_caches(store, rels, shared_state)
	emit_mem_trace_env_stats(env, store, sym_cache)
	if !isnil(shared_state.scc_plan) {
		p := shared_state.scc_plan
		rel_tot := mem.atomic_load_acq_u64(&p.released_count)
		rel_nl := mem.atomic_load_acq_u64(&p.released_non_leaf)
		eprintln('  [TARJAN_SCC_MID] sccs=${p.scc_count} pinned=${p.pinned_scc_count} eligible=${p.eligible_file_count} released_total=${rel_tot} released_non_leaf=${rel_nl}')
	}
}

@[noinline]
fn run_stolen_work(mut c Checker, mut w StolenWork, mut s FastWorkerShared, worker_id int) {
	mem.atomic_fetch_add_rlx_u64(&s.parts_helped, 1)
	mem.ebr_enter_scope()
	mut prof_sw_t0 := u64(0)
	$if kestrel_prof ? {
		prof_sw_t0 = prof_now_ns()
	}
	_ = prof_sw_t0
	match w.kind {
		.stmts {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_stmts_ok++
				}
			}
			c.check_source_file_stolen(w.stmt_job.file_idx, mut w.stmt_job.slot, s.tracker)
		}
		.class_members {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_class_ok++
				}
			}
			c.check_class_members_stolen(mut w.class_job, s.tracker)
		}
		.block_stmts {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_block_ok++
				}
			}
			c.check_block_stmts_stolen(mut w.block_job, s.tracker)
		}
		.deferred_items {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_deferred_ok++
				}
			}
			c.check_deferred_nodes_stolen(mut w.deferred_job, s.tracker)
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(worker_id) {
			pw.stolen_work_ns += prof_now_ns() - prof_sw_t0
		}
	}
	mem.ebr_exit_scope()
}

@[noinline]
fn run_stolen_byte_part(mut c Checker, part StolenPart, mut s FastWorkerShared, worker_id int) {
	mem.atomic_fetch_add_rlx_u64(&s.parts_helped, 1)
	mem.ebr_enter_scope()
	mut prof_sw_t0 := u64(0)
	$if kestrel_prof ? {
		prof_sw_t0 = prof_now_ns()
		if mut pw := prof_worker(worker_id) {
			pw.steal_byte_ok++
		}
	}
	_ = prof_sw_t0
	c.check_source_file_stolen_part(part, s.tracker)
	$if kestrel_prof ? {
		if mut pw := prof_worker(worker_id) {
			pw.stolen_work_ns += prof_now_ns() - prof_sw_t0
		}
	}
	mem.ebr_exit_scope()
}

@[noinline]
fn fast_worker_init_checker(mut s FastWorkerShared, worker_id int, many_workers bool) &Checker {
	// `union_rings_ptr` and `res_sym_l2_ptr` are freshly allocated via `C.calloc`
	// (`mem.alloc_noscan_array`) per run, so OS demand-zeroing already guarantees
	// zeroed pages without touching every cache page upfront.
	mut c := new_checker(s.env, s.store, s.rels, s.sym_cache, .fast, false, worker_id,
		s.cancel)
	if s.env.files.len >= 1500 && !many_workers {
		c.instantiation_cache = mem.new_swiss_map_u64[mem.TypeId](4096)
		c.sig_inst_cache = mem.new_swiss_map_u64[mem.SignatureId](2048)
	} else if s.env.symbols.len > 400_000 {
		c.instantiation_cache = mem.new_swiss_map_u64[mem.TypeId](4096)
		c.sig_inst_cache = mem.new_swiss_map_u64[mem.SignatureId](512)
	} else {
		c.instantiation_cache = mem.new_swiss_map_u64[mem.TypeId](1024)
		c.sig_inst_cache = mem.new_swiss_map_u64[mem.SignatureId](512)
	}
	return c
}

@[noinline]
fn fast_worker_free_checker(mut s FastWorkerShared, c &Checker, worker_id int) {
	mut mc := unsafe { c }
	if !isnil(s.sym_cache) && s.sym_cache.tags[0] != 0 {
		mut fptr := unsafe { &FactsInWork(voidptr(s.sym_cache.tags[0])) }
		fptr.leave(u64(worker_id + 1) << 40)
	}
	if s.trace_mem {
		mem.atomic_fetch_add_rlx_u64(&s.w_sym_links, u64(mc.symbol_links.count()))
		mem.atomic_fetch_add_rlx_u64(&s.w_inst_cache, u64(mc.instantiation_cache.count()))
		mem.atomic_fetch_add_rlx_u64(&s.w_sig_cache, u64(mc.sig_inst_cache.count()))
		mem.atomic_fetch_add_rlx_u64(&s.w_prop_cache, u64(mc.object_prop_cache.count()))
		mem.atomic_fetch_add_rlx_u64(&s.w_node_types, u64(mc.fast_node_types.count()))
		mem.atomic_fetch_add_rlx_u64(&s.w_node_checks, u64(mc.node_checks.count()))
		mem.atomic_fetch_add_rlx_u64(&s.w_flow_caches, u64(mc.flow_ref_cache.count() + mc.flow_assign_cache.count() + mc.flow_state_entries.len))
		mem.atomic_fetch_add_rlx_u64(&s.w_other_caches, u64(mc.resolved_call_sigs.count() + mc.expanded_alias_cache.count() + mc.base_constraint_cache.count() + mc.evaluated_mapped_types.count() + mc.has_tp_cache.count() + mc.outer_tp_cache.count() + mc.object_has_tp_cache.count() + mc.object_free_tp_cache.count()))
	}
	if !s.skip_teardown {
		mc.free()
		$if !gcboehm ? {
			unsafe {
				free(mc)
			}
		}
	}
}

@[noinline]
fn fast_worker_check_file(mut c Checker, fidx int, worker_id int, tr &FilePartTracker) []diag.Diagnostic {
	return c.check_source_file_with_tracker(fidx, worker_id, tr)
}

@[noinline]
fn fast_worker_reclaim_retired(mut s FastWorkerShared) {
	s.store.reclaim_retired()
	s.sym_cache.reclaim_retired()
}

fn fast_worker_loop(worker_id int, mut s FastWorkerShared) {
	many_workers := !isnil(s.sym_cache) && s.sym_cache.tags[2] >= 6
	mut c := fast_worker_init_checker(mut s, worker_id, many_workers)
	defer {
		fast_worker_free_checker(mut s, c, worker_id)
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(worker_id) {
			pw.worker_start_ns = prof_now_ns()
		}
	}
	mut batch := [4]int{}
	mut seen_pub_seq := u64(0)
	mut worker_batches := u64(0)
	for {
		if !isnil(s.cancel) && s.cancel.is_cancelled() {
			break
		}
		if !isnil(s.tracker) && s.queue.threads >= 2 {
			max_c := mem.atomic_load_rlx_u64(&s.tracker.active_max_cost_atomic)
			if max_c >= 16384 {
				rem_q := mem.atomic_load_acq_u64(&s.queue.left_weight_atomic)
				if (max_c >> 4) * s.queue.threads * 3 > rem_q {
					top_w := s.queue.top_ready_weight()
					if mut ljob := s.tracker.try_steal_long_part(rem_q, top_w, s.queue.threads) {
						run_stolen_work(mut c, mut ljob, mut s, worker_id)
						continue
					}
					if mem.atomic_load_acq_u64(&s.tracker.active_byte_jobs) > 0 {
						if part := s.tracker.steal_part(4096) {
							run_stolen_byte_part(mut c, part, mut s, worker_id)
							continue
						}
					}
				}
			}
		}
		n_batch := s.queue.next_batch(mut batch)
		if n_batch > 0 {
			mut done_cnt := 0
			mem.ebr_enter_scope()
			for bi in 0 .. n_batch {
				if !isnil(s.cancel) && s.cancel.is_cancelled() {
					break
				}
				fidx := batch[bi]
				if s.has_release {
					mem.atomic_fetch_add_rlx_u64(unsafe { s.in_flight + fidx }, 1)
				}
				tr := if s.queue.threads > 1 { s.tracker } else { unsafe { &FilePartTracker(nil) } }
				mut prof_f_t0 := u64(0)
				$if kestrel_prof ? {
					prof_f_t0 = prof_now_ns()
				}
				diags := fast_worker_check_file(mut c, fidx, worker_id, tr)
				$if kestrel_prof ? {
					if mut pw := prof_worker(worker_id) {
						fdt := prof_now_ns() - prof_f_t0
						pw.worker_files_checked++
						pw.worker_files_ns += fdt
						if fdt > pw.top_file_ns {
							pw.top_file_ns = fdt
							pw.top_file_idx = fidx
						}
					}
				}
				_ = prof_f_t0
				s.outcomes[fidx] = FastFileOutcome{
					diags:         diags
					needs_recheck: c.rules.needs_recheck
				}
				if s.has_release {
					if mem.atomic_sub_acq_rel_u64(unsafe { s.in_flight + fidx }, 1) == 0 {
						s.release_after_file_settled(fidx)
					}
				}
				done_cnt++
			}
			mem.ebr_exit_scope()
			if done_cnt > 0 {
				s.queue.done_batch(&batch[0], done_cnt)
				bd := mem.atomic_add_acq_rel_u64(&s.batches_done, 1)
				reclaim_mask := if many_workers { u64(31) } else { u64(63) }
				if (bd & reclaim_mask) == 0 {
					fast_worker_reclaim_retired(mut s)
				}
			}
			if many_workers {
				worker_batches++
				c.prune_caches_many_workers_gen(worker_batches)
			} else {
				c.prune_caches(false)
			}
		} else if !isnil(s.tracker) && s.queue.threads > 1 {
			if mut wjob := s.tracker.try_steal_best() {
				run_stolen_work(mut c, mut wjob, mut s, worker_id)
			} else if part := s.tracker.steal_part(byte_part_steal_min_bytes) {
				run_stolen_byte_part(mut c, part, mut s, worker_id)
			} else {
				$if kestrel_prof ? {
					if mut pw := prof_worker(worker_id) {
						pw.steal_misses++
					}
				}
				should_cont, next_seq := s.tracker.park_or_exit_worker(seen_pub_seq, s.cancel, worker_id)
				seen_pub_seq = next_seq
				if !should_cont {
					break
				}
			}
		} else {
			break
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(worker_id) {
			pw.worker_end_ns = prof_now_ns()
		}
	}
}

@[noinline]
fn (mut c Checker) prune_caches(single_threaded bool) {
	if single_threaded {
		if c.fast_node_types.count() > 131072 {
			c.fast_node_types.clear()
			c.fast_node_types.shrink_to_fit()
		}
		if c.node_types.len > 131072 {
			unsafe {
				c.node_types.free()
			}
			c.node_types = map[u64]mem.TypeId{}
		}
		c.shrink_scratch_pools()
		return
	}
	if c.fast_node_types.count() > 32768 {
		c.fast_node_types.clear()
		c.fast_node_types.shrink_to_fit()
	}
	if c.symbol_links.count() > 32768 {
		c.symbol_links.clear()
		c.symbol_links.shrink_to_fit()
	}
	if c.instantiation_cache.count() > 32768 {
		c.instantiation_cache.clear()
		c.instantiation_cache.shrink_to_fit()
	}
	if c.sig_inst_cache.count() > 16384 {
		c.sig_inst_cache.clear()
		c.sig_inst_cache.shrink_to_fit()
	}
	if c.flow_ref_cache.count() > 8192 {
		c.flow_ref_cache.free()
	}
	if c.flow_assign_cache.count() > 8192 {
		c.flow_assign_cache.free()
	}
	if c.resolved_call_sigs.count() > 8192 {
		c.resolved_call_sigs.free()
	}
	if c.node_checks.count() > 8192 {
		c.node_checks.free()
	}
	if c.base_rel_miss_cache.count() > 16384 {
		c.base_rel_miss_cache.clear()
		c.base_rel_miss_cache.shrink_to_fit()
	}
	if c.sig_rel_cache.count() > 16384 {
		c.sig_rel_cache.clear()
		c.sig_rel_cache.shrink_to_fit()
	}
	if c.object_prop_cache.count() > 16384 {
		c.object_prop_cache.clear()
		c.object_prop_cache.shrink_to_fit()
	}
	if c.expanded_alias_cache.count() > 16384 {
		c.expanded_alias_cache.clear()
		c.expanded_alias_cache.shrink_to_fit()
	}
	if c.evaluated_mapped_types.count() > 16384 {
		c.evaluated_mapped_types.clear()
		c.evaluated_mapped_types.shrink_to_fit()
	}
	if c.base_constraint_cache.count() > 16384 {
		c.base_constraint_cache.clear()
		c.base_constraint_cache.shrink_to_fit()
	}
	if c.object_has_tp_cache.count() > 16384 {
		c.object_has_tp_cache.clear()
		c.object_has_tp_cache.shrink_to_fit()
	}
	if c.object_free_tp_cache.count() > 16384 {
		c.object_free_tp_cache.clear()
		c.object_free_tp_cache.shrink_to_fit()
	}
	if c.alias_targets.count() > 16384 {
		c.alias_targets.clear()
		c.alias_targets.shrink_to_fit()
	}
	if c.this_types.count() > 16384 {
		c.this_types.clear()
		c.this_types.shrink_to_fit()
	}
	if c.type_variances.count() > 16384 {
		c.type_variances.clear()
		c.type_variances.shrink_to_fit()
	}
	if c.heritage_expr_types.count() > 4096 {
		c.heritage_expr_types.free()
	}
	if c.heritage_clause_types.count() > 4096 {
		c.heritage_clause_types.free()
	}
	if c.index_type_l1.count() > 16384 {
		c.index_type_l1.clear()
		c.index_type_l1.shrink_to_fit()
	}
	if c.indexed_access_l1.count() > 16384 {
		c.indexed_access_l1.clear()
		c.indexed_access_l1.shrink_to_fit()
	}
	if c.optional_types.count() > 8192 {
		c.optional_types.free()
	}
	if c.outer_tp_cache.count() > 16384 {
		c.outer_tp_cache.clear()
		c.outer_tp_cache.shrink_to_fit()
	}
	if c.has_tp_cache.count() > 16384 {
		c.has_tp_cache.clear()
		c.has_tp_cache.shrink_to_fit()
	}
	if c.retried_incomplete_members.count() > 4096 {
		c.retried_incomplete_members.free()
	}
	if c.no_empty_single_base.count() > 8192 {
		c.no_empty_single_base.free()
	}
	if c.jsx_ns_cache.count() > 4096 {
		c.jsx_ns_cache.free()
	}
	if c.jsx_merged_props.count() > 4096 {
		c.jsx_merged_props.free()
	}
	if c.jsx_intrinsic_cache.count() > 4096 {
		c.jsx_intrinsic_cache.free()
	}
	if c.jsx_comp_props_cache.count() > 4096 {
		c.jsx_comp_props_cache.free()
	}
	if c.jsx_attr_prop_cache.count() > 4096 {
		c.jsx_attr_prop_cache.free()
	}
	if c.jsx_member_types.count() > 4096 {
		c.jsx_member_types.free()
	}
	if c.cyclic_return_hit.count() > 4096 {
		c.cyclic_return_hit.free()
	}
	if c.cyclic_fn_expr_hit.count() > 4096 {
		c.cyclic_fn_expr_hit.free()
	}
	if c.flow_state_entries.len > 8192 {
		c.flow_state_map.free()
		unsafe {
			c.flow_state_entries.free()
		}
		c.flow_state_entries = []FlowStateCacheEntry{}
	}
	if c.lazy_props.len > 8192 {
		c.lazy_prop_map.free()
		unsafe {
			c.lazy_props.free()
		}
		c.lazy_props = []PropertyInfo{}
	}
	if c.tag_memo_entries.len > 8192 {
		c.tag_memo_map.free()
		unsafe {
			c.tag_memo_entries.free()
		}
		c.tag_memo_entries = []TagMemoEntry{}
	}
	c.shrink_scratch_pools()
}

fn (mut c Checker) prune_caches_many_workers() {
	c.prune_caches_many_workers_gen(0)
}

@[noinline]
fn (mut c Checker) prune_caches_many_workers_gen(batch_num u64) {
	// 2-generation rolling eviction: enforce strict per-batch spike caps every batch,
	// and tighten warm worker caches every 8 batches (~32 files) with backing release
	// so multi-worker memory never stays pinned at transient file peaks.
	gen_roll := (batch_num & 7) == 0
	if c.fast_node_types.count() > if gen_roll { 6144 } else { 12288 } {
		c.fast_node_types.clear()
		c.fast_node_types.shrink_to_fit()
	}
	if c.symbol_links.count() > if gen_roll { 6144 } else { 12288 } {
		c.symbol_links.clear()
		c.symbol_links.shrink_to_fit()
	}
	if c.instantiation_cache.count() > if gen_roll { 8192 } else { 16384 } {
		c.instantiation_cache.clear()
		c.instantiation_cache.shrink_to_fit()
	}
	if c.sig_inst_cache.count() > if gen_roll { 4096 } else { 8192 } {
		c.sig_inst_cache.clear()
		c.sig_inst_cache.shrink_to_fit()
	}
	if c.flow_ref_cache.count() > 4096 {
		c.flow_ref_cache.free()
	}
	if c.flow_assign_cache.count() > 4096 {
		c.flow_assign_cache.free()
	}
	if c.resolved_call_sigs.count() > 4096 {
		c.resolved_call_sigs.free()
	}
	if c.node_checks.count() > 4096 {
		c.node_checks.free()
	}
	warm_cap := if gen_roll { 3072 } else { 6144 }
	if c.base_rel_miss_cache.count() > warm_cap {
		c.base_rel_miss_cache.clear()
		c.base_rel_miss_cache.shrink_to_fit()
	}
	if c.sig_rel_cache.count() > warm_cap {
		c.sig_rel_cache.clear()
		c.sig_rel_cache.shrink_to_fit()
	}
	if c.object_prop_cache.count() > warm_cap {
		c.object_prop_cache.clear()
		c.object_prop_cache.shrink_to_fit()
	}
	if c.expanded_alias_cache.count() > warm_cap {
		c.expanded_alias_cache.clear()
		c.expanded_alias_cache.shrink_to_fit()
	}
	if c.evaluated_mapped_types.count() > warm_cap {
		c.evaluated_mapped_types.clear()
		c.evaluated_mapped_types.shrink_to_fit()
	}
	if c.base_constraint_cache.count() > warm_cap {
		c.base_constraint_cache.clear()
		c.base_constraint_cache.shrink_to_fit()
	}
	if c.object_has_tp_cache.count() > warm_cap {
		c.object_has_tp_cache.clear()
		c.object_has_tp_cache.shrink_to_fit()
	}
	if c.object_free_tp_cache.count() > warm_cap {
		c.object_free_tp_cache.clear()
		c.object_free_tp_cache.shrink_to_fit()
	}
	if c.alias_targets.count() > warm_cap {
		c.alias_targets.clear()
		c.alias_targets.shrink_to_fit()
	}
	if c.this_types.count() > warm_cap {
		c.this_types.clear()
		c.this_types.shrink_to_fit()
	}
	if c.type_variances.count() > warm_cap {
		c.type_variances.clear()
		c.type_variances.shrink_to_fit()
	}
	if c.heritage_expr_types.count() > 2048 {
		c.heritage_expr_types.free()
	}
	if c.heritage_clause_types.count() > 2048 {
		c.heritage_clause_types.free()
	}
	if c.index_type_l1.count() > 4096 {
		c.index_type_l1.clear()
		c.index_type_l1.shrink_to_fit()
	}
	if c.indexed_access_l1.count() > 4096 {
		c.indexed_access_l1.clear()
		c.indexed_access_l1.shrink_to_fit()
	}
	if c.optional_types.count() > 4096 {
		c.optional_types.free()
	}
	if c.outer_tp_cache.count() > warm_cap {
		c.outer_tp_cache.clear()
		c.outer_tp_cache.shrink_to_fit()
	}
	if c.has_tp_cache.count() > warm_cap {
		c.has_tp_cache.clear()
		c.has_tp_cache.shrink_to_fit()
	}
	if c.retried_incomplete_members.count() > 2048 {
		c.retried_incomplete_members.free()
	}
	if c.no_empty_single_base.count() > 4096 {
		c.no_empty_single_base.free()
	}
	if c.jsx_ns_cache.count() > 2048 {
		c.jsx_ns_cache.free()
	}
	if c.jsx_merged_props.count() > 2048 {
		c.jsx_merged_props.free()
	}
	if c.jsx_intrinsic_cache.count() > 2048 {
		c.jsx_intrinsic_cache.free()
	}
	if c.jsx_comp_props_cache.count() > 2048 {
		c.jsx_comp_props_cache.free()
	}
	if c.jsx_attr_prop_cache.count() > 2048 {
		c.jsx_attr_prop_cache.free()
	}
	if c.jsx_member_types.count() > 2048 {
		c.jsx_member_types.free()
	}
	if c.cyclic_return_hit.count() > 2048 {
		c.cyclic_return_hit.free()
	}
	if c.cyclic_fn_expr_hit.count() > 2048 {
		c.cyclic_fn_expr_hit.free()
	}
	slice_cap := if gen_roll { 2048 } else { 4096 }
	if c.flow_state_entries.len > slice_cap {
		c.flow_state_map.free()
		unsafe {
			c.flow_state_entries.free()
		}
		c.flow_state_entries = []FlowStateCacheEntry{}
	}
	if c.lazy_props.len > slice_cap {
		c.lazy_prop_map.free()
		unsafe {
			c.lazy_props.free()
		}
		c.lazy_props = []PropertyInfo{}
	}
	if c.tag_memo_entries.len > slice_cap {
		c.tag_memo_map.free()
		unsafe {
			c.tag_memo_entries.free()
		}
		c.tag_memo_entries = []TagMemoEntry{}
	}
	c.shrink_scratch_pools()
}
