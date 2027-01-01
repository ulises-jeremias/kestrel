module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_w47_fast_shared_pair_cache_overflow_and_sizing() {
	// 1. Fixed 8-slot FastSharedPairCache handles 1-bucket b2 spill cleanly without overflow map
	mut cache := checker.new_fast_shared_pair_cache(8) // 2 buckets (8 slots total)
	assert cache.alloc_bytes() == u64(8) * 16
	mut bucket0_keys := []u64{}
	for k in u64(1) .. u64(64) {
		if bucket0_keys.len < 6 {
			bucket0_keys << k
		}
	}
	for k in bucket0_keys {
		assert cache.insert_or_get(k, u32(k * 10)) == u32(k * 10)
	}
	assert cache.count() == 6
	assert cache.alloc_bytes() == u64(8) * 16
	for k in bucket0_keys {
		assert cache.get(k) or { panic('missing key ${k}') } == u32(k * 10)
	}
	// Duplicate insert returns first winner
	for k in bucket0_keys {
		assert cache.insert_or_get(k, u32(999_999)) == u32(k * 10)
	}
	unsafe {
		bucket0_keys.free()
	}
	cache.free()
	unsafe {
		free(cache)
	}

	// 2. is_med_lo (trpc-server tier: 128_916 syms) keeps inst headroom & trims dead bloat
	// while preserving is_med (250_000) & is_big (700_000) shared_dts_node_types contracts
	mut atoms := mem.new_atom_table()
	mut st_lo := checker.new_type_store_sized(true, atoms, 128_916)
	assert st_lo.shared_dts_node_types_bytes() == u64(131_072) * 16
	assert st_lo.shared_members_cache_bytes() == u64(131_072) * 16

	mut st_med := checker.new_type_store_sized(true, atoms, 250_000)
	assert st_med.shared_dts_node_types_bytes() == u64(262_144) * 16

	mut st_big := checker.new_type_store_sized(true, atoms, 700_000)
	assert st_big.shared_dts_node_types_bytes() == u64(262_144) * 16

	st_lo.free()
	st_med.free()
	st_big.free()
	atoms.free()
}

fn fast_pair_race_worker(mut cache checker.FastSharedPairCache, wid u32, start_key u64, count int) []u32 {
	mut winners := []u32{cap: count}
	for i in 0 .. count {
		k := start_key + u64(i)
		proposed := (wid << 20) | u32(i + 1)
		w := cache.insert_or_get(k, proposed)
		winners << w
	}
	return winners
}

fn test_w47_fast_shared_pair_cache_concurrent_canonical_winner() {
	// Concurrent 8-thread race exercising CAS(0, key) + 1-bucket spill with single winner per key
	mut cache := checker.new_fast_shared_pair_cache(1024)
	n_keys := 120
	n_threads := 8
	mut threads := []thread []u32{cap: n_threads}
	for wi in 0 .. n_threads {
		threads << spawn fast_pair_race_worker(mut cache, u32(wi + 1), u64(1), n_keys)
	}
	mut all_winners := [][]u32{cap: n_threads}
	for th in threads {
		all_winners << th.wait()
	}
	assert cache.count() == u64(n_keys)
	for i in 0 .. n_keys {
		w0 := all_winners[0][i]
		assert w0 != 0
		for wi in 1 .. n_threads {
			assert all_winners[wi][i] == w0
		}
		assert cache.get(u64(1) + u64(i)) or { u32(0) } == w0
	}
	unsafe {
		for mut w in all_winners {
			w.free()
		}
		all_winners.free()
	}
	cache.free()
	unsafe {
		free(cache)
	}
}

fn test_w47_shared_handle_set_and_alloc_members_unconditional() {
	mut shs := mem.new_shared_handle_set_total(1024)
	for i in u32(1) .. u32(513) {
		assert shs.insert(i * 31, i)
	}
	assert shs.count() == 512
	assert shs.contains(31, 1)
	assert shs.contains(512 * 31, 512)
	shs.free()
	unsafe {
		free(shs)
	}

	// Verify alloc_members_raw_unconditional paths (props, calls, ctors, indices)
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 128_916)
		mut props := []checker.PropertyInfo{cap: 6}
		for i in 0 .. 6 {
			props << st.make_prop(atoms.intern('w47_p${i}'), checker.GlobalSymbolId(i + 1),
				st.string_type, mem.nil_type_id, 0, mem.FileId(1), mem.NodeId(i + 1))
		}
		sig := st.alloc_signature(checker.SignatureData{})
		ix := checker.IndexInfo{
			key_type:   st.string_type
			value_type: st.number_type
			decl_file:  mem.FileId(1)
			decl_node:  mem.NodeId(99)
		}
		t1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		t2 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		rm1 := st.publish_members(t1, props, [sig], [sig], [ix])
		rm2 := st.publish_members(t2, props, [sig], [sig], [ix])
		assert rm1.props_len == 6 && rm1.call_sigs_len == 1 && rm1.ctor_sigs_len == 1
			&& rm1.indices_len == 1
		assert rm1.has_string_index && rm1.string_index_ty == st.number_type
		assert st.get_members_id(t1) == st.get_members_id(t2)
		unsafe {
			props.free()
		}
		st.free()
		atoms.free()
	}
}

fn test_w47_parallel_fast_vs_single_threaded_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	atoms := mem.new_atom_table()
	dts := '
export interface Box<A, B> {
	first: A;
	second: B;
	swap(): Box<B, A>;
}
export type Merge<A, B> = Box<A, B> & { readonly tag: A };
export declare function pair<A, B>(a: A, b: B): Merge<A, B>;
'
	mut names := ['w47_defs.d.ts']
	mut srcs := [dts]
	for wi in 0 .. 4 {
		names << 'w47_w${wi}.ts'
		srcs << '
import { pair } from "./w47_defs";
const p${wi} = pair("k", ${wi});
const s${wi} = p${wi}.swap();
export const ok_a_${wi}: number = s${wi}.first;
export const ok_t_${wi}: string = p${wi}.tag;
export const bad_${wi}: boolean = s${wi}.second;
'
	}
	mut sfs := []&ast.SourceFileData{cap: names.len}
	mut bfs := []&binder.BoundFile{cap: names.len}
	for i, name in names {
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, srcs[i], .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	r_1t := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	r_fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert r_1t.diagnostics.len == 4
	assert r_fast.diagnostics.len == 4
	for i in 0 .. 4 {
		assert r_1t.diagnostics[i].code == 2322
		assert r_fast.diagnostics[i].code == 2322
	}
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
		unsafe {
			free(bfs[i])
			free(sfs[i])
		}
	}
	atoms.free()
}
