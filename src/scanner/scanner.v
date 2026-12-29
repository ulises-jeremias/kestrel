module scanner

import ast
import diag
import math.bits
import mem
import strconv
import sync

pub type ErrorCallback = fn (code u32, start int, length int, args []string)

pub struct ScannerError {
pub:
	code   u32
	start  int
	length int
	args   []string
}

pub struct ScannerState {
pub mut:
	pos                          int
	full_start_pos               int
	token_start                  int
	token                        ast.SyntaxKind
	token_value                  string
	token_atom                   mem.AtomId
	token_flags                  ast.TokenFlags
	comment_directives           []ast.CommentDirective
	errors                       []ScannerError
	skip_jsdoc_leading_asterisks int
	maybe_has_directives         bool
}

pub struct Scanner {
pub mut:
	text                string
	buf                 []u8
	end                 int
	language_variant    ast.LanguageVariant
	script_target       ast.ScriptTarget = .es_next
	skip_trivia         bool             = true
	atoms               &mem.AtomTable   = unsafe { nil }
	owns_atoms          bool
	borrowed_name_cache bool
	name_cache          mem.NameCache
	on_error            ?ErrorCallback
	state               ScannerState
	scratch_u8          []u8
	is_ascii_src        bool
}

struct PooledNameCache {
mut:
	cache       mem.NameCache
	atoms_ptr   u64
	min_count   int
	sample_atom mem.AtomId
	sample_hash u64
}

@[direct_array_access; inline]
fn hash_atom_str(s string) u64 {
	mut h := u64(14695981039346656037)
	for i in 0 .. s.len {
		h ^= u64(s[i])
		h *= u64(1099511628211)
	}
	return h
}

@[direct_array_access; inline]
fn find_byte_range(buf []u8, start int, end_pos int, target u8) int {
	if start < 0 || start >= end_pos {
		return -1
	}
	lim := if end_pos > buf.len { buf.len } else { end_pos }
	return mem.find_byte_simd(buf[..lim], start, target)
}

@[direct_array_access; inline]
fn find_newline_range(buf []u8, start int, end_pos int) int {
	if start < 0 || start >= end_pos {
		return -1
	}
	lim := if end_pos > buf.len { buf.len } else { end_pos }
	view := buf[..lim]
	mut p := start
	for p < lim {
		nl, _ := mem.find_newline_simd(view, p)
		if nl < 0 {
			return -1
		}
		if buf[nl] != 0xe2 {
			return nl
		}
		if nl + 2 < lim && buf[nl + 1] == 0x80 && (buf[nl + 2] == 0xa8 || buf[nl + 2] == 0xa9) {
			return nl
		}
		p = nl + 1
	}
	return -1
}

@[direct_array_access; inline]
fn buf_contains_lit(buf []u8, start int, end_pos int, lit string) bool {
	if lit == '' || end_pos - start < lit.len {
		return false
	}
	b0 := lit[0]
	limit := end_pos - lit.len + 1
	mut cur := start
	for cur < limit {
		hit := find_byte_range(buf, cur, limit, b0)
		if hit < 0 {
			return false
		}
		mut matched := true
		for k in 1 .. lit.len {
			if buf[hit + k] != lit[k] {
				matched = false
				break
			}
		}
		if matched {
			return true
		}
		cur = hit + 1
	}
	return false
}

struct WarmNameCacheTemplate {
mut:
	ready bool
	l0    [128]mem.ShortNameSlot
	short [4096]mem.ShortNameSlot
	long  [2048]mem.LongNameSlot
}

struct NameCachePool {
mut:
	mu       sync.Mutex
	items    []PooledNameCache
	template WarmNameCacheTemplate
}

const max_pooled_name_caches = 64
const g_name_cache_pool = &NameCachePool{}

fn build_warm_name_cache_template(mut t WarmNameCacheTemplate) {
	if t.ready {
		return
	}
	n := mem.well_known_atom_count()
	for i := 1; i <= n; i++ {
		txt := mem.well_known_atom_text(mem.AtomId(i))
		if txt.len == 0 {
			continue
		}
		buf := unsafe { txt.str.vbytes(txt.len) }
		if txt.len <= 16 {
			lo, hi := mem.load_short_words(buf, 0, txt.len)
			h64 := if txt.len <= 8 {
				lo * u64(0x9e37_79b9_7f4a_7c15)
			} else {
				(lo ^ (hi * u64(0xc2b2_ae3d_27d4_eb4f))) * u64(0x9e37_79b9_7f4a_7c15)
			}
			idx := int(h64 >> (64 - mem.name_cache_short_bits))
			l0_idx := int(h64 >> (64 - mem.name_cache_l0_bits)) & mem.name_cache_l0_mask
			first_ch := u8(lo)
			kind_u16 := if txt.len == 1 || txt.len > 11 || first_ch < `a` || first_ch > `y` {
				u16(ast.SyntaxKind.identifier)
			} else {
				u16(lookup_keyword_words(lo, hi, txt.len))
			}
			entry := mem.ShortNameSlot{
				lo:   lo
				hi:   hi
				atom: mem.AtomId(i)
				kind: kind_u16
				len:  u8(txt.len)
			}
			if t.short[idx].atom != mem.empty_atom_id {
				t.short[idx ^ 1] = t.short[idx]
			}
			t.short[idx] = entry
			t.l0[l0_idx] = entry
		} else if txt.len <= 32 {
			w0, w1, w2, w3 := mem.load_long_words(buf, 0, txt.len)
			mixed0 := w0 ^ ((w2 << 32) | (w2 >> 32))
			mixed1 := w1 ^ ((w3 << 32) | (w3 >> 32))
			idx := int(((mixed0 ^ (mixed1 * u64(0xc2b2_ae3d_27d4_eb4f))) * u64(0x9e37_79b9_7f4a_7c15)) >> (64 - mem.name_cache_long_bits))
			if t.long[idx].atom != mem.empty_atom_id {
				t.long[idx ^ 1] = t.long[idx]
			}
			t.long[idx] = mem.LongNameSlot{
				w0:   w0
				w1:   w1
				w2:   w2
				w3:   w3
				atom: mem.AtomId(i)
				kind: u16(ast.SyntaxKind.identifier)
				len:  u16(txt.len)
			}
		}
	}
	t.ready = true
}

@[inline]
fn apply_warm_template(mut nc mem.NameCache, t &WarmNameCacheTemplate) {
	unsafe {
		if nc.l0.len == mem.name_cache_l0_slots {
			C.memcpy(nc.l0.data, &t.l0[0], u64(nc.l0.len) * sizeof(mem.ShortNameSlot))
		}
		if nc.short.len == mem.name_cache_short_slots {
			C.memcpy(nc.short.data, &t.short[0], u64(nc.short.len) * sizeof(mem.ShortNameSlot))
		}
		if nc.long.len == mem.name_cache_long_slots {
			C.memcpy(nc.long.data, &t.long[0], u64(nc.long.len) * sizeof(mem.LongNameSlot))
		}
	}
}

// acquire_name_cache borrows a pooled NameCache (preferring one warmed for `atoms`) or allocates one.
pub fn acquire_name_cache(atoms &mem.AtomTable) mem.NameCache {
	aptr := u64(voidptr(atoms))
	preseeded := !isnil(atoms) && atoms.is_preseeded()
		&& atoms.preseeded_atom_count() == mem.well_known_atom_count()
	mut pool := g_name_cache_pool
	pool.mu.@lock()
	if preseeded && !pool.template.ready {
		build_warm_name_cache_template(mut pool.template)
	}
	if pool.items.len > 0 {
		// Prefer a cache already warmed for the same AtomTable.
		mut match_idx := pool.items.len - 1
		for i := pool.items.len - 1; i >= 0; i-- {
			if pool.items[i].atoms_ptr == aptr {
				match_idx = i
				break
			}
		}
		mut entry := pool.items[match_idx]
		if match_idx != pool.items.len - 1 {
			pool.items[match_idx] = pool.items[pool.items.len - 1]
		}
		pool.items.delete_last()
		pool.mu.unlock()
		acount := atoms.count()
		is_warm := entry.atoms_ptr == aptr && entry.sample_atom != mem.empty_atom_id
			&& acount > 64 && acount >= entry.min_count
			&& hash_atom_str(atoms.text_view(entry.sample_atom)) == entry.sample_hash
		if !is_warm {
			if preseeded {
				apply_warm_template(mut entry.cache, &pool.template)
			} else {
				unsafe {
					if entry.cache.l0.len == mem.name_cache_l0_slots {
						C.memset(entry.cache.l0.data, 0, u64(entry.cache.l0.len) * sizeof(mem.ShortNameSlot))
					}
					C.memset(entry.cache.short.data, 0, u64(entry.cache.short.len) * sizeof(mem.ShortNameSlot))
					C.memset(entry.cache.long.data, 0, u64(entry.cache.long.len) * sizeof(mem.LongNameSlot))
				}
			}
		}
		return entry.cache
	}
	pool.mu.unlock()
	mut nc := mem.new_name_cache()
	if preseeded {
		apply_warm_template(mut nc, &pool.template)
	}
	return nc
}

// release_name_cache returns a NameCache to the pool (or frees it when the pool is full).
pub fn release_name_cache(mut nc mem.NameCache, atoms &mem.AtomTable) {
	if nc.short.len == 0 || isnil(atoms) {
		nc.free()
		return
	}
	aptr := u64(voidptr(atoms))
	acount := atoms.count()
	mut sample_atom := mem.empty_atom_id
	mut sample_hash := u64(0)
	if acount > 64 {
		for s in nc.short {
			if s.atom != mem.empty_atom_id {
				sample_atom = s.atom
				sample_hash = hash_atom_str(atoms.text_view(sample_atom))
				break
			}
		}
	}
	mut pool := g_name_cache_pool
	pool.mu.@lock()
	if pool.items.len < max_pooled_name_caches {
		pool.items << PooledNameCache{
			cache:       nc
			atoms_ptr:   aptr
			min_count:   acount
			sample_atom: sample_atom
			sample_hash: sample_hash
		}
		pool.mu.unlock()
		return
	}
	pool.mu.unlock()
	nc.free()
}

// new_scanner creates a Scanner configured for text, language variant, script target, and optional AtomTable.
pub fn new_scanner(text string, language_variant ast.LanguageVariant, script_target ast.ScriptTarget, atoms &mem.AtomTable) Scanner {
	mut s := Scanner{}
	init_scanner_into(mut s, text, language_variant, script_target, atoms)
	return s
}

// init_scanner_into initializes `s` in place without returning Scanner by value.
pub fn init_scanner_into(mut s Scanner, text string, language_variant ast.LanguageVariant, script_target ast.ScriptTarget, atoms &mem.AtomTable) {
	owns := isnil(atoms)
	eff_atoms := if owns { mem.new_atom_table() } else { atoms }
	nc := if owns { mem.new_name_cache() } else { acquire_name_cache(eff_atoms) }
	buf := unsafe { text.str.vbytes(text.len) }
	s.text = text
	s.buf = buf
	s.end = text.len
	s.language_variant = language_variant
	s.script_target = script_target
	s.skip_trivia = true
	s.atoms = eff_atoms
	s.owns_atoms = owns
	s.borrowed_name_cache = false
	s.name_cache = nc
	s.state = ScannerState{}
	s.is_ascii_src = mem.is_ascii_simd(buf)
}

// init_scanner_into_with_cache initializes `s` using a caller-owned reusable NameCache.
pub fn init_scanner_into_with_cache(mut s Scanner, text string, language_variant ast.LanguageVariant, script_target ast.ScriptTarget, atoms &mem.AtomTable, nc mem.NameCache) {
	buf := unsafe { text.str.vbytes(text.len) }
	s.text = text
	s.buf = buf
	s.end = text.len
	s.language_variant = language_variant
	s.script_target = script_target
	s.skip_trivia = true
	s.atoms = atoms
	s.owns_atoms = false
	s.borrowed_name_cache = true
	s.name_cache = nc
	s.state = ScannerState{}
	s.is_ascii_src = false
}

// set_text replaces the active source text window and resets scanner state to start.
pub fn (mut s Scanner) set_text(text string, start int, length int) {
	s.text = text
	s.buf = unsafe { text.str.vbytes(text.len) }
	s.end = if length >= 0 && start + length <= text.len { start + length } else { text.len }
	s.is_ascii_src = if start >= 0 && start <= s.end {
		mem.is_ascii_simd(s.buf[start..s.end])
	} else {
		false
	}
	s.state = ScannerState{
		pos:            start
		full_start_pos: start
		token_start:    start
	}
}

// is_ascii_only reports whether the scanner's active source buffer contains only ASCII bytes.
@[inline]
pub fn (s &Scanner) is_ascii_only() bool {
	return s.is_ascii_src
}

// reset_state rewinds the scanner cursor to pos and clears current token state.
pub fn (mut s Scanner) reset_state(pos int) {
	s.state.pos = pos
	s.state.full_start_pos = pos
	s.state.token_start = pos
	s.state.token = .unknown
	s.state.token_value = ''
	s.state.token_atom = mem.empty_atom_id
	s.state.token_flags = ast.tok_none
	s.state.skip_jsdoc_leading_asterisks = 0
}

