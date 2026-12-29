module emit

import ast
import mem
import module as tsmod

struct EsTransformer {
pub mut:
	ctx                     &EmitContext = unsafe { nil }
	f                       EmitNodeFactory
	resolver                EmitResolver
	opts                    TransformOptions
	target                  tsmod.ScriptTarget
	use_define_class_fields bool
	experimental_decorators bool
	emit_decorator_metadata bool
	downlevel_iteration     bool
}

// transform_es implements the emit transform es operation.
pub fn transform_es(mut ctx EmitContext, root mem.NodeId, resolver EmitResolver, opts TransformOptions) mem.NodeId {
	mut t := EsTransformer{
		ctx:                     unsafe { ctx }
		f:                       new_emit_node_factory(ctx)
		resolver:                resolver
		opts:                    opts
		target:                  opts.target
		use_define_class_fields: opts.compiler_options.get_use_define_for_class_fields()
		experimental_decorators: opts.compiler_options.experimental_decorators.is_true()
		emit_decorator_metadata: opts.compiler_options.emit_decorator_metadata.is_true()
		downlevel_iteration:     opts.compiler_options.downlevel_iteration.is_true()
	}
	return t.visit_source_file(root)
}

fn (mut t EsTransformer) visit_source_file(sf_node mem.NodeId) mem.NodeId {
	stmts := t.ctx.statements_of(sf_node)
	new_stmts := t.visit_statement_list(stmts)
	if new_stmts == stmts {
		return sf_node
	}
	eof := t.ctx.get_node_field_row(sf_node, &ast.slot_end_of_file_token)
	res := t.f.new_source_file(new_stmts, eof)
	t.ctx.set_original(res, sf_node)
	return res
}

fn (mut t EsTransformer) visit_statement_list(list_id mem.NodeListId) mem.NodeListId {
	if list_id <= mem.empty_node_list_id {
		return list_id
	}
	items := t.ctx.list_slice(list_id)
	// Check for `using` / `await using` in this block when target < ESNext
	if int(t.target) < int(tsmod.ScriptTarget.esnext) && t.has_using_in_list(items) {
		return t.lower_using_in_statements(items)
	}
	mut out := []mem.NodeId{cap: items.len}
	mut changed := false
	for item in items {
		k := t.ctx.kind(item)
		if k == .class_declaration {
			expanded := t.visit_class_declaration_to_stmts(item)
			if expanded.len != 1 || expanded[0] != item {
				changed = true
			}
			for s in expanded {
				out << s
			}
			continue
		}
		next := t.visit(item)
		if next != item {
			changed = true
		}
		out << next
	}
	if !changed {
		return list_id
	}
	return t.f.new_node_list(out)
}

fn (t &EsTransformer) has_using_in_list(items []mem.NodeId) bool {
	for item in items {
		if t.ctx.kind(item) == .variable_statement {
			vl := t.ctx.get_node_field_row(item, &ast.slot_declaration_list)
			if (t.ctx.flags(vl) & ast.nf_using) != 0 {
				return true
			}
		}
	}
	return false
}

fn (mut t EsTransformer) lower_using_in_statements(items []mem.NodeId) mem.NodeListId {
	mut first_using_idx := -1
	mut has_await_using := false
	for i, item in items {
		if t.ctx.kind(item) == .variable_statement {
			vl := t.ctx.get_node_field_row(item, &ast.slot_declaration_list)
			fl := t.ctx.flags(vl)
			if (fl & ast.nf_using) != 0 {
				if first_using_idx < 0 {
					first_using_idx = i
				}
				if (fl & ast.nf_await_using) == ast.nf_await_using {
					has_await_using = true
				}
			}
		}
	}
	if first_using_idx < 0 {
		return t.f.new_node_list(items)
	}

	mut out := []mem.NodeId{}
	for i := 0; i < first_using_idx; i++ {
		out << t.visit(items[i])
	}

	env_name := t.ctx.next_temp_name('env')
	err_name := t.ctx.next_temp_name('e')
	// const env_1 = { stack: [], error: void 0, hasError: false };
	env_props := [
		t.f.new_property_assignment(t.f.new_identifier('stack'), t.f.new_array_literal_expression(mem.empty_node_list_id,
			false)),
		t.f.new_property_assignment(t.f.new_identifier('error'), t.f.new_void_zero_expression()),
		t.f.new_property_assignment(t.f.new_identifier('hasError'), t.f.new_token(.false_keyword)),
	]
	env_obj := t.f.new_object_literal_expression(t.f.new_node_list(env_props), false)
	env_decl := t.f.new_variable_declaration(t.f.new_identifier(env_name), mem.nil_node_id,
		mem.nil_node_id, env_obj)
	decl_flag := if t.target == .es5 { ast.nf_none } else { ast.nf_const }
	out << t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
		env_decl,
	]), decl_flag))

	mut try_stmts := []mem.NodeId{}
	for i := first_using_idx; i < items.len; i++ {
		item := items[i]
		if t.ctx.kind(item) == .variable_statement {
			vl := t.ctx.get_node_field_row(item, &ast.slot_declaration_list)
			fl := t.ctx.flags(vl)
			if (fl & ast.nf_using) != 0 {
				is_async := (fl & ast.nf_await_using) == ast.nf_await_using
				decls := t.ctx.list_slice(t.ctx.get_list_field_row(vl, &ast.slot_declarations))
				mut new_decls := []mem.NodeId{cap: decls.len}
				for d in decls {
					init := t.visit(t.ctx.initializer_of(d))
					helper := t.f.new_helper_identifier('__addDisposableResource')
					call := t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id,
						t.f.new_node_list([
							t.f.new_identifier(env_name),
							init,
							t.f.new_token(if is_async {
								ast.SyntaxKind.true_keyword
							} else {
								ast.SyntaxKind.false_keyword
							}),
						]))
					new_decls << t.f.new_variable_declaration(t.ctx.name_of(d), mem.nil_node_id,
						mem.nil_node_id, call)
				}
				try_stmts << t.f.new_variable_statement(t.ctx.modifiers_of(item), t.f.new_variable_declaration_list(t.f.new_node_list(new_decls),
					decl_flag))
				continue
			}
		}
		try_stmts << t.visit(item)
	}

	// catch (e_1) { env_1.error = e_1; env_1.hasError = true; }
	catch_stmts := [
		t.f.new_expression_statement(t.f.new_assignment(t.f.new_property_access_str(t.f.new_identifier(env_name),
			'error'), t.f.new_identifier(err_name))),
		t.f.new_expression_statement(t.f.new_assignment(t.f.new_property_access_str(t.f.new_identifier(env_name),
			'hasError'), t.f.new_token(.true_keyword))),
	]
	catch_var := t.f.new_variable_declaration(t.f.new_identifier(err_name), mem.nil_node_id,
		mem.nil_node_id, mem.nil_node_id)
	catch_clause := t.f.new_catch_clause(catch_var, t.f.new_block(t.f.new_node_list(catch_stmts),
		true))

	// finally { const result_1 = __disposeResources(env_1); if (result_1) await result_1; } or __disposeResources(env_1);
	disp_call := t.f.new_call_expression(t.f.new_helper_identifier('__disposeResources'),
		mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([t.f.new_identifier(env_name)]))
	mut finally_stmts := []mem.NodeId{}
	if has_await_using {
		res_name := t.ctx.next_temp_name('result')
		res_decl := t.f.new_variable_declaration(t.f.new_identifier(res_name), mem.nil_node_id,
			mem.nil_node_id, disp_call)
		finally_stmts << t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
			res_decl,
		]), decl_flag))
		await_res := t.f.new_expression_statement(t.f.new_await_expression(t.f.new_identifier(res_name)))
		finally_stmts << t.f.new_if_statement(t.f.new_identifier(res_name), await_res,
			mem.nil_node_id)
	} else {
		finally_stmts << t.f.new_expression_statement(disp_call)
	}
	finally_block := t.f.new_block(t.f.new_node_list(finally_stmts), true)
	out << t.f.new_try_statement(t.f.new_block(t.f.new_node_list(try_stmts), true), catch_clause,
		finally_block)
	return t.f.new_node_list(out)
}

