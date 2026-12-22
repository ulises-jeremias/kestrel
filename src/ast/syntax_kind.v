module ast

// Exact TypeScript 7 SyntaxKind enum (matching microsoft/typescript-go internal/ast/kind_generated.go).
pub enum SyntaxKind as u16 {
	unknown                                    = 0
	end_of_file                                = 1
	single_line_comment_trivia                 = 2
	multi_line_comment_trivia                  = 3
	new_line_trivia                            = 4
	whitespace_trivia                          = 5
	conflict_marker_trivia                     = 6
	non_text_file_marker_trivia                = 7
	numeric_literal                            = 8
	big_int_literal                            = 9
	string_literal                             = 10
	jsx_text                                   = 11
	jsx_text_all_white_spaces                  = 12
	regular_expression_literal                 = 13
	no_substitution_template_literal           = 14
	// Pseudo-literals
	template_head                              = 15
	template_middle                            = 16
	template_tail                              = 17
	// Punctuation
	open_brace_token                           = 18
	close_brace_token                          = 19
	open_paren_token                           = 20
	close_paren_token                          = 21
	open_bracket_token                         = 22
	close_bracket_token                        = 23
	dot_token                                  = 24
	dot_dot_dot_token                          = 25
	semicolon_token                            = 26
	comma_token                                = 27
	question_dot_token                         = 28
	less_than_token                            = 29
	less_than_slash_token                      = 30
	greater_than_token                         = 31
	less_than_equals_token                     = 32
	greater_than_equals_token                  = 33
	equals_equals_token                        = 34
	exclamation_equals_token                   = 35
	equals_equals_equals_token                 = 36
	exclamation_equals_equals_token            = 37
	equals_greater_than_token                  = 38
	plus_token                                 = 39
	minus_token                                = 40
	asterisk_token                             = 41
	asterisk_asterisk_token                    = 42
	slash_token                                = 43
	percent_token                              = 44
	plus_plus_token                            = 45
	minus_minus_token                          = 46
	less_than_less_than_token                  = 47
	greater_than_greater_than_token            = 48
	greater_than_greater_than_greater_than_token = 49
	ampersand_token                            = 50
	bar_token                                  = 51
	caret_token                                = 52
	exclamation_token                          = 53
	tilde_token                                = 54
	ampersand_ampersand_token                  = 55
	bar_bar_token                              = 56
	question_token                             = 57
	colon_token                                = 58
	at_token                                   = 59
	question_question_token                    = 60
	backtick_token                             = 61
	hash_token                                 = 62
	// Assignments
	equals_token                               = 63
	plus_equals_token                          = 64
	minus_equals_token                         = 65
	asterisk_equals_token                      = 66
	asterisk_asterisk_equals_token             = 67
	slash_equals_token                         = 68
	percent_equals_token                       = 69
	less_than_less_than_equals_token           = 70
	greater_than_greater_than_equals_token     = 71
	greater_than_greater_than_greater_than_equals_token = 72
	ampersand_equals_token                     = 73
	bar_equals_token                           = 74
	bar_bar_equals_token                       = 75
	ampersand_ampersand_equals_token           = 76
	question_question_equals_token             = 77
	caret_equals_token                         = 78
	// Identifiers and PrivateIdentifier
	identifier                                 = 79
	private_identifier                         = 80
	jsdoc_comment_text_token                   = 81
	// Reserved words
	break_keyword                              = 82
	case_keyword                               = 83
	catch_keyword                              = 84
	class_keyword                              = 85
	const_keyword                              = 86
	continue_keyword                           = 87
	debugger_keyword                           = 88
	default_keyword                            = 89
	delete_keyword                             = 90
	do_keyword                                 = 91
	else_keyword                               = 92
	enum_keyword                               = 93
	export_keyword                             = 94
	extends_keyword                            = 95
	false_keyword                              = 96
	finally_keyword                            = 97
	for_keyword                                = 98
	function_keyword                           = 99
	if_keyword                                 = 100
	import_keyword                             = 101
	in_keyword                                 = 102
	instance_of_keyword                        = 103
	new_keyword                                = 104
	null_keyword                               = 105
	return_keyword                             = 106
	super_keyword                              = 107
	switch_keyword                             = 108
	this_keyword                               = 109
	throw_keyword                              = 110
	true_keyword                               = 111
	try_keyword                                = 112
	type_of_keyword                            = 113
	var_keyword                                = 114
	void_keyword                               = 115
	while_keyword                              = 116
	with_keyword                               = 117
	// Strict mode reserved words
	implements_keyword                         = 118
	interface_keyword                          = 119
	let_keyword                                = 120
	package_keyword                            = 121
	private_keyword                            = 122
	protected_keyword                          = 123
	public_keyword                             = 124
	static_keyword                             = 125
	yield_keyword                              = 126
	// Contextual keywords
	abstract_keyword                           = 127
	accessor_keyword                           = 128
	as_keyword                                 = 129
	asserts_keyword                            = 130
	assert_keyword                             = 131
	any_keyword                                = 132
	async_keyword                              = 133
	await_keyword                              = 134
	boolean_keyword                            = 135
	constructor_keyword                        = 136
	declare_keyword                            = 137
	get_keyword                                = 138
	immediate_keyword                          = 139
	infer_keyword                              = 140
	intrinsic_keyword                          = 141
	is_keyword                                 = 142
	key_of_keyword                             = 143
	module_keyword                             = 144
	namespace_keyword                          = 145
	never_keyword                              = 146
	out_keyword                                = 147
	readonly_keyword                           = 148
	require_keyword                            = 149
	number_keyword                             = 150
	object_keyword                             = 151
	satisfies_keyword                          = 152
	set_keyword                                = 153
	string_keyword                             = 154
	symbol_keyword                             = 155
	type_keyword                               = 156
	undefined_keyword                          = 157
	unique_keyword                             = 158
	unknown_keyword                            = 159
	using_keyword                              = 160
	from_keyword                               = 161
	global_keyword                             = 162
	big_int_keyword                            = 163
	override_keyword                           = 164
	of_keyword                                 = 165
	defer_keyword                              = 166
	// Parse tree nodes
	// Names
	qualified_name                             = 167
	computed_property_name                     = 168
	// Signature elements
	type_parameter                             = 169
	parameter                                  = 170
	decorator                                  = 171
	// TypeMember
	property_signature                         = 172
	property_declaration                       = 173
	method_signature                           = 174
	method_declaration                         = 175
	class_static_block_declaration             = 176
	constructor                                = 177
	get_accessor                               = 178
	set_accessor                               = 179
	call_signature                             = 180
	construct_signature                        = 181
	index_signature                            = 182
	// Type
	type_predicate                             = 183
	type_reference                             = 184
	function_type                              = 185
	constructor_type                           = 186
	type_query                                 = 187
	type_literal                               = 188
	array_type                                 = 189
	tuple_type                                 = 190
	optional_type                              = 191
	rest_type                                  = 192
	union_type                                 = 193
	intersection_type                          = 194
	conditional_type                           = 195
	infer_type                                 = 196
	parenthesized_type                         = 197
	this_type                                  = 198
	type_operator                              = 199
	indexed_access_type                        = 200
	mapped_type                                = 201
	literal_type                               = 202
	named_tuple_member                         = 203
	template_literal_type                      = 204
	template_literal_type_span                 = 205
	import_type                                = 206
	// Binding patterns
	object_binding_pattern                     = 207
	array_binding_pattern                      = 208
	binding_element                            = 209
	// Expression
	array_literal_expression                   = 210
	object_literal_expression                  = 211
	property_access_expression                 = 212
	element_access_expression                  = 213
	call_expression                            = 214
	new_expression                             = 215
	tagged_template_expression                 = 216
	type_assertion_expression                  = 217
	parenthesized_expression                   = 218
	function_expression                        = 219
	arrow_function                             = 220
	delete_expression                          = 221
	type_of_expression                         = 222
	void_expression                            = 223
	await_expression                           = 224
	prefix_unary_expression                    = 225
	postfix_unary_expression                   = 226
	binary_expression                          = 227
	conditional_expression                     = 228
	template_expression                        = 229
	yield_expression                           = 230
	spread_element                             = 231
	class_expression                           = 232
	omitted_expression                         = 233
	expression_with_type_arguments             = 234
	as_expression                              = 235
	non_null_expression                        = 236
	meta_property                              = 237
	synthetic_expression                       = 238
	satisfies_expression                       = 239
	// Misc
	template_span                              = 240
	semicolon_class_element                    = 241
	// Element
	block                                      = 242
	empty_statement                            = 243
	variable_statement                         = 244
	expression_statement                       = 245
	if_statement                               = 246
	do_statement                               = 247
	while_statement                            = 248
	for_statement                              = 249
	for_in_statement                           = 250
	for_of_statement                           = 251
	continue_statement                         = 252
	break_statement                            = 253
	return_statement                           = 254
	with_statement                             = 255
	switch_statement                           = 256
	labeled_statement                          = 257
	throw_statement                            = 258
	try_statement                              = 259
	debugger_statement                         = 260
	variable_declaration                       = 261
	variable_declaration_list                  = 262
	function_declaration                       = 263
	class_declaration                          = 264
	interface_declaration                      = 265
	type_alias_declaration                     = 266
	enum_declaration                           = 267
	module_declaration                         = 268
	module_block                               = 269
	case_block                                 = 270
	namespace_export_declaration               = 271
	import_equals_declaration                  = 272
	import_declaration                         = 273
	import_clause                              = 274
	namespace_import                           = 275
	named_imports                              = 276
	import_specifier                           = 277
	export_assignment                          = 278
	export_declaration                         = 279
	named_exports                              = 280
	namespace_export                           = 281
	export_specifier                           = 282
	missing_declaration                        = 283
	// Module references
	external_module_reference                  = 284
	// JSX
	jsx_element                                = 285
	jsx_self_closing_element                   = 286
	jsx_opening_element                        = 287
	jsx_closing_element                        = 288
	jsx_fragment                               = 289
	jsx_opening_fragment                       = 290
	jsx_closing_fragment                       = 291
	jsx_attribute                              = 292
	jsx_attributes                             = 293
	jsx_spread_attribute                       = 294
	jsx_expression                             = 295
	jsx_namespaced_name                        = 296
	// Clauses
	case_clause                                = 297
	default_clause                             = 298
	heritage_clause                            = 299
	catch_clause                               = 300
	// Import attributes
	import_attributes                          = 301
	import_attribute                           = 302
	// Property assignments
	property_assignment                        = 303
	shorthand_property_assignment              = 304
	spread_assignment                          = 305
	// Enum
	enum_member                                = 306
	// Top-level nodes
	source_file                                = 307
	// JSDoc nodes
	jsdoc_type_expression                      = 308
	jsdoc_name_reference                       = 309
	jsdoc_all_type                             = 310
	jsdoc_nullable_type                        = 311
	jsdoc_non_nullable_type                    = 312
	jsdoc_optional_type                        = 313
	jsdoc_variadic_type                        = 314
	jsdoc                                      = 315
	jsdoc_text                                 = 316
	jsdoc_type_literal                         = 317
	jsdoc_signature                            = 318
	jsdoc_link                                 = 319
	jsdoc_link_code                            = 320
	jsdoc_link_plain                           = 321
	jsdoc_unknown_tag                          = 322
	jsdoc_augments_tag                         = 323
	jsdoc_implements_tag                       = 324
	jsdoc_deprecated_tag                       = 325
	jsdoc_public_tag                           = 326
	jsdoc_private_tag                          = 327
	jsdoc_protected_tag                        = 328
	jsdoc_readonly_tag                         = 329
	jsdoc_override_tag                         = 330
	jsdoc_callback_tag                         = 331
	jsdoc_overload_tag                         = 332
	jsdoc_parameter_tag                        = 333
	jsdoc_return_tag                           = 334
	jsdoc_this_tag                             = 335
	jsdoc_type_tag                             = 336
	jsdoc_template_tag                         = 337
	jsdoc_typedef_tag                          = 338
	jsdoc_see_tag                              = 339
	jsdoc_property_tag                         = 340
	jsdoc_throws_tag                           = 341
	jsdoc_satisfies_tag                        = 342
	jsdoc_import_tag                           = 343
	// Synthesized list
	syntax_list                                = 344
	// Reparsed JS nodes
	js_type_alias_declaration                  = 345
	js_import_declaration                      = 346
	// Transformation nodes
	not_emitted_statement                      = 347
	partially_emitted_expression               = 348
	synthetic_reference_expression             = 349
	not_emitted_type_element                   = 350
}

