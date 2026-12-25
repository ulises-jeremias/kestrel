module checker

import ast
import diag
import mem
import sync
import sync.stdatomic
import time

// ============================================================================
// FileQueue: Dependency-aware & weight-prioritized work-stealing queue
// ============================================================================

@[nocopy]
pub struct FileQueue {
mut:
	mu            sync.Mutex
	weights       []u64
	importers     [][]int
	open_imports  []int // -1 means already taken
	taken         []bool
	in_order      []int
	by_weight     []int
	weight_rank   []int
	ready_heap    []int
	order_cursor  int
	weight_cursor int
	remaining     int
	left_weight   u64
	threads       u64
}

@[inline]
fn (mut q FileQueue) ready_push(idx int) {
	q.ready_heap << idx
	mut pos := q.ready_heap.len - 1
	rank := q.weight_rank[idx]
	for pos > 0 {
		parent := (pos - 1) >> 1
		p_idx := q.ready_heap[parent]
		if q.weight_rank[p_idx] <= rank {
			break
		}
		q.ready_heap[pos] = p_idx
		pos = parent
	}
	q.ready_heap[pos] = idx
}

@[inline]
fn (mut q FileQueue) ready_pop() int {
	n := q.ready_heap.len
	if n == 0 {
		return -1
	}
	top := q.ready_heap[0]
	last := q.ready_heap[n - 1]
	q.ready_heap.delete_last()
	m := q.ready_heap.len
	if m > 0 {
		mut pos := 0
		l_rank := q.weight_rank[last]
		for {
			left := (pos * 2) + 1
			if left >= m {
				break
			}
			mut best := left
			mut b_rank := q.weight_rank[q.ready_heap[left]]
			right := left + 1
			if right < m {
				r_rank := q.weight_rank[q.ready_heap[right]]
				if r_rank < b_rank {
					best = right
					b_rank = r_rank
				}
			}
			if l_rank <= b_rank {
				break
			}
			q.ready_heap[pos] = q.ready_heap[best]
			pos = best
		}
		q.ready_heap[pos] = last
	}
	return top
}

fn should_skip_queue_file(env &ProgramEnv, sf &ast.SourceFileData) bool {
	if cj := sf.check_js_directive {
		if !cj.enabled {
			return true
		}
	} else if sf.is_js() && env.options.check_js != .ts_true {
		return true
	}
	if sf.script_kind == .json {
		return true
	}
	if sf.is_declaration_file && env.options.skip_lib_check == .ts_true {
		return true
	}
	if sf.is_declaration_file && env.options.skip_default_lib_check == .ts_true
		&& sf.file_name.contains('lib.') {
		return true
	}
	return false
}

