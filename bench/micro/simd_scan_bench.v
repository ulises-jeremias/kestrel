module main

import math.bits
import simd
import src.mem
import time

@[direct_array_access; noinline]
fn count_vlib_load16(buf []u8, target u8) int {
	mut count := 0
	mut i := 0
	splat := simd.splat_u8x16(target)
	for i + 16 <= buf.len {
		v := simd.load_u8x16_at(buf, i)
		m := v.eq(splat).bitmask()
		if m != 0 {
			count += bits.ones_count_16(m)
		}
		i += 16
	}
	return count
}

@[direct_array_access; noinline]
fn count_u8x32_bench(buf []u8, target u8) int {
	mut count := 0
	mut i := 0
	splat := simd.splat_u8x32(target)
	for i + 32 <= buf.len {
		v := mem.load_u8x32(buf, i)
		m := v.eq(splat).bitmask()
		if m != 0 {
			count += bits.ones_count_32(m)
		}
		i += 32
	}
	return count
}

@[direct_array_access; noinline]
fn skip_ws_scalar(buf []u8, pos int, end int) int {
	mut i := pos
	for i < end && (buf[i] == ` ` || buf[i] == `\t`) {
		i++
	}
	return i
}

@[direct_array_access; noinline]
fn scan_ident_scalar(buf []u8, pos int, end int) int {
	mut i := pos
	for i < end {
		c := buf[i]
		lc := c | 0x20
		if !((lc >= `a` && lc <= `z`) || (c >= `0` && c <= `9`) || c == `_` || c == `$`) {
			break
		}
		i++
	}
	return i
}

@[direct_array_access; noinline]
fn bench_memcmp_loop(a []u8, b []u8, sz int, rounds int) int {
	mut hits := 0
	n := a.len - sz - 1
	for r in 0 .. rounds {
		off := (r * 37) % n
		if unsafe { C.memcmp(&a[off], &b[off], sz) == 0 } {
			hits++
		}
	}
	return hits
}

@[direct_array_access; noinline]
fn bench_mem_eq_simd_loop(a []u8, b []u8, sz int, rounds int) int {
	mut hits := 0
	n := a.len - sz - 1
	for r in 0 .. rounds {
		off := (r * 37) % n
		if mem.mem_eq_simd(unsafe { &a[off] }, unsafe { &b[off] }, sz) {
			hits++
		}
	}
	return hits
}

fn build_corpus(target_bytes int) []u8 {
	unit := '                export interface CompilerNodeData<T extends string> { readonly kind: number; readonly identifierNameFooBarBazQux: T; /* comment spanning multiple words */ text: "some typical typescript literal string value without escapes"; }\n'.bytes()
	mut buf := []u8{cap: target_bytes + unit.len}
	for buf.len < target_bytes {
		buf << unit
	}
	return buf
}

