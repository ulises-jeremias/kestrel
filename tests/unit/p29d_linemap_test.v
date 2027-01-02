module p29d_linemap_test

import os
import src.mem
import time

const inv_golden_mul = u64(0xf1de_83e1_9937_733d)

// inv_mix_line_key inverts mem.mix_line_key so tests can craft deliberate
// `hi` collisions and multi-line `lo & mask` overflow chains.
@[ignore_overflow; inline]
fn inv_mix_line_key(y u64) u64 {
	t := y ^ (y >> 32)
	return t * inv_golden_mul
}

fn test_line_map_layout_and_alignment() {
	assert mem.line_bucket_u64_u32_bytes() == 64
	assert mem.line_bucket_u64_u8_bytes() == 64

	// Verify bijection property of mix_line_key / inv_mix_line_key on edge values
	edge_keys := [
		u64(0),
		u64(1),
		u64(2),
		u64(0x7fff_ffff_ffff_ffff),
		u64(0x8000_0000_0000_0000),
		u64(0xffff_ffff_0000_0000),
		u64(0x0000_0000_ffff_ffff),
		u64(0xffff_ffff_ffff_ffff),
	]
	for k in edge_keys {
		assert inv_mix_line_key(mem.mix_line_key(k)) == k
	}
	unsafe {
		edge_keys.free()
	}

	mut m32 := mem.new_line_map_u64_u32(0)
	assert isnil(m32.data_ptr())
	assert m32.alloc_bytes() == 0
	ns32 := [1, 3, 4, 12, 13, 100, 1000, 5000]!
	for n in ns32 {
		m32.reserve(n)
		p := m32.data_ptr()
		assert !isnil(p)
		assert (u64(p) & u64(63)) == 0
	}
	m32.shrink_to_fit()
	assert isnil(m32.data_ptr())
	m32.free()
	m32.free()

	mut m8 := mem.new_line_map_u64_u8(0)
	assert isnil(m8.data_ptr())
	assert m8.alloc_bytes() == 0
	ns8 := [1, 5, 6, 20, 21, 100, 1000, 5000]!
	for n in ns8 {
		m8.reserve(n)
		p := m8.data_ptr()
		assert !isnil(p)
		assert (u64(p) & u64(63)) == 0
	}
	m8.shrink_to_fit()
	assert isnil(m8.data_ptr())
	m8.free()
	m8.free()
}