// free releases scanner-owned atom and name-cache resources back to the pool.
pub fn (mut s Scanner) free() {
	if s.scratch_u8.cap > 0 {
		unsafe {
			s.scratch_u8.free()
		}
	}
	if s.borrowed_name_cache {
		return
	}
	if s.owns_atoms {
		s.name_cache.free()
		if !isnil(s.atoms) {
			mut a := s.atoms
			a.free()
			s.atoms = unsafe { nil }
		}
	} else {
		release_name_cache(mut s.name_cache, s.atoms)
	}
}

pub struct ScannerMark {
pub:
	pos                          int
	full_start_pos               int
	token_start                  int
	token                        ast.SyntaxKind
	token_value                  string
	token_atom                   mem.AtomId
	token_flags                  ast.TokenFlags
	comment_directives_len       int
	errors_len                   int
	skip_jsdoc_leading_asterisks int
}

// mark captures a snapshot of the scanner state for speculative lookahead.
@[inline]
pub fn (s &Scanner) mark() ScannerMark {
	return ScannerMark{
		pos:                          s.state.pos
		full_start_pos:               s.state.full_start_pos
		token_start:                  s.state.token_start
		token:                        s.state.token
		token_value:                  s.state.token_value
		token_atom:                   s.state.token_atom
		token_flags:                  s.state.token_flags
		comment_directives_len:       s.state.comment_directives.len
		errors_len:                   s.state.errors.len
		skip_jsdoc_leading_asterisks: s.state.skip_jsdoc_leading_asterisks
	}
}

// rewind restores the scanner state to a previously captured ScannerMark.
@[inline]
pub fn (mut s Scanner) rewind(m ScannerMark) {
	s.state.pos = m.pos
	s.state.full_start_pos = m.full_start_pos
	s.state.token_start = m.token_start
	s.state.token = m.token
	s.state.token_value = m.token_value
	s.state.token_atom = m.token_atom
	s.state.token_flags = m.token_flags
	if s.state.comment_directives.len > m.comment_directives_len {
		s.state.comment_directives.trim(m.comment_directives_len)
	}
	if s.state.errors.len > m.errors_len {
		s.state.errors.trim(m.errors_len)
	}
	s.state.skip_jsdoc_leading_asterisks = m.skip_jsdoc_leading_asterisks
}

// token returns the current scanned SyntaxKind.
@[inline]
pub fn (s &Scanner) token() ast.SyntaxKind {
	return s.state.token
}

// token_start returns the byte offset of the start of the current token.
@[inline; noalloc]
pub fn (s &Scanner) token_start() int {
	return s.state.token_start
}

// token_end returns the exclusive byte offset of the end of the current token.
@[inline; noalloc]
pub fn (s &Scanner) token_end() int {
	return s.state.pos
}

// token_full_start returns the byte offset of the start of leading trivia before the current token.
@[inline; noalloc]
pub fn (s &Scanner) token_full_start() int {
	return s.state.full_start_pos
}

// token_value returns the decoded string value of the current identifier, literal, or keyword token.
@[direct_array_access; inline]
pub fn (s &Scanner) token_value() string {
	if s.state.token_value.len != 0 {
		return s.state.token_value
	}
	if s.state.pos > s.state.token_start && s.state.pos <= s.end {
		if s.state.token == .numeric_literal && s.state.pos - s.state.token_start == 1 {
			match s.buf[s.state.token_start] {
				`0` { return '0' }
				`1` { return '1' }
				`2` { return '2' }
				`3` { return '3' }
				`4` { return '4' }
				`5` { return '5' }
				`6` { return '6' }
				`7` { return '7' }
				`8` { return '8' }
				`9` { return '9' }
				else {}
			}
		}
		if s.state.token == .identifier || s.state.token == .numeric_literal
			|| ast.is_keyword_kind(s.state.token) {
			return s.text[s.state.token_start..s.state.pos]
		}
		if (s.state.token_flags & (ast.tok_unterminated | ast.tok_has_escape)) == 0 {
			if s.state.token == .string_literal || s.state.token == .no_substitution_template_literal
				|| s.state.token == .template_tail {
				if s.state.pos - s.state.token_start > 2 {
					return s.text[s.state.token_start + 1..s.state.pos - 1]
				}
				return ''
			}
			if s.state.token == .template_head || s.state.token == .template_middle {
				if s.state.pos - s.state.token_start > 3 {
					return s.text[s.state.token_start + 1..s.state.pos - 2]
				}
				return ''
			}
		}
		if s.state.token == .regular_expression_literal
			&& (s.state.token_flags & ast.tok_unterminated) == 0 {
			return s.text[s.state.token_start..s.state.pos]
		}
	}
	return s.state.token_value
}

// token_equals checks allocation-free whether the current token text matches lit.
@[direct_array_access; inline; noalloc]
pub fn (s &Scanner) token_equals(lit string) bool {
	if s.state.token_value.len != 0 {
		if s.state.token_value.len != lit.len {
			return false
		}
		for k in 0 .. lit.len {
			if s.state.token_value[k] != lit[k] {
				return false
			}
		}
		return true
	}
	tok_len := s.state.pos - s.state.token_start
	if tok_len != lit.len {
		return false
	}
	start := s.state.token_start
	for k in 0 .. tok_len {
		if s.buf[start + k] != lit[k] {
			return false
		}
	}
	return true
}

// token_atom returns the interned AtomId of the current identifier or keyword token.
@[inline; noalloc]
pub fn (s &Scanner) token_atom() mem.AtomId {
	return s.state.token_atom
}

// token_flags returns the TokenFlags bitmask for the current token.
@[inline; noalloc]
pub fn (s &Scanner) token_flags() ast.TokenFlags {
	return s.state.token_flags
}

// token_text returns the raw source substring spanning the current token.
@[inline; noalloc]
pub fn (s &Scanner) token_text() string {
	if s.state.token_start >= s.state.pos || s.state.pos > s.end {
		return ''
	}
	return s.text[s.state.token_start..s.state.pos]
}

// has_preceding_line_break reports whether a line terminator preceded the current token.
@[inline; noalloc]
pub fn (s &Scanner) has_preceding_line_break() bool {
	return (u32(s.state.token_flags) & u32(ast.tok_preceding_line_break)) != 0
}

// peek_next_is_equals_greater_same_line checks without consuming whether the next non-trivia token on the same line is `=>`.
@[direct_array_access; inline]
pub fn (mut s Scanner) peek_next_is_equals_greater_same_line() bool {
	mut p := s.state.pos
	end := s.end
	for p < end {
		b := s.buf[p]
		if b == ` ` || b == `\t` || b == `\v` || b == `\f` {
			p++
			continue
		}
		if b == `=` {
			return p + 1 < end && s.buf[p + 1] == `>`
		}
		if b == `/` && p + 1 < end && (s.buf[p + 1] == `/` || s.buf[p + 1] == `*`) {
			m := s.mark()
			nt := s.scan()
			lb := s.has_preceding_line_break()
			s.rewind(m)
			return nt == .equals_greater_than_token && !lb
		}
		return false
	}
	return false
}

// peek_same_line_first_byte returns the first non-whitespace byte after the current token, or 0 at EOF.
@[direct_array_access; inline; noalloc]
pub fn (s &Scanner) peek_same_line_first_byte() u8 {
	mut p := s.state.pos
	end := s.end
	for p < end {
		b := s.buf[p]
		if b == ` ` || b == `\t` || b == `\v` || b == `\f` {
			p++
			continue
		}
		return b
	}
	return 0
}

// has_preceding_jsdoc_comment reports whether a JSDoc comment preceded the current token.
@[inline]
pub fn (s &Scanner) has_preceding_jsdoc_comment() bool {
	return (s.state.token_flags & ast.tok_preceding_jsdoc_comment) != 0
}

// has_unicode_escape reports whether the current token contained a Unicode escape sequence.
@[inline]
pub fn (s &Scanner) has_unicode_escape() bool {
	return (s.state.token_flags & (ast.tok_unicode_escape | ast.tok_extended_unicode_escape)) != 0
}

// has_extended_unicode_escape reports whether the current token contained an extended Unicode escape.
@[inline]
pub fn (s &Scanner) has_extended_unicode_escape() bool {
	return (s.state.token_flags & ast.tok_extended_unicode_escape) != 0
}

// is_unterminated reports whether the current literal or comment token was unterminated.
@[inline]
pub fn (s &Scanner) is_unterminated() bool {
	return (s.state.token_flags & ast.tok_unterminated) != 0
}

// is_identifier reports whether the current token is an identifier or contextual keyword.
@[inline]
pub fn (s &Scanner) is_identifier() bool {
	return s.state.token == .identifier || ast.is_contextual_keyword_kind(s.state.token)
}

// is_reserved_word reports whether the current token is an ECMAScript reserved word.
@[inline]
pub fn (s &Scanner) is_reserved_word() bool {
	return ast.is_reserved_word_kind(s.state.token)
}

@[noinline]
fn (mut s Scanner) err(code u32, start int, length int, args ...string) {
	s.state.errors << ScannerError{
		code:   code
		start:  start
		length: length
		args:   args.clone()
	}
	if cb := s.on_error {
		cb(code, start, length, args)
	}
}

@[noinline]
fn (mut s Scanner) err_at_cur(code u32, args ...string) {
	s.err(code, s.state.pos, 0, ...args)
}

@[direct_array_access; inline]
fn (s &Scanner) char_code_at(pos int) int {
	if pos >= s.end {
		return -1
	}
	b := s.buf[pos]
	if b < 0x80 {
		return int(b)
	}
	cp, _ := diag.decode_utf8_at(s.text, pos)
	return int(cp)
}

@[direct_array_access; inline]
fn (s &Scanner) char_size_at(pos int) (u32, int) {
	if pos >= s.end {
		return 0, 0
	}
	b := s.buf[pos]
	if b < 0x80 {
		return u32(b), 1
	}
	return diag.decode_utf8_at(s.text, pos)
}

// ── Main scan loop ────────────────────────────────────────────────────────────

@[direct_array_access; noinline]
fn (mut s Scanner) skip_long_spaces(start int) int {
	return mem.skip_spaces_tabs_simd(s.buf, start, s.end)
}

