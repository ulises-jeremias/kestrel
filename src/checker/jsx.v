module checker

import ast
import binder
import mem

pub fn (mut c Checker) check_jsx_element(node mem.NodeId) mem.TypeId {
	opening := c.sf.tree.get_node_field_row(node, &ast.slot_opening_element)
	closing := c.sf.tree.get_node_field_row(node, &ast.slot_closing_element)
	children_list := c.sf.tree.get_list_field_row(node, &ast.slot_children)
	return c.check_jsx_opening_like_element(opening, closing, children_list)
}

pub fn (mut c Checker) check_jsx_self_closing_element(node mem.NodeId) mem.TypeId {
	return c.check_jsx_opening_like_element(node, mem.nil_node_id, mem.nil_node_list_id)
}

pub fn (mut c Checker) check_jsx_fragment(node mem.NodeId) mem.TypeId {
	children_list := c.sf.tree.get_list_field_row(node, &ast.slot_children)
	c.check_jsx_children(children_list)
	jsx_elem := c.get_jsx_element_type()
	if jsx_elem != mem.nil_type_id {
		return jsx_elem
	}
	return c.store.any_type
}

fn (mut c Checker) check_jsx_opening_like_element(opening mem.NodeId, closing mem.NodeId, children_list mem.NodeListId) mem.TypeId {
	if opening == mem.nil_node_id {
		return c.store.any_type
	}
	tag_name := c.sf.tree.get_node_field_row(opening, &ast.slot_tag_name)
	attrs_node := c.sf.tree.get_node_field_row(opening, &ast.slot_attributes)
	type_args_list := c.sf.tree.type_arguments_of(opening)
	ta_len := if type_args_list != mem.nil_node_list_id {
		c.sf.tree.list_len(type_args_list)
	} else {
		0
	}
	mut explicit_targs := if ta_len > 0 { []mem.TypeId{cap: ta_len} } else { []mem.TypeId{} }
	defer {
		if ta_len > 0 {
			unsafe {
				explicit_targs.free()
			}
		}
	}
	for tai in 0 .. ta_len {
		explicit_targs << c.get_type_from_type_node(c.sf.tree.list_at(type_args_list, tai))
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
		intrinsic_elems := c.get_jsx_intrinsic_elements_type()
		if intrinsic_elems != mem.nil_type_id {
			atom := if c.sf.kind(tag_name) == .identifier {
				ta := c.sf.tree.identifier_atom(tag_name)
				if ta != mem.empty_atom_id {
					ta
				} else {
					c.intern_atom(c.get_jsx_tag_name_text(tag_name))
				}
			} else {
				c.intern_atom(c.get_jsx_tag_name_text(tag_name))
			}
			ikey := (u64(u32(intrinsic_elems)) << 32) | u64(u32(atom))
			if cached := c.jsx_intrinsic_cache.get(ikey) {
				props_type = cached
			} else if prop := c.get_property_of_type(intrinsic_elems, atom) {
				props_type = prop.prop_type
				c.jsx_intrinsic_cache.set(ikey, props_type)
			} else if idx_ty := c.get_index_type_of_type_by_kind(intrinsic_elems, .string) {
				props_type = idx_ty
				c.jsx_intrinsic_cache.set(ikey, props_type)
			} else if c.can_emit_diag() {
				c.error_at_node(tag_name, 2339, c.get_jsx_tag_name_text(tag_name), 'JSX.IntrinsicElements')
				props_type = c.store.any_type
			} else {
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
		} else if explicit_targs.len == 0 && c.jsx_comp_props_cache.contains(u64(tag_ty)) {
			props_type = c.jsx_comp_props_cache.get(u64(tag_ty)) or { c.store.any_type }
		} else {
			tag_f := c.store.flags(tag_ty)
			if (tag_f & tf_string_literal) != 0 {
				intrinsic_elems := c.get_jsx_intrinsic_elements_type()
				if intrinsic_elems != mem.nil_type_id {
					atom := mem.AtomId(c.store.get(tag_ty).scalar0)
					if prop := c.get_property_of_type(intrinsic_elems, atom) {
						props_type = prop.prop_type
					} else if idx_ty := c.get_index_type_of_type_by_kind(intrinsic_elems, .string) {
						props_type = idx_ty
					}
				}
				if props_type == mem.nil_type_id {
					props_type = c.store.any_type
				}
			} else {
				mut handled_union_tag := false
				mut eff_tag_ty := tag_ty
				mut eff_tag_f := tag_f
				if (tag_f & tf_type_parameter) != 0 {
					con := c.get_base_constraint_of_type(tag_ty)
					if con != mem.nil_type_id && con != tag_ty {
						eff_tag_ty = con
						eff_tag_f = c.store.flags(con)
					}
				}
				if (eff_tag_f & tf_union) != 0 {
					raw_members := c.get_union_members(eff_tag_ty)
					mut members := []mem.TypeId{cap: raw_members.len}
					for rm_m in raw_members {
						if (c.store.flags(rm_m) & tf_type_parameter) != 0 {
							mcon := c.get_base_constraint_of_type(rm_m)
							if mcon != mem.nil_type_id && mcon != rm_m {
								if (c.store.flags(mcon) & tf_union) != 0 {
									for sm in c.get_union_members(mcon) {
										members << sm
									}
								} else {
									members << mcon
								}
								continue
							}
						}
						members << rm_m
					}
					intrinsic_elems := c.get_jsx_intrinsic_elements_type()
					mut all_valid := members.len > 0
					mut collected_props := []mem.TypeId{}
					mut str_count := 0
					for m in members {
						mf := c.store.flags(m)
						if (mf & tf_string_literal) != 0 {
							str_count++
							if intrinsic_elems != mem.nil_type_id && str_count <= 16 {
								atom := mem.AtomId(c.store.get(m).scalar0)
								if prop := c.get_property_of_type(intrinsic_elems, atom) {
									collected_props << prop.prop_type
								}
							}
						} else if (mf & tf_any) != 0 {
							collected_props << c.store.any_type
						} else {
							mc := c.get_call_signatures_of_type(m)
							mk := c.get_construct_signatures_of_type(m)
							if mc.len > 0 {
								ms := c.store.get_sig(mc[0])
								if ms.params_len > 0 {
									collected_props << c.get_sig_param_type_raw(mc[0], 0)
								}
							} else if mk.len > 0 {
								ms := c.store.get_sig(mk[0])
								if ms.params_len > 0 {
									collected_props << c.get_sig_param_type_raw(mk[0], 0)
								}
							} else if (mf & tf_string) == 0 {
								all_valid = false
								break
							}
						}
					}
					if all_valid && (str_count > 0 || collected_props.len > 0) {
						handled_union_tag = true
						if str_count > 16 || collected_props.len == 0 {
							props_type = c.store.any_type
						} else if collected_props.len == 1 {
							props_type = collected_props[0]
						} else {
							props_type = c.get_intersection_type(collected_props)
						}
						if explicit_targs.len == 0 && props_type != mem.nil_type_id {
							c.jsx_comp_props_cache.set(u64(tag_ty), props_type)
						}
					}
					unsafe {
						members.free()
						collected_props.free()
					}
				}
				if !handled_union_tag {
					call_sigs := c.get_call_signatures_of_type(tag_ty)
					ctor_sigs := c.get_construct_signatures_of_type(tag_ty)
					if call_sigs.len > 0 {
						mut eff_sig_id := call_sigs[0]
						sig := c.store.get_sig(call_sigs[0])
						mut eff_sig := *sig
						if sig.type_params_len > 0 && explicit_targs.len > 0 {
							tp_list := c.store.type_list_slice(sig.type_params_start,
								sig.type_params_len)
							mapper := c.store.create_type_mapper(tp_list, explicit_targs)
							eff_sig_id = c.instantiate_signature(call_sigs[0], mapper)
							eff_sig = *c.store.get_sig(eff_sig_id)
						} else if sig.type_params_len > 0 {
							sfc_sig_id = call_sigs[0]
							sfc_has_tp = true
						}
						if eff_sig.params_len > 0 {
							props_type = c.get_sig_param_type_raw(eff_sig_id, 0)
						} else {
							props_type = c.create_empty_object_type()
						}
						if !sfc_has_tp && explicit_targs.len == 0 && props_type != mem.nil_type_id {
							c.jsx_comp_props_cache.set(u64(tag_ty), props_type)
						}
					} else if ctor_sigs.len > 0 {
						sig := c.store.get_sig(ctor_sigs[0])
						instance_ty := c.get_sig_ret_type(ctor_sigs[0])
						attr_prop_atom := c.get_jsx_element_attributes_property_atom()
						if attr_prop_atom != mem.empty_atom_id && instance_ty != mem.nil_type_id {
							if prop := c.get_property_of_type(instance_ty, attr_prop_atom) {
								props_type = prop.prop_type
							}
						}
						if props_type == mem.nil_type_id {
							if sig.params_len > 0 {
								props_type = c.get_sig_param_type_raw(ctor_sigs[0], 0)
							} else {
								props_type = c.create_empty_object_type()
							}
						}
						if explicit_targs.len == 0 && props_type != mem.nil_type_id {
							c.jsx_comp_props_cache.set(u64(tag_ty), props_type)
						}
					} else {
						if c.can_emit_diag() {
							c.error_at_node(tag_name, 2604, c.type_to_string(tag_ty))
						}
						props_type = c.store.any_type
					}
				}
			}
		}
	}

	// Build attribute object type and check against props_type
	mut attr_res := c.check_jsx_attributes(attrs_node, props_type)
	defer {
		unsafe {
			attr_res.props.free()
		}
	}
	children_ty := c.check_jsx_children(children_list)
	children_len := if children_list != mem.nil_node_list_id {
		c.sf.tree.list_len(children_list)
	} else {
		0
	}
	if children_len > 0 && children_ty != mem.nil_type_id {
		children_atom := c.intern_atom('children')
		if !attr_res.props.any(it.name_atom == children_atom) {
			attr_res.props << new_property_info(children_atom, children_ty)
		}
	}
	if props_type != mem.nil_type_id && (c.store.flags(props_type) & tf_any) == 0 && !attr_res.has_any_spread {
		if !sfc_has_tp {
			target_props := c.merge_jsx_intrinsic_attributes(props_type)
			tpf := c.store.flags(target_props)
			if (tpf & (tf_object | tf_intersection)) != 0 {
				tm := c.resolve_structured_type_members(target_props)
				if !tm.has_required_prop && tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0
					&& tm.indices_len == 0 && tm.props_len > 0 {
					if c.check_jsx_attrs_direct(attr_res.props, attr_res.has_spread, target_props,
						tm, tag_name) {
						return result_type
					}
					return result_type
				}
			}
		}
		obj_flags := if attr_res.has_spread {
			of_object_literal | of_jsx_attributes
		} else {
			of_object_literal | of_fresh_literal | of_jsx_attributes
		}
		provided_obj := c.create_anonymous_object_type(attr_res.props,
			empty_view[mem.SignatureId](), empty_view[mem.SignatureId](), empty_view[IndexInfo](),
			obj_flags)
		if sfc_has_tp && sfc_sig_id != mem.nil_signature_id {
			sig := c.store.get_sig(sfc_sig_id)
			tp_list := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
			mut inf_ctx := c.acquire_inference_context(tp_list)
			c.infer_types(mut inf_ctx, provided_obj, props_type, false, 0)
			inferred := c.get_inferred_types(mut inf_ctx)
			c.release_inference_context(mut inf_ctx)
			mapper := c.store.create_type_mapper(tp_list, inferred)
			unsafe {
				inferred.free()
			}
			inst_sig := c.instantiate_signature(sfc_sig_id, mapper)
			isig := c.store.get_sig(inst_sig)
			if isig.params_len > 0 {
				props_type = c.get_sig_param_type_raw(inst_sig, 0)
			}
			isig_ret := c.get_sig_ret_type(inst_sig)
			if isig_ret != mem.nil_type_id && result_type == c.store.any_type {
				result_type = isig_ret
			}
		}
		// Merge JSX.IntrinsicAttributes (e.g. `key`) into expected props if available
		target_props := c.merge_jsx_intrinsic_attributes(props_type)
		c.check_type_assignable_to(provided_obj, target_props, tag_name)
	}
	return result_type
}

fn (mut c Checker) check_jsx_attrs_direct(props []PropertyInfo, has_spread bool, target_props mem.TypeId, tm &ResolvedMembers, tag_name mem.NodeId) bool {
	if props.len == 0 {
		return true
	}
	strict_null := c.strict_null_checks()
	exact_opt := c.exact_optional_property_types()
	is_fresh := !has_spread
	check_excess := is_fresh && !c.is_empty_object_type(target_props)
	mut has_common := false
	for sp in props {
		if tp := c.store.find_property_in_members(tm, sp.name_atom) {
			has_common = true
			if sp.is_optional() && !tp.is_optional() {
				if c.can_emit_diag() {
					obj_flags := if has_spread {
						of_object_literal | of_jsx_attributes
					} else {
						of_object_literal | of_fresh_literal | of_jsx_attributes
					}
					provided_obj := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
						empty_view[mem.SignatureId](), empty_view[IndexInfo](), obj_flags)
					c.error_at_node(tag_name, 2322, c.type_to_string(provided_obj),
						c.type_to_string(target_props))
				}
				return false
			}
			s_prop_ty := sp.prop_type
			mut t_prop_ty := tp.prop_type
			if tp.is_optional() && strict_null && !exact_opt
				&& (sp.is_optional() || (c.store.flags(s_prop_ty) & (tf_undefined | tf_any | tf_unknown | tf_void | tf_type_variable | tf_union)) != 0 || c.store.kind(s_prop_ty) in [
					.conditional,
					.indexed_access,
				]) {
				t_prop_ty = c.get_optional_type(t_prop_ty, true)
			}
			if !c.is_type_assignable_to(s_prop_ty, t_prop_ty) {
				sp_node := c.store.prop_decl_node(sp)
				err_node := if sp.decl_file() == c.sf.file_id && sp_node != mem.nil_node_id {
					sp_node
				} else {
					tag_name
				}
				c.check_type_assignable_to(s_prop_ty, t_prop_ty, err_node)
				return false
			}
		} else if check_excess && !c.atom_text(sp.name_atom).contains('-') {
			if c.can_emit_diag() {
				sp_node := c.store.prop_decl_node(sp)
				err_node := if sp.decl_file() == c.sf.file_id && sp_node != mem.nil_node_id {
					sp_node
				} else {
					tag_name
				}
				c.error_at_node(err_node, 2353, c.atom_text(sp.name_atom),
					c.type_to_string(target_props))
			}
			return false
		}
	}
	if !has_common {
		if c.can_emit_diag() {
			obj_flags := if has_spread {
				of_object_literal | of_jsx_attributes
			} else {
				of_object_literal | of_fresh_literal | of_jsx_attributes
			}
			provided_obj := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
				empty_view[mem.SignatureId](), empty_view[IndexInfo](), obj_flags)
			c.error_at_node(tag_name, 2559, c.type_to_string(provided_obj),
				c.type_to_string(target_props))
		}
		return false
	}
	return true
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
mut:
	props          []PropertyInfo
	has_spread     bool
	has_any_spread bool
}

