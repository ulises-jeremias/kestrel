module diag

import math.bits
import mem
import simd

pub struct LineMap {
pub:
	line_starts          []i32
	is_ascii             bool
	has_non_ascii_bounds bool
	first_non_ascii_line i32
	last_non_ascii_line  i32
}

// new_line_map builds an ECMAScript LineMap using single-pass fused SIMD newline scanning.
// Recognizes '\n', '\r', '\r\n' (as a single break), U+2028 (LS), and U+2029 (PS).
pub fn new_line_map(text string) LineMap {
	if text == '' {
		return LineMap{
			line_starts: [i32(0)]
			is_ascii:    true
		}
	}
	view := unsafe {
		array{
			data:         text.str
			len:          text.len
			cap:          text.len
			element_size: 1
			flags:        .is_slice | .noscan_data
		}
	}
	return new_line_map_bytes(view)
}

@[direct_array_access; inline]
fn process_linemap_chunk_slow(buf []u8, n int, pos int, nl u16, cr u16, e2 u16, mut starts []i32) int {
	mut next_pos := pos + 16
	mut mask := nl | cr | e2
	for mask != 0 {
		k := bits.trailing_zeros_16(mask)
		idx := pos + k
		bit := u16(1) << k
		if (nl & bit) != 0 {
			starts << i32(idx + 1)
			mask &= mask - 1
		} else if (cr & bit) != 0 {
			if idx + 1 < n && buf[idx + 1] == `\n` {
				end_pos := idx + 2
				starts << i32(end_pos)
				if end_pos > next_pos {
					next_pos = end_pos
				}
				if k + 1 < 16 {
					mask &= u16(~(u32(3) << k))
				} else {
					mask &= mask - 1
				}
			} else {
				starts << i32(idx + 1)
				mask &= mask - 1
			}
		} else {
			// 0xE2: U+2028 (E2 80 A8) or U+2029 (E2 80 A9)
			if idx + 2 < n && buf[idx + 1] == 0x80 && (buf[idx + 2] == 0xa8 || buf[idx + 2] == 0xa9) {
				end_pos := idx + 3
				starts << i32(end_pos)
				if end_pos > next_pos {
					next_pos = end_pos
				}
			}
			mask &= mask - 1
		}
	}
	return next_pos
}

