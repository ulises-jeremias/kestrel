module emit

import ast
import mem
import module as tsmod

// ============================================================================
// SymbolAccessibility & NodeBuilder Types (matching TS7 emitresolver.go)
// ============================================================================

pub enum SymbolAccessibility as i32 {
	accessible      = 0
	not_accessible  = 1
	cannot_be_named = 2
	not_resolved    = 3
}

pub struct SymbolAccessibilityResult {
pub:
	accessibility           SymbolAccessibility
	aliases_to_make_visible []mem.NodeId
	error_symbol_name       string
	error_node              mem.NodeId
	error_module_name       string
}

pub enum TypeReferenceSerializationKind as i32 {
	unknown                       = 0
	type_with_construct_signature = 1
	void_nullable_or_never        = 2
	number_like                   = 3
	big_int_like                  = 4
	string_like                   = 5
	boolean_type                  = 6
	array_like                    = 7
	es_symbol                     = 8
	promise                       = 9
	type_with_call_signature      = 10
	object_type                   = 11
}

pub type NodeBuilderFlags = u32
pub type InternalNodeBuilderFlags = u32

pub const nbf_none = NodeBuilderFlags(0)
pub const nbf_allow_this_in_object_literal = NodeBuilderFlags(1) << 0
pub const nbf_allow_qualified_name_in_place_of_identifier = NodeBuilderFlags(1) << 1
pub const nbf_allow_anonymous_identifier = NodeBuilderFlags(1) << 2
pub const nbf_allow_empty_union_or_intersection = NodeBuilderFlags(1) << 3
pub const nbf_allow_empty_tuple = NodeBuilderFlags(1) << 4
pub const nbf_allow_unique_es_symbol_type = NodeBuilderFlags(1) << 5
pub const nbf_allow_node_modules_relative_paths = NodeBuilderFlags(1) << 6
pub const nbf_no_truncation = NodeBuilderFlags(1) << 7
pub const nbf_write_array_as_generic_type = NodeBuilderFlags(1) << 8
pub const nbf_generate_names_for_shadowed_type_params = NodeBuilderFlags(1) << 9
pub const nbf_use_structural_fallback = NodeBuilderFlags(1) << 10
pub const nbf_forbid_indexed_access_symbol_references = NodeBuilderFlags(1) << 11
pub const nbf_multiline_object_literals = NodeBuilderFlags(1) << 12
pub const nbf_use_fully_qualified_type = NodeBuilderFlags(1) << 13
pub const nbf_use_only_external_aliases_in_local_map = NodeBuilderFlags(1) << 14
pub const nbf_allow_missing_type_arguments = NodeBuilderFlags(1) << 15
pub const nbf_ignore_errors = NodeBuilderFlags(1) << 16
pub const nbf_use_alias_defined_outside_current_scope = NodeBuilderFlags(1) << 17

pub enum ConstantValueKind as u8 {
	none_      = 0
	number_val = 1
	string_val = 2
}

pub struct ConstantValue {
pub:
	kind    ConstantValueKind
	num_val f64
	str_val string
	raw     string
}

// ============================================================================
// EmitResolver Interface (implemented by M4 src/checker & NoCheckerEmitResolver)
// ============================================================================

pub interface EmitResolver {
	// Import / value elision
	is_referenced_alias_declaration(node mem.NodeId) bool
	is_value_alias_declaration(node mem.NodeId) bool
	is_top_level_value_import_equals_with_entity_name(node mem.NodeId) bool
	get_referenced_export_container(node mem.NodeId, prefix_locals bool) string
	get_referenced_import_declaration(node mem.NodeId) mem.NodeId
	get_external_module_file_name(node mem.NodeId) string
	get_effective_declaration_flags(node mem.NodeId, flags ast.ModifierFlags) ast.ModifierFlags
	get_resolution_mode_override(node mem.NodeId) tsmod.ResolutionMode

	// Decorator metadata & const enum inlining
	get_type_reference_serialization_kind(name mem.NodeId, serial_scope mem.NodeId) TypeReferenceSerializationKind
	get_constant_value(node mem.NodeId) ConstantValue
	get_enum_member_value(node mem.NodeId) ConstantValue

	// JSX factory/fragment resolution
	get_jsx_factory_entity(location mem.NodeId) string
	get_jsx_fragment_factory_entity(location mem.NodeId) string

