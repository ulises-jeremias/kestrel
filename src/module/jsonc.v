module module

import diag
import mem
import strconv

pub enum JsonKind as u8 {
	not_present = 0
	null_kind   = 1
	bool_kind   = 2
	number_kind = 3
	string_kind = 4
	array_kind  = 5
	object_kind = 6
}

pub fn (k JsonKind) str() string {
	return match k {
		.not_present { 'undefined' }
		.null_kind { 'null' }
		.bool_kind { 'boolean' }
		.number_kind { 'number' }
		.string_kind { 'string' }
		.array_kind { 'array' }
		.object_kind { 'object' }
	}
}

pub struct JsonProperty {
pub mut:
	key     string
	key_pos i32
	key_end i32
	value   JsonValue
}

pub struct JsonValue {
pub mut:
	kind       JsonKind = .not_present
	pos        i32
	end        i32
	bool_val   bool
	num_val    f64
	str_val    string
	elements   []JsonValue
	properties []JsonProperty
}

pub fn (v &JsonValue) is_present() bool {
	return v.kind != .not_present
}

pub fn (v &JsonValue) is_null() bool {
	return v.kind == .null_kind
}

pub fn (v &JsonValue) is_falsy() bool {
	return match v.kind {
		.not_present, .null_kind { true }
		.bool_kind { !v.bool_val }
		.number_kind { v.num_val == 0.0 }
		.string_kind { v.str_val.len == 0 }
		else { false }
	}
}

pub fn (v &JsonValue) get(key string) ?JsonValue {
	if v.kind != .object_kind {
		return none
	}
	for i := v.properties.len - 1; i >= 0; i-- {
		if v.properties[i].key == key {
			return v.properties[i].value
		}
	}
	return none
}

pub fn (v &JsonValue) get_prop(key string) ?JsonProperty {
	if v.kind != .object_kind {
		return none
	}
	for i := v.properties.len - 1; i >= 0; i-- {
		if v.properties[i].key == key {
			return v.properties[i]
		}
	}
	return none
}

pub fn (v &JsonValue) has(key string) bool {
	if v.kind != .object_kind {
		return false
	}
	for p in v.properties {
		if p.key == key {
			return true
		}
	}
	return false
}

pub fn (mut v JsonValue) set_prop(key string, val JsonValue) {
	if v.kind != .object_kind {
		v.kind = .object_kind
	}
	for i in 0 .. v.properties.len {
		if v.properties[i].key == key {
			v.properties[i].value = val
			return
		}
	}
	v.properties << JsonProperty{
		key:   key
		value: val
	}
}

pub fn (v &JsonValue) as_string() string {
	if v.kind == .string_kind {
		return v.str_val
	}
	return ''
}

pub fn (v &JsonValue) as_bool() bool {
	if v.kind == .bool_kind {
		return v.bool_val
	}
	return false
}

pub fn (v &JsonValue) as_number() f64 {
	if v.kind == .number_kind {
		return v.num_val
	}
	return 0.0
}

pub fn (v &JsonValue) as_array() []JsonValue {
	if v.kind == .array_kind {
		return v.elements
	}
	return []JsonValue{}
}

pub fn (v &JsonValue) as_properties() []JsonProperty {
	if v.kind == .object_kind {
		return v.properties
	}
	return []JsonProperty{}
}

pub fn (v &JsonValue) stringify() string {
	mut out := []u8{cap: 64}
	v.write_json(mut out)
	return out.bytestr()
}

fn (v &JsonValue) write_json(mut out []u8) {
	match v.kind {
		.not_present, .null_kind {
			append_str(mut out, 'null')
		}
		.bool_kind {
			if v.bool_val {
				append_str(mut out, 'true')
			} else {
				append_str(mut out, 'false')
			}
		}
		.number_kind {
			append_str(mut out, '${v.num_val}')
		}
		.string_kind {
			write_json_string(mut out, v.str_val)
		}
		.array_kind {
			out << `[`
			for i, elem in v.elements {
				if i > 0 {
					out << `,`
				}
				elem.write_json(mut out)
			}
			out << `]`
		}
		.object_kind {
			out << `{`
			for i, prop in v.properties {
				if i > 0 {
					out << `,`
				}
				write_json_string(mut out, prop.key)
				out << `:`
				prop.value.write_json(mut out)
			}
			out << `}`
		}
	}
}

fn append_str(mut out []u8, s string) {
	for i in 0 .. s.len {
		out << s[i]
	}
}

