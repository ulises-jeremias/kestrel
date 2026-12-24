module checker

import ast
import binder
import emit
import mem
import module as tsmod
import scanner

// ============================================================================
// CheckerEmitResolver (implements emit.EmitResolver)
// ============================================================================

pub struct CheckerEmitResolver {
pub mut:
	checker &Checker = unsafe { nil }
	file_id mem.FileId
}

pub fn new_checker_emit_resolver(c &Checker, fid mem.FileId) &CheckerEmitResolver {
	return &CheckerEmitResolver{
		checker: unsafe { c }
		file_id: fid
	}
}

fn (r &CheckerEmitResolver) source_file() &ast.SourceFileData {
	return r.checker.env.source_file(r.file_id)
}

pub fn (r &CheckerEmitResolver) is_referenced_alias_declaration(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return true
	}
	if !r.is_value_alias_declaration(node) {
		return false
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	sym_id := c.get_resolved_symbol(node)
	mut res := true
	if sym_id != nil_global_symbol_id {
		resolved := c.resolve_alias(sym_id)
		if resolved != nil_global_symbol_id {
			flags := c.env.get_symbol(resolved).flags
			if (flags & binder.sym_value) == 0 && (flags & binder.sym_type) != 0 {
				res = false
			}
		}
	}
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return res
}

pub fn (r &CheckerEmitResolver) is_value_alias_declaration(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return true
	}
	k := sf.kind(node)
	if k == .import_specifier || k == .export_specifier || k == .import_equals_declaration {
		if sf.tree.has_bit(node, ast.nb_is_type_only) {
			return false
		}
	}
	if k == .import_clause {
		pm := unsafe { ast.SyntaxKind(u16(sf.tree.get_field_row(node, &ast.slot_phase_modifier))) }
		if pm == .type_keyword {
			return false
		}
	}
	return true
}

pub fn (r &CheckerEmitResolver) is_top_level_value_import_equals_with_entity_name(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || sf.kind(node) != .import_equals_declaration {
		return false
	}
	if sf.tree.has_bit(node, ast.nb_is_type_only) {
		return false
	}
	mref := sf.tree.get_node_field_row(node, &ast.slot_module_reference)
	mk := sf.kind(mref)
	return mk == .identifier || mk == .qualified_name
}

pub fn (r &CheckerEmitResolver) get_referenced_export_container(node mem.NodeId, _prefix_locals bool) string {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return ''
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	sym_id := c.get_resolved_symbol(node)
	mut out := ''
	if sym_id != nil_global_symbol_id {
		sym := c.env.get_symbol(sym_id)
		if sym.parent != nil_global_symbol_id {
			psym := c.env.get_symbol(sym.parent)
			if (psym.flags & (binder.sym_namespace | binder.sym_enum)) != 0 {
				out = psym.name
			}
		}
	}
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return out
}

pub fn (r &CheckerEmitResolver) get_referenced_import_declaration(node mem.NodeId) mem.NodeId {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return mem.nil_node_id
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	sym_id := c.get_resolved_symbol(node)
	mut out := mem.nil_node_id
	if sym_id != nil_global_symbol_id {
		sym := c.env.get_symbol(sym_id)
		if (sym.flags & binder.sym_alias) != 0 && sym.declarations.len > 0 {
			out = sym.declarations[0].node
		}
	}
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return out
}

pub fn (r &CheckerEmitResolver) get_external_module_file_name(node mem.NodeId) string {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return ''
	}
	mod_spec := sf.tree.get_node_field_row(node, &ast.slot_module_specifier)
	if mod_spec == mem.nil_node_id {
		return ''
	}
	spec := sf.tree.literal_text(mod_spec)
	target_fid := r.checker.env.resolve_import_node(r.file_id, mod_spec, spec)
	if target_fid != mem.nil_file_id {
		tsf := r.checker.env.source_file(target_fid)
		if !isnil(tsf) {
			return tsf.file_name
		}
	}
	return ''
}

