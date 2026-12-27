module m2_syntax_acceptance

import os
import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser
import src.scanner

fn test_wave61_kw_len_mask_covers_all_keywords() {
	for raw in int(ast.kind_first_keyword) .. int(ast.kind_last_keyword) + 1 {
		k := unsafe { ast.SyntaxKind(raw) }
		txt := ast.token_to_string(k)
		if txt.len == 0 {
			continue
		}
		assert txt.len >= 2 && txt.len <= 11
		first := txt[0]
		assert first >= `a` && first <= `y`
		cidx := int(first - `a`)
		assert (scanner.kw_len_mask_by_first[cidx] & (u16(1) << u32(txt.len))) != 0
		buf := unsafe { txt.str.vbytes(txt.len) }
		lo, hi := mem.load_short_words(buf, 0, txt.len)
		assert scanner.lookup_keyword_words(lo, hi, txt.len) == k
		assert scanner.lookup_keyword(txt) == k
	}
	assert (scanner.kw_len_mask_by_first[int(`h` - `a`)] & (u16(1) << 6)) == 0
	assert (scanner.kw_len_mask_by_first[int(`q` - `a`)] & (u16(1) << 5)) == 0
	assert (scanner.kw_len_mask_by_first[int(`x` - `a`)] & (u16(1) << 4)) == 0
}

fn test_wave61_identifier_unicode_escape_flag_and_error_ranges() {
	src := '  const normalId = 1;\n' + '  const \\u0061bc = 2;\n' + '  const \\u{62}cd = 3;\n' +
		'  class C {\n' + '    #privField = 1;\n' + '    #\\u0070riv = 2;\n' +
		'    m() { return this.#privField + obj.default + nested.prop.leaf; }\n' + '  }\n' +
		'  type Ref = Foo.Bar<Baz>;\n'

	tmp := os.join_path(os.temp_dir(), 'kestrel_wave61_err_range_${os.getpid()}.ts')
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

	mut seen_normal := false
	mut seen_uni := false
	mut seen_ext := false
	mut seen_priv := false
	mut seen_priv_uni := false
	mut seen_prop := false
	mut seen_type_ref := false

	// Collect ranges with full source text intact, then again after releasing sf.text.
	mut in_mem_ranges := map[u32]ast.TextRange{}
	mut checked_nodes := []mem.NodeId{}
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
		k := sf.kind(nid)
		if k == .identifier || k == .private_identifier || k == .property_access_expression
			|| k == .type_reference || k == .variable_declaration || k == .property_declaration {
			tr := binder.get_error_range_for_node(&sf, nid)
			assert tr.pos >= 0 && tr.end <= src.len && tr.pos <= tr.end
			in_mem_ranges[u32(nid)] = tr
			checked_nodes << nid

			if k == .identifier {
				t := sf.tree.identifier_text(nid)
				fl := sf.tree.flags(nid)
				if t == 'normalId' {
					seen_normal = true
					assert (fl & ast.nf_identifier_has_unicode_escape) == 0
					assert src[int(tr.pos)..int(tr.end)] == 'normalId'
				} else if t == 'abc' {
					seen_uni = true
					assert (fl & ast.nf_identifier_has_unicode_escape) != 0
					assert src[int(tr.pos)..int(tr.end)] == '\\u0061bc'
				} else if t == 'bcd' {
					seen_ext = true
					assert (fl & ast.nf_identifier_has_unicode_escape) != 0
					assert (fl & ast.nf_identifier_has_extended_unicode_escape) != 0
					assert src[int(tr.pos)..int(tr.end)] == '\\u{62}cd'
				}
			} else if k == .private_identifier {
				t := sf.tree.identifier_text(nid)
				fl := sf.tree.flags(nid)
				if t == '#privField' {
					seen_priv = true
					assert (fl & ast.nf_identifier_has_unicode_escape) == 0
					assert src[int(tr.pos)..int(tr.end)] == '#privField'
				} else if t == '#priv' {
					seen_priv_uni = true
					assert (fl & ast.nf_identifier_has_unicode_escape) != 0
					assert src[int(tr.pos)..int(tr.end)] == '#\\u0070riv'
				}
			} else if k == .property_access_expression {
				seen_prop = true
			} else if k == .type_reference {
				seen_type_ref = true
			}
		}
	}

	assert seen_normal
	assert seen_uni
	assert seen_ext
	assert seen_priv
	assert seen_priv_uni
	assert seen_prop
	assert seen_type_ref

	// Now simulate released sf.text path (reads/caches via ErrorFileCache with spin_lock).
	sf.text_len_cached = u32(src.len)
	sf.text = ''
	mut cache := binder.ErrorTextCache{}
	defer {
		cache.free()
	}
	for nid in checked_nodes {
		got := binder.get_error_range_for_node_cached(&sf, nid, mut cache)
		exp := in_mem_ranges[u32(nid)]
		assert got.pos == exp.pos && got.end == exp.end
	}
}

fn test_wave61_spin_lock_and_binder_trim() {
	mut lk := u32(0)
	mem.spin_lock(&lk)
	assert lk == 1
	mem.spin_unlock(&lk)
	assert lk == 0

	src := 'export const a = 1;\nexport function f(x: number): number { if (x > 0) { return x + a; } return 0; }\n'
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'trim.ts'
		path:      'trim.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.u_sym.count() > 0
	assert bf.u_flow.count() > 0
}