	// Declaration emit visibility & isolatedDeclarations hooks
	is_symbol_accessible(symbol mem.SymbolId, enclosing_decl mem.NodeId, meaning u32, compute_aliases bool) SymbolAccessibilityResult
	is_entity_name_visible(entity_name mem.NodeId, enclosing_decl mem.NodeId) SymbolAccessibilityResult
	is_declaration_visible(node mem.NodeId) bool
	is_implementation_of_overload(node mem.NodeId) bool
	is_expando_function_declaration(node mem.NodeId) bool
	is_literal_const_declaration(node mem.NodeId) bool
	is_late_bound(node mem.NodeId) bool
	is_optional_parameter(node mem.NodeId) bool
	is_import_required_by_augmentation(decl mem.NodeId) bool

	// NodeBuilder type-to-AST serialization for .d.ts
	create_type_of_declaration(mut ctx EmitContext, decl mem.NodeId, enclosing mem.NodeId, flags NodeBuilderFlags) mem.NodeId
	create_return_type_of_signature(mut ctx EmitContext, sig_decl mem.NodeId, enclosing mem.NodeId, flags NodeBuilderFlags) mem.NodeId
	create_type_parameters_of_signature(mut ctx EmitContext, sig_decl mem.NodeId, enclosing mem.NodeId, flags NodeBuilderFlags) []mem.NodeId
	create_literal_const_value(mut ctx EmitContext, node mem.NodeId) mem.NodeId
	create_type_of_expression(mut ctx EmitContext, expr mem.NodeId, enclosing mem.NodeId, flags NodeBuilderFlags) mem.NodeId
}

// ============================================================================
// NoCheckerEmitResolver: syntax-only / --transpileOnly / off-checker paths
// ============================================================================

pub struct NoCheckerEmitResolver {
pub:
	strict_off_checker bool
	jsx_factory        string = 'React.createElement'
	jsx_fragment       string = 'React.Fragment'
pub mut:
	ctx &EmitContext = unsafe { nil }
}

// new_no_checker_emit_resolver implements the emit new no checker emit resolver operation.
pub fn new_no_checker_emit_resolver(ctx &EmitContext) NoCheckerEmitResolver {
	return NoCheckerEmitResolver{
		strict_off_checker: false
		ctx:                unsafe { ctx }
	}
}

// new_strict_no_checker_emit_resolver implements the emit new strict no checker emit resolver operation.
pub fn new_strict_no_checker_emit_resolver(ctx &EmitContext) NoCheckerEmitResolver {
	return NoCheckerEmitResolver{
		strict_off_checker: true
		ctx:                unsafe { ctx }
	}
}

fn (r &NoCheckerEmitResolver) check_strict(method string) {
	if r.strict_off_checker {
		panic('JS emit off the checker thread called EmitResolver.${method}')
	}
}

// is_referenced_alias_declaration implements the emit is referenced alias declaration operation.
pub fn (r &NoCheckerEmitResolver) is_referenced_alias_declaration(node mem.NodeId) bool {
	r.check_strict('is_referenced_alias_declaration')
	if isnil(r.ctx) {
		return true
	}
	k := r.ctx.kind(node)
	if k == .import_specifier || k == .import_clause || k == .import_equals_declaration {
		if r.ctx.has_bit(node, ast.nb_is_type_only) {
			return false
		}
		if k == .import_clause {
			pm := unsafe { ast.SyntaxKind(u16(r.ctx.get_field_row(node, &ast.slot_phase_modifier))) }
			if pm == .type_keyword {
				return false
			}
		}
	}
	return true
}

// is_value_alias_declaration implements the emit is value alias declaration operation.
pub fn (r &NoCheckerEmitResolver) is_value_alias_declaration(node mem.NodeId) bool {
	r.check_strict('is_value_alias_declaration')
	if isnil(r.ctx) {
		return true
	}
	k := r.ctx.kind(node)
	if k == .import_specifier || k == .export_specifier || k == .import_equals_declaration {
		if r.ctx.has_bit(node, ast.nb_is_type_only) {
			return false
		}
	}
	if k == .import_clause {
		pm := unsafe { ast.SyntaxKind(u16(r.ctx.get_field_row(node, &ast.slot_phase_modifier))) }
		if pm == .type_keyword {
			return false
		}
	}
	return true
}

