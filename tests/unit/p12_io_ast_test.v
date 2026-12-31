module main

import os
import src.ast
import src.binder
import src.diag
import src.mem
import src.parser

fn release_sf_text(mut sf ast.SourceFileData, file_id mem.FileId, text_len int) {
	sf.file_id = file_id
	sf.text_len_cached = u32(text_len)
	sf.text = ''
}

fn verify_diag_line_col_utf16_utf8(orig_text string, lm &diag.LineMap, mem_rng ast.TextRange, disk_rng ast.TextRange) {
	assert disk_rng == mem_rng, 'span mismatch: got=${disk_rng} exp=${mem_rng}'
	ml_16, mc_16 := lm.line_and_utf16_column(orig_text, int(mem_rng.pos))
	dl_16, dc_16 := lm.line_and_utf16_column(orig_text, int(disk_rng.pos))
	assert dl_16 == ml_16 && dc_16 == mc_16
	ml_8, mc_8 := lm.line_and_utf8_column(int(mem_rng.pos))
	dl_8, dc_8 := lm.line_and_utf8_column(int(disk_rng.pos))
	assert dl_8 == ml_8 && dc_8 == mc_8
}

fn verify_ring_bounded(c &binder.ErrorTextCache) {
	alloc_bytes := c.ring_allocated_bytes()
	assert alloc_bytes <= 32768, 'ring exceeded 32 KiB: ${alloc_bytes}'
	assert c.win_len >= 0 && c.win_len <= 4096, 'win_len exceeded 4096: ${c.win_len}'
}

fn test_p12_chunk_boundary_trivia_tokens_and_multikb_comments() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_p12_io_ast_b_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}

	// Build files where trivia and tokens straddle byte 8192 precisely:
	// 1) /* comment */ with '*/' split across 8191/8192
	// 2) /* comment **/ with '**/' split across 8190..8192
	// 3) // line comment split across 8191/8192
	// 4) NBSP (C2 A0) split across 8191/8192
	// 5) U+2028 (E2 80 A8) split across 8190..8192
	// 6) UTF-8 BOM (EF BB BF) trivia split across 8191..8193
	// 7) CRLF (\r\n) split across 8191/8192
	// 8) >20 KiB block comment before target declaration
	cases := [
		'/*' + 'x'.repeat(8189) + '*/const v1 = 1;\n',
		'/*' + 'x'.repeat(8188) + '**/const v2 = 2;\n',
		'/*' + 'x'.repeat(8187) + '*/ // line\nconst v3 = 3;\n',
		'/*' + 'x'.repeat(8187) + '*/\xc2\xa0const v4 = 4;\n',
		'/*' + 'x'.repeat(8186) + '*/\xe2\x80\xa8const v5 = 5;\n',
		'/*' + 'x'.repeat(8187) + '*/\xef\xbb\xbfconst v6 = 6;\n',
		'/*' + 'x'.repeat(8187) + '*/\r\nconst v7 = 7;\n',
		'/* ' + 'c'.repeat(20500) + ' */ export const v8 = "é😀";\n',
	]
	for idx, src in cases {
		path := os.join_path(tmp_dir, 'case_${idx}.ts')
		os.write_file(path, src) or { panic(err) }
		mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: path
			path:      path
		}, src, .ts, atoms, unsafe { nil })
		exp_root := binder.get_error_range_for_node(&sf, sf.root)
		stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
		assert stmts.len >= 1
		exp_s0 := binder.get_error_range_for_node(&sf, stmts[0])
		release_sf_text(mut sf, mem.FileId(100 + idx), src.len)

		mut c := binder.ErrorTextCache{}
		got_root := binder.get_error_range_for_node_cached(&sf, sf.root, mut c)
		got_s0 := binder.get_error_range_for_node_cached(&sf, stmts[0], mut c)
		verify_diag_line_col_utf16_utf8(src, &sf.line_map, exp_root, got_root)
		verify_diag_line_col_utf16_utf8(src, &sf.line_map, exp_s0, got_s0)
		verify_ring_bounded(&c)
		c.free()
		sf.free()
	}

	// Token straddling 8192 boundary (identifier and string literal)
	tok_src := '/*' + 'z'.repeat(8184) + '*/longIdentAcrossBoundary_0123456789;\n'
	tok_path := os.join_path(tmp_dir, 'tok_boundary.ts')
	os.write_file(tok_path, tok_src) or { panic(err) }
	mut sf_t := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tok_path
		path:      tok_path
	}, tok_src, .ts, atoms, unsafe { nil })
	exp_tok := binder.get_error_range_for_node(&sf_t, sf_t.root)
	exp_tok_pos := binder.get_range_of_token_at_position(&sf_t, 8188)
	release_sf_text(mut sf_t, mem.FileId(150), tok_src.len)
	mut ct := binder.ErrorTextCache{}
	got_tok := binder.get_error_range_for_node_cached(&sf_t, sf_t.root, mut ct)
	got_tok_pos := binder.get_range_of_token_at_position(&sf_t, 8188)
	verify_diag_line_col_utf16_utf8(tok_src, &sf_t.line_map, exp_tok, got_tok)
	assert got_tok_pos == exp_tok_pos
	verify_ring_bounded(&ct)
	ct.free()
	sf_t.free()

	// Huge >12 KiB comment before constructor keyword
	ctor_src := 'class BigC {\n  /*' + 'm'.repeat(12500) + '*/\n  constructor(x: number) {}\n}\n'
	ctor_path := os.join_path(tmp_dir, 'big_ctor.ts')
	os.write_file(ctor_path, ctor_src) or { panic(err) }
	mut sf_c := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: ctor_path
		path:      ctor_path
	}, ctor_src, .ts, atoms, unsafe { nil })
	cls_node := sf_c.tree.list_slice(sf_c.tree.statements_of(sf_c.root))[0]
	ctor_node := sf_c.tree.list_slice(sf_c.tree.members_of(cls_node))[0]
	exp_ctor := binder.get_error_range_for_node(&sf_c, ctor_node)
	release_sf_text(mut sf_c, mem.FileId(151), ctor_src.len)
	mut cc := binder.ErrorTextCache{}
	got_ctor := binder.get_error_range_for_node_cached(&sf_c, ctor_node, mut cc)
	verify_diag_line_col_utf16_utf8(ctor_src, &sf_c.line_map, exp_ctor, got_ctor)
	verify_ring_bounded(&cc)
	cc.free()
	sf_c.free()
}