fn write_json_string(mut out []u8, s string) {
	out << `"`
	for i in 0 .. s.len {
		c := s[i]
		match c {
			`"` {
				out << `\\`
				out << `"`
			}
			`\\` {
				out << `\\`
				out << `\\`
			}
			`\b` {
				out << `\\`
				out << `b`
			}
			`\f` {
				out << `\\`
				out << `f`
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\r` {
				out << `\\`
				out << `r`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			else {
				if c < 0x20 {
					append_str(mut out, '\\u00')
					hex := '0123456789abcdef'
					out << hex[c >> 4]
					out << hex[c & 0x0f]
				} else {
					out << c
				}
			}
		}
	}
	out << `"`
}

pub struct JsonParseOptions {
pub:
	allow_comments        bool = true
	allow_trailing_commas bool = true
	allow_duplicate_keys  bool = true
	file_id               mem.FileId
	file_name             string
}

pub struct JsonParseResult {
pub mut:
	root        JsonValue
	diagnostics []diag.Diagnostic
}

pub fn (r &JsonParseResult) has_errors() bool {
	return r.diagnostics.len > 0
}

pub fn free_json_value(mut v JsonValue) {
	if v.kind == .string_kind {
		if v.str_val.len > 0 {
			unsafe { v.str_val.free() }
		}
		v.str_val = ''
	} else if v.kind == .array_kind {
		for i in 0 .. v.elements.len {
			free_json_value(mut v.elements[i])
		}
		if v.elements.cap > 0 {
			unsafe { v.elements.free() }
		}
		v.elements = []JsonValue{}
	} else if v.kind == .object_kind {
		for i in 0 .. v.properties.len {
			if v.properties[i].key.len > 0 {
				unsafe { v.properties[i].key.free() }
			}
			free_json_value(mut v.properties[i].value)
		}
		if v.properties.cap > 0 {
			unsafe { v.properties.free() }
		}
		v.properties = []JsonProperty{}
	}
	v.kind = .not_present
}

pub fn parse_jsonc(text string, opts JsonParseOptions) JsonParseResult {
	buf := unsafe {
		array{
			data:         text.str
			len:          text.len
			cap:          text.len
			element_size: 1
			flags:        .is_slice | .noscan_data
		}
	}
	mut p := JsoncParser{
		buf:  buf
		n:    buf.len
		opts: opts
	}
	// Skip UTF-8 BOM if present
	if p.n >= 3 && p.buf[0] == 0xef && p.buf[1] == 0xbb && p.buf[2] == 0xbf {
		p.pos = 3
	}
	p.skip_trivia()
	if p.pos >= p.n {
		return JsonParseResult{
			root:        JsonValue{
				kind: .not_present
				pos:  i32(p.pos)
				end:  i32(p.pos)
			}
			diagnostics: p.diags
		}
	}
	root := p.parse_value()
	p.skip_trivia()
	if p.pos < p.n {
		p.emit_error(i32(p.pos), i32(p.n - p.pos), 1012)
	}
	return JsonParseResult{
		root:        root
		diagnostics: p.diags
	}
}

pub fn parse_strict_json(text string, file_name string) JsonParseResult {
	return parse_jsonc(text, JsonParseOptions{
		allow_comments:        false
		allow_trailing_commas: false
		allow_duplicate_keys:  true
		file_name:             file_name
	})
}

struct JsoncParser {
	buf  []u8
	n    int
	opts JsonParseOptions
mut:
	pos   int
	depth int
	diags []diag.Diagnostic
}

const max_json_depth = 512

fn (mut p JsoncParser) emit_error(start i32, length i32, code u32, args ...string) {
	len := if length <= 0 { i32(1) } else { length }
	p.diags << diag.new_diagnostic_by_code(p.opts.file_id, p.opts.file_name, start, len,
		code, ...args)
}

@[direct_array_access]
fn (mut p JsoncParser) skip_trivia() {
	for p.pos < p.n {
		c := p.buf[p.pos]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			p.pos++
			continue
		}
		if c == `/` && p.pos + 1 < p.n {
			next := p.buf[p.pos + 1]
			if next == `/` {
				if !p.opts.allow_comments {
					p.emit_error(i32(p.pos), 2, 1012)
				}
				p.pos += 2
				mut scan := p.pos
				for {
					nl, _ := mem.find_newline_simd(p.buf, scan)
					if nl < 0 {
						p.pos = p.n
						break
					}
					if p.buf[nl] == 0xe2 {
						scan = nl + 1
						continue
					}
					p.pos = nl
					break
				}
				continue
			}
			if next == `*` {
				if !p.opts.allow_comments {
					p.emit_error(i32(p.pos), 2, 1012)
				}
				comment_start := p.pos
				p.pos += 2
				mut closed := false
				for p.pos + 1 < p.n {
					star := mem.find_byte_simd(p.buf, p.pos, `*`)
					if star < 0 || star + 1 >= p.n {
						p.pos = p.n
						break
					}
					if p.buf[star + 1] == `/` {
						p.pos = star + 2
						closed = true
						break
					}
					p.pos = star + 1
				}
				if !closed {
					p.pos = p.n
					p.emit_error(i32(comment_start), 2, 1010)
				}
				continue
			}
		}
		break
	}
}

@[direct_array_access]
fn (mut p JsoncParser) parse_value() JsonValue {
	p.skip_trivia()
	if p.pos >= p.n {
		p.emit_error(i32(p.n), 1, 1012)
		return JsonValue{
			kind: .null_kind
			pos:  i32(p.n)
			end:  i32(p.n)
		}
	}
	if p.depth >= max_json_depth {
		p.emit_error(i32(p.pos), 1, 1012)
		p.pos = p.n
		return JsonValue{
			kind: .null_kind
			pos:  i32(p.pos)
			end:  i32(p.pos)
		}
	}
	p.depth++
	defer {
		p.depth--
	}

	c := p.buf[p.pos]
	match c {
		`{` {
			return p.parse_object()
		}
		`[` {
			return p.parse_array()
		}
		`"` {
			start := p.pos
			s := p.parse_string()
			return JsonValue{
				kind:    .string_kind
				pos:     i32(start)
				end:     i32(p.pos)
				str_val: s
			}
		}
		`t` {
			start := p.pos
			if p.pos + 4 <= p.n && p.buf[p.pos + 1] == `r` && p.buf[p.pos + 2] == `u`
				&& p.buf[p.pos + 3] == `e` && (p.pos + 4 == p.n || !is_ident_cont(p.buf[p.pos + 4])) {
				p.pos += 4
				return JsonValue{
					kind:     .bool_kind
					pos:      i32(start)
					end:      i32(p.pos)
					bool_val: true
				}
			}
			p.emit_error(i32(start), 1, 1328)
			p.skip_invalid_token()
			return JsonValue{
				kind: .null_kind
				pos:  i32(start)
				end:  i32(p.pos)
			}
		}
		`f` {
			start := p.pos
			if p.pos + 5 <= p.n && p.buf[p.pos + 1] == `a` && p.buf[p.pos + 2] == `l`
				&& p.buf[p.pos + 3] == `s` && p.buf[p.pos + 4] == `e`
				&& (p.pos + 5 == p.n || !is_ident_cont(p.buf[p.pos + 5])) {
				p.pos += 5
				return JsonValue{
					kind:     .bool_kind
					pos:      i32(start)
					end:      i32(p.pos)
					bool_val: false
				}
			}
			p.emit_error(i32(start), 1, 1328)
			p.skip_invalid_token()
			return JsonValue{
				kind: .null_kind
				pos:  i32(start)
				end:  i32(p.pos)
			}
		}
		`n` {
			start := p.pos
			if p.pos + 4 <= p.n && p.buf[p.pos + 1] == `u` && p.buf[p.pos + 2] == `l`
				&& p.buf[p.pos + 3] == `l` && (p.pos + 4 == p.n || !is_ident_cont(p.buf[p.pos + 4])) {
				p.pos += 4
				return JsonValue{
					kind: .null_kind
					pos:  i32(start)
					end:  i32(p.pos)
				}
			}
			p.emit_error(i32(start), 1, 1328)
			p.skip_invalid_token()
			return JsonValue{
				kind: .null_kind
				pos:  i32(start)
				end:  i32(p.pos)
			}
		}
		`-`, `0`...`9` {
			return p.parse_number()
		}
		`'` {
			start := p.pos
			s := p.parse_single_quoted_string()
			p.emit_error(i32(start), i32(p.pos - start), 1327)
			return JsonValue{
				kind:    .string_kind
				pos:     i32(start)
				end:     i32(p.pos)
				str_val: s
			}
		}
		else {
			start := p.pos
			p.emit_error(i32(start), 1, 1328)
			p.skip_invalid_token()
			return JsonValue{
				kind: .null_kind
				pos:  i32(start)
				end:  i32(p.pos)
			}
		}
	}
}

@[inline]
fn is_ident_cont(c u8) bool {
	return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`)
		|| c == `_` || c == `$`
}

@[direct_array_access]
fn (mut p JsoncParser) skip_invalid_token() {
	if p.pos >= p.n {
		return
	}
	c := p.buf[p.pos]
	if c == `,` || c == `}` || c == `]` || c == `:` {
		p.pos++
		return
	}
	for p.pos < p.n {
		b := p.buf[p.pos]
		if b == ` ` || b == `\t` || b == `\n` || b == `\r` || b == `,` || b == `}`
			|| b == `]` || b == `:` || b == `"` {
			break
		}
		p.pos++
	}
}