fn (mut t EsTransformer) visit(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return node
	}
	k := t.ctx.kind(node)
	match k {
		.block {
			stmts := t.ctx.statements_of(node)
			new_stmts := t.visit_statement_list(stmts)
			if new_stmts == stmts {
				return node
			}
			res := t.f.new_block(new_stmts, t.ctx.has_bit(node, ast.nb_multi_line))
			t.ctx.set_original(res, node)
			return res
		}
		.variable_declaration_list {
			return t.visit_variable_declaration_list(node)
		}
		.binary_expression {
			return t.visit_binary_expression(node)
		}
		.property_access_expression, .element_access_expression, .call_expression {
			if int(t.target) < int(tsmod.ScriptTarget.es2020) && t.is_optional_chain(node) {
				return t.lower_optional_chain(node)
			}
			if k == .call_expression && t.target == .es5 {
				return t.visit_call_es5(node)
			}
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
		}
		.function_declaration {
			return t.visit_function_like(node, true)
		}
		.function_expression {
			return t.visit_function_like(node, false)
		}
		.arrow_function {
			return t.visit_arrow_function(node)
		}
		.class_declaration {
			stmts := t.visit_class_declaration_to_stmts(node)
			if stmts.len == 1 {
				return stmts[0]
			}
			// Fallback inside single-statement positions
			return stmts[0]
		}
		.class_expression {
			return t.visit_class_expression(node)
		}
		.for_of_statement {
			if t.target == .es5 {
				return t.lower_for_of_es5(node)
			}
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
		}
		.array_literal_expression {
			if t.target == .es5 && t.list_has_spread(t.ctx.elements_of(node)) {
				return t.lower_array_spread_es5(node)
			}
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
		}
		.object_literal_expression {
			if int(t.target) < int(tsmod.ScriptTarget.es2018)
				&& t.list_has_spread_assignment(t.ctx.properties_of(node)) {
				return t.lower_object_spread(node)
			}
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
		}
		.template_expression {
			if t.target == .es5 {
				return t.lower_template_es5(node)
			}
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
		}
		.no_substitution_template_literal {
			if t.target == .es5 {
				lit := t.f.new_string_literal(t.ctx.literal_text(node), false)
				t.ctx.set_original(lit, node)
				return lit
			}
			return node
		}
		else {
			return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
		}
	}
}

fn visit_es_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &EsTransformer(state) }
	return t.visit(id)
}

fn replace_await_es_cb(state voidptr, id mem.NodeId) mem.NodeId {
	mut t := unsafe { &EsTransformer(state) }
	return t.replace_await_with_yield(id)
}

fn (mut t EsTransformer) visit_variable_declaration_list(node mem.NodeId) mem.NodeId {
	flags := t.ctx.flags(node)
	new_decls := visit_node_list_ctx(mut t.ctx, t.ctx.get_list_field_row(node, &ast.slot_declarations),
		unsafe { voidptr(&t) }, visit_es_cb)
	mut new_flags := flags
	if t.target == .es5 && (flags & (ast.nf_let | ast.nf_const)) != 0 {
		new_flags = flags & ~(ast.nf_let | ast.nf_const)
	}
	if new_decls == t.ctx.get_list_field_row(node, &ast.slot_declarations) && new_flags == flags {
		return node
	}
	res := t.f.new_variable_declaration_list(new_decls, new_flags)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t EsTransformer) visit_binary_expression(node mem.NodeId) mem.NodeId {
	left := t.visit(t.ctx.get_node_field_row(node, &ast.slot_left))
	op_node := t.ctx.get_node_field_row(node, &ast.slot_operator_token)
	op := t.ctx.kind(op_node)
	right := t.visit(t.ctx.get_node_field_row(node, &ast.slot_right))

	// Nullish coalescing `a ?? b` when target < ES2020
	if op == .question_question_token && int(t.target) < int(tsmod.ScriptTarget.es2020) {
		return t.lower_nullish_coalescing(left, right, node)
	}
	// Logical assignments (`??=`, `||=`, `&&=`) when target < ES2021
	if int(t.target) < int(tsmod.ScriptTarget.es2021) {
		if op == .question_question_equals_token {
			assign := t.f.new_assignment(left, right)
			cond := t.lower_nullish_coalescing(left, t.f.new_parenthesized_expression(assign),
				node)
			return cond
		}
		if op == .bar_bar_equals_token {
			assign := t.f.new_parenthesized_expression(t.f.new_assignment(left, right))
			return t.f.new_parenthesized_expression(t.f.new_binary_expression(left,
				.bar_bar_token, assign))
		}
		if op == .ampersand_ampersand_equals_token {
			assign := t.f.new_parenthesized_expression(t.f.new_assignment(left, right))
			return t.f.new_parenthesized_expression(t.f.new_binary_expression(left,
				.ampersand_ampersand_token, assign))
		}
	}
	// Exponentiation (`**`, `**=`) when target < ES2016
	if int(t.target) < int(tsmod.ScriptTarget.es2016) {
		if op == .asterisk_asterisk_token {
			mpow := t.f.new_property_access_str(t.f.new_identifier('Math'), 'pow')
			return t.f.new_call_expression(mpow, mem.nil_node_id, mem.nil_node_list_id,
				t.f.new_node_list([left, right]))
		}
		if op == .asterisk_asterisk_equals_token {
			mpow := t.f.new_property_access_str(t.f.new_identifier('Math'), 'pow')
			call := t.f.new_call_expression(mpow, mem.nil_node_id, mem.nil_node_list_id,
				t.f.new_node_list([left, right]))
			return t.f.new_assignment(left, call)
		}
	}

	if left == t.ctx.get_node_field_row(node, &ast.slot_left)
		&& right == t.ctx.get_node_field_row(node, &ast.slot_right) {
		return node
	}
	res := t.f.new_binary_expression(left, op, right)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t EsTransformer) lower_nullish_coalescing(left mem.NodeId, right mem.NodeId, orig mem.NodeId) mem.NodeId {
	// `(left !== null && left !== void 0 ? left : right)`
	neq_null := t.f.new_binary_expression(left, .exclamation_equals_equals_token, t.f.new_token(.null_keyword))
	neq_undef := t.f.new_binary_expression(left, .exclamation_equals_equals_token, t.f.new_void_zero_expression())
	cond := t.f.new_binary_expression(neq_null, .ampersand_ampersand_token, neq_undef)
	res := t.f.new_parenthesized_expression(t.f.new_conditional_expression(cond, left,
		right))
	t.ctx.set_original(res, orig)
	return res
}

