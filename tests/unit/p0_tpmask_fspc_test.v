module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn test_p0_flat_slab_reserves_zod_headroom() {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st_small := checker.new_type_store_sized(true, atoms, 102_559)
	assert st_small.types.reserve_bytes >= u64(256) * 1024 * 1024
	assert st_small.type_lists.reserve_bytes >= u64(256) * 1024 * 1024
	assert st_small.tp_mask_slab.reserve_bytes >= u64(128) * 1024 * 1024
	assert st_small.sig_tp_mask_slab.reserve_bytes >= u64(128) * 1024 * 1024
	assert st_small.alias_insts.reserve_bytes >= u64(64) * 1024 * 1024
	st_small.free()
	unsafe {
		free(st_small)
	}

	mut st_shared := checker.new_type_store_sized(true, atoms, 250_000)
	assert st_shared.alias_insts.reserve_bytes >= u64(256) * 1024 * 1024
	assert st_shared.prop_map_bytes.reserve_bytes >= u64(256) * 1024 * 1024
	assert st_shared.tp_mask_slab.reserve_bytes >= u64(256) * 1024 * 1024
	assert st_shared.sig_tp_mask_slab.reserve_bytes >= u64(256) * 1024 * 1024
	assert st_shared.shared_sig_mat_map.alloc_bytes() >= u64(4_096) * 16
	assert st_shared.shared_union2_cache.alloc_bytes() == u64(256) * 16
	assert st_shared.shared_intersect2_cache.alloc_bytes() == u64(256) * 16
	st_shared.free()
	unsafe {
		free(st_shared)
	}
}

fn test_p0_fspc_u32_atomic_ways_and_start_p_fast_insert() {
	mut cache := checker.new_fast_shared_pair_cache_with_overflow(8)
	// Find 7 keys hashing into bucket 0 so ways 0..4 fill and 5..6 spill.
	mut keys := []u64{}
	mut cand := u64(1)
	for keys.len < 7 {
		if (checker.fast_pair_hash(cand) & 1) == 0 {
			keys << cand
		}
		cand++
	}
	for i, k in keys {
		val := match i {
			0 { u32(0) }
			1 { u32(0x1234_5678) }
			2 { u32(0xFFFF_FFFC) }
			else { u32(500 + i) }
		}
		h := checker.fast_pair_hash(k)
		if (i & 1) == 0 {
			assert cache.insert_or_get_hashed(k, h, val) == val
		} else {
			cache.put_hashed(k, h, val)
		}
	}
	assert cache.count() == 7
	for i, k in keys {
		expected := match i {
			0 { u32(0) }
			1 { u32(0x1234_5678) }
			2 { u32(0xFFFF_FFFC) }
			else { u32(500 + i) }
		}
		assert cache.get(k) or { panic('missing key ${i}') } == expected
		assert cache.insert_or_get(k, u32(9999)) == expected
	}
	// Overflow sentinel still overrides fast slots.
	assert cache.insert_or_get(u64(9001), u32(0xFFFF_FFFE)) == u32(0xFFFF_FFFE)
	assert cache.insert_or_get(u64(9001), u32(12)) == u32(0xFFFF_FFFE)
	assert cache.get(u64(9001)) or { panic('missing sentinel') } == u32(0xFFFF_FFFE)
	assert cache.count() == 8
	unsafe {
		keys.free()
	}
	cache.free()
	unsafe {
		free(cache)
	}
}

fn p0_conc_fspc_put_worker(mut cache checker.FastSharedPairCache, wid u32, n_keys int) {
	for i in 0 .. n_keys {
		k := u64(i + 1)
		h := checker.fast_pair_hash(k)
		val := (wid << 16) | u32(i)
		if (i + int(wid)) % 3 == 0 {
			cache.put_hashed(k, h, val)
		} else {
			w := cache.insert_or_get_hashed(k, h, val)
			if g := cache.get_with_hash(k, h) {
				assert g == w
			} else {
				panic('missing concurrent key ${k}')
			}
		}
	}
}

fn test_p0_fspc_concurrent_adjacent_ways_race_clean() {
	// 4 slots => 1 bucket with 5 adjacent u32 value slots sharing 8-byte words!
	mut cache := checker.new_fast_shared_pair_cache_with_overflow(4)
	n_threads := 8
	n_keys := 64
	mut threads := []thread{cap: n_threads}
	for wi in 0 .. n_threads {
		threads << spawn p0_conc_fspc_put_worker(mut cache, u32(wi + 1), n_keys)
	}
	for th in threads {
		th.wait()
	}
	assert cache.count() == u64(n_keys)
	for i in 0 .. n_keys {
		_ = cache.get(u64(i + 1)) or { panic('missing final key ${i + 1}') }
	}
	unsafe {
		threads.free()
	}
	cache.free()
	unsafe {
		free(cache)
	}
}

