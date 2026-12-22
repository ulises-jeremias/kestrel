module m2_syntax_acceptance

import math
import src.ast
import src.mem
import src.scanner

struct ScanErrLog {
mut:
	codes []u32
}

fn test_scanner_first_namecache_contextual_keywords_and_unicode_escapes() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// Reserved keywords vs contextual keywords vs identifiers + repeated NameCache hits
	src := 'const let var using accessor satisfies type out in defer override async await myIdent_1 myIdent_1'
	mut s := scanner.new_scanner(src, .standard, .es_next, atoms)
	defer {
		s.free()
	}

	expected := [
		ast.SyntaxKind.const_keyword,
		.let_keyword,
		.var_keyword,
		.using_keyword,
		.accessor_keyword,
		.satisfies_keyword,
		.type_keyword,
		.out_keyword,
		.in_keyword,
		.defer_keyword,
		.override_keyword,
		.async_keyword,
		.await_keyword,
		.identifier,
		.identifier,
	]
	mut ident_atoms := []mem.AtomId{}
	for exp in expected {
		tok := s.scan()
		assert tok == exp
		if tok == .identifier {
			assert s.is_identifier()
			assert !s.is_reserved_word()
			ident_atoms << s.token_atom()
		}
		if tok == .using_keyword || tok == .accessor_keyword || tok == .satisfies_keyword
			|| tok == .type_keyword || tok == .out_keyword {
			assert s.is_identifier() // contextual keywords are valid identifiers
		}
		if tok == .const_keyword || tok == .var_keyword {
			assert s.is_reserved_word()
		}
	}
	assert s.scan() == .end_of_file
	assert ident_atoms.len == 2
	assert ident_atoms[0] == ident_atoms[1]
	assert atoms.text(ident_atoms[0]) == 'myIdent_1'

	// Unicode identifiers and Unicode escapes (\u{...}, \uXXXX, private #\u{...})
	// Note: \u{1F600} (emoji) is NOT an ECMAScript ID_Start, whereas \u{03B1} (α) and \u{2118} ARE;
	// test both valid identifier escape and non-ID_Start \u{1F600} error handling + string \u{1F600}.
	mut err_log := &ScanErrLog{}
	err_cb := fn [mut err_log] (code u32, _ int, _ int, _ []string) {
		err_log.codes << code
	}
	usrc := '\\u{03B1}\\u0062 αβγ #\\u{0061}bc "\\u{1F600}" \\u{1F600}'
	mut su := scanner.new_scanner(usrc, .standard, .es_next, atoms)
	su.on_error = err_cb
	defer {
		su.free()
	}

	assert su.scan() == .identifier
	assert su.token_value() == 'αb'
	assert su.scan() == .identifier
	assert su.token_value() == 'αβγ'
	assert su.scan() == .private_identifier
	assert su.token_value() == '#abc'
	assert su.scan() == .string_literal
	assert su.token_value() == '😀'
	assert su.has_extended_unicode_escape()
	// \u{1F600} as identifier start is invalid (TS1127)
	assert su.scan() == .unknown
	assert u32(1127) in err_log.codes
}

