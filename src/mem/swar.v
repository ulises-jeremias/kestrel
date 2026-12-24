module mem

// Pure-V u64 SWAR byte-scanning helpers (verified in EXP-004).
// Uses C.memcpy(&w, &buf[pos], 8) so GCC and Clang lower to a single unaligned mov.

pub const swar_ones = u64(0x0101_0101_0101_0101)
pub const swar_highs = u64(0x8080_8080_8080_8080)

// load_u64_le loads 8 little-endian bytes from buf starting at pos.
@[direct_array_access; inline]
pub fn load_u64_le(buf []u8, pos int) u64 {
	mut w := u64(0)
	unsafe {
		C.memcpy(&w, &buf[pos], 8)
	}
	return w
}

// splat_byte replicates byte b across all 8 lanes of a u64.
@[ignore_overflow; inline]
pub fn splat_byte(b u8) u64 {
	return u64(b) * swar_ones
}

// has_zero_byte returns true if any byte lane in x is zero.
@[ignore_overflow; inline]
pub fn has_zero_byte(x u64) bool {
	return ((x - swar_ones) & ~x & swar_highs) != 0
}

// zero_byte_mask returns a bitmask with bit 7 set in each zero byte lane of x.
@[ignore_overflow; inline]
pub fn zero_byte_mask(x u64) u64 {
	return (x - swar_ones) & ~x & swar_highs
}

// has_byte returns true if any byte lane in x matches the splatted target byte.
@[ignore_overflow; inline]
pub fn has_byte(x u64, splat u64) bool {
	return has_zero_byte(x ^ splat)
}

// find_byte_swar returns the index >= start of the first occurrence of target in buf, or -1.
@[direct_array_access]
pub fn find_byte_swar(buf []u8, start int, target u8) int {
	if start < 0 {
		return -1
	}
	mut i := start
	n := buf.len
	splat := splat_byte(target)
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		if has_byte(w, splat) {
			for k in 0 .. 8 {
				if buf[i + k] == target {
					return i + k
				}
			}
		}
		i += 8
	}
	for i < n {
		if buf[i] == target {
			return i
		}
		i++
	}
	return -1
}

// find_any_byte2 returns the first index >= start where buf[i] is b0 or b1, or -1.
@[direct_array_access]
pub fn find_any_byte2(buf []u8, start int, b0 u8, b1 u8) int {
	if start < 0 {
		return -1
	}
	mut i := start
	n := buf.len
	s0 := splat_byte(b0)
	s1 := splat_byte(b1)
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		if has_byte(w, s0) || has_byte(w, s1) {
			for k in 0 .. 8 {
				c := buf[i + k]
				if c == b0 || c == b1 {
					return i + k
				}
			}
		}
		i += 8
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

// find_any_byte3 returns the first index >= start where buf[i] is b0, b1, or b2, or -1.
@[direct_array_access]
pub fn find_any_byte3(buf []u8, start int, b0 u8, b1 u8, b2 u8) int {
	if start < 0 {
		return -1
	}
	mut i := start
	n := buf.len
	s0 := splat_byte(b0)
	s1 := splat_byte(b1)
	s2 := splat_byte(b2)
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		if has_byte(w, s0) || has_byte(w, s1) || has_byte(w, s2) {
			for k in 0 .. 8 {
				c := buf[i + k]
				if c == b0 || c == b1 || c == b2 {
					return i + k
				}
			}
		}
		i += 8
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

// find_any_byte4 returns the first index >= start where buf[i] is b0, b1, b2, or b3, or -1.
@[direct_array_access]
pub fn find_any_byte4(buf []u8, start int, b0 u8, b1 u8, b2 u8, b3 u8) int {
	if start < 0 {
		return -1
	}
	mut i := start
	n := buf.len
	s0 := splat_byte(b0)
	s1 := splat_byte(b1)
	s2 := splat_byte(b2)
	s3 := splat_byte(b3)
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		if has_byte(w, s0) || has_byte(w, s1) || has_byte(w, s2) || has_byte(w, s3) {
			for k in 0 .. 8 {
				c := buf[i + k]
				if c == b0 || c == b1 || c == b2 || c == b3 {
					return i + k
				}
			}
		}
		i += 8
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

// find_newline_swar finds the first candidate ECMAScript line terminator byte
// ('\n', '\r', or 0xE2 which leads UTF-8 U+2028/U+2029) at or after start, or -1.
@[direct_array_access; inline]
pub fn find_newline_swar(buf []u8, start int) int {
	return find_any_byte3(buf, start, `\n`, `\r`, 0xe2)
}

// count_byte_swar counts occurrences of target in buf using 8-byte SWAR.
@[direct_array_access]
pub fn count_byte_swar(buf []u8, target u8) int {
	mut count := 0
	mut i := 0
	n := buf.len
	splat := splat_byte(target)
	for i + 8 <= n {
		w := load_u64_le(buf, i)
		mut eq := zero_byte_mask(w ^ splat)
		for eq != 0 {
			count++
			eq &= eq - 1
		}
		i += 8
	}
	for i < n {
		if buf[i] == target {
			count++
		}
		i++
	}
	return count
}

// is_ascii_swar returns true if all bytes in buf have bit 7 clear (< 0x80).
@[direct_array_access]
pub fn is_ascii_swar(buf []u8) bool {
	mut i := 0
	n := buf.len
	for i + 8 <= n {
		if (load_u64_le(buf, i) & swar_highs) != 0 {
			return false
		}
		i += 8
	}
	for i < n {
		if buf[i] >= 0x80 {
			return false
		}
		i++
	}
	return true
}

// bytes_equal_swar compares two equal-length or arbitrary byte slices using 8-byte loads.
@[direct_array_access]
pub fn bytes_equal_swar(a []u8, b []u8) bool {
	n := a.len
	if n != b.len {
		return false
	}
	mut i := 0
	for i + 8 <= n {
		if load_u64_le(a, i) != load_u64_le(b, i) {
			return false
		}
		i += 8
	}
	for i < n {
		if a[i] != b[i] {
			return false
		}
		i++
	}
	return true
}
