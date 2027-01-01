module parser

import ast
import mem

// ── Expressions ───────────────────────────────────────────────────────────────

fn (p &Parser) is_start_of_expression() bool {
	return match p.token {
		.this_keyword, .super_keyword, .null_keyword, .true_keyword, .false_keyword,
		.numeric_literal, .big_int_literal, .string_literal, .no_substitution_template_literal,
		.template_head, .open_paren_token, .open_bracket_token, .open_brace_token,
		.function_keyword, .class_keyword, .new_keyword, .slash_token, .slash_equals_token,
		.plus_token, .minus_token, .tilde_token, .exclamation_token, .delete_keyword,
		.type_of_keyword, .void_keyword, .plus_plus_token, .minus_minus_token, .less_than_token,
		.identifier, .yield_keyword, .await_keyword, .async_keyword, .import_keyword,
		.private_identifier, .at_token {
			true
		}
		else {
			ast.is_contextual_keyword_kind(p.token) || p.is_binary_operator()
		}
	}
}

@[inline]
fn (p &Parser) is_binary_operator() bool {
	if p.in_context(ast.nf_disallow_in_context) && p.token == .in_keyword {
		return false
	}
	return int(ast.get_binary_operator_precedence(p.token)) > int(ast.OperatorPrecedence.assignment)
}

fn (mut p Parser) parse_expression() mem.NodeId {
	pos := p.node_pos()
	mut expr := p.parse_assignment_expression_or_higher()
	for p.token == .comma_token {
		op := p.parse_token_node()
		right := p.parse_assignment_expression_or_higher()
		expr = p.finish_node(p.factory.new_binary_expression(expr, op, right, pos, pos, ast.nf_none),
			pos)
	}
	return expr
}

@[noinline]
fn (mut p Parser) parse_assignment_operator_rest(pos i32, expr mem.NodeId) mem.NodeId {
	op := p.parse_token_node()
	right := p.parse_assignment_expression_or_higher()
	return p.finish_node(p.factory.new_binary_expression(expr, op, right, pos, pos, ast.nf_none),
		pos)
}

@[noinline]
fn (mut p Parser) parse_conditional_expression_rest(pos i32, expr mem.NodeId) mem.NodeId {
	qtok := p.parse_token_node()
	when_true := p.parse_assignment_expression_or_higher()
	ctok := p.parse_expected_token(.colon_token)
	when_false := p.parse_assignment_expression_or_higher()
	return p.finish_node(p.factory.new_conditional_expression(expr, qtok, when_true, ctok,
		when_false, pos, pos, ast.nf_none), pos)
}

fn (mut p Parser) parse_assignment_expression_or_higher() mem.NodeId {
	if !p.enter_depth() {
		return p.parse_identifier()
	}
	res := p.parse_assignment_expression_or_higher_inner()
	p.exit_depth()
	return res
}

@[inline]
fn (mut p Parser) parse_assignment_expression_or_higher_inner() mem.NodeId {
	if _unlikely_(p.token == .yield_keyword) && p.is_yield_expression() {
		return p.parse_yield_expression()
	}
	if p.is_arrow_function() {
		return p.parse_arrow_function()
	}

	pos := p.node_pos()
	mut expr := p.parse_unary_expression_or_higher()
	if int(ast.get_binary_operator_precedence(p.token)) > int(ast.OperatorPrecedence.assignment)
		|| ((p.token == .as_keyword || p.token == .satisfies_keyword)
			&& !p.sc.has_preceding_line_break()) {
		expr = p.parse_binary_expression_rest(pos, expr, int(ast.OperatorPrecedence.lowest))
	}
	if is_lhs_expression_kind(p.tree.kind(expr)) && ast.is_assignment_operator_kind(p.token) {
		return p.parse_assignment_operator_rest(pos, expr)
	}
	if _unlikely_(p.token == .question_token) {
		return p.parse_conditional_expression_rest(pos, expr)
	}
	return expr
}

fn (mut p Parser) parse_binary_expression_or_higher(min_prec int) mem.NodeId {
	pos := p.node_pos()
	mut left := p.parse_unary_expression_or_higher()
	return p.parse_binary_expression_rest(pos, left, min_prec)
}

@[noinline]
fn (mut p Parser) parse_binary_expression_rest(pos i32, left_init mem.NodeId, min_prec int) mem.NodeId {
	mut left := left_init
	for {
		if p.token == .in_keyword && p.in_context(ast.nf_disallow_in_context) {
			break
		}
		if (p.token == .as_keyword || p.token == .satisfies_keyword)
			&& p.sc.has_preceding_line_break() {
			break
		}
		prec := int(ast.get_binary_operator_precedence(p.token))
		if prec <= min_prec || prec == int(ast.OperatorPrecedence.assignment)
			|| p.token == .comma_token {
			break
		}
		if p.token == .as_keyword {
			p.next_token()
			t := p.parse_type()
			id := p.factory.alloc(.as_expression, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_expression, u32(left))
			p.tree.set_field_row(id, &ast.slot_type, u32(t))
			p.factory.set_parent_if_needed(left, id)
			p.factory.set_parent_if_needed(t, id)
			left = p.check_js_syntax(p.finish_node(id, pos))
			continue
		}
		if p.token == .satisfies_keyword {
			p.next_token()
			t := p.parse_type()
			id := p.factory.alloc(.satisfies_expression, ast.nb_none, ast.nf_none, pos, pos)
			p.tree.set_field_row(id, &ast.slot_expression, u32(left))
			p.tree.set_field_row(id, &ast.slot_type, u32(t))
			p.factory.set_parent_if_needed(left, id)
			p.factory.set_parent_if_needed(t, id)
			left = p.check_js_syntax(p.finish_node(id, pos))
			continue
		}

		op := p.parse_token_node()
		// Right-associative `**`
		next_min := if prec == int(ast.OperatorPrecedence.exponentiation) { prec - 1 } else { prec }
		right := p.parse_binary_expression_or_higher(next_min)
		left = p.finish_node(p.factory.new_binary_expression(left, op, right, pos, pos, ast.nf_none),
			pos)
	}
	return left
}

@[inline]
fn (mut p Parser) parse_unary_expression_or_higher() mem.NodeId {
	return p.parse_unary_expression_worker(false)
}

fn (mut p Parser) parse_unary_expression_worker(must_be_unary bool) mem.NodeId {
	if _likely_(p.token == .identifier) {
		pos := p.node_pos()
		mut expr := p.parse_identifier()
		match p.token {
			.open_paren_token, .dot_token, .open_bracket_token, .question_dot_token,
			.less_than_token, .less_than_less_than_token, .no_substitution_template_literal,
			.template_head, .exclamation_token {
				expr = p.parse_call_expression_rest(pos, expr)
			}
			else {}
		}
		if _unlikely_((p.token == .plus_plus_token || p.token == .minus_minus_token)
			&& !p.sc.has_preceding_line_break()) {
			op := p.token
			p.next_token()
			return p.finish_node(p.factory.new_postfix_unary_expression(expr, op, pos, pos,
				ast.nf_none), pos)
		}
		return expr
	}
	return p.parse_unary_non_ident_worker(must_be_unary)
}

