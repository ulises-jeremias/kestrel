module emit

import ast
import diag
import fs
import mem
import module as tsmod
import scanner
import strings

// ============================================================================
// EmitTextWriter: fast byte-buffer writer with UTF-16 column & indent tracking
// ============================================================================

pub struct EmitTextWriter {
pub mut:
	buf            strings.Builder
	new_line_str   string
	indent_level   int
	indent_str     string = '    '
	pending_indent bool
	line           int
	utf16_col      int
	has_bom        bool
}

// new_emit_text_writer implements the emit new emit text writer operation.
pub fn new_emit_text_writer(new_line tsmod.NewLineKind, bom bool) EmitTextWriter {
	nl := if new_line == .crlf { '\r\n' } else { '\n' }
	mut sb := strings.new_builder(1024)
	if bom {
		sb.write_u8(0xef)
		sb.write_u8(0xbb)
		sb.write_u8(0xbf)
	}
	return EmitTextWriter{
		buf:          sb
		new_line_str: nl
		has_bom:      bom
	}
}

// increase_indent implements the emit increase indent operation.
@[inline]
pub fn (mut w EmitTextWriter) increase_indent() {
	w.indent_level++
}

// decrease_indent implements the emit decrease indent operation.
@[inline]
pub fn (mut w EmitTextWriter) decrease_indent() {
	if w.indent_level > 0 {
		w.indent_level--
	}
}

@[inline]
fn (mut w EmitTextWriter) flush_indent() {
	if w.pending_indent {
		w.pending_indent = false
		for _ in 0 .. w.indent_level {
			w.buf.write_string(w.indent_str)
			w.utf16_col += w.indent_str.len
		}
	}
}

// write_raw_byte implements the emit write raw byte operation.
@[inline]
pub fn (mut w EmitTextWriter) write_raw_byte(b u8) {
	w.flush_indent()
	w.buf.write_u8(b)
	if b == `\n` {
		w.line++
		w.utf16_col = 0
		w.pending_indent = true
	} else {
		w.utf16_col++
	}
}

// write implements the emit write operation.
pub fn (mut w EmitTextWriter) write(s string) {
	if s.len == 0 {
		return
	}
	if s.len == 1 {
		w.write_raw_byte(s[0])
		return
	}
	w.flush_indent()
	w.buf.write_string(s)
	mut last_nl := -1
	mut has_non_ascii := false
	for i := 0; i < s.len; i++ {
		b := s[i]
		if b == `\n` {
			w.line++
			last_nl = i
		} else if b >= 0x80 {
			has_non_ascii = true
		}
	}
	if last_nl >= 0 {
		if has_non_ascii {
			w.utf16_col = diag.utf16_len_slice(s, last_nl + 1, s.len)
		} else {
			w.utf16_col = s.len - (last_nl + 1)
		}
		if last_nl == s.len - 1 {
			w.pending_indent = true
		}
	} else {
		if has_non_ascii {
			w.utf16_col += diag.utf16_len(s)
		} else {
			w.utf16_col += s.len
		}
	}
}

// write_ascii_single_line writes a non-empty single-line ASCII string without scanning for newlines or UTF-8.
@[inline]
pub fn (mut w EmitTextWriter) write_ascii_single_line(s string) {
	if s.len == 0 {
		return
	}
	w.flush_indent()
	w.buf.write_string(s)
	w.utf16_col += s.len
}

// write_punct implements the emit write punct operation.
@[inline]
pub fn (mut w EmitTextWriter) write_punct(s string) {
	w.write_ascii_single_line(s)
}

// write_keyword implements the emit write keyword operation.
@[inline]
pub fn (mut w EmitTextWriter) write_keyword(s string) {
	w.write_ascii_single_line(s)
}

// write_space implements the emit write space operation.
@[inline]
pub fn (mut w EmitTextWriter) write_space() {
	w.flush_indent()
	w.buf.write_u8(` `)
	w.utf16_col++
}

// write_line implements the emit write line operation.
@[inline]
pub fn (mut w EmitTextWriter) write_line() {
	w.pending_indent = false
	w.buf.write_string(w.new_line_str)
	w.line++
	w.utf16_col = 0
	w.pending_indent = true
}

// write_line_if_needed implements the emit write line if needed operation.
pub fn (mut w EmitTextWriter) write_line_if_needed() {
	if w.utf16_col > 0 || (w.line > 0 && !w.pending_indent) {
		w.write_line()
	}
}

// is_at_start_of_line implements the emit is at start of line operation.
@[inline]
pub fn (w &EmitTextWriter) is_at_start_of_line() bool {
	return w.pending_indent || (w.line == 0 && w.utf16_col == 0)
}

// text implements the emit text operation.
pub fn (mut w EmitTextWriter) text() string {
	return w.buf.str()
}

// text_and_free returns the accumulated text and frees the underlying builder buffer.
pub fn (mut w EmitTextWriter) text_and_free() string {
	return unsafe { w.buf.str_and_free() }
}

// ============================================================================
// Printer: Pure-V AST -> JS/JSX/.d.ts + SourceMap v3 emitter
// ============================================================================

pub struct Printer {
pub mut:
	ctx              &EmitContext = unsafe { nil }
	options          PrinterOptions
	writer           EmitTextWriter
	sm               SourceMapGenerator
	has_sm           bool
	sm_source_index  int = source_index_not_set
	src_text         string
	src_line_map     diag.LineMap
	emitted_comments map[i32]bool
	is_dts           bool
	source_map_url   string
}

// new_printer implements the emit new printer operation.
pub fn new_printer(ctx &EmitContext, opts PrinterOptions, sm_file string, sm_source_dir string, is_dts bool) Printer {
	mut src_text := ''
	mut lm := diag.LineMap{}
	mut has_src := false
	if !isnil(ctx.source_file) {
		src_text = ctx.source_file.text
		lm = ctx.source_file.line_map
		if lm.line_starts.len == 0 && src_text.len > 0 {
			lm = diag.new_line_map(src_text)
		}
		has_src = true
	}
	enable_sm := if is_dts {
		opts.declaration_map
	} else {
		opts.source_map || opts.inline_source_map
	}
	mut sm := if enable_sm {
		new_source_map_generator(sm_file, opts.source_root, sm_source_dir, fs.ComparePathsOptions{
			use_case_sensitive_file_names: true
		})
	} else {
		new_empty_source_map_generator()
	}
	mut sm_idx := source_index_not_set
	if enable_sm && has_src && !isnil(ctx.source_file) {
		sm_idx = sm.add_source(ctx.source_file.file_name)
		if opts.inline_sources {
			sm.set_source_content(sm_idx, src_text) or {}
		}
	}
	return Printer{
		ctx:              unsafe { ctx }
		options:          opts
		writer:           new_emit_text_writer(opts.new_line, opts.write_byte_order_mark)
		sm:               sm
		has_sm:           enable_sm && sm_idx != source_index_not_set
		sm_source_index:  sm_idx
		src_text:         src_text
		src_line_map:     lm
		emitted_comments: map[i32]bool{}
		is_dts:           is_dts
	}
}

// print_file implements the emit print file operation.
pub fn (mut p Printer) print_file(root mem.NodeId) string {
	if root == mem.nil_node_id {
		return ''
	}
	p.emit_source_file(root)
	if p.source_map_url.len > 0 {
		p.writer.write_line_if_needed()
		p.writer.write('//# sourceMappingURL=${p.source_map_url}')
	}
	p.sm.free()
	return p.writer.text_and_free()
}

// ── SourceMap Recording ───────────────────────────────────────────────────────

fn (mut p Printer) record_source_pos(src_pos i32) {
	if !p.has_sm || src_pos < 0 || int(src_pos) > p.src_text.len {
		return
	}
	p.writer.flush_indent()
	sline, scol := p.src_line_map.line_and_utf16_column(p.src_text, int(src_pos))
	p.sm.add_source_mapping(p.writer.line, p.writer.utf16_col, p.sm_source_index, sline, scol) or {}
}

fn (mut p Printer) record_named_source_pos(src_pos i32, name string) {
	if !p.has_sm || src_pos < 0 || int(src_pos) > p.src_text.len {
		return
	}
	p.writer.flush_indent()
	sline, scol := p.src_line_map.line_and_utf16_column(p.src_text, int(src_pos))
	if name != '' {
		nidx := p.sm.add_name(name)
		p.sm.add_named_source_mapping(p.writer.line, p.writer.utf16_col, p.sm_source_index,
			sline, scol, nidx) or {}
	} else {
		p.sm.add_source_mapping(p.writer.line, p.writer.utf16_col, p.sm_source_index, sline, scol) or {}
	}
}