fn (mut c Checker) check_jsx_attributes(attrs_node mem.NodeId, expected_props mem.TypeId) JsxAttrCheckResult {
	if attrs_node == mem.nil_node_id {
		return JsxAttrCheckResult{}
	}
	props_list_id := c.sf.tree.properties_of(attrs_node)
	props_len := if props_list_id != mem.nil_node_list_id {
		c.sf.tree.list_len(props_list_id)
	} else {
		0
	}
	mut out := if props_len > 0 { []PropertyInfo{cap: props_len} } else { []PropertyInfo{} }
	mut has_spread := false
	mut has_any_spread := false
	for pi in 0 .. props_len {
		attr := c.sf.tree.list_at(props_list_id, pi)
		ak := c.sf.kind(attr)
		if ak == .jsx_attribute {
			name_node := c.sf.tree.name_of(attr)
			init := c.sf.tree.initializer_of(attr)
			atom := if c.sf.kind(name_node) == .identifier {
				na := c.sf.tree.identifier_atom(name_node)
				if na != mem.empty_atom_id {
					na
				} else {
					c.intern_atom(c.get_jsx_tag_name_text(name_node))
				}
			} else {
				c.intern_atom(c.get_jsx_tag_name_text(name_node))
			}
			mut val_ty := c.store.true_type
			if init != mem.nil_node_id {
				mut ctx_ty := mem.nil_type_id
				if expected_props != mem.nil_type_id && (c.store.flags(expected_props) & tf_any) == 0 {
					ctx_ty = c.get_type_of_property_of_contextual_type_atom(expected_props,
						atom)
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
			out << make_simple_prop(atom, nil_global_symbol_id, val_ty, 0, c.sf.file_id,
				attr)
		} else if ak == .jsx_spread_attribute {
			has_spread = true
			expr := c.sf.tree.expression_of(attr)
			sp_ty := c.check_expression(expr)
			spf := c.store.flags(sp_ty)
			if (spf & tf_any) != 0 {
				has_any_spread = true
			} else if (spf & (tf_object | tf_intersection)) != 0 {
				rm := c.resolve_structured_type_members(sp_ty)
				for spi in 0 .. rm.props_len {
					out << *c.store.props.get(rm.props_start + spi)
				}
			} else if (spf & (tf_type_parameter | tf_indexed_access | tf_conditional)) != 0 {
				has_any_spread = true
			}
		}
	}
	return JsxAttrCheckResult{
		props:          out
		has_spread:     has_spread
		has_any_spread: has_any_spread
	}
}

fn (mut c Checker) check_jsx_children(children_list mem.NodeListId) mem.TypeId {
	clen := if children_list != mem.nil_node_list_id {
		c.sf.tree.list_len(children_list)
	} else {
		0
	}
	if clen == 0 {
		return mem.nil_type_id
	}
	mut child_types := []mem.TypeId{}
	for ci in 0 .. clen {
		ch := c.sf.tree.list_at(children_list, ci)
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
		unsafe {
			child_types.free()
		}
		return mem.nil_type_id
	}
	if child_types.len == 1 {
		c0 := child_types[0]
		unsafe {
			child_types.free()
		}
		return c0
	}
	u_ch := c.get_union_type(child_types)
	unsafe {
		child_types.free()
	}
	return c.create_array_type(u_ch, false)
}

fn (mut c Checker) get_jsx_namespace_symbol() GlobalSymbolId {
	if !isnil(c.sf) {
		if cached := c.jsx_ns_cache.get(u64(c.sf.file_id)) {
			return GlobalSymbolId(cached - 1)
		}
	}
	res := c.compute_jsx_namespace_symbol()
	if !isnil(c.sf) {
		c.jsx_ns_cache.set(u64(c.sf.file_id), u32(res) + 1)
	}
	return res
}

fn (mut c Checker) compute_jsx_namespace_symbol() GlobalSymbolId {
	jsx_sym := c.env.lookup_global('JSX')
	if jsx_sym != nil_global_symbol_id {
		return c.resolve_alias(jsx_sym)
	}
	jsx_atom := c.intern_atom('JSX')
	mut candidates := []string{}
	defer {
		unsafe {
			candidates.free()
		}
	}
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
					if jid := c.env.get_export(resolved_r, jsx_atom) {
						return c.resolve_alias(jid)
					}
					exp_eq_atom := c.intern_atom('export=')
					if eq := c.env.get_export(resolved_r, exp_eq_atom) {
						req := c.resolve_alias(eq)
						if jid := c.env.get_export(req, jsx_atom) {
							return c.resolve_alias(jid)
						}
					}
				}
			}
		}
		if rsym := c.env.globals[c.intern_atom(cname)] {
			resolved_r := c.resolve_alias(rsym)
			if jid := c.env.get_export(resolved_r, jsx_atom) {
				return c.resolve_alias(jid)
			}
			exp_eq_atom := c.intern_atom('export=')
			if eq := c.env.get_export(resolved_r, exp_eq_atom) {
				req := c.resolve_alias(eq)
				if jid := c.env.get_export(req, jsx_atom) {
					return c.resolve_alias(jid)
				}
			}
		}
	}
	// Check `jsxImportSource` runtime, `react/jsx-runtime`, `react/jsx-dev-runtime`, or `react` module exports for `JSX`
	mut mod_names := []string{}
	defer {
		unsafe {
			mod_names.free()
		}
	}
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
			if jid := c.env.get_export(amb, jsx_atom) {
				return c.resolve_alias(jid)
			}
			exp_eq_atom := c.intern_atom('export=')
			if eq := c.env.get_export(amb, exp_eq_atom) {
				req := c.resolve_alias(eq)
				if jid := c.env.get_export(req, jsx_atom) {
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
					if jid := c.env.get_export(msym, jsx_atom) {
						return c.resolve_alias(jid)
					}
					exp_eq_atom := c.intern_atom('export=')
					if eq := c.env.get_export(msym, exp_eq_atom) {
						req := c.resolve_alias(eq)
						if jid := c.env.get_export(req, jsx_atom) {
							return c.resolve_alias(jid)
						}
					}
				}
			}
		}
	}
	return nil_global_symbol_id
}

