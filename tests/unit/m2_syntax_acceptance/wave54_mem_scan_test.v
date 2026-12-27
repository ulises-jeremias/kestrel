module m2_syntax_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser
import src.scanner

fn w54_eq_cb(ctx voidptr, id u32) bool {
	target := unsafe { &u32(ctx) }
	return id == *target
}

fn w54_alloc_cb(ctx voidptr) u32 {
	return *unsafe { &u32(ctx) }
}

fn w54_create_pair_cb(ctx voidptr) u32 {
	return *unsafe { &u32(ctx) }
}

fn test_wave54_atom_shard_packed_line0_and_lockfree_probe() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut ids := []mem.AtomId{}
	mut names := []string{}
	// Insert > 600 distinct atoms spanning short, medium, and > 32B lengths across shards
	for i in 0 .. 640 {
		s := if i % 3 == 0 {
			'w54_a_${i}'
		} else if i % 3 == 1 {
			'wave54MediumIdentifier_${i}_ok'
		} else {
			'wave54VeryLongCamelCaseIdentifierName_${i}_segment_extra'
		}
		names << s
		ids << atoms.intern(s)
	}
	for i, id in ids {
		assert atoms.text_view(id) == names[i]
		assert atoms.text(id) == names[i]
		assert atoms.len_of(id) == names[i].len
		assert atoms.equals_str(id, names[i])
		assert atoms.intern(names[i]) == id
		assert atoms.get(names[i]) or { mem.empty_atom_id } == id
	}
	// Preseeded well-known atoms still resolve properly
	id_len := atoms.intern('length')
	assert atoms.text_view(id_len) == 'length'
	assert atoms.equals_str(id_len, 'length')
}

fn test_wave54_shared_handle_set_and_pair_map_inline_array_grow_shrink() {
	mut hs := mem.new_shared_handle_set_with_cap(16)
	defer {
		hs.free()
	}
	// Force multiple shard growths -> exercises SharedSetShardCold & single-alloc SharedSetArray
	for i in u32(1) .. u32(2500) {
		mut val := i
		got := hs.find_or_insert_ctx(i * u32(2654435761), unsafe { voidptr(&val) }, w54_eq_cb,
			w54_alloc_cb)
		assert got == i
		assert hs.contains(i * u32(2654435761), i)
		assert hs.find_ctx(i * u32(2654435761), unsafe { voidptr(&val) }, w54_eq_cb) == i
	}
	assert hs.count() == 2499
	hs.shrink()
	assert hs.count() == 2499

	mut pm := mem.new_shared_pair_map_with_cap(16)
	defer {
		pm.free()
	}
	// Sentinel keys + heavy regular growth -> exercises SharedPairShardCold & inline words_ptr()
	assert pm.insert_or_get(0, 101) == 101
	assert pm.insert_or_get(u64(0xffff_ffff_ffff_fffe), 202) == 202
	assert pm.insert_or_get(u64(0xffff_ffff_ffff_ffff), 303) == 303
	for i in u64(1) .. u64(2500) {
		mut v := u32(i * 3)
		assert pm.reserve_or_get(i * 11400714819323198485, unsafe { voidptr(&v) }, w54_create_pair_cb) == v
		got := pm.get(i * 11400714819323198485) or { u32(0) }
		assert got == v
	}
	assert pm.get(0) or { 0 } == 101
	assert pm.get(u64(0xffff_ffff_ffff_fffe)) or { 0 } == 202
	assert pm.get(u64(0xffff_ffff_ffff_ffff)) or { 0 } == 303
	assert pm.count() == 2502
	pm.shrink()
	assert pm.count() == 2502
}

fn test_wave54_scanner_lazy_templates_regex_jsx_and_simd_idents() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	// 1. Lazy unescaped templates + empty template parts + escaped + CRLF normalization
	src_tpl := '`` `hello` `\${a}\${b}` `line1\r\nline2\\t` `end`'
	mut sc := scanner.new_scanner(src_tpl, .standard, .es_next, atoms)
	defer {
		sc.free()
	}
	assert sc.scan() == .no_substitution_template_literal
	assert sc.token_value() == ''
	assert sc.scan() == .no_substitution_template_literal
	assert sc.token_value() == 'hello'
	assert sc.scan() == .template_head
	assert sc.token_value() == ''
	assert sc.scan() == .identifier
	assert sc.scan() == .close_brace_token
	assert sc.re_scan_template_token(false) == .template_middle
	assert sc.token_value() == ''
	assert sc.scan() == .identifier
	assert sc.scan() == .close_brace_token
	assert sc.re_scan_template_token(false) == .template_tail
	assert sc.token_value() == ''
	assert sc.scan() == .no_substitution_template_literal
	assert sc.token_value() == 'line1\nline2\t'

	// 2. Lazy terminated regex literal
	mut sc_re := scanner.new_scanner('/foo\\/bar/gi', .standard, .es_next, atoms)
	defer {
		sc_re.free()
	}
	assert sc_re.scan() == .slash_token
	assert sc_re.re_scan_slash_token(true) == .regular_expression_literal
	assert sc_re.token_value() == '/foo\\/bar/gi'

	// 3. JSX identifier (plain and escaped)
	mut sc_jsx := scanner.new_scanner('data-test-id foo\\u0061-bar', .jsx, .es_next, atoms)
	defer {
		sc_jsx.free()
	}
	assert sc_jsx.scan() == .identifier
	assert sc_jsx.scan_jsx_identifier() == .identifier
	assert sc_jsx.token_value() == 'data-test-id'
	assert atoms.text_view(sc_jsx.token_atom()) == 'data-test-id'
	assert sc_jsx.scan() == .identifier
	assert sc_jsx.scan_jsx_identifier() == .identifier
	assert sc_jsx.token_value() == 'fooa-bar'

	// 4. 32B+ SIMD identifier scanning + scan_ascii_ident_simd
	long_id := 'veryLongIdentifierName_0123456789_ABCDEFGHIJKLMNOPQRSTUVWXYZ_end'
	mut sc_long := scanner.new_scanner('a ${long_id} ${long_id}_2', .standard, .es_next,
		atoms)
	defer {
		sc_long.free()
	}
	assert sc_long.scan() == .identifier
	assert sc_long.token_value() == 'a'
	assert sc_long.scan() == .identifier
	assert sc_long.token_value() == long_id
	assert sc_long.scan() == .identifier
	assert sc_long.token_value() == '${long_id}_2'

	buf := ('${long_id};').bytes()
	assert mem.scan_ascii_ident_simd(buf, 0, buf.len) == long_id.len
}

fn test_wave54_ast_freeze_and_binder_identifier_flow() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	src := 'export function calc(x: number, y: number): number { const z = x + y; return z; }\n'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w54_bind.ts'
		path:      '/w54_bind.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	assert sf.tree.is_frozen()
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.symbol_count >= 4
	assert bf.flow_count > 0
}