fn test_p12_bom_crlf_utf16_and_8k_edge_sizes() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_p12_io_ast_bom_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}

	bom := '\xef\xbb\xbf'
	// Test both <=8188, 8189..8192 edge sizes, and >8192 sizes with BOM stripped AND BOM preserved,
	// including CRLF and non-ASCII surrogate pairs for exact UTF-16 vs UTF-8 column checks.
	pad_targets := [120, 8188, 8189, 8190, 8191, 8192, 16500]
	for i, target in pad_targets {
		mut logical := 'const emoji = "😀é中";\r\n'
		if logical.len + 40 < target {
			logical += '// ' + 'p'.repeat(target - logical.len - 40) + '\r\n'
		}
		tail := 'export class C { /*c*/ constructor() {} }\r\n'
		logical += tail
		if logical.len > target && target <= 8192 {
			// Force exact logical length when testing 8188..8192 edge cases.
			base_hdr := 'const s="😀é";\r\n'
			base_tail := '/*t*/const z=1;'
			pad_n := target - base_hdr.len - base_tail.len
			logical = base_hdr + '//' + 'q'.repeat(pad_n - 4) + '\r\n' + base_tail
			assert logical.len == target
		}
		disk_bom := bom + logical
		// Mode A: BOM stripped (matching program.v loader behavior)
		p_strip := os.join_path(tmp_dir, 'bom_strip_${i}.ts')
		os.write_file(p_strip, disk_bom) or { panic(err) }
		mut sf_s := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: p_strip
			path:      p_strip
		}, logical, .ts, atoms, unsafe { nil })
		stmts_s := sf_s.tree.list_slice(sf_s.tree.statements_of(sf_s.root))
		last_s := stmts_s[stmts_s.len - 1]
		exp_s0 := binder.get_error_range_for_node(&sf_s, sf_s.root)
		exp_sl := binder.get_error_range_for_node(&sf_s, last_s)
		release_sf_text(mut sf_s, mem.FileId(200 + i), logical.len)
		mut cs := binder.ErrorTextCache{}
		got_sl := binder.get_error_range_for_node_cached(&sf_s, last_s, mut cs)
		got_s0 := binder.get_error_range_for_node_cached(&sf_s, sf_s.root, mut cs)
		verify_diag_line_col_utf16_utf8(logical, &sf_s.line_map, exp_s0, got_s0)
		verify_diag_line_col_utf16_utf8(logical, &sf_s.line_map, exp_sl, got_sl)
		verify_ring_bounded(&cs)
		cs.free()
		sf_s.free()

		// Mode B: BOM preserved (direct parse_source_file behavior)
		p_keep := os.join_path(tmp_dir, 'bom_keep_${i}.ts')
		os.write_file(p_keep, disk_bom) or { panic(err) }
		mut sf_k := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: p_keep
			path:      p_keep
		}, disk_bom, .ts, atoms, unsafe { nil })
		stmts_k := sf_k.tree.list_slice(sf_k.tree.statements_of(sf_k.root))
		last_k := stmts_k[stmts_k.len - 1]
		exp_k0 := binder.get_error_range_for_node(&sf_k, sf_k.root)
		exp_kl := binder.get_error_range_for_node(&sf_k, last_k)
		release_sf_text(mut sf_k, mem.FileId(300 + i), disk_bom.len)
		mut ck := binder.ErrorTextCache{}
		got_kl := binder.get_error_range_for_node_cached(&sf_k, last_k, mut ck)
		got_k0 := binder.get_error_range_for_node_cached(&sf_k, sf_k.root, mut ck)
		verify_diag_line_col_utf16_utf8(disk_bom, &sf_k.line_map, exp_k0, got_k0)
		verify_diag_line_col_utf16_utf8(disk_bom, &sf_k.line_map, exp_kl, got_kl)
		verify_ring_bounded(&ck)
		ck.free()
		sf_k.free()
	}

	// Verify UTF-16 vs UTF-8 columns differ properly on emoji line and stay exact after disk pread.
	utf_src := 'const s = "😀"; /*c*/ const errVal = 1;\r\n'
	utf_path := os.join_path(tmp_dir, 'utf16_col.ts')
	os.write_file(utf_path, utf_src) or { panic(err) }
	mut sf_u := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: utf_path
		path:      utf_path
	}, utf_src, .ts, atoms, unsafe { nil })
	stmts_u := sf_u.tree.list_slice(sf_u.tree.statements_of(sf_u.root))
	vdecl := sf_u.tree.list_at(sf_u.tree.get_list_field_row(sf_u.tree.get_node_field_row(stmts_u[1],
		&ast.slot_declaration_list), &ast.slot_declarations), 0)
	exp_u := binder.get_error_range_for_node(&sf_u, vdecl)
	l16, c16 := sf_u.line_map.line_and_utf16_column(utf_src, int(exp_u.pos))
	l8, c8 := sf_u.line_map.line_and_utf8_column(int(exp_u.pos))
	assert l16 == 0 && l8 == 0
	assert c8 == c16 + 2 // 4-byte UTF-8 emoji is 2 UTF-16 code units
	release_sf_text(mut sf_u, mem.FileId(350), utf_src.len)
	mut cu := binder.ErrorTextCache{}
	got_u := binder.get_error_range_for_node_cached(&sf_u, vdecl, mut cu)
	verify_diag_line_col_utf16_utf8(utf_src, &sf_u.line_map, exp_u, got_u)
	cu.free()
	sf_u.free()
}