fn test_line_map_u64_u32_correctness_and_collisions() {
	mut m := mem.LineMapU64U32{}
	assert m.count() == 0
	assert m.get(0) == none
	assert m.get(0xffff_ffff_ffff_ffff) == none
	assert !m.contains(42)
	assert m.get_or_default(42, 99) == 99
	m.clear()
	m.shrink_to_fit()
	m.free()

	// Sentinel keys and overwrites
	sentinels := [
		u64(0),
		u64(1),
		u64(0x8000_0000_0000_0000),
		u64(0xffff_ffff_0000_0000),
		u64(0x0000_0000_ffff_ffff),
		u64(0xffff_ffff_ffff_ffff),
	]
	for idx, k in sentinels {
		m.set(k, u32(idx + 100))
	}
	assert m.count() == sentinels.len
	for idx, k in sentinels {
		assert m.contains(k)
		assert (m.get(k) or { 0 }) == u32(idx + 100)
	}
	m.set(0, 777)
	m.set(0xffff_ffff_ffff_ffff, 888)
	assert m.count() == sentinels.len
	assert m.get_or_default(0, 0) == 777
	assert m.get_or_default(0xffff_ffff_ffff_ffff, 0) == 888

	// Clear increments generation without leaking stale entries
	m.clear()
	assert m.count() == 0
	for k in sentinels {
		assert m.get(k) == none
		assert !m.contains(k)
	}
	// Reinsert a subset after clear; stale keys sharing line must remain absent
	m.set(0, 11)
	assert m.count() == 1
	assert m.get_or_default(0, 0) == 11
	assert m.get(0xffff_ffff_ffff_ffff) == none
	unsafe {
		sentinels.free()
	}

	// Deliberate hi collisions AND lo overflow chains (>= 4 lines deep)
	m.clear()
	m.shrink_to_fit()
	assert isnil(m.data_ptr())
	m.reserve(96) // 32 lines (mask = 31)
	assert (u64(m.data_ptr()) & u64(63)) == 0
	mut ckeys := []u64{cap: 20}
	shared_hi := u64(0xabcd_1234) << 32
	for j in u64(0) .. u64(20) {
		// Same hi, same low 5 bits (bucket 7) -> forces 5-line overflow chain & SIMD multi-hit!
		lo := u64(7) | (j << 5)
		ckeys << inv_mix_line_key(shared_hi | lo)
	}
	for idx, ck in ckeys {
		m.set(ck, u32(idx + 500))
	}
	assert m.count() == ckeys.len
	for idx, ck in ckeys {
		assert (m.get(ck) or { 0 }) == u32(idx + 500)
	}
	// Overwrite deep overflow key & verify miss with same hi also terminates cleanly
	m.set(ckeys[19], 9999)
	assert (m.get(ckeys[19]) or { 0 }) == 9999
	assert m.get(inv_mix_line_key(shared_hi | u64(7) | (u64(99) << 5))) == none
	unsafe {
		ckeys.free()
	}

	// Overwrite at exact grow boundary must not prematurely double allocation
	m.clear()
	m.shrink_to_fit()
	m.reserve(12) // 4 lines -> grow = 12
	b0 := m.alloc_bytes()
	assert b0 == 256
	for i in u64(1) .. u64(13) {
		m.set(i, u32(i * 3))
	}
	assert m.count() == 12
	assert m.alloc_bytes() == b0
	for i in u64(1) .. u64(13) {
		m.set(i, u32(i * 7))
	}
	assert m.count() == 12
	assert m.alloc_bytes() == b0
	// 13th distinct key triggers grow to 8 lines (512B)
	m.set(13, 91)
	assert m.count() == 13
	assert m.alloc_bytes() == 512
	assert (u64(m.data_ptr()) & u64(63)) == 0
	for i in u64(1) .. u64(13) {
		assert (m.get(i) or { 0 }) == u32(i * 7)
	}
	assert (m.get(13) or { 0 }) == 91

	// Differential fuzz against V map[u64]u32 across clears/shrinks/reserves
	m.clear()
	mut ref_map := map[u64]u32{}
	mut rng := u64(0x51a7_c0de_1234_5678)
	for round in 0 .. 10_000 {
		rng = rng * u64(6_364_136_223_846_793_005) + u64(1_442_695_040_888_963_407)
		// Restrict key space periodically to force frequent overwrites & collisions
		k := if (round & 3) == 0 {
			rng & u64(0xff)
		} else {
			((rng >> 32) << 32) | (rng & u64(0x7ff))
		}
		if got := m.get(k) {
			assert k in ref_map
			assert got == ref_map[k]
		} else {
			assert k !in ref_map
		}
		if round % 3 != 0 {
			v := u32(rng >> 17)
			m.set(k, v)
			ref_map[k] = v
			assert (m.get(k) or { u32(0) ^ v ^ u32(1) }) == v
		}
		if round == 2500 || round == 6000 {
			for rk, rv in ref_map {
				assert (m.get(rk) or { rv ^ u32(1) }) == rv
			}
			m.clear()
			ref_map.clear()
			assert m.count() == 0
			if round == 6000 {
				m.shrink_to_fit()
				assert isnil(m.data_ptr())
			}
		}
		assert m.count() == ref_map.len
	}
	for rk, rv in ref_map {
		assert (m.get(rk) or { rv ^ u32(1) }) == rv
	}
	unsafe {
		ref_map.free()
	}
	m.free()
	// Reusable after free()
	m.set(0xffff_ffff_ffff_ffff, 321)
	assert (m.get(0xffff_ffff_ffff_ffff) or { 0 }) == 321
	m.free()
}

