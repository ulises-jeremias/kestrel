module mem

import math.bits
import simd

// Portable SIMD byte-scanning primitives using vlib/simd (128-bit U8x16 / I8x16 / Mask8x16).
//
// Portability & codegen notes (verified via objdump on V 0.5.3 65b0966 with #36135):
// 1. Upstream PR #36135 added `@[inline]` to `simd.splat_*`/`load_*` and split 256/512-bit
//    `v_simd_*` ops into 2x128-bit SSE2 on default x86-64 GCC without `-mavx2`.
// 2. We retain `2 x U8x16` in scanning loops for early-exit on the first 16 bytes and slightly
//    faster Clang/SSE2 throughput, while delegating `splat_u8x16_fast` / `splat_i8x16_fast`
//    to stock `simd.splat_u8x16` / `simd.splat_i8x16`.
// 3. We retain `load_u8x16` / `load_u8x16_ptr` / `load_u8x32` (`C.memcpy`) inside bounds-checked
//    loops because `simd.load_u8x*_at` executes a per-iteration `range_panic` bounds check
//    (~5.7 ms vs ~8.5-9.0 ms on 4 MiB x 50 rounds).
// 4. `U8x16` unsigned `<`/`>=` lacks a direct SSE2 instruction (`pcmpgtb` is signed),
//    so `I8x16.lt` with `0x80` XOR bias or `to_i8x16().lt(0)` is used for `>= 0x80`
//    and `< bound` so BOTH GCC and Clang emit single-instruction `pcmpgtb`.

// splat_u8x16_fast replicates byte `b` across 16 lanes via stock inlined `simd.splat_u8x16`.
@[inline]
pub fn splat_u8x16_fast(b u8) simd.U8x16 {
	return simd.splat_u8x16(b)
}

// splat_i8x16_fast replicates signed byte `b` across 16 lanes via stock inlined `simd.splat_i8x16`.
@[inline]
pub fn splat_i8x16_fast(b i8) simd.I8x16 {
	return simd.splat_i8x16(b)
}

// load_u8x16 loads 16 bytes from `buf[pos..pos+16]` into a simd.U8x16 register.
// Caller must ensure `pos >= 0 && pos + 16 <= buf.len`.
@[direct_array_access; inline]
pub fn load_u8x16(buf []u8, pos int) simd.U8x16 {
	mut v := simd.U8x16{}
	unsafe {
		C.memcpy(&v, &buf[pos], 16)
	}
	return v
}

// load_u8x16_ptr loads 16 bytes starting at `ptr` into a simd.U8x16 register.
@[inline]
pub fn load_u8x16_ptr(ptr &u8) simd.U8x16 {
	mut v := simd.U8x16{}
	unsafe {
		C.memcpy(&v, ptr, 16)
	}
	return v
}

// load_u8x32 loads 32 bytes from `buf[pos..pos+32]` into a simd.U8x32 register.
// Caller must ensure `pos >= 0 && pos + 32 <= buf.len`.
@[direct_array_access; inline]
pub fn load_u8x32(buf []u8, pos int) simd.U8x32 {
	mut v := simd.U8x32{}
	unsafe {
		C.memcpy(&v, &buf[pos], 32)
	}
	return v
}

// find_byte_simd returns the index >= start of the first occurrence of `target` in `buf`, or -1.
@[direct_array_access]
pub fn find_byte_simd(buf []u8, start int, target u8) int {
	n := buf.len
	if start < 0 || start >= n {
		return -1
	}
	mut i := start
	if n - i >= 16 {
		splat := splat_u8x16_fast(target)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.eq(splat).bitmask()
			if m0 != 0 {
				return i + bits.trailing_zeros_16(m0)
			}
			m1 := v1.eq(splat).bitmask()
			if m1 != 0 {
				return i + 16 + bits.trailing_zeros_16(m1)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.eq(splat).bitmask()
			if m != 0 {
				return i + bits.trailing_zeros_16(m)
			}
			i += 16
		}
	}
	for i < n {
		if buf[i] == target {
			return i
		}
		i++
	}
	return -1
}

// find_byte_str_simd returns the index >= start of `target` in string `s`, or -1.
@[inline]
pub fn find_byte_str_simd(s string, start int, target u8) int {
	if start < 0 || start >= s.len {
		return -1
	}
	view := unsafe {
		array{
			data:         s.str
			len:          s.len
			cap:          s.len
			element_size: 1
			flags:        .is_slice | .noscan_data
		}
	}
	return find_byte_simd(view, start, target)
}

