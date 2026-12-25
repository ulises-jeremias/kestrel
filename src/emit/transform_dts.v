module emit

import ast
import diag
import mem
import scanner

struct DtsTransformer {
pub mut:
	ctx                   &EmitContext = unsafe { nil }
	f                     EmitNodeFactory
	resolver              EmitResolver
	opts                  TransformOptions
	is_external_module    bool
	strip_internal        bool
	isolated_declarations bool
	diagnostics           []diag.Diagnostic
}

// transform_declarations implements the emit transform declarations operation.
pub fn transform_declarations(mut ctx EmitContext, root mem.NodeId, resolver EmitResolver, mut opts TransformOptions) mem.NodeId {
	is_mod := opts.compiler_options.get_emit_module_detection_kind() == .force
		|| detect_is_external_module(ctx, root)
	mut t := DtsTransformer{
		ctx:                   unsafe { ctx }
		f:                     new_emit_node_factory(ctx)
		resolver:              resolver
		opts:                  opts
		is_external_module:    is_mod
		strip_internal:        opts.compiler_options.strip_internal.is_true()
		isolated_declarations: opts.compiler_options.isolated_declarations.is_true()
	}
	res := t.visit_source_file(root)
	for d in t.diagnostics {
		opts.diagnostics << d
	}
	return res
}

fn detect_is_external_module(ctx &EmitContext, sf_node mem.NodeId) bool {
	if !isnil(ctx.source_file) && ctx.source_file.external_module_indicator != mem.nil_node_id {
		return true
	}
	for s in ctx.list_slice(ctx.statements_of(sf_node)) {
		k := ctx.kind(s)
		if k == .import_declaration || k == .export_declaration || k == .export_assignment
			|| k == .namespace_export_declaration || ctx.has_modifier(s, ast.mf_export) {
			return true
		}
		if k == .import_equals_declaration {
			mref := ctx.get_node_field_row(s, &ast.slot_module_reference)
			if ctx.kind(mref) == .external_module_reference {
				return true
			}
		}
	}
	return false
}

fn (t &DtsTransformer) is_internal_comment(node mem.NodeId) bool {
	if !t.strip_internal || isnil(t.ctx.source_file) {
		return false
	}
	rng := t.ctx.comment_range(node)
	p := int(rng.pos)
	if p < 0 || p >= t.ctx.source_file.text.len {
		return false
	}
	ranges := scanner.get_leading_comment_ranges(t.ctx.source_file.text, p)
	for r in ranges {
		if rng.end > rng.pos && int(r.end) > int(rng.end) {
			break
		}
		if t.ctx.source_file.text[int(r.pos)..int(r.end)].contains('@internal') {
			return true
		}
	}
	return false
}

fn (t &DtsTransformer) is_visible_top_level(node mem.NodeId) bool {
	if t.is_internal_comment(node) {
		return false
	}
	if !t.is_external_module {
		return true
	}
	if t.ctx.has_modifier(node, ast.mf_export) {
		return true
	}
	return t.resolver.is_declaration_visible(node)
}

fn (mut t DtsTransformer) ensure_declare_modifier(mods mem.NodeListId, in_namespace bool) mem.NodeListId {
	if in_namespace {
		return strip_modifiers(mut t.ctx, mods, ast.mf_ambient)
	}
	flags := t.ctx.list_modifier_flags(mods)
	if (flags & ast.mf_ambient) != 0 {
		return mods
	}
	mut items := t.ctx.list_slice(mods)
	mut out := []mem.NodeId{cap: items.len + 1}
	mut added := false
	for m in items {
		k := t.ctx.kind(m)
		if k == .decorator {
			continue
		}
		out << m
		if k == .export_keyword || k == .default_keyword {
			// Insert `declare` after `export` / `default`
		}
	}
	// Put `export`, `default`, then `declare`, then remaining modifiers (e.g. `abstract`, `const`)
	mut ordered := []mem.NodeId{cap: out.len + 1}
	if (flags & ast.mf_export) != 0 {
		ordered << t.f.new_token(.export_keyword)
	}
	if (flags & ast.mf_default) != 0 {
		ordered << t.f.new_token(.default_keyword)
	}
	ordered << t.f.new_token(.declare_keyword)
	added = true
	_ = added
	if (flags & ast.mf_abstract) != 0 {
		ordered << t.f.new_token(.abstract_keyword)
	}
	if (flags & ast.mf_const) != 0 {
		ordered << t.f.new_token(.const_keyword)
	}
	return t.f.new_modifier_list(ordered)
}

