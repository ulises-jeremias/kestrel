module checker

import ast
import binder
import mem

// ============================================================================
// TypeFlags (exact TS7 bitset)
// ============================================================================

pub type TypeFlags = u32

pub const tf_none = TypeFlags(0)
pub const tf_any = TypeFlags(1) << 0
pub const tf_unknown = TypeFlags(1) << 1
pub const tf_string = TypeFlags(1) << 2
pub const tf_number = TypeFlags(1) << 3
pub const tf_boolean = TypeFlags(1) << 4
pub const tf_enum = TypeFlags(1) << 5
pub const tf_big_int = TypeFlags(1) << 6
pub const tf_string_literal = TypeFlags(1) << 7
pub const tf_number_literal = TypeFlags(1) << 8
pub const tf_boolean_literal = TypeFlags(1) << 9
pub const tf_enum_literal = TypeFlags(1) << 10
pub const tf_big_int_literal = TypeFlags(1) << 11
pub const tf_es_symbol = TypeFlags(1) << 12
pub const tf_unique_es_symbol = TypeFlags(1) << 13
pub const tf_void = TypeFlags(1) << 14
pub const tf_undefined = TypeFlags(1) << 15
pub const tf_null = TypeFlags(1) << 16
pub const tf_never = TypeFlags(1) << 17
pub const tf_type_parameter = TypeFlags(1) << 18
pub const tf_object = TypeFlags(1) << 19
pub const tf_union = TypeFlags(1) << 20
pub const tf_intersection = TypeFlags(1) << 21
pub const tf_index = TypeFlags(1) << 22
pub const tf_indexed_access = TypeFlags(1) << 23
pub const tf_conditional = TypeFlags(1) << 24
pub const tf_substitution = TypeFlags(1) << 25
pub const tf_non_primitive = TypeFlags(1) << 26
pub const tf_template_literal = TypeFlags(1) << 27
pub const tf_string_mapping = TypeFlags(1) << 28

// Internal / composite masks
pub const tf_literal = tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal
pub const tf_unit = tf_literal | tf_unique_es_symbol | tf_nullable | tf_enum_literal
pub const tf_freshable = tf_enum | tf_literal
pub const tf_string_or_literal = tf_string | tf_string_literal
pub const tf_number_or_literal = tf_number | tf_number_literal
pub const tf_big_int_or_literal = tf_big_int | tf_big_int_literal
pub const tf_boolean_or_literal = tf_boolean | tf_boolean_literal
pub const tf_enum_or_literal = tf_enum | tf_enum_literal
pub const tf_es_symbol_like = tf_es_symbol | tf_unique_es_symbol
pub const tf_string_like = tf_string | tf_string_literal | tf_template_literal | tf_string_mapping
pub const tf_number_like = tf_number | tf_number_literal | tf_enum
pub const tf_big_int_like = tf_big_int | tf_big_int_literal
pub const tf_boolean_like = tf_boolean | tf_boolean_literal
pub const tf_enum_like = tf_enum | tf_enum_literal
pub const tf_nullable = tf_undefined | tf_null
pub const tf_void_or_undefined = tf_void | tf_undefined
pub const tf_definitely_falsy = tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal | tf_void | tf_undefined | tf_null
pub const tf_possibly_falsy = tf_string | tf_number | tf_boolean | tf_big_int | tf_void | tf_undefined | tf_null
pub const tf_union_or_intersection = tf_union | tf_intersection
pub const tf_structured_type = tf_object | tf_union | tf_intersection
pub const tf_type_variable = tf_type_parameter | tf_indexed_access
pub const tf_instantiable_non_primitive = tf_type_variable | tf_conditional | tf_substitution
pub const tf_instantiable_primitive = tf_index | tf_template_literal | tf_string_mapping
pub const tf_instantiable = tf_instantiable_non_primitive | tf_instantiable_primitive
pub const tf_structured_or_instantiable = tf_structured_type | tf_instantiable
pub const tf_object_flags_type = tf_any | tf_nullable | tf_never | tf_object | tf_union | tf_intersection
pub const tf_simplifiable = tf_indexed_access | tf_conditional
pub const tf_narrowable = tf_any | tf_unknown | tf_structured_or_instantiable | tf_string_like | tf_number_like | tf_big_int_like | tf_boolean_like | tf_es_symbol | tf_unique_es_symbol | tf_non_primitive | tf_void | tf_undefined | tf_null
pub const tf_not_union_or_unit = tf_any | tf_unknown | tf_enum_like | tf_never | tf_object | tf_intersection | tf_non_primitive | tf_instantiable
pub const tf_primitive = tf_string_like | tf_number_like | tf_big_int_like | tf_boolean_like | tf_es_symbol_like | tf_void | tf_undefined | tf_null
pub const tf_disjoint_domains = tf_non_primitive | tf_string_like | tf_number_like | tf_big_int_like | tf_boolean_like | tf_es_symbol_like | tf_void | tf_undefined | tf_null
pub const tf_intrinsic = tf_any | tf_unknown | tf_string | tf_number | tf_boolean | tf_big_int | tf_es_symbol | tf_void | tf_undefined | tf_null | tf_never | tf_non_primitive
pub const tf_includes_mask = tf_any | tf_unknown | tf_primitive | tf_never | tf_object | tf_union | tf_intersection | tf_non_primitive | tf_template_literal | tf_string_mapping
pub const tf_any_or_unknown = tf_any | tf_unknown
pub const tf_possibly_type_predicate_function = tf_object | tf_union

