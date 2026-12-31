module parser

import ast
import mem

// ── Type Grammar (Full TypeScript 7) ──────────────────────────────────────────

fn (p &Parser) is_start_of_type(in_start_of_parameter bool) bool {
	if ast.is_keyword_type_kind(p.token) {
		return true
	}
	return match p.token {
		.any_keyword, .string_keyword, .number_keyword, .boolean_keyword, .symbol_keyword,
		.void_keyword, .undefined_keyword, .null_keyword, .never_keyword, .unknown_keyword,
		.object_keyword, .big_int_keyword, .intrinsic_keyword, .this_keyword, .type_of_keyword,
		.key_of_keyword, .unique_keyword, .readonly_keyword, .infer_keyword, .import_keyword,
		.asserts_keyword, .new_keyword, .abstract_keyword, .less_than_token, .open_paren_token,
		.open_bracket_token, .open_brace_token, .bar_token, .ampersand_token,
		.string_literal, .numeric_literal, .big_int_literal, .minus_token,
		.exclamation_token, .no_substitution_template_literal, .template_head, .true_keyword,
		.false_keyword, .identifier {
			true
		}
		.function_keyword {
			!in_start_of_parameter
		}
		else {
			ast.is_contextual_keyword_kind(p.token)
		}
	}
}

fn (mut p Parser) parse_type_annotation() mem.NodeId {
	if !p.parse_optional(.colon_token) {
		return mem.nil_node_id
	}
	return p.parse_type()
}

fn (mut p Parser) parse_return_type(pred_tok ast.SyntaxKind) mem.NodeId {
	if !p.parse_optional(pred_tok) {
		return mem.nil_node_id
	}
	saved := p.set_context_flag(false, ast.nf_disallow_conditional_types_context)
	res := p.parse_type_or_type_predicate()
	p.context_flags = saved
	return res
}

fn (mut p Parser) parse_type() mem.NodeId {
	if !p.enter_depth() {
		return p.parse_token_node()
	}
	res := if p.is_start_of_function_or_constructor_type() {
		p.parse_function_or_constructor_type()
	} else {
		p.parse_conditional_type()
	}
	p.exit_depth()
	return res
}

fn (mut p Parser) parse_type_or_type_predicate() mem.NodeId {
	if p.is_start_of_type_predicate() {
		return p.parse_type_predicate()
	}
	return p.parse_type()
}

fn (mut p Parser) is_start_of_type_predicate() bool {
	if p.token == .asserts_keyword {
		nt := p.peek_token()
		return nt == .this_keyword || nt == .identifier
			|| (ast.is_contextual_keyword_kind(nt) && !((nt == .yield_keyword
				&& p.in_context(ast.nf_yield_context)) || (nt == .await_keyword
				&& p.in_context(ast.nf_await_context))))
			|| ast.is_strict_mode_reserved_word_kind(nt)
	}
	if p.token == .this_keyword || p.is_identifier() {
		b := p.sc.peek_same_line_first_byte()
		if b != `i` && b != `\\` && b != `/` {
			return false
		}
		nt, lb := p.peek_token_lb()
		return nt == .is_keyword && !lb
	}
	return false
}

