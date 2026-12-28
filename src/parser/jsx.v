module parser

import ast
import mem

// ── JSX / TSX Parsing ─────────────────────────────────────────────────────────

fn (mut p Parser) parse_jsx_element_or_self_closing_element_or_fragment(in_children bool) mem.NodeId {
	return p.parse_jsx_element_or_self_closing_element_or_fragment_ctx(in_children, false,
		-1, false)
}

@[noinline]
fn (mut p Parser) report_unclosed_jsx_tag(tag_name mem.NodeId) {
	tpos := int(p.tree.pos(tag_name))
	tend := int(p.tree.end(tag_name))
	mut tstart := tpos
	for tstart < tend && (p.source_text[tstart] == ` `
		|| p.source_text[tstart] == `\t` || p.source_text[tstart] == `\n`
		|| p.source_text[tstart] == `\r`) {
		tstart++
	}
	tag_text := if tend > tstart { p.source_text[tstart..tend] } else { '' }
	p.parse_error_at_position(tstart, if tend > tstart {
		tend - tstart
	} else {
		0
	}, 17008, tag_text)
}

@[noinline]
fn (mut p Parser) parse_adjacent_jsx_error(result mem.NodeId, pos i32, top_invalid_pos i32) mem.NodeId {
	top_bad_pos := if top_invalid_pos < 0 { pos } else { top_invalid_pos }
	invalid_elem := p.parse_jsx_element_or_self_closing_element_or_fragment_ctx(false,
		true, top_bad_pos, false)
	inv_pos := p.tree.pos(invalid_elem)
	op_tok := p.finish_node_with_end(p.factory.new_token(.comma_token, inv_pos, inv_pos,
		ast.nf_none), inv_pos, inv_pos)
	err_start := p.skip_trivia_pos(int(top_bad_pos))
	err_end := int(p.tree.end(invalid_elem))
	p.parse_error_at_position(err_start, if err_end > err_start {
		err_end - err_start
	} else {
		0
	}, 2657)
	return p.finish_node(p.factory.new_binary_expression(result, op_tok, invalid_elem,
		pos, pos, ast.nf_none), pos)
}

@[noinline]
fn (mut p Parser) parse_jsx_element_or_self_closing_element_or_fragment_ctx(in_children bool, in_expr_ctx bool, top_invalid_pos i32, must_be_unary bool) mem.NodeId {
	pos := p.node_pos()
	p.parse_expected(.less_than_token)
	mut result := mem.nil_node_id
	if p.token == .greater_than_token {
		result = p.parse_jsx_fragment_after_less_than(pos, in_children)
	} else {
		tag_name := p.parse_jsx_element_name()
		targs := p.try_parse_type_arguments()
		attrs := p.parse_jsx_attributes()
		p.jsx_re_scan_greater_token()
		if p.token == .slash_token {
			p.next_token()
			p.jsx_re_scan_greater_token()
			end := i32(p.sc.token_end())
			if in_children {
				if p.token != .greater_than_token {
					p.parse_error_at_current_token(1005, '>')
				}
			} else {
				p.parse_expected(.greater_than_token)
			}
			id := p.factory.alloc(.jsx_self_closing_element, ast.nb_none, ast.nf_none,
				pos, end)
			p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
			p.tree.set_field_row(id, &ast.slot_type_arguments, u32(targs))
			p.tree.set_field_row(id, &ast.slot_attributes, u32(attrs))
			p.factory.set_parent_if_needed(tag_name, id)
			p.factory.set_list_parents(targs, id)
			p.factory.set_parent_if_needed(attrs, id)
			result = p.check_js_syntax(if in_children {
				p.finish_node_with_end(id, pos, end)
			} else {
				p.finish_node(id, pos)
			})
		} else {
			// Do NOT advance with normal scan after '>' — JSX children use scan_jsx_token!
			if p.token != .greater_than_token {
				p.parse_error_at_current_token(1005, '>')
			}
			opening := p.factory.alloc(.jsx_opening_element, ast.nb_none, ast.nf_none,
				pos, i32(p.sc.token_end()))
			p.tree.set_field_row(opening, &ast.slot_tag_name, u32(tag_name))
			p.tree.set_field_row(opening, &ast.slot_type_arguments, u32(targs))
			p.tree.set_field_row(opening, &ast.slot_attributes, u32(attrs))
			p.factory.set_parent_if_needed(tag_name, opening)
			p.factory.set_list_parents(targs, opening)
			p.factory.set_parent_if_needed(attrs, opening)
			opening_finished := p.check_js_syntax(p.finish_node_with_end(opening, pos,
				i32(p.sc.token_end())))

			children := p.parse_jsx_children()
			if p.token == .end_of_file {
				p.report_unclosed_jsx_tag(tag_name)
			}
			closing, closing_end := p.parse_jsx_closing_element(in_children)
			elem := p.factory.alloc(.jsx_element, ast.nb_none, ast.nf_none, pos, closing_end)
			p.tree.set_field_row(elem, &ast.slot_opening_element, u32(opening_finished))
			p.tree.set_field_row(elem, &ast.slot_children, u32(children))
			p.tree.set_field_row(elem, &ast.slot_closing_element, u32(closing))
			p.factory.set_parent_if_needed(opening_finished, elem)
			p.factory.set_list_parents(children, elem)
			p.factory.set_parent_if_needed(closing, elem)
			result = if in_children {
				p.finish_node_with_end(elem, pos, closing_end)
			} else {
				p.finish_node(elem, pos)
			}
		}
	}
	if !must_be_unary && in_expr_ctx && p.token == .less_than_token {
		result = p.parse_adjacent_jsx_error(result, pos, top_invalid_pos)
	}
	return result
}

