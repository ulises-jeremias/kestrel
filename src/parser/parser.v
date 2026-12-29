module parser

import ast
import diag
import mem
import scanner

pub const max_parse_depth = 3072

pub enum ParsingContext as int {
	source_elements             = 0
	block_statements            = 1
	switch_clauses              = 2
	switch_clause_statements    = 3
	type_members                = 4
	class_members               = 5
	enum_members                = 6
	heritage_clause_element     = 7
	variable_declarations       = 8
	object_binding_elements     = 9
	array_binding_elements      = 10
	argument_expressions        = 11
	object_literal_members      = 12
	jsx_attributes              = 13
	jsx_children                = 14
	array_literal_members       = 15
	parameters                  = 16
	jsdoc_parameters            = 17
	rest_properties             = 18
	type_parameters             = 19
	type_arguments              = 20
	tuple_element_types         = 21
	heritage_clauses            = 22
	import_or_export_specifiers = 23
	import_attributes           = 24
	jsdoc_comment               = 25
	count                       = 26
}

struct ParserSnapshot {
	scanner_state            scanner.ScannerMark
	token                    ast.SyntaxKind
	context_flags            ast.NodeFlags
	parsing_contexts         u32
	diag_len                 int
	js_diag_len              int
	jsdoc_diag_len           int
	imports_len              int
	has_parse_error          bool
	identifier_count         int
	has_arguments_identifier bool
}

pub struct Parser {
pub mut:
	sc                        scanner.Scanner
	tree                      &ast.AstTree = unsafe { nil }
	factory                   ast.NodeFactory
	opts                      ast.SourceFileParseOptions
	source_text               string
	script_kind               ast.ScriptKind
	language_variant          ast.LanguageVariant
	diagnostics               []diag.Diagnostic
	js_diagnostics            []diag.Diagnostic
	jsdoc_diagnostics         []diag.Diagnostic
	token                     ast.SyntaxKind
	source_flags              ast.NodeFlags
	context_flags             ast.NodeFlags
	parsing_contexts          u32
	statement_has_await_ident bool
	has_deprecated_tag        bool
	has_parse_error           bool
	identifier_count          int
	imports                   []mem.NodeId
	module_augmentations      []mem.NodeId
	ambient_module_names      []string
	jsdoc_cache               map[u32][]mem.NodeId
	has_decorated_parameter   bool
	has_enum_declaration      bool
	export_statements         int
	has_arguments_identifier  bool
	arguments_atom            mem.AtomId = mem.empty_atom_id
	not_parenthesized_arrow   PosSet
	not_type_arguments        PosSet
	list_scratch              []mem.NodeId
	jsdoc_ranges_scratch      []scanner.CommentRange
	jsdoc_text_buf            []u8
	jsdoc_trail_buf           []u8
	parse_depth               int
	speculative_depth         int
	cancel_token              &mem.CancelToken = unsafe { nil }
	cancelled                 bool
}

const pos_set_inline_cap = 12

struct PosSet {
mut:
	inline_items [12]u32
	inline_len   int
	slots        []u32
	count        int
	cap_mask     u32
}

@[direct_array_access; inline]
fn (s &PosSet) contains(pos int) bool {
	key := u32(pos) + 1
	if s.slots.len == 0 {
		for i in 0 .. s.inline_len {
			if s.inline_items[i] == key {
				return true
			}
		}
		return false
	}
	mask := s.cap_mask
	mut idx := int(((key * u32(2654435761)) ^ (key >> 16)) & mask)
	for {
		cur := s.slots[idx]
		if cur == key {
			return true
		}
		if cur == 0 {
			return false
		}
		idx = (idx + 1) & int(mask)
	}
	return false
}

@[direct_array_access]
fn (mut s PosSet) insert(pos int) {
	key := u32(pos) + 1
	if s.slots.len == 0 {
		for i in 0 .. s.inline_len {
			if s.inline_items[i] == key {
				return
			}
		}
		if s.inline_len < pos_set_inline_cap {
			s.inline_items[s.inline_len] = key
			s.inline_len++
			return
		}
		s.slots = []u32{len: 32}
		s.cap_mask = 31
		for i in 0 .. s.inline_len {
			k := s.inline_items[i]
			mut idx := int(((k * u32(2654435761)) ^ (k >> 16)) & s.cap_mask)
			for s.slots[idx] != 0 {
				idx = (idx + 1) & int(s.cap_mask)
			}
			s.slots[idx] = k
		}
		s.count = s.inline_len
	} else if (s.count + 1) * 4 >= s.slots.len * 3 {
		unsafe {
			mut old := s.slots
			new_cap := old.len * 2
			s.slots = []u32{len: new_cap}
			s.cap_mask = u32(new_cap - 1)
			for k in old {
				if k != 0 {
					mut idx := int(((k * u32(2654435761)) ^ (k >> 16)) & s.cap_mask)
					for s.slots[idx] != 0 {
						idx = (idx + 1) & int(s.cap_mask)
					}
					s.slots[idx] = k
				}
			}
			if old.cap > 0 {
				old.free()
			}
		}
	}
	mut idx := int(((key * u32(2654435761)) ^ (key >> 16)) & s.cap_mask)
	for {
		cur := s.slots[idx]
		if cur == key {
			return
		}
		if cur == 0 {
			s.slots[idx] = key
			s.count++
			return
		}
		idx = (idx + 1) & int(s.cap_mask)
	}
}

@[direct_array_access; inline]
fn find_byte_range(buf []u8, start int, end_pos int, target u8) int {
	if start < 0 || start >= end_pos {
		return -1
	}
	lim := if end_pos > buf.len { buf.len } else { end_pos }
	mut i := start
	splat := mem.splat_byte(target)
	for i + 8 <= lim {
		w := mem.load_u64_le(buf, i)
		if mem.has_byte(w, splat) {
			for k in 0 .. 8 {
				if buf[i + k] == target {
					return i + k
				}
			}
		}
		i += 8
	}
	for i < lim {
		if buf[i] == target {
			return i
		}
		i++
	}
	return -1
}

@[direct_array_access; inline]
fn find_newline_range(buf []u8, start int, end_pos int) int {
	if start < 0 || start >= end_pos {
		return -1
	}
	lim := if end_pos > buf.len { buf.len } else { end_pos }
	mut i := start
	splat_lf := mem.splat_byte(`\n`)
	splat_cr := mem.splat_byte(`\r`)
	splat_e2 := mem.splat_byte(0xe2)
	for i + 8 <= lim {
		w := mem.load_u64_le(buf, i)
		if mem.has_byte(w, splat_lf) || mem.has_byte(w, splat_cr) || mem.has_byte(w, splat_e2) {
			for k in 0 .. 8 {
				c := buf[i + k]
				if c == `\n` || c == `\r` {
					return i + k
				}
				if c == 0xe2 && i + k + 2 < lim && buf[i + k + 1] == 0x80
					&& (buf[i + k + 2] == 0xa8 || buf[i + k + 2] == 0xa9) {
					return i + k
				}
			}
		}
		i += 8
	}
	for i < lim {
		c := buf[i]
		if c == `\n` || c == `\r` {
			return i
		}
		if c == 0xe2 && i + 2 < lim && buf[i + 1] == 0x80
			&& (buf[i + 2] == 0xa8 || buf[i + 2] == 0xa9) {
			return i
		}
		i++
	}
	return -1
}

@[direct_array_access; inline]
fn (p &Parser) has_line_break_between(start i32, end i32) bool {
	if start >= end || int(start) < 0 {
		return false
	}
	lim := if int(end) > p.sc.end { p.sc.end } else { int(end) }
	return find_newline_range(p.sc.buf, int(start), lim) >= 0
}

@[inline]
fn (mut p Parser) peek_token() ast.SyntaxKind {
	m := p.sc.mark()
	nt := p.sc.scan()
	p.sc.rewind(m)
	return nt
}

@[inline]
fn (mut p Parser) peek_token_lb() (ast.SyntaxKind, bool) {
	m := p.sc.mark()
	nt := p.sc.scan()
	lb := p.sc.has_preceding_line_break()
	p.sc.rewind(m)
	return nt, lb
}

// parse_source_file parses source_text into an immutable SourceFileData.
pub fn parse_source_file(opts ast.SourceFileParseOptions, source_text string, script_kind ast.ScriptKind) ast.SourceFileData {
	return parse_source_file_with(opts, source_text, script_kind, unsafe { nil }, unsafe { nil })
}

// parse_json_source_file parses JSON source_text into a SourceFileData with JSON diagnostics.
pub fn parse_json_source_file(opts ast.SourceFileParseOptions, source_text string) ast.SourceFileData {
	return parse_source_file_with(opts, source_text, .json, unsafe { nil }, unsafe { nil })
}

// parse_source_file_with parses source_text using an optional shared AtomTable and cooperative CancelToken.
pub fn parse_source_file_with(opts ast.SourceFileParseOptions, source_text string, script_kind ast.ScriptKind, atoms &mem.AtomTable, cancel &mem.CancelToken) ast.SourceFileData {
	mut sf := ast.SourceFileData{}
	parse_source_file_into(mut sf, opts, source_text, script_kind, atoms, cancel)
	return sf
}

