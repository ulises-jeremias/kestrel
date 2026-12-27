module ast

// ============================================================================
// NodeFlags (matching microsoft/typescript-go internal/ast/nodeflags.go)
// ============================================================================

pub type NodeFlags = u32

pub const nf_none = u32(0)
pub const nf_let = u32(1) << 0
pub const nf_const = u32(1) << 1
pub const nf_using = u32(1) << 2
pub const nf_reparsed = u32(1) << 3
pub const nf_synthesized = u32(1) << 4
pub const nf_optional_chain = u32(1) << 5
pub const nf_export_context = u32(1) << 6
pub const nf_contains_this = u32(1) << 7
pub const nf_has_implicit_return = u32(1) << 8
pub const nf_has_explicit_return = u32(1) << 9
pub const nf_disallow_in_context = u32(1) << 10
pub const nf_yield_context = u32(1) << 11
pub const nf_decorator_context = u32(1) << 12
pub const nf_await_context = u32(1) << 13
pub const nf_disallow_conditional_types_context = u32(1) << 14
pub const nf_this_node_has_error = u32(1) << 15
pub const nf_java_script_file = u32(1) << 16
pub const nf_this_node_or_any_sub_nodes_has_error = u32(1) << 17
pub const nf_has_async_functions = u32(1) << 18
pub const nf_possibly_contains_dynamic_import = u32(1) << 19
pub const nf_possibly_contains_import_meta = u32(1) << 20
pub const nf_has_jsdoc = u32(1) << 21
pub const nf_jsdoc = u32(1) << 22
pub const nf_ambient = u32(1) << 23
pub const nf_in_with_statement = u32(1) << 24
pub const nf_json_file = u32(1) << 25
pub const nf_possibly_contains_deprecated_tag = u32(1) << 26
pub const nf_unreachable = u32(1) << 27
pub const nf_reparser_transformed_literal = u32(1) << 28
pub const nf_optional_question = u32(1) << 29
pub const nf_identifier_has_unicode_escape = u32(1) << 30

pub const nf_block_scoped = nf_let | nf_const | nf_using
pub const nf_constant = nf_const | nf_using
pub const nf_await_using = nf_const | nf_using
pub const nf_reachability_check_flags = nf_has_implicit_return | nf_has_explicit_return
pub const nf_reachability_and_emit_flags = nf_reachability_check_flags | nf_has_async_functions
pub const nf_context_flags = nf_disallow_in_context | nf_disallow_conditional_types_context | nf_yield_context | nf_decorator_context | nf_await_context | nf_java_script_file | nf_in_with_statement | nf_ambient
pub const nf_type_excludes_flags = nf_yield_context | nf_await_context
pub const nf_permanently_set_incremental_flags = nf_possibly_contains_dynamic_import | nf_possibly_contains_import_meta
pub const nf_identifier_has_extended_unicode_escape = nf_contains_this
pub const nf_identifier_is_in_jsdoc_namespace = nf_has_async_functions
pub const nf_nested_namespace = nf_optional_chain

// ============================================================================
// ModifierFlags (matching microsoft/typescript-go internal/ast/modifierflags.go)
// ============================================================================

pub type ModifierFlags = u32

pub const mf_none = u32(0)
pub const mf_public = u32(1) << 0
pub const mf_private = u32(1) << 1
pub const mf_protected = u32(1) << 2
pub const mf_readonly = u32(1) << 3
pub const mf_override = u32(1) << 4
pub const mf_export = u32(1) << 5
pub const mf_abstract = u32(1) << 6
pub const mf_ambient = u32(1) << 7
pub const mf_static = u32(1) << 8
pub const mf_accessor = u32(1) << 9
pub const mf_async = u32(1) << 10
pub const mf_default = u32(1) << 11
pub const mf_const = u32(1) << 12
pub const mf_in = u32(1) << 13
pub const mf_out = u32(1) << 14
pub const mf_decorator = u32(1) << 15
pub const mf_deprecated = u32(1) << 16
pub const mf_jsdoc_public = u32(1) << 23
pub const mf_jsdoc_private = u32(1) << 24
pub const mf_jsdoc_protected = u32(1) << 25
pub const mf_jsdoc_readonly = u32(1) << 26
pub const mf_jsdoc_override = u32(1) << 27
pub const mf_has_computed_jsdoc_modifiers = u32(1) << 28
pub const mf_has_computed_flags = u32(1) << 29