// new_line_map_bytes builds an ECMAScript LineMap over raw UTF-8 byte slice `buf`
// in a single fused 32-byte SIMD pass (collecting line starts and ASCII status simultaneously).
@[direct_array_access]
pub fn new_line_map_bytes(buf []u8) LineMap {
	n := buf.len
	approx_lines := if n > 64 { n / 32 + 8 } else { 8 }
	mut starts := []i32{cap: approx_lines}
	starts << 0
	mut pos := 0
	mut hi_acc := simd.U8x32{}
	s_zero := simd.I8x32{}
	if n >= 32 {
		snl := simd.splat_u8x32(`\n`)
		scr := simd.splat_u8x32(`\r`)
		se2 := simd.splat_u8x32(0xe2)
		for pos + 32 <= n {
			v := mem.load_u8x32(buf, pos)
			hi_acc = hi_acc.or(v)
			sp := v.eq(scr).or(v.eq(se2)).bitmask()
			if _likely_(sp == 0) {
				mut nl := v.eq(snl).bitmask()
				for nl != 0 {
					k := bits.trailing_zeros_32(nl)
					starts << i32(pos + k + 1)
					nl &= nl - 1
				}
				pos += 32
				continue
			}
			end_chunk := pos + 32
			for pos < end_chunk {
				b := buf[pos]
				if b == `\n` {
					pos++
					starts << i32(pos)
				} else if b == `\r` {
					if pos + 1 < n && buf[pos + 1] == `\n` {
						pos += 2
					} else {
						pos++
					}
					starts << i32(pos)
				} else if b == 0xe2 && pos + 2 < n && buf[pos + 1] == 0x80
					&& (buf[pos + 2] == 0xa8 || buf[pos + 2] == 0xa9) {
					pos += 3
					starts << i32(pos)
				} else {
					pos++
				}
			}
		}
	}
	mut hi_acc16 := simd.U8x16{}
	s_zero16 := simd.I8x16{}
	if n - pos >= 16 {
		snl16 := mem.splat_u8x16_fast(`\n`)
		scr16 := mem.splat_u8x16_fast(`\r`)
		se216 := mem.splat_u8x16_fast(0xe2)
		for pos + 16 <= n {
			v := mem.load_u8x16(buf, pos)
			hi_acc16 = hi_acc16.or(v)
			nl := v.eq(snl16).bitmask()
			cr := v.eq(scr16).bitmask()
			e2 := v.eq(se216).bitmask()
			if (cr | e2) == 0 {
				mut m := nl
				for m != 0 {
					k := bits.trailing_zeros_16(m)
					starts << i32(pos + k + 1)
					m &= m - 1
				}
				pos += 16
				continue
			}
			pos = process_linemap_chunk_slow(buf, n, pos, nl, cr, e2, mut starts)
		}
	}
	mut ascii := !hi_acc.to_i8x32().lt(s_zero).any() && !hi_acc16.to_i8x16().lt(s_zero16).any()
	for pos < n {
		b := buf[pos]
		if b >= 0x80 {
			ascii = false
		}
		if b == `\n` {
			pos++
			starts << i32(pos)
		} else if b == `\r` {
			if pos + 1 < n && buf[pos + 1] == `\n` {
				pos += 2
			} else {
				pos++
			}
			starts << i32(pos)
		} else if b == 0xe2 && pos + 2 < n && buf[pos + 1] == 0x80
			&& (buf[pos + 2] == 0xa8 || buf[pos + 2] == 0xa9) {
			pos += 3
			starts << i32(pos)
		} else {
			pos++
		}
	}
	mut first_na := i32(0)
	mut last_na := i32(0)
	if _unlikely_(!ascii) {
		first_na, last_na = compute_non_ascii_line_bounds(buf, starts)
	}
	return LineMap{
		line_starts:          starts
		is_ascii:             ascii
		has_non_ascii_bounds: !ascii
		first_non_ascii_line: first_na
		last_non_ascii_line:  last_na
	}
}

