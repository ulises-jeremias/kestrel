module checker

import ast
import binder
import mem
import scanner

// ============================================================================
// Expression Type Checking
// ============================================================================

pub fn (mut c Checker) check_expression(node mem.NodeId) mem.TypeId {
	return c.check_expression_with_contextual_type(node, mem.nil_type_id)
}

pub fn (mut c Checker) check_expression_with_contextual_type(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	if node == mem.nil_node_id {
		return c.store.any_type
	}
	if contextual != mem.nil_type_id {
		c.contextual_type_stack[u32(node)] = contextual
	}
	ty := c.check_expression_worker(node, contextual)
	if contextual != mem.nil_type_id {
		c.contextual_type_stack.delete(u32(node))
	}
	c.node_types[node_key(c.sf.file_id, node)] = ty
	return ty
}

fn (mut c Checker) check_expression_worker(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	k := c.sf.kind(node)
	match k {
		.identifier {
			return c.check_identifier(node)
		}
		.this_keyword {
			return c.check_this_expression(node)
		}
		.super_keyword {
			return c.check_super_expression(node)
		}
		.null_keyword {
			return c.store.null_type
		}
		.true_keyword {
			return c.store.true_type
		}
		.false_keyword {
			return c.store.false_type
		}
		.numeric_literal {
			return c.store.get_number_literal_type(scanner.js_number_from_string(c.sf.tree.literal_text(node)),
				true)
		}
		.big_int_literal {
			return c.store.get_big_int_literal_type(scanner.parse_valid_big_int(c.sf.tree.literal_text(node)),
				true)
		}
		.string_literal, .no_substitution_template_literal {
			return c.store.get_string_literal_type(c.sf.tree.literal_text(node), true)
		}
		.regular_expression_literal {
			if gid := c.env.globals[c.intern_atom('RegExp')] {
				return c.get_declared_type_of_symbol(gid)
			}
			return c.store.any_type
		}
		.template_expression {
			spans := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_template_spans))
			for sp in spans {
				expr := c.sf.tree.expression_of(sp)
				if expr != mem.nil_node_id {
					c.check_expression(expr)
				}
			}
			return c.store.string_type
		}
		.parenthesized_expression {
			return c.check_expression_with_contextual_type(c.sf.tree.expression_of(node),
				contextual)
		}
		.array_literal_expression {
			return c.check_array_literal(node, contextual)
		}
		.object_literal_expression {
			return c.check_object_literal(node, contextual)
		}
		.property_access_expression {
			return c.check_property_access(node)
		}
		.element_access_expression {
			return c.check_element_access(node)
		}
		.call_expression {
			return c.check_call_expression(node)
		}
		.new_expression {
			return c.check_new_expression(node)
		}
		.tagged_template_expression {
			return c.check_tagged_template_expression(node)
		}
		.as_expression, .type_assertion_expression {
			return c.check_type_assertion(node)
		}
		.satisfies_expression {
			return c.check_satisfies_expression(node)
		}
		.non_null_expression {
			inner := c.check_expression(c.sf.tree.expression_of(node))
			return c.get_non_nullable_type(inner)
		}
		.type_of_expression {
			c.check_expression(c.sf.tree.expression_of(node))
			return c.get_union_type([
				c.store.get_string_literal_type('string', false),
				c.store.get_string_literal_type('number', false),
				c.store.get_string_literal_type('bigint', false),
				c.store.get_string_literal_type('boolean', false),
				c.store.get_string_literal_type('symbol', false),
				c.store.get_string_literal_type('undefined', false),
				c.store.get_string_literal_type('object', false),
				c.store.get_string_literal_type('function', false),
			])
		}
		.void_expression {
			c.check_expression(c.sf.tree.expression_of(node))
			return c.store.undefined_type
		}
		.delete_expression {
			c.check_expression(c.sf.tree.expression_of(node))
			return c.store.boolean_type
		}
		.await_expression {
			inner := c.check_expression(c.sf.tree.expression_of(node))
			return c.unwrap_awaited_type(inner)
		}
		.yield_expression {
			ast_tok := c.sf.tree.get_node_field_row(node, &ast.slot_asterisk_token)
			expr := c.sf.tree.expression_of(node)
			if expr != mem.nil_node_id {
				mut eff_ctx := mem.nil_type_id
				if ast_tok != mem.nil_node_id && contextual != mem.nil_type_id {
					if gsym := c.env.globals[c.intern_atom('AsyncGenerator')] {
						eff_ctx = c.store.create_type_reference(c.get_declared_type_of_symbol(gsym), [
							c.store.any_type,
							contextual,
							c.store.any_type,
						])
					}
				}
				expr_ty := if eff_ctx != mem.nil_type_id {
					c.check_expression_with_contextual_type(expr, eff_ctx)
				} else {
					c.check_expression(expr)
				}
				if ast_tok != mem.nil_node_id {
					return c.get_yield_star_return_type(expr_ty)
				}
			}
			return c.store.any_type
		}
		.prefix_unary_expression {
			return c.check_prefix_unary_expression(node)
		}
		.postfix_unary_expression {
			operand := c.sf.tree.get_node_field_row(node, &ast.slot_operand)
			op_ty := c.check_expression(operand)
			if (c.store.flags(op_ty) & (tf_number_like | tf_big_int_like | tf_any)) == 0 {
				c.error_at_node(operand, 2356)
			}
			return if (c.store.flags(op_ty) & tf_big_int_like) != 0 {
				c.store.big_int_type
			} else {
				c.store.number_type
			}
		}
		.binary_expression {
			return c.check_binary_expression(node, contextual)
		}
		.conditional_expression {
			return c.check_conditional_expression(node, contextual)
		}
		.arrow_function, .function_expression {
			return c.check_function_expression(node, contextual)
		}
		.class_expression {
			c.check_class_declaration(node)
			sym := c.get_resolved_symbol(node)
			if sym != nil_global_symbol_id {
				return c.get_type_of_symbol(sym)
			}
			return c.store.any_type
		}
		.jsx_element {
			return c.check_jsx_element(node)
		}
		.jsx_self_closing_element {
			return c.check_jsx_self_closing_element(node)
		}
		.jsx_fragment {
			return c.check_jsx_fragment(node)
		}
		.meta_property {
			return c.store.any_type
		}
		.spread_element {
			return c.check_expression(c.sf.tree.expression_of(node))
		}
		else {
			return c.store.any_type
		}
	}
}

fn (mut c Checker) check_identifier(node mem.NodeId) mem.TypeId {
	name := c.sf.tree.identifier_text(node)
	if name == 'undefined' {
		return c.store.undefined_type
	}
	sym_id := c.resolve_name(node, name, binder.sym_value | binder.sym_alias)
	if sym_id == nil_global_symbol_id {
		if name == 'arguments' && c.is_in_non_arrow_function(node) {
			if gid := c.env.globals[c.intern_atom('IArguments')] {
				return c.get_declared_type_of_symbol(gid)
			}
			return c.create_arguments_fallback_type()
		}
		// Check if it's a type-only symbol used as value (TS2693)
		type_sym := c.resolve_name(node, name, binder.sym_type)
		if type_sym != nil_global_symbol_id {
			c.error_at_node(node, 2693, name)
			return c.store.error_type
		}
		req_lib := known_lib_for_global_identifier(name)
		if req_lib != '' {
			c.error_at_node(node, 2583, name, req_lib)
			return c.store.error_type
		}
		c.error_at_node(node, 2304, name)
		return c.store.error_type
	}
	decl_ty := c.get_type_of_symbol(sym_id)
	return c.get_flow_type_of_reference(node, decl_ty, decl_ty, mem.nil_node_id)
}

fn (c &Checker) is_in_non_arrow_function(node mem.NodeId) bool {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .function_declaration || k == .function_expression
			|| k == .method_declaration || k == .constructor
			|| k == .get_accessor || k == .set_accessor {
			return true
		}
		if k == .class_declaration || k == .class_expression || k == .source_file {
			return false
		}
		cur = c.sf.tree.parent(cur)
	}
	return false
}

fn (mut c Checker) create_arguments_fallback_type() mem.TypeId {
	len_prop := PropertyInfo{
		name_atom: c.intern_atom('length')
		prop_type: c.store.number_type
		write_type: c.store.number_type
	}
	idx := IndexInfo{
		key_type: c.store.number_type
		value_type: c.store.any_type
	}
	return c.create_anonymous_object_type([len_prop], []mem.SignatureId{}, []mem.SignatureId{},
		[idx], of_anonymous)
}

fn known_lib_for_global_identifier(name string) string {
	return match name {
		'BigInt', 'BigInt64Array', 'BigUint64Array' { 'es2020' }
		'SharedArrayBuffer', 'Atomics' { 'es2017' }
		'WeakRef', 'FinalizationRegistry', 'AggregateError' { 'es2021' }
		'Promise', 'Symbol', 'Map', 'Set', 'WeakMap', 'WeakSet', 'Proxy', 'Reflect' { 'es2015' }
		'Iterator' { 'es2025' }
		else { '' }
	}
}

fn (mut c Checker) check_this_expression(node mem.NodeId) mem.TypeId {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .class_declaration || k == .class_expression {
			csym := c.get_resolved_symbol(cur)
			if csym != nil_global_symbol_id {
				return c.get_declared_type_of_symbol(csym)
			}
			return c.store.any_type
		}
		if k == .function_declaration || k == .function_expression || k == .method_declaration {
			params := c.sf.tree.list_slice(c.sf.tree.parameters_of(cur))
			if params.len > 0 {
				p0 := params[0]
				pname := c.sf.tree.name_of(p0)
				if c.sf.kind(pname) == .this_keyword || c.sf.tree.text_of(pname) == 'this' {
					tn := c.sf.tree.type_of(p0)
					if tn != mem.nil_node_id {
						return c.get_type_from_type_node(tn)
					}
				}
			}
			if k == .method_declaration && c.sf.kind(c.sf.tree.parent(cur)) == .class_declaration {
				cur = c.sf.tree.parent(cur)
				continue
			}
			if c.no_implicit_this() && !c.sf.is_declaration_file {
				c.error_at_node(node, 2683)
			}
			return c.store.any_type
		}
		cur = c.sf.tree.parent(cur)
	}
	return c.store.any_type
}

fn (mut c Checker) check_super_expression(node mem.NodeId) mem.TypeId {
	cls := binder.get_containing_class(c.sf, node)
	if cls != mem.nil_node_id {
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cls, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
				if types.len > 0 {
					return c.get_type_from_heritage_clause_element(types[0])
				}
			}
		}
	}
	return c.store.any_type
}