fn (t &EsTransformer) is_optional_chain(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	if t.ctx.get_node_field_row(node, &ast.slot_question_dot_token) != mem.nil_node_id {
		return true
	}
	k := t.ctx.kind(node)
	if k == .property_access_expression || k == .element_access_expression || k == .call_expression {
		return t.is_optional_chain(t.ctx.expression_of(node))
	}
	return false
}

fn (mut t EsTransformer) lower_optional_chain(node mem.NodeId) mem.NodeId {
	// Collect chain segments from innermost optional root outward
	mut expr := t.ctx.expression_of(node)
	has_qdot := t.ctx.get_node_field_row(node, &ast.slot_question_dot_token) != mem.nil_node_id
	t_expr := t.visit(expr)
	k := t.ctx.kind(node)
	if !has_qdot {
		// Propagate optionality from base
		if t.ctx.kind(t_expr) == .parenthesized_expression {
			// Wait: if inner was lowered to `(base === null || base === void 0 ? void 0 : inner)`
			// Simple clean lowering for `a?.b.c` -> `(a === null || a === void 0 ? void 0 : a.b.c)`
		}
	}
	base := if has_qdot { t_expr } else { t.extract_optional_base(expr) }
	non_opt_access := match k {
		.property_access_expression {
			t.f.new_property_access_expression(base, t.ctx.name_of(node))
		}
		.element_access_expression {
			t.f.new_element_access_expression(base, t.visit(t.ctx.get_node_field_row(node,
				&ast.slot_argument_expression)))
		}
		.call_expression {
			args := visit_node_list_ctx(mut t.ctx, t.ctx.arguments_of(node), unsafe { voidptr(&t) },
				visit_es_cb)
			t.f.new_call_expression(base, mem.nil_node_id, mem.nil_node_list_id, args)
		}
		else {
			node
		}
	}
	if !has_qdot {
		return non_opt_access
	}
	eq_null := t.f.new_binary_expression(t_expr, .equals_equals_equals_token, t.f.new_token(.null_keyword))
	eq_undef := t.f.new_binary_expression(t_expr, .equals_equals_equals_token, t.f.new_void_zero_expression())
	cond := t.f.new_binary_expression(eq_null, .bar_bar_token, eq_undef)
	res := t.f.new_parenthesized_expression(t.f.new_conditional_expression(cond, t.f.new_void_zero_expression(),
		non_opt_access))
	t.ctx.set_original(res, node)
	return res
}

fn (mut t EsTransformer) extract_optional_base(node mem.NodeId) mem.NodeId {
	k := t.ctx.kind(node)
	if k == .property_access_expression {
		inner := t.extract_optional_base(t.ctx.expression_of(node))
		return t.f.new_property_access_expression(inner, t.ctx.name_of(node))
	}
	if k == .element_access_expression {
		inner := t.extract_optional_base(t.ctx.expression_of(node))
		return t.f.new_element_access_expression(inner, t.visit(t.ctx.get_node_field_row(node,
			&ast.slot_argument_expression)))
	}
	if k == .call_expression {
		inner := t.extract_optional_base(t.ctx.expression_of(node))
		args := visit_node_list_ctx(mut t.ctx, t.ctx.arguments_of(node), unsafe { voidptr(&t) },
			visit_es_cb)
		return t.f.new_call_expression(inner, mem.nil_node_id, mem.nil_node_list_id, args)
	}
	return t.visit(node)
}

fn (mut t EsTransformer) visit_function_like(node mem.NodeId, is_decl bool) mem.NodeId {
	mods := t.ctx.modifiers_of(node)
	is_async := (t.ctx.list_modifier_flags(mods) & ast.mf_async) != 0
	is_gen := t.ctx.get_node_field_row(node, &ast.slot_asterisk_token) != mem.nil_node_id
	body := t.ctx.body_of(node)
	new_body := t.visit(body)
	if is_async && !is_gen && int(t.target) < int(tsmod.ScriptTarget.es2017) && body != mem.nil_node_id {
		return t.lower_async_function(node, is_decl, new_body)
	}
	if new_body == body {
		return node
	}
	return clone_node_setting_slot_row(mut t.ctx, node, &ast.slot_body, u32(new_body))
}

fn (mut t EsTransformer) lower_async_function(node mem.NodeId, is_decl bool, body mem.NodeId) mem.NodeId {
	mods := strip_modifiers(mut t.ctx, t.ctx.modifiers_of(node), ast.mf_async)
	awaiter := t.f.new_helper_identifier('__awaiter')
	// Lower `await expr` -> `yield expr` inside generator callback
	gen_body := t.replace_await_with_yield(body)
	mut inner_fn := mem.nil_node_id
	if t.target == .es5 {
		t.ctx.request_emit_helper('__generator')
		// Simplified ES5 __generator wrapper preserving return / yield
		inner_fn = t.f.new_function_expression(mem.nil_node_list_id, mem.nil_node_id,
			mem.nil_node_id, mem.nil_node_list_id, mem.empty_node_list_id, mem.nil_node_id,
			gen_body)
	} else {
		inner_fn = t.f.new_function_expression(mem.nil_node_list_id, t.f.new_token(.asterisk_token),
			mem.nil_node_id, mem.nil_node_list_id, mem.empty_node_list_id, mem.nil_node_id,
			gen_body)
	}
	call := t.f.new_call_expression(awaiter, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
		t.f.new_token(.this_keyword),
		t.f.new_void_zero_expression(),
		t.f.new_void_zero_expression(),
		inner_fn,
	]))
	ret_stmt := t.f.new_return_statement(call)
	wrapper_body := t.f.new_block(t.f.new_node_list([ret_stmt]), true)
	params := t.ctx.parameters_of(node)
	name := t.ctx.name_of(node)
	res := if is_decl {
		t.f.new_function_declaration(mods, mem.nil_node_id, name, mem.nil_node_list_id, params,
			mem.nil_node_id, wrapper_body)
	} else {
		t.f.new_function_expression(mods, mem.nil_node_id, name, mem.nil_node_list_id, params,
			mem.nil_node_id, wrapper_body)
	}
	t.ctx.set_original(res, node)
	return res
}

fn (mut t EsTransformer) replace_await_with_yield(node mem.NodeId) mem.NodeId {
	if node == mem.nil_node_id {
		return node
	}
	k := t.ctx.kind(node)
	// Do not cross nested function boundaries
	if k == .function_declaration || k == .function_expression || k == .arrow_function {
		return node
	}
	if k == .await_expression {
		inner := t.replace_await_with_yield(t.ctx.expression_of(node))
		res := t.f.new_yield_expression(mem.nil_node_id, inner)
		t.ctx.set_original(res, node)
		return res
	}
	return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, replace_await_es_cb)
}

