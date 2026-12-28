module main

import os
import src.ast
import src.binder
import src.mem
import src.module as tsmod
import src.parser
import src.scanner

fn test_w63_module_static_tables_and_lib_map_concurrent() {
	assert tsmod.lib_map_entries.len == 116
	assert (tsmod.get_lib_file_name('es2024') or { '' }) == 'lib.es2024.d.ts'
	assert (tsmod.get_lib_file_name('decorators') or { '' }) == 'lib.decorators.d.ts'

	mut threads := []thread bool{cap: 8}
	for tid in 0 .. 8 {
		threads << spawn fn [tid] () bool {
			opts_bundler := tsmod.CompilerOptions{
				module_resolution: .bundler
			}
			opts_node := tsmod.CompilerOptions{
				module_resolution: .node16
			}
			opts_nodts := tsmod.CompilerOptions{
				module_resolution: .node16
				no_dts_resolution: .ts_true
			}
			c1 := tsmod.get_conditions(&opts_bundler, .none_)
			c2 := tsmod.get_conditions(&opts_node, .esnext)
			c3 := tsmod.get_conditions(&opts_node, .commonjs)
			c4 := tsmod.get_conditions(&opts_nodts, .esnext)
			if c1 != ['import', 'types'] || c2 != ['import', 'types', 'node']
				|| c3 != ['require', 'types', 'node'] || c4 != ['import', 'node'] {
				return false
			}
			_ = tid
			return tsmod.lib_map_entries.len == 116
		}()
	}
	for th in threads {
		ok := th.wait()
		assert ok
	}
}

fn test_w63_scan_jsx_token_boundaries_and_errors() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}

	// 1. Short JSX text ending at '<' and '{'
	{
		mut s := scanner.new_scanner('Hello<world>{x}', .jsx, .es_next, atoms)
		assert s.scan_jsx_token(true) == .jsx_text
		assert s.token_value() == 'Hello'
		assert s.scan_jsx_token(true) == .less_than_token
		s.free()
	}

	// 2. Multiple of 16 bytes ending cleanly at EOF (no over-read after SIMD loop)
	{
		text16 := '0123456789abcdef'
		mut s := scanner.new_scanner(text16, .jsx, .es_next, atoms)
		assert s.scan_jsx_token(true) == .jsx_text
		assert s.token_value() == text16
		assert s.scan_jsx_token(true) == .end_of_file
		s.free()
	}

	// 3. Long multiline whitespace indentation + non-empty text
	{
		text := '\n' + ' '.repeat(48) + '{expr}'
		mut s := scanner.new_scanner(text, .jsx, .es_next, atoms)
		assert s.scan_jsx_token(true) == .jsx_text_all_white_spaces
		assert s.token_value().len == 49
		assert s.scan_jsx_token(true) == .open_brace_token
		s.free()
	}

	// 4. Unexpected '>' (1382) and '}' (1381) diagnostics inside >16B JSX text
	{
		text := 'prefix text > mid } tail<'
		mut s := scanner.new_scanner(text, .jsx, .es_next, atoms)
		assert s.scan_jsx_token(true) == .jsx_text
		assert s.token_value() == 'prefix text > mid } tail'
		assert s.state.errors.len == 2
		assert s.state.errors[0].code == 1382
		assert s.state.errors[1].code == 1381
		assert s.scan_jsx_token(true) == .less_than_token
		s.free()
	}

	// 5. allow_multiline_jsx_text == false breaks on newline once non-ws seen
	{
		text := 'alpha beta gamma delta\nnext line<'
		mut s := scanner.new_scanner(text, .jsx, .es_next, atoms)
		assert s.scan_jsx_token(false) == .jsx_text
		assert s.token_value() == 'alpha beta gamma delta'
		s.free()
	}
}

fn test_w63_swiss_map_u64_rehash_batch_prefetch() {
	mut m := mem.SwissMapU64[u64]{}
	defer {
		m.free()
	}
	for i := 1; i <= 2500; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i * 17)
		m.set(k, u64(i) * 11)
	}
	assert m.count() == 2500
	for i := 1; i <= 2500; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i * 17)
		if i % 2 == 0 {
			assert m.delete(k)
		}
	}
	assert m.count() == 1250
	for i := 2501; i <= 4000; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i * 17)
		m.set(k, u64(i) * 11)
	}
	assert m.count() == 2750
	for i := 1; i <= 4000; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i * 17)
		if i <= 2500 && i % 2 == 0 {
			assert m.get(k) == none
		} else {
			v := m.get(k) or { panic('missing key ${i}') }
			assert v == u64(i) * 11
		}
	}
}

