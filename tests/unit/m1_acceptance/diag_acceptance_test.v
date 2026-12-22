module m1_acceptance

import src.diag
import src.mem

fn test_linemap_utf16_vs_utf8_emoji_surrogates_crlf_and_unicode_separators() {
	// Place \r\n straddling 8-byte boundary (index 7 = '\r', index 8 = '\n'),
	// non-newline 0xE2 sequence ('€' = E2 82 AC), U+2028 (E2 80 A8), U+2029 (E2 80 A9),
	// 2-byte 'é', 3-byte '中', 4-byte astral emoji '😀' and '𝄞' (surrogate pair = 2 UTF-16 units).
	// Line 0: "1234567\r\n" -> 9 bytes ('\r' at 7, '\n' at 8 -> single line break!)
	// Line 1: "aé€中😀𝄞b\u2028"
	//   'a'     = 1 UTF-8 byte, 1 UTF-16 unit
	//   'é'     = 2 UTF-8 bytes, 1 UTF-16 unit
	//   '€'     = 3 UTF-8 bytes (0xE2 0x82 0xAC - NOT a line break!), 1 UTF-16 unit
	//   '中'    = 3 UTF-8 bytes, 1 UTF-16 unit
	//   '😀'    = 4 UTF-8 bytes, 2 UTF-16 units
	//   '𝄞'     = 4 UTF-8 bytes, 2 UTF-16 units
	//   'b'     = 1 UTF-8 byte, 1 UTF-16 unit
	//   U+2028  = 3 UTF-8 bytes (line break)
	// Line 2: "x\u2029"
	// Line 3: "end"
	text := '1234567\r\naé€中😀𝄞b\u2028x\u2029end'
	lm := diag.new_line_map(text)

	assert !lm.is_ascii
	assert lm.line_count() == 4
	assert lm.line_starts[0] == 0
	assert lm.line_starts[1] == 9

	l1_start := int(lm.line_starts[1])
	// Byte offsets within line 1:
	// +0:'a', +1:'é'(2B), +3:'€'(3B), +6:'中'(3B), +9:'😀'(4B), +13:'𝄞'(4B), +17:'b'(1B), +18:U+2028(3B)
	assert lm.line_starts[2] == i32(l1_start + 21)
	assert lm.line_starts[3] == i32(l1_start + 21 + 1 + 3)

	// Check UTF-8 vs UTF-16 columns before and after each character on line 1
	l_b, u8_col_b := lm.line_and_utf8_column(l1_start + 17)
	l16_b, u16_col_b := lm.line_and_utf16_column(text, l1_start + 17)
	assert l_b == 1 && u8_col_b == 17
	assert l16_b == 1 && u16_col_b == 8 // 1 + 1 + 1 + 1 + 2 + 2 = 8 UTF-16 code units

	// After 'b'
	l16_end, u16_col_end := lm.line_and_utf16_column(text, l1_start + 18)
	assert l16_end == 1 && u16_col_end == 9

	// Round-trip UTF-16 column back to byte offset
	assert lm.position_of_line_and_utf16_column(text, 1, 0) == l1_start
	assert lm.position_of_line_and_utf16_column(text, 1, 4) == l1_start + 9 // right before '😀'
	assert lm.position_of_line_and_utf16_column(text, 1, 6) == l1_start + 13 // right after '😀', before '𝄞'
	assert lm.position_of_line_and_utf16_column(text, 1, 8) == l1_start + 17 // right before 'b'
	assert lm.position_of_line_and_utf16_column(text, 1, 9) == l1_start + 18 // right after 'b'

	// Mid-surrogate column (5 = middle of '😀') does not split the 4-byte UTF-8 sequence
	assert lm.position_of_line_and_utf16_column(text, 1, 5) == l1_start + 9

	// UTF-8 column round-trip
	assert lm.position_of_line_and_utf8_column(1, 17) == l1_start + 17

	// U+2029 line 2 & line 3
	l2, c2 := lm.line_and_utf16_column(text, int(lm.line_starts[2]))
	assert l2 == 2 && c2 == 0
	l3, c3 := lm.line_and_utf16_column(text, text.len)
	assert l3 == 3 && c3 == 3

	// Bounds clamping
	lc_neg, cc_neg := lm.line_and_utf16_column(text, -10)
	assert lc_neg == 0 && cc_neg == 0
	lc_over, cc_over := lm.line_and_utf16_column(text, text.len + 100)
	assert lc_over == 3 && cc_over == 3

	// Empty text LineMap
	elm := diag.new_line_map('')
	assert elm.line_count() == 1
	assert elm.is_ascii
	el, ec := elm.line_and_utf16_column('', 0)
	assert el == 0 && ec == 0
}