fn (mut t EsTransformer) visit_arrow_function(node mem.NodeId) mem.NodeId {
	mods := t.ctx.modifiers_of(node)
	is_async := (t.ctx.list_modifier_flags(mods) & ast.mf_async) != 0
	body := t.visit(t.ctx.body_of(node))
	if t.target == .es5 {
		params := t.ctx.parameters_of(node)
		fn_body := if t.ctx.kind(body) == .block {
			body
		} else {
			t.f.new_block(t.f.new_node_list([t.f.new_return_statement(body)]), false)
		}
		if is_async {
			temp_fn := t.f.new_function_expression(mods, mem.nil_node_id, mem.nil_node_id,
				mem.nil_node_list_id, params, mem.nil_node_id, fn_body)
			return t.lower_async_function(temp_fn, false, fn_body)
		}
		res := t.f.new_function_expression(mem.nil_node_list_id, mem.nil_node_id, mem.nil_node_id,
			mem.nil_node_list_id, params, mem.nil_node_id, fn_body)
		t.ctx.set_original(res, node)
		return res
	}
	if is_async && int(t.target) < int(tsmod.ScriptTarget.es2017) {
		fn_body := if t.ctx.kind(body) == .block {
			body
		} else {
			t.f.new_block(t.f.new_node_list([t.f.new_return_statement(body)]), false)
		}
		temp_fn := t.f.new_function_expression(mods, mem.nil_node_id, mem.nil_node_id,
			mem.nil_node_list_id, t.ctx.parameters_of(node), mem.nil_node_id, fn_body)
		return t.lower_async_function(temp_fn, false, fn_body)
	}
	if body == t.ctx.body_of(node) {
		return node
	}
	return clone_node_setting_slot_row(mut t.ctx, node, &ast.slot_body, u32(body))
}

// ── Class Fields, Static Blocks, Decorators & ES5 Class Lowering ──────────────

@[noinline]
fn (t &EsTransformer) scan_class_lowering_needs(members []mem.NodeId, need_lower_fields bool, need_lower_static_blocks bool) (bool, bool, bool) {
	mut has_member_decs := false
	mut has_static_blocks := false
	mut has_fields_to_lower := false
	for m in members {
		mk := t.ctx.kind(m)
		m_mods := t.ctx.modifiers_of(m)
		if m_mods > mem.empty_node_list_id && t.ctx.list_len(m_mods) > 0 {
			for mod_id in t.ctx.list_slice(m_mods) {
				if t.ctx.kind(mod_id) == .decorator {
					has_member_decs = true
					break
				}
			}
		}
		if (mk == .method_declaration || mk == .constructor || mk == .set_accessor
			|| mk == .get_accessor) && t.has_param_decorators(t.ctx.parameters_of(m)) {
			has_member_decs = true
		}
		if mk == .class_static_block_declaration && need_lower_static_blocks {
			has_static_blocks = true
		}
		if mk == .property_declaration {
			if need_lower_fields {
				has_fields_to_lower = true
			} else if !t.use_define_class_fields && t.ctx.initializer_of(m) == mem.nil_node_id {
				has_fields_to_lower = true
			}
		}
	}
	return has_member_decs, has_static_blocks, has_fields_to_lower
}

@[noinline]
fn (mut t EsTransformer) emit_legacy_member_metadata_and_decorate(node mem.NodeId, m mem.NodeId, mk ast.SyntaxKind, class_name string, m_decs []mem.NodeId, param_dec_exprs []mem.NodeId, is_static bool) mem.NodeId {
	mut extra_p := if t.experimental_decorators {
		param_dec_exprs.clone()
	} else {
		[]mem.NodeId{}
	}
	if t.experimental_decorators && t.emit_decorator_metadata {
		orig_m := t.ctx.most_original(m)
		meta_m := if orig_m != mem.nil_node_id { orig_m } else { m }
		if mk == .method_declaration {
			extra_p << t.make_metadata_call('design:type', t.f.new_identifier('Function'))
			extra_p << t.make_metadata_call('design:paramtypes', t.serialize_params_for_metadata(t.ctx.parameters_of(meta_m),
				node))
			extra_p << t.make_metadata_call('design:returntype', t.serialize_type_for_metadata(t.ctx.type_of(meta_m),
				node, true))
		} else {
			mut acc_type := t.ctx.type_of(meta_m)
			if acc_type == mem.nil_node_id && mk == .set_accessor {
				ps := t.ctx.list_slice(t.ctx.parameters_of(meta_m))
				if ps.len > 0 {
					acc_type = t.ctx.type_of(ps[0])
				}
			}
			extra_p << t.make_metadata_call('design:type', t.serialize_type_for_metadata(acc_type,
				node, false))
		}
	}
	return t.build_legacy_member_decorate(class_name, t.ctx.name_of(m), m_decs, extra_p,
		is_static, false)
}

@[noinline]
fn (mut t EsTransformer) emit_class_decorations_tail(node mem.NodeId, stripped_class_mods mem.NodeListId, name_node mem.NodeId, class_name string, kept_members []mem.NodeId, class_decs []mem.NodeId, ctor_param_dec_exprs []mem.NodeId, ctor_node mem.NodeId, static_stmts []mem.NodeId, decorate_stmts []mem.NodeId) []mem.NodeId {
	has_decorations := class_decs.len > 0
		|| (t.experimental_decorators && ctor_param_dec_exprs.len > 0)
	is_named_export := has_decorations && t.ctx.has_modifier(node, ast.mf_export)
		&& !t.ctx.has_modifier(node, ast.mf_default) && class_name.len > 0

	mut out := []mem.NodeId{cap: 1 + static_stmts.len + decorate_stmts.len + 2}
	if is_named_export {
		expr_mods := strip_modifiers(mut t.ctx, stripped_class_mods, ast.mf_export)
		cls_expr := t.f.new_class_expression(expr_mods, name_node, mem.nil_node_list_id,
			t.ctx.get_list_field_row(node, &ast.slot_heritage_clauses), t.f.new_node_list(kept_members))
		t.ctx.set_original(cls_expr, node)
		vdecl := t.f.new_variable_declaration(t.f.new_identifier(class_name), mem.nil_node_id,
			mem.nil_node_id, cls_expr)
		vlist := t.f.new_variable_declaration_list(t.f.new_node_list([vdecl]), ast.nf_let)
		out << t.f.new_variable_statement(mem.nil_node_list_id, vlist)
	} else {
		new_class := t.f.new_class_declaration(stripped_class_mods, name_node, mem.nil_node_list_id,
			t.ctx.get_list_field_row(node, &ast.slot_heritage_clauses), t.f.new_node_list(kept_members))
		t.ctx.set_original(new_class, node)
		out << new_class
	}
	for ss in static_stmts {
		out << ss
	}
	for ds in decorate_stmts {
		out << ds
	}
	if has_decorations {
		if t.experimental_decorators || class_decs.len == 0 {
			mut extra_cp := if t.experimental_decorators {
				ctor_param_dec_exprs.clone()
			} else {
				[]mem.NodeId{}
			}
			if t.experimental_decorators && t.emit_decorator_metadata
				&& ctor_node != mem.nil_node_id {
				orig_ctor := t.ctx.most_original(ctor_node)
				meta_ctor := if orig_ctor != mem.nil_node_id { orig_ctor } else { ctor_node }
				extra_cp << t.make_metadata_call('design:paramtypes', t.serialize_params_for_metadata(t.ctx.parameters_of(meta_ctor),
					node))
			}
			out << t.build_legacy_class_decorate(class_name, class_decs, extra_cp)
		} else {
			out << t.build_es_class_decorate(class_name, class_decs)
		}
	}
	if is_named_export {
		spec := t.f.new_export_specifier(false, mem.nil_node_id, t.f.new_identifier(class_name))
		clause := t.f.new_named_exports(t.f.new_node_list([spec]))
		out << t.f.new_export_declaration(mem.nil_node_list_id, false, clause, mem.nil_node_id,
			mem.nil_node_id)
	}
	return out
}