pub const syntax_kind_count = 351

pub const kind_first_assignment = SyntaxKind.equals_token
pub const kind_last_assignment = SyntaxKind.caret_equals_token
pub const kind_first_compound_assignment = SyntaxKind.plus_equals_token
pub const kind_last_compound_assignment = SyntaxKind.caret_equals_token
pub const kind_first_reserved_word = SyntaxKind.break_keyword
pub const kind_last_reserved_word = SyntaxKind.with_keyword
pub const kind_first_keyword = SyntaxKind.break_keyword
pub const kind_last_keyword = SyntaxKind.defer_keyword
pub const kind_first_future_reserved_word = SyntaxKind.implements_keyword
pub const kind_last_future_reserved_word = SyntaxKind.yield_keyword
pub const kind_first_type_node = SyntaxKind.type_predicate
pub const kind_last_type_node = SyntaxKind.import_type
pub const kind_first_punctuation = SyntaxKind.open_brace_token
pub const kind_last_punctuation = SyntaxKind.caret_equals_token
pub const kind_first_token = SyntaxKind.unknown
pub const kind_last_token = SyntaxKind.defer_keyword
pub const kind_first_literal_token = SyntaxKind.numeric_literal
pub const kind_last_literal_token = SyntaxKind.no_substitution_template_literal
pub const kind_first_template_token = SyntaxKind.no_substitution_template_literal
pub const kind_last_template_token = SyntaxKind.template_tail
pub const kind_first_binary_operator = SyntaxKind.less_than_token
pub const kind_last_binary_operator = SyntaxKind.caret_equals_token
pub const kind_first_statement = SyntaxKind.variable_statement
pub const kind_last_statement = SyntaxKind.debugger_statement
pub const kind_first_node = SyntaxKind.qualified_name
pub const kind_first_jsdoc_node = SyntaxKind.jsdoc_type_expression
pub const kind_last_jsdoc_node = SyntaxKind.jsdoc_import_tag
pub const kind_first_jsdoc_tag_node = SyntaxKind.jsdoc_unknown_tag
pub const kind_last_jsdoc_tag_node = SyntaxKind.jsdoc_import_tag
pub const kind_first_contextual_keyword = SyntaxKind.abstract_keyword
pub const kind_last_contextual_keyword = SyntaxKind.defer_keyword
pub const kind_last_unary_operator = SyntaxKind.tilde_token
pub const kind_first_trivia_token = SyntaxKind.single_line_comment_trivia
pub const kind_last_trivia_token = SyntaxKind.conflict_marker_trivia