fn (mut p Printer) record_node_start(node mem.NodeId) {
	if !p.has_sm || node == mem.nil_node_id {
		return
	}
	ef := p.ctx.emit_flags(node)
	if (ef & ef_no_leading_source_map) != 0 {
		return
	}
	rng := p.ctx.source_map_range(node)
	if rng.pos >= 0 {
		tok_pos := skip_trivia_pos(p.src_text, int(rng.pos), int(rng.end))
		p.record_source_pos(i32(tok_pos))
	}
}

fn skip_trivia_pos(text string, pos int, end_pos int) int {
	if pos < 0 || pos >= text.len {
		return pos
	}
	limit := if end_pos > pos && end_pos <= text.len { end_pos } else { text.len }
	mut i := pos
	for i < limit {
		b := text[i]
		if b == ` ` || b == `\t` || b == `\r` || b == `\n` || b == `\v` || b == `\f` {
			i++
			continue
		}
		if b == `/` && i + 1 < limit {
			if text[i + 1] == `/` {
				i += 2
				for i < limit && text[i] != `\n` && text[i] != `\r` {
					i++
				}
				continue
			}
			if text[i + 1] == `*` {
				i += 2
				for i + 1 < limit && !(text[i] == `*` && text[i + 1] == `/`) {
					i++
				}
				if i + 1 < limit {
					i += 2
				}
				continue
			}
		}
		break
	}
	return i
}

fn (mut p Printer) record_node_end(node mem.NodeId) {
	if !p.has_sm || node == mem.nil_node_id {
		return
	}
	ef := p.ctx.emit_flags(node)
	if (ef & ef_no_trailing_source_map) != 0 {
		return
	}
	rng := p.ctx.source_map_range(node)
	if rng.end >= 0 && rng.end > rng.pos {
		p.record_source_pos(rng.end)
	}
}

// ── Comment Emission ──────────────────────────────────────────────────────────

fn (mut p Printer) emit_leading_comments(node mem.NodeId) {
	if node == mem.nil_node_id || p.options.remove_comments {
		return
	}
	ef := p.ctx.emit_flags(node)
	if (ef & ef_no_leading_comments) != 0 {
		return
	}
	// Synthetic leading comments always emit unless remove_comments is set
	syn := p.ctx.synthetic_leading_comments(node)
	for c in syn {
		p.emit_synthesized_comment(c)
	}
	if p.src_text.len == 0 {
		return
	}
	rng := p.ctx.comment_range(node)
	if rng.pos < 0 || int(rng.pos) >= p.src_text.len {
		return
	}
	// In Kestrel/TS AST, node.pos is full_start (before leading trivia)
	ranges := scanner.get_leading_comment_ranges(p.src_text, int(rng.pos))
	for r in ranges {
		if rng.end > rng.pos && int(r.end) > int(rng.end) {
			break
		}
		if r.pos in p.emitted_comments {
			continue
		}
		p.emitted_comments[r.pos] = true
		raw := p.src_text[int(r.pos)..int(r.end)]
		p.writer.write(raw)
		if r.has_trailing_new_line {
			p.writer.write_line()
		} else {
			p.writer.write_space()
		}
	}
}

fn (mut p Printer) emit_trailing_comments(node mem.NodeId) {
	if node == mem.nil_node_id || p.options.remove_comments {
		return
	}
	ef := p.ctx.emit_flags(node)
	if (ef & ef_no_trailing_comments) != 0 {
		return
	}
	syn := p.ctx.synthetic_trailing_comments(node)
	for c in syn {
		p.writer.write_space()
		p.emit_synthesized_comment(c)
	}
	if p.src_text.len == 0 {
		return
	}
	rng := p.ctx.comment_range(node)
	if rng.end < 0 || int(rng.end) >= p.src_text.len {
		return
	}
	// Only same-line trailing comments immediately following node_end
	mut pos := int(rng.end)
	n := p.src_text.len
	for pos < n {
		b := p.src_text[pos]
		if b == ` ` || b == `\t` {
			pos++
			continue
		}
		if b == `/` && pos + 1 < n {
			next := p.src_text[pos + 1]
			if next == `/` {
				cstart := pos
				mut cend := pos + 2
				for cend < n && p.src_text[cend] != `\n` && p.src_text[cend] != `\r` {
					cend++
				}
				if i32(cstart) !in p.emitted_comments {
					p.emitted_comments[i32(cstart)] = true
					p.writer.write_space()
					p.writer.write(p.src_text[cstart..cend])
				}
				break
			}
			if next == `*` {
				cstart := pos
				mut q := pos + 2
				mut cend := n
				mut has_nl := false
				for q < n {
					if p.src_text[q] == `\n` || p.src_text[q] == `\r` {
						has_nl = true
					}
					if p.src_text[q] == `*` && q + 1 < n && p.src_text[q + 1] == `/` {
						cend = q + 2
						break
					}
					q++
				}
				if !has_nl && i32(cstart) !in p.emitted_comments {
					p.emitted_comments[i32(cstart)] = true
					p.writer.write_space()
					p.writer.write(p.src_text[cstart..cend])
					pos = cend
					continue
				}
				break
			}
		}
		break
	}
}

fn (mut p Printer) emit_synthesized_comment(c SynthesizedComment) {
	if c.has_leading_new_line {
		p.writer.write_line()
	}
	if c.kind == .single_line_comment_trivia {
		p.writer.write('//')
		p.writer.write(c.text)
	} else {
		p.writer.write('/*')
		p.writer.write(c.text)
		p.writer.write('*/')
	}
	if c.has_trailing_new_line {
		p.writer.write_line()
	} else {
		p.writer.write_space()
	}
}

// ── Top-level SourceFile ──────────────────────────────────────────────────────

fn (mut p Printer) emit_source_file(sf_node mem.NodeId) {
	if p.ctx.need_use_strict && !p.is_dts {
		p.writer.write('"use strict";')
		p.writer.write_line()
	}
	// Emit runtime helpers at top of file (unless importHelpers or noEmitHelpers)
	if !p.is_dts && !p.options.no_emit_helpers {
		helpers := p.ctx.read_emit_helpers()
		if helpers.len > 0 {
			if p.options.import_helpers {
				p.writer.write('import { ')
				for i, h in helpers {
					if i > 0 {
						p.writer.write(', ')
					}
					p.writer.write(h.name)
				}
				p.writer.write(' } from "tslib";')
				p.writer.write_line()
			} else {
				for h in helpers {
					p.writer.write(h.text)
					p.writer.write_line()
				}
			}
		}
	}

	stmts := p.ctx.statements_of(sf_node)
	items := p.ctx.list_slice(stmts)
	for i, stmt in items {
		k := p.ctx.kind(stmt)
		if k == .not_emitted_statement {
			// Still emit leading comments attached to not_emitted_statement if any
			p.emit_leading_comments(stmt)
			continue
		}
		if i > 0 {
			p.writer.write_line_if_needed()
		}
		p.emit_node(stmt)
		p.writer.write_line_if_needed()
	}
	// Emit any trailing EOF comments if not removed (not detached comments in .d.ts)
	if !p.is_dts {
		eof := p.ctx.get_node_field_row(sf_node, &ast.slot_end_of_file_token)
		if eof != mem.nil_node_id {
			p.emit_leading_comments(eof)
		}
	}
}

// ── Core Recursive AST Printer ────────────────────────────────────────────────

// emit_node prints a single AST node with its leading/trailing comments and source map hooks.
pub fn (mut p Printer) emit_node(node mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	k := p.ctx.kind(node)
	if k == .not_emitted_statement || k == .not_emitted_type_element {
		return
	}
	p.emit_leading_comments(node)
	p.record_node_start(node)
	ef := p.ctx.emit_flags(node)
	prev_has_sm := p.has_sm
	if (ef & ef_no_nested_source_maps) != 0 {
		p.has_sm = false
	}
	p.emit_node_core(node, k)
	p.has_sm = prev_has_sm
	p.record_node_end(node)
	p.emit_trailing_comments(node)
}

