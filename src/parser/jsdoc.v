module parser

import ast
import mem
import scanner

// ── JSDoc Comment & Tag Parsing ───────────────────────────────────────────────

@[direct_array_access]
fn append_buf_range(mut dst []u8, src []u8, start int, end_pos int) {
	if end_pos <= start || start < 0 || end_pos > src.len {
		return
	}
	if dst.len > 0 {
		dst << ` `
	}
	for i in start .. end_pos {
		dst << src[i]
	}
}

fn buf_to_owned_string(buf []u8) string {
	if buf.len == 0 {
		return ''
	}
	return buf.bytestr()
}

fn (mut p Parser) parse_preceding_jsdoc_comments() []mem.NodeId {
	if !p.sc.has_preceding_jsdoc_comment() {
		return []mem.NodeId{}
	}
	full_start := int(p.sc.token_full_start())
	scanner.collect_leading_comment_ranges(p.source_text, full_start, mut p.jsdoc_ranges_scratch)
	if p.jsdoc_ranges_scratch.len == 0 {
		return []mem.NodeId{}
	}
	mut small := [4]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	// Copy matching JSDoc spans first, because parse_jsdoc_comment reuses scanner state
	for i in 0 .. p.jsdoc_ranges_scratch.len {
		cr := p.jsdoc_ranges_scratch[i]
		if cr.kind == .multi_line_comment_trivia {
			cstart := int(cr.pos)
			cend := int(cr.end)
			if cstart + 3 <= cend && p.source_text[cstart] == `/`
				&& p.source_text[cstart + 1] == `*` && p.source_text[cstart + 2] == `*`
				&& (cstart + 3 == cend || p.source_text[cstart + 3] != `/`) {
				// Store packed span in p.list_scratch temporarily so jsdoc_ranges_scratch stays safe
				p.push_scratch(mem.NodeId(cstart))
				p.push_scratch(mem.NodeId(cend))
			}
		}
	}
	span_end := p.list_scratch.len
	if span_end == scratch_base {
		return []mem.NodeId{}
	}
	mut idx := scratch_base
	for idx < span_end {
		cstart := int(p.list_scratch[idx])
		cend := int(p.list_scratch[idx + 1])
		idx += 2
		jd := p.parse_jsdoc_comment(cstart, cend)
		if count < 4 {
			small[count] = jd
		} else {
			if count == 4 {
				for k in 0 .. 4 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(jd)
		}
		count++
	}
	mut res := []mem.NodeId{len: count}
	if count <= 4 {
		for k in 0 .. count {
			res[k] = small[k]
		}
	} else {
		for k in 0 .. count {
			res[k] = p.list_scratch[span_end + k]
		}
	}
	p.trim_scratch(scratch_base)
	return res
}

// parse_jsdoc_comment parses a JSDoc comment span [start..end) into a `.js_doc` AST node.
pub fn (mut p Parser) parse_jsdoc_comment(start int, end int) mem.NodeId {
	saved_snap := p.save_snapshot()
	saved_ctx := p.set_context_flag(true, ast.nf_jsdoc)
	p.sc.set_text(p.source_text, start, end - start)
	p.sc.state.skip_jsdoc_leading_asterisks = 1
	p.next_jsdoc_token()

	// Skip opening '/**'
	if p.token == .slash_token {
		p.next_jsdoc_token()
	}
	for p.token == .asterisk_token {
		p.next_jsdoc_token()
	}

	p.jsdoc_text_buf.clear()
	mut small_tags := [8]mem.NodeId{}
	mut tag_count := 0
	scratch_base := p.list_scratch.len

	for p.token != .end_of_file {
		// Detect end of comment '*/'
		if p.token == .asterisk_token && p.sc.token_end() < end
			&& p.source_text[p.sc.token_end()] == `/` {
			break
		}
		if p.token == .at_token {
			tag := p.parse_jsdoc_tag(end)
			if tag_count < 8 {
				small_tags[tag_count] = tag
			} else {
				if tag_count == 8 {
					for k in 0 .. 8 {
						p.push_scratch(small_tags[k])
					}
				}
				p.push_scratch(tag)
			}
			tag_count++
			continue
		}
		if p.token != .new_line_trivia && p.token != .asterisk_token {
			ts := p.sc.token_start()
			te := p.sc.token_end()
			if te > ts {
				append_buf_range(mut p.jsdoc_text_buf, p.sc.buf, ts, te)
			}
		}
		p.next_jsdoc_token()
	}

	tag_list := if tag_count == 0 {
		mem.nil_node_list_id
	} else if tag_count == 1 {
		p.factory.new_node_list_1(small_tags[0], i32(start), i32(end))
	} else if tag_count <= 8 {
		p.factory.new_node_list_ptr(&small_tags[0], tag_count, i32(start), i32(end))
	} else {
		tl := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], tag_count, i32(start),
			i32(end))
		p.trim_scratch(scratch_base)
		tl
	}
	mut comment_nodes := mem.nil_node_list_id
	if p.jsdoc_text_buf.len > 0 {
		jtxt := p.factory.alloc(.jsdoc_text, ast.nb_none, ast.nf_jsdoc, i32(start), i32(end))
		tidx := p.tree.add_text(buf_to_owned_string(p.jsdoc_text_buf))
		p.tree.set_field_row(jtxt, &ast.slot_comment_texts, tidx)
		comment_nodes = p.factory.new_node_list_1(jtxt, i32(start), i32(end))
	}
	id := p.factory.alloc(.jsdoc, ast.nb_none, ast.nf_jsdoc, i32(start), i32(end))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment_nodes))
	p.tree.set_field_row(id, &ast.slot_tags, u32(tag_list))
	p.factory.set_list_parents(comment_nodes, id)
	p.factory.set_list_parents(tag_list, id)

	p.context_flags = saved_ctx
	p.sc.set_text(p.source_text, 0, p.source_text.len)
	p.restore_jsdoc_snapshot(saved_snap)
	return id
}