fn test_line_map_u64_u8_correctness_and_collisions() {
	mut m := mem.LineMapU64U8{}
	assert m.count() == 0
	assert m.get(0) == none
	assert m.get(0xffff_ffff_ffff_ffff) == none
	assert !m.contains(7)
	assert m.get_or_default(7, 55) == 55
	m.clear()
	m.shrink_to_fit()
	m.free()

	// Sentinel keys and overwrites (including value 0!)
	m.set(0, 0)
	m.set(0xffff_ffff_ffff_ffff, 255)
	m.set(u64(1) << 63, 128)
	assert m.count() == 3
	assert m.contains(0)
	assert (m.get(0) or { 99 }) == 0
	assert (m.get(0xffff_ffff_ffff_ffff) or { 0 }) == 255
	assert (m.get(u64(1) << 63) or { 0 }) == 128
	assert !m.contains(1)
	m.set(0, 42)
	assert m.count() == 3
	assert (m.get(0) or { 0 }) == 42

	// Deliberate bucket overflow chain (>= 3 full 7-way lines)
	m.clear()
	m.shrink_to_fit()
	m.reserve(160) // 32 lines (mask = 31)
	assert (u64(m.data_ptr()) & u64(63)) == 0
	mut ckeys := []u64{cap: 25}
	for j in u64(0) .. u64(25) {
		lo := u64(11) | (j << 5)
		ckeys << inv_mix_line_key((j << 32) | lo)
	}
	for idx, ck in ckeys {
		m.set(ck, u8((idx + 1) & 0xff))
	}
	assert m.count() == ckeys.len
	for idx, ck in ckeys {
		assert (m.get(ck) or { 0 }) == u8((idx + 1) & 0xff)
	}
	m.set(ckeys[24], 200)
	assert (m.get(ckeys[24]) or { 0 }) == 200
	assert m.get(inv_mix_line_key((u64(999) << 32) | u64(11) | (u64(99) << 5))) == none
	unsafe {
		ckeys.free()
	}

	// Differential fuzz against V map[u64]u8
	m.clear()
	mut ref_map := map[u64]u8{}
	mut rng := u64(0x9876_5432_10fe_dcba)
	for round in 0 .. 10_000 {
		rng = rng * u64(6_364_136_223_846_793_005) + u64(1_442_695_040_888_963_407)
		k := if (round & 3) == 0 {
			rng & u64(0xff)
		} else {
			((rng >> 32) << 32) | (rng & u64(0x7ff))
		}
		if got := m.get(k) {
			assert k in ref_map
			assert got == ref_map[k]
		} else {
			assert k !in ref_map
		}
		if round % 3 != 0 {
			v := u8(rng >> 24)
			m.set(k, v)
			ref_map[k] = v
		}
		if round == 3000 || round == 6500 {
			for rk, rv in ref_map {
				assert (m.get(rk) or { rv ^ u8(1) }) == rv
			}
			m.clear()
			ref_map.clear()
			assert m.count() == 0
			if round == 6500 {
				m.shrink_to_fit()
				assert isnil(m.data_ptr())
			}
		}
		assert m.count() == ref_map.len
	}
	for rk, rv in ref_map {
		assert (m.get(rk) or { rv ^ u8(1) }) == rv
	}
	unsafe {
		ref_map.free()
	}
	m.free()
	m.set(0, 9)
	assert (m.get(0) or { 0 }) == 9
	m.free()
}