@[direct_array_access]
fn (mut p JsoncParser) parse_object() JsonValue {
	start := p.pos
	p.pos++ // skip '{'
	mut props := []JsonProperty{}
	mut seen := map[string]int{}
	mut seen_init := false
	p.skip_trivia()
	if p.pos < p.n && p.buf[p.pos] == `}` {
		p.pos++
		return JsonValue{
			kind:       .object_kind
			pos:        i32(start)
			end:        i32(p.pos)
			properties: props
		}
	}

	for p.pos < p.n {
		p.skip_trivia()
		if p.pos >= p.n {
			p.emit_error(i32(p.n), 1, 1005, '}')
			break
		}
		if p.buf[p.pos] == `}` {
			p.pos++
			break
		}
		key_start := p.pos
		mut key := ''
		if p.buf[p.pos] == `"` {
			key = p.parse_string()
		} else if p.buf[p.pos] == `'` {
			key = p.parse_single_quoted_string()
			p.emit_error(i32(key_start), i32(p.pos - key_start), 1327)
		} else {
			p.emit_error(i32(p.pos), 1, 1136)
			p.skip_invalid_token()
			p.skip_trivia()
			if p.pos < p.n && p.buf[p.pos] == `,` {
				p.pos++
				continue
			}
			if p.pos < p.n && p.buf[p.pos] == `}` {
				p.pos++
				break
			}
			continue
		}
		key_end := p.pos
		p.skip_trivia()
		mut val := JsonValue{}
		if p.pos < p.n && p.buf[p.pos] == `:` {
			p.pos++
			colon_end := p.pos
			p.skip_trivia()
			if p.pos >= p.n || p.buf[p.pos] == `}` || p.buf[p.pos] == `,` || p.buf[p.pos] == `]` {
				p.emit_error(i32(colon_end), 1, 1328)
				p.emit_error(i32(p.pos), 1, 1109)
				val = JsonValue{
					kind: .null_kind
					pos:  i32(colon_end)
					end:  i32(colon_end)
				}
			} else {
				val = p.parse_value()
			}
		} else if p.pos >= p.n || p.buf[p.pos] == `}` || p.buf[p.pos] == `,` || p.buf[p.pos] == `]` {
			p.emit_error(i32(key_end), 1, 1328)
			p.emit_error(i32(p.pos), 1, 1005, ':')
			val = JsonValue{
				kind: .null_kind
				pos:  i32(key_end)
				end:  i32(key_end)
			}
		} else {
			p.emit_error(i32(p.pos), 1, 1005, ':')
			val = p.parse_value()
		}
		if seen_init {
			if idx := seen[key] {
				if p.opts.allow_duplicate_keys {
					props[idx] = JsonProperty{
						key:     key
						key_pos: i32(key_start)
						key_end: i32(key_end)
						value:   val
					}
				}
			} else {
				seen[key.clone()] = props.len
				props << JsonProperty{
					key:     key
					key_pos: i32(key_start)
					key_end: i32(key_end)
					value:   val
				}
			}
		} else {
			mut dup_idx := -1
			for i in 0 .. props.len {
				if props[i].key == key {
					dup_idx = i
					break
				}
			}
			if dup_idx >= 0 {
				if p.opts.allow_duplicate_keys {
					props[dup_idx] = JsonProperty{
						key:     key
						key_pos: i32(key_start)
						key_end: i32(key_end)
						value:   val
					}
				}
			} else {
				props << JsonProperty{
					key:     key
					key_pos: i32(key_start)
					key_end: i32(key_end)
					value:   val
				}
				if props.len >= 8 {
					seen_init = true
					for i, pr in props {
						seen[pr.key.clone()] = i
					}
				}
			}
		}
		p.skip_trivia()
		if p.pos >= p.n {
			p.emit_error(i32(p.n), 1, 1005, '}')
			break
		}
		if p.buf[p.pos] == `,` {
			comma_pos := p.pos
			p.pos++
			p.skip_trivia()
			if p.pos < p.n && p.buf[p.pos] == `}` {
				if !p.opts.allow_trailing_commas {
					p.emit_error(i32(comma_pos), 1, 1009)
				}
				p.pos++
				break
			}
			continue
		}
		if p.buf[p.pos] == `}` {
			p.pos++
			break
		}
		p.emit_error(i32(p.pos), 1, 1005, ',')
	}
	if seen_init {
		unsafe {
			seen.free()
		}
	}
	return JsonValue{
		kind:       .object_kind
		pos:        i32(start)
		end:        i32(p.pos)
		properties: props
	}
}