fn (mut p Parser) next_jsdoc_token() ast.SyntaxKind {
	p.token = p.sc.scan_jsdoc_token()
	return p.token
}

fn (mut p Parser) parse_jsdoc_tag(comment_end int) mem.NodeId {
	pos := p.node_pos()
	p.next_jsdoc_token() // consume '@'
	tag_name_node := p.parse_jsdoc_tag_name()
	tag_str := p.tree.identifier_text(tag_name_node)

	tag := match tag_str {
		'param', 'arg', 'argument' {
			p.parse_jsdoc_parameter_or_property_tag(.jsdoc_parameter_tag, pos, tag_name_node,
				comment_end)
		}
		'property', 'prop' {
			p.parse_jsdoc_parameter_or_property_tag(.jsdoc_property_tag, pos, tag_name_node,
				comment_end)
		}
		'type' {
			p.parse_jsdoc_simple_type_tag(.jsdoc_type_tag, pos, tag_name_node, comment_end)
		}
		'return', 'returns' {
			p.parse_jsdoc_simple_type_tag(.jsdoc_return_tag, pos, tag_name_node, comment_end)
		}
		'satisfies' {
			p.parse_jsdoc_simple_type_tag(.jsdoc_satisfies_tag, pos, tag_name_node, comment_end)
		}
		'this' {
			p.parse_jsdoc_simple_type_tag(.jsdoc_this_tag, pos, tag_name_node, comment_end)
		}
		'throws' {
			p.parse_jsdoc_simple_type_tag(.jsdoc_throws_tag, pos, tag_name_node, comment_end)
		}
		'template' {
			p.parse_jsdoc_template_tag(pos, tag_name_node, comment_end)
		}
		'typedef' {
			p.parse_jsdoc_typedef_tag(pos, tag_name_node, comment_end)
		}
		'callback' {
			p.parse_jsdoc_callback_tag(pos, tag_name_node, comment_end)
		}
		'overload' {
			p.parse_jsdoc_overload_tag(pos, tag_name_node, comment_end)
		}
		'import' {
			p.parse_jsdoc_import_tag(pos, tag_name_node, comment_end)
		}
		'augments', 'extends' {
			p.parse_jsdoc_heritage_tag(.jsdoc_augments_tag, pos, tag_name_node, comment_end)
		}
		'implements' {
			p.parse_jsdoc_heritage_tag(.jsdoc_implements_tag, pos, tag_name_node, comment_end)
		}
		'deprecated' {
			p.has_deprecated_tag = true
			p.parse_jsdoc_basic_tag(.jsdoc_deprecated_tag, pos, tag_name_node, comment_end)
		}
		'public' {
			p.parse_jsdoc_basic_tag(.jsdoc_public_tag, pos, tag_name_node, comment_end)
		}
		'private' {
			p.parse_jsdoc_basic_tag(.jsdoc_private_tag, pos, tag_name_node, comment_end)
		}
		'protected' {
			p.parse_jsdoc_basic_tag(.jsdoc_protected_tag, pos, tag_name_node, comment_end)
		}
		'readonly' {
			p.parse_jsdoc_basic_tag(.jsdoc_readonly_tag, pos, tag_name_node, comment_end)
		}
		'override' {
			p.parse_jsdoc_basic_tag(.jsdoc_override_tag, pos, tag_name_node, comment_end)
		}
		'see' {
			p.parse_jsdoc_basic_tag(.jsdoc_see_tag, pos, tag_name_node, comment_end)
		}
		else {
			p.parse_jsdoc_basic_tag(.jsdoc_unknown_tag, pos, tag_name_node, comment_end)
		}
	}
	return tag
}

