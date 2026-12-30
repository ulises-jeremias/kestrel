module main

import runtime
import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import strings

struct Pr3bFile {
	name string
	src  string
}

fn pr3b_build_env(files []Pr3bFile, opts tsmod.CompilerOptions) (&checker.ProgramEnv, []&ast.SourceFileData, []&binder.BoundFile, &mem.AtomTable) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return env, sfs, bfs, atoms
}

fn pr3b_free_env(mut env checker.ProgramEnv, mut sfs []&ast.SourceFileData, mut bfs []&binder.BoundFile, mut atoms mem.AtomTable) {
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
}

fn pr3b_diag_sigs(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}:${d.message}'
	}
	return out
}

struct EbrStressShared {
mut:
	pair_map   &mem.SharedPairMap
	handle_set &mem.SharedHandleSet
	failures   u64
}

fn pr3b_ebr_alloc_id(ctx voidptr) u32 {
	return u32(u64(ctx))
}

fn pr3b_ebr_create_pair(ctx voidptr) u32 {
	return u32(u64(ctx))
}

fn pr3b_ebr_eq_id(ctx voidptr, existing u32) bool {
	return existing == u32(u64(ctx))
}

fn pr3b_ebr_stress_worker(tid int, mut shared_ctx EbrStressShared) {
	iters := 2400
	for batch in 0 .. 12 {
		mem.ebr_enter_scope()
		for i in 0 .. 200 {
			idx := batch * 200 + i
			k := u64(idx + 1) | (u64(tid + 1) << 32)
			expected_v := u32((idx + 1) * 7 + tid)
			got := shared_ctx.pair_map.insert_or_get_ebr_held(k, expected_v)
			if got != expected_v {
				mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
			}
			// Nested ebr_enter/get inside batch scope must hit depth >= 1 fast path cleanly.
			if got2 := shared_ctx.pair_map.get_ebr_held(k) {
				if got2 != expected_v {
					mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
				}
			} else {
				mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
			}
			if got3 := shared_ctx.pair_map.get(k) {
				if got3 != expected_v {
					mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
				}
			} else {
				mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
			}
			h_val := u32(tid * iters + idx + 100)
			hs := h_val * u32(0x9e3779b9)
			ctx_ptr := unsafe { voidptr(u64(h_val)) }
			ins_id := shared_ctx.handle_set.find_or_insert_ctx_ebr_held(hs, ctx_ptr,
				pr3b_ebr_eq_id, pr3b_ebr_alloc_id)
			if ins_id != h_val {
				mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
			}
			if !shared_ctx.handle_set.contains_ebr_held(hs, h_val) {
				mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
			}
			res_v := shared_ctx.pair_map.reserve_or_get_ebr_held(k + u64(1 << 48), ctx_ptr,
				pr3b_ebr_create_pair)
			if res_v != h_val {
				mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
			}
		}
		mem.ebr_exit_scope()
		if (batch & 3) == 3 {
			shared_ctx.pair_map.reclaim_retired()
			shared_ctx.handle_set.reclaim_retired()
		}
	}
}

fn test_pr3b_batch_scoped_ebr_shared_maps_concurrent_stress() {
	mut pm := mem.new_shared_pair_map_total(64)
	mut hs := mem.new_shared_handle_set_total(64)
	mut shared_ctx := &EbrStressShared{
		pair_map:   pm
		handle_set: hs
	}
	mut threads := []thread{cap: 6}
	for tid in 0 .. 6 {
		threads << spawn pr3b_ebr_stress_worker(tid, mut shared_ctx)
	}
	for th in threads {
		th.wait()
	}
	pm.reclaim_retired()
	hs.reclaim_retired()
	assert shared_ctx.failures == 0
	assert pm.count() == 6 * 2400 * 2
	assert hs.count() == 6 * 2400
	pm.free()
	hs.free()
	$if !gcboehm ? {
		unsafe {
			free(pm)
			free(hs)
			free(shared_ctx)
		}
	}
}

fn test_pr3b_atomic_helpers_acq_rel() {
	mut v := u64(10)
	mem.atomic_store_rel_u64(&v, 20)
	assert mem.atomic_load_acq_u64(&v) == 20
	assert mem.atomic_add_acq_rel_u64(&v, 5) == 25
	assert mem.atomic_load_rlx_u64(&v) == 25
	assert mem.atomic_sub_acq_rel_u64(&v, 25) == 0
	assert mem.atomic_cas_acq_rel_u64(&v, 0, 42)
	assert !mem.atomic_cas_acq_rel_u64(&v, 0, 99)
	assert mem.atomic_swap_acq_rel_u64(&v, 100) == 42
	assert mem.atomic_fetch_or_acq_rel_u64(&v, 0x10) == 100
	assert mem.atomic_load_acq_u64(&v) == (u64(100) | u64(0x10))
}