@[direct_array_access]
fn (mut p JsoncParser) parse_array() JsonValue {
	start := p.pos
	p.pos++ // skip '['
	mut elems := []JsonValue{}
	p.skip_trivia()
	if p.pos < p.n && p.buf[p.pos] == `]` {
		p.pos++
		return JsonValue{
			kind:     .array_kind
			pos:      i32(start)
			end:      i32(p.pos)
			elements: elems
		}
	}

	for p.pos < p.n {
		p.skip_trivia()
		if p.pos >= p.n {
			p.emit_error(i32(p.n), 1, 1005, ']')
			break
		}
		if p.buf[p.pos] == `]` {
			p.pos++
			break
		}
		elems << p.parse_value()
		p.skip_trivia()
		if p.pos >= p.n {
			p.emit_error(i32(p.n), 1, 1005, ']')
			break
		}
		if p.buf[p.pos] == `,` {
			comma_pos := p.pos
			p.pos++
			p.skip_trivia()
			if p.pos < p.n && p.buf[p.pos] == `]` {
				if !p.opts.allow_trailing_commas {
					p.emit_error(i32(comma_pos), 1, 1009)
				}
				p.pos++
				break
			}
			continue
		}
		if p.buf[p.pos] == `]` {
			p.pos++
			break
		}
		p.emit_error(i32(p.pos), 1, 1005, ',')
	}
	return JsonValue{
		kind:     .array_kind
		pos:      i32(start)
		end:      i32(p.pos)
		elements: elems
	}
}