// parse_source_file_into parses source_text directly into caller-owned `out` without copying SourceFileData by value.
pub fn parse_source_file_into(mut out ast.SourceFileData, opts ast.SourceFileParseOptions, source_text string, script_kind ast.ScriptKind, atoms &mem.AtomTable, cancel &mem.CancelToken) {
	owns := isnil(atoms)
	eff_atoms := if owns { mem.new_atom_table() } else { atoms }
	mut nc := if owns { mem.new_name_cache() } else { scanner.acquire_name_cache(eff_atoms) }
	parse_source_file_into_with_cache(mut out, opts, source_text, script_kind, eff_atoms, mut
		nc, cancel)
	if owns {
		nc.free()
	} else {
		scanner.release_name_cache(mut nc, eff_atoms)
	}
}

// parse_source_file_into_with_cache parses source_text using a caller-owned reusable NameCache.
pub fn parse_source_file_into_with_cache(mut out ast.SourceFileData, opts ast.SourceFileParseOptions, source_text string, script_kind ast.ScriptKind, atoms &mem.AtomTable, mut nc mem.NameCache, cancel &mem.CancelToken) {
	parse_source_file_into_with_cache_ex(mut out, opts, source_text, script_kind, atoms, mut
		nc, cancel, true)
}

// parse_source_file_into_with_cache_ex parses source_text using a caller-owned NameCache,
// optionally skipping post-parse `freeze()` when the caller immediately drops the AST slabs.
pub fn parse_source_file_into_with_cache_ex(mut out ast.SourceFileData, opts ast.SourceFileParseOptions, source_text string, script_kind ast.ScriptKind, atoms &mem.AtomTable, mut nc mem.NameCache, cancel &mem.CancelToken, freeze_tree bool) {
	eff_atoms := if isnil(atoms) { mem.new_atom_table() } else { atoms }
	variant := if script_kind == .js || script_kind == .jsx || script_kind == .tsx
		|| script_kind == .json {
		ast.LanguageVariant.jsx
	} else {
		ast.LanguageVariant.standard
	}
	is_decl_file := script_kind == .ts && is_declaration_file_name(opts.file_name)
	est_words := if source_text.len > 256 {
		source_text.len >> 1
	} else {
		256
	}
	est_lists := if is_decl_file {
		if source_text.len > 1536 { source_text.len / 96 } else { 16 }
	} else if source_text.len > 768 {
		source_text.len / 40
	} else {
		16
	}
	est_list_nodes := if is_decl_file {
		if source_text.len > 1536 { source_text.len / 48 } else { 32 }
	} else if source_text.len > 768 {
		source_text.len / 24
	} else {
		32
	}
	est_texts := if source_text.len > 2048 { 16 } else { 4 }
	ast.init_ast_tree_sized_into(mut out.tree, est_words, est_lists, est_list_nodes,
		est_texts, eff_atoms)
	mut eff_atoms_mut := unsafe { eff_atoms }
	arg_atom := if eff_atoms.is_preseeded() {
		mem.well_known_arguments_atom_id
	} else {
		eff_atoms_mut.get('arguments') or { mem.empty_atom_id }
	}
	mut p := Parser{
		tree:             unsafe { &out.tree }
		factory:          ast.new_node_factory(unsafe { &out.tree }, true)
		opts:             opts
		source_text:      source_text
		script_kind:      script_kind
		language_variant: variant
		jsdoc_cache:      ast.empty_jsdoc_cache
		arguments_atom:   arg_atom
		list_scratch:     []mem.NodeId{}
		cancel_token:     unsafe { cancel }
	}
	scanner.init_scanner_into_with_cache(mut p.sc, source_text, variant, .es_next, eff_atoms,
		nc)
	p.initialize_source_flags()

	// Forward scanner errors into parser diagnostics
	p.next_token()

	if script_kind == .json {
		p.parse_json_text_into(mut out)
	} else {
		p.parse_source_file_worker_into(mut out)
	}
	p.sc.free()
	nc = p.sc.name_cache
	if p.list_scratch.cap > 0 {
		mem.free_unmanaged_array(mut p.list_scratch)
	}
	unsafe {
		if p.jsdoc_ranges_scratch.cap > 0 {
			p.jsdoc_ranges_scratch.free()
		}
		if p.jsdoc_text_buf.cap > 0 {
			p.jsdoc_text_buf.free()
		}
		if p.jsdoc_trail_buf.cap > 0 {
			p.jsdoc_trail_buf.free()
		}
		if p.not_parenthesized_arrow.slots.cap > 0 {
			p.not_parenthesized_arrow.slots.free()
		}
		if p.not_type_arguments.slots.cap > 0 {
			p.not_type_arguments.slots.free()
		}
	}
	if freeze_tree {
		if out.line_starts.cap > out.line_starts.len + 64 {
			mut trimmed := []i32{len: out.line_starts.len}
			unsafe {
				mut old_ls := out.line_starts
				C.memcpy(trimmed.data, old_ls.data, uint(old_ls.len) * sizeof(i32))
				old_ls.free()
			}
			out.line_starts = trimmed
			out.line_map = diag.LineMap{
				line_starts: trimmed
				is_ascii:    out.line_map.is_ascii
			}
		}
		out.freeze()
	}
}

@[direct_array_access; inline]
fn (mut p Parser) push_scratch(id mem.NodeId) {
	if p.list_scratch.len >= p.list_scratch.cap {
		mem.grow_unmanaged_array_raw(mut p.list_scratch, p.list_scratch.len + 1)
	}
	unsafe {
		(&mem.NodeId(p.list_scratch.data))[p.list_scratch.len] = id
		p.list_scratch.len++
	}
}

@[inline]
fn (mut p Parser) trim_scratch(n int) {
	unsafe {
		p.list_scratch.len = n
	}
}

@[inline]
fn (mut p Parser) push_import(id mem.NodeId) {
	if p.imports.cap == 0 {
		p.imports = []mem.NodeId{cap: 16}
	}
	p.imports << id
}

@[inline]
fn (mut p Parser) set_jsdoc_cache(node mem.NodeId, nodes []mem.NodeId) {
	if p.jsdoc_cache.len == 0 {
		p.jsdoc_cache = map[u32][]mem.NodeId{}
	}
	p.jsdoc_cache[u32(node)] = nodes
}

fn (mut p Parser) initialize_source_flags() {
	mut sf_flags := ast.nf_none
	if p.script_kind == .js || p.script_kind == .jsx {
		sf_flags |= ast.nf_java_script_file
	}
	if p.script_kind == .json {
		sf_flags |= ast.nf_json_file
	}
	if is_declaration_file_name(p.opts.file_name) {
		sf_flags |= ast.nf_ambient
	}
	p.source_flags = sf_flags
	p.context_flags = sf_flags
}

@[direct_array_access; inline]
fn ends_with_ascii_ci(s string, suffix string) bool {
	if s.len < suffix.len {
		return false
	}
	off := s.len - suffix.len
	for i in 0 .. suffix.len {
		mut c := s[off + i]
		if c >= `A` && c <= `Z` {
			c += 32
		}
		if c != suffix[i] {
			return false
		}
	}
	return true
}

fn is_declaration_file_name(name string) bool {
	return ends_with_ascii_ci(name, '.d.ts') || ends_with_ascii_ci(name, '.d.mts')
		|| ends_with_ascii_ci(name, '.d.cts')
}

@[inline]
fn (p &Parser) is_js() bool {
	return p.script_kind == .js || p.script_kind == .jsx
}

@[inline]
fn (p &Parser) is_declaration_file() bool {
	return (p.source_flags & ast.nf_ambient) != 0 && p.script_kind != .json
}

@[inline]
fn (p &Parser) in_context(flags ast.NodeFlags) bool {
	return (p.context_flags & flags) != 0
}

@[inline]
fn (mut p Parser) set_context_flag(val bool, flag ast.NodeFlags) ast.NodeFlags {
	saved := p.context_flags
	if val {
		p.context_flags |= flag
	} else {
		p.context_flags &= ~flag
	}
	return saved
}

@[inline]
fn (mut p Parser) set_parsing_context(ctx ParsingContext, on bool) {
	mask := u32(1) << u32(ctx)
	if on {
		p.parsing_contexts |= mask
	} else {
		p.parsing_contexts &= ~mask
	}
}

@[inline]
fn (p &Parser) in_parsing_context(ctx ParsingContext) bool {
	return (p.parsing_contexts & (u32(1) << u32(ctx))) != 0
}

@[noinline]
fn (mut p Parser) handle_depth_or_cancel() bool {
	if !isnil(p.cancel_token) && p.cancel_token.is_cancelled() {
		p.cancelled = true
		return false
	}
	if p.parse_depth >= max_parse_depth {
		p.parse_error_at_current_token(2859, 'Maximum parse recursion depth exceeded')
		return false
	}
	p.parse_depth++
	return true
}

@[inline]
fn (mut p Parser) enter_depth() bool {
	if _unlikely_(p.parse_depth >= max_parse_depth
		|| ((p.parse_depth & 63) == 0 && !isnil(p.cancel_token)
			&& p.cancel_token.is_cancelled())) {
		return p.handle_depth_or_cancel()
	}
	p.parse_depth++
	return true
}

@[inline]
fn (mut p Parser) exit_depth() {
	if p.parse_depth > 0 {
		p.parse_depth--
	}
}

// ── Snapshot / Lookahead / Speculation ────────────────────────────────────────

fn (mut p Parser) save_snapshot() ParserSnapshot {
	return ParserSnapshot{
		scanner_state:            p.sc.mark()
		token:                    p.token
		context_flags:            p.context_flags
		parsing_contexts:         p.parsing_contexts
		diag_len:                 p.diagnostics.len
		js_diag_len:              p.js_diagnostics.len
		jsdoc_diag_len:           p.jsdoc_diagnostics.len
		imports_len:              p.imports.len
		has_parse_error:          p.has_parse_error
		identifier_count:         p.identifier_count
		has_arguments_identifier: p.has_arguments_identifier
	}
}