// is_top_level_value_import_equals_with_entity_name implements the emit is top level value import equals with entity name operation.
pub fn (r &NoCheckerEmitResolver) is_top_level_value_import_equals_with_entity_name(node mem.NodeId) bool {
	r.check_strict('is_top_level_value_import_equals_with_entity_name')
	if isnil(r.ctx) {
		return false
	}
	if r.ctx.kind(node) != .import_equals_declaration {
		return false
	}
	if r.ctx.has_bit(node, ast.nb_is_type_only) {
		return false
	}
	mref := r.ctx.get_node_field_row(node, &ast.slot_module_reference)
	mk := r.ctx.kind(mref)
	return mk == .identifier || mk == .qualified_name
}

// get_referenced_export_container implements the emit get referenced export container operation.
pub fn (r &NoCheckerEmitResolver) get_referenced_export_container(_node mem.NodeId, _prefix_locals bool) string {
	r.check_strict('get_referenced_export_container')
	return ''
}

// get_referenced_import_declaration implements the emit get referenced import declaration operation.
pub fn (r &NoCheckerEmitResolver) get_referenced_import_declaration(_node mem.NodeId) mem.NodeId {
	r.check_strict('get_referenced_import_declaration')
	return mem.nil_node_id
}

// get_external_module_file_name implements the emit get external module file name operation.
pub fn (r &NoCheckerEmitResolver) get_external_module_file_name(_node mem.NodeId) string {
	r.check_strict('get_external_module_file_name')
	return ''
}

// get_effective_declaration_flags implements the emit get effective declaration flags operation.
pub fn (r &NoCheckerEmitResolver) get_effective_declaration_flags(node mem.NodeId, flags ast.ModifierFlags) ast.ModifierFlags {
	if isnil(r.ctx) {
		return flags
	}
	return r.ctx.modifier_flags_of(node) | flags
}

// get_resolution_mode_override implements the emit get resolution mode override operation.
pub fn (r &NoCheckerEmitResolver) get_resolution_mode_override(_node mem.NodeId) tsmod.ResolutionMode {
	return .none_
}

// get_type_reference_serialization_kind implements the emit get type reference serialization kind operation.
pub fn (r &NoCheckerEmitResolver) get_type_reference_serialization_kind(name mem.NodeId, _serial_scope mem.NodeId) TypeReferenceSerializationKind {
	r.check_strict('get_type_reference_serialization_kind')
	if isnil(r.ctx) || name == mem.nil_node_id {
		return .unknown
	}
	match r.ctx.kind(name) {
		.number_keyword { return .number_like }
		.big_int_keyword { return .big_int_like }
		.string_keyword { return .string_like }
		.boolean_keyword { return .boolean_type }
		.void_keyword, .undefined_keyword, .never_keyword { return .void_nullable_or_never }
		.symbol_keyword { return .es_symbol }
		.array_type, .tuple_type { return .array_like }
		.function_type, .constructor_type { return .type_with_call_signature }
		.parenthesized_type {
			return r.get_type_reference_serialization_kind(r.ctx.type_of(name), _serial_scope)
		}
		.type_reference {
			tname := r.ctx.get_node_field_row(name, &ast.slot_type_name)
			if tname != mem.nil_node_id && r.ctx.kind(tname) == .identifier {
				txt := r.ctx.text_of(tname)
				if txt == 'Array' || txt == 'ReadonlyArray' {
					return .array_like
				}
				if txt == 'Promise' || txt == 'PromiseLike' {
					return .promise
				}
			}
			return .object_type
		}
		else {
			return .unknown
		}
	}
}

// get_constant_value implements the emit get constant value operation.
pub fn (r &NoCheckerEmitResolver) get_constant_value(_node mem.NodeId) ConstantValue {
	r.check_strict('get_constant_value')
	return ConstantValue{}
}

// get_enum_member_value implements the emit get enum member value operation.
pub fn (r &NoCheckerEmitResolver) get_enum_member_value(node mem.NodeId) ConstantValue {
	r.check_strict('get_enum_member_value')
	if isnil(r.ctx) {
		return ConstantValue{}
	}
	init := r.ctx.initializer_of(node)
	if init == mem.nil_node_id {
		return ConstantValue{}
	}
	k := r.ctx.kind(init)
	if k == .numeric_literal {
		txt := r.ctx.text_of(init)
		return ConstantValue{
			kind:    .number_val
			num_val: txt.f64()
			raw:     txt
		}
	}
	if k == .string_literal || k == .no_substitution_template_literal {
		txt := r.ctx.literal_text(init)
		return ConstantValue{
			kind:    .string_val
			str_val: txt
			raw:     txt
		}
	}
	return ConstantValue{}
}

