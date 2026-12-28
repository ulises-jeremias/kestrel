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

fn test_wave14_simd_edge_boundaries() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// 1. Short -> long ASCII identifiers across 0..64 byte boundaries + indentation lengths 0..64B
	for n in 1 .. 65 {
		ident := 'a'.repeat(n)
		ws := if n % 2 == 0 { ' '.repeat(n) } else { '\t '.repeat((n + 1) / 2) }
		src := '${ws}${ident} = 1'
		mut s := new_scanner(src, .standard, .es_next, atoms)
		assert s.is_ascii_only()
		assert s.scan() == .identifier
		assert s.token_value() == ident
		assert s.scan() == .equals_token
		assert s.scan() == .numeric_literal
		assert s.scan() == .end_of_file
		s.free()
	}

	// 2. Strings and templates across 0..64B boundaries (with escapes, \r\n, raw $, and ${...})
	for n in 0 .. 65 {
		body := 'x'.repeat(n)
		str_src := '"${body}" \'${body}\\n!\' `${body}$foo` `${body}\r\n\${1}`'
		mut s := new_scanner(str_src, .standard, .es_next, atoms)
		assert s.is_ascii_only()
		assert s.scan() == .string_literal
		assert s.token_value() == body
		assert s.scan() == .string_literal
		assert s.token_value() == '${body}\n!'
		assert s.scan() == .no_substitution_template_literal
		assert s.token_value() == '${body}$foo'
		assert s.scan() == .template_head
		assert s.token_value() == '${body}\n'
		assert s.scan() == .numeric_literal
		assert s.scan() == .close_brace_token
		assert s.re_scan_template_token(true) == .template_tail
		s.free()
	}

	// 3. Single-line & multi-line comments with false 0xE2 UTF-8 bytes ('→', '’'), U+2028/U+2029, \r\n, @ts-expect-error, and @deprecated
	u2028 := '\u2028'
	u2029 := '\u2029'
	comment_src := '// @ts-expect-error → arrow before line terminator${u2028}a\r\n/* → same line */ b\n/** → line1${u2029} * @deprecated\n */ c'
	mut sc := new_scanner(comment_src, .standard, .es_next, atoms)
	assert !sc.is_ascii_only()
	assert sc.scan() == .identifier
	assert sc.token_value() == 'a'
	assert sc.has_preceding_line_break()
	assert sc.state.comment_directives.len == 1
	assert sc.state.comment_directives[0].kind == .expect_error

	assert sc.scan() == .identifier
	assert sc.token_value() == 'b'
	assert sc.has_preceding_line_break()

	assert sc.scan() == .identifier
	assert sc.token_value() == 'c'
	assert sc.has_preceding_line_break()
	assert sc.has_preceding_jsdoc_comment()
	assert (sc.token_flags() & ast.tok_preceding_jsdoc_with_deprecated) != 0
	sc.free()

	mut ranges := []CommentRange{}
	collect_leading_comment_ranges(comment_src, 0, mut ranges)
	assert ranges.len == 1

	// 4. JSX attribute >32B SIMD scan + bounded set_text window
	long_attr := 'https://example.com/path/to/resource/0123456789abcdef'
	jsx_src := '<Link href="${long_attr}" />'
	mut sj := new_scanner(jsx_src, .jsx, .es_next, atoms)
	assert sj.scan() == .less_than_token
	assert sj.scan() == .identifier
	assert sj.scan() == .identifier
	assert sj.scan() == .equals_token
	assert sj.scan_jsx_attribute_value() == .string_literal
	assert sj.token_value() == long_attr
	sj.set_text('abc → def', 0, 3)
	assert sj.is_ascii_only()
	assert sj.scan() == .identifier
	assert sj.scan() == .end_of_file
	sj.free()
}

fn test_jsx_text_vector_boundaries() {
	mut atoms := mem.new_atom_table()
	mut s := new_scanner('', .jsx, .es_next, atoms)
	defer {
		s.free()
		atoms.free()
	}
	for i in 1 .. 49 {
		ws := ' '.repeat(i)
		tail := 'x'.repeat(32)
		s.set_text(ws + '{' + tail, 0, -1)
		assert s.scan_jsx_token(false) == .jsx_text_all_white_spaces
		assert s.state.pos == i
		assert !s.has_preceding_line_break()

		s.set_text(ws + 'é\r\n' + tail + '<', 0, -1)
		assert s.scan_jsx_token(false) == .jsx_text
		assert s.state.pos == i + 2
		assert !s.has_preceding_line_break()
		assert s.re_scan_jsx_token(true) == .jsx_text
		assert s.has_preceding_line_break()
		assert s.state.pos == i + 4 + tail.len

		s.set_text(ws + '>}' + tail, 0, -1)
		assert s.scan_jsx_token(true) == .jsx_text
		assert s.state.errors.len == 2
		assert s.state.errors[0].code == 1382 && s.state.errors[0].start == i
		assert s.state.errors[1].code == 1381 && s.state.errors[1].start == i + 1

		s.set_text('x' + ws + '>' + tail, 1, i)
		assert s.scan_jsx_token(true) == .jsx_text_all_white_spaces
		assert s.state.pos == i + 1
		assert s.state.errors.len == 0
	}
}
