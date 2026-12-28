module main

import os
import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn collect_all_nodes_w64(sf &ast.SourceFileData) []mem.NodeId {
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
	return q
}

fn test_w64_parser_type_literal_interface_indexed_binary_parity() {
	src := '
interface Box<T> extends Base<T> {
  readonly id: number;
  [key: string]: unknown;
  new (v: T): Box<T>;
  (x: number): string;
  get value(): T;
  set value(v: T);
  method?(a: string): number;
}
type TL = {
  a: number[];
  b: Box<string>["value"];
  c: (string | number)[];
  d: [string, number];
  e: { [K in keyof Box<string>]+?: Box<string>[K] };
};
const v = (a + b * c) as number satisfies number;
'
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w64/parser_parity.ts'
		path:      '/w64/parser_parity.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 0
	nodes := collect_all_nodes_w64(&sf)
	mut seen_iface := 0
	mut seen_tl := 0
	mut seen_idx := 0
	mut seen_arr := 0
	mut seen_as := 0
	mut seen_sat := 0
	for nid in nodes {
		match sf.kind(nid) {
			.interface_declaration { seen_iface++ }
			.type_literal { seen_tl++ }
			.indexed_access_type { seen_idx++ }
			.array_type { seen_arr++ }
			.as_expression { seen_as++ }
			.satisfies_expression { seen_sat++ }
			else {}
		}
	}
	assert seen_iface == 1
	assert seen_tl == 1
	assert seen_idx >= 2
	assert seen_arr >= 2
	assert seen_as == 1
	assert seen_sat == 1

	// Also ensure error recovery on unexpected body inside type literal still reports TS1183
	bad_src := 'type Bad = { foo(): number { return 1; } };'
	mut sf_bad := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w64/bad_tl.ts'
		path:      '/w64/bad_tl.ts'
	}, bad_src, .ts, atoms, unsafe { nil })
	defer {
		sf_bad.free()
	}
	assert sf_bad.parse_diagnostics.any(it.code == 1183)
}

fn test_w64_fast_non_trivia_pos_object_array_new_arrow_paren_spread() {
	src := '
const o1 = /*c*/ { /*inner*/ a: 1 };
const o2 = {};
const o3 = /*c*/ { ...o1 };
const a1 = /*c*/ [ /*inner*/ 1, 2 ];
const a2 = /*c*/ [ , 1 ];
const a3 = [];
const a4 = /*c*/ [ ...a1 ];
const n1 = /*c*/ new /*c2*/ Foo();
const p1 = /*c*/ (1 + 2);
const ta1 = /*c*/ <string>x;
const fn1 = /*c*/ x => x;
const fn2 = /*c*/ (/*c2*/ y, z) => y;
const fn3 = /*c*/ <T>(x: T) => x;
const fn4 = /*c*/ async x => x;
const fn5 = /*c*/ async () => 1;
const as1 = /*c*/ { a: 1 } as const;
type PT = /*c*/ (string | number);
type TT = /*c*/ [string, number];
type TL = /*c*/ { /*m*/ a: string };
'
	tmp_path := os.join_path(os.temp_dir(), 'kestrel_w64_ast_helpers_${os.getpid()}.ts')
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
	assert sf.parse_diagnostics.len == 0
	nodes := collect_all_nodes_w64(&sf)
	mut expected := map[u32]ast.TextRange{}
	for nid in nodes {
		k := sf.kind(nid)
		if k in [
			ast.SyntaxKind.object_literal_expression,
			.array_literal_expression,
			.new_expression,
			.parenthesized_expression,
			.type_assertion_expression,
			.spread_element,
			.spread_assignment,
			.arrow_function,
			.as_expression,
			.parenthesized_type,
			.tuple_type,
			.type_literal,
		] {
			tr := binder.get_error_range_for_node(&sf, nid)
			trimmed := src[int(tr.pos)..int(tr.end)]
			assert !trimmed.starts_with(' ') && !trimmed.starts_with('/*')
			expected[u32(nid)] = tr
		}
	}
	assert expected.len >= 18

	// Compute expected ranges from raw skip_trivia and compare against released-text cached path
	mut raw_expected := map[u32]ast.TextRange{}
	for id_u32, tr in expected {
		nid := mem.NodeId(id_u32)
		raw_start := binder.skip_trivia(src, int(sf.pos(nid)))
		assert int(tr.pos) == raw_start
		raw_expected[id_u32] = tr
	}

	sf.text_len_cached = u32(src.len)
	sf.text = ''
	mut cache := binder.ErrorTextCache{}
	defer {
		cache.free()
	}
	for id_u32, exp in raw_expected {
		got := binder.get_error_range_for_node_cached(&sf, mem.NodeId(id_u32), mut cache)
		assert got.pos == exp.pos && got.end == exp.end
	}

	// Verify files with parse diagnostics still fall back cleanly without off-by-one skips
	err_src := 'const bad = /*c*/ { , a: 1 };'
	err_path := os.join_path(os.temp_dir(), 'kestrel_w64_ast_err_${os.getpid()}.ts')
	os.write_file(err_path, err_src) or { panic(err) }
	defer {
		os.rm(err_path) or {}
	}
	mut sf_err := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: err_path
		path:      err_path
	}, err_src, .ts, atoms, unsafe { nil })
	defer {
		sf_err.free()
	}
	assert sf_err.parse_diagnostics.len > 0
	for nid in collect_all_nodes_w64(&sf_err) {
		if sf_err.kind(nid) == .object_literal_expression {
			tr_mem := binder.get_error_range_for_node(&sf_err, nid)
			sf_err.text_len_cached = u32(err_src.len)
			sf_err.text = ''
			mut c2 := binder.ErrorTextCache{}
			tr_disk := binder.get_error_range_for_node_cached(&sf_err, nid, mut c2)
			c2.free()
			assert tr_mem.pos == tr_disk.pos && tr_mem.end == tr_disk.end
			assert err_src[int(tr_disk.pos)..int(tr_disk.pos) + 1] == '{'
		}
	}

	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.symbol_count > 0
}

fn test_w64_atom_lockfree_short_and_long_and_swiss_small_large() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut strs := []string{}
	mut ids := []mem.AtomId{}
	for l in [1, 2, 3, 17, 24, 48] {
		for round in 0 .. 24 {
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
	mut threads := []thread bool{cap: 4}
	for _ in 0 .. 4 {
		threads << spawn fn [mut atoms, strs, ids] () bool {
			for idx, s in strs {
				if atoms.intern(s) != ids[idx] {
					return false
				}
				if (atoms.get(s) or { return false }) != ids[idx] {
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

	// Small (<256) and large (>=256) SwissMapU64 rehash paths
	mut small_map := mem.SwissMapU64[u32]{}
	defer {
		small_map.free()
	}
	for i := 1; i <= 90; i++ {
		small_map.set(u64(i * 131), u32(i))
	}
	for i := 1; i <= 90; i++ {
		assert (small_map.get(u64(i * 131)) or { u32(0) }) == u32(i)
	}

	mut big_map := mem.SwissMapU64[u64]{}
	defer {
		big_map.free()
	}
	for i := 1; i <= 3000; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i)
		big_map.set(k, u64(i * 7))
	}
	for i := 1; i <= 3000; i++ {
		if i % 3 == 0 {
			k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i)
			assert big_map.delete(k)
		}
	}
	for i := 1; i <= 3000; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i)
		if i % 3 == 0 {
			assert big_map.get(k) == none
		} else {
			assert (big_map.get(k) or { u64(0) }) == u64(i * 7)
		}
	}
}
