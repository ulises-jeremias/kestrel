module main

import os
import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import src.program
import sync.stdatomic

fn test_pr4_shared_ebr_concurrent_reclaim_and_tail_growth() {
	mut sset := mem.new_shared_handle_set_total(16)
	mut pmap := mem.new_shared_pair_map_total(16)
	defer {
		sset.free()
		pmap.free()
	}

	// Verify compact tail sizing does not break full shard capacity & growth
	assert sset.total_homes() == 1024
	assert pmap.total_homes() == 1024

	mut stop_flag := i64(0)
	sset_ptr := voidptr(sset)
	pmap_ptr := voidptr(pmap)
	stop_ptr := voidptr(&stop_flag)

	mut workers := []thread{}
	for tid in 0 .. 4 {
		workers << spawn fn [tid, sset_ptr, pmap_ptr] () {
			mut s := unsafe { &mem.SharedHandleSet(sset_ptr) }
			mut m := unsafe { &mem.SharedPairMap(pmap_ptr) }
			base := tid * 2500 + 1
			for i in 0 .. 2500 {
				id := u32(base + i)
				h := mem.hash_u32(id)
				_ = s.insert(h, id)
				key := (u64(h) << 32) | u64(id)
				got := m.insert_or_get(key, id)
				assert got == id
				assert s.contains(h, id)
				assert (m.get(key) or { u32(0) }) == id
			}
		}()
	}
	for _ in 0 .. 2 {
		workers << spawn fn [sset_ptr, pmap_ptr, stop_ptr] () {
			mut s := unsafe { &mem.SharedHandleSet(sset_ptr) }
			mut m := unsafe { &mem.SharedPairMap(pmap_ptr) }
			sf := unsafe { &i64(stop_ptr) }
			for stdatomic.load_i64(sf) == 0 {
				s.reclaim_retired()
				m.reclaim_retired()
			}
		}()
	}
	for i in 0 .. 4 {
		workers[i].wait()
	}
	stdatomic.store_i64(&stop_flag, 1)
	for i in 4 .. workers.len {
		workers[i].wait()
	}

	// Quiesced reclaim must drain all retired buffers cleanly without data loss.
	sset.reclaim_retired()
	pmap.reclaim_retired()
	assert sset.count() == 10000
	assert pmap.count() == 10000
	for id in u32(1) .. u32(10001) {
		h := mem.hash_u32(id)
		assert sset.contains(h, id)
		key := (u64(h) << 32) | u64(id)
		assert (pmap.get(key) or { u32(0) }) == id
	}
}

fn test_pr4_allocator_controls_safe_across_backends() {
	_ = mem.configure_allocator_decay(10, 0)
	_ = mem.flush_caller_tcache()
	mem.pin_compact_arena()
	_ = mem.purge_allocator_pages()
	_ = program.purge_allocator_pages()
}

fn test_pr4_ast_freeze_trims_moderate_tail_slack() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	// Pre-size a 1024-word pool (~4 KiB) but populate only ~2.8 KiB (~70% full).
	// Prior 3/4 gate kept the full 4 KiB bin; PR4 must trim whenever bin shrinks >= 128 B.
	mut tree := ast.new_ast_tree_sized(512, 32, 64, 16, atoms)
	defer {
		tree.free()
	}
	pre_cap := tree.pool.words.cap
	assert pre_cap >= 1024
	for i in 0 .. 90 {
		_ = tree.alloc_identifier(.identifier, ast.nf_none, i * 2, i * 2 + 1, mem.AtomId(i + 1))
	}
	tree.freeze()
	assert tree.is_frozen()
	assert tree.pool.words.cap < pre_cap
	assert tree.pool.words.cap == tree.pool.words.len
}