fn (mut p Parser) parse_jsdoc_tag_name() mem.NodeId {
	pos := p.node_pos()
	if p.token == .identifier || ast.is_keyword_kind(p.token) {
		mut atom := p.sc.token_atom()
		if atom == mem.empty_atom_id {
			atom = p.tree.intern_atom(ast.token_to_string(p.token))
		}
		p.next_jsdoc_token()
		return p.finish_node(p.factory.new_identifier(atom, pos, pos, ast.nf_jsdoc), pos)
	}
	return p.finish_node_with_end(p.factory.new_identifier(mem.empty_atom_id, pos, pos, ast.nf_jsdoc),
		pos, pos)
}

fn (mut p Parser) skip_jsdoc_line_breaks_and_stars() {
	for p.token == .new_line_trivia || p.token == .asterisk_token {
		if p.token == .asterisk_token && p.sc.token_end() < p.sc.end
			&& p.source_text[p.sc.token_end()] == `/` {
			break
		}
		p.next_jsdoc_token()
	}
}

fn (mut p Parser) parse_jsdoc_type_expression_if_present() mem.NodeId {
	if p.token != .open_brace_token {
		return mem.nil_node_id
	}
	pos := p.node_pos()
	p.next_token() // switch to standard TS scanner inside `{ ... }`
	t := p.parse_jsdoc_type()
	p.parse_optional(.close_brace_token)
	id := p.factory.alloc(.jsdoc_type_expression, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_type, u32(t))
	p.factory.set_parent_if_needed(t, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_type() mem.NodeId {
	pos := p.node_pos()
	if p.token == .asterisk_token {
		p.next_token()
		return p.finish_node(p.factory.alloc(.jsdoc_all_type, ast.nb_none, ast.nf_jsdoc, pos, pos),
			pos)
	}
	if p.token == .question_token {
		p.next_token()
		inner := if p.token != .close_brace_token && p.token != .comma_token {
			p.parse_jsdoc_type()
		} else {
			mem.nil_node_id
		}
		id := p.factory.alloc(.jsdoc_nullable_type, ast.nb_none, ast.nf_jsdoc, pos, pos)
		p.tree.set_field_row(id, &ast.slot_type, u32(inner))
		p.factory.set_parent_if_needed(inner, id)
		return p.finish_node(id, pos)
	}
	if p.token == .exclamation_token {
		p.next_token()
		inner := p.parse_jsdoc_type()
		id := p.factory.alloc(.jsdoc_non_nullable_type, ast.nb_none, ast.nf_jsdoc, pos, pos)
		p.tree.set_field_row(id, &ast.slot_type, u32(inner))
		p.factory.set_parent_if_needed(inner, id)
		return p.finish_node(id, pos)
	}
	if p.token == .dot_dot_dot_token {
		p.next_token()
		inner := p.parse_jsdoc_type()
		id := p.factory.alloc(.jsdoc_variadic_type, ast.nb_none, ast.nf_jsdoc, pos, pos)
		p.tree.set_field_row(id, &ast.slot_type, u32(inner))
		p.factory.set_parent_if_needed(inner, id)
		return p.finish_node(id, pos)
	}
	mut t := p.parse_type()
	if p.token == .equals_token {
		p.next_token()
		id := p.factory.alloc(.jsdoc_optional_type, ast.nb_none, ast.nf_jsdoc, pos, pos)
		p.tree.set_field_row(id, &ast.slot_type, u32(t))
		p.factory.set_parent_if_needed(t, id)
		t = p.finish_node(id, pos)
	}
	return t
}

fn (mut p Parser) parse_jsdoc_trailing_comment(comment_end int) mem.NodeListId {
	pos := p.node_pos()
	p.jsdoc_trail_buf.clear()
	for p.token != .end_of_file && p.token != .at_token {
		if p.token == .asterisk_token && p.sc.token_end() < comment_end
			&& p.source_text[p.sc.token_end()] == `/` {
			break
		}
		if p.token == .new_line_trivia {
			p.next_jsdoc_token()
			if p.token == .asterisk_token {
				if p.sc.token_end() < comment_end && p.source_text[p.sc.token_end()] == `/` {
					break
				}
				p.next_jsdoc_token()
			}
			continue
		}
		ts := p.sc.token_start()
		te := p.sc.token_end()
		if te > ts {
			append_buf_range(mut p.jsdoc_trail_buf, p.sc.buf, ts, te)
		}
		p.next_jsdoc_token()
	}
	if p.jsdoc_trail_buf.len == 0 {
		return mem.nil_node_list_id
	}
	jtxt := p.factory.alloc(.jsdoc_text, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(jtxt, &ast.slot_comment_texts,
		p.tree.add_text(buf_to_owned_string(p.jsdoc_trail_buf)))
	return p.factory.new_node_list_1(jtxt, pos, i32(p.sc.token_full_start()))
}

fn (mut p Parser) parse_jsdoc_basic_tag(kind ast.SyntaxKind, pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_simple_type_tag(kind ast.SyntaxKind, pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	type_expr := p.parse_jsdoc_type_expression_if_present()
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_type_expression, u32(type_expr))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(type_expr, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_parameter_or_property_tag(kind ast.SyntaxKind, pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	mut type_expr := p.parse_jsdoc_type_expression_if_present()
	is_name_first := type_expr == mem.nil_node_id
	mut is_bracketed := false
	mut bracket_name_start := i32(0)
	if p.token == .open_bracket_token {
		is_bracketed = true
		p.next_jsdoc_token()
		bracket_name_start = i32(p.sc.token_start())
	}
	mut name := p.parse_jsdoc_entity_name()
	if is_bracketed {
		// Capture full bracketed non-identifier names (e.g. `[data-test-name]`, `[props-like]`)
		// before `=` or `]`, then skip any optional default value (`[x = default]`) until `]`.
		mut bracket_name_end := bracket_name_start
		mut has_non_ident_segment := false
		for p.token != .close_bracket_token && p.token != .equals_token
			&& p.token != .end_of_file && p.token != .new_line_trivia && p.token != .at_token {
			if p.token == .asterisk_token && p.sc.token_end() < comment_end
				&& p.source_text[p.sc.token_end()] == `/` {
				break
			}
			has_non_ident_segment = true
			bracket_name_end = i32(p.sc.token_end())
			p.next_jsdoc_token()
		}
		if has_non_ident_segment && bracket_name_end > bracket_name_start {
			full_name := p.source_text[int(bracket_name_start)..int(bracket_name_end)]
			name = p.finish_node_with_end(p.factory.new_identifier_str(full_name,
				bracket_name_start, bracket_name_end, ast.nf_jsdoc), bracket_name_start,
				bracket_name_end)
		}
		for p.token != .close_bracket_token && p.token != .end_of_file
			&& p.token != .new_line_trivia && p.token != .at_token {
			if p.token == .asterisk_token && p.sc.token_end() < comment_end
				&& p.source_text[p.sc.token_end()] == `/` {
				break
			}
			p.next_jsdoc_token()
		}
		if p.token == .close_bracket_token {
			p.next_jsdoc_token()
		}
	}
	if is_name_first && p.token == .open_brace_token {
		type_expr = p.parse_jsdoc_type_expression_if_present()
	}
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	cls := if is_name_first {
		ast.class_jsdoc_param_name_first
	} else {
		ast.class_jsdoc_param_type_first
	}
	bits := if is_bracketed { ast.nb_is_bracketed } else { ast.nb_none }
	id := p.factory.alloc_with_class(kind, cls, bits, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_type_expression, u32(type_expr))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(type_expr, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_entity_name() mem.NodeId {
	pos := p.node_pos()
	mut name := p.parse_jsdoc_tag_name()
	for p.token == .dot_token {
		p.next_jsdoc_token()
		right := p.parse_jsdoc_tag_name()
		name = p.finish_node(p.factory.new_qualified_name(name, right, pos, pos, ast.nf_jsdoc),
			pos)
	}
	return name
}

fn (mut p Parser) parse_jsdoc_template_tag(pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	constraint := p.parse_jsdoc_type_expression_if_present()
	mut small_tp := [4]mem.NodeId{}
	mut tp_count := 0
	scratch_base := p.list_scratch.len
	tpos := p.node_pos()
	for p.token == .identifier || ast.is_keyword_kind(p.token) {
		tp_pos := p.node_pos()
		tp_name := p.parse_jsdoc_tag_name()
		tp := p.finish_node(p.factory.new_type_parameter_declaration(mem.nil_node_list_id,
			tp_name, mem.nil_node_id, mem.nil_node_id, tp_pos, tp_pos, ast.nf_jsdoc), tp_pos)
		if tp_count < 4 {
			small_tp[tp_count] = tp
		} else {
			if tp_count == 4 {
				for k in 0 .. 4 {
					p.push_scratch(small_tp[k])
				}
			}
			p.push_scratch(tp)
		}
		tp_count++
		if p.token == .comma_token {
			p.next_jsdoc_token()
			continue
		}
		break
	}
	tp_end := i32(p.sc.token_full_start())
	tp_list := if tp_count == 0 {
		p.factory.new_empty_node_list(tpos, tp_end)
	} else if tp_count == 1 {
		p.factory.new_node_list_1(small_tp[0], tpos, tp_end)
	} else if tp_count <= 4 {
		p.factory.new_node_list_ptr(&small_tp[0], tp_count, tpos, tp_end)
	} else {
		tpl := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], tp_count, tpos, tp_end)
		p.trim_scratch(scratch_base)
		tpl
	}
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(.jsdoc_template_tag, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_constraint, u32(constraint))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tp_list))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(constraint, id)
	p.factory.set_list_parents(tp_list, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_typedef_tag(pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	type_expr := p.parse_jsdoc_type_expression_if_present()
	name := p.parse_jsdoc_entity_name()
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(.jsdoc_typedef_tag, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_type_expression, u32(type_expr))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(type_expr, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_callback_tag(pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	name := p.parse_jsdoc_entity_name()
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(.jsdoc_callback_tag, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_overload_tag(pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	type_expr := p.parse_jsdoc_type_expression_if_present()
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(.jsdoc_overload_tag, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_type_expression, u32(type_expr))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(type_expr, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_import_tag(pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	// Parse `@import { Foo } from "mod"` — parse_jsdoc_tag_name already advanced p.token to the start of the clause.
	for p.token == .new_line_trivia {
		p.next_jsdoc_token()
		if p.token == .asterisk_token && p.sc.token_end() < comment_end
			&& p.source_text[p.sc.token_end()] != `/` {
			p.next_jsdoc_token()
		}
	}
	if p.token == .jsdoc_comment_text_token {
		p.sc.reset_state(p.sc.token_start())
		p.next_token()
	}
	clause := if p.token != .from_keyword && p.token != .string_literal {
		p.parse_import_clause()
	} else {
		mem.nil_node_id
	}
	mut mod_spec := mem.nil_node_id
	if p.parse_optional(.from_keyword) && p.token == .string_literal {
		mod_spec = p.parse_literal_node(.string_literal)
		p.push_import(mod_spec)
	} else if p.token == .string_literal {
		mod_spec = p.parse_literal_node(.string_literal)
		p.push_import(mod_spec)
	}
	attrs := p.parse_import_attributes()
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(.jsdoc_import_tag, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_import_clause, u32(clause))
	p.tree.set_field_row(id, &ast.slot_module_specifier, u32(mod_spec))
	p.tree.set_field_row(id, &ast.slot_attributes, u32(attrs))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(clause, id)
	p.factory.set_parent_if_needed(mod_spec, id)
	p.factory.set_parent_if_needed(attrs, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsdoc_heritage_tag(kind ast.SyntaxKind, pos i32, tag_name mem.NodeId, comment_end int) mem.NodeId {
	mut class_name := mem.nil_node_id
	if p.token == .open_brace_token {
		p.next_token()
		cpos := p.node_pos()
		expr := p.parse_entity_name(true)
		targs := p.try_parse_type_arguments()
		cn := p.factory.alloc(.expression_with_type_arguments, ast.nb_none, ast.nf_jsdoc, cpos,
			cpos)
		p.tree.set_field_row(cn, &ast.slot_expression, u32(expr))
		p.tree.set_field_row(cn, &ast.slot_type_arguments, u32(targs))
		p.factory.set_parent_if_needed(expr, cn)
		p.factory.set_list_parents(targs, cn)
		class_name = p.finish_node(cn, cpos)
		p.parse_optional(.close_brace_token)
	}
	comment := p.parse_jsdoc_trailing_comment(comment_end)
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_jsdoc, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.tree.set_field_row(id, &ast.slot_class_name, u32(class_name))
	p.tree.set_field_row(id, &ast.slot_comment, u32(comment))
	p.factory.set_parent_if_needed(tag_name, id)
	p.factory.set_parent_if_needed(class_name, id)
	p.factory.set_list_parents(comment, id)
	return p.finish_node(id, pos)
}