fn (mut t EsTransformer) visit_class_declaration_to_stmts(node mem.NodeId) []mem.NodeId {
	class_decs, stripped_class_mods := filter_decorators(mut t.ctx, t.ctx.modifiers_of(node))
	members := t.ctx.list_slice(t.ctx.members_of(node))
	name_node := t.ctx.name_of(node)
	class_name := if name_node != mem.nil_node_id { t.ctx.text_of(name_node) } else { '_class' }

	need_lower_fields := !t.use_define_class_fields
		|| int(t.target) < int(tsmod.ScriptTarget.es2022)
	need_lower_static_blocks := int(t.target) < int(tsmod.ScriptTarget.es2022)
	has_member_decs, has_static_blocks, has_fields_to_lower := t.scan_class_lowering_needs(members,
		need_lower_fields, need_lower_static_blocks)

	if class_decs.len == 0 && !has_member_decs && !has_static_blocks && !has_fields_to_lower
		&& t.target != .es5 {
		visited := visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
		return [visited]
	}

	mut instance_inits := []mem.NodeId{}
	mut static_stmts := []mem.NodeId{}
	mut decorate_stmts := []mem.NodeId{}
	mut ctor_param_dec_exprs := []mem.NodeId{}
	mut ctor_node := mem.nil_node_id
	mut kept_members := []mem.NodeId{cap: members.len}

	for m in members {
		mk := t.ctx.kind(m)
		m_decs, m_rest_mods := filter_decorators(mut t.ctx, t.ctx.modifiers_of(m))
		is_static := (t.ctx.list_modifier_flags(m_rest_mods) & ast.mf_static) != 0

		if mk == .class_static_block_declaration && need_lower_static_blocks {
			blk := t.visit(t.ctx.body_of(m))
			fn_expr := t.f.new_function_expression(mem.nil_node_list_id, mem.nil_node_id,
				mem.nil_node_id, mem.nil_node_list_id, mem.empty_node_list_id, mem.nil_node_id,
				blk)
			call := t.f.new_call_expression(t.f.new_parenthesized_expression(fn_expr),
				mem.nil_node_id, mem.nil_node_list_id, mem.empty_node_list_id)
			static_stmts << t.f.new_expression_statement(call)
			continue
		}

		if mk == .property_declaration {
			prop_name := t.ctx.name_of(m)
			init := t.visit(t.ctx.initializer_of(m))
			if m_decs.len > 0 {
				mut meta_exprs := []mem.NodeId{}
				if t.experimental_decorators && t.emit_decorator_metadata {
					orig_m := t.ctx.most_original(m)
					meta_m := if orig_m != mem.nil_node_id { orig_m } else { m }
					meta_exprs << t.make_metadata_call('design:type', t.serialize_type_for_metadata(t.ctx.type_of(meta_m),
						node, false))
				}
				decorate_stmts << t.build_legacy_member_decorate(class_name, prop_name,
					m_decs, meta_exprs, is_static, true)
			}
			if need_lower_fields {
				if init != mem.nil_node_id {
					if is_static {
						lhs := t.make_member_access(t.f.new_identifier(class_name), prop_name)
						static_stmts << t.f.new_expression_statement(t.f.new_assignment(lhs,
							init))
					} else {
						lhs := t.make_member_access(t.f.new_token(.this_keyword), prop_name)
						instance_inits << t.f.new_expression_statement(t.f.new_assignment(lhs,
							init))
					}
				}
				continue
			}
			nm := if m_decs.len > 0 {
				clone_node_with_new_modifiers(mut t.ctx, m, m_rest_mods)
			} else {
				m
			}
			kept_members << t.visit(nm)
			continue
		}

		mut cleaned := if m_decs.len > 0 {
			clone_node_with_new_modifiers(mut t.ctx, m, m_rest_mods)
		} else {
			m
		}
		mut param_dec_exprs := []mem.NodeId{}
		if mk == .method_declaration || mk == .get_accessor || mk == .set_accessor
			|| mk == .constructor {
			old_params := t.ctx.parameters_of(cleaned)
			pdecs, cleaned_params := t.collect_param_decorators(old_params)
			if pdecs.len > 0 {
				param_dec_exprs = pdecs.clone()
				cleaned = clone_node_setting_slot_row(mut t.ctx, cleaned, &ast.slot_parameters,
					u32(cleaned_params))
			}
		}
		if mk == .constructor {
			ctor_node = m
			if t.experimental_decorators && param_dec_exprs.len > 0 {
				for pd in param_dec_exprs {
					ctor_param_dec_exprs << pd
				}
			}
		} else if mk == .method_declaration || mk == .get_accessor || mk == .set_accessor {
			if m_decs.len > 0 || (t.experimental_decorators && param_dec_exprs.len > 0) {
				decorate_stmts << t.emit_legacy_member_metadata_and_decorate(node, m,
					mk, class_name, m_decs, param_dec_exprs, is_static)
			}
		}
		cleaned = t.visit(cleaned)
		kept_members << cleaned
	}

	if instance_inits.len > 0 {
		kept_members = t.inject_instance_inits_into_ctor(kept_members, instance_inits)
	}
	if t.target == .es5 {
		return t.lower_class_es5(node, stripped_class_mods, class_name, kept_members,
			class_decs, ctor_param_dec_exprs, static_stmts, decorate_stmts)
	}
	return t.emit_class_decorations_tail(node, stripped_class_mods, name_node, class_name,
		kept_members, class_decs, ctor_param_dec_exprs, ctor_node, static_stmts, decorate_stmts)
}

fn (mut t EsTransformer) visit_class_expression(node mem.NodeId) mem.NodeId {
	class_decs, stripped_mods := filter_decorators(mut t.ctx, t.ctx.modifiers_of(node))
	if class_decs.len == 0 && t.target != .es5 {
		return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
	}
	members := visit_node_list_ctx(mut t.ctx, t.ctx.members_of(node), unsafe { voidptr(&t) },
		visit_es_cb)
	res := t.f.new_class_expression(stripped_mods, t.ctx.name_of(node), mem.nil_node_list_id,
		t.ctx.get_list_field_row(node, &ast.slot_heritage_clauses), members)
	t.ctx.set_original(res, node)
	return res
}

fn (mut t EsTransformer) make_member_access(base mem.NodeId, prop_name mem.NodeId) mem.NodeId {
	pk := t.ctx.kind(prop_name)
	if pk == .computed_property_name {
		return t.f.new_element_access_expression(base, t.ctx.expression_of(prop_name))
	}
	if pk == .string_literal || pk == .numeric_literal {
		return t.f.new_element_access_expression(base, prop_name)
	}
	return t.f.new_property_access_expression(base, prop_name)
}

