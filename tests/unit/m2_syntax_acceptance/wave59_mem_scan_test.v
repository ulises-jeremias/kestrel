module m2_syntax_acceptance

import os
import src.ast
import src.binder
import src.diag
import src.mem
import src.module as mod
import src.parser

fn test_wave59_diag_catalog_rodata_equivalence() {
	assert diag.diagnostic_catalog.len == diag.diagnostic_catalog_count
	assert diag.diagnostic_catalog.len >= 2206
	mut prev_code := u32(0)
	for i, tmpl in diag.diagnostic_catalog {
		if i > 0 {
			assert tmpl.code >= prev_code
		}
		prev_code = tmpl.code
		by_code := diag.diagnostic_by_code(tmpl.code) or {
			panic('missing code ${tmpl.code}')
		}
		assert by_code.code == tmpl.code
		assert by_code.key == tmpl.key
		assert by_code.text == tmpl.text
		by_key := diag.diagnostic_by_key(tmpl.key) or {
			panic('missing key ${tmpl.key}')
		}
		assert by_key.code == tmpl.code
		assert by_key.text == tmpl.text
	}
	assert diag.diagnostic_by_code(0) == none
	assert diag.diagnostic_by_key('definitely_missing_diag_key_w59') == none
}

fn test_wave59_kind_last_token_u16_and_binder_non_token_dispatch() {
	assert ast.kind_last_token_u16 == u16(ast.kind_last_token)
	assert ast.is_token_kind(.defer_keyword)
	assert !ast.is_token_kind(.qualified_name)

	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	src := '
export default function main(a: number) {
	const obj = { a, b() { return 1; } };
	class Inner { prop = 1; method() { return this.prop; } }
	return new Inner().method() + obj.a;
}
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w59_binder.ts'
		path:      'w59_binder.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 0
	opts := mod.CompilerOptions{}
	mut bf := binder.bind_source_file(&sf, opts)
	defer {
		bf.free()
	}
	bf.freeze()
}

fn test_wave59_atom_spinlock_128_shards_concurrent() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut threads := []thread{cap: 4}
	for tid in 0 .. 4 {
		threads << spawn fn [mut atoms, tid] () {
			for i in 0 .. 600 {
				shared_s := 'w59_shared_atom_${i}'
				unique_s := 'w59_t${tid}_atom_${i}'
				id1 := atoms.intern(shared_s)
				id2 := atoms.intern(unique_s)
				assert atoms.intern(shared_s) == id1
				assert atoms.text_view(id2) == unique_s
				$if !gcboehm ? {
					unsafe {
						shared_s.free()
						unique_s.free()
					}
				}
			}
		}()
	}
	for t in threads {
		t.wait()
	}
	assert atoms.count() >= mem.well_known_atom_count() + 600 + 2400
}

fn test_wave59_error_text_cache_large_and_multi_error() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	tmp := os.join_path(os.temp_dir(), 'kestrel_w59_err_${os.getpid()}.ts')
	// >4KB file with multiple spaced declarations
	src := ('// filler comment line for window checks\n'.repeat(120)) +
		'export const alphaValue = 1;\nexport const betaValue = 2;\n'
	os.write_file(tmp, src) or { panic(err) }
	defer {
		os.rm(tmp) or {}
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp
		path:      tmp
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
	assert stmts.len >= 2
	mut mc := binder.ErrorTextCache{}
	r0 := binder.get_error_range_for_node_cached(&sf, stmts[0], mut mc)
	r1 := binder.get_error_range_for_node_cached(&sf, stmts[1], mut mc)
	mc.free()

	sf.text_len_cached = u32(src.len)
	sf.text = ''
	mut dc := binder.ErrorTextCache{}
	defer {
		dc.free()
	}
	assert binder.get_error_range_for_node_cached(&sf, stmts[0], mut dc) == r0
	assert binder.get_error_range_for_node_cached(&sf, stmts[1], mut dc) == r1
}
