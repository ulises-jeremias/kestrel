module mem_diag_fs

import src.ast
import src.mem
import src.scanner

fn test_wave44_scanner_fast_and_outlined_paths() {
	atoms := mem.new_atom_table()

	// 1. Deep indent (>8 spaces/tabs), CRLF, LF, tabs, plus 9..16 char identifiers right up to EOF
	deep_indent := ' '.repeat(24)
	src1 := '${deep_indent}const\t\t\tlongIdentifier16 = 42;\r\n\t\t\t\t\t\tlet\t\tmidIdent9 = 3.1415;\nconst exactFourteen'
	mut sc1 := scanner.new_scanner(src1, .standard, .es_next, atoms)
	defer {
		sc1.free()
	}
	assert sc1.scan() == .const_keyword
	assert sc1.scan() == .identifier
	assert atoms.text_view(sc1.token_atom()) == 'longIdentifier16'
	assert sc1.scan() == .equals_token
	assert sc1.scan() == .numeric_literal
	assert sc1.scan() == .semicolon_token
	assert sc1.scan() == .let_keyword
	assert sc1.has_preceding_line_break()
	assert sc1.scan() == .identifier
	assert atoms.text_view(sc1.token_atom()) == 'midIdent9'
	assert sc1.scan() == .equals_token
	assert sc1.scan() == .numeric_literal
	assert sc1.scan() == .semicolon_token
	assert sc1.scan() == .const_keyword
	assert sc1.has_preceding_line_break()
	assert sc1.scan() == .identifier
	assert atoms.text_view(sc1.token_atom()) == 'exactFourteen'
	assert sc1.scan() == .end_of_file

	// 2. Numeric fast vs slow paths (0, decimals, .5, 1_000, hex, bin, oct, legacy oct, scientific, bigint)
	num_src := '0 7 123 45.67 .5 1_000 0xff 0b1010 0o77 077 089 1.5e-3 999n'
	mut sc2 := scanner.new_scanner(num_src, .standard, .es_next, atoms)
	defer {
		sc2.free()
	}
	mut num_kinds := []ast.SyntaxKind{}
	for {
		t := sc2.scan()
		if t == .end_of_file {
			break
		}
		num_kinds << t
	}
	assert num_kinds.len == 13
	for i in 0 .. 12 {
		assert num_kinds[i] == .numeric_literal
	}
	assert num_kinds[12] == .big_int_literal

	// 3. Outlined UTF-8, NBSP (\u00a0), LS (\u2028), and conflict marker paths
	utf_src := '\u00a0const\u2028café = 1;\n<<<<<<< HEAD\nconst after = 2;\n'
	mut sc3 := scanner.new_scanner(utf_src, .standard, .es_next, atoms)
	defer {
		sc3.free()
	}
	assert sc3.scan() == .const_keyword
	assert sc3.scan() == .identifier
	assert sc3.has_preceding_line_break()
	assert sc3.token_value() == 'café'
	assert sc3.scan() == .equals_token
	assert sc3.scan() == .numeric_literal
	assert sc3.scan() == .semicolon_token
	// Conflict marker skipped as trivia when skip_trivia = true
	assert sc3.scan() == .const_keyword
	assert sc3.scan() == .identifier
	assert atoms.text_view(sc3.token_atom()) == 'after'
}

fn test_wave44_maps_rehash_noinline_and_shared_stress() {
	mut fm32 := mem.new_flat_map_u32(4)
	defer {
		fm32.free()
	}
	mut fm := mem.new_flat_map[u32](4)
	defer {
		fm.free()
	}
	mut fm64 := mem.new_flat_map_u64[u32](4)
	defer {
		fm64.free()
	}
	mut sm64 := mem.new_swiss_map_u64[u32](4)
	defer {
		sm64.free()
	}

	for i in u32(1) .. u32(1500) {
		fm32.set(i * 17, i)
		fm.set(i * 19, i)
		fm64.set(u64(i) * 1000003, i)
		sm64.set(u64(i) * 1000003, i)
	}
	for i in u32(1) .. u32(1500) {
		assert (fm32.get(i * 17) or { u32(0) }) == i
		assert (fm.get(i * 19) or { u32(0) }) == i
		assert (fm64.get(u64(i) * 1000003) or { u32(0) }) == i
		assert (sm64.get(u64(i) * 1000003) or { u32(0) }) == i
	}
}