@[inline]
pub fn is_token_kind(kind SyntaxKind) bool {
	return u16(kind) <= u16(kind_last_token)
}

@[inline]
pub fn is_trivia_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_trivia_token) && k <= u16(kind_last_trivia_token)
}

@[inline]
pub fn is_keyword_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_keyword) && k <= u16(kind_last_keyword)
}

@[inline]
pub fn is_reserved_word_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_reserved_word) && k <= u16(kind_last_reserved_word)
}

@[inline]
pub fn is_strict_mode_reserved_word_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_future_reserved_word) && k <= u16(kind_last_future_reserved_word)
}

@[inline]
pub fn is_contextual_keyword_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_contextual_keyword) && k <= u16(kind_last_contextual_keyword)
}

@[inline]
pub fn is_string_text_or_keywords(kind SyntaxKind) bool {
	return kind == .identifier || is_keyword_kind(kind)
}

@[inline]
pub fn is_assignment_operator_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_assignment) && k <= u16(kind_last_assignment)
}

@[inline]
pub fn is_binary_operator_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_binary_operator) && k <= u16(kind_last_binary_operator)
}

@[inline]
pub fn is_compound_assignment_operator_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_compound_assignment) && k <= u16(kind_last_compound_assignment)
}

@[inline]
pub fn is_logical_or_coalescing_assignment_operator_kind(kind SyntaxKind) bool {
	return kind == .ampersand_ampersand_equals_token || kind == .bar_bar_equals_token
		|| kind == .question_question_equals_token
}