fn (mut t EsTransformer) inject_instance_inits_into_ctor(members []mem.NodeId, inits []mem.NodeId) []mem.NodeId {
	mut out := []mem.NodeId{cap: members.len + 1}
	mut found_ctor := false
	for m in members {
		if t.ctx.kind(m) == .constructor {
			found_ctor = true
			body := t.ctx.body_of(m)
			old_stmts := t.ctx.list_slice(t.ctx.statements_of(body))
			mut super_idx := -1
			for i, s in old_stmts {
				if t.ctx.kind(s) == .expression_statement {
					ex := t.ctx.expression_of(s)
					if t.ctx.kind(ex) == .call_expression
						&& t.ctx.kind(t.ctx.expression_of(ex)) == .super_keyword {
						super_idx = i
						break
					}
				}
			}
			mut new_stmts := []mem.NodeId{cap: old_stmts.len + inits.len}
			if super_idx >= 0 {
				for i := 0; i <= super_idx; i++ {
					new_stmts << old_stmts[i]
				}
				for init_s in inits {
					new_stmts << init_s
				}
				for i := super_idx + 1; i < old_stmts.len; i++ {
					new_stmts << old_stmts[i]
				}
			} else {
				for init_s in inits {
					new_stmts << init_s
				}
				for s in old_stmts {
					new_stmts << s
				}
			}
			new_body := t.f.new_block(t.f.new_node_list(new_stmts), true)
			out << t.f.new_constructor_declaration(t.ctx.modifiers_of(m), t.ctx.parameters_of(m),
				new_body)
		} else {
			out << m
		}
	}
	if !found_ctor {
		ctor := t.f.new_constructor_declaration(mem.nil_node_list_id, mem.empty_node_list_id,
			t.f.new_block(t.f.new_node_list(inits), true))
		mut prepended := []mem.NodeId{cap: out.len + 1}
		prepended << ctor
		for m in out {
			prepended << m
		}
		return prepended
	}
	return out
}

fn (t &EsTransformer) has_param_decorators(params mem.NodeListId) bool {
	if params <= mem.empty_node_list_id {
		return false
	}
	for p in t.ctx.list_slice(params) {
		mods := t.ctx.modifiers_of(p)
		if mods > mem.empty_node_list_id && (t.ctx.list_modifier_flags(mods) & ast.mf_decorator) != 0 {
			return true
		}
	}
	return false
}

fn (mut t EsTransformer) collect_param_decorators(params mem.NodeListId) ([]mem.NodeId, mem.NodeListId) {
	if params <= mem.empty_node_list_id || !t.has_param_decorators(params) {
		return []mem.NodeId{}, params
	}
	items := t.ctx.list_slice(params)
	mut param_decs := []mem.NodeId{}
	mut cleaned := []mem.NodeId{cap: items.len}
	for idx, p in items {
		decs, rest_mods := filter_decorators(mut t.ctx, t.ctx.modifiers_of(p))
		if decs.len > 0 {
			for d in decs {
				param_helper := t.f.new_helper_identifier('__param')
				call := t.f.new_call_expression(param_helper, mem.nil_node_id, mem.nil_node_list_id,
					t.f.new_node_list([
						t.f.new_numeric_literal('${idx}'),
						t.visit(t.ctx.expression_of(d)),
					]))
				param_decs << call
			}
			cleaned << clone_node_with_new_modifiers(mut t.ctx, p, rest_mods)
		} else {
			cleaned << p
		}
	}
	return param_decs, t.f.new_node_list(cleaned)
}

fn (mut t EsTransformer) make_metadata_call(key string, val_expr mem.NodeId) mem.NodeId {
	helper := t.f.new_helper_identifier('__metadata')
	return t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
		t.f.new_string_literal(key, false),
		val_expr,
	]))
}

fn (mut t EsTransformer) serialize_params_for_metadata(params mem.NodeListId, scope mem.NodeId) mem.NodeId {
	if params <= mem.empty_node_list_id {
		return t.f.new_array_literal_expression(mem.empty_node_list_id, false)
	}
	items := t.ctx.list_slice(params)
	mut els := []mem.NodeId{cap: items.len}
	for p in items {
		els << t.serialize_type_for_metadata(t.ctx.type_of(p), scope, false)
	}
	return t.f.new_array_literal_expression(t.f.new_node_list(els), false)
}

fn (mut t EsTransformer) resolve_metadata_kind(type_node mem.NodeId, scope mem.NodeId) TypeReferenceSerializationKind {
	if type_node == mem.nil_node_id {
		return .unknown
	}
	k := t.ctx.kind(type_node)
	match k {
		.parenthesized_type {
			return t.resolve_metadata_kind(t.ctx.type_of(type_node), scope)
		}
		.literal_type {
			lit := t.ctx.get_node_field_row(type_node, &ast.slot_literal)
			match t.ctx.kind(lit) {
				.null_keyword, .undefined_keyword { return .void_nullable_or_never }
				.string_literal, .no_substitution_template_literal { return .string_like }
				.numeric_literal { return .number_like }
				.big_int_literal { return .big_int_like }
				.true_keyword, .false_keyword { return .boolean_type }
				else { return .object_type }
			}
		}
		.null_keyword, .undefined_keyword, .void_keyword, .never_keyword {
			return .void_nullable_or_never
		}
		.union_type {
			members := t.ctx.list_slice(t.ctx.get_list_field_row(type_node, &ast.slot_types))
			mut common := TypeReferenceSerializationKind.unknown
			mut has_non_null := false
			for m in members {
				mk := t.resolve_metadata_kind(m, scope)
				if mk == .void_nullable_or_never {
					continue
				}
				if !has_non_null {
					common = mk
					has_non_null = true
				} else if mk != common {
					return .object_type
				}
			}
			return if has_non_null { common } else { .void_nullable_or_never }
		}
		else {
			return t.resolver.get_type_reference_serialization_kind(type_node, scope)
		}
	}
}

fn (mut t EsTransformer) serialize_type_for_metadata(type_node mem.NodeId, scope mem.NodeId, is_return bool) mem.NodeId {
	if type_node == mem.nil_node_id {
		return if is_return { t.f.new_void_zero_expression() } else { t.f.new_identifier('Object') }
	}
	sk := t.resolve_metadata_kind(type_node, scope)
	match sk {
		.number_like { return t.f.new_identifier('Number') }
		.big_int_like { return t.f.new_identifier('BigInt') }
		.string_like { return t.f.new_identifier('String') }
		.boolean_type { return t.f.new_identifier('Boolean') }
		.void_nullable_or_never { return t.f.new_void_zero_expression() }
		.array_like { return t.f.new_identifier('Array') }
		.type_with_call_signature { return t.f.new_identifier('Function') }
		else { return t.f.new_identifier('Object') }
	}
}

fn (mut t EsTransformer) build_legacy_class_decorate(class_name string, decs []mem.NodeId, extra_param_exprs []mem.NodeId) mem.NodeId {
	helper := t.f.new_helper_identifier('__decorate')
	mut dec_exprs := []mem.NodeId{cap: decs.len + extra_param_exprs.len}
	for d in decs {
		dec_exprs << t.visit(t.ctx.expression_of(d))
	}
	for pe in extra_param_exprs {
		dec_exprs << pe
	}
	arr := t.f.new_array_literal_expression(t.f.new_node_list(dec_exprs), false)
	call := t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
		arr,
		t.f.new_identifier(class_name),
	]))
	return t.f.new_expression_statement(t.f.new_assignment(t.f.new_identifier(class_name),
		call))
}

fn (mut t EsTransformer) build_es_class_decorate(class_name string, decs []mem.NodeId) mem.NodeId {
	t.ctx.request_emit_helper('__esDecorate')
	t.ctx.request_emit_helper('__runInitializers')
	mut dec_exprs := []mem.NodeId{cap: decs.len}
	for d in decs {
		dec_exprs << t.visit(t.ctx.expression_of(d))
	}
	arr := t.f.new_array_literal_expression(t.f.new_node_list(dec_exprs), false)
	ctx_obj := t.f.new_object_literal_expression(t.f.new_node_list([
		t.f.new_property_assignment(t.f.new_identifier('kind'), t.f.new_string_literal('class',
			false)),
		t.f.new_property_assignment(t.f.new_identifier('name'), t.f.new_string_literal(class_name,
			false)),
	]), false)
	es_dec := t.f.new_helper_identifier('__esDecorate')
	call := t.f.new_call_expression(es_dec, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
		t.f.new_token(.null_keyword),
		t.f.new_object_literal_expression(t.f.new_node_list([
			t.f.new_property_assignment(t.f.new_identifier('value'), t.f.new_identifier(class_name)),
		]), false),
		arr,
		ctx_obj,
		t.f.new_array_literal_expression(mem.empty_node_list_id, false),
		t.f.new_array_literal_expression(mem.empty_node_list_id, false),
	]))
	return t.f.new_expression_statement(call)
}