fn (mut p Parser) restore_snapshot(snap ParserSnapshot) {
	p.restore_jsdoc_snapshot(snap)
	if p.imports.len > snap.imports_len {
		p.imports.trim(snap.imports_len)
	}
}

fn (mut p Parser) restore_jsdoc_snapshot(snap ParserSnapshot) {
	p.sc.rewind(snap.scanner_state)
	p.token = snap.token
	p.context_flags = snap.context_flags
	p.parsing_contexts = snap.parsing_contexts
	if p.diagnostics.len > snap.diag_len {
		p.diagnostics.trim(snap.diag_len)
	}
	if p.js_diagnostics.len > snap.js_diag_len {
		p.js_diagnostics.trim(snap.js_diag_len)
	}
	if p.jsdoc_diagnostics.len > snap.jsdoc_diag_len {
		p.jsdoc_diagnostics.trim(snap.jsdoc_diag_len)
	}
	p.has_parse_error = snap.has_parse_error
	p.identifier_count = snap.identifier_count
	p.has_arguments_identifier = snap.has_arguments_identifier
}

fn (mut p Parser) look_ahead_bool(pred fn (mut Parser) bool) bool {
	snap := p.save_snapshot()
	p.speculative_depth++
	res := pred(mut p)
	p.speculative_depth--
	p.restore_snapshot(snap)
	return res
}

fn (mut p Parser) try_parse_bool(pred fn (mut Parser) bool) bool {
	snap := p.save_snapshot()
	res := pred(mut p)
	if !res {
		p.restore_snapshot(snap)
	}
	return res
}

fn (mut p Parser) try_parse_node(parse_fn fn (mut Parser) mem.NodeId) mem.NodeId {
	snap := p.save_snapshot()
	p.speculative_depth++
	node := parse_fn(mut p)
	p.speculative_depth--
	if node == mem.nil_node_id || p.diagnostics.len > snap.diag_len {
		p.restore_snapshot(snap)
		return mem.nil_node_id
	}
	return node
}

// ── Token Movement & Positions ────────────────────────────────────────────────

@[inline]
fn (mut p Parser) flush_scanner_errors() {
	if _unlikely_(p.sc.state.errors.len > 0) {
		p.flush_scanner_errors_slow()
	}
}

@[noinline]
fn (mut p Parser) flush_scanner_errors_slow() {
	for err in p.sc.state.errors {
		p.parse_error_at(err.start, err.length, err.code, ...err.args)
	}
	p.sc.state.errors.clear()
}

@[inline]
fn (mut p Parser) next_token() ast.SyntaxKind {
	p.token = p.sc.scan()
	if _unlikely_(p.sc.state.errors.len > 0) {
		p.flush_scanner_errors_slow()
	}
	if _unlikely_((p.sc.token_flags() & ast.tok_preceding_jsdoc_with_deprecated) != 0) {
		p.has_deprecated_tag = true
	}
	return p.token
}

@[inline]
fn (mut p Parser) next_token_in_type_args() ast.SyntaxKind {
	if p.token == .greater_than_greater_than_token
		|| p.token == .greater_than_greater_than_greater_than_token
		|| p.token == .greater_than_equals_token
		|| p.token == .greater_than_greater_than_equals_token
		|| p.token == .greater_than_greater_than_greater_than_equals_token {
		p.sc.re_scan_greater_token()
		p.token = p.sc.token()
		p.flush_scanner_errors()
	}
	return p.next_token()
}

@[inline]
fn (mut p Parser) re_scan_greater_token() ast.SyntaxKind {
	p.token = p.sc.re_scan_greater_token()
	p.flush_scanner_errors()
	return p.token
}

@[inline]
fn (mut p Parser) re_scan_slash_token(report_errors bool) ast.SyntaxKind {
	p.token = p.sc.re_scan_slash_token(report_errors)
	p.flush_scanner_errors()
	return p.token
}

@[inline]
fn (mut p Parser) re_scan_template_token(is_tagged bool) ast.SyntaxKind {
	p.token = p.sc.re_scan_template_token(is_tagged)
	p.flush_scanner_errors()
	return p.token
}

@[inline]
fn (mut p Parser) re_scan_less_than_token() ast.SyntaxKind {
	p.token = p.sc.re_scan_less_than_token()
	p.flush_scanner_errors()
	return p.token
}

@[inline]
fn (mut p Parser) re_scan_asterisk_equals_token() ast.SyntaxKind {
	p.token = p.sc.re_scan_asterisk_equals_token()
	p.flush_scanner_errors()
	return p.token
}

@[inline]
fn (mut p Parser) re_scan_hash_token() ast.SyntaxKind {
	p.token = p.sc.re_scan_hash_token()
	p.flush_scanner_errors()
	return p.token
}

@[inline]
fn (mut p Parser) re_scan_question_token() ast.SyntaxKind {
	p.token = p.sc.re_scan_question_token()
	p.flush_scanner_errors()
	return p.token
}

@[inline]
fn (p &Parser) node_pos() i32 {
	return i32(p.sc.token_full_start())
}

@[inline]
fn (p &Parser) token_pos() i32 {
	return i32(p.sc.token_start())
}

@[inline]
fn (mut p Parser) finish_node(id mem.NodeId, pos i32) mem.NodeId {
	if id == mem.nil_node_id {
		return id
	}
	end := i32(p.sc.token_full_start())
	eff_end := if end < pos { pos } else { end }
	p.tree.set_loc(id, pos, eff_end)
	mut f := p.context_flags & ast.nf_context_flags
	if p.has_parse_error {
		f |= ast.nf_this_node_has_error
		p.has_parse_error = false
	}
	if f != 0 {
		p.tree.add_flags(id, f)
	}
	return id
}

@[inline]
fn (mut p Parser) finish_node_with_end(id mem.NodeId, pos i32, end i32) mem.NodeId {
	if id == mem.nil_node_id {
		return id
	}
	p.tree.set_loc(id, pos, end)
	mut f := p.context_flags & ast.nf_context_flags
	if p.has_parse_error {
		f |= ast.nf_this_node_has_error
		p.has_parse_error = false
	}
	if f != 0 {
		p.tree.add_flags(id, f)
	}
	return id
}

// ── Diagnostics ───────────────────────────────────────────────────────────────

@[noinline]
fn (mut p Parser) parse_error_at(start int, length int, code u32, args ...string) {
	p.has_parse_error = true
	if p.diagnostics.len > 0 && p.diagnostics[p.diagnostics.len - 1].start == i32(start) {
		return
	}
	if p.speculative_depth > 0 {
		p.diagnostics << diag.Diagnostic{
			start: i32(start)
			code:  code
		}
		return
	}
	d := diag.new_diagnostic_by_code(mem.FileId(0), p.opts.file_name, i32(start), i32(length),
		code, ...args)
	p.diagnostics << d
}

@[noinline]
fn (mut p Parser) parse_error_at_current_token(code u32, args ...string) {
	start := p.sc.token_start()
	len := p.sc.token_end() - start
	p.parse_error_at(start, if len > 0 { len } else { 0 }, code, ...args)
}

@[noinline]
fn (mut p Parser) parse_error_at_position(start int, length int, code u32, args ...string) {
	p.parse_error_at(start, length, code, ...args)
}

@[inline]
fn (p &Parser) skip_trivia_pos(pos int) int {
	return scanner.skip_trivia(p.source_text, pos)
}

@[inline]
fn (mut p Parser) current_token_error_text() string {
	val := p.sc.token_value()
	if val.len > 0 {
		return val
	}
	s := p.sc.token_start()
	e := p.sc.token_end()
	if e > s && s >= 0 && e <= p.source_text.len {
		return p.source_text[s..e]
	}
	return ast.token_to_string(p.token)
}

@[noinline]
fn (mut p Parser) js_error_at_range(pos i32, end i32, code u32, args ...string) {
	start := p.skip_trivia_pos(int(pos))
	len := if int(end) > start { int(end) - start } else { 0 }
	if p.speculative_depth > 0 {
		p.js_diagnostics << diag.Diagnostic{
			start: i32(start)
			code:  code
		}
		return
	}
	p.js_diagnostics << diag.new_diagnostic_by_code(mem.FileId(0), p.opts.file_name, i32(start),
		i32(len), code, ...args)
}

@[inline]
fn (mut p Parser) js_error_at_node(nid mem.NodeId, code u32, args ...string) {
	if nid == mem.nil_node_id {
		return
	}
	p.js_error_at_range(p.tree.pos(nid), p.tree.end(nid), code, ...args)
}

@[inline]
fn (mut p Parser) js_error_at_list(lid mem.NodeListId, code u32, args ...string) {
	meta := p.tree.list_meta(lid)
	p.js_error_at_range(meta.pos, meta.end, code, ...args)
}

@[inline]
fn is_function_like_for_js_check(k ast.SyntaxKind) bool {
	return match k {
		.function_declaration, .method_declaration, .constructor, .get_accessor,
		.set_accessor, .function_expression, .arrow_function, .method_signature {
			true
		}
		else {
			false
		}
	}
}

@[inline]
fn (mut p Parser) check_js_syntax(node mem.NodeId) mem.NodeId {
	if _unlikely_(p.is_js()) {
		p.check_js_syntax_slow(node)
	}
	return node
}