pub fn (r &CheckerEmitResolver) get_effective_declaration_flags(node mem.NodeId, flags ast.ModifierFlags) ast.ModifierFlags {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return flags
	}
	return sf.tree.modifier_flags_of(node) | flags
}

pub fn (r &CheckerEmitResolver) get_resolution_mode_override(_node mem.NodeId) tsmod.ResolutionMode {
	return .none_
}

pub fn (r &CheckerEmitResolver) get_type_reference_serialization_kind(name mem.NodeId, _serial_scope mem.NodeId) emit.TypeReferenceSerializationKind {
	sf := r.source_file()
	if isnil(sf) || name == mem.nil_node_id {
		return .unknown
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	ty := c.get_type_from_type_node(name)
	f := c.store.flags(ty)
	mut kind := emit.TypeReferenceSerializationKind.unknown
	if (f & (tf_void | tf_undefined | tf_null | tf_never)) != 0 {
		kind = .void_nullable_or_never
	} else if (f & tf_number_like) != 0 {
		kind = .number_like
	} else if (f & tf_big_int_like) != 0 {
		kind = .big_int_like
	} else if (f & tf_string_like) != 0 {
		kind = .string_like
	} else if (f & tf_boolean_like) != 0 {
		kind = .boolean_type
	} else if (f & tf_es_symbol_like) != 0 {
		kind = .es_symbol
	} else if c.is_array_type(ty) {
		kind = .array_like
	} else if c.get_construct_signatures_of_type(ty).len > 0 {
		kind = .type_with_construct_signature
	} else if c.get_call_signatures_of_type(ty).len > 0 {
		kind = .type_with_call_signature
	} else if (f & tf_object) != 0 {
		d := c.store.get(ty)
		if d.symbol != nil_global_symbol_id {
			sname := c.env.get_symbol(d.symbol).name
			if sname == 'Promise' || sname == 'PromiseLike' {
				kind = .promise
			} else {
				kind = .object_type
			}
		} else {
			kind = .object_type
		}
	}
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return kind
}

pub fn (r &CheckerEmitResolver) get_constant_value(node mem.NodeId) emit.ConstantValue {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return emit.ConstantValue{}
	}
	k := sf.kind(node)
	if k == .property_access_expression || k == .element_access_expression {
		mut c := unsafe { r.checker }
		prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
		ty := c.check_expression(node)
		d := c.store.get(ty)
		mut cv := emit.ConstantValue{}
		if (d.flags & tf_enum_literal) != 0 && d.type0 != mem.nil_type_id {
			base := c.store.get(d.type0)
			if (base.flags & tf_number_literal) != 0 {
				nv := base.f64_val()
				cv = emit.ConstantValue{
					kind:    .number_val
					num_val: nv
					raw:     scanner.js_number_to_string(nv)
				}
			} else if (base.flags & tf_string_literal) != 0 {
				txt := c.atom_text(mem.AtomId(base.scalar0))
				cv = emit.ConstantValue{
					kind:    .string_val
					str_val: txt
					raw:     txt
				}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
		if cv.kind != .none_ {
			return cv
		}
	}
	return r.get_enum_member_value(node)
}

pub fn (r &CheckerEmitResolver) get_enum_member_value(node mem.NodeId) emit.ConstantValue {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return emit.ConstantValue{}
	}
	init := sf.tree.initializer_of(node)
	if init != mem.nil_node_id {
		k := sf.kind(init)
		if k == .numeric_literal {
			txt := sf.tree.literal_text(init)
			return emit.ConstantValue{
				kind:    .number_val
				num_val: scanner.js_number_from_string(txt)
				raw:     txt
			}
		}
		if k == .string_literal || k == .no_substitution_template_literal {
			txt := sf.tree.literal_text(init)
			return emit.ConstantValue{
				kind:    .string_val
				str_val: txt
				raw:     txt
			}
		}
	}
	if sf.kind(node) == .enum_member {
		mut c := unsafe { r.checker }
		prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
		mut sym_id := c.get_resolved_symbol(node)
		if sym_id == nil_global_symbol_id {
			parent := sf.tree.parent(node)
			if parent != mem.nil_node_id {
				psym := c.get_resolved_symbol(parent)
				if psym != nil_global_symbol_id {
					m_name := sf.tree.text_of(sf.tree.name_of(node))
					if m_name != '' {
						sym_id = c.env.get_export(psym, c.intern_atom(m_name)) or {
							nil_global_symbol_id
						}
					}
				}
			}
		}
		mut cv := emit.ConstantValue{}
		if sym_id != nil_global_symbol_id {
			ty := c.get_declared_type_of_enum_member(sym_id)
			d := c.store.get(ty)
			if (d.flags & tf_enum_literal) != 0 && d.type0 != mem.nil_type_id {
				base := c.store.get(d.type0)
				if (base.flags & tf_number_literal) != 0 {
					nv := base.f64_val()
					cv = emit.ConstantValue{
						kind:    .number_val
						num_val: nv
						raw:     scanner.js_number_to_string(nv)
					}
				} else if (base.flags & tf_string_literal) != 0 {
					txt := c.atom_text(mem.AtomId(base.scalar0))
					cv = emit.ConstantValue{
						kind:    .string_val
						str_val: txt
						raw:     txt
					}
				}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
		return cv
	}
	return emit.ConstantValue{}
}

pub fn (r &CheckerEmitResolver) get_jsx_factory_entity(_location mem.NodeId) string {
	opts := r.checker.env.options
	if opts.jsx_factory != '' {
		return opts.jsx_factory
	}
	if opts.react_namespace != '' {
		return '${opts.react_namespace}.createElement'
	}
	return 'React.createElement'
}

pub fn (r &CheckerEmitResolver) get_jsx_fragment_factory_entity(_location mem.NodeId) string {
	opts := r.checker.env.options
	if opts.jsx_fragment_factory != '' {
		return opts.jsx_fragment_factory
	}
	if opts.react_namespace != '' {
		return '${opts.react_namespace}.Fragment'
	}
	return 'React.Fragment'
}

pub fn (r &CheckerEmitResolver) is_symbol_accessible(symbol mem.SymbolId, _enclosing_decl mem.NodeId, _meaning u32, _compute_aliases bool) emit.SymbolAccessibilityResult {
	if symbol == mem.nil_symbol_id {
		return emit.SymbolAccessibilityResult{
			accessibility: .not_resolved
		}
	}
	return emit.SymbolAccessibilityResult{
		accessibility: .accessible
	}
}

pub fn (r &CheckerEmitResolver) is_entity_name_visible(entity_name mem.NodeId, _enclosing_decl mem.NodeId) emit.SymbolAccessibilityResult {
	if entity_name == mem.nil_node_id {
		return emit.SymbolAccessibilityResult{
			accessibility: .not_resolved
		}
	}
	return emit.SymbolAccessibilityResult{
		accessibility: .accessible
	}
}

pub fn (r &CheckerEmitResolver) is_declaration_visible(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return true
	}
	return binder.has_syntactic_modifier(sf, node, ast.mf_export)
}

pub fn (r &CheckerEmitResolver) is_implementation_of_overload(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return false
	}
	k := sf.kind(node)
	if k != .function_declaration && k != .method_declaration && k != .constructor {
		return false
	}
	if sf.tree.body_of(node) == mem.nil_node_id {
		return false
	}
	bf := r.checker.env.bound_file(r.file_id)
	if isnil(bf) {
		return false
	}
	lsym := bf.symbol_of(node)
	if lsym == mem.nil_symbol_id {
		return false
	}
	decls := bf.symbols.get(lsym).declarations
	mut overload_count := 0
	for d in decls {
		if sf.tree.body_of(d) == mem.nil_node_id {
			overload_count++
		}
	}
	return overload_count > 0
}

pub fn (r &CheckerEmitResolver) is_expando_function_declaration(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return false
	}
	bf := r.checker.env.bound_file(r.file_id)
	if isnil(bf) {
		return false
	}
	return bf.has_expando_assignments && sf.kind(node) == .function_declaration
}

