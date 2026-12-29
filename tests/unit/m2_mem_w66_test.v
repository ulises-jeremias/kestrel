module main

import os
import src.ast
import src.binder
import src.diag
import src.mem
import src.parser

fn collect_all_nodes_w66(sf &ast.SourceFileData) []mem.NodeId {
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

fn test_w66_scratch_arena_mark_rewind_nested_and_spill() {
	// Lazy arena (initial_bytes == 0): mark before first alloc rewinds to empty
	mut lazy := mem.new_scratch_arena(0)
	m_empty := lazy.mark()
	assert m_empty.used_bytes() == 0
	p0 := unsafe { &u64(lazy.alloc_zeroed(64, 8)) }
	assert !isnil(p0)
	assert lazy.used_bytes() == 64
	lazy.rewind(m_empty)
	assert lazy.used_bytes() == 0
	lazy.free()

	// Pre-sized 4 KiB arena with intra-chunk mark, multi-chunk spill, and nested marks
	mut arena := mem.new_scratch_arena(4096)
	p_base := unsafe { &u64(arena.alloc_zeroed(128, 16)) }
	assert !isnil(p_base)
	unsafe {
		p_base[0] = u64(0x1122_3344_5566_7788)
	}
	m1 := arena.mark()
	assert m1.used_bytes() == 128

	// Spill into a second chunk (> 4096 B)
	p_mid := unsafe { &u64(arena.alloc_raw(3072, 16)) }
	assert !isnil(p_mid)
	m2 := arena.mark()
	p_spill := unsafe { &u8(arena.alloc_zeroed(6000, 16)) }
	assert !isnil(p_spill)
	assert arena.capacity_bytes() > 4096
	cap_after_spill := arena.capacity_bytes()

	// Rewind to inner mark m2
	arena.rewind(m2)
	assert arena.used_bytes() == m2.used_bytes()
	assert arena.capacity_bytes() == cap_after_spill

	// Rewind to outer mark m1 (must preserve base allocation and reuse retained chunks without growing cap)
	arena.rewind(m1)
	assert arena.used_bytes() == 128
	assert unsafe { p_base[0] } == u64(0x1122_3344_5566_7788)

	p_reused := unsafe { &u8(arena.alloc_zeroed(6000, 16)) }
	assert !isnil(p_reused)
	assert arena.capacity_bytes() == cap_after_spill

	arena.rewind(m1)
	assert arena.used_bytes() == 128
	arena.reset()
	assert arena.used_bytes() == 0
	arena.free()
}

fn test_w66_swiss_map_u64_rehash_large_and_atom_prefetch() {
	mut m := mem.new_swiss_map_u64[u64](16)
	// Insert enough keys to force multiple rehashes well past new_cap >= 256
	for i in 0 .. 1200 {
		k := u64(i * 1009 + 7)
		m.set(k, k ^ u64(0xdead_beef_cafe_0000))
	}
	assert m.count() == 1200
	for i in 0 .. 400 {
		k := u64(i * 1009 + 7)
		assert m.delete(k)
	}
	assert m.count() == 800
	for i in 1200 .. 2000 {
		k := u64(i * 1009 + 7)
		m.set(k, k ^ u64(0xdead_beef_cafe_0000))
	}
	assert m.count() == 1600
	for i in 400 .. 2000 {
		k := u64(i * 1009 + 7)
		got := m.get(k) or { panic('missing SwissMapU64 key ${k}') }
		assert got == (k ^ u64(0xdead_beef_cafe_0000))
	}
	for i in 0 .. 400 {
		k := u64(i * 1009 + 7)
		assert m.get(k) == none
	}
	m.free()

	// Exercise AtomShard short (<=3 B), medium (4..16 B), and long (>16 B, >64 B) lock-free lookup & intern
	mut atoms := mem.new_atom_table()
	long_a := 'kestrel_long_identifier_prefix_0123456789_abcdefghijklmnopqrstuvwxyz_alpha'
	long_b := 'kestrel_long_identifier_prefix_0123456789_abcdefghijklmnopqrstuvwxyz_beta'
	short_s := 'xy'
	id_short := atoms.intern(short_s)
	id_a := atoms.intern(long_a)
	id_b := atoms.intern(long_b)
	assert id_short == atoms.intern('xy')
	assert id_a == atoms.intern(long_a)
	assert id_b == atoms.intern(long_b)
	assert id_a != id_b
	assert atoms.text(id_a) == long_a
	assert atoms.text(id_b) == long_b
	assert atoms.text(id_short) == short_s
	atoms.free()
}

fn test_w66_error_range_released_text_ast_shortcuts_parity() {
	src_code := '
class Foo {
  constructor(public readonly x: number, protected y: string) {}
  [/*c*/ "k" + 1]: number = 1;
}
function bar({ a, /*c*/ b }: { a: number; b: number }, [c, d]: [number, number]) {
  throw /*c*/ new Error("boom");
}
const u1 = /*c*/ !flag;
const u2 = /*c*/ ++counter;
const j = <>{/*c*/ value}</>;
const x1 = typeof y + delete obj.z;
const x2 = (a + b)++;
'
	tmp_dir := os.join_path(os.temp_dir(), 'kestrel_w66_err_range_test_${os.getpid()}')
	os.mkdir_all(tmp_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp_dir) or {}
	}
	tmp_file := os.join_path(tmp_dir, 'sample.tsx')
	os.write_file(tmp_file, src_code) or { panic(err) }

	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: tmp_file
	}, src_code, .tsx)
	sf.file_id = mem.FileId(77)

	nodes := collect_all_nodes_w66(&sf)
	mut cache_mem := binder.ErrorTextCache{}
	mut expected := []ast.TextRange{cap: nodes.len}
	for nid in nodes {
		expected << binder.get_error_range_for_node_cached(&sf, nid, mut cache_mem)
	}
	cache_mem.free()

	// Release text so get_error_range_for_node_cached exercises AST shortcuts + ErrorFileCache
	sf.text_len_cached = u32(src_code.len)
	sf.text = ''
	mut cache_disk := binder.ErrorTextCache{}
	for idx, nid in nodes {
		got := binder.get_error_range_for_node_cached(&sf, nid, mut cache_disk)
		assert got == expected[idx], 'mismatch at node idx=${idx} kind=${sf.kind(nid)}: got=${got} exp=${expected[idx]}'
	}
	cache_disk.free()

	// Also verify uncached get_error_range_for_node parity on key AST kinds
	for idx, nid in nodes {
		k := sf.kind(nid)
		if k in [.computed_property_name, .object_binding_pattern, .array_binding_pattern,
			.throw_statement, .prefix_unary_expression, .jsx_expression, .jsx_fragment, .parameter] {
			got_u := binder.get_error_range_for_node(&sf, nid)
			assert got_u == expected[idx], 'uncached mismatch kind=${k}: got=${got_u} exp=${expected[idx]}'
		}
	}
	sf.free()
}

fn test_w66_diag_simd_utf16_and_formatter_tabs() {
	// Long ASCII prefix (> 32 bytes) followed by 4-byte surrogate pair emoji
	ascii_line := 'const longIdentifierNamePrefixForSimdScan_0123456789 = "hi";'
	assert diag.utf16_len(ascii_line) == ascii_line.len
	surrogate_line := 'const prefix_0123456789_abcdef = "🚀";'
	assert diag.utf16_len(surrogate_line) == surrogate_line.len - 2

	code := '\tconst\tvalue_with_long_name_0123456789\t=\t"🚀";\n'
	lm := diag.new_line_map(code)
	d := diag.Diagnostic{
		file_name: '/proj/src/a.ts'
		start:     7
		length:    5
		code:      2322
		category:  .error
		message:   'Type mismatch'
	}
	out := diag.format_diagnostic(d, code, &lm, diag.FormatOptions{
		pretty:            true
		current_directory: '/proj'
	})
	assert out.contains('const value_with_long_name_0123456789 = "🚀";')
	assert out.contains('~~~~~')
}