fn (mut t DtsTransformer) visit_source_file(sf_node mem.NodeId) mem.NodeId {
	stmts := t.ctx.list_slice(t.ctx.statements_of(sf_node))
	mut transformed := []mem.NodeId{len: stmts.len, init: mem.nil_node_id}
	mut has_export := false
	mut used_names := map[string]bool{}

	// Pass 1: transform non-import statements and collect referenced names in emitted .d.ts AST
	for i, stmt in stmts {
		k := t.ctx.kind(stmt)
		match k {
			.import_declaration, .import_equals_declaration {
				if k == .import_equals_declaration && t.ctx.has_modifier(stmt, ast.mf_export) {
					transformed[i] = stmt
					has_export = true
					collect_dts_referenced_names(t.ctx, stmt, mut used_names)
				}
			}
			.export_declaration, .export_assignment, .namespace_export_declaration {
				if !t.is_internal_comment(stmt) {
					transformed[i] = stmt
					has_export = true
					collect_dts_referenced_names(t.ctx, stmt, mut used_names)
				}
			}
			else {
				emitted := t.transform_declaration_statement(stmt, false)
				if emitted != mem.nil_node_id && t.ctx.kind(emitted) != .not_emitted_statement {
					transformed[i] = emitted
					if t.ctx.has_modifier(emitted, ast.mf_export) {
						has_export = true
					}
					collect_dts_referenced_names(t.ctx, emitted, mut used_names)
				}
			}
		}
	}

	// Pass 2: assemble output statements, eliding imports unused in emitted .d.ts declarations
	mut out := []mem.NodeId{cap: stmts.len}
	verbatim := t.opts.compiler_options.verbatim_module_syntax.is_true()
	for i, stmt in stmts {
		k := t.ctx.kind(stmt)
		if k == .import_declaration {
			kept := t.prune_dts_import_declaration(stmt, used_names, verbatim)
			if kept != mem.nil_node_id {
				out << kept
			}
		} else if k == .import_equals_declaration && !t.ctx.has_modifier(stmt, ast.mf_export) {
			iname := t.ctx.name_of(stmt)
			if verbatim || (iname != mem.nil_node_id && t.ctx.text_of(iname) in used_names) {
				out << stmt
			}
		} else if transformed[i] != mem.nil_node_id {
			out << transformed[i]
		}
	}

	// Ensure module files retain an `export {};` marker if all exports were stripped
	if t.is_external_module && !has_export {
		empty_exp := t.f.new_export_declaration(mem.nil_node_list_id, false, t.f.new_named_exports(mem.empty_node_list_id),
			mem.nil_node_id, mem.nil_node_id)
		out << empty_exp
	}

	eof := t.ctx.get_node_field_row(sf_node, &ast.slot_end_of_file_token)
	res := t.f.new_source_file(t.f.new_node_list(out), eof)
	t.ctx.set_original(res, sf_node)
	return res
}

fn (mut t DtsTransformer) prune_dts_import_declaration(stmt mem.NodeId, used_names map[string]bool, verbatim bool) mem.NodeId {
	clause := t.ctx.get_node_field_row(stmt, &ast.slot_import_clause)
	if clause == mem.nil_node_id || verbatim {
		return stmt
	}
	def_name := t.ctx.name_of(clause)
	bindings := t.ctx.get_node_field_row(clause, &ast.slot_named_bindings)
	keep_def := def_name != mem.nil_node_id && (t.ctx.text_of(def_name) in used_names)
	mut new_bindings := mem.nil_node_id
	if bindings != mem.nil_node_id {
		bk := t.ctx.kind(bindings)
		if bk == .namespace_import {
			ns_name := t.ctx.name_of(bindings)
			if ns_name != mem.nil_node_id && (t.ctx.text_of(ns_name) in used_names) {
				new_bindings = bindings
			}
		} else if bk == .named_imports {
			elems := t.ctx.list_slice(t.ctx.elements_of(bindings))
			mut kept := []mem.NodeId{cap: elems.len}
			for sp in elems {
				sp_name := t.ctx.name_of(sp)
				if sp_name != mem.nil_node_id && (t.ctx.text_of(sp_name) in used_names) {
					kept << sp
				}
			}
			if kept.len == elems.len && elems.len > 0 {
				new_bindings = bindings
			} else if kept.len > 0 {
				new_bindings = t.f.new_named_imports(t.f.new_node_list(kept))
			}
		}
	}
	if !keep_def && new_bindings == mem.nil_node_id {
		return mem.nil_node_id
	}
	if keep_def == (def_name != mem.nil_node_id) && new_bindings == bindings {
		return stmt
	}
	pm := unsafe { ast.SyntaxKind(u16(t.ctx.get_field_row(clause, &ast.slot_phase_modifier))) }
	final_def := if keep_def { def_name } else { mem.nil_node_id }
	new_clause := t.f.new_import_clause(pm, final_def, new_bindings)
	mod_spec := t.ctx.get_node_field_row(stmt, &ast.slot_module_specifier)
	attrs := t.ctx.get_node_field_row(stmt, &ast.slot_attributes)
	res := t.f.new_import_declaration(t.ctx.modifiers_of(stmt), new_clause, mod_spec, attrs)
	t.ctx.set_original(res, stmt)
	return res
}