@[inline]
pub fn is_literal_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_literal_token) && k <= u16(kind_last_literal_token)
}

@[inline]
pub fn is_template_token_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_template_token) && k <= u16(kind_last_template_token)
}

@[inline]
pub fn is_type_node_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_type_node) && k <= u16(kind_last_type_node)
}

@[inline]
pub fn is_jsdoc_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_jsdoc_node) && k <= u16(kind_last_jsdoc_node)
}

@[inline]
pub fn is_jsdoc_tag_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_jsdoc_tag_node) && k <= u16(kind_last_jsdoc_tag_node)
}

@[inline]
pub fn is_punctuation_kind(kind SyntaxKind) bool {
	k := u16(kind)
	return k >= u16(kind_first_punctuation) && k <= u16(kind_last_punctuation)
}

@[inline]
pub fn is_modifier_kind(kind SyntaxKind) bool {
	return match kind {
		.abstract_keyword, .accessor_keyword, .async_keyword, .const_keyword, .declare_keyword,
		.default_keyword, .export_keyword, .in_keyword, .private_keyword, .protected_keyword,
		.public_keyword, .readonly_keyword, .out_keyword, .override_keyword, .static_keyword {
			true
		}
		else {
			false
		}
	}
}

@[inline]
pub fn is_parameter_property_modifier_kind(kind SyntaxKind) bool {
	return kind == .private_keyword || kind == .protected_keyword || kind == .public_keyword
		|| kind == .readonly_keyword || kind == .override_keyword
}

