module checker

import ast
import diag
import mem
import os
import sync
import sync.stdatomic
import time

fn C.pthread_cond_broadcast(voidptr) i32

// ============================================================================
// FactsInWork: 16-shard non-blocking/micro-timed dedup for heavy exports
// ============================================================================

const facts_places = 4096
const facts_words = 2048
const facts_shards = 16
const facts_max_workers = 64
const facts_fact_mask = (u64(1) << 40) - 1
const facts_thread_mask = ((u64(1) << 16) - 1) << 40
const facts_waited_bit = u64(1) << 63
const facts_wait_step_ns = i64(2_000_000)
const facts_longest_wait_ms = i64(50)

struct FactShard {
mut:
	mu   C.pthread_mutex_t
	cond C.pthread_cond_t
}

@[nocopy]
pub struct FactsInWork {
mut:
	places      &u64       = unsafe { nil }
	priv        &u64       = unsafe { nil }
	shards      &FactShard = unsafe { nil }
	worker_wait [64]u64
}

@[inline]
fn atomic_swap_u64(ptr &u64, val u64) u64 {
	mut cur := stdatomic.load_u64(ptr)
	for !stdatomic.compare_and_swap_u64(ptr, cur, val) {
		cur = stdatomic.load_u64(ptr)
	}
	return cur
}

@[inline]
fn atomic_fetch_or_u64(ptr &u64, bits u64) u64 {
	mut cur := stdatomic.load_u64(ptr)
	for {
		if (cur & bits) == bits {
			return cur
		}
		if stdatomic.compare_and_swap_u64(ptr, cur, cur | bits) {
			return cur
		}
		cur = stdatomic.load_u64(ptr)
	}
	return cur
}

pub fn new_facts_in_work() &FactsInWork {
	mut places := mem.alloc_noscan_array[u64](facts_places)
	mut priv := mem.alloc_noscan_array[u64](facts_words)
	mut shards := mem.alloc_noscan_array[FactShard](facts_shards)
	unsafe {
		C.memset(places, 0, u64(facts_places) * sizeof(u64))
		C.memset(priv, 0, u64(facts_words) * sizeof(u64))
		C.memset(shards, 0, u64(facts_shards) * sizeof(FactShard))
		for i in 0 .. facts_shards {
			C.pthread_mutex_init(&shards[i].mu, nil)
			C.pthread_cond_init(&shards[i].cond, nil)
		}
	}
	return &FactsInWork{
		places: places
		priv:   priv
		shards: shards
	}
}

pub fn (mut f FactsInWork) free() {
	if !isnil(f.shards) {
		unsafe {
			for i in 0 .. facts_shards {
				C.pthread_cond_destroy(&f.shards[i].cond)
				C.pthread_mutex_destroy(&f.shards[i].mu)
			}
			mem.free_noscan(f.shards)
			f.shards = nil
		}
	}
	if !isnil(f.places) {
		unsafe {
			mem.free_noscan(f.places)
			f.places = nil
		}
	}
	if !isnil(f.priv) {
		unsafe {
			mem.free_noscan(f.priv)
			f.priv = nil
		}
	}
}

@[inline]
fn fact_slot_idx(fact u64) u64 {
	return ((fact * u64(0x9e3779b97f4a7c15)) >> 40) & u64(facts_places - 1)
}

@[inline]
fn (f &FactsInWork) place_ptr_slot(slot_idx u64) &u64 {
	return unsafe { f.places + slot_idx }
}

@[inline]
fn (f &FactsInWork) is_private(fact u64) bool {
	h := (fact * u64(0x9e3779b97f4a7c15)) >> 40
	widx := (h >> 6) & u64(facts_words - 1)
	bit := u64(1) << (h & 63)
	return (stdatomic.load_u64(unsafe { f.priv + widx }) & bit) != 0
}

@[direct_array_access]
fn (f &FactsInWork) is_circle(fact u64, me u64) bool {
	mut cur_fact := fact
	for _ in 0 .. facts_max_workers {
		now := stdatomic.load_u64(f.place_ptr_slot(fact_slot_idx(cur_fact)))
		if (now & facts_fact_mask) != cur_fact {
			return false
		}
		holder := now & facts_thread_mask
		if holder == me {
			return true
		}
		hw := int(holder >> 40) - 1
		if hw < 0 || hw >= facts_max_workers {
			return false
		}
		next_fact := stdatomic.load_u64(unsafe { &f.worker_wait[0] + hw })
		if next_fact == 0 {
			return false
		}
		cur_fact = next_fact
	}
	return true
}

@[noinline]
fn (mut f FactsInWork) wait(fact u64, me u64, slot_idx u64, cancel &mem.CancelToken) bool {
	w := int(me >> 40) - 1
	if w < 0 || w >= facts_max_workers {
		return false
	}
	place_ptr := f.place_ptr_slot(slot_idx)
	for _ in 0 .. 32 {
		now := stdatomic.load_u64(place_ptr)
		if (now & facts_fact_mask) != fact {
			return !f.is_private(fact)
				&& stdatomic.compare_and_swap_u64(place_ptr, 0, fact | me)
		}
		if !isnil(cancel) && cancel.is_cancelled() {
			return false
		}
	}
	shard := unsafe { &f.shards[slot_idx & u64(facts_shards - 1)] }
	ww_ptr := unsafe { &f.worker_wait[0] + w }
	start_ms := time.ticks()
	C.pthread_mutex_lock(&shard.mu)
	stdatomic.store_u64(ww_ptr, fact)
	for {
		now := stdatomic.load_u64(place_ptr)
		if (now & facts_fact_mask) != fact || (!isnil(cancel) && cancel.is_cancelled())
			|| (time.ticks() - start_ms) >= facts_longest_wait_ms || f.is_circle(fact, me) {
			break
		}
		if !stdatomic.compare_and_swap_u64(place_ptr, now, now | facts_waited_bit) {
			continue
		}
		mut ts := C.timespec{}
		C.clock_gettime(C.CLOCK_REALTIME, &ts)
		add_ns := ts.tv_nsec + facts_wait_step_ns
		if add_ns >= 1_000_000_000 {
			ts.tv_sec += add_ns / 1_000_000_000
			ts.tv_nsec = add_ns % 1_000_000_000
		} else {
			ts.tv_nsec = add_ns
		}
		C.pthread_cond_timedwait(&shard.cond, &shard.mu, &ts)
	}
	stdatomic.store_u64(ww_ptr, 0)
	C.pthread_mutex_unlock(&shard.mu)
	return !f.is_private(fact) && stdatomic.compare_and_swap_u64(place_ptr, 0, fact | me)
}

pub fn (mut f FactsInWork) begin(fact u64, me u64, cancel &mem.CancelToken) bool {
	if me == 0 || fact == 0 || (fact & ~facts_fact_mask) != 0 || f.is_private(fact) {
		return false
	}
	slot_idx := fact_slot_idx(fact)
	place_ptr := f.place_ptr_slot(slot_idx)
	if stdatomic.compare_and_swap_u64(place_ptr, 0, fact | me) {
		return true
	}
	now := stdatomic.load_u64(place_ptr)
	if (now & facts_fact_mask) == fact && (now & facts_thread_mask) != me {
		return f.wait(fact, me, slot_idx, cancel)
	}
	return false
}

@[noinline]
fn (mut f FactsInWork) tell_shard(shard_idx u64) {
	shard := unsafe { &f.shards[shard_idx & u64(facts_shards - 1)] }
	C.pthread_mutex_lock(&shard.mu)
	C.pthread_cond_broadcast(&shard.cond)
	C.pthread_mutex_unlock(&shard.mu)
}

pub fn (mut f FactsInWork) end(fact u64, is_private bool) {
	if is_private {
		h := (fact * u64(0x9e3779b97f4a7c15)) >> 40
		widx := (h >> 6) & u64(facts_words - 1)
		bit := u64(1) << (h & 63)
		atomic_fetch_or_u64(unsafe { f.priv + widx }, bit)
	}
	slot_idx := fact_slot_idx(fact)
	prev := atomic_swap_u64(f.place_ptr_slot(slot_idx), 0)
	if (prev & facts_waited_bit) != 0 {
		f.tell_shard(slot_idx)
	}
}

pub fn (mut f FactsInWork) leave(me u64) {
	if me == 0 || isnil(f.places) {
		return
	}
	mut woke_mask := u32(0)
	for i in 0 .. facts_places {
		ptr := unsafe { f.places + i }
		now := stdatomic.load_u64(ptr)
		if (now & facts_thread_mask) == me {
			prev := atomic_swap_u64(ptr, 0)
			if (prev & facts_waited_bit) != 0 {
				woke_mask |= u32(1) << u32(i & (facts_shards - 1))
			}
		}
	}
	if woke_mask != 0 {
		for s in 0 .. facts_shards {
			if (woke_mask & (u32(1) << u32(s))) != 0 {
				f.tell_shard(u64(s))
			}
		}
	}
}

// ============================================================================
// UnionCallRing: Per-worker direct-mapped memo for 2..4-member get_union_type
// ============================================================================

pub const union_ring_slots = 512
pub const union_ring_mask = 511

pub struct UnionCallSlot {
pub mut:
	t0     mem.TypeId
	t1     mem.TypeId
	t2     mem.TypeId
	t3     mem.TypeId
	len    u32
	result mem.TypeId
}

pub const tp_mask_cache_slots = 16384
pub const tp_mask_cache_mask = u64(16383)

pub struct TpMaskSlot {
pub mut:
	ty   u32
	flag u32
	mask u64
}

pub const sig_tp_mask_cache_slots = 8192
pub const sig_tp_mask_cache_mask = u64(8191)

pub const anon_obj_cache_slots = 4096
pub const anon_obj_cache_mask = u64(4095)

pub const promoted_inst_words = 2048
pub const promoted_inst_mask = u64((2048 * 64) - 1)
pub const promoted_sig_words = 1024
pub const promoted_sig_mask = u64((1024 * 64) - 1)
pub const bf_has_mod_words = 512

pub struct AnonObjSlot {
pub mut:
	hash      u64
	tid       u32
	obj_flags u32
}