@[direct_array_access]
fn (mut p JsoncParser) parse_string() string {
	return p.parse_quoted_string(`"`)
}

@[direct_array_access]
fn (mut p JsoncParser) parse_single_quoted_string() string {
	return p.parse_quoted_string(`'`)
}

@[direct_array_access]
fn (mut p JsoncParser) parse_quoted_string(quote u8) string {
	start := p.pos
	p.pos++ // skip opening quote
	// Fast path: scan with SIMD for closing quote, backslash, or newline
	first_special := mem.find_any_byte4_simd(p.buf, p.pos, quote, `\\`, `\n`, `\r`)
	if first_special >= 0 && p.buf[first_special] == quote {
		// Check for raw control chars (< 0x20) in fast slice if strict JSON
		if !p.opts.allow_comments {
			bad := mem.has_lt_u8_simd(p.buf, p.pos, first_special, 0x20)
			if bad >= 0 {
				p.emit_error(i32(bad), 1, 1012)
			}
		}
		res := unsafe { tos(&p.buf[p.pos], first_special - p.pos).clone() }
		p.pos = first_special + 1
		return res
	}

	mut out := []u8{cap: 32}
	for p.pos < p.n {
		c := p.buf[p.pos]
		if c == quote {
			p.pos++
			return out.bytestr()
		}
		if c == `\n` || c == `\r` {
			p.emit_error(i32(start), i32(p.pos - start), 1002)
			return out.bytestr()
		}
		if c < 0x20 {
			p.emit_error(i32(p.pos), 1, 1012)
		}
		if c == `\\` {
			p.pos++
			if p.pos >= p.n {
				p.emit_error(i32(start), i32(p.pos - start), 1002)
				return out.bytestr()
			}
			esc := p.buf[p.pos]
			p.pos++
			match esc {
				`"`, `\\`, `/`, `'` {
					out << esc
				}
				`b` {
					out << `\b`
				}
				`f` {
					out << `\f`
				}
				`n` {
					out << `\n`
				}
				`r` {
					out << `\r`
				}
				`t` {
					out << `\t`
				}
				`u` {
					if p.pos + 4 <= p.n {
						hi, ok := parse_hex4(p.buf, p.pos)
						if ok {
							p.pos += 4
							mut cp := u32(hi)
							// Check for UTF-16 surrogate pair
							if cp >= 0xd800 && cp <= 0xdbff && p.pos + 6 <= p.n
								&& p.buf[p.pos] == `\\` && p.buf[p.pos + 1] == `u` {
								lo, ok2 := parse_hex4(p.buf, p.pos + 2)
								if ok2 && lo >= 0xdc00 && lo <= 0xdfff {
									cp = 0x10000 + (((cp - 0xd800) << 10) | (u32(lo) - 0xdc00))
									p.pos += 6
								}
							}
							append_utf8_rune(mut out, cp)
							continue
						}
					}
					p.emit_error(i32(p.pos - 2), 2, 1012)
				}
				else {
					if !p.opts.allow_comments {
						p.emit_error(i32(p.pos - 2), 2, 1012)
					}
					out << esc
				}
			}
			continue
		}
		out << c
		p.pos++
	}
	p.emit_error(i32(start), i32(p.pos - start), 1002)
	return out.bytestr()
}

@[direct_array_access; inline]
fn parse_hex4(buf []u8, pos int) (u16, bool) {
	mut val := u16(0)
	for i in 0 .. 4 {
		c := buf[pos + i]
		mut d := u16(0)
		if c >= `0` && c <= `9` {
			d = u16(c - `0`)
		} else if c >= `a` && c <= `f` {
			d = u16(c - `a` + 10)
		} else if c >= `A` && c <= `F` {
			d = u16(c - `A` + 10)
		} else {
			return 0, false
		}
		val = (val << 4) | d
	}
	return val, true
}

fn append_utf8_rune(mut out []u8, cp u32) {
	if cp <= 0x7f {
		out << u8(cp)
	} else if cp <= 0x7ff {
		out << u8(0xc0 | (cp >> 6))
		out << u8(0x80 | (cp & 0x3f))
	} else if cp <= 0xffff {
		out << u8(0xe0 | (cp >> 12))
		out << u8(0x80 | ((cp >> 6) & 0x3f))
		out << u8(0x80 | (cp & 0x3f))
	} else if cp <= 0x10ffff {
		out << u8(0xf0 | (cp >> 18))
		out << u8(0x80 | ((cp >> 12) & 0x3f))
		out << u8(0x80 | ((cp >> 6) & 0x3f))
		out << u8(0x80 | (cp & 0x3f))
	} else {
		// U+FFFD replacement char
		out << 0xef
		out << 0xbf
		out << 0xbd
	}
}