fn (mut p Printer) emit_node_core(node mem.NodeId, k ast.SyntaxKind) {
	match k {
		.source_file {
			p.emit_source_file(node)
		}
		.synthetic_expression {
			p.writer.write(p.ctx.text_of(node))
		}
		.identifier, .private_identifier {
			p.writer.write(p.ctx.text_of(node))
		}
		.numeric_literal, .big_int_literal, .regular_expression_literal {
			p.writer.write(p.ctx.literal_text(node))
		}
		.string_literal {
			p.emit_string_literal(node)
		}
		.no_substitution_template_literal {
			p.emit_no_substitution_template_literal(node)
		}
		.template_head, .template_middle, .template_tail {
			p.emit_template_part(node, k)
		}
		.template_expression {
			p.emit_template_expression(node)
		}
		.template_span {
			p.emit_node(p.ctx.expression_of(node))
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_literal))
		}
		.this_keyword, .super_keyword, .null_keyword, .true_keyword, .false_keyword,
		.any_keyword, .number_keyword, .string_keyword, .boolean_keyword, .void_keyword,
		.undefined_keyword, .never_keyword, .unknown_keyword, .object_keyword,
		.symbol_keyword, .big_int_keyword, .intrinsic_keyword {
			p.writer.write_keyword(ast.token_to_string(k))
		}
		.this_type {
			p.writer.write_keyword('this')
		}
		.omitted_expression {}
		.empty_statement {
			p.writer.write_punct(';')
		}
		.semicolon_class_element {
			p.writer.write_punct(';')
		}
		.debugger_statement {
			p.writer.write_keyword('debugger')
			p.writer.write_punct(';')
		}
		.block {
			p.emit_block(node)
		}
		.variable_statement {
			p.emit_modifiers(p.ctx.modifiers_of(node))
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_declaration_list))
			p.writer.write_punct(';')
		}
		.variable_declaration_list {
			p.emit_variable_declaration_list(node)
		}
		.variable_declaration {
			p.emit_variable_declaration(node)
		}
		.expression_statement {
			expr := p.ctx.expression_of(node)
			// Wrap object/function/class expression if needed
			ek := p.ctx.kind(expr)
			if ek == .object_literal_expression || ek == .function_expression
				|| ek == .class_expression {
				p.writer.write_punct('(')
				p.emit_node(expr)
				p.writer.write_punct(')')
			} else {
				p.emit_node(expr)
			}
			p.writer.write_punct(';')
		}
		.parenthesized_expression {
			p.writer.write_punct('(')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write_punct(')')
		}
		.if_statement {
			p.writer.write_keyword('if')
			p.writer.write_space()
			p.writer.write_punct('(')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write_punct(')')
			p.writer.write_space()
			then_s := p.ctx.get_node_field_row(node, &ast.slot_then_statement)
			p.emit_embedded_statement(then_s)
			else_s := p.ctx.get_node_field_row(node, &ast.slot_else_statement)
			if else_s != mem.nil_node_id {
				p.writer.write_space()
				p.writer.write_keyword('else')
				p.writer.write_space()
				p.emit_embedded_statement(else_s)
			}
		}
		.do_statement {
			p.writer.write_keyword('do')
			p.writer.write_space()
			p.emit_embedded_statement(p.ctx.get_node_field_row(node, &ast.slot_statement))
			p.writer.write_space()
			p.writer.write_keyword('while')
			p.writer.write_space()
			p.writer.write_punct('(')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write_punct(');')
		}
		.while_statement {
			p.writer.write_keyword('while')
			p.writer.write_space()
			p.writer.write_punct('(')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write_punct(')')
			p.writer.write_space()
			p.emit_embedded_statement(p.ctx.get_node_field_row(node, &ast.slot_statement))
		}
		.for_statement {
			p.emit_for_statement(node)
		}
		.for_in_statement {
			p.writer.write_keyword('for')
			p.writer.write_space()
			p.writer.write_punct('(')
			p.emit_node(p.ctx.initializer_of(node))
			p.writer.write(' in ')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write_punct(')')
			p.writer.write_space()
			p.emit_embedded_statement(p.ctx.get_node_field_row(node, &ast.slot_statement))
		}
		.for_of_statement {
			p.writer.write_keyword('for')
			if p.ctx.get_node_field_row(node, &ast.slot_await_modifier) != mem.nil_node_id {
				p.writer.write(' await')
			}
			p.writer.write_space()
			p.writer.write_punct('(')
			p.emit_node(p.ctx.initializer_of(node))
			p.writer.write(' of ')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write_punct(')')
			p.writer.write_space()
			p.emit_embedded_statement(p.ctx.get_node_field_row(node, &ast.slot_statement))
		}
		.continue_statement, .break_statement {
			p.writer.write_keyword(if k == .continue_statement { 'continue' } else { 'break' })
			lbl := p.ctx.get_node_field_row(node, &ast.slot_label)
			if lbl != mem.nil_node_id {
				p.writer.write_space()
				p.emit_node(lbl)
			}
			p.writer.write_punct(';')
		}
		.return_statement {
			p.writer.write_keyword('return')
			expr := p.ctx.expression_of(node)
			if expr != mem.nil_node_id {
				p.writer.write_space()
				p.emit_node(expr)
			}
			p.writer.write_punct(';')
		}
		.with_statement {
			p.writer.write('with (')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(') ')
			p.emit_embedded_statement(p.ctx.get_node_field_row(node, &ast.slot_statement))
		}
		.switch_statement {
			p.writer.write('switch (')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(') ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_case_block))
		}
		.case_block {
			p.emit_case_block(node)
		}
		.case_clause {
			p.writer.write('case ')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(':')
			p.emit_case_clause_statements(node)
		}
		.default_clause {
			p.writer.write('default:')
			p.emit_case_clause_statements(node)
		}
		.labeled_statement {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_label))
			p.writer.write(': ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_statement))
		}
		.throw_statement {
			p.writer.write('throw ')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(';')
		}
		.try_statement {
			p.writer.write('try ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_try_block))
			cc := p.ctx.get_node_field_row(node, &ast.slot_catch_clause)
			if cc != mem.nil_node_id {
				p.writer.write_space()
				p.emit_node(cc)
			}
			fb := p.ctx.get_node_field_row(node, &ast.slot_finally_block)
			if fb != mem.nil_node_id {
				p.writer.write(' finally ')
				p.emit_node(fb)
			}
		}
		.catch_clause {
			p.writer.write('catch')
			vd := p.ctx.get_node_field_row(node, &ast.slot_variable_declaration)
			if vd != mem.nil_node_id {
				p.writer.write(' (')
				p.emit_node(vd)
				p.writer.write(')')
			}
			p.writer.write_space()
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_block))
		}
		.function_declaration {
			p.emit_function_declaration(node)
		}
		.function_expression {
			p.emit_function_expression(node)
		}
		.arrow_function {
			p.emit_arrow_function(node)
		}
		.class_declaration, .class_expression {
			p.emit_class(node, k == .class_declaration)
		}
		.property_declaration {
			p.emit_property_declaration(node)
		}
		.method_declaration {
			p.emit_method_declaration(node)
		}
		.constructor {
			p.emit_constructor(node)
		}
		.get_accessor, .set_accessor {
			p.emit_accessor(node, k == .get_accessor)
		}
		.class_static_block_declaration {
			p.writer.write('static ')
			p.emit_node(p.ctx.body_of(node))
		}
		.heritage_clause {
			p.emit_heritage_clause(node)
		}
		.expression_with_type_arguments {
			p.emit_node(p.ctx.expression_of(node))
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
		}
		.parameter {
			p.emit_parameter(node)
		}
		.decorator {
			p.writer.write('@')
			p.emit_node(p.ctx.expression_of(node))
		}
		.type_parameter {
			p.emit_type_parameter(node)
		}
		.interface_declaration {
			p.emit_interface_declaration(node)
		}
		.type_alias_declaration {
			p.emit_type_alias_declaration(node)
		}
		.enum_declaration {
			p.emit_enum_declaration(node)
		}
		.enum_member {
			p.emit_enum_member(node)
		}
		.module_declaration {
			p.emit_module_declaration(node)
		}
		.module_block {
			p.emit_block(node)
		}
		.import_declaration {
			p.emit_import_declaration(node)
		}
		.import_clause {
			p.emit_import_clause(node)
		}
		.namespace_import {
			p.writer.write('* as ')
			p.emit_node(p.ctx.name_of(node))
		}
		.named_imports {
			p.emit_named_imports_or_exports(node, true)
		}
		.import_specifier {
			p.emit_import_or_export_specifier(node)
		}
		.import_equals_declaration {
			p.emit_import_equals_declaration(node)
		}
		.external_module_reference {
			p.writer.write('require(')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(')')
		}
		.export_declaration {
			p.emit_export_declaration(node)
		}
		.named_exports {
			p.emit_named_imports_or_exports(node, false)
		}
		.namespace_export {
			p.writer.write('* as ')
			p.emit_node(p.ctx.name_of(node))
		}
		.export_specifier {
			p.emit_import_or_export_specifier(node)
		}
		.export_assignment {
			p.emit_export_assignment(node)
		}
		.namespace_export_declaration {
			mods := p.ctx.modifiers_of(node)
			p.emit_modifiers(mods)
			if p.ctx.has_modifier(node, ast.mf_export) {
				p.writer.write('as namespace ')
			} else {
				p.writer.write('export as namespace ')
			}
			p.emit_node(p.ctx.name_of(node))
			p.writer.write(';')
		}
		.import_attributes {
			p.emit_import_attributes(node)
		}
		.import_attribute {
			p.emit_node(p.ctx.name_of(node))
			p.writer.write(': ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_value))
		}
		.array_literal_expression {
			p.emit_array_literal(node)
		}
		.object_literal_expression {
			p.emit_object_literal(node)
		}
		.property_assignment {
			p.emit_node(p.ctx.name_of(node))
			p.writer.write(': ')
			p.emit_node(p.ctx.initializer_of(node))
		}
		.shorthand_property_assignment {
			p.emit_node(p.ctx.name_of(node))
			obj_init := p.ctx.get_node_field_row(node, &ast.slot_object_assignment_initializer)
			if obj_init != mem.nil_node_id {
				p.writer.write(' = ')
				p.emit_node(obj_init)
			}
		}
		.spread_assignment, .spread_element {
			p.writer.write('...')
			p.emit_node(p.ctx.expression_of(node))
		}
		.computed_property_name {
			p.writer.write('[')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(']')
		}
		.qualified_name {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_left))
			p.writer.write('.')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_right))
		}
		.property_access_expression {
			p.emit_property_access(node)
		}
		.element_access_expression {
			p.emit_element_access(node)
		}
		.call_expression {
			p.emit_call_expression(node)
		}
		.new_expression {
			p.writer.write('new ')
			p.emit_node(p.ctx.expression_of(node))
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
			args := p.ctx.arguments_of(node)
			if args != mem.nil_node_list_id {
				p.emit_argument_list(args)
			}
		}
		.tagged_template_expression {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_tag))
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_template))
		}
		.delete_expression {
			p.writer.write('delete ')
			p.emit_node(p.ctx.expression_of(node))
		}
		.type_of_expression {
			p.writer.write('typeof ')
			p.emit_node(p.ctx.expression_of(node))
		}
		.void_expression {
			p.writer.write('void ')
			p.emit_node(p.ctx.expression_of(node))
		}
		.await_expression {
			p.writer.write('await ')
			p.emit_node(p.ctx.expression_of(node))
		}
		.yield_expression {
			p.writer.write('yield')
			if p.ctx.get_node_field_row(node, &ast.slot_asterisk_token) != mem.nil_node_id {
				p.writer.write('*')
			}
			expr := p.ctx.expression_of(node)
			if expr != mem.nil_node_id {
				p.writer.write_space()
				p.emit_node(expr)
			}
		}
		.prefix_unary_expression {
			op := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_operator))) }
			p.writer.write(ast.token_to_string(op))
			operand := p.ctx.get_node_field_row(node, &ast.slot_operand)
			// Avoid `--x` becoming `---` or `++` ambiguity with unary `+`/`-`
			if (op == .plus_token || op == .minus_token)
				&& p.ctx.kind(operand) == .prefix_unary_expression {
				p.writer.write_space()
			}
			p.emit_node(operand)
		}
		.postfix_unary_expression {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_operand))
			op := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_operator))) }
			p.writer.write(ast.token_to_string(op))
		}
		.binary_expression {
			p.emit_binary_expression(node)
		}
		.conditional_expression {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_condition))
			p.writer.write(' ? ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_when_true))
			p.writer.write(' : ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_when_false))
		}
		.as_expression {
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(' as ')
			p.emit_node(p.ctx.type_of(node))
		}
		.satisfies_expression {
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write(' satisfies ')
			p.emit_node(p.ctx.type_of(node))
		}
		.type_assertion_expression {
			p.writer.write('<')
			p.emit_node(p.ctx.type_of(node))
			p.writer.write('>')
			p.emit_node(p.ctx.expression_of(node))
		}
		.non_null_expression {
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write('!')
		}
		.meta_property {
			kw := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_keyword_token))) }
			p.writer.write(ast.token_to_string(kw))
			p.writer.write('.')
			p.emit_node(p.ctx.name_of(node))
		}
		.object_binding_pattern {
			p.emit_binding_pattern(node, true)
		}
		.array_binding_pattern {
			p.emit_binding_pattern(node, false)
		}
		.binding_element {
			p.emit_binding_element(node)
		}
		.jsx_element, .jsx_self_closing_element, .jsx_opening_element, .jsx_closing_element,
		.jsx_fragment, .jsx_opening_fragment, .jsx_closing_fragment, .jsx_attributes,
		.jsx_attribute, .jsx_spread_attribute, .jsx_expression, .jsx_text,
		.jsx_text_all_white_spaces, .jsx_namespaced_name {
			p.emit_jsx_node_core(node, k)
		}
		.type_reference, .function_type, .constructor_type, .type_literal,
		.property_signature, .method_signature, .call_signature, .construct_signature,
		.index_signature, .array_type, .tuple_type, .named_tuple_member, .optional_type,
		.rest_type, .union_type, .intersection_type, .parenthesized_type,
		.conditional_type, .infer_type, .type_operator, .indexed_access_type,
		.mapped_type, .literal_type, .type_predicate, .type_query, .import_type,
		.template_literal_type, .template_literal_type_span {
			p.emit_type_node_core(node, k)
		}
		else {
			txt := p.ctx.text_of(node)
			if txt.len > 0 {
				p.writer.write(txt)
			}
		}
	}
}

