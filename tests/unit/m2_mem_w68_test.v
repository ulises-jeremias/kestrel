module main

import src.ast
import src.mem
import src.parser
import src.scanner
import sync.stdatomic

struct W68SetCtx {
	val u32
}

struct W68ThreadArg {
	tid     int
	n_items int
	set     &mem.SharedHandleSet = unsafe { nil }
	pmap    &mem.SharedPairMap   = unsafe { nil }
	atoms   &mem.AtomTable       = unsafe { nil }
mut:
	err_flag &u64 = unsafe { nil }
}

fn w68_set_eq(ctx voidptr, existing u32) bool {
	c := unsafe { &W68SetCtx(ctx) }
	return existing == c.val
}

fn w68_set_alloc(ctx voidptr) u32 {
	c := unsafe { &W68SetCtx(ctx) }
	return c.val
}

fn w68_concurrent_worker(arg &W68ThreadArg) {
	mut set := unsafe { arg.set }
	mut pmap := unsafe { arg.pmap }
	mut atoms := unsafe { arg.atoms }
	for i in 1 .. arg.n_items + 1 {
		uid := u32(i * 11 + (arg.tid & 1))
		h := u32(uid * u32(2654435761))
		ctx := W68SetCtx{
			val: uid
		}
		got := set.find_or_insert_ctx(h, voidptr(&ctx), w68_set_eq, w68_set_alloc)
		if got != uid {
			stdatomic.store_u64(arg.err_flag, 1)
		}
		if !set.contains(h, uid) {
			stdatomic.store_u64(arg.err_flag, 2)
		}
		k := (u64(uid) << 32) | u64(uid ^ u32(0x5a5a_a5a5))
		pctx := W68SetCtx{
			val: uid + 7
		}
		if (i & 1) == 0 {
			res := pmap.reserve_or_get(k, voidptr(&pctx), w68_set_alloc)
			if res != uid + 7 {
				stdatomic.store_u64(arg.err_flag, 3)
			}
		} else {
			v := pmap.insert_or_get(k, uid + 7)
			if v != uid + 7 {
				stdatomic.store_u64(arg.err_flag, 4)
			}
		}
		s1 := match i & 3 {
			0 { 'x' }
			1 { 'id' }
			2 { 'ctx' }
			else { 'sharedConcurrentLongIdentifierKey' }
		}
		aid := atoms.intern(s1)
		if aid == mem.empty_atom_id {
			stdatomic.store_u64(arg.err_flag, 5)
		}
	}
}

fn test_w68_concurrent_shared_set_pair_map_and_shrink() {
	mut set := mem.new_shared_handle_set(16)
	mut pmap := mem.new_shared_pair_map_with_cap(16)
	mut atoms := mem.new_atom_table()
	atoms.preseed_well_known_atoms()
	defer {
		set.free()
		pmap.free()
		atoms.free()
	}

	mut err_flag := u64(0)
	n_threads := 8
	n_items := 900
	mut threads := []thread{cap: n_threads}
	mut args := []W68ThreadArg{len: n_threads}
	for t in 0 .. n_threads {
		args[t] = W68ThreadArg{
			tid:      t
			n_items:  n_items
			set:      set
			pmap:     pmap
			atoms:    atoms
			err_flag: &err_flag
		}
		arg_ptr := unsafe { &args[t] }
		threads << spawn w68_concurrent_worker(arg_ptr)
	}
	threads.wait()
	assert stdatomic.load_u64(&err_flag) == 0

	assert pmap.insert_or_get(0, 111) == 111
	assert (pmap.get(0) or { u32(0) }) == 111
	assert pmap.insert_or_get(u64(0xffff_ffff_ffff_fffe), 222) == 222
	assert (pmap.get(u64(0xffff_ffff_ffff_fffe)) or { u32(0) }) == 222
	assert pmap.insert_or_get(u64(0xffff_ffff_ffff_ffff), 333) == 333
	assert (pmap.get(u64(0xffff_ffff_ffff_ffff)) or { u32(0) }) == 333

	set.shrink()
	pmap.shrink()
	for i in 1 .. n_items + 1 {
		for p in 0 .. 2 {
			uid := u32(i * 11 + p)
			h := u32(uid * u32(2654435761))
			assert set.contains(h, uid)
			k := (u64(uid) << 32) | u64(uid ^ u32(0x5a5a_a5a5))
			assert (pmap.get(k) or { u32(0) }) == uid + 7
		}
	}
}

fn test_w68_scratch_arena_mark_rewind_and_chunks() {
	mut sa := mem.new_scratch_arena(0)
	defer {
		sa.free()
	}
	m_empty := sa.mark()
	assert m_empty.used_bytes() == 0

	p1 := sa.alloc_zeroed(64, 16)
	assert !isnil(p1)
	assert sa.used_bytes() == 64

	m1 := sa.mark()
	p2 := sa.alloc_raw(128, 8)
	assert !isnil(p2)
	assert sa.used_bytes() == 192
	sa.rewind(m1)
	assert sa.used_bytes() == 64

	big := sa.alloc_raw(8192, 16)
	assert !isnil(big)
	assert sa.used_bytes() == 64 + 8192
	sa.rewind(m1)
	assert sa.used_bytes() == 64

	sa.rewind(m_empty)
	assert sa.used_bytes() == 0
	p3 := sa.alloc_raw(256, 16)
	assert !isnil(p3)
	assert sa.used_bytes() == 256
}

