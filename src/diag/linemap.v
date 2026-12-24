module diag

import mem

pub struct LineMap {
pub:
	line_starts []i32
	is_ascii    bool
}

// new_line_map builds an ECMAScript LineMap using u64 SWAR newline scanning.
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

// new_line_map_bytes builds an ECMAScript LineMap over raw UTF-8 byte slice `buf`.
@[direct_array_access]
pub fn new_line_map_bytes(buf []u8) LineMap {
	n := buf.len
	approx_lines := if n > 64 { mem.count_byte_swar(buf, `\n`) + 1 } else { 8 }
	mut starts := []i32{cap: approx_lines}
	starts << 0
	mut ascii := true
	mut pos := 0
	for pos < n {
		hit := mem.find_newline_swar(buf, pos)
		if hit < 0 {
			break
		}
		b := buf[hit]
		if b == `\n` {
			pos = hit + 1
			starts << i32(pos)
		} else if b == `\r` {
			if hit + 1 < n && buf[hit + 1] == `\n` {
				pos = hit + 2
			} else {
				pos = hit + 1
			}
			starts << i32(pos)
		} else {
			// 0xE2: check for U+2028 (E2 80 A8) or U+2029 (E2 80 A9)
			ascii = false
			if hit + 2 < n && buf[hit + 1] == 0x80 && (buf[hit + 2] == 0xa8 || buf[hit + 2] == 0xa9) {
				pos = hit + 3
				starts << i32(pos)
			} else {
				pos = hit + 1
			}
		}
	}
	if ascii {
		ascii = mem.is_ascii_swar(buf)
	}
	return LineMap{
		line_starts: starts
		is_ascii:    ascii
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
@[direct_array_access]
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
@[direct_array_access; inline]
pub fn (lm &LineMap) line_and_utf8_column(pos int) (int, int) {
	line := lm.line_of_position(pos)
	col := pos - int(lm.line_starts[line])
	return line, if col < 0 { 0 } else { col }
}

// line_and_utf16_column returns the 0-based `(line, utf16_col)` at byte offset `pos`.
@[direct_array_access]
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
@[direct_array_access; inline]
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
