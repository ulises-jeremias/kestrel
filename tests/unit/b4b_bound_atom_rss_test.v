module main

import src.ast
import src.binder
import src.mem
import src.module as tsmod
import src.parser

fn test_b4b_atom_table_ascii_numeric_0_to_127_zero_alloc_and_parity() {
	mut t := mem.new_preseeded_atom_table()
	defer {
		t.free()
	}
	wk := mem.well_known_atom_count()
	assert wk <= 256
	assert t.preseeded_atom_count() == wk
	assert t.count() == wk
	base_bytes := t.allocated_bytes()

	for n in 0 .. 128 {
		s := n.str()
		id := t.intern(s)
		assert u32(id) == u32(257 + n)
		assert u32(id) > u32(256)
		assert u32(id) < u32(640)
		assert (t.get(s) or { mem.empty_atom_id }) == id
		assert t.text_view(id) == s
		assert t.text(id) == s
		assert t.equals_str(id, s)
		assert t.len_of(id) == s.len
		assert t.hash_of(id) == mem.hash_bytes_32(s.bytes())
		h := mem.hash_bytes_32(s.bytes())
		assert t.intern_ptr_with_hash(unsafe { &u8(s.str) }, s.len, h) == id
		mut b0 := u64(0)
		unsafe {
			b0 = (u64(s.str[0]) << 16) | (u64(s.str[s.len >> 1]) << 8) | u64(s.str[s.len - 1])
		}
		assert t.intern_short_words_with_hash(unsafe { &u8(s.str) }, s.len, h, b0, 0) == id
	}
	// Preseeded '0'..'127' interning must allocate zero extra heap chunks or slot-table entries
	assert t.allocated_bytes() == base_bytes
	assert t.count() == wk

	// Leading-zero / out-of-range numeric strings must NOT alias '0'..'127'
	for bad in ['00', '01', '007', '128', '255', '-1'] {
		bid := t.intern(bad)
		assert u32(bid) >= u32(640)
		assert t.text_view(bid) == bad
		assert t.text(bid) == bad
	}

	// Non-preseeded AtomTable must still handle '0'..'127' dynamically
	mut plain := mem.new_atom_table()
	defer {
		plain.free()
	}
	p0 := plain.intern('0')
	p42 := plain.intern('42')
	p127 := plain.intern('127')
	assert p0 != p42 && p42 != p127
	assert plain.text_view(p0) == '0'
	assert plain.text_view(p42) == '42'
	assert plain.text_view(p127) == '127'
}

fn test_b4b_atom_table_16k_chunk_growth_and_concurrent_num_atoms() {
	mut t := mem.new_preseeded_atom_table()
	defer {
		t.free()
	}
	// Drive shards past 21 KiB/shard (~3.0 MB raw strings) to confirm 16 KiB chunks vs 64 KiB jump
	total_syms := 140000
	mut sample_ids := []mem.AtomId{cap: 1400}
	for i in 0 .. total_syms {
		s := 'b4b_atom_chunk_${i}_ident'
		id := t.intern(s)
		if i % 100 == 0 {
			sample_ids << id
		}
		$if !gcboehm ? {
			unsafe {
				s.free()
			}
		}
	}
	alloc_b := t.allocated_bytes()
	// With 1K+4K+16K+16K chunks instead of 1K+4K+16K+64K, 140k idents (~3.3MB raw) stays well under 13 MiB
	assert alloc_b < u64(13 * 1024 * 1024), 'allocated_bytes too high: ${alloc_b}'
	for idx, id in sample_ids {
		assert t.text_view(id) == 'b4b_atom_chunk_${idx * 100}_ident'
	}
	unsafe {
		sample_ids.free()
	}

	// Concurrent mix of '0'..'127' + dynamic interns
	mut threads := []thread{}
	for th in 0 .. 4 {
		threads << spawn fn [mut t, th] () {
			for k in 0 .. 500 {
				num_id := t.intern((k % 128).str())
				assert u32(num_id) == u32(257 + (k % 128))
				ds := 'b4b_conc_${th}_${k}'
				did := t.intern(ds)
				assert t.text_view(did) == ds
			}
		}()
	}
	threads.wait()
}

fn test_b4b_bound_file_freeze_and_post_merge_cleanup() {
	src := '
export function alpha(a: number, b: string): number {
	if (a > 0) {
		return a + b.length;
	}
	return 0;
}
'
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/proj/alpha.ts'
		path:      '/proj/alpha.ts'
	}, src, .ts, atoms, unsafe { nil })
	sf.freeze()
	mut bf := binder.bind_source_file(&sf, tsmod.CompilerOptions{})
	assert bf.use_unmanaged_maps
	bf.freeze()
	bf.free_post_merge_tables()
	assert bf.u_next_cont.count() == 0
	bf.free_flows_after_check()
	assert bf.u_flow.count() == 0
	bf.free()
	bf.free()
	sf.free()
}