fn test_p12_gt_2mib_file_ring_eviction_and_no_global_retention() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_p12_io_ast_big_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}

	// Build a >2.1 MiB CRLF file with 6 spaced class constructors (exceeding the 4-slot ring).
	block := ('// pad_line_0123456789abcdefghijklmnopqrstuvwxyz\r\n').repeat(7500)
	mut src := ''
	for i in 0 .. 6 {
		src += block
		src += 'class C_${i} { /* c_${i} */ constructor() {} }\r\n'
	}
	assert src.len > 2 * 1024 * 1024
	path := os.join_path(tmp_dir, 'huge.ts')
	os.write_file(path, src) or { panic(err) }

	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: path
		path:      path
	}, src, .ts, atoms, unsafe { nil })
	stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
	assert stmts.len == 6
	mut ctors := []mem.NodeId{cap: 6}
	mut expected := []ast.TextRange{cap: 6}
	for cls in stmts {
		ctor := sf.tree.list_at(sf.tree.members_of(cls), 0)
		ctors << ctor
		expected << binder.get_error_range_for_node(&sf, ctor)
	}
	release_sf_text(mut sf, mem.FileId(400), src.len)

	mut c := binder.ErrorTextCache{}
	// Query 0, 1, 2, 3 -> fills all 4 slots.
	for i in 0 .. 4 {
		got := binder.get_error_range_for_node_cached(&sf, ctors[i], mut c)
		verify_diag_line_col_utf16_utf8(src, &sf.line_map, expected[i], got)
		verify_ring_bounded(&c)
	}
	assert c.ring_filled_slots() == 4
	// Touch slot 0 again so slot 1 becomes LRU, then load 4 and 5 (evicts 1 and 2).
	assert binder.get_error_range_for_node_cached(&sf, ctors[0], mut c) == expected[0]
	assert c.ring_slot_stamp(0) > c.ring_slot_stamp(1)
	assert binder.get_error_range_for_node_cached(&sf, ctors[4], mut c) == expected[4]
	assert binder.get_error_range_for_node_cached(&sf, ctors[5], mut c) == expected[5]
	// Slot 0 should still be resident (LRU evicted 1 and 2, NOT 0).
	assert c.ring_covers(int(expected[0].pos))
	// Clustered repeat hits all return exact ranges within <=32 KiB.
	for i in 0 .. 6 {
		got := binder.get_error_range_for_node_cached(&sf, ctors[i], mut c)
		verify_diag_line_col_utf16_utf8(src, &sf.line_map, expected[i], got)
		verify_ring_bounded(&c)
	}
	c.free()

	// Verify NO global ErrorFileCache retains huge.ts after unlink + fresh ErrorTextCache.
	os.rm(path) or {}
	mut fresh := binder.ErrorTextCache{}
	assert fresh.text == ''
	r_gone := binder.get_error_range_for_node_cached(&sf, sf.root, mut fresh)
	assert r_gone.pos == 0 && r_gone.end == 0
	assert fresh.ring_filled_slots() == 0
	fresh.free()
	sf.free()
}

