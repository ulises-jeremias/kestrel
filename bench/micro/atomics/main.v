module main

import bench.micro.core
import sync.stdatomic
import time

const ops_total = 2_000_000
const table_cap = 1 << 17 // 131,072 slots

fn bench_raw_atomic(threads int) (f64, u64) {
	mut tbl := core.new_raw_atomic_slots(table_cap)
	// Pre-populate 16k keys
	for i in u32(1) .. u32(16385) {
		tbl.insert_or_get(i, i * 3)
	}
	per_thread := ops_total / threads
	sw := time.new_stopwatch()
	mut handles := []thread u64{}
	for t in 0 .. threads {
		tid := u32(t + 1)
		handles << spawn fn [mut tbl, tid, per_thread] () u64 {
			mut sum := u64(0)
			for i in 0 .. per_thread {
				if (i & 7) == 0 {
					key := u32(1 + ((i + int(tid) * 7919) & 0x7fff))
					sum += u64(tbl.insert_or_get(key, key * 3))
				} else {
					key := u32(1 + ((i + int(tid) * 101) & 0x3fff))
					sum += u64(tbl.lookup(key))
				}
			}
			return sum
		}()
	}
	mut total := u64(0)
	for h in handles {
		total += h.wait()
	}
	ms := f64(sw.elapsed().microseconds()) / 1000.0
	tbl.free()
	return ms, total
}

fn bench_atomic_val(threads int) (f64, u64) {
	mut tbl := core.new_atomic_val_slots(table_cap)
	for i in u32(1) .. u32(16385) {
		tbl.insert_or_get(i, i * 3)
	}
	per_thread := ops_total / threads
	sw := time.new_stopwatch()
	mut handles := []thread u64{}
	for t in 0 .. threads {
		tid := u32(t + 1)
		handles << spawn fn [mut tbl, tid, per_thread] () u64 {
			mut sum := u64(0)
			for i in 0 .. per_thread {
				if (i & 7) == 0 {
					key := u32(1 + ((i + int(tid) * 7919) & 0x7fff))
					sum += u64(tbl.insert_or_get(key, key * 3))
				} else {
					key := u32(1 + ((i + int(tid) * 101) & 0x3fff))
					sum += u64(tbl.insert_or_get(key, key * 3))
				}
			}
			return sum
		}()
	}
	mut total := u64(0)
	for h in handles {
		total += h.wait()
	}
	ms := f64(sw.elapsed().microseconds()) / 1000.0
	return ms, total
}

fn bench_sharded_mutex(threads int) (f64, u64) {
	mut tbl := core.new_sharded_mutex_map(512)
	for i in u32(1) .. u32(16385) {
		tbl.insert_or_get(i, i * 3)
	}
	per_thread := ops_total / threads
	sw := time.new_stopwatch()
	mut handles := []thread u64{}
	for t in 0 .. threads {
		tid := u32(t + 1)
		handles << spawn fn [mut tbl, tid, per_thread] () u64 {
			mut sum := u64(0)
			for i in 0 .. per_thread {
				if (i & 7) == 0 {
					key := u32(1 + ((i + int(tid) * 7919) & 0x7fff))
					sum += u64(tbl.insert_or_get(key, key * 3))
				} else {
					key := u32(1 + ((i + int(tid) * 101) & 0x3fff))
					sum += u64(tbl.lookup(key))
				}
			}
			return sum
		}()
	}
	mut total := u64(0)
	for h in handles {
		total += h.wait()
	}
	ms := f64(sw.elapsed().microseconds()) / 1000.0
	return ms, total
}

fn bench_cas_counter(threads int) (f64, u64) {
	mut counters := []u64{len: 64} // 1 counter per shard (64-byte cache-line spacing via idx * 8)
	per_thread := ops_total / threads
	sw := time.new_stopwatch()
	mut handles := []thread{}
	for t in 0 .. threads {
		idx := (t * 8) & 63
		handles << spawn fn [mut counters, idx, per_thread] () {
			ptr := unsafe { &counters[idx] }
			for _ in 0 .. per_thread {
				for {
					cur := stdatomic.load_u64(ptr)
					if stdatomic.compare_and_swap_u64(ptr, cur, cur + 1) {
						break
					}
				}
			}
		}()
	}
	handles.wait()
	ms := f64(sw.elapsed().microseconds()) / 1000.0
	mut sum := u64(0)
	for c in counters {
		sum += c
	}
	return ms, sum
}

fn main() {
	for threads in [1, 4, 12, 24] {
		raw_ms, c1 := bench_raw_atomic(threads)
		aval_ms, c2 := bench_atomic_val(threads)
		mtx_ms, c3 := bench_sharded_mutex(threads)
		cas_ms, c4 := bench_cas_counter(threads)
		println('threads=${threads:2d} raw_stdatomic_ms=${raw_ms:6.2f} atomic_val_ms=${aval_ms:6.2f} sharded_mutex_ms=${mtx_ms:6.2f} cas_counter_ms=${cas_ms:6.2f} chk=${c1 ^ c2 ^ c3 ^ c4}')
	}
}
