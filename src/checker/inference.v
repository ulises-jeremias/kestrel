module checker

import ast
import binder
import diag
import mem

pub struct InferenceInfo {
pub mut:
	type_parameter    mem.TypeId
	candidates        []mem.TypeId
	contra_candidates []mem.TypeId
	inferred_type     mem.TypeId
	is_fixed          bool
	is_const          bool
	has_constraint    bool
	constraint        mem.TypeId
	default_type      mem.TypeId
}

pub struct InferenceContext {
pub mut:
	inferences   []InferenceInfo
	mapper       MapperId
	blocked      bool
	visited_pos  mem.FlatMapU64[u8]
	visited_neg  mem.FlatMapU64[u8]
	has_tp_cache mem.FlatMapU64[u8]
}

pub fn (mut ctx InferenceContext) free() {
	ctx.visited_pos.free()
	ctx.visited_neg.free()
	ctx.has_tp_cache.free()
}

pub fn (mut c Checker) create_inference_context(type_params []mem.TypeId) InferenceContext {
	mut infos := []InferenceInfo{cap: type_params.len}
	for tp in type_params {
		td := c.store.get(tp)
		con := c.get_constraint_of_type_parameter(tp)
		def_ty := td.type1
		is_const := (td.extra_u8 & 2) != 0
		infos << InferenceInfo{
			type_parameter: tp
			has_constraint: con != mem.nil_type_id
			constraint: con
			default_type: def_ty
			is_const: is_const
		}
	}
	return InferenceContext{
		inferences: infos
	}
}

fn (ctx &InferenceContext) find_param_index(tp mem.TypeId) int {
	for i, info in ctx.inferences {
		if info.type_parameter == tp {
			return i
		}
	}
	return -1
}

fn (mut c Checker) ctx_has_type_param(mut ctx InferenceContext, ty mem.TypeId) bool {
	if ty == mem.nil_type_id || ctx.inferences.len == 0 {
		return false
	}
	if cached := ctx.has_tp_cache.get(u64(ty)) {
		return cached == 2
	}
	mut seen := []mem.TypeId{}
	res := c.ctx_has_tp_worker(ctx, ty, mut seen, 0)
	ctx.has_tp_cache.set(u64(ty), u8(if res { 2 } else { 1 }))
	return res
}