fn (mut p Parser) parse_jsx_fragment_after_less_than(pos i32, in_children bool) mem.NodeId {
	opening := p.factory.alloc(.jsx_opening_fragment, ast.nb_none, ast.nf_none, pos,
		i32(p.sc.token_end()))
	opening_finished := p.finish_node_with_end(opening, pos, i32(p.sc.token_end()))
	children := p.parse_jsx_children()
	cpos := p.node_pos()
	if p.token == .less_than_slash_token {
		p.next_token()
	} else {
		p.parse_error_at_current_token(1005, '</')
	}
	cend := i32(p.sc.token_end())
	if in_children {
		if p.token != .greater_than_token {
			p.parse_error_at_current_token(1005, '>')
		}
	} else {
		p.parse_expected(.greater_than_token)
	}
	closing := p.finish_node_with_end(p.factory.alloc(.jsx_closing_fragment, ast.nb_none, ast.nf_none,
		cpos, cend), cpos, cend)
	frag := p.factory.alloc(.jsx_fragment, ast.nb_none, ast.nf_none, pos, cend)
	p.tree.set_field_row(frag, &ast.slot_opening_fragment, u32(opening_finished))
	p.tree.set_field_row(frag, &ast.slot_children, u32(children))
	p.tree.set_field_row(frag, &ast.slot_closing_fragment, u32(closing))
	p.factory.set_parent_if_needed(opening_finished, frag)
	p.factory.set_list_parents(children, frag)
	p.factory.set_parent_if_needed(closing, frag)
	return if in_children {
		p.finish_node_with_end(frag, pos, cend)
	} else {
		p.finish_node(frag, pos)
	}
}