@[noinline]
fn (mut p Parser) parse_unary_non_ident_worker(must_be_unary bool) mem.NodeId {
	match p.token {
		.plus_plus_token, .minus_minus_token {
			return p.parse_prefix_unary_expression()
		}
		.plus_token, .minus_token, .tilde_token, .exclamation_token {
			return p.parse_simple_prefix_unary_expression()
		}
		.delete_keyword {
			return p.parse_unary_keyword_expr(.delete_expression)
		}
		.type_of_keyword {
			return p.parse_unary_keyword_expr(.type_of_expression)
		}
		.void_keyword {
			return p.parse_unary_keyword_expr(.void_expression)
		}
		.await_keyword {
			res := p.parse_await_unary_expr()
			if res != mem.nil_node_id {
				return res
			}
		}
		.less_than_token {
			res := p.parse_unary_less_than_expr(must_be_unary)
			if res != mem.nil_node_id {
				return res
			}
		}
		else {}
	}
	pos := p.node_pos()
	expr := p.parse_left_hand_side_expression_or_higher()
	if _unlikely_((p.token == .plus_plus_token || p.token == .minus_minus_token)
		&& !p.sc.has_preceding_line_break()) {
		op := p.token
		p.next_token()
		return p.finish_node(p.factory.new_postfix_unary_expression(expr, op, pos, pos, ast.nf_none),
			pos)
	}
	return expr
}

@[noinline]
fn (mut p Parser) parse_unary_keyword_expr(expr_kind ast.SyntaxKind) mem.NodeId {
	pos := p.node_pos()
	op := p.token
	p.next_token()
	operand := p.parse_unary_expression_worker(true)
	id := p.factory.alloc(expr_kind, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(operand))
	p.factory.set_parent_if_needed(operand, id)
	res := p.finish_node(id, pos)
	p.check_exponentiation_lhs_unary(res, pos, op)
	return res
}

@[noinline]
fn (mut p Parser) parse_await_unary_expr() mem.NodeId {
	pos := p.node_pos()
	mut is_await_expr := p.in_context(ast.nf_await_context)
	if !is_await_expr {
		nt := p.peek_token()
		is_await_expr = nt != .comma_token && nt != .close_paren_token && nt != .semicolon_token
			&& nt != .colon_token && nt != .close_bracket_token && nt != .close_brace_token
			&& nt != .equals_greater_than_token && nt != .equals_token
			&& !ast.is_binary_operator_kind(nt)
	}
	if !is_await_expr {
		return mem.nil_node_id
	}
	p.next_token()
	operand := p.parse_unary_expression_worker(true)
	id := p.factory.alloc(.await_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(operand))
	p.factory.set_parent_if_needed(operand, id)
	res := p.finish_node(id, pos)
	p.check_exponentiation_lhs_unary(res, pos, .await_keyword)
	return res
}

@[noinline]
fn (mut p Parser) parse_unary_less_than_expr(must_be_unary bool) mem.NodeId {
	if p.language_variant == .jsx {
		if must_be_unary {
			return p.parse_jsx_element_or_self_closing_element_or_fragment_ctx(false, true,
				-1, true)
		}
		nt := p.peek_token()
		if nt == .identifier || ast.is_keyword_kind(nt) || nt == .greater_than_token {
			return p.parse_jsx_element_or_self_closing_element_or_fragment_ctx(false, true,
				-1, false)
		}
		return mem.nil_node_id
	}
	return p.parse_type_assertion()
}

fn (mut p Parser) parse_prefix_unary_expression() mem.NodeId {
	pos := p.node_pos()
	op := p.token
	p.next_token()
	operand := p.parse_unary_expression_or_higher()
	return p.finish_node(p.factory.new_prefix_unary_expression(op, operand, pos, pos, ast.nf_none),
		pos)
}

@[inline]
fn (mut p Parser) check_exponentiation_lhs_unary(node mem.NodeId, pos i32, op ast.SyntaxKind) {
	if _unlikely_(p.token == .asterisk_asterisk_token) {
		estart := p.skip_trivia_pos(int(pos))
		eend := int(p.tree.end(node))
		elen := if eend > estart { eend - estart } else { 0 }
		if p.tree.kind(node) == .type_assertion_expression {
			p.parse_error_at_position(estart, elen, 17007)
		} else {
			p.parse_error_at_position(estart, elen, 17006, ast.token_to_string(op))
		}
	}
}

fn (mut p Parser) parse_simple_prefix_unary_expression() mem.NodeId {
	pos := p.node_pos()
	op := p.token
	p.next_token()
	operand := p.parse_unary_expression_worker(true)
	res := p.finish_node(p.factory.new_prefix_unary_expression(op, operand, pos, pos, ast.nf_none),
		pos)
	p.check_exponentiation_lhs_unary(res, pos, op)
	return res
}

@[noinline]
fn (mut p Parser) parse_type_assertion() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.less_than_token)
	t := p.parse_type()
	p.re_scan_greater_token()
	p.parse_expected(.greater_than_token)
	expr := p.parse_unary_expression_worker(true)
	id := p.factory.alloc(.type_assertion_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_type, u32(t))
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.factory.set_parent_if_needed(t, id)
	p.factory.set_parent_if_needed(expr, id)
	res := p.finish_node(id, pos)
	p.check_exponentiation_lhs_unary(res, pos, .less_than_token)
	return res
}

fn (mut p Parser) parse_update_expression() mem.NodeId {
	if p.token == .plus_plus_token || p.token == .minus_minus_token {
		return p.parse_prefix_unary_expression()
	}
	pos := p.node_pos()
	expr := p.parse_left_hand_side_expression_or_higher()
	if (p.token == .plus_plus_token || p.token == .minus_minus_token)
		&& !p.sc.has_preceding_line_break() {
		op := p.token
		p.next_token()
		return p.finish_node(p.factory.new_postfix_unary_expression(expr, op, pos, pos, ast.nf_none),
			pos)
	}
	return expr
}

@[noinline]
fn (mut p Parser) parse_super_expression() mem.NodeId {
	pos := p.node_pos()
	mut expr := p.parse_token_node()
	if p.token == .less_than_token || p.token == .less_than_less_than_token {
		tstart := p.sc.token_start()
		if targs := p.try_parse_call_type_arguments() {
			tend := int(p.sc.token_full_start())
			p.parse_error_at_position(tstart, if tend > tstart { tend - tstart } else { 0 },
				2754)
			if p.token != .no_substitution_template_literal && p.token != .template_head {
				id := p.factory.alloc(.expression_with_type_arguments, ast.nb_none, ast.nf_none,
					pos, pos)
				p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
				p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
				p.factory.set_parent_if_needed(expr, id)
				p.factory.set_list_parents(targs, id)
				expr = p.finish_node(id, pos)
			}
		}
	}
	if p.token == .open_paren_token || p.token == .dot_token || p.token == .open_bracket_token {
		return expr
	}
	p.parse_error_at_current_token(1034)
	name := if p.token == .private_identifier {
		p.parse_private_identifier()
	} else {
		p.parse_identifier_name()
	}
	return p.finish_node(p.factory.new_property_access_expression(expr, mem.nil_node_id,
		name, pos, pos, ast.nf_none), pos)
}

@[noinline]
fn (mut p Parser) parse_left_hand_side_expression_or_higher() mem.NodeId {
	pos := p.node_pos()
	expr := if p.token == .import_keyword {
		p.parse_import_expression_or_meta_property()
	} else if p.token == .super_keyword {
		p.parse_super_expression()
	} else if p.token == .new_keyword {
		p.parse_new_expression_or_meta_property()
	} else {
		p.parse_primary_expression()
	}
	return p.parse_call_expression_rest(pos, expr)
}