// get_jsx_factory_entity implements the emit get jsx factory entity operation.
pub fn (r &NoCheckerEmitResolver) get_jsx_factory_entity(_location mem.NodeId) string {
	return r.jsx_factory
}

// get_jsx_fragment_factory_entity implements the emit get jsx fragment factory entity operation.
pub fn (r &NoCheckerEmitResolver) get_jsx_fragment_factory_entity(_location mem.NodeId) string {
	return r.jsx_fragment
}

// is_symbol_accessible implements the emit is symbol accessible operation.
pub fn (r &NoCheckerEmitResolver) is_symbol_accessible(_symbol mem.SymbolId, _enclosing_decl mem.NodeId, _meaning u32, _compute_aliases bool) SymbolAccessibilityResult {
	r.check_strict('is_symbol_accessible')
	return SymbolAccessibilityResult{
		accessibility: .accessible
	}
}

// is_entity_name_visible implements the emit is entity name visible operation.
pub fn (r &NoCheckerEmitResolver) is_entity_name_visible(_entity_name mem.NodeId, _enclosing_decl mem.NodeId) SymbolAccessibilityResult {
	r.check_strict('is_entity_name_visible')
	return SymbolAccessibilityResult{
		accessibility: .accessible
	}
}

// is_declaration_visible implements the emit is declaration visible operation.
pub fn (r &NoCheckerEmitResolver) is_declaration_visible(node mem.NodeId) bool {
	if isnil(r.ctx) {
		return true
	}
	return r.ctx.has_modifier(node, ast.mf_export)
}

// is_implementation_of_overload implements the emit is implementation of overload operation.
pub fn (r &NoCheckerEmitResolver) is_implementation_of_overload(_node mem.NodeId) bool {
	r.check_strict('is_implementation_of_overload')
	return false
}

// is_expando_function_declaration implements the emit is expando function declaration operation.
pub fn (r &NoCheckerEmitResolver) is_expando_function_declaration(_node mem.NodeId) bool {
	return false
}

// is_literal_const_declaration implements the emit is literal const declaration operation.
pub fn (r &NoCheckerEmitResolver) is_literal_const_declaration(node mem.NodeId) bool {
	if isnil(r.ctx) {
		return false
	}
	init := r.ctx.initializer_of(node)
	if init == mem.nil_node_id {
		return false
	}
	k := r.ctx.kind(init)
	return k == .string_literal || k == .numeric_literal || k == .big_int_literal
		|| k == .true_keyword || k == .false_keyword || k == .no_substitution_template_literal
}

// is_late_bound implements the emit is late bound operation.
pub fn (r &NoCheckerEmitResolver) is_late_bound(_node mem.NodeId) bool {
	return false
}

// is_optional_parameter implements the emit is optional parameter operation.
pub fn (r &NoCheckerEmitResolver) is_optional_parameter(node mem.NodeId) bool {
	if isnil(r.ctx) {
		return false
	}
	q := r.ctx.get_node_field_row(node, &ast.slot_question_token)
	init := r.ctx.initializer_of(node)
	return q != mem.nil_node_id || init != mem.nil_node_id
}

// is_import_required_by_augmentation implements the emit is import required by augmentation operation.
pub fn (r &NoCheckerEmitResolver) is_import_required_by_augmentation(_decl mem.NodeId) bool {
	return false
}

// create_type_of_declaration synthesizes a declaration type node without a type checker.
pub fn (r &NoCheckerEmitResolver) create_type_of_declaration(mut ctx EmitContext, decl mem.NodeId, _enclosing mem.NodeId, _flags NodeBuilderFlags) mem.NodeId {
	r.check_strict('create_type_of_declaration')
	explicit := ctx.type_of(decl)
	if explicit != mem.nil_node_id {
		return explicit
	}
	init := ctx.initializer_of(decl)
	if init != mem.nil_node_id {
		return r.create_type_of_expression(mut ctx, init, decl, _flags)
	}
	mut f := new_emit_node_factory(ctx)
	return f.new_keyword_type_node(.any_keyword)
}