@[noinline]
fn (mut p Printer) emit_jsx_node_core(node mem.NodeId, k ast.SyntaxKind) {
	match k {
		.jsx_element {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_opening_element))
			p.emit_jsx_children(p.ctx.get_list_field_row(node, &ast.slot_children))
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_closing_element))
		}
		.jsx_self_closing_element {
			p.writer.write_punct('<')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_tag_name))
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_attributes))
			p.writer.write_punct(' />')
		}
		.jsx_opening_element {
			p.writer.write_punct('<')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_tag_name))
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_attributes))
			p.writer.write_punct('>')
		}
		.jsx_closing_element {
			p.writer.write_punct('</')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_tag_name))
			p.writer.write_punct('>')
		}
		.jsx_fragment {
			p.writer.write_punct('<>')
			p.emit_jsx_children(p.ctx.get_list_field_row(node, &ast.slot_children))
			p.writer.write_punct('</>')
		}
		.jsx_opening_fragment {
			p.writer.write_punct('<>')
		}
		.jsx_closing_fragment {
			p.writer.write_punct('</>')
		}
		.jsx_attributes {
			props := p.ctx.list_slice(p.ctx.properties_of(node))
			for prop in props {
				p.writer.write_space()
				p.emit_node(prop)
			}
		}
		.jsx_attribute {
			p.emit_node(p.ctx.name_of(node))
			init := p.ctx.initializer_of(node)
			if init != mem.nil_node_id {
				p.writer.write_punct('=')
				p.emit_node(init)
			}
		}
		.jsx_spread_attribute {
			p.writer.write_punct('{...')
			p.emit_node(p.ctx.expression_of(node))
			p.writer.write_punct('}')
		}
		.jsx_expression {
			p.writer.write_punct('{')
			if p.ctx.get_node_field_row(node, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
				p.writer.write_punct('...')
			}
			expr := p.ctx.expression_of(node)
			if expr != mem.nil_node_id {
				p.emit_node(expr)
			}
			p.writer.write_punct('}')
		}
		.jsx_text, .jsx_text_all_white_spaces {
			p.writer.write(p.ctx.literal_text(node))
		}
		.jsx_namespaced_name {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_namespace))
			p.writer.write_punct(':')
			p.emit_node(p.ctx.name_of(node))
		}
		else {}
	}
}

