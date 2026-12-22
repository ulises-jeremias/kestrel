module scanner

import ast
import mem

fn scan_all_tokens(src string, variant ast.LanguageVariant) []ast.SyntaxKind {
	mut atoms := mem.new_atom_table()
	mut s := new_scanner(src, variant, .es_next, atoms)
	mut kinds := []ast.SyntaxKind{}
	for {
		k := s.scan()
		kinds << k
		if k == .end_of_file {
			break
		}
	}
	s.free()
	atoms.free()
	return kinds
}

fn test_keywords_and_first_dispatch() {
	src := 'const using accessor satisfies defer out override async await abstract interface type namespace'
	kinds := scan_all_tokens(src, .standard)
	assert kinds == [
		ast.SyntaxKind.const_keyword,
		.using_keyword,
		.accessor_keyword,
		.satisfies_keyword,
		.defer_keyword,
		.out_keyword,
		.override_keyword,
		.async_keyword,
		.await_keyword,
		.abstract_keyword,
		.interface_keyword,
		.type_keyword,
		.namespace_keyword,
		.end_of_file,
	]
}

fn test_punctuators_and_swar_comments() {
	src := '({[.,:;~@]}) // single line\n/** multi\n * @deprecated\n */\n=== !== ?? ??= ?. ?.5 ... **='
	mut atoms := mem.new_atom_table()
	mut s := new_scanner(src, .standard, .es_next, atoms)
	expected := [
		ast.SyntaxKind.open_paren_token,
		.open_brace_token,
		.open_bracket_token,
		.dot_token,
		.comma_token,
		.colon_token,
		.semicolon_token,
		.tilde_token,
		.at_token,
		.close_bracket_token,
		.close_brace_token,
		.close_paren_token,
		.equals_equals_equals_token,
		.exclamation_equals_equals_token,
		.question_question_token,
		.question_question_equals_token,
		.question_dot_token,
		.question_token,
		.numeric_literal,
		.dot_dot_dot_token,
		.asterisk_asterisk_equals_token,
		.end_of_file,
	]
	mut idx := 0
	for {
		k := s.scan()
		assert k == expected[idx]
		if k == .equals_equals_equals_token {
			assert s.has_preceding_line_break()
			assert s.has_preceding_jsdoc_comment()
			assert (s.token_flags() & ast.tok_preceding_jsdoc_with_deprecated) != 0
		}
		idx++
		if k == .end_of_file {
			break
		}
	}
	assert idx == expected.len
	s.free()
	atoms.free()
}

fn test_strings_templates_and_escapes() {
	src := '"hello" \'world\\n\\x41\\u0042\\u{43}\' `a\${1}b\${2}c` `plain`'
	mut atoms := mem.new_atom_table()
	mut s := new_scanner(src, .standard, .es_next, atoms)

	assert s.scan() == .string_literal
	assert s.token_value() == 'hello'
	assert (s.token_flags() & ast.tok_single_quote) == 0

	assert s.scan() == .string_literal
	assert s.token_value() == 'world\nABC'
	assert (s.token_flags() & ast.tok_single_quote) != 0
	assert (s.token_flags() & ast.tok_hex_escape) != 0
	assert (s.token_flags() & ast.tok_unicode_escape) != 0
	assert (s.token_flags() & ast.tok_extended_unicode_escape) != 0

	assert s.scan() == .template_head
	assert s.token_value() == 'a'
	assert s.scan() == .numeric_literal
	assert s.scan() == .close_brace_token
	assert s.re_scan_template_token(false) == .template_middle
	assert s.token_value() == 'b'
	assert s.scan() == .numeric_literal
	assert s.scan() == .close_brace_token
	assert s.re_scan_template_token(false) == .template_tail
	assert s.token_value() == 'c'

	assert s.scan() == .no_substitution_template_literal
	assert s.token_value() == 'plain'
	assert s.scan() == .end_of_file

	s.free()
	atoms.free()
}