@[direct_array_access]
fn (mut p JsoncParser) parse_number() JsonValue {
	start := p.pos
	if p.buf[p.pos] == `-` {
		p.pos++
		if p.pos >= p.n || p.buf[p.pos] < `0` || p.buf[p.pos] > `9` {
			p.emit_error(i32(start), i32(p.pos - start), 1012)
			return JsonValue{
				kind: .number_kind
				pos:  i32(start)
				end:  i32(p.pos)
			}
		}
	}
	if p.buf[p.pos] == `0` {
		p.pos++
		if p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
			// Leading zero in strict JSON
			if !p.opts.allow_comments {
				p.emit_error(i32(start), 2, 1012)
			}
			for p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
				p.pos++
			}
		}
	} else {
		for p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
			p.pos++
		}
	}
	if p.pos < p.n && p.buf[p.pos] == `.` {
		p.pos++
		if p.pos >= p.n || p.buf[p.pos] < `0` || p.buf[p.pos] > `9` {
			p.emit_error(i32(start), i32(p.pos - start), 1012)
		} else {
			for p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
				p.pos++
			}
		}
	}
	if p.pos < p.n && (p.buf[p.pos] == `e` || p.buf[p.pos] == `E`) {
		p.pos++
		if p.pos < p.n && (p.buf[p.pos] == `+` || p.buf[p.pos] == `-`) {
			p.pos++
		}
		if p.pos >= p.n || p.buf[p.pos] < `0` || p.buf[p.pos] > `9` {
			p.emit_error(i32(start), i32(p.pos - start), 1012)
		} else {
			for p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
				p.pos++
			}
		}
	}
	num_str := unsafe { tos(&p.buf[start], p.pos - start) }
	num := strconv.atof64(num_str) or { 0.0 }
	return JsonValue{
		kind:    .number_kind
		pos:     i32(start)
		end:     i32(p.pos)
		num_val: num
	}
}

@[direct_array_access; inline]
fn (p &JsoncParser) raw_slice_eq(s int, e int, lit string) bool {
	if e - s != lit.len {
		return false
	}
	for i in 0 .. lit.len {
		if p.buf[s + i] != lit[i] {
			return false
		}
	}
	return true
}

@[direct_array_access]
fn (mut p JsoncParser) skip_strict_string() bool {
	p.pos++ // skip opening '"'
	first_special := mem.find_any_byte4_simd(p.buf, p.pos, `"`, `\\`, `\n`, `\r`)
	if first_special >= 0 && p.buf[first_special] == `"` {
		if mem.has_lt_u8_simd(p.buf, p.pos, first_special, 0x20) >= 0 {
			return false
		}
		p.pos = first_special + 1
		return true
	}
	for p.pos < p.n {
		c := p.buf[p.pos]
		if c == `"` {
			p.pos++
			return true
		}
		if c < 0x20 {
			return false
		}
		if c == `\\` {
			p.pos++
			if p.pos >= p.n {
				return false
			}
			esc := p.buf[p.pos]
			p.pos++
			match esc {
				`"`, `\\`, `/`, `b`, `f`, `n`, `r`, `t` {}
				`u` {
					if p.pos + 4 > p.n {
						return false
					}
					_, ok := parse_hex4(p.buf, p.pos)
					if !ok {
						return false
					}
					p.pos += 4
				}
				else {
					return false
				}
			}
		} else {
			p.pos++
		}
	}
	return false
}

@[direct_array_access]
fn (mut p JsoncParser) skip_strict_trivia() bool {
	for p.pos < p.n {
		c := p.buf[p.pos]
		if c == ` ` || c == `\t` || c == `\n` || c == `\r` {
			p.pos++
			continue
		}
		if c == `/` {
			return false
		}
		break
	}
	return true
}

@[direct_array_access]
fn (mut p JsoncParser) skip_strict_number() bool {
	if p.buf[p.pos] == `-` {
		p.pos++
		if p.pos >= p.n || p.buf[p.pos] < `0` || p.buf[p.pos] > `9` {
			return false
		}
	}
	if p.buf[p.pos] == `0` {
		p.pos++
		if p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
			return false
		}
	} else if p.buf[p.pos] >= `1` && p.buf[p.pos] <= `9` {
		p.pos++
		for p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
			p.pos++
		}
	} else {
		return false
	}
	if p.pos < p.n && p.buf[p.pos] == `.` {
		p.pos++
		if p.pos >= p.n || p.buf[p.pos] < `0` || p.buf[p.pos] > `9` {
			return false
		}
		for p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
			p.pos++
		}
	}
	if p.pos < p.n && (p.buf[p.pos] == `e` || p.buf[p.pos] == `E`) {
		p.pos++
		if p.pos < p.n && (p.buf[p.pos] == `+` || p.buf[p.pos] == `-`) {
			p.pos++
		}
		if p.pos >= p.n || p.buf[p.pos] < `0` || p.buf[p.pos] > `9` {
			return false
		}
		for p.pos < p.n && p.buf[p.pos] >= `0` && p.buf[p.pos] <= `9` {
			p.pos++
		}
	}
	return true
}