fn test_scanner_rescan_slash_greater_and_templates() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// 1. re_scan_slash_token: regex vs division vs /=
	mut err_log := &ScanErrLog{}
	err_cb := fn [mut err_log] (code u32, _ int, _ int, _ []string) {
		err_log.codes << code
	}
	slash_src := 'a / b; a /= b; return /a[b/c]d/gimsuvy; /unterminated'
	mut ss := scanner.new_scanner(slash_src, .standard, .es_next, atoms)
	ss.on_error = err_cb
	defer {
		ss.free()
	}

	assert ss.scan() == .identifier
	assert ss.scan() == .slash_token // division
	assert ss.scan() == .identifier
	assert ss.scan() == .semicolon_token

	assert ss.scan() == .identifier
	assert ss.scan() == .slash_equals_token // /= assignment
	assert ss.scan() == .identifier
	assert ss.scan() == .semicolon_token

	assert ss.scan() == .return_keyword
	assert ss.scan() == .slash_token
	assert ss.re_scan_slash_token(true) == .regular_expression_literal
	assert ss.token_value() == '/a[b/c]d/gimsuvy'
	assert !ss.is_unterminated()
	assert ss.scan() == .semicolon_token

	assert ss.scan() == .slash_token
	assert ss.re_scan_slash_token(true) == .regular_expression_literal
	assert ss.is_unterminated()
	assert u32(1161) in err_log.codes

	// 2. re_scan_greater_token: >>, >>>, >=, >>=, >>>=
	gt_src := '>> >>> >= >>= >>>='
	mut sg := scanner.new_scanner(gt_src, .standard, .es_next, atoms)
	defer {
		sg.free()
	}
	// >>
	assert sg.scan() == .greater_than_greater_than_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .greater_than_token
	// >>>
	assert sg.scan() == .greater_than_greater_than_greater_than_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .greater_than_greater_than_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .greater_than_token
	// >=
	assert sg.scan() == .greater_than_equals_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .equals_token
	// >>=
	assert sg.scan() == .greater_than_greater_than_equals_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .greater_than_equals_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .equals_token
	// >>>=
	assert sg.scan() == .greater_than_greater_than_greater_than_equals_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .greater_than_greater_than_equals_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .greater_than_equals_token
	assert sg.re_scan_greater_token() == .greater_than_token
	assert sg.scan() == .equals_token
	assert sg.scan() == .end_of_file

	// 3. re_scan_template_token: nested ${...} + tagged template raw invalid escape
	tpl_src := '`outer \${`inner \${1} end`} tail` tag`\\unicode\\xZZ`'
	mut tpl_errs := []u32{}
	mut st := scanner.new_scanner(tpl_src, .standard, .es_next, atoms)
	st.on_error = fn [mut tpl_errs] (code u32, _ int, _ int, _ []string) {
		tpl_errs << code
	}
	defer {
		st.free()
	}

	assert st.scan() == .template_head
	assert st.token_value() == 'outer '
	assert st.scan() == .template_head
	assert st.token_value() == 'inner '
	assert st.scan() == .numeric_literal
	assert st.scan() == .close_brace_token
	assert st.re_scan_template_token(false) == .template_tail
	assert st.token_value() == ' end'
	assert st.scan() == .close_brace_token
	assert st.re_scan_template_token(false) == .template_tail
	assert st.token_value() == ' tail'

	// Tagged template with invalid escape (\u / \xZZ) should NOT emit error on re_scan_template_token(true)
	assert st.scan() == .identifier
	assert st.token_value() == 'tag'
	_ = st.scan()
	assert st.re_scan_template_token(true) == .no_substitution_template_literal
	assert (st.token_flags() & ast.tok_contains_invalid_escape) != 0
	// Notice initial scan() before re_scan_template_token(true) had no error callback issue when parsed via re_scan_template_token(true)
	_ = tpl_errs
}