@[inline]
pub fn is_class_member_modifier_kind(kind SyntaxKind) bool {
	return kind == .abstract_keyword || kind == .accessor_keyword || kind == .async_keyword
		|| kind == .override_keyword || kind == .private_keyword || kind == .protected_keyword
		|| kind == .public_keyword || kind == .readonly_keyword || kind == .static_keyword
}

@[inline]
pub fn is_keyword_type_kind(kind SyntaxKind) bool {
	return match kind {
		.any_keyword, .big_int_keyword, .boolean_keyword, .intrinsic_keyword, .never_keyword,
		.number_keyword, .object_keyword, .string_keyword, .symbol_keyword, .undefined_keyword,
		.unknown_keyword, .void_keyword {
			true
		}
		else {
			false
		}
	}
}

@[inline]
pub fn is_prefix_unary_operator_kind(kind SyntaxKind) bool {
	return kind == .plus_token || kind == .minus_token || kind == .tilde_token
		|| kind == .exclamation_token || kind == .plus_plus_token || kind == .minus_minus_token
}

@[inline]
pub fn is_postfix_unary_operator_kind(kind SyntaxKind) bool {
	return kind == .plus_plus_token || kind == .minus_minus_token
}

@[inline]
pub fn is_function_like_declaration_kind(kind SyntaxKind) bool {
	return match kind {
		.function_declaration, .method_declaration, .constructor, .get_accessor, .set_accessor,
		.function_expression, .arrow_function {
			true
		}
		else {
			false
		}
	}
}

@[inline]
pub fn is_function_like_kind(kind SyntaxKind) bool {
	if is_function_like_declaration_kind(kind) {
		return true
	}
	return match kind {
		.method_signature, .call_signature, .construct_signature, .index_signature,
		.function_type, .constructor_type {
			true
		}
		else {
			false
		}
	}
}

@[inline]
pub fn is_declaration_kind(kind SyntaxKind) bool {
	return match kind {
		.arrow_function, .binding_element, .class_declaration, .class_expression, .constructor,
		.enum_declaration, .enum_member, .export_specifier, .function_declaration,
		.function_expression, .get_accessor, .import_clause, .import_equals_declaration,
		.import_specifier, .interface_declaration, .jsx_attribute, .method_declaration,
		.method_signature, .missing_declaration, .module_declaration, .namespace_export_declaration,
		.namespace_import, .namespace_export, .parameter, .property_assignment,
		.property_declaration, .property_signature, .set_accessor, .shorthand_property_assignment,
		.type_alias_declaration, .type_parameter, .variable_declaration, .binary_expression,
		.call_expression, .property_access_expression, .element_access_expression,
		.jsdoc_typedef_tag, .jsdoc_callback_tag, .jsdoc_property_tag, .jsdoc_parameter_tag,
		.js_type_alias_declaration, .js_import_declaration, .mapped_type, .infer_type,
		.call_signature, .construct_signature, .index_signature, .type_literal,
		.function_type, .constructor_type, .named_tuple_member, .object_literal_expression,
		.source_file {
			true
		}
		else {
			false
		}
	}
}