@[direct_array_access; inline]
fn (mut s Scanner) skip_indent_from(start int) int {
	mut sp := start
	if sp + 8 <= s.end && mem.load_u64_le(s.buf, sp) == u64(0x2020_2020_2020_2020) {
		sp += 8
		if sp < s.end && (s.buf[sp] == ` ` || s.buf[sp] == `\t`) {
			return s.skip_long_spaces(sp)
		}
		return sp
	}
	for _ in 0 .. 8 {
		if sp < s.end && (s.buf[sp] == ` ` || s.buf[sp] == `\t`) {
			sp++
		} else {
			break
		}
	}
	if _unlikely_(sp < s.end && (s.buf[sp] == ` ` || s.buf[sp] == `\t`)) {
		return s.skip_long_spaces(sp)
	}
	return sp
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_conflict_marker_branch() (ast.SyntaxKind, bool) {
	s.state.pos = s.scan_conflict_marker_trivia(s.state.pos)
	if !s.skip_trivia {
		s.state.token = .conflict_marker_trivia
		return .conflict_marker_trivia, false
	}
	return .unknown, true
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_non_ascii_or_invalid(b u8) (ast.SyntaxKind, bool) {
	if b == 0 {
		s.err(1127, s.state.pos, 1) // Invalid character.
		s.state.pos = s.end
		s.state.token = .end_of_file
		return .end_of_file, false
	}
	if b < 0x80 {
		s.err(1127, s.state.pos, 1) // Invalid character.
		s.state.pos++
		s.state.token = .unknown
		return .unknown, false
	}
	cp, sz := diag.decode_utf8_at(s.text, s.state.pos)
	if sz == 0 {
		s.state.token = .end_of_file
		return .end_of_file, false
	}
	if is_line_break(cp) {
		s.state.token_flags |= ast.tok_preceding_line_break
		s.state.pos += sz
		if !s.skip_trivia {
			s.state.token = .new_line_trivia
			return .new_line_trivia, false
		}
		return .unknown, true
	}
	if is_whitespace_single_line(cp) {
		s.state.pos += sz
		if !s.skip_trivia {
			s.state.token = .whitespace_trivia
			return .whitespace_trivia, false
		}
		return .unknown, true
	}
	if is_identifier_start(cp) {
		return s.scan_unicode_identifier(s.state.pos, s.state.pos + sz), false
	}
	s.err(1127, s.state.pos, sz)
	s.state.pos += sz
	s.state.token = .unknown
	return .unknown, false
}

@[direct_array_access; noinline]
fn (mut s Scanner) skip_trivia_slow() {
	for s.state.pos < s.end {
		b0 := s.buf[s.state.pos]
		if b0 == ` ` {
			if s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] != ` `
				&& s.buf[s.state.pos + 1] != `\t` {
				s.state.pos++
			} else if s.state.pos + 8 <= s.end
				&& mem.load_u64_le(s.buf, s.state.pos) == u64(0x2020_2020_2020_2020) {
				s.state.pos = s.skip_long_spaces(s.state.pos + 8)
			} else {
				s.state.pos = s.skip_indent_from(s.state.pos + 1)
			}
			continue
		}
		if b0 == `\t` {
			s.state.pos = s.skip_indent_from(s.state.pos + 1)
			continue
		}
		if b0 == `\n` {
			s.state.token_flags |= ast.tok_preceding_line_break
			s.state.pos = s.skip_indent_from(s.state.pos + 1)
			continue
		}
		if b0 == `\r` {
			s.state.token_flags |= ast.tok_preceding_line_break
			s.state.pos++
			if s.state.pos < s.end && s.buf[s.state.pos] == `\n` {
				s.state.pos++
			}
			s.state.pos = s.skip_indent_from(s.state.pos)
			continue
		}
		break
	}
}

@[direct_array_access]
pub fn (mut s Scanner) scan() ast.SyntaxKind {
	s.state.full_start_pos = s.state.pos
	s.state.token_flags = ast.tok_none
	if _unlikely_(s.state.token_value.len != 0) {
		s.state.token_value = ''
	}

	if s.skip_trivia && s.state.pos < s.end {
		b_fast := s.buf[s.state.pos]
		if b_fast > ` ` {
			// Common non-whitespace case: skip the trivia loop completely
		} else if b_fast == ` ` && s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] > ` ` {
			s.state.pos++
		} else if b_fast == `\n` {
			s.state.token_flags |= ast.tok_preceding_line_break
			s.state.pos = s.skip_indent_from(s.state.pos + 1)
			if s.state.pos < s.end && s.buf[s.state.pos] <= ` ` {
				s.skip_trivia_slow()
			}
		} else {
			s.skip_trivia_slow()
		}
	}

	s.state.token_start = s.state.pos
	if _unlikely_(s.state.pos >= s.end) {
		s.state.token_atom = mem.empty_atom_id
		s.state.token = .end_of_file
		return .end_of_file
	}

	b := s.buf[s.state.pos]
	// FIRST[256] fast dispatch
	if _likely_(b < 0x80) {
		f := first_table[b]
		if f >= 18 {
			s.state.pos++
			tok := unsafe { ast.SyntaxKind(u16(f)) }
			s.state.token_atom = mem.empty_atom_id
			s.state.token = tok
			return tok
		}
		if f == first_name {
			return s.scan_ascii_identifier()
		}
		s.state.token_atom = mem.empty_atom_id
		if f == first_quote {
			s.scan_string(false)
			s.state.token = .string_literal
			return .string_literal
		}
		if f == first_digit {
			return s.scan_number()
		}
		if f == first_dot {
			if s.state.pos + 1 < s.end {
				n1 := s.buf[s.state.pos + 1]
				if n1 >= `0` && n1 <= `9` {
					return s.scan_number()
				}
				if n1 == `.` && s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `.` {
					s.state.pos += 3
					s.state.token = .dot_dot_dot_token
					return .dot_dot_dot_token
				}
			}
			s.state.pos++
			s.state.token = .dot_token
			return .dot_token
		}
	} else {
		s.state.token_atom = mem.empty_atom_id
	}
	return s.scan_other()
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_other() ast.SyntaxKind {
	mut first_iter := true
	for {
		if !first_iter {
			s.state.token_start = s.state.pos
			if s.state.pos >= s.end {
				s.state.token = .end_of_file
				return .end_of_file
			}
		}

		b := s.buf[s.state.pos]
		// FIRST[256] dispatch for loop iterations after comment/trivia continue
		if !first_iter && b < 0x80 {
			f := first_table[b]
			if f >= 18 {
				s.state.pos++
				tok := unsafe { ast.SyntaxKind(u16(f)) }
				s.state.token = tok
				return tok
			}
			if f == first_name {
				return s.scan_ascii_identifier()
			}
			if f == first_dot {
				if s.state.pos + 1 < s.end {
					n1 := s.buf[s.state.pos + 1]
					if n1 >= `0` && n1 <= `9` {
						return s.scan_number()
					}
					if n1 == `.` && s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `.` {
						s.state.pos += 3
						s.state.token = .dot_dot_dot_token
						return .dot_dot_dot_token
					}
				}
				s.state.pos++
				s.state.token = .dot_token
				return .dot_token
			}
		}
		first_iter = false

		match b {
			`\n`, `\r` {
				s.state.token_flags |= ast.tok_preceding_line_break
				if b == `\r` && s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] == `\n` {
					s.state.pos += 2
				} else {
					s.state.pos++
				}
				if !s.skip_trivia {
					s.state.token = .new_line_trivia
					return .new_line_trivia
				}
				continue
			}
			` `, `\t`, `\v`, `\f` {
				s.state.pos++
				if !s.skip_trivia {
					for s.state.pos < s.end {
						nb := s.buf[s.state.pos]
						if nb == ` ` || nb == `\t` || nb == `\v` || nb == `\f` {
							s.state.pos++
						} else {
							break
						}
					}
					s.state.token = .whitespace_trivia
					return .whitespace_trivia
				}
				for s.state.pos < s.end {
					nb := s.buf[s.state.pos]
					if nb == ` ` || nb == `\t` {
						s.state.pos++
					} else {
						break
					}
				}
				continue
			}
			`"`, `'` {
				s.scan_string(false)
				s.state.token = .string_literal
				return .string_literal
			}
			`\`` {
				return s.scan_template_and_set_token_value(true)
			}
			`0`...`9` {
				return s.scan_number()
			}
			`/` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `/` {
						s.scan_single_line_comment()
						if !s.skip_trivia {
							s.state.token = .single_line_comment_trivia
							return .single_line_comment_trivia
						}
						continue
					}
					if next == `*` {
						s.scan_multi_line_comment()
						if !s.skip_trivia {
							s.state.token = .multi_line_comment_trivia
							return .multi_line_comment_trivia
						}
						continue
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .slash_equals_token
						return .slash_equals_token
					}
				}
				s.state.pos++
				s.state.token = .slash_token
				return .slash_token
			}
			`*` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `*` {
						if s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `=` {
							s.state.pos += 3
							s.state.token = .asterisk_asterisk_equals_token
							return .asterisk_asterisk_equals_token
						}
						s.state.pos += 2
						s.state.token = .asterisk_asterisk_token
						return .asterisk_asterisk_token
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .asterisk_equals_token
						return .asterisk_equals_token
					}
				}
				s.state.pos++
				if s.state.skip_jsdoc_leading_asterisks > 0
					&& (s.state.token_flags & ast.tok_preceding_line_break) != 0 {
					s.state.token_flags &= ~ast.tok_preceding_line_break
					continue
				}
				s.state.token = .asterisk_token
				return .asterisk_token
			}
			`+` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `+` {
						s.state.pos += 2
						s.state.token = .plus_plus_token
						return .plus_plus_token
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .plus_equals_token
						return .plus_equals_token
					}
				}
				s.state.pos++
				s.state.token = .plus_token
				return .plus_token
			}
			`-` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `-` {
						s.state.pos += 2
						s.state.token = .minus_minus_token
						return .minus_minus_token
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .minus_equals_token
						return .minus_equals_token
					}
				}
				s.state.pos++
				s.state.token = .minus_token
				return .minus_token
			}
			`=` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `=` {
						if s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `=` {
							s.state.pos += 3
							s.state.token = .equals_equals_equals_token
							return .equals_equals_equals_token
						}
						s.state.pos += 2
						s.state.token = .equals_equals_token
						return .equals_equals_token
					}
					if next == `>` {
						s.state.pos += 2
						s.state.token = .equals_greater_than_token
						return .equals_greater_than_token
					}
				}
				s.state.pos++
				s.state.token = .equals_token
				return .equals_token
			}
			`!` {
				if s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] == `=` {
					if s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `=` {
						s.state.pos += 3
						s.state.token = .exclamation_equals_equals_token
						return .exclamation_equals_equals_token
					}
					s.state.pos += 2
					s.state.token = .exclamation_equals_token
					return .exclamation_equals_token
				}
				s.state.pos++
				s.state.token = .exclamation_token
				return .exclamation_token
			}
			`<` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `<` {
						if _unlikely_(s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `<`
							&& s.is_conflict_marker_trivia_at(s.state.pos)) {
							tok, cont := s.scan_conflict_marker_branch()
							if cont {
								continue
							}
							return tok
						}
						if s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `=` {
							s.state.pos += 3
							s.state.token = .less_than_less_than_equals_token
							return .less_than_less_than_equals_token
						}
						s.state.pos += 2
						s.state.token = .less_than_less_than_token
						return .less_than_less_than_token
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .less_than_equals_token
						return .less_than_equals_token
					}
					if next == `/` && s.language_variant == .jsx {
						s.state.pos += 2
						s.state.token = .less_than_slash_token
						return .less_than_slash_token
					}
				}
				s.state.pos++
				s.state.token = .less_than_token
				return .less_than_token
			}
			`>` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `>` {
						if s.state.pos + 2 < s.end {
							n2 := s.buf[s.state.pos + 2]
							if n2 == `>` {
								if _unlikely_(s.is_conflict_marker_trivia_at(s.state.pos)) {
									tok, cont := s.scan_conflict_marker_branch()
									if cont {
										continue
									}
									return tok
								}
								if s.state.pos + 3 < s.end && s.buf[s.state.pos + 3] == `=` {
									s.state.pos += 4
									s.state.token = .greater_than_greater_than_greater_than_equals_token
									return .greater_than_greater_than_greater_than_equals_token
								}
								s.state.pos += 3
								s.state.token = .greater_than_greater_than_greater_than_token
								return .greater_than_greater_than_greater_than_token
							}
							if n2 == `=` {
								s.state.pos += 3
								s.state.token = .greater_than_greater_than_equals_token
								return .greater_than_greater_than_equals_token
							}
						}
						s.state.pos += 2
						s.state.token = .greater_than_greater_than_token
						return .greater_than_greater_than_token
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .greater_than_equals_token
						return .greater_than_equals_token
					}
				}
				s.state.pos++
				s.state.token = .greater_than_token
				return .greater_than_token
			}
			`&` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `&` {
						if s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `=` {
							s.state.pos += 3
							s.state.token = .ampersand_ampersand_equals_token
							return .ampersand_ampersand_equals_token
						}
						s.state.pos += 2
						s.state.token = .ampersand_ampersand_token
						return .ampersand_ampersand_token
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .ampersand_equals_token
						return .ampersand_equals_token
					}
				}
				s.state.pos++
				s.state.token = .ampersand_token
				return .ampersand_token
			}
			`|` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `|` {
						if s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `=` {
							s.state.pos += 3
							s.state.token = .bar_bar_equals_token
							return .bar_bar_equals_token
						}
						s.state.pos += 2
						s.state.token = .bar_bar_token
						return .bar_bar_token
					}
					if next == `=` {
						s.state.pos += 2
						s.state.token = .bar_equals_token
						return .bar_equals_token
					}
				}
				s.state.pos++
				s.state.token = .bar_token
				return .bar_token
			}
			`?` {
				if s.state.pos + 1 < s.end {
					next := s.buf[s.state.pos + 1]
					if next == `.` {
						// `?.` followed by a digit is `?` then `.digit`
						if !(s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] >= `0`
							&& s.buf[s.state.pos + 2] <= `9`) {
							s.state.pos += 2
							s.state.token = .question_dot_token
							return .question_dot_token
						}
					} else if next == `?` {
						if s.state.pos + 2 < s.end && s.buf[s.state.pos + 2] == `=` {
							s.state.pos += 3
							s.state.token = .question_question_equals_token
							return .question_question_equals_token
						}
						s.state.pos += 2
						s.state.token = .question_question_token
						return .question_question_token
					}
				}
				s.state.pos++
				s.state.token = .question_token
				return .question_token
			}
			`^` {
				if s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] == `=` {
					s.state.pos += 2
					s.state.token = .caret_equals_token
					return .caret_equals_token
				}
				s.state.pos++
				s.state.token = .caret_token
				return .caret_token
			}
			`%` {
				if s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] == `=` {
					s.state.pos += 2
					s.state.token = .percent_equals_token
					return .percent_equals_token
				}
				s.state.pos++
				s.state.token = .percent_token
				return .percent_token
			}
			`#` {
				if s.state.pos == 0 && s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] == `!` {
					s.scan_shebang()
					if !s.skip_trivia {
						s.state.token = .single_line_comment_trivia
						return .single_line_comment_trivia
					}
					continue
				}
				return s.scan_private_identifier()
			}
			`\\` {
				return s.scan_identifier_with_escape()
			}
			else {
				tok, cont := s.scan_non_ascii_or_invalid(b)
				if cont {
					continue
				}
				return tok
			}
		}
	}
	return .end_of_file
}

// ── Identifiers & Keywords (NameCache + SWAR/table fast-path) ─────────────────

