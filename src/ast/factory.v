module ast

import mem

// NodeFactory constructs compact 24B+slots AST nodes inside an AstTree.
// During parsing, set_parents=true sets child parent pointers on construction.
// During M5 EmitContext transforms, a transient AstTree is used without mutating frozen source ASTs.
pub struct NodeFactory {
pub mut:
	tree        &AstTree = unsafe { nil }
	set_parents bool     = true
	node_count  int
	text_count  int
}

pub fn new_node_factory(tree &AstTree, set_parents bool) NodeFactory {
	return NodeFactory{
		tree:        unsafe { tree }
		set_parents: set_parents
	}
}

@[inline]
pub fn (mut f NodeFactory) set_parent_if_needed(child mem.NodeId, parent mem.NodeId) {
	if f.set_parents && child != mem.nil_node_id && parent != mem.nil_node_id {
		f.tree.set_parent(child, parent)
	}
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) set_list_parents(list_id mem.NodeListId, parent mem.NodeId) {
	if !f.set_parents || list_id <= mem.empty_node_list_id || parent == mem.nil_node_id {
		return
	}
	f.tree.ensure_mutable()
	meta := f.tree.list_meta(list_id)
	start := int(meta.start)
	end := start + int(meta.len)
	for i in start .. end {
		child := f.tree.list_nodes[i]
		if child != mem.nil_node_id {
			f.tree.pool.set_parent(child, parent)
		}
	}
}

pub fn (mut f NodeFactory) new_node_list(nodes []mem.NodeId, pos i32, end i32) mem.NodeListId {
	return f.tree.alloc_list(nodes, pos, end, mf_none)
}

@[inline]
pub fn (mut f NodeFactory) new_empty_node_list(pos i32, end i32) mem.NodeListId {
	return f.tree.alloc_empty_list(pos, end, mf_none)
}

@[inline]
pub fn (mut f NodeFactory) new_node_list_1(node mem.NodeId, pos i32, end i32) mem.NodeListId {
	return f.tree.alloc_list_1(node, pos, end, mf_none)
}

@[inline]
pub fn (mut f NodeFactory) new_node_list_ptr(nodes &mem.NodeId, count int, pos i32, end i32) mem.NodeListId {
	return f.tree.alloc_list_ptr(nodes, count, pos, end, mf_none)
}

pub fn (mut f NodeFactory) new_modifier_list(nodes []mem.NodeId, pos i32, end i32) mem.NodeListId {
	mut mflags := mf_none
	for nid in nodes {
		mflags |= modifier_to_flag(f.tree.kind(nid))
	}
	return f.tree.alloc_list(nodes, pos, end, mflags)
}

@[inline]
pub fn (mut f NodeFactory) new_modifier_list_1(node mem.NodeId, pos i32, end i32) mem.NodeListId {
	mflags := modifier_to_flag(f.tree.kind(node))
	return f.tree.alloc_list_1(node, pos, end, mflags)
}

pub fn (mut f NodeFactory) new_modifier_list_ptr(nodes &mem.NodeId, count int, pos i32, end i32) mem.NodeListId {
	mut mflags := mf_none
	for i in 0 .. count {
		nid := unsafe { nodes[i] }
		mflags |= modifier_to_flag(f.tree.kind(nid))
	}
	return f.tree.alloc_list_ptr(nodes, count, pos, end, mflags)
}

@[inline]
pub fn (mut f NodeFactory) alloc(kind SyntaxKind, bits u8, flags NodeFlags, pos i32, end i32) mem.NodeId {
	f.node_count++
	return f.tree.alloc_node(kind, bits, flags, pos, end)
}

@[inline]
pub fn (mut f NodeFactory) alloc_with_class(kind SyntaxKind, cls u8, bits u8, flags NodeFlags, pos i32, end i32) mem.NodeId {
	f.node_count++
	return f.tree.alloc_node_with_class(kind, cls, bits, flags, pos, end)
}

