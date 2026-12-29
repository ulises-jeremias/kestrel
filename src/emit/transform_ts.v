module emit

import ast
import mem

struct TsTransformer {
pub mut:
	ctx                    &EmitContext = unsafe { nil }
	f                      EmitNodeFactory
	resolver               EmitResolver
	opts                   TransformOptions
	verbatim_module_syntax bool
	preserve_const_enums   bool
	current_namespace_name string
}

// transform_typescript implements the emit transform typescript operation.
pub fn transform_typescript(mut ctx EmitContext, root mem.NodeId, resolver EmitResolver, opts TransformOptions) mem.NodeId {
	mut t := TsTransformer{
		ctx:                    unsafe { ctx }
		f:                      new_emit_node_factory(ctx)
		resolver:               resolver
		opts:                   opts
		verbatim_module_syntax: opts.compiler_options.verbatim_module_syntax.is_true()
		preserve_const_enums:   opts.compiler_options.should_preserve_const_enums()
	}
	return t.visit_source_file(root)
}

fn (mut t TsTransformer) visit_source_file(sf_node mem.NodeId) mem.NodeId {
	stmts := t.ctx.statements_of(sf_node)
	new_stmts := t.transform_statement_list(stmts, '')
	if new_stmts == stmts {
		return sf_node
	}
	eof := t.ctx.get_node_field_row(sf_node, &ast.slot_end_of_file_token)
	res := t.f.new_source_file(new_stmts, eof)
	t.ctx.set_original(res, sf_node)
	return res
}

fn visit_ts_expr_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &TsTransformer(state) }
	return t.visit_expr(id)
}

fn visit_ts_generic_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &TsTransformer(state) }
	return t.visit_node_generic(id)
}

fn (mut t TsTransformer) transform_statement_list(list_id mem.NodeListId, ns_name string) mem.NodeListId {
	if list_id <= mem.empty_node_list_id {
		return list_id
	}
	items := t.ctx.list_slice(list_id)
	mut out := []mem.NodeId{}
	mut changed := false
	for idx, item in items {
		k := t.ctx.kind(item)
		// Statements that expand into multiple statements (var E; (function(E){...})(E||(E={}));)
		if k == .enum_declaration {
			if !changed {
				changed = true
				out = []mem.NodeId{cap: items.len}
				for j in 0 .. idx {
					out << items[j]
				}
			}
			expanded := t.lower_enum_declaration(item, ns_name)
			for s in expanded {
				out << s
			}
			continue
		}
		if k == .module_declaration {
			if !changed {
				changed = true
				out = []mem.NodeId{cap: items.len}
				for j in 0 .. idx {
					out << items[j]
				}
			}
			expanded := t.lower_module_declaration(item, ns_name)
			for s in expanded {
				out << s
			}
			continue
		}
		next := t.visit_statement(item, ns_name)
		if !changed && next != item {
			changed = true
			out = []mem.NodeId{cap: items.len}
			for j in 0 .. idx {
				out << items[j]
			}
		}
		if changed {
			if next != mem.nil_node_id && t.ctx.kind(next) != .not_emitted_statement {
				out << next
			} else if next != item {
				// Preserves attached leading comments via not_emitted_statement if needed,
				// or omits purely erased statements
				if t.ctx.kind(next) == .not_emitted_statement {
					out << next
				}
			}
		}
	}
	if !changed {
		return list_id
	}
	return t.f.new_node_list(out)
}

fn (mut t TsTransformer) visit_statement(node mem.NodeId, ns_name string) mem.NodeId {
	if node == mem.nil_node_id {
		return node
	}
	k := t.ctx.kind(node)
	// Ambient declarations are always erased
	if t.ctx.has_modifier(node, ast.mf_ambient) {
		return t.f.new_not_emitted_statement(node)
	}
	match k {
		.interface_declaration, .type_alias_declaration, .missing_declaration,
		.namespace_export_declaration {
			return t.f.new_not_emitted_statement(node)
		}
		.import_declaration {
			return t.visit_import_declaration(node)
		}
		.import_equals_declaration {
			return t.visit_import_equals_declaration(node)
		}
		.export_declaration {
			return t.visit_export_declaration(node)
		}
		.export_assignment {
			expr := t.ctx.expression_of(node)
			new_expr := t.visit_expr(expr)
			if new_expr == expr {
				return node
			}
			res := t.f.new_export_assignment(t.ctx.modifiers_of(node), t.ctx.has_bit(node,
				ast.nb_is_export_equals), new_expr)
			t.ctx.set_original(res, node)
			return res
		}
		.function_declaration {
			return t.visit_function_declaration(node, ns_name)
		}
		.class_declaration {
			return t.visit_class(node, true)
		}
		.variable_statement {
			return t.visit_variable_statement(node, ns_name)
		}
		.block {
			stmts := t.ctx.statements_of(node)
			new_stmts := t.transform_statement_list(stmts, '')
			if new_stmts == stmts {
				return node
			}
			res := t.f.new_block(new_stmts, t.ctx.has_bit(node, ast.nb_multi_line))
			t.ctx.set_original(res, node)
			return res
		}
		else {
			return t.visit_node_generic(node)
		}
	}
}