pub const mf_syntactic_or_jsdoc_modifiers = mf_public | mf_private | mf_protected | mf_readonly | mf_override
pub const mf_syntactic_only_modifiers = mf_export | mf_ambient | mf_abstract | mf_static | mf_accessor | mf_async | mf_default | mf_const | mf_in | mf_out | mf_decorator
pub const mf_syntactic_modifiers = mf_syntactic_or_jsdoc_modifiers | mf_syntactic_only_modifiers
pub const mf_jsdoc_cache_only_modifiers = mf_jsdoc_public | mf_jsdoc_private | mf_jsdoc_protected | mf_jsdoc_readonly | mf_jsdoc_override
pub const mf_jsdoc_only_modifiers = mf_deprecated
pub const mf_non_cache_only_modifiers = mf_syntactic_or_jsdoc_modifiers | mf_syntactic_only_modifiers | mf_jsdoc_only_modifiers
pub const mf_accessibility_modifier = mf_public | mf_private | mf_protected
pub const mf_parameter_property_modifier = mf_accessibility_modifier | mf_readonly | mf_override
pub const mf_non_public_accessibility_modifier = mf_private | mf_protected
pub const mf_typescript_modifier = mf_ambient | mf_public | mf_private | mf_protected | mf_readonly | mf_abstract | mf_const | mf_override | mf_in | mf_out
pub const mf_export_default = mf_export | mf_default
pub const mf_all = mf_export | mf_ambient | mf_public | mf_private | mf_protected | mf_static | mf_readonly | mf_abstract | mf_accessor | mf_async | mf_default | mf_const | mf_deprecated | mf_override | mf_in | mf_out | mf_decorator
pub const mf_modifier = mf_all & ~mf_decorator
pub const mf_javascript = mf_export | mf_static | mf_accessor | mf_async | mf_default

@[inline]
pub fn modifier_to_flag(kind SyntaxKind) ModifierFlags {
	return match kind {
		.static_keyword { mf_static }
		.public_keyword { mf_public }
		.protected_keyword { mf_protected }
		.private_keyword { mf_private }
		.abstract_keyword { mf_abstract }
		.accessor_keyword { mf_accessor }
		.export_keyword { mf_export }
		.declare_keyword { mf_ambient }
		.const_keyword { mf_const }
		.default_keyword { mf_default }
		.async_keyword { mf_async }
		.readonly_keyword { mf_readonly }
		.override_keyword { mf_override }
		.in_keyword { mf_in }
		.out_keyword { mf_out }
		.decorator { mf_decorator }
		else { mf_none }
	}
}

// ============================================================================
// TransformFlags / SubtreeFacts (matching TS7 subtreefacts.go & TransformFlags)
// ============================================================================

pub type TransformFlags = u32
pub type SubtreeFacts = u32

pub const tf_none = u32(0)
pub const tf_contains_typescript = u32(1) << 0
pub const tf_contains_jsx = u32(1) << 1
pub const tf_contains_es_decorators = u32(1) << 2
pub const tf_contains_using = u32(1) << 3
pub const tf_contains_class_static_blocks = u32(1) << 4
pub const tf_contains_es_class_fields = u32(1) << 5
pub const tf_contains_logical_assignments = u32(1) << 6
pub const tf_contains_nullish_coalescing = u32(1) << 7
pub const tf_contains_optional_chaining = u32(1) << 8
pub const tf_contains_missing_catch_clause_variable = u32(1) << 9
pub const tf_contains_es_object_rest_or_spread = u32(1) << 10
pub const tf_contains_for_await_or_async_generator = u32(1) << 11
pub const tf_contains_any_await = u32(1) << 12
pub const tf_contains_exponentiation_operator = u32(1) << 13
pub const tf_contains_lexical_this = u32(1) << 14
pub const tf_contains_lexical_super = u32(1) << 15
pub const tf_contains_rest_or_spread = u32(1) << 16
pub const tf_contains_object_rest_or_spread = u32(1) << 17
pub const tf_contains_await = u32(1) << 18
pub const tf_contains_dynamic_import = u32(1) << 19
pub const tf_contains_class_fields = u32(1) << 20
pub const tf_contains_decorators = u32(1) << 21
pub const tf_contains_identifier = u32(1) << 22
pub const tf_contains_private_identifier_in_expression = u32(1) << 23
pub const tf_contains_invalid_template_escape = u32(1) << 24
pub const tf_subtree_facts_computed = u32(1) << 25

// ============================================================================
// TokenFlags (matching microsoft/typescript-go internal/ast/tokenflags.go)
// ============================================================================

pub type TokenFlags = u32