fn (mut c Checker) ctx_has_tp_worker(ctx &InferenceContext, ty mem.TypeId, mut seen []mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 8 {
		return false
	}
	d := c.store.get(ty)
	if d.kind == .type_parameter {
		return ctx.find_param_index(ty) >= 0
	}
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if depth >= 3 {
		if ty in seen {
			return false
		}
		seen << ty
	}
	match d.kind {
		.union, .intersection, .template_literal {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(ctx, c.store.type_list_at(d.scalar0 + i), mut seen, depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(ctx, c.store.tuple_elem_at(d.scalar4 + i).element_type, mut seen, depth + 1) {
					return true
				}
			}
			return false
		}
		.type_reference {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(ctx, c.store.type_list_at(d.scalar0 + i), mut seen, depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping, .evolving_array {
			return c.ctx_has_tp_worker(ctx, d.type0, mut seen, depth + 1)
		}
		.indexed_access, .substitution {
			return c.ctx_has_tp_worker(ctx, d.type0, mut seen, depth + 1)
				|| c.ctx_has_tp_worker(ctx, d.type1, mut seen, depth + 1)
		}
		.conditional {
			return c.ctx_has_tp_worker(ctx, d.type0, mut seen, depth + 1)
				|| c.ctx_has_tp_worker(ctx, d.type1, mut seen, depth + 1)
				|| c.ctx_has_tp_worker(ctx, d.type2, mut seen, depth + 1)
				|| c.ctx_has_tp_worker(ctx, d.type3, mut seen, depth + 1)
		}
		.mapped {
			return c.ctx_has_tp_worker(ctx, d.type1, mut seen, depth + 1)
				|| c.ctx_has_tp_worker(ctx, d.type2, mut seen, depth + 1)
				|| c.ctx_has_tp_worker(ctx, d.type3, mut seen, depth + 1)
		}
		.object, .interface {
			if !c.object_could_contain_type_vars(ty) {
				return false
			}
			if rm := c.store.get_members(ty) {
				for i in 0 .. rm.props_len {
					if c.ctx_has_tp_worker(ctx, c.store.prop_at(rm.props_start + i).prop_type, mut seen, depth + 1) {
						return true
					}
				}
				for i in 0 .. rm.indices_len {
					if c.ctx_has_tp_worker(ctx, c.store.index_at(rm.indices_start + i).value_type, mut seen, depth + 1) {
						return true
					}
				}
				for i in 0 .. rm.call_sigs_len {
					sig := c.store.get_sig(c.store.sig_list_at(rm.call_sigs_start + i))
					for pi in 0 .. sig.params_len {
						if c.ctx_has_tp_worker(ctx, c.store.sig_param_at(sig.params_start + pi).param_type, mut seen, depth + 1) {
							return true
						}
					}
					if c.ctx_has_tp_worker(ctx, sig.resolved_ret_type, mut seen, depth + 1) {
						return true
					}
				}
				return false
			}
			return true
		}
		else {
			return false
		}
	}
}

pub fn (mut c Checker) infer_types(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, depth int) {
	if depth > 10 || source == mem.nil_type_id || target == mem.nil_type_id || ctx.blocked {
		return
	}
	if source == target {
		return
	}
	vkey := (u64(source) << 32) | u64(target)
	if contravariant {
		if ctx.visited_neg.contains(vkey) {
			return
		}
		ctx.visited_neg.set(vkey, 1)
	} else {
		if ctx.visited_pos.contains(vkey) {
			return
		}
		ctx.visited_pos.set(vkey, 1)
	}
	// Check if target is a `NoInfer<T>` marker
	td := c.store.get(target)
	if td.symbol != nil_global_symbol_id {
		sym := c.env.get_symbol(td.symbol)
		if sym.name == 'NoInfer' {
			return
		}
	}
	if td.kind == .type_reference && td.type0 != mem.nil_type_id
		&& c.store.get(td.type0).symbol != nil_global_symbol_id {
		if c.env.get_symbol(c.store.get(td.type0).symbol).name == 'NoInfer' {
			return
		}
	}
	if td.kind == .type_parameter {
		idx := ctx.find_param_index(target)
		if idx >= 0 && !ctx.inferences[idx].is_fixed {
			if contravariant {
				if source !in ctx.inferences[idx].contra_candidates {
					ctx.inferences[idx].contra_candidates << source
				}
			} else {
				if source !in ctx.inferences[idx].candidates {
					ctx.inferences[idx].candidates << source
				}
			}
			return
		}
	}
	if !c.ctx_has_type_param(mut ctx, target) {
		return
	}

	sd := c.store.get(source)

	// Target union: subtract non-matching literal/nullable types when inferring type param
	if (td.flags & tf_union) != 0 {
		mut tp_targets := []mem.TypeId{}
		mut other_targets := []mem.TypeId{}
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if c.store.kind(tm) == .type_parameter && ctx.find_param_index(tm) >= 0 {
				tp_targets << tm
			} else {
				other_targets << tm
			}
		}
		if tp_targets.len > 0 && (sd.flags & tf_union) != 0 {
			mut remaining := []mem.TypeId{}
			for si in 0 .. sd.scalar1 {
				sm := c.store.type_list_at(sd.scalar0 + si)
				mut matched_other := false
				for om in other_targets {
					if c.is_type_assignable_to(sm, om) {
						matched_other = true
						break
					}
				}
				if !matched_other {
					remaining << sm
				}
			}
			if remaining.len > 0 {
				rem_ty := c.get_union_type(remaining)
				for tp in tp_targets {
					c.infer_types(mut ctx, rem_ty, tp, contravariant, depth + 1)
				}
			}
			return
		}
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if c.ctx_has_type_param(mut ctx, tm) {
				c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
			}
		}
		return
	}

	if (sd.flags & tf_union) != 0 {
		for si in 0 .. sd.scalar1 {
			sm := c.store.type_list_at(sd.scalar0 + si)
			c.infer_types(mut ctx, sm, target, contravariant, depth + 1)
		}
		return
	}

	if (td.flags & tf_intersection) != 0 {
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if c.ctx_has_type_param(mut ctx, tm) {
				c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
			}
		}
		return
	}

	if (sd.flags & tf_intersection) != 0 {
		for si in 0 .. sd.scalar1 {
			sm := c.store.type_list_at(sd.scalar0 + si)
			c.infer_types(mut ctx, sm, target, contravariant, depth + 1)
		}
		return
	}

	// Tuple to Tuple / Array inference
	if sd.kind == .tuple && td.kind == .tuple {
		for i in 0 .. int(td.scalar1) {
			te := c.store.tuple_elem_at(td.scalar4 + u32(i))
			if te.is_rest {
				if i < int(sd.scalar1) {
					mut rest_elems := []TupleElementInfo{cap: int(sd.scalar1) - i}
					for j in i .. int(sd.scalar1) {
						rest_elems << c.store.tuple_elem_at(sd.scalar4 + u32(j))
					}
					rest_tuple := c.store.create_tuple_type(rest_elems, false, mem.nil_type_id)
					c.infer_types(mut ctx, rest_tuple, te.element_type, contravariant, depth + 1)
				}
				break
			}
			if i < int(sd.scalar1) {
				se := c.store.tuple_elem_at(sd.scalar4 + u32(i))
				c.infer_types(mut ctx, se.element_type, te.element_type, contravariant,
					depth + 1)
			}
		}
		return
	}

	// Tuple to Array<T> / ReadonlyArray<T> / Iterable<T> / ArrayLike<T> inference
	if sd.kind == .tuple && (c.is_array_type(target) || c.is_iterable_like_type_ref(target)) {
		mut elem_target := c.get_element_type_of_array_type(target)
		if elem_target == mem.nil_type_id || (elem_target == c.store.any_type && td.kind == .type_reference && td.scalar1 >= 1) {
			elem_target = c.store.type_list_at(td.scalar0)
		}
		for i in 0 .. sd.scalar1 {
			se := c.store.tuple_elem_at(sd.scalar4 + i)
			c.infer_types(mut ctx, se.element_type, elem_target, contravariant, depth + 1)
		}
		return
	}

	// Same generic TypeReference (e.g., Promise<string> -> Promise<T>, Array<number> -> Array<T>)
	if sd.kind == .type_reference && td.kind == .type_reference {
		if sd.type0 == td.type0 || c.same_target_symbol(sd.type0, td.type0) {
			n := if sd.scalar1 < td.scalar1 { sd.scalar1 } else { td.scalar1 }
			for i in 0 .. n {
				c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0 + i), c.store.type_list_at(td.scalar0 + i),
					contravariant, depth + 1)
			}
			return
		}
		if (c.is_array_type(source) || c.is_iterable_like_type_ref(source))
			&& (c.is_array_type(target) || c.is_iterable_like_type_ref(target)) {
			if sd.scalar1 >= 1 && td.scalar1 >= 1 {
				c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0), c.store.type_list_at(td.scalar0),
					contravariant, depth + 1)
				return
			}
		}
	}

	// Template literal inference (e.g., `hello_${T}` matched against `'hello_world'`)
	if td.kind == .template_literal && (sd.flags & tf_string_literal) != 0 {
		c.infer_from_template_literal(mut ctx, c.atom_text(mem.AtomId(sd.scalar0)), target,
			contravariant, depth)
		return
	}

	// Object / Function structural inference
	if (sd.flags & tf_object) != 0 && (td.flags & tf_object) != 0 {
		tm := c.resolve_structured_type_members(target)
		if tm.props_len == 0 && tm.indices_len == 0 && tm.call_sigs_len == 0 {
			return
		}
		sm := c.resolve_structured_type_members(source)

		for ti in 0 .. tm.props_len {
			tp := c.store.prop_at(tm.props_start + ti)
			if !c.ctx_has_type_param(mut ctx, tp.prop_type) {
				continue
			}
			if sp := c.store.find_property(sm.props_start, sm.props_len, tp.name_atom) {
				c.infer_types(mut ctx, sp.prop_type, tp.prop_type, contravariant, depth + 1)
			}
		}

		// Index signature inference (e.g., Record<K, V> / { [key: string]: T })
		if tm.indices_len > 0 {
			for t_ix_i in 0 .. tm.indices_len {
				t_ix := c.store.index_at(tm.indices_start + t_ix_i)
				if !c.ctx_has_type_param(mut ctx, t_ix.value_type) {
					continue
				}
				is_num_idx := (c.store.flags(t_ix.key_type) & tf_number) != 0
				for si in 0 .. sm.props_len {
					sp := c.store.prop_at(sm.props_start + si)
					if is_num_idx && !is_numeric_prop_atom(c.atom_text(sp.name_atom)) {
						continue
					}
					c.infer_types(mut ctx, sp.prop_type, t_ix.value_type, contravariant, depth + 1)
				}
				for si in 0 .. sm.indices_len {
					s_ix := c.store.index_at(sm.indices_start + si)
					if is_num_idx && (c.store.flags(s_ix.key_type) & tf_number) == 0 {
						continue
					}
					c.infer_types(mut ctx, s_ix.value_type, t_ix.value_type, contravariant, depth + 1)
				}
			}
		}

		// Call signatures
		if sm.call_sigs_len > 0 && tm.call_sigs_len > 0 {
			s_call0 := c.store.sig_list_at(sm.call_sigs_start)
			t_call0 := c.store.sig_list_at(tm.call_sigs_start)
			ssig := c.store.get_sig(s_call0)
			tsig := c.store.get_sig(t_call0)
			mut eff_ssig := *ssig
			if ssig.type_params_len > 0 && tsig.type_params_len == 0 {
				s_tp := c.store.type_list_slice(ssig.type_params_start, ssig.type_params_len)
				mut s_ctx := c.create_inference_context(s_tp)
				np := if ssig.params_len < tsig.params_len { ssig.params_len } else { tsig.params_len }
				for i in 0 .. np {
					sp0 := c.store.sig_param_at(ssig.params_start + i)
					tp0 := c.store.sig_param_at(tsig.params_start + i)
					c.infer_types(mut s_ctx, tp0.param_type, sp0.param_type,
						false, depth + 1)
				}
				s_inferred := c.get_inferred_types(mut s_ctx)
				s_mapper := c.store.create_type_mapper(s_tp, s_inferred)
				eff_ssig = *c.store.get_sig(c.instantiate_signature(s_call0, s_mapper))
			}
			n := if eff_ssig.params_len < tsig.params_len { eff_ssig.params_len } else { tsig.params_len }
			for i in 0 .. n {
				sp := c.store.sig_param_at(eff_ssig.params_start + i)
				tp := c.store.sig_param_at(tsig.params_start + i)
				// Parameter position flips variance!
				c.infer_types(mut ctx, sp.param_type, tp.param_type, !contravariant,
					depth + 1)
			}
			if eff_ssig.resolved_ret_type != mem.nil_type_id && tsig.resolved_ret_type != mem.nil_type_id {
				c.infer_types(mut ctx, eff_ssig.resolved_ret_type, tsig.resolved_ret_type,
					contravariant, depth + 1)
			}
		}
	}
}

