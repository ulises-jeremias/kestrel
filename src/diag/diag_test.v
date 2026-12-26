module diag

import mem

fn test_catalog_lookup_and_formatting() {
	assert diagnostic_catalog.len >= 2200
	t1005 := diagnostic_by_code(1005) or { panic('missing TS1005') }
	assert t1005.code == 1005
	assert t1005.category == .error
	assert t1005.text == "'{0}' expected."

	t_by_key := diagnostic_by_key(t1005.key) or { panic('missing by key') }
	assert t_by_key.code == 1005

	assert diagnostic_by_code(9999999) == none

	d := new_diagnostic(mem.FileId(1), 'src/app.ts', 12, 3, t1005, ';')
	assert d.message == "';' expected."
}

fn test_line_map_swar_and_utf16() {
	text := 'let a = 1;\nlet b = "😀";\r\nlet c = 3;\u2028let d = 4;\rlet e = 5;'
	lm := new_line_map(text)
	assert lm.line_count() == 5
	assert !lm.is_ascii

	// Line 0: "let a = 1;\n" -> bytes 0..11
	l0, c0 := lm.line_and_utf16_column(text, 4)
	assert l0 == 0 && c0 == 4

	// Line 1: 'let b = "😀";\r\n'
	// 'let b = "' is 9 bytes, '😀' is 4 UTF-8 bytes (2 UTF-16 units)
	l1_start := int(lm.line_starts[1])
	assert l1_start == 11
	after_emoji := l1_start + 9 + 4
	l1, c1 := lm.line_and_utf16_column(text, after_emoji)
	assert l1 == 1 && c1 == 11 // 9 + 2 UTF-16 units

	// Round-trip UTF-16 column back to byte offset
	assert lm.position_of_line_and_utf16_column(text, 1, 11) == after_emoji

	// U+2028 and lone '\r'
	l3, c3 := lm.line_and_utf8_column(int(lm.line_starts[3]) + 4)
	assert l3 == 3 && c3 == 4
	l4, c4 := lm.line_and_utf8_column(int(lm.line_starts[4]) + 2)
	assert l4 == 4 && c4 == 2

	// Pure ASCII fast path
	ascii_text := 'const x = 1;\nconst y = 2;\n'
	alm := new_line_map(ascii_text)
	assert alm.is_ascii
	assert alm.line_count() == 3
	al, ac := alm.line_and_utf16_column(ascii_text, 19)
	assert al == 1 && ac == 6
}

fn test_formatter_sort_dedup_and_exit_status() {
	t2322 := diagnostic_by_code(2322) or { panic('missing TS2322') }
	t1005 := diagnostic_by_code(1005) or { panic('missing TS1005') }

	text := 'const x: number = "hi";\nconst y = 1\n'
	lm := new_line_map(text)

	d1 := new_diagnostic(mem.FileId(1), '/proj/a.ts', 6, 1, t2322, 'string', 'number')
	d2 := new_diagnostic(mem.FileId(1), '/proj/a.ts', 6, 1, t2322, 'string', 'number')
	d3 := new_diagnostic(mem.FileId(1), '/proj/a.ts', 35, 1, t1005, ';')

	mut list := [d3, d1, d2]
	mut order := map[u32]int{}
	order[1] = 0
	sort_diagnostics(mut list, order)
	assert list[0].start == 6
	assert list[2].start == 35

	deduped := deduplicate_diagnostics(list)
	assert deduped.len == 2

	plain := format_diagnostic(deduped[0], text, &lm, FormatOptions{
		pretty:            false
		current_directory: '/proj'
	})
	assert plain.starts_with('a.ts(1,7): error TS2322: ')

	pretty := format_diagnostic(deduped[0], text, &lm, FormatOptions{
		pretty:            true
		current_directory: '/proj'
	})
	assert pretty.contains('\x1b[96ma.ts\x1b[0m')
	assert pretty.contains('~')
	assert pretty.contains('TS2322')

	assert compute_exit_status(deduped, false) == .diagnostics_outputs_skipped
	assert compute_exit_status(deduped, true) == .diagnostics_outputs_emitted
	assert compute_exit_status([], false) == .success
}

fn test_locale_catalog_gzip() {
	assert normalize_locale_tag('en_US') == 'en'
	assert normalize_locale_tag('zh_cn') == 'zh-CN'
	assert normalize_locale_tag('es') == 'es-ES'

	cat := load_locale_catalog('es-ES', 'lib/loc') or { panic('failed to load es-ES.json.gz: ${err}') }
	assert cat.tag == 'es-ES'
	assert cat.messages.len > 100
	t1005 := diagnostic_by_code(1005) or { panic('missing TS1005') }
	loc_msg := localize_template(t1005, &cat, ';')
	assert loc_msg.contains(';')
	assert loc_msg != t1005.text
}