// ============================================================================
// ObjectFlags (exact TS7 bitset)
// ============================================================================

pub type ObjectFlags = u32

pub const of_none = ObjectFlags(0)
pub const of_class = ObjectFlags(1) << 0
pub const of_interface = ObjectFlags(1) << 1
pub const of_reference = ObjectFlags(1) << 2
pub const of_tuple = ObjectFlags(1) << 3
pub const of_anonymous = ObjectFlags(1) << 4
pub const of_mapped = ObjectFlags(1) << 5
pub const of_instantiated = ObjectFlags(1) << 6
pub const of_object_literal = ObjectFlags(1) << 7
pub const of_evolving_array = ObjectFlags(1) << 8
pub const of_object_literal_pattern_with_computed_properties = ObjectFlags(1) << 9
pub const of_fresh_literal = ObjectFlags(1) << 10
pub const of_array_literal = ObjectFlags(1) << 11
pub const of_contains_spread = ObjectFlags(1) << 12
pub const of_reverse_mapped = ObjectFlags(1) << 13
pub const of_jsx_attributes = ObjectFlags(1) << 14
pub const of_is_generic_type_computed = ObjectFlags(1) << 15
pub const of_is_generic_object_type = ObjectFlags(1) << 16
pub const of_is_generic_index_type = ObjectFlags(1) << 17
pub const of_has_never_type = ObjectFlags(1) << 18
pub const of_instantiation_expression_type = ObjectFlags(1) << 19
pub const of_single_signature_type = ObjectFlags(1) << 20
pub const of_could_contain_type_variables_computed = ObjectFlags(1) << 21
pub const of_could_contain_type_variables = ObjectFlags(1) << 22
pub const of_non_inferrable_type = ObjectFlags(1) << 23
pub const of_contains_widening_type = ObjectFlags(1) << 24
pub const of_is_narrowing_type = ObjectFlags(1) << 25
pub const of_members_resolved = ObjectFlags(1) << 26
pub const of_is_readonly = ObjectFlags(1) << 27
pub const of_from_type_node = ObjectFlags(1) << 28
pub const of_alias_target = ObjectFlags(1) << 29
pub const of_noinfer = ObjectFlags(1) << 30

pub const of_class_or_interface = of_class | of_interface
pub const of_requires_widening = of_contains_widening_type | of_contains_spread
pub const of_propagating_flags = of_contains_widening_type | of_contains_spread | of_non_inferrable_type
pub const of_object_type_kind_mask = of_class_or_interface | of_reference | of_tuple | of_anonymous | of_mapped | of_reverse_mapped | of_evolving_array
pub const of_is_generic_type = of_is_generic_object_type | of_is_generic_index_type

// ============================================================================
// Additional Checker Enums & Bitsets
// ============================================================================

pub enum TypeKind as u8 {
	intrinsic
	literal
	unique_es_symbol
	object
	type_reference
	interface
	tuple
	mapped
	reverse_mapped
	evolving_array
	type_parameter
	union
	intersection
	index
	indexed_access
	conditional
	substitution
	template_literal
	string_mapping
	instantiation_expression
}

pub enum LiteralKind as u8 {
	none
	string
	number
	big_int
	boolean
	enum_literal
}

pub enum IntrinsicKind as u8 {
	none
	any
	unknown
	string
	number
	boolean
	big_int
	es_symbol
	void
	undefined
	null
	never
	non_primitive
	error
	silent_never
	wildcard
	auto
	resolving
	true_lit
	false_lit
}