fn is_numeric_prop_atom(s string) bool {
	if s.len == 0 {
		return false
	}
	for ch in s {
		if ch < `0` || ch > `9` {
			return false
		}
	}
	return true
}

fn (c &Checker) same_target_symbol(a mem.TypeId, b mem.TypeId) bool {
	sa := c.store.get(a).symbol
	sb := c.store.get(b).symbol
	return sa != nil_global_symbol_id && sa == sb
}

fn (c &Checker) is_iterable_like_type_ref(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if d.kind != .type_reference || d.type0 == mem.nil_type_id || d.scalar1 < 1 {
		return false
	}
	sym_id := c.store.get(d.type0).symbol
	if sym_id == nil_global_symbol_id {
		return false
	}
	return c.env.get_symbol(sym_id).name in ['Iterable', 'IterableIterator', 'Iterator', 'ArrayLike',
		'ReadonlyArray', 'Array']
}

fn (mut c Checker) infer_from_template_literal(mut ctx InferenceContext, str_val string, target mem.TypeId, contravariant bool, depth int) {
	td := c.store.get(target)
	// TemplateLiteral stores text atoms in scalar2.. or type_lists; if simple prefix/suffix, extract middle
	span_types := c.store.type_list_slice(td.scalar0, td.scalar1)
	if span_types.len == 0 {
		return
	}
	// Stored as alternating [literal_text_type, placeholder_type, literal_text_type, ...]
	mut pos := 0
	for i := 0; i < span_types.len; i++ {
		st_id := span_types[i]
		st_d := c.store.get(st_id)
		if (st_d.flags & tf_string_literal) != 0 {
			lit := c.atom_text(mem.AtomId(st_d.scalar0))
			if pos + lit.len > str_val.len || str_val[pos..pos + lit.len] != lit {
				return
			}
			pos += lit.len
		} else {
			// Placeholder type: find next literal anchor if any
			mut end_pos := str_val.len
			if i + 1 < span_types.len {
				next_d := c.store.get(span_types[i + 1])
				if (next_d.flags & tf_string_literal) != 0 {
					next_lit := c.atom_text(mem.AtomId(next_d.scalar0))
					if next_lit.len > 0 {
						found := str_val.index_after(next_lit, pos) or { return }
						end_pos = found
					}
				}
			}
			sub := str_val[pos..end_pos]
			sub_ty := c.store.get_string_literal_type(sub, false)
			c.infer_types(mut ctx, sub_ty, st_id, contravariant, depth + 1)
			pos = end_pos
		}
	}
}