@[direct_array_access]
fn (mut p JsoncParser) skip_strict_value() bool {
	if !p.skip_strict_trivia() || p.pos >= p.n {
		return false
	}
	c := p.buf[p.pos]
	match c {
		`{` {
			p.depth++
			if p.depth > max_json_depth {
				p.depth--
				return false
			}
			p.pos++
			if !p.skip_strict_trivia() || p.pos >= p.n {
				p.depth--
				return false
			}
			if p.buf[p.pos] == `}` {
				p.pos++
				p.depth--
				return true
			}
			for {
				if !p.skip_strict_trivia() || p.pos >= p.n || p.buf[p.pos] != `"` {
					p.depth--
					return false
				}
				if !p.skip_strict_string() {
					p.depth--
					return false
				}
				if !p.skip_strict_trivia() || p.pos >= p.n || p.buf[p.pos] != `:` {
					p.depth--
					return false
				}
				p.pos++
				if !p.skip_strict_value() {
					p.depth--
					return false
				}
				if !p.skip_strict_trivia() || p.pos >= p.n {
					p.depth--
					return false
				}
				if p.buf[p.pos] == `,` {
					p.pos++
					continue
				}
				if p.buf[p.pos] == `}` {
					p.pos++
					p.depth--
					return true
				}
				p.depth--
				return false
			}
		}
		`[` {
			p.depth++
			if p.depth > max_json_depth {
				p.depth--
				return false
			}
			p.pos++
			if !p.skip_strict_trivia() || p.pos >= p.n {
				p.depth--
				return false
			}
			if p.buf[p.pos] == `]` {
				p.pos++
				p.depth--
				return true
			}
			for {
				if !p.skip_strict_value() {
					p.depth--
					return false
				}
				if !p.skip_strict_trivia() || p.pos >= p.n {
					p.depth--
					return false
				}
				if p.buf[p.pos] == `,` {
					p.pos++
					continue
				}
				if p.buf[p.pos] == `]` {
					p.pos++
					p.depth--
					return true
				}
				p.depth--
				return false
			}
		}
		`"` {
			return p.skip_strict_string()
		}
		`t` {
			if p.pos + 4 <= p.n && p.buf[p.pos + 1] == `r` && p.buf[p.pos + 2] == `u`
				&& p.buf[p.pos + 3] == `e` {
				p.pos += 4
				return true
			}
			return false
		}
		`f` {
			if p.pos + 5 <= p.n && p.buf[p.pos + 1] == `a` && p.buf[p.pos + 2] == `l`
				&& p.buf[p.pos + 3] == `s` && p.buf[p.pos + 4] == `e` {
				p.pos += 5
				return true
			}
			return false
		}
		`n` {
			if p.pos + 4 <= p.n && p.buf[p.pos + 1] == `u` && p.buf[p.pos + 2] == `l`
				&& p.buf[p.pos + 3] == `l` {
				p.pos += 4
				return true
			}
			return false
		}
		`-`, `0`...`9` {
			return p.skip_strict_number()
		}
		else {
			return false
		}
	}
	return false
}

@[direct_array_access]
fn (mut p JsoncParser) parse_expected_string_fast() (ExpectedString, bool) {
	if !p.skip_strict_trivia() || p.pos >= p.n {
		return ExpectedString{}, false
	}
	if p.buf[p.pos] == `"` {
		first_special := mem.find_any_byte4_simd(p.buf, p.pos + 1, `"`, `\\`, `\n`, `\r`)
		if first_special >= 0 && p.buf[first_special] == `"` {
			if mem.has_lt_u8_simd(p.buf, p.pos + 1, first_special, 0x20) < 0 {
				val := unsafe { tos(&p.buf[p.pos + 1], first_special - (p.pos + 1)).clone() }
				p.pos = first_special + 1
				return ExpectedString{
					present:     true
					valid:       true
					actual_type: 'string'
					value:       val
				}, true
			}
		}
	}
	mut v := p.parse_value()
	if p.diags.len > 0 {
		free_json_value(mut v)
		return ExpectedString{}, false
	}
	es := parse_expected_string(v)
	if v.kind != .string_kind {
		free_json_value(mut v)
	}
	return es, true
}

