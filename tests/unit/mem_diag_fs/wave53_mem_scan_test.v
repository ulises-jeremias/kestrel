module mem_diag_fs

import os
import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser
import src.scanner

fn test_wave53_error_file_cache_backward_window_and_length_mismatch() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	pid := os.getpid()
	tmp_big := os.join_path(os.temp_dir(), 'kestrel_w53_big_${pid}.ts')
	// > 5 KiB file so backward window alignment (start_pos - 1024) and full-file cache are exercised
	src := ('// pad_line_0123456789abcdef\n').repeat(220) +
		'export const firstErr = 1;\nexport const secondErr = 2;\n'
	os.write_file(tmp_big, src) or { panic(err) }
	defer {
		os.rm(tmp_big) or {}
	}

	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_big
		path:      tmp_big
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
	assert stmts.len == 2
	exp0 := binder.get_error_range_for_node(&sf, stmts[0])
	exp1 := binder.get_error_range_for_node(&sf, stmts[1])

	sf.text_len_cached = u32(src.len)
	sf.text = ''

	mut ec := binder.ErrorTextCache{}
	defer {
		ec.free()
	}
	// Query stmts[1] first (populates aligned [pos-1024..]), then stmts[0] backward within same 1KB window!
	assert binder.get_error_range_for_node_cached(&sf, stmts[1], mut ec) == exp1
	assert ec.win_len > 0 && ec.win_len <= 4096
	assert binder.get_error_range_for_node_cached(&sf, stmts[0], mut ec) == exp0

	// Unlink file on disk -> ErrorFileCache must still serve both uncached and cached lookups
	os.rm(tmp_big) or {}
	assert binder.get_error_range_for_node(&sf, stmts[1]) == exp1
	assert binder.get_error_range_for_node(&sf, stmts[0]) == exp0

	// Verify fstat rejects mismatched file length on disk
	tmp_mis := os.join_path(os.temp_dir(), 'kestrel_w53_mis_${pid}.ts')
	src_mis := 'export const mismatch = 1;\n'
	os.write_file(tmp_mis, src_mis) or { panic(err) }
	defer {
		os.rm(tmp_mis) or {}
	}
	mut sf_mis := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_mis
		path:      tmp_mis
	}, src_mis, .ts, atoms, unsafe { nil })
	defer {
		sf_mis.free()
	}
	os.write_file(tmp_mis, src_mis + '// appended on disk') or { panic(err) }
	sf_mis.text_len_cached = u32(src_mis.len)
	sf_mis.text = ''
	mut ec_mis := binder.ErrorTextCache{}
	defer {
		ec_mis.free()
	}
	// Should fall back safely without crash or out-of-bounds read
	r_mis := binder.get_error_range_for_node_cached(&sf_mis, sf_mis.root, mut ec_mis)
	assert r_mis.pos >= 0

	// Unlink separate files BEFORE any error cache warm-up: zero-trivia compound nodes
	// (expression_statement, call_expression, property_access_expression, binary_expression,
	// type_reference) must resolve via leftmost-leaf exact token length without touching disk!
	tmp_zero := os.join_path(os.temp_dir(), 'kestrel_w53_zero_${pid}.ts')
	src_zero := 'fooBar.baz(qux);type Alias=FooType;'
	os.write_file(tmp_zero, src_zero) or { panic(err) }
	mut sf_z := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_zero
		path:      tmp_zero
	}, src_zero, .ts, atoms, unsafe { nil })
	defer {
		sf_z.free()
	}
	os.rm(tmp_zero) or {}
	z_stmts := sf_z.tree.list_slice(sf_z.tree.statements_of(sf_z.root))
	assert z_stmts.len == 2
	z_call := sf_z.tree.expression_of(z_stmts[0])
	z_prop := sf_z.tree.as_call_expr(z_call).expression
	z_type_node := sf_z.tree.as_type_alias_decl(z_stmts[1]).type_node
	exp_stmt := binder.get_error_range_for_node(&sf_z, z_stmts[0])
	exp_call := binder.get_error_range_for_node(&sf_z, z_call)
	exp_prop := binder.get_error_range_for_node(&sf_z, z_prop)
	exp_type := binder.get_error_range_for_node(&sf_z, z_type_node)
	sf_z.text_len_cached = u32(src_zero.len)
	sf_z.text = ''
	mut ec_z := binder.ErrorTextCache{}
	defer {
		ec_z.free()
	}
	assert binder.get_error_range_for_node_cached(&sf_z, z_stmts[0], mut ec_z) == exp_stmt
	assert binder.get_error_range_for_node_cached(&sf_z, z_call, mut ec_z) == exp_call
	assert binder.get_error_range_for_node_cached(&sf_z, z_prop, mut ec_z) == exp_prop
	assert binder.get_error_range_for_node_cached(&sf_z, z_type_node, mut ec_z) == exp_type
	assert ec_z.win_len == 0

	tmp_bin := os.join_path(os.temp_dir(), 'kestrel_w53_bin_${pid}.ts')
	src_bin := 'alpha + beta;'
	os.write_file(tmp_bin, src_bin) or { panic(err) }
	mut sf_b := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_bin
		path:      tmp_bin
	}, src_bin, .ts, atoms, unsafe { nil })
	defer {
		sf_b.free()
	}
	os.rm(tmp_bin) or {}
	b_stmts := sf_b.tree.list_slice(sf_b.tree.statements_of(sf_b.root))
	assert b_stmts.len == 1
	b_bin := sf_b.tree.expression_of(b_stmts[0])
	exp_bin := binder.get_error_range_for_node(&sf_b, b_bin)
	sf_b.text_len_cached = u32(src_bin.len)
	sf_b.text = ''
	mut ec_b := binder.ErrorTextCache{}
	defer {
		ec_b.free()
	}
	assert binder.get_error_range_for_node_cached(&sf_b, b_bin, mut ec_b) == exp_bin
	assert ec_b.win_len == 0

	// Verify leading whitespace trivia is NOT skipped by node_has_exact_zero_leading_trivia
	tmp_sp := os.join_path(os.temp_dir(), 'kestrel_w53_sp_${pid}.ts')
	src_sp := 'type Alias = FooType;'
	os.write_file(tmp_sp, src_sp) or { panic(err) }
	defer {
		os.rm(tmp_sp) or {}
	}
	mut sf_sp := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_sp
		path:      tmp_sp
	}, src_sp, .ts, atoms, unsafe { nil })
	defer {
		sf_sp.free()
	}
	sp_stmts := sf_sp.tree.list_slice(sf_sp.tree.statements_of(sf_sp.root))
	sp_type := sf_sp.tree.as_type_alias_decl(sp_stmts[0]).type_node
	sf_sp.text_len_cached = u32(src_sp.len)
	sf_sp.text = ''
	mut ec_sp := binder.ErrorTextCache{}
	defer {
		ec_sp.free()
	}
	tr_sp := binder.get_error_range_for_node_cached(&sf_sp, sp_type, mut ec_sp)
	assert tr_sp.pos == 13 && tr_sp.end == 20
}