pub struct UnionCallRing {
pub mut:
	bf_has_mod_bits       [bf_has_mod_words]u64
	cur_bf_atom_bloom     [8]u64
	cur_bf_atom_bloom_ptr voidptr
	cur_bf_atom_bloom_ok  bool
	cur_bf_bloom_lookups  u32
	slots                 [union_ring_slots]UnionCallSlot
	tp_mask_slots         [tp_mask_cache_slots]TpMaskSlot
	sig_tp_mask_slots     [sig_tp_mask_cache_slots]TpMaskSlot
	anon_obj_slots        [anon_obj_cache_slots]AnonObjSlot
	promoted_inst_bits    [promoted_inst_words]u64
	promoted_sig_bits     [promoted_sig_words]u64
}

// ============================================================================
// ResSymL2Slot: Per-worker 16K direct-mapped L2 symbol resolution cache
// ============================================================================

pub const res_sym_l2_slots = 16384
pub const res_sym_l2_mask = u64(16383)

pub struct ResSymL2Slot {
pub mut:
	key u64
	val u32
	pad u32
}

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

@[direct_array_access; inline]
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

@[direct_array_access; inline]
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
	mut q := new_file_queue_internal(env, worker_count)
	return q
}

@[inline]
fn is_heavy_generic_import(spec string) bool {
	return spec == 'zod' || spec.starts_with('zod/') || spec == 'effect'
		|| spec.starts_with('effect/') || spec.starts_with('@effect/')
		|| spec.starts_with('@trpc/') || spec.starts_with('drizzle-orm')
		|| spec.starts_with('@prisma/') || spec == 'valibot' || spec == 'arktype'
		|| spec.starts_with('@tanstack/') || spec == 'yup'
}

@[direct_array_access; inline]
fn queue_has_int(arr []int, target int) bool {
	if arr.len == 0 {
		return false
	}
	ptr := unsafe { &int(arr.data) }
	for i in 0 .. arr.len {
		if unsafe { ptr[i] == target } {
			return true
		}
	}
	return false
}

struct LibUsers {
mut:
	count u8
	u     [3]int
}

@[direct_array_access]
fn new_file_queue_internal(env &ProgramEnv, worker_count int) &FileQueue {
	n := env.files.len
	mut weights := []u64{len: n}
	mut imports := [][]int{len: n}
	mut importers := [][]int{len: n}
	mut open_imports := []int{len: n}
	mut taken := []bool{len: n}
	mut in_order := []int{len: n}
	mut active_indices := []int{cap: n}
	mut skipped := []bool{len: n}
	mut is_heavy := []bool{len: n}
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
		tlen := if sf.text.len > 0 { sf.text.len } else { int(sf.text_len_cached) }
		mut w := if sf.node_count > 0 { u64(sf.node_count) } else { u64(tlen / 8 + 1) }
		mut has_heavy_imp := false

		for imp_node in sf.imports {
			mod_spec := if sf.kind(imp_node) == .string_literal {
				sf.tree.literal_text(imp_node)
			} else {
				ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if mod_spec != '' {
				if !sf.is_declaration_file && !has_heavy_imp && is_heavy_generic_import(mod_spec) {
					has_heavy_imp = true
				}
				target_fid := env.resolve_import_node(sf.file_id, imp_node, mod_spec)
				t_idx := env.file_index(target_fid)
				if t_idx >= 0 && t_idx != i && !skipped[t_idx] && !queue_has_int(imports[i], t_idx) {
					imports[i] << t_idx
					importers[t_idx] << i
				}
			}
		}
		if !sf.is_declaration_file {
			if has_heavy_imp {
				is_heavy[i] = true
				w += u64(16000)
			} else if sf.file_name.ends_with('.test.ts') || sf.file_name.ends_with('.test.tsx')
				|| sf.file_name.ends_with('.spec.ts') || sf.file_name.ends_with('.spec.tsx') {
				w += u64(1200)
			}
		}
		weights[i] = w
		left += w
		open_imports[i] = imports[i].len
	}
	for i in 0 .. n {
		if is_heavy[i] {
			for imp_idx in importers[i] {
				if !is_heavy[imp_idx] && !skipped[imp_idx] && !env.files[imp_idx].is_declaration_file {
					is_heavy[imp_idx] = true
					weights[imp_idx] += u64(4000)
					left += u64(4000)
				}
			}
		}
	}
	if active_remaining > 1 && active_remaining <= 800 && n > 0 {
		mut lib_users := []LibUsers{len: n}
		mut seen_stamp := []int{len: n}
		mut open := []int{cap: 64}
		for u_idx in active_indices {
			if env.files[u_idx].is_declaration_file {
				continue
			}
			stamp := u_idx + 1
			open.clear()
			open << u_idx
			for open.len > 0 {
				at := open.pop()
				at_sf := env.files[at]
				for imp_node in at_sf.imports {
					mod_spec := if at_sf.kind(imp_node) == .string_literal {
						at_sf.tree.literal_text(imp_node)
					} else {
						ms := at_sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
						if ms != mem.nil_node_id { at_sf.tree.literal_text(ms) } else { '' }
					}
					if mod_spec == '' {
						continue
					}
					target_fid := env.resolve_import_node(at_sf.file_id, imp_node, mod_spec)
					t_idx := env.file_index(target_fid)
					if t_idx < 0 || t_idx == at || !skipped[t_idx] || seen_stamp[t_idx] == stamp {
						continue
					}
					lsf := env.files[t_idx]
					if is_default_lib_source_file(lsf) {
						continue
					}
					seen_stamp[t_idx] = stamp
					if lib_users[t_idx].count < 4 {
						if lib_users[t_idx].count < 3 {
							lib_users[t_idx].u[lib_users[t_idx].count] = u_idx
						}
						lib_users[t_idx].count++
						open << t_idx
					}
				}
			}
		}
		for lib_idx in 0 .. n {
			cnt := int(lib_users[lib_idx].count)
			if cnt > 0 && cnt <= 3 {
				lsf := env.files[lib_idx]
				ltlen := if lsf.text.len > 0 { lsf.text.len } else { int(lsf.text_len_cached) }
				lnodes := if lsf.node_count > 0 { u64(lsf.node_count) } else { u64(ltlen / 8 + 1) }
				bonus := lnodes / 3
				if bonus > 0 {
					for k in 0 .. cnt {
						uid := lib_users[lib_idx].u[k]
						weights[uid] += bonus
						left += bonus
					}
				}
			}
		}
		unsafe {
			open.free()
			seen_stamp.free()
			lib_users.free()
		}
	}
	unsafe {
		for i in 0 .. n {
			imports[i].free()
		}
		imports.free()
		skipped.free()
		is_heavy.free()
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
			q.ready_push(idx)
		}
	}
	return q
}

pub fn (mut q FileQueue) next() ?int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	chosen := q.pop_one_locked()
	if chosen < 0 {
		return none
	}
	return chosen
}

@[direct_array_access; inline]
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

