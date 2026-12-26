module lsp

import ast
import diag
import fs
import module as tsmod
import strings

pub enum PositionEncoding as u8 {
	utf16
	utf8
}

pub struct LspPosition {
pub:
	line      int
	character int
}

pub struct LspRange {
pub:
	start LspPosition
	end   LspPosition
}

pub struct LspLocation {
pub:
	uri   string
	range LspRange
}

pub fn (p LspPosition) to_json() string {
	return json_obj([
		JsonField{'line', p.line.str()},
		JsonField{'character', p.character.str()},
	])
}

pub fn (r LspRange) to_json() string {
	return json_obj([
		JsonField{'start', r.start.to_json()},
		JsonField{'end', r.end.to_json()},
	])
}

pub fn (l LspLocation) to_json() string {
	return json_obj([
		JsonField{'uri', json_str(l.uri)},
		JsonField{'range', l.range.to_json()},
	])
}

pub fn parse_lsp_position(val tsmod.JsonValue) LspPosition {
	mut line := 0
	mut ch := 0
	if lv := val.get('line') {
		line = int(lv.num_val)
	}
	if cv := val.get('character') {
		ch = int(cv.num_val)
	}
	return LspPosition{
		line:      if line < 0 { 0 } else { line }
		character: if ch < 0 { 0 } else { ch }
	}
}

pub fn parse_lsp_range(val tsmod.JsonValue) LspRange {
	s := if sv := val.get('start') { parse_lsp_position(sv) } else { LspPosition{} }
	e := if ev := val.get('end') { parse_lsp_position(ev) } else { LspPosition{} }
	return LspRange{
		start: s
		end:   e
	}
}

// ── URI <-> Normalized File Path ──────────────────────────────────────────────

pub fn uri_to_path(uri string) string {
	if !uri.starts_with('file://') {
		return fs.normalize_path(uri)
	}
	mut rest := uri['file://'.len..]
	if rest.starts_with('localhost/') {
		rest = rest['localhost'.len..]
	}
	decoded := percent_decode(rest)
	// On Windows file:///C:/foo -> C:/foo
	if decoded.len >= 3 && decoded[0] == `/` && fs.is_volume_char(decoded[1]) && decoded[2] == `:` {
		return fs.normalize_path(decoded[1..])
	}
	return fs.normalize_path(decoded)
}

pub fn path_to_uri(path string) string {
	norm := fs.normalize_slashes(fs.normalize_path(path))
	if norm.starts_with('file://') {
		return norm
	}
	mut prefix := 'file://'
	mut p := norm
	if p.len >= 2 && fs.is_volume_char(p[0]) && p[1] == `:` {
		prefix = 'file:///'
	} else if !p.starts_with('/') {
		prefix = 'file:///'
	}
	return prefix + percent_encode_path(p)
}

fn hex_val(c u8) int {
	if c >= `0` && c <= `9` {
		return int(c - `0`)
	}
	if c >= `a` && c <= `f` {
		return int(c - `a`) + 10
	}
	if c >= `A` && c <= `F` {
		return int(c - `A`) + 10
	}
	return -1
}

fn percent_decode(s string) string {
	if !s.contains('%') {
		return s
	}
	mut out := []u8{cap: s.len}
	mut i := 0
	for i < s.len {
		if s[i] == `%` && i + 2 < s.len {
			h1 := hex_val(s[i + 1])
			h2 := hex_val(s[i + 2])
			if h1 >= 0 && h2 >= 0 {
				out << u8((h1 << 4) | h2)
				i += 3
				continue
			}
		}
		out << s[i]
		i++
	}
	return out.bytestr()
}

fn percent_encode_path(s string) string {
	mut sb := strings.new_builder(s.len + 8)
	hex := '0123456789ABCDEF'
	for i in 0 .. s.len {
		c := s[i]
		is_unreserved := (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`)
			|| (c >= `0` && c <= `9`) || c == `/` || c == `-` || c == `_`
			|| c == `.` || c == `~` || c == `:`
		if is_unreserved {
			sb.write_u8(c)
		} else {
			sb.write_u8(`%`)
			sb.write_u8(hex[c >> 4])
			sb.write_u8(hex[c & 0x0F])
		}
	}
	return unsafe { sb.str_and_free() }
}

// ── LineMap Offset Conversions ────────────────────────────────────────────────

pub fn offset_to_lsp_pos(text string, lm &diag.LineMap, offset int, enc PositionEncoding) LspPosition {
	clamped := if offset < 0 {
		0
	} else if offset > text.len {
		text.len
	} else {
		offset
	}
	if enc == .utf8 {
		l, c := lm.line_and_utf8_column(clamped)
		return LspPosition{
			line:      l
			character: c
		}
	}
	l, c := lm.line_and_utf16_column(text, clamped)
	return LspPosition{
		line:      l
		character: c
	}
}

pub fn lsp_pos_to_offset(text string, lm &diag.LineMap, pos LspPosition, enc PositionEncoding) int {
	if enc == .utf8 {
		off := lm.position_of_line_and_utf8_column(pos.line, pos.character)
		return if off < 0 {
			0
		} else if off > text.len {
			text.len
		} else {
			off
		}
	}
	return lm.position_of_line_and_utf16_column(text, pos.line, pos.character)
}

pub fn span_to_lsp_range(text string, lm &diag.LineMap, start int, end int, enc PositionEncoding) LspRange {
	s := if start < 0 {
		0
	} else if start > text.len {
		text.len
	} else {
		start
	}
	e := if end < s {
		s
	} else if end > text.len {
		text.len
	} else {
		end
	}
	return LspRange{
		start: offset_to_lsp_pos(text, lm, s, enc)
		end:   offset_to_lsp_pos(text, lm, e, enc)
	}
}

pub fn text_range_to_lsp_range(sf &ast.SourceFileData, r ast.TextRange, enc PositionEncoding) LspRange {
	return span_to_lsp_range(sf.text, &sf.line_map, int(r.pos), int(r.end), enc)
}

// ── Incremental Document Content Changes ──────────────────────────────────────

pub struct ContentChangeEvent {
pub:
	has_range bool
	range     LspRange
	text      string
}

pub fn parse_content_changes(arr tsmod.JsonValue) []ContentChangeEvent {
	if arr.kind != .array_kind {
		return []ContentChangeEvent{}
	}
	mut out := []ContentChangeEvent{cap: arr.elements.len}
	for el in arr.elements {
		txt := if tv := el.get('text') { tv.as_string() } else { '' }
		if rv := el.get('range') {
			if rv.kind == .object_kind {
				out << ContentChangeEvent{
					has_range: true
					range:     parse_lsp_range(rv)
					text:      txt
				}
				continue
			}
		}
		out << ContentChangeEvent{
			has_range: false
			text:      txt
		}
	}
	return out
}

pub fn apply_content_changes(initial_text string, changes []ContentChangeEvent, enc PositionEncoding) string {
	mut cur := initial_text
	for ch in changes {
		if !ch.has_range {
			cur = ch.text
			continue
		}
		lm := diag.new_line_map(cur)
		start_off := lsp_pos_to_offset(cur, &lm, ch.range.start, enc)
		end_off := lsp_pos_to_offset(cur, &lm, ch.range.end, enc)
		lo := if start_off < 0 {
			0
		} else if start_off > cur.len {
			cur.len
		} else {
			start_off
		}
		hi := if end_off < lo {
			lo
		} else if end_off > cur.len {
			cur.len
		} else {
			end_off
		}
		cur = cur[..lo] + ch.text + cur[hi..]
	}
	return cur
}