fn test_pr4_bound_file_dense_flow_and_compact_tables() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut tree := ast.new_ast_tree_sized(64, 8, 16, 8, atoms)
	root := tree.alloc_node(.source_file, ast.nb_none, ast.nf_none, 0, 100)
	mut ids := []mem.NodeId{}
	for i in 0 .. 12 {
		ids << tree.alloc_identifier(.identifier, ast.nf_none, i * 3, i * 3 + 2, mem.AtomId(i + 1))
	}
	tree.freeze()
	mut sf := &ast.SourceFileData{
		root:       root
		node_count: 13
		tree:       tree
	}
	defer {
		sf.free()
	}

	mut bf := &binder.BoundFile{
		sf:                 sf
		atoms:              atoms
		use_unmanaged_maps: true
		lazy_init_mask:     binder.bf_lazy_sentinel | binder.bf_map_symbol | binder.bf_map_flow
	}
	binder.init_symbol_slab_into(mut bf.symbols, 16)
	binder.init_symbol_table_pool_ex_into(mut bf.symbol_tables, 4, 16, true)
	binder.init_flow_pool_into(mut bf.flows, 16)
	binder.init_flow_dense_by_node(mut bf.flows, 13)
	bf.u_sym = binder.new_unmanaged_map_u32(16)
	defer {
		bf.free_unmanaged()
	}

	f1 := bf.flows.alloc(binder.flow_start, root)
	f2 := bf.flows.alloc_ex(binder.flow_assignment, ids[0], f1, root)
	bf.set_flow_nonzero(ids[0], f1)
	bf.set_flow(ids[1], f2)
	assert bf.flow_of(ids[0]) == f1
	assert bf.flow_of(ids[1]) == f2
	assert bf.flow_of(ids[2]) == mem.nil_flow_id
	bf.delete_flow(ids[0])
	assert bf.flow_of(ids[0]) == mem.nil_flow_id

	// Verify SymbolTablePool promotes past 8 entries cleanly & freeze compacts map/tables.
	tbl := bf.symbol_tables.alloc(4)
	for i in 0 .. 12 {
		sym_id := bf.symbols.alloc(binder.sym_block_scoped_variable, mem.AtomId(i + 1))
		bf.symbol_tables.set(tbl, mem.AtomId(i + 1), sym_id)
		bf.set_symbol(ids[i], sym_id)
	}
	bf.freeze()
	for i in 0 .. 12 {
		assert bf.symbol_tables.get(tbl, mem.AtomId(i + 1)) != mem.nil_symbol_id
		assert bf.symbol_of(ids[i]) != mem.nil_symbol_id
	}

	// Verify flow_of degrades safely to nil after free_flows_after_check() and tree free.
	bf.free_flows_after_check()
	assert bf.flow_of(ids[1]) == mem.nil_flow_id
}

fn pr4b_run_check_files(n_files int, mode checker.CheckExecutionMode, workers int) []string {
	atoms := mem.new_preseeded_atom_table()
	mut opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	mut sfs := []&ast.SourceFileData{cap: n_files}
	mut bfs := []&binder.BoundFile{cap: n_files}
	for idx in 0 .. n_files {
		fname := '/pr4b/file_${idx}.ts'
		src := 'export interface Box${idx}<T> { val: T; next?: Box${idx}<T>; }\n' +
			'export type Pair${idx}<A, B> = A extends B ? { ok: true; a: A } : { ok: false; b: B };\n' +
			'export function use${idx}(x: string | number | null): number {\n' +
			'  if (typeof x === "string") return x.length;\n' +
			'  if (typeof x === "number") return x + ${idx};\n' +
			'  const p: Pair${idx}<"a", "a" | "b"> = { ok: true, a: "a" };\n' +
			'  const bad: Box${idx}<number> = { val: "wrong_${idx}" };\n' +
			'  return p.ok ? 1 : bad.val;\n' +
			'}\n'
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                      mode
		checker_count:             workers
		has_explicit_checkers:     true
		release_flows_after_check: true
	})
	mut keys := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		keys << '${d.file_name}:${d.start}:${d.code}'
	}
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return keys
}

fn test_pr4b_je_conf_and_worker_cache_shrink_parity() {
	je_hdr := os.read_file('src/cli/je_conf.h') or { panic(err) }
	assert je_hdr.contains('narenas:8')
	assert je_hdr.contains('dirty_decay_ms:250')
	assert je_hdr.contains('muzzy_decay_ms:0')
	assert je_hdr.contains('lg_tcache_max:15')

	// Exercise FlatMapU64 / SwissMapU64 clear+shrink_to_fit and free->reuse paths used by prune_caches
	mut fm := mem.new_flat_map_u64[u32](128)
	mut sm := mem.new_swiss_map_u64[u32](128)
	defer {
		fm.free()
		sm.free()
	}
	for i in u64(1) .. u64(2500) {
		fm.set(i, u32(i * 3))
		sm.set(i, u32(i * 5))
	}
	fm.clear()
	fm.shrink_to_fit()
	sm.clear()
	sm.shrink_to_fit()
	assert fm.count() == 0
	assert sm.count() == 0
	fm.free()
	sm.free()
	fm.set(42, 777)
	sm.set(42, 888)
	assert (fm.get(42) or { u32(0) }) == 777
	assert (sm.get(42) or { u32(0) }) == 888

	// Multi-batch check across 10 workers (.fast) and 4 workers (.parallel) must match single-threaded
	d_single := pr4b_run_check_files(48, .single_threaded, 1)
	d_par := pr4b_run_check_files(48, .parallel, 4)
	d_fast := pr4b_run_check_files(48, .fast, 10)
	assert d_single.len == 48
	assert d_par == d_single
	assert d_fast == d_single
}
