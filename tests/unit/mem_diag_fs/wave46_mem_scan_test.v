module mem_diag_fs

import os
import src.ast
import src.cli
import src.fs
import src.mem
import src.scanner

fn test_wave46_scanner_first_dot_trivia_strings_and_eof_names() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	// 1. first_dot dispatch: ., ..., .5, .., ?.5, trailing . at EOF
	dot_src := 'a.b ...c .5 .. d?.5 e.'
	mut sc := scanner.new_scanner(dot_src, ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
		atoms)
	defer {
		sc.free()
	}
	mut kinds := []ast.SyntaxKind{}
	for {
		k := sc.scan()
		kinds << k
		if k == .end_of_file {
			break
		}
	}
	assert kinds == [
		ast.SyntaxKind.identifier, // a
		.dot_token,
		.identifier, // b
		.dot_dot_dot_token,
		.identifier, // c
		.numeric_literal, // .5
		.dot_token,
		.dot_token,
		.identifier, // d
		.question_token,
		.numeric_literal, // .5
		.identifier, // e
		.dot_token,
		.end_of_file,
	]

	// 2. skip_trivia_slow + newline indentation + long spaces + operators with << / >> vs conflict markers
	op_src := 'a << b\n    c >> d\r\n\t\te >>> f\n                "ok" \'hi\''
	mut sc2 := scanner.new_scanner(op_src, ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
		atoms)
	defer {
		sc2.free()
	}
	mut op_kinds := []ast.SyntaxKind{}
	for {
		k := sc2.scan()
		op_kinds << k
		if k == .end_of_file {
			break
		}
	}
	assert op_kinds == [
		ast.SyntaxKind.identifier,
		.less_than_less_than_token,
		.identifier,
		.identifier,
		.greater_than_greater_than_token,
		.identifier,
		.identifier,
		.greater_than_greater_than_greater_than_token,
		.identifier,
		.string_literal,
		.string_literal,
		.end_of_file,
	]

	// 3. Unterminated string (newline & EOF) and unterminated template literal
	unterm_src := '"abc\n\'eof_str'
	mut sc3 := scanner.new_scanner(unterm_src, ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
		atoms)
	defer {
		sc3.free()
	}
	assert sc3.scan() == .string_literal
	assert sc3.token_value() == 'abc'
	assert (sc3.token_flags() & ast.tok_unterminated) != 0
	assert sc3.scan() == .string_literal
	assert sc3.token_value() == 'eof_str'
	assert (sc3.token_flags() & ast.tok_unterminated) != 0
	assert sc3.scan() == .end_of_file

	tpl_src := '`unclosed_\${`back_unterm'
	mut sc4 := scanner.new_scanner(tpl_src, ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
		atoms)
	defer {
		sc4.free()
	}
	assert sc4.scan() == .template_head
	assert sc4.token_value() == 'unclosed_'
	assert sc4.scan() == .no_substitution_template_literal
	assert sc4.token_value() == 'back_unterm'
	assert (sc4.token_flags() & ast.tok_unterminated) != 0

	// 4. Identifiers near EOF (1..16 bytes exercising load_short_words_tail) and >32B identifiers
	for len in 1 .. 17 {
		mut ident := ''
		for j in 0 .. len {
			ident += '${u8(`a` + (j % 26)).ascii_str()}'
		}
		mut sc_tail := scanner.new_scanner(ident, ast.LanguageVariant.standard, ast.ScriptTarget.es_next,
			atoms)
		assert sc_tail.scan() == .identifier
		aid := sc_tail.token_atom()
		assert aid != mem.empty_atom_id
		assert atoms.text_view(aid) == ident
		sc_tail.free()
	}

	very_long := 'veryLongTypeScriptIdentifierExceedingThirtyTwoBytes_AlphaBetaGamma'
	assert very_long.len > 32
	mut sc_long := scanner.new_scanner('${very_long} ${very_long}', ast.LanguageVariant.standard,
		ast.ScriptTarget.es_next, atoms)
	defer {
		sc_long.free()
	}
	assert sc_long.scan() == .identifier
	a1 := sc_long.token_atom()
	assert sc_long.scan() == .identifier
	a2 := sc_long.token_atom()
	assert a1 == a2
	assert atoms.text_view(a1) == very_long
}

