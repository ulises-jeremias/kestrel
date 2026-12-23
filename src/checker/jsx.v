module checker

import ast
import binder
import mem

pub fn (mut c Checker) check_jsx_element(node mem.NodeId) mem.TypeId {
	opening := c.sf.tree.get_node_field_row(node, &ast.slot_opening_element)
	closing := c.sf.tree.get_node_field_row(node, &ast.slot_closing_element)
	children := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_children))
	return c.check_jsx_opening_like_element(opening, closing, children)
}

pub fn (mut c Checker) check_jsx_self_closing_element(node mem.NodeId) mem.TypeId {
	return c.check_jsx_opening_like_element(node, mem.nil_node_id, []mem.NodeId{})
}

pub fn (mut c Checker) check_jsx_fragment(node mem.NodeId) mem.TypeId {
	children := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_children))
	c.check_jsx_children(children)
	jsx_elem := c.get_jsx_element_type()
	if jsx_elem != mem.nil_type_id {
		return jsx_elem
	}
	return c.store.any_type
}

fn (mut c Checker) check_jsx_opening_like_element(opening mem.NodeId, closing mem.NodeId, children []mem.NodeId) mem.TypeId {
	if opening == mem.nil_node_id {
		return c.store.any_type
	}
	tag_name := c.sf.tree.get_node_field_row(opening, &ast.slot_tag_name)
	attrs_node := c.sf.tree.get_node_field_row(opening, &ast.slot_attributes)
	type_args_list := c.sf.tree.type_arguments_of(opening)
	type_arg_nodes := c.sf.tree.list_slice(type_args_list)
	mut explicit_targs := []mem.TypeId{cap: type_arg_nodes.len}
	for ta in type_arg_nodes {
		explicit_targs << c.get_type_from_type_node(ta)
	}

	is_intrinsic := c.is_intrinsic_jsx_name(tag_name)
	mut props_type := mem.nil_type_id
	mut sfc_sig_id := mem.nil_signature_id
	mut sfc_has_tp := false
	mut result_type := c.get_jsx_element_type()
	if result_type == mem.nil_type_id {
		result_type = c.store.any_type
	}

	if is_intrinsic {
		tag_text := c.get_jsx_tag_name_text(tag_name)
		intrinsic_elems := c.get_jsx_intrinsic_elements_type()
		if intrinsic_elems != mem.nil_type_id {
			atom := c.intern_atom(tag_text)
			if prop := c.get_property_of_type(intrinsic_elems, atom) {
				props_type = prop.prop_type
			} else if idx_ty := c.get_index_type_of_type_by_kind(intrinsic_elems, .string) {
				props_type = idx_ty
			} else {
				c.error_at_node(tag_name, 2339, tag_text, 'JSX.IntrinsicElements')
				props_type = c.store.any_type
			}
		} else if c.env.options.jsx == .none_ {
			c.error_at_node(opening, 17004)
			props_type = c.store.any_type
		} else {
			// No JSX.IntrinsicElements declared in scope
			c.error_at_node(opening, 7026, 'IntrinsicElements')
			if c.env.options.jsx == .react
				&& c.env.lookup_global('React') == nil_global_symbol_id
				&& c.resolve_name(tag_name, 'React', binder.sym_value | binder.sym_alias) == nil_global_symbol_id {
				c.error_at_node(tag_name, 2874, 'React')
			}
			if closing != mem.nil_node_id {
				c.error_at_node(closing, 7026, 'IntrinsicElements')
			}
			props_type = c.store.any_type
		}
	} else {
		// Component (Function or Class)
		tag_ty := c.check_expression(tag_name)
		if (c.store.flags(tag_ty) & tf_any) != 0 {
			props_type = c.store.any_type
		} else {
			call_sigs := c.get_call_signatures_of_type(tag_ty)
			ctor_sigs := c.get_construct_signatures_of_type(tag_ty)
			if call_sigs.len > 0 {
				sig := c.store.get_sig(call_sigs[0])
				mut eff_sig := *sig
				tp_list := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
				if tp_list.len > 0 && explicit_targs.len > 0 {
					mapper := c.store.create_type_mapper(tp_list, explicit_targs)
					inst := c.instantiate_signature(call_sigs[0], mapper)
					eff_sig = *c.store.get_sig(inst)
				} else if tp_list.len > 0 {
					sfc_sig_id = call_sigs[0]
					sfc_has_tp = true
				}
				params := c.store.sig_param_slice(eff_sig.params_start, eff_sig.params_len)
				if params.len > 0 {
					props_type = params[0].param_type
				} else {
					props_type = c.create_empty_object_type()
				}
				if eff_sig.resolved_ret_type != mem.nil_type_id {
					// Check return type is valid JSX element if JSX.Element exists
					if result_type != c.store.any_type {
						// Allow ReactNode / JSX.Element / null / string / number etc.
						_ = eff_sig.resolved_ret_type
					}
				}
			} else if ctor_sigs.len > 0 {
				sig := c.store.get_sig(ctor_sigs[0])
				instance_ty := sig.resolved_ret_type
				attr_prop_name := c.get_jsx_element_attributes_property_name()
				if attr_prop_name != '' && instance_ty != mem.nil_type_id {
					if prop := c.get_property_of_type(instance_ty, c.intern_atom(attr_prop_name)) {
						props_type = prop.prop_type
					}
				}
				if props_type == mem.nil_type_id {
					params := c.store.sig_param_slice(sig.params_start, sig.params_len)
					if params.len > 0 {
						props_type = params[0].param_type
					} else {
						props_type = c.create_empty_object_type()
					}
				}
			} else {
				c.error_at_node(tag_name, 2604, c.type_to_string(tag_ty))
				props_type = c.store.any_type
			}
		}
	}

	// Build attribute object type and check against props_type
	attr_res := c.check_jsx_attributes(attrs_node, props_type)
	children_ty := c.check_jsx_children(children)
	mut full_attrs := attr_res.props.clone()
	if children.len > 0 && children_ty != mem.nil_type_id {
		children_atom := c.intern_atom('children')
		if !full_attrs.any(it.name_atom == children_atom) {
			full_attrs << new_property_info(children_atom, children_ty)
		}
	}
	if props_type != mem.nil_type_id && (c.store.flags(props_type) & tf_any) == 0 && !attr_res.has_any_spread {
		obj_flags := if attr_res.has_spread { of_object_literal } else { of_object_literal | of_fresh_literal }
		provided_obj := c.create_anonymous_object_type(full_attrs, []mem.SignatureId{},
			[]mem.SignatureId{}, []IndexInfo{}, obj_flags)
		if sfc_has_tp && sfc_sig_id != mem.nil_signature_id {
			sig := c.store.get_sig(sfc_sig_id)
			tp_list := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
			mut inf_ctx := c.create_inference_context(tp_list)
			c.infer_types(mut inf_ctx, provided_obj, props_type, false, 0)
			inferred := c.get_inferred_types(mut inf_ctx)
			mapper := c.store.create_type_mapper(tp_list, inferred)
			inst_sig := c.instantiate_signature(sfc_sig_id, mapper)
			isig := c.store.get_sig(inst_sig)
			iparams := c.store.sig_param_slice(isig.params_start, isig.params_len)
			if iparams.len > 0 {
				props_type = iparams[0].param_type
			}
			if isig.resolved_ret_type != mem.nil_type_id && result_type == c.store.any_type {
				result_type = isig.resolved_ret_type
			}
		}
		// Merge JSX.IntrinsicAttributes (e.g. `key`) into expected props if available
		target_props := c.merge_jsx_intrinsic_attributes(props_type)
		c.check_type_assignable_to(provided_obj, target_props, tag_name)
	}
	return result_type
}