@[noinline]
fn (mut p Parser) check_js_syntax_slow(node mem.NodeId) {
	if node == mem.nil_node_id || (p.tree.flags(node) & (ast.nf_jsdoc | ast.nf_reparsed)) != 0 {
		return
	}
	k := p.tree.kind(node)
	match k {
		.parameter, .property_declaration, .method_declaration {
			qtok := if k == .parameter {
				p.tree.get_node_field_row(node, &ast.slot_question_token)
			} else {
				p.tree.get_node_field_row(node, &ast.slot_postfix_token)
			}
			if qtok != mem.nil_node_id && (p.tree.flags(qtok) & ast.nf_reparsed) == 0
				&& p.tree.kind(qtok) == .question_token {
				p.js_error_at_node(qtok, 8009, '?')
			}
			has_body := p.tree.get_node_field_row(node, &ast.slot_body) != mem.nil_node_id
			if is_function_like_for_js_check(k) && !has_body {
				p.js_error_at_node(node, 8017)
			} else {
				tnode := p.tree.get_node_field_row(node, &ast.slot_type)
				if tnode != mem.nil_node_id && (p.tree.flags(tnode) & ast.nf_reparsed) == 0 {
					p.js_error_at_node(tnode, 8010)
				}
			}
		}
		.method_signature, .constructor, .get_accessor, .set_accessor, .function_expression,
		.function_declaration, .arrow_function, .variable_declaration, .index_signature {
			has_body := k != .method_signature
				&& p.tree.get_node_field_row(node, &ast.slot_body) != mem.nil_node_id
			if is_function_like_for_js_check(k) && !has_body {
				p.js_error_at_node(node, 8017)
			} else {
				tnode := p.tree.get_node_field_row(node, &ast.slot_type)
				if tnode != mem.nil_node_id && (p.tree.flags(tnode) & ast.nf_reparsed) == 0 {
					p.js_error_at_node(tnode, 8010)
				}
			}
		}
		.import_declaration {
			clause := p.tree.get_node_field_row(node, &ast.slot_import_clause)
			if clause != mem.nil_node_id
				&& p.tree.get_field_row(clause, &ast.slot_phase_modifier) == u32(ast.SyntaxKind.type_keyword) {
				p.js_error_at_node(node, 8006, 'import type')
			}
		}
		.export_declaration {
			if p.tree.has_bit(node, ast.nb_is_type_only) {
				p.js_error_at_node(node, 8006, 'export type')
			}
		}
		.import_specifier {
			if p.tree.has_bit(node, ast.nb_is_type_only) {
				p.js_error_at_node(node, 8006, 'import...type')
			}
		}
		.export_specifier {
			if p.tree.has_bit(node, ast.nb_is_type_only) {
				p.js_error_at_node(node, 8006, 'export...type')
			}
		}
		.import_equals_declaration {
			p.js_error_at_node(node, 8002)
		}
		.export_assignment {
			if p.tree.has_bit(node, ast.nb_is_export_equals) {
				p.js_error_at_node(node, 8003)
			}
		}
		.heritage_clause {
			if p.tree.get_field_row(node, &ast.slot_token) == u32(ast.SyntaxKind.implements_keyword) {
				p.js_error_at_node(node, 8005)
			}
		}
		.interface_declaration {
			p.js_error_at_node(p.tree.get_node_field_row(node, &ast.slot_name), 8006,
				'interface')
		}
		.module_declaration {
			kw := unsafe { ast.SyntaxKind(p.tree.get_field_row(node, &ast.slot_keyword)) }
			p.js_error_at_node(p.tree.get_node_field_row(node, &ast.slot_name), 8006,
				ast.token_to_string(kw))
		}
		.type_alias_declaration {
			p.js_error_at_node(p.tree.get_node_field_row(node, &ast.slot_name), 8008)
		}
		.enum_declaration {
			p.js_error_at_node(p.tree.get_node_field_row(node, &ast.slot_name), 8006, 'enum')
		}
		.non_null_expression {
			p.js_error_at_node(node, 8013)
		}
		.as_expression {
			p.js_error_at_node(p.tree.get_node_field_row(node, &ast.slot_type), 8016)
		}
		.satisfies_expression {
			p.js_error_at_node(p.tree.get_node_field_row(node, &ast.slot_type), 8037)
		}
		else {}
	}
	p.check_js_decorator_syntax(node, k)
	match k {
		.class_declaration, .class_expression, .method_declaration, .constructor, .get_accessor,
		.set_accessor, .function_expression, .function_declaration, .arrow_function,
		.variable_statement, .property_declaration {
			if k != .variable_statement && k != .property_declaration {
				tparams := p.tree.get_list_field_row(node, &ast.slot_type_parameters)
				if tparams != mem.nil_node_list_id {
					for tp in p.tree.list_slice(tparams) {
						if (p.tree.flags(tp) & ast.nf_reparsed) == 0 {
							p.js_error_at_list(tparams, 8004)
							break
						}
					}
				}
			}
			mods := p.tree.get_list_field_row(node, &ast.slot_modifiers)
			if mods != mem.nil_node_list_id {
				for m in p.tree.list_slice(mods) {
					mk := p.tree.kind(m)
					if (p.tree.flags(m) & ast.nf_reparsed) == 0 && mk != .decorator
						&& (ast.modifier_to_flag(mk) & ast.mf_javascript) == 0 {
						p.js_error_at_node(m, 8009, ast.token_to_string(mk))
					}
				}
			}
		}
		.parameter {
			mods := p.tree.get_list_field_row(node, &ast.slot_modifiers)
			if mods != mem.nil_node_list_id {
				for m in p.tree.list_slice(mods) {
					if ast.is_modifier_kind(p.tree.kind(m)) {
						p.js_error_at_list(mods, 8012)
						break
					}
				}
			}
		}
		.call_expression, .new_expression, .expression_with_type_arguments,
		.jsx_self_closing_element, .jsx_opening_element, .tagged_template_expression {
			targs := p.tree.get_list_field_row(node, &ast.slot_type_arguments)
			if targs != mem.nil_node_list_id {
				for ta in p.tree.list_slice(targs) {
					if (p.tree.flags(ta) & ast.nf_reparsed) == 0 {
						p.js_error_at_list(targs, 8011)
						break
					}
				}
			}
		}
		else {}
	}
}

@[noinline]
fn (mut p Parser) check_js_decorator_syntax(node mem.NodeId, k ast.SyntaxKind) {
	mods := p.tree.get_list_field_row(node, &ast.slot_modifiers)
	if mods == mem.nil_node_list_id {
		return
	}
	mod_slice := p.tree.list_slice(mods)
	if mod_slice.len == 0 {
		return
	}
	can_have_dec := match k {
		.class_declaration, .class_expression, .property_declaration, .method_declaration,
		.get_accessor, .set_accessor, .parameter {
			true
		}
		else {
			false
		}
	}
	if !can_have_dec {
		for m in mod_slice {
			if p.tree.kind(m) == .decorator {
				p.js_error_at_node(m, 1206)
				break
			}
		}
		return
	}
	if k != .class_declaration {
		return
	}
	mut dec_idx := -1
	mut exp_idx := -1
	mut def_idx := -1
	for i, m in mod_slice {
		mk := p.tree.kind(m)
		if mk == .decorator && dec_idx < 0 {
			dec_idx = i
		} else if mk == .export_keyword && exp_idx < 0 {
			exp_idx = i
		} else if mk == .default_keyword && def_idx < 0 {
			def_idx = i
		}
	}
	if dec_idx >= 0 && exp_idx >= 0 {
		if dec_idx > exp_idx && def_idx >= 0 && dec_idx < def_idx {
			p.js_error_at_node(mod_slice[dec_idx], 1206)
		} else if dec_idx < exp_idx {
			for i in exp_idx .. mod_slice.len {
				if p.tree.kind(mod_slice[i]) == .decorator {
					p.js_error_at_node(mod_slice[i], 8038)
					break
				}
			}
		}
	}
}

// ── Token Expectations & Helpers ──────────────────────────────────────────────

@[inline]
fn (mut p Parser) parse_optional(kind ast.SyntaxKind) bool {
	if p.token == kind {
		p.next_token()
		return true
	}
	return false
}

@[inline]
fn (mut p Parser) parse_optional_token(kind ast.SyntaxKind) mem.NodeId {
	if p.token == kind {
		return p.parse_token_node()
	}
	return mem.nil_node_id
}

@[inline]
fn (mut p Parser) parse_token_node() mem.NodeId {
	pos := p.node_pos()
	k := p.token
	p.next_token()
	end := i32(p.sc.token_full_start())
	eff_end := if end < pos { pos } else { end }
	mut flags := p.context_flags & ast.nf_context_flags
	if _unlikely_(p.has_parse_error) {
		flags |= ast.nf_this_node_has_error
		p.has_parse_error = false
	}
	return p.factory.new_token(k, pos, eff_end, flags)
}

@[noinline]
fn (mut p Parser) create_missing_node(kind ast.SyntaxKind, report_at_current bool, code u32, args ...string) mem.NodeId {
	if report_at_current {
		p.parse_error_at_current_token(code, ...args)
	}
	pos := p.node_pos()
	return p.finish_node_with_end(p.factory.new_token(kind, pos, pos, ast.nf_none), pos, pos)
}

@[noinline]
fn (mut p Parser) report_expected_token_error(kind ast.SyntaxKind) {
	tok_str := ast.token_to_string(kind)
	if tok_str.len > 0 {
		p.parse_error_at_current_token(1005, tok_str)
	} else {
		p.parse_error_at_current_token(1005, '${kind}')
	}
}