fn (mut t TsTransformer) visit_import_declaration(node mem.NodeId) mem.NodeId {
	clause := t.ctx.get_node_field_row(node, &ast.slot_import_clause)
	if clause == mem.nil_node_id {
		// Side-effect import `import "mod";` is always kept
		return node
	}
	pm := unsafe { ast.SyntaxKind(u16(t.ctx.get_field_row(clause, &ast.slot_phase_modifier))) }
	if pm == .type_keyword {
		return t.f.new_not_emitted_statement(node)
	}
	def_name := t.ctx.name_of(clause)
	bindings := t.ctx.get_node_field_row(clause, &ast.slot_named_bindings)

	mut keep_default := false
	if def_name != mem.nil_node_id {
		if t.verbatim_module_syntax || t.resolver.is_referenced_alias_declaration(clause) {
			keep_default = true
		}
	}

	mut new_bindings := bindings
	if bindings != mem.nil_node_id {
		bk := t.ctx.kind(bindings)
		if bk == .namespace_import {
			if !t.verbatim_module_syntax && !t.resolver.is_referenced_alias_declaration(bindings) {
				new_bindings = mem.nil_node_id
			}
		} else if bk == .named_imports {
			elems := t.ctx.elements_of(bindings)
			items := t.ctx.list_slice(elems)
			mut kept := []mem.NodeId{cap: items.len}
			mut changed := false
			for sp in items {
				if t.ctx.has_bit(sp, ast.nb_is_type_only) {
					changed = true
					continue
				}
				if !t.verbatim_module_syntax && !t.resolver.is_referenced_alias_declaration(sp) {
					changed = true
					continue
				}
				kept << sp
			}
			if kept.len == 0 {
				new_bindings = mem.nil_node_id
			} else if changed {
				new_bindings = t.f.new_named_imports(t.f.new_node_list(kept))
				t.ctx.set_original(new_bindings, bindings)
			}
		}
	}

	if !keep_default && new_bindings == mem.nil_node_id {
		return t.f.new_not_emitted_statement(node)
	}
	final_def := if keep_default { def_name } else { mem.nil_node_id }
	if final_def == def_name && new_bindings == bindings {
		return node
	}
	new_clause := t.f.new_import_clause(pm, final_def, new_bindings)
	t.ctx.set_original(new_clause, clause)
	res := t.f.new_import_declaration(t.ctx.modifiers_of(node), new_clause, t.ctx.get_node_field_row(node,
		&ast.slot_module_specifier), t.ctx.get_node_field_row(node, &ast.slot_attributes))
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_import_equals_declaration(node mem.NodeId) mem.NodeId {
	if t.ctx.has_bit(node, ast.nb_is_type_only) {
		return t.f.new_not_emitted_statement(node)
	}
	mref := t.ctx.get_node_field_row(node, &ast.slot_module_reference)
	if t.ctx.kind(mref) == .external_module_reference {
		if !t.verbatim_module_syntax && !t.resolver.is_referenced_alias_declaration(node) {
			return t.f.new_not_emitted_statement(node)
		}
		return node
	}
	// `import x = A.B;` -> `var x = A.B;`
	if !t.resolver.is_referenced_alias_declaration(node) {
		return t.f.new_not_emitted_statement(node)
	}
	expr := t.entity_name_to_expr(mref)
	name := t.ctx.name_of(node)
	vdecl := t.f.new_variable_declaration(name, mem.nil_node_id, mem.nil_node_id, expr)
	vlist := t.f.new_variable_declaration_list(t.f.new_node_list([vdecl]), ast.nf_none)
	mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(node), ast.mf_typescript_modifier)
	res := t.f.new_variable_statement(mods, vlist)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) entity_name_to_expr(node mem.NodeId) mem.NodeId {
	if t.ctx.kind(node) == .qualified_name {
		left := t.entity_name_to_expr(t.ctx.get_node_field_row(node, &ast.slot_left))
		right := t.ctx.get_node_field_row(node, &ast.slot_right)
		return t.f.new_property_access_expression(left, right)
	}
	return node
}