fn test_formatter_multiline_chain_tabs_and_related() {
	t2322 := diagnostic_by_code(2322) or { panic('missing TS2322') }
	t1005 := diagnostic_by_code(1005) or { panic('missing TS1005') }

	text := '\tline1\n\tline2\n\tline3\n\tline4\n\tline5\n\tline6\n'
	lm := new_line_map(text)
	mut d := new_diagnostic(mem.FileId(1), '/root/pkg/multi.ts', 1, i32(text.len - 2), t2322,
		'A', 'B')
	d.message_chain = [
		Diagnostic{
			message:       'Child chain detail'
			message_chain: [
				Diagnostic{
					message: 'Nested chain detail'
				},
			]
		},
	]
	d.related = [
		new_diagnostic(mem.FileId(1), '/root/pkg/multi.ts', 7, 5, t1005, ';'),
	]

	pretty := format_diagnostic(d, text, &lm, FormatOptions{
		pretty:            true
		current_directory: '/root'
	})
	assert pretty.contains('pkg/multi.ts')
	assert pretty.contains('...') // >= 5 lines ellipsis
	assert pretty.contains('  Child chain detail')
	assert pretty.contains('    Nested chain detail')
	assert pretty.contains("';' expected.")

	// format_diagnostics batch builder
	batch := format_diagnostics([d], fn [text] (_ string) string {
		return text
	}, fn [lm] (_ string) &LineMap {
		return &lm
	}, FormatOptions{
		pretty:            false
		current_directory: '/root'
	})
	assert batch.starts_with('pkg/multi.ts(1,2): error TS2322:')
	assert batch.contains('  Child chain detail')

	// Unknown code fallback uses builder cleanly
	unk := new_diagnostic_by_code(mem.nil_file_id, '', 0, 0, 9999999)
	assert unk.message == 'Unknown diagnostic TS9999999'
}

fn test_wave11_dedup_hash_path_template_digits_and_case_insensitive_display() {
	t2322 := diagnostic_by_code(2322) or { panic('missing TS2322') }
	// Multi-digit template placeholder substitution without slice allocations
	tmpl_res := format_template('arg0={0}, arg1={1}, arg10={10}', ['a', 'b', 'c', 'd', 'e', 'f',
		'g', 'h', 'i', 'j', 'K'])
	assert tmpl_res == 'arg0=a, arg1=b, arg10=K'

	// >16 diagnostics exercising O(N) hash-indexed deduplication + collision handling
	mut diags := []Diagnostic{cap: 64}
	for i in 0 .. 25 {
		diags << new_diagnostic(mem.FileId(1), '/Proj/Src/file.ts', i32(i * 4), 2, t2322,
			'string', 'number')
		// Duplicate entry
		diags << new_diagnostic(mem.FileId(1), '/Proj/Src/file.ts', i32(i * 4), 2, t2322,
			'string', 'number')
	}
	// Same span/code collision with distinct message
	diags << new_diagnostic(mem.FileId(1), '/Proj/Src/file.ts', 0, 2, t2322, 'boolean', 'symbol')
	deduped := deduplicate_diagnostics(diags)
	assert deduped.len == 26
	assert deduped[0].start == 0 && deduped[25].message.contains('boolean')

	lm := new_line_map('let x = 1;\n')
	out := format_diagnostic(deduped[0], 'let x = 1;\n', &lm, FormatOptions{
		pretty:                        false
		current_directory:             '/proj/src'
		use_case_sensitive_file_names: false
	})
	assert out.starts_with('file.ts(1,1): error TS2322:')
}