pub fn (mut c Checker) get_inferred_types(mut ctx InferenceContext) []mem.TypeId {
	mut result := []mem.TypeId{cap: ctx.inferences.len}
	for i in 0 .. ctx.inferences.len {
		ty := c.get_inferred_type_at(mut ctx, i)
		ctx.inferences[i].inferred_type = ty
		result << ty
	}
	// Build mapper and substitute into any dependent constraints/inferences
	mut tps := []mem.TypeId{cap: ctx.inferences.len}
	for info in ctx.inferences {
		tps << info.type_parameter
	}
	ctx.mapper = c.store.create_type_mapper(tps, result)
	return result
}

fn (mut c Checker) get_inferred_type_at(mut ctx InferenceContext, idx int) mem.TypeId {
	info := ctx.inferences[idx]
	if info.is_fixed && info.inferred_type != mem.nil_type_id {
		return info.inferred_type
	}
	if info.candidates.len > 0 {
		// Check if candidates should keep literal types (const type param, or constraint extends string/number/boolean/symbol/keyof)
		keep_literals := info.is_const || c.constraint_preserves_literals(info.constraint)
		mut cands := []mem.TypeId{cap: info.candidates.len}
		for cand in info.candidates {
			if keep_literals {
				cands << c.store.get_regular_type_of_literal_type(cand)
			} else {
				cands << c.get_widened_type(cand)
			}
		}
		mut inferred := c.get_best_common_type(cands)
		if info.has_constraint && info.constraint != mem.nil_type_id {
			inst_con := c.instantiate_type_with_inferences(info.constraint, ctx)
			if !c.is_type_assignable_to(inferred, inst_con) && c.is_type_assignable_to(inst_con, inferred) {
				inferred = inst_con
			}
		}
		return inferred
	}
	if info.contra_candidates.len > 0 {
		return c.get_intersection_type(info.contra_candidates)
	}
	if info.default_type != mem.nil_type_id {
		return c.instantiate_type_with_inferences(info.default_type, ctx)
	}
	if info.has_constraint && info.constraint != mem.nil_type_id {
		return c.instantiate_type_with_inferences(info.constraint, ctx)
	}
	return c.store.unknown_type
}

fn (mut c Checker) instantiate_type_with_inferences(ty mem.TypeId, ctx &InferenceContext) mem.TypeId {
	mut tps := []mem.TypeId{cap: ctx.inferences.len}
	mut vals := []mem.TypeId{cap: ctx.inferences.len}
	for info in ctx.inferences {
		if info.inferred_type != mem.nil_type_id {
			tps << info.type_parameter
			vals << info.inferred_type
		}
	}
	if tps.len == 0 {
		return ty
	}
	m := c.store.create_type_mapper(tps, vals)
	return c.instantiate_type(ty, m)
}

fn (c &Checker) constraint_preserves_literals(con mem.TypeId) bool {
	if con == mem.nil_type_id {
		return false
	}
	cf := c.store.flags(con)
	if (cf & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_index)) != 0 {
		return true
	}
	if (cf & tf_union) != 0 {
		cd := c.store.get(con)
		for m in c.store.type_list_slice(cd.scalar0, cd.scalar1) {
			if c.constraint_preserves_literals(m) {
				return true
			}
		}
	}
	return false
}

pub fn (mut c Checker) get_best_common_type(types []mem.TypeId) mem.TypeId {
	if types.len == 0 {
		return c.store.never_type
	}
	if types.len == 1 {
		return types[0]
	}
	// Check if there is a single supertype among candidates
	mut best := types[0]
	mut all_subtype_of_best := true
	for i in 1 .. types.len {
		if !c.is_type_subtype_of(types[i], best) {
			if c.is_type_subtype_of(best, types[i]) {
				best = types[i]
			} else {
				all_subtype_of_best = false
			}
		}
	}
	if all_subtype_of_best {
		// Verify all elements before best are also subtypes of best
		mut valid := true
		for t in types {
			if !c.is_type_subtype_of(t, best) {
				valid = false
				break
			}
		}
		if valid {
			return best
		}
	}
	return c.get_union_type(types)
}

// ============================================================================
// Call & Overload Resolution
// ============================================================================

struct CallCandidateResult {
mut:
	sig_id      mem.SignatureId
	return_type mem.TypeId
	ok          bool
	arg_errors  int
}