fn test_w63_atom_table_unified_short_lengths_and_concurrent() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	lengths := [1, 2, 3, 4, 5, 7, 8, 9, 12, 15, 16, 17, 24, 48]
	mut strs := []string{cap: lengths.len * 32}
	mut ids := []mem.AtomId{cap: lengths.len * 32}
	for round in 0 .. 32 {
		for l in lengths {
			mut s := ''
			for j in 0 .. l {
				s += [u8(`a` + ((round + j) % 26))].bytestr()
			}
			id := atoms.intern(s)
			assert id != mem.empty_atom_id
			assert atoms.text_view(id) == s
			strs << s
			ids << id
		}
	}
	// Concurrent re-intern & lock-free lookup parity
	mut threads := []thread bool{cap: 4}
	for _ in 0 .. 4 {
		threads << spawn fn [mut atoms, strs, ids] () bool {
			for idx, s in strs {
				got := atoms.intern(s)
				if got != ids[idx] {
					return false
				}
				got2 := atoms.get(s) or { return false }
				if got2 != ids[idx] {
					return false
				}
			}
			return true
		}()
	}
	for th in threads {
		ok := th.wait()
		assert ok
	}
}

fn test_w63_fast_non_trivia_pos_arrow_predicate_tuple_conditional() {
	src := '
type Pred1 = (/*c*/ x: unknown) => /*c2*/ x is string;
type Pred2 = (/*c*/ a: unknown) => /*c2*/ asserts a is number;
type Pred3 = { /*c*/ isOk(): /*c2*/ this is Pred3 };
type Tup = [ /*c*/ first: string, /*c2*/ ...rest: number[] ];
type Cond<T> = /*c*/ T extends string ? number : boolean;
const fn1 = /*c*/ x => x;
const fn2 = /*c*/ (y) => y;
'
	tmp_path := os.join_path(os.temp_dir(), 'kestrel_w63_ast_helpers_${os.getpid()}.ts')
	os.write_file(tmp_path, src) or { panic(err) }
	defer {
		os.rm(tmp_path) or {}
	}
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_path
		path:      tmp_path
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}

	mut q := [sf.root]
	for qi := 0; qi < q.len; qi++ {
		nid := q[qi]
		if nid == mem.nil_node_id {
			continue
		}
		mut walk := ast.class_walk[sf.tree.class(nid)]
		mut slot_idx := 0
		for walk != 0 {
			code := u8(walk & 0xf)
			val := sf.tree.slot(nid, slot_idx)
			if val != 0 {
				if code == ast.walk_node_list || code == ast.walk_modifier_list
					|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
					for ch in sf.tree.list_slice(mem.NodeListId(val)) {
						if ch != mem.nil_node_id {
							q << ch
						}
					}
				} else if code != ast.walk_stop {
					q << mem.NodeId(val)
				}
			}
			walk >>= 4
			slot_idx++
		}
	}

	mut expected := map[u32]ast.TextRange{}
	for nid in q {
		k := sf.kind(nid)
		if k in [
			ast.SyntaxKind.type_predicate,
			.named_tuple_member,
			.conditional_type,
			.arrow_function,
		] {
			tr := binder.get_error_range_for_node(&sf, nid)
			trimmed := src[int(tr.pos)..int(tr.end)]
			assert !trimmed.starts_with(' ') && !trimmed.starts_with('/*')
			expected[u32(nid)] = tr
		}
	}
	assert expected.len >= 8

	// Verify released-text cached lookups match live-text ranges byte-for-byte
	sf.text_len_cached = u32(src.len)
	sf.text = ''
	mut cache := binder.ErrorTextCache{}
	defer {
		cache.free()
	}
	for id_u32, exp in expected {
		got := binder.get_error_range_for_node_cached(&sf, mem.NodeId(id_u32), mut cache)
		assert got.pos == exp.pos && got.end == exp.end
	}
}