fn record_entity_root_name(ctx &EmitContext, node mem.NodeId, mut used map[string]bool) {
	mut cur := node
	for cur != mem.nil_node_id {
		k := ctx.kind(cur)
		if k == .identifier {
			txt := ctx.text_of(cur)
			if txt.len > 0 {
				used[txt] = true
			}
			return
		}
		if k == .qualified_name {
			cur = ctx.get_node_field_row(cur, &ast.slot_left)
			continue
		}
		if k == .property_access_expression {
			cur = ctx.expression_of(cur)
			continue
		}
		break
	}
}

fn collect_all_expr_identifiers(ctx &EmitContext, node mem.NodeId, mut used map[string]bool) {
	if node == mem.nil_node_id {
		return
	}
	k := ctx.kind(node)
	if k == .identifier {
		txt := ctx.text_of(node)
		if txt.len > 0 {
			used[txt] = true
		}
		return
	}
	if k == .property_access_expression {
		collect_all_expr_identifiers(ctx, ctx.expression_of(node), mut used)
		return
	}
	if k == .qualified_name {
		collect_all_expr_identifiers(ctx, ctx.get_node_field_row(node, &ast.slot_left), mut used)
		return
	}
	tree := ctx.tree_for_node(node) or { return }
	raw := raw_node_id(node)
	cls := tree.class(raw)
	mut walk := ast.class_walk[cls]
	if walk == 0 {
		return
	}
	scount := int(ast.class_slots[cls])
	for slot_idx := 0; slot_idx < scount; slot_idx++ {
		val := tree.slot(raw, slot_idx)
		code := u8(walk & 0xf)
		if code == ast.walk_stop || val == 0 {
			walk >>= 4
			continue
		}
		if code == ast.walk_node_list || code == ast.walk_modifier_list
			|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
			for item in ctx.list_slice(mem.NodeListId(val)) {
				collect_all_expr_identifiers(ctx, item, mut used)
			}
		} else {
			collect_all_expr_identifiers(ctx, mem.NodeId(val), mut used)
		}
		walk >>= 4
	}
}

