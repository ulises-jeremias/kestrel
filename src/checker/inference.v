module checker

import ast
import binder
import diag
import math.bits
import mem

pub struct InferenceInfo {
pub mut:
	type_parameter      mem.TypeId
	candidates          []mem.TypeId
	contra_candidates   []mem.TypeId
	fallback_candidates []mem.TypeId
	inferred_type       mem.TypeId
	is_fixed            bool
	is_const            bool
	keep_literals       bool
	has_constraint      bool
	constraint          mem.TypeId
	default_type        mem.TypeId
}

struct InferMemoDelta {
	tp_idx u16
	bucket u8
	ty     mem.TypeId
}

struct InferMemoEntry {
	source      mem.TypeId
	target      mem.TypeId
	tag         u32
	delta_start u32
	delta_len   u16
	tp_sig      u64
}

struct InferVisitedSlot {
mut:
	key u64
	gen u32
	tag u32
}

pub struct InferenceContext {
pub mut:
	inferences            []InferenceInfo
	inferences_hi         int
	arena                 mem.ScratchArena
	scratch_arena         mem.ScratchArena
	mapper                MapperId
	erased_mapper         MapperId
	blocked               bool
	skip_identical        bool
	visited_pos           mem.FlatMapU64[u32]
	visited_neg           mem.FlatMapU64[u32]
	visited_pos_open      []InferVisitedSlot
	visited_neg_open      []InferVisitedSlot
	visited_pos_open_gen  u32
	visited_neg_open_gen  u32
	visited_pos_open_cnt  u16
	visited_neg_open_cnt  u16
	visited_pos_few       u64
	visited_neg_few       u64
	visited_pos_keys      [6]u64
	visited_neg_keys      [6]u64
	visited_pos_tags      [6]u32
	visited_neg_tags      [6]u32
	visited_pos_small_len u8
	visited_neg_small_len u8
	has_tp_cache          mem.FlatMapU64[u8]
	has_tp_fast           []u64
	has_tp_gen            u32 = 1
	tp_seen               mem.FlatMapU64[u8]
	tp_seen_small         [16]mem.TypeId
	tp_seen_small_len     int
	tp_seen_cycle         bool
	tp_seen_any_tp        bool
	skip_unrel_seq        u32
	unrelated_gen         u32
	visited_pos_buf_idx   i8 = -1
	visited_neg_buf_idx   i8 = -1
	is_managed            bool
	memo_entries          []InferMemoEntry
	memo_deltas           []InferMemoDelta
	memo_gen              u32
	memo_delta_gen        u32
	memo_steps            u32
	memo_walk_seq         u32
	memo_cur_tag          u32
	memo_recording        bool
	memo_ext_hit          bool
	memo_param_hit        bool
	memo_depth_capped     bool
	memo_start_depth      u8
	memo_max_depth        u8
	has_any_candidate     bool
	sw_active             bool
	sw_recording          bool
	sw_found_tp           bool
	sw_non_same_repeat    bool
	sw_is_same            bool
	sw_walk_idx           i8 = -1
	sw_passed             u32
	sw_next_start         u32
	sw_next_end           u32
	tp_bloom_mask         u64
	tp_sig                u64
}

@[inline]
fn compute_tp_bloom_mask(type_params []mem.TypeId) u64 {
	mut m := u64(0)
	for tp in type_params {
		m |= u64(1) << (u32(tp) & 63)
	}
	return m
}

@[inline]
fn compute_tp_sig(type_params []mem.TypeId) u64 {
	n := type_params.len
	if n == 1 {
		return (u64(1) << 56) | u64(u32(type_params[0]))
	}
	mut h := u64(n) * u64(0x9e37_79b9_7f4a_7c15)
	for tp in type_params {
		h = (h ^ u64(u32(tp))) * u64(0xbf58_476d_1ce4_e5b9)
		h ^= h >> 27
	}
	return (u64(u8(n)) << 56) | (h & u64(0x00ff_ffff_ffff_ffff))
}

const inf_memo_cache_size = 256
const inf_memo_cache_mask = u32(255)
const inf_memo_min_steps = u32(6)
const inf_memo_overflow_min_steps = u32(12)
const inf_memo_max_deltas_per_walk = 32
const inf_memo_max_deltas_total = 8192

const wim_slots = 4096
const wim_bucket_mask = u64((wim_slots >> 1) - 1)
const wim_max_deltas = 65536
const wim_max_keys_u32 = 131072
const wim_max_deltas_per_walk = 48
const wim_max_prior_cands = 24
const wim_min_steps = u32(3)
// Gate long_targets marking at 16 infer_types steps (matching tsrs infermemo.rs MIN_STEPS=16):
// marking at 3 steps saturated the 16 Kbit Bloom filter to 48.6% fill (41.2% false positives)
// on t3-server ST and churned 6x-20x extra short targets on t3-web/sentry/vscode.
const wim_lt_min_steps = u32(16)
const wim_visited_pool_cap = 32
const wim_visited_init_slots = 128
const wim_unrelated_slots = 1024
const wim_unrelated_mask = u32(1023)
const sw_seen_rotate_limit = u16(2048)
const wim_call_cache_pool_cap = 8
const wim_call_cache_init_cap = 32
const wim_sw_slots = 8
const wim_sw_max_visits = 4096
const wim_sw_max_calls = 16384
const sw_gen_step = u32(1) << 20
const wim_ctx_prop_buckets = 512
const wim_ctx_prop_bucket_mask = u64(wim_ctx_prop_buckets - 1)
const wim_ctx_prop_slots = wim_ctx_prop_buckets * 2 // 1024 slots * 16B = 16KB (lazy)

struct CtxPropCacheEntry {
mut:
	key u64
	val u32 // 0 = empty, 1 = nil_type_id, else u32(TypeId) + 1
}

struct SwVisit {
mut:
	source mem.TypeId
	target mem.TypeId
	meta   u32 // bit 0: contra; bit 1: is_same; bit 2: closed
	end    u32 // visits.len at close
	calls  u32 // offset in calls[] if !is_same
}

struct SwHashSlot {
mut:
	visit u32
	tag   u32
}

struct SwLastWalk {
mut:
	source         mem.TypeId
	target         mem.TypeId
	tp_sig         u64
	fixed_sig      u64
	meta           u8 // bit 0: contra; bit 1: skip_identical; bit 2: valid
	stamp          u64
	root_calls_off u32
	few            u64
	visits         &SwVisit = unsafe { nil }
	visits_len     int
	visits_cap     int
	calls          &u32 = unsafe { nil }
	calls_len      int
	calls_cap      int
	slots          &SwHashSlot = unsafe { nil }
	slots_len      int
	slots_mask     u32
	slots_gen      u32
}

struct WorkerVisitedSlotBuf {
mut:
	slots &InferVisitedSlot = unsafe { nil }
	len   int
	gen   u32
}

struct WorkerUnrelatedSlot {
mut:
	key  u64
	tag  u64
	meta u64
}

struct WorkerCallCacheBuf {
mut:
	ptr &CallArgCacheEntry = unsafe { nil }
	cap int
}

struct WorkerInferMemoSlot {
mut:
	source      mem.TypeId
	target      mem.TypeId
	tp0         mem.TypeId
	tp1         mem.TypeId
	key_hash    u64
	meta        u32 // bit 31: valid; 0..3: tp_len(1..8); 4: contra; 5: skip_id; 6: has_prior; 7: depth_capped; 8..15: fixed_mask; 16..23: max_rel_depth; 24..27: start_depth
	key_start   u32
	key_len     u16
	delta_start u32
	delta_len   u16
}

struct WorkerInferMemo {
mut:
	slots               &WorkerInferMemoSlot = unsafe { nil }
	deltas              &InferMemoDelta      = unsafe { nil }
	key_pool            &u32                 = unsafe { nil }
	deltas_len          u32
	key_pool_len        u32
	key_scratch_len     u8
	key_scratch         [128]u32
	long_targets        [256]u64
	sw_seen             [2][256]u64
	sw_seen_active      u8
	sw_seen_count       u16
	visited_pool        [32]WorkerVisitedSlotBuf
	visited_in_use      u32
	unrelated_slots     &WorkerUnrelatedSlot = unsafe { nil }
	unrelated_gen_seq   u32
	ctx_prop_slots      &CtxPropCacheEntry   = unsafe { nil }
	call_cache_pool     [8]WorkerCallCacheBuf
	call_cache_pool_len u8
	sw_walks            [8]SwLastWalk
	sw_rec              SwLastWalk
	sw_open             &u32 = unsafe { nil }
	sw_open_len         int
	sw_open_cap         int
	sw_stamp            u64
	sw_pinned_mask      u8
	sw_busy             bool
}

fn free_worker_infer_memo(m &WorkerInferMemo) {
	if isnil(m) {
		return
	}
	mut mm := unsafe { m }
	if !isnil(mm.slots) {
		mem.free_noscan(mm.slots)
		mm.slots = unsafe { nil }
	}
	if !isnil(mm.deltas) {
		mem.free_noscan(mm.deltas)
		mm.deltas = unsafe { nil }
	}
	if !isnil(mm.key_pool) {
		mem.free_noscan(mm.key_pool)
		mm.key_pool = unsafe { nil }
	}
	for i in 0 .. wim_visited_pool_cap {
		if !isnil(mm.visited_pool[i].slots) {
			mem.free_noscan(mm.visited_pool[i].slots)
			mm.visited_pool[i].slots = unsafe { nil }
		}
	}
	if !isnil(mm.unrelated_slots) {
		mem.free_noscan(mm.unrelated_slots)
		mm.unrelated_slots = unsafe { nil }
	}
	if !isnil(mm.ctx_prop_slots) {
		mem.free_noscan(mm.ctx_prop_slots)
		mm.ctx_prop_slots = unsafe { nil }
	}
	for i in 0 .. int(mm.call_cache_pool_len) {
		if !isnil(mm.call_cache_pool[i].ptr) {
			mem.free_noscan(mm.call_cache_pool[i].ptr)
			mm.call_cache_pool[i].ptr = unsafe { nil }
		}
	}
	for i in 0 .. wim_sw_slots {
		free_sw_last_walk(mut mm.sw_walks[i])
	}
	free_sw_last_walk(mut mm.sw_rec)
	if !isnil(mm.sw_open) {
		mem.free_noscan(mm.sw_open)
		mm.sw_open = unsafe { nil }
	}
	mem.free_noscan(m)
}

fn free_sw_last_walk(mut w SwLastWalk) {
	if !isnil(w.visits) {
		mem.free_noscan(w.visits)
		w.visits = unsafe { nil }
	}
	if !isnil(w.calls) {
		mem.free_noscan(w.calls)
		w.calls = unsafe { nil }
	}
	if !isnil(w.slots) {
		mem.free_noscan(w.slots)
		w.slots = unsafe { nil }
	}
}

@[noinline]
fn (mut c Checker) ensure_worker_infer_memo_slow(mut wa RelWorkerArenas) &WorkerInferMemo {
	mut m := mem.alloc_noscan_item[WorkerInferMemo]()
	m.slots = mem.alloc_noscan_array[WorkerInferMemoSlot](wim_slots)
	m.deltas = mem.alloc_noscan_array[InferMemoDelta](wim_max_deltas)
	m.key_pool = mem.alloc_noscan_array[u32](wim_max_keys_u32)
	m.unrelated_slots = mem.alloc_noscan_array[WorkerUnrelatedSlot](wim_unrelated_slots)
	m.unrelated_gen_seq = 1
	wa.infer_memo = m
	return m
}

@[inline]
fn (mut c Checker) ensure_worker_infer_memo() &WorkerInferMemo {
	mut wa := c.relations[0].ensure_worker_rel_arenas_ptr()
	if _likely_(!isnil(wa.infer_memo)) {
		return wa.infer_memo
	}
	return c.ensure_worker_infer_memo_slow(mut wa)
}

@[inline]
fn wim_long_target_has(m &WorkerInferMemo, target mem.TypeId) bool {
	h := fast_mix64(u64(u32(target)))
	w1 := (h >> 6) & 255
	b1 := u64(1) << (h & 63)
	if (m.long_targets[w1] & b1) == 0 {
		return false
	}
	w2 := (h >> 18) & 255
	b2 := u64(1) << ((h >> 12) & 63)
	return (m.long_targets[w2] & b2) != 0
}

@[inline]
fn wim_long_target_set(mut m WorkerInferMemo, target mem.TypeId) {
	h := fast_mix64(u64(u32(target)))
	w1 := (h >> 6) & 255
	b1 := u64(1) << (h & 63)
	w2 := (h >> 18) & 255
	b2 := u64(1) << ((h >> 12) & 63)
	m.long_targets[w1] |= b1
	m.long_targets[w2] |= b2
}

@[direct_array_access; inline]
fn inf_memo_slot(source mem.TypeId, target mem.TypeId) u32 {
	mut h := u64(source) * u64(0x9e37_79b9_7f4a_7c15) ^ (u64(target) * u64(0xbf58_476d_1ce4_e5b9))
	h ^= h >> 30
	return u32(h) & inf_memo_cache_mask
}

@[direct_array_access; inline]
fn (mut ctx InferenceContext) memo_tag_for(c &Checker, contravariant bool, has_prior bool) u32 {
	if ctx.memo_gen == 0 {
		ctx.memo_gen = 1
	}
	if ctx.memo_delta_gen == 0 {
		ctx.memo_delta_gen = 1
	}
	mut fixed_mask := u32(0)
	limit := if ctx.inferences.len < 16 { ctx.inferences.len } else { 16 }
	for i in 0 .. limit {
		if ctx.inferences[i].is_fixed {
			fixed_mask |= u32(1) << i
		}
	}
	gen_part := if has_prior {
		(ctx.memo_gen * u32(0x9e37_79b1)) ^ (ctx.memo_delta_gen * u32(0x85eb_ca6b)) ^ u32(0x2000_0000)
	} else {
		ctx.memo_delta_gen * u32(0x85eb_ca6b)
	}
	mut mix := gen_part ^ (u32(c.rules.cycle_seq) << 16) ^ (u32(c.def_cycle_seq) << 8) ^ u32(c.rules.limit_seq) ^ (fixed_mask << 4)
	if contravariant {
		mix ^= u32(0x8000_0000)
	}
	if ctx.skip_identical {
		mix ^= u32(0x4000_0000)
	}
	return if mix == 0 { u32(1) } else { mix }
}

@[inline]
fn (mut ctx InferenceContext) ensure_arena_ptr() &mem.ScratchArena {
	if _unlikely_(ctx.arena.capacity_bytes() == 0) {
		ctx.arena = mem.new_scratch_arena(8192)
	}
	return unsafe { &ctx.arena }
}

@[inline]
fn (mut ctx InferenceContext) ensure_scratch_arena_ptr() &mem.ScratchArena {
	if _unlikely_(ctx.scratch_arena.capacity_bytes() == 0) {
		ctx.scratch_arena = mem.new_scratch_arena(4096)
	}
	return unsafe { &ctx.scratch_arena }
}

@[inline]
fn inf_scratch_alloc_zeroed[T](mut a mem.ScratchArena, n int) []T {
	c := if n <= 0 { 1 } else { n }
	ptr := a.alloc_zeroed(u64(c) * u64(sizeof(T)), 8)
	return unsafe {
		array{
			data:         ptr
			len:          n
			cap:          c
			element_size: int(sizeof(T))
			flags:        .noscan_data | .nofree | .nogrow
		}
	}
}

@[inline]
fn inf_scratch_alloc_empty[T](mut a mem.ScratchArena, cap int) []T {
	c := if cap < 8 { 8 } else { cap }
	ptr := a.alloc_raw(u64(c) * u64(sizeof(T)), 8)
	return unsafe {
		array{
			data:         ptr
			len:          0
			cap:          c
			element_size: int(sizeof(T))
			flags:        .noscan_data | .nofree | .nogrow
		}
	}
}

@[inline]
fn inf_scratch_push[T](mut arr []T, mut a mem.ScratchArena, v T) {
	if _likely_(arr.len < arr.cap) {
		unsafe {
			(&T(arr.data))[arr.len] = v
			arr.len++
		}
		return
	}
	mut new_cap := if arr.cap > 0 { arr.cap * 2 } else { 8 }
	ptr := a.alloc_raw(u64(new_cap) * u64(sizeof(T)), 8)
	if arr.len > 0 && !isnil(arr.data) {
		unsafe {
			C.memcpy(ptr, arr.data, u64(arr.len) * u64(sizeof(T)))
		}
	}
	unsafe {
		(&T(ptr))[arr.len] = v
		arr = array{
			data:         ptr
			len:          arr.len + 1
			cap:          new_cap
			element_size: int(sizeof(T))
			flags:        .noscan_data | .nofree | .nogrow
		}
	}
}

@[inline]
fn inf_arena_push_type_id(mut arr []mem.TypeId, mut a mem.ScratchArena, v mem.TypeId) {
	if _likely_(arr.len < arr.cap) {
		unsafe {
			(&mem.TypeId(arr.data))[arr.len] = v
			arr.len++
		}
		return
	}
	mut new_cap := if arr.cap > 0 { arr.cap * 2 } else { 8 }
	ptr := a.alloc_raw(u64(new_cap) * u64(sizeof(mem.TypeId)), 8)
	if arr.len > 0 && !isnil(arr.data) {
		unsafe {
			C.memcpy(ptr, arr.data, u64(arr.len) * u64(sizeof(mem.TypeId)))
		}
	}
	unsafe {
		(&mem.TypeId(ptr))[arr.len] = v
		arr = array{
			data:         ptr
			len:          arr.len + 1
			cap:          new_cap
			element_size: int(sizeof(mem.TypeId))
			flags:        .noscan_data | .nofree | .nogrow
		}
	}
}

fn inf_arena_extend_type_ids(mut dst []mem.TypeId, mut a mem.ScratchArena, src []mem.TypeId) {
	if src.len == 0 {
		return
	}
	need := dst.len + src.len
	if need > dst.cap {
		mut new_cap := if dst.cap > 0 { dst.cap * 2 } else { 8 }
		for new_cap < need {
			new_cap *= 2
		}
		ptr := a.alloc_raw(u64(new_cap) * u64(sizeof(mem.TypeId)), 8)
		if dst.len > 0 && !isnil(dst.data) {
			unsafe {
				C.memcpy(ptr, dst.data, u64(dst.len) * u64(sizeof(mem.TypeId)))
			}
		}
		unsafe {
			dst = array{
				data:         ptr
				len:          dst.len
				cap:          new_cap
				element_size: int(sizeof(mem.TypeId))
				flags:        .noscan_data | .nofree | .nogrow
			}
		}
	}
	unsafe {
		C.memcpy(&mem.TypeId(dst.data) + dst.len, src.data, u64(src.len) * u64(sizeof(mem.TypeId)))
		dst.len += src.len
	}
}

@[inline]
fn inf_arena_push_delta(mut arr []InferMemoDelta, mut a mem.ScratchArena, d InferMemoDelta) {
	if _likely_(arr.len < arr.cap) {
		unsafe {
			(&InferMemoDelta(arr.data))[arr.len] = d
			arr.len++
		}
		return
	}
	mut new_cap := if arr.cap > 0 { arr.cap * 2 } else { 32 }
	ptr := a.alloc_raw(u64(new_cap) * u64(sizeof(InferMemoDelta)), 8)
	if arr.len > 0 && !isnil(arr.data) {
		unsafe {
			C.memcpy(ptr, arr.data, u64(arr.len) * u64(sizeof(InferMemoDelta)))
		}
	}
	unsafe {
		(&InferMemoDelta(ptr))[arr.len] = d
		arr = array{
			data:         ptr
			len:          arr.len + 1
			cap:          new_cap
			element_size: int(sizeof(InferMemoDelta))
			flags:        .noscan_data | .nofree | .nogrow
		}
	}
}

@[direct_array_access; inline]
fn inf_arr_contains_type_id(arr []mem.TypeId, target mem.TypeId) bool {
	n := arr.len
	p := unsafe { &u32(arr.data) }
	t := u32(target)
	mut i := 0
	for i + 8 <= n {
		mut hit := u32(0)
		unsafe {
			hit |= (if p[i] == t { u32(1) } else { u32(0) }) | (if p[i + 1] == t {
				u32(1)
			} else {
				u32(0)
			}) | (if p[i + 2] == t { u32(1) } else { u32(0) }) | (if p[i + 3] == t {
				u32(1)
			} else {
				u32(0)
			})
			hit |= (if p[i + 4] == t { u32(1) } else { u32(0) }) | (if p[i + 5] == t {
				u32(1)
			} else {
				u32(0)
			}) | (if p[i + 6] == t { u32(1) } else { u32(0) }) | (if p[i + 7] == t {
				u32(1)
			} else {
				u32(0)
			})
		}
		if hit != 0 {
			return true
		}
		i += 8
	}
	for i < n {
		if unsafe { p[i] } == t {
			return true
		}
		i++
	}
	return false
}

@[direct_array_access; noinline]
fn (mut ctx InferenceContext) add_candidate_slow(idx int, cand mem.TypeId, contra bool) {
	if contra {
		mut arr := unsafe { &ctx.inferences[idx].contra_candidates }
		if arr.len == 0 || !inf_arr_contains_type_id(unsafe { *arr }, cand) {
			if _likely_(arr.len < arr.cap) {
				unsafe {
					(&mem.TypeId(arr.data))[arr.len] = cand
					arr.len++
				}
				return
			}
			mut a := ctx.ensure_arena_ptr()
			inf_arena_push_type_id(mut ctx.inferences[idx].contra_candidates, mut a, cand)
		} else if _unlikely_(ctx.memo_recording) {
			ctx.memo_ext_hit = true
		}
	} else {
		mut arr := unsafe { &ctx.inferences[idx].candidates }
		if arr.len == 0 || !inf_arr_contains_type_id(unsafe { *arr }, cand) {
			if _likely_(arr.len < arr.cap) {
				unsafe {
					(&mem.TypeId(arr.data))[arr.len] = cand
					arr.len++
				}
				return
			}
			mut a := ctx.ensure_arena_ptr()
			inf_arena_push_type_id(mut ctx.inferences[idx].candidates, mut a, cand)
		} else if _unlikely_(ctx.memo_recording) {
			ctx.memo_ext_hit = true
		}
	}
}

@[direct_array_access; inline]
fn (mut ctx InferenceContext) add_candidate(idx int, cand mem.TypeId, contra bool) {
	ctx.memo_param_hit = true
	ctx.has_any_candidate = true
	if !contra {
		inf := &ctx.inferences[idx]
		if inf.candidates.len == 0 && inf.candidates.cap > 0 && inf.candidates.offset == 0 {
			unsafe {
				(&mem.TypeId(inf.candidates.data))[0] = cand
				ctx.inferences[idx].candidates.len = 1
			}
			return
		}
		if inf.candidates.len == 1 && unsafe { (&mem.TypeId(inf.candidates.data))[0] } == cand {
			if _unlikely_(ctx.memo_recording) {
				ctx.memo_ext_hit = true
			}
			return
		}
	}
	ctx.add_candidate_slow(idx, cand, contra)
}

@[direct_array_access; noinline]
fn (mut ctx InferenceContext) add_fallback_candidate_slow(idx int, cand mem.TypeId) {
	mut arr := unsafe { &ctx.inferences[idx].fallback_candidates }
	if arr.len == 0 || !inf_arr_contains_type_id(unsafe { *arr }, cand) {
		if _likely_(arr.len < arr.cap) {
			unsafe {
				(&mem.TypeId(arr.data))[arr.len] = cand
				arr.len++
			}
			return
		}
		mut a := ctx.ensure_arena_ptr()
		inf_arena_push_type_id(mut ctx.inferences[idx].fallback_candidates, mut a, cand)
	} else if _unlikely_(ctx.memo_recording) {
		ctx.memo_ext_hit = true
	}
}

@[direct_array_access; inline]
fn (mut ctx InferenceContext) add_fallback_candidate(idx int, cand mem.TypeId) {
	ctx.memo_param_hit = true
	ctx.has_any_candidate = true
	if idx >= 0 && !ctx.inferences[idx].is_fixed {
		inf := &ctx.inferences[idx]
		if inf.fallback_candidates.len == 0 && inf.fallback_candidates.cap > 0
			&& inf.fallback_candidates.offset == 0 {
			unsafe {
				(&mem.TypeId(inf.fallback_candidates.data))[0] = cand
				ctx.inferences[idx].fallback_candidates.len = 1
			}
			return
		}
		if inf.fallback_candidates.len == 1
			&& unsafe { (&mem.TypeId(inf.fallback_candidates.data))[0] } == cand {
			if _unlikely_(ctx.memo_recording) {
				ctx.memo_ext_hit = true
			}
			return
		}
		ctx.add_fallback_candidate_slow(idx, cand)
	}
}

@[direct_array_access]
fn (mut ctx InferenceContext) replay_memo_entry(entry InferMemoEntry) {
	ctx.memo_param_hit = true
	ctx.has_any_candidate = true
	start := int(entry.delta_start)
	end := start + int(entry.delta_len)
	for i in start .. end {
		d := ctx.memo_deltas[i]
		idx := int(d.tp_idx)
		if idx < ctx.inferences.len && !ctx.inferences[idx].is_fixed {
			match d.bucket {
				0 {
					if !arr_contains_type_id(ctx.inferences[idx].candidates, d.ty) {
						if _likely_(ctx.inferences[idx].candidates.len < ctx.inferences[idx].candidates.cap) {
							unsafe {
								(&mem.TypeId(ctx.inferences[idx].candidates.data))[ctx.inferences[idx].candidates.len] = d.ty
								ctx.inferences[idx].candidates.len++
							}
						} else {
							mut a := ctx.ensure_arena_ptr()
							inf_arena_push_type_id(mut ctx.inferences[idx].candidates,
								mut a, d.ty)
						}
					}
				}
				1 {
					if !arr_contains_type_id(ctx.inferences[idx].contra_candidates, d.ty) {
						if _likely_(ctx.inferences[idx].contra_candidates.len < ctx.inferences[idx].contra_candidates.cap) {
							unsafe {
								(&mem.TypeId(ctx.inferences[idx].contra_candidates.data))[ctx.inferences[idx].contra_candidates.len] = d.ty
								ctx.inferences[idx].contra_candidates.len++
							}
						} else {
							mut a := ctx.ensure_arena_ptr()
							inf_arena_push_type_id(mut ctx.inferences[idx].contra_candidates,
								mut a, d.ty)
						}
					}
				}
				else {
					if !arr_contains_type_id(ctx.inferences[idx].fallback_candidates, d.ty) {
						if _likely_(ctx.inferences[idx].fallback_candidates.len < ctx.inferences[idx].fallback_candidates.cap) {
							unsafe {
								(&mem.TypeId(ctx.inferences[idx].fallback_candidates.data))[ctx.inferences[idx].fallback_candidates.len] = d.ty
								ctx.inferences[idx].fallback_candidates.len++
							}
						} else {
							mut a := ctx.ensure_arena_ptr()
							inf_arena_push_type_id(mut ctx.inferences[idx].fallback_candidates,
								mut a, d.ty)
						}
					}
				}
			}
		}
	}
}

@[direct_array_access; inline]
fn inf_unrelated_slot(pair u64) u32 {
	mut h := pair ^ (pair >> 33)
	h *= u64(0xff51_afd7_ed55_8ccd)
	h ^= h >> 33
	return u32(h) & wim_unrelated_mask
}

@[noinline]
fn (mut c Checker) reset_unrelated_slots_slow(mut m WorkerInferMemo) u32 {
	m.unrelated_gen_seq = 1
	if !isnil(m.unrelated_slots) {
		unsafe {
			vmemset(m.unrelated_slots, 0, wim_unrelated_slots * int(sizeof(WorkerUnrelatedSlot)))
		}
	}
	return 1
}

@[inline]
fn (mut c Checker) alloc_unrelated_gen_fast() u32 {
	if _unlikely_(c.relations.len == 0) {
		return 1
	}
	mut m := c.ensure_worker_infer_memo()
	m.unrelated_gen_seq++
	if _unlikely_(m.unrelated_gen_seq == 0) {
		return c.reset_unrelated_slots_slow(mut m)
	}
	return m.unrelated_gen_seq
}

@[direct_array_access; inline]
fn (c &Checker) unrelated_gen_tag(mut ctx InferenceContext, contravariant bool) (u64, u64) {
	if ctx.inferences.len == 0 || c.rules.cycle_seq >= u32(0x4000_0000)
		|| c.def_cycle_seq >= u32(2048) || c.rules.limit_seq >= u32(2048) {
		return 0, 0
	}
	mut fm := u32(0)
	limit := if ctx.inferences.len < 8 { ctx.inferences.len } else { 8 }
	for i in 0 .. limit {
		if ctx.inferences[i].is_fixed {
			fm |= u32(1) << i
		}
	}
	if ctx.inferences.len > 8 {
		for i in 8 .. ctx.inferences.len {
			if ctx.inferences[i].is_fixed {
				return 0, 0
			}
		}
	}
	tp_mode := ctx.inferences.len <= 2
	if !tp_mode && ctx.unrelated_gen == 0 {
		ctx.unrelated_gen = 1
	}
	mut tag := (u64(1) << 63) | (if tp_mode { u64(1) << 62 } else { u64(0) }) | ((u64(c.rules.cycle_seq) & u64(0x3fff_ffff)) << 32) | ((u64(c.def_cycle_seq) & u64(0x7ff)) << 21) | ((u64(c.rules.limit_seq) & u64(0x7ff)) << 10) | (u64(fm & 0xff) << 2)
	if contravariant {
		tag |= u64(1)
	}
	if ctx.skip_identical {
		tag |= u64(2)
	}
	meta := if tp_mode {
		tp0 := u64(u32(ctx.inferences[0].type_parameter))
		tp1 := if ctx.inferences.len == 2 {
			u64(u32(ctx.inferences[1].type_parameter))
		} else {
			u64(0)
		}
		(tp1 << 32) | tp0
	} else {
		u64(ctx.unrelated_gen)
	}
	return tag, meta
}

@[direct_array_access; inline]
fn (mut c Checker) is_definitely_unrelated(source mem.TypeId, target mem.TypeId, tag u64, meta u64) bool {
	if tag == 0 || _unlikely_(c.relations.len == 0) {
		return false
	}
	m := c.ensure_worker_infer_memo()
	if isnil(m.unrelated_slots) {
		return false
	}
	key := (u64(source) << 32) | u64(target)
	s := unsafe { &m.unrelated_slots[inf_unrelated_slot(key ^ meta)] }
	return s.key == key && s.tag == tag && s.meta == meta
}

@[direct_array_access; noinline]
fn (mut c Checker) mark_definitely_unrelated(source mem.TypeId, target mem.TypeId, tag u64, meta u64) {
	if tag == 0 || _unlikely_(c.relations.len == 0) {
		return
	}
	m := c.ensure_worker_infer_memo()
	if isnil(m.unrelated_slots) {
		return
	}
	key := (u64(source) << 32) | u64(target)
	mut s := unsafe { &m.unrelated_slots[inf_unrelated_slot(key ^ meta)] }
	s.key = key
	s.tag = tag
	s.meta = meta
}

pub fn (mut ctx InferenceContext) free() {
	ctx.visited_pos.free()
	ctx.visited_neg.free()
	ctx.has_tp_cache.free()
	ctx.tp_seen.free()
	unsafe {
		if ctx.visited_pos_buf_idx < 0 {
			ctx.visited_pos_open.free()
		}
		if ctx.visited_neg_buf_idx < 0 {
			ctx.visited_neg_open.free()
		}
		ctx.has_tp_fast.free()
		ctx.memo_entries.free()
		ctx.memo_deltas.free()
		hi := if ctx.inferences_hi > ctx.inferences.len {
			ctx.inferences_hi
		} else {
			ctx.inferences.len
		}
		if hi > ctx.inferences.len && hi <= ctx.inferences.cap {
			ctx.inferences.len = hi
		}
		for mut inf in ctx.inferences {
			inf.candidates.free()
			inf.contra_candidates.free()
			inf.fallback_candidates.free()
		}
		ctx.inferences.free()
	}
	ctx.arena.free()
	ctx.scratch_arena.free()
}

@[noinline]
fn (mut cc CallArgCache) free() {
	unsafe {
		for mut e in cc.entries {
			if e.fn_param_types.cap > 0 {
				e.fn_param_types.free()
			}
			if e.diags.cap > 0 {
				e.diags.free()
			}
		}
		cc.entries.free()
	}
}

@[inline; unsafe]
fn (mut c Checker) acquire_call_arg_cache(args []mem.NodeId, can_rollback bool) (CallArgCache, &CallArgCacheEntry) {
	if _unlikely_(c.relations.len == 0) {
		return CallArgCache{
			args:         args
			can_rollback: can_rollback
		}, unsafe { &CallArgCacheEntry(nil) }
	}
	$if gcboehm ? {
		// CallArgCacheEntry holds GC-managed slices (diags, fn_param_types);
		// keep the backing buffer GC-scanned and out of the unmanaged noscan pool.
		return CallArgCache{
			args:         args
			entries:      []CallArgCacheEntry{cap: wim_call_cache_init_cap}
			can_rollback: can_rollback
		}, unsafe { &CallArgCacheEntry(nil) }
	} $else {
		mut m := c.ensure_worker_infer_memo()
		mut ptr := unsafe { &CallArgCacheEntry(nil) }
		if m.call_cache_pool_len > 0 {
			m.call_cache_pool_len--
			ptr = m.call_cache_pool[m.call_cache_pool_len].ptr
			m.call_cache_pool[m.call_cache_pool_len].ptr = unsafe { nil }
		} else {
			ptr = mem.alloc_noscan_array[CallArgCacheEntry](wim_call_cache_init_cap)
		}
		entries := unsafe {
			array{
				data:         ptr
				len:          0
				cap:          wim_call_cache_init_cap
				element_size: int(sizeof(CallArgCacheEntry))
				flags:        .noscan_data | .nofree
			}
		}
		return CallArgCache{
			args:         args
			entries:      entries
			can_rollback: can_rollback
		}, ptr
	}
}

@[inline]
fn (mut c Checker) release_call_arg_cache(mut cc CallArgCache, orig_ptr &CallArgCacheEntry) {
	$if gcboehm ? {
		cc.free()
		cc.entries = empty_view[CallArgCacheEntry]()
		return
	} $else {
		if isnil(orig_ptr) {
			cc.free()
			return
		}
		n := cc.entries.len
		unsafe {
			for i in 0 .. n {
				mut e := &cc.entries[i]
				if e.fn_param_types.cap > 0 {
					e.fn_param_types.free()
				}
				if e.diags.cap > 0 {
					e.diags.free()
				}
			}
			if cc.entries.data == orig_ptr {
				if n > 0 {
					vmemset(orig_ptr, 0, n * int(sizeof(CallArgCacheEntry)))
				}
			} else {
				cc.entries.free()
			}
		}
		cc.entries = empty_view[CallArgCacheEntry]()
		mut m := c.ensure_worker_infer_memo()
		if int(m.call_cache_pool_len) < wim_call_cache_pool_cap {
			unsafe {
				m.call_cache_pool[m.call_cache_pool_len] = WorkerCallCacheBuf{
					ptr: orig_ptr
					cap: wim_call_cache_init_cap
				}
			}
			m.call_cache_pool_len++
		} else {
			mem.free_noscan(orig_ptr)
		}
	}
}

@[direct_array_access; noinline]
pub fn (mut c Checker) create_inference_context_ptr(type_params []mem.TypeId) &InferenceContext {
	mut infos := []InferenceInfo{len: type_params.len}
	for i, tp in type_params {
		td := c.store.get(tp)
		con := c.get_constraint_of_type_parameter(tp)
		infos[i].type_parameter = tp
		infos[i].has_constraint = con != mem.nil_type_id
		infos[i].constraint = con
		infos[i].default_type = td.type1
		infos[i].is_const = (td.extra_u8 & 2) != 0
	}
	return &InferenceContext{
		inferences:     infos
		skip_identical: true
		unrelated_gen:  c.alloc_unrelated_gen_fast()
		is_managed:     true
		memo_gen:       1
		memo_delta_gen: 1
		// Overflow contexts still share WorkerInferMemo and SecondWalk (zero per-ctx memo allocs);
		// start at 1 so deep chains past inf_ctx_pool[6] record instead of staying disabled at max sentinel.
		memo_walk_seq:  1
		tp_bloom_mask:  compute_tp_bloom_mask(type_params)
		tp_sig:         compute_tp_sig(type_params)
	}
}

fn (mut c Checker) init_pooled_inference_context(mut ctx InferenceContext, type_params []mem.TypeId, cache_hit bool) {
	ctx.mapper = nil_mapper_id
	if !cache_hit {
		ctx.erased_mapper = nil_mapper_id
	}
	ctx.blocked = false
	ctx.skip_identical = true
	ctx.tp_bloom_mask = compute_tp_bloom_mask(type_params)
	ctx.tp_sig = compute_tp_sig(type_params)
	if ctx.inferences_hi > ctx.inferences.len && ctx.inferences_hi <= ctx.inferences.cap {
		unsafe {
			ctx.inferences.len = ctx.inferences_hi
		}
	}
	if type_params.len > ctx.inferences.cap {
		unsafe { ctx.inferences.ensure_cap(type_params.len) }
	}
	ctx.visited_pos_few = 0
	ctx.visited_neg_few = 0
	ctx.visited_pos_small_len = 0
	ctx.visited_neg_small_len = 0
	ctx.visited_pos_open_cnt = 0
	ctx.visited_neg_open_cnt = 0
	ctx.is_managed = true
	ctx.ensure_arena_ptr()
	reset_arena := !cache_hit || ctx.arena.used_bytes() > 65536
	if reset_arena {
		ctx.arena.reset()
		ctx.memo_deltas = empty_view[InferMemoDelta]()
		ctx.memo_delta_gen++
		if ctx.memo_delta_gen == 0 {
			ctx.memo_delta_gen = 1
		}
		for i in 0 .. ctx.inferences.len {
			ctx.inferences[i].candidates = empty_view[mem.TypeId]()
			ctx.inferences[i].contra_candidates = empty_view[mem.TypeId]()
			ctx.inferences[i].fallback_candidates = empty_view[mem.TypeId]()
		}
	}
	if ctx.scratch_arena.capacity_bytes() > 0
		&& (!cache_hit || ctx.scratch_arena.used_bytes() > 32768) {
		ctx.scratch_arena.reset()
	}
	if ctx.visited_pos_open.len > 0 {
		ctx.visited_pos_open_gen++
		if ctx.visited_pos_open_gen == 0 {
			ctx.visited_pos_open_gen = 1
			unsafe {
				vmemset(ctx.visited_pos_open.data, 0, ctx.visited_pos_open.len * int(sizeof(InferVisitedSlot)))
			}
		}
	}
	if ctx.visited_neg_open.len > 0 {
		ctx.visited_neg_open_gen++
		if ctx.visited_neg_open_gen == 0 {
			ctx.visited_neg_open_gen = 1
			unsafe {
				vmemset(ctx.visited_neg_open.data, 0, ctx.visited_neg_open.len * int(sizeof(InferVisitedSlot)))
			}
		}
	}
	if _unlikely_(ctx.visited_pos.count() > 0) {
		ctx.visited_pos.clear()
	}
	if _unlikely_(ctx.visited_neg.count() > 0) {
		ctx.visited_neg.clear()
	}
	ctx.memo_steps = 0
	ctx.memo_walk_seq = 1
	ctx.memo_cur_tag = 0
	ctx.memo_recording = false
	ctx.memo_ext_hit = false
	ctx.memo_param_hit = false
	ctx.memo_depth_capped = false
	ctx.memo_start_depth = 0
	ctx.memo_max_depth = 0
	ctx.has_any_candidate = false
	ctx.sw_active = false
	ctx.sw_recording = false
	ctx.sw_found_tp = false
	ctx.sw_non_same_repeat = false
	ctx.sw_is_same = false
	ctx.sw_walk_idx = -1
	ctx.sw_passed = 0
	ctx.sw_next_start = 0
	ctx.sw_next_end = 0
	if ctx.memo_delta_gen == 0 {
		ctx.memo_delta_gen = 1
	}
	if !cache_hit {
		if ctx.has_tp_fast.len > 0 {
			ctx.has_tp_gen++
			if ctx.has_tp_gen == 0 || ctx.has_tp_gen > u32(0x0fff_fff0) {
				ctx.has_tp_gen = 1
				unsafe {
					vmemset(ctx.has_tp_fast.data, 0, ctx.has_tp_fast.len * int(sizeof(u64)))
				}
			}
		}
		if _unlikely_(ctx.has_tp_cache.count() > 0) {
			ctx.has_tp_cache.clear()
		}
		ctx.unrelated_gen = c.alloc_unrelated_gen_fast()
		ctx.memo_gen++
		if ctx.memo_gen == 0 {
			ctx.memo_gen = 1
		}
		if ctx.memo_deltas.len > inf_memo_max_deltas_total / 2 {
			unsafe {
				ctx.memo_deltas.len = 0
			}
			ctx.memo_delta_gen++
			if ctx.memo_delta_gen == 0 {
				ctx.memo_delta_gen = 1
			}
		}
	} else {
		if ctx.unrelated_gen == 0 {
			ctx.unrelated_gen = c.alloc_unrelated_gen_fast()
		}
		if ctx.memo_gen == 0 {
			ctx.memo_gen = 1
		}
	}
	ctx.tp_seen_small_len = 0
	ctx.tp_seen_cycle = false
	ctx.tp_seen_any_tp = false
	if ctx.tp_seen.count() > 0 {
		ctx.tp_seen.clear()
	}
	for i, tp in type_params {
		td := c.store.get(tp)
		con := c.get_constraint_of_type_parameter(tp)
		def_ty := td.type1
		is_const := (td.extra_u8 & 2) != 0
		if i < ctx.inferences.len {
			unsafe {
				ctx.inferences[i].candidates.len = 0
				ctx.inferences[i].contra_candidates.len = 0
				ctx.inferences[i].fallback_candidates.len = 0
			}
			ctx.inferences[i].type_parameter = tp
			ctx.inferences[i].inferred_type = mem.nil_type_id
			ctx.inferences[i].is_fixed = false
			ctx.inferences[i].is_const = is_const
			ctx.inferences[i].keep_literals = false
			ctx.inferences[i].has_constraint = con != mem.nil_type_id
			ctx.inferences[i].constraint = con
			ctx.inferences[i].default_type = def_ty
		} else {
			ctx.inferences << InferenceInfo{
				type_parameter: tp
				has_constraint: con != mem.nil_type_id
				constraint:     con
				default_type:   def_ty
				is_const:       is_const
			}
		}
	}
	if ctx.inferences.len > ctx.inferences_hi {
		ctx.inferences_hi = ctx.inferences.len
	}
	unsafe {
		ctx.inferences.len = type_params.len
	}
}

@[noinline]
fn (mut c Checker) swap_inf_ctx_pool_slots_slow(a int, b int) {
	tmp := c.inf_ctx_pool[a]
	c.inf_ctx_pool[a] = c.inf_ctx_pool[b]
	c.inf_ctx_pool[b] = tmp
}

fn (mut c Checker) acquire_inference_context_ptr(type_params []mem.TypeId) (&InferenceContext, bool) {
	if c.inf_ctx_used < c.inf_ctx_pool.len {
		// Check up to 4 pooled slots for an identical type-parameter list to reuse `has_tp_cache`.
		mut match_idx := -1
		limit := if c.inf_ctx_used + 4 < c.inf_ctx_pool.len {
			c.inf_ctx_used + 4
		} else {
			c.inf_ctx_pool.len
		}
		for k in c.inf_ctx_used .. limit {
			cand := &c.inf_ctx_pool[k]
			if cand.inferences.len == type_params.len && type_params.len > 0 {
				mut all_eq := true
				for i, tp in type_params {
					if cand.inferences[i].type_parameter != tp {
						all_eq = false
						break
					}
				}
				if all_eq {
					match_idx = k
					break
				}
			}
		}
		if match_idx > c.inf_ctx_used {
			c.swap_inf_ctx_pool_slots_slow(c.inf_ctx_used, match_idx)
		}
		slot_idx := c.inf_ctx_used
		c.inf_ctx_used++
		mut ctx_ptr := unsafe { &c.inf_ctx_pool[slot_idx] }
		c.init_pooled_inference_context(mut ctx_ptr, type_params, match_idx >= 0)
		return ctx_ptr, true
	}
	c.inf_ctx_used++
	return c.create_inference_context_ptr(type_params), false
}

@[noinline]
fn (mut c Checker) release_visited_bufs_slow(mut ctx InferenceContext) {
	if c.relations.len > 0 {
		mut m := c.ensure_worker_infer_memo()
		if ctx.visited_pos_buf_idx >= 0 {
			m.visited_in_use &= ~(u32(1) << u32(ctx.visited_pos_buf_idx))
			ctx.visited_pos_buf_idx = -1
			ctx.visited_pos_open = empty_view[InferVisitedSlot]()
		}
		if ctx.visited_neg_buf_idx >= 0 {
			m.visited_in_use &= ~(u32(1) << u32(ctx.visited_neg_buf_idx))
			ctx.visited_neg_buf_idx = -1
			ctx.visited_neg_open = empty_view[InferVisitedSlot]()
		}
	} else {
		ctx.visited_pos_buf_idx = -1
		ctx.visited_neg_buf_idx = -1
		ctx.visited_pos_open = empty_view[InferVisitedSlot]()
		ctx.visited_neg_open = empty_view[InferVisitedSlot]()
	}
}

@[noinline]
fn (mut c Checker) release_inference_context_ptr_slow(mut ctx InferenceContext, pooled bool) {
	if ctx.visited_pos_buf_idx >= 0 || ctx.visited_neg_buf_idx >= 0 {
		c.release_visited_bufs_slow(mut ctx)
	}
	if c.inf_ctx_used > 0 {
		c.inf_ctx_used--
	}
	if pooled {
		if c.inf_ctx_used < c.inf_ctx_pool.len {
			base_ptr := unsafe { &c.inf_ctx_pool[0] }
			top_idx := c.inf_ctx_used
			if unsafe { &ctx != &c.inf_ctx_pool[top_idx] } {
				for k := top_idx - 1; k >= 0; k-- {
					if unsafe { &ctx == base_ptr + k } {
						c.swap_inf_ctx_pool_slots_slow(k, top_idx)
						break
					}
				}
			}
		}
		return
	}
	ctx.free()
	unsafe {
		free(&ctx)
	}
}

@[inline]
fn (mut c Checker) release_inference_context_ptr(mut ctx InferenceContext, pooled bool) {
	if _unlikely_(ctx.visited_pos_buf_idx >= 0 || ctx.visited_neg_buf_idx >= 0) {
		c.release_visited_bufs_slow(mut ctx)
	}
	if _likely_(pooled && c.inf_ctx_used > 0 && c.inf_ctx_used <= c.inf_ctx_pool.len
		&& unsafe { &ctx == &c.inf_ctx_pool[c.inf_ctx_used - 1] }) {
		c.inf_ctx_used--
		return
	}
	c.release_inference_context_ptr_slow(mut ctx, pooled)
}

@[direct_array_access]
pub fn (mut c Checker) create_inference_context(type_params []mem.TypeId) InferenceContext {
	mut infos := []InferenceInfo{len: type_params.len}
	for i, tp in type_params {
		td := c.store.get(tp)
		con := c.get_constraint_of_type_parameter(tp)
		infos[i].type_parameter = tp
		infos[i].has_constraint = con != mem.nil_type_id
		infos[i].constraint = con
		infos[i].default_type = td.type1
		infos[i].is_const = (td.extra_u8 & 2) != 0
	}
	return InferenceContext{
		inferences:     infos
		skip_identical: true
		unrelated_gen:  1
		memo_gen:       1
		memo_delta_gen: 1
		memo_walk_seq:  1
		tp_bloom_mask:  compute_tp_bloom_mask(type_params)
		tp_sig:         compute_tp_sig(type_params)
	}
}

@[direct_array_access; inline; noalloc]
fn (ctx &InferenceContext) find_param_index(tp mem.TypeId) int {
	for i in 0 .. ctx.inferences.len {
		if ctx.inferences[i].type_parameter == tp {
			return i
		}
	}
	return -1
}

@[noinline]
fn (mut c Checker) ctx_has_tp_record_seen(mut ctx InferenceContext, ty mem.TypeId) bool {
	if ctx.tp_seen.contains(u64(ty)) {
		ctx.tp_seen_cycle = true
		return false
	}
	ctx.tp_seen.set(u64(ty), 1)
	return true
}

@[inline]
fn (ctx &InferenceContext) has_tp_fast_get(ty mem.TypeId) u8 {
	if ctx.has_tp_fast.len == 0 {
		return 0
	}
	want := (u64(u32(ty)) << 30) | (u64(ctx.has_tp_gen) << 2)
	set_idx := int((u32(fast_mix64(u64(u32(ty)))) & 63) << 1)
	unsafe {
		p := &u64(ctx.has_tp_fast.data)
		s0 := p[set_idx]
		if (s0 & ~u64(3)) == want {
			return u8(s0 & 3)
		}
		s1 := p[set_idx + 1]
		if (s1 & ~u64(3)) == want {
			return u8(s1 & 3)
		}
	}
	return 0
}

@[noinline]
fn (mut ctx InferenceContext) has_tp_fast_set(ty mem.TypeId, val u8) {
	if ctx.has_tp_fast.len == 0 {
		ctx.has_tp_fast = []u64{len: 128}
		if ctx.has_tp_gen == 0 {
			ctx.has_tp_gen = 1
		}
	}
	want := (u64(u32(ty)) << 30) | (u64(ctx.has_tp_gen) << 2)
	set_idx := int((u32(fast_mix64(u64(u32(ty)))) & 63) << 1)
	unsafe {
		p := &u64(ctx.has_tp_fast.data)
		s0 := p[set_idx]
		if (s0 & ~u64(3)) == want {
			p[set_idx] = want | u64(val)
			return
		}
		p[set_idx + 1] = s0
		p[set_idx] = want | u64(val)
	}
}

@[noinline]
fn (mut c Checker) ctx_has_tp_cache_store(mut ctx InferenceContext, ty mem.TypeId, d &TypeData, res bool, depth int) {
	if res {
		if d.kind !in [.object, .interface] || (d.object_flags & of_single_signature_type) != 0
			|| c.store.get_members_id(ty) != 0 {
			ctx.has_tp_fast_set(ty, 2)
		}
		return
	}
	if !ctx.tp_seen_cycle {
		val := if ctx.tp_seen_any_tp { u8(3) } else { u8(1) }
		if depth <= 4 {
			ctx.has_tp_fast_set(ty, val)
		}
		if !ctx.tp_seen_any_tp {
			if d.kind in [.union, .intersection, .tuple, .type_reference]
				|| (d.kind in [.object, .interface] && (d.object_flags & of_single_signature_type) == 0
					&& c.store.get_members_id(ty) != 0) {
				c.store.set_tp_var_bits(ty, 5)
			}
		}
	}
}

@[noinline]
fn (mut c Checker) ctx_has_tp_bloom_miss_slow(mut ctx InferenceContext, ty_in mem.TypeId, d_in &TypeData, ty mem.TypeId, d0 &TypeData, tmask u64) {
	if tmask == 0 {
		if d0.kind in [.union, .intersection, .tuple, .type_reference]
			|| (d0.kind in [.object, .interface] && (d0.object_flags & of_single_signature_type) == 0
				&& c.store.get_members_id(ty) != 0) {
			c.store.set_tp_var_bits(ty, 5)
			if ty != ty_in && d_in.kind == .type_reference && d_in.scalar1 == 1 {
				c.store.set_tp_var_bits(ty_in, 5)
			}
		}
	} else if d0.kind !in [.object, .interface]
		|| (d0.object_flags & of_single_signature_type) != 0
		|| c.store.get_members_id(ty) != 0 {
		ctx.has_tp_fast_set(ty, 3)
		if ty != ty_in && d_in.kind == .type_reference && d_in.scalar1 == 1 {
			ctx.has_tp_fast_set(ty_in, 3)
		}
	}
}

@[noinline]
fn (mut c Checker) ctx_has_type_param_nonprim(mut ctx InferenceContext, ty_in mem.TypeId, d_in &TypeData) bool {
	c0 := ctx.has_tp_fast_get(ty_in)
	if c0 != 0 {
		return c0 == 2
	}
	mut ty := ty_in
	only_single_tr := d_in.kind == .type_reference && d_in.scalar1 == 1
	mut unwrapped_pure_tr := only_single_tr
	if d_in.kind == .type_reference || d_in.kind == .evolving_array {
		for _ in 0 .. 6 {
			cur_d := if ty == ty_in { d_in } else { c.store.get(ty) }
			if cur_d.kind == .type_reference {
				if cur_d.scalar1 == 0 {
					if unwrapped_pure_tr {
						c.store.set_tp_var_bits(ty_in, 5)
					}
					return false
				}
				if cur_d.scalar1 == 1 {
					ty = c.store.type_list_at(cur_d.scalar0)
				} else {
					break
				}
			} else if cur_d.kind == .evolving_array {
				unwrapped_pure_tr = false
				ty = cur_d.type0
			} else {
				break
			}
			if ty == mem.nil_type_id {
				return false
			}
			nd := c.store.get(ty)
			if (nd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
				if unwrapped_pure_tr && ty != ty_in {
					c.store.set_tp_var_bits(ty_in, 5)
				}
				return false
			}
			if nd.kind == .type_parameter {
				hit := ctx.find_param_index(ty) >= 0
				if ty != ty_in {
					ctx.has_tp_fast_set(ty_in, if hit { u8(2) } else { u8(3) })
				}
				return hit
			}
			if (c.store.known_tp_var_mask_from_data(ty, nd) & 4) != 0 {
				if unwrapped_pure_tr && ty != ty_in {
					c.store.set_tp_var_bits(ty_in, 5)
				}
				return false
			}
		}
	}
	if ty != ty_in {
		c1 := ctx.has_tp_fast_get(ty)
		if c1 != 0 {
			ctx.has_tp_fast_set(ty_in, c1)
			return c1 == 2
		}
	}
	d0 := if ty == ty_in { d_in } else { c.store.get(ty) }
	if (d0.kind == .type_reference && d0.scalar1 >= 2 && d0.scalar1 <= 4)
		|| ((d0.kind == .union || d0.kind == .intersection) && d0.scalar1 <= 4) {
		mut all_const := true
		mut has_any_tp := false
		for i in 0 .. d0.scalar1 {
			arg := c.store.type_list_at(d0.scalar0 + i)
			if arg == mem.nil_type_id {
				continue
			}
			ad := c.store.get(arg)
			if ad.kind == .type_parameter {
				has_any_tp = true
				if ctx.find_param_index(arg) >= 0 {
					ctx.has_tp_fast_set(ty_in, 2)
					if ty != ty_in {
						ctx.has_tp_fast_set(ty, 2)
					}
					return true
				}
			} else if (ad.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) == 0 {
				if (c.store.known_tp_var_mask_from_data(arg, ad) & 4) == 0 {
					if ctx.has_tp_fast_get(arg) == 3 {
						has_any_tp = true
					} else {
						all_const = false
					}
				}
			}
		}
		if all_const {
			if !has_any_tp {
				c.store.set_tp_var_bits(ty, 5)
				if unwrapped_pure_tr && ty != ty_in {
					c.store.set_tp_var_bits(ty_in, 5)
				}
			} else {
				ctx.has_tp_fast_set(ty_in, 3)
				if ty != ty_in {
					ctx.has_tp_fast_set(ty, 3)
				}
			}
			return false
		}
	}
	if ctx.tp_bloom_mask != 0
		&& (d0.kind in [.union, .intersection, .template_literal, .tuple, .type_reference, .index,
			.string_mapping, .indexed_access, .substitution, .conditional, .mapped]
			|| (d0.object_flags & (of_single_signature_type | of_instantiated)) != 0
			|| (d0.kind == .object && d0.symbol == nil_global_symbol_id)) {
		tmask, texact := c.compute_type_tp_mask(ty, 0)
		if texact && (tmask & ctx.tp_bloom_mask) == 0 {
			c.ctx_has_tp_bloom_miss_slow(mut ctx, ty_in, d_in, ty, d0, tmask)
			return false
		}
	}
	return c.ctx_has_tp_slow_walk(mut ctx, ty_in, d_in, ty, d0)
}

@[noinline]
fn (mut ctx InferenceContext) clear_tp_seen_slow() {
	ctx.tp_seen.clear()
}

@[noinline]
fn (mut c Checker) ctx_has_tp_slow_walk(mut ctx InferenceContext, ty_in mem.TypeId, d_in &TypeData, ty mem.TypeId, d0 &TypeData) bool {
	ctx.tp_seen_small_len = 0
	if _unlikely_(ctx.tp_seen.count() > 0) {
		ctx.clear_tp_seen_slow()
	}
	ctx.tp_seen_cycle = false
	ctx.tp_seen_any_tp = false
	res := c.ctx_has_tp_inner(mut ctx, ty, d0, 0)
	if !ctx.tp_seen_cycle {
		c.ctx_has_tp_cache_store(mut ctx, ty, d0, res, 0)
		if ty != ty_in && !res && !ctx.tp_seen_any_tp && d_in.kind == .type_reference
			&& d_in.scalar1 == 1 {
			c.store.set_tp_var_bits(ty_in, 5)
		} else if ty != ty_in && d_in.kind == .type_reference && d_in.scalar1 == 1 {
			ctx.has_tp_fast_set(ty_in, if res {
				u8(2)
			} else if ctx.tp_seen_any_tp {
				u8(3)
			} else {
				u8(1)
			})
		}
	}
	return res
}

fn (mut c Checker) ctx_has_type_param(mut ctx InferenceContext, ty mem.TypeId) bool {
	if ty == mem.nil_type_id || ctx.inferences.len == 0 {
		return false
	}
	d0 := c.store.get(ty)
	if (d0.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d0.kind == .type_parameter {
		return ctx.find_param_index(ty) >= 0
	}
	if (c.store.known_tp_var_mask_from_data(ty, d0) & 4) != 0 {
		return false
	}
	return c.ctx_has_type_param_nonprim(mut ctx, ty, d0)
}

@[noinline]
fn (mut c Checker) ctx_has_tp_worker(mut ctx InferenceContext, ty_in mem.TypeId, depth int) bool {
	if ty_in == mem.nil_type_id || depth > 8 {
		if depth > 8 {
			ctx.tp_seen_cycle = true
		}
		return false
	}
	mut ty := ty_in
	mut d := c.store.get(ty)
	for _ in 0 .. 6 {
		if d.kind == .type_parameter {
			ctx.tp_seen_any_tp = true
			return ctx.find_param_index(ty) >= 0
		}
		if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
			return false
		}
		if (c.store.known_tp_var_mask_from_data(ty, d) & 4) != 0 {
			return false
		}
		if d.kind == .type_reference {
			if d.scalar1 == 0 {
				return false
			}
			if d.scalar1 == 1 {
				ty = c.store.type_list_at(d.scalar0)
				if ty == mem.nil_type_id {
					return false
				}
				d = c.store.get(ty)
				continue
			}
		} else if d.kind == .evolving_array {
			ty = d.type0
			if ty == mem.nil_type_id {
				return false
			}
			d = c.store.get(ty)
			continue
		}
		break
	}
	if depth >= 1 {
		c_w := ctx.has_tp_fast_get(ty)
		if c_w != 0 {
			if c_w == 3 {
				ctx.tp_seen_any_tp = true
			}
			return c_w == 2
		}
		if ctx.tp_bloom_mask != 0
			&& (d.kind in [.union, .intersection, .template_literal, .tuple, .type_reference, .index,
				.string_mapping, .indexed_access, .substitution, .conditional, .mapped]
				|| (d.object_flags & (of_single_signature_type | of_instantiated)) != 0
				|| (d.kind == .object && d.symbol == nil_global_symbol_id)) {
			tmask, texact := c.compute_type_tp_mask(ty, 0)
			if texact && (tmask & ctx.tp_bloom_mask) == 0 {
				if tmask != 0 {
					ctx.tp_seen_any_tp = true
				}
				return false
			}
		}
		for i in 0 .. ctx.tp_seen_small_len {
			if ctx.tp_seen_small[i] == ty {
				ctx.tp_seen_cycle = true
				return false
			}
		}
		if ctx.tp_seen_small_len < 16 {
			ctx.tp_seen_small[ctx.tp_seen_small_len] = ty
			ctx.tp_seen_small_len++
		} else if !c.ctx_has_tp_record_seen(mut ctx, ty) {
			return false
		}
	}
	prev_any := ctx.tp_seen_any_tp
	ctx.tp_seen_any_tp = false
	res := c.ctx_has_tp_inner(mut ctx, ty, d, depth)
	child_any := ctx.tp_seen_any_tp
	if depth >= 1 {
		c.ctx_has_tp_cache_store(mut ctx, ty, d, res, depth)
	}
	ctx.tp_seen_any_tp = prev_any || child_any
	return res
}

@[noinline]
fn (mut c Checker) ctx_has_tp_inner(mut ctx InferenceContext, ty mem.TypeId, d &TypeData, depth int) bool {
	match d.kind {
		.union, .intersection, .template_literal {
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.ctx_has_tp_worker(mut ctx, unsafe { ptr[i] }, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(mut ctx, c.store.type_list_at(d.scalar0 + i), depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
			if !isnil(t_ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.ctx_has_tp_worker(mut ctx, unsafe { t_ptr[i].element_type }, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(mut ctx, c.store.tuple_elem_at(d.scalar0 + i).element_type,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.type_reference {
			if d.scalar1 == 1 {
				return c.ctx_has_tp_worker(mut ctx, c.store.type_list_at(d.scalar0),
					depth + 1)
			}
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.ctx_has_tp_worker(mut ctx, unsafe { ptr[i] }, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_worker(mut ctx, c.store.type_list_at(d.scalar0 + i), depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping {
			ctx.tp_seen_any_tp = true
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
		}
		.evolving_array {
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
		}
		.indexed_access, .substitution {
			ctx.tp_seen_any_tp = true
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type1, depth + 1)
		}
		.conditional {
			ctx.tp_seen_any_tp = true
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type1, depth + 1)
				|| c.cond_branch_ctx_has_tp(mut ctx, d, true, depth + 1)
				|| c.cond_branch_ctx_has_tp(mut ctx, d, false, depth + 1)
		}
		.mapped {
			ctx.tp_seen_any_tp = true
			ex := c.store.type_extra_of(d)
			return (ex.alias_sym != 0
				&& c.ctx_has_tp_worker(mut ctx, mem.TypeId(ex.alias_sym), depth + 1))
				|| c.ctx_has_tp_worker(mut ctx, d.type1, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, ex.type2, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, ex.type3, depth + 1)
		}
		.reverse_mapped {
			ctx.tp_seen_any_tp = true
			return c.ctx_has_tp_worker(mut ctx, d.type0, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, d.type1, depth + 1)
				|| c.ctx_has_tp_worker(mut ctx, mem.TypeId(d.scalar0), depth + 1)
		}
		.object, .interface {
			if (d.object_flags & of_single_signature_type) != 0 {
				csid := mem.SignatureId(d.scalar0)
				ctx.tp_seen_any_tp = true
				return csid != mem.nil_signature_id && !c.store.get_sig(csid).is_no_free_tv()
					&& c.sig_has_ctx_tp(mut ctx, csid, depth)
			}
			if !c.object_could_contain_type_vars(ty) {
				return false
			}
			mid := c.store.get_members_id(ty)
			if mid != 0 {
				rm := c.store.members.get_unchecked(mid)
				if (d.object_flags & (of_mapped | of_reverse_mapped | of_instantiated)) != 0 {
					ctx.tp_seen_any_tp = true
				}
				p_ptr := c.store.props.view_ptr(rm.props_start, rm.props_len)
				if !isnil(p_ptr) {
					for i in 0 .. int(rm.props_len) {
						if c.ctx_has_tp_worker(mut ctx, unsafe { p_ptr[i].prop_type },
							depth + 1) {
							return true
						}
					}
				} else {
					for i in 0 .. rm.props_len {
						if c.ctx_has_tp_worker(mut ctx, c.store.prop_at(rm.props_start + i).prop_type,
							depth + 1) {
							return true
						}
					}
				}
				for i in 0 .. rm.indices_len {
					if c.ctx_has_tp_worker(mut ctx, c.store.index_at(rm.indices_start + i).value_type,
						depth + 1) {
						return true
					}
				}
				for i in 0 .. rm.call_sigs_len {
					csid := c.store.sig_list_at(rm.call_sigs_start + i)
					if csid != mem.nil_signature_id && !c.store.get_sig(csid).is_no_free_tv()
						&& c.sig_has_ctx_tp(mut ctx, csid, depth) {
						return true
					}
				}
				for i in 0 .. rm.ctor_sigs_len {
					csid := c.store.sig_list_at(rm.ctor_sigs_start + i)
					if csid != mem.nil_signature_id && !c.store.get_sig(csid).is_no_free_tv()
						&& c.sig_has_ctx_tp(mut ctx, csid, depth) {
						return true
					}
				}
				return false
			}
			return true
		}
		else {
			return false
		}
	}
}

fn (mut c Checker) sig_has_ctx_tp(mut ctx InferenceContext, csid mem.SignatureId, depth int) bool {
	if csid == mem.nil_signature_id {
		return false
	}
	sig := c.store.get_sig(csid)
	if sig.is_no_free_tv() || ((c.store.get_sig_tp_var_bits(csid) & 3) == 1 && sig.type_params_len == 0) {
		return false
	}
	if sig.type_params_len > 0 || sig.is_lazy_shell() {
		ctx.tp_seen_any_tp = true
	}
	if ctx.tp_bloom_mask != 0 {
		smask, sexact := c.compute_sig_tp_mask(csid, 0)
		if sexact && (smask & ctx.tp_bloom_mask) == 0 {
			if smask != 0 {
				ctx.tp_seen_any_tp = true
			}
			return false
		}
	}
	if !sig.is_lazy_shell() {
		for ti in 0 .. sig.type_params_len {
			tp := c.store.type_list_at(sig.type_params_start + ti)
			con := c.get_constraint_of_type_parameter(tp)
			if con != mem.nil_type_id && c.ctx_has_tp_worker(mut ctx, con, depth + 1) {
				return true
			}
		}
		if sig.this_param_type != mem.nil_type_id
			&& c.ctx_has_tp_worker(mut ctx, sig.this_param_type, depth + 1) {
			return true
		}
		for pi in 0 .. sig.params_len {
			pt := c.store.sig_param_at(sig.params_start + pi).param_type
			if pt != mem.nil_type_id && c.ctx_has_tp_worker(mut ctx, pt, depth + 1) {
				return true
			}
		}
		if sig.resolved_ret_type != mem.nil_type_id
			&& c.ctx_has_tp_worker(mut ctx, sig.resolved_ret_type, depth + 1) {
			return true
		}
		if sig.has_type_predicate() {
			spred := c.store.sig_predicate(csid)
			if spred.target_type != mem.nil_type_id
				&& c.ctx_has_tp_worker(mut ctx, spred.target_type, depth + 1) {
				return true
			}
		}
		return false
	}
	m := sig.mapper
	for ti in 0 .. sig.type_params_len {
		tp := c.store.type_list_at(sig.type_params_start + ti)
		con := c.get_constraint_of_type_parameter(tp)
		if con != mem.nil_type_id && c.ctx_has_tp_under_mapper(mut ctx, con, m, depth + 1) {
			return true
		}
	}
	if sig.this_param_type != mem.nil_type_id
		&& c.ctx_has_tp_under_mapper(mut ctx, sig.this_param_type, m, depth + 1) {
		return true
	}
	for pi in 0 .. sig.params_len {
		pt := c.store.sig_param_at(sig.params_start + pi).param_type
		if pt != mem.nil_type_id && c.ctx_has_tp_under_mapper(mut ctx, pt, m, depth + 1) {
			return true
		}
	}
	if sig.resolved_ret_type != mem.nil_type_id
		&& c.ctx_has_tp_under_mapper(mut ctx, sig.resolved_ret_type, m, depth + 1) {
		return true
	}
	if sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig.target)
		if spred.target_type != mem.nil_type_id
			&& c.ctx_has_tp_under_mapper(mut ctx, spred.target_type, m, depth + 1) {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) ctx_has_tp_under_mapper(mut ctx InferenceContext, ty mem.TypeId, mapper MapperId, depth int) bool {
	if ty == mem.nil_type_id || depth > 8 {
		if depth > 8 {
			ctx.tp_seen_cycle = true
		}
		return false
	}
	d := c.store.get(ty)
	if d.kind == .type_parameter {
		mapped := c.store.map_type_param(mapper, ty)
		if mapped != ty {
			return c.ctx_has_tp_worker(mut ctx, mapped, depth + 1)
		}
		return ctx.find_param_index(ty) >= 0
	}
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	tv := c.store.get_tp_var_bits(ty)
	if (tv & 4) != 0 && (tv & 8) == 0 {
		return false
	}
	if d.kind == .type_reference && d.scalar1 == 0 {
		return false
	}
	match d.kind {
		.union, .intersection, .template_literal, .type_reference {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_under_mapper(mut ctx, c.store.type_list_at(d.scalar0 + i), mapper,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				if c.ctx_has_tp_under_mapper(mut ctx, c.store.tuple_elem_at(d.scalar0 + i).element_type,
					mapper, depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping, .evolving_array {
			return c.ctx_has_tp_under_mapper(mut ctx, d.type0, mapper, depth + 1)
		}
		.indexed_access, .substitution {
			return c.ctx_has_tp_under_mapper(mut ctx, d.type0, mapper, depth + 1)
				|| c.ctx_has_tp_under_mapper(mut ctx, d.type1, mapper, depth + 1)
		}
		.conditional {
			return c.ctx_has_tp_under_mapper(mut ctx, d.type0, mapper, depth + 1)
				|| c.ctx_has_tp_under_mapper(mut ctx, d.type1, mapper, depth + 1)
				|| c.cond_branch_ctx_has_tp_under_mapper(mut ctx, d, true, mapper, depth + 1)
				|| c.cond_branch_ctx_has_tp_under_mapper(mut ctx, d, false, mapper, depth + 1)
		}
		.mapped {
			ex := c.store.type_extra_of(d)
			return (ex.alias_sym != 0
				&& c.ctx_has_tp_under_mapper(mut ctx, mem.TypeId(ex.alias_sym), mapper,
					depth + 1))
				|| c.ctx_has_tp_under_mapper(mut ctx, d.type1, mapper, depth + 1)
				|| c.ctx_has_tp_under_mapper(mut ctx, ex.type2, mapper, depth + 1)
				|| c.ctx_has_tp_under_mapper(mut ctx, ex.type3, mapper, depth + 1)
		}
		.reverse_mapped {
			return c.ctx_has_tp_under_mapper(mut ctx, d.type0, mapper, depth + 1)
				|| c.ctx_has_tp_under_mapper(mut ctx, d.type1, mapper, depth + 1)
				|| c.ctx_has_tp_under_mapper(mut ctx, mem.TypeId(d.scalar0), mapper, depth + 1)
		}
		.object, .interface {
			if !c.object_could_contain_type_vars(ty) {
				return false
			}
			if (d.object_flags & of_single_signature_type) != 0 {
				nsid := mem.SignatureId(d.scalar0)
				if nsid == mem.nil_signature_id {
					return false
				}
				nsig := c.store.get_sig(nsid)
				if nsig.is_lazy_shell() {
					return c.ctx_has_tp_worker(mut ctx, c.instantiate_type(ty, mapper), depth + 1)
				}
				if nsig.this_param_type != mem.nil_type_id
					&& c.ctx_has_tp_under_mapper(mut ctx, nsig.this_param_type, mapper,
						depth + 1) {
					return true
				}
				for pi in 0 .. nsig.params_len {
					if c.ctx_has_tp_under_mapper(mut ctx, c.store.sig_param_at(nsig.params_start + pi).param_type,
						mapper, depth + 1) {
						return true
					}
				}
				if nsig.resolved_ret_type != mem.nil_type_id
					&& c.ctx_has_tp_under_mapper(mut ctx, nsig.resolved_ret_type, mapper,
						depth + 1) {
					return true
				}
				if nsig.has_type_predicate() {
					spred := c.store.sig_predicate(nsid)
					if spred.target_type != mem.nil_type_id
						&& c.ctx_has_tp_under_mapper(mut ctx, spred.target_type, mapper,
							depth + 1) {
						return true
					}
				}
				return false
			}
			if rm := c.store.get_members(ty) {
				for i in 0 .. rm.props_len {
					if c.ctx_has_tp_under_mapper(mut ctx, c.store.prop_at(rm.props_start + i).prop_type,
						mapper, depth + 1) {
						return true
					}
				}
				for i in 0 .. rm.indices_len {
					if c.ctx_has_tp_under_mapper(mut ctx, c.store.index_at(rm.indices_start + i).value_type,
						mapper, depth + 1) {
						return true
					}
				}
				for i in 0 .. rm.call_sigs_len {
					nsid := c.store.sig_list_at(rm.call_sigs_start + i)
					nsig := c.store.get_sig(nsid)
					if nsig.is_lazy_shell() {
						if c.ctx_has_tp_worker(mut ctx, c.instantiate_type(ty, mapper), depth + 1) {
							return true
						}
						return false
					}
					if nsig.this_param_type != mem.nil_type_id
						&& c.ctx_has_tp_under_mapper(mut ctx, nsig.this_param_type, mapper,
							depth + 1) {
						return true
					}
					for pi in 0 .. nsig.params_len {
						if c.ctx_has_tp_under_mapper(mut ctx, c.store.sig_param_at(nsig.params_start + pi).param_type,
							mapper, depth + 1) {
							return true
						}
					}
					if nsig.resolved_ret_type != mem.nil_type_id
						&& c.ctx_has_tp_under_mapper(mut ctx, nsig.resolved_ret_type, mapper,
							depth + 1) {
						return true
					}
					if nsig.has_type_predicate() {
						spred := c.store.sig_predicate(nsid)
						if spred.target_type != mem.nil_type_id
							&& c.ctx_has_tp_under_mapper(mut ctx, spred.target_type, mapper,
								depth + 1) {
							return true
						}
					}
				}
				for i in 0 .. rm.ctor_sigs_len {
					nsid := c.store.sig_list_at(rm.ctor_sigs_start + i)
					nsig := c.store.get_sig(nsid)
					if nsig.is_lazy_shell() {
						if c.ctx_has_tp_worker(mut ctx, c.instantiate_type(ty, mapper), depth + 1) {
							return true
						}
						return false
					}
					if nsig.this_param_type != mem.nil_type_id
						&& c.ctx_has_tp_under_mapper(mut ctx, nsig.this_param_type, mapper,
							depth + 1) {
						return true
					}
					for pi in 0 .. nsig.params_len {
						if c.ctx_has_tp_under_mapper(mut ctx, c.store.sig_param_at(nsig.params_start + pi).param_type,
							mapper, depth + 1) {
							return true
						}
					}
					if nsig.resolved_ret_type != mem.nil_type_id
						&& c.ctx_has_tp_under_mapper(mut ctx, nsig.resolved_ret_type, mapper,
							depth + 1) {
						return true
					}
					if nsig.has_type_predicate() {
						spred := c.store.sig_predicate(nsid)
						if spred.target_type != mem.nil_type_id
							&& c.ctx_has_tp_under_mapper(mut ctx, spred.target_type, mapper,
								depth + 1) {
							return true
						}
					}
				}
				return false
			}
			return true
		}
		else {
			return false
		}
	}
}

fn (mut c Checker) get_erased_ctx_mapper(mut ctx InferenceContext) MapperId {
	if ctx.erased_mapper != nil_mapper_id {
		return ctx.erased_mapper
	}
	n := ctx.inferences.len
	if n <= 16 {
		mut s_tps := [16]mem.TypeId{}
		mut s_vals := [16]mem.TypeId{}
		for i, info in ctx.inferences {
			s_tps[i] = info.type_parameter
			s_vals[i] = if info.has_constraint && info.constraint != mem.nil_type_id
				&& !c.ctx_has_type_param(mut ctx, info.constraint) {
				info.constraint
			} else {
				c.store.any_type
			}
		}
		ctx.erased_mapper = c.store.create_type_mapper(ptr_view(unsafe { &s_tps[0] }, n),
			ptr_view(unsafe { &s_vals[0] }, n))
		return ctx.erased_mapper
	}
	mut tps := []mem.TypeId{cap: n}
	mut vals := []mem.TypeId{cap: n}
	for info in ctx.inferences {
		tps << info.type_parameter
		if info.has_constraint && info.constraint != mem.nil_type_id
			&& !c.ctx_has_type_param(mut ctx, info.constraint) {
			vals << info.constraint
		} else {
			vals << c.store.any_type
		}
	}
	ctx.erased_mapper = c.store.create_type_mapper(tps, vals)
	unsafe {
		tps.free()
		vals.free()
	}
	return ctx.erased_mapper
}

fn (mut c Checker) simplify_infer_target_type(ty mem.TypeId, depth int) mem.TypeId {
	if ty == mem.nil_type_id || depth > 4 {
		return ty
	}
	d := c.store.get(ty)
	if d.kind == .indexed_access {
		sim0 := c.get_simplified_type(ty, false)
		if sim0 != mem.nil_type_id && sim0 != ty && (c.store.flags(sim0) & tf_any) == 0 {
			return c.simplify_infer_target_type(sim0, depth + 1)
		}
		obj := c.simplify_infer_target_type(d.type0, depth + 1)
		if obj != mem.nil_type_id && obj != d.type0 {
			ev := c.get_indexed_access_type(obj, d.type1, AccessFlags(d.scalar0))
			if ev != mem.nil_type_id && ev != ty && (c.store.flags(ev) & tf_any) == 0 {
				return c.simplify_infer_target_type(ev, depth + 1)
			}
		}
		return ty
	}
	if d.kind == .conditional {
		sim_c := c.get_simplified_conditional_type(ty)
		if sim_c != mem.nil_type_id && sim_c != ty && (c.store.flags(sim_c) & tf_any) == 0 {
			return c.simplify_infer_target_type(sim_c, depth + 1)
		}
		return ty
	}
	if d.kind == .type_reference && d.type0 != mem.nil_type_id
		&& (c.store.get(d.type0).object_flags & of_alias_target) != 0 {
		exp := c.expand_deferred_alias_type_ref(ty)
		if exp != mem.nil_type_id && exp != ty && (c.store.flags(exp) & tf_any) == 0 {
			return c.simplify_infer_target_type(exp, depth + 1)
		}
	}
	return ty
}

@[noinline]
fn (mut c Checker) infer_types_indexed_access(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, td &TypeData, contravariant bool, depth int) {
	if c.store.kind(source) == .indexed_access {
		sd := c.store.get(source)
		if c.ctx_has_type_param(mut ctx, td.type0) {
			c.infer_types(mut ctx, sd.type0, td.type0, contravariant, depth + 1)
		}
		if c.ctx_has_type_param(mut ctx, td.type1) {
			c.infer_types(mut ctx, sd.type1, td.type1, contravariant, depth + 1)
		}
		return
	}
	sim := c.simplify_infer_target_type(target, 0)
	if sim != mem.nil_type_id && sim != target {
		c.infer_types(mut ctx, source, sim, contravariant, depth + 1)
	}
}

fn (mut c Checker) cond_branch_ctx_has_tp(mut ctx InferenceContext, d &TypeData, is_true bool, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if tm == nil_mapper_id {
		return c.ctx_has_tp_worker(mut ctx, tmpl, depth)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.ctx_has_tp_worker(mut ctx, c.store.map_type_param(tm, tmpl), depth)
	}
	if c.ctx_has_tp_worker(mut ctx, tmpl, depth) {
		return true
	}
	if !c.type_contains_type_parameter(tmpl) {
		return false
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		if c.ctx_has_tp_worker(mut ctx, tbuf[i], depth) {
			return true
		}
	}
	return false
}

fn (mut c Checker) cond_branch_ctx_has_tp_under_mapper(mut ctx InferenceContext, d &TypeData, is_true bool, mapper MapperId, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if tm == nil_mapper_id {
		return c.ctx_has_tp_under_mapper(mut ctx, tmpl, mapper, depth)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.ctx_has_tp_under_mapper(mut ctx, c.store.map_type_param(tm, tmpl), mapper, depth)
	}
	if c.ctx_has_tp_under_mapper(mut ctx, tmpl, mapper, depth) {
		return true
	}
	if !c.type_contains_type_parameter(tmpl) {
		return false
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		if c.ctx_has_tp_under_mapper(mut ctx, tbuf[i], mapper, depth) {
			return true
		}
	}
	return false
}

fn (c &Checker) cond_tmpl_is_never(tmpl mem.TypeId, tm MapperId) bool {
	if tmpl == mem.nil_type_id {
		return false
	}
	if (c.store.flags(tmpl) & tf_never) != 0 {
		return true
	}
	if tm != nil_mapper_id && c.store.kind(tmpl) == .type_parameter
		&& c.mapper_is_pure_structural(tm, 0) {
		return (c.store.flags(c.store.map_type_param(tm, tmpl)) & tf_never) != 0
	}
	return false
}

@[inline]
fn (c &Checker) cond_branch_tmpl_is_never(d &TypeData, is_true bool) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	return c.cond_tmpl_is_never(tmpl, tm)
}

fn (c &Checker) cond_branch_tmpl_as_tp(d &TypeData, is_true bool) mem.TypeId {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return mem.nil_type_id
	}
	if tm == nil_mapper_id {
		return if c.store.kind(tmpl) == .type_parameter { tmpl } else { mem.nil_type_id }
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		mapped := c.store.map_type_param(tm, tmpl)
		return if c.store.kind(mapped) == .type_parameter { mapped } else { mem.nil_type_id }
	}
	return mem.nil_type_id
}

fn (mut c Checker) cond_branch_prefers_literal_inference(d &TypeData, is_true bool, type_params []mem.TypeId, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return false
	}
	if tm == nil_mapper_id {
		return c.param_prefers_literal_inference_depth(tmpl, type_params, depth)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.param_prefers_literal_inference_depth(c.store.map_type_param(tm, tmpl),
			type_params, depth)
	}
	if c.param_prefers_literal_inference_depth(tmpl, type_params, depth) {
		return true
	}
	if !c.type_contains_type_parameter(tmpl) {
		return false
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return false
	}
	for i in 0 .. n {
		if c.param_prefers_literal_inference_depth(tbuf[i], type_params, depth) {
			return true
		}
	}
	return false
}

fn (mut c Checker) cond_branch_collect_free_tps(d &TypeData, is_true bool, mut out []mem.TypeId, mut seen []mem.TypeId, depth int) {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return
	}
	if tm == nil_mapper_id {
		c.collect_free_tps_in_type(tmpl, mut out, mut seen, depth)
		return
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		c.collect_free_tps_in_type(c.store.map_type_param(tm, tmpl), mut out, mut seen, depth)
		return
	}
	c.collect_free_tps_in_type(tmpl, mut out, mut seen, depth)
	if !c.type_contains_type_parameter(tmpl) {
		return
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return
	}
	for i in 0 .. n {
		c.collect_free_tps_in_type(tbuf[i], mut out, mut seen, depth)
	}
}

@[noinline]
fn (mut c Checker) infer_types_conditional(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, td &TypeData, contravariant bool, depth int) {
	if c.store.kind(source) == .conditional {
		sd := c.store.get(source)
		if c.ctx_has_type_param(mut ctx, td.type0) {
			c.infer_types(mut ctx, sd.type0, td.type0, contravariant, depth + 1)
		}
		if c.ctx_has_type_param(mut ctx, td.type1) {
			c.infer_types(mut ctx, sd.type1, td.type1, contravariant, depth + 1)
		}
		if c.cond_branch_ctx_has_tp(mut ctx, td, true, 0) {
			t_true := c.cond_true_type(target)
			if c.ctx_has_type_param(mut ctx, t_true) {
				c.infer_types(mut ctx, c.cond_true_type(source), t_true, contravariant, depth + 1)
			}
		}
		if c.cond_branch_ctx_has_tp(mut ctx, td, false, 0) {
			t_false := c.cond_false_type(target)
			if c.ctx_has_type_param(mut ctx, t_false) {
				c.infer_types(mut ctx, c.cond_false_type(source), t_false, contravariant, depth + 1)
			}
		}
		return
	}
	if (c.store.flags(td.type1) & (tf_any | tf_unknown)) != 0 {
		if c.cond_branch_ctx_has_tp(mut ctx, td, true, 0) {
			t_true := c.cond_true_type(target)
			if c.ctx_has_type_param(mut ctx, t_true) {
				c.infer_types(mut ctx, source, t_true, contravariant, depth + 1)
			}
		}
		return
	}
	if (c.store.flags(td.type1) & tf_non_primitive) != 0
		&& (c.store.flags(source) & (tf_object | tf_intersection)) != 0 {
		if c.cond_branch_ctx_has_tp(mut ctx, td, true, 0) {
			t_true := c.cond_true_type(target)
			if c.ctx_has_type_param(mut ctx, t_true) {
				c.infer_types(mut ctx, source, t_true, contravariant, depth + 1)
			}
		}
		return
	}
	if c.cond_branch_ctx_has_tp(mut ctx, td, true, 0) {
		t_true := c.cond_true_type(target)
		if c.ctx_has_type_param(mut ctx, t_true) {
			c.infer_types(mut ctx, source, t_true, contravariant, depth + 1)
		}
	}
	if c.cond_branch_ctx_has_tp(mut ctx, td, false, 0) {
		t_false := c.cond_false_type(target)
		if c.ctx_has_type_param(mut ctx, t_false) {
			c.infer_types(mut ctx, source, t_false, contravariant, depth + 1)
		}
	}
}

@[noinline]
fn (mut c Checker) infer_types_alias_target(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, td &TypeData, contravariant bool, depth int) bool {
	mut eff_source := source
	if c.store.kind(source) == .type_reference {
		sd_alias := c.store.get(source)
		if sd_alias.type0 == td.type0 || c.same_target_symbol(sd_alias.type0, td.type0) {
			n := if sd_alias.scalar1 < td.scalar1 { sd_alias.scalar1 } else { td.scalar1 }
			for i in 0 .. n {
				c.infer_types(mut ctx, c.store.type_list_at(sd_alias.scalar0 + i),
					c.store.type_list_at(td.scalar0 + i), contravariant, depth + 1)
			}
			return true
		}
		if sd_alias.type0 != mem.nil_type_id
			&& (c.store.get(sd_alias.type0).object_flags & of_alias_target) != 0 {
			mut exp_s := c.expand_deferred_alias_type_ref(source)
			if exp_s == mem.nil_type_id || exp_s == source {
				exp_s = c.expand_mapped_alias_type_ref(source)
			}
			if exp_s != mem.nil_type_id && exp_s != source {
				eff_source = exp_s
			}
		}
	}
	mut exp := c.expand_deferred_alias_type_ref(target)
	if exp == mem.nil_type_id || exp == target {
		exp = c.expand_mapped_alias_type_ref(target)
	}
	if exp != mem.nil_type_id && exp != target {
		ek := c.store.kind(exp)
		if ek == .mapped {
			c.infer_from_mapped_type(mut ctx, eff_source, exp, contravariant, depth + 1)
			return true
		}
		if ek in [.conditional, .indexed_access, .union, .intersection, .type_reference,
			.type_parameter] {
			c.infer_types(mut ctx, eff_source, exp, contravariant, depth + 1)
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) infer_types_target_intersection(mut ctx InferenceContext, source mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) {
	if (sd.flags & tf_union) == 0 && (sd.flags & tf_intersection) != 0 {
		s_list := c.store.type_list_slice(sd.scalar0, sd.scalar1)
		t_list := c.store.type_list_slice(td.scalar0, td.scalar1)
		mut s_matched := [16]bool{}
		mut t_matched := [16]bool{}
		mut sa := unsafe { &mem.ScratchArena(nil) }
		mut s_mark := mem.ScratchMark{}
		if s_list.len > 16 || t_list.len > 16 {
			sa = ctx.ensure_scratch_arena_ptr()
			s_mark = sa.mark()
		}
		mut s_m := if s_list.len > 16 {
			inf_scratch_alloc_zeroed[bool](mut sa, s_list.len)
		} else {
			ptr_view(unsafe { &s_matched[0] }, s_list.len)
		}
		mut t_m := if t_list.len > 16 {
			inf_scratch_alloc_zeroed[bool](mut sa, t_list.len)
		} else {
			ptr_view(unsafe { &t_matched[0] }, t_list.len)
		}
		mut matched_any := false
		for ti_idx, tm in t_list {
			if c.ctx_has_type_param(mut ctx, tm) {
				continue
			}
			for si_idx, sm in s_list {
				if sm == tm || (c.is_type_assignable_to(sm, tm) && c.is_type_assignable_to(tm, sm)) {
					s_m[si_idx] = true
					t_m[ti_idx] = true
					matched_any = true
				}
			}
		}
		if matched_any {
			if s_list.len <= 16 && t_list.len <= 16 {
				mut rem_s_buf := [16]mem.TypeId{}
				mut rem_s_n := 0
				for si_idx, sm in s_list {
					if !s_m[si_idx] {
						rem_s_buf[rem_s_n] = sm
						rem_s_n++
					}
				}
				mut rem_t_buf := [16]mem.TypeId{}
				mut rem_t_n := 0
				for ti_idx, tm in t_list {
					if !t_m[ti_idx] {
						rem_t_buf[rem_t_n] = tm
						rem_t_n++
					}
				}
				if rem_s_n > 0 && rem_t_n > 0 {
					eff_source := if rem_s_n == 1 {
						rem_s_buf[0]
					} else {
						c.get_intersection_type(ptr_view(unsafe { &rem_s_buf[0] }, rem_s_n))
					}
					for ri in 0 .. rem_t_n {
						tm := rem_t_buf[ri]
						if c.ctx_has_type_param(mut ctx, tm) {
							c.infer_types(mut ctx, eff_source, tm, contravariant, depth + 1)
						}
					}
				}
				return
			}
			mut rem_s := inf_scratch_alloc_empty[mem.TypeId](mut sa, s_list.len)
			for si_idx, sm in s_list {
				if !s_m[si_idx] {
					inf_scratch_push(mut rem_s, mut sa, sm)
				}
			}
			mut rem_t := inf_scratch_alloc_empty[mem.TypeId](mut sa, t_list.len)
			for ti_idx, tm in t_list {
				if !t_m[ti_idx] {
					inf_scratch_push(mut rem_t, mut sa, tm)
				}
			}
			if rem_s.len > 0 && rem_t.len > 0 {
				eff_source := if rem_s.len == 1 {
					rem_s[0]
				} else {
					c.get_intersection_type(rem_s)
				}
				for tm in rem_t {
					if c.ctx_has_type_param(mut ctx, tm) {
						c.infer_types(mut ctx, eff_source, tm, contravariant, depth + 1)
					}
				}
			}
			sa.rewind(s_mark)
			return
		}
		if !isnil(sa) {
			sa.rewind(s_mark)
		}
	}
	for ti in 0 .. td.scalar1 {
		tm := c.store.type_list_at(td.scalar0 + ti)
		if c.ctx_has_type_param(mut ctx, tm) {
			c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
		}
	}
}

@[noinline]
fn (mut c Checker) infer_types_tuple_to_tuple(mut ctx InferenceContext, sd &TypeData, td &TypeData, contravariant bool, depth int) {
	s_len := int(sd.scalar1)
	t_len := int(td.scalar1)
	for i in 0 .. t_len {
		te := c.store.tuple_elem_at(td.scalar0 + u32(i))
		if te.is_rest || te.flags == elem_variadic {
			trailing_t := t_len - 1 - i
			s_mid_end := s_len - trailing_t
			if s_mid_end < i {
				break
			}
			for k in 0 .. trailing_t {
				se_tail := c.store.tuple_elem_at(sd.scalar0 + u32(s_mid_end + k))
				te_tail := c.store.tuple_elem_at(td.scalar0 + u32(i + 1 + k))
				se_tail_ty := if se_tail.is_optional && !te_tail.is_optional
					&& c.strict_null_checks() {
					c.get_optional_type(se_tail.element_type, true)
				} else {
					se_tail.element_type
				}
				c.infer_types(mut ctx, se_tail_ty, te_tail.element_type, contravariant,
					depth + 1)
			}
			n_rest := s_mid_end - i
			if n_rest > 0 {
				if n_rest <= 8 {
					mut s_rest := [8]TupleElementInfo{}
					for j in 0 .. n_rest {
						s_rest[j] = c.store.tuple_elem_at(sd.scalar0 + u32(i + j))
					}
					rest_tuple := c.store.create_tuple_type(ptr_view(unsafe { &s_rest[0] },
						n_rest), false, mem.nil_type_id)
					c.infer_types(mut ctx, rest_tuple, te.element_type, contravariant,
						depth + 1)
				} else {
					mut rest_elems := []TupleElementInfo{cap: n_rest}
					for j in i .. s_mid_end {
						rest_elems << c.store.tuple_elem_at(sd.scalar0 + u32(j))
					}
					rest_tuple := c.store.create_tuple_type(rest_elems, false, mem.nil_type_id)
					unsafe {
						rest_elems.free()
					}
					c.infer_types(mut ctx, rest_tuple, te.element_type, contravariant,
						depth + 1)
				}
			} else if c.store.kind(te.element_type) == .type_parameter
				&& c.ctx_has_type_param(mut ctx, te.element_type) {
				empty_tup := c.store.create_tuple_type(empty_view[TupleElementInfo](),
					false, mem.nil_type_id)
				c.infer_types(mut ctx, empty_tup, te.element_type, contravariant, depth + 1)
			}
			break
		}
		if i < s_len {
			se := c.store.tuple_elem_at(sd.scalar0 + u32(i))
			c.infer_types(mut ctx, se.element_type, te.element_type, contravariant, depth + 1)
		}
	}
}

@[noinline]
fn (mut c Checker) infer_obj_single_sig_slow(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int, unrel_tag u64, unrel_meta u64, cseq0 u32, dseq0 u32, lim0 u32) bool {
	if (td.object_flags & of_single_signature_type) != 0 {
		t_sig := mem.SignatureId(td.scalar0)
		sm := if sm_hit := c.store.get_members(source) {
			sm_hit
		} else {
			c.resolve_members_for_infer_slow(source)
		}
		if sm.call_sigs_len > 0 {
			c.infer_from_signature(mut ctx, c.store.sig_list_at(sm.call_sigs_start),
				t_sig, contravariant, depth)
		}
		return true
	}
	if (sd.object_flags & of_single_signature_type) != 0 {
		s_sig := mem.SignatureId(sd.scalar0)
		tm := if tm_hit := c.store.get_members(target) {
			tm_hit
		} else {
			c.resolve_members_for_infer_slow(target)
		}
		if tm.call_sigs_len == 1 {
			c.infer_from_signature(mut ctx, s_sig, c.store.sig_list_at(tm.call_sigs_start),
				contravariant, depth)
			return true
		}
		if tm.call_sigs_len == 0 {
			if c.resolving_members.count() == 0 && c.rules.cycle_seq == cseq0
				&& c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0 {
				c.mark_definitely_unrelated(source, target, unrel_tag, unrel_meta)
			}
			return true
		}
	}
	return false
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_obj_lazy_source_slow(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, tm &ResolvedMembers, tm_ptr &PropertyInfo, has_prop_tp_mask bool, prop_tp_mask u64, has_unit_prop bool, contravariant bool, depth int, unrel_tag u64, unrel_meta u64, cseq0 u32, dseq0 u32, lim0 u32) bool {
	mut need_cnt := if has_prop_tp_mask && !has_unit_prop {
		bits.ones_count_64(prop_tp_mask)
	} else {
		0
	}
	if !(has_prop_tp_mask && !has_unit_prop) {
		for ti in 0 .. tm.props_len {
			tp := if !isnil(tm_ptr) {
				unsafe { tm_ptr[ti] }
			} else {
				c.store.prop_at(tm.props_start + ti)
			}
			need_check := (has_unit_prop && (c.store.flags(tp.prop_type) & tf_unit) != 0)
				|| (if has_prop_tp_mask {
					(prop_tp_mask & (u64(1) << u32(ti))) != 0
				} else {
					c.ctx_has_type_param(mut ctx, tp.prop_type)
				})
			if need_check {
				need_cnt++
				if need_cnt > 8 {
					break
				}
			}
		}
	}
	if need_cnt > 8 {
		return false
	}
	mut lazy_ok := true
	mut s_found_cnt := 0
	mut s_tidx := [8]u32{}
	mut s_props := [8]PropertyInfo{}
	if has_prop_tp_mask && !has_unit_prop {
		mut pm := prop_tp_mask
		for pm != 0 {
			ti := bits.trailing_zeros_64(pm)
			pm &= pm - 1
			tp := if !isnil(tm_ptr) {
				unsafe { tm_ptr[ti] }
			} else {
				c.store.prop_at(tm.props_start + ti)
			}
			s_lres := c.try_get_property_of_type_lazy(source, tp.name_atom)
			if s_lres.status == .fallback {
				lazy_ok = false
				break
			}
			if s_lres.status == .found {
				sp := c.instantiate_this_in_prop_to(source, source, s_lres.prop)
				s_tidx[s_found_cnt] = u32(ti)
				s_props[s_found_cnt] = sp
				s_found_cnt++
			}
		}
	} else {
		for ti in 0 .. tm.props_len {
			tp := if !isnil(tm_ptr) {
				unsafe { tm_ptr[ti] }
			} else {
				c.store.prop_at(tm.props_start + ti)
			}
			need_check := (has_unit_prop && (c.store.flags(tp.prop_type) & tf_unit) != 0)
				|| (if has_prop_tp_mask {
					(prop_tp_mask & (u64(1) << u32(ti))) != 0
				} else {
					c.ctx_has_type_param(mut ctx, tp.prop_type)
				})
			if !need_check {
				continue
			}
			s_lres := c.try_get_property_of_type_lazy(source, tp.name_atom)
			if s_lres.status == .fallback {
				lazy_ok = false
				break
			}
			if s_lres.status == .found {
				sp := c.instantiate_this_in_prop_to(source, source, s_lres.prop)
				if has_unit_prop && (c.store.flags(tp.prop_type) & tf_unit) != 0
					&& (c.store.flags(sp.prop_type) & tf_unit) != 0
					&& sp.prop_type != tp.prop_type
					&& !c.is_type_assignable_to(sp.prop_type, tp.prop_type) {
					if c.resolving_members.count() == 0 && c.rules.cycle_seq == cseq0
						&& c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0 {
						c.mark_definitely_unrelated(source, target, unrel_tag, unrel_meta)
					}
					return true
				}
				if !has_prop_tp_mask || (prop_tp_mask & (u64(1) << u32(ti))) != 0 {
					s_tidx[s_found_cnt] = ti
					s_props[s_found_cnt] = sp
					s_found_cnt++
				}
			}
		}
	}
	if !lazy_ok {
		return false
	}
	prev_ph := ctx.memo_param_hit
	su0 := ctx.skip_unrel_seq
	ctx.memo_param_hit = false
	for fi in 0 .. s_found_cnt {
		ti := s_tidx[fi]
		tp := if !isnil(tm_ptr) {
			unsafe { tm_ptr[ti] }
		} else {
			c.store.prop_at(tm.props_start + ti)
		}
		if !has_prop_tp_mask && !c.ctx_has_type_param(mut ctx, tp.prop_type) {
			continue
		}
		c.infer_types(mut ctx, s_props[fi].prop_type, tp.prop_type, contravariant, depth + 1)
	}
	produced_hit := ctx.memo_param_hit
	ctx.memo_param_hit = prev_ph || produced_hit
	if !produced_hit && ctx.skip_unrel_seq == su0 && !ctx.tp_seen_cycle && !ctx.blocked
		&& !ctx.sw_active {
		c.mark_infer_obj_unrelated_slow(source, target, unrel_tag, unrel_meta, cseq0,
			dseq0, lim0)
	}
	return true
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_obj_unit_mismatch_slow(source mem.TypeId, target mem.TypeId, sm &ResolvedMembers, tm &ResolvedMembers, tm_ptr &PropertyInfo, has_unit_mask bool, unit_prop_mask u64, unrel_tag u64, unrel_meta u64, cseq0 u32, dseq0 u32, lim0 u32) bool {
	if has_unit_mask {
		mut m := unit_prop_mask
		for m != 0 {
			ti := bits.trailing_zeros_64(m)
			m &= m - 1
			tp := if !isnil(tm_ptr) {
				unsafe { tm_ptr[ti] }
			} else {
				c.store.prop_at(tm.props_start + ti)
			}
			if sp := c.store.find_property_in_members(sm, tp.name_atom) {
				if (c.store.flags(sp.prop_type) & tf_unit) != 0
					&& sp.prop_type != tp.prop_type
					&& !c.is_type_assignable_to(sp.prop_type, tp.prop_type) {
					if c.resolving_members.count() == 0 && c.rules.cycle_seq == cseq0
						&& c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0 {
						c.mark_definitely_unrelated(source, target, unrel_tag, unrel_meta)
					}
					return true
				}
			}
		}
		return false
	}
	for ti in 0 .. tm.props_len {
		tp := if !isnil(tm_ptr) {
			unsafe { tm_ptr[ti] }
		} else {
			c.store.prop_at(tm.props_start + ti)
		}
		if (c.store.flags(tp.prop_type) & tf_unit) != 0 {
			if sp := c.store.find_property_in_members(sm, tp.name_atom) {
				if (c.store.flags(sp.prop_type) & tf_unit) != 0
					&& sp.prop_type != tp.prop_type
					&& !c.is_type_assignable_to(sp.prop_type, tp.prop_type) {
					if c.resolving_members.count() == 0 && c.rules.cycle_seq == cseq0
						&& c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0 {
						c.mark_definitely_unrelated(source, target, unrel_tag, unrel_meta)
					}
					return true
				}
			}
		}
	}
	return false
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_obj_indices_and_sigs_slow(mut ctx InferenceContext, source mem.TypeId, sm &ResolvedMembers, tm &ResolvedMembers, contravariant bool, depth int) {
	// Index signature inference (e.g., Record<K, V> / { [key: string]: T })
	if tm.indices_len > 0 {
		sm_ptr := if sm.props_len > 0 {
			c.store.props.view_ptr(sm.props_start, sm.props_len)
		} else {
			unsafe { &PropertyInfo(nil) }
		}
		for t_ix_i in 0 .. tm.indices_len {
			t_ix := c.store.index_at(tm.indices_start + t_ix_i)
			if !c.ctx_has_type_param(mut ctx, t_ix.value_type) {
				continue
			}
			is_num_idx := (c.store.flags(t_ix.key_type) & tf_number) != 0
			if c.store.kind(t_ix.value_type) == .type_parameter
				&& sm.props_len + sm.indices_len > 1 {
				mut ix_tys := []mem.TypeId{cap: int(sm.props_len + sm.indices_len)}
				for si in 0 .. sm.props_len {
					sp := if !isnil(sm_ptr) {
						unsafe { sm_ptr[si] }
					} else {
						c.store.prop_at(sm.props_start + si)
					}
					if is_num_idx && !is_numeric_prop_atom(c.atom_text(sp.name_atom)) {
						continue
					}
					sp_ty := if sp.is_optional() && c.strict_null_checks()
						&& !c.exact_optional_property_types() {
						c.get_optional_type(sp.prop_type, true)
					} else {
						sp.prop_type
					}
					ix_tys << sp_ty
				}
				for si in 0 .. sm.indices_len {
					s_ix := c.store.index_at(sm.indices_start + si)
					if is_num_idx && (c.store.flags(s_ix.key_type) & tf_number) == 0 {
						continue
					}
					ix_tys << s_ix.value_type
				}
				if ix_tys.len > 0 {
					u_ty := c.get_union_type(ix_tys)
					c.infer_types(mut ctx, u_ty, t_ix.value_type, contravariant, depth + 1)
				}
				unsafe {
					ix_tys.free()
				}
				continue
			}
			for si in 0 .. sm.props_len {
				sp := if !isnil(sm_ptr) {
					unsafe { sm_ptr[si] }
				} else {
					c.store.prop_at(sm.props_start + si)
				}
				if is_num_idx && !is_numeric_prop_atom(c.atom_text(sp.name_atom)) {
					continue
				}
				sp_ty := if sp.is_optional() && c.strict_null_checks()
					&& !c.exact_optional_property_types() {
					c.get_optional_type(sp.prop_type, true)
				} else {
					sp.prop_type
				}
				c.infer_types(mut ctx, sp_ty, t_ix.value_type, contravariant, depth + 1)
			}
			for si in 0 .. sm.indices_len {
				s_ix := c.store.index_at(sm.indices_start + si)
				if is_num_idx && (c.store.flags(s_ix.key_type) & tf_number) == 0 {
					continue
				}
				c.infer_types(mut ctx, s_ix.value_type, t_ix.value_type, contravariant, depth + 1)
			}
			if sm.indices_len == 0 {
				if mapped_val := c.get_mapped_index_value_type(source, is_num_idx, 0) {
					c.infer_types(mut ctx, mapped_val, t_ix.value_type, contravariant,
						depth + 1)
				}
			}
		}
	}

	// Call signatures
	if sm.call_sigs_len > 0 && tm.call_sigs_len > 0 {
		if tm.call_sigs_len == 1 {
			c.infer_from_signature(mut ctx, c.store.sig_list_at(sm.call_sigs_start),
				c.store.sig_list_at(tm.call_sigs_start), contravariant, depth)
		} else {
			n_sigs := if sm.call_sigs_len < tm.call_sigs_len {
				sm.call_sigs_len
			} else {
				tm.call_sigs_len
			}
			s_base := sm.call_sigs_len - n_sigs
			t_base := tm.call_sigs_len - n_sigs
			for si_k in 0 .. n_sigs {
				c.infer_from_signature(mut ctx, c.store.sig_list_at(sm.call_sigs_start + s_base + si_k),
					c.store.sig_list_at(tm.call_sigs_start + t_base + si_k), contravariant,
					depth)
			}
		}
	}
	// Construct signatures
	if sm.ctor_sigs_len > 0 && tm.ctor_sigs_len > 0 {
		if tm.ctor_sigs_len == 1 {
			c.infer_from_signature(mut ctx, c.store.sig_list_at(sm.ctor_sigs_start),
				c.store.sig_list_at(tm.ctor_sigs_start), contravariant, depth)
		} else {
			n_sigs := if sm.ctor_sigs_len < tm.ctor_sigs_len {
				sm.ctor_sigs_len
			} else {
				tm.ctor_sigs_len
			}
			s_base := sm.ctor_sigs_len - n_sigs
			t_base := tm.ctor_sigs_len - n_sigs
			for si_k in 0 .. n_sigs {
				c.infer_from_signature(mut ctx, c.store.sig_list_at(sm.ctor_sigs_start + s_base + si_k),
					c.store.sig_list_at(tm.ctor_sigs_start + t_base + si_k), contravariant,
					depth)
			}
		}
	}
}

@[noinline]
fn (mut c Checker) mark_infer_obj_unrelated_slow(source mem.TypeId, target mem.TypeId, unrel_tag u64, unrel_meta u64, cseq0 u32, dseq0 u32, lim0 u32) {
	if unrel_tag != 0 && c.resolving_members.count() == 0 && c.rules.cycle_seq == cseq0
		&& c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0 {
		c.mark_definitely_unrelated(source, target, unrel_tag, unrel_meta)
	}
}

@[noinline]
fn (mut c Checker) resolve_members_for_infer_slow(ty mem.TypeId) &ResolvedMembers {
	return c.resolve_structured_type_members(ty)
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_object_to_object(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) {
	unrel_tag, unrel_meta := c.unrelated_gen_tag(mut ctx, contravariant)
	if unrel_tag != 0 && c.is_definitely_unrelated(source, target, unrel_tag, unrel_meta) {
		return
	}
	cseq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	if (td.object_flags & of_single_signature_type) != 0
		|| (sd.object_flags & of_single_signature_type) != 0 {
		if c.infer_obj_single_sig_slow(mut ctx, source, target, sd, td, contravariant,
			depth, unrel_tag, unrel_meta, cseq0, dseq0, lim0) {
			return
		}
	}
	tm := if tm_hit := c.store.get_members(target) {
		tm_hit
	} else {
		c.resolve_members_for_infer_slow(target)
	}
	if tm.props_len == 0 && tm.indices_len == 0 && tm.call_sigs_len == 0
		&& tm.ctor_sigs_len == 0 {
		c.mark_infer_obj_unrelated_slow(source, target, unrel_tag, unrel_meta, cseq0,
			dseq0, lim0)
		return
	}
	mut cached_sm := unsafe { &ResolvedMembers(nil) }
	if sm_empty := c.store.get_members(source) {
		if (sm_empty.props_len == 0 && sm_empty.indices_len == 0
			&& sm_empty.call_sigs_len == 0 && sm_empty.ctor_sigs_len == 0)
			|| (sm_empty.props_len == 0 && tm.indices_len == 0
				&& (sm_empty.call_sigs_len == 0 || tm.call_sigs_len == 0)
				&& (sm_empty.ctor_sigs_len == 0 || tm.ctor_sigs_len == 0)) {
			c.mark_infer_obj_unrelated_slow(source, target, unrel_tag, unrel_meta, cseq0,
				dseq0, lim0)
			return
		}
		cached_sm = sm_empty
	}
	tm_ptr := if tm.props_len > 0 {
		c.store.props.view_ptr(tm.props_start, tm.props_len)
	} else {
		unsafe { &PropertyInfo(nil) }
	}
	mut any_tp := tm.call_sigs_len > 0 || tm.ctor_sigs_len > 0
	mut prop_tp_mask := u64(0)
	mut unit_prop_mask := u64(0)
	mut has_prop_tp_mask := false
	mut has_unit_prop := false
	if tm.props_len > 0 {
		if tm.props_len <= 64 {
			has_prop_tp_mask = true
			for ti in 0 .. tm.props_len {
				pt := if !isnil(tm_ptr) {
					unsafe { tm_ptr[ti].prop_type }
				} else {
					c.store.prop_at(tm.props_start + ti).prop_type
				}
				ptd := c.store.get(pt)
				if (ptd.flags & tf_unit) != 0 {
					has_unit_prop = true
					unit_prop_mask |= u64(1) << u32(ti)
				}
				if (ptd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) == 0
					&& (c.store.known_tp_var_mask_from_data(pt, ptd) & 4) == 0
					&& (if ptd.kind == .type_parameter {
						ctx.find_param_index(pt) >= 0
					} else {
						c.ctx_has_type_param_nonprim(mut ctx, pt, ptd)
					}) {
					any_tp = true
					prop_tp_mask |= u64(1) << u32(ti)
				}
			}
		} else {
			for ti in 0 .. tm.props_len {
				pt := if !isnil(tm_ptr) {
					unsafe { tm_ptr[ti].prop_type }
				} else {
					c.store.prop_at(tm.props_start + ti).prop_type
				}
				ptd := c.store.get(pt)
				if !has_unit_prop && (ptd.flags & tf_unit) != 0 {
					has_unit_prop = true
				}
				if !any_tp && (ptd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) == 0
					&& (c.store.known_tp_var_mask_from_data(pt, ptd) & 4) == 0
					&& (if ptd.kind == .type_parameter {
						ctx.find_param_index(pt) >= 0
					} else {
						c.ctx_has_type_param_nonprim(mut ctx, pt, ptd)
					}) {
					any_tp = true
					if has_unit_prop {
						break
					}
				}
			}
		}
	}
	if !any_tp {
		for t_ix_i in 0 .. tm.indices_len {
			if c.ctx_has_type_param(mut ctx, c.store.index_at(tm.indices_start + t_ix_i).value_type) {
				any_tp = true
				break
			}
		}
	}
	if !any_tp {
		c.mark_infer_obj_unrelated_slow(source, target, unrel_tag, unrel_meta, cseq0,
			dseq0, lim0)
		return
	}
	if tm.indices_len == 0 && tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0
		&& tm.props_len > 0 && c.store.get_members_id(source) == 0
		&& (sd.kind == .type_reference
			|| (sd.kind == .object && (sd.object_flags & of_instantiated) != 0
				&& sd.type0 != mem.nil_type_id && sd.scalar0 != 0)) {
		if c.infer_obj_lazy_source_slow(mut ctx, source, target, tm, tm_ptr, has_prop_tp_mask,
			prop_tp_mask, has_unit_prop, contravariant, depth, unrel_tag, unrel_meta,
			cseq0, dseq0, lim0) {
			return
		}
	}
	sm := if !isnil(cached_sm) {
		cached_sm
	} else if sm_hit := c.store.get_members(source) {
		sm_hit
	} else {
		c.resolve_members_for_infer_slow(source)
	}

	// Skip mismatched discriminated union branches (e.g. TransformOptional vs Transform)
	if has_unit_prop {
		if c.infer_obj_unit_mismatch_slow(source, target, sm, tm, tm_ptr, has_prop_tp_mask,
			unit_prop_mask, unrel_tag, unrel_meta, cseq0, dseq0, lim0) {
			return
		}
	}

	prev_ph := ctx.memo_param_hit
	su0 := ctx.skip_unrel_seq
	ctx.memo_param_hit = false
	mut matched_any := false
	if has_prop_tp_mask {
		sm_ptr_fast := if sm.props_len > 0 && sm.props_len < 24 {
			c.store.props.view_ptr(sm.props_start, sm.props_len)
		} else {
			unsafe { &PropertyInfo(nil) }
		}
		mut m := prop_tp_mask
		mut next_si := u32(0)
		for m != 0 {
			ti := bits.trailing_zeros_64(m)
			m &= m - 1
			tp := if !isnil(tm_ptr) {
				unsafe { tm_ptr[ti] }
			} else {
				c.store.prop_at(tm.props_start + ti)
			}
			if !isnil(sm_ptr_fast) {
				if next_si < sm.props_len
					&& unsafe { sm_ptr_fast[next_si].name_atom == tp.name_atom } {
					sp_fast := unsafe { sm_ptr_fast[next_si] }
					next_si++
					matched_any = true
					c.infer_types(mut ctx, sp_fast.prop_type, tp.prop_type, contravariant,
						depth + 1)
					continue
				}
				for si in 0 .. sm.props_len {
					sp_fast := unsafe { sm_ptr_fast[si] }
					if sp_fast.name_atom == tp.name_atom {
						next_si = si + 1
						matched_any = true
						c.infer_types(mut ctx, sp_fast.prop_type, tp.prop_type, contravariant,
							depth + 1)
						break
					}
				}
			} else if sp := c.store.find_property_in_members(sm, tp.name_atom) {
				matched_any = true
				c.infer_types(mut ctx, sp.prop_type, tp.prop_type, contravariant, depth + 1)
			}
		}
	} else {
		for ti in 0 .. tm.props_len {
			tp := if !isnil(tm_ptr) {
				unsafe { tm_ptr[ti] }
			} else {
				c.store.prop_at(tm.props_start + ti)
			}
			if !c.ctx_has_type_param(mut ctx, tp.prop_type) {
				continue
			}
			if sp := c.store.find_property_in_members(sm, tp.name_atom) {
				matched_any = true
				c.infer_types(mut ctx, sp.prop_type, tp.prop_type, contravariant, depth + 1)
			}
		}
	}

	if tm.indices_len > 0 || (sm.call_sigs_len > 0 && tm.call_sigs_len > 0)
		|| (sm.ctor_sigs_len > 0 && tm.ctor_sigs_len > 0) {
		c.infer_obj_indices_and_sigs_slow(mut ctx, source, sm, tm, contravariant, depth)
		produced_hit := ctx.memo_param_hit
		ctx.memo_param_hit = prev_ph || produced_hit
		if !produced_hit && ctx.skip_unrel_seq == su0 && !ctx.tp_seen_cycle
			&& !ctx.blocked && !ctx.sw_active {
			c.mark_infer_obj_unrelated_slow(source, target, unrel_tag, unrel_meta, cseq0,
				dseq0, lim0)
		}
	} else {
		produced_hit := ctx.memo_param_hit
		ctx.memo_param_hit = prev_ph || produced_hit
		if !matched_any || (!produced_hit && ctx.skip_unrel_seq == su0 && !ctx.tp_seen_cycle
			&& !ctx.blocked && !ctx.sw_active) {
			c.mark_infer_obj_unrelated_slow(source, target, unrel_tag, unrel_meta, cseq0,
				dseq0, lim0)
		}
	}
}

@[direct_array_access; noinline]
fn (ctx &InferenceContext) has_visited_pair_slow(vkey u64, contravariant bool) bool {
	if contravariant {
		n := ctx.visited_neg_small_len
		if n <= 6 {
			bit := u64(1) << (u32(fast_mix64(vkey)) & 63)
			if (ctx.visited_neg_few & bit) == 0 {
				return false
			}
			for i in 0 .. int(n) {
				if ctx.visited_neg_keys[i] == vkey {
					return true
				}
			}
			return false
		}
		if ctx.visited_neg_open_cnt != u16(0xffff) {
			gen := ctx.visited_neg_open_gen
			mask := ctx.visited_neg_open.len - 1
			mut idx := int(fast_mix64(vkey)) & mask
			for _ in 0 .. 32 {
				e := ctx.visited_neg_open[idx]
				if e.gen != gen {
					return false
				}
				if e.key == vkey {
					return true
				}
				idx = (idx + 1) & mask
			}
			return false
		}
		return ctx.visited_neg.contains(vkey)
	}
	n := ctx.visited_pos_small_len
	if n <= 6 {
		bit := u64(1) << (u32(fast_mix64(vkey)) & 63)
		if (ctx.visited_pos_few & bit) == 0 {
			return false
		}
		for i in 0 .. int(n) {
			if ctx.visited_pos_keys[i] == vkey {
				return true
			}
		}
		return false
	}
	if ctx.visited_pos_open_cnt != u16(0xffff) {
		gen := ctx.visited_pos_open_gen
		mask := ctx.visited_pos_open.len - 1
		mut idx := int(fast_mix64(vkey)) & mask
		for _ in 0 .. 32 {
			e := ctx.visited_pos_open[idx]
			if e.gen != gen {
				return false
			}
			if e.key == vkey {
				return true
			}
			idx = (idx + 1) & mask
		}
		return false
	}
	return ctx.visited_pos.contains(vkey)
}

@[inline]
fn (ctx &InferenceContext) has_visited_pair(vkey u64, contravariant bool) bool {
	if contravariant {
		if _likely_(ctx.visited_neg_small_len == 0) {
			return false
		}
		return ctx.has_visited_pair_slow(vkey, true)
	}
	if _likely_(ctx.visited_pos_small_len == 0) {
		return false
	}
	return ctx.has_visited_pair_slow(vkey, false)
}

@[inline]
fn wim_fixed_mask(ctx &InferenceContext) u32 {
	mut fm := u32(0)
	for i in 0 .. ctx.inferences.len {
		if ctx.inferences[i].is_fixed {
			fm |= u32(1) << i
		}
	}
	return fm
}

@[direct_array_access; inline]
fn wim_hash_no_prior_no_fixed_le8(ctx &InferenceContext, source mem.TypeId, target mem.TypeId, base_meta u32, n_inf int) u64 {
	mut h := (u64(u32(source)) << 32) | u64(u32(target))
	h = fast_mix64(h ^ (u64(base_meta) * u64(0x9e37_79b9_7f4a_7c15)))
	for i in 0 .. n_inf {
		h = fast_mix64(h ^ u64(u32(ctx.inferences[i].type_parameter)))
	}
	return h
}

@[direct_array_access; noinline]
fn wim_append_prior_key(mut m WorkerInferMemo, ctx &InferenceContext, start_klen int, start_h u64) (bool, u64) {
	mut klen := start_klen
	mut h := start_h
	mut tot := 0
	n_inf := ctx.inferences.len
	for i in 0 .. n_inf {
		inf := &ctx.inferences[i]
		c_len := inf.candidates.len
		cc_len := inf.contra_candidates.len
		fc_len := inf.fallback_candidates.len
		added := c_len + cc_len + fc_len
		tot += added
		if tot > wim_max_prior_cands || klen + 3 + added > 120 {
			return false, 0
		}
		m.key_scratch[klen] = u32(c_len)
		h = fast_mix64(h ^ u64(u32(c_len)))
		klen++
		for t in inf.candidates {
			v := u32(t)
			m.key_scratch[klen] = v
			h = fast_mix64(h ^ u64(v))
			klen++
		}
		m.key_scratch[klen] = u32(cc_len)
		h = fast_mix64(h ^ u64(u32(cc_len)))
		klen++
		for t in inf.contra_candidates {
			v := u32(t)
			m.key_scratch[klen] = v
			h = fast_mix64(h ^ u64(v))
			klen++
		}
		m.key_scratch[klen] = u32(fc_len)
		h = fast_mix64(h ^ u64(u32(fc_len)))
		klen++
		for t in inf.fallback_candidates {
			v := u32(t)
			m.key_scratch[klen] = v
			h = fast_mix64(h ^ u64(v))
			klen++
		}
	}
	m.key_scratch_len = u8(klen)
	return true, h
}

@[direct_array_access; noinline]
fn wim_build_key(mut m WorkerInferMemo, ctx &InferenceContext, source mem.TypeId, target mem.TypeId, base_meta u32, fixed_mask u32, has_prior bool) (bool, u64) {
	mut klen := 0
	n_inf := ctx.inferences.len
	seed_meta := base_meta & ~(u32(1) << 6)
	mut h := (u64(u32(source)) << 32) | u64(u32(target))
	h = fast_mix64(h ^ (u64(seed_meta) * u64(0x9e37_79b9_7f4a_7c15)))
	if n_inf > 8 {
		m.key_scratch[klen] = fixed_mask
		h = fast_mix64(h ^ u64(fixed_mask))
		klen++
	}
	for i in 0 .. n_inf {
		v := u32(ctx.inferences[i].type_parameter)
		m.key_scratch[klen] = v
		h = fast_mix64(h ^ u64(v))
		klen++
	}
	if fixed_mask != 0 {
		for i in 0 .. n_inf {
			if ctx.inferences[i].is_fixed {
				v := u32(ctx.inferences[i].inferred_type)
				m.key_scratch[klen] = v
				h = fast_mix64(h ^ u64(v))
				klen++
			}
		}
	}
	if has_prior {
		return wim_append_prior_key(mut m, ctx, klen, h)
	}
	m.key_scratch_len = u8(klen)
	return true, h
}

@[direct_array_access; inline]
fn (mut ctx InferenceContext) wim_replay_deltas(m &WorkerInferMemo, delta_start u32, delta_len u16) {
	if delta_len == 0 || isnil(m.deltas) {
		return
	}
	start := int(delta_start)
	end := start + int(delta_len)
	if end > int(m.deltas_len) {
		return
	}
	ctx.memo_param_hit = true
	ctx.has_any_candidate = true
	for i in start .. end {
		d := unsafe { m.deltas[i] }
		idx := int(d.tp_idx)
		if idx < ctx.inferences.len && !ctx.inferences[idx].is_fixed {
			match d.bucket {
				0 {
					if !arr_contains_type_id(ctx.inferences[idx].candidates, d.ty) {
						if _likely_(ctx.inferences[idx].candidates.len < ctx.inferences[idx].candidates.cap) {
							unsafe {
								(&mem.TypeId(ctx.inferences[idx].candidates.data))[ctx.inferences[idx].candidates.len] = d.ty
								ctx.inferences[idx].candidates.len++
							}
						} else {
							mut a := ctx.ensure_arena_ptr()
							inf_arena_push_type_id(mut ctx.inferences[idx].candidates,
								mut a, d.ty)
						}
					} else if _unlikely_(ctx.memo_recording) {
						ctx.memo_ext_hit = true
					}
				}
				1 {
					if !arr_contains_type_id(ctx.inferences[idx].contra_candidates, d.ty) {
						if _likely_(ctx.inferences[idx].contra_candidates.len < ctx.inferences[idx].contra_candidates.cap) {
							unsafe {
								(&mem.TypeId(ctx.inferences[idx].contra_candidates.data))[ctx.inferences[idx].contra_candidates.len] = d.ty
								ctx.inferences[idx].contra_candidates.len++
							}
						} else {
							mut a := ctx.ensure_arena_ptr()
							inf_arena_push_type_id(mut ctx.inferences[idx].contra_candidates,
								mut a, d.ty)
						}
					} else if _unlikely_(ctx.memo_recording) {
						ctx.memo_ext_hit = true
					}
				}
				else {
					if !arr_contains_type_id(ctx.inferences[idx].fallback_candidates, d.ty) {
						if _likely_(ctx.inferences[idx].fallback_candidates.len < ctx.inferences[idx].fallback_candidates.cap) {
							unsafe {
								(&mem.TypeId(ctx.inferences[idx].fallback_candidates.data))[ctx.inferences[idx].fallback_candidates.len] = d.ty
								ctx.inferences[idx].fallback_candidates.len++
							}
						} else {
							mut a := ctx.ensure_arena_ptr()
							inf_arena_push_type_id(mut ctx.inferences[idx].fallback_candidates,
								mut a, d.ty)
						}
					} else if _unlikely_(ctx.memo_recording) {
						ctx.memo_ext_hit = true
					}
				}
			}
		}
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) wim_commit(mut m WorkerInferMemo, mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, depth int, param_hit bool, use_key_pool bool, key_hash u64, base_meta u32, has_prior bool, fixed_mask u32, ok_k bool, base_packed &u64, cseq0 u32, dseq0 u32, lim0 u32, diag0 int, sup0 bool) {
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			if has_prior {
				pw.infer_memo_commit_prior_calls++
			} else {
				pw.infer_memo_commit_empty_calls++
			}
		}
	}
	if ctx.memo_ext_hit || ctx.tp_seen_cycle || ctx.blocked || c.resolving_members.count() > 0
		|| c.rules.cycle_seq != cseq0 || c.def_cycle_seq != dseq0 || c.rules.limit_seq != lim0
		|| c.file_diagnostics.len != diag0 || c.suppressed_diag_hit != sup0 {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.infer_memo_commit_skips++
			}
		}
		return
	}
	if param_hit && !ok_k {
		return
	}
	n_inf := ctx.inferences.len
	mut commit_meta := base_meta
	mut commit_use_pool := use_key_pool
	mut commit_hash := key_hash
	mut commit_has_prior := has_prior
	if !param_hit {
		commit_has_prior = false
		commit_meta = base_meta & ~(u32(1) << 6)
		commit_use_pool = fixed_mask != 0 || n_inf > 2
		if !commit_use_pool {
			tp0 := ctx.inferences[0].type_parameter
			tp1 := if n_inf >= 2 { ctx.inferences[1].type_parameter } else { mem.nil_type_id }
			commit_hash = fast_mix64(((u64(u32(source)) << 32) | u64(u32(target))) ^ (u64(commit_meta) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(tp0)) * u64(0xbf58_476d_1ce4_e5b9)) ^ u64(u32(tp1)))
		} else if has_prior {
			if fixed_mask == 0 && n_inf <= 8 {
				commit_hash = wim_hash_no_prior_no_fixed_le8(ctx, source, target, commit_meta,
					n_inf)
			} else {
				ok_b, bh := wim_build_key(mut m, ctx, source, target, commit_meta, fixed_mask,
					false)
				if !ok_b {
					return
				}
				commit_hash = bh
			}
		}
	}
	direct_commit_le8 := commit_use_pool && !commit_has_prior && fixed_mask == 0 && n_inf <= 8
	mut total_added := 0
	if param_hit {
		if !commit_has_prior {
			for i in 0 .. n_inf {
				inf := &ctx.inferences[i]
				total_added += inf.candidates.len + inf.contra_candidates.len + inf.fallback_candidates.len
			}
		} else {
			for i in 0 .. n_inf {
				pk := unsafe { base_packed[i] }
				bc := int(pk & 0xffff)
				bcc := int((pk >> 16) & 0xffff)
				bfc := int((pk >> 32) & 0xffff)
				inf := &ctx.inferences[i]
				total_added += (inf.candidates.len - bc) + (inf.contra_candidates.len - bcc) + (inf.fallback_candidates.len - bfc)
			}
		}
		if total_added > wim_max_deltas_per_walk {
			return
		}
	}
	ks_len := if direct_commit_le8 { n_inf } else { int(m.key_scratch_len) }
	if (commit_use_pool && int(m.key_pool_len) + ks_len > wim_max_keys_u32)
		|| int(m.deltas_len) + total_added > wim_max_deltas {
		m.key_pool_len = 0
		m.deltas_len = 0
		unsafe {
			vmemset(m.slots, 0, wim_slots * int(sizeof(WorkerInferMemoSlot)))
		}
	}
	mut k_start := u32(0)
	mut k_len := u16(0)
	if commit_use_pool {
		k_start = m.key_pool_len
		k_len = u16(ks_len)
		if direct_commit_le8 {
			for i in 0 .. n_inf {
				unsafe {
					m.key_pool[int(k_start) + i] = u32(ctx.inferences[i].type_parameter)
				}
			}
		} else {
			unsafe {
				C.memcpy(&m.key_pool[int(k_start)], &m.key_scratch[0], u64(ks_len) * u64(sizeof(u32)))
			}
		}
		m.key_pool_len += u32(ks_len)
	}
	d_start := m.deltas_len
	if total_added > 0 {
		mut d_pos := int(d_start)
		if !commit_has_prior {
			for i in 0 .. n_inf {
				inf := &ctx.inferences[i]
				for cand in inf.candidates {
					unsafe {
						m.deltas[d_pos] = InferMemoDelta{
							tp_idx: u16(i)
							bucket: 0
							ty:     cand
						}
					}
					d_pos++
				}
				for cand in inf.contra_candidates {
					unsafe {
						m.deltas[d_pos] = InferMemoDelta{
							tp_idx: u16(i)
							bucket: 1
							ty:     cand
						}
					}
					d_pos++
				}
				for cand in inf.fallback_candidates {
					unsafe {
						m.deltas[d_pos] = InferMemoDelta{
							tp_idx: u16(i)
							bucket: 2
							ty:     cand
						}
					}
					d_pos++
				}
			}
		} else {
			for i in 0 .. n_inf {
				pk := unsafe { base_packed[i] }
				bc := int(pk & 0xffff)
				bcc := int((pk >> 16) & 0xffff)
				bfc := int((pk >> 32) & 0xffff)
				inf := &ctx.inferences[i]
				for j in bc .. inf.candidates.len {
					unsafe {
						m.deltas[d_pos] = InferMemoDelta{
							tp_idx: u16(i)
							bucket: 0
							ty:     inf.candidates[j]
						}
					}
					d_pos++
				}
				for j in bcc .. inf.contra_candidates.len {
					unsafe {
						m.deltas[d_pos] = InferMemoDelta{
							tp_idx: u16(i)
							bucket: 1
							ty:     inf.contra_candidates[j]
						}
					}
					d_pos++
				}
				for j in bfc .. inf.fallback_candidates.len {
					unsafe {
						m.deltas[d_pos] = InferMemoDelta{
							tp_idx: u16(i)
							bucket: 2
							ty:     inf.fallback_candidates[j]
						}
					}
					d_pos++
				}
			}
		}
		m.deltas_len = u32(d_pos)
	}
	max_rd := if ctx.memo_max_depth > 255 { u32(255) } else { u32(ctx.memo_max_depth) }
	full_meta := commit_meta | (if ctx.memo_depth_capped { u32(1) << 7 } else { u32(0) }) | (max_rd << 16) | (u32(depth & 0x0f) << 24)
	tp0 := if n_inf >= 1 { ctx.inferences[0].type_parameter } else { mem.nil_type_id }
	tp1 := if n_inf >= 2 { ctx.inferences[1].type_parameter } else { mem.nil_type_id }
	slot := WorkerInferMemoSlot{
		source:      source
		target:      target
		tp0:         tp0
		tp1:         tp1
		key_hash:    commit_hash
		meta:        full_meta
		key_start:   k_start
		key_len:     k_len
		delta_start: d_start
		delta_len:   u16(total_added)
	}
	b := int(commit_hash & wim_bucket_mask) << 1
	unsafe {
		mut s0 := &m.slots[b]
		if (s0.meta >> 31) == 0 || (s0.source == source && s0.target == target && s0.key_hash == commit_hash) {
			*s0 = slot
		} else {
			mut s1 := &m.slots[b + 1]
			if (s1.meta >> 31) == 0 || (s1.source == source && s1.target == target && s1.key_hash == commit_hash) {
				*s1 = slot
			} else {
				*s1 = *s0
				*s0 = slot
			}
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			if commit_has_prior {
				pw.infer_memo_commit_prior_ok++
			} else {
				pw.infer_memo_commit_empty_ok++
			}
		}
	}
}

@[direct_array_access; inline]
fn wim_slot_matches(m &WorkerInferMemo, s &WorkerInferMemoSlot, source mem.TypeId, target mem.TypeId, key_hash u64, base_meta u32, use_key_pool bool, tp0 mem.TypeId, tp1 mem.TypeId, depth int) bool {
	if (s.meta >> 31) == 0 || s.source != source || s.target != target || s.key_hash != key_hash {
		return false
	}
	if (s.meta & u32(0x8000_007f | 0x0000_ff00)) != base_meta {
		return false
	}
	start_d := int((s.meta >> 24) & 0x0f)
	if start_d != depth {
		if (s.meta & (u32(1) << 7)) != 0 {
			return false
		}
		max_rd := int((s.meta >> 16) & 0xff)
		if depth + max_rd >= 6 {
			return false
		}
	}
	if !use_key_pool {
		return s.key_len == 0 && s.tp0 == tp0 && s.tp1 == tp1
	}
	if int(s.key_len) != int(m.key_scratch_len) {
		return false
	}
	ks := int(s.key_start)
	if ks + int(s.key_len) > int(m.key_pool_len) {
		return false
	}
	for i in 0 .. int(s.key_len) {
		if unsafe { m.key_pool[ks + i] } != m.key_scratch[i] {
			return false
		}
	}
	return true
}

@[direct_array_access; inline]
fn wim_slot_matches_tp_pool(m &WorkerInferMemo, s &WorkerInferMemoSlot, ctx &InferenceContext, source mem.TypeId, target mem.TypeId, key_hash u64, base_meta u32, n_inf int, depth int) bool {
	if (s.meta >> 31) == 0 || s.source != source || s.target != target || s.key_hash != key_hash {
		return false
	}
	if (s.meta & u32(0x8000_007f | 0x0000_ff00)) != base_meta {
		return false
	}
	start_d := int((s.meta >> 24) & 0x0f)
	if start_d != depth {
		if (s.meta & (u32(1) << 7)) != 0 {
			return false
		}
		max_rd := int((s.meta >> 16) & 0xff)
		if depth + max_rd >= 6 {
			return false
		}
	}
	if int(s.key_len) != n_inf {
		return false
	}
	ks := int(s.key_start)
	if ks + n_inf > int(m.key_pool_len) {
		return false
	}
	for i in 0 .. n_inf {
		if unsafe { m.key_pool[ks + i] } != u32(ctx.inferences[i].type_parameter) {
			return false
		}
	}
	return true
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_after_memo_saving_key(mut m WorkerInferMemo, mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) {
	saved_klen := m.key_scratch_len
	mut saved_key := [128]u32{}
	if saved_klen > 0 {
		unsafe {
			C.memcpy(&saved_key[0], &m.key_scratch[0], u64(saved_klen) * u64(sizeof(u32)))
		}
	}
	c.infer_types_after_memo(mut ctx, source, target, sd, td, contravariant, depth)
	if saved_klen > 0 {
		m.key_scratch_len = saved_klen
		unsafe {
			C.memcpy(&m.key_scratch[0], &saved_key[0], u64(saved_klen) * u64(sizeof(u32)))
		}
	}
}

@[inline]
fn sw_visit_hash(source mem.TypeId, target mem.TypeId, key_bits u32) u64 {
	return fast_mix64(((u64(u32(source)) << 32) | u64(u32(target))) ^ (u64(key_bits) * u64(0x9e37_79b9_7f4a_7c15)))
}

@[inline]
fn sw_fixed_sig(ctx &InferenceContext) u64 {
	mut h := u64(0x517c_c1b7_2722_0a95)
	for i in 0 .. ctx.inferences.len {
		if ctx.inferences[i].is_fixed {
			h = fast_mix64(h ^ (u64(u32(i)) << 32) ^ u64(u32(ctx.inferences[i].inferred_type)))
		}
	}
	return h
}

@[direct_array_access; inline]
fn sw_lookup_visit(w &SwLastWalk, source mem.TypeId, target mem.TypeId, key_bits u32) int {
	n := w.visits_len
	if n <= 8 {
		h := sw_visit_hash(source, target, key_bits)
		if ((w.few >> (h >> 58)) & 1) == 0 {
			return -1
		}
		for i in 0 .. n {
			v := unsafe { &w.visits[i] }
			if v.source == source && v.target == target && (v.meta & 9) == key_bits {
				return i
			}
		}
		return -1
	}
	if w.slots_len == 0 || isnil(w.slots) {
		return -1
	}
	h := sw_visit_hash(source, target, key_bits)
	mask := w.slots_mask
	tag := w.slots_gen | u32((h >> 44) & 0xfffff)
	mut idx := u32(h) & mask
	for _ in 0 .. int(mask) + 1 {
		sl := unsafe { w.slots[int(idx)] }
		if sl.tag == tag {
			v := unsafe { &w.visits[int(sl.visit)] }
			if v.source == source && v.target == target && (v.meta & 9) == key_bits {
				return int(sl.visit)
			}
		} else if (sl.tag ^ tag) >= sw_gen_step {
			return -1
		}
		idx = (idx + 1) & mask
	}
	return -1
}

@[direct_array_access; noinline]
fn sw_rec_fill_slots(mut w SwLastWalk) {
	mut new_len := 64
	need := (w.visits_len + 1) * 4
	for new_len < need {
		new_len <<= 1
	}
	if w.slots_len < new_len || isnil(w.slots) {
		if !isnil(w.slots) {
			mem.free_noscan(w.slots)
		}
		w.slots = mem.alloc_noscan_array[SwHashSlot](new_len)
		w.slots_len = new_len
		w.slots_gen = sw_gen_step
	} else {
		new_len = w.slots_len
		w.slots_gen += sw_gen_step
		if w.slots_gen == 0 {
			unsafe {
				vmemset(w.slots, 0, w.slots_len * int(sizeof(SwHashSlot)))
			}
			w.slots_gen = sw_gen_step
		}
	}
	w.slots_mask = u32(new_len - 1)
	mask := w.slots_mask
	for i in 0 .. w.visits_len {
		v := unsafe { &w.visits[i] }
		h := sw_visit_hash(v.source, v.target, v.meta & 9)
		tag := w.slots_gen | u32((h >> 44) & 0xfffff)
		mut idx := u32(h) & mask
		mut dup := false
		for (unsafe { w.slots[int(idx)].tag } ^ tag) < sw_gen_step {
			if unsafe { w.slots[int(idx)].tag } == tag {
				ev := unsafe { &w.visits[int(w.slots[int(idx)].visit)] }
				if ev.source == v.source && ev.target == v.target && (ev.meta & 9) == (v.meta & 9) {
					dup = true
					break
				}
			}
			idx = (idx + 1) & mask
		}
		if !dup {
			unsafe {
				w.slots[int(idx)] = SwHashSlot{
					visit: u32(i)
					tag:   tag
				}
			}
		}
	}
}

@[direct_array_access; inline]
fn sw_rec_insert_visit(mut w SwLastWalk, vi u32, source mem.TypeId, target mem.TypeId, key_bits u32) {
	if w.visits_len <= 8 {
		h := sw_visit_hash(source, target, key_bits)
		w.few |= u64(1) << (h >> 58)
		return
	}
	if w.visits_len == 9 || u32(w.visits_len) > (w.slots_mask >> 1) {
		sw_rec_fill_slots(mut w)
		return
	}
	h := sw_visit_hash(source, target, key_bits)
	mask := w.slots_mask
	tag := w.slots_gen | u32((h >> 44) & 0xfffff)
	mut idx := u32(h) & mask
	for (unsafe { w.slots[int(idx)].tag } ^ tag) < sw_gen_step {
		if unsafe { w.slots[int(idx)].tag } == tag {
			ev := unsafe { &w.visits[int(w.slots[int(idx)].visit)] }
			if ev.source == source && ev.target == target && (ev.meta & 9) == key_bits {
				return
			}
		}
		idx = (idx + 1) & mask
	}
	unsafe {
		w.slots[int(idx)] = SwHashSlot{
			visit: vi
			tag:   tag
		}
	}
}

@[noinline]
fn sw_grow_visits(mut w SwLastWalk) {
	new_cap := if w.visits_cap < 256 { 256 } else { w.visits_cap << 1 }
	nb := mem.alloc_noscan_array[SwVisit](new_cap)
	if !isnil(w.visits) {
		if w.visits_len > 0 {
			unsafe {
				C.memcpy(nb, w.visits, u64(w.visits_len) * u64(sizeof(SwVisit)))
			}
		}
		mem.free_noscan(w.visits)
	}
	w.visits = nb
	w.visits_cap = new_cap
}

@[noinline]
fn sw_grow_calls(mut w SwLastWalk, need int) {
	mut new_cap := if w.calls_cap < 512 { 512 } else { w.calls_cap << 1 }
	for new_cap < need {
		new_cap <<= 1
	}
	nb := mem.alloc_noscan_array[u32](new_cap)
	if !isnil(w.calls) {
		if w.calls_len > 0 {
			unsafe {
				C.memcpy(nb, w.calls, u64(w.calls_len) * u64(sizeof(u32)))
			}
		}
		mem.free_noscan(w.calls)
	}
	w.calls = nb
	w.calls_cap = new_cap
}

@[noinline]
fn sw_grow_open(mut m WorkerInferMemo) {
	new_cap := if m.sw_open_cap < 128 { 128 } else { m.sw_open_cap << 1 }
	nb := mem.alloc_noscan_array[u32](new_cap)
	if !isnil(m.sw_open) {
		if m.sw_open_len > 0 {
			unsafe {
				C.memcpy(nb, m.sw_open, u64(m.sw_open_len) * u64(sizeof(u32)))
			}
		}
		mem.free_noscan(m.sw_open)
	}
	m.sw_open = nb
	m.sw_open_cap = new_cap
}

@[direct_array_access; inline]
fn sw_keep_calls(mut w SwLastWalk, open &u32, open_len int, first_open int) u32 {
	off := u32(w.calls_len)
	cnt := open_len - first_open
	need := w.calls_len + 1 + cnt
	if need > w.calls_cap {
		sw_grow_calls(mut w, need)
	}
	unsafe {
		w.calls[w.calls_len] = u32(cnt)
		for i in 0 .. cnt {
			w.calls[w.calls_len + 1 + i] = open[first_open + i]
		}
	}
	w.calls_len = need
	return off
}

@[direct_array_access; inline]
fn sw_find_walk(m &WorkerInferMemo, ctx &InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool) int {
	want_meta := u8(if contravariant { 1 } else { 0 }) | u8(if ctx.skip_identical { 2 } else { 0 }) | u8(4)
	fsig := sw_fixed_sig(ctx)
	for i in 0 .. wim_sw_slots {
		if (m.sw_pinned_mask & (u8(1) << u8(i))) != 0 {
			continue
		}
		w := unsafe { &m.sw_walks[i] }
		if w.meta == want_meta && w.source == source && w.target == target
			&& w.tp_sig == ctx.tp_sig && w.fixed_sig == fsig {
			return i
		}
	}
	return -1
}

@[direct_array_access; noinline]
fn (mut c Checker) sw_note_same_walk_repeat(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool) {
	m := c.ensure_worker_infer_memo()
	key_bits := (if contravariant { u32(1) } else { u32(0) }) | (if ctx.skip_identical {
		u32(8)
	} else {
		u32(0)
	})
	vi := sw_lookup_visit(&m.sw_rec, source, target, key_bits)
	if vi < 0 || (unsafe { m.sw_rec.visits[vi].meta } & 6) != 6 {
		ctx.sw_non_same_repeat = true
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) sw_walk_enter(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool) (bool, u32, u32, bool) {
	m := c.ensure_worker_infer_memo()
	w := unsafe { &m.sw_walks[int(ctx.sw_walk_idx)] }
	key_bits := (if contravariant { u32(1) } else { u32(0) }) | (if ctx.skip_identical {
		u32(8)
	} else {
		u32(0)
	})
	if ctx.sw_is_same {
		if ctx.sw_next_start < ctx.sw_next_end {
			vi := unsafe { w.calls[int(ctx.sw_next_start)] }
			v := unsafe { &w.visits[int(vi)] }
			if v.source == source && v.target == target && (v.meta & 9) == key_bits {
				ctx.sw_next_start++
				if (v.meta & 2) != 0 {
					if v.end > ctx.sw_passed {
						ctx.sw_passed = v.end
					}
					return true, 0, 0, false
				}
				old_s := ctx.sw_next_start
				old_e := ctx.sw_next_end
				if vi + 1 > ctx.sw_passed {
					ctx.sw_passed = vi + 1
				}
				cnt := unsafe { w.calls[int(v.calls)] }
				ctx.sw_next_start = v.calls + 1
				ctx.sw_next_end = v.calls + 1 + cnt
				return false, old_s, old_e, true
			}
		}
		ctx.sw_is_same = false
	}
	vi := sw_lookup_visit(w, source, target, key_bits)
	if vi >= 0 && u32(vi) < ctx.sw_passed && (unsafe { w.visits[vi].meta } & 2) != 0 {
		return true, 0, 0, false
	}
	return false, 0, 0, false
}

@[inline]
fn (mut c Checker) sw_walk_exit(mut ctx InferenceContext, saved_s u32, saved_e u32, had_ls bool) {
	if had_ls {
		ctx.sw_is_same = ctx.sw_is_same && ctx.sw_next_start == ctx.sw_next_end
		ctx.sw_next_start = saved_s
		ctx.sw_next_end = saved_e
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) sw_rec_enter(mut m WorkerInferMemo, mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool) (u32, int, bool, bool, bool, bool, bool, u32, u32, u32, int, bool) {
	vi := u32(m.sw_rec.visits_len)
	first_open := m.sw_open_len
	key_bits := (if contravariant { u32(1) } else { u32(0) }) | (if ctx.skip_identical {
		u32(8)
	} else {
		u32(0)
	})
	if m.sw_rec.visits_len >= m.sw_rec.visits_cap {
		sw_grow_visits(mut m.sw_rec)
	}
	unsafe {
		m.sw_rec.visits[m.sw_rec.visits_len] = SwVisit{
			source: source
			target: target
			meta:   key_bits
		}
	}
	m.sw_rec.visits_len++
	sw_rec_insert_visit(mut m.sw_rec, vi, source, target, key_bits)
	s_ph := ctx.memo_param_hit
	s_eh := ctx.memo_ext_hit
	s_dc := ctx.memo_depth_capped
	s_ft := ctx.sw_found_tp
	s_nsr := ctx.sw_non_same_repeat
	ctx.memo_param_hit = false
	ctx.memo_ext_hit = false
	ctx.memo_depth_capped = false
	ctx.sw_found_tp = false
	ctx.sw_non_same_repeat = false
	return vi, first_open, s_ph, s_eh, s_dc, s_ft, s_nsr, c.rules.cycle_seq, c.def_cycle_seq, c.rules.limit_seq, c.file_diagnostics.len, c.suppressed_diag_hit
}

@[direct_array_access; noinline]
fn (mut c Checker) sw_rec_exit(mut m WorkerInferMemo, mut ctx InferenceContext, vi u32, first_open int, s_ph bool, s_eh bool, s_dc bool, s_ft bool, s_nsr bool, cseq0 u32, dseq0 u32, lim0 u32, diag0 int, sup0 bool) {
	is_same := !ctx.memo_param_hit && !ctx.memo_ext_hit && !ctx.memo_depth_capped
		&& !ctx.sw_found_tp && !ctx.sw_non_same_repeat && !ctx.tp_seen_cycle && !ctx.blocked
		&& c.resolving_members.count() == 0 && c.rules.cycle_seq == cseq0
		&& c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0
		&& c.file_diagnostics.len == diag0 && c.suppressed_diag_hit == sup0
	if int(vi) < m.sw_rec.visits_len {
		mut v := unsafe { &m.sw_rec.visits[int(vi)] }
		v.end = u32(m.sw_rec.visits_len)
		if is_same {
			v.meta |= 6
		} else {
			v.meta |= 4
			if ctx.sw_recording {
				v.calls = sw_keep_calls(mut m.sw_rec, m.sw_open, m.sw_open_len, first_open)
			}
		}
	}
	if first_open <= m.sw_open_len {
		m.sw_open_len = first_open
	}
	if m.sw_open_len >= m.sw_open_cap {
		sw_grow_open(mut m)
	}
	unsafe {
		m.sw_open[m.sw_open_len] = vi
	}
	m.sw_open_len++
	ctx.memo_param_hit = s_ph || ctx.memo_param_hit
	ctx.memo_ext_hit = s_eh || ctx.memo_ext_hit
	ctx.memo_depth_capped = s_dc || ctx.memo_depth_capped
	ctx.sw_found_tp = s_ft || ctx.sw_found_tp
	ctx.sw_non_same_repeat = s_nsr || ctx.sw_non_same_repeat
}

@[direct_array_access; noinline]
fn (mut c Checker) sw_rec_begin(mut m WorkerInferMemo, mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool) {
	m.sw_busy = true
	m.sw_rec.visits_len = 0
	m.sw_rec.calls_len = 0
	m.sw_open_len = 0
	m.sw_rec.few = 0
	m.sw_rec.source = source
	m.sw_rec.target = target
	m.sw_rec.tp_sig = ctx.tp_sig
	m.sw_rec.fixed_sig = sw_fixed_sig(ctx)
	m.sw_rec.meta = u8(if contravariant { 1 } else { 0 }) | u8(if ctx.skip_identical {
		2
	} else {
		0
	}) | u8(4)
	if isnil(m.sw_rec.slots) {
		m.sw_rec.slots = mem.alloc_noscan_array[SwHashSlot](64)
		m.sw_rec.slots_len = 64
		m.sw_rec.slots_mask = 63
		m.sw_rec.slots_gen = sw_gen_step
	} else {
		m.sw_rec.slots_gen += sw_gen_step
		if m.sw_rec.slots_gen == 0 {
			unsafe {
				vmemset(m.sw_rec.slots, 0, m.sw_rec.slots_len * int(sizeof(SwHashSlot)))
			}
			m.sw_rec.slots_gen = sw_gen_step
		}
	}
	ctx.sw_recording = true
	ctx.sw_found_tp = false
	ctx.sw_non_same_repeat = false
}

@[direct_array_access; noinline]
fn (mut c Checker) sw_rec_end(mut m WorkerInferMemo, mut ctx InferenceContext, steps u32) {
	was_rec := ctx.sw_recording
	ctx.sw_recording = false
	m.sw_busy = false
	if !was_rec || steps < wim_min_steps || m.sw_rec.visits_len < 3
		|| m.sw_rec.visits_len > wim_sw_max_visits {
		return
	}
	m.sw_rec.root_calls_off = sw_keep_calls(mut m.sw_rec, m.sw_open, m.sw_open_len, 0)
	mut victim := -1
	mut best_stamp := u64(0xffff_ffff_ffff_ffff)
	for i in 0 .. wim_sw_slots {
		if (m.sw_pinned_mask & (u8(1) << u8(i))) != 0 {
			continue
		}
		if (m.sw_walks[i].meta & 4) == 0 {
			victim = i
			break
		}
		if m.sw_walks[i].stamp < best_stamp {
			best_stamp = m.sw_walks[i].stamp
			victim = i
		}
	}
	if victim < 0 {
		return
	}
	m.sw_stamp++
	m.sw_rec.stamp = m.sw_stamp
	tmp := m.sw_walks[victim]
	m.sw_walks[victim] = m.sw_rec
	m.sw_rec = tmp
}

@[direct_array_access; noinline]
fn (mut c Checker) sw_run_second_walk(mut m WorkerInferMemo, mut ctx InferenceContext, sw_idx int, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool) {
	pin := u8(1) << u8(sw_idx)
	m.sw_pinned_mask |= pin
	w := unsafe { &m.sw_walks[sw_idx] }
	cnt := unsafe { w.calls[int(w.root_calls_off)] }
	ctx.sw_active = true
	ctx.sw_walk_idx = i8(sw_idx)
	ctx.sw_is_same = true
	ctx.sw_passed = 0
	ctx.sw_next_start = w.root_calls_off + 1
	ctx.sw_next_end = w.root_calls_off + 1 + cnt
	c.infer_types_after_memo(mut ctx, source, target, sd, td, contravariant, 0)
	ctx.sw_active = false
	ctx.sw_walk_idx = -1
	m.sw_pinned_mask &= ~pin
	m.sw_stamp++
	m.sw_walks[sw_idx].stamp = m.sw_stamp
}

@[noinline]
fn sw_seen_rotate_slow(mut m WorkerInferMemo) {
	m.sw_seen_active ^= 1
	m.sw_seen_count = 0
	unsafe {
		vmemset(&m.sw_seen[int(m.sw_seen_active)][0], 0, 256 * int(sizeof(u64)))
	}
}

@[direct_array_access; inline]
fn sw_seen_has_and_set(mut m WorkerInferMemo, ctx &InferenceContext, source mem.TypeId, target mem.TypeId) bool {
	h := fast_mix64(((u64(u32(source)) << 32) | u64(u32(target))) ^ ctx.tp_sig)
	w1 := (h >> 6) & 255
	b1 := u64(1) << (h & 63)
	w2 := (h >> 18) & 255
	b2 := u64(1) << ((h >> 12) & 63)
	cur_idx := int(m.sw_seen_active & 1)
	if (m.sw_seen[cur_idx][w1] & b1) != 0 && (m.sw_seen[cur_idx][w2] & b2) != 0 {
		return true
	}
	prev_idx := cur_idx ^ 1
	seen_prev := (m.sw_seen[prev_idx][w1] & b1) != 0 && (m.sw_seen[prev_idx][w2] & b2) != 0
	m.sw_seen[cur_idx][w1] |= b1
	m.sw_seen[cur_idx][w2] |= b2
	m.sw_seen_count++
	if _unlikely_(m.sw_seen_count >= sw_seen_rotate_limit) {
		sw_seen_rotate_slow(mut m)
	}
	return seen_prev
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_memo_miss_no_prior(mut m WorkerInferMemo, mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int, key_hash u64, base_meta u32, use_key_pool bool) bool {
	// 3. Check SecondWalk at depth == 0.
	if depth == 0 && !ctx.memo_recording && !ctx.sw_recording && !ctx.sw_active {
		sw_idx := sw_find_walk(m, ctx, source, target, contravariant)
		if sw_idx >= 0 {
			c.sw_run_second_walk(mut m, mut ctx, sw_idx, source, target, sd, td, contravariant)
			return true
		}
	}

	if ctx.memo_recording || ctx.sw_recording || ctx.memo_walk_seq >= u32(0xffff_fffe) {
		return false
	}

	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.infer_memo_misses++
		}
	}
	prev_param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = false
	ctx.memo_ext_hit = false
	ctx.memo_depth_capped = false
	ctx.memo_start_depth = u8(depth)
	ctx.memo_max_depth = 0
	ctx.memo_cur_tag = ctx.memo_walk_seq
	ctx.memo_walk_seq++
	ctx.memo_recording = true
	sw_rec_started := depth == 0 && !m.sw_busy && sw_seen_has_and_set(mut m, ctx, source, target)
	if sw_rec_started {
		c.sw_rec_begin(mut m, mut ctx, source, target, contravariant)
	}
	steps0 := ctx.memo_steps
	cseq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	diag0 := c.file_diagnostics.len
	sup0 := c.suppressed_diag_hit

	c.infer_types_after_memo(mut ctx, source, target, sd, td, contravariant, depth)
	st_taken := ctx.memo_steps - steps0
	if sw_rec_started {
		c.sw_rec_end(mut m, mut ctx, st_taken)
	}
	ctx.memo_recording = false
	ctx.memo_cur_tag = 0
	param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = prev_param_hit || param_hit
	if st_taken >= wim_min_steps {
		c.wim_commit(mut m, mut ctx, source, target, depth, param_hit, use_key_pool,
			key_hash, base_meta, false, 0, true, unsafe { nil }, cseq0, dseq0, lim0,
			diag0, sup0)
	}
	return true
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_memo_try_general(mut m WorkerInferMemo, mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) bool {
	n_inf := ctx.inferences.len
	fixed_mask := wim_fixed_mask(ctx)
	has_prior := ctx.has_any_candidate
	base_meta := (u32(1) << 31) | u32(n_inf) | (if contravariant { u32(1) << 4 } else { u32(0) }) | (if ctx.skip_identical {
		u32(1) << 5
	} else {
		u32(0)
	}) | (if has_prior { u32(1) << 6 } else { u32(0) }) | ((fixed_mask & 0xff) << 8)
	tp0 := ctx.inferences[0].type_parameter
	tp1 := if n_inf >= 2 { ctx.inferences[1].type_parameter } else { mem.nil_type_id }

	// 1. Check BLIND WorkerInferMemo key first (no prior_cands; handles !param_hit walks even when tot > 24).
	blind_meta := base_meta & ~(u32(1) << 6)
	blind_use_pool := fixed_mask != 0 || n_inf > 2
	blind_direct_le8 := blind_use_pool && fixed_mask == 0 && n_inf <= 8
	blind_prefix_built := blind_use_pool && !blind_direct_le8
	mut blind_hash := u64(0)
	mut ok_bk := true
	if !blind_use_pool {
		blind_hash = fast_mix64(((u64(u32(source)) << 32) | u64(u32(target))) ^ (u64(blind_meta) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(tp0)) * u64(0xbf58_476d_1ce4_e5b9)) ^ u64(u32(tp1)))
	} else if blind_direct_le8 {
		blind_hash = wim_hash_no_prior_no_fixed_le8(ctx, source, target, blind_meta,
			n_inf)
	} else {
		ok_bk, blind_hash = wim_build_key(mut m, ctx, source, target, blind_meta, fixed_mask,
			false)
	}
	if ok_bk {
		bb := int(blind_hash & wim_bucket_mask) << 1
		unsafe {
			bs0 := &m.slots[bb]
			bs1 := &m.slots[bb + 1]
			if blind_direct_le8 {
				if (!has_prior || bs0.delta_len == 0)
					&& wim_slot_matches_tp_pool(m, bs0, ctx, source, target, blind_hash,
					blind_meta, n_inf, depth) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (bs0.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if bs0.delta_len != 0 {
						ctx.wim_replay_deltas(m, bs0.delta_start, bs0.delta_len)
					}
					return true
				}
				if (!has_prior || bs1.delta_len == 0)
					&& wim_slot_matches_tp_pool(m, bs1, ctx, source, target, blind_hash,
					blind_meta, n_inf, depth) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (bs1.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if bs1.delta_len != 0 {
						ctx.wim_replay_deltas(m, bs1.delta_start, bs1.delta_len)
					}
					return true
				}
			} else {
				if (!has_prior || bs0.delta_len == 0)
					&& wim_slot_matches(m, bs0, source, target, blind_hash, blind_meta,
					blind_use_pool, tp0, tp1, depth) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (bs0.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if bs0.delta_len != 0 {
						ctx.wim_replay_deltas(m, bs0.delta_start, bs0.delta_len)
					}
					return true
				}
				if (!has_prior || bs1.delta_len == 0)
					&& wim_slot_matches(m, bs1, source, target, blind_hash, blind_meta,
					blind_use_pool, tp0, tp1, depth) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (bs1.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if bs1.delta_len != 0 {
						ctx.wim_replay_deltas(m, bs1.delta_start, bs1.delta_len)
					}
					return true
				}
			}
		}
	}

	// 2. If ctx already has prior candidates, check full key_pool slot.
	mut key_hash := blind_hash
	mut ok_k := ok_bk
	use_key_pool := has_prior || blind_use_pool
	if !has_prior && (!use_key_pool || blind_direct_le8) {
		return c.infer_types_memo_miss_no_prior(mut m, mut ctx, source, target, sd, td,
			contravariant, depth, key_hash, base_meta, use_key_pool)
	}
	if has_prior {
		if blind_prefix_built {
			if ok_bk {
				ok_k, key_hash = wim_append_prior_key(mut m, ctx, int(m.key_scratch_len),
					blind_hash)
			}
		} else {
			ok_k, key_hash = wim_build_key(mut m, ctx, source, target, base_meta, fixed_mask,
				true)
		}
		if ok_k {
			b := int(key_hash & wim_bucket_mask) << 1
			unsafe {
				s0 := &m.slots[b]
				if wim_slot_matches(m, s0, source, target, key_hash, base_meta, true,
					tp0, tp1, depth) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (s0.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if s0.delta_len != 0 {
						ctx.wim_replay_deltas(m, s0.delta_start, s0.delta_len)
					}
					return true
				}
				s1 := &m.slots[b + 1]
				if wim_slot_matches(m, s1, source, target, key_hash, base_meta, true,
					tp0, tp1, depth) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (s1.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if s1.delta_len != 0 {
						ctx.wim_replay_deltas(m, s1.delta_start, s1.delta_len)
					}
					return true
				}
			}
		}
	}

	// 3. Check SecondWalk at depth == 0.
	if depth == 0 && !ctx.memo_recording && !ctx.sw_recording && !ctx.sw_active {
		sw_idx := sw_find_walk(m, ctx, source, target, contravariant)
		if sw_idx >= 0 {
			c.sw_run_second_walk(mut m, mut ctx, sw_idx, source, target, sd, td, contravariant)
			return true
		}
	}

	if ctx.memo_recording || ctx.sw_recording || ctx.memo_walk_seq >= u32(0xffff_fffe) {
		return false
	}

	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.infer_memo_misses++
		}
	}
	mut base_packed := [15]u64{}
	if ok_k && has_prior {
		for i in 0 .. n_inf {
			inf := &ctx.inferences[i]
			base_packed[i] = u64(u16(inf.candidates.len)) | (u64(u16(inf.contra_candidates.len)) << 16) | (u64(u16(inf.fallback_candidates.len)) << 32)
		}
	}
	prev_param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = false
	ctx.memo_ext_hit = false
	ctx.memo_depth_capped = false
	ctx.memo_start_depth = u8(depth)
	ctx.memo_max_depth = 0
	ctx.memo_cur_tag = ctx.memo_walk_seq
	ctx.memo_walk_seq++
	ctx.memo_recording = true
	sw_rec_started := depth == 0 && !m.sw_busy && sw_seen_has_and_set(mut m, ctx, source, target)
	if sw_rec_started {
		c.sw_rec_begin(mut m, mut ctx, source, target, contravariant)
	}
	steps0 := ctx.memo_steps
	cseq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	diag0 := c.file_diagnostics.len
	sup0 := c.suppressed_diag_hit

	if ok_k && use_key_pool && (has_prior || !blind_direct_le8) {
		c.infer_types_after_memo_saving_key(mut m, mut ctx, source, target, sd, td,
			contravariant, depth)
	} else {
		c.infer_types_after_memo(mut ctx, source, target, sd, td, contravariant, depth)
	}
	st_taken := ctx.memo_steps - steps0
	if sw_rec_started {
		c.sw_rec_end(mut m, mut ctx, st_taken)
	}
	ctx.memo_recording = false
	ctx.memo_cur_tag = 0
	param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = prev_param_hit || param_hit
	if st_taken >= wim_min_steps {
		c.wim_commit(mut m, mut ctx, source, target, depth, param_hit, use_key_pool,
			key_hash, base_meta, has_prior, fixed_mask, ok_k, unsafe { &base_packed[0] },
			cseq0, dseq0, lim0, diag0, sup0)
	}
	return true
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_memo_try(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) bool {
	if c.resolving_members.count() > 0 || c.infer_depth >= 16 || ctx.inferences.len == 0
		|| ctx.inferences.len > 15 {
		return false
	}
	mut m := c.ensure_worker_infer_memo()
	if !wim_long_target_has(m, target) {
		if ctx.memo_recording || ctx.sw_recording || depth > 4 {
			return false
		}
		steps0 := ctx.memo_steps
		c.infer_types_after_memo(mut ctx, source, target, sd, td, contravariant, depth)
		if ctx.memo_steps - steps0 >= wim_lt_min_steps {
			wim_long_target_set(mut m, target)
		}
		return true
	}
	vkey := (u64(source) << 32) | u64(target)
	if ctx.has_visited_pair(vkey, contravariant) {
		if _unlikely_(ctx.memo_cur_tag != 0) {
			// Let normal infer_types_check_and_mark_visited set memo_ext_hit if needed
			return false
		}
		return true
	}
	// Specialized n_inf == 1 no-prior / no-fixed fast path: avoids wim_fixed_mask, tp1 setup,
	// wim_hash_no_prior_no_fixed_le8, wim_slot_matches call overhead, and base_packed[15] frame.
	if ctx.inferences.len == 1 && !ctx.has_any_candidate && !ctx.inferences[0].is_fixed {
		meta1 := (u32(1) << 31) | u32(1) | (if contravariant { u32(1) << 4 } else { u32(0) }) | (if ctx.skip_identical {
			u32(1) << 5
		} else {
			u32(0)
		})
		tp0 := ctx.inferences[0].type_parameter
		h1 := fast_mix64(vkey ^ (u64(meta1) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(tp0)) * u64(0xbf58_476d_1ce4_e5b9)))
		bb1 := int(h1 & wim_bucket_mask) << 1
		unsafe {
			s0 := &m.slots[bb1]
			if s0.key_hash == h1 && s0.source == source && s0.target == target && s0.tp0 == tp0
				&& (s0.meta & u32(0x8000_ff7f)) == meta1 {
				start_d := int((s0.meta >> 24) & 0x0f)
				if start_d == depth
					|| ((s0.meta & (u32(1) << 7)) == 0 && depth + int((s0.meta >> 16) & 0xff) < 6) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (s0.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if s0.delta_len != 0 {
						ctx.wim_replay_deltas(m, s0.delta_start, s0.delta_len)
					}
					return true
				}
			}
			s1 := &m.slots[bb1 + 1]
			if s1.key_hash == h1 && s1.source == source && s1.target == target && s1.tp0 == tp0
				&& (s1.meta & u32(0x8000_ff7f)) == meta1 {
				start_d := int((s1.meta >> 24) & 0x0f)
				if start_d == depth
					|| ((s1.meta & (u32(1) << 7)) == 0 && depth + int((s1.meta >> 16) & 0xff) < 6) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.infer_memo_hits++
						}
					}
					if _unlikely_(ctx.sw_recording && (s1.meta & (u32(1) << 7)) != 0) {
						ctx.memo_depth_capped = true
					}
					if s1.delta_len != 0 {
						ctx.wim_replay_deltas(m, s1.delta_start, s1.delta_len)
					}
					return true
				}
			}
		}
		return c.infer_types_memo_miss_no_prior(mut m, mut ctx, source, target, sd, td,
			contravariant, depth, h1, meta1, false)
	}
	return c.infer_types_memo_try_general(mut m, mut ctx, source, target, sd, td, contravariant,
		depth)
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_memo_commit_empty_prior(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, param_hit bool, cseq0 u32, dseq0 u32, lim0 u32, diag0 int, sup0 bool) {
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.infer_memo_commit_empty_calls++
		}
	}
	if ctx.memo_ext_hit || ctx.tp_seen_cycle || ctx.blocked || c.resolving_members.count() > 0
		|| c.rules.cycle_seq != cseq0 || c.def_cycle_seq != dseq0 || c.rules.limit_seq != lim0
		|| c.file_diagnostics.len != diag0 || c.suppressed_diag_hit != sup0 {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.infer_memo_commit_skips++
			}
		}
		return
	}
	if !param_hit {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.infer_memo_commit_empty_ok++
			}
		}
		if ctx.memo_entries.len == 0 {
			ctx.memo_entries = []InferMemoEntry{len: inf_memo_cache_size}
		}
		slot := int(inf_memo_slot(source, target))
		ctx.memo_entries[slot] = InferMemoEntry{
			source:      source
			target:      target
			tag:         ctx.memo_tag_for(c, contravariant, false)
			delta_start: 0
			delta_len:   0
			tp_sig:      ctx.tp_sig
		}
		return
	}
	n_inf := ctx.inferences.len
	mut total_added := 0
	for i in 0 .. n_inf {
		inf := &ctx.inferences[i]
		total_added += inf.candidates.len + inf.contra_candidates.len + inf.fallback_candidates.len
	}
	if total_added > 0 && total_added <= inf_memo_max_deltas_per_walk {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.infer_memo_commit_empty_ok++
			}
		}
		mut a := ctx.ensure_arena_ptr()
		if ctx.memo_entries.len == 0 {
			ctx.memo_entries = []InferMemoEntry{len: inf_memo_cache_size}
		}
		if ctx.memo_deltas.len + total_added > inf_memo_max_deltas_total {
			unsafe {
				ctx.memo_deltas.len = 0
			}
			ctx.memo_gen++
			if ctx.memo_gen == 0 {
				ctx.memo_gen = 1
			}
			ctx.memo_delta_gen++
			if ctx.memo_delta_gen == 0 {
				ctx.memo_delta_gen = 1
			}
		}
		d_start := u32(ctx.memo_deltas.len)
		for i in 0 .. n_inf {
			inf := &ctx.inferences[i]
			for j in 0 .. inf.candidates.len {
				inf_arena_push_delta(mut ctx.memo_deltas, mut a, InferMemoDelta{
					tp_idx: u16(i)
					bucket: 0
					ty:     inf.candidates[j]
				})
			}
			for j in 0 .. inf.contra_candidates.len {
				inf_arena_push_delta(mut ctx.memo_deltas, mut a, InferMemoDelta{
					tp_idx: u16(i)
					bucket: 1
					ty:     inf.contra_candidates[j]
				})
			}
			for j in 0 .. inf.fallback_candidates.len {
				inf_arena_push_delta(mut ctx.memo_deltas, mut a, InferMemoDelta{
					tp_idx: u16(i)
					bucket: 2
					ty:     inf.fallback_candidates[j]
				})
			}
		}
		slot := int(inf_memo_slot(source, target))
		ctx.memo_entries[slot] = InferMemoEntry{
			source:      source
			target:      target
			tag:         ctx.memo_tag_for(c, contravariant, false)
			delta_start: d_start
			delta_len:   u16(total_added)
			tp_sig:      ctx.tp_sig
		}
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_memo_commit_prior(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, param_hit bool, base_packed &u64, cseq0 u32, dseq0 u32, lim0 u32, diag0 int, sup0 bool) {
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.infer_memo_commit_prior_calls++
		}
	}
	if ctx.memo_ext_hit || ctx.tp_seen_cycle || ctx.blocked || c.resolving_members.count() > 0
		|| c.rules.cycle_seq != cseq0 || c.def_cycle_seq != dseq0 || c.rules.limit_seq != lim0
		|| c.file_diagnostics.len != diag0 || c.suppressed_diag_hit != sup0 {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.infer_memo_commit_skips++
			}
		}
		return
	}
	if !param_hit {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.infer_memo_commit_prior_ok++
			}
		}
		if ctx.memo_entries.len == 0 {
			ctx.memo_entries = []InferMemoEntry{len: inf_memo_cache_size}
		}
		slot := int(inf_memo_slot(source, target))
		ctx.memo_entries[slot] = InferMemoEntry{
			source:      source
			target:      target
			tag:         ctx.memo_tag_for(c, contravariant, true)
			delta_start: 0
			delta_len:   0
			tp_sig:      ctx.tp_sig
		}
		return
	}
	n_inf := ctx.inferences.len
	mut total_added := 0
	for i in 0 .. n_inf {
		pk := unsafe { base_packed[i] }
		bc := int(pk & 0xffff)
		bcc := int((pk >> 16) & 0xffff)
		bfc := int((pk >> 32) & 0xffff)
		inf := &ctx.inferences[i]
		total_added += (inf.candidates.len - bc) + (inf.contra_candidates.len - bcc) + (inf.fallback_candidates.len - bfc)
	}
	if total_added > 0 && total_added <= inf_memo_max_deltas_per_walk {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.infer_memo_commit_prior_ok++
			}
		}
		mut a := ctx.ensure_arena_ptr()
		if ctx.memo_entries.len == 0 {
			ctx.memo_entries = []InferMemoEntry{len: inf_memo_cache_size}
		}
		if ctx.memo_deltas.len + total_added > inf_memo_max_deltas_total {
			unsafe {
				ctx.memo_deltas.len = 0
			}
			ctx.memo_gen++
			if ctx.memo_gen == 0 {
				ctx.memo_gen = 1
			}
			ctx.memo_delta_gen++
			if ctx.memo_delta_gen == 0 {
				ctx.memo_delta_gen = 1
			}
		}
		d_start := u32(ctx.memo_deltas.len)
		for i in 0 .. n_inf {
			pk := unsafe { base_packed[i] }
			bc := int(pk & 0xffff)
			bcc := int((pk >> 16) & 0xffff)
			bfc := int((pk >> 32) & 0xffff)
			inf := &ctx.inferences[i]
			for j in bc .. inf.candidates.len {
				inf_arena_push_delta(mut ctx.memo_deltas, mut a, InferMemoDelta{
					tp_idx: u16(i)
					bucket: 0
					ty:     inf.candidates[j]
				})
			}
			for j in bcc .. inf.contra_candidates.len {
				inf_arena_push_delta(mut ctx.memo_deltas, mut a, InferMemoDelta{
					tp_idx: u16(i)
					bucket: 1
					ty:     inf.contra_candidates[j]
				})
			}
			for j in bfc .. inf.fallback_candidates.len {
				inf_arena_push_delta(mut ctx.memo_deltas, mut a, InferMemoDelta{
					tp_idx: u16(i)
					bucket: 2
					ty:     inf.fallback_candidates[j]
				})
			}
		}
		slot := int(inf_memo_slot(source, target))
		ctx.memo_entries[slot] = InferMemoEntry{
			source:      source
			target:      target
			tag:         ctx.memo_tag_for(c, contravariant, true)
			delta_start: d_start
			delta_len:   u16(total_added)
			tp_sig:      ctx.tp_sig
		}
	}
}

@[noinline]
fn (mut c Checker) infer_types_memo_root_with_prior(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool) {
	n_inf := ctx.inferences.len
	mut base_packed := [16]u64{}
	for i in 0 .. n_inf {
		inf := &ctx.inferences[i]
		base_packed[i] = u64(u16(inf.candidates.len)) | (u64(u16(inf.contra_candidates.len)) << 16) | (u64(u16(inf.fallback_candidates.len)) << 32)
	}
	prev_param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = false
	ctx.memo_ext_hit = false
	ctx.memo_cur_tag = ctx.memo_walk_seq
	ctx.memo_walk_seq++
	ctx.memo_recording = true
	steps0 := ctx.memo_steps
	cseq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	diag0 := c.file_diagnostics.len
	sup0 := c.suppressed_diag_hit

	c.infer_types(mut ctx, source, target, contravariant, 0)

	ctx.memo_recording = false
	ctx.memo_cur_tag = 0
	param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = prev_param_hit || param_hit
	if ctx.memo_steps - steps0 >= inf_memo_min_steps {
		c.infer_types_memo_commit_prior(mut ctx, source, target, contravariant, param_hit,
			unsafe { &base_packed[0] }, cseq0, dseq0, lim0, diag0, sup0)
	}
}

@[noinline]
fn (mut c Checker) infer_types_memo_root(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool) bool {
	if ctx.memo_entries.len > 0 {
		tag := ctx.memo_tag_for(c, contravariant, ctx.has_any_candidate)
		slot := int(inf_memo_slot(source, target))
		entry := ctx.memo_entries[slot]
		if entry.tp_sig == ctx.tp_sig && entry.tag == tag && entry.source == source
			&& entry.target == target {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.infer_memo_hits++
				}
			}
			if entry.delta_len == 0 {
				return true
			}
			ctx.replay_memo_entry(entry)
			return true
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.infer_memo_misses++
		}
	}
	if c.resolving_members.count() > 0 {
		return false
	}
	if ctx.has_any_candidate {
		c.infer_types_memo_root_with_prior(mut ctx, source, target, contravariant)
		return true
	}
	prev_param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = false
	ctx.memo_ext_hit = false
	ctx.memo_cur_tag = ctx.memo_walk_seq
	ctx.memo_walk_seq++
	ctx.memo_recording = true
	steps0 := ctx.memo_steps
	cseq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	diag0 := c.file_diagnostics.len
	sup0 := c.suppressed_diag_hit

	c.infer_types(mut ctx, source, target, contravariant, 0)

	ctx.memo_recording = false
	ctx.memo_cur_tag = 0
	param_hit := ctx.memo_param_hit
	ctx.memo_param_hit = prev_param_hit || param_hit
	min_steps := if ctx.memo_entries.len == 0 && c.inf_ctx_used > c.inf_ctx_pool.len {
		inf_memo_overflow_min_steps
	} else {
		inf_memo_min_steps
	}
	if ctx.memo_steps - steps0 >= min_steps {
		c.infer_types_memo_commit_empty_prior(mut ctx, source, target, contravariant, param_hit,
			cseq0, dseq0, lim0, diag0, sup0)
	}
	return true
}

@[direct_array_access]
pub fn (mut c Checker) infer_types(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, depth int) {
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.infer_calls++
			if depth == 0 && !ctx.memo_recording {
				ik := (u64(source) << 32) | (u64(target) << 1) | u64(if contravariant {
					1
				} else {
					0
				})
				iidx := int(prof_mix64(ik) & u64(prof_infer_ring_mask))
				if pw.infer_ring[iidx] == ik {
					pw.infer_repeat_pairs++
				} else {
					pw.infer_ring[iidx] = ik
				}
			}
		}
		if depth == 0 && !ctx.memo_recording {
			t0 := prof_now_ns()
			c.infer_types_body(mut ctx, source, target, contravariant, depth)
			if mut pw2 := prof_worker(c.worker_id) {
				pw2.infer_ns += prof_now_ns() - t0
			}
			return
		}
	}
	c.infer_types_body(mut ctx, source, target, contravariant, depth)
}

@[direct_array_access]
fn (mut c Checker) infer_types_body(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, depth int) {
	if depth > 10 || c.infer_depth >= 16 || source == mem.nil_type_id || target == mem.nil_type_id
		|| source == c.store.wildcard_type || ctx.blocked || ctx.inferences.len == 0 {
		if depth > 10 || c.infer_depth >= 16 {
			ctx.skip_unrel_seq++
			if ctx.memo_recording || ctx.sw_recording {
				ctx.memo_depth_capped = true
			}
		}
		return
	}
	if ctx.memo_recording && depth >= int(ctx.memo_start_depth) {
		rd := u8(depth - int(ctx.memo_start_depth))
		if rd > ctx.memo_max_depth {
			ctx.memo_max_depth = rd
		}
	}
	if ctx.skip_identical && source == target {
		return
	}
	// Check target primitive / type-parameter / noinfer BEFORE hashing into visited_pos/visited_neg.
	td := c.store.get(target)
	if (td.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (td.object_flags & of_noinfer) != 0 {
		return
	}
	if td.kind == .type_parameter {
		idx := ctx.find_param_index(target)
		if idx >= 0 {
			ctx.sw_found_tp = true
			if !ctx.inferences[idx].is_fixed {
				ctx.add_candidate(idx, source, contravariant)
			}
		}
		return
	}
	if (c.store.known_tp_var_mask_from_data(target, td) & 4) != 0 {
		return
	}
	sd := c.store.get(source)
	if (sd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		&& (td.flags & tf_object) != 0 && td.kind != .mapped
		&& (td.kind != .type_reference || td.type0 == mem.nil_type_id
			|| (c.store.get(td.type0).object_flags & of_alias_target) == 0) {
		return
	}
	if td.kind == .type_reference && td.scalar1 >= 1 && td.scalar1 <= 4
		&& (sd.flags & (tf_union | tf_intersection | tf_type_parameter)) == 0
		&& sd.kind == .type_reference && sd.scalar1 == td.scalar1
		&& (sd.type0 == td.type0 || c.same_target_symbol(sd.type0, td.type0))
		&& (td.type0 == mem.nil_type_id
			|| (c.store.get(td.type0).object_flags & (of_alias_target | of_noinfer)) == 0) {
		if td.scalar1 == 1 {
			targ0 := c.store.type_list_at(td.scalar0)
			if c.store.kind(targ0) == .type_parameter {
				idx := ctx.find_param_index(targ0)
				if idx >= 0 {
					ctx.sw_found_tp = true
					if !ctx.inferences[idx].is_fixed {
						sarg0 := c.store.type_list_at(sd.scalar0)
						if sarg0 != c.store.wildcard_type
							&& !(ctx.skip_identical && sarg0 == targ0) {
							ctx.add_candidate(idx, sarg0, contravariant)
						}
					}
				}
				return
			}
		} else {
			mut all_simple := true
			for ti in 0 .. td.scalar1 {
				tad := c.store.get(c.store.type_list_at(td.scalar0 + ti))
				if tad.kind != .type_parameter
					&& (tad.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) == 0 {
					all_simple = false
					break
				}
			}
			if all_simple {
				for ti in 0 .. td.scalar1 {
					targ_i := c.store.type_list_at(td.scalar0 + ti)
					if c.store.kind(targ_i) != .type_parameter {
						continue
					}
					idx := ctx.find_param_index(targ_i)
					if idx >= 0 {
						ctx.sw_found_tp = true
						if !ctx.inferences[idx].is_fixed {
							sarg_i := c.store.type_list_at(sd.scalar0 + ti)
							if sarg_i != c.store.wildcard_type
								&& !(ctx.skip_identical && sarg_i == targ_i) {
								ctx.add_candidate(idx, sarg_i, contravariant)
							}
						}
					}
				}
				return
			}
		}
	}
	if !(depth == 0 && (ctx.memo_recording || ctx.sw_recording || ctx.sw_active)) {
		if !c.ctx_has_type_param_nonprim(mut ctx, target, td) {
			return
		}
		if _unlikely_(!ctx.memo_recording && !ctx.sw_recording && !ctx.sw_active && depth <= 4
			&& ctx.inferences.len >= 1 && ctx.inferences.len <= 12
			&& (td.flags & (tf_object | tf_union | tf_intersection | tf_conditional | tf_indexed_access)) != 0) {
			if c.infer_types_memo_try(mut ctx, source, target, sd, td, contravariant,
				depth) {
				return
			}
		}
	}
	c.infer_types_after_memo(mut ctx, source, target, sd, td, contravariant, depth)
}

@[direct_array_access; inline]
fn (mut c Checker) infer_types_after_memo(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) {
	ctx.memo_steps++
	if _unlikely_(ctx.sw_active && depth > 0) {
		hit_same, saved_s, saved_e, had_ls := c.sw_walk_enter(mut ctx, source, target,
			contravariant)
		if hit_same {
			return
		}
		c.infer_types_dispatch(mut ctx, source, target, sd, td, contravariant, depth)
		c.sw_walk_exit(mut ctx, saved_s, saved_e, had_ls)
		return
	}
	if _unlikely_(ctx.sw_recording && depth > 0) {
		mut m_sw := c.ensure_worker_infer_memo()
		if m_sw.sw_rec.visits_len >= wim_sw_max_visits
			|| m_sw.sw_rec.calls_len >= wim_sw_max_calls {
			ctx.sw_recording = false
		} else {
			vi, first_open, s_ph, s_eh, s_dc, s_ft, s_nsr, cseq0, dseq0, lim0, diag0, sup0 := c.sw_rec_enter(mut m_sw,
				mut ctx, source, target, contravariant)
			c.infer_types_dispatch(mut ctx, source, target, sd, td, contravariant, depth)
			c.sw_rec_exit(mut m_sw, mut ctx, vi, first_open, s_ph, s_eh, s_dc, s_ft,
				s_nsr, cseq0, dseq0, lim0, diag0, sup0)
			return
		}
	}
	c.infer_types_dispatch(mut ctx, source, target, sd, td, contravariant, depth)
}

@[direct_array_access; inline]
fn (mut c Checker) infer_types_dispatch(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) {
	// Zero-load short-circuit before visited lookup: identical type_reference payload
	// under skip_identical can never infer anything (zero recursion, zero cache misses).
	if ctx.skip_identical && td.kind == .type_reference && sd.kind == .type_reference
		&& (td.flags & (tf_union | tf_intersection)) == 0
		&& (sd.flags & (tf_union | tf_intersection | tf_type_parameter)) == 0
		&& sd.type0 == td.type0 && sd.scalar1 == td.scalar1 && sd.scalar0 == td.scalar0
		&& sd.object_flags == td.object_flags {
		return
	}
	vkey := (u64(source) << 32) | u64(target)
	write_tag := if ctx.memo_cur_tag != 0 { ctx.memo_cur_tag } else { u32(0xffff_ffff) }
	if !c.infer_types_check_and_mark_visited(mut ctx, vkey, contravariant, write_tag) {
		if _unlikely_(ctx.sw_recording && !ctx.memo_ext_hit) {
			c.sw_note_same_walk_repeat(mut ctx, source, target, contravariant)
		}
		return
	}
	// Hot non-branching fast paths (order-preserving with infer_types_slow):
	if (td.flags & (tf_union | tf_intersection)) == 0
		&& (sd.flags & (tf_union | tf_intersection | tf_type_parameter)) == 0 {
		if td.kind == .type_reference && sd.kind == .type_reference
			&& (td.type0 == mem.nil_type_id
				|| (c.store.get(td.type0).object_flags & (of_alias_target | of_noinfer)) == 0)
			&& (sd.type0 == td.type0 || c.same_target_symbol(sd.type0, td.type0)) {
			n := if sd.scalar1 < td.scalar1 { sd.scalar1 } else { td.scalar1 }
			if n == 0 {
				return
			}
			if n == 1 {
				c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0), c.store.type_list_at(td.scalar0),
					contravariant, depth + 1)
				return
			}
			s_ptr := c.store.type_lists.view_ptr(sd.scalar0, n)
			t_ptr := c.store.type_lists.view_ptr(td.scalar0, n)
			if !isnil(s_ptr) && !isnil(t_ptr) {
				for i in 0 .. int(n) {
					c.infer_types(mut ctx, unsafe { s_ptr[i] }, unsafe { t_ptr[i] },
						contravariant, depth + 1)
				}
			} else {
				for i in 0 .. n {
					c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0 + i), c.store.type_list_at(td.scalar0 + i),
						contravariant, depth + 1)
				}
			}
			return
		}
		if (sd.flags & tf_object) != 0 && (td.flags & tf_object) != 0
			&& (sd.object_flags & of_single_signature_type) != 0
			&& (td.object_flags & of_single_signature_type) != 0 {
			c.infer_from_signature(mut ctx, mem.SignatureId(sd.scalar0), mem.SignatureId(td.scalar0),
				contravariant, depth)
			return
		}
	}
	c.infer_types_slow(mut ctx, source, target, sd, td, contravariant, depth)
}

@[direct_array_access; noinline]
fn (mut ctx InferenceContext) flat_visited_spill_insert_slow(mut open []InferVisitedSlot, gen u32, mut open_cnt &u16, mut flat &mem.FlatMapU64[u32], vkey u64, write_tag u32, bit u64, mut bloom &u64) bool {
	if unsafe { *open_cnt } != u16(0xffff) {
		for i in 0 .. open.len {
			e := open[i]
			if e.gen == gen {
				flat.set(e.key, e.tag)
			}
		}
		unsafe {
			*open_cnt = u16(0xffff)
		}
	}
	if (unsafe { *bloom } & bit) != 0 {
		prev_v := flat.get_or_default(vkey, 0)
		if prev_v != 0 {
			ctx.skip_unrel_seq++
			if _unlikely_(ctx.memo_cur_tag != 0) && prev_v != ctx.memo_cur_tag {
				ctx.memo_ext_hit = true
			}
			return false
		}
	} else {
		unsafe {
			*bloom |= bit
		}
	}
	flat.set(vkey, write_tag)
	return true
}

@[direct_array_access; noinline]
fn (mut c Checker) grow_open_visited_slots_slow(mut open []InferVisitedSlot, gen u32, buf_idx i8) {
	new_len := open.len << 1
	new_mask := new_len - 1
	if buf_idx >= 0 && c.relations.len > 0 {
		mut m := c.ensure_worker_infer_memo()
		mut b := unsafe { &m.visited_pool[int(buf_idx)] }
		next_slots := mem.alloc_noscan_array[InferVisitedSlot](new_len)
		for i in 0 .. open.len {
			e := open[i]
			if e.gen == gen {
				mut idx := int(fast_mix64(e.key)) & new_mask
				for unsafe { next_slots[idx].gen } == gen {
					idx = (idx + 1) & new_mask
				}
				unsafe {
					next_slots[idx] = e
				}
			}
		}
		if !isnil(b.slots) {
			mem.free_noscan(b.slots)
		}
		b.slots = next_slots
		b.len = new_len
		open = unsafe {
			array{
				data:         b.slots
				len:          new_len
				cap:          new_len
				element_size: int(sizeof(InferVisitedSlot))
				flags:        .noscan_data | .nofree | .nogrow
			}
		}
		return
	}
	mut next := []InferVisitedSlot{len: new_len}
	for i in 0 .. open.len {
		e := open[i]
		if e.gen == gen {
			mut idx := int(fast_mix64(e.key)) & new_mask
			for next[idx].gen == gen {
				idx = (idx + 1) & new_mask
			}
			next[idx] = e
		}
	}
	unsafe {
		open.free()
		open = next
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) init_open_visited_slots_slow(is_managed bool, mut buf_idx &i8, mut open []InferVisitedSlot, mut open_gen &u32, mut open_cnt &u16, small_keys &u64, small_tags &u32, mut small_len &u8) {
	if open.len == 0 {
		mut used_pool := false
		if is_managed && c.relations.len > 0 {
			mut m := c.ensure_worker_infer_memo()
			free_mask := ~m.visited_in_use
			if free_mask != 0 {
				idx := int(bits.trailing_zeros_32(free_mask))
				m.visited_in_use |= u32(1) << u32(idx)
				mut b := unsafe { &m.visited_pool[idx] }
				if isnil(b.slots) {
					b.len = wim_visited_init_slots
					b.slots = mem.alloc_noscan_array[InferVisitedSlot](wim_visited_init_slots)
					b.gen = 1
				} else {
					b.gen++
					if b.gen == 0 {
						b.gen = 1
						unsafe {
							vmemset(b.slots, 0, b.len * int(sizeof(InferVisitedSlot)))
						}
					}
				}
				unsafe {
					*buf_idx = i8(idx)
					*open_gen = b.gen
				}
				open = unsafe {
					array{
						data:         b.slots
						len:          b.len
						cap:          b.len
						element_size: int(sizeof(InferVisitedSlot))
						flags:        .noscan_data | .nofree | .nogrow
					}
				}
				used_pool = true
			}
		}
		if !used_pool {
			open = []InferVisitedSlot{len: wim_visited_init_slots}
			unsafe {
				*buf_idx = -1
				*open_gen = 1
			}
		}
	} else if unsafe { *open_gen } == 0 {
		unsafe {
			*open_gen = 1
		}
	}
	gen := unsafe { *open_gen }
	mask := open.len - 1
	n_small := int(unsafe { *small_len })
	for i in 0 .. n_small {
		sk := unsafe { small_keys[i] }
		st := unsafe { small_tags[i] }
		mut idx := int(fast_mix64(sk)) & mask
		for open[idx].gen == gen && open[idx].key != sk {
			idx = (idx + 1) & mask
		}
		open[idx] = InferVisitedSlot{
			key: sk
			gen: gen
			tag: st
		}
	}
	unsafe {
		*open_cnt = u16(n_small)
		*small_len = 255
	}
}

@[direct_array_access; noinline]
fn (mut ctx InferenceContext) open_visited_insert_slow(mut c Checker, mut buf_idx &i8, mut open []InferVisitedSlot, mut open_gen &u32, mut open_cnt &u16, mut flat &mem.FlatMapU64[u32], small_keys &u64, small_tags &u32, mut small_len &u8, vkey u64, write_tag u32, bit u64, mut bloom &u64) bool {
	if _unlikely_(unsafe { *small_len } != 255) {
		c.init_open_visited_slots_slow(ctx.is_managed, mut buf_idx, mut open, mut open_gen,
			mut open_cnt, small_keys, small_tags, mut small_len)
	}
	gen := unsafe { *open_gen }
	cnt := int(unsafe { *open_cnt })
	limit := (open.len * 3) >> 2
	if _likely_(cnt < limit) {
		mask := open.len - 1
		mut idx := int(fast_mix64(vkey)) & mask
		for _ in 0 .. 32 {
			e := unsafe { &open[idx] }
			if e.gen != gen {
				unsafe {
					open[idx] = InferVisitedSlot{
						key: vkey
						gen: gen
						tag: write_tag
					}
					*open_cnt = u16(cnt + 1)
				}
				return true
			}
			if e.key == vkey {
				ctx.skip_unrel_seq++
				if _unlikely_(ctx.memo_cur_tag != 0) && e.tag != ctx.memo_cur_tag {
					ctx.memo_ext_hit = true
				}
				return false
			}
			idx = (idx + 1) & mask
		}
	}
	if cnt != 0xffff && open.len < 4096 {
		c.grow_open_visited_slots_slow(mut open, gen, unsafe { *buf_idx })
		mask := open.len - 1
		mut idx := int(fast_mix64(vkey)) & mask
		for {
			e := unsafe { &open[idx] }
			if e.gen != gen {
				unsafe {
					open[idx] = InferVisitedSlot{
						key: vkey
						gen: gen
						tag: write_tag
					}
					*open_cnt = u16(cnt + 1)
				}
				return true
			}
			if e.key == vkey {
				ctx.skip_unrel_seq++
				if _unlikely_(ctx.memo_cur_tag != 0) && e.tag != ctx.memo_cur_tag {
					ctx.memo_ext_hit = true
				}
				return false
			}
			idx = (idx + 1) & mask
		}
	}
	return ctx.flat_visited_spill_insert_slow(mut open, gen, mut open_cnt, mut flat, vkey,
		write_tag, bit, mut bloom)
}

@[direct_array_access; inline]
fn (mut ctx InferenceContext) spill_visited_and_insert_slow(mut c Checker, contravariant bool, vkey u64, write_tag u32, bit u64) bool {
	if contravariant {
		return ctx.open_visited_insert_slow(mut c, mut &ctx.visited_neg_buf_idx, mut ctx.visited_neg_open,
			mut &ctx.visited_neg_open_gen, mut &ctx.visited_neg_open_cnt, mut &ctx.visited_neg,
			&ctx.visited_neg_keys[0], &ctx.visited_neg_tags[0], mut &ctx.visited_neg_small_len,
			vkey, write_tag, bit, mut &ctx.visited_neg_few)
	}
	return ctx.open_visited_insert_slow(mut c, mut &ctx.visited_pos_buf_idx, mut ctx.visited_pos_open,
		mut &ctx.visited_pos_open_gen, mut &ctx.visited_pos_open_cnt, mut &ctx.visited_pos,
		&ctx.visited_pos_keys[0], &ctx.visited_pos_tags[0], mut &ctx.visited_pos_small_len,
		vkey, write_tag, bit, mut &ctx.visited_pos_few)
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_check_and_mark_visited(mut ctx InferenceContext, vkey u64, contravariant bool, write_tag u32) bool {
	bit := u64(1) << (u32(fast_mix64(vkey)) & 63)
	if contravariant {
		n := ctx.visited_neg_small_len
		if _likely_(n < 6) {
			if (ctx.visited_neg_few & bit) != 0 {
				for i in 0 .. int(n) {
					if ctx.visited_neg_keys[i] == vkey {
						ctx.skip_unrel_seq++
						if _unlikely_(ctx.memo_cur_tag != 0)
							&& ctx.visited_neg_tags[i] != ctx.memo_cur_tag {
							ctx.memo_ext_hit = true
						}
						return false
					}
				}
			} else {
				ctx.visited_neg_few |= bit
			}
			ctx.visited_neg_keys[n] = vkey
			ctx.visited_neg_tags[n] = write_tag
			ctx.visited_neg_small_len = n + 1
			return true
		}
		if n == 6 && (ctx.visited_neg_few & bit) != 0 {
			for i in 0 .. 6 {
				if ctx.visited_neg_keys[i] == vkey {
					ctx.skip_unrel_seq++
					if _unlikely_(ctx.memo_cur_tag != 0)
						&& ctx.visited_neg_tags[i] != ctx.memo_cur_tag {
						ctx.memo_ext_hit = true
					}
					return false
				}
			}
		}
		return ctx.spill_visited_and_insert_slow(mut c, true, vkey, write_tag, bit)
	}
	n := ctx.visited_pos_small_len
	if _likely_(n < 6) {
		if (ctx.visited_pos_few & bit) != 0 {
			for i in 0 .. int(n) {
				if ctx.visited_pos_keys[i] == vkey {
					ctx.skip_unrel_seq++
					if _unlikely_(ctx.memo_cur_tag != 0)
						&& ctx.visited_pos_tags[i] != ctx.memo_cur_tag {
						ctx.memo_ext_hit = true
					}
					return false
				}
			}
		} else {
			ctx.visited_pos_few |= bit
		}
		ctx.visited_pos_keys[n] = vkey
		ctx.visited_pos_tags[n] = write_tag
		ctx.visited_pos_small_len = n + 1
		return true
	}
	if n == 6 && (ctx.visited_pos_few & bit) != 0 {
		for i in 0 .. 6 {
			if ctx.visited_pos_keys[i] == vkey {
				ctx.skip_unrel_seq++
				if _unlikely_(ctx.memo_cur_tag != 0) && ctx.visited_pos_tags[i] != ctx.memo_cur_tag {
					ctx.memo_ext_hit = true
				}
				return false
			}
		}
	}
	return ctx.spill_visited_and_insert_slow(mut c, false, vkey, write_tag, bit)
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_types_slow(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, contravariant bool, depth int) {
	if td.kind == .mapped {
		c.infer_from_mapped_type(mut ctx, source, target, contravariant, depth)
		return
	}
	if td.kind == .indexed_access {
		c.infer_types_indexed_access(mut ctx, source, target, td, contravariant, depth)
		return
	}
	if td.kind == .conditional {
		c.infer_types_conditional(mut ctx, source, target, td, contravariant, depth)
		return
	}
	if td.kind == .type_reference && td.type0 != mem.nil_type_id
		&& (c.store.get(td.type0).object_flags & of_alias_target) != 0 {
		if depth >= 12 {
			ctx.skip_unrel_seq++
			if ctx.memo_recording || ctx.sw_recording {
				ctx.memo_depth_capped = true
			}
		} else if c.infer_types_alias_target(mut ctx, source, target, td, contravariant,
			depth) {
			return
		}
	}
	if td.kind == .type_reference && td.type0 != mem.nil_type_id
		&& (c.store.get(td.type0).object_flags & of_noinfer) != 0 {
		return
	}

	// Union-to-union: pair concrete/structured targets first so matched source members
	// (e.g. ReadonlyArray<U> in flatMap's `U | ReadonlyArray<U>`) do not leak into naked `U`.
	if (td.flags & tf_union) != 0 && (sd.flags & tf_union) != 0 {
		c.infer_types_union_to_union(mut ctx, source, td, sd, contravariant, depth)
		return
	}

	// Target union: subtract non-matching literal/nullable types when inferring type param
	if (td.flags & tf_union) != 0 {
		c.infer_types_target_union(mut ctx, source, td, sd, contravariant, depth)
		return
	}

	if (sd.flags & tf_union) != 0 {
		mut track_u := false
		mut prev_lens := [16]int{}
		if !contravariant && sd.scalar1 > 1 && ctx.inferences.len > 0 && ctx.inferences.len <= 16 {
			track_u = true
			for idx in 0 .. ctx.inferences.len {
				prev_lens[idx] = ctx.inferences[idx].candidates.len
			}
		}
		u_ptr := c.store.type_lists.view_ptr(sd.scalar0, sd.scalar1)
		if !isnil(u_ptr) {
			for si in 0 .. int(sd.scalar1) {
				c.infer_types(mut ctx, unsafe { u_ptr[si] }, target, contravariant, depth + 1)
			}
		} else {
			for si in 0 .. sd.scalar1 {
				c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0 + si), target,
					contravariant, depth + 1)
			}
		}
		if track_u {
			for idx in 0 .. ctx.inferences.len {
				p_len := prev_lens[idx]
				cur_len := ctx.inferences[idx].candidates.len
				if cur_len > p_len + 1 {
					slice := unsafe { ctx.inferences[idx].candidates[p_len..cur_len] }
					u_cand := c.get_union_type(slice)
					if u_cand != mem.nil_type_id && p_len < ctx.inferences[idx].candidates.len {
						ctx.inferences[idx].candidates[p_len] = u_cand
						unsafe {
							ctx.inferences[idx].candidates.len = p_len + 1
						}
					}
				}
			}
		}
		return
	}

	if (td.flags & tf_intersection) != 0 {
		c.infer_types_target_intersection(mut ctx, source, sd, td, contravariant, depth)
		return
	}

	if (sd.flags & tf_intersection) != 0 {
		i_ptr := c.store.type_lists.view_ptr(sd.scalar0, sd.scalar1)
		if !isnil(i_ptr) {
			for si in 0 .. int(sd.scalar1) {
				c.infer_types(mut ctx, unsafe { i_ptr[si] }, target, contravariant, depth + 1)
			}
		} else {
			for si in 0 .. sd.scalar1 {
				c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0 + si), target,
					contravariant, depth + 1)
			}
		}
		return
	}

	if (sd.flags & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(source)
		if con != mem.nil_type_id && con != source {
			c.infer_types(mut ctx, con, target, contravariant, depth + 1)
		}
		return
	}

	// Tuple to Tuple / Array inference
	if sd.kind == .tuple && td.kind == .tuple {
		c.infer_types_tuple_to_tuple(mut ctx, sd, td, contravariant, depth)
		return
	}

	// Tuple to Array<T> / ReadonlyArray<T> / Iterable<T> / ArrayLike<T> inference
	if sd.kind == .tuple && (c.is_array_type(target) || c.is_iterable_like_type_ref(target)) {
		mut elem_target := c.get_element_type_of_array_type(target)
		if elem_target == mem.nil_type_id || (elem_target == c.store.any_type && td.kind == .type_reference && td.scalar1 >= 1) {
			elem_target = c.store.type_list_at(td.scalar0)
		}
		if sd.scalar1 > 1 && c.store.kind(elem_target) == .type_parameter
			&& ctx.find_param_index(elem_target) >= 0 {
			u_ty := if sd.scalar1 <= 8 {
				mut e_buf := [8]mem.TypeId{}
				for i in 0 .. sd.scalar1 {
					se := c.store.tuple_elem_at(sd.scalar0 + i)
					e_buf[i] = if se.is_rest {
						c.get_iterated_type(se.element_type)
					} else {
						se.element_type
					}
				}
				c.get_union_type(ptr_view(unsafe { &e_buf[0] }, int(sd.scalar1)))
			} else {
				mut elem_tys := []mem.TypeId{cap: int(sd.scalar1)}
				for i in 0 .. sd.scalar1 {
					se := c.store.tuple_elem_at(sd.scalar0 + i)
					elem_tys << if se.is_rest {
						c.get_iterated_type(se.element_type)
					} else {
						se.element_type
					}
				}
				u_h := c.get_union_type(elem_tys)
				unsafe {
					elem_tys.free()
				}
				u_h
			}
			c.infer_types(mut ctx, u_ty, elem_target, contravariant, depth + 1)
			return
		}
		for i in 0 .. sd.scalar1 {
			se := c.store.tuple_elem_at(sd.scalar0 + i)
			c.infer_types(mut ctx, se.element_type, elem_target, contravariant, depth + 1)
		}
		return
	}

	// Same generic TypeReference (e.g., Promise<string> -> Promise<T>, Array<number> -> Array<T>)
	if sd.kind == .type_reference && td.kind == .type_reference {
		if sd.type0 == td.type0 || c.same_target_symbol(sd.type0, td.type0) {
			n := if sd.scalar1 < td.scalar1 { sd.scalar1 } else { td.scalar1 }
			if n == 1 {
				c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0), c.store.type_list_at(td.scalar0),
					contravariant, depth + 1)
				return
			}
			s_ptr := c.store.type_lists.view_ptr(sd.scalar0, n)
			t_ptr := c.store.type_lists.view_ptr(td.scalar0, n)
			if !isnil(s_ptr) && !isnil(t_ptr) {
				for i in 0 .. int(n) {
					c.infer_types(mut ctx, unsafe { s_ptr[i] }, unsafe { t_ptr[i] },
						contravariant, depth + 1)
				}
			} else {
				for i in 0 .. n {
					c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0 + i), c.store.type_list_at(td.scalar0 + i),
						contravariant, depth + 1)
				}
			}
			return
		}
		if c.infer_from_base_types(mut ctx, source, target, contravariant, depth) {
			return
		}
		if (c.is_array_type(source) || c.is_iterable_like_type_ref(source))
			&& (c.is_array_type(target) || c.is_iterable_like_type_ref(target)) {
			if sd.scalar1 >= 1 && td.scalar1 >= 1 {
				c.infer_types(mut ctx, c.store.type_list_at(sd.scalar0), c.store.type_list_at(td.scalar0),
					contravariant, depth + 1)
				return
			}
		}
	}

	// Template literal inference (e.g., `hello_${T}` matched against `'hello_world'`)
	if td.kind == .template_literal && (sd.flags & tf_string_literal) != 0 {
		c.infer_from_template_literal(mut ctx, c.atom_text(mem.AtomId(sd.scalar0)), target,
			contravariant, depth)
		return
	}

	// Object / Function structural inference
	if (sd.flags & tf_object) != 0 && (td.flags & tf_object) != 0 {
		if (sd.object_flags & of_single_signature_type) != 0
			&& (td.object_flags & of_single_signature_type) != 0 {
			c.infer_from_signature(mut ctx, mem.SignatureId(sd.scalar0), mem.SignatureId(td.scalar0),
				contravariant, depth)
			return
		}
		c.infer_types_object_to_object(mut ctx, source, target, sd, td, contravariant, depth)
	}
}

@[noinline]
fn (mut c Checker) infer_types_union_to_union(mut ctx InferenceContext, source mem.TypeId, td &TypeData, sd &TypeData, contravariant bool, depth int) {
	if td.scalar1 <= 16 && sd.scalar1 <= 16 {
		mut s_non_tp := [16]mem.TypeId{}
		mut n_non_tp := 0
		mut s_struct := [16]mem.TypeId{}
		mut s_erased := [16]mem.TypeId{}
		mut n_struct := 0
		mut s_tp := [16]mem.TypeId{}
		mut n_tp := 0
		mut em := nil_mapper_id
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if !c.ctx_has_type_param(mut ctx, tm) {
				s_non_tp[n_non_tp] = tm
				n_non_tp++
			} else if c.store.kind(tm) == .type_parameter && ctx.find_param_index(tm) >= 0 {
				s_tp[n_tp] = tm
				n_tp++
			} else {
				if em == nil_mapper_id {
					em = c.get_erased_ctx_mapper(mut ctx)
				}
				s_struct[n_struct] = tm
				s_erased[n_struct] = c.instantiate_type(tm, em)
				n_struct++
			}
		}
		mut s_unmatched := [16]mem.TypeId{}
		mut n_unmatched := 0
		for si in 0 .. sd.scalar1 {
			sm := c.store.type_list_at(sd.scalar0 + si)
			if (c.store.flags(sm) & tf_never) != 0 {
				continue
			}
			mut matched_non_tp := false
			for ni in 0 .. n_non_tp {
				if c.is_type_assignable_to(sm, s_non_tp[ni]) {
					matched_non_tp = true
					break
				}
			}
			if matched_non_tp {
				continue
			}
			mut matched_struct := false
			for idx in 0 .. n_struct {
				tm := s_struct[idx]
				e_tm := s_erased[idx]
				if c.store.kind(tm) != .conditional
					&& (c.store.flags(e_tm) & (tf_any | tf_unknown)) == 0
					&& c.is_type_assignable_to(sm, e_tm) {
					c.infer_types(mut ctx, sm, tm, contravariant, depth + 1)
					matched_struct = true
				}
			}
			if !matched_struct {
				s_unmatched[n_unmatched] = sm
				n_unmatched++
			}
		}
		if n_unmatched > 0 {
			rem_ty := c.get_union_type(ptr_view(unsafe { &s_unmatched[0] }, n_unmatched))
			if n_tp > 1 && !contravariant {
				for ti in 0 .. n_tp {
					ctx.add_fallback_candidate(ctx.find_param_index(s_tp[ti]), rem_ty)
				}
			} else if n_tp > 0 {
				for ti in 0 .. n_tp {
					c.infer_types(mut ctx, rem_ty, s_tp[ti], contravariant, depth + 1)
				}
			} else {
				for si in 0 .. n_struct {
					c.infer_types(mut ctx, rem_ty, s_struct[si], contravariant, depth + 1)
				}
			}
		} else if n_tp > 0 && !contravariant {
			for ti in 0 .. n_tp {
				ctx.add_fallback_candidate(ctx.find_param_index(s_tp[ti]), source)
			}
		}
		return
	}
	c.infer_types_union_to_union_large_slow(mut ctx, source, td, sd, contravariant, depth)
}

@[noinline]
fn (mut c Checker) infer_types_union_to_union_large_slow(mut ctx InferenceContext, source mem.TypeId, td &TypeData, sd &TypeData, contravariant bool, depth int) {
	mut sa := ctx.ensure_scratch_arena_ptr()
	s_mark := sa.mark()
	mut non_tp_targets := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(td.scalar1))
	mut struct_targets := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(td.scalar1))
	mut erased_struct_targets := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(td.scalar1))
	mut tp_targets := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(td.scalar1))
	mut em := nil_mapper_id
	for ti in 0 .. td.scalar1 {
		tm := c.store.type_list_at(td.scalar0 + ti)
		if !c.ctx_has_type_param(mut ctx, tm) {
			inf_scratch_push(mut non_tp_targets, mut sa, tm)
		} else if c.store.kind(tm) == .type_parameter && ctx.find_param_index(tm) >= 0 {
			inf_scratch_push(mut tp_targets, mut sa, tm)
		} else {
			if em == nil_mapper_id {
				em = c.get_erased_ctx_mapper(mut ctx)
			}
			inf_scratch_push(mut struct_targets, mut sa, tm)
			inf_scratch_push(mut erased_struct_targets, mut sa, c.instantiate_type(tm, em))
		}
	}
	mut unmatched_sources := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(sd.scalar1))
	for si in 0 .. sd.scalar1 {
		sm := c.store.type_list_at(sd.scalar0 + si)
		if (c.store.flags(sm) & tf_never) != 0 {
			continue
		}
		mut matched_non_tp := false
		for om in non_tp_targets {
			if c.is_type_assignable_to(sm, om) {
				matched_non_tp = true
				break
			}
		}
		if matched_non_tp {
			continue
		}
		mut matched_struct := false
		for idx, tm in struct_targets {
			e_tm := erased_struct_targets[idx]
			if c.store.kind(tm) != .conditional
				&& (c.store.flags(e_tm) & (tf_any | tf_unknown)) == 0
				&& c.is_type_assignable_to(sm, e_tm) {
				c.infer_types(mut ctx, sm, tm, contravariant, depth + 1)
				matched_struct = true
			}
		}
		if !matched_struct {
			inf_scratch_push(mut unmatched_sources, mut sa, sm)
		}
	}
	if unmatched_sources.len > 0 {
		rem_ty := c.get_union_type(unmatched_sources)
		if tp_targets.len > 1 && !contravariant {
			for tp in tp_targets {
				ctx.add_fallback_candidate(ctx.find_param_index(tp), rem_ty)
			}
		} else if tp_targets.len > 0 {
			for tp in tp_targets {
				c.infer_types(mut ctx, rem_ty, tp, contravariant, depth + 1)
			}
		} else {
			for tm in struct_targets {
				c.infer_types(mut ctx, rem_ty, tm, contravariant, depth + 1)
			}
		}
	} else if tp_targets.len > 0 && !contravariant {
		for tp in tp_targets {
			ctx.add_fallback_candidate(ctx.find_param_index(tp), source)
		}
	}
	sa.rewind(s_mark)
}

@[noinline]
fn (mut c Checker) infer_types_target_union(mut ctx InferenceContext, source mem.TypeId, td &TypeData, sd &TypeData, contravariant bool, depth int) {
	n_u := int(td.scalar1)
	if n_u <= 16 {
		mut s_tps := [16]mem.TypeId{}
		mut s_tp_n := 0
		mut s_others := [16]mem.TypeId{}
		mut s_other_n := 0
		mut other_has_tp_mask := u16(0)
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if c.store.kind(tm) == .type_parameter && ctx.find_param_index(tm) >= 0 {
				s_tps[s_tp_n] = tm
				s_tp_n++
			} else {
				s_others[s_other_n] = tm
				if c.ctx_has_type_param(mut ctx, tm) {
					other_has_tp_mask |= u16(1) << u32(s_other_n)
				}
				s_other_n++
			}
		}
		has_tp_other := other_has_tp_mask != 0
		if s_tp_n > 0 && (sd.flags & tf_union) != 0 {
			mut erased_other := [16]mem.TypeId{}
			mut em := nil_mapper_id
			if has_tp_other {
				em = c.get_erased_ctx_mapper(mut ctx)
			}
			for oi in 0 .. s_other_n {
				om := s_others[oi]
				erased_other[oi] = if (other_has_tp_mask & (u16(1) << u32(oi))) != 0 {
					c.instantiate_type(om, em)
				} else {
					om
				}
			}
			mut s_rem := [16]mem.TypeId{}
			mut h_rem := if int(sd.scalar1) > 16 {
				[]mem.TypeId{cap: int(sd.scalar1)}
			} else {
				empty_view[mem.TypeId]()
			}
			mut rem_n := 0
			for si in 0 .. sd.scalar1 {
				sm := c.store.type_list_at(sd.scalar0 + si)
				mut matched_other := false
				for oi in 0 .. s_other_n {
					om_k := s_others[oi]
					eo := erased_other[oi]
					om_has_tp := (other_has_tp_mask & (u16(1) << u32(oi))) != 0
					if om_has_tp && (c.store.kind(om_k) == .conditional
						|| (c.store.flags(eo) & (tf_any | tf_unknown)) != 0) {
						continue
					}
					if c.is_type_assignable_to(sm, eo) {
						if om_has_tp {
							c.infer_types(mut ctx, sm, om_k, contravariant, depth + 1)
						}
						matched_other = true
					}
				}
				if !matched_other {
					if int(sd.scalar1) <= 16 {
						s_rem[rem_n] = sm
						rem_n++
					} else {
						h_rem << sm
					}
				}
			}
			has_rem := if int(sd.scalar1) <= 16 { rem_n > 0 } else { h_rem.len > 0 }
			if has_rem {
				rem_ty := if int(sd.scalar1) <= 16 {
					c.get_union_type(ptr_view(unsafe { &s_rem[0] }, rem_n))
				} else {
					c.get_union_type(h_rem)
				}
				if s_tp_n > 1 && !contravariant {
					for ti_k in 0 .. s_tp_n {
						ctx.add_fallback_candidate(ctx.find_param_index(s_tps[ti_k]), rem_ty)
					}
				} else {
					for ti_k in 0 .. s_tp_n {
						c.infer_types(mut ctx, rem_ty, s_tps[ti_k], contravariant, depth + 1)
					}
				}
			}
			if int(sd.scalar1) > 16 {
				unsafe {
					h_rem.free()
				}
			}
			return
		}
		if (sd.flags & tf_union) == 0 && (sd.flags & tf_any) == 0 && td.scalar1 > 1 {
			mut s_matched := [16]mem.TypeId{}
			mut m_n := 0
			mut matched_non_tp := false
			mut em := nil_mapper_id
			if has_tp_other {
				em = c.get_erased_ctx_mapper(mut ctx)
			}
			for oi in 0 .. s_other_n {
				om := s_others[oi]
				if (other_has_tp_mask & (u16(1) << u32(oi))) == 0 {
					if c.is_type_assignable_to(source, om) {
						matched_non_tp = true
					}
					continue
				}
				if c.store.kind(om) == .conditional {
					continue
				}
				erased_om := c.instantiate_type(om, em)
				if (c.store.flags(erased_om) & (tf_any | tf_unknown)) == 0
					&& c.is_type_assignable_to(source, erased_om) {
					s_matched[m_n] = om
					m_n++
				}
			}
			if m_n > 0 {
				for mi_k in 0 .. m_n {
					c.infer_types(mut ctx, source, s_matched[mi_k], contravariant, depth + 1)
				}
				return
			}
			if matched_non_tp && s_tp_n > 0 {
				if !contravariant {
					for ti_k in 0 .. s_tp_n {
						ctx.add_fallback_candidate(ctx.find_param_index(s_tps[ti_k]), source)
					}
				}
				return
			}
			if s_tp_n > 0 && s_other_n > 0 && !contravariant {
				mut has_matching_constrained_tp := false
				for ti_k in 0 .. s_tp_n {
					tp_con := c.get_constraint_of_type_parameter(s_tps[ti_k])
					if tp_con != mem.nil_type_id
						&& (c.store.flags(tp_con) & (tf_any | tf_unknown)) == 0
						&& c.is_type_assignable_to(source, tp_con) {
						has_matching_constrained_tp = true
						break
					}
				}
				if has_matching_constrained_tp {
					mut all_non_callable_other := true
					for oi in 0 .. s_other_n {
						if c.is_callable_param_type(s_others[oi]) {
							all_non_callable_other = false
							break
						}
					}
					if all_non_callable_other {
						for ti_k in 0 .. s_tp_n {
							c.infer_types(mut ctx, source, s_tps[ti_k], contravariant,
								depth + 1)
						}
						return
					}
				}
			}
		}
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if s_tp_n > 1 && !contravariant && c.store.kind(tm) == .type_parameter {
				idx := ctx.find_param_index(tm)
				if idx >= 0 {
					ctx.add_fallback_candidate(idx, source)
					continue
				}
			}
			if (s_tp_n > 1 || (s_tp_n >= 1 && has_tp_other)) && !contravariant
				&& c.store.kind(tm) == .conditional {
				cd_t := c.store.get(tm)
				if c.cond_branch_tmpl_is_never(cd_t, false) {
					tp_cand := c.cond_branch_tmpl_as_tp(cd_t, true)
					if tp_cand != mem.nil_type_id {
						idx := ctx.find_param_index(tp_cand)
						if idx >= 0 {
							ctx.add_fallback_candidate(idx, source)
							continue
						}
					}
				}
				if c.store.kind(cd_t.type0) == .type_parameter
					&& ctx.find_param_index(cd_t.type0) >= 0 {
					continue
				}
			}
			c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
		}
		return
	}
	c.infer_types_target_union_large_slow(mut ctx, source, td, sd, contravariant, depth)
}

@[noinline]
fn (mut c Checker) infer_types_target_union_large_slow(mut ctx InferenceContext, source mem.TypeId, td &TypeData, sd &TypeData, contravariant bool, depth int) {
	mut sa := ctx.ensure_scratch_arena_ptr()
	s_mark := sa.mark()
	mut tp_targets := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(td.scalar1))
	mut other_targets := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(td.scalar1))
	for ti in 0 .. td.scalar1 {
		tm := c.store.type_list_at(td.scalar0 + ti)
		if c.store.kind(tm) == .type_parameter && ctx.find_param_index(tm) >= 0 {
			inf_scratch_push(mut tp_targets, mut sa, tm)
		} else {
			inf_scratch_push(mut other_targets, mut sa, tm)
		}
	}
	if tp_targets.len > 0 && (sd.flags & tf_union) != 0 {
		em := c.get_erased_ctx_mapper(mut ctx)
		mut erased_other := inf_scratch_alloc_empty[mem.TypeId](mut sa, other_targets.len)
		for om in other_targets {
			eom := if c.ctx_has_type_param(mut ctx, om) {
				c.instantiate_type(om, em)
			} else {
				om
			}
			inf_scratch_push(mut erased_other, mut sa, eom)
		}
		mut remaining := inf_scratch_alloc_empty[mem.TypeId](mut sa, int(sd.scalar1))
		for si in 0 .. sd.scalar1 {
			sm := c.store.type_list_at(sd.scalar0 + si)
			mut matched_other := false
			for oi, om in other_targets {
				eo := erased_other[oi]
				has_tp_om := c.ctx_has_type_param(mut ctx, om)
				if has_tp_om && (c.store.kind(om) == .conditional
					|| (c.store.flags(eo) & (tf_any | tf_unknown)) != 0) {
					continue
				}
				if c.is_type_assignable_to(sm, eo) {
					if has_tp_om {
						c.infer_types(mut ctx, sm, om, contravariant, depth + 1)
					}
					matched_other = true
				}
			}
			if !matched_other {
				inf_scratch_push(mut remaining, mut sa, sm)
			}
		}
		if remaining.len > 0 {
			rem_ty := c.get_union_type(remaining)
			if tp_targets.len > 1 && !contravariant {
				for tp in tp_targets {
					ctx.add_fallback_candidate(ctx.find_param_index(tp), rem_ty)
				}
			} else {
				for tp in tp_targets {
					c.infer_types(mut ctx, rem_ty, tp, contravariant, depth + 1)
				}
			}
		}
		sa.rewind(s_mark)
		return
	}
	if (sd.flags & tf_union) == 0 && td.scalar1 > 1 {
		em := c.get_erased_ctx_mapper(mut ctx)
		mut matched_struct := inf_scratch_alloc_empty[mem.TypeId](mut sa, other_targets.len)
		mut matched_non_tp := false
		for om in other_targets {
			if !c.ctx_has_type_param(mut ctx, om) {
				if c.is_type_assignable_to(source, om) {
					matched_non_tp = true
				}
				continue
			}
			if c.store.kind(om) == .conditional {
				continue
			}
			erased_om := c.instantiate_type(om, em)
			if (c.store.flags(erased_om) & (tf_any | tf_unknown)) == 0
				&& c.is_type_assignable_to(source, erased_om) {
				inf_scratch_push(mut matched_struct, mut sa, om)
			}
		}
		if matched_struct.len > 0 {
			for tm in matched_struct {
				c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
			}
			sa.rewind(s_mark)
			return
		}
		if matched_non_tp && tp_targets.len > 0 {
			if !contravariant {
				for tp in tp_targets {
					ctx.add_fallback_candidate(ctx.find_param_index(tp), source)
				}
			}
			sa.rewind(s_mark)
			return
		}
		if tp_targets.len > 0 && other_targets.len > 0 && !contravariant {
			mut has_matching_constrained_tp := false
			for tp in tp_targets {
				tp_con := c.get_constraint_of_type_parameter(tp)
				if tp_con != mem.nil_type_id
					&& (c.store.flags(tp_con) & (tf_any | tf_unknown)) == 0
					&& c.is_type_assignable_to(source, tp_con) {
					has_matching_constrained_tp = true
					break
				}
			}
			if has_matching_constrained_tp {
				mut all_non_callable_other := true
				for om in other_targets {
					if c.is_callable_param_type(om) {
						all_non_callable_other = false
						break
					}
				}
				if all_non_callable_other {
					for tp in tp_targets {
						c.infer_types(mut ctx, source, tp, contravariant, depth + 1)
					}
					sa.rewind(s_mark)
					return
				}
			}
		}
	}
	multi_tp := tp_targets.len > 1 && !contravariant
	has_multi_tp_cond := (tp_targets.len > 1
		|| (tp_targets.len >= 1 && other_targets.len > 0)) && !contravariant
	sa.rewind(s_mark)
	for ti in 0 .. td.scalar1 {
		tm := c.store.type_list_at(td.scalar0 + ti)
		if multi_tp && c.store.kind(tm) == .type_parameter {
			idx := ctx.find_param_index(tm)
			if idx >= 0 {
				ctx.add_fallback_candidate(idx, source)
				continue
			}
		}
		if has_multi_tp_cond && c.store.kind(tm) == .conditional {
			cd_t := c.store.get(tm)
			if c.cond_branch_tmpl_is_never(cd_t, false) {
				tp_cand := c.cond_branch_tmpl_as_tp(cd_t, true)
				if tp_cand != mem.nil_type_id {
					idx := ctx.find_param_index(tp_cand)
					if idx >= 0 {
						ctx.add_fallback_candidate(idx, source)
						continue
					}
				}
			}
			if c.store.kind(cd_t.type0) == .type_parameter
				&& ctx.find_param_index(cd_t.type0) >= 0 {
				continue
			}
		}
		if c.ctx_has_type_param(mut ctx, tm) {
			c.infer_types(mut ctx, source, tm, contravariant, depth + 1)
		}
	}
}

fn (mut c Checker) get_mapped_index_value_type(src mem.TypeId, is_num_idx bool, depth int) ?mem.TypeId {
	if src == mem.nil_type_id || depth > 4 {
		return none
	}
	mut cur := src
	d0 := c.store.get(cur)
	if d0.kind == .type_reference && d0.type0 != mem.nil_type_id
		&& (c.store.get(d0.type0).object_flags & of_alias_target) != 0 {
		exp := if d0.scalar1 > 0 {
			c.expand_deferred_alias_type_ref(cur)
		} else {
			c.get_declared_type_of_symbol(c.store.get(d0.type0).symbol)
		}
		if exp != mem.nil_type_id && exp != cur {
			cur = exp
		}
	}
	if depth > 0 && (c.store.flags(cur) & tf_structured_type) != 0 {
		sm := c.resolve_structured_type_members(cur)
		for si in 0 .. sm.indices_len {
			s_ix := c.store.index_at(sm.indices_start + si)
			if is_num_idx && (c.store.flags(s_ix.key_type) & tf_number) == 0 {
				continue
			}
			return s_ix.value_type
		}
	}
	d := c.store.get(cur)
	if d.kind == .mapped && d.type1 != mem.nil_type_id {
		m_ex := c.store.type_extra_of(d)
		if m_ex.type3 == mem.nil_type_id {
			mut val_ty := mem.nil_type_id
			tpl_d := c.store.get(d.type1)
			if tpl_d.kind == .indexed_access && tpl_d.type1 == d.type0 {
				val_ty = c.get_mapped_index_value_type(tpl_d.type0, is_num_idx, depth + 1) or {
					return none
				}
			} else if (!is_num_idx && (c.store.flags(m_ex.type2) & tf_string) != 0)
				|| (is_num_idx && (c.store.flags(m_ex.type2) & tf_number) != 0) {
				val_ty = d.type1
			}
			if val_ty != mem.nil_type_id {
				if (d.scalar0 & 4) != 0 && c.strict_null_checks() && !c.exact_optional_property_types() {
					return c.get_optional_type(val_ty, true)
				}
				return val_ty
			}
		}
	}
	return none
}

fn (c &Checker) type_references_tp_fast(ty mem.TypeId, target_tp mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || target_tp == mem.nil_type_id {
		return false
	}
	if ty == target_tp {
		return true
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (c.store.known_tp_var_mask_from_data(ty, d) & 4) != 0 {
		return false
	}
	if d.kind == .type_parameter {
		return false
	}
	if depth >= 6 {
		return true
	}
	match d.kind {
		.type_reference {
			for i in 0 .. d.scalar1 {
				if c.type_references_tp_fast(c.store.type_list_at(d.scalar0 + i), target_tp,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.union, .intersection {
			for i in 0 .. d.scalar1 {
				if c.type_references_tp_fast(c.store.type_list_at(d.scalar0 + i), target_tp,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				if c.type_references_tp_fast(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					target_tp, depth + 1) {
					return true
				}
			}
			return false
		}
		.indexed_access {
			return c.type_references_tp_fast(d.type0, target_tp, depth + 1)
				|| c.type_references_tp_fast(d.type1, target_tp, depth + 1)
		}
		else {
			return true
		}
	}
}

@[noinline]
fn (mut c Checker) infer_from_mapped_type(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, depth int) {
	if depth > 20 {
		ctx.skip_unrel_seq++
		if ctx.memo_recording || ctx.sw_recording {
			ctx.memo_depth_capped = true
		}
		return
	}
	td := c.store.get(target)
	if td.kind != .mapped {
		return
	}
	sd := c.store.get(source)
	if (sd.flags & tf_union) != 0 {
		for i in 0 .. sd.scalar1 {
			c.infer_from_mapped_type(mut ctx, c.store.type_list_at(sd.scalar0 + i), target,
				contravariant, depth + 1)
		}
		return
	}
	if (sd.flags & (tf_structured_type | tf_object)) == 0 {
		return
	}
	sm := if sm_hit := c.store.get_members(source) {
		sm_hit
	} else {
		c.resolve_members_for_infer_slow(source)
	}
	map_tp := td.type0
	tpl_ty := td.type1
	t_ex := c.store.type_extra_of(td)
	con_ty := t_ex.type2
	con_idx := ctx.find_param_index(con_ty)
	if con_idx >= 0 && t_ex.type3 == mem.nil_type_id && !ctx.inferences[con_idx].is_fixed
		&& sm.props_len > 0 {
		for i in 0 .. sm.props_len {
			sp := c.store.prop_at(sm.props_start + i)
			if sp.name_atom == mem.empty_atom_id {
				continue
			}
			k_lit := c.store.get_string_literal_type_atom(sp.name_atom, false)
			ctx.add_candidate(con_idx, k_lit, contravariant)
		}
	}
	if t_ex.type3 != mem.nil_type_id && con_idx >= 0 && tpl_ty == map_tp
		&& !ctx.inferences[con_idx].is_fixed && sm.props_len > 0 {
		for i in 0 .. sm.props_len {
			sp := c.store.prop_at(sm.props_start + i)
			if sp.name_atom == mem.empty_atom_id {
				continue
			}
			c.infer_types(mut ctx, sp.prop_type, con_ty, contravariant, depth + 1)
		}
		return
	}
	// Homomorphic mapped type (e.g. Partial<T>, Readonly<T>, Omit<T, K>): infer T from source
	con_d := c.store.get(con_ty)
	if con_d.kind == .index {
		hom_idx := ctx.find_param_index(con_d.type0)
		if hom_idx >= 0 {
			tpl_d := c.store.get(tpl_ty)
			if tpl_d.kind == .indexed_access && tpl_d.type0 == con_d.type0 && tpl_d.type1 == map_tp {
				c.infer_types(mut ctx, source, con_d.type0, contravariant, depth + 1)
				return
			}
		}
	} else if con_d.kind == .conditional && c.store.kind(con_d.type0) == .index {
		inner_idx_d := c.store.get(con_d.type0)
		if ctx.find_param_index(inner_idx_d.type0) >= 0 {
			tpl_d := c.store.get(tpl_ty)
			if tpl_d.kind == .indexed_access && tpl_d.type0 == inner_idx_d.type0
				&& tpl_d.type1 == map_tp {
				c.infer_types(mut ctx, source, inner_idx_d.type0, contravariant, depth + 1)
				return
			}
		}
	}
	// Non-homomorphic template inference (e.g. Record<K, V>): infer V from property values or index signatures
	if tpl_ty != mem.nil_type_id && c.ctx_has_type_param(mut ctx, tpl_ty) {
		tpl_refs_map_tp := map_tp != mem.nil_type_id
			&& c.type_references_tp_fast(tpl_ty, map_tp, 0)
		if sm.props_len > 0 {
			if !tpl_refs_map_tp && sm.props_len > 1 && c.store.kind(tpl_ty) == .type_parameter {
				mut prop_tys := []mem.TypeId{cap: int(sm.props_len) + 2}
				for i in 0 .. sm.props_len {
					sp := c.store.prop_at(sm.props_start + i)
					if sp.name_atom == mem.empty_atom_id {
						continue
					}
					prop_tys << sp.prop_type
				}
				if sm.has_string_index && sm.string_index_ty != mem.nil_type_id {
					prop_tys << sm.string_index_ty
				}
				if sm.has_number_index && sm.number_index_ty != mem.nil_type_id {
					prop_tys << sm.number_index_ty
				}
				if prop_tys.len > 0 {
					u_ty := c.get_union_type(prop_tys)
					c.infer_types(mut ctx, u_ty, tpl_ty, contravariant, depth + 1)
				}
				unsafe {
					prop_tys.free()
				}
				return
			}
			for i in 0 .. sm.props_len {
				sp := c.store.prop_at(sm.props_start + i)
				if sp.name_atom == mem.empty_atom_id {
					continue
				}
				inst_tpl := if tpl_refs_map_tp {
					k_lit := c.store.get_string_literal_type_atom(sp.name_atom, false)
					c.instantiate_type(tpl_ty, c.store.create_simple_type_mapper(map_tp,
						k_lit))
				} else {
					tpl_ty
				}
				c.infer_types(mut ctx, sp.prop_type, inst_tpl, contravariant, depth + 1)
			}
		}
		if sm.has_string_index && sm.string_index_ty != mem.nil_type_id {
			mut inst_tpl := if tpl_refs_map_tp {
				c.instantiate_type(tpl_ty, c.store.create_simple_type_mapper(map_tp,
					c.store.string_type))
			} else {
				tpl_ty
			}
			if c.store.kind(inst_tpl) == .indexed_access {
				id := c.store.get(inst_tpl)
				mut obj_t := id.type0
				if c.store.kind(obj_t) == .type_reference
					&& (c.store.get(c.store.get(obj_t).type0).object_flags & of_alias_target) != 0 {
					exp_o := c.expand_mapped_alias_type_ref(obj_t)
					if exp_o != mem.nil_type_id && exp_o != obj_t {
						obj_t = exp_o
					}
				}
				if c.store.kind(obj_t) == .mapped {
					om := c.store.get(obj_t)
					if om.type1 != mem.nil_type_id {
						inst_tpl = if om.type0 != mem.nil_type_id {
							c.instantiate_type(om.type1,
								c.store.create_simple_type_mapper(om.type0, id.type1))
						} else {
							om.type1
						}
					}
				} else if c.store.kind(obj_t) in [.object, .type_reference] {
					om_rm := c.resolve_structured_type_members(obj_t)
					if om_rm.has_string_index && om_rm.string_index_ty != mem.nil_type_id {
						inst_tpl = om_rm.string_index_ty
					}
				}
			}
			c.infer_types(mut ctx, sm.string_index_ty, inst_tpl, contravariant, depth + 1)
		}
		if sm.has_number_index && sm.number_index_ty != mem.nil_type_id {
			mut inst_tpl := if tpl_refs_map_tp {
				c.instantiate_type(tpl_ty, c.store.create_simple_type_mapper(map_tp,
					c.store.number_type))
			} else {
				tpl_ty
			}
			if c.store.kind(inst_tpl) == .indexed_access {
				id := c.store.get(inst_tpl)
				mut obj_t := id.type0
				if c.store.kind(obj_t) == .type_reference
					&& (c.store.get(c.store.get(obj_t).type0).object_flags & of_alias_target) != 0 {
					exp_o := c.expand_mapped_alias_type_ref(obj_t)
					if exp_o != mem.nil_type_id && exp_o != obj_t {
						obj_t = exp_o
					}
				}
				if c.store.kind(obj_t) == .mapped {
					om := c.store.get(obj_t)
					if om.type1 != mem.nil_type_id {
						inst_tpl = if om.type0 != mem.nil_type_id {
							c.instantiate_type(om.type1,
								c.store.create_simple_type_mapper(om.type0, id.type1))
						} else {
							om.type1
						}
					}
				} else if c.store.kind(obj_t) in [.object, .type_reference] {
					om_rm := c.resolve_structured_type_members(obj_t)
					if om_rm.has_number_index && om_rm.number_index_ty != mem.nil_type_id {
						inst_tpl = om_rm.number_index_ty
					} else if om_rm.has_string_index && om_rm.string_index_ty != mem.nil_type_id {
						inst_tpl = om_rm.string_index_ty
					}
				}
			}
			c.infer_types(mut ctx, sm.number_index_ty, inst_tpl, contravariant, depth + 1)
		}
	}
}

@[noinline]
fn (mut c Checker) instantiate_sig_inf_noinline(sig_id mem.SignatureId, mapper MapperId) mem.SignatureId {
	if sig_id == mem.nil_signature_id || mapper == nil_mapper_id {
		return sig_id
	}
	sig0 := c.store.get_sig(sig_id)
	if sig0.is_no_free_tv()
		|| ((c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 && sig0.type_params_len == 0) {
		return sig_id
	}
	return c.instantiate_signature(sig_id, mapper)
}

@[noinline]
fn (mut c Checker) infer_from_sig_erase_target_tps(t_call0 mem.SignatureId, tsig &SignatureData) mem.SignatureId {
	if tsig.type_params_len <= 8 {
		tn := int(tsig.type_params_len)
		mut s_ttp := [8]mem.TypeId{}
		mut s_vals := [8]mem.TypeId{}
		mut s_unk := [8]mem.TypeId{}
		for ti in 0 .. tn {
			tp := c.store.type_list_at(tsig.type_params_start + u32(ti))
			s_ttp[ti] = tp
			s_unk[ti] = c.store.unknown_type
			con := c.get_constraint_of_type_parameter(tp)
			s_vals[ti] = if con != mem.nil_type_id && con != tp {
				con
			} else {
				c.store.unknown_type
			}
		}
		ttp_v := ptr_view(unsafe { &s_ttp[0] }, tn)
		unk_mapper := c.store.create_type_mapper(ttp_v, ptr_view(unsafe { &s_unk[0] }, tn))
		for ti in 0 .. tn {
			for oti in 0 .. tn {
				if s_vals[ti] == s_ttp[oti] {
					s_vals[ti] = c.store.unknown_type
					break
				}
			}
			if s_vals[ti] != c.store.unknown_type {
				s_vals[ti] = c.instantiate_type(s_vals[ti], unk_mapper)
			}
		}
		t_erase_mapper := c.store.create_type_mapper(ttp_v, ptr_view(unsafe { &s_vals[0] }, tn))
		return c.instantiate_sig_inf_noinline(t_call0, t_erase_mapper)
	}
	t_tp := c.store.type_list_slice(tsig.type_params_start, tsig.type_params_len)
	mut t_vals := []mem.TypeId{len: t_tp.len}
	for ti, tp in t_tp {
		con := c.get_constraint_of_type_parameter(tp)
		t_vals[ti] = if con != mem.nil_type_id && con != tp {
			con
		} else {
			c.store.unknown_type
		}
	}
	mut unk_vals := []mem.TypeId{len: t_tp.len, init: c.store.unknown_type}
	unk_mapper := c.store.create_type_mapper(t_tp, unk_vals)
	for ti in 0 .. t_vals.len {
		for other_tp in t_tp {
			if t_vals[ti] == other_tp {
				t_vals[ti] = c.store.unknown_type
				break
			}
		}
		if t_vals[ti] != c.store.unknown_type {
			t_vals[ti] = c.instantiate_type(t_vals[ti], unk_mapper)
		}
	}
	t_erase_mapper := c.store.create_type_mapper(t_tp, t_vals)
	unsafe {
		t_vals.free()
		unk_vals.free()
	}
	return c.instantiate_sig_inf_noinline(t_call0, t_erase_mapper)
}

@[noinline]
fn (mut c Checker) infer_from_sig_with_s_ctx(mut ctx InferenceContext, s_call0 mem.SignatureId, ssig &SignatureData, eff_tsig_id mem.SignatureId, eff_tsig &SignatureData, depth int) mem.SignatureId {
	ctx.memo_param_hit = true
	s_tp := c.store.type_list_slice(ssig.type_params_start, ssig.type_params_len)
	np := if ssig.params_len < eff_tsig.params_len {
		ssig.params_len
	} else {
		eff_tsig.params_len
	}
	mut partial_mapper := nil_mapper_id
	if ctx.inferences.len <= 8 {
		mut s_ptps := [8]mem.TypeId{}
		mut s_pvals := [8]mem.TypeId{}
		mut pn := 0
		for ci in 0 .. ctx.inferences.len {
			cinfo := ctx.inferences[ci]
			if cinfo.is_fixed && cinfo.inferred_type != mem.nil_type_id {
				s_ptps[pn] = cinfo.type_parameter
				s_pvals[pn] = cinfo.inferred_type
				pn++
			} else if cinfo.candidates.len > 0 || cinfo.contra_candidates.len > 0 {
				s_ptps[pn] = cinfo.type_parameter
				s_pvals[pn] = c.get_inferred_type_at(mut ctx, ci)
				pn++
			}
		}
		if pn > 0 {
			partial_mapper = c.store.create_type_mapper(ptr_view(unsafe { &s_ptps[0] },
				pn), ptr_view(unsafe { &s_pvals[0] }, pn))
		}
	} else {
		mut sa := ctx.ensure_scratch_arena_ptr()
		s_mark := sa.mark()
		mut p_tps := inf_scratch_alloc_empty[mem.TypeId](mut sa, ctx.inferences.len)
		mut p_vals := inf_scratch_alloc_empty[mem.TypeId](mut sa, ctx.inferences.len)
		for ci in 0 .. ctx.inferences.len {
			cinfo := ctx.inferences[ci]
			if cinfo.is_fixed && cinfo.inferred_type != mem.nil_type_id {
				inf_scratch_push(mut p_tps, mut sa, cinfo.type_parameter)
				inf_scratch_push(mut p_vals, mut sa, cinfo.inferred_type)
			} else if cinfo.candidates.len > 0 || cinfo.contra_candidates.len > 0 {
				inf_scratch_push(mut p_tps, mut sa, cinfo.type_parameter)
				inf_scratch_push(mut p_vals, mut sa, c.get_inferred_type_at(mut ctx, ci))
			}
		}
		if p_tps.len > 0 {
			partial_mapper = c.store.create_type_mapper(p_tps, p_vals)
		}
		sa.rewind(s_mark)
	}
	mut s_ctx, s_pooled := c.acquire_inference_context_ptr(s_tp)
	t_has_rest := eff_tsig.params_len > 0
		&& c.store.sig_param_at(eff_tsig.params_start + eff_tsig.params_len - 1).is_rest
	mapped_tsig_id := if partial_mapper != nil_mapper_id {
		c.instantiate_sig_inf_noinline(eff_tsig_id, partial_mapper)
	} else {
		eff_tsig_id
	}
	eff_np := if t_has_rest { ssig.params_len } else { np }
	for i in 0 .. eff_np {
		sp0_ty := c.get_sig_param_type_raw(s_call0, i)
		if !c.infer_target_slot_has_tp_fast(sp0_ty) {
			continue
		}
		eff_tp0 := if t_has_rest {
			c.get_sig_param_type_at(mapped_tsig_id, i, true)
		} else {
			c.get_sig_param_type_raw(mapped_tsig_id, i)
		}
		if eff_tp0 == mem.nil_type_id {
			break
		}
		c.infer_types(mut s_ctx, eff_tp0, sp0_ty, false, depth + 1)
	}
	mut eff_ssig_id := s_call0
	if s_tp.len <= 8 {
		mut s_inf_buf := [8]mem.TypeId{}
		mut s_inf_view := ptr_view(unsafe { &s_inf_buf[0] }, s_tp.len)
		c.fill_inferred_types_into(mut s_ctx, mut s_inf_view)
		s_mapper := if s_ctx.mapper != nil_mapper_id {
			s_ctx.mapper
		} else {
			c.store.create_type_mapper(s_tp, s_inf_view)
		}
		c.release_inference_context_ptr(mut s_ctx, s_pooled)
		eff_ssig_id = c.instantiate_sig_inf_noinline(s_call0, s_mapper)
	} else {
		s_inferred := c.get_inferred_types(mut s_ctx)
		s_mapper := if s_ctx.mapper != nil_mapper_id {
			s_ctx.mapper
		} else {
			c.store.create_type_mapper(s_tp, s_inferred)
		}
		c.release_inference_context_ptr(mut s_ctx, s_pooled)
		unsafe {
			s_inferred.free()
		}
		eff_ssig_id = c.instantiate_sig_inf_noinline(s_call0, s_mapper)
	}
	return eff_ssig_id
}

@[inline]
fn (mut c Checker) infer_target_slot_has_tp_fast(tp_ty mem.TypeId) bool {
	if tp_ty == mem.nil_type_id {
		return false
	}
	td := c.store.get(tp_ty)
	if (td.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (td.object_flags & of_noinfer) != 0 {
		return false
	}
	if td.kind != .type_parameter && (c.store.known_tp_var_mask_from_data(tp_ty, td) & 4) != 0 {
		return false
	}
	return true
}

@[inline]
fn (mut c Checker) infer_target_slot_kind_fast(ctx &InferenceContext, tp_ty mem.TypeId) (bool, int) {
	if tp_ty == mem.nil_type_id {
		return false, -1
	}
	td := c.store.get(tp_ty)
	if (td.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (td.object_flags & of_noinfer) != 0 {
		return false, -1
	}
	if td.kind == .type_parameter {
		idx := ctx.find_param_index(tp_ty)
		if idx < 0 || ctx.inferences[idx].is_fixed {
			return false, -1
		}
		return true, idx
	}
	if (c.store.known_tp_var_mask_from_data(tp_ty, td) & 4) != 0 {
		return false, -1
	}
	if ctx.has_tp_fast_get(tp_ty) == 3 {
		return false, -1
	}
	return true, -1
}

@[inline]
fn (mut c Checker) infer_sig_slot_to_target(mut ctx InferenceContext, sp_ty mem.TypeId, tp_ty mem.TypeId, tp_idx int, contravariant bool, depth int) {
	if sp_ty == mem.nil_type_id {
		return
	}
	if tp_idx >= 0 {
		ctx.sw_found_tp = true
		if depth < 10 && c.infer_depth < 16 && !ctx.blocked && sp_ty != c.store.wildcard_type
			&& !(ctx.skip_identical && sp_ty == tp_ty) {
			ctx.add_candidate(tp_idx, sp_ty, contravariant)
		}
		return
	}
	if ctx.skip_identical && sp_ty == tp_ty {
		return
	}
	c.infer_types(mut ctx, sp_ty, tp_ty, contravariant, depth + 1)
}

@[noinline]
fn (mut c Checker) infer_from_sig_rest_param(mut ctx InferenceContext, eff_ssig_id mem.SignatureId, eff_ssig &SignatureData, eff_tsig_id mem.SignatureId, eff_tsig &SignatureData, contravariant bool, depth int) {
	rest_i := int(eff_tsig.params_len) - 1
	s_len := int(eff_ssig.params_len)
	fixed_n := if s_len < rest_i { s_len } else { rest_i }
	for i in 0 .. fixed_n {
		tp_ty := c.get_sig_param_type_raw(eff_tsig_id, u32(i))
		need_inf, tp_idx := c.infer_target_slot_kind_fast(ctx, tp_ty)
		if !need_inf {
			continue
		}
		sp_ty := c.get_sig_param_type_raw(eff_ssig_id, u32(i))
		c.infer_sig_slot_to_target(mut ctx, sp_ty, tp_ty, tp_idx, !contravariant, depth)
	}
	tp_rest_ty := c.get_sig_param_type_raw(eff_tsig_id, u32(rest_i))
	if !c.infer_target_slot_has_tp_fast(tp_rest_ty) {
		return
	}
	if s_len == int(eff_tsig.params_len)
		&& c.store.sig_param_at(eff_ssig.params_start + u32(rest_i)).is_rest {
		sp_rest_ty := c.get_sig_param_type_raw(eff_ssig_id, u32(rest_i))
		c.infer_types(mut ctx, sp_rest_ty, tp_rest_ty, !contravariant, depth + 1)
	} else if s_len <= rest_i {
		rest_tup := c.store.create_tuple_type(empty_view[TupleElementInfo](), false,
			mem.nil_type_id)
		c.infer_types(mut ctx, rest_tup, tp_rest_ty, !contravariant, depth + 1)
	} else {
		mut sa := ctx.ensure_scratch_arena_ptr()
		s_mark := sa.mark()
		mut rest_elems := inf_scratch_alloc_empty[TupleElementInfo](mut sa, s_len - rest_i)
		for i in rest_i .. s_len {
			sp := c.store.sig_param_at(eff_ssig.params_start + u32(i))
			mut elem_ty := c.get_sig_param_type_raw(eff_ssig_id, u32(i))
			if sp.is_rest && c.store.kind(elem_ty) == .tuple {
				td_sub := c.store.get(elem_ty)
				for si in 0 .. td_sub.scalar1 {
					inf_scratch_push(mut rest_elems, mut sa, c.store.tuple_elem_at(td_sub.scalar0 + si))
				}
				continue
			}
			if sp.is_rest {
				elem_ty = c.get_element_type_of_array_type(elem_ty)
			}
			inf_scratch_push(mut rest_elems, mut sa, TupleElementInfo{
				element_type: elem_ty
				is_optional:  sp.is_optional
				is_rest:      sp.is_rest
			})
		}
		rest_tup := c.store.create_tuple_type(rest_elems, false, mem.nil_type_id)
		sa.rewind(s_mark)
		c.infer_types(mut ctx, rest_tup, tp_rest_ty, !contravariant, depth + 1)
	}
}

@[noinline]
fn (mut c Checker) infer_from_sig_unify_tps_slow(s_call0 mem.SignatureId, ssig &SignatureData, tsig &SignatureData) mem.SignatureId {
	s_tp := c.store.type_list_slice(ssig.type_params_start, ssig.type_params_len)
	t_tp := c.store.type_list_slice(tsig.type_params_start, tsig.type_params_len)
	s_mapper := c.store.create_type_mapper(s_tp, t_tp)
	return c.instantiate_sig_inf_noinline(s_call0, s_mapper)
}

@[noinline]
fn (mut c Checker) infer_from_sig_predicate_slow(mut ctx InferenceContext, eff_ssig_id mem.SignatureId, eff_tsig_id mem.SignatureId, contravariant bool, depth int) {
	tpred := c.get_sig_predicate(eff_tsig_id)
	spred := c.get_sig_predicate(eff_ssig_id)
	if tpred.target_type != mem.nil_type_id && spred.target_type != mem.nil_type_id {
		c.infer_types(mut ctx, spred.target_type, tpred.target_type, contravariant, depth + 1)
	}
}

@[noinline]
fn (mut c Checker) infer_instantiate_lazy_sig_type_slow(raw mem.TypeId, mapper MapperId) mem.TypeId {
	return c.instantiate_type(raw, mapper)
}

@[inline]
fn (mut c Checker) infer_inst_non_tp_with_tv(raw mem.TypeId, rd &TypeData, tv_bits u8, mapper MapperId) mem.TypeId {
	if mapper == nil_mapper_id || ((tv_bits & 1) != 0 && (tv_bits & 2) == 0) {
		return raw
	}
	ikey := (u64(raw) << 32) | u64(mapper)
	if !isnil(c.inst_l1) {
		hit := inst_l1_get(c.inst_l1, c.inst_l1_mask, ikey)
		if hit != 0 {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.inst_l1_hits++
				}
			}
			return mem.TypeId(hit)
		}
	}
	return c.instantiate_type_slow(raw, mapper, rd, tv_bits, ikey)
}

@[inline]
fn (mut c Checker) infer_sig_param_type_raw(raw mem.TypeId, sig &SignatureData) mem.TypeId {
	if !sig.is_lazy_shell() || raw == mem.nil_type_id {
		return raw
	}
	rd := c.store.get(raw)
	if (rd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return raw
	}
	ib := rd.extra_u8 >> 4
	tv_bits := if ib != 0 { ib } else { c.store.get_tp_var_bits_side(raw) }
	if (tv_bits & 12) == 4 {
		return raw
	}
	if rd.kind == .type_parameter {
		return c.infer_lookup_tp_in_mapper(raw, sig.mapper)
	}
	return c.infer_inst_non_tp_with_tv(raw, rd, tv_bits, sig.mapper)
}

@[inline]
fn (mut c Checker) infer_sig_param_type(sig &SignatureData, idx u32) mem.TypeId {
	raw := c.store.sig_param_at(sig.params_start + idx).param_type
	return c.infer_sig_param_type_raw(raw, sig)
}

@[inline]
fn (mut c Checker) infer_sig_ret_type(sig_id mem.SignatureId, sig &SignatureData) mem.TypeId {
	if sig_id == mem.nil_signature_id || sig.resolved_ret_type == mem.nil_type_id {
		return mem.nil_type_id
	}
	return c.infer_sig_param_type_raw(sig.resolved_ret_type, sig)
}

@[noinline]
fn (mut c Checker) infer_from_sig_prepare_generic_slow(mut ctx InferenceContext, s_call0 mem.SignatureId, t_call0 mem.SignatureId, ssig &SignatureData, tsig &SignatureData, depth int) (mem.SignatureId, mem.SignatureId, bool, bool) {
	mut eff_ssig_id := s_call0
	mut eff_tsig_id := t_call0
	used_s_ctx := ssig.type_params_len > 0 && tsig.type_params_len == 0
	if tsig.type_params_len > 0 && ssig.type_params_len == 0 {
		eff_tsig_id = c.infer_from_sig_erase_target_tps(t_call0, tsig)
	}
	if ssig.type_params_len > 0 && tsig.type_params_len > 0 {
		if ssig.type_params_len != tsig.type_params_len {
			return eff_ssig_id, eff_tsig_id, false, false
		}
		eff_ssig_id = c.infer_from_sig_unify_tps_slow(s_call0, ssig, tsig)
	}
	if used_s_ctx {
		eff_tsig := if eff_tsig_id == t_call0 { tsig } else { c.store.get_sig(eff_tsig_id) }
		eff_ssig_id = c.infer_from_sig_with_s_ctx(mut ctx, s_call0, ssig, eff_tsig_id,
			eff_tsig, depth)
	}
	return eff_ssig_id, eff_tsig_id, used_s_ctx, true
}

@[inline]
fn infer_ctx_tp_mask(ctx &InferenceContext) u64 {
	mut m := u64(0)
	for inf in ctx.inferences {
		if inf.type_parameter != mem.nil_type_id {
			m |= u64(1) << (u32(inf.type_parameter) & 63)
		}
	}
	return m
}

@[inline]
fn (mut c Checker) infer_lookup_tp_in_mapper(raw mem.TypeId, mapper MapperId) mem.TypeId {
	if mapper == nil_mapper_id {
		return raw
	}
	md := c.store.mappers.get(u32(mapper))
	if md.kind() == .simple {
		return if md.source() == raw { md.target() } else { raw }
	}
	if md.kind() == .array {
		ln := md.list_len()
		st_i := md.list_start()
		p_ptr := c.store.mapper_pairs.view_ptr(st_i, ln)
		if !isnil(p_ptr) {
			for i in 0 .. int(ln) {
				if unsafe { p_ptr[i].source } == raw {
					return unsafe { p_ptr[i].target }
				}
			}
			return raw
		}
		for i in 0 .. ln {
			p := c.store.mapper_pairs.get(st_i + i)
			if p.source == raw {
				return p.target
			}
		}
		return raw
	}
	return c.infer_instantiate_lazy_sig_type_slow(raw, mapper)
}

struct LazyInferMask {
mut:
	checked        bool
	ctx_mask       u64
	mapper_has_ctx bool
}

@[inline]
fn (mut c Checker) infer_target_lazy_slot_type(ctx &InferenceContext, sig &SignatureData, raw mem.TypeId, mut lm LazyInferMask) (mem.TypeId, bool) {
	if raw == mem.nil_type_id {
		return mem.nil_type_id, false
	}
	if !sig.is_lazy_shell() {
		return raw, true
	}
	rd := c.store.get(raw)
	if (rd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (rd.object_flags & of_noinfer) != 0 {
		return mem.nil_type_id, false
	}
	ib := rd.extra_u8 >> 4
	tv_bits := if ib != 0 { ib } else { c.store.get_tp_var_bits_side(raw) }
	if (tv_bits & 12) == 4 {
		return mem.nil_type_id, false
	}
	if rd.kind == .type_parameter {
		return c.infer_lookup_tp_in_mapper(raw, sig.mapper), true
	}
	if !lm.checked {
		lm.checked = true
		lm.ctx_mask = infer_ctx_tp_mask(ctx)
		lm.mapper_has_ctx = c.mapper_targets_could_reference_tp_mask(sig.mapper,
			lm.ctx_mask, 0)
	}
	if !lm.mapper_has_ctx && !c.type_could_reference_tp_mask(raw, lm.ctx_mask, 0) {
		return mem.nil_type_id, false
	}
	return c.infer_inst_non_tp_with_tv(raw, rd, tv_bits, sig.mapper), true
}

@[inline]
fn (mut c Checker) sig_has_any_ctx_tp(mut ctx InferenceContext, sig_id mem.SignatureId, sig &SignatureData) bool {
	if sig.type_params_len > 0 {
		for ti in u32(0) .. sig.type_params_len {
			tp := c.store.type_list_at(sig.type_params_start + ti)
			con := c.get_constraint_of_type_parameter(tp)
			if con != mem.nil_type_id && con != tp && c.ctx_has_type_param(mut ctx, con) {
				return true
			}
		}
	}
	if sig.this_param_type != mem.nil_type_id && c.ctx_has_type_param(mut ctx, sig.this_param_type) {
		return true
	}
	mut lm := LazyInferMask{}
	if sig.resolved_ret_type != mem.nil_type_id {
		ret_ty, ok := c.infer_target_lazy_slot_type(ctx, sig, sig.resolved_ret_type, mut lm)
		if ok && ret_ty != mem.nil_type_id && c.ctx_has_type_param(mut ctx, ret_ty) {
			return true
		}
	}
	for i in u32(0) .. sig.params_len {
		raw_p := c.store.sig_param_at(sig.params_start + i).param_type
		pty, ok := c.infer_target_lazy_slot_type(ctx, sig, raw_p, mut lm)
		if ok && pty != mem.nil_type_id && c.ctx_has_type_param(mut ctx, pty) {
			return true
		}
	}
	if sig.has_type_predicate() {
		tpred := c.get_sig_predicate(sig_id)
		if tpred.target_type != mem.nil_type_id && c.ctx_has_type_param(mut ctx, tpred.target_type) {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) infer_try_mark_sig_no_free_tv(sig_id mem.SignatureId, sig &SignatureData) {
	if sig.type_params_len != 0 || sig.has_type_predicate() || sig.is_lazy_shell()
		|| sig.resolved_ret_type == mem.nil_type_id
		|| !c.store.is_sig_concrete_type(sig.resolved_ret_type)
		|| !c.store.is_sig_concrete_type(sig.this_param_type) {
		return
	}
	for pi in u32(0) .. sig.params_len {
		pt := c.store.sig_param_at(sig.params_start + pi).param_type
		if pt == mem.nil_type_id || !c.store.is_sig_concrete_type(pt) {
			return
		}
	}
	c.store.set_sig_tp_var_bits(sig_id, 1)
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_from_sig_lazy_multi_params_slow(mut ctx InferenceContext, eff_ssig_id mem.SignatureId, eff_ssig &SignatureData, eff_tsig &SignatureData, s_params &SignatureParam, t_params &SignatureParam, s_is_lazy bool, n u32, contravariant bool, depth int) bool {
	mut t_lm := LazyInferMask{}
	mut inferred_any := false
	// Cache up to 8 distinct raw_tp resolutions within this signature (eff_tsig.mapper is invariant).
	mut c_raw := [8]mem.TypeId{}
	mut c_res := [8]mem.TypeId{}
	mut c_idx := [8]i8{} // -2 = skip, -1 = structural, >= 0 = tp_idx
	mut c_len := 0
	for i in u32(0) .. n {
		raw_tp := if !isnil(t_params) {
			unsafe { t_params[i].param_type }
		} else {
			c.store.sig_param_at(eff_tsig.params_start + i).param_type
		}
		if raw_tp == mem.nil_type_id {
			continue
		}
		mut tp_ty := mem.nil_type_id
		mut tp_idx := -2
		mut hit := false
		for k in 0 .. c_len {
			if c_raw[k] == raw_tp {
				tp_ty = c_res[k]
				tp_idx = int(c_idx[k])
				hit = true
				break
			}
		}
		if !hit {
			resolved_tp, tp_ok := c.infer_target_lazy_slot_type(ctx, eff_tsig, raw_tp,
				mut t_lm)
			if tp_ok {
				need_inf, idx0 := c.infer_target_slot_kind_fast(ctx, resolved_tp)
				if need_inf {
					tp_ty = resolved_tp
					tp_idx = idx0
				}
			}
			if c_len < 8 && tp_idx < 127 {
				c_raw[c_len] = raw_tp
				c_res[c_len] = tp_ty
				c_idx[c_len] = i8(tp_idx)
				c_len++
			}
		}
		if tp_idx == -2 {
			continue
		}
		inferred_any = true
		raw_sp := if !isnil(s_params) {
			unsafe { s_params[i].param_type }
		} else {
			c.store.sig_param_at(eff_ssig.params_start + i).param_type
		}
		sp_ty := if s_is_lazy {
			c.infer_sig_param_type_raw(raw_sp, eff_ssig)
		} else {
			raw_sp
		}
		c.infer_sig_slot_to_target(mut ctx, sp_ty, tp_ty, tp_idx, !contravariant, depth)
	}
	raw_ret := eff_tsig.resolved_ret_type
	if raw_ret != mem.nil_type_id {
		mut t_ret := mem.nil_type_id
		mut ret_idx := -2
		mut hit_ret := false
		for k in 0 .. c_len {
			if c_raw[k] == raw_ret {
				t_ret = c_res[k]
				ret_idx = int(c_idx[k])
				hit_ret = true
				break
			}
		}
		if !hit_ret {
			resolved_ret, t_ret_ok := c.infer_target_lazy_slot_type(ctx, eff_tsig, raw_ret,
				mut t_lm)
			if t_ret_ok {
				need_ret, idx0 := c.infer_target_slot_kind_fast(ctx, resolved_ret)
				if need_ret {
					t_ret = resolved_ret
					ret_idx = idx0
				}
			}
		}
		if ret_idx != -2 {
			inferred_any = true
			eff_s_ret := if s_is_lazy {
				c.infer_sig_ret_type(eff_ssig_id, eff_ssig)
			} else {
				eff_ssig.resolved_ret_type
			}
			c.infer_sig_slot_to_target(mut ctx, eff_s_ret, t_ret, ret_idx, contravariant,
				depth)
		}
	}
	return inferred_any
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_from_signature_lazy_params_slow(mut ctx InferenceContext, eff_ssig_id mem.SignatureId, eff_ssig &SignatureData, eff_tsig &SignatureData, s_has_rest bool, contravariant bool, depth int) bool {
	t_params := c.store.sig_params.view_ptr(eff_tsig.params_start, eff_tsig.params_len)
	s_params := c.store.sig_params.view_ptr(eff_ssig.params_start, eff_ssig.params_len)
	s_is_lazy := eff_ssig.is_lazy_shell()
	if !s_has_rest {
		n := if eff_ssig.params_len < eff_tsig.params_len {
			eff_ssig.params_len
		} else {
			eff_tsig.params_len
		}
		if n >= 2 {
			return c.infer_from_sig_lazy_multi_params_slow(mut ctx, eff_ssig_id, eff_ssig,
				eff_tsig, s_params, t_params, s_is_lazy, n, contravariant, depth)
		}
		// Fast zero-array 1-slot cache for n <= 1 (covers ~78% of calls: param 0 + ret).
		mut t_lm := LazyInferMask{}
		mut inferred_any := false
		mut c0_raw := mem.nil_type_id
		mut c0_res := mem.nil_type_id
		mut c0_idx := -2
		if n == 1 {
			raw_tp := if !isnil(t_params) {
				unsafe { t_params[0].param_type }
			} else {
				c.store.sig_param_at(eff_tsig.params_start).param_type
			}
			if raw_tp != mem.nil_type_id {
				c0_raw = raw_tp
				resolved_tp, tp_ok := c.infer_target_lazy_slot_type(ctx, eff_tsig, raw_tp,
					mut t_lm)
				if tp_ok {
					need_inf, idx0 := c.infer_target_slot_kind_fast(ctx, resolved_tp)
					if need_inf {
						c0_res = resolved_tp
						c0_idx = idx0
						inferred_any = true
						raw_sp := if !isnil(s_params) {
							unsafe { s_params[0].param_type }
						} else {
							c.store.sig_param_at(eff_ssig.params_start).param_type
						}
						sp_ty := if s_is_lazy {
							c.infer_sig_param_type_raw(raw_sp, eff_ssig)
						} else {
							raw_sp
						}
						c.infer_sig_slot_to_target(mut ctx, sp_ty, resolved_tp, idx0,
							!contravariant, depth)
					}
				}
			}
		}
		raw_ret := eff_tsig.resolved_ret_type
		if raw_ret != mem.nil_type_id {
			mut t_ret := mem.nil_type_id
			mut ret_idx := -2
			if raw_ret == c0_raw {
				t_ret = c0_res
				ret_idx = c0_idx
			} else {
				resolved_ret, t_ret_ok := c.infer_target_lazy_slot_type(ctx, eff_tsig,
					raw_ret, mut t_lm)
				if t_ret_ok {
					need_ret, idx0 := c.infer_target_slot_kind_fast(ctx, resolved_ret)
					if need_ret {
						t_ret = resolved_ret
						ret_idx = idx0
					}
				}
			}
			if ret_idx != -2 {
				inferred_any = true
				eff_s_ret := if s_is_lazy {
					c.infer_sig_ret_type(eff_ssig_id, eff_ssig)
				} else {
					eff_ssig.resolved_ret_type
				}
				c.infer_sig_slot_to_target(mut ctx, eff_s_ret, t_ret, ret_idx,
					contravariant, depth)
			}
		}
		return inferred_any
	}
	mut t_lm := LazyInferMask{}
	mut inferred_any := false
	s_rest_i := eff_ssig.params_len - 1
	for i in u32(0) .. eff_tsig.params_len {
		raw_tp := if !isnil(t_params) {
			unsafe { t_params[i].param_type }
		} else {
			c.store.sig_param_at(eff_tsig.params_start + i).param_type
		}
		tp_ty, tp_ok := c.infer_target_lazy_slot_type(ctx, eff_tsig, raw_tp, mut t_lm)
		if !tp_ok {
			continue
		}
		need_inf, tp_idx := c.infer_target_slot_kind_fast(ctx, tp_ty)
		if !need_inf {
			continue
		}
		sp_ty := if i < s_rest_i {
			raw_sp := if !isnil(s_params) {
				unsafe { s_params[i].param_type }
			} else {
				c.store.sig_param_at(eff_ssig.params_start + i).param_type
			}
			if s_is_lazy {
				c.infer_sig_param_type_raw(raw_sp, eff_ssig)
			} else {
				raw_sp
			}
		} else {
			c.get_sig_param_type_at(eff_ssig_id, i, true)
		}
		if sp_ty == mem.nil_type_id {
			break
		}
		c.infer_sig_slot_to_target(mut ctx, sp_ty, tp_ty, tp_idx, !contravariant, depth)
	}
	t_ret, t_ret_ok := c.infer_target_lazy_slot_type(ctx, eff_tsig, eff_tsig.resolved_ret_type,
		mut t_lm)
	if t_ret_ok {
		need_ret, ret_idx := c.infer_target_slot_kind_fast(ctx, t_ret)
		if need_ret {
			inferred_any = true
			eff_s_ret := if s_is_lazy {
				c.infer_sig_ret_type(eff_ssig_id, eff_ssig)
			} else {
				eff_ssig.resolved_ret_type
			}
			c.infer_sig_slot_to_target(mut ctx, eff_s_ret, t_ret, ret_idx, contravariant,
				depth)
		}
	}
	return inferred_any
}

@[noinline]
fn (mut c Checker) infer_from_signature(mut ctx InferenceContext, s_call0 mem.SignatureId, t_call0 mem.SignatureId, contravariant bool, depth int) {
	tsig := c.store.get_sig(t_call0)
	if tsig.is_no_free_tv() {
		return
	}
	t_tv_bits := c.store.get_sig_tp_var_bits(t_call0) & 3
	if t_tv_bits == 1 {
		if tsig.type_params_len == 0 {
			return
		}
		if tsig.type_params_len <= 8 {
			mut has_own := false
			for ti in u32(0) .. tsig.type_params_len {
				if ctx.find_param_index(c.store.type_list_at(tsig.type_params_start + ti)) >= 0 {
					has_own = true
					break
				}
			}
			if !has_own {
				return
			}
		}
	}
	ssig := c.store.get_sig(s_call0)
	if s_call0 == t_call0 && ssig.type_params_len == 0 && ctx.skip_identical {
		return
	}
	if ssig.type_params_len > 0 && tsig.type_params_len > 0
		&& ssig.type_params_len != tsig.type_params_len {
		return
	}
	if (ssig.type_params_len > 0 || tsig.type_params_len > 0)
		&& !c.sig_has_any_ctx_tp(mut ctx, t_call0, tsig) {
		if t_tv_bits == 0 && tsig.type_params_len == 0 {
			c.infer_try_mark_sig_no_free_tv(t_call0, tsig)
		}
		return
	}
	mut eff_ssig_id := s_call0
	mut eff_tsig_id := t_call0
	mut used_s_ctx := false
	if _unlikely_(ssig.type_params_len > 0 || tsig.type_params_len > 0) {
		mut ok := true
		eff_ssig_id, eff_tsig_id, used_s_ctx, ok = c.infer_from_sig_prepare_generic_slow(mut ctx,
			s_call0, t_call0, ssig, tsig, depth)
		if !ok {
			return
		}
	}
	eff_ssig := if eff_ssig_id == s_call0 { ssig } else { c.store.get_sig(eff_ssig_id) }
	eff_tsig := if eff_tsig_id == t_call0 { tsig } else { c.store.get_sig(eff_tsig_id) }
	prev_skip_eq := ctx.skip_identical
	if used_s_ctx {
		ctx.skip_identical = true
	}
	t_is_lazy := eff_tsig.is_lazy_shell()
	s_is_lazy := eff_ssig.is_lazy_shell()
	t_has_rest := eff_tsig.params_len > 0
		&& c.store.sig_param_at(eff_tsig.params_start + eff_tsig.params_len - 1).is_rest
	mut all_slots_skipped := !used_s_ctx && eff_tsig_id == t_call0 && t_tv_bits == 0
		&& eff_tsig.type_params_len == 0 && !t_has_rest && !eff_tsig.has_type_predicate()
		&& !t_is_lazy
	if t_has_rest {
		c.infer_from_sig_rest_param(mut ctx, eff_ssig_id, eff_ssig, eff_tsig_id, eff_tsig,
			contravariant, depth)
		mut t_lm := LazyInferMask{}
		t_ret, t_ret_ok := c.infer_target_lazy_slot_type(ctx, eff_tsig, eff_tsig.resolved_ret_type,
			mut t_lm)
		if t_ret_ok {
			need_ret, ret_idx := c.infer_target_slot_kind_fast(ctx, t_ret)
			if need_ret {
				eff_s_ret := if s_is_lazy {
					c.infer_sig_ret_type(eff_ssig_id, eff_ssig)
				} else {
					eff_ssig.resolved_ret_type
				}
				c.infer_sig_slot_to_target(mut ctx, eff_s_ret, t_ret, ret_idx, contravariant,
					depth)
			}
		}
	} else {
		s_has_rest := eff_ssig.params_len > 0
			&& c.store.sig_param_at(eff_ssig.params_start + eff_ssig.params_len - 1).is_rest
		if t_is_lazy {
			c.infer_from_signature_lazy_params_slow(mut ctx, eff_ssig_id, eff_ssig,
				eff_tsig, s_has_rest, contravariant, depth)
		} else {
			if s_has_rest {
				all_slots_skipped = false
				s_rest_i := eff_ssig.params_len - 1
				for i in 0 .. eff_tsig.params_len {
					tp_ty := c.store.sig_param_at(eff_tsig.params_start + i).param_type
					if tp_ty == mem.nil_type_id {
						continue
					}
					need_inf, tp_idx := c.infer_target_slot_kind_fast(ctx, tp_ty)
					if !need_inf {
						continue
					}
					sp_ty := if i < s_rest_i {
						if s_is_lazy {
							c.infer_sig_param_type(eff_ssig, i)
						} else {
							c.store.sig_param_at(eff_ssig.params_start + i).param_type
						}
					} else {
						c.get_sig_param_type_at(eff_ssig_id, i, true)
					}
					if sp_ty == mem.nil_type_id {
						break
					}
					// Parameter position flips variance!
					c.infer_sig_slot_to_target(mut ctx, sp_ty, tp_ty, tp_idx, !contravariant,
						depth)
				}
			} else {
				n := if eff_ssig.params_len < eff_tsig.params_len {
					all_slots_skipped = false
					eff_ssig.params_len
				} else {
					eff_tsig.params_len
				}
				if n == 1 {
					tp_ty := c.store.sig_param_at(eff_tsig.params_start).param_type
					if tp_ty != mem.nil_type_id {
						need_inf, tp_idx := c.infer_target_slot_kind_fast(ctx, tp_ty)
						if need_inf {
							all_slots_skipped = false
							sp_ty := if s_is_lazy {
								c.infer_sig_param_type(eff_ssig, 0)
							} else {
								c.store.sig_param_at(eff_ssig.params_start).param_type
							}
							c.infer_sig_slot_to_target(mut ctx, sp_ty, tp_ty, tp_idx,
								!contravariant, depth)
						}
					}
				} else {
					for i in 0 .. n {
						tp_ty := c.store.sig_param_at(eff_tsig.params_start + i).param_type
						if tp_ty == mem.nil_type_id {
							continue
						}
						need_inf, tp_idx := c.infer_target_slot_kind_fast(ctx, tp_ty)
						if !need_inf {
							continue
						}
						all_slots_skipped = false
						sp_ty := if s_is_lazy {
							c.infer_sig_param_type(eff_ssig, i)
						} else {
							c.store.sig_param_at(eff_ssig.params_start + i).param_type
						}
						// Parameter position flips variance!
						c.infer_sig_slot_to_target(mut ctx, sp_ty, tp_ty, tp_idx,
							!contravariant, depth)
					}
				}
			}
			t_ret := eff_tsig.resolved_ret_type
			if t_ret != mem.nil_type_id {
				need_ret, ret_idx := c.infer_target_slot_kind_fast(ctx, t_ret)
				if need_ret {
					all_slots_skipped = false
					eff_s_ret := if s_is_lazy {
						c.infer_sig_ret_type(eff_ssig_id, eff_ssig)
					} else {
						eff_ssig.resolved_ret_type
					}
					c.infer_sig_slot_to_target(mut ctx, eff_s_ret, t_ret, ret_idx,
						contravariant, depth)
				}
			}
		}
	}
	if all_slots_skipped {
		c.infer_try_mark_sig_no_free_tv(t_call0, eff_tsig)
	}
	if eff_tsig.has_type_predicate() && eff_ssig.has_type_predicate() {
		c.infer_from_sig_predicate_slow(mut ctx, eff_ssig_id, eff_tsig_id, contravariant,
			depth)
	}
	if used_s_ctx {
		ctx.skip_identical = prev_skip_eq
	}
}

fn is_numeric_prop_atom(s string) bool {
	if s.len == 0 {
		return false
	}
	for ch in s {
		if ch < `0` || ch > `9` {
			return false
		}
	}
	return true
}

fn (c &Checker) same_target_symbol(a mem.TypeId, b mem.TypeId) bool {
	sa := c.store.get(a).symbol
	sb := c.store.get(b).symbol
	return sa != nil_global_symbol_id && sa == sb
}

@[noinline]
fn (mut c Checker) record_infer_base_miss_slow(miss_key u64) {
	c.base_rel_miss_cache.set(miss_key, 1)
}

@[noinline]
fn (mut c Checker) build_heritage_src_mapper_slow(sd &TypeData) MapperId {
	src_tps := c.get_type_parameters_of_type(sd.type0)
	if src_tps.len == 0 {
		return nil_mapper_id
	}
	src_raw_args := c.store.type_list_slice(sd.scalar0, sd.scalar1)
	raw_clipped := if src_raw_args.len > src_tps.len {
		src_raw_args[..src_tps.len]
	} else {
		src_raw_args
	}
	src_args := c.pad_type_arguments_with_defaults(src_tps, raw_clipped)
	mut mapper := nil_mapper_id
	if src_args.len == src_tps.len {
		mapper = c.store.create_type_mapper(src_tps, src_args)
	}
	if src_args.data != raw_clipped.data {
		unsafe {
			src_args.free()
		}
	}
	return mapper
}

@[noinline]
fn (mut c Checker) infer_base_get_heritage_elem_slow(ht mem.NodeId) mem.TypeId {
	return c.get_type_from_heritage_clause_element(ht)
}

@[noinline]
fn (mut c Checker) infer_base_instantiate_slow(bty mem.TypeId, sd &TypeData, mut src_mapper &MapperId, mut mapper_built &bool) mem.TypeId {
	if !unsafe { *mapper_built } {
		unsafe {
			*mapper_built = true
			*src_mapper = c.build_heritage_src_mapper_slow(sd)
		}
	}
	if unsafe { *src_mapper } != nil_mapper_id {
		return c.instantiate_type(bty, unsafe { *src_mapper })
	}
	return bty
}

@[noinline]
fn (mut c Checker) infer_base_commit_heritage_slow(decl_ty mem.TypeId, bases [8]mem.TypeId, count u8) {
	mut wa := c.relations[0].ensure_worker_rel_arenas_ptr()
	if isnil(wa.base_heritages) {
		wa.base_heritages = mem.alloc_noscan_array[InferBaseHeritageEntry](inf_base_heritage_slots)
	}
	slot := int((u64(u32(decl_ty)) * u64(0x9e37_79b9_7f4a_7c15)) >> 58)
	mut entry := unsafe { &wa.base_heritages[slot] }
	entry.decl_ty = decl_ty
	entry.raw_count = count
	entry.incomplete = false
	for i in 0 .. int(count) {
		entry.raw_bases[i] = bases[i]
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) infer_from_base_types_cached_slow(mut ctx InferenceContext, target mem.TypeId, sd &TypeData, td &TypeData, entry InferBaseHeritageEntry, can_read_cache bool, can_write_miss bool, miss_key u64, contravariant bool, depth int) bool {
	mut mapper_built := false
	mut src_mapper := nil_mapper_id
	mut hit_depth_limit := false
	for hi in 0 .. int(entry.raw_count) {
		mut bty := entry.raw_bases[hi]
		if bty == mem.nil_type_id {
			continue
		}
		ubd := c.store.get(bty)
		if can_read_cache && ubd.kind == .type_reference && ubd.type0 != mem.nil_type_id
			&& ubd.type0 != td.type0 && !c.same_target_symbol(ubd.type0, td.type0)
			&& (c.store.get(ubd.type0).object_flags & of_alias_target) == 0 {
			sub_miss_key := (u64(1) << 63) | (u64(u32(ubd.type0)) << 32) | u64(u32(td.type0))
			if c.base_rel_miss_cache.contains(sub_miss_key) {
				continue
			}
		}
		if (c.store.known_tp_var_mask_from_data(bty, ubd) & 1) == 0 {
			bty = c.infer_base_instantiate_slow(bty, sd, mut &src_mapper, mut &mapper_built)
		}
		bd := c.store.get(bty)
		if bd.kind == .type_reference && c.same_target_symbol(bd.type0, td.type0) {
			c.infer_types(mut ctx, bty, target, contravariant, depth + 1)
			return true
		}
		if bd.kind == .type_reference {
			if depth + 1 >= 6 {
				hit_depth_limit = true
			} else if c.infer_from_base_types(mut ctx, bty, target, contravariant, depth + 1) {
				return true
			}
		}
	}
	if can_write_miss && !hit_depth_limit {
		c.record_infer_base_miss_slow(miss_key)
	}
	return false
}

@[noinline]
fn (mut c Checker) infer_from_base_types(mut ctx InferenceContext, source mem.TypeId, target mem.TypeId, contravariant bool, depth int) bool {
	if depth >= 6 {
		if ctx.memo_recording || ctx.sw_recording {
			ctx.memo_depth_capped = true
		}
		return false
	}
	sd := c.store.get(source)
	td := c.store.get(target)
	if sd.type0 == mem.nil_type_id || td.type0 == mem.nil_type_id {
		return false
	}
	can_read_cache := c.resolving_members.count() == 0
	can_write_miss := depth == 0 && can_read_cache
	miss_key := (u64(1) << 63) | (u64(u32(sd.type0)) << 32) | u64(u32(td.type0))
	if can_read_cache {
		if c.base_rel_miss_cache.contains(miss_key) {
			return false
		}
		wa := c.relations[0].worker_rel_arenas
		if !isnil(wa) && !isnil(wa.base_heritages) {
			slot := int((u64(u32(sd.type0)) * u64(0x9e37_79b9_7f4a_7c15)) >> 58)
			entry := unsafe { wa.base_heritages[slot] }
			if entry.decl_ty == sd.type0 && !entry.incomplete {
				return c.infer_from_base_types_cached_slow(mut ctx, target, sd, td,
					entry, can_read_cache, can_write_miss, miss_key, contravariant, depth)
			}
		}
	}
	base_sym_id := c.store.get(sd.type0).symbol
	if base_sym_id == nil_global_symbol_id {
		if can_write_miss {
			c.record_infer_base_miss_slow(miss_key)
		}
		return false
	}
	sym := c.env.get_symbol_compact(base_sym_id)
	if sym.decl_len == 0 {
		if can_write_miss {
			c.record_infer_base_miss_slow(miss_key)
		}
		return false
	}
	t_sym := c.store.get(td.type0).symbol
	if t_sym == nil_global_symbol_id {
		if can_write_miss {
			c.record_infer_base_miss_slow(miss_key)
		}
		return false
	}
	decl_count := c.env.symbol_decl_count(base_sym_id)
	if decl_count == 0 {
		if can_write_miss {
			c.record_infer_base_miss_slow(miss_key)
		}
		return false
	}
	mut mapper_built := false
	mut src_mapper := nil_mapper_id
	mut found := false
	mut hit_depth_limit := false
	mut collected_bases := [8]mem.TypeId{}
	mut collected_n := u8(0)
	mut can_commit_heritage := can_read_cache
	for di in 0 .. decl_count {
		d := c.env.symbol_decl_at(base_sym_id, di) or { continue }
		sf := c.env.source_file(d.file_id)
		if isnil(sf) {
			continue
		}
		dk := sf.kind(d.node)
		if dk !in [.interface_declaration, .class_declaration, .class_expression] {
			continue
		}
		clauses := sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)
		n_cl := sf.tree.list_len(clauses)
		if n_cl == 0 {
			continue
		}
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		for ci in 0 .. n_cl {
			cl := sf.tree.list_at(clauses, ci)
			tok := unsafe { ast.SyntaxKind(u16(sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok != .extends_keyword {
				continue
			}
			ht_list := sf.tree.get_list_field_row(cl, &ast.slot_types)
			n_ht := sf.tree.list_len(ht_list)
			for hi in 0 .. n_ht {
				ht := sf.tree.list_at(ht_list, hi)
				raw_bty := c.infer_base_get_heritage_elem_slow(ht)
				if raw_bty == mem.nil_type_id {
					continue
				}
				if can_commit_heritage {
					if int(collected_n) < 8 {
						collected_bases[int(collected_n)] = raw_bty
						collected_n++
					} else {
						can_commit_heritage = false
					}
				}
				mut bty := raw_bty
				ubd := c.store.get(bty)
				if can_read_cache && ubd.kind == .type_reference && ubd.type0 != mem.nil_type_id
					&& ubd.type0 != td.type0 && !c.same_target_symbol(ubd.type0, td.type0)
					&& (c.store.get(ubd.type0).object_flags & of_alias_target) == 0 {
					sub_miss_key := (u64(1) << 63) | (u64(u32(ubd.type0)) << 32) | u64(u32(td.type0))
					if c.base_rel_miss_cache.contains(sub_miss_key) {
						continue
					}
				}
				if (c.store.known_tp_var_mask_from_data(bty, ubd) & 1) == 0 {
					bty = c.infer_base_instantiate_slow(bty, sd, mut &src_mapper,
						mut &mapper_built)
				}
				bd := c.store.get(bty)
				if bd.kind == .type_reference && c.same_target_symbol(bd.type0, td.type0) {
					c.restore_file(prev_sf, prev_bf, prev_idx)
					if can_commit_heritage && di == decl_count - 1 && ci == n_cl - 1
						&& hi == n_ht - 1 {
						c.infer_base_commit_heritage_slow(sd.type0, collected_bases,
							collected_n)
					}
					c.infer_types(mut ctx, bty, target, contravariant, depth + 1)
					return true
				}
				if bd.kind == .type_reference {
					if depth + 1 >= 6 {
						hit_depth_limit = true
					} else {
						c.restore_file(prev_sf, prev_bf, prev_idx)
						if c.infer_from_base_types(mut ctx, bty, target, contravariant,
							depth + 1) {
							found = true
							break
						}
						c.enter_file(d.file_id)
					}
				}
			}
			if found {
				break
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
		if found {
			return true
		}
	}
	if can_commit_heritage {
		c.infer_base_commit_heritage_slow(sd.type0, collected_bases, collected_n)
	}
	if can_write_miss && !hit_depth_limit {
		c.record_infer_base_miss_slow(miss_key)
	}
	return false
}

@[noinline]
fn (c &Checker) is_iterable_like_type_ref(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if d.kind != .type_reference || d.type0 == mem.nil_type_id || d.scalar1 < 1 {
		return false
	}
	sym_id := c.store.get(d.type0).symbol
	if sym_id == nil_global_symbol_id {
		return false
	}
	name := c.atom_text(c.env.get_symbol_compact(sym_id).name_atom)
	return match name {
		'Iterable', 'IterableIterator', 'Iterator', 'ArrayLike', 'ReadonlyArray', 'Array' { true }
		else { false }
	}
}

@[noinline]
fn (mut c Checker) infer_from_template_literal(mut ctx InferenceContext, str_val string, target mem.TypeId, contravariant bool, depth int) {
	td := c.store.get(target)
	// TemplateLiteral stores text atoms in scalar2.. or type_lists; if simple prefix/suffix, extract middle
	span_types := c.store.type_list_slice(td.scalar0, td.scalar1)
	if span_types.len == 0 {
		return
	}
	// Stored as alternating [literal_text_type, placeholder_type, literal_text_type, ...]
	mut pos := 0
	for i := 0; i < span_types.len; i++ {
		st_id := span_types[i]
		st_d := c.store.get(st_id)
		if (st_d.flags & tf_string_literal) != 0 {
			lit := c.atom_text(mem.AtomId(st_d.scalar0))
			if pos + lit.len > str_val.len || str_val[pos..pos + lit.len] != lit {
				return
			}
			pos += lit.len
		} else {
			// Placeholder type: find next literal anchor if any
			mut end_pos := str_val.len
			if i + 1 < span_types.len {
				next_d := c.store.get(span_types[i + 1])
				if (next_d.flags & tf_string_literal) != 0 {
					next_lit := c.atom_text(mem.AtomId(next_d.scalar0))
					if next_lit.len > 0 {
						found := str_val.index_after(next_lit, pos) or { return }
						end_pos = found
					}
				}
			}
			sub := str_val[pos..end_pos]
			sub_ty := c.store.get_string_literal_type(sub, false)
			c.infer_types(mut ctx, sub_ty, st_id, contravariant, depth + 1)
			pos = end_pos
		}
	}
}

pub fn (mut c Checker) get_inferred_types(mut ctx InferenceContext) []mem.TypeId {
	mut result := []mem.TypeId{len: ctx.inferences.len}
	c.fill_inferred_types_into(mut ctx, mut result)
	return result
}

fn (mut c Checker) compute_inferred_mapper(mut ctx InferenceContext) MapperId {
	n_inf := ctx.inferences.len
	if n_inf == 0 {
		ctx.mapper = nil_mapper_id
		return nil_mapper_id
	}
	if n_inf <= 8 {
		mut s_inf := [8]mem.TypeId{}
		mut v := ptr_view(unsafe { &s_inf[0] }, n_inf)
		c.fill_inferred_types_into(mut ctx, mut v)
		return ctx.mapper
	}
	mut sa := ctx.ensure_scratch_arena_ptr()
	s_mark := sa.mark()
	mut h_inf := inf_scratch_alloc_zeroed[mem.TypeId](mut sa, n_inf)
	c.fill_inferred_types_into(mut ctx, mut h_inf)
	sa.rewind(s_mark)
	return ctx.mapper
}

@[noinline]
fn (mut c Checker) fill_inferred_types_into(mut ctx InferenceContext, mut result []mem.TypeId) {
	c.infer_depth++
	n_inf := ctx.inferences.len
	for i in 0 .. n_inf {
		ty := c.get_inferred_type_at(mut ctx, i)
		ctx.inferences[i].inferred_type = ty
		result[i] = ty
	}
	if n_inf <= 8 {
		mut s_tps := [8]mem.TypeId{}
		for i in 0 .. n_inf {
			s_tps[i] = ctx.inferences[i].type_parameter
		}
		ctx.mapper = c.store.create_type_mapper(ptr_view(unsafe { &s_tps[0] }, n_inf),
			result)
	} else {
		mut sa := ctx.ensure_scratch_arena_ptr()
		s_mark := sa.mark()
		mut tps := inf_scratch_alloc_empty[mem.TypeId](mut sa, n_inf)
		for info in ctx.inferences {
			inf_scratch_push(mut tps, mut sa, info.type_parameter)
		}
		ctx.mapper = c.store.create_type_mapper(tps, result)
		sa.rewind(s_mark)
	}
	c.infer_depth--
}

fn (mut c Checker) widen_inferred_candidate(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind == .literal {
		if d.literal_kind == .enum_literal {
			return ty
		}
		if (d.object_flags & of_fresh_literal) != 0 {
			return c.store.get_widened_literal_type(ty)
		}
		return ty
	}
	if (d.flags & tf_object) != 0 && (d.object_flags & of_fresh_literal) != 0 {
		return c.get_regular_type_of_object_literal(ty)
	}
	if (d.flags & tf_union) != 0 {
		if d.scalar1 <= 16 {
			mut s_w := [16]mem.TypeId{}
			mut changed := false
			for ui in 0 .. int(d.scalar1) {
				m := c.store.type_list_at(d.scalar0 + u32(ui))
				wm := c.widen_inferred_candidate(m)
				if wm != m {
					changed = true
				}
				s_w[ui] = wm
			}
			return if changed {
				c.get_union_type(ptr_view(unsafe { &s_w[0] }, int(d.scalar1)))
			} else {
				ty
			}
		}
		mut widened := []mem.TypeId{cap: int(d.scalar1)}
		mut changed := false
		for ui in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + ui)
			wm := c.widen_inferred_candidate(m)
			if wm != m {
				changed = true
			}
			widened << wm
		}
		res_w := if changed { c.get_union_type(widened) } else { ty }
		unsafe {
			widened.free()
		}
		return res_w
	}
	if (d.flags & (tf_undefined | tf_null)) != 0 && !c.strict_null_checks() {
		return c.store.any_type
	}
	return ty
}

fn (mut c Checker) get_inferred_type_at(mut ctx InferenceContext, idx int) mem.TypeId {
	info := ctx.inferences[idx]
	if info.is_fixed && info.inferred_type != mem.nil_type_id {
		return info.inferred_type
	}
	if info.candidates.len > 0 {
		// Check if candidates should keep literal types (const type param, literal return context, or constraint extends string/number/boolean/symbol/keyof)
		keep_literals := info.is_const || info.keep_literals
			|| c.constraint_preserves_literals(info.constraint)
		mut inferred := mem.nil_type_id
		if info.candidates.len == 1 {
			c0 := info.candidates[0]
			inferred = if keep_literals {
				c.store.get_regular_type_of_literal_type(c0)
			} else {
				c.widen_inferred_candidate(c0)
			}
		} else if info.candidates.len <= 8 {
			mut s_cands := [8]mem.TypeId{}
			mut s_fresh := [8]bool{}
			for ci, cand in info.candidates {
				cd := c.store.get(cand)
				s_fresh[ci] = (cd.flags & tf_object) != 0 && (cd.object_flags & of_fresh_literal) != 0
				s_cands[ci] = if keep_literals {
					c.store.get_regular_type_of_literal_type(cand)
				} else {
					c.widen_inferred_candidate(cand)
				}
			}
			inferred = if c.infer_depth >= 8 {
				s_cands[0]
			} else {
				c.get_common_supertype_for_inference(ptr_view(unsafe { &s_cands[0] },
					info.candidates.len), ptr_view(unsafe { &s_fresh[0] }, info.candidates.len))
			}
		} else {
			mut cands := []mem.TypeId{cap: info.candidates.len}
			mut fresh_flags := []bool{cap: info.candidates.len}
			for cand in info.candidates {
				cd := c.store.get(cand)
				fresh_flags << (cd.flags & tf_object) != 0
					&& (cd.object_flags & of_fresh_literal) != 0
				if keep_literals {
					cands << c.store.get_regular_type_of_literal_type(cand)
				} else {
					cands << c.widen_inferred_candidate(cand)
				}
			}
			inferred = if c.infer_depth >= 8 {
				cands[0]
			} else {
				c.get_common_supertype_for_inference(cands, fresh_flags)
			}
			unsafe {
				cands.free()
				fresh_flags.free()
			}
		}
		if c.infer_depth < 8 && info.contra_candidates.len > 0 {
			contra := if info.contra_candidates.len == 1 {
				info.contra_candidates[0]
			} else {
				c.get_intersection_type(info.contra_candidates)
			}
			can_promote := if c.is_array_type(inferred) && c.is_readonly_array_type(contra) {
				true
			} else {
				inf_d := c.store.get(inferred)
				con_d := c.store.get(contra)
				(inf_d.flags & tf_object) != 0 && (con_d.flags & tf_object) != 0
					&& inf_d.symbol == nil_global_symbol_id
					&& con_d.symbol == nil_global_symbol_id
			}
			if contra != mem.nil_type_id {
				eff_contra := if c.store.kind(contra) == .type_reference
					&& c.store.get(contra).type0 != mem.nil_type_id
					&& (c.store.get(c.store.get(contra).type0).object_flags & of_alias_target) != 0 {
					exp_c := c.expand_deferred_alias_type_ref(contra)
					if exp_c != mem.nil_type_id { exp_c } else { contra }
				} else {
					contra
				}
				is_arr_to_tuple := c.is_array_type(inferred) && c.store.kind(inferred) != .tuple
					&& c.store.kind(eff_contra) == .tuple
				if is_arr_to_tuple && !c.is_type_assignable_to(inferred, eff_contra) {
					mut con_ok := true
					if info.has_constraint && info.constraint != mem.nil_type_id {
						inst_con := c.instantiate_type_with_inferences(info.constraint, ctx)
						if inst_con != mem.nil_type_id && !c.ctx_has_type_param(mut ctx, inst_con)
							&& !c.is_type_assignable_to(eff_contra, inst_con) {
							con_ok = false
						}
					}
					if con_ok && !c.ctx_has_type_param(mut ctx, eff_contra) {
						inferred = eff_contra
					}
				} else if can_promote && c.is_type_assignable_to(inferred, contra)
					&& !c.is_type_assignable_to(contra, inferred) {
					inferred = contra
				}
			}
		}
		if c.infer_depth < 8 && info.has_constraint && info.constraint != mem.nil_type_id {
			inst_con := c.instantiate_type_with_inferences(info.constraint, ctx)
			if !c.is_type_assignable_to(inferred, inst_con) && c.is_type_assignable_to(inst_con, inferred) {
				inferred = inst_con
			}
		}
		return inferred
	}
	if info.contra_candidates.len > 0 {
		return c.get_intersection_type(info.contra_candidates)
	}
	if info.fallback_candidates.len > 0 {
		keep_lit_fb := info.is_const || info.keep_literals
			|| c.constraint_preserves_literals(info.constraint)
		mut fb_res := mem.nil_type_id
		if info.fallback_candidates.len == 1 {
			c0 := info.fallback_candidates[0]
			fb_res = if keep_lit_fb {
				c.store.get_regular_type_of_literal_type(c0)
			} else {
				c.widen_inferred_candidate(c0)
			}
		} else if info.fallback_candidates.len <= 8 {
			mut s_cands := [8]mem.TypeId{}
			for ci, cand in info.fallback_candidates {
				s_cands[ci] = if keep_lit_fb {
					c.store.get_regular_type_of_literal_type(cand)
				} else {
					c.widen_inferred_candidate(cand)
				}
			}
			fb_res = if c.infer_depth >= 8 {
				s_cands[0]
			} else {
				c.get_best_common_type(ptr_view(unsafe { &s_cands[0] }, info.fallback_candidates.len))
			}
		} else {
			mut cands := []mem.TypeId{cap: info.fallback_candidates.len}
			for cand in info.fallback_candidates {
				if keep_lit_fb {
					cands << c.store.get_regular_type_of_literal_type(cand)
				} else {
					cands << c.widen_inferred_candidate(cand)
				}
			}
			fb_res = if c.infer_depth >= 8 {
				cands[0]
			} else {
				c.get_best_common_type(cands)
			}
			unsafe {
				cands.free()
			}
		}
		if c.infer_depth < 8 && info.has_constraint && info.constraint != mem.nil_type_id {
			inst_con := c.instantiate_type_with_inferences(info.constraint, ctx)
			if inst_con != mem.nil_type_id && !c.ctx_has_type_param(mut ctx, inst_con)
				&& !c.is_type_assignable_to(fb_res, inst_con) {
				return inst_con
			}
		}
		return fb_res
	}
	if info.default_type != mem.nil_type_id {
		return c.instantiate_type_with_inferences(info.default_type, ctx)
	}
	if info.has_constraint && info.constraint != mem.nil_type_id {
		return c.instantiate_type_with_inferences(info.constraint, ctx)
	}
	return c.store.unknown_type
}

fn (mut c Checker) instantiate_type_with_inferences(ty mem.TypeId, ctx &InferenceContext) mem.TypeId {
	if ctx.inferences.len <= 8 {
		mut s_tps := [8]mem.TypeId{}
		mut s_vals := [8]mem.TypeId{}
		mut n := 0
		for info in ctx.inferences {
			if info.inferred_type != mem.nil_type_id {
				s_tps[n] = info.type_parameter
				s_vals[n] = info.inferred_type
				n++
			}
		}
		if n == 0 {
			return ty
		}
		m := c.store.create_type_mapper(ptr_view(unsafe { &s_tps[0] }, n),
			ptr_view(unsafe { &s_vals[0] }, n))
		return c.instantiate_type(ty, m)
	}
	mut tps := []mem.TypeId{cap: ctx.inferences.len}
	mut vals := []mem.TypeId{cap: ctx.inferences.len}
	for info in ctx.inferences {
		if info.inferred_type != mem.nil_type_id {
			tps << info.type_parameter
			vals << info.inferred_type
		}
	}
	if tps.len == 0 {
		unsafe {
			tps.free()
			vals.free()
		}
		return ty
	}
	m := c.store.create_type_mapper(tps, vals)
	unsafe {
		tps.free()
		vals.free()
	}
	return c.instantiate_type(ty, m)
}

fn (mut c Checker) create_pass2_fixing_mapper(type_params []mem.TypeId, mut ctx InferenceContext, has_ret_ctx bool, mut ret_ctx InferenceContext) MapperId {
	if type_params.len <= 8 {
		mut s_vals := [8]mem.TypeId{}
		for idx in 0 .. type_params.len {
			if ctx.inferences[idx].candidates.len > 0 || ctx.inferences[idx].contra_candidates.len > 0
				|| ctx.inferences[idx].fallback_candidates.len > 0 {
				s_vals[idx] = c.get_inferred_type_at(mut ctx, idx)
			} else if has_ret_ctx && (ret_ctx.inferences[idx].candidates.len > 0
				|| ret_ctx.inferences[idx].contra_candidates.len > 0
				|| ret_ctx.inferences[idx].fallback_candidates.len > 0) {
				s_vals[idx] = c.get_inferred_type_at(mut ret_ctx, idx)
			} else {
				s_vals[idx] = type_params[idx]
			}
		}
		return c.store.create_type_mapper(type_params, ptr_view(unsafe { &s_vals[0] }, type_params.len))
	}
	mut vals := []mem.TypeId{cap: type_params.len}
	for idx in 0 .. type_params.len {
		if ctx.inferences[idx].candidates.len > 0 || ctx.inferences[idx].contra_candidates.len > 0
			|| ctx.inferences[idx].fallback_candidates.len > 0 {
			vals << c.get_inferred_type_at(mut ctx, idx)
		} else if has_ret_ctx && (ret_ctx.inferences[idx].candidates.len > 0
			|| ret_ctx.inferences[idx].contra_candidates.len > 0
			|| ret_ctx.inferences[idx].fallback_candidates.len > 0) {
			vals << c.get_inferred_type_at(mut ret_ctx, idx)
		} else {
			vals << type_params[idx]
		}
	}
	m := c.store.create_type_mapper(type_params, vals)
	unsafe {
		vals.free()
	}
	return m
}

fn (mut c Checker) create_pass2_call_wild_mapper(type_params []mem.TypeId, mut ctx InferenceContext, has_ret_ctx bool, mut ret_ctx InferenceContext) (MapperId, bool) {
	mut has_unfixed := false
	if type_params.len <= 8 {
		mut s_vals := [8]mem.TypeId{}
		for idx in 0 .. type_params.len {
			if ctx.inferences[idx].candidates.len > 0 || ctx.inferences[idx].contra_candidates.len > 0
				|| ctx.inferences[idx].fallback_candidates.len > 0 {
				s_vals[idx] = c.get_inferred_type_at(mut ctx, idx)
			} else if has_ret_ctx && (ret_ctx.inferences[idx].candidates.len > 0
				|| ret_ctx.inferences[idx].contra_candidates.len > 0
				|| ret_ctx.inferences[idx].fallback_candidates.len > 0) {
				s_vals[idx] = c.get_inferred_type_at(mut ret_ctx, idx)
			} else {
				s_vals[idx] = c.store.wildcard_type
				has_unfixed = true
			}
		}
		if !has_unfixed {
			return nil_mapper_id, false
		}
		return c.store.create_type_mapper(type_params, ptr_view(unsafe { &s_vals[0] }, type_params.len)), true
	}
	mut vals := []mem.TypeId{cap: type_params.len}
	for idx in 0 .. type_params.len {
		if ctx.inferences[idx].candidates.len > 0 || ctx.inferences[idx].contra_candidates.len > 0
			|| ctx.inferences[idx].fallback_candidates.len > 0 {
			vals << c.get_inferred_type_at(mut ctx, idx)
		} else if has_ret_ctx && (ret_ctx.inferences[idx].candidates.len > 0
			|| ret_ctx.inferences[idx].contra_candidates.len > 0
			|| ret_ctx.inferences[idx].fallback_candidates.len > 0) {
			vals << c.get_inferred_type_at(mut ret_ctx, idx)
		} else {
			vals << c.store.wildcard_type
			has_unfixed = true
		}
	}
	if !has_unfixed {
		unsafe {
			vals.free()
		}
		return nil_mapper_id, false
	}
	m := c.store.create_type_mapper(type_params, vals)
	unsafe {
		vals.free()
	}
	return m, true
}

fn (c &Checker) return_context_preserves_literals(con mem.TypeId) bool {
	if con == mem.nil_type_id {
		return false
	}
	cf := c.store.flags(con)
	if (cf & (tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal | tf_enum_literal | tf_unique_es_symbol | tf_index | tf_conditional | tf_indexed_access | tf_type_parameter | tf_substitution | tf_template_literal | tf_string_mapping)) != 0 {
		return true
	}
	if (cf & tf_union) != 0 {
		cd := c.store.get(con)
		for m in c.store.type_list_slice(cd.scalar0, cd.scalar1) {
			if c.return_context_preserves_literals(m) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) constraint_preserves_literals(con mem.TypeId) bool {
	return c.constraint_preserves_literals_depth(con, 0)
}

fn (mut c Checker) constraint_preserves_literals_depth(con mem.TypeId, depth int) bool {
	if con == mem.nil_type_id || depth > 3 {
		return false
	}
	cf := c.store.flags(con)
	if (cf & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_index | tf_conditional | tf_indexed_access | tf_type_parameter | tf_substitution | tf_template_literal | tf_string_mapping)) != 0 {
		return true
	}
	if (cf & tf_union) != 0 {
		cd := c.store.get(con)
		for m in c.store.type_list_slice(cd.scalar0, cd.scalar1) {
			if c.constraint_preserves_literals_depth(m, depth + 1) {
				return true
			}
		}
		return false
	}
	if (cf & (tf_object | tf_intersection)) != 0 {
		cd := c.store.get(con)
		if (cd.kind == .type_reference && cd.type0 != mem.nil_type_id
			&& (c.store.get(cd.type0).object_flags & of_alias_target) != 0)
			|| (cd.kind == .interface && (cd.object_flags & of_alias_target) != 0) {
			if cd.kind == .type_reference && c.is_deferred_cond_or_indexed_alias(cd.type0) {
				return true
			}
			exp := c.expand_deferred_alias_type_ref(con)
			if exp != mem.nil_type_id && exp != con {
				return c.constraint_preserves_literals_depth(exp, depth + 1)
			}
			return false
		}
		return c.object_constraint_has_literal_prop(con, depth + 1)
	}
	return false
}

fn (mut c Checker) object_constraint_has_literal_prop(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 4 {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_literal | tf_enum_literal | tf_unique_es_symbol | tf_template_literal | tf_string_mapping | tf_type_parameter | tf_index | tf_conditional | tf_indexed_access)) != 0 {
		return true
	}
	if (f & (tf_union | tf_intersection)) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			if c.object_constraint_has_literal_prop(c.store.type_list_at(d.scalar0 + i),
				depth + 1) {
				return true
			}
		}
		return false
	}
	if (f & tf_structured_type) != 0 {
		rm := c.resolve_structured_type_members(ty)
		for i in 0 .. rm.props_len {
			if c.object_constraint_has_literal_prop(c.store.prop_at(rm.props_start + i).prop_type,
				depth + 1) {
				return true
			}
		}
		for i in 0 .. rm.indices_len {
			if c.object_constraint_has_literal_prop(c.store.index_at(rm.indices_start + i).value_type,
				depth + 1) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) get_common_supertype_for_inference(types []mem.TypeId, fresh_flags []bool) mem.TypeId {
	if types.len == 0 {
		return c.store.never_type
	}
	if types.len == 1 {
		return types[0]
	}
	mut null_flags := u32(0)
	mut non_null := []mem.TypeId{cap: types.len}
	mut nn_fresh := []bool{cap: types.len}
	strict_null := c.strict_null_checks()
	for idx, t in types {
		if strict_null {
			tf := c.store.flags(t)
			if (tf & (tf_undefined | tf_null)) != 0 {
				null_flags |= tf & (tf_undefined | tf_null)
				continue
			}
			if (tf & tf_union) != 0 {
				rem := c.get_non_nullable_type(t)
				d := c.store.get(t)
				for ui in 0 .. d.scalar1 {
					mf := c.store.flags(c.store.type_list_at(d.scalar0 + ui))
					if (mf & (tf_undefined | tf_null)) != 0 {
						null_flags |= mf & (tf_undefined | tf_null)
					}
				}
				if rem != mem.nil_type_id && (c.store.flags(rem) & tf_never) == 0 {
					non_null << rem
					nn_fresh << (idx < fresh_flags.len && fresh_flags[idx])
				}
				continue
			}
		}
		non_null << t
		nn_fresh << (idx < fresh_flags.len && fresh_flags[idx])
	}
	if non_null.len == 0 {
		unsafe {
			non_null.free()
			nn_fresh.free()
		}
		return c.get_union_type(types)
	}
	mut uniq := []mem.TypeId{cap: non_null.len}
	mut uniq_fresh := []bool{cap: non_null.len}
	for i, t in non_null {
		mut dup := false
		for ui, u in uniq {
			if u == t {
				if nn_fresh[i] {
					uniq_fresh[ui] = true
				}
				dup = true
				break
			}
		}
		if !dup {
			uniq << t
			uniq_fresh << nn_fresh[i]
		}
	}
	unsafe {
		non_null.free()
		nn_fresh.free()
	}
	if uniq.len > 1 {
		mut fresh_cnt := 0
		for is_f in uniq_fresh {
			if is_f {
				fresh_cnt++
			}
		}
		if fresh_cnt > 1 {
			mut fresh := []mem.TypeId{cap: fresh_cnt}
			mut rest := []mem.TypeId{cap: uniq.len - fresh_cnt + 1}
			for i, t in uniq {
				if uniq_fresh[i] {
					fresh << t
				} else {
					rest << t
				}
			}
			rest << c.get_union_type(fresh)
			unsafe {
				fresh.free()
				uniq.free()
				uniq = rest
			}
		}
	}
	unsafe {
		uniq_fresh.free()
	}
	mut result := uniq[0]
	if uniq.len > 1 {
		lit_mask := tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal
		lit0 := c.store.flags(uniq[0]) & lit_mask
		mut all_same_lit_base := lit0 != 0
		if all_same_lit_base {
			for i in 1 .. uniq.len {
				if (c.store.flags(uniq[i]) & lit_mask) != lit0 {
					all_same_lit_base = false
					break
				}
			}
		}
		if all_same_lit_base {
			result = c.get_union_type(uniq)
		} else {
			mut best := uniq[0]
			for i in 1 .. uniq.len {
				if best != uniq[i] && c.is_type_strict_subtype_of(best, uniq[i]) {
					best = uniq[i]
				}
			}
			mut all_strict := true
			for t in uniq {
				if t != best && !c.is_type_strict_subtype_of(t, best) {
					all_strict = false
					break
				}
			}
			if all_strict {
				result = best
			} else {
				mut cand := uniq[0]
				for i in 1 .. uniq.len {
					if cand != uniq[i] && c.is_type_subtype_of(cand, uniq[i]) {
						cand = uniq[i]
					}
				}
				result = cand
			}
		}
	}
	unsafe {
		uniq.free()
	}
	if null_flags != 0 {
		mut parts := []mem.TypeId{cap: 3}
		parts << result
		if (null_flags & tf_null) != 0 {
			parts << c.store.null_type
		}
		if (null_flags & tf_undefined) != 0 {
			parts << c.store.undefined_type
		}
		res_n := c.get_union_type(parts)
		unsafe {
			parts.free()
		}
		return res_n
	}
	return result
}

pub fn (mut c Checker) get_best_common_type(types []mem.TypeId) mem.TypeId {
	if types.len == 0 {
		return c.store.never_type
	}
	if types.len == 1 {
		return types[0]
	}
	mut free_uniq := false
	uniq := if types.len <= 8 {
		types
	} else {
		free_uniq = true
		mut seen_u := mem.new_flat_map_u64[u8](types.len * 2)
		mut dedup := []mem.TypeId{cap: types.len}
		for t in types {
			if !seen_u.contains(u64(t)) {
				seen_u.set(u64(t), 1)
				dedup << t
			}
		}
		seen_u.free()
		dedup
	}
	if uniq.len == 1 {
		res0 := uniq[0]
		if free_uniq {
			unsafe {
				uniq.free()
			}
		}
		return res0
	}
	// Check if there is a single supertype among candidates
	mut best := uniq[0]
	mut all_subtype_of_best := true
	for i in 1 .. uniq.len {
		cand := uniq[i]
		if cand == best {
			continue
		}
		if !c.is_type_subtype_of(cand, best) {
			if c.is_type_subtype_of(best, cand) {
				best = cand
			} else {
				all_subtype_of_best = false
				break
			}
		}
	}
	if all_subtype_of_best {
		// Verify all elements before best are also subtypes of best
		mut valid := true
		for t in uniq {
			if t != best && !c.is_type_subtype_of(t, best) {
				valid = false
				break
			}
		}
		if valid {
			if free_uniq {
				unsafe {
					uniq.free()
				}
			}
			return best
		}
	}
	res_bct := c.get_union_type(uniq)
	if free_uniq {
		unsafe {
			uniq.free()
		}
	}
	return res_bct
}

// ============================================================================
// Call & Overload Resolution
// ============================================================================

struct CallCandidateResult {
mut:
	sig_id      mem.SignatureId
	return_type mem.TypeId
	ok          bool
	arg_errors  int
}

@[noinline]
pub fn (mut c Checker) resolve_call(expr mem.NodeId, callee_type mem.TypeId, is_new bool, type_args []mem.TypeId, args []mem.NodeId) (mem.SignatureId, mem.TypeId) {
	return c.resolve_call_ex(expr, callee_type, is_new, type_args, args, mem.nil_type_id)
}

@[noinline]
fn (mut c Checker) resolve_union_callee_call_ex(expr mem.NodeId, callee_type mem.TypeId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, synthetic_arg0 mem.TypeId) (mem.SignatureId, mem.TypeId, bool) {
	members := c.get_union_members(callee_type)
	if members.len > 1 && members.len <= 8 {
		mut s_mrets := [8]mem.TypeId{}
		mut mrets_n := 0
		mut first_sig := mem.nil_signature_id
		mut ok_all := true
		prev_sup_u := c.suppress_errors
		prev_hit_u := c.suppressed_diag_hit
		diag_mark_u := c.file_diagnostics.len
		c.suppress_errors = true
		for mi, m in members {
			c.suppressed_diag_hit = false
			msig, mret := c.resolve_call_ex(expr, m, is_new, type_args, args, synthetic_arg0)
			if c.suppressed_diag_hit || msig == mem.nil_signature_id
				|| mret == c.store.error_type {
				ok_all = false
				break
			}
			if mi == 0 {
				first_sig = msig
			}
			s_mrets[mrets_n] = mret
			mrets_n++
		}
		if c.file_diagnostics.len > diag_mark_u {
			c.file_diagnostics.trim(diag_mark_u)
		}
		c.suppress_errors = prev_sup_u
		c.suppressed_diag_hit = prev_hit_u
		if ok_all && mrets_n == members.len {
			combined_ret := c.get_union_type(ptr_view(unsafe { &s_mrets[0] }, mrets_n))
			c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), first_sig)
			return first_sig, combined_ret, true
		}
		comb_sig, comb_ret, comb_ok := c.try_resolve_combined_union_callee(expr, members,
			is_new, type_args, args, synthetic_arg0)
		if comb_ok {
			return comb_sig, comb_ret, true
		}
	}
	return mem.nil_signature_id, mem.nil_type_id, false
}

@[noinline]
fn (mut c Checker) try_resolve_combined_union_callee(expr mem.NodeId, members []mem.TypeId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, synthetic_arg0 mem.TypeId) (mem.SignatureId, mem.TypeId, bool) {
	if is_new || type_args.len > 0 || synthetic_arg0 != mem.nil_type_id || members.len < 2 {
		return mem.nil_signature_id, mem.nil_type_id, false
	}
	mut flat_params := []mem.TypeId{cap: members.len * 4}
	mut starts := []int{cap: members.len}
	mut lens := []int{cap: members.len}
	mut ret_tys := []mem.TypeId{cap: members.len}
	mut max_min_args := 0
	mut max_len := 0
	mut first_decl := mem.nil_node_id
	mut first_file := mem.FileId(0)
	defer {
		unsafe {
			flat_params.free()
			starts.free()
			lens.free()
			ret_tys.free()
		}
	}
	for mi, m in members {
		sigs := c.get_call_signatures_of_type(m)
		if sigs.len != 1 {
			return mem.nil_signature_id, mem.nil_type_id, false
		}
		sid := sigs[0]
		sd := c.store.get_sig(sid)
		if sd.type_params_len != 0 || sd.this_param_type != mem.nil_type_id {
			return mem.nil_signature_id, mem.nil_type_id, false
		}
		if mi == 0 {
			first_decl = sd.decl_node
			first_file = sd.file_id
		}
		start_i := flat_params.len
		mut opts := []bool{}
		for pi in u32(0) .. sd.params_len {
			sp := c.store.sig_param_at(sd.params_start + pi)
			pt := c.get_sig_param_type_raw(sid, pi)
			if sp.is_rest {
				td := c.store.get(pt)
				if td.kind != .tuple {
					unsafe {
						opts.free()
					}
					return mem.nil_signature_id, mem.nil_type_id, false
				}
				for ti in u32(0) .. td.scalar1 {
					te := c.store.tuple_elem_at(td.scalar0 + ti)
					if te.is_rest {
						unsafe {
							opts.free()
						}
						return mem.nil_signature_id, mem.nil_type_id, false
					}
					flat_params << te.element_type
					opts << te.is_optional
				}
			} else {
				flat_params << pt
				opts << sp.is_optional
			}
		}
		plen := flat_params.len - start_i
		mut m_min := plen
		for m_min > 0 && opts[m_min - 1] {
			m_min--
		}
		unsafe {
			opts.free()
		}
		if m_min > max_min_args {
			max_min_args = m_min
		}
		if plen > max_len {
			max_len = plen
		}
		starts << start_i
		lens << plen
		ret_tys << c.get_sig_ret_type(sid)
	}
	mut comb_params := []SignatureParam{cap: max_len}
	for pi in 0 .. max_len {
		mut pos_tys := []mem.TypeId{cap: members.len}
		for mi in 0 .. members.len {
			if pi < lens[mi] {
				pos_tys << flat_params[starts[mi] + pi]
			}
		}
		comb_pt := if pos_tys.len == 1 {
			pos_tys[0]
		} else {
			c.get_intersection_type(pos_tys)
		}
		unsafe {
			pos_tys.free()
		}
		comb_params << SignatureParam{
			param_type:  comb_pt
			is_optional: pi >= max_min_args
		}
	}
	ps, pl := c.store.sig_params.alloc_slice(comb_params)
	unsafe {
		comb_params.free()
	}
	comb_ret := c.get_union_type(ret_tys)
	comb_sig := c.store.alloc_signature(SignatureData{
		flags:             sig_none
		kind:              .call
		min_arg_count:     u16(max_min_args)
		file_id:           first_file
		decl_node:         first_decl
		params_start:      ps
		params_len:        pl
		resolved_ret_type: comb_ret
	})
	res_sig, res_ret := c.resolve_call_single_sig_ex(expr, comb_sig, is_new, type_args,
		args, empty_view[mem.TypeId]())
	return res_sig, res_ret, true
}

@[noinline]
fn (mut c Checker) report_not_callable_call_ex(expr mem.NodeId, callee_type mem.TypeId, is_new bool, args []mem.NodeId) (mem.SignatureId, mem.TypeId) {
	for arg in args {
		if arg != mem.nil_node_id {
			c.check_expression(arg)
		}
	}
	if c.can_emit_diag() {
		if is_new {
			c.error_at_node(expr, 2351, c.type_to_string(callee_type))
		} else {
			c.error_at_node(expr, 2349, c.type_to_string(callee_type))
		}
	}
	return mem.nil_signature_id, c.store.error_type
}

@[noinline]
fn (mut c Checker) resolve_single_sig_with_call_cache_ex(expr mem.NodeId, sig_id mem.SignatureId, type_args []mem.TypeId, args []mem.NodeId, init_pre []mem.TypeId) (mem.SignatureId, mem.TypeId, bool) {
	mut call_cache, cc_buf := unsafe { c.acquire_call_arg_cache(args, true) }
	prev_cc := c.active_call_cache
	c.active_call_cache = unsafe { &call_cache }
	res_sig, ret_ty, ok := c.try_resolve_signature(expr, sig_id, type_args, args, init_pre,
		true)
	c.active_call_cache = prev_cc
	c.release_call_arg_cache(mut call_cache, cc_buf)
	return res_sig, ret_ty, ok
}

@[noinline]
fn (mut c Checker) resolve_call_overload_failure_ex(expr mem.NodeId, sigs []mem.SignatureId, type_args []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, prev_cc &CallArgCache, mut call_cache CallArgCache, cc_buf &CallArgCacheEntry) (mem.SignatureId, mem.TypeId) {
	err_node := if args.len > 0 && args[0] != mem.nil_node_id { args[0] } else { expr }
	eff_min_cnt, eff_max_cnt := c.count_expanded_args_bounds(args)
	mut last_sig := sigs[sigs.len - 1]
	for s_i := sigs.len - 1; s_i >= 0; s_i-- {
		cand := c.store.get_sig(sigs[s_i])
		cand_rest := (cand.flags & sig_has_rest_parameter) != 0
		if eff_max_cnt >= c.effective_sig_min_arg_count(sigs[s_i], type_args, eff_max_cnt)
			&& (cand_rest || eff_min_cnt <= int(cand.params_len)) {
			last_sig = sigs[s_i]
			break
		}
	}
	last_cand := c.store.get_sig(last_sig)
	last_cand_rest := (last_cand.flags & sig_has_rest_parameter) != 0
	for i, arg in args {
		if arg != mem.nil_node_id && pre_arg_types[i] == mem.nil_type_id
			&& !last_cand_rest && i >= int(last_cand.params_len) {
			c.check_expression(arg)
		}
	}
	prev_count := c.file_diagnostics.len
	_, last_ret, _ := c.try_resolve_signature(expr, last_sig, type_args, args, pre_arg_types,
		true)
	c.active_call_cache = unsafe { prev_cc }
	c.release_call_arg_cache(mut call_cache, cc_buf)
	has_first_err := c.file_diagnostics.len > prev_count
	mut first_err := diag.Diagnostic{}
	if has_first_err {
		mut trim_at := prev_count
		for di in prev_count .. c.file_diagnostics.len {
			dc := c.file_diagnostics[di].code
			if dc in [u32(2345), 2322, 2554, 2555, 2556, 2769, 2344] {
				trim_at = di
				break
			}
		}
		first_err = c.file_diagnostics[trim_at]
		c.file_diagnostics.trim(trim_at)
	}
	if !c.is_part_worker && !c.should_skip_file_diagnostics(c.sf) {
		r := binder.get_error_range_for_node_cached(c.sf, err_node, mut c.err_text_cache)
		mut dpos := r.pos
		mut dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
		if has_first_err && first_err.file_id == c.sf.file_id && first_err.code == 2353 {
			dpos = first_err.start
			dlen = first_err.length
		}
		mut top_diag := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, dpos, dlen,
			2769)
		if has_first_err {
			mut chain_hdr := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, dpos,
				dlen, 2770)
			chain_hdr.message_chain << first_err
			top_diag.message_chain << chain_hdr
		}
		c.file_diagnostics << top_diag
	}
	if args.len > 16 {
		unsafe {
			pre_arg_types.free()
		}
	}
	return last_sig, last_ret
}

@[noinline]
fn (mut c Checker) resolve_call_with_synthetic_arg_ex(expr mem.NodeId, sigs []mem.SignatureId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, synthetic_arg0 mem.TypeId) (mem.SignatureId, mem.TypeId) {
	mut init_pre_buf := [16]mem.TypeId{}
	init_pre := if args.len <= 16 {
		init_pre_buf[0] = synthetic_arg0
		ptr_view(unsafe { &init_pre_buf[0] }, args.len)
	} else {
		mut pa := []mem.TypeId{len: args.len}
		pa[0] = synthetic_arg0
		pa
	}
	res_sig, ret_ty := if sigs.len == 1 {
		c.resolve_call_single_sig_ex(expr, sigs[0], is_new, type_args, args, init_pre)
	} else {
		c.resolve_call_multi_sig_ex(expr, sigs, is_new, type_args, args, init_pre, synthetic_arg0)
	}
	if args.len > 16 {
		unsafe {
			init_pre.free()
		}
	}
	return res_sig, ret_ty
}

@[direct_array_access; inline]
fn (c &Checker) has_ctx_sensitive_or_call_arg(args []mem.NodeId) bool {
	for arg in args {
		if c.is_context_sensitive_for_call_cache(arg) || c.sf.kind(arg) == .call_expression {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) resolve_call_no_cand_overload_failure_slow(expr mem.NodeId, sigs []mem.SignatureId, type_args []mem.TypeId, args []mem.NodeId) (mem.SignatureId, mem.TypeId) {
	mut pre_arg_buf := [16]mem.TypeId{}
	pre_arg_types := if args.len <= 16 {
		ptr_view(unsafe { &pre_arg_buf[0] }, args.len)
	} else {
		[]mem.TypeId{len: args.len}
	}
	mut call_cache, cc_buf := unsafe { c.acquire_call_arg_cache(args, false) }
	prev_cc := c.active_call_cache
	c.active_call_cache = unsafe { &call_cache }
	return c.resolve_call_overload_failure_ex(expr, sigs, type_args, args, pre_arg_types,
		prev_cc, mut call_cache, cc_buf)
}

@[inline]
fn (mut c Checker) resolve_call_single_sig_ex(expr mem.NodeId, sig_id mem.SignatureId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, init_pre []mem.TypeId) (mem.SignatureId, mem.TypeId) {
	if is_new && (c.store.get_sig(sig_id).flags & sig_abstract) != 0
		&& c.sf.kind(binder.skip_parentheses(c.sf, c.sf.tree.expression_of(expr))) != .super_keyword {
		c.error_at_node(expr, 2511)
	}
	res_sig, ret_ty, ok := if args.len > 0 && c.store.get_sig(sig_id).type_params_len > 0
		&& c.has_ctx_sensitive_or_call_arg(args) {
		c.resolve_single_sig_with_call_cache_ex(expr, sig_id, type_args, args, init_pre)
	} else {
		c.try_resolve_signature(expr, sig_id, type_args, args, init_pre, true)
	}
	if ok {
		c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
	}
	return res_sig, ret_ty
}

@[noinline]
fn (mut c Checker) resolve_call_suppressed_diag_rerun_slow(expr mem.NodeId, sig_id mem.SignatureId, is_new bool, is_super bool, type_args []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, mut call_cache CallArgCache, cc_buf &CallArgCacheEntry, prev_cc &CallArgCache, prev_strict_ovl bool) (mem.SignatureId, mem.TypeId) {
	call_cache.can_rollback = false
	for mut e in call_cache.entries {
		if e.suppressed_hit {
			e.node = mem.nil_node_id
		} else if e.diags.cap > 0 {
			e.diags.clear()
		}
	}
	res_sig2, ret_ty2, _ := c.try_resolve_signature(expr, sig_id, type_args, args, pre_arg_types,
		true)
	c.active_call_cache = prev_cc
	c.release_call_arg_cache(mut call_cache, cc_buf)
	c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig2)
	if is_new && !is_super && (c.store.get_sig(sig_id).flags & sig_abstract) != 0 {
		c.error_at_node(expr, 2511)
	}
	c.in_strict_overload_pass = prev_strict_ovl
	return res_sig2, ret_ty2
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_call_multi_precheck_args(sigs []mem.SignatureId, elig_mask u64, args []mem.NodeId, init_pre []mem.TypeId, mut pre_arg_types []mem.TypeId) {
	for i, arg in args {
		if arg == mem.nil_node_id {
			continue
		}
		if i < init_pre.len && init_pre[i] != mem.nil_type_id {
			pre_arg_types[i] = init_pre[i]
			continue
		}
		mut skip_pre := c.is_context_sensitive_for_call_cache(arg)
			|| c.sf.kind(arg) in [.object_literal_expression, .array_literal_expression]
		if !skip_pre && c.sf.kind(arg) == .call_expression {
			for s_idx, sid in sigs {
				if s_idx < 64 && (elig_mask & (u64(1) << u32(s_idx))) == 0 {
					continue
				}
				sd := c.store.get_sig(sid)
				has_r := (sd.flags & sig_has_rest_parameter) != 0
				if i < int(sd.params_len) || has_r {
					pi := if i < int(sd.params_len) { i } else { int(sd.params_len) - 1 }
					if pi >= 0
						&& c.is_callable_param_type(c.get_sig_param_type_raw(sid, u32(pi))) {
						skip_pre = true
						break
					}
				}
			}
		}
		if !skip_pre {
			pre_arg_types[i] = c.check_expression(arg)
		}
	}
}

@[direct_array_access; inline]
fn ovl_seen_insert_ptr(table &u32, mask u32, sig_id mem.SignatureId) bool {
	key := u32(sig_id) + 1
	h := (key ^ (key >> 16)) * u32(0x45d9_f3b)
	mut idx := (h ^ (h >> 16)) & mask
	for _ in 0 .. int(mask) + 1 {
		cur := unsafe { table[int(idx)] }
		if cur == 0 {
			unsafe {
				mut t := &u32(table)
				t[int(idx)] = key
			}
			return true
		}
		if cur == key {
			return false
		}
		idx = (idx + 1) & mask
	}
	return false
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_call_multi_sig_large_slow(expr mem.NodeId, sigs []mem.SignatureId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, init_pre []mem.TypeId, synthetic_arg0 mem.TypeId) (mem.SignatureId, mem.TypeId) {
	mut has_const_tp := false
	mut cand_count := 0
	mut unique_cand_count := 0
	mut only_sig := mem.nil_signature_id
	mut elig_mask := u64(0)
	mut elig_hi_buf := [4]u64{}
	mut elig_hi_heap := []u64{}
	mut elig_hi_ptr := unsafe { &elig_hi_buf[0] }
	if sigs.len > 320 {
		elig_hi_heap = []u64{len: (sigs.len - 64 + 63) >> 6}
		elig_hi_ptr = unsafe { &elig_hi_heap[0] }
	}
	eff_arg_min, eff_arg_max := c.count_expanded_args_bounds(args)
	for s_idx, sid in sigs {
		sd := c.store.get_sig(sid)
		has_rest_sd := (sd.flags & sig_has_rest_parameter) != 0
		if eff_arg_max >= c.effective_sig_min_arg_count(sid, type_args, eff_arg_max)
			&& (has_rest_sd || eff_arg_min <= int(sd.params_len)) {
			if cand_count == 0 {
				only_sig = sid
				unique_cand_count = 1
			} else if only_sig != sid {
				unique_cand_count = 2
			}
			cand_count++
			if s_idx < 64 {
				elig_mask |= u64(1) << u32(s_idx)
			} else {
				hi_i := s_idx - 64
				unsafe {
					elig_hi_ptr[hi_i >> 6] |= u64(1) << u32(hi_i & 63)
				}
			}
			if !has_const_tp {
				for ti in 0 .. sd.type_params_len {
					tp := c.store.type_list_at(sd.type_params_start + ti)
					if (c.store.get(tp).extra_u8 & 2) != 0 {
						has_const_tp = true
						break
					}
				}
			}
		}
	}
	if unique_cand_count == 1 && only_sig != mem.nil_signature_id {
		if elig_hi_heap.cap > 0 {
			unsafe {
				elig_hi_heap.free()
			}
		}
		return c.resolve_call_single_sig_ex(expr, only_sig, is_new, type_args, args, init_pre)
	}
	if cand_count == 0 {
		if elig_hi_heap.cap > 0 {
			unsafe {
				elig_hi_heap.free()
			}
		}
		return c.resolve_call_no_cand_overload_failure_slow(expr, sigs, type_args, args)
	}
	is_super := is_new
		&& c.sf.kind(binder.skip_parentheses(c.sf, c.sf.tree.expression_of(expr))) == .super_keyword
	mut pre_arg_buf := [16]mem.TypeId{}
	mut pre_arg_types := if args.len <= 16 {
		ptr_view(unsafe { &pre_arg_buf[0] }, args.len)
	} else {
		[]mem.TypeId{len: args.len}
	}
	if synthetic_arg0 != mem.nil_type_id && args.len > 0 {
		pre_arg_types[0] = synthetic_arg0
	}
	if !has_const_tp {
		c.resolve_call_multi_precheck_args(sigs, elig_mask, args, init_pre, mut pre_arg_types)
	}
	mut call_cache, cc_buf := unsafe { c.acquire_call_arg_cache(args, cand_count > 1) }
	prev_cc := c.active_call_cache
	c.active_call_cache = unsafe { &call_cache }
	prev_sup := c.suppress_errors
	prev_sup_hit := c.suppressed_diag_hit
	prev_strict_ovl := c.in_strict_overload_pass
	c.suppress_errors = true
	c.in_strict_overload_pass = false
	mut has_any_arg := false
	for pt in pre_arg_types {
		if pt != mem.nil_type_id && (c.store.flags(pt) & tf_any) != 0 {
			has_any_arg = true
			break
		}
	}
	mut seen_stack := [64]u32{}
	mut seen_heap := []u32{}
	mut seen_len := 64
	mut seen_mask := u32(63)
	mut seen_ptr := unsafe { &seen_stack[0] }
	if cand_count > 48 {
		mut cap := 128
		target := cand_count * 2
		for cap < target {
			cap <<= 1
		}
		seen_heap = []u32{len: cap}
		seen_len = cap
		seen_mask = u32(cap - 1)
		seen_ptr = unsafe { &seen_heap[0] }
	}
	n_ovl_passes := if has_any_arg { 2 } else { 1 }
	for pass_idx in 0 .. n_ovl_passes {
		c.in_strict_overload_pass = has_any_arg && pass_idx == 0
		if pass_idx > 0 {
			unsafe {
				vmemset(seen_ptr, 0, seen_len * int(sizeof(u32)))
			}
		}
		for s_idx, sig_id in sigs {
			if s_idx < 64 {
				if (elig_mask & (u64(1) << u32(s_idx))) == 0 {
					continue
				}
			} else {
				hi_i := s_idx - 64
				if (unsafe { elig_hi_ptr[hi_i >> 6] } & (u64(1) << u32(hi_i & 63))) == 0 {
					continue
				}
			}
			if !ovl_seen_insert_ptr(seen_ptr, seen_mask, sig_id) {
				continue
			}
			diag_mark := c.file_diagnostics.len
			c.suppressed_diag_hit = false
			res_sig, ret_ty, ok := c.try_resolve_signature(expr, sig_id, type_args, args,
				pre_arg_types, false)
			if ok {
				if seen_heap.cap > 0 {
					unsafe {
						seen_heap.free()
					}
				}
				if elig_hi_heap.cap > 0 {
					unsafe {
						elig_hi_heap.free()
					}
				}
				c.in_strict_overload_pass = prev_strict_ovl
				had_sup := c.suppressed_diag_hit
				c.suppress_errors = prev_sup
				c.suppressed_diag_hit = prev_sup_hit || had_sup
				if had_sup && !prev_sup {
					r_sig2, r_ty2 := c.resolve_call_suppressed_diag_rerun_slow(expr,
						sig_id, is_new, is_super, type_args, args, pre_arg_types,
						mut call_cache, cc_buf, prev_cc, prev_strict_ovl)
					if args.len > 16 {
						unsafe {
							pre_arg_types.free()
						}
					}
					return r_sig2, r_ty2
				}
				c.active_call_cache = prev_cc
				c.release_call_arg_cache(mut call_cache, cc_buf)
				c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
				if is_new && !is_super && (c.store.get_sig(sig_id).flags & sig_abstract) != 0 {
					c.error_at_node(expr, 2511)
				}
				c.in_strict_overload_pass = prev_strict_ovl
				if args.len > 16 {
					unsafe {
						pre_arg_types.free()
					}
				}
				return res_sig, ret_ty
			}
			if c.file_diagnostics.len > diag_mark {
				c.file_diagnostics.trim(diag_mark)
				call_cache.trim_gen++
			}
		}
	}
	if seen_heap.cap > 0 {
		unsafe {
			seen_heap.free()
		}
	}
	if elig_hi_heap.cap > 0 {
		unsafe {
			elig_hi_heap.free()
		}
	}
	c.in_strict_overload_pass = prev_strict_ovl
	c.suppress_errors = prev_sup
	c.suppressed_diag_hit = prev_sup_hit
	call_cache.can_rollback = false
	unsafe {
		for mut e in call_cache.entries {
			if e.fn_param_types.cap > 0 {
				e.fn_param_types.free()
			}
			if e.diags.cap > 0 {
				e.diags.free()
			}
		}
		if call_cache.entries.len > 0 && !isnil(cc_buf) && call_cache.entries.data == cc_buf {
			vmemset(cc_buf, 0, call_cache.entries.len * int(sizeof(CallArgCacheEntry)))
		}
	}
	call_cache.entries.clear()
	return c.resolve_call_overload_failure_ex(expr, sigs, type_args, args, pre_arg_types,
		prev_cc, mut call_cache, cc_buf)
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_call_multi_sig_ex(expr mem.NodeId, sigs []mem.SignatureId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, init_pre []mem.TypeId, synthetic_arg0 mem.TypeId) (mem.SignatureId, mem.TypeId) {
	if _unlikely_(sigs.len > 8) {
		return c.resolve_call_multi_sig_large_slow(expr, sigs, is_new, type_args, args,
			init_pre, synthetic_arg0)
	}
	// Pre-check non-context-sensitive arguments ONCE across all overload candidates
	// so nested overloaded calls (e.g. Effect `pipe`/`dual`) remain O(N) instead of O(M^D).
	mut has_const_tp := false
	mut cand_count := 0
	mut only_sig := mem.nil_signature_id
	mut elig_mask := u64(0)
	eff_arg_min, eff_arg_max := c.count_expanded_args_bounds(args)
	for s_idx, sid in sigs {
		mut dup_cand := false
		for pi in 0 .. s_idx {
			if sigs[pi] == sid {
				dup_cand = true
				break
			}
		}
		if dup_cand {
			continue
		}
		sd := c.store.get_sig(sid)
		has_rest_sd := (sd.flags & sig_has_rest_parameter) != 0
		if eff_arg_max >= c.effective_sig_min_arg_count(sid, type_args, eff_arg_max)
			&& (has_rest_sd || eff_arg_min <= int(sd.params_len)) {
			cand_count++
			only_sig = sid
			elig_mask |= u64(1) << u32(s_idx)
			if !has_const_tp {
				for ti in 0 .. sd.type_params_len {
					tp := c.store.type_list_at(sd.type_params_start + ti)
					if (c.store.get(tp).extra_u8 & 2) != 0 {
						has_const_tp = true
						break
					}
				}
			}
		}
	}
	if cand_count == 1 && only_sig != mem.nil_signature_id {
		return c.resolve_call_single_sig_ex(expr, only_sig, is_new, type_args, args, init_pre)
	}
	if cand_count == 0 {
		return c.resolve_call_no_cand_overload_failure_slow(expr, sigs, type_args, args)
	}
	is_super := is_new
		&& c.sf.kind(binder.skip_parentheses(c.sf, c.sf.tree.expression_of(expr))) == .super_keyword
	mut pre_arg_buf := [16]mem.TypeId{}
	mut pre_arg_types := if args.len <= 16 {
		ptr_view(unsafe { &pre_arg_buf[0] }, args.len)
	} else {
		[]mem.TypeId{len: args.len}
	}
	if synthetic_arg0 != mem.nil_type_id && args.len > 0 {
		pre_arg_types[0] = synthetic_arg0
	}
	if !has_const_tp {
		c.resolve_call_multi_precheck_args(sigs, elig_mask, args, init_pre, mut pre_arg_types)
	}

	mut call_cache, cc_buf := unsafe { c.acquire_call_arg_cache(args, cand_count > 1) }
	prev_cc := c.active_call_cache
	c.active_call_cache = unsafe { &call_cache }
	prev_sup := c.suppress_errors
	prev_sup_hit := c.suppressed_diag_hit
	prev_strict_ovl := c.in_strict_overload_pass
	c.suppress_errors = true
	c.in_strict_overload_pass = false
	mut has_any_arg := false
	if cand_count > 1 {
		for pt in pre_arg_types {
			if pt != mem.nil_type_id && (c.store.flags(pt) & tf_any) != 0 {
				has_any_arg = true
				break
			}
		}
	}
	n_ovl_passes := if has_any_arg { 2 } else { 1 }
	// Overload resolution: run strict-subtype tie-break first when any-typed args are present, then assignable pass.
	for pass_idx in 0 .. n_ovl_passes {
		c.in_strict_overload_pass = has_any_arg && pass_idx == 0
		for s_idx, sig_id in sigs {
			if (elig_mask & (u64(1) << u32(s_idx))) == 0 {
				continue
			}
			diag_mark := c.file_diagnostics.len
			c.suppressed_diag_hit = false
			res_sig, ret_ty, ok := c.try_resolve_signature(expr, sig_id, type_args, args,
				pre_arg_types, false)
			if ok {
				c.in_strict_overload_pass = prev_strict_ovl
				had_sup := c.suppressed_diag_hit
				c.suppress_errors = prev_sup
				c.suppressed_diag_hit = prev_sup_hit || had_sup
				if had_sup && !prev_sup {
					r_sig2, r_ty2 := c.resolve_call_suppressed_diag_rerun_slow(expr,
						sig_id, is_new, is_super, type_args, args, pre_arg_types,
						mut call_cache, cc_buf, prev_cc, prev_strict_ovl)
					if args.len > 16 {
						unsafe {
							pre_arg_types.free()
						}
					}
					return r_sig2, r_ty2
				}
				c.active_call_cache = prev_cc
				c.release_call_arg_cache(mut call_cache, cc_buf)
				c.resolved_call_sigs.set(node_key(c.sf.file_id, expr), res_sig)
				if is_new && !is_super && (c.store.get_sig(sig_id).flags & sig_abstract) != 0 {
					c.error_at_node(expr, 2511)
				}
				c.in_strict_overload_pass = prev_strict_ovl
				if args.len > 16 {
					unsafe {
						pre_arg_types.free()
					}
				}
				return res_sig, ret_ty
			}
			if c.file_diagnostics.len > diag_mark {
				c.file_diagnostics.trim(diag_mark)
				call_cache.trim_gen++
			}
		}
	}
	c.in_strict_overload_pass = prev_strict_ovl
	c.suppress_errors = prev_sup
	c.suppressed_diag_hit = prev_sup_hit
	call_cache.can_rollback = false
	unsafe {
		for mut e in call_cache.entries {
			if e.fn_param_types.cap > 0 {
				e.fn_param_types.free()
			}
			if e.diags.cap > 0 {
				e.diags.free()
			}
		}
		if call_cache.entries.len > 0 && !isnil(cc_buf) && call_cache.entries.data == cc_buf {
			vmemset(cc_buf, 0, call_cache.entries.len * int(sizeof(CallArgCacheEntry)))
		}
	}
	call_cache.entries.clear()

	return c.resolve_call_overload_failure_ex(expr, sigs, type_args, args, pre_arg_types,
		prev_cc, mut call_cache, cc_buf)
}

@[noinline]
fn (mut c Checker) resolve_call_any_or_never_slow(args []mem.NodeId, ret mem.TypeId) (mem.SignatureId, mem.TypeId) {
	for arg in args {
		if arg != mem.nil_node_id {
			c.check_expression(arg)
		}
	}
	return mem.nil_signature_id, ret
}

@[noinline]
pub fn (mut c Checker) resolve_call_ex(expr mem.NodeId, callee_type mem.TypeId, is_new bool, type_args []mem.TypeId, args []mem.NodeId, synthetic_arg0 mem.TypeId) (mem.SignatureId, mem.TypeId) {
	if callee_type == mem.nil_type_id || (c.store.flags(callee_type) & tf_any) != 0 {
		return c.resolve_call_any_or_never_slow(args, c.store.any_type)
	}
	if (c.store.flags(callee_type) & tf_never) != 0 {
		return c.resolve_call_any_or_never_slow(args, c.store.never_type)
	}

	if !is_new && (c.store.flags(callee_type) & tf_union) != 0 {
		u_sig, u_ret, u_ok := c.resolve_union_callee_call_ex(expr, callee_type, is_new,
			type_args, args, synthetic_arg0)
		if u_ok {
			return u_sig, u_ret
		}
	}

	mut sigs := if is_new {
		c.get_construct_signatures_of_type(callee_type)
	} else {
		c.get_call_signatures_of_type(callee_type)
	}

	if sigs.len == 0 {
		eff_callee := c.resolve_deferred_callee_type_for_call(callee_type, 0)
		if eff_callee != callee_type && eff_callee != mem.nil_type_id {
			if !is_new && (c.store.flags(eff_callee) & tf_union) != 0 {
				u_sig2, u_ret2, u_ok2 := c.resolve_union_callee_call_ex(expr, eff_callee,
					is_new, type_args, args, synthetic_arg0)
				if u_ok2 {
					return u_sig2, u_ret2
				}
			}
			sigs = if is_new {
				c.get_construct_signatures_of_type(eff_callee)
			} else {
				c.get_call_signatures_of_type(eff_callee)
			}
		}
		if sigs.len == 0 {
			return c.report_not_callable_call_ex(expr, callee_type, is_new, args)
		}
	}

	if _unlikely_(synthetic_arg0 != mem.nil_type_id && args.len > 0) {
		return c.resolve_call_with_synthetic_arg_ex(expr, sigs, is_new, type_args, args,
			synthetic_arg0)
	}

	init_pre := empty_view[mem.TypeId]()
	if sigs.len == 1 {
		return c.resolve_call_single_sig_ex(expr, sigs[0], is_new, type_args, args, init_pre)
	}
	return c.resolve_call_multi_sig_ex(expr, sigs, is_new, type_args, args, init_pre,
		mem.nil_type_id)
}

@[noinline]
fn (mut c Checker) build_sig_default_mapper_slow(sig &SignatureData, explicit_type_args []mem.TypeId) MapperId {
	tps := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
	n_tps := tps.len
	mut s_tps := [8]mem.TypeId{}
	mut s_vals := [8]mem.TypeId{}
	mut h_tps := if n_tps > 8 { []mem.TypeId{cap: n_tps} } else { empty_view[mem.TypeId]() }
	mut h_vals := if n_tps > 8 { []mem.TypeId{cap: n_tps} } else { empty_view[mem.TypeId]() }
	mut n_sub := 0
	for ti, tp in tps {
		mut val := if ti < explicit_type_args.len {
			explicit_type_args[ti]
		} else {
			c.store.get(tp).type1
		}
		if val == mem.nil_type_id {
			val = c.get_constraint_of_type_parameter(tp)
		}
		if val != mem.nil_type_id && val != tp {
			if n_tps <= 8 {
				s_tps[n_sub] = tp
				s_vals[n_sub] = val
				n_sub++
			} else {
				h_tps << tp
				h_vals << val
			}
		}
	}
	mut mapper := nil_mapper_id
	if n_tps <= 8 && n_sub > 0 {
		mapper = c.store.create_type_mapper(ptr_view(unsafe { &s_tps[0] }, n_sub),
			ptr_view(unsafe { &s_vals[0] }, n_sub))
	} else if h_tps.len > 0 {
		mapper = c.store.create_type_mapper(h_tps, h_vals)
	}
	if n_tps > 8 {
		unsafe {
			h_tps.free()
			h_vals.free()
		}
	}
	return mapper
}

fn (mut c Checker) effective_sig_min_arg_count(sig_id mem.SignatureId, explicit_type_args []mem.TypeId, arg_count int) int {
	raw_min := int(c.get_sig_min_arg_count(sig_id))
	if arg_count >= raw_min || raw_min <= 0 {
		return raw_min
	}
	sig := c.store.get_sig(sig_id)
	if sig.params_len == 0 {
		return raw_min
	}
	mut mapper := nil_mapper_id
	mut mapper_init := sig.type_params_len == 0
	mut eff_min := raw_min
	for eff_min > arg_count {
		raw_pt := c.get_sig_param_type_raw(sig_id, u32(eff_min - 1))
		raw_f := c.store.flags(raw_pt)
		raw_k := c.store.kind(raw_pt)
		if (raw_f & (tf_void | tf_type_variable | tf_conditional | tf_indexed_access | tf_substitution)) == 0
			&& raw_k !in [.type_reference, .union, .intersection, .mapped] {
			break
		}
		if !mapper_init && (c.store.get_tp_var_bits(raw_pt) & 3) != 1 {
			mapper_init = true
			mapper = c.build_sig_default_mapper_slow(sig, explicit_type_args)
		}
		mut eff_pt := if mapper != nil_mapper_id && (c.store.get_tp_var_bits(raw_pt) & 3) != 1 {
			c.instantiate_type(raw_pt, mapper)
		} else {
			raw_pt
		}
		if c.store.kind(eff_pt) == .type_reference {
			d_ref := c.store.get(eff_pt)
			if d_ref.type0 != mem.nil_type_id
				&& (c.store.get(d_ref.type0).object_flags & of_alias_target) != 0 {
				exp := c.expand_deferred_alias_type_ref(eff_pt)
				if exp != mem.nil_type_id {
					eff_pt = exp
				}
			}
		}
		if c.store.kind(eff_pt) == .mapped {
			ev := c.evaluate_mapped_type(eff_pt)
			if ev != mem.nil_type_id {
				eff_pt = ev
			}
		} else if (c.store.flags(eff_pt) & (tf_type_parameter | tf_conditional | tf_indexed_access)) != 0 {
			bc := c.get_base_constraint_of_type(eff_pt)
			if bc != mem.nil_type_id {
				eff_pt = bc
			}
		}
		if c.type_contains_void(eff_pt) {
			eff_min--
		} else {
			break
		}
	}
	return eff_min
}

@[noinline]
fn (mut c Checker) raw_sig_ret_names_no_ctx_tp(mut ctx InferenceContext, raw_sig_ret mem.TypeId) bool {
	if raw_sig_ret == mem.nil_type_id || ctx.inferences.len == 0 {
		return true
	}
	d := c.store.get(raw_sig_ret)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	if d.kind == .type_parameter {
		return ctx.find_param_index(raw_sig_ret) < 0
	}
	if (c.store.known_tp_var_mask_from_data(raw_sig_ret, d) & 4) != 0 {
		return true
	}
	prev_cycle := ctx.tp_seen_cycle
	ctx.tp_seen_cycle = false
	has_tp := c.ctx_has_type_param_nonprim(mut ctx, raw_sig_ret, d)
	saw_cycle := ctx.tp_seen_cycle
	ctx.tp_seen_cycle = prev_cycle
	return !has_tp && !saw_cycle
}

fn (mut c Checker) infer_ret_ctx_with_defaults(mut ret_ctx InferenceContext, ctx_ret mem.TypeId, raw_sig_ret mem.TypeId, type_params []mem.TypeId) {
	if c.raw_sig_ret_names_no_ctx_tp(mut ret_ctx, raw_sig_ret) {
		return
	}
	ret_ctx.skip_identical = false
	c.infer_types(mut ret_ctx, ctx_ret, raw_sig_ret, false, 0)
	mut has_inferred := false
	mut has_missing_default := false
	mut has_missing_no_default := false
	mut missing_no_def_mask := u8(0)
	for idx in 0 .. ret_ctx.inferences.len {
		info := ret_ctx.inferences[idx]
		if info.candidates.len > 0 || info.contra_candidates.len > 0
			|| info.fallback_candidates.len > 0 {
			has_inferred = true
		} else if info.default_type != mem.nil_type_id {
			has_missing_default = true
		} else {
			has_missing_no_default = true
			if idx < 8 {
				missing_no_def_mask |= u8(1) << u8(idx)
			}
		}
	}
	if has_inferred && has_missing_default && has_missing_no_default && type_params.len <= 8 {
		mut p_tps := [8]mem.TypeId{}
		mut p_vals := [8]mem.TypeId{}
		mut p_n := 0
		for idx in 0 .. type_params.len {
			info := ret_ctx.inferences[idx]
			if info.candidates.len > 0 || info.contra_candidates.len > 0
				|| info.fallback_candidates.len > 0 {
				p_tps[p_n] = type_params[idx]
				p_vals[p_n] = c.get_inferred_type_at(mut ret_ctx, idx)
				p_n++
			}
		}
		if p_n > 0 {
			inf_m := c.store.create_type_mapper(ptr_view(unsafe { &p_tps[0] }, p_n),
				ptr_view(unsafe { &p_vals[0] }, p_n))
			base_n := p_n
			mut def_idxs := [8]int{}
			mut def_vals := [8]mem.TypeId{}
			mut def_cnt := 0
			for idx in 0 .. type_params.len {
				info := ret_ctx.inferences[idx]
				if info.candidates.len == 0 && info.contra_candidates.len == 0
					&& info.fallback_candidates.len == 0 && info.default_type != mem.nil_type_id {
					inst_def := c.instantiate_type(info.default_type, inf_m)
					if !c.ctx_has_type_param(mut ret_ctx, inst_def) {
						p_tps[p_n] = type_params[idx]
						p_vals[p_n] = inst_def
						p_n++
						if c.store.kind(inst_def) == .tuple && c.store.get(inst_def).scalar1 == 0 {
							def_idxs[def_cnt] = idx
							def_vals[def_cnt] = inst_def
							def_cnt++
						}
					}
				}
			}
			if p_n > base_n {
				p_m := c.store.create_type_mapper(ptr_view(unsafe { &p_tps[0] }, p_n),
					ptr_view(unsafe { &p_vals[0] }, p_n))
				inst_ret := c.instantiate_type(raw_sig_ret, p_m)
				if inst_ret != mem.nil_type_id && inst_ret != raw_sig_ret {
					ret_ctx.visited_pos_few = 0
					ret_ctx.visited_neg_few = 0
					ret_ctx.visited_pos_small_len = 0
					ret_ctx.visited_neg_small_len = 0
					if ret_ctx.visited_pos.count() > 0 {
						ret_ctx.visited_pos.clear()
					}
					if ret_ctx.visited_neg.count() > 0 {
						ret_ctx.visited_neg.clear()
					}
					c.infer_types(mut ret_ctx, ctx_ret, inst_ret, false, 0)
					mut unlocked_new := false
					for idx in 0 .. type_params.len {
						if (missing_no_def_mask & (u8(1) << u8(idx))) != 0 {
							info := ret_ctx.inferences[idx]
							if info.candidates.len > 0 || info.contra_candidates.len > 0
								|| info.fallback_candidates.len > 0 {
								unlocked_new = true
								break
							}
						}
					}
					if unlocked_new {
						ret_ctx.has_any_candidate = true
						mut ra := ret_ctx.ensure_arena_ptr()
						for di in 0 .. def_cnt {
							inf_arena_push_type_id(mut ret_ctx.inferences[def_idxs[di]].fallback_candidates,
								mut ra, def_vals[di])
						}
					}
				}
			}
		}
	}
	ret_ctx.skip_identical = true
}

struct SigResolveBuffers {
mut:
	pass1_args        []mem.TypeId
	pass2_args        []mem.TypeId
	pass2_ptys        []mem.TypeId
	pass2_sup_hit     []bool
	deferred_generic  []bool
	had_ctx_sensitive bool
}

@[noinline]
fn (mut rs SigResolveBuffers) free_heap(args_len int) {
	if args_len <= 16 {
		return
	}
	unsafe {
		if rs.pass1_args.len > 0 {
			rs.pass1_args.free()
		}
		if rs.deferred_generic.len > 0 {
			rs.deferred_generic.free()
		}
		if rs.pass2_args.len > 0 {
			rs.pass2_args.free()
		}
		if rs.pass2_ptys.len > 0 {
			rs.pass2_ptys.free()
		}
		if rs.pass2_sup_hit.len > 0 {
			rs.pass2_sup_hit.free()
		}
	}
}

@[noinline]
fn (mut c Checker) report_sig_too_few_args_error(call_expr mem.NodeId, sig_id mem.SignatureId, sig_min int, effective_arg_count int) (mem.SignatureId, mem.TypeId, bool) {
	sig := c.store.get_sig(sig_id)
	has_rest := (sig.flags & sig_has_rest_parameter) != 0
	sig_max := int(sig.params_len)
	exp_str := if !has_rest && sig_max > sig_min {
		'${sig_min}-${sig_max}'
	} else {
		sig_min.str()
	}
	mut err_node := call_expr
	if c.sf.kind(call_expr) == .call_expression {
		callee := c.sf.tree.expression_of(call_expr)
		if callee != mem.nil_node_id {
			err_node = if c.sf.kind(callee) == .property_access_expression {
				name_n := c.sf.tree.name_of(callee)
				if name_n != mem.nil_node_id { name_n } else { callee }
			} else {
				callee
			}
		}
	}
	c.error_at_node(err_node, 2554, exp_str, effective_arg_count.str())
	return sig_id, c.get_sig_ret_type(sig_id), false
}

@[noinline]
fn (mut c Checker) report_sig_too_many_args_error(call_expr mem.NodeId, sig_id mem.SignatureId, explicit_type_args []mem.TypeId, params_len int, args []mem.NodeId, effective_arg_count int) (mem.SignatureId, mem.TypeId, bool) {
	mut has_spread := false
	for arg in args {
		if c.sf.kind(arg) == .spread_element {
			has_spread = true
			break
		}
	}
	err_node := if params_len < args.len && !has_spread {
		args[params_len]
	} else {
		call_expr
	}
	sig_min := c.effective_sig_min_arg_count(sig_id, explicit_type_args, effective_arg_count)
	exp_str := if sig_min >= 0 && sig_min < params_len {
		'${sig_min}-${params_len}'
	} else {
		params_len.str()
	}
	c.error_at_node(err_node, 2554, exp_str, effective_arg_count.str())
	return sig_id, c.get_sig_ret_type(sig_id), false
}

@[noinline]
fn (mut c Checker) report_sig_type_arg_count_error(call_expr mem.NodeId, sig_id mem.SignatureId, min_type_args int, max_type_args int, got int) (mem.SignatureId, mem.TypeId, bool) {
	exp_str := if min_type_args == max_type_args {
		max_type_args.str()
	} else {
		'${min_type_args}-${max_type_args}'
	}
	c.error_at_node(call_expr, 2558, exp_str, got.str())
	return sig_id, c.get_sig_ret_type(sig_id), false
}

@[noinline]
fn (mut c Checker) report_sig_diag_2_types(node mem.NodeId, code u32, t1 mem.TypeId, t2 mem.TypeId) {
	if c.can_emit_diag() {
		c.error_at_node(node, code, c.type_to_string(t1), c.type_to_string(t2))
	}
}

@[noinline]
fn (mut c Checker) compute_sig_ret_ctx_mapper_ptr(mut ctx InferenceContext, type_params []mem.TypeId, ctx_ret mem.TypeId, raw_sig_ret mem.TypeId) (&InferenceContext, bool, bool, MapperId) {
	if c.raw_sig_ret_names_no_ctx_tp(mut ctx, raw_sig_ret) {
		return unsafe { &ctx }, false, false, nil_mapper_id
	}
	mut ret_ctx, ret_pooled := c.acquire_inference_context_ptr(type_params)
	c.infer_ret_ctx_with_defaults(mut ret_ctx, ctx_ret, raw_sig_ret, type_params)
	mut ret_mapper := nil_mapper_id
	mut has_fb := false
	if type_params.len <= 8 {
		mut s_rtps := [8]mem.TypeId{}
		mut s_rargs := [8]mem.TypeId{}
		mut r_n := 0
		mut s_ret_inf := [8]mem.TypeId{}
		mut ret_inf := ptr_view(unsafe { &s_ret_inf[0] }, type_params.len)
		c.fill_inferred_types_into(mut ret_ctx, mut ret_inf)
		for idx in 0 .. ret_ctx.inferences.len {
			if ret_ctx.inferences[idx].candidates.len > 0
				|| ret_ctx.inferences[idx].contra_candidates.len > 0 {
				s_rtps[r_n] = type_params[idx]
				s_rargs[r_n] = ret_inf[idx]
				r_n++
				for cc in ret_ctx.inferences[idx].candidates {
					if c.return_context_preserves_literals(cc) {
						ctx.inferences[idx].keep_literals = true
						break
					}
				}
			} else if ret_ctx.inferences[idx].fallback_candidates.len > 0 {
				has_fb = true
			}
		}
		if r_n == 0 && !has_fb {
			c.release_inference_context_ptr(mut ret_ctx, ret_pooled)
			return unsafe { &ctx }, false, false, nil_mapper_id
		}
		if r_n > 0 {
			ret_mapper = c.store.create_type_mapper(ptr_view(unsafe { &s_rtps[0] }, r_n),
				ptr_view(unsafe { &s_rargs[0] }, r_n))
		}
	} else {
		mut r_tps := []mem.TypeId{}
		mut r_args := []mem.TypeId{}
		ret_inferred := c.get_inferred_types(mut ret_ctx)
		for idx in 0 .. ret_ctx.inferences.len {
			if ret_ctx.inferences[idx].candidates.len > 0
				|| ret_ctx.inferences[idx].contra_candidates.len > 0 {
				r_tps << type_params[idx]
				r_args << ret_inferred[idx]
				for cc in ret_ctx.inferences[idx].candidates {
					if c.return_context_preserves_literals(cc) {
						ctx.inferences[idx].keep_literals = true
						break
					}
				}
			} else if ret_ctx.inferences[idx].fallback_candidates.len > 0 {
				has_fb = true
			}
		}
		if r_tps.len == 0 && !has_fb {
			unsafe {
				ret_inferred.free()
				r_tps.free()
				r_args.free()
			}
			c.release_inference_context_ptr(mut ret_ctx, ret_pooled)
			return unsafe { &ctx }, false, false, nil_mapper_id
		}
		if r_tps.len > 0 {
			ret_mapper = c.store.create_type_mapper(r_tps, r_args)
		}
		unsafe {
			ret_inferred.free()
			r_tps.free()
			r_args.free()
		}
	}
	return ret_ctx, ret_pooled, true, ret_mapper
}

@[noinline]
fn (mut c Checker) get_sig_ret_ctx_mapper_p1_ctx(mut ctx InferenceContext, p_ty mem.TypeId, arg mem.NodeId, ret_mapper MapperId, type_params []mem.TypeId) mem.TypeId {
	mut ctx_p1 := mem.nil_type_id
	arg_k := c.sf.kind(binder.skip_parentheses(c.sf, arg))
	if arg_k in [.call_expression, .object_literal_expression, .array_literal_expression,
		.string_literal, .no_substitution_template_literal, .numeric_literal, .true_keyword,
		.false_keyword] {
		mut cand_p1 := c.instantiate_type(p_ty, ret_mapper)
		if c.ctx_has_type_param(mut ctx, cand_p1) {
			if type_params.len <= 8 {
				mut s_dtps := [8]mem.TypeId{}
				mut s_dvals := [8]mem.TypeId{}
				mut d_n := 0
				for tp in type_params {
					def_ty := c.store.get(tp).type1
					if def_ty != mem.nil_type_id && !c.ctx_has_type_param(mut ctx, def_ty) {
						s_dtps[d_n] = tp
						s_dvals[d_n] = def_ty
						d_n++
					}
				}
				if d_n > 0 {
					def_m := c.store.create_type_mapper(ptr_view(unsafe { &s_dtps[0] }, d_n),
						ptr_view(unsafe { &s_dvals[0] }, d_n))
					cand_p1 = c.instantiate_type(cand_p1, def_m)
				}
			} else {
				mut def_tps := []mem.TypeId{cap: type_params.len}
				mut def_vals := []mem.TypeId{cap: type_params.len}
				for tp in type_params {
					def_ty := c.store.get(tp).type1
					if def_ty != mem.nil_type_id && !c.ctx_has_type_param(mut ctx, def_ty) {
						def_tps << tp
						def_vals << def_ty
					}
				}
				if def_tps.len > 0 {
					def_m := c.store.create_type_mapper(def_tps, def_vals)
					cand_p1 = c.instantiate_type(cand_p1, def_m)
				}
				unsafe {
					def_tps.free()
					def_vals.free()
				}
			}
		}
		if !c.ctx_has_type_param(mut ctx, cand_p1) {
			cf := c.store.flags(cand_p1)
			if !(c.param_prefers_literal_inference(p_ty, type_params)
				&& arg_k in [.string_literal, .no_substitution_template_literal, .numeric_literal,
					.true_keyword, .false_keyword]
				&& ((cf & tf_never) != 0
					|| ((cf & (tf_string | tf_number | tf_boolean | tf_big_int)) != 0
						&& (cf & tf_literal) == 0))) {
				ctx_p1 = cand_p1
			}
		}
	}
	return ctx_p1
}

@[noinline]
fn (mut c Checker) run_sig_pass1(call_expr mem.NodeId, sig_id mem.SignatureId, sig_params_len u32, type_params []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, has_rest bool, report_errors bool, ret_mapper MapperId, mut ctx InferenceContext, mut rs SigResolveBuffers) bool {
	for i, arg in args {
		p_ty := c.get_param_type_for_sig_id_arg(sig_id, i, has_rest)
		if p_ty == mem.nil_type_id {
			continue
		}
		if arg == mem.nil_node_id {
			if pre_arg_types.len == args.len && pre_arg_types[i] != mem.nil_type_id {
				rs.pass1_args[i] = pre_arg_types[i]
				ctx.skip_identical = false
				c.infer_types(mut ctx, pre_arg_types[i], p_ty, false, 0)
				ctx.skip_identical = true
			}
			continue
		}
		if c.is_context_sensitive_expr(arg)
			|| (c.sf.kind(arg) == .call_expression && c.is_callable_param_type(p_ty)) {
			rs.had_ctx_sensitive = true
			arg_sk := binder.skip_parentheses(c.sf, arg)
			if c.sf.kind(arg_sk) == .object_literal_expression {
				c.infer_non_sensitive_object_props(mut ctx, arg_sk, p_ty)
			}
			continue
		}
		use_const := c.param_uses_const_type_param(p_ty, type_params)
			|| (has_rest && i >= int(sig_params_len) - 1
				&& c.param_uses_const_type_param(c.get_sig_param_type_raw(sig_id, sig_params_len - 1),
					type_params))
		mut p_known_no_tp := false
		arg_ty := if !use_const && pre_arg_types.len == args.len
			&& pre_arg_types[i] != mem.nil_type_id {
			pre_arg_types[i]
		} else if use_const {
			c.check_const_assertion_expr_ctx(arg, p_ty)
		} else if c.sf.kind(binder.skip_parentheses(c.sf, arg)) == .array_literal_expression
			&& (c.param_prefers_literal_inference(p_ty, type_params)
				|| c.param_prefers_tuple_inference(p_ty, type_params)
				|| c.param_prefers_nested_tuple_elements(p_ty, type_params)) {
			pref_lit := c.param_prefers_literal_inference(p_ty, type_params)
			if c.param_prefers_tuple_inference(p_ty, type_params) {
				c.check_array_literal_as_tuple(binder.skip_parentheses(c.sf, arg), pref_lit)
			} else if c.param_prefers_nested_tuple_elements(p_ty, type_params) {
				c.check_array_literal_of_tuples(binder.skip_parentheses(c.sf, arg), pref_lit)
			} else {
				c.check_array_literal_ex(binder.skip_parentheses(c.sf, arg), mem.nil_type_id,
					true)
			}
		} else if c.sf.kind(binder.skip_parentheses(c.sf, arg)) == .object_literal_expression
			&& c.object_param_prefers_literal_inference(p_ty, type_params) {
			p_nn := c.get_non_nullable_type(p_ty)
			ctx_obj_p1 := if c.store.kind(p_nn) == .type_parameter
				&& ctx.find_param_index(p_nn) >= 0 {
				con_o := c.get_constraint_of_type_parameter(p_nn)
				if con_o != mem.nil_type_id && con_o != p_nn { con_o } else { p_ty }
			} else {
				p_ty
			}
			c.check_object_literal_ex(binder.skip_parentheses(c.sf, arg), ctx_obj_p1, true)
		} else {
			p_known_no_tp = !c.ctx_has_type_param(mut ctx, p_ty)
			mut ctx_p1 := if p_known_no_tp { p_ty } else { mem.nil_type_id }
			if ctx_p1 == mem.nil_type_id && ret_mapper != nil_mapper_id {
				ctx_p1 = c.get_sig_ret_ctx_mapper_p1_ctx(mut ctx, p_ty, arg, ret_mapper,
					type_params)
			}
			if ctx_p1 == mem.nil_type_id && c.store.kind(p_ty) == .type_parameter
				&& ctx.find_param_index(p_ty) >= 0 {
				tp_con := c.get_constraint_of_type_parameter(p_ty)
				if tp_con != mem.nil_type_id && tp_con != p_ty
					&& !c.ctx_has_type_param(mut ctx, tp_con)
					&& (c.store.flags(tp_con) & (tf_any | tf_unknown | tf_object)) == 0
					&& !c.is_array_type(tp_con) && c.store.kind(tp_con) != .tuple {
					ctx_p1 = tp_con
				}
			}
			raw_a := c.check_expression_for_call(arg, ctx_p1, report_errors)
			if ctx_p1 == mem.nil_type_id && (c.store.flags(raw_a) & tf_literal) != 0
				&& c.is_literal_of_contextual_type(raw_a, p_ty) {
				c.store.get_regular_type_of_literal_type(raw_a)
			} else {
				raw_a
			}
		}
		rs.pass1_args[i] = arg_ty
		if c.is_callable_param_type(p_ty) && !p_known_no_tp && c.ctx_has_type_param(mut ctx, p_ty)
			&& c.has_generic_call_signature(arg_ty) {
			rs.deferred_generic[i] = true
			rs.had_ctx_sensitive = true
			continue
		}
		if !p_known_no_tp {
			ctx.skip_identical = false
			c.infer_types(mut ctx, arg_ty, p_ty, false, 0)
			ctx.skip_identical = true
		}
	}
	ctx.skip_identical = false
	c.infer_rest_tuple_arg(mut ctx, sig_id, type_params, args, rs.pass1_args, empty_view[mem.TypeId]())
	ctx.skip_identical = true
	if !report_errors {
		raw_this_pre := c.get_sig_this_type(sig_id)
		if raw_this_pre != mem.nil_type_id && (c.store.flags(raw_this_pre) & tf_void) == 0
			&& !c.ctx_has_type_param(mut ctx, raw_this_pre) {
			callee_pre := c.sf.tree.expression_of(call_expr)
			ck_pre := c.sf.kind(callee_pre)
			if ck_pre == .property_access_expression || ck_pre == .element_access_expression {
				mut recv_pre := c.check_expression(c.sf.tree.expression_of(callee_pre))
				if c.sf.tree.get_node_field_row(callee_pre, &ast.slot_question_dot_token) != mem.nil_node_id {
					recv_pre = c.get_non_nullable_type(recv_pre)
				}
				if !c.is_type_assignable_to(recv_pre, raw_this_pre) {
					return false
				}
			}
		}
		for i, arg in args {
			if rs.pass1_args[i] == mem.nil_type_id || c.is_context_sensitive_expr(arg) {
				continue
			}
			p_ty := c.get_param_type_for_sig_id_arg(sig_id, i, has_rest)
			if p_ty == mem.nil_type_id || c.ctx_has_type_param(mut ctx, p_ty) {
				continue
			}
			ok_p1 := if c.in_strict_overload_pass && (c.store.flags(rs.pass1_args[i]) & tf_any) != 0 {
				c.is_type_strict_subtype_of(rs.pass1_args[i], p_ty)
			} else {
				c.is_type_assignable_to(rs.pass1_args[i], p_ty)
			}
			if !ok_p1 {
				return false
			}
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) run_sig_pass2(sig_id mem.SignatureId, type_params []mem.TypeId, args []mem.NodeId, has_rest bool, report_errors bool, has_ret_ctx bool, mut ret_ctx InferenceContext, mut ctx InferenceContext, mut rs SigResolveBuffers) (bool, bool) {
	mut mapper1 := nil_mapper_id
	mut mapper1_built := false
	mut wild_mapper := nil_mapper_id
	mut wild_mapper_built := false
	mut has_wild_unfixed := false
	mut had_ctx_sensitive := false
	mut pass2_has_uninferred := false
	for idx in 0 .. ctx.inferences.len {
		if ctx.inferences[idx].candidates.len == 0 && ctx.inferences[idx].contra_candidates.len == 0
			&& ctx.inferences[idx].fallback_candidates.len == 0
			&& !(has_ret_ctx && (ret_ctx.inferences[idx].candidates.len > 0
				|| ret_ctx.inferences[idx].contra_candidates.len > 0
				|| ret_ctx.inferences[idx].fallback_candidates.len > 0)) {
			pass2_has_uninferred = true
			break
		}
	}
	for i, arg in args {
		p_ty := c.get_param_type_for_sig_id_arg(sig_id, i, has_rest)
		if p_ty == mem.nil_type_id {
			continue
		}
		is_def_gen := rs.deferred_generic[i]
		if !is_def_gen && !c.is_context_sensitive_expr(arg)
			&& !(c.sf.kind(arg) == .call_expression && c.is_callable_param_type(p_ty)) {
			continue
		}
		had_ctx_sensitive = true
		if !mapper1_built {
			mapper1 = c.create_pass2_fixing_mapper(type_params, mut ctx, has_ret_ctx,
				mut ret_ctx)
			mapper1_built = true
		}
		mut ctx_p_ty := c.instantiate_type(p_ty, mapper1)
		if c.store.kind(ctx_p_ty) == .type_parameter && ctx.find_param_index(ctx_p_ty) >= 0 {
			tp_con := c.get_constraint_of_type_parameter(ctx_p_ty)
			if tp_con != mem.nil_type_id {
				inst_con := c.instantiate_type(tp_con, mapper1)
				if inst_con != mem.nil_type_id && inst_con != ctx_p_ty
					&& (c.store.flags(inst_con) & (tf_any | tf_unknown)) == 0
					&& !c.is_array_type(inst_con) && c.store.kind(inst_con) != .tuple {
					ctx_p_ty = inst_con
				}
			}
		}
		arg_sk2 := binder.skip_parentheses(c.sf, arg)
		arg_sk2_k := c.sf.kind(arg_sk2)
		is_fn_arg2 := arg_sk2_k == .arrow_function || arg_sk2_k == .function_expression
		if !report_errors && is_fn_arg2 {
			if !c.type_can_accept_callable(ctx_p_ty)
				|| !c.callback_matches_contextual_arity(arg_sk2, ctx_p_ty) {
				return false, had_ctx_sensitive
			}
		}
		mut has_nullable_p1_cand := false
		if report_errors && !pass2_has_uninferred && is_fn_arg2 && c.ctx_has_type_param(mut ctx, p_ty) {
			for inf in ctx.inferences {
				if !inf.is_fixed && inf.candidates.len > 0 {
					mut all_nullish_or_empty_arr := true
					for ccand in inf.candidates {
						if (c.store.flags(ccand) & (tf_nullable | tf_void)) == 0
							&& !(c.is_array_type(ccand)
								&& (c.store.flags(c.get_element_type_of_array_type(ccand)) & tf_never) != 0) {
							all_nullish_or_empty_arr = false
							break
						}
					}
					if all_nullish_or_empty_arr {
						has_nullable_p1_cand = true
						break
					}
				}
			}
		}
		suppress_p2 := !report_errors || pass2_has_uninferred || has_nullable_p1_cand
		p2_prev_hit := c.suppressed_diag_hit
		if suppress_p2 {
			c.suppressed_diag_hit = false
		}
		mut call_ctx_p_ty := ctx_p_ty
		if !is_def_gen && arg_sk2_k == .call_expression && c.ctx_has_type_param(mut ctx, ctx_p_ty)
			&& c.is_callable_param_type(ctx_p_ty) {
			if !wild_mapper_built {
				wild_mapper, has_wild_unfixed = c.create_pass2_call_wild_mapper(type_params,
					mut ctx, has_ret_ctx, mut ret_ctx)
				wild_mapper_built = true
			}
			if has_wild_unfixed {
				call_ctx_p_ty = c.instantiate_type(p_ty, wild_mapper)
			}
		}
		if !is_def_gen {
			c.fix_referenced_type_params_for_fn_arg(arg_sk2, p_ty, type_params, mut ctx)
		}
		arg_ty := if is_def_gen {
			c.instantiate_generic_arg_to_contextual_sig(rs.pass1_args[i], call_ctx_p_ty)
		} else {
			raw_arg_ty := c.check_expression_for_call(arg, call_ctx_p_ty, !suppress_p2)
			if c.sf.kind(arg) == .call_expression && c.is_callable_param_type(call_ctx_p_ty)
				&& c.has_generic_call_signature(raw_arg_ty) {
				c.instantiate_generic_arg_to_contextual_sig(raw_arg_ty, call_ctx_p_ty)
			} else {
				raw_arg_ty
			}
		}
		if suppress_p2 {
			rs.pass2_sup_hit[i] = c.suppressed_diag_hit
			c.suppressed_diag_hit = p2_prev_hit || rs.pass2_sup_hit[i]
		}
		rs.pass2_args[i] = arg_ty
		rs.pass2_ptys[i] = ctx_p_ty
		if !report_errors && !is_def_gen && !c.ctx_has_type_param(mut ctx, p_ty)
			&& !ctx.tp_seen_cycle && !c.has_tuple_rest_inst(sig_id, mapper1) {
			ok_p2 := if c.in_strict_overload_pass && (c.store.flags(arg_ty) & tf_any) != 0 {
				c.is_type_strict_subtype_of(arg_ty, ctx_p_ty)
			} else {
				c.is_type_assignable_to(arg_ty, ctx_p_ty)
			}
			if !ok_p2 {
				return false, had_ctx_sensitive
			}
		}
		mut had_empty := false
		for info in ctx.inferences {
			if info.candidates.len == 0 && info.contra_candidates.len == 0
				&& info.fallback_candidates.len == 0 {
				had_empty = true
				break
			}
		}
		c.infer_types(mut ctx, arg_ty, p_ty, false, 0)
		if had_empty && i + 1 < args.len {
			mut has_more_ctx := false
			for j in i + 1 .. args.len {
				jp := c.get_param_type_for_sig_id_arg(sig_id, j, has_rest)
				if rs.deferred_generic[j] || c.is_context_sensitive_expr(args[j])
					|| (c.sf.kind(args[j]) == .call_expression && jp != mem.nil_type_id
						&& c.is_callable_param_type(jp)) {
					has_more_ctx = true
					break
				}
			}
			if has_more_ctx {
				mapper1 = c.create_pass2_fixing_mapper(type_params, mut ctx, has_ret_ctx,
					mut ret_ctx)
				wild_mapper_built = false
			}
		}
	}
	return true, had_ctx_sensitive
}

fn (mut c Checker) check_sig_this_and_args_final(call_expr mem.NodeId, sig_id mem.SignatureId, inst_sig_id_in mem.SignatureId, defer_sig_inst bool, mapper MapperId, args []mem.NodeId, pre_arg_types []mem.TypeId, has_rest bool, report_errors bool, rs &SigResolveBuffers, has_buffers bool) (mem.SignatureId, mem.TypeId, bool) {
	mut inst_sig_id := inst_sig_id_in
	raw_this_ty := c.get_sig_this_type(sig_id)
	eff_this_ty := if defer_sig_inst && raw_this_ty != mem.nil_type_id {
		c.instantiate_type(raw_this_ty, mapper)
	} else if !defer_sig_inst {
		c.get_sig_this_type(inst_sig_id)
	} else {
		mem.nil_type_id
	}
	if eff_this_ty != mem.nil_type_id && (c.store.flags(eff_this_ty) & tf_void) == 0 {
		callee := c.sf.tree.expression_of(call_expr)
		ck := c.sf.kind(callee)
		if ck == .property_access_expression || ck == .element_access_expression {
			recv := c.sf.tree.expression_of(callee)
			mut recv_ty := c.check_expression(recv)
			if c.sf.tree.get_node_field_row(callee, &ast.slot_question_dot_token) != mem.nil_node_id {
				recv_ty = c.get_non_nullable_type(recv_ty)
			}
			if !c.is_type_assignable_to(recv_ty, eff_this_ty) {
				if report_errors {
					c.report_sig_diag_2_types(call_expr, 2684, recv_ty, eff_this_ty)
				}
				if defer_sig_inst {
					if report_errors {
						inst_sig_id = c.instantiate_signature(sig_id, mapper)
						return inst_sig_id, c.get_sig_ret_type(inst_sig_id), false
					}
					return sig_id, mem.nil_type_id, false
				}
				return inst_sig_id, if report_errors {
					c.get_sig_ret_type(inst_sig_id)
				} else {
					mem.nil_type_id
				}, false
			}
		}
	}

	mut all_ok := true
	mut arg_pos := 0
	mut spread_unbounded := false
	for i, arg in args {
		if c.sf.kind(arg) == .spread_element {
			sp_expr := c.sf.tree.expression_of(arg)
			sp_ty := c.check_expression(sp_expr)
			if !c.is_spreadable_type(sp_ty) {
				if report_errors {
					in_rest_pos := has_rest && arg_pos >= int(c.store.get_sig(sig_id).params_len) - 1
					if in_rest_pos {
						c.error_at_node(sp_expr, 2488, c.type_to_string(sp_ty))
					} else {
						c.error_at_node(arg, 2556)
						if int(c.env.options.get_emit_script_target()) >= 2
							|| c.env.options.downlevel_iteration.is_true() {
							c.error_at_node(sp_expr, 2488, c.type_to_string(sp_ty))
						}
					}
				}
				all_ok = false
				arg_pos++
				if !report_errors {
					break
				}
				continue
			}
			sp_tup := c.find_tuple_in_spread_type(sp_ty)
			if sp_tup != mem.nil_type_id {
				sp_d := c.store.get(sp_tup)
				mut tup_has_rest := false
				for ei in u32(0) .. sp_d.scalar1 {
					te := c.store.tuple_elem_at(sp_d.scalar0 + ei)
					if te.is_rest {
						tup_has_rest = true
						spread_unbounded = true
						break
					}
					ep := if spread_unbounded && has_rest {
						int(c.store.get_sig(sig_id).params_len) - 1
					} else {
						arg_pos + int(ei)
					}
					p_ty := if defer_sig_inst {
						raw_p := c.get_param_type_for_sig_id_arg(sig_id, ep, has_rest)
						if raw_p == mem.nil_type_id {
							mem.nil_type_id
						} else {
							c.instantiate_type(raw_p, mapper)
						}
					} else {
						c.get_param_type_for_sig_id_arg(inst_sig_id, ep, has_rest)
					}
					if p_ty != mem.nil_type_id {
						mut elem_ty := te.element_type
						if te.is_optional && c.strict_null_checks() {
							elem_ty = c.get_optional_type(elem_ty, true)
						}
						if report_errors {
							if !c.check_type_assignable_to_with_code(elem_ty, p_ty, arg,
								2345) {
								all_ok = false
							}
						} else if !c.is_type_assignable_to(elem_ty, p_ty) {
							all_ok = false
							break
						}
					}
				}
				if tup_has_rest && !has_rest && (sp_d.flags & tf_any) == 0 {
					if report_errors {
						c.error_at_node(arg, 2556)
					}
					all_ok = false
				}
				if !tup_has_rest {
					arg_pos += int(sp_d.scalar1)
				}
			} else {
				if !has_rest && (c.store.flags(sp_ty) & (tf_any | tf_never)) == 0 {
					if report_errors {
						c.error_at_node(arg, 2556)
					}
					all_ok = false
				}
				spread_unbounded = true
			}
			if !all_ok && !report_errors {
				break
			}
			continue
		}
		eff_pos := if spread_unbounded && has_rest {
			int(c.store.get_sig(sig_id).params_len) - 1
		} else {
			arg_pos
		}
		arg_pos++
		p_ty := if defer_sig_inst {
			raw_p := c.get_param_type_for_sig_id_arg(sig_id, eff_pos, has_rest)
			if raw_p == mem.nil_type_id {
				mem.nil_type_id
			} else {
				c.instantiate_type(raw_p, mapper)
			}
		} else {
			c.get_param_type_for_sig_id_arg(inst_sig_id, eff_pos, has_rest)
		}
		if p_ty == mem.nil_type_id {
			continue
		}
		arg_unw := binder.skip_parentheses(c.sf, arg)
		arg_unw_k := c.sf.kind(arg_unw)
		arg_ty := if pre_arg_types.len == args.len && pre_arg_types[i] != mem.nil_type_id {
			pre_arg_types[i]
		} else if has_buffers && rs.pass1_args.len == args.len
			&& rs.pass1_args[i] != mem.nil_type_id
			&& !c.is_context_sensitive_for_call_cache(arg)
			&& (rs.pass1_args[i] == p_ty || !c.is_literal_aggregate_expr(arg)
				|| c.is_type_assignable_to(rs.pass1_args[i], p_ty)) {
			rs.pass1_args[i]
		} else if has_buffers && rs.pass2_args.len == args.len
			&& rs.pass2_args[i] != mem.nil_type_id
			&& !(report_errors && rs.pass2_sup_hit.len == args.len && rs.pass2_sup_hit[i])
			&& (rs.pass2_ptys[i] == p_ty
				|| (rs.pass2_args[i] == p_ty && rs.pass2_ptys[i] != mem.nil_type_id
					&& c.store.kind(c.get_param_type_for_sig_id_arg(sig_id, i, has_rest)) == .type_parameter)
				|| ((arg_unw_k == .call_expression
					|| arg_unw_k in [.arrow_function, .function_expression])
					&& (((c.store.flags(rs.pass2_ptys[i]) & (tf_unknown | tf_any)) != 0)
						|| c.same_callable_param_types_for_node(rs.pass2_ptys[i], p_ty, arg_unw))
					&& c.is_type_assignable_to(rs.pass2_args[i], p_ty))) {
			rs.pass2_args[i]
		} else {
			c.check_expression_with_contextual_type(arg, p_ty)
		}
		if report_errors {
			err_arg := if arg != mem.nil_node_id { arg } else { call_expr }
			mut chk_p_ty := p_ty
			if (c.store.get(arg_ty).object_flags & of_fresh_literal) != 0
				&& (c.store.flags(p_ty) & tf_union) != 0 {
				non_null_p := c.get_non_nullable_type(p_ty)
				if non_null_p != mem.nil_type_id && non_null_p != p_ty
					&& (c.store.flags(non_null_p) & tf_never) == 0
					&& (c.store.flags(non_null_p) & (tf_object | tf_intersection)) != 0 {
					chk_p_ty = non_null_p
				}
			}
			if all_ok {
				mut arrow_body_already_reported := false
				if arg_unw_k == .arrow_function {
					body_n := c.sf.tree.body_of(arg_unw)
					if body_n != mem.nil_node_id && c.sf.kind(body_n) != .block {
						br := binder.get_error_range_for_node_cached(c.sf, body_n,
							mut c.err_text_cache)
						lo := if c.file_diagnostics.len > 16 {
							c.file_diagnostics.len - 16
						} else {
							0
						}
						for di := c.file_diagnostics.len - 1; di >= lo; di-- {
							dc := c.file_diagnostics[di]
							if dc.file_id == c.sf.file_id
								&& dc.code in [u32(2322), 2741, 2739, 2740]
								&& int(dc.start) == int(br.pos) {
								arrow_body_already_reported = true
								break
							}
						}
					}
				}
				if arrow_body_already_reported {
					all_ok = false
				} else if !(arg_unw_k == .object_literal_expression
					&& c.elaborate_object_literal_arg_error(arg_unw, arg_ty, chk_p_ty)) {
					if !c.check_type_assignable_to_with_code(arg_ty, chk_p_ty, err_arg,
						2345) {
						all_ok = false
					}
				} else {
					all_ok = false
				}
			}
		} else {
			ok_arg := if c.in_strict_overload_pass && (c.store.flags(arg_ty) & tf_any) != 0 {
				c.is_type_strict_subtype_of(arg_ty, p_ty)
			} else {
				c.is_type_assignable_to(arg_ty, p_ty)
			}
			if !ok_arg {
				all_ok = false
				break
			}
		}
	}
	if defer_sig_inst {
		if !all_ok {
			if report_errors {
				inst_sig_id = c.instantiate_signature(sig_id, mapper)
				return inst_sig_id, c.get_sig_ret_type(inst_sig_id), false
			}
			return sig_id, mem.nil_type_id, false
		}
		inst_sig_id = c.instantiate_signature(sig_id, mapper)
		return inst_sig_id, c.get_sig_ret_type(inst_sig_id), true
	}
	if !all_ok && !report_errors {
		return inst_sig_id, mem.nil_type_id, false
	}
	return inst_sig_id, c.get_sig_ret_type(inst_sig_id), all_ok
}

@[noinline]
fn (mut c Checker) resolve_sig_explicit_targs(call_expr mem.NodeId, sig_id mem.SignatureId, type_params []mem.TypeId, explicit_type_args []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, has_rest bool, report_errors bool) (mem.SignatureId, mem.TypeId, bool) {
	mut eff_buf := [16]mem.TypeId{}
	eff_type_args := c.fill_default_type_arguments_into(type_params, explicit_type_args,
		unsafe { &eff_buf[0] }, 16)
	eff_heap := eff_type_args.data != explicit_type_args.data
		&& eff_type_args.data != unsafe { &eff_buf[0] }
	mapper := c.store.create_type_mapper(type_params, eff_type_args)
	for i, tp in type_params {
		con := c.get_constraint_of_type_parameter(tp)
		if con != mem.nil_type_id {
			inst_con := c.instantiate_type(con, mapper)
			if !c.is_type_assignable_to(eff_type_args[i], inst_con) {
				if report_errors {
					c.report_sig_diag_2_types(call_expr, 2344, eff_type_args[i], inst_con)
				}
				if eff_heap {
					unsafe {
						eff_type_args.free()
					}
				}
				return sig_id, if report_errors {
					c.get_sig_ret_type(sig_id)
				} else {
					mem.nil_type_id
				}, false
			}
		}
	}
	if eff_heap {
		unsafe {
			eff_type_args.free()
		}
	}
	mut inst_sig_id := sig_id
	mut defer_sig_inst := false
	if mapper != nil_mapper_id && !c.has_tuple_rest_inst(sig_id, mapper) {
		defer_sig_inst = true
	} else {
		inst_sig_id = c.instantiate_signature(sig_id, mapper)
	}
	empty_rs := SigResolveBuffers{}
	return c.check_sig_this_and_args_final(call_expr, sig_id, inst_sig_id, defer_sig_inst,
		mapper, args, pre_arg_types, has_rest, report_errors, &empty_rs, false)
}

@[noinline]
fn (mut c Checker) resolve_sig_this_infer_slow(call_expr mem.NodeId, raw_sig_this mem.TypeId, mut ctx InferenceContext) {
	callee_expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(call_expr))
	if c.sf.kind(callee_expr) == .property_access_expression
		|| c.sf.kind(callee_expr) == .element_access_expression {
		recv_ty := c.check_expression(c.sf.tree.expression_of(callee_expr))
		ctx.skip_identical = false
		c.infer_types(mut ctx, recv_ty, raw_sig_this, false, 0)
		ctx.skip_identical = true
	}
}

@[noinline]
fn (mut c Checker) resolve_sig_ctx_ret_setup_slow(sig_id mem.SignatureId, type_params []mem.TypeId, args []mem.NodeId, has_rest bool, ctx_ret mem.TypeId, raw_sig_ret mem.TypeId, mut ctx InferenceContext) (&InferenceContext, bool, bool, MapperId) {
	if c.raw_sig_ret_names_no_ctx_tp(mut ctx, raw_sig_ret) {
		return unsafe { &ctx }, false, false, nil_mapper_id
	}
	mut has_ret_sensitive_arg := false
	for i, arg in args {
		ak := c.sf.kind(binder.skip_parentheses(c.sf, arg))
		if ak in [.call_expression, .arrow_function, .function_expression, .string_literal,
			.no_substitution_template_literal, .numeric_literal, .true_keyword, .false_keyword,
			.object_literal_expression, .array_literal_expression] {
			p_ty := c.get_param_type_for_sig_id_arg(sig_id, i, has_rest)
			if p_ty != mem.nil_type_id && c.ctx_has_type_param(mut ctx, p_ty) {
				has_ret_sensitive_arg = true
				break
			}
		}
	}
	if has_ret_sensitive_arg {
		return c.compute_sig_ret_ctx_mapper_ptr(mut ctx, type_params, ctx_ret, raw_sig_ret)
	}
	return unsafe { &ctx }, false, false, nil_mapper_id
}

@[noinline]
fn (mut c Checker) resolve_sig_missing_ret_ctx_slow(type_params []mem.TypeId, ctx_ret mem.TypeId, raw_sig_ret mem.TypeId, mut ctx InferenceContext) (&InferenceContext, bool, bool) {
	if c.raw_sig_ret_names_no_ctx_tp(mut ctx, raw_sig_ret) {
		return unsafe { &ctx }, false, false
	}
	for info in ctx.inferences {
		if info.candidates.len == 0 && info.contra_candidates.len == 0
			&& info.fallback_candidates.len == 0 {
			mut ret_ctx, ret_pooled := c.acquire_inference_context_ptr(type_params)
			c.infer_ret_ctx_with_defaults(mut ret_ctx, ctx_ret, raw_sig_ret, type_params)
			return ret_ctx, ret_pooled, true
		}
	}
	return unsafe { &ctx }, false, false
}

@[noinline]
fn (mut c Checker) resolve_sig_merge_ret_ctx_slow(mut ctx InferenceContext, mut ret_ctx InferenceContext, ret_pooled bool) {
	mut ca := ctx.ensure_arena_ptr()
	for idx in 0 .. ctx.inferences.len {
		if ctx.inferences[idx].candidates.len == 0 && ctx.inferences[idx].contra_candidates.len == 0 {
			if ret_ctx.inferences[idx].candidates.len > 0
				|| ret_ctx.inferences[idx].contra_candidates.len > 0 {
				ctx.has_any_candidate = true
			}
			inf_arena_extend_type_ids(mut ctx.inferences[idx].candidates, mut ca, ret_ctx.inferences[idx].candidates)
			inf_arena_extend_type_ids(mut ctx.inferences[idx].contra_candidates, mut ca,
				ret_ctx.inferences[idx].contra_candidates)
			if ctx.inferences[idx].fallback_candidates.len == 0 {
				if ret_ctx.inferences[idx].fallback_candidates.len > 0 {
					ctx.has_any_candidate = true
				}
				inf_arena_extend_type_ids(mut ctx.inferences[idx].fallback_candidates,
					mut ca, ret_ctx.inferences[idx].fallback_candidates)
			}
		}
	}
	c.release_inference_context_ptr(mut ret_ctx, ret_pooled)
}

@[noinline]
fn (mut c Checker) resolve_sig_with_pass2_and_finish_slow(call_expr mem.NodeId, sig_id mem.SignatureId, raw_sig_ret mem.TypeId, type_params []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, has_rest bool, report_errors bool, has_ret_ctx bool, mut ret_ctx InferenceContext, ret_pooled bool, mut ctx InferenceContext, ctx_pooled bool, pass1_args []mem.TypeId, deferred_generic []bool) (mem.SignatureId, mem.TypeId, bool) {
	mut pass2_buf := [16]mem.TypeId{}
	mut pass2_pty_buf := [16]mem.TypeId{}
	mut pass2_sup_buf := [16]bool{}
	mut rs2 := SigResolveBuffers{
		pass1_args:        pass1_args
		deferred_generic:  deferred_generic
		had_ctx_sensitive: true
		pass2_args:        if args.len <= 16 {
			ptr_view(unsafe { &pass2_buf[0] }, args.len)
		} else {
			[]mem.TypeId{len: args.len}
		}
		pass2_ptys:        if args.len <= 16 {
			ptr_view(unsafe { &pass2_pty_buf[0] }, args.len)
		} else {
			[]mem.TypeId{len: args.len}
		}
		pass2_sup_hit:     if args.len <= 16 {
			ptr_view(unsafe { &pass2_sup_buf[0] }, args.len)
		} else {
			[]bool{len: args.len}
		}
	}
	p2_ok, had_ctx_sensitive := c.run_sig_pass2(sig_id, type_params, args, has_rest,
		report_errors, has_ret_ctx, mut ret_ctx, mut ctx, mut rs2)
	if !p2_ok {
		if has_ret_ctx {
			c.release_inference_context_ptr(mut ret_ctx, ret_pooled)
		}
		c.release_inference_context_ptr(mut ctx, ctx_pooled)
		if args.len > 16 {
			unsafe {
				rs2.pass2_args.free()
				rs2.pass2_ptys.free()
				rs2.pass2_sup_hit.free()
			}
		}
		return sig_id, raw_sig_ret, false
	}
	if had_ctx_sensitive {
		c.infer_rest_tuple_arg(mut ctx, sig_id, type_params, args, rs2.pass1_args,
			rs2.pass2_args)
	}
	if has_ret_ctx {
		c.resolve_sig_merge_ret_ctx_slow(mut ctx, mut ret_ctx, ret_pooled)
	}
	mut inf_buf := [8]mem.TypeId{}
	mut inferred := if type_params.len <= 8 {
		ptr_view(unsafe { &inf_buf[0] }, type_params.len)
	} else {
		[]mem.TypeId{len: type_params.len}
	}
	c.fill_inferred_types_into(mut ctx, mut inferred)
	mut has_any_con := false
	for inf in ctx.inferences {
		if inf.has_constraint {
			has_any_con = true
			break
		}
	}
	c.release_inference_context_ptr(mut ctx, ctx_pooled)
	mapper := c.store.create_type_mapper(type_params, inferred)
	if has_any_con
		&& !c.resolve_sig_check_constraints_slow(call_expr, type_params, inferred, mapper,
			args, report_errors) {
		if type_params.len > 8 {
			unsafe {
				inferred.free()
			}
		}
		if args.len > 16 {
			unsafe {
				rs2.pass2_args.free()
				rs2.pass2_ptys.free()
				rs2.pass2_sup_hit.free()
			}
		}
		return sig_id, if report_errors {
			c.get_sig_ret_type(sig_id)
		} else {
			mem.nil_type_id
		}, false
	}
	if type_params.len > 8 {
		unsafe {
			inferred.free()
		}
	}
	mut inst_sig_id := sig_id
	mut defer_sig_inst := false
	if mapper != nil_mapper_id && !c.has_tuple_rest_inst(sig_id, mapper) {
		defer_sig_inst = true
	} else {
		inst_sig_id = c.instantiate_signature(sig_id, mapper)
	}
	r_sig, r_ty, r_ok := c.check_sig_this_and_args_final(call_expr, sig_id, inst_sig_id,
		defer_sig_inst, mapper, args, pre_arg_types, has_rest, report_errors, &rs2, true)
	if args.len > 16 {
		unsafe {
			rs2.pass2_args.free()
			rs2.pass2_ptys.free()
			rs2.pass2_sup_hit.free()
		}
	}
	return r_sig, r_ty, r_ok
}

@[noinline]
fn (mut c Checker) resolve_sig_check_constraints_slow(call_expr mem.NodeId, type_params []mem.TypeId, inferred []mem.TypeId, mapper MapperId, args []mem.NodeId, report_errors bool) bool {
	for i, tp in type_params {
		con := c.get_constraint_of_type_parameter(tp)
		if con != mem.nil_type_id {
			inst_con := c.instantiate_type(con, mapper)
			if !c.is_type_assignable_to(inferred[i], inst_con) {
				if report_errors {
					err_node := if args.len > 0 && args[0] != mem.nil_node_id {
						args[0]
					} else {
						call_expr
					}
					c.report_sig_diag_2_types(err_node, 2345, inferred[i], inst_con)
				}
				return false
			}
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) resolve_sig_inferred_targs(call_expr mem.NodeId, sig_id mem.SignatureId, sig_params_len u32, type_params []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, has_rest bool, report_errors bool) (mem.SignatureId, mem.TypeId, bool) {
	mut ctx, ctx_pooled := c.acquire_inference_context_ptr(type_params)
	raw_sig_this := c.get_sig_this_type(sig_id)
	if raw_sig_this != mem.nil_type_id {
		c.resolve_sig_this_infer_slow(call_expr, raw_sig_this, mut ctx)
	}
	raw_sig_ret := c.get_sig_ret_type(sig_id)
	ctx_ret := if !c.raw_sig_ret_names_no_ctx_tp(mut ctx, raw_sig_ret) {
		c.get_contextual_type_for_node(call_expr)
	} else {
		mem.nil_type_id
	}
	mut ret_ctx := ctx
	mut ret_pooled := false
	mut has_ret_ctx := false
	mut ret_mapper := nil_mapper_id
	if ctx_ret != mem.nil_type_id {
		ret_ctx, ret_pooled, has_ret_ctx, ret_mapper = c.resolve_sig_ctx_ret_setup_slow(sig_id,
			type_params, args, has_rest, ctx_ret, raw_sig_ret, mut ctx)
	}
	mut pass1_buf := [16]mem.TypeId{}
	mut def_gen_buf := [16]bool{}
	mut rs := SigResolveBuffers{
		pass1_args:       if args.len <= 16 {
			ptr_view(unsafe { &pass1_buf[0] }, args.len)
		} else {
			[]mem.TypeId{len: args.len}
		}
		deferred_generic: if args.len <= 16 {
			ptr_view(unsafe { &def_gen_buf[0] }, args.len)
		} else {
			[]bool{len: args.len}
		}
	}
	if !c.run_sig_pass1(call_expr, sig_id, sig_params_len, type_params, args, pre_arg_types,
		has_rest, report_errors, ret_mapper, mut ctx, mut rs) {
		if has_ret_ctx {
			c.release_inference_context_ptr(mut ret_ctx, ret_pooled)
		}
		c.release_inference_context_ptr(mut ctx, ctx_pooled)
		rs.free_heap(args.len)
		return sig_id, raw_sig_ret, false
	}
	if ctx_ret != mem.nil_type_id && raw_sig_ret != mem.nil_type_id && !has_ret_ctx {
		ret_ctx, ret_pooled, has_ret_ctx = c.resolve_sig_missing_ret_ctx_slow(type_params,
			ctx_ret, raw_sig_ret, mut ctx)
	}
	if rs.had_ctx_sensitive {
		mut eff_ret_ctx := if has_ret_ctx { ret_ctx } else { ctx }
		r_sig, r_ty, r_ok := c.resolve_sig_with_pass2_and_finish_slow(call_expr, sig_id,
			raw_sig_ret, type_params, args, pre_arg_types, has_rest, report_errors, has_ret_ctx,
			mut eff_ret_ctx, ret_pooled, mut ctx, ctx_pooled, rs.pass1_args, rs.deferred_generic)
		rs.free_heap(args.len)
		return r_sig, r_ty, r_ok
	}
	if has_ret_ctx {
		c.resolve_sig_merge_ret_ctx_slow(mut ctx, mut ret_ctx, ret_pooled)
	}
	r_sig, r_ty, r_ok := c.resolve_sig_finalize_no_pass2(call_expr, sig_id, type_params,
		args, pre_arg_types, has_rest, report_errors, mut ctx, ctx_pooled, &rs)
	rs.free_heap(args.len)
	return r_sig, r_ty, r_ok
}

@[noinline]
fn (mut c Checker) resolve_sig_finalize_no_pass2(call_expr mem.NodeId, sig_id mem.SignatureId, type_params []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, has_rest bool, report_errors bool, mut ctx InferenceContext, ctx_pooled bool, rs &SigResolveBuffers) (mem.SignatureId, mem.TypeId, bool) {
	mut inf_buf := [8]mem.TypeId{}
	mut inferred := if type_params.len <= 8 {
		ptr_view(unsafe { &inf_buf[0] }, type_params.len)
	} else {
		[]mem.TypeId{len: type_params.len}
	}
	c.fill_inferred_types_into(mut ctx, mut inferred)
	mut has_any_con := false
	for inf in ctx.inferences {
		if inf.has_constraint {
			has_any_con = true
			break
		}
	}
	c.release_inference_context_ptr(mut ctx, ctx_pooled)
	mapper := c.store.create_type_mapper(type_params, inferred)
	if has_any_con
		&& !c.resolve_sig_check_constraints_slow(call_expr, type_params, inferred, mapper,
			args, report_errors) {
		if type_params.len > 8 {
			unsafe {
				inferred.free()
			}
		}
		return sig_id, if report_errors {
			c.get_sig_ret_type(sig_id)
		} else {
			mem.nil_type_id
		}, false
	}
	if type_params.len > 8 {
		unsafe {
			inferred.free()
		}
	}
	mut inst_sig_id := sig_id
	mut defer_sig_inst := false
	if mapper != nil_mapper_id && !c.has_tuple_rest_inst(sig_id, mapper) {
		defer_sig_inst = true
	} else {
		inst_sig_id = c.instantiate_signature(sig_id, mapper)
	}
	return c.check_sig_this_and_args_final(call_expr, sig_id, inst_sig_id, defer_sig_inst,
		mapper, args, pre_arg_types, has_rest, report_errors, rs, true)
}

@[noinline]
fn (mut c Checker) try_resolve_signature(call_expr mem.NodeId, sig_id mem.SignatureId, explicit_type_args []mem.TypeId, args []mem.NodeId, pre_arg_types []mem.TypeId, report_errors bool) (mem.SignatureId, mem.TypeId, bool) {
	sig := c.store.get_sig(sig_id)

	// Arity check (before slicing params or type_params)
	has_rest := (sig.flags & sig_has_rest_parameter) != 0
	arg_min_cnt, arg_max_cnt := c.count_expanded_args_bounds(args)
	sig_min := c.effective_sig_min_arg_count(sig_id, explicit_type_args, arg_max_cnt)
	if arg_max_cnt < sig_min {
		if report_errors {
			return c.report_sig_too_few_args_error(call_expr, sig_id, sig_min, arg_max_cnt)
		}
		return sig_id, mem.nil_type_id, false
	}
	if !has_rest && arg_min_cnt > int(sig.params_len) {
		if report_errors {
			return c.report_sig_too_many_args_error(call_expr, sig_id, explicit_type_args,
				int(sig.params_len), args, arg_min_cnt)
		}
		return sig_id, mem.nil_type_id, false
	}

	type_params := if sig.type_params_len > 0 {
		c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
	} else {
		empty_view[mem.TypeId]()
	}
	mut min_type_args := type_params.len
	for min_type_args > 0 && c.store.get(type_params[min_type_args - 1]).type1 != mem.nil_type_id {
		min_type_args--
	}
	if explicit_type_args.len > 0
		&& (explicit_type_args.len < min_type_args || explicit_type_args.len > type_params.len) {
		if report_errors {
			return c.report_sig_type_arg_count_error(call_expr, sig_id, min_type_args,
				type_params.len, explicit_type_args.len)
		}
		return sig_id, mem.nil_type_id, false
	}

	if !report_errors && pre_arg_types.len == args.len {
		for i, arg in args {
			if c.sf.kind(arg) == .spread_element {
				break
			}
			if pre_arg_types[i] == mem.nil_type_id {
				continue
			}
			p_ty := c.get_param_type_for_sig_id_arg(sig_id, i, has_rest)
			if p_ty != mem.nil_type_id
				&& (type_params.len == 0 || (c.store.get_tp_var_bits(p_ty) & 12) == 4) {
				ok_pre := if c.in_strict_overload_pass
					&& (c.store.flags(pre_arg_types[i]) & tf_any) != 0 {
					c.is_type_strict_subtype_of(pre_arg_types[i], p_ty)
				} else {
					c.is_type_assignable_to(pre_arg_types[i], p_ty)
				}
				if !ok_pre {
					return sig_id, mem.nil_type_id, false
				}
			}
		}
	}

	if type_params.len > 0 {
		if explicit_type_args.len > 0 {
			return c.resolve_sig_explicit_targs(call_expr, sig_id, type_params, explicit_type_args,
				args, pre_arg_types, has_rest, report_errors)
		}
		return c.resolve_sig_inferred_targs(call_expr, sig_id, sig.params_len, type_params,
			args, pre_arg_types, has_rest, report_errors)
	}

	empty_rs := SigResolveBuffers{}
	return c.check_sig_this_and_args_final(call_expr, sig_id, sig_id, false, nil_mapper_id,
		args, pre_arg_types, has_rest, report_errors, &empty_rs, false)
}

@[noinline]
fn (mut c Checker) has_tuple_rest_inst(sig_id mem.SignatureId, mapper MapperId) bool {
	sig := c.store.get_sig(sig_id)
	if (sig.flags & sig_has_rest_parameter) == 0 || sig.params_len == 0 {
		return false
	}
	for pi in 0 .. sig.params_len {
		p := c.store.sig_param_at(sig.params_start + pi)
		if !p.is_rest {
			continue
		}
		raw_pt := c.get_sig_param_type_raw(sig_id, pi)
		pt_kind := c.store.kind(raw_pt)
		if pt_kind == .tuple {
			return true
		}
		if pt_kind == .type_parameter
			&& c.store.kind(c.store.map_type_param(mapper, raw_pt)) == .tuple {
			return true
		}
	}
	return false
}

fn (c &Checker) param_uses_const_type_param(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	if c.store.kind(p_ty) == .type_parameter {
		for tp in type_params {
			if tp == p_ty && (c.store.get(tp).extra_u8 & 2) != 0 {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) object_param_prefers_literal_inference(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	if p_ty == mem.nil_type_id || type_params.len == 0 {
		return false
	}
	visited := [32]mem.TypeId{}
	return c.object_param_prefers_literal_inference_depth(p_ty, type_params, 0, unsafe { &visited[0] },
		0)
}

fn (mut c Checker) object_param_prefers_literal_inference_depth(p_ty mem.TypeId, type_params []mem.TypeId, depth int, visited &mem.TypeId, visited_len int) bool {
	if p_ty == mem.nil_type_id || depth > 4 || visited_len >= 32 {
		return false
	}
	eff := c.unwrap_noinfer_type(p_ty)
	d := c.store.get(eff)
	if (d.flags & (tf_union | tf_intersection)) == 0
		&& (d.flags & (tf_primitive | tf_literal | tf_enum_literal | tf_void | tf_undefined | tf_null | tf_never | tf_any | tf_unknown | tf_non_primitive)) != 0 {
		return false
	}
	if (c.store.get_tp_var_bits(eff) & 3) == 1 {
		return false
	}
	if !c.type_contains_type_parameter(eff) && !c.type_has_actual_type_parameter(eff) {
		return false
	}
	for vi in 0 .. visited_len {
		if unsafe { visited[vi] } == eff {
			return false
		}
	}
	unsafe {
		mut v_arr := &mem.TypeId(visited)
		v_arr[visited_len] = eff
	}
	next_vlen := visited_len + 1
	if d.kind == .type_parameter {
		if (d.extra_u8 & 2) != 0 {
			return true
		}
		con := c.get_constraint_of_type_parameter(eff)
		if con != mem.nil_type_id && con != eff {
			if c.object_param_prefers_literal_inference_depth(con, type_params, depth + 1,
				visited, next_vlen) {
				return true
			}
			if (c.store.kind(con) in [.mapped, .conditional, .type_reference])
				&& c.type_contains_type_parameter(con) {
				return true
			}
			if c.object_constraint_has_literal_prop(con, 0) {
				return true
			}
		}
		return false
	}
	if d.kind == .mapped {
		if d.type1 != mem.nil_type_id
			&& ((c.store.flags(d.type1) & (tf_literal | tf_string_literal | tf_number_literal | tf_boolean_literal)) != 0
				|| c.param_prefers_literal_inference(d.type1, type_params)
				|| c.object_param_prefers_literal_inference_depth(d.type1, type_params,
					depth + 1, visited, next_vlen)) {
			return true
		}
	}
	if (d.flags & tf_union) != 0 {
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if (c.store.flags(m) & (tf_undefined | tf_null)) != 0 {
				continue
			}
			if c.object_param_prefers_literal_inference_depth(m, type_params, depth + 1,
				visited, next_vlen) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_intersection) != 0 {
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if c.object_param_prefers_literal_inference_depth(m, type_params, depth + 1,
				visited, next_vlen) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_structured_type) == 0 && d.kind != .mapped {
		return false
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		return false
	}
	if c.store.get_members(eff) == none
		&& ((d.kind == .type_reference && d.type0 != mem.nil_type_id
			&& (c.store.get(d.type0).object_flags & of_alias_target) == 0)
			|| (d.kind == .object && (d.object_flags & of_instantiated) != 0
				&& d.type0 != mem.nil_type_id))
		&& !c.resolving_members.contains(u64(eff))
		&& !c.resolving_members.contains(u64(d.type0)) {
		base_rm := c.resolve_structured_type_members(d.type0)
		if base_rm.props_len > 64 {
			return false
		}
		mut saw_fb := false
		for i in 0 .. base_rm.props_len {
			p0 := c.store.prop_at(base_rm.props_start + i)
			if p0.is_method()
				|| (c.store.get(p0.prop_type).object_flags & of_single_signature_type) != 0 {
				continue
			}
			lres := c.try_get_property_of_type_lazy(eff, p0.name_atom)
			if lres.status == .fallback {
				saw_fb = true
				break
			}
			if lres.status == .found {
				pf := c.store.flags(lres.prop.prop_type)
				if (pf & (tf_union | tf_intersection)) == 0
					&& (pf & (tf_primitive | tf_literal | tf_enum_literal | tf_void | tf_undefined | tf_null | tf_never | tf_any | tf_unknown | tf_non_primitive)) != 0 {
					continue
				}
				if c.param_prefers_literal_inference(lres.prop.prop_type, type_params)
					|| c.object_param_prefers_literal_inference_depth(lres.prop.prop_type,
						type_params, depth + 1, visited, next_vlen) {
					return true
				}
			}
		}
		if !saw_fb {
			return false
		}
	}
	rm := c.resolve_structured_type_members(eff)
	if rm.props_len > 64 {
		return false
	}
	for i in 0 .. rm.props_len {
		p := c.store.prop_at(rm.props_start + i)
		pf := c.store.flags(p.prop_type)
		if (pf & (tf_union | tf_intersection)) == 0
			&& (pf & (tf_primitive | tf_literal | tf_enum_literal | tf_void | tf_undefined | tf_null | tf_never | tf_any | tf_unknown | tf_non_primitive)) != 0 {
			continue
		}
		if c.param_prefers_literal_inference(p.prop_type, type_params)
			|| c.object_param_prefers_literal_inference_depth(p.prop_type, type_params,
				depth + 1, visited, next_vlen) {
			return true
		}
	}
	return false
}

fn (c &Checker) type_contains_param_in_list(t mem.TypeId, type_params []mem.TypeId, depth int) bool {
	if t == mem.nil_type_id || depth > 4 {
		return false
	}
	d := c.store.get(t)
	if d.kind == .type_parameter {
		for tp in type_params {
			if tp == t {
				return true
			}
		}
		return false
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 {
		for i in 0 .. d.scalar1 {
			if c.type_contains_param_in_list(c.store.type_list_at(d.scalar0 + i), type_params,
				depth + 1) {
				return true
			}
		}
		return false
	}
	if d.type0 != mem.nil_type_id && c.type_contains_param_in_list(d.type0, type_params, depth + 1) {
		return true
	}
	if d.type1 != mem.nil_type_id && c.type_contains_param_in_list(d.type1, type_params, depth + 1) {
		return true
	}
	return false
}

fn (mut c Checker) param_prefers_literal_inference(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	return c.param_prefers_literal_inference_depth(p_ty, type_params, 0)
}

fn (mut c Checker) param_prefers_literal_inference_depth(p_ty mem.TypeId, type_params []mem.TypeId, depth int) bool {
	if p_ty == mem.nil_type_id || depth > 4 {
		return false
	}
	eff := c.unwrap_noinfer_type(p_ty)
	d := c.store.get(eff)
	if d.kind == .type_parameter {
		for tp in type_params {
			if tp == eff {
				con := c.get_constraint_of_type_parameter(tp)
				if con != mem.nil_type_id {
					return c.constraint_prefers_literal_inference(con, 0)
				}
				return false
			}
		}
		return false
	}
	if d.kind == .index {
		return c.type_contains_param_in_list(d.type0, type_params, 0)
	}
	if d.kind == .conditional {
		sim := c.simplify_infer_target_type(eff, 0)
		if sim != mem.nil_type_id && sim != eff {
			return c.param_prefers_literal_inference_depth(sim, type_params, depth + 1)
		}
		return c.param_prefers_literal_inference_depth(d.type0, type_params, depth + 1)
			|| c.cond_branch_prefers_literal_inference(d, true, type_params, depth + 1)
			|| c.cond_branch_prefers_literal_inference(d, false, type_params, depth + 1)
	}
	if d.kind == .indexed_access {
		sim := c.simplify_infer_target_type(eff, 0)
		if sim != mem.nil_type_id && sim != eff {
			return c.param_prefers_literal_inference_depth(sim, type_params, depth + 1)
		}
		return c.param_prefers_literal_inference_depth(d.type0, type_params, depth + 1)
			|| c.param_prefers_literal_inference_depth(d.type1, type_params, depth + 1)
	}
	if d.kind == .type_reference && d.type0 != mem.nil_type_id
		&& (c.store.get(d.type0).object_flags & of_alias_target) != 0 {
		sim := c.simplify_infer_target_type(eff, 0)
		if sim != mem.nil_type_id && sim != eff {
			return c.param_prefers_literal_inference_depth(sim, type_params, depth + 1)
		}
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 {
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if c.param_prefers_literal_inference_depth(m, type_params, depth + 1) {
				return true
			}
		}
		return false
	}
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.param_prefers_literal_inference_depth(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				type_params, depth + 1) {
				return true
			}
		}
		return false
	}
	if c.is_array_type(eff) {
		return c.param_prefers_literal_inference_depth(c.get_element_type_of_array_type(eff),
			type_params, depth + 1)
	}
	return false
}

fn (mut c Checker) param_prefers_nested_tuple_elements(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	return c.param_prefers_nested_tuple_elements_depth(p_ty, type_params, 0)
}

fn (mut c Checker) param_prefers_nested_tuple_elements_depth(p_ty mem.TypeId, type_params []mem.TypeId, depth int) bool {
	if p_ty == mem.nil_type_id || depth > 4 {
		return false
	}
	eff := c.unwrap_noinfer_type(p_ty)
	ed := c.store.get(eff)
	if (ed.flags & tf_union) != 0 {
		for i in 0 .. ed.scalar1 {
			m := c.store.type_list_at(ed.scalar0 + i)
			if (c.store.flags(m) & (tf_undefined | tf_null | tf_void | tf_never)) != 0 {
				continue
			}
			if c.param_prefers_nested_tuple_elements_depth(m, type_params, depth + 1) {
				return true
			}
		}
		return false
	}
	if ed.kind == .type_reference && ed.scalar1 >= 1 {
		elem := c.store.type_list_at(ed.scalar0)
		if c.store.kind(elem) == .tuple {
			return true
		}
		if c.store.kind(elem) == .type_parameter && arr_contains_type_id(type_params, elem) {
			con := c.get_base_constraint_of_type(elem)
			if con != mem.nil_type_id && con != elem && c.type_has_tuple_constraint(con, 0) {
				return true
			}
		}
		if (c.store.flags(elem) & tf_union) != 0 {
			ed2 := c.store.get(elem)
			for j in 0 .. ed2.scalar1 {
				em := c.store.type_list_at(ed2.scalar0 + j)
				if c.store.kind(em) == .tuple {
					return true
				}
				if c.store.kind(em) == .type_parameter && arr_contains_type_id(type_params, em) {
					con := c.get_base_constraint_of_type(em)
					if con != mem.nil_type_id && con != em && c.type_has_tuple_constraint(con, 0) {
						return true
					}
				}
			}
		}
	}
	return false
}

fn (mut c Checker) check_array_literal_of_tuples(node mem.NodeId, preserve_literals bool) mem.TypeId {
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(node))
	if elems.len == 0 {
		return c.create_array_type(c.store.never_type, false)
	}
	if elems.len <= 16 {
		mut s_tys := [16]mem.TypeId{}
		for ei, el in elems {
			eu := binder.skip_parentheses(c.sf, el)
			s_tys[ei] = if c.sf.kind(eu) == .array_literal_expression {
				c.check_array_literal_as_tuple(eu, preserve_literals)
			} else if c.sf.kind(el) == .spread_element {
				c.get_iterated_type(c.check_expression(c.sf.tree.expression_of(el)))
			} else {
				c.check_expression(el)
			}
		}
		bct := c.get_best_common_type(ptr_view(unsafe { &s_tys[0] }, elems.len))
		return c.create_array_type(bct, false)
	}
	mut elem_tys := []mem.TypeId{cap: elems.len}
	for el in elems {
		eu := binder.skip_parentheses(c.sf, el)
		if c.sf.kind(eu) == .array_literal_expression {
			elem_tys << c.check_array_literal_as_tuple(eu, preserve_literals)
		} else if c.sf.kind(el) == .spread_element {
			sp := c.check_expression(c.sf.tree.expression_of(el))
			elem_tys << c.get_iterated_type(sp)
		} else {
			elem_tys << c.check_expression(el)
		}
	}
	bct := c.get_best_common_type(elem_tys)
	unsafe {
		elem_tys.free()
	}
	return c.create_array_type(bct, false)
}

fn (mut c Checker) param_prefers_tuple_inference(p_ty mem.TypeId, type_params []mem.TypeId) bool {
	if p_ty == mem.nil_type_id || type_params.len == 0 {
		return false
	}
	pd := c.store.get(p_ty)
	if pd.kind == .type_parameter && arr_contains_type_id(type_params, p_ty) {
		con := c.get_base_constraint_of_type(p_ty)
		if con != mem.nil_type_id && con != p_ty {
			return c.type_has_tuple_constraint(con, 0)
		}
		return false
	}
	if (pd.flags & tf_union) != 0 {
		for i in 0 .. pd.scalar1 {
			m := c.store.type_list_at(pd.scalar0 + i)
			if c.param_prefers_tuple_inference(m, type_params) {
				return true
			}
		}
	} else if (pd.flags & tf_intersection) != 0 {
		for i in 0 .. pd.scalar1 {
			m := c.store.type_list_at(pd.scalar0 + i)
			if c.store.kind(m) == .tuple || c.param_prefers_tuple_inference(m, type_params) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) type_has_tuple_constraint(con mem.TypeId, depth int) bool {
	if depth > 4 || con == mem.nil_type_id {
		return false
	}
	d := c.store.get(con)
	if d.kind == .tuple {
		return true
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 {
		for i in 0 .. d.scalar1 {
			if c.type_has_tuple_constraint(c.store.type_list_at(d.scalar0 + i), depth + 1) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) constraint_prefers_literal_inference(con mem.TypeId, depth int) bool {
	if depth > 4 || con == mem.nil_type_id {
		return false
	}
	f := c.store.flags(con)
	if (f & (tf_string | tf_number | tf_boolean | tf_big_int | tf_es_symbol | tf_string_literal | tf_number_literal | tf_boolean_literal | tf_index)) != 0 {
		return true
	}
	if (f & tf_union) != 0 {
		for m in c.get_union_members(con) {
			if c.constraint_prefers_literal_inference(m, depth + 1) {
				return true
			}
		}
		return false
	}
	d := c.store.get(con)
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.constraint_prefers_literal_inference(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				depth + 1) {
				return true
			}
		}
	}
	if c.is_array_type(con) {
		return c.constraint_prefers_literal_inference(c.get_element_type_of_array_type(con),
			depth + 1)
	}
	return false
}

fn (c &Checker) count_expanded_args(args []mem.NodeId) int {
	mut n := 0
	for arg in args {
		if c.sf.kind(arg) == .spread_element {
			// Conservative: a spread satisfies variadic args
			n += 1
		} else {
			n++
		}
	}
	return n
}

fn (c &Checker) find_tuple_in_spread_type(ty mem.TypeId) mem.TypeId {
	if ty == mem.nil_type_id {
		return mem.nil_type_id
	}
	d := c.store.get(ty)
	if d.kind == .tuple {
		return ty
	}
	if (d.flags & tf_intersection) != 0 {
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if c.store.kind(m) == .tuple {
				return m
			}
		}
	}
	return mem.nil_type_id
}

fn (mut c Checker) count_expanded_args_bounds(args []mem.NodeId) (int, int) {
	mut has_spread := false
	for arg in args {
		if arg != mem.nil_node_id && c.sf.kind(arg) == .spread_element {
			has_spread = true
			break
		}
	}
	if !has_spread {
		return args.len, args.len
	}
	mut min_n := 0
	mut max_n := 0
	mut has_unbounded := false
	for arg in args {
		if arg == mem.nil_node_id || c.sf.kind(arg) != .spread_element {
			min_n++
			if !has_unbounded {
				max_n++
			}
			continue
		}
		sp_expr := c.sf.tree.expression_of(arg)
		sp_ty := c.check_expression(sp_expr)
		sp_tup := c.find_tuple_in_spread_type(sp_ty)
		if sp_tup != mem.nil_type_id {
			td := c.store.get(sp_tup)
			mut t_min := 0
			mut t_max := 0
			mut t_unbounded := false
			for ei in u32(0) .. td.scalar1 {
				te := c.store.tuple_elem_at(td.scalar0 + ei)
				if te.is_rest {
					t_unbounded = true
				} else if te.is_optional {
					if !t_unbounded {
						t_max++
					}
				} else {
					t_min++
					if !t_unbounded {
						t_max++
					}
				}
			}
			min_n += t_min
			if t_unbounded {
				has_unbounded = true
			} else if !has_unbounded {
				max_n += t_max
			}
		} else {
			has_unbounded = true
		}
	}
	if has_unbounded {
		return min_n, 1000000
	}
	return min_n, max_n
}

fn (c &Checker) type_contains_never_simple(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 5 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & tf_never) != 0 {
		return true
	}
	match d.kind {
		.union, .intersection {
			for i in 0 .. d.scalar1 {
				if c.type_contains_never_simple(c.store.type_list_at(d.scalar0 + i),
					depth + 1) {
					return true
				}
			}
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				te := c.store.tuple_elem_at(d.scalar0 + i)
				if c.type_contains_never_simple(te.element_type, depth + 1) {
					return true
				}
			}
		}
		else {}
	}
	return false
}

fn (mut c Checker) collect_free_tps_in_type(ty mem.TypeId, mut out []mem.TypeId, mut seen []mem.TypeId, depth int) {
	if ty == mem.nil_type_id || depth > 8 || seen.len >= 64 || !c.type_contains_type_parameter(ty) {
		return
	}
	for s in seen {
		if s == ty {
			return
		}
	}
	seen << ty
	d := c.store.get(ty)
	if d.kind == .type_parameter {
		for o in out {
			if o == ty {
				return
			}
		}
		out << ty
		return
	}
	match d.kind {
		.union, .intersection, .template_literal {
			for i in 0 .. d.scalar1 {
				c.collect_free_tps_in_type(c.store.type_list_at(d.scalar0 + i), mut out,
					mut seen, depth + 1)
			}
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				c.collect_free_tps_in_type(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					mut out, mut seen, depth + 1)
			}
		}
		.type_reference {
			if d.type0 != mem.nil_type_id {
				c.collect_free_tps_in_type(d.type0, mut out, mut seen, depth + 1)
			}
			for i in 0 .. d.scalar1 {
				c.collect_free_tps_in_type(c.store.type_list_at(d.scalar0 + i), mut out,
					mut seen, depth + 1)
			}
		}
		.indexed_access, .conditional, .mapped, .substitution {
			if d.type0 != mem.nil_type_id {
				c.collect_free_tps_in_type(d.type0, mut out, mut seen, depth + 1)
			}
			if d.type1 != mem.nil_type_id {
				c.collect_free_tps_in_type(d.type1, mut out, mut seen, depth + 1)
			}
			if d.kind == .conditional {
				c.cond_branch_collect_free_tps(d, true, mut out, mut seen, depth + 1)
				c.cond_branch_collect_free_tps(d, false, mut out, mut seen, depth + 1)
			}
		}
		.object {
			if !c.resolving_members.contains(u64(ty)) {
				rm := c.resolve_structured_type_members(ty)
				for pi in 0 .. rm.props_len {
					p := c.store.prop_at(rm.props_start + pi)
					c.collect_free_tps_in_type(p.prop_type, mut out, mut seen, depth + 1)
				}
				for ci in 0 .. rm.call_sigs_len {
					cs_id := c.store.sig_list_at(rm.call_sigs_start + ci)
					cs := c.store.get_sig(cs_id)
					for pj in 0 .. cs.params_len {
						c.collect_free_tps_in_type(c.store.sig_param_at(cs.params_start + pj).param_type,
							mut out, mut seen, depth + 1)
					}
					c.collect_free_tps_in_type(c.get_sig_ret_type(cs_id), mut out, mut seen,
						depth + 1)
				}
				for ci in 0 .. rm.ctor_sigs_len {
					cs_id := c.store.sig_list_at(rm.ctor_sigs_start + ci)
					cs := c.store.get_sig(cs_id)
					for pj in 0 .. cs.params_len {
						c.collect_free_tps_in_type(c.store.sig_param_at(cs.params_start + pj).param_type,
							mut out, mut seen, depth + 1)
					}
					c.collect_free_tps_in_type(c.get_sig_ret_type(cs_id), mut out, mut seen,
						depth + 1)
				}
			}
		}
		else {}
	}
}

@[noinline]
fn (mut c Checker) resolve_deferred_conditional_for_sig(ty mem.TypeId, depth int) mem.TypeId {
	if depth > 6 || ty == mem.nil_type_id {
		return ty
	}
	mut cur := ty
	for _ in 0 .. 6 {
		d := c.store.get(cur)
		if d.kind == .type_reference && d.type0 != mem.nil_type_id
			&& (c.store.get(d.type0).object_flags & of_alias_target) != 0 {
			next := c.expand_deferred_alias_type_ref(cur)
			if next != cur && next != mem.nil_type_id {
				cur = next
				continue
			}
			break
		}
		if d.kind != .conditional {
			break
		}
		simp := c.get_simplified_conditional_type(cur)
		if simp != cur && simp != mem.nil_type_id {
			cur = simp
			continue
		}
		if !c.object_could_contain_type_vars(d.type1) {
			ck_k := c.store.kind(d.type0)
			if ck_k !in [.type_parameter, .indexed_access, .conditional, .substitution]
				&& c.is_type_assignable_to(d.type0, d.type1) {
				next := c.cond_true_type(cur)
				if next != mem.nil_type_id {
					cur = next
					continue
				}
				break
			}
			if !c.type_contains_never_simple(d.type1, 0) {
				mut ftps := []mem.TypeId{cap: 4}
				mut seen := []mem.TypeId{cap: 16}
				c.collect_free_tps_in_type(d.type0, mut ftps, mut seen, 0)
				if ftps.len > 0 {
					mut anys := []mem.TypeId{len: ftps.len, init: c.store.any_type}
					pm := c.store.create_type_mapper(ftps, anys)
					perm_ck := c.instantiate_type(d.type0, pm)
					unsafe {
						anys.free()
					}
					if perm_ck != mem.nil_type_id && !c.is_type_assignable_to(perm_ck, d.type1) {
						unsafe {
							ftps.free()
							seen.free()
						}
						next := c.cond_false_type(cur)
						if next != mem.nil_type_id {
							cur = next
							continue
						}
						break
					}
				}
				unsafe {
					ftps.free()
					seen.free()
				}
			}
		}
		break
	}
	return cur
}

@[noinline]
fn (mut c Checker) resolve_deferred_callee_type_for_call(ty mem.TypeId, depth int) mem.TypeId {
	if depth > 4 || ty == mem.nil_type_id {
		return ty
	}
	mut cur := ty
	d0 := c.store.get(cur)
	if d0.kind == .conditional
		|| (d0.kind == .type_reference && d0.type0 != mem.nil_type_id
			&& (c.store.get(d0.type0).object_flags & of_alias_target) != 0)
		|| (d0.kind == .interface && (d0.object_flags & of_alias_target) != 0) {
		resolved := c.resolve_deferred_conditional_for_sig(cur, depth)
		if resolved != cur && resolved != mem.nil_type_id {
			cur = resolved
		}
	}
	d := c.store.get(cur)
	if (d.flags & tf_intersection) != 0 && d.scalar1 > 0 && d.scalar1 <= 16 {
		mut out_m := [16]mem.TypeId{}
		mut changed := false
		for mi in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + mi)
			rm := c.resolve_deferred_callee_type_for_call(m, depth + 1)
			if rm != m && rm != mem.nil_type_id {
				out_m[mi] = rm
				changed = true
			} else {
				out_m[mi] = m
			}
		}
		if changed {
			return c.get_intersection_type(ptr_view(unsafe { &out_m[0] }, int(d.scalar1)))
		}
	}
	return cur
}

fn (mut c Checker) unwrap_rest_param_type_for_arg(rest_ty mem.TypeId, offset int) mem.TypeId {
	mut cur := c.unwrap_noinfer_type(rest_ty)
	for _ in 0 .. 4 {
		d := c.store.get(cur)
		if d.kind == .conditional {
			next := c.resolve_deferred_conditional_for_sig(cur, 0)
			if next != cur && next != mem.nil_type_id {
				cur = next
				continue
			}
		} else if d.kind == .indexed_access {
			next := c.get_simplified_type(cur, false)
			if next != cur && next != mem.nil_type_id {
				cur = next
				continue
			}
		} else if d.kind == .type_reference && d.type0 != mem.nil_type_id
			&& (c.store.get(d.type0).object_flags & of_alias_target) != 0 {
			next := c.expand_deferred_alias_type_ref(cur)
			if next != cur && next != mem.nil_type_id {
				cur = next
				continue
			}
		}
		break
	}
	return c.unwrap_rest_param_element_type(cur, offset)
}

fn (mut c Checker) get_param_type_for_sig_id_arg(sig_id mem.SignatureId, idx int, has_rest bool) mem.TypeId {
	sig := c.store.get_sig(sig_id)
	plen := int(sig.params_len)
	if idx < plen {
		p := c.store.sig_param_at(sig.params_start + u32(idx))
		pt := c.get_sig_param_type_raw(sig_id, u32(idx))
		if p.is_rest {
			return c.unwrap_rest_param_type_for_arg(pt, 0)
		}
		mut ty := pt
		if p.is_optional && c.strict_null_checks() {
			ty = c.get_optional_type(ty, true)
		}
		return ty
	}
	if has_rest && plen > 0 {
		last_pt := c.get_sig_param_type_raw(sig_id, u32(plen - 1))
		return c.unwrap_rest_param_type_for_arg(last_pt, idx - (plen - 1))
	}
	return mem.nil_type_id
}

fn (c &Checker) get_param_type_for_arg(params []SignatureParam, idx int, has_rest bool) mem.TypeId {
	if idx < params.len {
		p := params[idx]
		if p.is_rest {
			return c.get_element_type_of_array_type(p.param_type)
		}
		mut ty := p.param_type
		if p.is_optional && c.strict_null_checks() {
			ty = c.get_optional_type(ty, true)
		}
		return ty
	}
	if has_rest && params.len > 0 {
		last := params[params.len - 1]
		return c.get_element_type_of_array_type(last.param_type)
	}
	return mem.nil_type_id
}

fn (mut c Checker) infer_non_sensitive_object_props(mut ctx InferenceContext, obj_expr mem.NodeId, target_ty mem.TypeId) {
	if obj_expr == mem.nil_node_id || target_ty == mem.nil_type_id
		|| c.store.kind(target_ty) == .type_parameter {
		return
	}
	props_id := c.sf.tree.properties_of(obj_expr)
	n := c.sf.tree.list_len(props_id)
	for i in 0 .. n {
		p := c.sf.tree.list_at(props_id, i)
		if c.sf.kind(p) != .property_assignment {
			continue
		}
		pval := c.sf.tree.initializer_of(p)
		if pval == mem.nil_node_id || c.is_context_sensitive_expr(pval) {
			continue
		}
		pname := c.sf.tree.name_of(p)
		natom := c.resolve_object_prop_name_atom(pname)
		if natom == mem.empty_atom_id {
			continue
		}
		ctx_prop_ty := c.get_type_of_property_of_contextual_type_atom(target_ty, natom)
		if ctx_prop_ty == mem.nil_type_id || !c.ctx_has_type_param(mut ctx, ctx_prop_ty) {
			continue
		}
		if c.sf.kind(binder.skip_parentheses(c.sf, pval)) == .call_expression
			&& c.is_callable_param_type(ctx_prop_ty) {
			continue
		}
		pval_ty := c.check_expression_for_call(pval, mem.nil_type_id, false)
		if c.is_callable_param_type(ctx_prop_ty) && c.has_generic_call_signature(pval_ty) {
			continue
		}
		ctx.skip_identical = false
		c.infer_types(mut ctx, pval_ty, ctx_prop_ty, false, 0)
		ctx.skip_identical = true
	}
}

fn (mut c Checker) check_expression_for_call(expr mem.NodeId, contextual mem.TypeId, report bool) mem.TypeId {
	prev_sup := c.suppress_errors
	prev_hit := c.suppressed_diag_hit
	if !report {
		c.suppress_errors = true
		c.suppressed_diag_hit = false
	}
	res := if contextual != mem.nil_type_id {
		c.check_expression_with_contextual_type(expr, contextual)
	} else {
		c.check_expression(expr)
	}
	if !report {
		c.suppress_errors = prev_sup
		c.suppressed_diag_hit = prev_hit || c.suppressed_diag_hit
	}
	return res
}

fn (mut c Checker) has_generic_call_signature(ty mem.TypeId) bool {
	if ty == mem.nil_type_id || (c.store.flags(ty) & tf_object) == 0 {
		return false
	}
	for sid in c.get_call_signatures_of_type(ty) {
		if c.store.get_sig(sid).type_params_len > 0 {
			return true
		}
	}
	return false
}

fn (mut c Checker) infer_rest_tuple_arg(mut ctx InferenceContext, sig_id mem.SignatureId, type_params []mem.TypeId, args []mem.NodeId, pass1_args []mem.TypeId, pass2_args []mem.TypeId) {
	sig := c.store.get_sig(sig_id)
	if (sig.flags & sig_has_rest_parameter) == 0 || sig.params_len == 0 {
		return
	}
	rest_idx := int(sig.params_len) - 1
	rest_p_ty := c.unwrap_noinfer_type(c.get_sig_param_type_raw(sig_id, u32(rest_idx)))
	rest_d := c.store.get(rest_p_ty)
	if (rest_d.kind != .type_parameter && rest_d.kind != .tuple)
		|| !c.ctx_has_type_param(mut ctx, rest_p_ty) {
		return
	}
	mut rest_elems := []TupleElementInfo{}
	for i := rest_idx; i < args.len; i++ {
		arg := args[i]
		if arg == mem.nil_node_id {
			continue
		}
		if c.sf.kind(arg) == .spread_element {
			sp_ty := c.check_expression(c.sf.tree.expression_of(arg))
			spd := c.store.get(sp_ty)
			if spd.kind == .tuple {
				for ti in 0 .. int(spd.scalar1) {
					rest_elems << c.store.tuple_elem_at(spd.scalar0 + u32(ti))
				}
			} else if c.is_array_type(sp_ty) {
				rest_elems << TupleElementInfo{
					flags:        elem_rest
					is_rest:      true
					element_type: c.get_element_type_of_array_type(sp_ty)
				}
			}
			continue
		}
		mut aty := if pass2_args.len == args.len && pass2_args[i] != mem.nil_type_id {
			pass2_args[i]
		} else if pass1_args.len == args.len {
			pass1_args[i]
		} else {
			mem.nil_type_id
		}
		if aty == mem.nil_type_id {
			continue
		}
		rest_elems << TupleElementInfo{
			flags:        elem_required
			element_type: aty
		}
	}
	is_ro := c.param_uses_const_type_param(rest_p_ty, type_params)
		|| c.is_readonly_array_type(c.get_constraint_of_type_parameter(rest_p_ty))
	rest_tup := c.store.create_tuple_type(rest_elems, is_ro, mem.nil_type_id)
	unsafe {
		rest_elems.free()
	}
	c.infer_types(mut ctx, rest_tup, rest_p_ty, false, 0)
}

fn (mut c Checker) instantiate_generic_arg_to_contextual_sig(arg_ty mem.TypeId, ctx_fn_ty mem.TypeId) mem.TypeId {
	if arg_ty == mem.nil_type_id || ctx_fn_ty == mem.nil_type_id {
		return arg_ty
	}
	arg_sigs := c.get_call_signatures_of_type(arg_ty)
	ctx_sigs := c.get_call_signatures_of_type(ctx_fn_ty)
	if arg_sigs.len == 0 || ctx_sigs.len == 0 {
		return arg_ty
	}
	csig := c.store.get_sig(ctx_sigs[0])
	if arg_sigs.len > 1 && c.get_sig_ret_type(ctx_sigs[0]) == c.store.wildcard_type {
		return arg_ty
	}
	// Find matching generic signature and infer its type params from ctx_fn_ty's parameter types
	for asig_id in arg_sigs {
		asig := c.store.get_sig(asig_id)
		if asig.type_params_len == 0 {
			continue
		}
		if csig.params_len == 0 || asig.params_len == 0 {
			continue
		}
		asig_has_rest := (asig.flags & sig_has_rest_parameter) != 0
		if arg_sigs.len > 1 && !asig_has_rest && csig.params_len > asig.params_len {
			continue
		}
		tps := c.store.type_list_slice(asig.type_params_start, asig.type_params_len)
		mut ictx, ictx_pooled := c.acquire_inference_context_ptr(tps)
		csig_has_rest := (csig.flags & sig_has_rest_parameter) != 0
			|| c.store.sig_param_at(csig.params_start + csig.params_len - 1).is_rest
		min_p := if csig_has_rest {
			asig.params_len
		} else if asig.params_len < csig.params_len {
			asig.params_len
		} else {
			csig.params_len
		}
		for pi in 0 .. min_p {
			gp_ty := c.get_sig_param_type_raw(asig_id, pi)
			cp_ty := if csig_has_rest {
				c.get_sig_param_type_at(ctx_sigs[0], pi, true)
			} else {
				c.get_sig_param_type_raw(ctx_sigs[0], pi)
			}
			if cp_ty != mem.nil_type_id && (c.store.flags(cp_ty) & tf_unknown) == 0 {
				c.infer_types(mut ictx, cp_ty, gp_ty, false, 0)
			}
		}
		mut has_any_cand := false
		for info in ictx.inferences {
			if info.candidates.len > 0 || info.contra_candidates.len > 0 {
				has_any_cand = true
				break
			}
		}
		if !has_any_cand {
			c.release_inference_context_ptr(mut ictx, ictx_pooled)
			continue
		}
		csig_ret := c.get_sig_ret_type(ctx_sigs[0])
		asig_ret := c.get_sig_ret_type(asig_id)
		if csig_ret != mem.nil_type_id
			&& (c.store.flags(csig_ret) & (tf_unknown | tf_any)) == 0 {
			mut missing := false
			for info in ictx.inferences {
				if info.candidates.len == 0 && info.contra_candidates.len == 0 {
					missing = true
					break
				}
			}
			if missing {
				mut rctx, rctx_pooled := c.acquire_inference_context_ptr(tps)
				c.infer_types(mut rctx, csig_ret, asig_ret, false, 0)
				mut ia := ictx.ensure_arena_ptr()
				for idx in 0 .. ictx.inferences.len {
					if ictx.inferences[idx].candidates.len == 0
						&& ictx.inferences[idx].contra_candidates.len == 0 {
						inf_arena_extend_type_ids(mut ictx.inferences[idx].candidates,
							mut ia, rctx.inferences[idx].candidates)
						inf_arena_extend_type_ids(mut ictx.inferences[idx].contra_candidates,
							mut ia, rctx.inferences[idx].contra_candidates)
					}
				}
				c.release_inference_context_ptr(mut rctx, rctx_pooled)
			}
		}
		mut imapper := nil_mapper_id
		if tps.len <= 8 {
			mut s_inf := [8]mem.TypeId{}
			mut inf_v := ptr_view(unsafe { &s_inf[0] }, tps.len)
			c.fill_inferred_types_into(mut ictx, mut inf_v)
			imapper = ictx.mapper
			c.release_inference_context_ptr(mut ictx, ictx_pooled)
		} else {
			inferred := c.get_inferred_types(mut ictx)
			imapper = ictx.mapper
			c.release_inference_context_ptr(mut ictx, ictx_pooled)
			unsafe {
				inferred.free()
			}
		}
		inst_sig := c.instantiate_signature(asig_id, imapper)
		return c.create_function_type_from_sig(inst_sig)
	}
	return arg_ty
}

fn (mut c Checker) is_callable_param_type(ty mem.TypeId) bool {
	if ty == mem.nil_type_id
		|| (c.store.flags(ty) & (tf_object | tf_intersection | tf_union | tf_conditional)) == 0 {
		return false
	}
	d := c.store.get(ty)
	if d.kind == .conditional {
		eff := c.resolve_deferred_conditional_for_sig(ty, 0)
		if eff != ty && eff != mem.nil_type_id {
			return c.is_callable_param_type(eff)
		}
		return false
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		return true
	}
	if rm := c.store.get_members(ty) {
		return rm.call_sigs_len > 0
	}
	if (d.flags & tf_intersection) != 0 {
		for mi in 0 .. d.scalar1 {
			if c.is_callable_param_type(c.store.type_list_at(d.scalar0 + mi)) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_union) != 0 {
		if d.scalar1 == 0 {
			return false
		}
		for mi in 0 .. d.scalar1 {
			if !c.is_callable_param_type(c.store.type_list_at(d.scalar0 + mi)) {
				return false
			}
		}
		return true
	}
	if d.kind == .type_reference && c.is_array_type(ty) {
		return false
	}
	if ((d.kind == .type_reference && d.type0 != mem.nil_type_id
		&& (c.store.get(d.type0).object_flags & of_alias_target) == 0)
		|| (d.kind == .object && (d.object_flags & of_instantiated) != 0
			&& d.type0 != mem.nil_type_id))
		&& !c.resolving_members.contains(u64(ty))
		&& !c.resolving_members.contains(u64(d.type0)) {
		base_rm := c.resolve_structured_type_members(d.type0)
		return base_rm.call_sigs_len > 0
			|| (c.function_sym_gid != nil_global_symbol_id
				&& (ty == c.global_function_ty || d.symbol == c.function_sym_gid
					|| c.store.get(d.type0).symbol == c.function_sym_gid))
	}
	return c.get_call_signatures_of_type(ty).len > 0
}

fn (mut c Checker) same_callable_param_types(a mem.TypeId, b mem.TypeId) bool {
	if a == mem.nil_type_id || b == mem.nil_type_id {
		return false
	}
	if a == b {
		return true
	}
	na := c.get_non_nullable_type(a)
	nb := c.get_non_nullable_type(b)
	if na == nb {
		return true
	}
	sa := c.get_call_signatures_of_type(na)
	sb := c.get_call_signatures_of_type(nb)
	if sa.len == 0 || sb.len == 0 {
		return false
	}
	s0 := c.store.get_sig(sa[0])
	s1 := c.store.get_sig(sb[0])
	if s0.params_len != s1.params_len {
		return false
	}
	for i in 0 .. int(s0.params_len) {
		if c.get_sig_param_type_raw(sa[0], u32(i)) != c.get_sig_param_type_raw(sb[0], u32(i)) {
			return false
		}
	}
	return true
}

fn (mut c Checker) same_callable_param_types_for_node(a mem.TypeId, b mem.TypeId, fn_node mem.NodeId) bool {
	if a == mem.nil_type_id || b == mem.nil_type_id {
		return false
	}
	if a == b {
		return true
	}
	fk := c.sf.kind(fn_node)
	if fk != .arrow_function && fk != .function_expression {
		return c.same_callable_param_types(a, b)
	}
	na := c.get_non_nullable_type(a)
	nb := c.get_non_nullable_type(b)
	if na == nb {
		return true
	}
	sa := c.get_call_signatures_of_type(na)
	sb := c.get_call_signatures_of_type(nb)
	if sa.len == 0 || sb.len == 0 {
		return false
	}
	p_len := c.sf.tree.list_len(c.sf.tree.parameters_of(fn_node))
	if p_len == 0 {
		return true
	}
	s0 := c.store.get_sig(sa[0])
	s1 := c.store.get_sig(sb[0])
	limit := if p_len < int(s0.params_len) && p_len < int(s1.params_len) {
		p_len
	} else {
		if s0.params_len != s1.params_len {
			return false
		}
		int(s0.params_len)
	}
	for i in 0 .. limit {
		if c.get_sig_param_type_raw(sa[0], u32(i)) != c.get_sig_param_type_raw(sb[0], u32(i)) {
			return false
		}
	}
	return true
}

fn (mut c Checker) type_can_accept_callable(ty mem.TypeId) bool {
	return c.type_can_accept_callable_depth(ty, 0)
}

fn (mut c Checker) type_can_accept_callable_depth(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 4 {
		return true
	}
	d := c.store.get(ty)
	if (d.flags & (tf_any | tf_unknown | tf_never | tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution | tf_non_primitive)) != 0 {
		return true
	}
	if d.kind in [.type_parameter, .indexed_access, .conditional, .substitution] {
		return true
	}
	if (d.flags & (tf_primitive | tf_literal | tf_enum_literal | tf_void | tf_undefined | tf_null)) != 0 {
		return false
	}
	if (d.flags & tf_union) != 0 {
		for i in 0 .. d.scalar1 {
			if c.type_can_accept_callable_depth(c.store.type_list_at(d.scalar0 + i), depth + 1) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_intersection) != 0 {
		if rm := c.store.get_members(ty) {
			if rm.call_sigs_len > 0 {
				return true
			}
		}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			md := c.store.get(m)
			if (md.flags & (tf_primitive | tf_literal | tf_enum_literal | tf_void | tf_undefined | tf_null)) != 0
				|| md.kind == .tuple || c.is_array_type(m) {
				return false
			}
			if (md.object_flags & of_single_signature_type) != 0 {
				return true
			}
			if rm_m := c.store.get_members(m) {
				if rm_m.call_sigs_len > 0 {
					return true
				}
			}
		}
		for i in 0 .. d.scalar1 {
			if !c.type_can_accept_callable_depth(c.store.type_list_at(d.scalar0 + i), depth + 1) {
				return false
			}
		}
		return true
	}
	if d.kind == .tuple || c.is_array_type(ty) {
		return false
	}
	if (d.flags & tf_object) != 0 {
		if (d.object_flags & of_single_signature_type) != 0 {
			return true
		}
		if d.symbol_id() != 0 {
			sname := c.env.symbol_name(d.symbol_id())
			if sname in ['Function', 'CallableFunction', 'NewableFunction', 'Object'] {
				return true
			}
		}
		if rm := c.store.get_members(ty) {
			if rm.call_sigs_len > 0 {
				return true
			}
			if rm.props_len == 0 && rm.ctor_sigs_len == 0 && rm.indices_len == 0 {
				return true
			}
			for pi in 0 .. rm.props_len {
				p := c.store.prop_at(rm.props_start + pi)
				if p.is_optional() {
					continue
				}
				pname := c.env.atom_text(p.name_atom)
				if pname !in ['apply', 'bind', 'call', 'toString', 'length', 'name', 'prototype',
					'arguments', 'caller'] && !pname.starts_with('__@') {
					return false
				}
			}
		}
		return true
	}
	return true
}

fn (c &Checker) count_required_callback_params(fn_node mem.NodeId) int {
	p_list := c.sf.tree.parameters_of(fn_node)
	p_len := c.sf.tree.list_len(p_list)
	mut req := 0
	for i in 0 .. p_len {
		p := c.sf.tree.list_at(p_list, i)
		pv := c.sf.tree.as_parameter_decl(p)
		if pv.name != mem.nil_node_id && c.sf.kind(pv.name) in [.this_keyword, .this_type] {
			continue
		}
		if pv.question_token != mem.nil_node_id || pv.initializer != mem.nil_node_id
			|| pv.dot_dot_dot_token != mem.nil_node_id {
			break
		}
		req++
	}
	return req
}

fn (mut c Checker) callback_matches_contextual_arity(fn_node mem.NodeId, ctx_ty mem.TypeId) bool {
	if ctx_ty == mem.nil_type_id {
		return true
	}
	req := c.count_required_callback_params(fn_node)
	if req == 0 {
		return true
	}
	return c.callable_type_accepts_param_count_depth(ctx_ty, req, 0)
}

fn (mut c Checker) callable_type_accepts_param_count_depth(ty mem.TypeId, req_params int, depth int) bool {
	if ty == mem.nil_type_id || depth > 4 {
		return true
	}
	d := c.store.get(ty)
	if (d.flags & (tf_any | tf_unknown | tf_never | tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution | tf_non_primitive)) != 0 {
		return true
	}
	if (d.flags & tf_union) != 0 {
		for i in 0 .. d.scalar1 {
			if c.callable_type_accepts_param_count_depth(c.store.type_list_at(d.scalar0 + i),
				req_params, depth + 1) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_intersection) != 0 {
		mut saw_sig := false
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			md := c.store.get(m)
			if (md.object_flags & of_single_signature_type) != 0 {
				sid := mem.SignatureId(md.scalar0)
				if sid != mem.nil_signature_id {
					saw_sig = true
					sig := c.store.get_sig(sid)
					if (sig.flags & sig_has_rest_parameter) != 0
						|| req_params <= int(sig.params_len) {
						return true
					}
				}
				continue
			}
			if rm := c.store.get_members(m) {
				if rm.call_sigs_len > 0 {
					saw_sig = true
					for si in 0 .. rm.call_sigs_len {
						sid := c.store.sig_list_at(rm.call_sigs_start + si)
						sig := c.store.get_sig(sid)
						if (sig.flags & sig_has_rest_parameter) != 0
							|| req_params <= int(sig.params_len) {
							return true
						}
					}
				}
			}
		}
		return !saw_sig
	}
	if (d.flags & tf_object) != 0 {
		if (d.object_flags & of_single_signature_type) != 0 {
			sid := mem.SignatureId(d.scalar0)
			if sid == mem.nil_signature_id {
				return true
			}
			sig := c.store.get_sig(sid)
			return (sig.flags & sig_has_rest_parameter) != 0 || req_params <= int(sig.params_len)
		}
		if rm := c.store.get_members(ty) {
			if rm.call_sigs_len == 0 {
				return true
			}
			for si in 0 .. rm.call_sigs_len {
				sid := c.store.sig_list_at(rm.call_sigs_start + si)
				sig := c.store.get_sig(sid)
				if (sig.flags & sig_has_rest_parameter) != 0 || req_params <= int(sig.params_len) {
					return true
				}
			}
			return false
		}
		return true
	}
	return true
}

fn (mut c Checker) is_spreadable_type(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & tf_any) != 0 {
		return true
	}
	if (d.flags & tf_union) != 0 && d.scalar1 > 0 {
		for ui in u32(0) .. d.scalar1 {
			if !c.is_spreadable_type(c.store.type_list_at(d.scalar0 + ui)) {
				return false
			}
		}
		return true
	}
	return c.is_iterable_or_array(ty)
}

fn (mut c Checker) unannotated_param_references_tp_for_fix(p_list mem.NodeListId, p_len int, ty mem.TypeId, tp mem.TypeId) bool {
	if ty == mem.nil_type_id || tp == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (c.store.known_tp_var_mask_from_data(ty, d) & 4) != 0 {
		return false
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		sigs := c.get_call_signatures_of_type(ty)
		for sid in sigs {
			sig := c.store.get_sig(sid)
			has_rest := (sig.flags & sig_has_rest_parameter) != 0
			for i in 0 .. p_len {
				p := c.sf.tree.list_at(p_list, i)
				if c.sf.tree.type_of(p) != mem.nil_node_id {
					continue
				}
				pt := c.get_param_type_for_sig_id_arg(sid, i, has_rest)
				if pt != mem.nil_type_id && c.type_references_tp_fast(pt, tp, 0) {
					return true
				}
			}
		}
		return false
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 {
		for ui in u32(0) .. d.scalar1 {
			if c.unannotated_param_references_tp_for_fix(p_list, p_len,
				c.store.type_list_at(d.scalar0 + ui), tp) {
				return true
			}
		}
		return false
	}
	return false
}

fn (mut c Checker) fix_referenced_type_params_for_fn_arg(arg_node mem.NodeId, p_ty mem.TypeId, type_params []mem.TypeId, mut ctx InferenceContext) {
	if arg_node == mem.nil_node_id || p_ty == mem.nil_type_id {
		return
	}
	k := c.sf.kind(arg_node)
	if k != .arrow_function && k != .function_expression {
		return
	}
	p_list := c.sf.tree.parameters_of(arg_node)
	p_len := c.sf.tree.list_len(p_list)
	if p_len == 0 {
		return
	}
	mut has_unannotated := false
	for i in 0 .. p_len {
		if c.sf.tree.type_of(c.sf.tree.list_at(p_list, i)) == mem.nil_node_id {
			has_unannotated = true
			break
		}
	}
	if !has_unannotated {
		return
	}
	for idx in 0 .. type_params.len {
		if ctx.inferences[idx].is_fixed {
			continue
		}
		if ctx.inferences[idx].candidates.len == 0 && ctx.inferences[idx].contra_candidates.len == 0 {
			continue
		}
		if !c.unannotated_param_references_tp_for_fix(p_list, p_len, p_ty, type_params[idx]) {
			continue
		}
		val := c.get_inferred_type_at(mut ctx, idx)
		ctx.inferences[idx].inferred_type = val
		ctx.inferences[idx].is_fixed = true
	}
}

fn (mut c Checker) elaborate_object_literal_arg_error(obj_node mem.NodeId, arg_ty mem.TypeId, target_ty mem.TypeId) bool {
	if obj_node == mem.nil_node_id || arg_ty == mem.nil_type_id || target_ty == mem.nil_type_id {
		return false
	}
	td := c.store.get(target_ty)
	if (td.flags & tf_object) == 0
		|| (td.flags & (tf_union | tf_intersection | tf_type_parameter | tf_any | tf_unknown)) != 0 {
		return false
	}
	if c.is_type_assignable_to(arg_ty, target_ty) {
		return false
	}
	if c.has_exact_optional_unassignable_prop(arg_ty, target_ty) {
		return false
	}
	target_rm := c.resolve_structured_type_members(target_ty)
	if target_rm.props_len == 0 || target_rm.has_string_index || target_rm.has_number_index {
		return false
	}
	for ti in u32(0) .. target_rm.props_len {
		tp := c.store.prop_at(target_rm.props_start + ti)
		if !tp.is_optional() {
			if _ := c.get_property_of_type(arg_ty, tp.name_atom) {
			} else {
				return false
			}
		}
	}
	props_id := c.sf.tree.properties_of(obj_node)
	p_len := c.sf.tree.list_len(props_id)
	for i in 0 .. p_len {
		if c.sf.kind(c.sf.tree.list_at(props_id, i)) == .spread_assignment {
			return false
		}
	}
	mut elaborated := false
	for i in 0 .. p_len {
		p := c.sf.tree.list_at(props_id, i)
		pk := c.sf.kind(p)
		if pk != .shorthand_property_assignment && pk != .property_assignment {
			continue
		}
		name_node := c.sf.tree.name_of(p)
		natom := c.resolve_object_prop_name_atom(name_node)
		if natom == mem.empty_atom_id {
			continue
		}
		tgt_prop := c.get_property_of_type(target_ty, natom) or { continue }
		src_prop := c.get_property_of_type(arg_ty, natom) or { continue }
		if !c.is_type_assignable_to(src_prop.prop_type, tgt_prop.prop_type) {
			c.check_type_assignable_to_with_code(src_prop.prop_type, tgt_prop.prop_type,
				name_node, 2322)
			elaborated = true
		}
	}
	return elaborated
}

fn (c &Checker) is_context_sensitive_expr(node mem.NodeId) bool {
	return c.is_context_sensitive_expr_depth(node, 0)
}

fn (c &Checker) is_context_sensitive_expr_depth(node mem.NodeId, depth int) bool {
	if node == mem.nil_node_id || depth > 6 {
		return false
	}
	k := c.sf.kind(node)
	if k == .arrow_function || k == .function_expression {
		p_list := c.sf.tree.parameters_of(node)
		p_len := c.sf.tree.list_len(p_list)
		for i in 0 .. p_len {
			p := c.sf.tree.list_at(p_list, i)
			if c.sf.tree.type_of(p) == mem.nil_node_id {
				return true
			}
		}
		return c.sf.tree.type_of(node) == mem.nil_node_id
	}
	if k == .parenthesized_expression {
		return c.is_context_sensitive_expr_depth(c.sf.tree.expression_of(node), depth + 1)
	}
	if k == .object_literal_expression {
		prop_list := c.sf.tree.properties_of(node)
		prop_len := c.sf.tree.list_len(prop_list)
		for i in 0 .. prop_len {
			p := c.sf.tree.list_at(prop_list, i)
			pk := c.sf.kind(p)
			if pk == .property_assignment {
				if c.is_context_sensitive_expr_depth(c.sf.tree.initializer_of(p), depth + 1) {
					return true
				}
			} else if pk == .spread_assignment {
				if c.is_context_sensitive_expr_depth(c.sf.tree.expression_of(p), depth + 1) {
					return true
				}
			} else if pk == .method_declaration {
				mp_list := c.sf.tree.parameters_of(p)
				mp_len := c.sf.tree.list_len(mp_list)
				for mi in 0 .. mp_len {
					mp := c.sf.tree.list_at(mp_list, mi)
					if c.sf.tree.type_of(mp) == mem.nil_node_id {
						return true
					}
				}
				if c.sf.tree.type_of(p) == mem.nil_node_id {
					return true
				}
			}
		}
		return false
	}
	if k == .array_literal_expression {
		el_list := c.sf.tree.elements_of(node)
		el_len := c.sf.tree.list_len(el_list)
		for i in 0 .. el_len {
			if c.is_context_sensitive_expr_depth(c.sf.tree.list_at(el_list, i), depth + 1) {
				return true
			}
		}
		return false
	}
	if k == .conditional_expression {
		return c.is_context_sensitive_expr_depth(c.sf.tree.get_node_field_row(node,
			&ast.slot_when_true), depth + 1)
			|| c.is_context_sensitive_expr_depth(c.sf.tree.get_node_field_row(node,
				&ast.slot_when_false), depth + 1)
	}
	if k == .call_expression {
		cv := c.sf.tree.as_call_expr(node)
		if c.sf.tree.list_len(cv.type_arguments) == 0 {
			arg_len := c.sf.tree.list_len(cv.arguments)
			for i in 0 .. arg_len {
				if c.is_context_sensitive_expr_depth(c.sf.tree.list_at(cv.arguments, i),
					depth + 1) {
					return true
				}
			}
		}
		return false
	}
	return false
}

fn (c &Checker) is_literal_aggregate_expr(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(node)
	if k == .parenthesized_expression {
		return c.is_literal_aggregate_expr(c.sf.tree.expression_of(node))
	}
	return k in [.object_literal_expression, .array_literal_expression, .conditional_expression,
		.string_literal, .no_substitution_template_literal, .numeric_literal, .true_keyword,
		.false_keyword]
}

fn (c &Checker) is_context_sensitive_for_call_cache(node mem.NodeId) bool {
	k := c.sf.kind(node)
	if k == .arrow_function || k == .function_expression || k == .spread_element {
		return true
	}
	if k == .object_literal_expression || k == .array_literal_expression
		|| k == .conditional_expression || k == .call_expression {
		return c.is_context_sensitive_expr(node)
	}
	if k == .parenthesized_expression {
		return c.is_context_sensitive_for_call_cache(c.sf.tree.expression_of(node))
	}
	return false
}

// ============================================================================
// Contextual Typing
// ============================================================================

pub fn (mut c Checker) get_contextual_type_for_node(node mem.NodeId) mem.TypeId {
	if node == mem.nil_node_id {
		return mem.nil_type_id
	}
	if cached := c.contextual_type_stack.get(u64(node)) {
		return cached
	}
	parent := c.sf.tree.parent(node)
	if parent == mem.nil_node_id {
		return mem.nil_type_id
	}
	pk := c.sf.kind(parent)
	match pk {
		.variable_declaration {
			if c.sf.tree.initializer_of(parent) == node {
				t_node := c.sf.tree.type_of(parent)
				if t_node != mem.nil_node_id {
					return c.get_type_from_type_node(t_node)
				}
			}
		}
		.parameter {
			if c.sf.tree.initializer_of(parent) == node {
				t_node := c.sf.tree.type_of(parent)
				if t_node != mem.nil_node_id {
					return c.get_type_from_type_node(t_node)
				}
			}
		}
		.property_declaration {
			if c.sf.tree.initializer_of(parent) == node {
				t_node := c.sf.tree.type_of(parent)
				if t_node != mem.nil_node_id {
					return c.get_type_from_type_node(t_node)
				}
			}
		}
		.satisfies_expression, .type_assertion_expression, .as_expression {
			t_node := c.sf.tree.type_of(parent)
			if t_node != mem.nil_node_id {
				if c.sf.kind(t_node) == .const_keyword {
					return mem.nil_type_id
				}
				if c.sf.kind(t_node) == .type_reference {
					tn := c.sf.tree.get_node_field_row(t_node, &ast.slot_type_name)
					if c.sf.kind(tn) == .const_keyword
						|| (c.sf.kind(tn) == .identifier && c.sf.tree.identifier_text(tn) == 'const') {
						return mem.nil_type_id
					}
				}
				return c.get_type_from_type_node(t_node)
			}
		}
		.parenthesized_expression {
			return c.get_contextual_type_for_node(parent)
		}
		.return_statement {
			fn_node := c.get_containing_function(parent)
			if fn_node != mem.nil_node_id {
				ret_node := c.sf.tree.type_of(fn_node)
				if ret_node != mem.nil_node_id {
					ret_ty := c.get_type_from_type_node(ret_node)
					if binder.is_async_function(c.sf, fn_node) {
						return c.unwrap_awaited_type(ret_ty)
					}
					return ret_ty
				}
				// Contextual return type of arrow/function expression
				fn_ctx := c.get_contextual_type_for_node(fn_node)
				if fn_ctx != mem.nil_type_id {
					sigs := c.get_call_signatures_of_type(fn_ctx)
					if sigs.len > 0 {
						rt := c.get_sig_ret_type(sigs[0])
						if binder.is_async_function(c.sf, fn_node) {
							return c.unwrap_awaited_type(rt)
						}
						return rt
					}
				}
			}
		}
		.property_assignment {
			if c.sf.tree.initializer_of(parent) == node {
				obj_lit := c.sf.tree.parent(parent)
				if obj_lit != mem.nil_node_id {
					obj_ctx := c.get_contextual_type_for_node(obj_lit)
					if obj_ctx != mem.nil_type_id {
						pname := c.sf.tree.name_of(parent)
						natom := c.resolve_object_prop_name_atom(pname)
						if natom != mem.empty_atom_id {
							return c.get_type_of_property_of_contextual_type_atom(obj_ctx,
								natom)
						}
					}
				}
			}
		}
		.array_literal_expression {
			arr_ctx := c.get_contextual_type_for_node(parent)
			if arr_ctx != mem.nil_type_id {
				elems := c.sf.tree.list_slice(c.sf.tree.elements_of(parent))
				for idx, el in elems {
					if el == node {
						return c.get_contextual_element_type(arr_ctx, idx)
					}
				}
			}
		}
		.binary_expression {
			op := c.sf.kind(c.sf.tree.get_node_field_row(parent, &ast.slot_operator_token))
			if op == .equals_token && c.sf.tree.get_node_field_row(parent, &ast.slot_right) == node {
				left := c.sf.tree.get_node_field_row(parent, &ast.slot_left)
				return c.check_expression(left)
			}
		}
		.conditional_expression {
			wt := c.sf.tree.get_node_field_row(parent, &ast.slot_when_true)
			wf := c.sf.tree.get_node_field_row(parent, &ast.slot_when_false)
			if node == wt || node == wf {
				return c.get_contextual_type_for_node(parent)
			}
		}
		.object_literal_expression {
			if c.sf.kind(node) == .method_declaration {
				obj_ctx := c.get_contextual_type_for_node(parent)
				if obj_ctx != mem.nil_type_id {
					pname := c.sf.tree.name_of(node)
					natom := c.resolve_object_prop_name_atom(pname)
					if natom != mem.empty_atom_id {
						return c.get_type_of_property_of_contextual_type_atom(obj_ctx,
							natom)
					}
				}
			}
		}
		.arrow_function {
			if c.sf.tree.body_of(parent) == node {
				fn_ctx := c.get_contextual_type_for_node(parent)
				if fn_ctx != mem.nil_type_id {
					sigs := c.get_call_signatures_of_type(fn_ctx)
					if sigs.len > 0 {
						rt := c.get_sig_ret_type(sigs[0])
						if binder.is_async_function(c.sf, parent) {
							return c.unwrap_awaited_type(rt)
						}
						return rt
					}
				}
			}
		}
		else {}
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_type_of_property_of_contextual_type(ctx_ty mem.TypeId, prop_name string) mem.TypeId {
	atom := c.intern_atom(prop_name)
	return c.get_type_of_property_of_contextual_type_atom(ctx_ty, atom)
}

@[direct_array_access; noinline]
fn (mut c Checker) wim_ctx_prop_store(cache_key u64, res mem.TypeId) {
	if u32(res) == u32(0xffff_ffff) {
		return
	}
	mut m := c.ensure_worker_infer_memo()
	if isnil(m.ctx_prop_slots) {
		m.ctx_prop_slots = mem.alloc_noscan_array[CtxPropCacheEntry](wim_ctx_prop_slots)
	}
	b := int(fast_mix64(cache_key) & wim_ctx_prop_bucket_mask) << 1
	entry := CtxPropCacheEntry{
		key: cache_key
		val: u32(res) + 1
	}
	unsafe {
		mut s0 := &m.ctx_prop_slots[b]
		if s0.val == 0 || s0.key == cache_key {
			*s0 = entry
		} else {
			mut s1 := &m.ctx_prop_slots[b + 1]
			if s1.val == 0 || s1.key == cache_key {
				*s1 = entry
			} else {
				*s1 = *s0
				*s0 = entry
			}
		}
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) get_type_of_property_of_contextual_union(list_start u32, list_len u32, atom mem.AtomId) mem.TypeId {
	n_u := int(list_len)
	u_ptr := c.store.type_lists.view_ptr(list_start, list_len)
	if n_u <= 8 {
		mut s_parts := [8]mem.TypeId{}
		mut pn := 0
		for i in 0 .. n_u {
			mt := if !isnil(u_ptr) {
				unsafe { u_ptr[i] }
			} else {
				c.store.type_list_at(list_start + u32(i))
			}
			pt := c.get_type_of_property_of_contextual_type_atom(mt, atom)
			if pt != mem.nil_type_id {
				mut dup := false
				for j in 0 .. pn {
					if s_parts[j] == pt {
						dup = true
						break
					}
				}
				if !dup {
					s_parts[pn] = pt
					pn++
				}
			}
		}
		if pn == 0 {
			return mem.nil_type_id
		}
		if pn == 1 {
			return s_parts[0]
		}
		if pn == 2 {
			return c.get_union_type_2(s_parts[0], s_parts[1])
		}
		return c.get_union_type(ptr_view(unsafe { &s_parts[0] }, pn))
	}
	mut parts := []mem.TypeId{cap: n_u}
	for i in 0 .. n_u {
		mt := if !isnil(u_ptr) {
			unsafe { u_ptr[i] }
		} else {
			c.store.type_list_at(list_start + u32(i))
		}
		pt := c.get_type_of_property_of_contextual_type_atom(mt, atom)
		if pt != mem.nil_type_id && !arr_contains_type_id(parts, pt) {
			parts << pt
		}
	}
	res_pt := if parts.len == 0 {
		mem.nil_type_id
	} else if parts.len == 1 {
		parts[0]
	} else if parts.len == 2 {
		c.get_union_type_2(parts[0], parts[1])
	} else {
		c.get_union_type(parts)
	}
	unsafe {
		parts.free()
	}
	return res_pt
}

fn (mut c Checker) get_type_of_property_of_contextual_type_atom(ctx_ty_in mem.TypeId, atom mem.AtomId) mem.TypeId {
	ctx_ty := c.unwrap_noinfer_type(ctx_ty_in)
	d := c.store.get(ctx_ty)
	if (d.flags & (tf_undefined | tf_null | tf_void | tf_never)) != 0 {
		return mem.nil_type_id
	}
	if (d.flags & tf_union) != 0 {
		list_start := d.scalar0
		list_len := d.scalar1
		if list_len == 0 {
			return mem.nil_type_id
		}
		can_cache := c.relations.len > 0 && c.in_progress_props.len == 0
			&& c.resolving_tr_props_len == 0 && c.resolving_members.count() == 0
		cache_key := (u64(u32(ctx_ty)) << 32) | u64(u32(atom))
		if can_cache {
			wa := c.relations[0].ensure_worker_rel_arenas_ptr()
			m := wa.infer_memo
			if !isnil(m) && !isnil(m.ctx_prop_slots) {
				b := int(fast_mix64(cache_key) & wim_ctx_prop_bucket_mask) << 1
				unsafe {
					s0 := &m.ctx_prop_slots[b]
					if s0.val != 0 && s0.key == cache_key {
						return mem.TypeId(s0.val - 1)
					}
					s1 := &m.ctx_prop_slots[b + 1]
					if s1.val != 0 && s1.key == cache_key {
						return mem.TypeId(s1.val - 1)
					}
				}
			}
			if cached := c.lazy_prop_map.get(cache_key) {
				if cached != 0xffff_ffff {
					res := c.lazy_prop_from_cache_entry(atom, cached).prop_type
					c.wim_ctx_prop_store(cache_key, res)
					return res
				}
			}
			if c.store.shared && list_len >= 3 {
				if sp := c.store.get_union_property_cached(ctx_ty, atom, false) {
					res := sp.prop_type
					c.wim_ctx_prop_store(cache_key, res)
					return res
				}
			}
		}
		seq0 := c.rules.cycle_seq
		lim0 := c.rules.limit_seq
		dseq0 := c.def_cycle_seq
		res := c.get_type_of_property_of_contextual_union(list_start, list_len, atom)
		if can_cache && c.resolving_members.count() == 0 && c.rules.cycle_seq == seq0
			&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
			c.wim_ctx_prop_store(cache_key, res)
		}
		return res
	}
	if p := c.get_property_of_type(ctx_ty, atom) {
		return p.prop_type
	}
	if (d.flags & (tf_object | tf_intersection | tf_type_parameter)) != 0 {
		if idx_ty := c.get_index_type_of_type_by_kind(ctx_ty, .string) {
			return idx_ty
		}
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_contextual_element_type(arr_ctx_in mem.TypeId, idx int) mem.TypeId {
	arr_ctx := c.unwrap_noinfer_type(arr_ctx_in)
	d := c.store.get(arr_ctx)
	if (d.flags & tf_union) != 0 {
		mut parts := []mem.TypeId{cap: int(d.scalar1)}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			et := c.get_contextual_element_type(m, idx)
			if et != mem.nil_type_id {
				parts << et
			}
		}
		if parts.len > 0 {
			res_et := c.get_union_type(parts)
			unsafe {
				parts.free()
			}
			return res_et
		}
		unsafe {
			parts.free()
		}
		return mem.nil_type_id
	}
	if d.kind == .tuple {
		n_el := int(d.scalar1)
		if idx >= 0 && idx < n_el {
			return c.store.tuple_elem_at(d.scalar0 + u32(idx)).element_type
		}
		if n_el > 0 {
			last := c.store.tuple_elem_at(d.scalar0 + u32(n_el - 1))
			if last.is_rest {
				return last.element_type
			}
		}
		return mem.nil_type_id
	}
	if c.is_array_type(arr_ctx) {
		return c.get_element_type_of_array_type(arr_ctx)
	}
	if c.is_iterable_like_type_ref(arr_ctx) && d.scalar1 >= 1 {
		return c.store.type_list_at(d.scalar0)
	}
	return mem.nil_type_id
}

pub fn wim_long_target_check_for_test() bool {
	if wim_lt_min_steps != u32(16) || wim_lt_min_steps < wim_min_steps {
		return false
	}
	mut m := WorkerInferMemo{}
	t1 := mem.TypeId(101)
	t2 := mem.TypeId(202)
	if wim_long_target_has(&m, t1) || wim_long_target_has(&m, t2) {
		return false
	}
	wim_long_target_set(mut m, t1)
	if !wim_long_target_has(&m, t1) || wim_long_target_has(&m, t2) {
		return false
	}
	wim_long_target_set(mut m, t2)
	return wim_long_target_has(&m, t1) && wim_long_target_has(&m, t2)
}

pub fn wim_key_parity_check_for_test() bool {
	mut m := WorkerInferMemo{}
	mut pool := [64]u32{}
	m.key_pool = unsafe { &pool[0] }
	source := mem.TypeId(101)
	target := mem.TypeId(202)
	for n_inf in 0 .. 11 {
		mut ctx := InferenceContext{
			inferences: []InferenceInfo{len: n_inf}
		}
		for i in 0 .. n_inf {
			ctx.inferences[i].type_parameter = mem.TypeId(1000 + i * 17)
		}
		base_meta := (u32(1) << 31) | u32(n_inf)
		ok, h_slow := wim_build_key(mut m, &ctx, source, target, base_meta, 0, false)
		if !ok {
			return false
		}
		mut ref_h := (u64(u32(source)) << 32) | u64(u32(target))
		ref_h = fast_mix64(ref_h ^ (u64(base_meta) * u64(0x9e37_79b9_7f4a_7c15)))
		for i in 0 .. int(m.key_scratch_len) {
			ref_h = fast_mix64(ref_h ^ u64(m.key_scratch[i]))
		}
		expected_blind_len := n_inf + (if n_inf > 8 { 1 } else { 0 })
		if h_slow != ref_h || int(m.key_scratch_len) != expected_blind_len {
			return false
		}
		if n_inf <= 8 {
			h_fast := wim_hash_no_prior_no_fixed_le8(&ctx, source, target, base_meta,
				n_inf)
			if h_fast != h_slow || h_fast != ref_h {
				return false
			}
			for i in 0 .. n_inf {
				pool[i] = u32(ctx.inferences[i].type_parameter)
			}
			m.key_pool_len = u32(n_inf)
			slot := WorkerInferMemoSlot{
				source:    source
				target:    target
				key_hash:  h_fast
				meta:      base_meta
				key_start: 0
				key_len:   u16(n_inf)
			}
			if !wim_slot_matches_tp_pool(&m, &slot, &ctx, source, target, h_fast, base_meta,
				n_inf, 0) {
				return false
			}
			if n_inf > 0 {
				orig := ctx.inferences[n_inf - 1].type_parameter
				ctx.inferences[n_inf - 1].type_parameter = mem.TypeId(u32(orig) + 1)
				if wim_slot_matches_tp_pool(&m, &slot, &ctx, source, target, h_fast,
					base_meta, n_inf, 0) {
					return false
				}
				ctx.inferences[n_inf - 1].type_parameter = orig
			}
			if wim_slot_matches_tp_pool(&m, &slot, &ctx, source, mem.TypeId(u32(target) + 1),
				h_fast, base_meta, n_inf, 0) {
				return false
			}
		}
		if n_inf > 0 {
			ctx.inferences[0].is_fixed = true
			ctx.inferences[0].inferred_type = mem.TypeId(555 + n_inf)
			if n_inf > 9 {
				ctx.inferences[9].is_fixed = true
				ctx.inferences[9].inferred_type = mem.TypeId(666 + n_inf)
			}
			ctx.inferences[0].candidates = [mem.TypeId(700 + n_inf)]
			ctx.inferences[0].contra_candidates = [mem.TypeId(800 + n_inf)]
			ctx.inferences[0].fallback_candidates = [mem.TypeId(900 + n_inf)]
			fm := wim_fixed_mask(&ctx)
			blind_meta_f := base_meta | ((fm & 0xff) << 8)
			meta_p := blind_meta_f | (u32(1) << 6)
			// Verify blind prefix + wim_append_prior_key matches full wim_build_key(..., true).
			ok_b, h_b := wim_build_key(mut m, &ctx, source, target, blind_meta_f, fm,
				false)
			if !ok_b {
				return false
			}
			ok_ap, h_ap := wim_append_prior_key(mut m, &ctx, int(m.key_scratch_len), h_b)
			if !ok_ap {
				return false
			}
			ap_len := int(m.key_scratch_len)
			mut ap_copy := [128]u32{}
			for i in 0 .. ap_len {
				ap_copy[i] = m.key_scratch[i]
			}
			ok_p, h_p := wim_build_key(mut m, &ctx, source, target, meta_p, fm, true)
			if !ok_p {
				return false
			}
			if h_ap != h_p || ap_len != int(m.key_scratch_len) {
				return false
			}
			for i in 0 .. ap_len {
				if ap_copy[i] != m.key_scratch[i] {
					return false
				}
			}
			mut ref_p := (u64(u32(source)) << 32) | u64(u32(target))
			ref_p = fast_mix64(ref_p ^ (u64(blind_meta_f) * u64(0x9e37_79b9_7f4a_7c15)))
			for i in 0 .. int(m.key_scratch_len) {
				ref_p = fast_mix64(ref_p ^ u64(m.key_scratch[i]))
			}
			if h_p != ref_p {
				return false
			}
			if n_inf == 10 {
				// Overflow past wim_max_prior_cands must return false cleanly.
				mut big := []mem.TypeId{len: wim_max_prior_cands + 1}
				for i in 0 .. big.len {
					big[i] = mem.TypeId(2000 + i)
				}
				ctx.inferences[0].candidates = big
				ok_ob, h_ob := wim_build_key(mut m, &ctx, source, target, blind_meta_f,
					fm, false)
				if !ok_ob {
					return false
				}
				saved_blen := m.key_scratch_len
				ok_ov, h_ov := wim_append_prior_key(mut m, &ctx, int(saved_blen), h_ob)
				if ok_ov || h_ov != 0 || m.key_scratch_len != saved_blen {
					return false
				}
				ok_ov2, h_ov2 := wim_build_key(mut m, &ctx, source, target, meta_p, fm,
					true)
				if ok_ov2 || h_ov2 != 0 {
					return false
				}
			}
		}
	}
	return true
}

pub fn ovl_seen_dedup_check_for_test(sigs []u32) []u32 {
	mut stack := [64]u32{}
	mut heap := []u32{}
	mut mask := u32(63)
	mut ptr := unsafe { &stack[0] }
	if sigs.len > 48 {
		mut cap := 128
		target := sigs.len * 2
		for cap < target {
			cap <<= 1
		}
		heap = []u32{len: cap}
		mask = u32(cap - 1)
		ptr = unsafe { &heap[0] }
	}
	mut out := []u32{cap: sigs.len}
	for s in sigs {
		if ovl_seen_insert_ptr(ptr, mask, mem.SignatureId(s)) {
			out << s
		}
	}
	if heap.cap > 0 {
		unsafe {
			heap.free()
		}
	}
	return out
}
