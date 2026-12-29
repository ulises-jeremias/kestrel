module parser

import ast
import mem

// ── Statements & Declarations ─────────────────────────────────────────────────

fn (mut p Parser) next_token_is_identifier_or_keyword_on_same_line() bool {
	m := p.sc.mark()
	nt := p.sc.scan()
	lb := p.sc.has_preceding_line_break()
	p.sc.rewind(m)
	return !lb && (nt == .identifier || ast.is_keyword_kind(nt))
}

fn (mut p Parser) is_start_of_statement() bool {
	return match p.token {
		.semicolon_token, .open_brace_token, .var_keyword, .let_keyword, .function_keyword,
		.if_keyword, .do_keyword, .while_keyword, .for_keyword, .continue_keyword, .break_keyword,
		.return_keyword, .with_keyword, .switch_keyword, .throw_keyword, .try_keyword,
		.catch_keyword, .finally_keyword, .debugger_keyword, .const_keyword, .enum_keyword,
		.class_keyword, .interface_keyword, .type_keyword, .module_keyword, .namespace_keyword,
		.declare_keyword, .import_keyword, .export_keyword, .at_token, .async_keyword,
		.abstract_keyword, .using_keyword, .await_keyword {
			true
		}
		.accessor_keyword, .public_keyword, .private_keyword, .protected_keyword,
		.static_keyword, .readonly_keyword {
			p.is_start_of_declaration() || !p.next_token_is_identifier_or_keyword_on_same_line()
		}
		else {
			p.is_start_of_expression()
		}
	}
}

@[noinline]
fn (mut p Parser) parse_statement() mem.NodeId {
	if !p.enter_depth() {
		return p.parse_empty_statement()
	}
	if _unlikely_(p.is_js() && p.sc.has_preceding_jsdoc_comment()) {
		res := p.parse_statement_with_jsdoc()
		p.exit_depth()
		return res
	}
	res := p.parse_statement_inner()
	p.exit_depth()
	return res
}

@[noinline]
fn (mut p Parser) parse_statement_with_jsdoc() mem.NodeId {
	jsdoc_nodes := p.parse_preceding_jsdoc_comments()
	mut res := p.parse_statement_inner()
	if jsdoc_nodes.len > 0 && res != mem.nil_node_id {
		p.tree.add_flags(res, ast.nf_has_jsdoc)
		p.set_jsdoc_cache(res, jsdoc_nodes)
		if p.is_js() {
			res = p.reparse_node_with_jsdoc(res, jsdoc_nodes)
		}
	}
	return res
}