// find_any_byte2_simd returns the first index >= start where buf[i] is b0 or b1, or -1.
@[direct_array_access]
pub fn find_any_byte2_simd(buf []u8, start int, b0 u8, b1 u8) int {
	n := buf.len
	if start < 0 || start >= n {
		return -1
	}
	mut i := start
	if n - i >= 16 {
		s0 := splat_u8x16_fast(b0)
		s1 := splat_u8x16_fast(b1)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.eq(s0).or(v0.eq(s1)).bitmask()
			if m0 != 0 {
				return i + bits.trailing_zeros_16(m0)
			}
			m1 := v1.eq(s0).or(v1.eq(s1)).bitmask()
			if m1 != 0 {
				return i + 16 + bits.trailing_zeros_16(m1)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.eq(s0).or(v.eq(s1)).bitmask()
			if m != 0 {
				return i + bits.trailing_zeros_16(m)
			}
			i += 16
		}
	}
	for i < n {
		c := buf[i]
		if c == b0 || c == b1 {
			return i
		}
		i++
	}
	return -1
}

// find_any_byte3_simd returns the first index >= start where buf[i] is b0, b1, or b2, or -1.
@[direct_array_access]
pub fn find_any_byte3_simd(buf []u8, start int, b0 u8, b1 u8, b2 u8) int {
	n := buf.len
	if start < 0 || start >= n {
		return -1
	}
	mut i := start
	if n - i >= 16 {
		s0 := splat_u8x16_fast(b0)
		s1 := splat_u8x16_fast(b1)
		s2 := splat_u8x16_fast(b2)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.eq(s0).or(v0.eq(s1)).or(v0.eq(s2)).bitmask()
			if m0 != 0 {
				return i + bits.trailing_zeros_16(m0)
			}
			m1 := v1.eq(s0).or(v1.eq(s1)).or(v1.eq(s2)).bitmask()
			if m1 != 0 {
				return i + 16 + bits.trailing_zeros_16(m1)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.eq(s0).or(v.eq(s1)).or(v.eq(s2)).bitmask()
			if m != 0 {
				return i + bits.trailing_zeros_16(m)
			}
			i += 16
		}
	}
	for i < n {
		c := buf[i]
		if c == b0 || c == b1 || c == b2 {
			return i
		}
		i++
	}
	return -1
}

// find_json_special_simd returns the first double quote, backslash or raw
// control byte in a strict JSON string, or -1 if the string is unterminated.
@[direct_array_access]
pub fn find_json_special_simd(buf []u8, start int) int {
	if start < 0 || start >= buf.len {
		return -1
	}
	mut i := start
	if buf.len - i >= 16 {
		quote := splat_u8x16_fast(`"`)
		escape := splat_u8x16_fast(`\\`)
		// Bias unsigned bytes to signed order so UTF-8 bytes compare above 0x1f.
		bias := splat_u8x16_fast(0x80)
		limit := splat_i8x16_fast(-128 + 0x20)
		for buf.len - i >= 16 {
			v := load_u8x16(buf, i)
			control := v.xor(bias).to_i8x16().lt(limit)
			mask := v.eq(quote).or(v.eq(escape)).or(control).bitmask()
			if mask != 0 {
				return i + bits.trailing_zeros_16(mask)
			}
			i += 16
		}
	}
	for i < buf.len {
		c := buf[i]
		if c == `"` || c == `\\` || c < 0x20 {
			return i
		}
		i++
	}
	return -1
}

// find_any_byte4_simd returns the first index >= start where buf[i] is b0, b1, b2, or b3, or -1.
@[direct_array_access]
pub fn find_any_byte4_simd(buf []u8, start int, b0 u8, b1 u8, b2 u8, b3 u8) int {
	n := buf.len
	if start < 0 || start >= n {
		return -1
	}
	mut i := start
	if n - i >= 16 {
		s0 := splat_u8x16_fast(b0)
		s1 := splat_u8x16_fast(b1)
		s2 := splat_u8x16_fast(b2)
		s3 := splat_u8x16_fast(b3)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.eq(s0).or(v0.eq(s1)).or(v0.eq(s2)).or(v0.eq(s3)).bitmask()
			if m0 != 0 {
				return i + bits.trailing_zeros_16(m0)
			}
			m1 := v1.eq(s0).or(v1.eq(s1)).or(v1.eq(s2)).or(v1.eq(s3)).bitmask()
			if m1 != 0 {
				return i + 16 + bits.trailing_zeros_16(m1)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.eq(s0).or(v.eq(s1)).or(v.eq(s2)).or(v.eq(s3)).bitmask()
			if m != 0 {
				return i + bits.trailing_zeros_16(m)
			}
			i += 16
		}
	}
	for i < n {
		c := buf[i]
		if c == b0 || c == b1 || c == b2 || c == b3 {
			return i
		}
		i++
	}
	return -1
}