fn (mut c Checker) check_array_literal(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(node))
	if contextual != mem.nil_type_id && c.store.kind(contextual) == .tuple {
		t_elems := c.store.tuple_elem_slice(c.store.get(contextual).scalar4, c.store.get(contextual).scalar1)
		mut out_elems := []TupleElementInfo{cap: elems.len}
		for i, el in elems {
			ctx_e := if i < t_elems.len { t_elems[i].element_type } else { mem.nil_type_id }
			et := c.check_expression_with_contextual_type(el, ctx_e)
			out_elems << TupleElementInfo{
				flags: elem_required
				element_type: c.store.get_regular_type_of_literal_type(et)
			}
		}
		return c.store.create_tuple_type(out_elems, false, mem.nil_type_id)
	}
	if elems.len == 0 {
		if contextual != mem.nil_type_id && c.is_array_type(contextual) {
			return contextual
		}
		if !c.strict_null_checks() {
			return c.create_array_type(c.store.any_type, false)
		}
		return c.create_array_type(c.store.never_type, false)
	}
	ctx_elem := if contextual != mem.nil_type_id && c.is_array_type(contextual) {
		c.get_element_type_of_array_type(contextual)
	} else {
		mem.nil_type_id
	}
	mut elem_types := []mem.TypeId{cap: elems.len}
	for el in elems {
		if c.sf.kind(el) == .spread_element {
			sp := c.check_expression(c.sf.tree.expression_of(el))
			elem_types << c.get_iterated_type(sp)
		} else {
			et := c.check_expression_with_contextual_type(el, ctx_elem)
			elem_types << c.get_widened_type(et)
		}
	}
	bct := c.get_best_common_type(elem_types)
	return c.create_array_type(bct, false)
}

fn (mut c Checker) check_object_literal(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	prop_nodes := c.sf.tree.list_slice(c.sf.tree.properties_of(node))
	mut props := []PropertyInfo{cap: prop_nodes.len}
	for p in prop_nodes {
		pk := c.sf.kind(p)
		match pk {
			.property_assignment {
				name_node := c.sf.tree.name_of(p)
				init := c.sf.tree.initializer_of(p)
				pname := c.get_property_name_text(name_node)
				mut ctx_prop := mem.nil_type_id
				if contextual != mem.nil_type_id && pname != '' {
					ctx_prop = c.get_type_of_property_of_contextual_type(contextual,
						pname)
				}
				val_ty := c.check_expression_with_contextual_type(init, ctx_prop)
				eff_ty := if ctx_prop != mem.nil_type_id {
					c.store.get_regular_type_of_literal_type(val_ty)
				} else {
					c.get_widened_type(val_ty)
				}
				if pname != '' {
					c.upsert_property_info(mut props, PropertyInfo{
						name_atom: c.intern_atom(pname)
						prop_type: eff_ty
						write_type: eff_ty
						decl_file: c.sf.file_id
						decl_node: p
					})
				}
			}
			.shorthand_property_assignment {
				name_node := c.sf.tree.name_of(p)
				pname := c.sf.tree.identifier_text(name_node)
				val_ty := c.check_identifier(name_node)
				eff_ty := c.get_widened_type(val_ty)
				c.upsert_property_info(mut props, PropertyInfo{
					name_atom: c.intern_atom(pname)
					prop_type: eff_ty
					write_type: eff_ty
					decl_file: c.sf.file_id
					decl_node: p
				})
			}
			.method_declaration {
				name_node := c.sf.tree.name_of(p)
				pname := c.get_property_name_text(name_node)
				sig := c.get_signature_from_declaration(p)
				body := c.sf.tree.body_of(p)
				if body != mem.nil_node_id {
					c.check_function_body(p, body, c.sf.tree.type_of(p))
				}
				if pname != '' {
					mty := c.create_function_type_from_sig(sig)
					c.upsert_property_info(mut props, PropertyInfo{
						name_atom: c.intern_atom(pname)
						prop_type: mty
						write_type: mty
						is_method: true
						decl_file: c.sf.file_id
						decl_node: p
					})
				}
			}
			.get_accessor, .set_accessor {
				name_node := c.sf.tree.name_of(p)
				pname := c.get_property_name_text(name_node)
				pty := c.get_type_of_property_or_accessor_decl(p)
				body := c.sf.tree.body_of(p)
				if body != mem.nil_node_id {
					c.check_function_body(p, body, c.sf.tree.type_of(p))
				}
				if pname != '' {
					c.upsert_property_info(mut props, PropertyInfo{
						name_atom: c.intern_atom(pname)
						prop_type: pty
						write_type: pty
						is_readonly: pk == .get_accessor
						decl_file: c.sf.file_id
						decl_node: p
					})
				}
			}
			.spread_assignment {
				sp_expr := c.sf.tree.expression_of(p)
				sp_ty := c.check_expression(sp_expr)
				if (c.store.flags(sp_ty) & tf_object) != 0 {
					rm := c.resolve_structured_type_members(sp_ty)
					for sp_prop in c.store.prop_slice(rm.props_start, rm.props_len) {
						c.upsert_property_info(mut props, sp_prop)
					}
				}
			}
			else {}
		}
	}
	return c.create_anonymous_object_type(props, []mem.SignatureId{}, []mem.SignatureId{},
		[]IndexInfo{}, of_object_literal | of_fresh_literal)
}

fn (mut c Checker) upsert_property_info(mut props []PropertyInfo, p PropertyInfo) {
	c.upsert_property_info_mode(mut props, p, false)
}

fn (mut c Checker) upsert_property_info_mode(mut props []PropertyInfo, p PropertyInfo, merge_methods bool) {
	for i in 0 .. props.len {
		if props[i].name_atom == p.name_atom {
			if merge_methods && props[i].is_method && p.is_method {
				mut sigs := c.get_call_signatures_of_type(props[i].prop_type)
				new_sigs := c.get_call_signatures_of_type(p.prop_type)
				for s in new_sigs {
					sigs << s
				}
				mty := c.create_anonymous_object_type([]PropertyInfo{}, sigs, []mem.SignatureId{},
					[]IndexInfo{}, of_anonymous)
				props[i].prop_type = mty
				props[i].write_type = mty
				return
			}
			// Merge get + set accessor pair on the same property
			if !props[i].is_method && !p.is_method && props[i].is_readonly != p.is_readonly
				&& props[i].decl_file == p.decl_file {
				props[i].is_readonly = false
				if props[i].prop_type == c.store.any_type && p.prop_type != c.store.any_type {
					props[i].prop_type = p.prop_type
				}
				if p.write_type != mem.nil_type_id {
					props[i].write_type = p.write_type
				}
				return
			}
			props[i] = p
			return
		}
	}
	props << p
}

fn (mut c Checker) check_property_access(node mem.NodeId) mem.TypeId {
	pv := c.sf.tree.as_property_access_expr(node)
	prop_name := c.sf.tree.text_of(pv.name)
	// Fast path: direct module / namespace member access (`Effect.gen`, `React.FC`, `Schema.Struct`)
	// avoids eagerly resolving all exports of large modules like Effect or React.
	if pv.question_dot_token == mem.nil_node_id && prop_name != '' {
		expr_sym := c.get_resolved_symbol(pv.expression)
		if expr_sym != nil_global_symbol_id {
			rsym_id := c.resolve_alias(expr_sym)
			rsym := c.env.get_symbol(rsym_id)
			if (rsym.flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
				atom := c.intern_atom(prop_name)
				if exp_gid := rsym.exports[atom] {
					exp_resolved := c.resolve_alias(exp_gid)
					ef := c.env.get_symbol(exp_resolved).flags
					if (ef & (binder.sym_value | binder.sym_value_module | binder.sym_namespace_module | binder.sym_alias)) != 0 {
						res_ty := c.get_type_of_symbol(exp_gid)
						return c.get_flow_type_of_reference(node, res_ty, res_ty, mem.nil_node_id)
					}
				}
			}
		}
	}
	obj_ty := c.check_expression(pv.expression)
	is_opt_chain := pv.question_dot_token != mem.nil_node_id

	// Optional chaining unwraps null/undefined
	mut base_ty := obj_ty
	mut has_nullable := false
	if c.strict_null_checks() && (c.store.flags(obj_ty) & (tf_null | tf_undefined | tf_union)) != 0 {
		non_null := c.get_non_nullable_type(obj_ty)
		if non_null != obj_ty {
			has_nullable = true
			if is_opt_chain {
				base_ty = non_null
			} else if (c.store.flags(non_null) & tf_never) != 0 {
				// `x` is null or undefined
				code := if (c.store.flags(obj_ty) & tf_null) != 0 { u32(18047) } else { u32(18048) }
				c.error_at_node(pv.expression, code, c.sf.tree.text_of(pv.expression))
				return c.store.error_type
			} else {
				c.error_at_node(pv.expression, 18048, c.sf.tree.text_of(pv.expression))
				base_ty = non_null
			}
		}
	}

	if (c.store.flags(base_ty) & tf_any) != 0 {
		return c.store.any_type
	}
	if (c.store.flags(base_ty) & tf_never) != 0 {
		return c.store.never_type
	}

	if prop_name == '' {
		return c.store.any_type
	}

	// Flow narrowing on property access chain itself (e.g., `x.kind` narrowed after check)
	mut res_ty := c.get_type_of_property_on_type(base_ty, prop_name, pv.name, true)
	if is_opt_chain && has_nullable && c.strict_null_checks() {
		res_ty = c.get_optional_type(res_ty, true)
	}
	return c.get_flow_type_of_reference(node, res_ty, res_ty, mem.nil_node_id)
}

fn (mut c Checker) get_type_of_property_on_type(ty mem.TypeId, prop_name string, err_node mem.NodeId, check_index bool) mem.TypeId {
	f := c.store.flags(ty)
	if (f & tf_any) != 0 {
		return c.store.any_type
	}
	if (f & tf_unknown) != 0 {
		if err_node != mem.nil_node_id {
			c.error_at_node(err_node, 18046, prop_name)
		}
		return c.store.error_type
	}
	if (f & tf_union) != 0 {
		members := c.get_union_members(ty)
		mut parts := []mem.TypeId{cap: members.len}
		for m in members {
			pt := c.get_type_of_property_on_type(m, prop_name, err_node, check_index)
			if pt == c.store.error_type {
				return c.store.error_type
			}
			parts << pt
		}
		return c.get_union_type(parts)
	}
	if (f & tf_type_parameter) != 0 {
		con := c.get_constraint_of_type_parameter(ty)
		if con != mem.nil_type_id {
			return c.get_type_of_property_on_type(con, prop_name, err_node, check_index)
		}
	}

	atom := c.intern_atom(prop_name)
	if prop := c.get_property_of_type(ty, atom) {
		// Private/protected access check
		if prop.is_private && err_node != mem.nil_node_id {
			enclosing := binder.get_containing_class(c.sf, err_node)
			if enclosing == mem.nil_node_id || enclosing != prop.decl_node && c.sf.tree.parent(prop.decl_node) != enclosing {
				c.error_at_node(err_node, 2341, prop_name, c.type_to_string(ty))
			}
		}
		mut pt := prop.prop_type
		if prop.is_optional && c.strict_null_checks() {
			pt = c.get_optional_type(pt, true)
		}
		return pt
	}

	if check_index {
		if idx_ty := c.get_index_type_of_type_by_kind(ty, .string) {
			if c.env.options.no_property_access_from_index_signature == .ts_true
				&& err_node != mem.nil_node_id {
				c.error_at_node(err_node, 4111, prop_name)
			}
			return if c.no_unchecked_indexed_access() {
				c.get_optional_type(idx_ty, true)
			} else {
				idx_ty
			}
		}
	}

	if err_node != mem.nil_node_id {
		c.error_at_node(err_node, 2339, prop_name, c.type_to_string(ty))
	}
	return c.store.error_type
}