fn (mut p Parser) parse_expected(kind ast.SyntaxKind) bool {
	if _likely_(p.token == kind) {
		p.next_token()
		return true
	}
	p.report_expected_token_error(kind)
	return false
}

fn (mut p Parser) parse_expected_matching(kind ast.SyntaxKind, open_kind ast.SyntaxKind, open_pos i32) bool {
	if _likely_(p.token == kind) {
		p.next_token()
		return true
	}
	_ = open_pos
	_ = open_kind
	p.report_expected_token_error(kind)
	return false
}

fn (mut p Parser) parse_expected_token(kind ast.SyntaxKind) mem.NodeId {
	if p.token == kind {
		return p.parse_token_node()
	}
	tok_str := ast.token_to_string(kind)
	return p.create_missing_node(kind, true, 1005, tok_str)
}

@[inline]
fn (p &Parser) can_parse_semicolon() bool {
	if p.token == .semicolon_token {
		return true
	}
	return p.token == .close_brace_token || p.token == .end_of_file
		|| p.sc.has_preceding_line_break()
}

fn (mut p Parser) parse_semicolon() bool {
	if p.parse_optional(.semicolon_token) {
		return true
	}
	if !p.can_parse_semicolon() {
		p.parse_error_at_current_token(1005, ';')
		return false
	}
	return true
}

@[noinline]
fn (mut p Parser) parse_missing_identifier(code u32, pos i32) mem.NodeId {
	p.parse_error_at_current_token(code)
	id := p.factory.new_identifier(mem.empty_atom_id, pos, pos, ast.nf_none)
	return p.finish_node_with_end(id, pos, pos)
}

@[noinline]
fn (mut p Parser) intern_keyword_token_atom() mem.AtomId {
	return p.tree.intern_atom(ast.token_to_string(p.token))
}

@[noinline]
fn (mut p Parser) check_arguments_token_slow() {
	if p.sc.token_equals('arguments') {
		p.has_arguments_identifier = true
	}
}

@[inline]
fn (mut p Parser) parse_identifier_with_error(code u32) mem.NodeId {
	pos := p.node_pos()
	if _likely_(p.is_identifier()) {
		mut atom := p.sc.token_atom()
		if _unlikely_(atom == mem.empty_atom_id) {
			atom = p.intern_keyword_token_atom()
		}
		p.identifier_count++
		if _unlikely_(atom == p.arguments_atom) {
			p.has_arguments_identifier = true
		} else if _unlikely_(p.arguments_atom == mem.empty_atom_id) {
			p.check_arguments_token_slow()
		}
		has_uni := p.sc.has_unicode_escape()
		has_ext := p.sc.has_extended_unicode_escape()
		p.next_token()
		end := i32(p.sc.token_full_start())
		eff_end := if end < pos { pos } else { end }
		mut flags := p.context_flags & ast.nf_context_flags
		if _unlikely_(has_uni) {
			flags |= ast.nf_identifier_has_unicode_escape
			if has_ext {
				flags |= ast.nf_identifier_has_extended_unicode_escape
			}
		}
		if _unlikely_(p.has_parse_error) {
			flags |= ast.nf_this_node_has_error
			p.has_parse_error = false
		}
		return p.factory.new_identifier(atom, pos, eff_end, flags)
	}
	return p.parse_missing_identifier(code, pos)
}

@[inline]
fn (mut p Parser) parse_identifier() mem.NodeId {
	return p.parse_identifier_with_error(1003) // Identifier expected.
}

@[inline]
fn (mut p Parser) parse_identifier_name() mem.NodeId {
	pos := p.node_pos()
	if _likely_(p.token == .identifier || ast.is_keyword_kind(p.token)) {
		mut atom := p.sc.token_atom()
		if _unlikely_(atom == mem.empty_atom_id) {
			atom = p.intern_keyword_token_atom()
		}
		p.identifier_count++
		has_uni := p.sc.has_unicode_escape()
		p.next_token()
		end := i32(p.sc.token_full_start())
		eff_end := if end < pos { pos } else { end }
		mut flags := p.context_flags & ast.nf_context_flags
		if _unlikely_(has_uni) {
			flags |= ast.nf_identifier_has_unicode_escape
		}
		if _unlikely_(p.has_parse_error) {
			flags |= ast.nf_this_node_has_error
			p.has_parse_error = false
		}
		return p.factory.new_identifier(atom, pos, eff_end, flags)
	}
	return p.parse_missing_identifier(1003, pos)
}

@[noinline]
fn (mut p Parser) parse_private_identifier() mem.NodeId {
	pos := p.node_pos()
	if p.token == .private_identifier {
		atom := p.sc.token_atom()
		p.identifier_count++
		has_uni := p.sc.has_unicode_escape()
		p.next_token()
		init_flags := if _unlikely_(has_uni) {
			ast.nf_identifier_has_unicode_escape
		} else {
			ast.nf_none
		}
		id := p.factory.new_private_identifier(atom, pos, pos, init_flags)
		return p.finish_node(id, pos)
	}
	p.parse_error_at_current_token(1003)
	id := p.factory.new_private_identifier(mem.empty_atom_id, pos, pos, ast.nf_none)
	return p.finish_node_with_end(id, pos, pos)
}

@[inline]
fn (p &Parser) is_identifier() bool {
	if p.token == .identifier {
		return true
	}
	if p.token == .yield_keyword && p.in_context(ast.nf_yield_context) {
		return false
	}
	if p.token == .await_keyword && p.in_context(ast.nf_await_context) {
		return false
	}
	return ast.is_contextual_keyword_kind(p.token)
		|| ast.is_strict_mode_reserved_word_kind(p.token)
}

@[inline]
fn (p &Parser) is_strict_context() bool {
	return !p.is_js()
}

fn (mut p Parser) parse_literal_node(kind ast.SyntaxKind) mem.NodeId {
	pos := p.node_pos()
	raw_val := p.sc.token_value()
	val := if p.sc.state.token_value.len != 0 && raw_val.is_lit == 0 {
		raw_val.clone()
	} else {
		raw_val
	}
	tflags := p.sc.token_flags()
	p.next_token()
	id := p.factory.new_literal(kind, val, tflags, pos, pos, ast.nf_none)
	return p.finish_node(id, pos)
}

// ── List & Error Recovery ─────────────────────────────────────────────────────

fn (p &Parser) is_list_terminator(ctx ParsingContext) bool {
	if p.token == .end_of_file {
		return true
	}
	return match ctx {
		.block_statements, .switch_clauses, .type_members, .class_members, .enum_members,
		.object_literal_members, .object_binding_elements, .import_or_export_specifiers,
		.import_attributes {
			p.token == .close_brace_token
		}
		.switch_clause_statements {
			p.token == .case_keyword || p.token == .default_keyword || p.token == .close_brace_token
		}
		.variable_declarations {
			p.can_parse_semicolon() || p.token == .in_keyword || p.token == .of_keyword
				|| p.token == .equals_greater_than_token
		}
		.argument_expressions {
			p.token == .close_paren_token || p.token == .semicolon_token
		}
		.parameters, .jsdoc_parameters {
			p.token == .close_paren_token
		}
		.array_literal_members, .array_binding_elements, .tuple_element_types {
			p.token == .close_bracket_token
		}
		.type_parameters {
			p.token == .greater_than_token || p.token == .greater_than_greater_than_token
				|| p.token == .greater_than_greater_than_greater_than_token
				|| p.token == .greater_than_equals_token || p.token == .open_paren_token
				|| p.token == .open_brace_token || p.token == .extends_keyword
				|| p.token == .implements_keyword
		}
		.type_arguments {
			p.token == .greater_than_token || p.token == .greater_than_greater_than_token
				|| p.token == .greater_than_greater_than_greater_than_token
				|| p.token == .greater_than_equals_token
		}
		.heritage_clause_element {
			p.token == .open_brace_token || p.token == .implements_keyword
				|| p.token == .extends_keyword
		}
		.heritage_clauses {
			p.token == .open_brace_token || p.token == .close_brace_token
		}
		.jsx_attributes {
			p.token == .greater_than_token || p.token == .slash_token
		}
		.jsx_children {
			p.token == .less_than_slash_token
		}
		else {
			false
		}
	}
}

fn (mut p Parser) is_in_some_parsing_context() bool {
	for i in 0 .. int(ParsingContext.count) {
		ctx := unsafe { ParsingContext(i) }
		if p.in_parsing_context(ctx) && (p.is_list_terminator(ctx) || p.is_list_element(ctx, true)) {
			return true
		}
	}
	return false
}