@[noinline]
fn (mut p Parser) report_property_access_error_slow(expr mem.NodeId, name mem.NodeId, in_optional_chain bool) {
	if in_optional_chain && p.tree.kind(name) == .private_identifier {
		nstart := p.skip_trivia_pos(int(p.tree.pos(name)))
		nend := int(p.tree.end(name))
		p.parse_error_at_position(nstart, if nend > nstart { nend - nstart } else { 0 }, 18030)
	}
	if p.tree.kind(expr) == .expression_with_type_arguments {
		targs := p.tree.get_list_field_row(expr, &ast.slot_type_arguments)
		if targs != mem.nil_node_list_id {
			meta := p.tree.list_meta(targs)
			lstart := if int(meta.pos) > 0 { int(meta.pos) - 1 } else { 0 }
			lend := p.skip_trivia_pos(int(meta.end)) + 1
			p.parse_error_at_position(lstart, if lend > lstart { lend - lstart } else { 0 }, 1477)
		}
	}
}

fn (mut p Parser) parse_call_expression_rest(pos i32, expr_init mem.NodeId) mem.NodeId {
	mut expr := expr_init
	mut in_optional_chain := false
	for {
		match p.token {
			.open_paren_token {
				expr = p.parse_call_arguments_rest(pos, expr, mem.nil_node_id, mem.nil_node_list_id,
					in_optional_chain)
			}
			.dot_token {
				p.next_token()
				name := if _unlikely_(p.token == .private_identifier) {
					p.parse_private_identifier()
				} else {
					p.parse_identifier_name()
				}
				if _unlikely_((in_optional_chain && p.tree.kind(name) == .private_identifier)
					|| p.tree.kind(expr) == .expression_with_type_arguments) {
					p.report_property_access_error_slow(expr, name, in_optional_chain)
				}
				flags := if _unlikely_(in_optional_chain) {
					ast.nf_optional_chain
				} else {
					ast.nf_none
				}
				expr = p.finish_node(p.factory.new_property_access_expression(expr, mem.nil_node_id,
					name, pos, pos, flags), pos)
			}
			.open_bracket_token {
				if p.in_context(ast.nf_decorator_context) {
					break
				}
				expr = p.parse_element_access_rest(pos, expr, mem.nil_node_id, in_optional_chain)
			}
			.question_dot_token {
				in_optional_chain = true
				expr = p.parse_optional_chain_rest(pos, expr)
			}
			.less_than_token, .less_than_less_than_token {
				if next_expr := p.parse_type_arg_call_rest(pos, expr, in_optional_chain) {
					expr = next_expr
				} else {
					break
				}
			}
			.no_substitution_template_literal, .template_head {
				expr = p.parse_tagged_template_rest(pos, expr, mem.nil_node_list_id)
			}
			.exclamation_token {
				if p.sc.has_preceding_line_break() {
					break
				}
				p.next_token()
				id := p.factory.alloc(.non_null_expression, ast.nb_none, ast.nf_none, pos, pos)
				p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
				p.factory.set_parent_if_needed(expr, id)
				expr = p.check_js_syntax(p.finish_node(id, pos))
			}
			else {
				break
			}
		}
	}
	return expr
}

@[noinline]
fn (mut p Parser) record_cjs_require_call(expr mem.NodeId, args mem.NodeListId) {
	if expr != mem.nil_node_id && p.tree.kind(expr) == .identifier
		&& p.tree.list_len(args) == 1 && p.tree.identifier_text(expr) == 'require' {
		arg0 := p.tree.list_at(args, 0)
		if arg0 != mem.nil_node_id && (p.tree.kind(arg0) == .string_literal
			|| p.tree.kind(arg0) == .no_substitution_template_literal)
			&& p.tree.literal_text(arg0).len > 0 {
			p.push_import(arg0)
		}
	}
}

@[noinline]
fn (mut p Parser) parse_call_arguments_rest(pos i32, expr mem.NodeId, qdot mem.NodeId, targs mem.NodeListId, is_opt bool) mem.NodeId {
	open_pos := p.token_pos()
	p.next_token()
	mut args := mem.nil_node_list_id
	if p.token == .close_paren_token {
		arg_pos := p.node_pos()
		args = p.factory.new_empty_node_list(arg_pos, arg_pos)
		p.next_token()
	} else {
		saved_dec := p.set_context_flag(false, ast.nf_decorator_context)
		args = p.parse_argument_list()
		p.context_flags = saved_dec
		p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
		if _unlikely_(!is_opt && qdot == mem.nil_node_id && targs == mem.nil_node_list_id
			&& p.is_js()) {
			p.record_cjs_require_call(expr, args)
		}
	}
	flags := if is_opt { ast.nf_optional_chain } else { ast.nf_none }
	return p.check_js_syntax(p.finish_node(p.factory.new_call_expression(expr, qdot, targs, args,
		pos, pos, flags), pos))
}

@[noinline]
fn (mut p Parser) parse_element_access_rest(pos i32, expr mem.NodeId, qdot mem.NodeId, is_opt bool) mem.NodeId {
	open_pos := p.token_pos()
	p.next_token()
	saved_dec := p.set_context_flag(false, ast.nf_decorator_context)
	arg := if p.token == .close_bracket_token {
		p.create_missing_node(.omitted_expression, true, 1011)
	} else {
		p.parse_expression()
	}
	p.context_flags = saved_dec
	p.parse_expected_matching(.close_bracket_token, .open_bracket_token, open_pos)
	flags := if is_opt { ast.nf_optional_chain } else { ast.nf_none }
	return p.finish_node(p.factory.new_element_access_expression(expr, qdot, arg, pos, pos, flags),
		pos)
}

@[noinline]
fn (mut p Parser) parse_optional_chain_rest(pos i32, expr mem.NodeId) mem.NodeId {
	qdot := p.parse_token_node()
	if p.token == .open_bracket_token {
		return p.parse_element_access_rest(pos, expr, qdot, true)
	}
	if p.token == .open_paren_token {
		return p.parse_call_arguments_rest(pos, expr, qdot, mem.nil_node_list_id, true)
	}
	if p.token == .less_than_token {
		if targs := p.try_parse_call_type_arguments() {
			if p.token == .open_paren_token {
				return p.parse_call_arguments_rest(pos, expr, qdot, targs, true)
			}
		}
	}
	name := if p.token == .private_identifier {
		n := p.parse_private_identifier()
		nstart := p.skip_trivia_pos(int(p.tree.pos(n)))
		nend := int(p.tree.end(n))
		p.parse_error_at_position(nstart, if nend > nstart { nend - nstart } else { 0 },
			18030)
		n
	} else {
		p.parse_identifier_name()
	}
	return p.finish_node(p.factory.new_property_access_expression(expr, qdot, name, pos, pos,
		ast.nf_optional_chain), pos)
}