fn test_pr3b_physical_core_cap_and_explicit_override() {
	raw_cpus := runtime.nr_cpus()
	eff := checker.effective_fast_cpus()
	assert eff >= 1
	assert eff <= raw_cpus
	assert eff <= 16

	default_fast := checker.resolve_pool_options(tsmod.CompilerOptions{
		fast: .ts_true
	}, unsafe { nil })
	assert default_fast.checker_count >= 1
	assert default_fast.checker_count <= 16
	assert !default_fast.has_explicit_checkers
	if eff > 1 {
		assert default_fast.checker_count == eff
	}

	explicit := checker.resolve_pool_options(tsmod.CompilerOptions{
		fast:     .ts_true
		checkers: 16
	}, unsafe { nil })
	assert explicit.checker_count == 16
	assert explicit.has_explicit_checkers
}

fn test_pr3b_long_part_unlocks_above_rem_files_2_and_top_ready_weight() {
	mut big := strings.new_builder(32768)
	big.write_string('// big file\n')
	for i in 0 .. 720 {
		big.write_string('export function fn_${i}(x: number): number { const a = x + ${i}; const b = a * 2; return b - 1; }\n')
	}
	mut files := [Pr3bFile{
		name: 'big.ts'
		src:  big.str()
	}]
	for i in 0 .. 6 {
		files << Pr3bFile{
			name: 'small_${i}.ts'
			src:  'export const s_${i}: number = ${i};\n'
		}
	}
	mut env, mut sfs, mut bfs, mut atoms := pr3b_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut queue := checker.new_file_queue(env, 8)
	first := queue.next() or {
		assert false
		return
	}
	assert first == 0 // big.ts is heaviest and ready first
	assert queue.remaining_files_estimate() == 6
	top_w := queue.top_ready_weight()
	assert top_w > 0

	mut tracker := checker.new_file_part_tracker(8)
	tracker.set_env(env)
	tracker.set_queue(queue)
	stmts := env.files[0].statement_nodes()
	_ = tracker.begin_file_stmts(0, 0, stmts) or {
		assert false
		return
	}
	// Even with 6 remaining files (> 2), long_part must allow statement stealing when
	// top_w is small relative to big.ts remaining AST cost.
	stolen := tracker.try_steal_long_part(queue.remaining_cost_estimate(), top_w, 8)
	assert stolen != none
	if mut sj := stolen {
		tracker.finish_stolen_stmts(mut sj.stmt_job.slot, []diag.Diagnostic{}, false)
	}
	_, _ = tracker.end_file_stmts(0)
	tracker.free_extra_part_slots()
	tracker.free()
	queue.free()
	$if !gcboehm ? {
		unsafe {
			free(tracker)
			free(queue)
		}
	}
	pr3b_free_env(mut env, mut sfs, mut bfs, mut atoms)
}

fn test_pr3b_lone_large_recheck_straggler_parity() {
	mut big := strings.new_builder(65536)
	big.write_string('type Box<T> = { v: T; next?: Box<Box<T>> };\n')
	big.write_string('export const bad: Box<number> = { v: "wrong" };\n')
	for i in 0 .. 400 {
		big.write_string('export function helper_${i}(x: number): number { const y = x + ${i}; return y * 2; }\n')
	}
	files := [
		Pr3bFile{
			name: 'big_recheck.ts'
			src:  big.str()
		},
		Pr3bFile{
			name: 'leaf.ts'
			src:  'export const ok: number = 1;\n'
		},
	]
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	st_res := fn [files, opts] () checker.CheckResult {
		mut env, mut sfs, mut bfs, mut atoms := pr3b_build_env(files, opts)
		assert env.files[0].node_count >= 4096
		res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .single_threaded
			checker_count:         1
			has_explicit_checkers: true
		})
		pr3b_free_env(mut env, mut sfs, mut bfs, mut atoms)
		return res
	}()
	fast_res := fn [files, opts] () checker.CheckResult {
		mut env, mut sfs, mut bfs, mut atoms := pr3b_build_env(files, opts)
		res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .fast
			checker_count:         8
			has_explicit_checkers: true
		})
		pr3b_free_env(mut env, mut sfs, mut bfs, mut atoms)
		return res
	}()
	assert pr3b_diag_sigs(fast_res.diagnostics) == pr3b_diag_sigs(st_res.diagnostics)
}

