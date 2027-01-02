module checker

import ast
import binder
import diag
import mem
import os
import scanner
import strings
import sync.stdatomic

@[direct_array_access; inline]
fn arr_contains_type_id(arr []mem.TypeId, target mem.TypeId) bool {
	for i in 0 .. arr.len {
		if arr[i] == target {
			return true
		}
	}
	return false
}

@[direct_array_access; inline]
fn arr_contains_atom_id(arr []mem.AtomId, target mem.AtomId) bool {
	for i in 0 .. arr.len {
		if arr[i] == target {
			return true
		}
	}
	return false
}

// ============================================================================
// Expression Type Checking
// ============================================================================

pub fn (mut c Checker) check_expression(node mem.NodeId) mem.TypeId {
	if node == mem.nil_node_id {
		return c.store.any_type
	}
	if _unlikely_(!isnil(c.active_call_cache)) {
		return c.check_expression_with_contextual_type(node, mem.nil_type_id)
	}
	return c.check_expression_worker(node, mem.nil_type_id)
}

@[noinline]
fn (mut c Checker) check_expression_tracked(node mem.NodeId, contextual mem.TypeId, mut cc CallArgCache) mem.TypeId {
	fn_node := binder.skip_parentheses(c.sf, node)
	fk := c.sf.kind(fn_node)
	is_fn := fk == .arrow_function || fk == .function_expression
	mut has_fn_key := false
	mut s_fp_tys := [8]mem.TypeId{}
	mut s_fp_n := 0
	mut h_fp_tys := empty_view[mem.TypeId]()
	mut fn_ctx_ret := mem.nil_type_id
	if is_fn {
		has_fn_key = true
		if contextual != mem.nil_type_id {
			nn_ctx := c.get_non_nullable_type(contextual)
			csigs := c.get_call_signatures_of_type(nn_ctx)
			mut csig0 := if csigs.len > 0 { csigs[0] } else { mem.nil_signature_id }
			unsafe {
				csigs.free()
			}
			if csig0 == mem.nil_signature_id && (c.store.flags(nn_ctx) & tf_union) != 0 {
				for m in c.get_union_members(nn_ctx) {
					ms := c.get_call_signatures_of_type(m)
					if ms.len > 0 {
						csig0 = ms[0]
						unsafe {
							ms.free()
						}
						break
					}
				}
			}
			if csig0 != mem.nil_signature_id {
				p_nodes := c.sf.tree.list_slice(c.sf.tree.parameters_of(fn_node))
				if p_nodes.len > 8 {
					h_fp_tys = []mem.TypeId{cap: p_nodes.len}
				}
				for pi, pn in p_nodes {
					pv := c.sf.tree.as_parameter_decl(pn)
					if pv.type_node == mem.nil_node_id {
						is_rest_p := pv.dot_dot_dot_token != mem.nil_node_id
						cp_ty := if is_rest_p {
							c.get_contextual_rest_param_type_at_sig(csig0, pi)
						} else {
							c.get_contextual_param_type_at_sig(csig0, pi)
						}
						if cp_ty != mem.nil_type_id {
							if p_nodes.len <= 8 {
								s_fp_tys[s_fp_n] = cp_ty
								s_fp_n++
							} else {
								h_fp_tys << cp_ty
							}
						}
					}
				}
				eff_ctx_ret := c.unwrap_noinfer_type(c.get_sig_ret_type(csig0))
				if eff_ctx_ret != mem.nil_type_id
					&& (c.store.flags(eff_ctx_ret) & (tf_unknown | tf_any)) == 0
					&& !c.type_contains_type_parameter(eff_ctx_ret) {
					fn_ctx_ret = eff_ctx_ret
				}
			}
		}
	}
	fp_len := if s_fp_n > 0 { s_fp_n } else { h_fp_tys.len }
	no_sup_reuse := has_fn_key || c.is_literal_aggregate_expr(fn_node)
	for mut e in cc.entries {
		if e.node != node {
			continue
		}
		mut hit := e.contextual == contextual
			&& (c.suppress_errors || !e.suppressed_hit || !no_sup_reuse)
		if !hit && has_fn_key && e.has_fn_key && e.fn_param_types.len == fp_len {
			mut fp_eq := true
			if s_fp_n > 0 {
				for fpi in 0 .. s_fp_n {
					if e.fn_param_types[fpi] != s_fp_tys[fpi] {
						fp_eq = false
						break
					}
				}
			} else {
				for fpi in 0 .. h_fp_tys.len {
					if e.fn_param_types[fpi] != h_fp_tys[fpi] {
						fp_eq = false
						break
					}
				}
			}
			if fp_eq {
				if e.fn_ctx_ret == fn_ctx_ret && (c.suppress_errors || !e.suppressed_hit) {
					hit = true
				} else if e.fn_ctx_ret == mem.nil_type_id && fn_ctx_ret != mem.nil_type_id
					&& (!e.suppressed_hit || c.suppress_errors) && e.diags.len == 0
					&& e.fn_ret_ty != mem.nil_type_id
					&& (e.fn_ret_ty == fn_ctx_ret
						|| c.is_type_assignable_to(e.fn_ret_ty, fn_ctx_ret)
						|| (c.store.flags(fn_ctx_ret) & tf_void) != 0) {
					hit = true
				}
			}
		}
		if hit {
			if h_fp_tys.len > 0 {
				unsafe {
					h_fp_tys.free()
				}
			}
			if e.suppressed_hit {
				c.suppressed_diag_hit = true
			}
			if e.diags.len > 0 && e.gen != cc.trim_gen && !c.is_part_worker
				&& !c.should_skip_file_diagnostics(c.sf) {
				for d in e.diags {
					c.file_diagnostics << d
				}
				e.gen = cc.trim_gen
			}
			return e.res_ty
		}
	}
	mut fn_param_tys := h_fp_tys
	if s_fp_n > 0 {
		fn_param_tys = []mem.TypeId{len: s_fp_n}
		for fpi in 0 .. s_fp_n {
			fn_param_tys[fpi] = s_fp_tys[fpi]
		}
	}
	c.active_call_cache = unsafe { nil }
	diag_mark := if cc.can_rollback { c.file_diagnostics.len } else { 0 }
	prev_sup_hit := c.suppressed_diag_hit
	c.suppressed_diag_hit = false
	if contextual != mem.nil_type_id {
		c.contextual_type_stack.set(u64(node), contextual)
	}
	ty := c.check_expression_worker(node, contextual)
	if contextual != mem.nil_type_id {
		c.contextual_type_stack.delete(u64(node))
	}
	eff_ty := if contextual != mem.nil_type_id
		&& c.sf.kind(node) !in [.arrow_function, .function_expression]
		&& c.is_callable_param_type(contextual) && c.has_generic_call_signature(ty) {
		c.instantiate_generic_arg_to_contextual_sig(ty, contextual)
	} else {
		ty
	}
	entry_sup_hit := c.suppressed_diag_hit
	c.suppressed_diag_hit = prev_sup_hit || entry_sup_hit
	diags := if cc.can_rollback && c.file_diagnostics.len > diag_mark {
		c.file_diagnostics[diag_mark..].clone()
	} else {
		[]diag.Diagnostic{}
	}
	mut eff_res := eff_ty
	if contextual != mem.nil_type_id && (c.store.flags(eff_res) & tf_literal) != 0
		&& c.is_literal_of_contextual_type(eff_res, contextual) {
		eff_res = c.store.get_regular_type_of_literal_type(eff_res)
	}
	mut fn_ret_ty := mem.nil_type_id
	if has_fn_key {
		rsigs := c.get_call_signatures_of_type(eff_res)
		if rsigs.len > 0 {
			fn_ret_ty = c.get_sig_ret_type(rsigs[0])
		}
		unsafe {
			rsigs.free()
		}
	}
	c.active_call_cache = cc
	cc.entries << CallArgCacheEntry{
		node:           node
		contextual:     contextual
		res_ty:         eff_res
		diags:          diags
		has_fn_key:     has_fn_key
		suppressed_hit: entry_sup_hit
		fn_param_types: fn_param_tys
		fn_ctx_ret:     fn_ctx_ret
		fn_ret_ty:      fn_ret_ty
		gen:            cc.trim_gen
	}
	return eff_res
}

@[noinline]
pub fn (mut c Checker) check_expression_with_contextual_type(node mem.NodeId, contextual_in mem.TypeId) mem.TypeId {
	if node == mem.nil_node_id {
		return c.store.any_type
	}
	contextual := if contextual_in != mem.nil_type_id {
		c.unwrap_noinfer_type(contextual_in)
	} else {
		mem.nil_type_id
	}
	mut cc := c.active_call_cache
	if _unlikely_(!isnil(cc)) {
		for a in cc.args {
			if a == node {
				return c.check_expression_tracked(node, contextual, mut cc)
			}
		}
	}
	if contextual == mem.nil_type_id {
		return c.check_expression_worker(node, mem.nil_type_id)
	}
	c.contextual_type_stack.set(u64(node), contextual)
	ty := c.check_expression_worker(node, contextual)
	c.contextual_type_stack.delete(u64(node))
	mut eff_ty := if c.sf.kind(node) !in [.arrow_function, .function_expression]
		&& c.is_callable_param_type(contextual) && c.has_generic_call_signature(ty) {
		c.instantiate_generic_arg_to_contextual_sig(ty, contextual)
	} else {
		ty
	}
	if (c.store.flags(eff_ty) & tf_literal) != 0
		&& c.is_literal_of_contextual_type(eff_ty, contextual) {
		eff_ty = c.store.get_regular_type_of_literal_type(eff_ty)
	}
	return eff_ty
}

fn (mut c Checker) is_literal_of_contextual_type(cand mem.TypeId, ctx_ty mem.TypeId) bool {
	return c.is_literal_of_contextual_type_depth(cand, ctx_ty, 0)
}

@[noinline]
fn (mut c Checker) is_literal_of_contextual_type_depth(cand mem.TypeId, ctx_ty mem.TypeId, depth int) bool {
	if ctx_ty == mem.nil_type_id || depth > 4 {
		return false
	}
	d0 := c.store.get(ctx_ty)
	f := d0.flags
	if (f & tf_object) != 0 {
		if d0.kind == .type_reference && d0.type0 != mem.nil_type_id {
			t0_d := c.store.get(d0.type0)
			if (t0_d.object_flags & of_alias_target) != 0 {
				exp := if d0.scalar1 > 0 {
					c.expand_deferred_alias_type_ref(ctx_ty)
				} else {
					c.get_declared_type_of_symbol(t0_d.symbol)
				}
				if exp != mem.nil_type_id && exp != ctx_ty {
					return c.is_literal_of_contextual_type_depth(cand, exp, depth + 1)
				}
			}
		} else if d0.kind == .interface && (d0.object_flags & of_alias_target) != 0 {
			exp := c.get_declared_type_of_symbol(d0.symbol)
			if exp != mem.nil_type_id && exp != ctx_ty {
				return c.is_literal_of_contextual_type_depth(cand, exp, depth + 1)
			}
		}
		return false
	}
	cand_f := c.store.flags(cand)
	if (f & (tf_union | tf_intersection)) != 0 {
		for i in 0 .. d0.scalar1 {
			if c.is_literal_of_contextual_type_depth(cand, c.store.type_list_at(d0.scalar0 + i),
				depth + 1) {
				return true
			}
		}
		return false
	}
	if (f & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(ctx_ty)
		if con == mem.nil_type_id {
			return false
		}
		cf := c.store.flags(con)
		if ((cf & tf_string) != 0 && (cand_f & (tf_string_literal | tf_template_literal)) != 0)
			|| ((cf & tf_number) != 0 && (cand_f & tf_number_literal) != 0)
			|| ((cf & tf_big_int) != 0 && (cand_f & tf_big_int_literal) != 0)
			|| ((cf & tf_es_symbol) != 0 && (cand_f & tf_unique_es_symbol) != 0) {
			return true
		}
		return c.is_literal_of_contextual_type_depth(cand, con, depth + 1)
	}
	return ((f & (tf_string_literal | tf_index | tf_template_literal | tf_string_mapping)) != 0
		&& (cand_f & (tf_string_literal | tf_template_literal)) != 0)
		|| ((f & tf_number_literal) != 0 && (cand_f & tf_number_literal) != 0)
		|| ((f & tf_big_int_literal) != 0 && (cand_f & tf_big_int_literal) != 0)
		|| ((f & tf_boolean_literal) != 0 && (cand_f & tf_boolean_literal) != 0)
		|| ((f & tf_unique_es_symbol) != 0 && (cand_f & tf_unique_es_symbol) != 0)
}

fn (mut c Checker) is_template_literal_contextual_type(ctx_ty mem.TypeId) bool {
	if ctx_ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ctx_ty)
	if (f & tf_union) != 0 {
		d := c.store.get(ctx_ty)
		for i in 0 .. d.scalar1 {
			if c.is_template_literal_contextual_type(c.store.type_list_at(d.scalar0 + i)) {
				return true
			}
		}
		return false
	}
	if (f & (tf_string_literal | tf_template_literal | tf_string_mapping | tf_index)) != 0 {
		return true
	}
	if (f & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(ctx_ty)
		if con != mem.nil_type_id {
			if (c.store.flags(con) & (tf_string | tf_string_literal | tf_template_literal)) != 0 {
				return true
			}
			return c.is_template_literal_contextual_type(con)
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) check_template_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	spans := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_template_spans))
	is_tmpl_ctx := contextual != mem.nil_type_id
		&& c.is_template_literal_contextual_type(contextual)
	if !is_tmpl_ctx {
		for sp in spans {
			expr := c.sf.tree.expression_of(sp)
			if expr != mem.nil_node_id {
				c.check_expression(expr)
			}
		}
		return c.store.string_type
	}
	head := c.sf.tree.get_node_field_row(node, &ast.slot_head)
	head_txt := if head != mem.nil_node_id { c.sf.tree.literal_text(head) } else { '' }
	mut s_parts := [16]mem.TypeId{}
	mut s_n := 0
	mut h_parts := if spans.len > 7 {
		[]mem.TypeId{cap: spans.len * 2 + 1}
	} else {
		empty_view[mem.TypeId]()
	}
	if head_txt != '' {
		ht := c.get_string_literal_type_fast(head_txt, false)
		if spans.len <= 7 {
			s_parts[s_n] = ht
			s_n++
		} else {
			h_parts << ht
		}
	}
	for sp in spans {
		expr := c.sf.tree.expression_of(sp)
		mut et := if expr != mem.nil_node_id {
			c.check_expression(expr)
		} else {
			c.store.string_type
		}
		ef := c.store.flags(et)
		if (ef & (tf_string_like | tf_number_like | tf_big_int_like | tf_boolean_like | tf_null | tf_undefined | tf_template_literal | tf_string_mapping)) == 0 {
			et = c.store.string_type
		} else if (ef & tf_literal) != 0 {
			et = c.store.get_regular_type_of_literal_type(et)
		}
		if spans.len <= 7 {
			s_parts[s_n] = et
			s_n++
		} else {
			h_parts << et
		}
		lit := c.sf.tree.get_node_field_row(sp, &ast.slot_literal)
		lit_txt := if lit != mem.nil_node_id { c.sf.tree.literal_text(lit) } else { '' }
		if lit_txt != '' {
			lt := c.get_string_literal_type_fast(lit_txt, false)
			if spans.len <= 7 {
				s_parts[s_n] = lt
				s_n++
			} else {
				h_parts << lt
			}
		}
	}
	res_tmpl := if spans.len <= 7 {
		c.get_template_literal_type(ptr_view(unsafe { &s_parts[0] }, s_n))
	} else {
		t_res := c.get_template_literal_type(h_parts)
		unsafe {
			h_parts.free()
		}
		t_res
	}
	if (c.store.flags(res_tmpl) & tf_template_literal) != 0 {
		if contextual != mem.nil_type_id
			&& c.is_literal_of_contextual_type(res_tmpl, contextual) {
			return res_tmpl
		}
		return c.store.string_type
	}
	return res_tmpl
}

const typeof_result_literals = [
	'string',
	'number',
	'bigint',
	'boolean',
	'symbol',
	'undefined',
	'object',
	'function',
]!

@[direct_array_access; inline]
fn parse_js_number_fast(raw string) f64 {
	n := raw.len
	if _likely_(n > 0 && n <= 15) {
		c0 := unsafe { raw.str[0] }
		if c0 >= `1` && c0 <= `9` {
			mut acc := u64(c0 - `0`)
			mut ok := true
			for i := 1; i < n; i++ {
				ch := unsafe { raw.str[i] }
				if ch < `0` || ch > `9` {
					ok = false
					break
				}
				acc = acc * 10 + u64(ch - `0`)
			}
			if ok {
				return f64(acc)
			}
		} else if n == 1 && c0 == `0` {
			return 0.0
		}
	}
	return scanner.js_number_from_string(raw)
}

@[noinline]
fn (mut c Checker) get_string_literal_type_empty(fresh bool) mem.TypeId {
	if fresh {
		ty := c.store.get_string_literal_type_atom(mem.empty_atom_id, true)
		c.empty_fresh_str_lit_ty = ty
		c.empty_reg_str_lit_ty = c.store.get(ty).type0
		return ty
	}
	ty := c.store.get_string_literal_type_atom(mem.empty_atom_id, false)
	c.empty_reg_str_lit_ty = ty
	return ty
}

@[noinline]
fn (mut c Checker) get_string_literal_type_slow(s string, h u64, idx int, fresh bool) mem.TypeId {
	if c.str_lit_l1[idx].hash == h && c.str_lit_l1[idx].text.len == s.len
		&& unsafe { C.memcmp(c.str_lit_l1[idx].text.str, s.str, uint(s.len)) } == 0 {
		atom := mem.AtomId(c.store.get(c.str_lit_l1[idx].reg_ty).scalar0)
		ty := c.store.get_string_literal_type_atom(atom, true)
		c.str_lit_l1[idx].fresh_ty = ty
		return ty
	}
	atom := c.intern_atom_with_hash(s, h)
	ty := c.store.get_string_literal_type_atom(atom, fresh)
	atom_txt := c.store.atoms.text_view(atom)
	if fresh {
		reg := c.store.get(ty).type0
		c.str_lit_l1[idx] = StrLitL1Entry{
			hash:     h
			fresh_ty: ty
			reg_ty:   reg
			text:     atom_txt
		}
	} else {
		c.str_lit_l1[idx] = StrLitL1Entry{
			hash:   h
			reg_ty: ty
			text:   atom_txt
		}
	}
	return ty
}

@[inline]
fn (mut c Checker) get_string_literal_type_fast(s string, fresh bool) mem.TypeId {
	if _unlikely_(s.len == 0) {
		cached := if fresh { c.empty_fresh_str_lit_ty } else { c.empty_reg_str_lit_ty }
		return if cached != mem.nil_type_id {
			cached
		} else {
			c.get_string_literal_type_empty(fresh)
		}
	}
	if _unlikely_(s.len > str_lit_l1_max_len) {
		return c.store.get_string_literal_type_atom(c.intern_atom(s), fresh)
	}
	h := checker_str_hash64(s)
	idx := int(h & str_lit_l1_mask)
	slot := unsafe { &c.str_lit_l1[idx] }
	if _likely_(slot.hash == h && slot.text.len == s.len
		&& unsafe { C.memcmp(slot.text.str, s.str, uint(s.len)) } == 0) {
		ty := if fresh { slot.fresh_ty } else { slot.reg_ty }
		if _likely_(ty != mem.nil_type_id) {
			return ty
		}
	}
	return c.get_string_literal_type_slow(s, h, idx, fresh)
}

@[noinline]
fn (mut c Checker) check_typeof_expression(node mem.NodeId) mem.TypeId {
	c.check_expression(c.sf.tree.expression_of(node))
	mut s_to := [8]mem.TypeId{}
	for i in 0 .. 8 {
		s_to[i] = c.get_string_literal_type_fast(typeof_result_literals[i], false)
	}
	return c.get_union_type(ptr_view(unsafe { &s_to[0] }, 8))
}

fn (mut c Checker) is_invalid_await_thenable(ty mem.TypeId) bool {
	if ty == mem.nil_type_id || ty == c.store.error_type || c.then_atom == mem.empty_atom_id {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_any | tf_unknown | tf_void | tf_undefined | tf_null | tf_never | tf_number | tf_string | tf_boolean | tf_big_int | tf_es_symbol | tf_literal)) != 0 {
		return false
	}
	if (d.flags & tf_union) != 0 {
		for ui in 0 .. d.scalar1 {
			if c.is_invalid_await_thenable(c.store.type_list_at(d.scalar0 + ui)) {
				return true
			}
		}
		return false
	}
	prev_sup := c.suppress_errors
	prev_hit := c.suppressed_diag_hit
	c.suppress_errors = true
	mut is_bad := false
	if prop := c.get_property_of_type(ty, c.then_atom) {
		sigs := c.get_call_signatures_of_type(prop.prop_type)
		if sigs.len > 0 {
			mut has_valid := false
			for sid in sigs {
				sig := c.store.get_sig(sid)
				if sig.params_len == 0 {
					continue
				}
				p0_ty := c.get_non_nullable_type(c.get_sig_param_type_raw(sid, 0))
				if (c.store.flags(p0_ty) & (tf_any | tf_unknown)) != 0 {
					has_valid = true
					break
				}
				osigs := c.get_call_signatures_of_type(p0_ty)
				osig_len := osigs.len
				unsafe {
					osigs.free()
				}
				if osig_len > 0 {
					has_valid = true
					break
				}
			}
			unsafe {
				sigs.free()
			}
			is_bad = !has_valid
		}
	}
	c.suppress_errors = prev_sup
	c.suppressed_diag_hit = prev_hit
	return is_bad
}

@[noinline]
fn (mut c Checker) check_await_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	if c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors {
		mut cur := c.sf.tree.parent(node)
		mut saw_decorator := false
		mut inside_inner_fn := false
		for cur != mem.nil_node_id {
			ck := c.sf.kind(cur)
			if ck == .decorator {
				saw_decorator = true
				cur = c.sf.tree.parent(cur)
				for cur != mem.nil_node_id
					&& c.sf.kind(cur) in [.parameter, .method_declaration, .property_declaration,
						.get_accessor, .set_accessor, .class_declaration, .class_expression] {
					cur = c.sf.tree.parent(cur)
				}
				break
			}
			if ast.is_function_like_kind(ck) {
				inside_inner_fn = true
				break
			}
			cur = c.sf.tree.parent(cur)
		}
		if saw_decorator && !inside_inner_fn {
			mut outer_async := false
			for cur != mem.nil_node_id {
				ck := c.sf.kind(cur)
				if ast.is_function_like_kind(ck) {
					outer_async = (c.sf.tree.modifier_flags_of(cur) & ast.mf_async) != 0
					break
				}
				if ck == .source_file {
					outer_async = c.sf.external_module_indicator != mem.nil_node_id
					break
				}
				cur = c.sf.tree.parent(cur)
			}
			if !outer_async {
				c.error_at_node(node, 1308)
			}
		}
	}
	mut ctx_await := mem.nil_type_id
	if contextual != mem.nil_type_id
		&& (c.store.flags(contextual) & (tf_any | tf_unknown | tf_void)) == 0 {
		pl_gid := c.env.lookup_global_atom(c.promise_like_atom)
		pl := if pl_gid != nil_global_symbol_id {
			c.store.create_type_reference(c.get_declared_type_of_symbol(pl_gid),
				ptr_view(unsafe { &contextual }, 1))
		} else {
			mem.nil_type_id
		}
		pr := c.wrap_in_promise_type(contextual)
		ctx_await = contextual
		if pl != mem.nil_type_id && pl != contextual {
			ctx_await = c.get_union_type_2(ctx_await, pl)
		}
		if pr != mem.nil_type_id && pr != contextual && pr != pl {
			ctx_await = c.get_union_type_2(ctx_await, pr)
		}
	}
	inner := c.check_expression_with_contextual_type(c.sf.tree.expression_of(node),
		ctx_await)
	awaited := c.unwrap_awaited_type(inner)
	if c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors
		&& c.is_invalid_await_thenable(awaited) {
		c.error_at_node(node, 1320)
	}
	return c.wrap_for_await_awaited_type(awaited)
}

@[noinline]
fn (mut c Checker) check_yield_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	ast_tok := c.sf.tree.get_node_field_row(node, &ast.slot_asterisk_token)
	expr := c.sf.tree.expression_of(node)
	is_active_collect := c.active_collect_fn != mem.nil_node_id
		&& c.get_containing_function(node) == c.active_collect_fn
	if expr != mem.nil_node_id {
		mut eff_ctx := mem.nil_type_id
		mut gen_ret_ctx := mem.nil_type_id
		fn_node := c.get_containing_function(node)
		if fn_node != mem.nil_node_id {
			ret_node := c.sf.tree.type_of(fn_node)
			if ret_node != mem.nil_node_id {
				gen_ret_ctx = c.get_type_from_type_node(ret_node)
			} else {
				fn_ctx := c.get_contextual_type_for_node(fn_node)
				if fn_ctx != mem.nil_type_id {
					sigs := c.get_call_signatures_of_type(fn_ctx)
					if sigs.len > 0 {
						gen_ret_ctx = c.get_sig_ret_type(sigs[0])
					}
				}
			}
		}
		if ast_tok != mem.nil_node_id {
			if contextual != mem.nil_type_id && fn_node != mem.nil_node_id
				&& binder.is_async_function(c.sf, fn_node) {
				gsym := c.env.lookup_global_atom(c.intern_atom('AsyncGenerator'))
				if gsym != nil_global_symbol_id {
					eff_ctx = c.store.create_type_reference(c.get_declared_type_of_symbol(gsym),
						[
							c.store.any_type,
							contextual,
							c.store.any_type,
						])
				}
			}
		} else if gen_ret_ctx != mem.nil_type_id {
			y_ctx := c.unwrap_generator_yield_type(gen_ret_ctx)
			if y_ctx != mem.nil_type_id && (c.store.flags(y_ctx) & tf_any) == 0 {
				eff_ctx = y_ctx
			}
		}
		expr_ty := if eff_ctx != mem.nil_type_id {
			c.check_expression_with_contextual_type(expr, eff_ctx)
		} else {
			c.check_expression(expr)
		}
		if ast_tok != mem.nil_node_id {
			is_async := fn_node != mem.nil_node_id && binder.is_async_function(c.sf, fn_node)
			if c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors {
				y_ty, r_ty := c.check_and_get_yield_star_types(expr, expr_ty, is_active_collect,
					is_async)
				if is_active_collect {
					c.collected_yields << y_ty
				}
				return r_ty
			}
			if is_active_collect {
				y_ty, r_ty := c.get_yield_star_types_ex(expr_ty, true, true, is_async, 0)
				c.collected_yields << y_ty
				return r_ty
			}
			_, r_ty := c.get_yield_star_types_ex(expr_ty, false, true, is_async, 0)
			return r_ty
		}
		if is_active_collect {
			c.collected_yields << c.get_widened_type(expr_ty)
		}
	} else if is_active_collect {
		c.collected_yields << c.store.undefined_type
	}
	return c.store.any_type
}

@[noinline]
fn (mut c Checker) check_postfix_unary_expression(node mem.NodeId) mem.TypeId {
	operand := c.sf.tree.get_node_field_row(node, &ast.slot_operand)
	op_ty := c.check_expression(operand)
	op_f := c.store.flags(op_ty)
	is_num_or_big := (op_f & (tf_number_like | tf_big_int_like | tf_any)) != 0
		|| ((op_f & tf_intersection) != 0
			&& (c.is_type_assignable_to(op_ty, c.store.number_type)
				|| c.is_type_assignable_to(op_ty, c.store.big_int_type)))
	if !is_num_or_big {
		c.error_at_node(operand, 2356)
	}
	return if (op_f & tf_big_int_like) != 0
		|| ((op_f & tf_intersection) != 0
			&& c.is_type_assignable_to(op_ty, c.store.big_int_type)) {
		c.store.big_int_type
	} else {
		c.store.number_type
	}
}

@[noinline]
fn (mut c Checker) check_numeric_literal_node(node mem.NodeId) mem.TypeId {
	return c.store.get_number_literal_type(parse_js_number_fast(c.sf.tree.literal_text(node)),
		true)
}

@[noinline]
fn (mut c Checker) check_string_literal_node(node mem.NodeId) mem.TypeId {
	return c.get_string_literal_type_fast(c.sf.tree.literal_text(node), true)
}

@[noinline]
fn (mut c Checker) check_expression_rare_cold(k ast.SyntaxKind, node mem.NodeId) mem.TypeId {
	match k {
		.big_int_literal {
			if (c.sf.tree.flags(node) & ast.nf_ambient) == 0
				&& int(c.env.options.get_emit_script_target()) < 7 && c.can_emit_diag() {
				c.error_at_node(node, 2737)
			}
			return c.store.get_big_int_literal_type(scanner.parse_valid_big_int(c.sf.tree.literal_text(node)),
				true)
		}
		.regular_expression_literal {
			gid := c.env.lookup_global_atom(c.intern_atom('RegExp'))
			if gid != nil_global_symbol_id {
				return c.get_declared_type_of_symbol(gid)
			}
			return c.store.any_type
		}
		.non_null_expression {
			inner := c.check_expression(c.sf.tree.expression_of(node))
			return c.get_non_nullable_type(inner)
		}
		.void_expression {
			c.check_expression(c.sf.tree.expression_of(node))
			return c.store.undefined_type
		}
		.delete_expression {
			op_expr := c.sf.tree.expression_of(node)
			c.check_expression(op_expr)
			unwrapped := binder.skip_parentheses(c.sf, op_expr)
			if c.sf.kind(unwrapped) == .property_access_expression {
				pv := c.sf.tree.as_property_access_expr(unwrapped)
				if pv.name != mem.nil_node_id && c.sf.kind(pv.name) == .private_identifier
					&& c.can_emit_diag() {
					c.error_at_node(unwrapped, 18011)
					c.error_at_node(unwrapped, 2790)
				}
			}
			return c.store.boolean_type
		}
		.spread_element {
			return c.check_expression(c.sf.tree.expression_of(node))
		}
		.class_expression {
			sym := c.get_resolved_symbol(node)
			if sym != nil_global_symbol_id {
				if active_ctor := c.active_class_ctors.get(u64(sym)) {
					return active_ctor
				}
				if c.class_extends_class_expr(node) {
					prev_sup := c.suppress_errors
					prev_hit := c.suppressed_diag_hit
					c.suppress_errors = true
					res := c.get_type_of_symbol(sym)
					c.suppress_errors = prev_sup
					c.suppressed_diag_hit = prev_hit
					c.check_class_declaration(node)
					return res
				}
			}
			c.check_class_declaration(node)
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
		else {
			return c.store.any_type
		}
	}
}

@[noinline]
fn (c &Checker) class_extends_class_expr(node mem.NodeId) bool {
	for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_heritage_clauses)) {
		tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
		if tok == .extends_keyword {
			types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
			if types.len > 0 {
				expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(types[0]))
				if expr != mem.nil_node_id && c.sf.kind(expr) == .class_expression {
					return true
				}
			}
		}
	}
	return false
}

@[noinline]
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
			return c.check_numeric_literal_node(node)
		}
		.string_literal, .no_substitution_template_literal {
			return c.check_string_literal_node(node)
		}
		.template_expression {
			return c.check_template_expression(node, contextual)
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
			return c.check_type_assertion(node, contextual)
		}
		.satisfies_expression {
			return c.check_satisfies_expression(node)
		}
		.type_of_expression {
			return c.check_typeof_expression(node)
		}
		.await_expression {
			return c.check_await_expression(node, contextual)
		}
		.yield_expression {
			return c.check_yield_expression(node, contextual)
		}
		.prefix_unary_expression {
			return c.check_prefix_unary_expression(node)
		}
		.postfix_unary_expression {
			return c.check_postfix_unary_expression(node)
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
		.big_int_literal, .regular_expression_literal, .non_null_expression, .void_expression,
		.delete_expression, .spread_element, .class_expression, .jsx_element,
		.jsx_self_closing_element, .jsx_fragment {
			return c.check_expression_rare_cold(k, node)
		}
		.meta_property {
			return c.store.any_type
		}
		else {
			return c.store.any_type
		}
	}
}

@[noinline]
fn (mut c Checker) check_identifier_flow_slow(node mem.NodeId, decl_ty mem.TypeId) mem.TypeId {
	return c.get_flow_type_of_reference(node, decl_ty, decl_ty, mem.nil_node_id)
}

@[noinline]
fn (mut c Checker) check_identifier(node mem.NodeId) mem.TypeId {
	atom := c.sf.tree.identifier_atom(node)
	if atom != mem.empty_atom_id {
		if atom == c.undefined_atom {
			return c.store.undefined_type
		}
		rkey := if u32(c.sf.file_id) > 0 && u32(c.sf.file_id) < 65536 && u32(node) > 0
			&& u32(node) < 0x1000_0000 {
			(u64(u32(c.sf.file_id)) << 32) | (u64(u32(node)) << 4)
		} else {
			u64(0)
		}
		mut sym_id := nil_global_symbol_id
		if rkey != 0 && !isnil(c.res_sym_l1) {
			if cached := c.res_sym_l1_get(rkey) {
				sym_id = GlobalSymbolId(cached - 1)
			} else {
				sym_id = c.check_identifier_resolve_miss(node, atom, rkey)
			}
		} else {
			sym_id = c.check_identifier_resolve_miss(node, atom, rkey)
		}
		if sym_id == nil_global_symbol_id {
			return c.check_identifier_unresolved(node, atom)
		}
		decl_ty := c.get_type_of_symbol(sym_id)
		if _unlikely_(c.flow_depth == 0 && !c.suppress_errors && !c.sf.is_declaration_file) {
			c.check_tdz_usage_before_decl(sym_id, node)
		}
		if isnil(c.bf) || c.bf.flows.nodes.len <= 1 || c.bf.flow_of(node) == mem.nil_flow_id {
			return decl_ty
		}
		return c.check_identifier_flow_slow(node, decl_ty)
	}
	return c.check_identifier_text_fallback(node)
}

@[direct_array_access; inline]
fn (c &Checker) current_global_id_expr_fast(local_sym mem.SymbolId) GlobalSymbolId {
	if c.file_idx >= 0 && c.file_idx < c.env.files.len
		&& voidptr(c.env.files[c.file_idx]) == voidptr(c.sf) {
		return c.env.get_global_by_idx(c.file_idx, local_sym)
	}
	return c.env.get_global_id(c.sf.file_id, local_sym)
}

@[noinline]
fn (mut c Checker) store_resolved_sym_nonshared(rkey u64, val u32) {
	c.store.resolved_sym_cache.set(rkey, val)
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_value_name_atom_miss_slow(node mem.NodeId, atom mem.AtomId, rkey u64) GlobalSymbolId {
	if atom == mem.empty_atom_id || isnil(c.bf) {
		return nil_global_symbol_id
	}
	if voidptr(c.cur_nr.bound) != voidptr(c.bf) {
		c.sync_cur_nr_fast()
	}
	mut skip_local := c.bf.symbols.items.len <= 1 && atom != c.cur_nr.const_atom
	mut ring := unsafe { &UnionCallRing(nil) }
	if !skip_local {
		if !isnil(c.bf.atom_bloom_ptr) {
			if atom != c.cur_nr.const_atom && atom != c.cur_nr.default_atom
				&& !c.bf.may_contain_atom(atom) {
				skip_local = true
			}
		} else {
			ring = unsafe { c.worker_ring() }
			if !isnil(ring) {
				if ring.cur_bf_atom_bloom_ptr != voidptr(c.bf) {
					if c.file_idx == c.checking_file_idx || c.checking_file_idx < 0 {
						ring.cur_bf_atom_bloom_ptr = voidptr(c.bf)
						ring.cur_bf_atom_bloom_ok = false
						ring.cur_bf_bloom_lookups = 1
					}
				} else if ring.cur_bf_atom_bloom_ok {
					if atom != c.cur_nr.const_atom && atom != c.cur_nr.default_atom
						&& !bf_atom_bloom_test(unsafe { &ring.cur_bf_atom_bloom[0] }, atom) {
						skip_local = true
					}
				} else if ring.cur_bf_bloom_lookups == 1 {
					c.init_cur_bf_bloom(mut ring)
				}
			}
		}
	}
	mut sym_id := nil_global_symbol_id
	if !skip_local {
		local_sym := c.cur_nr.resolve_atom(node, atom, binder.sym_value | binder.sym_alias)
		if local_sym != mem.nil_symbol_id {
			gid := c.current_global_id_expr_fast(local_sym)
			if gid != nil_global_symbol_id {
				if (c.env.symbol_flags(gid) & binder.sym_alias) != 0 {
					target := c.resolve_alias(gid)
					if target != nil_global_symbol_id && target != gid
						&& (c.env.symbol_flags(target) & binder.sym_alias) == 0
						&& (c.env.symbol_flags(target) & binder.sym_value) == 0 {
						// Value-only / non-type alias check: fall through to module/global scope.
					} else {
						sym_id = gid
					}
				} else {
					sym_id = gid
				}
			}
		}
	}
	if sym_id == nil_global_symbol_id && node != mem.nil_node_id && c.bf.symbols.items.len > 1 {
		if isnil(ring) {
			ring = unsafe { c.worker_ring() }
		}
		if c.bf_has_mod_decls_cached(ring) {
			sym_id = c.resolve_in_enclosing_modules(node, atom, binder.sym_value | binder.sym_alias)
		}
	}
	if sym_id == nil_global_symbol_id {
		ggid := c.env.lookup_global_atom(atom)
		if ggid != nil_global_symbol_id
			&& (c.env.symbol_flags(ggid) & (binder.sym_value | binder.sym_alias)) != 0 {
			sym_id = ggid
		}
	}
	if rkey != 0 {
		val := u32(sym_id) + 1
		c.res_sym_l1_put(rkey, val)
		if c.store.shared {
			c.res_sym_l2_put(rkey, val)
		} else {
			c.store_resolved_sym_nonshared(rkey, val)
		}
	}
	return sym_id
}

@[inline]
fn (c &Checker) res_sym_l2_get(rkey u64) ?u32 {
	if !isnil(c.shared_sym_types) && c.shared_sym_types.tags[3] != 0
		&& c.worker_id >= 0 && u64(c.worker_id) < c.shared_sym_types.tags[2] {
		l2_slots := if c.shared_sym_types.tags[4] != 0 {
			int(c.shared_sym_types.tags[4])
		} else {
			res_sym_l2_slots
		}
		l2_base := unsafe { &ResSymL2Slot(voidptr(c.shared_sym_types.tags[3])) + (c.worker_id * l2_slots) }
		l2_idx := (((rkey ^ (rkey >> 29)) * u64(0x9e37_79b9_7f4a_7c15)) >> 32) & u64(l2_slots - 2)
		s0 := unsafe { &l2_base[l2_idx] }
		if s0.key == rkey {
			return s0.val
		}
		s1 := unsafe { &l2_base[l2_idx + 1] }
		if s1.key == rkey {
			return s1.val
		}
	}
	return none
}

@[inline]
fn (mut c Checker) res_sym_l2_put(rkey u64, val u32) {
	if !isnil(c.shared_sym_types) && c.shared_sym_types.tags[3] != 0
		&& c.worker_id >= 0 && u64(c.worker_id) < c.shared_sym_types.tags[2] {
		l2_slots := if c.shared_sym_types.tags[4] != 0 {
			int(c.shared_sym_types.tags[4])
		} else {
			res_sym_l2_slots
		}
		l2_base := unsafe { &ResSymL2Slot(voidptr(c.shared_sym_types.tags[3])) + (c.worker_id * l2_slots) }
		l2_idx := (((rkey ^ (rkey >> 29)) * u64(0x9e37_79b9_7f4a_7c15)) >> 32) & u64(l2_slots - 2)
		s0 := unsafe { &l2_base[l2_idx] }
		s1 := unsafe { &l2_base[l2_idx + 1] }
		mut dst := if s0.key == 0 {
			s0
		} else if s1.key == 0 {
			s1
		} else if ((rkey >> 4) & 1) == 0 {
			s0
		} else {
			s1
		}
		dst.key = rkey
		dst.val = val
	}
}

@[noinline]
fn (mut c Checker) check_identifier_resolve_miss(node mem.NodeId, atom mem.AtomId, rkey u64) GlobalSymbolId {
	if rkey != 0 {
		if c.store.shared {
			if cached := c.res_sym_l2_get(rkey) {
				c.res_sym_l1_put(rkey, cached)
				return GlobalSymbolId(cached - 1)
			}
		} else if cached := c.store.resolved_sym_cache.get(rkey) {
			c.res_sym_l1_put(rkey, cached)
			return GlobalSymbolId(cached - 1)
		}
	}
	return c.resolve_value_name_atom_miss_slow(node, atom, rkey)
}

@[noinline]
fn (mut c Checker) check_identifier_unresolved(node mem.NodeId, atom mem.AtomId) mem.TypeId {
	name := c.atom_text(atom)
	if atom == c.arguments_atom && c.is_in_non_arrow_function(node) {
		gid := c.env.lookup_global_atom(c.intern_atom('IArguments'))
		if gid != nil_global_symbol_id {
			return c.get_declared_type_of_symbol(gid)
		}
		return c.create_arguments_fallback_type()
	}
	ns_sym := c.resolve_name_atom(node, atom, binder.sym_namespace_module | binder.sym_alias)
	if ns_sym != nil_global_symbol_id {
		rsym := c.resolve_alias(ns_sym)
		rf := c.env.symbol_flags(rsym)
		if (rf & binder.sym_namespace_module) != 0 && (rf & binder.sym_value) == 0 {
			p := c.sf.tree.parent(node)
			if p == mem.nil_node_id || c.sf.kind(p) != .export_assignment {
				c.error_at_node(node, 2708, name)
			}
			return c.store.error_type
		}
	}
	if c.check_and_report_error_for_missing_prefix(node, atom, name) {
		return c.store.error_type
	}
	type_sym := c.resolve_name_atom(node, atom, binder.sym_type)
	if type_sym != nil_global_symbol_id {
		c.error_at_node(node, 2693, name)
		return c.store.error_type
	}
	req_lib := known_lib_for_global_identifier(name)
	if req_lib != '' {
		c.error_at_node(node, 2583, name, req_lib)
		return c.store.error_type
	}
	p_node := c.sf.tree.parent(node)
	if p_node != mem.nil_node_id && c.sf.kind(p_node) == .shorthand_property_assignment
		&& c.sf.tree.name_of(p_node) == node {
		c.error_at_node(node, 18004, name)
		return c.store.error_type
	}
	c.report_cannot_find_name(node, name)
	return c.store.error_type
}

fn spelling_levenshtein_tenths(s1 []rune, s2 []rune, max_val int, mut prev []int, mut curr []int) int {
	n1 := s1.len
	n2 := s2.len
	big := max_val + 1
	for j := 0; j <= n2; j++ {
		prev[j] = j * 10
	}
	for i := 1; i <= n1; i++ {
		c1 := s1[i - 1]
		c1_low := if c1 >= `A` && c1 <= `Z` { c1 + 32 } else { c1 }
		mut min_j := ((i * 10) - max_val + 9) / 10
		if min_j < 1 {
			min_j = 1
		}
		mut max_j := ((i * 10) + max_val) / 10
		if max_j > n2 {
			max_j = n2
		}
		mut col_min := i * 10
		curr[0] = col_min
		for j := 1; j < min_j; j++ {
			curr[j] = big
		}
		for j := min_j; j <= max_j; j++ {
			c2 := s2[j - 1]
			mut dist := prev[j] + 10
			if curr[j - 1] + 10 < dist {
				dist = curr[j - 1] + 10
			}
			if c1 == c2 {
				if prev[j - 1] < dist {
					dist = prev[j - 1]
				}
			} else {
				c2_low := if c2 >= `A` && c2 <= `Z` { c2 + 32 } else { c2 }
				sub_cost := if c1_low == c2_low { 1 } else { 20 }
				if prev[j - 1] + sub_cost < dist {
					dist = prev[j - 1] + sub_cost
				}
			}
			curr[j] = dist
			if dist < col_min {
				col_min = dist
			}
		}
		for j := max_j + 1; j <= n2; j++ {
			curr[j] = big
		}
		if col_min > max_val {
			return -1
		}
		for j := 0; j <= n2; j++ {
			prev[j] = curr[j]
		}
	}
	res := prev[n2]
	return if res > max_val { -1 } else { res }
}

fn spelling_ascii_eq_fold(a string, b string) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		ca := a[i]
		cb := b[i]
		la := if ca >= `A` && ca <= `Z` { ca + 32 } else { ca }
		lb := if cb >= `A` && cb <= `Z` { cb + 32 } else { cb }
		if la != lb {
			return false
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) get_spelling_suggestion_for_value_name(node mem.NodeId, name string) string {
	if name == '' || isnil(c.bf) || !c.can_emit_diag() || c.flow_depth != 0 || c.is_part_worker {
		return ''
	}
	name_runes := name.runes()
	max_len_diff := if int(f64(name_runes.len) * 0.34) > 2 {
		int(f64(name_runes.len) * 0.34)
	} else {
		2
	}
	mut best_dist := int(f64(name_runes.len) * 0.4) * 10 + 9
	mut best_name := ''
	mut has_best := false
	max_buf := name_runes.len + max_len_diff + 2
	mut prev := []int{len: max_buf}
	mut curr := []int{len: max_buf}
	mut cur := node
	for cur != mem.nil_node_id {
		tbl := c.bf.locals_of(cur)
		if tbl != binder.nil_symbol_table_id {
			ks := c.bf.symbol_tables.keys(tbl)
			for atom in ks {
				cand := c.atom_text(atom)
				if cand == '' || cand == name || cand[0] == `"` || cand[0] == 0xfe {
					continue
				}
				sym_id := c.bf.symbol_tables.get(tbl, atom)
				if sym_id == mem.nil_symbol_id {
					continue
				}
				sflags := c.bf.combined_local_and_export_flags(sym_id)
				if (sflags & binder.sym_value) == 0 && (sflags & binder.sym_alias) == 0 {
					continue
				}
				if cand.len < 3 && !spelling_ascii_eq_fold(cand, name) {
					continue
				}
				cand_runes := cand.runes()
				max_l := if cand_runes.len > name_runes.len {
					cand_runes.len
				} else {
					name_runes.len
				}
				min_l := if cand_runes.len < name_runes.len {
					cand_runes.len
				} else {
					name_runes.len
				}
				if max_l - min_l > max_len_diff {
					unsafe {
						cand_runes.free()
					}
					continue
				}
				d := spelling_levenshtein_tenths(name_runes, cand_runes, best_dist, mut prev,
					mut curr)
				unsafe {
					cand_runes.free()
				}
				if d < 0 {
					continue
				}
				if (sflags & binder.sym_value) == 0 {
					gid := c.current_global_id(sym_id)
					if gid == nil_global_symbol_id {
						continue
					}
					rsym := c.resolve_alias(gid)
					if (c.env.symbol_flags(rsym) & binder.sym_value) == 0 {
						continue
					}
				}
				if d < best_dist || !has_best || (d == best_dist && cand < best_name) {
					best_dist = d
					best_name = cand
					has_best = true
				}
			}
			// ks is borrowed directly from symbol_tables (do NOT free it)
		}
		cur = c.sf.tree.parent(cur)
	}
	unsafe {
		prev.free()
		curr.free()
		name_runes.free()
	}
	return best_name
}

@[noinline]
fn (mut c Checker) report_cannot_find_name(node mem.NodeId, name string) {
	sug := c.get_spelling_suggestion_for_value_name(node, name)
	if sug != '' {
		c.error_at_node(node, 2552, name, sug)
	} else {
		c.error_at_node(node, 2304, name)
	}
}

@[noinline]
fn (mut c Checker) check_and_report_error_for_missing_prefix(err_node mem.NodeId, atom mem.AtomId, name string) bool {
	if err_node == mem.nil_node_id || c.sf.kind(err_node) != .identifier {
		return false
	}
	mut cur := c.sf.tree.parent(err_node)
	mut container := mem.nil_node_id
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k in [.function_declaration, .function_expression, .method_declaration, .constructor,
			.get_accessor, .set_accessor, .property_declaration, .class_static_block_declaration] {
			container = cur
			break
		}
		if k in [.class_declaration, .class_expression, .source_file] {
			break
		}
		cur = c.sf.tree.parent(cur)
	}
	if container == mem.nil_node_id {
		return false
	}
	mut loc := container
	for loc != mem.nil_node_id {
		parent := c.sf.tree.parent(loc)
		if parent == mem.nil_node_id {
			break
		}
		pk := c.sf.kind(parent)
		if pk == .class_declaration || pk == .class_expression {
			cls_sym := c.get_resolved_symbol(parent)
			if cls_sym == nil_global_symbol_id {
				break
			}
			if !c.resolving_symbols.contains(u64(cls_sym)) {
				ctor_ty := c.get_type_of_symbol(cls_sym)
				if ctor_ty != mem.nil_type_id && c.get_property_of_type(ctor_ty, atom) != none {
					c.error_at_node(err_node, 2662, name, c.env.symbol_name(cls_sym))
					return true
				}
			}
		}
		loc = parent
	}
	return false
}

@[noinline]
fn (mut c Checker) check_identifier_text_fallback(node mem.NodeId) mem.TypeId {
	name := c.sf.tree.identifier_text(node)
	if name == 'undefined' {
		return c.store.undefined_type
	}
	sym_id := c.resolve_name(node, name, binder.sym_value | binder.sym_alias)
	if sym_id == nil_global_symbol_id {
		if name == 'arguments' && c.is_in_non_arrow_function(node) {
			gid := c.env.lookup_global_atom(c.intern_atom('IArguments'))
		if gid != nil_global_symbol_id {
				return c.get_declared_type_of_symbol(gid)
			}
			return c.create_arguments_fallback_type()
		}
		ns_sym := c.resolve_name(node, name, binder.sym_namespace_module | binder.sym_alias)
		if ns_sym != nil_global_symbol_id {
			rsym := c.resolve_alias(ns_sym)
			rf := c.env.symbol_flags(rsym)
			if (rf & binder.sym_namespace_module) != 0 && (rf & binder.sym_value) == 0 {
				p := c.sf.tree.parent(node)
				if p == mem.nil_node_id || c.sf.kind(p) != .export_assignment {
					c.error_at_node(node, 2708, name)
				}
				return c.store.error_type
			}
		}
		if c.check_and_report_error_for_missing_prefix(node, c.intern_atom(name), name) {
			return c.store.error_type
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
		p_node := c.sf.tree.parent(node)
		if p_node != mem.nil_node_id && c.sf.kind(p_node) == .shorthand_property_assignment
			&& c.sf.tree.name_of(p_node) == node {
			c.error_at_node(node, 18004, name)
			return c.store.error_type
		}
		c.report_cannot_find_name(node, name)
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
	mut s_props := [1]PropertyInfo{}
	s_props[0] = new_property_info(c.intern_atom('length'), c.store.number_type)
	mut s_ix := [1]IndexInfo{}
	s_ix[0] = IndexInfo{
		key_type:   c.store.number_type
		value_type: c.store.any_type
	}
	return c.create_anonymous_object_type(ptr_view(unsafe { &s_props[0] }, 1),
		empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
		ptr_view(unsafe { &s_ix[0] }, 1), of_anonymous)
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

@[noinline]
fn (mut c Checker) check_this_before_super_in_ctor(this_node mem.NodeId) {
	mut cur := c.sf.tree.parent(this_node)
	mut ctor_node := mem.nil_node_id
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .constructor {
			ctor_node = cur
			break
		}
		if k in [.function_declaration, .function_expression, .method_declaration, .arrow_function,
			.get_accessor, .set_accessor, .computed_property_name, .class_declaration,
			.class_expression, .source_file] {
			return
		}
		cur = c.sf.tree.parent(cur)
	}
	if ctor_node == mem.nil_node_id {
		return
	}
	cls := c.sf.tree.parent(ctor_node)
	if cls == mem.nil_node_id
		|| c.sf.kind(cls) !in [.class_declaration, .class_expression] {
		return
	}
	mut has_non_null_extends := false
	for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cls, &ast.slot_heritage_clauses)) {
		tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
		if tok == .extends_keyword {
			types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
			if types.len > 0 {
				_, expr := c.unwrap_heritage_expr_node(types[0])
				if expr != mem.nil_node_id
					&& c.sf.kind(binder.skip_parentheses(c.sf, expr)) != .null_keyword {
					has_non_null_extends = true
				}
			}
			break
		}
	}
	if !has_non_null_extends {
		return
	}
	// Find first `super(...)` call end offset inside `ctor_node` (excluding nested functions/classes).
	ctor_end := c.sf.end(ctor_node)
	this_pos := c.sf.pos(this_node)
	mut first_super_end := ctor_end + 1
	mut stack := []mem.NodeId{cap: 16}
	body := c.sf.tree.body_of(ctor_node)
	if body != mem.nil_node_id {
		stack << body
	}
	for stack.len > 0 {
		nid := stack.pop()
		if nid == mem.nil_node_id {
			continue
		}
		nk := c.sf.kind(nid)
		if nk in [.function_declaration, .function_expression, .method_declaration, .arrow_function,
			.get_accessor, .set_accessor, .class_declaration, .class_expression] {
			continue
		}
		if nk == .call_expression {
			ex := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(nid))
			if ex != mem.nil_node_id && c.sf.kind(ex) == .super_keyword {
				send := c.sf.end(nid)
				if send < first_super_end {
					first_super_end = send
				}
			}
		}
		cls_i := c.sf.tree.class(nid)
		mut walk := ast.class_walk[cls_i]
		mut slot_idx := 0
		for walk != 0 {
			code := u8(walk & 0xf)
			val := c.sf.tree.slot(nid, slot_idx)
			if val != 0 {
				if code == ast.walk_node_list || code == ast.walk_modifier_list
					|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
					list_id := mem.NodeListId(val)
					if list_id > mem.empty_node_list_id {
						meta := c.sf.tree.list_meta(list_id)
						start := int(meta.start)
						end := start + int(meta.len)
						for i in start .. end {
							ch := c.sf.tree.list_nodes[i]
							if ch != mem.nil_node_id {
								stack << ch
							}
						}
					}
				} else if code != ast.walk_stop {
					stack << mem.NodeId(val)
				}
			}
			walk >>= 4
			slot_idx++
		}
	}
	unsafe {
		stack.free()
	}
	if this_pos < first_super_end {
		c.error_at_node(this_node, 17009)
	}
}

@[noinline]
fn (mut c Checker) check_this_expression(node mem.NodeId) mem.TypeId {
	if c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors {
		c.check_this_before_super_in_ctor(node)
	}
	mut cur := c.sf.tree.parent(node)
	mut is_static_member := false
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .class_declaration || k == .class_expression {
			csym := c.get_resolved_symbol(cur)
			if csym != nil_global_symbol_id {
				if is_static_member {
					return c.get_type_of_symbol(csym)
				}
				return c.get_or_alloc_this_type(c.get_declared_type_of_symbol(csym))
			}
			return c.store.any_type
		}
		if k == .method_declaration || k == .property_declaration || k == .get_accessor
			|| k == .set_accessor {
			if binder.is_static(c.sf, cur) {
				is_static_member = true
			}
		} else if k == .class_static_block_declaration {
			is_static_member = true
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
			if k == .method_declaration && (c.sf.kind(c.sf.tree.parent(cur)) == .class_declaration
				|| c.sf.kind(c.sf.tree.parent(cur)) == .class_expression) {
				cur = c.sf.tree.parent(cur)
				continue
			}
			if k == .method_declaration && c.sf.kind(c.sf.tree.parent(cur)) == .object_literal_expression {
				fn_ctx := c.get_contextual_type_for_node(cur)
				if fn_ctx != mem.nil_type_id {
					eff_ctx := c.get_non_nullable_type(fn_ctx)
					for sid in c.get_call_signatures_of_type(eff_ctx) {
						sthis := c.get_sig_this_type(sid)
						if sthis != mem.nil_type_id {
							return sthis
						}
					}
				}
				obj_lit := c.sf.tree.parent(cur)
				ctx_obj := c.get_contextual_type_for_node(obj_lit)
				if ctx_obj != mem.nil_type_id {
					return ctx_obj
				}
				return c.store.any_type
			}
			if k == .function_expression && c.sf.kind(c.sf.tree.parent(cur)) == .property_assignment {
				fn_ctx := c.get_contextual_type_for_node(cur)
				if fn_ctx != mem.nil_type_id {
					eff_ctx := c.get_non_nullable_type(fn_ctx)
					for sid in c.get_call_signatures_of_type(eff_ctx) {
						sthis := c.get_sig_this_type(sid)
						if sthis != mem.nil_type_id {
							return sthis
						}
					}
				}
				prop_p := c.sf.tree.parent(cur)
				if c.sf.kind(c.sf.tree.parent(prop_p)) == .object_literal_expression {
					obj_lit := c.sf.tree.parent(prop_p)
					ctx_obj := c.get_contextual_type_for_node(obj_lit)
					if ctx_obj != mem.nil_type_id {
						return ctx_obj
					}
					return c.store.any_type
				}
			}
			if k == .function_expression {
				fn_par := binder.walk_up_parenthesized_expressions(c.sf, c.sf.tree.parent(cur))
				if fn_par != mem.nil_node_id && c.sf.kind(fn_par) == .binary_expression {
					op := c.sf.kind(c.sf.tree.get_node_field_row(fn_par, &ast.slot_operator_token))
					if op == .equals_token {
						lhs := binder.skip_parentheses(c.sf, c.sf.tree.get_node_field_row(fn_par,
							&ast.slot_left))
						if c.sf.kind(lhs) == .property_access_expression {
							recv := c.sf.tree.expression_of(lhs)
							recv_ty := c.check_expression(recv)
							if recv_ty != mem.nil_type_id {
								return recv_ty
							}
						}
					}
				}
				fn_ctx := c.get_contextual_type_for_node(cur)
				if fn_ctx != mem.nil_type_id {
					eff_ctx := c.get_non_nullable_type(fn_ctx)
					mut this_tys := []mem.TypeId{}
					if (c.store.flags(eff_ctx) & tf_union) != 0 {
						for m in c.get_union_members(eff_ctx) {
							for sid in c.get_call_signatures_of_type(m) {
								sthis := c.get_sig_this_type(sid)
								if sthis != mem.nil_type_id && !arr_contains_type_id(this_tys, sthis) {
									this_tys << sthis
								}
							}
						}
					} else {
						for sid in c.get_call_signatures_of_type(eff_ctx) {
							sthis := c.get_sig_this_type(sid)
							if sthis != mem.nil_type_id && !arr_contains_type_id(this_tys, sthis) {
								this_tys << sthis
							}
						}
					}
					if this_tys.len > 0 {
						res_tt := c.get_union_type(this_tys)
						unsafe {
							this_tys.free()
						}
						return res_tt
					}
					unsafe {
						this_tys.free()
					}
				}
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

@[noinline]
fn (mut c Checker) check_super_expression(node mem.NodeId) mem.TypeId {
	mut is_static_member := false
	mut cur := c.sf.tree.parent(node)
	mut cls := mem.nil_node_id
	mut in_computed_prop := false
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .computed_property_name {
			in_computed_prop = true
		} else if k == .class_declaration || k == .class_expression {
			cls = cur
			break
		}
		if k == .method_declaration || k == .property_declaration || k == .get_accessor
			|| k == .set_accessor {
			if binder.is_static(c.sf, cur) {
				is_static_member = true
			}
			pk := c.sf.kind(c.sf.tree.parent(cur))
			if pk != .class_declaration && pk != .class_expression {
				break
			}
		} else if k == .class_static_block_declaration {
			is_static_member = true
		} else if k == .function_declaration || k == .function_expression {
			break
		}
		cur = c.sf.tree.parent(cur)
	}
	if in_computed_prop {
		if c.can_emit_diag() {
			c.error_at_node(node, 2466)
		}
		return c.store.error_type
	}
	if cls != mem.nil_node_id {
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cls, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
				if types.len > 0 {
					if is_static_member {
						_, expr := c.unwrap_heritage_expr_node(types[0])
						if expr != mem.nil_node_id {
							return c.check_expression(expr)
						}
					}
					return c.get_type_from_heritage_clause_element(types[0])
				}
			}
		}
	}
	return c.store.any_type
}

fn (mut c Checker) check_array_literal_as_tuple(node mem.NodeId, preserve_literals bool) mem.TypeId {
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(node))
	mut out_elems := []TupleElementInfo{cap: elems.len}
	for el in elems {
		if c.sf.kind(el) == .spread_element {
			sp_expr := c.sf.tree.expression_of(el)
			sp := c.check_expression(sp_expr)
			if c.store.kind(sp) == .tuple {
				for se in c.store.tuple_elem_slice(c.store.get(sp).scalar0, c.store.get(sp).scalar1) {
					out_elems << se
				}
			} else if c.is_array_type(sp) {
				out_elems << TupleElementInfo{
					flags:        elem_rest
					element_type: c.get_element_type_of_array_type(sp)
					is_rest:      true
				}
			} else {
				_ = c.check_spread_iterated_type_in_array(sp_expr, sp)
				out_elems << TupleElementInfo{
					flags:        elem_variadic
					element_type: sp
					is_rest:      true
				}
			}
			continue
		}
		et := c.check_expression(el)
		eff_et := if preserve_literals {
			c.store.get_regular_type_of_literal_type(et)
		} else {
			c.get_widened_type(et)
		}
		out_elems << TupleElementInfo{
			flags:        elem_required
			element_type: eff_et
		}
	}
	return c.store.create_tuple_type(out_elems, false, mem.nil_type_id)
}

@[noinline]
fn (mut c Checker) try_get_iterated_type_in_array(sp mem.TypeId, depth int) (mem.TypeId, bool) {
	if depth > 8 || sp == mem.nil_type_id {
		return c.store.any_type, true
	}
	sf := c.store.flags(sp)
	if (sf & tf_any) != 0 {
		return c.store.any_type, true
	}
	if c.is_array_type(sp) {
		return c.get_element_type_of_array_type(sp), true
	}
	d := c.store.get(sp)
	if d.kind == .tuple {
		return c.get_iterated_type(sp), true
	}
	if (sf & tf_string_like) != 0 {
		return c.store.string_type, true
	}
	if (sf & tf_union) != 0 {
		mut parts := []mem.TypeId{cap: int(d.scalar1)}
		mut all_ok := true
		for i in 0 .. d.scalar1 {
			pt, ok := c.try_get_iterated_type_in_array(c.store.type_list_at(d.scalar0 + i),
				depth + 1)
			if !ok {
				all_ok = false
			}
			parts << pt
		}
		res := c.get_union_type(parts)
		unsafe {
			parts.free()
		}
		return res, all_ok
	}
	if (sf & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(sp)
		if con != mem.nil_type_id && con != sp {
			return c.try_get_iterated_type_in_array(con, depth + 1)
		}
		return c.store.any_type, false
	}
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		sym_id := c.store.get(d.type0).symbol
		if sym_id != nil_global_symbol_id {
			sname := c.atom_text(c.env.get_symbol_compact(sym_id).name_atom)
			if sname in ['Set', 'SetIterator', 'MapIterator', 'ArrayIterator', 'Iterable',
				'IterableIterator', 'Generator', 'Map'] {
				return c.get_iterated_type(sp), true
			}
		}
	}
	if prop := c.get_property_of_type(sp, c.iter_atom) {
		csigs := c.get_call_signatures_of_type(prop.prop_type)
		mut zero_sig := mem.nil_signature_id
		for cs in csigs {
			if c.store.get_sig(cs).min_arg_count == 0 {
				zero_sig = cs
				break
			}
		}
		unsafe {
			csigs.free()
		}
		if zero_sig != mem.nil_signature_id {
			iter_obj := c.get_sig_ret_type(zero_sig)
			if iter_obj == mem.nil_type_id || (c.store.flags(iter_obj) & tf_any) != 0 {
				return c.store.any_type, true
			}
			next_atom := if c.next_atom != mem.empty_atom_id {
				c.next_atom
			} else {
				c.intern_atom('next')
			}
			if next_prop := c.get_property_of_type(iter_obj, next_atom) {
				nsigs := c.get_call_signatures_of_type(next_prop.prop_type)
				if nsigs.len > 0 {
					next_ret := c.get_sig_ret_type(nsigs[0])
					unsafe {
						nsigs.free()
					}
					if next_ret == mem.nil_type_id || (c.store.flags(next_ret) & tf_any) != 0 {
						return c.store.any_type, true
					}
					done_atom := if c.done_atom != mem.empty_atom_id {
						c.done_atom
					} else {
						c.intern_atom('done')
					}
					val_atom := if c.value_atom != mem.empty_atom_id {
						c.value_atom
					} else {
						c.intern_atom('value')
					}
					if (c.store.flags(next_ret) & tf_union) != 0 {
						umems := c.get_union_members(next_ret)
						mut vtypes := []mem.TypeId{cap: umems.len}
						for um in umems {
							if dp := c.get_property_of_type(um, done_atom) {
								if dp.prop_type == c.store.true_type
									|| dp.prop_type == c.store.regular_true_type {
									continue
								}
							}
							if vp := c.get_property_of_type(um, val_atom) {
								vtypes << vp.prop_type
							}
						}
						if vtypes.len > 0 {
							vres := c.get_union_type(vtypes)
							unsafe {
								vtypes.free()
							}
							return vres, true
						}
						unsafe {
							vtypes.free()
						}
					} else if vp := c.get_property_of_type(next_ret, val_atom) {
						return vp.prop_type, true
					}
					return c.store.any_type, true
				}
				unsafe {
					nsigs.free()
				}
			}
			return c.store.any_type, false
		}
	}
	return c.get_iterated_type(sp), false
}

@[noinline]
fn (mut c Checker) check_spread_iterated_type_in_array(spread_expr mem.NodeId, sp mem.TypeId) mem.TypeId {
	ty, ok := c.try_get_iterated_type_in_array(sp, 0)
	if !ok && (int(c.env.options.get_emit_script_target()) >= 2
		|| c.env.options.downlevel_iteration.is_true()) && c.can_emit_diag() {
		c.error_at_node(spread_expr, 2488, c.type_to_string(sp))
	}
	return ty
}

@[noinline]
fn (mut c Checker) check_array_literal(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	return c.check_array_literal_ex(node, contextual, false)
}

@[noinline]
fn (mut c Checker) check_array_literal_ex(node mem.NodeId, contextual mem.TypeId, preserve_literals bool) mem.TypeId {
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(node))
	nn_ctx := if contextual != mem.nil_type_id {
		c.get_non_nullable_type(contextual)
	} else {
		mem.nil_type_id
	}
	if elems.len >= 32 && !preserve_literals && c.deferred_check_active && c.flow_depth == 0
		&& !c.suppress_errors && c.file_idx == c.checking_file_idx
		&& c.active_collect_fn == mem.nil_node_id && c.part_end_pos < 0
		&& node != c.active_deferred_node && c.resolving_members.count() == 0
		&& c.resolving_symbols.count() == 0 && c.resolving_type_nodes.count() == 0
		&& c.in_progress_props.len == 0 && c.active_call_exprs.count() == 0
		&& (c.sf.end(node) - c.sf.pos(node)) >= 1024 {
		if contextual == mem.nil_type_id {
			p := c.sf.tree.parent(node)
			if p != mem.nil_node_id && c.sf.kind(p) in [.expression_statement, .void_expression] {
				c.deferred_check_items << DeferredCheckItem{
					node: node
					kind: 1
				}
				return c.store.any_type
			}
		} else if c.sf.kind(c.sf.tree.parent(node)) == .variable_declaration
			&& (c.store.flags(contextual) & tf_union) == 0 && c.is_array_type(nn_ctx)
			&& !c.type_has_actual_tp_depth(nn_ctx, 0) {
			c.deferred_check_items << DeferredCheckItem{
				node:   node
				ctx_ty: contextual
				kind:   2
			}
			return contextual
		}
	}
	has_spread := elems.len > 0 && elems.any(c.sf.kind(it) == .spread_element)
	mut arr_ctx := nn_ctx
	if has_spread && arr_ctx != mem.nil_type_id && c.store.kind(arr_ctx) == .type_reference {
		d_ref := c.store.get(arr_ctx)
		if d_ref.type0 != mem.nil_type_id
			&& (c.store.get(d_ref.type0).object_flags & of_alias_target) != 0 {
			prev_sup := c.suppress_errors
			prev_hit := c.suppressed_diag_hit
			c.suppress_errors = true
			exp := c.expand_deferred_alias_type_ref(arr_ctx)
			c.suppress_errors = prev_sup
			c.suppressed_diag_hit = prev_hit
			if exp != mem.nil_type_id && exp != c.store.error_type {
				arr_ctx = c.get_non_nullable_type(exp)
			}
		}
	}
	if arr_ctx != mem.nil_type_id && c.store.kind(arr_ctx) == .tuple {
		t_elems := c.store.tuple_elem_slice(c.store.get(arr_ctx).scalar0, c.store.get(arr_ctx).scalar1)
		mut out_elems := []TupleElementInfo{cap: elems.len}
		for i, el in elems {
			if c.sf.kind(el) == .spread_element {
				sp_expr := c.sf.tree.expression_of(el)
				sp := c.check_expression(sp_expr)
				if c.store.kind(sp) == .tuple {
					for se in c.store.tuple_elem_slice(c.store.get(sp).scalar0, c.store.get(sp).scalar1) {
						out_elems << se
					}
				} else if c.is_array_type(sp) {
					out_elems << TupleElementInfo{
						flags:        elem_rest
						element_type: c.get_element_type_of_array_type(sp)
						is_rest:      true
					}
				} else {
					_ = c.check_spread_iterated_type_in_array(sp_expr, sp)
					out_elems << TupleElementInfo{
						flags:        elem_variadic
						element_type: sp
						is_rest:      true
					}
				}
				continue
			}
			ctx_e := if i < t_elems.len { t_elems[i].element_type } else { mem.nil_type_id }
			et := c.check_expression_with_contextual_type(el, ctx_e)
			out_elems << TupleElementInfo{
				flags:        elem_required
				element_type: c.store.get_regular_type_of_literal_type(et)
			}
		}
		if out_elems.len == 1 && out_elems[0].is_rest && out_elems[0].flags == elem_rest {
			et_arr := out_elems[0].element_type
			unsafe {
				out_elems.free()
			}
			return c.create_array_type(et_arr, false)
		}
		return c.store.create_tuple_type(out_elems, false, mem.nil_type_id)
	}
	if arr_ctx != mem.nil_type_id && (c.store.flags(arr_ctx) & tf_union) != 0 {
		u_mems := c.get_union_members(arr_ctx)
		if elems.len <= 8 && u_mems.len <= 8 {
			mut s_compat := [8]mem.TypeId{}
			mut cn := 0
			mut any_rest := false
			for um in u_mems {
				umd := c.store.get(um)
				if umd.kind == .tuple {
					t_len := int(umd.scalar1)
					t_min := umd.tuple_min_length()
					mut has_r := false
					for ti in 0 .. t_len {
						if c.store.tuple_elem_at(umd.scalar0 + u32(ti)).is_rest {
							has_r = true
							break
						}
					}
					if elems.len >= t_min && (has_r || (!has_spread && elems.len <= t_len)) {
						s_compat[cn] = um
						cn++
						if has_r {
							any_rest = true
						}
					}
				}
			}
			if cn > 0 && (!has_spread || any_rest) {
				if has_spread {
					mut out_elems := []TupleElementInfo{cap: elems.len}
					for i, el in elems {
						if c.sf.kind(el) == .spread_element {
							sp_expr := c.sf.tree.expression_of(el)
							sp := c.check_expression(sp_expr)
							if c.store.kind(sp) == .tuple {
								for se in c.store.tuple_elem_slice(c.store.get(sp).scalar0,
									c.store.get(sp).scalar1) {
									out_elems << se
								}
							} else if c.is_array_type(sp) {
								out_elems << TupleElementInfo{
									flags:        elem_rest
									element_type: c.get_element_type_of_array_type(sp)
									is_rest:      true
								}
							} else {
								_ = c.check_spread_iterated_type_in_array(sp_expr, sp)
								out_elems << TupleElementInfo{
									flags:        elem_variadic
									element_type: sp
									is_rest:      true
								}
							}
							continue
						}
						mut s_cparts := [8]mem.TypeId{}
						mut cpn := 0
						for ci in 0 .. cn {
							tmd := c.store.get(s_compat[ci])
							if i < int(tmd.scalar1) {
								s_cparts[cpn] = c.store.tuple_elem_at(tmd.scalar0 + u32(i)).element_type
								cpn++
							}
						}
						ctx_e := if cpn > 0 {
							c.get_union_type(ptr_view(unsafe { &s_cparts[0] }, cpn))
						} else {
							mem.nil_type_id
						}
						et := c.check_expression_with_contextual_type(el, ctx_e)
						out_elems << TupleElementInfo{
							flags:        elem_required
							element_type: if ctx_e != mem.nil_type_id {
								c.store.get_regular_type_of_literal_type(et)
							} else {
								c.get_widened_type(et)
							}
						}
					}
					if out_elems.len == 1 && out_elems[0].is_rest
						&& out_elems[0].flags == elem_rest {
						et_arr := out_elems[0].element_type
						unsafe {
							out_elems.free()
						}
						return c.create_array_type(et_arr, false)
					}
					res_ct := c.store.create_tuple_type(out_elems, false, mem.nil_type_id)
					unsafe {
						out_elems.free()
					}
					return res_ct
				}
				mut s_out := [8]TupleElementInfo{}
				for i, el in elems {
					mut s_cparts := [8]mem.TypeId{}
					mut cpn := 0
					for ci in 0 .. cn {
						tmd := c.store.get(s_compat[ci])
						if i < int(tmd.scalar1) {
							s_cparts[cpn] = c.store.tuple_elem_at(tmd.scalar0 + u32(i)).element_type
							cpn++
						}
					}
					ctx_e := if cpn > 0 {
						c.get_union_type(ptr_view(unsafe { &s_cparts[0] }, cpn))
					} else {
						mem.nil_type_id
					}
					et := c.check_expression_with_contextual_type(el, ctx_e)
					s_out[i] = TupleElementInfo{
						flags:        elem_required
						element_type: if ctx_e != mem.nil_type_id {
							c.store.get_regular_type_of_literal_type(et)
						} else {
							c.get_widened_type(et)
						}
					}
				}
				return c.store.create_tuple_type(ptr_view(unsafe { &s_out[0] }, elems.len),
					false, mem.nil_type_id)
			}
		} else {
			mut compat_tuples := []mem.TypeId{cap: u_mems.len}
			mut any_rest := false
			for um in u_mems {
				umd := c.store.get(um)
				if umd.kind == .tuple {
					t_len := int(umd.scalar1)
					t_min := umd.tuple_min_length()
					mut has_r := false
					for ti in 0 .. t_len {
						if c.store.tuple_elem_at(umd.scalar0 + u32(ti)).is_rest {
							has_r = true
							break
						}
					}
					if elems.len >= t_min && (has_r || (!has_spread && elems.len <= t_len)) {
						compat_tuples << um
						if has_r {
							any_rest = true
						}
					}
				}
			}
			if compat_tuples.len > 0 && (!has_spread || any_rest) {
				mut out_elems := []TupleElementInfo{cap: elems.len}
				for i, el in elems {
					if has_spread && c.sf.kind(el) == .spread_element {
						sp_expr := c.sf.tree.expression_of(el)
						sp := c.check_expression(sp_expr)
						if c.store.kind(sp) == .tuple {
							for se in c.store.tuple_elem_slice(c.store.get(sp).scalar0,
								c.store.get(sp).scalar1) {
								out_elems << se
							}
						} else if c.is_array_type(sp) {
							out_elems << TupleElementInfo{
								flags:        elem_rest
								element_type: c.get_element_type_of_array_type(sp)
								is_rest:      true
							}
						} else {
							_ = c.check_spread_iterated_type_in_array(sp_expr, sp)
							out_elems << TupleElementInfo{
								flags:        elem_variadic
								element_type: sp
								is_rest:      true
							}
						}
						continue
					}
					mut ctx_parts := []mem.TypeId{cap: compat_tuples.len}
					for tm in compat_tuples {
						tmd := c.store.get(tm)
						if i < int(tmd.scalar1) {
							ctx_parts << c.store.tuple_elem_at(tmd.scalar0 + u32(i)).element_type
						}
					}
					ctx_e := if ctx_parts.len > 0 {
						c.get_union_type(ctx_parts)
					} else {
						mem.nil_type_id
					}
					unsafe {
						ctx_parts.free()
					}
					et := c.check_expression_with_contextual_type(el, ctx_e)
					out_elems << TupleElementInfo{
						flags:        elem_required
						element_type: if ctx_e != mem.nil_type_id {
							c.store.get_regular_type_of_literal_type(et)
						} else {
							c.get_widened_type(et)
						}
					}
				}
				if out_elems.len == 1 && out_elems[0].is_rest
					&& out_elems[0].flags == elem_rest {
					et_arr := out_elems[0].element_type
					unsafe {
						out_elems.free()
						compat_tuples.free()
					}
					return c.create_array_type(et_arr, false)
				}
				res_ct := c.store.create_tuple_type(out_elems, false, mem.nil_type_id)
				unsafe {
					out_elems.free()
					compat_tuples.free()
				}
				return res_ct
			}
			unsafe {
				compat_tuples.free()
			}
		}
	}
	if elems.len == 0 {
		if nn_ctx != mem.nil_type_id && c.is_array_type(nn_ctx) {
			if !c.strict_null_checks() {
				return nn_ctx
			}
			p := binder.walk_up_parenthesized_expressions(c.sf, c.sf.tree.parent(node))
			if p != mem.nil_node_id && c.sf.kind(p) == .binding_element {
				return nn_ctx
			}
			return c.create_array_type(c.store.never_type, false)
		}
		if !c.strict_null_checks() {
			return c.create_array_type(c.store.any_type, false)
		}
		p := c.sf.tree.parent(node)
		if p != mem.nil_node_id && c.sf.kind(p) == .variable_declaration
			&& c.sf.tree.type_of(p) == mem.nil_node_id {
			return c.create_array_type(c.store.any_type, false)
		}
		return c.create_array_type(c.store.never_type, false)
	}
	if elems.len <= 8 {
		mut s_elems := [8]mem.TypeId{}
		for i, el in elems {
			if c.sf.kind(el) == .spread_element {
				sp_expr := c.sf.tree.expression_of(el)
				sp := c.check_expression(sp_expr)
				s_elems[i] = c.check_spread_iterated_type_in_array(sp_expr, sp)
			} else {
				ctx_elem := if nn_ctx != mem.nil_type_id {
					c.get_contextual_element_type(nn_ctx, i)
				} else {
					mem.nil_type_id
				}
				et := c.check_expression_with_contextual_type(el, ctx_elem)
				s_elems[i] = if preserve_literals || (ctx_elem != mem.nil_type_id
					&& (c.return_context_preserves_literals(ctx_elem)
						|| (c.store.flags(et) & (tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal)) == 0)) {
					c.store.get_regular_type_of_literal_type(et)
				} else {
					c.get_widened_type(et)
				}
			}
		}
		bct := c.get_best_common_type(ptr_view(unsafe { &s_elems[0] }, elems.len))
		return c.create_array_type(bct, false)
	}
	mut elem_types := []mem.TypeId{cap: elems.len}
	for i, el in elems {
		if c.sf.kind(el) == .spread_element {
			sp_expr := c.sf.tree.expression_of(el)
			sp := c.check_expression(sp_expr)
			elem_types << c.check_spread_iterated_type_in_array(sp_expr, sp)
		} else {
			ctx_elem := if nn_ctx != mem.nil_type_id {
				c.get_contextual_element_type(nn_ctx, i)
			} else {
				mem.nil_type_id
			}
			et := c.check_expression_with_contextual_type(el, ctx_elem)
			eff_et := if preserve_literals || (ctx_elem != mem.nil_type_id
				&& (c.return_context_preserves_literals(ctx_elem)
					|| (c.store.flags(et) & (tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal)) == 0)) {
				c.store.get_regular_type_of_literal_type(et)
			} else {
				c.get_widened_type(et)
			}
			elem_types << eff_et
		}
	}
	bct := c.get_best_common_type(elem_types)
	unsafe {
		elem_types.free()
	}
	return c.create_array_type(bct, false)
}

fn (mut c Checker) get_contextual_param_type_at_sig(sig_id mem.SignatureId, idx int) mem.TypeId {
	sig := c.store.get_sig(sig_id)
	if sig.params_len == 0 || idx < 0 {
		return mem.nil_type_id
	}
	if u32(idx) < sig.params_len {
		p := c.store.sig_param_at(sig.params_start + u32(idx))
		pt := c.unwrap_noinfer_type(c.get_sig_param_type_raw(sig_id, u32(idx)))
		if p.is_rest {
			return c.unwrap_rest_param_element_type(pt, 0)
		}
		if p.is_optional && c.strict_null_checks() {
			return c.get_optional_type(pt, true)
		}
		return pt
	}
	last := c.store.sig_param_at(sig.params_start + sig.params_len - 1)
	if last.is_rest {
		last_pt := c.get_sig_param_type_raw(sig_id, sig.params_len - 1)
		return c.unwrap_rest_param_element_type(c.unwrap_noinfer_type(last_pt),
			idx - (int(sig.params_len) - 1))
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_contextual_param_type_at(start u32, len u32, idx int) mem.TypeId {
	if len == 0 || idx < 0 {
		return mem.nil_type_id
	}
	if u32(idx) < len {
		p := c.store.sig_param_at(start + u32(idx))
		pt := c.unwrap_noinfer_type(p.param_type)
		if p.is_rest {
			return c.unwrap_rest_param_element_type(pt, 0)
		}
		if p.is_optional && c.strict_null_checks() {
			return c.get_optional_type(pt, true)
		}
		return pt
	}
	last := c.store.sig_param_at(start + len - 1)
	if last.is_rest {
		return c.unwrap_rest_param_element_type(c.unwrap_noinfer_type(last.param_type),
			idx - (int(len) - 1))
	}
	return mem.nil_type_id
}

@[inline]
fn (mut c Checker) strip_optional_param_default_undef(pv ast.ParameterDeclView, cp_ty mem.TypeId) mem.TypeId {
	if cp_ty != mem.nil_type_id && pv.initializer != mem.nil_node_id
		&& pv.question_token == mem.nil_node_id && c.strict_null_checks() {
		non_undef := c.remove_undefined_from_type(cp_ty)
		if non_undef != mem.nil_type_id && (c.store.flags(non_undef) & tf_never) == 0 {
			return non_undef
		}
	}
	return cp_ty
}

fn (mut c Checker) get_contextual_param_type_from_slice(ctx_params []SignatureParam, idx int) mem.TypeId {
	if ctx_params.len == 0 || idx < 0 {
		return mem.nil_type_id
	}
	if idx < ctx_params.len {
		p := ctx_params[idx]
		pt := c.unwrap_noinfer_type(p.param_type)
		if p.is_rest {
			return c.unwrap_rest_param_element_type(pt, 0)
		}
		if p.is_optional && c.strict_null_checks() {
			return c.get_optional_type(pt, true)
		}
		return pt
	}
	last := ctx_params[ctx_params.len - 1]
	if last.is_rest {
		return c.unwrap_rest_param_element_type(c.unwrap_noinfer_type(last.param_type),
			idx - (ctx_params.len - 1))
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_contextual_rest_param_type_at_sig(sig_id mem.SignatureId, idx int) mem.TypeId {
	sig := c.store.get_sig(sig_id)
	if sig.params_len == 0 || idx < 0 {
		return mem.nil_type_id
	}
	if u32(idx) < sig.params_len {
		p := c.store.sig_param_at(sig.params_start + u32(idx))
		pt := c.unwrap_noinfer_type(c.get_sig_param_type_raw(sig_id, u32(idx)))
		if idx == int(sig.params_len) - 1 && p.is_rest {
			return pt
		}
		mut elems := []TupleElementInfo{cap: int(sig.params_len) - idx}
		for pi := idx; pi < int(sig.params_len); pi++ {
			sp := c.store.sig_param_at(sig.params_start + u32(pi))
			spt := c.unwrap_noinfer_type(c.get_sig_param_type_raw(sig_id, u32(pi)))
			if sp.is_rest {
				if c.store.kind(spt) == .tuple {
					td := c.store.get(spt)
					for ti in 0 .. td.scalar1 {
						elems << c.store.tuple_elem_at(td.scalar0 + ti)
					}
				} else {
					elems << TupleElementInfo{
						flags:        elem_rest
						element_type: c.get_element_type_of_array_type(spt)
						is_rest:      true
					}
				}
			} else {
				elems << TupleElementInfo{
					flags:        if sp.is_optional { elem_optional } else { elem_required }
					element_type: spt
				}
			}
		}
		res_t := c.store.create_tuple_type(elems, false, mem.nil_type_id)
		unsafe {
			elems.free()
		}
		return res_t
	}
	last := c.store.sig_param_at(sig.params_start + sig.params_len - 1)
	if last.is_rest {
		last_pt := c.unwrap_noinfer_type(c.get_sig_param_type_raw(sig_id, sig.params_len - 1))
		offset := idx - (int(sig.params_len) - 1)
		return c.slice_rest_param_type(last_pt, offset)
	}
	return c.store.create_tuple_type(empty_view[TupleElementInfo](), false, mem.nil_type_id)
}

fn (mut c Checker) get_contextual_rest_param_type_from_slice(ctx_params []SignatureParam, idx int) mem.TypeId {
	if ctx_params.len == 0 || idx < 0 {
		return mem.nil_type_id
	}
	if idx < ctx_params.len {
		p := ctx_params[idx]
		pt := c.unwrap_noinfer_type(p.param_type)
		if idx == ctx_params.len - 1 && p.is_rest {
			return pt
		}
		mut elems := []TupleElementInfo{cap: ctx_params.len - idx}
		for pi := idx; pi < ctx_params.len; pi++ {
			sp := ctx_params[pi]
			spt := c.unwrap_noinfer_type(sp.param_type)
			if sp.is_rest {
				if c.store.kind(spt) == .tuple {
					td := c.store.get(spt)
					for ti in 0 .. td.scalar1 {
						elems << c.store.tuple_elem_at(td.scalar0 + ti)
					}
				} else {
					elems << TupleElementInfo{
						flags:        elem_rest
						element_type: c.get_element_type_of_array_type(spt)
						is_rest:      true
					}
				}
			} else {
				elems << TupleElementInfo{
					flags:        if sp.is_optional { elem_optional } else { elem_required }
					element_type: spt
				}
			}
		}
		res_t := c.store.create_tuple_type(elems, false, mem.nil_type_id)
		unsafe {
			elems.free()
		}
		return res_t
	}
	last := ctx_params[ctx_params.len - 1]
	if last.is_rest {
		return c.slice_rest_param_type(c.unwrap_noinfer_type(last.param_type),
			idx - (ctx_params.len - 1))
	}
	return c.store.create_tuple_type(empty_view[TupleElementInfo](), false, mem.nil_type_id)
}

fn (mut c Checker) slice_rest_param_type(rest_ty mem.TypeId, offset int) mem.TypeId {
	if offset <= 0 {
		return rest_ty
	}
	d := c.store.get(rest_ty)
	if (d.flags & tf_union) != 0 {
		n_u := int(d.scalar1)
		mut s_parts := [8]mem.TypeId{}
		mut sn := 0
		mut h_parts := if n_u > 8 { []mem.TypeId{cap: n_u} } else { empty_view[mem.TypeId]() }
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if (c.store.flags(m) & (tf_undefined | tf_null | tf_void | tf_never)) != 0 {
				continue
			}
			sm := c.slice_rest_param_type(m, offset)
			if sm != mem.nil_type_id {
				if n_u <= 8 {
					s_parts[sn] = sm
					sn++
				} else {
					h_parts << sm
				}
			}
		}
		res := if n_u <= 8 {
			if sn > 0 {
				c.get_union_type(ptr_view(unsafe { &s_parts[0] }, sn))
			} else {
				mem.nil_type_id
			}
		} else {
			r := if h_parts.len > 0 { c.get_union_type(h_parts) } else { mem.nil_type_id }
			unsafe {
				h_parts.free()
			}
			r
		}
		return res
	}
	if d.kind == .tuple {
		t_len := int(d.scalar1)
		if offset < t_len {
			mut elems := []TupleElementInfo{cap: t_len - offset}
			for ti := offset; ti < t_len; ti++ {
				elems << c.store.tuple_elem_at(d.scalar0 + u32(ti))
			}
			res_t := c.store.create_tuple_type(elems, (d.object_flags & of_is_readonly) != 0,
				mem.nil_type_id)
			unsafe {
				elems.free()
			}
			return res_t
		}
		if t_len > 0 {
			le := c.store.tuple_elem_at(d.scalar0 + u32(t_len - 1))
			if le.is_rest || le.flags == elem_variadic {
				return c.create_array_type(c.get_element_type_of_array_type(le.element_type),
					(d.object_flags & of_is_readonly) != 0)
			}
		}
		return c.store.create_tuple_type(empty_view[TupleElementInfo](), false, mem.nil_type_id)
	}
	return rest_ty
}

fn (mut c Checker) unwrap_rest_param_element_type(rest_ty mem.TypeId, offset int) mem.TypeId {
	d := c.store.get(rest_ty)
	if (d.flags & tf_union) != 0 {
		n_u := int(d.scalar1)
		mut s_parts := [8]mem.TypeId{}
		mut sn := 0
		mut h_parts := if n_u > 8 { []mem.TypeId{cap: n_u} } else { empty_view[mem.TypeId]() }
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if (c.store.flags(m) & (tf_undefined | tf_null | tf_void | tf_never)) != 0 {
				continue
			}
			em := if m != rest_ty {
				c.unwrap_rest_param_element_type(m, offset)
			} else {
				mem.nil_type_id
			}
			if em != mem.nil_type_id {
				if n_u <= 8 {
					s_parts[sn] = em
					sn++
				} else {
					h_parts << em
				}
			}
		}
		res := if n_u <= 8 {
			if sn > 0 {
				c.get_union_type(ptr_view(unsafe { &s_parts[0] }, sn))
			} else {
				mem.nil_type_id
			}
		} else {
			r := if h_parts.len > 0 { c.get_union_type(h_parts) } else { mem.nil_type_id }
			unsafe {
				h_parts.free()
			}
			r
		}
		return res
	}
	if d.kind == .tuple {
		t_len := int(d.scalar1)
		if offset >= 0 && offset < t_len {
			te := c.store.tuple_elem_at(d.scalar0 + u32(offset))
			if te.is_rest || te.flags == elem_variadic {
				return c.get_element_type_of_array_type(te.element_type)
			}
			return te.element_type
		}
		if t_len > 0 {
			le := c.store.tuple_elem_at(d.scalar0 + u32(t_len - 1))
			if le.is_rest || le.flags == elem_variadic {
				return c.get_element_type_of_array_type(le.element_type)
			}
		}
		return mem.nil_type_id
	}
	return c.get_element_type_of_array_type(rest_ty)
}

@[noinline]
fn (mut c Checker) check_object_literal(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	return c.check_object_literal_ex(node, contextual, false)
}

fn (mut c Checker) resolve_object_prop_name_atom(name_node mem.NodeId) mem.AtomId {
	if name_node == mem.nil_node_id {
		return mem.empty_atom_id
	}
	nk := c.sf.kind(name_node)
	if nk == .identifier {
		a := c.sf.tree.identifier_atom(name_node)
		if a != mem.empty_atom_id {
			return a
		}
		txt := c.sf.tree.identifier_text(name_node)
		return if txt != '' { c.intern_atom(txt) } else { mem.empty_atom_id }
	}
	if nk == .computed_property_name {
		expr := c.sf.tree.expression_of(name_node)
		if expr != mem.nil_node_id {
			ety := c.check_expression(expr)
			if ety == c.store.error_type {
				return mem.empty_atom_id
			}
			ef := c.store.flags(ety)
			if (ef & tf_string_literal) != 0 {
				return mem.AtomId(c.store.get(ety).scalar0)
			}
			if (ef & tf_number_literal) != 0 {
				return c.intern_atom(c.type_to_string(ety))
			}
		}
	}
	pname := c.get_property_name_text(name_node)
	if pname != '' {
		return c.intern_atom(pname)
	}
	return mem.empty_atom_id
}

fn (mut c Checker) extract_syntactic_literal_type_for_disc(init mem.NodeId) mem.TypeId {
	sk := binder.skip_parentheses(c.sf, init)
	if sk == mem.nil_node_id {
		return mem.nil_type_id
	}
	match c.sf.kind(sk) {
		.true_keyword {
			return c.store.true_type
		}
		.false_keyword {
			return c.store.false_type
		}
		.null_keyword {
			return c.store.null_type
		}
		.string_literal, .no_substitution_template_literal {
			return c.get_string_literal_type_fast(c.sf.tree.literal_text(sk), false)
		}
		.numeric_literal {
			return c.store.get_number_literal_type(parse_js_number_fast(c.sf.tree.literal_text(sk)),
				false)
		}
		.identifier {
			if c.sf.tree.identifier_text(sk) == 'undefined' {
				return c.store.undefined_type
			}
		}
		else {}
	}
	return mem.nil_type_id
}

@[noinline]
fn (mut c Checker) discriminate_contextual_union_for_object_literal(prop_nodes []mem.NodeId, contextual mem.TypeId) mem.TypeId {
	if contextual == mem.nil_type_id {
		return contextual
	}
	mut eff_ctx := c.unwrap_noinfer_type(contextual)
	if (c.store.flags(eff_ctx) & tf_union) == 0 && c.store.kind(eff_ctx) == .type_reference {
		d_ref := c.store.get(eff_ctx)
		if d_ref.type0 != mem.nil_type_id
			&& (c.store.get(d_ref.type0).object_flags & of_alias_target) != 0 {
			exp := c.expand_deferred_alias_type_ref(eff_ctx)
			if exp != mem.nil_type_id {
				eff_ctx = exp
			}
		}
	}
	if (c.store.flags(eff_ctx) & tf_union) == 0 {
		return contextual
	}
	ud := c.store.get(eff_ctx)
	n_u := int(ud.scalar1)
	if n_u <= 1 {
		return contextual
	}
	mut non_null_count := 0
	mut single_non_null := mem.nil_type_id
	for ui in 0 .. ud.scalar1 {
		m := c.store.type_list_at(ud.scalar0 + ui)
		if (c.store.flags(m) & (tf_undefined | tf_null | tf_void | tf_never)) == 0 {
			non_null_count++
			single_non_null = m
			if non_null_count > 1 {
				break
			}
		}
	}
	if non_null_count <= 1 {
		return if non_null_count == 1 { single_non_null } else { contextual }
	}
	mut lit_atoms := [8]mem.AtomId{}
	mut lit_tys := [8]mem.TypeId{}
	mut n_lits := 0
	for p in prop_nodes {
		if c.sf.kind(p) != .property_assignment {
			continue
		}
		init := c.sf.tree.initializer_of(p)
		lit_ty := c.extract_syntactic_literal_type_for_disc(init)
		if lit_ty == mem.nil_type_id {
			continue
		}
		natom := c.resolve_object_prop_name_atom(c.sf.tree.name_of(p))
		if natom == mem.empty_atom_id {
			continue
		}
		lit_atoms[n_lits] = natom
		lit_tys[n_lits] = lit_ty
		n_lits++
		if n_lits == 8 {
			break
		}
	}
	if n_lits == 0 {
		return contextual
	}
	mut kept_stack := [16]mem.TypeId{}
	mut kn := 0
	mut kept_heap := if n_u > 16 { []mem.TypeId{cap: n_u} } else { empty_view[mem.TypeId]() }
	for ui in 0 .. ud.scalar1 {
		m := c.store.type_list_at(ud.scalar0 + ui)
		mf := c.store.flags(m)
		if (mf & (tf_undefined | tf_null | tf_void | tf_never)) != 0 {
			continue
		}
		mut compat := true
		if (mf & (tf_any | tf_unknown | tf_type_parameter)) == 0 {
			for li in 0 .. n_lits {
				if prop := c.get_property_of_type(m, lit_atoms[li]) {
					mut target_pty := prop.prop_type
					if prop.is_optional() && c.strict_null_checks() {
						target_pty = c.get_optional_type(target_pty, true)
					}
					if !c.is_type_assignable_to(lit_tys[li], target_pty) {
						compat = false
						break
					}
				}
			}
		}
		if compat {
			if n_u <= 16 {
				kept_stack[kn] = m
				kn++
			} else {
				kept_heap << m
			}
		}
	}
	total_k := if n_u <= 16 { kn } else { kept_heap.len }
	mut res := contextual
	if total_k > 0 && total_k < n_u {
		res = if total_k == 1 {
			if n_u <= 16 { kept_stack[0] } else { kept_heap[0] }
		} else if n_u <= 16 {
			c.get_union_type(kept_stack[..kn])
		} else {
			c.get_union_type(kept_heap)
		}
	}
	if n_u > 16 {
		unsafe {
			kept_heap.free()
		}
	}
	return res
}

struct PropBuf2 {
	p0 PropertyInfo
	p1 PropertyInfo
}

struct PropBuf3 {
	p0 PropertyInfo
	p1 PropertyInfo
	p2 PropertyInfo
}

struct PropBuf4 {
	p0 PropertyInfo
	p1 PropertyInfo
	p2 PropertyInfo
	p3 PropertyInfo
}

@[noinline]
fn (mut c Checker) get_contextual_type_for_computed_prop(eff_contextual mem.TypeId, name_node mem.NodeId) mem.TypeId {
	if eff_contextual == mem.nil_type_id || name_node == mem.nil_node_id
		|| c.sf.kind(name_node) != .computed_property_name {
		return mem.nil_type_id
	}
	expr := c.sf.tree.expression_of(name_node)
	if expr == mem.nil_node_id {
		return mem.nil_type_id
	}
	ety := c.check_expression(expr)
	ef := c.store.flags(ety)
	nn_ctx := c.get_non_nullable_type(eff_contextual)
	if (ef & tf_number_like) != 0 {
		if idx_ty := c.get_index_type_of_type_by_kind(nn_ctx, .number) {
			return idx_ty
		}
		if idx_ty := c.get_index_type_of_type_by_kind(nn_ctx, .string) {
			return idx_ty
		}
		return mem.nil_type_id
	}
	if (ef & (tf_string_like | tf_any)) != 0 {
		if idx_ty := c.get_index_type_of_type_by_kind(nn_ctx, .string) {
			return idx_ty
		}
	}
	return mem.nil_type_id
}

@[inline]
fn (mut c Checker) check_simple_obj_prop(p mem.NodeId, eff_contextual mem.TypeId, preserve_literals bool) PropertyInfo {
	if c.sf.kind(p) == .property_assignment {
		name_node := c.sf.tree.name_of(p)
		init := c.sf.tree.initializer_of(p)
		natom := c.resolve_object_prop_name_atom(name_node)
		mut ctx_prop := mem.nil_type_id
		if eff_contextual != mem.nil_type_id {
			ctx_prop = if natom != mem.empty_atom_id {
				c.get_type_of_property_of_contextual_type_atom(eff_contextual, natom)
			} else {
				c.get_contextual_type_for_computed_prop(eff_contextual, name_node)
			}
		}
		val_ty := c.check_expression_with_contextual_type(init, ctx_prop)
		eff_ty := if ctx_prop != mem.nil_type_id || preserve_literals {
			c.store.get_regular_type_of_literal_type(val_ty)
		} else {
			c.get_widened_type(val_ty)
		}
		return make_simple_prop(natom, nil_global_symbol_id, eff_ty, 0, c.sf.file_id, p)
	}
	name_node := c.sf.tree.name_of(p)
	mut natom := c.sf.tree.identifier_atom(name_node)
	if natom == mem.empty_atom_id {
		natom = c.intern_atom(c.sf.tree.identifier_text(name_node))
	}
	mut ctx_prop := mem.nil_type_id
	if eff_contextual != mem.nil_type_id {
		ctx_prop = if natom != mem.empty_atom_id {
			c.get_type_of_property_of_contextual_type_atom(eff_contextual, natom)
		} else {
			c.get_contextual_type_for_computed_prop(eff_contextual, name_node)
		}
	}
	raw_val_ty := c.check_identifier(name_node)
	val_ty := if ctx_prop != mem.nil_type_id && c.is_callable_param_type(ctx_prop)
		&& c.has_generic_call_signature(raw_val_ty) {
		c.instantiate_generic_arg_to_contextual_sig(raw_val_ty, ctx_prop)
	} else {
		raw_val_ty
	}
	eff_ty := if ctx_prop != mem.nil_type_id || preserve_literals {
		c.store.get_regular_type_of_literal_type(val_ty)
	} else {
		c.get_widened_type(val_ty)
	}
	return make_simple_prop(natom, nil_global_symbol_id, eff_ty, 0, c.sf.file_id, p)
}

@[noinline]
fn (mut c Checker) finish_small_obj_2(p0 PropertyInfo, p1 PropertyInfo) mem.TypeId {
	mut s_props := [2]PropertyInfo{}
	mut s_n := 0
	for p in [p0, p1] {
		if p.name_atom == mem.empty_atom_id {
			continue
		}
		mut replaced := false
		for si in 0 .. s_n {
			if s_props[si].name_atom == p.name_atom {
				s_props[si] = p
				replaced = true
				break
			}
		}
		if !replaced {
			s_props[s_n] = p
			s_n++
		}
	}
	return c.create_anonymous_object_type(ptr_view(unsafe { &s_props[0] }, s_n), empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
}

@[noinline]
fn (mut c Checker) finish_small_obj_3(p0 PropertyInfo, p1 PropertyInfo, p2 PropertyInfo) mem.TypeId {
	mut s_props := [3]PropertyInfo{}
	mut s_n := 0
	for p in [p0, p1, p2] {
		if p.name_atom == mem.empty_atom_id {
			continue
		}
		mut replaced := false
		for si in 0 .. s_n {
			if s_props[si].name_atom == p.name_atom {
				s_props[si] = p
				replaced = true
				break
			}
		}
		if !replaced {
			s_props[s_n] = p
			s_n++
		}
	}
	return c.create_anonymous_object_type(ptr_view(unsafe { &s_props[0] }, s_n), empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
}

@[noinline]
fn (mut c Checker) finish_small_obj_4(p0 PropertyInfo, p1 PropertyInfo, p2 PropertyInfo, p3 PropertyInfo) mem.TypeId {
	mut s_props := [4]PropertyInfo{}
	mut s_n := 0
	for p in [p0, p1, p2, p3] {
		if p.name_atom == mem.empty_atom_id {
			continue
		}
		mut replaced := false
		for si in 0 .. s_n {
			if s_props[si].name_atom == p.name_atom {
				s_props[si] = p
				replaced = true
				break
			}
		}
		if !replaced {
			s_props[s_n] = p
			s_n++
		}
	}
	return c.create_anonymous_object_type(ptr_view(unsafe { &s_props[0] }, s_n), empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
}

@[noinline]
fn (mut c Checker) check_object_literal_small8(prop_nodes []mem.NodeId, eff_contextual mem.TypeId, preserve_literals bool) mem.TypeId {
	mut s_props := [8]PropertyInfo{}
	mut s_n := 0
	for p in prop_nodes {
		pi := c.check_simple_obj_prop(p, eff_contextual, preserve_literals)
		if pi.name_atom != mem.empty_atom_id {
			mut replaced := false
			for si in 0 .. s_n {
				if s_props[si].name_atom == pi.name_atom {
					s_props[si] = pi
					replaced = true
					break
				}
			}
			if !replaced {
				s_props[s_n] = pi
				s_n++
			}
		}
	}
	return c.create_anonymous_object_type(ptr_view(unsafe { &s_props[0] }, s_n), empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
}

@[noinline]
fn (mut c Checker) check_object_literal_ex(node mem.NodeId, contextual mem.TypeId, preserve_literals bool) mem.TypeId {
	prop_nodes := c.sf.tree.list_slice(c.sf.tree.properties_of(node))
	if prop_nodes.len == 0 {
		return c.create_anonymous_object_type(empty_view[PropertyInfo](), empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
	}
	if prop_nodes.len >= 16 && !preserve_literals && c.deferred_check_active && c.flow_depth == 0
		&& !c.suppress_errors && c.file_idx == c.checking_file_idx
		&& c.active_collect_fn == mem.nil_node_id && c.part_end_pos < 0
		&& node != c.active_deferred_node && c.resolving_members.count() == 0
		&& c.resolving_symbols.count() == 0 && c.resolving_type_nodes.count() == 0
		&& c.in_progress_props.len == 0 && c.active_call_exprs.count() == 0
		&& (c.sf.end(node) - c.sf.pos(node)) >= 1024 {
		if contextual == mem.nil_type_id {
			p := c.sf.tree.parent(node)
			if p != mem.nil_node_id && c.sf.kind(p) in [.expression_statement, .void_expression] {
				c.deferred_check_items << DeferredCheckItem{
					node: node
					kind: 1
				}
				return c.store.any_type
			}
		} else if c.sf.kind(c.sf.tree.parent(node)) == .variable_declaration
			&& (c.store.flags(contextual) & tf_union) == 0
			&& (c.store.flags(contextual) & (tf_object | tf_intersection)) != 0
			&& !c.type_has_actual_tp_depth(contextual, 0) {
			c.deferred_check_items << DeferredCheckItem{
				node:   node
				ctx_ty: contextual
				kind:   2
			}
			return contextual
		}
	}
	eff_contextual := if contextual != mem.nil_type_id
		&& ((c.store.flags(contextual) & tf_union) != 0 || c.store.kind(contextual) == .type_reference) {
		c.discriminate_contextual_union_for_object_literal(prop_nodes, contextual)
	} else {
		contextual
	}
	n_props := prop_nodes.len
	if n_props == 1 {
		pk0 := c.sf.kind(prop_nodes[0])
		if pk0 == .property_assignment || pk0 == .shorthand_property_assignment {
			mut p0 := c.check_simple_obj_prop(prop_nodes[0], eff_contextual, preserve_literals)
			if p0.name_atom != mem.empty_atom_id {
				return c.create_anonymous_object_type(ptr_view(unsafe { &p0 }, 1),
					empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
					empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
			}
			return c.create_anonymous_object_type(empty_view[PropertyInfo](),
				empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
				empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
		}
	} else if n_props <= 4 {
		mut all_simple := true
		for p in prop_nodes {
			pk := c.sf.kind(p)
			if pk != .property_assignment && pk != .shorthand_property_assignment {
				all_simple = false
				break
			}
		}
		if all_simple {
			p0 := c.check_simple_obj_prop(prop_nodes[0], eff_contextual, preserve_literals)
			p1 := c.check_simple_obj_prop(prop_nodes[1], eff_contextual, preserve_literals)
			if n_props == 2 {
				if p0.name_atom != mem.empty_atom_id && p1.name_atom != mem.empty_atom_id
					&& p0.name_atom != p1.name_atom {
					mut b2 := PropBuf2{
						p0: p0
						p1: p1
					}
					return c.create_anonymous_object_type(ptr_view(unsafe { &b2.p0 }, 2),
						empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
						empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
				}
				return c.finish_small_obj_2(p0, p1)
			}
			p2 := c.check_simple_obj_prop(prop_nodes[2], eff_contextual, preserve_literals)
			if n_props == 3 {
				a0 := p0.name_atom
				a1 := p1.name_atom
				a2 := p2.name_atom
				if a0 != mem.empty_atom_id && a1 != mem.empty_atom_id && a2 != mem.empty_atom_id
					&& a0 != a1 && a0 != a2 && a1 != a2 {
					mut b3 := PropBuf3{
						p0: p0
						p1: p1
						p2: p2
					}
					return c.create_anonymous_object_type(ptr_view(unsafe { &b3.p0 }, 3),
						empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
						empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
				}
				return c.finish_small_obj_3(p0, p1, p2)
			}
			p3 := c.check_simple_obj_prop(prop_nodes[3], eff_contextual, preserve_literals)
			a0 := p0.name_atom
			a1 := p1.name_atom
			a2 := p2.name_atom
			a3 := p3.name_atom
			if a0 != mem.empty_atom_id && a1 != mem.empty_atom_id && a2 != mem.empty_atom_id
				&& a3 != mem.empty_atom_id && a0 != a1 && a0 != a2 && a0 != a3 && a1 != a2
				&& a1 != a3 && a2 != a3 {
				mut b4 := PropBuf4{
					p0: p0
					p1: p1
					p2: p2
					p3: p3
				}
				return c.create_anonymous_object_type(ptr_view(unsafe { &b4.p0 }, 4),
					empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
					empty_view[IndexInfo](), of_object_literal | of_fresh_literal)
			}
			return c.finish_small_obj_4(p0, p1, p2, p3)
		}
	} else if n_props <= 8 {
		mut all_simple := true
		for p in prop_nodes {
			pk := c.sf.kind(p)
			if pk != .property_assignment && pk != .shorthand_property_assignment {
				all_simple = false
				break
			}
		}
		if all_simple {
			return c.check_object_literal_small8(prop_nodes, eff_contextual, preserve_literals)
		}
	}
	return c.check_object_literal_complex(node, prop_nodes, contextual, eff_contextual,
		preserve_literals)
}

enum ObjLitSegmentKind as u8 {
	props_group
	union_spread
}

struct ObjLitSegment {
	kind      ObjLitSegmentKind
	start     int
	len       int
	has_empty bool
}

struct ObjLitPropUndo {
	idx     int
	prev    PropertyInfo
	was_new bool
}

@[noinline]
struct ObjLitComplexState {
mut:
	props             []PropertyInfo
	prop_idx          mem.FlatMapU32
	prop_idx_active   bool
	has_spread        bool
	has_any_spread    bool
	has_error_spread  bool
	segments          []ObjLitSegment
	seg_props         []PropertyInfo
	seg_union_members []mem.TypeId
	variant_product   i64 = 1
	spread_indexes    []IndexInfo
	generic_spreads   []mem.TypeId
}

@[noinline]
fn (mut c Checker) check_obj_lit_method_slow(mut st ObjLitComplexState, p mem.NodeId, eff_contextual mem.TypeId) {
	c.check_type_parameters(c.sf.tree.type_parameters_of(p))
	name_node := c.sf.tree.name_of(p)
	natom := c.resolve_object_prop_name_atom(name_node)
	mut ctx_prop := mem.nil_type_id
	if eff_contextual != mem.nil_type_id {
		ctx_prop = if natom != mem.empty_atom_id {
			c.get_type_of_property_of_contextual_type_atom(eff_contextual, natom)
		} else {
			c.get_contextual_type_for_computed_prop(eff_contextual, name_node)
		}
	}
	mut ctx_params := empty_view[SignatureParam]()
	mut has_ctx_params := false
	mut ctx_ret := mem.nil_type_id
	if ctx_prop != mem.nil_type_id {
		nn_ctx := c.get_non_nullable_type(ctx_prop)
		csigs := c.get_call_signatures_of_type(nn_ctx)
		mut csig0 := if csigs.len > 0 { csigs[0] } else { mem.nil_signature_id }
		unsafe {
			csigs.free()
		}
		if csig0 == mem.nil_signature_id && (c.store.flags(nn_ctx) & tf_union) != 0 {
			for m in c.get_union_members(nn_ctx) {
				ms := c.get_call_signatures_of_type(m)
				if ms.len > 0 {
					csig0 = ms[0]
					unsafe {
						ms.free()
					}
					break
				}
			}
		}
		if csig0 != mem.nil_signature_id {
			mut eff_csig_id := csig0
			raw_csig := c.store.get_sig(eff_csig_id)
			if raw_csig.type_params_len > 0 {
				impl_tps := c.get_type_parameters_of_declaration(p)
				if impl_tps.len == int(raw_csig.type_params_len) {
					ctx_tps := c.store.type_list_slice(raw_csig.type_params_start,
						raw_csig.type_params_len)
					eff_csig_id = c.instantiate_sig_expr_noinline(eff_csig_id,
						c.store.create_type_mapper(ctx_tps, impl_tps))
				}
			}
			mat_csig_id := c.materialize_signature(eff_csig_id)
			csig := c.store.get_sig(mat_csig_id)
			if csig.params_len > 0 {
				ctx_params = c.store.sig_param_slice(csig.params_start, csig.params_len)
				has_ctx_params = true
			}
			ctx_ret = c.unwrap_noinfer_type(csig.resolved_ret_type)
		}
		c.contextual_type_stack.set(u64(p), ctx_prop)
	}
	params_list := c.sf.tree.parameters_of(p)
	mut has_default_ctx_param := false
	if has_ctx_params {
		param_nodes := c.sf.tree.list_slice(params_list)
		for pi_i, pn in param_nodes {
			pv := c.sf.tree.as_parameter_decl(pn)
			if pv.type_node == mem.nil_node_id {
				is_rest_p := pv.dot_dot_dot_token != mem.nil_node_id
				cp_ty := if is_rest_p {
					c.get_contextual_rest_param_type_from_slice(ctx_params, pi_i)
				} else {
					c.get_contextual_param_type_from_slice(ctx_params, pi_i)
				}
				if cp_ty != mem.nil_type_id {
					if binder.is_binding_pattern(c.sf, pv.name) {
						c.check_binding_pattern(pv.name, c.strip_optional_param_default_undef(pv,
							cp_ty))
					} else {
						if pv.initializer != mem.nil_node_id && pv.question_token == mem.nil_node_id {
							has_default_ctx_param = true
						}
						c.set_resolved_type_for_decl(pv.name, cp_ty)
					}
				}
			}
		}
	}
	c.check_parameters(params_list)
	if _unlikely_(has_default_ctx_param && c.strict_null_checks()) {
		param_nodes := c.sf.tree.list_slice(params_list)
		for pi_i, pn in param_nodes {
			pv := c.sf.tree.as_parameter_decl(pn)
			if pv.type_node == mem.nil_node_id && pv.initializer != mem.nil_node_id
				&& pv.question_token == mem.nil_node_id
				&& !binder.is_binding_pattern(c.sf, pv.name) {
				cp_ty := if pv.dot_dot_dot_token != mem.nil_node_id {
					c.get_contextual_rest_param_type_from_slice(ctx_params, pi_i)
				} else {
					c.get_contextual_param_type_from_slice(ctx_params, pi_i)
				}
				if cp_ty != mem.nil_type_id {
					c.set_resolved_type_for_decl(pv.name, c.strip_optional_param_default_undef(pv,
						cp_ty))
				}
			}
		}
	}
	body := c.sf.tree.body_of(p)
	ret_node := c.sf.tree.type_of(p)
	mut sig := mem.nil_signature_id
	if ret_node == mem.nil_node_id && body != mem.nil_node_id && c.sf.kind(body) == .block {
		prev_fn := c.active_collect_fn
		prev_rets_len := c.collected_rets.len
		prev_yields_len := c.collected_yields.len
		c.active_collect_fn = p
		c.check_function_body(p, body, ret_node)
		final_ret := c.finalize_inferred_block_return_type(p, c.collected_yields[prev_yields_len..],
			c.collected_rets[prev_rets_len..])
		c.active_collect_fn = prev_fn
		unsafe {
			c.collected_rets.len = prev_rets_len
			c.collected_yields.len = prev_yields_len
		}
		sig = c.get_signature_from_declaration_worker(p, ctx_params, final_ret, true)
	} else {
		sig = c.get_signature_from_declaration_with_ctx(p, ctx_params, ctx_ret)
		if body != mem.nil_node_id {
			c.check_function_body(p, body, ret_node)
		}
	}
	if ctx_prop != mem.nil_type_id {
		c.contextual_type_stack.delete(u64(p))
	}
	if has_ctx_params {
		unsafe {
			ctx_params.free()
		}
	}
	if natom != mem.empty_atom_id {
		mty := c.create_function_type_from_sig(sig)
		mpi := make_simple_prop(natom, nil_global_symbol_id, mty, prop_flag_method,
			c.sf.file_id, p)
		st.prop_idx_active = c.upsert_property_info_obj_indexed(mut st.props, mut st.prop_idx,
			st.prop_idx_active, mpi)
	}
}

@[noinline]
fn (mut c Checker) check_obj_lit_accessor_slow(mut st ObjLitComplexState, p mem.NodeId, pk ast.SyntaxKind) {
	name_node := c.sf.tree.name_of(p)
	if pk == .set_accessor && c.sf.tree.list_len(c.sf.tree.parameters_of(p)) != 1
		&& c.can_emit_diag() {
		c.error_at_node(name_node, 1049)
	}
	natom := c.resolve_object_prop_name_atom(name_node)
	pty := c.get_type_of_property_or_accessor_decl(p)
	body := c.sf.tree.body_of(p)
	if body != mem.nil_node_id {
		c.check_function_body(p, body, c.sf.tree.type_of(p))
	}
	if natom != mem.empty_atom_id {
		if c.sf.kind(name_node) != .computed_property_name && c.can_emit_diag() {
			for ep in st.props {
				if ep.name_atom == natom && ep.decl_file() == c.sf.file_id {
					ep_dn := c.store.prop_decl_node(ep)
					if ep_dn != mem.nil_node_id && c.sf.kind(ep_dn) == pk
						&& c.sf.kind(c.sf.tree.name_of(ep_dn)) != .computed_property_name {
						c.error_at_node(name_node, 1118)
						break
					}
				}
			}
		}
		pflags := if pk == .get_accessor { prop_flag_readonly } else { u8(0) }
		st.prop_idx_active = c.upsert_property_info_indexed(mut st.props, mut st.prop_idx,
			st.prop_idx_active, make_simple_prop(natom, nil_global_symbol_id, pty, pflags,
				c.sf.file_id, p), false)
	}
}

@[inline]
fn (mut c Checker) merge_spread_prop_value(prev PropertyInfo, sp_prop PropertyInfo) PropertyInfo {
	if !sp_prop.is_optional() {
		return sp_prop
	}
	non_undef := c.remove_undefined_from_type(sp_prop.prop_type)
	prev_no_undef := c.remove_undefined_from_type(prev.prop_type)
	merged_ty := if non_undef == mem.nil_type_id || (c.store.flags(non_undef) & tf_never) != 0
		|| non_undef == prev.prop_type || non_undef == prev_no_undef {
		prev.prop_type
	} else {
		c.get_union_type_2(prev.prop_type, non_undef)
	}
	mut merged := c.store.with_prop_types(sp_prop, merged_ty, merged_ty)
	merged.set_optional(prev.is_optional())
	return merged
}

fn (mut c Checker) merge_spread_prop_obj(mut props []PropertyInfo, p PropertyInfo) {
	for i in 0 .. props.len {
		if props[i].name_atom == p.name_atom {
			props[i] = c.merge_spread_prop_value(props[i], p)
			return
		}
	}
	props << p
}

fn (mut c Checker) merge_spread_prop_indexed(mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool, p PropertyInfo) bool {
	if !prop_idx_active_in && props.len < 16 {
		c.merge_spread_prop_obj(mut props, p)
		return false
	}
	mut prop_idx_active := prop_idx_active_in
	if !prop_idx_active {
		prop_idx = mem.new_flat_map_u32(64)
		prop_idx_active = true
		for i, ep in props {
			if ep.name_atom != mem.empty_atom_id && !prop_idx.contains(u32(ep.name_atom)) {
				prop_idx.set(u32(ep.name_atom), u32(i))
			}
		}
	}
	if p.name_atom != mem.empty_atom_id {
		if existing_i := prop_idx.get(u32(p.name_atom)) {
			ei := int(existing_i)
			props[ei] = c.merge_spread_prop_value(props[ei], p)
			return prop_idx_active
		}
		prop_idx.set(u32(p.name_atom), u32(props.len))
	}
	props << p
	return prop_idx_active
}

fn (mut st ObjLitComplexState) flush_props_segment() {
	if st.props.len == 0 {
		return
	}
	start := st.seg_props.len
	for p in st.props {
		st.seg_props << p
	}
	st.segments << ObjLitSegment{
		kind:  .props_group
		start: start
		len:   st.props.len
	}
	unsafe {
		st.props.len = 0
	}
	if st.prop_idx_active {
		st.prop_idx.clear()
	}
}

fn (mut c Checker) is_spread_empty_object_or_falsy(m mem.TypeId) bool {
	mf := c.store.flags(m)
	if (mf & (tf_null | tf_undefined | tf_void | tf_boolean_like | tf_number_like | tf_big_int_like | tf_string_like | tf_enum_like | tf_non_primitive | tf_index)) != 0 {
		return true
	}
	if (mf & (tf_object | tf_intersection)) == 0 {
		return false
	}
	if (mf & tf_intersection) != 0 {
		md := c.store.get(m)
		for im_i in 0 .. md.scalar1 {
			im := c.store.type_list_at(md.scalar0 + im_i)
			im_d := c.store.get(im)
			if (im_d.flags & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0
				|| im_d.kind == .mapped
				|| (im_d.kind == .type_reference && im_d.type0 != mem.nil_type_id
					&& (c.store.get(im_d.type0).object_flags & of_alias_target) != 0) {
				return false
			}
		}
	}
	rm := c.resolve_structured_type_members(m)
	return rm.props_len == 0 && rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0
		&& rm.indices_len == 0
}

fn (mut c Checker) merge_single_obj_spread(mut st ObjLitComplexState, sp_ty mem.TypeId, make_optional bool, prop_nodes_len int) {
	if (c.store.flags(sp_ty) & tf_intersection) != 0 {
		sp_id := c.store.get(sp_ty)
		for im_i in 0 .. sp_id.scalar1 {
			im := c.store.type_list_at(sp_id.scalar0 + im_i)
			im_d := c.store.get(im)
			if (im_d.flags & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0
				|| im_d.kind == .mapped
				|| (im_d.kind == .type_reference && im_d.type0 != mem.nil_type_id
					&& (c.store.get(im_d.type0).object_flags & of_alias_target) != 0) {
				st.generic_spreads << im
			}
		}
	}
	rm := c.resolve_structured_type_members(sp_ty)
	for si in 0 .. rm.indices_len {
		st.spread_indexes << c.store.index_at(rm.indices_start + si)
	}
	if st.props.len == 0 && rm.props_len > 0 && !make_optional {
		st.props.ensure_cap(int(rm.props_len) + prop_nodes_len)
		for spi in 0 .. rm.props_len {
			st.props << *c.store.props.get(rm.props_start + spi)
		}
		return
	}
	if rm.props_len > 0 {
		st.props.ensure_cap(st.props.len + int(rm.props_len))
	}
	for spi in 0 .. rm.props_len {
		mut sp_prop := *c.store.props.get(rm.props_start + spi)
		if make_optional {
			sp_prop.set_optional(true)
		}
		st.prop_idx_active = c.merge_spread_prop_indexed(mut st.props, mut st.prop_idx,
			st.prop_idx_active, sp_prop)
	}
}

fn (c &Checker) is_generic_object_spread_type_depth(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 4 {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0
		|| c.store.kind(ty) == .mapped {
		return true
	}
	if (f & tf_intersection) != 0 {
		td := c.store.get(ty)
		for i in 0 .. td.scalar1 {
			if c.is_generic_object_spread_type_depth(c.store.type_list_at(td.scalar0 + i),
				depth + 1) {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) check_obj_lit_spread_slow(mut st ObjLitComplexState, obj_node mem.NodeId, p mem.NodeId, contextual mem.TypeId, prop_nodes_len int) {
	st.has_spread = true
	sp_expr := c.sf.tree.expression_of(p)
	sp_sk := c.sf.kind(binder.skip_parentheses(c.sf, sp_expr))
	raw_sp_ty := if contextual != mem.nil_type_id
		&& sp_sk in [.object_literal_expression, .conditional_expression, .binary_expression] {
		c.check_expression_with_contextual_type(sp_expr, contextual)
	} else {
		c.check_expression(sp_expr)
	}
	if st.has_error_spread || st.has_any_spread {
		return
	}
	mut sp_ty := c.unwrap_noinfer_type(raw_sp_ty)
	sp_d0 := c.store.get(sp_ty)
	if sp_d0.kind == .type_reference && sp_d0.type0 != mem.nil_type_id
		&& (c.store.get(sp_d0.type0).object_flags & of_alias_target) != 0 {
		exp := c.expand_deferred_alias_type_ref(sp_ty)
		if exp != mem.nil_type_id && exp != sp_ty {
			sp_ty = c.unwrap_noinfer_type(exp)
		}
	}
	spf := c.store.flags(sp_ty)
	if c.is_generic_object_spread_type_depth(sp_ty, 0) {
		con := c.get_base_constraint_of_type(sp_ty)
		if con != mem.nil_type_id && (c.store.flags(con) & tf_any) != 0 {
			st.has_any_spread = true
		} else {
			st.generic_spreads << sp_ty
		}
		return
	}
	if (spf & tf_any) != 0 {
		if sp_ty == c.store.error_type {
			st.has_error_spread = true
		} else {
			st.has_any_spread = true
		}
		return
	}
	if (spf & tf_union) != 0 {
		members := c.get_union_members(sp_ty)
		mut obj_members := []mem.TypeId{cap: members.len}
		mut has_empty_or_falsy := false
		for m in members {
			mf := c.store.flags(m)
			if (mf & tf_any) != 0 {
				if m == c.store.error_type {
					st.has_error_spread = true
				} else {
					st.has_any_spread = true
				}
				break
			}
			if (mf & tf_never) != 0 {
				continue
			}
			if c.is_spread_empty_object_or_falsy(m) {
				has_empty_or_falsy = true
			} else if (mf & (tf_object | tf_intersection)) != 0 {
				obj_members << m
			} else if (mf & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
				con := c.get_base_constraint_of_type(m)
				if con != mem.nil_type_id {
					if (c.store.flags(con) & tf_any) != 0 {
						st.has_any_spread = true
						break
					} else if (c.store.flags(con) & (tf_object | tf_intersection)) != 0 {
						obj_members << m
					}
				}
			}
		}
		if !st.has_any_spread && !st.has_error_spread {
			if obj_members.len == 1 {
				c.merge_single_obj_spread(mut st, obj_members[0], has_empty_or_falsy,
					prop_nodes_len)
			} else if obj_members.len >= 2 {
				n_mem := members.len
				if n_mem >= max_union_size
					|| st.variant_product >= i64((max_union_size + n_mem - 1) / n_mem) {
					c.error_at_node(obj_node, 2590)
					st.has_error_spread = true
				} else {
					st.flush_props_segment()
					u_start := st.seg_union_members.len
					for om in obj_members {
						st.seg_union_members << om
					}
					st.segments << ObjLitSegment{
						kind:      .union_spread
						start:     u_start
						len:       obj_members.len
						has_empty: has_empty_or_falsy
					}
					branch_cnt := obj_members.len + if has_empty_or_falsy { 1 } else { 0 }
					st.variant_product *= i64(branch_cnt)
				}
			}
		}
		unsafe {
			obj_members.free()
		}
		return
	}
	if (spf & (tf_object | tf_intersection)) != 0 {
		c.merge_single_obj_spread(mut st, sp_ty, false, prop_nodes_len)
	}
}

fn (mut c Checker) apply_spread_prop_with_undo(mut cur_props []PropertyInfo, mut cur_idx mem.FlatMapU32, cur_idx_active_in bool, mut undo []ObjLitPropUndo, p PropertyInfo) bool {
	if p.name_atom == mem.empty_atom_id {
		return cur_idx_active_in
	}
	mut cur_idx_active := cur_idx_active_in
	if !cur_idx_active && cur_props.len >= 16 {
		cur_idx = mem.new_flat_map_u32(64)
		cur_idx_active = true
		for i, ep in cur_props {
			if ep.name_atom != mem.empty_atom_id && !cur_idx.contains(u32(ep.name_atom)) {
				cur_idx.set(u32(ep.name_atom), u32(i))
			}
		}
	}
	mut found_i := -1
	if cur_idx_active {
		if ei := cur_idx.get(u32(p.name_atom)) {
			found_i = int(ei)
		}
	} else {
		for i in 0 .. cur_props.len {
			if cur_props[i].name_atom == p.name_atom {
				found_i = i
				break
			}
		}
	}
	if found_i >= 0 {
		prev := cur_props[found_i]
		undo << ObjLitPropUndo{
			idx:     found_i
			prev:    prev
			was_new: false
		}
		cur_props[found_i] = c.merge_spread_prop_value(prev, p)
		return cur_idx_active
	}
	new_idx := cur_props.len
	undo << ObjLitPropUndo{
		idx:     new_idx
		was_new: true
	}
	cur_props << p
	if cur_idx_active {
		cur_idx.set(u32(p.name_atom), u32(new_idx))
	}
	return cur_idx_active
}

fn rollback_spread_props(mut cur_props []PropertyInfo, mut cur_idx mem.FlatMapU32, cur_idx_active bool, mut undo []ObjLitPropUndo, mark int) {
	for i := undo.len - 1; i >= mark; i-- {
		u := undo[i]
		if u.was_new {
			popped := cur_props[cur_props.len - 1]
			unsafe {
				cur_props.len--
			}
			if cur_idx_active && popped.name_atom != mem.empty_atom_id {
				cur_idx.delete(u32(popped.name_atom))
			}
		} else {
			cur_props[u.idx] = u.prev
		}
	}
	unsafe {
		undo.len = mark
	}
}

fn (c &Checker) collect_branch_generic_spreads(om mem.TypeId, mut out []mem.TypeId) {
	om_d := c.store.get(om)
	if (om_d.flags & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0
		|| om_d.kind == .mapped
		|| (om_d.kind == .type_reference && om_d.type0 != mem.nil_type_id
			&& (c.store.get(om_d.type0).object_flags & of_alias_target) != 0) {
		out << om
		return
	}
	if (om_d.flags & tf_intersection) != 0 {
		for im_i in 0 .. om_d.scalar1 {
			im := c.store.type_list_at(om_d.scalar0 + im_i)
			im_d := c.store.get(im)
			if (im_d.flags & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0
				|| im_d.kind == .mapped
				|| (im_d.kind == .type_reference && im_d.type0 != mem.nil_type_id
					&& (c.store.get(im_d.type0).object_flags & of_alias_target) != 0) {
				out << im
			}
		}
	}
}

fn (mut c Checker) expand_obj_lit_segments_dfs(seg_idx int, segments []ObjLitSegment, seg_props []PropertyInfo, branch_rms []&ResolvedMembers, branch_generics []mem.TypeId, branch_gen_starts []int, branch_gen_lens []int, mut cur_props []PropertyInfo, mut cur_idx mem.FlatMapU32, cur_idx_active_in bool, mut undo []ObjLitPropUndo, mut cur_indices []IndexInfo, mut cur_generics []mem.TypeId, mut vtypes []mem.TypeId, obj_flags ObjectFlags) bool {
	mut cur_idx_active := cur_idx_active_in
	if seg_idx >= segments.len {
		obj_ty := c.create_anonymous_object_type(cur_props, empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), cur_indices, obj_flags)
		if cur_generics.len > 0 {
			cur_generics << obj_ty
			vtypes << c.get_intersection_type(cur_generics)
			unsafe {
				cur_generics.len--
			}
		} else {
			vtypes << obj_ty
		}
		return cur_idx_active
	}
	seg := segments[seg_idx]
	if seg.kind == .props_group {
		mark := undo.len
		for pi in seg.start .. seg.start + seg.len {
			cur_idx_active = c.apply_spread_prop_with_undo(mut cur_props, mut cur_idx,
				cur_idx_active, mut undo, seg_props[pi])
		}
		cur_idx_active = c.expand_obj_lit_segments_dfs(seg_idx + 1, segments, seg_props,
			branch_rms, branch_generics, branch_gen_starts, branch_gen_lens, mut cur_props,
			mut cur_idx, cur_idx_active, mut undo, mut cur_indices, mut cur_generics,
			mut vtypes, obj_flags)
		rollback_spread_props(mut cur_props, mut cur_idx, cur_idx_active, mut undo, mark)
		return cur_idx_active
	}
	if seg.has_empty {
		cur_idx_active = c.expand_obj_lit_segments_dfs(seg_idx + 1, segments, seg_props,
			branch_rms, branch_generics, branch_gen_starts, branch_gen_lens, mut cur_props,
			mut cur_idx, cur_idx_active, mut undo, mut cur_indices, mut cur_generics,
			mut vtypes, obj_flags)
	}
	for bi in 0 .. seg.len {
		b_idx := seg.start + bi
		rm := branch_rms[b_idx]
		mark := undo.len
		idx_mark := cur_indices.len
		gen_mark := cur_generics.len
		for spi in 0 .. rm.props_len {
			sp_prop := *c.store.props.get(rm.props_start + spi)
			cur_idx_active = c.apply_spread_prop_with_undo(mut cur_props, mut cur_idx,
				cur_idx_active, mut undo, sp_prop)
		}
		for si in 0 .. rm.indices_len {
			cur_indices << c.store.index_at(rm.indices_start + si)
		}
		gs := branch_gen_starts[b_idx]
		gl := branch_gen_lens[b_idx]
		for gi in 0 .. gl {
			cur_generics << branch_generics[gs + gi]
		}
		cur_idx_active = c.expand_obj_lit_segments_dfs(seg_idx + 1, segments, seg_props,
			branch_rms, branch_generics, branch_gen_starts, branch_gen_lens, mut cur_props,
			mut cur_idx, cur_idx_active, mut undo, mut cur_indices, mut cur_generics,
			mut vtypes, obj_flags)
		unsafe {
			cur_generics.len = gen_mark
			cur_indices.len = idx_mark
		}
		rollback_spread_props(mut cur_props, mut cur_idx, cur_idx_active, mut undo, mark)
	}
	return cur_idx_active
}

@[noinline]
fn (mut c Checker) free_obj_lit_complex_state(mut st ObjLitComplexState) {
	if st.prop_idx_active {
		st.prop_idx.free()
	}
	unsafe {
		st.props.free()
		st.segments.free()
		st.seg_props.free()
		st.seg_union_members.free()
		st.spread_indexes.free()
		st.generic_spreads.free()
	}
}

@[noinline]
fn (mut c Checker) finalize_obj_lit_segments_slow(mut st ObjLitComplexState, obj_flags ObjectFlags) mem.TypeId {
	st.flush_props_segment()
	mut branch_rms := []&ResolvedMembers{cap: st.seg_union_members.len}
	mut branch_generics := []mem.TypeId{}
	mut branch_gen_starts := []int{cap: st.seg_union_members.len}
	mut branch_gen_lens := []int{cap: st.seg_union_members.len}
	for om in st.seg_union_members {
		gs := branch_generics.len
		c.collect_branch_generic_spreads(om, mut branch_generics)
		branch_gen_starts << gs
		branch_gen_lens << (branch_generics.len - gs)
		branch_rms << c.resolve_structured_type_members(om)
	}
	mut cur_props := []PropertyInfo{cap: 32}
	mut cur_idx := mem.FlatMapU32{}
	mut undo := []ObjLitPropUndo{cap: 64}
	mut cur_indices := st.spread_indexes.clone()
	mut cur_generics := []mem.TypeId{}
	mut vtypes := []mem.TypeId{cap: int(st.variant_product)}
	mut start_seg := 0
	mut cur_idx_active := false
	if st.segments.len > 0 && st.segments[0].kind == .props_group {
		s0 := st.segments[0]
		for pi in s0.start .. s0.start + s0.len {
			cur_idx_active = c.apply_spread_prop_with_undo(mut cur_props, mut cur_idx,
				cur_idx_active, mut undo, st.seg_props[pi])
		}
		unsafe {
			undo.len = 0
		}
		start_seg = 1
	}
	cur_idx_active = c.expand_obj_lit_segments_dfs(start_seg, st.segments, st.seg_props,
		branch_rms, branch_generics, branch_gen_starts, branch_gen_lens, mut cur_props,
		mut cur_idx, cur_idx_active, mut undo, mut cur_indices, mut cur_generics, mut vtypes,
		obj_flags)
	if cur_idx_active {
		cur_idx.free()
	}
	res_obj := c.get_union_type(vtypes)
	unsafe {
		vtypes.free()
		cur_generics.free()
		cur_props.free()
		undo.free()
		cur_indices.free()
		branch_rms.free()
		branch_generics.free()
		branch_gen_starts.free()
		branch_gen_lens.free()
	}
	if st.generic_spreads.len > 0 {
		st.generic_spreads << res_obj
		res_inter := c.get_intersection_type(st.generic_spreads)
		c.free_obj_lit_complex_state(mut st)
		return res_inter
	}
	c.free_obj_lit_complex_state(mut st)
	return res_obj
}

@[noinline]
fn (mut c Checker) check_object_literal_complex(obj_node mem.NodeId, prop_nodes []mem.NodeId, contextual mem.TypeId, eff_contextual mem.TypeId, preserve_literals bool) mem.TypeId {
	mut st := ObjLitComplexState{
		props: []PropertyInfo{cap: prop_nodes.len}
	}
	for p in prop_nodes {
		pk := c.sf.kind(p)
		match pk {
			.property_assignment {
				name_node := c.sf.tree.name_of(p)
				init := c.sf.tree.initializer_of(p)
				natom := c.resolve_object_prop_name_atom(name_node)
				mut ctx_prop := mem.nil_type_id
				if eff_contextual != mem.nil_type_id {
					ctx_prop = if natom != mem.empty_atom_id {
						c.get_type_of_property_of_contextual_type_atom(eff_contextual,
							natom)
					} else {
						c.get_contextual_type_for_computed_prop(eff_contextual, name_node)
					}
				}
				val_ty := c.check_expression_with_contextual_type(init, ctx_prop)
				eff_ty := if ctx_prop != mem.nil_type_id || preserve_literals {
					c.store.get_regular_type_of_literal_type(val_ty)
				} else {
					c.get_widened_type(val_ty)
				}
				if natom != mem.empty_atom_id {
					pi := make_simple_prop(natom, nil_global_symbol_id, eff_ty, 0, c.sf.file_id,
						p)
					st.prop_idx_active = c.upsert_property_info_obj_indexed(mut st.props,
						mut st.prop_idx, st.prop_idx_active, pi)
				}
			}
			.shorthand_property_assignment {
				name_node := c.sf.tree.name_of(p)
				mut natom := c.sf.tree.identifier_atom(name_node)
				if natom == mem.empty_atom_id {
					natom = c.intern_atom(c.sf.tree.identifier_text(name_node))
				}
				mut ctx_prop := mem.nil_type_id
				if eff_contextual != mem.nil_type_id {
					ctx_prop = if natom != mem.empty_atom_id {
						c.get_type_of_property_of_contextual_type_atom(eff_contextual,
							natom)
					} else {
						c.get_contextual_type_for_computed_prop(eff_contextual, name_node)
					}
				}
				raw_val_ty := c.check_identifier(name_node)
				val_ty := if ctx_prop != mem.nil_type_id && c.is_callable_param_type(ctx_prop)
					&& c.has_generic_call_signature(raw_val_ty) {
					c.instantiate_generic_arg_to_contextual_sig(raw_val_ty, ctx_prop)
				} else {
					raw_val_ty
				}
				eff_ty := if ctx_prop != mem.nil_type_id || preserve_literals {
					c.store.get_regular_type_of_literal_type(val_ty)
				} else {
					c.get_widened_type(val_ty)
				}
				pi := make_simple_prop(natom, nil_global_symbol_id, eff_ty, 0, c.sf.file_id,
					p)
				st.prop_idx_active = c.upsert_property_info_obj_indexed(mut st.props,
					mut st.prop_idx, st.prop_idx_active, pi)
			}
			.method_declaration {
				c.check_obj_lit_method_slow(mut st, p, eff_contextual)
			}
			.get_accessor, .set_accessor {
				c.check_obj_lit_accessor_slow(mut st, p, pk)
			}
			.spread_assignment {
				c.check_obj_lit_spread_slow(mut st, obj_node, p, contextual, prop_nodes.len)
			}
			else {}
		}
	}
	if st.has_error_spread {
		c.free_obj_lit_complex_state(mut st)
		return c.store.error_type
	}
	if st.has_any_spread {
		c.free_obj_lit_complex_state(mut st)
		return c.store.any_type
	}
	obj_flags := if st.has_spread {
		of_object_literal
	} else {
		of_object_literal | of_fresh_literal
	}
	if st.segments.len > 0 {
		if st.prop_idx_active {
			st.prop_idx.free()
			st.prop_idx_active = false
		}
		return c.finalize_obj_lit_segments_slow(mut st, obj_flags)
	}
	res_obj := if st.generic_spreads.len > 0 && st.props.len == 0 && st.spread_indexes.len == 0 {
		if st.generic_spreads.len == 1 {
			st.generic_spreads[0]
		} else {
			c.get_intersection_type(st.generic_spreads)
		}
	} else {
		obj_t := c.create_anonymous_object_type(st.props, empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), st.spread_indexes, obj_flags)
		if st.generic_spreads.len > 0 {
			st.generic_spreads << obj_t
			c.get_intersection_type(st.generic_spreads)
		} else {
			obj_t
		}
	}
	c.free_obj_lit_complex_state(mut st)
	return res_obj
}

fn (c &Checker) upsert_property_info_obj(mut props []PropertyInfo, p PropertyInfo) {
	for i in 0 .. props.len {
		if props[i].name_atom == p.name_atom {
			props[i] = p
			return
		}
	}
	props << p
}

fn (c &Checker) upsert_property_info_obj_indexed(mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool, p PropertyInfo) bool {
	if !prop_idx_active_in && props.len < 16 {
		c.upsert_property_info_obj(mut props, p)
		return false
	}
	mut prop_idx_active := prop_idx_active_in
	if !prop_idx_active {
		prop_idx = mem.new_flat_map_u32(64)
		prop_idx_active = true
		for i, ep in props {
			if ep.name_atom != mem.empty_atom_id && !prop_idx.contains(u32(ep.name_atom)) {
				prop_idx.set(u32(ep.name_atom), u32(i))
			}
		}
	}
	if p.name_atom != mem.empty_atom_id {
		if existing_i := prop_idx.get(u32(p.name_atom)) {
			props[int(existing_i)] = p
			return prop_idx_active
		}
		prop_idx.set(u32(p.name_atom), u32(props.len))
	}
	props << p
	return prop_idx_active
}

fn (mut c Checker) upsert_property_info(mut props []PropertyInfo, p PropertyInfo) {
	c.upsert_property_info_mode(mut props, p, false)
}

fn (mut c Checker) merge_method_signatures(sigs []mem.SignatureId, new_sigs []mem.SignatureId) mem.TypeId {
	total_s := sigs.len + new_sigs.len
	if total_s <= 8 {
		mut s_sigs := [8]mem.SignatureId{}
		mut sn := 0
		for s in sigs {
			mut dup := false
			for j in 0 .. sn {
				if s_sigs[j] == s {
					dup = true
					break
				}
			}
			if !dup {
				s_sigs[sn] = s
				sn++
			}
		}
		mut added := false
		for s in new_sigs {
			mut dup := false
			for j in 0 .. sn {
				if s_sigs[j] == s {
					dup = true
					break
				}
			}
			if !dup {
				s_sigs[sn] = s
				sn++
				added = true
			}
		}
		if !added && sn == sigs.len {
			return mem.nil_type_id
		}
		return c.create_anonymous_object_type(empty_view[PropertyInfo](),
			ptr_view(unsafe { &s_sigs[0] }, sn), empty_view[mem.SignatureId](),
			empty_view[IndexInfo](), of_anonymous)
	}
	mut m_sigs := []mem.SignatureId{cap: total_s}
	mut seen := mem.new_flat_map_u32(total_s + 8)
	for s in sigs {
		if !seen.contains(u32(s)) {
			seen.set(u32(s), 1)
			m_sigs << s
		}
	}
	mut added := false
	for s in new_sigs {
		if !seen.contains(u32(s)) {
			seen.set(u32(s), 1)
			m_sigs << s
			added = true
		}
	}
	seen.free()
	if !added && m_sigs.len == sigs.len {
		unsafe {
			m_sigs.free()
		}
		return mem.nil_type_id
	}
	mty := c.create_anonymous_object_type(empty_view[PropertyInfo](), m_sigs,
		empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_anonymous)
	unsafe {
		m_sigs.free()
	}
	return mty
}

fn (mut c Checker) upsert_property_info_mode(mut props []PropertyInfo, p PropertyInfo, merge_methods bool) {
	for i in 0 .. props.len {
		if props[i].name_atom == p.name_atom {
			if merge_methods && props[i].is_method() && p.is_method() {
				sigs := c.get_call_signatures_of_type(props[i].prop_type)
				new_sigs := c.get_call_signatures_of_type(p.prop_type)
				mty := c.merge_method_signatures(sigs, new_sigs)
				if mty != mem.nil_type_id {
					props[i] = c.store.with_prop_types(props[i], mty, mty)
				}
				return
			}
			// Merge get + set accessor pair or cross-file mutable+readonly property
			if !props[i].is_method() && !p.is_method()
				&& props[i].is_readonly() != p.is_readonly() {
				props[i].set_readonly(false)
				if p.is_readonly() && c.is_get_accessor_prop_decl(p) {
					props[i].set_private(p.is_private())
					props[i].set_protected(p.is_protected())
				}
				mut pt := props[i].prop_type
				if pt == c.store.any_type && p.prop_type != c.store.any_type {
					pt = p.prop_type
				}
				p_wt := c.store.prop_write_type(p)
				wt := if p_wt != mem.nil_type_id { p_wt } else { pt }
				props[i] = c.store.with_prop_types(props[i], pt, wt)
				return
			}
			props[i] = p
			return
		}
	}
	props << p
}

fn (mut c Checker) upsert_property_info_indexed(mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool, p PropertyInfo, merge_methods bool) bool {
	if !prop_idx_active_in && props.len < 16 {
		c.upsert_property_info_mode(mut props, p, merge_methods)
		return false
	}
	mut prop_idx_active := prop_idx_active_in
	if !prop_idx_active {
		prop_idx = mem.new_flat_map_u32(64)
		prop_idx_active = true
		for i, ep in props {
			if ep.name_atom != mem.empty_atom_id && !prop_idx.contains(u32(ep.name_atom)) {
				prop_idx.set(u32(ep.name_atom), u32(i))
			}
		}
	}
	if p.name_atom != mem.empty_atom_id {
		if existing_i := prop_idx.get(u32(p.name_atom)) {
			i := int(existing_i)
			if merge_methods && props[i].is_method() && p.is_method() {
				sigs := c.get_call_signatures_of_type(props[i].prop_type)
				new_sigs := c.get_call_signatures_of_type(p.prop_type)
				mty := c.merge_method_signatures(sigs, new_sigs)
				if mty != mem.nil_type_id {
					props[i] = c.store.with_prop_types(props[i], mty, mty)
				}
				return prop_idx_active
			}
			if !props[i].is_method() && !p.is_method()
				&& props[i].is_readonly() != p.is_readonly() {
				props[i].set_readonly(false)
				if p.is_readonly() && c.is_get_accessor_prop_decl(p) {
					props[i].set_private(p.is_private())
					props[i].set_protected(p.is_protected())
				}
				mut pt := props[i].prop_type
				if pt == c.store.any_type && p.prop_type != c.store.any_type {
					pt = p.prop_type
				}
				p_wt := c.store.prop_write_type(p)
				wt := if p_wt != mem.nil_type_id { p_wt } else { pt }
				props[i] = c.store.with_prop_types(props[i], pt, wt)
				return prop_idx_active
			}
			props[i] = p
			return prop_idx_active
		}
		prop_idx.set(u32(p.name_atom), u32(props.len))
	}
	props << p
	return prop_idx_active
}

fn (c &Checker) type_has_null_and_no_undefined(ty mem.TypeId) bool {
	f := c.store.flags(ty)
	if (f & tf_null) != 0 {
		return true
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		mut has_null := false
		mut has_undef := false
		for i in 0 .. d.scalar1 {
			mf := c.store.flags(c.store.type_list_at(d.scalar0 + i))
			if (mf & tf_null) != 0 {
				has_null = true
			}
			if (mf & (tf_undefined | tf_void)) != 0 {
				has_undef = true
			}
		}
		return has_null && !has_undef
	}
	return false
}

@[noinline]
fn (mut c Checker) report_nullable_property_access(expr mem.NodeId, obj_ty mem.TypeId) {
	ename := c.format_expr_name_for_diag(expr)
	is_only_null := c.type_has_null_and_no_undefined(obj_ty)
	if ename != '' {
		code := if is_only_null { u32(18047) } else { u32(18048) }
		c.error_at_node(expr, code, ename)
	} else {
		code := if is_only_null { u32(2531) } else { u32(2532) }
		c.error_at_node(expr, code)
	}
}

struct PropAccessIdentResult {
	ty     mem.TypeId
	is_mod bool
}

@[noinline]
fn (mut c Checker) check_property_access_module_sym(node mem.NodeId, rsym_id GlobalSymbolId, atom mem.AtomId) mem.TypeId {
	mut exp_gid := if e := c.env.get_export(rsym_id, atom) {
		e
	} else {
		nil_global_symbol_id
	}
	if exp_gid == nil_global_symbol_id {
		exp_gid = c.lookup_symbol_module_export(rsym_id, c.atom_text(atom), 0)
	}
	if exp_gid == nil_global_symbol_id {
		if eq := c.env.get_export(rsym_id, c.export_eq_atom) {
			eq_res := c.resolve_alias(eq)
			if e := c.env.get_export(eq_res, atom) {
				exp_gid = e
			}
		}
	}
	if exp_gid != nil_global_symbol_id {
		exp_resolved := c.resolve_alias(exp_gid)
		ef := c.env.symbol_flags(exp_resolved)
		if (ef & (binder.sym_value | binder.sym_value_module | binder.sym_namespace_module | binder.sym_alias)) != 0 {
			res_ty := c.get_type_of_symbol(exp_gid)
			if isnil(c.bf) || c.bf.flows.nodes.len <= 1 || c.bf.flow_of(node) == mem.nil_flow_id {
				return res_ty
			}
			return c.get_flow_type_of_reference(node, res_ty, res_ty, mem.nil_node_id)
		}
	}
	return mem.nil_type_id
}

@[noinline]
fn (mut c Checker) check_property_access_module_fast(node mem.NodeId, expr mem.NodeId, atom mem.AtomId) mem.TypeId {
	expr_sym := c.get_resolved_symbol(expr)
	if expr_sym != nil_global_symbol_id {
		rsym_id := c.resolve_alias(expr_sym)
		rsym_flags := c.env.symbol_flags(rsym_id)
		if (rsym_flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
			return c.check_property_access_module_sym(node, rsym_id, atom)
		}
	}
	return mem.nil_type_id
}

@[noinline]
fn (mut c Checker) check_property_access_ident(node mem.NodeId, expr mem.NodeId, atom mem.AtomId) PropAccessIdentResult {
	expr_atom := c.sf.tree.identifier_atom(expr)
	if expr_atom == c.undefined_atom {
		return PropAccessIdentResult{
			ty: c.store.undefined_type
		}
	}
	// Resolve via canonical `mtag = 1` (`get_resolved_symbol`), which already powers
	// module_fast, flow narrowing, and cross-worker `shared_resolved_sym_cache`.
	// Reuse `expr_sym` directly for non-module value operands so `ident.prop` never
	// falls through into a second `mtag = 0` lookup in `check_identifier`.
	expr_sym := c.get_resolved_symbol(expr)
	if expr_sym != nil_global_symbol_id {
		sflags := c.env.symbol_flags(expr_sym)
		mut can_reuse := (sflags & binder.sym_value) != 0
		if (sflags & (binder.sym_value_module | binder.sym_namespace_module | binder.sym_alias)) != 0 {
			rsym := if (sflags & binder.sym_alias) != 0 {
				c.resolve_alias(expr_sym)
			} else {
				expr_sym
			}
			if rsym != nil_global_symbol_id {
				rflags := c.env.symbol_flags(rsym)
				if (rflags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
					mod_ty := c.check_property_access_module_sym(node, rsym, atom)
					if mod_ty != mem.nil_type_id {
						return PropAccessIdentResult{
							ty:     mod_ty
							is_mod: true
						}
					}
				}
				if !can_reuse && (sflags & binder.sym_alias) != 0 {
					can_reuse = (rflags & (binder.sym_value | binder.sym_alias)) != 0
				}
			}
		}
		if expr_atom != mem.empty_atom_id && can_reuse && _likely_(isnil(c.active_call_cache)) {
			decl_ty := c.get_type_of_symbol(expr_sym)
			if _unlikely_(c.flow_depth == 0 && !c.suppress_errors && !c.sf.is_declaration_file) {
				c.check_tdz_usage_before_decl(expr_sym, expr)
			}
			if isnil(c.bf) || c.bf.flows.nodes.len <= 1 || c.bf.flow_of(expr) == mem.nil_flow_id {
				return PropAccessIdentResult{
					ty: decl_ty
				}
			}
			return PropAccessIdentResult{
				ty: c.check_identifier_flow_slow(expr, decl_ty)
			}
		}
		return PropAccessIdentResult{
			ty: c.check_expression(expr)
		}
	}
	if expr_atom != mem.empty_atom_id && _likely_(isnil(c.active_call_cache)) {
		return PropAccessIdentResult{
			ty: c.check_identifier_unresolved(expr, expr_atom)
		}
	}
	return PropAccessIdentResult{
		ty: c.check_expression(expr)
	}
}

@[noinline]
fn (mut c Checker) check_property_access_chain_module_fast(node mem.NodeId, expr mem.NodeId, atom mem.AtomId) mem.TypeId {
	mut root := expr
	mut rk := ast.SyntaxKind.property_access_expression
	mut depth := 0
	for rk == .property_access_expression && depth < 4 {
		root = c.sf.tree.expression_of(root)
		rk = c.sf.kind(root)
		depth++
	}
	if rk == .property_access_expression {
		return c.check_property_access_module_fast(node, expr, atom)
	}
	if rk != .identifier {
		return mem.nil_type_id
	}
	root_atom := c.sf.tree.identifier_atom(root)
	if root_atom == c.undefined_atom {
		return mem.nil_type_id
	}
	if root_atom == mem.empty_atom_id || root_atom == c.global_this_atom {
		return c.check_property_access_module_fast(node, expr, atom)
	}
	root_sym := c.get_resolved_symbol(root)
	if root_sym == nil_global_symbol_id {
		return mem.nil_type_id
	}
	rflags := c.env.symbol_flags(root_sym)
	if (rflags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
		return c.check_property_access_module_fast(node, expr, atom)
	}
	if (rflags & binder.sym_alias) != 0 {
		rr := c.resolve_alias(root_sym)
		if rr != nil_global_symbol_id
			&& (c.env.symbol_flags(rr) & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
			return c.check_property_access_module_fast(node, expr, atom)
		}
	}
	return mem.nil_type_id
}

@[noinline]
fn (mut c Checker) check_property_access(node mem.NodeId) mem.TypeId {
	pv := c.sf.tree.as_property_access_expr(node)
	mut atom := c.sf.tree.identifier_atom(pv.name)
	mut prop_name := ''
	if atom == mem.empty_atom_id {
		prop_name = c.sf.tree.text_of(pv.name)
		if prop_name != '' {
			atom = c.intern_atom(prop_name)
		}
	}
	mut obj_ty := mem.nil_type_id
	// Fast path: direct module / namespace member access (`Effect.gen`, `React.FC`, `Schema.Struct`)
	// avoids eagerly resolving all exports of large modules like Effect or React.
	// Resolve identifier operands once via `mtag = 0` so non-module accesses never pay both
	// `mtag = 1` (module_fast) and `mtag = 0` (check_identifier) resolution.
	if pv.question_dot_token == mem.nil_node_id && atom != mem.empty_atom_id {
		ek := c.sf.kind(pv.expression)
		if ek == .identifier {
			ir := c.check_property_access_ident(node, pv.expression, atom)
			if ir.is_mod {
				return ir.ty
			}
			obj_ty = ir.ty
		} else if ek == .property_access_expression {
			mod_ty := c.check_property_access_chain_module_fast(node, pv.expression, atom)
			if mod_ty != mem.nil_type_id {
				return mod_ty
			}
			obj_ty = c.check_expression(pv.expression)
		} else {
			obj_ty = c.check_expression(pv.expression)
		}
	} else {
		obj_ty = c.check_expression(pv.expression)
	}
	obj_flags := c.store.flags(obj_ty)
	strict_null := c.strict_null_checks()

	// Optional chaining unwraps null/undefined
	mut base_ty := obj_ty
	mut base_flags := obj_flags
	mut has_nullable := false
	mut is_opt_chain := false
	if strict_null && (obj_flags & (tf_null | tf_undefined | tf_union)) != 0 {
		non_null := c.get_non_nullable_type(obj_ty)
		if non_null != obj_ty {
			has_nullable = true
			is_opt_chain = pv.question_dot_token != mem.nil_node_id
				|| c.is_in_optional_chain(pv.expression)
			if is_opt_chain {
				base_ty = non_null
				base_flags = c.store.flags(base_ty)
			} else if (c.store.flags(non_null) & tf_never) != 0 {
				c.report_nullable_property_access(pv.expression, obj_ty)
				return c.store.error_type
			} else {
				c.report_nullable_property_access(pv.expression, obj_ty)
				base_ty = non_null
				base_flags = c.store.flags(base_ty)
			}
		}
	}

	if (base_flags & tf_any) != 0 {
		return c.store.any_type
	}
	if (base_flags & tf_unknown) != 0 {
		if pv.expression != mem.nil_node_id && c.can_emit_diag() {
			unk_name := c.format_expr_name_for_diag(pv.expression)
			c.error_at_node(pv.expression, 18046, unk_name)
		}
		return c.store.error_type
	}
	if (base_flags & tf_never) != 0 {
		return c.store.never_type
	}

	if atom == mem.empty_atom_id {
		return c.store.any_type
	}

	// Flow narrowing on property access chain itself (e.g., `x.kind` narrowed after check)
	mut res_ty := c.get_type_of_property_on_type_atom(base_ty, atom, prop_name, pv.name,
		true)
	if _unlikely_(res_ty != c.store.error_type && c.flow_depth == 0 && !c.is_part_worker
		&& !c.suppress_errors && pv.name != mem.nil_node_id
		&& c.is_in_property_initializer_or_static_block(node) && c.can_emit_diag()) {
		c.check_property_used_before_init(base_ty, atom, pv.expression, pv.name)
	}
	if is_opt_chain && has_nullable && strict_null {
		res_ty = c.get_optional_type(res_ty, true)
	}
	if isnil(c.bf) || c.bf.flows.nodes.len <= 1 || c.bf.flow_of(node) == mem.nil_flow_id {
		return res_ty
	}
	return c.get_flow_type_of_reference(node, res_ty, res_ty, mem.nil_node_id)
}

fn (mut c Checker) get_type_of_property_on_type(ty_in mem.TypeId, prop_name string, err_node mem.NodeId, check_index bool) mem.TypeId {
	atom := c.intern_atom(prop_name)
	return c.get_type_of_property_on_type_atom(ty_in, atom, prop_name, err_node, check_index)
}

@[noinline]
fn (mut c Checker) get_property_on_union_atom(ty mem.TypeId, atom mem.AtomId, prop_name_in string, err_node mem.NodeId, check_index bool) mem.TypeId {
	members := c.get_union_members(ty)
	mut first_df := mem.nil_file_id
	mut first_dn := mem.nil_node_id
	mut all_same_dn := true
	mut any_restricted := false
	mut saw_any_or_unk := false
	mut saw_tp := false
	if members.len <= 16 {
		mut parts := [16]mem.TypeId{}
		for i, m in members {
			mf := c.store.flags(m)
			mut pt := mem.nil_type_id
			if (mf & tf_any) != 0 {
				saw_any_or_unk = true
				pt = c.store.any_type
			} else if (mf & tf_unknown) != 0 {
				saw_any_or_unk = true
				pt = c.store.error_type
			} else if (mf & (tf_union | tf_type_parameter)) == 0 {
				if prop := c.get_property_of_type(m, atom) {
					pdf := prop.decl_file()
					pdn := c.store.prop_decl_node(prop)
					if i == 0 {
						first_df = pdf
						first_dn = pdn
						if pdn == mem.nil_node_id {
							all_same_dn = false
						}
					} else if all_same_dn
						&& (pdn == mem.nil_node_id || pdf != first_df || pdn != first_dn) {
						all_same_dn = false
					}
					if prop.is_private() || prop.is_protected() {
						any_restricted = true
					}
					d_m := c.store.get(m)
					mut blocked_const_enum := false
					if d_m.symbol_id() != nil_global_symbol_id {
						sflags := c.env.symbol_flags(d_m.symbol_id())
						if (sflags & binder.sym_const_enum) != 0
							&& (sflags & binder.sym_regular_enum) == 0
							&& c.env.get_export(d_m.symbol_id(), atom) == none {
							blocked_const_enum = true
						}
					}
					if blocked_const_enum {
						pt = c.store.error_type
					} else {
						pt = prop.prop_type
						if prop.is_optional() && c.strict_null_checks() {
							pt = c.get_optional_type(pt, true)
						}
					}
				} else {
					all_same_dn = false
					pt = c.get_type_of_property_on_type_atom(m, atom, prop_name_in,
						mem.nil_node_id, check_index)
				}
			} else {
				if (mf & tf_type_parameter) != 0 {
					saw_tp = true
				}
				all_same_dn = false
				pt = c.get_type_of_property_on_type_atom(m, atom, prop_name_in,
					mem.nil_node_id, check_index)
			}
			if pt == c.store.error_type {
				if err_node != mem.nil_node_id && c.can_emit_diag() {
					if (mf & tf_unknown) != 0 || c.get_property_of_type(m, atom) != none {
						_ = c.get_type_of_property_on_type_atom(m, atom, prop_name_in,
							err_node, check_index)
					} else {
						prev_len := c.file_diagnostics.len
						c.report_private_or_missing_prop_error(err_node, 2339, atom,
							prop_name_in, ty)
						if c.file_diagnostics.len > prev_len {
							last_i := c.file_diagnostics.len - 1
							if c.file_diagnostics[last_i].code == 2339
								&& c.file_diagnostics[last_i].message_chain.len == 0
								&& m != ty {
								pname := if prop_name_in != '' {
									prop_name_in
								} else {
									c.atom_text(atom).clone()
								}
								d := c.file_diagnostics[last_i]
								c.file_diagnostics[last_i].message_chain << diag.new_diagnostic_by_code(d.file_id,
									d.file_name, d.start, d.length, 2339, pname,
									c.type_to_string(m))
							}
						}
					}
				}
				return c.store.error_type
			}
			parts[i] = pt
		}
		if !saw_any_or_unk && ((any_restricted && !all_same_dn) || saw_tp)
			&& c.union_prop_hidden_by_visibility(members, atom) {
			if err_node != mem.nil_node_id && c.can_emit_diag() {
				c.report_private_or_missing_prop_error(err_node, 2339, atom, prop_name_in,
					ty)
			}
			return c.store.error_type
		}
		return c.get_union_type(ptr_view(unsafe { &parts[0] }, members.len))
	}
	mut parts := []mem.TypeId{cap: members.len}
	for i, m in members {
		mf := c.store.flags(m)
		mut pt := mem.nil_type_id
		if (mf & tf_any) != 0 {
			saw_any_or_unk = true
			pt = c.store.any_type
		} else if (mf & tf_unknown) != 0 {
			saw_any_or_unk = true
			pt = c.store.error_type
		} else if (mf & (tf_union | tf_type_parameter)) == 0 {
			if prop := c.get_property_of_type(m, atom) {
				pdf := prop.decl_file()
				pdn := c.store.prop_decl_node(prop)
				if i == 0 {
					first_df = pdf
					first_dn = pdn
					if pdn == mem.nil_node_id {
						all_same_dn = false
					}
				} else if all_same_dn
					&& (pdn == mem.nil_node_id || pdf != first_df || pdn != first_dn) {
					all_same_dn = false
				}
				if prop.is_private() || prop.is_protected() {
					any_restricted = true
				}
				d_m := c.store.get(m)
				mut blocked_const_enum := false
				if d_m.symbol_id() != nil_global_symbol_id {
					sflags := c.env.symbol_flags(d_m.symbol_id())
					if (sflags & binder.sym_const_enum) != 0
						&& (sflags & binder.sym_regular_enum) == 0
						&& c.env.get_export(d_m.symbol_id(), atom) == none {
						blocked_const_enum = true
					}
				}
				if blocked_const_enum {
					pt = c.store.error_type
				} else {
					pt = prop.prop_type
					if prop.is_optional() && c.strict_null_checks() {
						pt = c.get_optional_type(pt, true)
					}
				}
			} else {
				all_same_dn = false
				pt = c.get_type_of_property_on_type_atom(m, atom, prop_name_in,
					mem.nil_node_id, check_index)
			}
		} else {
			if (mf & tf_type_parameter) != 0 {
				saw_tp = true
			}
			all_same_dn = false
			pt = c.get_type_of_property_on_type_atom(m, atom, prop_name_in, mem.nil_node_id,
				check_index)
		}
		if pt == c.store.error_type {
			if err_node != mem.nil_node_id && c.can_emit_diag() {
				if (mf & tf_unknown) != 0 || c.get_property_of_type(m, atom) != none {
					_ = c.get_type_of_property_on_type_atom(m, atom, prop_name_in, err_node,
						check_index)
				} else {
					prev_len := c.file_diagnostics.len
					c.report_private_or_missing_prop_error(err_node, 2339, atom, prop_name_in,
						ty)
					if c.file_diagnostics.len > prev_len {
						last_i := c.file_diagnostics.len - 1
						if c.file_diagnostics[last_i].code == 2339
							&& c.file_diagnostics[last_i].message_chain.len == 0 && m != ty {
							pname := if prop_name_in != '' {
								prop_name_in
							} else {
								c.atom_text(atom).clone()
							}
							d := c.file_diagnostics[last_i]
							c.file_diagnostics[last_i].message_chain << diag.new_diagnostic_by_code(d.file_id,
								d.file_name, d.start, d.length, 2339, pname,
								c.type_to_string(m))
						}
					}
				}
			}
			unsafe {
				parts.free()
			}
			return c.store.error_type
		}
		parts << pt
	}
	if !saw_any_or_unk && ((any_restricted && !all_same_dn) || saw_tp)
		&& c.union_prop_hidden_by_visibility(members, atom) {
		unsafe {
			parts.free()
		}
		if err_node != mem.nil_node_id && c.can_emit_diag() {
			c.report_private_or_missing_prop_error(err_node, 2339, atom, prop_name_in, ty)
		}
		return c.store.error_type
	}
	res_u := c.get_union_type(parts)
	unsafe {
		parts.free()
	}
	return res_u
}

@[noinline]
fn (mut c Checker) suggested_lib_for_missing_prop(ty mem.TypeId, prop_name string) string {
	mut app := c.get_apparent_type(ty)
	mut d_app := c.store.get(app)
	if d_app.kind == .type_reference && d_app.type0 != mem.nil_type_id {
		app = d_app.type0
		d_app = c.store.get(app)
	}
	sym_id := d_app.symbol
	if sym_id == nil_global_symbol_id {
		return ''
	}
	tname := c.atom_text(c.env.get_symbol_compact(sym_id).name_atom)
	return match tname {
		'Array' {
			match prop_name {
				'find', 'findIndex', 'fill', 'copyWithin', 'entries', 'keys', 'values' { 'es2015' }
				'includes' { 'es2016' }
				'flat', 'flatMap' { 'es2019' }
				'at' { 'es2022' }
				'findLastIndex', 'findLast', 'toReversed', 'toSorted', 'toSpliced', 'with' {
					'es2023'
				}
				else { '' }
			}
		}
		'IteratorConstructor' {
			if prop_name == 'concat' { 'es2026' } else { '' }
		}
		'JSON' {
			if prop_name in ['isRawJSON', 'rawJSON'] { 'es2026' } else { '' }
		}
		'ArrayBuffer' {
			if prop_name in ['maxByteLength', 'resizable', 'resize', 'detached', 'transfer',
				'transferToFixedLength'] {
				'es2024'
			} else {
				''
			}
		}
		'Atomics' {
			match prop_name {
				'add', 'and', 'compareExchange', 'exchange', 'isLockFree', 'load', 'or', 'store',
				'sub', 'wait', 'notify', 'xor' {
					'es2017'
				}
				'waitAsync' { 'es2024' }
				else { '' }
			}
		}
		'SharedArrayBuffer' {
			match prop_name {
				'byteLength', 'slice' { 'es2017' }
				'growable', 'maxByteLength', 'grow' { 'es2024' }
				else { '' }
			}
		}
		'RegExp' {
			match prop_name {
				'flags', 'sticky', 'unicode' { 'es2015' }
				'dotAll' { 'es2018' }
				'unicodeSets' { 'es2024' }
				else { '' }
			}
		}
		'RegExpConstructor' {
			if prop_name == 'escape' { 'es2025' } else { '' }
		}
		'Reflect' {
			if prop_name in ['apply', 'construct', 'defineProperty', 'deleteProperty', 'get',
				'getOwnPropertyDescriptor', 'getPrototypeOf', 'has', 'isExtensible', 'ownKeys',
				'preventExtensions', 'set', 'setPrototypeOf'] {
				'es2015'
			} else {
				''
			}
		}
		'ArrayConstructor' {
			match prop_name {
				'from', 'of' { 'es2015' }
				'fromAsync' { 'es2026' }
				else { '' }
			}
		}
		'ObjectConstructor' {
			match prop_name {
				'assign', 'getOwnPropertySymbols', 'keys', 'is', 'setPrototypeOf' { 'es2015' }
				'values', 'entries', 'getOwnPropertyDescriptors' { 'es2017' }
				'fromEntries' { 'es2019' }
				'hasOwn' { 'es2022' }
				'groupBy' { 'es2024' }
				else { '' }
			}
		}
		'NumberConstructor' {
			if prop_name in ['isFinite', 'isInteger', 'isNaN', 'isSafeInteger', 'parseFloat', 'parseInt'] {
				'es2015'
			} else {
				''
			}
		}
		'Math' {
			match prop_name {
				'clz32', 'imul', 'sign', 'log10', 'log2', 'log1p', 'expm1', 'cosh', 'sinh', 'tanh',
				'acosh', 'asinh', 'atanh', 'hypot', 'trunc', 'fround', 'cbrt' {
					'es2015'
				}
				'f16round' { 'es2025' }
				'sumPrecise' { 'es2026' }
				else { '' }
			}
		}
		'Map' {
			match prop_name {
				'entries', 'keys', 'values' { 'es2015' }
				'getOrInsert', 'getOrInsertComputed' { 'es2026' }
				else { '' }
			}
		}
		'MapConstructor' {
			if prop_name == 'groupBy' { 'es2024' } else { '' }
		}
		'Set' {
			match prop_name {
				'entries', 'keys', 'values' { 'es2015' }
				'union', 'intersection', 'difference', 'symmetricDifference', 'isSubsetOf',
				'isSupersetOf', 'isDisjointFrom' {
					'es2025'
				}
				else { '' }
			}
		}
		'PromiseConstructor' {
			match prop_name {
				'all', 'race', 'reject', 'resolve' { 'es2015' }
				'allSettled' { 'es2020' }
				'any' { 'es2021' }
				'withResolvers' { 'es2024' }
				'try' { 'es2025' }
				else { '' }
			}
		}
		'Symbol' {
			match prop_name {
				'for', 'keyFor' { 'es2015' }
				'description' { 'es2019' }
				else { '' }
			}
		}
		'WeakMap' {
			if prop_name in ['getOrInsert', 'getOrInsertComputed'] { 'es2026' } else { '' }
		}
		'String' {
			match prop_name {
				'codePointAt', 'includes', 'endsWith', 'normalize', 'repeat', 'startsWith',
				'anchor', 'big', 'blink', 'bold', 'fixed', 'fontcolor', 'fontsize', 'italics',
				'link', 'small', 'strike', 'sub', 'sup' {
					'es2015'
				}
				'padStart', 'padEnd' { 'es2017' }
				'trimStart', 'trimEnd', 'trimLeft', 'trimRight' { 'es2019' }
				'matchAll' { 'es2020' }
				'replaceAll' { 'es2021' }
				'at' { 'es2022' }
				'isWellFormed', 'toWellFormed' { 'es2024' }
				else { '' }
			}
		}
		'StringConstructor' {
			if prop_name in ['fromCodePoint', 'raw'] { 'es2015' } else { '' }
		}
		'DateTimeFormat' {
			if prop_name == 'formatToParts' { 'es2017' } else { '' }
		}
		'Promise' {
			if prop_name == 'finally' { 'es2018' } else { '' }
		}
		'RegExpMatchArray', 'RegExpExecArray' {
			if prop_name == 'groups' { 'es2018' } else { '' }
		}
		'Intl' {
			match prop_name {
				'PluralRules' { 'es2018' }
				'RelativeTimeFormat', 'Locale', 'DisplayNames' { 'es2020' }
				'ListFormat', 'DateTimeFormat' { 'es2021' }
				'Segmenter' { 'es2022' }
				'DurationFormat' { 'es2025' }
				else { '' }
			}
		}
		'NumberFormat' {
			if prop_name == 'formatToParts' { 'es2018' } else { '' }
		}
		'SymbolConstructor' {
			match prop_name {
				'matchAll' { 'es2020' }
				'metadata', 'dispose', 'asyncDispose' { 'esnext' }
				else { '' }
			}
		}
		'DataView' {
			match prop_name {
				'setBigInt64', 'setBigUint64', 'getBigInt64', 'getBigUint64' { 'es2020' }
				'setFloat16', 'getFloat16' { 'es2025' }
				else { '' }
			}
		}
		'RelativeTimeFormat' {
			if prop_name in ['format', 'formatToParts', 'resolvedOptions'] { 'es2020' } else { '' }
		}
		'Int8Array', 'Uint8ClampedArray', 'Int16Array', 'Uint16Array', 'Int32Array', 'Uint32Array',
		'Float32Array', 'Float64Array', 'BigInt64Array', 'BigUint64Array' {
			match prop_name {
				'at' { 'es2022' }
				'findLastIndex', 'findLast', 'toReversed', 'toSorted', 'toSpliced', 'with' {
					'es2023'
				}
				else { '' }
			}
		}
		'Uint8Array' {
			match prop_name {
				'at' { 'es2022' }
				'findLastIndex', 'findLast', 'toReversed', 'toSorted', 'toSpliced', 'with' {
					'es2023'
				}
				'toBase64', 'setFromBase64', 'toHex', 'setFromHex' { 'es2026' }
				else { '' }
			}
		}
		'Error' {
			if prop_name == 'cause' { 'es2022' } else { '' }
		}
		'ErrorConstructor' {
			if prop_name == 'isError' { 'es2026' } else { '' }
		}
		'Uint8ArrayConstructor' {
			if prop_name in ['fromBase64', 'fromHex'] { 'es2026' } else { '' }
		}
		'Date' {
			if prop_name == 'toTemporalInstant' { 'esnext' } else { '' }
		}
		else { '' }
	}
}

@[noinline]
fn (mut c Checker) report_private_or_missing_prop_error(err_node mem.NodeId, code u32, atom mem.AtomId, prop_name_in string, ty mem.TypeId) {
	pname := if prop_name_in != '' { prop_name_in } else { c.atom_text(atom).clone() }
	if code == 4111 {
		c.error_at_node(err_node, 4111, pname)
	} else if code == 18046 {
		c.error_at_node(err_node, 18046, pname)
	} else if code == 2339 {
		lib_sug := c.suggested_lib_for_missing_prop(ty, pname)
		if lib_sug != '' {
			c.error_at_node(err_node, 2550, pname, c.type_to_string(ty), lib_sug)
		} else {
			c.error_at_node(err_node, 2339, pname, c.type_to_string(ty))
		}
	} else {
		c.error_at_node(err_node, code, pname, c.type_to_string(ty))
	}
}

fn (mut c Checker) get_type_of_property_on_type_atom(ty_in mem.TypeId, atom mem.AtomId, prop_name_in string, err_node mem.NodeId, check_index bool) mem.TypeId {
	ty := c.unwrap_noinfer_type(ty_in)
	f := c.store.flags(ty)
	if (f & tf_any) != 0 {
		return c.store.any_type
	}
	if (f & tf_unknown) != 0 {
		if err_node != mem.nil_node_id {
			c.report_private_or_missing_prop_error(err_node, 18046, atom, prop_name_in,
				ty)
		}
		return c.store.error_type
	}
	if (f & tf_union) != 0 {
		return c.get_property_on_union_atom(ty, atom, prop_name_in, err_node, check_index)
	}
	if (f & tf_type_parameter) != 0 && (c.store.get(ty).extra_u8 & 4) == 0 {
		con := c.get_constraint_of_type_parameter(ty)
		if con != mem.nil_type_id {
			return c.get_type_of_property_on_type_atom(con, atom, prop_name_in, err_node,
				check_index)
		}
	}

	if prop := c.get_property_of_type(ty, atom) {
		d_ty := c.store.get(ty)
		if d_ty.symbol_id() != nil_global_symbol_id {
			sflags := c.env.symbol_flags(d_ty.symbol_id())
			if (sflags & binder.sym_const_enum) != 0 && (sflags & binder.sym_regular_enum) == 0
				&& c.env.get_export(d_ty.symbol_id(), atom) == none {
				if err_node != mem.nil_node_id && c.can_emit_diag() {
					c.report_private_or_missing_prop_error(err_node, 2339, atom, prop_name_in,
						ty)
				}
				return c.store.error_type
			}
		}
		// Private/protected access check & conflicting-private intersection reduction to never
		if err_node != mem.nil_node_id && c.flow_depth == 0 && !c.is_part_worker
			&& !c.suppress_errors {
			if (f & tf_intersection) != 0 {
				if c.check_intersection_conflicting_private_prop(ty, atom, prop_name_in,
					err_node) {
					return c.store.error_type
				}
				if prop.is_private() || prop.is_protected() {
					_ = c.check_union_or_intersection_prop_access_diag(ty, atom,
						prop_name_in, err_node, false)
				}
			} else if prop.is_private() || prop.is_protected() {
				c.check_single_prop_accessibility(ty, prop, atom, err_node, prop_name_in,
					false)
			}
		}
		mut pt := prop.prop_type
		if prop.is_optional() && c.strict_null_checks() {
			pt = c.get_optional_type(pt, true)
		}
		return pt
	}

	if check_index {
		if idx_ty := c.get_index_type_of_type_by_kind(ty, .string) {
			if c.env.options.no_property_access_from_index_signature == .ts_true
				&& err_node != mem.nil_node_id {
				c.report_private_or_missing_prop_error(err_node, 4111, atom, prop_name_in,
					ty)
			}
			return if c.no_unchecked_indexed_access() {
				c.get_optional_type(idx_ty, true)
			} else {
				idx_ty
			}
		}
	}

	if err_node != mem.nil_node_id && c.can_emit_diag() {
		c.report_private_or_missing_prop_error(err_node, 2339, atom, prop_name_in, ty)
	}
	return c.store.error_type
}

fn (mut c Checker) find_atom(s string) mem.AtomId {
	if s == '' {
		return mem.empty_atom_id
	}
	h := checker_str_hash64(s)
	idx := int(h & atom_intern_cache_mask)
	if c.atom_intern_cache[idx].atom != mem.empty_atom_id
		&& c.atom_intern_cache[idx].hash == h
		&& c.atom_intern_cache[idx].text.len == s.len
		&& unsafe { C.memcmp(c.atom_intern_cache[idx].text.str, s.str, uint(s.len)) } == 0 {
		return c.atom_intern_cache[idx].atom
	}
	mut a := unsafe { c.store.atoms }
	if id := a.get(s) {
		c.atom_intern_cache[idx] = AtomInternCacheEntry{
			hash: h
			atom: id
			text: a.text_view(id)
		}
		return id
	}
	return mem.empty_atom_id
}

@[noinline]
fn (mut c Checker) check_element_access(node mem.NodeId) mem.TypeId {
	ev := c.sf.tree.as_element_access_expr(node)
	obj_ty := c.check_expression(ev.expression)
	arg_ty := c.check_expression(ev.argument_expression)
	strict_null := c.strict_null_checks()
	obj_flags := c.store.flags(obj_ty)
	mut base_ty := obj_ty
	mut has_nullable := false
	mut is_opt_chain := false
	if strict_null && (obj_flags & (tf_null | tf_undefined | tf_union)) != 0 {
		non_null := c.get_non_nullable_type(obj_ty)
		if non_null != obj_ty {
			has_nullable = true
			is_opt_chain = ev.question_dot_token != mem.nil_node_id
				|| c.is_in_optional_chain(ev.expression)
			if is_opt_chain {
				base_ty = non_null
			} else if (c.store.flags(non_null) & tf_never) != 0 {
				c.report_nullable_property_access(ev.expression, obj_ty)
				return c.store.error_type
			} else {
				c.report_nullable_property_access(ev.expression, obj_ty)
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
	mut res := mem.nil_type_id
	arg_ex := binder.skip_parentheses(c.sf, ev.argument_expression)
	if arg_ex != mem.nil_node_id && c.sf.kind(arg_ex) == .property_access_expression {
		pv_arg := c.sf.tree.as_property_access_expr(arg_ex)
		if c.sf.kind(pv_arg.expression) == .identifier
			&& c.sf.tree.identifier_text(pv_arg.expression) == 'Symbol' {
			sym_atom := c.find_atom('[Symbol.${c.sf.tree.text_of(pv_arg.name)}]')
			if sym_atom != mem.empty_atom_id {
				if prop := c.get_property_of_type(base_ty, sym_atom) {
					res = if prop.is_optional() && c.strict_null_checks() {
						c.get_optional_type(prop.prop_type, true)
					} else {
						prop.prop_type
					}
				}
			}
			if res == mem.nil_type_id && (c.store.flags(arg_ty) & tf_unique_es_symbol) != 0
				&& (c.store.flags(base_ty) & (tf_object | tf_intersection | tf_union)) != 0
				&& !c.has_string_index_signature(base_ty) && !c.is_empty_object_type(base_ty) {
				if c.no_implicit_any() {
					c.error_at_node(node, 7053, c.type_to_string(arg_ty),
						c.type_to_string(base_ty))
				}
				res = c.store.any_type
			}
		}
	}
	if res == mem.nil_type_id && (c.store.flags(arg_ty) & tf_unique_es_symbol) != 0 {
		usym := c.store.get(arg_ty).symbol
		if usym != nil_global_symbol_id {
			usym_atom := c.find_atom('__usym_${usym}')
			if usym_atom != mem.empty_atom_id {
				if prop := c.get_property_of_type(base_ty, usym_atom) {
					res = if prop.is_optional() && c.strict_null_checks() {
						c.get_optional_type(prop.prop_type, true)
					} else {
						prop.prop_type
					}
				}
			}
		}
	}
	if res == mem.nil_type_id {
		eff_arg_ty := if (c.store.flags(arg_ty) & tf_string) != 0
			&& c.is_for_in_variable_for_numeric_property_names(ev.argument_expression) {
			c.store.number_type
		} else {
			arg_ty
		}
		res = c.resolve_concrete_indexed_access(base_ty, eff_arg_ty, acc_expression_position)
		if res == c.store.any_type && c.no_implicit_any() && c.can_emit_diag() {
			c.check_element_access_indexability(node, ev.argument_expression, base_ty,
				eff_arg_ty)
		}
	}
	if is_opt_chain && has_nullable && strict_null {
		res = c.get_optional_type(res, true)
	}
	return c.get_flow_type_of_reference(node, res, res, mem.nil_node_id)
}

fn (mut c Checker) has_numeric_property_names(ty mem.TypeId) bool {
	if ty == mem.nil_type_id || ty == c.store.error_type {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & tf_union) != 0 {
		if d.scalar1 == 0 {
			return false
		}
		for i in 0 .. d.scalar1 {
			if !c.has_numeric_property_names(c.store.type_list_at(d.scalar0 + i)) {
				return false
			}
		}
		return true
	}
	if (d.flags & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			return c.has_numeric_property_names(con)
		}
		return false
	}
	return c.get_index_type_of_type_by_kind(ty, .number) != none
		&& c.get_index_type_of_type_by_kind(ty, .string) == none
}

fn (mut c Checker) get_for_in_variable_symbol(node mem.NodeId) GlobalSymbolId {
	init := c.sf.tree.initializer_of(node)
	if init == mem.nil_node_id {
		return nil_global_symbol_id
	}
	ik := c.sf.kind(init)
	if ik == .variable_declaration_list {
		decls := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(init, &ast.slot_declarations))
		if decls.len > 0 {
			d0 := decls[0]
			dname := c.sf.tree.name_of(d0)
			if dname != mem.nil_node_id && !binder.is_binding_pattern(c.sf, dname) {
				sym := c.get_resolved_symbol(dname)
				if sym != nil_global_symbol_id {
					return sym
				}
				return c.get_resolved_symbol(d0)
			}
		}
	} else if ik == .identifier {
		return c.get_resolved_symbol(init)
	}
	return nil_global_symbol_id
}

@[noinline]
fn (mut c Checker) is_for_in_variable_for_numeric_property_names(expr mem.NodeId) bool {
	e := binder.skip_parentheses(c.sf, expr)
	if e == mem.nil_node_id || c.sf.kind(e) != .identifier {
		return false
	}
	sym := c.get_resolved_symbol(e)
	if sym == nil_global_symbol_id
		|| (c.env.get_symbol_compact(sym).flags & binder.sym_variable) == 0 {
		return false
	}
	mut child := expr
	mut node := c.sf.tree.parent(expr)
	for node != mem.nil_node_id {
		if c.sf.kind(node) == .for_in_statement
			&& child == c.sf.tree.get_node_field_row(node, &ast.slot_statement)
			&& c.get_for_in_variable_symbol(node) == sym {
			rhs_expr := c.sf.tree.expression_of(node)
			if rhs_expr == mem.nil_node_id {
				return false
			}
			prev_sup := c.suppress_errors
			prev_hit := c.suppressed_diag_hit
			c.suppress_errors = true
			rhs_ty := c.check_expression(rhs_expr)
			c.suppress_errors = prev_sup
			c.suppressed_diag_hit = prev_hit
			return c.has_numeric_property_names(rhs_ty)
		}
		child = node
		node = c.sf.tree.parent(node)
	}
	return false
}

@[noinline]
fn (mut c Checker) can_index_single_type_with(obj mem.TypeId, idx mem.TypeId, depth int) bool {
	if depth > 6 || obj == mem.nil_type_id || idx == mem.nil_type_id {
		return true
	}
	of := c.store.flags(obj)
	if (of & (tf_any | tf_never | tf_unknown | tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0
		|| c.store.kind(obj) == .mapped || c.is_empty_object_type(obj)
		|| c.type_contains_type_parameter(obj)
		|| (!c.strict_null_checks() && (of & (tf_null | tf_undefined)) != 0) {
		return true
	}
	if (of & tf_union) != 0 {
		for m in c.get_union_members(obj) {
			if !c.can_index_single_type_with(m, idx, depth + 1) {
				return false
			}
		}
		return true
	}
	if (of & tf_intersection) != 0 {
		td := c.store.get(obj)
		for i in 0 .. td.scalar1 {
			if c.can_index_single_type_with(c.store.type_list_at(td.scalar0 + i), idx,
				depth + 1) {
				return true
			}
		}
	}
	ixf := c.store.flags(idx)
	if (ixf & (tf_any | tf_never | tf_intersection | tf_unique_es_symbol)) != 0
		|| c.store.kind(idx) == .index || c.type_contains_type_parameter(idx) {
		return true
	}
	if (ixf & tf_union) != 0 {
		for m in c.get_union_members(idx) {
			if !c.can_index_single_type_with(obj, m, depth + 1) {
				return false
			}
		}
		return true
	}
	if (ixf & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(idx)
		if con != mem.nil_type_id && con != idx {
			return c.can_index_single_type_with(obj, con, depth + 1)
		}
		return true
	}
	if (of & tf_string_like) != 0 && (ixf & (tf_number | tf_number_literal)) != 0 {
		return true
	}
	if c.is_array_type(obj) || c.store.kind(obj) == .tuple {
		if (ixf & (tf_number | tf_number_literal)) != 0 {
			return true
		}
		if (ixf & tf_string_literal) != 0 {
			atom := mem.AtomId(c.store.get(idx).scalar0)
			if atom == c.store.atom_length || c.get_property_of_type(obj, atom) != none {
				return true
			}
			sname := c.atom_text(atom)
			n := sname.int()
			if sname == n.str() && n >= 0 {
				return true
			}
			return false
		}
		return false
	}
	if (ixf & tf_string_literal) != 0 {
		atom := mem.AtomId(c.store.get(idx).scalar0)
		if c.get_property_of_type(obj, atom) != none {
			return true
		}
		if c.get_index_type_of_type_by_kind(obj, .string) != none {
			return true
		}
		sname := c.atom_text(atom)
		n := sname.int()
		if sname == n.str() && n >= 0 {
			if c.get_index_type_of_type_by_kind(obj, .number) != none {
				return true
			}
		}
		return false
	}
	if (ixf & tf_number_literal) != 0 {
		id_nv := c.store.get(idx).f64_val()
		n_int := int(id_nv)
		if id_nv >= 0 && f64(n_int) == id_nv {
			na := c.find_atom(n_int.str())
			if na != mem.empty_atom_id && c.get_property_of_type(obj, na) != none {
				return true
			}
		} else {
			sa := c.find_atom(c.type_to_string(idx))
			if sa != mem.empty_atom_id && c.get_property_of_type(obj, sa) != none {
				return true
			}
		}
		return c.get_index_type_of_type_by_kind(obj, .number) != none
			|| c.get_index_type_of_type_by_kind(obj, .string) != none
	}
	if (ixf & tf_number) != 0 {
		return c.get_index_type_of_type_by_kind(obj, .number) != none
			|| c.get_index_type_of_type_by_kind(obj, .string) != none
	}
	if (ixf & tf_string) != 0 {
		return c.get_index_type_of_type_by_kind(obj, .string) != none
	}
	return false
}

@[noinline]
fn (mut c Checker) check_element_access_indexability(err_node mem.NodeId, arg_node mem.NodeId, base_ty mem.TypeId, arg_ty mem.TypeId) {
	if (c.store.flags(base_ty) & (tf_any | tf_never | tf_unknown)) != 0
		|| (c.store.flags(arg_ty) & (tf_any | tf_never)) != 0 {
		return
	}
	if c.can_index_single_type_with(base_ty, arg_ty, 0) {
		return
	}
	if c.get_index_type_of_type_by_kind(base_ty, .number) != none {
		c.error_at_node(arg_node, 7015)
		return
	}
	if !c.is_part_worker && !c.should_skip_file_diagnostics(c.sf) {
		arg_str := c.type_to_string(arg_ty)
		base_str := c.type_to_string(base_ty)
		r := binder.get_error_range_for_node_cached(c.sf, err_node, mut c.err_text_cache)
		dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
		mut top_diag := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen,
			7053, arg_str, base_str)
		af := c.store.flags(arg_ty)
		if (af & tf_string_literal) != 0 {
			pname := c.atom_text(mem.AtomId(c.store.get(arg_ty).scalar0)).clone()
			top_diag.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name,
				r.pos, dlen, 2339, pname, base_str)
		} else if (af & tf_number_literal) != 0 {
			top_diag.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name,
				r.pos, dlen, 2339, arg_str, base_str)
		} else if (af & (tf_number | tf_string)) != 0 {
			top_diag.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name,
				r.pos, dlen, 7054, arg_str, base_str)
		}
		c.file_diagnostics << top_diag
	}
}

@[noinline]
fn (mut c Checker) check_call_with_targs_slow(node mem.NodeId, cv ast.CallExprView) mem.TypeId {
	ta_nodes := c.sf.tree.list_slice(cv.type_arguments)
	if ta_nodes.len == 0 {
		return c.check_call_expression_with_targs(node, cv, empty_view[mem.TypeId](),
			false)
	}
	if ta_nodes.len <= 8 {
		mut s_targs := [8]mem.TypeId{}
		for ti, ta in ta_nodes {
			s_targs[ti] = c.get_type_from_type_node(ta)
		}
		targs := ptr_view(unsafe { &s_targs[0] }, ta_nodes.len)
		return c.check_call_expression_with_targs(node, cv, targs, false)
	}
	mut h_targs := []mem.TypeId{cap: ta_nodes.len}
	for ta in ta_nodes {
		h_targs << c.get_type_from_type_node(ta)
	}
	return c.check_call_expression_with_targs(node, cv, h_targs, true)
}

@[noinline]
fn (mut c Checker) check_call_dynamic_import_slow(call_node mem.NodeId, args []mem.NodeId) mem.TypeId {
	if c.env.options.module == .es2015 && c.can_emit_diag() {
		c.error_at_node(call_node, 1323)
	}
	mut spec_ty := mem.nil_type_id
	for i, arg in args {
		aty := c.check_expression(arg)
		if i == 0 {
			spec_ty = aty
		}
	}
	if args.len >= 1 && spec_ty != mem.nil_type_id {
		sf := c.store.flags(spec_ty)
		if ((sf & (tf_null | tf_undefined)) != 0
			|| ((sf & tf_any) == 0 && !c.is_type_assignable_to(spec_ty, c.store.string_type)))
			&& c.can_emit_diag() {
			c.error_at_node(args[0], 7036, c.type_to_string(spec_ty))
		}
	}
	mut mod_ty := c.store.any_type
	if args.len >= 1 {
		a0 := binder.skip_parentheses(c.sf, args[0])
		if c.sf.kind(a0) in [.string_literal, .no_substitution_template_literal] {
			spec := strip_quotes(c.sf.tree.literal_text(a0))
			target_fid := c.env.resolve_import_node(c.sf.file_id, a0, spec)
			if target_fid != mem.nil_file_id {
				t_idx := c.env.file_index(target_fid)
				if t_idx >= 0 && c.env.module_symbols[t_idx] != nil_global_symbol_id {
					mod_ty = c.get_type_of_symbol(c.env.module_symbols[t_idx])
				}
			} else if spec != '' {
				amb_sym := c.env.lookup_ambient_module(spec)
				if amb_sym != nil_global_symbol_id {
					mod_ty = c.get_type_of_symbol(amb_sym)
				}
			}
		}
	}
	return c.wrap_in_promise_type(mod_ty)
}

@[noinline]
fn (mut c Checker) check_call_super_slow(node mem.NodeId, unwrapped_callee mem.NodeId, targs []mem.TypeId, args []mem.NodeId) mem.TypeId {
	ctor_ty, super_ht := c.get_super_constructor_type_and_heritage(unwrapped_callee)
	if super_ht != mem.nil_node_id && (c.store.flags(ctor_ty) & tf_null) != 0
		&& (c.store.flags(ctor_ty) & tf_any) == 0 {
		mut cur_fn := c.sf.tree.parent(node)
		for cur_fn != mem.nil_node_id {
			ck := c.sf.kind(cur_fn)
			if ck == .constructor {
				if c.can_emit_diag() {
					c.error_at_node(node, 17005)
				}
				return c.store.any_type
			}
			if ck in [.function_declaration, .function_expression, .method_declaration, .get_accessor,
				.set_accessor, .class_declaration, .class_expression] {
				break
			}
			cur_fn = c.sf.tree.parent(cur_fn)
		}
	}
	if targs.len == 0 && super_ht != mem.nil_node_id {
		super_ta_nodes := c.sf.tree.list_slice(c.sf.tree.type_arguments_of(super_ht))
		super_ta_len := super_ta_nodes.len
		if super_ta_len > 0 && super_ta_len <= 8 {
			mut s_super_targs := [8]mem.TypeId{}
			for si, sta in super_ta_nodes {
				s_super_targs[si] = c.get_type_from_type_node(sta)
			}
			eff_targs := ptr_view(unsafe { &s_super_targs[0] }, super_ta_len)
			_, _ = c.resolve_call(node, ctor_ty, true, eff_targs, args)
			return c.store.void_type
		} else if super_ta_len > 8 {
			mut h_super_targs := []mem.TypeId{cap: super_ta_len}
			for sta in super_ta_nodes {
				h_super_targs << c.get_type_from_type_node(sta)
			}
			_, _ = c.resolve_call(node, ctor_ty, true, h_super_targs, args)
			unsafe {
				h_super_targs.free()
			}
			return c.store.void_type
		}
	}
	_, _ = c.resolve_call(node, ctor_ty, true, targs, args)
	return c.store.void_type
}

@[noinline]
fn (mut c Checker) check_call_contextual_callee_slow(args []mem.NodeId) mem.TypeId {
	for arg in args {
		if c.is_context_sensitive_expr(arg) || c.sf.kind(arg) == .spread_element {
			return mem.nil_type_id
		}
	}
	prev_sup := c.suppress_errors
	prev_hit := c.suppressed_diag_hit
	c.suppress_errors = true
	c.suppressed_diag_hit = false
	mut s_params := [8]SignatureParam{}
	mut h_params := if args.len > 8 {
		[]SignatureParam{cap: args.len}
	} else {
		empty_view[SignatureParam]()
	}
	for i, arg in args {
		aty := c.check_expression(arg)
		a_atom := if i < 8 { c.arg_atoms[i] } else { c.intern_atom('a${i}') }
		sp_item := new_signature_param(a_atom, aty, false, false)
		if args.len <= 8 {
			s_params[i] = sp_item
		} else {
			h_params << sp_item
		}
	}
	c.suppress_errors = prev_sup
	c.suppressed_diag_hit = prev_hit || c.suppressed_diag_hit
	ctx_sig := unsafe {
		sp_ptr := if args.len <= 8 { &s_params[0] } else { &h_params[0] }
		c.alloc_simple_sig_raw(sp_ptr, args.len, c.store.wildcard_type)
	}
	callee_ctx := c.create_function_type_from_sig(ctx_sig)
	if args.len > 8 {
		unsafe {
			h_params.free()
		}
	}
	return callee_ctx
}

@[noinline]
fn (mut c Checker) check_call_expression(node mem.NodeId) mem.TypeId {
	ckey := node_key(c.sf.file_id, node)
	prev_ac := c.active_call_exprs.get_or_default(ckey, 0)
	if prev_ac == 0 {
		c.active_call_exprs.set(ckey, 1)
	}
	cv := c.sf.tree.as_call_expr(node)
	res := if cv.type_arguments > mem.empty_node_list_id {
		c.check_call_with_targs_slow(node, cv)
	} else {
		c.check_call_expression_with_targs(node, cv, empty_view[mem.TypeId](), false)
	}
	if prev_ac == 0 {
		c.active_call_exprs.delete(ckey)
	}
	return res
}

@[noinline]
fn (mut c Checker) check_call_expression_with_targs(node mem.NodeId, cv ast.CallExprView, targs []mem.TypeId, free_targs bool) mem.TypeId {
	args := c.sf.tree.list_slice(cv.arguments)
	unwrapped_callee := binder.skip_parentheses(c.sf, cv.expression)
	uk := c.sf.kind(unwrapped_callee)
	if uk == .import_keyword {
		if free_targs {
			unsafe {
				targs.free()
			}
		}
		return c.check_call_dynamic_import_slow(node, args)
	}
	if uk == .super_keyword {
		ret_s := c.check_call_super_slow(node, unwrapped_callee, targs, args)
		if free_targs {
			unsafe {
				targs.free()
			}
		}
		return ret_s
	}

	mut callee_ctx := mem.nil_type_id
	if args.len > 0 && uk in [.call_expression, .arrow_function, .function_expression] {
		callee_ctx = c.check_call_contextual_callee_slow(args)
	}
	callee_ty := if callee_ctx != mem.nil_type_id {
		c.check_expression_with_contextual_type(cv.expression, callee_ctx)
	} else {
		c.check_expression(cv.expression)
	}
	mut base_callee := callee_ty
	mut is_opt_nullable := false
	if (cv.question_dot_token != mem.nil_node_id || c.is_in_optional_chain(cv.expression))
		&& c.strict_null_checks() {
		nn := c.get_non_nullable_type(callee_ty)
		if nn != callee_ty {
			is_opt_nullable = true
			base_callee = nn
		}
	}
	prev_diags := c.file_diagnostics.len
	_, mut ret_ty := c.resolve_call(node, base_callee, false, targs, args)
	if _unlikely_(c.file_diagnostics.len > prev_diags) {
		c.adjust_not_callable_call_diag(node, cv.expression, base_callee, prev_diags)
	}
	if free_targs {
		unsafe {
			targs.free()
		}
	}
	if is_opt_nullable && c.strict_null_checks() {
		ret_ty = c.get_optional_type(ret_ty, true)
	}
	return ret_ty
}

@[noinline]
fn (mut c Checker) adjust_not_callable_call_diag(call_node mem.NodeId, callee mem.NodeId, base_callee mem.TypeId, prev_diags int) {
	if c.flow_depth != 0 || c.suppress_errors || c.file_diagnostics.len <= prev_diags {
		return
	}
	last_i := c.file_diagnostics.len - 1
	if c.file_diagnostics[last_i].code != 2349 {
		return
	}
	nr := binder.get_error_range_for_node_cached(c.sf, call_node, mut c.err_text_cache)
	if c.file_diagnostics[last_i].start != nr.pos {
		return
	}
	if c.sf.kind(callee) == .property_access_expression {
		prop_name := c.sf.tree.name_of(callee)
		if prop_name != mem.nil_node_id {
			pr := binder.get_error_range_for_node_cached(c.sf, prop_name, mut c.err_text_cache)
			c.file_diagnostics[last_i].start = pr.pos
			c.file_diagnostics[last_i].length = if pr.end > pr.pos {
				pr.end - pr.pos
			} else {
				i32(0)
			}
		}
	}
	if c.file_diagnostics[last_i].message_chain.len == 0 && base_callee != mem.nil_type_id
		&& base_callee != c.store.error_type
		&& (c.store.flags(base_callee) & (tf_union | tf_any | tf_unknown | tf_never)) == 0 {
		app_ty := c.get_apparent_type(base_callee)
		disp_ty := if app_ty != mem.nil_type_id { app_ty } else { base_callee }
		d := c.file_diagnostics[last_i]
		c.file_diagnostics[last_i].message_chain << diag.new_diagnostic_by_code(d.file_id,
			d.file_name, d.start, d.length, 2757, c.type_to_string(disp_ty))
	}
}

@[noinline]
fn (c &Checker) is_in_optional_chain(node mem.NodeId) bool {
	mut cur := binder.skip_parentheses(c.sf, node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .property_access_expression || k == .element_access_expression
			|| k == .call_expression {
			if c.sf.tree.get_node_field_row(cur, &ast.slot_question_dot_token) != mem.nil_node_id {
				return true
			}
			cur = binder.skip_parentheses(c.sf, c.sf.tree.expression_of(cur))
			continue
		}
		if k == .non_null_expression {
			cur = binder.skip_parentheses(c.sf, c.sf.tree.expression_of(cur))
			continue
		}
		break
	}
	return false
}

fn (mut c Checker) get_super_constructor_type_and_heritage(node mem.NodeId) (mem.TypeId, mem.NodeId) {
	cls := binder.get_containing_class(c.sf, node)
	if cls != mem.nil_node_id {
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cls, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
				if types.len > 0 {
					ht, expr := c.unwrap_heritage_expr_node(types[0])
					if expr != mem.nil_node_id {
						return c.check_expression(expr), ht
					}
				}
			}
		}
	}
	return c.store.any_type, mem.nil_node_id
}

@[noinline]
fn (mut c Checker) check_new_expression(node mem.NodeId) mem.TypeId {
	expr := c.sf.tree.expression_of(node)
	callee_ty := c.check_expression(expr)
	ta_nodes := c.sf.tree.list_slice(c.sf.tree.type_arguments_of(node))
	args := c.sf.tree.list_slice(c.sf.tree.arguments_of(node))
	if !c.no_implicit_any() && (c.store.flags(callee_ty) & (tf_any | tf_unknown | tf_never)) == 0
		&& c.get_construct_signatures_of_type(callee_ty).len == 0
		&& c.get_call_signatures_of_type(callee_ty).len > 0 {
		mut ret_ty := mem.nil_type_id
		if ta_nodes.len == 0 {
			_, ret_ty = c.resolve_call(node, callee_ty, false, empty_view[mem.TypeId](),
				args)
		} else if ta_nodes.len <= 8 {
			mut s_targs := [8]mem.TypeId{}
			for i, ta in ta_nodes {
				s_targs[i] = c.get_type_from_type_node(ta)
			}
			_, ret_ty = c.resolve_call(node, callee_ty, false, ptr_view(unsafe { &s_targs[0] },
				ta_nodes.len), args)
		} else {
			mut targs := []mem.TypeId{cap: ta_nodes.len}
			for ta in ta_nodes {
				targs << c.get_type_from_type_node(ta)
			}
			_, ret_ty = c.resolve_call(node, callee_ty, false, targs, args)
			unsafe {
				targs.free()
			}
		}
		if ret_ty != mem.nil_type_id && ret_ty != c.store.error_type
			&& (c.store.flags(ret_ty) & tf_void) == 0 && c.can_emit_diag() {
			c.error_at_node(node, 2350)
		}
		return c.store.any_type
	}
	if ta_nodes.len == 0 {
		_, ret_ty := c.resolve_call(node, callee_ty, true, empty_view[mem.TypeId](),
			args)
		return ret_ty
	}
	if ta_nodes.len <= 8 {
		mut s_targs := [8]mem.TypeId{}
		for i, ta in ta_nodes {
			s_targs[i] = c.get_type_from_type_node(ta)
		}
		_, ret_ty := c.resolve_call(node, callee_ty, true, ptr_view(unsafe { &s_targs[0] },
			ta_nodes.len), args)
		return ret_ty
	}
	mut targs := []mem.TypeId{cap: ta_nodes.len}
	for ta in ta_nodes {
		targs << c.get_type_from_type_node(ta)
	}
	_, ret_ty := c.resolve_call(node, callee_ty, true, targs, args)
	unsafe {
		targs.free()
	}
	return ret_ty
}

@[noinline]
fn (mut c Checker) check_tagged_template_expression(node mem.NodeId) mem.TypeId {
	tag := c.sf.tree.get_node_field_row(node, &ast.slot_tag)
	tmpl := c.sf.tree.get_node_field_row(node, &ast.slot_template)
	tag_ty := c.check_expression(tag)
	ta_nodes := c.sf.tree.list_slice(c.sf.tree.type_arguments_of(node))
	tsa_ty := c.get_builtin_declared_type('TemplateStringsArray')
	mut s_targs := [8]mem.TypeId{}
	mut h_targs := if ta_nodes.len > 8 {
		[]mem.TypeId{cap: ta_nodes.len}
	} else {
		empty_view[mem.TypeId]()
	}
	for i, ta in ta_nodes {
		tv := c.get_type_from_type_node(ta)
		if ta_nodes.len <= 8 {
			s_targs[i] = tv
		} else {
			h_targs << tv
		}
	}
	targs_view := if ta_nodes.len == 0 {
		empty_view[mem.TypeId]()
	} else if ta_nodes.len <= 8 {
		ptr_view(unsafe { &s_targs[0] }, ta_nodes.len)
	} else {
		h_targs
	}
	mut s_cargs := [8]mem.NodeId{}
	s_cargs[0] = mem.nil_node_id
	mut cn := 1
	mut h_cargs := empty_view[mem.NodeId]()
	mut use_heap_args := false
	if tmpl != mem.nil_node_id && c.sf.kind(tmpl) == .template_expression {
		spans := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(tmpl, &ast.slot_template_spans))
		if spans.len + 1 <= 8 {
			for sp in spans {
				expr := c.sf.tree.expression_of(sp)
				if expr != mem.nil_node_id {
					s_cargs[cn] = expr
					cn++
				}
			}
		} else {
			use_heap_args = true
			h_cargs = []mem.NodeId{cap: spans.len + 1}
			h_cargs << mem.nil_node_id
			for sp in spans {
				expr := c.sf.tree.expression_of(sp)
				if expr != mem.nil_node_id {
					h_cargs << expr
				}
			}
		}
	}
	cargs_view := if use_heap_args {
		h_cargs
	} else {
		ptr_view(unsafe { &s_cargs[0] }, cn)
	}
	_, ret_ty := c.resolve_call_ex(node, tag_ty, false, targs_view, cargs_view, tsa_ty)
	if ta_nodes.len > 8 {
		unsafe {
			h_targs.free()
		}
	}
	if use_heap_args {
		unsafe {
			h_cargs.free()
		}
	}
	return ret_ty
}

@[noinline]
fn (mut c Checker) check_type_assertion(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	t_node := c.sf.tree.type_of(node)
	expr := c.sf.tree.expression_of(node)
	// `expr as const`
	if c.sf.kind(t_node) == .const_keyword {
		return c.check_const_assertion_expr_ctx(expr, contextual)
	}
	if c.sf.kind(t_node) == .type_reference {
		tn := c.sf.tree.get_node_field_row(t_node, &ast.slot_type_name)
		if c.sf.kind(tn) == .const_keyword
			|| (c.sf.kind(tn) == .identifier && c.sf.tree.identifier_text(tn) == 'const') {
			return c.check_const_assertion_expr_ctx(expr, contextual)
		}
	}
	target_ty := c.get_type_from_type_node(t_node)
	expr_ty := c.check_expression_with_contextual_type(expr, target_ty)
	if !c.is_type_comparable_to(expr_ty, target_ty) && !c.is_type_comparable_to(target_ty, expr_ty) {
		if !c.is_weak_type_comparable_for_assertion(expr_ty, target_ty) && c.can_emit_diag() {
			c.error_at_node(node, 2352, c.type_to_string(expr_ty),
				c.type_to_string(target_ty))
		}
	}
	return target_ty
}

fn (mut c Checker) is_weak_type_comparable_for_assertion(expr_ty mem.TypeId, target_ty mem.TypeId) bool {
	ef := c.store.flags(expr_ty)
	tf := c.store.flags(target_ty)
	if (ef & (tf_object | tf_intersection)) == 0 || (tf & (tf_object | tf_intersection)) == 0 {
		return false
	}
	trm := c.resolve_structured_type_members(target_ty)
	if trm.props_len == 0 || trm.call_sigs_len > 0 || trm.ctor_sigs_len > 0 || trm.indices_len > 0 {
		return false
	}
	for i in 0 .. trm.props_len {
		if !c.store.prop_at(trm.props_start + i).is_optional() {
			return false
		}
	}
	erm := c.resolve_structured_type_members(expr_ty)
	for i in 0 .. trm.props_len {
		tp := c.store.prop_at(trm.props_start + i)
		if ep := c.store.find_property_in_members(erm, tp.name_atom) {
			if !c.is_type_comparable_to(ep.prop_type, tp.prop_type)
				&& !c.is_type_comparable_to(tp.prop_type, ep.prop_type) {
				return false
			}
		}
	}
	return true
}

fn (c &Checker) has_mutable_array_or_tuple_contextual_type(ctx mem.TypeId) bool {
	if ctx == mem.nil_type_id {
		return false
	}
	eff := c.unwrap_noinfer_type(ctx)
	d := c.store.get(eff)
	if (d.flags & tf_union) != 0 {
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if c.has_mutable_array_or_tuple_contextual_type(m) {
				return true
			}
		}
		return false
	}
	if d.kind == .tuple {
		return (d.object_flags & of_is_readonly) == 0
	}
	if (d.flags & tf_type_parameter) != 0 && d.type0 != mem.nil_type_id && d.type0 != eff {
		return c.has_mutable_array_or_tuple_contextual_type(d.type0)
	}
	return c.is_array_type(eff) && !c.is_readonly_array_type(eff)
}

fn (mut c Checker) check_const_assertion_expr(expr_in mem.NodeId) mem.TypeId {
	return c.check_const_assertion_expr_ctx(expr_in, mem.nil_type_id)
}

fn (mut c Checker) check_const_assertion_expr_ctx(expr_in mem.NodeId, contextual mem.TypeId) mem.TypeId {
	expr := binder.skip_parentheses(c.sf, expr_in)
	k := c.sf.kind(expr)
	match k {
		.string_literal, .no_substitution_template_literal {
			return c.get_string_literal_type_fast(c.sf.tree.literal_text(expr), false)
		}
		.numeric_literal {
			return c.store.get_number_literal_type(parse_js_number_fast(c.sf.tree.literal_text(expr)),
				false)
		}
		.big_int_literal {
			if (c.sf.tree.flags(expr) & ast.nf_ambient) == 0
				&& int(c.env.options.get_emit_script_target()) < 7 && c.can_emit_diag() {
				c.error_at_node(expr, 2737)
			}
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
			eff_ctx := c.unwrap_noinfer_type(contextual)
			for i, el in el_nodes {
				if c.sf.kind(el) == .spread_element {
					sp := c.check_const_assertion_expr(c.sf.tree.expression_of(el))
					if c.store.kind(sp) == .tuple {
						for se in c.store.tuple_elem_slice(c.store.get(sp).scalar0, c.store.get(sp).scalar1) {
							elems << se
						}
					} else if c.is_array_type(sp) {
						elems << TupleElementInfo{
							flags:        elem_rest
							element_type: c.get_element_type_of_array_type(sp)
							is_rest:      true
						}
					} else {
						elems << TupleElementInfo{
							flags:        elem_variadic
							element_type: sp
							is_rest:      true
						}
					}
					continue
				}
				el_ctx := if eff_ctx != mem.nil_type_id {
					c.get_contextual_element_type(eff_ctx, i)
				} else {
					mem.nil_type_id
				}
				elems << TupleElementInfo{
					flags:        elem_required
					element_type: c.check_const_assertion_expr_ctx(el, el_ctx)
				}
			}
			is_ro := !c.has_mutable_array_or_tuple_contextual_type(eff_ctx)
			res_tup_ca := c.store.create_tuple_type(elems, is_ro, mem.nil_type_id)
			unsafe {
				elems.free()
			}
			return res_tup_ca
		}
		.object_literal_expression {
			eff_ctx := c.unwrap_noinfer_type(contextual)
			prop_nodes := c.sf.tree.list_slice(c.sf.tree.properties_of(expr))
			mut props := []PropertyInfo{cap: prop_nodes.len}
			mut prop_idx := mem.FlatMapU32{}
			mut prop_idx_active := false
			for p in prop_nodes {
				if c.sf.kind(p) == .property_assignment {
					pname_n := c.sf.tree.name_of(p)
					if pname_n != mem.nil_node_id && c.sf.kind(pname_n) == .computed_property_name {
						c.check_expression(c.sf.tree.expression_of(pname_n))
					}
					pname := c.get_property_name_text(pname_n)
					ctx_prop := if eff_ctx != mem.nil_type_id && pname != '' {
						c.get_type_of_property_of_contextual_type(eff_ctx, pname)
					} else {
						mem.nil_type_id
					}
					pty := c.check_const_assertion_expr_ctx(c.sf.tree.initializer_of(p),
						ctx_prop)
					if pname != '' {
						prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
							prop_idx_active, make_simple_prop(c.intern_atom(pname),
								nil_global_symbol_id, pty, prop_flag_readonly, c.sf.file_id, p),
							false)
					}
				} else if c.sf.kind(p) == .method_declaration {
					pname := c.get_property_name_text(c.sf.tree.name_of(p))
					ctx_prop := if eff_ctx != mem.nil_type_id && pname != '' {
						c.get_type_of_property_of_contextual_type(eff_ctx, pname)
					} else {
						mem.nil_type_id
					}
					mty := c.check_function_expression(p, ctx_prop)
					if pname != '' {
						prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
							prop_idx_active, make_simple_prop(c.intern_atom(pname),
								nil_global_symbol_id, mty, prop_flag_readonly | prop_flag_method,
								c.sf.file_id, p), false)
					}
				} else if c.sf.kind(p) == .spread_assignment {
					sty := c.check_const_assertion_expr(c.sf.tree.expression_of(p))
					srm := c.resolve_structured_type_members(sty)
					for spi in 0 .. srm.props_len {
						sp := *c.store.props.get(srm.props_start + spi)
						prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
							prop_idx_active, sp.with_flag(prop_flag_readonly, true), false)
					}
				} else if c.sf.kind(p) == .shorthand_property_assignment {
					name_n := c.sf.tree.name_of(p)
					pty := c.store.get_regular_type_of_literal_type(c.check_identifier(name_n))
					pname := c.sf.tree.identifier_text(name_n)
					if pname != '' {
						prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
							prop_idx_active, make_simple_prop(c.intern_atom(pname),
								nil_global_symbol_id, pty, prop_flag_readonly, c.sf.file_id, p),
							false)
					}
				}
			}
			if prop_idx_active {
				prop_idx.free()
			}
			res_obj_ca := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
				empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_object_literal)
			unsafe {
				props.free()
			}
			return res_obj_ca
		}
		else {
			res := if contextual != mem.nil_type_id {
				c.check_expression_with_contextual_type(expr, contextual)
			} else {
				c.check_expression(expr)
			}
			return c.store.get_regular_type_of_literal_type(res)
		}
	}
}

@[noinline]
fn (mut c Checker) check_satisfies_expression(node mem.NodeId) mem.TypeId {
	t_node := c.sf.tree.type_of(node)
	expr := c.sf.tree.expression_of(node)
	target_ty := c.get_type_from_type_node(t_node)
	expr_ty := c.check_expression_with_contextual_type(expr, target_ty)
	c.check_type_assignable_to_with_code(expr_ty, target_ty, expr, 1360)
	return expr_ty
}

@[noinline]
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
				v := -parse_js_number_fast(c.sf.tree.literal_text(operand))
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

@[noinline]
fn (mut c Checker) check_binary_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	bv := c.sf.tree.as_binary_expr(node)
	op := c.sf.kind(bv.operator_token)

	// Assignment operators
	if op == .equals_token {
		unw_left := binder.skip_parentheses(c.sf, bv.left)
		if unw_left != mem.nil_node_id {
			uwk := c.sf.kind(unw_left)
			if uwk == .array_literal_expression {
				rhs_ty := c.check_expression(bv.right)
				c.check_array_destructuring_assignment_slow(unw_left, bv.right, rhs_ty)
				return rhs_ty
			}
			if uwk == .object_literal_expression {
				rhs_ty := c.check_expression(bv.right)
				c.check_object_destructuring_assignment_slow(unw_left, rhs_ty)
				return rhs_ty
			}
		}
	}
	if op == .equals_token || (u16(op) >= u16(ast.kind_first_compound_assignment)
		&& u16(op) <= u16(ast.kind_last_compound_assignment)) {
		lhs_ty := c.check_assignment_target(bv.left)
		is_evolving := op == .equals_token && c.is_evolving_variable_ident(bv.left)
		rhs_ty := if op == .equals_token {
			if is_evolving {
				c.check_expression(bv.right)
			} else {
				c.check_expression_with_contextual_type(bv.right, lhs_ty)
			}
		} else {
			c.check_expression(bv.right)
		}
		if op == .equals_token {
			if !is_evolving {
				prev_diags := c.file_diagnostics.len
				if !c.check_type_assignable_to(rhs_ty, lhs_ty, bv.left)
					&& c.file_diagnostics.len > prev_diags {
					c.maybe_retarget_assign_diag_to_rhs(bv.left, bv.right, rhs_ty, lhs_ty,
						prev_diags)
				}
			}
			return rhs_ty
		}
		if op == .question_question_equals_token {
			return c.get_union_type_2(c.get_non_nullable_type(lhs_ty), rhs_ty)
		}
		if op == .bar_bar_equals_token {
			return c.get_union_type_2(c.remove_falsy_types(lhs_ty), rhs_ty)
		}
		if op == .ampersand_ampersand_equals_token {
			return c.get_union_type_2(c.narrow_to_falsy_types(lhs_ty), rhs_ty)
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
	mut rhs_ctx := contextual
	if rhs_ctx == mem.nil_type_id
		&& (op == .question_question_token || op == .bar_bar_token) {
		cand := if op == .question_question_token {
			c.get_non_nullable_type(lhs_ty)
		} else {
			c.remove_falsy_types(lhs_ty)
		}
		if cand != mem.nil_type_id && (c.store.flags(cand) & (tf_never | tf_any | tf_unknown)) == 0 {
			rhs_ctx = cand
		}
	}
	rhs_ty := c.check_expression_with_contextual_type(bv.right, rhs_ctx)

	match op {
		.plus_token {
			lf := c.store.flags(lhs_ty)
			rf := c.store.flags(rhs_ty)
			if (lf & tf_any) != 0 || (rf & tf_any) != 0 {
				return if c.is_string_like_for_op(lhs_ty) || c.is_string_like_for_op(rhs_ty) {
					c.store.string_type
				} else {
					c.store.any_type
				}
			}
			if c.is_string_like_for_op(lhs_ty) || c.is_string_like_for_op(rhs_ty) {
				return c.store.string_type
			}
			if c.is_bigint_like_for_op(lhs_ty) && c.is_bigint_like_for_op(rhs_ty) {
				return c.store.big_int_type
			}
			if !c.is_number_like_for_op(lhs_ty) || !c.is_number_like_for_op(rhs_ty) {
				if c.can_emit_diag() {
					l_disp := c.get_base_type_of_literal_type_for_diag(lhs_ty)
					r_disp := c.get_base_type_of_literal_type_for_diag(rhs_ty)
					c.error_at_node(node, 2365, '+', c.type_to_string(l_disp),
						c.type_to_string(r_disp))
				}
				return c.store.error_type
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
			if c.is_bigint_like_for_op(lhs_ty) && c.is_bigint_like_for_op(rhs_ty) {
				return c.store.big_int_type
			}
			if !c.is_number_like_for_op(lhs_ty) {
				c.error_at_node(bv.left, 2362)
			}
			if !c.is_number_like_for_op(rhs_ty) {
				c.error_at_node(bv.right, 2363)
			}
			return c.store.number_type
		}
		.less_than_token, .greater_than_token, .less_than_equals_token,
		.greater_than_equals_token {
			return c.store.boolean_type
		}
		.instance_of_keyword {
			if c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors {
				c.check_instanceof_operands_slow(bv.left, bv.right, lhs_ty, rhs_ty)
			}
			return c.store.boolean_type
		}
		.in_keyword {
			if c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors {
				c.check_in_operands_slow(bv.left, bv.right, lhs_ty, rhs_ty)
			}
			return c.store.boolean_type
		}
		.equals_equals_token, .exclamation_equals_token, .equals_equals_equals_token,
		.exclamation_equals_equals_token {
			nullish_cmp := (c.store.flags(lhs_ty) & (tf_undefined | tf_null)) != 0
				|| (c.store.flags(rhs_ty) & (tf_undefined | tf_null)) != 0
			if !nullish_cmp && !c.is_type_comparable_to(lhs_ty, rhs_ty)
				&& !c.is_type_comparable_to(rhs_ty, lhs_ty) {
				if c.can_emit_diag() {
					c.error_at_node(node, 2367, c.type_to_string(lhs_ty),
						c.type_to_string(rhs_ty))
				}
			}
			return c.store.boolean_type
		}
		.ampersand_ampersand_token {
			c.check_truthiness_of_condition(bv.left)
			falsy_l := c.narrow_to_falsy_types(lhs_ty)
			if (c.store.flags(falsy_l) & tf_never) != 0 {
				return rhs_ty
			}
			return c.get_union_type_2(falsy_l, rhs_ty)
		}
		.bar_bar_token {
			c.check_truthiness_of_condition(bv.left)
			truthy_l := c.remove_falsy_types(lhs_ty)
			if (c.store.flags(truthy_l) & tf_never) != 0 {
				return rhs_ty
			}
			if c.is_never_array_type(rhs_ty) && c.union_contains_array_type(truthy_l) {
				return truthy_l
			}
			return c.get_union_type_2(truthy_l, rhs_ty)
		}
		.question_question_token {
			if c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors {
				c.check_nullish_coalesce_operand_left(bv.left)
			}
			nn_l := c.get_non_nullable_type(lhs_ty)
			if nn_l == lhs_ty && (c.store.flags(lhs_ty) & (tf_any | tf_unknown)) == 0 {
				return lhs_ty
			}
			if c.is_never_array_type(rhs_ty) && c.union_contains_array_type(nn_l) {
				return nn_l
			}
			if c.is_empty_object_type(rhs_ty) && !c.is_empty_object_type(nn_l)
				&& (c.store.flags(nn_l) & (tf_object | tf_intersection)) != 0
				&& c.is_type_assignable_to(rhs_ty, nn_l) {
				return nn_l
			}
			return c.get_union_type_2(nn_l, rhs_ty)
		}
		.comma_token {
			if c.env.options.allow_unreachable_code != .ts_true && c.can_emit_diag()
				&& c.is_side_effect_free_expr(bv.left) && !c.is_indirect_call_comma(node) {
				c.error_at_node(bv.left, 2695)
			}
			return rhs_ty
		}
		else {
			return rhs_ty
		}
	}
}

@[inline]
fn (c &Checker) is_never_array_type(ty mem.TypeId) bool {
	return c.is_array_type(ty) && !c.is_readonly_array_type(ty)
		&& (c.store.flags(c.get_element_type_of_array_type(ty)) & tf_never) != 0
}

fn (c &Checker) union_contains_array_type(ty mem.TypeId) bool {
	if c.is_array_type(ty) {
		return true
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		td := c.store.get(ty)
		for i in 0 .. td.scalar1 {
			if c.is_array_type(c.store.type_list_at(td.scalar0 + i)) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) check_assignment_target(lhs mem.NodeId) mem.TypeId {
	node := binder.skip_parentheses(c.sf, lhs)
	k := c.sf.kind(node)
	if k == .identifier {
		name := c.sf.tree.identifier_text(node)
		sym_id := c.resolve_name(node, name, binder.sym_value | binder.sym_alias)
		if sym_id == nil_global_symbol_id {
			if !c.check_and_report_error_for_missing_prefix(node, c.intern_atom(name),
				name) {
				c.report_cannot_find_name(node, name)
			}
			return c.store.error_type
		}
		sym := c.env.get_symbol_compact(sym_id)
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
			patom := c.intern_atom(pname)
			can_diag := c.flow_depth == 0 && !c.is_part_worker && !c.suppress_errors
			if can_diag && (c.store.flags(obj_ty) & tf_union) != 0 {
				if c.check_union_or_intersection_prop_access_diag(obj_ty, patom, pname,
					pv.name, true) {
					return c.store.error_type
				}
			}
			if prop := c.get_property_of_type(obj_ty, patom) {
				if can_diag {
					if (c.store.flags(obj_ty) & tf_intersection) != 0 {
						if c.check_intersection_conflicting_private_prop(obj_ty, patom,
							pname, pv.name) {
							return c.store.error_type
						}
						_ = c.check_union_or_intersection_prop_access_diag(obj_ty, patom,
							pname, pv.name, true)
					} else if prop.is_private() || prop.is_protected()
						|| c.is_accessor_prop_decl(prop) {
						c.check_single_prop_accessibility(obj_ty, prop, patom, pv.name,
							pname, true)
					}
				}
				is_synth_ctor_proto := pname == 'prototype' && prop.is_static()
					&& prop.decl_file() == mem.nil_file_id
					&& c.store.prop_decl_node(prop) == mem.nil_node_id
				is_ro_prop := !is_synth_ctor_proto
					&& (prop.is_readonly() || c.is_readonly_get_accessor_prop(prop))
				if is_ro_prop && !c.is_readonly_assignment_allowed(node, pv.expression) {
					c.error_at_node(pv.name, 2540, pname)
				}
				wt := c.store.prop_write_type(prop)
				if prop.is_optional() && c.strict_null_checks() && !c.exact_optional_property_types() {
					return c.get_optional_type(wt, true)
				}
				return wt
			}
		}
		return c.get_type_of_property_on_type(obj_ty, pname, pv.name, true)
	}
	if k == .element_access_expression {
		ev := c.sf.tree.as_element_access_expr(node)
		obj_ty := c.check_expression(ev.expression)
		arg_ty := c.check_expression(ev.argument_expression)
		mut base_ty := obj_ty
		if c.strict_null_checks() && (c.store.flags(obj_ty) & (tf_null | tf_undefined | tf_union)) != 0 {
			non_null := c.get_non_nullable_type(obj_ty)
			if non_null != obj_ty {
				c.report_nullable_property_access(ev.expression, obj_ty)
				if (c.store.flags(non_null) & tf_never) != 0 {
					return c.store.error_type
				}
				base_ty = non_null
			}
		}
		if (c.store.flags(base_ty) & tf_any) != 0 {
			return c.store.any_type
		}
		res := c.resolve_concrete_indexed_access(base_ty, arg_ty, acc_writing)
		if res == c.store.any_type && c.no_implicit_any() && c.can_emit_diag() {
			c.check_element_access_indexability(node, ev.argument_expression, base_ty,
				arg_ty)
		}
		return res
	}
	return c.check_expression(node)
}

@[noinline]
fn (c &Checker) is_readonly_get_accessor_prop(prop PropertyInfo) bool {
	if prop.decl_file() == mem.nil_file_id {
		return false
	}
	prop_dn := c.store.prop_decl_node(prop)
	if prop_dn == mem.nil_node_id {
		return false
	}
	psf := c.env.source_file(prop.decl_file())
	if isnil(psf) || psf.kind(prop_dn) != .get_accessor {
		return false
	}
	cls := psf.tree.parent(prop_dn)
	if cls == mem.nil_node_id
		|| psf.kind(cls) !in [.class_declaration, .class_expression, .object_literal_expression] {
		return false
	}
	is_st := binder.is_static(psf, prop_dn)
	pname := c.atom_text(prop.name_atom)
	members := if psf.kind(cls) == .object_literal_expression {
		psf.tree.list_slice(psf.tree.properties_of(cls))
	} else {
		psf.tree.list_slice(psf.tree.members_of(cls))
	}
	for m in members {
		if psf.kind(m) == .set_accessor && binder.is_static(psf, m) == is_st {
			mn := psf.tree.name_of(m)
			if mn != mem.nil_node_id && psf.tree.text_of(mn) == pname {
				return false
			}
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) assign_destructuring_array_elem(el mem.NodeId, val_ty mem.TypeId) {
	if el == mem.nil_node_id || c.sf.kind(el) == .omitted_expression {
		return
	}
	unw := binder.skip_parentheses(c.sf, el)
	ek := c.sf.kind(unw)
	if ek == .binary_expression {
		op := c.sf.kind(c.sf.tree.get_node_field_row(unw, &ast.slot_operator_token))
		if op == .equals_token {
			bv := c.sf.tree.as_binary_expr(unw)
			def_ty := c.check_expression_with_contextual_type(bv.right, val_ty)
			comb_ty := if (c.store.flags(val_ty) & tf_undefined) != 0 {
				nn := c.remove_undefined_from_type(val_ty)
				if nn == mem.nil_type_id || (c.store.flags(nn) & tf_never) != 0 {
					def_ty
				} else {
					c.get_union_type_2(nn, def_ty)
				}
			} else {
				val_ty
			}
			c.assign_destructuring_array_elem(bv.left, comb_ty)
			return
		}
	}
	if ek == .array_literal_expression {
		c.check_array_destructuring_assignment_slow(unw, unw, val_ty)
		return
	}
	if ek == .object_literal_expression {
		c.check_object_destructuring_assignment_slow(unw, val_ty)
		return
	}
	lhs_ty := c.check_assignment_target(unw)
	c.check_type_assignable_to(val_ty, lhs_ty, unw)
}

@[noinline]
fn (mut c Checker) check_array_destructuring_assignment_slow(lhs_arr mem.NodeId, rhs_err_node mem.NodeId, rhs_ty mem.TypeId) {
	el_nodes := c.sf.tree.list_slice(c.sf.tree.elements_of(lhs_arr))
	rf := c.store.flags(rhs_ty)
	if (rf & tf_any) != 0 {
		for el in el_nodes {
			c.assign_destructuring_array_elem(el, c.store.any_type)
		}
		return
	}
	if c.store.kind(rhs_ty) == .tuple {
		t_elems := c.store.tuple_elem_slice(c.store.get(rhs_ty).scalar0, c.store.get(rhs_ty).scalar1)
		mut has_rest := false
		mut rest_elem_ty := c.store.never_type
		for te in t_elems {
			if te.is_rest || te.flags == elem_variadic {
				has_rest = true
				rest_elem_ty = if te.flags == elem_variadic {
					te.element_type
				} else {
					c.get_element_type_of_array_type(te.element_type)
				}
				break
			}
		}
		for i, el in el_nodes {
			ek := c.sf.kind(el)
			if ek == .omitted_expression {
				continue
			}
			if ek == .spread_element {
				sp_tgt := c.sf.tree.expression_of(el)
				mut slice_elems := []TupleElementInfo{}
				for ti := i; ti < t_elems.len; ti++ {
					slice_elems << t_elems[ti]
				}
				rest_ty := if slice_elems.len == 0 {
					c.create_array_type(c.store.never_type, false)
				} else if slice_elems.len == 1
					&& (slice_elems[0].is_rest || slice_elems[0].flags == elem_variadic) {
					if slice_elems[0].flags == elem_variadic {
						c.create_array_type(slice_elems[0].element_type, false)
					} else {
						slice_elems[0].element_type
					}
				} else {
					c.store.create_tuple_type(slice_elems, false, mem.nil_type_id)
				}
				unsafe {
					slice_elems.free()
				}
				c.assign_destructuring_array_elem(sp_tgt, rest_ty)
				continue
			}
			mut el_ty := c.store.undefined_type
			if i < t_elems.len && !t_elems[i].is_rest && t_elems[i].flags != elem_variadic {
				el_ty = t_elems[i].element_type
				if t_elems[i].flags == elem_optional && c.strict_null_checks() {
					el_ty = c.get_optional_type(el_ty, true)
				}
			} else if has_rest {
				el_ty = rest_elem_ty
			} else {
				if c.can_emit_diag() {
					c.error_at_node(el, 2493, c.type_to_string(rhs_ty), t_elems.len.str(),
						i.str())
				}
			}
			c.assign_destructuring_array_elem(el, el_ty)
		}
		return
	}
	iter_ty, ok := c.try_get_iterated_type_in_array(rhs_ty, 0)
	if !ok && c.can_emit_diag() {
		c.error_at_node(rhs_err_node, 2488, c.type_to_string(rhs_ty))
	}
	eff_iter_ty := if ok { iter_ty } else { c.store.any_type }
	for el in el_nodes {
		ek := c.sf.kind(el)
		if ek == .omitted_expression {
			continue
		}
		if ek == .spread_element {
			sp_tgt := c.sf.tree.expression_of(el)
			c.assign_destructuring_array_elem(sp_tgt, c.create_array_type(eff_iter_ty, false))
			continue
		}
		c.assign_destructuring_array_elem(el, eff_iter_ty)
	}
}

fn (c &Checker) is_readonly_assignment_allowed(assign_node mem.NodeId, target_expr mem.NodeId) bool {
	if c.sf.kind(binder.skip_parentheses(c.sf, target_expr)) != .this_keyword {
		return false
	}
	mut cur := c.sf.tree.parent(assign_node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .constructor {
			return true
		}
		if ast.is_function_like_kind(k) || k == .class_declaration || k == .class_expression
			|| k == .source_file {
			return false
		}
		cur = c.sf.tree.parent(cur)
	}
	return false
}

fn (mut c Checker) is_evolving_variable_ident(lhs mem.NodeId) bool {
	node := binder.skip_parentheses(c.sf, lhs)
	if node == mem.nil_node_id || c.sf.kind(node) != .identifier {
		return false
	}
	sym_id := c.get_resolved_symbol(node)
	if sym_id == nil_global_symbol_id {
		return false
	}
	sym := c.env.get_symbol_compact(sym_id)
	if sym.value_file != c.sf.file_id || sym.value_decl == mem.nil_node_id {
		return false
	}
	decl := sym.value_decl
	if c.sf.kind(decl) != .variable_declaration {
		return false
	}
	if (binder.get_combined_node_flags(c.sf, decl) & ast.nf_const) != 0 {
		return false
	}
	if c.sf.tree.type_of(decl) != mem.nil_node_id {
		return false
	}
	init := c.sf.tree.initializer_of(decl)
	if init == mem.nil_node_id {
		return true
	}
	unw := binder.skip_parentheses(c.sf, init)
	ik := c.sf.kind(unw)
	if ik == .null_keyword || ik == .void_expression {
		return true
	}
	if ik == .identifier && c.sf.tree.identifier_text(unw) == 'undefined' {
		return true
	}
	if ik == .array_literal_expression
		&& c.sf.tree.list_len(c.sf.tree.elements_of(unw)) == 0 {
		return true
	}
	return false
}

@[noinline]
fn (mut c Checker) check_conditional_expression(node mem.NodeId, contextual mem.TypeId) mem.TypeId {
	cond := c.sf.tree.get_node_field_row(node, &ast.slot_condition)
	wt := c.sf.tree.get_node_field_row(node, &ast.slot_when_true)
	wf := c.sf.tree.get_node_field_row(node, &ast.slot_when_false)
	c.check_truthiness_of_condition(cond)
	c.check_expression(cond)
	t1 := c.check_expression_with_contextual_type(wt, contextual)
	t2 := c.check_expression_with_contextual_type(wf, contextual)
	if t1 != t2 && contextual == mem.nil_type_id {
		if c.is_empty_object_type(t2) && !c.is_empty_object_type(t1)
			&& (c.store.flags(t1) & (tf_object | tf_intersection)) != 0
			&& c.is_type_assignable_to(t2, t1) {
			return t1
		}
		if c.is_empty_object_type(t1) && !c.is_empty_object_type(t2)
			&& (c.store.flags(t2) & (tf_object | tf_intersection)) != 0
			&& c.is_type_assignable_to(t1, t2) {
			return t2
		}
		f1 := c.store.flags(t1)
		f2 := c.store.flags(t2)
		if (f1 & (tf_object | tf_intersection | tf_union)) != 0
			&& (f2 & (tf_object | tf_intersection | tf_union)) != 0 {
			if c.is_array_type(t1) && !c.is_readonly_array_type(t1)
				&& (c.store.flags(c.get_element_type_of_array_type(t1)) & tf_any) != 0
				&& (c.is_array_type(t2) || c.store.kind(t2) == .tuple) {
				return t1
			}
			if c.is_array_type(t2) && !c.is_readonly_array_type(t2)
				&& (c.store.flags(c.get_element_type_of_array_type(t2)) & tf_any) != 0
				&& (c.is_array_type(t1) || c.store.kind(t1) == .tuple) {
				return t2
			}
			if !c.is_empty_object_type(t2) && c.is_type_subtype_of(t1, t2)
				&& !c.is_type_subtype_of(t2, t1)
				&& c.fresh_props_covered_by_target(t1, t2) {
				return t2
			}
			if !c.is_empty_object_type(t1) && c.is_type_subtype_of(t2, t1)
				&& !c.is_type_subtype_of(t1, t2)
				&& c.fresh_props_covered_by_target(t2, t1) {
				return t1
			}
		}
	}
	return c.get_union_type_2(t1, t2)
}

fn (mut c Checker) fresh_props_covered_by_target(src mem.TypeId, tgt mem.TypeId) bool {
	sd := c.store.get(src)
	if (sd.flags & tf_object) == 0 || (sd.object_flags & of_fresh_literal) == 0 {
		return true
	}
	rm := c.resolve_structured_type_members(src)
	if rm.props_len == 0 {
		return true
	}
	mut eff_tgt := tgt
	if (c.store.flags(tgt) & tf_union) != 0 {
		td := c.store.get(tgt)
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			if (c.store.flags(m) & (tf_undefined | tf_null | tf_void | tf_never)) != 0 {
				continue
			}
			if c.is_type_subtype_of(src, m) {
				eff_tgt = m
				break
			}
		}
	}
	for pi in 0 .. rm.props_len {
		p := c.store.prop_at(rm.props_start + pi)
		if c.get_property_of_type(eff_tgt, p.name_atom) == none {
			return false
		}
	}
	return true
}

const pred_sem_always = u8(1)
const pred_sem_never = u8(2)
const pred_sem_sometimes = u8(3)

fn (mut c Checker) skip_outer_syntax_expr(node_in mem.NodeId) mem.NodeId {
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
	return cur
}

fn (mut c Checker) is_global_undefined_ident(node mem.NodeId) bool {
	if node == mem.nil_node_id || c.sf.kind(node) != .identifier {
		return false
	}
	if c.sf.tree.identifier_text(node) != 'undefined' {
		return false
	}
	sym := c.get_resolved_symbol(node)
	return sym == nil_global_symbol_id
		|| sym == c.env.lookup_global_atom(c.intern_atom('undefined'))
}

fn (mut c Checker) get_syntactic_truthy_semantics(node_in mem.NodeId) u8 {
	node := c.skip_outer_syntax_expr(node_in)
	if node == mem.nil_node_id {
		return pred_sem_sometimes
	}
	match c.sf.kind(node) {
		.numeric_literal {
			txt := c.sf.tree.literal_text(node)
			if txt == '0' || txt == '1' {
				return pred_sem_sometimes
			}
			return pred_sem_always
		}
		.array_literal_expression, .arrow_function, .big_int_literal, .class_expression,
		.function_expression, .jsx_element, .jsx_self_closing_element,
		.object_literal_expression, .regular_expression_literal {
			return pred_sem_always
		}
		.void_expression, .null_keyword {
			return pred_sem_never
		}
		.string_literal, .no_substitution_template_literal {
			if c.sf.tree.literal_text(node) != '' {
				return pred_sem_always
			}
			return pred_sem_never
		}
		.conditional_expression {
			wt := c.sf.tree.get_node_field_row(node, &ast.slot_when_true)
			wf := c.sf.tree.get_node_field_row(node, &ast.slot_when_false)
			return c.get_syntactic_truthy_semantics(wt) | c.get_syntactic_truthy_semantics(wf)
		}
		.identifier {
			if c.is_global_undefined_ident(node) {
				return pred_sem_never
			}
		}
		else {}
	}
	return pred_sem_sometimes
}

fn (mut c Checker) get_syntactic_nullishness_semantics(node_in mem.NodeId) u8 {
	node := c.skip_outer_syntax_expr(node_in)
	if node == mem.nil_node_id {
		return pred_sem_sometimes
	}
	match c.sf.kind(node) {
		.await_expression, .call_expression, .tagged_template_expression,
		.element_access_expression, .meta_property, .new_expression,
		.property_access_expression, .yield_expression, .this_keyword {
			return pred_sem_sometimes
		}
		.binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
			if op in [.bar_bar_token, .bar_bar_equals_token, .ampersand_ampersand_token,
				.ampersand_ampersand_equals_token] {
				return pred_sem_sometimes
			}
			if op == .comma_token || op == .equals_token {
				return c.get_syntactic_nullishness_semantics(c.sf.tree.get_node_field_row(node,
					&ast.slot_right))
			}
			if op == .question_question_token || op == .question_question_equals_token {
				lsem := c.get_syntactic_nullishness_semantics(c.sf.tree.get_node_field_row(node,
					&ast.slot_left))
				mut res := lsem & pred_sem_never
				if (lsem & pred_sem_always) != 0 {
					res |= c.get_syntactic_nullishness_semantics(c.sf.tree.get_node_field_row(node,
						&ast.slot_right))
				}
				return res
			}
			return pred_sem_never
		}
		.conditional_expression {
			wt := c.sf.tree.get_node_field_row(node, &ast.slot_when_true)
			wf := c.sf.tree.get_node_field_row(node, &ast.slot_when_false)
			return c.get_syntactic_nullishness_semantics(wt) | c.get_syntactic_nullishness_semantics(wf)
		}
		.null_keyword {
			return pred_sem_always
		}
		.identifier {
			if c.is_global_undefined_ident(node) {
				return pred_sem_always
			}
			return pred_sem_sometimes
		}
		else {}
	}
	return pred_sem_never
}

@[noinline]
fn (mut c Checker) check_nullish_coalesce_operand_left(left mem.NodeId) {
	left_target := c.skip_outer_syntax_expr(left)
	if left_target == mem.nil_node_id {
		return
	}
	sem := c.get_syntactic_nullishness_semantics(left_target)
	if sem != pred_sem_sometimes {
		if sem == pred_sem_always {
			c.error_at_node(left_target, 2871)
		} else {
			c.error_at_node(left_target, 2869)
		}
	}
}

fn (c &Checker) is_side_effect_free_expr(node_in mem.NodeId) bool {
	node := binder.skip_parentheses(c.sf, node_in)
	if node == mem.nil_node_id {
		return false
	}
	match c.sf.kind(node) {
		.identifier, .string_literal, .regular_expression_literal,
		.tagged_template_expression, .template_expression, .no_substitution_template_literal,
		.numeric_literal, .big_int_literal, .true_keyword, .false_keyword, .null_keyword,
		.undefined_keyword, .function_expression, .class_expression, .arrow_function,
		.array_literal_expression, .object_literal_expression, .type_of_expression,
		.non_null_expression, .jsx_self_closing_element, .jsx_element {
			return true
		}
		.conditional_expression {
			wt := c.sf.tree.get_node_field_row(node, &ast.slot_when_true)
			wf := c.sf.tree.get_node_field_row(node, &ast.slot_when_false)
			return c.is_side_effect_free_expr(wt) && c.is_side_effect_free_expr(wf)
		}
		.binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
			if ast.is_assignment_operator_kind(op) {
				return false
			}
			l := c.sf.tree.get_node_field_row(node, &ast.slot_left)
			r := c.sf.tree.get_node_field_row(node, &ast.slot_right)
			return c.is_side_effect_free_expr(l) && c.is_side_effect_free_expr(r)
		}
		.prefix_unary_expression {
			op := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(node, &ast.slot_operator))) }
			if op in [.exclamation_token, .plus_token, .minus_token, .tilde_token] {
				return true
			}
		}
		else {}
	}
	return false
}

fn (c &Checker) is_indirect_call_comma(node mem.NodeId) bool {
	p := c.sf.tree.parent(node)
	if p == mem.nil_node_id || c.sf.kind(p) != .parenthesized_expression {
		return false
	}
	left := c.sf.tree.get_node_field_row(node, &ast.slot_left)
	if left == mem.nil_node_id || c.sf.kind(left) != .numeric_literal
		|| c.sf.tree.literal_text(left) != '0' {
		return false
	}
	gp := c.sf.tree.parent(p)
	if gp == mem.nil_node_id {
		return false
	}
	gk := c.sf.kind(gp)
	is_call := (gk == .call_expression && c.sf.tree.expression_of(gp) == p)
		|| (gk == .tagged_template_expression
			&& c.sf.tree.get_node_field_row(gp, &ast.slot_tag) == p)
	if !is_call {
		return false
	}
	right := c.sf.tree.get_node_field_row(node, &ast.slot_right)
	rk := c.sf.kind(right)
	return rk == .property_access_expression || rk == .element_access_expression
		|| (rk == .identifier && c.sf.tree.identifier_text(right) == 'eval')
}

@[noinline]
fn (mut c Checker) check_truthiness_of_condition(node_in mem.NodeId) {
	if node_in == mem.nil_node_id || c.flow_depth != 0 || c.is_part_worker
		|| c.suppress_errors {
		return
	}
	sem := c.get_syntactic_truthy_semantics(node_in)
	if sem != pred_sem_sometimes && c.can_emit_diag() {
		if sem == pred_sem_always {
			c.error_at_node(node_in, 2872)
		} else {
			c.error_at_node(node_in, 2873)
		}
	}
}

@[noinline]
fn (mut c Checker) combine_contextual_call_sigs_for_fn(csigs []mem.SignatureId, param_cnt int) (bool, []SignatureParam, bool, mem.TypeId) {
	mut all_non_gen := true
	mut match_sigs := []mem.SignatureId{cap: csigs.len}
	for sid in csigs {
		sd := c.store.get_sig(sid)
		if sd.type_params_len > 0 {
			all_non_gen = false
			break
		}
		if param_cnt <= int(sd.params_len) || (sd.flags & sig_has_rest_parameter) != 0 {
			match_sigs << sid
		}
	}
	if !(all_non_gen && match_sigs.len > 1) {
		unsafe {
			match_sigs.free()
		}
		return false, empty_view[SignatureParam](), false, mem.nil_type_id
	}
	if !c.no_implicit_any() {
		unsafe {
			match_sigs.free()
		}
		return true, empty_view[SignatureParam](), false, mem.nil_type_id
	}
	mut max_plen := 0
	mut any_rest := false
	for sid in match_sigs {
		sd := c.store.get_sig(sid)
		if int(sd.params_len) > max_plen {
			max_plen = int(sd.params_len)
		}
		if (sd.flags & sig_has_rest_parameter) != 0 {
			any_rest = true
		}
	}
	mut comb_params := []SignatureParam{cap: max_plen}
	for pi in 0 .. max_plen {
		mut ptypes := []mem.TypeId{cap: match_sigs.len}
		mut pname := mem.empty_atom_id
		mut all_opt := true
		is_rest_p := any_rest && pi == max_plen - 1
		for sid in match_sigs {
			sd := c.store.get_sig(sid)
			if pi < int(sd.params_len) {
				sp := c.store.sig_param_at(sd.params_start + u32(pi))
				if pname == mem.empty_atom_id {
					pname = sp.name_atom
				}
				if !sp.is_optional {
					all_opt = false
				}
				pt := c.get_sig_param_type_raw(sid, u32(pi))
				if pt != mem.nil_type_id {
					ptypes << pt
				}
			} else if (sd.flags & sig_has_rest_parameter) != 0 && sd.params_len > 0 {
				last_p := c.get_sig_param_type_raw(sid, sd.params_len - 1)
				elem_t := c.unwrap_rest_param_element_type(last_p, pi - (int(sd.params_len) - 1))
				if elem_t != mem.nil_type_id {
					ptypes << elem_t
				}
			}
		}
		pty := if ptypes.len > 0 { c.get_union_type(ptypes) } else { c.store.any_type }
		unsafe {
			ptypes.free()
		}
		comb_params << SignatureParam{
			name_atom:   pname
			param_type:  pty
			is_optional: all_opt
			is_rest:     is_rest_p
		}
	}
	mut rtypes := []mem.TypeId{cap: match_sigs.len}
	for sid in match_sigs {
		rt := c.unwrap_noinfer_type(c.get_sig_ret_type(sid))
		if rt != mem.nil_type_id {
			rtypes << rt
		}
	}
	ctx_ret := if rtypes.len > 0 { c.get_union_type(rtypes) } else { mem.nil_type_id }
	unsafe {
		rtypes.free()
		match_sigs.free()
	}
	if comb_params.len > 0 {
		return true, comb_params, true, ctx_ret
	}
	unsafe {
		comb_params.free()
	}
	return true, empty_view[SignatureParam](), false, ctx_ret
}

@[noinline]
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
				mut s_ret := c.get_widened_type(c.check_expression(cur))
				for ci := chain.len - 1; ci >= 0; ci-- {
					an := chain[ci]
					is_async := binder.is_async_function(c.sf, an)
					eff_ret := if is_async {
						c.wrap_in_promise_type(c.unwrap_awaited_type(s_ret))
					} else {
						s_ret
					}
					mat_outer := c.materialize_signature(outer_sigs[ci])
					mut sd := *c.store.get_sig(mat_outer)
					sd.resolved_ret_type = eff_ret
					final_sig := c.store.alloc_signature(sd)
					fty := c.create_function_type_from_sig(final_sig)
					s_ret = fty
				}
				unsafe {
					outer_sigs.free()
					chain.free()
				}
				return s_ret
			}
			unsafe {
				chain.free()
			}
		}
	}

	tp_list := c.sf.tree.type_parameters_of(node)
	params_list := c.sf.tree.parameters_of(node)
	ret_node := c.sf.tree.type_of(node)
	body := c.sf.tree.body_of(node)

	c.check_type_parameters(tp_list)

	// Extract contextual signature for untyped callback parameters
	mut ctx_params := empty_view[SignatureParam]()
	mut has_ctx_params := false
	mut ctx_ret := mem.nil_type_id
	if contextual != mem.nil_type_id {
		nn_ctx := c.get_non_nullable_type(contextual)
		mut csigs := c.get_call_signatures_of_type(nn_ctx)
		mut free_csigs := false
		if csigs.len == 0 && (c.store.flags(nn_ctx) & tf_union) != 0 {
			for m in c.get_union_members(nn_ctx) {
				ms := c.get_call_signatures_of_type(m)
				if ms.len > 0 {
					csigs = ms.clone()
					unsafe {
						ms.free()
					}
					free_csigs = true
					break
				}
			}
		}
		if csigs.len > 0 {
			param_cnt := c.sf.tree.list_len(params_list)
			mut comb_ok := false
			if csigs.len > 1 {
				c_ok, c_params, c_has_p, c_ret := c.combine_contextual_call_sigs_for_fn(csigs,
					param_cnt)
				if c_ok {
					comb_ok = true
					ctx_params = unsafe { c_params }
					has_ctx_params = c_has_p
					ctx_ret = c_ret
				}
			}
			if !comb_ok {
				mut eff_csig_id := csigs[0]
				raw_csig := c.store.get_sig(eff_csig_id)
				if raw_csig.type_params_len > 0 {
					impl_tps := c.get_type_parameters_of_declaration(node)
					if impl_tps.len == int(raw_csig.type_params_len) {
						ctx_tps := c.store.type_list_slice(raw_csig.type_params_start,
							raw_csig.type_params_len)
						eff_csig_id = c.instantiate_signature(eff_csig_id, c.store.create_type_mapper(ctx_tps,
							impl_tps))
					}
				}
				mat_csig_id := c.materialize_signature(eff_csig_id)
				csig := c.store.get_sig(mat_csig_id)
				if csig.params_len > 0 {
					ctx_params = c.store.sig_param_slice(csig.params_start, csig.params_len)
					has_ctx_params = true
				}
				ctx_ret = c.unwrap_noinfer_type(csig.resolved_ret_type)
			}
		}
		if free_csigs {
			unsafe {
				csigs.free()
			}
		}
	}

	// Assign contextual parameter types to untyped parameter symbols
	param_nodes := c.sf.tree.list_slice(params_list)
	mut has_default_ctx_param := false
	if has_ctx_params {
		for i, pn in param_nodes {
			pv := c.sf.tree.as_parameter_decl(pn)
			if pv.type_node == mem.nil_node_id {
				is_rest_p := pv.dot_dot_dot_token != mem.nil_node_id
				cp_ty := if is_rest_p {
					c.get_contextual_rest_param_type_from_slice(ctx_params, i)
				} else {
					c.get_contextual_param_type_from_slice(ctx_params, i)
				}
				if cp_ty != mem.nil_type_id {
					if binder.is_binding_pattern(c.sf, pv.name) {
						c.check_binding_pattern(pv.name, c.strip_optional_param_default_undef(pv,
							cp_ty))
					} else {
						if pv.initializer != mem.nil_node_id
							&& pv.question_token == mem.nil_node_id {
							has_default_ctx_param = true
						}
						c.set_resolved_type_for_decl(pv.name, cp_ty)
					}
				}
			}
		}
	}
	c.check_parameters(params_list)
	if _unlikely_(has_default_ctx_param && c.strict_null_checks()) {
		for i, pn in param_nodes {
			pv := c.sf.tree.as_parameter_decl(pn)
			if pv.type_node == mem.nil_node_id && pv.initializer != mem.nil_node_id
				&& pv.question_token == mem.nil_node_id
				&& !binder.is_binding_pattern(c.sf, pv.name) {
				cp_ty := if pv.dot_dot_dot_token != mem.nil_node_id {
					c.get_contextual_rest_param_type_from_slice(ctx_params, i)
				} else {
					c.get_contextual_param_type_from_slice(ctx_params, i)
				}
				if cp_ty != mem.nil_type_id {
					c.set_resolved_type_for_decl(pv.name, c.strip_optional_param_default_undef(pv,
						cp_ty))
				}
			}
		}
	}

	is_unannotated := ret_node == mem.nil_node_id && body != mem.nil_node_id
	if is_unannotated && c.sf.kind(body) == .block {
		c.active_fn_expr_nodes << node_key(c.sf.file_id, node)
		prev_fn := c.active_collect_fn
		prev_rets_len := c.collected_rets.len
		prev_yields_len := c.collected_yields.len
		c.active_collect_fn = node
		c.check_function_body(node, body, ret_node)
		// Preserving un-widened return literals without re-checking `body` belongs
		// in `check_return_statement` (`src/checker/checker.v:4502`).
		final_ret := c.finalize_inferred_block_return_type(node, c.collected_yields[prev_yields_len..],
			c.collected_rets[prev_rets_len..])
		c.active_collect_fn = prev_fn
		unsafe {
			c.collected_rets.len = prev_rets_len
			c.collected_yields.len = prev_yields_len
		}
		sig := c.get_signature_from_declaration_worker(node, ctx_params, final_ret, true)
		if has_ctx_params {
			unsafe {
				ctx_params.free()
			}
		}
		if c.active_fn_expr_nodes.len > 0 {
			c.active_fn_expr_nodes.pop()
		}
		return c.create_function_type_from_sig(sig)
	}
	if is_unannotated {
		c.active_fn_expr_nodes << node_key(c.sf.file_id, node)
	}
	sig := c.get_signature_from_declaration_with_ctx(node, ctx_params, ctx_ret)
	if has_ctx_params {
		unsafe {
			ctx_params.free()
		}
	}
	if is_unannotated && c.active_fn_expr_nodes.len > 0 {
		c.active_fn_expr_nodes.pop()
	}
	if body != mem.nil_node_id {
		if is_unannotated && c.sf.kind(body) != .block {
			// infer_return_type_from_body already checked concise arrow expression `body`
			eff_ctx := if ctx_ret != mem.nil_type_id && binder.is_async_function(c.sf, node) {
				c.unwrap_awaited_type(ctx_ret)
			} else {
				ctx_ret
			}
			if eff_ctx != mem.nil_type_id && (c.store.flags(eff_ctx) & tf_void) == 0 {
				mut expr_ty := c.get_sig_ret_type(sig)
				if binder.is_async_function(c.sf, node) {
					expr_ty = c.unwrap_awaited_type(expr_ty)
				}
				c.check_type_assignable_to(expr_ty, eff_ctx, body)
			}
		} else if c.deferred_check_active && c.flow_depth == 0
			&& !c.suppress_errors && c.file_idx == c.checking_file_idx
			&& c.active_collect_fn != node && c.part_end_pos < 0
			&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
			&& c.resolving_type_nodes.count() == 0 && c.in_progress_props.len == 0
			&& (c.sf.end(body) - c.sf.pos(body)) >= 512
			&& !c.has_unannotated_param(node) {
			c.deferred_check_items << DeferredCheckItem{
				node:     node
				body:     body
				ret_node: ret_node
				ctx_ty:   c.contextual_type_stack.get_or_default(u64(node), mem.nil_type_id)
				kind:     0
			}
		} else {
			c.check_function_body(node, body, ret_node)
		}
	}
	return c.create_function_type_from_sig(sig)
}

fn (mut c Checker) get_signature_header_without_return(decl mem.NodeId) mem.SignatureId {
	tp_list := c.get_type_parameters_of_declaration(decl)
	ts, tl := c.store.alloc_type_list(tp_list)
	params := c.sf.tree.list_slice(c.sf.tree.parameters_of(decl))
	mut s_params := [8]SignatureParam{}
	mut s_n := 0
	mut h_params := if params.len > 8 {
		[]SignatureParam{cap: params.len}
	} else {
		empty_view[SignatureParam]()
	}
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
			init_ty := c.get_widened_mutable_type(c.check_expression(pv.initializer))
			if binder.is_binding_pattern(c.sf, pv.name) {
				c.merge_binding_pattern_defaults_into_type(pv.name, init_ty)
			} else {
				init_ty
			}
		} else {
			c.store.any_type
		}
		sp := SignatureParam{
			name_atom:   c.intern_atom(pname)
			symbol:      c.get_resolved_symbol(pv.name)
			param_type:  p_ty
			is_optional: is_opt
			is_rest:     is_rest
			has_init:    pv.initializer != mem.nil_node_id
		}
		if params.len <= 8 {
			s_params[s_n] = sp
			s_n++
		} else {
			h_params << sp
		}
	}
	sig_params := if params.len <= 8 {
		ptr_view(unsafe { &s_params[0] }, s_n)
	} else {
		h_params
	}
	ps, pl := c.store.sig_params.alloc_slice(sig_params)
	min_args = c.compute_min_arg_count(sig_params)
	if params.len > 8 {
		unsafe {
			h_params.free()
		}
	}
	mut sflags := sig_none
	if has_rest {
		sflags |= sig_has_rest_parameter
	}
	dk_sig := c.sf.kind(decl)
	if dk_sig == .method_signature || dk_sig == .method_declaration {
		sflags |= sig_is_method
	}
	return c.store.alloc_signature(SignatureData{
		flags:             sflags
		kind:              .call
		min_arg_count:     min_args
		file_id:           c.sf.file_id
		decl_node:         decl
		type_params_start: ts
		type_params_len:   u16(tl)
		params_start:      ps
		params_len:        pl
		resolved_ret_type: c.store.any_type
	})
}

// ============================================================================
// Structured Type Member Resolution & Signature Building
// ============================================================================

fn push_resolving_tr_prop_slot(mut c Checker, ty mem.TypeId, props &PropertyInfo, p_len int) bool {
	if p_len <= 0 || c.resolving_tr_props_len >= 8 {
		return false
	}
	unsafe {
		c.resolving_tr_props[c.resolving_tr_props_len] = ResolvingTrPropSlot{
			ty:    ty
			props: props
			len:   p_len
		}
	}
	c.resolving_tr_props_len++
	return true
}

@[noinline]
fn (mut c Checker) instantiate_sig_expr_noinline(sig_id mem.SignatureId, mapper MapperId) mem.SignatureId {
	if sig_id == mem.nil_signature_id || mapper == nil_mapper_id {
		return sig_id
	}
	sig0 := c.store.get_sig(sig_id)
	if sig0.is_no_free_tv()
		|| ((c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 && sig0.type_params_len == 0) {
		return sig_id
	}
	return c.instantiate_signature(sig_id, mapper)
}

@[noinline]
fn (mut c Checker) resolve_in_progress_ctor_cycle_members_slow(ty mem.TypeId) &ResolvedMembers {
	in_ctors := c.in_progress_ctors[ty] or { empty_view[mem.SignatureId]() }
	in_p := if c.in_progress_props.len > 0 {
		c.in_progress_props[ty] or { empty_view[PropertyInfo]() }
	} else {
		empty_view[PropertyInfo]()
	}
	return c.store.alloc_temp_members_for_cycle_full(in_p, empty_view[mem.SignatureId](),
		in_ctors, empty_view[IndexInfo]())
}

@[noinline]
fn (mut c Checker) resolve_structured_type_members_slow(ty mem.TypeId) &ResolvedMembers {
	d := c.store.get(ty)
	max_member_depth := if d.kind == .interface || d.kind == .intersection { 256 } else { 32 }
	if c.resolving_members.count() >= max_member_depth {
		c.def_cycle_seq++
		c.rules.note_cycle()
		c.rules.note_limit()
		return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
	}
	match d.kind {
		.type_reference {
			return c.resolve_tr_members_slow(ty, d)
		}
		.interface {
			return c.resolve_interface_members_entry_slow(ty, d)
		}
		.tuple {
			return c.resolve_tuple_members_slow(ty, d)
		}
		.mapped {
			return c.resolve_mapped_members_slow(ty, d)
		}
		.intersection {
			return c.resolve_intersection_members_slow(ty, d)
		}
		.union {
			return c.resolve_union_members_slow(ty, d)
		}
		.conditional {
			return c.resolve_conditional_members_slow(ty, d)
		}
		.object {
			return c.resolve_object_members_slow(ty, d)
		}
		else {
			return c.store.publish_members(ty, empty_view[PropertyInfo](), empty_view[mem.SignatureId](),
				empty_view[mem.SignatureId](), empty_view[IndexInfo]())
		}
	}
}

pub fn (mut c Checker) resolve_structured_type_members(ty_in mem.TypeId) &ResolvedMembers {
	ty := c.unwrap_noinfer_type(ty_in)
	if existing := c.store.get_members(ty) {
		return existing
	}
	if c.in_progress_ctors.len > 0 && ty in c.in_progress_ctors {
		return c.resolve_in_progress_ctor_cycle_members_slow(ty)
	}
	return c.resolve_structured_type_members_slow(ty)
}

@[noinline]
fn (mut c Checker) resolve_tr_cycle_fallback_slow(_ty mem.TypeId, target mem.TypeId, args []mem.TypeId, self_cycle bool) &ResolvedMembers {
	c.def_cycle_seq++
	c.rules.note_cycle()
	if c.in_progress_props.len > 0 && c.resolving_members.count() <= 8 {
		if in_prog := c.in_progress_props[target] {
			if in_prog.len <= 512 {
				tp_list := c.get_type_parameters_of_type(target)
				if self_cycle {
					mut same_tps := tp_list.len == args.len
					if same_tps {
						for i in 0 .. tp_list.len {
							if tp_list[i] != args[i] {
								same_tps = false
								break
							}
						}
					}
					if same_tps {
						return c.store.alloc_temp_members_for_cycle(in_prog)
					}
				} else {
					if tp_list.len > 0 && args.len > 0 {
						eff_args := c.pad_type_arguments_with_defaults(tp_list, args)
						mapper := c.store.create_type_mapper(tp_list, eff_args)
						mut inst_props := []PropertyInfo{cap: in_prog.len}
						for p in in_prog {
							pt := c.instantiate_type(p.prop_type, mapper)
							p_wt := c.store.prop_write_type(p)
							wt := if p_wt == p.prop_type {
								pt
							} else {
								c.instantiate_type(p_wt, mapper)
							}
							inst_props << c.store.with_prop_types(p, pt, wt)
						}
						res_ip := c.store.alloc_temp_members_for_cycle(inst_props)
						unsafe {
							inst_props.free()
							if eff_args.data != args.data {
								eff_args.free()
							}
						}
						return res_ip
					}
					return c.store.alloc_temp_members_for_cycle(in_prog)
				}
			}
		}
	}
	return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
}

@[noinline]
fn (mut c Checker) resolve_tr_alias_target_members_slow(ty mem.TypeId, limit0 u32, cycle0 u32, dseq0 u32) ?&ResolvedMembers {
	inst_a := c.expand_deferred_alias_type_ref(ty)
	if inst_a != ty && inst_a != mem.nil_type_id {
		rm_a := c.resolve_structured_type_members(inst_a)
		c.resolving_members.delete(u64(ty))
		if c.rules.limit_seq == limit0 && c.rules.cycle_seq == cycle0 && c.def_cycle_seq == dseq0 {
			if c.store.get_members(inst_a) != none {
				return c.store.alias_members(ty, c.store.get_members_id(inst_a))
			}
			if rm_a.props_len == 0 && rm_a.call_sigs_len == 0 && rm_a.ctor_sigs_len == 0
				&& rm_a.indices_len == 0 && c.resolving_members.count() == 0 {
				return c.store.alias_members(ty, c.store.empty_members_id)
			}
		}
		return rm_a
	}
	return none
}

@[noinline]
fn (mut c Checker) resolve_tr_complex_members_slow(ty mem.TypeId, t_rm &ResolvedMembers, lm_ptr &LazyMembers, mapper MapperId, has_this_tp bool, target_published bool, tp_all_shared bool, limit0 u32, cycle0 u32, dseq0 u32, plain_start u32, plain_len u32) &ResolvedMembers {
	p_len := int(t_rm.props_len)
	mut s_props := [16]PropertyInfo{}
	mut h_props := if p_len > 16 { []PropertyInfo{len: p_len} } else { empty_view[PropertyInfo]() }
	for i in 0 .. t_rm.props_len {
		p := c.store.prop_at(t_rm.props_start + i)
		if plain_len > 0 {
			pw := *c.store.plain_bit_words.get(plain_start + (i >> 6))
			if (pw & (u64(1) << (i & 63))) != 0 {
				if p_len <= 16 {
					s_props[int(i)] = p
				} else {
					h_props[int(i)] = p
				}
				continue
			}
		}
		if has_this_tp && p.is_method() {
			continue
		}
		mut pi_out := p
		mut cached_slot := u64(0)
		if !isnil(lm_ptr) && i < lm_ptr.props_len && lm_ptr.slots_start != 0 {
			cached_slot = c.store.get_lazy_prop_slot(lm_ptr.slots_start + i)
		}
		if (cached_slot & (u64(1) << 63)) != 0 {
			pt := mem.TypeId(u32(cached_slot))
			wt := mem.TypeId(u32((cached_slot >> 32) & u64(0x7fff_ffff)))
			pi_out = c.store.with_prop_types(p, pt, wt)
		} else {
			pt := c.instantiate_type(p.prop_type, mapper)
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, mapper) }
			pi_out = c.store.with_prop_types(p, pt, wt)
		}
		if p_len <= 16 {
			s_props[int(i)] = pi_out
		} else {
			h_props[int(i)] = pi_out
		}
	}
	mut pushed_tr_slot := false
	if has_this_tp && p_len > 0 && c.resolving_tr_props_len < 8 {
		pushed_tr_slot = push_resolving_tr_prop_slot(mut c, ty, unsafe {
			if p_len <= 16 { &s_props[0] } else { &h_props[0] }
		}, p_len)
	}
	if has_this_tp {
		for i in 0 .. t_rm.props_len {
			p := c.store.prop_at(t_rm.props_start + i)
			if !p.is_method() {
				continue
			}
			if plain_len > 0 {
				pw := *c.store.plain_bit_words.get(plain_start + (i >> 6))
				if (pw & (u64(1) << (i & 63))) != 0 {
					continue
				}
			}
			pt := c.instantiate_type(p.prop_type, mapper)
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, mapper) }
			pi_out := c.store.with_prop_types(p, pt, wt)
			if p_len <= 16 {
				s_props[int(i)] = pi_out
			} else {
				h_props[int(i)] = pi_out
			}
		}
	}
	c_len := int(t_rm.call_sigs_len)
	mut s_calls := [8]mem.SignatureId{}
	mut h_calls := if c_len > 8 {
		[]mem.SignatureId{cap: c_len}
	} else {
		empty_view[mem.SignatureId]()
	}
	for i in 0 .. t_rm.call_sigs_len {
		sid := c.store.sig_list_at(t_rm.call_sigs_start + i)
		isig := c.instantiate_sig_expr_noinline(sid, mapper)
		if c_len <= 8 {
			s_calls[int(i)] = isig
		} else {
			h_calls << isig
		}
	}
	ct_len := int(t_rm.ctor_sigs_len)
	mut s_ctors := [4]mem.SignatureId{}
	mut h_ctors := if ct_len > 4 {
		[]mem.SignatureId{cap: ct_len}
	} else {
		empty_view[mem.SignatureId]()
	}
	for i in 0 .. t_rm.ctor_sigs_len {
		sid := c.store.sig_list_at(t_rm.ctor_sigs_start + i)
		isig := c.instantiate_sig_expr_noinline(sid, mapper)
		if ct_len <= 4 {
			s_ctors[int(i)] = isig
		} else {
			h_ctors << isig
		}
	}
	ix_len := int(t_rm.indices_len)
	mut s_ixs := [4]IndexInfo{}
	mut h_ixs := if ix_len > 4 {
		[]IndexInfo{cap: ix_len}
	} else {
		empty_view[IndexInfo]()
	}
	for i in 0 .. t_rm.indices_len {
		ix := c.store.index_at(t_rm.indices_start + i)
		ix_out := IndexInfo{
			key_type:    c.instantiate_type(ix.key_type, mapper)
			value_type:  c.instantiate_type(ix.value_type, mapper)
			is_readonly: ix.is_readonly
			decl_file:   ix.decl_file
			decl_node:   ix.decl_node
		}
		if ix_len <= 4 {
			s_ixs[int(i)] = ix_out
		} else {
			h_ixs << ix_out
		}
	}
	if pushed_tr_slot {
		c.resolving_tr_props_len--
	}
	c.resolving_members.delete(u64(ty))
	mut res_mid := u32(0)
	unsafe {
		p_ptr := if p_len == 0 {
			&PropertyInfo(nil)
		} else if p_len <= 16 {
			&s_props[0]
		} else {
			&h_props[0]
		}
		c_ptr := if c_len == 0 {
			&mem.SignatureId(nil)
		} else if c_len <= 8 {
			&s_calls[0]
		} else {
			&h_calls[0]
		}
		ct_ptr := if ct_len == 0 {
			&mem.SignatureId(nil)
		} else if ct_len <= 4 {
			&s_ctors[0]
		} else {
			&h_ctors[0]
		}
		ix_ptr := if ix_len == 0 {
			&IndexInfo(nil)
		} else if ix_len <= 4 {
			&s_ixs[0]
		} else {
			&h_ixs[0]
		}
		if !tp_all_shared || c.rules.limit_seq != limit0 || c.def_cycle_seq != dseq0
			|| (c.resolving_members.count() > 0 && !target_published && c.rules.cycle_seq != cycle0) {
			res_mid = c.store.find_or_alloc_members_raw(p_ptr, u32(p_len), c_ptr,
				u32(c_len), ct_ptr, u32(ct_len), ix_ptr, u32(ix_len))
		} else {
			c.store.publish_members_raw(ty, p_ptr, p_len, c_ptr, c_len, ct_ptr, ct_len,
				ix_ptr, ix_len)
			res_mid = c.store.get_members_id(ty)
		}
	}
	unsafe {
		if p_len > 16 {
			h_props.free()
		}
		if c_len > 8 {
			h_calls.free()
		}
		if ct_len > 4 {
			h_ctors.free()
		}
		if ix_len > 4 {
			h_ixs.free()
		}
	}
	return c.store.members.get(res_mid)
}

@[noinline]
fn (mut c Checker) resolve_tr_publish_small_members(ty mem.TypeId, t_rm &ResolvedMembers, lm_ptr &LazyMembers, mapper MapperId, limit0 u32, plain_start u32, plain_len u32) &ResolvedMembers {
	p_len := int(t_rm.props_len)
	mut s_props := [16]PropertyInfo{}
	for i in 0 .. t_rm.props_len {
		p := c.store.prop_at(t_rm.props_start + i)
		if plain_len > 0 {
			pw := *c.store.plain_bit_words.get(plain_start + (i >> 6))
			if (pw & (u64(1) << (i & 63))) != 0 {
				s_props[int(i)] = p
				continue
			}
		}
		mut cached_slot := u64(0)
		if !isnil(lm_ptr) && i < lm_ptr.props_len && lm_ptr.slots_start != 0 {
			cached_slot = c.store.get_lazy_prop_slot(lm_ptr.slots_start + i)
		}
		if (cached_slot & (u64(1) << 63)) != 0 {
			pt := mem.TypeId(u32(cached_slot))
			wt := mem.TypeId(u32((cached_slot >> 32) & u64(0x7fff_ffff)))
			s_props[int(i)] = c.store.with_prop_types(p, pt, wt)
		} else {
			pt := c.instantiate_type(p.prop_type, mapper)
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, mapper) }
			s_props[int(i)] = c.store.with_prop_types(p, pt, wt)
		}
	}
	c.resolving_members.delete(u64(ty))
	if c.rules.limit_seq != limit0 {
		mut res_mid := u32(0)
		unsafe {
			p_ptr := if p_len == 0 { &PropertyInfo(nil) } else { &s_props[0] }
			res_mid = c.store.find_or_alloc_members_raw(p_ptr, u32(p_len), &mem.SignatureId(nil),
				0, &mem.SignatureId(nil), 0, &IndexInfo(nil), 0)
		}
		return c.store.members.get(res_mid)
	}
	unsafe {
		p_ptr := if p_len == 0 { &PropertyInfo(nil) } else { &s_props[0] }
		c.store.publish_members_raw(ty, p_ptr, p_len, &mem.SignatureId(nil), 0,
			&mem.SignatureId(nil), 0, &IndexInfo(nil), 0)
	}
	return c.store.members.get(c.store.get_members_id(ty))
}

@[noinline]
fn (mut c Checker) resolve_tr_members_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	target := d.type0
	args := c.store.type_list_slice(d.scalar0, d.scalar1)
	if c.resolving_members.contains(u64(ty)) {
		return c.resolve_tr_cycle_fallback_slow(ty, target, args, true)
	}
	if c.resolving_members.contains(u64(target)) {
		return c.resolve_tr_cycle_fallback_slow(ty, target, args, false)
	}
	limit0 := c.rules.limit_seq
	cycle0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	c.resolving_members.set(u64(ty), 1)
	t_d := c.store.get(target)
	if (t_d.object_flags & of_alias_target) != 0 && t_d.symbol != nil_global_symbol_id {
		if rm_a := c.resolve_tr_alias_target_members_slow(ty, limit0, cycle0, dseq0) {
			return rm_a
		}
	}
	t_rm := c.resolve_structured_type_members(target)
	target_rm_id := c.store.get_members_id(target)
	target_published := target_rm_id != 0
	tp_list := c.get_type_parameters_of_type(target)
	target_this := c.get_this_type_if_present(target) or { mem.nil_type_id }
	if (tp_list.len == 0 && target_this == mem.nil_type_id) || args.len == 0 {
		c.resolving_members.delete(u64(ty))
		return t_rm
	}
	plain_start, plain_len, all_plain := if target_published && t_rm.props_len > 0 {
		c.get_or_build_plain_layout(target_rm_id, t_rm)
	} else {
		u32(0), u32(0), false
	}
	if all_plain && t_rm.call_sigs_len == 0 && t_rm.ctor_sigs_len == 0
		&& t_rm.indices_len == 0 && target_published && c.rules.limit_seq == limit0
		&& c.def_cycle_seq == dseq0 {
		c.resolving_members.delete(u64(ty))
		return c.store.alias_members(ty, target_rm_id)
	}
	lm_id := c.store.get_lazy_members_id(ty)
	lm_ptr := if lm_id != 0 {
		c.store.lazy_members.get(lm_id)
	} else {
		unsafe { &LazyMembers(nil) }
	}
	mapper := if !isnil(lm_ptr) && lm_ptr.mapper != nil_mapper_id {
		lm_ptr.mapper
	} else {
		c.build_type_ref_mapper(ty, target, args, tp_list, target_this)
	}
	p_len := int(t_rm.props_len)
	has_this_tp := target_this != mem.nil_type_id && args.len != tp_list.len + 1
	t_sym := c.store.get(target).symbol
	is_builtin_t := t_sym != nil_global_symbol_id && c.env.get_symbol_compact(t_sym).is_builtin
	tp_all_shared := is_builtin_t || c.are_type_params_shared(tp_list)
	if !tp_all_shared || p_len > 16 || t_rm.call_sigs_len > 0 || t_rm.ctor_sigs_len > 0
		|| t_rm.indices_len > 0 || has_this_tp || !target_published
		|| c.rules.limit_seq != limit0 || c.def_cycle_seq != dseq0
		|| c.resolving_members.count() > 1 {
		return c.resolve_tr_complex_members_slow(ty, t_rm, lm_ptr, mapper, has_this_tp,
			target_published, tp_all_shared, limit0, cycle0, dseq0, plain_start, plain_len)
	}
	return c.resolve_tr_publish_small_members(ty, t_rm, lm_ptr, mapper, limit0, plain_start,
		plain_len)
}

@[noinline]
fn (mut c Checker) resolve_interface_members_entry_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	if (d.object_flags & of_alias_target) != 0 {
		if d.symbol != nil_global_symbol_id
			&& !c.resolving_declared_symbols.contains(u64(d.symbol))
			&& !c.resolving_members.contains(u64(ty)) {
			c.resolving_members.set(u64(ty), 1)
			resolved := c.get_declared_type_of_symbol(d.symbol)
			c.resolving_members.delete(u64(ty))
			if resolved != ty && resolved != mem.nil_type_id
				&& resolved != c.store.resolving_type && resolved != c.store.error_type {
				return c.resolve_structured_type_members(resolved)
			}
		}
		c.def_cycle_seq++
		c.rules.note_cycle()
		return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
	}
	return c.resolve_interface_or_class_members(ty, d.symbol)
}

@[noinline]
fn (mut c Checker) resolve_tuple_members_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	if c.resolving_members.contains(u64(ty)) {
		c.def_cycle_seq++
		return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
	}
	c.resolving_members.set(u64(ty), 1)
	t_len := int(d.scalar1)
	mut etypes := []mem.TypeId{cap: t_len}
	mut has_rest := false
	for i in 0 .. d.scalar1 {
		e := c.store.tuple_elem_at(d.scalar0 + i)
		etypes << if e.flags == elem_variadic {
			c.get_iterated_type(e.element_type)
		} else {
			e.element_type
		}
		if e.is_rest {
			has_rest = true
		}
	}
	elem_union := c.get_union_type(etypes)
	unsafe {
		etypes.free()
	}
	is_ro := (d.object_flags & of_is_readonly) != 0
	len_atom := c.store.atom_length
	mut props := []PropertyInfo{cap: t_len + 8}
	for i in 0 .. t_len {
		e := c.store.tuple_elem_at(d.scalar0 + u32(i))
		props << make_simple_prop(c.intern_atom(i.str()), nil_global_symbol_id,
			e.element_type, pack_prop_flags(e.is_optional, is_ro, false, false,
				false, false, false), mem.nil_file_id, mem.nil_node_id)
	}
	tup_min := d.tuple_min_length()
	len_ty := if has_rest {
		c.store.number_type
	} else if tup_min < t_len {
		mut lens := []mem.TypeId{cap: t_len - tup_min + 1}
		for li in tup_min .. t_len + 1 {
			lens << c.store.get_number_literal_type(f64(li), false)
		}
		lt_res := c.get_union_type(lens)
		unsafe {
			lens.free()
		}
		lt_res
	} else {
		c.store.get_number_literal_type(f64(t_len), false)
	}
	props << make_simple_prop(len_atom, nil_global_symbol_id, len_ty,
		if is_ro { prop_flag_readonly } else { u8(0) }, mem.nil_file_id,
		mem.nil_node_id)
	mut indices := []IndexInfo{cap: 2}
	indices << IndexInfo{
		key_type:    c.store.number_type
		value_type:  elem_union
		is_readonly: is_ro
	}
	arr_ty := c.create_array_type(elem_union, is_ro)
	arr_d := c.store.get(arr_ty)
	arr_target := if arr_d.kind == .type_reference { arr_d.type0 } else { mem.nil_type_id }
	arr_tps := if arr_target != mem.nil_type_id {
		c.get_type_parameters_of_type(arr_target)
	} else {
		empty_view[mem.TypeId]()
	}
	arr_this := if arr_target != mem.nil_type_id {
		c.get_this_type_if_present(arr_target) or { mem.nil_type_id }
	} else {
		mem.nil_type_id
	}
	if arr_target != mem.nil_type_id && arr_tps.len == 1 && arr_this != mem.nil_type_id {
		t_rm := c.resolve_structured_type_members(arr_target)
		mut args_buf := [2]mem.TypeId{}
		args_buf[0] = elem_union
		args_buf[1] = ty
		arr_mapper := c.build_type_ref_mapper(ty, arr_target, ptr_view(unsafe { &args_buf[0] },
			2), arr_tps, arr_this)
		target_rm_id := c.store.get_members_id(arr_target)
		plain_start, plain_len, _ := if target_rm_id != 0 && t_rm.props_len > 0 {
			c.get_or_build_plain_layout(target_rm_id, t_rm)
		} else {
			u32(0), u32(0), false
		}
		for i in 0 .. t_rm.props_len {
			mut ap := *c.store.props.get(t_rm.props_start + i)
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
			if already {
				continue
			}
			mut is_plain := false
			if plain_len > 0 {
				pw := *c.store.plain_bit_words.get(plain_start + (i >> 6))
				is_plain = (pw & (u64(1) << (i & 63))) != 0
			}
			if !is_plain {
				pt := c.instantiate_type(ap.prop_type, arr_mapper)
				p_wt := c.store.prop_write_type(ap)
				wt := if p_wt == ap.prop_type {
					pt
				} else {
					c.instantiate_type(p_wt, arr_mapper)
				}
				ap = c.store.with_prop_types(ap, pt, wt)
			}
			props << ap
		}
		for i in 0 .. t_rm.indices_len {
			aix := c.store.index_at(t_rm.indices_start + i)
			if (c.store.flags(aix.key_type) & tf_number) == 0 {
				it := c.instantiate_type(aix.value_type, arr_mapper)
				indices << IndexInfo{
					key_type:    aix.key_type
					value_type:  it
					is_readonly: aix.is_readonly
				}
			}
		}
	} else {
		arr_rm := c.resolve_structured_type_members(arr_ty)
		for i in 0 .. arr_rm.props_len {
			ap := *c.store.props.get(arr_rm.props_start + i)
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
		for i in 0 .. arr_rm.indices_len {
			aix := c.store.index_at(arr_rm.indices_start + i)
			if (c.store.flags(aix.key_type) & tf_number) == 0 {
				indices << aix
			}
		}
	}
	res_tup_rm := c.store.publish_members(ty, props, empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), indices)
	unsafe {
		props.free()
		indices.free()
	}
	c.resolving_members.delete(u64(ty))
	return res_tup_rm
}

@[noinline]
fn (mut c Checker) resolve_mapped_members_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	if c.resolving_members.contains(u64(ty)) {
		c.def_cycle_seq++
		c.rules.note_cycle()
		return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
	}
	ev := c.evaluate_mapped_type(ty)
	if ev != ty {
		return c.resolve_structured_type_members(ev)
	}
	// Preserve known properties for unevaluated homomorphic mapped types (e.g. Partial<Foo<T>>, Partial<T extends Base>)
	ex := c.store.type_extra_of(d)
	con_d := c.store.get(ex.type2)
	hom_src := if con_d.kind == .index {
		con_d.type0
	} else if ex.alias_sym != 0 {
		mem.TypeId(ex.alias_sym)
	} else {
		mem.nil_type_id
	}
	eff_src := if hom_src != mem.nil_type_id
		&& (c.store.flags(hom_src) & tf_type_parameter) != 0 {
		c.get_base_constraint_of_type(hom_src)
	} else {
		hom_src
	}
	if eff_src != mem.nil_type_id && ex.type3 == mem.nil_type_id
		&& (c.store.flags(eff_src) & tf_type_parameter) == 0 {
		c.resolving_members.set(u64(ty), 1)
		src_rm := c.resolve_structured_type_members(eff_src)
		c.resolving_members.delete(u64(ty))
		mod_bits := d.scalar0
		tmpl_d := c.store.get(d.type1)
		is_direct_idx := tmpl_d.kind == .indexed_access && tmpl_d.type0 == hom_src
			&& tmpl_d.type1 == d.type0
		mut mprops := []PropertyInfo{cap: int(src_rm.props_len)}
		for i in 0 .. src_rm.props_len {
			sp := *c.store.props.get(src_rm.props_start + i)
			mut pt := sp.prop_type
			if !is_direct_idx {
				k_lit := c.store.get_string_literal_type_atom(sp.name_atom, false)
				mapper := c.store.create_simple_type_mapper(d.type0, k_lit)
				pt = c.instantiate_type(d.type1, mapper)
			}
			mut is_opt := sp.is_optional()
			mut is_ro := sp.is_readonly()
			if (mod_bits & 1) != 0 {
				is_ro = true
			} else if (mod_bits & 2) != 0 {
				is_ro = false
			}
			if (mod_bits & 4) != 0 {
				is_opt = true
			} else if (mod_bits & 8) != 0 {
				is_opt = false
			}
			mut mp := c.store.with_prop_types(sp, pt, pt)
			mp.set_optional(is_opt)
			mp.set_readonly(is_ro)
			mprops << mp
		}
		res_m := c.store.publish_members(ty, mprops, empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), empty_view[IndexInfo]())
		unsafe {
			mprops.free()
		}
		return res_m
	}
	if d.symbol_id() != nil_global_symbol_id {
		if active_ctor := c.active_class_ctors.get(u64(d.symbol_id())) {
			if active_ctor == ty {
				c.def_cycle_seq++
				c.rules.note_cycle()
				return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
			}
		}
	}
	return c.store.publish_members(ty, empty_view[PropertyInfo](), empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo]())
}

@[noinline]
fn (mut c Checker) resolve_intersection_members_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	if c.resolving_members.contains(u64(ty)) {
		c.def_cycle_seq++
		c.rules.note_cycle()
		return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
	}
	has_outer_resolving := c.resolving_members.count() > 0
	limit0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	c.resolving_members.set(u64(ty), 1)
	mut incomplete_member := false
	mut props := []PropertyInfo{}
	mut prop_idx := mem.FlatMapU64[u32]{}
	mut use_prop_map := false
	mut prop_bloom := [4]u64{}
	mut calls := []mem.SignatureId{}
	mut ctors := []mem.SignatureId{}
	mut indices := []IndexInfo{}
	for mi in 0 .. d.scalar1 {
		m := c.store.type_list_at(d.scalar0 + mi)
		m_rm := c.resolve_structured_type_members(m)
		if c.resolving_members.count() > 0 && c.store.get_members(m) == none
			&& (c.store.flags(m) & tf_structured_type) != 0 {
			incomplete_member = true
		}
		m_decl := if c.store.kind(m) == .type_reference {
			c.store.get(m).type0
		} else {
			m
		}
		mut m_this_mapper := nil_mapper_id
		if c.store.get(m_decl).symbol_id() != nil_global_symbol_id {
			if m_this := c.get_this_type_if_present(m_decl) {
				if m_this != ty {
					m_this_mapper = c.store.create_simple_type_mapper(m_this, ty)
				}
			}
		}
		if m_rm.props_len > 0 {
			is_last_m := mi + 1 == d.scalar1
			if props.len == 0 {
				// ResolvedMembers already deduplicates property names within a single constituent.
				props = []PropertyInfo{cap: int(m_rm.props_len)}
				for i in 0 .. m_rm.props_len {
					mut p := *c.store.props.get(m_rm.props_start + i)
					if m_this_mapper != nil_mapper_id {
						pt := c.instantiate_type(p.prop_type, m_this_mapper)
						p_wt := c.store.prop_write_type(p)
						wt := if p_wt == p.prop_type {
							pt
						} else {
							c.instantiate_type(p_wt, m_this_mapper)
						}
						p = c.store.with_prop_types(p, pt, wt)
					}
					if !is_last_m {
						pa := u32(p.name_atom)
						prop_bloom[(pa >> 6) & 3] |= u64(1) << (pa & 63)
					}
					props << p
				}
			} else {
				if !use_prop_map && props.len + int(m_rm.props_len) >= 24
					&& (!is_last_m
						|| (m_rm.props_len > 1 && props.len * int(m_rm.props_len) > 256)) {
					use_prop_map = true
					prop_idx = mem.new_flat_map_u64[u32]((props.len + int(m_rm.props_len)) * 2)
					for idx, ep in props {
						prop_idx.set(u64(ep.name_atom), u32(idx))
					}
				}
				for i in 0 .. m_rm.props_len {
					mut p := *c.store.props.get(m_rm.props_start + i)
					if m_this_mapper != nil_mapper_id {
						pt := c.instantiate_type(p.prop_type, m_this_mapper)
						p_wt := c.store.prop_write_type(p)
						wt := if p_wt == p.prop_type {
							pt
						} else {
							c.instantiate_type(p_wt, m_this_mapper)
						}
						p = c.store.with_prop_types(p, pt, wt)
					}
					if use_prop_map {
						if existing_i := prop_idx.get(u64(p.name_atom)) {
							ei := int(existing_i)
							if props[ei].prop_type != p.prop_type {
								it := c.get_intersection_type_2(props[ei].prop_type,
									p.prop_type)
								props[ei] = c.store.with_prop_types(props[ei], it, it)
							}
							props[ei].set_optional(props[ei].is_optional()
								&& p.is_optional())
						} else {
							prop_idx.set(u64(p.name_atom), u32(props.len))
							props << p
						}
					} else {
						pa := u32(p.name_atom)
						bw := (pa >> 6) & 3
						bb := u64(1) << (pa & 63)
						if (prop_bloom[bw] & bb) == 0 {
							prop_bloom[bw] |= bb
							props << p
						} else {
							c.merge_intersection_property(mut props, p)
						}
					}
				}
			}
		}
		if calls.len == 0 && m_rm.call_sigs_len > 0 {
			calls = []mem.SignatureId{cap: int(m_rm.call_sigs_len)}
		}
		for i in 0 .. m_rm.call_sigs_len {
			csid := c.store.sig_list_at(m_rm.call_sigs_start + i)
			calls << if m_this_mapper != nil_mapper_id {
				c.materialize_if_rest_shell(c.instantiate_sig_expr_noinline(csid, m_this_mapper))
			} else {
				csid
			}
		}
		if ctors.len == 0 && m_rm.ctor_sigs_len > 0 {
			ctors = []mem.SignatureId{cap: int(m_rm.ctor_sigs_len)}
		}
		for i in 0 .. m_rm.ctor_sigs_len {
			csid := c.store.sig_list_at(m_rm.ctor_sigs_start + i)
			ctors << if m_this_mapper != nil_mapper_id {
				c.materialize_if_rest_shell(c.instantiate_sig_expr_noinline(csid, m_this_mapper))
			} else {
				csid
			}
		}
		if indices.len == 0 && m_rm.indices_len > 0 {
			indices = []IndexInfo{cap: int(m_rm.indices_len)}
		}
		for i in 0 .. m_rm.indices_len {
			mut ix := c.store.index_at(m_rm.indices_start + i)
			if m_this_mapper != nil_mapper_id {
				ix = IndexInfo{
					key_type:    c.instantiate_type(ix.key_type, m_this_mapper)
					value_type:  c.instantiate_type(ix.value_type, m_this_mapper)
					is_readonly: ix.is_readonly
					decl_file:   ix.decl_file
					decl_node:   ix.decl_node
				}
			}
			indices << ix
		}
	}
	if use_prop_map {
		prop_idx.free()
	}
	mut res_rm := unsafe { &ResolvedMembers(nil) }
	if c.rules.limit_seq != limit0
		|| (has_outer_resolving && (incomplete_member || c.def_cycle_seq != dseq0)) {
		res_rm = c.store.alloc_temp_members_for_cycle_full(props, calls, ctors,
			indices)
	} else {
		res_rm = c.store.publish_members(ty, props, calls, ctors, indices)
	}
	unsafe {
		props.free()
		calls.free()
		ctors.free()
		indices.free()
	}
	c.resolving_members.delete(u64(ty))
	return res_rm
}

@[noinline]
fn (mut c Checker) resolve_union_members_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	if d.scalar1 == 0 {
		return c.store.publish_members(ty, empty_view[PropertyInfo](), empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), empty_view[IndexInfo]())
	}
	if c.resolving_members.contains(u64(ty)) {
		c.def_cycle_seq++
		c.rules.note_cycle()
		return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
	}
	has_outer_resolving := c.resolving_members.count() > 0
	limit0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	c.resolving_members.set(u64(ty), 1)
	mut incomplete_member := false
	// Common properties present on all union members
	first_m := c.store.type_list_at(d.scalar0)
	first_rm := c.resolve_structured_type_members(first_m)
	if c.resolving_members.count() > 0 && c.store.get_members(first_m) == none
		&& (c.store.flags(first_m) & tf_structured_type) != 0 {
		incomplete_member = true
	}
	n_members := int(d.scalar1)
	mut um_types := []mem.TypeId{len: n_members}
	mut um_rms := []&ResolvedMembers{len: n_members, init: unsafe { nil }}
	mut um_simple := []bool{len: n_members}
	if first_rm.props_len > 0 {
		for i in 1 .. n_members {
			um := c.store.type_list_at(d.scalar0 + u32(i))
			um_types[i] = um
			uk := c.store.get(um).kind
			if uk in [.object, .interface, .type_reference, .intersection, .union] {
				um_simple[i] = true
				urm := c.resolve_structured_type_members(um)
				um_rms[i] = urm
			}
		}
	}
	mut props := []PropertyInfo{cap: int(first_rm.props_len)}
	for pi in 0 .. first_rm.props_len {
		p := *c.store.props.get(first_rm.props_start + pi)
		mut all_have := true
		mut is_opt := p.is_optional()
		mut fast_ptypes := [8]mem.TypeId{}
		mut extra_ptypes := []mem.TypeId{}
		fast_ptypes[0] = p.prop_type
		mut plen := 1
		for i in 1 .. n_members {
			um := um_types[i]
			mut op_found := false
			mut op := PropertyInfo{}
			if um_simple[i] {
				urm := um_rms[i]
				if sp := c.store.find_property_in_members(urm, p.name_atom) {
					op = c.instantiate_this_in_prop(um, sp)
					op_found = true
				}
			}
			if !op_found {
				uk_um := c.store.get(um).kind
				if !um_simple[i] || (uk_um == .intersection
					&& c.intersection_has_primitive_or_global(um)) {
					if gp := c.get_property_of_type(um, p.name_atom) {
						op = gp
						op_found = true
					}
				} else if um_rms[i] != unsafe { nil }
					&& (um_rms[i].call_sigs_len > 0 || um_rms[i].ctor_sigs_len > 0) {
					if fp := c.get_global_function_property(um, p.name_atom) {
						op = fp
						op_found = true
					}
				} else if (c.store.flags(um) & (tf_null | tf_undefined | tf_void | tf_never)) == 0 {
					if gop := c.get_global_object_property(p.name_atom) {
						op = gop
						op_found = true
					}
				}
			}
			if op_found {
				if plen < 8 && extra_ptypes.len == 0 {
					fast_ptypes[plen] = op.prop_type
					plen++
				} else {
					if extra_ptypes.len == 0 {
						extra_ptypes = []mem.TypeId{cap: n_members}
						for k in 0 .. plen {
							extra_ptypes << fast_ptypes[k]
						}
					}
					extra_ptypes << op.prop_type
				}
				if op.is_optional() {
					is_opt = true
				}
			} else {
				all_have = false
				if extra_ptypes.len > 0 {
					unsafe {
						extra_ptypes.free()
					}
				}
				if c.resolving_members.count() > 0 && c.store.get_members(um) == none
					&& (c.store.flags(um) & tf_structured_type) != 0 {
					incomplete_member = true
				}
				break
			}
		}
		if all_have {
			ut := if extra_ptypes.len > 0 {
				u_res := c.get_union_type(extra_ptypes)
				unsafe {
					extra_ptypes.free()
				}
				u_res
			} else {
				c.get_union_type(ptr_view(unsafe { &fast_ptypes[0] }, plen))
			}
			props << make_simple_prop(p.name_atom, nil_global_symbol_id, ut,
				pack_prop_flags(is_opt, p.is_readonly(), false, false, false, false,
					false), mem.nil_file_id, mem.nil_node_id)
		}
	}
	mut res_rm := unsafe { &ResolvedMembers(nil) }
	if c.rules.limit_seq != limit0
		|| (has_outer_resolving && (incomplete_member || c.def_cycle_seq != dseq0)) {
		res_rm = c.store.alloc_temp_members_for_cycle(props)
	} else {
		res_rm = c.store.publish_members(ty, props, empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), empty_view[IndexInfo]())
	}
	unsafe {
		props.free()
		um_types.free()
		um_rms.free()
		um_simple.free()
	}
	c.resolving_members.delete(u64(ty))
	return res_rm
}

@[noinline]
fn (mut c Checker) resolve_conditional_members_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	if c.resolving_members.contains(u64(ty)) || c.resolving_members.count() >= 12 {
		return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
	}
	sym_id := d.symbol_id()
	limit0 := c.rules.limit_seq
	cycle0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	c.resolving_members.set(u64(ty), 1)
	true_t := c.cond_true_type(ty)
	if true_t != mem.nil_type_id {
		false_t := c.cond_false_type(ty)
		if false_t != mem.nil_type_id {
			upper := c.get_union_type_2(true_t, false_t)
			rm := c.resolve_structured_type_members(upper)
			c.resolving_members.delete(u64(ty))
			if c.store.get_members(upper) != none && c.rules.limit_seq == limit0
				&& c.rules.cycle_seq == cycle0 && c.def_cycle_seq == dseq0 {
				return c.store.alias_members(ty, c.store.get_members_id(upper))
			}
			return rm
		}
	}
	c.resolving_members.delete(u64(ty))
	if sym_id != nil_global_symbol_id {
		if active_ctor := c.active_class_ctors.get(u64(sym_id)) {
			if active_ctor == ty {
				c.def_cycle_seq++
				c.rules.note_cycle()
				return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
			}
		}
	}
	return c.store.publish_members(ty, empty_view[PropertyInfo](), empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo]())
}

@[noinline]
fn (mut c Checker) resolve_object_members_slow(ty mem.TypeId, d &TypeData) &ResolvedMembers {
	if (d.object_flags & of_instantiated) != 0 && d.type0 != mem.nil_type_id
		&& d.scalar0 != 0 {
		if c.resolving_members.contains(u64(ty)) {
			c.def_cycle_seq++
			c.rules.note_cycle()
			return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
		}
		limit0 := c.rules.limit_seq
		dseq0 := c.def_cycle_seq
		c.resolving_members.set(u64(ty), 1)
		src_rm := c.resolve_structured_type_members(d.type0)
		src_published := c.store.get_members(d.type0) != none
		mapper := MapperId(d.scalar0)
		m2 := MapperId(d.scalar1)
		mut hit_resolving := false
		p_len := int(src_rm.props_len)
		mut inst_s_props := [16]PropertyInfo{}
		mut h_props := if p_len > 16 {
			[]PropertyInfo{cap: p_len}
		} else {
			empty_view[PropertyInfo]()
		}
		for pi in 0 .. src_rm.props_len {
			p := c.store.prop_at(src_rm.props_start + pi)
			pt0 := c.instantiate_type(p.prop_type, mapper)
			pt := if m2 != nil_mapper_id {
				c.instantiate_type(pt0, m2)
			} else {
				pt0
			}
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type {
				pt
			} else {
				wt0 := c.instantiate_type(p_wt, mapper)
				if m2 != nil_mapper_id {
					c.instantiate_type(wt0, m2)
				} else {
					wt0
				}
			}
			if pt == c.store.resolving_type || wt == c.store.resolving_type {
				hit_resolving = true
			}
			pi_out := c.store.with_prop_types(p, pt, wt)
			if p_len <= 16 {
				inst_s_props[int(pi)] = pi_out
			} else {
				h_props << pi_out
			}
		}
		c_len := int(src_rm.call_sigs_len)
		mut s_calls := [8]mem.SignatureId{}
		mut h_calls := if c_len > 8 {
			[]mem.SignatureId{cap: c_len}
		} else {
			empty_view[mem.SignatureId]()
		}
		for ci in 0 .. src_rm.call_sigs_len {
			sid := c.store.sig_list_at(src_rm.call_sigs_start + ci)
			isig0 := c.instantiate_sig_expr_noinline(sid, mapper)
			isig := c.materialize_if_rest_shell(if m2 != nil_mapper_id {
				c.instantiate_sig_expr_noinline(isig0, m2)
			} else {
				isig0
			})
			if c_len <= 8 {
				s_calls[int(ci)] = isig
			} else {
				h_calls << isig
			}
		}
		ct_len := int(src_rm.ctor_sigs_len)
		mut s_ctors := [4]mem.SignatureId{}
		mut h_ctors := if ct_len > 4 {
			[]mem.SignatureId{cap: ct_len}
		} else {
			empty_view[mem.SignatureId]()
		}
		for cti in 0 .. src_rm.ctor_sigs_len {
			sid := c.store.sig_list_at(src_rm.ctor_sigs_start + cti)
			isig0 := c.instantiate_sig_expr_noinline(sid, mapper)
			isig := c.materialize_if_rest_shell(if m2 != nil_mapper_id {
				c.instantiate_sig_expr_noinline(isig0, m2)
			} else {
				isig0
			})
			if ct_len <= 4 {
				s_ctors[int(cti)] = isig
			} else {
				h_ctors << isig
			}
		}
		ix_len := int(src_rm.indices_len)
		mut s_ixs := [4]IndexInfo{}
		mut h_ixs := if ix_len > 4 {
			[]IndexInfo{cap: ix_len}
		} else {
			empty_view[IndexInfo]()
		}
		for ixi in 0 .. src_rm.indices_len {
			ix := c.store.index_at(src_rm.indices_start + ixi)
			kt0 := c.instantiate_type(ix.key_type, mapper)
			vt0 := c.instantiate_type(ix.value_type, mapper)
			ix_out := IndexInfo{
				key_type:    if m2 != nil_mapper_id {
					c.instantiate_type(kt0, m2)
				} else {
					kt0
				}
				value_type:  if m2 != nil_mapper_id {
					c.instantiate_type(vt0, m2)
				} else {
					vt0
				}
				is_readonly: ix.is_readonly
				decl_file:   ix.decl_file
				decl_node:   ix.decl_node
			}
			if ix_len <= 4 {
				s_ixs[int(ixi)] = ix_out
			} else {
				h_ixs << ix_out
			}
		}
		c.resolving_members.delete(u64(ty))
		mut res_mid := u32(0)
		unsafe {
			p_ptr := if p_len == 0 {
				&PropertyInfo(nil)
			} else if p_len <= 16 {
				&inst_s_props[0]
			} else {
				&h_props[0]
			}
			c_ptr := if c_len == 0 {
				&mem.SignatureId(nil)
			} else if c_len <= 8 {
				&s_calls[0]
			} else {
				&h_calls[0]
			}
			ct_ptr := if ct_len == 0 {
				&mem.SignatureId(nil)
			} else if ct_len <= 4 {
				&s_ctors[0]
			} else {
				&h_ctors[0]
			}
			ix_ptr := if ix_len == 0 {
				&IndexInfo(nil)
			} else if ix_len <= 4 {
				&s_ixs[0]
			} else {
				&h_ixs[0]
			}
			if hit_resolving || c.rules.limit_seq != limit0 || c.def_cycle_seq != dseq0
				|| (c.resolving_members.count() > 0 && !src_published) {
				res_mid = c.store.find_or_alloc_members_raw(p_ptr, u32(p_len),
					c_ptr, u32(c_len), ct_ptr, u32(ct_len), ix_ptr, u32(ix_len))
			} else {
				c.store.publish_members_raw(ty, p_ptr, p_len, c_ptr, c_len,
					ct_ptr, ct_len, ix_ptr, ix_len)
				res_mid = c.store.get_members_id(ty)
			}
		}
		unsafe {
			if p_len > 16 {
				h_props.free()
			}
			if c_len > 8 {
				h_calls.free()
			}
			if ct_len > 4 {
				h_ctors.free()
			}
			if ix_len > 4 {
				h_ixs.free()
			}
		}
		return c.store.members.get(res_mid)
	}
	if d.symbol_id() != nil_global_symbol_id {
		if active_ctor := c.active_class_ctors.get(u64(d.symbol_id())) {
			if active_ctor == ty {
				c.def_cycle_seq++
				c.rules.note_cycle()
				return c.store.alloc_temp_members_for_cycle(empty_view[PropertyInfo]())
			}
		}
	}
	return c.store.publish_members(ty, empty_view[PropertyInfo](), empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo]())
}

@[inline]
fn (c &Checker) is_optional_member(node mem.NodeId) bool {
	if (u32(c.sf.tree.flags(node)) & (u32(1) << 29)) != 0 {
		return true
	}
	if c.sf.tree.get_node_field_row(node, &ast.slot_question_token) != mem.nil_node_id {
		return true
	}
	pt := c.sf.tree.get_node_field_row(node, &ast.slot_postfix_token)
	if pt != mem.nil_node_id && c.sf.kind(pt) == .question_token {
		return true
	}
	return false
}

fn (c &Checker) intersection_has_primitive_or_global(ty mem.TypeId) bool {
	id := c.store.get(ty)
	for mi in 0 .. id.scalar1 {
		m := c.store.type_list_at(id.scalar0 + mi)
		if (c.store.flags(m) & tf_primitive) != 0 || c.is_global_this_type(m) {
			return true
		}
	}
	return false
}

fn (mut c Checker) merge_intersection_property(mut props []PropertyInfo, p PropertyInfo) {
	for i in 0 .. props.len {
		if props[i].name_atom == p.name_atom {
			if props[i].prop_type != p.prop_type {
				it := c.get_intersection_type_2(props[i].prop_type, p.prop_type)
				props[i] = c.store.with_prop_types(props[i], it, it)
			}
			props[i].set_optional(props[i].is_optional() && p.is_optional())
			return
		}
	}
	props << p
}

@[inline]
fn (mut c Checker) materialize_if_rest_shell(csid mem.SignatureId) mem.SignatureId {
	if csid == mem.nil_signature_id {
		return csid
	}
	sig := c.store.get_sig(csid)
	if sig.params_len == 0 {
		return csid
	}
	last_p := c.store.sig_param_at(sig.params_start + sig.params_len - 1)
	if !last_p.is_rest {
		return csid
	}
	if !sig.is_lazy_shell() && c.store.kind(last_p.param_type) !in [.type_reference, .interface,
		.conditional] {
		return csid
	}
	return c.materialize_rest_shell_slow(csid)
}

@[noinline]
fn (mut c Checker) materialize_rest_shell_slow(csid mem.SignatureId) mem.SignatureId {
	out := if c.store.get_sig(csid).is_lazy_shell() {
		c.materialize_signature(csid)
	} else {
		csid
	}
	osig := c.store.get_sig(out)
	if osig.params_len == 0 {
		return out
	}
	last_idx := osig.params_len - 1
	last_p := c.store.sig_param_at(osig.params_start + last_idx)
	if !last_p.is_rest || c.store.kind(last_p.param_type) == .tuple {
		return out
	}
	mut rty := last_p.param_type
	for _ in 0 .. 12 {
		rk := c.store.kind(rty)
		mut next := rty
		if rk in [.type_reference, .interface] {
			next = c.expand_deferred_alias_type_ref(rty)
		} else if rk == .conditional {
			next = c.get_simplified_conditional_type(rty)
		} else {
			break
		}
		if next == rty || next == mem.nil_type_id {
			break
		}
		rty = next
		if c.store.kind(rty) == .tuple {
			break
		}
	}
	if c.store.kind(rty) != .tuple {
		return out
	}
	td := c.store.get(rty)
	mut new_params := []SignatureParam{cap: int(osig.params_len) + int(td.scalar1)}
	for i in 0 .. last_idx {
		new_params << c.store.sig_param_at(osig.params_start + i)
	}
	for ei in 0 .. td.scalar1 {
		te := c.store.tuple_elem_at(td.scalar0 + ei)
		if te.is_rest || te.flags == elem_variadic {
			rest_ty := if c.is_array_type(te.element_type) {
				te.element_type
			} else {
				c.create_array_type(te.element_type, false)
			}
			new_params << SignatureParam{
				name_atom:  if te.labeled_name != mem.empty_atom_id {
					te.labeled_name
				} else {
					last_p.name_atom
				}
				symbol:     last_p.symbol
				param_type: rest_ty
				is_rest:    true
			}
		} else {
			new_params << SignatureParam{
				name_atom:   if te.labeled_name != mem.empty_atom_id {
					te.labeled_name
				} else {
					last_p.name_atom
				}
				symbol:      last_p.symbol
				param_type:  te.element_type
				is_optional: te.is_optional
			}
		}
	}
	ps, pl := c.store.sig_params.alloc_slice(new_params)
	mut nsig := *osig
	nsig.params_start = ps
	nsig.params_len = pl
	nsig.min_arg_count = c.compute_min_arg_count(new_params)
	if new_params.len == 0 || !new_params[new_params.len - 1].is_rest {
		nsig.flags &= ~sig_has_rest_parameter
	} else {
		nsig.flags |= sig_has_rest_parameter
	}
	unsafe {
		new_params.free()
	}
	return c.store.alloc_signature(nsig)
}

fn (mut c Checker) inherit_from_base_type(ty mem.TypeId, base_ty mem.TypeId, mut base_props []PropertyInfo, mut base_prop_idx mem.FlatMapU32, base_prop_idx_active_in bool, mut base_calls []mem.SignatureId, mut base_ctors []mem.SignatureId, mut base_indices []IndexInfo) (bool, bool) {
	mut prop_idx_active := base_prop_idx_active_in
	base_decl := if c.store.kind(base_ty) == .type_reference {
		c.store.get(base_ty).type0
	} else {
		base_ty
	}
	mut this_mapper := nil_mapper_id
	mut eff_base := base_ty
	if base_decl != ty && !c.resolving_members.contains(u64(base_decl))
		&& c.store.get_members(base_decl) == none {
		c.resolve_structured_type_members(base_decl)
	}
	if base_this := c.get_this_type_if_present(base_decl) {
		sub_this := c.get_or_alloc_this_type(ty)
		if base_this != sub_this {
			this_mapper = c.store.create_simple_type_mapper(base_this, sub_this)
			if c.store.kind(base_ty) == .type_reference {
				bd := c.store.get(base_ty)
				btp := c.get_type_parameters_of_type(base_decl)
				braw := c.store.type_list_slice(bd.scalar0, bd.scalar1)
				bargs := c.pad_type_arguments_with_defaults(btp, if braw.len > btp.len {
					braw[..btp.len]
				} else {
					braw
				})
				mut wargs := bargs.clone()
				wargs << sub_this
				eff_base = c.store.create_type_reference(base_decl, wargs)
			} else if c.store.kind(base_ty) == .interface {
				btp := c.get_type_parameters_of_type(base_decl)
				if btp.len > 0 {
					bargs := c.pad_type_arguments_with_defaults(btp, empty_view[mem.TypeId]())
					mut wargs := bargs.clone()
					wargs << sub_this
					eff_base = c.store.create_type_reference(base_decl, wargs)
					unsafe {
						bargs.free()
						wargs.free()
					}
				} else {
					eff_base = c.store.create_type_reference(base_ty, [sub_this])
				}
			}
		}
	}
	brm := c.resolve_structured_type_members(eff_base)
	incomplete := c.store.get_members(eff_base) == none
	for pi in 0 .. brm.props_len {
		mut bp := c.store.prop_at(brm.props_start + pi)
		if this_mapper != nil_mapper_id {
			pt := c.instantiate_type(bp.prop_type, this_mapper)
			bp_wt := c.store.prop_write_type(bp)
			wt := if bp_wt == bp.prop_type {
				pt
			} else {
				c.instantiate_type(bp_wt, this_mapper)
			}
			bp = c.store.with_prop_types(bp, pt, wt)
		}
		prop_idx_active = c.upsert_property_info_indexed(mut base_props, mut base_prop_idx,
			prop_idx_active, bp, false)
	}
	for ci in 0 .. brm.call_sigs_len {
		csid := c.store.sig_list_at(brm.call_sigs_start + ci)
		base_calls << if this_mapper != nil_mapper_id {
			c.materialize_if_rest_shell(c.instantiate_signature(csid, this_mapper))
		} else {
			csid
		}
	}
	for ci in 0 .. brm.ctor_sigs_len {
		csid := c.store.sig_list_at(brm.ctor_sigs_start + ci)
		base_ctors << if this_mapper != nil_mapper_id {
			c.materialize_if_rest_shell(c.instantiate_signature(csid, this_mapper))
		} else {
			csid
		}
	}
	for ii in 0 .. brm.indices_len {
		mut bi := c.store.index_at(brm.indices_start + ii)
		if this_mapper != nil_mapper_id {
			bi = IndexInfo{
				key_type:    c.instantiate_type(bi.key_type, this_mapper)
				value_type:  c.instantiate_type(bi.value_type, this_mapper)
				is_readonly: bi.is_readonly
				decl_file:   bi.decl_file
				decl_node:   bi.decl_node
			}
		}
		base_indices << bi
	}
	return prop_idx_active, incomplete
}

@[noinline]
fn (mut c Checker) resolve_iface_heritage_slow(ty mem.TypeId, sym_decls []SymbolDecl, canonical_tps []mem.TypeId, mut base_props []PropertyInfo, mut base_calls []mem.SignatureId, mut base_ctors []mem.SignatureId, mut base_indices []IndexInfo) bool {
	mut base_prop_idx := mem.FlatMapU32{}
	mut base_prop_idx_active := false
	mut incomplete_base := false
	for di, d in sym_decls {
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		mut decl_tp_mapper := nil_mapper_id
		if di > 0 && canonical_tps.len > 0 {
			d_tps := c.get_type_parameters_of_declaration(d.node)
			if d_tps.len > 0 {
				n_tp := if d_tps.len < canonical_tps.len { d_tps.len } else { canonical_tps.len }
				mut diff_tp := false
				for ti in 0 .. n_tp {
					if d_tps[ti] != canonical_tps[ti] {
						diff_tp = true
						break
					}
				}
				if diff_tp {
					decl_tp_mapper = c.store.create_type_mapper(d_tps[..n_tp], canonical_tps[..n_tp])
				}
			}
		}
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
					h_c0 := c.rules.cycle_seq
					h_d0 := c.def_cycle_seq
					h_l0 := c.rules.limit_seq
					mut base_ty := c.get_type_from_heritage_clause_element(ht)
					if decl_tp_mapper != nil_mapper_id && base_ty != mem.nil_type_id {
						base_ty = c.instantiate_type(base_ty, decl_tp_mapper)
					}
					if base_ty != ty && base_ty != mem.nil_type_id
						&& (c.store.flags(base_ty) & tf_structured_type) != 0 {
						if c.store.kind(base_ty) == .intersection {
							bd_int := c.store.get(base_ty)
							for bmi in 0 .. bd_int.scalar1 {
								bm := c.store.type_list_at(bd_int.scalar0 + bmi)
								if bm != ty && bm != mem.nil_type_id
									&& (c.store.flags(bm) & tf_structured_type) != 0 {
									next_idx_active, inc := c.inherit_from_base_type(ty,
										bm, mut base_props, mut base_prop_idx, base_prop_idx_active,
										mut base_calls, mut base_ctors, mut base_indices)
									base_prop_idx_active = next_idx_active
									if inc {
										incomplete_base = true
									}
								}
							}
						} else {
							next_idx_active, inc := c.inherit_from_base_type(ty, base_ty,
								mut base_props, mut base_prop_idx, base_prop_idx_active,
								mut base_calls, mut base_ctors, mut base_indices)
							base_prop_idx_active = next_idx_active
							if inc {
								incomplete_base = true
							}
						}
					} else if c.rules.cycle_seq != h_c0 || c.def_cycle_seq != h_d0
						|| c.rules.limit_seq != h_l0 {
						incomplete_base = true
					}
				}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	if base_prop_idx_active {
		base_prop_idx.free()
	}
	return incomplete_base
}

@[noinline]
fn (mut c Checker) resolve_iface_rev_sigs_slow(sym_decls []SymbolDecl, canonical_tps []mem.TypeId, mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool, mut calls []mem.SignatureId, mut ctors []mem.SignatureId) bool {
	mut prop_idx_active := prop_idx_active_in
	for ri in 0 .. sym_decls.len {
		di := sym_decls.len - 1 - ri
		d := sym_decls[di]
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		mut decl_tp_mapper := nil_mapper_id
		if di > 0 && canonical_tps.len > 0 {
			d_tps := c.get_type_parameters_of_declaration(d.node)
			if d_tps.len > 0 {
				n_tp := if d_tps.len < canonical_tps.len { d_tps.len } else { canonical_tps.len }
				mut diff_tp := false
				for ti in 0 .. n_tp {
					if d_tps[ti] != canonical_tps[ti] {
						diff_tp = true
						break
					}
				}
				if diff_tp {
					decl_tp_mapper = c.store.create_type_mapper(d_tps[..n_tp], canonical_tps[..n_tp])
				}
			}
		}
		for m in c.sf.tree.list_slice(c.sf.tree.members_of(d.node)) {
			if binder.is_static(c.sf, m) {
				continue
			}
			mk := c.sf.kind(m)
			if mk !in [.method_signature, .call_signature, .construct_signature] {
				continue
			}
			mods := c.sf.tree.modifier_flags_of(m)
			is_priv := (mods & ast.mf_private) != 0
				|| binder.is_private_identifier_class_element_declaration(c.sf, m)
			is_prot := (mods & ast.mf_protected) != 0
			is_opt := c.is_optional_member(m)
			if mk == .method_signature {
				pname := c.sf.tree.name_of(m)
				ptxt := c.get_property_name_text(pname)
				if ptxt != '' {
					mut sig := c.get_signature_from_declaration(m)
					if decl_tp_mapper != nil_mapper_id {
						sig = c.instantiate_sig_expr_noinline(sig, decl_tp_mapper)
					}
					mty := c.create_function_type_from_sig(sig)
					prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
						prop_idx_active, make_simple_prop(c.intern_atom(ptxt),
							nil_global_symbol_id, mty, pack_prop_flags(is_opt, false,
								true, false, is_priv, is_prot, (mods & ast.mf_abstract) != 0),
							d.file_id, d.node), true)
				}
			} else if mk == .call_signature {
				mut cs := c.get_signature_from_declaration(m)
				if decl_tp_mapper != nil_mapper_id {
					cs = c.materialize_if_rest_shell(c.instantiate_sig_expr_noinline(cs,
						decl_tp_mapper))
				}
				calls << cs
			} else if mk == .construct_signature {
				c.maybe_report_implicit_any_construct_sig(m)
				mut raw_cs := c.get_signature_from_declaration(m)
				if decl_tp_mapper != nil_mapper_id {
					raw_cs = c.instantiate_sig_expr_noinline(raw_cs, decl_tp_mapper)
				}
				raw_cs = c.materialize_signature(raw_cs)
				mut sig := *c.store.get_sig(raw_cs)
				sig.kind = .construct
				ctors << c.store.alloc_signature(sig)
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	return prop_idx_active
}

fn (mut c Checker) collect_simple_block_returns(node mem.NodeId, allow_jsx bool, mut out []mem.TypeId) bool {
	if node == mem.nil_node_id {
		return true
	}
	k := c.sf.kind(node)
	if k == .return_statement {
		expr := c.sf.tree.expression_of(node)
		if expr == mem.nil_node_id {
			out << c.store.undefined_type
			return true
		}
		mut ret_e := expr
		for ret_e != mem.nil_node_id && c.sf.kind(ret_e) == .parenthesized_expression {
			ret_e = c.sf.tree.expression_of(ret_e)
		}
		if ret_e == mem.nil_node_id {
			return false
		}
		rk := c.sf.kind(ret_e)
		match rk {
			.true_keyword, .false_keyword {
				out << c.store.boolean_type
				return true
			}
			.null_keyword {
				out << c.store.null_type
				return true
			}
			.string_literal, .no_substitution_template_literal {
				out << c.store.string_type
				return true
			}
			.numeric_literal {
				out << c.store.number_type
				return true
			}
			.big_int_literal {
				out << c.store.big_int_type
				return true
			}
			.jsx_element, .jsx_self_closing_element, .jsx_fragment {
				if allow_jsx && c.resolving_type_nodes.count() == 0
					&& c.instantiation_depth == 0 {
					jsx_elem := c.get_jsx_element_type()
					if jsx_elem != mem.nil_type_id
						&& (c.store.flags(jsx_elem) & tf_any) == 0
						&& !c.resolving_members.contains(u64(jsx_elem)) {
						out << jsx_elem
						return true
					}
				}
				return false
			}
			else {
				return false
			}
		}
	}
	if ast.is_function_like_kind(k) || k in [.class_declaration, .class_expression] {
		return true
	}
	if k == .with_statement {
		return false
	}
	if k == .block {
		for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
			if !c.collect_simple_block_returns(st, allow_jsx, mut out) {
				return false
			}
		}
		return true
	}
	if k == .if_statement {
		return c.collect_simple_block_returns(c.sf.tree.get_node_field_row(node,
			&ast.slot_then_statement), allow_jsx, mut out)
			&& c.collect_simple_block_returns(c.sf.tree.get_node_field_row(node,
				&ast.slot_else_statement), allow_jsx, mut out)
	}
	if k == .try_statement {
		if !c.collect_simple_block_returns(c.sf.tree.get_node_field_row(node,
			&ast.slot_try_block), allow_jsx, mut out) {
			return false
		}
		cc := c.sf.tree.get_node_field_row(node, &ast.slot_catch_clause)
		if cc != mem.nil_node_id
			&& !c.collect_simple_block_returns(c.sf.tree.get_node_field_row(cc,
				&ast.slot_block), allow_jsx, mut out) {
			return false
		}
		return c.collect_simple_block_returns(c.sf.tree.get_node_field_row(node,
			&ast.slot_finally_block), allow_jsx, mut out)
	}
	if k in [.for_statement, .for_in_statement, .for_of_statement, .while_statement,
		.do_statement, .labeled_statement] {
		return c.collect_simple_block_returns(c.sf.tree.get_node_field_row(node,
			&ast.slot_statement), allow_jsx, mut out)
	}
	if k == .switch_statement {
		cb := c.sf.tree.get_node_field_row(node, &ast.slot_case_block)
		if cb != mem.nil_node_id {
			for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cb, &ast.slot_clauses)) {
				for st in c.sf.tree.list_slice(c.sf.tree.statements_of(cl)) {
					if !c.collect_simple_block_returns(st, allow_jsx, mut out) {
						return false
					}
				}
			}
		}
		return true
	}
	return true
}

// try_infer_deferred_block_fn_type avoids running full check_function_body (or
// type-checking large JSX return trees) during class member resolution when an
// unannotated block-body function member only has absent/bare returns, pure
// literal returns, or direct JSX returns. Full body checking still runs later
// in check_class_member_item outside resolving_members.
fn (mut c Checker) try_infer_deferred_block_fn_type(fn_node mem.NodeId) mem.TypeId {
	if fn_node == mem.nil_node_id || c.sf.is_js() {
		return mem.nil_type_id
	}
	fk := c.sf.kind(fn_node)
	if fk !in [.arrow_function, .function_expression, .method_declaration] {
		return mem.nil_type_id
	}
	if c.sf.tree.type_of(fn_node) != mem.nil_node_id {
		return mem.nil_type_id
	}
	if c.sf.tree.get_node_field_row(fn_node, &ast.slot_asterisk_token) != mem.nil_node_id {
		return mem.nil_type_id
	}
	body := c.sf.tree.body_of(fn_node)
	if body == mem.nil_node_id || c.sf.kind(body) != .block {
		return mem.nil_type_id
	}
	allow_jsx := !binder.is_async_function(c.sf, fn_node)
	mut ret_types := []mem.TypeId{}
	ok := c.collect_simple_block_returns(body, allow_jsx, mut ret_types)
	if !ok {
		unsafe {
			ret_types.free()
		}
		return mem.nil_type_id
	}
	ret_ty := c.finalize_inferred_block_return_type(fn_node, empty_view[mem.TypeId](),
		ret_types)
	unsafe {
		ret_types.free()
	}
	if ret_ty == mem.nil_type_id {
		return mem.nil_type_id
	}
	sig := c.get_signature_from_declaration_worker(fn_node, empty_view[SignatureParam](),
		ret_ty, true)
	return c.create_function_type_from_sig(sig)
}

@[noinline]
fn (mut c Checker) resolve_iface_deferred_members_slow(ty mem.TypeId, deferred_props []SymbolDecl, deferred_methods []SymbolDecl, mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool) bool {
	mut prop_idx_active := prop_idx_active_in
	if old_ip_pre := c.in_progress_props[ty] {
		unsafe {
			old_ip_pre.free()
		}
	}
	c.in_progress_props[ty] = props.clone()
	for dp in deferred_props {
		prev_sf, prev_bf, prev_idx := c.enter_file(dp.file_id)
		m := dp.node
		init_n := c.sf.tree.initializer_of(m)
		if init_n != mem.nil_node_id && c.sf.kind(init_n) in [.arrow_function, .function_expression] {
			pname := c.sf.tree.name_of(m)
			ptxt := c.get_property_name_text(pname)
			if ptxt != '' {
				atom := c.intern_atom(ptxt)
				mods := c.sf.tree.modifier_flags_of(m)
				stub_ty := c.create_stub_fn_type(init_n)
				prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
					prop_idx_active, make_simple_prop(atom, nil_global_symbol_id, stub_ty,
						pack_prop_flags(c.is_optional_member(m), (mods & ast.mf_readonly) != 0,
							false, false,
							(mods & ast.mf_private) != 0 || binder.is_private_identifier_class_element_declaration(c.sf, m),
							(mods & ast.mf_protected) != 0, (mods & ast.mf_abstract) != 0),
						dp.file_id, m), false)
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	for dm in deferred_methods {
		prev_sf, prev_bf, prev_idx := c.enter_file(dm.file_id)
		m := dm.node
		pname := c.sf.tree.name_of(m)
		ptxt := c.get_property_name_text(pname)
		if ptxt != '' {
			atom := c.intern_atom(ptxt)
			mods := c.sf.tree.modifier_flags_of(m)
			stub_ty := c.create_stub_fn_type(m)
			prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
				prop_idx_active, make_simple_prop(atom, nil_global_symbol_id, stub_ty,
					pack_prop_flags(c.is_optional_member(m), false, true, false,
						(mods & ast.mf_private) != 0 || binder.is_private_identifier_class_element_declaration(c.sf, m),
						(mods & ast.mf_protected) != 0, false), dm.file_id, m), false)
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	if old_ip0 := c.in_progress_props[ty] {
		unsafe {
			old_ip0.free()
		}
	}
	c.in_progress_props[ty] = props.clone()
	mut ip_idx := mem.FlatMapU32{}
	mut ip_idx_active := false
	mut ip_indexed_len := 0
	for dp in deferred_props {
		prev_sf, prev_bf, prev_idx := c.enter_file(dp.file_id)
		m := dp.node
		dp_k := c.sf.kind(m)
		mods := c.sf.tree.modifier_flags_of(m)
		is_priv := (mods & ast.mf_private) != 0
			|| binder.is_private_identifier_class_element_declaration(c.sf, m)
		is_prot := (mods & ast.mf_protected) != 0
		is_ro := (mods & ast.mf_readonly) != 0 || dp_k == .get_accessor
		is_opt := if dp_k == .get_accessor { false } else { c.is_optional_member(m) }
		pname := c.sf.tree.name_of(m)
		if pname != mem.nil_node_id && c.sf.kind(pname) == .computed_property_name {
			c.check_decl_computed_property_name(pname)
		}
		ptxt := c.get_property_name_text(pname)
		if ptxt != '' {
			mkey := node_key(dp.file_id, m)
			if dp_k != .get_accessor {
				c.resolving_type_nodes.set(mkey, 1)
			}
			mut pty := mem.nil_type_id
			if dp_k == .property_declaration && c.sf.tree.type_of(m) == mem.nil_node_id {
				pty = c.try_infer_deferred_block_fn_type(c.sf.tree.initializer_of(m))
			}
			if pty == mem.nil_type_id {
				pty = c.get_type_of_property_or_accessor_decl(m)
			}
			if dp_k != .get_accessor {
				c.resolving_type_nodes.delete(mkey)
			}
			dp_pi := make_simple_prop(c.intern_atom(ptxt), nil_global_symbol_id, pty,
				pack_prop_flags(is_opt, is_ro, false, false, is_priv, is_prot,
					(mods & ast.mf_abstract) != 0), dp.file_id, m)
			prop_idx_active = c.replace_stub_or_upsert_property_info(mut props, mut prop_idx,
				prop_idx_active, dp_pi, false)
			ip_idx_active, ip_indexed_len = c.upsert_in_progress_prop_indexed(ty, dp_pi,
				false, mut ip_idx, ip_idx_active, ip_indexed_len)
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
		if pname != mem.nil_node_id && c.sf.kind(pname) == .computed_property_name {
			c.check_decl_computed_property_name(pname)
		}
		ptxt := c.get_property_name_text(pname)
		if ptxt != '' {
			mut mty := c.try_infer_deferred_block_fn_type(m)
			if mty == mem.nil_type_id {
				sig := c.get_signature_from_declaration(m)
				mty = c.create_function_type_from_sig(sig)
			}
			dm_pi := make_simple_prop(c.intern_atom(ptxt), nil_global_symbol_id, mty,
				pack_prop_flags(is_opt, false, true, false, is_priv, is_prot, false), dm.file_id,
				m)
			prop_idx_active = c.replace_stub_or_upsert_property_info(mut props, mut prop_idx,
				prop_idx_active, dm_pi, true)
			ip_idx_active, ip_indexed_len = c.upsert_in_progress_prop_indexed(ty, dm_pi,
				true, mut ip_idx, ip_idx_active, ip_indexed_len)
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	if ip_idx_active {
		ip_idx.free()
	}
	return prop_idx_active
}

@[noinline]
fn (mut c Checker) resolve_iface_phase1_members(sym_decls []SymbolDecl, canonical_tps []mem.TypeId, rev_iface_sigs bool, mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool, mut calls []mem.SignatureId, mut ctors []mem.SignatureId, mut indices []IndexInfo, mut deferred_props []SymbolDecl, mut deferred_methods []SymbolDecl) (bool, bool) {
	mut prop_idx_active := prop_idx_active_in
	mut has_rev_sig := false
	for di, d in sym_decls {
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		mut decl_tp_mapper := nil_mapper_id
		if di > 0 && canonical_tps.len > 0 {
			d_tps := c.get_type_parameters_of_declaration(d.node)
			if d_tps.len > 0 {
				n_tp := if d_tps.len < canonical_tps.len { d_tps.len } else { canonical_tps.len }
				mut diff_tp := false
				for ti in 0 .. n_tp {
					if d_tps[ti] != canonical_tps[ti] {
						diff_tp = true
						break
					}
				}
				if diff_tp {
					decl_tp_mapper = c.store.create_type_mapper(d_tps[..n_tp], canonical_tps[..n_tp])
				}
			}
		}
		decl_members := c.sf.tree.list_slice(c.sf.tree.members_of(d.node))
		mut bodyless_inst_methods := []mem.AtomId{}
		if c.sf.kind(d.node) in [.class_declaration, .class_expression] && !c.sf.is_declaration_file {
			for m in decl_members {
				if c.sf.kind(m) == .method_declaration && !binder.is_static(c.sf, m)
					&& c.sf.tree.body_of(m) == mem.nil_node_id
					&& (c.sf.tree.modifier_flags_of(m) & (ast.mf_abstract | ast.mf_ambient)) == 0 {
					ptxt := c.get_property_name_text(c.sf.tree.name_of(m))
					if ptxt != '' {
						bodyless_inst_methods << c.intern_atom(ptxt)
					}
				}
			}
		}
		for m in decl_members {
			if binder.is_static(c.sf, m) {
				continue
			}
			mk := c.sf.kind(m)
			if rev_iface_sigs && mk in [.method_signature, .call_signature, .construct_signature] {
				has_rev_sig = true
				continue
			}
			if mk == .method_declaration && bodyless_inst_methods.len > 0
				&& c.sf.tree.body_of(m) != mem.nil_node_id {
				ptxt := c.get_property_name_text(c.sf.tree.name_of(m))
				if ptxt != '' && arr_contains_atom_id(bodyless_inst_methods, c.intern_atom(ptxt)) {
					continue
				}
			}
			mods := c.sf.tree.modifier_flags_of(m)
			is_priv := (mods & ast.mf_private) != 0
				|| binder.is_private_identifier_class_element_declaration(c.sf, m)
			is_prot := (mods & ast.mf_protected) != 0
			is_ro := (mods & ast.mf_readonly) != 0
			is_opt := c.is_optional_member(m)

			match mk {
				.property_signature, .property_declaration {
					init_n := if mk == .property_declaration {
						c.sf.tree.initializer_of(m)
					} else {
						mem.nil_node_id
					}
					is_explicit_ret_fn_prop := init_n != mem.nil_node_id
						&& c.sf.kind(init_n) in [.arrow_function, .function_expression]
						&& c.sf.tree.type_of(init_n) != mem.nil_node_id
					if mk == .property_declaration && c.sf.tree.type_of(m) == mem.nil_node_id
						&& init_n != mem.nil_node_id && !is_explicit_ret_fn_prop {
						deferred_props << SymbolDecl{
							file_id: d.file_id
							node:    m
						}
					} else if is_explicit_ret_fn_prop {
						pname := c.sf.tree.name_of(m)
						if decl_tp_mapper == nil_mapper_id && pname != mem.nil_node_id
							&& c.sf.kind(pname) == .computed_property_name {
							c.check_decl_computed_property_name(pname)
						}
						natom := c.resolve_decl_member_name_atom(pname)
						if natom != mem.empty_atom_id {
							sig := c.get_signature_from_declaration(init_n)
							mut pty := c.create_function_type_from_sig(sig)
							if decl_tp_mapper != nil_mapper_id {
								pty = c.instantiate_type(pty, decl_tp_mapper)
							}
							prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
								prop_idx_active, make_simple_prop(natom, nil_global_symbol_id,
									pty, pack_prop_flags(is_opt, is_ro, false, false, is_priv,
										is_prot, (mods & ast.mf_abstract) != 0), d.file_id,
									m), false)
						}
					} else {
						pname := c.sf.tree.name_of(m)
						if decl_tp_mapper == nil_mapper_id && pname != mem.nil_node_id
							&& c.sf.kind(pname) == .computed_property_name {
							c.check_decl_computed_property_name(pname)
						}
						natom := c.resolve_decl_member_name_atom(pname)
						if natom != mem.empty_atom_id {
							mut pty := c.get_type_of_property_or_accessor_decl(m)
							if decl_tp_mapper != nil_mapper_id {
								pty = c.instantiate_type(pty, decl_tp_mapper)
							}
							if mk == .property_declaration
								&& c.sf.tree.type_of(m) == mem.nil_node_id
								&& init_n == mem.nil_node_id && c.no_implicit_any()
								&& c.flow_depth == 0 && c.can_emit_diag()
								&& (mods & ast.mf_ambient) == 0 && !c.sf.is_declaration_file
								&& c.sf.kind(d.node) in [.class_declaration, .class_expression] {
								pf_tok := c.sf.tree.get_node_field_row(m, &ast.slot_postfix_token)
								has_def_assign := pf_tok != mem.nil_node_id
									&& c.sf.kind(pf_tok) == .exclamation_token
								ptxt_7008 := c.get_property_name_text(pname)
								if !has_def_assign && ptxt_7008 != ''
									&& !c.is_prop_assigned_in_constructor(decl_members, ptxt_7008) {
									npos := c.sf.pos(pname)
									mut has_7008 := false
									for ed in c.file_diagnostics {
										if ed.code == 7008 && ed.start == npos {
											has_7008 = true
											break
										}
									}
									if !has_7008 {
										c.error_at_node(pname, 7008, ptxt_7008.clone(),
											'any')
									}
								}
							}
							prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
								prop_idx_active, make_simple_prop(natom, nil_global_symbol_id,
									pty, pack_prop_flags(is_opt, is_ro, false, false, is_priv,
										is_prot, (mods & ast.mf_abstract) != 0), d.file_id,
									m), false)
						}
					}
				}
				.method_signature, .method_declaration {
					if mk == .method_declaration
						&& ((c.sf.tree.type_of(m) == mem.nil_node_id
							&& c.sf.tree.body_of(m) != mem.nil_node_id)
							|| c.has_untyped_param_init(m)) {
						deferred_methods << SymbolDecl{
							file_id: d.file_id
							node:    m
						}
					} else {
						pname := c.sf.tree.name_of(m)
						if decl_tp_mapper == nil_mapper_id && pname != mem.nil_node_id
							&& c.sf.kind(pname) == .computed_property_name {
							c.check_decl_computed_property_name(pname)
						}
						natom := c.resolve_decl_member_name_atom(pname)
						if natom != mem.empty_atom_id {
							mut sig := c.get_signature_from_declaration(m)
							if decl_tp_mapper != nil_mapper_id {
								sig = c.materialize_if_rest_shell(c.instantiate_sig_expr_noinline(sig,
									decl_tp_mapper))
							}
							mty := c.create_function_type_from_sig(sig)
							prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
								prop_idx_active, make_simple_prop(natom, nil_global_symbol_id,
									mty, pack_prop_flags(is_opt, false, true, false, is_priv,
										is_prot, (mods & ast.mf_abstract) != 0), d.file_id,
									m), true)
						}
					}
				}
				.get_accessor, .set_accessor {
					if mk == .get_accessor && c.sf.tree.type_of(m) == mem.nil_node_id
						&& c.sf.tree.body_of(m) != mem.nil_node_id {
						deferred_props << SymbolDecl{
							file_id: d.file_id
							node:    m
						}
					} else {
						pname := c.sf.tree.name_of(m)
						if decl_tp_mapper == nil_mapper_id && pname != mem.nil_node_id
							&& c.sf.kind(pname) == .computed_property_name {
							c.check_decl_computed_property_name(pname)
						}
						natom := c.resolve_decl_member_name_atom(pname)
						if natom != mem.empty_atom_id {
							pty := c.get_type_of_property_or_accessor_decl(m)
							prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
								prop_idx_active, make_simple_prop(natom, nil_global_symbol_id,
									pty, pack_prop_flags(false, mk == .get_accessor, false,
										false, is_priv, is_prot, (mods & ast.mf_abstract) != 0),
									d.file_id, m), false)
						}
					}
				}
				.call_signature {
					mut cs := c.get_signature_from_declaration(m)
					if decl_tp_mapper != nil_mapper_id {
						cs = c.materialize_if_rest_shell(c.instantiate_sig_expr_noinline(cs,
							decl_tp_mapper))
					}
					calls << cs
				}
				.construct_signature {
					c.maybe_report_implicit_any_construct_sig(m)
					mut raw_cs := c.get_signature_from_declaration(m)
					if decl_tp_mapper != nil_mapper_id {
						raw_cs = c.instantiate_sig_expr_noinline(raw_cs, decl_tp_mapper)
					}
					raw_cs = c.materialize_signature(raw_cs)
					mut sig := *c.store.get_sig(raw_cs)
					sig.kind = .construct
					ctors << c.store.alloc_signature(sig)
				}
				.index_signature {
					mut ix := c.get_index_info_from_node(m)
					if decl_tp_mapper != nil_mapper_id {
						ix = IndexInfo{
							key_type:    c.instantiate_type(ix.key_type, decl_tp_mapper)
							value_type:  c.instantiate_type(ix.value_type, decl_tp_mapper)
							is_readonly: ix.is_readonly
							decl_file:   ix.decl_file
							decl_node:   ix.decl_node
						}
					}
					indices << ix
				}
				.constructor {
					for p in c.sf.tree.list_slice(c.sf.tree.parameters_of(m)) {
						if binder.has_syntactic_modifier(c.sf, p, ast.mf_parameter_property_modifier) {
							p_mods := c.sf.tree.modifier_flags_of(p)
							pname := c.sf.tree.name_of(p)
							ptxt := c.sf.tree.text_of(pname)
							if ptxt != '' {
								pty := c.get_type_of_property_or_accessor_decl(p)
								prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
									prop_idx_active, make_simple_prop(c.intern_atom(ptxt),
										nil_global_symbol_id, pty, pack_prop_flags(false,
											(p_mods & ast.mf_readonly) != 0, false, false,
											(p_mods & ast.mf_private) != 0,
											(p_mods & ast.mf_protected) != 0, false), d.file_id,
										d.node), false)
							}
						}
					}
				}
				else {}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
		unsafe {
			bodyless_inst_methods.free()
		}
	}
	return prop_idx_active, has_rev_sig
}

struct JsSynthProp {
	atom      mem.AtomId
	file_id   mem.FileId
	decl_node mem.NodeId
mut:
	types     []mem.TypeId
	has_jsdoc bool
}

fn (mut c Checker) resolve_simple_jsdoc_type(loc mem.NodeId, raw string) mem.TypeId {
	s := raw.trim_space()
	if s.len == 0 {
		return mem.nil_type_id
	}
	if s.starts_with('(') && s.ends_with(')') && s.len >= 2 {
		mut depth := 0
		mut wraps_all := true
		for i in 0 .. s.len - 1 {
			ch := s[i]
			if ch == `(` {
				depth++
			} else if ch == `)` {
				depth--
				if depth == 0 {
					wraps_all = false
					break
				}
			}
		}
		if wraps_all {
			return c.resolve_simple_jsdoc_type(loc, s[1..s.len - 1])
		}
	}
	mut paren := 0
	mut angle := 0
	mut brace := 0
	mut parts := []mem.TypeId{}
	mut start := 0
	mut saw_pipe := false
	for i in 0 .. s.len {
		match s[i] {
			`(` { paren++ }
			`)` { paren-- }
			`<` { angle++ }
			`>` { angle-- }
			`{` { brace++ }
			`}` { brace-- }
			`|` {
				if paren == 0 && angle == 0 && brace == 0 {
					saw_pipe = true
					pt := c.resolve_simple_jsdoc_type(loc, s[start..i])
					if pt == mem.nil_type_id {
						unsafe {
							parts.free()
						}
						return mem.nil_type_id
					}
					parts << pt
					start = i + 1
				}
			}
			else {}
		}
	}
	if saw_pipe {
		pt := c.resolve_simple_jsdoc_type(loc, s[start..])
		if pt == mem.nil_type_id {
			unsafe {
				parts.free()
			}
			return mem.nil_type_id
		}
		parts << pt
		res := c.get_union_type(parts)
		unsafe {
			parts.free()
		}
		return res
	}
	unsafe {
		parts.free()
	}
	if s.ends_with('[]') {
		elem := c.resolve_simple_jsdoc_type(loc, s[..s.len - 2])
		if elem != mem.nil_type_id {
			return c.create_array_type(elem, false)
		}
		return mem.nil_type_id
	}
	match s {
		'number' { return c.store.number_type }
		'string' { return c.store.string_type }
		'boolean' { return c.store.boolean_type }
		'any', '*' { return c.store.any_type }
		'unknown' { return c.store.unknown_type }
		'void' { return c.store.void_type }
		'undefined' { return c.store.undefined_type }
		'null' { return c.store.null_type }
		'never' { return c.store.never_type }
		'object' { return c.store.non_primitive_type }
		'bigint' { return c.store.big_int_type }
		'symbol' { return c.store.es_symbol_type }
		'true' { return c.store.true_type }
		'false' { return c.store.false_type }
		else {}
	}
	mut is_ident := true
	for i in 0 .. s.len {
		ch := s[i]
		if !((ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`) || ch == `_` || ch == `$`
			|| (i > 0 && ch >= `0` && ch <= `9`)) {
			is_ident = false
			break
		}
	}
	if is_ident {
		sym_id := c.resolve_name_atom(loc, c.intern_atom(s), binder.sym_type)
		if sym_id != nil_global_symbol_id {
			return c.get_declared_type_of_symbol(sym_id)
		}
	}
	return mem.nil_type_id
}

fn (mut c Checker) try_get_leading_jsdoc_type(js_text string, node mem.NodeId) mem.TypeId {
	if js_text.len == 0 {
		return mem.nil_type_id
	}
	mut anchor := node
	for {
		p := c.sf.tree.parent(anchor)
		if p != mem.nil_node_id && c.sf.kind(p) in [.parenthesized_expression, .expression_statement] {
			anchor = p
			continue
		}
		break
	}
	npos := int(c.sf.pos(anchor))
	if npos < 0 || npos > js_text.len {
		return mem.nil_type_id
	}
	mut nend := int(c.sf.end(node))
	if nend > js_text.len {
		nend = js_text.len
	}
	// Walk leading trivia in [npos..nend] up to the first non-trivia token (`this`)
	// because Kestrel node positions include leading trivia.
	mut block := ''
	mut s := npos
	for s < nend {
		ch := js_text[s]
		if ch == ` ` || ch == `\t` || ch == `\n` || ch == `\r` {
			s++
			continue
		}
		if ch == `/` && s + 1 < nend && js_text[s + 1] == `/` {
			s += 2
			for s < nend && js_text[s] != `\n` {
				s++
			}
			continue
		}
		if ch == `/` && s + 1 < nend && js_text[s + 1] == `*` {
			is_jsdoc := s + 2 < nend && js_text[s + 2] == `*` && (s + 3 >= nend
				|| js_text[s + 3] != `/`)
			close_rel := js_text[s + 2..nend].index('*/') or { break }
			if is_jsdoc {
				block = js_text[s + 3..s + 2 + close_rel]
			}
			s = s + 2 + close_rel + 2
			continue
		}
		break
	}
	if block.len == 0 {
		mut i := npos - 1
		for i >= 0 && (js_text[i] == ` ` || js_text[i] == `\t` || js_text[i] == `\n`
			|| js_text[i] == `\r`) {
			i--
		}
		if i >= 4 && js_text[i] == `/` && js_text[i - 1] == `*` {
			close_pos := i - 1
			open_pos := js_text[..close_pos].last_index('/**') or { -1 }
			if open_pos >= 0 {
				block = js_text[open_pos + 3..close_pos]
			}
		}
	}
	if block.len == 0 {
		return mem.nil_type_id
	}
	tag_idx := block.index('@type') or { return mem.nil_type_id }
	mut p := tag_idx + 5
	for p < block.len && (block[p] == ` ` || block[p] == `\t` || block[p] == `\n`
		|| block[p] == `\r`) {
		p++
	}
	if p >= block.len || block[p] != `{` {
		return mem.nil_type_id
	}
	p++
	type_start := p
	mut depth := 1
	for p < block.len && depth > 0 {
		if block[p] == `{` {
			depth++
		} else if block[p] == `}` {
			depth--
		}
		if depth > 0 {
			p++
		}
	}
	if depth != 0 {
		return mem.nil_type_id
	}
	return c.resolve_simple_jsdoc_type(node, block[type_start..p])
}

fn (c &Checker) props_contains_atom(props []PropertyInfo, prop_idx &mem.FlatMapU32, prop_idx_active bool, atom mem.AtomId) bool {
	if prop_idx_active {
		return prop_idx.contains(u32(atom))
	}
	for op in props {
		if op.name_atom == atom {
			return true
		}
	}
	return false
}

fn (mut c Checker) collect_js_this_prop_assignments(js_text string, node mem.NodeId, jsdoc_only bool, props []PropertyInfo, prop_idx &mem.FlatMapU32, prop_idx_active bool, mut synth []JsSynthProp) {
	if node == mem.nil_node_id {
		return
	}
	k := c.sf.kind(node)
	match k {
		.function_declaration, .function_expression, .class_declaration, .class_expression,
		.method_declaration, .get_accessor, .set_accessor {
			return
		}
		.binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
			rhs := c.sf.tree.get_node_field_row(node, &ast.slot_right)
			if op == .equals_token {
				lhs := binder.skip_parentheses(c.sf, c.sf.tree.get_node_field_row(node,
					&ast.slot_left))
				if c.sf.kind(lhs) == .property_access_expression
					&& c.sf.kind(binder.skip_parentheses(c.sf, c.sf.tree.expression_of(lhs))) == .this_keyword {
					pname_n := c.sf.tree.name_of(lhs)
					if c.sf.kind(pname_n) == .identifier {
						mut atom := c.sf.tree.identifier_atom(pname_n)
						if atom == mem.empty_atom_id {
							atom = c.intern_atom(c.sf.tree.identifier_text(pname_n))
						}
						if atom != mem.empty_atom_id
							&& !c.props_contains_atom(props, prop_idx, prop_idx_active, atom) {
							jty := c.try_get_leading_jsdoc_type(js_text, node)
							if jty != mem.nil_type_id || !jsdoc_only {
								pty := if jty != mem.nil_type_id {
									jty
								} else {
									raw_rhs := c.check_expression(rhs)
									if (c.store.flags(raw_rhs) & (tf_null | tf_undefined)) != 0 {
										raw_rhs
									} else {
										c.get_widened_type(raw_rhs)
									}
								}
								mut idx := -1
								for si in 0 .. synth.len {
									if synth[si].atom == atom {
										idx = si
										break
									}
								}
								if idx < 0 {
									synth << JsSynthProp{
										atom:      atom
										file_id:   c.sf.file_id
										decl_node: lhs
										types:     [pty]
										has_jsdoc: jty != mem.nil_type_id
									}
								} else {
									if jty != mem.nil_type_id {
										synth[idx].has_jsdoc = true
										synth[idx].types.clear()
										synth[idx].types << jty
									} else if !synth[idx].has_jsdoc {
										synth[idx].types << pty
									}
								}
							}
						}
					}
				}
			} else {
				c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
					&ast.slot_left), jsdoc_only, props, prop_idx, prop_idx_active,
					mut synth)
			}
			c.collect_js_this_prop_assignments(js_text, rhs, jsdoc_only, props, prop_idx,
				prop_idx_active, mut synth)
		}
		.block {
			for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
				c.collect_js_this_prop_assignments(js_text, st, jsdoc_only, props, prop_idx,
					prop_idx_active, mut synth)
			}
		}
		.expression_statement, .parenthesized_expression {
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.expression_of(node),
				jsdoc_only, props, prop_idx, prop_idx_active, mut synth)
		}
		.if_statement {
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
				&ast.slot_then_statement), jsdoc_only, props, prop_idx, prop_idx_active,
				mut synth)
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
				&ast.slot_else_statement), jsdoc_only, props, prop_idx, prop_idx_active,
				mut synth)
		}
		.try_statement {
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
				&ast.slot_try_block), jsdoc_only, props, prop_idx, prop_idx_active,
				mut synth)
			cc := c.sf.tree.get_node_field_row(node, &ast.slot_catch_clause)
			if cc != mem.nil_node_id {
				c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(cc,
					&ast.slot_block), jsdoc_only, props, prop_idx, prop_idx_active,
					mut synth)
			}
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
				&ast.slot_finally_block), jsdoc_only, props, prop_idx, prop_idx_active,
				mut synth)
		}
		.for_statement, .for_in_statement, .for_of_statement, .while_statement, .do_statement,
		.labeled_statement {
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
				&ast.slot_statement), jsdoc_only, props, prop_idx, prop_idx_active,
				mut synth)
		}
		.switch_statement {
			cb := c.sf.tree.get_node_field_row(node, &ast.slot_case_block)
			if cb != mem.nil_node_id {
				for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cb, &ast.slot_clauses)) {
					for st in c.sf.tree.list_slice(c.sf.tree.statements_of(cl)) {
						c.collect_js_this_prop_assignments(js_text, st, jsdoc_only, props,
							prop_idx, prop_idx_active, mut synth)
					}
				}
			}
		}
		.conditional_expression {
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
				&ast.slot_when_true), jsdoc_only, props, prop_idx, prop_idx_active,
				mut synth)
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.get_node_field_row(node,
				&ast.slot_when_false), jsdoc_only, props, prop_idx, prop_idx_active,
				mut synth)
		}
		.arrow_function {
			c.collect_js_this_prop_assignments(js_text, c.sf.tree.body_of(node), jsdoc_only,
				props, prop_idx, prop_idx_active, mut synth)
		}
		else {}
	}
}

@[noinline]
fn (mut c Checker) synthesize_js_class_instance_props_slow(ty mem.TypeId, sym_decls []SymbolDecl, mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool) bool {
	mut prop_idx_active := prop_idx_active_in
	prev_sup := c.suppress_errors
	prev_hit := c.suppressed_diag_hit
	c.suppress_errors = true
	mut synth := []JsSynthProp{}
	for d in sym_decls {
		dsf := c.env.source_file(d.file_id)
		if isnil(dsf) || !dsf.is_js() || dsf.is_declaration_file {
			continue
		}
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		mut loaded_text := ''
		mut js_text := c.sf.text
		if js_text.len == 0 {
			disk_p := if c.sf.path.len > 0 { c.sf.path } else { c.sf.file_name }
			if disk_p.len > 0 {
				loaded_text = os.read_file(disk_p) or { '' }
				js_text = loaded_text
			}
		}
		for m in c.sf.tree.list_slice(c.sf.tree.members_of(d.node)) {
			if binder.is_static(c.sf, m) {
				continue
			}
			mk := c.sf.kind(m)
			body := c.sf.tree.body_of(m)
			if body == mem.nil_node_id {
				continue
			}
			if mk == .constructor {
				c.collect_js_this_prop_assignments(js_text, body, false, props, &prop_idx,
					prop_idx_active, mut synth)
			} else if mk == .method_declaration {
				c.collect_js_this_prop_assignments(js_text, body, true, props, &prop_idx,
					prop_idx_active, mut synth)
			}
		}
		if loaded_text.len > 0 {
			unsafe {
				loaded_text.free()
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	c.suppress_errors = prev_sup
	c.suppressed_diag_hit = prev_hit
	strict_null := c.strict_null_checks()
	for sp in synth {
		mut pty := if sp.types.len == 1 {
			sp.types[0]
		} else {
			c.get_union_type(sp.types)
		}
		if !sp.has_jsdoc && !strict_null {
			nn := c.get_non_nullable_type(pty)
			pty = if (c.store.flags(nn) & tf_never) != 0 { c.store.any_type } else { nn }
		}
		pi := make_simple_prop(sp.atom, nil_global_symbol_id, pty, pack_prop_flags(false,
			false, false, false, false, false, false), sp.file_id, sp.decl_node)
		prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx, prop_idx_active,
			pi, false)
	}
	for mut sp in synth {
		unsafe {
			sp.types.free()
		}
	}
	unsafe {
		synth.free()
	}
	_ = ty
	return prop_idx_active
}

@[noinline]
fn (mut c Checker) resolve_interface_or_class_members(ty mem.TypeId, sym_id GlobalSymbolId) &ResolvedMembers {
	if sym_id == nil_global_symbol_id {
		return c.store.publish_members(ty, empty_view[PropertyInfo](), empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), empty_view[IndexInfo]())
	}
	sym := c.env.get_symbol_compact(sym_id)
	if sym.is_builtin {
		return c.resolve_builtin_interface_members(ty, c.atom_text(sym.name_atom))
	}
	if c.resolving_members.contains(u64(ty)) {
		c.def_cycle_seq++
		c.rules.note_cycle()
		partial := if c.in_progress_props.len > 0 {
			c.in_progress_props[ty] or { empty_view[PropertyInfo]() }
		} else {
			empty_view[PropertyInfo]()
		}
		return c.store.alloc_temp_members_for_cycle(partial)
	}
	limit0 := c.rules.limit_seq
	decl_cnt_rm := c.env.symbol_decl_count(sym_id)
	mut s_decls := [8]SymbolDecl{}
	mut h_decls := []SymbolDecl{}
	if decl_cnt_rm > 8 {
		c.env.symbol_decls_into(sym_id, mut h_decls)
	} else {
		for di in 0 .. decl_cnt_rm {
			if dm := c.env.symbol_decl_at(sym_id, di) {
				s_decls[di] = dm
			}
		}
	}
	sym_decls := if decl_cnt_rm == 0 {
		empty_view[SymbolDecl]()
	} else if decl_cnt_rm <= 8 {
		ptr_view(unsafe { &s_decls[0] }, decl_cnt_rm)
	} else {
		h_decls
	}
	mut own_props_cap := 0
	mut has_heritage_rm := false
	for d in sym_decls {
		dsf := c.env.source_file(d.file_id)
		if !isnil(dsf) {
			ml := dsf.tree.members_of(d.node)
			if ml != mem.nil_node_list_id {
				own_props_cap += dsf.tree.list_len(ml)
			}
			hl := dsf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)
			if hl != mem.nil_node_list_id && dsf.tree.list_len(hl) > 0 {
				has_heritage_rm = true
			}
		}
	}
	mut rm_fw_claimed := false
	mut rm_fw_ptr := unsafe { &FactsInWork(nil) }
	rm_fact := u64(ty) | (u64(1) << 38)
	rm_count := c.resolving_members.count()
	want_rm_fw := (rm_count == 0 && (own_props_cap >= 8 || sym_decls.len >= 2 || has_heritage_rm))
		|| (rm_count > 0 && rm_count <= 4 && (own_props_cap >= 16 || sym_decls.len >= 2))
	if c.store.shared && !isnil(c.shared_sym_types) && c.shared_sym_types.tags[0] != 0
		&& c.worker_id >= 0 && c.worker_id < 64 && !c.is_part_worker && !c.in_variance_probe
		&& want_rm_fw {
		rm_fw_ptr = unsafe { &FactsInWork(voidptr(c.shared_sym_types.tags[0])) }
		rm_fw_claimed = rm_fw_ptr.begin(rm_fact, u64(c.worker_id + 1) << 40, c.cancel)
		mid2 := c.store.get_members_id(ty)
		if mid2 != 0 {
			if rm_fw_claimed {
				rm_fw_ptr.end(rm_fact, false)
			}
			if decl_cnt_rm > 8 {
				unsafe {
					h_decls.free()
				}
			}
			return c.store.members.get(mid2)
		}
	}
	c.resolving_members.set(u64(ty), 1)
	mut base_props := []PropertyInfo{}
	mut base_calls := []mem.SignatureId{}
	mut base_ctors := []mem.SignatureId{}
	mut props := if own_props_cap > 0 {
		[]PropertyInfo{cap: own_props_cap}
	} else {
		[]PropertyInfo{}
	}
	mut prop_idx := mem.FlatMapU32{}
	mut prop_idx_active := false
	mut calls := []mem.SignatureId{}
	mut ctors := []mem.SignatureId{}
	mut base_indices := []IndexInfo{}
	mut indices := []IndexInfo{}
	mut deferred_props := []SymbolDecl{}
	mut deferred_methods := []SymbolDecl{}

	// First inherit from base classes / extended interfaces
	canonical_tps := c.get_type_parameters_of_type(ty)
	incomplete_base := c.resolve_iface_heritage_slow(ty, sym_decls, canonical_tps, mut base_props,
		mut base_calls, mut base_ctors, mut base_indices)
	// Phase 1: Own annotated fields, accessors, parameter properties, signatures, and explicitly typed methods
	if base_props.len > 0 {
		c.in_progress_props[ty] = base_props.clone()
	}
	rev_iface_sigs := (sym.flags & binder.sym_interface) != 0
		&& (sym.flags & binder.sym_class) == 0 && sym_decls.len > 1
	mut has_rev_sig := false
	prop_idx_active, has_rev_sig = c.resolve_iface_phase1_members(sym_decls, canonical_tps,
		rev_iface_sigs, mut props, mut prop_idx, prop_idx_active, mut calls, mut ctors,
		mut indices, mut deferred_props, mut deferred_methods)
	if rev_iface_sigs && has_rev_sig {
		prop_idx_active = c.resolve_iface_rev_sigs_slow(sym_decls, canonical_tps, mut props,
			mut prop_idx, prop_idx_active, mut calls, mut ctors)
	}

	// Merge non-shadowed inherited properties before Phase 2 so `this.<baseProp>` resolves
	if base_props.len > 0 {
		if !prop_idx_active && props.len + base_props.len >= 16 {
			cap_m := if (props.len + base_props.len) * 2 < 64 {
				64
			} else {
				(props.len + base_props.len) * 2
			}
			prop_idx = mem.new_flat_map_u32(cap_m)
			prop_idx_active = true
			for i, op in props {
				if op.name_atom != mem.empty_atom_id && !prop_idx.contains(u32(op.name_atom)) {
					prop_idx.set(u32(op.name_atom), u32(i))
				}
			}
		}
		for bp in base_props {
			if prop_idx_active {
				if bp.name_atom != mem.empty_atom_id {
					if !prop_idx.contains(u32(bp.name_atom)) {
						prop_idx.set(u32(bp.name_atom), u32(props.len))
						props << bp
					}
				} else {
					props << bp
				}
			} else {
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
		}
	}

	// Own call/construct/index signatures take precedence over inherited signatures (`ExpectStatic`, `NodeListOf` etc.)
	for bs in base_calls {
		calls << bs
	}
	for bcs in base_ctors {
		ctors << bcs
	}
	for bi in base_indices {
		mut shadowed_ix := false
		for oi in indices {
			if oi.key_type == bi.key_type {
				shadowed_ix = true
				break
			}
		}
		if !shadowed_ix {
			indices << bi
		}
	}

	// Publish in-progress props so Phase 2 unannotated field initializers & method bodies (`this.props`, `this.state`, `delay = this.defaultDelay`) resolve cleanly.
	// Pre-seed callable stubs for unannotated arrow/method members so forward references (e.g. `render()` calling `this.isFileDropEnabled()` or `this.triggerRender()`) resolve regardless of declaration order.
	has_deferred := deferred_props.len > 0 || deferred_methods.len > 0
	if has_deferred {
		prop_idx_active = c.resolve_iface_deferred_members_slow(ty, deferred_props, deferred_methods,
			mut props, mut prop_idx, prop_idx_active)
	}
	if (sym.flags & binder.sym_class) != 0 {
		mut has_js_decl := false
		for d in sym_decls {
			dsf := c.env.source_file(d.file_id)
			if !isnil(dsf) && dsf.is_js() && !dsf.is_declaration_file {
				has_js_decl = true
				break
			}
		}
		if has_js_decl {
			prop_idx_active = c.synthesize_js_class_instance_props_slow(ty, sym_decls,
				mut props, mut prop_idx, prop_idx_active)
		}
	}

	if prop_idx_active {
		prop_idx.free()
	}
	if old_ip := c.in_progress_props[ty] {
		unsafe {
			old_ip.free()
		}
	}
	c.in_progress_props.delete(ty)
	c.resolving_members.delete(u64(ty))
	mut has_unshared_tp := false
	if !isnil(c.shared_sym_types) && canonical_tps.len > 0 {
		for tp in canonical_tps {
			tp_sym := c.store.get(tp).symbol
			if tp_sym == nil_global_symbol_id
				|| c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, tp_sym) != u64(tp) {
				has_unshared_tp = true
				break
			}
		}
	}
	mut res_rm := unsafe { &ResolvedMembers(nil) }
	if has_unshared_tp || c.rules.limit_seq != limit0
		|| (incomplete_base && c.resolving_members.count() > 0) {
		if !has_unshared_tp {
			existing_mid := c.store.get_members_id(ty)
			if existing_mid != 0 {
				res_rm = c.store.members.get(existing_mid)
				if rm_fw_claimed {
					rm_fw_ptr.end(rm_fact, false)
				}
			} else {
				res_rm = c.store.alloc_temp_members_for_cycle_full(props, calls, ctors, indices)
				if rm_fw_claimed {
					rm_fw_ptr.end(rm_fact, c.rules.limit_seq != limit0)
				}
			}
		} else {
			res_rm = c.store.alloc_temp_members_for_cycle_full(props, calls, ctors, indices)
			if rm_fw_claimed {
				if c.rules.limit_seq != limit0 {
					rm_fw_ptr.end(rm_fact, true)
				} else {
					rm_fw_ptr.end_transient(rm_fact)
				}
			}
		}
	} else {
		res_rm = c.store.publish_members(ty, props, calls, ctors, indices)
		if rm_fw_claimed {
			rm_fw_ptr.end(rm_fact, false)
		}
	}
	unsafe {
		if decl_cnt_rm > 8 {
			h_decls.free()
		}
		base_props.free()
		base_calls.free()
		base_ctors.free()
		base_indices.free()
		props.free()
		calls.free()
		ctors.free()
		indices.free()
		deferred_props.free()
		deferred_methods.free()
	}
	return res_rm
}

fn (c &Checker) has_untyped_param_init(decl mem.NodeId) bool {
	params_id := c.sf.tree.parameters_of(decl)
	n := c.sf.tree.list_len(params_id)
	for i in 0 .. n {
		pn := c.sf.tree.list_at(params_id, i)
		pv := c.sf.tree.as_parameter_decl(pn)
		if pv.type_node == mem.nil_node_id && pv.initializer != mem.nil_node_id {
			return true
		}
	}
	return false
}

fn (mut c Checker) create_stub_fn_type(fn_node mem.NodeId) mem.TypeId {
	sig := c.get_signature_from_declaration_worker(fn_node, empty_view[SignatureParam](),
		c.store.any_type, true)
	return c.create_function_type_from_sig(sig)
}

fn (mut c Checker) upsert_in_progress_prop_indexed(ty mem.TypeId, p PropertyInfo, merge_methods bool, mut ip_idx mem.FlatMapU32, ip_idx_active_in bool, ip_indexed_len_in int) (bool, int) {
	mut ip := c.in_progress_props[ty] or { return ip_idx_active_in, ip_indexed_len_in }
	mut ip_idx_active := ip_idx_active_in
	mut ip_indexed_len := ip_indexed_len_in
	if !ip_idx_active && ip.len > 8 {
		cap_m := if ip.len * 2 < 64 { 64 } else { ip.len * 2 }
		ip_idx = mem.new_flat_map_u32(cap_m)
		ip_idx_active = true
		for i, ep in ip {
			if ep.name_atom != mem.empty_atom_id && !ip_idx.contains(u32(ep.name_atom)) {
				ip_idx.set(u32(ep.name_atom), u32(i))
			}
		}
		ip_indexed_len = ip.len
	} else if ip_idx_active && ip.len > ip_indexed_len {
		for i := ip_indexed_len; i < ip.len; i++ {
			ep := ip[i]
			if ep.name_atom != mem.empty_atom_id && !ip_idx.contains(u32(ep.name_atom)) {
				ip_idx.set(u32(ep.name_atom), u32(i))
			}
		}
		ip_indexed_len = ip.len
	}
	p_dn := c.store.prop_decl_node(p)
	if ip_idx_active && p.name_atom != mem.empty_atom_id {
		if existing_i := ip_idx.get(u32(p.name_atom)) {
			i := int(existing_i)
			if i < ip.len && ip[i].name_atom == p.name_atom {
				if p_dn != mem.nil_node_id && ip[i].decl_file() == p.decl_file()
					&& c.store.prop_decl_node(ip[i]) == p_dn {
					ip[i] = p
					return ip_idx_active, ip_indexed_len
				}
				if merge_methods && ip[i].is_method() && p.is_method() {
					sigs := c.get_call_signatures_of_type(ip[i].prop_type)
					new_sigs := c.get_call_signatures_of_type(p.prop_type)
					mty := c.merge_method_signatures(sigs, new_sigs)
					if mty != mem.nil_type_id {
						mut ip2 := c.in_progress_props[ty] or {
							return ip_idx_active, ip_indexed_len
						}
						if i < ip2.len {
							ip2[i] = c.store.with_prop_types(ip2[i], mty, mty)
						}
					}
					return ip_idx_active, ip_indexed_len
				}
				if !ip[i].is_method() && !p.is_method()
					&& ip[i].is_readonly() != p.is_readonly() {
					ip[i].set_readonly(false)
					if p.is_readonly() && c.is_get_accessor_prop_decl(p) {
						ip[i].set_private(p.is_private())
						ip[i].set_protected(p.is_protected())
					}
					mut pt := ip[i].prop_type
					if pt == c.store.any_type && p.prop_type != c.store.any_type {
						pt = p.prop_type
					}
					p_wt := c.store.prop_write_type(p)
					wt := if p_wt != mem.nil_type_id { p_wt } else { pt }
					ip[i] = c.store.with_prop_types(ip[i], pt, wt)
					return ip_idx_active, ip_indexed_len
				}
				ip[i] = p
				return ip_idx_active, ip_indexed_len
			}
		}
		ip_idx.set(u32(p.name_atom), u32(ip.len))
		ip << p
		ip_indexed_len = ip.len
		c.in_progress_props[ty] = ip
		return ip_idx_active, ip_indexed_len
	}
	if p.name_atom != mem.empty_atom_id && p_dn != mem.nil_node_id {
		for i in 0 .. ip.len {
			if ip[i].name_atom == p.name_atom && ip[i].decl_file() == p.decl_file()
				&& c.store.prop_decl_node(ip[i]) == p_dn {
				ip[i] = p
				return ip_idx_active, ip_indexed_len
			}
		}
	}
	c.upsert_property_info_mode(mut ip, p, merge_methods)
	c.in_progress_props[ty] = ip
	return ip_idx_active, ip_indexed_len
}

fn (mut c Checker) upsert_in_progress_prop(ty mem.TypeId, p PropertyInfo, merge_methods bool) {
	mut ip := c.in_progress_props[ty] or { return }
	p_dn := c.store.prop_decl_node(p)
	if p.name_atom != mem.empty_atom_id && p_dn != mem.nil_node_id {
		for i in 0 .. ip.len {
			if ip[i].name_atom == p.name_atom && ip[i].decl_file() == p.decl_file()
				&& c.store.prop_decl_node(ip[i]) == p_dn {
				ip[i] = p
				c.in_progress_props[ty] = ip
				return
			}
		}
	}
	c.upsert_property_info_mode(mut ip, p, merge_methods)
	c.in_progress_props[ty] = ip
}

fn (mut c Checker) replace_stub_or_upsert_property_info(mut props []PropertyInfo, mut prop_idx mem.FlatMapU32, prop_idx_active_in bool, p PropertyInfo, merge_methods bool) bool {
	p_dn := c.store.prop_decl_node(p)
	if p.name_atom != mem.empty_atom_id && p_dn != mem.nil_node_id {
		if prop_idx_active_in {
			if existing_i := prop_idx.get(u32(p.name_atom)) {
				i := int(existing_i)
				if props[i].decl_file() == p.decl_file() && c.store.prop_decl_node(props[i]) == p_dn {
					props[i] = p
					return prop_idx_active_in
				}
			}
		} else {
			for i in 0 .. props.len {
				if props[i].name_atom == p.name_atom && props[i].decl_file() == p.decl_file()
					&& c.store.prop_decl_node(props[i]) == p_dn {
					props[i] = p
					return prop_idx_active_in
				}
			}
		}
	}
	return c.upsert_property_info_indexed(mut props, mut prop_idx, prop_idx_active_in, p, merge_methods)
}

fn (mut c Checker) get_or_init_builtin_arr_fns() (mem.TypeId, mem.TypeId, mem.TypeId) {
	mut join_fn := mem.TypeId(stdatomic.load_u64(&c.store.builtin_arr_join_fn))
	if join_fn == mem.nil_type_id {
		sig := c.alloc_simple_sig([
			new_signature_param(c.intern_atom('sep'), c.store.string_type, true, false),
		], c.store.string_type)
		cand := c.create_function_type_from_sig(sig)
		if stdatomic.compare_and_swap_u64(&c.store.builtin_arr_join_fn, 0, u64(cand)) {
			join_fn = cand
		} else {
			join_fn = mem.TypeId(stdatomic.load_u64(&c.store.builtin_arr_join_fn))
		}
	}
	mut map_fn := mem.TypeId(stdatomic.load_u64(&c.store.builtin_arr_map_fn))
	if map_fn == mem.nil_type_id {
		sig := c.alloc_simple_sig([
			new_signature_param(c.intern_atom('cb'), c.store.any_type, false, false),
		], c.create_array_type(c.store.any_type, false))
		cand := c.create_function_type_from_sig(sig)
		if stdatomic.compare_and_swap_u64(&c.store.builtin_arr_map_fn, 0, u64(cand)) {
			map_fn = cand
		} else {
			map_fn = mem.TypeId(stdatomic.load_u64(&c.store.builtin_arr_map_fn))
		}
	}
	mut fe_fn := mem.TypeId(stdatomic.load_u64(&c.store.builtin_arr_foreach_fn))
	if fe_fn == mem.nil_type_id {
		sig := c.alloc_simple_sig([
			new_signature_param(c.intern_atom('cb'), c.store.any_type, false, false),
		], c.store.void_type)
		cand := c.create_function_type_from_sig(sig)
		if stdatomic.compare_and_swap_u64(&c.store.builtin_arr_foreach_fn, 0, u64(cand)) {
			fe_fn = cand
		} else {
			fe_fn = mem.TypeId(stdatomic.load_u64(&c.store.builtin_arr_foreach_fn))
		}
	}
	return join_fn, map_fn, fe_fn
}

fn (mut c Checker) resolve_builtin_interface_members(ty mem.TypeId, name string) &ResolvedMembers {
	if name == 'String' {
		cached := stdatomic.load_u64(&c.store.builtin_string_rm_id)
		if cached != 0 {
			return c.store.alias_members(ty, u32(cached))
		}
	} else if name == 'Number' {
		cached := stdatomic.load_u64(&c.store.builtin_number_rm_id)
		if cached != 0 {
			return c.store.alias_members(ty, u32(cached))
		}
	} else if name == 'Promise' || name == 'PromiseLike' {
		cached := stdatomic.load_u64(&c.store.builtin_promise_rm_id)
		if cached != 0 {
			return c.store.alias_members(ty, u32(cached))
		}
	}
	mut props := []PropertyInfo{}
	mut indices := []IndexInfo{}
	if name == 'Array' || name == 'ReadonlyArray' || name == 'ArrayLike' {
		tp_list := c.get_type_parameters_of_type(ty)
		elem_ty := if tp_list.len > 0 { tp_list[0] } else { c.store.any_type }
		props << make_simple_prop(c.store.atom_length, nil_global_symbol_id,
			c.store.number_type, if name != 'Array' { prop_flag_readonly } else { u8(0) },
			mem.nil_file_id, mem.nil_node_id)
		if name == 'Array' {
			join_fn, map_fn, fe_fn := c.get_or_init_builtin_arr_fns()
			push_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('items'),
				elem_ty, false, true)], c.store.number_type)
			props << new_property_info(c.intern_atom('push'), c.create_function_type_from_sig(push_sig))
			pop_sig := c.alloc_simple_sig(empty_view[SignatureParam](), c.get_optional_type(elem_ty,
				true))
			props << new_property_info(c.intern_atom('pop'), c.create_function_type_from_sig(pop_sig))
			props << new_property_info(c.intern_atom('join'), join_fn)
			props << new_property_info(c.intern_atom('map'), map_fn)
			filter_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('cb'),
				c.store.any_type, false, false)], c.create_array_type(elem_ty, false))
			props << new_property_info(c.intern_atom('filter'), c.create_function_type_from_sig(filter_sig))
			props << new_property_info(c.intern_atom('forEach'), fe_fn)
			includes_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('val'),
				elem_ty, false, false)], c.store.boolean_type)
			props << new_property_info(c.intern_atom('includes'), c.create_function_type_from_sig(includes_sig))
		}
		indices << IndexInfo{
			key_type:    c.store.number_type
			value_type:  elem_ty
			is_readonly: name != 'Array'
		}
	} else if name == 'String' {
		props << make_simple_prop(c.store.atom_length, nil_global_symbol_id,
			c.store.number_type, prop_flag_readonly, mem.nil_file_id, mem.nil_node_id)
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
		rm := c.store.publish_members(ty, props, empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
			indices)
		mid := c.store.get_members_id(ty)
		if mid != 0 {
			stdatomic.compare_and_swap_u64(&c.store.builtin_string_rm_id, 0, u64(mid))
		}
		unsafe {
			props.free()
			indices.free()
		}
		return rm
	} else if name == 'Number' {
		to_fixed := c.create_function_type_from_sig(c.alloc_simple_sig([
			new_signature_param(c.intern_atom('digits'), c.store.number_type, true, false),
		], c.store.string_type))
		props << new_property_info(c.intern_atom('toFixed'), to_fixed)
		props << new_property_info(c.intern_atom('toString'), to_fixed)
		rm := c.store.publish_members(ty, props, empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
			indices)
		mid := c.store.get_members_id(ty)
		if mid != 0 {
			stdatomic.compare_and_swap_u64(&c.store.builtin_number_rm_id, 0, u64(mid))
		}
		unsafe {
			props.free()
			indices.free()
		}
		return rm
	} else if name == 'Promise' || name == 'PromiseLike' {
		then_fn := c.create_function_type_from_sig(c.alloc_simple_sig([
			new_signature_param(c.intern_atom('onfulfilled'), c.store.any_type, true,
				false),
		], c.store.any_type))
		props << new_property_info(c.intern_atom('then'), then_fn)
		props << new_property_info(c.intern_atom('catch'), then_fn)
		rm := c.store.publish_members(ty, props, empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
			indices)
		mid := c.store.get_members_id(ty)
		if mid != 0 {
			stdatomic.compare_and_swap_u64(&c.store.builtin_promise_rm_id, 0, u64(mid))
		}
		unsafe {
			props.free()
			indices.free()
		}
		return rm
	}
	rm := c.store.publish_members(ty, props, empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
		indices)
	unsafe {
		props.free()
		indices.free()
	}
	return rm
}

fn (mut c Checker) get_type_of_property_or_accessor_decl(node mem.NodeId) mem.TypeId {
	t_node := c.sf.tree.type_of(node)
	if t_node != mem.nil_node_id {
		return c.get_type_from_type_node(t_node)
	}
	init := c.sf.tree.initializer_of(node)
	if init != mem.nil_node_id {
		init_ty := c.check_expression(init)
		if c.sf.kind(node) == .property_declaration
			&& binder.has_syntactic_modifier(c.sf, node, ast.mf_readonly) {
			return c.get_regular_type_of_object_literal(c.get_regular_type_of_const_init(init_ty))
		}
		return c.get_widened_type(init_ty)
	}
	if c.sf.kind(node) == .get_accessor {
		body := c.sf.tree.body_of(node)
		if body != mem.nil_node_id {
			gkey := node_key(c.sf.file_id, node)
			if !c.resolving_type_nodes.contains(gkey) {
				get_prev_sup := c.suppress_errors
				can_share_get_ret := c.store.shared && !c.sf.is_declaration_file
					&& !isnil(c.shared_sig_decl_cache)
					&& !(get_prev_sup && !c.is_part_worker)
					&& !c.in_variance_probe
					&& c.contextual_type_stack.count() == 0
					&& c.active_fn_expr_nodes.len == 0
					&& u32(node) > 0 && u32(node) < 0x4000_0000
					&& c.is_context_free_sig_decl(node)
				get_ret_kkey := if can_share_get_ret {
					node_key(c.sf.file_id, mem.NodeId(u32(node) | u32(0x8000_0000)))
				} else {
					u64(0)
				}
				if can_share_get_ret {
					if cached_grt := c.fast_node_types.get(get_ret_kkey) {
						return cached_grt
					}
					if sc_grt_u32 := c.shared_sig_decl_cache.get(get_ret_kkey) {
						sc_grt := mem.TypeId(sc_grt_u32)
						if c.type_matches_worker_for_shared_dts_depth(sc_grt, 0) {
							c.fast_node_types.set(get_ret_kkey, sc_grt)
							return sc_grt
						}
					}
				}
				mut get_fw_claimed := false
				mut get_fw_ptr := unsafe { &FactsInWork(nil) }
				mut get_fact := u64(0)
				if can_share_get_ret && !get_prev_sup && c.resolving_declared_symbols.count() == 0
					&& (c.sf.end(node) - c.sf.pos(node)) >= 128
					&& !isnil(c.shared_sym_types) && c.shared_sym_types.tags[0] != 0
					&& c.worker_id >= 0 && c.worker_id < 64 && u32(c.sf.file_id) < 32768
					&& u32(node) < 0x400000 && c.resolving_members.count() == 0 {
					get_fw_ptr = unsafe { &FactsInWork(voidptr(c.shared_sym_types.tags[0])) }
					get_fact = (u64(5) << 37) | (u64(u32(c.sf.file_id) & 0x7fff) << 22) | u64(u32(node) & 0x3fffff)
					get_fw_claimed = get_fw_ptr.begin(get_fact, u64(c.worker_id + 1) << 40,
						c.cancel)
					if sc_grt2_u32 := c.shared_sig_decl_cache.get(get_ret_kkey) {
						sc_grt2 := mem.TypeId(sc_grt2_u32)
						if c.type_matches_worker_for_shared_dts_depth(sc_grt2, 0) {
							if get_fw_claimed {
								get_fw_ptr.end(get_fact, false)
							}
							c.fast_node_types.set(get_ret_kkey, sc_grt2)
							return sc_grt2
						}
					}
				}
				c.resolving_type_nodes.set(gkey, 1)
				prev_sup := c.suppress_errors
				prev_hit := c.suppressed_diag_hit
				c.suppress_errors = true
				get_dseq0 := c.def_cycle_seq
				get_cseq0 := c.rules.cycle_seq
				get_lim0 := c.rules.limit_seq
				mut ret_ty := c.infer_return_type_from_body(node, body, mem.nil_type_id)
				c.suppress_errors = prev_sup
				c.suppressed_diag_hit = prev_hit || c.suppressed_diag_hit
				c.resolving_type_nodes.delete(gkey)
				mut get_did_publish := false
				if can_share_get_ret && !get_prev_sup && !c.in_variance_probe
					&& c.resolving_declared_symbols.count() == 0
					&& c.rules.limit_seq == get_lim0
					&& c.def_cycle_seq == get_dseq0 && c.rules.cycle_seq == get_cseq0
					&& ret_ty != mem.nil_type_id && ret_ty != c.store.resolving_type
					&& c.type_safe_for_shared_dts_depth(ret_ty, 0) {
					ret_ty = mem.TypeId(c.shared_sig_decl_cache.insert_or_get(get_ret_kkey,
						u32(ret_ty)))
					c.fast_node_types.set(get_ret_kkey, ret_ty)
					get_did_publish = true
				}
				if get_fw_claimed {
					if get_did_publish {
						get_fw_ptr.end(get_fact, false)
					} else if c.rules.limit_seq == get_lim0
						&& ret_ty != mem.nil_type_id && ret_ty != c.store.resolving_type
						&& c.type_safe_for_shared_dts_depth(ret_ty, 0)
						&& (c.in_variance_probe || c.resolving_declared_symbols.count() > 0
							|| c.def_cycle_seq != get_dseq0 || c.rules.cycle_seq != get_cseq0) {
						get_fw_ptr.end_transient(get_fact)
					} else {
						get_fw_ptr.end(get_fact, true)
					}
				}
				if ret_ty != mem.nil_type_id {
					return ret_ty
				}
			}
		}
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

fn (c &Checker) unwrap_heritage_expr_node(ht_in mem.NodeId) (mem.NodeId, mem.NodeId) {
	mut ht := ht_in
	for ht != mem.nil_node_id {
		ex := c.sf.tree.expression_of(ht)
		if ex != mem.nil_node_id && c.sf.kind(ex) == .expression_with_type_arguments
			&& c.sf.tree.list_len(c.sf.tree.type_arguments_of(ht)) == 0 {
			ht = ex
			continue
		}
		break
	}
	return ht, if ht != mem.nil_node_id { c.sf.tree.expression_of(ht) } else { mem.nil_node_id }
}

fn (mut c Checker) get_type_from_heritage_clause_element_raw(ht_in mem.NodeId) mem.TypeId {
	hc_key := (u64(c.sf.file_id) << 32) | u64(ht_in)
	if cached_hc := c.heritage_clause_types.get(hc_key) {
		return cached_hc
	}
	hc_cyc0 := c.rules.cycle_seq
	hc_lim0 := c.rules.limit_seq
	res := c.compute_type_from_heritage_clause_element(ht_in)
	if res != mem.nil_type_id && c.rules.cycle_seq == hc_cyc0 && c.rules.limit_seq == hc_lim0 {
		c.heritage_clause_types.set(hc_key, res)
	}
	return res
}

fn (mut c Checker) base_type_reaches_target(start_base mem.TypeId, target_ty mem.TypeId) bool {
	if start_base == mem.nil_type_id || target_ty == mem.nil_type_id {
		return false
	}
	d0 := c.store.get(start_base)
	mut fast_cur := start_base
	if d0.kind == .type_reference && d0.type0 != mem.nil_type_id
		&& (c.store.get(d0.type0).object_flags & of_alias_target) == 0 {
		fast_cur = d0.type0
	}
	if fast_cur == target_ty {
		return true
	}
	if d0.kind !in [.interface, .object, .type_reference, .intersection] {
		return false
	}
	mut seen := mem.new_flat_map_u64[u8](32)
	mut queue := []mem.TypeId{cap: 16}
	mut reached := false
	queue << start_base
	for queue.len > 0 {
		t := queue.pop()
		if t == mem.nil_type_id || seen.contains(u64(t)) {
			continue
		}
		seen.set(u64(t), 1)
		td := c.store.get(t)
		if td.kind == .intersection {
			for i in 0 .. td.scalar1 {
				mt := c.store.type_list_at(td.scalar0 + i)
				if mt != mem.nil_type_id && !seen.contains(u64(mt)) {
					queue << mt
				}
			}
			continue
		}
		if td.kind == .type_reference && td.type0 != mem.nil_type_id {
			t0_d := c.store.get(td.type0)
			if (t0_d.object_flags & of_alias_target) != 0 {
				exp := c.expand_deferred_alias_type_ref(t)
				if exp != mem.nil_type_id && exp != t && !seen.contains(u64(exp)) {
					queue << exp
				}
				continue
			}
			if !seen.contains(u64(td.type0)) {
				queue << td.type0
			}
			continue
		}
		if t == target_ty {
			reached = true
			break
		}
		if td.kind !in [.interface, .object] || td.symbol == nil_global_symbol_id {
			continue
		}
		her_cnt := c.env.symbol_decl_count(td.symbol)
		for di in 0 .. her_cnt {
			d := c.env.symbol_decl_at(td.symbol, di) or { continue }
			dsf := c.env.source_file(d.file_id)
			if isnil(dsf)
				|| dsf.kind(d.node) !in [.interface_declaration, .class_declaration, .class_expression] {
				continue
			}
			prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
			for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)) {
				tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
				if tok != .extends_keyword {
					continue
				}
				for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
					bty := c.get_type_from_heritage_clause_element_raw(ht)
					if bty != mem.nil_type_id && !seen.contains(u64(bty)) {
						queue << bty
					}
				}
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
		}
	}
	seen.free()
	unsafe {
		queue.free()
	}
	return reached
}

fn (mut c Checker) check_heritage_element_cycle(ht_in mem.NodeId, base_ty mem.TypeId) {
	p := c.sf.tree.parent(ht_in)
	if p == mem.nil_node_id || c.sf.kind(p) != .heritage_clause {
		return
	}
	tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(p, &ast.slot_token))) }
	if tok != .extends_keyword {
		return
	}
	decl_node := c.sf.tree.parent(p)
	if decl_node == mem.nil_node_id
		|| c.sf.kind(decl_node) !in [.interface_declaration, .class_declaration, .class_expression] {
		return
	}
	decl_rep_key := (u64(3) << 62) | (u64(c.sf.file_id) << 32) | u64(decl_node)
	if c.heritage_expr_types.get(decl_rep_key) != none {
		return
	}
	sym_id := c.get_resolved_symbol(decl_node)
	if sym_id == nil_global_symbol_id {
		return
	}
	decl_ty := c.get_declared_type_of_symbol(sym_id)
	if decl_ty == mem.nil_type_id {
		return
	}
	if c.base_type_reaches_target(base_ty, decl_ty) {
		c.heritage_expr_types.set(decl_rep_key, mem.TypeId(1))
		name_node := c.sf.tree.name_of(decl_node)
		err_node := if name_node != mem.nil_node_id { name_node } else { decl_node }
		if c.sf.kind(decl_node) in [.class_declaration, .class_expression] {
			sym_name := c.atom_text(c.env.get_symbol_compact(sym_id).name_atom)
			c.error_at_node(err_node, 2506, if sym_name != '' {
				sym_name
			} else {
				c.type_to_string(decl_ty)
			})
		} else {
			c.error_at_node(err_node, 2310, c.type_to_string(decl_ty))
		}
	}
}

fn (mut c Checker) check_heritage_extends_constructor(ht_in mem.NodeId) {
	p := c.sf.tree.parent(ht_in)
	if p == mem.nil_node_id || c.sf.kind(p) != .heritage_clause {
		return
	}
	tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(p, &ast.slot_token))) }
	if tok != .extends_keyword {
		return
	}
	decl_node := c.sf.tree.parent(p)
	if decl_node == mem.nil_node_id
		|| c.sf.kind(decl_node) !in [.class_declaration, .class_expression] {
		return
	}
	decl_rep_key := (u64(3) << 62) | (u64(c.sf.file_id) << 32) | u64(decl_node)
	if c.heritage_expr_types.get(decl_rep_key) != none {
		return
	}
	_, expr := c.unwrap_heritage_expr_node(ht_in)
	if expr == mem.nil_node_id {
		return
	}
	if c.sf.kind(binder.skip_parentheses(c.sf, expr)) == .null_keyword {
		return
	}
	sym_id := c.get_resolved_symbol(expr)
	mut val_ty := mem.nil_type_id
	if sym_id != nil_global_symbol_id {
		rsym := c.resolve_alias(sym_id)
		sflags := c.env.symbol_flags(rsym)
		if (sflags & binder.sym_value) == 0 || (sflags & binder.sym_class) != 0 {
			return
		}
		if _ := c.active_class_ctors.get(u64(rsym)) {
			return
		}
		val_ty = c.get_type_of_symbol(sym_id)
	} else {
		hkey := (u64(c.sf.file_id) << 32) | u64(expr)
		if cached_h := c.heritage_expr_types.get(hkey) {
			val_ty = cached_h
		} else {
			val_ty = c.check_expression(expr)
		}
	}
	if val_ty == mem.nil_type_id {
		return
	}
	vf := c.store.flags(val_ty)
	if (vf & (tf_any | tf_null | tf_never)) != 0 {
		return
	}
	if c.get_construct_signatures_of_type(val_ty).len > 0 {
		return
	}
	if (vf & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(val_ty)
		if con != mem.nil_type_id && c.get_construct_signatures_of_type(con).len > 0 {
			return
		}
	}
	c.error_at_node(expr, 2507, c.type_to_string(val_ty))
}

fn (mut c Checker) get_type_from_heritage_clause_element(ht_in mem.NodeId) mem.TypeId {
	res := c.get_type_from_heritage_clause_element_raw(ht_in)
	if res != mem.nil_type_id && c.resolving_members.count() == 0 && !c.suppress_errors
		&& !c.is_part_worker && c.flow_depth == 0
		&& (c.checking_file_idx < 0 || c.file_idx == c.checking_file_idx)
		&& !c.should_skip_file_diagnostics(c.sf) {
		chk_key := (u64(1) << 63) | (u64(c.sf.file_id) << 32) | u64(ht_in)
		if c.heritage_expr_types.get(chk_key) == none {
			c.heritage_expr_types.set(chk_key, mem.TypeId(1))
			c.check_heritage_element_cycle(ht_in, res)
			c.check_heritage_extends_constructor(ht_in)
		}
	}
	return res
}

fn (mut c Checker) compute_type_from_heritage_clause_element(ht_in mem.NodeId) mem.TypeId {
	mut is_type_only_heritage := false
	mut p := c.sf.tree.parent(ht_in)
	for p != mem.nil_node_id {
		if c.sf.kind(p) == .heritage_clause {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(p, &ast.slot_token))) }
			decl_node := c.sf.tree.parent(p)
			if tok == .implements_keyword
				|| (decl_node != mem.nil_node_id && c.sf.kind(decl_node) == .interface_declaration) {
				is_type_only_heritage = true
			}
			break
		}
		p = c.sf.tree.parent(p)
	}
	ht, expr := c.unwrap_heritage_expr_node(ht_in)
	if expr == mem.nil_node_id {
		return c.store.any_type
	}
	ta_nodes := c.sf.tree.list_slice(c.sf.tree.type_arguments_of(ht))
	mut s_targs := [8]mem.TypeId{}
	mut h_targs := empty_view[mem.TypeId]()
	mut targs := empty_view[mem.TypeId]()
	if ta_nodes.len > 0 {
		if ta_nodes.len <= 8 {
			for ti, ta in ta_nodes {
				s_targs[ti] = c.get_type_from_type_node(ta)
			}
			targs = ptr_view(unsafe { &s_targs[0] }, ta_nodes.len)
		} else {
			h_targs = []mem.TypeId{cap: ta_nodes.len}
			for ta in ta_nodes {
				h_targs << c.get_type_from_type_node(ta)
			}
			targs = ptr_view(unsafe { &h_targs[0] }, h_targs.len)
		}
	}
	res := c.resolve_heritage_element_type(expr, is_type_only_heritage, targs)
	if ta_nodes.len > 8 {
		unsafe {
			h_targs.free()
		}
	}
	return res
}

fn (mut c Checker) resolve_heritage_element_type(expr mem.NodeId, is_type_only_heritage bool, targs []mem.TypeId) mem.TypeId {
	mut base_ty := mem.nil_type_id
	sym_id := c.get_resolved_symbol(expr)
	if sym_id != nil_global_symbol_id {
		resolved_sym := c.resolve_alias(sym_id)
		sym := c.env.get_symbol_compact(resolved_sym)
		if (sym.flags & binder.sym_type_alias) != 0 && (is_type_only_heritage || (sym.flags & binder.sym_value) == 0) {
			return c.instantiate_generic_type_alias(resolved_sym, targs)
		}
		if is_type_only_heritage && (sym.flags & binder.sym_type) != 0 {
			base_ty = c.get_declared_type_of_symbol(resolved_sym)
		} else if (sym.flags & binder.sym_value) != 0 {
			val_ty := c.get_type_of_symbol(sym_id)
			ctors := c.get_construct_signatures_of_type(val_ty)
			if ctors.len > 0 {
				mut chosen_ctor := ctors[0]
				if targs.len > 0 {
					for cid in ctors {
						cs := c.store.get_sig(cid)
						if int(cs.type_params_len) >= targs.len {
							chosen_ctor = cid
							break
						}
					}
				}
				csig := c.store.get_sig(chosen_ctor)
				ctor_ret := c.get_sig_ret_type(chosen_ctor)
				if csig.type_params_len > 0 && ctor_ret != mem.nil_type_id {
					ctor_tps := c.store.type_list_slice(csig.type_params_start, csig.type_params_len)
					eff_cargs := c.fill_default_type_arguments(ctor_tps, targs)
					mapper := c.store.create_type_mapper(ctor_tps, eff_cargs)
					if eff_cargs.data != targs.data {
						unsafe {
							eff_cargs.free()
						}
					}
					return c.instantiate_type(ctor_ret, mapper)
				}
				if ctor_ret != mem.nil_type_id {
					base_ty = ctor_ret
				} else if (sym.flags & binder.sym_type) != 0 {
					base_ty = c.get_declared_type_of_symbol(sym_id)
				}
			} else if (sym.flags & binder.sym_type) != 0 {
				base_ty = c.get_declared_type_of_symbol(sym_id)
			}
		} else if (sym.flags & binder.sym_type) != 0 {
			base_ty = c.get_declared_type_of_symbol(sym_id)
		}
	} else {
		hkey := (u64(c.sf.file_id) << 32) | u64(expr)
		mut val_ty := mem.nil_type_id
		if cached_h := c.heritage_expr_types.get(hkey) {
			val_ty = cached_h
		} else {
			h_cyc0 := c.rules.cycle_seq
			h_lim0 := c.rules.limit_seq
			val_ty = c.check_expression(expr)
			if c.rules.cycle_seq == h_cyc0 && c.rules.limit_seq == h_lim0
				&& c.resolving_members.count() <= 1 {
				c.heritage_expr_types.set(hkey, val_ty)
			}
		}
		ctors := c.get_construct_signatures_of_type(val_ty)
		if ctors.len > 0 {
			mut chosen_ctor := ctors[0]
			if targs.len > 0 {
				for cid in ctors {
					cs := c.store.get_sig(cid)
					if int(cs.type_params_len) >= targs.len {
						chosen_ctor = cid
						break
					}
				}
			}
			csig := c.store.get_sig(chosen_ctor)
			ctor_ret := c.get_sig_ret_type(chosen_ctor)
			if csig.type_params_len > 0 && ctor_ret != mem.nil_type_id {
				ctor_tps := c.store.type_list_slice(csig.type_params_start, csig.type_params_len)
				eff_cargs := c.fill_default_type_arguments(ctor_tps, targs)
				mapper := c.store.create_type_mapper(ctor_tps, eff_cargs)
				if eff_cargs.data != targs.data {
					unsafe {
						eff_cargs.free()
					}
				}
				return c.instantiate_type(ctor_ret, mapper)
			}
			base_ty = if ctor_ret != mem.nil_type_id {
				ctor_ret
			} else {
				val_ty
			}
		} else {
			base_ty = val_ty
		}
	}
	if base_ty == mem.nil_type_id {
		base_ty = c.store.any_type
	}
	if targs.len > 0 {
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
		res_tr := c.create_type_reference_fast(target, eff_args)
		if eff_args.data != targs.data {
			unsafe {
				eff_args.free()
			}
		}
		return res_tr
	}
	tp_list0 := c.get_type_parameters_of_type(base_ty)
	if tp_list0.len > 0 && tp_list0.all(c.store.get(it).type1 != mem.nil_type_id) {
		eff_args0 := c.fill_default_type_arguments(tp_list0, empty_view[mem.TypeId]())
		res_tr0 := c.create_type_reference_fast(base_ty, eff_args0)
		unsafe {
			eff_args0.free()
		}
		return res_tr0
	}
	return base_ty
}

@[noinline]
fn (mut c Checker) get_type_parameters_of_type(ty mem.TypeId) []mem.TypeId {
	d := c.store.get(ty)
	if d.symbol == nil_global_symbol_id {
		return empty_view[mem.TypeId]()
	}
	sym := c.env.get_symbol_compact(d.symbol)
	if sym.is_builtin {
		sname := c.atom_text(sym.name_atom)
		is_builtin_generic := match sname {
			'Array', 'ReadonlyArray', 'ArrayLike', 'Promise', 'PromiseLike', 'Set', 'Iterable',
			'Iterator' {
				true
			}
			else {
				false
			}
		}
		if is_builtin_generic {
			if links := c.symbol_links.get(u64(d.symbol)) {
				if links.type_params_len > 0 {
					return c.store.type_list_slice(links.type_params_start, links.type_params_len)
				}
			}
			if !isnil(c.shared_sym_types) {
				packed := c.shared_sym_types.load_slot(c.shared_sym_types.builtin_type_params,
					d.symbol)
				if packed != 0 {
					ts := u32(packed >> 32)
					tl := u32(packed)
					mut links := c.symbol_links.get_or_default(u64(d.symbol), SymbolLinks{})
					links.type_params_start = ts
					links.type_params_len = tl
					c.symbol_links.set(u64(d.symbol), links)
					return c.store.type_list_slice(ts, tl)
				}
			}
			t_param := c.store.alloc_raw_type(TypeData{
				flags: tf_type_parameter
				kind:  .type_parameter
			})
			mut ts, mut tl := c.store.alloc_type_list([t_param])
			if !isnil(c.shared_sym_types) {
				packed := (u64(ts) << 32) | u64(tl)
				winner := c.shared_sym_types.cas_slot(c.shared_sym_types.builtin_type_params,
					d.symbol, packed)
				if winner != packed && winner != 0 {
					ts = u32(winner >> 32)
					tl = u32(winner)
				}
			}
			mut links := c.symbol_links.get_or_default(u64(d.symbol), SymbolLinks{})
			links.type_params_start = ts
			links.type_params_len = tl
			c.symbol_links.set(u64(d.symbol), links)
			return c.store.type_list_slice(ts, tl)
		}
		return empty_view[mem.TypeId]()
	}
	if links := c.symbol_links.get(u64(d.symbol)) {
		if links.type_params_cached {
			if links.type_params_len == 0 {
				return empty_view[mem.TypeId]()
			}
			return c.store.type_list_slice(links.type_params_start, links.type_params_len)
		}
	}
	tp_decl_cnt := c.env.symbol_decl_count(d.symbol)
	want_class := (d.object_flags & of_class) != 0
	mut d0 := SymbolDecl{}
	mut found_d0 := false
	for di in 0 .. tp_decl_cnt {
		dm := c.env.symbol_decl_at(d.symbol, di) or { continue }
		dsf := c.env.source_file(dm.file_id)
		if isnil(dsf) {
			continue
		}
		dk := dsf.kind(dm.node)
		if (want_class && dk == .class_declaration)
			|| (!want_class && dk in [.interface_declaration, .class_declaration,
				.type_alias_declaration]) {
			d0 = dm
			found_d0 = true
			break
		}
	}
	if !found_d0 {
		for di in 0 .. tp_decl_cnt {
			dm := c.env.symbol_decl_at(d.symbol, di) or { continue }
			dsf := c.env.source_file(dm.file_id)
			if !isnil(dsf)
				&& dsf.kind(dm.node) in [.interface_declaration, .class_declaration,
					.type_alias_declaration] {
				d0 = dm
				found_d0 = true
				break
			}
		}
	}
	if !found_d0 && tp_decl_cnt > 0 {
		if first_d := c.env.symbol_decl_first(d.symbol) {
			d0 = first_d
			found_d0 = true
		}
	}
	if !found_d0 {
		mut links := c.symbol_links.get_or_default(u64(d.symbol), SymbolLinks{})
		links.type_params_cached = true
		c.symbol_links.set(u64(d.symbol), links)
		return empty_view[mem.TypeId]()
	}
	tps := c.get_type_parameters_of_declaration_in_file(d0.file_id, d0.node)
	if !c.are_type_params_shared(tps) {
		return tps
	}
	mut ts := u32(0)
	mut tl := u32(0)
	if tps.len > 0 {
		ts, tl = c.store.alloc_type_list(tps)
	}
	mut links := c.symbol_links.get_or_default(u64(d.symbol), SymbolLinks{})
	links.type_params_start = ts
	links.type_params_len = tl
	links.type_params_cached = true
	c.symbol_links.set(u64(d.symbol), links)
	return tps
}

@[inline]
fn (c &Checker) are_type_params_shared(tps []mem.TypeId) bool {
	if !isnil(c.shared_sym_types) && tps.len > 0 {
		for tp in tps {
			tp_sym := c.store.get(tp).symbol
			if tp_sym == nil_global_symbol_id
				|| c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, tp_sym) != u64(tp) {
				return false
			}
		}
	}
	return true
}

fn (mut c Checker) get_type_parameters_of_declaration(decl mem.NodeId) []mem.TypeId {
	tp_nodes := c.sf.tree.list_slice(c.sf.tree.type_parameters_of(decl))
	if tp_nodes.len == 0 {
		return empty_view[mem.TypeId]()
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

@[noinline]
fn (mut c Checker) get_type_alias_type_parameters(sym_id GlobalSymbolId, fid mem.FileId, decl mem.NodeId) []mem.TypeId {
	if sym_id != nil_global_symbol_id {
		sym := c.env.get_symbol_compact(sym_id)
		if (sym.flags & (binder.sym_interface | binder.sym_class)) == 0 {
			if links := c.symbol_links.get(u64(sym_id)) {
				if links.type_params_cached {
					if links.type_params_len == 0 {
						return empty_view[mem.TypeId]()
					}
					return c.store.type_list_slice(links.type_params_start, links.type_params_len)
				}
			}
			tps := c.get_type_parameters_of_declaration_in_file(fid, decl)
			if !c.are_type_params_shared(tps) {
				return tps
			}
			mut ts := u32(0)
			mut tl := u32(0)
			if tps.len > 0 {
				ts, tl = c.store.alloc_type_list(tps)
			}
			mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
			links.type_params_start = ts
			links.type_params_len = tl
			links.type_params_cached = true
			c.symbol_links.set(u64(sym_id), links)
			unsafe {
				tps.free()
			}
			if tl == 0 {
				return empty_view[mem.TypeId]()
			}
			return c.store.type_list_slice(ts, tl)
		}
	}
	return c.get_type_parameters_of_declaration_in_file(fid, decl)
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
		key_type:    k_ty
		value_type:  v_ty
		is_readonly: binder.has_syntactic_modifier(c.sf, node, ast.mf_readonly)
		decl_file:   c.sf.file_id
		decl_node:   node
	}
}

@[noinline]
fn (mut c Checker) maybe_report_implicit_any_construct_sig(m mem.NodeId) {
	if c.sf.tree.type_of(m) != mem.nil_node_id || !c.no_implicit_any() || c.flow_depth != 0
		|| !c.can_emit_diag() || c.sf.is_declaration_file {
		return
	}
	if (binder.get_combined_modifier_flags(c.sf, m) & ast.mf_ambient) != 0 {
		return
	}
	mpos := c.sf.pos(m)
	for ed in c.file_diagnostics {
		if ed.code == 7013 && ed.start == mpos {
			return
		}
	}
	c.error_at_node(m, 7013)
}

fn (c &Checker) find_type_param_name_match(tps []mem.NodeId, name string) bool {
	for tp in tps {
		tn := c.sf.tree.name_of(tp)
		if tn != mem.nil_node_id && c.sf.tree.identifier_text(tn) == name {
			return true
		}
	}
	return false
}

fn (mut c Checker) check_computed_prop_type_params_in_expr(expr mem.NodeId, container_tps []mem.NodeId) {
	if expr == mem.nil_node_id || container_tps.len == 0 {
		return
	}
	k := c.sf.kind(expr)
	if k == .type_reference {
		tname := c.sf.tree.get_node_field_row(expr, &ast.slot_type_name)
		if tname != mem.nil_node_id && c.sf.kind(tname) == .identifier {
			if c.find_type_param_name_match(container_tps, c.sf.tree.identifier_text(tname)) {
				tpos := c.sf.pos(tname)
				mut seen := false
				for ed in c.file_diagnostics {
					if ed.code == 2467 && ed.start == tpos {
						seen = true
						break
					}
				}
				if !seen {
					c.error_at_node(tname, 2467)
				}
			}
		}
		targs := c.sf.tree.type_arguments_of(expr)
		if targs != mem.nil_node_list_id {
			for ta in c.sf.tree.list_slice(targs) {
				c.check_computed_prop_type_params_in_expr(ta, container_tps)
			}
		}
		return
	}
	if k == .call_expression {
		cv := c.sf.tree.as_call_expr(expr)
		if cv.type_arguments > mem.empty_node_list_id {
			for ta in c.sf.tree.list_slice(cv.type_arguments) {
				c.check_computed_prop_type_params_in_expr(ta, container_tps)
			}
		}
		c.check_computed_prop_type_params_in_expr(cv.expression, container_tps)
		for arg in c.sf.tree.list_slice(cv.arguments) {
			c.check_computed_prop_type_params_in_expr(arg, container_tps)
		}
		return
	}
	if k == .new_expression {
		targs := c.sf.tree.type_arguments_of(expr)
		if targs != mem.nil_node_list_id {
			for ta in c.sf.tree.list_slice(targs) {
				c.check_computed_prop_type_params_in_expr(ta, container_tps)
			}
		}
		cv := c.sf.tree.as_call_expr(expr)
		c.check_computed_prop_type_params_in_expr(cv.expression, container_tps)
		for arg in c.sf.tree.list_slice(cv.arguments) {
			c.check_computed_prop_type_params_in_expr(arg, container_tps)
		}
		return
	}
	if k == .binary_expression {
		c.check_computed_prop_type_params_in_expr(c.sf.tree.get_node_field_row(expr, &ast.slot_left),
			container_tps)
		c.check_computed_prop_type_params_in_expr(c.sf.tree.get_node_field_row(expr,
			&ast.slot_right), container_tps)
		return
	}
	if k in [.parenthesized_expression, .as_expression, .type_assertion_expression,
		.satisfies_expression, .non_null_expression, .prefix_unary_expression,
		.postfix_unary_expression, .property_access_expression] {
		c.check_computed_prop_type_params_in_expr(c.sf.tree.expression_of(expr), container_tps)
		if k in [.as_expression, .type_assertion_expression, .satisfies_expression] {
			c.check_computed_prop_type_params_in_expr(c.sf.tree.type_of(expr), container_tps)
		}
	}
}

@[noinline]
fn (mut c Checker) check_decl_computed_property_name(name_node mem.NodeId) {
	if c.flow_depth != 0 || c.is_part_worker || c.suppress_errors {
		return
	}
	ckey := node_key(c.sf.file_id, name_node)
	if c.resolving_type_nodes.contains(ckey) {
		return
	}
	c.resolving_type_nodes.set(ckey, 1)
	expr := c.sf.tree.expression_of(name_node)
	if expr != mem.nil_node_id {
		_ = c.check_expression(expr)
		member := c.sf.tree.parent(name_node)
		container := if member != mem.nil_node_id {
			c.sf.tree.parent(member)
		} else {
			mem.nil_node_id
		}
		if container != mem.nil_node_id
			&& c.sf.kind(container) in [.class_declaration, .class_expression, .interface_declaration] {
			tp_list := c.sf.tree.type_parameters_of(container)
			if tp_list != mem.nil_node_list_id {
				tps := c.sf.tree.list_slice(tp_list)
				if tps.len > 0 {
					c.check_computed_prop_type_params_in_expr(expr, tps)
				}
			}
		}
	}
	c.resolving_type_nodes.delete(ckey)
}

@[inline]
fn (mut c Checker) resolve_decl_member_name_atom(name_node mem.NodeId) mem.AtomId {
	if name_node != mem.nil_node_id && c.sf.kind(name_node) == .identifier {
		a := c.sf.tree.identifier_atom(name_node)
		if a != mem.empty_atom_id {
			return a
		}
	}
	ptxt := c.get_property_name_text(name_node)
	return if ptxt != '' { c.intern_atom(ptxt) } else { mem.empty_atom_id }
}

pub fn (mut c Checker) get_signature_from_declaration(decl mem.NodeId) mem.SignatureId {
	return c.get_signature_from_declaration_with_ctx(decl, empty_view[SignatureParam](),
		mem.nil_type_id)
}

fn (mut c Checker) get_signature_from_declaration_with_ctx(decl mem.NodeId, ctx_params []SignatureParam, ctx_ret mem.TypeId) mem.SignatureId {
	return c.get_signature_from_declaration_worker(decl, ctx_params, ctx_ret, false)
}

@[inline]
fn (c &Checker) is_context_free_sig_decl(decl mem.NodeId) bool {
	dk := c.sf.kind(decl)
	if dk in [.method_signature, .call_signature, .construct_signature] {
		return true
	}
	p := c.sf.tree.parent(decl)
	if p == mem.nil_node_id {
		return false
	}
	pk := c.sf.kind(p)
	if dk == .method_declaration {
		return pk in [.class_declaration, .class_expression]
	}
	if dk in [.function_declaration, .get_accessor, .set_accessor, .constructor] {
		return pk in [.source_file, .module_block, .class_declaration, .class_expression]
	}
	if dk in [.arrow_function, .function_expression] {
		if pk == .variable_declaration && c.sf.tree.type_of(p) == mem.nil_node_id {
			pp := c.sf.tree.parent(p)
			if pp != mem.nil_node_id && c.sf.kind(pp) == .variable_declaration_list {
				ppp := c.sf.tree.parent(pp)
				if ppp != mem.nil_node_id && c.sf.kind(ppp) == .variable_statement {
					pppp := c.sf.tree.parent(ppp)
					if pppp != mem.nil_node_id && c.sf.kind(pppp) in [.source_file, .module_block] {
						return !c.is_context_sensitive_expr(decl)
					}
				}
			}
		} else if pk == .property_assignment {
			pp := c.sf.tree.parent(p)
			if pp != mem.nil_node_id && c.sf.kind(pp) == .object_literal_expression {
				ppp := c.sf.tree.parent(pp)
				if ppp != mem.nil_node_id && c.sf.kind(ppp) == .variable_declaration
					&& c.sf.tree.type_of(ppp) == mem.nil_node_id {
					p4 := c.sf.tree.parent(ppp)
					if p4 != mem.nil_node_id && c.sf.kind(p4) == .variable_declaration_list {
						p5 := c.sf.tree.parent(p4)
						if p5 != mem.nil_node_id && c.sf.kind(p5) == .variable_statement {
							p6 := c.sf.tree.parent(p5)
							if p6 != mem.nil_node_id && c.sf.kind(p6) in [
								.source_file,
								.module_block,
							] {
								return !c.is_context_sensitive_expr(decl)
							}
						}
					}
				}
			}
		}
	}
	return false
}

fn (mut c Checker) get_signature_from_declaration_worker(decl mem.NodeId, ctx_params []SignatureParam, ctx_ret mem.TypeId, skip_body_ret bool) mem.SignatureId {
	can_cache_local := ctx_params.len == 0 && ctx_ret == mem.nil_type_id && !skip_body_ret
		&& u32(decl) > 0 && u32(decl) < 0x4000_0000
	has_no_body := c.sf.tree.body_of(decl) == mem.nil_node_id
	can_share_dts := can_cache_local && c.store.shared && c.sf.is_declaration_file
		&& !isnil(c.store.shared_dts_node_types) && has_no_body
	is_probe_suppress := c.suppress_errors && !c.is_part_worker
	is_ctx_free_env := c.contextual_type_stack.count() == 0 && c.active_fn_expr_nodes.len == 0
	is_bodyless_ctx_free := has_no_body
		&& (c.sf.kind(decl) in [.method_signature, .call_signature, .construct_signature]
			|| !c.has_untyped_param_init(decl))
	can_read_sig_decl := can_cache_local && c.store.shared && !c.sf.is_declaration_file
		&& !isnil(c.shared_sig_decl_cache) && !is_probe_suppress
		&& (is_ctx_free_env || is_bodyless_ctx_free)
		&& c.is_context_free_sig_decl(decl)
	has_explicit_ret_or_nobody := c.sf.tree.type_of(decl) != mem.nil_node_id || has_no_body
	can_share_sig_decl := can_read_sig_decl
		&& (!c.is_part_worker || has_explicit_ret_or_nobody)
	sig_cache_node := mem.NodeId(u32(decl) | u32(0x4000_0000))
	sig_kkey := if can_cache_local { node_key(c.sf.file_id, sig_cache_node) } else { u64(0) }
	if can_cache_local {
		if cached_sig_ty := c.fast_node_types.get(sig_kkey) {
			return mem.SignatureId(u32(cached_sig_ty))
		}
		if can_share_dts {
			if dts_sig_ty := c.store.get_dts_node_type(c.sf.file_id, sig_cache_node) {
				dts_sig := mem.SignatureId(u32(dts_sig_ty))
				if c.sig_matches_worker_for_shared_dts_depth(dts_sig, 0) {
					c.fast_node_types.set(sig_kkey, dts_sig_ty)
					return dts_sig
				}
			}
		} else if can_read_sig_decl {
			if sc_u32 := c.shared_sig_decl_cache.get(sig_kkey) {
				sc_sig := mem.SignatureId(sc_u32)
				if c.sig_matches_worker_for_shared_dts_depth(sc_sig, 0) {
					c.fast_node_types.set(sig_kkey, mem.TypeId(sc_u32))
					return sc_sig
				}
			}
		}
	}
	mut sig_fw_claimed := false
	mut sig_fw_ptr := unsafe { &FactsInWork(nil) }
	mut sig_fact := u64(0)
	can_fw_dts := can_share_dts && (c.sf.end(decl) - c.sf.pos(decl)) >= 256
	can_fw_src := can_share_sig_decl && !has_no_body
		&& c.sf.tree.type_of(decl) == mem.nil_node_id && (c.sf.end(decl) - c.sf.pos(decl)) >= 256
	if (can_fw_dts || can_fw_src)
		&& (!can_fw_src || (!c.suppress_errors && c.resolving_declared_symbols.count() == 0 && c.resolving_members.count() == 0))
		&& !c.in_variance_probe
		&& !isnil(c.shared_sym_types) && c.shared_sym_types.tags[0] != 0 && c.worker_id >= 0
		&& c.worker_id < 64 && u32(c.sf.file_id) < 65536 && u32(decl) < 0x400000 {
		sig_fw_ptr = unsafe { &FactsInWork(voidptr(c.shared_sym_types.tags[0])) }
		sig_fact = (u64(3) << 38) | (u64(u32(c.sf.file_id) & 0xffff) << 22) | u64(u32(decl) & 0x3fffff)
		sig_fw_claimed = sig_fw_ptr.begin(sig_fact, u64(c.worker_id + 1) << 40, c.cancel)
		if can_share_dts {
			if dts_sig_ty2 := c.store.get_dts_node_type(c.sf.file_id, sig_cache_node) {
				dts_sig2 := mem.SignatureId(u32(dts_sig_ty2))
				if c.sig_matches_worker_for_shared_dts_depth(dts_sig2, 0) {
					if sig_fw_claimed {
						sig_fw_ptr.end(sig_fact, false)
					}
					c.fast_node_types.set(sig_kkey, dts_sig_ty2)
					return dts_sig2
				}
			}
		} else if sc_u32_2 := c.shared_sig_decl_cache.get(sig_kkey) {
			sc_sig2 := mem.SignatureId(sc_u32_2)
			if c.sig_matches_worker_for_shared_dts_depth(sc_sig2, 0) {
				if sig_fw_claimed {
					sig_fw_ptr.end(sig_fact, false)
				}
				c.fast_node_types.set(sig_kkey, mem.TypeId(sc_u32_2))
				return sc_sig2
			}
		}
	}
	n_dseq0 := c.def_cycle_seq
	n_cseq0 := c.rules.cycle_seq
	n_lim0 := c.rules.limit_seq
	mut final_sig := c.build_signature_from_declaration_worker(decl, ctx_params, ctx_ret,
		skip_body_ret)
	mut sig_did_publish := false
	can_publish_sig_clean := !c.suppress_errors && !c.in_variance_probe
		&& c.resolving_declared_symbols.count() == 0
	if can_cache_local && c.rules.limit_seq == n_lim0 && c.def_cycle_seq == n_dseq0
		&& c.rules.cycle_seq == n_cseq0 {
		if can_share_dts && !c.in_variance_probe
			&& c.sig_safe_for_shared_dts_depth(final_sig, 0) {
			winner_ty := c.store.insert_dts_node_type(c.sf.file_id, sig_cache_node, mem.TypeId(final_sig))
			final_sig = mem.SignatureId(u32(winner_ty))
			c.fast_node_types.set(sig_kkey, winner_ty)
			sig_did_publish = true
		} else if can_share_sig_decl && can_publish_sig_clean
			&& c.sig_safe_for_shared_dts_depth(final_sig, 0) {
			winner_u32 := c.shared_sig_decl_cache.insert_or_get(sig_kkey, u32(final_sig))
			final_sig = mem.SignatureId(winner_u32)
			c.fast_node_types.set(sig_kkey, mem.TypeId(winner_u32))
			sig_did_publish = true
		} else if !c.suppress_errors && !c.in_variance_probe {
			c.fast_node_types.set(sig_kkey, mem.TypeId(final_sig))
		}
	}
	if sig_fw_claimed {
		if sig_did_publish {
			sig_fw_ptr.end(sig_fact, false)
		} else if c.rules.limit_seq == n_lim0
			&& c.sig_safe_for_shared_dts_depth(final_sig, 0)
			&& (c.suppress_errors || c.in_variance_probe
				|| c.resolving_declared_symbols.count() > 0
				|| c.def_cycle_seq != n_dseq0 || c.rules.cycle_seq != n_cseq0) {
			sig_fw_ptr.end_transient(sig_fact)
		} else {
			sig_fw_ptr.end(sig_fact, true)
		}
	}
	return final_sig
}

@[noinline]
fn (mut c Checker) build_signature_from_declaration_worker(decl mem.NodeId, ctx_params []SignatureParam, ctx_ret mem.TypeId, skip_body_ret bool) mem.SignatureId {
	tp_nodes := c.sf.tree.list_slice(c.sf.tree.type_parameters_of(decl))
	mut ts := u32(0)
	mut tl := u32(0)
	if tp_nodes.len > 0 {
		if tp_nodes.len <= 8 {
			mut s_tps := [8]mem.TypeId{}
			mut tn := 0
			for tp in tp_nodes {
				sym_id := c.get_resolved_symbol(tp)
				if sym_id != nil_global_symbol_id {
					s_tps[tn] = c.get_declared_type_of_symbol(sym_id)
					tn++
				}
			}
			if tn > 0 {
				ts, tl = c.store.alloc_type_list(ptr_view(unsafe { &s_tps[0] }, tn))
			}
		} else {
			mut h_tps := []mem.TypeId{cap: tp_nodes.len}
			for tp in tp_nodes {
				sym_id := c.get_resolved_symbol(tp)
				if sym_id != nil_global_symbol_id {
					h_tps << c.get_declared_type_of_symbol(sym_id)
				}
			}
			if h_tps.len > 0 {
				ts, tl = c.store.alloc_type_list(h_tps)
			}
			unsafe {
				h_tps.free()
			}
		}
	}

	param_nodes := c.sf.tree.list_slice(c.sf.tree.parameters_of(decl))
	mut this_param_ty := mem.nil_type_id
	mut this_param_name := mem.empty_atom_id
	mut min_args := u16(0)
	mut has_rest := false
	mut ps := u32(0)
	mut pl := u16(0)
	mut s_params := [8]SignatureParam{}
	mut s_n := 0
	mut h_params := empty_view[SignatureParam]()
	if param_nodes.len > 0 {
		if param_nodes.len > 8 {
			h_params = []SignatureParam{cap: param_nodes.len}
		}
		for i, pn in param_nodes {
			pv := c.sf.tree.as_parameter_decl(pn)
			name_kind := c.sf.kind(pv.name)
			mut pname_atom := if name_kind == .identifier {
				c.sf.tree.identifier_atom(pv.name)
			} else {
				mem.empty_atom_id
			}
			mut pname_txt := ''
			if i == 0 && (name_kind == .this_keyword || (name_kind == .identifier
				&& c.sf.tree.identifier_text(pv.name) == 'this')) {
				this_param_name = c.this_atom
				this_param_ty = if pv.type_node != mem.nil_node_id {
					c.get_type_from_type_node(pv.type_node)
				} else {
					c.store.any_type
				}
				continue
			}
			if pname_atom == mem.empty_atom_id {
				pname_txt = c.sf.tree.text_of(pv.name)
				pname_atom = c.intern_atom(pname_txt)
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
			} else {
				cp_ty := if is_rest {
					c.get_contextual_rest_param_type_from_slice(ctx_params, i)
				} else {
					c.get_contextual_param_type_from_slice(ctx_params, i)
				}
				if cp_ty != mem.nil_type_id {
					p_ty = c.strip_optional_param_default_undef(pv, cp_ty)
				} else if pv.initializer != mem.nil_node_id {
					prev_sup := c.suppress_errors
					if skip_body_ret {
						c.suppress_errors = true
					}
					init_ty := c.get_widened_mutable_type(c.check_expression(pv.initializer))
					c.suppress_errors = prev_sup
					p_ty = if binder.is_binding_pattern(c.sf, pv.name) {
						c.merge_binding_pattern_defaults_into_type(pv.name, init_ty)
					} else {
						init_ty
					}
				} else {
					p_ty = c.store.any_type
				}
			}
			sp := SignatureParam{
				name_atom:   pname_atom
				symbol:      c.get_resolved_symbol(pv.name)
				param_type:  p_ty
				is_optional: is_opt
				is_rest:     is_rest
				has_init:    pv.initializer != mem.nil_node_id
			}
			if param_nodes.len <= 8 {
				s_params[s_n] = sp
				s_n++
			} else {
				h_params << sp
			}
		}
		sig_params := if param_nodes.len <= 8 {
			ptr_view(unsafe { &s_params[0] }, s_n)
		} else {
			h_params
		}
		ps, pl = c.store.sig_params.alloc_slice(sig_params)
		min_args = c.compute_min_arg_count(sig_params)
	}
	sig_params := if param_nodes.len == 0 {
		empty_view[SignatureParam]()
	} else if param_nodes.len <= 8 {
		ptr_view(unsafe { &s_params[0] }, s_n)
	} else {
		h_params
	}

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
			is_this := c.sf.kind(p_name_node) in [.this_type, .this_keyword]
			pname_txt := c.sf.tree.text_of(p_name_node)
			p_atom := c.intern_atom(pname_txt)
			mut pidx := i32(-1)
			for idx, sp in sig_params {
				if sp.name_atom == p_atom {
					pidx = i32(idx)
					break
				}
			}
			pred = TypePredicate{
				kind:        if is_asserts {
					if is_this {
						TypePredicateKind.asserts_this
					} else {
						TypePredicateKind.asserts_ident
					}
				} else {
					if is_this { TypePredicateKind.this } else { TypePredicateKind.identifier }
				}
				param_index: pidx
				param_name:  p_atom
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
		if body != mem.nil_node_id && !skip_body_ret {
			is_concise_own_file := c.sf.kind(body) != .block && c.file_idx == c.checking_file_idx
			can_share_sig_ret := c.store.shared && !c.sf.is_declaration_file
				&& !isnil(c.shared_sig_decl_cache)
				&& !(c.suppress_errors && !c.is_part_worker)
				&& ctx_ret == mem.nil_type_id
				&& c.contextual_type_stack.count() == 0
				&& c.active_fn_expr_nodes.len == 0
				&& !is_concise_own_file
				&& u32(decl) > 0 && u32(decl) < 0x4000_0000
				&& c.is_context_free_sig_decl(decl)
			sig_ret_kkey := if can_share_sig_ret {
				node_key(c.sf.file_id, mem.NodeId(u32(decl) | u32(0x8000_0000)))
			} else {
				u64(0)
			}
			mut got_cached_ret := false
			if can_share_sig_ret {
				if cached_rt := c.fast_node_types.get(sig_ret_kkey) {
					ret_ty = cached_rt
					got_cached_ret = true
				} else if sc_rt_u32 := c.shared_sig_decl_cache.get(sig_ret_kkey) {
					sc_rt := mem.TypeId(sc_rt_u32)
					if c.type_matches_worker_for_shared_dts_depth(sc_rt, 0) {
						c.fast_node_types.set(sig_ret_kkey, sc_rt)
						ret_ty = sc_rt
						got_cached_ret = true
					}
				}
			}
			if !got_cached_ret {
				mut ret_fw_claimed := false
				mut ret_fw_ptr := unsafe { &FactsInWork(nil) }
				mut ret_fact := u64(0)
				if can_share_sig_ret && !c.suppress_errors && !c.in_variance_probe
					&& c.resolving_declared_symbols.count() == 0
					&& (c.sf.end(decl) - c.sf.pos(decl)) >= 128
					&& !isnil(c.shared_sym_types) && c.shared_sym_types.tags[0] != 0
					&& c.worker_id >= 0 && c.worker_id < 64 && u32(c.sf.file_id) < 32768
					&& u32(decl) < 0x400000 && c.resolving_members.count() == 0 {
					ret_fw_ptr = unsafe { &FactsInWork(voidptr(c.shared_sym_types.tags[0])) }
					ret_fact = (u64(5) << 37) | (u64(u32(c.sf.file_id) & 0x7fff) << 22) | u64(u32(decl) & 0x3fffff)
					ret_fw_claimed = ret_fw_ptr.begin(ret_fact, u64(c.worker_id + 1) << 40,
						c.cancel)
					if sc_rt2_u32 := c.shared_sig_decl_cache.get(sig_ret_kkey) {
						sc_rt2 := mem.TypeId(sc_rt2_u32)
						if c.type_matches_worker_for_shared_dts_depth(sc_rt2, 0) {
							c.fast_node_types.set(sig_ret_kkey, sc_rt2)
							ret_ty = sc_rt2
							got_cached_ret = true
						}
					}
				}
				if got_cached_ret {
					if ret_fw_claimed {
						ret_fw_ptr.end(ret_fact, false)
					}
				} else {
					ret_dseq0 := c.def_cycle_seq
					ret_cseq0 := c.rules.cycle_seq
					ret_lim0 := c.rules.limit_seq
					ret_ty = c.infer_return_type_from_body(decl, body, ctx_ret)
					mut ret_did_publish := false
					if can_share_sig_ret && (!c.is_part_worker || c.sf.kind(body) == .block)
						&& !c.suppress_errors && !c.in_variance_probe
						&& c.resolving_declared_symbols.count() == 0
						&& ret_ty != mem.nil_type_id && ret_ty != c.store.resolving_type
						&& c.rules.limit_seq == ret_lim0 && c.def_cycle_seq == ret_dseq0
						&& c.rules.cycle_seq == ret_cseq0
						&& c.type_safe_for_shared_dts_depth(ret_ty, 0) {
						ret_ty = mem.TypeId(c.shared_sig_decl_cache.insert_or_get(sig_ret_kkey,
							u32(ret_ty)))
						c.fast_node_types.set(sig_ret_kkey, ret_ty)
						ret_did_publish = true
					}
					if ret_fw_claimed {
						if ret_did_publish {
							ret_fw_ptr.end(ret_fact, false)
						} else if c.rules.limit_seq == ret_lim0
							&& ret_ty != mem.nil_type_id && ret_ty != c.store.resolving_type
							&& c.type_safe_for_shared_dts_depth(ret_ty, 0)
							&& ((c.is_part_worker && c.sf.kind(body) != .block)
								|| c.suppress_errors || c.in_variance_probe
								|| c.resolving_declared_symbols.count() > 0
								|| c.def_cycle_seq != ret_dseq0 || c.rules.cycle_seq != ret_cseq0) {
							ret_fw_ptr.end_transient(ret_fact)
						} else {
							ret_fw_ptr.end(ret_fact, true)
						}
					}
				}
			}
			if (c.store.flags(ret_ty) & tf_boolean_like) != 0 && sig_params.len >= 1
				&& c.sf.kind(decl) in [.arrow_function, .function_expression, .function_declaration]
				&& !binder.is_async_function(c.sf, decl)
				&& c.sf.tree.get_node_field_row(decl, &ast.slot_asterisk_token) == mem.nil_node_id {
				inferred_ok, inferred_pred := c.try_infer_type_predicate_for_sig(body,
					param_nodes, sig_params)
				if inferred_ok {
					has_pred = true
					pred = inferred_pred
					ret_ty = c.store.boolean_type
				}
			}
		} else if ctx_ret != mem.nil_type_id {
			ret_ty = ctx_ret
		} else {
			ret_ty = c.store.any_type
		}
	}
	if param_nodes.len > 8 {
		unsafe {
			h_params.free()
		}
	}

	mut sflags := sig_none
	if has_rest {
		sflags |= sig_has_rest_parameter
	}
	dk_sig := c.sf.kind(decl)
	if dk_sig == .method_signature || dk_sig == .method_declaration {
		sflags |= sig_is_method
	}
	return c.store.alloc_signature_with_pred(SignatureData{
		flags:             sflags
		kind:              .call
		min_arg_count:     min_args
		file_id:           c.sf.file_id
		decl_node:         decl
		type_params_start: ts
		type_params_len:   u16(tl)
		params_start:      ps
		params_len:        pl
		this_param_type:   this_param_ty
		this_param_name:   this_param_name
		resolved_ret_type: ret_ty
	}, has_pred, pred)
}

fn (c &Checker) expr_has_assignment_node(node mem.NodeId, depth int) bool {
	if node == mem.nil_node_id || depth > 16 {
		return false
	}
	k := c.sf.kind(node)
	match k {
		.binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
			if op in [.equals_token, .plus_equals_token, .minus_equals_token, .asterisk_equals_token,
				.slash_equals_token, .percent_equals_token, .ampersand_equals_token, .bar_equals_token,
				.caret_equals_token, .question_question_equals_token, .bar_bar_equals_token,
				.ampersand_ampersand_equals_token] {
				return true
			}
			return c.expr_has_assignment_node(c.sf.tree.get_node_field_row(node, &ast.slot_left),
				depth + 1)
				|| c.expr_has_assignment_node(c.sf.tree.get_node_field_row(node, &ast.slot_right),
					depth + 1)
		}
		.parenthesized_expression {
			return c.expr_has_assignment_node(c.sf.tree.expression_of(node), depth + 1)
		}
		.prefix_unary_expression, .postfix_unary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
			if op in [.plus_plus_token, .minus_minus_token] {
				return true
			}
			return c.expr_has_assignment_node(c.sf.tree.get_node_field_row(node, &ast.slot_operand),
				depth + 1)
		}
		else {
			return false
		}
	}
}

fn (mut c Checker) try_infer_type_predicate_for_sig(body mem.NodeId, param_nodes []mem.NodeId, sig_params []SignatureParam) (bool, TypePredicate) {
	if sig_params.len == 0 || param_nodes.len == 0 {
		return false, TypePredicate{}
	}
	sp0 := sig_params[0]
	if sp0.is_rest || sp0.name_atom == mem.empty_atom_id || sp0.symbol == nil_global_symbol_id
		|| (c.store.flags(sp0.param_type) & (tf_any | tf_never)) != 0 {
		return false, TypePredicate{}
	}
	pv0 := c.sf.tree.as_parameter_decl(param_nodes[0])
	if c.sf.kind(pv0.name) != .identifier {
		return false, TypePredicate{}
	}
	mut pred_expr := mem.nil_node_id
	if c.sf.kind(body) == .block {
		stmts := c.sf.tree.statements_of(body)
		if c.sf.tree.list_len(stmts) == 1 {
			st0 := c.sf.tree.list_at(stmts, 0)
			if c.sf.kind(st0) == .return_statement {
				pred_expr = c.sf.tree.expression_of(st0)
			}
		}
	} else {
		pred_expr = body
	}
	if pred_expr == mem.nil_node_id || c.expr_has_assignment_node(pred_expr, 0) {
		return false, TypePredicate{}
	}
	mut fstate := FlowAnalysisState{
		target:        pv0.name
		target_sym:    sp0.symbol
		initial_type:  sp0.param_type
		declared_type: sp0.param_type
		prop_len:      1
	}
	fstate.prop_atoms[0] = sp0.name_atom
	narrowed := c.narrow_type_by_condition(sp0.param_type, pred_expr, true, mut fstate)
	if narrowed == sp0.param_type || (c.store.flags(narrowed) & (tf_never | tf_any)) != 0 {
		return false, TypePredicate{}
	}
	if !c.is_type_assignable_to(narrowed, sp0.param_type)
		|| c.is_type_assignable_to(sp0.param_type, narrowed) {
		return false, TypePredicate{}
	}
	return true, TypePredicate{
		kind:        .identifier
		param_index: 0
		param_name:  sp0.name_atom
		target_type: narrowed
	}
}

fn (mut c Checker) finalize_inferred_return_bct(bct_in mem.TypeId, ctx_ret mem.TypeId) mem.TypeId {
	mut bct := bct_in
	if !c.strict_null_checks() && (c.store.flags(bct) & (tf_null | tf_undefined)) != 0 {
		if (c.store.flags(bct) & tf_union) != 0 {
			nn := c.get_non_nullable_type(bct)
			bct = if nn != mem.nil_type_id && (c.store.flags(nn) & tf_never) == 0 {
				nn
			} else {
				c.store.any_type
			}
		} else {
			return c.store.any_type
		}
	}
	if (c.store.flags(bct) & (tf_object | tf_union)) != 0 {
		bct = c.get_regular_type_of_object_literal(c.get_regular_type_of_const_init(bct))
	}
	if c.store.kind(bct) == .literal {
		if ctx_ret != mem.nil_type_id {
			return c.store.get_regular_type_of_literal_type(bct)
		}
		return c.get_widened_type(bct)
	}
	return bct
}

fn (mut c Checker) infer_return_type_from_body(fn_node mem.NodeId, body mem.NodeId, ctx_ret mem.TypeId) mem.TypeId {
	is_async := binder.is_async_function(c.sf, fn_node)
	is_gen := c.sf.tree.get_node_field_row(fn_node, &ast.slot_asterisk_token) != mem.nil_node_id
	if c.sf.kind(body) != .block {
		prev_ret_expr := c.in_return_expr
		c.in_return_expr = true
		eff_ctx_ret := if ctx_ret != mem.nil_type_id && is_async {
			c.unwrap_awaited_type(ctx_ret)
		} else {
			ctx_ret
		}
		rt := if eff_ctx_ret != mem.nil_type_id {
			c.check_expression_with_contextual_type(body, eff_ctx_ret)
		} else {
			c.check_expression(body)
		}
		c.in_return_expr = prev_ret_expr
		mut eff := if eff_ctx_ret != mem.nil_type_id {
			c.store.get_regular_type_of_literal_type(rt)
		} else {
			c.finalize_inferred_return_bct(rt, mem.nil_type_id)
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
		c.collect_yield_types(body, is_async, mut yield_types)
		c.collect_return_types(body, mut ret_types)
		y_ty := if yield_types.len > 0 {
			c.get_best_common_type(yield_types)
		} else {
			c.store.never_type
		}
		end_flow := c.bf.end_flow_of(fn_node)
		if end_flow != mem.nil_flow_id && c.is_flow_reachable(end_flow) && ret_types.len > 0 {
			ret_types << c.store.void_type
		}
		r_ty := if ret_types.len > 0 {
			c.get_best_common_type(ret_types)
		} else {
			c.store.void_type
		}
		unsafe {
			yield_types.free()
			ret_types.free()
		}
		gname := if is_async { 'AsyncGenerator' } else { 'Generator' }
		gid := c.env.lookup_global_atom(c.intern_atom(gname))
		if gid != nil_global_symbol_id {
			gtarget := c.get_declared_type_of_symbol(gid)
			mut s_gargs := [3]mem.TypeId{}
			s_gargs[0] = y_ty
			s_gargs[1] = r_ty
			s_gargs[2] = c.store.unknown_type
			return c.store.create_type_reference(gtarget, ptr_view(unsafe { &s_gargs[0] },
				3))
		}
	}
	mut ret_types := []mem.TypeId{}
	c.collect_return_types(body, mut ret_types)
	if ret_types.len == 0 {
		unsafe {
			ret_types.free()
		}
		mut empty_ret := c.store.void_type
		if c.sf.kind(fn_node) in [.arrow_function, .function_expression] {
			end_flow := c.bf.end_flow_of(fn_node)
			has_impl_ret := !isnil(c.bf) && (c.bf.node_flags_of(fn_node) & ast.nf_has_implicit_return) != 0
			if !has_impl_ret && (end_flow == mem.nil_flow_id || !c.is_flow_reachable(end_flow)) {
				empty_ret = c.store.never_type
			}
		}
		if is_async {
			return c.wrap_in_promise_type(empty_ret)
		}
		return empty_ret
	}
	if is_async {
		mut unwrapped := []mem.TypeId{cap: ret_types.len}
		for rty in ret_types {
			unwrapped << c.unwrap_awaited_type(rty)
		}
		bct := c.finalize_inferred_return_bct(c.get_best_common_type(unwrapped), mem.nil_type_id)
		unsafe {
			unwrapped.free()
			ret_types.free()
		}
		return c.wrap_in_promise_type(bct)
	}
	bct := c.finalize_inferred_return_bct(c.get_best_common_type(ret_types), ctx_ret)
	unsafe {
		ret_types.free()
	}
	return bct
}

fn (mut c Checker) finalize_inferred_block_return_type(fn_node mem.NodeId, yield_types []mem.TypeId, ret_types_in []mem.TypeId) mem.TypeId {
	is_async := binder.is_async_function(c.sf, fn_node)
	is_gen := c.sf.tree.get_node_field_row(fn_node, &ast.slot_asterisk_token) != mem.nil_node_id
	if is_gen {
		y_ty := if yield_types.len > 0 {
			c.get_best_common_type(yield_types)
		} else {
			c.store.never_type
		}
		end_flow := c.bf.end_flow_of(fn_node)
		mut r_ty := c.store.void_type
		if ret_types_in.len > 0 {
			if end_flow != mem.nil_flow_id && c.is_flow_reachable(end_flow) {
				mut ret_types := ret_types_in.clone()
				ret_types << c.store.void_type
				r_ty = c.get_best_common_type(ret_types)
				unsafe {
					ret_types.free()
				}
			} else {
				r_ty = c.get_best_common_type(ret_types_in)
			}
		}
		gname := if is_async { 'AsyncGenerator' } else { 'Generator' }
		gid := c.env.lookup_global_atom(c.intern_atom(gname))
		if gid != nil_global_symbol_id {
			gtarget := c.get_declared_type_of_symbol(gid)
			mut s_gargs := [3]mem.TypeId{}
			s_gargs[0] = y_ty
			s_gargs[1] = r_ty
			s_gargs[2] = c.store.unknown_type
			return c.store.create_type_reference(gtarget, ptr_view(unsafe { &s_gargs[0] },
				3))
		}
	}
	if ret_types_in.len == 0 {
		mut empty_ret := c.store.void_type
		if c.sf.kind(fn_node) in [.arrow_function, .function_expression] {
			end_flow := c.bf.end_flow_of(fn_node)
			has_impl_ret := !isnil(c.bf)
				&& (c.bf.node_flags_of(fn_node) & ast.nf_has_implicit_return) != 0
			if !has_impl_ret && (end_flow == mem.nil_flow_id || !c.is_flow_reachable(end_flow)) {
				empty_ret = c.store.never_type
			}
		}
		if is_async {
			return c.wrap_in_promise_type(empty_ret)
		}
		return empty_ret
	}
	bct := c.finalize_inferred_return_bct(c.get_best_common_type(ret_types_in), mem.nil_type_id)
	if is_async {
		return c.wrap_in_promise_type(bct)
	}
	return bct
}

fn (mut c Checker) format_expr_name_for_diag(node mem.NodeId) string {
	if node == mem.nil_node_id {
		return ''
	}
	k := c.sf.kind(node)
	if k == .identifier {
		return c.sf.tree.identifier_text(node)
	}
	if k == .this_keyword {
		return 'this'
	}
	if k == .property_access_expression {
		pv := c.sf.tree.as_property_access_expr(node)
		base := c.format_expr_name_for_diag(pv.expression)
		prop := c.sf.tree.text_of(pv.name)
		if base != '' && prop != '' {
			return '${base}.${prop}'
		}
		return prop
	}
	return c.sf.tree.text_of(node)
}

fn (c &Checker) is_string_like_for_op(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_string_like | tf_template_literal)) != 0 {
		return true
	}
	if (f & tf_intersection) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.is_string_like_for_op(c.store.type_list_at(d.scalar0 + i)) {
				return true
			}
		}
		return false
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.is_string_like_for_op(c.store.type_list_at(d.scalar0 + i)) {
				return true
			}
		}
	}
	return false
}

fn (c &Checker) is_string_enum_literal(ty mem.TypeId) bool {
	d := c.store.get(ty)
	if (d.flags & tf_string_literal) != 0 {
		return true
	}
	if d.type0 != mem.nil_type_id && (c.store.flags(d.type0) & tf_string_like) != 0 {
		return true
	}
	return false
}

fn (c &Checker) is_number_like_for_op(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_number_like | tf_any)) != 0 {
		return true
	}
	if (f & tf_enum_literal) != 0 && (f & tf_union) == 0 {
		return !c.is_string_enum_literal(ty)
	}
	if (f & tf_intersection) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.is_number_like_for_op(c.store.type_list_at(d.scalar0 + i)) {
				return true
			}
		}
		return false
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		if d.scalar1 == 0 {
			return false
		}
		for i in 0 .. d.scalar1 {
			if !c.is_number_like_for_op(c.store.type_list_at(d.scalar0 + i)) {
				return false
			}
		}
		return true
	}
	return false
}

fn (c &Checker) is_bigint_like_for_op(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ty)
	if (f & tf_big_int_like) != 0 {
		return true
	}
	if (f & tf_intersection) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.is_bigint_like_for_op(c.store.type_list_at(d.scalar0 + i)) {
				return true
			}
		}
		return false
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		if d.scalar1 == 0 {
			return false
		}
		for i in 0 .. d.scalar1 {
			if !c.is_bigint_like_for_op(c.store.type_list_at(d.scalar0 + i)) {
				return false
			}
		}
		return true
	}
	return false
}

fn (mut c Checker) pad_type_arguments_with_defaults(tp_list []mem.TypeId, args []mem.TypeId) []mem.TypeId {
	if args.len >= tp_list.len {
		return args
	}
	mut out := args.clone()
	for out.len < tp_list.len {
		tp := tp_list[out.len]
		def_ty := c.store.get(tp).type1
		if def_ty != mem.nil_type_id {
			if out.len > 0 {
				pmapper := c.store.create_type_mapper(tp_list[..out.len], out)
				out << c.instantiate_type(def_ty, pmapper)
			} else {
				out << def_ty
			}
		} else {
			out << c.store.any_type
		}
	}
	return out
}

fn (mut c Checker) unwrap_generator_yield_type(ty mem.TypeId) mem.TypeId {
	if ty == mem.nil_type_id || (c.store.flags(ty) & (tf_any | tf_unknown | tf_never)) != 0 {
		return mem.nil_type_id
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		members := c.get_union_members(ty)
		mut out := []mem.TypeId{cap: members.len}
		for m in members {
			ym := c.unwrap_generator_yield_type(m)
			if ym != mem.nil_type_id {
				out << ym
			}
		}
		return if out.len > 0 { c.get_union_type(out) } else { mem.nil_type_id }
	}
	d := c.store.get(ty)
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		t_sym := c.store.get(d.type0).symbol
		if t_sym != nil_global_symbol_id {
			tname := c.atom_text(c.env.get_symbol_compact(t_sym).name_atom)
			args := c.store.type_list_slice(d.scalar0, d.scalar1)
			if tname in ['Generator', 'AsyncGenerator', 'Iterator', 'AsyncIterator', 'IteratorObject',
				'Iterable', 'AsyncIterable', 'IterableIterator', 'AsyncIterableIterator']
				&& args.len >= 1 {
				return args[0]
			}
		}
	}
	return mem.nil_type_id
}

fn (mut c Checker) unwrap_generator_return_type(ty mem.TypeId, is_async bool) mem.TypeId {
	if ty == mem.nil_type_id || (c.store.flags(ty) & (tf_any | tf_unknown | tf_never)) != 0 {
		return ty
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		members := c.get_union_members(ty)
		mut out := []mem.TypeId{cap: members.len}
		for m in members {
			out << c.unwrap_generator_return_type(m, is_async)
		}
		return c.get_union_type(out)
	}
	d := c.store.get(ty)
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		t_sym := c.store.get(d.type0).symbol
		if t_sym != nil_global_symbol_id {
			tname := c.atom_text(c.env.get_symbol_compact(t_sym).name_atom)
			args := c.store.type_list_slice(d.scalar0, d.scalar1)
			if tname in ['Generator', 'AsyncGenerator', 'Iterator', 'AsyncIterator', 'IteratorObject']
				&& args.len >= 2 {
				return if is_async { c.unwrap_awaited_type(args[1]) } else { args[1] }
			}
			if tname in ['SetIterator', 'MapIterator', 'ArrayIterator', 'StringIterator',
				'RegExpStringIterator', 'IteratorObject'] {
				return c.store.any_type
			}
			if tname in ['Iterable', 'AsyncIterable', 'IterableIterator', 'AsyncIterableIterator'] {
				if args.len >= 2 {
					return if is_async { c.unwrap_awaited_type(args[1]) } else { args[1] }
				}
				return c.store.any_type
			}
		}
	}
	return ty
}

// Bits 24..30 of c.index_type_l1 keys are unused by IndexFlags (bits 0..1) and keyof memo (bit 31).
const yield_star_memo_tag = u64(0x5a00_0000)
const yield_star_memo_ret = u64(1) << 0
const yield_star_memo_async = u64(1) << 1
const yield_star_memo_ok = u64(1) << 2

@[inline]
fn yield_star_memo_key(expr_ty mem.TypeId, is_async bool, sub u64) u64 {
	return (u64(expr_ty) << 32) | yield_star_memo_tag | sub
		| (if is_async { yield_star_memo_async } else { u64(0) })
}

@[inline]
fn (c &Checker) can_memo_yield_star(expr_ty mem.TypeId) bool {
	return !c.suppress_errors && !c.in_strict_overload_pass && c.flow_depth == 0
		&& c.instantiation_depth == 0 && c.resolving_members.count() == 0
		&& c.resolving_tr_props_len == 0 && c.in_progress_props.len == 0
		&& c.resolving_declared_symbols.count() == 0
		&& c.resolving_type_nodes.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_lazy_props.count() == 0 && c.active_instantiations.count() == 0
		&& c.active_sig_insts.count() == 0
		&& (c.store.flags(expr_ty) & tf_union) == 0
}

@[inline]
fn (c &Checker) is_builtin_sync_iterable_name(na mem.AtomId) bool {
	if na == c.gen_atom {
		return true
	}
	sname := c.atom_text(na)
	return sname in ['Set', 'SetIterator', 'MapIterator', 'ArrayIterator', 'Iterable',
		'IterableIterator', 'Map']
}

fn (mut c Checker) match_yield_star_builtin_ref(expr_ty mem.TypeId, d &TypeData, need_y_in bool, need_r_in bool) (bool, mem.TypeId, mem.TypeId, bool, bool) {
	if d.kind == .type_reference && d.type0 != mem.nil_type_id && d.scalar1 >= 1 {
		t_sym := c.store.get(d.type0).symbol
		if t_sym != nil_global_symbol_id {
			na := c.env.get_symbol_compact(t_sym).name_atom
			if na == c.gen_atom || na == c.async_gen_atom || na == c.iter_if_atom
				|| na == c.async_iter_if_atom || na == c.iter_obj_atom {
				mut y_ty := expr_ty
				mut r_ty := c.store.any_type
				mut need_y := need_y_in
				mut need_r := need_r_in
				if need_y {
					y_ty = c.store.type_list_at(d.scalar0)
					need_y = false
				}
				if need_r && d.scalar1 >= 2 {
					r_ty = c.store.type_list_at(d.scalar0 + 1)
					need_r = false
				}
				return true, y_ty, r_ty, need_y, need_r
			}
		}
	}
	return false, expr_ty, c.store.any_type, need_y_in, need_r_in
}

fn (mut c Checker) extract_yield_star_from_next_sig(ns0 mem.SignatureId, y_in mem.TypeId, r_in mem.TypeId, need_y bool, need_r_in bool) (mem.TypeId, mem.TypeId, bool, bool) {
	mut y_ty := y_in
	mut r_ty := r_in
	mut need_r := need_r_in
	mut rem_y := need_y
	res_ty := c.unwrap_awaited_type(c.get_sig_ret_type(ns0))
	if (c.store.flags(res_ty) & tf_union) != 0 {
		rd := c.store.get(res_ty)
		mut s_y := [8]mem.TypeId{}
		mut s_y_n := 0
		mut h_y := if rem_y && rd.scalar1 > 8 {
			[]mem.TypeId{cap: int(rd.scalar1)}
		} else {
			empty_view[mem.TypeId]()
		}
		for ui in 0 .. rd.scalar1 {
			m := c.store.type_list_at(rd.scalar0 + ui)
			mut is_done_true := false
			if dp := c.get_property_of_type(m, c.done_atom) {
				is_done_true = dp.prop_type == c.store.true_type
					|| dp.prop_type == c.store.regular_true_type
			}
			if is_done_true {
				if need_r {
					if vp := c.get_property_of_type(m, c.value_atom) {
						r_ty = vp.prop_type
						need_r = false
						if !rem_y {
							break
						}
					}
				}
			} else if rem_y {
				if vp := c.get_property_of_type(m, c.value_atom) {
					if rd.scalar1 <= 8 {
						s_y[s_y_n] = vp.prop_type
						s_y_n++
					} else {
						h_y << vp.prop_type
					}
				}
			}
		}
		if rem_y {
			if rd.scalar1 <= 8 {
				if s_y_n > 0 {
					y_ty = c.get_union_type(ptr_view(unsafe { &s_y[0] }, s_y_n))
					rem_y = false
				}
			} else {
				if h_y.len > 0 {
					y_ty = c.get_union_type(h_y)
					rem_y = false
				}
				unsafe {
					h_y.free()
				}
			}
		}
	}
	return y_ty, r_ty, rem_y, need_r
}

pub fn (mut c Checker) get_yield_star_types(expr_ty mem.TypeId) (mem.TypeId, mem.TypeId) {
	return c.get_yield_star_types_ex(expr_ty, true, true, true, 0)
}

fn (mut c Checker) get_yield_star_types_ex(expr_ty mem.TypeId, want_y bool, want_r bool, is_async bool, depth int) (mem.TypeId, mem.TypeId) {
	if expr_ty == mem.nil_type_id || (c.store.flags(expr_ty) & tf_any) != 0 {
		return c.store.any_type, c.store.any_type
	}
	if depth > 16 {
		return expr_ty, c.store.any_type
	}
	mut y_ty := expr_ty
	mut r_ty := c.store.any_type
	mut need_y := want_y
	mut need_r := want_r
	use_memo := depth == 0 && c.can_memo_yield_star(expr_ty)
	if use_memo {
		if need_y {
			if cy := c.index_type_l1.get(yield_star_memo_key(expr_ty, is_async, 0)) {
				y_ty = cy
				need_y = false
			}
		}
		if need_r {
			if cr := c.index_type_l1.get(yield_star_memo_key(expr_ty, is_async, yield_star_memo_ret)) {
				r_ty = cr
				need_r = false
			}
		}
		if !need_y && !need_r {
			return y_ty, r_ty
		}
	}
	orig_need_y := need_y
	orig_need_r := need_r
	ry, rr := c.get_yield_star_types_inner(expr_ty, need_y, need_r, is_async, is_async, true,
		false, mem.nil_signature_id, depth)
	if orig_need_y {
		y_ty = ry
		if use_memo {
			c.index_type_l1.set(yield_star_memo_key(expr_ty, is_async, 0), y_ty)
		}
	}
	if orig_need_r {
		r_ty = rr
		if use_memo {
			c.index_type_l1.set(yield_star_memo_key(expr_ty, is_async, yield_star_memo_ret),
				r_ty)
		}
	}
	return y_ty, r_ty
}

fn (mut c Checker) get_yield_star_types_inner(expr_ty mem.TypeId, want_y bool, want_r bool, is_async bool, try_async bool, try_iter bool, pre_next_checked bool, pre_next_sig mem.SignatureId, depth int) (mem.TypeId, mem.TypeId) {
	if expr_ty == mem.nil_type_id || (c.store.flags(expr_ty) & tf_any) != 0 {
		return c.store.any_type, c.store.any_type
	}
	if depth > 16 {
		return expr_ty, c.store.any_type
	}
	mut y_ty := expr_ty
	mut r_ty := c.store.any_type
	mut need_y := want_y
	mut need_r := want_r
	d := c.store.get(expr_ty)
	matched, my, mr, m_ny, m_nr := c.match_yield_star_builtin_ref(expr_ty, d, need_y, need_r)
	if matched {
		if need_y {
			y_ty = my
		}
		if need_r {
			r_ty = mr
		}
		need_y = m_ny
		need_r = m_nr
		if !need_y && !need_r {
			return y_ty, r_ty
		}
	}
	mut atoms := [2]mem.AtomId{}
	mut atoms_len := 0
	if try_async && c.async_iter_atom != mem.empty_atom_id {
		atoms[atoms_len] = c.async_iter_atom
		atoms_len++
	}
	if try_iter && c.iter_atom != mem.empty_atom_id {
		atoms[atoms_len] = c.iter_atom
		atoms_len++
	}
	for ai in 0 .. atoms_len {
		if !need_y && !need_r {
			break
		}
		iter_atom := atoms[ai]
		if prop := c.get_property_of_type(expr_ty, iter_atom) {
			csigs := c.get_call_signatures_of_type(prop.prop_type)
			mut zero_sig := mem.nil_signature_id
			if need_y {
				for cs in csigs {
					if c.store.get_sig(cs).min_arg_count == 0 {
						zero_sig = cs
						break
					}
				}
			}
			first_sig := if need_r && csigs.len > 0 { csigs[0] } else { mem.nil_signature_id }
			unsafe {
				csigs.free()
			}
			if zero_sig != mem.nil_signature_id && first_sig != mem.nil_signature_id
				&& zero_sig == first_sig {
				gen_ty := c.get_sig_ret_type(zero_sig)
				if gen_ty != expr_ty && gen_ty != mem.nil_type_id {
					return c.get_yield_star_types_inner(gen_ty, true, true, is_async, is_async,
						true, false, mem.nil_signature_id, depth + 1)
				}
			} else {
				if zero_sig != mem.nil_signature_id {
					gen_ty := c.get_sig_ret_type(zero_sig)
					if gen_ty != expr_ty && gen_ty != mem.nil_type_id {
						ry, _ := c.get_yield_star_types_inner(gen_ty, true, false, is_async,
							is_async, true, false, mem.nil_signature_id, depth + 1)
						y_ty = ry
						need_y = false
						if !need_r {
							return y_ty, r_ty
						}
					}
				}
				if first_sig != mem.nil_signature_id {
					gen_r_ty := c.get_sig_ret_type(first_sig)
					if gen_r_ty != expr_ty && gen_r_ty != mem.nil_type_id {
						_, rr := c.get_yield_star_types_inner(gen_r_ty, false, true, is_async,
							is_async, true, false, mem.nil_signature_id, depth + 1)
						r_ty = rr
						need_r = false
						if !need_y {
							return y_ty, r_ty
						}
					}
				}
			}
		}
	}
	if need_y || need_r {
		if pre_next_checked {
			if pre_next_sig != mem.nil_signature_id {
				y_ty, r_ty, _, _ = c.extract_yield_star_from_next_sig(pre_next_sig, y_ty, r_ty,
					need_y, need_r)
			}
		} else if c.next_atom != mem.empty_atom_id {
			if next_prop := c.get_property_of_type(expr_ty, c.next_atom) {
				nsigs := c.get_call_signatures_of_type(next_prop.prop_type)
				if nsigs.len > 0 {
					ns0 := nsigs[0]
					unsafe {
						nsigs.free()
					}
					y_ty, r_ty, _, _ = c.extract_yield_star_from_next_sig(ns0, y_ty, r_ty, need_y,
						need_r)
				} else {
					unsafe {
						nsigs.free()
					}
				}
			}
		}
	}
	return y_ty, r_ty
}

@[noinline]
fn (mut c Checker) check_and_get_yield_star_types(expr mem.NodeId, expr_ty mem.TypeId, want_y bool, is_async bool) (mem.TypeId, mem.TypeId) {
	if expr_ty == mem.nil_type_id {
		return c.store.any_type, c.store.any_type
	}
	ef := c.store.flags(expr_ty)
	if (ef & tf_any) != 0 {
		return c.store.any_type, c.store.any_type
	}
	if expr_ty == c.store.error_type || (ef & tf_never) != 0 {
		return c.get_yield_star_types_ex(expr_ty, want_y, true, is_async, 0)
	}
	use_memo := c.can_memo_yield_star(expr_ty)
	mut y_ty := expr_ty
	mut r_ty := c.store.any_type
	mut need_y := want_y
	mut need_r := true
	mut iter_ok := false
	mut ok_cached := false
	if use_memo {
		if cok := c.index_type_l1.get(yield_star_memo_key(expr_ty, is_async, yield_star_memo_ok)) {
			iter_ok = cok == mem.TypeId(2)
			ok_cached = true
		}
		if need_y {
			if cy := c.index_type_l1.get(yield_star_memo_key(expr_ty, is_async, 0)) {
				y_ty = cy
				need_y = false
			}
		}
		if need_r {
			if cr := c.index_type_l1.get(yield_star_memo_key(expr_ty, is_async, yield_star_memo_ret)) {
				r_ty = cr
				need_r = false
			}
		}
		if ok_cached && !need_y && !need_r {
			if !iter_ok && expr != mem.nil_node_id && c.can_emit_diag() {
				code := if is_async { u32(2504) } else { u32(2488) }
				c.error_at_node(expr, code, c.type_to_string(expr_ty))
			}
			return y_ty, r_ty
		}
	}
	orig_need_y := need_y
	orig_need_r := need_r
	mut need_try_async := is_async && c.async_iter_atom != mem.empty_atom_id
	mut need_try_iter := true
	d := c.store.get(expr_ty)
	if !ok_cached {
		if need_try_async {
			need_try_async = false
			if aprop := c.get_property_of_type(expr_ty, c.async_iter_atom) {
				if (c.store.flags(aprop.prop_type) & tf_any) != 0 {
					iter_ok = true
				} else {
					asigs := c.get_call_signatures_of_type(aprop.prop_type)
					mut a_zero_sig := mem.nil_signature_id
					for cs in asigs {
						if c.store.get_sig(cs).min_arg_count == 0 {
							a_zero_sig = cs
							break
						}
					}
					a_first_sig := if asigs.len > 0 { asigs[0] } else { mem.nil_signature_id }
					unsafe {
						asigs.free()
					}
					if a_zero_sig != mem.nil_signature_id {
						iter_ok = true
					}
					y_sig := if need_y { a_zero_sig } else { mem.nil_signature_id }
					r_sig := if need_r { a_first_sig } else { mem.nil_signature_id }
					if y_sig != mem.nil_signature_id && r_sig != mem.nil_signature_id
						&& y_sig == r_sig {
						gen_ty := c.get_sig_ret_type(y_sig)
						if gen_ty != expr_ty && gen_ty != mem.nil_type_id {
							ry, rr := c.get_yield_star_types_inner(gen_ty, true, true, is_async,
								is_async, true, false, mem.nil_signature_id, 1)
							y_ty = ry
							r_ty = rr
							need_y = false
							need_r = false
						}
					} else {
						if y_sig != mem.nil_signature_id {
							gen_ty := c.get_sig_ret_type(y_sig)
							if gen_ty != expr_ty && gen_ty != mem.nil_type_id {
								ry, _ := c.get_yield_star_types_inner(gen_ty, true, false,
									is_async, is_async, true, false, mem.nil_signature_id, 1)
								y_ty = ry
								need_y = false
							}
						}
						if r_sig != mem.nil_signature_id {
							gen_r_ty := c.get_sig_ret_type(r_sig)
							if gen_r_ty != expr_ty && gen_r_ty != mem.nil_type_id {
								_, rr := c.get_yield_star_types_inner(gen_r_ty, false, true,
									is_async, is_async, true, false, mem.nil_signature_id, 1)
								r_ty = rr
								need_r = false
							}
						}
					}
				}
			} else if (d.kind == .type_reference || d.kind == .interface)
				&& d.symbol != nil_global_symbol_id {
				na := c.env.get_symbol_compact(d.symbol).name_atom
				if na == c.async_gen_atom || na == c.async_iter_if_atom {
					iter_ok = true
				}
			}
		}
		if need_y || need_r {
			matched, my, mr, m_ny, m_nr := c.match_yield_star_builtin_ref(expr_ty, d, need_y,
				need_r)
			if matched {
				if need_y {
					y_ty = my
				}
				if need_r {
					r_ty = mr
				}
				need_y = m_ny
				need_r = m_nr
			}
		}
		if !iter_ok {
			if c.is_array_type(expr_ty) || d.kind == .tuple || (ef & tf_string_like) != 0 {
				iter_ok = true
			} else if d.kind == .type_reference && d.type0 != mem.nil_type_id {
				sym_id := c.store.get(d.type0).symbol
				if sym_id != nil_global_symbol_id {
					na := c.env.get_symbol_compact(sym_id).name_atom
					if c.is_builtin_sync_iterable_name(na) {
						iter_ok = true
					}
				}
			}
		}
		if !iter_ok && (ef & (tf_union | tf_type_parameter)) != 0 {
			_, ok := c.try_get_iterated_type_in_array(expr_ty, 0)
			iter_ok = ok
		} else if !iter_ok {
			need_try_iter = false
			if c.iter_atom != mem.empty_atom_id {
				if prop := c.get_property_of_type(expr_ty, c.iter_atom) {
					csigs := c.get_call_signatures_of_type(prop.prop_type)
					mut iter_zero_sig := mem.nil_signature_id
					for cs in csigs {
						if c.store.get_sig(cs).min_arg_count == 0 {
							iter_zero_sig = cs
							break
						}
					}
					first_sig := if need_r && csigs.len > 0 {
						csigs[0]
					} else {
						mem.nil_signature_id
					}
					unsafe {
						csigs.free()
					}
					mut iter_obj := mem.nil_type_id
					mut pre_next_checked := false
					mut pre_next_sig := mem.nil_signature_id
					if iter_zero_sig != mem.nil_signature_id {
						iter_obj = c.get_sig_ret_type(iter_zero_sig)
						if iter_obj == mem.nil_type_id
							|| (c.store.flags(iter_obj) & tf_any) != 0 {
							iter_ok = true
						} else if c.next_atom != mem.empty_atom_id {
							pre_next_checked = true
							if next_prop := c.get_property_of_type(iter_obj, c.next_atom) {
								nsigs := c.get_call_signatures_of_type(next_prop.prop_type)
								if nsigs.len > 0 {
									pre_next_sig = nsigs[0]
									iter_ok = true
								}
								unsafe {
									nsigs.free()
								}
							}
						}
					}
					if need_y || need_r {
						y_sig := if need_y { iter_zero_sig } else { mem.nil_signature_id }
						if y_sig != mem.nil_signature_id && first_sig != mem.nil_signature_id
							&& y_sig == first_sig {
							if iter_obj != expr_ty && iter_obj != mem.nil_type_id {
								ry, rr := c.get_yield_star_types_inner(iter_obj, true, true,
									is_async, is_async, true, pre_next_checked, pre_next_sig, 1)
								y_ty = ry
								r_ty = rr
								need_y = false
								need_r = false
							}
						} else {
							if y_sig != mem.nil_signature_id && iter_obj != expr_ty
								&& iter_obj != mem.nil_type_id {
								ry, _ := c.get_yield_star_types_inner(iter_obj, true, false,
									is_async, is_async, true, pre_next_checked, pre_next_sig, 1)
								y_ty = ry
								need_y = false
							}
							if need_r && first_sig != mem.nil_signature_id {
								if first_sig == iter_zero_sig {
									if iter_obj != expr_ty && iter_obj != mem.nil_type_id {
										_, rr := c.get_yield_star_types_inner(iter_obj, false,
											true, is_async, is_async, true, pre_next_checked,
											pre_next_sig, 1)
										r_ty = rr
										need_r = false
									}
								} else {
									gen_r_ty := c.get_sig_ret_type(first_sig)
									if gen_r_ty != expr_ty && gen_r_ty != mem.nil_type_id {
										_, rr := c.get_yield_star_types_inner(gen_r_ty, false,
											true, is_async, is_async, true, false,
											mem.nil_signature_id, 1)
										r_ty = rr
										need_r = false
									}
								}
							}
						}
					}
				}
			}
		}
		if use_memo {
			c.index_type_l1.set(yield_star_memo_key(expr_ty, is_async, yield_star_memo_ok),
				if iter_ok { mem.TypeId(2) } else { mem.TypeId(1) })
		}
	}
	if !iter_ok && expr != mem.nil_node_id && c.can_emit_diag() {
		code := if is_async { u32(2504) } else { u32(2488) }
		c.error_at_node(expr, code, c.type_to_string(expr_ty))
	}
	if need_y || need_r {
		ry, rr := c.get_yield_star_types_inner(expr_ty, need_y, need_r, is_async, need_try_async,
			need_try_iter, false, mem.nil_signature_id, 0)
		if need_y {
			y_ty = ry
		}
		if need_r {
			r_ty = rr
		}
	}
	if use_memo {
		if orig_need_y {
			c.index_type_l1.set(yield_star_memo_key(expr_ty, is_async, 0), y_ty)
		}
		if orig_need_r {
			c.index_type_l1.set(yield_star_memo_key(expr_ty, is_async, yield_star_memo_ret),
				r_ty)
		}
	}
	return y_ty, r_ty
}

pub fn (mut c Checker) get_yield_star_yielded_type(expr_ty mem.TypeId) mem.TypeId {
	y_ty, _ := c.get_yield_star_types_ex(expr_ty, true, false, true, 0)
	return y_ty
}

fn (mut c Checker) collect_yield_types(node mem.NodeId, is_async bool, mut out []mem.TypeId) {
	if node == mem.nil_node_id {
		return
	}
	k := c.sf.kind(node)
	if k == .yield_expression {
		ast_tok := c.sf.tree.get_node_field_row(node, &ast.slot_asterisk_token)
		expr := c.sf.tree.expression_of(node)
		if expr != mem.nil_node_id {
			expr_ty := c.check_expression(expr)
			if ast_tok != mem.nil_node_id {
				y_ty, _ := c.get_yield_star_types_ex(expr_ty, true, false, is_async, 0)
				out << y_ty
			} else {
				out << c.get_widened_type(expr_ty)
			}
		} else {
			out << c.store.undefined_type
		}
		return
	}
	if ast.is_function_like_kind(k) {
		return
	}
	match k {
		.block {
			for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
				c.collect_yield_types(st, is_async, mut out)
			}
		}
		.expression_statement, .return_statement, .parenthesized_expression, .await_expression,
		.as_expression, .satisfies_expression, .non_null_expression {
			c.collect_yield_types(c.sf.tree.expression_of(node), is_async, mut out)
		}
		.variable_statement {
			dl := c.sf.tree.get_node_field_row(node, &ast.slot_declaration_list)
			c.collect_yield_types(dl, is_async, mut out)
		}
		.variable_declaration_list {
			for d in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_declarations)) {
				c.collect_yield_types(c.sf.tree.initializer_of(d), is_async, mut out)
			}
		}
		.if_statement {
			c.collect_yield_types(c.sf.tree.expression_of(node), is_async, mut out)
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_then_statement),
				is_async, mut out)
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_else_statement),
				is_async, mut out)
		}
		.try_statement {
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_try_block),
				is_async, mut out)
			cc := c.sf.tree.get_node_field_row(node, &ast.slot_catch_clause)
			if cc != mem.nil_node_id {
				c.collect_yield_types(c.sf.tree.get_node_field_row(cc, &ast.slot_block), is_async,
					mut out)
			}
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_finally_block),
				is_async, mut out)
		}
		.for_statement, .for_in_statement, .for_of_statement, .while_statement, .do_statement,
		.labeled_statement {
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_statement),
				is_async, mut out)
		}
		.switch_statement {
			cb := c.sf.tree.get_node_field_row(node, &ast.slot_case_block)
			if cb != mem.nil_node_id {
				for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cb, &ast.slot_clauses)) {
					for st in c.sf.tree.list_slice(c.sf.tree.statements_of(cl)) {
						c.collect_yield_types(st, is_async, mut out)
					}
				}
			}
		}
		.binary_expression {
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_left), is_async,
				mut out)
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_right), is_async,
				mut out)
		}
		.call_expression {
			c.collect_yield_types(c.sf.tree.expression_of(node), is_async, mut out)
			for arg in c.sf.tree.list_slice(c.sf.tree.arguments_of(node)) {
				c.collect_yield_types(arg, is_async, mut out)
			}
		}
		.conditional_expression {
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_condition),
				is_async, mut out)
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_when_true),
				is_async, mut out)
			c.collect_yield_types(c.sf.tree.get_node_field_row(node, &ast.slot_when_false),
				is_async, mut out)
		}
		.array_literal_expression {
			for el in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_elements)) {
				c.collect_yield_types(el, is_async, mut out)
			}
		}
		.object_literal_expression {
			for prop in c.sf.tree.list_slice(c.sf.tree.properties_of(node)) {
				pk := c.sf.kind(prop)
				if pk == .property_assignment {
					c.collect_yield_types(c.sf.tree.initializer_of(prop), is_async, mut out)
				} else if pk == .spread_assignment {
					c.collect_yield_types(c.sf.tree.expression_of(prop), is_async, mut out)
				}
			}
		}
		else {}
	}
}

pub fn (mut c Checker) get_yield_star_return_type(expr_ty mem.TypeId) mem.TypeId {
	_, r_ty := c.get_yield_star_types_ex(expr_ty, false, true, true, 0)
	return r_ty
}

fn (mut c Checker) collect_return_types(node mem.NodeId, mut out []mem.TypeId) {
	if node == mem.nil_node_id {
		return
	}
	k := c.sf.kind(node)
	if k == .return_statement {
		expr := c.sf.tree.expression_of(node)
		if expr != mem.nil_node_id {
			mut ret_e := expr
			for ret_e != mem.nil_node_id && c.sf.kind(ret_e) == .parenthesized_expression {
				ret_e = c.sf.tree.expression_of(ret_e)
			}
			if ret_e != mem.nil_node_id && !c.suppress_errors
				&& c.resolving_type_nodes.count() == 0 && c.resolving_members.count() == 0
				&& c.instantiation_depth == 0
				&& c.sf.kind(ret_e) in [.jsx_element, .jsx_self_closing_element, .jsx_fragment] {
				jsx_elem := c.get_jsx_element_type()
				if jsx_elem != mem.nil_type_id && (c.store.flags(jsx_elem) & tf_any) == 0 {
					out << jsx_elem
					return
				}
			}
			out << c.check_expression(expr)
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
	} else if k == .for_statement || k == .for_in_statement || k == .for_of_statement
		|| k == .while_statement || k == .do_statement || k == .labeled_statement {
		c.collect_return_types(c.sf.tree.get_node_field_row(node, &ast.slot_statement), mut out)
	} else if k == .switch_statement {
		cb := c.sf.tree.get_node_field_row(node, &ast.slot_case_block)
		if cb != mem.nil_node_id {
			for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cb, &ast.slot_clauses)) {
				for st in c.sf.tree.list_slice(c.sf.tree.statements_of(cl)) {
					c.collect_return_types(st, mut out)
				}
			}
		}
	}
}

fn (mut c Checker) wrap_in_promise_type(inner mem.TypeId) mem.TypeId {
	gid := c.env.lookup_global_atom(c.promise_atom)
	if gid != nil_global_symbol_id {
		ptarget := c.get_declared_type_of_symbol(gid)
		return c.create_type_reference_fast(ptarget, ptr_view(unsafe { &inner }, 1))
	}
	return inner
}

// ── Member & Signature Lookups ────────────────────────────────────────────────

fn (c &Checker) has_resolving_tr_props(ty mem.TypeId) bool {
	for i := c.resolving_tr_props_len - 1; i >= 0; i-- {
		if c.resolving_tr_props[i].ty == ty {
			return true
		}
	}
	return false
}

fn (c &Checker) find_resolving_tr_prop(ty mem.TypeId, atom mem.AtomId) ?PropertyInfo {
	if atom == mem.empty_atom_id {
		return none
	}
	for i := c.resolving_tr_props_len - 1; i >= 0; i-- {
		slot := c.resolving_tr_props[i]
		if slot.ty == ty && !isnil(slot.props) {
			unsafe {
				for j in 0 .. slot.len {
					p := slot.props[j]
					if p.name_atom == atom {
						return p
					}
				}
			}
			return none
		}
	}
	return none
}

const max_prop_lookup_depth = 64

pub fn (mut c Checker) get_property_of_type(ty mem.TypeId, atom mem.AtomId) ?PropertyInfo {
	return c.get_property_of_type_ex_depth(ty, atom, mem.nil_type_id, 0)
}

fn (mut c Checker) get_property_of_type_ex(ty mem.TypeId, atom mem.AtomId, this_target mem.TypeId) ?PropertyInfo {
	return c.get_property_of_type_ex_depth(ty, atom, this_target, 0)
}

@[noinline]
fn (mut c Checker) get_property_of_union_ex(ty mem.TypeId, d_head &TypeData, atom mem.AtomId, depth int) ?PropertyInfo {
	if d_head.scalar1 == 0 {
		return none
	}
	can_cache := c.in_progress_props.len == 0 && c.resolving_tr_props_len == 0
	cache_key := (u64(u32(ty)) << 32) | u64(atom)
	if can_cache {
		if cached := c.lazy_prop_map.get(cache_key) {
			if cached == 0xffff_ffff {
				return none
			}
			return c.lazy_prop_from_cache_entry(atom, cached)
		}
		if c.store.shared && d_head.scalar1 >= 3 {
			if sp := c.store.get_union_property_cached(ty, atom, false) {
				c.lazy_props << sp
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return sp
			}
		}
	}
	if c.resolving_lazy_props.contains(cache_key) {
		return none
	}
	seq0 := c.rules.cycle_seq
	lim0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	c.resolving_lazy_props.set(cache_key, 1)
	first_p := c.get_property_of_type_ex_depth(c.store.type_list_at(d_head.scalar0),
		atom, mem.nil_type_id, depth + 1) or {
		c.resolving_lazy_props.delete(cache_key)
		if can_cache && c.resolving_members.count() == 0 {
			c.lazy_prop_map.set(cache_key, 0xffff_ffff)
		}
		return none
	}
	if d_head.scalar1 == 1 {
		c.resolving_lazy_props.delete(cache_key)
		return first_p
	}
	n_u := int(d_head.scalar1)
	mut s_pt := [8]mem.TypeId{}
	mut s_wt := [8]mem.TypeId{}
	mut pt_cnt := 1
	mut wt_cnt := 1
	mut h_pt := if n_u > 8 { []mem.TypeId{cap: n_u} } else { empty_view[mem.TypeId]() }
	mut h_wt := if n_u > 8 { []mem.TypeId{cap: n_u} } else { empty_view[mem.TypeId]() }
	if n_u <= 8 {
		s_pt[0] = first_p.prop_type
		s_wt[0] = c.store.prop_write_type(first_p)
	} else {
		h_pt << first_p.prop_type
		h_wt << c.store.prop_write_type(first_p)
	}
	mut is_opt := first_p.is_optional()
	mut any_ro := first_p.is_readonly()
	first_df := first_p.decl_file()
	first_dn := c.store.prop_decl_node(first_p)
	mut all_same_dn := first_df != mem.nil_file_id && first_dn != mem.nil_node_id
	mut any_read_restricted := first_p.is_private() || first_p.is_protected()
	mut max_read_vis := if first_p.is_private() {
		u8(2)
	} else if first_p.is_protected() {
		u8(1)
	} else {
		u8(0)
	}
	for i in 1 .. d_head.scalar1 {
		op := c.get_property_of_type_ex_depth(c.store.type_list_at(d_head.scalar0 + i),
			atom, mem.nil_type_id, depth + 1) or {
			if n_u > 8 {
				unsafe {
					h_pt.free()
					h_wt.free()
				}
			}
			c.resolving_lazy_props.delete(cache_key)
			if can_cache && c.resolving_members.count() == 0 {
				c.lazy_prop_map.set(cache_key, 0xffff_ffff)
			}
			return none
		}
		if all_same_dn {
			op_df := op.decl_file()
			op_dn := c.store.prop_decl_node(op)
			if op_dn == mem.nil_node_id || op_df != first_df || op_dn != first_dn {
				all_same_dn = false
			}
		}
		if op.is_private() {
			any_read_restricted = true
			max_read_vis = 2
		} else if op.is_protected() {
			any_read_restricted = true
			if max_read_vis < 1 {
				max_read_vis = 1
			}
		}
		op_wt := c.store.prop_write_type(op)
		if n_u <= 8 {
			mut seen_p := false
			for pi in 0 .. pt_cnt {
				if s_pt[pi] == op.prop_type {
					seen_p = true
					break
				}
			}
			if !seen_p {
				s_pt[pt_cnt] = op.prop_type
				pt_cnt++
			}
			mut seen_w := false
			for wi in 0 .. wt_cnt {
				if s_wt[wi] == op_wt {
					seen_w = true
					break
				}
			}
			if !seen_w {
				s_wt[wt_cnt] = op_wt
				wt_cnt++
			}
		} else {
			if !arr_contains_type_id(h_pt, op.prop_type) {
				h_pt << op.prop_type
			}
			if !arr_contains_type_id(h_wt, op_wt) {
				h_wt << op_wt
			}
		}
		if op.is_optional() {
			is_opt = true
		}
		if op.is_readonly() {
			any_ro = true
		}
	}
	mut same_decl := false
	if any_read_restricted {
		if all_same_dn {
			same_decl = c.decl_class_of_prop_node(first_df, first_dn) != mem.nil_node_id
		} else {
			first_cls := c.decl_class_of_prop_node(first_df, first_dn)
			same_decl = first_cls != mem.nil_node_id
			if same_decl {
				for i in 1 .. d_head.scalar1 {
					op := c.get_property_of_type_ex_depth(c.store.type_list_at(d_head.scalar0 + i),
						atom, mem.nil_type_id, depth + 1) or {
						same_decl = false
						break
					}
					op_df := op.decl_file()
					op_cls := c.decl_class_of_prop_node(op_df, c.store.prop_decl_node(op))
					if op_cls == mem.nil_node_id || op_df != first_df || op_cls != first_cls {
						same_decl = false
						break
					}
				}
			}
		}
	}
	c.resolving_lazy_props.delete(cache_key)
	if !same_decl && any_read_restricted {
		if n_u > 8 {
			unsafe {
				h_pt.free()
				h_wt.free()
			}
		}
		if can_cache && c.resolving_members.count() == 0 {
			c.lazy_prop_map.set(cache_key, 0xffff_ffff)
		}
		return none
	}
	pt_res := if n_u <= 8 {
		if pt_cnt == 1 {
			s_pt[0]
		} else if pt_cnt == 2 {
			c.get_union_type_2(s_pt[0], s_pt[1])
		} else {
			c.get_union_type(ptr_view(unsafe { &s_pt[0] }, pt_cnt))
		}
	} else if h_pt.len == 1 {
		h_pt[0]
	} else {
		c.get_union_type(h_pt)
	}
	wt_res := if n_u <= 8 {
		if wt_cnt == 1 {
			s_wt[0]
		} else if wt_cnt == 2 {
			c.get_union_type_2(s_wt[0], s_wt[1])
		} else {
			c.get_union_type(ptr_view(unsafe { &s_wt[0] }, wt_cnt))
		}
	} else if h_wt.len == 1 {
		h_wt[0]
	} else {
		c.get_union_type(h_wt)
	}
	if n_u > 8 {
		unsafe {
			h_pt.free()
			h_wt.free()
		}
	}
	res_priv := same_decl && max_read_vis == 2
	res_prot := same_decl && max_read_vis == 1
	res_df := if same_decl && max_read_vis > 0 { first_df } else { mem.nil_file_id }
	res_dn := if same_decl && max_read_vis > 0 { first_dn } else { mem.nil_node_id }
	res_p := c.store.make_prop(atom, nil_global_symbol_id, pt_res, wt_res,
		pack_prop_flags(is_opt, any_ro, false, false, res_priv, res_prot, false),
		res_df, res_dn)
	if can_cache && c.resolving_members.count() == 0 {
		pub_p := if c.store.shared && d_head.scalar1 >= 3 && c.rules.cycle_seq == seq0
			&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
			c.store.set_union_property_cached(ty, atom, false, res_p)
		} else {
			res_p
		}
		c.lazy_props << pub_p
		c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
		return pub_p
	}
	return res_p
}

@[inline]
fn prop_vis_rank(p PropertyInfo) u8 {
	if p.is_private() {
		return u8(2)
	}
	if p.is_protected() {
		return u8(1)
	}
	return u8(0)
}

@[noinline]
fn (mut c Checker) apply_intersection_prop_vis(atom mem.AtomId, res_p PropertyInfo, best_vis_mp PropertyInfo, min_read_vis u8) PropertyInfo {
	best_df := best_vis_mp.decl_file()
	best_dn := c.store.prop_decl_node(best_vis_mp)
	if best_df != res_p.decl_file() || best_dn != c.store.prop_decl_node(res_p) {
		return c.store.make_prop(atom, res_p.symbol, res_p.prop_type,
			c.store.prop_write_type(res_p), pack_prop_flags(res_p.is_optional(),
				res_p.is_readonly(), res_p.is_method(), res_p.is_static(),
				min_read_vis == 2, min_read_vis == 1, res_p.is_abstract()),
			best_df, best_dn)
	}
	mut out := res_p
	out.set_private(min_read_vis == 2)
	out.set_protected(min_read_vis == 1)
	return out
}

@[noinline]
fn (mut c Checker) get_property_of_intersection_diff_slow(base_idx u32, n_i u32, atom mem.AtomId, eff_this_target mem.TypeId, depth int, start_i u32, init_res PropertyInfo, init_min_vis u8, init_best_vis PropertyInfo, init_vis_changed bool, diff_mp PropertyInfo) PropertyInfo {
	mut res_p := init_res
	mut min_read_vis := init_min_vis
	mut best_vis_mp := init_best_vis
	mut vis_changed := init_vis_changed
	mut s_pt := [8]mem.TypeId{}
	mut s_wt := [8]mem.TypeId{}
	s_pt[0] = res_p.prop_type
	s_wt[0] = c.store.prop_write_type(res_p)
	mut pt_cnt := 1
	mut wt_cnt := 1
	mut h_pt := empty_view[mem.TypeId]()
	mut h_wt := empty_view[mem.TypeId]()
	cap_n := int(n_i)
	for i := start_i; i < n_i; i++ {
		mp := if i == start_i {
			diff_mp
		} else {
			m := c.store.type_list_at(base_idx + i)
			c.get_property_of_type_ex_depth(m, atom, eff_this_target, depth + 1) or { continue }
		}
		mvis := prop_vis_rank(mp)
		if mvis < min_read_vis {
			min_read_vis = mvis
			best_vis_mp = mp
			vis_changed = true
		}
		if h_pt.len == 0 {
			mut seen_p := false
			for pi in 0 .. pt_cnt {
				if s_pt[pi] == mp.prop_type {
					seen_p = true
					break
				}
			}
			if !seen_p {
				if pt_cnt < 8 {
					s_pt[pt_cnt] = mp.prop_type
					pt_cnt++
				} else {
					h_pt = []mem.TypeId{cap: cap_n}
					for pi in 0 .. 8 {
						h_pt << s_pt[pi]
					}
					h_pt << mp.prop_type
				}
			}
		} else if !arr_contains_type_id(h_pt, mp.prop_type) {
			h_pt << mp.prop_type
		}
		mp_wt := c.store.prop_write_type(mp)
		if h_wt.len == 0 {
			mut seen_w := false
			for wi in 0 .. wt_cnt {
				if s_wt[wi] == mp_wt {
					seen_w = true
					break
				}
			}
			if !seen_w {
				if wt_cnt < 8 {
					s_wt[wt_cnt] = mp_wt
					wt_cnt++
				} else {
					h_wt = []mem.TypeId{cap: cap_n}
					for wi in 0 .. 8 {
						h_wt << s_wt[wi]
					}
					h_wt << mp_wt
				}
			}
		} else if !arr_contains_type_id(h_wt, mp_wt) {
			h_wt << mp_wt
		}
		res_p.set_optional(res_p.is_optional() && mp.is_optional())
		res_p.set_readonly(res_p.is_readonly() || mp.is_readonly())
	}
	pt_u := if h_pt.len > 0 {
		c.get_intersection_type(h_pt)
	} else if pt_cnt == 1 {
		s_pt[0]
	} else if pt_cnt == 2 {
		c.get_intersection_type_2(s_pt[0], s_pt[1])
	} else {
		c.get_intersection_type(ptr_view(unsafe { &s_pt[0] }, pt_cnt))
	}
	wt_u := if h_wt.len > 0 {
		c.get_intersection_type(h_wt)
	} else if wt_cnt == 1 {
		s_wt[0]
	} else if wt_cnt == 2 {
		c.get_intersection_type_2(s_wt[0], s_wt[1])
	} else {
		c.get_intersection_type(ptr_view(unsafe { &s_wt[0] }, wt_cnt))
	}
	res_p = c.store.with_prop_types(res_p, pt_u, wt_u)
	if vis_changed {
		res_p = c.apply_intersection_prop_vis(atom, res_p, best_vis_mp, min_read_vis)
	}
	if h_pt.len > 0 {
		unsafe {
			h_pt.free()
		}
	}
	if h_wt.len > 0 {
		unsafe {
			h_wt.free()
		}
	}
	return res_p
}

@[noinline]
fn (mut c Checker) get_property_of_intersection_ex(ty mem.TypeId, d_head &TypeData, atom mem.AtomId, this_target mem.TypeId, depth int) ?PropertyInfo {
	eff_this_target := if this_target != mem.nil_type_id { this_target } else { ty }
	use_lazy_cache := this_target == mem.nil_type_id || this_target == ty
	can_sh_cache := use_lazy_cache && c.in_progress_props.len == 0 && c.resolving_tr_props_len == 0
	cache_key := (u64(u32(ty)) << 32) | u64(atom)
	base_idx := d_head.scalar0
	n_i := d_head.scalar1
	if use_lazy_cache {
		if cached := c.lazy_prop_map.get(cache_key) {
			if cached == 0xffff_ffff {
				return none
			}
			return c.lazy_prop_from_cache_entry(atom, cached)
		}
		if can_sh_cache && c.store.shared && n_i >= 3 {
			hit, sp := c.store.get_intersection_property_cached(ty, u32(atom))
			if hit {
				c.lazy_props << sp
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return sp
			}
		}
	}
	if c.resolving_lazy_props.contains(cache_key) {
		return none
	}
	seq0 := c.rules.cycle_seq
	lim0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	c.resolving_lazy_props.set(cache_key, 1)
	mut found_any := false
	mut res_p := PropertyInfo{}
	mut min_read_vis := u8(255)
	mut best_vis_mp := PropertyInfo{}
	mut vis_changed := false
	if n_i == 2 {
		m0 := c.store.type_list_at(base_idx)
		m1 := c.store.type_list_at(base_idx + 1)
		if p0 := c.get_property_of_type_ex_depth(m0, atom, eff_this_target, depth + 1) {
			found_any = true
			res_p = p0
			if p1 := c.get_property_of_type_ex_depth(m1, atom, eff_this_target, depth + 1) {
				pt0 := p0.prop_type
				pt1 := p1.prop_type
				if pt0 != pt1
					|| ((p0.decl_file_and_flags | p1.decl_file_and_flags) & (u32(prop_flag_has_write) << 24)) != 0 {
					wt0 := c.store.prop_write_type(p0)
					wt1 := c.store.prop_write_type(p1)
					if pt0 != pt1 || wt0 != wt1 {
						pt_u := if pt0 == pt1 {
							pt0
						} else {
							c.get_intersection_type_2(pt0, pt1)
						}
						wt_u := if wt0 == pt0 && wt1 == pt1 {
							pt_u
						} else if wt0 == wt1 {
							wt0
						} else {
							c.get_intersection_type_2(wt0, wt1)
						}
						res_p = c.store.with_prop_types(res_p, pt_u, wt_u)
					}
				}
				res_p.set_optional(res_p.is_optional() && p1.is_optional())
				res_p.set_readonly(res_p.is_readonly() || p1.is_readonly())
				v0 := prop_vis_rank(p0)
				if v0 > 0 {
					v1 := prop_vis_rank(p1)
					if v1 < v0 {
						res_p = c.apply_intersection_prop_vis(atom, res_p, p1, v1)
					}
				}
			}
		} else if p1 := c.get_property_of_type_ex_depth(m1, atom, eff_this_target, depth + 1) {
			found_any = true
			res_p = p1
		}
	} else {
		for i in 0 .. n_i {
			m := c.store.type_list_at(base_idx + i)
			mp := c.get_property_of_type_ex_depth(m, atom, eff_this_target, depth + 1) or {
				continue
			}
			if !found_any {
				found_any = true
				res_p = mp
				min_read_vis = prop_vis_rank(mp)
			} else {
				if mp.prop_type != res_p.prop_type
					|| (((mp.decl_file_and_flags | res_p.decl_file_and_flags) & (u32(prop_flag_has_write) << 24)) != 0
						&& c.store.prop_write_type(mp) != c.store.prop_write_type(res_p)) {
					res_p = c.get_property_of_intersection_diff_slow(base_idx, n_i, atom,
						eff_this_target, depth, i, res_p, min_read_vis, best_vis_mp,
						vis_changed, mp)
					vis_changed = false
					break
				}
				mvis := prop_vis_rank(mp)
				if mvis < min_read_vis {
					min_read_vis = mvis
					best_vis_mp = mp
					vis_changed = true
				}
				res_p.set_optional(res_p.is_optional() && mp.is_optional())
				res_p.set_readonly(res_p.is_readonly() || mp.is_readonly())
			}
		}
		if vis_changed {
			res_p = c.apply_intersection_prop_vis(atom, res_p, best_vis_mp, min_read_vis)
		}
	}
	c.resolving_lazy_props.delete(cache_key)
	if found_any {
		if use_lazy_cache {
			if can_sh_cache && c.store.shared && n_i >= 3
				&& c.resolving_members.count() == 0 && c.rules.cycle_seq == seq0
				&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
				c.store.set_intersection_property_cached(ty, u32(atom), res_p)
			}
			c.lazy_props << res_p
			c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
		}
		return res_p
	}
	if gop := c.get_global_object_property(atom) {
		if c.global_object_ty != ty {
			if use_lazy_cache {
				c.lazy_props << gop
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
			}
			return gop
		}
	}
	if use_lazy_cache {
		c.lazy_prop_map.set(cache_key, 0xffff_ffff)
	}
	return none
}

@[noinline]
fn (mut c Checker) get_property_of_conditional_ex(ty mem.TypeId, _ &TypeData, atom mem.AtomId, depth int) ?PropertyInfo {
	if !c.resolving_members.contains(u64(ty)) && c.resolving_members.count() < 12 {
		c.resolving_members.set(u64(ty), 1)
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty && (c.store.flags(con) & tf_any) == 0 {
			res := c.get_property_of_type_ex_depth(con, atom, mem.nil_type_id, depth + 1)
			if res != none {
				c.resolving_members.delete(u64(ty))
				return res
			}
		}
		true_t := c.cond_true_type(ty)
		if true_t != mem.nil_type_id {
			false_t := c.cond_false_type(ty)
			if false_t != mem.nil_type_id {
				upper := c.get_union_type_2(true_t, false_t)
				res := c.get_property_of_type_ex_depth(upper, atom, mem.nil_type_id,
					depth + 1)
				c.resolving_members.delete(u64(ty))
				return res
			}
		}
		c.resolving_members.delete(u64(ty))
	}
	return none
}

@[noinline]
fn (mut c Checker) get_property_of_array_type_ex(ty mem.TypeId, d_head &TypeData, atom mem.AtomId, this_target mem.TypeId) ?PropertyInfo {
	target := d_head.type0
	t_rm := c.resolve_structured_type_members(target)
	if p := c.store.find_property_in_members(t_rm, atom) {
		tp_list := c.get_type_parameters_of_type(target)
		if tp_list.len > 0 && d_head.scalar1 > 0 {
			mapper := if tp_list.len == 1 {
				c.store.create_simple_type_mapper(tp_list[0], c.store.type_list_at(d_head.scalar0))
			} else {
				args := c.store.type_list_slice(d_head.scalar0, d_head.scalar1)
				eff_args := c.pad_type_arguments_with_defaults(tp_list, args)
				c.store.create_type_mapper(tp_list, eff_args)
			}
			pt := c.instantiate_type(p.prop_type, mapper)
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, mapper) }
			inst_p := c.store.with_prop_types(p, pt, wt)
			if !c.store.has_this_type(target) {
				return inst_p
			}
			eff_this := if this_target != mem.nil_type_id { this_target } else { ty }
			return c.instantiate_this_in_prop_to(ty, eff_this, inst_p)
		}
		if !c.store.has_this_type(target) {
			return p
		}
		eff_this := if this_target != mem.nil_type_id { this_target } else { ty }
		return c.instantiate_this_in_prop_to(ty, eff_this, p)
	}
	if obj_prop := c.get_global_object_property(atom) {
		if c.global_object_ty != ty {
			return obj_prop
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) get_property_deferred_alias_tr_slow(ty mem.TypeId, d_head &TypeData, atom mem.AtomId, this_target mem.TypeId, depth int) (bool, ?PropertyInfo) {
	t0_d := c.store.get(d_head.type0)
	if (t0_d.object_flags & of_alias_target) != 0 && t0_d.symbol != nil_global_symbol_id
		&& c.resolving_declared_symbols.contains(u64(t0_d.symbol)) {
		return true, none
	}
	if c.is_deferred_cond_or_indexed_alias(d_head.type0)
		|| ((t0_d.object_flags & of_alias_target) != 0
			&& (!c.type_has_actual_type_parameter(ty)
				|| (c.store.flags(c.get_declared_type_of_symbol(t0_d.symbol)) & (tf_intersection | tf_union)) != 0)) {
		alias_key := (u64(u32(ty)) << 32) | u64(atom)
		if c.resolving_lazy_props.count() > 0 && c.resolving_lazy_props.contains(alias_key) {
			return true, none
		}
		if !c.resolving_members.contains(u64(ty)) {
			c.resolving_members.set(u64(ty), 1)
			expanded := c.expand_deferred_alias_type_ref(ty)
			c.resolving_members.delete(u64(ty))
			if expanded != mem.nil_type_id && expanded != ty {
				c.resolving_lazy_props.set(alias_key, 1)
				res := c.get_property_of_type_ex_depth(expanded, atom, this_target, depth + 1)
				c.resolving_lazy_props.delete(alias_key)
				if p := res {
					return true, p
				}
			}
		}
	}
	return false, none
}

@[noinline]
fn (mut c Checker) get_property_nonprim_or_global_this_slow(ty mem.TypeId, f TypeFlags, atom mem.AtomId, depth int) ?PropertyInfo {
	if (f & tf_non_primitive) != 0 {
		gid := c.env.lookup_global_atom(c.intern_atom('Object'))
		if gid != nil_global_symbol_id {
			obj_ty := c.get_declared_type_of_symbol(gid)
			if obj_ty != mem.nil_type_id && obj_ty != ty {
				return c.get_property_of_type_ex_depth(obj_ty, atom, mem.nil_type_id, depth + 1)
			}
		}
		return none
	}
	gid := c.env.lookup_global_atom(atom)
	if gid != nil_global_symbol_id && !c.resolving_symbols.contains(u64(gid)) {
		gty := c.get_type_of_symbol(gid)
		return PropertyInfo{
			name_atom: atom
			symbol:    gid
			prop_type: gty
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) get_property_unmaterialized_lazy_slow(ty mem.TypeId, d_head &TypeData, f TypeFlags, atom mem.AtomId, this_target mem.TypeId, depth int) (bool, ?PropertyInfo) {
	if c.resolving_members.count() == 0 || !c.resolving_members.contains(u64(ty)) {
		cache_key := (u64(u32(ty)) << 32) | u64(atom)
		if cached := c.lazy_prop_map.get(cache_key) {
			if cached == 0xffff_ffff {
				if !c.is_fn_prop_atom(atom) {
					if (f & (tf_null | tf_undefined | tf_void | tf_never)) == 0 {
						if obj_prop := c.get_global_object_property(atom) {
							if c.global_object_ty != ty {
								return true, obj_prop
							}
						}
					}
					return true, none
				}
			} else {
				p := c.lazy_prop_from_cache_entry(atom, cached)
				if (f & tf_intersection) == 0
					&& !c.store.has_this_type(if d_head.kind == .type_reference {
						d_head.type0
					} else {
						ty
					}) {
					return true, p
				}
				eff_this := if this_target != mem.nil_type_id { this_target } else { ty }
				return true, c.instantiate_this_in_prop_to(ty, eff_this, p)
			}
		}
	}
	mut fb := LazyPropFallbackState{}
	lres := c.try_get_property_of_type_lazy_depth(ty, atom, depth + 1, mut fb)
	fb.free()
	if lres.status == .found {
		if (f & tf_intersection) == 0
			&& !c.store.has_this_type(if d_head.kind == .type_reference {
				d_head.type0
			} else {
				ty
			}) {
			return true, lres.prop
		}
		eff_this := if this_target != mem.nil_type_id { this_target } else { ty }
		return true, c.instantiate_this_in_prop_to(ty, eff_this, lres.prop)
	}
	if lres.status == .not_found && !c.is_fn_prop_atom(atom) {
		if (f & (tf_null | tf_undefined | tf_void | tf_never)) == 0 {
			if obj_prop := c.get_global_object_property(atom) {
				if c.global_object_ty != ty {
					return true, obj_prop
				}
			}
		}
		return true, none
	}
	if lres.status == .not_found {
		is_noncallable_ref := (d_head.kind == .type_reference && d_head.type0 != mem.nil_type_id
			&& (c.store.get(d_head.type0).object_flags & of_alias_target) == 0)
			|| (d_head.kind == .object && (d_head.object_flags & of_instantiated) != 0
				&& d_head.type0 != mem.nil_type_id)
		if is_noncallable_ref {
			if base_rm := c.store.get_members(d_head.type0) {
				if base_rm.call_sigs_len == 0 && base_rm.ctor_sigs_len == 0
					&& base_rm.indices_len == 0 {
					if (f & (tf_null | tf_undefined | tf_void | tf_never)) == 0 {
						if obj_prop := c.get_global_object_property(atom) {
							if c.global_object_ty != ty {
								return true, obj_prop
							}
						}
					}
					return true, none
				}
			}
		}
	}
	return false, none
}

@[noinline]
fn (mut c Checker) get_property_post_rm_miss_slow(ty mem.TypeId, d_head &TypeData, f TypeFlags, rm &ResolvedMembers, atom mem.AtomId, depth int) ?PropertyInfo {
	if (f & tf_intersection) != 0 {
		for mi in 0 .. d_head.scalar1 {
			m := c.store.type_list_at(d_head.scalar0 + mi)
			if c.is_global_this_type(m) {
				if gp := c.get_property_of_type_ex_depth(m, atom, mem.nil_type_id, depth + 1) {
					return gp
				}
			} else if (c.store.flags(m) & tf_primitive) != 0 {
				boxed := c.get_apparent_type(m)
				if boxed != m && boxed != mem.nil_type_id {
					if bp := c.get_property_of_type_ex_depth(boxed, atom, mem.nil_type_id,
						depth + 1) {
						return bp
					}
				}
			}
		}
	}
	has_sigs := rm.call_sigs_len > 0 || rm.ctor_sigs_len > 0
	can_check_obj := (f & (tf_null | tf_undefined | tf_void | tf_never)) == 0
	if !has_sigs && !can_check_obj {
		return none
	}
	bloom_ptr := if has_sigs && can_check_obj {
		if c.augment_fn_ready && c.object_prop_ready {
			&c.augment_all_bloom
		} else {
			unsafe { &[4]u64(nil) }
		}
	} else if has_sigs {
		if c.augment_fn_ready {
			&c.augment_fn_bloom
		} else {
			unsafe { &[4]u64(nil) }
		}
	} else if c.object_prop_ready {
		&c.augment_obj_bloom
	} else {
		unsafe { &[4]u64(nil) }
	}
	if !isnil(bloom_ptr) && !augment_bloom_may_contain(bloom_ptr, atom) {
		return none
	}
	if has_sigs {
		if fn_prop := c.get_global_function_property(ty, atom) {
			return fn_prop
		}
	}
	if can_check_obj {
		if obj_prop := c.get_global_object_property(atom) {
			if c.global_object_ty != ty {
				return obj_prop
			}
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) get_property_of_type_ex_slow(ty mem.TypeId, d_head &TypeData, atom mem.AtomId, this_target mem.TypeId, depth int) ?PropertyInfo {
	f := d_head.flags
	existing_rm_id := if (f & (tf_object | tf_intersection)) != 0 {
		c.store.get_members_id(ty)
	} else {
		u32(0)
	}
	if c.resolving_tr_props_len > 0 {
		if p := c.find_resolving_tr_prop(ty, atom) {
			return p
		}
	}
	if c.in_progress_props.len > 0 {
		if props := c.in_progress_props[ty] {
			for p in props {
				if p.name_atom == atom {
					return p
				}
			}
			if resolved_p := c.resolve_in_progress_deferred_prop(ty, atom) {
				return resolved_p
			}
			return none
		}
	}
	if d_head.kind == .type_reference && d_head.type0 != mem.nil_type_id
		&& (c.store.types.get_unchecked(u32(d_head.type0)).object_flags & of_alias_target) != 0 {
		done_alias, alias_res := c.get_property_deferred_alias_tr_slow(ty, d_head, atom,
			this_target, depth)
		if done_alias {
			return alias_res
		}
	}
	if (f & (tf_primitive | tf_non_primitive | tf_union | tf_type_parameter | tf_conditional | tf_indexed_access)) != 0 {
		if (f & tf_indexed_access) != 0 {
			con := c.get_base_constraint_of_type(ty)
			if con != mem.nil_type_id && con != ty {
				return c.get_property_of_type_ex_depth(con, atom, mem.nil_type_id,
					depth + 1)
			}
			return none
		}
		if (f & tf_primitive) != 0 {
			app := c.get_apparent_type(ty)
			if app != ty {
				return c.get_property_of_type_ex_depth(app, atom, mem.nil_type_id, depth + 1)
			}
			if (f & (tf_undefined | tf_null | tf_void | tf_never)) == 0 {
				return c.get_global_object_property(atom)
			}
			return none
		}
		if (f & tf_non_primitive) != 0 {
			return c.get_property_nonprim_or_global_this_slow(ty, f, atom, depth)
		}
		if (f & tf_union) != 0 {
			return c.get_property_of_union_ex(ty, d_head, atom, depth)
		}
		if (f & tf_type_parameter) != 0 {
			con := c.get_constraint_of_type_parameter(ty)
			if con != mem.nil_type_id && con != ty {
				if (d_head.extra_u8 & 4) != 0 {
					if c.in_progress_props.len > 0 {
						if ip_props := c.in_progress_props[con] {
							for p in ip_props {
								if p.name_atom == atom {
									return p
								}
							}
							if rp := c.resolve_in_progress_deferred_prop(con, atom) {
								return rp
							}
							if obj_prop := c.get_global_object_property(atom) {
								return obj_prop
							}
							return none
						}
					}
					con_rm := c.resolve_structured_type_members(con)
					idx := c.store.find_property_index_in_members(con_rm, atom)
					if idx >= 0 {
						return unsafe { *c.store.props.get_unchecked(con_rm.props_start + u32(idx)) }
					}
					if obj_prop := c.get_global_object_property(atom) {
						return obj_prop
					}
				} else {
					return c.get_property_of_type_ex_depth(con, atom, mem.nil_type_id,
						depth + 1)
				}
			}
			return none
		}
		return c.get_property_of_conditional_ex(ty, d_head, atom, depth)
	}
	if (f & tf_structured_type) == 0 {
		return none
	}
	if (f & tf_intersection) != 0 && existing_rm_id == 0
		&& (c.resolving_members.count() == 0 || !c.resolving_members.contains(u64(ty)))
		&& !c.is_fn_prop_atom(atom) {
		return c.get_property_of_intersection_ex(ty, d_head, atom, this_target, depth)
	}
	if ty == c.global_this_type
		|| (d_head.symbol != nil_global_symbol_id && d_head.kind == .object
			&& (d_head.object_flags & of_anonymous) != 0 && c.is_global_this_type(ty)) {
		return c.get_property_nonprim_or_global_this_slow(ty, f, atom, depth)
	}
	if d_head.kind == .type_reference
		&& (existing_rm_id == 0 || atom == c.store.atom_length)
		&& c.is_array_type(ty) {
		if atom == c.store.atom_length {
			return make_simple_prop(atom, nil_global_symbol_id, c.store.number_type,
				if c.is_readonly_array_type(ty) { prop_flag_readonly } else { u8(0) },
				mem.nil_file_id, mem.nil_node_id)
		}
		if existing_rm_id == 0 {
			return c.get_property_of_array_type_ex(ty, d_head, atom, this_target)
		}
	}
	if existing_rm_id == 0 {
		done_lazy, lazy_res := c.get_property_unmaterialized_lazy_slow(ty, d_head, f, atom,
			this_target, depth)
		if done_lazy {
			return lazy_res
		}
	}
	rm := if existing_rm_id != 0 {
		c.store.members.get_unchecked(existing_rm_id)
	} else {
		c.resolve_structured_type_members(ty)
	}
	mut p_hit := unsafe { &PropertyInfo(nil) }
	if rm.props_len <= 5 {
		p_end := rm.props_start + rm.props_len
		for pi := rm.props_start; pi < p_end; pi++ {
			p := c.store.props.get_unchecked(pi)
			if p.name_atom == atom {
				p_hit = p
				break
			}
		}
	} else {
		idx := c.store.find_property_index_in_members(rm, atom)
		if idx >= 0 {
			p_hit = c.store.props.get_unchecked(rm.props_start + u32(idx))
		}
	}
	if !isnil(p_hit) {
		if (d_head.kind == .type_reference && d_head.scalar1 > 0)
			|| (d_head.kind == .object && (d_head.object_flags & of_class_or_interface) == 0) {
			return unsafe { *p_hit }
		}
		if (f & tf_intersection) == 0
			&& !c.store.has_this_type(if d_head.kind == .type_reference {
				d_head.type0
			} else {
				ty
			}) {
			return unsafe { *p_hit }
		}
		eff_this := if this_target != mem.nil_type_id { this_target } else { ty }
		return c.instantiate_this_in_prop_to(ty, eff_this, unsafe { *p_hit })
	}
	return c.get_property_post_rm_miss_slow(ty, d_head, f, rm, atom, depth)
}

fn (mut c Checker) get_property_of_type_ex_depth(ty mem.TypeId, atom mem.AtomId, this_target mem.TypeId, depth int) ?PropertyInfo {
	if _unlikely_(ty == mem.nil_type_id || atom == mem.empty_atom_id
		|| depth >= max_prop_lookup_depth) {
		return none
	}
	d_head := c.store.get(ty)
	k := d_head.kind
	if _likely_((c.resolving_tr_props_len | c.in_progress_props.len) == 0
		&& ty != c.global_this_type && u8(k) >= u8(TypeKind.object)
		&& u8(k) <= u8(TypeKind.interface)) {
		is_plain_obj := k == .interface || (k == .object
			&& (d_head.symbol == nil_global_symbol_id
				|| (d_head.object_flags & of_anonymous) == 0))
		is_plain_tr := k == .type_reference && atom != c.store.atom_length
			&& (d_head.type0 == mem.nil_type_id
				|| (c.store.types.get_unchecked(u32(d_head.type0)).object_flags & of_alias_target) == 0)
		if _likely_(is_plain_obj || is_plain_tr) {
			existing_rm_id := c.store.get_members_id(ty)
			if _likely_(existing_rm_id != 0) {
				rm := c.store.members.get_unchecked(existing_rm_id)
				p_len := rm.props_len
				if p_len == 0 {
					return c.get_property_post_rm_miss_slow(ty, d_head, d_head.flags, rm,
						atom, depth)
				}
				mut p_hit := unsafe { &PropertyInfo(nil) }
				if p_len == 1 {
					p := c.store.props.get_unchecked(rm.props_start)
					if p.name_atom == atom {
						p_hit = p
					}
				} else if p_len <= 5 {
					p_start := rm.props_start
					p_end := p_start + p_len
					for pi := p_start; pi < p_end; pi++ {
						p := c.store.props.get_unchecked(pi)
						if p.name_atom == atom {
							p_hit = p
							break
						}
					}
				} else {
					bm := prop_bloom_mask(atom)
					if p_len >= 24 || rm.prop_bloom == 0 || (rm.prop_bloom & bm) == bm {
						idx := c.store.find_property_index_in_members(rm, atom)
						if idx >= 0 {
							p_hit = c.store.props.get_unchecked(rm.props_start + u32(idx))
						}
					}
				}
				if !isnil(p_hit) {
					if (is_plain_tr && d_head.scalar1 > 0)
						|| (k == .object && (d_head.object_flags & of_class_or_interface) == 0) {
						return unsafe { *p_hit }
					}
					if !c.store.has_this_type(if is_plain_tr {
						d_head.type0
					} else {
						ty
					}) {
						return unsafe { *p_hit }
					}
					eff_this := if this_target != mem.nil_type_id { this_target } else { ty }
					return c.instantiate_this_in_prop_to(ty, eff_this, unsafe { *p_hit })
				}
				return c.get_property_post_rm_miss_slow(ty, d_head, d_head.flags, rm, atom,
					depth)
			}
		}
	}
	return c.get_property_of_type_ex_slow(ty, d_head, atom, this_target, depth)
}

@[noinline]
fn (mut c Checker) build_plain_layout_slow(rm_id u32, rm &ResolvedMembers) (u32, u32, bool) {
	if c.in_free_vars_check {
		return 0, 0, false
	}
	n_props := int(rm.props_len)
	n_words := (n_props + 63) >> 6
	mut s_words := [4]u64{}
	mut h_words := if n_words > 4 { []u64{len: n_words} } else { empty_view[u64]() }
	mut plain_cnt := 0
	for i in 0 .. n_props {
		p := c.store.prop_at(rm.props_start + u32(i))
		mut is_plain := !c.object_could_contain_free_type_vars(p.prop_type)
		if is_plain && p.has_write() {
			wt := c.store.prop_write_type(p)
			if wt != p.prop_type && c.object_could_contain_free_type_vars(wt) {
				is_plain = false
			}
		}
		if is_plain {
			plain_cnt++
			if n_words <= 4 {
				s_words[i >> 6] |= u64(1) << (u32(i) & 63)
			} else {
				h_words[i >> 6] |= u64(1) << (u32(i) & 63)
			}
		}
	}
	all_plain := plain_cnt == n_props
	mut w_start := u32(0)
	mut w_len := u32(0)
	if plain_cnt > 0 && !all_plain {
		w_start, w_len = if n_words <= 4 {
			c.store.plain_bit_words.alloc_slice_raw(&s_words[0], n_words)
		} else {
			c.store.plain_bit_words.alloc_slice(h_words)
		}
	}
	if n_words > 4 {
		unsafe {
			h_words.free()
		}
	}
	new_packed := (u64(1) << 63) | (if all_plain { u64(1) << 62 } else { u64(0) }) | (u64(w_len & u32(0x3fff_ffff)) << 32) | u64(w_start)
	winner := c.store.set_rm_plain_layout_if_empty(rm_id, new_packed)
	return u32(winner), u32((winner >> 32) & u64(0x3fff_ffff)), (winner & (u64(1) << 62)) != 0
}

@[noinline]
fn (mut c Checker) get_or_build_plain_layout(rm_id u32, rm &ResolvedMembers) (u32, u32, bool) {
	if rm_id == 0 || rm.props_len == 0 {
		return 0, 0, true
	}
	packed := c.store.get_rm_plain_layout(rm_id)
	if packed != 0 {
		w_start := u32(packed)
		w_len := u32((packed >> 32) & u64(0x3fff_ffff))
		all_p := (packed & (u64(1) << 62)) != 0
		return w_start, w_len, all_p
	}
	return c.build_plain_layout_slow(rm_id, rm)
}

@[noinline]
fn (mut c Checker) build_type_ref_mapper(ty mem.TypeId, _target mem.TypeId, args []mem.TypeId, tp_list []mem.TypeId, target_this mem.TypeId) MapperId {
	if target_this == mem.nil_type_id {
		if tp_list.len == 1 && args.len >= 1 {
			if args[0] == tp_list[0] {
				return nil_mapper_id
			}
			return c.store.create_simple_type_mapper(tp_list[0], args[0])
		}
		if tp_list.len > 0 {
			base_args := if args.len > tp_list.len { args[..tp_list.len] } else { args }
			eff_args := c.pad_type_arguments_with_defaults(tp_list, base_args)
			m := c.store.create_type_mapper(tp_list, eff_args)
			if eff_args.data != base_args.data {
				unsafe {
					eff_args.free()
				}
			}
			return m
		}
		return nil_mapper_id
	}
	if tp_list.len == 0 {
		this_val := if args.len == 1 { args[0] } else { ty }
		return c.store.create_simple_type_mapper(target_this, this_val)
	}
	if tp_list.len <= 7 {
		base_args := if args.len > tp_list.len { args[..tp_list.len] } else { args }
		eff_args := c.pad_type_arguments_with_defaults(tp_list, base_args)
		mut tps_buf := [8]mem.TypeId{}
		mut args_buf := [8]mem.TypeId{}
		for idx in 0 .. tp_list.len {
			tps_buf[idx] = tp_list[idx]
			args_buf[idx] = if idx < eff_args.len { eff_args[idx] } else { mem.nil_type_id }
		}
		tps_buf[tp_list.len] = target_this
		args_buf[tp_list.len] = if args.len == tp_list.len + 1 { args[tp_list.len] } else { ty }
		n_map := tp_list.len + 1
		m := c.store.create_type_mapper(ptr_view(unsafe { &tps_buf[0] }, n_map), ptr_view(unsafe { &args_buf[0] },
			n_map))
		if eff_args.data != base_args.data {
			unsafe {
				eff_args.free()
			}
		}
		return m
	}
	base_args := if args.len > tp_list.len { args[..tp_list.len] } else { args }
	eff_args := c.pad_type_arguments_with_defaults(tp_list, base_args)
	mut map_tps := []mem.TypeId{cap: tp_list.len + 1}
	mut map_args := []mem.TypeId{cap: tp_list.len + 1}
	map_tps << tp_list
	map_args << eff_args
	map_tps << target_this
	map_args << if args.len == tp_list.len + 1 { args[tp_list.len] } else { ty }
	m := c.store.create_type_mapper(map_tps, map_args)
	unsafe {
		if eff_args.data != base_args.data {
			eff_args.free()
		}
		map_tps.free()
		map_args.free()
	}
	return m
}

@[noinline]
fn (mut c Checker) get_or_create_lazy_members_id(ty mem.TypeId, target mem.TypeId, target_rm_id u32, t_rm &ResolvedMembers, args []mem.TypeId) u32 {
	existing := c.store.get_lazy_members_id(ty)
	if existing != 0 {
		return existing
	}
	tp_list := c.get_type_parameters_of_type(target)
	target_this := c.get_this_type_if_present(target) or { mem.nil_type_id }
	if (tp_list.len == 0 && target_this == mem.nil_type_id) || args.len == 0 {
		return 0
	}
	mapper := c.build_type_ref_mapper(ty, target, args, tp_list, target_this)
	if mapper == nil_mapper_id {
		return 0
	}
	slots_st := if t_rm.props_len > 0 {
		c.store.lazy_prop_types.alloc_zeroed(int(t_rm.props_len))
	} else {
		u32(0)
	}
	t_sym := c.store.get(target).symbol
	is_builtin_t := t_sym != nil_global_symbol_id && c.env.get_symbol_compact(t_sym).is_builtin
	mut tp_all_shared := true
	if !isnil(c.shared_sym_types) && !is_builtin_t {
		if !c.are_type_params_shared(tp_list) {
			tp_all_shared = false
		}
		if tp_all_shared && target_this != mem.nil_type_id && t_sym != nil_global_symbol_id {
			if c.shared_sym_types.load_slot(c.shared_sym_types.this_types, t_sym) != u64(target_this) {
				tp_all_shared = false
			}
		}
	}
	lid := c.store.lazy_members.alloc_one(LazyMembers{
		target_rm_id: target_rm_id
		mapper:       mapper
		slots_start:  slots_st
		props_len:    t_rm.props_len
	})
	if !tp_all_shared {
		return lid
	}
	return c.store.set_lazy_members_id_if_empty(ty, lid)
}

fn (mut c Checker) is_fn_prop_atom(atom mem.AtomId) bool {
	if !c.fn_prop_atoms_init {
		c.fn_prop_atoms_init = true
		c.fn_prop_atoms = [
			c.intern_atom('apply'),
			c.intern_atom('call'),
			c.intern_atom('bind'),
			c.intern_atom('arguments'),
			c.intern_atom('caller'),
			c.intern_atom('length'),
			c.intern_atom('name'),
		]!
	}
	for a in c.fn_prop_atoms {
		if a == atom {
			return true
		}
	}
	return false
}

@[inline]
fn augment_bloom_hash(atom mem.AtomId) u64 {
	mut h := u64(atom) * u64(0x9e37_79b9_7f4a_7c15)
	h ^= h >> 32
	return h
}

@[inline]
fn augment_bloom_add(mut b [4]u64, atom mem.AtomId) {
	h := augment_bloom_hash(atom)
	b[(h >> 6) & 3] |= u64(1) << (h & 63)
	b[(h >> 38) & 3] |= u64(1) << ((h >> 32) & 63)
}

@[inline]
fn augment_bloom_may_contain(b &[4]u64, atom mem.AtomId) bool {
	h := augment_bloom_hash(atom)
	return (b[(h >> 6) & 3] & (u64(1) << (h & 63))) != 0
		&& (b[(h >> 38) & 3] & (u64(1) << ((h >> 32) & 63))) != 0
}

@[noinline]
fn (mut c Checker) get_global_object_property(atom mem.AtomId) ?PropertyInfo {
	if c.object_prop_ready {
		if !augment_bloom_may_contain(&c.augment_obj_bloom, atom) {
			return none
		}
		if idx := c.object_prop_cache.get(u64(atom)) {
			return *c.store.props.get(idx)
		}
		return none
	}
	if c.global_object_ty == mem.nil_type_id {
		obj_sym := c.env.lookup_global('Object')
		if obj_sym == nil_global_symbol_id {
			c.object_prop_ready = true
			return none
		}
		obj_ty := c.get_declared_type_of_symbol(obj_sym)
		if obj_ty == mem.nil_type_id {
			return none
		}
		c.global_object_ty = obj_ty
	}
	obj_rm := c.resolve_structured_type_members(c.global_object_ty)
	if obj_rm.props_len > 0 && c.resolving_members.count() == 0 {
		for i in 0 .. obj_rm.props_len {
			p := c.store.props.get(obj_rm.props_start + i)
			if !c.object_prop_cache.contains(u64(p.name_atom)) {
				c.object_prop_cache.set(u64(p.name_atom), obj_rm.props_start + i)
			}
			augment_bloom_add(mut c.augment_obj_bloom, p.name_atom)
		}
		for wi in 0 .. 4 {
			c.augment_all_bloom[wi] |= c.augment_obj_bloom[wi]
		}
		c.object_prop_ready = true
		if idx := c.object_prop_cache.get(u64(atom)) {
			return *c.store.props.get(idx)
		}
		return none
	}
	if obj_prop := c.store.find_property_in_members(obj_rm, atom) {
		return obj_prop
	}
	return none
}

@[noinline]
fn (mut c Checker) get_global_function_property(ty mem.TypeId, atom mem.AtomId) ?PropertyInfo {
	if c.augment_fn_ready {
		if !augment_bloom_may_contain(&c.augment_fn_bloom, atom) {
			return none
		}
		if c.global_function_ty == mem.nil_type_id || c.global_function_ty == ty {
			return none
		}
		fn_rm := c.resolve_structured_type_members(c.global_function_ty)
		if fn_prop := c.store.find_property_in_members(fn_rm, atom) {
			return fn_prop
		}
		return none
	}
	if c.global_function_ty == mem.nil_type_id {
		fn_sym := c.env.lookup_global('Function')
		if fn_sym == nil_global_symbol_id {
			c.augment_fn_ready = true
			return none
		}
		fn_ty := c.get_declared_type_of_symbol(fn_sym)
		if fn_ty == mem.nil_type_id {
			return none
		}
		c.global_function_ty = fn_ty
	}
	if c.global_function_ty == ty {
		return none
	}
	fn_rm := c.resolve_structured_type_members(c.global_function_ty)
	if fn_rm.props_len > 0 && c.resolving_members.count() == 0 {
		for i in 0 .. fn_rm.props_len {
			p := c.store.props.get(fn_rm.props_start + i)
			augment_bloom_add(mut c.augment_fn_bloom, p.name_atom)
		}
		for wi in 0 .. 4 {
			c.augment_all_bloom[wi] |= c.augment_fn_bloom[wi]
		}
		c.augment_fn_ready = true
	}
	if fn_prop := c.store.find_property_in_members(fn_rm, atom) {
		return fn_prop
	}
	return none
}

enum LazyPropStatus {
	found
	not_found
	fallback
}

struct LazyPropResult {
	status LazyPropStatus
	prop   PropertyInfo
}

struct LazyRawMember {
	status   LazyPropStatus
	prop     PropertyInfo
	is_plain bool
	sig_id   mem.SignatureId = mem.nil_signature_id
}

@[inline]
fn (mut c Checker) lazy_prop_from_cache_entry(atom mem.AtomId, cached u32) PropertyInfo {
	if (cached & u32(0x8000_0000)) != 0 {
		sig_id := mem.SignatureId(cached & u32(0x1fff_ffff))
		is_opt := (cached & u32(0x4000_0000)) != 0
		is_ro := (cached & u32(0x2000_0000)) != 0
		fn_ty := c.store.get_or_create_function_type(sig_id, of_anonymous | of_instantiated)
		return make_simple_prop(atom, nil_global_symbol_id, fn_ty,
			pack_prop_flags(is_opt, is_ro, true, false, false, false, false),
			mem.nil_file_id, mem.nil_node_id)
	}
	return c.lazy_props[int(cached - 1)]
}

@[inline]
fn pack_lazy_sig_cache_entry(sig_id mem.SignatureId, p PropertyInfo) u32 {
	return u32(0x8000_0000) | (if p.is_optional() { u32(0x4000_0000) } else { u32(0) }) | (if p.is_readonly() {
		u32(0x2000_0000)
	} else {
		u32(0)
	}) | u32(sig_id)
}

@[noinline]
fn (mut c Checker) instantiate_sig_with_mappers(sig_id mem.SignatureId, m1 MapperId, m2 MapperId) mem.SignatureId {
	mut s := sig_id
	if m1 != nil_mapper_id {
		s = c.instantiate_signature(s, m1)
	}
	if m2 != nil_mapper_id {
		s = c.instantiate_signature(s, m2)
	}
	return s
}

fn (mut c Checker) build_type_ref_mapper_for_ty(ty mem.TypeId, d &TypeData) MapperId {
	lm_id := c.store.get_lazy_members_id(ty)
	if lm_id != 0 {
		lm := c.store.lazy_members.get(lm_id)
		if lm.mapper != nil_mapper_id {
			return lm.mapper
		}
	}
	target_ty := d.type0
	tp_list := c.get_type_parameters_of_type(target_ty)
	target_this := c.get_this_type_if_present(target_ty) or { mem.nil_type_id }
	if (tp_list.len == 0 && target_this == mem.nil_type_id) || d.scalar1 == 0 {
		return nil_mapper_id
	}
	args := c.store.type_list_slice(d.scalar0, d.scalar1)
	m := c.build_type_ref_mapper(ty, target_ty, args, tp_list, target_this)
	if args.len > 0 && c.store.type_lists.view_ptr(d.scalar0, d.scalar1) == unsafe { nil } {
		unsafe {
			args.free()
		}
	}
	return m
}

@[noinline]
fn (mut c Checker) try_get_lazy_member_raw(ty mem.TypeId, atom mem.AtomId, unbox_sig bool) LazyRawMember {
	if ty == mem.nil_type_id || atom == mem.empty_atom_id {
		return LazyRawMember{
			status: .fallback
		}
	}
	if rm := c.store.get_members(ty) {
		if p := c.store.find_property_in_members(rm, atom) {
			return LazyRawMember{
				status:   .found
				prop:     p
				is_plain: true
			}
		}
		if rm.indices_len > 0
			|| ((rm.call_sigs_len > 0 || rm.ctor_sigs_len > 0) && c.is_fn_prop_atom(atom)) {
			return LazyRawMember{
				status: .fallback
			}
		}
		return LazyRawMember{
			status: .not_found
		}
	}
	d := c.store.get(ty)
	if c.resolving_members.count() > 0 && c.resolving_members.contains(u64(ty)) {
		return LazyRawMember{
			status: .fallback
		}
	}
	cache_key := (u64(u32(ty)) << 32) | u64(atom)
	if cached := c.lazy_prop_map.get(cache_key) {
		if cached == 0xffff_ffff {
			return LazyRawMember{
				status: .not_found
			}
		}
		if unbox_sig && (cached & u32(0x8000_0000)) != 0 {
			sig_id := mem.SignatureId(cached & u32(0x1fff_ffff))
			is_opt := (cached & u32(0x4000_0000)) != 0
			is_ro := (cached & u32(0x2000_0000)) != 0
			return LazyRawMember{
				status:   .found
				prop:     make_simple_prop(atom, nil_global_symbol_id, mem.nil_type_id,
					pack_prop_flags(is_opt, is_ro, true, false, false, false, false),
					mem.nil_file_id, mem.nil_node_id)
				is_plain: true
				sig_id:   sig_id
			}
		}
		return LazyRawMember{
			status:   .found
			prop:     c.lazy_prop_from_cache_entry(atom, cached)
			is_plain: true
		}
	}
	if c.resolving_lazy_props.count() > 0 && c.resolving_lazy_props.contains(cache_key) {
		return LazyRawMember{
			status: .fallback
		}
	}
	if d.kind == .object && (d.object_flags & of_instantiated) != 0
		&& d.type0 != mem.nil_type_id && d.scalar0 != 0 {
		if c.resolving_members.contains(u64(d.type0)) {
			return LazyRawMember{
				status: .fallback
			}
		}
		t_rm := c.resolve_structured_type_members(d.type0)
		target_rm_id := c.store.get_members_id(d.type0)
		if target_rm_id != 0 {
			prop_idx := c.store.find_property_index_in_members(t_rm, atom)
			if prop_idx >= 0 {
				p := c.store.prop_at(t_rm.props_start + u32(prop_idx))
				plain_start, plain_len, all_plain := c.get_or_build_plain_layout(target_rm_id,
					t_rm)
				is_p := all_plain || (plain_len > 0
					&& (*c.store.plain_bit_words.get(plain_start + u32(prop_idx >> 6)) & (u64(1) << (u32(prop_idx) & 63))) != 0)
				if is_p {
					c.lazy_props << p
					c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
					return LazyRawMember{
						status:   .found
						prop:     p
						is_plain: true
					}
				}
				c.resolving_lazy_props.set(cache_key, 1)
				if unbox_sig && !p.has_write() && !p.is_private() && !p.is_protected()
					&& (c.store.get(p.prop_type).object_flags & of_single_signature_type) != 0 {
					base_sig := mem.SignatureId(c.store.get(p.prop_type).scalar0)
					inst_sig := c.instantiate_sig_with_mappers(base_sig, MapperId(d.scalar0),
						MapperId(d.scalar1))
					c.resolving_lazy_props.delete(cache_key)
					if u32(inst_sig) < u32(0x1fff_ffff) {
						c.lazy_prop_map.set(cache_key, pack_lazy_sig_cache_entry(inst_sig,
							p))
					}
					return LazyRawMember{
						status:   .found
						prop:     p
						is_plain: true
						sig_id:   inst_sig
					}
				}
				mapper := MapperId(d.scalar0)
				m2 := MapperId(d.scalar1)
				pt0 := c.instantiate_type(p.prop_type, mapper)
				pt := if m2 != nil_mapper_id {
					c.instantiate_type(pt0, m2)
				} else {
					pt0
				}
				p_wt := c.store.prop_write_type(p)
				wt := if p_wt == p.prop_type {
					pt
				} else {
					wt0 := c.instantiate_type(p_wt, mapper)
					if m2 != nil_mapper_id {
						c.instantiate_type(wt0, m2)
					} else {
						wt0
					}
				}
				res_p := c.store.with_prop_types(p, pt, wt)
				c.resolving_lazy_props.delete(cache_key)
				c.lazy_props << res_p
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return LazyRawMember{
					status:   .found
					prop:     res_p
					is_plain: true
				}
			}
			if t_rm.indices_len > 0
				|| ((t_rm.call_sigs_len > 0 || t_rm.ctor_sigs_len > 0) && c.is_fn_prop_atom(atom)) {
				return LazyRawMember{
					status: .fallback
				}
			}
			c.lazy_prop_map.set(cache_key, 0xffff_ffff)
			return LazyRawMember{
				status: .not_found
			}
		}
	} else if d.kind == .type_reference && d.scalar1 > 0 && d.type0 != mem.nil_type_id {
		target_ty := d.type0
		td := c.store.get(target_ty)
		if td.kind in [.interface, .object] && (td.object_flags & of_alias_target) == 0
			&& !c.resolving_members.contains(u64(target_ty)) {
			t_rm := c.resolve_structured_type_members(target_ty)
			target_rm_id := c.store.get_members_id(target_ty)
			if target_rm_id != 0 {
				prop_idx := c.store.find_property_index_in_members(t_rm, atom)
				if prop_idx >= 0 {
					p := c.store.prop_at(t_rm.props_start + u32(prop_idx))
					plain_start, plain_len, all_plain := c.get_or_build_plain_layout(target_rm_id,
						t_rm)
					if all_plain || (plain_len > 0
						&& (*c.store.plain_bit_words.get(plain_start + u32(prop_idx >> 6)) & (u64(1) << (u32(prop_idx) & 63))) != 0) {
						c.lazy_props << p
						c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
						return LazyRawMember{
							status:   .found
							prop:     p
							is_plain: true
						}
					}
					args_ref := c.store.type_list_slice(d.scalar0, d.scalar1)
					lm_id := c.get_or_create_lazy_members_id(ty, target_ty, target_rm_id,
						t_rm, args_ref)
					if args_ref.len > 0
						&& c.store.type_lists.view_ptr(d.scalar0, d.scalar1) == unsafe { nil } {
						unsafe {
							args_ref.free()
						}
					}
					m := if lm_id != 0 {
						c.store.lazy_members.get(lm_id).mapper
					} else {
						nil_mapper_id
					}
					if unbox_sig && !p.has_write() && !p.is_private() && !p.is_protected()
						&& (c.store.get(p.prop_type).object_flags & of_single_signature_type) != 0 {
						base_sig := mem.SignatureId(c.store.get(p.prop_type).scalar0)
						c.resolving_lazy_props.set(cache_key, 1)
						inst_sig := if m != nil_mapper_id {
							c.instantiate_signature(base_sig, m)
						} else {
							base_sig
						}
						c.resolving_lazy_props.delete(cache_key)
						if u32(inst_sig) < u32(0x1fff_ffff) {
							c.lazy_prop_map.set(cache_key, pack_lazy_sig_cache_entry(inst_sig,
								p))
						}
						return LazyRawMember{
							status:   .found
							prop:     p
							is_plain: true
							sig_id:   inst_sig
						}
					}
					if lm_id == 0 || m == nil_mapper_id {
						c.lazy_props << p
						c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
						return LazyRawMember{
							status:   .found
							prop:     p
							is_plain: true
						}
					}
					lm := c.store.lazy_members.get(lm_id)
					slot_idx := lm.slots_start + u32(prop_idx)
					slot_val := c.store.get_lazy_prop_slot(slot_idx)
					if (slot_val & (u64(1) << 63)) != 0 {
						pt := mem.TypeId(u32(slot_val))
						wt := mem.TypeId(u32((slot_val >> 32) & u64(0x7fff_ffff)))
						res_p := c.store.with_prop_types(p, pt, wt)
						c.lazy_props << res_p
						c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
						return LazyRawMember{
							status:   .found
							prop:     res_p
							is_plain: true
						}
					}
					c.resolving_lazy_props.set(cache_key, 1)
					lim0 := c.rules.limit_seq
					dseq0 := c.def_cycle_seq
					pt := c.instantiate_type(p.prop_type, m)
					p_wt := c.store.prop_write_type(p)
					wt := if p_wt == p.prop_type {
						pt
					} else {
						c.instantiate_type(p_wt, m)
					}
					if c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0
						&& pt != c.store.resolving_type && wt != c.store.resolving_type {
						c.store.cas_lazy_prop_slot(slot_idx, pt, wt)
					}
					res_p := c.store.with_prop_types(p, pt, wt)
					c.resolving_lazy_props.delete(cache_key)
					c.lazy_props << res_p
					c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
					return LazyRawMember{
						status:   .found
						prop:     res_p
						is_plain: true
					}
				} else {
					if t_rm.indices_len > 0
						|| ((t_rm.call_sigs_len > 0 || t_rm.ctor_sigs_len > 0)
							&& c.is_fn_prop_atom(atom)) {
						return LazyRawMember{
							status: .fallback
						}
					}
					c.lazy_prop_map.set(cache_key, 0xffff_ffff)
					return LazyRawMember{
						status: .not_found
					}
				}
			}
		}
	}
	lres := c.try_get_property_of_type_lazy(ty, atom)
	return LazyRawMember{
		status:   lres.status
		prop:     lres.prop
		is_plain: true
	}
}

struct LazyPropFallbackState {
mut:
	active bool
	seen   mem.FlatMapU64[u8]
}

fn (mut fb LazyPropFallbackState) free() {
	if fb.active {
		fb.seen.free()
		fb.active = false
	}
}

fn (mut fb LazyPropFallbackState) record_fallback(cache_key u64, depth_plus1 u8) {
	if !fb.active {
		fb.seen = mem.new_flat_map_u64[u8](32)
		fb.active = true
	}
	if prev := fb.seen.get(cache_key) {
		if depth_plus1 >= prev {
			return
		}
	}
	fb.seen.set(cache_key, depth_plus1)
}

fn (mut c Checker) try_get_property_of_type_lazy(ty mem.TypeId, atom mem.AtomId) LazyPropResult {
	mut fb := LazyPropFallbackState{}
	res := c.try_get_property_of_type_lazy_depth(ty, atom, 0, mut fb)
	fb.free()
	return res
}

@[noinline]
fn (mut c Checker) try_get_lazy_inst_obj_prop_slow(d &TypeData, atom mem.AtomId, cache_key u64) LazyPropResult {
	if c.resolving_members.contains(u64(d.type0)) {
		return LazyPropResult{
			status: .fallback
		}
	}
	t_rm := c.resolve_structured_type_members(d.type0)
	if c.store.get_members(d.type0) != none {
		if p := c.store.find_property_in_members(t_rm, atom) {
			c.resolving_lazy_props.set(cache_key, 1)
			mapper := MapperId(d.scalar0)
			m2 := MapperId(d.scalar1)
			pt0 := c.instantiate_type(p.prop_type, mapper)
			pt := if m2 != nil_mapper_id { c.instantiate_type(pt0, m2) } else { pt0 }
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type {
				pt
			} else {
				wt0 := c.instantiate_type(p_wt, mapper)
				if m2 != nil_mapper_id { c.instantiate_type(wt0, m2) } else { wt0 }
			}
			res_p := c.store.with_prop_types(p, pt, wt)
			c.resolving_lazy_props.delete(cache_key)
			c.lazy_props << res_p
			c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
			return LazyPropResult{
				status: .found
				prop:   res_p
			}
		}
		if t_rm.indices_len > 0
			|| ((t_rm.call_sigs_len > 0 || t_rm.ctor_sigs_len > 0) && c.is_fn_prop_atom(atom)) {
			return LazyPropResult{
				status: .fallback
			}
		}
		c.lazy_prop_map.set(cache_key, 0xffff_ffff)
		return LazyPropResult{
			status: .not_found
		}
	}
	return LazyPropResult{
		status: .fallback
	}
}

@[noinline]
fn (mut c Checker) try_get_lazy_tr_prop_slow(ty mem.TypeId, target_ty mem.TypeId, d &TypeData, atom mem.AtomId, cache_key u64) ?LazyPropResult {
	t_rm := c.resolve_structured_type_members(target_ty)
	target_rm_id := c.store.get_members_id(target_ty)
	if target_rm_id != 0 {
		prop_idx := c.store.find_property_index_in_members(t_rm, atom)
		if prop_idx >= 0 {
			p := c.store.prop_at(t_rm.props_start + u32(prop_idx))
			plain_start, plain_len, all_plain := c.get_or_build_plain_layout(target_rm_id,
				t_rm)
			if all_plain || (plain_len > 0
				&& (*c.store.plain_bit_words.get(plain_start + u32(prop_idx >> 6)) & (u64(1) << (u32(prop_idx) & 63))) != 0) {
				c.lazy_props << p
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return LazyPropResult{
					status: .found
					prop:   p
				}
			}
			args_ref := c.store.type_list_slice(d.scalar0, d.scalar1)
			lm_id := c.get_or_create_lazy_members_id(ty, target_ty, target_rm_id, t_rm,
				args_ref)
			if args_ref.len > 0
				&& (c.store.type_lists.view_ptr(d.scalar0, d.scalar1) == unsafe { nil }) {
				unsafe {
					args_ref.free()
				}
			}
			if lm_id == 0 {
				c.lazy_props << p
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return LazyPropResult{
					status: .found
					prop:   p
				}
			}
			lm := c.store.lazy_members.get(lm_id)
			if lm.mapper == nil_mapper_id {
				c.lazy_props << p
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return LazyPropResult{
					status: .found
					prop:   p
				}
			}
			slot_idx := lm.slots_start + u32(prop_idx)
			slot_val := c.store.get_lazy_prop_slot(slot_idx)
			if (slot_val & (u64(1) << 63)) != 0 {
				pt := mem.TypeId(u32(slot_val))
				wt := mem.TypeId(u32((slot_val >> 32) & u64(0x7fff_ffff)))
				res_p := c.store.with_prop_types(p, pt, wt)
				c.lazy_props << res_p
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return LazyPropResult{
					status: .found
					prop:   res_p
				}
			}
			c.resolving_lazy_props.set(cache_key, 1)
			lim0 := c.rules.limit_seq
			dseq0 := c.def_cycle_seq
			pt := c.instantiate_type(p.prop_type, lm.mapper)
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, lm.mapper) }
			if c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0
				&& pt != c.store.resolving_type && wt != c.store.resolving_type {
				c.store.cas_lazy_prop_slot(slot_idx, pt, wt)
			}
			res_p := c.store.with_prop_types(p, pt, wt)
			c.resolving_lazy_props.delete(cache_key)
			c.lazy_props << res_p
			c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
			return LazyPropResult{
				status: .found
				prop:   res_p
			}
		}
		if t_rm.indices_len > 0 {
			return LazyPropResult{
				status: .fallback
			}
		}
		c.lazy_prop_map.set(cache_key, 0xffff_ffff)
		return LazyPropResult{
			status: .not_found
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) try_get_lazy_iface_decl_or_heritage_slow(ty mem.TypeId, target_ty mem.TypeId, sym_id GlobalSymbolId, args []mem.TypeId, atom mem.AtomId, cache_key u64, depth int, mut fb LazyPropFallbackState) LazyPropResult {
	if sym_id == nil_global_symbol_id {
		return LazyPropResult{
			status: .fallback
		}
	}
	sym := c.env.get_symbol_compact(sym_id)
	if sym.is_builtin || (sym.flags & binder.sym_interface) == 0 || (sym.flags & binder.sym_class) != 0 {
		return LazyPropResult{
			status: .fallback
		}
	}
	atom_s := c.atom_text(atom)
	if atom_s.starts_with('__@') || atom_s.starts_with('[') {
		return LazyPropResult{
			status: .fallback
		}
	}
	decl_cnt_lp := c.env.symbol_decl_count(sym_id)
	mut iface_decl_count := 0
	for di in 0 .. decl_cnt_lp {
		decl := c.env.symbol_decl_at(sym_id, di) or { continue }
		dsf := c.env.source_file(decl.file_id)
		if !isnil(dsf) && dsf.kind(decl.node) == .interface_declaration {
			iface_decl_count++
		}
	}
	if iface_decl_count != 1 {
		return LazyPropResult{
			status: .fallback
		}
	}
	c.resolving_lazy_props.set(cache_key, 1)
	if msym_id := c.env.get_member(sym_id, atom) {
		if c.env.symbol_decl_count(msym_id) == 1 {
			md := c.env.symbol_decl_first(msym_id) or {
				c.resolving_lazy_props.delete(cache_key)
				return LazyPropResult{
					status: .fallback
				}
			}
			prev_sf, prev_bf, prev_idx := c.enter_file(md.file_id)
			mk := c.sf.kind(md.node)
			if mk in [.property_signature, .method_signature] {
				mods := c.sf.tree.modifier_flags_of(md.node)
				is_ro := (mods & ast.mf_readonly) != 0
				is_opt := c.is_optional_member(md.node)
				mut pty := if mk == .property_signature {
					c.get_type_of_property_or_accessor_decl(md.node)
				} else {
					c.create_function_type_from_sig(c.get_signature_from_declaration(md.node))
				}
				c.restore_file(prev_sf, prev_bf, prev_idx)
				if args.len > 0 {
					tp_list := c.get_type_parameters_of_type(target_ty)
					if tp_list.len > 0 {
						eff_args := c.pad_type_arguments_with_defaults(tp_list, args)
						mapper := c.store.create_type_mapper(tp_list, eff_args)
						if mapper != nil_mapper_id {
							pty = c.instantiate_type(pty, mapper)
						}
					}
				}
				res_p := make_simple_prop(atom, nil_global_symbol_id, pty,
					pack_prop_flags(is_opt, is_ro, mk == .method_signature, false, false,
						false, false), md.file_id, md.node)
				c.resolving_lazy_props.delete(cache_key)
				c.lazy_props << res_p
				c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
				return LazyPropResult{
					status: .found
					prop:   res_p
				}
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
		}
		c.resolving_lazy_props.delete(cache_key)
		return LazyPropResult{
			status: .fallback
		}
	}
	tp_list := if args.len > 0 { c.get_type_parameters_of_type(target_ty) } else { []mem.TypeId{} }
	mut mapper := nil_mapper_id
	if tp_list.len > 0 && args.len > 0 {
		eff_args := c.pad_type_arguments_with_defaults(tp_list, args)
		mapper = c.store.create_type_mapper(tp_list, eff_args)
	}

	mut saw_fallback := false
	mut has_index_sig := false
	for di in 0 .. decl_cnt_lp {
		decl := c.env.symbol_decl_at(sym_id, di) or { continue }
		dsf := c.env.source_file(decl.file_id)
		if isnil(dsf) || dsf.kind(decl.node) != .interface_declaration {
			continue
		}
		prev_sf, prev_bf, prev_idx := c.enter_file(decl.file_id)
		for m in c.sf.tree.list_slice(c.sf.tree.members_of(decl.node)) {
			if c.sf.kind(m) == .index_signature {
				has_index_sig = true
				break
			}
		}
		if has_index_sig {
			c.restore_file(prev_sf, prev_bf, prev_idx)
			c.resolving_lazy_props.delete(cache_key)
			return LazyPropResult{
				status: .fallback
			}
		}
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(decl.node, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok != .extends_keyword {
				continue
			}
			for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
				mut base_ty := c.get_type_from_heritage_clause_element(ht)
				if base_ty == mem.nil_type_id || base_ty == ty || base_ty == target_ty {
					continue
				}
				if mapper != nil_mapper_id {
					base_ty = c.instantiate_type(base_ty, mapper)
				}
				if base_ty == ty || (c.store.flags(base_ty) & tf_structured_type) == 0 {
					continue
				}
				mut found_bp := false
				mut bp := PropertyInfo{}
				if brm := c.store.get_members(base_ty) {
					if fp := c.store.find_property_in_members(brm, atom) {
						found_bp = true
						bp = fp
					}
				} else {
					sub := c.try_get_property_of_type_lazy_depth(base_ty, atom, depth + 1,
						mut fb)
					if sub.status == .found {
						found_bp = true
						bp = sub.prop
					} else if sub.status == .fallback {
						saw_fallback = true
					}
				}
				if found_bp {
					base_decl := if c.store.kind(base_ty) == .type_reference {
						c.store.get(base_ty).type0
					} else {
						base_ty
					}
					if b_this := c.get_this_type_if_present(base_decl) {
						sub_this := c.get_or_alloc_this_type(target_ty)
						if b_this != sub_this {
							if c.store.kind(base_ty) == .type_reference {
								bd := c.store.get(base_ty)
								btp := c.get_type_parameters_of_type(base_decl)
								if bd.scalar1 <= u32(btp.len) {
									braw := c.store.type_list_slice(bd.scalar0, bd.scalar1)
									bargs := c.pad_type_arguments_with_defaults(btp, braw)
									mut wargs := bargs.clone()
									wargs << sub_this
									eff_base := c.store.create_type_reference(base_decl,
										wargs)
									unsafe {
										bargs.free()
										wargs.free()
									}
									if brm2 := c.store.get_members(eff_base) {
										if fp2 := c.store.find_property_in_members(brm2, atom) {
											bp = fp2
										}
									} else {
										sub2 := c.try_get_property_of_type_lazy_depth(eff_base,
											atom, depth + 1, mut fb)
										if sub2.status == .found {
											bp = sub2.prop
										}
									}
								}
							}
							bm := c.store.create_simple_type_mapper(b_this, sub_this)
							pt := c.instantiate_type(bp.prop_type, bm)
							bp_wt := c.store.prop_write_type(bp)
							wt := if bp_wt == bp.prop_type {
								pt
							} else {
								c.instantiate_type(bp_wt, bm)
							}
							bp = c.store.with_prop_types(bp, pt, wt)
						}
					}
					c.restore_file(prev_sf, prev_bf, prev_idx)
					c.resolving_lazy_props.delete(cache_key)
					c.lazy_props << bp
					c.lazy_prop_map.set(cache_key, u32(c.lazy_props.len))
					return LazyPropResult{
						status: .found
						prop:   bp
					}
				}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	c.resolving_lazy_props.delete(cache_key)
	if saw_fallback {
		d_clamped := if depth + 1 > 255 { u8(255) } else { u8(depth + 1) }
		fb.record_fallback(cache_key, d_clamped)
		return LazyPropResult{
			status: .fallback
		}
	}
	c.lazy_prop_map.set(cache_key, 0xffff_ffff)
	return LazyPropResult{
		status: .not_found
	}
}

@[noinline]
fn (mut c Checker) try_get_property_of_type_lazy_depth(ty mem.TypeId, atom mem.AtomId, depth int, mut fb LazyPropFallbackState) LazyPropResult {
	if ty == mem.nil_type_id || atom == mem.empty_atom_id || depth >= max_prop_lookup_depth {
		return LazyPropResult{
			status: .fallback
		}
	}
	d := c.store.get(ty)
	is_inst_obj := d.kind == .object && (d.object_flags & of_instantiated) != 0
		&& d.type0 != mem.nil_type_id && d.scalar0 != 0
	if (d.flags & tf_object) == 0 || (d.kind !in [.interface, .type_reference] && !is_inst_obj)
		|| (d.object_flags & of_alias_target) != 0 {
		return LazyPropResult{
			status: .fallback
		}
	}
	if c.resolving_members.count() > 0 && c.resolving_members.contains(u64(ty)) {
		return LazyPropResult{
			status: .fallback
		}
	}
	cache_key := (u64(u32(ty)) << 32) | u64(atom)
	if cached := c.lazy_prop_map.get(cache_key) {
		if cached == 0xffff_ffff {
			return LazyPropResult{
				status: .not_found
			}
		}
		return LazyPropResult{
			status: .found
			prop:   c.lazy_prop_from_cache_entry(atom, cached)
		}
	}
	if fb.active {
		if prev_d := fb.seen.get(cache_key) {
			if depth + 1 >= int(prev_d) {
				return LazyPropResult{
					status: .fallback
				}
			}
		}
	}
	if c.resolving_lazy_props.count() > 0 && c.resolving_lazy_props.contains(cache_key) {
		return LazyPropResult{
			status: .fallback
		}
	}
	if is_inst_obj {
		return c.try_get_lazy_inst_obj_prop_slow(d, atom, cache_key)
	}
	mut target_ty := ty
	mut args := empty_view[mem.TypeId]()
	mut sym_id := d.symbol
	if d.kind == .type_reference {
		target_ty = d.type0
		td := c.store.get(target_ty)
		if td.kind !in [.interface, .object] || (td.object_flags & of_alias_target) != 0
			|| c.resolving_members.contains(u64(target_ty)) {
			return LazyPropResult{
				status: .fallback
			}
		}
		if d.scalar1 > 0 {
			if tr_res := c.try_get_lazy_tr_prop_slow(ty, target_ty, d, atom, cache_key) {
				return tr_res
			}
		}
		if td.kind != .interface || td.symbol == nil_global_symbol_id {
			return LazyPropResult{
				status: .fallback
			}
		}
		sym_id = td.symbol
		args = c.store.type_list_slice(d.scalar0, d.scalar1)
	}
	return c.try_get_lazy_iface_decl_or_heritage_slow(ty, target_ty, sym_id, args, atom,
		cache_key, depth, mut fb)
}

pub fn (mut c Checker) get_index_type_of_type_by_kind(ty_in mem.TypeId, kind IndexKind) ?mem.TypeId {
	ty := c.unwrap_noinfer_type(ty_in)
	if ty == mem.nil_type_id {
		return none
	}
	if (c.store.flags(ty) & tf_type_parameter) != 0 {
		con := c.get_constraint_of_type_parameter(ty)
		if con != mem.nil_type_id && con != ty {
			return c.get_index_type_of_type_by_kind(con, kind)
		}
		return none
	}
	if (c.store.flags(ty) & (tf_object | tf_intersection)) == 0 {
		return none
	}
	if kind == .number && c.store.kind(ty) == .type_reference && c.is_array_type(ty) {
		return c.get_element_type_of_array_type(ty)
	}
	if c.store.get_members(ty) == none {
		di := c.store.get(ty)
		if (di.flags & tf_intersection) != 0 {
			mut has_any_idx := false
			for mi in 0 .. di.scalar1 {
				m := c.store.type_list_at(di.scalar0 + mi)
				if c.get_index_type_of_type_by_kind(m, kind) != none {
					has_any_idx = true
					break
				}
			}
			if !has_any_idx {
				return none
			}
		} else if ((di.kind == .type_reference && di.type0 != mem.nil_type_id
			&& (c.store.get(di.type0).object_flags & of_alias_target) == 0)
			|| (di.kind == .object && (di.object_flags & of_instantiated) != 0
				&& di.type0 != mem.nil_type_id))
			&& !c.resolving_members.contains(u64(ty))
			&& !c.resolving_members.contains(u64(di.type0)) {
			base_rm := c.resolve_structured_type_members(di.type0)
			if base_rm.indices_len == 0 && !base_rm.has_string_index && !base_rm.has_number_index {
				return none
			}
			if (kind == .string && !base_rm.has_string_index)
				|| (kind == .number && !base_rm.has_number_index) {
				return none
			}
		}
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

@[noinline]
fn (mut c Checker) get_global_function_call_sig_view() []mem.SignatureId {
	if c.global_function_call_sig == mem.nil_signature_id {
		mut s_params := [1]SignatureParam{}
		s_params[0] = new_signature_param(c.intern_atom('args'),
			c.create_array_type(c.store.any_type, false), false, true)
		ps, pl := c.store.sig_params.alloc_slice(ptr_view(unsafe { &s_params[0] }, 1))
		c.global_function_call_sig = c.store.alloc_signature(SignatureData{
			kind:              .call
			flags:             sig_has_rest_parameter
			min_arg_count:     0
			params_start:      ps
			params_len:        pl
			resolved_ret_type: c.store.any_type
		})
	}
	return ptr_view(unsafe { &c.global_function_call_sig }, 1)
}

@[noinline]
fn (mut c Checker) get_call_signatures_union_slow(list_start u32, list_len u32) []mem.SignatureId {
	if list_len == 0 {
		return empty_view[mem.SignatureId]()
	}
	if list_len == 1 {
		return c.get_call_signatures_of_type(c.store.type_list_at(list_start))
	}
	mut s_sigs := [16]mem.SignatureId{}
	mut s_n := 0
	mut spilled := false
	mut sigs := empty_view[mem.SignatureId]()
	for i in 0 .. list_len {
		m := c.store.type_list_at(list_start + i)
		ms := c.get_call_signatures_of_type(m)
		if ms.len == 0 {
			if spilled {
				unsafe {
					sigs.free()
				}
			}
			return empty_view[mem.SignatureId]()
		}
		if !spilled && s_n + ms.len <= 16 {
			if ms.len == 1 {
				s_sigs[s_n] = ms[0]
				s_n++
			} else {
				for s in ms {
					s_sigs[s_n] = s
					s_n++
				}
			}
		} else {
			if !spilled {
				spilled = true
				need := s_n + ms.len
				new_cap := if need > 32 { need } else { 32 }
				sigs = []mem.SignatureId{cap: new_cap}
				for j in 0 .. s_n {
					sigs << s_sigs[j]
				}
			}
			for s in ms {
				sigs << s
			}
		}
		unsafe {
			ms.free()
		}
	}
	if spilled {
		return sigs
	}
	if s_n == 0 {
		return empty_view[mem.SignatureId]()
	}
	mut out := []mem.SignatureId{cap: s_n}
	for j in 0 .. s_n {
		out << s_sigs[j]
	}
	return out
}

@[noinline]
fn (mut c Checker) get_call_signatures_unresolved_slow(ty mem.TypeId) []mem.SignatureId {
	d := c.store.get(ty)
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		base_rm_id := c.store.get_members_id(d.type0)
		if base_rm_id != 0 {
			base_d := c.store.types.get_unchecked(u32(d.type0))
			if (base_d.object_flags & of_alias_target) == 0 {
				brm := c.store.members.get_unchecked(base_rm_id)
				if brm.call_sigs_len == 0
					&& (c.function_sym_gid == nil_global_symbol_id
						|| (ty != c.global_function_ty && d.symbol != c.function_sym_gid
							&& base_d.symbol != c.function_sym_gid)) {
					return empty_view[mem.SignatureId]()
				}
			}
		}
		if c.is_array_type(ty) {
			return empty_view[mem.SignatureId]()
		}
	}
	if (d.flags & tf_intersection) != 0 {
		mut any_callable := false
		for mi in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + mi)
			if c.is_callable_param_type(m) {
				any_callable = true
				break
			}
		}
		if !any_callable {
			return empty_view[mem.SignatureId]()
		}
	} else if ((d.kind == .type_reference && d.type0 != mem.nil_type_id
		&& (c.store.get(d.type0).object_flags & of_alias_target) == 0)
		|| (d.kind == .object && (d.object_flags & of_instantiated) != 0
			&& d.type0 != mem.nil_type_id && d.scalar0 != 0))
		&& (c.resolving_members.count() == 0
			|| (!c.resolving_members.contains(u64(ty))
				&& !c.resolving_members.contains(u64(d.type0)))) {
		base_rm := c.resolve_structured_type_members(d.type0)
		if base_rm.call_sigs_len == 0 {
			if c.function_sym_gid != nil_global_symbol_id
				&& (ty == c.global_function_ty || d.symbol == c.function_sym_gid
					|| c.store.get(d.type0).symbol == c.function_sym_gid) {
				// Fall through to Function fallback below.
			} else {
				return empty_view[mem.SignatureId]()
			}
		} else if base_rm.props_len > 0 {
			if d.kind == .type_reference && d.scalar1 > 0 {
				m := c.build_type_ref_mapper_for_ty(ty, d)
				mut out := []mem.SignatureId{cap: int(base_rm.call_sigs_len)}
				for ci in 0 .. base_rm.call_sigs_len {
					sid := c.store.sig_list_at(base_rm.call_sigs_start + ci)
					out << c.instantiate_signature(sid, m)
				}
				return out
			} else {
				m1 := MapperId(d.scalar0)
				m2 := MapperId(d.scalar1)
				mut raw_out := []mem.SignatureId{cap: int(base_rm.call_sigs_len)}
				for ci in 0 .. base_rm.call_sigs_len {
					sid := c.store.sig_list_at(base_rm.call_sigs_start + ci)
					raw_out << c.materialize_if_rest_shell(c.instantiate_sig_with_mappers(sid,
						m1, m2))
				}
				if (d.object_flags & of_class_or_interface) == 0 {
					return raw_out
				}
				res := c.instantiate_this_in_sigs(ty, raw_out)
				if res.data != raw_out.data {
					unsafe {
						raw_out.free()
					}
				}
				return res
			}
		}
	}
	rm := c.resolve_structured_type_members(ty)
	if rm.call_sigs_len == 0 {
		if c.function_sym_gid != nil_global_symbol_id
			&& (ty == c.global_function_ty || d.symbol == c.function_sym_gid) {
			return c.get_global_function_call_sig_view()
		}
		return empty_view[mem.SignatureId]()
	}
	sigs := c.store.sig_list_slice(rm.call_sigs_start, rm.call_sigs_len)
	if (d.kind == .type_reference && d.scalar1 > 0)
		|| (d.kind == .object && (d.object_flags & of_class_or_interface) == 0) {
		return sigs
	}
	if (d.flags & tf_intersection) == 0 && !c.store.shared {
		recv_decl := if d.kind == .type_reference { d.type0 } else { ty }
		if !c.store.has_this_type(recv_decl) {
			return sigs
		}
	}
	return c.instantiate_this_in_sigs(ty, sigs)
}

pub fn (mut c Checker) get_call_signatures_of_type(ty_in mem.TypeId) []mem.SignatureId {
	ty := c.unwrap_noinfer_type(ty_in)
	if _unlikely_(ty == mem.nil_type_id) {
		return empty_view[mem.SignatureId]()
	}
	d := c.store.get(ty)
	f := d.flags
	if _likely_((f & (tf_object | tf_intersection)) != 0
		&& (f & (tf_union | tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) == 0) {
		existing_rm_id := c.store.get_members_id(ty)
		if _likely_(existing_rm_id != 0) {
			rm := c.store.members.get_unchecked(existing_rm_id)
			if rm.call_sigs_len == 0 {
				if _unlikely_(c.function_sym_gid != nil_global_symbol_id
					&& (ty == c.global_function_ty || d.symbol == c.function_sym_gid)) {
					return c.get_global_function_call_sig_view()
				}
				return empty_view[mem.SignatureId]()
			}
			sigs := c.store.sig_list_slice(rm.call_sigs_start, rm.call_sigs_len)
			if (d.kind == .type_reference && d.scalar1 > 0)
				|| (d.kind == .object && (d.object_flags & of_class_or_interface) == 0) {
				return sigs
			}
			if (f & tf_intersection) == 0 && !c.store.shared {
				recv_decl := if d.kind == .type_reference { d.type0 } else { ty }
				if !c.store.has_this_type(recv_decl) {
					return sigs
				}
			}
			return c.instantiate_this_in_sigs(ty, sigs)
		}
		return c.get_call_signatures_unresolved_slow(ty)
	}
	if (f & tf_union) != 0 {
		return c.get_call_signatures_union_slow(d.scalar0, d.scalar1)
	}
	if (f & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			return c.get_call_signatures_of_type(con)
		}
	}
	return empty_view[mem.SignatureId]()
}

pub fn (mut c Checker) get_construct_signatures_of_type(ty_in mem.TypeId) []mem.SignatureId {
	ty := c.unwrap_noinfer_type(ty_in)
	if ty == mem.nil_type_id {
		return []mem.SignatureId{}
	}
	dc := c.store.get(ty)
	if (dc.flags & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			return c.get_construct_signatures_of_type(con)
		}
		return []mem.SignatureId{}
	}
	if (dc.flags & (tf_object | tf_intersection)) == 0 {
		return []mem.SignatureId{}
	}
	if dc.kind == .type_reference && c.is_array_type(ty) {
		return []mem.SignatureId{}
	}
	existing_rm_id := c.store.get_members_id(ty)
	if existing_rm_id == 0 {
		if (dc.flags & tf_intersection) != 0 {
			mut any_ctor := false
			for mi in 0 .. dc.scalar1 {
				m := c.store.type_list_at(dc.scalar0 + mi)
				if (c.store.flags(m) & (tf_object | tf_intersection | tf_type_variable)) != 0
					&& c.get_construct_signatures_of_type(m).len > 0 {
					any_ctor = true
					break
				}
			}
			if !any_ctor {
				return []mem.SignatureId{}
			}
		} else if ((dc.kind == .type_reference && dc.type0 != mem.nil_type_id
			&& (c.store.get(dc.type0).object_flags & of_alias_target) == 0)
			|| (dc.kind == .object && (dc.object_flags & of_instantiated) != 0
				&& dc.type0 != mem.nil_type_id && dc.scalar0 != 0))
			&& (c.resolving_members.count() == 0
				|| (!c.resolving_members.contains(u64(ty))
					&& !c.resolving_members.contains(u64(dc.type0)))) {
			base_rm := c.resolve_structured_type_members(dc.type0)
			if base_rm.ctor_sigs_len == 0 {
				return []mem.SignatureId{}
			} else if base_rm.props_len > 0 {
				if dc.kind == .type_reference {
					m := c.build_type_ref_mapper_for_ty(ty, dc)
					mut out := []mem.SignatureId{cap: int(base_rm.ctor_sigs_len)}
					for ci in 0 .. base_rm.ctor_sigs_len {
						sid := c.store.sig_list_at(base_rm.ctor_sigs_start + ci)
						out << c.instantiate_signature(sid, m)
					}
					if (dc.object_flags & of_class_or_interface) == 0 {
						return out
					}
					res := c.instantiate_this_in_sigs(ty, out)
					if res.data != out.data {
						unsafe {
							out.free()
						}
					}
					return res
				} else {
					m1 := MapperId(dc.scalar0)
					m2 := MapperId(dc.scalar1)
					mut out := []mem.SignatureId{cap: int(base_rm.ctor_sigs_len)}
					for ci in 0 .. base_rm.ctor_sigs_len {
						sid := c.store.sig_list_at(base_rm.ctor_sigs_start + ci)
						out << c.materialize_if_rest_shell(c.instantiate_sig_with_mappers(sid,
							m1, m2))
					}
					if (dc.object_flags & of_class_or_interface) == 0 {
						return out
					}
					res := c.instantiate_this_in_sigs(ty, out)
					if res.data != out.data {
						unsafe {
							out.free()
						}
					}
					return res
				}
			}
		}
	}
	rm := if existing_rm_id != 0 {
		c.store.members.get_unchecked(existing_rm_id)
	} else {
		c.resolve_structured_type_members(ty)
	}
	if rm.ctor_sigs_len == 0 {
		return []mem.SignatureId{}
	}
	sigs := c.store.sig_list_slice(rm.ctor_sigs_start, rm.ctor_sigs_len)
	if dc.kind == .object && (dc.object_flags & of_class_or_interface) == 0 {
		return sigs
	}
	return c.instantiate_this_in_sigs(ty, sigs)
}

fn (c &Checker) is_global_this_type(ty mem.TypeId) bool {
	if c.global_this_type != mem.nil_type_id && ty == c.global_this_type {
		return true
	}
	sym := c.store.get(ty).symbol
	if sym != nil_global_symbol_id {
		gs := c.env.get_symbol_compact(sym)
		return gs.is_builtin && gs.name_atom == c.global_this_atom
	}
	return false
}

fn (mut c Checker) instantiate_this_in_prop(recv_ty mem.TypeId, prop PropertyInfo) PropertyInfo {
	return c.instantiate_this_in_prop_to(recv_ty, recv_ty, prop)
}

@[noinline]
fn (mut c Checker) instantiate_this_in_prop_to(src_ty mem.TypeId, target_ty mem.TypeId, prop PropertyInfo) PropertyInfo {
	sd := c.store.get(src_ty)
	is_isect := (sd.flags & tf_intersection) != 0
	if !is_isect {
		src_decl := if sd.kind == .type_reference { sd.type0 } else { src_ty }
		if src_decl == mem.nil_type_id
			|| (c.store.get(src_decl).object_flags & of_class_or_interface) == 0
			|| !c.store.has_this_type(src_decl) {
			return prop
		}
	}
	if prop.prop_type != mem.nil_type_id {
		pd := c.store.get(prop.prop_type)
		ib := pd.extra_u8 >> 4
		tv := if ib != 0 { ib } else { c.store.get_tp_var_bits_side(prop.prop_type) }
		if (tv & 3) == 1 && c.store.prop_write_type(prop) == prop.prop_type {
			return prop
		}
	}
	if is_isect {
		mut cur := prop
		for mi in 0 .. sd.scalar1 {
			m := c.store.type_list_at(sd.scalar0 + mi)
			m_decl := if c.store.kind(m) == .type_reference {
				c.store.get(m).type0
			} else {
				m
			}
			if !c.store.has_this_type(m_decl) {
				continue
			}
			if this_tp := c.get_this_type_if_present(m_decl) {
				if target_ty != this_tp {
					mapper := c.store.create_simple_type_mapper(this_tp, target_ty)
					pt := c.instantiate_type(cur.prop_type, mapper)
					p_wt := c.store.prop_write_type(cur)
					wt := if p_wt == cur.prop_type { pt } else { c.instantiate_type(p_wt, mapper) }
					cur = c.store.with_prop_types(cur, pt, wt)
				}
			}
		}
		return cur
	}
	src_decl := if sd.kind == .type_reference { sd.type0 } else { src_ty }
	if this_tp := c.get_this_type_if_present(src_decl) {
		if target_ty != this_tp {
			mapper := c.store.create_simple_type_mapper(this_tp, target_ty)
			pt := c.instantiate_type(prop.prop_type, mapper)
			p_wt := c.store.prop_write_type(prop)
			wt := if p_wt == prop.prop_type { pt } else { c.instantiate_type(p_wt, mapper) }
			return c.store.with_prop_types(prop, pt, wt)
		}
	}
	return prop
}

fn (mut c Checker) instantiate_this_in_sigs(recv_ty mem.TypeId, sigs []mem.SignatureId) []mem.SignatureId {
	if sigs.len == 0 {
		return sigs
	}
	if (c.store.flags(recv_ty) & tf_intersection) != 0 {
		id := c.store.get(recv_ty)
		mut tps := []mem.TypeId{}
		mut args := []mem.TypeId{}
		for mi in 0 .. id.scalar1 {
			m := c.store.type_list_at(id.scalar0 + mi)
			m_decl := if c.store.kind(m) == .type_reference {
				c.store.get(m).type0
			} else {
				m
			}
			if this_tp := c.get_this_type_if_present(m_decl) {
				if recv_ty != this_tp && !arr_contains_type_id(tps, this_tp) {
					tps << this_tp
					args << recv_ty
				}
			}
		}
		if tps.len > 0 {
			mapper := c.store.create_type_mapper(tps, args)
			mut out := []mem.SignatureId{cap: sigs.len}
			for sid in sigs {
				out << c.instantiate_signature(sid, mapper)
			}
			unsafe {
				tps.free()
				args.free()
			}
			return out
		}
		unsafe {
			tps.free()
			args.free()
		}
		return sigs
	}
	recv_decl := if c.store.kind(recv_ty) == .type_reference {
		c.store.get(recv_ty).type0
	} else {
		recv_ty
	}
	if this_tp := c.get_this_type_if_present(recv_decl) {
		if recv_ty != this_tp {
			mapper := c.store.create_simple_type_mapper(this_tp, recv_ty)
			mut out := []mem.SignatureId{cap: sigs.len}
			for sid in sigs {
				out << c.instantiate_signature(sid, mapper)
			}
			return out
		}
	}
	return sigs
}

fn (c &Checker) is_in_property_initializer_or_static_block(node mem.NodeId) bool {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .property_declaration || k == .class_static_block_declaration {
			return true
		}
		if k == .type_query || k == .jsx_closing_element || k == .arrow_function
			|| k == .get_accessor || k == .set_accessor || k == .method_declaration
			|| k == .function_declaration || k == .function_expression || k == .constructor {
			return false
		}
		if k == .block {
			pk := c.sf.kind(c.sf.tree.parent(cur))
			if ast.is_function_like_kind(pk) && pk != .arrow_function {
				return false
			}
		}
		cur = c.sf.tree.parent(cur)
	}
	return false
}

@[noinline]
fn (mut c Checker) check_property_used_before_init(base_ty mem.TypeId, atom mem.AtomId, recv_node mem.NodeId, name_node mem.NodeId) {
	if recv_node == mem.nil_node_id || name_node == mem.nil_node_id {
		return
	}
	rk := c.sf.kind(recv_node)
	if rk == .property_access_expression || rk == .element_access_expression {
		return
	}
	prop := c.get_property_of_type(base_ty, atom) or { return }
	if prop.decl_file() != c.sf.file_id {
		return
	}
	prop_dn := c.store.prop_decl_node(prop)
	if prop_dn == mem.nil_node_id || c.sf.kind(prop_dn) != .property_declaration {
		return
	}
	if c.is_optional_member(prop_dn)
		|| (binder.get_combined_modifier_flags(c.sf, prop_dn) & ast.mf_ambient) != 0 {
		return
	}
	prop_class := binder.get_containing_class(c.sf, prop_dn)
	if prop_class == mem.nil_node_id {
		return
	}
	is_prop_static := binder.is_static(c.sf, prop_dn)
	if rk == .this_keyword {
		if is_prop_static || binder.get_containing_class(c.sf, name_node) != prop_class {
			return
		}
	} else if is_prop_static {
		np := c.sf.pos(name_node)
		if np < c.sf.pos(prop_class) || np >= c.sf.end(prop_class) {
			return
		}
	} else {
		return
	}
	// Check if usage occurs before declaration end (forward reference or self-reference in initializer)
	name_pos := c.sf.pos(name_node)
	if name_pos >= c.sf.end(prop_dn) {
		return
	}
	for d in c.file_diagnostics {
		if d.code == 2729 && d.start == name_pos {
			return
		}
	}
	c.error_at_node(name_node, 2729, c.atom_text(atom).clone())
}

fn (c &Checker) is_prop_assigned_in_constructor(decl_members []mem.NodeId, prop_name string) bool {
	for m in decl_members {
		if c.sf.kind(m) != .constructor {
			continue
		}
		body := c.sf.tree.body_of(m)
		if body == mem.nil_node_id {
			continue
		}
		if c.subtree_assigns_this_prop(body, prop_name) {
			return true
		}
	}
	return false
}

fn (c &Checker) subtree_assigns_this_prop(node mem.NodeId, prop_name string) bool {
	if node == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(node)
	if k == .binary_expression {
		op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
		if op == .equals_token || op == .plus_equals_token || op == .question_question_equals_token
			|| op == .bar_bar_equals_token || op == .ampersand_ampersand_equals_token {
			left := binder.skip_parentheses(c.sf, c.sf.tree.get_node_field_row(node, &ast.slot_left))
			if left != mem.nil_node_id && c.sf.kind(left) == .property_access_expression {
				pv := c.sf.tree.as_property_access_expr(left)
				if c.sf.kind(pv.expression) == .this_keyword
					&& c.sf.tree.text_of(pv.name) == prop_name {
					return true
				}
			}
		}
		return c.subtree_assigns_this_prop(c.sf.tree.get_node_field_row(node, &ast.slot_left),
			prop_name)
			|| c.subtree_assigns_this_prop(c.sf.tree.get_node_field_row(node, &ast.slot_right),
				prop_name)
	}
	if k == .expression_statement {
		return c.subtree_assigns_this_prop(c.sf.tree.expression_of(node), prop_name)
	}
	if k == .block {
		for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
			if c.subtree_assigns_this_prop(st, prop_name) {
				return true
			}
		}
		return false
	}
	if k == .if_statement {
		return c.subtree_assigns_this_prop(c.sf.tree.get_node_field_row(node, &ast.slot_then_statement),
			prop_name)
			|| c.subtree_assigns_this_prop(c.sf.tree.get_node_field_row(node, &ast.slot_else_statement),
				prop_name)
	}
	return false
}

@[noinline]
fn (mut c Checker) resolve_in_progress_deferred_prop(ty mem.TypeId, atom mem.AtomId) ?PropertyInfo {
	d := c.store.get(ty)
	sym_id := d.symbol
	if sym_id == nil_global_symbol_id {
		return none
	}
	is_static_side := c.in_progress_ctors.len > 0 && ty in c.in_progress_ctors
	is_instance_side := !is_static_side && (d.object_flags & of_class_or_interface) != 0
	if !is_static_side && !is_instance_side {
		return none
	}
	decl_cnt := c.env.symbol_decl_count(sym_id)
	for di in 0 .. decl_cnt {
		sd := c.env.symbol_decl_at(sym_id, di) or { continue }
		dsf := c.env.source_file(sd.file_id)
		if isnil(dsf) {
			continue
		}
		dk := dsf.kind(sd.node)
		if dk != .class_declaration && dk != .class_expression {
			continue
		}
		prev_sf, prev_bf, prev_idx := c.enter_file(sd.file_id)
		for m in c.sf.tree.list_slice(c.sf.tree.members_of(sd.node)) {
			mk := c.sf.kind(m)
			if mk !in [.property_declaration, .get_accessor, .set_accessor, .method_declaration] {
				continue
			}
			if binder.is_static(c.sf, m) != is_static_side {
				continue
			}
			pname := c.sf.tree.name_of(m)
			natom := c.resolve_decl_member_name_atom(pname)
			if natom != atom {
				continue
			}
			mkey := node_key(sd.file_id, m)
			mods := c.sf.tree.modifier_flags_of(m)
			is_priv := (mods & ast.mf_private) != 0
				|| binder.is_private_identifier_class_element_declaration(c.sf, m)
			is_prot := (mods & ast.mf_protected) != 0
			is_ro := (mods & ast.mf_readonly) != 0 || mk == .get_accessor
			is_opt := if mk == .get_accessor { false } else { c.is_optional_member(m) }
			if c.resolving_type_nodes.contains(mkey) {
				pi_cyc := make_simple_prop(atom, nil_global_symbol_id, c.store.any_type,
					pack_prop_flags(is_opt, is_ro, mk == .method_declaration, is_static_side,
						is_priv, is_prot, (mods & ast.mf_abstract) != 0), sd.file_id,
					m)
				c.restore_file(prev_sf, prev_bf, prev_idx)
				return pi_cyc
			}
			c.resolving_type_nodes.set(mkey, 1)
			prev_sup := c.suppress_errors
			prev_hit := c.suppressed_diag_hit
			c.suppress_errors = true
			mut pty := mem.nil_type_id
			if mk == .method_declaration {
				pty = c.try_infer_deferred_block_fn_type(m)
				if pty == mem.nil_type_id {
					pty = c.create_function_type_from_sig(c.get_signature_from_declaration(m))
				}
			} else {
				if mk == .property_declaration && c.sf.tree.type_of(m) == mem.nil_node_id {
					pty = c.try_infer_deferred_block_fn_type(c.sf.tree.initializer_of(m))
				}
				if pty == mem.nil_type_id {
					pty = c.get_type_of_property_or_accessor_decl(m)
				}
			}
			c.suppress_errors = prev_sup
			c.suppressed_diag_hit = prev_hit || c.suppressed_diag_hit
			c.resolving_type_nodes.delete(mkey)
			pi := make_simple_prop(atom, nil_global_symbol_id, pty, pack_prop_flags(is_opt,
				is_ro, mk == .method_declaration, is_static_side, is_priv, is_prot,
				(mods & ast.mf_abstract) != 0), sd.file_id, m)
			c.upsert_in_progress_prop(ty, pi, mk == .method_declaration)
			c.restore_file(prev_sf, prev_bf, prev_idx)
			return pi
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	return none
}

@[inline]
fn (c &Checker) decl_class_of_prop_node(df mem.FileId, dn mem.NodeId) mem.NodeId {
	if df == mem.nil_file_id || dn == mem.nil_node_id {
		return mem.nil_node_id
	}
	psf := c.env.source_file(df)
	if isnil(psf) {
		return mem.nil_node_id
	}
	dk := psf.kind(dn)
	if dk in [.class_declaration, .class_expression] {
		return dn
	}
	return binder.get_containing_class(psf, dn)
}

@[noinline]
fn (c &Checker) is_get_accessor_prop_decl(prop PropertyInfo) bool {
	df := prop.decl_file()
	if df == mem.nil_file_id {
		return false
	}
	dn := c.store.prop_decl_node(prop)
	if dn == mem.nil_node_id {
		return false
	}
	psf := c.env.source_file(df)
	if isnil(psf) {
		return false
	}
	return psf.kind(dn) == .get_accessor
}

@[noinline]
fn (c &Checker) is_accessor_prop_decl(prop PropertyInfo) bool {
	df := prop.decl_file()
	if df == mem.nil_file_id {
		return false
	}
	dn := c.store.prop_decl_node(prop)
	if dn == mem.nil_node_id {
		return false
	}
	psf := c.env.source_file(df)
	if isnil(psf) {
		return false
	}
	return psf.kind(dn) in [.get_accessor, .set_accessor]
}

@[noinline]
fn (c &Checker) resolve_prop_decl_visibility_ex(prop PropertyInfo, want_write bool) (u8, mem.FileId, mem.NodeId) {
	df := prop.decl_file()
	dn := c.store.prop_decl_node(prop)
	if df == mem.nil_file_id || dn == mem.nil_node_id {
		vis := if prop.is_private() {
			u8(2)
		} else if prop.is_protected() {
			u8(1)
		} else {
			u8(0)
		}
		return vis, mem.nil_file_id, mem.nil_node_id
	}
	psf := c.env.source_file(df)
	if isnil(psf) {
		vis := if prop.is_private() {
			u8(2)
		} else if prop.is_protected() {
			u8(1)
		} else {
			u8(0)
		}
		return vis, df, mem.nil_node_id
	}
	dk := psf.kind(dn)
	decl_cls := if dk in [.class_declaration, .class_expression] {
		dn
	} else {
		binder.get_containing_class(psf, dn)
	}
	if dk in [.get_accessor, .set_accessor] && decl_cls != mem.nil_node_id {
		want_kind := if want_write {
			ast.SyntaxKind.set_accessor
		} else {
			ast.SyntaxKind.get_accessor
		}
		if dk == want_kind {
			mods := psf.tree.modifier_flags_of(dn)
			vis := if (mods & ast.mf_private) != 0
				|| binder.is_private_identifier_class_element_declaration(psf, dn) {
				u8(2)
			} else if (mods & ast.mf_protected) != 0 {
				u8(1)
			} else {
				u8(0)
			}
			return vis, df, decl_cls
		}
		is_st := binder.is_static(psf, dn)
		pname := c.atom_text(prop.name_atom)
		for m in psf.tree.list_slice(psf.tree.members_of(decl_cls)) {
			if psf.kind(m) == want_kind && binder.is_static(psf, m) == is_st {
				mn := psf.tree.name_of(m)
				if mn != mem.nil_node_id && psf.tree.text_of(mn) == pname {
					mods := psf.tree.modifier_flags_of(m)
					vis := if (mods & ast.mf_private) != 0
						|| binder.is_private_identifier_class_element_declaration(psf, m) {
						u8(2)
					} else if (mods & ast.mf_protected) != 0 {
						u8(1)
					} else {
						u8(0)
					}
					return vis, df, decl_cls
				}
			}
		}
	}
	vis := if prop.is_private() {
		u8(2)
	} else if prop.is_protected() {
		u8(1)
	} else {
		u8(0)
	}
	return vis, df, decl_cls
}

@[noinline]
fn (mut c Checker) class_decl_name_for_diag(df mem.FileId, cls mem.NodeId, fallback_ty mem.TypeId) string {
	if df != mem.nil_file_id && cls != mem.nil_node_id {
		psf := c.env.source_file(df)
		if !isnil(psf) {
			cname := psf.tree.name_of(cls)
			if cname != mem.nil_node_id && psf.kind(cname) == .identifier {
				base := psf.tree.identifier_text(cname).clone()
				tp_list := psf.tree.type_parameters_of(cls)
				tlen := psf.tree.list_len(tp_list)
				if tlen > 0 {
					mut sb := strings.new_builder(base.len + tlen * 4 + 2)
					sb.write_string(base)
					sb.write_u8(`<`)
					for i in 0 .. tlen {
						if i > 0 {
							sb.write_string(', ')
						}
						tp := psf.tree.list_at(tp_list, i)
						tpn := psf.tree.name_of(tp)
						if tpn != mem.nil_node_id && psf.kind(tpn) == .identifier {
							sb.write_string(psf.tree.identifier_text(tpn))
						}
					}
					sb.write_u8(`>`)
					return sb.str()
				}
				return base
			}
			if psf.kind(cls) == .class_expression {
				par := binder.walk_up_parenthesized_expressions(psf, psf.tree.parent(cls))
				if par != mem.nil_node_id {
					pk := psf.kind(par)
					if pk in [.variable_declaration, .property_declaration, .property_assignment] {
						pn := psf.tree.name_of(par)
						if pn != mem.nil_node_id && psf.kind(pn) == .identifier {
							return psf.tree.identifier_text(pn).clone()
						}
					} else if pk == .binary_expression {
						op := psf.kind(psf.tree.get_node_field_row(par, &ast.slot_operator_token))
						if op == .equals_token {
							left := psf.tree.get_node_field_row(par, &ast.slot_left)
							if left != mem.nil_node_id && psf.kind(left) == .identifier {
								return psf.tree.identifier_text(left).clone()
							}
						}
					}
				}
			}
		}
	}
	return c.type_to_string(fallback_ty)
}

@[noinline]
fn (mut c Checker) is_class_decl_derived_from(sub_file mem.FileId, sub_cls mem.NodeId, target_file mem.FileId, target_cls mem.NodeId) bool {
	if sub_cls == mem.nil_node_id || target_cls == mem.nil_node_id {
		return false
	}
	if sub_file == target_file && sub_cls == target_cls {
		return true
	}
	mut cur_file := sub_file
	mut cur_cls := sub_cls
	for _ in 0 .. 16 {
		if cur_file == target_file && cur_cls == target_cls {
			return true
		}
		csf := c.env.source_file(cur_file)
		if isnil(csf) {
			break
		}
		mut next_file := mem.nil_file_id
		mut next_cls := mem.nil_node_id
		prev_sf, prev_bf, prev_idx := c.enter_file(cur_file)
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cur_cls, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
				if types.len > 0 {
					_, expr := c.unwrap_heritage_expr_node(types[0])
					if expr != mem.nil_node_id {
						mut base_sym := nil_global_symbol_id
						if c.sf.kind(expr) == .identifier {
							base_sym = c.resolve_name(expr, c.sf.tree.identifier_text(expr),
								binder.sym_value | binder.sym_alias)
						} else {
							ekey := node_key(cur_file, expr)
							if !c.resolving_type_nodes.contains(ekey) {
								c.resolving_type_nodes.set(ekey, 1)
								prev_sup := c.suppress_errors
								prev_hit := c.suppressed_diag_hit
								c.suppress_errors = true
								bty := c.check_expression(expr)
								c.suppress_errors = prev_sup
								c.suppressed_diag_hit = prev_hit
								c.resolving_type_nodes.delete(ekey)
								bs := c.store.get(bty).symbol
								if bs != nil_global_symbol_id {
									base_sym = bs
								}
							}
						}
						if base_sym != nil_global_symbol_id {
							base_sym = c.resolve_alias(base_sym)
							cnt := c.env.symbol_decl_count(base_sym)
							for di in 0 .. cnt {
								sd := c.env.symbol_decl_at(base_sym, di) or { continue }
								dsf := c.env.source_file(sd.file_id)
								if !isnil(dsf)
									&& dsf.kind(sd.node) in [.class_declaration, .class_expression] {
									next_file = sd.file_id
									next_cls = sd.node
									break
								}
							}
						}
					}
				}
				break
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
		if next_cls == mem.nil_node_id {
			break
		}
		cur_file = next_file
		cur_cls = next_cls
	}
	return false
}

@[noinline]
fn (mut c Checker) check_single_prop_accessibility(ty mem.TypeId, prop PropertyInfo, atom mem.AtomId, err_node mem.NodeId, prop_name_in string, is_write bool) {
	if err_node == mem.nil_node_id || c.flow_depth != 0 || c.is_part_worker
		|| c.suppress_errors {
		return
	}
	vis, df, decl_cls := c.resolve_prop_decl_visibility_ex(prop, is_write)
	if vis == 0 {
		return
	}
	enclosing := binder.get_containing_class(c.sf, err_node)
	prop_dn := c.store.prop_decl_node(prop)
	if c.sf.kind(err_node) == .private_identifier && prop.is_static() && vis == 2 {
		rec_sym := c.store.get(ty).symbol
		if rec_sym != nil_global_symbol_id {
			mut has_cls_decl := false
			mut matches_decl_cls := false
			for di in 0 .. c.env.symbol_decl_count(rec_sym) {
				sd := c.env.symbol_decl_at(rec_sym, di) or { continue }
				dsf := c.env.source_file(sd.file_id)
				if !isnil(dsf)
					&& dsf.kind(sd.node) in [.class_declaration, .class_expression] {
					has_cls_decl = true
					if sd.file_id == df && sd.node == decl_cls {
						matches_decl_cls = true
						break
					}
				}
			}
			if has_cls_decl && !matches_decl_cls {
				if c.can_emit_diag() {
					pname := if prop_name_in != '' { prop_name_in } else { c.atom_text(atom).clone() }
					c.error_at_node(err_node, 2339, pname, c.type_to_string(ty))
				}
				return
			}
		}
	}
	if vis == 2 {
		same_class := enclosing != mem.nil_node_id && df == c.sf.file_id
			&& ((decl_cls != mem.nil_node_id && enclosing == decl_cls)
				|| (prop_dn != mem.nil_node_id
					&& (enclosing == prop_dn || c.sf.tree.parent(prop_dn) == enclosing)))
		if !same_class && c.can_emit_diag() {
			mut priv_code := u32(2341)
			if c.sf.kind(err_node) == .private_identifier {
				priv_code = 18013
				if enclosing != mem.nil_node_id && df == c.sf.file_id && decl_cls != mem.nil_node_id
					&& decl_cls != enclosing && c.sf.pos(decl_cls) < c.sf.pos(enclosing)
					&& c.sf.end(enclosing) <= c.sf.end(decl_cls) {
					for em in c.sf.tree.list_slice(c.sf.tree.members_of(enclosing)) {
						em_name := c.sf.tree.name_of(em)
						if em_name != mem.nil_node_id
							&& c.sf.kind(em_name) == .private_identifier
							&& c.sf.tree.text_of(em_name) == c.atom_text(atom) {
							priv_code = 18014
							break
						}
					}
				}
			}
			pname := if prop_name_in != '' { prop_name_in } else { c.atom_text(atom).clone() }
			cls_name := c.class_decl_name_for_diag(df, decl_cls, ty)
			c.error_at_node(err_node, priv_code, pname, cls_name)
		}
		return
	}
	if vis == 1 {
		if enclosing == mem.nil_node_id || decl_cls == mem.nil_node_id
			|| !c.is_class_decl_derived_from(c.sf.file_id, enclosing, df, decl_cls) {
			if c.can_emit_diag() {
				pname := if prop_name_in != '' { prop_name_in } else { c.atom_text(atom).clone() }
				cls_name := c.class_decl_name_for_diag(df, decl_cls, ty)
				c.error_at_node(err_node, 2445, pname, cls_name)
			}
			return
		}
		if !prop.is_static() {
			rec_sym := c.store.get(ty).symbol
			if rec_sym != nil_global_symbol_id {
				for di in 0 .. c.env.symbol_decl_count(rec_sym) {
					sd := c.env.symbol_decl_at(rec_sym, di) or { continue }
					dsf := c.env.source_file(sd.file_id)
					if !isnil(dsf)
						&& dsf.kind(sd.node) in [.class_declaration, .class_expression] {
						if !(sd.file_id == c.sf.file_id && sd.node == enclosing)
							&& !c.is_class_decl_derived_from(sd.file_id, sd.node,
								c.sf.file_id, enclosing) {
							if c.can_emit_diag() {
								pname := if prop_name_in != '' {
									prop_name_in
								} else {
									c.atom_text(atom).clone()
								}
								enc_name := c.class_decl_name_for_diag(c.sf.file_id,
									enclosing, ty)
								rec_name := c.class_decl_name_for_diag(sd.file_id,
									sd.node, ty)
								c.error_at_node(err_node, 2446, pname, enc_name, rec_name)
							}
						}
						break
					}
				}
			}
		}
	}
}

@[noinline]
fn (mut c Checker) union_prop_hidden_by_visibility(members []mem.TypeId, atom mem.AtomId) bool {
	mut first_df := mem.nil_file_id
	mut first_cls := mem.nil_node_id
	mut same_decl := true
	mut any_restricted := false
	for mi, m in members {
		mp := c.get_property_of_type(m, atom) or { return false }
		rvis, df, cls := c.resolve_prop_decl_visibility_ex(mp, false)
		if mi == 0 {
			first_df = df
			first_cls = cls
			if cls == mem.nil_node_id {
				same_decl = false
			}
		} else if same_decl && (cls == mem.nil_node_id || df != first_df || cls != first_cls) {
			same_decl = false
		}
		if rvis > 0 {
			any_restricted = true
		}
	}
	return !same_decl && any_restricted
}

@[noinline]
fn (mut c Checker) check_intersection_conflicting_private_prop(ty mem.TypeId, atom mem.AtomId, prop_name_in string, err_node mem.NodeId) bool {
	if err_node == mem.nil_node_id || c.flow_depth != 0 || c.is_part_worker
		|| c.suppress_errors || (c.store.flags(ty) & tf_intersection) == 0 {
		return false
	}
	d := c.store.get(ty)
	mut found_priv := false
	mut priv_df := mem.nil_file_id
	mut priv_cls := mem.nil_node_id
	for i in 0 .. d.scalar1 {
		m := c.store.type_list_at(d.scalar0 + i)
		rm := c.store.get_members(m) or { continue }
		mp := c.store.find_property_in_members(rm, atom) or { continue }
		if !mp.is_private() {
			continue
		}
		rvis, rdf, rcls := c.resolve_prop_decl_visibility_ex(mp, false)
		if rvis == 2 {
			found_priv = true
			priv_df = rdf
			priv_cls = rcls
			break
		}
	}
	if !found_priv {
		return false
	}
	mut found_conflict := false
	for i in 0 .. d.scalar1 {
		m := c.store.type_list_at(d.scalar0 + i)
		rm := c.store.get_members(m) or { continue }
		mp := c.store.find_property_in_members(rm, atom) or { continue }
		_, rdf, rcls := c.resolve_prop_decl_visibility_ex(mp, false)
		if priv_cls == mem.nil_node_id || rcls == mem.nil_node_id || rdf != priv_df
			|| rcls != priv_cls {
			found_conflict = true
			break
		}
	}
	if found_conflict {
		if c.can_emit_diag() {
			pname := if prop_name_in != '' { prop_name_in } else { c.atom_text(atom).clone() }
			prev_len := c.file_diagnostics.len
			c.error_at_node(err_node, 2339, pname, 'never')
			if c.file_diagnostics.len > prev_len {
				last_i := c.file_diagnostics.len - 1
				if c.file_diagnostics[last_i].code == 2339 {
					ed := c.file_diagnostics[last_i]
					c.file_diagnostics[last_i].message_chain << diag.new_diagnostic_by_code(ed.file_id,
						ed.file_name, ed.start, ed.length, 18032, c.type_to_string(ty),
						pname)
				}
			}
		}
		return true
	}
	return false
}

@[noinline]
fn (mut c Checker) check_union_or_intersection_prop_access_diag(ty mem.TypeId, atom mem.AtomId, prop_name_in string, err_node mem.NodeId, is_write bool) bool {
	if err_node == mem.nil_node_id || c.flow_depth != 0 || c.is_part_worker
		|| c.suppress_errors {
		return false
	}
	f := c.store.flags(ty)
	pname := if prop_name_in != '' { prop_name_in } else { c.atom_text(atom).clone() }
	if (f & tf_union) != 0 {
		members := c.get_union_members(ty)
		mut any_check_needed := false
		for m in members {
			mp := c.get_property_of_type(m, atom) or { return false }
			if mp.is_private() || mp.is_protected()
				|| (is_write && c.is_accessor_prop_decl(mp)) {
				any_check_needed = true
				break
			}
		}
		if !any_check_needed {
			return false
		}
		mut first_p := PropertyInfo{}
		mut first_df := mem.nil_file_id
		mut first_cls := mem.nil_node_id
		mut same_decl := true
		mut any_read_restricted := false
		mut max_vis := u8(0)
		for mi, m in members {
			mp := c.get_property_of_type(m, atom) or { return false }
			rvis, rdf, rcls := c.resolve_prop_decl_visibility_ex(mp, false)
			if rvis > 0 {
				any_read_restricted = true
			}
			vis, df, cls := if is_write {
				c.resolve_prop_decl_visibility_ex(mp, true)
			} else {
				rvis, rdf, rcls
			}
			if mi == 0 {
				first_p = mp
				first_df = df
				first_cls = cls
				if cls == mem.nil_node_id {
					same_decl = false
				}
			} else if same_decl && (cls == mem.nil_node_id || df != first_df || cls != first_cls) {
				same_decl = false
			}
			if vis > max_vis {
				max_vis = vis
			}
		}
		if !same_decl && any_read_restricted {
			if c.can_emit_diag() {
				c.report_private_or_missing_prop_error(err_node, 2339, atom, prop_name_in,
					ty)
			}
			return true
		}
		if max_vis > 0 {
			if same_decl {
				c.check_single_prop_accessibility(ty, first_p, atom, err_node, prop_name_in,
					is_write)
				return true
			}
			if c.can_emit_diag() {
				code := if max_vis == 2 { u32(2341) } else { u32(2445) }
				c.error_at_node(err_node, code, pname, c.type_to_string(ty))
			}
			return true
		}
		return false
	}
	if (f & tf_intersection) != 0 {
		if c.check_intersection_conflicting_private_prop(ty, atom, prop_name_in, err_node) {
			return true
		}
		d := c.store.get(ty)
		mut min_vis := u8(255)
		mut first_p := PropertyInfo{}
		mut first_df := mem.nil_file_id
		mut first_cls := mem.nil_node_id
		mut same_decl := true
		mut has_any := false
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			mp := c.get_property_of_type(m, atom) or { continue }
			vis, df, cls := c.resolve_prop_decl_visibility_ex(mp, is_write)
			if !has_any {
				has_any = true
				first_p = mp
				first_df = df
				first_cls = cls
				if cls == mem.nil_node_id {
					same_decl = false
				}
			} else if same_decl && (cls == mem.nil_node_id || df != first_df || cls != first_cls) {
				same_decl = false
			}
			if vis < min_vis {
				min_vis = vis
			}
		}
		if has_any && min_vis > 0 && min_vis <= 2 {
			if same_decl {
				c.check_single_prop_accessibility(ty, first_p, atom, err_node, prop_name_in,
					is_write)
				return true
			}
			enclosing := binder.get_containing_class(c.sf, err_node)
			if enclosing != mem.nil_node_id {
				for i in 0 .. d.scalar1 {
					m := c.store.type_list_at(d.scalar0 + i)
					mp := c.get_property_of_type(m, atom) or { continue }
					vis, df, cls := c.resolve_prop_decl_visibility_ex(mp, is_write)
					if vis == 1 && cls != mem.nil_node_id
						&& c.is_class_decl_derived_from(c.sf.file_id, enclosing, df, cls) {
						return false
					}
					if vis == 2 && df == c.sf.file_id && cls == enclosing {
						return false
					}
				}
			}
			if c.can_emit_diag() {
				code := if min_vis == 2 { u32(2341) } else { u32(2445) }
				c.error_at_node(err_node, code, pname, c.type_to_string(ty))
			}
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) check_yield_star_iterability(expr mem.NodeId, expr_ty mem.TypeId, is_async bool) {
	if expr == mem.nil_node_id || expr_ty == mem.nil_type_id || c.flow_depth != 0
		|| c.is_part_worker || c.suppress_errors {
		return
	}
	_, _ = c.check_and_get_yield_star_types(expr, expr_ty, false, is_async)
}

fn (mut c Checker) get_base_type_of_literal_type_for_diag(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind == .literal {
		return match d.literal_kind {
			.string { c.store.string_type }
			.number { c.store.number_type }
			.boolean { c.store.boolean_type }
			.big_int { c.store.big_int_type }
			else { ty }
		}
	}
	return ty
}

@[noinline]
fn (mut c Checker) check_object_destructuring_assignment_slow(lhs_obj mem.NodeId, rhs_ty mem.TypeId) {
	rf := c.store.flags(rhs_ty)
	is_any_rhs := rhs_ty == c.store.error_type || (rf & tf_any) != 0
	for p in c.sf.tree.list_slice(c.sf.tree.properties_of(lhs_obj)) {
		pk := c.sf.kind(p)
		if pk == .shorthand_property_assignment {
			nm := c.sf.tree.name_of(p)
			if nm == mem.nil_node_id {
				continue
			}
			pname := c.sf.tree.text_of(nm)
			mut val_ty := if is_any_rhs {
				c.store.any_type
			} else {
				c.get_type_of_property_on_type(rhs_ty, pname, nm, true)
			}
			def_init := c.sf.tree.get_node_field_row(p, &ast.slot_object_assignment_initializer)
			if def_init != mem.nil_node_id {
				def_ty := c.check_expression_with_contextual_type(def_init, val_ty)
				if (c.store.flags(val_ty) & tf_undefined) != 0 {
					nn := c.remove_undefined_from_type(val_ty)
					val_ty = if nn == mem.nil_type_id || (c.store.flags(nn) & tf_never) != 0 {
						def_ty
					} else {
						c.get_union_type_2(nn, def_ty)
					}
				}
			}
			lhs_ty := c.check_assignment_target(nm)
			c.check_type_assignable_to(val_ty, lhs_ty, nm)
		} else if pk == .property_assignment {
			pname_n := c.sf.tree.name_of(p)
			target := c.sf.tree.initializer_of(p)
			mut prop_ty := c.store.any_type
			if pname_n != mem.nil_node_id && c.sf.kind(pname_n) == .computed_property_name {
				key_expr := c.sf.tree.expression_of(pname_n)
				key_ty := c.check_expression(key_expr)
				if key_ty == c.store.error_type {
					if c.can_emit_diag() {
						c.error_at_node(key_expr, 2538, c.type_to_string(key_ty))
					}
				} else if !is_any_rhs {
					idx_ty := c.resolve_concrete_indexed_access(rhs_ty, key_ty, acc_expression_position)
					if idx_ty == c.store.any_type && !c.can_index_single_type_with(rhs_ty, key_ty, 0) {
						if c.can_emit_diag() {
							c.error_at_node(key_expr, 2537, c.type_to_string(rhs_ty),
								c.type_to_string(key_ty))
						}
					} else {
						prop_ty = idx_ty
					}
				}
			} else if pname_n != mem.nil_node_id {
				ptxt := c.get_property_name_text(pname_n)
				if ptxt != '' && !is_any_rhs {
					prop_ty = c.get_type_of_property_on_type(rhs_ty, ptxt, pname_n,
						true)
				}
			}
			if target != mem.nil_node_id {
				c.assign_destructuring_array_elem(target, prop_ty)
			}
		} else if pk == .spread_assignment {
			ex := c.sf.tree.expression_of(p)
			if ex != mem.nil_node_id {
				_ = c.check_assignment_target(ex)
			}
		}
	}
}

fn (mut c Checker) is_primitive_for_instanceof_lhs(ty mem.TypeId, depth int) bool {
	if depth > 6 || ty == mem.nil_type_id || ty == c.store.error_type {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_any | tf_unknown | tf_never | tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution | tf_non_primitive)) != 0 {
		return false
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if !c.is_primitive_for_instanceof_lhs(c.store.type_list_at(d.scalar0 + i),
				depth + 1) {
				return false
			}
		}
		return d.scalar1 > 0
	}
	if (f & tf_intersection) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.is_primitive_for_instanceof_lhs(c.store.type_list_at(d.scalar0 + i),
				depth + 1) {
				return true
			}
		}
		return false
	}
	return (f & (tf_null | tf_undefined | tf_void | tf_boolean_like | tf_number_like | tf_string_like | tf_big_int_like | tf_es_symbol_like)) != 0
}

@[noinline]
fn (mut c Checker) check_instanceof_operands_slow(left mem.NodeId, right mem.NodeId, lhs_ty mem.TypeId, rhs_ty mem.TypeId) {
	if lhs_ty == c.store.error_type || rhs_ty == c.store.error_type {
		return
	}
	if c.is_primitive_for_instanceof_lhs(lhs_ty, 0) {
		c.error_at_node(left, 2358)
	}
	rf := c.store.flags(rhs_ty)
	if (rf & (tf_any | tf_unknown | tf_never | tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0
		|| (!c.strict_null_checks() && (rf & (tf_null | tf_undefined)) != 0) {
		return
	}
	if c.is_primitive_for_instanceof_lhs(rhs_ty, 0) {
		c.error_at_node(right, 2359)
		return
	}
	cs := c.get_construct_signatures_of_type(rhs_ty)
	has_cs := cs.len > 0
	unsafe {
		cs.free()
	}
	if has_cs {
		return
	}
	fs := c.get_call_signatures_of_type(rhs_ty)
	has_fs := fs.len > 0
	unsafe {
		fs.free()
	}
	if has_fs {
		return
	}
	has_inst_atom := c.intern_atom('[Symbol.hasInstance]')
	if c.get_property_of_type(rhs_ty, has_inst_atom) != none {
		return
	}
	fn_gid := c.env.lookup_global_atom(c.intern_atom('Function'))
	if fn_gid != nil_global_symbol_id {
		fn_ty := c.get_declared_type_of_symbol(fn_gid)
		if fn_ty != mem.nil_type_id && c.is_type_assignable_to(rhs_ty, fn_ty) {
			return
		}
	}
	c.error_at_node(right, 2359)
}

@[noinline]
fn (mut c Checker) check_in_operands_slow(left mem.NodeId, right mem.NodeId, lhs_ty mem.TypeId, rhs_ty mem.TypeId) {
	if lhs_ty == c.store.error_type || rhs_ty == c.store.error_type {
		return
	}
	lf := c.store.flags(lhs_ty)
	if (lf & (tf_null | tf_undefined)) != 0 && (lf & ~(tf_null | tf_undefined)) == 0 {
		lbl := if (lf & tf_null) != 0 { 'null' } else { 'undefined' }
		c.error_at_node(left, 18050, lbl)
	}
	rf := c.store.flags(rhs_ty)
	if (rf & (tf_null | tf_undefined)) != 0 && (rf & ~(tf_null | tf_undefined)) == 0 {
		lbl := if (rf & tf_null) != 0 { 'null' } else { 'undefined' }
		c.error_at_node(right, 18050, lbl)
	}
}

@[noinline]
fn (mut c Checker) is_or_has_generic_conditional(ty mem.TypeId) bool {
	f := c.store.flags(ty)
	if (f & tf_conditional) != 0 {
		return true
	}
	if (f & tf_intersection) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.is_or_has_generic_conditional(c.store.type_list_at(d.scalar0 + i)) {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) has_sig_returning_assignable_to(sigs []mem.SignatureId, target mem.TypeId) bool {
	for s in sigs {
		ret_ty := c.get_sig_ret_type(s)
		if ret_ty != mem.nil_type_id && (c.store.flags(ret_ty) & (tf_any | tf_never)) == 0
			&& c.is_type_assignable_to(ret_ty, target) {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) maybe_retarget_assign_diag_to_rhs(left mem.NodeId, right mem.NodeId, rhs_ty mem.TypeId, lhs_ty mem.TypeId, prev_diags int) {
	if c.flow_depth != 0 || c.suppress_errors || c.file_diagnostics.len <= prev_diags
		|| c.rel_scratch_used != 0 || rhs_ty == mem.nil_type_id || lhs_ty == mem.nil_type_id
		|| rhs_ty == c.store.error_type || lhs_ty == c.store.error_type
		|| (c.store.flags(rhs_ty) & (tf_any | tf_unknown | tf_never)) != 0
		|| c.is_or_has_generic_conditional(lhs_ty) {
		return
	}
	last_i := c.file_diagnostics.len - 1
	d := c.file_diagnostics[last_i]
	if d.code !in [u32(2322), 2741, 2739, 2740] {
		return
	}
	lr := binder.get_error_range_for_node_cached(c.sf, left, mut c.err_text_cache)
	if d.start != lr.pos {
		return
	}
	ctors := c.get_construct_signatures_of_type(rhs_ty)
	mut match_rhs := c.has_sig_returning_assignable_to(ctors, lhs_ty)
	unsafe {
		ctors.free()
	}
	if !match_rhs {
		calls := c.get_call_signatures_of_type(rhs_ty)
		match_rhs = c.has_sig_returning_assignable_to(calls, lhs_ty)
		unsafe {
			calls.free()
		}
	}
	if match_rhs {
		rr := binder.get_error_range_for_node_cached(c.sf, right, mut c.err_text_cache)
		c.file_diagnostics[last_i].start = rr.pos
		c.file_diagnostics[last_i].length = if rr.end > rr.pos {
			rr.end - rr.pos
		} else {
			i32(0)
		}
	}
}