@[noinline]
fn (mut p Printer) emit_type_node_core(node mem.NodeId, k ast.SyntaxKind) {
	match k {
		.type_reference {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_type_name))
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
		}
		.function_type, .constructor_type {
			if k == .constructor_type {
				p.writer.write_keyword('new ')
			}
			p.emit_type_parameters(p.ctx.type_parameters_of(node))
			p.emit_parameter_list(p.ctx.parameters_of(node))
			p.writer.write_punct(' => ')
			p.emit_node(p.ctx.type_of(node))
		}
		.type_literal {
			p.emit_type_literal(node)
		}
		.property_signature {
			p.emit_modifiers(p.ctx.modifiers_of(node))
			p.emit_node(p.ctx.name_of(node))
			if p.ctx.get_node_field_row(node, &ast.slot_postfix_token) != mem.nil_node_id {
				p.writer.write_punct('?')
			}
			t := p.ctx.type_of(node)
			if t != mem.nil_node_id {
				p.writer.write_punct(': ')
				p.emit_node(t)
			}
			p.writer.write_punct(';')
		}
		.method_signature {
			p.emit_modifiers(p.ctx.modifiers_of(node))
			p.emit_node(p.ctx.name_of(node))
			if p.ctx.get_node_field_row(node, &ast.slot_question_token) != mem.nil_node_id {
				p.writer.write_punct('?')
			}
			p.emit_type_parameters(p.ctx.type_parameters_of(node))
			p.emit_parameter_list(p.ctx.parameters_of(node))
			ret := p.ctx.type_of(node)
			if ret != mem.nil_node_id {
				p.writer.write_punct(': ')
				p.emit_node(ret)
			}
			p.writer.write_punct(';')
		}
		.call_signature {
			p.emit_type_parameters(p.ctx.type_parameters_of(node))
			p.emit_parameter_list(p.ctx.parameters_of(node))
			ret := p.ctx.type_of(node)
			if ret != mem.nil_node_id {
				p.writer.write_punct(': ')
				p.emit_node(ret)
			}
			p.writer.write_punct(';')
		}
		.construct_signature {
			p.writer.write_keyword('new ')
			p.emit_type_parameters(p.ctx.type_parameters_of(node))
			p.emit_parameter_list(p.ctx.parameters_of(node))
			ret := p.ctx.type_of(node)
			if ret != mem.nil_node_id {
				p.writer.write_punct(': ')
				p.emit_node(ret)
			}
			p.writer.write_punct(';')
		}
		.index_signature {
			p.emit_modifiers(p.ctx.modifiers_of(node))
			p.writer.write_punct('[')
			p.emit_comma_separated_list(p.ctx.parameters_of(node))
			p.writer.write_punct(']')
			t := p.ctx.type_of(node)
			if t != mem.nil_node_id {
				p.writer.write_punct(': ')
				p.emit_node(t)
			}
			p.writer.write_punct(';')
		}
		.array_type {
			elem := p.ctx.get_node_field_row(node, &ast.slot_element_type)
			ek := p.ctx.kind(elem)
			need_parens := ek == .union_type || ek == .intersection_type || ek == .function_type
				|| ek == .constructor_type || ek == .conditional_type || ek == .type_operator
			if need_parens {
				p.writer.write_punct('(')
			}
			p.emit_node(elem)
			if need_parens {
				p.writer.write_punct(')')
			}
			p.writer.write_punct('[]')
		}
		.tuple_type {
			p.writer.write_punct('[')
			p.emit_comma_separated_list(p.ctx.elements_of(node))
			p.writer.write_punct(']')
		}
		.named_tuple_member {
			if p.ctx.get_node_field_row(node, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
				p.writer.write_punct('...')
			}
			p.emit_node(p.ctx.name_of(node))
			if p.ctx.get_node_field_row(node, &ast.slot_question_token) != mem.nil_node_id {
				p.writer.write_punct('?')
			}
			p.writer.write_punct(': ')
			p.emit_node(p.ctx.type_of(node))
		}
		.optional_type {
			p.emit_node(p.ctx.type_of(node))
			p.writer.write_punct('?')
		}
		.rest_type {
			p.writer.write_punct('...')
			p.emit_node(p.ctx.type_of(node))
		}
		.union_type {
			p.emit_delimited_list(p.ctx.get_list_field_row(node, &ast.slot_types), ' | ')
		}
		.intersection_type {
			p.emit_delimited_list(p.ctx.get_list_field_row(node, &ast.slot_types), ' & ')
		}
		.parenthesized_type {
			p.writer.write_punct('(')
			p.emit_node(p.ctx.type_of(node))
			p.writer.write_punct(')')
		}
		.conditional_type {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_check_type))
			p.writer.write_keyword(' extends ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_extends_type))
			p.writer.write_punct(' ? ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_true_type))
			p.writer.write_punct(' : ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_false_type))
		}
		.infer_type {
			p.writer.write_keyword('infer ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_type_parameter))
		}
		.type_operator {
			op := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_operator))) }
			p.writer.write_keyword(ast.token_to_string(op))
			p.writer.write_space()
			p.emit_node(p.ctx.type_of(node))
		}
		.indexed_access_type {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_object_type))
			p.writer.write_punct('[')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_index_type))
			p.writer.write_punct(']')
		}
		.mapped_type {
			p.emit_mapped_type(node)
		}
		.literal_type {
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_literal))
		}
		.type_predicate {
			if p.ctx.get_node_field_row(node, &ast.slot_asserts_modifier) != mem.nil_node_id {
				p.writer.write_keyword('asserts ')
			}
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_parameter_name))
			t := p.ctx.type_of(node)
			if t != mem.nil_node_id {
				p.writer.write_keyword(' is ')
				p.emit_node(t)
			}
		}
		.type_query {
			p.writer.write_keyword('typeof ')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_expr_name))
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
		}
		.import_type {
			if p.ctx.has_bit(node, ast.nb_is_type_of) {
				p.writer.write_keyword('typeof ')
			}
			p.writer.write_keyword('import(')
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_argument))
			attrs := p.ctx.get_node_field_row(node, &ast.slot_attributes)
			if attrs != mem.nil_node_id {
				p.writer.write_punct(', ')
				p.emit_node(attrs)
			}
			p.writer.write_punct(')')
			qual := p.ctx.get_node_field_row(node, &ast.slot_qualifier)
			if qual != mem.nil_node_id {
				p.writer.write_punct('.')
				p.emit_node(qual)
			}
			p.emit_type_arguments(p.ctx.type_arguments_of(node))
		}
		.template_literal_type {
			p.emit_template_expression(node)
		}
		.template_literal_type_span {
			p.emit_node(p.ctx.type_of(node))
			p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_literal))
		}
		else {}
	}
}

// ── Specialized Node Printers ─────────────────────────────────────────────────

fn (mut p Printer) emit_string_literal(node mem.NodeId) {
	val := p.ctx.literal_text(node)
	tflags := p.ctx.token_flags_of(node)
	quote := if (tflags & ast.tok_single_quote) != 0 { `'` } else { `"` }
	p.writer.write_raw_byte(quote)
	mut run_start := 0
	for i := 0; i < val.len; i++ {
		b := val[i]
		if b == `\\` || b == `\n` || b == `\r` || b == `\t` || b == `\b` || b == `\f`
			|| b == quote {
			if i > run_start {
				p.writer.write(val[run_start..i])
			}
			match b {
				`\\` { p.writer.write_punct('\\\\') }
				`\n` { p.writer.write_punct('\\n') }
				`\r` { p.writer.write_punct('\\r') }
				`\t` { p.writer.write_punct('\\t') }
				`\b` { p.writer.write_punct('\\b') }
				`\f` { p.writer.write_punct('\\f') }
				else {
					p.writer.write_raw_byte(`\\`)
					p.writer.write_raw_byte(quote)
				}
			}
			run_start = i + 1
		}
	}
	if val.len > run_start {
		p.writer.write(val[run_start..])
	}
	p.writer.write_raw_byte(quote)
}

fn (mut p Printer) emit_no_substitution_template_literal(node mem.NodeId) {
	raw := p.ctx.template_raw_text(node)
	txt := if raw.len > 0 { raw } else { p.ctx.literal_text(node) }
	p.writer.write('`')
	p.writer.write(txt)
	p.writer.write('`')
}

fn (mut p Printer) emit_template_part(node mem.NodeId, k ast.SyntaxKind) {
	raw := p.ctx.template_raw_text(node)
	txt := if raw.len > 0 { raw } else { p.ctx.literal_text(node) }
	match k {
		.template_head {
			p.writer.write_punct('`')
			p.writer.write(txt)
			p.writer.write_punct(r'${')
		}
		.template_middle {
			p.writer.write_punct('}')
			p.writer.write(txt)
			p.writer.write_punct(r'${')
		}
		.template_tail {
			p.writer.write_punct('}')
			p.writer.write(txt)
			p.writer.write_punct('`')
		}
		else {}
	}
}

fn (mut p Printer) emit_template_expression(node mem.NodeId) {
	p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_head))
	spans := p.ctx.list_slice(p.ctx.get_list_field_row(node, &ast.slot_template_spans))
	for sp in spans {
		p.emit_node(sp)
	}
}

fn (mut p Printer) emit_modifiers(mods mem.NodeListId) {
	if mods <= mem.empty_node_list_id {
		return
	}
	items := p.ctx.list_slice(mods)
	for m in items {
		k := p.ctx.kind(m)
		if k == .decorator {
			p.emit_node(m)
			p.writer.write_line()
		} else {
			p.emit_node(m)
			p.writer.write_space()
		}
	}
}

fn (mut p Printer) emit_block_close_brace(node mem.NodeId) {
	if p.has_sm {
		rng := p.ctx.source_map_range(node)
		if rng.pos >= 0 && rng.end > rng.pos && int(rng.end) <= p.src_text.len
			&& p.src_text[int(rng.end) - 1] == `}` {
			p.record_source_pos(rng.end - 1)
			p.writer.write('}')
			p.record_source_pos(rng.end)
			return
		}
	}
	p.writer.write('}')
}