fn (mut p Parser) is_list_element(ctx ParsingContext, in_error_recovery bool) bool {
	return match ctx {
		.source_elements {
			!(p.token == .semicolon_token && in_error_recovery) && p.token != .unknown
				&& p.token != .else_keyword && p.is_start_of_statement()
		}
		.block_statements, .switch_clause_statements {
			!(p.token == .semicolon_token && in_error_recovery) && p.token != .unknown
				&& p.token != .else_keyword && p.is_start_of_statement()
		}
		.switch_clauses {
			p.token == .case_keyword || p.token == .default_keyword
		}
		.type_members {
			p.is_start_of_type_member()
		}
		.class_members {
			!(p.token == .semicolon_token && in_error_recovery) && p.is_start_of_class_member()
		}
		.enum_members {
			p.is_start_of_property_name()
		}
		.variable_declarations {
			p.is_identifier() || p.token == .private_identifier || p.token == .open_brace_token
				|| p.token == .open_bracket_token
		}
		.object_binding_elements {
			p.token == .dot_dot_dot_token || p.is_start_of_property_name()
				|| p.token == .comma_token
		}
		.array_binding_elements {
			p.token == .dot_dot_dot_token || p.is_identifier() || p.token == .open_brace_token
				|| p.token == .open_bracket_token || p.token == .comma_token
		}
		.parameters {
			p.token == .dot_dot_dot_token || p.token == .at_token || p.is_identifier()
				|| p.token == .private_identifier
				|| p.token == .open_brace_token || p.token == .open_bracket_token
				|| p.token == .this_keyword || ast.is_modifier_kind(p.token)
		}
		.type_parameters {
			p.is_identifier() || p.token == .const_keyword || p.token == .in_keyword
				|| p.token == .out_keyword
		}
		.argument_expressions {
			p.is_start_of_expression() || p.token == .dot_dot_dot_token
		}
		.array_literal_members {
			p.is_start_of_expression() || p.token == .dot_dot_dot_token || p.token == .comma_token
		}
		.object_literal_members {
			p.token == .dot_dot_dot_token || p.is_start_of_property_name() || p.token == .asterisk_token
				|| p.token == .async_keyword || p.token == .get_keyword || p.token == .set_keyword
		}
		.type_arguments, .tuple_element_types {
			p.is_start_of_type(true) || p.token == .dot_dot_dot_token
		}
		.heritage_clause_element {
			p.is_start_of_expression()
		}
		.import_or_export_specifiers {
			p.is_identifier() || ast.is_keyword_kind(p.token) || p.token == .string_literal
		}
		.import_attributes {
			p.is_identifier() || ast.is_keyword_kind(p.token) || p.token == .string_literal
		}
		.jsx_attributes {
			p.is_identifier() || ast.is_keyword_kind(p.token) || p.token == .open_brace_token
		}
		.jsx_children {
			true
		}
		else {
			false
		}
	}
}

fn (mut p Parser) parse_list(ctx ParsingContext, parse_elem fn (mut Parser) mem.NodeId) mem.NodeListId {
	pos := p.node_pos()
	saved := p.parsing_contexts
	p.set_parsing_context(ctx, true)
	mut small := [8]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	for !p.is_list_terminator(ctx) {
		if p.cancelled {
			break
		}
		if p.is_list_element(ctx, false) {
			before := p.sc.token_start()
			elem := parse_elem(mut p)
			if elem != mem.nil_node_id {
				if count < 8 {
					small[count] = elem
				} else {
					if count == 8 {
						for k in 0 .. 8 {
							p.push_scratch(small[k])
						}
					}
					p.push_scratch(elem)
				}
				count++
			}
			if p.sc.token_start() == before && !p.is_list_terminator(ctx) {
				p.next_token()
			}
			continue
		}
		if p.abort_parsing_list_or_move_to_next_token(ctx) {
			break
		}
	}
	p.parsing_contexts = saved
	end := i32(p.sc.token_full_start())
	eff_end := if end < pos { pos } else { end }
	if count == 0 {
		return p.factory.new_empty_node_list(pos, eff_end)
	}
	if count == 1 {
		return p.factory.new_node_list_1(small[0], pos, eff_end)
	}
	if count <= 8 {
		return p.factory.new_node_list_ptr(unsafe { &mem.NodeId(small) }, count, pos,
			eff_end)
	}
	res := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, pos, eff_end)
	p.trim_scratch(scratch_base)
	return res
}

@[inline]
fn (p &Parser) is_variable_decl_list_terminator(count int, after_comma bool) bool {
	if p.token == .end_of_file || p.token == .semicolon_token || p.token == .close_brace_token {
		return true
	}
	if after_comma || count == 0 {
		return false
	}
	if p.can_parse_semicolon() || p.token == .equals_greater_than_token {
		return true
	}
	return p.in_context(ast.nf_disallow_in_context)
		&& (p.token == .in_keyword || p.token == .of_keyword)
}

fn (mut p Parser) parse_delimited_list(ctx ParsingContext, parse_elem fn (mut Parser) mem.NodeId, consider_semicolon_recovery bool) mem.NodeListId {
	pos := p.node_pos()
	saved := p.parsing_contexts
	p.set_parsing_context(ctx, true)
	mut small := [8]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	mut comma_start := -1
	mut after_comma := false
	is_var_decls := ctx == .variable_declarations
	for {
		if p.cancelled {
			break
		}
		if is_var_decls {
			if p.is_variable_decl_list_terminator(count, after_comma) {
				break
			}
		} else if p.is_list_terminator(ctx) {
			break
		}
		if p.is_list_element(ctx, false) {
			before := p.sc.token_start()
			elem := parse_elem(mut p)
			after_comma = false
			if elem != mem.nil_node_id {
				if count < 8 {
					small[count] = elem
				} else {
					if count == 8 {
						for k in 0 .. 8 {
							p.push_scratch(small[k])
						}
					}
					p.push_scratch(elem)
				}
				count++
			}
			if p.token == .comma_token {
				comma_start = p.sc.token_start()
				p.next_token()
				after_comma = true
				continue
			}
			if is_var_decls {
				if p.is_variable_decl_list_terminator(count, false) {
					break
				}
			} else if p.is_list_terminator(ctx) {
				break
			}
			if consider_semicolon_recovery && p.token == .semicolon_token
				&& !p.sc.has_preceding_line_break() {
				p.parse_error_at_current_token(1005, ',')
				p.next_token()
				continue
			}
			p.parse_error_at_current_token(1005, ',')
			if p.sc.token_start() == before {
				p.next_token()
			}
			continue
		}
		after_comma = false
		if p.abort_parsing_list_or_move_to_next_token(ctx) {
			break
		}
	}
	_ = comma_start
	p.parsing_contexts = saved
	end := i32(p.sc.token_full_start())
	eff_end := if end < pos { pos } else { end }
	if count == 0 {
		return p.factory.new_empty_node_list(pos, eff_end)
	}
	if count == 1 {
		return p.factory.new_node_list_1(small[0], pos, eff_end)
	}
	if count <= 8 {
		return p.factory.new_node_list_ptr(unsafe { &mem.NodeId(small) }, count, pos,
			eff_end)
	}
	res := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, pos, eff_end)
	p.trim_scratch(scratch_base)
	return res
}

@[noinline]
fn (mut p Parser) parsing_context_errors(ctx ParsingContext) {
	match ctx {
		.source_elements {
			if p.token == .default_keyword {
				p.parse_error_at_current_token(1005, 'export')
			} else {
				p.parse_error_at_current_token(1128) // Declaration or statement expected.
			}
		}
		.block_statements {
			p.parse_error_at_current_token(1128)
		}
		.switch_clauses {
			p.parse_error_at_current_token(1130)
		}
		.switch_clause_statements {
			p.parse_error_at_current_token(1129)
		}
		.rest_properties, .type_members {
			p.parse_error_at_current_token(1131)
		}
		.class_members {
			p.parse_error_at_current_token(1068)
		}
		.enum_members {
			p.parse_error_at_current_token(1132)
		}
		.heritage_clause_element {
			p.parse_error_at_current_token(1109)
		}
		.variable_declarations {
			if ast.is_keyword_kind(p.token) {
				p.parse_error_at_current_token(1389, ast.token_to_string(p.token))
			} else {
				p.parse_error_at_current_token(1134)
			}
		}
		.object_binding_elements {
			p.parse_error_at_current_token(1180)
		}
		.array_binding_elements {
			p.parse_error_at_current_token(1181)
		}
		.argument_expressions {
			p.parse_error_at_current_token(1135)
		}
		.object_literal_members {
			p.parse_error_at_current_token(1136)
		}
		.array_literal_members {
			p.parse_error_at_current_token(1137)
		}
		.jsdoc_parameters {
			p.parse_error_at_current_token(1138)
		}
		.parameters {
			if ast.is_keyword_kind(p.token) {
				p.parse_error_at_current_token(1390, ast.token_to_string(p.token))
			} else {
				p.parse_error_at_current_token(1138)
			}
		}
		.type_parameters {
			p.parse_error_at_current_token(1139)
		}
		.type_arguments {
			p.parse_error_at_current_token(1140)
		}
		.tuple_element_types {
			p.parse_error_at_current_token(1110)
		}
		.heritage_clauses {
			p.parse_error_at_current_token(1179)
		}
		.import_or_export_specifiers {
			if p.token == .from_keyword {
				p.parse_error_at_current_token(1005, '}')
			} else {
				p.parse_error_at_current_token(1003)
			}
		}
		.jsx_attributes, .jsx_children, .jsdoc_comment {
			p.parse_error_at_current_token(1003)
		}
		.import_attributes {
			p.parse_error_at_current_token(1478)
		}
		else {
			p.parse_error_at_current_token(1012)
		}
	}
}

@[noinline]
fn (mut p Parser) abort_parsing_list_or_move_to_next_token(ctx ParsingContext) bool {
	p.parsing_context_errors(ctx)
	if p.is_in_some_parsing_context() && !p.is_list_element(ctx, true) {
		return true
	}
	p.next_token()
	return false
}

// ── Top-level SourceFile & JSON parsing ───────────────────────────────────────