fn test_p12_text_free_fast_paths_no_disk_touch() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_p12_io_ast_fast_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}
	src := 'import { a } from "m";\n' +
		'import eq = require("r");\n' +
		'export const x = 1;\n' +
		'let y = 2;\n' +
		'var z = 3;\n' +
		'type Lit="abc";\n' +
		'function* gen() { /*r*/ return 1; yield 2; yield* [3]; }\n' +
		'/*id*/ identUse;\n' +
		'type LitKw = true;\n'
	path := os.join_path(tmp_dir, 'fast.ts')
	os.write_file(path, src) or { panic(err) }
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: path
		path:      path
	}, src, .ts, atoms, unsafe { nil })
	assert sf.parse_diagnostics.len == 0

	stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
	assert stmts.len == 9
	var_decl_list := sf.tree.get_node_field_row(stmts[2], &ast.slot_declaration_list)
	let_decl_list := sf.tree.get_node_field_row(stmts[3], &ast.slot_declaration_list)
	var_decl_list2 := sf.tree.get_node_field_row(stmts[4], &ast.slot_declaration_list)
	lit_type := sf.tree.get_node_field_row(stmts[5], &ast.slot_type)
	gen_body := sf.tree.get_node_field_row(stmts[6], &ast.slot_body)
	gen_stmts := sf.tree.list_slice(sf.tree.statements_of(gen_body))
	y1 := sf.tree.expression_of(gen_stmts[1])
	y2 := sf.tree.expression_of(gen_stmts[2])
	ident_stmt := stmts[7]
	lit_kw_type := sf.tree.get_node_field_row(stmts[8], &ast.slot_type)

	nodes := [stmts[0], stmts[1], stmts[2], var_decl_list, stmts[3], let_decl_list, stmts[4],
		var_decl_list2, lit_type, lit_kw_type, gen_stmts[0], y1, y2, ident_stmt]
	mut exp := []ast.TextRange{cap: nodes.len}
	for n in nodes {
		exp << binder.get_error_range_for_node(&sf, n)
	}

	// Remove file from disk BEFORE creating ErrorTextCache — every single fast path must succeed with zero I/O!
	os.rm(path) or {}
	release_sf_text(mut sf, mem.FileId(500), src.len)
	mut c := binder.ErrorTextCache{}
	for i, n in nodes {
		got := binder.get_error_range_for_node_cached(&sf, n, mut c)
		assert got == exp[i], 'fast-path mismatch i=${i} kind=${sf.kind(n)}: got=${got} exp=${exp[i]}'
		assert c.win_len == 0, 'fast-path touched disk for kind=${sf.kind(n)}'
		assert c.ring_filled_slots() == 0
	}
	c.free()
	sf.free()
}