fn (mut p Printer) emit_block_inner(node mem.NodeId) {
	stmts := p.ctx.list_slice(p.ctx.statements_of(node))
	if stmts.len == 0 {
		p.writer.write('{ ')
		p.emit_block_close_brace(node)
		return
	}
	multi := p.ctx.has_bit(node, ast.nb_multi_line) || stmts.len > 1
		|| (p.ctx.emit_flags(node) & ef_multi_line) != 0
	if !multi {
		p.writer.write('{ ')
		p.emit_node(stmts[0])
		p.writer.write(' ')
		p.emit_block_close_brace(node)
		return
	}
	p.writer.write('{')
	p.writer.increase_indent()
	for s in stmts {
		if p.ctx.kind(s) == .not_emitted_statement {
			p.emit_leading_comments(s)
			continue
		}
		p.writer.write_line()
		p.emit_node(s)
	}
	p.writer.decrease_indent()
	p.writer.write_line()
	p.emit_block_close_brace(node)
}

fn (mut p Printer) emit_block(node mem.NodeId) {
	p.emit_block_inner(node)
}

fn (mut p Printer) emit_function_body(body mem.NodeId) {
	if body == mem.nil_node_id {
		return
	}
	if p.ctx.kind(body) != .block {
		p.emit_node(body)
		return
	}
	// Match TS7 emitFunctionBody: suppress `{` source map on the block node,
	// while still mapping closing `}` start/end positions.
	p.emit_block_inner(body)
}

fn (mut p Printer) emit_embedded_statement(stmt mem.NodeId) {
	if stmt == mem.nil_node_id {
		return
	}
	if p.ctx.kind(stmt) == .block {
		p.emit_node(stmt)
	} else {
		p.writer.increase_indent()
		p.writer.write_line()
		p.emit_node(stmt)
		p.writer.decrease_indent()
	}
}

fn (mut p Printer) emit_variable_declaration_list(node mem.NodeId) {
	flags := p.ctx.flags(node)
	if (flags & ast.nf_await_using) == ast.nf_await_using {
		p.writer.write('await using ')
	} else if (flags & ast.nf_using) != 0 {
		p.writer.write('using ')
	} else if (flags & ast.nf_const) != 0 {
		p.writer.write('const ')
	} else if (flags & ast.nf_let) != 0 {
		p.writer.write('let ')
	} else {
		p.writer.write('var ')
	}
	p.emit_comma_separated_list(p.ctx.get_list_field_row(node, &ast.slot_declarations))
}

fn (mut p Printer) emit_variable_declaration(node mem.NodeId) {
	p.emit_node(p.ctx.name_of(node))
	if p.ctx.get_node_field_row(node, &ast.slot_exclamation_token) != mem.nil_node_id {
		p.writer.write('!')
	}
	t := p.ctx.type_of(node)
	if t != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(t)
	}
	init := p.ctx.initializer_of(node)
	if init != mem.nil_node_id {
		p.writer.write(' = ')
		p.emit_node(init)
	}
}

fn (mut p Printer) emit_for_statement(node mem.NodeId) {
	p.writer.write('for (')
	init := p.ctx.initializer_of(node)
	if init != mem.nil_node_id {
		p.emit_node(init)
	}
	p.writer.write(';')
	cond := p.ctx.get_node_field_row(node, &ast.slot_condition)
	if cond != mem.nil_node_id {
		p.writer.write_space()
		p.emit_node(cond)
	}
	p.writer.write(';')
	incr := p.ctx.get_node_field_row(node, &ast.slot_incrementor)
	if incr != mem.nil_node_id {
		p.writer.write_space()
		p.emit_node(incr)
	}
	p.writer.write(') ')
	p.emit_embedded_statement(p.ctx.get_node_field_row(node, &ast.slot_statement))
}

fn (mut p Printer) emit_case_block(node mem.NodeId) {
	clauses := p.ctx.list_slice(p.ctx.get_list_field_row(node, &ast.slot_clauses))
	if clauses.len == 0 {
		p.writer.write('{ }')
		return
	}
	p.writer.write('{')
	p.writer.increase_indent()
	for cl in clauses {
		p.writer.write_line()
		p.emit_node(cl)
	}
	p.writer.decrease_indent()
	p.writer.write_line()
	p.writer.write('}')
}

fn (mut p Printer) emit_case_clause_statements(node mem.NodeId) {
	stmts := p.ctx.list_slice(p.ctx.statements_of(node))
	if stmts.len == 0 {
		return
	}
	p.writer.increase_indent()
	for s in stmts {
		if p.ctx.kind(s) == .not_emitted_statement {
			continue
		}
		p.writer.write_line()
		p.emit_node(s)
	}
	p.writer.decrease_indent()
}

fn (mut p Printer) emit_function_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('function')
	if p.ctx.get_node_field_row(node, &ast.slot_asterisk_token) != mem.nil_node_id {
		p.writer.write('*')
	}
	name := p.ctx.name_of(node)
	if name != mem.nil_node_id {
		p.writer.write_space()
		p.emit_node(name)
	} else {
		p.writer.write_space()
	}
	p.emit_type_parameters(p.ctx.type_parameters_of(node))
	p.emit_parameter_list(p.ctx.parameters_of(node))
	ret := p.ctx.type_of(node)
	if ret != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(ret)
	}
	body := p.ctx.body_of(node)
	if body != mem.nil_node_id {
		p.writer.write_space()
		p.emit_function_body(body)
	} else {
		p.writer.write(';')
	}
}

fn (mut p Printer) emit_function_expression(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('function')
	if p.ctx.get_node_field_row(node, &ast.slot_asterisk_token) != mem.nil_node_id {
		p.writer.write('*')
	}
	name := p.ctx.name_of(node)
	if name != mem.nil_node_id {
		p.writer.write_space()
		p.emit_node(name)
	} else {
		p.writer.write_space()
	}
	p.emit_type_parameters(p.ctx.type_parameters_of(node))
	p.emit_parameter_list(p.ctx.parameters_of(node))
	ret := p.ctx.type_of(node)
	if ret != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(ret)
	}
	body := p.ctx.body_of(node)
	if body != mem.nil_node_id {
		p.writer.write_space()
		p.emit_function_body(body)
	}
}

fn (mut p Printer) emit_arrow_function(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.emit_type_parameters(p.ctx.type_parameters_of(node))
	p.emit_parameter_list(p.ctx.parameters_of(node))
	ret := p.ctx.type_of(node)
	if ret != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(ret)
	}
	p.writer.write(' => ')
	body := p.ctx.body_of(node)
	if p.ctx.kind(body) == .object_literal_expression {
		p.writer.write('(')
		p.emit_node(body)
		p.writer.write(')')
	} else if p.ctx.kind(body) == .block {
		p.emit_function_body(body)
	} else {
		p.emit_node(body)
	}
}

fn (mut p Printer) emit_class(node mem.NodeId, is_decl bool) {
	_ = is_decl
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('class')
	name := p.ctx.name_of(node)
	if name != mem.nil_node_id {
		p.writer.write_space()
		p.emit_node(name)
	}
	p.emit_type_parameters(p.ctx.type_parameters_of(node))
	heritage := p.ctx.list_slice(p.ctx.get_list_field_row(node, &ast.slot_heritage_clauses))
	for h in heritage {
		p.writer.write_space()
		p.emit_node(h)
	}
	p.writer.write(' {')
	members := p.ctx.list_slice(p.ctx.members_of(node))
	if members.len > 0 {
		p.writer.increase_indent()
		for m in members {
			if p.ctx.kind(m) == .not_emitted_type_element || p.ctx.kind(m) == .not_emitted_statement {
				continue
			}
			p.writer.write_line()
			p.emit_node(m)
		}
		p.writer.decrease_indent()
		p.writer.write_line()
	}
	p.writer.write('}')
}

fn (mut p Printer) emit_property_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.emit_node(p.ctx.name_of(node))
	pf := p.ctx.get_node_field_row(node, &ast.slot_postfix_token)
	if pf != mem.nil_node_id {
		p.writer.write(ast.token_to_string(p.ctx.kind(pf)))
	}
	t := p.ctx.type_of(node)
	if t != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(t)
	}
	init := p.ctx.initializer_of(node)
	if init != mem.nil_node_id {
		p.writer.write(' = ')
		p.emit_node(init)
	}
	p.writer.write(';')
}

fn (mut p Printer) emit_method_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	if p.ctx.get_node_field_row(node, &ast.slot_asterisk_token) != mem.nil_node_id {
		p.writer.write('*')
	}
	p.emit_node(p.ctx.name_of(node))
	if p.ctx.get_node_field_row(node, &ast.slot_question_token) != mem.nil_node_id {
		p.writer.write('?')
	}
	p.emit_type_parameters(p.ctx.type_parameters_of(node))
	p.emit_parameter_list(p.ctx.parameters_of(node))
	ret := p.ctx.type_of(node)
	if ret != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(ret)
	}
	body := p.ctx.body_of(node)
	if body != mem.nil_node_id {
		p.writer.write_space()
		p.emit_function_body(body)
	} else {
		p.writer.write(';')
	}
}