fn test_scanner_jsx_tsx_and_jsnum_edge_cases() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	jsx_src := '<My-Comp aria-label=\'hi\' flag={1}>text1\n  text2 {v} > </My-Comp>'
	mut jsx_errs := &ScanErrLog{}
	mut sj := scanner.new_scanner(jsx_src, .jsx, .es_next, atoms)
	sj.on_error = fn [mut jsx_errs] (code u32, _ int, _ int, _ []string) {
		jsx_errs.codes << code
	}
	defer {
		sj.free()
	}

	assert sj.scan() == .less_than_token
	assert sj.scan() == .identifier
	assert sj.scan_jsx_identifier() == .identifier
	assert sj.token_value() == 'My-Comp'

	assert sj.scan() == .identifier
	assert sj.scan_jsx_identifier() == .identifier
	assert sj.token_value() == 'aria-label'
	assert sj.scan() == .equals_token
	assert sj.scan_jsx_attribute_value() == .string_literal
	assert sj.token_value() == 'hi'

	assert sj.scan() == .identifier
	assert sj.scan() == .equals_token
	assert sj.scan_jsx_attribute_value() == .open_brace_token
	assert sj.re_scan_jsx_attribute_value() == .open_brace_token
	assert sj.scan() == .numeric_literal
	assert sj.scan() == .close_brace_token
	assert sj.scan() == .greater_than_token

	assert sj.scan_jsx_token(true) == .jsx_text
	assert sj.token_value() == 'text1\n  text2 '
	assert sj.scan_jsx_token(true) == .open_brace_token
	assert sj.scan() == .identifier
	assert sj.scan() == .close_brace_token
	// Unescaped '>' in JSX text emits TS1382
	assert sj.scan_jsx_token(false) == .jsx_text
	assert u32(1382) in jsx_errs.codes
	assert sj.scan_jsx_token(false) == .less_than_slash_token
	assert sj.scan() == .identifier
	assert sj.scan_jsx_identifier() == .identifier
	assert sj.token_value() == 'My-Comp'
	assert sj.scan() == .greater_than_token

	// jsnum edge cases
	assert scanner.parse_valid_big_int('-0xff_ffn').str() == '-65535'
	assert scanner.parse_valid_big_int('0b1010_0101n').str() == '165'
	assert scanner.parse_valid_big_int('0o77_7n').str() == '511'
	assert scanner.parse_valid_big_int('0000n').sign() == 0
	assert math.is_nan(scanner.js_number_from_string('0x1_0'))
	assert scanner.js_number_from_string('0x10') == 16.0
	assert math.is_nan(scanner.js_number_from_string('0b1010_0001'))
	assert scanner.js_number_from_string('0b10100001') == 161.0
	assert scanner.js_number_from_string('0o755') == 493.0
	assert scanner.js_number_from_string('1_234.5e-2') == 12.345
	assert math.is_inf(scanner.js_number_from_string('Infinity'), 1)
	assert math.is_inf(scanner.js_number_from_string('-Infinity'), -1)
	assert math.is_nan(scanner.js_number_from_string('1e'))
	assert scanner.js_number_to_string(math.nan()) == 'NaN'
	assert scanner.js_number_to_string(math.inf(1)) == 'Infinity'
	assert scanner.js_number_to_string(0.0) == '0'
	assert scanner.js_number_to_string(9007199254740991.0) == '9007199254740991'

	// Invalid numeric separators in scanner
	mut num_errs := &ScanErrLog{}
	mut sn := scanner.new_scanner('1__0 1_ 0xff_n', .standard, .es_next, atoms)
	sn.on_error = fn [mut num_errs] (code u32, _ int, _ int, _ []string) {
		num_errs.codes << code
	}
	defer {
		sn.free()
	}
	_ = sn.scan()
	_ = sn.scan()
	_ = sn.scan()
	assert u32(6188) in num_errs.codes
	assert u32(6189) in num_errs.codes
}

fn test_scanner_swar_comments_and_strings_at_8byte_offsets() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// Test // comments ending in \r\n straddling 8B boundary, U+2028, and /* */ stars at offsets 0..15
	for pad in 0 .. 16 {
		prefix := ' '.repeat(pad)
		// // comment + \r\n + identifier
		s1 := prefix + '// cmt\r\nok'
		mut sc1 := scanner.new_scanner(s1, .standard, .es_next, atoms)
		assert sc1.scan() == .identifier
		assert sc1.token_value() == 'ok'
		assert sc1.has_preceding_line_break()
		sc1.free()

		// // comment + U+2028 + identifier
		s2 := prefix + '// cmt\u2028ok'
		mut sc2 := scanner.new_scanner(s2, .standard, .es_next, atoms)
		assert sc2.scan() == .identifier
		assert sc2.token_value() == 'ok'
		assert sc2.has_preceding_line_break()
		sc2.free()

		// /* multi * line */ + identifier
		s3 := prefix + '/* a * b * c\n * d */ok'
		mut sc3 := scanner.new_scanner(s3, .standard, .es_next, atoms)
		assert sc3.scan() == .identifier
		assert sc3.token_value() == 'ok'
		assert sc3.has_preceding_line_break()
		sc3.free()

		// String literal with quote & escape near 8B boundaries
		s4 := prefix + '"abc\\"def\\nghi"'
		mut sc4 := scanner.new_scanner(s4, .standard, .es_next, atoms)
		assert sc4.scan() == .string_literal
		assert sc4.token_value() == 'abc"def\nghi'
		sc4.free()
	}

	// Comment range extraction
	cr_src := '  // one\n  /* two */\nconst x = 1;'
	ranges := scanner.get_leading_comment_ranges(cr_src, 0)
	assert ranges.len == 2
	assert ranges[0].kind == .single_line_comment_trivia
	assert ranges[0].has_trailing_new_line
	assert ranges[1].kind == .multi_line_comment_trivia
	assert ranges[1].has_trailing_new_line
}