// count_byte_simd counts occurrences of `target` in `buf` using 2x16-byte SIMD probing.
@[direct_array_access]
pub fn count_byte_simd(buf []u8, target u8) int {
	mut count := 0
	mut i := 0
	n := buf.len
	if n >= 16 {
		splat := splat_u8x16_fast(target)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.eq(splat).bitmask()
			m1 := v1.eq(splat).bitmask()
			comb := u32(m0) | (u32(m1) << 16)
			if comb != 0 {
				count += bits.ones_count_32(comb)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.eq(splat).bitmask()
			if m != 0 {
				count += bits.ones_count_16(m)
			}
			i += 16
		}
	}
	for i < n {
		if buf[i] == target {
			count++
		}
		i++
	}
	return count
}

// find_newline_simd finds the first candidate ECMAScript line terminator byte
// ('\n', '\r', or 0xE2) at or after `start` (or -1), and simultaneously returns
// `has_non_ascii = true` if any byte in `[start .. hit]` (or `[start .. len)` on -1) >= 0x80.
@[direct_array_access]
pub fn find_newline_simd(buf []u8, start int) (int, bool) {
	n := buf.len
	if start < 0 || start >= n {
		return -1, false
	}
	mut i := start
	mut hi_acc := simd.U8x16{}
	s_zero := simd.I8x16{}
	if n - i >= 16 {
		snl := splat_u8x16_fast(`\n`)
		scr := splat_u8x16_fast(`\r`)
		se2 := splat_u8x16_fast(0xe2)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.eq(snl).or(v0.eq(scr)).or(v0.eq(se2)).bitmask()
			if m0 != 0 {
				k := bits.trailing_zeros_16(m0)
				prefix_mask := u16((u32(1) << (k + 1)) - 1)
				has_hi := hi_acc.to_i8x16().lt(s_zero).any()
					|| (v0.to_i8x16().lt(s_zero).bitmask() & prefix_mask) != 0
				return i + k, has_hi
			}
			hi_acc = hi_acc.or(v0)
			m1 := v1.eq(snl).or(v1.eq(scr)).or(v1.eq(se2)).bitmask()
			if m1 != 0 {
				k := bits.trailing_zeros_16(m1)
				prefix_mask := u16((u32(1) << (k + 1)) - 1)
				has_hi := hi_acc.to_i8x16().lt(s_zero).any()
					|| (v1.to_i8x16().lt(s_zero).bitmask() & prefix_mask) != 0
				return i + 16 + k, has_hi
			}
			hi_acc = hi_acc.or(v1)
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.eq(snl).or(v.eq(scr)).or(v.eq(se2)).bitmask()
			if m != 0 {
				k := bits.trailing_zeros_16(m)
				prefix_mask := u16((u32(1) << (k + 1)) - 1)
				has_hi := hi_acc.to_i8x16().lt(s_zero).any()
					|| (v.to_i8x16().lt(s_zero).bitmask() & prefix_mask) != 0
				return i + k, has_hi
			}
			hi_acc = hi_acc.or(v)
			i += 16
		}
	}
	mut tail_hi := hi_acc.to_i8x16().lt(s_zero).any()
	for i < n {
		c := buf[i]
		if c >= 0x80 {
			tail_hi = true
		}
		if c == `\n` || c == `\r` || c == 0xe2 {
			return i, tail_hi
		}
		i++
	}
	return -1, tail_hi
}

// is_ascii_simd returns true if all bytes in `buf` are < 0x80.
@[direct_array_access]
pub fn is_ascii_simd(buf []u8) bool {
	mut i := 0
	n := buf.len
	if n >= 16 {
		s_zero := simd.I8x16{}
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			if v0.or(v1).to_i8x16().lt(s_zero).any() {
				return false
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			if v.to_i8x16().lt(s_zero).any() {
				return false
			}
			i += 16
		}
	}
	for i < n {
		if buf[i] >= 0x80 {
			return false
		}
		i++
	}
	return true
}