fn collect_dts_referenced_names(ctx &EmitContext, node mem.NodeId, mut used map[string]bool) {
	if node == mem.nil_node_id {
		return
	}
	k := ctx.kind(node)
	match k {
		.type_reference {
			record_entity_root_name(ctx, ctx.get_node_field_row(node, &ast.slot_type_name),
				mut used)
		}
		.type_query {
			record_entity_root_name(ctx, ctx.get_node_field_row(node, &ast.slot_expr_name),
				mut used)
		}
		.expression_with_type_arguments {
			record_entity_root_name(ctx, ctx.expression_of(node), mut used)
		}
		.export_declaration {
			// `export { A, B as C }` without module specifier references local/imported bindings
			mod_spec := ctx.get_node_field_row(node, &ast.slot_module_specifier)
			if mod_spec == mem.nil_node_id {
				clause := ctx.get_node_field_row(node, &ast.slot_export_clause)
				if clause != mem.nil_node_id && ctx.kind(clause) == .named_exports {
					for sp in ctx.list_slice(ctx.elements_of(clause)) {
						prop := ctx.get_node_field_row(sp, &ast.slot_property_name)
						target := if prop != mem.nil_node_id { prop } else { ctx.name_of(sp) }
						if target != mem.nil_node_id {
							txt := ctx.text_of(target)
							if txt.len > 0 {
								used[txt] = true
							}
						}
					}
				}
			}
			return
		}
		.export_assignment {
			collect_all_expr_identifiers(ctx, ctx.expression_of(node), mut used)
			return
		}
		.computed_property_name {
			collect_all_expr_identifiers(ctx, ctx.expression_of(node), mut used)
			return
		}
		.import_equals_declaration {
			mref := ctx.get_node_field_row(node, &ast.slot_module_reference)
			if mref != mem.nil_node_id && ctx.kind(mref) != .external_module_reference {
				record_entity_root_name(ctx, mref, mut used)
			}
			return
		}
		else {}
	}
	tree := ctx.tree_for_node(node) or { return }
	raw := raw_node_id(node)
	cls := tree.class(raw)
	mut walk := ast.class_walk[cls]
	if walk == 0 {
		return
	}
	scount := int(ast.class_slots[cls])
	for slot_idx := 0; slot_idx < scount; slot_idx++ {
		val := tree.slot(raw, slot_idx)
		code := u8(walk & 0xf)
		if code == ast.walk_stop || val == 0 {
			walk >>= 4
			continue
		}
		if code == ast.walk_node_list || code == ast.walk_modifier_list
			|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
			for item in ctx.list_slice(mem.NodeListId(val)) {
				collect_dts_referenced_names(ctx, item, mut used)
			}
		} else {
			collect_dts_referenced_names(ctx, mem.NodeId(val), mut used)
		}
		walk >>= 4
	}
}

fn (mut t DtsTransformer) transform_declaration_statement(node mem.NodeId, in_namespace bool) mem.NodeId {
	if !in_namespace && !t.is_visible_top_level(node) {
		return t.f.new_not_emitted_statement(node)
	}
	if t.is_internal_comment(node) {
		return t.f.new_not_emitted_statement(node)
	}
	k := t.ctx.kind(node)
	match k {
		.interface_declaration {
			mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(node), ast.mf_ambient | ast.mf_decorator)
			res := clone_node_with_new_modifiers(mut t.ctx, node, mods)
			return res
		}
		.type_alias_declaration {
			mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(node), ast.mf_ambient | ast.mf_decorator)
			res := clone_node_with_new_modifiers(mut t.ctx, node, mods)
			return res
		}
		.function_declaration {
			return t.transform_function_dts(node, in_namespace)
		}
		.variable_statement {
			return t.transform_variable_dts(node, in_namespace)
		}
		.class_declaration {
			return t.transform_class_dts(node, in_namespace)
		}
		.enum_declaration {
			mods := t.ensure_declare_modifier(t.ctx.modifiers_of(node), in_namespace)
			return clone_node_with_new_modifiers(mut t.ctx, node, mods)
		}
		.module_declaration {
			return t.transform_module_dts(node, in_namespace)
		}
		else {
			return t.f.new_not_emitted_statement(node)
		}
	}
}