fn (c &Checker) is_intrinsic_jsx_name(tag_name mem.NodeId) bool {
	k := c.sf.kind(tag_name)
	if k == .jsx_namespaced_name {
		return true
	}
	if k == .identifier {
		txt := c.sf.tree.identifier_text(tag_name)
		if txt.len > 0 {
			ch := txt[0]
			return (ch >= `a` && ch <= `z`) || ch == `_`
		}
	}
	return false
}

fn (c &Checker) get_jsx_tag_name_text(tag_name mem.NodeId) string {
	k := c.sf.kind(tag_name)
	if k == .identifier {
		return c.sf.tree.identifier_text(tag_name)
	}
	if k == .jsx_namespaced_name {
		ns := c.sf.tree.text_of(c.sf.tree.get_node_field_row(tag_name, &ast.slot_namespace))
		nm := c.sf.tree.text_of(c.sf.tree.name_of(tag_name))
		return '${ns}:${nm}'
	}
	return c.sf.tree.text_of(tag_name)
}

struct JsxAttrCheckResult {
	props          []PropertyInfo
	has_spread     bool
	has_any_spread bool
}

fn (mut c Checker) check_jsx_attributes(attrs_node mem.NodeId, expected_props mem.TypeId) JsxAttrCheckResult {
	if attrs_node == mem.nil_node_id {
		return JsxAttrCheckResult{}
	}
	props_list := c.sf.tree.list_slice(c.sf.tree.properties_of(attrs_node))
	mut out := []PropertyInfo{cap: props_list.len}
	mut has_spread := false
	mut has_any_spread := false
	for attr in props_list {
		ak := c.sf.kind(attr)
		if ak == .jsx_attribute {
			name_node := c.sf.tree.name_of(attr)
			init := c.sf.tree.initializer_of(attr)
			aname := c.get_jsx_tag_name_text(name_node)
			atom := c.intern_atom(aname)
			mut val_ty := c.store.true_type
			if init != mem.nil_node_id {
				mut ctx_ty := mem.nil_type_id
				if expected_props != mem.nil_type_id && (c.store.flags(expected_props) & tf_any) == 0 {
					if p := c.get_property_of_type(expected_props, atom) {
						ctx_ty = p.prop_type
					}
				}
				if c.sf.kind(init) == .jsx_expression {
					expr := c.sf.tree.expression_of(init)
					if expr != mem.nil_node_id {
						val_ty = if ctx_ty != mem.nil_type_id {
							c.check_expression_with_contextual_type(expr, ctx_ty)
						} else {
							c.check_expression(expr)
						}
					}
				} else {
					val_ty = c.check_expression(init)
				}
			}
			out << PropertyInfo{
				name_atom: atom
				prop_type: val_ty
				write_type: val_ty
				decl_file: c.sf.file_id
				decl_node: attr
			}
		} else if ak == .jsx_spread_attribute {
			has_spread = true
			expr := c.sf.tree.expression_of(attr)
			sp_ty := c.check_expression(expr)
			spf := c.store.flags(sp_ty)
			if (spf & tf_any) != 0 {
				has_any_spread = true
			} else if (spf & (tf_object | tf_intersection)) != 0 {
				rm := c.resolve_structured_type_members(sp_ty)
				for sp_prop in c.store.prop_slice(rm.props_start, rm.props_len) {
					out << sp_prop
				}
			} else if (spf & (tf_type_parameter | tf_indexed_access | tf_conditional)) != 0 {
				has_any_spread = true
			}
		}
	}
	return JsxAttrCheckResult{
		props: out
		has_spread: has_spread
		has_any_spread: has_any_spread
	}
}

