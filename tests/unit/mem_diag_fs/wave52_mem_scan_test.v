module mem_diag_fs

import src.ast
import src.binder
import src.mem
import src.module as tsmod
import src.parser
import src.scanner

fn ref_je_bin_size(b uint) uint {
	if b <= 8 {
		return 8
	}
	if b <= 128 {
		return (b + 15) & ~uint(15)
	}
	v := u64(b - 1)
	mut msb := u32(0)
	mut t := v
	if (t >> 16) != 0 {
		msb += 16
		t >>= 16
	}
	if (t >> 8) != 0 {
		msb += 8
		t >>= 8
	}
	if (t >> 4) != 0 {
		msb += 4
		t >>= 4
	}
	if (t >> 2) != 0 {
		msb += 2
		t >>= 2
	}
	if (t >> 1) != 0 {
		msb++
	}
	step := uint(1) << (msb - 2)
	return uint((v + u64(step)) & ~u64(step - 1))
}

fn test_wave52_well_known_arguments_and_scanner_short_lengths() {
	assert mem.well_known_atom_text(mem.well_known_arguments_atom_id) == 'arguments'
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	// Verify every short length 1..16 (both <=8 and 9..16) plus >16 near buffer tail
	mut toks := []string{}
	mut s := ''
	for i in 1 .. 25 {
		s += u8(`a` + (i % 26)).ascii_str()
		toks << s
	}
	src := toks.join(' ')
	mut sc := scanner.new_scanner(src, .standard, .es_next, atoms)
	defer {
		sc.free()
	}
	// First pass populates NameCache; second pass hits NameCache (incl. 2-way alt promote)
	for pass in 0 .. 2 {
		sc.reset_state(0)
		for expected in toks {
			tok := sc.scan()
			assert tok == .identifier, 'pass=${pass} expected=${expected}'
			assert atoms.text_view(sc.token_atom()) == expected
		}
		assert sc.scan() == .end_of_file
	}
	// Tail case without 16-byte lookahead
	mut sc_tail := scanner.new_scanner('ab abcdefgh abcdefghijklm', .standard, .es_next, atoms)
	defer {
		sc_tail.free()
	}
	assert sc_tail.scan() == .identifier
	assert atoms.text_view(sc_tail.token_atom()) == 'ab'
	assert sc_tail.scan() == .identifier
	assert atoms.text_view(sc_tail.token_atom()) == 'abcdefgh'
	assert sc_tail.scan() == .identifier
	assert atoms.text_view(sc_tail.token_atom()) == 'abcdefghijklm'
}

fn test_wave52_node_slab_packed_and_freeze_bin_size() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	// Verify NodeSlabPool packed allocation + 8-word tail slack + shrink_to_fit
	mut pool := mem.new_node_slab_pool(64)
	defer {
		pool.free()
	}
	for slots in 0 .. 13 {
		w0 := u32(10) | (u32(2) << 16) | (u32(1) << 24)
		pos_end := u64(u32(slots)) | (u64(u32(slots + 5)) << 32)
		nid := pool.alloc_node_packed(w0, 0x55, pos_end, u32(slots + 1), slots)
		hdr := pool.get_header(nid)
		assert hdr.kind == 10
		assert hdr.class == 2
		assert hdr.bits == 1
		assert hdr.flags == 0x55
		assert hdr.parent == mem.nil_node_id
		assert hdr.pos == i32(slots)
		assert hdr.end == i32(slots + 5)
		assert hdr.id == u32(slots + 1)
		for si in 0 .. slots {
			assert pool.get_slot(nid, si) == 0
			pool.set_slot(nid, si, u32(si + 100))
		}
		for si in 0 .. slots {
			assert pool.get_slot(nid, si) == u32(si + 100)
		}
	}
	pool.shrink_to_fit()
	extra := pool.alloc_node_packed(u32(11), 0, u64(1), 999, 8)
	assert pool.get_header(extra).kind == 11
	for si in 0 .. 8 {
		assert pool.get_slot(extra, si) == 0
	}

	// Verify AstTree freeze + parser 257..512B continuity
	mut src := '// pad\n'
	for src.len < 340 {
		src += 'const v${src.len} = ${src.len};\n'
	}
	mut nc := mem.new_name_cache()
	defer {
		nc.free()
	}
	mut sf := ast.SourceFileData{}
	parser.parse_source_file_into_with_cache(mut sf, ast.SourceFileParseOptions{
		file_name: 'mid.ts'
		path:      '/mid.ts'
	}, src, .ts, atoms, mut nc, unsafe { nil })
	defer {
		sf.tree.free()
	}
	assert sf.node_count > 10
	assert sf.tree.is_frozen()
}