@[direct_array_access]
fn line_of_pos_in_starts(starts []i32, pos int) int {
	if starts.len == 0 {
		return 0
	}
	mut lo := 0
	mut hi := starts.len
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		if int(starts[mid]) <= pos {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return if lo > 0 { lo - 1 } else { 0 }
}

@[direct_array_access; noinline]
fn compute_non_ascii_line_bounds(buf []u8, starts []i32) (i32, i32) {
	n := buf.len
	s_zero := simd.I8x32{}
	mut first_pos := -1
	mut p := 0
	for p + 32 <= n {
		v := mem.load_u8x32(buf, p)
		m := v.to_i8x32().lt(s_zero).bitmask()
		if m != 0 {
			first_pos = p + bits.trailing_zeros_32(m)
			break
		}
		p += 32
	}
	if first_pos < 0 {
		for p < n {
			if buf[p] >= 0x80 {
				first_pos = p
				break
			}
			p++
		}
	}
	if first_pos < 0 {
		return i32(0), i32(-1)
	}
	mut last_pos := -1
	mut q := n
	for q - 32 >= first_pos {
		q -= 32
		v := mem.load_u8x32(buf, q)
		m := v.to_i8x32().lt(s_zero).bitmask()
		if m != 0 {
			last_pos = q + 31 - bits.leading_zeros_32(m)
			break
		}
	}
	if last_pos < 0 {
		for q > first_pos {
			q--
			if buf[q] >= 0x80 {
				last_pos = q
				break
			}
		}
	}
	if last_pos < first_pos {
		last_pos = first_pos
	}
	return i32(line_of_pos_in_starts(starts, first_pos)), i32(line_of_pos_in_starts(starts,
		last_pos))
}

// is_line_known_ascii reports whether 0-based `line` is guaranteed pure ASCII.
@[inline; noalloc]
pub fn (lm &LineMap) is_line_known_ascii(line int) bool {
	if lm.is_ascii {
		return true
	}
	if !lm.has_non_ascii_bounds {
		return false
	}
	return line < int(lm.first_non_ascii_line) || line > int(lm.last_non_ascii_line)
}

// ensure_non_ascii_bounds populates first/last non-ASCII line bounds if cleared by an upstream copy.
pub fn (mut lm LineMap) ensure_non_ascii_bounds(text string) {
	if lm.is_ascii || lm.has_non_ascii_bounds || text.len == 0 || lm.line_starts.len == 0 {
		return
	}
	view := unsafe {
		array{
			data:         text.str
			len:          text.len
			cap:          text.len
			element_size: 1
			flags:        .is_slice | .noscan_data
		}
	}
	first_na, last_na := compute_non_ascii_line_bounds(view, lm.line_starts)
	lm = LineMap{
		line_starts:          lm.line_starts
		is_ascii:             lm.is_ascii
		has_non_ascii_bounds: true
		first_non_ascii_line: first_na
		last_non_ascii_line:  last_na
	}
}

// line_count returns the number of lines indexed in this LineMap.
@[inline; noalloc]
pub fn (lm &LineMap) line_count() int {
	return lm.line_starts.len
}

// free releases the line_starts slice buffer.
pub fn (mut lm LineMap) free() {
	unsafe {
		lm.line_starts.free()
	}
}

// line_of_position returns the 0-based line number for byte offset pos.
@[direct_array_access; noalloc]
pub fn (lm &LineMap) line_of_position(pos int) int {
	if lm.line_starts.len == 0 {
		return 0
	}
	mut lo := 0
	mut hi := lm.line_starts.len
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		if int(lm.line_starts[mid]) <= pos {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return if lo > 0 { lo - 1 } else { 0 }
}

// line_and_utf8_column returns the 0-based `(line, utf8_col)` at byte offset `pos`.
@[direct_array_access; inline; noalloc]
pub fn (lm &LineMap) line_and_utf8_column(pos int) (int, int) {
	line := lm.line_of_position(pos)
	col := pos - int(lm.line_starts[line])
	return line, if col < 0 { 0 } else { col }
}

// line_and_utf16_column returns the 0-based `(line, utf16_col)` at byte offset `pos`.
@[direct_array_access; noalloc]
pub fn (lm &LineMap) line_and_utf16_column(text string, pos int) (int, int) {
	clamped := if pos < 0 {
		0
	} else if pos > text.len {
		text.len
	} else {
		pos
	}
	line := lm.line_of_position(clamped)
	line_start := int(lm.line_starts[line])
	if clamped <= line_start {
		return line, 0
	}
	if lm.is_ascii {
		return line, clamped - line_start
	}
	return line, utf16_len_slice(text, line_start, clamped)
}

// position_of_line_and_utf8_column maps 0-based `(line, utf8_col)` back to a byte offset.
@[direct_array_access; inline; noalloc]
pub fn (lm &LineMap) position_of_line_and_utf8_column(line int, col int) int {
	if lm.line_starts.len == 0 {
		return 0
	}
	clamped_line := if line < 0 {
		0
	} else if line >= lm.line_starts.len {
		lm.line_starts.len - 1
	} else {
		line
	}
	return int(lm.line_starts[clamped_line]) + col
}

// position_of_line_and_utf16_column maps 0-based `(line, utf16_col)` back to a byte offset.
@[direct_array_access]
pub fn (lm &LineMap) position_of_line_and_utf16_column(text string, line int, col int) int {
	if lm.line_starts.len == 0 {
		return 0
	}
	clamped_line := if line < 0 {
		0
	} else if line >= lm.line_starts.len {
		lm.line_starts.len - 1
	} else {
		line
	}
	line_start := int(lm.line_starts[clamped_line])
	if col <= 0 {
		return line_start
	}
	mut line_end := text.len
	if clamped_line + 1 < lm.line_starts.len {
		line_end = int(lm.line_starts[clamped_line + 1])
	}
	if lm.is_ascii {
		pos := line_start + col
		return if pos > line_end { line_end } else { pos }
	}
	mut i := line_start
	mut utf16_pos := 0
	for i < line_end && utf16_pos < col {
		cp, sz := decode_utf8_at(text, i)
		units := if cp >= 0x10000 { 2 } else { 1 }
		if utf16_pos + units > col {
			break
		}
		utf16_pos += units
		i += sz
	}
	return i
}

// line_bounds returns the clamped `[start, end)` byte range of 0-based `line`.
@[direct_array_access]
pub fn (lm &LineMap) line_bounds(text_len int, line int) (int, int) {
	if lm.line_starts.len == 0 || line < 0 || line >= lm.line_starts.len {
		return 0, 0
	}
	raw_start := int(lm.line_starts[line])
	start := if raw_start < 0 {
		0
	} else if raw_start > text_len {
		text_len
	} else {
		raw_start
	}
	raw_end := if line + 1 < lm.line_starts.len { int(lm.line_starts[line + 1]) } else { text_len }
	end := if raw_end < start {
		start
	} else if raw_end > text_len {
		text_len
	} else {
		raw_end
	}
	return start, end
}

// decode_utf8_at decodes one UTF-8 codepoint starting at byte offset i.
// Returns (codepoint, byte_length). Invalid sequences return (0xfffd, 1).
@[direct_array_access; inline]
pub fn decode_utf8_at(s string, i int) (u32, int) {
	if i >= s.len {
		return 0, 0
	}
	b0 := s[i]
	if b0 < 0x80 {
		return u32(b0), 1
	}
	if (b0 & 0xe0) == 0xc0 && i + 1 < s.len {
		b1 := s[i + 1]
		if (b1 & 0xc0) == 0x80 {
			cp := (u32(b0 & 0x1f) << 6) | u32(b1 & 0x3f)
			if cp >= 0x80 {
				return cp, 2
			}
		}
	} else if (b0 & 0xf0) == 0xe0 && i + 2 < s.len {
		b1 := s[i + 1]
		b2 := s[i + 2]
		if (b1 & 0xc0) == 0x80 && (b2 & 0xc0) == 0x80 {
			cp := (u32(b0 & 0x0f) << 12) | (u32(b1 & 0x3f) << 6) | u32(b2 & 0x3f)
			if cp >= 0x800 && !(cp >= 0xd800 && cp <= 0xdfff) {
				return cp, 3
			}
		}
	} else if (b0 & 0xf8) == 0xf0 && i + 3 < s.len {
		b1 := s[i + 1]
		b2 := s[i + 2]
		b3 := s[i + 3]
		if (b1 & 0xc0) == 0x80 && (b2 & 0xc0) == 0x80 && (b3 & 0xc0) == 0x80 {
			cp := (u32(b0 & 0x07) << 18) | (u32(b1 & 0x3f) << 12) | (u32(b2 & 0x3f) << 6) | u32(b3 & 0x3f)
			if cp >= 0x10000 && cp <= 0x10ffff {
				return cp, 4
			}
		}
	}
	return u32(0xfffd), 1
}

// utf16_len_slice counts UTF-16 code units across `s[start..end]`.
@[direct_array_access]
pub fn utf16_len_slice(s string, start int, end int) int {
	lo := if start < 0 { 0 } else { start }
	hi := if end > s.len { s.len } else { end }
	if hi <= lo {
		return 0
	}
	// Fast ASCII prefix scan
	mut i := lo
	for i < hi && s[i] < 0x80 {
		i++
	}
	if i == hi {
		return hi - lo
	}
	mut units := i - lo
	for i < hi {
		cp, sz := decode_utf8_at(s, i)
		if sz == 0 {
			break
		}
		units += if cp >= 0x10000 { 2 } else { 1 }
		i += sz
	}
	return units
}

// utf16_len counts UTF-16 code units across string `s`.
@[inline]
pub fn utf16_len(s string) int {
	return utf16_len_slice(s, 0, s.len)
}