fn (mut c Checker) jsx_member_atom(idx int) mem.AtomId {
	if !c.jsx_atoms_init {
		c.jsx_atoms_init = true
		c.jsx_member_atoms = [
			c.intern_atom('Element'),
			c.intern_atom('IntrinsicElements'),
			c.intern_atom('ElementAttributesProperty'),
			c.intern_atom('IntrinsicAttributes'),
			c.intern_atom('LibraryManagedAttributes'),
		]!
	}
	return c.jsx_member_atoms[idx]
}

fn (mut c Checker) get_jsx_namespace_member_type_idx(idx int) mem.TypeId {
	jsx_sym := c.get_jsx_namespace_symbol()
	if jsx_sym == nil_global_symbol_id {
		return mem.nil_type_id
	}
	atom := c.jsx_member_atom(idx)
	key := (u64(jsx_sym) << 32) | u64(atom)
	if cached := c.jsx_member_types.get(key) {
		return cached
	}
	mut res := mem.nil_type_id
	if mid := c.env.get_export(jsx_sym, atom) {
		res = c.get_declared_type_of_symbol(mid)
	}
	c.jsx_member_types.set(key, res)
	return res
}

fn (mut c Checker) get_jsx_namespace_member_type(member_name string) mem.TypeId {
	match member_name {
		'Element' { return c.get_jsx_namespace_member_type_idx(0) }
		'IntrinsicElements' { return c.get_jsx_namespace_member_type_idx(1) }
		'ElementAttributesProperty' { return c.get_jsx_namespace_member_type_idx(2) }
		'IntrinsicAttributes' { return c.get_jsx_namespace_member_type_idx(3) }
		'LibraryManagedAttributes' { return c.get_jsx_namespace_member_type_idx(4) }
		else {}
	}
	jsx_sym := c.get_jsx_namespace_symbol()
	if jsx_sym == nil_global_symbol_id {
		return mem.nil_type_id
	}
	atom := c.intern_atom(member_name)
	key := (u64(jsx_sym) << 32) | u64(atom)
	if cached := c.jsx_member_types.get(key) {
		return cached
	}
	mut res := mem.nil_type_id
	if mid := c.env.get_export(jsx_sym, atom) {
		res = c.get_declared_type_of_symbol(mid)
	}
	c.jsx_member_types.set(key, res)
	return res
}