fn (mut p Parser) parse_source_file_worker_into(mut out ast.SourceFileData) {
	pos := p.node_pos()
	stmts := p.parse_list(.source_elements, parse_statement_cb)
	eof := p.parse_expected_token(.end_of_file)
	sf_node := p.finish_node(p.factory.new_source_file(stmts, eof, pos, pos, ast.nf_none), pos)
	p.flush_scanner_errors()

	// Detect external module indicator
	mut ext_mod := mem.nil_node_id
	stmt_slice := p.tree.list_slice(stmts)
	for st in stmt_slice {
		k := p.tree.kind(st)
		if k == .import_declaration || k == .export_declaration || k == .export_assignment {
			ext_mod = st
			break
		}
		if (p.tree.modifier_flags_of(st) & ast.mf_export) != 0 {
			ext_mod = st
			break
		}
		if k == .import_equals_declaration {
			mref := p.tree.get_node_field_row(st, &ast.slot_module_reference)
			if p.tree.kind(mref) == .external_module_reference {
				ext_mod = st
				break
			}
		}
	}

	line_map := diag.new_line_map(p.source_text)
	if p.sc.state.comment_directives.len > 0 {
		for i in 0 .. p.sc.state.comment_directives.len {
			p.sc.state.comment_directives[i].target_line = compute_directive_target_line(p.source_text,
				&line_map, p.sc.state.comment_directives[i].loc.end)
		}
	}
	// Extract triple-slash directives & pragmas only when scanner observed `///...<` or `@ts-`
	mut refs := []ast.FileReference{}
	mut type_refs := []ast.FileReference{}
	mut lib_refs := []ast.FileReference{}
	mut amd_deps := []string{}
	mut pragmas := []ast.Pragma{}
	mut check_js := ?ast.CheckJsDirective(none)
	if p.sc.state.maybe_has_directives {
		refs, type_refs, lib_refs, amd_deps, pragmas, check_js = scan_directives_and_pragmas(p.source_text)
	}

	out.file_id = mem.FileId(0)
	out.file_name = p.opts.file_name
	out.path = p.opts.path
	out.text = p.source_text
	out.line_map = line_map
	out.line_starts = line_map.line_starts
	out.root = sf_node
	out.script_kind = p.script_kind
	out.language_variant = p.language_variant
	unsafe {
		if p.diagnostics.len == 0 && p.diagnostics.cap > 0 {
			p.diagnostics.free()
			p.diagnostics = []diag.Diagnostic{}
		}
		if p.js_diagnostics.len == 0 && p.js_diagnostics.cap > 0 {
			p.js_diagnostics.free()
			p.js_diagnostics = []diag.Diagnostic{}
		}
		if p.jsdoc_diagnostics.len == 0 && p.jsdoc_diagnostics.cap > 0 {
			p.jsdoc_diagnostics.free()
			p.jsdoc_diagnostics = []diag.Diagnostic{}
		}
		if p.sc.state.comment_directives.len == 0 && p.sc.state.comment_directives.cap > 0 {
			p.sc.state.comment_directives.free()
			p.sc.state.comment_directives = []ast.CommentDirective{}
		}
	}
	out.parse_diagnostics = p.diagnostics
	out.js_diagnostics = p.js_diagnostics
	out.jsdoc_diagnostics = p.jsdoc_diagnostics
	out.identifiers = []mem.AtomId{}
	out.referenced_files = refs
	out.type_reference_directives = type_refs
	out.lib_directives = lib_refs
	out.amd_dependencies = amd_deps
	out.imports = p.imports
	out.module_augmentations = p.module_augmentations
	out.ambient_module_names = p.ambient_module_names
	out.comment_directives = p.sc.state.comment_directives
	out.pragmas = pragmas
	out.check_js_directive = check_js
	out.is_declaration_file = p.is_declaration_file()
	out.external_module_indicator = ext_mod
	out.common_js_module_indicator = mem.nil_node_id
	out.node_count = p.factory.node_count
	out.identifier_count = p.identifier_count
	out.has_decorated_parameter = p.has_decorated_parameter
	out.has_enum_declaration = p.has_enum_declaration
	out.export_statements = p.export_statements
	out.has_arguments_identifier = p.has_arguments_identifier
	out.text_len_cached = u32(p.source_text.len)
	out.jsdoc_cache = p.jsdoc_cache
	out.frozen = false
	out.tree_freed = false
}

@[noinline]
fn (mut p Parser) parse_json_text_into(mut out ast.SourceFileData) {
	pos := p.node_pos()
	mut stmts := mem.empty_node_list_id
	mut eof := mem.nil_node_id
	if p.token == .end_of_file {
		stmts = p.factory.new_empty_node_list(pos, pos)
		eof = p.parse_token_node()
	} else {
		scratch_base := p.list_scratch.len
		for p.token != .end_of_file {
			if p.cancelled {
				break
			}
			expr := match p.token {
				.open_bracket_token {
					p.parse_array_literal_expression()
				}
				.true_keyword, .false_keyword, .null_keyword {
					p.parse_token_node()
				}
				.minus_token {
					if p.look_ahead_bool(fn (mut p Parser) bool {
						return p.next_token() == .numeric_literal && p.next_token() != .colon_token
					}) {
						p.parse_prefix_unary_expression()
					} else {
						p.parse_object_literal_expression()
					}
				}
				.numeric_literal, .string_literal {
					if p.peek_token() != .colon_token {
						p.parse_literal_node(p.token)
					} else {
						p.parse_object_literal_expression()
					}
				}
				else {
					p.parse_object_literal_expression()
				}
			}
			p.push_scratch(expr)
			if p.list_scratch.len - scratch_base == 1 && p.token != .end_of_file {
				p.parse_error_at_current_token(1012)
			}
		}
		expr_count := p.list_scratch.len - scratch_base
		root_expr := if expr_count == 1 {
			p.list_scratch[scratch_base]
		} else {
			p.finish_node(p.factory.alloc(.array_literal_expression, ast.nb_none, ast.nf_none, pos,
				pos), pos)
		}
		if expr_count > 1 {
			list_id := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], expr_count, pos,
				i32(p.sc.token_full_start()))
			p.tree.set_field_row(root_expr, &ast.slot_elements, u32(list_id))
			p.factory.set_list_parents(list_id, root_expr)
		}
		p.trim_scratch(scratch_base)
		stmt := p.finish_node(p.factory.new_expression_statement(root_expr, pos, pos, ast.nf_none),
			pos)
		p.validate_json_value(root_expr)
		stmts = p.factory.new_node_list_1(stmt, pos, i32(p.sc.token_full_start()))
		eof = p.parse_expected_token(.end_of_file)
	}
	sf_node := p.finish_node(p.factory.new_source_file(stmts, eof, pos, pos, ast.nf_json_file), pos)
	p.flush_scanner_errors()
	line_map := diag.new_line_map(p.source_text)
	out.file_id = mem.FileId(0)
	out.file_name = p.opts.file_name
	out.path = p.opts.path
	out.text = p.source_text
	out.line_map = line_map
	out.line_starts = line_map.line_starts
	out.root = sf_node
	out.script_kind = .json
	out.language_variant = .standard
	unsafe {
		if p.diagnostics.len == 0 && p.diagnostics.cap > 0 {
			p.diagnostics.free()
			p.diagnostics = []diag.Diagnostic{}
		}
		if p.js_diagnostics.len == 0 && p.js_diagnostics.cap > 0 {
			p.js_diagnostics.free()
			p.js_diagnostics = []diag.Diagnostic{}
		}
		if p.jsdoc_diagnostics.len == 0 && p.jsdoc_diagnostics.cap > 0 {
			p.jsdoc_diagnostics.free()
			p.jsdoc_diagnostics = []diag.Diagnostic{}
		}
		if p.sc.state.comment_directives.len == 0 && p.sc.state.comment_directives.cap > 0 {
			p.sc.state.comment_directives.free()
			p.sc.state.comment_directives = []ast.CommentDirective{}
		}
	}
	out.parse_diagnostics = p.diagnostics
	out.js_diagnostics = []diag.Diagnostic{}
	out.jsdoc_diagnostics = []diag.Diagnostic{}
	out.identifiers = []mem.AtomId{}
	out.referenced_files = []ast.FileReference{}
	out.type_reference_directives = []ast.FileReference{}
	out.lib_directives = []ast.FileReference{}
	out.amd_dependencies = []string{}
	out.imports = []mem.NodeId{}
	out.module_augmentations = []mem.NodeId{}
	out.ambient_module_names = []string{}
	out.comment_directives = []ast.CommentDirective{}
	out.pragmas = []ast.Pragma{}
	out.check_js_directive = none
	out.is_declaration_file = false
	out.external_module_indicator = mem.nil_node_id
	out.common_js_module_indicator = mem.nil_node_id
	out.node_count = p.factory.node_count
	out.identifier_count = 0
	out.has_decorated_parameter = false
	out.has_enum_declaration = false
	out.export_statements = 0
	out.has_arguments_identifier = false
	out.text_len_cached = u32(p.source_text.len)
	out.jsdoc_cache = ast.empty_jsdoc_cache
	out.frozen = false
	out.tree_freed = false
}

fn (p &Parser) json_node_span(node mem.NodeId) (int, int) {
	mut s := int(p.tree.pos(node))
	e := int(p.tree.end(node))
	if !p.tree.node_is_missing(node) {
		for s < e && (p.source_text[s] == ` ` || p.source_text[s] == `\t`
			|| p.source_text[s] == `\n` || p.source_text[s] == `\r`) {
			s++
		}
	}
	len := if e > s { e - s } else { 0 }
	return s, len
}

fn (p &Parser) is_double_quoted_string_node(node mem.NodeId) bool {
	return p.tree.kind(node) == .string_literal
		&& (p.tree.token_flags_of(node) & ast.tok_single_quote) == 0
}