fn (mut t DtsTransformer) transform_function_dts(node mem.NodeId, in_namespace bool) mem.NodeId {
	mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(node), ast.mf_async | ast.mf_decorator)
	final_mods := t.ensure_declare_modifier(mods, in_namespace)
	params := t.transform_parameters_dts(t.ctx.parameters_of(node))
	mut ret_type := t.ctx.type_of(node)
	if ret_type == mem.nil_node_id {
		ret_type = t.resolver.create_return_type_of_signature(mut t.ctx, node, node, nbf_multiline_object_literals)
	}
	res := t.f.new_function_declaration(final_mods, mem.nil_node_id, t.ctx.name_of(node),
		t.ctx.type_parameters_of(node), params, ret_type, mem.nil_node_id)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t DtsTransformer) transform_variable_dts(node mem.NodeId, in_namespace bool) mem.NodeId {
	final_mods := t.ensure_declare_modifier(strip_modifiers(mut t.ctx, t.ctx.modifiers_of(node),
		ast.mf_decorator), in_namespace)
	vlist := t.ctx.get_node_field_row(node, &ast.slot_declaration_list)
	vflags := t.ctx.flags(vlist)
	is_const := (vflags & ast.nf_const) != 0
	decls := t.ctx.list_slice(t.ctx.get_list_field_row(vlist, &ast.slot_declarations))
	mut out_decls := []mem.NodeId{cap: decls.len}
	for d in decls {
		mut tn := t.ctx.type_of(d)
		init := t.ctx.initializer_of(d)
		if tn == mem.nil_node_id {
			if is_const && t.resolver.is_literal_const_declaration(d) {
				tn = t.resolver.create_literal_const_value(mut t.ctx, d)
			} else if init != mem.nil_node_id {
				tn = t.resolver.create_type_of_declaration(mut t.ctx, d, node, nbf_multiline_object_literals)
			} else {
				tn = t.f.new_keyword_type_node(.any_keyword)
			}
		}
		vdecl := t.f.new_variable_declaration(t.ctx.name_of(d), mem.nil_node_id, tn,
			mem.nil_node_id)
		t.ctx.set_original(vdecl, d)
		out_decls << vdecl
	}
	new_vlist := t.f.new_variable_declaration_list(t.f.new_node_list(out_decls), vflags)
	t.ctx.set_original(new_vlist, vlist)
	res := t.f.new_variable_statement(final_mods, new_vlist)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t DtsTransformer) transform_class_dts(node mem.NodeId, in_namespace bool) mem.NodeId {
	mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(node), ast.mf_decorator)
	final_mods := t.ensure_declare_modifier(mods, in_namespace)
	members := t.ctx.list_slice(t.ctx.members_of(node))
	mut out_members := []mem.NodeId{cap: members.len}

	for m in members {
		if t.is_internal_comment(m) {
			continue
		}
		mk := t.ctx.kind(m)
		if mk == .class_static_block_declaration || mk == .semicolon_class_element {
			continue
		}
		m_mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(m), ast.mf_async | ast.mf_decorator | ast.mf_override)
		is_private := (t.ctx.list_modifier_flags(m_mods) & ast.mf_private) != 0

		match mk {
			.constructor {
				// Convert parameter properties into member declarations
				c_params := t.ctx.list_slice(t.ctx.parameters_of(m))
				for cp in c_params {
					cp_mods := t.ctx.modifiers_of(cp)
					cp_flags := t.ctx.list_modifier_flags(cp_mods)
					if (cp_flags & ast.mf_parameter_property_modifier) != 0 {
						prop_mods := strip_modifiers(mut t.ctx, cp_mods, ast.mf_override)
						is_priv_pp := (cp_flags & ast.mf_private) != 0
						prop_t := if is_priv_pp {
							mem.nil_node_id
						} else {
							mut pt := t.ctx.type_of(cp)
							if pt == mem.nil_node_id && t.ctx.initializer_of(cp) != mem.nil_node_id {
								pt = t.resolver.create_type_of_expression(mut t.ctx, t.ctx.initializer_of(cp),
									cp, nbf_none)
							}
							pt
						}
						out_members << t.f.new_property_declaration(prop_mods, t.ctx.name_of(cp),
							t.ctx.get_node_field_row(cp, &ast.slot_question_token), prop_t,
							mem.nil_node_id)
					}
				}
				clean_params := t.transform_parameters_dts(t.ctx.parameters_of(m))
				out_members << t.f.new_constructor_declaration(m_mods, clean_params, mem.nil_node_id)
			}
			.property_declaration {
				if is_private {
					out_members << t.f.new_property_declaration(m_mods, t.ctx.name_of(m),
						mem.nil_node_id, mem.nil_node_id, mem.nil_node_id)
				} else {
					mut pt := t.ctx.type_of(m)
					if pt == mem.nil_node_id {
						if t.ctx.initializer_of(m) != mem.nil_node_id {
							pt = t.resolver.create_type_of_declaration(mut t.ctx, m, node,
								nbf_multiline_object_literals)
						}
					}
					pf := t.ctx.get_node_field_row(m, &ast.slot_postfix_token)
					clean_pf := if t.ctx.kind(pf) == .question_token { pf } else { mem.nil_node_id }
					out_members << t.f.new_property_declaration(m_mods, t.ctx.name_of(m),
						clean_pf, pt, mem.nil_node_id)
				}
			}
			.method_declaration {
				if is_private {
					out_members << t.f.new_method_declaration(m_mods, mem.nil_node_id,
						t.ctx.name_of(m), mem.nil_node_id, mem.nil_node_list_id, mem.empty_node_list_id,
						mem.nil_node_id, mem.nil_node_id)
				} else {
					params := t.transform_parameters_dts(t.ctx.parameters_of(m))
					mut ret := t.ctx.type_of(m)
					if ret == mem.nil_node_id {
						ret = t.resolver.create_return_type_of_signature(mut t.ctx, m, node,
							nbf_multiline_object_literals)
					}
					out_members << t.f.new_method_declaration(m_mods, mem.nil_node_id,
						t.ctx.name_of(m), t.ctx.get_node_field_row(m, &ast.slot_question_token),
						t.ctx.type_parameters_of(m), params, ret, mem.nil_node_id)
				}
			}
			.get_accessor, .set_accessor {
				params := t.transform_parameters_dts(t.ctx.parameters_of(m))
				mut ret := t.ctx.type_of(m)
				if mk == .get_accessor && ret == mem.nil_node_id {
					ret = t.resolver.create_return_type_of_signature(mut t.ctx, m, node,
						nbf_multiline_object_literals)
				}
				out_members << t.f.new_accessor_declaration(mk, m_mods, t.ctx.name_of(m),
					t.ctx.type_parameters_of(m), params, ret, mem.nil_node_id)
			}
			.index_signature {
				out_members << m
			}
			else {}
		}
	}

	res := t.f.new_class_declaration(final_mods, t.ctx.name_of(node), t.ctx.type_parameters_of(node),
		t.ctx.get_list_field_row(node, &ast.slot_heritage_clauses), t.f.new_node_list(out_members))
	t.ctx.set_original(res, node)
	return res
}