pub fn (r &CheckerEmitResolver) is_literal_const_declaration(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return false
	}
	init := sf.tree.initializer_of(node)
	if init == mem.nil_node_id {
		return false
	}
	k := sf.kind(init)
	return k == .string_literal || k == .numeric_literal || k == .big_int_literal
		|| k == .true_keyword || k == .false_keyword || k == .no_substitution_template_literal
}

pub fn (r &CheckerEmitResolver) is_late_bound(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return false
	}
	return binder.has_dynamic_name(sf, node)
}

pub fn (r &CheckerEmitResolver) is_optional_parameter(node mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || node == mem.nil_node_id {
		return false
	}
	q := sf.tree.get_node_field_row(node, &ast.slot_question_token)
	init := sf.tree.initializer_of(node)
	return q != mem.nil_node_id || init != mem.nil_node_id
}

pub fn (r &CheckerEmitResolver) is_import_required_by_augmentation(decl mem.NodeId) bool {
	sf := r.source_file()
	if isnil(sf) || decl == mem.nil_node_id {
		return false
	}
	bf := r.checker.env.bound_file(r.file_id)
	if isnil(bf) {
		return false
	}
	return bf.module_augmentations.len > 0
}

// ============================================================================
// NodeBuilder Type-to-AST Serialization for .d.ts Emit
// ============================================================================