fn (mut c Checker) check_element_access(node mem.NodeId) mem.TypeId {
	ev := c.sf.tree.as_element_access_expr(node)
	obj_ty := c.check_expression(ev.expression)
	arg_ty := c.check_expression(ev.argument_expression)
	is_opt := ev.question_dot_token != mem.nil_node_id
	mut base_ty := obj_ty
	if is_opt && c.strict_null_checks() {
		base_ty = c.get_non_nullable_type(obj_ty)
	}
	if (c.store.flags(base_ty) & tf_any) != 0 {
		return c.store.any_type
	}
	mut res := c.resolve_concrete_indexed_access(base_ty, arg_ty, acc_none)
	if is_opt && c.strict_null_checks() {
		res = c.get_optional_type(res, true)
	}
	return res
}

fn (mut c Checker) check_call_expression(node mem.NodeId) mem.TypeId {
	cv := c.sf.tree.as_call_expr(node)
	ta_nodes := c.sf.tree.list_slice(cv.type_arguments)
	mut targs := []mem.TypeId{cap: ta_nodes.len}
	for ta in ta_nodes {
		targs << c.get_type_from_type_node(ta)
	}
	args := c.sf.tree.list_slice(cv.arguments)

	// `super(...)` invokes the base class construct signatures rather than instance call signatures
	unwrapped_callee := binder.skip_parentheses(c.sf, cv.expression)
	if c.sf.kind(unwrapped_callee) == .super_keyword {
		ctor_ty := c.get_super_constructor_type(unwrapped_callee)
		_, ret_ty := c.resolve_call(node, ctor_ty, true, targs, args)
		return ret_ty
	}

	callee_ty := c.check_expression(cv.expression)
	mut base_callee := callee_ty
	mut is_opt_nullable := false
	if cv.question_dot_token != mem.nil_node_id && c.strict_null_checks() {
		nn := c.get_non_nullable_type(callee_ty)
		if nn != callee_ty {
			is_opt_nullable = true
			base_callee = nn
		}
	}
	_, mut ret_ty := c.resolve_call(node, base_callee, false, targs, args)
	if is_opt_nullable && c.strict_null_checks() {
		ret_ty = c.get_optional_type(ret_ty, true)
	}
	return ret_ty
}

fn (mut c Checker) get_super_constructor_type(node mem.NodeId) mem.TypeId {
	cls := binder.get_containing_class(c.sf, node)
	if cls != mem.nil_node_id {
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cls, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
				if types.len > 0 {
					expr := c.sf.tree.expression_of(types[0])
					if expr != mem.nil_node_id {
						return c.check_expression(expr)
					}
				}
			}
		}
	}
	return c.store.any_type
}

fn (mut c Checker) check_new_expression(node mem.NodeId) mem.TypeId {
	expr := c.sf.tree.expression_of(node)
	callee_ty := c.check_expression(expr)
	ta_nodes := c.sf.tree.list_slice(c.sf.tree.type_arguments_of(node))
	mut targs := []mem.TypeId{cap: ta_nodes.len}
	for ta in ta_nodes {
		targs << c.get_type_from_type_node(ta)
	}
	args := c.sf.tree.list_slice(c.sf.tree.arguments_of(node))
	_, ret_ty := c.resolve_call(node, callee_ty, true, targs, args)
	return ret_ty
}

fn (mut c Checker) check_tagged_template_expression(node mem.NodeId) mem.TypeId {
	tag := c.sf.tree.get_node_field_row(node, &ast.slot_tag)
	tmpl := c.sf.tree.get_node_field_row(node, &ast.slot_template)
	tag_ty := c.check_expression(tag)
	if tmpl != mem.nil_node_id && c.sf.kind(tmpl) == .template_expression {
		for sp in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(tmpl, &ast.slot_template_spans)) {
			c.check_expression(c.sf.tree.expression_of(sp))
		}
	}
	sigs := c.get_call_signatures_of_type(tag_ty)
	if sigs.len > 0 {
		return c.store.get_sig(sigs[0]).resolved_ret_type
	}
	return c.store.any_type
}

fn (mut c Checker) check_type_assertion(node mem.NodeId) mem.TypeId {
	t_node := c.sf.tree.type_of(node)
	expr := c.sf.tree.expression_of(node)
	// `expr as const`
	if c.sf.kind(t_node) == .type_reference {
		tn := c.sf.tree.get_node_field_row(t_node, &ast.slot_type_name)
		if c.sf.kind(tn) == .identifier && c.sf.tree.identifier_text(tn) == 'const' {
			return c.check_const_assertion_expr(expr)
		}
	}
	target_ty := c.get_type_from_type_node(t_node)
	expr_ty := c.check_expression_with_contextual_type(expr, target_ty)
	if !c.is_type_comparable_to(expr_ty, target_ty) {
		c.error_at_node(node, 2352, c.type_to_string(expr_ty), c.type_to_string(target_ty))
	}
	return target_ty
}

fn (mut c Checker) check_const_assertion_expr(expr_in mem.NodeId) mem.TypeId {
	expr := binder.skip_parentheses(c.sf, expr_in)
	k := c.sf.kind(expr)
	match k {
		.string_literal, .no_substitution_template_literal {
			return c.store.get_string_literal_type(c.sf.tree.literal_text(expr), false)
		}
		.numeric_literal {
			return c.store.get_number_literal_type(scanner.js_number_from_string(c.sf.tree.literal_text(expr)),
				false)
		}
		.big_int_literal {
			return c.store.get_big_int_literal_type(scanner.parse_valid_big_int(c.sf.tree.literal_text(expr)),
				false)
		}
		.true_keyword {
			return c.store.regular_true_type
		}
		.false_keyword {
			return c.store.regular_false_type
		}
		.array_literal_expression {
			el_nodes := c.sf.tree.list_slice(c.sf.tree.elements_of(expr))
			mut elems := []TupleElementInfo{cap: el_nodes.len}
			for el in el_nodes {
				elems << TupleElementInfo{
					flags: elem_required
					element_type: c.check_const_assertion_expr(el)
				}
			}
			return c.store.create_tuple_type(elems, true, mem.nil_type_id)
		}
		.object_literal_expression {
			prop_nodes := c.sf.tree.list_slice(c.sf.tree.properties_of(expr))
			mut props := []PropertyInfo{cap: prop_nodes.len}
			for p in prop_nodes {
				if c.sf.kind(p) == .property_assignment {
					pname := c.get_property_name_text(c.sf.tree.name_of(p))
					pty := c.check_const_assertion_expr(c.sf.tree.initializer_of(p))
					if pname != '' {
						props << PropertyInfo{
							name_atom: c.intern_atom(pname)
							prop_type: pty
							write_type: pty
							is_readonly: true
						}
					}
				} else if c.sf.kind(p) == .shorthand_property_assignment {
					name_n := c.sf.tree.name_of(p)
					pty := c.store.get_regular_type_of_literal_type(c.check_identifier(name_n))
					props << PropertyInfo{
						name_atom: c.intern_atom(c.sf.tree.identifier_text(name_n))
						prop_type: pty
						write_type: pty
						is_readonly: true
					}
				}
			}
			return c.create_anonymous_object_type(props, []mem.SignatureId{}, []mem.SignatureId{},
				[]IndexInfo{}, of_object_literal)
		}
		else {
			return c.store.get_regular_type_of_literal_type(c.check_expression(expr))
		}
	}
}

fn (mut c Checker) check_satisfies_expression(node mem.NodeId) mem.TypeId {
	t_node := c.sf.tree.type_of(node)
	expr := c.sf.tree.expression_of(node)
	target_ty := c.get_type_from_type_node(t_node)
	expr_ty := c.check_expression_with_contextual_type(expr, target_ty)
	c.check_type_assignable_to_with_code(expr_ty, target_ty, expr, 1360)
	return expr_ty
}

fn (mut c Checker) check_prefix_unary_expression(node mem.NodeId) mem.TypeId {
	op := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(node, &ast.slot_operator))) }
	operand := c.sf.tree.get_node_field_row(node, &ast.slot_operand)
	if op == .exclamation_token {
		c.check_truthiness_of_condition(operand)
	}
	op_ty := c.check_expression(operand)
	match op {
		.exclamation_token {
			return c.store.boolean_type
		}
		.plus_token {
			return c.store.number_type
		}
		.minus_token {
			if c.sf.kind(operand) == .numeric_literal {
				v := -scanner.js_number_from_string(c.sf.tree.literal_text(operand))
				return c.store.get_number_literal_type(v, true)
			}
			return if (c.store.flags(op_ty) & tf_big_int_like) != 0 {
				c.store.big_int_type
			} else {
				c.store.number_type
			}
		}
		.tilde_token {
			return if (c.store.flags(op_ty) & tf_big_int_like) != 0 {
				c.store.big_int_type
			} else {
				c.store.number_type
			}
		}
		.plus_plus_token, .minus_minus_token {
			return if (c.store.flags(op_ty) & tf_big_int_like) != 0 {
				c.store.big_int_type
			} else {
				c.store.number_type
			}
		}
		else {
			return op_ty
		}
	}
}