fn (mut t DtsTransformer) transform_parameters_dts(list_id mem.NodeListId) mem.NodeListId {
	if list_id <= mem.empty_node_list_id {
		return list_id
	}
	items := t.ctx.list_slice(list_id)
	mut out := []mem.NodeId{cap: items.len}
	for p in items {
		mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(p), ast.mf_typescript_modifier | ast.mf_decorator)
		init := t.ctx.initializer_of(p)
		mut qtok := t.ctx.get_node_field_row(p, &ast.slot_question_token)
		if qtok == mem.nil_node_id && init != mem.nil_node_id {
			qtok = t.f.new_token(.question_token)
		}
		mut tn := t.ctx.type_of(p)
		if tn == mem.nil_node_id && init != mem.nil_node_id {
			tn = t.resolver.create_type_of_expression(mut t.ctx, init, p, nbf_none)
		}
		out << t.f.new_parameter_declaration(mods, t.ctx.get_node_field_row(p, &ast.slot_dot_dot_dot_token),
			t.ctx.name_of(p), qtok, tn, mem.nil_node_id)
	}
	return t.f.new_node_list(out)
}

fn (mut t DtsTransformer) transform_module_dts(node mem.NodeId, in_namespace bool) mem.NodeId {
	final_mods := t.ensure_declare_modifier(t.ctx.modifiers_of(node), in_namespace)
	body := t.ctx.body_of(node)
	if body == mem.nil_node_id {
		return clone_node_with_new_modifiers(mut t.ctx, node, final_mods)
	}
	mut new_body := body
	if t.ctx.kind(body) == .module_declaration {
		new_body = t.transform_module_dts(body, true)
	} else if t.ctx.kind(body) == .module_block {
		stmts := t.ctx.list_slice(t.ctx.statements_of(body))
		mut inner := []mem.NodeId{cap: stmts.len}
		for s in stmts {
			emitted := t.transform_declaration_statement(s, true)
			if emitted != mem.nil_node_id && t.ctx.kind(emitted) != .not_emitted_statement {
				inner << emitted
			}
		}
		new_body = t.f.alloc(.module_block, ast.nb_none, ast.nf_none)
		t.f.set_field_row(new_body, &ast.slot_statements, u32(t.f.new_node_list(inner)))
	}
	res := t.f.alloc(.module_declaration, t.ctx.bits(node), t.ctx.flags(node))
	t.f.set_field_row(res, &ast.slot_modifiers, u32(final_mods))
	t.f.set_field_row(res, &ast.slot_keyword, t.ctx.get_field_row(node, &ast.slot_keyword))
	t.f.set_field_row(res, &ast.slot_name, u32(t.ctx.name_of(node)))
	t.f.set_field_row(res, &ast.slot_body, u32(new_body))
	t.ctx.set_original(res, node)
	return res
}