pub fn (mut c Checker) resolve_call(expr mem.NodeId, callee_type mem.TypeId, is_new bool, type_args []mem.TypeId, args []mem.NodeId) (mem.SignatureId, mem.TypeId) {
	if callee_type == mem.nil_type_id || (c.store.flags(callee_type) & tf_any) != 0 {
		for arg in args {
			c.check_expression(arg)
		}
		return mem.nil_signature_id, c.store.any_type
	}
	if (c.store.flags(callee_type) & tf_never) != 0 {
		for arg in args {
			c.check_expression(arg)
		}
		return mem.nil_signature_id, c.store.never_type
	}

	sigs := if is_new {
		c.get_construct_signatures_of_type(callee_type)
	} else {
		c.get_call_signatures_of_type(callee_type)
	}

	if sigs.len == 0 {
		for arg in args {
			c.check_expression(arg)
		}
		if is_new {
			c.error_at_node(expr, 2351, c.type_to_string(callee_type))
		} else {
			c.error_at_node(expr, 2349, c.type_to_string(callee_type))
		}
		return mem.nil_signature_id, c.store.error_type
	}

	// Single signature fast path
	is_super := c.sf.kind(binder.skip_parentheses(c.sf, c.sf.tree.expression_of(expr))) == .super_keyword
	if sigs.len == 1 {
		if is_new && !is_super && (c.store.get_sig(sigs[0]).flags & sig_abstract) != 0 {
			c.error_at_node(expr, 2511)
		}
		res_sig, ret_ty, _ := c.try_resolve_signature(expr, sigs[0], type_args, args,
			[]mem.TypeId{}, true)
		return res_sig, ret_ty
	}

	// Pre-check non-context-sensitive arguments ONCE across all overload candidates
	// so nested overloaded calls (e.g. Effect `pipe`/`dual`) remain O(N) instead of O(M^D).
	mut has_const_tp := false
	for sid in sigs {
		sd := c.store.get_sig(sid)
		for ti in 0 .. sd.type_params_len {
			tp := c.store.type_list_at(sd.type_params_start + ti)
			if (c.store.get(tp).extra_u8 & 2) != 0 {
				has_const_tp = true
				break
			}
		}
		if has_const_tp {
			break
		}
	}
	mut pre_arg_types := []mem.TypeId{len: args.len}
	if !has_const_tp {
		for i, arg in args {
			if !c.is_context_sensitive_for_call_cache(arg) {
				pre_arg_types[i] = c.check_expression(arg)
			}
		}
	}

	// Overload resolution: try candidates silently until one succeeds!
	for sig_id in sigs {
		diag_mark := c.file_diagnostics.len
		res_sig, ret_ty, ok := c.try_resolve_signature(expr, sig_id, type_args, args,
			pre_arg_types, false)
		if ok {
			if is_new && !is_super && (c.store.get_sig(sig_id).flags & sig_abstract) != 0 {
				c.error_at_node(expr, 2511)
			}
			return res_sig, ret_ty
		}
		if c.file_diagnostics.len > diag_mark {
			c.file_diagnostics.trim(diag_mark)
		}
	}

	// None matched: check remaining un-checked arguments and report overload mismatch with elaboration
	for i, arg in args {
		if pre_arg_types[i] == mem.nil_type_id {
			c.check_expression(arg)
		}
	}
	err_node := if args.len > 0 { args[0] } else { expr }
	// Pick last arity-compatible overload for clearer elaboration if available
	eff_count := c.count_expanded_args(args)
	mut last_sig := sigs[sigs.len - 1]
	for s_i := sigs.len - 1; s_i >= 0; s_i-- {
		cand := c.store.get_sig(sigs[s_i])
		cand_rest := (cand.flags & sig_has_rest_parameter) != 0
		if eff_count >= int(cand.min_arg_count) && (cand_rest || eff_count <= int(cand.params_len)) {
			last_sig = sigs[s_i]
			break
		}
	}
	prev_count := c.file_diagnostics.len
	_, last_ret, _ := c.try_resolve_signature(expr, last_sig, type_args, args, pre_arg_types,
		true)
	mut last_err := []diag.Diagnostic{}
	if c.file_diagnostics.len > prev_count {
		for idx in prev_count .. c.file_diagnostics.len {
			last_err << c.file_diagnostics[idx]
		}
		c.file_diagnostics.trim(prev_count)
	}
	r := binder.get_error_range_for_node(c.sf, err_node)
	dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	mut top_diag := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2769)
	if last_err.len > 0 && !c.should_skip_file_diagnostics(c.sf) && !c.is_part_worker {
		mut chain_hdr := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen,
			2770)
		chain_hdr.message_chain << last_err[0]
		top_diag.message_chain << chain_hdr
	}
	if !c.is_part_worker && !c.should_skip_file_diagnostics(c.sf) {
		c.file_diagnostics << top_diag
	}
	return last_sig, last_ret
}