fn (mut p Parser) parse_type_predicate() mem.NodeId {
	pos := p.node_pos()
	asserts_mod := p.parse_optional_token(.asserts_keyword)
	param_name := if p.token == .this_keyword {
		ppos := p.node_pos()
		p.next_token()
		p.finish_node(p.factory.alloc(.this_type, ast.nb_none, ast.nf_none, ppos, ppos), ppos)
	} else {
		p.parse_identifier()
	}
	mut type_node := mem.nil_node_id
	if p.parse_optional(.is_keyword) {
		type_node = p.parse_type()
	}
	id := p.factory.alloc(.type_predicate, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_asserts_modifier, u32(asserts_mod))
	p.tree.set_field_row(id, &ast.slot_parameter_name, u32(param_name))
	p.tree.set_field_row(id, &ast.slot_type, u32(type_node))
	p.factory.set_parent_if_needed(asserts_mod, id)
	p.factory.set_parent_if_needed(param_name, id)
	p.factory.set_parent_if_needed(type_node, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_conditional_type() mem.NodeId {
	pos := p.node_pos()
	check_type := if p.token == .bar_token || p.token == .ampersand_token
		|| p.token == .key_of_keyword || p.token == .unique_keyword
		|| p.token == .readonly_keyword || p.token == .infer_keyword {
		p.parse_union_type_or_higher()
	} else {
		mut t := p.parse_array_or_indexed_access_type()
		if p.token == .ampersand_token {
			t = p.parse_union_or_intersection_tail(.intersection_type, .ampersand_token, t, pos,
				parse_type_operator_cb)
		}
		if p.token == .bar_token {
			t = p.parse_union_or_intersection_tail(.union_type, .bar_token, t, pos,
				parse_intersection_type_cb)
		}
		t
	}
	if !p.in_context(ast.nf_disallow_conditional_types_context) && !p.sc.has_preceding_line_break()
		&& p.parse_optional(.extends_keyword) {
		return p.parse_conditional_type_rest(pos, check_type)
	}
	return check_type
}

@[noinline]
fn (mut p Parser) parse_conditional_type_rest(pos i32, check_type mem.NodeId) mem.NodeId {
	extends_type := p.parse_type_disallow_conditional()
	p.parse_expected(.question_token)
	true_type := p.parse_type()
	p.parse_expected(.colon_token)
	false_type := p.parse_type()
	id := p.factory.alloc(.conditional_type, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_check_type, u32(check_type))
	p.tree.set_field_row(id, &ast.slot_extends_type, u32(extends_type))
	p.tree.set_field_row(id, &ast.slot_true_type, u32(true_type))
	p.tree.set_field_row(id, &ast.slot_false_type, u32(false_type))
	p.factory.set_parent_if_needed(check_type, id)
	p.factory.set_parent_if_needed(extends_type, id)
	p.factory.set_parent_if_needed(true_type, id)
	p.factory.set_parent_if_needed(false_type, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_union_or_intersection_tail(kind ast.SyntaxKind, sep ast.SyntaxKind, first mem.NodeId, pos i32, parse_constituent fn (mut Parser) mem.NodeId) mem.NodeId {
	is_union := kind == .union_type
	mut small := [8]mem.NodeId{}
	small[0] = first
	mut count := 1
	scratch_base := p.list_scratch.len
	for p.parse_optional(sep) {
		item := p.parse_union_or_intersection_constituent(is_union, parse_constituent)
		if count < 8 {
			small[count] = item
		} else {
			if count == 8 {
				for k in 0 .. 8 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(item)
		}
		count++
	}
	end_pos := i32(p.sc.token_full_start())
	list_id := if count <= 8 {
		p.factory.new_node_list_ptr(&small[0], count, pos, end_pos)
	} else {
		l := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, pos, end_pos)
		p.trim_scratch(scratch_base)
		l
	}
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_types, u32(list_id))
	p.factory.set_list_parents(list_id, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_type_disallow_conditional() mem.NodeId {
	saved := p.set_context_flag(true, ast.nf_disallow_conditional_types_context)
	t := p.parse_type()
	p.context_flags = saved
	return t
}

fn (mut p Parser) parse_union_type_or_higher() mem.NodeId {
	return p.parse_union_or_intersection_type(.union_type, .bar_token, parse_intersection_type_cb)
}

fn parse_intersection_type_cb(mut p Parser) mem.NodeId {
	return p.parse_union_or_intersection_type(.intersection_type, .ampersand_token,
		parse_type_operator_cb)
}

fn parse_type_operator_cb(mut p Parser) mem.NodeId {
	return p.parse_type_operator_or_higher()
}

fn (mut p Parser) parse_union_or_intersection_type(kind ast.SyntaxKind, sep ast.SyntaxKind, parse_constituent fn (mut Parser) mem.NodeId) mem.NodeId {
	pos := p.node_pos()
	is_union := kind == .union_type
	has_leading := p.parse_optional(sep)
	first := if has_leading {
		p.parse_union_or_intersection_constituent(is_union, parse_constituent)
	} else {
		parse_constituent(mut p)
	}
	if p.token == sep || has_leading {
		return p.parse_union_or_intersection_tail(kind, sep, first, pos, parse_constituent)
	}
	return first
}

fn (mut p Parser) parse_union_or_intersection_constituent(is_union bool, parse_constituent fn (mut Parser) mem.NodeId) mem.NodeId {
	if p.is_start_of_function_or_constructor_type() {
		tnode := p.parse_function_or_constructor_type()
		code := if p.tree.kind(tnode) == .function_type {
			if is_union { u32(1385) } else { u32(1387) }
		} else {
			if is_union { u32(1386) } else { u32(1388) }
		}
		mut s := int(p.tree.pos(tnode))
		e := int(p.tree.end(tnode))
		for s < e && (p.source_text[s] == ` ` || p.source_text[s] == `\t`
			|| p.source_text[s] == `\n` || p.source_text[s] == `\r`) {
			s++
		}
		p.parse_error_at_position(s, if e > s { e - s } else { 0 }, code)
		return tnode
	}
	return parse_constituent(mut p)
}

fn (mut p Parser) parse_type_operator_or_higher() mem.NodeId {
	pos := p.node_pos()
	if p.token == .key_of_keyword || p.token == .unique_keyword || p.token == .readonly_keyword {
		op := p.token
		p.next_token()
		t := p.parse_type_operator_or_higher()
		id := p.factory.alloc(.type_operator, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_operator, u32(op))
		p.tree.set_field_row(id, &ast.slot_type, u32(t))
		p.factory.set_parent_if_needed(t, id)
		return p.finish_node(id, pos)
	}
	if p.token == .infer_keyword {
		p.next_token()
		tparam := p.parse_infer_type_parameter()
		id := p.factory.alloc(.infer_type, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_type_parameter, u32(tparam))
		p.factory.set_parent_if_needed(tparam, id)
		return p.finish_node(id, pos)
	}
	return p.parse_array_or_indexed_access_type()
}

fn (mut p Parser) parse_infer_type_parameter() mem.NodeId {
	pos := p.node_pos()
	name := p.parse_identifier()
	mut constraint := mem.nil_node_id
	if p.token == .extends_keyword {
		// `infer U extends C ? ...` disambiguation
		constraint = p.try_parse_node(fn (mut p Parser) mem.NodeId {
			p.next_token() // extends
			t := p.parse_type_disallow_conditional()
			if p.in_context(ast.nf_disallow_conditional_types_context)
				|| p.token != .question_token {
				return t
			}
			// If `?` follows without `:` later, it wasn't a conditional type at the outer level
			return t
		})
	}
	return p.finish_node(p.factory.new_type_parameter_declaration(mem.nil_node_list_id, name,
		constraint, mem.nil_node_id, pos, pos, ast.nf_none), pos)
}

fn (mut p Parser) parse_array_or_indexed_access_type() mem.NodeId {
	pos := p.node_pos()
	mut t := if ast.is_keyword_type_kind(p.token) {
		p.parse_token_node()
	} else {
		p.parse_non_array_type()
	}
	for !p.sc.has_preceding_line_break() {
		if p.token == .exclamation_token {
			p.next_token()
			id := p.factory.alloc(.jsdoc_non_nullable_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_type, u32(t))
			p.factory.set_parent_if_needed(t, id)
			t = p.finish_node(id, pos)
			continue
		}
		if p.token != .open_bracket_token {
			break
		}
		open_pos := p.token_pos()
		p.next_token()
		if p.token == .close_bracket_token {
			p.next_token()
			id := p.factory.alloc(.array_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_element_type, u32(t))
			p.factory.set_parent_if_needed(t, id)
			t = p.finish_node(id, pos)
		} else {
			idx_type := p.parse_type()
			p.parse_expected_matching(.close_bracket_token, .open_bracket_token, open_pos)
			id := p.factory.alloc(.indexed_access_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_object_type, u32(t))
			p.tree.set_field_row(id, &ast.slot_index_type, u32(idx_type))
			p.factory.set_parent_if_needed(t, id)
			p.factory.set_parent_if_needed(idx_type, id)
			t = p.finish_node(id, pos)
		}
	}
	return t
}

@[noinline]
fn (mut p Parser) parse_non_array_type() mem.NodeId {
	pos := p.node_pos()
	if ast.is_keyword_type_kind(p.token) {
		return p.parse_token_node()
	}
	match p.token {
		.this_keyword {
			p.next_token()
			return p.finish_node(p.factory.alloc(.this_type, ast.nb_none, ast.nf_none, pos, pos),
				pos)
		}
		.null_keyword, .true_keyword, .false_keyword {
			tok := p.parse_token_node()
			id := p.factory.alloc(.literal_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_literal, u32(tok))
			p.factory.set_parent_if_needed(tok, id)
			return p.finish_node(id, pos)
		}
		.string_literal, .numeric_literal, .big_int_literal {
			lit := p.parse_literal_node(p.token)
			id := p.factory.alloc(.literal_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_literal, u32(lit))
			p.factory.set_parent_if_needed(lit, id)
			return p.finish_node(id, pos)
		}
		.no_substitution_template_literal {
			if (p.sc.token_flags() & ast.tok_contains_invalid_escape) != 0 {
				p.re_scan_template_token(false)
			}
			lit := p.parse_literal_node(.no_substitution_template_literal)
			id := p.factory.alloc(.literal_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_literal, u32(lit))
			p.factory.set_parent_if_needed(lit, id)
			return p.finish_node(id, pos)
		}
		.minus_token {
			op_pos := p.node_pos()
			p.next_token()
			operand := p.parse_literal_node(p.token)
			pref := p.finish_node(p.factory.new_prefix_unary_expression(.minus_token, operand,
				op_pos, op_pos, ast.nf_none), op_pos)
			id := p.factory.alloc(.literal_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_literal, u32(pref))
			p.factory.set_parent_if_needed(pref, id)
			return p.finish_node(id, pos)
		}
		.exclamation_token {
			p.next_token()
			inner := p.parse_type_operator_or_higher()
			id := p.factory.alloc(.jsdoc_non_nullable_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_type, u32(inner))
			p.factory.set_parent_if_needed(inner, id)
			return p.finish_node(id, pos)
		}
		.template_head {
			return p.parse_template_literal_type()
		}
		.type_of_keyword {
			return p.parse_type_query()
		}
		.import_keyword {
			return p.parse_import_type(false)
		}
		.open_paren_token {
			open_pos := p.token_pos()
			p.next_token()
			saved_cond := p.set_context_flag(false, ast.nf_disallow_conditional_types_context)
			inner := p.parse_type()
			p.context_flags = saved_cond
			p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
			id := p.factory.alloc(.parenthesized_type, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_type, u32(inner))
			p.factory.set_parent_if_needed(inner, id)
			return p.finish_node(id, pos)
		}
		.open_bracket_token {
			saved_cond := p.set_context_flag(false, ast.nf_disallow_conditional_types_context)
			res := p.parse_tuple_type()
			p.context_flags = saved_cond
			return res
		}
		.open_brace_token {
			saved_cond := p.set_context_flag(false, ast.nf_disallow_conditional_types_context)
			res := if p.is_mapped_type() {
				p.parse_mapped_type()
			} else {
				p.parse_type_literal()
			}
			p.context_flags = saved_cond
			return res
		}
		else {
			if p.token == .identifier || ast.is_keyword_kind(p.token) {
				return p.parse_type_reference()
			}
			return p.create_missing_node(.any_keyword, true, 1110) // Type expected.
		}
	}
}

@[noinline]
fn (mut p Parser) parse_type_reference() mem.NodeId {
	pos := p.node_pos()
	type_name := p.parse_entity_name(true)
	targs := if !p.sc.has_preceding_line_break()
		&& (p.token == .less_than_token || p.token == .less_than_less_than_token) {
		p.parse_type_arguments()
	} else {
		mem.nil_node_list_id
	}
	id := p.factory.alloc(.type_reference, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_type_name, u32(type_name))
	p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
	p.factory.set_parent_if_needed(type_name, id)
	p.factory.set_list_parents(targs, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_entity_name(allow_reserved_words bool) mem.NodeId {
	pos := p.node_pos()
	mut name := if allow_reserved_words { p.parse_identifier_name() } else { p.parse_identifier() }
	for p.parse_optional(.dot_token) {
		right := p.parse_identifier_name()
		name = p.finish_node(p.factory.new_qualified_name(name, right, pos, pos, ast.nf_none), pos)
	}
	return name
}

@[noinline]
fn (mut p Parser) parse_type_query() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.type_of_keyword)
	if p.token == .import_keyword {
		return p.parse_import_type_at(pos, true)
	}
	expr_name := p.parse_entity_name(true)
	targs := if !p.sc.has_preceding_line_break()
		&& (p.token == .less_than_token || p.token == .less_than_less_than_token) {
		p.parse_type_arguments()
	} else {
		mem.nil_node_list_id
	}
	id := p.factory.alloc(.type_query, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expr_name, u32(expr_name))
	p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
	p.factory.set_parent_if_needed(expr_name, id)
	p.factory.set_list_parents(targs, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_import_type(is_type_of bool) mem.NodeId {
	return p.parse_import_type_at(p.node_pos(), is_type_of)
}

@[noinline]
fn (mut p Parser) parse_import_type_at(pos i32, is_type_of bool) mem.NodeId {
	p.parse_expected(.import_keyword)
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)
	arg := p.parse_type()
	p.source_flags |= ast.nf_possibly_contains_dynamic_import
	if p.tree.kind(arg) == .literal_type {
		lit := p.tree.get_node_field_row(arg, &ast.slot_literal)
		if lit != mem.nil_node_id && p.tree.kind(lit) == .string_literal
			&& p.tree.literal_text(lit).len > 0 {
			p.push_import(lit)
		}
	}
	mut attrs := mem.nil_node_id
	if p.parse_optional(.comma_token) && p.token != .close_paren_token {
		// `{ with: { ... } }` or `{ assert: { ... } }`
		attrs = p.parse_import_type_options()
	}
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	mut qualifier := mem.nil_node_id
	if p.parse_optional(.dot_token) {
		qualifier = p.parse_entity_name(true)
	}
	targs := if !p.sc.has_preceding_line_break()
		&& (p.token == .less_than_token || p.token == .less_than_less_than_token) {
		p.parse_type_arguments()
	} else {
		mem.nil_node_list_id
	}
	bits := if is_type_of { ast.nb_is_type_of } else { ast.nb_none }
	id := p.factory.alloc(.import_type, bits, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_argument, u32(arg))
	p.tree.set_field_row(id, &ast.slot_attributes, u32(attrs))
	p.tree.set_field_row(id, &ast.slot_qualifier, u32(qualifier))
	p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
	p.factory.set_parent_if_needed(arg, id)
	p.factory.set_parent_if_needed(attrs, id)
	p.factory.set_parent_if_needed(qualifier, id)
	p.factory.set_list_parents(targs, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_import_type_options() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	mut kw := ast.SyntaxKind.with_keyword
	mut elems := mem.empty_node_list_id
	if p.token == .with_keyword || p.token == .assert_keyword {
		kw = p.token
		p.next_token()
		p.parse_expected(.colon_token)
		inner_open := p.token_pos()
		p.parse_expected(.open_brace_token)
		elems = p.parse_delimited_list(.import_attributes, parse_import_attribute_cb, false)
		p.parse_expected_matching(.close_brace_token, .open_brace_token, inner_open)
	}
	p.parse_optional(.comma_token)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	id := p.factory.alloc(.import_attributes, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_token, u32(kw))
	p.tree.set_field_row(id, &ast.slot_attributes, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_template_literal_type() mem.NodeId {
	pos := p.node_pos()
	if (p.sc.token_flags() & ast.tok_contains_invalid_escape) != 0 {
		p.re_scan_template_token(false)
	}
	head := p.parse_literal_node(.template_head)
	mut small := [4]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	spans_pos := p.node_pos()
	for {
		spos := p.node_pos()
		t := p.parse_type()
		if p.token == .close_brace_token {
			p.re_scan_template_token(false)
		}
		lit := if p.token == .template_middle {
			p.parse_literal_node(.template_middle)
		} else {
			p.parse_literal_node(.template_tail)
		}
		span := p.factory.alloc(.template_literal_type_span, ast.nb_none, ast.nf_none, spos, spos)
		p.tree.set_field_row(span, &ast.slot_type, u32(t))
		p.tree.set_field_row(span, &ast.slot_literal, u32(lit))
		p.factory.set_parent_if_needed(t, span)
		p.factory.set_parent_if_needed(lit, span)
		fspan := p.finish_node(span, spos)
		if count < 4 {
			small[count] = fspan
		} else {
			if count == 4 {
				for k in 0 .. 4 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(fspan)
		}
		count++
		if p.tree.kind(lit) == .template_tail || p.token == .end_of_file {
			break
		}
	}
	end := i32(p.sc.token_full_start())
	span_list := if count == 0 {
		p.factory.new_empty_node_list(spans_pos, end)
	} else if count == 1 {
		p.factory.new_node_list_1(small[0], spans_pos, end)
	} else if count <= 4 {
		p.factory.new_node_list_ptr(&small[0], count, spans_pos, end)
	} else {
		sl := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, spans_pos,
			end)
		p.trim_scratch(scratch_base)
		sl
	}
	id := p.factory.alloc(.template_literal_type, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_head, u32(head))
	p.tree.set_field_row(id, &ast.slot_template_spans, u32(span_list))
	p.factory.set_parent_if_needed(head, id)
	p.factory.set_list_parents(span_list, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_tuple_type() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_bracket_token)
	elems := p.parse_delimited_list(.tuple_element_types, parse_tuple_element_cb, false)
	p.parse_expected_matching(.close_bracket_token, .open_bracket_token, open_pos)
	id := p.factory.alloc(.tuple_type, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_elements, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

fn parse_tuple_element_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	// Named tuple member: `[...x?: T]` or `[x?: T]` or `[x: T]`
	m := p.sc.mark()
	mut tok := p.token
	if tok == .dot_dot_dot_token {
		tok = p.sc.scan()
	}
	mut is_named := false
	if tok == .identifier || ast.is_keyword_kind(tok) {
		nt := p.sc.scan()
		if nt == .question_token {
			is_named = p.sc.scan() == .colon_token
		} else {
			is_named = nt == .colon_token
		}
	}
	p.sc.rewind(m)
	if is_named {
		dot_dot_dot := p.parse_optional_token(.dot_dot_dot_token)
		name := p.parse_identifier_name()
		qtok := p.parse_optional_token(.question_token)
		p.parse_expected(.colon_token)
		t := p.parse_type()
		id := p.factory.alloc(.named_tuple_member, ast.nb_none, if qtok != mem.nil_node_id {
			ast.nf_optional_question
		} else {
			ast.nf_none
		}, pos, pos)
		p.tree.set_field_row(id, &ast.slot_dot_dot_dot_token, u32(dot_dot_dot))
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.tree.set_field_row(id, &ast.slot_question_token, u32(qtok))
		p.tree.set_field_row(id, &ast.slot_type, u32(t))
		p.factory.set_parent_if_needed(dot_dot_dot, id)
		p.factory.set_parent_if_needed(name, id)
		p.factory.set_parent_if_needed(qtok, id)
		p.factory.set_parent_if_needed(t, id)
		return p.finish_node(id, pos)
	}
	if p.token == .dot_dot_dot_token {
		p.next_token()
		inner := p.parse_type()
		id := p.factory.alloc(.rest_type, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_type, u32(inner))
		p.factory.set_parent_if_needed(inner, id)
		return p.finish_node(id, pos)
	}
	inner := p.parse_type()
	if p.parse_optional(.question_token) {
		id := p.factory.alloc(.optional_type, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_type, u32(inner))
		p.factory.set_parent_if_needed(inner, id)
		return p.finish_node(id, pos)
	}
	return inner
}

fn (mut p Parser) is_mapped_type() bool {
	m := p.sc.mark()
	mut tok := p.sc.scan() // skip `{`
	if tok == .plus_token || tok == .minus_token {
		ok := p.sc.scan() == .readonly_keyword && p.sc.scan() == .open_bracket_token
		p.sc.rewind(m)
		return ok
	}
	if tok == .readonly_keyword {
		tok = p.sc.scan()
	}
	if tok != .open_bracket_token {
		p.sc.rewind(m)
		return false
	}
	t_id := p.sc.scan()
	is_id := t_id == .identifier || ast.is_contextual_keyword_kind(t_id)
	t_in := p.sc.scan()
	p.sc.rewind(m)
	return is_id && t_in == .in_keyword
}

@[noinline]
fn (mut p Parser) parse_mapped_type() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	mut readonly_tok := mem.nil_node_id
	if p.token == .plus_token || p.token == .minus_token {
		readonly_tok = p.parse_token_node()
		p.parse_expected(.readonly_keyword)
	} else if p.token == .readonly_keyword {
		readonly_tok = p.parse_token_node()
	}
	p.parse_expected(.open_bracket_token)
	tp_pos := p.node_pos()
	tp_name := p.parse_identifier()
	p.parse_expected(.in_keyword)
	tp_constraint := p.parse_type()
	tparam := p.finish_node(p.factory.new_type_parameter_declaration(mem.nil_node_list_id,
		tp_name, tp_constraint, mem.nil_node_id, tp_pos, tp_pos, ast.nf_none), tp_pos)
	name_type := if p.parse_optional(.as_keyword) { p.parse_type() } else { mem.nil_node_id }
	p.parse_expected(.close_bracket_token)
	mut qtok := mem.nil_node_id
	if p.token == .plus_token || p.token == .minus_token {
		qtok = p.parse_token_node()
		p.parse_expected(.question_token)
	} else if p.token == .question_token {
		qtok = p.parse_token_node()
	}
	type_node := p.parse_type_annotation()
	p.parse_optional(.semicolon_token)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)

	id := p.factory.alloc(.mapped_type, ast.nb_none, if qtok != mem.nil_node_id {
		ast.nf_optional_question
	} else {
		ast.nf_none
	}, pos, pos)
	p.tree.set_field_row(id, &ast.slot_readonly_token, u32(readonly_tok))
	p.tree.set_field_row(id, &ast.slot_type_parameter, u32(tparam))
	p.tree.set_field_row(id, &ast.slot_name_type, u32(name_type))
	p.tree.set_field_row(id, &ast.slot_question_token, u32(qtok))
	p.tree.set_field_row(id, &ast.slot_type, u32(type_node))
	p.factory.set_parent_if_needed(readonly_tok, id)
	p.factory.set_parent_if_needed(tparam, id)
	p.factory.set_parent_if_needed(name_type, id)
	p.factory.set_parent_if_needed(qtok, id)
	p.factory.set_parent_if_needed(type_node, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_type_literal() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	members := p.parse_list(.type_members, parse_type_member_cb)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	id := p.factory.alloc(.type_literal, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_members, u32(members))
	p.factory.set_list_parents(members, id)
	return p.finish_node(id, pos)
}

fn (p &Parser) is_start_of_type_member() bool {
	return p.token == .open_paren_token || p.token == .less_than_token || p.token == .new_keyword
		|| p.token == .readonly_keyword || p.token == .open_bracket_token
		|| p.token == .get_keyword || p.token == .set_keyword
		|| p.is_start_of_property_name()
}

@[noinline]
fn parse_type_member_cb(mut p Parser) mem.NodeId {
	return p.parse_type_member()
}

@[noinline]
fn (mut p Parser) parse_type_member_unexpected_block() {
	p.parse_error_at_current_token(1183)
	_ = p.parse_block(true)
	_ = p.parse_optional(.comma_token) || p.parse_optional(.semicolon_token)
}

@[noinline]
fn (mut p Parser) parse_call_or_construct_signature(pos i32, kind ast.SyntaxKind) mem.NodeId {
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.colon_token)
	if p.token == .open_brace_token {
		p.parse_type_member_unexpected_block()
	} else {
		p.parse_type_member_semicolon()
	}
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
	p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(params, id)
	p.factory.set_parent_if_needed(ret_type, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_type_member_accessor(pos i32, mods mem.NodeListId) mem.NodeId {
	is_get := p.token == .get_keyword
	p.next_token()
	name := p.parse_property_name()
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.colon_token)
	mut body := mem.nil_node_id
	if p.token == .open_brace_token {
		p.parse_error_at_current_token(1183)
		body = p.parse_block(true)
		_ = p.parse_optional(.comma_token) || p.parse_optional(.semicolon_token)
	} else {
		p.parse_type_member_semicolon()
	}
	id := p.factory.alloc(if is_get {
		ast.SyntaxKind.get_accessor
	} else {
		ast.SyntaxKind.set_accessor
	}, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
	p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
	p.tree.set_field_row(id, &ast.slot_body, u32(body))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(params, id)
	p.factory.set_parent_if_needed(ret_type, id)
	p.factory.set_parent_if_needed(body, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_type_member() mem.NodeId {
	pos := p.node_pos()
	if p.token == .open_paren_token || p.token == .less_than_token {
		return p.parse_call_or_construct_signature(pos, .call_signature)
	}
	if p.token == .new_keyword {
		nt := p.peek_token()
		if nt == .open_paren_token || nt == .less_than_token {
			p.next_token()
			return p.parse_call_or_construct_signature(pos, .construct_signature)
		}
	}
	mut mods := mem.nil_node_list_id
	if p.token == .readonly_keyword {
		nt := p.peek_token()
		is_prop_name := nt == .colon_token || nt == .open_paren_token || nt == .less_than_token
			|| nt == .question_token || nt == .semicolon_token || nt == .comma_token
			|| nt == .close_brace_token
		if !is_prop_name {
			mpos := p.node_pos()
			mtok := p.parse_token_node()
			mods = p.factory.new_modifier_list_1(mtok, mpos, i32(p.sc.token_full_start()))
		}
	}
	if p.token == .open_bracket_token && p.is_index_signature() {
		return p.parse_index_signature_declaration(pos, mods)
	}
	if (p.token == .get_keyword || p.token == .set_keyword)
		&& is_start_of_property_name_kind(p.peek_token()) {
		return p.parse_type_member_accessor(pos, mods)
	}

	name := p.parse_property_name()
	qtok := p.parse_optional_token(.question_token)
	if p.token == .open_paren_token || p.token == .less_than_token {
		tparams := p.parse_type_parameters()
		params := p.parse_parameter_list()
		ret_type := p.parse_return_type(.colon_token)
		if p.token == .open_brace_token {
			p.parse_type_member_unexpected_block()
		} else {
			p.parse_type_member_semicolon()
		}
		id := p.factory.alloc(.method_signature, ast.nb_none, if qtok != mem.nil_node_id {
			ast.nf_optional_question
		} else {
			ast.nf_none
		}, pos, pos)
		p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.tree.set_field_row(id, &ast.slot_postfix_token, u32(qtok))
		p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
		p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
		p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
		p.factory.set_list_parents(mods, id)
		p.factory.set_parent_if_needed(name, id)
		p.factory.set_parent_if_needed(qtok, id)
		p.factory.set_list_parents(tparams, id)
		p.factory.set_list_parents(params, id)
		p.factory.set_parent_if_needed(ret_type, id)
		return p.check_js_syntax(p.finish_node(id, pos))
	}
	type_node := p.parse_type_annotation()
	p.parse_type_member_semicolon()
	id := p.factory.alloc(.property_signature, ast.nb_none, if qtok != mem.nil_node_id {
		ast.nf_optional_question
	} else {
		ast.nf_none
	}, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_postfix_token, u32(qtok))
	p.tree.set_field_row(id, &ast.slot_type, u32(type_node))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(qtok, id)
	p.factory.set_parent_if_needed(type_node, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_type_member_semicolon() {
	if p.parse_optional(.comma_token) {
		return
	}
	p.parse_semicolon()
}

fn (mut p Parser) is_index_signature() bool {
	if p.token != .open_bracket_token {
		return false
	}
	m := p.sc.mark()
	t1 := p.sc.scan()
	if t1 == .dot_dot_dot_token || t1 == .close_bracket_token {
		p.sc.rewind(m)
		return true
	}
	mut t2 := ast.SyntaxKind.unknown
	if ast.is_modifier_kind(t1) {
		id_tok := p.sc.scan()
		if id_tok != .identifier && !ast.is_contextual_keyword_kind(id_tok)
			&& !ast.is_strict_mode_reserved_word_kind(id_tok) {
			p.sc.rewind(m)
			return false
		}
		t2 = p.sc.scan()
	} else if t1 == .identifier || ast.is_contextual_keyword_kind(t1)
		|| ast.is_strict_mode_reserved_word_kind(t1) {
		t2 = p.sc.scan()
	} else {
		p.sc.rewind(m)
		return false
	}
	if t2 == .colon_token || t2 == .comma_token {
		p.sc.rewind(m)
		return true
	}
	if t2 != .question_token {
		p.sc.rewind(m)
		return false
	}
	t3 := p.sc.scan()
	p.sc.rewind(m)
	return t3 == .colon_token || t3 == .comma_token || t3 == .close_bracket_token
}

@[noinline]
fn (mut p Parser) parse_index_signature_declaration(pos i32, mods mem.NodeListId) mem.NodeId {
	open_pos := p.token_pos()
	p.parse_expected(.open_bracket_token)
	param_pos := p.node_pos()
	mut small := [4]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	for p.token != .close_bracket_token && p.token != .end_of_file {
		before := p.sc.token_start()
		param := parse_parameter_cb(mut p)
		if count < 4 {
			small[count] = param
		} else {
			if count == 4 {
				for k in 0 .. 4 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(param)
		}
		count++
		if p.parse_optional(.comma_token) {
			continue
		}
		if p.token == .close_bracket_token {
			break
		}
		p.parse_error_at_current_token(1005, ']')
		if p.sc.token_start() == before {
			p.next_token()
		}
		break
	}
	end := i32(p.sc.token_full_start())
	params := if count == 0 {
		p.factory.new_empty_node_list(param_pos, end)
	} else if count == 1 {
		p.factory.new_node_list_1(small[0], param_pos, end)
	} else if count <= 4 {
		p.factory.new_node_list_ptr(&small[0], count, param_pos, end)
	} else {
		pl := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, param_pos,
			end)
		p.trim_scratch(scratch_base)
		pl
	}
	closed_bracket := p.parse_expected_matching(.close_bracket_token, .open_bracket_token,
		open_pos)
	type_node := p.parse_type_annotation()
	p.parse_type_member_semicolon()
	id := p.factory.alloc(.index_signature, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
	p.tree.set_field_row(id, &ast.slot_type, u32(type_node))
	p.factory.set_list_parents(mods, id)
	p.factory.set_list_parents(params, id)
	p.factory.set_parent_if_needed(type_node, id)
	if count != 1 && closed_bracket && p.speculative_depth == 0 {
		mut err_start := if int(pos) >= 0 { p.skip_trivia_pos(int(pos)) } else { 0 }
		mut err_end := int(p.sc.token_full_start())
		if count > 1 {
			first_param := small[0]
			name_node := p.tree.name_of(first_param)
			err_node := if name_node != mem.nil_node_id { name_node } else { first_param }
			if err_node != mem.nil_node_id {
				err_pos := int(p.tree.pos(err_node))
				if err_pos >= 0 {
					err_start = p.skip_trivia_pos(err_pos)
					err_end = int(p.tree.end(err_node))
				}
			}
		}
		err_len := if err_end > err_start { err_end - err_start } else { 0 }
		saved_err := p.has_parse_error
		p.parse_error_at(err_start, err_len, 1096)
		p.has_parse_error = saved_err
	}
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) is_start_of_function_or_constructor_type() bool {
	if p.token == .less_than_token {
		return true
	}
	if p.token == .abstract_keyword {
		return p.peek_token() == .new_keyword
	}
	if p.token == .new_keyword {
		return true
	}
	if p.token == .open_paren_token {
		m := p.sc.mark()
		t1 := p.sc.scan()
		if t1 == .close_paren_token || t1 == .dot_dot_dot_token {
			p.sc.rewind(m)
			return true
		}
		if t1 == .open_brace_token || t1 == .open_bracket_token || ast.is_modifier_kind(t1) {
			p.sc.rewind(m)
			return p.look_ahead_bool(fn (mut p Parser) bool {
				p.next_token()
				if p.skip_parameter_start() {
					if p.token == .colon_token || p.token == .comma_token || p.token == .question_token
						|| p.token == .equals_token {
						return true
					}
					if p.token == .close_paren_token && p.next_token() == .equals_greater_than_token {
						return true
					}
				}
				return false
			})
		}
		if t1 == .identifier || t1 == .this_keyword || ast.is_keyword_kind(t1) {
			t2 := p.sc.scan()
			if t2 == .colon_token || t2 == .comma_token || t2 == .question_token
				|| t2 == .equals_token {
				p.sc.rewind(m)
				return true
			}
			if t2 == .close_paren_token {
				t3 := p.sc.scan()
				p.sc.rewind(m)
				return t3 == .equals_greater_than_token
			}
		}
		p.sc.rewind(m)
		return false
	}
	return false
}

fn (mut p Parser) skip_parameter_start() bool {
	if ast.is_modifier_kind(p.token) {
		p.parse_modifiers(false, false)
	}
	p.parse_optional(.dot_dot_dot_token)
	if p.is_identifier() || p.token == .this_keyword || ast.is_keyword_kind(p.token) {
		p.next_token()
		return true
	}
	if p.token == .open_bracket_token || p.token == .open_brace_token {
		prev_diags := p.diagnostics.len
		p.parse_binding_name()
		return p.diagnostics.len == prev_diags
	}
	return false
}

fn (mut p Parser) parse_function_or_constructor_type() mem.NodeId {
	pos := p.node_pos()
	mods := p.parse_modifiers(false, false)
	is_ctor := p.parse_optional(.new_keyword)
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.equals_greater_than_token)
	kind := if is_ctor { ast.SyntaxKind.constructor_type } else { ast.SyntaxKind.function_type }
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
	p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
	p.factory.set_list_parents(mods, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(params, id)
	p.factory.set_parent_if_needed(ret_type, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_type_parameters() mem.NodeListId {
	if p.token != .less_than_token {
		return mem.nil_node_list_id
	}
	p.next_token()
	tparams := p.parse_delimited_list(.type_parameters, parse_type_parameter_cb, false)
	p.re_scan_greater_token()
	p.parse_expected(.greater_than_token)
	return tparams
}

fn (mut p Parser) try_parse_type_parameters() mem.NodeListId {
	if p.token != .less_than_token {
		return mem.nil_node_list_id
	}
	return p.parse_type_parameters()
}

fn parse_type_parameter_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	mut mod_list := mem.nil_node_list_id
	if p.token == .const_keyword || p.token == .in_keyword || p.token == .out_keyword {
		mut small := [4]mem.NodeId{}
		mut count := 0
		scratch_base := p.list_scratch.len
		for p.token == .const_keyword || p.token == .in_keyword || p.token == .out_keyword {
			tok := p.parse_token_node()
			if count < 4 {
				small[count] = tok
			} else {
				if count == 4 {
					for k in 0 .. 4 {
						p.push_scratch(small[k])
					}
				}
				p.push_scratch(tok)
			}
			count++
		}
		end := i32(p.sc.token_full_start())
		if count == 1 {
			mod_list = p.factory.new_modifier_list_1(small[0], pos, end)
		} else if count <= 4 {
			mod_list = p.factory.new_modifier_list_ptr(&small[0], count, pos, end)
		} else {
			mod_list = p.factory.new_modifier_list_ptr(&p.list_scratch[scratch_base],
				count, pos, end)
			p.trim_scratch(scratch_base)
		}
	}
	name := p.parse_identifier()
	constraint := if p.parse_optional(.extends_keyword) { p.parse_type() } else { mem.nil_node_id }
	default_type := if p.parse_optional(.equals_token) { p.parse_type() } else { mem.nil_node_id }
	return p.finish_node(p.factory.new_type_parameter_declaration(mod_list, name, constraint,
		default_type, pos, pos, ast.nf_none), pos)
}

fn (mut p Parser) parse_type_arguments() mem.NodeListId {
	saved := p.set_context_flag(false, ast.nf_disallow_conditional_types_context)
	if p.token == .less_than_less_than_token {
		p.re_scan_less_than_token()
	}
	p.parse_expected(.less_than_token)
	targs := p.parse_delimited_list(.type_arguments, parse_type_cb, false)
	p.re_scan_greater_token()
	p.parse_expected(.greater_than_token)
	p.context_flags = saved
	return targs
}

fn (mut p Parser) try_parse_type_arguments() mem.NodeListId {
	if p.token != .less_than_token {
		return mem.nil_node_list_id
	}
	snap := p.save_snapshot()
	targs := p.parse_type_arguments()
	if p.diagnostics.len > snap.diag_len {
		p.restore_snapshot(snap)
		return mem.nil_node_list_id
	}
	return targs
}

fn parse_type_cb(mut p Parser) mem.NodeId {
	return p.parse_type()
}