fn test_linemap_u2028_and_crlf_at_all_8byte_offsets() {
	// Test U+2028 starting at every alignment 0..7, and lone \r vs \r\n at 0..7
	for pad_len in 0 .. 10 {
		prefix := 'a'.repeat(pad_len)
		txt_u2028 := prefix + '\u2028z'
		lm1 := diag.new_line_map(txt_u2028)
		assert lm1.line_count() == 2
		assert lm1.line_starts[1] == i32(pad_len + 3)

		txt_crlf := prefix + '\r\nz'
		lm2 := diag.new_line_map(txt_crlf)
		assert lm2.line_count() == 2
		assert lm2.line_starts[1] == i32(pad_len + 2)

		txt_cr := prefix + '\rz'
		lm3 := diag.new_line_map(txt_cr)
		assert lm3.line_count() == 2
		assert lm3.line_starts[1] == i32(pad_len + 1)
	}
}

fn test_catalog_lookup_and_template_formatting() {
	assert diag.diagnostic_catalog.len >= 2200

	for code in [u32(1002), 1005, 2304, 2322, 2345, 7006] {
		tmpl := diag.diagnostic_by_code(code) or { panic('expected TS${code} in catalog') }
		assert tmpl.code == code
		assert tmpl.key.len > 0
		assert tmpl.text.len > 0
		by_key := diag.diagnostic_by_key(tmpl.key) or { panic('expected key ${tmpl.key}') }
		assert by_key.code == code
	}

	assert diag.diagnostic_by_code(0) == none
	assert diag.diagnostic_by_code(9999999) == none
	assert diag.diagnostic_by_code(u32(0xffff_ffff)) == none
	assert diag.diagnostic_by_key('nonexistent_key_0000') == none

	t2322 := diag.diagnostic_by_code(2322) or { panic('missing TS2322') }
	d := diag.new_diagnostic(mem.FileId(1), 'a.ts', 0, 1, t2322, 'string', 'number')
	assert d.code == 2322
	assert d.message == "Type 'string' is not assignable to type 'number'."

	d_by_code := diag.new_diagnostic_by_code(mem.FileId(1), 'a.ts', 0, 1, 2322, 'boolean', 'string')
	assert d_by_code.message == "Type 'boolean' is not assignable to type 'string'."

	d_unknown := diag.new_diagnostic_by_code(mem.FileId(1), 'a.ts', 0, 1, 987654)
	assert d_unknown.code == 987654
	assert d_unknown.message == 'Unknown diagnostic TS987654'

	g := diag.new_global_diagnostic(t2322, 'A', 'B')
	assert g.file_id == mem.nil_file_id
	assert g.file_name == ''

	// Template placeholder edge cases
	assert diag.format_template('no placeholders', ['x']) == 'no placeholders'
	assert diag.format_template('{0} and {1} and {9} and {foo}', ['one', 'two']) == 'one and two and {9} and {foo}'
}