fn test_line_map_microbench_vs_swiss_u64() {
	run_full := $if prod {
		true
	} $else {
		os.getenv('KESTREL_P29D_BENCH') == '1'
	}
	sizes := if run_full {
		[256, 8192, 131072, 1048576, 4194304]
	} else {
		[256]
	}
	for n in sizes {
		queries := if run_full {
			if n >= 4194304 { 1_000_000 } else { 2_000_000 }
		} else {
			1_000
		}
		mut keys := []u64{len: n}
		mut miss_keys := []u64{len: n}
		mut rng := u64(0x1234_5678_9abc_def0)
		for i in 0 .. n {
			rng = rng * u64(6_364_136_223_846_793_005) + u64(1_442_695_040_888_963_407)
			// Realistic checker-like (TypeId << 32) | MapperId keys
			keys[i] = (u64(i + 1) << 32) | ((rng >> 40) & u64(0xfff))
			miss_keys[i] = (u64(n + i + 1) << 32) | ((rng >> 20) & u64(0xfff))
		}
		mut qidx := []int{len: queries}
		for i in 0 .. queries {
			rng = rng * u64(6_364_136_223_846_793_005) + u64(1_442_695_040_888_963_407)
			qidx[i] = int((rng >> 32) % u64(n))
		}

		// --- u64 -> u32 ---
		mut sm32 := mem.new_swiss_map_u64[u32](n)
		mut lm32 := mem.new_line_map_u64_u32(n)
		assert (u64(lm32.data_ptr()) & u64(63)) == 0
		for i in 0 .. n {
			sm32.set(keys[i], u32(i + 1))
			lm32.set(keys[i], u32(i + 1))
		}
		mut sink_sm32 := u64(0)
		mut sink_lm32 := u64(0)
		mut sw := time.new_stopwatch()
		for q in qidx {
			sink_sm32 += u64(sm32.get(keys[q]) or { 0 })
		}
		sm32_hit := f64(sw.elapsed().nanoseconds()) / f64(queries)
		sw.restart()
		for q in qidx {
			sink_lm32 += u64(lm32.get(keys[q]) or { 0 })
		}
		lm32_hit := f64(sw.elapsed().nanoseconds()) / f64(queries)
		assert sink_sm32 == sink_lm32

		sw.restart()
		for q in qidx {
			sink_sm32 += u64(sm32.get(miss_keys[q]) or { 0 })
		}
		sm32_miss := f64(sw.elapsed().nanoseconds()) / f64(queries)
		sw.restart()
		for q in qidx {
			sink_lm32 += u64(lm32.get(miss_keys[q]) or { 0 })
		}
		lm32_miss := f64(sw.elapsed().nanoseconds()) / f64(queries)
		assert sink_sm32 == sink_lm32

		// --- u64 -> u8 ---
		mut sm8 := mem.new_swiss_map_u64[u8](n)
		mut lm8 := mem.new_line_map_u64_u8(n)
		assert (u64(lm8.data_ptr()) & u64(63)) == 0
		for i in 0 .. n {
			v := u8((i & 0xff) | 1)
			sm8.set(keys[i], v)
			lm8.set(keys[i], v)
		}
		mut sink_sm8 := u64(0)
		mut sink_lm8 := u64(0)
		sw.restart()
		for q in qidx {
			sink_sm8 += u64(sm8.get(keys[q]) or { 0 })
		}
		sm8_hit := f64(sw.elapsed().nanoseconds()) / f64(queries)
		sw.restart()
		for q in qidx {
			sink_lm8 += u64(lm8.get(keys[q]) or { 0 })
		}
		lm8_hit := f64(sw.elapsed().nanoseconds()) / f64(queries)
		assert sink_sm8 == sink_lm8

		sw.restart()
		for q in qidx {
			sink_sm8 += u64(sm8.get(miss_keys[q]) or { 0 })
		}
		sm8_miss := f64(sw.elapsed().nanoseconds()) / f64(queries)
		sw.restart()
		for q in qidx {
			sink_lm8 += u64(lm8.get(miss_keys[q]) or { 0 })
		}
		lm8_miss := f64(sw.elapsed().nanoseconds()) / f64(queries)
		assert sink_sm8 == sink_lm8

		if run_full {
			println('U32 N=${n:7} | HIT ns/op: swiss=${sm32_hit:5.2f} line4=${lm32_hit:5.2f} | MISS ns/op: swiss=${sm32_miss:5.2f} line4=${lm32_miss:5.2f} | line4_MB=${f64(lm32.alloc_bytes()) / 1048576.0:.2f}')
			println('U8  N=${n:7} | HIT ns/op: swiss=${sm8_hit:5.2f} line7=${lm8_hit:5.2f} | MISS ns/op: swiss=${sm8_miss:5.2f} line7=${lm8_miss:5.2f} | line7_MB=${f64(lm8.alloc_bytes()) / 1048576.0:.2f}')
		}
		sm32.free()
		lm32.free()
		sm8.free()
		lm8.free()
		unsafe {
			keys.free()
			miss_keys.free()
			qidx.free()
		}
	}
	unsafe {
		sizes.free()
	}
}