pub enum SignatureKind as u8 {
	call      = 0
	construct = 1
}

pub type SignatureFlags = u16

pub const sig_none = SignatureFlags(0)
pub const sig_has_rest_parameter = SignatureFlags(1) << 0
pub const sig_has_literal_types = SignatureFlags(1) << 1
pub const sig_abstract = SignatureFlags(1) << 2
pub const sig_is_inner_call_chain = SignatureFlags(1) << 3
pub const sig_is_outer_call_chain = SignatureFlags(1) << 4
pub const sig_is_untped_signature_in_chain = SignatureFlags(1) << 5
pub const sig_is_non_inferrable = SignatureFlags(1) << 6
pub const sig_is_signature_candidate_for_overload_failure = SignatureFlags(1) << 7
pub const sig_is_method = SignatureFlags(1) << 8
pub const sig_propagating_flags = sig_has_rest_parameter | sig_has_literal_types | sig_abstract | sig_is_signature_candidate_for_overload_failure | sig_is_method

pub const sig_bit_has_predicate = u8(1) << 0
pub const sig_bit_lazy_shell = u8(1) << 1
pub const sig_bit_no_free_tv = u8(1) << 2

pub enum IndexKind as u8 {
	string = 0
	number = 1
	symbol = 2
}

pub type IndexFlags = u32

pub const idx_none = IndexFlags(0)
pub const idx_strings_only = IndexFlags(1) << 0
pub const idx_no_index_signatures = IndexFlags(1) << 1

pub type ElementFlags = u32

pub const elem_required = ElementFlags(1) << 0
pub const elem_optional = ElementFlags(1) << 1
pub const elem_rest = ElementFlags(1) << 2
pub const elem_variadic = ElementFlags(1) << 3
pub const elem_fixed = elem_required | elem_optional
pub const elem_variable = elem_rest | elem_variadic
pub const elem_non_required = elem_optional | elem_rest | elem_variadic
pub const elem_non_rest = elem_required | elem_optional | elem_variadic

pub type VarianceFlags = u32

pub const var_invariant = VarianceFlags(0)
pub const var_covariant = VarianceFlags(1) << 0
pub const var_contravariant = VarianceFlags(1) << 1
pub const var_bivariant = var_covariant | var_contravariant
pub const var_independent = VarianceFlags(1) << 2
pub const var_unmeasurable = VarianceFlags(1) << 3
pub const var_unreliable = VarianceFlags(1) << 4
pub const var_variance_mask = var_invariant | var_covariant | var_contravariant | var_independent

pub enum TypePredicateKind as u8 {
	this          = 0
	identifier    = 1
	asserts_this  = 2
	asserts_ident = 3
}

pub enum Ternary as u8 {
	false_  = 0
	unknown = 1
	maybe   = 2
	true_   = 3
}

pub enum RelationKind as u8 {
	assignable     = 0
	identical      = 1
	subtype        = 2
	strict_subtype = 3
	comparable     = 4
}

pub type ContextFlags = u32

pub const ctx_none = ContextFlags(0)
pub const ctx_signature = ContextFlags(1) << 0
pub const ctx_no_constraints = ContextFlags(1) << 1
pub const ctx_ignore_node_inferences = ContextFlags(1) << 2
pub const ctx_skip_binding_patterns = ContextFlags(1) << 3

pub type AccessFlags = u32

pub const acc_none = AccessFlags(0)
pub const acc_include_undefined = AccessFlags(1) << 0
pub const acc_no_index_signatures = AccessFlags(1) << 1
pub const acc_writing = AccessFlags(1) << 2
pub const acc_cache_mask = acc_include_undefined | acc_no_index_signatures | acc_writing
pub const acc_allow_missing = AccessFlags(1) << 3
pub const acc_expression_position = AccessFlags(1) << 4
pub const acc_report_deprecated = AccessFlags(1) << 5
pub const acc_suppress_no_implicit_any_error = AccessFlags(1) << 6
pub const acc_contextual = AccessFlags(1) << 7
pub const acc_persistent = acc_include_undefined

pub type NodeCheckFlags = u32