fn test_numbers_bigints_and_separators() {
	src := '1_000_000 0xff_ff 0b1010_0101 0o77_7 42n 0xffn 1.5e-2'
	mut atoms := mem.new_atom_table()
	mut s := new_scanner(src, .standard, .es_next, atoms)

	assert s.scan() == .numeric_literal
	assert s.token_value() == '1000000'
	assert (s.token_flags() & ast.tok_contains_separator) != 0

	assert s.scan() == .numeric_literal
	assert s.token_value() == '65535'

	assert s.scan() == .numeric_literal
	assert s.token_value() == '165'

	assert s.scan() == .numeric_literal
	assert s.token_value() == '511'

	assert s.scan() == .big_int_literal
	assert s.token_value() == '42n'

	assert s.scan() == .big_int_literal
	assert s.token_value() == '0xffn'

	assert s.scan() == .numeric_literal
	assert s.token_value() == '1.5e-2'
	assert (s.token_flags() & ast.tok_scientific) != 0

	assert parse_pseudo_big_int('0xffn') == '255'
	assert parse_pseudo_big_int('0b1010n') == '10'
	assert js_number_from_string('0x10') == 16.0
	assert js_number_to_string(42.0) == '42'

	s.free()
	atoms.free()
}

fn test_unicode_private_ident_and_rescans() {
	src := 'αβγ #priv #\\u0061bc >> >= /a[/]b/gi'
	mut atoms := mem.new_atom_table()
	mut s := new_scanner(src, .standard, .es_next, atoms)

	assert s.scan() == .identifier
	assert s.token_value() == 'αβγ'

	assert s.scan() == .private_identifier
	assert s.token_value() == '#priv'

	assert s.scan() == .private_identifier
	assert s.token_value() == '#abc'

	assert s.scan() == .greater_than_greater_than_token
	assert s.re_scan_greater_token() == .greater_than_token
	assert s.scan() == .greater_than_token

	assert s.scan() == .greater_than_equals_token
	assert s.re_scan_greater_token() == .greater_than_token
	assert s.scan() == .equals_token

	assert s.scan() == .slash_token
	assert s.re_scan_slash_token(true) == .regular_expression_literal
	assert s.token_value() == '/a[/]b/gi'
	assert !s.is_unterminated()

	s.free()
	atoms.free()
}

fn test_jsx_and_directives() {
	src := '// @ts-expect-error\n<div data-id="abc">hello {x}</div>'
	mut atoms := mem.new_atom_table()
	mut s := new_scanner(src, .jsx, .es_next, atoms)

	assert s.scan() == .less_than_token
	assert s.state.comment_directives.len == 1
	assert s.state.comment_directives[0].kind == .expect_error

	assert s.scan() == .identifier
	assert s.token_value() == 'div'

	assert s.scan() == .identifier
	s.scan_jsx_identifier()
	assert s.token_value() == 'data-id'

	assert s.scan() == .equals_token
	assert s.scan_jsx_attribute_value() == .string_literal
	assert s.token_value() == 'abc'

	assert s.scan() == .greater_than_token
	assert s.scan_jsx_token(false) == .jsx_text
	assert s.token_value() == 'hello '

	assert s.scan_jsx_token(false) == .open_brace_token
	assert s.scan() == .identifier
	assert s.scan() == .close_brace_token
	assert s.scan_jsx_token(false) == .less_than_slash_token
	assert s.scan() == .identifier
	assert s.scan() == .greater_than_token

	s.free()
	atoms.free()
}

fn test_unicode_identifier_tables() {
	assert is_identifier_start(`a`)
	assert is_identifier_start(`$`)
	assert is_identifier_start(`_`)
	assert !is_identifier_start(`0`)
	assert is_identifier_start(0x03b1) // α
	assert is_identifier_part(0x200c, .standard) // ZWNJ
	assert is_identifier_part(`-`, .jsx)
	assert !is_identifier_part(`-`, .standard)
	assert is_identifier_text('foo_1$α', .standard)
	assert !is_identifier_text('1abc', .standard)
}