pub fn new_file_queue(env &ProgramEnv, worker_count int) &FileQueue {
	n := env.files.len
	mut weights := []u64{len: n}
	mut imports := [][]int{len: n}
	mut importers := [][]int{len: n}
	mut open_imports := []int{len: n}
	mut taken := []bool{len: n}
	mut in_order := []int{len: n}
	mut active_indices := []int{cap: n}
	mut skipped := []bool{len: n}
	mut left := u64(0)
	mut active_remaining := 0

	for i, sf in env.files {
		in_order[i] = i
		if should_skip_queue_file(env, sf) {
			skipped[i] = true
			taken[i] = true
			open_imports[i] = -1
		} else {
			active_indices << i
		}
	}

	for i, sf in env.files {
		if skipped[i] {
			continue
		}
		active_remaining++
		w := if sf.node_count > 0 { u64(sf.node_count) } else { u64(sf.text.len / 8 + 1) }
		weights[i] = w
		left += w

		for imp_node in sf.imports {
			mod_spec := if sf.kind(imp_node) == .string_literal {
				sf.tree.literal_text(imp_node)
			} else {
				ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if mod_spec != '' {
				target_fid := env.resolve_import_node(sf.file_id, imp_node, mod_spec)
				t_idx := env.file_index(target_fid)
				if t_idx >= 0 && t_idx != i && !skipped[t_idx] && t_idx !in imports[i] {
					imports[i] << t_idx
					importers[t_idx] << i
				}
			}
		}
		open_imports[i] = imports[i].len
	}
	unsafe {
		for i in 0 .. n {
			imports[i].free()
		}
		imports.free()
		skipped.free()
	}

	active_indices.sort_with_compare(fn [weights] (a &int, b &int) int {
		wa := weights[*a]
		wb := weights[*b]
		if wa > wb {
			return -1
		}
		if wa < wb {
			return 1
		}
		return if *a < *b { -1 } else { 1 }
	})

	mut weight_rank := []int{len: n}
	for r, idx in active_indices {
		weight_rank[idx] = r
	}

	mut q := &FileQueue{
		weights:      weights
		importers:    importers
		open_imports: open_imports
		taken:        taken
		in_order:     in_order
		by_weight:    active_indices
		weight_rank:  weight_rank
		ready_heap:   []int{cap: active_remaining + 1}
		remaining:    active_remaining
		left_weight:  left
		threads:      u64(if worker_count > 0 { worker_count } else { 1 })
	}
	for idx in active_indices {
		if q.open_imports[idx] == 0 {
			q.ready_heap << idx
		}
	}
	return q
}

pub fn (mut q FileQueue) next() ?int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	if q.remaining <= 0 {
		return none
	}
	mut chosen := -1
	for {
		cand := q.ready_pop()
		if cand < 0 {
			break
		}
		if !q.taken[cand] {
			chosen = cand
			break
		}
	}
	if chosen < 0 {
		for q.order_cursor < q.in_order.len && q.taken[q.in_order[q.order_cursor]] {
			q.order_cursor++
		}
		if q.order_cursor < q.in_order.len {
			chosen = q.in_order[q.order_cursor]
		}
	}
	if chosen < 0 {
		return none
	}
	q.taken[chosen] = true
	q.open_imports[chosen] = -1
	q.remaining--
	if q.left_weight >= q.weights[chosen] {
		q.left_weight -= q.weights[chosen]
	} else {
		q.left_weight = 0
	}
	return chosen
}

@[inline]
fn (mut q FileQueue) pop_one_locked() int {
	if q.remaining <= 0 {
		return -1
	}
	mut chosen := -1
	for {
		cand := q.ready_pop()
		if cand < 0 {
			break
		}
		if !q.taken[cand] {
			chosen = cand
			break
		}
	}
	if chosen < 0 {
		for q.order_cursor < q.in_order.len && q.taken[q.in_order[q.order_cursor]] {
			q.order_cursor++
		}
		if q.order_cursor < q.in_order.len {
			chosen = q.in_order[q.order_cursor]
		}
	}
	if chosen < 0 {
		return -1
	}
	q.taken[chosen] = true
	q.open_imports[chosen] = -1
	q.remaining--
	if q.left_weight >= q.weights[chosen] {
		q.left_weight -= q.weights[chosen]
	} else {
		q.left_weight = 0
	}
	return chosen
}

pub fn (mut q FileQueue) next_batch(mut out [4]int) int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	first := q.pop_one_locked()
	if first < 0 {
		return 0
	}
	out[0] = first
	mut cnt := 1
	mut wsum := q.weights[first]
	if wsum < 800 && q.ready_heap.len > int(q.threads) {
		for cnt < 4 && q.ready_heap.len > int(q.threads) {
			top := q.ready_heap[0]
			if q.taken[top] {
				q.ready_pop()
				continue
			}
			tw := q.weights[top]
			if tw >= 800 || wsum + tw > 2400 {
				break
			}
			cand := q.ready_pop()
			if cand < 0 {
				break
			}
			q.taken[cand] = true
			q.open_imports[cand] = -1
			q.remaining--
			if q.left_weight >= tw {
				q.left_weight -= tw
			} else {
				q.left_weight = 0
			}
			out[cnt] = cand
			cnt++
			wsum += tw
		}
	}
	return cnt
}