@[noinline]
fn (mut p Parser) parse_type_arg_call_rest(pos i32, expr mem.NodeId, in_optional_chain bool) ?mem.NodeId {
	if targs := p.try_parse_call_type_arguments() {
		if p.token == .open_paren_token {
			return p.parse_call_arguments_rest(pos, expr, mem.nil_node_id, targs, in_optional_chain)
		}
		if p.token == .no_substitution_template_literal || p.token == .template_head {
			return p.parse_tagged_template_rest(pos, expr, targs)
		}
		id := p.factory.alloc(.expression_with_type_arguments, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
		p.factory.set_parent_if_needed(expr, id)
		p.factory.set_list_parents(targs, id)
		return p.check_js_syntax(p.finish_node(id, pos))
	}
	return none
}

@[noinline]
fn (mut p Parser) parse_tagged_template_rest(pos i32, expr mem.NodeId, targs mem.NodeListId) mem.NodeId {
	tmpl := p.parse_template_literal(true)
	id := p.factory.alloc(.tagged_template_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_tag, u32(expr))
	if targs != mem.nil_node_list_id {
		p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
		p.factory.set_list_parents(targs, id)
	}
	p.tree.set_field_row(id, &ast.slot_template, u32(tmpl))
	p.factory.set_parent_if_needed(expr, id)
	p.factory.set_parent_if_needed(tmpl, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) try_parse_call_type_arguments() ?mem.NodeListId {
	if p.in_context(ast.nf_java_script_file)
		|| (p.token != .less_than_token && p.token != .less_than_less_than_token) {
		return none
	}
	start_pos := p.sc.token_start()
	if p.not_type_arguments.contains(start_pos) {
		return none
	}
	snap := p.save_snapshot()
	if p.token == .less_than_less_than_token {
		p.re_scan_less_than_token()
	}
	if p.token != .less_than_token {
		p.restore_snapshot(snap)
		p.not_type_arguments.insert(start_pos)
		return none
	}
	targs := p.parse_type_arguments()
	if p.diagnostics.len > snap.diag_len || !p.can_follow_type_arguments_in_expression() {
		p.restore_snapshot(snap)
		p.not_type_arguments.insert(start_pos)
		return none
	}
	return targs
}

fn (p &Parser) can_follow_type_arguments_in_expression() bool {
	match p.token {
		.open_paren_token, .no_substitution_template_literal, .template_head {
			return true
		}
		.less_than_token, .greater_than_token, .plus_token, .minus_token {
			return false
		}
		else {
			return p.sc.has_preceding_line_break() || ast.is_binary_operator_kind(p.token)
				|| !p.is_start_of_expression()
		}
	}
}

@[noinline]
fn (mut p Parser) parse_new_expression_or_meta_property() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.new_keyword)
	if p.parse_optional(.dot_token) {
		name := p.parse_identifier_name()
		id := p.factory.alloc(.meta_property, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_keyword_token, u32(ast.SyntaxKind.new_keyword))
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.factory.set_parent_if_needed(name, id)
		return p.finish_node(id, pos)
	}
	expr := p.parse_left_hand_side_expression_or_higher_no_call(pos)
	mut targs := mem.nil_node_list_id
	if p.token == .less_than_token || p.token == .less_than_less_than_token {
		if parsed_targs := p.try_parse_call_type_arguments() {
			targs = parsed_targs
		}
	}
	if p.token == .question_dot_token {
		estart := p.skip_trivia_pos(int(p.tree.pos(expr)))
		eend := int(p.tree.end(expr))
		etxt := if eend > estart { p.source_text[estart..eend] } else { '' }
		p.parse_error_at_current_token(1209, etxt)
	}
	mut args := mem.nil_node_list_id
	if p.token == .open_paren_token {
		open_pos := p.token_pos()
		p.next_token()
		if p.token == .close_paren_token {
			arg_pos := p.node_pos()
			args = p.factory.new_empty_node_list(arg_pos, arg_pos)
			p.next_token()
		} else {
			args = p.parse_argument_list()
			p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
		}
	}
	return p.check_js_syntax(p.finish_node(p.factory.new_new_expression(expr, targs, args, pos,
		pos, ast.nf_none), pos))
}

fn (mut p Parser) parse_left_hand_side_expression_or_higher_no_call(pos i32) mem.NodeId {
	mut expr := if p.token == .new_keyword {
		p.parse_new_expression_or_meta_property()
	} else if p.token == .import_keyword {
		p.parse_import_expression_or_meta_property()
	} else if p.token == .super_keyword {
		p.parse_token_node()
	} else {
		p.parse_primary_expression()
	}
	for {
		if p.token == .dot_token {
			p.next_token()
			name := p.parse_identifier_name()
			expr = p.finish_node(p.factory.new_property_access_expression(expr, mem.nil_node_id,
				name, pos, pos, ast.nf_none), pos)
			continue
		}
		if p.token == .open_bracket_token {
			open_pos := p.token_pos()
			p.next_token()
			arg := if p.token == .close_bracket_token {
				p.create_missing_node(.omitted_expression, true, 1011)
			} else {
				p.parse_expression()
			}
			p.parse_expected_matching(.close_bracket_token, .open_bracket_token, open_pos)
			expr = p.finish_node(p.factory.new_element_access_expression(expr, mem.nil_node_id,
				arg, pos, pos, ast.nf_none), pos)
			continue
		}
		break
	}
	return expr
}

@[noinline]
fn (mut p Parser) parse_import_expression_or_meta_property() mem.NodeId {
	pos := p.node_pos()
	imp_tok := p.parse_token_node()
	if p.parse_optional(.dot_token) {
		if p.token == .defer_keyword || p.source_keyword_check() != .unknown
			|| (p.token == .identifier && p.sc.token_equals('defer')) {
			// `import.defer(...)` or `import.source(...)`
			if p.sc.has_unicode_escape() {
				p.parse_error_at_current_token(1260) // Keywords cannot contain escape characters.
			}
			prop_name := p.parse_identifier_name()
			if p.token == .open_paren_token {
				prop_acc := p.finish_node(p.factory.new_property_access_expression(imp_tok,
					mem.nil_node_id, prop_name, pos, pos, ast.nf_none), pos)
				open_pos := p.token_pos()
				p.next_token()
				args := if p.token == .close_paren_token {
					arg_pos := p.node_pos()
					p.next_token()
					p.factory.new_empty_node_list(arg_pos, arg_pos)
				} else {
					res := p.parse_argument_list()
					p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
					res
				}
				p.source_flags |= ast.nf_possibly_contains_dynamic_import
				if p.tree.list_len(args) > 0 {
					arg0 := p.tree.list_at(args, 0)
					if arg0 != mem.nil_node_id && (p.tree.kind(arg0) == .string_literal
						|| p.tree.kind(arg0) == .no_substitution_template_literal)
						&& p.tree.literal_text(arg0).len > 0 {
						p.push_import(arg0)
					}
				}
				return p.finish_node(p.factory.new_call_expression(prop_acc, mem.nil_node_id,
					mem.nil_node_list_id, args, pos, pos, ast.nf_none), pos)
			}
		}
		name := p.parse_identifier_name()
		p.source_flags |= ast.nf_possibly_contains_import_meta
		id := p.factory.alloc(.meta_property, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_keyword_token, u32(ast.SyntaxKind.import_keyword))
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.factory.set_parent_if_needed(name, id)
		return p.finish_node(id, pos)
	}
	p.source_flags |= ast.nf_possibly_contains_dynamic_import
	if p.token == .open_paren_token {
		open_pos := p.token_pos()
		p.next_token()
		args := if p.token == .close_paren_token {
			arg_pos := p.node_pos()
			p.next_token()
			p.factory.new_empty_node_list(arg_pos, arg_pos)
		} else {
			res := p.parse_argument_list()
			p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
			res
		}
		if p.tree.list_len(args) > 0 {
			arg0 := p.tree.list_at(args, 0)
			if arg0 != mem.nil_node_id && (p.tree.kind(arg0) == .string_literal
				|| p.tree.kind(arg0) == .no_substitution_template_literal)
				&& p.tree.literal_text(arg0).len > 0 {
				p.push_import(arg0)
			}
		}
		return p.finish_node(p.factory.new_call_expression(imp_tok, mem.nil_node_id,
			mem.nil_node_list_id, args, pos, pos, ast.nf_none), pos)
	}
	return imp_tok
}