fn test_format_diagnostic_pretty_false_and_true() {
	t2322 := diag.diagnostic_by_code(2322) or { panic('missing TS2322') }
	text := 'const s = "😀";\nconst x: number = s;\n'
	lm := diag.new_line_map(text)

	// Start at 'x' on line 2 (byte offset: line 0 is 18 bytes: "const s = \"😀\";\n" = 11 + 4 + 3 = 18)
	l2_start := int(lm.line_starts[1])
	assert text[l2_start + 6..l2_start + 7] == 'x'

	d := diag.Diagnostic{
		file_id: mem.FileId(1)
		file_name: '/work/proj/src/app.ts'
		start: i32(l2_start + 6)
		length: 1
		code: 2322
		category: .error
		message: diag.format_template(t2322.text, ['string', 'number'])
		message_chain: [
			diag.Diagnostic{
				message: 'Chain detail'
			},
		]
		related: [
			diag.Diagnostic{
				file_id: mem.FileId(1)
				file_name: '/work/proj/src/app.ts'
				start: 6
				length: 1
				category: .message
				message: 'Declared here.'
			},
		]
	}

	plain := diag.format_diagnostic(d, text, &lm, diag.FormatOptions{
		pretty: false
		current_directory: '/work/proj'
	})
	assert plain.starts_with('src/app.ts(2,7): error TS2322: ')
	assert plain.contains('  Chain detail\n')
	assert !plain.contains('\x1b[')

	// Pretty true: ANSI sequences, gutter, squiggle, related info
	pretty := diag.format_diagnostic(d, text, &lm, diag.FormatOptions{
		pretty: true
		current_directory: '/work/proj'
	})
	assert pretty.contains('\x1b[96msrc/app.ts\x1b[0m:\x1b[93m2\x1b[0m:\x1b[93m7\x1b[0m - ')
	assert pretty.contains('\x1b[91merror\x1b[0m')
	assert pretty.contains('TS2322')
	assert pretty.contains('const x: number = s;')
	assert pretty.contains('~')
	assert pretty.contains('Declared here.')

	// Pretty squiggle alignment on line with astral emoji (UTF-16 column = 14, not UTF-8 byte 16)
	emoji_line := 'const e = "😀"; x = 1;'
	elm := diag.new_line_map(emoji_line)
	// 'const e = "😀"; ' -> 11 + 4 + 2 = 17 bytes; UTF-16 column is 11 + 2 + 2 = 15 (0-based 15 -> 1-based 16)
	d_emoji := diag.new_diagnostic(mem.FileId(2), '/work/proj/e.ts', 17, 1, t2322, 'number',
		'string')
	pretty_emoji := diag.format_diagnostic(d_emoji, emoji_line, &elm, diag.FormatOptions{
		pretty: true
		current_directory: '/work/proj'
	})
	assert pretty_emoji.contains(':\x1b[93m1\x1b[0m:\x1b[93m16\x1b[0m - ')
	assert pretty_emoji.contains(' '.repeat(15) + '~')

	// Global diagnostic formatting (plain & pretty)
	gd := diag.Diagnostic{
		file_id: mem.nil_file_id
		code: 5001
		category: .warning
		source: 'Kestrel'
		message: 'Global warning'
	}
	g_plain := diag.format_diagnostic(gd, '', &elm, diag.FormatOptions{
		pretty: false
		new_line: '\r\n'
	})
	assert g_plain == 'warning Kestrel5001: Global warning\r\n'
	g_pretty := diag.format_diagnostic(gd, '', &elm, diag.FormatOptions{
		pretty: true
	})
	assert g_pretty.contains('\x1b[93mwarning\x1b[0m')
	assert g_pretty.contains('Kestrel5001')

	// Batch formatting
	joined := diag.format_diagnostics([d_emoji, gd], fn [emoji_line] (_ string) string {
		return emoji_line
	}, fn [elm] (_ string) &diag.LineMap {
		return &elm
	}, diag.FormatOptions{
		pretty: false
		current_directory: '/work/proj'
	})
	assert joined.contains('e.ts(1,16): error TS2322:')
	assert joined.contains('warning Kestrel5001: Global warning')

	// Multi-line span (>5 lines) elision '...' and code 6500 (no snippet)
	multi := 'l1\nl2\nl3\nl4\nl5\nl6\nl7'
	mlm := diag.new_line_map(multi)
	d_multi := diag.Diagnostic{
		file_id: mem.FileId(3)
		file_name: '/WORK/PROJ/multi.ts'
		start: 0
		length: i32(multi.len)
		code: 2322
		category: .error
		message: 'Multi-line error'
	}
	pretty_multi := diag.format_diagnostic(d_multi, multi, &mlm, diag.FormatOptions{
		pretty: true
		current_directory: '/work/proj'
		use_case_sensitive_file_names: false
	})
	assert pretty_multi.contains('multi.ts')
	assert pretty_multi.contains('...')

	d_6500 := diag.Diagnostic{
		file_id: mem.FileId(3)
		file_name: '/work/proj/multi.ts'
		start: 0
		length: 2
		code: 6500
		category: .error
		message: 'No snippet code'
	}
	pretty_6500 := diag.format_diagnostic(d_6500, multi, &mlm, diag.FormatOptions{
		pretty: true
		current_directory: '/work/proj'
	})
	assert !pretty_6500.contains('~')
}