fn (mut c Checker) check_binary_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	bv := c.sf.tree.as_binary_expr(node)
	op := c.sf.kind(bv.operator_token)

	// Assignment operators
	if op == .equals_token || (u16(op) >= u16(ast.kind_first_compound_assignment)
		&& u16(op) <= u16(ast.kind_last_compound_assignment)) {
		lhs_ty := c.check_assignment_target(bv.left)
		rhs_ty := if op == .equals_token {
			c.check_expression_with_contextual_type(bv.right, lhs_ty)
		} else {
			c.check_expression(bv.right)
		}
		if op == .equals_token {
			c.check_type_assignable_to(rhs_ty, lhs_ty, bv.left)
			return rhs_ty
		}
		if op == .question_question_equals_token {
			return c.get_union_type([c.get_non_nullable_type(lhs_ty), rhs_ty])
		}
		if op == .bar_bar_equals_token {
			return c.get_union_type([c.remove_falsy_types(lhs_ty), rhs_ty])
		}
		if op == .ampersand_ampersand_equals_token {
			return c.get_union_type([c.narrow_to_falsy_types(lhs_ty), rhs_ty])
		}
		if op == .plus_equals_token {
			if (c.store.flags(lhs_ty) & tf_string_like) != 0 {
				return c.store.string_type
			}
			return c.store.number_type
		}
		return c.store.number_type
	}

	lhs_ty := c.check_expression(bv.left)
	rhs_ty := c.check_expression_with_contextual_type(bv.right, contextual)

	match op {
		.plus_token {
			lf := c.store.flags(lhs_ty)
			rf := c.store.flags(rhs_ty)
			if (lf & tf_any) != 0 || (rf & tf_any) != 0 {
				return if (lf & tf_string_like) != 0 || (rf & tf_string_like) != 0 {
					c.store.string_type
				} else {
					c.store.any_type
				}
			}
			if (lf & tf_string_like) != 0 || (rf & tf_string_like) != 0 {
				return c.store.string_type
			}
			if (lf & tf_big_int_like) != 0 && (rf & tf_big_int_like) != 0 {
				return c.store.big_int_type
			}
			if (lf & tf_number_like) == 0 || (rf & tf_number_like) == 0 {
				c.error_at_node(node, 2365, c.type_to_string(lhs_ty), c.type_to_string(rhs_ty))
				return c.store.any_type
			}
			return c.store.number_type
		}
		.minus_token, .asterisk_token, .slash_token, .percent_token, .asterisk_asterisk_token,
		.less_than_less_than_token, .greater_than_greater_than_token,
		.greater_than_greater_than_greater_than_token, .ampersand_token, .bar_token,
		.caret_token {
			lf := c.store.flags(lhs_ty)
			rf := c.store.flags(rhs_ty)
			if (lf & tf_any) != 0 || (rf & tf_any) != 0 {
				return c.store.number_type
			}
			if (lf & tf_big_int_like) != 0 && (rf & tf_big_int_like) != 0 {
				return c.store.big_int_type
			}
			if (lf & tf_number_like) == 0 {
				c.error_at_node(bv.left, 2362)
			}
			if (rf & tf_number_like) == 0 {
				c.error_at_node(bv.right, 2363)
			}
			return c.store.number_type
		}
		.less_than_token, .greater_than_token, .less_than_equals_token,
		.greater_than_equals_token, .instance_of_keyword, .in_keyword {
			return c.store.boolean_type
		}
		.equals_equals_token, .exclamation_equals_token, .equals_equals_equals_token,
		.exclamation_equals_equals_token {
			if !c.is_type_comparable_to(lhs_ty, rhs_ty) && !c.is_type_comparable_to(rhs_ty, lhs_ty) {
				c.error_at_node(node, 2367, c.type_to_string(lhs_ty), c.type_to_string(rhs_ty))
			}
			return c.store.boolean_type
		}
		.ampersand_ampersand_token {
			c.check_truthiness_of_condition(bv.left)
			falsy_l := c.narrow_to_falsy_types(lhs_ty)
			if (c.store.flags(falsy_l) & tf_never) != 0 {
				return rhs_ty
			}
			return c.get_union_type([falsy_l, rhs_ty])
		}
		.bar_bar_token {
			c.check_truthiness_of_condition(bv.left)
			truthy_l := c.remove_falsy_types(lhs_ty)
			if (c.store.flags(truthy_l) & tf_never) != 0 {
				return rhs_ty
			}
			return c.get_union_type([truthy_l, rhs_ty])
		}
		.question_question_token {
			nn_l := c.get_non_nullable_type(lhs_ty)
			if nn_l == lhs_ty && (c.store.flags(lhs_ty) & (tf_any | tf_unknown)) == 0 {
				return lhs_ty
			}
			return c.get_union_type([nn_l, rhs_ty])
		}
		.comma_token {
			return rhs_ty
		}
		else {
			return rhs_ty
		}
	}
}

fn (mut c Checker) check_assignment_target(lhs mem.NodeId) mem.TypeId {
	node := binder.skip_parentheses(c.sf, lhs)
	k := c.sf.kind(node)
	if k == .identifier {
		name := c.sf.tree.identifier_text(node)
		sym_id := c.resolve_name(node, name, binder.sym_value | binder.sym_alias)
		if sym_id == nil_global_symbol_id {
			c.error_at_node(node, 2304, name)
			return c.store.error_type
		}
		sym := c.env.get_symbol(sym_id)
		if sym.value_file == c.sf.file_id && sym.value_decl != mem.nil_node_id {
			if (binder.get_combined_node_flags(c.sf, sym.value_decl) & ast.nf_const) != 0 {
				c.error_at_node(node, 2588, name)
			}
		}
		return c.get_type_of_symbol(sym_id)
	}
	if k == .property_access_expression {
		pv := c.sf.tree.as_property_access_expr(node)
		obj_ty := c.check_expression(pv.expression)
		pname := c.sf.tree.text_of(pv.name)
		if pname != '' && (c.store.flags(obj_ty) & tf_any) == 0 {
			if prop := c.get_property_of_type(obj_ty, c.intern_atom(pname)) {
				if prop.is_readonly {
					c.error_at_node(pv.name, 2540, pname)
				}
				return prop.write_type
			}
		}
		return c.get_type_of_property_on_type(obj_ty, pname, pv.name, true)
	}
	return c.check_expression(node)
}

fn (mut c Checker) check_conditional_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	cond := c.sf.tree.get_node_field_row(node, &ast.slot_condition)
	wt := c.sf.tree.get_node_field_row(node, &ast.slot_when_true)
	wf := c.sf.tree.get_node_field_row(node, &ast.slot_when_false)
	c.check_truthiness_of_condition(cond)
	c.check_expression(cond)
	t1 := c.check_expression_with_contextual_type(wt, contextual)
	t2 := c.check_expression_with_contextual_type(wf, contextual)
	return c.get_union_type([t1, t2])
}

fn (mut c Checker) check_truthiness_of_condition(node_in mem.NodeId) {
	if node_in == mem.nil_node_id {
		return
	}
	mut cur := node_in
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .parenthesized_expression || k == .satisfies_expression
			|| k == .as_expression || k == .type_assertion_expression
			|| k == .non_null_expression {
			cur = c.sf.tree.expression_of(cur)
			continue
		}
		break
	}
	if cur == mem.nil_node_id {
		return
	}
	ck := c.sf.kind(cur)
	if ck == .object_literal_expression || ck == .array_literal_expression
		|| ck == .arrow_function || ck == .function_expression
		|| ck == .class_expression || ck == .regular_expression_literal {
		c.error_at_node(node_in, 2872)
	}
}

fn (mut c Checker) check_function_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	// Iterative flattening for deeply nested unannotated concise arrows (`() => () => ... => expr`)
	// avoids both O(2^D) double-evaluation and O(D) stack overflow.
	if contextual == mem.nil_type_id && c.sf.kind(node) == .arrow_function
		&& c.sf.tree.type_of(node) == mem.nil_node_id {
		body0 := c.sf.tree.body_of(node)
		if body0 != mem.nil_node_id && c.sf.kind(body0) == .arrow_function {
			mut chain := []mem.NodeId{cap: 16}
			mut cur := node
			for cur != mem.nil_node_id && c.sf.kind(cur) == .arrow_function
				&& c.sf.tree.type_of(cur) == mem.nil_node_id {
				b := c.sf.tree.body_of(cur)
				if b == mem.nil_node_id || c.sf.kind(b) == .block {
					break
				}
				chain << cur
				cur = b
			}
			if chain.len >= 2 {
				mut outer_sigs := []mem.SignatureId{len: chain.len}
				for ci, an in chain {
					c.check_type_parameters(c.sf.tree.type_parameters_of(an))
					c.check_parameters(c.sf.tree.parameters_of(an))
					outer_sigs[ci] = c.get_signature_header_without_return(an)
				}
				mut ret_ty := c.get_widened_type(c.check_expression(cur))
				for ci := chain.len - 1; ci >= 0; ci-- {
					an := chain[ci]
					is_async := binder.is_async_function(c.sf, an)
					eff_ret := if is_async {
						c.wrap_in_promise_type(c.unwrap_awaited_type(ret_ty))
					} else {
						ret_ty
					}
					mut sd := *c.store.get_sig(outer_sigs[ci])
					sd.resolved_ret_type = eff_ret
					final_sig := c.store.alloc_signature(sd)
					fty := c.create_function_type_from_sig(final_sig)
					c.node_types[node_key(c.sf.file_id, an)] = fty
					ret_ty = fty
				}
				return ret_ty
			}
		}
	}

	tp_list := c.sf.tree.type_parameters_of(node)
	params_list := c.sf.tree.parameters_of(node)
	ret_node := c.sf.tree.type_of(node)
	body := c.sf.tree.body_of(node)

	c.check_type_parameters(tp_list)

	// Extract contextual signature for untyped callback parameters
	mut ctx_params := []SignatureParam{}
	mut ctx_ret := mem.nil_type_id
	if contextual != mem.nil_type_id {
		csigs := c.get_call_signatures_of_type(contextual)
		if csigs.len > 0 {
			csig := c.store.get_sig(csigs[0])
			ctx_params = c.store.sig_param_slice(csig.params_start, csig.params_len)
			ctx_ret = csig.resolved_ret_type
		}
	}

	// Assign contextual parameter types to untyped parameter symbols
	param_nodes := c.sf.tree.list_slice(params_list)
	for i, pn in param_nodes {
		pv := c.sf.tree.as_parameter_decl(pn)
		if pv.type_node == mem.nil_node_id && i < ctx_params.len {
			c.set_resolved_type_for_decl(pv.name, ctx_params[i].param_type)
		}
	}
	c.check_parameters(params_list)

	is_unannotated := ret_node == mem.nil_node_id && body != mem.nil_node_id
	if is_unannotated {
		c.active_fn_expr_nodes << node_key(c.sf.file_id, node)
	}
	sig := c.get_signature_from_declaration_with_ctx(node, ctx_params, ctx_ret)
	if body != mem.nil_node_id {
		if is_unannotated && c.sf.kind(body) != .block {
			// infer_return_type_from_body already checked concise arrow expression `body`
			eff_ctx := if ctx_ret != mem.nil_type_id && binder.is_async_function(c.sf, node) {
				c.unwrap_awaited_type(ctx_ret)
			} else {
				ctx_ret
			}
			if eff_ctx != mem.nil_type_id && (c.store.flags(eff_ctx) & tf_void) == 0 {
				mut expr_ty := c.store.get_sig(sig).resolved_ret_type
				if binder.is_async_function(c.sf, node) {
					expr_ty = c.unwrap_awaited_type(expr_ty)
				}
				c.check_type_assignable_to(expr_ty, eff_ctx, body)
			}
		} else {
			c.check_function_body(node, body, ret_node)
		}
	}
	if is_unannotated && c.active_fn_expr_nodes.len > 0 {
		c.active_fn_expr_nodes.pop()
	}
	return c.create_function_type_from_sig(sig)
}

fn (mut c Checker) get_signature_header_without_return(decl mem.NodeId) mem.SignatureId {
	tp_list := c.get_type_parameters_of_declaration(decl)
	ts, tl := c.store.alloc_type_list(tp_list)
	params := c.sf.tree.list_slice(c.sf.tree.parameters_of(decl))
	mut sig_params := []SignatureParam{cap: params.len}
	mut min_args := u16(0)
	mut has_rest := false
	for pn in params {
		pv := c.sf.tree.as_parameter_decl(pn)
		pname := c.sf.tree.text_of(pv.name)
		is_rest := pv.dot_dot_dot_token != mem.nil_node_id
		is_opt := pv.question_token != mem.nil_node_id || pv.initializer != mem.nil_node_id
		if is_rest {
			has_rest = true
		} else if !is_opt {
			min_args++
		}
		p_ty := if pv.type_node != mem.nil_node_id {
			c.get_type_from_type_node(pv.type_node)
		} else if pv.initializer != mem.nil_node_id {
			c.get_widened_type(c.check_expression(pv.initializer))
		} else {
			c.store.any_type
		}
		sig_params << SignatureParam{
			name_atom: c.intern_atom(pname)
			symbol: c.get_resolved_symbol(pv.name)
			param_type: p_ty
			is_optional: is_opt
			is_rest: is_rest
			has_init: pv.initializer != mem.nil_node_id
		}
	}
	ps, pl := c.store.sig_params.alloc_slice(sig_params)
	mut sflags := sig_none
	if has_rest {
		sflags |= sig_has_rest_parameter
	}
	return c.store.alloc_signature(SignatureData{
		flags: sflags
		kind: .call
		min_arg_count: min_args
		file_id: c.sf.file_id
		decl_node: decl
		type_params_start: ts
		type_params_len: tl
		params_start: ps
		params_len: pl
		resolved_ret_type: c.store.any_type
	})
}