fn (mut c Checker) try_resolve_signature(call_expr mem.NodeId, sig_id mem.SignatureId, explicit_type_args []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, report_errors bool) (mem.SignatureId, mem.TypeId, bool) {
	sig := c.store.get_sig(sig_id)

	// Arity check (before slicing params or type_params)
	has_rest := (sig.flags & sig_has_rest_parameter) != 0
	effective_arg_count := c.count_expanded_args(args)
	if effective_arg_count < int(sig.min_arg_count) {
		if report_errors {
			c.error_at_node(call_expr, 2554, int(sig.min_arg_count).str(), effective_arg_count.str())
		}
		return sig_id, sig.resolved_ret_type, false
	}
	if !has_rest && effective_arg_count > int(sig.params_len) {
		if report_errors {
			c.error_at_node(call_expr, 2554, int(sig.params_len).str(), effective_arg_count.str())
		}
		return sig_id, sig.resolved_ret_type, false
	}

	type_params := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
	params := c.store.sig_param_slice(sig.params_start, sig.params_len)

	// Type argument count check (honoring default type arguments)
	mut min_type_args := type_params.len
	for min_type_args > 0 && c.store.get(type_params[min_type_args - 1]).type1 != mem.nil_type_id {
		min_type_args--
	}
	if explicit_type_args.len > 0
		&& (explicit_type_args.len < min_type_args || explicit_type_args.len > type_params.len) {
		if report_errors {
			exp_str := if min_type_args == type_params.len {
				type_params.len.str()
			} else {
				'${min_type_args}-${type_params.len}'
			}
			c.error_at_node(call_expr, 2558, exp_str, explicit_type_args.len.str())
		}
		return sig_id, sig.resolved_ret_type, false
	}

	mut inst_sig_id := sig_id
	mut mapper := nil_mapper_id
	mut pass1_args := []mem.TypeId{}
	mut pass2_args := []mem.TypeId{}
	mut pass2_ptys := []mem.TypeId{}

	if type_params.len > 0 {
		if explicit_type_args.len > 0 {
			eff_type_args := c.fill_default_type_arguments(type_params, explicit_type_args)
			mapper = c.store.create_type_mapper(type_params, eff_type_args)
			// Check type argument constraints
			for i, tp in type_params {
				con := c.get_constraint_of_type_parameter(tp)
				if con != mem.nil_type_id {
					inst_con := c.instantiate_type(con, mapper)
					if !c.is_type_assignable_to(eff_type_args[i], inst_con) {
						if report_errors {
							c.error_at_node(call_expr, 2344, c.type_to_string(eff_type_args[i]),
								c.type_to_string(inst_con))
						}
						return sig_id, sig.resolved_ret_type, false
					}
				}
			}
			inst_sig_id = c.instantiate_signature(sig_id, mapper)
		} else {
			// Two-pass generic type inference!
			mut ctx := c.create_inference_context(type_params)
			pass1_args = []mem.TypeId{len: args.len}
			// Pass 1: infer from non-context-sensitive arguments
			for i, arg in args {
				if c.is_context_sensitive_expr(arg) {
					continue
				}
				p_ty := c.get_param_type_for_arg(params, i, has_rest)
				if p_ty == mem.nil_type_id {
					continue
				}
				use_const := c.param_uses_const_type_param(p_ty, type_params)
				arg_ty := if !use_const && pre_arg_types.len == args.len
					&& pre_arg_types[i] != mem.nil_type_id {
					pre_arg_types[i]
				} else if use_const {
					c.check_const_assertion_expr(arg)
				} else {
					c.check_expression_for_call(arg, mem.nil_type_id, report_errors)
				}
				pass1_args[i] = arg_ty
				c.infer_types(mut ctx, arg_ty, p_ty, false, 0)
			}
			// Fallback: infer from contextual return type only for type params with no arg candidates
			ctx_ret := c.get_contextual_type_for_node(call_expr)
			if ctx_ret != mem.nil_type_id && sig.resolved_ret_type != mem.nil_type_id {
				mut missing_cands := false
				for info in ctx.inferences {
					if info.candidates.len == 0 && info.contra_candidates.len == 0 {
						missing_cands = true
						break
					}
				}
				if missing_cands {
					mut ret_ctx := c.create_inference_context(type_params)
					c.infer_types(mut ret_ctx, ctx_ret, sig.resolved_ret_type, false,
						0)
					for idx in 0 .. ctx.inferences.len {
						if ctx.inferences[idx].candidates.len == 0
							&& ctx.inferences[idx].contra_candidates.len == 0 {
							ctx.inferences[idx].candidates = ret_ctx.inferences[idx].candidates.clone()
						}
					}
				}
			}
			inferred_pass1 := c.get_inferred_types(mut ctx)
			mut mapper1 := c.store.create_type_mapper(type_params, inferred_pass1)

			// Pass 2: contextually type context-sensitive args (callbacks/lambdas) & re-infer return/body
			mut had_ctx_sensitive := false
			pass2_args = []mem.TypeId{len: args.len}
			pass2_ptys = []mem.TypeId{len: args.len}
			for i, arg in args {
				if !c.is_context_sensitive_expr(arg) {
					continue
				}
				had_ctx_sensitive = true
				p_ty := c.get_param_type_for_arg(params, i, has_rest)
				if p_ty == mem.nil_type_id {
					continue
				}
				ctx_p_ty := c.instantiate_type(p_ty, mapper1)
				arg_ty := c.check_expression_with_contextual_type(arg, ctx_p_ty)
				pass2_args[i] = arg_ty
				pass2_ptys[i] = ctx_p_ty
				mut had_empty := false
				for info in ctx.inferences {
					if info.candidates.len == 0 && info.contra_candidates.len == 0 {
						had_empty = true
						break
					}
				}
				c.infer_types(mut ctx, arg_ty, p_ty, false, 0)
				if had_empty && i + 1 < args.len {
					mut has_more_ctx := false
					for j in i + 1 .. args.len {
						if c.is_context_sensitive_expr(args[j]) {
							has_more_ctx = true
							break
						}
					}
					if has_more_ctx {
						mapper1 = c.store.create_type_mapper(type_params, c.get_inferred_types(mut ctx))
					}
				}
			}
			inferred := if had_ctx_sensitive {
				c.get_inferred_types(mut ctx)
			} else {
				inferred_pass1
			}
			ctx.free()
			mapper = c.store.create_type_mapper(type_params, inferred)
			// Verify inferred type arguments satisfy parameter constraints
			for i, tp in type_params {
				con := c.get_constraint_of_type_parameter(tp)
				if con != mem.nil_type_id {
					inst_con := c.instantiate_type(con, mapper)
					if !c.is_type_assignable_to(inferred[i], inst_con) {
						if report_errors {
							err_node := if args.len > 0 { args[0] } else { call_expr }
							c.error_at_node(err_node, 2345, c.type_to_string(inferred[i]),
								c.type_to_string(inst_con))
						}
						return sig_id, sig.resolved_ret_type, false
					}
				}
			}
			inst_sig_id = c.instantiate_signature(sig_id, mapper)
		}
	}

	// Check `this` parameter if present
	eff_sig := c.store.get_sig(inst_sig_id)
	if eff_sig.this_param_type != mem.nil_type_id {
		callee := c.sf.tree.expression_of(call_expr)
		if c.sf.kind(callee) == .property_access_expression {
			recv := c.sf.tree.expression_of(callee)
			recv_ty := c.check_expression(recv)
			if !c.is_type_assignable_to(recv_ty, eff_sig.this_param_type) {
				if report_errors {
					c.error_at_node(call_expr, 2684, c.type_to_string(eff_sig.this_param_type),
						c.type_to_string(recv_ty))
				}
				return inst_sig_id, eff_sig.resolved_ret_type, false
			}
		}
	}

	// Check arguments against instantiated parameter types
	eff_params := c.store.sig_param_slice(eff_sig.params_start, eff_sig.params_len)
	mut all_ok := true
	for i, arg in args {
		if c.sf.kind(arg) == .spread_element {
			sp_expr := c.sf.tree.expression_of(arg)
			sp_ty := c.check_expression(sp_expr)
			if !c.is_iterable_or_array(sp_ty) && (c.store.flags(sp_ty) & tf_any) == 0 {
				if report_errors {
					c.error_at_node(arg, 2556)
				}
				all_ok = false
			}
			continue
		}
		p_ty := c.get_param_type_for_arg(eff_params, i, has_rest)
		if p_ty == mem.nil_type_id {
			continue
		}
		arg_ty := if pre_arg_types.len == args.len && pre_arg_types[i] != mem.nil_type_id {
			pre_arg_types[i]
		} else if pass1_args.len == args.len && pass1_args[i] != mem.nil_type_id
			&& !c.is_context_sensitive_for_call_cache(arg) {
			pass1_args[i]
		} else if pass2_args.len == args.len && pass2_args[i] != mem.nil_type_id
			&& pass2_ptys[i] == p_ty {
			pass2_args[i]
		} else {
			c.check_expression_with_contextual_type(arg, p_ty)
		}
		if report_errors {
			if !c.check_type_assignable_to_with_code(arg_ty, p_ty, arg, 2345) {
				all_ok = false
			}
		} else {
			if !c.is_type_assignable_to(arg_ty, p_ty) {
				all_ok = false
				break
			}
		}
	}
	return inst_sig_id, eff_sig.resolved_ret_type, all_ok
}