fn (mut t TsTransformer) visit_export_declaration(node mem.NodeId) mem.NodeId {
	if t.ctx.has_bit(node, ast.nb_is_type_only) {
		return t.f.new_not_emitted_statement(node)
	}
	clause := t.ctx.get_node_field_row(node, &ast.slot_export_clause)
	if clause == mem.nil_node_id || t.ctx.kind(clause) != .named_exports {
		return node
	}
	elems := t.ctx.elements_of(clause)
	items := t.ctx.list_slice(elems)
	if items.len == 0 {
		// Preserve `export {};`
		return node
	}
	mut kept := []mem.NodeId{cap: items.len}
	mut changed := false
	for sp in items {
		if t.ctx.has_bit(sp, ast.nb_is_type_only) {
			changed = true
			continue
		}
		if !t.verbatim_module_syntax && !t.resolver.is_value_alias_declaration(sp) {
			changed = true
			continue
		}
		kept << sp
	}
	if !changed {
		return node
	}
	if kept.len == 0 {
		return t.f.new_not_emitted_statement(node)
	}
	new_clause := t.f.new_named_exports(t.f.new_node_list(kept))
	t.ctx.set_original(new_clause, clause)
	res := t.f.new_export_declaration(t.ctx.modifiers_of(node), false, new_clause, t.ctx.get_node_field_row(node,
		&ast.slot_module_specifier), t.ctx.get_node_field_row(node, &ast.slot_attributes))
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_function_declaration(node mem.NodeId, _ns_name string) mem.NodeId {
	body := t.ctx.body_of(node)
	if body == mem.nil_node_id {
		// Overload signature or ambient function -> erase
		return t.f.new_not_emitted_statement(node)
	}
	mods := t.ctx.modifiers_of(node)
	new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
	tparams := t.ctx.type_parameters_of(node)
	params := t.ctx.parameters_of(node)
	new_params, _ := t.visit_parameter_list(params, false)
	ret := t.ctx.type_of(node)
	new_body := t.visit_statement(body, '')
	if new_mods == mods && tparams <= mem.empty_node_list_id && new_params == params
		&& ret == mem.nil_node_id && new_body == body {
		return node
	}
	res := t.f.new_function_declaration(new_mods, t.ctx.get_node_field_row(node, &ast.slot_asterisk_token),
		t.ctx.name_of(node), mem.nil_node_list_id, new_params, mem.nil_node_id, new_body)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_variable_statement(node mem.NodeId, _ns_name string) mem.NodeId {
	mods := t.ctx.modifiers_of(node)
	new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
	vlist := t.ctx.get_node_field_row(node, &ast.slot_declaration_list)
	new_vlist := t.visit_variable_declaration_list(vlist)
	if new_mods == mods && new_vlist == vlist {
		return node
	}
	res := t.f.new_variable_statement(new_mods, new_vlist)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_variable_declaration_list(vlist mem.NodeId) mem.NodeId {
	decls := t.ctx.get_list_field_row(vlist, &ast.slot_declarations)
	items := t.ctx.list_slice(decls)
	mut out := []mem.NodeId{cap: items.len}
	mut changed := false
	for d in items {
		nd := t.visit_variable_declaration(d)
		if nd != d {
			changed = true
		}
		out << nd
	}
	if !changed {
		return vlist
	}
	res := t.f.new_variable_declaration_list(t.f.new_node_list(out), t.ctx.flags(vlist))
	t.ctx.set_original(res, vlist)
	return res
}

fn (mut t TsTransformer) visit_variable_declaration(node mem.NodeId) mem.NodeId {
	excl := t.ctx.get_node_field_row(node, &ast.slot_exclamation_token)
	tn := t.ctx.type_of(node)
	name := t.ctx.name_of(node)
	new_name := t.visit_node_generic(name)
	init := t.ctx.initializer_of(node)
	new_init := t.visit_expr(init)
	if excl == mem.nil_node_id && tn == mem.nil_node_id && new_name == name && new_init == init {
		return node
	}
	res := t.f.new_variable_declaration(new_name, mem.nil_node_id, mem.nil_node_id, new_init)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_class(node mem.NodeId, is_decl bool) mem.NodeId {
	mods := t.ctx.modifiers_of(node)
	new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
	tparams := t.ctx.type_parameters_of(node)
	heritage := t.ctx.get_list_field_row(node, &ast.slot_heritage_clauses)
	new_heritage := t.visit_heritage_clauses(heritage)
	members := t.ctx.members_of(node)
	new_members := t.visit_class_members(members)
	if new_mods == mods && tparams <= mem.empty_node_list_id && new_heritage == heritage
		&& new_members == members {
		return node
	}
	name := t.ctx.name_of(node)
	res := if is_decl {
		t.f.new_class_declaration(new_mods, name, mem.nil_node_list_id, new_heritage, new_members)
	} else {
		t.f.new_class_expression(new_mods, name, mem.nil_node_list_id, new_heritage, new_members)
	}
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_heritage_clauses(list_id mem.NodeListId) mem.NodeListId {
	if list_id <= mem.empty_node_list_id {
		return list_id
	}
	items := t.ctx.list_slice(list_id)
	mut out := []mem.NodeId{cap: items.len}
	mut changed := false
	for h in items {
		kw := unsafe { ast.SyntaxKind(u16(t.ctx.get_field_row(h, &ast.slot_token))) }
		if kw == .implements_keyword {
			changed = true
			continue
		}
		types := t.ctx.get_list_field_row(h, &ast.slot_types)
		t_items := t.ctx.list_slice(types)
		mut new_t_items := []mem.NodeId{cap: t_items.len}
		mut t_changed := false
		for ti in t_items {
			expr := t.ctx.expression_of(ti)
			new_expr := t.visit_expr(expr)
			targs := t.ctx.type_arguments_of(ti)
			if new_expr != expr || targs > mem.empty_node_list_id {
				t_changed = true
				ewt := t.f.new_expression_with_type_arguments(new_expr, mem.nil_node_list_id)
				t.ctx.set_original(ewt, ti)
				new_t_items << ewt
			} else {
				new_t_items << ti
			}
		}
		if t_changed {
			changed = true
			nh := t.f.new_heritage_clause(kw, t.f.new_node_list(new_t_items))
			t.ctx.set_original(nh, h)
			out << nh
		} else {
			out << h
		}
	}
	if !changed {
		return list_id
	}
	return t.f.new_node_list(out)
}

fn (mut t TsTransformer) visit_class_members(list_id mem.NodeListId) mem.NodeListId {
	if list_id <= mem.empty_node_list_id {
		return list_id
	}
	items := t.ctx.list_slice(list_id)
	mut out := []mem.NodeId{cap: items.len}
	mut changed := false
	for m in items {
		k := t.ctx.kind(m)
		if t.ctx.has_modifier(m, ast.mf_ambient | ast.mf_abstract) || k == .index_signature {
			changed = true
			continue
		}
		match k {
			.property_declaration {
				nm := t.visit_property_declaration(m)
				if nm != m {
					changed = true
				}
				if nm != mem.nil_node_id && t.ctx.kind(nm) != .not_emitted_type_element {
					out << nm
				}
			}
			.method_declaration {
				nm := t.visit_method_declaration(m)
				if nm != m {
					changed = true
				}
				if nm != mem.nil_node_id && t.ctx.kind(nm) != .not_emitted_type_element {
					out << nm
				}
			}
			.constructor {
				nm := t.visit_constructor(m)
				if nm != m {
					changed = true
				}
				if nm != mem.nil_node_id && t.ctx.kind(nm) != .not_emitted_type_element {
					out << nm
				}
			}
			.get_accessor, .set_accessor {
				nm := t.visit_accessor(m, k)
				if nm != m {
					changed = true
				}
				if nm != mem.nil_node_id && t.ctx.kind(nm) != .not_emitted_type_element {
					out << nm
				}
			}
			else {
				nm := t.visit_node_generic(m)
				if nm != m {
					changed = true
				}
				out << nm
			}
		}
	}
	if !changed {
		return list_id
	}
	return t.f.new_node_list(out)
}

fn (mut t TsTransformer) visit_property_declaration(node mem.NodeId) mem.NodeId {
	mods := t.ctx.modifiers_of(node)
	new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
	pf := t.ctx.get_node_field_row(node, &ast.slot_postfix_token)
	tn := t.ctx.type_of(node)
	name := t.ctx.name_of(node)
	new_name := t.visit_node_generic(name)
	init := t.ctx.initializer_of(node)
	new_init := t.visit_expr(init)
	if new_mods == mods && pf == mem.nil_node_id && tn == mem.nil_node_id && new_name == name
		&& new_init == init {
		return node
	}
	res := t.f.new_property_declaration(new_mods, new_name, mem.nil_node_id, mem.nil_node_id,
		new_init)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_method_declaration(node mem.NodeId) mem.NodeId {
	body := t.ctx.body_of(node)
	if body == mem.nil_node_id {
		return t.f.alloc(.not_emitted_type_element, ast.nb_none, ast.nf_none)
	}
	mods := t.ctx.modifiers_of(node)
	new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
	qtok := t.ctx.get_node_field_row(node, &ast.slot_question_token)
	tparams := t.ctx.type_parameters_of(node)
	params := t.ctx.parameters_of(node)
	new_params, _ := t.visit_parameter_list(params, false)
	ret := t.ctx.type_of(node)
	new_body := t.visit_statement(body, '')
	if new_mods == mods && qtok == mem.nil_node_id && tparams <= mem.empty_node_list_id
		&& new_params == params && ret == mem.nil_node_id && new_body == body {
		return node
	}
	res := t.f.new_method_declaration(new_mods, t.ctx.get_node_field_row(node, &ast.slot_asterisk_token),
		t.ctx.name_of(node), mem.nil_node_id, mem.nil_node_list_id, new_params, mem.nil_node_id,
		new_body)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_accessor(node mem.NodeId, k ast.SyntaxKind) mem.NodeId {
	body := t.ctx.body_of(node)
	if body == mem.nil_node_id {
		return t.f.alloc(.not_emitted_type_element, ast.nb_none, ast.nf_none)
	}
	mods := t.ctx.modifiers_of(node)
	new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
	tparams := t.ctx.type_parameters_of(node)
	params := t.ctx.parameters_of(node)
	new_params, _ := t.visit_parameter_list(params, false)
	ret := t.ctx.type_of(node)
	new_body := t.visit_statement(body, '')
	if new_mods == mods && tparams <= mem.empty_node_list_id && new_params == params
		&& ret == mem.nil_node_id && new_body == body {
		return node
	}
	res := t.f.new_accessor_declaration(k, new_mods, t.ctx.name_of(node), mem.nil_node_list_id,
		new_params, mem.nil_node_id, new_body)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) visit_constructor(node mem.NodeId) mem.NodeId {
	body := t.ctx.body_of(node)
	if body == mem.nil_node_id {
		return t.f.alloc(.not_emitted_type_element, ast.nb_none, ast.nf_none)
	}
	mods := t.ctx.modifiers_of(node)
	new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
	params := t.ctx.parameters_of(node)
	new_params, prop_names := t.visit_parameter_list(params, true)
	mut new_body := t.visit_statement(body, '')
	if prop_names.len > 0 {
		new_body = t.prepend_parameter_properties(new_body, prop_names)
	}
	if new_mods == mods && new_params == params && new_body == body {
		return node
	}
	res := t.f.new_constructor_declaration(new_mods, new_params, new_body)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t TsTransformer) prepend_parameter_properties(body mem.NodeId, prop_names []mem.NodeId) mem.NodeId {
	old_stmts := t.ctx.list_slice(t.ctx.statements_of(body))
	mut assigns := []mem.NodeId{cap: prop_names.len}
	for pn in prop_names {
		this_expr := t.f.new_token(.this_keyword)
		prop_acc := t.f.new_property_access_expression(this_expr, pn)
		assign := t.f.new_assignment(prop_acc, pn)
		assigns << t.f.new_expression_statement(assign)
	}
	// Find `super(...)` statement if present at start of constructor
	mut super_idx := -1
	for i, s in old_stmts {
		if t.ctx.kind(s) == .expression_statement {
			expr := t.ctx.expression_of(s)
			if t.ctx.kind(expr) == .call_expression
				&& t.ctx.kind(t.ctx.expression_of(expr)) == .super_keyword {
				super_idx = i
				break
			}
		}
	}
	mut new_stmts := []mem.NodeId{cap: old_stmts.len + assigns.len}
	if super_idx >= 0 {
		for i := 0; i <= super_idx; i++ {
			new_stmts << old_stmts[i]
		}
		for a in assigns {
			new_stmts << a
		}
		for i := super_idx + 1; i < old_stmts.len; i++ {
			new_stmts << old_stmts[i]
		}
	} else {
		for a in assigns {
			new_stmts << a
		}
		for s in old_stmts {
			new_stmts << s
		}
	}
	res := t.f.new_block(t.f.new_node_list(new_stmts), true)
	t.ctx.set_original(res, body)
	return res
}

fn (mut t TsTransformer) visit_parameter_list(list_id mem.NodeListId, collect_param_props bool) (mem.NodeListId, []mem.NodeId) {
	if list_id <= mem.empty_node_list_id {
		return list_id, []mem.NodeId{}
	}
	items := t.ctx.list_slice(list_id)
	mut out := []mem.NodeId{cap: items.len}
	mut prop_names := []mem.NodeId{}
	mut changed := false
	for i, param in items {
		name := t.ctx.name_of(param)
		if i == 0 && t.ctx.kind(name) == .identifier && t.ctx.text_of(name) == 'this' {
			changed = true
			continue
		}
		mods := t.ctx.modifiers_of(param)
		if collect_param_props
			&& (t.ctx.list_modifier_flags(mods) & ast.mf_parameter_property_modifier) != 0
			&& t.ctx.kind(name) == .identifier {
			prop_names << name
		}
		new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
		qtok := t.ctx.get_node_field_row(param, &ast.slot_question_token)
		tn := t.ctx.type_of(param)
		new_name := t.visit_node_generic(name)
		init := t.ctx.initializer_of(param)
		new_init := t.visit_expr(init)
		if new_mods != mods || qtok != mem.nil_node_id || tn != mem.nil_node_id
			|| new_name != name || new_init != init {
			changed = true
			np := t.f.new_parameter_declaration(new_mods, t.ctx.get_node_field_row(param,
				&ast.slot_dot_dot_dot_token), new_name, mem.nil_node_id, mem.nil_node_id,
				new_init)
			t.ctx.set_original(np, param)
			out << np
		} else {
			out << param
		}
	}
	if !changed {
		return list_id, prop_names
	}
	return t.f.new_node_list(out), prop_names
}

fn (mut t TsTransformer) visit_expr(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return node
	}
	k := t.ctx.kind(node)
	match k {
		.as_expression, .satisfies_expression, .type_assertion_expression, .non_null_expression {
			return t.visit_expr(t.ctx.expression_of(node))
		}
		.property_access_expression, .element_access_expression {
			// Check for const enum inlining via EmitResolver
			cv := t.resolver.get_constant_value(node)
			if cv.kind == .number_val {
				lit := t.f.new_numeric_literal(cv.raw)
				t.ctx.set_original(lit, node)
				return lit
			}
			if cv.kind == .string_val {
				lit := t.f.new_string_literal(cv.str_val, false)
				t.ctx.set_original(lit, node)
				return lit
			}
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_ts_generic_cb)
		}
		.call_expression {
			expr := t.ctx.expression_of(node)
			new_expr := t.visit_expr(expr)
			targs := t.ctx.type_arguments_of(node)
			args := t.ctx.arguments_of(node)
			new_args := visit_node_list_ctx(mut t.ctx, args, unsafe { voidptr(&t) }, visit_ts_expr_cb)
			if new_expr == expr && targs <= mem.empty_node_list_id && new_args == args {
				return node
			}
			res := t.f.new_call_expression(new_expr, t.ctx.get_node_field_row(node, &ast.slot_question_dot_token),
				mem.nil_node_list_id, new_args)
			t.ctx.set_original(res, node)
			return res
		}
		.new_expression {
			expr := t.ctx.expression_of(node)
			new_expr := t.visit_expr(expr)
			targs := t.ctx.type_arguments_of(node)
			args := t.ctx.arguments_of(node)
			new_args := visit_node_list_ctx(mut t.ctx, args, unsafe { voidptr(&t) }, visit_ts_expr_cb)
			if new_expr == expr && targs <= mem.empty_node_list_id && new_args == args {
				return node
			}
			res := t.f.new_new_expression(new_expr, mem.nil_node_list_id, new_args)
			t.ctx.set_original(res, node)
			return res
		}
		.function_expression {
			mods := t.ctx.modifiers_of(node)
			new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
			tparams := t.ctx.type_parameters_of(node)
			params := t.ctx.parameters_of(node)
			new_params, _ := t.visit_parameter_list(params, false)
			ret := t.ctx.type_of(node)
			body := t.ctx.body_of(node)
			new_body := t.visit_statement(body, '')
			if new_mods == mods && tparams <= mem.empty_node_list_id && new_params == params
				&& ret == mem.nil_node_id && new_body == body {
				return node
			}
			res := t.f.new_function_expression(new_mods, t.ctx.get_node_field_row(node,
				&ast.slot_asterisk_token), t.ctx.name_of(node), mem.nil_node_list_id,
				new_params, mem.nil_node_id, new_body)
			t.ctx.set_original(res, node)
			return res
		}
		.arrow_function {
			mods := t.ctx.modifiers_of(node)
			new_mods := strip_modifiers(mut t.ctx, mods, ast.mf_typescript_modifier)
			tparams := t.ctx.type_parameters_of(node)
			params := t.ctx.parameters_of(node)
			new_params, _ := t.visit_parameter_list(params, false)
			ret := t.ctx.type_of(node)
			body := t.ctx.body_of(node)
			new_body := t.visit_node_generic(body)
			if new_mods == mods && tparams <= mem.empty_node_list_id && new_params == params
				&& ret == mem.nil_node_id && new_body == body {
				return node
			}
			res := t.f.new_arrow_function(new_mods, mem.nil_node_list_id, new_params,
				mem.nil_node_id, t.ctx.get_node_field_row(node, &ast.slot_equals_greater_than_token),
				new_body)
			t.ctx.set_original(res, node)
			return res
		}
		.class_expression {
			return t.visit_class(node, false)
		}
		else {
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_ts_generic_cb)
		}
	}
}

fn (mut t TsTransformer) visit_node_generic(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return node
	}
	k := t.ctx.kind(node)
	match k {
		.as_expression, .satisfies_expression, .type_assertion_expression, .non_null_expression,
		.call_expression, .new_expression, .property_access_expression,
		.element_access_expression, .function_expression, .arrow_function, .class_expression {
			return t.visit_expr(node)
		}
		.interface_declaration, .type_alias_declaration, .missing_declaration,
		.import_declaration, .import_equals_declaration, .export_declaration,
		.function_declaration, .class_declaration, .variable_statement {
			return t.visit_statement(node, '')
		}
		.variable_declaration_list {
			return t.visit_variable_declaration_list(node)
		}
		.variable_declaration {
			return t.visit_variable_declaration(node)
		}
		.block {
			stmts := t.ctx.statements_of(node)
			new_stmts := t.transform_statement_list(stmts, '')
			if new_stmts == stmts {
				return node
			}
			res := t.f.new_block(new_stmts, t.ctx.has_bit(node, ast.nb_multi_line))
			t.ctx.set_original(res, node)
			return res
		}
		.method_declaration {
			return t.visit_method_declaration(node)
		}
		.get_accessor, .set_accessor {
			return t.visit_accessor(node, k)
		}
		else {
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_ts_generic_cb)
		}
	}
}

// ── Enum & Namespace Lowering ─────────────────────────────────────────────────

fn (mut t TsTransformer) lower_enum_declaration(node mem.NodeId, ns_name string) []mem.NodeId {
	if t.ctx.has_modifier(node, ast.mf_ambient) {
		return []mem.NodeId{}
	}
	if t.ctx.has_modifier(node, ast.mf_const) && !t.preserve_const_enums {
		return []mem.NodeId{}
	}
	name_node := t.ctx.name_of(node)
	ename := t.ctx.text_of(name_node)
	is_exported := t.ctx.has_modifier(node, ast.mf_export)

	mut out := []mem.NodeId{}
	// `var E;` or `export var E;` (unless inside namespace, where `var E;` + `NS.E = E`)
	mut var_mods := mem.empty_node_list_id
	if is_exported && ns_name == '' {
		var_mods = t.f.new_modifier_list([t.f.new_token(.export_keyword)])
	}
	vdecl := t.f.new_variable_declaration(name_node, mem.nil_node_id, mem.nil_node_id,
		mem.nil_node_id)
	vlist := t.f.new_variable_declaration_list(t.f.new_node_list([vdecl]), ast.nf_none)
	var_stmt := t.f.new_variable_statement(var_mods, vlist)
	t.ctx.set_original(var_stmt, node)
	out << var_stmt

	// Build IIFE body statements
	members := t.ctx.list_slice(t.ctx.members_of(node))
	mut body_stmts := []mem.NodeId{cap: members.len}
	mut next_num := 0
	mut has_num := true
	for m in members {
		m_name := t.ctx.name_of(m)
		mk := t.ctx.kind(m_name)
		m_key_str := if mk == .string_literal {
			t.ctx.literal_text(m_name)
		} else {
			t.ctx.text_of(m_name)
		}
		init := t.ctx.initializer_of(m)
		mut val_expr := mem.nil_node_id
		mut is_string_member := false
		if init != mem.nil_node_id {
			ik := t.ctx.kind(init)
			if ik == .string_literal || ik == .no_substitution_template_literal {
				is_string_member = true
				has_num = false
				val_expr = t.visit_expr(init)
			} else if ik == .numeric_literal {
				txt := t.ctx.text_of(init)
				next_num = txt.int() + 1
				has_num = true
				val_expr = init
			} else {
				// Computed or negative enum initializer
				cv := t.resolver.get_enum_member_value(m)
				if cv.kind == .string_val {
					is_string_member = true
					has_num = false
					val_expr = t.f.new_string_literal(cv.str_val, false)
				} else if cv.kind == .number_val {
					next_num = int(cv.num_val) + 1
					has_num = true
					val_expr = t.visit_expr(init)
				} else {
					has_num = false
					val_expr = t.visit_expr(init)
				}
			}
		} else {
			val_expr = t.f.new_numeric_literal('${next_num}')
			if has_num {
				next_num++
			}
		}
		key_lit := t.f.new_string_literal(m_key_str, false)
		e_lhs := t.f.new_element_access_expression(t.f.new_identifier(ename), key_lit)
		assign_inner := t.f.new_assignment(e_lhs, val_expr)
		if is_string_member {
			body_stmts << t.f.new_expression_statement(assign_inner)
		} else {
			// Reverse mapping: `E[E["A"] = 0] = "A";`
			rev_lhs := t.f.new_element_access_expression(t.f.new_identifier(ename), assign_inner)
			rev_assign := t.f.new_assignment(rev_lhs, t.f.new_string_literal(m_key_str,
				false))
			body_stmts << t.f.new_expression_statement(rev_assign)
		}
	}

	param := t.f.new_parameter_declaration(mem.nil_node_list_id, mem.nil_node_id, t.f.new_identifier(ename),
		mem.nil_node_id, mem.nil_node_id, mem.nil_node_id)
	fn_expr := t.f.new_function_expression(mem.nil_node_list_id, mem.nil_node_id, mem.nil_node_id,
		mem.nil_node_list_id, t.f.new_node_list([param]), mem.nil_node_id, t.f.new_block(t.f.new_node_list(body_stmts),
			true))
	paren_fn := t.f.new_parenthesized_expression(fn_expr)

	// Argument: `E || (E = {})` or `(E = NS.E || (NS.E = {}))`
	obj_empty := t.f.new_object_literal_expression(mem.empty_node_list_id, false)
	mut iife_arg := mem.nil_node_id
	if ns_name != '' && is_exported {
		ns_prop := t.f.new_property_access_str(t.f.new_identifier(ns_name), ename)
		ns_init := t.f.new_parenthesized_expression(t.f.new_assignment(ns_prop, obj_empty))
		ns_or := t.f.new_binary_expression(ns_prop, .bar_bar_token, ns_init)
		iife_arg = t.f.new_assignment(t.f.new_identifier(ename), ns_or)
	} else {
		e_init := t.f.new_parenthesized_expression(t.f.new_assignment(t.f.new_identifier(ename),
			obj_empty))
		iife_arg = t.f.new_binary_expression(t.f.new_identifier(ename), .bar_bar_token,
			e_init)
	}
	call := t.f.new_call_expression(paren_fn, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
		iife_arg,
	]))
	out << t.f.new_expression_statement(call)
	return out
}