// ============================================================================
// Structured Type Member Resolution & Signature Building
// ============================================================================

pub fn (mut c Checker) resolve_structured_type_members(ty mem.TypeId) &ResolvedMembers {
	if existing := c.store.get_members(ty) {
		return existing
	}
	d := c.store.get(ty)
	match d.kind {
		.type_reference {
			target := d.type0
			if ty in c.resolving_members || target in c.resolving_members {
				c.rules.note_cycle()
				return c.store.alloc_temp_members_for_cycle([]PropertyInfo{})
			}
			args := c.store.type_list_slice(d.scalar0, d.scalar1)
			c.resolving_members[ty] = true
			t_rm := c.resolve_structured_type_members(target)
			target_published := c.store.get_members(target) != none
			tp_list := c.get_type_parameters_of_type(target)
			if tp_list.len == 0 || args.len == 0 {
				c.resolving_members.delete(ty)
				return t_rm
			}
			mapper := c.store.create_type_mapper(tp_list, args)
			mut props := []PropertyInfo{cap: int(t_rm.props_len)}
			for p in c.store.prop_slice(t_rm.props_start, t_rm.props_len) {
				pt := c.instantiate_type(p.prop_type, mapper)
				wt := c.instantiate_type(p.write_type, mapper)
				props << PropertyInfo{
					name_atom: p.name_atom
					symbol: p.symbol
					prop_type: pt
					write_type: wt
					is_optional: p.is_optional
					is_readonly: p.is_readonly
					is_method: p.is_method
					is_static: p.is_static
					is_private: p.is_private
					is_protected: p.is_protected
					is_abstract: p.is_abstract
					decl_file: p.decl_file
					decl_node: p.decl_node
				}
			}
			mut calls := []mem.SignatureId{cap: int(t_rm.call_sigs_len)}
			for sid in c.store.sig_list_slice(t_rm.call_sigs_start, t_rm.call_sigs_len) {
				calls << c.instantiate_signature(sid, mapper)
			}
			mut ctors := []mem.SignatureId{cap: int(t_rm.ctor_sigs_len)}
			for sid in c.store.sig_list_slice(t_rm.ctor_sigs_start, t_rm.ctor_sigs_len) {
				ctors << c.instantiate_signature(sid, mapper)
			}
			mut indices := []IndexInfo{cap: int(t_rm.indices_len)}
			for ix in c.store.index_slice(t_rm.indices_start, t_rm.indices_len) {
				indices << IndexInfo{
					key_type: c.instantiate_type(ix.key_type, mapper)
					value_type: c.instantiate_type(ix.value_type, mapper)
					is_readonly: ix.is_readonly
					decl_file: ix.decl_file
					decl_node: ix.decl_node
				}
			}
			c.resolving_members.delete(ty)
			if !target_published && ty !in c.retried_incomplete_members {
				c.retried_incomplete_members[ty] = true
				return c.store.alloc_temp_members_for_cycle(props)
			}
			return c.store.publish_members(ty, props, calls, ctors, indices)
		}
		.interface {
			return c.resolve_interface_or_class_members(ty, d.symbol)
		}
		.tuple {
			elems := c.store.tuple_elem_slice(d.scalar4, d.scalar1)
			mut etypes := []mem.TypeId{cap: elems.len}
			for e in elems {
				etypes << e.element_type
			}
			elem_union := c.get_union_type(etypes)
			is_ro := (d.object_flags & of_is_readonly) != 0
			arr_ty := c.create_array_type(elem_union, is_ro)
			arr_rm := c.resolve_structured_type_members(arr_ty)
			arr_props := c.store.prop_slice(arr_rm.props_start, arr_rm.props_len)
			len_atom := c.intern_atom('length')
			mut props := []PropertyInfo{cap: elems.len + arr_props.len + 1}
			for i, e in elems {
				props << PropertyInfo{
					name_atom: c.intern_atom(i.str())
					prop_type: e.element_type
					write_type: e.element_type
					is_optional: e.is_optional
					is_readonly: is_ro
				}
			}
			len_ty := if elems.any(it.is_rest) {
				c.store.number_type
			} else {
				c.store.get_number_literal_type(f64(elems.len), false)
			}
			props << PropertyInfo{
				name_atom: len_atom
				prop_type: len_ty
				write_type: len_ty
				is_readonly: true
			}
			for ap in arr_props {
				if ap.name_atom == len_atom {
					continue
				}
				mut already := false
				for existing in props {
					if existing.name_atom == ap.name_atom {
						already = true
						break
					}
				}
				if !already {
					props << ap
				}
			}
			mut indices := []IndexInfo{cap: 1 + int(arr_rm.indices_len)}
			indices << IndexInfo{
				key_type: c.store.number_type
				value_type: elem_union
				is_readonly: is_ro
			}
			for aix in c.store.index_slice(arr_rm.indices_start, arr_rm.indices_len) {
				if (c.store.flags(aix.key_type) & tf_number) == 0 {
					indices << aix
				}
			}
			return c.store.publish_members(ty, props, []mem.SignatureId{}, []mem.SignatureId{},
				indices)
		}
		.mapped {
			ev := c.evaluate_mapped_type(ty)
			if ev != ty {
				return c.resolve_structured_type_members(ev)
			}
			return c.store.publish_members(ty, []PropertyInfo{}, []mem.SignatureId{},
				[]mem.SignatureId{}, []IndexInfo{})
		}
		.intersection {
			members := c.store.type_list_slice(d.scalar0, d.scalar1)
			mut props := []PropertyInfo{}
			mut calls := []mem.SignatureId{}
			mut ctors := []mem.SignatureId{}
			mut indices := []IndexInfo{}
			for m in members {
				m_rm := c.resolve_structured_type_members(m)
				for p in c.store.prop_slice(m_rm.props_start, m_rm.props_len) {
					c.merge_intersection_property(mut props, p)
				}
				for sid in c.store.sig_list_slice(m_rm.call_sigs_start, m_rm.call_sigs_len) {
					calls << sid
				}
				for sid in c.store.sig_list_slice(m_rm.ctor_sigs_start, m_rm.ctor_sigs_len) {
					ctors << sid
				}
				for ix in c.store.index_slice(m_rm.indices_start, m_rm.indices_len) {
					indices << ix
				}
			}
			return c.store.publish_members(ty, props, calls, ctors, indices)
		}
		.union {
			members := c.store.type_list_slice(d.scalar0, d.scalar1)
			if members.len == 0 {
				return c.store.publish_members(ty, []PropertyInfo{}, []mem.SignatureId{},
					[]mem.SignatureId{}, []IndexInfo{})
			}
			// Common properties present on all union members
			first_rm := c.resolve_structured_type_members(members[0])
			mut props := []PropertyInfo{}
			for p in c.store.prop_slice(first_rm.props_start, first_rm.props_len) {
				mut all_have := true
				mut ptypes := [p.prop_type]
				mut is_opt := p.is_optional
				for i in 1 .. members.len {
					if op := c.get_property_of_type(members[i], p.name_atom) {
						ptypes << op.prop_type
						if op.is_optional {
							is_opt = true
						}
					} else {
						all_have = false
						break
					}
				}
				if all_have {
					ut := c.get_union_type(ptypes)
					props << PropertyInfo{
						name_atom: p.name_atom
						prop_type: ut
						write_type: ut
						is_optional: is_opt
						is_readonly: p.is_readonly
					}
				}
			}
			return c.store.publish_members(ty, props, []mem.SignatureId{}, []mem.SignatureId{},
				[]IndexInfo{})
		}
		else {
			return c.store.publish_members(ty, []PropertyInfo{}, []mem.SignatureId{},
				[]mem.SignatureId{}, []IndexInfo{})
		}
	}
}

@[inline]
fn (c &Checker) is_optional_member(node mem.NodeId) bool {
	if c.sf.tree.get_node_field_row(node, &ast.slot_question_token) != mem.nil_node_id {
		return true
	}
	pt := c.sf.tree.get_node_field_row(node, &ast.slot_postfix_token)
	return pt != mem.nil_node_id && c.sf.kind(pt) == .question_token
}

fn (mut c Checker) merge_intersection_property(mut props []PropertyInfo, p PropertyInfo) {
	for i in 0 .. props.len {
		if props[i].name_atom == p.name_atom {
			props[i].prop_type = c.get_intersection_type([props[i].prop_type, p.prop_type])
			props[i].write_type = props[i].prop_type
			props[i].is_optional = props[i].is_optional && p.is_optional
			return
		}
	}
	props << p
}