fn (c &Checker) param_uses_const_type_param(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	if c.store.kind(p_ty) == .type_parameter {
		for tp in type_params {
			if tp == p_ty && (c.store.get(tp).extra_u8 & 2) != 0 {
				return true
			}
		}
	}
	return false
}

fn (c &Checker) count_expanded_args(args []mem.NodeId) int {
	mut n := 0
	for arg in args {
		if c.sf.kind(arg) == .spread_element {
			// Conservative: a spread satisfies variadic args
			n += 1
		} else {
			n++
		}
	}
	return n
}

fn (c &Checker) get_param_type_for_arg(params []SignatureParam, idx int, has_rest bool) mem.TypeId {
	if idx < params.len {
		p := params[idx]
		if p.is_rest {
			return c.get_element_type_of_array_type(p.param_type)
		}
		mut ty := p.param_type
		if p.is_optional && c.strict_null_checks() {
			ty = c.get_optional_type(ty, true)
		}
		return ty
	}
	if has_rest && params.len > 0 {
		last := params[params.len - 1]
		return c.get_element_type_of_array_type(last.param_type)
	}
	return mem.nil_type_id
}

fn (mut c Checker) check_expression_for_call(expr mem.NodeId, contextual mem.TypeId, _report bool) mem.TypeId {
	if contextual != mem.nil_type_id {
		return c.check_expression_with_contextual_type(expr, contextual)
	}
	return c.check_expression(expr)
}

fn (c &Checker) is_context_sensitive_expr(node mem.NodeId) bool {
	return c.is_context_sensitive_expr_depth(node, 0)
}

fn (c &Checker) is_context_sensitive_expr_depth(node mem.NodeId, depth int) bool {
	if node == mem.nil_node_id || depth > 6 {
		return false
	}
	k := c.sf.kind(node)
	if k == .arrow_function || k == .function_expression {
		params := c.sf.tree.list_slice(c.sf.tree.parameters_of(node))
		for p in params {
			if c.sf.tree.type_of(p) == mem.nil_node_id {
				return true
			}
		}
		return c.sf.tree.type_of(node) == mem.nil_node_id
	}
	if k == .parenthesized_expression {
		return c.is_context_sensitive_expr_depth(c.sf.tree.expression_of(node), depth + 1)
	}
	if k == .object_literal_expression {
		for p in c.sf.tree.list_slice(c.sf.tree.properties_of(node)) {
			pk := c.sf.kind(p)
			if pk == .property_assignment {
				if c.is_context_sensitive_expr_depth(c.sf.tree.initializer_of(p), depth + 1) {
					return true
				}
			} else if pk == .spread_assignment {
				if c.is_context_sensitive_expr_depth(c.sf.tree.expression_of(p), depth + 1) {
					return true
				}
			}
		}
		return false
	}
	if k == .array_literal_expression {
		for el in c.sf.tree.list_slice(c.sf.tree.elements_of(node)) {
			if c.is_context_sensitive_expr_depth(el, depth + 1) {
				return true
			}
		}
		return false
	}
	if k == .conditional_expression {
		return c.is_context_sensitive_expr_depth(c.sf.tree.get_node_field_row(node,
			&ast.slot_when_true), depth + 1)
			|| c.is_context_sensitive_expr_depth(c.sf.tree.get_node_field_row(node,
			&ast.slot_when_false), depth + 1)
	}
	if k == .call_expression {
		cv := c.sf.tree.as_call_expr(node)
		if c.sf.tree.list_slice(cv.type_arguments).len == 0 {
			for arg in c.sf.tree.list_slice(cv.arguments) {
				if c.is_context_sensitive_expr_depth(arg, depth + 1) {
					return true
				}
			}
		}
		return false
	}
	return false
}

fn (c &Checker) is_context_sensitive_for_call_cache(node mem.NodeId) bool {
	k := c.sf.kind(node)
	if k == .arrow_function || k == .function_expression || k == .object_literal_expression
		|| k == .array_literal_expression || k == .spread_element
		|| k == .conditional_expression {
		return true
	}
	if k == .call_expression {
		return c.is_context_sensitive_expr(node)
	}
	if k == .parenthesized_expression {
		return c.is_context_sensitive_for_call_cache(c.sf.tree.expression_of(node))
	}
	return false
}

// ============================================================================
// Contextual Typing
// ============================================================================

