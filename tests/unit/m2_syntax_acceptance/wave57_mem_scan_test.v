module m2_syntax_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser
import src.scanner

fn test_wave57_shared_pair_map_concurrent_get_and_frozen_retry() {
	mut pm := mem.new_shared_pair_map_with_cap(8)
	defer {
		pm.free()
	}
	for i in u64(1) .. u64(1800) {
		k := i * u64(0x9e37_79b9_7f4a_7c15)
		assert pm.insert_or_get(k, u32(i + 100)) == u32(i + 100)
	}
	// Concurrent readers + writers to exercise SharedPairMap.get & get_frozen_slow
	mut threads := []thread{cap: 4}
	for tid in 0 .. 4 {
		threads << spawn fn [mut pm, tid] () {
			for i in u64(1) .. u64(400) {
				k := i * u64(0x9e37_79b9_7f4a_7c15)
				assert pm.get(k) or { 0 } == u32(i + 100)
				nk := (u64(5000 + tid * 1000) + i) * u64(0x9e37_79b9_7f4a_7c15)
				assert pm.insert_or_get(nk, u32(tid * 1000) + u32(i)) == u32(tid * 1000) + u32(i)
				assert pm.get(nk) or { 0 } == u32(tid * 1000) + u32(i)
			}
		}()
	}
	for t in threads {
		t.wait()
	}
	assert pm.get(u64(999999999)) == none
}

fn test_wave57_scanner_first_name_dispatch_and_binder_unreachable_flow() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	src := '
export function compute(x: number, y: number): number {
	const total = x + y;
	if (total > 10) {
		return total;
	} else {
		return 0;
	}
	const deadIdent = total + 1;
	return deadIdent;
}
export function emptyDead(a: string) {
	throw new Error(a);
	const afterThrow = a.length;
	return afterThrow;
}
'
	mut sc := scanner.new_scanner(src, .standard, .es_next, atoms)
	defer {
		sc.free()
	}
	mut saw_ident := 0
	mut saw_punct := 0
	for {
		tok := sc.scan()
		if tok == .end_of_file {
			break
		}
		if tok == .identifier {
			saw_ident++
			assert sc.token_atom() != mem.empty_atom_id
		} else if tok == .open_brace_token || tok == .close_brace_token || tok == .semicolon_token {
			saw_punct++
			assert sc.token_atom() == mem.empty_atom_id
		}
	}
	assert saw_ident >= 10 && saw_punct >= 10

	opts := mod.CompilerOptions{}
	mut sf := ast.SourceFileData{}
	parser.parse_source_file_into(mut sf, ast.SourceFileParseOptions{
		file_name: 'wave57_unreachable.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.tree.free()
	}
	assert sf.tree.is_frozen()

	mut bf := binder.BoundFile{}
	binder.bind_source_file_into_uninit_ref(mut bf, &sf, &opts)
	defer {
		bf.free()
	}
	assert bf.symbols.count() >= 4
	assert bf.u_flow.alloc_bytes() == 0 || bf.u_flow.alloc_bytes() >= u64(32 * 8)
}