fn (mut c Checker) resolve_interface_or_class_members(ty mem.TypeId, sym_id GlobalSymbolId) &ResolvedMembers {
	if sym_id == nil_global_symbol_id {
		return c.store.publish_members(ty, []PropertyInfo{}, []mem.SignatureId{}, []mem.SignatureId{},
			[]IndexInfo{})
	}
	sym := c.env.get_symbol(sym_id)
	if sym.is_builtin {
		return c.resolve_builtin_interface_members(ty, sym.builtin_kind)
	}
	if ty in c.resolving_members {
		c.rules.note_cycle()
		partial := if p := c.in_progress_props[ty] { p } else { []PropertyInfo{} }
		return c.store.alloc_temp_members_for_cycle(partial)
	}
	c.resolving_members[ty] = true

	mut base_props := []PropertyInfo{}
	mut base_calls := []mem.SignatureId{}
	mut base_ctors := []mem.SignatureId{}
	mut props := []PropertyInfo{}
	mut calls := []mem.SignatureId{}
	mut ctors := []mem.SignatureId{}
	mut indices := []IndexInfo{}
	mut deferred_props := []SymbolDecl{}
	mut deferred_methods := []SymbolDecl{}
	mut incomplete_base := false

	// First inherit from base classes / extended interfaces
	for d in sym.declarations {
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
					base_ty := c.get_type_from_heritage_clause_element(ht)
					if base_ty != ty && base_ty != mem.nil_type_id
						&& (c.store.flags(base_ty) & tf_structured_type) != 0 {
						brm := c.resolve_structured_type_members(base_ty)
						if c.store.get_members(base_ty) == none {
							incomplete_base = true
						}
						for pi in 0 .. brm.props_len {
							c.upsert_property_info(mut base_props, c.store.prop_at(brm.props_start + pi))
						}
						for ci in 0 .. brm.call_sigs_len {
							base_calls << c.store.sig_list_at(brm.call_sigs_start + ci)
						}
						for ci in 0 .. brm.ctor_sigs_len {
							base_ctors << c.store.sig_list_at(brm.ctor_sigs_start + ci)
						}
						for ii in 0 .. brm.indices_len {
							indices << c.store.index_at(brm.indices_start + ii)
						}
					}
				}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}

	// Phase 1: Own annotated fields, accessors, parameter properties, signatures, and explicitly typed methods
	for d in sym.declarations {
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		for m in c.sf.tree.list_slice(c.sf.tree.members_of(d.node)) {
			if binder.is_static(c.sf, m) {
				continue
			}
			mk := c.sf.kind(m)
			mods := c.sf.tree.modifier_flags_of(m)
			is_priv := (mods & ast.mf_private) != 0
				|| binder.is_private_identifier_class_element_declaration(c.sf, m)
			is_prot := (mods & ast.mf_protected) != 0
			is_ro := (mods & ast.mf_readonly) != 0
			is_opt := c.is_optional_member(m)

			match mk {
				.property_signature, .property_declaration {
					if mk == .property_declaration && c.sf.tree.type_of(m) == mem.nil_node_id
						&& c.sf.tree.initializer_of(m) != mem.nil_node_id {
						deferred_props << SymbolDecl{
							file_id: d.file_id
							node: m
						}
					} else {
						pname := c.sf.tree.name_of(m)
						ptxt := c.get_property_name_text(pname)
						if ptxt != '' {
							pty := c.get_type_of_property_or_accessor_decl(m)
							c.upsert_property_info(mut props, PropertyInfo{
								name_atom: c.intern_atom(ptxt)
								prop_type: pty
								write_type: pty
								is_optional: is_opt
								is_readonly: is_ro
								is_private: is_priv
								is_protected: is_prot
								is_abstract: (mods & ast.mf_abstract) != 0
								decl_file: d.file_id
								decl_node: d.node
							})
						}
					}
				}
				.method_signature, .method_declaration {
					if mk == .method_declaration && c.sf.tree.type_of(m) == mem.nil_node_id
						&& c.sf.tree.body_of(m) != mem.nil_node_id {
						deferred_methods << SymbolDecl{
							file_id: d.file_id
							node: m
						}
					} else {
						pname := c.sf.tree.name_of(m)
						ptxt := c.get_property_name_text(pname)
						if ptxt != '' {
							sig := c.get_signature_from_declaration(m)
							mty := c.create_function_type_from_sig(sig)
							c.upsert_property_info_mode(mut props, PropertyInfo{
								name_atom: c.intern_atom(ptxt)
								prop_type: mty
								write_type: mty
								is_optional: is_opt
								is_method: true
								is_private: is_priv
								is_protected: is_prot
								is_abstract: (mods & ast.mf_abstract) != 0
								decl_file: d.file_id
								decl_node: d.node
							}, true)
						}
					}
				}
				.get_accessor, .set_accessor {
					pname := c.sf.tree.name_of(m)
					ptxt := c.get_property_name_text(pname)
					if ptxt != '' {
						pty := c.get_type_of_property_or_accessor_decl(m)
						c.upsert_property_info_mode(mut props, PropertyInfo{
							name_atom: c.intern_atom(ptxt)
							prop_type: pty
							write_type: pty
							is_readonly: mk == .get_accessor
							is_private: is_priv
							is_protected: is_prot
							decl_file: d.file_id
							decl_node: d.node
						}, false)
					}
				}
				.call_signature {
					calls << c.get_signature_from_declaration(m)
				}
				.construct_signature {
					mut sig := *c.store.get_sig(c.get_signature_from_declaration(m))
					sig.kind = .construct
					ctors << c.store.alloc_signature(sig)
				}
				.index_signature {
					indices << c.get_index_info_from_node(m)
				}
				.constructor {
					// Parameter properties become instance properties
					for p in c.sf.tree.list_slice(c.sf.tree.parameters_of(m)) {
						if binder.has_syntactic_modifier(c.sf, p, ast.mf_parameter_property_modifier) {
							p_mods := c.sf.tree.modifier_flags_of(p)
							pname := c.sf.tree.name_of(p)
							ptxt := c.sf.tree.text_of(pname)
							if ptxt != '' {
								pty := c.get_type_of_property_or_accessor_decl(p)
								c.upsert_property_info(mut props, PropertyInfo{
									name_atom: c.intern_atom(ptxt)
									prop_type: pty
									write_type: pty
									is_readonly: (p_mods & ast.mf_readonly) != 0
									is_private: (p_mods & ast.mf_private) != 0
									is_protected: (p_mods & ast.mf_protected) != 0
									decl_file: d.file_id
									decl_node: d.node
								})
							}
						}
					}
				}
				else {}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}

	// Merge non-shadowed inherited properties before Phase 2 so `this.<baseProp>` resolves
	for bp in base_props {
		mut shadowed := false
		for op in props {
			if op.name_atom == bp.name_atom {
				shadowed = true
				break
			}
		}
		if !shadowed {
			props << bp
		}
	}

	// Own call/construct signatures take precedence over inherited signatures (`ExpectStatic` etc.)
	for bs in base_calls {
		calls << bs
	}
	for bcs in base_ctors {
		ctors << bcs
	}

	// Publish in-progress props so Phase 2 unannotated field initializers & method bodies (`this.props`, `this.state`) resolve cleanly
	c.in_progress_props[ty] = props.clone()
	for dp in deferred_props {
		prev_sf, prev_bf, prev_idx := c.enter_file(dp.file_id)
		m := dp.node
		mods := c.sf.tree.modifier_flags_of(m)
		is_priv := (mods & ast.mf_private) != 0
			|| binder.is_private_identifier_class_element_declaration(c.sf, m)
		is_prot := (mods & ast.mf_protected) != 0
		is_ro := (mods & ast.mf_readonly) != 0
		is_opt := c.is_optional_member(m)
		pname := c.sf.tree.name_of(m)
		ptxt := c.get_property_name_text(pname)
		if ptxt != '' {
			pty := c.get_type_of_property_or_accessor_decl(m)
			c.upsert_property_info(mut props, PropertyInfo{
				name_atom: c.intern_atom(ptxt)
				prop_type: pty
				write_type: pty
				is_optional: is_opt
				is_readonly: is_ro
				is_private: is_priv
				is_protected: is_prot
				is_abstract: (mods & ast.mf_abstract) != 0
				decl_file: dp.file_id
				decl_node: m
			})
			c.in_progress_props[ty] = props.clone()
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	for dm in deferred_methods {
		prev_sf, prev_bf, prev_idx := c.enter_file(dm.file_id)
		m := dm.node
		mods := c.sf.tree.modifier_flags_of(m)
		is_priv := (mods & ast.mf_private) != 0
			|| binder.is_private_identifier_class_element_declaration(c.sf, m)
		is_prot := (mods & ast.mf_protected) != 0
		is_opt := c.is_optional_member(m)
		pname := c.sf.tree.name_of(m)
		ptxt := c.get_property_name_text(pname)
		if ptxt != '' {
			sig := c.get_signature_from_declaration(m)
			mty := c.create_function_type_from_sig(sig)
			c.upsert_property_info_mode(mut props, PropertyInfo{
				name_atom: c.intern_atom(ptxt)
				prop_type: mty
				write_type: mty
				is_optional: is_opt
				is_method: true
				is_private: is_priv
				is_protected: is_prot
				decl_file: dm.file_id
				decl_node: m
			}, true)
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}

	c.in_progress_props.delete(ty)
	c.resolving_members.delete(ty)
	if incomplete_base && ty !in c.retried_incomplete_members {
		c.retried_incomplete_members[ty] = true
		return c.store.alloc_temp_members_for_cycle(props)
	}
	return c.store.publish_members(ty, props, calls, ctors, indices)
}

fn (mut c Checker) resolve_builtin_interface_members(ty mem.TypeId, name string) &ResolvedMembers {
	mut props := []PropertyInfo{}
	mut indices := []IndexInfo{}
	if name == 'Array' || name == 'ReadonlyArray' || name == 'ArrayLike' {
		tp_list := c.get_type_parameters_of_type(ty)
		elem_ty := if tp_list.len > 0 { tp_list[0] } else { c.store.any_type }
		props << PropertyInfo{
			name_atom: c.intern_atom('length')
			prop_type: c.store.number_type
			write_type: c.store.number_type
			is_readonly: name != 'Array'
		}
		if name == 'Array' {
			push_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('items'),
				elem_ty, false, true)], c.store.number_type)
			props << new_property_info(c.intern_atom('push'), c.create_function_type_from_sig(push_sig))
			pop_sig := c.alloc_simple_sig([]SignatureParam{}, c.get_optional_type(elem_ty,
				true))
			props << new_property_info(c.intern_atom('pop'), c.create_function_type_from_sig(pop_sig))
			join_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('sep'),
				c.store.string_type, true, false)], c.store.string_type)
			props << new_property_info(c.intern_atom('join'), c.create_function_type_from_sig(join_sig))
			map_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('cb'),
				c.store.any_type, false, false)], c.create_array_type(c.store.any_type,
				false))
			props << new_property_info(c.intern_atom('map'), c.create_function_type_from_sig(map_sig))
			filter_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('cb'),
				c.store.any_type, false, false)], c.create_array_type(elem_ty, false))
			props << new_property_info(c.intern_atom('filter'), c.create_function_type_from_sig(filter_sig))
			for_each_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('cb'),
				c.store.any_type, false, false)], c.store.void_type)
			props << new_property_info(c.intern_atom('forEach'), c.create_function_type_from_sig(for_each_sig))
			includes_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('val'),
				elem_ty, false, false)], c.store.boolean_type)
			props << new_property_info(c.intern_atom('includes'), c.create_function_type_from_sig(includes_sig))
		}
		indices << IndexInfo{
			key_type: c.store.number_type
			value_type: elem_ty
			is_readonly: name != 'Array'
		}
	} else if name == 'String' {
		props << PropertyInfo{
			name_atom: c.intern_atom('length')
			prop_type: c.store.number_type
			write_type: c.store.number_type
			is_readonly: true
		}
		str_fn := c.create_function_type_from_sig(c.alloc_simple_sig([
			new_signature_param(c.intern_atom('s'), c.store.any_type, true, true),
		], c.store.string_type))
		props << new_property_info(c.intern_atom('toUpperCase'), str_fn)
		props << new_property_info(c.intern_atom('toLowerCase'), str_fn)
		props << new_property_info(c.intern_atom('trim'), str_fn)
		props << new_property_info(c.intern_atom('slice'), str_fn)
		split_fn := c.create_function_type_from_sig(c.alloc_simple_sig([
			new_signature_param(c.intern_atom('sep'), c.store.any_type, true, false),
		], c.create_array_type(c.store.string_type, false)))
		props << new_property_info(c.intern_atom('split'), split_fn)
		bool_fn := c.create_function_type_from_sig(c.alloc_simple_sig([
			new_signature_param(c.intern_atom('s'), c.store.string_type, false, false),
		], c.store.boolean_type))
		props << new_property_info(c.intern_atom('includes'), bool_fn)
		props << new_property_info(c.intern_atom('startsWith'), bool_fn)
		props << new_property_info(c.intern_atom('endsWith'), bool_fn)
	} else if name == 'Number' {
		to_fixed := c.create_function_type_from_sig(c.alloc_simple_sig([
			new_signature_param(c.intern_atom('digits'), c.store.number_type, true, false),
		], c.store.string_type))
		props << new_property_info(c.intern_atom('toFixed'), to_fixed)
		props << new_property_info(c.intern_atom('toString'), to_fixed)
	} else if name == 'Promise' || name == 'PromiseLike' {
		then_fn := c.create_function_type_from_sig(c.alloc_simple_sig([
			new_signature_param(c.intern_atom('onfulfilled'), c.store.any_type, true,
				false),
		], c.store.any_type))
		props << new_property_info(c.intern_atom('then'), then_fn)
		props << new_property_info(c.intern_atom('catch'), then_fn)
	}
	return c.store.publish_members(ty, props, []mem.SignatureId{}, []mem.SignatureId{},
		indices)
}