pub fn (r &CheckerEmitResolver) create_type_of_declaration(mut ctx emit.EmitContext, decl mem.NodeId, _enclosing mem.NodeId, _flags emit.NodeBuilderFlags) mem.NodeId {
	sf := r.source_file()
	if isnil(sf) || decl == mem.nil_node_id {
		mut f := emit.new_emit_node_factory(ctx)
		return f.new_keyword_type_node(.any_keyword)
	}
	explicit := ctx.type_of(decl)
	if explicit != mem.nil_node_id {
		return explicit
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	init := sf.tree.initializer_of(decl)
	mut ty := c.store.any_type
	if init != mem.nil_node_id {
		raw_ty := c.check_expression(init)
		is_const := (binder.get_combined_node_flags(sf, decl) & ast.nf_const) != 0
		ty = if is_const {
			c.store.get_regular_type_of_literal_type(raw_ty)
		} else {
			c.get_widened_type(raw_ty)
		}
	} else if sf.kind(decl) == .get_accessor {
		sig := c.get_signature_from_declaration(decl)
		ret_ty := c.get_sig_ret_type(sig)
		if ret_ty != mem.nil_type_id {
			ty = ret_ty
		}
	}
	node := r.type_to_ast_node(mut ctx, ty, 0)
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return node
}

pub fn (r &CheckerEmitResolver) create_return_type_of_signature(mut ctx emit.EmitContext, sig_decl mem.NodeId, _enclosing mem.NodeId, _flags emit.NodeBuilderFlags) mem.NodeId {
	explicit := ctx.type_of(sig_decl)
	if explicit != mem.nil_node_id {
		return explicit
	}
	sf := r.source_file()
	if isnil(sf) || sig_decl == mem.nil_node_id {
		mut f := emit.new_emit_node_factory(ctx)
		return f.new_keyword_type_node(.void_keyword)
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	sig := c.get_signature_from_declaration(sig_decl)
	ret_ty := c.get_sig_ret_type(sig)
	node := r.type_to_ast_node(mut ctx, ret_ty, 0)
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return node
}

pub fn (r &CheckerEmitResolver) create_type_parameters_of_signature(mut ctx emit.EmitContext, sig_decl mem.NodeId, _enclosing mem.NodeId, _flags emit.NodeBuilderFlags) []mem.NodeId {
	tp_list := ctx.type_parameters_of(sig_decl)
	return ctx.list_slice(tp_list)
}

pub fn (r &CheckerEmitResolver) create_literal_const_value(mut ctx emit.EmitContext, node mem.NodeId) mem.NodeId {
	init := ctx.initializer_of(node)
	if init == mem.nil_node_id {
		return mem.nil_node_id
	}
	return r.create_type_of_expression(mut ctx, init, node, emit.nbf_none)
}

pub fn (r &CheckerEmitResolver) create_type_of_expression(mut ctx emit.EmitContext, expr mem.NodeId, _enclosing mem.NodeId, _flags emit.NodeBuilderFlags) mem.NodeId {
	sf := r.source_file()
	if isnil(sf) || expr == mem.nil_node_id {
		mut f := emit.new_emit_node_factory(ctx)
		return f.new_keyword_type_node(.any_keyword)
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	ty := c.check_expression(expr)
	node := r.type_to_ast_node(mut ctx, c.store.get_regular_type_of_literal_type(ty), 0)
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return node
}

fn (r &CheckerEmitResolver) type_to_ast_node(mut ctx emit.EmitContext, ty mem.TypeId, depth int) mem.NodeId {
	mut f := emit.new_emit_node_factory(ctx)
	if ty == mem.nil_type_id || depth > 8 {
		return f.new_keyword_type_node(.any_keyword)
	}
	mut c := unsafe { r.checker }
	d := c.store.get(ty)
	match d.kind {
		.intrinsic {
			return match d.intrinsic {
				.any, .error, .wildcard, .auto, .resolving { f.new_keyword_type_node(.any_keyword) }
				.unknown { f.new_keyword_type_node(.unknown_keyword) }
				.string { f.new_keyword_type_node(.string_keyword) }
				.number { f.new_keyword_type_node(.number_keyword) }
				.boolean { f.new_keyword_type_node(.boolean_keyword) }
				.big_int { f.new_keyword_type_node(.big_int_keyword) }
				.es_symbol { f.new_keyword_type_node(.symbol_keyword) }
				.void { f.new_keyword_type_node(.void_keyword) }
				.undefined { f.new_keyword_type_node(.undefined_keyword) }
				.null { f.new_keyword_type_node(.null_keyword) }
				.never, .silent_never { f.new_keyword_type_node(.never_keyword) }
				.non_primitive { f.new_keyword_type_node(.object_keyword) }
				else { f.new_keyword_type_node(.any_keyword) }
			}
		}
		.literal {
			return match d.literal_kind {
				.string {
					lit := f.new_string_literal(c.atom_text(mem.AtomId(d.scalar0)), false)
					f.new_literal_type_node(lit)
				}
				.number {
					lit := f.new_numeric_literal(scanner.js_number_to_string(d.f64_val()))
					f.new_literal_type_node(lit)
				}
				.boolean {
					tok := f.new_token(if d.scalar0 != 0 {
						ast.SyntaxKind.true_keyword
					} else {
						ast.SyntaxKind.false_keyword
					})
					f.new_literal_type_node(tok)
				}
				.big_int {
					f.new_verbatim_node(c.atom_text(mem.AtomId(d.scalar0)) + 'n')
				}
				else {
					f.new_keyword_type_node(.any_keyword)
				}
			}
		}
		.type_parameter {
			if d.symbol != nil_global_symbol_id {
				return f.new_type_reference_node(f.new_identifier(c.env.get_symbol(d.symbol).name),
					mem.empty_node_list_id)
			}
			return f.new_keyword_type_node(.any_keyword)
		}
		.union {
			members := c.store.type_list_slice(d.scalar0, d.scalar1)
			mut nodes := []mem.NodeId{cap: members.len}
			for m in members {
				nodes << r.type_to_ast_node(mut ctx, m, depth + 1)
			}
			return f.new_union_type_node(f.new_node_list(nodes))
		}
		.intersection {
			return f.new_verbatim_node(c.type_to_string(ty))
		}
		.tuple {
			elems := c.store.tuple_elem_slice(d.scalar0, d.scalar1)
			mut nodes := []mem.NodeId{cap: elems.len}
			for e in elems {
				nodes << r.type_to_ast_node(mut ctx, e.element_type, depth + 1)
			}
			tup := f.new_tuple_type_node(f.new_node_list(nodes))
			if (d.object_flags & of_is_readonly) != 0 {
				return f.new_type_operator_node(.readonly_keyword, tup)
			}
			return tup
		}
		.type_reference {
			mut sym_id := nil_global_symbol_id
			tname := if d.type0 != mem.nil_type_id && c.store.get(d.type0).symbol != nil_global_symbol_id {
				sym_id = c.store.get(d.type0).symbol
				c.env.get_symbol(sym_id).name
			} else {
				'Array'
			}
			args := c.store.type_list_slice(d.scalar0, d.scalar1)
			if tname == 'Array' && args.len == 1 {
				return f.new_array_type_node(r.type_to_ast_node(mut ctx, args[0], depth + 1))
			}
			mut arg_nodes := []mem.NodeId{cap: args.len}
			for a in args {
				arg_nodes << r.type_to_ast_node(mut ctx, a, depth + 1)
			}
			if spec := r.unimported_module_specifier_for_symbol(sym_id, tname) {
				lit := f.new_literal_type_node(f.new_string_literal(spec, false))
				return f.new_import_type_node(false, lit, mem.nil_node_id, f.new_identifier(tname),
					f.new_node_list(arg_nodes))
			}
			return f.new_type_reference_node(f.new_identifier(tname), f.new_node_list(arg_nodes))
		}
		.interface {
			if d.symbol != nil_global_symbol_id {
				iname := c.env.get_symbol(d.symbol).name
				if spec := r.unimported_module_specifier_for_symbol(d.symbol, iname) {
					lit := f.new_literal_type_node(f.new_string_literal(spec, false))
					return f.new_import_type_node(false, lit, mem.nil_node_id, f.new_identifier(iname),
						mem.empty_node_list_id)
				}
				return f.new_type_reference_node(f.new_identifier(iname),
					mem.empty_node_list_id)
			}
			return f.new_keyword_type_node(.object_keyword)
		}
		.object {
			rm := c.resolve_structured_type_members(ty)
			if rm.call_sigs_len > 0 && rm.props_len == 0 {
				mut mc := unsafe { r.checker }
				msid := mc.materialize_signature(c.store.sig_list_at(rm.call_sigs_start))
				sig := c.store.get_sig(msid)
				params := c.store.sig_param_slice(sig.params_start, sig.params_len)
				mut pnodes := []mem.NodeId{cap: params.len}
				for i, p in params {
					pn := if p.name_atom != mem.empty_atom_id {
						c.atom_text(p.name_atom)
					} else {
						'arg${i}'
					}
					ptn := r.type_to_ast_node(mut ctx, p.param_type, depth + 1)
					qtok := if p.is_optional {
						f.new_token(.question_token)
					} else {
						mem.nil_node_id
					}
					dots := if p.is_rest {
						f.new_token(.dot_dot_dot_token)
					} else {
						mem.nil_node_id
					}
					pnodes << f.new_parameter_declaration(mem.empty_node_list_id, dots,
						f.new_identifier(pn), qtok, ptn, mem.nil_node_id)
				}
				rtn := r.type_to_ast_node(mut ctx, sig.resolved_ret_type, depth + 1)
				return f.new_function_type_node(mem.empty_node_list_id, f.new_node_list(pnodes),
					rtn)
			}
			mut p_sigs := []mem.NodeId{cap: int(rm.props_len)}
			for pi in 0 .. rm.props_len {
				p := c.store.prop_at(rm.props_start + pi)
				qtok := if p.is_optional() {
					f.new_token(.question_token)
				} else {
					mem.nil_node_id
				}
				ptn := r.type_to_ast_node(mut ctx, p.prop_type, depth + 1)
				p_sigs << f.new_property_signature(mem.empty_node_list_id, f.new_identifier(c.atom_text(p.name_atom)),
					qtok, ptn)
			}
			return f.new_type_literal_node(f.new_node_list(p_sigs))
		}
		else {
			return f.new_keyword_type_node(.any_keyword)
		}
	}
}

pub fn (r &CheckerEmitResolver) get_type_text_of_declaration(decl mem.NodeId) string {
	sf := r.source_file()
	if isnil(sf) || decl == mem.nil_node_id {
		return 'any'
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	t_node := sf.tree.type_of(decl)
	mut res := 'any'
	if t_node != mem.nil_node_id {
		res = c.type_to_string(c.get_type_from_type_node(t_node))
	} else {
		init := sf.tree.initializer_of(decl)
		if init != mem.nil_node_id {
			ty := c.check_expression(init)
			is_const := (binder.get_combined_node_flags(sf, decl) & ast.nf_const) != 0
			eff := if is_const {
				c.store.get_regular_type_of_literal_type(ty)
			} else {
				c.get_widened_type(ty)
			}
			res = c.type_to_string(eff)
		}
	}
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return res
}

pub fn (r &CheckerEmitResolver) get_return_type_text_of_signature(sig_decl mem.NodeId) string {
	sf := r.source_file()
	if isnil(sf) || sig_decl == mem.nil_node_id {
		return 'void'
	}
	mut c := unsafe { r.checker }
	prev_sf, prev_bf, prev_idx := c.enter_file(r.file_id)
	sig := c.get_signature_from_declaration(sig_decl)
	res := c.type_to_string(c.get_sig_ret_type(sig))
	c.restore_file(prev_sf, prev_bf, prev_idx)
	return res
}

fn (r &CheckerEmitResolver) unimported_module_specifier_for_symbol(sym_id GlobalSymbolId, name string) ?string {
	if sym_id == nil_global_symbol_id || name == '' {
		return none
	}
	mut c := unsafe { r.checker }
	sf := r.source_file()
	bf := c.env.bound_file(r.file_id)
	if isnil(sf) || isnil(bf) {
		return none
	}
	if bf.locals != binder.nil_symbol_table_id
		&& bf.symbol_tables.get(bf.locals, c.intern_atom(name)) != mem.nil_symbol_id {
		return none
	}
	if c.env.lookup_global(name) == sym_id {
		return none
	}
	sym := c.env.get_symbol(sym_id)
	target_fid := if sym.value_file != mem.nil_file_id {
		sym.value_file
	} else if sym.declarations.len > 0 {
		sym.declarations[0].file_id
	} else {
		mem.nil_file_id
	}
	if target_fid == mem.nil_file_id || target_fid == r.file_id {
		return none
	}
	dsf := c.env.source_file(target_fid)
	if isnil(dsf) || (dsf.is_declaration_file && dsf.file_name.contains('lib.')) {
		return none
	}
	from_p := if sf.path != '' { sf.path } else { sf.file_name }
	to_p := if dsf.path != '' { dsf.path } else { dsf.file_name }
	if from_p == '' || to_p == '' {
		return none
	}
	keep_ts := c.env.options.allow_importing_ts_extensions == .ts_true
	return compute_rel_module_spec(from_p, to_p, keep_ts)
}

fn compute_rel_module_spec(from_path string, to_path string, keep_ts_ext bool) string {
	from_norm := from_path.replace('\\', '/')
	mut to_norm := to_path.replace('\\', '/')
	if !keep_ts_ext {
		for ext in ['.d.mts', '.d.cts', '.d.ts', '.mts', '.cts', '.tsx', '.ts'] {
			if to_norm.ends_with(ext) {
				to_norm = to_norm[..to_norm.len - ext.len]
				break
			}
		}
	}
	from_parts := from_norm.split('/')
	to_parts := to_norm.split('/')
	from_dir := if from_parts.len > 1 { from_parts[..from_parts.len - 1] } else { []string{} }
	mut common := 0
	for common < from_dir.len && common < to_parts.len - 1 && from_dir[common] == to_parts[common] {
		common++
	}
	mut rel := []string{}
	ups := from_dir.len - common
	if ups == 0 {
		rel << '.'
	} else {
		for _ in 0 .. ups {
			rel << '..'
		}
	}
	for i in common .. to_parts.len {
		if to_parts[i] != '' {
			rel << to_parts[i]
		}
	}
	return rel.join('/')
}