// parse_package_json_selective parses only the PackageJson fields used during
// module resolution while strictly validating all remaining JSON sections with
// zero DOM or string allocations.
@[direct_array_access]
pub fn parse_package_json_selective(text string) (PackageJsonFields, bool) {
	buf := unsafe {
		array{
			data:         text.str
			len:          text.len
			cap:          text.len
			element_size: 1
			flags:        .is_slice | .noscan_data
		}
	}
	mut p := JsoncParser{
		buf:  buf
		n:    buf.len
		opts: JsonParseOptions{
			allow_comments:        false
			allow_trailing_commas: false
			allow_duplicate_keys:  true
			file_name:             'package.json'
		}
	}
	if p.n >= 3 && p.buf[0] == 0xef && p.buf[1] == 0xbb && p.buf[2] == 0xbf {
		p.pos = 3
	}
	if !p.skip_strict_trivia() || p.pos >= p.n || p.buf[p.pos] != `{` {
		return PackageJsonFields{}, false
	}
	p.pos++
	if !p.skip_strict_trivia() || p.pos >= p.n {
		return PackageJsonFields{}, false
	}
	mut fields := PackageJsonFields{}
	if p.buf[p.pos] == `}` {
		p.pos++
		if !p.skip_strict_trivia() || p.pos != p.n {
			return PackageJsonFields{}, false
		}
		return fields, true
	}
	for {
		if !p.skip_strict_trivia() || p.pos >= p.n || p.buf[p.pos] != `"` {
			return PackageJsonFields{}, false
		}
		mut key_kind := 0
		mut key_str := ''
		first_special := mem.find_any_byte4_simd(p.buf, p.pos + 1, `"`, `\\`, `\n`, `\r`)
		if first_special >= 0 && p.buf[first_special] == `"` {
			ks := p.pos + 1
			ke := first_special
			if mem.has_lt_u8_simd(p.buf, ks, ke, 0x20) >= 0 {
				return PackageJsonFields{}, false
			}
			p.pos = first_special + 1
			klen := ke - ks
			if klen == 4 && p.raw_slice_eq(ks, ke, 'name') {
				key_kind = 1
			} else if klen == 7 && p.raw_slice_eq(ks, ke, 'version') {
				key_kind = 2
			} else if klen == 4 && p.raw_slice_eq(ks, ke, 'type') {
				key_kind = 3
			} else if klen == 8 && p.raw_slice_eq(ks, ke, 'tsconfig') {
				key_kind = 4
			} else if klen == 4 && p.raw_slice_eq(ks, ke, 'main') {
				key_kind = 5
			} else if klen == 6 && p.raw_slice_eq(ks, ke, 'module') {
				key_kind = 6
			} else if klen == 5 && p.raw_slice_eq(ks, ke, 'types') {
				key_kind = 7
			} else if klen == 7 && p.raw_slice_eq(ks, ke, 'typings') {
				key_kind = 8
			} else if klen == 11 && p.raw_slice_eq(ks, ke, 'sideEffects') {
				key_kind = 9
			} else if klen == 13 && p.raw_slice_eq(ks, ke, 'typesVersions') {
				key_kind = 10
			} else if klen == 7 && p.raw_slice_eq(ks, ke, 'imports') {
				key_kind = 11
			} else if klen == 7 && p.raw_slice_eq(ks, ke, 'exports') {
				key_kind = 12
			} else if klen == 16 && p.raw_slice_eq(ks, ke, 'peerDependencies') {
				key_kind = 13
			}
		} else {
			key_str = p.parse_string()
			if p.diags.len > 0 {
				return PackageJsonFields{}, false
			}
			key_kind = match key_str {
				'name' { 1 }
				'version' { 2 }
				'type' { 3 }
				'tsconfig' { 4 }
				'main' { 5 }
				'module' { 6 }
				'types' { 7 }
				'typings' { 8 }
				'sideEffects' { 9 }
				'typesVersions' { 10 }
				'imports' { 11 }
				'exports' { 12 }
				'peerDependencies' { 13 }
				else { 0 }
			}
		}
		if !p.skip_strict_trivia() || p.pos >= p.n || p.buf[p.pos] != `:` {
			return PackageJsonFields{}, false
		}
		p.pos++
		match key_kind {
			0 {
				if !p.skip_strict_value() {
					return PackageJsonFields{}, false
				}
			}
			1 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.name = es
			}
			2 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.version = es
			}
			3 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.pkg_type = es
			}
			4 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.tsconfig = es
			}
			5 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.main = es
			}
			6 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.module_field = es
			}
			7 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.types = es
			}
			8 {
				es, ok := p.parse_expected_string_fast()
				if !ok {
					return PackageJsonFields{}, false
				}
				fields.typings = es
			}
			9, 10, 11, 12, 13 {
				if !p.skip_strict_trivia() || p.pos >= p.n {
					return PackageJsonFields{}, false
				}
				mut v := p.parse_value()
				if p.diags.len > 0 {
					free_json_value(mut v)
					return PackageJsonFields{}, false
				}
				match key_kind {
					9 { fields.side_effects = v }
					10 { fields.types_versions = v }
					11 { fields.imports = v }
					12 { fields.exports = v }
					13 {
						fields.peer_dependencies = parse_expected_string_map(v)
						if v.kind == .object_kind {
							for i in 0 .. v.properties.len {
								if v.properties[i].value.kind != .string_kind {
									if v.properties[i].key.len > 0 {
										unsafe { v.properties[i].key.free() }
									}
									free_json_value(mut v.properties[i].value)
								}
							}
							if v.properties.cap > 0 {
								unsafe { v.properties.free() }
							}
						} else {
							free_json_value(mut v)
						}
					}
					else {}
				}
			}
			else {}
		}
		if !p.skip_strict_trivia() || p.pos >= p.n {
			return PackageJsonFields{}, false
		}
		if p.buf[p.pos] == `,` {
			p.pos++
			continue
		}
		if p.buf[p.pos] == `}` {
			p.pos++
			break
		}
		return PackageJsonFields{}, false
	}
	if !p.skip_strict_trivia() || p.pos != p.n {
		return PackageJsonFields{}, false
	}
	return fields, true
}