fn (mut t EsTransformer) build_legacy_member_decorate(class_name string, prop_name mem.NodeId, decs []mem.NodeId, extra_param_exprs []mem.NodeId, is_static bool, is_prop bool) mem.NodeId {
	helper := t.f.new_helper_identifier('__decorate')
	mut dec_exprs := []mem.NodeId{cap: decs.len + extra_param_exprs.len}
	for d in decs {
		dec_exprs << t.visit(t.ctx.expression_of(d))
	}
	for pe in extra_param_exprs {
		dec_exprs << pe
	}
	arr := t.f.new_array_literal_expression(t.f.new_node_list(dec_exprs), false)
	target_expr := if is_static {
		t.f.new_identifier(class_name)
	} else {
		t.f.new_property_access_str(t.f.new_identifier(class_name), 'prototype')
	}
	key_expr := t.f.new_string_literal(t.ctx.text_of(prop_name), false)
	desc_expr := if is_prop {
		t.f.new_void_zero_expression()
	} else {
		t.f.new_token(.null_keyword)
	}
	call := t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
		arr,
		target_expr,
		key_expr,
		desc_expr,
	]))
	return t.f.new_expression_statement(call)
}

fn (mut t EsTransformer) lower_class_es5(node mem.NodeId, mods mem.NodeListId, class_name string, members []mem.NodeId, class_decs []mem.NodeId, ctor_param_dec_exprs []mem.NodeId, static_stmts []mem.NodeId, decorate_stmts []mem.NodeId) []mem.NodeId {
	mut base_expr := mem.nil_node_id
	heritage := t.ctx.list_slice(t.ctx.get_list_field_row(node, &ast.slot_heritage_clauses))
	for h in heritage {
		kw := unsafe { ast.SyntaxKind(u16(t.ctx.get_field_row(h, &ast.slot_token))) }
		if kw == .extends_keyword {
			types := t.ctx.list_slice(t.ctx.get_list_field_row(h, &ast.slot_types))
			if types.len > 0 {
				base_expr = t.visit(t.ctx.expression_of(types[0]))
			}
		}
	}

	mut body_stmts := []mem.NodeId{}
	if base_expr != mem.nil_node_id {
		ext_helper := t.f.new_helper_identifier('__extends')
		body_stmts << t.f.new_expression_statement(t.f.new_call_expression(ext_helper,
			mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
				t.f.new_identifier(class_name),
				t.f.new_identifier('_super'),
			])))
	}

	mut has_ctor := false
	for m in members {
		mk := t.ctx.kind(m)
		if mk == .constructor {
			has_ctor = true
			c_fn := t.f.new_function_declaration(mem.nil_node_list_id, mem.nil_node_id,
				t.f.new_identifier(class_name), mem.nil_node_list_id, t.ctx.parameters_of(m),
				mem.nil_node_id, t.ctx.body_of(m))
			body_stmts << c_fn
		} else if mk == .method_declaration {
			mname := t.ctx.name_of(m)
			is_static := t.ctx.has_modifier(m, ast.mf_static)
			target := if is_static {
				t.f.new_identifier(class_name)
			} else {
				t.f.new_property_access_str(t.f.new_identifier(class_name), 'prototype')
			}
			lhs := t.make_member_access(target, mname)
			rhs := t.f.new_function_expression(mem.nil_node_list_id, t.ctx.get_node_field_row(m,
				&ast.slot_asterisk_token), mem.nil_node_id, mem.nil_node_list_id,
				t.ctx.parameters_of(m), mem.nil_node_id, t.ctx.body_of(m))
			body_stmts << t.f.new_expression_statement(t.f.new_assignment(lhs, rhs))
		}
	}
	if !has_ctor {
		mut ctor_stmts := []mem.NodeId{}
		if base_expr != mem.nil_node_id {
			ret := t.f.new_return_statement(t.f.new_binary_expression(t.f.new_call_expression(t.f.new_property_access_str(t.f.new_identifier('_super'),
				'apply'), mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list([
				t.f.new_token(.this_keyword),
				t.f.new_identifier('arguments'),
			])), .bar_bar_token, t.f.new_token(.this_keyword)))
			ctor_stmts << ret
		}
		c_fn := t.f.new_function_declaration(mem.nil_node_list_id, mem.nil_node_id, t.f.new_identifier(class_name),
			mem.nil_node_list_id, mem.empty_node_list_id, mem.nil_node_id, t.f.new_block(t.f.new_node_list(ctor_stmts),
				ctor_stmts.len > 0))
		mut prep := []mem.NodeId{cap: body_stmts.len + 1}
		if body_stmts.len > 0 && base_expr != mem.nil_node_id {
			prep << body_stmts[0]
			prep << c_fn
			for i := 1; i < body_stmts.len; i++ {
				prep << body_stmts[i]
			}
			body_stmts = prep.clone()
		} else {
			prep << c_fn
			for s in body_stmts {
				prep << s
			}
			body_stmts = prep.clone()
		}
	}
	for ss in static_stmts {
		body_stmts << ss
	}
	for ds in decorate_stmts {
		body_stmts << ds
	}
	if class_decs.len > 0 || (t.experimental_decorators && ctor_param_dec_exprs.len > 0) {
		body_stmts << t.build_legacy_class_decorate(class_name, class_decs, ctor_param_dec_exprs)
	}
	body_stmts << t.f.new_return_statement(t.f.new_identifier(class_name))

	mut iife_params := []mem.NodeId{}
	mut iife_args := []mem.NodeId{}
	if base_expr != mem.nil_node_id {
		iife_params << t.f.new_parameter_declaration(mem.nil_node_list_id, mem.nil_node_id,
			t.f.new_identifier('_super'), mem.nil_node_id, mem.nil_node_id, mem.nil_node_id)
		iife_args << base_expr
	}
	iife_fn := t.f.new_function_expression(mem.nil_node_list_id, mem.nil_node_id, mem.nil_node_id,
		mem.nil_node_list_id, t.f.new_node_list(iife_params), mem.nil_node_id, t.f.new_block(t.f.new_node_list(body_stmts),
			true))
	iife_call := t.f.new_call_expression(t.f.new_parenthesized_expression(iife_fn), mem.nil_node_id,
		mem.nil_node_list_id, t.f.new_node_list(iife_args))
	vdecl := t.f.new_variable_declaration(t.f.new_identifier(class_name), mem.nil_node_id,
		mem.nil_node_id, iife_call)
	vlist := t.f.new_variable_declaration_list(t.f.new_node_list([vdecl]), ast.nf_none)
	var_stmt := t.f.new_variable_statement(mods, vlist)
	t.ctx.set_original(var_stmt, node)
	return [var_stmt]
}

// ── ES5 Spread / For-Of / Template Downleveling ───────────────────────────────