fn (mut p Parser) validate_json_value(expr mem.NodeId) {
	if expr == mem.nil_node_id {
		return
	}
	k := p.tree.kind(expr)
	match k {
		.true_keyword, .false_keyword, .null_keyword, .numeric_literal {
			return
		}
		.string_literal {
			if !p.is_double_quoted_string_node(expr) {
				s, l := p.json_node_span(expr)
				p.parse_error_at_position(s, l, 1327) // String literal with double quotes expected.
			}
			return
		}
		.prefix_unary_expression {
			op := unsafe { ast.SyntaxKind(u16(p.tree.get_field_row(expr, &ast.slot_operator))) }
			operand := p.tree.get_node_field_row(expr, &ast.slot_operand)
			if op == .minus_token && p.tree.kind(operand) == .numeric_literal {
				return
			}
		}
		.object_literal_expression {
			p.validate_json_object_literal(expr)
			return
		}
		.array_literal_expression {
			elems := p.tree.elements_of(expr)
			for elem in p.tree.list_slice(elems) {
				p.validate_json_value(elem)
			}
			return
		}
		else {}
	}
	s, l := p.json_node_span(expr)
	p.parse_error_at_position(s, l, 1328)
}

fn (mut p Parser) validate_json_object_literal(obj mem.NodeId) {
	props := p.tree.properties_of(obj)
	for prop in p.tree.list_slice(props) {
		if p.tree.kind(prop) != .property_assignment {
			s, l := p.json_node_span(prop)
			p.parse_error_at_position(s, l, 1136) // Property assignment expected.
			continue
		}
		name := p.tree.name_of(prop)
		if name != mem.nil_node_id && !p.is_double_quoted_string_node(name) {
			s, l := p.json_node_span(name)
			p.parse_error_at_position(s, l, 1327)
		}
		init := p.tree.initializer_of(prop)
		p.validate_json_value(init)
	}
}

@[direct_array_access; inline]
fn bytes_find_lit(buf []u8, start int, end_pos int, lit string) int {
	if lit == '' || end_pos - start < lit.len {
		return -1
	}
	b0 := lit[0]
	limit := end_pos - lit.len + 1
	mut cur := start
	for cur < limit {
		hit := find_byte_range(buf, cur, limit, b0)
		if hit < 0 {
			return -1
		}
		mut matched := true
		for k in 1 .. lit.len {
			if buf[hit + k] != lit[k] {
				matched = false
				break
			}
		}
		if matched {
			return hit
		}
		cur = hit + 1
	}
	return -1
}

@[direct_array_access; inline]
fn buf_eq_lit(buf []u8, start int, end_pos int, lit string) bool {
	if end_pos - start != lit.len {
		return false
	}
	for i in 0 .. lit.len {
		if buf[start + i] != lit[i] {
			return false
		}
	}
	return true
}

@[direct_array_access]
fn extract_attr_pair_bytes(text string, buf []u8, start int, end_pos int, key1 string, key2 string) ?string {
	idx1 := bytes_find_lit(buf, start, end_pos, key1)
	if idx1 >= 0 {
		vstart := idx1 + key1.len
		vend := find_byte_range(buf, vstart, end_pos, `"`)
		if vend >= 0 {
			return text[vstart..vend]
		}
	}
	idx2 := bytes_find_lit(buf, start, end_pos, key2)
	if idx2 >= 0 {
		vstart := idx2 + key2.len
		vend := find_byte_range(buf, vstart, end_pos, `'`)
		if vend >= 0 {
			return text[vstart..vend]
		}
	}
	return none
}

@[direct_array_access]
fn scan_directives_and_pragmas(text string) ([]ast.FileReference, []ast.FileReference, []ast.FileReference, []string, []ast.Pragma, ?ast.CheckJsDirective) {
	mut refs := []ast.FileReference{}
	mut type_refs := []ast.FileReference{}
	mut lib_refs := []ast.FileReference{}
	mut amd_deps := []string{}
	mut check_js := ?ast.CheckJsDirective(none)

	n := text.len
	if n < 3 {
		return []ast.FileReference{}, []ast.FileReference{}, []ast.FileReference{}, []string{}, []ast.Pragma{}, none
	}
	buf := unsafe { text.str.vbytes(n) }
	mut has_any := false
	mut cur := 0
	for cur < n {
		slash := mem.find_byte_simd(buf, cur, `/`)
		if slash < 0 || slash + 1 >= n {
			break
		}
		if buf[slash + 1] != `/` {
			cur = slash + 1
			continue
		}
		// Only directives/pragmas starting at line begin (after optional spaces/tabs)
		mut k := slash - 1
		for k >= 0 && (buf[k] == ` ` || buf[k] == `\t`) {
			k--
		}
		if k >= 0 && buf[k] != `\n` && buf[k] != `\r` {
			nl, _ := mem.find_newline_simd(buf, slash + 2)
			cur = if nl < 0 { n } else { nl + 1 }
			continue
		}
		nl, _ := mem.find_newline_simd(buf, slash + 2)
		line_end := if nl < 0 { n } else { nl }
		if slash + 2 < line_end && buf[slash + 2] == `/` {
			lt := find_byte_range(buf, slash + 3, line_end, `<`)
			if lt >= 0 {
				if bytes_find_lit(buf, lt, line_end, '<reference') >= 0 {
					if path_val := extract_attr_pair_bytes(text, buf, lt + 10, line_end, 'path="',
						"path='") {
						refs << ast.FileReference{
							range:     ast.TextRange{ pos: i32(slash), end: i32(line_end) }
							file_name: path_val
						}
						has_any = true
					} else if types_val := extract_attr_pair_bytes(text, buf, lt + 10, line_end,
						'types="', "types='") {
						mut res_mode := ast.ResolutionMode.none
						idx1 := bytes_find_lit(buf, lt + 10, line_end, 'resolution-mode="')
						if idx1 >= 0 {
							vs := idx1 + 17
							ve := find_byte_range(buf, vs, line_end, `"`)
							if ve >= 0 {
								if buf_eq_lit(buf, vs, ve, 'require') {
									res_mode = .commonjs
								} else if buf_eq_lit(buf, vs, ve, 'import') {
									res_mode = .esm
								}
							}
						} else {
							idx2 := bytes_find_lit(buf, lt + 10, line_end, "resolution-mode='")
							if idx2 >= 0 {
								vs := idx2 + 17
								ve := find_byte_range(buf, vs, line_end, `'`)
								if ve >= 0 {
									if buf_eq_lit(buf, vs, ve, 'require') {
										res_mode = .commonjs
									} else if buf_eq_lit(buf, vs, ve, 'import') {
										res_mode = .esm
									}
								}
							}
						}
						type_refs << ast.FileReference{
							range:           ast.TextRange{ pos: i32(slash), end: i32(line_end) }
							file_name:       types_val
							resolution_mode: res_mode
						}
						has_any = true
					} else if lib_val := extract_attr_pair_bytes(text, buf, lt + 10, line_end,
						'lib="', "lib='") {
						lib_refs << ast.FileReference{
							range:     ast.TextRange{ pos: i32(slash), end: i32(line_end) }
							file_name: lib_val
						}
						has_any = true
					}
				} else if bytes_find_lit(buf, lt, line_end, '<amd-dependency') >= 0 {
					if pval := extract_attr_pair_bytes(text, buf, lt + 15, line_end, 'path="',
						"path='") {
						amd_deps << pval
						has_any = true
					}
				}
			}
		} else if slash + 2 < line_end {
			at := find_byte_range(buf, slash + 2, line_end, `@`)
			if at >= 0 && at + 4 <= line_end && buf[at + 1] == `t` && buf[at + 2] == `s`
				&& buf[at + 3] == `-` {
				if bytes_find_lit(buf, at, line_end, '@ts-nocheck') >= 0 {
					check_js = ast.CheckJsDirective{
						enabled: false
						range:   ast.TextRange{ pos: i32(slash), end: i32(line_end) }
					}
					has_any = true
				} else if bytes_find_lit(buf, at, line_end, '@ts-check') >= 0 {
					check_js = ast.CheckJsDirective{
						enabled: true
						range:   ast.TextRange{ pos: i32(slash), end: i32(line_end) }
					}
					has_any = true
				}
			}
		}
		cur = if line_end < n { line_end + 1 } else { n }
	}
	if !has_any {
		return []ast.FileReference{}, []ast.FileReference{}, []ast.FileReference{}, []string{}, []ast.Pragma{}, none
	}
	return refs, type_refs, lib_refs, amd_deps, []ast.Pragma{}, check_js
}

fn parse_statement_cb(mut p Parser) mem.NodeId {
	return p.parse_statement()
}

@[direct_array_access]
fn compute_directive_target_line(text string, line_map &diag.LineMap, end_pos i32) int {
	mut pos := int(end_pos)
	for pos < text.len && text[pos] != `\n` {
		pos++
	}
	for pos < text.len {
		ch := text[pos]
		if ch == ` ` || ch == `\t` || ch == `\r` || ch == `\n` {
			pos++
			continue
		}
		if ch == `/` && pos + 1 < text.len {
			if text[pos + 1] == `/` {
				pos += 2
				for pos < text.len && text[pos] != `\n` {
					pos++
				}
				continue
			}
			if text[pos + 1] == `*` {
				pos += 2
				for pos + 1 < text.len && !(text[pos] == `*` && text[pos + 1] == `/`) {
					pos++
				}
				if pos + 1 < text.len {
					pos += 2
				} else {
					pos = text.len
				}
				continue
			}
		}
		break
	}
	return line_map.line_of_position(pos)
}