@[direct_array_access]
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
	if wsum < 200 && q.remaining > int(q.threads) * 4 && q.ready_heap.len > int(q.threads) {
		for cnt < 4 && q.ready_heap.len > int(q.threads) {
			top := q.ready_heap[0]
			if q.taken[top] {
				q.ready_pop()
				continue
			}
			tw := q.weights[top]
			if tw >= 200 || wsum + tw > 600 {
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

@[direct_array_access]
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
	mu                    sync.Mutex
	has_work              u64
	file_idx              int = -1
	start_pos             i32
	end_pos               i32
	helped                bool
	stmts                 []mem.NodeId
	total_stmts           int
	next_stmt             u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenStmtJob {
pub mut:
	slot     &ActivePartJob = unsafe { nil }
	file_idx int            = -1
	stmts    []mem.NodeId
}

struct ActiveClassJob {
mut:
	mu                    sync.Mutex
	has_work              u64
	file_idx              int = -1
	class_node            mem.NodeId
	base_type             mem.TypeId
	instance_ty           mem.TypeId
	is_abstract           bool
	members               []mem.NodeId
	total_members         int
	next_member           u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helped                bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenClassJob {
pub mut:
	slot        &ActiveClassJob = unsafe { nil }
	file_idx    int             = -1
	class_node  mem.NodeId
	base_type   mem.TypeId
	instance_ty mem.TypeId
	is_abstract bool
	members     []mem.NodeId
}

struct ActiveBlockJob {
mut:
	mu                    sync.Mutex
	has_work              u64
	file_idx              int = -1
	ctx_fn_node           mem.NodeId
	ctx_fn_ty             mem.TypeId
	stmts                 []mem.NodeId
	total_stmts           int
	next_stmt             u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helped                bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenBlockJob {
pub mut:
	slot        &ActiveBlockJob = unsafe { nil }
	file_idx    int             = -1
	ctx_fn_node mem.NodeId
	ctx_fn_ty   mem.TypeId
	stmts       []mem.NodeId
}

pub struct DeferredCheckItem {
pub:
	node     mem.NodeId
	body     mem.NodeId
	ret_node mem.NodeId
	ctx_ty   mem.TypeId
	kind     u8
}

struct ActiveDeferredJob {
mut:
	mu                    sync.Mutex
	has_work              u64
	file_idx              int = -1
	items                 []DeferredCheckItem
	total_items           int
	next_idx              u64
	active_helpers        int
	active_helpers_atomic u64
	closing               bool
	helped                bool
	helper_diags          []diag.Diagnostic
	helper_recheck        bool
}

pub struct StolenDeferredJob {
pub mut:
	slot     &ActiveDeferredJob = unsafe { nil }
	file_idx int                = -1
	items    []DeferredCheckItem
}

@[nocopy]
pub struct FilePartTracker {
pub mut:
	slots                []&ActivePartJob
	active_stmt_jobs     u64
	sub_slots            []&ActiveClassJob
	active_class_jobs    u64
	block_slots          []&ActiveBlockJob
	active_block_jobs    u64
	deferred_slots       []&ActiveDeferredJob
	active_deferred_jobs u64
	in_flight            &u64 = unsafe { nil }
}

pub fn new_file_part_tracker(worker_count int) &FilePartTracker {
	mut slots := []&ActivePartJob{cap: worker_count}
	mut sub_slots := []&ActiveClassJob{cap: worker_count}
	mut block_slots := []&ActiveBlockJob{cap: worker_count}
	mut deferred_slots := []&ActiveDeferredJob{cap: worker_count}
	for _ in 0 .. worker_count {
		slots << &ActivePartJob{}
		sub_slots << &ActiveClassJob{}
		block_slots << &ActiveBlockJob{}
		deferred_slots << &ActiveDeferredJob{}
	}
	return &FilePartTracker{
		slots:          slots
		sub_slots:      sub_slots
		block_slots:    block_slots
		deferred_slots: deferred_slots
	}
}

pub fn (mut t FilePartTracker) free_extra_part_slots() {
	for s in t.sub_slots {
		$if !gcboehm ? {
			unsafe {
				s.helper_diags.free()
				free(s)
			}
		}
	}
	for s in t.block_slots {
		$if !gcboehm ? {
			unsafe {
				s.helper_diags.free()
				free(s)
			}
		}
	}
	for s in t.deferred_slots {
		$if !gcboehm ? {
			unsafe {
				s.helper_diags.free()
				free(s)
			}
		}
	}
	unsafe {
		t.sub_slots.free()
		t.block_slots.free()
		t.deferred_slots.free()
	}
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_class_members(worker_id int, file_idx int, class_node mem.NodeId, base_type mem.TypeId, instance_ty mem.TypeId, is_abstract bool, members []mem.NodeId) ?&ActiveClassJob {
	if worker_id < 0 || worker_id >= t.sub_slots.len {
		return none
	}
	mut s := t.sub_slots[worker_id]
	if stdatomic.load_u64(&s.has_work) != 0 {
		return none
	}
	s.mu.lock()
	if s.file_idx >= 0 {
		s.mu.unlock()
		return none
	}
	s.file_idx = file_idx
	s.class_node = class_node
	s.base_type = base_type
	s.instance_ty = instance_ty
	s.is_abstract = is_abstract
	s.members = members
	s.total_members = members.len
	stdatomic.store_u64(&s.next_member, 0)
	s.active_helpers = 0
	stdatomic.store_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	stdatomic.store_u64(&s.has_work, u64(members.len))
	stdatomic.add_u64(&t.active_class_jobs, 1)
	s.mu.unlock()
	return s
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_class_members(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.sub_slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.sub_slots[worker_id]
	stdatomic.sub_u64(&t.active_class_jobs, 1)
	stdatomic.store_u64(&s.has_work, 0)
	if stdatomic.load_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.members = []mem.NodeId{}
			s.total_members = 0
			s.helper_recheck = false
			s.mu.unlock()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	mut wait_us := i64(1)
	for stdatomic.load_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0 {
		s.mu.unlock()
		mut prof_pk_t0 := u64(0)
		$if kestrel_prof ? {
			prof_pk_t0 = prof_now_ns()
		}
		time.sleep(wait_us * time.microsecond)
		$if kestrel_prof ? {
			if mut pw := prof_worker(worker_id) {
				pw.park_sleep_calls++
				pw.park_wait_ns += prof_now_ns() - prof_pk_t0
			}
		}
		_ = prof_pk_t0
		if wait_us < 10 {
			wait_us *= 2
		}
		s.mu.lock()
	}
	s.file_idx = -1
	out := s.helper_diags.clone()
	s.helper_diags.clear()
	recheck := s.helper_recheck
	s.helper_recheck = false
	s.mu.unlock()
	return out, recheck
}

@[direct_array_access]
pub fn (mut t FilePartTracker) try_steal_class_members() ?StolenClassJob {
	if stdatomic.load_u64(&t.active_class_jobs) == 0 {
		return none
	}
	for i in 0 .. t.sub_slots.len {
		mut s := t.sub_slots[i]
		hw := stdatomic.load_u64(&s.has_work)
		if hw == 0 || stdatomic.load_u64(&s.next_member) >= hw {
			continue
		}
		s.mu.lock()
		if s.file_idx < 0 || s.closing || int(stdatomic.load_u64(&s.next_member)) >= s.total_members {
			s.mu.unlock()
			continue
		}
		s.active_helpers++
		stdatomic.add_u64(&s.active_helpers_atomic, 1)
		s.helped = true
		fidx := s.file_idx
		if !isnil(t.in_flight) && fidx >= 0 {
			stdatomic.add_u64(unsafe { t.in_flight + fidx }, 1)
		}
		cnode := s.class_node
		bty := s.base_type
		ity := s.instance_ty
		is_abs := s.is_abstract
		mems := s.members
		s.mu.unlock()
		return StolenClassJob{
			slot:        s
			file_idx:    fidx
			class_node:  cnode
			base_type:   bty
			instance_ty: ity
			is_abstract: is_abs
			members:     mems
		}
	}
	return none
}

pub fn (mut t FilePartTracker) finish_stolen_class_members(mut slot ActiveClassJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		stdatomic.sub_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	if slot.active_helpers > 0 {
		slot.active_helpers--
	}
	stdatomic.sub_u64(&slot.active_helpers_atomic, 1)
	slot.mu.unlock()
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_block_stmts(worker_id int, file_idx int, ctx_fn_node mem.NodeId, ctx_fn_ty mem.TypeId, stmts []mem.NodeId) ?&ActiveBlockJob {
	if worker_id < 0 || worker_id >= t.block_slots.len {
		return none
	}
	mut s := t.block_slots[worker_id]
	if stdatomic.load_u64(&s.has_work) != 0 {
		return none
	}
	s.mu.lock()
	if s.file_idx >= 0 {
		s.mu.unlock()
		return none
	}
	s.file_idx = file_idx
	s.ctx_fn_node = ctx_fn_node
	s.ctx_fn_ty = ctx_fn_ty
	s.stmts = stmts
	s.total_stmts = stmts.len
	stdatomic.store_u64(&s.next_stmt, 0)
	s.active_helpers = 0
	stdatomic.store_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	stdatomic.store_u64(&s.has_work, u64(stmts.len))
	stdatomic.add_u64(&t.active_block_jobs, 1)
	s.mu.unlock()
	return s
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_block_stmts(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.block_slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.block_slots[worker_id]
	stdatomic.sub_u64(&t.active_block_jobs, 1)
	stdatomic.store_u64(&s.has_work, 0)
	if stdatomic.load_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.stmts = []mem.NodeId{}
			s.total_stmts = 0
			s.helper_recheck = false
			s.mu.unlock()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	mut wait_us := i64(1)
	for stdatomic.load_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0 {
		s.mu.unlock()
		mut prof_pk_t0 := u64(0)
		$if kestrel_prof ? {
			prof_pk_t0 = prof_now_ns()
		}
		time.sleep(wait_us * time.microsecond)
		$if kestrel_prof ? {
			if mut pw := prof_worker(worker_id) {
				pw.park_sleep_calls++
				pw.park_wait_ns += prof_now_ns() - prof_pk_t0
			}
		}
		_ = prof_pk_t0
		if wait_us < 10 {
			wait_us *= 2
		}
		s.mu.lock()
	}
	s.file_idx = -1
	out := s.helper_diags.clone()
	s.helper_diags.clear()
	recheck := s.helper_recheck
	s.helper_recheck = false
	s.mu.unlock()
	return out, recheck
}

@[direct_array_access]
pub fn (mut t FilePartTracker) try_steal_block_stmts() ?StolenBlockJob {
	if stdatomic.load_u64(&t.active_block_jobs) == 0 {
		return none
	}
	for i in 0 .. t.block_slots.len {
		mut s := t.block_slots[i]
		hw := stdatomic.load_u64(&s.has_work)
		if hw == 0 || stdatomic.load_u64(&s.next_stmt) >= hw {
			continue
		}
		s.mu.lock()
		if s.file_idx < 0 || s.closing || int(stdatomic.load_u64(&s.next_stmt)) >= s.total_stmts {
			s.mu.unlock()
			continue
		}
		s.active_helpers++
		stdatomic.add_u64(&s.active_helpers_atomic, 1)
		s.helped = true
		fidx := s.file_idx
		if !isnil(t.in_flight) && fidx >= 0 {
			stdatomic.add_u64(unsafe { t.in_flight + fidx }, 1)
		}
		cfn := s.ctx_fn_node
		cty := s.ctx_fn_ty
		stmts := s.stmts
		s.mu.unlock()
		return StolenBlockJob{
			slot:        s
			file_idx:    fidx
			ctx_fn_node: cfn
			ctx_fn_ty:   cty
			stmts:       stmts
		}
	}
	return none
}

pub fn (mut t FilePartTracker) finish_stolen_block_stmts(mut slot ActiveBlockJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		stdatomic.sub_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	if slot.active_helpers > 0 {
		slot.active_helpers--
	}
	stdatomic.sub_u64(&slot.active_helpers_atomic, 1)
	slot.mu.unlock()
}

fn (mut t FilePartTracker) set_in_flight(in_flight &u64) {
	t.in_flight = unsafe { in_flight }
}

@[direct_array_access]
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
	s.total_stmts = 0
	s.closing = false
	s.mu.unlock()
}

@[direct_array_access]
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

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_deferred_nodes(worker_id int, file_idx int, items []DeferredCheckItem) ?&ActiveDeferredJob {
	if worker_id < 0 || worker_id >= t.deferred_slots.len || items.len < 2 {
		return none
	}
	mut s := t.deferred_slots[worker_id]
	s.mu.lock()
	s.file_idx = file_idx
	s.items = items
	s.total_items = items.len
	stdatomic.store_u64(&s.next_idx, 0)
	s.active_helpers = 0
	stdatomic.store_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	stdatomic.store_u64(&s.has_work, u64(items.len))
	stdatomic.add_u64(&t.active_deferred_jobs, 1)
	s.mu.unlock()
	return s
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_deferred_nodes(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.deferred_slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.deferred_slots[worker_id]
	stdatomic.sub_u64(&t.active_deferred_jobs, 1)
	stdatomic.store_u64(&s.has_work, 0)
	if stdatomic.load_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.items = []DeferredCheckItem{}
			s.total_items = 0
			s.helper_recheck = false
			s.mu.unlock()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	mut wait_us := i64(1)
	for stdatomic.load_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0 {
		s.mu.unlock()
		mut prof_pk_t0 := u64(0)
		$if kestrel_prof ? {
			prof_pk_t0 = prof_now_ns()
		}
		time.sleep(wait_us * time.microsecond)
		$if kestrel_prof ? {
			if mut pw := prof_worker(worker_id) {
				pw.park_sleep_calls++
				pw.park_wait_ns += prof_now_ns() - prof_pk_t0
			}
		}
		_ = prof_pk_t0
		if wait_us < 10 {
			wait_us *= 2
		}
		s.mu.lock()
	}
	mut extra := []diag.Diagnostic{}
	if s.helped && s.helper_diags.len > 0 {
		extra = s.helper_diags
		s.helper_diags = []diag.Diagnostic{}
	}
	recheck := s.helper_recheck
	s.file_idx = -1
	s.items = []DeferredCheckItem{}
	s.total_items = 0
	s.helper_recheck = false
	s.mu.unlock()
	return extra, recheck
}

@[direct_array_access]
pub fn (mut t FilePartTracker) try_steal_deferred_nodes() ?StolenDeferredJob {
	if stdatomic.load_u64(&t.active_deferred_jobs) == 0 {
		return none
	}
	mut best_idx := -1
	mut best_rem := 1
	for i in 0 .. t.deferred_slots.len {
		s := t.deferred_slots[i]
		hw := int(stdatomic.load_u64(&s.has_work))
		if hw <= 1 {
			continue
		}
		cur := int(stdatomic.load_u64(&s.next_idx))
		rem := hw - cur
		if rem > best_rem {
			best_rem = rem
			best_idx = i
		}
	}
	if best_idx < 0 {
		return none
	}
	mut best := t.deferred_slots[best_idx]
	best.mu.lock()
	if best.file_idx >= 0 && !best.closing && best.total_items > 0 {
		cur := int(stdatomic.load_u64(&best.next_idx))
		if best.total_items - cur >= 2 {
			fidx := best.file_idx
			items := best.items
			best.active_helpers++
			stdatomic.add_u64(&best.active_helpers_atomic, 1)
			best.helped = true
			if !isnil(t.in_flight) {
				stdatomic.add_u64(unsafe { t.in_flight + fidx }, 1)
			}
			best.mu.unlock()
			return StolenDeferredJob{
				slot:     best
				file_idx: fidx
				items:    items
			}
		}
	}
	best.mu.unlock()
	return none
}

pub fn (mut t FilePartTracker) finish_stolen_deferred_nodes(mut slot ActiveDeferredJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		stdatomic.sub_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	slot.active_helpers--
	stdatomic.sub_u64(&slot.active_helpers_atomic, 1)
	slot.mu.unlock()
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_file_stmts(worker_id int, file_idx int, stmts []mem.NodeId) ?&ActivePartJob {
	if worker_id < 0 || worker_id >= t.slots.len {
		return none
	}
	mut s := t.slots[worker_id]
	s.mu.lock()
	s.file_idx = file_idx
	s.stmts = stmts
	s.total_stmts = stmts.len
	stdatomic.store_u64(&s.next_stmt, 0)
	s.active_helpers = 0
	stdatomic.store_u64(&s.active_helpers_atomic, 0)
	s.closing = false
	s.helped = false
	s.helper_diags.clear()
	s.helper_recheck = false
	stdatomic.store_u64(&s.has_work, u64(stmts.len))
	stdatomic.add_u64(&t.active_stmt_jobs, 1)
	s.mu.unlock()
	return s
}

@[inline]
pub fn (t &FilePartTracker) slot_has_active_stmt_helpers(worker_id int) bool {
	if worker_id < 0 || worker_id >= t.slots.len {
		return false
	}
	return stdatomic.load_u64(&t.slots[worker_id].active_helpers_atomic) > 0
}

@[direct_array_access]
pub fn (mut t FilePartTracker) begin_close_file_stmts(worker_id int) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return
	}
	mut s := t.slots[worker_id]
	stdatomic.store_u64(&s.has_work, 0)
	s.mu.lock()
	s.closing = true
	s.mu.unlock()
}

@[direct_array_access]
pub fn (mut t FilePartTracker) end_file_stmts(worker_id int) ([]diag.Diagnostic, bool) {
	if worker_id < 0 || worker_id >= t.slots.len {
		return []diag.Diagnostic{}, false
	}
	mut s := t.slots[worker_id]
	stdatomic.sub_u64(&t.active_stmt_jobs, 1)
	stdatomic.store_u64(&s.has_work, 0)
	if stdatomic.load_u64(&s.active_helpers_atomic) == 0 {
		s.mu.lock()
		if s.active_helpers == 0 && !s.helped {
			s.closing = true
			s.file_idx = -1
			s.stmts = []mem.NodeId{}
			s.total_stmts = 0
			s.helper_recheck = false
			s.mu.unlock()
			return empty_checker_diags, false
		}
		s.mu.unlock()
	}
	s.mu.lock()
	s.closing = true
	mut wait_us := i64(1)
	for stdatomic.load_u64(&s.active_helpers_atomic) > 0 || s.active_helpers > 0 {
		s.mu.unlock()
		mut prof_pk_t0 := u64(0)
		$if kestrel_prof ? {
			prof_pk_t0 = prof_now_ns()
		}
		time.sleep(wait_us * time.microsecond)
		$if kestrel_prof ? {
			if mut pw := prof_worker(worker_id) {
				pw.park_sleep_calls++
				pw.park_wait_ns += prof_now_ns() - prof_pk_t0
			}
		}
		_ = prof_pk_t0
		if wait_us < 10 {
			wait_us *= 2
		}
		s.mu.lock()
	}
	mut extra := []diag.Diagnostic{}
	if s.helped && s.helper_diags.len > 0 {
		extra = s.helper_diags
		s.helper_diags = []diag.Diagnostic{}
	}
	recheck := s.helper_recheck
	s.file_idx = -1
	s.stmts = []mem.NodeId{}
	s.total_stmts = 0
	s.helper_recheck = false
	s.mu.unlock()
	return extra, recheck
}

@[direct_array_access]
pub fn (mut t FilePartTracker) try_steal_stmts() ?StolenStmtJob {
	if stdatomic.load_u64(&t.active_stmt_jobs) == 0 {
		return none
	}
	mut best_idx := -1
	mut best_rem := 1
	for i in 0 .. t.slots.len {
		s := t.slots[i]
		hw := int(stdatomic.load_u64(&s.has_work))
		if hw <= 1 {
			continue
		}
		cur := int(stdatomic.load_u64(&s.next_stmt))
		rem := hw - cur
		if rem > best_rem {
			best_rem = rem
			best_idx = i
		}
	}
	if best_idx < 0 {
		return none
	}
	mut best := t.slots[best_idx]
	best.mu.lock()
	if best.file_idx >= 0 && !best.closing && best.total_stmts > 0 {
		cur := int(stdatomic.load_u64(&best.next_stmt))
		if best.total_stmts - cur >= 2 {
			fidx := best.file_idx
			stmts := best.stmts
			best.active_helpers++
			stdatomic.add_u64(&best.active_helpers_atomic, 1)
			best.helped = true
			if !isnil(t.in_flight) {
				stdatomic.add_u64(unsafe { t.in_flight + fidx }, 1)
			}
			best.mu.unlock()
			return StolenStmtJob{
				slot:     best
				file_idx: fidx
				stmts:    stmts
			}
		}
	}
	best.mu.unlock()
	return none
}

pub fn (mut t FilePartTracker) finish_stolen_stmts(mut slot ActivePartJob, diags []diag.Diagnostic, needs_recheck bool) {
	slot.mu.lock()
	for d in diags {
		slot.helper_diags << d
	}
	if needs_recheck {
		slot.helper_recheck = true
	}
	if !isnil(t.in_flight) && slot.file_idx >= 0 {
		stdatomic.sub_u64(unsafe { t.in_flight + slot.file_idx }, 1)
	}
	slot.active_helpers--
	stdatomic.sub_u64(&slot.active_helpers_atomic, 1)
	slot.mu.unlock()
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
		if s.file_idx >= 0 && !s.helped && s.total_stmts == 0 && (s.end_pos - s.start_pos) >= min_bytes {
			mid := s.start_pos + (s.end_pos - s.start_pos) / 2
			orig_end := s.end_pos
			fidx := s.file_idx
			s.helped = true
			if !isnil(t.in_flight) {
				stdatomic.add_u64(unsafe { t.in_flight + fidx }, 1)
			}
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

pub fn (mut q FileQueue) free() {
	unsafe {
		q.weights.free()
		for i in 0 .. q.importers.len {
			q.importers[i].free()
		}
		q.importers.free()
		q.open_imports.free()
		q.taken.free()
		q.in_order.free()
		q.by_weight.free()
		q.weight_rank.free()
		q.ready_heap.free()
	}
}

pub fn (mut t FilePartTracker) free() {
	for mut s in t.slots {
		unsafe {
			s.helper_diags.free()
		}
		$if !gcboehm ? {
			unsafe {
				free(s)
			}
		}
	}
	unsafe {
		t.slots.free()
	}
}

// ============================================================================
// FastCheck Runner (--fast mode)
// ============================================================================

struct FastFileOutcome {
mut:
	diags         []diag.Diagnostic
	needs_recheck bool
}

fn trace_proc_rss_mb() f64 {
	if statm := os.read_file('/proc/self/statm') {
		parts := statm.trim_space().split(' ')
		if parts.len >= 2 {
			return f64(parts[1].u64() * 4096) / 1048576.0
		}
	}
	return 0.0
}

struct FastWorkerShared {
mut:
	env                  &ProgramEnv
	store                &TypeStore
	rels                 [5]RelationCache
	sym_cache            &SharedSymbolCache
	queue                &FileQueue
	tracker              &FilePartTracker
	cancel               &mem.CancelToken
	outcomes             []FastFileOutcome
	parts_helped         u64
	batches_done         u64
	trace_mem            bool
	w_sym_links          u64
	w_inst_cache         u64
	w_sig_cache          u64
	w_prop_cache         u64
	w_node_types         u64
	w_node_checks        u64
	w_flow_caches        u64
	w_other_caches       u64
	leaf_release_allowed []bool
	clear_leaf_text      bool
	has_release          bool
	skip_teardown        bool
	in_flight            &u64 = unsafe { nil }
}

fn is_flow_release_eligible(env &ProgramEnv, i int) bool {
	if i < 0 || i >= env.bound_files.len || isnil(env.bound_files[i]) {
		return false
	}
	if i < env.files.len && !isnil(env.files[i]) {
		sf := env.files[i]
		if sf.is_declaration_file || should_skip_queue_file(env, sf) {
			return false
		}
	}
	return true
}

fn release_checked_file_in_env(env &ProgramEnv, fi int, clear_text bool) {
	if fi < 0 {
		return
	}
	if fi < env.bound_files.len {
		mut bf := env.bound_files[fi]
		if !isnil(bf) {
			bf.free()
		}
	}
	if fi < env.files.len {
		mut sf := env.files[fi]
		if !isnil(sf) && !sf.tree_freed {
			sf.free_post_check_leaf(clear_text)
		}
	}
}

fn release_file_flows_in_env(env &ProgramEnv, fi int) {
	if fi >= 0 && fi < env.bound_files.len {
		mut bf := env.bound_files[fi]
		if !isnil(bf) {
			bf.free_flows_after_check()
		}
	}
}

fn (mut s FastWorkerShared) release_file_resources(fidx int) {
	if fidx < s.leaf_release_allowed.len && s.leaf_release_allowed[fidx] {
		release_checked_file_in_env(s.env, fidx, s.clear_leaf_text)
	}
}

fn (mut s FastWorkerShared) release_after_file_settled(fidx int) {
	if s.outcomes[fidx].needs_recheck {
		return
	}
	s.release_file_resources(fidx)
}

pub fn run_fast_check(env &ProgramEnv, worker_count int, cancel &mem.CancelToken) CheckResult {
	return run_fast_check_with_options(env, worker_count, CheckerPoolOptions{
		mode:          .fast
		checker_count: worker_count
		cancel:        unsafe { cancel }
	})
}

@[noinline]
fn setup_fast_check_shared(env &ProgramEnv, eff_workers int, pool_opts CheckerPoolOptions, trace_mem bool) (&FastWorkerShared, &FactsInWork, &UnionCallRing, &ResSymL2Slot, &u64, bool) {
	n := env.files.len
	size_hint := env.symbols.len
	mut store := new_type_store_sized(true, env.atoms, size_hint)
	rel0_cap := if size_hint > 0 && size_hint <= 180_000 {
		32768
	} else if size_hint > 0 && size_hint <= 600_000 {
		65536
	} else {
		262144
	}
	rel_other_cap := 512
	mut rels := [5]RelationCache{}
	rels[0] = new_relation_cache_sized(true, rel0_cap)
	for i in 1 .. 5 {
		rels[i] = new_relation_cache_sized(true, rel_other_cap)
	}
	mut sym_cache := new_shared_symbol_cache(env.symbols.len)
	sig_slots := if n < 300 {
		4096
	} else if n < 1500 {
		16384
	} else {
		32768
	}
	if eff_workers > 1 {
		sym_cache.sig_decl_cache = new_fast_shared_pair_cache(sig_slots)
	}
	mut facts := if eff_workers > 1 && n >= 200 {
		new_facts_in_work()
	} else {
		unsafe { &FactsInWork(nil) }
	}
	union_rings_ptr := mem.alloc_noscan_array[UnionCallRing](eff_workers)
	l2_slots := if n < 300 { 4096 } else { res_sym_l2_slots }
	res_sym_l2_ptr := mem.alloc_noscan_array[ResSymL2Slot](eff_workers * l2_slots)
	sym_cache.tags[0] = u64(voidptr(facts))
	sym_cache.tags[1] = u64(union_rings_ptr)
	sym_cache.tags[2] = u64(eff_workers)
	sym_cache.tags[3] = u64(res_sym_l2_ptr)
	sym_cache.tags[4] = u64(l2_slots)
	has_leaf_release := pool_opts.leaf_release_allowed.len == n
	has_release := has_leaf_release
	queue := new_file_queue_internal(env, eff_workers)
	mut tracker := new_file_part_tracker(eff_workers)
	in_flight := if has_release { mem.alloc_noscan_array[u64](n) } else { unsafe { &u64(nil) } }
	if has_release {
		tracker.set_in_flight(in_flight)
	}
	shared_state := &FastWorkerShared{
		env:                  unsafe { env }
		store:                store
		rels:                 rels
		sym_cache:            sym_cache
		queue:                queue
		tracker:              tracker
		cancel:               unsafe { pool_opts.cancel }
		outcomes:             []FastFileOutcome{len: n}
		trace_mem:            trace_mem
		leaf_release_allowed: pool_opts.leaf_release_allowed
		clear_leaf_text:      pool_opts.clear_leaf_text
		has_release:          has_release
		skip_teardown:        pool_opts.skip_teardown
		in_flight:            in_flight
	}
	return shared_state, facts, union_rings_ptr, res_sym_l2_ptr, in_flight, has_release
}

@[noinline]
fn teardown_fast_store_and_caches(mut shared_state FastWorkerShared, mut facts &FactsInWork, union_rings_ptr &UnionCallRing, res_sym_l2_ptr &ResSymL2Slot, trace_mem bool) {
	for i in 0 .. 5 {
		shared_state.rels[i].free()
	}
	shared_state.store.free()
	shared_state.sym_cache.tags[0] = 0
	shared_state.sym_cache.tags[1] = 0
	shared_state.sym_cache.tags[2] = 0
	shared_state.sym_cache.tags[3] = 0
	shared_state.sym_cache.tags[4] = 0
	if !isnil(facts) {
		facts.free()
		$if !gcboehm ? {
			unsafe {
				free(facts)
			}
		}
	}
	unsafe {
		mem.free_noscan(union_rings_ptr)
		mem.free_noscan(res_sym_l2_ptr)
	}
	shared_state.sym_cache.free()
	$if !gcboehm ? {
		unsafe {
			free(shared_state.store)
			free(shared_state.sym_cache)
		}
	}
	if trace_mem {
		eprintln('  rss_post_free=${trace_proc_rss_mb():.1f}MB')
	}
}

pub fn run_fast_check_with_options(env &ProgramEnv, worker_count int, pool_opts CheckerPoolOptions) CheckResult {
	cancel := pool_opts.cancel
	t0 := time.ticks()
	n := env.files.len
	if n == 0 {
		return CheckResult{
			diagnostics: env.merge_diagnostics.clone()
		}
	}
	trace_mem := os.getenv('KESTREL_TRACE_MEM') == '1'
	rss_pre := if trace_mem { trace_proc_rss_mb() } else { 0.0 }

	eff_workers := if worker_count < 1 { 1 } else { worker_count }
	$if kestrel_prof ? {
		prof_begin_session(if pool_opts.mode == .fast { 'fast' } else { 'parallel' },
			eff_workers, n)
	}
	has_leaf_release := pool_opts.leaf_release_allowed.len == n
	has_flow_release := pool_opts.release_flows_after_check
	mut shared_state, mut facts, union_rings_ptr, res_sym_l2_ptr, in_flight, has_release := setup_fast_check_shared(env,
		eff_workers, pool_opts, trace_mem)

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
	if !pool_opts.skip_teardown || trace_mem {
		shared_state.store.reclaim_retired()
		shared_state.sym_cache.reclaim_retired()
	}
	if trace_mem {
		emit_fast_check_mem_trace(env, shared_state.store, shared_state.rels, shared_state.sym_cache,
			shared_state, eff_workers, rss_pre)
	}
	mut stats := collect_checker_stats(env, shared_state.store, shared_state.rels, elapsed_shared,
		u64(n), recheck_count, parts_helped_val)
	mut prof_types_cnt := u32(0)
	mut prof_inst_cnt := u64(0)
	$if kestrel_prof ? {
		prof_types_cnt = shared_state.store.types.count()
		prof_inst_cnt = shared_state.store.instantiation_count
	}
	if !pool_opts.skip_teardown {
		teardown_fast_store_and_caches(mut shared_state, mut facts, union_rings_ptr, res_sym_l2_ptr,
			trace_mem)
	}

	if recheck_indices.len > 0 && (isnil(cancel) || !cancel.is_cancelled()) {
		mut prof_rc_t0 := u64(0)
		$if kestrel_prof ? {
			prof_rc_t0 = prof_now_ns()
		}
		rechecked = run_fast_recheck_pass(env, cancel, recheck_indices, mut shared_state,
			has_release, eff_workers)
		$if kestrel_prof ? {
			if mut pw := prof_worker(0) {
				pw.recheck_files_cnt += rechecked
				pw.recheck_ns += prof_now_ns() - prof_rc_t0
			}
		}
		_ = prof_rc_t0
	}
	$if kestrel_prof ? {
		prof_end_session(env, prof_types_cnt, prof_inst_cnt)
	}
	_ = prof_types_cnt
	_ = prof_inst_cnt
	if has_flow_release {
		release_all_eligible_flows(env, n, has_leaf_release, pool_opts.leaf_release_allowed)
	}

	all_diags := collect_fast_check_diags(env, n, mut shared_state)
	if !pool_opts.skip_teardown {
		unsafe {
			shared_state.outcomes.free()
			recheck_indices.free()
			if !isnil(in_flight) {
				mem.free_noscan(in_flight)
			}
		}
		shared_state.queue.free()
		shared_state.tracker.free_extra_part_slots()
		shared_state.tracker.free()
		$if !gcboehm ? {
			unsafe {
				free(shared_state.queue)
				free(shared_state.tracker)
				free(shared_state)
			}
		}
	}

	stats.check_time_ns = u64(time.ticks() - t0)
	stats.rechecked_alone_files = rechecked

	return CheckResult{
		diagnostics: all_diags
		stats:       stats
		cancelled:   !isnil(cancel) && cancel.is_cancelled()
	}
}

@[noinline]
fn release_all_eligible_flows(env &ProgramEnv, n int, has_leaf_release bool, leaf_release_allowed []bool) {
	for i in 0 .. n {
		if has_leaf_release && leaf_release_allowed[i] {
			continue
		}
		if is_flow_release_eligible(env, i) {
			release_file_flows_in_env(env, i)
		}
	}
}

struct RecheckShared {
	env           &ProgramEnv
	cancel        &mem.CancelToken
	indices       []int
	has_release   bool
	skip_teardown bool
mut:
	next_idx u64
	shared_s &FastWorkerShared
}

fn run_fast_recheck_worker(rs &RecheckShared) u64 {
	mut mrs := unsafe { rs }
	mut rechecked := u64(0)
	mut iso_rels := [5]RelationCache{}
	mut iso := new_checker(mrs.env, unsafe { nil }, iso_rels, unsafe { nil }, .single_threaded,
		true, 0, mrs.cancel)
	for {
		if !isnil(mrs.cancel) && mrs.cancel.is_cancelled() {
			break
		}
		idx := int(stdatomic.add_u64(&mrs.next_idx, 1) - 1)
		if idx >= mrs.indices.len {
			break
		}
		fidx := mrs.indices[idx]
		mrs.shared_s.outcomes[fidx].diags = iso.check_source_file(fidx)
		if mrs.has_release {
			mrs.shared_s.release_file_resources(fidx)
		}
		rechecked++
	}
	if !mrs.skip_teardown {
		iso_st := iso.store
		iso.free()
		$if !gcboehm ? {
			unsafe {
				if !isnil(iso_st) {
					free(iso_st)
				}
				free(iso)
			}
		}
	}
	return rechecked
}

@[noinline]
fn run_fast_recheck_pass(env &ProgramEnv, cancel &mem.CancelToken, recheck_indices []int, mut shared_state FastWorkerShared, has_release bool, eff_workers int) u64 {
	if eff_workers <= 1 || recheck_indices.len <= 1 {
		mut rechecked := u64(0)
		mut iso_rels := [5]RelationCache{}
		mut iso := new_checker(env, unsafe { nil }, iso_rels, unsafe { nil }, .single_threaded,
			true, 0, cancel)
		for fidx in recheck_indices {
			if !isnil(cancel) && cancel.is_cancelled() {
				break
			}
			shared_state.outcomes[fidx].diags = iso.check_source_file(fidx)
			if has_release {
				shared_state.release_file_resources(fidx)
			}
			rechecked++
		}
		if !shared_state.skip_teardown {
			iso_st := iso.store
			iso.free()
			$if !gcboehm ? {
				unsafe {
					if !isnil(iso_st) {
						free(iso_st)
					}
					free(iso)
				}
			}
		}
		return rechecked
	}
	n_w := if recheck_indices.len < eff_workers { recheck_indices.len } else { eff_workers }
	mut rs := &RecheckShared{
		env:           unsafe { env }
		cancel:        unsafe { cancel }
		indices:       recheck_indices
		has_release:   has_release
		skip_teardown: shared_state.skip_teardown
		shared_s:      unsafe { &shared_state }
	}
	mut threads := []thread u64{cap: n_w - 1}
	for _ in 1 .. n_w {
		threads << spawn run_fast_recheck_worker(rs)
	}
	mut total := run_fast_recheck_worker(rs)
	for th in threads {
		total += th.wait()
	}
	if !shared_state.skip_teardown {
		$if !gcboehm ? {
			unsafe {
				free(rs)
			}
		}
	}
	return total
}

@[noinline]
fn collect_fast_check_diags(env &ProgramEnv, n int, mut shared_state FastWorkerShared) []diag.Diagnostic {
	mut total_diags := env.merge_diagnostics.len
	for i in 0 .. n {
		total_diags += shared_state.outcomes[i].diags.len
	}
	mut all_diags := []diag.Diagnostic{cap: total_diags}
	for d in env.merge_diagnostics {
		all_diags << d
	}
	for i in 0 .. n {
		for d in shared_state.outcomes[i].diags {
			all_diags << d
		}
		unsafe {
			shared_state.outcomes[i].diags.free()
		}
	}
	sort_diagnostics_deterministically(mut all_diags, env)
	return deduplicate_sorted_diagnostics(all_diags)
}

@[noinline]
fn emit_mem_trace_type_details(store &TypeStore) {
	mut kind_cnts := [24]int{}
	mut obj_inst_lazy := 0
	mut obj_inst_mat := 0
	mut obj_single_sig := 0
	mut obj_anon_other := 0
	mut obj_named := 0
	n_t := store.types.count()
	for ti := u32(1); ti < n_t; ti++ {
		td := store.types.get(ti)
		ki := int(td.kind)
		if ki >= 0 && ki < 24 {
			kind_cnts[ki]++
		}
		if td.kind == .object {
			if (td.object_flags & of_single_signature_type) != 0 {
				obj_single_sig++
			} else if (td.object_flags & of_instantiated) != 0 {
				if store.get_members_id(mem.TypeId(ti)) == 0 {
					obj_inst_lazy++
				} else {
					obj_inst_mat++
				}
			} else if td.symbol != nil_global_symbol_id {
				obj_named++
			} else {
				obj_anon_other++
			}
		}
	}
	eprintln('  type_kinds: obj=${kind_cnts[3]}(single=${obj_single_sig},ilazy=${obj_inst_lazy},imat=${obj_inst_mat},anon=${obj_anon_other},named=${obj_named}) ref=${kind_cnts[4]} iface=${kind_cnts[5]} tup=${kind_cnts[6]} map=${kind_cnts[7]} tp=${kind_cnts[10]} uni=${kind_cnts[11]} isect=${kind_cnts[12]} idx=${kind_cnts[13]} ixacc=${kind_cnts[14]} cond=${kind_cnts[15]} subst=${kind_cnts[16]} tpl=${kind_cnts[17]} lit=${kind_cnts[1]}')
	mut anon_fresh := 0
	mut anon_node := 0
	mut anon_p0 := 0
	mut anon_p1 := 0
	mut anon_p2_4 := 0
	mut anon_p5p := 0
	mut anon_c1p := 0
	mut anon_ix := 0
	mut single_inst := 0
	mut anon_mids := map[u32]bool{}
	for ti := u32(1); ti < n_t; ti++ {
		td := store.types.get(ti)
		if td.kind == .object {
			if (td.object_flags & of_single_signature_type) != 0 {
				if (td.object_flags & of_instantiated) != 0 {
					single_inst++
				}
			} else if (td.object_flags & of_instantiated) == 0
				&& td.symbol == nil_global_symbol_id {
				if (td.object_flags & of_fresh_literal) != 0 {
					anon_fresh++
				}
				if (td.object_flags & of_from_type_node) != 0 {
					anon_node++
				}
				mid := store.get_members_id(mem.TypeId(ti))
				if mid != 0 {
					anon_mids[mid] = true
					rm := store.members.get(mid)
					if rm.indices_len > 0 {
						anon_ix++
					} else if rm.call_sigs_len > 0 || rm.ctor_sigs_len > 0 {
						anon_c1p++
					} else if rm.props_len == 0 {
						anon_p0++
					} else if rm.props_len == 1 {
						anon_p1++
					} else if rm.props_len <= 4 {
						anon_p2_4++
					} else {
						anon_p5p++
					}
				}
			}
		}
	}
	mut sig_lazy := 0
	mut sig_inst := 0
	n_s := store.signatures.count()
	for si := u32(1); si < n_s; si++ {
		sd := store.signatures.get(mem.SignatureId(si))
		if sd.is_lazy_shell() {
			sig_lazy++
		}
		if sd.target != mem.nil_signature_id {
			sig_inst++
		}
	}
	mut map_kinds := [6]int{}
	n_m := store.mappers.count()
	for mi := u32(1); mi < n_m; mi++ {
		mk := int(store.mappers.get(mi).kind)
		if mk >= 0 && mk < 6 {
			map_kinds[mk]++
		}
	}
	eprintln('  anon_detail: uniq_mids=${anon_mids.len} fresh=${anon_fresh} node=${anon_node} p0=${anon_p0} p1=${anon_p1} p2_4=${anon_p2_4} p5+=${anon_p5p} calls=${anon_c1p} ix=${anon_ix} | single_inst=${single_inst} | sig_lazy=${sig_lazy} sig_with_tgt=${sig_inst} | mappers: smp=${map_kinds[0]} arr=${map_kinds[1]} mrg=${map_kinds[2]} fn=${map_kinds[3]}')
	anon_mids.clear()
}

@[noinline]
fn emit_mem_trace_slab_and_caches(store &TypeStore, rels [5]RelationCache, shared_state &FastWorkerShared) {
	eprintln('  signatures: cnt=${store.signatures.count()} allocMB=${f64(store.signatures.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(SignatureData)}B)')
	eprintln('  members:    cnt=${store.members.count()} allocMB=${f64(store.members.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(ResolvedMembers)}B)')
	eprintln('  props:      cnt=${store.props.count()} allocMB=${f64(store.props.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(PropertyInfo)}B)')
	eprintln('  sig_params: cnt=${store.sig_params.count()} allocMB=${f64(store.sig_params.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(SignatureParam)}B)')
	eprintln('  type_lists: cnt=${store.type_lists.count()} allocMB=${f64(store.type_lists.alloc_bytes()) / 1048576.0:.2f} sig_lists=${f64(store.sig_lists.alloc_bytes()) / 1048576.0:.2f}')
	eprintln('  tuple_elem: cnt=${store.tuple_elems.count()} allocMB=${f64(store.tuple_elems.alloc_bytes()) / 1048576.0:.2f} indices=${f64(store.indices.alloc_bytes()) / 1048576.0:.2f}')
	eprintln('  mappers:    cnt=${store.mappers.count()} pairs=${store.mapper_pairs.count()} allocMB=${f64(store.mappers.alloc_bytes() + store.mapper_pairs.alloc_bytes()) / 1048576.0:.2f}')
	eprintln('  side_slabs: mem_ids=${f64(store.members_ids.alloc_bytes()) / 1048576.0:.2f} plain=${f64(store.rm_plain_layouts.alloc_bytes() + store.plain_bit_words.alloc_bytes()) / 1048576.0:.2f} lazy=${f64(store.lazy_members.alloc_bytes() + store.lazy_members_ids.alloc_bytes() + store.lazy_prop_types.alloc_bytes()) / 1048576.0:.2f} fn_sig=${f64(store.fn_types_by_sig.alloc_bytes()) / 1048576.0:.2f} tp_bits=${f64(store.tp_var_bits.alloc_bytes() + store.sig_tp_var_bits.alloc_bytes() + store.has_this_type_bits.alloc_bytes()) / 1048576.0:.2f}')
	slabs_bytes := store.types.alloc_bytes() + store.signatures.alloc_bytes() + store.members.alloc_bytes() + store.props.alloc_bytes() + store.sig_params.alloc_bytes() + store.type_lists.alloc_bytes() + store.sig_lists.alloc_bytes() + store.tuple_elems.alloc_bytes() + store.indices.alloc_bytes() + store.mappers.alloc_bytes() + store.mapper_pairs.alloc_bytes() + store.alias_insts.alloc_bytes() + store.prop_extras.alloc_bytes() + store.prop_map_bufs.alloc_bytes() + store.sig_predicates.alloc_bytes() + store.members_ids.alloc_bytes() + store.rm_plain_layouts.alloc_bytes() + store.plain_bit_words.alloc_bytes() + store.lazy_members.alloc_bytes() + store.lazy_members_ids.alloc_bytes() + store.lazy_prop_types.alloc_bytes() + store.fn_types_by_sig.alloc_bytes() + store.tp_var_bits.alloc_bytes() + store.sig_tp_var_bits.alloc_bytes() + store.has_this_type_bits.alloc_bytes()
	eprintln('  ALL_SLABS_MB=${f64(slabs_bytes) / 1048576.0:.2f} prop_map_bufs_cnt=${store.prop_map_bufs.count()} alias_inst=${store.alias_insts.count()}')
	fast_caches_bytes := store.shared_single_tr_cache.alloc_bytes() + store.shared_pair_tr_cache.alloc_bytes() + store.shared_members_cache_bytes() + store.shared_inst_cache.alloc_bytes() + store.shared_sig_inst_cache.alloc_bytes() + store.fast_pair_union_cache_bytes() + store.fast_pair_isect_cache_bytes() + store.fast_simple_mapper.alloc_bytes() + store.fast_merged_mapper.alloc_bytes() + store.fast_array_mapper.alloc_bytes() + store.shared_resolved_sym_cache.alloc_bytes() + store.shared_dts_node_types_bytes()
	mut rel_bytes := u64(0)
	for ri in 0 .. 5 {
		rel_bytes += rels[ri].shared_map.alloc_bytes()
	}
	eprintln('  fast_pair_caches_MB=${f64(fast_caches_bytes) / 1048576.0:.2f} (inst=${store.shared_inst_cache.count()} sig_inst=${store.shared_sig_inst_cache.count()} rsym=${store.shared_resolved_sym_cache.count()} dts=${store.shared_dts_node_types_count()}) rel_caches_MB=${f64(rel_bytes) / 1048576.0:.2f}')
	eprintln('  shared_sets: type_ref=${store.shared_type_ref_set.count()} members=${store.shared_members_set.count()} union=${store.shared_union_set.count()} isect=${store.shared_intersection_set.count()} tuple=${store.shared_tuple_set.count()} alias=${store.shared_alias_inst_set.count()} mapped=${store.shared_mapped_set.count()}')
	fn_cnt := if !isnil(store.shared_fn_type_by_sig) {
		store.shared_fn_type_by_sig.count()
	} else {
		0
	}
	eprintln('  shared_maps: ix=${store.shared_indexed_access.count()} smap=${store.shared_simple_mapper.count()} mmap=${store.shared_merged_mapper.count()} evmap=${store.shared_evaluated_mapped.count()} fn=${fn_cnt}')
	eprintln('  worker_entries: sym_links=${shared_state.w_sym_links} inst=${shared_state.w_inst_cache} sig_inst=${shared_state.w_sig_cache} prop=${shared_state.w_prop_cache} node_types=${shared_state.w_node_types} node_checks=${shared_state.w_node_checks} flow=${shared_state.w_flow_caches} other=${shared_state.w_other_caches}')
}

@[noinline]
fn emit_mem_trace_env_stats(env &ProgramEnv, store &TypeStore, sym_cache &SharedSymbolCache) {
	mut decl_arena_bytes := u64(0)
	for dc in env.decl_arena.chunks {
		decl_arena_bytes += u64(dc.cap) * u64(sizeof(SymbolDecl))
	}
	mut text_bytes := u64(0)
	for fi in 0 .. env.files.len {
		text_bytes += u64(env.files[fi].text.len)
	}
	env_syms_bytes := u64(env.symbols.cap) * u64(sizeof(CompactGlobalSymbol))
	l2g_bytes := u64(env.local_to_global_cap) * 4
	ce_bytes := env.child_edges.alloc_bytes()
	sc_bytes := u64(sym_cache.len) * 8
	eprintln('  ProgramEnv: syms_MB=${f64(env_syms_bytes) / 1048576.0:.2f} l2g_MB=${f64(l2g_bytes) / 1048576.0:.2f} decls_MB=${f64(decl_arena_bytes) / 1048576.0:.2f} edges_MB=${f64(ce_bytes) / 1048576.0:.2f} mem_map=${env.member_map.count()} exp_map=${env.export_map.count()} sym_cache_MB=${f64(sc_bytes) / 1048576.0:.2f} text_MB=${f64(text_bytes) / 1048576.0:.2f}')
	eprintln('  inst_cnt=${store.instantiation_count}')
}

@[noinline]
fn emit_fast_check_mem_trace(env &ProgramEnv, store &TypeStore, rels [5]RelationCache, sym_cache &SharedSymbolCache, shared_state &FastWorkerShared, eff_workers int, rss_pre f64) {
	rss_peak := trace_proc_rss_mb()
	eprintln('[MEM_TRACE] files=${env.files.len} syms=${env.symbols.len} workers=${eff_workers} rss_pre=${rss_pre:.1f}MB rss_peak=${rss_peak:.1f}MB delta_check=${rss_peak - rss_pre:.1f}MB')
	eprintln('  types:      cnt=${store.types.count()} allocMB=${f64(store.types.alloc_bytes()) / 1048576.0:.2f} (elem=${sizeof(TypeData)}B)')
	emit_mem_trace_type_details(store)
	emit_mem_trace_slab_and_caches(store, rels, shared_state)
	emit_mem_trace_env_stats(env, store, sym_cache)
}

fn fast_worker_loop(worker_id int, mut s FastWorkerShared) {
	// `union_rings_ptr` and `res_sym_l2_ptr` are freshly allocated via `C.calloc`
	// (`mem.alloc_noscan_array`) per run, so OS demand-zeroing already guarantees
	// zeroed pages without touching every cache page upfront.
	mut c := new_checker(s.env, s.store, s.rels, s.sym_cache, .fast, false, worker_id,
		s.cancel)
	many_workers := !isnil(s.sym_cache) && s.sym_cache.tags[2] > 8
	if s.env.files.len >= 1500 && !many_workers {
		c.instantiation_cache = mem.new_swiss_map_u64[mem.TypeId](4096)
		c.sig_inst_cache = mem.new_swiss_map_u64[mem.SignatureId](2048)
	} else {
		c.instantiation_cache = mem.new_swiss_map_u64[mem.TypeId](1024)
		c.sig_inst_cache = mem.new_swiss_map_u64[mem.SignatureId](512)
	}
	defer {
		if !isnil(s.sym_cache) && s.sym_cache.tags[0] != 0 {
			mut fptr := unsafe { &FactsInWork(voidptr(s.sym_cache.tags[0])) }
			fptr.leave(u64(worker_id + 1) << 40)
		}
		if s.trace_mem {
			stdatomic.add_u64(&s.w_sym_links, c.symbol_links.count())
			stdatomic.add_u64(&s.w_inst_cache, c.instantiation_cache.count())
			stdatomic.add_u64(&s.w_sig_cache, c.sig_inst_cache.count())
			stdatomic.add_u64(&s.w_prop_cache, c.object_prop_cache.count())
			stdatomic.add_u64(&s.w_node_types, c.fast_node_types.count())
			stdatomic.add_u64(&s.w_node_checks, c.node_checks.count())
			stdatomic.add_u64(&s.w_flow_caches, c.flow_ref_cache.count() + c.flow_assign_cache.count() + c.flow_state_entries.len)
			stdatomic.add_u64(&s.w_other_caches, c.resolved_call_sigs.count() + c.expanded_alias_cache.count() + c.base_constraint_cache.count() + c.evaluated_mapped_types.count() + c.has_tp_cache.count() + c.outer_tp_cache.count() + c.object_has_tp_cache.count() + c.object_free_tp_cache.count())
		}
		if !s.skip_teardown {
			c.free()
			$if !gcboehm ? {
				unsafe {
					free(c)
				}
			}
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(worker_id) {
			pw.worker_start_ns = prof_now_ns()
		}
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
				if s.has_release {
					stdatomic.add_u64(unsafe { s.in_flight + fidx }, 1)
				}
				tr := if s.queue.threads > 1 { s.tracker } else { unsafe { &FilePartTracker(nil) } }
				mut prof_f_t0 := u64(0)
				$if kestrel_prof ? {
					prof_f_t0 = prof_now_ns()
				}
				diags := c.check_source_file_with_tracker(fidx, worker_id, tr)
				$if kestrel_prof ? {
					if mut pw := prof_worker(worker_id) {
						pw.worker_files_checked++
						pw.worker_files_ns += prof_now_ns() - prof_f_t0
					}
				}
				_ = prof_f_t0
				s.outcomes[fidx] = FastFileOutcome{
					diags:         diags
					needs_recheck: c.rules.needs_recheck
				}
				if s.has_release {
					if stdatomic.sub_u64(unsafe { s.in_flight + fidx }, 1) == 0 {
						s.release_after_file_settled(fidx)
					}
				}
				done_cnt++
			}
			if done_cnt > 0 {
				s.queue.done_batch(&batch[0], done_cnt)
				bd := stdatomic.add_u64(&s.batches_done, 1)
				reclaim_mask := if many_workers { u64(31) } else { u64(63) }
				if (bd & reclaim_mask) == 0 {
					s.store.reclaim_retired()
					s.sym_cache.reclaim_retired()
				}
			}
			if many_workers {
				c.prune_caches_many_workers()
			} else {
				c.prune_caches(false)
			}
		} else if mut job := s.tracker.try_steal_stmts() {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_stmts_ok++
				}
			}
			stdatomic.add_u64(&s.parts_helped, 1)
			c.check_source_file_stolen(job.file_idx, mut job.slot, s.tracker)
		} else if mut cjob := s.tracker.try_steal_class_members() {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_class_ok++
				}
			}
			stdatomic.add_u64(&s.parts_helped, 1)
			c.check_class_members_stolen(mut cjob, s.tracker)
		} else if mut bjob := s.tracker.try_steal_block_stmts() {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_block_ok++
				}
			}
			stdatomic.add_u64(&s.parts_helped, 1)
			c.check_block_stmts_stolen(mut bjob, s.tracker)
		} else if mut djob := s.tracker.try_steal_deferred_nodes() {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_deferred_ok++
				}
			}
			stdatomic.add_u64(&s.parts_helped, 1)
			c.check_deferred_nodes_stolen(mut djob, s.tracker)
		} else {
			$if kestrel_prof ? {
				if mut pw := prof_worker(worker_id) {
					pw.steal_misses++
				}
			}
			break
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(worker_id) {
			pw.worker_end_ns = prof_now_ns()
		}
	}
}

fn (mut c Checker) prune_caches(single_threaded bool) {
	if single_threaded {
		if c.fast_node_types.count() > 131072 {
			c.fast_node_types.clear()
		}
		if c.node_types.len > 131072 {
			c.node_types.clear()
		}
		return
	}
	if c.fast_node_types.count() > 262144 {
		c.fast_node_types.clear()
	}
	if c.symbol_links.count() > 262144 {
		c.symbol_links.clear()
	}
	if c.instantiation_cache.count() > 262144 {
		c.instantiation_cache.clear()
	}
	if c.sig_inst_cache.count() > 131072 {
		c.sig_inst_cache.clear()
	}
	if c.flow_ref_cache.count() > 16384 {
		c.flow_ref_cache.clear()
	}
	if c.flow_assign_cache.count() > 16384 {
		c.flow_assign_cache.clear()
	}
	if c.resolved_call_sigs.count() > 32768 {
		c.resolved_call_sigs.clear()
	}
	if c.node_checks.count() > 32768 {
		c.node_checks.clear()
	}
	if c.base_rel_miss_cache.count() > 65536 {
		c.base_rel_miss_cache.clear()
	}
	if c.sig_rel_cache.count() > 65536 {
		c.sig_rel_cache.clear()
	}
	if c.object_prop_cache.count() > 65536 {
		c.object_prop_cache.clear()
	}
	if c.expanded_alias_cache.count() > 65536 {
		c.expanded_alias_cache.clear()
	}
	if c.evaluated_mapped_types.count() > 65536 {
		c.evaluated_mapped_types.clear()
	}
	if c.base_constraint_cache.count() > 65536 {
		c.base_constraint_cache.clear()
	}
	if c.object_has_tp_cache.count() > 65536 {
		c.object_has_tp_cache.clear()
	}
	if c.object_free_tp_cache.count() > 65536 {
		c.object_free_tp_cache.clear()
	}
	if c.alias_targets.count() > 32768 {
		c.alias_targets.clear()
	}
	if c.this_types.count() > 32768 {
		c.this_types.clear()
	}
	if c.type_variances.count() > 32768 {
		c.type_variances.clear()
	}
	if c.heritage_expr_types.count() > 16384 {
		c.heritage_expr_types.clear()
	}
	if c.heritage_clause_types.count() > 16384 {
		c.heritage_clause_types.clear()
	}
	if c.index_type_l1.count() > 32768 {
		c.index_type_l1.clear()
	}
	if c.indexed_access_l1.count() > 32768 {
		c.indexed_access_l1.clear()
	}
	if c.optional_types.count() > 32768 {
		c.optional_types.clear()
	}
	if c.outer_tp_cache.count() > 65536 {
		c.outer_tp_cache.clear()
	}
	if c.has_tp_cache.count() > 65536 {
		c.has_tp_cache.clear()
	}
	if c.retried_incomplete_members.count() > 16384 {
		c.retried_incomplete_members.clear()
	}
	if c.no_empty_single_base.count() > 16384 {
		c.no_empty_single_base.clear()
	}
	if c.jsx_ns_cache.count() > 8192 {
		c.jsx_ns_cache.clear()
	}
	if c.jsx_merged_props.count() > 8192 {
		c.jsx_merged_props.clear()
	}
	if c.jsx_intrinsic_cache.count() > 8192 {
		c.jsx_intrinsic_cache.clear()
	}
	if c.jsx_comp_props_cache.count() > 8192 {
		c.jsx_comp_props_cache.clear()
	}
	if c.jsx_attr_prop_cache.count() > 8192 {
		c.jsx_attr_prop_cache.clear()
	}
	if c.jsx_member_types.count() > 8192 {
		c.jsx_member_types.clear()
	}
	if c.cyclic_return_hit.count() > 8192 {
		c.cyclic_return_hit.clear()
	}
	if c.cyclic_fn_expr_hit.count() > 8192 {
		c.cyclic_fn_expr_hit.clear()
	}
	if c.flow_state_entries.len > 16384 {
		c.flow_state_map.clear()
		c.flow_state_entries.clear()
	}
	if c.lazy_props.len > 16384 {
		c.lazy_prop_map.clear()
		c.lazy_props.clear()
	}
	if c.tag_memo_entries.len > 16384 {
		c.tag_memo_map.clear()
		c.tag_memo_entries.clear()
	}
}

fn (mut c Checker) prune_caches_many_workers() {
	if c.fast_node_types.count() > 24576 {
		c.fast_node_types.clear()
	}
	if c.symbol_links.count() > 65536 {
		c.symbol_links.clear()
	}
	if c.instantiation_cache.count() > 65536 {
		c.instantiation_cache.clear()
	}
	if c.sig_inst_cache.count() > 32768 {
		c.sig_inst_cache.clear()
	}
	if c.flow_ref_cache.count() > 8192 {
		c.flow_ref_cache.clear()
	}
	if c.flow_assign_cache.count() > 8192 {
		c.flow_assign_cache.clear()
	}
	if c.resolved_call_sigs.count() > 16384 {
		c.resolved_call_sigs.clear()
	}
	if c.node_checks.count() > 16384 {
		c.node_checks.clear()
	}
	if c.base_rel_miss_cache.count() > 16384 {
		c.base_rel_miss_cache.clear()
	}
	if c.sig_rel_cache.count() > 16384 {
		c.sig_rel_cache.clear()
	}
	if c.object_prop_cache.count() > 16384 {
		c.object_prop_cache.clear()
	}
	if c.expanded_alias_cache.count() > 16384 {
		c.expanded_alias_cache.clear()
	}
	if c.evaluated_mapped_types.count() > 16384 {
		c.evaluated_mapped_types.clear()
	}
	if c.base_constraint_cache.count() > 16384 {
		c.base_constraint_cache.clear()
	}
	if c.object_has_tp_cache.count() > 16384 {
		c.object_has_tp_cache.clear()
	}
	if c.object_free_tp_cache.count() > 16384 {
		c.object_free_tp_cache.clear()
	}
	if c.alias_targets.count() > 16384 {
		c.alias_targets.clear()
	}
	if c.this_types.count() > 16384 {
		c.this_types.clear()
	}
	if c.type_variances.count() > 16384 {
		c.type_variances.clear()
	}
	if c.heritage_expr_types.count() > 8192 {
		c.heritage_expr_types.clear()
	}
	if c.heritage_clause_types.count() > 8192 {
		c.heritage_clause_types.clear()
	}
	if c.index_type_l1.count() > 8192 {
		c.index_type_l1.clear()
	}
	if c.indexed_access_l1.count() > 8192 {
		c.indexed_access_l1.clear()
	}
	if c.optional_types.count() > 8192 {
		c.optional_types.clear()
	}
	if c.outer_tp_cache.count() > 16384 {
		c.outer_tp_cache.clear()
	}
	if c.has_tp_cache.count() > 16384 {
		c.has_tp_cache.clear()
	}
	if c.retried_incomplete_members.count() > 8192 {
		c.retried_incomplete_members.clear()
	}
	if c.no_empty_single_base.count() > 8192 {
		c.no_empty_single_base.clear()
	}
	if c.jsx_ns_cache.count() > 4096 {
		c.jsx_ns_cache.clear()
	}
	if c.jsx_merged_props.count() > 4096 {
		c.jsx_merged_props.clear()
	}
	if c.jsx_intrinsic_cache.count() > 4096 {
		c.jsx_intrinsic_cache.clear()
	}
	if c.jsx_comp_props_cache.count() > 4096 {
		c.jsx_comp_props_cache.clear()
	}
	if c.jsx_attr_prop_cache.count() > 4096 {
		c.jsx_attr_prop_cache.clear()
	}
	if c.jsx_member_types.count() > 4096 {
		c.jsx_member_types.clear()
	}
	if c.cyclic_return_hit.count() > 4096 {
		c.cyclic_return_hit.clear()
	}
	if c.cyclic_fn_expr_hit.count() > 4096 {
		c.cyclic_fn_expr_hit.clear()
	}
	if c.flow_state_entries.len > 8192 {
		c.flow_state_map.clear()
		c.flow_state_entries.clear()
	}
	if c.lazy_props.len > 8192 {
		c.lazy_prop_map.clear()
		c.lazy_props.clear()
	}
	if c.tag_memo_entries.len > 8192 {
		c.tag_memo_map.clear()
		c.tag_memo_entries.clear()
	}
}