fn test_w68_atom_short_words_1_to_32_and_swiss_rehash() {
	mut atoms := mem.new_atom_table()
	atoms.preseed_well_known_atoms()
	defer {
		atoms.free()
	}

	mut words := []string{}
	mut s := ''
	for len in 1 .. 33 {
		ch := u8(`a` + ((len - 1) % 26))
		s += [ch].bytestr()
		words << s
	}
	words << ['i', 'id', 'fn', 'el', 'ok', 'ts', 'db', 'ctx', 'err', 'val', 'as', 'in', 'of']
	for w in words {
		aid1 := atoms.intern(w)
		assert aid1 != mem.empty_atom_id
		assert atoms.text_view(aid1) == w
		if w.len <= 16 {
			lo, hi := mem.load_short_words(w.bytes(), 0, w.len)
			h, b0, b1 := mem.hash_and_words_short_32(lo, hi, w.len)
			assert h == mem.hash_string_32(w)
			aid2 := atoms.intern_short_words_with_hash(unsafe { &u8(w.str) }, w.len, h, b0,
				b1)
			assert aid2 == aid1
		}
		assert (atoms.get(w) or { mem.empty_atom_id }) == aid1
	}

	mut sm := mem.new_swiss_map_u64[mem.TypeId](0)
	defer {
		sm.free()
	}
	total := 5000
	for i in 1 .. total + 1 {
		key := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
		sm.set(key, mem.TypeId(i))
	}
	assert sm.count() == total
	for i in 1 .. total + 1 {
		if (i & 3) == 0 {
			key := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
			assert sm.delete(key)
		}
	}
	for i in 1 .. total + 1 {
		key := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
		got := sm.get(key)
		if (i & 3) == 0 {
			assert got == none
		} else {
			assert (got or { mem.nil_type_id }) == mem.TypeId(i)
		}
	}
	sm.shrink_to_fit()
	for i in 1 .. total + 1 {
		if (i & 3) != 0 {
			key := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
			assert (sm.get(key) or { mem.nil_type_id }) == mem.TypeId(i)
		}
	}
}

fn test_w68_scanner_first_table_and_parser_call_arguments() {
	scan_src := '/* lead comment */ "hello" \'world\' 0 42 3.14;'
	mut atoms := mem.new_atom_table()
	atoms.preseed_well_known_atoms()
	mut sc := scanner.new_scanner(scan_src, .standard, .es_next, atoms)
	defer {
		sc.free()
		atoms.free()
	}
	assert sc.scan() == .string_literal
	assert sc.token_value() == 'hello'
	assert sc.scan() == .string_literal
	assert sc.token_value() == 'world'
	assert sc.scan() == .numeric_literal
	assert sc.token_value() == '0'
	assert sc.scan() == .numeric_literal
	assert sc.token_value() == '42'
	assert sc.scan() == .numeric_literal
	assert sc.token_value() == '3.14'
	assert sc.scan() == .semicolon_token

	parse_src := '
		const a = f();
		const b = g(x, 1, "s", ...xs);
		const c = h(1, 2, 3, 4, 5, 6, 7, 8, 9, 10);
		const d = new Foo();
		const e = new Bar(a, b);
		const p1 = import("./mod");
		const p2 = import.defer("./lazy");
		const err_call = bad(x y);'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/tmp/w68.ts'
	}, parse_src, .ts)
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 1
	assert sf.parse_diagnostics[0].code == 1005
	stmts := sf.statement_nodes()
	assert stmts.len == 8
	// stmts[0] = f(), stmts[1] = g(x, 1, "s", ...xs), stmts[2] = h(1..10)
	check_call_args := fn [sf] (stmt mem.NodeId, expected_kind ast.SyntaxKind, expected_n int) bool {
		dl := sf.tree.get_node_field_row(stmt, &ast.slot_declaration_list)
		decls := sf.tree.get_list_field_row(dl, &ast.slot_declarations)
		decl0 := sf.tree.list_at(decls, 0)
		init_expr := sf.tree.get_node_field_row(decl0, &ast.slot_initializer)
		if sf.tree.kind(init_expr) != expected_kind {
			return false
		}
		args := sf.tree.get_list_field_row(init_expr, &ast.slot_arguments)
		return sf.tree.list_len(args) == expected_n
	}
	assert check_call_args(stmts[0], .call_expression, 0)
	assert check_call_args(stmts[1], .call_expression, 4)
	assert check_call_args(stmts[2], .call_expression, 10)
	assert check_call_args(stmts[3], .new_expression, 0)
	assert check_call_args(stmts[4], .new_expression, 2)
	assert check_call_args(stmts[5], .call_expression, 1)
	assert check_call_args(stmts[6], .call_expression, 1)
}