fn main() {
	buf := build_corpus(4 * 1024 * 1024)
	rounds := 50

	// 1. Loader comparison: vlib simd.load_u8x16_at vs U8x32 vs mem.count_byte_simd (2xU8x16) vs count_byte_swar
	mut sw := time.new_stopwatch()
	mut c_v16 := 0
	for r in 0 .. rounds {
		c_v16 += count_vlib_load16(buf[r..buf.len - rounds + r], `\n`)
	}
	t_v16 := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut c_u32 := 0
	for r in 0 .. rounds {
		c_u32 += count_u8x32_bench(buf[r..buf.len - rounds + r], `\n`)
	}
	t_u32 := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut c_simd := 0
	for r in 0 .. rounds {
		c_simd += mem.count_byte_simd(buf[r..buf.len - rounds + r], `\n`)
	}
	t_cnt_simd := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut c_swar := 0
	for r in 0 .. rounds {
		c_swar += mem.count_byte_swar(buf[r..buf.len - rounds + r], `\n`)
	}
	t_cnt_swar := f64(sw.elapsed().microseconds()) / 1000.0

	// 2. is_ascii_simd vs is_ascii_swar
	sw = time.new_stopwatch()
	mut ascii_ok := 0
	for r in 0 .. rounds {
		if mem.is_ascii_simd(buf[r..buf.len - rounds + r]) {
			ascii_ok++
		}
	}
	t_ascii_simd := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	for r in 0 .. rounds {
		if mem.is_ascii_swar(buf[r..buf.len - rounds + r]) {
			ascii_ok++
		}
	}
	t_ascii_swar := f64(sw.elapsed().microseconds()) / 1000.0

	// 3. find_any_byte4_simd vs find_any_byte4 (string literal scanning)
	mut q_positions := []int{}
	for i, b in buf {
		if b == `"` && i + 20 < buf.len && buf[i + 1] == `s` {
			q_positions << (i + 1)
		}
	}
	sw = time.new_stopwatch()
	mut s_chk1 := 0
	for r in 0 .. rounds {
		sub := unsafe { buf[r..buf.len - rounds + r] }
		for p in q_positions {
			if p - r >= 0 && p - r < sub.len {
				s_chk1 += mem.find_any_byte4_simd(sub, p - r, `"`, `\\`, `\n`, `\r`)
			}
		}
	}
	t_str_simd := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut s_chk2 := 0
	for r in 0 .. rounds {
		sub := unsafe { buf[r..buf.len - rounds + r] }
		for p in q_positions {
			if p - r >= 0 && p - r < sub.len {
				s_chk2 += mem.find_any_byte4(sub, p - r, `"`, `\\`, `\n`, `\r`)
			}
		}
	}
	t_str_swar := f64(sw.elapsed().microseconds()) / 1000.0

	// 4. find_newline_simd vs find_newline_swar across lines
	mut nl_positions := []int{cap: 32768}
	nl_positions << 0
	for i, b in buf {
		if b == `\n` && i + 1 < buf.len {
			nl_positions << (i + 1)
		}
	}
	sw = time.new_stopwatch()
	mut nl_chk1 := 0
	for r in 0 .. 20 {
		sub := unsafe { buf[r..buf.len - 20 + r] }
		for p in nl_positions {
			if p - r >= 0 && p - r < sub.len {
				hit, _ := mem.find_newline_simd(sub, p - r)
				nl_chk1 += hit
			}
		}
	}
	t_nl_simd := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut nl_chk2 := 0
	for r in 0 .. 20 {
		sub := unsafe { buf[r..buf.len - 20 + r] }
		for p in nl_positions {
			if p - r >= 0 && p - r < sub.len {
				nl_chk2 += mem.find_newline_swar(sub, p - r)
			}
		}
	}
	t_nl_swar := f64(sw.elapsed().microseconds()) / 1000.0

	// 5. skip_spaces_tabs_simd vs scalar + scan_ascii_ident_simd vs scalar
	mut id_positions := []int{}
	for i := 0; i + 32 < buf.len; i++ {
		if buf[i] == `i` && buf[i + 1] == `d` && buf[i + 2] == `e` && buf[i + 10] == `N` {
			id_positions << i
		}
	}
	sw = time.new_stopwatch()
	mut ws_chk1 := 0
	for r in 0 .. rounds {
		sub := unsafe { buf[r..buf.len - rounds + r] }
		for p in nl_positions {
			if p - r >= 0 && p - r < sub.len {
				ws_chk1 += mem.skip_spaces_tabs_simd(sub, p - r, sub.len)
			}
		}
	}
	t_ws_simd := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut ws_chk2 := 0
	for r in 0 .. rounds {
		sub := unsafe { buf[r..buf.len - rounds + r] }
		for p in nl_positions {
			if p - r >= 0 && p - r < sub.len {
				ws_chk2 += skip_ws_scalar(sub, p - r, sub.len)
			}
		}
	}
	t_ws_scalar := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut id_chk1 := 0
	for r in 0 .. rounds {
		sub := unsafe { buf[r..buf.len - rounds + r] }
		for p in id_positions {
			if p - r >= 0 && p - r < sub.len {
				id_chk1 += mem.scan_ascii_ident_simd(sub, p - r, sub.len)
			}
		}
	}
	t_id_simd := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut id_chk2 := 0
	for r in 0 .. rounds {
		sub := unsafe { buf[r..buf.len - rounds + r] }
		for p in id_positions {
			if p - r >= 0 && p - r < sub.len {
				id_chk2 += scan_ident_scalar(sub, p - r, sub.len)
			}
		}
	}
	t_id_scalar := f64(sw.elapsed().microseconds()) / 1000.0

	// 6. mem_eq_simd vs C.memcmp (len=24, 48)
	mut eq_a := []u8{len: 4096, init: u8(`a` + (index % 26))}
	mut eq_b := eq_a.clone()
	sw = time.new_stopwatch()
	eq_c1 := bench_mem_eq_simd_loop(eq_a, eq_b, 24, 5_000_000)
	t_eq24_simd := f64(sw.elapsed().microseconds()) / 1000.0
	sw = time.new_stopwatch()
	eq_c2 := bench_memcmp_loop(eq_a, eq_b, 24, 5_000_000)
	t_eq24_memcmp := f64(sw.elapsed().microseconds()) / 1000.0

	// 7. FlatMapU64 (epoch linear) vs SwissMapU64 (SIMD ctrl) + FlatMap[u32] (SwissTable)
	cap65k := 65536
	n45k := 45000
	mut ep := mem.new_flat_map_u64[u32](cap65k / 2)
	mut sw64 := mem.new_swiss_map_u64[u32](cap65k * 7 / 8 - 1)
	mut fm32 := mem.new_flat_map[u32](cap65k * 7 / 8 - 1)
	for i in u64(1) .. u64(n45k + 1) {
		k := i * 11400714819323198485
		ep.set(k, u32(i))
		sw64.set(k, u32(i))
		fm32.set(u32(k), u32(i))
	}

	mut sum_ep := u64(0)
	sw = time.new_stopwatch()
	for _ in 0 .. 40 {
		for i in u64(1) .. u64(n45k + 1) {
			k := i * 11400714819323198485
			if v := ep.get(k) {
				sum_ep += v
			}
			if v := ep.get(k ^ 0x9e3779b97f4a7c15) {
				sum_ep += v
			}
		}
	}
	t_ep_get := f64(sw.elapsed().microseconds()) / 1000.0

	mut sum_sw64 := u64(0)
	sw = time.new_stopwatch()
	for _ in 0 .. 40 {
		for i in u64(1) .. u64(n45k + 1) {
			k := i * 11400714819323198485
			if v := sw64.get(k) {
				sum_sw64 += v
			}
			if v := sw64.get(k ^ 0x9e3779b97f4a7c15) {
				sum_sw64 += v
			}
		}
	}
	t_sw64_get := f64(sw.elapsed().microseconds()) / 1000.0

	mut sum_fm32 := u64(0)
	sw = time.new_stopwatch()
	for _ in 0 .. 40 {
		for i in u64(1) .. u64(n45k + 1) {
			k := u32(i * 11400714819323198485)
			if v := fm32.get(k) {
				sum_fm32 += v
			}
			if v := fm32.get(k ^ 0x9e3779b9) {
				sum_fm32 += v
			}
		}
	}
	t_fm32_get := f64(sw.elapsed().microseconds()) / 1000.0

	// Clear churn comparison
	sw = time.new_stopwatch()
	for r in 0 .. 10000 {
		ep.clear()
		for i in u64(1) .. u64(17) {
			ep.set(u64(r) * 100 + i, u32(i))
		}
	}
	t_ep_clr := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	for r in 0 .. 10000 {
		sw64.clear()
		for i in u64(1) .. u64(17) {
			sw64.set(u64(r) * 100 + i, u32(i))
		}
	}
	t_sw64_clr := f64(sw.elapsed().microseconds()) / 1000.0

	ep.free()
	sw64.free()
	fm32.free()

	println('load16_vlib=${t_v16:.2f}ms u8x32=${t_u32:.2f}ms count_simd=${t_cnt_simd:.2f}ms count_swar=${t_cnt_swar:.2f}ms')
	println('ascii_simd=${t_ascii_simd:.2f}ms ascii_swar=${t_ascii_swar:.2f}ms str4_simd=${t_str_simd:.2f}ms str4_swar=${t_str_swar:.2f}ms')
	println('nl_simd=${t_nl_simd:.2f}ms nl_swar=${t_nl_swar:.2f}ms ws_simd=${t_ws_simd:.2f}ms ws_scalar=${t_ws_scalar:.2f}ms ident_simd=${t_id_simd:.2f}ms ident_scalar=${t_id_scalar:.2f}ms')
	println('memeq24_simd=${t_eq24_simd:.2f}ms memeq24_memcmp=${t_eq24_memcmp:.2f}ms')
	println('u64_epoch_get=${t_ep_get:.2f}ms u64_swiss_get=${t_sw64_get:.2f}ms u32_swiss_get=${t_fm32_get:.2f}ms | clr10k_epoch=${t_ep_clr:.2f}ms clr10k_swiss=${t_sw64_clr:.2f}ms')
	println('checks_ok=${c_simd == c_swar && c_v16 == c_u32 && s_chk1 == s_chk2 && nl_chk1 == nl_chk2 && ws_chk1 == ws_chk2 && id_chk1 == id_chk2 && eq_c1 == eq_c2 && sum_ep == sum_sw64 && ascii_ok == rounds * 2 && sum_fm32 > 0}')
}
