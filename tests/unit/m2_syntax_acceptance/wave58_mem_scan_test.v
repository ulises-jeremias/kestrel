module m2_syntax_acceptance

import os
import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn test_wave58_parser_nested_blocks_and_declarations() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	src := '
export namespace NS {
	export interface Item { id: number; }
	export const enum Kind { A = 1, B = 2 }
	export class Box {
		static { const init = 1; }
		constructor(public v: number) {}
		get value() { return this.v; }
		run(n: number): number {
			try {
				for (let i = 0; i < n; i++) {
					if (i === 2) { continue; }
					switch (i) {
						case 0: break;
						default: return i + this.v;
					}
				}
			} catch (e) {
				throw e;
			} finally {
				do { n--; } while (n > 0);
			}
			return n;
		}
	}
}
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w58_nested.ts'
		path:      'w58_nested.ts'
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
	bf_sym_before := bf.u_sym.alloc_bytes()
	bf.freeze()
	if bf_sym_before <= u64(128 * 8) {
		assert bf.u_sym.alloc_bytes() == bf_sym_before
	}
	assert bf.u_sym.alloc_bytes() == 0 || bf.u_sym.alloc_bytes() >= u64(8 * 8)
	assert bf.u_flow.alloc_bytes() == 0 || bf.u_flow.alloc_bytes() >= u64(8 * 8)
}

fn test_wave58_unmanaged_map_freeze_floor_128_and_512() {
	mut small := binder.new_unmanaged_map_u32(40) // cap 64 -> <= 128 floor: no rehash
	defer {
		small.free()
	}
	for i in u32(1) .. u32(12) {
		small.set_nonzero(i * 7, i + 10)
	}
	before_small := small.alloc_bytes()
	small.shrink_to_fit_readonly_floor(128)
	assert small.alloc_bytes() == before_small

	mut big := binder.new_unmanaged_map_u32(300) // cap 512 -> > 128 floor: compacts to 128
	defer {
		big.free()
	}
	for i in u32(1) .. u32(25) {
		big.set_nonzero(i * 11, i + 50)
	}
	big.shrink_to_fit_readonly_floor(128)
	assert big.alloc_bytes() == u64(128 * 8)
	for i in u32(1) .. u32(25) {
		assert big.get_or_zero(i * 11) == i + 50
	}
}

fn test_wave58_error_text_cache_no_fstat_and_size_mismatch_fallback() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	tmp := os.join_path(os.temp_dir(), 'kestrel_w58_err_${os.getpid()}.ts')
	src := '  // leading\nexport function f(x: number) {\n  return x + 1;\n}\n'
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
	assert stmts.len >= 1
	fn_node := stmts[0]

	mut c_mem := binder.ErrorTextCache{}
	exp_root := binder.get_error_range_for_node_cached(&sf, sf.root, mut c_mem)
	exp_fn := binder.get_error_range_for_node_cached(&sf, fn_node, mut c_mem)
	c_mem.free()

	sf.text_len_cached = u32(src.len)
	sf.text = ''

	mut c_disk := binder.ErrorTextCache{}
	got_root := binder.get_error_range_for_node_cached(&sf, sf.root, mut c_disk)
	got_fn := binder.get_error_range_for_node_cached(&sf, fn_node, mut c_disk)
	c_disk.free()
	assert got_root == exp_root
	assert got_fn == exp_fn

	// Modify file on disk to trigger size-mismatch rejection cleanly without crash.
	os.write_file(tmp, src + '// extra bytes added on disk\n') or { panic(err) }
	mut c_grow := binder.ErrorTextCache{}
	got_grow := binder.get_error_range_for_node_cached(&sf, sf.root, mut c_grow)
	c_grow.free()
	assert got_grow == exp_root

	os.write_file(tmp, '// short\n') or { panic(err) }
	mut c_shrink := binder.ErrorTextCache{}
	_ = binder.get_error_range_for_node_cached(&sf, sf.root, mut c_shrink)
	c_shrink.free()
}

fn test_wave58_preseeded_atom_table_initial_256_and_rehash() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut ids := []mem.AtomId{cap: 1500}
	for i in 0 .. 1500 {
		s := 'w58_sym_${i}_x'
		id := atoms.intern(s)
		ids << id
		assert atoms.intern(s) == id
		$if !gcboehm ? {
			unsafe {
				s.free()
			}
		}
	}
	for i, id in ids {
		s := 'w58_sym_${i}_x'
		assert atoms.text_view(id) == s
		$if !gcboehm ? {
			unsafe {
				s.free()
			}
		}
	}
	unsafe {
		ids.free()
	}
}
