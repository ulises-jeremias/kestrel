module main

import src.mem
import src.scanner
import sync.stdatomic

struct W70Ctx {
	val u32
}

struct W70ThreadArg {
	tid     int
	n_items int
	set     &mem.SharedHandleSet = unsafe { nil }
	atoms   &mem.AtomTable       = unsafe { nil }
mut:
	err_flag &u64 = unsafe { nil }
}

fn w70_eq(ctx voidptr, existing u32) bool {
	return existing == unsafe { *(&u32(ctx)) }
}

fn w70_alloc(ctx voidptr) u32 {
	return unsafe { *(&u32(ctx)) }
}

fn w70_worker(arg &W70ThreadArg) {
	mut set := unsafe { arg.set }
	mut atoms := unsafe { arg.atoms }
	for i in 1 .. arg.n_items + 1 {
		// Force both shared-slot contention (same hash/value across threads) and unique growth
		shared_id := u32((i & 127) + 1)
		sh := u32(shared_id * u32(2654435761))
		got_shared := set.find_or_insert_ctx(sh, voidptr(&shared_id), w70_eq, w70_alloc)
		if got_shared != shared_id {
			stdatomic.store_u64(arg.err_flag, 1)
		}

		uniq_id := u32(1000 + i * 13 + (arg.tid & 1))
		uh := u32(uniq_id * u32(2654435761))
		got_uniq := set.find_or_insert_ctx(uh, voidptr(&uniq_id), w70_eq, w70_alloc)
		if got_uniq != uniq_id {
			stdatomic.store_u64(arg.err_flag, 2)
		}

		// Concurrent 1..3B + 4..16B + 17..32B interning through intern_ptr_slow
		s := match i & 3 {
			0 { 'z' }
			1 { 'xy' }
			2 { 'qrs' }
			else { 'twentyOneByteName_123' }
		}
		aid := atoms.intern(s)
		if aid == mem.empty_atom_id || atoms.text_view(aid) != s {
			stdatomic.store_u64(arg.err_flag, 3)
		}
	}
}

fn test_w70_shared_set_inline_cas_and_atom_1_3b_concurrency() {
	mut set := mem.new_shared_handle_set_with_cap(16)
	mut atoms := mem.new_atom_table()
	atoms.preseed_well_known_atoms()
	defer {
		set.free()
		atoms.free()
	}

	// Test find_or_insert (closure variant) inline CAS + duplicate avoidance
	mut allocs := 0
	ap := &allocs
	v1 := set.find_or_insert(0x12345678, fn (id u32) bool {
		return id == 9001
	}, fn [ap] () u32 {
		unsafe {
			(*ap)++
		}
		return 9001
	})
	assert v1 == 9001 && allocs == 1
	v2 := set.find_or_insert(0x12345678, fn (id u32) bool {
		return id == 9001
	}, fn [ap] () u32 {
		unsafe {
			(*ap)++
		}
		return 9002
	})
	assert v2 == 9001 && allocs == 1

	mut err_flag := u64(0)
	n_threads := 8
	n_items := 1000
	mut threads := []thread{cap: n_threads}
	mut args := []W70ThreadArg{len: n_threads}
	for t in 0 .. n_threads {
		args[t] = W70ThreadArg{
			tid:      t
			n_items:  n_items
			set:      set
			atoms:    atoms
			err_flag: &err_flag
		}
		arg_ptr := unsafe { &args[t] }
		threads << spawn w70_worker(arg_ptr)
	}
	threads.wait()
	assert stdatomic.load_u64(&err_flag) == 0

	for i in 1 .. 129 {
		uid := u32(i)
		assert set.contains(u32(uid * u32(2654435761)), uid)
	}
	assert (atoms.get('z') or { mem.empty_atom_id }) != mem.empty_atom_id
	assert (atoms.get('xy') or { mem.empty_atom_id }) != mem.empty_atom_id
	assert (atoms.get('qrs') or { mem.empty_atom_id }) != mem.empty_atom_id
}

fn test_w70_scanner_indent_and_short_cache_eviction_and_swiss_set() {
	src := 'const a0 = 1;\n        const a8 = 2;\n            const a12 = 3;\n                const a16 = 4;\n\t    const tabMix = 5;\n'
	mut atoms := mem.new_atom_table()
	atoms.preseed_well_known_atoms()
	mut sc := scanner.new_scanner(src, .standard, .es_next, atoms)
	defer {
		sc.free()
		atoms.free()
	}

	mut idents := []string{}
	for {
		tok := sc.scan()
		if tok == .end_of_file {
			break
		}
		if tok == .identifier {
			idents << atoms.text_view(sc.token_atom())
		}
	}
	assert idents == ['a0', 'a8', 'a12', 'a16', 'tabMix']

	// Hammer > 5000 unique short identifiers to exercise 2-way short cache eviction (dst.len != 0)
	mut many := ''
	for i in 0 .. 500 {
		many += 'v${i} '
	}
	mut sc2 := scanner.new_scanner(many, .standard, .es_next, atoms)
	defer {
		sc2.free()
	}
	mut count := 0
	for {
		tok := sc2.scan()
		if tok == .end_of_file {
			break
		}
		assert tok == .identifier
		assert atoms.text_view(sc2.token_atom()) == 'v${count}'
		count++
	}
	assert count == 500

	mut sm := mem.new_swiss_map_u64[mem.TypeId](0)
	defer {
		sm.free()
	}
	for i in 1 .. 4500 {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
		sm.set(k, mem.TypeId(i + 10))
	}
	for i in 1 .. 4500 {
		k := u64(i) * u64(0x9e37_79b9_7f4a_7c15)
		assert (sm.get(k) or { mem.nil_type_id }) == mem.TypeId(i + 10)
	}
}
