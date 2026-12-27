module m2_syntax_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn w56_eq_ctx(ctx voidptr, existing u32) bool {
	target := unsafe { &u32(ctx) }
	return existing == *target
}

fn w56_alloc_ctx(ctx voidptr) u32 {
	return *unsafe { &u32(ctx) }
}

fn test_wave56_shared_handle_set_and_pair_map_fast_probe() {
	mut hs := mem.new_shared_handle_set_with_cap(16)
	defer {
		hs.free()
	}
	for i in u32(1) .. u32(1600) {
		mut v := i
		h := i * u32(0x9e37_79b1)
		got1 := hs.find_or_insert_ctx(h, unsafe { voidptr(&v) }, w56_eq_ctx, w56_alloc_ctx)
		assert got1 == i
		got2 := hs.find_or_insert_ctx(h, unsafe { voidptr(&v) }, w56_eq_ctx, w56_alloc_ctx)
		assert got2 == i
	}
	assert hs.count() == 1599

	// Concurrent readers + writers hitting find_or_insert_ctx slow & fast paths
	mut threads := []thread{cap: 4}
	for tid in 0 .. 4 {
		threads << spawn fn [mut hs, tid] () {
			for j in u32(1) .. u32(500) {
				mut v := u32(10000 + tid * 1000) + j
				h := v * u32(0x9e37_79b1)
				assert hs.find_or_insert_ctx(h, unsafe { voidptr(&v) }, w56_eq_ctx,
					w56_alloc_ctx) == v
			}
		}()
	}
	for t in threads {
		t.wait()
	}

	mut pm := mem.new_shared_pair_map_with_cap(16)
	defer {
		pm.free()
	}
	assert pm.insert_or_get(0, 11) == 11
	assert pm.insert_or_get(u64(0xffff_ffff_ffff_fffe), 22) == 22
	assert pm.insert_or_get(u64(0xffff_ffff_ffff_ffff), 33) == 33
	for i in u64(1) .. u64(1600) {
		k := i * u64(0x9e37_79b9_7f4a_7c15)
		assert pm.insert_or_get(k, u32(i * 7)) == u32(i * 7)
	}
	assert pm.get(0) or { 0 } == 11
	assert pm.get(u64(0xffff_ffff_ffff_fffe)) or { 0 } == 22
	assert pm.get(u64(0xffff_ffff_ffff_ffff)) or { 0 } == 33
	for i in u64(1) .. u64(1600) {
		k := i * u64(0x9e37_79b9_7f4a_7c15)
		assert pm.get(k) or { 0 } == u32(i * 7)
		assert pm.get(k ^ 1) == none
	}
}

fn test_wave56_ast_add_text_grow_freeze_and_binder_alloc_decl() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut tree := ast.AstTree{}
	ast.init_ast_tree_sized_into(mut tree, 512, 16, 24, 4, atoms)
	defer {
		tree.free()
	}
	mut idxs := []u32{}
	for i in 0 .. 300 {
		idxs << tree.add_text('w56_lit_${i}')
	}
	tree.freeze()
	assert tree.is_frozen()
	for i, idx in idxs {
		assert tree.texts[idx] == 'w56_lit_${i}'
	}

	mut src_parts := []string{}
	for i in 0 .. 40 {
		src_parts << 'export function fn_${i}(a_${i}: number): number { const c_${i} = a_${i} + ${i}; return c_${i}; }'
	}
	src := src_parts.join('\n')
	opts := mod.CompilerOptions{}
	mut sf := ast.SourceFileData{}
	parser.parse_source_file_into(mut sf, ast.SourceFileParseOptions{
		file_name: 'wave56_binder.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.tree.free()
	}
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf, &sf, &opts)
	defer {
		bf.free()
	}
	assert bf.symbols.count() >= 120
	for id in 1 .. bf.symbols.count() + 1 {
		sym := bf.symbols.get(mem.SymbolId(id))
		assert sym.check_flags == binder.chk_none
		assert sym.decl_len >= 1
	}
}