fn test_pr3b_long_part_sub_threshold_stmts_does_not_mask_other_work() {
	mut files := []Pr3bFile{cap: 7}
	for i in 0 .. 7 {
		files << Pr3bFile{
			name: 'f_${i}.ts'
			src:  'export const v_${i}: number = ${i};\n'
		}
	}
	mut env, mut sfs, mut bfs, mut atoms := pr3b_build_env(files, tsmod.CompilerOptions{
		no_lib: .ts_true
	})
	mut queue := checker.new_file_queue(env, 8)
	_ = queue.next() or {
		assert false
		return
	}
	assert queue.remaining_files_estimate() == 6

	// Leave tracker.env nil so begin_file_stmts uses stmts.len * 256 deterministically.
	mut tracker := checker.new_file_part_tracker(8)
	tracker.set_queue(queue)
	mut stmts := []mem.NodeId{cap: 160}
	for i in 0 .. 160 {
		stmts << mem.NodeId(i + 1)
	}
	_ = tracker.begin_file_stmts(0, 0, stmts) or {
		assert false
		return
	}
	mut d_items := []checker.DeferredCheckItem{cap: 60}
	for i in 0 .. 60 {
		d_items << checker.DeferredCheckItem{
			node: mem.NodeId(i + 1)
			kind: 1
		}
	}
	_ = tracker.begin_deferred_nodes(1, 1, d_items) or {
		assert false
		return
	}
	// stmts score = 40960 (< 65536), deferred score = 30720 (> min_ast_score 16384).
	// Rejecting the sub-threshold stmts job must still steal the deferred job.
	mut stolen := tracker.try_steal_long_part(queue.remaining_cost_estimate(), queue.top_ready_weight(),
		8) or {
		assert false, 'expected deferred_items steal instead of masking by sub-65536 stmts'
		return
	}
	assert stolen.kind == .deferred_items
	tracker.finish_stolen_deferred_nodes(mut stolen.deferred_job.slot, [], false)
	_, _ = tracker.end_deferred_nodes(1)
	_, _ = tracker.end_file_stmts(0)
	tracker.free_extra_part_slots()
	tracker.free()
	queue.free()
	$if !gcboehm ? {
		unsafe {
			free(tracker)
			free(queue)
		}
	}
	pr3b_free_env(mut env, mut sfs, mut bfs, mut atoms)
}

fn pr3b_ebr_unpinned_stress_worker(tid int, mut shared_ctx EbrStressShared) {
	for i in 0 .. 1600 {
		k := u64(i + 1) | (u64(tid + 100) << 32)
		expected_v := u32((i + 1) * 11 + tid)
		got := shared_ctx.pair_map.insert_or_get(k, expected_v)
		if got != expected_v {
			mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
		}
		if got2 := shared_ctx.pair_map.get(k) {
			if got2 != expected_v {
				mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
			}
		} else {
			mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
		}
		h_val := u32((tid + 100) * 1600 + i + 100)
		hs := h_val * u32(0x9e3779b9)
		ctx_ptr := unsafe { voidptr(u64(h_val)) }
		if shared_ctx.handle_set.find_or_insert_ctx(hs, ctx_ptr, pr3b_ebr_eq_id, pr3b_ebr_alloc_id) != h_val {
			mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
		}
		if !shared_ctx.handle_set.contains(hs, h_val) {
			mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
		}
		if shared_ctx.handle_set.find_ctx(hs, ctx_ptr, pr3b_ebr_eq_id) != h_val {
			mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
		}
		if shared_ctx.pair_map.reserve_or_get(k + u64(1 << 49), ctx_ptr, pr3b_ebr_create_pair) != h_val {
			mem.atomic_fetch_add_rlx_u64(&shared_ctx.failures, 1)
		}
		if (i & 255) == 255 {
			shared_ctx.pair_map.reclaim_retired()
			shared_ctx.handle_set.reclaim_retired()
		}
	}
}

fn test_pr3b_ebr_is_pinned_nesting_and_lookup_skip() {
	mut pm := mem.new_shared_pair_map_total(64)
	mut hs := mem.new_shared_handle_set_total(64)
	supported := mem.ebr_is_supported()
	if supported {
		assert !mem.ebr_is_pinned()
	}
	mem.ebr_enter_scope()
	if supported {
		assert mem.ebr_is_pinned()
	} else {
		assert !mem.ebr_is_pinned()
	}
	// Nested scope preserves pin until outermost exit
	mem.ebr_enter_scope()
	assert pm.insert_or_get(101, 42) == 42
	assert (pm.get(101) or { 0 }) == 42
	ctx_ptr := unsafe { voidptr(u64(77)) }
	assert hs.insert(0x1234, 77)
	assert hs.contains(0x1234, 77)
	assert hs.find_ctx(0x1234, ctx_ptr, pr3b_ebr_eq_id) == 77
	if supported {
		assert mem.ebr_is_pinned()
	}
	mem.ebr_exit_scope()
	if supported {
		assert mem.ebr_is_pinned()
	}
	mem.ebr_exit_scope()
	if supported {
		assert !mem.ebr_is_pinned()
	}
	// Direct unpinned lookups and writes across concurrent table growth & reclaim remain safe.
	assert (pm.get(101) or { 0 }) == 42
	assert hs.contains(0x1234, 77)
	mut shared_ctx := &EbrStressShared{
		pair_map:   pm
		handle_set: hs
	}
	mut threads := []thread{cap: 4}
	for tid in 0 .. 2 {
		threads << spawn pr3b_ebr_stress_worker(tid, mut shared_ctx)
		threads << spawn pr3b_ebr_unpinned_stress_worker(tid, mut shared_ctx)
	}
	for th in threads {
		th.wait()
	}
	pm.reclaim_retired()
	hs.reclaim_retired()
	assert shared_ctx.failures == 0
	assert pm.count() == 1 + 2 * 2400 * 2 + 2 * 1600 * 2
	assert hs.count() == 1 + 2 * 2400 + 2 * 1600
	pm.free()
	hs.free()
	$if !gcboehm ? {
		unsafe {
			free(pm)
			free(hs)
			free(shared_ctx)
		}
	}
}