// has_lt_u8_simd returns the first index in `[start, end)` where `buf[i] < bound`, or -1.
@[direct_array_access; ignore_overflow]
pub fn has_lt_u8_simd(buf []u8, start int, end int, bound u8) int {
	n := if end < buf.len { end } else { buf.len }
	mut i := if start < 0 { 0 } else { start }
	if i >= n {
		return -1
	}
	if n - i >= 16 {
		s80 := splat_u8x16_fast(0x80)
		sb := splat_i8x16_fast(i8(bound ^ 0x80))
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.xor(s80).to_i8x16().lt(sb).bitmask()
			if m0 != 0 {
				return i + bits.trailing_zeros_16(m0)
			}
			m1 := v1.xor(s80).to_i8x16().lt(sb).bitmask()
			if m1 != 0 {
				return i + 16 + bits.trailing_zeros_16(m1)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.xor(s80).to_i8x16().lt(sb).bitmask()
			if m != 0 {
				return i + bits.trailing_zeros_16(m)
			}
			i += 16
		}
	}
	for i < n {
		if buf[i] < bound {
			return i
		}
		i++
	}
	return -1
}

// skip_spaces_tabs_simd advances past `' '` and `'\t'` in `[pos, end)`, returning the first
// non-space/tab index or `end`. Uses scalar fast-path for short 0..4 byte indents.
@[direct_array_access]
pub fn skip_spaces_tabs_simd(buf []u8, pos int, end int) int {
	n := if end < buf.len { end } else { buf.len }
	mut i := if pos < 0 { 0 } else { pos }
	if i >= n {
		return n
	}
	// Fast scalar exit for 0..4 spaces/tabs (avoids SIMD setup on common single-space tokens)
	mut fast := 0
	for i < n && fast < 4 {
		c := buf[i]
		if c != ` ` && c != `\t` {
			return i
		}
		i++
		fast++
	}
	if n - i >= 16 {
		ssp := splat_u8x16_fast(` `)
		stb := splat_u8x16_fast(`\t`)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			m0 := v0.eq(ssp).or(v0.eq(stb)).bitmask() ^ u16(0xffff)
			if m0 != 0 {
				return i + bits.trailing_zeros_16(m0)
			}
			m1 := v1.eq(ssp).or(v1.eq(stb)).bitmask() ^ u16(0xffff)
			if m1 != 0 {
				return i + 16 + bits.trailing_zeros_16(m1)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			m := v.eq(ssp).or(v.eq(stb)).bitmask() ^ u16(0xffff)
			if m != 0 {
				return i + bits.trailing_zeros_16(m)
			}
			i += 16
		}
	}
	for i < n {
		c := buf[i]
		if c != ` ` && c != `\t` {
			return i
		}
		i++
	}
	return n
}

@[inline]
fn is_ascii_ident_byte(c u8) bool {
	lc := c | 0x20
	return (lc >= `a` && lc <= `z`) || (c >= `0` && c <= `9`) || c == `_` || c == `$`
}

// scan_ascii_ident_simd scans an ASCII identifier continuation run `[A-Za-z0-9_$]`
// in `[pos, end)`, returning the first non-identifier index or `end`.
// Uses scalar fast-path for short <= 8-byte identifiers and 16-byte SIMD for long names.
@[direct_array_access; ignore_overflow]
pub fn scan_ascii_ident_simd(buf []u8, pos int, end int) int {
	n := if end < buf.len { end } else { buf.len }
	mut i := if pos < 0 { 0 } else { pos }
	if i >= n {
		return n
	}
	// Fast scalar exit for short identifiers (<= 8 bytes)
	mut fast := 0
	for i < n && fast < 8 {
		if !is_ascii_ident_byte(buf[i]) {
			return i
		}
		i++
		fast++
	}
	if n - i >= 16 {
		s20 := splat_u8x16_fast(0x20)
		s_a_bias := splat_u8x16_fast(u8(0x80) - `a`)
		s_d_bias := splat_u8x16_fast(u8(0x80) - `0`)
		s_a_lim := splat_i8x16_fast(i8(-128 + 26))
		s_d_lim := splat_i8x16_fast(i8(-128 + 10))
		sus := splat_u8x16_fast(`_`)
		sdol := splat_u8x16_fast(`$`)
		for i + 32 <= n {
			v0 := load_u8x16(buf, i)
			v1 := load_u8x16(buf, i + 16)
			lv0 := v0.or(s20)
			lv1 := v1.or(s20)
			a0 := (lv0 + s_a_bias).to_i8x16().lt(s_a_lim)
			d0 := (v0 + s_d_bias).to_i8x16().lt(s_d_lim)
			e0 := v0.eq(sus).or(v0.eq(sdol))
			m0 := a0.or(d0).or(e0).not().bitmask()
			if m0 != 0 {
				return i + bits.trailing_zeros_16(m0)
			}
			a1 := (lv1 + s_a_bias).to_i8x16().lt(s_a_lim)
			d1 := (v1 + s_d_bias).to_i8x16().lt(s_d_lim)
			e1 := v1.eq(sus).or(v1.eq(sdol))
			m1 := a1.or(d1).or(e1).not().bitmask()
			if m1 != 0 {
				return i + 16 + bits.trailing_zeros_16(m1)
			}
			i += 32
		}
		for i + 16 <= n {
			v := load_u8x16(buf, i)
			lv := v.or(s20)
			alpha := (lv + s_a_bias).to_i8x16().lt(s_a_lim)
			digit := (v + s_d_bias).to_i8x16().lt(s_d_lim)
			extra := v.eq(sus).or(v.eq(sdol))
			m := alpha.or(digit).or(extra).not().bitmask()
			if m != 0 {
				return i + bits.trailing_zeros_16(m)
			}
			i += 16
		}
	}
	for i < n {
		if !is_ascii_ident_byte(buf[i]) {
			return i
		}
		i++
	}
	return n
}