fn (t &EsTransformer) list_has_spread(list_id mem.NodeListId) bool {
	for item in t.ctx.list_slice(list_id) {
		if t.ctx.kind(item) == .spread_element {
			return true
		}
	}
	return false
}

fn (t &EsTransformer) list_has_spread_assignment(list_id mem.NodeListId) bool {
	for item in t.ctx.list_slice(list_id) {
		if t.ctx.kind(item) == .spread_assignment {
			return true
		}
	}
	return false
}

fn (mut t EsTransformer) lower_array_spread_es5(node mem.NodeId) mem.NodeId {
	elems := t.ctx.list_slice(t.ctx.elements_of(node))
	mut result := t.f.new_array_literal_expression(mem.empty_node_list_id, false)
	mut cur_chunk := []mem.NodeId{}
	mut has_init := false
	for el in elems {
		if t.ctx.kind(el) == .spread_element {
			if cur_chunk.len > 0 {
				chunk_arr := t.f.new_array_literal_expression(t.f.new_node_list(cur_chunk),
					false)
				if !has_init {
					result = chunk_arr
					has_init = true
				} else {
					helper := t.f.new_helper_identifier('__spreadArray')
					result = t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id,
						t.f.new_node_list([result, chunk_arr, t.f.new_token(.true_keyword)]))
				}
				cur_chunk.clear()
			}
			sp_expr := t.visit(t.ctx.expression_of(el))
			helper := t.f.new_helper_identifier('__spreadArray')
			result = t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id,
				t.f.new_node_list([result, sp_expr, t.f.new_token(.true_keyword)]))
			has_init = true
		} else {
			cur_chunk << t.visit(el)
		}
	}
	if cur_chunk.len > 0 {
		chunk_arr := t.f.new_array_literal_expression(t.f.new_node_list(cur_chunk), false)
		if !has_init {
			result = chunk_arr
		} else {
			helper := t.f.new_helper_identifier('__spreadArray')
			result = t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id,
				t.f.new_node_list([result, chunk_arr, t.f.new_token(.false_keyword)]))
		}
	}
	return result
}

fn (mut t EsTransformer) lower_object_spread(node mem.NodeId) mem.NodeId {
	props := t.ctx.list_slice(t.ctx.properties_of(node))
	mut args := []mem.NodeId{}
	mut cur_props := []mem.NodeId{}
	for p in props {
		if t.ctx.kind(p) == .spread_assignment {
			if cur_props.len > 0 {
				args << t.f.new_object_literal_expression(t.f.new_node_list(cur_props),
					false)
				cur_props.clear()
			} else if args.len == 0 {
				args << t.f.new_object_literal_expression(mem.empty_node_list_id, false)
			}
			args << t.visit(t.ctx.expression_of(p))
		} else {
			cur_props << t.visit(p)
		}
	}
	if cur_props.len > 0 {
		args << t.f.new_object_literal_expression(t.f.new_node_list(cur_props), false)
	}
	helper := t.f.new_helper_identifier('__assign')
	return t.f.new_call_expression(helper, mem.nil_node_id, mem.nil_node_list_id, t.f.new_node_list(args))
}

fn (mut t EsTransformer) visit_call_es5(node mem.NodeId) mem.NodeId {
	args := t.ctx.arguments_of(node)
	if !t.list_has_spread(args) {
		return visit_each_child_ctx(mut t.ctx, node, unsafe { voidptr(&t) }, visit_es_cb)
	}
	expr := t.visit(t.ctx.expression_of(node))
	spread_arr := t.lower_array_spread_es5(t.f.new_array_literal_expression(args, false))
	apply_expr := t.f.new_property_access_str(expr, 'apply')
	return t.f.new_call_expression(apply_expr, mem.nil_node_id, mem.nil_node_list_id,
		t.f.new_node_list([t.f.new_void_zero_expression(), spread_arr]))
}

fn (mut t EsTransformer) lower_for_of_es5(node mem.NodeId) mem.NodeId {
	arr_var := t.ctx.next_temp_name('_a')
	idx_var := t.ctx.next_temp_name('_i')
	arr_expr := t.visit(t.ctx.expression_of(node))
	init := t.ctx.initializer_of(node)
	body := t.visit(t.ctx.get_node_field_row(node, &ast.slot_statement))

	// for (var _i = 0, _a = expr; _i < _a.length; _i++) { var x = _a[_i]; ...body }
	for_init := t.f.new_variable_declaration_list(t.f.new_node_list([
		t.f.new_variable_declaration(t.f.new_identifier(idx_var), mem.nil_node_id, mem.nil_node_id,
			t.f.new_numeric_literal('0')),
		t.f.new_variable_declaration(t.f.new_identifier(arr_var), mem.nil_node_id, mem.nil_node_id,
			arr_expr),
	]), ast.nf_none)
	cond := t.f.new_binary_expression(t.f.new_identifier(idx_var), .less_than_token,
		t.f.new_property_access_str(t.f.new_identifier(arr_var), 'length'))
	incr := t.f.new_postfix_unary_expression(t.f.new_identifier(idx_var), .plus_plus_token)

	elem_access := t.f.new_element_access_expression(t.f.new_identifier(arr_var), t.f.new_identifier(idx_var))
	mut assign_stmt := mem.nil_node_id
	if t.ctx.kind(init) == .variable_declaration_list {
		decls := t.ctx.list_slice(t.ctx.get_list_field_row(init, &ast.slot_declarations))
		if decls.len > 0 {
			vdecl := t.f.new_variable_declaration(t.ctx.name_of(decls[0]), mem.nil_node_id,
				mem.nil_node_id, elem_access)
			assign_stmt = t.f.new_variable_statement(mem.nil_node_list_id, t.f.new_variable_declaration_list(t.f.new_node_list([
				vdecl,
			]), ast.nf_none))
		}
	} else {
		assign_stmt = t.f.new_expression_statement(t.f.new_assignment(init, elem_access))
	}

	mut body_stmts := []mem.NodeId{}
	if assign_stmt != mem.nil_node_id {
		body_stmts << assign_stmt
	}
	if t.ctx.kind(body) == .block {
		for s in t.ctx.list_slice(t.ctx.statements_of(body)) {
			body_stmts << s
		}
	} else {
		body_stmts << body
	}
	return t.f.new_for_statement(for_init, cond, incr, t.f.new_block(t.f.new_node_list(body_stmts),
		true))
}

fn (mut t EsTransformer) lower_template_es5(node mem.NodeId) mem.NodeId {
	head := t.ctx.get_node_field_row(node, &ast.slot_head)
	spans := t.ctx.list_slice(t.ctx.get_list_field_row(node, &ast.slot_template_spans))
	head_str := t.f.new_string_literal(t.ctx.literal_text(head), false)
	mut args := []mem.NodeId{}
	for sp in spans {
		args << t.visit(t.ctx.expression_of(sp))
		lit := t.ctx.get_node_field_row(sp, &ast.slot_literal)
		lit_txt := t.ctx.literal_text(lit)
		if lit_txt.len > 0 {
			args << t.f.new_string_literal(lit_txt, false)
		}
	}
	if args.len == 0 {
		return head_str
	}
	concat_expr := t.f.new_property_access_str(head_str, 'concat')
	return t.f.new_call_expression(concat_expr, mem.nil_node_id, mem.nil_node_list_id,
		t.f.new_node_list(args))
}