struct WorkerArgs {
	sf       &ast.SourceFileData
	nodes    []mem.NodeId
	expected []ast.TextRange
	iters    int
}

fn worker_check_spans(args WorkerArgs) {
	mut c := binder.ErrorTextCache{}
	for _ in 0 .. args.iters {
		for i, n in args.nodes {
			got := binder.get_error_range_for_node_cached(args.sf, n, mut c)
			assert got == args.expected[i], 'thread mismatch i=${i}: got=${got} exp=${args.expected[i]}'
			// Also exercise the TLS-backed uncached helper concurrently under TSan.
			got_u := binder.get_error_range_for_node(args.sf, n)
			assert got_u == args.expected[i], 'thread uncached mismatch i=${i}: got=${got_u} exp=${args.expected[i]}'
		}
		verify_ring_bounded(&c)
	}
	c.free()
}

fn test_p12_concurrent_threads_and_declaration_name_to_string() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_p12_io_ast_mt_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}
	mut src := ''
	for i in 0 .. 10 {
		src += ('// pad_${i}_0123456789abcdef\r\n').repeat(150)
		src += 'class MT_${i} { /* c */ constructor() {} [sym_${i}](): number { return ${i}; } }\r\n'
	}
	path := os.join_path(tmp_dir, 'mt.ts')
	os.write_file(path, src) or { panic(err) }
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: path
		path:      path
	}, src, .ts, atoms, unsafe { nil })
	stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
	mut nodes := []mem.NodeId{}
	mut expected := []ast.TextRange{}
	mut comp_names := []mem.NodeId{}
	mut comp_exp := []string{}
	for cls in stmts {
		ms := sf.tree.list_slice(sf.tree.members_of(cls))
		nodes << ms[0]
		expected << binder.get_error_range_for_node(&sf, ms[0])
		nm := binder.get_name_of_declaration(&sf, ms[1])
		comp_names << nm
		comp_exp << binder.declaration_name_to_string(&sf, nm)
	}
	release_sf_text(mut sf, mem.FileId(600), src.len)

	for i, nm in comp_names {
		assert binder.declaration_name_to_string(&sf, nm) == comp_exp[i]
	}

	args := WorkerArgs{
		sf:       &sf
		nodes:    nodes
		expected: expected
		iters:    4
	}
	mut threads := []thread{}
	for _ in 0 .. 8 {
		threads << spawn worker_check_spans(args)
	}
	for t in threads {
		t.wait()
	}
	sf.free()
}