pub fn (mut q FileQueue) done(file_idx int) {
	if file_idx < 0 || file_idx >= q.importers.len || q.importers[file_idx].len == 0 {
		return
	}
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	for imp_idx in q.importers[file_idx] {
		if !q.taken[imp_idx] && q.open_imports[imp_idx] > 0 {
			q.open_imports[imp_idx]--
			if q.open_imports[imp_idx] == 0 {
				q.ready_push(imp_idx)
			}
		}
	}
}

pub fn (mut q FileQueue) done_batch(fidxs &int, count int) {
	mut need_lock := false
	for i in 0 .. count {
		fidx := unsafe { fidxs[i] }
		if fidx >= 0 && fidx < q.importers.len && q.importers[fidx].len > 0 {
			need_lock = true
			break
		}
	}
	if !need_lock {
		return
	}
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	for i in 0 .. count {
		fidx := unsafe { fidxs[i] }
		if fidx < 0 || fidx >= q.importers.len {
			continue
		}
		for imp_idx in q.importers[fidx] {
			if !q.taken[imp_idx] && q.open_imports[imp_idx] > 0 {
				q.open_imports[imp_idx]--
				if q.open_imports[imp_idx] == 0 {
					q.ready_push(imp_idx)
				}
			}
		}
	}
}

// ============================================================================
// FilePartTracker: Large-file helper splitting for --fast tail latency
// ============================================================================

pub struct ActivePartJob {
pub mut:
	mu        sync.Mutex
	file_idx  int = -1
	start_pos i32
	end_pos   i32
	helped    bool
}

@[nocopy]
pub struct FilePartTracker {
pub mut:
	slots []&ActivePartJob
}

pub fn new_file_part_tracker(worker_count int) &FilePartTracker {
	mut slots := []&ActivePartJob{cap: worker_count}
	for _ in 0 .. worker_count {
		slots << &ActivePartJob{}
	}
	return &FilePartTracker{
		slots: slots
	}
}

pub fn (mut t FilePartTracker) begin_file(worker_id int, file_idx int, text_len i32) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	s.file_idx = file_idx
	s.start_pos = 0
	s.end_pos = text_len
	s.helped = false
	s.mu.unlock()
}