fn (mut c Checker) check_jsx_children(children []mem.NodeId) mem.TypeId {
	if children.len == 0 {
		return mem.nil_type_id
	}
	mut child_types := []mem.TypeId{}
	for ch in children {
		ck := c.sf.kind(ch)
		match ck {
			.jsx_text {
				child_types << c.store.string_type
			}
			.jsx_text_all_white_spaces {}
			.jsx_expression {
				expr := c.sf.tree.expression_of(ch)
				if expr != mem.nil_node_id {
					child_types << c.check_expression(expr)
				}
			}
			.jsx_element, .jsx_self_closing_element, .jsx_fragment {
				child_types << c.check_expression(ch)
			}
			else {}
		}
	}
	if child_types.len == 0 {
		return mem.nil_type_id
	}
	if child_types.len == 1 {
		return child_types[0]
	}
	return c.create_array_type(c.get_union_type(child_types), false)
}

fn (mut c Checker) get_jsx_namespace_symbol() GlobalSymbolId {
	jsx_sym := c.env.lookup_global('JSX')
	if jsx_sym != nil_global_symbol_id {
		return c.resolve_alias(jsx_sym)
	}
	jsx_atom := c.intern_atom('JSX')
	mut candidates := []string{}
	if c.env.options.react_namespace != '' {
		candidates << c.env.options.react_namespace
	}
	candidates << 'React'
	for cname in candidates {
		if !isnil(c.sf) {
			stmts := c.sf.statement_nodes()
			if stmts.len > 0 {
				lsym := c.resolve_name(stmts[0], cname, binder.sym_namespace | binder.sym_value | binder.sym_alias)
				if lsym != nil_global_symbol_id {
					resolved_r := c.resolve_alias(lsym)
					if jid := c.env.symbols[resolved_r].exports[jsx_atom] {
						return c.resolve_alias(jid)
					}
					exp_eq_atom := c.intern_atom('export=')
					if eq := c.env.symbols[resolved_r].exports[exp_eq_atom] {
						req := c.resolve_alias(eq)
						if jid := c.env.symbols[req].exports[jsx_atom] {
							return c.resolve_alias(jid)
						}
					}
				}
			}
		}
		if rsym := c.env.globals[c.intern_atom(cname)] {
			resolved_r := c.resolve_alias(rsym)
			if jid := c.env.symbols[resolved_r].exports[jsx_atom] {
				return c.resolve_alias(jid)
			}
			exp_eq_atom := c.intern_atom('export=')
			if eq := c.env.symbols[resolved_r].exports[exp_eq_atom] {
				req := c.resolve_alias(eq)
				if jid := c.env.symbols[req].exports[jsx_atom] {
					return c.resolve_alias(jid)
				}
			}
		}
	}
	// Check `jsxImportSource` runtime, `react/jsx-runtime`, `react/jsx-dev-runtime`, or `react` module exports for `JSX`
	mut mod_names := []string{}
	if c.env.options.jsx_import_source != '' {
		mod_names << '${c.env.options.jsx_import_source}/jsx-runtime'
		mod_names << '${c.env.options.jsx_import_source}/jsx-dev-runtime'
		mod_names << c.env.options.jsx_import_source
	}
	mod_names << 'react/jsx-runtime'
	mod_names << 'react/jsx-dev-runtime'
	mod_names << 'react'
	for mod_name in mod_names {
		amb := c.env.lookup_ambient_module(mod_name)
		if amb != nil_global_symbol_id {
			if jid := c.env.symbols[amb].exports[jsx_atom] {
				return c.resolve_alias(jid)
			}
			exp_eq_atom := c.intern_atom('export=')
			if eq := c.env.symbols[amb].exports[exp_eq_atom] {
				req := c.resolve_alias(eq)
				if jid := c.env.symbols[req].exports[jsx_atom] {
					return c.resolve_alias(jid)
				}
			}
		}
		if !isnil(c.sf) {
			target_fid := c.env.resolve_import_node(c.sf.file_id, mem.nil_node_id, mod_name)
			if target_fid != mem.nil_file_id {
				t_idx := c.env.file_index(target_fid)
				if t_idx >= 0 && c.env.module_symbols[t_idx] != nil_global_symbol_id {
					msym := c.env.module_symbols[t_idx]
					if jid := c.env.symbols[msym].exports[jsx_atom] {
						return c.resolve_alias(jid)
					}
					exp_eq_atom := c.intern_atom('export=')
					if eq := c.env.symbols[msym].exports[exp_eq_atom] {
						req := c.resolve_alias(eq)
						if jid := c.env.symbols[req].exports[jsx_atom] {
							return c.resolve_alias(jid)
						}
					}
				}
			}
		}
	}
	return nil_global_symbol_id
}