@[inline]
pub fn (mut f NodeFactory) new_token(kind SyntaxKind, pos i32, end i32, flags NodeFlags) mem.NodeId {
	return f.alloc(kind, nb_none, flags, pos, end)
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_identifier(atom mem.AtomId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	f.text_count++
	id := f.alloc(.identifier, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_text, u32(atom))
	return id
}

@[inline]
pub fn (mut f NodeFactory) new_identifier_str(name string, pos i32, end i32, flags NodeFlags) mem.NodeId {
	atom := f.tree.intern_atom(name)
	return f.new_identifier(atom, pos, end, flags)
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_private_identifier(atom mem.AtomId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	f.text_count++
	id := f.alloc(.private_identifier, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_text, u32(atom))
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_literal(kind SyntaxKind, text string, tok_flags TokenFlags, pos i32, end i32, flags NodeFlags) mem.NodeId {
	f.text_count++
	id := f.alloc(kind, nb_none, flags, pos, end)
	tidx := f.tree.add_text(text)
	f.tree.set_field_row(id, &slot_text, tidx)
	f.tree.set_field_row(id, &slot_token_flags, tok_flags)
	return id
}

pub fn (mut f NodeFactory) new_jsx_text(text string, contains_only_ws bool, pos i32, end i32, flags NodeFlags) mem.NodeId {
	f.text_count++
	bits := if contains_only_ws { nb_contains_only_trivia_white_spaces } else { nb_none }
	kind := if contains_only_ws {
		SyntaxKind.jsx_text_all_white_spaces
	} else {
		SyntaxKind.jsx_text
	}
	id := f.alloc(kind, bits, flags, pos, end)
	tidx := f.tree.add_text(text)
	f.tree.set_field_row(id, &slot_text, tidx)
	return id
}

pub fn (mut f NodeFactory) new_template_literal_like(kind SyntaxKind, text string, raw_text string, tok_flags TokenFlags, tmpl_flags TokenFlags, pos i32, end i32, flags NodeFlags) mem.NodeId {
	f.text_count++
	id := f.alloc(kind, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_text, f.tree.add_text(text))
	f.tree.set_field_row(id, &slot_raw_text, f.tree.add_text(raw_text))
	f.tree.set_field_row(id, &slot_token_flags, tok_flags)
	f.tree.set_field_row(id, &slot_template_flags, tmpl_flags)
	return id
}

pub fn (mut f NodeFactory) new_source_file(statements mem.NodeListId, eof_token mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.source_file, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_statements, u32(statements))
	f.tree.set_field_row(id, &slot_end_of_file_token, u32(eof_token))
	f.set_list_parents(statements, id)
	f.set_parent_if_needed(eof_token, id)
	return id
}

pub fn (mut f NodeFactory) new_qualified_name(left mem.NodeId, right mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.qualified_name, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_left, u32(left))
	f.tree.set_field_row(id, &slot_right, u32(right))
	f.set_parent_if_needed(left, id)
	f.set_parent_if_needed(right, id)
	return id
}

pub fn (mut f NodeFactory) new_computed_property_name(expr mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.computed_property_name, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_expression, u32(expr))
	f.set_parent_if_needed(expr, id)
	return id
}

pub fn (mut f NodeFactory) new_decorator(expr mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.decorator, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_expression, u32(expr))
	f.set_parent_if_needed(expr, id)
	return id
}

