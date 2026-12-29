module main

import src.ast
import src.mem
import src.parser
import sync.stdatomic

fn test_w69_node_slab_pool_exact_slot_zeroing_and_alignment() {
	// Exercise odd/even slot counts across 0..12 so misaligned &wp[6] (4 mod 8)
	// and exact-tail boundaries (slot_count 1..3) never overwrite or misalign.
	mut np := mem.new_node_slab_pool(64)
	defer {
		np.free()
	}

	mut ids := []mem.NodeId{}
	for round in 0 .. 20 {
		for sc in 0 .. 13 {
			nid := if (round & 1) == 0 {
				np.alloc_node_fields(u16(sc + 1), 1, 0, u32(round), mem.nil_node_id,
					i32(sc), i32(sc + 10), u32(round * 16 + sc), sc)
			} else {
				w0 := u32(sc + 1) | (u32(1) << 16)
				pos_end := u64(u32(sc)) | (u64(u32(sc + 10)) << 32)
				np.alloc_node_packed(w0, u32(round), pos_end, u32(round * 16 + sc), sc)
			}
			ids << nid
			for s in 0 .. sc {
				assert np.get_slot(nid, s) == 0
				np.set_slot(nid, s, u32(0x1000 + sc * 32 + s))
			}
		}
	}

	mut idx := 0
	for round in 0 .. 20 {
		for sc in 0 .. 13 {
			nid := ids[idx]
			idx++
			assert np.kind(nid) == u16(sc + 1)
			assert np.flags(nid) == u32(round)
			for s in 0 .. sc {
				assert np.get_slot(nid, s) == u32(0x1000 + sc * 32 + s)
			}
		}
	}
}

struct W69ThreadArg {
	tid     int
	n_items int
	set     &mem.SharedHandleSet = unsafe { nil }
	atoms   &mem.AtomTable       = unsafe { nil }
mut:
	err_flag &u64 = unsafe { nil }
}

fn w69_set_eq(ctx voidptr, existing u32) bool {
	return existing == unsafe { *(&u32(ctx)) }
}

fn w69_set_alloc(ctx voidptr) u32 {
	return unsafe { *(&u32(ctx)) }
}

fn w69_worker(arg &W69ThreadArg) {
	mut set := unsafe { arg.set }
	mut atoms := unsafe { arg.atoms }
	for i in 1 .. arg.n_items + 1 {
		uid := u32(i * 7 + (arg.tid & 1))
		h := u32(uid * u32(2654435761))
		got := set.find_or_insert_ctx(h, voidptr(&uid), w69_set_eq, w69_set_alloc)
		if got != uid {
			stdatomic.store_u64(arg.err_flag, 1)
		}
		// Mix 1..3B, 17..32B, and >32B atoms concurrently
		s := match i & 3 {
			0 { 'a' }
			1 { 'seventeenByteName' }
			2 { 'thirtyTwoByteIdentifier_12345678' }
			else { 'veryLongIdentifierCrossingThirtyTwoBytesForSimdCompareCheck' }
		}
		aid := atoms.intern(s)
		if aid == mem.empty_atom_id || atoms.text_view(aid) != s {
			stdatomic.store_u64(arg.err_flag, 2)
		}
		if (atoms.get(s) or { mem.empty_atom_id }) != aid {
			stdatomic.store_u64(arg.err_flag, 3)
		}
	}
}

fn test_w69_atom_17_32_and_concurrent_shared_set() {
	mut atoms := mem.new_atom_table()
	atoms.preseed_well_known_atoms()
	mut set := mem.new_shared_handle_set_with_cap(16)
	defer {
		atoms.free()
		set.free()
	}

	// Verify exact 17..32B single-byte differences (no false positives in u64 comparisons)
	mut cur := '0123456789abcdef' // 16B
	for extra in 1 .. 18 {
		cur += [u8(`A` + extra)].bytestr()
		a1 := atoms.intern(cur)
		alt := cur[..cur.len - 1] + '!'
		a2 := atoms.intern(alt)
		assert a1 != a2
		assert (atoms.get(cur) or { mem.empty_atom_id }) == a1
		assert (atoms.get(alt) or { mem.empty_atom_id }) == a2
		mid_alt := cur[..8] + '?' + cur[9..]
		a3 := atoms.intern(mid_alt)
		assert a3 != a1
	}

	mut err_flag := u64(0)
	n_threads := 8
	n_items := 800
	mut threads := []thread{cap: n_threads}
	mut args := []W69ThreadArg{len: n_threads}
	for t in 0 .. n_threads {
		args[t] = W69ThreadArg{
			tid:      t
			n_items:  n_items
			set:      set
			atoms:    atoms
			err_flag: &err_flag
		}
		arg_ptr := unsafe { &args[t] }
		threads << spawn w69_worker(arg_ptr)
	}
	threads.wait()
	assert stdatomic.load_u64(&err_flag) == 0
	assert atoms.count() > 0
}

fn test_w69_swiss_map_unified_rehash_and_parser_primary_outlined() {
	mut sm := mem.new_swiss_map_u64[mem.TypeId](0)
	defer {
		sm.free()
	}
	for i in 1 .. 6000 {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
		sm.set(k, mem.TypeId(i))
	}
	assert sm.count() == 5999
	for i in 1 .. 6000 {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
		assert (sm.get(k) or { mem.nil_type_id }) == mem.TypeId(i)
	}

	src := '
		const p = (1 + 2);
		const arr = [1, 2, 3];
		const obj = { a: 1 };
		const tmpl = `hello \${p} world`;
		const fn1 = function named(x: number): number { return x; };
		const fn2 = async function () { return 1; };
		@dec
		class Box {
			#priv = 42;
			getVal() { return this.#priv; }
		}
		const cls = class Inner { x = 1; };
	'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/tmp/w69_primary.ts'
	}, src, .ts)
	defer {
		sf.free()
	}
	assert sf.parse_diagnostics.len == 0
	assert sf.statement_nodes().len == 8
}