fn (mut c Checker) get_type_of_property_or_accessor_decl(node mem.NodeId) mem.TypeId {
	t_node := c.sf.tree.type_of(node)
	if t_node != mem.nil_node_id {
		return c.get_type_from_type_node(t_node)
	}
	init := c.sf.tree.initializer_of(node)
	if init != mem.nil_node_id {
		return c.get_widened_type(c.check_expression(init))
	}
	if c.sf.kind(node) == .set_accessor {
		params := c.sf.tree.list_slice(c.sf.tree.parameters_of(node))
		if params.len > 0 {
			pt := c.sf.tree.type_of(params[0])
			if pt != mem.nil_node_id {
				return c.get_type_from_type_node(pt)
			}
		}
	}
	return c.store.any_type
}

fn (mut c Checker) get_type_from_heritage_clause_element(ht mem.NodeId) mem.TypeId {
	expr := c.sf.tree.expression_of(ht)
	if expr == mem.nil_node_id {
		return c.store.any_type
	}
	mut base_ty := mem.nil_type_id
	sym_id := c.get_resolved_symbol(expr)
	if sym_id != nil_global_symbol_id {
		sym := c.env.get_symbol(c.resolve_alias(sym_id))
		if (sym.flags & binder.sym_value) != 0 {
			val_ty := c.get_type_of_symbol(sym_id)
			ctors := c.get_construct_signatures_of_type(val_ty)
			if ctors.len > 0 && c.store.get_sig(ctors[0]).resolved_ret_type != mem.nil_type_id {
				base_ty = c.store.get_sig(ctors[0]).resolved_ret_type
			} else if (sym.flags & binder.sym_type) != 0 {
				base_ty = c.get_declared_type_of_symbol(sym_id)
			}
		} else if (sym.flags & binder.sym_type) != 0 {
			base_ty = c.get_declared_type_of_symbol(sym_id)
		}
	} else {
		val_ty := c.check_expression(expr)
		ctors := c.get_construct_signatures_of_type(val_ty)
		base_ty = if ctors.len > 0 {
			c.store.get_sig(ctors[0]).resolved_ret_type
		} else {
			val_ty
		}
	}
	if base_ty == mem.nil_type_id {
		base_ty = c.store.any_type
	}
	ta_nodes := c.sf.tree.list_slice(c.sf.tree.type_arguments_of(ht))
	if ta_nodes.len > 0 {
		mut targs := []mem.TypeId{cap: ta_nodes.len}
		for ta in ta_nodes {
			targs << c.get_type_from_type_node(ta)
		}
		d_base := c.store.get(base_ty)
		target := if d_base.kind == .type_reference && d_base.type0 != mem.nil_type_id {
			d_base.type0
		} else {
			base_ty
		}
		tp_list := c.get_type_parameters_of_type(target)
		eff_args := if tp_list.len > 0 && targs.len < tp_list.len {
			c.fill_default_type_arguments(tp_list, targs)
		} else {
			targs
		}
		return c.store.create_type_reference(target, eff_args)
	}
	tp_list0 := c.get_type_parameters_of_type(base_ty)
	if tp_list0.len > 0 && tp_list0.all(c.store.get(it).type1 != mem.nil_type_id) {
		eff_args0 := c.fill_default_type_arguments(tp_list0, []mem.TypeId{})
		return c.store.create_type_reference(base_ty, eff_args0)
	}
	return base_ty
}

fn (mut c Checker) get_type_parameters_of_type(ty mem.TypeId) []mem.TypeId {
	d := c.store.get(ty)
	if d.symbol == nil_global_symbol_id {
		return []mem.TypeId{}
	}
	sym := c.env.get_symbol(d.symbol)
	if sym.is_builtin {
		if sym.builtin_kind in ['Array', 'ReadonlyArray', 'ArrayLike', 'Promise', 'PromiseLike', 'Set', 'Iterable', 'Iterator'] {
			// Allocate a synthetic T for builtin generic interface
			if links := c.symbol_links[d.symbol] {
				if links.type_params_len > 0 {
					return c.store.type_list_slice(links.type_params_start, links.type_params_len)
				}
			}
			t_param := c.store.alloc_raw_type(TypeData{
				flags: tf_type_parameter
				kind: .type_parameter
			})
			ts, tl := c.store.alloc_type_list([t_param])
			mut links := c.symbol_links[d.symbol]
			links.type_params_start = ts
			links.type_params_len = tl
			c.symbol_links[d.symbol] = links
			return [t_param]
		}
		return []mem.TypeId{}
	}
	if sym.declarations.len == 0 {
		return []mem.TypeId{}
	}
	d0 := sym.declarations[0]
	return c.get_type_parameters_of_declaration_in_file(d0.file_id, d0.node)
}

fn (mut c Checker) get_type_parameters_of_declaration(decl mem.NodeId) []mem.TypeId {
	tp_nodes := c.sf.tree.list_slice(c.sf.tree.type_parameters_of(decl))
	if tp_nodes.len == 0 {
		return []mem.TypeId{}
	}
	mut out := []mem.TypeId{cap: tp_nodes.len}
	for tp in tp_nodes {
		sym_id := c.get_resolved_symbol(tp)
		if sym_id != nil_global_symbol_id {
			out << c.get_declared_type_of_symbol(sym_id)
		}
	}
	return out
}

fn (mut c Checker) get_type_parameters_of_declaration_in_file(fid mem.FileId, decl mem.NodeId) []mem.TypeId {
	prev_sf, prev_bf, prev_idx := c.enter_file(fid)
	res := c.get_type_parameters_of_declaration(decl)
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return res
}

fn (mut c Checker) get_index_info_from_node(node mem.NodeId) IndexInfo {
	params := c.sf.tree.list_slice(c.sf.tree.parameters_of(node))
	mut k_ty := c.store.string_type
	if params.len > 0 {
		pt := c.sf.tree.type_of(params[0])
		if pt != mem.nil_node_id {
			k_ty = c.get_type_from_type_node(pt)
		}
	}
	v_node := c.sf.tree.type_of(node)
	v_ty := if v_node != mem.nil_node_id {
		c.get_type_from_type_node(v_node)
	} else {
		c.store.any_type
	}
	return IndexInfo{
		key_type: k_ty
		value_type: v_ty
		is_readonly: binder.has_syntactic_modifier(c.sf, node, ast.mf_readonly)
		decl_file: c.sf.file_id
		decl_node: node
	}
}

pub fn (mut c Checker) get_signature_from_declaration(decl mem.NodeId) mem.SignatureId {
	return c.get_signature_from_declaration_with_ctx(decl, []SignatureParam{}, mem.nil_type_id)
}

fn (mut c Checker) get_signature_from_declaration_with_ctx(decl mem.NodeId, ctx_params []SignatureParam, ctx_ret mem.TypeId) mem.SignatureId {
	tp_list := c.get_type_parameters_of_declaration(decl)
	ts, tl := c.store.alloc_type_list(tp_list)

	param_nodes := c.sf.tree.list_slice(c.sf.tree.parameters_of(decl))
	mut sig_params := []SignatureParam{cap: param_nodes.len}
	mut this_param_ty := mem.nil_type_id
	mut this_param_name := mem.empty_atom_id
	mut min_args := u16(0)
	mut has_rest := false

	for i, pn in param_nodes {
		pv := c.sf.tree.as_parameter_decl(pn)
		pname := c.sf.tree.text_of(pv.name)
		if i == 0 && (c.sf.kind(pv.name) == .this_keyword || pname == 'this') {
			this_param_name = c.intern_atom('this')
			this_param_ty = if pv.type_node != mem.nil_node_id {
				c.get_type_from_type_node(pv.type_node)
			} else {
				c.store.any_type
			}
			continue
		}
		is_rest := pv.dot_dot_dot_token != mem.nil_node_id
		is_opt := pv.question_token != mem.nil_node_id || pv.initializer != mem.nil_node_id
		if is_rest {
			has_rest = true
		} else if !is_opt {
			min_args++
		}
		mut p_ty := mem.nil_type_id
		if pv.type_node != mem.nil_node_id {
			p_ty = c.get_type_from_type_node(pv.type_node)
		} else if pv.initializer != mem.nil_node_id {
			p_ty = c.get_widened_type(c.check_expression(pv.initializer))
		} else if i < ctx_params.len {
			p_ty = ctx_params[i].param_type
		} else {
			p_ty = c.store.any_type
		}
		sig_params << SignatureParam{
			name_atom: c.intern_atom(pname)
			symbol: c.get_resolved_symbol(pv.name)
			param_type: p_ty
			is_optional: is_opt
			is_rest: is_rest
			has_init: pv.initializer != mem.nil_node_id
		}
	}

	ps, pl := c.store.sig_params.alloc_slice(sig_params)

	// Return type & type predicate extraction
	ret_node := c.sf.tree.type_of(decl)
	mut ret_ty := mem.nil_type_id
	mut has_pred := false
	mut pred := TypePredicate{}

	if ret_node != mem.nil_node_id {
		if c.sf.kind(ret_node) == .type_predicate {
			has_pred = true
			ret_ty = c.store.boolean_type
			p_name_node := c.sf.tree.get_node_field_row(ret_node, &ast.slot_parameter_name)
			p_type_node := c.sf.tree.type_of(ret_node)
			asserts_mod := c.sf.tree.get_node_field_row(ret_node, &ast.slot_asserts_modifier)
			is_asserts := asserts_mod != mem.nil_node_id
			is_this := c.sf.kind(p_name_node) == .this_keyword
			pname_txt := c.sf.tree.text_of(p_name_node)
			mut pidx := i32(-1)
			for idx, sp in sig_params {
				if c.atom_text(sp.name_atom) == pname_txt {
					pidx = i32(idx)
					break
				}
			}
			pred = TypePredicate{
				kind: if is_asserts {
					if is_this { TypePredicateKind.asserts_this } else { TypePredicateKind.asserts_ident }
				} else {
					if is_this { TypePredicateKind.this } else { TypePredicateKind.identifier }
				}
				param_index: pidx
				param_name: c.intern_atom(pname_txt)
				target_type: if p_type_node != mem.nil_node_id {
					c.get_type_from_type_node(p_type_node)
				} else {
					mem.nil_type_id
				}
			}
			if is_asserts {
				ret_ty = c.store.void_type
			}
		} else {
			ret_ty = c.get_type_from_type_node(ret_node)
		}
	} else {
		// Infer return type from body if function has a body
		body := c.sf.tree.body_of(decl)
		if body != mem.nil_node_id {
			ret_ty = c.infer_return_type_from_body(decl, body, ctx_ret)
		} else if ctx_ret != mem.nil_type_id {
			ret_ty = ctx_ret
		} else {
			ret_ty = c.store.any_type
		}
	}

	mut sflags := sig_none
	if has_rest {
		sflags |= sig_has_rest_parameter
	}
	return c.store.alloc_signature(SignatureData{
		flags: sflags
		kind: .call
		has_type_predicate: has_pred
		min_arg_count: min_args
		file_id: c.sf.file_id
		decl_node: decl
		type_params_start: ts
		type_params_len: tl
		params_start: ps
		params_len: pl
		this_param_type: this_param_ty
		this_param_name: this_param_name
		resolved_ret_type: ret_ty
		predicate: pred
	})
}