fn test_diagnostic_deterministic_sorting_and_deduplication() {
	t2322 := diag.diagnostic_by_code(2322) or { panic('missing TS2322') }
	t1005 := diag.diagnostic_by_code(1005) or { panic('missing TS1005') }

	g := diag.new_global_diagnostic(t1005, ';')
	f2_late := diag.new_diagnostic(mem.FileId(2), 'b.ts', 20, 2, t2322, 'a', 'b')
	f1_early := diag.new_diagnostic(mem.FileId(1), 'a.ts', 5, 1, t2322, 'a', 'b')
	f1_same_pos_len1 := diag.new_diagnostic(mem.FileId(1), 'a.ts', 5, 1, t1005, ';')
	f1_same_pos_len2 := diag.new_diagnostic(mem.FileId(1), 'a.ts', 5, 3, t2322, 'a', 'b')
	f1_dup := diag.new_diagnostic(mem.FileId(1), 'a.ts', 5, 1, t2322, 'a', 'b')

	// FileId(2) intentionally ordered before FileId(1) in file_order map
	mut file_order := map[u32]int{}
	file_order[2] = 0
	file_order[1] = 1

	// Permute inputs and verify identical sorted + deduplicated result
	mut list_a := [f1_same_pos_len2, f1_dup, f2_late, g, f1_same_pos_len1, f1_early]
	mut list_b := [f1_early, f1_same_pos_len1, g, f1_same_pos_len2, f1_dup, f2_late]

	diag.sort_diagnostics(mut list_a, file_order)
	diag.sort_diagnostics(mut list_b, file_order)
	assert list_a.len == list_b.len
	for i in 0 .. list_a.len {
		da := list_a[i]
		db := list_b[i]
		assert diag.equal_diagnostics(&da, &db)
	}

	// Expected order: global (file_id 0 -> -1), then FileId(2) (order 0), then FileId(1) (order 1)
	// Within FileId(1) at start=5: length 1 (code 1005 before 2322), then length 3
	assert list_a[0].file_id == mem.nil_file_id
	assert list_a[1].file_id == mem.FileId(2)
	assert list_a[2].code == 1005
	assert list_a[3].code == 2322 && list_a[3].length == 1
	assert list_a[4].code == 2322 && list_a[4].length == 1
	assert list_a[5].code == 2322 && list_a[5].length == 3

	deduped := diag.deduplicate_diagnostics(list_a)
	assert deduped.len == 5
	assert diag.compute_exit_status(deduped, false) == .diagnostics_outputs_skipped
	assert diag.compute_exit_status(deduped, true) == .diagnostics_outputs_emitted

	// Warning/suggestion-only diagnostics yield exit status 0
	only_warn := [
		diag.Diagnostic{
			code: 6133
			category: .warning
			message: 'unused'
		},
		diag.Diagnostic{
			code: 80001
			category: .suggestion
			message: 'hint'
		},
	]
	assert diag.compute_exit_status(only_warn, false) == .success
}