pub fn (mut f NodeFactory) new_type_parameter_declaration(modifiers mem.NodeListId, name mem.NodeId, constraint mem.NodeId, default_type mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.type_parameter, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_modifiers, u32(modifiers))
	f.tree.set_field_row(id, &slot_name, u32(name))
	f.tree.set_field_row(id, &slot_constraint, u32(constraint))
	f.tree.set_field_row(id, &slot_default_type, u32(default_type))
	f.set_list_parents(modifiers, id)
	f.set_parent_if_needed(name, id)
	f.set_parent_if_needed(constraint, id)
	f.set_parent_if_needed(default_type, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_parameter_declaration(modifiers mem.NodeListId, dot_dot_dot mem.NodeId, name mem.NodeId, question mem.NodeId, type_node mem.NodeId, initializer mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	eff_flags := if question != mem.nil_node_id { flags | nf_optional_question } else { flags }
	id := f.alloc(.parameter, nb_none, eff_flags, pos, end)
	f.tree.set_field_row(id, &slot_modifiers, u32(modifiers))
	f.tree.set_field_row(id, &slot_dot_dot_dot_token, u32(dot_dot_dot))
	f.tree.set_field_row(id, &slot_name, u32(name))
	f.tree.set_field_row(id, &slot_question_token, u32(question))
	f.tree.set_field_row(id, &slot_type, u32(type_node))
	f.tree.set_field_row(id, &slot_initializer, u32(initializer))
	f.set_list_parents(modifiers, id)
	f.set_parent_if_needed(dot_dot_dot, id)
	f.set_parent_if_needed(name, id)
	f.set_parent_if_needed(question, id)
	f.set_parent_if_needed(type_node, id)
	f.set_parent_if_needed(initializer, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_block(statements mem.NodeListId, multi_line bool, pos i32, end i32, flags NodeFlags) mem.NodeId {
	bits := if multi_line { nb_multi_line } else { nb_none }
	id := f.alloc(.block, bits, flags, pos, end)
	f.tree.set_field_row(id, &slot_statements, u32(statements))
	f.set_list_parents(statements, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_variable_statement(modifiers mem.NodeListId, decl_list mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.variable_statement, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_modifiers, u32(modifiers))
	f.tree.set_field_row(id, &slot_declaration_list, u32(decl_list))
	f.set_list_parents(modifiers, id)
	f.set_parent_if_needed(decl_list, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_variable_declaration_list(declarations mem.NodeListId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.variable_declaration_list, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_declarations, u32(declarations))
	f.set_list_parents(declarations, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_variable_declaration(name mem.NodeId, excl mem.NodeId, type_node mem.NodeId, initializer mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.variable_declaration, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_name, u32(name))
	f.tree.set_field_row(id, &slot_exclamation_token, u32(excl))
	f.tree.set_field_row(id, &slot_type, u32(type_node))
	f.tree.set_field_row(id, &slot_initializer, u32(initializer))
	f.set_parent_if_needed(name, id)
	f.set_parent_if_needed(excl, id)
	f.set_parent_if_needed(type_node, id)
	f.set_parent_if_needed(initializer, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_expression_statement(expr mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.expression_statement, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_expression, u32(expr))
	f.set_parent_if_needed(expr, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_binary_expression(left mem.NodeId, op_token mem.NodeId, right mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.binary_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_left, u32(left))
	f.tree.set_field_row(id, &slot_operator_token, u32(op_token))
	f.tree.set_field_row(id, &slot_right, u32(right))
	f.set_parent_if_needed(left, id)
	f.set_parent_if_needed(op_token, id)
	f.set_parent_if_needed(right, id)
	return id
}

pub fn (mut f NodeFactory) new_prefix_unary_expression(op SyntaxKind, operand mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.prefix_unary_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_operator, u32(op))
	f.tree.set_field_row(id, &slot_operand, u32(operand))
	f.set_parent_if_needed(operand, id)
	return id
}

pub fn (mut f NodeFactory) new_postfix_unary_expression(operand mem.NodeId, op SyntaxKind, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.postfix_unary_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_operand, u32(operand))
	f.tree.set_field_row(id, &slot_operator, u32(op))
	f.set_parent_if_needed(operand, id)
	return id
}

pub fn (mut f NodeFactory) new_conditional_expression(cond mem.NodeId, qtok mem.NodeId, when_true mem.NodeId, ctok mem.NodeId, when_false mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.conditional_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_condition, u32(cond))
	f.tree.set_field_row(id, &slot_question_token, u32(qtok))
	f.tree.set_field_row(id, &slot_when_true, u32(when_true))
	f.tree.set_field_row(id, &slot_colon_token, u32(ctok))
	f.tree.set_field_row(id, &slot_when_false, u32(when_false))
	f.set_parent_if_needed(cond, id)
	f.set_parent_if_needed(qtok, id)
	f.set_parent_if_needed(when_true, id)
	f.set_parent_if_needed(ctok, id)
	f.set_parent_if_needed(when_false, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_call_expression(expr mem.NodeId, qdot mem.NodeId, type_args mem.NodeListId, args mem.NodeListId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.call_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_expression, u32(expr))
	f.tree.set_field_row(id, &slot_question_dot_token, u32(qdot))
	f.tree.set_field_row(id, &slot_type_arguments, u32(type_args))
	f.tree.set_field_row(id, &slot_arguments, u32(args))
	f.set_parent_if_needed(expr, id)
	f.set_parent_if_needed(qdot, id)
	f.set_list_parents(type_args, id)
	f.set_list_parents(args, id)
	return id
}

pub fn (mut f NodeFactory) new_new_expression(expr mem.NodeId, type_args mem.NodeListId, args mem.NodeListId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.new_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_expression, u32(expr))
	f.tree.set_field_row(id, &slot_type_arguments, u32(type_args))
	f.tree.set_field_row(id, &slot_arguments, u32(args))
	f.set_parent_if_needed(expr, id)
	f.set_list_parents(type_args, id)
	f.set_list_parents(args, id)
	return id
}

@[direct_array_access; inline]
pub fn (mut f NodeFactory) new_property_access_expression(expr mem.NodeId, qdot mem.NodeId, name mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.property_access_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_expression, u32(expr))
	f.tree.set_field_row(id, &slot_question_dot_token, u32(qdot))
	f.tree.set_field_row(id, &slot_name, u32(name))
	f.set_parent_if_needed(expr, id)
	f.set_parent_if_needed(qdot, id)
	f.set_parent_if_needed(name, id)
	return id
}

pub fn (mut f NodeFactory) new_element_access_expression(expr mem.NodeId, qdot mem.NodeId, arg_expr mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.element_access_expression, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_expression, u32(expr))
	f.tree.set_field_row(id, &slot_question_dot_token, u32(qdot))
	f.tree.set_field_row(id, &slot_argument_expression, u32(arg_expr))
	f.set_parent_if_needed(expr, id)
	f.set_parent_if_needed(qdot, id)
	f.set_parent_if_needed(arg_expr, id)
	return id
}

pub fn (mut f NodeFactory) new_function_declaration(modifiers mem.NodeListId, asterisk mem.NodeId, name mem.NodeId, type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId, body mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.function_declaration, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_modifiers, u32(modifiers))
	f.tree.set_field_row(id, &slot_asterisk_token, u32(asterisk))
	f.tree.set_field_row(id, &slot_name, u32(name))
	f.tree.set_field_row(id, &slot_type_parameters, u32(type_params))
	f.tree.set_field_row(id, &slot_parameters, u32(params))
	f.tree.set_field_row(id, &slot_type, u32(ret_type))
	f.tree.set_field_row(id, &slot_body, u32(body))
	f.set_list_parents(modifiers, id)
	f.set_parent_if_needed(asterisk, id)
	f.set_parent_if_needed(name, id)
	f.set_list_parents(type_params, id)
	f.set_list_parents(params, id)
	f.set_parent_if_needed(ret_type, id)
	f.set_parent_if_needed(body, id)
	return id
}

pub fn (mut f NodeFactory) new_arrow_function(modifiers mem.NodeListId, type_params mem.NodeListId, params mem.NodeListId, ret_type mem.NodeId, arrow_tok mem.NodeId, body mem.NodeId, pos i32, end i32, flags NodeFlags) mem.NodeId {
	id := f.alloc(.arrow_function, nb_none, flags, pos, end)
	f.tree.set_field_row(id, &slot_modifiers, u32(modifiers))
	f.tree.set_field_row(id, &slot_type_parameters, u32(type_params))
	f.tree.set_field_row(id, &slot_parameters, u32(params))
	f.tree.set_field_row(id, &slot_type, u32(ret_type))
	f.tree.set_field_row(id, &slot_equals_greater_than_token, u32(arrow_tok))
	f.tree.set_field_row(id, &slot_body, u32(body))
	f.set_list_parents(modifiers, id)
	f.set_list_parents(type_params, id)
	f.set_list_parents(params, id)
	f.set_parent_if_needed(ret_type, id)
	f.set_parent_if_needed(arrow_tok, id)
	f.set_parent_if_needed(body, id)
	return id
}