fn test_wave52_binder_atoms_cache_tracks_missing_dynamic_atoms() {
	// Test non-preseeded AtomTable: optional atoms like 'eval' and '#constructor' added later
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	a1 := binder.init_binder_atoms(atoms)
	assert a1.eval_kw == mem.empty_atom_id
	assert a1.hash_constructor == mem.empty_atom_id
	assert a1.default_sym != mem.empty_atom_id

	// Same count -> cached hit still has empty eval_kw
	a2 := binder.init_binder_atoms(atoms)
	assert a2.default_sym == a1.default_sym
	assert a2.eval_kw == mem.empty_atom_id

	// Intern 'eval' and '#constructor' dynamically -> cache must refresh missing slots
	ev_id := atoms.intern('eval')
	hc_id := atoms.intern('#constructor')
	a3 := binder.init_binder_atoms(atoms)
	assert a3.default_sym == a1.default_sym
	assert a3.eval_kw == ev_id
	assert a3.hash_constructor == hc_id

	// Preseeded table binds 'arguments' & 'implements' immediately
	mut pre := mem.new_preseeded_atom_table()
	defer {
		pre.free()
	}
	p1 := binder.init_binder_atoms(pre)
	assert p1.arguments_kw == mem.well_known_arguments_atom_id
	assert p1.kw_implements != mem.empty_atom_id

	// Verify full bind with preseeded table + lookup_entity identifier fast path
	mut nc := mem.new_name_cache()
	defer {
		nc.free()
	}
	mut sf := ast.SourceFileData{}
	parser.parse_source_file_into_with_cache(mut sf, ast.SourceFileParseOptions{
		file_name: 'ent.ts'
		path:      '/ent.ts'
	}, 'export namespace Foo { export const bar = 1; }\nexport const x = Foo.bar;\n',
		.ts, pre, mut nc, unsafe { nil })
	defer {
		sf.tree.free()
	}
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf, &sf, &tsmod.CompilerOptions{})
	defer {
		bf.free()
	}
	assert bf.symbol_count >= 2
	// Verify acquire_name_cache pre-warms short & long well-known slots
	mut warm_nc := scanner.acquire_name_cache(pre)
	mut sc_warm := scanner.Scanner{}
	scanner.init_scanner_into_with_cache(mut sc_warm, 'const Promise ConstructorParameters',
		.standard, .es_next, pre, warm_nc)
	assert sc_warm.scan() == .const_keyword
	assert pre.text_view(sc_warm.token_atom()) == 'const'
	assert sc_warm.scan() == .identifier
	assert pre.text_view(sc_warm.token_atom()) == 'Promise'
	assert sc_warm.scan() == .identifier
	assert pre.text_view(sc_warm.token_atom()) == 'ConstructorParameters'
	sc_warm.free()
	warm_nc = sc_warm.name_cache
	scanner.release_name_cache(mut warm_nc, pre)

	// Spot-check je_bin_size parity reference formula at tricky boundaries
	assert ref_je_bin_size(129) == 160
	assert ref_je_bin_size(160) == 160
	assert ref_je_bin_size(4097) == 5120
}