fn (mut t TsTransformer) lower_module_declaration(node mem.NodeId, parent_ns string) []mem.NodeId {
	if t.ctx.has_modifier(node, ast.mf_ambient) {
		return []mem.NodeId{}
	}
	name_node := t.ctx.name_of(node)
	if t.ctx.kind(name_node) == .string_literal {
		return []mem.NodeId{}
	}
	body := t.ctx.body_of(node)
	if body == mem.nil_node_id {
		return []mem.NodeId{}
	}
	ns_name := t.ctx.text_of(name_node)
	is_exported := t.ctx.has_modifier(node, ast.mf_export) || parent_ns != '' && (t.ctx.flags(node) & ast.nf_nested_namespace) != 0

	mut inner_stmts := []mem.NodeId{}
	bk := t.ctx.kind(body)
	if bk == .module_declaration {
		inner_stmts = t.lower_module_declaration(body, ns_name)
	} else if bk == .module_block {
		raw_stmts := t.ctx.statements_of(body)
		transformed_list := t.transform_statement_list(raw_stmts, ns_name)
		raw_items := t.ctx.list_slice(transformed_list)
		for s in raw_items {
			if t.ctx.kind(s) == .not_emitted_statement {
				continue
			}
			// Attach exported namespace members onto `ns_name.member = member`
			sk := t.ctx.kind(s)
			if t.ctx.has_modifier(s, ast.mf_export) {
				match sk {
					.variable_statement {
						vlist := t.ctx.get_node_field_row(s, &ast.slot_declaration_list)
						decls := t.ctx.list_slice(t.ctx.get_list_field_row(vlist, &ast.slot_declarations))
						stripped := clone_node_with_new_modifiers(mut t.ctx, s, mem.empty_node_list_id)
						inner_stmts << stripped
						for d in decls {
							dn := t.ctx.name_of(d)
							if t.ctx.kind(dn) == .identifier {
								prop := t.f.new_property_access_str(t.f.new_identifier(ns_name),
									t.ctx.text_of(dn))
								inner_stmts << t.f.new_expression_statement(t.f.new_assignment(prop,
									dn))
							}
						}
						continue
					}
					.function_declaration, .class_declaration {
						dn := t.ctx.name_of(s)
						stripped := clone_node_with_new_modifiers(mut t.ctx, s, mem.empty_node_list_id)
						inner_stmts << stripped
						if dn != mem.nil_node_id {
							prop := t.f.new_property_access_str(t.f.new_identifier(ns_name),
								t.ctx.text_of(dn))
							inner_stmts << t.f.new_expression_statement(t.f.new_assignment(prop,
								dn))
						}
						continue
					}
					else {}
				}
			}
			inner_stmts << s
		}
	}

	if inner_stmts.len == 0 {
		return []mem.NodeId{}
	}

	mut out := []mem.NodeId{}
	mut var_mods := mem.empty_node_list_id
	if is_exported && parent_ns == '' {
		var_mods = t.f.new_modifier_list([t.f.new_token(.export_keyword)])
	}
	vdecl := t.f.new_variable_declaration(name_node, mem.nil_node_id, mem.nil_node_id,
		mem.nil_node_id)
	vlist := t.f.new_variable_declaration_list(t.f.new_node_list([vdecl]), ast.nf_none)
	out << t.f.new_variable_statement(var_mods, vlist)

	param := t.f.new_parameter_declaration(mem.nil_node_list_id, mem.nil_node_id, t.f.new_identifier(ns_name),
		mem.nil_node_id, mem.nil_node_id, mem.nil_node_id)
	fn_expr := t.f.new_function_expression(mem.nil_node_list_id, mem.nil_node_id, mem.nil_node_id,
		mem.nil_node_list_id, t.f.new_node_list([param]), mem.nil_node_id, t.f.new_block(t.f.new_node_list(inner_stmts),
			true))
	paren_fn := t.f.new_parenthesized_expression(fn_expr)

	obj_empty := t.f.new_object_literal_expression(mem.empty_node_list_id, false)
	mut iife_arg := mem.nil_node_id
	if parent_ns != '' {
		ns_prop := t.f.new_property_access_str(t.f.new_identifier(parent_ns), ns_name)
		ns_init := t.f.new_parenthesized_expression(t.f.new_assignment(ns_prop, obj_empty))
		ns_or := t.f.new_binary_expression(ns_prop, .bar_bar_token, ns_init)
		iife_arg = t.f.new_assignment(t.f.new_identifier(ns_name), ns_or)
	} else {
		ns_init := t.f.new_parenthesized_expression(t.f.new_assignment(t.f.new_identifier(ns_name),
			obj_empty))
		iife_arg = t.f.new_binary_expression(t.f.new_identifier(ns_name), .bar_bar_token,
			ns_init)
	}
	call := t.f.new_call_expression(paren_fn, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
		iife_arg,
	]))
	out << t.f.new_expression_statement(call)
	return out
}