pub const tok_none = u32(0)
pub const tok_preceding_line_break = u32(1) << 0
pub const tok_preceding_jsdoc_comment = u32(1) << 1
pub const tok_unterminated = u32(1) << 2
pub const tok_extended_unicode_escape = u32(1) << 3
pub const tok_scientific = u32(1) << 4
pub const tok_octal = u32(1) << 5
pub const tok_hex_specifier = u32(1) << 6
pub const tok_binary_specifier = u32(1) << 7
pub const tok_octal_specifier = u32(1) << 8
pub const tok_contains_separator = u32(1) << 9
pub const tok_unicode_escape = u32(1) << 10
pub const tok_contains_invalid_escape = u32(1) << 11
pub const tok_hex_escape = u32(1) << 12
pub const tok_contains_leading_zero = u32(1) << 13
pub const tok_contains_invalid_separator = u32(1) << 14
pub const tok_preceding_jsdoc_leading_asterisks = u32(1) << 15
pub const tok_single_quote = u32(1) << 16
pub const tok_preceding_jsdoc_with_deprecated = u32(1) << 17
pub const tok_preceding_jsdoc_with_see_or_link = u32(1) << 18
pub const tok_has_escape = u32(1) << 19

pub const tok_binary_or_octal_specifier = tok_binary_specifier | tok_octal_specifier
pub const tok_with_specifier = tok_hex_specifier | tok_binary_or_octal_specifier
pub const tok_string_literal_flags = tok_unterminated | tok_hex_escape | tok_unicode_escape | tok_extended_unicode_escape | tok_contains_invalid_escape | tok_single_quote
pub const tok_numeric_literal_flags = tok_scientific | tok_octal | tok_contains_leading_zero | tok_with_specifier | tok_contains_separator | tok_contains_invalid_separator
pub const tok_template_literal_like_flags = tok_unterminated | tok_hex_escape | tok_unicode_escape | tok_extended_unicode_escape | tok_contains_invalid_escape
pub const tok_regular_expression_literal_flags = tok_unterminated
pub const tok_is_invalid = tok_octal | tok_contains_leading_zero | tok_contains_invalid_separator | tok_contains_invalid_escape

// ============================================================================
// ScriptKind, LanguageVariant, ScriptTarget, ModuleKind, ResolutionMode
// ============================================================================

pub enum ScriptKind as u8 {
	unknown  = 0
	js       = 1
	jsx      = 2
	ts       = 3
	tsx      = 4
	external = 5
	json     = 6
	deferred = 7
}

pub enum LanguageVariant as u8 {
	standard = 0
	jsx      = 1
}

@[inline]
pub fn get_language_variant(sk ScriptKind) LanguageVariant {
	return match sk {
		.jsx, .tsx { .jsx }
		else { .standard }
	}
}

pub fn script_kind_from_file_name(file_name string) ScriptKind {
	lower := file_name.to_lower()
	if lower.ends_with('.d.ts') || lower.ends_with('.d.mts') || lower.ends_with('.d.cts')
		|| lower.ends_with('.ts') || lower.ends_with('.mts') || lower.ends_with('.cts') {
		return .ts
	}
	if lower.ends_with('.tsx') {
		return .tsx
	}
	if lower.ends_with('.js') || lower.ends_with('.mjs') || lower.ends_with('.cjs') {
		return .js
	}
	if lower.ends_with('.jsx') {
		return .jsx
	}
	if lower.ends_with('.json') {
		return .json
	}
	return .unknown
}

pub enum ScriptTarget as u8 {
	none    = 0
	es5     = 1
	es2015  = 2
	es2016  = 3
	es2017  = 4
	es2018  = 5
	es2019  = 6
	es2020  = 7
	es2021  = 8
	es2022  = 9
	es2023  = 10
	es2024  = 11
	es2025  = 12
	es_next = 99
	json    = 100
}

pub enum ModuleKind as u16 {
	none      = 0
	commonjs  = 1
	amd       = 2
	umd       = 3
	system    = 4
	es2015    = 5
	es2020    = 6
	es2022    = 7
	es_next   = 99
	node16    = 100
	node18    = 101
	node20    = 102
	node_next = 199
	preserve  = 200
}

pub enum ResolutionMode as u8 {
	none     = 0
	commonjs = 1
	esm      = 2
}

pub enum CommentDirectiveKind as u8 {
	expect_error = 0
	ignore       = 1
}

pub enum FunctionFlags as u32 {
	normal          = 0
	generator       = 1
	async           = 2
	invalid         = 4
	async_generator = 3
}

// ============================================================================
// NodeBits (compact 8-bit boolean flags stored in NodeHeader.bits)
// ============================================================================

pub const nb_none = u8(0)
pub const nb_multi_line = u8(1) << 0
pub const nb_is_export_equals = u8(1) << 1
pub const nb_is_type_only = u8(1) << 2
pub const nb_is_type_of = u8(1) << 3
pub const nb_is_spread = u8(1) << 4
pub const nb_contains_only_trivia_white_spaces = u8(1) << 5
pub const nb_is_array_type = u8(1) << 6
pub const nb_is_bracketed = u8(1) << 7
