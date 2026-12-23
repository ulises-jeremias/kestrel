module binder

import ast
import mem

@[direct_array_access; inline]
fn fast_ident_atom(sf &ast.SourceFileData, id mem.NodeId) mem.AtomId {
	if id == mem.nil_node_id {
		return mem.empty_atom_id
	}
	idx := int(ast.slot_text[sf.tree.class(id)])
	if idx < 0 {
		return mem.empty_atom_id
	}
	return mem.AtomId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_literal_text(sf &ast.SourceFileData, id mem.NodeId) string {
	if id == mem.nil_node_id {
		return ''
	}
	idx := int(ast.slot_text[sf.tree.class(id)])
	if idx < 0 {
		return ''
	}
	return sf.tree.text_by_idx(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_mods_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_modifiers[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_mod_flags(sf &ast.SourceFileData, id mem.NodeId) ast.ModifierFlags {
	mods := fast_mods_of(sf, id)
	if mods <= mem.empty_node_list_id {
		return ast.mf_none
	}
	return sf.tree.list_modifier_flags(mods)
}

@[direct_array_access; inline]
fn fast_name_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_name[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_id
	}
	return mem.NodeId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_expr_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_expression[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_id
	}
	return mem.NodeId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_body_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_body[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_id
	}
	return mem.NodeId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_type_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_type[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_id
	}
	return mem.NodeId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_init_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_initializer[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_id
	}
	return mem.NodeId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_stmts_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_statements[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_params_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_parameters[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_members_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_members[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_props_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_properties[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_elems_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_elements[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_args_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_arguments[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_type_args_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_type_arguments[sf.tree.class(id)])
	if idx < 0 {
		return mem.nil_node_list_id
	}
	return mem.NodeListId(sf.tree.slot(id, idx))
}

@[direct_array_access; inline]
fn fast_arg_expr_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_argument_expression[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_asterisk_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_asterisk_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_case_block_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_case_block[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_catch_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_catch_clause[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_clauses_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_clauses[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_list_id } else { mem.NodeListId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_cond_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_condition[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_decl_list_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_declaration_list[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_decls_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_declarations[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_list_id } else { mem.NodeListId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_dot_dot_dot_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_dot_dot_dot_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_else_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_else_statement[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_eof_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_end_of_file_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_export_clause_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_export_clause[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_extends_type_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_extends_type[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_finally_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_finally_block[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_import_clause_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_import_clause[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_incr_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_incrementor[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_keyword_kind(sf &ast.SourceFileData, id mem.NodeId) ast.SyntaxKind {
	if id == mem.nil_node_id {
		return .unknown
	}
	idx := int(ast.slot_keyword[sf.tree.class(id)])
	if idx < 0 {
		return .unknown
	}
	return unsafe { ast.SyntaxKind(u16(sf.tree.slot(id, idx))) }
}

@[direct_array_access; inline]
fn fast_label_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_label[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_left_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_left[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_mod_spec_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_module_specifier[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_ns_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_namespace[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_operand_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_operand[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_op_kind(sf &ast.SourceFileData, id mem.NodeId) ast.SyntaxKind {
	if id == mem.nil_node_id {
		return .unknown
	}
	idx := int(ast.slot_operator[sf.tree.class(id)])
	if idx < 0 {
		return .unknown
	}
	return unsafe { ast.SyntaxKind(u16(sf.tree.slot(id, idx))) }
}

@[direct_array_access; inline]
fn fast_op_tok_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_operator_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_postfix_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_postfix_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_prop_name_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_property_name[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_q_dot_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_question_dot_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_q_token_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_question_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_right_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_right[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_stmt_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_statement[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_tags_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeListId {
	if id == mem.nil_node_id {
		return mem.nil_node_list_id
	}
	idx := int(ast.slot_tags[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_list_id } else { mem.NodeListId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_then_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_then_statement[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_try_block_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_try_block[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_type_expr_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_type_expression[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_type_name_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_type_name[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_var_decl_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_variable_declaration[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_when_false_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_when_false[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_when_true_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_when_true[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_await_mod_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_await_modifier[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_colon_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_colon_token[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_true_type_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_true_type[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}

@[direct_array_access; inline]
fn fast_type_param_of(sf &ast.SourceFileData, id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	idx := int(ast.slot_type_parameter[sf.tree.class(id)])
	return if idx < 0 { mem.nil_node_id } else { mem.NodeId(sf.tree.slot(id, idx)) }
}