fn test_diagnostic_collection_sort_dedup_and_free() {
	t2322 := diagnostic_by_code(2322) or { panic('missing TS2322') }
	t1005 := diagnostic_by_code(1005) or { panic('missing TS1005') }

	// Template edge cases (literal fast-path, unmatched placeholder, empty output)
	assert format_template('plain text', ['x']) == 'plain text'
	assert format_template('keep {99}', ['x']) == 'keep {99}'
	assert format_template('{0}', ['']) == ''

	mut col := new_diagnostic_collection(64)
	assert col.is_empty()

	mut order := map[u32]int{}
	order[1] = 1
	order[2] = 0
	defer {
		unsafe {
			order.free()
		}
	}

	// Add > 32 items out of order with duplicates and chains to exercise introsort + O(N) in-place dedup + free
	for i in 0 .. 25 {
		fid := if (i & 1) == 0 { mem.FileId(1) } else { mem.FileId(2) }
		fname := if fid == 1 { 'b.ts' } else { 'a.ts' }
		mut d := new_diagnostic(fid, fname, i32((25 - i) * 3), 2, t2322, 'string', 'number')
		if i == 0 {
			d.message_chain = [
				new_diagnostic(fid, fname, 0, 1, t1005, ';'),
			]
			d.related = [
				new_diagnostic(fid, fname, 1, 1, t1005, '}'),
			]
		}
		col.add(d)
		// Add duplicate to verify dropped entries are freed cleanly
		mut dup := new_diagnostic(fid, fname, i32((25 - i) * 3), 2, t2322, 'string', 'number')
		if i == 0 {
			dup.message_chain = [
				new_diagnostic(fid, fname, 0, 1, t1005, ';'),
			]
			dup.related = [
				new_diagnostic(fid, fname, 1, 1, t1005, '}'),
			]
		}
		col.add(dup)
	}
	assert col.len() == 50

	col.sort(order)
	col.deduplicate()
	assert col.len() == 25
	items := col.items()
	// file_order[2] = 0 comes before file_order[1] = 1
	assert items[0].file_id == 2
	for idx in 1 .. items.len {
		assert compare_diagnostics(&items[idx - 1], &items[idx], order) <= 0
	}

	// Small in-place dedup path (<= 16)
	mut small := [
		new_diagnostic(mem.FileId(1), 's.ts', 0, 1, t1005, ';'),
		new_diagnostic(mem.FileId(1), 's.ts', 0, 1, t1005, ';'),
		new_diagnostic(mem.FileId(1), 's.ts', 5, 1, t1005, ','),
	]
	deduplicate_diagnostics_in_place(mut small)
	assert small.len == 2
	free_diagnostics(mut small)

	// Clear & idempotent Diagnostic.free()
	col.clear()
	assert col.is_empty()
	col.add(new_diagnostic(mem.FileId(1), 'c.ts', 0, 1, t1005, ';'))
	assert col.len() == 1
	col.free()

	mut single := new_diagnostic(mem.FileId(1), 'z.ts', 0, 1, t2322, 'A', 'B')
	single.free()
	single.free()

	mut lm2 := new_line_map('a\nb\nc\n')
	assert lm2.line_count() == 4
	lm2.free()

	mut cat := load_locale_catalog('en', 'lib/loc') or { panic(err) }
	cat.free()
}

fn scalar_line_map_ref(buf []u8) ([]i32, bool) {
	mut starts := [i32(0)]
	mut ascii := true
	mut i := 0
	n := buf.len
	for i < n {
		b := buf[i]
		if b >= 0x80 {
			ascii = false
		}
		if b == `\n` {
			i++
			starts << i32(i)
		} else if b == `\r` {
			if i + 1 < n && buf[i + 1] == `\n` {
				i += 2
			} else {
				i++
			}
			starts << i32(i)
		} else if b == 0xe2 && i + 2 < n && buf[i + 1] == 0x80
			&& (buf[i + 2] == 0xa8 || buf[i + 2] == 0xa9) {
			i += 3
			starts << i32(i)
		} else {
			i++
		}
	}
	return starts, ascii
}

fn assert_line_map_matches_scalar(buf []u8) {
	mut lm := new_line_map_bytes(buf)
	defer {
		lm.free()
	}
	exp_starts, exp_ascii := scalar_line_map_ref(buf)
	assert lm.line_starts == exp_starts
	assert lm.is_ascii == exp_ascii

	if buf.len > 0 {
		s := buf.bytestr()
		mut lms := new_line_map(s)
		defer {
			lms.free()
		}
		assert lms.line_starts == exp_starts
		assert lms.is_ascii == exp_ascii
	}
}

