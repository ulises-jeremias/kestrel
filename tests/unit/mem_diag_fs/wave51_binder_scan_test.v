module mem_diag_fs

import os
import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn test_wave51_atom_table_copy_atom_bytes_and_intern_all_lengths() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	lengths := [1, 2, 3, 4, 5, 7, 8, 9, 12, 15, 16, 17, 24, 31, 32, 33, 48, 64]
	for n in lengths {
		mut bytes := []u8{len: n}
		for i in 0 .. n {
			bytes[i] = u8(`a` + (i % 26))
		}
		s := bytes.bytestr()
		aid := atoms.intern(s)
		assert aid != mem.empty_atom_id
		assert atoms.text(aid) == s
		assert atoms.intern(s) == aid
	}
}

fn test_wave51_error_text_cache_shared_lru_and_direct_syscalls() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}

	pid := os.getpid()
	tmp_a := os.join_path(os.temp_dir(), 'kestrel_w51_err_a_${pid}.ts')
	tmp_b := os.join_path(os.temp_dir(), 'kestrel_w51_err_b_${pid}.ts')
	src_a := 'export interface Alpha { x: number; y: string; }\nexport const alpha = 1;\n'
	src_b := ('// pad0123456789abcdef\n').repeat(260) + 'export const beta = 2;\n'
	os.write_file(tmp_a, src_a) or { panic(err) }
	os.write_file(tmp_b, src_b) or { panic(err) }
	defer {
		os.rm(tmp_a) or {}
		os.rm(tmp_b) or {}
	}

	mut sf_a := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_a
		path:      tmp_a
	}, src_a, .ts, atoms, unsafe { nil })
	mut sf_b := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: tmp_b
		path:      tmp_b
	}, src_b, .ts, atoms, unsafe { nil })
	defer {
		sf_a.free()
		sf_b.free()
	}

	exp_a := binder.get_error_range_for_node(&sf_a, sf_a.root)
	exp_b := binder.get_error_range_for_node(&sf_b, sf_b.root)

	sf_a.text_len_cached = u32(src_a.len)
	sf_a.text = ''
	sf_b.text_len_cached = u32(src_b.len)
	sf_b.text = ''

	// Alternating cross-file uncached & cached lookups + removal after cache population
	// verify shared cache hits work cleanly after initial disk open.
	mut c := binder.ErrorTextCache{}
	defer {
		c.free()
	}
	for _ in 0 .. 4 {
		assert binder.get_error_range_for_node_cached(&sf_a, sf_a.root, mut c) == exp_a
		assert binder.get_error_range_for_node_cached(&sf_b, sf_b.root, mut c) == exp_b
		assert binder.get_error_range_for_node(&sf_a, sf_a.root) == exp_a
		assert binder.get_error_range_for_node(&sf_b, sf_b.root) == exp_b
	}

	// Verify shared cache serves read without touching disk even if file is unlinked mid-run
	os.rm(tmp_a) or {}
	assert binder.get_error_range_for_node(&sf_a, sf_a.root) == exp_a
}

fn test_wave51_symbol_table_overflow_insert_absent_nonzero_and_in_place_init() {
	mut pool := binder.SymbolTablePool{}
	binder.init_symbol_table_pool_ex_into(mut pool, 8, 32, true)
	defer {
		pool.free()
	}
	tid := pool.alloc(16)
	for i := u32(1); i <= 40; i++ {
		pool.set(tid, mem.AtomId(i), mem.SymbolId(i + 200))
	}
	for i := u32(1); i <= 40; i++ {
		assert pool.get(tid, mem.AtomId(i)) == mem.SymbolId(i + 200)
	}

	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	es_src := 'import { foo } from "./mod";\nexport class Box { constructor(public x: number, [a, b]: [number, number]) { const y = this.x; } }\n'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'es_w51.ts'
		path:      '/es_w51.ts'
	}, es_src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	mut bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.is_external_module()
	assert bf.lookup_export(bf.symbol, 'Box') != mem.nil_symbol_id
}