pub fn (mut t FilePartTracker) end_file(worker_id int) i32 {
	if worker_id < 0 || worker_id >= t.slots.len {
		return -1
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	s.file_idx = -1
	end_p := s.end_pos
	s.mu.unlock()
	return end_p
}

pub struct StolenPart {
pub:
	file_idx  int
	start_pos i32
	end_pos   i32
}

pub fn (mut t FilePartTracker) steal_part(min_bytes i32) ?StolenPart {
	for mut s in t.slots {
		s.mu.lock()
		if s.file_idx >= 0 && !s.helped && (s.end_pos - s.start_pos) >= min_bytes {
			mid := s.start_pos + (s.end_pos - s.start_pos) / 2
			orig_end := s.end_pos
			fidx := s.file_idx
			s.helped = true
			s.mu.unlock()
			return StolenPart{
				file_idx:  fidx
				start_pos: mid
				end_pos:   orig_end
			}
		}
		s.mu.unlock()
	}
	return none
}

// ============================================================================
// FastCheck Runner (--fast mode)
// ============================================================================

struct FastFileOutcome {
mut:
	diags         []diag.Diagnostic
	needs_recheck bool
}

struct FastWorkerShared {
mut:
	env          &ProgramEnv
	store        &TypeStore
	rels         [5]RelationCache
	sym_cache    &SharedSymbolCache
	queue        &FileQueue
	tracker      &FilePartTracker
	cancel       &mem.CancelToken
	outcomes     []FastFileOutcome
	parts_helped u64
}

pub fn run_fast_check(env &ProgramEnv, worker_count int, cancel &mem.CancelToken) CheckResult {
	t0 := time.ticks()
	n := env.files.len
	if n == 0 {
		return CheckResult{
			diagnostics: env.merge_diagnostics.clone()
		}
	}

	eff_workers := if worker_count < 1 { 1 } else { worker_count }
	size_hint := env.symbols.len
	mut store := new_type_store_sized(true, env.atoms, size_hint)
	rel0_cap := if size_hint > 0 && size_hint <= 180_000 {
		16384
	} else if size_hint > 0 && size_hint <= 600_000 {
		65536
	} else {
		262144
	}
	rel_other_cap := if size_hint > 0 && size_hint <= 180_000 {
		2048
	} else if size_hint > 0 && size_hint <= 600_000 {
		4096
	} else {
		16384
	}
	mut rels := [5]RelationCache{}
	rels[0] = new_relation_cache_sized(true, rel0_cap)
	for i in 1 .. 5 {
		rels[i] = new_relation_cache_sized(true, rel_other_cap)
	}
	mut sym_cache := new_shared_symbol_cache(env.symbols.len)
	queue := new_file_queue(env, eff_workers)
	tracker := new_file_part_tracker(eff_workers)

	mut shared_state := &FastWorkerShared{
		env:       unsafe { env }
		store:     store
		rels:      rels
		sym_cache: sym_cache
		queue:     queue
		tracker:   tracker
		cancel:    unsafe { cancel }
		outcomes:  []FastFileOutcome{len: n}
	}

	if eff_workers == 1 {
		fast_worker_loop(0, mut shared_state)
	} else {
		mut threads := []thread{cap: eff_workers - 1}
		for w in 1 .. eff_workers {
			threads << spawn fast_worker_loop(w, mut shared_state)
		}
		fast_worker_loop(0, mut shared_state)
		for th in threads {
			th.wait()
		}
	}

	// Re-check any files flagged by SharedRules in clean isolated order so diagnostics
	// are byte-identical to --singleThreaded and default 4c.
	mut rechecked := u64(0)
	mut recheck_indices := []int{}
	for i in 0 .. n {
		if shared_state.outcomes[i].needs_recheck {
			recheck_indices << i
		}
	}
	parts_helped_val := stdatomic.load_u64(&shared_state.parts_helped)
	recheck_count := u64(recheck_indices.len)
	elapsed_shared := u64(time.ticks() - t0)
	store.reclaim_retired()
	sym_cache.reclaim_retired()
	mut stats := collect_checker_stats(env, store, rels, elapsed_shared, u64(n), recheck_count,
		parts_helped_val)
	for i in 0 .. 5 {
		rels[i].free()
	}
	store.free()
	sym_cache.free()

	if recheck_indices.len > 0 && (isnil(cancel) || !cancel.is_cancelled()) {
		mut iso_rels := [5]RelationCache{}
		mut iso := new_checker(env, unsafe { nil }, iso_rels, unsafe { nil }, .single_threaded,
			true, 0, cancel)
		for fidx in recheck_indices {
			if !isnil(cancel) && cancel.is_cancelled() {
				break
			}
			shared_state.outcomes[fidx].diags = iso.check_source_file(fidx)
			rechecked++
		}
		iso.store.free()
		iso.free()
	}

	mut all_diags := env.merge_diagnostics.clone()
	for i in 0 .. n {
		for d in shared_state.outcomes[i].diags {
			all_diags << d
		}
	}
	unsafe {
		recheck_indices.free()
	}
	sort_diagnostics_deterministically(mut all_diags, env)
	all_diags = deduplicate_sorted_diagnostics(all_diags)

	stats.check_time_ns = u64(time.ticks() - t0)
	stats.rechecked_alone_files = rechecked

	return CheckResult{
		diagnostics: all_diags
		stats:       stats
		cancelled:   !isnil(cancel) && cancel.is_cancelled()
	}
}

fn fast_worker_loop(worker_id int, mut s FastWorkerShared) {
	mut c := new_checker(s.env, s.store, s.rels, s.sym_cache, .fast, false, worker_id,
		s.cancel)
	defer {
		c.free()
	}
	mut batch := [4]int{}
	for {
		if !isnil(s.cancel) && s.cancel.is_cancelled() {
			break
		}
		n_batch := s.queue.next_batch(mut batch)
		if n_batch > 0 {
			mut done_cnt := 0
			for bi in 0 .. n_batch {
				if !isnil(s.cancel) && s.cancel.is_cancelled() {
					break
				}
				fidx := batch[bi]
				sf := s.env.files[fidx]
				track_part := sf.text.len >= 131072 && !c.should_skip_file_diagnostics(sf)
				if track_part {
					s.tracker.begin_file(worker_id, fidx, i32(sf.text.len))
				}
				diags := c.check_source_file(fidx)
				if track_part {
					s.tracker.end_file(worker_id)
				}
				s.outcomes[fidx] = FastFileOutcome{
					diags:         diags
					needs_recheck: c.rules.needs_recheck
				}
				done_cnt++
			}
			if done_cnt > 0 {
				s.queue.done_batch(&batch[0], done_cnt)
			}
			c.prune_caches(false)
		} else if part := s.tracker.steal_part(131072) {
			stdatomic.add_u64(&s.parts_helped, 1)
			c.check_source_file_range(part.file_idx, part.start_pos, part.end_pos)
		} else {
			break
		}
	}
}

fn (mut c Checker) prune_caches(single_threaded bool) {
	mul := if single_threaded { 2 } else { 1 }
	if single_threaded && c.node_types.len > 32768 {
		c.node_types.clear()
	}
	if c.fast_node_types.count() > 4096 * mul {
		c.fast_node_types.clear()
		c.fast_node_types.shrink_to_fit()
	}
	if c.symbol_links.count() > 8192 * mul {
		c.symbol_links.clear()
		c.symbol_links.shrink_to_fit()
	}
	if c.instantiation_cache.count() > 32768 * mul {
		c.instantiation_cache.clear()
		c.instantiation_cache.shrink_to_fit()
	}
	if c.sig_inst_cache.count() > 16384 * mul {
		c.sig_inst_cache.clear()
		c.sig_inst_cache.shrink_to_fit()
	}
	if c.flow_ref_cache.count() > 4096 * mul {
		c.flow_ref_cache.clear()
		c.flow_ref_cache.shrink_to_fit()
	}
	if c.flow_assign_cache.count() > 4096 * mul {
		c.flow_assign_cache.clear()
		c.flow_assign_cache.shrink_to_fit()
	}
	if c.resolved_call_sigs.count() > 4096 * mul {
		c.resolved_call_sigs.clear()
		c.resolved_call_sigs.shrink_to_fit()
	}
	if c.node_checks.count() > 4096 * mul {
		c.node_checks.clear()
		c.node_checks.shrink_to_fit()
	}
	if c.base_rel_miss_cache.count() > 4096 * mul {
		c.base_rel_miss_cache.clear()
		c.base_rel_miss_cache.shrink_to_fit()
	}
	if c.sig_rel_cache.count() > 4096 * mul {
		c.sig_rel_cache.clear()
		c.sig_rel_cache.shrink_to_fit()
	}
	if c.object_prop_cache.count() > 4096 * mul {
		c.object_prop_cache.clear()
		c.object_prop_cache.shrink_to_fit()
	}
	if c.expanded_alias_cache.count() > 4096 * mul {
		c.expanded_alias_cache.clear()
		c.expanded_alias_cache.shrink_to_fit()
	}
	if c.evaluated_mapped_types.count() > 4096 * mul {
		c.evaluated_mapped_types.clear()
		c.evaluated_mapped_types.shrink_to_fit()
	}
	if c.base_constraint_cache.count() > 4096 * mul {
		c.base_constraint_cache.clear()
		c.base_constraint_cache.shrink_to_fit()
	}
	if c.object_has_tp_cache.count() > 4096 * mul {
		c.object_has_tp_cache.clear()
		c.object_has_tp_cache.shrink_to_fit()
	}
	if c.object_free_tp_cache.count() > 4096 * mul {
		c.object_free_tp_cache.clear()
		c.object_free_tp_cache.shrink_to_fit()
	}
	if c.alias_targets.count() > 2048 * mul {
		c.alias_targets.clear()
		c.alias_targets.shrink_to_fit()
	}
	if c.this_types.count() > 2048 * mul {
		c.this_types.clear()
		c.this_types.shrink_to_fit()
	}
	if c.type_variances.count() > 2048 * mul {
		c.type_variances.clear()
		c.type_variances.shrink_to_fit()
	}
	if c.heritage_expr_types.count() > 2048 * mul {
		c.heritage_expr_types.clear()
		c.heritage_expr_types.shrink_to_fit()
	}
	if c.heritage_clause_types.count() > 2048 * mul {
		c.heritage_clause_types.clear()
		c.heritage_clause_types.shrink_to_fit()
	}
	if c.index_type_l1.count() > 2048 * mul {
		c.index_type_l1.clear()
		c.index_type_l1.shrink_to_fit()
	}
	if c.indexed_access_l1.count() > 2048 * mul {
		c.indexed_access_l1.clear()
		c.indexed_access_l1.shrink_to_fit()
	}
	if c.optional_types.count() > 2048 * mul {
		c.optional_types.clear()
		c.optional_types.shrink_to_fit()
	}
	if c.outer_tp_cache.count() > 4096 * mul {
		c.outer_tp_cache.clear()
		c.outer_tp_cache.shrink_to_fit()
	}
	if c.has_tp_cache.count() > 4096 * mul {
		c.has_tp_cache.clear()
		c.has_tp_cache.shrink_to_fit()
	}
	if c.retried_incomplete_members.count() > 2048 * mul {
		c.retried_incomplete_members.clear()
		c.retried_incomplete_members.shrink_to_fit()
	}
	if c.no_empty_single_base.count() > 2048 * mul {
		c.no_empty_single_base.clear()
		c.no_empty_single_base.shrink_to_fit()
	}
	if c.jsx_ns_cache.count() > 1024 * mul {
		c.jsx_ns_cache.clear()
		c.jsx_ns_cache.shrink_to_fit()
	}
	if c.jsx_merged_props.count() > 1024 * mul {
		c.jsx_merged_props.clear()
		c.jsx_merged_props.shrink_to_fit()
	}
	if c.jsx_intrinsic_cache.count() > 1024 * mul {
		c.jsx_intrinsic_cache.clear()
		c.jsx_intrinsic_cache.shrink_to_fit()
	}
	if c.jsx_comp_props_cache.count() > 1024 * mul {
		c.jsx_comp_props_cache.clear()
		c.jsx_comp_props_cache.shrink_to_fit()
	}
	if c.jsx_attr_prop_cache.count() > 1024 * mul {
		c.jsx_attr_prop_cache.clear()
		c.jsx_attr_prop_cache.shrink_to_fit()
	}
	if c.jsx_member_types.count() > 1024 * mul {
		c.jsx_member_types.clear()
		c.jsx_member_types.shrink_to_fit()
	}
	if c.cyclic_return_hit.count() > 1024 * mul {
		c.cyclic_return_hit.clear()
		c.cyclic_return_hit.shrink_to_fit()
	}
	if c.cyclic_fn_expr_hit.count() > 1024 * mul {
		c.cyclic_fn_expr_hit.clear()
		c.cyclic_fn_expr_hit.shrink_to_fit()
	}
	if c.flow_state_entries.len > 2048 * mul {
		c.flow_state_map.clear()
		c.flow_state_map.shrink_to_fit()
		c.flow_state_entries.clear()
	}
	if c.lazy_props.len > 2048 * mul {
		c.lazy_prop_map.clear()
		c.lazy_prop_map.shrink_to_fit()
		c.lazy_props.clear()
	}
	if c.tag_memo_entries.len > 2048 * mul {
		c.tag_memo_map.clear()
		c.tag_memo_map.shrink_to_fit()
		c.tag_memo_entries.clear()
	}
}