fn test_wave53_name_cache_l0_256_and_long_4096_identifiers() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut names := []string{}
	// Mix 1..16B and 17..34B identifiers across multiple passes
	for i in 0 .. 40 {
		names << 'id_${i}'
		names << 'longCamelCaseIdent_${i}_extra'
		names << 'veryLongCamelCaseIdentifierName_${i}'
	}
	src := names.join(' ')
	mut nc := scanner.acquire_name_cache(atoms)
	mut sc := scanner.Scanner{}
	scanner.init_scanner_into_with_cache(mut sc, src, .standard, .es_next, atoms, nc)
	for pass in 0 .. 3 {
		sc.reset_state(0)
		for expected in names {
			tok := sc.scan()
			assert tok == .identifier, 'pass=${pass} name=${expected}'
			assert atoms.text_view(sc.token_atom()) == expected
		}
		assert sc.scan() == .end_of_file
	}
	sc.free()
	nc = sc.name_cache
	scanner.release_name_cache(mut nc, atoms)
}

fn test_wave53_ast_large_texts_cap_and_binder_slabs() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	// Verify init_ast_tree_sized_into idiv-free is_dts_hint check + tight <= 96 initial text cap
	mut huge := ast.new_ast_tree_sized(32768, 700, 1600, 4, atoms)
	defer {
		huge.free()
	}
	assert huge.init_text_cap == 96
	mut fh := ast.new_node_factory(&huge, true)
	for i in 0 .. 200 {
		lit := fh.new_literal(.string_literal, 'str_w53_${i}', ast.tf_none, 0, 5, ast.nf_none)
		assert huge.literal_text(lit) == 'str_w53_${i}'
	}
	huge.freeze()
	assert huge.texts.len == 201

	// Verify UnmanagedMapU32 shrink_to_fit_readonly keeps <= 32 cap and compacts >= 64
	mut um_small := binder.new_unmanaged_map_u32(16)
	for k in u32(1) .. u32(8) {
		um_small.set_nonzero(k, k * 10)
	}
	um_small.shrink_to_fit_readonly()
	for k in u32(1) .. u32(8) {
		assert um_small.get_or_zero(k) == k * 10
	}
	um_small.free()

	mut um_big := binder.new_unmanaged_map_u32(256)
	for k in u32(1) .. u32(10) {
		um_big.set_nonzero(k, k * 7)
	}
	um_big.shrink_to_fit_readonly()
	assert um_big.alloc_bytes() <= 32 * sizeof(u64)
	for k in u32(1) .. u32(10) {
		assert um_big.get_or_zero(k) == k * 7
	}
	um_big.free()

	// Verify full bind + freeze on dense TS file
	mut ts_src := ''
	for i in 0 .. 40 {
		ts_src += 'export function fn_${i}(a_${i}: number): number { if (a_${i} > 0) return a_${i}; return 0; }\n'
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'dense_w53.ts'
		path:      '/dense_w53.ts'
	}, ts_src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.symbol_count >= 40
}