fn test_line_map_simd_parity_exhaustive() {
	// 1. Lengths 0..128 across ASCII LF, CRLF, CR, non-ASCII UTF-8, and mixed terminators
	for len in 0 .. 129 {
		mut lf := []u8{len: len, init: `a`}
		for j := 3; j < len; j += 7 {
			lf[j] = `\n`
		}
		assert_line_map_matches_scalar(lf)

		mut crlf := []u8{len: len, init: `x`}
		for j := 2; j + 1 < len; j += 9 {
			crlf[j] = `\r`
			crlf[j + 1] = `\n`
		}
		if len > 0 && (len % 5) == 0 {
			crlf[len - 1] = `\r`
		}
		assert_line_map_matches_scalar(crlf)

		mut non_ascii := []u8{len: len, init: `z`}
		if len > 0 {
			non_ascii[len - 1] = 0xc3 // non-ASCII in every possible position including tail
		}
		assert_line_map_matches_scalar(non_ascii)
	}

	// 2. Unaligned slice offsets 0..15 with mixed LF/CR/CRLF/U+2028/U+2029/em-dash/invalid 0xe2
	mut mixed := []u8{}
	mixed << '0123456789abcdef\n'.bytes()
	mixed << 'line_cr\rnext\r\n'.bytes()
	mixed << 'sep_ls'.bytes()
	mixed << [u8(0xe2), 0x80, 0xa8]
	mixed << 'sep_ps'.bytes()
	mixed << [u8(0xe2), 0x80, 0xa9]
	mixed << 'emdash'.bytes()
	mixed << [u8(0xe2), 0x80, 0x94]
	mixed << 'bad_e2'.bytes()
	mixed << [u8(0xe2), 0xe2, 0x80, 0xa8, 0xe2, 0x80]
	mixed << 'tail\r\nend'.bytes()
	for off in 0 .. 16 {
		assert_line_map_matches_scalar(mixed[off..])
	}

	// 3. CRLF, CR-CR-LF, and U+2028/U+2029 placed at EVERY position across 0..68 (covering 16B & 32B boundaries)
	for pos in 0 .. 68 {
		mut b_crlf := []u8{len: 80, init: `A`}
		b_crlf[pos] = `\r`
		b_crlf[pos + 1] = `\n`
		assert_line_map_matches_scalar(b_crlf)

		// Verify exact truncation right after \r at boundary
		assert_line_map_matches_scalar(b_crlf[..pos + 1])
		assert_line_map_matches_scalar(b_crlf[..pos + 2])

		mut b_rcrlf := []u8{len: 80, init: `B`}
		b_rcrlf[pos] = `\r`
		b_rcrlf[pos + 1] = `\r`
		b_rcrlf[pos + 2] = `\n`
		assert_line_map_matches_scalar(b_rcrlf)

		mut b_ls := []u8{len: 80, init: `C`}
		b_ls[pos] = 0xe2
		b_ls[pos + 1] = 0x80
		b_ls[pos + 2] = 0xa8
		assert_line_map_matches_scalar(b_ls)
		assert_line_map_matches_scalar(b_ls[..pos + 2]) // truncated 0xe2 0x80
		assert_line_map_matches_scalar(b_ls[..pos + 3]) // ends right after U+2028

		mut b_ps := []u8{len: 80, init: `D`}
		b_ps[pos] = 0xe2
		b_ps[pos + 1] = 0x80
		b_ps[pos + 2] = 0xa9
		if pos + 4 < 80 {
			b_ps[pos + 3] = `\r`
			b_ps[pos + 4] = `\n`
		}
		assert_line_map_matches_scalar(b_ps)

		// Non-ASCII byte at single offset only (ensuring hi_acc never misses a chunk/tail)
		mut b_hi := []u8{len: 80, init: `E`}
		b_hi[pos] = 0x80
		b_hi[15] = `\n`
		b_hi[31] = `\n`
		assert_line_map_matches_scalar(b_hi)
	}

	// 4. Large dense & sparse buffers (> 4KB)
	mut dense := []u8{len: 4099}
	for i in 0 .. dense.len {
		dense[i] = if (i & 1) == 0 { u8(`a`) } else { `\n` }
	}
	assert_line_map_matches_scalar(dense)

	mut sparse := []u8{len: 4103, init: ` `}
	sparse[1000] = `\n`
	sparse[2047] = `\r`
	sparse[2048] = `\n`
	sparse[4095] = 0xe2
	sparse[4096] = 0x80
	sparse[4097] = 0xa8
	assert_line_map_matches_scalar(sparse)
}

fn test_wave33_str_and_free_formatter_and_noalloc_linemap() {
	txt := 'const x: number = "a";\nconst y: string = 1;\n'
	mut lm := new_line_map(txt)
	defer {
		lm.free()
	}
	l1, c1 := lm.line_and_utf8_column(23)
	assert l1 == 1 && c1 == 0
	assert lm.position_of_line_and_utf8_column(1, 6) == 29
	l1_16, c1_16 := lm.line_and_utf16_column(txt, 29)
	assert l1_16 == 1 && c1_16 == 6

	d1 := new_diagnostic_by_code(1, 'a.ts', 6, 1, 2322, 'string', 'number')
	d2 := new_diagnostic_by_code(1, 'a.ts', 29, 1, 2322, 'number', 'string')
	s1 := format_diagnostic(d1, txt, &lm, FormatOptions{ pretty: false })
	s2 := format_diagnostics([d1, d2], fn [txt] (p string) string {
		return txt
	}, fn [lm] (p string) &LineMap {
		return unsafe { &lm }
	}, FormatOptions{ pretty: true })
	assert s1.contains('TS2322')
	assert s2.contains('TS2322')
	assert format_diagnostics([]Diagnostic{}, fn (p string) string {
		return ''
	}, fn (p string) &LineMap {
		return &empty_line_map
	}, FormatOptions{}) == ''
}