pub const ncf_none = NodeCheckFlags(0)
pub const ncf_type_checked = NodeCheckFlags(1) << 0
pub const ncf_lexical_this = NodeCheckFlags(1) << 1
pub const ncf_capture_this = NodeCheckFlags(1) << 2
pub const ncf_capture_new_target = NodeCheckFlags(1) << 3
pub const ncf_super_instance = NodeCheckFlags(1) << 4
pub const ncf_super_static = NodeCheckFlags(1) << 5
pub const ncf_context_checked = NodeCheckFlags(1) << 6
pub const ncf_method_with_super_property_access = NodeCheckFlags(1) << 7
pub const ncf_method_with_super_property_assignment = NodeCheckFlags(1) << 8
pub const ncf_capture_arguments = NodeCheckFlags(1) << 9
pub const ncf_contains_super_property = NodeCheckFlags(1) << 10
pub const ncf_contains_await = NodeCheckFlags(1) << 11

pub type CheckMode = u32

pub const cm_normal = CheckMode(0)
pub const cm_contextual = CheckMode(1) << 0
pub const cm_skip_context_sensitive = CheckMode(1) << 1
pub const cm_skip_generic_functions = CheckMode(1) << 2
pub const cm_is_type_only = CheckMode(1) << 3
pub const cm_allow_const = CheckMode(1) << 4
pub const cm_rest_binding_element = CheckMode(1) << 5

pub type TypeFormatFlags = u32

pub const tff_none = TypeFormatFlags(0)
pub const tff_no_truncation = TypeFormatFlags(1) << 0
pub const tff_write_array_as_generic_type = TypeFormatFlags(1) << 1
pub const tff_generate_names_for_shadowed_type_params = TypeFormatFlags(1) << 2
pub const tff_use_structural_fallback = TypeFormatFlags(1) << 3
pub const tff_write_type_arguments_of_signature = TypeFormatFlags(1) << 5
pub const tff_use_fully_qualified_type = TypeFormatFlags(1) << 6
pub const tff_suppress_any_return_type = TypeFormatFlags(1) << 8
pub const tff_multiline_object_literals = TypeFormatFlags(1) << 10
pub const tff_write_class_expression_as_type_literal = TypeFormatFlags(1) << 11
pub const tff_use_type_of_function = TypeFormatFlags(1) << 12
pub const tff_omit_parameter_modifiers = TypeFormatFlags(1) << 13
pub const tff_use_alias_defined_outside_current_scope = TypeFormatFlags(1) << 14
pub const tff_allow_unique_es_symbol_type = TypeFormatFlags(1) << 20
pub const tff_in_type_alias = TypeFormatFlags(1) << 23
pub const tff_omit_this_parameter = TypeFormatFlags(1) << 25
pub const tff_write_call_style_signature = TypeFormatFlags(1) << 27
pub const tff_use_single_quotes_for_string_literal_type = TypeFormatFlags(1) << 28
pub const tff_no_type_reduction = TypeFormatFlags(1) << 29
pub const tff_use_instantiation_expressions = TypeFormatFlags(1) << 30

pub enum CheckExecutionMode as u8 {
	single_threaded = 0
	parallel        = 1
	fast            = 2
}

// ============================================================================
// Compact Slab-Backed Type, Signature, Index, Predicate & Mapper Records
// Zero V-managed heap slices inside TypeData / SignatureData -> 100% safe
// across worker threads and zero GC scan overhead.
// ============================================================================

pub type MapperId = u32
pub type TypeListSpan = u64 // (u64(start) << 32) | u64(len)

pub const nil_mapper_id = MapperId(0)

// Unified global symbol handle across all files in a Program:
// 0 = nil; otherwise index into ProgramEnv.symbols.
pub type GlobalSymbolId = u32

pub const nil_global_symbol_id = GlobalSymbolId(0)

pub const type_extra_flag = u8(1) << 3