// create_return_type_of_signature implements the emit create return type of signature operation.
pub fn (r &NoCheckerEmitResolver) create_return_type_of_signature(mut ctx EmitContext, sig_decl mem.NodeId, _enclosing mem.NodeId, _flags NodeBuilderFlags) mem.NodeId {
	r.check_strict('create_return_type_of_signature')
	explicit := ctx.type_of(sig_decl)
	if explicit != mem.nil_node_id {
		return explicit
	}
	mut f := new_emit_node_factory(ctx)
	return f.new_keyword_type_node(.void_keyword)
}

// create_type_parameters_of_signature implements the emit create type parameters of signature operation.
pub fn (r &NoCheckerEmitResolver) create_type_parameters_of_signature(mut ctx EmitContext, sig_decl mem.NodeId, _enclosing mem.NodeId, _flags NodeBuilderFlags) []mem.NodeId {
	tp_list := ctx.type_parameters_of(sig_decl)
	return ctx.list_slice(tp_list)
}

// create_literal_const_value implements the emit create literal const value operation.
pub fn (r &NoCheckerEmitResolver) create_literal_const_value(mut ctx EmitContext, node mem.NodeId) mem.NodeId {
	init := ctx.initializer_of(node)
	if init == mem.nil_node_id {
		return mem.nil_node_id
	}
	return r.create_type_of_expression(mut ctx, init, node, nbf_none)
}

// create_type_of_expression implements the emit create type of expression operation.
pub fn (r &NoCheckerEmitResolver) create_type_of_expression(mut ctx EmitContext, expr mem.NodeId, _enclosing mem.NodeId, _flags NodeBuilderFlags) mem.NodeId {
	r.check_strict('create_type_of_expression')
	mut f := new_emit_node_factory(ctx)
	k := ctx.kind(expr)
	match k {
		.string_literal, .no_substitution_template_literal {
			return f.new_keyword_type_node(.string_keyword)
		}
		.numeric_literal {
			return f.new_keyword_type_node(.number_keyword)
		}
		.big_int_literal {
			return f.new_keyword_type_node(.big_int_keyword)
		}
		.true_keyword, .false_keyword {
			return f.new_keyword_type_node(.boolean_keyword)
		}
		.null_keyword {
			return f.new_keyword_type_node(.null_keyword)
		}
		.as_expression {
			t := ctx.type_of(expr)
			inner := ctx.expression_of(expr)
			if ctx.kind(t) == .type_reference {
				tn := ctx.get_node_field_row(t, &ast.slot_type_name)
				if ctx.kind(tn) == .identifier && ctx.text_of(tn) == 'const' {
					return r.create_literal_type_from_expr(mut ctx, inner)
				}
			}
			if t != mem.nil_node_id {
				return t
			}
			return r.create_type_of_expression(mut ctx, inner, _enclosing, _flags)
		}
		.parenthesized_expression {
			return r.create_type_of_expression(mut ctx, ctx.expression_of(expr), _enclosing,
				_flags)
		}
		.array_literal_expression {
			elems := ctx.list_slice(ctx.elements_of(expr))
			if elems.len == 0 {
				return f.new_array_type_node(f.new_keyword_type_node(.never_keyword))
			}
			first_t := r.create_type_of_expression(mut ctx, elems[0], _enclosing, _flags)
			return f.new_array_type_node(first_t)
		}
		else {
			return f.new_keyword_type_node(.any_keyword)
		}
	}
}

fn (r &NoCheckerEmitResolver) create_literal_type_from_expr(mut ctx EmitContext, expr mem.NodeId) mem.NodeId {
	mut f := new_emit_node_factory(ctx)
	k := ctx.kind(expr)
	match k {
		.string_literal, .numeric_literal, .big_int_literal, .no_substitution_template_literal,
		.true_keyword, .false_keyword, .null_keyword {
			return f.new_literal_type_node(expr)
		}
		.array_literal_expression {
			elems := ctx.list_slice(ctx.elements_of(expr))
			mut types := []mem.NodeId{cap: elems.len}
			for el in elems {
				types << r.create_literal_type_from_expr(mut ctx, el)
			}
			tup := f.new_tuple_type_node(f.new_node_list(types))
			return f.new_type_operator_node(.readonly_keyword, tup)
		}
		else {
			return r.create_type_of_expression(mut ctx, expr, mem.nil_node_id, nbf_none)
		}
	}
}
