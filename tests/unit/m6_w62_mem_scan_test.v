module main

import os
import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn test_w62_swiss_map_u64_rehash_and_reserve() {
	mut m := mem.SwissMapU64[u32]{}
	defer {
		m.free()
	}
	m.reserve(100)
	assert m.count() == 0
	for i := 1; i <= 1500; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i >> 3)
		m.set(k, u32(i * 3))
	}
	assert m.count() == 1500
	for i := 1; i <= 1500; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i >> 3)
		v := m.get(k) or { panic('missing key ${i}') }
		assert v == u32(i * 3)
	}
	for i := 1; i <= 750; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i >> 3)
		assert m.delete(k)
	}
	for i := 2000; i <= 2600; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i >> 3)
		m.set(k, u32(i + 7))
	}
	for i := 751; i <= 1500; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i >> 3)
		assert m.get_or_default(k, 0) == u32(i * 3)
	}
	for i := 2000; i <= 2600; i++ {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15) ^ u64(i >> 3)
		assert m.get_or_default(k, 0) == u32(i + 7)
	}
}

fn test_w62_error_range_compound_nodes_and_released_text_lazy_cache() {
	src := '  import { Foo as Bar, Baz } from "mod";\n' +
		'  export { Bar };\n' +
		'  function fn(p: string[], ...rest: number[]) {\n' +
		'    const obj = { a: 1, p };\n' +
		'    type U = A | B;\n' +
		'    type I = A & B;\n' +
		'    type Idx = T["k"];\n' +
		'    class C extends Base<number> {}\n' +
		'    const arrow = (x: number) => x > 0 ? x + 1 : -x;\n' +
		'    return arrow(1);\n' +
		'  }\n'

	tmp := os.join_path(os.temp_dir(), 'kestrel_w62_err_${os.getpid()}.ts')
	os.write_file(tmp, src) or { panic(err) }
	defer {
		os.rm(tmp) or {}
	}

	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp
		path:      tmp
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

	mut mem_ranges := map[u32]ast.TextRange{}
	for nid in q {
		k := sf.kind(nid)
		if k in [
			ast.SyntaxKind.parameter,
			.shorthand_property_assignment,
			.property_assignment,
			.import_specifier,
			.export_specifier,
			.array_type,
			.indexed_access_type,
			.expression_with_type_arguments,
			.union_type,
			.intersection_type,
			.arrow_function,
			.conditional_expression,
			.return_statement,
		] {
			tr := binder.get_error_range_for_node(&sf, nid)
			assert tr.pos >= 0 && tr.end <= src.len && tr.pos <= tr.end
			mem_ranges[u32(nid)] = tr
		}
	}
	assert mem_ranges.len >= 10

	sf.text_len_cached = u32(src.len)
	sf.text = ''
	mut cache := binder.ErrorTextCache{}
	defer {
		cache.free()
	}
	for id_u32, exp in mem_ranges {
		got := binder.get_error_range_for_node_cached(&sf, mem.NodeId(id_u32), mut cache)
		assert got.pos == exp.pos && got.end == exp.end
	}

	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.symbol_count > 0
}