fn (p &Parser) source_keyword_check() ast.SyntaxKind {
	if p.token == .identifier && p.sc.token_equals('source') {
		return .identifier
	}
	return .unknown
}

@[noinline]
fn (mut p Parser) parse_argument_list() mem.NodeListId {
	pos := p.node_pos()
	saved := p.parsing_contexts
	p.set_parsing_context(.argument_expressions, true)
	mut small := [8]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	for {
		if p.cancelled || p.token == .close_paren_token || p.token == .semicolon_token
			|| p.token == .end_of_file {
			break
		}
		if _likely_(p.token == .identifier || p.token == .dot_dot_dot_token
			|| p.is_start_of_expression()) {
			before := p.sc.token_start()
			elem := if _unlikely_(p.token == .dot_dot_dot_token) {
				epos := p.node_pos()
				p.next_token()
				ex := p.parse_assignment_expression_or_higher()
				id := p.factory.alloc(.spread_element, ast.nb_none, ast.nf_none, epos, epos)
				p.tree.set_field_row(id, &ast.slot_expression, u32(ex))
				p.factory.set_parent_if_needed(ex, id)
				p.finish_node(id, epos)
			} else {
				p.parse_assignment_expression_or_higher()
			}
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
				p.next_token()
				continue
			}
			if p.token == .close_paren_token || p.token == .semicolon_token
				|| p.token == .end_of_file {
				break
			}
			p.parse_error_at_current_token(1005, ',')
			if p.sc.token_start() == before {
				p.next_token()
			}
			continue
		}
		if p.abort_parsing_list_or_move_to_next_token(.argument_expressions) {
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

@[noinline]
fn (mut p Parser) parse_primary_expression_cold() mem.NodeId {
	match p.token {
		.async_keyword {
			nt, lb := p.peek_token_lb()
			if nt == .function_keyword && !lb {
				mods := p.parse_modifiers(false, false)
				return p.parse_function_expression(mods)
			}
			return p.parse_identifier_known()
		}
		.class_keyword {
			return p.parse_class_expression(mem.nil_node_list_id)
		}
		.at_token {
			mods := p.parse_modifiers(true, false)
			return p.parse_class_expression(mods)
		}
		.slash_token, .slash_equals_token {
			p.re_scan_slash_token(true)
			return p.parse_literal_node(.regular_expression_literal)
		}
		.private_identifier {
			return p.parse_private_identifier()
		}
		else {
			if p.is_identifier() {
				return p.parse_identifier_known()
			}
			return p.create_missing_node(.omitted_expression, true, 1109) // Expression expected.
		}
	}
}

@[noinline]
fn (mut p Parser) parse_no_sub_template_literal_rescan() mem.NodeId {
	p.re_scan_template_token(false)
	return p.parse_literal_node(.no_substitution_template_literal)
}

@[noinline]
fn (mut p Parser) parse_primary_expression() mem.NodeId {
	tok := p.token
	if _likely_(tok == .identifier) {
		return p.parse_identifier_known()
	}
	match tok {
		.numeric_literal, .big_int_literal, .string_literal {
			return p.parse_literal_node(tok)
		}
		.open_paren_token {
			return p.parse_parenthesized_expression()
		}
		.open_brace_token {
			return p.parse_object_literal_expression()
		}
		.open_bracket_token {
			return p.parse_array_literal_expression()
		}
		.this_keyword, .super_keyword, .null_keyword, .true_keyword, .false_keyword {
			return p.parse_token_node()
		}
		.function_keyword {
			return p.parse_function_expression(mem.nil_node_list_id)
		}
		.template_head {
			return p.parse_template_expression(false)
		}
		.no_substitution_template_literal {
			if _unlikely_((p.sc.token_flags() & ast.tok_contains_invalid_escape) != 0) {
				return p.parse_no_sub_template_literal_rescan()
			}
			return p.parse_literal_node(.no_substitution_template_literal)
		}
		else {
			return p.parse_primary_expression_cold()
		}
	}
}

@[noinline]
fn (mut p Parser) parse_parenthesized_expression() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)
	saved_dec := p.set_context_flag(false, ast.nf_decorator_context)
	expr := p.parse_expression()
	p.context_flags = saved_dec
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	id := p.factory.alloc(.parenthesized_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.factory.set_parent_if_needed(expr, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_array_literal_expression() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_bracket_token)
	elems := p.parse_delimited_list(.array_literal_members, parse_array_element_cb, false)
	p.parse_expected_matching(.close_bracket_token, .open_bracket_token, open_pos)
	end := i32(p.sc.token_full_start())
	multi_line := p.has_line_break_between(pos, end)
	bits := if multi_line { ast.nb_multi_line } else { ast.nb_none }
	id := p.factory.alloc(.array_literal_expression, bits, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_elements, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

fn parse_array_element_cb(mut p Parser) mem.NodeId {
	if p.token == .comma_token {
		pos := p.node_pos()
		return p.finish_node_with_end(p.factory.alloc(.omitted_expression, ast.nb_none, ast.nf_none,
			pos, pos), pos, pos)
	}
	if p.token == .dot_dot_dot_token {
		pos := p.node_pos()
		p.next_token()
		expr := p.parse_assignment_expression_or_higher()
		id := p.factory.alloc(.spread_element, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.factory.set_parent_if_needed(expr, id)
		return p.finish_node(id, pos)
	}
	return p.parse_assignment_expression_or_higher()
}

fn (mut p Parser) parse_object_literal_expression() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	props := p.parse_delimited_list(.object_literal_members, parse_object_property_cb, true)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	end := i32(p.sc.token_full_start())
	multi_line := p.has_line_break_between(pos, end)
	bits := if multi_line { ast.nb_multi_line } else { ast.nb_none }
	id := p.factory.alloc(.object_literal_expression, bits, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_properties, u32(props))
	p.factory.set_list_parents(props, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_object_async_modifier_cold() mem.NodeListId {
	nt, lb := p.peek_token_lb()
	if !lb && (nt == .asterisk_token || is_start_of_property_name_kind(nt))
		&& nt != .colon_token && nt != .open_paren_token && nt != .comma_token
		&& nt != .close_brace_token && nt != .equals_token && nt != .semicolon_token {
		mpos := p.node_pos()
		mtok := p.parse_token_node()
		return p.factory.new_modifier_list_1(mtok, mpos, i32(p.sc.token_full_start()))
	}
	return mem.nil_node_list_id
}

@[noinline]
fn (mut p Parser) parse_object_method_property(pos i32, mods mem.NodeListId, asterisk mem.NodeId, name mem.NodeId) mem.NodeId {
	is_async := (p.tree.list_modifier_flags(mods) & ast.mf_async) != 0
	is_gen := asterisk != mem.nil_node_id
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.colon_token)
	body := p.parse_function_body(is_async, is_gen, false)
	id := p.factory.alloc(.method_declaration, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
	p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
	p.tree.set_field_row(id, &ast.slot_body, u32(body))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(asterisk, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(params, id)
	p.factory.set_parent_if_needed(ret_type, id)
	p.factory.set_parent_if_needed(body, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn parse_object_property_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	if p.token == .dot_dot_dot_token {
		p.next_token()
		expr := p.parse_assignment_expression_or_higher()
		id := p.factory.alloc(.spread_assignment, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.factory.set_parent_if_needed(expr, id)
		return p.finish_node(id, pos)
	}
	mut mods := mem.nil_node_list_id
	if _unlikely_(p.token == .async_keyword) {
		mods = p.parse_object_async_modifier_cold()
	}
	asterisk := p.parse_optional_token(.asterisk_token)
	if _unlikely_(asterisk == mem.nil_node_id
		&& (p.token == .get_keyword || p.token == .set_keyword)
		&& is_start_of_property_name_kind(p.peek_token())) {
		is_get := p.token == .get_keyword
		p.next_token()
		return p.parse_accessor_declaration(pos, mods, if is_get {
			ast.SyntaxKind.get_accessor
		} else {
			ast.SyntaxKind.set_accessor
		})
	}
	token_is_identifier := p.is_identifier()
	name := p.parse_property_name()
	if asterisk != mem.nil_node_id || p.token == .open_paren_token || p.token == .less_than_token {
		return p.parse_object_method_property(pos, mods, asterisk, name)
	}
	if !token_is_identifier || p.token == .colon_token {
		p.parse_expected(.colon_token)
		init := p.parse_assignment_expression_or_higher()
		id := p.factory.alloc(.property_assignment, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
		p.factory.set_parent_if_needed(name, id)
		p.factory.set_parent_if_needed(init, id)
		return p.finish_node(id, pos)
	}
	obj_init := if p.parse_optional(.equals_token) {
		p.parse_assignment_expression_or_higher()
	} else {
		mem.nil_node_id
	}
	id := p.factory.alloc(.shorthand_property_assignment, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_object_assignment_initializer, u32(obj_init))
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(obj_init, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_template_literal(is_tagged bool) mem.NodeId {
	if p.token == .no_substitution_template_literal {
		if !is_tagged && (p.sc.token_flags() & ast.tok_contains_invalid_escape) != 0 {
			p.re_scan_template_token(false)
		}
		return p.parse_literal_node(.no_substitution_template_literal)
	}
	return p.parse_template_expression(is_tagged)
}

@[noinline]
fn (mut p Parser) parse_template_expression(is_tagged bool) mem.NodeId {
	pos := p.node_pos()
	if !is_tagged && (p.sc.token_flags() & ast.tok_contains_invalid_escape) != 0 {
		p.re_scan_template_token(false)
	}
	head := p.parse_literal_node(.template_head)
	mut small := [4]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	spans_pos := p.node_pos()
	for {
		spos := p.node_pos()
		expr := p.parse_expression()
		mut lit := mem.nil_node_id
		if p.token == .close_brace_token {
			p.re_scan_template_token(is_tagged)
			lit = if p.token == .template_middle {
				p.parse_literal_node(.template_middle)
			} else {
				p.parse_literal_node(.template_tail)
			}
		} else {
			lit = p.create_missing_node(.template_tail, true, 1005, '}')
		}
		span := p.factory.alloc(.template_span, ast.nb_none, ast.nf_none, spos, spos)
		p.tree.set_field_row(span, &ast.slot_expression, u32(expr))
		p.tree.set_field_row(span, &ast.slot_literal, u32(lit))
		p.factory.set_parent_if_needed(expr, span)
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
	id := p.factory.alloc(.template_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_head, u32(head))
	p.tree.set_field_row(id, &ast.slot_template_spans, u32(span_list))
	p.factory.set_parent_if_needed(head, id)
	p.factory.set_list_parents(span_list, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_function_expression(mods mem.NodeListId) mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.function_keyword)
	asterisk := p.parse_optional_token(.asterisk_token)
	name := if p.is_identifier() { p.parse_identifier() } else { mem.nil_node_id }
	is_async := (p.tree.list_modifier_flags(mods) & ast.mf_async) != 0
	is_gen := asterisk != mem.nil_node_id
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.colon_token)
	body := p.parse_function_body(is_async, is_gen, false)
	id := p.factory.alloc(.function_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
	p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
	p.tree.set_field_row(id, &ast.slot_body, u32(body))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(asterisk, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(params, id)
	p.factory.set_parent_if_needed(ret_type, id)
	p.factory.set_parent_if_needed(body, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

@[noinline]
fn (mut p Parser) parse_class_expression(mods mem.NodeListId) mem.NodeId {
	return p.parse_class_like(.class_expression, p.node_pos(), mods)
}

@[noinline]
fn (mut p Parser) is_yield_expression() bool {
	if p.in_context(ast.nf_yield_context) {
		return true
	}
	return p.look_ahead_bool(fn (mut p Parser) bool {
		p.next_token()
		return !p.sc.has_preceding_line_break()
			&& (p.token == .identifier || ast.is_keyword_kind(p.token)
				|| p.token == .numeric_literal || p.token == .big_int_literal
				|| p.token == .string_literal)
	})
}

@[noinline]
fn (mut p Parser) parse_yield_expression() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.yield_keyword)
	if p.can_parse_semicolon() || p.token == .close_paren_token || p.token == .close_bracket_token
		|| p.token == .comma_token || p.token == .colon_token || p.token == .close_brace_token {
		return p.finish_node(p.factory.alloc(.yield_expression, ast.nb_none, ast.nf_none, pos, pos),
			pos)
	}
	asterisk := p.parse_optional_token(.asterisk_token)
	expr := p.parse_assignment_expression_or_higher()
	id := p.factory.alloc(.yield_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.factory.set_parent_if_needed(asterisk, id)
	p.factory.set_parent_if_needed(expr, id)
	return p.finish_node(id, pos)
}

// ── Arrow Functions, Parameters, Decorators, Property/Binding Names ───────────

@[inline]
fn (mut p Parser) is_arrow_function() bool {
	if p.token == .identifier {
		return p.sc.peek_next_is_equals_greater_same_line()
	}
	if p.token != .open_paren_token && p.token != .less_than_token && p.token != .async_keyword
		&& !ast.is_contextual_keyword_kind(p.token) {
		return false
	}
	return p.is_arrow_function_slow()
}

@[noinline]
fn (mut p Parser) is_arrow_function_slow() bool {
	if p.token == .async_keyword {
		return p.look_ahead_bool(fn (mut p Parser) bool {
			p.next_token()
			if p.sc.has_preceding_line_break() {
				return false
			}
			return p.is_arrow_function_after_async()
		})
	}
	if ast.is_contextual_keyword_kind(p.token) {
		return p.sc.peek_next_is_equals_greater_same_line()
	}
	if p.token == .open_paren_token || p.token == .less_than_token {
		is_paren := p.token == .open_paren_token
		start_pos := p.sc.token_start()
		if is_paren {
			if p.not_parenthesized_arrow.contains(start_pos) {
				return false
			}
			// Fast 1-to-3 token scanner check before creating snapshot + allocating AST nodes.
			m := p.sc.mark()
			t1 := p.sc.scan()
			if t1 == .close_paren_token {
				t2 := p.sc.scan()
				lb := p.sc.has_preceding_line_break()
				p.sc.rewind(m)
				if t2 == .equals_greater_than_token && !lb {
					return true
				}
				if t2 != .colon_token {
					p.not_parenthesized_arrow.insert(start_pos)
					return false
				}
			} else if t1 != .dot_dot_dot_token && t1 != .this_keyword && t1 != .open_brace_token
				&& t1 != .open_bracket_token && !ast.is_modifier_kind(t1) && t1 != .identifier
				&& !ast.is_contextual_keyword_kind(t1) {
				p.sc.rewind(m)
				p.not_parenthesized_arrow.insert(start_pos)
				return false
			} else if t1 == .identifier || ast.is_contextual_keyword_kind(t1) {
				t2 := p.sc.scan()
				if t2 == .close_paren_token {
					t3 := p.sc.scan()
					lb := p.sc.has_preceding_line_break()
					p.sc.rewind(m)
					if t3 == .equals_greater_than_token && !lb {
						return true
					}
					if t3 != .colon_token {
						p.not_parenthesized_arrow.insert(start_pos)
						return false
					}
				} else if t2 == .question_token {
					t3 := p.sc.scan()
					p.sc.rewind(m)
					if t3 != .colon_token && t3 != .comma_token && t3 != .equals_token
						&& t3 != .close_paren_token {
						p.not_parenthesized_arrow.insert(start_pos)
						return false
					}
				} else if t2 != .colon_token && t2 != .comma_token && t2 != .equals_token {
					p.sc.rewind(m)
					p.not_parenthesized_arrow.insert(start_pos)
					return false
				} else {
					p.sc.rewind(m)
				}
			} else {
				p.sc.rewind(m)
			}
		}
		is_arrow := p.look_ahead_bool(fn (mut p Parser) bool {
			prev_diags := p.diagnostics.len
			allow_ambig := p.token == .open_paren_token && p.is_unambiguous_paren_arrow_head()
			if p.token == .less_than_token {
				if p.language_variant == .jsx {
					// In TSX, `<T,>(` or `<T extends U>(` is generic arrow; `<Tag>` is JSX
					is_tsx_generic := p.look_ahead_bool(fn (mut p Parser) bool {
						p.next_token()
						if !p.is_identifier() && p.token != .const_keyword {
							return false
						}
						p.next_token()
						return p.token == .comma_token || p.token == .extends_keyword
							|| p.token == .equals_token
					})
					if !is_tsx_generic {
						return false
					}
				}
				p.try_parse_type_parameters()
				if p.diagnostics.len > prev_diags {
					return false
				}
			}
			if p.token != .open_paren_token {
				return false
			}
			_, close_ok := p.parse_parameter_list_checked()
			if !allow_ambig && !close_ok {
				return false
			}
			if p.token == .colon_token {
				diags_before_ret := p.diagnostics.len
				p.parse_return_type(.colon_token)
				if !allow_ambig && p.diagnostics.len > diags_before_ret {
					return false
				}
			}
			return p.token == .equals_greater_than_token && !p.sc.has_preceding_line_break()
		})
		if is_paren && !is_arrow {
			p.not_parenthesized_arrow.insert(start_pos)
		}
		return is_arrow
	}
	return false
}

@[noinline]
fn (mut p Parser) is_unambiguous_paren_arrow_head() bool {
	m := p.sc.mark()
	t1 := p.sc.scan()
	mut res := false
	if t1 == .close_paren_token {
		t2 := p.sc.scan()
		res = t2 == .colon_token || t2 == .open_brace_token || t2 == .equals_greater_than_token
	} else if t1 == .dot_dot_dot_token {
		res = true
	} else if ast.is_modifier_kind(t1) && t1 != .async_keyword {
		t2 := p.sc.scan()
		if t2 == .identifier || ast.is_contextual_keyword_kind(t2) {
			res = t2 != .as_keyword
		}
	} else if t1 == .identifier || ast.is_contextual_keyword_kind(t1) {
		t2 := p.sc.scan()
		if t2 == .colon_token {
			res = true
		} else if t2 == .question_token {
			t3 := p.sc.scan()
			res = t3 == .colon_token || t3 == .comma_token || t3 == .equals_token
				|| t3 == .close_paren_token
		}
	}
	p.sc.rewind(m)
	return res
}

fn (mut p Parser) is_arrow_function_after_async() bool {
	if p.is_identifier() {
		return p.next_token() == .equals_greater_than_token && !p.sc.has_preceding_line_break()
	}
	prev_diags := p.diagnostics.len
	allow_ambig := p.token == .open_paren_token && p.is_unambiguous_paren_arrow_head()
	if p.token == .less_than_token {
		p.try_parse_type_parameters()
		if p.diagnostics.len > prev_diags {
			return false
		}
	}
	if p.token != .open_paren_token {
		return false
	}
	saved := p.context_flags
	p.context_flags |= ast.nf_await_context
	p.context_flags &= ~ast.nf_yield_context
	_, close_ok := p.parse_parameter_list_checked()
	p.context_flags = saved
	if !allow_ambig && !close_ok {
		return false
	}
	if p.token == .colon_token {
		diags_before_ret := p.diagnostics.len
		p.parse_return_type(.colon_token)
		if !allow_ambig && p.diagnostics.len > diags_before_ret {
			return false
		}
	}
	return p.token == .equals_greater_than_token && !p.sc.has_preceding_line_break()
}

@[noinline]
fn (mut p Parser) parse_arrow_function() mem.NodeId {
	pos := p.node_pos()
	mods := if p.token == .async_keyword {
		tok := p.parse_token_node()
		p.factory.new_modifier_list_1(tok, pos, i32(p.sc.token_full_start()))
	} else {
		mem.nil_node_list_id
	}
	is_async := mods != mem.nil_node_list_id
	tparams := p.parse_type_parameters()
	saved := p.context_flags
	if is_async {
		p.context_flags |= ast.nf_await_context
	} else {
		p.context_flags &= ~ast.nf_await_context
	}
	p.context_flags &= ~ast.nf_yield_context
	params := if p.token == .open_paren_token {
		p.parse_parameter_list()
	} else {
		ppos := p.node_pos()
		pname := p.parse_identifier()
		param := p.finish_node(p.factory.new_parameter_declaration(mem.nil_node_list_id,
			mem.nil_node_id, pname, mem.nil_node_id, mem.nil_node_id, mem.nil_node_id, ppos,
			ppos, ast.nf_none), ppos)
		p.factory.new_node_list_1(param, ppos, i32(p.sc.token_full_start()))
	}
	ret_type := p.parse_return_type(.colon_token)
	arrow_tok := p.parse_expected_token(.equals_greater_than_token)
	body := if p.token == .open_brace_token {
		p.parse_block(true)
	} else {
		p.parse_assignment_expression_or_higher()
	}
	p.context_flags = saved
	return p.check_js_syntax(p.finish_node(p.factory.new_arrow_function(mods, tparams, params,
		ret_type, arrow_tok, body, pos, pos, ast.nf_none), pos))
}

fn (mut p Parser) parse_decorator() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.at_token)
	saved := p.set_context_flag(true, ast.nf_decorator_context)
	expr := if _unlikely_(p.in_context(ast.nf_await_context) && p.token == .await_keyword) {
		epos := p.node_pos()
		await_expr := p.parse_missing_identifier(1109, epos)
		p.next_token()
		p.parse_call_expression_rest(epos, await_expr)
	} else {
		p.parse_left_hand_side_expression_or_higher()
	}
	p.context_flags = saved
	return p.finish_node(p.factory.new_decorator(expr, pos, pos, ast.nf_none), pos)
}

fn (mut p Parser) parse_parameter_list() mem.NodeListId {
	params, _ := p.parse_parameter_list_checked()
	return params
}

fn (mut p Parser) parse_parameter_list_checked() (mem.NodeListId, bool) {
	open_pos := p.token_pos()
	if !p.parse_expected(.open_paren_token) {
		return p.factory.new_empty_node_list(open_pos, open_pos), false
	}
	params := p.parse_delimited_list(.parameters, parse_parameter_cb, false)
	close_ok := p.token == .close_paren_token
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	return params, close_ok
}

fn parse_parameter_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	mods := p.parse_modifiers(true, false)
	if (p.tree.list_modifier_flags(mods) & ast.mf_decorator) != 0 {
		p.has_decorated_parameter = true
	}
	dot_dot_dot := p.parse_optional_token(.dot_dot_dot_token)
	name := if p.token == .this_keyword {
		p.parse_token_node()
	} else if p.token == .private_identifier {
		npos := p.node_pos()
		p.parse_error_at_current_token(18009) // Private identifiers cannot be used as parameters.
		atom := p.sc.token_atom()
		p.identifier_count++
		has_uni := p.sc.has_unicode_escape()
		p.next_token()
		init_flags := if _unlikely_(has_uni) {
			ast.nf_identifier_has_unicode_escape
		} else {
			ast.nf_none
		}
		p.finish_node(p.factory.new_identifier(atom, npos, npos, init_flags), npos)
	} else {
		p.parse_binding_name()
	}
	qtok := p.parse_optional_token(.question_token)
	type_node := p.parse_type_annotation()
	init := if p.parse_optional(.equals_token) {
		p.parse_assignment_expression_or_higher()
	} else {
		mem.nil_node_id
	}
	return p.check_js_syntax(p.finish_node(p.factory.new_parameter_declaration(mods, dot_dot_dot,
		name, qtok, type_node, init, pos, pos, ast.nf_none), pos))
}

@[inline]
fn is_lhs_expression_kind(kind ast.SyntaxKind) bool {
	return match kind {
		.property_access_expression, .element_access_expression, .new_expression,
		.call_expression, .jsx_element, .jsx_self_closing_element, .jsx_fragment,
		.tagged_template_expression, .array_literal_expression, .parenthesized_expression,
		.object_literal_expression, .class_expression, .function_expression, .identifier,
		.private_identifier, .regular_expression_literal, .numeric_literal,
		.big_int_literal, .string_literal, .no_substitution_template_literal,
		.template_expression, .false_keyword, .null_keyword, .this_keyword,
		.true_keyword, .super_keyword, .non_null_expression,
		.expression_with_type_arguments, .meta_property, .import_keyword,
		.missing_declaration, .omitted_expression {
			true
		}
		else {
			false
		}
	}
}

@[inline]
fn is_start_of_property_name_kind(tok ast.SyntaxKind) bool {
	return tok == .identifier || tok == .private_identifier || tok == .string_literal
		|| tok == .numeric_literal || tok == .big_int_literal
		|| tok == .open_bracket_token || ast.is_keyword_kind(tok)
}

@[inline]
fn (p &Parser) is_start_of_property_name() bool {
	return is_start_of_property_name_kind(p.token)
}

fn (mut p Parser) parse_property_name() mem.NodeId {
	if p.token == .string_literal || p.token == .numeric_literal || p.token == .big_int_literal {
		return p.parse_literal_node(p.token)
	}
	if p.token == .private_identifier {
		return p.parse_private_identifier()
	}
	if p.token == .open_bracket_token {
		pos := p.node_pos()
		open_pos := p.token_pos()
		p.next_token()
		expr := p.parse_assignment_expression_or_higher()
		p.parse_expected_matching(.close_bracket_token, .open_bracket_token, open_pos)
		return p.finish_node(p.factory.new_computed_property_name(expr, pos, pos, ast.nf_none), pos)
	}
	return p.parse_identifier_name()
}

fn (mut p Parser) parse_binding_name() mem.NodeId {
	if p.token == .open_brace_token {
		return p.parse_object_binding_pattern()
	}
	if p.token == .open_bracket_token {
		return p.parse_array_binding_pattern()
	}
	return p.parse_identifier()
}

fn (mut p Parser) parse_object_binding_pattern() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	elems := p.parse_delimited_list(.object_binding_elements, parse_object_binding_element_cb, false)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	id := p.factory.alloc(.object_binding_pattern, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_elements, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

fn parse_object_binding_element_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	dot_dot_dot := p.parse_optional_token(.dot_dot_dot_token)
	mut prop_name := mem.nil_node_id
	mut name := mem.nil_node_id
	if dot_dot_dot == mem.nil_node_id && (p.token == .open_bracket_token
		|| p.token == .string_literal || p.token == .numeric_literal || p.token == .big_int_literal
		|| p.peek_token() == .colon_token) {
		prop_name = p.parse_property_name()
		p.parse_expected(.colon_token)
		name = p.parse_binding_name()
	} else {
		name = p.parse_binding_name()
	}
	init := if p.parse_optional(.equals_token) {
		p.parse_assignment_expression_or_higher()
	} else {
		mem.nil_node_id
	}
	id := p.factory.alloc(.binding_element, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_dot_dot_dot_token, u32(dot_dot_dot))
	p.tree.set_field_row(id, &ast.slot_property_name, u32(prop_name))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
	p.factory.set_parent_if_needed(dot_dot_dot, id)
	p.factory.set_parent_if_needed(prop_name, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(init, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_array_binding_pattern() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_bracket_token)
	elems := p.parse_delimited_list(.array_binding_elements, parse_array_binding_element_cb, false)
	p.parse_expected_matching(.close_bracket_token, .open_bracket_token, open_pos)
	id := p.factory.alloc(.array_binding_pattern, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_elements, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

fn parse_array_binding_element_cb(mut p Parser) mem.NodeId {
	if p.token == .comma_token {
		pos := p.node_pos()
		return p.finish_node_with_end(p.factory.alloc(.omitted_expression, ast.nb_none, ast.nf_none,
			pos, pos), pos, pos)
	}
	pos := p.node_pos()
	dot_dot_dot := p.parse_optional_token(.dot_dot_dot_token)
	name := p.parse_binding_name()
	init := if p.parse_optional(.equals_token) {
		p.parse_assignment_expression_or_higher()
	} else {
		mem.nil_node_id
	}
	id := p.factory.alloc(.binding_element, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_dot_dot_dot_token, u32(dot_dot_dot))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
	p.factory.set_parent_if_needed(dot_dot_dot, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(init, id)
	return p.finish_node(id, pos)
}