// Canonical TypeData (32 bytes, zero V pointers; 2 per 64B cache line)
pub struct TypeData {
pub mut:
	flags        TypeFlags
	object_flags ObjectFlags
	kind         TypeKind
	literal_kind LiteralKind
	intrinsic    IntrinsicKind
	extra_u8     u8
	symbol       GlobalSymbolId // on .conditional and .mapped (has_extra): TypeExtra slab id
	// Primary structural references (role depends on TypeKind):
	// - Literal (number): f64 bitcast across (scalar0=low32, scalar1=high32); (string/big_int): text_atom in scalar0; (boolean): 0/1 in scalar0
	// - UniqueESSymbol: text_atom in scalar0
	// - Object / TypeReference / Interface / Tuple / Mapped: target in type0, mapper in scalar0; Object alias_sym in type1
	// - TypeParameter: constraint in type0, default in type1, bits 0..2 = is_infer/is_const/is_this_type in extra_u8
	// - extra_u8 bit 3 (type_extra_flag): TypeExtra allocated in TypeStore.type_extras at index symbol
	// - extra_u8 bits 4..7: optional immutable inline tp_var_bits ((bits & 0xf) << 4 when (bits & 5) == 5) to avoid side-table CAS/lookup
	// - Union / Intersection: list_start in scalar0, list_len in scalar1, origin in type0, precomputed member_mask in type1
	// - TemplateLiteral: list_start in scalar0, list_len in scalar1, origin/target in type0
	// - Index: type0 = keyof target
	// - IndexedAccess: type0 = object_type, type1 = index_type, scalar0 = access_flags
	// - Conditional: type0 = check_type, type1 = extends_type, scalar0 = root_id, scalar1 = cond_mapper, extra (type2=true_type, type3=false_type, alias_sym)
	// - Substitution: type0 = base_type, type1 = constraint
	// - StringMapping: type0 = type_arg, scalar0 = mapping_kind (0=Upper,1=Lower,2=Cap,3=Uncap)
	// - ReverseMapped: type0 = source, type1 = mapped_type, scalar0 = constraint_type
	// - EvolvingArray: type0 = element_type
	// - Tuple: tuple_elem_start in scalar0, list_len in scalar1, type0 = target, type1 = (fixed_length<<16)|min_length
	// - Mapped: type0 = type_param, type1 = template_type, scalar0 = modifiers, scalar1 = node_id, extra (type2=constraint_type, type3=name_type, scalar2=file_id, alias_sym=homomorphic_source)
	type0   mem.TypeId
	type1   mem.TypeId
	scalar0 u32
	scalar1 u32
}

// Rare out-of-line tail for .conditional and .mapped types (16 bytes, zero V pointers)
pub struct TypeExtra {
pub mut:
	type2     mem.TypeId
	type3     mem.TypeId
	scalar2   u32 // mapped: file_id
	alias_sym u32 // mapped: mem.TypeId(homomorphic_source); conditional: GlobalSymbolId
}

@[inline]
pub fn f64_to_bits(v f64) u64 {
	mut bits := u64(0)
	unsafe {
		C.memcpy(&bits, &v, 8)
	}
	return bits
}

@[inline]
pub fn bits_to_f64(bits u64) f64 {
	mut v := f64(0.0)
	unsafe {
		C.memcpy(&v, &bits, 8)
	}
	return v
}

@[inline]
pub fn (d &TypeData) has_extra() bool {
	return (d.extra_u8 & type_extra_flag) != 0
}

@[inline]
pub fn (d &TypeData) extra_id() u32 {
	return if (d.extra_u8 & type_extra_flag) != 0 { d.symbol } else { u32(0) }
}

@[inline]
pub fn (d &TypeData) symbol_id() GlobalSymbolId {
	return if (d.extra_u8 & type_extra_flag) != 0 { nil_global_symbol_id } else { d.symbol }
}

@[inline]
pub fn (d &TypeData) object_alias_sym() GlobalSymbolId {
	return if d.kind == .object { GlobalSymbolId(d.type1) } else { nil_global_symbol_id }
}

@[inline]
pub fn (d &TypeData) f64_val() f64 {
	return bits_to_f64((u64(d.scalar1) << 32) | u64(d.scalar0))
}

@[inline]
pub fn (mut d TypeData) set_f64_val(v f64) {
	bits := f64_to_bits(v)
	d.scalar0 = u32(bits)
	d.scalar1 = u32(bits >> 32)
}

@[inline]
pub fn (d &TypeData) tuple_elem_start() u32 {
	return d.scalar0
}

@[inline]
pub fn (d &TypeData) tuple_min_length() int {
	return int(u32(d.type1) & u32(0xffff))
}

@[inline]
pub fn (d &TypeData) tuple_fixed_length() int {
	return int(u32(d.type1) >> 16)
}

@[inline]
pub fn (d &TypeData) member_mask() TypeFlags {
	return if d.kind == .union || d.kind == .intersection {
		TypeFlags(d.type1)
	} else {
		d.flags
	}
}

pub enum StringMappingKind as u8 {
	uppercase    = 0
	lowercase    = 1
	capitalize   = 2
	uncapitalize = 3
}

// Tuple element descriptor
pub struct TupleElementInfo {
pub:
	flags        ElementFlags
	element_type mem.TypeId
	labeled_name mem.AtomId
	is_optional  bool
	is_rest      bool
}