fn (mut p Parser) parse_jsx_element_name() mem.NodeId {
	pos := p.node_pos()
	p.sc.scan_jsx_identifier()
	p.token = p.sc.token()
	mut expr := p.parse_identifier_name()
	if p.tree.end(expr) > p.tree.pos(expr) && p.parse_optional(.colon_token) {
		p.sc.scan_jsx_identifier()
		p.token = p.sc.token()
		name := p.parse_identifier_name()
		ns := p.factory.alloc(.jsx_namespaced_name, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(ns, &ast.slot_namespace, u32(expr))
		p.tree.set_field_row(ns, &ast.slot_name, u32(name))
		p.factory.set_parent_if_needed(expr, ns)
		p.factory.set_parent_if_needed(name, ns)
		return p.finish_node(ns, pos)
	}
	if p.tree.end(expr) > p.tree.pos(expr) {
		for p.parse_optional(.dot_token) {
			p.sc.scan_jsx_identifier()
			p.token = p.sc.token()
			name := p.parse_identifier_name()
			expr = p.finish_node(p.factory.new_property_access_expression(expr, mem.nil_node_id,
				name, pos, pos, ast.nf_none), pos)
		}
	}
	return expr
}

fn (mut p Parser) parse_jsx_attributes() mem.NodeId {
	pos := p.node_pos()
	mut small := [8]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	for {
		p.jsx_re_scan_greater_token()
		if p.token == .greater_than_token || p.token == .slash_token || p.token == .end_of_file {
			break
		}
		before := p.sc.token_start()
		if p.token == .open_brace_token {
			apos := p.node_pos()
			open_pos := p.token_pos()
			p.next_token()
			p.parse_expected(.dot_dot_dot_token)
			expr := p.parse_expression()
			p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
			sa := p.factory.alloc(.jsx_spread_attribute, ast.nb_none, ast.nf_none, apos, apos)
			p.tree.set_field_row(sa, &ast.slot_expression, u32(expr))
			p.factory.set_parent_if_needed(expr, sa)
			fsa := p.finish_node(sa, apos)
			if count < 8 {
				small[count] = fsa
			} else {
				if count == 8 {
					for k in 0 .. 8 {
						p.push_scratch(small[k])
					}
				}
				p.push_scratch(fsa)
			}
			count++
			continue
		}
		apos := p.node_pos()
		attr_name := p.parse_jsx_attribute_name()
		mut init := mem.nil_node_id
		if p.tree.end(attr_name) > p.tree.pos(attr_name) && p.token == .equals_token {
			p.token = p.sc.scan_jsx_attribute_value()
			init = match p.token {
				.string_literal {
					p.parse_literal_node(.string_literal)
				}
				.open_brace_token {
					p.parse_jsx_expression(false)
				}
				.less_than_token {
					p.parse_jsx_element_or_self_closing_element_or_fragment_ctx(false,
						true, -1, false)
				}
				else {
					p.parse_error_at_current_token(1003)
					mem.nil_node_id
				}
			}
		}
		attr := p.factory.alloc(.jsx_attribute, ast.nb_none, ast.nf_none, apos, apos)
		p.tree.set_field_row(attr, &ast.slot_name, u32(attr_name))
		p.tree.set_field_row(attr, &ast.slot_initializer, u32(init))
		p.factory.set_parent_if_needed(attr_name, attr)
		p.factory.set_parent_if_needed(init, attr)
		fattr := p.finish_node(attr, apos)
		if count < 8 {
			small[count] = fattr
		} else {
			if count == 8 {
				for k in 0 .. 8 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(fattr)
		}
		count++
		if p.sc.token_start() == before {
			p.next_token()
		}
	}
	end := i32(p.sc.token_full_start())
	prop_list := if count == 0 {
		p.factory.new_empty_node_list(pos, end)
	} else if count == 1 {
		p.factory.new_node_list_1(small[0], pos, end)
	} else if count <= 8 {
		p.factory.new_node_list_ptr(&small[0], count, pos, end)
	} else {
		pl := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, pos, end)
		p.trim_scratch(scratch_base)
		pl
	}
	attrs := p.factory.alloc(.jsx_attributes, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(attrs, &ast.slot_properties, u32(prop_list))
	p.factory.set_list_parents(prop_list, attrs)
	return p.finish_node(attrs, pos)
}

fn (mut p Parser) parse_jsx_attribute_name() mem.NodeId {
	pos := p.node_pos()
	p.sc.scan_jsx_identifier()
	p.token = p.sc.token()
	name := p.parse_identifier_name()
	if p.tree.end(name) > p.tree.pos(name) && p.parse_optional(.colon_token) {
		p.sc.scan_jsx_identifier()
		p.token = p.sc.token()
		local := p.parse_identifier_name()
		ns := p.factory.alloc(.jsx_namespaced_name, ast.nb_none, ast.nf_none, pos, pos)
		p.tree.set_field_row(ns, &ast.slot_namespace, u32(name))
		p.tree.set_field_row(ns, &ast.slot_name, u32(local))
		p.factory.set_parent_if_needed(name, ns)
		p.factory.set_parent_if_needed(local, ns)
		return p.finish_node(ns, pos)
	}
	return name
}

fn (mut p Parser) parse_jsx_children() mem.NodeListId {
	pos := p.node_pos()
	mut small := [8]mem.NodeId{}
	mut count := 0
	scratch_base := p.list_scratch.len
	for {
		p.token = p.sc.scan_jsx_token(true)
		if p.token == .end_of_file || p.token == .less_than_slash_token {
			break
		}
		mut child := mem.nil_node_id
		if p.token == .jsx_text || p.token == .jsx_text_all_white_spaces {
			cpos := p.node_pos()
			txt := p.sc.token_value()
			only_ws := p.token == .jsx_text_all_white_spaces
			child = p.finish_node_with_end(p.factory.new_jsx_text(txt, only_ws, cpos,
				i32(p.sc.token_end()), ast.nf_none), cpos, i32(p.sc.token_end()))
		} else if p.token == .open_brace_token {
			child = p.parse_jsx_expression(true)
		} else if p.token == .less_than_token {
			child = p.parse_jsx_element_or_self_closing_element_or_fragment(true)
		} else {
			break
		}
		if count < 8 {
			small[count] = child
		} else {
			if count == 8 {
				for k in 0 .. 8 {
					p.push_scratch(small[k])
				}
			}
			p.push_scratch(child)
		}
		count++
	}
	end := i32(p.sc.token_full_start())
	if count == 0 {
		return p.factory.new_empty_node_list(pos, end)
	}
	if count == 1 {
		return p.factory.new_node_list_1(small[0], pos, end)
	}
	if count <= 8 {
		return p.factory.new_node_list_ptr(&small[0], count, pos, end)
	}
	res := p.factory.new_node_list_ptr(&p.list_scratch[scratch_base], count, pos, end)
	p.trim_scratch(scratch_base)
	return res
}

fn (mut p Parser) parse_jsx_expression(in_children bool) mem.NodeId {
	pos := p.node_pos()
	open_pos := p.token_pos()
	p.next_token()
	dot_dot_dot := p.parse_optional_token(.dot_dot_dot_token)
	mut expr := mem.nil_node_id
	if p.token != .close_brace_token {
		expr = p.parse_expression()
	}
	if p.token == .close_brace_token {
		if in_children {
			// Do not scan past '}' using normal scanner when returning to JSX children
			end := i32(p.sc.token_end())
			id := p.factory.alloc(.jsx_expression, ast.nb_none, ast.nf_none, pos, end)
			p.tree.set_field_row(id, &ast.slot_dot_dot_dot_token, u32(dot_dot_dot))
			p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
			p.factory.set_parent_if_needed(dot_dot_dot, id)
			p.factory.set_parent_if_needed(expr, id)
			return p.finish_node_with_end(id, pos, end)
		}
		p.next_token()
	} else {
		p.parse_expected_matching(.close_brace_token, .open_brace_token, open_pos)
	}
	id := p.factory.alloc(.jsx_expression, ast.nb_none, ast.nf_none, pos, pos)
	p.tree.set_field_row(id, &ast.slot_dot_dot_dot_token, u32(dot_dot_dot))
	p.tree.set_field_row(id, &ast.slot_expression, u32(expr))
	p.factory.set_parent_if_needed(dot_dot_dot, id)
	p.factory.set_parent_if_needed(expr, id)
	return p.finish_node(id, pos)
}

fn (mut p Parser) parse_jsx_closing_element(in_children bool) (mem.NodeId, i32) {
	pos := p.node_pos()
	if p.token == .less_than_slash_token {
		p.next_token()
	} else {
		p.parse_error_at_current_token(1005, '</')
	}
	tag_name := p.parse_jsx_element_name()
	p.jsx_re_scan_greater_token()
	end := i32(p.sc.token_end())
	if in_children {
		if p.token != .greater_than_token {
			p.parse_error_at_current_token(1005, '>')
		}
	} else {
		p.parse_expected(.greater_than_token)
	}
	id := p.factory.alloc(.jsx_closing_element, ast.nb_none, ast.nf_none, pos, end)
	p.tree.set_field_row(id, &ast.slot_tag_name, u32(tag_name))
	p.factory.set_parent_if_needed(tag_name, id)
	node := if in_children { p.finish_node_with_end(id, pos, end) } else { p.finish_node(id, pos) }
	return node, end
}

@[inline]
fn (mut p Parser) jsx_re_scan_greater_token() {
	if p.token == .greater_than_equals_token || p.token == .greater_than_greater_than_token
		|| p.token == .greater_than_greater_than_greater_than_token
		|| p.token == .greater_than_greater_than_equals_token
		|| p.token == .greater_than_greater_than_greater_than_equals_token {
		p.re_scan_greater_token()
	}
}