fn (mut p Parser) parse_statement_inner() mem.NodeId {
	mut res := mem.nil_node_id
	match p.token {
		.semicolon_token {
			res = p.parse_empty_statement()
		}
		.open_brace_token {
			res = p.parse_block(false)
		}
		.var_keyword {
			res = p.parse_variable_statement(mem.nil_node_list_id)
		}
		.let_keyword {
			if p.is_let_declaration() {
				res = p.parse_variable_statement(mem.nil_node_list_id)
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		.using_keyword {
			if p.is_using_declaration() {
				res = p.parse_variable_statement(mem.nil_node_list_id)
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		.await_keyword {
			if p.is_await_using_declaration() {
				res = p.parse_variable_statement(mem.nil_node_list_id)
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		.function_keyword {
			res = p.parse_function_declaration(mem.nil_node_list_id)
		}
		.class_keyword {
			res = p.parse_class_declaration(mem.nil_node_list_id)
		}
		.if_keyword {
			res = p.parse_if_statement()
		}
		.do_keyword {
			res = p.parse_do_statement()
		}
		.while_keyword {
			res = p.parse_while_statement()
		}
		.for_keyword {
			res = p.parse_for_or_for_in_or_for_of_statement()
		}
		.continue_keyword {
			res = p.parse_break_or_continue_statement(.continue_statement)
		}
		.break_keyword {
			res = p.parse_break_or_continue_statement(.break_statement)
		}
		.return_keyword {
			res = p.parse_return_statement()
		}
		.with_keyword {
			res = p.parse_with_statement()
		}
		.switch_keyword {
			res = p.parse_switch_statement()
		}
		.throw_keyword {
			res = p.parse_throw_statement()
		}
		.try_keyword, .catch_keyword, .finally_keyword {
			res = p.parse_try_statement()
		}
		.debugger_keyword {
			res = p.parse_debugger_statement()
		}
		.import_keyword {
			nt := p.peek_token()
			if nt == .open_paren_token || nt == .dot_token {
				res = p.parse_expression_or_labeled_statement()
			} else {
				res = p.parse_import_declaration_or_import_equals(mem.nil_node_list_id)
			}
		}
		.export_keyword {
			res = p.parse_declaration()
		}
		.declare_keyword {
			if p.is_start_of_declaration() {
				res = p.parse_declaration()
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		.const_keyword {
			if p.peek_token() == .enum_keyword {
				res = p.parse_declaration()
			} else {
				res = p.parse_variable_statement(mem.nil_node_list_id)
			}
		}
		.enum_keyword {
			res = p.parse_enum_declaration_at(p.node_pos(), mem.nil_node_list_id)
		}
		.interface_keyword {
			nt, lb := p.peek_token_lb()
			if !lb && nt == .identifier {
				res = p.parse_interface_declaration_at(p.node_pos(), mem.nil_node_list_id)
			} else if p.is_start_of_declaration() {
				res = p.parse_declaration()
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		.type_keyword {
			nt, lb := p.peek_token_lb()
			if !lb && nt == .identifier {
				res = p.parse_type_alias_declaration_at(p.node_pos(), mem.nil_node_list_id)
			} else if p.is_start_of_declaration() {
				res = p.parse_declaration()
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		.async_keyword {
			nt, lb := p.peek_token_lb()
			if nt == .function_keyword && !lb {
				res = p.parse_declaration()
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		.at_token {
			res = p.parse_declaration()
		}
		.module_keyword, .namespace_keyword, .global_keyword, .abstract_keyword, .public_keyword,
		.private_keyword, .protected_keyword, .static_keyword, .readonly_keyword,
		.accessor_keyword {
			if p.is_start_of_declaration() {
				res = p.parse_declaration()
			} else {
				res = p.parse_expression_or_labeled_statement()
			}
		}
		else {
			res = p.parse_expression_or_labeled_statement()
		}
	}
	return res
}

fn (mut p Parser) is_let_declaration() bool {
	if p.token != .let_keyword {
		return false
	}
	m := p.sc.mark()
	nt := p.sc.scan()
	p.sc.rewind(m)
	return nt == .open_brace_token || nt == .open_bracket_token || nt == .identifier
		|| ast.is_contextual_keyword_kind(nt)
}

fn (mut p Parser) is_using_declaration() bool {
	if p.token != .using_keyword {
		return false
	}
	m := p.sc.mark()
	nt := p.sc.scan()
	lb := p.sc.has_preceding_line_break()
	p.sc.rewind(m)
	return !lb && (nt == .identifier || ast.is_contextual_keyword_kind(nt))
}

fn (mut p Parser) is_await_using_declaration() bool {
	if p.token != .await_keyword {
		return false
	}
	m := p.sc.mark()
	t1 := p.sc.scan()
	if t1 != .using_keyword || p.sc.has_preceding_line_break() {
		p.sc.rewind(m)
		return false
	}
	t2 := p.sc.scan()
	lb2 := p.sc.has_preceding_line_break()
	p.sc.rewind(m)
	return !lb2 && (t2 == .identifier || ast.is_contextual_keyword_kind(t2))
}

@[noinline]
fn (mut p Parser) is_start_of_declaration() bool {
	return p.look_ahead_bool(fn (mut p Parser) bool {
		mut has_modifiers := false
		mut has_ambient_or_export := false
		for p.token == .at_token || ast.is_modifier_kind(p.token) {
			has_modifiers = true
			if p.token == .at_token {
				p.parse_decorator()
				continue
			}
			if p.token == .async_keyword {
				nt := p.next_token()
				if nt == .function_keyword && !p.sc.has_preceding_line_break() {
					return true
				}
				return false
			}
			if p.token == .const_keyword {
				return true
			}
			if p.token == .default_keyword {
				return true
			}
			if p.token == .export_keyword || p.token == .declare_keyword {
				has_ambient_or_export = true
				p.next_token()
				continue
			}
			p.next_token()
		}
		match p.token {
			.function_keyword, .class_keyword, .enum_keyword, .var_keyword, .let_keyword,
			.const_keyword, .using_keyword, .import_keyword, .export_keyword {
				return true
			}
			.interface_keyword {
				nt := p.next_token()
				return has_modifiers || (!p.sc.has_preceding_line_break() && p.is_identifier()
					&& nt != .unknown)
			}
			.type_keyword {
				_ = p.next_token()
				return has_modifiers || (!p.sc.has_preceding_line_break() && p.is_identifier())
			}
			.module_keyword, .namespace_keyword {
				nt := p.next_token()
				return has_modifiers || (!p.sc.has_preceding_line_break()
					&& (nt == .string_literal || p.is_identifier()))
			}
			.global_keyword {
				nt := p.next_token()
				return has_ambient_or_export
					|| (!p.sc.has_preceding_line_break() && nt == .open_brace_token)
			}
			else {
				return false
			}
		}
	})
}

fn (mut p Parser) parse_modifiers(allow_decorators bool, stop_on_async_without_fn bool) mem.NodeListId {
	return p.parse_modifiers_ex(allow_decorators, stop_on_async_without_fn, false)
}

@[noinline]
fn (mut p Parser) parse_modifiers_ex(allow_decorators bool, stop_on_async_without_fn bool, permit_const_as_modifier bool) mem.NodeListId {
	if p.token != .at_token && !ast.is_modifier_kind(p.token) {
		return mem.nil_node_list_id
	}
	mut small := [8]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	start_pos := p.node_pos()
	for {
		if p.token == .at_token {
			if !allow_decorators {
				break
			}
			dec := p.parse_decorator()
			if count < 8 {
				small[count] = dec
			} else {
				if count == 8 {
					for k in 0 .. 8 {
						p.push_scratch(small[k])
					}
				}
				p.push_scratch(dec)
			}
			count++
			continue
		}
		if !ast.is_modifier_kind(p.token) {
			break
		}
		if stop_on_async_without_fn && p.token == .async_keyword {
			nt, lb := p.peek_token_lb()
			is_async_fn := !lb
				&& (nt == .function_keyword || nt == .identifier || ast.is_keyword_kind(nt)
					|| nt == .open_bracket_token || nt == .asterisk_token)
			if !is_async_fn {
				break
			}
		}
		if p.token == .const_keyword && !permit_const_as_modifier {
			if p.peek_token() != .enum_keyword {
				break
			}
		}
		if p.token == .in_keyword || p.token == .out_keyword {
			// Only modifiers inside type parameter lists
			break
		}
		// Inside class/interface/parameter members, a modifier keyword followed by `:`, `(`, `<`, `?`, `=`, `;`, `,`, `}`, `)`, `!` is a member/param name, not a modifier.
		if !stop_on_async_without_fn {
			nt := p.peek_token()
			is_member_name := nt == .colon_token || nt == .open_paren_token || nt == .less_than_token
				|| nt == .question_token || nt == .equals_token || nt == .semicolon_token
				|| nt == .comma_token || nt == .close_brace_token || nt == .close_paren_token
				|| nt == .exclamation_token
			if is_member_name {
				break
			}
		}
		tok := p.parse_token_node()
		if count < 8 {
			small[count] = tok
		} else {
			if count == 8 {
				for k in 0 .. 8 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(tok)
		}
		count++
	}
	if count == 0 {
		return mem.nil_node_list_id
	}
	end := i32(p.sc.token_full_start())
	if count == 1 {
		return p.factory.new_modifier_list_1(small[0], start_pos, end)
	}
	if count <= 8 {
		return p.factory.new_modifier_list_ptr(&small[0], count, start_pos, end)
	}
	res := p.factory.new_modifier_list_ptr(&p.list_scratch[scratch_base], count, start_pos, end)
	p.trim_scratch(scratch_base)
	return res
}

@[noinline]
fn (mut p Parser) parse_declaration() mem.NodeId {
	pos := p.node_pos()
	mods := p.parse_modifiers(true, true)
	mflags := p.tree.list_modifier_flags(mods)
	is_ambient := (mflags & ast.mf_ambient) != 0
	saved_ctx := if is_ambient { p.set_context_flag(true, ast.nf_ambient) } else { p.context_flags }
	defer {
		p.context_flags = saved_ctx
	}

	if (mflags & ast.mf_export) != 0 && p.token != .function_keyword && p.token != .class_keyword
		&& p.token != .interface_keyword && p.token != .enum_keyword
		&& p.token != .module_keyword && p.token != .namespace_keyword && p.token != .var_keyword
		&& p.token != .let_keyword && p.token != .const_keyword && p.token != .using_keyword
		&& p.token != .await_keyword && p.token != .import_keyword && p.token != .global_keyword {
		if p.token == .type_keyword {
			nt := p.peek_token()
			if nt != .asterisk_token && nt != .open_brace_token {
				return p.parse_type_alias_declaration_at(pos, mods)
			}
		}
		// export default / export = / export * / export { ... } / export type * / export type { ... } / export as namespace
		return p.parse_export_declaration_rest(pos, mods)
	}

	match p.token {
		.var_keyword, .let_keyword, .const_keyword, .using_keyword, .await_keyword {
			if p.token == .const_keyword && p.peek_token() == .enum_keyword {
				// const enum
				const_tok := p.parse_token_node()
				scratch_base := p.list_scratch.len
				for m in p.tree.list_slice(mods) {
					p.push_scratch(m)
				}
				p.push_scratch(const_tok)
				new_mods := p.factory.new_modifier_list_ptr(&p.list_scratch[scratch_base],
					p.list_scratch.len - scratch_base, pos, i32(p.sc.token_full_start()))
				p.trim_scratch(scratch_base)
				return p.parse_enum_declaration_at(pos, new_mods)
			}
			return p.parse_variable_statement_at(pos, mods)
		}
		.function_keyword {
			return p.parse_function_declaration_at(pos, mods)
		}
		.class_keyword {
			return p.parse_class_declaration_at(pos, mods)
		}
		.interface_keyword {
			return p.parse_interface_declaration_at(pos, mods)
		}
		.type_keyword {
			return p.parse_type_alias_declaration_at(pos, mods)
		}
		.enum_keyword {
			return p.parse_enum_declaration_at(pos, mods)
		}
		.module_keyword, .namespace_keyword, .global_keyword {
			return p.parse_module_declaration_at(pos, mods)
		}
		.import_keyword {
			return p.parse_import_declaration_or_import_equals_at(pos, mods)
		}
		else {
			if mods != mem.nil_node_list_id {
				p.parse_error_at_position(p.node_pos(), 0, 1146) // Declaration expected.
			} else {
				p.parse_error_at_current_token(1128) // Declaration or statement expected.
			}
			return p.finish_node(p.factory.alloc(.missing_declaration, ast.nb_none, ast.nf_none, pos,
				pos), pos)
		}
	}
}

fn (mut p Parser) parse_empty_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.semicolon_token)
	return p.finish_node(p.factory.alloc(.empty_statement, ast.nb_none, ast.nf_none, pos, pos), pos)
}

@[noinline]
fn (mut p Parser) parse_block(is_fn_body bool) mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	if !p.parse_expected(.open_brace_token) {
		return p.finish_node_with_end(p.factory.new_block(mem.empty_node_list_id, false, pos, pos,
			ast.nf_none), pos, pos)
	}
	saved_yield := p.context_flags
	if is_fn_body {
		// Wait: caller sets yield/await context for function bodies
	}
	_ = saved_yield
	stmts := p.parse_list(.block_statements, parse_statement_cb)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	end := i32(p.sc.token_full_start())
	multi_line := p.has_line_break_between(pos, end)
	return p.finish_node(p.factory.new_block(stmts, multi_line, pos, pos, ast.nf_none), pos)
}

fn (mut p Parser) parse_variable_statement(mods mem.NodeListId) mem.NodeId {
	return p.parse_variable_statement_at(p.node_pos(), mods)
}

@[noinline]
fn (mut p Parser) parse_variable_statement_at(pos i32, mods mem.NodeListId) mem.NodeId {
	decl_list := p.parse_variable_declaration_list(false)
	p.parse_semicolon()
	return p.check_js_syntax(p.finish_node(p.factory.new_variable_statement(mods, decl_list,
		pos, pos, ast.nf_none), pos))
}

fn (mut p Parser) parse_variable_declaration_list(in_for_header bool) mem.NodeId {
	pos := p.node_pos()
	mut list_flags := ast.nf_none
	match p.token {
		.var_keyword {
			p.next_token()
		}
		.let_keyword {
			list_flags |= ast.nf_let
			p.next_token()
		}
		.const_keyword {
			list_flags |= ast.nf_const
			p.next_token()
		}
		.using_keyword {
			list_flags |= ast.nf_using
			p.next_token()
		}
		.await_keyword {
			list_flags |= ast.nf_await_using
			p.next_token() // await
			p.parse_expected(.using_keyword)
		}
		else {}
	}
	saved := if in_for_header {
		p.set_context_flag(true, ast.nf_disallow_in_context)
	} else {
		p.context_flags
	}
	decls := p.parse_delimited_list(.variable_declarations, parse_variable_declaration_cb, false)
	p.context_flags = saved
	return p.finish_node(p.factory.new_variable_declaration_list(decls, pos, pos, list_flags), pos)
}

@[noinline]
fn parse_variable_declaration_cb(mut p Parser) mem.NodeId {
	return p.parse_variable_declaration()
}

@[noinline]
fn (mut p Parser) parse_variable_declaration() mem.NodeId {
	pos := p.node_pos()
	name := if p.token == .private_identifier {
		npos := p.node_pos()
		p.parse_error_at_current_token(18029)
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
	excl := if p.token == .exclamation_token && !p.sc.has_preceding_line_break() {
		p.parse_token_node()
	} else {
		mem.nil_node_id
	}
	type_node := p.parse_type_annotation()
	init := if p.parse_optional(.equals_token) {
		p.parse_assignment_expression_or_higher()
	} else {
		mem.nil_node_id
	}
	return p.check_js_syntax(p.finish_node(p.factory.new_variable_declaration(name, excl,
		type_node, init, pos, pos, ast.nf_none), pos))
}

@[noinline]
fn (mut p Parser) parse_if_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.if_keyword)
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)
	expr := p.parse_expression()
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	then_stmt := p.parse_statement()
	if !p.is_js() && !p.is_declaration_file() && p.tree.kind(then_stmt) == .empty_statement {
		mut s := int(p.tree.pos(then_stmt))
		e := int(p.tree.end(then_stmt))
		for s < e && (p.source_text[s] == ` ` || p.source_text[s] == `\t`
			|| p.source_text[s] == `\n` || p.source_text[s] == `\r`) {
			s++
		}
		if e > s {
			p.parse_error_at_position(s, e - s, 1313)
		}
	}
	else_stmt := if p.parse_optional(.else_keyword) {
		p.parse_statement()
	} else {
		mem.nil_node_id
	}
	id := p.factory.alloc(.if_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.tree.set_field_row(id, &ast.slot_then_statement, u32(then_stmt))
	p.tree.set_field_row(id, &ast.slot_else_statement, u32(else_stmt))
	p.factory.set_parent_if_needed(expr, id)
	p.factory.set_parent_if_needed(then_stmt, id)
	p.factory.set_parent_if_needed(else_stmt, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_do_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.do_keyword)
	stmt := p.parse_statement()
	p.parse_expected(.while_keyword)
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)
	expr := p.parse_expression()
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	p.parse_optional(.semicolon_token)
	id := p.factory.alloc(.do_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_statement, u32(stmt))
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.factory.set_parent_if_needed(stmt, id)
	p.factory.set_parent_if_needed(expr, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_while_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.while_keyword)
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)
	expr := p.parse_expression()
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	stmt := p.parse_statement()
	id := p.factory.alloc(.while_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.tree.set_field_row(id, &ast.slot_statement, u32(stmt))
	p.factory.set_parent_if_needed(expr, id)
	p.factory.set_parent_if_needed(stmt, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_for_or_for_in_or_for_of_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.for_keyword)
	await_mod := p.parse_optional_token(.await_keyword)
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)

	mut init := mem.nil_node_id
	if p.token != .semicolon_token {
		if p.token == .var_keyword || p.token == .const_keyword
			|| (p.token == .let_keyword && p.is_let_declaration())
			|| (p.token == .using_keyword && p.is_using_declaration())
			|| (p.token == .await_keyword && p.is_await_using_declaration()) {
			init = p.parse_variable_declaration_list(true)
		} else {
			saved := p.set_context_flag(true, ast.nf_disallow_in_context)
			init = p.parse_expression()
			p.context_flags = saved
		}
	}

	if p.parse_optional(.in_keyword) {
		expr := p.parse_expression()
		p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
		stmt := p.parse_statement()
		id := p.factory.alloc(.for_in_statement, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.tree.set_field_row(id, &ast.slot_statement, u32(stmt))
		p.factory.set_parent_if_needed(init, id)
		p.factory.set_parent_if_needed(expr, id)
		p.factory.set_parent_if_needed(stmt, id)
		return p.finish_node(id, pos)
	}
	if p.parse_optional(.of_keyword) {
		expr := p.parse_assignment_expression_or_higher()
		p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
		stmt := p.parse_statement()
		id := p.factory.alloc(.for_of_statement, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_await_modifier, u32(await_mod))
		p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.tree.set_field_row(id, &ast.slot_statement, u32(stmt))
		p.factory.set_parent_if_needed(await_mod, id)
		p.factory.set_parent_if_needed(init, id)
		p.factory.set_parent_if_needed(expr, id)
		p.factory.set_parent_if_needed(stmt, id)
		return p.finish_node(id, pos)
	}

	p.parse_expected(.semicolon_token)
	cond := if p.token != .semicolon_token { p.parse_expression() } else { mem.nil_node_id }
	p.parse_expected(.semicolon_token)
	incr := if p.token != .close_paren_token { p.parse_expression() } else { mem.nil_node_id }
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	stmt := p.parse_statement()

	id := p.factory.alloc(.for_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
	p.tree.set_field_row(id, &ast.slot_condition, u32(cond))
	p.tree.set_field_row(id, &ast.slot_incrementor, u32(incr))
	p.tree.set_field_row(id, &ast.slot_statement, u32(stmt))
	p.factory.set_parent_if_needed(init, id)
	p.factory.set_parent_if_needed(cond, id)
	p.factory.set_parent_if_needed(incr, id)
	p.factory.set_parent_if_needed(stmt, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_break_or_continue_statement(kind ast.SyntaxKind) mem.NodeId {
	pos := p.node_pos()
	p.next_token()
	label := if !p.can_parse_semicolon() && p.is_identifier() {
		p.parse_identifier()
	} else {
		mem.nil_node_id
	}
	p.parse_semicolon()
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_label, u32(label))
	p.factory.set_parent_if_needed(label, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_return_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.return_keyword)
	expr := if !p.can_parse_semicolon() { p.parse_expression() } else { mem.nil_node_id }
	p.parse_semicolon()
	id := p.factory.alloc(.return_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.factory.set_parent_if_needed(expr, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_with_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.with_keyword)
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)
	expr := p.parse_expression()
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	saved := p.set_context_flag(true, ast.nf_in_with_statement)
	stmt := p.parse_statement()
	p.context_flags = saved
	id := p.factory.alloc(.with_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.tree.set_field_row(id, &ast.slot_statement, u32(stmt))
	p.factory.set_parent_if_needed(expr, id)
	p.factory.set_parent_if_needed(stmt, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_switch_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.switch_keyword)
	open_pos := p.token_pos()
	p.parse_expected(.open_paren_token)
	expr := p.parse_expression()
	p.parse_expected_matching(.close_paren_token, .open_paren_token, open_pos)
	cb_pos := p.node_pos()
	cb_open := p.token_pos()
	p.parse_expected(.open_brace_token)
	clauses := p.parse_list(.switch_clauses, parse_case_or_default_clause_cb)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, cb_open)
	case_block := p.finish_node(p.factory.alloc(.case_block, ast.nb_none, ast.nf_none, cb_pos,
		cb_pos), cb_pos)
	p.tree.set_field_row(case_block, &ast.slot_clauses, u32(clauses))
	p.factory.set_list_parents(clauses, case_block)

	id := p.factory.alloc(.switch_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.tree.set_field_row(id, &ast.slot_case_block, u32(case_block))
	p.factory.set_parent_if_needed(expr, id)
	p.factory.set_parent_if_needed(case_block, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn parse_case_or_default_clause_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	if p.token == .case_keyword {
		p.next_token()
		expr := p.parse_expression()
		p.parse_expected(.colon_token)
		stmts := p.parse_list(.switch_clause_statements, parse_statement_cb)
		id := p.factory.alloc(.case_clause, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.tree.set_field_row(id, &ast.slot_statements, u32(stmts))
		p.factory.set_parent_if_needed(expr, id)
		p.factory.set_list_parents(stmts, id)
		return p.finish_node(id, pos)
	}
	p.parse_expected(.default_keyword)
	p.parse_expected(.colon_token)
	stmts := p.parse_list(.switch_clause_statements, parse_statement_cb)
	id := p.factory.alloc(.default_clause, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_statements, u32(stmts))
	p.factory.set_list_parents(stmts, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_throw_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.throw_keyword)
	if p.sc.has_preceding_line_break() {
		p.parse_error_at_current_token(1142) // Line break not permitted here.
	}
	expr := p.parse_expression()
	p.parse_semicolon()
	id := p.factory.alloc(.throw_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.factory.set_parent_if_needed(expr, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_try_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.try_keyword)
	try_block := p.parse_block(false)
	catch_clause := if p.token == .catch_keyword { p.parse_catch_clause() } else { mem.nil_node_id }
	finally_block := if p.parse_optional(.finally_keyword) {
		p.parse_block(false)
	} else {
		mem.nil_node_id
	}
	if catch_clause == mem.nil_node_id && finally_block == mem.nil_node_id {
		p.parse_error_at_current_token(1005, 'finally')
	}
	id := p.factory.alloc(.try_statement, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_try_block, u32(try_block))
	p.tree.set_field_row(id, &ast.slot_catch_clause, u32(catch_clause))
	p.tree.set_field_row(id, &ast.slot_finally_block, u32(finally_block))
	p.factory.set_parent_if_needed(try_block, id)
	p.factory.set_parent_if_needed(catch_clause, id)
	p.factory.set_parent_if_needed(finally_block, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_catch_clause() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.catch_keyword)
	mut vdecl := mem.nil_node_id
	if p.parse_optional(.open_paren_token) {
		vpos := p.node_pos()
		vname := p.parse_binding_name()
		vtype := p.parse_type_annotation()
		vdecl = p.finish_node(p.factory.new_variable_declaration(vname, mem.nil_node_id, vtype,
			mem.nil_node_id, vpos, vpos, ast.nf_none), vpos)
		p.parse_expected(.close_paren_token)
	}
	blk := p.parse_block(false)
	id := p.factory.alloc(.catch_clause, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_variable_declaration, u32(vdecl))
	p.tree.set_field_row(id, &ast.slot_block, u32(blk))
	p.factory.set_parent_if_needed(vdecl, id)
	p.factory.set_parent_if_needed(blk, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_debugger_statement() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.debugger_keyword)
	p.parse_semicolon()
	return p.finish_node(p.factory.alloc(.debugger_statement, ast.nb_none, ast.nf_none, pos, pos),
		pos)
}

@[noinline]
fn (mut p Parser) parse_expression_or_labeled_statement() mem.NodeId {
	pos := p.node_pos()
	expr := p.parse_expression()
	if p.tree.kind(expr) == .identifier && p.parse_optional(.colon_token) {
		stmt := p.parse_statement()
		id := p.factory.alloc(.labeled_statement, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_label, u32(expr))
		p.tree.set_field_row(id, &ast.slot_statement, u32(stmt))
		p.factory.set_parent_if_needed(expr, id)
		p.factory.set_parent_if_needed(stmt, id)
		return p.finish_node(id, pos)
	}
	p.parse_error_for_missing_semicolon(expr)
	return p.finish_node(p.factory.new_expression_statement(expr, pos, pos, ast.nf_none), pos)
}

fn (mut p Parser) parse_error_for_missing_semicolon(expr mem.NodeId) {
	if p.parse_optional(.semicolon_token) || p.can_parse_semicolon() {
		return
	}
	if p.tree.kind(expr) == .identifier && p.tree.end(expr) > p.tree.pos(expr)
		&& p.token != .unknown {
		mut s := int(p.tree.pos(expr))
		e := int(p.tree.end(expr))
		for s < e && (p.source_text[s] == ` ` || p.source_text[s] == `\t`
			|| p.source_text[s] == `\n` || p.source_text[s] == `\r`) {
			s++
		}
		if e > s {
			dlen := e - s
			txt := p.source_text[s..e]
			if txt == 'let' || txt == 'var' || txt == 'const' {
				p.parse_error_at_position(s, e - s, 1440)
				return
			}
			if txt == 'interface' {
				if p.token == .open_brace_token {
					p.parse_error_at_current_token(1438)
				} else {
					p.parse_error_at_current_token(2427, p.current_token_error_text())
				}
				return
			}
			if txt == 'is' {
				tend := p.sc.token_start()
				p.parse_error_at_position(s, if tend > s { tend - s } else { dlen }, 1228)
				return
			}
			if txt == 'module' || txt == 'namespace' {
				if p.token == .open_brace_token {
					p.parse_error_at_current_token(1437)
				} else {
					p.parse_error_at_current_token(2819, p.current_token_error_text())
				}
				return
			}
			if txt == 'type' {
				if p.token == .equals_token {
					p.parse_error_at_current_token(1439)
				} else {
					p.parse_error_at_current_token(2457, p.current_token_error_text())
				}
				return
			}
			p.parse_error_at_position(s, dlen, 1434)
			return
		}
	}
	p.parse_semicolon()
}

// ── Functions, Classes, Interfaces, Type Aliases, Enums, Modules ──────────────

fn (mut p Parser) parse_function_declaration(mods mem.NodeListId) mem.NodeId {
	return p.parse_function_declaration_at(p.node_pos(), mods)
}

@[noinline]
fn (mut p Parser) parse_function_declaration_at(pos i32, mods mem.NodeListId) mem.NodeId {
	p.parse_expected(.function_keyword)
	asterisk := p.parse_optional_token(.asterisk_token)
	name := if p.is_identifier() { p.parse_identifier() } else { mem.nil_node_id }
	is_async := (p.tree.list_modifier_flags(mods) & ast.mf_async) != 0
	is_gen := asterisk != mem.nil_node_id
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.colon_token)
	body := p.parse_function_body(is_async, is_gen, true)
	return p.check_js_syntax(p.finish_node(p.factory.new_function_declaration(mods, asterisk,
		name, tparams, params, ret_type, body, pos, pos, ast.nf_none), pos))
}

fn (mut p Parser) parse_function_body(is_async bool, is_generator bool, allow_missing bool) mem.NodeId {
	if allow_missing && p.token != .open_brace_token {
		p.parse_semicolon()
		return mem.nil_node_id
	}
	saved := p.context_flags
	if is_async {
		p.context_flags |= ast.nf_await_context
	} else {
		p.context_flags &= ~ast.nf_await_context
	}
	if is_generator {
		p.context_flags |= ast.nf_yield_context
	} else {
		p.context_flags &= ~ast.nf_yield_context
	}
	body := p.parse_block(true)
	p.context_flags = saved
	return body
}

fn (mut p Parser) parse_class_declaration(mods mem.NodeListId) mem.NodeId {
	return p.parse_class_declaration_at(p.node_pos(), mods)
}

fn (mut p Parser) parse_class_declaration_at(pos i32, mods mem.NodeListId) mem.NodeId {
	return p.parse_class_like(.class_declaration, pos, mods)
}

@[noinline]
fn (mut p Parser) parse_class_like(kind ast.SyntaxKind, pos i32, mods mem.NodeListId) mem.NodeId {
	p.parse_expected(.class_keyword)
	name := if p.is_identifier() && p.token != .extends_keyword && p.token != .implements_keyword {
		p.parse_identifier()
	} else {
		mem.nil_node_id
	}
	tparams := p.parse_type_parameters()
	heritage := p.parse_heritage_clauses()
	open_pos := p.token_pos()
	mut members := mem.empty_node_list_id
	if p.parse_expected(.open_brace_token) {
		members = p.parse_list(.class_members, parse_class_member_cb)
		p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	}
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_heritage_clauses, u32(heritage))
	p.tree.set_field_row(id, &ast.slot_members, u32(members))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(heritage, id)
	p.factory.set_list_parents(members, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) parse_heritage_clauses() mem.NodeListId {
	if p.token != .extends_keyword && p.token != .implements_keyword {
		return mem.nil_node_list_id
	}
	pos := p.node_pos()
	mut small := [4]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	for p.token == .extends_keyword || p.token == .implements_keyword {
		cpos := p.node_pos()
		kw := p.token
		p.next_token()
		types := p.parse_delimited_list(.heritage_clause_element, parse_heritage_clause_element_cb,
			false)
		cid := p.factory.alloc(.heritage_clause, ast.nb_none, ast.nf_none, cpos, cpos)
		p.tree.set_field_row(cid, &ast.slot_token, u32(kw))
		p.tree.set_field_row(cid, &ast.slot_types, u32(types))
		p.factory.set_list_parents(types, cid)
		clause := p.check_js_syntax(p.finish_node(cid, cpos))
		if count < 4 {
			small[count] = clause
		} else {
			if count == 4 {
				for k in 0 .. 4 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(clause)
		}
		count++
	}
	end := i32(p.sc.token_full_start())
	if count == 1 {
		return p.factory.new_node_list_1(small[0], pos, end)
	}
	if count <= 4 {
		return p.factory.new_node_list_ptr(&small[0], count, pos, end)
	}
	res := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, pos, end)
	p.trim_scratch(scratch_base)
	return res
}

fn parse_heritage_clause_element_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	expr := p.parse_left_hand_side_expression_or_higher()
	targs := p.try_parse_type_arguments()
	id := p.factory.alloc(.expression_with_type_arguments, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
	p.factory.set_parent_if_needed(expr, id)
	p.factory.set_list_parents(targs, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) is_start_of_class_member() bool {
	match p.token {
		.semicolon_token, .at_token, .asterisk_token, .open_bracket_token, .private_identifier,
		.string_literal, .numeric_literal, .big_int_literal, .constructor_keyword,
		.get_keyword, .set_keyword, .async_keyword, .static_keyword, .public_keyword,
		.private_keyword, .protected_keyword, .readonly_keyword, .abstract_keyword,
		.override_keyword, .accessor_keyword, .declare_keyword, .const_keyword, .identifier {
			return true
		}
		else {
			if ast.is_contextual_keyword_kind(p.token) {
				return true
			}
			if !ast.is_keyword_kind(p.token) {
				return false
			}
			nt, lb := p.peek_token_lb()
			return lb || nt == .open_paren_token || nt == .less_than_token
				|| nt == .exclamation_token || nt == .colon_token || nt == .equals_token
				|| nt == .question_token || nt == .semicolon_token || nt == .close_brace_token
				|| nt == .end_of_file
		}
	}
}

fn parse_class_member_cb(mut p Parser) mem.NodeId {
	return p.parse_class_member()
}

fn (mut p Parser) parse_class_member() mem.NodeId {
	if _unlikely_(p.is_js() && p.sc.has_preceding_jsdoc_comment()) {
		return p.parse_class_member_with_jsdoc()
	}
	return p.parse_class_member_inner()
}

@[noinline]
fn (mut p Parser) parse_class_member_with_jsdoc() mem.NodeId {
	pos := p.node_pos()
	if p.token == .semicolon_token {
		p.next_token()
		return p.finish_node(p.factory.alloc(.semicolon_class_element, ast.nb_none, ast.nf_none,
			pos, pos), pos)
	}
	jsdoc_nodes := p.parse_preceding_jsdoc_comments()
	res := p.parse_class_member_inner()
	if jsdoc_nodes.len > 0 && res != mem.nil_node_id {
		p.tree.add_flags(res, ast.nf_has_jsdoc)
		p.set_jsdoc_cache(res, jsdoc_nodes)
	}
	return res
}

@[noinline]
fn (mut p Parser) parse_class_member_inner() mem.NodeId {
	pos := p.node_pos()
	if p.token == .semicolon_token {
		p.next_token()
		return p.finish_node(p.factory.alloc(.semicolon_class_element, ast.nb_none, ast.nf_none,
			pos, pos), pos)
	}
	mods := p.parse_modifiers_ex(true, false, true)
	mflags := p.tree.list_modifier_flags(mods)

	mut err_target := mem.nil_node_id
	mut res := mem.nil_node_id

	// Static block: `static { ... }`
	if (mflags & ast.mf_static) != 0 && p.token == .open_brace_token
		&& p.tree.list_len(mods) == 1 {
		body := p.parse_block(false)
		id := p.factory.alloc(.class_static_block_declaration, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_body, u32(body))
		p.factory.set_parent_if_needed(body, id)
		res = p.finish_node(id, pos)
	} else if p.token == .open_bracket_token && p.is_index_signature() {
		res = p.parse_index_signature_declaration(pos, mods)
	} else if p.token == .constructor_keyword && !p.is_class_property_named_constructor() {
		res = p.parse_constructor_declaration(pos, mods)
	} else {
		asterisk := p.parse_optional_token(.asterisk_token)
		// Check get / set accessor
		if asterisk == mem.nil_node_id && (p.token == .get_keyword || p.token == .set_keyword)
			&& is_start_of_property_name_kind(p.peek_token()) {
			is_get := p.token == .get_keyword
			p.next_token()
			res = p.parse_accessor_declaration(pos, mods, if is_get {
				ast.SyntaxKind.get_accessor
			} else {
				ast.SyntaxKind.set_accessor
			})
			err_target = p.tree.get_node_field_row(res, &ast.slot_name)
		} else {
			name := p.parse_property_name()
			err_target = name
			mut is_opt_method := false
			if p.token == .question_token {
				nt := p.peek_token()
				is_opt_method = nt == .open_paren_token || nt == .less_than_token
			}
			if asterisk != mem.nil_node_id || p.token == .open_paren_token
				|| p.token == .less_than_token || is_opt_method {
				is_async := (mflags & ast.mf_async) != 0
				is_gen := asterisk != mem.nil_node_id
				qtok := p.parse_optional_token(.question_token)
				tparams := p.parse_type_parameters()
				params := p.parse_parameter_list()
				ret_type := p.parse_return_type(.colon_token)
				body := p.parse_function_body(is_async, is_gen, true)
				id := p.factory.alloc(.method_declaration, ast.nb_none, if qtok != mem.nil_node_id {
					ast.nf_optional_question
				} else {
					ast.nf_none
				}, pos, pos)
				p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
				p.tree.set_field_row(id, &ast.slot_asterisk_token, u32(asterisk))
				p.tree.set_field_row(id, &ast.slot_name, u32(name))
				p.tree.set_field_row(id, &ast.slot_postfix_token, u32(qtok))
				p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
				p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
				p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
				p.tree.set_field_row(id, &ast.slot_body, u32(body))
				p.factory.set_list_parents(mods, id)
				p.factory.set_parent_if_needed(asterisk, id)
				p.factory.set_parent_if_needed(name, id)
				p.factory.set_parent_if_needed(qtok, id)
				p.factory.set_list_parents(tparams, id)
				p.factory.set_list_parents(params, id)
				p.factory.set_parent_if_needed(ret_type, id)
				p.factory.set_parent_if_needed(body, id)
				res = p.check_js_syntax(p.finish_node(id, pos))
			} else {
				postfix := if p.token == .question_token || p.token == .exclamation_token {
					p.parse_token_node()
				} else {
					mem.nil_node_id
				}
				type_node := p.parse_type_annotation()
				init := if p.parse_optional(.equals_token) {
					p.parse_assignment_expression_or_higher()
				} else {
					mem.nil_node_id
				}
				if p.token == .at_token && !p.sc.has_preceding_line_break() {
					p.parse_error_at_current_token(1436) // Decorators must precede the name and all keywords of property declarations.
				} else {
					p.parse_semicolon()
				}
				p_flags := if postfix != mem.nil_node_id && p.tree.kind(postfix) == .question_token {
					ast.nf_optional_question
				} else {
					ast.nf_none
				}
				id := p.factory.alloc(.property_declaration, ast.nb_none, p_flags, pos, pos)
				p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
				p.tree.set_field_row(id, &ast.slot_name, u32(name))
				p.tree.set_field_row(id, &ast.slot_postfix_token, u32(postfix))
				p.tree.set_field_row(id, &ast.slot_type, u32(type_node))
				p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
				p.factory.set_list_parents(mods, id)
				p.factory.set_parent_if_needed(name, id)
				p.factory.set_parent_if_needed(postfix, id)
				p.factory.set_parent_if_needed(type_node, id)
				p.factory.set_parent_if_needed(init, id)
				res = p.check_js_syntax(p.finish_node(id, pos))
			}
		}
	}

	if res != mem.nil_node_id && (mflags & ast.mf_const) != 0 {
		for m in p.tree.list_slice(mods) {
			if p.tree.kind(m) == .const_keyword {
				target := if err_target != mem.nil_node_id { err_target } else { res }
				mut s := int(p.tree.pos(target))
				e := int(p.tree.end(target))
				for s < e && (p.source_text[s] == ` ` || p.source_text[s] == `\t`
					|| p.source_text[s] == `\n` || p.source_text[s] == `\r`) {
					s++
				}
				p.parse_error_at_position(s, if e > s { e - s } else { 0 }, 1248, 'const')
				break
			}
		}
	}

	return res
}

@[inline]
fn (mut p Parser) is_class_property_named_constructor() bool {
	nt := p.peek_token()
	return nt == .colon_token || nt == .question_token || nt == .exclamation_token
		|| nt == .equals_token || nt == .semicolon_token || nt == .close_brace_token
}

@[noinline]
fn (mut p Parser) parse_constructor_declaration(pos i32, mods mem.NodeListId) mem.NodeId {
	p.parse_expected(.constructor_keyword)
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.colon_token)
	body := p.parse_function_body(false, false, true)
	id := p.factory.alloc(.constructor, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_parameters, u32(params))
	p.tree.set_field_row(id, &ast.slot_type, u32(ret_type))
	p.tree.set_field_row(id, &ast.slot_body, u32(body))
	p.factory.set_list_parents(mods, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(params, id)
	p.factory.set_parent_if_needed(ret_type, id)
	p.factory.set_parent_if_needed(body, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

@[noinline]
fn (mut p Parser) parse_accessor_declaration(pos i32, mods mem.NodeListId, kind ast.SyntaxKind) mem.NodeId {
	name := p.parse_property_name()
	tparams := p.parse_type_parameters()
	params := p.parse_parameter_list()
	ret_type := p.parse_return_type(.colon_token)
	mflags := p.tree.list_modifier_flags(mods)
	allow_missing := p.in_context(ast.nf_ambient)
		|| (mflags & (ast.mf_ambient | ast.mf_abstract)) != 0
	body := p.parse_function_body(false, false, allow_missing)
	id := p.factory.alloc(kind, ast.nb_none, ast.nf_none, pos, pos)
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
	return p.check_js_syntax(p.finish_node(id, pos))
}

@[noinline]
fn (mut p Parser) parse_interface_declaration_at(pos i32, mods mem.NodeListId) mem.NodeId {
	p.parse_expected(.interface_keyword)
	name := p.parse_identifier()
	tparams := p.parse_type_parameters()
	heritage := p.parse_heritage_clauses()
	open_pos := p.token_pos()
	mut members := mem.empty_node_list_id
	if p.parse_expected(.open_brace_token) {
		members = p.parse_list(.type_members, parse_type_member_cb)
		p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	}
	id := p.factory.alloc(.interface_declaration, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_heritage_clauses, u32(heritage))
	p.tree.set_field_row(id, &ast.slot_members, u32(members))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_list_parents(heritage, id)
	p.factory.set_list_parents(members, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

@[noinline]
fn (mut p Parser) parse_type_alias_declaration_at(pos i32, mods mem.NodeListId) mem.NodeId {
	p.parse_expected(.type_keyword)
	name := p.parse_identifier()
	tparams := p.parse_type_parameters()
	p.parse_expected(.equals_token)
	type_node := p.parse_type()
	p.parse_semicolon()
	id := p.factory.alloc(.type_alias_declaration, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_type_parameters, u32(tparams))
	p.tree.set_field_row(id, &ast.slot_type, u32(type_node))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(tparams, id)
	p.factory.set_parent_if_needed(type_node, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

@[noinline]
fn (mut p Parser) parse_enum_declaration_at(pos i32, mods mem.NodeListId) mem.NodeId {
	p.has_enum_declaration = true
	p.parse_expected(.enum_keyword)
	name := p.parse_identifier()
	open_pos := p.token_pos()
	mut members := mem.empty_node_list_id
	if p.parse_expected(.open_brace_token) {
		members = p.parse_delimited_list(.enum_members, parse_enum_member_cb, false)
		p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	}
	id := p.factory.alloc(.enum_declaration, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_members, u32(members))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_list_parents(members, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn parse_enum_member_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	name := p.parse_property_name()
	init := if p.parse_optional(.equals_token) {
		p.parse_assignment_expression_or_higher()
	} else {
		mem.nil_node_id
	}
	id := p.factory.alloc(.enum_member, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_initializer, u32(init))
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(init, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_module_declaration_at(pos i32, mods mem.NodeListId) mem.NodeId {
	kw := if p.token == .global_keyword {
		ast.SyntaxKind.namespace_keyword
	} else {
		p.token
	}
	mut mod_flags := ast.nf_none
	if p.token == .global_keyword {
		// `declare global { ... }`
	}
	name := if p.token == .global_keyword {
		p.parse_identifier()
	} else {
		p.next_token()
		if p.token == .string_literal {
			lit := p.parse_literal_node(.string_literal)
			mut mod_name := p.tree.literal_text(lit)
			if mod_name.is_lit == 0 {
				mod_name = mod_name.clone()
			}
			p.ambient_module_names << mod_name
			lit
		} else {
			p.parse_identifier()
		}
	}
	body := p.parse_module_body(pos, mod_flags)
	id := p.factory.alloc(.module_declaration, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_keyword, u32(kw))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_body, u32(body))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(body, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) parse_module_body(parent_pos i32, _flags ast.NodeFlags) mem.NodeId {
	if p.parse_optional(.dot_token) {
		npos := p.node_pos()
		name := p.parse_identifier()
		body := p.parse_module_body(npos, ast.nf_nested_namespace)
		id := p.factory.alloc(.module_declaration, ast.nb_none, ast.nf_nested_namespace, npos,
			npos)
		p.tree.set_field_row(id, &ast.slot_keyword, u32(ast.SyntaxKind.namespace_keyword))
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.tree.set_field_row(id, &ast.slot_body, u32(body))
		p.factory.set_parent_if_needed(name, id)
		p.factory.set_parent_if_needed(body, id)
		return p.finish_node(id, npos)
	}
	if p.token != .open_brace_token && p.can_parse_semicolon() {
		p.parse_optional(.semicolon_token)
		return mem.nil_node_id
	}
	_ = parent_pos
	bpos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	stmts := p.parse_list(.block_statements, parse_statement_cb)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	bid := p.factory.alloc(.module_block, ast.nb_none, ast.nf_none, bpos, bpos)
	p.tree.set_field_row(bid, &ast.slot_statements, u32(stmts))
	p.factory.set_list_parents(stmts, bid)
	return p.finish_node(bid, bpos)
}

// ── Imports & Exports (type, defer, source, attributes) ───────────────────────

fn (mut p Parser) parse_import_declaration_or_import_equals(mods mem.NodeListId) mem.NodeId {
	return p.parse_import_declaration_or_import_equals_at(p.node_pos(), mods)
}

@[noinline]
fn (mut p Parser) parse_import_declaration_or_import_equals_at(pos i32, mods mem.NodeListId) mem.NodeId {
	p.parse_expected(.import_keyword)
	// Check `import [type] id = ...`
	is_equals := p.look_ahead_bool(fn (mut p Parser) bool {
		if p.token == .type_keyword {
			p.next_token()
		}
		if !p.is_identifier() && p.token != .await_keyword {
			return false
		}
		return p.next_token() == .equals_token
	})
	if is_equals {
		is_type_only := p.parse_optional(.type_keyword)
		name := p.parse_identifier()
		p.parse_expected(.equals_token)
		mref := p.parse_module_reference()
		p.parse_semicolon()
		bits := if is_type_only { ast.nb_is_type_only } else { ast.nb_none }
		id := p.factory.alloc(.import_equals_declaration, bits, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.tree.set_field_row(id, &ast.slot_module_reference, u32(mref))
		p.factory.set_list_parents(mods, id)
		p.factory.set_parent_if_needed(name, id)
		p.factory.set_parent_if_needed(mref, id)
		return p.check_js_syntax(p.finish_node(id, pos))
	}

	mut clause := mem.nil_node_id
	mut mod_spec := mem.nil_node_id
	if p.token == .string_literal {
		mod_spec = p.parse_literal_node(.string_literal)
		p.push_import(mod_spec)
	} else {
		clause = p.parse_import_clause()
		if clause != mem.nil_node_id && p.token == .string_literal
			&& p.tree.get_field_row(clause, &ast.slot_phase_modifier) == u32(ast.SyntaxKind.identifier)
			&& p.tree.get_node_field_row(clause, &ast.slot_name) == mem.nil_node_id
			&& p.tree.get_node_field_row(clause, &ast.slot_named_bindings) == mem.nil_node_id {
			mod_spec = p.parse_literal_node(.string_literal)
			p.push_import(mod_spec)
		} else {
			p.parse_expected(.from_keyword)
			if p.token == .string_literal {
				mod_spec = p.parse_literal_node(.string_literal)
				p.push_import(mod_spec)
			} else {
				mod_spec = p.create_missing_node(.string_literal, true, 1141)
			}
		}
	}
	attrs := p.parse_import_attributes()
	p.parse_semicolon()
	id := p.factory.alloc(.import_declaration, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_import_clause, u32(clause))
	p.tree.set_field_row(id, &ast.slot_module_specifier, u32(mod_spec))
	p.tree.set_field_row(id, &ast.slot_attributes, u32(attrs))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(clause, id)
	p.factory.set_parent_if_needed(mod_spec, id)
	p.factory.set_parent_if_needed(attrs, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) parse_module_reference() mem.NodeId {
	if p.token == .require_keyword && p.peek_token() == .open_paren_token {
		pos := p.node_pos()
		p.next_token()
		p.parse_expected(.open_paren_token)
		expr := if p.token == .string_literal {
			lit := p.parse_literal_node(.string_literal)
			p.push_import(lit)
			lit
		} else {
			p.parse_expression()
		}
		p.parse_expected(.close_paren_token)
		id := p.factory.alloc(.external_module_reference, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.factory.set_parent_if_needed(expr, id)
		return p.finish_node(id, pos)
	}
	return p.parse_entity_name(true)
}

fn (mut p Parser) parse_import_clause() mem.NodeId {
	pos := p.node_pos()
	mut phase_mod := ast.SyntaxKind.unknown
	if p.token == .type_keyword || p.token == .defer_keyword {
		m := p.sc.mark()
		nt := p.sc.scan()
		p.sc.rewind(m)
		if nt != .from_keyword && nt != .comma_token {
			phase_mod = p.token
			p.next_token()
		}
	} else if p.token == .identifier && p.sc.token_equals('source') && !p.sc.has_unicode_escape() {
		m := p.sc.mark()
		nt := p.sc.scan()
		mut is_source_phase := false
		if nt == .from_keyword {
			// `import source from from "..."` is a source-phase import named `from`;
			// `import source from "..."` is a default import named `source`.
			is_source_phase = p.sc.scan() != .string_literal
		} else if nt != .comma_token && nt != .equals_token {
			is_source_phase = nt == .asterisk_token || nt == .open_brace_token
				|| nt == .string_literal || nt == .identifier || ast.is_contextual_keyword_kind(nt)
		}
		p.sc.rewind(m)
		if is_source_phase {
			// `import source ...` (TS 7 source phase import)
			phase_mod = .identifier
			p.next_token()
		}
	}
	mut name := mem.nil_node_id
	if p.is_identifier() {
		name = p.parse_identifier()
	}
	mut bindings := mem.nil_node_id
	if name == mem.nil_node_id || p.parse_optional(.comma_token) {
		if p.token == .asterisk_token {
			bindings = p.parse_namespace_import()
		} else if p.token == .open_brace_token {
			bindings = p.parse_named_imports()
		}
	}
	id := p.factory.alloc(.import_clause, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_phase_modifier, u32(phase_mod))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_named_bindings, u32(bindings))
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(bindings, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_namespace_import() mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.asterisk_token)
	p.parse_expected(.as_keyword)
	name := p.parse_identifier()
	id := p.factory.alloc(.namespace_import, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.factory.set_parent_if_needed(name, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_named_imports() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	elems := p.parse_delimited_list(.import_or_export_specifiers, parse_import_specifier_cb, false)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	id := p.factory.alloc(.named_imports, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_elements, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

fn parse_import_specifier_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	mut is_type := false
	if p.token == .type_keyword {
		nt := p.peek_token()
		if nt != .comma_token && nt != .close_brace_token && nt != .as_keyword {
			is_type = true
			p.next_token()
		}
	}
	mut prop_name := mem.nil_node_id
	mut name := if p.token == .string_literal {
		p.parse_literal_node(.string_literal)
	} else {
		p.parse_identifier_name()
	}
	if p.parse_optional(.as_keyword) {
		prop_name = name
		name = p.parse_identifier()
	}
	bits := if is_type { ast.nb_is_type_only } else { ast.nb_none }
	id := p.factory.alloc(.import_specifier, bits, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_property_name, u32(prop_name))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.factory.set_parent_if_needed(prop_name, id)
	p.factory.set_parent_if_needed(name, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) parse_import_attributes() mem.NodeId {
	if p.token != .with_keyword && p.token != .assert_keyword {
		return mem.nil_node_id
	}
	if p.sc.has_preceding_line_break() {
		return mem.nil_node_id
	}
	pos := p.node_pos()
	kw := p.token
	p.next_token()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	elems := p.parse_delimited_list(.import_attributes, parse_import_attribute_cb, false)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	end := i32(p.sc.token_full_start())
	multi_line := p.has_line_break_between(pos, end)
	bits := if multi_line { ast.nb_multi_line } else { ast.nb_none }
	id := p.factory.alloc(.import_attributes, bits, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_token, u32(kw))
	p.tree.set_field_row(id, &ast.slot_attributes, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

fn parse_import_attribute_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	name := if p.token == .string_literal {
		p.parse_literal_node(.string_literal)
	} else {
		p.parse_identifier_name()
	}
	p.parse_expected(.colon_token)
	val := p.parse_assignment_expression_or_higher()
	id := p.factory.alloc(.import_attribute, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.tree.set_field_row(id, &ast.slot_value, u32(val))
	p.factory.set_parent_if_needed(name, id)
	p.factory.set_parent_if_needed(val, id)
	return p.finish_node(id, pos)
}

@[noinline]
fn (mut p Parser) parse_export_declaration_rest(pos i32, mods mem.NodeListId) mem.NodeId {
	p.export_statements++
	mflags := p.tree.list_modifier_flags(mods)
	// `export default ...`
	if (mflags & ast.mf_default) != 0 {
		expr := p.parse_assignment_expression_or_higher()
		p.parse_semicolon()
		id := p.factory.alloc(.export_assignment, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.factory.set_list_parents(mods, id)
		p.factory.set_parent_if_needed(expr, id)
		return p.finish_node(id, pos)
	}
	// `export = expr;`
	if p.parse_optional(.equals_token) {
		expr := p.parse_assignment_expression_or_higher()
		p.parse_semicolon()
		id := p.factory.alloc(.export_assignment, ast.nb_is_export_equals, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
		p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
		p.factory.set_list_parents(mods, id)
		p.factory.set_parent_if_needed(expr, id)
		return p.check_js_syntax(p.finish_node(id, pos))
	}
	// `export as namespace Foo;`
	if p.token == .as_keyword && p.peek_token() == .namespace_keyword {
		p.next_token() // as
		p.next_token() // namespace
		name := p.parse_identifier()
		p.parse_semicolon()
		// Export keyword is consumed by the `export as namespace` form itself, not as a modifier on NamespaceExportDeclaration.
		mut extra_small := [8]mem.NodeId{}
		mut extra_cnt := 0
		scratch_base := p.list_scratch.len
		for m in p.tree.list_slice(mods) {
			if p.tree.kind(m) != .export_keyword {
				if extra_cnt < 8 {
					extra_small[extra_cnt] = m
				} else {
					if extra_cnt == 8 {
						for k in 0 .. 8 {
							p.push_scratch(extra_small[k])
						}
					}
					p.push_scratch(m)
				}
				extra_cnt++
			}
		}
		ns_mods := if extra_cnt == 0 {
			mem.nil_node_list_id
		} else if extra_cnt == 1 {
			p.factory.new_modifier_list_1(extra_small[0], pos, pos)
		} else if extra_cnt <= 8 {
			p.factory.new_modifier_list_ptr(&extra_small[0], extra_cnt, pos, pos)
		} else {
			res_mods := p.factory.new_modifier_list_ptr(&p.list_scratch[scratch_base],
				extra_cnt, pos, pos)
			p.trim_scratch(scratch_base)
			res_mods
		}
		id := p.factory.alloc(.namespace_export_declaration, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(id, &ast.slot_modifiers, u32(ns_mods))
		p.tree.set_field_row(id, &ast.slot_name, u32(name))
		p.factory.set_list_parents(ns_mods, id)
		p.factory.set_parent_if_needed(name, id)
		return p.finish_node(id, pos)
	}

	is_type_only := p.parse_optional(.type_keyword)
	mut export_clause := mem.nil_node_id
	if p.token == .asterisk_token {
		if p.peek_token() == .as_keyword {
			npos := p.node_pos()
			p.next_token() // *
			p.next_token() // as
			name := p.parse_identifier_name()
			ns := p.factory.alloc(.namespace_export, ast.nb_none, ast.nf_none, npos, npos)
			p.tree.set_field_row(ns, &ast.slot_name, u32(name))
			p.factory.set_parent_if_needed(name, ns)
			export_clause = p.finish_node(ns, npos)
		} else {
			p.next_token() // *
		}
	} else if p.token == .open_brace_token {
		export_clause = p.parse_named_exports()
	}

	mut mod_spec := mem.nil_node_id
	mut attrs := mem.nil_node_id
	if p.parse_optional(.from_keyword) {
		if p.token == .string_literal {
			mod_spec = p.parse_literal_node(.string_literal)
			p.push_import(mod_spec)
		} else {
			mod_spec = p.create_missing_node(.string_literal, true, 1141)
		}
		attrs = p.parse_import_attributes()
	}
	p.parse_semicolon()
	bits := if is_type_only { ast.nb_is_type_only } else { ast.nb_none }
	id := p.factory.alloc(.export_declaration, bits, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_modifiers, u32(mods))
	p.tree.set_field_row(id, &ast.slot_export_clause, u32(export_clause))
	p.tree.set_field_row(id, &ast.slot_module_specifier, u32(mod_spec))
	p.tree.set_field_row(id, &ast.slot_attributes, u32(attrs))
	p.factory.set_list_parents(mods, id)
	p.factory.set_parent_if_needed(export_clause, id)
	p.factory.set_parent_if_needed(mod_spec, id)
	p.factory.set_parent_if_needed(attrs, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}

fn (mut p Parser) parse_named_exports() mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.parse_expected(.open_brace_token)
	elems := p.parse_delimited_list(.import_or_export_specifiers, parse_export_specifier_cb, false)
	p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	id := p.factory.alloc(.named_exports, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_elements, u32(elems))
	p.factory.set_list_parents(elems, id)
	return p.finish_node(id, pos)
}

fn parse_export_specifier_cb(mut p Parser) mem.NodeId {
	pos := p.node_pos()
	mut is_type := false
	if p.token == .type_keyword {
		nt := p.peek_token()
		if nt != .comma_token && nt != .close_brace_token && nt != .as_keyword {
			is_type = true
			p.next_token()
		}
	}
	mut prop_name := mem.nil_node_id
	mut name := if p.token == .string_literal {
		p.parse_literal_node(.string_literal)
	} else {
		p.parse_identifier_name()
	}
	if p.parse_optional(.as_keyword) {
		prop_name = name
		name = if p.token == .string_literal {
			p.parse_literal_node(.string_literal)
		} else {
			p.parse_identifier_name()
		}
	}
	bits := if is_type { ast.nb_is_type_only } else { ast.nb_none }
	id := p.factory.alloc(.export_specifier, bits, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_property_name, u32(prop_name))
	p.tree.set_field_row(id, &ast.slot_name, u32(name))
	p.factory.set_parent_if_needed(prop_name, id)
	p.factory.set_parent_if_needed(name, id)
	return p.check_js_syntax(p.finish_node(id, pos))
}