// SignatureData (56 bytes, compact, zero V pointers)
pub struct SignatureData {
pub mut:
	flags             SignatureFlags
	kind              SignatureKind
	sig_bits          u8
	min_arg_count     u16
	type_params_len   u16
	file_id           mem.FileId
	decl_node         mem.NodeId
	type_params_start u32
	params_start      u32 // index into SignatureParam slab
	params_len        u32
	this_param_type   mem.TypeId
	this_param_name   mem.AtomId
	resolved_ret_type mem.TypeId
	target            mem.SignatureId
	mapper            MapperId
	composite_start   u32
	composite_len     u32
}

@[inline]
pub fn (s &SignatureData) has_type_predicate() bool {
	return (s.sig_bits & sig_bit_has_predicate) != 0
}

@[inline]
pub fn (s &SignatureData) is_lazy_shell() bool {
	return (s.sig_bits & sig_bit_lazy_shell) != 0
}

@[inline]
pub fn (s &SignatureData) is_no_free_tv() bool {
	return (s.sig_bits & sig_bit_no_free_tv) != 0
}

pub struct SignatureParam {
pub mut:
	name_atom   mem.AtomId
	symbol      GlobalSymbolId
	param_type  mem.TypeId
	is_optional bool
	is_rest     bool
	has_init    bool
}

pub struct TypePredicate {
pub mut:
	kind        TypePredicateKind
	param_index i32
	param_name  mem.AtomId
	target_type mem.TypeId
}

pub struct IndexInfo {
pub mut:
	key_type    mem.TypeId
	value_type  mem.TypeId
	is_readonly bool
	decl_file   mem.FileId
	decl_node   mem.NodeId
}

pub const prop_flag_optional = u8(1) << 0
pub const prop_flag_readonly = u8(1) << 1
pub const prop_flag_method = u8(1) << 2
pub const prop_flag_static = u8(1) << 3
pub const prop_flag_private = u8(1) << 4
pub const prop_flag_protected = u8(1) << 5
pub const prop_flag_abstract = u8(1) << 6
pub const prop_flag_has_write = u8(1) << 7

pub struct PropWriteExtra {
pub:
	write_type mem.TypeId
	decl_node  mem.NodeId
}

// Compact PropertyInfo (20 bytes, zero V pointers)
pub struct PropertyInfo {
pub mut:
	name_atom           mem.AtomId
	symbol              GlobalSymbolId
	prop_type           mem.TypeId
	decl_file_and_flags u32 // [31..24]: prop_flag_*, [23..0]: decl_file
	aux_id              u32 // has_write==0 -> u32(decl_node); has_write==1 -> PropWriteExtra slab id
}

@[inline]
pub fn pack_prop_flags(optional bool, readonly bool, method bool, is_static bool, is_private bool, is_protected bool, is_abstract bool) u8 {
	mut f := u8(0)
	if optional {
		f |= prop_flag_optional
	}
	if readonly {
		f |= prop_flag_readonly
	}
	if method {
		f |= prop_flag_method
	}
	if is_static {
		f |= prop_flag_static
	}
	if is_private {
		f |= prop_flag_private
	}
	if is_protected {
		f |= prop_flag_protected
	}
	if is_abstract {
		f |= prop_flag_abstract
	}
	return f
}

@[inline]
pub fn make_simple_prop(name mem.AtomId, symbol GlobalSymbolId, prop_type mem.TypeId, pflags u8, decl_file mem.FileId, decl_node mem.NodeId) PropertyInfo {
	return PropertyInfo{
		name_atom:           name
		symbol:              symbol
		prop_type:           prop_type
		decl_file_and_flags: (u32(pflags & ~prop_flag_has_write) << 24) | (u32(decl_file) & u32(0x00ff_ffff))
		aux_id:              u32(decl_node)
	}
}

@[inline]
pub fn (p PropertyInfo) prop_flags() u8 {
	return u8(p.decl_file_and_flags >> 24)
}

@[inline]
pub fn (p PropertyInfo) decl_file() mem.FileId {
	return mem.FileId(p.decl_file_and_flags & u32(0x00ff_ffff))
}

@[inline]
pub fn (p PropertyInfo) has_write() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_has_write) << 24)) != 0
}

@[inline]
pub fn (p PropertyInfo) is_optional() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_optional) << 24)) != 0
}

@[inline]
pub fn (p PropertyInfo) is_readonly() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_readonly) << 24)) != 0
}

@[inline]
pub fn (p PropertyInfo) is_method() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_method) << 24)) != 0
}

@[inline]
pub fn (p PropertyInfo) is_static() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_static) << 24)) != 0
}