fn (mut p Printer) emit_constructor(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('constructor')
	p.emit_parameter_list(p.ctx.parameters_of(node))
	body := p.ctx.body_of(node)
	if body != mem.nil_node_id {
		p.writer.write_space()
		p.emit_function_body(body)
	} else {
		p.writer.write(';')
	}
}

fn (mut p Printer) emit_accessor(node mem.NodeId, is_get bool) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write(if is_get { 'get ' } else { 'set ' })
	p.emit_node(p.ctx.name_of(node))
	p.emit_parameter_list(p.ctx.parameters_of(node))
	ret := p.ctx.type_of(node)
	if ret != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(ret)
	}
	body := p.ctx.body_of(node)
	if body != mem.nil_node_id {
		p.writer.write_space()
		p.emit_function_body(body)
	} else {
		p.writer.write(';')
	}
}

fn (mut p Printer) emit_heritage_clause(node mem.NodeId) {
	kw := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_token))) }
	p.writer.write(ast.token_to_string(kw))
	p.writer.write_space()
	p.emit_comma_separated_list(p.ctx.get_list_field_row(node, &ast.slot_types))
}

fn (mut p Printer) emit_parameter(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	if p.ctx.get_node_field_row(node, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
		p.writer.write('...')
	}
	p.emit_node(p.ctx.name_of(node))
	if p.ctx.get_node_field_row(node, &ast.slot_question_token) != mem.nil_node_id {
		p.writer.write('?')
	}
	t := p.ctx.type_of(node)
	if t != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(t)
	}
	init := p.ctx.initializer_of(node)
	if init != mem.nil_node_id {
		p.writer.write(' = ')
		p.emit_node(init)
	}
}

fn (mut p Printer) emit_parameter_list(params mem.NodeListId) {
	p.writer.write('(')
	p.emit_comma_separated_list(params)
	p.writer.write(')')
}

fn (mut p Printer) emit_type_parameter(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.emit_node(p.ctx.name_of(node))
	c := p.ctx.get_node_field_row(node, &ast.slot_constraint)
	if c != mem.nil_node_id {
		p.writer.write(' extends ')
		p.emit_node(c)
	}
	d := p.ctx.get_node_field_row(node, &ast.slot_default_type)
	if d != mem.nil_node_id {
		p.writer.write(' = ')
		p.emit_node(d)
	}
}

fn (mut p Printer) emit_type_parameters(tparams mem.NodeListId) {
	if p.ctx.list_len(tparams) == 0 {
		return
	}
	p.writer.write('<')
	p.emit_comma_separated_list(tparams)
	p.writer.write('>')
}

fn (mut p Printer) emit_type_arguments(targs mem.NodeListId) {
	if p.ctx.list_len(targs) == 0 {
		return
	}
	p.writer.write('<')
	p.emit_comma_separated_list(targs)
	p.writer.write('>')
}

fn (mut p Printer) emit_interface_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('interface ')
	p.emit_node(p.ctx.name_of(node))
	p.emit_type_parameters(p.ctx.type_parameters_of(node))
	heritage := p.ctx.list_slice(p.ctx.get_list_field_row(node, &ast.slot_heritage_clauses))
	for h in heritage {
		p.writer.write_space()
		p.emit_node(h)
	}
	p.writer.write(' {')
	members := p.ctx.list_slice(p.ctx.members_of(node))
	if members.len > 0 {
		p.writer.increase_indent()
		for m in members {
			p.writer.write_line()
			p.emit_node(m)
		}
		p.writer.decrease_indent()
		p.writer.write_line()
	}
	p.writer.write('}')
}

fn (mut p Printer) emit_type_alias_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('type ')
	p.emit_node(p.ctx.name_of(node))
	p.emit_type_parameters(p.ctx.type_parameters_of(node))
	p.writer.write(' = ')
	p.emit_node(p.ctx.type_of(node))
	p.writer.write(';')
}

fn (mut p Printer) emit_enum_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('enum ')
	p.emit_node(p.ctx.name_of(node))
	p.writer.write(' {')
	members := p.ctx.list_slice(p.ctx.members_of(node))
	if members.len > 0 {
		p.writer.increase_indent()
		for i, m in members {
			p.writer.write_line()
			p.emit_node(m)
			if i + 1 < members.len || p.is_dts {
				p.writer.write(',')
			}
		}
		p.writer.decrease_indent()
		p.writer.write_line()
	}
	p.writer.write('}')
}

fn (mut p Printer) emit_enum_member(node mem.NodeId) {
	p.emit_node(p.ctx.name_of(node))
	init := p.ctx.initializer_of(node)
	if init != mem.nil_node_id {
		p.writer.write(' = ')
		p.emit_node(init)
	}
}

fn (mut p Printer) emit_module_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	kw := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_keyword))) }
	name := p.ctx.name_of(node)
	if (p.ctx.flags(node) & ast.nf_nested_namespace) != 0 {
		p.writer.write('.')
	} else if kw == .module_keyword || p.ctx.kind(name) == .string_literal {
		p.writer.write('module ')
	} else {
		p.writer.write('namespace ')
	}
	p.emit_node(name)
	body := p.ctx.body_of(node)
	if body == mem.nil_node_id {
		p.writer.write(';')
	} else if p.ctx.kind(body) == .module_declaration {
		p.emit_node(body)
	} else {
		p.writer.write_space()
		p.emit_node(body)
	}
}

fn (mut p Printer) emit_import_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('import ')
	ic := p.ctx.get_node_field_row(node, &ast.slot_import_clause)
	if ic != mem.nil_node_id {
		p.emit_node(ic)
		p.writer.write(' from ')
	}
	p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_module_specifier))
	attrs := p.ctx.get_node_field_row(node, &ast.slot_attributes)
	if attrs != mem.nil_node_id {
		p.writer.write_space()
		p.emit_node(attrs)
	}
	p.writer.write(';')
}

fn (mut p Printer) emit_import_clause(node mem.NodeId) {
	pm := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_phase_modifier))) }
	if pm == .type_keyword {
		p.writer.write('type ')
	} else if pm == .defer_keyword {
		p.writer.write('defer ')
	}
	name := p.ctx.name_of(node)
	bindings := p.ctx.get_node_field_row(node, &ast.slot_named_bindings)
	if name != mem.nil_node_id {
		p.emit_node(name)
		if bindings != mem.nil_node_id {
			p.writer.write(', ')
		}
	}
	if bindings != mem.nil_node_id {
		p.emit_node(bindings)
	}
}

fn (mut p Printer) emit_named_imports_or_exports(node mem.NodeId, is_import bool) {
	_ = is_import
	elems := p.ctx.elements_of(node)
	if p.ctx.list_len(elems) == 0 {
		p.writer.write('{ }')
		return
	}
	p.writer.write('{ ')
	p.emit_comma_separated_list(elems)
	p.writer.write(' }')
}

fn (mut p Printer) emit_import_or_export_specifier(node mem.NodeId) {
	if p.ctx.has_bit(node, ast.nb_is_type_only) {
		p.writer.write('type ')
	}
	prop_name := p.ctx.get_node_field_row(node, &ast.slot_property_name)
	name := p.ctx.name_of(node)
	if prop_name != mem.nil_node_id {
		p.emit_node(prop_name)
		p.writer.write(' as ')
	}
	p.emit_node(name)
}

fn (mut p Printer) emit_import_equals_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	p.writer.write('import ')
	if p.ctx.has_bit(node, ast.nb_is_type_only) {
		p.writer.write('type ')
	}
	p.emit_node(p.ctx.name_of(node))
	p.writer.write(' = ')
	p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_module_reference))
	p.writer.write(';')
}

fn (mut p Printer) emit_export_declaration(node mem.NodeId) {
	p.emit_modifiers(p.ctx.modifiers_of(node))
	if !p.ctx.has_modifier(node, ast.mf_export) {
		p.writer.write('export ')
	}
	if p.ctx.has_bit(node, ast.nb_is_type_only) {
		p.writer.write('type ')
	}
	clause := p.ctx.get_node_field_row(node, &ast.slot_export_clause)
	if clause != mem.nil_node_id {
		p.emit_node(clause)
	} else {
		p.writer.write('*')
	}
	mod_spec := p.ctx.get_node_field_row(node, &ast.slot_module_specifier)
	if mod_spec != mem.nil_node_id {
		p.writer.write(' from ')
		p.emit_node(mod_spec)
		attrs := p.ctx.get_node_field_row(node, &ast.slot_attributes)
		if attrs != mem.nil_node_id {
			p.writer.write_space()
			p.emit_node(attrs)
		}
	}
	p.writer.write(';')
}