pub fn (mut c Checker) get_contextual_type_for_node(node mem.NodeId) mem.TypeId {
	if node == mem.nil_node_id {
		return mem.nil_type_id
	}
	if cached := c.contextual_type_stack.get(u64(node)) {
		return cached
	}
	parent := c.sf.tree.parent(node)
	if parent == mem.nil_node_id {
		return mem.nil_type_id
	}
	pk := c.sf.kind(parent)
	match pk {
		.variable_declaration {
			if c.sf.tree.initializer_of(parent) == node {
				t_node := c.sf.tree.type_of(parent)
				if t_node != mem.nil_node_id {
					return c.get_type_from_type_node(t_node)
				}
			}
		}
		.parameter {
			if c.sf.tree.initializer_of(parent) == node {
				t_node := c.sf.tree.type_of(parent)
				if t_node != mem.nil_node_id {
					return c.get_type_from_type_node(t_node)
				}
			}
		}
		.property_declaration {
			if c.sf.tree.initializer_of(parent) == node {
				t_node := c.sf.tree.type_of(parent)
				if t_node != mem.nil_node_id {
					return c.get_type_from_type_node(t_node)
				}
			}
		}
		.satisfies_expression, .type_assertion_expression, .as_expression {
			t_node := c.sf.tree.type_of(parent)
			if t_node != mem.nil_node_id {
				if c.sf.kind(t_node) == .const_keyword {
					return mem.nil_type_id
				}
				if c.sf.kind(t_node) == .type_reference {
					tn := c.sf.tree.get_node_field_row(t_node, &ast.slot_type_name)
					if c.sf.kind(tn) == .const_keyword
						|| (c.sf.kind(tn) == .identifier && c.sf.tree.identifier_text(tn) == 'const') {
						return mem.nil_type_id
					}
				}
				return c.get_type_from_type_node(t_node)
			}
		}
		.parenthesized_expression {
			return c.get_contextual_type_for_node(parent)
		}
		.return_statement {
			fn_node := c.get_containing_function(parent)
			if fn_node != mem.nil_node_id {
				ret_node := c.sf.tree.type_of(fn_node)
				if ret_node != mem.nil_node_id {
					ret_ty := c.get_type_from_type_node(ret_node)
					if binder.is_async_function(c.sf, fn_node) {
						return c.unwrap_awaited_type(ret_ty)
					}
					return ret_ty
				}
				// Contextual return type of arrow/function expression
				fn_ctx := c.get_contextual_type_for_node(fn_node)
				if fn_ctx != mem.nil_type_id {
					sigs := c.get_call_signatures_of_type(fn_ctx)
					if sigs.len > 0 {
						rt := c.store.get_sig(sigs[0]).resolved_ret_type
						if binder.is_async_function(c.sf, fn_node) {
							return c.unwrap_awaited_type(rt)
						}
						return rt
					}
				}
			}
		}
		.property_assignment {
			if c.sf.tree.initializer_of(parent) == node {
				obj_lit := c.sf.tree.parent(parent)
				if obj_lit != mem.nil_node_id {
					obj_ctx := c.get_contextual_type_for_node(obj_lit)
					if obj_ctx != mem.nil_type_id {
						pname := c.sf.tree.name_of(parent)
						if pname != mem.nil_node_id {
							prop_txt := c.get_property_name_text(pname)
							if prop_txt != '' {
								return c.get_type_of_property_of_contextual_type(obj_ctx,
									prop_txt)
							}
						}
					}
				}
			}
		}
		.array_literal_expression {
			arr_ctx := c.get_contextual_type_for_node(parent)
			if arr_ctx != mem.nil_type_id {
				elems := c.sf.tree.list_slice(c.sf.tree.elements_of(parent))
				for idx, el in elems {
					if el == node {
						return c.get_contextual_element_type(arr_ctx, idx)
					}
				}
			}
		}
		.binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(parent, &ast.slot_operator_token))
			if op == .equals_token && c.sf.tree.get_node_field_row(parent, &ast.slot_right) == node {
				left := c.sf.tree.get_node_field_row(parent, &ast.slot_left)
				return c.check_expression(left)
			}
		}
		.conditional_expression {
			wt := c.sf.tree.get_node_field_row(parent, &ast.slot_when_true)
			wf := c.sf.tree.get_node_field_row(parent, &ast.slot_when_false)
			if node == wt || node == wf {
				return c.get_contextual_type_for_node(parent)
			}
		}
		.arrow_function {
			if c.sf.tree.body_of(parent) == node {
				fn_ctx := c.get_contextual_type_for_node(parent)
				if fn_ctx != mem.nil_type_id {
					sigs := c.get_call_signatures_of_type(fn_ctx)
					if sigs.len > 0 {
						rt := c.store.get_sig(sigs[0]).resolved_ret_type
						if binder.is_async_function(c.sf, parent) {
							return c.unwrap_awaited_type(rt)
						}
						return rt
					}
				}
			}
		}
		else {}
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_type_of_property_of_contextual_type(ctx_ty mem.TypeId, prop_name string) mem.TypeId {
	atom := c.intern_atom(prop_name)
	d := c.store.get(ctx_ty)
	if (d.flags & tf_union) != 0 {
		mut parts := []mem.TypeId{}
		for m in c.store.type_list_slice(d.scalar0, d.scalar1) {
			pt := c.get_type_of_property_of_contextual_type(m, prop_name)
			if pt != mem.nil_type_id {
				parts << pt
			}
		}
		if parts.len > 0 {
			return c.get_union_type(parts)
		}
		return mem.nil_type_id
	}
	if p := c.get_property_of_type(ctx_ty, atom) {
		return p.prop_type
	}
	if idx_ty := c.get_index_type_of_type_by_kind(ctx_ty, .string) {
		return idx_ty
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_contextual_element_type(arr_ctx mem.TypeId, idx int) mem.TypeId {
	d := c.store.get(arr_ctx)
	if (d.flags & tf_union) != 0 {
		mut parts := []mem.TypeId{}
		for m in c.store.type_list_slice(d.scalar0, d.scalar1) {
			et := c.get_contextual_element_type(m, idx)
			if et != mem.nil_type_id {
				parts << et
			}
		}
		if parts.len > 0 {
			return c.get_union_type(parts)
		}
		return mem.nil_type_id
	}
	if d.kind == .tuple {
		elems := c.store.tuple_elem_slice(d.scalar4, d.scalar1)
		if idx < elems.len {
			return elems[idx].element_type
		}
		if elems.len > 0 && elems[elems.len - 1].is_rest {
			return elems[elems.len - 1].element_type
		}
		return mem.nil_type_id
	}
	if c.is_array_type(arr_ctx) {
		return c.get_element_type_of_array_type(arr_ctx)
	}
	return mem.nil_type_id
}