@[inline]
pub fn (p PropertyInfo) is_private() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_private) << 24)) != 0
}

@[inline]
pub fn (p PropertyInfo) is_protected() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_protected) << 24)) != 0
}

@[inline]
pub fn (p PropertyInfo) is_abstract() bool {
	return (p.decl_file_and_flags & (u32(prop_flag_abstract) << 24)) != 0
}

@[inline]
pub fn (mut p PropertyInfo) set_flag(bit u8, val bool) {
	mask := u32(bit) << 24
	if val {
		p.decl_file_and_flags |= mask
	} else {
		p.decl_file_and_flags &= ~mask
	}
}

@[inline]
pub fn (mut p PropertyInfo) set_optional(val bool) {
	p.set_flag(prop_flag_optional, val)
}

@[inline]
pub fn (mut p PropertyInfo) set_readonly(val bool) {
	p.set_flag(prop_flag_readonly, val)
}

@[inline]
pub fn (mut p PropertyInfo) set_method(val bool) {
	p.set_flag(prop_flag_method, val)
}

@[inline]
pub fn (mut p PropertyInfo) set_static(val bool) {
	p.set_flag(prop_flag_static, val)
}

@[inline]
pub fn (mut p PropertyInfo) set_private(val bool) {
	p.set_flag(prop_flag_private, val)
}

@[inline]
pub fn (mut p PropertyInfo) set_protected(val bool) {
	p.set_flag(prop_flag_protected, val)
}

@[inline]
pub fn (mut p PropertyInfo) set_abstract(val bool) {
	p.set_flag(prop_flag_abstract, val)
}

@[inline]
pub fn (p PropertyInfo) with_flag(bit u8, val bool) PropertyInfo {
	mut out := p
	out.set_flag(bit, val)
	return out
}

@[inline]
pub fn (p PropertyInfo) with_decl_file(fid mem.FileId) PropertyInfo {
	mut out := p
	out.decl_file_and_flags = (p.decl_file_and_flags & u32(0xff00_0000)) | (u32(fid) & u32(0x00ff_ffff))
	return out
}

pub struct ResolvedMembers {
pub mut:
	props_start       u32
	props_len         u32
	call_sigs_start   u32
	call_sigs_len     u32
	ctor_sigs_start   u32
	ctor_sigs_len     u32
	indices_start     u32
	indices_len       u32
	has_required_prop bool
	has_string_index  bool
	has_number_index  bool
	string_index_ty   mem.TypeId
	number_index_ty   mem.TypeId
	string_readonly   bool
	number_readonly   bool
	prop_bloom        u16 // 16-bit bloom filter over property AtomIds (fits existing 2B pad -> 56 B total)
	prop_map_packed   u64 // [63..32]: prop_map_mask, [31..0]: prop_map_start
}

@[inline]
pub fn prop_bloom_mask(atom mem.AtomId) u16 {
	h := u32(atom) * u32(0x9e37_79b1)
	return u16(1) << ((h >> 28) & 15)
}

pub struct LazyMembers {
pub mut:
	target_rm_id u32
	mapper       MapperId
	slots_start  u32
	props_len    u32
}

pub struct UnionRunSpan {
pub mut:
	start u32
	len   u32
}

pub enum MapperKind as u8 {
	simple   = 0
	array    = 1
	merged   = 2
	function = 3
}

pub const mapper_val0_mask = u32(0x3fff_ffff)
pub const mapper_kind_shift = u32(30)

// Compact MapperData (16 bytes, zero V pointers):
// val0_and_kind packs MapperKind (top 2 bits) and val0 (bottom 30 bits).
pub struct MapperData {
pub mut:
	val0_and_kind u32 // top 2 bits: MapperKind; low 30 bits: simple source / array list_start / merged mapper1
	val1          u32 // simple: target; array: list_len; merged: mapper2
	sources_mask  u64 // 64-bit bitset of source TypeIds (1<<(u32(tp)&63)); ~u64(0) if >64 or non-simple/function
}

@[inline]
pub fn make_mapper_data(kind MapperKind, val0 u32, val1 u32, sources_mask u64) MapperData {
	if _unlikely_(val0 > mapper_val0_mask || u32(kind) > 3) {
		panic('MapperData overflow: kind=${u32(kind)} val0=${val0}')
	}
	return MapperData{
		val0_and_kind: (u32(kind) << mapper_kind_shift) | val0
		val1:          val1
		sources_mask:  sources_mask
	}
}