@[inline]
pub fn token_to_string(kind SyntaxKind) string {
	return match kind {
		.open_brace_token { '{' }
		.close_brace_token { '}' }
		.open_paren_token { '(' }
		.close_paren_token { ')' }
		.open_bracket_token { '[' }
		.close_bracket_token { ']' }
		.dot_token { '.' }
		.dot_dot_dot_token { '...' }
		.semicolon_token { ';' }
		.comma_token { ',' }
		.question_dot_token { '?.' }
		.less_than_token { '<' }
		.less_than_slash_token { '</' }
		.greater_than_token { '>' }
		.less_than_equals_token { '<=' }
		.greater_than_equals_token { '>=' }
		.equals_equals_token { '==' }
		.exclamation_equals_token { '!=' }
		.equals_equals_equals_token { '===' }
		.exclamation_equals_equals_token { '!==' }
		.equals_greater_than_token { '=>' }
		.plus_token { '+' }
		.minus_token { '-' }
		.asterisk_token { '*' }
		.asterisk_asterisk_token { '**' }
		.slash_token { '/' }
		.percent_token { '%' }
		.plus_plus_token { '++' }
		.minus_minus_token { '--' }
		.less_than_less_than_token { '<<' }
		.greater_than_greater_than_token { '>>' }
		.greater_than_greater_than_greater_than_token { '>>>' }
		.ampersand_token { '&' }
		.bar_token { '|' }
		.caret_token { '^' }
		.exclamation_token { '!' }
		.tilde_token { '~' }
		.ampersand_ampersand_token { '&&' }
		.bar_bar_token { '||' }
		.question_token { '?' }
		.colon_token { ':' }
		.at_token { '@' }
		.question_question_token { '??' }
		.backtick_token { '`' }
		.hash_token { '#' }
		.equals_token { '=' }
		.plus_equals_token { '+=' }
		.minus_equals_token { '-=' }
		.asterisk_equals_token { '*=' }
		.asterisk_asterisk_equals_token { '**=' }
		.slash_equals_token { '/=' }
		.percent_equals_token { '%=' }
		.less_than_less_than_equals_token { '<<=' }
		.greater_than_greater_than_equals_token { '>>=' }
		.greater_than_greater_than_greater_than_equals_token { '>>>=' }
		.ampersand_equals_token { '&=' }
		.bar_equals_token { '|=' }
		.bar_bar_equals_token { '||=' }
		.ampersand_ampersand_equals_token { '&&=' }
		.question_question_equals_token { '??=' }
		.caret_equals_token { '^=' }
		.break_keyword { 'break' }
		.case_keyword { 'case' }
		.catch_keyword { 'catch' }
		.class_keyword { 'class' }
		.const_keyword { 'const' }
		.continue_keyword { 'continue' }
		.debugger_keyword { 'debugger' }
		.default_keyword { 'default' }
		.delete_keyword { 'delete' }
		.do_keyword { 'do' }
		.else_keyword { 'else' }
		.enum_keyword { 'enum' }
		.export_keyword { 'export' }
		.extends_keyword { 'extends' }
		.false_keyword { 'false' }
		.finally_keyword { 'finally' }
		.for_keyword { 'for' }
		.function_keyword { 'function' }
		.if_keyword { 'if' }
		.import_keyword { 'import' }
		.in_keyword { 'in' }
		.instance_of_keyword { 'instanceof' }
		.new_keyword { 'new' }
		.null_keyword { 'null' }
		.return_keyword { 'return' }
		.super_keyword { 'super' }
		.switch_keyword { 'switch' }
		.this_keyword { 'this' }
		.throw_keyword { 'throw' }
		.true_keyword { 'true' }
		.try_keyword { 'try' }
		.type_of_keyword { 'typeof' }
		.var_keyword { 'var' }
		.void_keyword { 'void' }
		.while_keyword { 'while' }
		.with_keyword { 'with' }
		.implements_keyword { 'implements' }
		.interface_keyword { 'interface' }
		.let_keyword { 'let' }
		.package_keyword { 'package' }
		.private_keyword { 'private' }
		.protected_keyword { 'protected' }
		.public_keyword { 'public' }
		.static_keyword { 'static' }
		.yield_keyword { 'yield' }
		.abstract_keyword { 'abstract' }
		.accessor_keyword { 'accessor' }
		.as_keyword { 'as' }
		.asserts_keyword { 'asserts' }
		.assert_keyword { 'assert' }
		.any_keyword { 'any' }
		.async_keyword { 'async' }
		.await_keyword { 'await' }
		.boolean_keyword { 'boolean' }
		.constructor_keyword { 'constructor' }
		.declare_keyword { 'declare' }
		.get_keyword { 'get' }
		.immediate_keyword { 'immediate' }
		.infer_keyword { 'infer' }
		.intrinsic_keyword { 'intrinsic' }
		.is_keyword { 'is' }
		.key_of_keyword { 'keyof' }
		.module_keyword { 'module' }
		.namespace_keyword { 'namespace' }
		.never_keyword { 'never' }
		.out_keyword { 'out' }
		.readonly_keyword { 'readonly' }
		.require_keyword { 'require' }
		.number_keyword { 'number' }
		.object_keyword { 'object' }
		.satisfies_keyword { 'satisfies' }
		.set_keyword { 'set' }
		.string_keyword { 'string' }
		.symbol_keyword { 'symbol' }
		.type_keyword { 'type' }
		.undefined_keyword { 'undefined' }
		.unique_keyword { 'unique' }
		.unknown_keyword { 'unknown' }
		.using_keyword { 'using' }
		.from_keyword { 'from' }
		.global_keyword { 'global' }
		.big_int_keyword { 'bigint' }
		.override_keyword { 'override' }
		.of_keyword { 'of' }
		.defer_keyword { 'defer' }
		else { '' }
	}
}