// mem_eq_simd compares `n` bytes at `a` and `b` using inline word XOR for <= 16 B,
// unrolled U8x16 SIMD equality for 17..64 B, and C.memcmp for > 64 B.
@[inline; noescape: 'a'; nonnull: 'a']
pub fn mem_eq_simd(a &u8, b &u8, n int) bool {
	if n <= 0 {
		return true
	}
	if n <= 16 {
		if n >= 8 {
			mut a0 := u64(0)
			mut b0 := u64(0)
			mut a1 := u64(0)
			mut b1 := u64(0)
			unsafe {
				C.memcpy(&a0, a, 8)
				C.memcpy(&b0, b, 8)
				C.memcpy(&a1, a + n - 8, 8)
				C.memcpy(&b1, b + n - 8, 8)
			}
			return ((a0 ^ b0) | (a1 ^ b1)) == 0
		}
		if n >= 4 {
			mut a0 := u32(0)
			mut b0 := u32(0)
			mut a1 := u32(0)
			mut b1 := u32(0)
			unsafe {
				C.memcpy(&a0, a, 4)
				C.memcpy(&b0, b, 4)
				C.memcpy(&a1, a + n - 4, 4)
				C.memcpy(&b1, b + n - 4, 4)
			}
			return ((a0 ^ b0) | (a1 ^ b1)) == 0
		}
		unsafe {
			if a[0] != b[0] {
				return false
			}
			if n >= 2 && a[1] != b[1] {
				return false
			}
			if n >= 3 && a[2] != b[2] {
				return false
			}
			return true
		}
	}
	if n <= 32 {
		a0 := load_u8x16_ptr(a)
		b0 := load_u8x16_ptr(b)
		a1 := load_u8x16_ptr(unsafe { a + n - 16 })
		b1 := load_u8x16_ptr(unsafe { b + n - 16 })
		return a0.eq(b0).and(a1.eq(b1)).all()
	}
	if n <= 64 {
		a0 := load_u8x16_ptr(a)
		b0 := load_u8x16_ptr(b)
		a1 := load_u8x16_ptr(unsafe { a + 16 })
		b1 := load_u8x16_ptr(unsafe { b + 16 })
		if !a0.eq(b0).and(a1.eq(b1)).all() {
			return false
		}
		if n > 48 {
			a2 := load_u8x16_ptr(unsafe { a + 32 })
			b2 := load_u8x16_ptr(unsafe { b + 32 })
			if !a2.eq(b2).all() {
				return false
			}
		}
		a_tail := load_u8x16_ptr(unsafe { a + n - 16 })
		b_tail := load_u8x16_ptr(unsafe { b + n - 16 })
		return a_tail.eq(b_tail).all()
	}
	if n <= 256 {
		mut i := 0
		for i + 32 <= n {
			a0 := load_u8x16_ptr(unsafe { a + i })
			b0 := load_u8x16_ptr(unsafe { b + i })
			a1 := load_u8x16_ptr(unsafe { a + i + 16 })
			b1 := load_u8x16_ptr(unsafe { b + i + 16 })
			if !a0.eq(b0).and(a1.eq(b1)).all() {
				return false
			}
			i += 32
		}
		if i + 16 < n {
			a0 := load_u8x16_ptr(unsafe { a + i })
			b0 := load_u8x16_ptr(unsafe { b + i })
			if !a0.eq(b0).all() {
				return false
			}
		}
		a_tail := load_u8x16_ptr(unsafe { a + n - 16 })
		b_tail := load_u8x16_ptr(unsafe { b + n - 16 })
		return a_tail.eq(b_tail).all()
	}
	return unsafe { C.memcmp(a, b, n) == 0 }
}