fn (mut c Checker) get_jsx_element_type() mem.TypeId {
	return c.get_jsx_namespace_member_type_idx(0)
}

fn (mut c Checker) get_jsx_intrinsic_elements_type() mem.TypeId {
	return c.get_jsx_namespace_member_type_idx(1)
}

fn (mut c Checker) get_jsx_element_attributes_property_atom() mem.AtomId {
	ty := c.get_jsx_namespace_member_type_idx(2)
	if ty == mem.nil_type_id {
		return mem.empty_atom_id
	}
	if cached := c.jsx_attr_prop_cache.get(u64(ty)) {
		return cached
	}
	rm := c.resolve_structured_type_members(ty)
	res := if rm.props_len > 0 {
		c.store.props.get(rm.props_start).name_atom
	} else {
		mem.empty_atom_id
	}
	c.jsx_attr_prop_cache.set(u64(ty), res)
	return res
}

fn (mut c Checker) get_jsx_element_attributes_property_name() string {
	atom := c.get_jsx_element_attributes_property_atom()
	return if atom != mem.empty_atom_id { c.atom_text(atom) } else { '' }
}

fn (mut c Checker) merge_jsx_intrinsic_attributes(props_ty mem.TypeId) mem.TypeId {
	ia := c.get_jsx_namespace_member_type_idx(3)
	if ia != mem.nil_type_id {
		mkey := (u64(u32(ia)) << 32) | u64(u32(props_ty))
		if cached := c.jsx_merged_props.get(mkey) {
			return cached
		}
		merged := c.get_intersection_type([props_ty, ia])
		c.jsx_merged_props.set(mkey, merged)
		return merged
	}
	return props_ty
}