@[_allow_multiple_values]
pub enum OperatorPrecedence as int {
	comma            = 0
	spread           = 1
	yield            = 2
	assignment       = 3
	conditional      = 4
	coalesce         = 5
	logical_or       = 6
	logical_and      = 7
	bitwise_or       = 8
	bitwise_xor      = 9
	bitwise_and      = 10
	equality         = 11
	relational       = 12
	shift            = 13
	additive         = 14
	multiplicative   = 15
	exponentiation   = 16
	unary            = 17
	update           = 18
	left_hand_side   = 19
	optional_chain   = 20
	member           = 21
	primary          = 22
	lowest           = 0
	highest          = 22
	invalid          = -1
}

@[inline]
pub fn get_binary_operator_precedence(kind SyntaxKind) OperatorPrecedence {
	return match kind {
		.question_question_token {
			.coalesce
		}
		.bar_bar_token {
			.logical_or
		}
		.ampersand_ampersand_token {
			.logical_and
		}
		.bar_token {
			.bitwise_or
		}
		.caret_token {
			.bitwise_xor
		}
		.ampersand_token {
			.bitwise_and
		}
		.equals_equals_token, .exclamation_equals_token, .equals_equals_equals_token,
		.exclamation_equals_equals_token {
			.equality
		}
		.less_than_token, .greater_than_token, .less_than_equals_token,
		.greater_than_equals_token, .instance_of_keyword, .in_keyword, .as_keyword,
		.satisfies_keyword {
			.relational
		}
		.less_than_less_than_token, .greater_than_greater_than_token,
		.greater_than_greater_than_greater_than_token {
			.shift
		}
		.plus_token, .minus_token {
			.additive
		}
		.asterisk_token, .slash_token, .percent_token {
			.multiplicative
		}
		.asterisk_asterisk_token {
			.exponentiation
		}
		else {
			if is_assignment_operator_kind(kind) {
				OperatorPrecedence.assignment
			} else if kind == .comma_token {
				OperatorPrecedence.comma
			} else {
				OperatorPrecedence.invalid
			}
		}
	}
}