@[ignore_overflow; inline]
fn swar_non_ident_mask(w u64) u64 {
	lo7 := w & 0x7f7f_7f7f_7f7f_7f7f
	digit := (lo7 + 0x5050_5050_5050_5050) & ~(lo7 + 0x4646_4646_4646_4646)
	lower := lo7 | 0x2020_2020_2020_2020
	alpha := (lower + 0x1f1f_1f1f_1f1f_1f1f) & ~(lower + 0x0505_0505_0505_0505)
	us_y := lo7 ^ 0x5f5f_5f5f_5f5f_5f5f
	us := ~((us_y + 0x7f7f_7f7f_7f7f_7f7f) | us_y)
	dl_y := lo7 ^ 0x2424_2424_2424_2424
	dl := ~((dl_y + 0x7f7f_7f7f_7f7f_7f7f) | dl_y)
	return ((~(digit | alpha | us | dl)) | w) & mem.swar_highs
}

@[direct_array_access; ignore_overflow]
fn (mut s Scanner) scan_ascii_identifier() ast.SyntaxKind {
	start := s.state.pos
	mut i := start + 1
	end := s.end
	if _likely_(i + 16 <= end) {
		s20 := mem.splat_u8x16_fast(0x20)
		s_a_bias := mem.splat_u8x16_fast(u8(0x80) - `a`)
		s_d_bias := mem.splat_u8x16_fast(u8(0x80) - `0`)
		s_a_lim := mem.splat_i8x16_fast(i8(-128 + 26))
		s_d_lim := mem.splat_i8x16_fast(i8(-128 + 10))
		sus := mem.splat_u8x16_fast(`_`)
		sdol := mem.splat_u8x16_fast(`$`)
		v0 := mem.load_u8x16(s.buf, i)
		lv0 := v0.or(s20)
		alpha0 := (lv0 + s_a_bias).to_i8x16().lt(s_a_lim)
		digit0 := (v0 + s_d_bias).to_i8x16().lt(s_d_lim)
		extra0 := v0.eq(sus).or(v0.eq(sdol))
		m0 := alpha0.or(digit0).or(extra0).not().bitmask()
		if _likely_(m0 != 0) {
			i += bits.trailing_zeros_16(m0)
			if _unlikely_(s.buf[i] == `\\` || (!s.is_ascii_src && s.buf[i] >= 0x80)) {
				return s.scan_ascii_identifier_escape_or_utf8(start, i)
			}
		} else {
			return s.scan_ascii_identifier_tail(start, i + 16)
		}
	} else {
		return s.scan_ascii_identifier_tail(start, i)
	}
	s.state.pos = i
	len := i - start
	if _likely_(len <= 16 && s.name_cache.short.len == mem.name_cache_short_slots) {
		mut lo := mem.load_u64_le(s.buf, start)
		mut hi := u64(0)
		if len <= 8 {
			lo &= (~u64(0)) >> u64(((8 - len) << 3) & 63)
		} else {
			hi = mem.load_u64_le(s.buf, start + 8)
			hi &= (~u64(0)) >> u64(((16 - len) << 3) & 63)
		}
		h64 := if len <= 8 {
			lo * u64(0x9e37_79b9_7f4a_7c15)
		} else {
			(lo ^ (hi * u64(0xc2b2_ae3d_27d4_eb4f))) * u64(0x9e37_79b9_7f4a_7c15)
		}
		has_l0 := s.name_cache.l0.len == mem.name_cache_l0_slots
		l0_idx := int(h64 >> (64 - mem.name_cache_l0_bits))
		if _likely_(has_l0) {
			s0 := unsafe { &s.name_cache.l0[l0_idx] }
			if _likely_(s0.len == u8(len) && ((s0.lo ^ lo) | (s0.hi ^ hi)) == 0) {
				kind := unsafe { ast.SyntaxKind(s0.kind) }
				s.state.token = kind
				s.state.token_atom = s0.atom
				return kind
			}
		}
		idx := int(h64 >> (64 - mem.name_cache_short_bits))
		slot := unsafe { &s.name_cache.short[idx] }
		if _likely_(slot.len == u8(len) && ((slot.lo ^ lo) | (slot.hi ^ hi)) == 0) {
			kind := unsafe { ast.SyntaxKind(slot.kind) }
			s.state.token = kind
			s.state.token_atom = slot.atom
			if _likely_(has_l0) {
				mut s0 := unsafe { &s.name_cache.l0[l0_idx] }
				s0.lo = slot.lo
				s0.hi = slot.hi
				s0.atom = slot.atom
				s0.kind = slot.kind
				s0.len = slot.len
			}
			return kind
		}
		// 2-way associative probe in same/adjacent slot to eliminate collision misses
		alt := unsafe { &s.name_cache.short[idx ^ 1] }
		if alt.len == u8(len) && ((alt.lo ^ lo) | (alt.hi ^ hi)) == 0 {
			return s.hit_ascii_identifier_alt(idx, l0_idx, has_l0)
		}
		return s.finish_ascii_identifier_short_miss(start, len, lo, hi, idx)
	}
	return s.finish_ascii_identifier_long(start, len)
}