@[inline]
pub fn (m MapperData) kind() MapperKind {
	return unsafe { MapperKind(m.val0_and_kind >> mapper_kind_shift) }
}

@[inline]
pub fn (m MapperData) val0() u32 {
	return m.val0_and_kind & mapper_val0_mask
}

@[inline]
pub fn (m MapperData) source() mem.TypeId {
	return mem.TypeId(m.val0_and_kind & mapper_val0_mask)
}

@[inline]
pub fn (m MapperData) target() mem.TypeId {
	return mem.TypeId(m.val1)
}

@[inline]
pub fn (m MapperData) list_start() u32 {
	return m.val0_and_kind & mapper_val0_mask
}

@[inline]
pub fn (m MapperData) list_len() u32 {
	return m.val1
}

@[inline]
pub fn (m MapperData) mapper1() MapperId {
	return MapperId(m.val0_and_kind & mapper_val0_mask)
}

@[inline]
pub fn (m MapperData) mapper2() MapperId {
	return MapperId(m.val1)
}

pub struct MapperPair {
pub:
	source mem.TypeId
	target mem.TypeId
}

// Per-symbol checker links (stored outside BoundFile/SourceFileData!)
pub struct SymbolLinks {
pub mut:
	resolved_type       mem.TypeId
	declared_type       mem.TypeId
	write_type          mem.TypeId
	type_params_start   u32
	type_params_len     u32
	resolved_alias      GlobalSymbolId
	type_only_decl      mem.NodeId
	is_checked          bool
	is_resolving        bool
	type_params_cached  bool
	has_definite_assign bool
	referenced_value    bool
	is_constructor_prop bool
}

// Extended diagnostics statistics matching SPEC.md §7.2
pub struct CheckerStats {
pub mut:
	identifiers               u64
	symbols                   u64
	types                     u64
	instantiations            u64
	assignability_cache_size  u64
	identity_cache_size       u64
	subtype_cache_size        u64
	strict_subtype_cache_size u64
	comparable_cache_size     u64
	files_checked             u64
	rechecked_alone_files     u64
	parts_helped              u64
	check_time_ns             u64
}

// ============================================================================
// TypeFlag & Helper Predicates
// ============================================================================

@[inline]
pub fn is_literal_type(flags TypeFlags) bool {
	return (flags & tf_literal) != 0
}

@[inline]
pub fn is_unit_type(flags TypeFlags) bool {
	return (flags & tf_unit) != 0
}

@[inline]
pub fn is_nullable_type(flags TypeFlags) bool {
	return (flags & tf_nullable) != 0
}

@[inline]
pub fn is_union_or_intersection(flags TypeFlags) bool {
	return (flags & tf_union_or_intersection) != 0
}

@[inline]
pub fn is_object_type(flags TypeFlags) bool {
	return (flags & tf_object) != 0
}

@[inline]
pub fn is_instantiable_type(flags TypeFlags) bool {
	return (flags & tf_instantiable) != 0
}

@[inline]
pub fn is_type_variable(flags TypeFlags) bool {
	return (flags & tf_type_variable) != 0
}

@[inline]
pub fn get_object_flags(t &TypeData) ObjectFlags {
	if (t.flags & tf_object_flags_type) != 0 {
		return t.object_flags
	}
	return of_none
}

pub fn new_property_info(name mem.AtomId, ty mem.TypeId) PropertyInfo {
	return PropertyInfo{
		name_atom: name
		prop_type: ty
	}
}

pub fn new_signature_param(name mem.AtomId, ty mem.TypeId, optional bool, rest bool) SignatureParam {
	return SignatureParam{
		name_atom:   name
		param_type:  ty
		is_optional: optional
		is_rest:     rest
	}
}

pub fn make_visibility_modifier_flags(sf &ast.SourceFileData, decl mem.NodeId) ast.ModifierFlags {
	return binder.get_combined_modifier_flags(sf, decl)
}

@[inline]
fn empty_view[T]() []T {
	return unsafe {
		array{
			data:         nil
			len:          0
			cap:          0
			element_size: int(sizeof(T))
			flags:        .noscan_data | .is_slice
		}
	}
}

@[inline]
fn ptr_view[T](ptr &T, n int) []T {
	if n <= 0 || isnil(ptr) {
		return empty_view[T]()
	}
	return unsafe {
		array{
			data:         voidptr(ptr)
			len:          n
			cap:          n
			element_size: int(sizeof(T))
			flags:        .noscan_data | .is_slice
		}
	}
}