fn w46_pair_create(ctx voidptr) u32 {
	return u32(uint(ctx))
}

fn w46_set_eq(ctx voidptr, existing u32) bool {
	return existing == u32(uint(ctx))
}

fn w46_set_alloc(ctx voidptr) u32 {
	return u32(uint(ctx))
}

fn test_wave46_shared_pair_special_keys_atom_tail_and_name_cache_very_long() {
	// 1. SharedPairMap special sentinel keys + regular keys with reserve_or_get & insert_or_get
	mut pm := mem.new_shared_pair_map_total(64)
	defer {
		pm.free()
	}
	specials := [u64(0), u64(0xffff_ffff_ffff_fffe), u64(0xffff_ffff_ffff_ffff)]
	for idx, k in specials {
		assert pm.get(k) == none
		v := u32(100 + idx)
		assert pm.reserve_or_get(k, unsafe { voidptr(uint(v)) }, w46_pair_create) == v
		if val := pm.get(k) {
			assert val == v
		} else {
			assert false
		}
		assert pm.insert_or_get(k, 999) == v
	}
	for i in 1 .. 64 {
		k := u64(i) * 11400714819323198485
		assert pm.reserve_or_get(k, unsafe { voidptr(uint(i)) }, w46_pair_create) == u32(i)
		if val := pm.get(k) {
			assert val == u32(i)
		} else {
			assert false
		}
	}

	// 2. SharedHandleSet concurrent find_or_insert_ctx / find_ctx / contains
	mut hs := mem.new_shared_handle_set_total(128)
	defer {
		hs.free()
	}
	for i in 1 .. 80 {
		h := mem.hash_u32(u32(i))
		got := hs.find_or_insert_ctx(h, unsafe { voidptr(uint(i)) }, w46_set_eq, w46_set_alloc)
		assert got == u32(i)
		assert hs.contains(h, u32(i))
		assert hs.find_ctx(h, unsafe { voidptr(uint(i)) }, w46_set_eq) == u32(i)
	}

	// 3. NameCache.get_or_intern_very_long + load_short_words_tail direct coverage
	mut atoms := mem.new_preseeded_atom_table()
	mut nc := mem.new_name_cache()
	defer {
		nc.free()
		atoms.free()
	}
	text := 'abcdefghijklmno_super_long_identifier_name_that_exceeds_32_bytes'
	bytes := text.bytes()
	aid1 := nc.get_or_intern_very_long(mut atoms, bytes, 0, bytes.len)
	aid2 := nc.get_or_intern_very_long(mut atoms, bytes, 0, bytes.len)
	assert aid1 != mem.empty_atom_id && aid1 == aid2
	assert atoms.text_view(aid1) == text

	tail_src := 'x123456789abcde'.bytes()
	for len in 1 .. tail_src.len + 1 {
		pos := tail_src.len - len
		lo, hi := mem.load_short_words_tail(tail_src, pos, len)
		lo_full, hi_full := mem.load_short_words(tail_src, pos, len)
		assert lo == lo_full && hi == hi_full
	}

	// 4. jemalloc_conf decay + cli fatal config error branch (no array literal allocations)
	_ = mem.configure_allocator_decay(200, 0)
	tmp := os.join_path(os.temp_dir(), 'kestrel_w46_cli_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	cfg_path := os.join_path(tmp, 'tsconfig.json')
	os.write_file(cfg_path, '{"files": []}') or { panic(err) }
	mut out_buf := ''
	out_ptr := voidptr(&out_buf)
	fsys := fs.new_os_fs()
	rc := cli.run_with_io(['kestrel', '-p', cfg_path, '--pretty', 'false'], tmp, fsys,
		cli.CliIo{
			out_fn: fn [out_ptr] (s string) {
				unsafe {
					mut p := &string(out_ptr)
					*p += s
				}
			}
			err_fn: fn (s string) {}
			is_tty: false
		})
	assert rc != 0
	assert out_buf.contains('TS18002') || out_buf.contains('TS18003')
}