fn p0_conc_slab_worker(mut st checker.TypeStore, base_id u32) {
	for i in 0 .. 512 {
		tid := mem.TypeId(base_id + u32(i))
		mask := (u64(1) << (i & 63)) | (u64(1) << ((i + 7) & 63))
		st.set_tp_mask_shared(tid, mask)
		assert st.get_tp_mask_shared(tid) == mask

		sid := mem.SignatureId(base_id + u32(i))
		smask := (u64(1) << ((i + 3) & 63)) | (u64(1) << ((i + 19) & 63))
		st.set_sig_tp_mask_shared(sid, smask)
		assert st.get_sig_tp_mask_shared(sid) == smask

		fid := u32(16_384) + base_id + u32(i)
		want := (fid & 1) == 0
		st.set_bf_has_mod_decls_cached(fid, want)
		assert st.get_bf_has_mod_decls_cached(fid) == u8(if want { 2 } else { 1 })
	}
}

fn test_p0_tp_mask_sig_mask_and_bf_mod_slabs() {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 120_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	// Exceeds legacy 16K/8K ring sizes by a wide margin.
	high_tid := mem.TypeId(70_000)
	high_sid := mem.SignatureId(50_000)
	assert st.get_tp_mask_shared(high_tid) == 0
	st.set_tp_mask_shared(high_tid, u64(0xCAFE_BABE_0000_0001))
	assert st.get_tp_mask_shared(high_tid) == u64(0xCAFE_BABE_0000_0001)
	// First non-zero write sticks (write-once semantics).
	st.set_tp_mask_shared(high_tid, u64(0x1))
	assert st.get_tp_mask_shared(high_tid) == u64(0xCAFE_BABE_0000_0001)

	assert st.get_sig_tp_mask_shared(high_sid) == 0
	st.set_sig_tp_mask_shared(high_sid, u64(0xDEAD_BEEF_0000_0002))
	assert st.get_sig_tp_mask_shared(high_sid) == u64(0xDEAD_BEEF_0000_0002)
	// clear_sig_tp_var_bits must also clear sig_tp_mask_slab.
	st.clear_sig_tp_var_bits(high_sid)
	assert st.get_sig_tp_mask_shared(high_sid) == 0

	// bf_has_mod_bits covers file_id >= 16384 as well as small IDs.
	assert st.get_bf_has_mod_decls_cached(0) == 0
	assert st.get_bf_has_mod_decls_cached(1) == 0
	st.set_bf_has_mod_decls_cached(1, false)
	st.set_bf_has_mod_decls_cached(16_384, true)
	st.set_bf_has_mod_decls_cached(40_000, false)
	assert st.get_bf_has_mod_decls_cached(1) == 1
	assert st.get_bf_has_mod_decls_cached(16_384) == 2
	assert st.get_bf_has_mod_decls_cached(40_000) == 1

	// Concurrent writes across disjoint and adjacent slots under TSAN.
	mut threads := []thread{cap: 6}
	for wi in 0 .. 6 {
		threads << spawn p0_conc_slab_worker(mut st, u32(100_000 + wi * 512))
	}
	for th in threads {
		th.wait()
	}
	unsafe {
		threads.free()
	}
}

fn p0_check_single_file(src string, name string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		target:             .es2022
		module:             .esnext
	}
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return res
}

fn test_p0_tag_memo_multi_param_and_single_thread_mod_cache() {
	src := '
interface Tagged<K extends string, V> { _tag: K; value: V; }
type Union8 =
	| Tagged<"a", 1>
	| Tagged<"b", 2>
	| Tagged<"c", 3>
	| Tagged<"d", 4>
	| Tagged<"e", 5>
	| Tagged<"f", 6>
	| Tagged<"g", 7>
	| Tagged<"h", 8>
	| Tagged<"i", 9>;

// Extra param E appears only in the true branch, not extends — broadened tag_memo must still agree!
type ExtractWithExtra<U, K extends string, E> =
	U extends Tagged<K, infer V> ? [V, E] : never;
type R1 = ExtractWithExtra<Union8, "d", boolean>;
const ok1: R1 = [4, true];

// Extra param K2 also appears in extends — must stay sound (never falsely skip matching members)!
interface Pair<A extends string, B extends string> { a: A; b: B; }
type PairUnion =
	| Pair<"a", "x"> | Pair<"a", "y"> | Pair<"b", "x"> | Pair<"b", "y">
	| Pair<"c", "x"> | Pair<"c", "y"> | Pair<"d", "x"> | Pair<"d", "y">;
type MatchPair<U, A extends string, B extends string> = U extends Pair<A, B> ? U : never;
type R2 = MatchPair<PairUnion, "a", "y">;
const ok2: R2 = { a: "a", b: "y" };

// Deep conditional chain (> 16 nesting) exercising unconditional lazy_cond_mapper.
type Step<T, N extends any[]> = N["length"] extends 20 ? T : Step<T, [unknown, ...N]>;
type R3 = Step<number, []>;
const ok3: R3 = 42;

// Namespace declaration resolution works identically with cached bf_has_mod_decls.
namespace OuterNS {
	export interface Inner { x: string; }
	export const v: Inner = { x: "hi" };
}
export { ok1, ok2, ok3 };
'
	res := p0_check_single_file(src, '/p0_test.ts')
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