fn (mut p Printer) emit_export_assignment(node mem.NodeId) {
	p.writer.write('export ')
	if p.ctx.has_bit(node, ast.nb_is_export_equals) {
		p.writer.write('= ')
	} else {
		p.writer.write('default ')
	}
	p.emit_node(p.ctx.expression_of(node))
	p.writer.write(';')
}

fn (mut p Printer) emit_import_attributes(node mem.NodeId) {
	kw := unsafe { ast.SyntaxKind(u16(p.ctx.get_field_row(node, &ast.slot_token))) }
	if kw == .assert_keyword {
		p.writer.write('assert { ')
	} else {
		p.writer.write('with { ')
	}
	mut attrs := p.ctx.get_list_field_row(node, &ast.slot_attributes)
	if attrs <= mem.empty_node_list_id {
		attrs = p.ctx.elements_of(node)
	}
	p.emit_comma_separated_list(attrs)
	p.writer.write(' }')
}

fn (mut p Printer) emit_array_literal(node mem.NodeId) {
	elems := p.ctx.list_slice(p.ctx.elements_of(node))
	p.writer.write('[')
	for i, el in elems {
		if i > 0 {
			p.writer.write(', ')
		}
		p.emit_node(el)
	}
	// Preserve trailing comma for trailing omitted_expression
	if elems.len > 0 && p.ctx.kind(elems[elems.len - 1]) == .omitted_expression {
		p.writer.write(',')
	}
	p.writer.write(']')
}

fn (mut p Printer) emit_object_literal(node mem.NodeId) {
	props := p.ctx.list_slice(p.ctx.properties_of(node))
	if props.len == 0 {
		p.writer.write('{}')
		return
	}
	multi := p.ctx.has_bit(node, ast.nb_multi_line) && props.len > 1
	if !multi {
		p.writer.write('{ ')
		for i, pr in props {
			if i > 0 {
				p.writer.write(', ')
			}
			p.emit_node(pr)
		}
		p.writer.write(' }')
		return
	}
	p.writer.write('{')
	p.writer.increase_indent()
	for i, pr in props {
		p.writer.write_line()
		p.emit_node(pr)
		if i + 1 < props.len {
			p.writer.write(',')
		}
	}
	p.writer.decrease_indent()
	p.writer.write_line()
	p.writer.write('}')
}

fn (mut p Printer) emit_property_access(node mem.NodeId) {
	expr := p.ctx.expression_of(node)
	qdot := p.ctx.get_node_field_row(node, &ast.slot_question_dot_token)
	if p.ctx.kind(expr) == .numeric_literal {
		p.writer.write('(')
		p.emit_node(expr)
		p.writer.write(')')
	} else {
		p.emit_node(expr)
	}
	if qdot != mem.nil_node_id {
		p.writer.write('?.')
	} else {
		p.writer.write('.')
	}
	p.emit_node(p.ctx.name_of(node))
}

fn (mut p Printer) emit_element_access(node mem.NodeId) {
	p.emit_node(p.ctx.expression_of(node))
	if p.ctx.get_node_field_row(node, &ast.slot_question_dot_token) != mem.nil_node_id {
		p.writer.write('?.')
	}
	p.writer.write('[')
	p.emit_node(p.ctx.get_node_field_row(node, &ast.slot_argument_expression))
	p.writer.write(']')
}

fn (mut p Printer) emit_call_expression(node mem.NodeId) {
	indirect := (p.ctx.emit_flags(node) & ef_indirect_call) != 0
	if indirect {
		p.writer.write('(0, ')
	}
	p.emit_node(p.ctx.expression_of(node))
	if indirect {
		p.writer.write(')')
	}
	if p.ctx.get_node_field_row(node, &ast.slot_question_dot_token) != mem.nil_node_id {
		p.writer.write('?.')
	}
	p.emit_type_arguments(p.ctx.type_arguments_of(node))
	p.emit_argument_list(p.ctx.arguments_of(node))
}

fn (mut p Printer) emit_argument_list(args mem.NodeListId) {
	p.writer.write('(')
	p.emit_comma_separated_list(args)
	p.writer.write(')')
}

fn (mut p Printer) emit_binary_expression(node mem.NodeId) {
	left := p.ctx.get_node_field_row(node, &ast.slot_left)
	op_node := p.ctx.get_node_field_row(node, &ast.slot_operator_token)
	right := p.ctx.get_node_field_row(node, &ast.slot_right)
	op_kind := p.ctx.kind(op_node)
	p.emit_node(left)
	if op_kind == .comma_token {
		p.writer.write(', ')
	} else {
		p.writer.write_space()
		p.writer.write(ast.token_to_string(op_kind))
		p.writer.write_space()
	}
	p.emit_node(right)
}

fn (mut p Printer) emit_binding_pattern(node mem.NodeId, is_obj bool) {
	p.writer.write(if is_obj { '{ ' } else { '[' })
	p.emit_comma_separated_list(p.ctx.elements_of(node))
	p.writer.write(if is_obj { ' }' } else { ']' })
}

fn (mut p Printer) emit_binding_element(node mem.NodeId) {
	if p.ctx.get_node_field_row(node, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
		p.writer.write('...')
	}
	prop_name := p.ctx.get_node_field_row(node, &ast.slot_property_name)
	name := p.ctx.name_of(node)
	if prop_name != mem.nil_node_id {
		p.emit_node(prop_name)
		p.writer.write(': ')
	}
	p.emit_node(name)
	init := p.ctx.initializer_of(node)
	if init != mem.nil_node_id {
		p.writer.write(' = ')
		p.emit_node(init)
	}
}

fn (mut p Printer) emit_jsx_children(children mem.NodeListId) {
	items := p.ctx.list_slice(children)
	for ch in items {
		p.emit_node(ch)
	}
}

fn (mut p Printer) emit_type_literal(node mem.NodeId) {
	members := p.ctx.list_slice(p.ctx.members_of(node))
	if members.len == 0 {
		p.writer.write('{}')
		return
	}
	ef := p.ctx.emit_flags(node)
	multi := (ef & ef_multi_line) != 0 || p.ctx.has_bit(node, ast.nb_multi_line)
		|| (p.is_dts && is_synthetic_node_id(node) && p.ctx.source_map_range(node).pos < 0
			&& (ef & ef_single_line) == 0)
	if !multi {
		p.writer.write('{ ')
		for i, m in members {
			if i > 0 {
				p.writer.write_space()
			}
			p.emit_node(m)
		}
		p.writer.write(' }')
		return
	}
	p.writer.write('{')
	p.writer.increase_indent()
	for m in members {
		p.writer.write_line()
		p.emit_node(m)
	}
	p.writer.decrease_indent()
	p.writer.write_line()
	p.writer.write('}')
}

fn (mut p Printer) emit_mapped_type(node mem.NodeId) {
	p.writer.write('{ ')
	rt := p.ctx.get_node_field_row(node, &ast.slot_readonly_token)
	if rt != mem.nil_node_id {
		rk := p.ctx.kind(rt)
		if rk == .plus_token {
			p.writer.write('+readonly ')
		} else if rk == .minus_token {
			p.writer.write('-readonly ')
		} else {
			p.writer.write('readonly ')
		}
	}
	p.writer.write('[')
	tp := p.ctx.get_node_field_row(node, &ast.slot_type_parameter)
	p.emit_node(p.ctx.name_of(tp))
	c := p.ctx.get_node_field_row(tp, &ast.slot_constraint)
	if c != mem.nil_node_id {
		p.writer.write(' in ')
		p.emit_node(c)
	}
	nt := p.ctx.get_node_field_row(node, &ast.slot_name_type)
	if nt != mem.nil_node_id {
		p.writer.write(' as ')
		p.emit_node(nt)
	}
	p.writer.write(']')
	qt := p.ctx.get_node_field_row(node, &ast.slot_question_token)
	if qt != mem.nil_node_id {
		qk := p.ctx.kind(qt)
		if qk == .plus_token {
			p.writer.write('+?')
		} else if qk == .minus_token {
			p.writer.write('-?')
		} else {
			p.writer.write('?')
		}
	}
	t := p.ctx.type_of(node)
	if t != mem.nil_node_id {
		p.writer.write(': ')
		p.emit_node(t)
	}
	p.writer.write('; }')
}

fn (mut p Printer) emit_comma_separated_list(list_id mem.NodeListId) {
	p.emit_delimited_list(list_id, ', ')
}

fn (mut p Printer) emit_delimited_list(list_id mem.NodeListId, sep string) {
	items := p.ctx.list_slice(list_id)
	for i, item in items {
		if i > 0 {
			p.writer.write(sep)
		}
		p.emit_node(item)
	}
}