fn (mut c Checker) infer_return_type_from_body(fn_node mem.NodeId, body mem.NodeId, ctx_ret mem.TypeId) mem.TypeId {
	is_async := binder.is_async_function(c.sf, fn_node)
	is_gen := c.sf.tree.get_node_field_row(fn_node, &ast.slot_asterisk_token) != mem.nil_node_id
	if c.sf.kind(body) != .block {
		rt := if ctx_ret != mem.nil_type_id {
			c.check_expression_with_contextual_type(body, ctx_ret)
		} else {
			c.check_expression(body)
		}
		mut eff := if ctx_ret != mem.nil_type_id {
			c.store.get_regular_type_of_literal_type(rt)
		} else {
			c.get_widened_type(rt)
		}
		if is_async {
			eff = c.unwrap_awaited_type(eff)
			return c.wrap_in_promise_type(eff)
		}
		return eff
	}
	if is_gen {
		mut yield_types := []mem.TypeId{}
		mut ret_types := []mem.TypeId{}
		c.collect_yield_types(body, mut yield_types)
		c.collect_return_types(body, mut ret_types)
		y_ty := if yield_types.len > 0 { c.get_best_common_type(yield_types) } else { c.store.never_type }
		r_ty := if ret_types.len > 0 { c.get_best_common_type(ret_types) } else { c.store.void_type }
		gname := if is_async { 'AsyncGenerator' } else { 'Generator' }
		if gid := c.env.globals[c.intern_atom(gname)] {
			gtarget := c.get_declared_type_of_symbol(gid)
			return c.store.create_type_reference(gtarget, [y_ty, r_ty, c.store.unknown_type])
		}
	}
	mut ret_types := []mem.TypeId{}
	c.collect_return_types(body, mut ret_types)
	if ret_types.len == 0 {
		if is_async {
			return c.wrap_in_promise_type(c.store.void_type)
		}
		return c.store.void_type
	}
	if is_async {
		mut unwrapped := []mem.TypeId{cap: ret_types.len}
		for rty in ret_types {
			unwrapped << c.unwrap_awaited_type(rty)
		}
		bct := c.get_best_common_type(unwrapped)
		return c.wrap_in_promise_type(bct)
	}
	bct := c.get_best_common_type(ret_types)
	return bct
}

fn (mut c Checker) collect_yield_types(node mem.NodeId, mut out []mem.TypeId) {
	if node == mem.nil_node_id {
		return
	}
	k := c.sf.kind(node)
	if k == .yield_expression {
		expr := c.sf.tree.expression_of(node)
		if expr != mem.nil_node_id {
			out << c.get_widened_type(c.check_expression(expr))
		} else {
			out << c.store.undefined_type
		}
		return
	}
	if ast.is_function_like_kind(k) {
		return
	}
	if k == .block {
		for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
			c.collect_yield_types(st, mut out)
		}
	} else if k == .expression_statement {
		c.collect_yield_types(c.sf.tree.expression_of(node), mut out)
	} else if k == .if_statement {
		c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_then_statement), mut out)
		c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_else_statement), mut out)
	}
}

fn (mut c Checker) get_yield_star_return_type(expr_ty mem.TypeId) mem.TypeId {
	if expr_ty == mem.nil_type_id || (c.store.flags(expr_ty) & tf_any) != 0 {
		return c.store.any_type
	}
	d := c.store.get(expr_ty)
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		t_sym := c.store.get(d.type0).symbol
		if t_sym != nil_global_symbol_id {
			tname := c.env.get_symbol(t_sym).name
			args := c.store.type_list_slice(d.scalar0, d.scalar1)
			if tname in ['Generator', 'AsyncGenerator', 'Iterator', 'AsyncIterator', 'IteratorObject']
				&& args.len >= 2 {
				return args[1]
			}
		}
	}
	for iter_name in ['[Symbol.asyncIterator]', '[Symbol.iterator]'] {
		if prop := c.get_property_of_type(expr_ty, c.intern_atom(iter_name)) {
			csigs := c.get_call_signatures_of_type(prop.prop_type)
			if csigs.len > 0 {
				gen_ty := c.store.get_sig(csigs[0]).resolved_ret_type
				if gen_ty != expr_ty && gen_ty != mem.nil_type_id {
					return c.get_yield_star_return_type(gen_ty)
				}
			}
		}
	}
	if next_prop := c.get_property_of_type(expr_ty, c.intern_atom('next')) {
		nsigs := c.get_call_signatures_of_type(next_prop.prop_type)
		if nsigs.len > 0 {
			res_ty := c.unwrap_awaited_type(c.store.get_sig(nsigs[0]).resolved_ret_type)
			if (c.store.flags(res_ty) & tf_union) != 0 {
				for m in c.get_union_members(res_ty) {
					if dp := c.get_property_of_type(m, c.intern_atom('done')) {
						if dp.prop_type == c.store.true_type || dp.prop_type == c.store.regular_true_type {
							if vp := c.get_property_of_type(m, c.intern_atom('value')) {
								return vp.prop_type
							}
						}
					}
				}
			}
		}
	}
	return c.store.any_type
}

fn (mut c Checker) collect_return_types(node mem.NodeId, mut out []mem.TypeId) {
	if node == mem.nil_node_id {
		return
	}
	k := c.sf.kind(node)
	if k == .return_statement {
		expr := c.sf.tree.expression_of(node)
		if expr != mem.nil_node_id {
			out << c.get_widened_type(c.check_expression(expr))
		} else {
			out << c.store.undefined_type
		}
		return
	}
	// Do not descend into nested functions
	if ast.is_function_like_kind(k) {
		return
	}
	if k == .block {
		for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
			c.collect_return_types(st, mut out)
		}
	} else if k == .if_statement {
		c.collect_return_types(c.sf.tree.get_node_field_row(node, &ast.slot_then_statement),
			mut out)
		c.collect_return_types(c.sf.tree.get_node_field_row(node, &ast.slot_else_statement),
			mut out)
	} else if k == .try_statement {
		c.collect_return_types(c.sf.tree.get_node_field_row(node, &ast.slot_try_block),
			mut out)
		cc := c.sf.tree.get_node_field_row(node, &ast.slot_catch_clause)
		if cc != mem.nil_node_id {
			c.collect_return_types(c.sf.tree.get_node_field_row(cc, &ast.slot_block),
				mut out)
		}
		c.collect_return_types(c.sf.tree.get_node_field_row(node, &ast.slot_finally_block),
			mut out)
	}
}

fn (mut c Checker) wrap_in_promise_type(inner mem.TypeId) mem.TypeId {
	if gid := c.env.globals[c.intern_atom('Promise')] {
		ptarget := c.get_declared_type_of_symbol(gid)
		return c.store.create_type_reference(ptarget, [inner])
	}
	return inner
}

// ── Member & Signature Lookups ────────────────────────────────────────────────

pub fn (mut c Checker) get_property_of_type(ty mem.TypeId, atom mem.AtomId) ?PropertyInfo {
	if ty == mem.nil_type_id || atom == mem.empty_atom_id {
		return none
	}
	if props := c.in_progress_props[ty] {
		for p in props {
			if p.name_atom == atom {
				return p
			}
		}
		return none
	}
	f := c.store.flags(ty)
	if (f & tf_primitive) != 0 {
		app := c.get_apparent_type(ty)
		if app != ty {
			return c.get_property_of_type(app, atom)
		}
		return none
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		if d.scalar1 == 0 {
			return none
		}
		first_p := c.get_property_of_type(c.store.type_list_at(d.scalar0), atom) or {
			return none
		}
		if d.scalar1 == 1 {
			return first_p
		}
		mut ptypes := []mem.TypeId{cap: int(d.scalar1)}
		mut wtypes := []mem.TypeId{cap: int(d.scalar1)}
		ptypes << first_p.prop_type
		wtypes << first_p.write_type
		mut is_opt := first_p.is_optional
		mut any_ro := first_p.is_readonly
		for i in 1 .. d.scalar1 {
			op := c.get_property_of_type(c.store.type_list_at(d.scalar0 + i), atom) or {
				return none
			}
			ptypes << op.prop_type
			wtypes << op.write_type
			if op.is_optional {
				is_opt = true
			}
			if op.is_readonly {
				any_ro = true
			}
		}
		return PropertyInfo{
			name_atom: atom
			prop_type: c.get_union_type(ptypes)
			write_type: c.get_union_type(wtypes)
			is_optional: is_opt
			is_readonly: any_ro
		}
	}
	if (f & tf_structured_type) == 0 {
		return none
	}
	rm := c.resolve_structured_type_members(ty)
	if prop := c.store.find_property(rm.props_start, rm.props_len, atom) {
		return prop
	}
	if rm.call_sigs_len > 0 || rm.ctor_sigs_len > 0 {
		fn_sym := c.env.lookup_global('Function')
		if fn_sym != nil_global_symbol_id {
			fn_ty := c.get_declared_type_of_symbol(fn_sym)
			if fn_ty != ty && fn_ty != mem.nil_type_id {
				fn_rm := c.resolve_structured_type_members(fn_ty)
				if fn_prop := c.store.find_property(fn_rm.props_start, fn_rm.props_len, atom) {
					return fn_prop
				}
			}
		}
	}
	return none
}

pub fn (mut c Checker) get_index_type_of_type_by_kind(ty mem.TypeId, kind IndexKind) ?mem.TypeId {
	if ty == mem.nil_type_id || (c.store.flags(ty) & (tf_object | tf_intersection)) == 0 {
		return none
	}
	rm := c.resolve_structured_type_members(ty)
	if kind == .string && rm.has_string_index {
		return rm.string_index_ty
	}
	if kind == .number && rm.has_number_index {
		return rm.number_index_ty
	}
	return none
}

pub fn (mut c Checker) has_string_index_signature(ty mem.TypeId) bool {
	return c.get_index_type_of_type_by_kind(ty, .string) != none
}

pub fn (mut c Checker) get_call_signatures_of_type(ty mem.TypeId) []mem.SignatureId {
	if ty == mem.nil_type_id {
		return []mem.SignatureId{}
	}
	d := c.store.get(ty)
	if (d.flags & tf_union) != 0 {
		if d.scalar1 == 0 {
			return []mem.SignatureId{}
		}
		mut sigs := []mem.SignatureId{}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			ms := c.get_call_signatures_of_type(m)
			if ms.len == 0 {
				return []mem.SignatureId{}
			}
			for s in ms {
				sigs << s
			}
		}
		return sigs
	}
	if (d.flags & (tf_object | tf_intersection)) == 0 {
		return []mem.SignatureId{}
	}
	rm := c.resolve_structured_type_members(ty)
	return c.store.sig_list_slice(rm.call_sigs_start, rm.call_sigs_len)
}

pub fn (mut c Checker) get_construct_signatures_of_type(ty mem.TypeId) []mem.SignatureId {
	if ty == mem.nil_type_id || (c.store.flags(ty) & (tf_object | tf_intersection)) == 0 {
		return []mem.SignatureId{}
	}
	rm := c.resolve_structured_type_members(ty)
	return c.store.sig_list_slice(rm.ctor_sigs_start, rm.ctor_sigs_len)
}