fn (mut c Checker) get_jsx_namespace_member_type(member_name string) mem.TypeId {
	jsx_sym := c.get_jsx_namespace_symbol()
	if jsx_sym == nil_global_symbol_id {
		return mem.nil_type_id
	}
	atom := c.intern_atom(member_name)
	if mid := c.env.symbols[jsx_sym].exports[atom] {
		return c.get_declared_type_of_symbol(mid)
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_jsx_element_type() mem.TypeId {
	return c.get_jsx_namespace_member_type('Element')
}

fn (mut c Checker) get_jsx_intrinsic_elements_type() mem.TypeId {
	return c.get_jsx_namespace_member_type('IntrinsicElements')
}

fn (mut c Checker) get_jsx_element_attributes_property_name() string {
	ty := c.get_jsx_namespace_member_type('ElementAttributesProperty')
	if ty == mem.nil_type_id {
		return ''
	}
	rm := c.resolve_structured_type_members(ty)
	props := c.store.prop_slice(rm.props_start, rm.props_len)
	if props.len > 0 {
		return c.atom_text(props[0].name_atom)
	}
	return ''
}

fn (mut c Checker) merge_jsx_intrinsic_attributes(props_ty mem.TypeId) mem.TypeId {
	ia := c.get_jsx_namespace_member_type('IntrinsicAttributes')
	if ia != mem.nil_type_id {
		return c.get_intersection_type([props_ty, ia])
	}
	return props_ty
}
