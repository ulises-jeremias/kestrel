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
	inferences    []InferenceInfo
	mapper        MapperId
	erased_mapper MapperId
	blocked       bool
	visited_pos   mem.FlatMapU64[u8]
	visited_neg   mem.FlatMapU64[u8]
	has_tp_cache  mem.FlatMapU64[u8]
	tp_seen       mem.FlatMapU64[u8]
}

pub fn (mut ctx InferenceContext) free() {
	ctx.visited_pos.free()
	ctx.visited_neg.free()
	ctx.has_tp_cache.free()
	ctx.tp_seen.free()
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
	ctx.tp_seen.clear()
	res := c.ctx_has_tp_worker(mut ctx, ty, 0)
	ctx.has_tp_cache.set(u64(ty), u8(if res { 2 } else { 1 }))
	return res
}

fn (mut c Checker) ctx_has_tp_worker(mut ctx InferenceContext, ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 8 {
		return false
	}
	if depth >= 1 {
		if cached := ctx.has_tp_cache.get(u64(ty)) {
			return cached == 2
		}
		if ctx.tp_seen.contains(u64(ty)) {
			return false
		}
		ctx.tp_seen.set(u64(ty), 1)
	}
	d := c.store.get(ty)
	if d.kind == .type_parameter {
		return ctx.find_param_index(ty) >= 0
	}
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if (d.object_flags & of_could_contain_type_variables_computed) != 0
		&& (d.object_flags & of_could_contain_type_variables) == 0 {
		return false
	}
	match d.kind {
		.union, .intersection, .template_literal {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(mut ctx, c.store.type_list_at(d.scalar0 + i), depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(mut ctx, c.store.tuple_elem_at(d.scalar4 + i).element_type,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.type_reference {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(mut ctx, c.store.type_list_at(d.scalar0 + i), depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping, .evolving_array {
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
		}
		.indexed_access, .substitution {
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type1, depth + 1)
		}
		.conditional {
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type1, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type2, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type3, depth + 1)
		}
		.mapped {
			return c.ctx_has_tp_worker(mut ctx, d.type1, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type2, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type3, depth + 1)
		}
		.object, .interface {
			if !c.object_could_contain_type_vars(ty) {
				return false
			}
			if rm := c.store.get_members(ty) {
				for i in 0 .. rm.props_len {
					if c.ctx_has_tp_worker(mut ctx, c.store.prop_at(rm.props_start + i).prop_type,
						depth + 1) {
						return true
					}
				}
				for i in 0 .. rm.indices_len {
					if c.ctx_has_tp_worker(mut ctx, c.store.index_at(rm.indices_start + i).value_type,
						depth + 1) {
						return true
					}
				}
				for i in 0 .. rm.call_sigs_len {
					sig := c.store.get_sig(c.store.sig_list_at(rm.call_sigs_start + i))
					if sig.this_param_type != mem.nil_type_id
						&& c.ctx_has_tp_worker(mut ctx, sig.this_param_type, depth + 1) {
						return true
					}
					for pi in 0 .. sig.params_len {
						if c.ctx_has_tp_worker(mut ctx, c.store.sig_param_at(sig.params_start + pi).param_type,
							depth + 1) {
							return true
						}
					}
					if c.ctx_has_tp_worker(mut ctx, sig.resolved_ret_type, depth + 1) {
						return true
					}
					if sig.has_type_predicate && sig.predicate.target_type != mem.nil_type_id
						&& c.ctx_has_tp_worker(mut ctx, sig.predicate.target_type, depth + 1) {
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

fn (mut c Checker) get_erased_ctx_mapper(mut ctx InferenceContext) MapperId {
	if ctx.erased_mapper != nil_mapper_id {
		return ctx.erased_mapper
	}
	mut tps := []mem.TypeId{cap: ctx.inferences.len}
	mut vals := []mem.TypeId{cap: ctx.inferences.len}
	for info in ctx.inferences {
		tps << info.type_parameter
		if info.has_constraint && info.constraint != mem.nil_type_id
			&& !c.ctx_has_type_param(mut ctx, info.constraint) {
			vals << info.constraint
		} else {
			vals << c.store.any_type
		}
	}
	ctx.erased_mapper = c.store.create_type_mapper(tps, vals)
	return ctx.erased_mapper
}

pub fn (mut c Checker) infer_types(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, depth int) {
	if depth > 10 || c.infer_depth >= 16 || source == mem.nil_type_id || target == mem.nil_type_id || ctx.blocked {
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
	if !c.ctx_has_type_param(mut ctx, target) {
		return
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

	// Union-to-union: pair identical-target TypeReferences (e.g. Transform<T, E> in Getter union)
	// before falling back to cartesian union splitting.
	if (td.flags & tf_union) != 0 && (sd.flags & tf_union) != 0 {
		mut other_targets := []mem.TypeId{}
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if !c.ctx_has_type_param(mut ctx, tm) {
				other_targets << tm
			}
		}
		mut rem_for_tp := mem.nil_type_id
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if !c.ctx_has_type_param(mut ctx, tm) {
				continue
			}
			tmd := c.store.get(tm)
			mut paired := false
			if tmd.kind == .type_reference {
				for si in 0 .. sd.scalar1 {
					sm := c.store.type_list_at(sd.scalar0 + si)
					smd := c.store.get(sm)
					if smd.kind == .type_reference
						&& (smd.type0 == tmd.type0 || c.same_target_symbol(smd.type0, tmd.type0)) {
						c.infer_types(mut ctx, sm, tm, contravariant, depth + 1)
						paired = true
					}
				}
			}
			if !paired {
				if tmd.kind == .type_parameter && ctx.find_param_index(tm) >= 0
					&& other_targets.len > 0 {
					if rem_for_tp == mem.nil_type_id {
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
						rem_for_tp = if remaining.len > 0 {
							c.get_union_type(remaining)
						} else {
							source
						}
					}
					c.infer_types(mut ctx, rem_for_tp, tm, contravariant, depth + 1)
				} else {
					c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
				}
			}
		}
		return
	}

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
		if !contravariant && (sd.flags & tf_union) == 0 && td.scalar1 > 1 {
			em := c.get_erased_ctx_mapper(mut ctx)
			mut matched := []mem.TypeId{}
			for ti in 0 .. td.scalar1 {
				tm := c.store.type_list_at(td.scalar0 + ti)
				if !c.ctx_has_type_param(mut ctx, tm) {
					if c.is_type_assignable_to(source, tm) {
						matched << tm
					}
					continue
				}
				erased_tm := c.instantiate_type(tm, em)
				if c.is_type_assignable_to(source, erased_tm) {
					matched << tm
				}
			}
			if matched.len > 0 && matched.len < int(td.scalar1) {
				for tm in matched {
					if c.ctx_has_type_param(mut ctx, tm) {
						c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
					}
				}
				return
			}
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
		if !contravariant && (sd.flags & tf_union) == 0 && td.scalar1 > 1 {
			em := c.get_erased_ctx_mapper(mut ctx)
			mut matched := []mem.TypeId{}
			for ti in 0 .. td.scalar1 {
				tm := c.store.type_list_at(td.scalar0 + ti)
				if !c.ctx_has_type_param(mut ctx, tm) {
					if c.is_type_assignable_to(source, tm) {
						matched << tm
					}
					continue
				}
				erased_tm := c.instantiate_type(tm, em)
				if c.is_type_assignable_to(source, erased_tm) {
					matched << tm
				}
			}
			if matched.len > 0 && matched.len < int(td.scalar1) {
				for tm in matched {
					if c.ctx_has_type_param(mut ctx, tm) {
						c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
					}
				}
				return
			}
		}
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
		if c.infer_from_base_types(mut ctx, source, target, contravariant, depth) {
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
		mut any_tp := tm.call_sigs_len > 0
		if !any_tp {
			for ti in 0 .. tm.props_len {
				if c.ctx_has_type_param(mut ctx, c.store.prop_at(tm.props_start + ti).prop_type) {
					any_tp = true
					break
				}
			}
		}
		if !any_tp {
			for t_ix_i in 0 .. tm.indices_len {
				if c.ctx_has_type_param(mut ctx, c.store.index_at(tm.indices_start + t_ix_i).value_type) {
					any_tp = true
					break
				}
			}
		}
		if !any_tp {
			return
		}
		sm := c.resolve_structured_type_members(source)

		// Skip mismatched discriminated union branches (e.g. TransformOptional vs Transform)
		for ti in 0 .. tm.props_len {
			tp := c.store.prop_at(tm.props_start + ti)
			if (c.store.flags(tp.prop_type) & tf_unit) != 0 {
				if sp := c.store.find_property_in_members(sm, tp.name_atom) {
					if (c.store.flags(sp.prop_type) & tf_unit) != 0 && sp.prop_type != tp.prop_type
						&& !c.is_type_assignable_to(sp.prop_type, tp.prop_type) {
						return
					}
				}
			}
		}

		for ti in 0 .. tm.props_len {
			tp := c.store.prop_at(tm.props_start + ti)
			if !c.ctx_has_type_param(mut ctx, tp.prop_type) {
				continue
			}
			if sp := c.store.find_property_in_members(sm, tp.name_atom) {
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
				np := if ssig.params_len < tsig.params_len { ssig.params_len } else { tsig.params_len }
				mut p_tps := []mem.TypeId{}
				mut p_vals := []mem.TypeId{}
				for ci in 0 .. ctx.inferences.len {
					cinfo := ctx.inferences[ci]
					if cinfo.is_fixed && cinfo.inferred_type != mem.nil_type_id {
						p_tps << cinfo.type_parameter
						p_vals << cinfo.inferred_type
					} else if cinfo.candidates.len > 0 || cinfo.contra_candidates.len > 0 {
						p_tps << cinfo.type_parameter
						p_vals << c.get_inferred_type_at(mut ctx, ci)
					}
				}
				partial_mapper := if p_tps.len > 0 {
					c.store.create_type_mapper(p_tps, p_vals)
				} else {
					nil_mapper_id
				}
				mut s_ctx := c.create_inference_context(s_tp)
				for i in 0 .. np {
					sp0 := c.store.sig_param_at(ssig.params_start + i)
					tp0 := c.store.sig_param_at(tsig.params_start + i)
					eff_tp0 := if partial_mapper != nil_mapper_id {
						c.instantiate_type(tp0.param_type, partial_mapper)
					} else {
						tp0.param_type
					}
					c.infer_types(mut s_ctx, eff_tp0, sp0.param_type,
						false, depth + 1)
				}
				s_inferred := c.get_inferred_types(mut s_ctx)
				s_ctx.free()
				s_mapper := c.store.create_type_mapper(s_tp, s_inferred)
				eff_ssig = *c.store.get_sig(c.instantiate_signature(s_call0, s_mapper))
			}
			t_has_rest := tsig.params_len > 0
				&& c.store.sig_param_at(tsig.params_start + tsig.params_len - 1).is_rest
			if t_has_rest {
				rest_i := int(tsig.params_len) - 1
				s_len := int(eff_ssig.params_len)
				fixed_n := if s_len < rest_i { s_len } else { rest_i }
				for i in 0 .. fixed_n {
					sp := c.store.sig_param_at(eff_ssig.params_start + u32(i))
					tp := c.store.sig_param_at(tsig.params_start + u32(i))
					c.infer_types(mut ctx, sp.param_type, tp.param_type, !contravariant,
						depth + 1)
				}
				tp_rest := c.store.sig_param_at(tsig.params_start + u32(rest_i))
				if s_len == int(tsig.params_len)
					&& c.store.sig_param_at(eff_ssig.params_start + u32(rest_i)).is_rest {
					sp_rest := c.store.sig_param_at(eff_ssig.params_start + u32(rest_i))
					c.infer_types(mut ctx, sp_rest.param_type, tp_rest.param_type, !contravariant,
						depth + 1)
				} else {
					mut rest_elems := []TupleElementInfo{}
					if s_len > rest_i {
						rest_elems = []TupleElementInfo{cap: s_len - rest_i}
						for i in rest_i .. s_len {
							sp := c.store.sig_param_at(eff_ssig.params_start + u32(i))
							mut elem_ty := sp.param_type
							if sp.is_rest {
								elem_ty = c.get_element_type_of_array_type(elem_ty)
							}
							rest_elems << TupleElementInfo{
								element_type: elem_ty
								is_optional: sp.is_optional
								is_rest: sp.is_rest
							}
						}
					}
					rest_tup := c.store.create_tuple_type(rest_elems, false, mem.nil_type_id)
					c.infer_types(mut ctx, rest_tup, tp_rest.param_type, !contravariant,
						depth + 1)
				}
			} else {
				n := if eff_ssig.params_len < tsig.params_len { eff_ssig.params_len } else { tsig.params_len }
				for i in 0 .. n {
					sp := c.store.sig_param_at(eff_ssig.params_start + i)
					tp := c.store.sig_param_at(tsig.params_start + i)
					// Parameter position flips variance!
					c.infer_types(mut ctx, sp.param_type, tp.param_type, !contravariant,
						depth + 1)
				}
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

fn (mut c Checker) infer_from_base_types(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, depth int) bool {
	if depth >= 6 {
		return false
	}
	sd := c.store.get(source)
	td := c.store.get(target)
	base_sym_id := c.store.get(sd.type0).symbol
	if base_sym_id == nil_global_symbol_id {
		return false
	}
	sym := c.env.get_symbol(base_sym_id)
	if sym.declarations.len == 0 {
		return false
	}
	t_sym := c.store.get(td.type0).symbol
	if t_sym == nil_global_symbol_id {
		return false
	}
	src_tps := c.get_type_parameters_of_type(sd.type0)
	src_raw_args := c.store.type_list_slice(sd.scalar0, sd.scalar1)
	src_args := c.pad_type_arguments_with_defaults(src_tps, if src_raw_args.len > src_tps.len {
		src_raw_args[..src_tps.len]
	} else {
		src_raw_args
	})
	src_mapper := if src_tps.len > 0 && src_args.len == src_tps.len {
		c.store.create_type_mapper(src_tps, src_args)
	} else {
		nil_mapper_id
	}
	saved_sf := c.sf
	saved_bf := c.bf
	mut found := false
	for d in sym.declarations {
		sf := c.env.source_file(d.file_id)
		if isnil(sf) {
			continue
		}
		dk := sf.kind(d.node)
		if dk !in [.interface_declaration, .class_declaration, .class_expression] {
			continue
		}
		clauses := sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)
		if sf.tree.list_len(clauses) == 0 {
			continue
		}
		c.sf = sf
		c.bf = c.env.bound_file(d.file_id)
		for cl in sf.tree.list_slice(clauses) {
			tok := unsafe { ast.SyntaxKind(u16(sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok != .extends_keyword {
				continue
			}
			for ht in sf.tree.list_slice(sf.tree.get_list_field_row(cl, &ast.slot_types)) {
				mut bty := c.get_type_from_heritage_clause_element(ht)
				if bty == mem.nil_type_id {
					continue
				}
				if src_mapper != nil_mapper_id {
					bty = c.instantiate_type(bty, src_mapper)
				}
				bd := c.store.get(bty)
				if bd.kind == .type_reference && c.same_target_symbol(bd.type0, td.type0) {
					c.sf = saved_sf
					c.bf = saved_bf
					c.infer_types(mut ctx, bty, target, contravariant, depth + 1)
					return true
				}
				if bd.kind == .type_reference {
					c.sf = saved_sf
					c.bf = saved_bf
					if c.infer_from_base_types(mut ctx, bty, target, contravariant, depth + 1) {
						found = true
						break
					}
					c.sf = sf
					c.bf = c.env.bound_file(d.file_id)
				}
			}
			if found {
				break
			}
		}
		c.sf = saved_sf
		c.bf = saved_bf
		if found {
			return true
		}
	}
	return false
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
	c.infer_depth++
	defer {
		c.infer_depth--
	}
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
		mut inferred := if c.infer_depth >= 8 {
			cands[0]
		} else {
			c.get_best_common_type(cands)
		}
		if c.infer_depth < 8 && info.has_constraint && info.constraint != mem.nil_type_id {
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
	if (cf & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_index | tf_conditional | tf_indexed_access | tf_type_parameter | tf_substitution | tf_template_literal | tf_string_mapping)) != 0 {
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
	// Deduplicate candidate types first so repeated element types in large arrays are O(1)
	uniq := if types.len <= 8 {
		types
	} else {
		mut seen_u := mem.new_flat_map_u64[u8](types.len * 2)
		mut dedup := []mem.TypeId{cap: types.len}
		for t in types {
			if !seen_u.contains(u64(t)) {
				seen_u.set(u64(t), 1)
				dedup << t
			}
		}
		seen_u.free()
		dedup
	}
	if uniq.len == 1 {
		return uniq[0]
	}
	// Check if there is a single supertype among candidates
	mut best := uniq[0]
	mut all_subtype_of_best := true
	for i in 1 .. uniq.len {
		cand := uniq[i]
		if cand == best {
			continue
		}
		if !c.is_type_subtype_of(cand, best) {
			if c.is_type_subtype_of(best, cand) {
				best = cand
			} else {
				all_subtype_of_best = false
				break
			}
		}
	}
	if all_subtype_of_best {
		// Verify all elements before best are also subtypes of best
		mut valid := true
		for t in uniq {
			if t != best && !c.is_type_subtype_of(t, best) {
				valid = false
				break
			}
		}
		if valid {
			return best
		}
	}
	return c.get_union_type(uniq)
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
	return c.resolve_call_ex(expr, callee_type, is_new, type_args, args, mem.nil_type_id)
}

pub fn (mut c Checker) resolve_call_ex(expr mem.NodeId, callee_type mem.TypeId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, synthetic_arg0 mem.TypeId) (mem.SignatureId, mem.TypeId) {
	if callee_type == mem.nil_type_id || (c.store.flags(callee_type) & tf_any) != 0 {
		for arg in args {
			if arg != mem.nil_node_id {
				c.check_expression(arg)
			}
		}
		return mem.nil_signature_id, c.store.any_type
	}
	if (c.store.flags(callee_type) & tf_never) != 0 {
		for arg in args {
			if arg != mem.nil_node_id {
				c.check_expression(arg)
			}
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
			if arg != mem.nil_node_id {
				c.check_expression(arg)
			}
		}
		if c.can_emit_diag() {
			if is_new {
				c.error_at_node(expr, 2351, c.type_to_string(callee_type))
			} else {
				c.error_at_node(expr, 2349, c.type_to_string(callee_type))
			}
		}
		return mem.nil_signature_id, c.store.error_type
	}

	init_pre := if synthetic_arg0 != mem.nil_type_id && args.len > 0 {
		mut pa := []mem.TypeId{len: args.len}
		pa[0] = synthetic_arg0
		pa
	} else {
		[]mem.TypeId{}
	}

	// Single signature fast path
	is_super := c.sf.kind(binder.skip_parentheses(c.sf, c.sf.tree.expression_of(expr))) == .super_keyword
	if sigs.len == 1 {
		if is_new && !is_super && (c.store.get_sig(sigs[0]).flags & sig_abstract) != 0 {
			c.error_at_node(expr, 2511)
		}
		if args.len > 0 && c.store.get_sig(sigs[0]).type_params_len > 0
			&& args.any(c.is_context_sensitive_for_call_cache(it) || c.sf.kind(it) == .call_expression) {
			mut call_cache := CallArgCache{
				args: args
			}
			prev_cc := c.active_call_cache
			c.active_call_cache = unsafe { &call_cache }
			res_sig, ret_ty, ok := c.try_resolve_signature(expr, sigs[0], type_args, args,
				init_pre, true)
			c.active_call_cache = prev_cc
			if ok {
				c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
			}
			return res_sig, ret_ty
		}
		res_sig, ret_ty, ok := c.try_resolve_signature(expr, sigs[0], type_args, args,
			init_pre, true)
		if ok {
			c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
		}
		return res_sig, ret_ty
	}

	// Pre-check non-context-sensitive arguments ONCE across all overload candidates
	// so nested overloaded calls (e.g. Effect `pipe`/`dual`) remain O(N) instead of O(M^D).
	mut has_const_tp := false
	mut cand_count := 0
	mut only_sig := mem.nil_signature_id
	eff_arg_count_pre := c.count_expanded_args(args)
	for sid in sigs {
		sd := c.store.get_sig(sid)
		has_rest_sd := (sd.flags & sig_has_rest_parameter) != 0
		if eff_arg_count_pre >= int(sd.min_arg_count)
			&& (has_rest_sd || eff_arg_count_pre <= int(sd.params_len)) {
			cand_count++
			only_sig = sid
		}
		if !has_const_tp {
			for ti in 0 .. sd.type_params_len {
				tp := c.store.type_list_at(sd.type_params_start + ti)
				if (c.store.get(tp).extra_u8 & 2) != 0 {
					has_const_tp = true
					break
				}
			}
		}
	}
	if cand_count == 1 && only_sig != mem.nil_signature_id {
		if is_new && !is_super && (c.store.get_sig(only_sig).flags & sig_abstract) != 0 {
			c.error_at_node(expr, 2511)
		}
		if args.len > 0 && c.store.get_sig(only_sig).type_params_len > 0
			&& args.any(c.is_context_sensitive_for_call_cache(it) || c.sf.kind(it) == .call_expression) {
			mut call_cache1 := CallArgCache{
				args: args
			}
			prev_cc1 := c.active_call_cache
			c.active_call_cache = unsafe { &call_cache1 }
			res_sig, ret_ty, ok := c.try_resolve_signature(expr, only_sig, type_args,
				args, init_pre, true)
			c.active_call_cache = prev_cc1
			if ok {
				c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
			}
			return res_sig, ret_ty
		}
		res_sig, ret_ty, ok := c.try_resolve_signature(expr, only_sig, type_args, args,
			init_pre, true)
		if ok {
			c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
		}
		return res_sig, ret_ty
	}
	mut pre_arg_types := []mem.TypeId{len: args.len}
	if synthetic_arg0 != mem.nil_type_id && args.len > 0 {
		pre_arg_types[0] = synthetic_arg0
	}
	if !has_const_tp {
		for i, arg in args {
			if arg == mem.nil_node_id {
				continue
			}
			mut skip_pre := c.is_context_sensitive_for_call_cache(arg)
				|| (sigs.len <= 12
				&& c.sf.kind(arg) in [.object_literal_expression, .array_literal_expression])
			if !skip_pre && c.sf.kind(arg) == .call_expression {
				for sid in sigs {
					sd := c.store.get_sig(sid)
					has_r := (sd.flags & sig_has_rest_parameter) != 0
					if i < int(sd.params_len) || has_r {
						pi := if i < int(sd.params_len) { i } else { int(sd.params_len) - 1 }
						if pi >= 0
							&& c.is_callable_param_type(c.store.sig_param_at(sd.params_start + u32(pi)).param_type) {
							skip_pre = true
							break
						}
					}
				}
			}
			if !skip_pre {
				pre_arg_types[i] = c.check_expression(arg)
			}
		}
	}

	mut call_cache := CallArgCache{
		args: args
		can_rollback: cand_count > 1
	}
	prev_cc := c.active_call_cache
	c.active_call_cache = unsafe { &call_cache }
	prev_sup := c.suppress_errors
	prev_sup_hit := c.suppressed_diag_hit
	c.suppress_errors = true
	// Overload resolution: try candidates silently until one succeeds!
	for sig_id in sigs {
		sd0 := c.store.get_sig(sig_id)
		has_rest0 := (sd0.flags & sig_has_rest_parameter) != 0
		if eff_arg_count_pre < int(sd0.min_arg_count)
			|| (!has_rest0 && eff_arg_count_pre > int(sd0.params_len)) {
			continue
		}
		diag_mark := c.file_diagnostics.len
		c.suppressed_diag_hit = false
		res_sig, ret_ty, ok := c.try_resolve_signature(expr, sig_id, type_args, args,
			pre_arg_types, false)
		if ok {
			had_sup := c.suppressed_diag_hit
			c.suppress_errors = prev_sup
			c.suppressed_diag_hit = prev_sup_hit || had_sup
			if had_sup && !prev_sup {
				call_cache.can_rollback = false
				for mut e in call_cache.entries {
					if e.suppressed_hit {
						e.node = mem.nil_node_id
					} else {
						e.diags.clear()
					}
				}
				res_sig2, ret_ty2, _ := c.try_resolve_signature(expr, sig_id, type_args,
					args, pre_arg_types, true)
				c.active_call_cache = prev_cc
				c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig2)
				if is_new && !is_super && (c.store.get_sig(sig_id).flags & sig_abstract) != 0 {
					c.error_at_node(expr, 2511)
				}
				return res_sig2, ret_ty2
			}
			c.active_call_cache = prev_cc
			c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
			if is_new && !is_super && (c.store.get_sig(sig_id).flags & sig_abstract) != 0 {
				c.error_at_node(expr, 2511)
			}
			return res_sig, ret_ty
		}
		if c.file_diagnostics.len > diag_mark {
			c.file_diagnostics.trim(diag_mark)
			call_cache.trim_gen++
		}
	}
	c.suppress_errors = prev_sup
	c.suppressed_diag_hit = prev_sup_hit
	call_cache.can_rollback = false
	call_cache.entries.clear()

	// None matched: check remaining un-checked arguments and report overload mismatch with elaboration
	for i, arg in args {
		if arg != mem.nil_node_id && pre_arg_types[i] == mem.nil_type_id {
			c.check_expression(arg)
		}
	}
	err_node := if args.len > 0 && args[0] != mem.nil_node_id { args[0] } else { expr }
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
	c.active_call_cache = prev_cc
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

	type_params := if sig.type_params_len > 0 {
		c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
	} else {
		[]mem.TypeId{}
	}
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
						if report_errors && c.can_emit_diag() {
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
			if sig.this_param_type != mem.nil_type_id {
				callee_expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(call_expr))
				if c.sf.kind(callee_expr) == .property_access_expression
					|| c.sf.kind(callee_expr) == .element_access_expression {
					recv_ty := c.check_expression(c.sf.tree.expression_of(callee_expr))
					c.infer_types(mut ctx, recv_ty, sig.this_param_type, false, 0)
				}
			}
			ctx_ret := c.get_contextual_type_for_node(call_expr)
			mut ret_ctx := InferenceContext{}
			mut has_ret_ctx := false
			mut ret_mapper := nil_mapper_id
			if ctx_ret != mem.nil_type_id && sig.resolved_ret_type != mem.nil_type_id {
				mut has_call_arg_with_tp := false
				for i, arg in args {
					if c.sf.kind(binder.skip_parentheses(c.sf, arg)) == .call_expression {
						p_ty := c.get_param_type_for_sig_arg(sig, i, has_rest)
						if p_ty != mem.nil_type_id && c.ctx_has_type_param(mut ctx, p_ty) {
							has_call_arg_with_tp = true
							break
						}
					}
				}
				if has_call_arg_with_tp {
					ret_ctx = c.create_inference_context(type_params)
					c.infer_types(mut ret_ctx, ctx_ret, sig.resolved_ret_type, false, 0)
					has_ret_ctx = true
					mut r_tps := []mem.TypeId{}
					mut r_args := []mem.TypeId{}
					ret_inferred := c.get_inferred_types(mut ret_ctx)
					for idx in 0 .. ret_ctx.inferences.len {
						if ret_ctx.inferences[idx].candidates.len > 0
							|| ret_ctx.inferences[idx].contra_candidates.len > 0 {
							r_tps << type_params[idx]
							r_args << ret_inferred[idx]
						}
					}
					if r_tps.len > 0 {
						ret_mapper = c.store.create_type_mapper(r_tps, r_args)
					}
				}
			}
			pass1_args = []mem.TypeId{len: args.len}
			// Pass 1: infer from non-context-sensitive arguments
			mut deferred_generic := []bool{len: args.len}
			for i, arg in args {
				p_ty := c.get_param_type_for_sig_arg(sig, i, has_rest)
				if p_ty == mem.nil_type_id {
					continue
				}
				if arg == mem.nil_node_id {
					if pre_arg_types.len == args.len && pre_arg_types[i] != mem.nil_type_id {
						pass1_args[i] = pre_arg_types[i]
						c.infer_types(mut ctx, pre_arg_types[i], p_ty, false, 0)
					}
					continue
				}
				if c.is_context_sensitive_expr(arg)
					|| (c.sf.kind(arg) == .call_expression
					&& c.is_callable_param_type(p_ty)) {
					continue
				}
				use_const := c.param_uses_const_type_param(p_ty, type_params)
				arg_ty := if !use_const && pre_arg_types.len == args.len
					&& pre_arg_types[i] != mem.nil_type_id {
					pre_arg_types[i]
				} else if use_const {
					c.check_const_assertion_expr_ctx(arg, p_ty)
				} else if c.sf.kind(binder.skip_parentheses(c.sf, arg)) == .array_literal_expression
					&& c.param_prefers_literal_inference(p_ty, type_params) {
					c.check_array_literal_ex(binder.skip_parentheses(c.sf, arg), mem.nil_type_id, true)
				} else if c.sf.kind(binder.skip_parentheses(c.sf, arg)) == .object_literal_expression
					&& c.object_param_prefers_literal_inference(p_ty, type_params) {
					c.check_object_literal(binder.skip_parentheses(c.sf, arg), p_ty)
				} else {
					mut ctx_p1 := if !c.ctx_has_type_param(mut ctx, p_ty) { p_ty } else { mem.nil_type_id }
					if ctx_p1 == mem.nil_type_id && ret_mapper != nil_mapper_id
						&& c.sf.kind(binder.skip_parentheses(c.sf, arg)) == .call_expression {
						cand_p1 := c.instantiate_type(p_ty, ret_mapper)
						if !c.ctx_has_type_param(mut ctx, cand_p1) {
							ctx_p1 = cand_p1
						}
					}
					c.check_expression_for_call(arg, ctx_p1, report_errors)
				}
				if c.sf.kind(binder.skip_parentheses(c.sf, arg)) == .object_literal_expression
					&& c.object_param_prefers_literal_inference(p_ty, type_params) {
					// Leave pass1_args[i] nil so Pass 2 re-checks against instantiated parameter type
				} else {
					pass1_args[i] = arg_ty
				}
				if c.is_callable_param_type(p_ty) && c.ctx_has_type_param(mut ctx, p_ty)
					&& c.has_generic_call_signature(arg_ty) {
					deferred_generic[i] = true
					continue
				}
				c.infer_types(mut ctx, arg_ty, p_ty, false, 0)
			}
			// Compute contextual return-type inferences as non-mutating fallback for Pass 2 context;
			// only commit into ctx.inferences after Pass 2 for type params with no arg candidates.
			if ctx_ret != mem.nil_type_id && sig.resolved_ret_type != mem.nil_type_id && !has_ret_ctx {
				mut missing_cands := false
				for info in ctx.inferences {
					if info.candidates.len == 0 && info.contra_candidates.len == 0 {
						missing_cands = true
						break
					}
				}
				if missing_cands {
					ret_ctx = c.create_inference_context(type_params)
					c.infer_types(mut ret_ctx, ctx_ret, sig.resolved_ret_type, false, 0)
					has_ret_ctx = true
				}
			}
			inferred_pass1 := if has_ret_ctx {
				mut tmp_inferred := []mem.TypeId{cap: ctx.inferences.len}
				for idx in 0 .. ctx.inferences.len {
					if ctx.inferences[idx].candidates.len == 0
						&& ctx.inferences[idx].contra_candidates.len == 0
						&& (ret_ctx.inferences[idx].candidates.len > 0
						|| ret_ctx.inferences[idx].contra_candidates.len > 0) {
						tmp_inferred << c.get_inferred_type_at(mut ret_ctx, idx)
					} else {
						tmp_inferred << c.get_inferred_type_at(mut ctx, idx)
					}
				}
				tmp_inferred
			} else {
				c.get_inferred_types(mut ctx)
			}
			mut mapper1 := c.store.create_type_mapper(type_params, inferred_pass1)

			// Pass 2: contextually type context-sensitive args (callbacks/lambdas) & re-infer return/body
			mut had_ctx_sensitive := false
			pass2_args = []mem.TypeId{len: args.len}
			pass2_ptys = []mem.TypeId{len: args.len}
			for i, arg in args {
				p_ty := c.get_param_type_for_sig_arg(sig, i, has_rest)
				if p_ty == mem.nil_type_id {
					continue
				}
				is_def_gen := deferred_generic[i]
				if !is_def_gen && !c.is_context_sensitive_expr(arg)
					&& !(c.sf.kind(arg) == .call_expression && c.is_callable_param_type(p_ty)) {
					continue
				}
				had_ctx_sensitive = true
				ctx_p_ty := c.instantiate_type(p_ty, mapper1)
				arg_ty := if is_def_gen {
					c.instantiate_generic_arg_to_contextual_sig(pass1_args[i], ctx_p_ty)
				} else {
					raw_arg_ty := c.check_expression_with_contextual_type(arg, ctx_p_ty)
					if c.sf.kind(arg) == .call_expression && c.is_callable_param_type(ctx_p_ty)
						&& c.has_generic_call_signature(raw_arg_ty) {
						c.instantiate_generic_arg_to_contextual_sig(raw_arg_ty, ctx_p_ty)
					} else {
						raw_arg_ty
					}
				}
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
						jp := c.get_param_type_for_sig_arg(sig, j, has_rest)
						if deferred_generic[j] || c.is_context_sensitive_expr(args[j])
							|| (c.sf.kind(args[j]) == .call_expression && jp != mem.nil_type_id
							&& c.is_callable_param_type(jp)) {
							has_more_ctx = true
							break
						}
					}
					if has_more_ctx {
						mut step_inf := []mem.TypeId{cap: ctx.inferences.len}
						for idx in 0 .. ctx.inferences.len {
							if has_ret_ctx && ctx.inferences[idx].candidates.len == 0
								&& ctx.inferences[idx].contra_candidates.len == 0
								&& (ret_ctx.inferences[idx].candidates.len > 0
								|| ret_ctx.inferences[idx].contra_candidates.len > 0) {
								step_inf << c.get_inferred_type_at(mut ret_ctx, idx)
							} else {
								step_inf << c.get_inferred_type_at(mut ctx, idx)
							}
						}
						mapper1 = c.store.create_type_mapper(type_params, step_inf)
					}
				}
			}
			if has_ret_ctx {
				for idx in 0 .. ctx.inferences.len {
					if ctx.inferences[idx].candidates.len == 0
						&& ctx.inferences[idx].contra_candidates.len == 0 {
						ctx.inferences[idx].candidates = ret_ctx.inferences[idx].candidates.clone()
						ctx.inferences[idx].contra_candidates = ret_ctx.inferences[idx].contra_candidates.clone()
					}
				}
				ret_ctx.free()
			}
			inferred := if had_ctx_sensitive {
				c.get_inferred_types(mut ctx)
			} else if has_ret_ctx {
				inferred_pass1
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
						if report_errors && c.can_emit_diag() {
							err_node := if args.len > 0 && args[0] != mem.nil_node_id { args[0] } else { call_expr }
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
	if eff_sig.this_param_type != mem.nil_type_id
		&& (c.store.flags(eff_sig.this_param_type) & tf_void) == 0 {
		callee := c.sf.tree.expression_of(call_expr)
		if c.sf.kind(callee) == .property_access_expression {
			recv := c.sf.tree.expression_of(callee)
			recv_ty := c.check_expression(recv)
			if !c.is_type_assignable_to(recv_ty, eff_sig.this_param_type) {
				if report_errors && c.can_emit_diag() {
					c.error_at_node(call_expr, 2684, c.type_to_string(recv_ty),
						c.type_to_string(eff_sig.this_param_type))
				}
				return inst_sig_id, eff_sig.resolved_ret_type, false
			}
		}
	}

	// Check arguments against instantiated parameter types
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
		p_ty := c.get_param_type_for_sig_arg(eff_sig, i, has_rest)
		if p_ty == mem.nil_type_id {
			continue
		}
		arg_ty := if pre_arg_types.len == args.len && pre_arg_types[i] != mem.nil_type_id {
			pre_arg_types[i]
		} else if pass1_args.len == args.len && pass1_args[i] != mem.nil_type_id
			&& !c.is_context_sensitive_for_call_cache(arg) {
			pass1_args[i]
		} else if pass2_args.len == args.len && pass2_args[i] != mem.nil_type_id
			&& (pass2_ptys[i] == p_ty
			|| ((c.sf.kind(arg) == .call_expression
			|| c.sf.kind(arg) in [.arrow_function, .function_expression])
			&& (((c.store.flags(pass2_ptys[i]) & (tf_unknown | tf_any)) != 0)
			|| c.same_callable_param_types(pass2_ptys[i], p_ty))
			&& c.is_type_assignable_to(pass2_args[i], p_ty))) {
			pass2_args[i]
		} else {
			c.check_expression_with_contextual_type(arg, p_ty)
		}
		if report_errors {
			err_arg := if arg != mem.nil_node_id { arg } else { call_expr }
			if !c.check_type_assignable_to_with_code(arg_ty, p_ty, err_arg, 2345) {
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

fn (mut c Checker) object_param_prefers_literal_inference(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	if p_ty == mem.nil_type_id || (c.store.flags(p_ty) & tf_structured_type) == 0 {
		return false
	}
	rm := c.resolve_structured_type_members(p_ty)
	for i in 0 .. rm.props_len {
		p := c.store.prop_at(rm.props_start + i)
		if c.param_prefers_literal_inference(p.prop_type, type_params) {
			return true
		}
	}
	return false
}

fn (mut c Checker) param_prefers_literal_inference(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	if c.store.kind(p_ty) != .type_parameter {
		return false
	}
	for tp in type_params {
		if tp == p_ty {
			con := c.get_constraint_of_type_parameter(tp)
			if con != mem.nil_type_id {
				return c.constraint_prefers_literal_inference(con, 0)
			}
			return false
		}
	}
	return false
}

fn (mut c Checker) constraint_prefers_literal_inference(con mem.TypeId, depth int) bool {
	if depth > 4 || con == mem.nil_type_id {
		return false
	}
	f := c.store.flags(con)
	if (f & (tf_string | tf_number | tf_boolean | tf_big_int | tf_es_symbol | tf_string_literal | tf_number_literal | tf_boolean_literal | tf_index)) != 0 {
		return true
	}
	if (f & tf_union) != 0 {
		for m in c.get_union_members(con) {
			if c.constraint_prefers_literal_inference(m, depth + 1) {
				return true
			}
		}
		return false
	}
	d := c.store.get(con)
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.constraint_prefers_literal_inference(c.store.tuple_elem_at(d.scalar4 + i).element_type,
				depth + 1) {
				return true
			}
		}
	}
	if c.is_array_type(con) {
		return c.constraint_prefers_literal_inference(c.get_element_type_of_array_type(con),
			depth + 1)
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

fn (mut c Checker) get_param_type_for_sig_arg(sig &SignatureData, idx int, has_rest bool) mem.TypeId {
	plen := int(sig.params_len)
	if idx < plen {
		p := c.store.sig_param_at(sig.params_start + u32(idx))
		if p.is_rest {
			return c.get_element_type_of_array_type(p.param_type)
		}
		mut ty := p.param_type
		if p.is_optional && c.strict_null_checks() {
			ty = c.get_optional_type(ty, true)
		}
		return ty
	}
	if has_rest && plen > 0 {
		last := c.store.sig_param_at(sig.params_start + u32(plen - 1))
		return c.get_element_type_of_array_type(last.param_type)
	}
	return mem.nil_type_id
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

fn (mut c Checker) has_generic_call_signature(ty mem.TypeId) bool {
	if ty == mem.nil_type_id || (c.store.flags(ty) & tf_object) == 0 {
		return false
	}
	for sid in c.get_call_signatures_of_type(ty) {
		if c.store.get_sig(sid).type_params_len > 0 {
			return true
		}
	}
	return false
}

fn (mut c Checker) instantiate_generic_arg_to_contextual_sig(arg_ty mem.TypeId, ctx_fn_ty mem.TypeId) mem.TypeId {
	if arg_ty == mem.nil_type_id || ctx_fn_ty == mem.nil_type_id {
		return arg_ty
	}
	arg_sigs := c.get_call_signatures_of_type(arg_ty)
	ctx_sigs := c.get_call_signatures_of_type(ctx_fn_ty)
	if arg_sigs.len == 0 || ctx_sigs.len == 0 {
		return arg_ty
	}
	csig := c.store.get_sig(ctx_sigs[0])
	// Find matching generic signature and infer its type params from ctx_fn_ty's parameter types
	for asig_id in arg_sigs {
		asig := c.store.get_sig(asig_id)
		if asig.type_params_len == 0 {
			continue
		}
		if csig.params_len == 0 || asig.params_len == 0 {
			continue
		}
		tps := c.store.type_list_slice(asig.type_params_start, asig.type_params_len)
		mut ictx := c.create_inference_context(tps)
		min_p := if asig.params_len < csig.params_len { asig.params_len } else { csig.params_len }
		for pi in 0 .. min_p {
			gp := c.store.sig_param_at(asig.params_start + pi)
			cp := c.store.sig_param_at(csig.params_start + pi)
			if cp.param_type != mem.nil_type_id && (c.store.flags(cp.param_type) & (tf_unknown | tf_any)) == 0 {
				c.infer_types(mut ictx, cp.param_type, gp.param_type, false, 0)
			}
		}
		mut has_any_cand := false
		for info in ictx.inferences {
			if info.candidates.len > 0 || info.contra_candidates.len > 0 {
				has_any_cand = true
				break
			}
		}
		if !has_any_cand {
			ictx.free()
			continue
		}
		if csig.resolved_ret_type != mem.nil_type_id
			&& (c.store.flags(csig.resolved_ret_type) & (tf_unknown | tf_any)) == 0 {
			mut missing := false
			for info in ictx.inferences {
				if info.candidates.len == 0 && info.contra_candidates.len == 0 {
					missing = true
					break
				}
			}
			if missing {
				mut rctx := c.create_inference_context(tps)
				c.infer_types(mut rctx, csig.resolved_ret_type, asig.resolved_ret_type,
					false, 0)
				for idx in 0 .. ictx.inferences.len {
					if ictx.inferences[idx].candidates.len == 0
						&& ictx.inferences[idx].contra_candidates.len == 0 {
						ictx.inferences[idx].candidates = rctx.inferences[idx].candidates.clone()
						ictx.inferences[idx].contra_candidates = rctx.inferences[idx].contra_candidates.clone()
					}
				}
				rctx.free()
			}
		}
		inferred := c.get_inferred_types(mut ictx)
		ictx.free()
		imapper := c.store.create_type_mapper(tps, inferred)
		inst_sig := c.instantiate_signature(asig_id, imapper)
		return c.create_function_type_from_sig(inst_sig)
	}
	return arg_ty
}

fn (mut c Checker) is_callable_param_type(ty mem.TypeId) bool {
	if ty == mem.nil_type_id || (c.store.flags(ty) & (tf_object | tf_intersection | tf_union)) == 0 {
		return false
	}
	if rm := c.store.get_members(ty) {
		return rm.call_sigs_len > 0
	}
	return c.get_call_signatures_of_type(ty).len > 0
}

fn (mut c Checker) same_callable_param_types(a mem.TypeId, b mem.TypeId) bool {
	if a == mem.nil_type_id || b == mem.nil_type_id {
		return false
	}
	if a == b {
		return true
	}
	sa := c.get_call_signatures_of_type(a)
	sb := c.get_call_signatures_of_type(b)
	if sa.len == 0 || sb.len == 0 {
		return false
	}
	s0 := c.store.get_sig(sa[0])
	s1 := c.store.get_sig(sb[0])
	if s0.params_len != s1.params_len {
		return false
	}
	for i in 0 .. int(s0.params_len) {
		if c.store.sig_param_at(s0.params_start + u32(i)).param_type != c.store.sig_param_at(s1.params_start + u32(i)).param_type {
			return false
		}
	}
	return true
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
		p_list := c.sf.tree.parameters_of(node)
		p_len := c.sf.tree.list_len(p_list)
		for i in 0 .. p_len {
			p := c.sf.tree.list_at(p_list, i)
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
		prop_list := c.sf.tree.properties_of(node)
		prop_len := c.sf.tree.list_len(prop_list)
		for i in 0 .. prop_len {
			p := c.sf.tree.list_at(prop_list, i)
			pk := c.sf.kind(p)
			if pk == .property_assignment {
				if c.is_context_sensitive_expr_depth(c.sf.tree.initializer_of(p), depth + 1) {
					return true
				}
			} else if pk == .spread_assignment {
				if c.is_context_sensitive_expr_depth(c.sf.tree.expression_of(p), depth + 1) {
					return true
				}
			} else if pk == .method_declaration {
				mp_list := c.sf.tree.parameters_of(p)
				mp_len := c.sf.tree.list_len(mp_list)
				for mi in 0 .. mp_len {
					mp := c.sf.tree.list_at(mp_list, mi)
					if c.sf.tree.type_of(mp) == mem.nil_node_id {
						return true
					}
				}
				if c.sf.tree.type_of(p) == mem.nil_node_id {
					return true
				}
			}
		}
		return false
	}
	if k == .array_literal_expression {
		el_list := c.sf.tree.elements_of(node)
		el_len := c.sf.tree.list_len(el_list)
		for i in 0 .. el_len {
			if c.is_context_sensitive_expr_depth(c.sf.tree.list_at(el_list, i), depth + 1) {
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
		if c.sf.tree.list_len(cv.type_arguments) == 0 {
			arg_len := c.sf.tree.list_len(cv.arguments)
			for i in 0 .. arg_len {
				if c.is_context_sensitive_expr_depth(c.sf.tree.list_at(cv.arguments, i),
					depth + 1) {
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
	if k == .arrow_function || k == .function_expression || k == .spread_element {
		return true
	}
	if k == .object_literal_expression || k == .array_literal_expression
		|| k == .conditional_expression || k == .call_expression {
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
		.object_literal_expression {
			if c.sf.kind(node) == .method_declaration {
				obj_ctx := c.get_contextual_type_for_node(parent)
				if obj_ctx != mem.nil_type_id {
					pname := c.sf.tree.name_of(node)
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
	return c.get_type_of_property_of_contextual_type_atom(ctx_ty, atom)
}

fn (mut c Checker) get_type_of_property_of_contextual_type_atom(ctx_ty_in mem.TypeId, atom mem.AtomId) mem.TypeId {
	ctx_ty := c.unwrap_noinfer_type(ctx_ty_in)
	d := c.store.get(ctx_ty)
	if (d.flags & tf_union) != 0 {
		mut parts := []mem.TypeId{}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			pt := c.get_type_of_property_of_contextual_type_atom(m, atom)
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

fn (mut c Checker) get_contextual_element_type(arr_ctx_in mem.TypeId, idx int) mem.TypeId {
	arr_ctx := c.unwrap_noinfer_type(arr_ctx_in)
	d := c.store.get(arr_ctx)
	if (d.flags & tf_union) != 0 {
		mut parts := []mem.TypeId{}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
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