@[direct_array_access; noinline]
fn (mut s Scanner) hit_ascii_identifier_alt(idx int, l0_idx int, has_l0 bool) ast.SyntaxKind {
	mut slot := unsafe { &s.name_cache.short[idx] }
	mut alt := unsafe { &s.name_cache.short[idx ^ 1] }
	kind := unsafe { ast.SyntaxKind(alt.kind) }
	s.state.token = kind
	s.state.token_atom = alt.atom
	tmp := *slot
	unsafe {
		*slot = *alt
		*alt = tmp
	}
	if has_l0 {
		unsafe {
			s.name_cache.l0[l0_idx] = *slot
		}
	}
	return kind
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_ascii_identifier_escape_or_utf8(start int, i int) ast.SyntaxKind {
	nb := s.buf[i]
	if nb == `\\` {
		return s.scan_identifier_with_escape_from(start, i)
	}
	cp, sz := diag.decode_utf8_at(s.text, i)
	if sz > 0 && is_identifier_part(cp, s.language_variant) {
		return s.scan_unicode_identifier(start, i + sz)
	}
	s.state.pos = i
	return s.finish_ascii_identifier_any(start, i - start)
}

@[direct_array_access; ignore_overflow; noinline]
fn (mut s Scanner) scan_ascii_identifier_tail(start int, i_in int) ast.SyntaxKind {
	mut i := i_in
	end := s.end
	if i + 16 <= end {
		s20 := mem.splat_u8x16_fast(0x20)
		s_a_bias := mem.splat_u8x16_fast(u8(0x80) - `a`)
		s_d_bias := mem.splat_u8x16_fast(u8(0x80) - `0`)
		s_a_lim := mem.splat_i8x16_fast(i8(-128 + 26))
		s_d_lim := mem.splat_i8x16_fast(i8(-128 + 10))
		sus := mem.splat_u8x16_fast(`_`)
		sdol := mem.splat_u8x16_fast(`$`)
		mut found_end := false
		for i + 32 <= end {
			v0 := mem.load_u8x16(s.buf, i)
			v1 := mem.load_u8x16(s.buf, i + 16)
			lv0 := v0.or(s20)
			lv1 := v1.or(s20)
			a0 := (lv0 + s_a_bias).to_i8x16().lt(s_a_lim)
			d0 := (v0 + s_d_bias).to_i8x16().lt(s_d_lim)
			e0 := v0.eq(sus).or(v0.eq(sdol))
			m0 := a0.or(d0).or(e0).not().bitmask()
			if m0 != 0 {
				i += bits.trailing_zeros_16(m0)
				found_end = true
				break
			}
			a1 := (lv1 + s_a_bias).to_i8x16().lt(s_a_lim)
			d1 := (v1 + s_d_bias).to_i8x16().lt(s_d_lim)
			e1 := v1.eq(sus).or(v1.eq(sdol))
			m1 := a1.or(d1).or(e1).not().bitmask()
			if m1 != 0 {
				i += 16 + bits.trailing_zeros_16(m1)
				found_end = true
				break
			}
			i += 32
		}
		for !found_end && i + 16 <= end {
			v := mem.load_u8x16(s.buf, i)
			lv := v.or(s20)
			alpha := (lv + s_a_bias).to_i8x16().lt(s_a_lim)
			digit := (v + s_d_bias).to_i8x16().lt(s_d_lim)
			extra := v.eq(sus).or(v.eq(sdol))
			m := alpha.or(digit).or(extra).not().bitmask()
			if m != 0 {
				i += bits.trailing_zeros_16(m)
				found_end = true
				break
			}
			i += 16
		}
		if !found_end {
			for i < end && ident_part_ascii[s.buf[i]] != 0 {
				i++
			}
		}
	} else if i + 8 <= end {
		bad := swar_non_ident_mask(mem.load_u64_le(s.buf, i))
		if _likely_(bad != 0) {
			i += bits.trailing_zeros_64(bad) >> 3
		} else {
			i += 8
			for i < end && ident_part_ascii[s.buf[i]] != 0 {
				i++
			}
		}
	} else {
		for i < end && ident_part_ascii[s.buf[i]] != 0 {
			i++
		}
	}
	if i < end && (s.buf[i] == `\\` || (!s.is_ascii_src && s.buf[i] >= 0x80)) {
		return s.scan_ascii_identifier_escape_or_utf8(start, i)
	}
	s.state.pos = i
	len := i - start
	if _likely_(len > 16) {
		return s.finish_ascii_identifier_long(start, len)
	}
	return s.finish_ascii_identifier_any(start, len)
}

@[direct_array_access; ignore_overflow; noinline]
fn (mut s Scanner) finish_ascii_identifier_short_miss(start int, len int, lo u64, hi u64, idx int) ast.SyntaxKind {
	mut a := s.atoms
	ptr := unsafe { &u8(s.buf.data) + start }
	h, b0, b1 := mem.hash_and_words_short_32(lo, hi, len)
	a.prefetch_shard_for_hash(h)
	cidx := u32(u8(lo)) - u32(`a`)
	mut kind_u16 := u16(ast.SyntaxKind.identifier)
	if cidx < 25 && len <= 11 && (kw_len_mask_by_first[cidx] & (u16(1) << u32(len))) != 0 {
		all_lower := if len <= 8 {
			((~lo) & (u64(0x6060_6060_6060_6060) >> u64(((8 - len) << 3) & 63))) == 0
		} else {
			(((~lo) & u64(0x6060_6060_6060_6060)) | ((~hi) & (u64(0x6060_6060_6060_6060) >> u64(((16 - len) << 3) & 63)))) == 0
		}
		if all_lower {
			kind_u16 = u16(lookup_keyword_words(lo, hi, len))
		}
	}
	atom := a.intern_short_words_with_hash(ptr, len, h, b0, b1)
	unsafe {
		mut dst := &s.name_cache.short[idx]
		if dst.len != 0 {
			s.name_cache.short[idx ^ 1] = *dst
		}
		dst.lo = lo
		dst.hi = hi
		dst.atom = atom
		dst.kind = kind_u16
		dst.len = u8(len)
		if s.name_cache.l0.len == mem.name_cache_l0_slots {
			l0_idx := idx >> (mem.name_cache_short_bits - mem.name_cache_l0_bits)
			mut d0 := &s.name_cache.l0[l0_idx]
			d0.lo = lo
			d0.hi = hi
			d0.atom = atom
			d0.kind = kind_u16
			d0.len = u8(len)
		}
	}
	kind := unsafe { ast.SyntaxKind(kind_u16) }
	s.state.token = kind
	s.state.token_atom = atom
	return kind
}

@[direct_array_access; ignore_overflow; noinline]
fn (mut s Scanner) finish_ascii_identifier_any(start int, len int) ast.SyntaxKind {
	if _likely_(len <= 16 && s.name_cache.short.len == mem.name_cache_short_slots) {
		mut lo := u64(0)
		mut hi := u64(0)
		if start + 16 <= s.buf.len {
			lo = mem.load_u64_le(s.buf, start)
			if len <= 8 {
				lo &= (~u64(0)) >> u64(((8 - len) << 3) & 63)
			} else {
				hi = mem.load_u64_le(s.buf, start + 8)
				hi &= (~u64(0)) >> u64(((16 - len) << 3) & 63)
			}
		} else if len <= 8 && start + 8 <= s.buf.len {
			lo = mem.load_u64_le(s.buf, start)
			lo &= (~u64(0)) >> u64(((8 - len) << 3) & 63)
		} else {
			lo, hi = mem.load_short_words_tail(s.buf, start, len)
		}
		idx := if len <= 8 {
			int((lo * u64(0x9e37_79b9_7f4a_7c15)) >> (64 - mem.name_cache_short_bits))
		} else {
			int(((lo ^ (hi * u64(0xc2b2_ae3d_27d4_eb4f))) * u64(0x9e37_79b9_7f4a_7c15)) >> (64 - mem.name_cache_short_bits))
		}
		slot := unsafe { &s.name_cache.short[idx] }
		if _likely_(slot.len == u8(len) && ((slot.lo ^ lo) | (slot.hi ^ hi)) == 0) {
			kind := unsafe { ast.SyntaxKind(slot.kind) }
			s.state.token = kind
			s.state.token_atom = slot.atom
			return kind
		}
		alt := unsafe { &s.name_cache.short[idx ^ 1] }
		if alt.len == u8(len) && ((alt.lo ^ lo) | (alt.hi ^ hi)) == 0 {
			kind := unsafe { ast.SyntaxKind(alt.kind) }
			s.state.token = kind
			s.state.token_atom = alt.atom
			tmp := *slot
			unsafe {
				*slot = *alt
				*alt = tmp
			}
			return kind
		}
		return s.finish_ascii_identifier_short_miss(start, len, lo, hi, idx)
	}
	return s.finish_ascii_identifier_long(start, len)
}

@[direct_array_access; ignore_overflow; noinline]
fn (mut s Scanner) finish_ascii_identifier_long(start int, len int) ast.SyntaxKind {
	mut a := s.atoms
	if len <= 32 && s.name_cache.long.len == mem.name_cache_long_slots {
		w0, w1, w2, w3 := mem.load_long_words(s.buf, start, len)
		mixed0 := w0 ^ ((w2 << 32) | (w2 >> 32))
		mixed1 := w1 ^ ((w3 << 32) | (w3 >> 32))
		idx := int(((mixed0 ^ (mixed1 * u64(0xc2b2_ae3d_27d4_eb4f))) * u64(0x9e37_79b9_7f4a_7c15)) >> (64 - mem.name_cache_long_bits))
		slot := unsafe { &s.name_cache.long[idx] }
		if _likely_(slot.len == u16(len)
			&& ((slot.w0 ^ w0) | (slot.w1 ^ w1) | (slot.w2 ^ w2) | (slot.w3 ^ w3)) == 0) {
			s.state.token = .identifier
			s.state.token_atom = slot.atom
			return .identifier
		}
		alt := unsafe { &s.name_cache.long[idx ^ 1] }
		if alt.len == u16(len)
			&& ((alt.w0 ^ w0) | (alt.w1 ^ w1) | (alt.w2 ^ w2) | (alt.w3 ^ w3)) == 0 {
			s.state.token = .identifier
			s.state.token_atom = alt.atom
			tmp := *slot
			unsafe {
				*slot = *alt
				*alt = tmp
			}
			return .identifier
		}
		ptr := unsafe { &u8(s.buf.data) + start }
		atom := a.intern_ptr(ptr, len)
		if slot.atom != mem.empty_atom_id {
			unsafe {
				s.name_cache.long[idx ^ 1] = *slot
			}
		}
		s.name_cache.long[idx] = mem.LongNameSlot{
			w0:   w0
			w1:   w1
			w2:   w2
			w3:   w3
			atom: atom
			kind: u16(ast.SyntaxKind.identifier)
			len:  u16(len)
		}
		s.state.token = .identifier
		s.state.token_atom = atom
		return .identifier
	}
	atom := s.name_cache.get_or_intern_very_long(mut a, s.buf, start, len)
	s.state.token = .identifier
	s.state.token_atom = atom
	return .identifier
}

@[direct_array_access]
fn (mut s Scanner) scan_unicode_identifier(start int, next_pos int) ast.SyntaxKind {
	mut i := next_pos
	for i < s.end {
		b := s.buf[i]
		if b < 0x80 {
			if ident_part_ascii[b] != 0 {
				i++
				continue
			}
			if b == `\\` {
				return s.scan_identifier_with_escape_from(start, i)
			}
			break
		}
		cp, sz := diag.decode_utf8_at(s.text, i)
		if sz == 0 || !is_identifier_part(cp, .standard) {
			break
		}
		i += sz
	}
	s.state.pos = i
	txt := s.text[start..i]
	mut a := s.atoms
	atom := a.intern(txt)
	s.state.token = .identifier
	s.state.token_atom = atom
	s.state.token_value = txt
	return .identifier
}

fn (mut s Scanner) scan_identifier_with_escape() ast.SyntaxKind {
	return s.scan_identifier_with_escape_from(s.state.pos, s.state.pos)
}

@[direct_array_access]
fn (mut s Scanner) scan_identifier_with_escape_from(start int, escape_pos int) ast.SyntaxKind {
	mut out := []u8{cap: 32}
	if escape_pos > start {
		for k in start .. escape_pos {
			out << s.buf[k]
		}
	}
	mut i := escape_pos
	is_first := escape_pos == start
	mut first_char := is_first

	for i < s.end {
		b := s.buf[i]
		if b == `\\` {
			if i + 1 < s.end && s.buf[i + 1] == `u` {
				cp, next_i, ok := s.scan_unicode_escape_at(i)
				if !ok {
					if first_char {
						s.err(1127, i, 1)
						s.state.pos = i + 1
						s.state.token = .unknown
						return .unknown
					}
					break
				}
				valid := if first_char {
					is_identifier_start(cp)
				} else {
					is_identifier_part(cp, .standard)
				}
				if !valid {
					if first_char {
						s.err(1127, i, 1)
						s.state.pos = i + 1
						s.state.token = .unknown
						return .unknown
					}
					break
				}
				if i + 2 < s.end && s.buf[i + 2] == `{` {
					s.state.token_flags |= ast.tok_extended_unicode_escape
				} else {
					s.state.token_flags |= ast.tok_unicode_escape
				}
				append_utf8(mut out, cp)
				i = next_i
				first_char = false
				continue
			}
			if first_char {
				s.err(1127, i, 1)
				s.state.pos = i + 1
				s.state.token = .unknown
				return .unknown
			}
			break
		}
		if b < 0x80 {
			ok := if first_char { ident_start_ascii[b] != 0 } else { ident_part_ascii[b] != 0 }
			if !ok {
				break
			}
			out << b
			i++
			first_char = false
			continue
		}
		cp, sz := diag.decode_utf8_at(s.text, i)
		valid := sz > 0 && if first_char {
			is_identifier_start(cp)
		} else {
			is_identifier_part(cp, .standard)
		}
		if !valid {
			break
		}
		for k in 0 .. sz {
			out << s.buf[i + k]
		}
		i += sz
		first_char = false
	}

	s.state.pos = i
	val := out.bytestr()
	mut a := s.atoms
	s.state.token_atom = a.intern(val)
	s.state.token_value = val
	kw := lookup_keyword(val)
	if kw != .identifier {
		// Escaped reserved word/keyword: TS7 returns keyword (with UnicodeEscape flag) so parser checks!
		s.state.token = kw
		return kw
	}
	s.state.token = .identifier
	return .identifier
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_private_identifier() ast.SyntaxKind {
	hash_pos := s.state.pos
	s.state.pos++
	if s.state.pos >= s.end {
		s.err(1127, hash_pos, 1)
		s.state.token = .unknown
		return .unknown
	}
	b := s.buf[s.state.pos]
	if b < 0x80 && ident_start_ascii[b] != 0 {
		mut i := s.state.pos + 1
		for i < s.end && ident_part_ascii[s.buf[i]] != 0 {
			i++
		}
		if i < s.end && (s.buf[i] == `\\` || s.buf[i] >= 0x80) {
			// Slow path for unicode or escapes after #
			s.scan_identifier_with_escape_from(s.state.pos, i)
			val := '#' + s.state.token_value
			mut a := s.atoms
			s.state.token_atom = a.intern(val)
			s.state.token_value = val
			s.state.token = .private_identifier
			return .private_identifier
		}
		s.state.pos = i
		val := s.text[hash_pos..i]
		mut a := s.atoms
		s.state.token_atom = a.intern(val)
		s.state.token_value = val
		s.state.token = .private_identifier
		return .private_identifier
	}
	if b == `\\` {
		tok := s.scan_identifier_with_escape()
		if tok == .unknown {
			return .unknown
		}
		val := '#' + s.state.token_value
		mut a := s.atoms
		s.state.token_atom = a.intern(val)
		s.state.token_value = val
		s.state.token = .private_identifier
		return .private_identifier
	}
	if b >= 0x80 {
		cp, sz := diag.decode_utf8_at(s.text, s.state.pos)
		if sz > 0 && is_identifier_start(cp) {
			s.scan_unicode_identifier(s.state.pos, s.state.pos + sz)
			val := '#' + s.state.token_value
			mut a := s.atoms
			s.state.token_atom = a.intern(val)
			s.state.token_value = val
			s.state.token = .private_identifier
			return .private_identifier
		}
	}
	s.err(1127, hash_pos, 1)
	s.state.token = .unknown
	return .unknown
}

// ── Comments & Directives (SWAR accelerated) ──────────────────────────────────

@[direct_array_access; noinline]
fn (mut s Scanner) scan_single_line_comment() {
	start := s.state.pos
	nl, has_non_ascii := mem.find_newline_simd(s.buf, start + 2)
	mut end_pos := s.end
	if nl >= 0 && nl < s.end {
		if has_non_ascii && s.buf[nl] == 0xe2 {
			end_pos = find_newline_range(s.buf, nl, s.end)
			if end_pos < 0 {
				end_pos = s.end
			}
		} else {
			end_pos = nl
		}
	}
	s.state.pos = end_pos
	if !s.state.maybe_has_directives && start + 2 < end_pos && s.buf[start + 2] == `/`
		&& find_byte_range(s.buf, start + 3, end_pos, `<`) >= 0 {
		s.state.maybe_has_directives = true
	}
	s.check_comment_directive(start, end_pos)
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_shebang() {
	start := s.state.pos
	nl := find_newline_range(s.buf, start + 2, s.end)
	if nl < 0 {
		s.state.pos = s.end
	} else {
		s.state.pos = nl
	}
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_multi_line_comment() {
	start := s.state.pos
	mut p := start + 2
	is_jsdoc := p < s.end && s.buf[p] == `*` && (p + 1 >= s.end || s.buf[p + 1] != `/`)
	mut closed := false
	for p < s.end {
		hit := mem.find_byte_simd(s.buf, p, `*`)
		if hit < 0 || hit >= s.end {
			break
		}
		if hit + 1 < s.end && s.buf[hit + 1] == `/` {
			s.state.pos = hit + 2
			closed = true
			break
		}
		p = hit + 1
	}
	if _unlikely_(!closed) {
		s.state.pos = s.end
		s.err_at_cur(1010) // '*/' expected.
	}
	if (s.state.token_flags & ast.tok_preceding_line_break) == 0 {
		nl := find_newline_range(s.buf, start, s.state.pos)
		if nl >= 0 {
			s.state.token_flags |= ast.tok_preceding_line_break
		}
	}
	if is_jsdoc {
		s.state.token_flags |= ast.tok_preceding_jsdoc_comment
	}
	// Single-pass `@` scan for JSDoc tags (@deprecated/@see/@link) and @ts- directives
	end_pos := s.state.pos
	mut at_cur := start + 2
	for at_cur < end_pos {
		at := find_byte_range(s.buf, at_cur, end_pos, `@`)
		if at < 0 {
			break
		}
		rem := end_pos - at
		if is_jsdoc && rem >= 4 {
			nb := s.buf[at + 1]
			if nb == `d` && rem >= 11 && s.buf[at + 2] == `e` && s.buf[at + 3] == `p`
				&& s.buf[at + 4] == `r` && s.buf[at + 5] == `e` && s.buf[at + 6] == `c`
				&& s.buf[at + 7] == `a` && s.buf[at + 8] == `t` && s.buf[at + 9] == `e`
				&& s.buf[at + 10] == `d` {
				s.state.token_flags |= ast.tok_preceding_jsdoc_with_deprecated
			} else if nb == `s` && s.buf[at + 2] == `e` && s.buf[at + 3] == `e` {
				s.state.token_flags |= ast.tok_preceding_jsdoc_with_see_or_link
			} else if nb == `l` && rem >= 5 && s.buf[at + 2] == `i` && s.buf[at + 3] == `n`
				&& s.buf[at + 4] == `k` {
				s.state.token_flags |= ast.tok_preceding_jsdoc_with_see_or_link
			}
		}
		if rem >= 4 && s.buf[at + 1] == `t` && s.buf[at + 2] == `s` && s.buf[at + 3] == `-` {
			s.check_comment_directive(start, end_pos)
			break
		}
		at_cur = at + 1
	}
}

@[direct_array_access]
fn (mut s Scanner) check_comment_directive(start int, end_pos int) {
	if !buf_contains_lit(s.buf, start, end_pos, '@ts-') {
		return
	}
	s.state.maybe_has_directives = true
	text := s.text[start..end_pos]
	// Match `// @ts-expect-error` or `/* @ts-ignore */`
	mut trimmed := text
	if trimmed.starts_with('//') {
		trimmed = trimmed[2..].trim_left(' \t')
	} else if trimmed.starts_with('/*') {
		trimmed = trimmed[2..]
		if trimmed.ends_with('*/') {
			trimmed = trimmed[..trimmed.len - 2]
		}
		trimmed = trimmed.trim_left(' \t*')
	}
	if trimmed.starts_with('@ts-expect-error') {
		if trimmed.len == 16 || !is_ident_char_or_digit(trimmed[16]) {
			s.state.comment_directives << ast.CommentDirective{
				loc:  ast.TextRange{
					pos: i32(start)
					end: i32(end_pos)
				}
				kind: .expect_error
			}
		}
	} else if trimmed.starts_with('@ts-ignore') {
		if trimmed.len == 10 || !is_ident_char_or_digit(trimmed[10]) {
			s.state.comment_directives << ast.CommentDirective{
				loc:  ast.TextRange{
					pos: i32(start)
					end: i32(end_pos)
				}
				kind: .ignore
			}
		}
	}
}

@[inline]
fn is_ident_char_or_digit(b u8) bool {
	return ident_part_ascii[b] != 0
}

fn (s &Scanner) is_conflict_marker_trivia_at(pos int) bool {
	if pos + 7 > s.end {
		return false
	}
	b := s.buf[pos]
	if b != `<` && b != `>` && b != `=` && b != `|` {
		return false
	}
	for k in 1 .. 7 {
		if s.buf[pos + k] != b {
			return false
		}
	}
	return pos == 0 || s.buf[pos - 1] == `\n` || s.buf[pos - 1] == `\r`
}

fn (mut s Scanner) scan_conflict_marker_trivia(pos int) int {
	s.err(1185, pos, 7) // Merge conflict marker encountered.
	nl, _ := mem.find_newline_simd(s.buf, pos)
	if nl < 0 {
		return s.end
	}
	return nl
}

// ── Strings (SWAR fast-path) ──────────────────────────────────────────────────

@[direct_array_access; noinline]
fn (mut s Scanner) scan_string_unterminated(start int, end_pos int) {
	s.state.token_value = s.text[start..end_pos]
	s.state.pos = end_pos
	s.state.token_flags |= ast.tok_unterminated
	s.err_at_cur(1002) // Unterminated string literal.
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_string(jsx_attribute bool) {
	quote := s.buf[s.state.pos]
	if quote == `'` {
		s.state.token_flags |= ast.tok_single_quote
	}
	s.state.pos++
	start := s.state.pos
	hit := if jsx_attribute {
		mem.find_byte_simd(s.buf, start, quote)
	} else {
		mem.find_any_byte4_simd(s.buf, start, quote, `\\`, `\n`, `\r`)
	}
	if hit < 0 || hit >= s.end {
		s.scan_string_unterminated(start, s.end)
		return
	}
	c := s.buf[hit]
	if c == quote {
		s.state.pos = hit + 1
		return
	}
	if c == `\n` || c == `\r` {
		s.scan_string_unterminated(start, hit)
		return
	}
	s.scan_string_escaped(quote, start, hit, jsx_attribute)
}

@[inline]
fn append_buf_slice(mut dst []u8, src []u8, start int, end_pos int) {
	n := end_pos - start
	if n <= 0 {
		return
	}
	old_len := dst.len
	need := old_len + n
	if dst.cap < need {
		dst.ensure_cap(need)
	}
	unsafe {
		C.memcpy(&u8(dst.data) + old_len, &u8(src.data) + start, n)
		mut a := &array(&dst)
		a.len = need
	}
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_string_escaped(quote u8, start_pos int, first_hit int, jsx_attribute bool) {
	s.state.token_flags |= ast.tok_has_escape
	mut start := start_pos
	s.scratch_u8.clear()
	need := (first_hit - start) + 32
	if s.scratch_u8.cap < need {
		s.scratch_u8.ensure_cap(need)
	}
	append_buf_slice(mut s.scratch_u8, s.buf, start, first_hit)
	s.state.pos = first_hit
	s.scan_escape_sequence(mut s.scratch_u8, false)
	start = s.state.pos

	for {
		hit := if jsx_attribute {
			mem.find_byte_simd(s.buf, s.state.pos, quote)
		} else {
			mem.find_any_byte4_simd(s.buf, s.state.pos, quote, `\\`, `\n`, `\r`)
		}
		if hit < 0 || hit >= s.end {
			append_buf_slice(mut s.scratch_u8, s.buf, start, s.end)
			s.state.token_value = s.scratch_u8.bytestr()
			s.state.pos = s.end
			s.state.token_flags |= ast.tok_unterminated
			s.err_at_cur(1002) // Unterminated string literal.
			return
		}
		c := s.buf[hit]
		if c == quote {
			append_buf_slice(mut s.scratch_u8, s.buf, start, hit)
			s.state.token_value = s.scratch_u8.bytestr()
			s.state.pos = hit + 1
			return
		}
		if c == `\n` || c == `\r` {
			append_buf_slice(mut s.scratch_u8, s.buf, start, hit)
			s.state.token_value = s.scratch_u8.bytestr()
			s.state.pos = hit
			s.state.token_flags |= ast.tok_unterminated
			s.err_at_cur(1002)
			return
		}
		append_buf_slice(mut s.scratch_u8, s.buf, start, hit)
		s.state.pos = hit
		s.scan_escape_sequence(mut s.scratch_u8, false)
		start = s.state.pos
	}
}

@[direct_array_access]
fn (mut s Scanner) scan_escape_sequence(mut out []u8, is_template bool) {
	s.state.pos++ // skip '\'
	if s.state.pos >= s.end {
		s.err_at_cur(1002)
		s.state.token_flags |= ast.tok_unterminated
		return
	}
	ch := s.buf[s.state.pos]
	s.state.pos++
	match ch {
		`0` {
			if s.state.pos < s.end && s.buf[s.state.pos] >= `0` && s.buf[s.state.pos] <= `9` {
				// Legacy octal or \0 followed by digit in template
				s.state.token_flags |= ast.tok_contains_invalid_escape
				out << `0`
			} else {
				out << 0
			}
		}
		`1`...`7` {
			s.state.token_flags |= ast.tok_contains_invalid_escape
			out << ch
		}
		`8`, `9` {
			s.state.token_flags |= ast.tok_contains_invalid_escape
			out << ch
		}
		`b` {
			out << 0x08
		}
		`t` {
			out << `\t`
		}
		`n` {
			out << `\n`
		}
		`v` {
			out << 0x0b
		}
		`f` {
			out << 0x0c
		}
		`r` {
			out << `\r`
		}
		`'` {
			out << `'`
		}
		`"` {
			out << `"`
		}
		`\\` {
			out << `\\`
		}
		`\r` {
			if s.state.pos < s.end && s.buf[s.state.pos] == `\n` {
				s.state.pos++
			}
		}
		`\n` {
			// Line continuation: emits nothing
		}
		`x` {
			s.state.token_flags |= ast.tok_hex_escape
			if s.state.pos + 2 <= s.end {
				h0 := hex_digit_val(s.buf[s.state.pos])
				h1 := hex_digit_val(s.buf[s.state.pos + 1])
				if h0 >= 0 && h1 >= 0 {
					val := u32((h0 << 4) | h1)
					append_utf8(mut out, val)
					s.state.pos += 2
					return
				}
			}
			s.state.token_flags |= ast.tok_contains_invalid_escape
			if !is_template {
				s.err(1125, s.state.pos - 2, 2) // Hexadecimal digit expected.
			}
		}
		`u` {
			if s.state.pos < s.end && s.buf[s.state.pos] == `{` {
				s.state.token_flags |= ast.tok_extended_unicode_escape
			} else {
				s.state.token_flags |= ast.tok_unicode_escape
			}
			cp, next_pos, ok := s.scan_unicode_escape_at(s.state.pos - 2)
			if ok {
				s.state.pos = next_pos
				append_utf8(mut out, cp)
			} else {
				s.state.token_flags |= ast.tok_contains_invalid_escape
				if !is_template {
					s.err(1125, s.state.pos - 2, 2)
				}
			}
		}
		else {
			if ch == 0xe2 && s.state.pos + 1 < s.end && s.buf[s.state.pos] == 0x80
				&& (s.buf[s.state.pos + 1] == 0xa8 || s.buf[s.state.pos + 1] == 0xa9) {
				// Line continuation U+2028 / U+2029
				s.state.pos += 2
				return
			}
			if ch < 0x80 {
				out << ch
			} else {
				s.state.pos--
				cp, sz := diag.decode_utf8_at(s.text, s.state.pos)
				if sz > 0 {
					for k in 0 .. sz {
						out << s.buf[s.state.pos + k]
					}
					s.state.pos += sz
				} else {
					s.state.pos++
					_ = cp
				}
			}
		}
	}
}

@[inline]
fn hex_digit_val(b u8) int {
	if b >= `0` && b <= `9` {
		return int(b - `0`)
	}
	if b >= `a` && b <= `f` {
		return int(b - `a`) + 10
	}
	if b >= `A` && b <= `F` {
		return int(b - `A`) + 10
	}
	return -1
}

@[direct_array_access]
fn (s &Scanner) scan_unicode_escape_at(backslash_pos int) (u32, int, bool) {
	if backslash_pos + 2 >= s.end || s.buf[backslash_pos + 1] != `u` {
		return 0, backslash_pos, false
	}
	mut p := backslash_pos + 2
	if s.buf[p] == `{` {
		p++
		mut val := u32(0)
		mut digits := 0
		for p < s.end && s.buf[p] != `}` {
			d := hex_digit_val(s.buf[p])
			if d < 0 {
				return 0, backslash_pos, false
			}
			val = (val << 4) | u32(d)
			if val > 0x10ffff {
				return 0, backslash_pos, false
			}
			digits++
			p++
		}
		if digits == 0 || p >= s.end || s.buf[p] != `}` {
			return 0, backslash_pos, false
		}
		return val, p + 1, true
	}
	if p + 4 > s.end {
		return 0, backslash_pos, false
	}
	mut val := u32(0)
	for k in 0 .. 4 {
		d := hex_digit_val(s.buf[p + k])
		if d < 0 {
			return 0, backslash_pos, false
		}
		val = (val << 4) | u32(d)
	}
	return val, p + 4, true
}

fn append_utf8(mut out []u8, cp u32) {
	if cp < 0x80 {
		out << u8(cp)
	} else if cp < 0x800 {
		out << u8(0xc0 | (cp >> 6))
		out << u8(0x80 | (cp & 0x3f))
	} else if cp < 0x10000 {
		out << u8(0xe0 | (cp >> 12))
		out << u8(0x80 | ((cp >> 6) & 0x3f))
		out << u8(0x80 | (cp & 0x3f))
	} else {
		out << u8(0xf0 | (cp >> 18))
		out << u8(0x80 | ((cp >> 12) & 0x3f))
		out << u8(0x80 | ((cp >> 6) & 0x3f))
		out << u8(0x80 | (cp & 0x3f))
	}
}

// ── Templates (SWAR accelerated) ──────────────────────────────────────────────

@[direct_array_access; noinline]
fn (mut s Scanner) scan_template_unterminated(started_with_backtick bool, start int) ast.SyntaxKind {
	s.state.token_value = s.text[start..s.end]
	s.state.pos = s.end
	s.state.token_flags |= ast.tok_unterminated
	s.err_at_cur(1160) // Unterminated template literal.
	s.state.token = if started_with_backtick {
		ast.SyntaxKind.no_substitution_template_literal
	} else {
		ast.SyntaxKind.template_tail
	}
	return s.state.token
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_template_and_set_token_value(is_tagged bool) ast.SyntaxKind {
	started_with_backtick := s.buf[s.state.pos] == `\``
	s.state.pos++
	start := s.state.pos

	for {
		hit := mem.find_any_byte4_simd(s.buf, s.state.pos, `\``, `$`, `\\`, `\r`)
		if hit < 0 || hit >= s.end {
			return s.scan_template_unterminated(started_with_backtick, start)
		}
		c := s.buf[hit]
		if c == `\`` {
			s.state.pos = hit + 1
			s.state.token = if started_with_backtick {
				ast.SyntaxKind.no_substitution_template_literal
			} else {
				ast.SyntaxKind.template_tail
			}
			return s.state.token
		}
		if c == `$` {
			if hit + 1 < s.end && s.buf[hit + 1] == `{` {
				s.state.pos = hit + 2
				s.state.token = if started_with_backtick {
					ast.SyntaxKind.template_head
				} else {
					ast.SyntaxKind.template_middle
				}
				return s.state.token
			}
			s.state.pos = hit + 1
			continue
		}
		return s.scan_template_escaped(started_with_backtick, is_tagged, start, hit)
	}
	return .no_substitution_template_literal
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_template_escaped(started_with_backtick bool, is_tagged bool, start_pos int, first_hit int) ast.SyntaxKind {
	s.state.token_flags |= ast.tok_has_escape
	mut start := start_pos
	s.scratch_u8.clear()
	need := (first_hit - start) + 32
	if s.scratch_u8.cap < need {
		s.scratch_u8.ensure_cap(need)
	}
	append_buf_slice(mut s.scratch_u8, s.buf, start, first_hit)
	if s.buf[first_hit] == `\r` {
		s.scratch_u8 << `\n`
		if first_hit + 1 < s.end && s.buf[first_hit + 1] == `\n` {
			s.state.pos = first_hit + 2
		} else {
			s.state.pos = first_hit + 1
		}
	} else {
		s.state.pos = first_hit
		s.scan_escape_sequence(mut s.scratch_u8, is_template_tagged(is_tagged))
	}
	start = s.state.pos

	for {
		hit := mem.find_any_byte4_simd(s.buf, s.state.pos, `\``, `$`, `\\`, `\r`)
		if hit < 0 || hit >= s.end {
			append_buf_slice(mut s.scratch_u8, s.buf, start, s.end)
			s.state.token_value = s.scratch_u8.bytestr()
			s.state.pos = s.end
			s.state.token_flags |= ast.tok_unterminated
			s.err_at_cur(1160) // Unterminated template literal.
			s.state.token = if started_with_backtick {
				ast.SyntaxKind.no_substitution_template_literal
			} else {
				ast.SyntaxKind.template_tail
			}
			return s.state.token
		}
		c := s.buf[hit]
		if c == `\`` {
			append_buf_slice(mut s.scratch_u8, s.buf, start, hit)
			s.state.token_value = s.scratch_u8.bytestr()
			s.state.pos = hit + 1
			s.state.token = if started_with_backtick {
				ast.SyntaxKind.no_substitution_template_literal
			} else {
				ast.SyntaxKind.template_tail
			}
			return s.state.token
		}
		if c == `$` {
			if hit + 1 < s.end && s.buf[hit + 1] == `{` {
				append_buf_slice(mut s.scratch_u8, s.buf, start, hit)
				s.state.token_value = s.scratch_u8.bytestr()
				s.state.pos = hit + 2
				s.state.token = if started_with_backtick {
					ast.SyntaxKind.template_head
				} else {
					ast.SyntaxKind.template_middle
				}
				return s.state.token
			}
			s.state.pos = hit + 1
			continue
		}
		if c == `\r` {
			append_buf_slice(mut s.scratch_u8, s.buf, start, hit)
			s.scratch_u8 << `\n`
			if hit + 1 < s.end && s.buf[hit + 1] == `\n` {
				s.state.pos = hit + 2
			} else {
				s.state.pos = hit + 1
			}
			start = s.state.pos
			continue
		}
		// Backslash escape
		append_buf_slice(mut s.scratch_u8, s.buf, start, hit)
		s.state.pos = hit
		s.scan_escape_sequence(mut s.scratch_u8, is_template_tagged(is_tagged))
		start = s.state.pos
	}
	return .no_substitution_template_literal
}

@[inline]
fn is_template_tagged(is_tagged bool) bool {
	return is_tagged
}

// ── Numbers (Decimal, Hex, Binary, Octal, BigInt, Separators) ─────────────────

@[direct_array_access; noinline]
fn (mut s Scanner) scan_number() ast.SyntaxKind {
	start := s.state.pos
	first := s.buf[start]
	if first >= `1` && first <= `9` {
		mut p := start + 1
		for p < s.end && s.buf[p] >= `0` && s.buf[p] <= `9` {
			p++
		}
		if p >= s.end || (s.buf[p] != `.` && s.buf[p] != `_` && s.buf[p] != `e`
			&& s.buf[p] != `E` && s.buf[p] != `n`) {
			s.state.pos = p
			s.state.token = .numeric_literal
			return .numeric_literal
		}
		if s.buf[p] == `.` && p + 1 < s.end && s.buf[p + 1] >= `0` && s.buf[p + 1] <= `9` {
			mut q := p + 2
			for q < s.end && s.buf[q] >= `0` && s.buf[q] <= `9` {
				q++
			}
			if q >= s.end || (s.buf[q] != `_` && s.buf[q] != `e` && s.buf[q] != `E`
				&& s.buf[q] != `n`) {
				s.state.pos = q
				s.state.token = .numeric_literal
				return .numeric_literal
			}
		}
		return s.scan_number_slow(start, first)
	}
	if start + 1 >= s.end {
		s.state.pos = start + 1
		s.state.token = .numeric_literal
		return .numeric_literal
	}
	if first == `0` {
		next := s.buf[start + 1]
		if next != `x` && next != `X` && next != `b` && next != `B` && next != `o`
			&& next != `O` && (next < `0` || next > `9`) && next != `.` && next != `_`
			&& next != `e` && next != `E` && next != `n` {
			s.state.pos = start + 1
			s.state.token = .numeric_literal
			return .numeric_literal
		}
	}
	return s.scan_number_slow(start, first)
}

@[direct_array_access; noinline]
fn (mut s Scanner) scan_number_slow(start int, first u8) ast.SyntaxKind {
	if first == `0` && start + 1 < s.end {
		next := s.buf[start + 1]
		if next == `x` || next == `X` {
			s.state.pos += 2
			s.state.token_flags |= ast.tok_hex_specifier
			val_cnt := s.scan_digits_with_separators(16)
			if s.state.pos < s.end && s.buf[s.state.pos] == `n` {
				s.state.pos++
				s.state.token_value = s.text[start..s.state.pos]
				s.state.token = .big_int_literal
				return .big_int_literal
			}
			if val_cnt == 0 {
				s.err_at_cur(1125)
			}
			s.state.token_value = s.check_big_int_or_number_str(start, s.state.pos, 16)
			s.state.token = .numeric_literal
			return .numeric_literal
		}
		if next == `b` || next == `B` {
			s.state.pos += 2
			s.state.token_flags |= ast.tok_binary_specifier
			val_cnt := s.scan_digits_with_separators(2)
			if s.state.pos < s.end && s.buf[s.state.pos] == `n` {
				s.state.pos++
				s.state.token_value = s.text[start..s.state.pos]
				s.state.token = .big_int_literal
				return .big_int_literal
			}
			if val_cnt == 0 {
				s.err_at_cur(1126) // Binary digit expected.
			}
			s.state.token_value = s.check_big_int_or_number_str(start, s.state.pos, 2)
			s.state.token = .numeric_literal
			return .numeric_literal
		}
		if next == `o` || next == `O` {
			s.state.pos += 2
			s.state.token_flags |= ast.tok_octal_specifier
			val_cnt := s.scan_digits_with_separators(8)
			if s.state.pos < s.end && s.buf[s.state.pos] == `n` {
				s.state.pos++
				s.state.token_value = s.text[start..s.state.pos]
				s.state.token = .big_int_literal
				return .big_int_literal
			}
			if val_cnt == 0 {
				s.err_at_cur(1178) // Octal digit expected.
			}
			s.state.token_value = s.check_big_int_or_number_str(start, s.state.pos, 8)
			s.state.token = .numeric_literal
			return .numeric_literal
		}
		// Legacy octal or leading zero: 0777 or 0888
		if next >= `0` && next <= `7` {
			s.state.token_flags |= ast.tok_octal
			mut p := start + 1
			for p < s.end && s.buf[p] >= `0` && s.buf[p] <= `7` {
				p++
			}
			if p < s.end && (s.buf[p] == `8` || s.buf[p] == `9`) {
				s.state.token_flags &= ~ast.tok_octal
				s.state.token_flags |= ast.tok_contains_leading_zero
			} else {
				s.state.pos = p
				if s.state.pos < s.end && (s.buf[s.state.pos] == `.` || s.buf[s.state.pos] == `e`
					|| s.buf[s.state.pos] == `E`) {
					s.state.token_flags &= ~ast.tok_octal
					s.state.token_flags |= ast.tok_contains_leading_zero
				} else {
					raw := s.text[start..p]
					val := strconv.parse_int(raw, 8, 64) or { 0 }
					s.state.token_value = val.str()
					s.state.token = .numeric_literal
					return .numeric_literal
				}
			}
		} else if next == `8` || next == `9` {
			s.state.token_flags |= ast.tok_contains_leading_zero
		}
	}

	s.scan_digits_with_separators(10)
	mut is_float := false
	if s.state.pos < s.end && s.buf[s.state.pos] == `.` {
		is_float = true
		s.state.pos++
		s.scan_digits_with_separators(10)
	}
	if s.state.pos < s.end && (s.buf[s.state.pos] == `e` || s.buf[s.state.pos] == `E`) {
		is_float = true
		s.state.token_flags |= ast.tok_scientific
		s.state.pos++
		if s.state.pos < s.end && (s.buf[s.state.pos] == `+` || s.buf[s.state.pos] == `-`) {
			s.state.pos++
		}
		exp_digits := s.scan_digits_with_separators(10)
		if exp_digits == 0 {
			s.err_at_cur(1124) // Digit expected.
		}
	}
	if s.state.pos < s.end && s.buf[s.state.pos] == `n` {
		s.state.pos++
		if is_float || (s.state.token_flags & ast.tok_contains_leading_zero) != 0 {
			s.err(1353, start, s.state.pos - start)
		}
		s.state.token_value = s.text[start..s.state.pos]
		s.state.token = .big_int_literal
		return .big_int_literal
	}

	if _unlikely_((s.state.token_flags & (ast.tok_contains_separator | ast.tok_contains_leading_zero)) != 0) {
		raw_num := s.text[start..s.state.pos]
		clean := raw_num.replace('_', '')
		s.state.token_value = clean
	}
	s.state.token = .numeric_literal
	return .numeric_literal
}

fn (s &Scanner) check_big_int_or_number_str(start int, end_pos int, radix int) string {
	raw := s.text[start..end_pos]
	if raw.len <= 2 {
		return '0'
	}
	clean := if (s.state.token_flags & ast.tok_contains_separator) != 0 {
		raw[2..].replace('_', '')
	} else {
		raw[2..]
	}
	if clean.len == 0 {
		return '0'
	}
	if radix == 16 {
		return js_number_to_string(parse_hex_number_string('0x' + clean))
	}
	return js_number_to_string(parse_binary_or_octal_string('0x' + clean, radix))
}

@[direct_array_access]
fn (mut s Scanner) scan_digits_with_separators(radix int) int {
	mut prev_was_sep := false
	mut count := 0
	for s.state.pos < s.end {
		c := s.buf[s.state.pos]
		if c == `_` {
			s.state.token_flags |= ast.tok_contains_separator
			if count == 0 {
				s.state.token_flags |= ast.tok_contains_invalid_separator
				s.err(6189, s.state.pos, 1) // Numeric separators are not allowed here.
			} else if prev_was_sep {
				s.state.token_flags |= ast.tok_contains_invalid_separator
				s.err(6188, s.state.pos, 1) // Multiple consecutive numeric separators are not permitted.
			}
			prev_was_sep = true
			s.state.pos++
			continue
		}
		valid := match radix {
			2 { c == `0` || c == `1` }
			8 { c >= `0` && c <= `7` }
			10 { c >= `0` && c <= `9` }
			16 { hex_digit_val(c) >= 0 }
			else { false }
		}
		if !valid {
			break
		}
		prev_was_sep = false
		count++
		s.state.pos++
	}
	if prev_was_sep {
		s.state.token_flags |= ast.tok_contains_invalid_separator
		s.err(6189, s.state.pos - 1, 1)
	}
	return count
}

// ── Rescanning (Greater, Slash/RegExp, Template, JSX, Hash, Asterisk, Question) ──

// re_scan_greater_token splits compound `>` tokens (>>, >>>, >=, etc.) into a single `>`.
@[direct_array_access]
pub fn (mut s Scanner) re_scan_greater_token() ast.SyntaxKind {
	if s.state.token == .greater_than_token {
		return .greater_than_token
	}
	match s.state.token {
		.greater_than_greater_than_token {
			s.state.pos = s.state.token_start + 1
			s.state.token = .greater_than_token
		}
		.greater_than_greater_than_greater_than_token {
			s.state.pos = s.state.token_start + 1
			s.state.token = .greater_than_token
		}
		.greater_than_equals_token {
			s.state.pos = s.state.token_start + 1
			s.state.token = .greater_than_token
		}
		.greater_than_greater_than_equals_token {
			s.state.pos = s.state.token_start + 1
			s.state.token = .greater_than_token
		}
		.greater_than_greater_than_greater_than_equals_token {
			s.state.pos = s.state.token_start + 1
			s.state.token = .greater_than_token
		}
		else {}
	}
	return s.state.token
}

// re_scan_asterisk_equals_token splits `*=` into `*` followed by `=`.
pub fn (mut s Scanner) re_scan_asterisk_equals_token() ast.SyntaxKind {
	s.state.pos = s.state.token_start + 1
	s.state.token = .asterisk_token
	return .asterisk_token
}

// re_scan_less_than_token splits `</` or `<<` into `<`.
pub fn (mut s Scanner) re_scan_less_than_token() ast.SyntaxKind {
	if s.state.token == .less_than_slash_token || s.state.token == .less_than_less_than_token {
		s.state.pos = s.state.token_start + 1
		s.state.token = .less_than_token
	}
	return s.state.token
}

// re_scan_hash_token splits a private identifier `#x` into `#`.
pub fn (mut s Scanner) re_scan_hash_token() ast.SyntaxKind {
	if s.state.token == .private_identifier {
		s.state.pos = s.state.token_start + 1
		s.state.token = .hash_token
	}
	return s.state.token
}

// re_scan_question_token splits `??` into `?`.
pub fn (mut s Scanner) re_scan_question_token() ast.SyntaxKind {
	if s.state.token == .question_question_token {
		s.state.pos = s.state.token_start + 1
		s.state.token = .question_token
	}
	return s.state.token
}

// re_scan_template_token rescans a closing brace token as a template middle or template tail literal.
@[direct_array_access]
pub fn (mut s Scanner) re_scan_template_token(is_tagged bool) ast.SyntaxKind {
	s.state.pos = s.state.token_start
	s.state.token_flags &= ~(ast.tok_has_escape | ast.tok_contains_invalid_escape | ast.tok_hex_escape | ast.tok_unicode_escape | ast.tok_extended_unicode_escape | ast.tok_unterminated)
	return s.scan_template_and_set_token_value(is_tagged)
}

// re_scan_slash_token rescans `/` or `/=` as a regular expression literal.
@[direct_array_access]
pub fn (mut s Scanner) re_scan_slash_token(report_errors bool) ast.SyntaxKind {
	if s.state.token != .slash_token && s.state.token != .slash_equals_token {
		return s.state.token
	}
	start := s.state.token_start
	mut p := start + 1
	mut in_escape := false
	mut in_char_class := false

	for p < s.end {
		c := s.buf[p]
		if c == `\n` || c == `\r` {
			break
		}
		if !s.is_ascii_src && c == 0xe2 && p + 2 < s.end && s.buf[p + 1] == 0x80
			&& (s.buf[p + 2] == 0xa8 || s.buf[p + 2] == 0xa9) {
			break
		}
		if in_escape {
			in_escape = false
			p++
			continue
		}
		if c == `\\` {
			in_escape = true
			p++
			continue
		}
		if c == `[` {
			in_char_class = true
			p++
			continue
		}
		if c == `]` {
			in_char_class = false
			p++
			continue
		}
		if c == `/` && !in_char_class {
			p++
			break
		}
		p++
	}

	if p == start + 1 || s.buf[p - 1] != `/` || in_char_class || in_escape {
		s.state.pos = p
		s.state.token_flags |= ast.tok_unterminated
		if report_errors {
			s.err_at_cur(1161) // Unterminated regular expression literal.
		}
		s.state.token_value = s.text[start..p]
		s.state.token = .regular_expression_literal
		return .regular_expression_literal
	}

	// Scan regex flags
	for p < s.end {
		b := s.buf[p]
		if b < 0x80 && ident_part_ascii[b] != 0 {
			p++
		} else {
			break
		}
	}
	s.state.pos = p
	s.state.token = .regular_expression_literal
	return .regular_expression_literal
}

// ── JSX Scanning & Rescanning ─────────────────────────────────────────────────

// scan_jsx_identifier rescans an identifier in JSX context to include `-` parts.
@[direct_array_access]
pub fn (mut s Scanner) scan_jsx_identifier() ast.SyntaxKind {
	if s.state.token == .identifier || ast.is_keyword_kind(s.state.token) {
		mut p := s.state.pos
		for p < s.end {
			b := s.buf[p]
			if b == `-` || ident_part_ascii[b] != 0 {
				p++
			} else if !s.is_ascii_src && b >= 0x80 {
				cp, sz := diag.decode_utf8_at(s.text, p)
				if sz > 0 && is_identifier_part(cp, .jsx) {
					p += sz
				} else {
					break
				}
			} else {
				break
			}
		}
		if p > s.state.pos {
			old_pos := s.state.pos
			s.state.pos = p
			mut a := s.atoms
			s.state.token_atom = a.intern_ptr(unsafe { &u8(s.buf.data) + s.state.token_start },
				p - s.state.token_start)
			if _unlikely_(s.state.token_value.len != 0) {
				s.state.token_value += s.text[old_pos..p]
			}
			s.state.token = .identifier
		}
	}
	return s.state.token
}

// scan_jsx_attribute_value scans a JSX attribute string value or falls back to normal scan.
pub fn (mut s Scanner) scan_jsx_attribute_value() ast.SyntaxKind {
	s.state.full_start_pos = s.state.pos
	s.state.token_start = s.state.pos
	if s.state.pos >= s.end {
		s.state.token = .end_of_file
		return .end_of_file
	}
	b := s.buf[s.state.pos]
	if b == `"` || b == `'` {
		s.scan_string(true)
		s.state.token = .string_literal
		return .string_literal
	}
	return s.scan()
}

// re_scan_jsx_attribute_value rewinds to token_start and scans a JSX attribute value.
pub fn (mut s Scanner) re_scan_jsx_attribute_value() ast.SyntaxKind {
	s.state.pos = s.state.token_start
	return s.scan_jsx_attribute_value()
}

// scan_jsx_token scans JSX child text, `{`, `<`, or `</`.
@[direct_array_access]
pub fn (mut s Scanner) scan_jsx_token(allow_multiline_jsx_text bool) ast.SyntaxKind {
	s.state.full_start_pos = s.state.pos
	s.state.token_start = s.state.pos
	s.state.token_flags = ast.tok_none
	s.state.token_value = ''
	s.state.token_atom = mem.empty_atom_id

	if s.state.pos >= s.end {
		s.state.token = .end_of_file
		return .end_of_file
	}
	b := s.buf[s.state.pos]
	if b == `<` {
		if s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] == `/` {
			s.state.pos += 2
			s.state.token = .less_than_slash_token
			return .less_than_slash_token
		}
		s.state.pos++
		s.state.token = .less_than_token
		return .less_than_token
	}
	if b == `{` {
		s.state.pos++
		s.state.token = .open_brace_token
		return .open_brace_token
	}

	// Scan JSX text until '<', '{', '>', or '}' (or line break if !allow_multiline)
	mut all_ws := b == ` ` || b == `\t` || b == `\r` || b == `\n`
	start := s.state.pos
	for s.state.pos < s.end {
		if s.end - s.state.pos >= 16 {
			s_lt_gt_mask := mem.splat_u8x16_fast(0x02)
			s_gt := mem.splat_u8x16_fast(`>`)
			s_lb := mem.splat_u8x16_fast(`{`)
			s_rb := mem.splat_u8x16_fast(`}`)
			s_lf := mem.splat_u8x16_fast(`\n`)
			s_cr := mem.splat_u8x16_fast(`\r`)
			s_sp := mem.splat_u8x16_fast(` `)
			s_tb := mem.splat_u8x16_fast(`\t`)
			for s.end - s.state.pos >= 16 {
				v := mem.load_u8x16(s.buf, s.state.pos)
				angles := v.or(s_lt_gt_mask).eq(s_gt)
				braces := v.eq(s_lb).or(v.eq(s_rb))
				lines := v.eq(s_lf).or(v.eq(s_cr))
				special := angles.or(braces).or(lines).bitmask()
				run := bits.trailing_zeros_16(special)
				if all_ws {
					ws := v.eq(s_sp).or(v.eq(s_tb))
					// Bytes after a delimiter belong to the next token.
					all_ws = bits.trailing_zeros_16(ws.not().bitmask()) >= run
				}
				s.state.pos += run
				if special != 0 {
					break
				}
			}
			if s.state.pos >= s.end {
				break
			}
		}
		c := s.buf[s.state.pos]
		if c == `<` || c == `{` {
			break
		}
		if c == `>` || c == `}` {
			s.err(if c == `>` { u32(1382) } else { u32(1381) }, s.state.pos, 1)
		}
		if c == `\n` || c == `\r` {
			if !allow_multiline_jsx_text && !all_ws {
				break
			}
			s.state.token_flags |= ast.tok_preceding_line_break
		} else if c != ` ` && c != `\t` {
			all_ws = false
		}
		s.state.pos++
	}
	s.state.token_value = s.text[start..s.state.pos]
	s.state.token = if all_ws {
		ast.SyntaxKind.jsx_text_all_white_spaces
	} else {
		ast.SyntaxKind.jsx_text
	}
	return s.state.token
}

// re_scan_jsx_token rewinds to token_start and rescans a JSX child token.
pub fn (mut s Scanner) re_scan_jsx_token(allow_multiline_jsx_text bool) ast.SyntaxKind {
	s.state.pos = s.state.token_start
	return s.scan_jsx_token(allow_multiline_jsx_text)
}

// ── JSDoc Token Scanning ──────────────────────────────────────────────────────

// scan_jsdoc_token scans tokens inside a JSDoc comment window.
@[direct_array_access]
pub fn (mut s Scanner) scan_jsdoc_token() ast.SyntaxKind {
	s.state.full_start_pos = s.state.pos
	s.state.token_flags = ast.tok_none
	s.state.token_value = ''
	s.state.token_atom = mem.empty_atom_id

	for {
		s.state.token_start = s.state.pos
		if s.state.pos >= s.end {
			s.state.token = .end_of_file
			return .end_of_file
		}
		b := s.buf[s.state.pos]
		match b {
			`\t`, ` `, `\v`, `\f` {
				s.state.pos++
				continue
			}
			`\n`, `\r` {
				s.state.token_flags |= ast.tok_preceding_line_break
				if b == `\r` && s.state.pos + 1 < s.end && s.buf[s.state.pos + 1] == `\n` {
					s.state.pos += 2
				} else {
					s.state.pos++
				}
				s.state.token = .new_line_trivia
				return .new_line_trivia
			}
			`@` {
				s.state.pos++
				s.state.token = .at_token
				return .at_token
			}
			`*` {
				s.state.pos++
				s.state.token = .asterisk_token
				return .asterisk_token
			}
			`{` {
				s.state.pos++
				s.state.token = .open_brace_token
				return .open_brace_token
			}
			`}` {
				s.state.pos++
				s.state.token = .close_brace_token
				return .close_brace_token
			}
			`[` {
				s.state.pos++
				s.state.token = .open_bracket_token
				return .open_bracket_token
			}
			`]` {
				s.state.pos++
				s.state.token = .close_bracket_token
				return .close_bracket_token
			}
			`<` {
				s.state.pos++
				s.state.token = .less_than_token
				return .less_than_token
			}
			`>` {
				s.state.pos++
				s.state.token = .greater_than_token
				return .greater_than_token
			}
			`=` {
				s.state.pos++
				s.state.token = .equals_token
				return .equals_token
			}
			`|` {
				s.state.pos++
				s.state.token = .bar_token
				return .bar_token
			}
			`?` {
				s.state.pos++
				s.state.token = .question_token
				return .question_token
			}
			`!` {
				s.state.pos++
				s.state.token = .exclamation_token
				return .exclamation_token
			}
			`:` {
				s.state.pos++
				s.state.token = .colon_token
				return .colon_token
			}
			`,` {
				s.state.pos++
				s.state.token = .comma_token
				return .comma_token
			}
			`.` {
				if s.state.pos + 2 < s.end && s.buf[s.state.pos + 1] == `.`
					&& s.buf[s.state.pos + 2] == `.` {
					s.state.pos += 3
					s.state.token = .dot_dot_dot_token
					return .dot_dot_dot_token
				}
				s.state.pos++
				s.state.token = .dot_token
				return .dot_token
			}
			`#` {
				s.state.pos++
				s.state.token = .hash_token
				return .hash_token
			}
			`\`` {
				s.state.pos++
				s.state.token = .backtick_token
				return .backtick_token
			}
			else {
				if b < 0x80 && ident_start_ascii[b] != 0 {
					return s.scan_ascii_identifier()
				}
				s.state.pos++
				s.state.token = .jsdoc_comment_text_token
				s.state.token_value = s.text[s.state.token_start..s.state.pos]
				return .jsdoc_comment_text_token
			}
		}
	}
	return .end_of_file
}

// ── Leading / Trailing Comment Range Extraction ───────────────────────────────

pub struct CommentRange {
pub:
	pos                   i32
	end                   i32
	kind                  ast.SyntaxKind
	has_trailing_new_line bool
}

// get_leading_comment_ranges collects leading single-line and multi-line comment ranges starting at pos.
@[direct_array_access]
pub fn get_leading_comment_ranges(text string, pos int) []CommentRange {
	mut ranges := []CommentRange{}
	collect_leading_comment_ranges(text, pos, mut ranges)
	return ranges
}

// collect_leading_comment_ranges appends leading single-line and multi-line comment ranges starting at pos into out.
@[direct_array_access]
pub fn collect_leading_comment_ranges(text string, pos int, mut out []CommentRange) {
	out.clear()
	mut p := pos
	n := text.len
	buf := unsafe { text.str.vbytes(text.len) }
	for p < n {
		b := buf[p]
		if b == ` ` || b == `\t` || b == `\v` || b == `\f` || b == `\n` || b == `\r` {
			p++
			continue
		}
		if b == `/` && p + 1 < n {
			next := buf[p + 1]
			if next == `/` {
				cstart := p
				nl := find_newline_range(buf, p + 2, n)
				cend := if nl < 0 { n } else { nl }
				has_nl := nl >= 0
				out << CommentRange{
					pos:                   i32(cstart)
					end:                   i32(cend)
					kind:                  .single_line_comment_trivia
					has_trailing_new_line: has_nl
				}
				p = cend
				continue
			}
			if next == `*` {
				cstart := p
				mut q := p + 2
				mut cend := n
				for q < n {
					hit := mem.find_byte_simd(buf, q, `*`)
					if hit < 0 {
						break
					}
					if hit + 1 < n && buf[hit + 1] == `/` {
						cend = hit + 2
						break
					}
					q = hit + 1
				}
				mut has_nl := false
				mut k := cend
				for k < n && (buf[k] == ` ` || buf[k] == `\t`) {
					k++
				}
				if k < n && (buf[k] == `\n` || buf[k] == `\r`) {
					has_nl = true
				}
				out << CommentRange{
					pos:                   i32(cstart)
					end:                   i32(cend)
					kind:                  .multi_line_comment_trivia
					has_trailing_new_line: has_nl
				}
				p = cend
				continue
			}
		}
		break
	}
}
