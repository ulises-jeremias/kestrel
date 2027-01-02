module checker

import ast
import binder
import diag
import mem
import strings
import sync.stdatomic
import time

pub const max_structural_depth = 50
pub const max_relation_depth = 100

const rel_l1_key_mask = u64(0x3fff_ffff_ffff_ffff)
const var_coord_slots = 2048
const var_coord_shards = 4
const var_coord_key_mask = u64(0x0000_00ff_ffff_ffff)
const var_coord_owner_mask = ((u64(1) << 23) - 1) << 40
const var_coord_waited_bit = u64(1) << 63
const var_coord_wait_ns = i64(5_000_000)
const var_coord_max_wait_ms = i64(50)
const var_wide_cache_ways = 4
const var_wide_cache_buckets = 1024
const var_wide_cache_mask = u64(var_wide_cache_buckets - 1)
const var_cache_valid_bit = u64(0x8000_0000_0000_0000)

struct VarCacheBucket {
mut:
	keys [4]u64
	vals [4]u64
}

struct VarShard {
mut:
	mu   C.pthread_mutex_t
	cond C.pthread_cond_t
}

pub struct SharedVarianceCoord {
mut:
	var_cache      &FastSharedPairCache = unsafe { nil }
	var_cache_wide &VarCacheBucket      = unsafe { nil }
	places         &u64                 = unsafe { nil }
	shards         &VarShard            = unsafe { nil }
}

pub fn new_shared_variance_coord(cache_slots int) &SharedVarianceCoord {
	mut places := mem.alloc_noscan_array[u64](var_coord_slots)
	mut shards := mem.alloc_noscan_array[VarShard](var_coord_shards)
	unsafe {
		C.memset(places, 0, u64(var_coord_slots) * sizeof(u64))
		C.memset(shards, 0, u64(var_coord_shards) * sizeof(VarShard))
		for i in 0 .. var_coord_shards {
			C.pthread_mutex_init(&shards[i].mu, nil)
			C.pthread_cond_init(&shards[i].cond, nil)
		}
	}
	return &SharedVarianceCoord{
		var_cache: new_fast_shared_pair_cache(cache_slots)
		places:    places
		shards:    shards
	}
}

pub fn (mut vc SharedVarianceCoord) free() {
	if !isnil(vc.shards) {
		unsafe {
			for i in 0 .. var_coord_shards {
				C.pthread_cond_destroy(&vc.shards[i].cond)
				C.pthread_mutex_destroy(&vc.shards[i].mu)
			}
			mem.free_noscan(vc.shards)
			vc.shards = nil
		}
	}
	if !isnil(vc.places) {
		unsafe {
			mem.free_noscan(vc.places)
			vc.places = nil
		}
	}
	if !isnil(vc.var_cache_wide) {
		unsafe {
			mem.free_noscan(vc.var_cache_wide)
			vc.var_cache_wide = nil
		}
	}
	if !isnil(vc.var_cache) {
		unsafe {
			vc.var_cache.free()
			free(vc.var_cache)
		}
		vc.var_cache = unsafe { nil }
	}
}

@[inline]
pub fn (vc &SharedVarianceCoord) has_wide_cache() bool {
	return !isnil(unsafe {
		&VarCacheBucket(voidptr(mem.atomic_load_acq_u64(&u64(&vc.var_cache_wide))))
	})
}

@[noinline]
fn (mut vc SharedVarianceCoord) ensure_var_cache_wide() ?&VarCacheBucket {
	existing := unsafe {
		&VarCacheBucket(voidptr(mem.atomic_load_acq_u64(&u64(&vc.var_cache_wide))))
	}
	if !isnil(existing) {
		return existing
	}
	if isnil(vc.shards) {
		return none
	}
	shard := unsafe { &vc.shards[0] }
	C.pthread_mutex_lock(&shard.mu)
	cur := unsafe {
		&VarCacheBucket(voidptr(mem.atomic_load_acq_u64(&u64(&vc.var_cache_wide))))
	}
	if !isnil(cur) {
		C.pthread_mutex_unlock(&shard.mu)
		return cur
	}
	buckets := mem.alloc_noscan_array[VarCacheBucket](var_wide_cache_buckets)
	mem.atomic_store_rel_u64(unsafe { &u64(&vc.var_cache_wide) }, u64(voidptr(buckets)))
	C.pthread_mutex_unlock(&shard.mu)
	return buckets
}

@[inline]
pub fn (vc &SharedVarianceCoord) get_cached(target_type mem.TypeId) ?u64 {
	if isnil(vc.var_cache) {
		return none
	}
	if v32 := vc.var_cache.get(u64(target_type)) {
		if (v32 & u32(0x80000000)) != 0 {
			return u64(0x8000000000000000) | u64(v32 & u32(0x0fffffff))
		}
	}
	return none
}

@[noinline]
pub fn (mut vc SharedVarianceCoord) publish(target_type mem.TypeId, packed u64) {
	if isnil(vc.var_cache) || target_type == mem.nil_type_id {
		return
	}
	v32 := u32(packed & u64(0x0fffffff)) | u32(0x80000000)
	vc.var_cache.insert_or_get(u64(target_type), v32)
}

@[inline]
pub fn (vc &SharedVarianceCoord) get_cached_wide(target_type mem.TypeId) ?u64 {
	buckets := unsafe {
		&VarCacheBucket(voidptr(mem.atomic_load_acq_u64(&u64(&vc.var_cache_wide))))
	}
	if isnil(buckets) || target_type == mem.nil_type_id {
		return none
	}
	key := u64(u32(target_type))
	h := fast_mix64(key)
	b0 := h & var_wide_cache_mask
	bp0 := unsafe { buckets + b0 }
	mut full := true
	for p in 0 .. var_wide_cache_ways {
		k := mem.atomic_load_acq_u64(unsafe { &bp0.keys[0] + p })
		if k == key {
			v := mem.atomic_load_acq_u64(unsafe { &bp0.vals[0] + p })
			if v != 0 {
				return v
			}
			return none
		}
		if k == 0 {
			full = false
			break
		}
	}
	if !full || var_wide_cache_mask == 0 {
		return none
	}
	b1 := (b0 ^ ((((h >> 32) & 63) << 1) | 1)) & var_wide_cache_mask
	bp1 := unsafe { buckets + b1 }
	for p in 0 .. var_wide_cache_ways {
		k := mem.atomic_load_acq_u64(unsafe { &bp1.keys[0] + p })
		if k == key {
			v := mem.atomic_load_acq_u64(unsafe { &bp1.vals[0] + p })
			if v != 0 {
				return v
			}
			return none
		}
		if k == 0 {
			break
		}
	}
	return none
}

@[noinline]
pub fn (mut vc SharedVarianceCoord) publish_wide(target_type mem.TypeId, packed u64) {
	if target_type == mem.nil_type_id || (packed & var_cache_valid_bit) == 0 {
		return
	}
	buckets := vc.ensure_var_cache_wide() or { return }
	key := u64(u32(target_type))
	h := fast_mix64(key)
	b0 := h & var_wide_cache_mask
	bp0 := unsafe { buckets + b0 }
	for p in 0 .. var_wide_cache_ways {
		k_ptr := unsafe { &bp0.keys[0] + p }
		k := mem.atomic_load_acq_u64(k_ptr)
		if k == key {
			return
		}
		if k == 0 {
			if mem.atomic_cas_acq_rel_u64(k_ptr, 0, key) {
				mem.atomic_store_rel_u64(unsafe { &bp0.vals[0] + p }, packed)
				return
			}
			if mem.atomic_load_acq_u64(k_ptr) == key {
				return
			}
		}
	}
	if var_wide_cache_mask == 0 {
		return
	}
	b1 := (b0 ^ ((((h >> 32) & 63) << 1) | 1)) & var_wide_cache_mask
	bp1 := unsafe { buckets + b1 }
	for p in 0 .. var_wide_cache_ways {
		k_ptr := unsafe { &bp1.keys[0] + p }
		k := mem.atomic_load_acq_u64(k_ptr)
		if k == key {
			return
		}
		if k == 0 {
			if mem.atomic_cas_acq_rel_u64(k_ptr, 0, key) {
				mem.atomic_store_rel_u64(unsafe { &bp1.vals[0] + p }, packed)
				return
			}
			if mem.atomic_load_acq_u64(k_ptr) == key {
				return
			}
		}
	}
}

@[noinline]
pub fn (mut vc SharedVarianceCoord) try_begin(target_type mem.TypeId, worker_id int, cancel &mem.CancelToken) bool {
	if isnil(vc.places) || target_type == mem.nil_type_id {
		return false
	}
	tk := u64(u32(target_type))
	me := u64(u32(worker_id + 1)) << 40
	slot_idx := fast_mix64(tk) & u64(var_coord_slots - 1)
	place_ptr := unsafe { vc.places + slot_idx }
	if stdatomic.compare_and_swap_u64(place_ptr, 0, tk | me) {
		return true
	}
	now := stdatomic.load_u64(place_ptr)
	if (now & var_coord_key_mask) != tk
		|| (worker_id >= 0 && (now & var_coord_owner_mask) == me) {
		return false
	}
	shard := unsafe { &vc.shards[slot_idx & u64(var_coord_shards - 1)] }
	start_ms := time.ticks()
	C.pthread_mutex_lock(&shard.mu)
	for {
		cur := stdatomic.load_u64(place_ptr)
		if (cur & var_coord_key_mask) != tk || (!isnil(cancel) && cancel.is_cancelled())
			|| (time.ticks() - start_ms) >= var_coord_max_wait_ms {
			break
		}
		if (cur & var_coord_waited_bit) == 0 {
			if !stdatomic.compare_and_swap_u64(place_ptr, cur, cur | var_coord_waited_bit) {
				continue
			}
		}
		mut ts := C.timespec{}
		C.clock_gettime(C.CLOCK_REALTIME, &ts)
		add_ns := ts.tv_nsec + var_coord_wait_ns
		if add_ns >= 1_000_000_000 {
			ts.tv_sec += add_ns / 1_000_000_000
			ts.tv_nsec = add_ns % 1_000_000_000
		} else {
			ts.tv_nsec = add_ns
		}
		C.pthread_cond_timedwait(&shard.cond, &shard.mu, &ts)
	}
	C.pthread_mutex_unlock(&shard.mu)
	return false
}

@[noinline]
pub fn (mut vc SharedVarianceCoord) end(target_type mem.TypeId) {
	if isnil(vc.places) || target_type == mem.nil_type_id {
		return
	}
	tk := u64(u32(target_type))
	slot_idx := fast_mix64(tk) & u64(var_coord_slots - 1)
	place_ptr := unsafe { vc.places + slot_idx }
	prev := atomic_swap_u64(place_ptr, 0)
	if (prev & var_coord_waited_bit) != 0 {
		shard := unsafe { &vc.shards[slot_idx & u64(var_coord_shards - 1)] }
		C.pthread_mutex_lock(&shard.mu)
		C.pthread_cond_broadcast(&shard.cond)
		C.pthread_mutex_unlock(&shard.mu)
	}
}

pub struct RelL1Slot {
mut:
	e0 u64
	e1 u64
}

const large_union_lit_slots = 32
const large_union_lit_min_members = 16
const large_union_lit_max_members = 8192
const large_union_lit_max_complex = 16
const inf_base_heritage_slots = 64

struct LargeUnionLitEntry {
mut:
	union_ty        mem.TypeId
	table           &mem.TypeId = unsafe { nil }
	table_cap       u32
	mask            u32
	complex_over    bool
	complex_len     u8
	prim_empty_mask u8
	complex         [16]mem.TypeId
}

struct InferBaseHeritageEntry {
mut:
	decl_ty    mem.TypeId
	raw_count  u8
	incomplete bool
	raw_bases  [8]mem.TypeId
}

const rel_pure_l1_slots = 16384
const rel_pure_l1_bucket_mask = u64((rel_pure_l1_slots >> 1) - 1)
const rel_limit_cache_slots = 128

struct RelLimitSlot {
mut:
	key  u64
	gen  u32
	meta u32 // bits 0..2: kind, bit 3: err_mode, bits 4..31: def_cycle_seq & 0x0fff_ffff
}

struct RelPureL1Slot {
mut:
	key0 u64 // (u64(source) << 32) | u64(target)
	meta u64 // bit 63: valid, bit 62: result (1=true, 0=false), bits 0..2: RelationKind
}

struct RelWorkerArenas {
mut:
	arenas                 [4]mem.ScratchArena
	temp_arenas            [4]mem.ScratchArena
	large_unions           &LargeUnionLitEntry     = unsafe { nil }
	base_heritages         &InferBaseHeritageEntry = unsafe { nil }
	pure_l1                &RelPureL1Slot          = unsafe { nil }
	limit_cache            &RelLimitSlot           = unsafe { nil }
	infer_memo             &WorkerInferMemo        = unsafe { nil }
	global_obj_bloom       u64
	global_obj_bloom_ready bool
	global_obj_checked     bool
}

@[inline]
fn (mut c Checker) has_global_object_prop_candidate(atom mem.AtomId) bool {
	if c.relations.len == 0 {
		return true
	}
	mut wa := c.relations[0].ensure_worker_rel_arenas_ptr()
	if _unlikely_(!wa.global_obj_bloom_ready) {
		if c.global_object_ty == mem.nil_type_id {
			if wa.global_obj_checked {
				return false
			}
			wa.global_obj_checked = true
			_ = c.get_global_object_property(c.intern_atom('toString'))
			if c.global_object_ty == mem.nil_type_id {
				return false
			}
		}
		gm := if hit := c.store.get_members(c.global_object_ty) {
			hit
		} else {
			c.resolve_structured_type_members(c.global_object_ty)
		}
		mut bl := u64(0)
		for gi in 0 .. gm.props_len {
			pa := c.store.prop_at(gm.props_start + gi).name_atom
			bl |= u64(1) << (u32(pa) & 63)
		}
		wa.global_obj_bloom = bl
		wa.global_obj_bloom_ready = true
	}
	return (wa.global_obj_bloom & (u64(1) << (u32(atom) & 63))) != 0
}

pub struct RelationCache {
pub:
	shared bool
pub mut:
	local_map         mem.SwissMapU64[u8]
	shared_map        &FastSharedPairCache = unsafe { nil }
	overflow_map      &FastSharedPairCache = unsafe { nil }
	var_coord         &SharedVarianceCoord = unsafe { nil }
	worker_rel_arenas &RelWorkerArenas     = unsafe { nil }
	l1_slots          &RelL1Slot           = unsafe { nil }
	l1_mask           u64
}

pub fn new_relation_cache(shared bool) RelationCache {
	return new_relation_cache_sized(shared, 262144)
}

pub fn new_relation_cache_sized(is_shared bool, cap_pow2 int) RelationCache {
	eff_cap := if cap_pow2 < 512 {
		512
	} else if cap_pow2 == 512 {
		16384
	} else if cap_pow2 == 32768 {
		65536
	} else if cap_pow2 == 65536 {
		131072
	} else if cap_pow2 == 262144 {
		524288
	} else {
		cap_pow2
	}
	ov_map := if is_shared && cap_pow2 == 512 {
		new_fast_shared_pair_cache(65536)
	} else {
		unsafe { nil }
	}
	vc := if is_shared && cap_pow2 >= 32768 {
		new_shared_variance_coord(if cap_pow2 >= 65536 { 16384 } else { 4096 })
	} else {
		unsafe { nil }
	}
	return RelationCache{
		shared:       is_shared
		shared_map:   if is_shared && isnil(ov_map) {
			new_fast_shared_pair_cache(eff_cap)
		} else {
			unsafe { nil }
		}
		overflow_map: ov_map
		var_coord:    vc
	}
}

pub fn (mut rc RelationCache) init_l1(pow2_slots int) {
	if pow2_slots <= 0 {
		return
	}
	eff_slots := if pow2_slots >= 256 && pow2_slots <= 2048 {
		pow2_slots << 2
	} else if pow2_slots > 2048 && pow2_slots <= 8192 {
		pow2_slots << 1
	} else {
		pow2_slots
	}
	rc.l1_slots = mem.alloc_noscan_array[RelL1Slot](eff_slots)
	rc.l1_mask = u64(eff_slots - 1)
}

@[noinline]
fn (mut rc RelationCache) free_worker_rel_arenas() {
	if !isnil(rc.worker_rel_arenas) {
		for i in 0 .. 4 {
			rc.worker_rel_arenas.arenas[i].free()
			rc.worker_rel_arenas.temp_arenas[i].free()
		}
		if !isnil(rc.worker_rel_arenas.large_unions) {
			for i in 0 .. large_union_lit_slots {
				mut u_entry := unsafe { &rc.worker_rel_arenas.large_unions[i] }
				if !isnil(u_entry.table) {
					mem.free_noscan(u_entry.table)
					u_entry.table = unsafe { nil }
				}
			}
			mem.free_noscan(rc.worker_rel_arenas.large_unions)
			rc.worker_rel_arenas.large_unions = unsafe { nil }
		}
		if !isnil(rc.worker_rel_arenas.base_heritages) {
			mem.free_noscan(rc.worker_rel_arenas.base_heritages)
			rc.worker_rel_arenas.base_heritages = unsafe { nil }
		}
		if !isnil(rc.worker_rel_arenas.pure_l1) {
			mem.free_noscan(rc.worker_rel_arenas.pure_l1)
			rc.worker_rel_arenas.pure_l1 = unsafe { nil }
		}
		if !isnil(rc.worker_rel_arenas.limit_cache) {
			mem.free_noscan(rc.worker_rel_arenas.limit_cache)
			rc.worker_rel_arenas.limit_cache = unsafe { nil }
		}
		if !isnil(rc.worker_rel_arenas.infer_memo) {
			free_worker_infer_memo(rc.worker_rel_arenas.infer_memo)
			rc.worker_rel_arenas.infer_memo = unsafe { nil }
		}
		mem.free_noscan(rc.worker_rel_arenas)
		rc.worker_rel_arenas = unsafe { nil }
	}
}

@[direct_array_access; inline]
fn (c &Checker) rel_pure_l1_get(source mem.TypeId, target mem.TypeId, kind RelationKind) Ternary {
	wa := c.relations[0].worker_rel_arenas
	if isnil(wa) || isnil(wa.pure_l1) {
		return .unknown
	}
	k0 := (u64(u32(source)) << 32) | u64(u32(target))
	k_kind := u64(kind)
	h := fast_mix64(k0 ^ (k_kind * u64(0x9e37_79b9_7f4a_7c15)))
	b := int(h & rel_pure_l1_bucket_mask) << 1
	unsafe {
		s0 := &wa.pure_l1[b]
		if s0.key0 == k0 && (s0.meta >> 63) != 0 && (s0.meta & 7) == k_kind {
			return if ((s0.meta >> 62) & 1) != 0 { Ternary.true_ } else { Ternary.false_ }
		}
		s1 := &wa.pure_l1[b + 1]
		if s1.key0 == k0 && (s1.meta >> 63) != 0 && (s1.meta & 7) == k_kind {
			return if ((s1.meta >> 62) & 1) != 0 { Ternary.true_ } else { Ternary.false_ }
		}
		if (s0.meta >> 63) != 0 && (s1.meta >> 63) != 0 {
			b2 := b ^ 2
			s2 := &wa.pure_l1[b2]
			if s2.key0 == k0 && (s2.meta >> 63) != 0 && (s2.meta & 7) == k_kind {
				return if ((s2.meta >> 62) & 1) != 0 { Ternary.true_ } else { Ternary.false_ }
			}
			s3 := &wa.pure_l1[b2 + 1]
			if s3.key0 == k0 && (s3.meta >> 63) != 0 && (s3.meta & 7) == k_kind {
				return if ((s3.meta >> 62) & 1) != 0 { Ternary.true_ } else { Ternary.false_ }
			}
		}
	}
	return .unknown
}

@[direct_array_access; inline]
fn rel_pure_l1_insert(table &RelPureL1Slot, source mem.TypeId, target mem.TypeId, kind RelationKind, ok bool) {
	k0 := (u64(u32(source)) << 32) | u64(u32(target))
	k_kind := u64(kind)
	meta := (u64(1) << 63) | (if ok { u64(1) << 62 } else { u64(0) }) | k_kind
	h := fast_mix64(k0 ^ (k_kind * u64(0x9e37_79b9_7f4a_7c15)))
	b := int(h & rel_pure_l1_bucket_mask) << 1
	unsafe {
		mut s0 := &table[b]
		if (s0.meta >> 63) == 0 || (s0.key0 == k0 && (s0.meta & 7) == k_kind) {
			s0.key0 = k0
			s0.meta = meta
			return
		}
		mut s1 := &table[b + 1]
		if (s1.meta >> 63) == 0 || (s1.key0 == k0 && (s1.meta & 7) == k_kind) {
			s1.key0 = k0
			s1.meta = meta
			return
		}
		b2 := b ^ 2
		mut s2 := &table[b2]
		if (s2.meta >> 63) == 0 || (s2.key0 == k0 && (s2.meta & 7) == k_kind) {
			s2.key0 = k0
			s2.meta = meta
			return
		}
		mut s3 := &table[b2 + 1]
		if (s3.meta >> 63) == 0 || (s3.key0 == k0 && (s3.meta & 7) == k_kind) {
			s3.key0 = k0
			s3.meta = meta
			return
		}
		ev := *s1
		*s1 = *s0
		s0.key0 = k0
		s0.meta = meta
		*s3 = *s2
		*s2 = ev
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) rel_pure_l1_set_slow(source mem.TypeId, target mem.TypeId, kind RelationKind, ok bool) {
	mut wa := c.relations[0].ensure_worker_rel_arenas_ptr()
	if isnil(wa.pure_l1) {
		wa.pure_l1 = mem.alloc_noscan_array[RelPureL1Slot](rel_pure_l1_slots)
	}
	rel_pure_l1_insert(wa.pure_l1, source, target, kind, ok)
}

@[direct_array_access; noinline]
fn (mut c Checker) rel_pure_l1_set(source mem.TypeId, target mem.TypeId, kind RelationKind, ok bool) {
	wa := c.relations[0].worker_rel_arenas
	if !isnil(wa) && !isnil(wa.pure_l1) {
		rel_pure_l1_insert(wa.pure_l1, source, target, kind, ok)
		return
	}
	c.rel_pure_l1_set_slow(source, target, kind, ok)
}

@[noinline]
fn (mut rc RelationCache) ensure_worker_rel_arenas_slow() &RelWorkerArenas {
	if isnil(rc.worker_rel_arenas) {
		rc.worker_rel_arenas = mem.alloc_noscan_item[RelWorkerArenas]()
	}
	return rc.worker_rel_arenas
}

@[inline]
fn (mut rc RelationCache) ensure_worker_rel_arenas_ptr() &RelWorkerArenas {
	if _likely_(!isnil(rc.worker_rel_arenas)) {
		return rc.worker_rel_arenas
	}
	return rc.ensure_worker_rel_arenas_slow()
}

@[noinline]
fn (mut rc RelationCache) init_worker_rel_arena_slow(sidx int) (&mem.ScratchArena, &mem.ScratchArena) {
	if isnil(rc.worker_rel_arenas) {
		rc.worker_rel_arenas = mem.alloc_noscan_item[RelWorkerArenas]()
	}
	if rc.worker_rel_arenas.arenas[sidx].capacity_bytes() == 0 {
		rc.worker_rel_arenas.arenas[sidx] = mem.new_scratch_arena(8192)
	}
	return unsafe { &rc.worker_rel_arenas.arenas[sidx] }, unsafe { &rc.worker_rel_arenas.temp_arenas[sidx] }
}

@[inline]
fn (mut rc RelationCache) acquire_rel_arenas(sidx int) (&mem.ScratchArena, &mem.ScratchArena) {
	if _likely_(!isnil(rc.worker_rel_arenas)) {
		a := unsafe { &rc.worker_rel_arenas.arenas[sidx] }
		if _likely_(a.capacity_bytes() > 0) {
			return a, unsafe { &rc.worker_rel_arenas.temp_arenas[sidx] }
		}
	}
	return rc.init_worker_rel_arena_slow(sidx)
}

pub fn (mut rc RelationCache) free_l1() {
	if !isnil(rc.l1_slots) {
		mem.free_noscan(rc.l1_slots)
		rc.l1_slots = unsafe { nil }
		rc.l1_mask = 0
	}
	rc.free_worker_rel_arenas()
}

@[inline; noalloc]
fn rel_key(source mem.TypeId, target mem.TypeId) u64 {
	return (u64(source) << 32) | u64(target)
}

@[noinline]
fn (rc &RelationCache) get_local_slow(k u64) Ternary {
	if v := rc.local_map.get(k) {
		return unsafe { Ternary(v) }
	}
	return .unknown
}

@[noinline]
fn (rc &RelationCache) local_get_and_promote_slow(k u64, l1_idx u64) Ternary {
	if v := rc.local_map.get(k) {
		if !isnil(rc.l1_slots) && (k >> 62) == 0 && k != 0 {
			enc := u64(if v == 0 { 1 } else { v }) << 62
			insert_rel_l1_slot(rc.l1_slots, l1_idx, rc.l1_mask, k, enc | k)
		}
		return unsafe { Ternary(v) }
	}
	return .unknown
}

@[inline]
fn insert_rel_l1_slot(slots &RelL1Slot, l1_idx u64, l1_mask u64, k u64, entry u64) bool {
	unsafe {
		mut mslot := &slots[l1_idx]
		if mslot.e0 == entry || mslot.e1 == entry {
			return true
		}
		if (mslot.e0 & rel_l1_key_mask) == k || mslot.e0 == 0 {
			mslot.e0 = entry
			return false
		}
		if (mslot.e1 & rel_l1_key_mask) == k || mslot.e1 == 0 {
			mslot.e1 = entry
			return false
		}
		if l1_mask >= 1 {
			mut buddy := &slots[l1_idx ^ 1]
			if buddy.e0 == entry || buddy.e1 == entry {
				return true
			}
			if (buddy.e0 & rel_l1_key_mask) == k {
				buddy.e0 = entry
				return false
			}
			if (buddy.e1 & rel_l1_key_mask) == k {
				buddy.e1 = entry
				return false
			}
			evicted := mslot.e1
			mslot.e1 = mslot.e0
			mslot.e0 = entry
			if buddy.e0 == 0 {
				buddy.e0 = evicted
			} else {
				buddy.e1 = evicted
			}
			return false
		}
		mslot.e1 = mslot.e0
		mslot.e0 = entry
		return false
	}
}

@[inline]
fn (rc &RelationCache) prefetch_shared_read(k u64) {
	if !isnil(rc.overflow_map) {
		rc.overflow_map.prefetch_read(k)
	} else if !isnil(rc.shared_map) {
		rc.shared_map.prefetch_read(k)
	}
}

@[inline]
pub fn (rc &RelationCache) get_with_shared(source mem.TypeId, target mem.TypeId, check_shared bool) Ternary {
	k := rel_key(source, target)
	if !isnil(rc.l1_slots) && (k >> 62) == 0 && k != 0 {
		l1_idx := fast_mix64(k) & rc.l1_mask
		slot := unsafe { &rc.l1_slots[l1_idx] }
		e0 := slot.e0
		if (e0 & rel_l1_key_mask) == k {
			tag0 := u8(e0 >> 62)
			return if tag0 == 1 { Ternary.false_ } else { unsafe { Ternary(tag0) } }
		}
		if e0 != 0 {
			e1 := slot.e1
			if (e1 & rel_l1_key_mask) == k {
				tag1 := u8(e1 >> 62)
				return if tag1 == 1 { Ternary.false_ } else { unsafe { Ternary(tag1) } }
			}
			if e1 != 0 && rc.l1_mask >= 1 {
				if check_shared && rc.shared {
					rc.prefetch_shared_read(k)
				}
				buddy := unsafe { &rc.l1_slots[l1_idx ^ 1] }
				b0 := buddy.e0
				if (b0 & rel_l1_key_mask) == k {
					tag2 := u8(b0 >> 62)
					return if tag2 == 1 { Ternary.false_ } else { unsafe { Ternary(tag2) } }
				}
				if b0 != 0 {
					b1 := buddy.e1
					if (b1 & rel_l1_key_mask) == k {
						tag3 := u8(b1 >> 62)
						return if tag3 == 1 { Ternary.false_ } else { unsafe { Ternary(tag3) } }
					}
				}
			}
		}
		if !rc.shared {
			return rc.local_get_and_promote_slow(k, l1_idx)
		}
		if check_shared {
			return rc.shared_get_and_promote_slow(k, l1_idx)
		}
		return .unknown
	}
	if !rc.shared {
		if rc.local_map.count() == 0 {
			return .unknown
		}
		return rc.get_local_slow(k)
	}
	if check_shared {
		return rc.shared_get_and_promote_slow(k, 0)
	}
	return .unknown
}

@[inline]
pub fn (rc &RelationCache) get_l1_only(source mem.TypeId, target mem.TypeId) Ternary {
	return rc.get_with_shared(source, target, false)
}

@[noinline]
fn (rc &RelationCache) shared_get_and_promote_slow(k u64, l1_idx u64) Ternary {
	target_map := if !isnil(rc.overflow_map) { rc.overflow_map } else { rc.shared_map }
	if v := target_map.get(k) {
		if !isnil(rc.l1_slots) && (k >> 62) == 0 {
			enc := u64(if u8(v) == 0 { 1 } else { u8(v) }) << 62
			insert_rel_l1_slot(rc.l1_slots, l1_idx, rc.l1_mask, k, enc | k)
		}
		return unsafe { Ternary(u8(v)) }
	}
	return .unknown
}

@[inline]
pub fn (rc &RelationCache) get_shared_only(source mem.TypeId, target mem.TypeId) Ternary {
	k := rel_key(source, target)
	if rc.shared {
		l1_idx := fast_mix64(k) & rc.l1_mask
		return rc.shared_get_and_promote_slow(k, l1_idx)
	}
	if v := rc.local_map.get(k) {
		return unsafe { Ternary(v) }
	}
	return .unknown
}

@[inline]
pub fn (rc &RelationCache) get(source mem.TypeId, target mem.TypeId) Ternary {
	return rc.get_with_shared(source, target, true)
}

@[noinline]
fn (mut rc RelationCache) shared_set_noinline(k u64, res Ternary) {
	if !isnil(rc.overflow_map) {
		rc.overflow_map.insert_or_get(k, u32(res))
		return
	}
	rc.shared_map.insert_or_get(k, u32(res))
}

@[noinline]
fn (mut rc RelationCache) local_set_noinline(k u64, res Ternary) {
	rc.local_map.set(k, u8(res))
	if isnil(rc.l1_slots) && rc.local_map.count() >= 1024 {
		rc.l1_slots = mem.alloc_noscan_array[RelL1Slot](2048)
		rc.l1_mask = 2047
		if (k >> 62) == 0 && k != 0 {
			l1_idx := fast_mix64(k) & rc.l1_mask
			enc := u64(if u8(res) == 0 { 1 } else { u8(res) }) << 62
			insert_rel_l1_slot(rc.l1_slots, l1_idx, rc.l1_mask, k, enc | k)
		}
	}
}

@[inline]
pub fn (mut rc RelationCache) set_cond(source mem.TypeId, target mem.TypeId, res Ternary, share bool) {
	if res == .unknown {
		return
	}
	k := rel_key(source, target)
	mut skip_backing := false
	if !isnil(rc.l1_slots) && (k >> 62) == 0 && k != 0 {
		l1_idx := fast_mix64(k) & rc.l1_mask
		enc := u64(if u8(res) == 0 { 1 } else { u8(res) }) << 62
		skip_backing = insert_rel_l1_slot(rc.l1_slots, l1_idx, rc.l1_mask, k, enc | k)
	}
	if rc.shared {
		if share && (res == .true_ || res == .false_) && !skip_backing {
			rc.shared_set_noinline(k, res)
		}
		return
	}
	if !skip_backing {
		rc.local_set_noinline(k, res)
	}
}

@[inline]
pub fn (mut rc RelationCache) set_l1_only(source mem.TypeId, target mem.TypeId, res Ternary) {
	rc.set_cond(source, target, res, false)
}

@[inline]
pub fn (mut rc RelationCache) set(source mem.TypeId, target mem.TypeId, res Ternary) {
	rc.set_cond(source, target, res, true)
}

@[inline]
pub fn (rc &RelationCache) count() u64 {
	if rc.shared {
		mut n := u64(0)
		if !isnil(rc.shared_map) {
			n += rc.shared_map.count()
		}
		if !isnil(rc.overflow_map) {
			n += rc.overflow_map.count()
		}
		return n
	}
	return u64(rc.local_map.count())
}

pub fn (mut rc RelationCache) free() {
	if rc.shared {
		if !isnil(rc.shared_map) {
			unsafe {
				rc.shared_map.free()
				free(rc.shared_map)
			}
			rc.shared_map = unsafe { nil }
		}
		if !isnil(rc.overflow_map) {
			unsafe {
				rc.overflow_map.free()
				free(rc.overflow_map)
			}
			rc.overflow_map = unsafe { nil }
		}
		if !isnil(rc.var_coord) {
			unsafe {
				rc.var_coord.free()
				free(rc.var_coord)
			}
			rc.var_coord = unsafe { nil }
		}
	} else {
		rc.local_map.free()
	}
	rc.free_l1()
}

const ef_none = u8(0)
const ef_source = u8(1)
const ef_target = u8(2)
const ef_both = u8(3)
const default_relation_budget = 25000
const max_relation_cache_entries = u64(2_000_000)
const tf_cacheable_rel = tf_structured_type | tf_conditional | tf_indexed_access

struct RelErrorFrame {
	code          u32
	src_ty        mem.TypeId
	tgt_ty        mem.TypeId
	prop_atom     mem.AtomId
	sig_id        mem.SignatureId
	expected_args u32
	got_args      u32
	is_ret        bool
	is_ctor       bool
}

@[nocopy]
struct RelationState {
mut:
	kind                     RelationKind
	arena                    &mem.ScratchArena = unsafe { nil }
	temp_arena               &mem.ScratchArena = unsafe { nil }
	source_stack             []mem.TypeId
	target_stack             []mem.TypeId
	source_identities        []u64
	target_identities        []u64
	source_id_blooms         []u64
	target_id_blooms         []u64
	source_id_non_one        []u8
	target_id_non_one        []u8
	source_id_filled         int
	target_id_filled         int
	maybe_keys               []u64
	maybe_set                mem.FlatMapU64[u8]
	maybe_bloom              u64
	depth                    int
	expand_depth             int
	expanding_flags          u8
	relation_count           int = default_relation_budget
	hit_limit                bool
	hit_depth_cutoff         bool
	error_reason             string
	error_code               u32
	error_src_ty             mem.TypeId
	error_tgt_ty             mem.TypeId
	error_prop_atom          mem.AtomId
	error_args               []string
	error_chain              []RelErrorFrame
	error_node               mem.NodeId
	error_node_override      mem.NodeId
	in_signature             bool
	skip_weak_and_excess     bool
	did_skip_weak_and_excess bool
	union_split_depth        u8
	skip_shared_depth        int  = -1
	fail_slots               &u64 = unsafe { nil }
	fail_mask                u32
	fail_count               u32
	override_count           u8
	override_req_mask        u8
	override_src_0           mem.TypeId
	override_atom_0          mem.AtomId
	override_ty_0            mem.TypeId
	override_src_1           mem.TypeId
	override_atom_1          mem.AtomId
	override_ty_1            mem.TypeId
}

@[inline; noalloc]
fn (s &RelationState) has_override_for(ty mem.TypeId) bool {
	if s.override_count == 0 {
		return false
	}
	return ty == s.override_src_0 || (s.override_count > 1 && ty == s.override_src_1)
}

@[inline; noalloc]
fn (s &RelationState) get_override_for(ty mem.TypeId, atom mem.AtomId) mem.TypeId {
	if s.override_count == 0 {
		return mem.nil_type_id
	}
	if s.override_count > 1 && s.override_src_1 == ty && s.override_atom_1 == atom {
		return s.override_ty_1
	}
	if s.override_src_0 == ty && s.override_atom_0 == atom {
		return s.override_ty_0
	}
	return mem.nil_type_id
}

@[inline; noalloc]
fn (s &RelationState) get_override_for_ex(ty mem.TypeId, atom mem.AtomId) (mem.TypeId, bool) {
	if s.override_count == 0 {
		return mem.nil_type_id, false
	}
	if s.override_count > 1 && s.override_src_1 == ty && s.override_atom_1 == atom {
		return s.override_ty_1, (s.override_req_mask & 2) != 0
	}
	if s.override_src_0 == ty && s.override_atom_0 == atom {
		return s.override_ty_0, (s.override_req_mask & 1) != 0
	}
	return mem.nil_type_id, false
}

@[inline; noalloc]
fn (mut s RelationState) push_override_ex(src mem.TypeId, atom mem.AtomId, ty mem.TypeId, force_req bool) bool {
	if s.override_count == 0 {
		s.override_src_0 = src
		s.override_atom_0 = atom
		s.override_ty_0 = ty
		if force_req {
			s.override_req_mask = s.override_req_mask | u8(1)
		} else {
			s.override_req_mask = s.override_req_mask & ~u8(1)
		}
		s.override_count = 1
		return true
	}
	if s.override_count == 1 {
		s.override_src_1 = src
		s.override_atom_1 = atom
		s.override_ty_1 = ty
		if force_req {
			s.override_req_mask = s.override_req_mask | u8(2)
		} else {
			s.override_req_mask = s.override_req_mask & ~u8(2)
		}
		s.override_count = 2
		return true
	}
	return false
}

@[inline; noalloc]
fn (mut s RelationState) push_override(src mem.TypeId, atom mem.AtomId, ty mem.TypeId) bool {
	return s.push_override_ex(src, atom, ty, false)
}

@[inline; noalloc]
fn (mut s RelationState) pop_override() {
	if s.override_count > 0 {
		s.override_count--
	}
}

@[noinline]
fn (s &RelationState) has_maybe_key_set_slow(k u64) bool {
	return s.maybe_set.contains(k)
}

@[direct_array_access; inline]
fn (s &RelationState) has_maybe_key(k u64) bool {
	if s.maybe_keys.len == 0 {
		return false
	}
	if _unlikely_(s.maybe_set.count() > 0) {
		return s.has_maybe_key_set_slow(k)
	}
	for i in 0 .. s.maybe_keys.len {
		if s.maybe_keys[i] == k {
			return true
		}
	}
	return false
}

@[inline]
fn arena_alloc_rel_slice[T](mut a mem.ScratchArena, cap int, init_len int) []T {
	c := if cap < 16 { 16 } else { cap }
	ptr := a.alloc_raw(uint(c) * uint(sizeof(T)), 8)
	return unsafe {
		array{
			data:         ptr
			len:          init_len
			cap:          c
			element_size: int(sizeof(T))
			flags:        .noscan_data | .nofree | .nogrow
		}
	}
}

@[inline]
fn (mut s RelationState) ensure_temp_arena_ptr() ?&mem.ScratchArena {
	if _likely_(!isnil(s.temp_arena)) {
		mut ta := unsafe { s.temp_arena }
		if _unlikely_(ta.capacity_bytes() == 0) {
			unsafe {
				*ta = mem.new_scratch_arena(4096)
			}
		}
		return ta
	}
	return none
}

@[inline]
fn rel_temp_alloc_empty[T](mut a mem.ScratchArena, cap int) []T {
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
fn rel_temp_push[T](mut arr []T, mut a mem.ScratchArena, v T) {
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

fn arena_grow_rel_slice[T](mut arr []T, mut a mem.ScratchArena, min_cap int) {
	mut new_cap := if arr.cap > 0 { arr.cap * 2 } else { 16 }
	if new_cap < min_cap {
		new_cap = min_cap
	}
	elem_sz := uint(sizeof(T))
	ptr := a.alloc_raw(uint(new_cap) * elem_sz, 8)
	if arr.len > 0 && !isnil(arr.data) {
		unsafe {
			C.memcpy(ptr, arr.data, uint(arr.len) * elem_sz)
		}
	}
	unsafe {
		arr = array{
			data:         ptr
			len:          arr.len
			cap:          new_cap
			element_size: int(elem_sz)
			flags:        .noscan_data | .nofree | .nogrow
		}
	}
}

@[noinline]
fn (mut s RelationState) push_maybe_key_slow(k u64) {
	if !isnil(s.arena) {
		if s.maybe_keys.len >= s.maybe_keys.cap {
			mut a := unsafe { s.arena }
			arena_grow_rel_slice[u64](mut s.maybe_keys, mut a, s.maybe_keys.len + 1)
		}
		unsafe {
			(&u64(s.maybe_keys.data))[s.maybe_keys.len] = k
			s.maybe_keys.len++
		}
	} else {
		s.maybe_keys << k
	}
	if s.maybe_set.count() > 0 {
		s.maybe_set.set(k, 1)
	} else if s.maybe_keys.len > 48 {
		for mk in s.maybe_keys {
			s.maybe_set.set(mk, 1)
		}
	}
}

@[noinline]
fn (mut s RelationState) push_stacks_slow(source mem.TypeId, target mem.TypeId) {
	if !isnil(s.arena) {
		mut a := unsafe { s.arena }
		if s.source_stack.len >= s.source_stack.cap {
			arena_grow_rel_slice[mem.TypeId](mut s.source_stack, mut a, s.source_stack.len + 1)
		}
		if s.target_stack.len >= s.target_stack.cap {
			arena_grow_rel_slice[mem.TypeId](mut s.target_stack, mut a, s.target_stack.len + 1)
		}
		unsafe {
			(&mem.TypeId(s.source_stack.data))[s.source_stack.len] = source
			s.source_stack.len++
			(&mem.TypeId(s.target_stack.data))[s.target_stack.len] = target
			s.target_stack.len++
		}
		return
	}
	s.source_stack << source
	s.target_stack << target
}

@[noinline]
fn (mut s RelationState) pop_stacks_slow() {
	unsafe {
		if s.source_stack.len > 0 {
			s.source_stack.len--
		}
		if s.target_stack.len > 0 {
			s.target_stack.len--
		}
		if s.source_identities.len > s.source_stack.len {
			s.source_identities.len = s.source_stack.len
		}
		if s.target_identities.len > s.target_stack.len {
			s.target_identities.len = s.target_stack.len
		}
		if s.source_id_filled > s.source_stack.len {
			s.source_id_filled = s.source_stack.len
		}
		if s.target_id_filled > s.target_stack.len {
			s.target_id_filled = s.target_stack.len
		}
	}
}

@[inline]
fn (mut s RelationState) push_maybe_key(k u64) {
	if _likely_(s.maybe_set.count() == 0 && s.maybe_keys.len < 48 && s.maybe_keys.len < s.maybe_keys.cap) {
		n := s.maybe_keys.len
		unsafe {
			(&u64(s.maybe_keys.data))[n] = k
			s.maybe_keys.len = n + 1
		}
		return
	}
	s.push_maybe_key_slow(k)
}

@[noinline]
fn (mut s RelationState) clear_fail_set_slow() {
	if !isnil(s.fail_slots) && s.fail_mask > 0 {
		unsafe {
			C.memset(s.fail_slots, 0, u64(s.fail_mask + 1) * sizeof(u64))
		}
	}
	s.fail_count = 0
}

@[inline]
fn (s &RelationState) fail_slot_contains(k u64) bool {
	if isnil(s.fail_slots) || s.fail_mask == 0 || k == 0 {
		return false
	}
	mask := u64(s.fail_mask)
	mut idx := fast_mix64(k) & mask
	for {
		slot := unsafe { s.fail_slots[idx] }
		if slot == 0 {
			return false
		}
		if slot == k {
			return true
		}
		idx = (idx + 1) & mask
	}
	return false
}

@[noinline]
fn (s &RelationState) has_fail_key_slow(source mem.TypeId, target mem.TypeId, skip_we bool) bool {
	base_k := (u64(u32(source)) << 32) | u64(u32(target))
	if base_k == 0 {
		return false
	}
	k1 := base_k | (u64(1) << 63)
	if s.fail_slot_contains(k1) {
		return true
	}
	if !skip_we {
		return s.fail_slot_contains(base_k)
	}
	return false
}

@[noinline]
fn (mut s RelationState) add_fail_key_slow(source mem.TypeId, target mem.TypeId, skip_we bool) {
	if isnil(s.arena) {
		return
	}
	base_k := (u64(u32(source)) << 32) | u64(u32(target))
	if base_k == 0 {
		return
	}
	k := if skip_we { base_k | (u64(1) << 63) } else { base_k }
	if isnil(s.fail_slots) {
		init_cap := u32(256)
		ptr := s.arena.alloc_zeroed(u64(init_cap) * sizeof(u64), 8)
		s.fail_slots = unsafe { &u64(ptr) }
		s.fail_mask = init_cap - 1
	} else if u64(s.fail_count + 1) * 2 > u64(s.fail_mask) + 1 {
		old_cap := u64(s.fail_mask) + 1
		if old_cap >= 65536 {
			if u64(s.fail_count) * 4 >= old_cap * 3 {
				return
			}
		} else {
			new_cap := old_cap * 2
			new_ptr := unsafe { &u64(s.arena.alloc_zeroed(new_cap * sizeof(u64), 8)) }
			new_mask := new_cap - 1
			for i in 0 .. old_cap {
				ek := unsafe { s.fail_slots[i] }
				if ek == 0 {
					continue
				}
				mut nidx := fast_mix64(ek) & new_mask
				for unsafe { new_ptr[nidx] } != 0 {
					nidx = (nidx + 1) & new_mask
				}
				unsafe {
					new_ptr[nidx] = ek
				}
			}
			s.fail_slots = new_ptr
			s.fail_mask = u32(new_mask)
		}
	}
	mask := u64(s.fail_mask)
	mut idx := fast_mix64(k) & mask
	for {
		slot := unsafe { s.fail_slots[idx] }
		if slot == k {
			return
		}
		if slot == 0 {
			unsafe {
				s.fail_slots[idx] = k
			}
			s.fail_count++
			return
		}
		idx = (idx + 1) & mask
	}
}

@[noinline]
fn (mut s RelationState) reset_for_call_alloc_slow() {
	if s.source_stack.cap < max_relation_depth + 4 {
		unsafe {
			s.source_stack.free()
			s.target_stack.free()
			s.source_identities.free()
			s.target_identities.free()
			s.source_id_blooms.free()
			s.target_id_blooms.free()
			s.source_id_non_one.free()
			s.target_id_non_one.free()
		}
		s.source_stack = []mem.TypeId{cap: max_relation_depth + 4}
		s.target_stack = []mem.TypeId{cap: max_relation_depth + 4}
		s.source_identities = []u64{cap: max_relation_depth + 4}
		s.target_identities = []u64{cap: max_relation_depth + 4}
		s.source_id_blooms = []u64{cap: max_relation_depth + 4}
		s.target_id_blooms = []u64{cap: max_relation_depth + 4}
		s.source_id_non_one = []u8{cap: max_relation_depth + 4}
		s.target_id_non_one = []u8{cap: max_relation_depth + 4}
		s.source_id_filled = 0
		s.target_id_filled = 0
	} else {
		unsafe {
			s.source_stack.len = 0
			s.target_stack.len = 0
			s.source_identities.len = 0
			s.target_identities.len = 0
			s.source_id_blooms.len = 0
			s.target_id_blooms.len = 0
			s.source_id_non_one.len = 0
			s.target_id_non_one.len = 0
		}
		s.source_id_filled = 0
		s.target_id_filled = 0
	}
	if s.maybe_keys.cap < 64 {
		unsafe {
			s.maybe_keys.free()
		}
		s.maybe_keys = []u64{cap: 64}
	} else if s.maybe_keys.len > 0 {
		unsafe {
			s.maybe_keys.len = 0
		}
	}
	if s.maybe_set.count() > 0 {
		big := s.maybe_set.count() > 512
		s.maybe_set.clear()
		if big {
			s.maybe_set.shrink_to_fit()
		}
	}
	if s.error_args.len > 0 {
		s.error_args.clear()
	}
	if s.error_chain.len > 0 {
		s.error_chain.clear()
	}
}

@[inline]
fn (mut s RelationState) reset_for_call_with_arenas(kind RelationKind, error_node mem.NodeId, arena_ptr &mem.ScratchArena, temp_ptr &mem.ScratchArena) {
	s.kind = kind
	s.temp_arena = unsafe { temp_ptr }
	if _unlikely_(!isnil(s.temp_arena) && s.temp_arena.used_bytes() > 32768) {
		mut ta := unsafe { s.temp_arena }
		ta.reset()
	}
	if _likely_(!isnil(arena_ptr)) {
		if _likely_(s.arena == arena_ptr && s.source_stack.cap >= max_relation_depth + 4
			&& s.maybe_keys.cap >= 64 && s.arena.used_bytes() <= 8192) {
			unsafe {
				s.source_stack.len = 0
				s.target_stack.len = 0
				s.source_identities.len = 0
				s.target_identities.len = 0
				s.source_id_blooms.len = 0
				s.target_id_blooms.len = 0
				s.source_id_non_one.len = 0
				s.target_id_non_one.len = 0
				s.maybe_keys.len = 0
			}
			s.source_id_filled = 0
			s.target_id_filled = 0
		} else {
			s.arena = unsafe { arena_ptr }
			s.arena.reset()
			s.source_stack = arena_alloc_rel_slice[mem.TypeId](mut s.arena, max_relation_depth + 4,
				0)
			s.target_stack = arena_alloc_rel_slice[mem.TypeId](mut s.arena, max_relation_depth + 4,
				0)
			s.source_identities = arena_alloc_rel_slice[u64](mut s.arena, max_relation_depth + 4,
				0)
			s.target_identities = arena_alloc_rel_slice[u64](mut s.arena, max_relation_depth + 4,
				0)
			s.source_id_blooms = arena_alloc_rel_slice[u64](mut s.arena, max_relation_depth + 4,
				0)
			s.target_id_blooms = arena_alloc_rel_slice[u64](mut s.arena, max_relation_depth + 4,
				0)
			s.source_id_non_one = arena_alloc_rel_slice[u8](mut s.arena, max_relation_depth + 4,
				0)
			s.target_id_non_one = arena_alloc_rel_slice[u8](mut s.arena, max_relation_depth + 4,
				0)
			s.source_id_filled = 0
			s.target_id_filled = 0
			s.maybe_keys = arena_alloc_rel_slice[u64](mut s.arena, 64, 0)
			s.fail_slots = unsafe { nil }
			s.fail_mask = 0
			s.fail_count = 0
		}
		if _unlikely_(s.fail_count > 0) {
			s.clear_fail_set_slow()
		}
		if _unlikely_(s.maybe_set.count() > 0) {
			big := s.maybe_set.count() > 512
			s.maybe_set.clear()
			if big {
				s.maybe_set.shrink_to_fit()
			}
		}
		if _unlikely_(s.error_args.len > 0) {
			s.error_args.clear()
		}
		if _unlikely_(s.error_chain.len > 0) {
			s.error_chain.clear()
		}
	} else if _likely_(s.source_stack.cap >= max_relation_depth + 4 && s.maybe_keys.cap >= 64
		&& s.maybe_set.count() == 0 && s.error_args.len == 0 && s.error_chain.len == 0) {
		unsafe {
			s.source_stack.len = 0
			s.target_stack.len = 0
			s.source_identities.len = 0
			s.target_identities.len = 0
			s.source_id_blooms.len = 0
			s.target_id_blooms.len = 0
			s.source_id_non_one.len = 0
			s.target_id_non_one.len = 0
			s.maybe_keys.len = 0
		}
		s.source_id_filled = 0
		s.target_id_filled = 0
	} else {
		s.reset_for_call_alloc_slow()
	}
	s.depth = 0
	s.expand_depth = 0
	s.expanding_flags = ef_none
	s.maybe_bloom = 0
	s.relation_count = default_relation_budget
	s.hit_limit = false
	s.hit_depth_cutoff = false
	s.error_reason = ''
	s.error_code = 0
	s.error_src_ty = mem.nil_type_id
	s.error_tgt_ty = mem.nil_type_id
	s.error_prop_atom = mem.empty_atom_id
	s.error_node = error_node
	s.error_node_override = mem.nil_node_id
	s.in_signature = false
	s.skip_weak_and_excess = false
	s.did_skip_weak_and_excess = false
	s.union_split_depth = 0
	s.skip_shared_depth = -1
	s.override_count = 0
}

@[direct_array_access]
fn (mut s RelationState) reset_maybe_stack(maybe_start int, mark_succeeded bool, allow_share bool, mut c Checker, cache_idx int) {
	can_cache := mark_succeeded && !s.hit_limit && !s.hit_depth_cutoff
		&& !s.did_skip_weak_and_excess && s.depth <= 12 && s.override_count == 0
		&& !c.in_variance_probe && c.rel_write_count < max_relation_cache_entries
	has_maybe_set := s.maybe_set.count() > 0
	if maybe_start == 0 && has_maybe_set {
		s.maybe_set.clear()
	}
	for i := maybe_start; i < s.maybe_keys.len; i++ {
		mk := s.maybe_keys[i]
		if maybe_start > 0 && has_maybe_set {
			fm64_del_reset(mut s.maybe_set, mk)
		}
		if can_cache && c.rel_write_count < max_relation_cache_entries {
			ms := mem.TypeId(u32(mk >> 32))
			mt := mem.TypeId(u32(mk))
			msd := c.store.types.get_unchecked(u32(ms))
			mtd := c.store.types.get_unchecked(u32(mt))
			if (msd.flags & tf_cacheable_rel) != 0 && (mtd.flags & tf_cacheable_rel) != 0 {
				not_res := c.resolving_members.count() == 0
					|| !c.any_resolving_rel_member_slow(ms, mt, msd, mtd)
				if !not_res {
					continue
				}
				promote := allow_share && (i - maybe_start) <= 3
					&& c.resolving_members.count() == 0
					&& c.resolving_declared_symbols.count() == 0
					&& can_share_relation(s.depth, msd, mtd)
				if promote {
					c.relations[cache_idx].set(ms, mt, .true_)
				} else {
					c.relations[cache_idx].set_l1_only(ms, mt, .true_)
				}
				c.rel_write_count++
			}
		}
	}
	s.maybe_keys.trim(maybe_start)
}

fn (c &Checker) recursion_identity_target(ty mem.TypeId) mem.TypeId {
	mut cur := ty
	for _ in 0 .. 8 {
		if cur == mem.nil_type_id {
			break
		}
		d := c.store.types.get_unchecked(u32(cur))
		if (d.flags & tf_indexed_access) != 0 && d.type0 != mem.nil_type_id {
			cur = d.type0
			continue
		}
		if (d.object_flags & (of_instantiated | of_mapped)) == (of_instantiated | of_mapped) {
			ex := c.store.type_extra_of(d)
			if ex.type2 != mem.nil_type_id {
				td := c.store.types.get_unchecked(u32(ex.type2))
				if td.symbol_id() != nil_global_symbol_id || (td.flags & tf_intersection) != 0 {
					cur = ex.type2
					continue
				}
			}
		}
		break
	}
	return cur
}

@[inline]
fn recursion_identity_from_data(d &TypeData) u64 {
	if (d.flags & tf_object) != 0 && (d.object_flags & (of_object_literal | of_array_literal)) == 0 {
		if d.symbol != nil_global_symbol_id && (d.object_flags & of_anonymous) == 0 {
			return (u64(1) << 56) | u64(d.symbol)
		}
		if (d.object_flags & (of_tuple | of_reference)) != 0 && d.type0 != mem.nil_type_id {
			return (u64(2) << 56) | u64(u32(d.type0))
		}
	}
	if (d.flags & tf_type_parameter) != 0 && d.symbol != nil_global_symbol_id {
		return (u64(1) << 56) | u64(d.symbol)
	}
	if (d.flags & tf_conditional) != 0 && d.scalar0 != 0 {
		return (u64(3) << 56) | u64(d.scalar0)
	}
	return 0
}

fn (c &Checker) recursion_identity_from_target(t mem.TypeId) u64 {
	if t == mem.nil_type_id {
		return 0
	}
	return recursion_identity_from_data(c.store.types.get_unchecked(u32(t)))
}

@[inline; noalloc]
fn can_share_relation(depth int, sd &TypeData, td &TypeData) bool {
	return depth <= 6
		&& (sd.flags & (tf_object | tf_union | tf_intersection | tf_conditional | tf_indexed_access)) != 0
		&& (td.flags & (tf_object | tf_union | tf_intersection | tf_conditional | tf_indexed_access)) != 0
		&& ((sd.object_flags | td.object_flags) & (of_fresh_literal | of_object_literal | of_array_literal | of_jsx_attributes | of_anonymous)) == 0
}

@[noinline]
fn (c &Checker) has_matching_recursion_identity(ty mem.TypeId, identity u64) bool {
	if identity == 0 || ty == mem.nil_type_id {
		return false
	}
	d0 := c.store.types.get_unchecked(u32(ty))
	if (d0.flags & (tf_indexed_access | tf_intersection)) == 0
		&& (d0.object_flags & of_mapped) == 0 {
		return recursion_identity_from_data(d0) == identity
	}
	target := c.recursion_identity_target(ty)
	if target == mem.nil_type_id {
		return false
	}
	d := c.store.types.get_unchecked(u32(target))
	if (d.flags & tf_intersection) != 0 {
		for i in 0 .. d.scalar1 {
			if c.has_matching_recursion_identity(c.store.type_list_at(d.scalar0 + i), identity) {
				return true
			}
		}
		return false
	}
	return recursion_identity_from_data(d) == identity
}

@[noinline]
fn (c &Checker) recursion_identity_cached_slow(st_ty mem.TypeId) u64 {
	target := c.recursion_identity_target(st_ty)
	if target == mem.nil_type_id {
		return 1
	}
	d := c.store.types.get_unchecked(u32(target))
	if (d.flags & tf_intersection) != 0 {
		mut bloom := u64(1) << 63
		for i in 0 .. d.scalar1 {
			m_ty := c.store.type_list_at(d.scalar0 + i)
			md := c.store.types.get_unchecked(u32(m_ty))
			mut mid := u64(0)
			if (md.flags & (tf_indexed_access | tf_intersection)) == 0
				&& (md.object_flags & of_mapped) == 0 {
				mid = recursion_identity_from_data(md)
			} else {
				mt := c.recursion_identity_target(m_ty)
				if mt != mem.nil_type_id {
					mtd := c.store.types.get_unchecked(u32(mt))
					if (mtd.flags & tf_intersection) != 0 {
						return 2
					}
					mid = recursion_identity_from_data(mtd)
				}
			}
			if mid != 0 {
				bloom |= u64(1) << (u32(fast_mix64(mid)) % 63)
			}
		}
		return bloom
	}
	id := recursion_identity_from_data(d)
	return if id == 0 { u64(1) } else { id }
}

@[inline]
fn (c &Checker) recursion_identity_cached(st_ty mem.TypeId) u64 {
	if st_ty == mem.nil_type_id {
		return 1
	}
	d0 := c.store.types.get_unchecked(u32(st_ty))
	if (d0.flags & (tf_indexed_access | tf_intersection)) == 0
		&& (d0.object_flags & of_mapped) == 0 {
		id := recursion_identity_from_data(d0)
		return if id == 0 { u64(1) } else { id }
	}
	return c.recursion_identity_cached_slow(st_ty)
}

@[noinline]
fn (c &Checker) is_deeply_nested_match_slow(st_ty mem.TypeId, sid u64, id_bloom_bit u64, identity u64) bool {
	if sid == 2 {
		return c.has_matching_recursion_identity(st_ty, identity)
	}
	return (sid & id_bloom_bit) != 0 && c.has_matching_recursion_identity(st_ty, identity)
}

@[noinline]
fn (c &Checker) is_deeply_nested_slow_target(ty mem.TypeId, stack &[]mem.TypeId, mut identities []u64, mut id_blooms []u64, mut id_non_one []u8, id_filled_in int, arena_ptr &mem.ScratchArena) (bool, int) {
	target := c.recursion_identity_target(ty)
	if target == mem.nil_type_id {
		return false, id_filled_in
	}
	d := c.store.types.get_unchecked(u32(target))
	if (d.flags & tf_intersection) != 0 {
		mut filled := id_filled_in
		for i in 0 .. d.scalar1 {
			hit, nf := c.is_deeply_nested_type(c.store.type_list_at(d.scalar0 + i), stack,
				mut identities, mut id_blooms, mut id_non_one, filled, arena_ptr)
			filled = nf
			if hit {
				return true, filled
			}
		}
		return false, filled
	}
	identity := recursion_identity_from_data(d)
	if identity == 0 {
		return false, id_filled_in
	}
	return c.is_deeply_nested_with_identity(identity, stack, mut identities, mut id_blooms,
		mut id_non_one, id_filled_in, arena_ptr)
}

@[noinline]
fn ensure_and_zero_identities_slow(mut identities []u64, arena_ptr &mem.ScratchArena, n int) {
	old_len := identities.len
	if n > identities.cap {
		if !isnil(arena_ptr) {
			mut ma := unsafe { arena_ptr }
			arena_grow_rel_slice[u64](mut identities, mut ma, n)
		} else {
			unsafe { identities.ensure_cap(n) }
		}
	}
	unsafe {
		id_ptr := &u64(identities.data)
		for j in old_len .. n {
			id_ptr[j] = 0
		}
		identities.len = n
	}
}

@[noinline]
fn ensure_id_summary_cap_slow(mut id_blooms []u64, mut id_non_one []u8, arena_ptr &mem.ScratchArena, n int) {
	if n > id_blooms.cap {
		if !isnil(arena_ptr) {
			mut ma := unsafe { arena_ptr }
			arena_grow_rel_slice[u64](mut id_blooms, mut ma, n)
		} else {
			unsafe { id_blooms.ensure_cap(n) }
		}
	}
	if n > id_non_one.cap {
		if !isnil(arena_ptr) {
			mut ma := unsafe { arena_ptr }
			arena_grow_rel_slice[u8](mut id_non_one, mut ma, n)
		} else {
			unsafe { id_non_one.ensure_cap(n) }
		}
	}
}

@[direct_array_access; noinline]
fn (c &Checker) is_deeply_nested_with_identity(identity u64, stack &[]mem.TypeId, mut identities []u64, mut id_blooms []u64, mut id_non_one []u8, id_filled_in int, arena_ptr &mem.ScratchArena) (bool, int) {
	n := stack.len
	s_ptr := unsafe { &mem.TypeId(stack.data) }
	if n == 5 {
		if unsafe {
			u32(s_ptr[0]) > u32(s_ptr[1]) || u32(s_ptr[1]) > u32(s_ptr[2])
				|| u32(s_ptr[2]) > u32(s_ptr[3]) || u32(s_ptr[3]) > u32(s_ptr[4])
		} {
			return false, id_filled_in
		}
	}
	if identities.len < n {
		if n == identities.len + 1 && n <= identities.cap {
			unsafe {
				(&u64(identities.data))[identities.len] = 0
				identities.len = n
			}
		} else {
			ensure_and_zero_identities_slow(mut identities, arena_ptr, n)
		}
	}
	id_ptr := unsafe { &u64(identities.data) }
	limit := n - 1
	unsafe {
		id_ptr[limit] = identity
	}
	mut filled := id_filled_in
	id_bloom_bit := u64(1) << (u32(fast_mix64(identity)) % 63)
	if n >= 6 {
		if _unlikely_(limit > id_blooms.cap || limit > id_non_one.cap) {
			ensure_id_summary_cap_slow(mut id_blooms, mut id_non_one, arena_ptr, limit)
		}
		b_ptr := unsafe { &u64(id_blooms.data) }
		c_ptr := unsafe { &u8(id_non_one.data) }
		if filled < limit {
			mut cur_b := if filled > 0 { unsafe { b_ptr[filled - 1] } } else { u64(0) }
			mut cur_c := if filled > 0 { unsafe { c_ptr[filled - 1] } } else { u8(0) }
			for k in filled .. limit {
				mut sid_k := unsafe { id_ptr[k] }
				if sid_k == 0 {
					sid_k = c.recursion_identity_cached(unsafe { s_ptr[k] })
					unsafe {
						id_ptr[k] = sid_k
					}
				}
				if sid_k != 1 {
					if cur_c < 255 {
						cur_c++
					}
					if sid_k == 2 {
						cur_b = ~u64(0)
					} else if (sid_k >> 63) != 0 {
						cur_b |= sid_k & u64(0x7fff_ffff_ffff_ffff)
					} else {
						cur_b |= u64(1) << (u32(fast_mix64(sid_k)) % 63)
					}
				}
				unsafe {
					b_ptr[k] = cur_b
					c_ptr[k] = cur_c
				}
			}
			filled = limit
			unsafe {
				id_blooms.len = filled
				id_non_one.len = filled
			}
		}
		if unsafe { c_ptr[limit - 1] } < 4 {
			return false, filled
		}
		last_b := unsafe { b_ptr[limit - 1] }
		if (last_b & id_bloom_bit) == 0 && (last_b >> 63) == 0 {
			return false, filled
		}
	}
	mut count := 0
	mut last_id := u32(0)
	for i in 0 .. limit {
		if count + (n - i) < 5 {
			return false, filled
		}
		st_ty := unsafe { s_ptr[i] }
		sid := unsafe { id_ptr[i] }
		mut matched := false
		if sid == 0 {
			csid := c.recursion_identity_cached(st_ty)
			unsafe {
				id_ptr[i] = csid
			}
			if csid == identity {
				matched = true
			} else if (csid >> 63) != 0 {
				matched = (csid & id_bloom_bit) != 0
					&& c.has_matching_recursion_identity(st_ty, identity)
			} else if csid == 2 {
				matched = c.has_matching_recursion_identity(st_ty, identity)
			}
		} else if sid == identity {
			matched = true
		} else if (sid >> 63) != 0 {
			matched = (sid & id_bloom_bit) != 0
				&& c.has_matching_recursion_identity(st_ty, identity)
		} else if sid == 2 {
			matched = c.has_matching_recursion_identity(st_ty, identity)
		}
		if !matched {
			continue
		}
		if u32(st_ty) >= last_id {
			count++
			if count >= 5 {
				return true, filled
			}
		}
		last_id = u32(st_ty)
	}
	return count >= 4 && u32(unsafe { s_ptr[limit] }) >= last_id, filled
}

@[direct_array_access; noinline]
fn (c &Checker) is_deeply_nested_type(ty mem.TypeId, stack &[]mem.TypeId, mut identities []u64, mut id_blooms []u64, mut id_non_one []u8, id_filled_in int, arena_ptr &mem.ScratchArena) (bool, int) {
	if stack.len < 5 || ty == mem.nil_type_id {
		return false, id_filled_in
	}
	d0 := c.store.types.get_unchecked(u32(ty))
	if (d0.flags & (tf_indexed_access | tf_intersection)) == 0
		&& (d0.object_flags & of_mapped) == 0 {
		identity := recursion_identity_from_data(d0)
		if identity == 0 {
			return false, id_filled_in
		}
		return c.is_deeply_nested_with_identity(identity, stack, mut identities, mut id_blooms,
			mut id_non_one, id_filled_in, arena_ptr)
	}
	return c.is_deeply_nested_slow_target(ty, stack, mut identities, mut id_blooms,
		mut id_non_one, id_filled_in, arena_ptr)
}

// ============================================================================
// Public Relation Entrypoints on Checker
// ============================================================================

pub fn (mut c Checker) is_type_identical_to(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .identical, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_subtype_of(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .subtype, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_strict_subtype_of(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .strict_subtype, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_assignable_to(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .assignable, mem.nil_node_id, false)
}

pub fn (mut c Checker) is_type_comparable_to(source mem.TypeId, target mem.TypeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .comparable, mem.nil_node_id, false)
}

pub fn (mut c Checker) check_type_assignable_to(source mem.TypeId, target mem.TypeId, error_node mem.NodeId) bool {
	if source == target {
		return true
	}
	return c.check_type_related_to(source, target, .assignable, error_node, error_node != mem.nil_node_id)
}

@[noinline]
fn (mut c Checker) check_rel_unpooled_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, kind RelationKind, error_node mem.NodeId, use_direct_slow bool) (Ternary, bool) {
	c.rel_scratch_used++
	mut state := RelationState{
		kind:           kind
		error_node:     error_node
		relation_count: default_relation_budget
	}
	res := if use_direct_slow {
		c.relate_types_slow(source, target, sd, td, mut state)
	} else {
		c.relate_types(source, target, mut state)
	}
	c.rel_scratch_used--
	hit_limit := state.hit_limit
	state.maybe_set.free()
	unsafe {
		state.source_stack.free()
		state.target_stack.free()
		state.source_identities.free()
		state.target_identities.free()
		state.source_id_blooms.free()
		state.target_id_blooms.free()
		state.source_id_non_one.free()
		state.target_id_non_one.free()
		state.maybe_keys.free()
		state.error_args.free()
		state.error_chain.free()
	}
	return res, hit_limit
}

@[noinline]
fn (mut s RelationState) push_error_frame(frame RelErrorFrame) {
	if s.error_node == mem.nil_node_id || s.error_chain.len >= 12 {
		return
	}
	s.error_chain << frame
}

@[noinline]
fn (mut s RelationState) truncate_error_chain(saved_len int) {
	if s.error_chain.len > saved_len {
		unsafe {
			s.error_chain.len = saved_len
		}
	}
}

@[noinline]
fn (mut c Checker) has_exact_optional_unassignable_prop(source mem.TypeId, target mem.TypeId) bool {
	if !c.exact_optional_property_types() || !c.strict_null_checks() {
		return false
	}
	sd := c.store.types.get_unchecked(u32(source))
	td := c.store.types.get_unchecked(u32(target))
	if (sd.flags & tf_object) == 0 || (td.flags & tf_object) == 0 {
		return false
	}
	if sd.kind == .tuple && td.kind == .tuple {
		return false
	}
	tm := c.resolve_structured_type_members(target)
	sm := c.resolve_structured_type_members(source)
	for ti in 0 .. tm.props_len {
		tp := c.store.prop_at(tm.props_start + ti)
		if !tp.is_optional() || c.type_includes_undefined(tp.prop_type) {
			continue
		}
		if sp := c.store.find_property_in_members(sm, tp.name_atom) {
			if !sp.is_optional() && c.type_includes_undefined(sp.prop_type) {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) build_rel_error_chain_diag(top &diag.Diagnostic, frames []RelErrorFrame) []diag.Diagnostic {
	if frames.len == 0 {
		return []diag.Diagnostic{}
	}
	mut cur := []diag.Diagnostic{}
	for idx := 0; idx < frames.len; idx++ {
		f := frames[idx]
		f_args := c.materialize_relation_frame_args(f)
		mut d := diag.new_diagnostic_by_code(top.file_id, top.file_name, top.start, top.length,
			f.code, ...f_args)
		if cur.len > 0 {
			d.message_chain = cur
		}
		cur = [d]
	}
	return cur
}

@[noinline]
fn (mut c Checker) materialize_relation_frame_args(f RelErrorFrame) []string {
	return match f.code {
		1224 {
			mut sb := strings.new_builder(64)
			c.write_sig_core_to_builder(mut sb, f.sig_id, 0, true)
			[sb.str()]
		}
		1226 {
			[c.format_sig_predicate_rel(mem.SignatureId(f.src_ty)),
				c.format_sig_predicate_rel(mem.SignatureId(f.tgt_ty))]
		}
		2201 {
			['${c.atom_text(f.prop_atom)}()']
		}
		2325 {
			[c.atom_text(f.prop_atom), c.type_to_string(f.src_ty), c.type_to_string(f.tgt_ty)]
		}
		2326, 2442 {
			[c.atom_text(f.prop_atom)]
		}
		2327, 2443, 2444, 2741 {
			[c.atom_text(f.prop_atom), c.type_to_string(f.src_ty), c.type_to_string(f.tgt_ty)]
		}
		2353 {
			[c.atom_text(f.prop_atom), c.type_to_string(f.tgt_ty)]
		}
		2517 {
			[]string{}
		}
		2658 {
			mut sb := strings.new_builder(64)
			if f.is_ctor && c.store.get_sig(f.sig_id).kind != .construct {
				sb.write_string('new ')
			}
			c.write_sig_core_to_builder(mut sb, f.sig_id, 0, false)
			[c.type_to_string(f.src_ty), sb.str()]
		}
		2849 {
			['${f.expected_args}', '${f.got_args}']
		}
		else {
			[c.type_to_string(f.src_ty), c.type_to_string(f.tgt_ty)]
		}
	}
}

@[noinline]
fn (mut c Checker) format_sig_predicate_rel(sig_id mem.SignatureId) string {
	pred := c.get_sig_predicate(sig_id)
	target_str := if pred.target_type != mem.nil_type_id {
		c.type_to_string(pred.target_type)
	} else {
		''
	}
	return match pred.kind {
		.this {
			'this is ${target_str}'
		}
		.asserts_this {
			if target_str.len > 0 { 'asserts this is ${target_str}' } else { 'asserts this' }
		}
		.identifier {
			'${c.atom_text(pred.param_name)} is ${target_str}'
		}
		.asserts_ident {
			name := c.atom_text(pred.param_name)
			if target_str.len > 0 { 'asserts ${name} is ${target_str}' } else { 'asserts ${name}' }
		}
	}
}

@[noinline]
fn (mut c Checker) push_prop_error_chain(prop_atom mem.AtomId, s_prop_ty mem.TypeId, t_prop_ty mem.TypeId, prev_chain_len int, mut state RelationState) {
	if state.error_node == mem.nil_node_id {
		return
	}
	if state.error_chain.len == prev_chain_len {
		s_err := c.get_widened_type_for_error_reporting(s_prop_ty, t_prop_ty)
		state.push_error_frame(RelErrorFrame{
			code:   2322
			src_ty: s_err
			tgt_ty: t_prop_ty
		})
	} else if state.error_chain.len > prev_chain_len && state.error_chain[state.error_chain.len - 1].is_ret {
		state.push_error_frame(RelErrorFrame{
			code:      2201
			prop_atom: prop_atom
		})
		return
	} else if state.error_chain.len > prev_chain_len
		&& ((state.error_chain.len == prev_chain_len + 1
			&& state.error_chain[state.error_chain.len - 1].code == 2849)
			|| state.error_chain[state.error_chain.len - 1].code in [u32(1224), 1226]) {
		s_err := c.get_widened_type_for_error_reporting(s_prop_ty, t_prop_ty)
		state.push_error_frame(RelErrorFrame{
			code:   2322
			src_ty: s_err
			tgt_ty: t_prop_ty
		})
	}
	state.push_error_frame(RelErrorFrame{
		code:      2326
		prop_atom: prop_atom
	})
}

@[direct_array_access; noinline]
fn (mut c Checker) rel_limit_record(source mem.TypeId, target mem.TypeId, kind RelationKind, err_mode bool) {
	if c.in_variance_probe || c.resolving_members.count() > 0
		|| c.resolving_declared_symbols.count() > 0 || c.rules.file_gen == 0
		|| c.relations.len == 0 {
		return
	}
	mut wa := c.relations[0].ensure_worker_rel_arenas_ptr()
	if isnil(wa.limit_cache) {
		wa.limit_cache = mem.alloc_noscan_array[RelLimitSlot](rel_limit_cache_slots)
	}
	k := (u64(u32(source)) << 32) | u64(u32(target))
	gen := c.rules.file_gen
	kind_u := u32(kind) & 7
	dseq_u := (c.def_cycle_seq & 0x0fff_ffff) << 4
	meta := dseq_u | (if err_mode { u32(8) } else { u32(0) }) | kind_u
	h := fast_mix64(k ^ (u64(kind_u) * u64(0x9e37_79b9_7f4a_7c15)))
	idx := int(h & u64(rel_limit_cache_slots - 1))
	for step in 0 .. 4 {
		i := (idx + step) & (rel_limit_cache_slots - 1)
		mut slot := unsafe { &wa.limit_cache[i] }
		if slot.gen == gen && slot.key == k && (slot.meta & 7) == kind_u {
			// Keep err_mode=false (stronger: probe hit limit) over err_mode=true.
			if (slot.meta & 8) == 0 && err_mode {
				return
			}
			slot.meta = meta
			c.rules.saw_rel_limit = true
			return
		}
		if slot.gen != gen {
			slot.key = k
			slot.gen = gen
			slot.meta = meta
			c.rules.saw_rel_limit = true
			return
		}
	}
	mut slot := unsafe { &wa.limit_cache[idx] }
	slot.key = k
	slot.gen = gen
	slot.meta = meta
	c.rules.saw_rel_limit = true
}

@[direct_array_access; noinline]
fn (c &Checker) rel_limit_hit(source mem.TypeId, target mem.TypeId, kind RelationKind, err_mode bool) bool {
	if c.in_variance_probe || c.resolving_members.count() > 0
		|| c.resolving_declared_symbols.count() > 0 || c.relations.len == 0 {
		return false
	}
	wa := c.relations[0].worker_rel_arenas
	if isnil(wa) || isnil(wa.limit_cache) {
		return false
	}
	k := (u64(u32(source)) << 32) | u64(u32(target))
	gen := c.rules.file_gen
	kind_u := u32(kind) & 7
	dseq_u := (c.def_cycle_seq & 0x0fff_ffff) << 4
	h := fast_mix64(k ^ (u64(kind_u) * u64(0x9e37_79b9_7f4a_7c15)))
	idx := int(h & u64(rel_limit_cache_slots - 1))
	for step in 0 .. 4 {
		i := (idx + step) & (rel_limit_cache_slots - 1)
		slot := unsafe { &wa.limit_cache[i] }
		if slot.gen == gen && slot.key == k && (slot.meta & 7) == kind_u
			&& (slot.meta & 0xffff_fff0) == dseq_u {
			if err_mode || (slot.meta & 8) == 0 {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) report_relation_error_slow(source mem.TypeId, target mem.TypeId, kind RelationKind, error_node mem.NodeId, code u32, check_err_code_2322 bool) bool {
	if error_node == mem.nil_node_id || !c.can_emit_diag() {
		return false
	}
	if _unlikely_(c.rules.saw_rel_limit && c.rel_limit_hit(source, target, kind, true)) {
		c.rules.note_limit()
		c.error_at_node(error_node, 2859, c.type_to_string(source), c.type_to_string(target))
		return false
	}
	sd_u := c.store.types.get_unchecked(u32(source))
	td_u := c.store.types.get_unchecked(u32(target))
	if ((sd_u.flags & tf_union) != 0 && sd_u.scalar1 > 4)
		|| ((td_u.flags & tf_union) != 0 && td_u.scalar1 > 4) {
		src_err := c.get_widened_type_for_error_reporting(source, target)
		src_str := c.type_to_string(src_err)
		tgt_str := c.type_to_string(target)
		c.error_at_node(error_node, code, src_str, tgt_str)
		return false
	}
	mut res := Ternary.false_
	mut state_hit_limit := false
	mut err_code := u32(0)
	mut err_src_ty := mem.nil_type_id
	mut err_tgt_ty := mem.nil_type_id
	mut err_prop_atom := mem.empty_atom_id
	mut err_override := mem.nil_node_id
	mut err_args := []string{}
	mut err_chain := []RelErrorFrame{}
	if c.rel_scratch_used < c.rel_scratch_pool.len {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		ra, ta := c.relations[0].acquire_rel_arenas(sidx)
		c.rel_scratch_pool[sidx].reset_for_call_with_arenas(kind, error_node, ra, ta)
		res = c.relate_types(source, target, mut c.rel_scratch_pool[sidx])
		state_hit_limit = c.rel_scratch_pool[sidx].hit_limit
		err_code = c.rel_scratch_pool[sidx].error_code
		err_src_ty = c.rel_scratch_pool[sidx].error_src_ty
		err_tgt_ty = c.rel_scratch_pool[sidx].error_tgt_ty
		err_prop_atom = c.rel_scratch_pool[sidx].error_prop_atom
		err_override = c.rel_scratch_pool[sidx].error_node_override
		if res == .false_ && c.rel_scratch_pool[sidx].error_args.len > 0 {
			err_args = c.rel_scratch_pool[sidx].error_args.clone()
		}
		if res == .false_ && c.rel_scratch_pool[sidx].error_chain.len > 0 {
			err_chain = c.rel_scratch_pool[sidx].error_chain.clone()
		}
		c.rel_scratch_used--
	} else {
		c.rel_scratch_used++
		mut state := RelationState{
			kind:           kind
			error_node:     error_node
			relation_count: default_relation_budget
		}
		res = c.relate_types(source, target, mut state)
		c.rel_scratch_used--
		state_hit_limit = state.hit_limit
		err_code = state.error_code
		err_src_ty = state.error_src_ty
		err_tgt_ty = state.error_tgt_ty
		err_prop_atom = state.error_prop_atom
		err_override = state.error_node_override
		if res == .false_ && state.error_args.len > 0 {
			err_args = state.error_args.clone()
		}
		if res == .false_ && state.error_chain.len > 0 {
			err_chain = state.error_chain.clone()
		}
		state.maybe_set.free()
		unsafe {
			state.source_stack.free()
			state.target_stack.free()
			state.source_identities.free()
			state.target_identities.free()
			state.source_id_blooms.free()
			state.target_id_blooms.free()
			state.source_id_non_one.free()
			state.target_id_non_one.free()
			state.maybe_keys.free()
			state.error_args.free()
			state.error_chain.free()
		}
	}
	if state_hit_limit {
		c.rel_limit_record(source, target, kind, true)
		c.rules.note_limit()
		c.error_at_node(error_node, 2859, c.type_to_string(source), c.type_to_string(target))
		return false
	}
	if res == .false_ {
		is_exact_opt_err := (code == 2322 || code == 2345)
			&& c.has_exact_optional_unassignable_prop(source, target)
		if err_code == 2375 && !is_exact_opt_err {
			err_code = 0
		}
		prev_diags := c.file_diagnostics.len
		if is_exact_opt_err {
			src_err := c.get_widened_type_for_error_reporting(source, target)
			src_str := c.type_to_string(src_err)
			tgt_str := c.type_to_string(target)
			eopt_code := if code == 2345 { u32(2379) } else { u32(2375) }
			c.error_at_node(error_node, eopt_code, src_str, tgt_str)
			if c.file_diagnostics.len > prev_diags && err_chain.len > 0 {
				top := &c.file_diagnostics[c.file_diagnostics.len - 1]
				c.file_diagnostics[c.file_diagnostics.len - 1].message_chain = c.build_rel_error_chain_diag(top,
					err_chain)
			}
			return false
		}
		if err_code == 2741 && err_args.len == 0
			&& (!check_err_code_2322 || code == 2322 || code == 2345) {
			err_code = c.refine_missing_props_error_slow(err_src_ty, err_tgt_ty, err_prop_atom,
				mut err_args)
		}
		has_specific_code := if check_err_code_2322 {
			err_code != 0 && (code == 2322 || err_code in [u32(2353), 2329, 2618, 2619, 2620, 2375]
				|| (err_code in [u32(2739), 2740, 2741] && code == 2345))
		} else {
			err_code != 0
		}
		wrap_nested_missing := err_code in [u32(2739), 2740, 2741] && err_src_ty != source
			&& err_tgt_ty != target
		if has_specific_code && (err_code in [u32(2329), 2618, 2619, 2620] || wrap_nested_missing) {
			src_err := c.get_widened_type_for_error_reporting(source, target)
			src_str := c.type_to_string(src_err)
			tgt_str := c.type_to_string(target)
			c.error_at_node(error_node, code, src_str, tgt_str)
			if c.file_diagnostics.len > prev_diags {
				final_args := if err_args.len > 0 {
					err_args
				} else {
					c.materialize_relation_error_args(err_code, err_src_ty, err_tgt_ty,
						err_prop_atom)
				}
				top := &c.file_diagnostics[c.file_diagnostics.len - 1]
				c.file_diagnostics[c.file_diagnostics.len - 1].message_chain << diag.new_diagnostic_by_code(top.file_id,
					top.file_name, top.start, top.length, err_code, ...final_args)
			}
		} else if has_specific_code {
			en := if err_override != mem.nil_node_id {
				err_override
			} else {
				error_node
			}
			final_args := if err_args.len > 0 {
				err_args
			} else {
				c.materialize_relation_error_args(err_code, err_src_ty, err_tgt_ty, err_prop_atom)
			}
			c.error_at_node(en, err_code, ...final_args)
			if err_code == 2322 && err_override != mem.nil_node_id
				&& (sd_u.object_flags & of_fresh_literal) != 0
				&& (sd_u.object_flags & of_object_literal) != 0
				&& (td_u.flags & tf_object) != 0 {
				c.report_extra_fresh_obj_prop_incompat_slow(source, target, err_override)
			}
		} else {
			src_err := c.get_widened_type_for_error_reporting(source, target)
			src_str := c.type_to_string(src_err)
			tgt_str := c.type_to_string(target)
			c.error_at_node(error_node, code, src_str, tgt_str)
			if td_u.kind == .type_parameter && target != c.var_marker_super
				&& target != c.var_marker_sub && c.file_diagnostics.len > prev_diags {
				con := c.get_base_constraint_of_type(target)
				top := &c.file_diagnostics[c.file_diagnostics.len - 1]
				if con != mem.nil_type_id && c.is_type_assignable_to(src_err, con) {
					c.file_diagnostics[c.file_diagnostics.len - 1].message_chain << diag.new_diagnostic_by_code(top.file_id,
						top.file_name, top.start, top.length, 5075, src_str, tgt_str,
						c.type_to_string(con))
				} else {
					c.file_diagnostics[c.file_diagnostics.len - 1].message_chain << diag.new_diagnostic_by_code(top.file_id,
						top.file_name, top.start, top.length, 5082, tgt_str, src_str)
				}
			} else if c.file_diagnostics.len > prev_diags && err_chain.len > 0 {
				top := &c.file_diagnostics[c.file_diagnostics.len - 1]
				c.file_diagnostics[c.file_diagnostics.len - 1].message_chain = c.build_rel_error_chain_diag(top,
					err_chain)
			} else if c.file_diagnostics.len > prev_diags && code == 2322 && sd_u.kind == .union {
				for ui in 0 .. sd_u.scalar1 {
					um := c.store.type_list_at(sd_u.scalar0 + ui)
					if !c.is_type_assignable_to(um, target) {
						um_err := c.get_widened_type_for_error_reporting(um, target)
						top := &c.file_diagnostics[c.file_diagnostics.len - 1]
						c.file_diagnostics[c.file_diagnostics.len - 1].message_chain << diag.new_diagnostic_by_code(top.file_id,
							top.file_name, top.start, top.length, 2322,
							c.type_to_string(um_err), tgt_str)
						break
					}
				}
			}
			if c.env.options.es_module_interop == .ts_true && c.file_diagnostics.len > prev_diags
				&& (code == 2345 || code == 2322) {
				c.maybe_attach_es_module_interop_related(mut c.file_diagnostics[c.file_diagnostics.len - 1],
					source, target, error_node)
			}
		}
	}
	return res != .false_
}

@[noinline]
fn (mut c Checker) maybe_attach_es_module_interop_related(mut top diag.Diagnostic, source mem.TypeId, target mem.TypeId, error_node mem.NodeId) {
	if error_node == mem.nil_node_id || isnil(c.sf) || c.sf.kind(error_node) != .identifier {
		return
	}
	sd := c.store.types.get_unchecked(u32(source))
	if (sd.flags & tf_object) == 0 {
		return
	}
	sm := c.resolve_structured_type_members(source)
	if sm.call_sigs_len > 0 || sm.ctor_sigs_len > 0 {
		return
	}
	def_prop := c.store.find_property_in_members(sm, c.intern_atom('default')) or { return }
	if !c.is_type_assignable_to(def_prop.prop_type, target) {
		return
	}
	atom := c.sf.tree.identifier_atom(error_node)
	sym_id := c.resolve_name_atom(error_node, atom, binder.sym_value | binder.sym_alias)
	if sym_id == nil_global_symbol_id || !c.is_namespace_import_symbol(sym_id) {
		return
	}
	d0 := c.env.symbol_decl_first(sym_id) or { return }
	imp_sf := c.env.source_file(d0.file_id)
	if isnil(imp_sf) {
		return
	}
	mut imp_node := d0.node
	for _ in 0 .. 4 {
		if imp_node == mem.nil_node_id || imp_sf.kind(imp_node) == .import_declaration {
			break
		}
		imp_node = imp_sf.tree.parent(imp_node)
	}
	if imp_node == mem.nil_node_id || imp_sf.kind(imp_node) != .import_declaration {
		imp_node = d0.node
	}
	r := binder.get_error_range_for_node_cached(imp_sf, imp_node, mut c.err_text_cache)
	dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	top.related << diag.new_diagnostic_by_code(d0.file_id, imp_sf.file_name, r.pos, dlen, 7038)
}

pub fn (mut c Checker) check_type_assignable_to_with_code(source mem.TypeId, target mem.TypeId, error_node mem.NodeId, code u32) bool {
	if source == target || source == mem.nil_type_id || target == mem.nil_type_id
		|| source == c.store.error_type || target == c.store.error_type
		|| source == c.store.wildcard_type || target == c.store.wildcard_type
		|| c.rel_scratch_used >= 16 {
		return true
	}
	sd := c.store.types.get_unchecked(u32(source))
	td := c.store.types.get_unchecked(u32(target))
	is_cacheable := (sd.flags & tf_cacheable_rel) != 0 && (td.flags & tf_cacheable_rel) != 0
	can_share := is_cacheable && can_share_relation(0, sd, td)
	if is_cacheable {
		cached := if can_share {
			c.relations[int(RelationKind.assignable)].get(source, target)
		} else {
			c.relations[int(RelationKind.assignable)].get_l1_only(source, target)
		}
		if cached == .true_ {
			return true
		}
		if cached == .false_ {
			if error_node == mem.nil_node_id {
				return false
			}
			return c.report_relation_error_slow(source, target, .assignable, error_node,
				code, true)
		}
	} else {
		if (td.flags & tf_any_or_unknown) != 0 || (sd.flags & tf_never) != 0 {
			return true
		}
		if (sd.flags & tf_any) != 0 && (td.flags & tf_never) == 0 {
			return true
		}
		if (sd.flags & tf_unknown) != 0 && td.kind != .indexed_access {
			if error_node != mem.nil_node_id {
				return c.report_relation_error_slow(source, target, .assignable, error_node,
					code, true)
			}
			return false
		}
		if (sd.flags & tf_intrinsic) != 0 && (td.flags & tf_intrinsic) != 0
			&& (sd.flags & td.flags) == 0
			&& (sd.flags & (tf_nullable | tf_undefined | tf_null)) == 0 {
			if error_node != mem.nil_node_id {
				return c.report_relation_error_slow(source, target, .assignable, error_node,
					code, true)
			}
			return false
		}
	}
	can_pure_l1 := !is_cacheable && c.resolving_members.count() == 0
	if can_pure_l1 {
		pure_cached := c.rel_pure_l1_get(source, target, .assignable)
		if pure_cached == .true_ {
			return true
		}
		if pure_cached == .false_ {
			if error_node == mem.nil_node_id {
				return false
			}
			return c.report_relation_error_slow(source, target, .assignable, error_node,
				code, true)
		}
	}
	if _unlikely_(c.rules.saw_rel_limit && c.rel_limit_hit(source, target, .assignable, false)) {
		c.rules.note_limit()
		if error_node != mem.nil_node_id {
			c.error_at_node(error_node, 2859, c.type_to_string(source), c.type_to_string(target))
		}
		return false
	}
	lim0 := c.rules.limit_seq
	cyc0 := c.rules.cycle_seq
	rseq0 := c.rules.rel_cycle_seq
	dseq0 := c.def_cycle_seq
	use_direct_slow := is_cacheable && !c.store.has_noinfer_types()
		&& ((sd.object_flags & of_single_signature_type) == 0
			|| (td.object_flags & of_single_signature_type) == 0)
	mut fast_res := Ternary.false_
	mut fast_hit_limit := false
	if _likely_(c.rel_scratch_used < c.rel_scratch_pool.len) {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		ra, ta := c.relations[0].acquire_rel_arenas(sidx)
		c.rel_scratch_pool[sidx].reset_for_call_with_arenas(.assignable, mem.nil_node_id,
			ra, ta)
		fast_res = if use_direct_slow {
			c.relate_types_slow(source, target, sd, td, mut c.rel_scratch_pool[sidx])
		} else {
			c.relate_types(source, target, mut c.rel_scratch_pool[sidx])
		}
		fast_hit_limit = c.rel_scratch_pool[sidx].hit_limit
		c.rel_scratch_used--
	} else {
		fast_res, fast_hit_limit = c.check_rel_unpooled_slow(source, target, sd, td,
			.assignable, mem.nil_node_id, use_direct_slow)
	}
	if _unlikely_(fast_hit_limit) {
		c.rel_limit_record(source, target, .assignable, false)
		c.rules.note_limit()
		if error_node != mem.nil_node_id {
			c.error_at_node(error_node, 2859, c.type_to_string(source), c.type_to_string(target))
		}
		return false
	}
	if can_pure_l1 && !c.in_variance_probe && !(c.suppress_errors && !c.is_part_worker)
		&& c.resolving_members.count() == 0 && c.rules.limit_seq == lim0
		&& c.def_cycle_seq == dseq0 && c.rules.cycle_seq == cyc0
		&& c.rules.rel_cycle_seq == rseq0 {
		if fast_res == .true_ {
			c.rel_pure_l1_set(source, target, .assignable, true)
		} else if fast_res == .false_ {
			c.rel_pure_l1_set(source, target, .assignable, false)
		}
	}
	if fast_res != .false_ {
		return true
	}
	if error_node == mem.nil_node_id {
		return false
	}
	return c.report_relation_error_slow(source, target, .assignable, error_node, code,
		true)
}

@[noinline]
fn (mut c Checker) materialize_relation_error_args(code u32, src_ty mem.TypeId, tgt_ty mem.TypeId, prop_atom mem.AtomId) []string {
	return match code {
		2353 { [c.atom_text(prop_atom), c.type_to_string(tgt_ty)] }
		2741 { [c.atom_text(prop_atom), c.type_to_string(src_ty), c.type_to_string(tgt_ty)] }
		else { [c.type_to_string(src_ty), c.type_to_string(tgt_ty)] }
	}
}

fn (mut c Checker) get_widened_type_for_error_reporting(source mem.TypeId, target mem.TypeId) mem.TypeId {
	if source == mem.nil_type_id || target == mem.nil_type_id {
		return source
	}
	sd := c.store.types.get_unchecked(u32(source))
	if sd.kind == .literal && (sd.object_flags & of_fresh_literal) != 0
		&& !c.type_contains_literal_like_for_err(target) {
		return c.store.get_widened_literal_type(source)
	}
	if sd.kind == .object && (sd.object_flags & (of_fresh_literal | of_object_literal)) != 0
		&& c.store.kind(target) == .type_parameter
		&& !c.type_contains_literal_like_for_err(target) {
		if sm := c.store.get_members(source) {
			if sm.props_len > 0 && sm.props_len <= 16 && sm.call_sigs_len == 0
				&& sm.ctor_sigs_len == 0 && sm.indices_len == 0 {
				mut w_props := []PropertyInfo{cap: int(sm.props_len)}
				mut changed := false
				for pi in 0 .. sm.props_len {
					mut sp := c.store.prop_at(sm.props_start + pi)
					if sp.is_readonly() {
						w_props << sp
						continue
					}
					mut wp := c.get_widened_type_for_error_reporting(sp.prop_type, target)
					if wp == sp.prop_type {
						sp_d := c.store.types.get_unchecked(u32(sp.prop_type))
						if sp_d.kind == .literal {
							wp = match sp_d.literal_kind {
								.string { c.store.string_type }
								.number { c.store.number_type }
								.boolean { c.store.boolean_type }
								.big_int { c.store.big_int_type }
								else { c.store.get_widened_literal_type(sp.prop_type) }
							}
						} else if sp_d.kind == .union {
							u_ms := c.store.type_list_slice(sp_d.scalar0, sp_d.scalar1)
							mut uw := []mem.TypeId{cap: u_ms.len}
							mut u_ch := false
							for um in u_ms {
								umd := c.store.types.get_unchecked(u32(um))
								if umd.kind == .literal {
									w_u := match umd.literal_kind {
										.string { c.store.string_type }
										.number { c.store.number_type }
										.boolean { c.store.boolean_type }
										.big_int { c.store.big_int_type }
										else { c.store.get_widened_literal_type(um) }
									}
									if w_u != um {
										u_ch = true
									}
									uw << w_u
								} else {
									uw << um
								}
							}
							if u_ch {
								wp = c.get_union_type(uw)
							}
							unsafe {
								uw.free()
							}
						}
					}
					if wp != sp.prop_type {
						sp = c.store.with_prop_types(sp, wp, wp)
						changed = true
					}
					w_props << sp
				}
				if changed {
					res_obj := c.create_anonymous_object_type(w_props, empty_view[mem.SignatureId](),
						empty_view[mem.SignatureId](), empty_view[IndexInfo](),
						sd.object_flags & (of_anonymous | of_object_literal | of_fresh_literal))
					unsafe {
						w_props.free()
					}
					return res_obj
				}
				unsafe {
					w_props.free()
				}
			}
		}
	}
	if sd.kind == .union && !c.type_contains_literal_like_for_err(target) {
		members := c.store.type_list_slice(sd.scalar0, sd.scalar1)
		mut widened := []mem.TypeId{cap: members.len}
		mut changed := false
		for m in members {
			wm := c.get_widened_type_for_error_reporting(m, target)
			if wm != m {
				changed = true
			}
			widened << wm
		}
		if changed {
			res_w := c.get_union_type(widened)
			unsafe {
				widened.free()
			}
			return res_w
		}
		unsafe {
			widened.free()
		}
	}
	return source
}

fn (c &Checker) type_contains_literal_like(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_literal | tf_enum_literal | tf_unique_es_symbol | tf_type_parameter)) != 0 {
		return true
	}
	d := c.store.types.get_unchecked(u32(ty))
	if d.kind == .template_literal || d.kind == .string_mapping {
		return true
	}
	if (f & (tf_union | tf_intersection)) != 0 {
		for m in c.store.type_list_slice(d.scalar0, d.scalar1) {
			if c.type_contains_literal_like(m) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) type_contains_literal_like_for_err(ty mem.TypeId) bool {
	return c.type_contains_literal_like_for_err_depth(ty, 0)
}

fn (mut c Checker) type_contains_literal_like_for_err_depth(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 3 {
		return false
	}
	f := c.store.flags(ty)
	if (f & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			return c.type_contains_literal_like_for_err_depth(con, depth + 1)
		}
		return false
	}
	if (f & (tf_literal | tf_enum_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	d := c.store.types.get_unchecked(u32(ty))
	if d.kind == .template_literal || d.kind == .string_mapping {
		return true
	}
	if (f & (tf_union | tf_intersection)) != 0 {
		for m in c.store.type_list_slice(d.scalar0, d.scalar1) {
			if c.type_contains_literal_like_for_err_depth(m, depth + 1) {
				return true
			}
		}
	}
	if (f & tf_object) != 0 {
		if rm := c.store.get_members(ty) {
			if rm.props_len <= 16 {
				for pi in 0 .. rm.props_len {
					if c.type_contains_literal_like_for_err_depth(c.store.prop_at(rm.props_start + pi).prop_type,
						depth + 1) {
						return true
					}
				}
			}
		}
	}
	return false
}

fn (mut c Checker) check_type_related_to(source mem.TypeId, target mem.TypeId, kind RelationKind, error_node mem.NodeId, report_errors bool) bool {
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.rel_calls++
		}
	}
	if source == target || source == mem.nil_type_id || target == mem.nil_type_id
		|| source == c.store.error_type || target == c.store.error_type
		|| source == c.store.wildcard_type || target == c.store.wildcard_type
		|| c.rel_scratch_used >= 16 {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.rel_trivial_hits++
			}
		}
		return true
	}
	mut prof_rel_t0 := u64(0)
	$if kestrel_prof ? {
		prof_rel_t0 = prof_now_ns()
	}
	sd := c.store.types.get_unchecked(u32(source))
	td := c.store.types.get_unchecked(u32(target))
	is_cacheable := kind != .identical && (sd.flags & tf_cacheable_rel) != 0
		&& (td.flags & tf_cacheable_rel) != 0
	can_share := is_cacheable && can_share_relation(0, sd, td)
	if is_cacheable {
		cached := if can_share {
			c.relations[int(kind)].get(source, target)
		} else {
			c.relations[int(kind)].get_l1_only(source, target)
		}
		if cached == .true_ {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_cache_true_hits++
					pw.rel_ns += prof_now_ns() - prof_rel_t0
				}
			}
			return true
		}
		if cached == .false_ {
			if !report_errors || error_node == mem.nil_node_id {
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.rel_cache_false_hits++
						pw.rel_ns += prof_now_ns() - prof_rel_t0
					}
				}
				return false
			}
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_error_elabs++
				}
			}
			err_res := c.report_relation_error_slow(source, target, kind, error_node,
				2322, false)
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_ns += prof_now_ns() - prof_rel_t0
				}
			}
			_ = prof_rel_t0
			return err_res
		}
	} else if kind != .identical {
		if (td.flags & tf_any_or_unknown) != 0 || (sd.flags & tf_never) != 0 {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_trivial_hits++
				}
			}
			return true
		}
		if (sd.flags & tf_any) != 0 && (td.flags & tf_never) == 0 && kind != .strict_subtype {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_trivial_hits++
				}
			}
			return true
		}
		if (sd.flags & tf_unknown) != 0 && kind != .comparable && td.kind != .indexed_access {
			if report_errors && error_node != mem.nil_node_id {
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.rel_error_elabs++
					}
				}
				return c.report_relation_error_slow(source, target, kind, error_node,
					2322, false)
			}
			return false
		}
		if kind != .comparable && (sd.flags & tf_intrinsic) != 0
			&& (td.flags & tf_intrinsic) != 0 && (sd.flags & td.flags) == 0
			&& (sd.flags & (tf_nullable | tf_undefined | tf_null)) == 0 {
			if report_errors && error_node != mem.nil_node_id {
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.rel_error_elabs++
					}
				}
				return c.report_relation_error_slow(source, target, kind, error_node,
					2322, false)
			}
			return false
		}
	}
	can_pure_l1 := !is_cacheable && c.resolving_members.count() == 0
	if can_pure_l1 {
		pure_cached := c.rel_pure_l1_get(source, target, kind)
		if pure_cached == .true_ {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_cache_true_hits++
					pw.rel_ns += prof_now_ns() - prof_rel_t0
				}
			}
			return true
		}
		if pure_cached == .false_ {
			if !report_errors || error_node == mem.nil_node_id {
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.rel_cache_false_hits++
						pw.rel_ns += prof_now_ns() - prof_rel_t0
					}
				}
				return false
			}
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_error_elabs++
				}
			}
			err_res := c.report_relation_error_slow(source, target, kind, error_node,
				2322, false)
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.rel_ns += prof_now_ns() - prof_rel_t0
				}
			}
			_ = prof_rel_t0
			return err_res
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.rel_uncached_misses++
			if !report_errors || error_node == mem.nil_node_id {
				rk := (u64(source) << 32) | (u64(target) << 3) | u64(kind)
				ridx := int(prof_mix64(rk) & u64(prof_rel_ring_mask))
				if pw.rel_ring[ridx] == rk {
					pw.rel_pure_repeat_misses++
				} else {
					pw.rel_ring[ridx] = rk
				}
			}
		}
	}
	if _unlikely_(c.rules.saw_rel_limit && c.rel_limit_hit(source, target, kind, false)) {
		c.rules.note_limit()
		if report_errors && error_node != mem.nil_node_id {
			c.error_at_node(error_node, 2859, c.type_to_string(source), c.type_to_string(target))
		}
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.rel_ns += prof_now_ns() - prof_rel_t0
			}
		}
		_ = prof_rel_t0
		return false
	}
	lim0 := c.rules.limit_seq
	cyc0 := c.rules.cycle_seq
	rseq0 := c.rules.rel_cycle_seq
	dseq0 := c.def_cycle_seq
	use_direct_slow := is_cacheable && !c.store.has_noinfer_types()
		&& ((sd.object_flags & of_single_signature_type) == 0
			|| (td.object_flags & of_single_signature_type) == 0)
	mut fast_res := Ternary.false_
	mut fast_hit_limit := false
	if _likely_(c.rel_scratch_used < c.rel_scratch_pool.len) {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		ra, ta := c.relations[0].acquire_rel_arenas(sidx)
		c.rel_scratch_pool[sidx].reset_for_call_with_arenas(kind, mem.nil_node_id,
			ra, ta)
		fast_res = if use_direct_slow {
			c.relate_types_slow(source, target, sd, td, mut c.rel_scratch_pool[sidx])
		} else {
			c.relate_types(source, target, mut c.rel_scratch_pool[sidx])
		}
		fast_hit_limit = c.rel_scratch_pool[sidx].hit_limit
		c.rel_scratch_used--
	} else {
		fast_res, fast_hit_limit = c.check_rel_unpooled_slow(source, target, sd, td, kind,
			mem.nil_node_id, use_direct_slow)
	}
	if _unlikely_(fast_hit_limit) {
		c.rel_limit_record(source, target, kind, false)
		c.rules.note_limit()
		if report_errors && error_node != mem.nil_node_id {
			c.error_at_node(error_node, 2859, c.type_to_string(source), c.type_to_string(target))
		}
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.rel_ns += prof_now_ns() - prof_rel_t0
			}
		}
		_ = prof_rel_t0
		return false
	}
	if can_pure_l1 && !c.in_variance_probe && !(c.suppress_errors && !c.is_part_worker)
		&& c.resolving_members.count() == 0 && c.rules.limit_seq == lim0
		&& c.def_cycle_seq == dseq0 && c.rules.cycle_seq == cyc0
		&& c.rules.rel_cycle_seq == rseq0 {
		if fast_res == .true_ {
			c.rel_pure_l1_set(source, target, kind, true)
		} else if fast_res == .false_ {
			c.rel_pure_l1_set(source, target, kind, false)
		}
	}
	if fast_res != .false_ {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.rel_ns += prof_now_ns() - prof_rel_t0
			}
		}
		_ = prof_rel_t0
		return true
	}
	if !report_errors || error_node == mem.nil_node_id {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.rel_ns += prof_now_ns() - prof_rel_t0
			}
		}
		_ = prof_rel_t0
		return false
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.rel_error_elabs++
		}
	}
	err_res := c.report_relation_error_slow(source, target, kind, error_node, 2322, false)
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.rel_ns += prof_now_ns() - prof_rel_t0
		}
	}
	_ = prof_rel_t0
	return err_res
}

@[noinline]
fn (c &Checker) any_resolving_rel_member_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData) bool {
	return c.resolving_members.contains(u64(source)) || c.resolving_members.contains(u64(target))
		|| (sd.kind == .type_reference && c.resolving_members.contains(u64(sd.type0)))
		|| (td.kind == .type_reference && c.resolving_members.contains(u64(td.type0)))
}

@[noinline]
fn (mut c Checker) relate_target_never_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, mut state RelationState) Ternary {
	if sd.kind in [.type_parameter, .indexed_access, .conditional, .substitution]
		&& state.expand_depth < 16 {
		bc := c.get_base_constraint_of_type(source)
		if bc != mem.nil_type_id && bc != source {
			state.expand_depth++
			r := c.relate_types(bc, target, mut state)
			state.expand_depth--
			return r
		}
	}
	return .false_
}

@[noinline]
fn (c &Checker) get_rel_with_override_slow(cache_idx int, source mem.TypeId, target mem.TypeId, can_share bool) Ternary {
	return c.relations[cache_idx].get_with_shared(source, target, can_share)
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_types_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	has_ov := state.override_count > 0
		&& (state.has_override_for(source) || state.has_override_for(target))

	if _likely_(!has_ov && state.override_count == 0)
		&& (sd.flags & tf_cacheable_rel) != 0 && (td.flags & tf_cacheable_rel) != 0 {
		if _unlikely_(state.fail_count > 0
			&& (state.error_node == mem.nil_node_id || state.error_code != 0 || state.error_chain.len > 0 || state.depth >= 8)
			&& (u32(source) | u32(target)) < u32(0x8000_0000)) {
			if state.has_fail_key_slow(source, target, state.skip_weak_and_excess) {
				return .false_
			}
		}
		if _unlikely_(c.rules.saw_rel_limit && !state.skip_weak_and_excess
			&& c.rel_limit_hit(source, target, state.kind, state.error_node != mem.nil_node_id)) {
			state.hit_limit = true
			return .false_
		}
	}

	// Check cache: only probe here in slow path when overrides exist (but not for source/target);
	// normal override_count == 0 hits already returned in relate_types.
	cache_idx := int(state.kind)
	if _unlikely_(!has_ov && state.override_count > 0)
		&& (sd.flags & tf_cacheable_rel) != 0 && (td.flags & tf_cacheable_rel) != 0 {
		cached := c.get_rel_with_override_slow(cache_idx, source, target,
			can_share_relation(state.depth, sd, td))
		if cached == .true_
			|| (cached == .false_ && !state.skip_weak_and_excess && (state.error_node == mem.nil_node_id || state.error_code != 0 || state.error_chain.len > 0 || state.depth >= 8)) {
			return cached
		}
	}

	if state.relation_count <= 0 {
		state.hit_limit = true
		return .false_
	}
	state.relation_count--

	// Cycle & depth guards (TS7 maybeKeys + isDeeplyNestedType + expandingFlags)
	mut pair_k := ((u64(u32(source)) << 32) | u64(u32(target))) ^ (if state.kind == .identical {
		u64(1) << 63
	} else {
		u64(0)
	})
	if _unlikely_(has_ov) {
		if state.override_count >= 1
			&& (source == state.override_src_0 || target == state.override_src_0) {
			pair_k ^= (u64(u32(state.override_ty_0)) * 0x9e3779b97f4a7c15) ^ (u64(u32(state.override_atom_0)) << 16)
		}
		if state.override_count >= 2
			&& (source == state.override_src_1 || target == state.override_src_1) {
			pair_k ^= (u64(u32(state.override_ty_1)) * 0xc2b2ae3d27d4eb4f) ^ (u64(u32(state.override_atom_1)) << 20)
		}
	}
	maybe_bit := u64(1) << ((fast_mix64(pair_k) >> 58) & 63)
	if _unlikely_((state.maybe_bloom & maybe_bit) != 0) && state.has_maybe_key(pair_k) {
		c.rules.note_rel_cycle()
		return .maybe
	}
	if state.depth >= max_relation_depth {
		state.hit_depth_cutoff = true
		return .maybe
	}

	maybe_start := state.maybe_keys.len
	prev_maybe_bloom := state.maybe_bloom
	state.maybe_bloom |= maybe_bit
	state.push_maybe_key(pair_k)
	saved_expanding := state.expanding_flags
	state.depth++
	sd_len := state.source_stack.len
	td_len := state.target_stack.len
	if _likely_(sd_len < state.source_stack.cap && td_len < state.target_stack.cap) {
		unsafe {
			(&mem.TypeId(state.source_stack.data))[sd_len] = source
			(&mem.TypeId(state.target_stack.data))[td_len] = target
			state.source_stack.len = sd_len + 1
			state.target_stack.len = td_len + 1
		}
	} else {
		state.push_stacks_slow(source, target)
	}
	if (state.expanding_flags & ef_source) == 0 && state.source_stack.len >= 5
		&& ((sd.flags & (tf_type_parameter | tf_conditional | tf_indexed_access | tf_intersection)) != 0
			|| ((sd.flags & tf_object) != 0 && ((sd.object_flags & (of_tuple | of_reference | of_mapped)) != 0
				|| (sd.symbol != nil_global_symbol_id && (sd.object_flags & of_anonymous) == 0)))) {
		s_deep, s_nf := c.is_deeply_nested_type(source, &state.source_stack,
			mut state.source_identities, mut state.source_id_blooms,
			mut state.source_id_non_one, state.source_id_filled, state.arena)
		state.source_id_filled = s_nf
		if s_deep {
			state.expanding_flags |= ef_source
		}
	}
	if (state.expanding_flags & ef_target) == 0 && state.target_stack.len >= 5
		&& ((td.flags & (tf_type_parameter | tf_conditional | tf_indexed_access | tf_intersection)) != 0
			|| ((td.flags & tf_object) != 0 && ((td.object_flags & (of_tuple | of_reference | of_mapped)) != 0
				|| (td.symbol != nil_global_symbol_id && (td.object_flags & of_anonymous) == 0)))) {
		t_deep, t_nf := c.is_deeply_nested_type(target, &state.target_stack,
			mut state.target_identities, mut state.target_id_blooms,
			mut state.target_id_non_one, state.target_id_filled, state.arena)
		state.target_id_filled = t_nf
		if t_deep {
			state.expanding_flags |= ef_target
		}
	}

	lim0 := c.rules.limit_seq
	cyc0 := c.rules.cycle_seq
	rseq0 := c.rules.rel_cycle_seq
	dseq0 := c.def_cycle_seq
	did_skip_we0 := state.did_skip_weak_and_excess
	skip_we0 := state.skip_weak_and_excess
	exp0 := state.expand_depth
	us0 := state.union_split_depth
	state.did_skip_weak_and_excess = false
	cutoff0 := state.hit_depth_cutoff
	sig_cyc0 := c.sig_cycle_hit
	c.sig_cycle_hit = false
	res := if state.expanding_flags == ef_both {
		state.hit_depth_cutoff = true
		Ternary.maybe
	} else {
		c.relate_types_worker(source, target, sd, td, mut state)
	}
	had_sig_cyc := c.sig_cycle_hit
	c.sig_cycle_hit = sig_cyc0 || had_sig_cyc
	had_cutoff := state.hit_depth_cutoff != cutoff0
	had_skipped_we := state.did_skip_weak_and_excess
	state.did_skip_weak_and_excess = did_skip_we0 || had_skipped_we
	if _likely_(state.source_stack.len == sd_len + 1 && state.target_stack.len == td_len + 1) {
		unsafe {
			state.source_stack.len = sd_len
			state.target_stack.len = td_len
			if state.source_identities.len > sd_len {
				state.source_identities.len = sd_len
			}
			if state.target_identities.len > td_len {
				state.target_identities.len = td_len
			}
			if state.source_id_filled > sd_len {
				state.source_id_filled = sd_len
			}
			if state.target_id_filled > td_len {
				state.target_id_filled = td_len
			}
		}
	} else {
		state.pop_stacks_slow()
	}
	state.depth--
	state.expanding_flags = saved_expanding
	state.maybe_bloom = prev_maybe_bloom

	if res != .false_ {
		is_probe_sup := c.suppress_errors && !c.is_part_worker
		if (res == .true_ || state.depth == 0) && !state.hit_limit && !had_cutoff
			&& !had_skipped_we && !c.in_variance_probe && state.depth <= 12
			&& state.override_count == 0 && c.rel_write_count < max_relation_cache_entries
			&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
			not_resolving := c.resolving_members.count() == 0
				|| !c.any_resolving_rel_member_slow(source, target, sd, td)
			if not_resolving {
				allow_share := res == .true_ && !had_sig_cyc && !is_probe_sup
					&& c.rules.cycle_seq == cyc0 && c.rules.rel_cycle_seq == rseq0
					&& c.resolving_members.count() == 0
					&& c.resolving_declared_symbols.count() == 0
					&& can_share_relation(state.depth, sd, td)
				if _likely_(state.maybe_set.count() == 0 && state.maybe_keys.len == maybe_start + 1) {
					if (sd.flags & tf_cacheable_rel) != 0 && (td.flags & tf_cacheable_rel) != 0 {
						c.relations[cache_idx].set_cond(source, target, .true_, allow_share)
						c.rel_write_count++
					}
					unsafe {
						state.maybe_keys.len = maybe_start
					}
					return res
				}
				state.reset_maybe_stack(maybe_start, true, allow_share, mut c, cache_idx)
				return res
			}
		}
		if _likely_(state.maybe_set.count() == 0) {
			unsafe {
				state.maybe_keys.len = maybe_start
			}
		} else {
			state.reset_maybe_stack(maybe_start, false, false, mut c, cache_idx)
		}
	} else {
		if !state.hit_limit && !had_cutoff && !c.in_variance_probe && !has_ov
			&& state.depth <= 12 && (sd.flags & tf_cacheable_rel) != 0
			&& (td.flags & tf_cacheable_rel) != 0
			&& c.rel_write_count < max_relation_cache_entries && c.rules.cycle_seq == cyc0
			&& c.rules.rel_cycle_seq == rseq0
			&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
			not_resolving := c.resolving_members.count() == 0
				|| !c.any_resolving_rel_member_slow(source, target, sd, td)
			if not_resolving {
				is_probe_sup := c.suppress_errors && !c.is_part_worker
				allow_share_false := !had_sig_cyc && !is_probe_sup && !had_skipped_we
					&& !had_cutoff && !state.hit_limit && state.override_count == 0
					&& c.rules.cycle_seq == cyc0 && c.rules.rel_cycle_seq == rseq0
					&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0
					&& c.resolving_members.count() == 0
					&& c.resolving_declared_symbols.count() == 0
					&& can_share_relation(state.depth, sd, td)
				c.relations[cache_idx].set_cond(source, target, .false_, allow_share_false)
				c.rel_write_count++
			}
		}
		if !state.hit_limit && !had_cutoff && !had_sig_cyc && !c.in_variance_probe
			&& !has_ov && state.override_count == 0
			&& exp0 == 0 && us0 == 0
			&& (sd.flags & tf_cacheable_rel) != 0 && (td.flags & tf_cacheable_rel) != 0
			&& c.rules.cycle_seq == cyc0 && c.rules.rel_cycle_seq == rseq0
			&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0
			&& state.relation_count < default_relation_budget - 4
			&& (u32(source) | u32(target)) < u32(0x8000_0000) {
			state.add_fail_key_slow(source, target, skip_we0)
		}
		if _likely_(state.maybe_set.count() == 0) {
			unsafe {
				state.maybe_keys.len = maybe_start
			}
		} else {
			state.reset_maybe_stack(maybe_start, false, false, mut c, cache_idx)
		}
	}
	return res
}

fn (mut c Checker) relate_types(source_in mem.TypeId, target_in mem.TypeId, mut state RelationState) Ternary {
	if _likely_(source_in == target_in) {
		return .true_
	}
	if _unlikely_(source_in == mem.nil_type_id || target_in == mem.nil_type_id
		|| source_in == c.store.error_type || target_in == c.store.error_type
		|| source_in == c.store.wildcard_type || target_in == c.store.wildcard_type) {
		return .true_
	}

	sd := c.store.types.get_unchecked(u32(source_in))
	td := c.store.types.get_unchecked(u32(target_in))
	// Unwrap transparent NoInfer<T> wrapper during type relations
	if _unlikely_(c.store.has_noinfer_types()
		&& (sd.kind == .type_reference || td.kind == .type_reference)) {
		if sd.kind == .type_reference && sd.scalar1 >= 1 && sd.type0 != mem.nil_type_id
			&& (c.store.types.get_unchecked(u32(sd.type0)).object_flags & of_noinfer) != 0 {
			return c.relate_types(c.store.type_list_at(sd.scalar0), target_in, mut state)
		}
		if td.kind == .type_reference && td.scalar1 >= 1 && td.type0 != mem.nil_type_id
			&& (c.store.types.get_unchecked(u32(td.type0)).object_flags & of_noinfer) != 0 {
			return c.relate_types(source_in, c.store.type_list_at(td.scalar0), mut state)
		}
	}
	if (sd.object_flags & of_single_signature_type) != 0
		&& (td.object_flags & of_single_signature_type) != 0 {
		return c.relate_signatures(mem.SignatureId(sd.scalar0), mem.SignatureId(td.scalar0),
			mut state)
	}
	sf := sd.flags
	tf := td.flags

	// Fast identical check
	if state.kind == .identical {
		return c.relate_identical(source_in, target_in, sd, td, mut state)
	}

	// Fast cacheable structured/conditional/indexed-access check (disjoint from all primitive/any/never/null flags)
	if (sf & tf_cacheable_rel) != 0 && (tf & tf_cacheable_rel) != 0 {
		if _likely_(state.override_count == 0) {
			check_shared := state.depth != state.skip_shared_depth
				&& can_share_relation(state.depth, sd, td)
			cached := c.relations[int(state.kind)].get_with_shared(source_in, target_in,
				check_shared)
			if cached == .true_
				|| (cached == .false_ && !state.skip_weak_and_excess && (state.error_node == mem.nil_node_id || state.error_code != 0 || state.error_chain.len > 0 || state.depth >= 8)) {
				return cached
			}
		}
		return c.relate_types_slow(source_in, target_in, sd, td, mut state)
	}

	// Fast primitive/intrinsic relations (before cache lookup)
	if (tf & tf_any_or_unknown) != 0 {
		return .true_
	}
	if (sf & tf_never) != 0 {
		return .true_
	}
	if (sf & tf_any) != 0 {
		if (tf & tf_never) != 0 || state.kind == .strict_subtype {
			return .false_
		}
		return .true_
	}
	if (tf & tf_never) != 0 {
		return c.relate_target_never_slow(source_in, target_in, sd, mut state)
	}
	if (sf & tf_unknown) != 0 {
		if state.kind == .comparable {
			return .true_
		}
		if !((state.kind == .assignable || state.kind == .comparable)
			&& (td.kind in [.indexed_access, .conditional]
				|| (tf & (tf_union | tf_intersection)) != 0)) {
			return .false_
		}
	}

	if (sf & (tf_nullable | tf_undefined | tf_null)) != 0 {
		if !c.strict_null_checks() {
			return .true_
		}
		if (sf & tf_undefined) != 0 && (tf & (tf_undefined | tf_void | tf_any_or_unknown)) != 0 {
			return .true_
		}
		if (sf & tf_null) != 0 && (tf & (tf_null | tf_any_or_unknown)) != 0 {
			return .true_
		}
	}

	if state.kind == .comparable && (sf & tf_void) != 0 && (tf & tf_undefined) != 0 {
		return .true_
	}

	// Non-structured primitives/literals/enums cannot cycle or recurse deeply: skip cache & stack overhead
	if (sf & tf_structured_or_instantiable) == 0 && (tf & tf_structured_or_instantiable) == 0 {
		if state.kind != .comparable && (sf & tf_intrinsic) != 0 && (tf & tf_intrinsic) != 0
			&& (sf & tf) == 0 {
			return .false_
		}
		return c.relate_simple_types(source_in, target_in, sd, td, mut state)
	}
	// Plain non-instantiable objects/interfaces/tuples are never assignable/subtype of primitive/literal/unique-symbol types
	// (Exclude type_reference / mapped / reverse_mapped so deferred aliases & mapped types expand in relate_types_worker)
	if state.kind != .comparable && (sf & tf_object) != 0 && (sf & tf_instantiable) == 0
		&& (sd.kind == .object || sd.kind == .interface || sd.kind == .tuple)
		&& (sd.object_flags & (of_alias_target | of_mapped | of_reverse_mapped)) == 0
		&& (tf & (tf_string | tf_number | tf_boolean | tf_big_int | tf_es_symbol | tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal | tf_unique_es_symbol)) != 0
		&& (tf & (tf_enum | tf_enum_literal | tf_template_literal | tf_string_mapping)) == 0 {
		return .false_
	}
	// Under strictNullChecks, undefined/null/void are never assignable/subtype of plain objects/interfaces/tuples
	if state.kind != .comparable && (sf & (tf_undefined | tf_null | tf_void)) != 0
		&& (tf & tf_object) != 0 && (tf & tf_instantiable) == 0
		&& (td.kind == .object || td.kind == .interface || td.kind == .tuple)
		&& (td.object_flags & (of_alias_target | of_mapped | of_reverse_mapped)) == 0
		&& c.strict_null_checks() {
		return .false_
	}

	return c.relate_types_slow(source_in, target_in, sd, td, mut state)
}

@[noinline]
fn (mut c Checker) relate_identical(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	if source == target {
		return .true_
	}
	// Fresh vs regular literal with same value are identical
	if sd.kind == .literal && td.kind == .literal && sd.literal_kind == td.literal_kind {
		return match sd.literal_kind {
			.string {
				if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
			}
			.number {
				if sd.f64_val() == td.f64_val() { Ternary.true_ } else { Ternary.false_ }
			}
			.boolean {
				if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
			}
			.big_int {
				if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
			}
			.enum_literal {
				if sd.symbol == td.symbol && sd.type1 == td.type1 {
					Ternary.true_
				} else {
					Ternary.false_
				}
			}
			else { Ternary.false_ }
		}
	}
	if sd.flags != td.flags {
		return .false_
	}
	if sd.kind == .union && td.kind == .union {
		if sd.scalar1 != td.scalar1 {
			return .false_
		}
		for si in 0 .. sd.scalar1 {
			s_elem := c.store.type_list_at(sd.scalar0 + si)
			mut found := false
			for ti in 0 .. td.scalar1 {
				t_elem := c.store.type_list_at(td.scalar0 + ti)
				if c.relate_types(s_elem, t_elem, mut state) != .false_ {
					found = true
					break
				}
			}
			if !found {
				return .false_
			}
		}
		return .true_
	}
	if sd.kind == .intersection && td.kind == .intersection {
		if sd.scalar1 != td.scalar1 {
			return .false_
		}
		for si in 0 .. sd.scalar1 {
			s_elem := c.store.type_list_at(sd.scalar0 + si)
			mut found := false
			for ti in 0 .. td.scalar1 {
				t_elem := c.store.type_list_at(td.scalar0 + ti)
				if c.relate_types(s_elem, t_elem, mut state) != .false_ {
					found = true
					break
				}
			}
			if !found {
				return .false_
			}
		}
		return .true_
	}
	if sd.kind == .conditional && td.kind == .conditional {
		if c.relate_types(sd.type0, td.type0, mut state) != .false_
			&& c.relate_types(sd.type1, td.type1, mut state) != .false_
			&& c.relate_types(c.cond_true_type(source), c.cond_true_type(target), mut state) != .false_
			&& c.relate_types(c.cond_false_type(source), c.cond_false_type(target), mut state) != .false_ {
			return .true_
		}
		return .false_
	}
	if sd.kind == .indexed_access && td.kind == .indexed_access {
		if c.relate_types(sd.type0, td.type0, mut state) != .false_
			&& c.relate_types(sd.type1, td.type1, mut state) != .false_ {
			return .true_
		}
		return .false_
	}
	if (sd.flags & tf_object) != 0 && (td.flags & tf_object) != 0 {
		if (sd.object_flags & of_single_signature_type) != 0
			&& (td.object_flags & of_single_signature_type) != 0 {
			return c.relate_signatures(mem.SignatureId(sd.scalar0), mem.SignatureId(td.scalar0),
				mut state)
		}
		// Mutual assignability + exact readonly/optional/member parity
		prev_kind := state.kind
		state.kind = .assignable
		ab := c.relate_types(source, target, mut state)
		ba := if ab != .false_ {
			c.relate_types(target, source, mut state)
		} else {
			Ternary.false_
		}
		state.kind = prev_kind
		if ab == .false_ || ba == .false_ {
			return .false_
		}
		if sd.kind == .type_reference && td.kind == .type_reference
			&& sd.type0 == td.type0 && sd.scalar1 == td.scalar1 {
			mut args_match := true
			for i in 0 .. sd.scalar1 {
				sa := c.store.type_list_at(sd.scalar0 + i)
				ta := c.store.type_list_at(td.scalar0 + i)
				if c.relate_types(sa, ta, mut state) == .false_ {
					args_match = false
					break
				}
			}
			if args_match {
				return .true_
			}
			return .false_
		}
		if (sd.object_flags & of_single_signature_type) != 0
			&& (td.object_flags & of_single_signature_type) != 0 {
			return c.relate_signatures(mem.SignatureId(sd.scalar0), mem.SignatureId(td.scalar0),
				mut state)
		}
		if (sd.object_flags & of_single_signature_type) != 0 {
			tm := c.resolve_structured_type_members(target)
			if tm.props_len != 0 || tm.indices_len != 0 || tm.ctor_sigs_len != 0
				|| tm.call_sigs_len != 1 {
				return .false_
			}
			return c.relate_signatures(mem.SignatureId(sd.scalar0), c.store.sig_list_at(tm.call_sigs_start),
				mut state)
		}
		if (td.object_flags & of_single_signature_type) != 0 {
			sm := c.resolve_structured_type_members(source)
			if sm.props_len != 0 || sm.indices_len != 0 || sm.ctor_sigs_len != 0
				|| sm.call_sigs_len != 1 {
				return .false_
			}
			return c.relate_signatures(c.store.sig_list_at(sm.call_sigs_start),
				mem.SignatureId(td.scalar0), mut state)
		}
		sm := c.resolve_structured_type_members(source)
		tm := c.resolve_structured_type_members(target)
		if sm.props_len != tm.props_len || sm.call_sigs_len != tm.call_sigs_len
			|| sm.ctor_sigs_len != tm.ctor_sigs_len || sm.indices_len != tm.indices_len {
			return .false_
		}
		for pi in 0 .. sm.props_len {
			sp := c.store.prop_at(sm.props_start + pi)
			tp := c.store.find_property_in_members(tm, sp.name_atom) or { return .false_ }
			if sp.is_readonly() != tp.is_readonly() || sp.is_optional() != tp.is_optional() {
				return .false_
			}
			if c.relate_types(sp.prop_type, tp.prop_type, mut state) == .false_ {
				return .false_
			}
		}
		for ii in 0 .. sm.indices_len {
			s_ix := c.store.index_at(sm.indices_start + ii)
			mut found_ix := false
			for ti in 0 .. tm.indices_len {
				t_ix := c.store.index_at(tm.indices_start + ti)
				if c.relate_types(s_ix.key_type, t_ix.key_type, mut state) != .false_ {
					if s_ix.is_readonly != t_ix.is_readonly
						|| c.relate_types(s_ix.value_type, t_ix.value_type, mut state) == .false_ {
						return .false_
					}
					found_ix = true
					break
				}
			}
			if !found_ix {
				return .false_
			}
		}
		for si in 0 .. sm.call_sigs_len {
			s_sig := c.store.sig_list_at(sm.call_sigs_start + si)
			mut found_sig := false
			for ti in 0 .. tm.call_sigs_len {
				t_sig := c.store.sig_list_at(tm.call_sigs_start + ti)
				if c.relate_signatures(s_sig, t_sig, mut state) != .false_ {
					found_sig = true
					break
				}
			}
			if !found_sig {
				return .false_
			}
		}
		for ci in 0 .. sm.ctor_sigs_len {
			s_sig := c.store.sig_list_at(sm.ctor_sigs_start + ci)
			mut found_sig := false
			for ti in 0 .. tm.ctor_sigs_len {
				t_sig := c.store.sig_list_at(tm.ctor_sigs_start + ti)
				if c.relate_signatures(s_sig, t_sig, mut state) != .false_ {
					found_sig = true
					break
				}
			}
			if !found_sig {
				return .false_
			}
		}
		return .true_
	}
	return .false_
}

@[noinline]
fn (mut c Checker) relate_simple_types(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	sf := sd.flags
	tf := td.flags
	if state.kind != .comparable && (sf & tf_intrinsic) != 0 && (tf & tf_intrinsic) != 0
		&& (sf & tf) == 0 {
		return .false_
	}
	if (sf & tf_string_literal) != 0 {
		if (tf & tf_string) != 0 {
			return .true_
		}
		if (tf & tf_string_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
	}
	if (sf & tf_enum_literal) != 0 {
		if (tf & tf_enum_literal) != 0 && sd.symbol == td.symbol {
			return .true_
		}
		if (tf & tf_enum) != 0 {
			if sd.type1 == target {
				return .true_
			}
			if sd.symbol != nil_global_symbol_id && td.symbol != nil_global_symbol_id
				&& c.env.get_symbol_compact(sd.symbol).parent == td.symbol {
				return .true_
			}
		}
		if sd.type0 != mem.nil_type_id && (tf & tf_enum_literal) == 0 && (tf & tf_enum) == 0 {
			return c.relate_types(sd.type0, target, mut state)
		}
		if (tf & tf_enum_literal) != 0 {
			return .false_
		}
	}
	if (sf & tf_number_literal) != 0 {
		if (tf & tf_number) != 0 {
			return .true_
		}
		if (tf & tf_number_literal) != 0 {
			return if sd.f64_val() == td.f64_val() { Ternary.true_ } else { Ternary.false_ }
		}
		if (tf & tf_enum) != 0 && (tf & tf_enum_literal) == 0 && !c.is_string_only_enum(target) {
			return .true_
		}
	}
	if (sf & tf_boolean_literal) != 0 {
		if (tf & tf_boolean) != 0 {
			return .true_
		}
		if (tf & tf_boolean_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
	}
	if (sf & tf_big_int_literal) != 0 {
		if (tf & tf_big_int) != 0 {
			return .true_
		}
		if (tf & tf_big_int_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
	}
	if (sf & tf_enum) != 0 {
		if (tf & tf_enum) != 0 && sd.symbol == td.symbol {
			return .true_
		}
		if (tf & tf_number) != 0 && !c.is_string_only_enum(source) {
			return .true_
		}
	}
	if (sf & tf_unique_es_symbol) != 0 {
		if (tf & tf_unique_es_symbol) != 0 {
			return if sd.symbol == td.symbol { Ternary.true_ } else { Ternary.false_ }
		}
		if (tf & tf_es_symbol) != 0 {
			return .true_
		}
	}
	if (tf & tf_non_primitive) != 0 && (sf & tf_non_primitive) != 0 {
		return .true_
	}
	if state.kind == .comparable && c.check_reverse_comparable_slow(source, target, state.depth) {
		return .true_
	}
	return .false_
}

@[noinline]
fn (mut c Checker) check_reverse_comparable_slow(source mem.TypeId, target mem.TypeId, depth int) bool {
	if c.rel_scratch_used < c.rel_scratch_pool.len {
		sidx := c.rel_scratch_used
		c.rel_scratch_used++
		ra, ta := c.relations[0].acquire_rel_arenas(sidx)
		c.rel_scratch_pool[sidx].reset_for_call_with_arenas(.assignable, mem.nil_node_id,
			ra, ta)
		c.rel_scratch_pool[sidx].depth = depth
		rev_res := c.relate_types(target, source, mut c.rel_scratch_pool[sidx])
		c.rel_scratch_used--
		return rev_res != .false_
	}
	c.rel_scratch_used++
	mut rev := RelationState{
		kind:  .assignable
		depth: depth
	}
	rev_res := c.relate_types(target, source, mut rev)
	c.rel_scratch_used--
	rev.maybe_set.free()
	unsafe {
		rev.source_stack.free()
		rev.target_stack.free()
		rev.source_identities.free()
		rev.target_identities.free()
		rev.source_id_blooms.free()
		rev.target_id_blooms.free()
		rev.source_id_non_one.free()
		rev.target_id_non_one.free()
		rev.maybe_keys.free()
		rev.error_args.free()
	}
	return rev_res != .false_
}

@[noinline]
fn (mut c Checker) relate_simplifiable_types_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) ?Ternary {
	if sd.kind == .indexed_access {
		resolved := c.get_simplified_type(source, false)
		if resolved != source && resolved != mem.nil_type_id {
			return c.relate_types(resolved, target, mut state)
		}
	}
	if td.kind == .indexed_access {
		resolved := c.get_simplified_type(target, false)
		if resolved != target && resolved != mem.nil_type_id {
			return c.relate_types(source, resolved, mut state)
		}
	}
	if sd.kind == .conditional {
		if td.kind == .conditional {
			if c.is_type_identical_to(sd.type0, td.type0)
				&& c.is_type_identical_to(sd.type1, td.type1)
				&& c.relate_types(c.cond_true_type(source), c.cond_true_type(target), mut state) != .false_
				&& c.relate_types(c.cond_false_type(source), c.cond_false_type(target), mut state) != .false_ {
				return .true_
			}
		}
		resolved := c.get_simplified_conditional_type(source)
		if resolved != source && resolved != mem.nil_type_id {
			return c.relate_types(resolved, target, mut state)
		}
		if c.in_variance_probe
			&& (c.type_contains_variance_marker(sd.type0, 0)
				|| c.type_contains_variance_marker(sd.type1, 0)) {
			c.variance_unmeasurable = true
			return .false_
		}
		if state.kind == .comparable {
			con := c.get_base_constraint_of_type(source)
			if con != mem.nil_type_id && con != source
				&& c.relate_types(con, target, mut state) != .false_ {
				return .true_
			}
		}
		if state.kind == .assignable && state.depth < 16 {
			saved_err := state.error_node
			state.error_node = mem.nil_node_id
			s_true := c.cond_true_type(source)
			mut t_branch := s_true
			if s_true == sd.type0 {
				mut ibuf := [2]mem.TypeId{}
				ibuf[0] = sd.type0
				ibuf[1] = sd.type1
				t_branch = c.get_intersection_type(ptr_view(unsafe { &ibuf[0] }, 2))
			}
			if sd.type1 != mem.nil_type_id
				&& (c.store.flags(sd.type1) & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) == 0 {
				mut ip_buf := InferParamsBuf{}
				c.collect_infer_type_params_buf(sd.type1, mut ip_buf)
				infer_p := ip_buf.view()
				if infer_p.len > 0 {
					if infer_p.len <= 8 {
						mut inf_vals_buf := [8]mem.TypeId{}
						for idx_i, ip in infer_p {
							con := c.get_constraint_of_type_parameter(ip)
							inf_vals_buf[idx_i] = if con != mem.nil_type_id && con != ip {
								con
							} else {
								c.store.any_type
							}
						}
						inf_mapper := c.store.create_type_mapper(infer_p, ptr_view(unsafe { &inf_vals_buf[0] },
							infer_p.len))
						t_branch = c.instantiate_type(t_branch, inf_mapper)
					} else if mut ta := state.ensure_temp_arena_ptr() {
						t_mark := ta.mark()
						mut inf_vals := rel_temp_alloc_empty[mem.TypeId](mut ta, infer_p.len)
						for ip in infer_p {
							con := c.get_constraint_of_type_parameter(ip)
							v := if con != mem.nil_type_id && con != ip {
								con
							} else {
								c.store.any_type
							}
							rel_temp_push(mut inf_vals, mut ta, v)
						}
						inf_mapper := c.store.create_type_mapper(infer_p, inf_vals)
						ta.rewind(t_mark)
						t_branch = c.instantiate_type(t_branch, inf_mapper)
					} else {
						mut inf_vals := []mem.TypeId{cap: infer_p.len}
						for ip in infer_p {
							con := c.get_constraint_of_type_parameter(ip)
							v := if con != mem.nil_type_id && con != ip {
								con
							} else {
								c.store.any_type
							}
							inf_vals << v
						}
						inf_mapper := c.store.create_type_mapper(infer_p, inf_vals)
						unsafe {
							inf_vals.free()
						}
						t_branch = c.instantiate_type(t_branch, inf_mapper)
					}
				}
				ip_buf.free()
			}
			mut f_branch := c.cond_false_type(source)
			if (c.store.flags(t_branch) & tf_any) != 0 && (c.store.flags(f_branch) & tf_any) == 0 {
				t_branch = c.store.never_type
			} else if (c.store.flags(f_branch) & tf_any) != 0
				&& (c.store.flags(t_branch) & tf_any) == 0 {
				f_branch = c.store.never_type
			}
			t_ok := c.relate_types(t_branch, target, mut state)
			f_ok := if t_ok != .false_ {
				c.relate_types(f_branch, target, mut state)
			} else {
				Ternary.false_
			}
			state.error_node = saved_err
			if t_ok != .false_ && f_ok != .false_ {
				return if t_ok == .maybe || f_ok == .maybe {
					Ternary.maybe
				} else {
					Ternary.true_
				}
			}
		}
	}
	if td.kind == .conditional {
		resolved := c.get_simplified_conditional_type(target)
		if resolved != target && resolved != mem.nil_type_id {
			return c.relate_types(source, resolved, mut state)
		}
		if !c.in_variance_probe && state.depth < 16
			&& !c.type_contains_outer_type_parameter(td.type1)
			&& c.object_could_contain_type_vars(td.type1)
			&& c.store.kind(td.type0) == .object && c.store.kind(td.type1) == .object {
			t_true := c.cond_true_type(target)
			if t_true != mem.nil_type_id {
				if ev := c.try_evaluate_structural_infer_conditional(td.type0, td.type1,
					t_true) {
					return c.relate_types(source, ev, mut state)
				}
			}
		}
		if c.in_variance_probe
			&& (c.type_contains_variance_marker(td.type0, 0)
				|| c.type_contains_variance_marker(td.type1, 0)) {
			c.variance_unmeasurable = true
			return .false_
		}
		if state.kind == .assignable && c.store.kind(td.type0) != .type_parameter
			&& !c.object_could_contain_type_vars(td.type1) && state.depth < 16 {
			t_true := c.cond_true_type(target)
			if t_true != mem.nil_type_id {
				saved_err := state.error_node
				saved_ovr := state.error_node_override
				state.error_node = mem.nil_node_id
				ok2 := c.relate_types(source, t_true, mut state) != .false_
				mut ok3 := false
				if ok2 {
					t_false := c.cond_false_type(target)
					if t_false != mem.nil_type_id {
						ok3 = c.relate_types(source, t_false, mut state) != .false_
					}
				}
				state.error_node = saved_err
				state.error_node_override = saved_ovr
				if ok3 {
					return .true_
				}
			}
		}
		if state.kind == .comparable {
			con := c.get_base_constraint_of_type(target)
			if con != mem.nil_type_id && con != target
				&& c.relate_types(source, con, mut state) != .false_ {
				return .true_
			}
		}
	}
	if sd.kind == .conditional && td.kind == .conditional {
		if c.is_type_identical_to(sd.type0, td.type0)
			&& c.is_type_identical_to(sd.type1, td.type1)
			&& c.relate_types(c.cond_true_type(source), c.cond_true_type(target), mut state) != .false_
			&& c.relate_types(c.cond_false_type(source), c.cond_false_type(target), mut state) != .false_ {
			return .true_
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) relate_target_union_split_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState, saved_code u32, saved_src mem.TypeId, saved_tgt mem.TypeId, saved_atom mem.AtomId, saved_args []string) ?Ternary {
	is_anon_or_lit := (sd.object_flags & (of_anonymous | of_object_literal)) != 0
	max_split_props := if is_anon_or_lit { 24 } else { 12 }
	sm := c.resolve_structured_type_members(source)
	if !(sm.props_len > 0 && sm.props_len <= u32(max_split_props)
		&& sm.call_sigs_len == 0 && sm.ctor_sigs_len == 0) {
		return none
	}
	state.union_split_depth++
	np := int(sm.props_len)
	mut split_vars := [18]mem.TypeId{}
	for pi in 0 .. np {
		sp := c.store.prop_at(sm.props_start + u32(pi))
		mut sp_ty := sp.prop_type
		if state.override_count > 0 {
			ov := state.get_override_for(source, sp.name_atom)
			if ov != mem.nil_type_id {
				sp_ty = ov
			}
		}
		sp_d := c.store.types.get_unchecked(u32(sp_ty))
		is_bool_split := (sp_d.flags & tf_boolean) != 0
		is_union_split := (sp_d.flags & tf_union) != 0 && sp_d.scalar1 >= 2
			&& sp_d.scalar1 <= 16
		if !is_bool_split && !is_union_split {
			continue
		}
		mut n_vars := 0
		if is_bool_split {
			split_vars[0] = c.store.true_type
			split_vars[1] = c.store.false_type
			n_vars = 2
		} else {
			mut has_unit_or_nullish := sp.is_optional()
			mut can_split := sp_d.scalar1 <= 8
			for vi in 0 .. sp_d.scalar1 {
				um := c.store.type_list_at(sp_d.scalar0 + vi)
				mf := c.store.flags(um)
				if (mf & (tf_unit | tf_undefined | tf_null | tf_never)) != 0 {
					has_unit_or_nullish = true
				}
				if (mf & tf_boolean) != 0 {
					if n_vars + 2 > 16 {
						can_split = false
						break
					}
					split_vars[n_vars] = c.store.true_type
					split_vars[n_vars + 1] = c.store.false_type
					n_vars += 2
				} else {
					if n_vars >= 16 {
						can_split = false
						break
					}
					split_vars[n_vars] = um
					n_vars++
				}
			}
			if !can_split || !has_unit_or_nullish || n_vars < 2 {
				continue
			}
		}
		mut first_pt := mem.nil_type_id
		mut has_diff := false
		mut saw_missing := false
		mut saw_unit_tgt := false
		for ti in 0 .. td.scalar1 {
			tm := c.store.type_list_at(td.scalar0 + ti)
			if tp := c.get_property_of_type(tm, sp.name_atom) {
				if (c.store.flags(tp.prop_type) & (tf_unit | tf_boolean)) != 0 {
					saw_unit_tgt = true
				}
				if first_pt == mem.nil_type_id {
					first_pt = tp.prop_type
				} else if tp.prop_type != first_pt {
					has_diff = true
					break
				}
			} else {
				saw_missing = true
			}
			if saw_missing && first_pt != mem.nil_type_id && saw_unit_tgt {
				has_diff = true
				break
			}
		}
		if !has_diff {
			continue
		}
		if !state.push_override(source, sp.name_atom, split_vars[0]) {
			continue
		}
		state.pop_override()
		mut all_variants_ok := true
		mut variant_res := Ternary.true_
		saved_err_chain_len := state.error_chain.len
		for vi in 0 .. n_vars {
			v_ty := split_vars[vi]
			v_force_req := sp.is_optional()
				&& (c.store.flags(v_ty) & (tf_undefined | tf_null | tf_void)) == 0
			state.push_override_ex(source, sp.name_atom, v_ty, v_force_req)
			vr := c.relate_types(source, target, mut state)
			state.pop_override()
			if vr == .false_ {
				all_variants_ok = false
				break
			}
			if vr == .maybe {
				variant_res = .maybe
			}
		}
		if all_variants_ok {
			state.union_split_depth--
			state.error_code = saved_code
			state.error_src_ty = saved_src
			state.error_tgt_ty = saved_tgt
			state.error_prop_atom = saved_atom
			state.truncate_error_chain(saved_err_chain_len)
			if saved_args.len > 0 {
				state.error_args = saved_args
			} else if state.error_args.len > 0 {
				state.error_args.clear()
			}
			return variant_res
		}
		state.error_code = saved_code
		state.error_src_ty = saved_src
		state.error_tgt_ty = saved_tgt
		state.error_prop_atom = saved_atom
		state.truncate_error_chain(saved_err_chain_len)
		if saved_args.len > 0 {
			state.error_args = saved_args
		} else if state.error_args.len > 0 {
			state.error_args.clear()
		}
	}
	state.union_split_depth--
	return none
}

@[noinline]
fn (mut c Checker) relate_mapped_types_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) ?Ternary {
	if sd.kind == .mapped && td.kind == .mapped && state.kind != .identical {
		s_rank := if (sd.scalar0 & 8) != 0 {
			-1
		} else if (sd.scalar0 & 4) != 0 {
			1
		} else {
			0
		}
		t_rank := if (td.scalar0 & 8) != 0 {
			-1
		} else if (td.scalar0 & 4) != 0 {
			1
		} else {
			0
		}
		s_ex := c.store.type_extra_of(sd)
		t_ex := c.store.type_extra_of(td)
		if s_rank <= t_rank && s_ex.type2 != mem.nil_type_id && t_ex.type2 != mem.nil_type_id
			&& sd.type1 != mem.nil_type_id && td.type1 != mem.nil_type_id
			&& sd.type0 != mem.nil_type_id && td.type0 != mem.nil_type_id {
			if c.relate_types(t_ex.type2, s_ex.type2, mut state) != .false_ {
				mp := c.store.create_simple_type_mapper(sd.type0, td.type0)
				s_name := if s_ex.type3 != mem.nil_type_id {
					c.instantiate_type(s_ex.type3, mp)
				} else {
					mem.nil_type_id
				}
				if s_name == t_ex.type3 {
					s_tmpl := c.instantiate_type(sd.type1, mp)
					return c.relate_types(s_tmpl, td.type1, mut state)
				}
			}
			return .false_
		}
	}
	if td.kind == .mapped && state.kind != .identical {
		ev_t := c.evaluate_mapped_type(target)
		if ev_t != target && ev_t != mem.nil_type_id {
			return c.relate_types(source, ev_t, mut state)
		}
		t_ex := c.store.type_extra_of(td)
		if t_ex.type3 == mem.nil_type_id && (td.scalar0 & 8) == 0 && state.expand_depth < 16 {
			t_con_d := c.store.types.get_unchecked(u32(t_ex.type2))
			if t_con_d.kind == .index && t_con_d.type0 != mem.nil_type_id
				&& t_con_d.type0 != target {
				t_src := t_con_d.type0
				tmpl_d := c.store.types.get_unchecked(u32(td.type1))
				mut tmpl_ok := tmpl_d.kind == .indexed_access && tmpl_d.type0 == t_src
					&& tmpl_d.type1 == td.type0
				if !tmpl_ok {
					saved_err := state.error_node
					saved_ovr := state.error_node_override
					state.error_node = mem.nil_node_id
					ia := c.get_indexed_access_type(t_src, td.type0, AccessFlags(0))
					tmpl_ok = c.relate_types(ia, td.type1, mut state) != .false_
					state.error_node = saved_err
					state.error_node_override = saved_ovr
				}
				if tmpl_ok {
					if source == t_src {
						return .true_
					}
					saved_err := state.error_node
					saved_ovr := state.error_node_override
					state.error_node = mem.nil_node_id
					state.expand_depth++
					r := c.relate_types(source, t_src, mut state)
					state.expand_depth--
					state.error_node = saved_err
					state.error_node_override = saved_ovr
					if r != .false_ {
						return r
					}
				}
			}
		}
		if t_ex.type3 != mem.nil_type_id && (td.scalar0 & 4) == 0 && (td.scalar0 & 8) == 0
			&& sd.kind != .mapped && sd.kind !in [
			.type_parameter,
			.substitution,
			.indexed_access,
			.conditional,
			.index,
		] && state.expand_depth < 16 {
			is_prim_arr_or_fresh := (sd.flags & (tf_primitive | tf_nullable)) != 0
				|| sd.kind == .tuple || (sd.object_flags & of_fresh_literal) != 0
				|| (sd.kind == .type_reference && c.is_array_type(source))
			t3_kind := c.store.kind(t_ex.type3)
			if is_prim_arr_or_fresh && (t3_kind == .template_literal || t3_kind == .type_parameter
				|| (c.store.get_tp_var_bits(t_ex.type3) & 3) != 1) {
				mut t_keys := t_ex.type3
				if td.type0 != mem.nil_type_id && t_ex.type2 != mem.nil_type_id
					&& t3_kind != .type_parameter {
					mp_k := c.store.create_simple_type_mapper(td.type0, t_ex.type2)
					t_keys = c.instantiate_type(t_ex.type3, mp_k)
				} else if t_keys == td.type0 && t_ex.type2 != mem.nil_type_id {
					t_keys = t_ex.type2
				}
				if c.type_contains_type_parameter(t_keys) {
					s_keys := c.get_index_type(source, IndexFlags(0))
					saved_err := state.error_node
					saved_ovr := state.error_node_override
					state.error_node = mem.nil_node_id
					state.expand_depth++
					keys_ok := c.relate_types(t_keys, s_keys, mut state) != .false_
					state.expand_depth--
					state.error_node = saved_err
					state.error_node_override = saved_ovr
					if !keys_ok {
						if state.error_node != mem.nil_node_id && state.error_code == 0
							&& (sd.object_flags & of_fresh_literal) != 0 {
							if sm_m := c.store.get_members(source) {
								for si in 0 .. sm_m.props_len {
									sp := c.store.prop_at(sm_m.props_start + si)
									lit_k := c.store.get_string_literal_type_atom(sp.name_atom,
										false)
									if !c.is_type_assignable_to(lit_k, t_keys) {
										state.error_code = 2353
										state.error_prop_atom = sp.name_atom
										state.error_tgt_ty = target
										sp_dn := c.store.prop_decl_node(sp)
										if sp.decl_file() == c.sf.file_id
											&& sp_dn != mem.nil_node_id {
											state.error_node_override = sp_dn
										}
										break
									}
								}
							}
						}
						return .false_
					}
				}
			}
		}
	}

	if sd.kind == .mapped {
		ev := c.evaluate_mapped_type(source)
		if ev != source && ev != mem.nil_type_id {
			return c.relate_types(ev, target, mut state)
		}
		if state.expand_depth < 16 {
			bc := c.get_base_constraint_of_type(source)
			if bc != mem.nil_type_id && bc != source {
				state.expand_depth++
				r := c.relate_types(bc, target, mut state)
				state.expand_depth--
				return r
			}
		}
		s_ex := c.store.type_extra_of(sd)
		if state.kind != .identical && s_ex.type3 == mem.nil_type_id && (sd.scalar0 & 4) == 0
			&& state.expand_depth < 16 {
			s_con_d := c.store.types.get_unchecked(u32(s_ex.type2))
			if s_con_d.kind == .index && s_con_d.type0 != mem.nil_type_id
				&& s_con_d.type0 != source {
				s_src := s_con_d.type0
				s_tmpl_d := c.store.types.get_unchecked(u32(sd.type1))
				mut s_tmpl_ok := s_tmpl_d.kind == .indexed_access && s_tmpl_d.type0 == s_src
					&& s_tmpl_d.type1 == sd.type0
				if !s_tmpl_ok {
					saved_err := state.error_node
					saved_ovr := state.error_node_override
					state.error_node = mem.nil_node_id
					ia := c.get_indexed_access_type(s_src, sd.type0, AccessFlags(0))
					s_tmpl_ok = c.relate_types(sd.type1, ia, mut state) != .false_
					state.error_node = saved_err
					state.error_node_override = saved_ovr
				}
				if s_tmpl_ok {
					saved_err := state.error_node
					saved_ovr := state.error_node_override
					state.error_node = mem.nil_node_id
					state.expand_depth++
					r := c.relate_types(s_src, target, mut state)
					state.expand_depth--
					state.error_node = saved_err
					state.error_node_override = saved_ovr
					if r != .false_ {
						return r
					}
				}
			}
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) relate_derived_base_type_slow(source mem.TypeId, target mem.TypeId, mut state RelationState) ?Ternary {
	mut eff_tgt := target
	for _ in 0 .. 4 {
		etd := c.store.types.get_unchecked(u32(eff_tgt))
		if etd.kind != .type_reference || etd.scalar1 == 0 {
			break
		}
		if base_match := c.find_base_type_matching(source, source, etd.type0, 0) {
			bm_d := c.store.types.get_unchecked(u32(base_match))
			if bm_d.kind == .type_reference && bm_d.scalar1 == etd.scalar1 {
				vr := c.relate_same_target_type_args(etd.type0, bm_d.scalar0,
					etd.scalar0, etd.scalar1, mut state)
				if vr == .true_ {
					return .true_
				}
			}
			break
		}
		if next_tgt := c.unwrap_empty_single_base_interface(eff_tgt) {
			eff_tgt = next_tgt
			continue
		}
		break
	}
	return none
}

@[inline]
fn (c &Checker) is_known_empty_object_type(ty mem.TypeId, d &TypeData) bool {
	if ty == c.store.empty_object_type {
		return true
	}
	if (d.flags & tf_object) == 0 || (d.object_flags & of_single_signature_type) != 0 {
		return false
	}
	if rm := c.store.get_members(ty) {
		return rm.props_len == 0 && rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0
			&& rm.indices_len == 0
	}
	return false
}

@[noinline]
fn (mut c Checker) relate_intersection_target_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	sf := sd.flags
	t_ptr := c.store.type_lists.view_ptr(td.scalar0, td.scalar1)
	mut has_complex_member := false
	mut all_obj_members := true
	mut has_empty_obj := false
	mut has_non_empty_obj := false
	mut all_non_empty_are_prim := true
	for i in 0 .. td.scalar1 {
		m := if !isnil(t_ptr) {
			unsafe { t_ptr[i] }
		} else {
			c.store.type_list_at(td.scalar0 + i)
		}
		md := c.store.types.get_unchecked(u32(m))
		mf := md.flags
		if (mf & (tf_union | tf_type_parameter | tf_conditional | tf_indexed_access | tf_any | tf_unknown)) != 0 {
			has_complex_member = true
			all_obj_members = false
			all_non_empty_are_prim = false
			break
		}
		if (mf & tf_object) != 0 {
			if c.is_known_empty_object_type(m, md) {
				has_empty_obj = true
			} else {
				has_non_empty_obj = true
				all_non_empty_are_prim = false
			}
		} else {
			all_obj_members = false
			if (mf & (tf_string | tf_number | tf_big_int | tf_boolean | tf_es_symbol | tf_string_literal | tf_number_literal | tf_big_int_literal | tf_boolean_literal | tf_unique_es_symbol)) == 0
				|| (mf & (tf_intersection | tf_instantiable | tf_nullable | tf_void | tf_never)) != 0 {
				all_non_empty_are_prim = false
			}
		}
	}
	if !has_complex_member && has_empty_obj {
		if all_obj_members && !has_non_empty_obj {
			if (sf & (tf_undefined | tf_null | tf_void)) != 0 && c.strict_null_checks() {
				return .false_
			}
			if (sf & (tf_nullable | tf_void | tf_instantiable | tf_unknown)) == 0 {
				return .true_
			}
		} else if all_non_empty_are_prim {
			if (sf & (tf_undefined | tf_null | tf_void)) != 0 && c.strict_null_checks() {
				return .false_
			}
			if (sf & tf_primitive) != 0 && (sf & (tf_undefined | tf_null | tf_void)) == 0 {
				mut all_ok := Ternary.true_
				for i in 0 .. td.scalar1 {
					m := if !isnil(t_ptr) {
						unsafe { t_ptr[i] }
					} else {
						c.store.type_list_at(td.scalar0 + i)
					}
					md := c.store.types.get_unchecked(u32(m))
					if c.is_known_empty_object_type(m, md) {
						continue
					}
					r := c.relate_types(source, m, mut state)
					if r == .false_ {
						return .false_
					}
					if r == .maybe {
						all_ok = .maybe
					}
				}
				return all_ok
			}
			if state.kind != .comparable && (sf & tf_object) != 0 && (sf & tf_instantiable) == 0
				&& (sd.kind == .object || sd.kind == .interface || sd.kind == .tuple)
				&& (sd.object_flags & (of_alias_target | of_mapped | of_reverse_mapped)) == 0 {
				return .false_
			}
		}
	}
	mut checked_target_we := false
	if all_obj_members && has_non_empty_obj && !state.skip_weak_and_excess
		&& (sf & tf_primitive) != 0 && (sf & (tf_undefined | tf_null | tf_void)) == 0 {
		boxed := c.get_apparent_type(source)
		if boxed != source && boxed != mem.nil_type_id {
			tm := c.resolve_structured_type_members(target)
			sm := c.resolve_structured_type_members(boxed)
			sm_ptr := c.store.props.view_ptr(sm.props_start, sm.props_len)
			tm_ptr := c.store.props.view_ptr(tm.props_start, tm.props_len)
			if !c.check_weak_and_excess_properties(boxed, target, c.store.types.get_unchecked(u32(boxed)),
				sm, tm, sm_ptr, tm_ptr, mut state) {
				return .false_
			}
			checked_target_we = true
		}
	}
	if !has_complex_member && has_non_empty_obj && (sf & tf_object) != 0
		&& (sd.object_flags & of_single_signature_type) == 0 {
		tm := c.resolve_structured_type_members(target)
		if !state.skip_weak_and_excess {
			need_weak := tm.props_len > 0 && !tm.has_required_prop && tm.call_sigs_len == 0
				&& tm.ctor_sigs_len == 0 && tm.indices_len == 0
			need_excess := (sd.object_flags & of_fresh_literal) != 0 && tm.indices_len == 0
			if need_weak || need_excess {
				sm := c.resolve_structured_type_members(source)
				sm_ptr := c.store.props.view_ptr(sm.props_start, sm.props_len)
				tm_ptr := c.store.props.view_ptr(tm.props_start, tm.props_len)
				if !c.check_weak_and_excess_properties(source, target, sd, sm, tm, sm_ptr,
					tm_ptr, mut state) {
					return .false_
				}
			}
			checked_target_we = true
		}
		if tm.indices_len > 0 && tm.props_len > 0 && tm.call_sigs_len == 0
			&& tm.ctor_sigs_len == 0 {
			return c.relate_structured_types(source, target, sd, td, mut state)
		}
	}
	saved_skip := state.skip_weak_and_excess
	saved_did_skip := state.did_skip_weak_and_excess
	mut any_m_skipped_we := false
	mut all_ok := Ternary.true_
	for i in 0 .. td.scalar1 {
		state.skip_weak_and_excess = true
		state.did_skip_weak_and_excess = false
		m := if !isnil(t_ptr) {
			unsafe { t_ptr[i] }
		} else {
			c.store.type_list_at(td.scalar0 + i)
		}
		r := c.relate_types(source, m, mut state)
		if state.did_skip_weak_and_excess {
			any_m_skipped_we = true
		}
		if r == .false_ {
			state.skip_weak_and_excess = saved_skip
			state.did_skip_weak_and_excess = if checked_target_we {
				saved_did_skip
			} else {
				saved_did_skip || any_m_skipped_we
			}
			return .false_
		}
		if r == .maybe {
			all_ok = .maybe
		}
	}
	state.skip_weak_and_excess = saved_skip
	state.did_skip_weak_and_excess = if checked_target_we {
		saved_did_skip
	} else {
		saved_did_skip || any_m_skipped_we
	}
	return all_ok
}

@[noinline]
fn (mut c Checker) relate_intersection_source_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	sf := sd.flags
	tf := td.flags
	s_ptr := c.store.type_lists.view_ptr(sd.scalar0, sd.scalar1)
	if td.kind == .object && (tf & (tf_union | tf_intersection | tf_instantiable)) == 0
		&& (sf & tf_instantiable) == 0 {
		mut all_plain_obj := true
		for i in 0 .. sd.scalar1 {
			m := if !isnil(s_ptr) {
				unsafe { s_ptr[i] }
			} else {
				c.store.type_list_at(sd.scalar0 + i)
			}
			md := c.store.types.get_unchecked(u32(m))
			if md.kind != .object || (md.flags & tf_instantiable) != 0
				|| (md.object_flags & (of_class_or_interface | of_mapped | of_reverse_mapped)) != 0 {
				all_plain_obj = false
				break
			}
		}
		if all_plain_obj {
			tm := c.resolve_structured_type_members(target)
			if tm.indices_len > 0 {
				return c.relate_structured_types(source, target, sd, td, mut state)
			}
		}
	}
	for i in 0 .. sd.scalar1 {
		m := if !isnil(s_ptr) {
			unsafe { s_ptr[i] }
		} else {
			c.store.type_list_at(sd.scalar0 + i)
		}
		r := c.relate_types(m, target, mut state)
		if r != .false_ {
			return r
		}
	}
	if (tf & tf_object) != 0 {
		r_st := c.relate_structured_types(source, target, sd, td, mut state)
		if r_st != .false_ {
			return r_st
		}
	}
	if state.expand_depth < 16 {
		bc := c.get_base_constraint_of_type(source)
		if bc != mem.nil_type_id && bc != source {
			state.expand_depth++
			r := c.relate_types(bc, target, mut state)
			state.expand_depth--
			return r
		}
	}
	return .false_
}

@[noinline]
fn (mut c Checker) relate_primitive_to_structured_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) ?Ternary {
	sf := sd.flags
	tf := td.flags
	if (sf & tf_string) != 0 && td.kind == .template_literal {
		mut all_str := td.scalar1 > 0
		for i in 0 .. td.scalar1 {
			p := c.store.type_list_at(td.scalar0 + i)
			pf := c.store.flags(p)
			if (pf & (tf_string | tf_any)) != 0 {
				continue
			}
			if (pf & tf_string_literal) != 0
				&& c.atom_text(mem.AtomId(c.store.types.get_unchecked(u32(p)).scalar0)) == '' {
				continue
			}
			all_str = false
			break
		}
		if all_str {
			return .true_
		}
	}
	if (sf & tf_string_literal) != 0 {
		if (tf & tf_string) != 0 {
			return .true_
		}
		if (tf & tf_string_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
		if td.kind == .template_literal {
			if c.type_contains_type_parameter(target) {
				return .false_
			}
			s_txt := c.atom_text(mem.AtomId(sd.scalar0))
			return if c.string_matches_template_literal(s_txt, target) {
				Ternary.true_
			} else {
				Ternary.false_
			}
		}
		if td.kind == .string_mapping {
			ev := c.evaluate_string_mapping(target)
			if ev != target {
				return c.relate_types(source, ev, mut state)
			}
		}
	}
	if (sf & tf_enum_literal) != 0 {
		if (tf & tf_enum_literal) != 0 && sd.symbol == td.symbol {
			return .true_
		}
		if (tf & tf_enum) != 0 {
			if sd.type1 == target {
				return .true_
			}
			if sd.symbol != nil_global_symbol_id && td.symbol != nil_global_symbol_id
				&& c.env.get_symbol_compact(sd.symbol).parent == td.symbol {
				return .true_
			}
		}
		if sd.type0 != mem.nil_type_id && (tf & tf_enum_literal) == 0 && (tf & tf_enum) == 0 {
			return c.relate_types(sd.type0, target, mut state)
		}
		if (tf & tf_enum_literal) != 0 {
			return .false_
		}
	}
	if (sf & tf_number_literal) != 0 {
		if (tf & tf_number) != 0 {
			return .true_
		}
		if (tf & tf_number_literal) != 0 {
			return if sd.f64_val() == td.f64_val() { Ternary.true_ } else { Ternary.false_ }
		}
		if (tf & tf_enum) != 0 && (tf & tf_enum_literal) == 0 {
			if !c.is_string_only_enum(target) {
				return .true_
			}
		}
	}
	if (sf & tf_boolean_literal) != 0 {
		if (tf & tf_boolean) != 0 {
			return .true_
		}
		if (tf & tf_boolean_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
	}
	if (sf & tf_big_int_literal) != 0 {
		if (tf & tf_big_int) != 0 {
			return .true_
		}
		if (tf & tf_big_int_literal) != 0 {
			return if sd.scalar0 == td.scalar0 { Ternary.true_ } else { Ternary.false_ }
		}
	}
	if (sf & tf_enum) != 0 {
		if (tf & tf_enum) != 0 && sd.symbol == td.symbol {
			return .true_
		}
		if (tf & tf_number) != 0 && !c.is_string_only_enum(source) {
			return .true_
		}
	}
	if (sf & tf_unique_es_symbol) != 0 {
		if (tf & tf_unique_es_symbol) != 0 {
			return if sd.symbol == td.symbol { Ternary.true_ } else { Ternary.false_ }
		}
		if (tf & tf_es_symbol) != 0 {
			return .true_
		}
	}
	if sd.kind == .template_literal {
		if (tf & tf_string) != 0 {
			return .true_
		}
		if td.kind == .template_literal {
			return c.relate_template_literals(source, target, mut state)
		}
	}
	if sd.kind == .string_mapping {
		ev := c.evaluate_string_mapping(source)
		if ev != source {
			return c.relate_types(ev, target, mut state)
		}
		if td.kind == .string_mapping && sd.scalar0 == td.scalar0 {
			return c.relate_types(sd.type0, td.type0, mut state)
		}
		if (tf & tf_string) != 0 {
			return .true_
		}
	}
	if td.kind == .string_mapping {
		ev_t := c.evaluate_string_mapping(target)
		if ev_t != target {
			return c.relate_types(source, ev_t, mut state)
		}
	}
	if (tf & tf_non_primitive) != 0 {
		if (sf & (tf_object | tf_non_primitive)) != 0 {
			return .true_
		}
		if sd.kind == .type_parameter {
			bc := c.get_base_constraint_of_type(source)
			if bc != mem.nil_type_id && bc != source {
				return c.relate_types(bc, target, mut state)
			}
		}
		return .false_
	}
	if (tf & tf_object) != 0 && td.kind != .mapped && c.is_empty_object_type(target) {
		if (sf & (tf_nullable | tf_void | tf_instantiable | tf_unknown)) == 0 {
			return .true_
		}
	}
	if (sf & tf_primitive) != 0 && (tf & tf_object) != 0 {
		if td.kind == .mapped && state.kind != .identical && (td.scalar0 & 4) == 0
			&& (td.scalar0 & 8) == 0 && c.store.type_extra_of(td).type3 != mem.nil_type_id
			&& c.evaluate_mapped_type(target) == target {
			t_ex := c.store.type_extra_of(td)
			t3_kind := c.store.kind(t_ex.type3)
			if t3_kind == .template_literal || t3_kind == .type_parameter
				|| (c.store.get_tp_var_bits(t_ex.type3) & 3) != 1 {
				mut t_keys := t_ex.type3
				if td.type0 != mem.nil_type_id && t_ex.type2 != mem.nil_type_id
					&& t3_kind != .type_parameter {
					mp_k := c.store.create_simple_type_mapper(td.type0, t_ex.type2)
					t_keys = c.instantiate_type(t_ex.type3, mp_k)
				} else if t_keys == td.type0 && t_ex.type2 != mem.nil_type_id {
					t_keys = t_ex.type2
				}
				if c.type_contains_type_parameter(t_keys) {
					return .false_
				}
			}
		}
		boxed := c.get_apparent_type(source)
		if boxed != source && boxed != mem.nil_type_id {
			saved_code := state.error_code
			saved_src := state.error_src_ty
			saved_tgt := state.error_tgt_ty
			saved_atom := state.error_prop_atom
			saved_args := if state.error_args.len > 0 {
				state.error_args.clone()
			} else {
				empty_view[string]()
			}
			saved_chain_len := state.error_chain.len
			r := c.relate_types(boxed, target, mut state)
			if r == .false_ {
				state.error_code = saved_code
				state.error_src_ty = saved_src
				state.error_tgt_ty = saved_tgt
				state.error_prop_atom = saved_atom
				state.truncate_error_chain(saved_chain_len)
				if saved_args.len > 0 {
					state.error_args = saved_args
				} else if state.error_args.len > 0 {
					state.error_args.clear()
				}
			}
			return r
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) relate_instantiable_types_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) ?Ternary {
	tf := td.flags
	if sd.kind == .substitution {
		r1 := c.relate_types(sd.type0, target, mut state)
		if r1 != .false_ {
			return r1
		}
		if sd.type1 != mem.nil_type_id {
			return c.relate_types(sd.type1, target, mut state)
		}
	}
	if td.kind == .substitution {
		return c.relate_types(source, td.type0, mut state)
	}
	if (td.kind == .mapped && state.kind != .identical) || sd.kind == .mapped {
		if rm_m := c.relate_mapped_types_slow(source, target, sd, td, mut state) {
			return rm_m
		}
	}
	if sd.kind == .type_parameter {
		if td.kind == .type_parameter && ((sd.symbol != nil_global_symbol_id
			&& sd.symbol == td.symbol) || ((sd.extra_u8 & 4) != 0 && (td.extra_u8 & 4) != 0)) {
			if sd.symbol != nil_global_symbol_id && sd.symbol == td.symbol && sd.type0 == td.type0 {
				return .true_
			}
			if (sd.extra_u8 & 4) != 0 && (td.extra_u8 & 4) != 0 {
				s_con := c.get_constraint_of_type_parameter(source)
				t_con := c.get_constraint_of_type_parameter(target)
				if s_con != mem.nil_type_id && t_con != mem.nil_type_id {
					return c.relate_types(s_con, t_con, mut state)
				}
			}
			return .true_
		}
		constraint := c.get_constraint_of_type_parameter(source)
		if constraint != mem.nil_type_id && constraint != source {
			return c.relate_types(constraint, target, mut state)
		}
		if (tf & tf_object) != 0 && c.is_empty_object_type(target) && !c.strict_null_checks() {
			return .true_
		}
		if state.kind == .comparable {
			return .true_
		}
		return .false_
	}
	if td.kind == .type_parameter {
		if state.kind == .comparable {
			constraint := c.get_constraint_of_type_parameter(target)
			if constraint == mem.nil_type_id {
				return .true_
			}
			return c.relate_types(source, constraint, mut state)
		}
		return .false_
	}
	if sd.kind == .index || td.kind == .index {
		s_eval := if sd.kind == .index { c.get_index_type_or_resolved(source) } else { source }
		t_eval := if td.kind == .index { c.get_index_type_or_resolved(target) } else { target }
		if s_eval != source || t_eval != target {
			return c.relate_types(s_eval, t_eval, mut state)
		}
		if sd.kind == .index && td.kind == .index {
			return c.relate_types(td.type0, sd.type0, mut state)
		}
		if sd.kind == .index {
			if state.kind == .comparable
				&& (tf & (tf_string_like | tf_number_like | tf_es_symbol | tf_unique_es_symbol)) != 0 {
				return .true_
			}
			if (tf & (tf_string | tf_number | tf_es_symbol)) != 0 {
				return if (tf & tf_string) != 0 && (tf & tf_number) != 0 && (tf & tf_es_symbol) != 0 {
					Ternary.true_
				} else {
					Ternary.false_
				}
			}
		}
	}
	if sd.kind == .indexed_access && td.kind == .indexed_access && state.kind != .identical {
		if c.relate_types(sd.type0, td.type0, mut state) != .false_
			&& c.relate_types(sd.type1, td.type1, mut state) != .false_ {
			return .true_
		}
	}
	if td.kind == .indexed_access && (state.kind == .assignable || state.kind == .comparable) {
		bc_obj := c.get_base_constraint_of_type(td.type0)
		base_obj := if bc_obj != mem.nil_type_id { bc_obj } else { td.type0 }
		bc_idx := c.get_base_constraint_of_type(td.type1)
		base_idx := if bc_idx != mem.nil_type_id { bc_idx } else { td.type1 }
		if (base_obj != td.type0 || base_idx != td.type1)
			&& ((c.store.known_tp_var_mask(base_obj) & 4) != 0
				|| !c.type_contains_type_parameter(base_obj))
			&& ((c.store.known_tp_var_mask(base_idx) & 4) != 0
				|| !c.type_contains_type_parameter(base_idx)) {
			con := c.get_indexed_access_type(base_obj, base_idx, acc_writing)
			if con != mem.nil_type_id && con != target {
				r := c.relate_types(source, con, mut state)
				if r != .false_ {
					return r
				}
			}
		}
	}
	if (sd.flags & tf_unknown) != 0 {
		return .false_
	}
	if sd.kind == .indexed_access {
		if (c.store.flags(sd.type1) & (tf_string_literal | tf_number_literal)) != 0
			&& c.store.kind(sd.type0) in [.interface, .object, .type_reference, .tuple, .intersection] {
			ev := c.resolve_concrete_indexed_access(sd.type0, sd.type1, sd.scalar0)
			if ev != mem.nil_type_id && ev != source && ev != c.store.any_type {
				return c.relate_types(ev, target, mut state)
			}
		}
		if state.expand_depth < 16 {
			bc := c.get_base_constraint_of_type(source)
			if bc != mem.nil_type_id && bc != source {
				state.expand_depth++
				r := c.relate_types(bc, target, mut state)
				state.expand_depth--
				return r
			}
		}
	}
	return none
}

@[noinline]
fn (mut c Checker) relate_alias_expansion_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) ?Ternary {
	if (sd.kind == .type_reference && (c.store.types.get_unchecked(u32(sd.type0)).object_flags & of_alias_target) != 0
		&& !(td.kind == .type_reference && sd.type0 == td.type0))
		|| (sd.kind == .interface && (sd.object_flags & of_alias_target) != 0) {
		exp := c.expand_deferred_alias_type_ref(source)
		if exp != source && exp != mem.nil_type_id {
			state.expand_depth++
			r := c.relate_types(exp, target, mut state)
			state.expand_depth--
			return r
		}
	}
	if (td.kind == .type_reference && (c.store.types.get_unchecked(u32(td.type0)).object_flags & of_alias_target) != 0
		&& !(sd.kind == .type_reference && sd.type0 == td.type0))
		|| (td.kind == .interface && (td.object_flags & of_alias_target) != 0) {
		exp := c.expand_deferred_alias_type_ref(target)
		if exp != target && exp != mem.nil_type_id {
			state.expand_depth++
			r := c.relate_types(source, exp, mut state)
			state.expand_depth--
			if r == .false_ && state.error_node != mem.nil_node_id
				&& state.error_code == 2353 && state.error_tgt_ty == exp {
				state.error_tgt_ty = target
			}
			return r
		}
	}
	return none
}

const plain_prim_union_sentinel = mem.TypeId(0x3fff_fffe)
const prim_empty_union_sentinel_base = u32(0x3fff_fffa) // +0: str, +1: num, +2: bigint, +3: bool

@[inline]
fn (c &Checker) prim_empty_obj_isect_bit(md &TypeData) u8 {
	if md.kind != .intersection || md.scalar1 != 2 {
		return 0
	}
	m_ptr := c.store.type_lists.view_ptr(md.scalar0, 2)
	m0 := if !isnil(m_ptr) {
		unsafe { m_ptr[0] }
	} else {
		c.store.type_list_at(md.scalar0)
	}
	m1 := if !isnil(m_ptr) {
		unsafe { m_ptr[1] }
	} else {
		c.store.type_list_at(md.scalar0 + 1)
	}
	d0 := c.store.types.get_unchecked(u32(m0))
	d1 := c.store.types.get_unchecked(u32(m1))
	prim := if c.is_known_empty_object_type(m1, d1) {
		m0
	} else if c.is_known_empty_object_type(m0, d0) {
		m1
	} else {
		return 0
	}
	if prim == c.store.string_type {
		return 1
	}
	if prim == c.store.number_type {
		return 2
	}
	if prim == c.store.big_int_type {
		return 4
	}
	if prim == c.store.boolean_type {
		return 8
	}
	return 0
}

@[inline]
fn lit_prim_bit_and_idx(sf TypeFlags) (u8, u32) {
	if (sf & tf_string_literal) != 0 {
		return 1, 0
	}
	if (sf & tf_number_literal) != 0 {
		return 2, 1
	}
	if (sf & tf_big_int_literal) != 0 {
		return 4, 2
	}
	if (sf & tf_boolean_literal) != 0 {
		return 8, 3
	}
	return 0, 0
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_union_all_plain_prim_slow(target mem.TypeId, td &TypeData, t_ptr &mem.TypeId) ?Ternary {
	if (td.flags & tf_enum_literal) == 0 && td.type1 != mem.nil_type_id
		&& (TypeFlags(td.type1) & (tf_any_or_unknown | tf_enum | tf_enum_literal | tf_object | tf_union | tf_intersection | tf_instantiable | tf_non_primitive)) == 0 {
		return .false_
	}
	has_l1 := td.scalar1 >= 8 && c.relations[0].shared && !isnil(c.relations[0].l1_slots)
	if has_l1 {
		cached := c.relations[0].get_l1_only(plain_prim_union_sentinel, target)
		if cached == .true_ {
			return .false_
		}
		if cached == .false_ {
			return none
		}
	}
	mut all_plain_prim := true
	if !isnil(t_ptr) {
		for i in 0 .. int(td.scalar1) {
			md := c.store.types.get_unchecked(u32(unsafe { t_ptr[i] }))
			if md.kind !in [.intrinsic, .literal, .unique_es_symbol]
				|| (md.flags & (tf_any_or_unknown | tf_enum | tf_enum_literal)) != 0 {
				all_plain_prim = false
				break
			}
		}
	} else {
		for i in 0 .. td.scalar1 {
			md := c.store.types.get_unchecked(u32(c.store.type_list_at(td.scalar0 + i)))
			if md.kind !in [.intrinsic, .literal, .unique_es_symbol]
				|| (md.flags & (tf_any_or_unknown | tf_enum | tf_enum_literal)) != 0 {
				all_plain_prim = false
				break
			}
		}
	}
	if has_l1 {
		c.relations[0].set_l1_only(plain_prim_union_sentinel, target, if all_plain_prim {
			Ternary.true_
		} else {
			Ternary.false_
		})
	}
	if all_plain_prim {
		return .false_
	}
	return none
}

@[inline]
fn large_union_table_contains(table &mem.TypeId, mask u32, key mem.TypeId) bool {
	if key == mem.nil_type_id || isnil(table) {
		return false
	}
	mut idx := u32(fast_mix64(u64(u32(key)))) & mask
	for {
		cur := unsafe { table[idx] }
		if cur == key {
			return true
		}
		if cur == mem.nil_type_id {
			return false
		}
		idx = (idx + 1) & mask
	}
	return false
}

@[direct_array_access; noinline]
fn (mut c Checker) get_or_build_large_union_lit_entry_slow(target mem.TypeId, td &TypeData, t_ptr &mem.TypeId) &LargeUnionLitEntry {
	mut wa := c.relations[0].ensure_worker_rel_arenas_ptr()
	if isnil(wa.large_unions) {
		wa.large_unions = mem.alloc_noscan_array[LargeUnionLitEntry](large_union_lit_slots)
	}
	slot := int((u64(u32(target)) * u64(0x9e37_79b9_7f4a_7c15)) >> 59)
	mut entry := unsafe { &wa.large_unions[slot] }
	if entry.union_ty == target && !isnil(entry.table) {
		return entry
	}
	n := int(td.scalar1)
	mut cap := 64
	need := n * 2
	for cap < need {
		cap <<= 1
	}
	mut table := entry.table
	if isnil(table) || u32(cap) > entry.table_cap {
		if !isnil(table) {
			mem.free_noscan(table)
		}
		table = mem.alloc_noscan_array[mem.TypeId](cap)
		entry.table = table
		entry.table_cap = u32(cap)
	} else {
		unsafe {
			vmemset(table, 0, cap * int(sizeof(mem.TypeId)))
		}
	}
	mask := u32(cap - 1)
	entry.union_ty = target
	entry.mask = mask
	entry.complex_over = false
	entry.complex_len = 0
	entry.prim_empty_mask = 0
	for i in 0 .. n {
		m := if !isnil(t_ptr) {
			unsafe { t_ptr[i] }
		} else {
			c.store.type_list_at(td.scalar0 + u32(i))
		}
		if m == mem.nil_type_id {
			continue
		}
		mut idx := u32(fast_mix64(u64(u32(m)))) & mask
		for {
			cur := unsafe { table[idx] }
			if cur == m || cur == mem.nil_type_id {
				unsafe {
					table[idx] = m
				}
				break
			}
			idx = (idx + 1) & mask
		}
		md := c.store.types.get_unchecked(u32(m))
		if md.kind !in [.intrinsic, .literal, .unique_es_symbol]
			|| (md.flags & (tf_any_or_unknown | tf_enum | tf_enum_literal)) != 0 {
			pe_bit := c.prim_empty_obj_isect_bit(md)
			if pe_bit != 0 {
				entry.prim_empty_mask |= pe_bit
				continue
			}
			if !entry.complex_over {
				if int(entry.complex_len) < large_union_lit_max_complex {
					entry.complex[int(entry.complex_len)] = m
					entry.complex_len++
				} else {
					entry.complex_over = true
				}
			}
		}
	}
	return entry
}

@[inline]
fn is_plain_prim_lit_union(td &TypeData) bool {
	return (td.flags & tf_enum_literal) == 0 && td.type1 != mem.nil_type_id
		&& (TypeFlags(td.type1) & (tf_any_or_unknown | tf_enum | tf_enum_literal | tf_object | tf_union | tf_intersection | tf_instantiable | tf_non_primitive)) == 0
}

@[inline]
fn plain_lit_union_disjoint(td &TypeData, sf TypeFlags) bool {
	if (sf & tf_literal) == 0 || !is_plain_prim_lit_union(td) {
		return false
	}
	need := if (sf & tf_string_literal) != 0 {
		tf_string_or_literal
	} else if (sf & tf_number_literal) != 0 {
		tf_number_or_literal
	} else if (sf & tf_big_int_literal) != 0 {
		tf_big_int_or_literal
	} else {
		tf_boolean_or_literal
	}
	return (TypeFlags(td.type1) & need) == 0
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_union_target_lit_large_l1_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, t_ptr &mem.TypeId, mut state RelationState) ?Ternary {
	sf := sd.flags
	if plain_lit_union_disjoint(td, sf) {
		return .false_
	}
	is_fresh := (sd.object_flags & of_fresh_literal) != 0
	alt_lit := if is_fresh && sd.type0 != mem.nil_type_id {
		sd.type0
	} else {
		mem.nil_type_id
	}
	eff_cache_src := if alt_lit != mem.nil_type_id { alt_lit } else { source }
	can_share_src := !is_fresh || alt_lit != mem.nil_type_id
	use_cache := state.kind == .assignable && c.relations[0].shared
		&& !isnil(c.relations[0].l1_slots) && state.override_count == 0
	if use_cache {
		cached := if can_share_src {
			c.relations[0].get(eff_cache_src, target)
		} else {
			c.relations[0].get_l1_only(eff_cache_src, target)
		}
		if cached != .unknown {
			return cached
		}
	}
	has_prim_mask := (td.flags & tf_enum_literal) != 0 || td.type1 == mem.nil_type_id
		|| (TypeFlags(td.type1) & (tf_string | tf_number | tf_big_int | tf_boolean)) != 0
	base_prim := if has_prim_mask {
		if (sf & tf_string_literal) != 0 {
			c.store.string_type
		} else if (sf & tf_number_literal) != 0 {
			c.store.number_type
		} else if (sf & tf_big_int_literal) != 0 {
			c.store.big_int_type
		} else if (sf & tf_boolean_literal) != 0 {
			c.store.boolean_type
		} else {
			mem.nil_type_id
		}
	} else {
		mem.nil_type_id
	}
	entry := c.get_or_build_large_union_lit_entry_slow(target, td, t_ptr)
	prim_bit, _ := lit_prim_bit_and_idx(sf)
	if large_union_table_contains(entry.table, entry.mask, source)
		|| (alt_lit != mem.nil_type_id
			&& large_union_table_contains(entry.table, entry.mask, alt_lit))
		|| (base_prim != mem.nil_type_id
			&& large_union_table_contains(entry.table, entry.mask, base_prim))
		|| (prim_bit != 0 && (entry.prim_empty_mask & prim_bit) != 0) {
		if use_cache && !state.skip_weak_and_excess && !c.in_variance_probe
			&& !(c.suppress_errors && !c.is_part_worker) {
			c.relations[0].set_cond(eff_cache_src, target, .true_,
				can_share_src && c.resolving_members.count() == 0
					&& c.resolving_declared_symbols.count() == 0)
		}
		return .true_
	}
	if !entry.complex_over && entry.complex_len == 0 {
		if use_cache {
			c.relations[0].set_l1_only(eff_cache_src, target, .false_)
		}
		return .false_
	}
	if !entry.complex_over {
		track_err := state.error_node != mem.nil_node_id
		saved_code := if track_err { state.error_code } else { u32(0) }
		saved_src := if track_err { state.error_src_ty } else { mem.nil_type_id }
		saved_tgt := if track_err { state.error_tgt_ty } else { mem.nil_type_id }
		saved_atom := if track_err { state.error_prop_atom } else { mem.empty_atom_id }
		saved_args := if _unlikely_(track_err && state.error_args.len > 0) {
			state.take_error_args_slow()
		} else {
			empty_view[string]()
		}
		saved_chain_len := if track_err { state.error_chain.len } else { 0 }
		prev_ssd := state.skip_shared_depth
		state.skip_shared_depth = state.depth
		cutoff0 := state.hit_depth_cutoff
		n_cx := int(entry.complex_len)
		for ci in 0 .. n_cx {
			cm := entry.complex[ci]
			if track_err {
				state.error_code = 0
				state.error_src_ty = mem.nil_type_id
				state.error_tgt_ty = mem.nil_type_id
				state.error_prop_atom = mem.empty_atom_id
				state.truncate_error_chain(saved_chain_len)
				if _unlikely_(state.error_args.len > 0) {
					state.error_args.clear()
				}
			}
			r := c.relate_types(source, cm, mut state)
			if r != .false_ {
				state.skip_shared_depth = prev_ssd
				if track_err {
					state.error_code = saved_code
					state.error_src_ty = saved_src
					state.error_tgt_ty = saved_tgt
					state.error_prop_atom = saved_atom
					state.truncate_error_chain(saved_chain_len)
					if _unlikely_(saved_args.len > 0 || state.error_args.len > 0) {
						state.restore_error_args_slow(saved_args)
					}
				}
				return r
			}
			if state.hit_limit || state.hit_depth_cutoff != cutoff0 {
				break
			}
		}
		state.skip_shared_depth = prev_ssd
		if track_err {
			state.error_code = saved_code
			state.error_src_ty = saved_src
			state.error_tgt_ty = saved_tgt
			state.error_prop_atom = saved_atom
			state.truncate_error_chain(saved_chain_len)
			if _unlikely_(saved_args.len > 0 || state.error_args.len > 0) {
				state.restore_error_args_slow(saved_args)
			}
		}
		if use_cache && !state.hit_limit && (state.error_node == mem.nil_node_id || state.error_code != 0 || state.error_chain.len > 0 || state.depth >= 8) {
			c.relations[0].set_l1_only(eff_cache_src, target, .false_)
		}
		return .false_
	}
	return none
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_union_target_lit_fast(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, t_ptr &mem.TypeId, mut state RelationState) ?Ternary {
	if td.scalar1 >= large_union_lit_min_members && td.scalar1 <= large_union_lit_max_members {
		return c.relate_union_target_lit_large_l1_slow(source, target, sd, td, t_ptr,
			mut state)
	}
	sf := sd.flags
	if plain_lit_union_disjoint(td, sf) {
		return .false_
	}
	is_fresh := (sd.object_flags & of_fresh_literal) != 0
	alt_lit := if is_fresh && sd.type0 != mem.nil_type_id {
		sd.type0
	} else {
		mem.nil_type_id
	}
	base_prim := if (sf & tf_string_literal) != 0 {
		c.store.string_type
	} else if (sf & tf_number_literal) != 0 {
		c.store.number_type
	} else if (sf & tf_big_int_literal) != 0 {
		c.store.big_int_type
	} else if (sf & tf_boolean_literal) != 0 {
		c.store.boolean_type
	} else {
		mem.nil_type_id
	}
	prim_bit, prim_idx := lit_prim_bit_and_idx(sf)
	check_isect := prim_bit != 0
		&& (td.type1 == mem.nil_type_id || (TypeFlags(td.type1) & tf_intersection) != 0)
	can_l1 := check_isect && td.scalar1 >= 8 && state.kind == .assignable
		&& c.relations[0].shared && !isnil(c.relations[0].l1_slots) && state.override_count == 0
	pe_sentinel := if can_l1 {
		mem.TypeId(prim_empty_union_sentinel_base + prim_idx)
	} else {
		mem.nil_type_id
	}
	if can_l1 && c.relations[0].get_l1_only(pe_sentinel, target) == .true_ {
		return .true_
	}
	mut all_plain_or_pe := check_isect
	if !isnil(t_ptr) {
		n := int(td.scalar1)
		for i in 0 .. n {
			m := unsafe { t_ptr[i] }
			if m == source || m == alt_lit || m == base_prim {
				return .true_
			}
			if check_isect {
				md := c.store.types.get_unchecked(u32(m))
				if (md.flags & tf_intersection) != 0 {
					pe_bit := c.prim_empty_obj_isect_bit(md)
					if pe_bit == prim_bit {
						if can_l1 {
							c.relations[0].set_l1_only(pe_sentinel, target, .true_)
						}
						return .true_
					}
					if pe_bit == 0 {
						all_plain_or_pe = false
					}
				} else if all_plain_or_pe
					&& (md.kind !in [.intrinsic, .literal, .unique_es_symbol]
						|| (md.flags & (tf_any_or_unknown | tf_enum | tf_enum_literal)) != 0) {
					all_plain_or_pe = false
				}
			}
		}
	} else {
		for i in 0 .. td.scalar1 {
			m := c.store.type_list_at(td.scalar0 + i)
			if m == source || (alt_lit != mem.nil_type_id && m == alt_lit)
				|| (base_prim != mem.nil_type_id && m == base_prim) {
				return .true_
			}
			if check_isect {
				md := c.store.types.get_unchecked(u32(m))
				if (md.flags & tf_intersection) != 0 {
					pe_bit := c.prim_empty_obj_isect_bit(md)
					if pe_bit == prim_bit {
						if can_l1 {
							c.relations[0].set_l1_only(pe_sentinel, target, .true_)
						}
						return .true_
					}
					if pe_bit == 0 {
						all_plain_or_pe = false
					}
				} else if all_plain_or_pe
					&& (md.kind !in [.intrinsic, .literal, .unique_es_symbol]
						|| (md.flags & (tf_any_or_unknown | tf_enum | tf_enum_literal)) != 0) {
					all_plain_or_pe = false
				}
			}
		}
	}
	if (sf & tf_literal) != 0
		&& (is_plain_prim_lit_union(td) || (all_plain_or_pe && (td.flags & tf_enum_literal) == 0)) {
		return .false_
	}
	return c.relate_union_all_plain_prim_slow(target, td, t_ptr)
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_union_target_disc_match_slow(source mem.TypeId, sd &TypeData, td &TypeData, t_ptr &mem.TypeId, mut state RelationState, mut skip_mask &u64) ?Ternary {
	cutoff0 := state.hit_depth_cutoff
	// 1. Matching TypeReference target (e.g. Node<T> / Box<T> in union of TypeReferences)
	if sd.kind == .type_reference && sd.type0 != mem.nil_type_id {
		for i in 0 .. td.scalar1 {
			if i < 64 && (unsafe { *skip_mask } & (u64(1) << u32(i))) != 0 {
				continue
			}
			m := if !isnil(t_ptr) {
				unsafe { t_ptr[i] }
			} else {
				c.store.type_list_at(td.scalar0 + i)
			}
			md := c.store.types.get_unchecked(u32(m))
			if md.kind == .type_reference && md.type0 == sd.type0 {
				r := c.relate_types(source, m, mut state)
				if r != .false_ {
					return r
				}
				if state.hit_limit || state.hit_depth_cutoff != cutoff0 {
					return .false_
				}
				if i < 64 {
					unsafe {
						*skip_mask |= u64(1) << u32(i)
					}
				}
			}
		}
	}
	// 2. Cached discriminant property fast-match (e.g. AST Node.kind / Effect _tag)
	if td.scalar1 >= 8 {
		sm_id := c.store.get_members_id(source)
		if sm_id != 0 {
			sm := c.store.members.get_unchecked(sm_id)
			mut disc_atom := mem.empty_atom_id
			mut disc_ty := mem.nil_type_id
			mut disc_reg := mem.nil_type_id
			p_lim := if sm.props_len < 12 { sm.props_len } else { u32(12) }
			for pi in 0 .. p_lim {
				sp := c.store.prop_at(sm.props_start + pi)
				pf := c.store.flags(sp.prop_type)
				if (pf & (tf_string_literal | tf_number_literal | tf_enum_literal | tf_boolean_literal | tf_unique_es_symbol)) != 0 {
					disc_atom = sp.name_atom
					disc_ty = sp.prop_type
					disc_reg = if (pf & tf_literal) != 0 {
						c.store.get_regular_type_of_literal_type(sp.prop_type)
					} else {
						sp.prop_type
					}
					if (pf & tf_boolean_literal) == 0 {
						break
					}
				}
			}
			if disc_atom != mem.empty_atom_id {
				for i in 0 .. td.scalar1 {
					if i < 64 && (unsafe { *skip_mask } & (u64(1) << u32(i))) != 0 {
						continue
					}
					m := if !isnil(t_ptr) {
						unsafe { t_ptr[i] }
					} else {
						c.store.type_list_at(td.scalar0 + i)
					}
					mm_id := c.store.get_members_id(m)
					if mm_id == 0 {
						continue
					}
					mm := c.store.members.get_unchecked(mm_id)
					if mp := c.store.find_property_in_members(mm, disc_atom) {
						m_match := mp.prop_type == disc_ty || mp.prop_type == disc_reg
							|| ((c.store.flags(mp.prop_type) & tf_literal) != 0
								&& c.store.get_regular_type_of_literal_type(mp.prop_type) == disc_reg)
						if m_match {
							r := c.relate_types(source, m, mut state)
							if r != .false_ {
								return r
							}
							if state.hit_limit || state.hit_depth_cutoff != cutoff0 {
								return .false_
							}
							if i < 64 {
								unsafe {
									*skip_mask |= u64(1) << u32(i)
								}
							}
						}
					}
				}
			}
		}
	}
	return none
}

@[noinline]
fn (mut s RelationState) take_error_args_slow() []string {
	cloned := s.error_args.clone()
	s.error_args.clear()
	return cloned
}

@[noinline]
fn (mut s RelationState) restore_error_args_slow(args []string) {
	if args.len > 0 {
		s.error_args = args
	} else if s.error_args.len > 0 {
		s.error_args.clear()
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_union_scan_cache_slow(source mem.TypeId, rel_idx int, src_has_complex bool, can_skip_false bool, td &TypeData, t_ptr &mem.TypeId) (bool, u64, int) {
	is_shared_cache := c.relations[rel_idx].shared
	mut skip_mask := u64(0)
	mut non_skipped := 0
	for i in 0 .. td.scalar1 {
		m := if !isnil(t_ptr) {
			unsafe { t_ptr[i] }
		} else {
			c.store.type_list_at(td.scalar0 + i)
		}
		if m == source {
			return true, skip_mask, non_skipped
		}
		mf := c.store.flags(m)
		if (mf & tf_cacheable_rel) != 0
			&& (src_has_complex || (mf & (tf_object | tf_union | tf_intersection | tf_conditional)) != 0) {
			cached_m := if is_shared_cache {
				c.relations[rel_idx].get_l1_only(source, m)
			} else {
				c.relations[rel_idx].get(source, m)
			}
			if cached_m == .true_ {
				return true, skip_mask, non_skipped
			}
			if cached_m == .false_ && can_skip_false && i < 64 {
				skip_mask |= u64(1) << u32(i)
				continue
			}
		}
		non_skipped++
	}
	return false, skip_mask, non_skipped
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_union_target_complex_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	sf := sd.flags
	t_ptr := c.store.type_lists.view_ptr(td.scalar0, td.scalar1)
	if (sf & tf_literal) != 0 && (sf & tf_enum_literal) == 0 && state.kind != .comparable
		&& state.kind != .identical {
		if r_lit := c.relate_union_target_lit_fast(source, target, sd, td, t_ptr,
			mut state) {
			return r_lit
		}
	}
	rel_idx := int(state.kind)
	can_skip_false := state.error_node == mem.nil_node_id || state.error_code != 0
		|| state.error_chain.len > 0 || state.depth >= 8
	is_fresh_lit := (sd.object_flags & of_fresh_literal) != 0
	src_cacheable := (sf & tf_cacheable_rel) != 0 && !is_fresh_lit
		&& !state.has_override_for(source)
	src_has_complex := (sf & (tf_object | tf_union | tf_intersection | tf_conditional)) != 0
	mut skip_mask := u64(0)
	if src_cacheable {
		hit_true, scanned_skip, non_skipped := c.relate_union_scan_cache_slow(source,
			rel_idx, src_has_complex, can_skip_false, td, t_ptr)
		if hit_true {
			return .true_
		}
		if non_skipped == 0 {
			return .false_
		}
		skip_mask = scanned_skip
	}
	track_err := state.error_node != mem.nil_node_id
	saved_code := if track_err { state.error_code } else { u32(0) }
	saved_src := if track_err { state.error_src_ty } else { mem.nil_type_id }
	saved_tgt := if track_err { state.error_tgt_ty } else { mem.nil_type_id }
	saved_atom := if track_err { state.error_prop_atom } else { mem.empty_atom_id }
	saved_args := if _unlikely_(track_err && state.error_args.len > 0) {
		state.take_error_args_slow()
	} else {
		empty_view[string]()
	}
	saved_chain_len := if track_err { state.error_chain.len } else { 0 }
	if (sf & tf_object) != 0 && td.scalar1 >= 6 {
		if track_err {
			state.error_code = 0
			state.error_src_ty = mem.nil_type_id
			state.error_tgt_ty = mem.nil_type_id
			state.error_prop_atom = mem.empty_atom_id
			state.truncate_error_chain(saved_chain_len)
			if _unlikely_(state.error_args.len > 0) {
				state.error_args.clear()
			}
		}
		if r_dm := c.relate_union_target_disc_match_slow(source, sd, td, t_ptr, mut state,
			mut &skip_mask) {
			if track_err {
				state.error_code = saved_code
				state.error_src_ty = saved_src
				state.error_tgt_ty = saved_tgt
				state.error_prop_atom = saved_atom
				state.truncate_error_chain(saved_chain_len)
				if _unlikely_(saved_args.len > 0 || state.error_args.len > 0) {
					state.restore_error_args_slow(saved_args)
				}
			}
			return r_dm
		}
	}
	prev_ssd := state.skip_shared_depth
	if td.scalar1 > 4 {
		state.skip_shared_depth = state.depth
	}
	cutoff0 := state.hit_depth_cutoff
	for i in 0 .. td.scalar1 {
		if i < 64 && (skip_mask & (u64(1) << u32(i))) != 0 {
			continue
		}
		m := if !isnil(t_ptr) {
			unsafe { t_ptr[i] }
		} else {
			c.store.type_list_at(td.scalar0 + i)
		}
		if track_err {
			state.error_code = 0
			state.error_src_ty = mem.nil_type_id
			state.error_tgt_ty = mem.nil_type_id
			state.error_prop_atom = mem.empty_atom_id
			state.truncate_error_chain(saved_chain_len)
			if _unlikely_(state.error_args.len > 0) {
				state.error_args.clear()
			}
		}
		r := c.relate_types(source, m, mut state)
		if r != .false_ {
			state.skip_shared_depth = prev_ssd
			if track_err {
				state.error_code = saved_code
				state.error_src_ty = saved_src
				state.error_tgt_ty = saved_tgt
				state.error_prop_atom = saved_atom
				state.truncate_error_chain(saved_chain_len)
				if _unlikely_(saved_args.len > 0 || state.error_args.len > 0) {
					state.restore_error_args_slow(saved_args)
				}
			}
			return r
		}
		if state.hit_limit || state.hit_depth_cutoff != cutoff0 {
			break
		}
	}
	state.skip_shared_depth = prev_ssd
	if track_err {
		state.error_code = saved_code
		state.error_src_ty = saved_src
		state.error_tgt_ty = saved_tgt
		state.error_prop_atom = saved_atom
		state.truncate_error_chain(saved_chain_len)
		if _unlikely_(saved_args.len > 0 || state.error_args.len > 0) {
			state.restore_error_args_slow(saved_args)
		}
	}
	if state.hit_limit || state.hit_depth_cutoff != cutoff0 {
		return .false_
	}
	if (sf & tf_object) != 0 && (sd.object_flags & of_single_signature_type) == 0
		&& state.depth < 8 && state.union_split_depth < 2
		&& td.scalar1 >= 2 && td.scalar1 <= 128
		&& ((sd.object_flags & (of_anonymous | of_object_literal)) != 0
			|| sd.kind in [.object, .interface, .type_reference]) {
		if r_split := c.relate_target_union_split_slow(source, target, sd, td, mut state,
			saved_code, saved_src, saved_tgt, saved_atom, saved_args) {
			return r_split
		}
	}
	if state.expand_depth < 16 && (sd.kind == .type_parameter || sd.kind == .indexed_access) {
		bc := c.get_base_constraint_of_type(source)
		if bc != mem.nil_type_id && bc != source {
			if bc == target {
				return .true_
			}
			state.expand_depth++
			r := c.relate_types(bc, target, mut state)
			state.expand_depth--
			return r
		}
	}
	if (sf & tf_intersection) != 0 {
		mut all_plain_obj := (sf & tf_instantiable) == 0
		if all_plain_obj {
			for i in 0 .. sd.scalar1 {
				m := c.store.type_list_at(sd.scalar0 + i)
				md := c.store.types.get_unchecked(u32(m))
				if md.kind != .object || (md.flags & tf_instantiable) != 0
					|| (md.object_flags & (of_class_or_interface | of_mapped | of_reverse_mapped)) != 0 {
					all_plain_obj = false
					break
				}
			}
		}
		if !all_plain_obj {
			for i in 0 .. sd.scalar1 {
				m := c.store.type_list_at(sd.scalar0 + i)
				r := c.relate_types(m, target, mut state)
				if r != .false_ {
					return r
				}
			}
		}
		if state.expand_depth < 16 {
			bc := c.get_base_constraint_of_type(source)
			if bc != mem.nil_type_id && bc != source {
				state.expand_depth++
				r := c.relate_types(bc, target, mut state)
				state.expand_depth--
				return r
			}
		}
	}
	return .false_
}

@[noinline]
fn (mut c Checker) relate_tuple_to_array_slow(target mem.TypeId, sd &TypeData, mut state RelationState) ?Ternary {
	if (sd.object_flags & of_is_readonly) != 0 && !c.is_readonly_array_type(target) {
		if state.kind != .comparable {
			return .false_
		}
		return none
	}
	t_elem := c.get_element_type_of_array_type(target)
	for i in 0 .. sd.scalar1 {
		se := c.store.tuple_elem_at(sd.scalar0 + i)
		se_ty := if se.flags == elem_variadic {
			c.get_iterated_type(se.element_type)
		} else {
			se.element_type
		}
		if c.relate_types(se_ty, t_elem, mut state) == .false_ {
			if state.kind != .comparable {
				return .false_
			}
			return none
		}
	}
	return .true_
}

@[noinline]
fn (mut c Checker) relate_types_worker(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	sf := sd.flags
	tf := td.flags

	// 1. Resolve simplifiable types (indexed access, conditional) if concrete
	if _unlikely_(((sf | tf) & (tf_indexed_access | tf_conditional)) != 0) {
		if r_s := c.relate_simplifiable_types_slow(source, target, sd, td, mut state) {
			return r_s
		}
	}
	if state.expand_depth < 16 && (sd.kind in [.type_reference, .interface] || td.kind in [
		.type_reference,
		.interface,
	]) {
		if r_a := c.relate_alias_expansion_slow(source, target, sd, td, mut state) {
			return r_a
		}
	}

	// 2. Union source: every member of source must be related to target (or ANY member for .comparable)
	if (sf & tf_union) != 0 {
		is_comp := state.kind == .comparable
		mut all_ok := Ternary.true_
		s_ptr := c.store.type_lists.view_ptr(sd.scalar0, sd.scalar1)
		for i in 0 .. sd.scalar1 {
			m := if !isnil(s_ptr) {
				unsafe { s_ptr[i] }
			} else {
				c.store.type_list_at(sd.scalar0 + i)
			}
			r := c.relate_types(m, target, mut state)
			if is_comp {
				if r != .false_ {
					return r
				}
			} else {
				if r == .false_ {
					return .false_
				}
				if r == .maybe {
					all_ok = .maybe
				}
			}
		}
		return if is_comp { Ternary.false_ } else { all_ok }
	}

	// 3. Union target: source must be related to at least one member of target
	if (tf & tf_union) != 0 {
		t_ptr := c.store.type_lists.view_ptr(td.scalar0, td.scalar1)
		if td.scalar1 <= 4 && state.error_node == mem.nil_node_id
			&& (sf & (tf_object | tf_type_parameter | tf_indexed_access | tf_intersection | tf_conditional)) == 0 {
			for i in 0 .. td.scalar1 {
				m := if !isnil(t_ptr) {
					unsafe { t_ptr[i] }
				} else {
					c.store.type_list_at(td.scalar0 + i)
				}
				if m == source {
					return .true_
				}
			}
			for i in 0 .. td.scalar1 {
				m := if !isnil(t_ptr) {
					unsafe { t_ptr[i] }
				} else {
					c.store.type_list_at(td.scalar0 + i)
				}
				r := c.relate_types(source, m, mut state)
				if r != .false_ {
					return r
				}
			}
			return .false_
		}
		return c.relate_union_target_complex_slow(source, target, sd, td, mut state)
	}

	// 4. Intersection target: source must be related to EVERY member of target
	if (tf & tf_intersection) != 0 {
		return c.relate_intersection_target_slow(source, target, sd, td, mut state)
	}

	// 5. Intersection source: at least one member OR combined structured object relates to target
	if (sf & tf_intersection) != 0 {
		return c.relate_intersection_source_slow(source, target, sd, td, mut state)
	}

	// 6. Simple primitive / literal / enum / symbol / non-primitive checks
	if (sf & (tf_primitive | tf_non_primitive)) != 0
		|| sd.kind in [.template_literal, .string_mapping]
		|| td.kind in [.template_literal, .string_mapping] || (tf & tf_non_primitive) != 0
		|| ((tf & tf_object) != 0 && c.is_empty_object_type(target)) {
		if rp := c.relate_primitive_to_structured_slow(source, target, sd, td, mut state) {
			return rp
		}
	}

	// Type parameter / Substitution / Index (`keyof`) / Mapped / IndexedAccess relations
	if (sf & (tf_instantiable | tf_unknown)) != 0 || (tf & tf_instantiable) != 0
		|| sd.kind == .mapped || (td.kind == .mapped && state.kind != .identical) {
		if ri := c.relate_instantiable_types_slow(source, target, sd, td, mut state) {
			return ri
		}
	}

	// Structured object / interface / class / tuple / array / function types
	if (sf & tf_object) != 0 && (tf & tf_object) != 0 {
		// Same generic TypeReference fast path (with variance check)
		if sd.kind == .type_reference && td.kind == .type_reference && sd.type0 == td.type0
			&& sd.scalar1 == td.scalar1 && state.kind != .identical
			&& !c.is_array_type(sd.type0) {
			vr := c.relate_same_target_type_args(sd.type0, sd.scalar0, td.scalar0, sd.scalar1,
				mut state)
			if vr == .true_ {
				return .true_
			}
			if vr == .false_ && state.kind != .comparable {
				mut has_void_targ := false
				for ti in 0 .. td.scalar1 {
					if c.type_contains_void(c.store.type_list_at(td.scalar0 + ti)) {
						has_void_targ = true
						break
					}
				}
				if !has_void_targ {
					return .false_
				}
			}
		}

		// Derived interface/class assigned to generic base interface via base-type variance
		if state.kind != .identical && td.kind == .type_reference && td.scalar1 > 0
			&& !c.is_array_type(td.type0)
			&& (sd.kind == .type_reference || sd.kind == .interface)
			&& sd.type0 != td.type0
			&& (c.store.types.get_unchecked(u32(td.type0)).object_flags & of_alias_target) == 0 {
			if r_b := c.relate_derived_base_type_slow(source, target, mut state) {
				return r_b
			}
		}

		// Tuple-to-tuple relation
		if sd.kind == .tuple && td.kind == .tuple {
			return c.relate_tuple_types(source, target, sd, td, mut state)
		}

		// Tuple-to-Array / ReadonlyArray relation
		if sd.kind == .tuple && c.is_array_type(target) {
			if r_ta := c.relate_tuple_to_array_slow(target, sd, mut state) {
				return r_ta
			}
		}

		// Array-to-Array / Array-to-ReadonlyArray covariance
		if sd.kind == .type_reference && td.kind == .type_reference
			&& c.is_array_type(source) && c.is_array_type(target) {
			if c.is_readonly_array_type(source) && !c.is_readonly_array_type(target)
				&& state.kind != .comparable {
				return .false_
			}
			s_elem := c.get_element_type_of_array_type(source)
			t_elem := c.get_element_type_of_array_type(target)
			return c.relate_types(s_elem, t_elem, mut state)
		}

		r := c.relate_structured_types(source, target, sd, td, mut state)
		if r != .false_ || state.kind != .comparable {
			return r
		}
	}

	if state.kind == .comparable && c.check_reverse_comparable_slow(source, target, state.depth) {
		return .true_
	}

	return .false_
}

fn (mut c Checker) ensure_variance_markers() {
	if c.var_marker_super != mem.nil_type_id {
		return
	}
	v_atom := c.intern_atom('__v_var')
	w_atom := c.intern_atom('__w_var')
	sub_lit := c.store.get_string_literal_type('__sub__', false)
	c.var_marker_super = c.create_anonymous_object_type([
		make_simple_prop(v_atom, nil_global_symbol_id, c.store.string_type, prop_flag_readonly,
			mem.nil_file_id, mem.nil_node_id),
	], empty_view[mem.SignatureId](), empty_view[mem.SignatureId](), empty_view[IndexInfo](),
		of_anonymous)
	c.var_marker_sub = c.create_anonymous_object_type([
		make_simple_prop(v_atom, nil_global_symbol_id, sub_lit, prop_flag_readonly,
			mem.nil_file_id, mem.nil_node_id),
	], empty_view[mem.SignatureId](), empty_view[mem.SignatureId](), empty_view[IndexInfo](),
		of_anonymous)
	c.var_marker_other = c.create_anonymous_object_type([
		make_simple_prop(w_atom, nil_global_symbol_id, c.store.number_type, prop_flag_readonly,
			mem.nil_file_id, mem.nil_node_id),
	], empty_view[mem.SignatureId](), empty_view[mem.SignatureId](), empty_view[IndexInfo](),
		of_anonymous)
}

@[noinline]
fn (mut c Checker) find_base_type_matching(cur_ty mem.TypeId, orig_source mem.TypeId, target_decl mem.TypeId, depth int) ?mem.TypeId {
	if depth >= 6 || cur_ty == mem.nil_type_id || target_decl == mem.nil_type_id {
		return none
	}
	cd := c.store.types.get_unchecked(u32(cur_ty))
	cur_decl := if cd.kind == .type_reference {
		cd.type0
	} else if cd.kind == .interface {
		cur_ty
	} else {
		return none
	}
	miss_key := (u64(u32(cur_decl)) << 32) | u64(u32(target_decl))
	if c.base_rel_miss_cache.contains(miss_key) {
		return none
	}
	decl_d := c.store.types.get_unchecked(u32(cur_decl))
	if decl_d.kind != .interface || decl_d.symbol == nil_global_symbol_id {
		return none
	}
	sym := c.env.get_symbol_compact(decl_d.symbol)
	if sym.decl_len == 0 {
		c.base_rel_miss_cache.set(miss_key, 1)
		return none
	}
	mut mapper := nil_mapper_id
	cur_this := c.get_this_type_if_present(cur_decl) or { mem.nil_type_id }
	if cd.kind == .type_reference && cd.scalar1 > 0 {
		tp_list := c.get_type_parameters_of_type(cur_decl)
		if tp_list.len > 0 {
			raw_args := c.store.type_list_slice(cd.scalar0, cd.scalar1)
			eff_args := c.pad_type_arguments_with_defaults(tp_list, if raw_args.len > tp_list.len {
				raw_args[..tp_list.len]
			} else {
				raw_args
			})
			if cur_this == mem.nil_type_id {
				mapper = c.store.create_type_mapper(tp_list, eff_args)
			} else if tp_list.len <= 7 {
				mut tps_buf := [8]mem.TypeId{}
				mut args_buf := [8]mem.TypeId{}
				for idx in 0 .. tp_list.len {
					tps_buf[idx] = tp_list[idx]
					args_buf[idx] = if idx < eff_args.len { eff_args[idx] } else { mem.nil_type_id }
				}
				tps_buf[tp_list.len] = cur_this
				args_buf[tp_list.len] = orig_source
				n_map := tp_list.len + 1
				mapper = c.store.create_type_mapper(tps_buf[..n_map], args_buf[..n_map])
			} else {
				mut map_tps := []mem.TypeId{cap: tp_list.len + 1}
				mut map_args := []mem.TypeId{cap: tp_list.len + 1}
				map_tps << tp_list
				map_args << eff_args
				map_tps << cur_this
				map_args << orig_source
				mapper = c.store.create_type_mapper(map_tps, map_args)
				unsafe {
					map_tps.free()
					map_args.free()
				}
			}
			if eff_args.data != raw_args.data {
				unsafe {
					eff_args.free()
				}
			}
		} else if cur_this != mem.nil_type_id {
			mapper = c.store.create_simple_type_mapper(cur_this, orig_source)
		}
	} else if cur_this != mem.nil_type_id {
		mapper = c.store.create_simple_type_mapper(cur_this, orig_source)
	}
	mut s_bases := [8]mem.TypeId{}
	mut s_bn := 0
	mut h_bases := empty_view[mem.TypeId]()
	decl_count := c.env.symbol_decl_count(decl_d.symbol)
	for di in 0 .. decl_count {
		d := c.env.symbol_decl_at(decl_d.symbol, di) or { continue }
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok != .extends_keyword {
				continue
			}
			for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
				mut bty := c.get_type_from_heritage_clause_element(ht)
				if mapper != nil_mapper_id && bty != mem.nil_type_id {
					bty = c.instantiate_type(bty, mapper)
				}
				if bty != mem.nil_type_id && bty != cur_ty {
					if s_bn < 8 && h_bases.len == 0 {
						s_bases[s_bn] = bty
						s_bn++
					} else {
						if h_bases.len == 0 {
							h_bases = []mem.TypeId{cap: 16}
							for bi in 0 .. s_bn {
								h_bases << s_bases[bi]
							}
						}
						h_bases << bty
					}
				}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	bases := if h_bases.len > 0 {
		h_bases
	} else {
		ptr_view(unsafe { &s_bases[0] }, s_bn)
	}
	mut matched := mem.nil_type_id
	for bty in bases {
		bd := c.store.types.get_unchecked(u32(bty))
		if bd.kind == .type_reference && (bd.type0 == target_decl
			|| c.same_target_symbol(bd.type0, target_decl)) {
			matched = bty
			break
		}
	}
	if matched == mem.nil_type_id {
		for bty in bases {
			if found := c.find_base_type_matching(bty, orig_source, target_decl, depth + 1) {
				matched = found
				break
			}
		}
	}
	if h_bases.len > 0 {
		unsafe {
			h_bases.free()
		}
	}
	if matched != mem.nil_type_id {
		return matched
	}
	c.base_rel_miss_cache.set(miss_key, 1)
	return none
}

@[noinline]
fn (mut c Checker) unwrap_empty_single_base_interface(ty mem.TypeId) ?mem.TypeId {
	d := c.store.types.get_unchecked(u32(ty))
	if d.kind != .type_reference || d.type0 == mem.nil_type_id {
		return none
	}
	if c.no_empty_single_base.contains(u64(d.type0)) {
		return none
	}
	bd := c.store.types.get_unchecked(u32(d.type0))
	if bd.kind != .interface || bd.symbol == nil_global_symbol_id {
		c.no_empty_single_base.set(u64(d.type0), 1)
		return none
	}
	if c.env.symbol_decl_count(bd.symbol) != 1 {
		c.no_empty_single_base.set(u64(d.type0), 1)
		return none
	}
	decl := c.env.symbol_decl_first(bd.symbol) or {
		c.no_empty_single_base.set(u64(d.type0), 1)
		return none
	}
	prev_sf, prev_bf, prev_idx := c.enter_file(decl.file_id)
	if c.sf.kind(decl.node) != .interface_declaration
		|| c.sf.tree.list_len(c.sf.tree.members_of(decl.node)) != 0 {
		c.restore_file(prev_sf, prev_bf, prev_idx)
		c.no_empty_single_base.set(u64(d.type0), 1)
		return none
	}
	mut single_base := mem.nil_type_id
	mut base_count := 0
	for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(decl.node, &ast.slot_heritage_clauses)) {
		tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
		if tok != .extends_keyword {
			continue
		}
		for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
			base_count++
			if base_count == 1 {
				single_base = c.get_type_from_heritage_clause_element(ht)
			}
		}
	}
	c.restore_file(prev_sf, prev_bf, prev_idx)
	if base_count != 1 || single_base == mem.nil_type_id {
		c.no_empty_single_base.set(u64(d.type0), 1)
		return none
	}
	tp_list := c.get_type_parameters_of_type(d.type0)
	raw_args := c.store.type_list_slice(d.scalar0, d.scalar1)
	cur_this := c.get_this_type_if_present(d.type0)
	has_this := cur_this != none
	extra_this := if has_this { 1 } else { 0 }
	total_map := tp_list.len + extra_this
	if total_map == 0 {
		return single_base
	}
	if total_map <= 8 {
		mut tps_buf := [8]mem.TypeId{}
		mut args_buf := [8]mem.TypeId{}
		if tp_list.len > 0 {
			base_raw := if raw_args.len > tp_list.len {
				raw_args[..tp_list.len]
			} else {
				raw_args
			}
			eff_args := c.pad_type_arguments_with_defaults(tp_list, base_raw)
			for i in 0 .. tp_list.len {
				tps_buf[i] = tp_list[i]
				args_buf[i] = eff_args[i]
			}
			if eff_args.data != base_raw.data {
				unsafe {
					eff_args.free()
				}
			}
		}
		if ct := cur_this {
			tps_buf[tp_list.len] = ct
			args_buf[tp_list.len] = ty
		}
		mapper := c.store.create_type_mapper(ptr_view(unsafe { &tps_buf[0] }, total_map),
			ptr_view(unsafe { &args_buf[0] }, total_map))
		return c.instantiate_type(single_base, mapper)
	}
	mut map_tps := []mem.TypeId{cap: total_map}
	mut map_args := []mem.TypeId{cap: total_map}
	if tp_list.len > 0 {
		base_raw := if raw_args.len > tp_list.len {
			raw_args[..tp_list.len]
		} else {
			raw_args
		}
		eff_args := c.pad_type_arguments_with_defaults(tp_list, base_raw)
		for tp in tp_list {
			map_tps << tp
		}
		for ea in eff_args {
			map_args << ea
		}
		if eff_args.data != base_raw.data {
			unsafe {
				eff_args.free()
			}
		}
	}
	if ct := cur_this {
		map_tps << ct
		map_args << ty
	}
	mapper := c.store.create_type_mapper(map_tps, map_args)
	unsafe {
		map_tps.free()
		map_args.free()
	}
	return c.instantiate_type(single_base, mapper)
}

@[noinline]
fn (mut c Checker) get_type_variances(target_type mem.TypeId, arg_len u32) u64 {
	if arg_len == 0 || arg_len > 15 {
		return 0
	}
	if cached := c.type_variances.get(u64(target_type)) {
		if (cached & u64(0x4000000000000000)) != 0 {
			return 0
		}
		return cached
	}
	vc := if c.relations[0].shared {
		c.relations[0].var_coord
	} else {
		unsafe { &SharedVarianceCoord(nil) }
	}
	if !isnil(vc) {
		if arg_len <= 7 {
			if sc := vc.get_cached(target_type) {
				c.type_variances.set(u64(target_type), sc)
				return sc
			}
		} else {
			if sc := vc.get_cached_wide(target_type) {
				c.type_variances.set(u64(target_type), sc)
				return sc
			}
		}
	}
	td := c.store.types.get_unchecked(u32(target_type))
	is_alias := (td.object_flags & of_alias_target) != 0
	if (td.flags & tf_object) == 0 || (is_alias && td.kind != .interface) {
		return 0
	}
	if td.symbol == nil_global_symbol_id {
		return 0
	}
	decl_count := c.env.symbol_decl_count(td.symbol)
	if decl_count == 0 {
		return 0
	}
	n := int(arg_len)
	mut explicit := u64(0x8000000000000000)
	mut all_explicit := true
	mut found_tp_decl := false
	for di in 0 .. decl_count {
		d0 := c.env.symbol_decl_at(td.symbol, di) or { continue }
		sf := c.env.source_file(d0.file_id)
		if isnil(sf) {
			continue
		}
		tp_list := sf.tree.type_parameters_of(d0.node)
		if sf.tree.list_len(tp_list) != n {
			continue
		}
		found_tp_decl = true
		for i in 0 .. n {
			tp_node := sf.tree.list_at(tp_list, i)
			mods := sf.tree.modifier_flags_of(tp_node)
			has_in := (mods & ast.mf_in) != 0
			has_out := (mods & ast.mf_out) != 0
			if has_in && has_out {
				explicit |= u64(3) << u32(i * 4)
			} else if has_out {
				explicit |= u64(1) << u32(i * 4)
			} else if has_in {
				explicit |= u64(2) << u32(i * 4)
			} else {
				all_explicit = false
			}
		}
		break
	}
	if !found_tp_decl {
		return 0
	}
	if all_explicit {
		c.type_variances.set(u64(target_type), explicit)
		return explicit
	}
	if c.resolving_members.count() > 0 {
		return 0
	}
	type_params := c.get_type_parameters_of_type(target_type)
	if type_params.len != n {
		c.type_variances.set(u64(target_type), u64(0x8000000000000000))
		return 0
	}
	mut claimed_var := false
	if !c.in_variance_probe && !isnil(vc) && c.sig_rel_depth == 0 {
		mut mvc := unsafe { vc }
		claimed_var = mvc.try_begin(target_type, c.worker_id, c.cancel)
		if !claimed_var {
			sc_opt := if n <= 7 {
				vc.get_cached(target_type)
			} else {
				vc.get_cached_wide(target_type)
			}
			if sc := sc_opt {
				c.type_variances.set(u64(target_type), sc)
				return sc
			}
		}
	}
	c.type_variances.set(u64(target_type), u64(0x4000000000000000))
	c.ensure_variance_markers()
	mut packed := explicit
	mut args_sub := [16]mem.TypeId{}
	mut args_super := [16]mem.TypeId{}
	mut args_other := [16]mem.TypeId{}
	for j in 0 .. n {
		args_sub[j] = type_params[j]
		args_super[j] = type_params[j]
		args_other[j] = type_params[j]
	}
	prev_probe := c.in_variance_probe
	prev_unm := c.variance_unmeasurable
	prev_sig_depth := c.sig_rel_depth
	prev_sig_cycle := c.sig_cycle_hit
	cseq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	c.sig_cycle_hit = false
	mut alias_super_tp := mem.nil_type_id
	mut alias_sub_tp := mem.nil_type_id
	mut alias_other_tp := mem.nil_type_id
	if is_alias {
		alias_super_tp = c.store.alloc_raw_type(TypeData{
			flags:  tf_type_parameter
			kind:   .type_parameter
			symbol: nil_global_symbol_id
		})
		alias_sub_tp = c.store.alloc_raw_type(TypeData{
			flags:  tf_type_parameter
			kind:   .type_parameter
			symbol: nil_global_symbol_id
			type0:  alias_super_tp
		})
		alias_other_tp = c.store.alloc_raw_type(TypeData{
			flags:  tf_type_parameter
			kind:   .type_parameter
			symbol: nil_global_symbol_id
		})
	}
	mut alias_skip := false
	for i in 0 .. n {
		if ((packed >> u32(i * 4)) & u64(0xf)) != 0 {
			continue
		}
		mut m_sub := c.var_marker_sub
		mut m_super := c.var_marker_super
		mut m_other := c.var_marker_other
		if is_alias {
			m_sub = alias_sub_tp
			m_super = alias_super_tp
			m_other = alias_other_tp
		} else {
			con := c.get_constraint_of_type_parameter(type_params[i])
			if con != mem.nil_type_id && (c.store.flags(con) & (tf_any | tf_unknown)) == 0 {
				if (c.store.flags(con) & (tf_object | tf_non_primitive | tf_intersection)) == 0 {
					packed |= u64(6) << u32(i * 4)
					continue
				}
				mut b_sub := [con, c.var_marker_sub]!
				mut b_super := [con, c.var_marker_super]!
				mut b_other := [con, c.var_marker_other]!
				m_sub = c.get_intersection_type(ptr_view(unsafe { &b_sub[0] }, 2))
				m_super = c.get_intersection_type(ptr_view(unsafe { &b_super[0] }, 2))
				m_other = c.get_intersection_type(ptr_view(unsafe { &b_other[0] }, 2))
			}
		}
		args_sub[i] = m_sub
		args_super[i] = m_super
		args_other[i] = m_other
		t_sub_raw := c.store.create_type_reference(target_type, ptr_view(unsafe { &args_sub[0] },
			n))
		t_super_raw := c.store.create_type_reference(target_type, ptr_view(unsafe { &args_super[0] },
			n))
		t_other_raw := c.store.create_type_reference(target_type, ptr_view(unsafe { &args_other[0] },
			n))
		args_sub[i] = type_params[i]
		args_super[i] = type_params[i]
		args_other[i] = type_params[i]
		mut t_sub := t_sub_raw
		mut t_super := t_super_raw
		mut t_other := t_other_raw
		if is_alias {
			t_sub = c.expand_deferred_alias_type_ref(t_sub_raw)
			t_super = c.expand_deferred_alias_type_ref(t_super_raw)
			t_other = c.expand_deferred_alias_type_ref(t_other_raw)
			if t_sub == mem.nil_type_id || t_super == mem.nil_type_id || t_sub == t_sub_raw
				|| t_super == t_super_raw
				|| (c.store.flags(t_sub) & tf_object) == 0
				|| (c.store.flags(t_super) & tf_object) == 0 {
				alias_skip = true
				break
			}
		}

		probe_sig_depth := if !prev_probe && prev_sig_depth >= 2 { 1 } else { prev_sig_depth }
		c.in_variance_probe = true
		c.variance_unmeasurable = false
		c.sig_rel_depth = probe_sig_depth
		cov := c.is_type_assignable_to(t_sub, t_super)
		contra := if !c.variance_unmeasurable {
			c.sig_rel_depth = probe_sig_depth
			c.is_type_assignable_to(t_super, t_sub)
		} else {
			false
		}
		mut v := u64(0)
		if c.variance_unmeasurable {
			v = 6
		} else if cov && contra {
			c.sig_rel_depth = probe_sig_depth
			v = if c.is_type_assignable_to(t_other, t_super) { u64(5) } else { u64(4) }
		} else if cov {
			v = 1
		} else if contra {
			v = 2
		} else {
			v = 3
		}
		packed |= v << u32(i * 4)
	}
	if alias_skip {
		c.in_variance_probe = prev_probe
		c.variance_unmeasurable = prev_unm
		c.sig_rel_depth = prev_sig_depth
		c.sig_cycle_hit = prev_sig_cycle
		if claimed_var && !isnil(vc) {
			mut mvc := unsafe { vc }
			mvc.end(target_type)
		}
		c.type_variances.set(u64(target_type), u64(0x8000000000000000))
		return 0
	}
	probe_sig_cycle := c.sig_cycle_hit
	c.in_variance_probe = prev_probe
	c.variance_unmeasurable = prev_unm
	c.sig_rel_depth = prev_sig_depth
	c.sig_cycle_hit = prev_sig_cycle || probe_sig_cycle
	if !prev_probe && prev_sig_depth > 0 && probe_sig_cycle {
		if claimed_var && !isnil(vc) {
			mut mvc := unsafe { vc }
			mvc.end(target_type)
		}
		c.type_variances.delete(u64(target_type))
		return 0
	}
	var_clean := !probe_sig_cycle && c.rules.cycle_seq == cseq0 && c.def_cycle_seq == dseq0
		&& c.rules.limit_seq == lim0 && c.resolving_members.count() == 0
		&& c.resolving_symbols.count() == 0 && c.resolving_type_nodes.count() == 0
	if !isnil(vc) && var_clean && prev_sig_depth == 0 {
		mut mvc := unsafe { vc }
		if n <= 7 {
			mvc.publish(target_type, packed)
		} else {
			mvc.publish_wide(target_type, packed)
		}
	}
	if claimed_var && !isnil(vc) {
		mut mvc := unsafe { vc }
		mvc.end(target_type)
	}
	c.type_variances.set(u64(target_type), packed)
	return packed
}

@[noinline]
fn (mut c Checker) relate_same_target_type_args(target_type mem.TypeId, s_start u32, t_start u32, arg_len u32, mut state RelationState) Ternary {
	packed := c.get_type_variances(target_type, arg_len)
	if packed == 0 {
		return .unknown
	}
	mut all_ok := true
	for i in 0 .. int(arg_len) {
		v := (packed >> u32(i * 4)) & u64(0xf)
		sa := c.store.type_list_at(s_start + u32(i))
		ta := c.store.type_list_at(t_start + u32(i))
		if sa == ta {
			continue
		}
		match v {
			1 {
				prev_len := state.error_chain.len
				if c.relate_types(sa, ta, mut state) == .false_ {
					if state.error_node != mem.nil_node_id && state.error_chain.len >= prev_len {
						state.push_error_frame(RelErrorFrame{
							code:   2322
							src_ty: sa
							tgt_ty: ta
						})
					}
					return .false_
				}
			}
			2 {
				prev_len := state.error_chain.len
				if c.relate_types(ta, sa, mut state) == .false_ {
					if state.error_node != mem.nil_node_id && state.error_chain.len >= prev_len {
						state.push_error_frame(RelErrorFrame{
							code:   2322
							src_ty: ta
							tgt_ty: sa
						})
					}
					return .false_
				}
			}
			3 {
				prev_len := state.error_chain.len
				if c.relate_types(sa, ta, mut state) == .false_
					|| c.relate_types(ta, sa, mut state) == .false_ {
					if state.error_node != mem.nil_node_id && state.error_chain.len >= prev_len {
						state.push_error_frame(RelErrorFrame{
							code:   2322
							src_ty: sa
							tgt_ty: ta
						})
					}
					return .false_
				}
			}
			4 {
				saved_len := state.error_chain.len
				if c.relate_types(ta, sa, mut state) == .false_ {
					state.truncate_error_chain(saved_len)
					if c.relate_types(sa, ta, mut state) == .false_ {
						if state.error_node != mem.nil_node_id && state.error_chain.len >= saved_len {
							state.push_error_frame(RelErrorFrame{
								code:   2322
								src_ty: sa
								tgt_ty: ta
							})
						}
						return .false_
					}
				}
			}
			5 {}
			else {
				if (c.store.flags(sa) & tf_any) == 0 && (c.store.flags(ta) & tf_any) == 0 {
					all_ok = false
				}
			}
		}
	}
	if all_ok {
		return .true_
	}
	return .unknown
}

@[noinline]
fn (mut c Checker) relate_tuple_types(_source mem.TypeId, _target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	// Readonly tuple cannot be assigned to mutable tuple
	if (sd.object_flags & of_is_readonly) != 0 && (td.object_flags & of_is_readonly) == 0 {
		return .false_
	}
	s_len := int(sd.scalar1)
	t_len := int(td.scalar1)
	if s_len == 0 && t_len == 0 {
		return .true_
	}
	// Check fixed / min length compatibility
	s_min := sd.tuple_min_length()
	t_min := td.tuple_min_length()
	if s_min < t_min {
		if state.error_node != mem.nil_node_id && state.error_code == 0 {
			state.error_code = 2618
			state.error_args.clear()
			state.error_args << s_min.str()
			state.error_args << t_min.str()
		}
		return .false_
	}
	s_tptr := c.store.tuple_elems.view_ptr(sd.scalar0, u32(s_len))
	t_tptr := c.store.tuple_elems.view_ptr(td.scalar0, u32(t_len))
	mut has_t_rest := false
	for i in 0 .. t_len {
		te_r := if !isnil(t_tptr) {
			unsafe { &t_tptr[i] }
		} else {
			te_buf := c.store.tuple_elem_at(td.scalar0 + u32(i))
			&te_buf
		}
		if te_r.is_rest {
			has_t_rest = true
			break
		}
	}
	mut has_s_rest := false
	for i in 0 .. s_len {
		se_r := if !isnil(s_tptr) {
			unsafe { &s_tptr[i] }
		} else {
			se_buf := c.store.tuple_elem_at(sd.scalar0 + u32(i))
			&se_buf
		}
		if se_r.is_rest {
			has_s_rest = true
			break
		}
	}
	if !has_t_rest && (has_s_rest || s_len > t_len) {
		// Source has more elements than non-rest target
		return .false_
	}
	// Element-by-element assignability
	for i in 0 .. t_len {
		mut te_buf := TupleElementInfo{}
		te := if !isnil(t_tptr) {
			unsafe { &t_tptr[i] }
		} else {
			te_buf = c.store.tuple_elem_at(td.scalar0 + u32(i))
			&te_buf
		}
		if te.is_rest {
			trailing_t := t_len - 1 - i
			s_mid_end := s_len - trailing_t
			if s_mid_end < i {
				return .false_
			}
			for k in 0 .. trailing_t {
				si := s_mid_end + k
				ti := i + 1 + k
				mut se_buf := TupleElementInfo{}
				se := if !isnil(s_tptr) {
					unsafe { &s_tptr[si] }
				} else {
					se_buf = c.store.tuple_elem_at(sd.scalar0 + u32(si))
					&se_buf
				}
				mut t_end_buf := TupleElementInfo{}
				t_end_e := if !isnil(t_tptr) {
					unsafe { &t_tptr[ti] }
				} else {
					t_end_buf = c.store.tuple_elem_at(td.scalar0 + u32(ti))
					&t_end_buf
				}
				if se.is_rest && !t_end_e.is_rest {
					return .false_
				}
				if se.is_optional && !t_end_e.is_optional {
					return .false_
				}
				if c.relate_types(se.element_type, t_end_e.element_type, mut state) == .false_ {
					return .false_
				}
			}
			for j in i .. s_mid_end {
				mut se_buf := TupleElementInfo{}
				se := if !isnil(s_tptr) {
					unsafe { &s_tptr[j] }
				} else {
					se_buf = c.store.tuple_elem_at(sd.scalar0 + u32(j))
					&se_buf
				}
				mut s_cmp := se.element_type
				mut t_cmp := te.element_type
				if (te.flags & elem_variadic) != 0 {
					if se.is_rest && (se.flags & elem_variadic) == 0 {
						s_cmp = c.create_array_type(se.element_type, false)
					} else if !se.is_rest {
						t_cmp = c.get_element_type_of_array_type(te.element_type)
					}
				} else if (se.flags & elem_variadic) != 0 {
					s_cmp = c.get_element_type_of_array_type(se.element_type)
				}
				if c.relate_types(s_cmp, t_cmp, mut state) == .false_ {
					return .false_
				}
			}
			break
		}
		if i < s_len {
			mut se_buf := TupleElementInfo{}
			se := if !isnil(s_tptr) {
				unsafe { &s_tptr[i] }
			} else {
				se_buf = c.store.tuple_elem_at(sd.scalar0 + u32(i))
				&se_buf
			}
			if se.is_optional && !te.is_optional {
				return .false_
			}
			if c.relate_types(se.element_type, te.element_type, mut state) == .false_ {
				return .false_
			}
		} else if !te.is_optional {
			return .false_
		}
	}
	return .true_
}

@[direct_array_access]
fn (mut c Checker) check_weak_and_excess_properties(source mem.TypeId, target mem.TypeId, sd &TypeData, sm &ResolvedMembers, tm &ResolvedMembers, sm_ptr &PropertyInfo, tm_ptr &PropertyInfo, mut state RelationState) bool {
	// 1. Weak type detection (TS2559): target has properties, all optional, no signatures/indices,
	//    and source has properties with ZERO overlap.
	if tm.props_len > 0 && tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0 && tm.indices_len == 0 {
		all_opt := !tm.has_required_prop
		if all_opt && sm.props_len > 0 {
			mut has_common := false
			use_t_lin := tm.props_len < 24 && !isnil(tm_ptr)
			for si in 0 .. sm.props_len {
				sp_atom := if !isnil(sm_ptr) {
					unsafe { sm_ptr[si].name_atom }
				} else {
					c.store.prop_at(sm.props_start + si).name_atom
				}
				if use_t_lin {
					for ti in 0 .. tm.props_len {
						if unsafe { tm_ptr[ti].name_atom } == sp_atom {
							has_common = true
							break
						}
					}
					if has_common {
						break
					}
				} else if c.store.find_property_index_in_members(tm, sp_atom) >= 0 {
					has_common = true
					break
				}
			}
			if !has_common {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2559
					state.error_src_ty = source
					state.error_tgt_ty = target
				}
				return false
			}
		}
	}

	// 2. Excess property check for fresh object literal
	if (sd.object_flags & of_fresh_literal) != 0 && tm.indices_len == 0 && !c.is_empty_object_type(target) {
		is_jsx := (sd.object_flags & of_jsx_attributes) != 0
		use_t_lin := tm.props_len < 24 && !isnil(tm_ptr)
		for si in 0 .. sm.props_len {
			mut sp_buf := PropertyInfo{}
			sp := if !isnil(sm_ptr) {
				unsafe { &sm_ptr[si] }
			} else {
				sp_buf = c.store.prop_at(sm.props_start + si)
				&sp_buf
			}
			if is_jsx && c.atom_text(sp.name_atom).contains('-') {
				continue
			}
			mut found_t := false
			if use_t_lin {
				for ti in 0 .. tm.props_len {
					if unsafe { tm_ptr[ti].name_atom } == sp.name_atom {
						found_t = true
						break
					}
				}
			} else if c.store.find_property_index_in_members(tm, sp.name_atom) >= 0 {
				found_t = true
			}
			if !found_t {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2353
					state.error_prop_atom = sp.name_atom
					state.error_tgt_ty = target
					sp_dn := c.store.prop_decl_node(*sp)
					if sp.decl_file() == c.sf.file_id && sp_dn != mem.nil_node_id {
						state.error_node_override = sp_dn
					}
				}
				return false
			}
		}
	}
	return true
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_global_this_structured_slow(source mem.TypeId, target mem.TypeId, mut state RelationState) Ternary {
	tm_gt := c.resolve_structured_type_members(target)
	for i in 0 .. tm_gt.props_len {
		tp := c.store.prop_at(tm_gt.props_start + i)
		if sp := c.get_property_of_type(source, tp.name_atom) {
			r := c.relate_types(sp.prop_type, tp.prop_type, mut state)
			if r == .false_ {
				return .false_
			}
		} else if !tp.is_optional() {
			return .false_
		}
	}
	if tm_gt.call_sigs_len > 0 || tm_gt.ctor_sigs_len > 0 {
		return .false_
	}
	return .true_
}

struct LazySourceResolver {
mut:
	s_base_rm     &ResolvedMembers = unsafe { nil }
	s_base_ptr    &PropertyInfo    = unsafe { nil }
	s_plain_start u32
	s_plain_len   u32
	s_all_plain   bool
	s_is_tr       bool
	s_lm_id       u32
	s_mapper      MapperId = nil_mapper_id
	s_mapper_init bool
	s_m1          MapperId = nil_mapper_id
	s_m2          MapperId = nil_mapper_id
	next_s_lt     u32
}

@[noinline]
fn (mut c Checker) init_lazy_members_and_mapper(ty mem.TypeId, d &TypeData, base_rm_id u32, base_rm &ResolvedMembers) (u32, MapperId) {
	args := c.store.type_list_slice(d.scalar0, d.scalar1)
	lm_id := c.get_or_create_lazy_members_id(ty, d.type0, base_rm_id, base_rm, args)
	if args.len > 0 && c.store.type_lists.view_ptr(d.scalar0, d.scalar1) == unsafe { nil } {
		unsafe {
			args.free()
		}
	}
	mapper := if lm_id != 0 { c.store.lazy_members.get(lm_id).mapper } else { nil_mapper_id }
	return lm_id, mapper
}

@[noinline]
fn (mut c Checker) pre_resolve_lazy_source_members_slow(_source mem.TypeId, sd &TypeData) LazySourceResolver {
	mut lsr := LazySourceResolver{}
	if sd.kind == .type_reference && sd.scalar1 > 0 && sd.type0 != mem.nil_type_id {
		s_bd := c.store.types.get_unchecked(u32(sd.type0))
		if s_bd.kind in [.interface, .object] && (s_bd.object_flags & of_alias_target) == 0
			&& !c.resolving_members.contains(u64(sd.type0)) {
			cand_s_rm := c.resolve_structured_type_members(sd.type0)
			cand_s_rm_id := c.store.get_members_id(sd.type0)
			if cand_s_rm_id != 0 && cand_s_rm.indices_len == 0
				&& cand_s_rm.call_sigs_len == 0 && cand_s_rm.ctor_sigs_len == 0 {
				lsr.s_base_rm = cand_s_rm
				lsr.s_base_ptr = c.store.props.view_ptr(cand_s_rm.props_start, cand_s_rm.props_len)
				lsr.s_plain_start, lsr.s_plain_len, lsr.s_all_plain = c.get_or_build_plain_layout(cand_s_rm_id,
					cand_s_rm)
				lsr.s_is_tr = true
			}
		}
	} else if sd.kind == .object && (sd.object_flags & of_instantiated) != 0
		&& sd.type0 != mem.nil_type_id && sd.scalar0 != 0
		&& !c.resolving_members.contains(u64(sd.type0)) {
		cand_s_rm := c.resolve_structured_type_members(sd.type0)
		cand_s_rm_id := c.store.get_members_id(sd.type0)
		if cand_s_rm_id != 0 && cand_s_rm.indices_len == 0
			&& cand_s_rm.call_sigs_len == 0 && cand_s_rm.ctor_sigs_len == 0 {
			lsr.s_base_rm = cand_s_rm
			lsr.s_base_ptr = c.store.props.view_ptr(cand_s_rm.props_start, cand_s_rm.props_len)
			lsr.s_plain_start, lsr.s_plain_len, lsr.s_all_plain = c.get_or_build_plain_layout(cand_s_rm_id,
				cand_s_rm)
			lsr.s_m1 = MapperId(sd.scalar0)
			lsr.s_m2 = MapperId(sd.scalar1)
		}
	}
	return lsr
}

@[noinline]
fn (mut c Checker) instantiate_signature_rel_noinline(sig_id mem.SignatureId, mapper MapperId) mem.SignatureId {
	if sig_id == mem.nil_signature_id || mapper == nil_mapper_id {
		return sig_id
	}
	sig0 := c.store.get_sig(sig_id)
	if sig0.is_no_free_tv() || ((c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 && sig0.type_params_len == 0) {
		return sig_id
	}
	return c.instantiate_signature(sig_id, mapper)
}

@[noinline]
fn (mut c Checker) prop_with_types_rel(p PropertyInfo, pt mem.TypeId, wt mem.TypeId) PropertyInfo {
	return c.store.with_prop_types(p, pt, wt)
}

@[noinline]
fn (mut c Checker) lazy_prop_map_store_sig_rel(ck u64, sig_id mem.SignatureId, p PropertyInfo) {
	if u32(sig_id) < u32(0x1fff_ffff) {
		c.lazy_prop_map.set(ck, pack_lazy_sig_cache_entry(sig_id, p))
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_lazy_source_prop_slow(mut lsr LazySourceResolver, source mem.TypeId, sd &TypeData, atom mem.AtomId, can_unbox_sig bool) (LazyRawMember, bool) {
	mut s_idx := -1
	s_rm := lsr.s_base_rm
	if !isnil(lsr.s_base_ptr) {
		if lsr.next_s_lt < s_rm.props_len
			&& unsafe { lsr.s_base_ptr[lsr.next_s_lt].name_atom == atom } {
			s_idx = int(lsr.next_s_lt)
			lsr.next_s_lt++
		} else if s_rm.props_len < 24 {
			for si in 0 .. s_rm.props_len {
				if unsafe { lsr.s_base_ptr[si].name_atom == atom } {
					s_idx = int(si)
					lsr.next_s_lt = si + 1
					break
				}
			}
		} else {
			s_idx = c.store.find_property_index_in_members(s_rm, atom)
			if s_idx >= 0 {
				lsr.next_s_lt = u32(s_idx) + 1
			}
		}
	} else {
		s_idx = c.store.find_property_index_in_members(s_rm, atom)
		if s_idx >= 0 {
			lsr.next_s_lt = u32(s_idx) + 1
		}
	}
	if s_idx < 0 {
		return LazyRawMember{}, false
	}
	sp0 := if !isnil(lsr.s_base_ptr) {
		unsafe { lsr.s_base_ptr[s_idx] }
	} else {
		c.store.prop_at(s_rm.props_start + u32(s_idx))
	}
	s_is_plain := lsr.s_all_plain || (lsr.s_plain_len > 0
		&& (*c.store.plain_bit_words.get(lsr.s_plain_start + u32(s_idx >> 6)) & (u64(1) << (u32(s_idx) & 63))) != 0)
	if s_is_plain {
		return LazyRawMember{
			status:   .found
			prop:     sp0
			is_plain: true
		}, true
	}
	if can_unbox_sig && !sp0.has_write() && !sp0.is_private() && !sp0.is_protected()
		&& (c.store.types.get_unchecked(u32(sp0.prop_type)).object_flags & of_single_signature_type) != 0 {
		base_sig := mem.SignatureId(c.store.types.get_unchecked(u32(sp0.prop_type)).scalar0)
		base_sig_d := c.store.get_sig(base_sig)
		if base_sig_d.is_no_free_tv()
			|| ((c.store.get_sig_tp_var_bits(base_sig) & 3) == 1 && base_sig_d.type_params_len == 0) {
			return LazyRawMember{
				status:   .found
				prop:     sp0
				is_plain: true
				sig_id:   base_sig
			}, true
		}
		mut inst_sig := base_sig
		if lsr.s_is_tr {
			s_ck := (u64(u32(source)) << 32) | u64(atom)
			if c.lazy_prop_map.count() > 0 {
				if cached_s := c.lazy_prop_map.get(s_ck) {
					if cached_s != 0xffff_ffff && (cached_s & u32(0x8000_0000)) != 0 {
						return LazyRawMember{
							status:   .found
							prop:     sp0
							is_plain: true
							sig_id:   mem.SignatureId(cached_s & u32(0x1fff_ffff))
						}, true
					}
				}
			}
			if !lsr.s_mapper_init {
				s_base_rm_id := c.store.get_members_id(sd.type0)
				lsr.s_lm_id, lsr.s_mapper = c.init_lazy_members_and_mapper(source, sd,
					s_base_rm_id, s_rm)
				lsr.s_mapper_init = true
			}
			if lsr.s_mapper != nil_mapper_id {
				inst_sig = c.instantiate_signature_rel_noinline(base_sig, lsr.s_mapper)
				c.lazy_prop_map_store_sig_rel(s_ck, inst_sig, sp0)
			}
		} else {
			inst_sig = c.instantiate_sig_with_mappers(base_sig, lsr.s_m1, lsr.s_m2)
		}
		return LazyRawMember{
			status:   .found
			prop:     sp0
			is_plain: true
			sig_id:   inst_sig
		}, true
	}
	if lsr.s_is_tr {
		if !lsr.s_mapper_init {
			s_base_rm_id := c.store.get_members_id(sd.type0)
			lsr.s_lm_id, lsr.s_mapper = c.init_lazy_members_and_mapper(source, sd, s_base_rm_id,
				s_rm)
			lsr.s_mapper_init = true
		}
		if lsr.s_lm_id == 0 || lsr.s_mapper == nil_mapper_id {
			return LazyRawMember{
				status:   .found
				prop:     sp0
				is_plain: true
			}, true
		}
		s_lm := c.store.lazy_members.get(lsr.s_lm_id)
		slot_idx := s_lm.slots_start + u32(s_idx)
		slot_val := c.store.get_lazy_prop_slot(slot_idx)
		if (slot_val & (u64(1) << 63)) != 0 {
			pt := mem.TypeId(u32(slot_val))
			wt := mem.TypeId(u32((slot_val >> 32) & u64(0x7fff_ffff)))
			return LazyRawMember{
				status:   .found
				prop:     c.prop_with_types_rel(sp0, pt, wt)
				is_plain: true
			}, true
		}
		pt := c.instantiate_type(sp0.prop_type, lsr.s_mapper)
		p_wt := c.store.prop_write_type(sp0)
		wt := if p_wt == sp0.prop_type { pt } else { c.instantiate_type(p_wt, lsr.s_mapper) }
		c.store.cas_lazy_prop_slot(slot_idx, pt, wt)
		return LazyRawMember{
			status:   .found
			prop:     c.prop_with_types_rel(sp0, pt, wt)
			is_plain: true
		}, true
	}
	pt0 := c.instantiate_type(sp0.prop_type, lsr.s_m1)
	pt := if lsr.s_m2 != nil_mapper_id { c.instantiate_type(pt0, lsr.s_m2) } else { pt0 }
	p_wt := c.store.prop_write_type(sp0)
	wt := if p_wt == sp0.prop_type {
		pt
	} else {
		wt0 := c.instantiate_type(p_wt, lsr.s_m1)
		if lsr.s_m2 != nil_mapper_id {
			c.instantiate_type(wt0, lsr.s_m2)
		} else {
			wt0
		}
	}
	return LazyRawMember{
		status:   .found
		prop:     c.prop_with_types_rel(sp0, pt, wt)
		is_plain: true
	}, true
}

@[noinline]
fn (mut c Checker) relate_lazy_target_unbox_sig_miss_slow(target mem.TypeId, td &TypeData, t_base_rm_id u32, t_base_rm &ResolvedMembers, tp0 PropertyInfo, t_raw_sig_id mem.SignatureId, t_ck u64, mut t_lm_id_ref &u32, mut t_mapper_ref &MapperId, mut t_mapper_init_ref &bool) mem.SignatureId {
	if !(*t_mapper_init_ref) {
		lm_i, m_i := c.init_lazy_members_and_mapper(target, td, t_base_rm_id, t_base_rm)
		unsafe {
			*t_lm_id_ref = lm_i
			*t_mapper_ref = m_i
			*t_mapper_init_ref = true
		}
	}
	t_mapper := unsafe { *t_mapper_ref }
	mut t_sig := t_raw_sig_id
	if t_mapper != nil_mapper_id {
		t_sig = c.instantiate_signature_rel_noinline(t_sig, t_mapper)
	}
	c.lazy_prop_map_store_sig_rel(t_ck, t_sig, tp0)
	return t_sig
}

@[noinline]
fn (mut c Checker) relate_lazy_target_unbox_sig_slow(target mem.TypeId, td &TypeData, t_base_rm_id u32, t_base_rm &ResolvedMembers, tp0 PropertyInfo, t_is_plain bool, s_sig_id mem.SignatureId, s_this_mapper MapperId, t_raw_sig_id mem.SignatureId, mut t_lm_id_ref &u32, mut t_mapper_ref &MapperId, mut t_mapper_init_ref &bool, mut state RelationState) Ternary {
	mut s_sig := s_sig_id
	if s_this_mapper != nil_mapper_id {
		s_sig = c.instantiate_signature_rel_noinline(s_sig, s_this_mapper)
	}
	mut t_sig := t_raw_sig_id
	if !t_is_plain {
		tsig0 := c.store.get_sig(t_raw_sig_id)
		if !tsig0.is_no_free_tv()
			&& ((c.store.get_sig_tp_var_bits(t_raw_sig_id) & 3) != 1 || tsig0.type_params_len > 0) {
			t_ck := (u64(u32(target)) << 32) | u64(tp0.name_atom)
			if c.lazy_prop_map.count() > 0 {
				if cached_t := c.lazy_prop_map.get(t_ck) {
					if cached_t != 0xffff_ffff && (cached_t & u32(0x8000_0000)) != 0 {
						t_sig = mem.SignatureId(cached_t & u32(0x1fff_ffff))
					} else if cached_t != 0xffff_ffff {
						cp := c.lazy_props[int(cached_t - 1)]
						cpd := c.store.types.get_unchecked(u32(cp.prop_type))
						if (cpd.object_flags & of_single_signature_type) != 0 {
							t_sig = mem.SignatureId(cpd.scalar0)
						}
					}
					return c.relate_signatures(s_sig, t_sig, mut state)
				}
			}
			t_sig = c.relate_lazy_target_unbox_sig_miss_slow(target, td, t_base_rm_id,
				t_base_rm, tp0, t_raw_sig_id, t_ck, mut t_lm_id_ref, mut t_mapper_ref,
				mut t_mapper_init_ref)
		}
	}
	return c.relate_signatures(s_sig, t_sig, mut state)
}

@[noinline]
fn (mut c Checker) relate_lazy_target_inst_prop_slow(target mem.TypeId, td &TypeData, t_base_rm_id u32, t_base_rm &ResolvedMembers, ti u32, tp0 PropertyInfo, mut t_lm_id_ref &u32, mut t_mapper_ref &MapperId, mut t_mapper_init_ref &bool) mem.TypeId {
	if !(*t_mapper_init_ref) {
		lm_i, m_i := c.init_lazy_members_and_mapper(target, td, t_base_rm_id, t_base_rm)
		unsafe {
			*t_lm_id_ref = lm_i
			*t_mapper_ref = m_i
			*t_mapper_init_ref = true
		}
	}
	t_lm_id := unsafe { *t_lm_id_ref }
	t_mapper := unsafe { *t_mapper_ref }
	if t_lm_id != 0 && t_mapper != nil_mapper_id {
		t_lm := c.store.lazy_members.get(t_lm_id)
		slot_idx := t_lm.slots_start + ti
		slot_val := c.store.get_lazy_prop_slot(slot_idx)
		if (slot_val & (u64(1) << 63)) != 0 {
			return mem.TypeId(u32(slot_val))
		}
		pt := c.instantiate_type(tp0.prop_type, t_mapper)
		p_wt := c.store.prop_write_type(tp0)
		wt := if p_wt == tp0.prop_type { pt } else { c.instantiate_type(p_wt, t_mapper) }
		c.store.cas_lazy_prop_slot(slot_idx, pt, wt)
		return pt
	}
	return tp0.prop_type
}

@[noinline]
fn (mut c Checker) relate_get_optional_type_noinline(ty mem.TypeId) mem.TypeId {
	return c.get_optional_type(ty, true)
}

@[noinline]
fn (mut c Checker) relate_lazy_target_opt_pair(s_raw_opt bool, tp0_opt bool, strict_null bool, exact_opt bool, s_in mem.TypeId, t_in mem.TypeId) (mem.TypeId, mem.TypeId) {
	mut s_ty := s_in
	mut t_ty := t_in
	if s_raw_opt && strict_null && !exact_opt {
		s_ty = c.relate_get_optional_type_noinline(s_ty)
	}
	if tp0_opt && strict_null && !exact_opt
		&& (s_raw_opt
			|| (c.store.flags(s_ty) & (tf_undefined | tf_any | tf_unknown | tf_void | tf_type_variable | tf_union)) != 0
			|| c.store.kind(s_ty) in [.conditional, .indexed_access]) {
		t_ty = c.relate_get_optional_type_noinline(t_ty)
	}
	return s_ty, t_ty
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_structured_lazy_target_lazy_src_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, t_base_rm_id u32, t_base_rm &ResolvedMembers, mut state RelationState) ?Ternary {
	exact_opt_lt := c.exact_optional_property_types()
	strict_null_lt := c.strict_null_checks()
	t_base_ptr := c.store.props.view_ptr(t_base_rm.props_start, t_base_rm.props_len)
	t_plain_start, t_plain_len, t_all_plain := c.get_or_build_plain_layout(t_base_rm_id,
		t_base_rm)
	mut t_lm_id := u32(0)
	mut t_mapper := nil_mapper_id
	mut t_mapper_init := false

	mut lsr := c.pre_resolve_lazy_source_members_slow(source, sd)
	mut s_this_mapper := nil_mapper_id
	mut s_this_init := false
	need_s_this := sd.kind == .interface || (sd.kind == .type_reference && sd.scalar1 == 0)
	same_tr_base := sd.kind == .type_reference && sd.type0 == td.type0
	can_unbox_sig := state.override_count == 0
		&& (state.error_node == mem.nil_node_id || state.in_signature)
	mut lazy_tgt_ok := true
	mut lazy_tgt_res := Ternary.true_
	n_passes_lt := if state.error_node == mem.nil_node_id { 2 } else { 1 }
	mut has_method_lt := false
	for pass_lt in 0 .. n_passes_lt {
		if !lazy_tgt_ok || (pass_lt == 1 && !has_method_lt) {
			break
		}
		for ti in 0 .. t_base_rm.props_len {
			tp0 := if !isnil(t_base_ptr) {
				unsafe { t_base_ptr[ti] }
			} else {
				c.store.prop_at(t_base_rm.props_start + ti)
			}
			if n_passes_lt == 2 {
				is_m := tp0.is_method()
				if pass_lt == 0 {
					if is_m {
						has_method_lt = true
						continue
					}
				} else if !is_m {
					continue
				}
			}
			if tp0.is_private() || tp0.is_protected() || tp0.has_write() {
				lazy_tgt_ok = false
				break
			}
			mut found_sp := false
			mut s_raw := LazyRawMember{}
			if !isnil(lsr.s_base_rm) {
				s_raw, found_sp = c.resolve_lazy_source_prop_slow(mut lsr, source, sd,
					tp0.name_atom, can_unbox_sig)
			} else {
				s_raw = c.try_get_lazy_member_raw(source, tp0.name_atom, can_unbox_sig)
				if s_raw.status == .fallback {
					lazy_tgt_ok = false
					break
				}
				if s_raw.status == .found {
					found_sp = true
				}
			}
			if !found_sp {
				if !tp0.is_optional() && !c.is_static_private_id_prop(tp0) {
					c.report_prop_missing_err_slow(source, target, sd, td, tp0.name_atom,
						false, mut state)
					return .false_
				}
				continue
			}
			if s_raw.prop.is_private() || s_raw.prop.is_protected() || s_raw.prop.has_write() {
				lazy_tgt_ok = false
				break
			}
			if s_raw.prop.is_optional() && !tp0.is_optional() {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2322
					state.error_src_ty = source
					state.error_tgt_ty = target
				}
				return .false_
			}
			t_is_plain := t_all_plain || (t_plain_len > 0
				&& (*c.store.plain_bit_words.get(t_plain_start + (ti >> 6)) & (u64(1) << (ti & 63))) != 0)
			if same_tr_base && t_is_plain && s_raw.is_plain
				&& s_raw.prop.prop_type == tp0.prop_type
				&& (!exact_opt_lt || !tp0.is_optional() || s_raw.prop.is_optional()) {
				continue
			}
			if need_s_this && !s_this_init {
				s_this_init = true
				s_decl := if sd.kind == .type_reference { sd.type0 } else { source }
				if stp := c.get_this_type_if_present(s_decl) {
					if source != stp {
						s_this_mapper = c.store.create_simple_type_mapper(stp, source)
					}
				}
			}
			mut s_sig_id := s_raw.sig_id
			if s_sig_id == mem.nil_signature_id && s_raw.prop.prop_type != mem.nil_type_id {
				s_raw_d := c.store.types.get_unchecked(u32(s_raw.prop.prop_type))
				if (s_raw_d.object_flags & of_single_signature_type) != 0 {
					s_sig_id = mem.SignatureId(s_raw_d.scalar0)
				}
			}
			t_raw_d := c.store.types.get_unchecked(u32(tp0.prop_type))
			if can_unbox_sig && s_sig_id != mem.nil_signature_id
				&& (t_raw_d.object_flags & of_single_signature_type) != 0
				&& (s_raw.prop.is_optional() == tp0.is_optional() || !s_raw.prop.is_optional()) {
				t_raw_sig := mem.SignatureId(t_raw_d.scalar0)
				if t_is_plain && s_this_mapper == nil_mapper_id && s_sig_id == t_raw_sig {
					continue
				}
				pr := c.relate_lazy_target_unbox_sig_slow(target, td, t_base_rm_id, t_base_rm,
					tp0, t_is_plain, s_sig_id, s_this_mapper, t_raw_sig,
					mut &t_lm_id, mut &t_mapper, mut &t_mapper_init, mut state)
				if pr == .false_ {
					return .false_
				}
				if pr == .maybe {
					lazy_tgt_res = .maybe
				}
				continue
			}
			mut s_prop_ty := if s_raw.prop.prop_type != mem.nil_type_id {
				s_raw.prop.prop_type
			} else {
				c.store.get_or_create_function_type(s_raw.sig_id, of_anonymous | of_instantiated)
			}
			if s_this_mapper != nil_mapper_id && (c.store.get_tp_var_bits(s_prop_ty) & 3) != 1 {
				s_prop_ty = c.instantiate_type(s_prop_ty, s_this_mapper)
			}
			mut sp_ov := mem.nil_type_id
			if _unlikely_(state.override_count > 0) {
				sp_ov = state.get_override_for(source, tp0.name_atom)
				if sp_ov != mem.nil_type_id {
					s_prop_ty = sp_ov
				}
			}
			t_base_prop_ty := if t_is_plain {
				tp0.prop_type
			} else {
				c.relate_lazy_target_inst_prop_slow(target, td, t_base_rm_id, t_base_rm,
					ti, tp0, mut &t_lm_id, mut &t_mapper, mut &t_mapper_init)
			}
			mut t_prop_ty := t_base_prop_ty
			if (s_raw.prop.is_optional() || tp0.is_optional()) && strict_null_lt && !exact_opt_lt {
				s_prop_ty, t_prop_ty = c.relate_lazy_target_opt_pair(s_raw.prop.is_optional(),
					tp0.is_optional(), strict_null_lt, exact_opt_lt, s_prop_ty, t_prop_ty)
			}
			prev_chain_len_ls := state.error_chain.len
			pr := c.relate_types(s_prop_ty, t_prop_ty, mut state)
			if pr == .false_ {
				c.push_prop_error_chain(tp0.name_atom, s_prop_ty, t_prop_ty, prev_chain_len_ls,
					mut state)
				return .false_
			}
			if pr == .maybe {
				lazy_tgt_res = .maybe
			}
			if exact_opt_lt && tp0.is_optional() && !s_raw.prop.is_optional() {
				sp_raw_ty := if sp_ov != mem.nil_type_id {
					sp_ov
				} else if s_raw.is_plain && s_this_mapper == nil_mapper_id {
					s_raw.prop.prop_type
				} else {
					s_prop_ty
				}
				if c.type_includes_undefined(sp_raw_ty)
					&& !c.type_includes_undefined(t_base_prop_ty) {
					if state.error_node != mem.nil_node_id && state.error_code == 0 {
						state.error_code = 2375
						state.error_src_ty = source
						state.error_tgt_ty = target
					}
					c.push_prop_error_chain(tp0.name_atom, sp_raw_ty, t_base_prop_ty,
						prev_chain_len_ls, mut state)
					return .false_
				}
			}
		}
	}
	if lazy_tgt_ok && t_base_rm.indices_len == 0 {
		return lazy_tgt_res
	}
	return none
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_structured_lazy_target_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, sm &ResolvedMembers, mut state RelationState) ?Ternary {
	t_base_rm := c.resolve_structured_type_members(td.type0)
	t_base_rm_id := c.store.get_members_id(td.type0)
	if !(t_base_rm_id != 0 && t_base_rm.call_sigs_len == 0
		&& t_base_rm.ctor_sigs_len == 0 && t_base_rm.indices_len == 0
		&& t_base_rm.props_len > 0 && t_base_rm.props_len <= 64
		&& t_base_rm.has_required_prop) {
		return none
	}
	if isnil(sm) {
		return c.relate_structured_lazy_target_lazy_src_slow(source, target, sd, td,
			t_base_rm_id, t_base_rm, mut state)
	}
	if c.global_object_ty == mem.nil_type_id && td.symbol != nil_global_symbol_id {
		_ = c.has_global_object_prop_candidate(mem.empty_atom_id)
	}
	if target == c.global_object_ty && (sd.flags & (tf_object | tf_non_primitive)) != 0 {
		state.skip_weak_and_excess = false
		return .true_
	}

	if sm.props_len == 0 && sm.call_sigs_len == 0 && sm.ctor_sigs_len == 0
		&& !sm.has_string_index && state.error_node == mem.nil_node_id {
		return .false_
	}
	state.skip_weak_and_excess = false
	exact_opt_lt := c.exact_optional_property_types()
	strict_null_lt := c.strict_null_checks()
	t_base_ptr := c.store.props.view_ptr(t_base_rm.props_start, t_base_rm.props_len)
	sm_lt_ptr := c.store.props.view_ptr(sm.props_start, sm.props_len)
	use_s_lin_lt := sm.props_len < 24 && !isnil(sm_lt_ptr)
	sm_has_fn_or_idx := sm.has_string_index || sm.call_sigs_len > 0 || sm.ctor_sigs_len > 0
	t_plain_start, t_plain_len, t_all_plain := c.get_or_build_plain_layout(t_base_rm_id,
		t_base_rm)
	mut t_lm_id := u32(0)
	mut t_mapper := nil_mapper_id
	mut t_mapper_init := false

	same_tr_base := sd.kind == .type_reference && sd.type0 == td.type0
	can_unbox_sig := state.override_count == 0
		&& (state.error_node == mem.nil_node_id || state.in_signature)
	mut lazy_tgt_ok := true
	mut lazy_tgt_res := Ternary.true_
	n_passes_lt := if state.error_node == mem.nil_node_id { 2 } else { 1 }
	mut has_method_lt := false
	for pass_lt in 0 .. n_passes_lt {
		if !lazy_tgt_ok || (pass_lt == 1 && !has_method_lt) {
			break
		}
		mut next_s_lt := u32(0)
		for ti in 0 .. t_base_rm.props_len {
			tp0 := if !isnil(t_base_ptr) {
				unsafe { t_base_ptr[ti] }
			} else {
				c.store.prop_at(t_base_rm.props_start + ti)
			}
			if n_passes_lt == 2 {
				is_m := tp0.is_method()
				if pass_lt == 0 {
					if is_m {
						has_method_lt = true
						continue
					}
				} else if !is_m {
					continue
				}
			}
			if tp0.is_private() || tp0.is_protected() || tp0.has_write() {
				lazy_tgt_ok = false
				break
			}
			mut found_sp := false
			mut sp := PropertyInfo{}
			if use_s_lin_lt {
				if next_s_lt < sm.props_len
					&& unsafe { sm_lt_ptr[next_s_lt].name_atom == tp0.name_atom } {
					sp = unsafe { sm_lt_ptr[next_s_lt] }
					next_s_lt++
					found_sp = true
				} else {
					for si in 0 .. sm.props_len {
						cand := unsafe { &sm_lt_ptr[si] }
						if cand.name_atom == tp0.name_atom {
							sp = *cand
							next_s_lt = si + 1
							found_sp = true
							break
						}
					}
				}
			} else if s_hit := c.store.find_property_in_members(sm, tp0.name_atom) {
				sp = s_hit
				found_sp = true
			}
			if !found_sp {
				if sm_has_fn_or_idx {
					lazy_tgt_ok = false
					break
				}
				if !tp0.is_optional() && !c.is_static_private_id_prop(tp0) {
					c.report_prop_missing_err_slow(source, target, sd, td, tp0.name_atom,
						false, mut state)
					return .false_
				}
				continue
			}
			if sp.is_private() || sp.is_protected() || sp.has_write() {
				lazy_tgt_ok = false
				break
			}
			if sp.is_optional() && !tp0.is_optional() {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2322
					state.error_src_ty = source
					state.error_tgt_ty = target
				}
				return .false_
			}
			t_is_plain := t_all_plain || (t_plain_len > 0
				&& (*c.store.plain_bit_words.get(t_plain_start + (ti >> 6)) & (u64(1) << (ti & 63))) != 0)
			if same_tr_base && t_is_plain && sp.prop_type == tp0.prop_type
				&& (!exact_opt_lt || !tp0.is_optional() || sp.is_optional()) {
				continue
			}
			mut s_sig_id := mem.nil_signature_id
			if sp.prop_type != mem.nil_type_id {
				s_raw_d := c.store.types.get_unchecked(u32(sp.prop_type))
				if (s_raw_d.object_flags & of_single_signature_type) != 0 {
					s_sig_id = mem.SignatureId(s_raw_d.scalar0)
				}
			}
			t_raw_d := c.store.types.get_unchecked(u32(tp0.prop_type))
			if can_unbox_sig && s_sig_id != mem.nil_signature_id
				&& (t_raw_d.object_flags & of_single_signature_type) != 0
				&& (sp.is_optional() == tp0.is_optional() || !sp.is_optional()) {
				t_raw_sig := mem.SignatureId(t_raw_d.scalar0)
				if t_is_plain && s_sig_id == t_raw_sig {
					continue
				}
				pr := c.relate_lazy_target_unbox_sig_slow(target, td, t_base_rm_id, t_base_rm,
					tp0, t_is_plain, s_sig_id, nil_mapper_id, t_raw_sig,
					mut &t_lm_id, mut &t_mapper, mut &t_mapper_init, mut state)
				if pr == .false_ {
					return .false_
				}
				if pr == .maybe {
					lazy_tgt_res = .maybe
				}
				continue
			}
			mut s_prop_ty := sp.prop_type
			mut sp_ov := mem.nil_type_id
			if _unlikely_(state.override_count > 0) {
				sp_ov = state.get_override_for(source, tp0.name_atom)
				if sp_ov != mem.nil_type_id {
					s_prop_ty = sp_ov
				}
			}
			t_base_prop_ty := if t_is_plain {
				tp0.prop_type
			} else {
				c.relate_lazy_target_inst_prop_slow(target, td, t_base_rm_id, t_base_rm,
					ti, tp0, mut &t_lm_id, mut &t_mapper, mut &t_mapper_init)
			}
			mut t_prop_ty := t_base_prop_ty
			if (sp.is_optional() || tp0.is_optional()) && strict_null_lt && !exact_opt_lt {
				s_prop_ty, t_prop_ty = c.relate_lazy_target_opt_pair(sp.is_optional(),
					tp0.is_optional(), strict_null_lt, exact_opt_lt, s_prop_ty, t_prop_ty)
			}
			prev_chain_len_lt := state.error_chain.len
			pr := c.relate_types(s_prop_ty, t_prop_ty, mut state)
			if pr == .false_ {
				c.push_prop_error_chain(tp0.name_atom, s_prop_ty, t_prop_ty, prev_chain_len_lt,
					mut state)
				return .false_
			}
			if pr == .maybe {
				lazy_tgt_res = .maybe
			}
			if exact_opt_lt && tp0.is_optional() && !sp.is_optional() {
				sp_raw_ty := if sp_ov != mem.nil_type_id { sp_ov } else { sp.prop_type }
				if c.type_includes_undefined(sp_raw_ty)
					&& !c.type_includes_undefined(t_base_prop_ty) {
					if state.error_node != mem.nil_node_id && state.error_code == 0 {
						state.error_code = 2375
						state.error_src_ty = source
						state.error_tgt_ty = target
					}
					c.push_prop_error_chain(tp0.name_atom, sp_raw_ty, t_base_prop_ty,
						prev_chain_len_lt, mut state)
					return .false_
				}
			}
		}
	}
	if lazy_tgt_ok && t_base_rm.indices_len == 0 {
		return lazy_tgt_res
	}
	return none
}

@[noinline]
fn (mut c Checker) relate_structured_lazy_source_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, tm &ResolvedMembers, mut state RelationState) ?Ternary {
	tm_lazy_ptr := c.store.props.view_ptr(tm.props_start, tm.props_len)
	exact_opt := c.exact_optional_property_types()
	strict_null := c.strict_null_checks()
	mut t_this_mapper := nil_mapper_id
	if td.kind == .interface && c.store.has_this_type(target) {
		if t_this := c.get_this_type_if_present(target) {
			t_this_mapper = c.store.create_simple_type_mapper(t_this, target)
		}
	}
	mut lazy_ok := true
	mut lazy_res := Ternary.true_
	for ti in 0 .. tm.props_len {
		mut tp_buf := PropertyInfo{}
		tp := if !isnil(tm_lazy_ptr) {
			unsafe { &tm_lazy_ptr[ti] }
		} else {
			tp_buf = c.store.prop_at(tm.props_start + ti)
			&tp_buf
		}
		if tp.is_private() || tp.is_protected() || tp.has_write() {
			lazy_ok = false
			break
		}
		mut lres := c.try_get_property_of_type_lazy(source, tp.name_atom)
		if lres.status == .fallback && c.resolving_members.contains(u64(source)) {
			if rp := c.try_get_resolving_type_ref_prop(source, tp.name_atom) {
				lres = LazyPropResult{
					status: .found
					prop:   rp
				}
			} else if sd.kind == .type_reference && sd.type0 != mem.nil_type_id
				&& !c.resolving_members.contains(u64(sd.type0)) {
				if t_rm := c.store.get_members(sd.type0) {
					if t_rm.indices_len == 0
						&& (c.store.types.get_unchecked(u32(sd.type0)).object_flags & of_alias_target) == 0 {
						lres = LazyPropResult{
							status: .not_found
						}
					}
				}
			}
		}
		if lres.status == .fallback {
			lazy_ok = false
			break
		}
		if lres.status == .not_found {
			if !tp.is_optional() && !c.is_static_private_id_prop(*tp) {
				c.report_prop_missing_err_slow(source, target, sd, td, tp.name_atom, false,
					mut state)
				return .false_
			}
			continue
		}
		sp := if sd.kind == .interface || (sd.kind == .type_reference && sd.scalar1 == 0) {
			c.instantiate_this_in_prop(source, lres.prop)
		} else {
			lres.prop
		}
		if sp.is_private() || sp.is_protected() || sp.has_write() {
			lazy_ok = false
			break
		}
		mut s_prop_ty := sp.prop_type
		mut sp_ov := mem.nil_type_id
		mut sp_force_req := false
		if _unlikely_(state.override_count > 0) {
			sp_ov, sp_force_req = state.get_override_for_ex(source, tp.name_atom)
			if sp_ov != mem.nil_type_id {
				s_prop_ty = sp_ov
			}
		}
		sp_opt := sp.is_optional() && !sp_force_req
		if sp_opt && !tp.is_optional() {
			if state.error_node != mem.nil_node_id && state.error_code == 0 {
				state.error_code = 2322
				state.error_src_ty = source
				state.error_tgt_ty = target
			}
			return .false_
		}
		mut t_base_prop_ty := tp.prop_type
		if t_this_mapper != nil_mapper_id && (c.store.get_tp_var_bits(t_base_prop_ty) & 3) != 1 {
			t_base_prop_ty = c.instantiate_type(t_base_prop_ty, t_this_mapper)
		}
		mut t_prop_ty := t_base_prop_ty
		if sp_opt && strict_null && !exact_opt {
			s_prop_ty = c.get_optional_type(s_prop_ty, true)
		}
		if tp.is_optional() && strict_null && !exact_opt
			&& (sp_opt
				|| (c.store.flags(s_prop_ty) & (tf_undefined | tf_any | tf_unknown | tf_void | tf_type_variable | tf_union)) != 0
				|| c.store.kind(s_prop_ty) in [.conditional, .indexed_access]) {
			t_prop_ty = c.get_optional_type(t_prop_ty, true)
		}
		prev_chain_len_lsrc := state.error_chain.len
		pr := c.relate_types(s_prop_ty, t_prop_ty, mut state)
		if pr == .false_ {
			c.push_prop_error_chain(tp.name_atom, s_prop_ty, t_prop_ty, prev_chain_len_lsrc,
				mut state)
			return .false_
		}
		if pr == .maybe {
			lazy_res = .maybe
		}
		if exact_opt && tp.is_optional() && !sp_opt {
			sp_raw_ty := if sp_ov != mem.nil_type_id { sp_ov } else { sp.prop_type }
			if c.type_includes_undefined(sp_raw_ty)
				&& !c.type_includes_undefined(t_base_prop_ty) {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2375
					state.error_src_ty = source
					state.error_tgt_ty = target
				}
				c.push_prop_error_chain(tp.name_atom, sp_raw_ty, t_base_prop_ty,
					prev_chain_len_lsrc, mut state)
				return .false_
			}
		}
	}
	if lazy_ok {
		return lazy_res
	}
	return none
}

@[inline]
fn (c &Checker) is_static_private_id_prop(tp PropertyInfo) bool {
	return tp.is_static() && tp.is_private() && c.atom_text(tp.name_atom).starts_with('#')
}

@[noinline]
fn (mut c Checker) report_extra_fresh_obj_prop_incompat_slow(source mem.TypeId, target mem.TypeId, reported_override mem.NodeId) {
	sm := c.store.get_members(source) or { return }
	tm := c.store.get_members(target) or { return }
	exact_opt := c.exact_optional_property_types()
	strict_null := c.strict_null_checks()
	td := c.store.types.get_unchecked(u32(target))
	mut t_this_mapper := nil_mapper_id
	if td.kind == .interface {
		if t_this := c.get_this_type_if_present(target) {
			t_this_mapper = c.store.create_simple_type_mapper(t_this, target)
		}
	}
	ov_pos := c.sf.pos(reported_override)
	ov_end := c.sf.end(reported_override)
	for ti in 0 .. tm.props_len {
		tp := c.store.prop_at(tm.props_start + ti)
		sp := c.store.find_property_in_members(sm, tp.name_atom) or { continue }
		sp_dn := c.store.prop_decl_node(sp)
		if sp_dn == mem.nil_node_id || sp_dn == reported_override
			|| sp.decl_file() != c.sf.file_id || sp.is_private() || tp.is_private()
			|| sp.is_protected() || tp.is_protected()
			|| (sp.is_optional() && !tp.is_optional()) {
			continue
		}
		// Skip ancestor property whose subtree already contains reported_override.
		if ov_end > ov_pos && c.sf.pos(sp_dn) <= ov_pos && ov_end <= c.sf.end(sp_dn) {
			continue
		}
		mut s_prop_ty := sp.prop_type
		mut t_prop_ty := tp.prop_type
		if t_this_mapper != nil_mapper_id && (c.store.get_tp_var_bits(t_prop_ty) & 3) != 1 {
			t_prop_ty = c.instantiate_type(t_prop_ty, t_this_mapper)
		}
		sp_opt := sp.is_optional()
		if sp_opt && strict_null && !exact_opt {
			s_prop_ty = c.relate_get_optional_type_noinline(s_prop_ty)
		}
		if tp.is_optional() && strict_null && !exact_opt
			&& (sp_opt
				|| (c.store.flags(s_prop_ty) & (tf_undefined | tf_any | tf_unknown | tf_void | tf_type_variable | tf_union)) != 0
				|| c.store.kind(s_prop_ty) in [.conditional, .indexed_access]) {
			t_prop_ty = c.relate_get_optional_type_noinline(t_prop_ty)
		}
		if exact_opt && tp.is_optional() && !sp_opt
			&& c.type_includes_undefined(sp.prop_type)
			&& !c.type_includes_undefined(tp.prop_type) {
			continue
		}
		if s_prop_ty == t_prop_ty {
			continue
		}
		if !c.is_type_assignable_to(s_prop_ty, t_prop_ty) {
			s_err := c.get_widened_type_for_error_reporting(s_prop_ty, t_prop_ty)
			c.error_at_node(sp_dn, 2322, c.type_to_string(s_err), c.type_to_string(t_prop_ty))
		}
	}
}

@[noinline]
fn (mut c Checker) report_prop_incompat_err_slow(sd &TypeData, sp PropertyInfo, s_prop_ty mem.TypeId, t_prop_ty mem.TypeId, mut state RelationState) {
	if state.error_node != mem.nil_node_id && state.error_code == 0
		&& (sd.object_flags & of_object_literal) != 0 && sp.decl_file() == c.sf.file_id {
		if c.exact_optional_property_types() && c.type_includes_undefined(s_prop_ty)
			&& !c.type_includes_undefined(t_prop_ty) {
			return
		}
		sp_dn := c.store.prop_decl_node(sp)
		if sp_dn != mem.nil_node_id {
			mut s_err := c.get_widened_type_for_error_reporting(s_prop_ty, t_prop_ty)
			if (sd.object_flags & of_fresh_literal) != 0 && s_err == s_prop_ty && !sp.is_readonly()
				&& !c.type_contains_literal_like_for_err(t_prop_ty) {
				s_d := c.store.types.get_unchecked(u32(s_prop_ty))
				if s_d.kind == .literal {
					s_err = match s_d.literal_kind {
						.string { c.store.string_type }
						.number { c.store.number_type }
						.boolean { c.store.boolean_type }
						.big_int { c.store.big_int_type }
						else { c.store.get_widened_literal_type(s_prop_ty) }
					}
				}
			}
			state.error_code = 2322
			state.error_src_ty = s_err
			state.error_tgt_ty = t_prop_ty
			state.error_node_override = sp_dn
		}
	}
}

@[noinline]
fn (c &Checker) push_private_protected_err_slow(source mem.TypeId, target mem.TypeId, sp PropertyInfo, tp PropertyInfo, mut state RelationState) {
	if state.error_node == mem.nil_node_id || state.error_chain.len > 0 {
		return
	}
	if sp.is_private() && tp.is_private() {
		state.push_error_frame(RelErrorFrame{
			code:      2442
			prop_atom: tp.name_atom
		})
	} else if sp.is_private() || tp.is_private() {
		state.push_error_frame(RelErrorFrame{
			code:      2325
			prop_atom: tp.name_atom
			src_ty:    if sp.is_private() { source } else { target }
			tgt_ty:    if sp.is_private() { target } else { source }
		})
	} else if tp.is_protected() {
		state.push_error_frame(RelErrorFrame{
			code:      2443
			prop_atom: tp.name_atom
			src_ty:    source
			tgt_ty:    target
		})
	} else if sp.is_protected() {
		state.push_error_frame(RelErrorFrame{
			code:      2444
			prop_atom: tp.name_atom
			src_ty:    source
			tgt_ty:    target
		})
	}
}

@[noinline]
fn (c &Checker) report_prop_missing_err_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, atom mem.AtomId, is_fn_to_non_fn bool, mut state RelationState) {
	if state.error_node != mem.nil_node_id && state.error_code == 0 && !state.in_signature
		&& !is_fn_to_non_fn {
		if c.is_array_type(source) && td.kind == .tuple {
			t_min := td.tuple_min_length()
			if t_min > 0 {
				state.error_code = 2620
				state.error_args.clear()
				state.error_args << t_min.str()
				return
			}
		}
		is_s_arr_or_tup := c.is_array_type(source) || sd.kind == .tuple
		is_t_arr_or_tup := c.is_array_type(target) || td.kind == .tuple
		if is_s_arr_or_tup == is_t_arr_or_tup {
			state.error_code = 2741
			state.error_prop_atom = atom
			state.error_src_ty = source
			state.error_tgt_ty = target
		}
	}
}

@[noinline]
fn (mut c Checker) refine_missing_props_error_slow(source mem.TypeId, target mem.TypeId, first_atom mem.AtomId, mut out_args []string) u32 {
	if source == mem.nil_type_id || target == mem.nil_type_id || first_atom == mem.empty_atom_id {
		return 2741
	}
	sd0 := c.store.types.get_unchecked(u32(source))
	td0 := c.store.types.get_unchecked(u32(target))
	sd_kind := sd0.kind
	sd_flags := sd0.flags
	sd_obj_flags := sd0.object_flags
	td_kind := td0.kind
	td_flags := td0.flags
	td_obj_flags := td0.object_flags
	if (sd_flags & tf_union) != 0 || sd_kind == .union || (td_flags & tf_union) != 0
		|| td_kind == .union {
		return 2741
	}
	mut tm := unsafe { &ResolvedMembers(nil) }
	if existing_tm := c.store.get_members(target) {
		tm = existing_tm
	} else if td_kind in [.interface, .type_reference]
		|| (td_kind == .object && (td_obj_flags & of_instantiated) != 0) {
		tm = c.resolve_structured_type_members(target)
	}
	if isnil(tm) || tm.props_len <= 1 {
		return 2741
	}
	tm_props_start := tm.props_start
	tm_props_len := tm.props_len
	mut sm := unsafe { &ResolvedMembers(nil) }
	mut use_lazy_src := false
	if existing_sm := c.store.get_members(source) {
		sm = existing_sm
	} else if sd_kind in [.interface, .type_reference]
		|| (sd_kind == .object && (sd_obj_flags & of_instantiated) != 0) {
		use_lazy_src = true
	} else {
		return 2741
	}
	sm_has_fn_apparent := !isnil(sm) && (sm.call_sigs_len > 0 || sm.ctor_sigs_len > 0)
		&& c.function_sym_gid != nil_global_symbol_id
	if c.global_object_ty == mem.nil_type_id && (sd_flags & tf_object) != 0 {
		_ = c.has_global_object_prop_candidate(mem.empty_atom_id)
	}
	mut fn_rm_loaded := false
	mut fn_rm := unsafe { &ResolvedMembers(nil) }
	mut missing_names := []string{cap: 5}
	mut count := 0
	mut saw_first := false
	for ti in 0 .. tm_props_len {
		tp := c.store.prop_at(tm_props_start + ti)
		if tp.is_optional() || c.is_static_private_id_prop(tp) {
			continue
		}
		if tp.name_atom == first_atom {
			saw_first = true
			count++
			if missing_names.len < 5 {
				missing_names << c.atom_text(tp.name_atom)
			}
			continue
		}
		mut found_sp := false
		if use_lazy_src {
			lres := c.try_get_property_of_type_lazy(source, tp.name_atom)
			if lres.status == .fallback {
				unsafe {
					missing_names.free()
				}
				return 2741
			}
			found_sp = lres.status == .found
		} else {
			sm_cur := c.store.get_members(source) or {
				unsafe {
					missing_names.free()
				}
				return 2741
			}
			if _ := c.store.find_property_in_members(sm_cur, tp.name_atom) {
				found_sp = true
			}
			if !found_sp && sm_has_fn_apparent {
				if _ := c.relate_structured_fn_apparent_prop_slow(source, tp.name_atom,
					mut &fn_rm_loaded, mut &fn_rm) {
					found_sp = true
				}
			}
		}
		if !found_sp && (sd_flags & tf_object) != 0
			&& c.has_global_object_prop_candidate(tp.name_atom) {
			if _ := c.get_global_object_property(tp.name_atom) {
				if c.global_object_ty != source {
					found_sp = true
				}
			}
		}
		if !found_sp {
			count++
			if missing_names.len < 5 {
				missing_names << c.atom_text(tp.name_atom)
			}
		}
	}
	if !saw_first || count <= 1 {
		unsafe {
			missing_names.free()
		}
		return 2741
	}
	src_err := c.get_widened_type_for_error_reporting(source, target)
	src_str := c.type_to_string(src_err)
	tgt_str := c.type_to_string(target)
	if count > 5 {
		joined := missing_names[..4].join(', ')
		unsafe {
			missing_names.free()
		}
		out_args << src_str
		out_args << tgt_str
		out_args << joined
		out_args << '${count - 4}'
		return 2740
	}
	joined := missing_names.join(', ')
	unsafe {
		missing_names.free()
	}
	out_args << src_str
	out_args << tgt_str
	out_args << joined
	return 2739
}

@[noinline]
fn (mut c Checker) relate_structured_opt_target_props_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, sm &ResolvedMembers, tm &ResolvedMembers, sm_ptr &PropertyInfo, tm_ptr &PropertyInfo, s_this_mapper MapperId, t_this_mapper MapperId, exact_opt bool, strict_null bool, is_comp bool, mut state RelationState) bool {
	use_t_lin := tm.props_len < 24 && !isnil(tm_ptr)
	for si in 0 .. sm.props_len {
		mut sp_buf := PropertyInfo{}
		sp := if !isnil(sm_ptr) {
			unsafe { &sm_ptr[si] }
		} else {
			sp_buf = c.store.prop_at(sm.props_start + si)
			&sp_buf
		}
		mut found_tp := false
		mut tp_buf := PropertyInfo{}
		mut tp := unsafe { &PropertyInfo(nil) }
		if use_t_lin {
			for ti in 0 .. tm.props_len {
				cand := unsafe { &tm_ptr[ti] }
				if cand.name_atom == sp.name_atom {
					tp = cand
					found_tp = true
					break
				}
			}
		} else if t_hit := c.store.find_property_in_members(tm, sp.name_atom) {
			tp_buf = t_hit
			tp = &tp_buf
			found_tp = true
		}
		if found_tp {
			if (tp.is_private() || tp.is_protected() || sp.is_private() || sp.is_protected())
				&& !c.check_private_protected_property_compatible(sd, td, *sp, *tp) {
				c.push_private_protected_err_slow(source, target, *sp, *tp, mut state)
				return false
			}
			mut s_prop_ty := sp.prop_type
			mut sp_ov := mem.nil_type_id
			mut sp_force_req := false
			if _unlikely_(state.override_count > 0) {
				sp_ov, sp_force_req = state.get_override_for_ex(source, sp.name_atom)
				if sp_ov != mem.nil_type_id {
					s_prop_ty = sp_ov
				}
			}
			sp_opt := sp.is_optional() && !sp_force_req
			if sp_opt && !tp.is_optional() && !is_comp {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2322
					state.error_src_ty = source
					state.error_tgt_ty = target
				}
				return false
			}
			if s_this_mapper != nil_mapper_id && (c.store.get_tp_var_bits(s_prop_ty) & 3) != 1 {
				s_prop_ty = c.instantiate_type(s_prop_ty, s_this_mapper)
			}
			mut t_prop_ty := tp.prop_type
			if t_this_mapper != nil_mapper_id && (c.store.get_tp_var_bits(t_prop_ty) & 3) != 1 {
				t_prop_ty = c.instantiate_type(t_prop_ty, t_this_mapper)
			}
			if sp_opt && strict_null && !exact_opt {
				s_prop_ty = c.get_optional_type(s_prop_ty, true)
			}
			if tp.is_optional() && strict_null && !exact_opt
				&& (sp_opt
					|| (c.store.flags(s_prop_ty) & (tf_undefined | tf_any | tf_unknown | tf_void | tf_type_variable | tf_union)) != 0
					|| c.store.kind(s_prop_ty) in [.conditional, .indexed_access]) {
				t_prop_ty = c.get_optional_type(t_prop_ty, true)
			}
			prev_chain_len_opt := state.error_chain.len
			if c.relate_types(s_prop_ty, t_prop_ty, mut state) == .false_ {
				c.push_prop_error_chain(tp.name_atom, s_prop_ty, t_prop_ty, prev_chain_len_opt,
					mut state)
				c.report_prop_incompat_err_slow(sd, *sp, s_prop_ty, t_prop_ty, mut state)
				return false
			}
			if exact_opt && tp.is_optional() && !sp_opt {
				sp_raw_ty := if sp_ov != mem.nil_type_id { sp_ov } else { sp.prop_type }
				if c.type_includes_undefined(sp_raw_ty)
					&& !c.type_includes_undefined(tp.prop_type) {
					if state.error_node != mem.nil_node_id && state.error_code == 0 {
						state.error_code = 2375
						state.error_src_ty = source
						state.error_tgt_ty = target
					}
					c.push_prop_error_chain(tp.name_atom, sp_raw_ty, tp.prop_type,
						prev_chain_len_opt, mut state)
					return false
				}
			}
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) relate_structured_indices_and_sigs_slow(source mem.TypeId, sd &TypeData, sm &ResolvedMembers, tm &ResolvedMembers, mut state RelationState) Ternary {
	// 4. Index signatures relation
	for ti in 0 .. tm.indices_len {
		t_ix := c.store.index_at(tm.indices_start + ti)
		t_kt := c.store.types.get_unchecked(u32(t_ix.key_type))
		mut matched := false
		for si in 0 .. sm.indices_len {
			s_ix := c.store.index_at(sm.indices_start + si)
			s_kt := c.store.types.get_unchecked(u32(s_ix.key_type))
			if c.index_key_covers(s_ix.key_type, s_kt, t_ix.key_type, t_kt) {
				matched = true
				if c.relate_types(s_ix.value_type, t_ix.value_type, mut state) == .false_ {
					return .false_
				}
			}
		}
		if !matched {
			if state.kind != .strict_subtype && (sd.flags & tf_primitive) == 0
				&& (t_kt.flags & tf_string) != 0
				&& (c.store.flags(t_ix.value_type) & tf_any) != 0 {
				continue
			}
			is_num_key := (t_kt.flags & tf_number) != 0
			if sm.call_sigs_len > 0 || sm.ctor_sigs_len > 0 || (sd.object_flags & of_interface) != 0
				|| (sd.kind == .type_reference
					&& (c.store.types.get_unchecked(u32(sd.type0)).object_flags & of_interface) != 0)
				|| (sd.kind == .tuple && !is_num_key) {
				if state.error_node != mem.nil_node_id && state.error_code == 0 {
					state.error_code = 2329
					state.error_src_ty = t_ix.key_type
					state.error_tgt_ty = source
				}
				return .false_
			}
			is_pattern_key := t_kt.kind == .template_literal
				|| (t_kt.flags & (tf_string_literal | tf_enum_literal | tf_unique_es_symbol)) != 0
			is_sym_key := (t_kt.flags & tf_es_symbol) != 0
			for si in 0 .. sm.props_len {
				sp := c.store.prop_at(sm.props_start + si)
				if is_sym_key {
					pname := c.atom_text(sp.name_atom)
					if pname.len < 4
						|| !((pname[0] == `_` && pname.starts_with('__@'))
							|| (pname[0] == `[` && pname.starts_with('[Symbol.'))) {
						continue
					}
				} else if is_pattern_key {
					lit_ty := c.store.get_string_literal_type_atom(sp.name_atom, false)
					if !c.is_type_assignable_to(lit_ty, t_ix.key_type) {
						continue
					}
				} else if is_num_key && !is_numeric_prop_atom(c.atom_text(sp.name_atom)) {
					continue
				}
				if c.relate_types(sp.prop_type, t_ix.value_type, mut state) == .false_ {
					c.report_prop_incompat_err_slow(sd, sp, sp.prop_type, t_ix.value_type,
						mut state)
					return .false_
				}
			}
		}
	}

	// 5. Call signatures relation
	if tm.call_sigs_len > 0 {
		if sm.call_sigs_len == 0 {
			if state.error_node != mem.nil_node_id && state.error_chain.len == 0 {
				state.push_error_frame(RelErrorFrame{
					code:   2658
					src_ty: source
					sig_id: c.store.sig_list_at(tm.call_sigs_start)
				})
			}
			return .false_
		}
		for ti in 0 .. tm.call_sigs_len {
			tsig_id := c.store.sig_list_at(tm.call_sigs_start + ti)
			track_err := state.error_node != mem.nil_node_id
			chain_at_ti := if track_err { state.error_chain.len } else { 0 }
			saved_err_node := state.error_node
			mut sig_ok := false
			mut pairwise_same_target := false
			if ti < sm.call_sigs_len {
				same_idx_ssig := c.store.sig_list_at(sm.call_sigs_start + ti)
				if same_idx_ssig == tsig_id {
					sig_ok = true
				} else {
					if sm.call_sigs_len == tm.call_sigs_len && tm.call_sigs_len > 1 {
						st := c.store.get_sig(same_idx_ssig).target
						tt := c.store.get_sig(tsig_id).target
						pairwise_same_target = st != mem.nil_signature_id && st == tt
					}
					if c.relate_signatures(same_idx_ssig, tsig_id, mut state) != .false_ {
						sig_ok = true
					}
				}
			}
			if !sig_ok && pairwise_same_target && ti < sm.call_sigs_len {
				same_idx_ssig := c.store.sig_list_at(sm.call_sigs_start + ti)
				erased_t := c.erase_sig_type_params(tsig_id)
				erased_s := c.erase_sig_type_params(same_idx_ssig)
				if erased_t != tsig_id || erased_s != same_idx_ssig {
					if track_err {
						state.truncate_error_chain(chain_at_ti)
					}
					if c.relate_signatures(erased_s, erased_t, mut state) != .false_ {
						sig_ok = true
					}
				}
			}
			if !sig_ok && !pairwise_same_target {
				if track_err && ti < sm.call_sigs_len {
					state.error_node = mem.nil_node_id
				}
				for si in 0 .. sm.call_sigs_len {
					if si == ti {
						continue
					}
					ssig_id := c.store.sig_list_at(sm.call_sigs_start + si)
					if c.relate_signatures(ssig_id, tsig_id, mut state) != .false_ {
						sig_ok = true
						break
					}
					if track_err && ti >= sm.call_sigs_len && si == 0 {
						state.error_node = mem.nil_node_id
					}
				}
				state.error_node = saved_err_node
			}
			if !sig_ok && !pairwise_same_target && (sm.call_sigs_len > 1 || tm.call_sigs_len > 1) {
				erased_t := c.erase_sig_type_params(tsig_id)
				mut has_generic := erased_t != tsig_id
				if !has_generic {
					for si in 0 .. sm.call_sigs_len {
						ssig_id := c.store.sig_list_at(sm.call_sigs_start + si)
						if c.store.get_sig(ssig_id).type_params_len > 0 {
							has_generic = true
							break
						}
					}
				}
				if has_generic {
					if track_err {
						state.truncate_error_chain(chain_at_ti)
					}
					for si in 0 .. sm.call_sigs_len {
						ssig_id := c.store.sig_list_at(sm.call_sigs_start + si)
						erased_s := c.erase_sig_type_params(ssig_id)
						if track_err && si > 0 {
							state.error_node = mem.nil_node_id
						}
						if (erased_t != tsig_id || erased_s != ssig_id)
							&& c.relate_signatures(erased_s, erased_t, mut state) != .false_ {
							sig_ok = true
							break
						}
					}
					state.error_node = saved_err_node
				}
			}
			if !sig_ok {
				return .false_
			}
			if track_err {
				state.truncate_error_chain(chain_at_ti)
			}
		}
	}

	// 6. Construct signatures relation
	if tm.ctor_sigs_len > 0 {
		if sm.ctor_sigs_len == 0 {
			if state.error_node != mem.nil_node_id && state.error_chain.len == 0 {
				state.push_error_frame(RelErrorFrame{
					code:    2658
					src_ty:  source
					sig_id:  c.store.sig_list_at(tm.ctor_sigs_start)
					is_ctor: true
				})
			}
			return .false_
		}
		for ti in 0 .. tm.ctor_sigs_len {
			tsig_id := c.store.sig_list_at(tm.ctor_sigs_start + ti)
			mut sig_ok := false
			mut pairwise_same_target := false
			if ti < sm.ctor_sigs_len {
				same_idx_ssig := c.store.sig_list_at(sm.ctor_sigs_start + ti)
				if same_idx_ssig == tsig_id {
					sig_ok = true
				} else {
					if sm.ctor_sigs_len == tm.ctor_sigs_len && tm.ctor_sigs_len > 1 {
						st := c.store.get_sig(same_idx_ssig).target
						tt := c.store.get_sig(tsig_id).target
						pairwise_same_target = st != mem.nil_signature_id && st == tt
					}
					if c.relate_signatures(same_idx_ssig, tsig_id, mut state) != .false_ {
						sig_ok = true
					}
				}
			}
			if !sig_ok && pairwise_same_target && ti < sm.ctor_sigs_len {
				same_idx_ssig := c.store.sig_list_at(sm.ctor_sigs_start + ti)
				erased_t := c.erase_sig_type_params(tsig_id)
				erased_s := c.erase_sig_type_params(same_idx_ssig)
				if (erased_t != tsig_id || erased_s != same_idx_ssig)
					&& c.relate_signatures(erased_s, erased_t, mut state) != .false_ {
					sig_ok = true
				}
			}
			if !sig_ok && !pairwise_same_target {
				for si in 0 .. sm.ctor_sigs_len {
					if si == ti {
						continue
					}
					ssig_id := c.store.sig_list_at(sm.ctor_sigs_start + si)
					if c.relate_signatures(ssig_id, tsig_id, mut state) != .false_ {
						sig_ok = true
						break
					}
				}
			}
			if !sig_ok && !pairwise_same_target && (sm.ctor_sigs_len > 1 || tm.ctor_sigs_len > 1) {
				erased_t := c.erase_sig_type_params(tsig_id)
				for si in 0 .. sm.ctor_sigs_len {
					ssig_id := c.store.sig_list_at(sm.ctor_sigs_start + si)
					erased_s := c.erase_sig_type_params(ssig_id)
					if (erased_t != tsig_id || erased_s != ssig_id)
						&& c.relate_signatures(erased_s, erased_t, mut state) != .false_ {
						sig_ok = true
						break
					}
				}
			}
			if !sig_ok {
				return .false_
			}
		}
	}

	return .true_
}

@[noinline]
fn (mut c Checker) relate_structured_fn_apparent_prop_slow(source mem.TypeId, name_atom mem.AtomId, mut fn_rm_loaded &bool, mut fn_rm &&ResolvedMembers) ?PropertyInfo {
	if !unsafe { *fn_rm_loaded } {
		unsafe {
			*fn_rm_loaded = true
		}
		fn_ty := c.get_declared_type_of_symbol(c.function_sym_gid)
		if fn_ty != source && fn_ty != mem.nil_type_id {
			unsafe {
				*fn_rm = c.resolve_structured_type_members(fn_ty)
			}
		}
	}
	cur_fn_rm := unsafe { *fn_rm }
	if !isnil(cur_fn_rm) {
		return c.store.find_property_in_members(cur_fn_rm, name_atom)
	}
	return none
}

@[noinline]
fn (mut c Checker) relate_structured_prop_complex_slow(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, sp PropertyInfo, tp PropertyInfo, s_this_mapper MapperId, t_this_mapper MapperId, exact_opt bool, strict_null bool, is_comp bool, mut state RelationState) Ternary {
	if (tp.is_private() || tp.is_protected() || sp.is_private() || sp.is_protected())
		&& !c.check_private_protected_property_compatible(sd, td, sp, tp) {
		c.push_private_protected_err_slow(source, target, sp, tp, mut state)
		return .false_
	}
	mut s_prop_ty := sp.prop_type
	mut sp_ov := mem.nil_type_id
	mut sp_force_req := false
	if _unlikely_(state.override_count > 0) {
		sp_ov, sp_force_req = state.get_override_for_ex(source, sp.name_atom)
		if sp_ov != mem.nil_type_id {
			s_prop_ty = sp_ov
		}
	}
	sp_opt := sp.is_optional() && !sp_force_req
	if sp_opt && !tp.is_optional() && !is_comp {
		if state.error_node != mem.nil_node_id && state.error_code == 0 {
			state.error_code = 2322
			state.error_src_ty = source
			state.error_tgt_ty = target
		}
		return .false_
	}
	if s_this_mapper != nil_mapper_id && (c.store.get_tp_var_bits(s_prop_ty) & 3) != 1 {
		s_prop_ty = c.instantiate_type(s_prop_ty, s_this_mapper)
	}
	mut t_prop_ty := tp.prop_type
	if t_this_mapper != nil_mapper_id && (c.store.get_tp_var_bits(t_prop_ty) & 3) != 1 {
		t_prop_ty = c.instantiate_type(t_prop_ty, t_this_mapper)
	}
	if sp_opt && strict_null && !exact_opt {
		s_prop_ty = c.relate_get_optional_type_noinline(s_prop_ty)
	}
	if tp.is_optional() && strict_null && !exact_opt
		&& (sp_opt
			|| (c.store.flags(s_prop_ty) & (tf_undefined | tf_any | tf_unknown | tf_void | tf_type_variable | tf_union)) != 0
			|| c.store.kind(s_prop_ty) in [.conditional, .indexed_access]) {
		t_prop_ty = c.relate_get_optional_type_noinline(t_prop_ty)
	}
	prev_chain_len_c := state.error_chain.len
	r := c.relate_types(s_prop_ty, t_prop_ty, mut state)
	if r == .false_ {
		c.push_prop_error_chain(tp.name_atom, s_prop_ty, t_prop_ty, prev_chain_len_c,
			mut state)
		c.report_prop_incompat_err_slow(sd, sp, s_prop_ty, t_prop_ty, mut state)
		return .false_
	}
	if exact_opt && tp.is_optional() && !sp_opt {
		sp_raw_ty := if sp_ov != mem.nil_type_id { sp_ov } else { sp.prop_type }
		if c.type_includes_undefined(sp_raw_ty)
			&& !c.type_includes_undefined(tp.prop_type) {
			if state.error_node != mem.nil_node_id && state.error_code == 0 {
				state.error_code = 2375
				state.error_src_ty = source
				state.error_tgt_ty = target
			}
			c.push_prop_error_chain(tp.name_atom, sp_raw_ty, tp.prop_type, prev_chain_len_c,
				mut state)
			return .false_
		}
	}
	return r
}

@[direct_array_access; noinline]
fn (mut c Checker) relate_structured_types(source mem.TypeId, target mem.TypeId, sd &TypeData, td &TypeData, mut state RelationState) Ternary {
	if _unlikely_(c.is_global_this_type(source)) {
		return c.relate_global_this_structured_slow(source, target, mut state)
	}
	if (td.object_flags & of_single_signature_type) != 0 {
		t_sig := mem.SignatureId(td.scalar0)
		sm_t := if existing_sm := c.store.get_members(source) {
			existing_sm
		} else {
			c.resolve_structured_type_members(source)
		}
		if sm_t.call_sigs_len == 0 {
			if state.error_node != mem.nil_node_id && state.error_chain.len == 0 {
				state.push_error_frame(RelErrorFrame{
					code:   2658
					src_ty: source
					sig_id: t_sig
				})
			}
			return .false_
		}
		track_err := state.error_node != mem.nil_node_id
		chain_at_0 := if track_err { state.error_chain.len } else { 0 }
		saved_err_node := state.error_node
		for si in 0 .. sm_t.call_sigs_len {
			if track_err && si > 0 {
				state.error_node = mem.nil_node_id
			}
			if c.relate_signatures(c.store.sig_list_at(sm_t.call_sigs_start + si), t_sig,
				mut state) != .false_ {
				state.error_node = saved_err_node
				if track_err {
					state.truncate_error_chain(chain_at_0)
				}
				state.skip_weak_and_excess = false
				return .true_
			}
		}
		state.error_node = saved_err_node
		if sm_t.call_sigs_len > 1 {
			erased_t := c.erase_sig_type_params(t_sig)
			mut has_generic := erased_t != t_sig
			if !has_generic {
				for si in 0 .. sm_t.call_sigs_len {
					ssig_id := c.store.sig_list_at(sm_t.call_sigs_start + si)
					if c.store.get_sig(ssig_id).type_params_len > 0 {
						has_generic = true
						break
					}
				}
			}
			if has_generic {
				if track_err {
					state.truncate_error_chain(chain_at_0)
				}
				for si in 0 .. sm_t.call_sigs_len {
					ssig_id := c.store.sig_list_at(sm_t.call_sigs_start + si)
					erased_s := c.erase_sig_type_params(ssig_id)
					if track_err && si > 0 {
						state.error_node = mem.nil_node_id
					}
					if (erased_t != t_sig || erased_s != ssig_id)
						&& c.relate_signatures(erased_s, erased_t, mut state) != .false_ {
						state.error_node = saved_err_node
						if track_err {
							state.truncate_error_chain(chain_at_0)
						}
						state.skip_weak_and_excess = false
						return .true_
					}
				}
				state.error_node = saved_err_node
			}
		}
		return .false_
	}
	mut sm := unsafe { &ResolvedMembers(nil) }
	if existing_sm := c.store.get_members(source) {
		sm = existing_sm
	}
	mut tm := unsafe { &ResolvedMembers(nil) }
	if existing_tm := c.store.get_members(target) {
		tm = existing_tm
	}
	if isnil(tm) && state.override_count == 0 && (sd.object_flags & of_fresh_literal) == 0
		&& (sd.object_flags & of_single_signature_type) == 0
		&& (sd.flags & tf_object) != 0 && (td.flags & tf_object) != 0
		&& state.kind != .comparable
		&& !c.resolving_members.contains(u64(target)) && !c.resolving_members.contains(u64(source))
		&& (!isnil(sm) || sd.kind in [.interface, .type_reference]
			|| (sd.kind == .object && (sd.object_flags & of_instantiated) != 0
				&& sd.type0 != mem.nil_type_id && sd.scalar0 != 0)) {
		if td.kind == .type_reference && td.scalar1 > 0 && td.type0 != mem.nil_type_id
			&& (c.store.types.get_unchecked(u32(td.type0)).object_flags & of_alias_target) == 0
			&& !c.resolving_members.contains(u64(td.type0)) {
			if r_lt := c.relate_structured_lazy_target_slow(source, target, sd, td, sm,
				mut state) {
				return r_lt
			}
		}
	}
	if isnil(tm) {
		tm = c.resolve_structured_type_members(target)
	}
	if isnil(sm) && (sd.object_flags & of_single_signature_type) != 0 {
		if tm.props_len == 0 && tm.indices_len == 0 && tm.ctor_sigs_len == 0 {
			if tm.call_sigs_len == 0 {
				state.skip_weak_and_excess = false
				return .true_
			}
			if tm.call_sigs_len == 1 {
				state.skip_weak_and_excess = false
				return c.relate_signatures(mem.SignatureId(sd.scalar0), c.store.sig_list_at(tm.call_sigs_start),
					mut state)
			}
		} else if tm.ctor_sigs_len > 0 {
			return .false_
		}
	}
	if isnil(sm) && state.override_count == 0 && (sd.object_flags & of_fresh_literal) == 0
		&& (sd.flags & tf_object) != 0
		&& (sd.kind in [.interface, .type_reference]
			|| (sd.kind == .object && (sd.object_flags & of_instantiated) != 0))
		&& tm.props_len > 0 && tm.props_len <= 64
		&& tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0 && tm.indices_len == 0
		&& tm.has_required_prop {
		if r_ls := c.relate_structured_lazy_source_slow(source, target, sd, td, tm, mut state) {
			return r_ls
		}
	}
	if isnil(sm) {
		sm = c.resolve_structured_type_members(source)
	}

	// Fast path for pure function types and empty `{}` shapes
	if sm.props_len == 0 && tm.props_len == 0 && sm.ctor_sigs_len == 0 && tm.ctor_sigs_len == 0
		&& sm.indices_len == 0 && tm.indices_len == 0 {
		if tm.call_sigs_len == 1 && sm.call_sigs_len == 1 {
			state.skip_weak_and_excess = false
			return c.relate_signatures(c.store.sig_list_at(sm.call_sigs_start), c.store.sig_list_at(tm.call_sigs_start),
				mut state)
		}
		if tm.call_sigs_len == 0 && sm.call_sigs_len == 0 {
			state.skip_weak_and_excess = false
			return .true_
		}
	}

	if c.global_object_ty == mem.nil_type_id && td.symbol != nil_global_symbol_id {
		_ = c.has_global_object_prop_candidate(mem.empty_atom_id)
	}
	if target == c.global_object_ty && (sd.flags & (tf_object | tf_non_primitive)) != 0 {
		state.skip_weak_and_excess = false
		return .true_
	}

	if sm.props_len == 0 && sm.call_sigs_len == 0 && sm.ctor_sigs_len == 0
		&& !sm.has_string_index && tm.has_required_prop
		&& state.error_node == mem.nil_node_id {
		return .false_
	}
	if sm.props_len == 0 && !sm.has_string_index && !tm.has_required_prop && tm.indices_len == 0
		&& tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0 && td.kind != .mapped {
		return .true_
	}
	if state.error_node == mem.nil_node_id
		&& ((tm.call_sigs_len > 0 && sm.call_sigs_len == 0)
			|| (tm.ctor_sigs_len > 0 && sm.ctor_sigs_len == 0)) {
		return .false_
	}

	sm_ptr := c.store.props.view_ptr(sm.props_start, sm.props_len)
	tm_ptr := c.store.props.view_ptr(tm.props_start, tm.props_len)

	// 1. Weak type detection & excess property checks
	need_we := (sd.object_flags & of_fresh_literal) != 0
		|| (!tm.has_required_prop && tm.props_len > 0 && sm.props_len > 0
			&& tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0 && tm.indices_len == 0)
	if need_we {
		if state.skip_weak_and_excess {
			state.did_skip_weak_and_excess = true
		} else if !c.check_weak_and_excess_properties(source, target, sd, sm, tm, sm_ptr, tm_ptr,
			mut state) {
			return .false_
		}
	}
	state.skip_weak_and_excess = false

	// Any callable or constructable object (including class constructors) is assignable to `Function`
	if td.symbol != nil_global_symbol_id && (sm.call_sigs_len > 0 || sm.ctor_sigs_len > 0) {
		if c.function_sym_gid != nil_global_symbol_id && td.symbol == c.function_sym_gid {
			return .true_
		}
	}

	exact_opt := c.exact_optional_property_types()
	strict_null := c.strict_null_checks()

	// 3. Properties relation
	mut matched_props := 0
	is_comp := state.kind == .comparable
	mut s_this_mapper := nil_mapper_id
	mut t_this_mapper := nil_mapper_id
	if sm.props_len > 0 && tm.props_len > 0 {
		if sd.kind == .interface {
			if s_this := c.get_this_type_if_present(source) {
				s_this_mapper = c.store.create_simple_type_mapper(s_this, source)
			}
		}
		if td.kind == .interface {
			if t_this := c.get_this_type_if_present(target) {
				t_this_mapper = c.store.create_simple_type_mapper(t_this, target)
			}
		}
	}
	if !tm.has_required_prop && tm.props_len >= 16 && sm.props_len < tm.props_len {
		if !c.relate_structured_opt_target_props_slow(source, target, sd, td, sm, tm, sm_ptr,
			tm_ptr, s_this_mapper, t_this_mapper, exact_opt, strict_null, is_comp, mut state) {
			return .false_
		}
	} else {
		use_s_lin := sm.props_len < 24 && !isnil(sm_ptr)
		has_fn_apparent := (sm.call_sigs_len > 0 || sm.ctor_sigs_len > 0)
			&& c.function_sym_gid != nil_global_symbol_id
		mut fn_rm_loaded := false
		mut fn_rm := unsafe { &ResolvedMembers(nil) }
		fast_same_prop_ok := s_this_mapper == nil_mapper_id && t_this_mapper == nil_mapper_id
			&& state.override_count == 0
		if state.error_node == mem.nil_node_id && fast_same_prop_ok && tm.props_len >= 2
			&& !isnil(sm_ptr) && !isnil(tm_ptr) && tm.has_required_prop && !is_comp
			&& !sm.has_string_index && !has_fn_apparent
			&& (sm.props_len < tm.props_len || use_s_lin || tm.props_len <= 16) {
			mut p_next := u32(0)
			for pti in 0 .. tm.props_len {
				ptp := unsafe { &tm_ptr[pti] }
				if ptp.is_optional() || c.is_static_private_id_prop(*ptp) {
					continue
				}
				mut p_found := false
				if p_next < sm.props_len && unsafe { sm_ptr[p_next].name_atom == ptp.name_atom } {
					p_next++
					p_found = true
				} else if use_s_lin {
					for psi in 0 .. sm.props_len {
						if unsafe { sm_ptr[psi].name_atom == ptp.name_atom } {
							p_next = psi + 1
							p_found = true
							break
						}
					}
				} else if _ := c.store.find_property_in_members(sm, ptp.name_atom) {
					p_found = true
				}
				if !p_found && (sd.flags & tf_object) != 0
					&& c.has_global_object_prop_candidate(ptp.name_atom) {
					if _ := c.get_global_object_property(ptp.name_atom) {
						if c.global_object_ty != source {
							p_found = true
						}
					}
				}
				if !p_found {
					return .false_
				}
			}
		}
		defer_missing := (sd.object_flags & of_fresh_literal) != 0
			&& (sd.object_flags & of_object_literal) != 0
			&& state.error_node != mem.nil_node_id && state.error_code == 0
		mut deferred_missing_atom := mem.empty_atom_id
		mut deferred_is_fn_to_non_fn := false
		mut tp_buf := PropertyInfo{}
		mut sp_buf := PropertyInfo{}
		mut next_si := u32(0)
		for ti in 0 .. tm.props_len {
			tp := if !isnil(tm_ptr) {
				unsafe { &tm_ptr[ti] }
			} else {
				tp_buf = c.store.prop_at(tm.props_start + ti)
				&tp_buf
			}
			mut found_sp := false
			mut sp := unsafe { &PropertyInfo(nil) }
			if !isnil(sm_ptr) {
				if next_si < sm.props_len && unsafe { sm_ptr[next_si].name_atom == tp.name_atom } {
					sp = unsafe { &sm_ptr[next_si] }
					next_si++
					found_sp = true
				} else if ti != next_si && ti < sm.props_len
					&& unsafe { sm_ptr[ti].name_atom == tp.name_atom } {
					sp = unsafe { &sm_ptr[ti] }
					next_si = ti + 1
					found_sp = true
				}
			}
			if !found_sp {
				if use_s_lin {
					for si in 0 .. sm.props_len {
						cand := unsafe { &sm_ptr[si] }
						if cand.name_atom == tp.name_atom {
							sp = cand
							next_si = si + 1
							found_sp = true
							break
						}
					}
				} else if s_hit := c.store.find_property_in_members(sm, tp.name_atom) {
					sp_buf = s_hit
					sp = &sp_buf
					found_sp = true
				}
			}
			if !found_sp && has_fn_apparent {
				if fn_hit := c.relate_structured_fn_apparent_prop_slow(source, tp.name_atom,
					mut &fn_rm_loaded, mut &fn_rm) {
					sp_buf = fn_hit
					sp = &sp_buf
					found_sp = true
				}
			}
			if !found_sp && (sd.flags & tf_object) != 0
				&& c.has_global_object_prop_candidate(tp.name_atom) {
				if obj_hit := c.get_global_object_property(tp.name_atom) {
					if c.global_object_ty != source {
						sp_buf = obj_hit
						sp = &sp_buf
						found_sp = true
					}
				}
			}
			if found_sp {
				matched_props++
				if fast_same_prop_ok && !sp.is_optional() && !tp.is_optional() && !sp.is_private()
					&& !sp.is_protected() && !tp.is_private() && !tp.is_protected() && !exact_opt {
					if sp.prop_type == tp.prop_type {
						continue
					}
					prev_chain_len_f := state.error_chain.len
					if c.relate_types(sp.prop_type, tp.prop_type, mut state) == .false_ {
						c.push_prop_error_chain(tp.name_atom, sp.prop_type, tp.prop_type,
							prev_chain_len_f, mut state)
						c.report_prop_incompat_err_slow(sd, *sp, sp.prop_type, tp.prop_type,
							mut state)
						return .false_
					}
					continue
				}
				if c.relate_structured_prop_complex_slow(source, target, sd, td, *sp, *tp,
					s_this_mapper, t_this_mapper, exact_opt, strict_null, is_comp, mut state) == .false_ {
					return .false_
				}
			} else if !tp.is_optional() {
				if c.is_static_private_id_prop(*tp) {
					continue
				}
				is_fn_to_non_fn := sm.call_sigs_len > 0 && tm.call_sigs_len == 0
				if defer_missing {
					if deferred_missing_atom == mem.empty_atom_id {
						deferred_missing_atom = tp.name_atom
						deferred_is_fn_to_non_fn = is_fn_to_non_fn
					}
					continue
				}
				c.report_prop_missing_err_slow(source, target, sd, td, tp.name_atom,
					is_fn_to_non_fn, mut state)
				return .false_
			}
		}
		if deferred_missing_atom != mem.empty_atom_id {
			c.report_prop_missing_err_slow(source, target, sd, td, deferred_missing_atom,
				deferred_is_fn_to_non_fn, mut state)
			return .false_
		}
		if is_comp && sm.props_len > 0 && tm.props_len > 0 && matched_props == 0
			&& tm.has_required_prop && !tm.has_string_index && !sm.has_string_index
			&& tm.call_sigs_len == 0 && tm.ctor_sigs_len == 0 && tm.indices_len == 0
			&& sm.call_sigs_len == 0 && sm.ctor_sigs_len == 0 && sm.indices_len == 0 {
			return .false_
		}
	}

	if tm.indices_len == 0 && tm.ctor_sigs_len == 0 {
		if tm.call_sigs_len == 0 {
			return .true_
		}
		if tm.call_sigs_len == 1 && sm.call_sigs_len == 1 {
			ssig_id := c.store.sig_list_at(sm.call_sigs_start)
			tsig_id := c.store.sig_list_at(tm.call_sigs_start)
			if ssig_id == tsig_id || c.relate_signatures(ssig_id, tsig_id, mut state) != .false_ {
				return .true_
			}
			return .false_
		}
	}
	return c.relate_structured_indices_and_sigs_slow(source, sd, sm, tm, mut state)
}

fn (mut c Checker) erase_sig_type_params(sig_id mem.SignatureId) mem.SignatureId {
	if sig_id == mem.nil_signature_id {
		return sig_id
	}
	sig := c.store.get_sig(sig_id)
	if sig.type_params_len == 0 {
		return sig_id
	}
	n := int(sig.type_params_len)
	tps := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
	if n <= 16 {
		mut anys := [16]mem.TypeId{}
		for i in 0 .. n {
			anys[i] = c.store.any_type
		}
		mapper := c.store.create_type_mapper(tps, ptr_view(unsafe { &anys[0] }, n))
		return c.instantiate_signature(sig_id, mapper)
	}
	mut h_anys := []mem.TypeId{len: n, init: c.store.any_type}
	mapper := c.store.create_type_mapper(tps, h_anys)
	unsafe {
		h_anys.free()
	}
	return c.instantiate_signature(sig_id, mapper)
}

fn (c &Checker) has_property_named(props []PropertyInfo, name mem.AtomId) bool {
	for p in props {
		if p.name_atom == name {
			return true
		}
	}
	return false
}

fn (c &Checker) check_private_protected_property_compatible(sd &TypeData, td &TypeData, sp PropertyInfo, tp PropertyInfo) bool {
	if sp.is_private() != tp.is_private() || sp.is_protected() != tp.is_protected() {
		return false
	}
	// Must share the declaring class symbol
	if sp.decl_file() == tp.decl_file()
		&& c.store.prop_decl_node(sp) == c.store.prop_decl_node(tp) {
		return true
	}
	if tp.is_protected() && sd.symbol != nil_global_symbol_id && td.symbol != nil_global_symbol_id {
		return c.is_derived_from_symbol(sd.symbol, td.symbol)
			|| c.is_derived_from_symbol(td.symbol, sd.symbol)
	}
	return false
}

const sig_mode_none = u8(0)
const sig_mode_strict_callback = u8(1)
const sig_mode_bivariant_callback = u8(2)
const sig_mode_callback = sig_mode_strict_callback | sig_mode_bivariant_callback

fn (c &Checker) null_undef_mask(ty mem.TypeId) u8 {
	f := c.store.flags(ty)
	if (f & (tf_any | tf_unknown)) != 0 {
		return 3
	}
	mut m := u8(0)
	if (f & tf_undefined) != 0 {
		m |= 1
	}
	if (f & tf_null) != 0 {
		m |= 2
	}
	if (f & tf_union) != 0 {
		td := c.store.types.get_unchecked(u32(ty))
		for i in 0 .. td.scalar1 {
			mf := c.store.flags(c.store.type_list_at(td.scalar0 + i))
			if (mf & tf_undefined) != 0 {
				m |= 1
			}
			if (mf & tf_null) != 0 {
				m |= 2
			}
			if (mf & (tf_any | tf_unknown)) != 0 {
				return 3
			}
		}
	}
	return m
}

fn (mut c Checker) get_single_call_signature(ty mem.TypeId) mem.SignatureId {
	if ty == mem.nil_type_id {
		return mem.nil_signature_id
	}
	d := c.store.types.get_unchecked(u32(ty))
	if (d.flags & tf_object) == 0 {
		return mem.nil_signature_id
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		return mem.SignatureId(d.scalar0)
	}
	if c.store.get_members(ty) == none {
		if ((d.kind == .type_reference && d.type0 != mem.nil_type_id
			&& (c.store.types.get_unchecked(u32(d.type0)).object_flags & of_alias_target) == 0)
			|| (d.kind == .object && (d.object_flags & of_instantiated) != 0
				&& d.type0 != mem.nil_type_id && d.scalar0 != 0))
			&& !c.resolving_members.contains(u64(ty))
			&& !c.resolving_members.contains(u64(d.type0)) {
			base_rm := c.resolve_structured_type_members(d.type0)
			if base_rm.call_sigs_len != 1 || base_rm.ctor_sigs_len != 0 || base_rm.props_len != 0
				|| base_rm.has_string_index || base_rm.has_number_index || base_rm.indices_len != 0 {
				return mem.nil_signature_id
			}
		}
	}
	m := c.resolve_structured_type_members(ty)
	if m.call_sigs_len == 1 && m.ctor_sigs_len == 0 && m.props_len == 0
		&& !m.has_string_index && !m.has_number_index {
		return c.store.sig_list_at(m.call_sigs_start)
	}
	return mem.nil_signature_id
}

@[inline]
fn (mut c Checker) relate_signatures(source_id mem.SignatureId, target_id mem.SignatureId, mut state RelationState) Ternary {
	return c.relate_signatures_ex(source_id, target_id, mut state, sig_mode_none)
}

@[noinline]
fn (mut c Checker) relate_signatures_ex(source_id mem.SignatureId, target_id mem.SignatureId, mut state RelationState, sig_mode u8) Ternary {
	if source_id == target_id {
		return .true_
	}
	if c.sig_rel_depth >= 4 || (c.in_variance_probe && c.sig_rel_depth >= 2) {
		c.sig_cycle_hit = true
		return .maybe
	}
	sig_pair := ((u64(source_id) << 32) | u64(target_id)) ^ (u64(sig_mode) << 62)
	if c.sig_rel_depth > 0 && c.active_sig_rels.contains(sig_pair) {
		c.sig_cycle_hit = true
		return .maybe
	}
	can_cache := state.kind == .assignable && !state.hit_limit && !state.hit_depth_cutoff
		&& !c.in_variance_probe
	if can_cache {
		if cv := c.sig_rel_cache.get(sig_pair) {
			t_cv := unsafe { Ternary(cv) }
			if t_cv == .true_ || (t_cv == .false_ && (state.error_node == mem.nil_node_id || state.error_code != 0 || state.error_chain.len > 0 || state.depth >= 8)) {
				return t_cv
			}
		}
	}
	mut decl_key := u64(0)
	mut prev_decl_cnt := u8(0)
	if c.sig_rel_depth > 0 {
		ssig_hd := c.store.get_sig(source_id)
		tsig_hd := c.store.get_sig(target_id)
		s_decl := if ssig_hd.decl_node != mem.nil_node_id {
			(u64(u32(ssig_hd.file_id)) << 32) | u64(u32(ssig_hd.decl_node))
		} else if ssig_hd.target != mem.nil_signature_id {
			(u64(1) << 63) | u64(u32(ssig_hd.target))
		} else {
			u64(0)
		}
		t_decl := if tsig_hd.decl_node != mem.nil_node_id {
			(u64(u32(tsig_hd.file_id)) << 32) | u64(u32(tsig_hd.decl_node))
		} else if tsig_hd.target != mem.nil_signature_id {
			(u64(1) << 63) | u64(u32(tsig_hd.target))
		} else {
			u64(0)
		}
		if s_decl != 0 && t_decl != 0 {
			decl_key = (fast_mix64(s_decl ^ (t_decl * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(sig_mode) * u64(0xc2b2_ae3d_27d4_eb4f))) & u64(0x1fff_ffff_ffff_ffff)) | (u64(1) << 61)
			prev_decl_cnt = c.active_sig_rels.get_or_default(decl_key, 0)
			if prev_decl_cnt >= 2 {
				c.sig_cycle_hit = true
				return .maybe
			}
		}
	}
	maybe_len0 := state.maybe_keys.len
	prev_sig_cycle := c.sig_cycle_hit
	c.sig_cycle_hit = false
	c.active_sig_rels.set(sig_pair, 1)
	if decl_key != 0 {
		c.active_sig_rels.set(decl_key, prev_decl_cnt + 1)
	}
	c.sig_rel_depth++
	res := c.relate_signatures_worker(source_id, target_id, mut state, sig_mode)
	c.sig_rel_depth--
	if decl_key != 0 {
		if prev_decl_cnt == 0 {
			c.active_sig_rels.delete(decl_key)
		} else {
			c.active_sig_rels.set(decl_key, prev_decl_cnt)
		}
	}
	c.active_sig_rels.delete(sig_pair)
	had_sig_cycle := c.sig_cycle_hit
	c.sig_cycle_hit = prev_sig_cycle || had_sig_cycle
	if can_cache && !had_sig_cycle && res != .maybe && !state.hit_limit
		&& !state.hit_depth_cutoff && state.maybe_keys.len <= maybe_len0
		&& c.sig_rel_cache.count() < 100000 {
		c.sig_rel_cache.set(sig_pair, u8(res))
	}
	return res
}

@[noinline]
fn (mut c Checker) instantiate_signature_for_target(source_id mem.SignatureId, ssig SignatureData, target_id mem.SignatureId, tsig SignatureData, s_tp []mem.TypeId) mem.SignatureId {
	mut s_ctx, s_pooled := c.acquire_inference_context_ptr(s_tp)
	np := if ssig.params_len < tsig.params_len {
		ssig.params_len
	} else {
		tsig.params_len
	}
	for i in 0 .. np {
		sp0 := c.get_sig_param_type_raw(source_id, i)
		tp0 := c.get_sig_param_type_raw(target_id, i)
		c.infer_types(mut s_ctx, tp0, sp0, false, 0)
	}
	s_ret0 := c.get_sig_ret_type(source_id)
	t_ret0 := c.get_sig_ret_type(target_id)
	if s_ret0 != mem.nil_type_id && t_ret0 != mem.nil_type_id {
		mut has_missing := false
		for info in s_ctx.inferences {
			if info.candidates.len == 0 && info.contra_candidates.len == 0 {
				has_missing = true
				break
			}
		}
		if has_missing {
			c.infer_types(mut s_ctx, t_ret0, s_ret0, false, 0)
		}
	}
	mut mapper := nil_mapper_id
	if s_tp.len <= 8 {
		mut s_inf := [8]mem.TypeId{}
		mut inf_v := ptr_view(unsafe { &s_inf[0] }, s_tp.len)
		c.fill_inferred_types_into(mut s_ctx, mut inf_v)
		mut adj := false
		for i in 0 .. s_ctx.inferences.len {
			info := s_ctx.inferences[i]
			if info.has_constraint && info.constraint != mem.nil_type_id {
				inst_con := c.instantiate_type_with_inferences(info.constraint, s_ctx)
				if inst_con != mem.nil_type_id && !c.is_type_assignable_to(inf_v[i], inst_con) {
					inf_v[i] = inst_con
					adj = true
				}
			}
		}
		mapper = if !adj && s_ctx.mapper != nil_mapper_id {
			s_ctx.mapper
		} else {
			c.store.create_type_mapper(s_tp, inf_v)
		}
		c.release_inference_context_ptr(mut s_ctx, s_pooled)
	} else {
		mut inferred := c.get_inferred_types(mut s_ctx)
		mut adj := false
		for i in 0 .. s_ctx.inferences.len {
			info := s_ctx.inferences[i]
			if info.has_constraint && info.constraint != mem.nil_type_id {
				inst_con := c.instantiate_type_with_inferences(info.constraint, s_ctx)
				if inst_con != mem.nil_type_id && !c.is_type_assignable_to(inferred[i], inst_con) {
					inferred[i] = inst_con
					adj = true
				}
			}
		}
		mapper = if !adj && s_ctx.mapper != nil_mapper_id {
			s_ctx.mapper
		} else {
			c.store.create_type_mapper(s_tp, inferred)
		}
		c.release_inference_context_ptr(mut s_ctx, s_pooled)
		unsafe {
			inferred.free()
		}
	}
	return c.instantiate_signature_rel_noinline(source_id, mapper)
}

@[noinline]
fn (mut c Checker) relate_signatures_generic_slow(source_id mem.SignatureId, ssig &SignatureData, target_id mem.SignatureId, tsig &SignatureData, mut state RelationState, sig_mode u8) Ternary {
	s_tp := c.store.type_list_slice(ssig.type_params_start, ssig.type_params_len)
	mut eff_ssig_id := source_id
	if tsig.type_params_len == ssig.type_params_len {
		t_tp := c.store.type_list_slice(tsig.type_params_start, tsig.type_params_len)
		mapper := c.store.create_type_mapper(s_tp, t_tp)
		mut cons_ok := true
		for i in 0 .. s_tp.len {
			s_con := c.get_constraint_of_type_parameter(s_tp[i])
			if s_con != mem.nil_type_id {
				inst_con := c.instantiate_type(s_con, mapper)
				if !c.is_type_assignable_to(t_tp[i], inst_con) {
					cons_ok = false
					break
				}
			}
		}
		if cons_ok {
			cand_id := c.instantiate_signature_rel_noinline(source_id, mapper)
			cand_sig := c.store.get_sig(cand_id)
			if state.kind == .identical {
				return c.relate_signatures_body(cand_id, cand_sig, target_id, tsig,
					mut state, sig_mode)
			}
			saved_err := state.error_node
			saved_ovr := state.error_node_override
			saved_chain_len := state.error_chain.len
			state.error_node = mem.nil_node_id
			r_fast := c.relate_signatures_body(cand_id, cand_sig, target_id, tsig,
				mut state, sig_mode)
			state.error_node = saved_err
			state.error_node_override = saved_ovr
			if r_fast != .false_ {
				state.truncate_error_chain(saved_chain_len)
				return r_fast
			}
			eff_ssig_id = c.instantiate_signature_for_target(source_id, *ssig, target_id,
				*tsig, s_tp)
		} else {
			if state.kind == .identical {
				return .false_
			}
			eff_ssig_id = c.instantiate_signature_for_target(source_id, *ssig, target_id,
				*tsig, s_tp)
		}
	} else {
		if state.kind == .identical {
			return .false_
		}
		eff_ssig_id = c.instantiate_signature_for_target(source_id, *ssig, target_id,
			*tsig, s_tp)
	}
	eff_ssig := c.store.get_sig(eff_ssig_id)
	return c.relate_signatures_body(eff_ssig_id, eff_ssig, target_id, tsig, mut state,
		sig_mode)
}

@[noinline]
fn (mut c Checker) relate_signatures_worker(source_id mem.SignatureId, target_id mem.SignatureId, mut state RelationState, sig_mode u8) Ternary {
	ssig := c.store.get_sig(source_id)
	tsig := c.store.get_sig(target_id)
	// Abstract construct signature cannot satisfy concrete construct signature
	if (ssig.flags & sig_abstract) != 0 && (tsig.flags & sig_abstract) == 0 {
		if state.error_node != mem.nil_node_id && state.error_chain.len == 0 {
			state.push_error_frame(RelErrorFrame{
				code: 2517
			})
		}
		return .false_
	}
	if ssig.type_params_len > 0 {
		return c.relate_signatures_generic_slow(source_id, ssig, target_id, tsig,
			mut state, sig_mode)
	}
	return c.relate_signatures_body(source_id, ssig, target_id, tsig, mut state, sig_mode)
}

@[noinline]
fn (mut c Checker) relate_sig_rest_union_slow(eff_ssig_id mem.SignatureId, eff_ssig &SignatureData, target_id mem.SignatureId, tsig &SignatureData, strict_fn bool, sig_mode u8, mut state RelationState) bool {
	s_rest_pt := c.get_sig_param_type_raw(eff_ssig_id, eff_ssig.params_len - 1)
	t_rest_pt := c.get_sig_param_type_raw(target_id, tsig.params_len - 1)
	if (c.store.flags(s_rest_pt) & tf_union) != 0
		|| (c.store.flags(t_rest_pt) & tf_union) != 0 {
		if strict_fn || (sig_mode & sig_mode_strict_callback) != 0 {
			return c.relate_types(t_rest_pt, s_rest_pt, mut state) != .false_
		}
		return c.relate_types(t_rest_pt, s_rest_pt, mut state) != .false_
			|| c.relate_types(s_rest_pt, t_rest_pt, mut state) != .false_
	}
	return true
}

@[noinline]
fn (mut c Checker) relate_sig_cb_param_slow(s_ty mem.TypeId, t_ty mem.TypeId, strict_fn bool, mut state RelationState) ?bool {
	if c.null_undef_mask(s_ty) != c.null_undef_mask(t_ty) {
		return none
	}
	s_cb := c.get_single_call_signature(c.get_non_nullable_type(s_ty))
	if s_cb == mem.nil_signature_id || c.store.get_sig(s_cb).has_type_predicate() {
		return none
	}
	t_cb := c.get_single_call_signature(c.get_non_nullable_type(t_ty))
	if t_cb == mem.nil_signature_id || c.store.get_sig(t_cb).has_type_predicate() {
		return none
	}
	cb_mode := if strict_fn {
		sig_mode_strict_callback
	} else {
		sig_mode_bivariant_callback
	}
	return c.relate_signatures_ex(t_cb, s_cb, mut state, cb_mode) != .false_
}

@[noinline]
fn (mut c Checker) relate_signatures_body(eff_ssig_id mem.SignatureId, eff_ssig &SignatureData, target_id mem.SignatureId, tsig &SignatureData, mut state RelationState, sig_mode u8) Ternary {
	was_in_sig := state.in_signature
	state.in_signature = true

	if eff_ssig.params_len > 0 || tsig.params_len > 0 {
		// Source cannot require more parameters than target provides (unless target has rest)
		t_eff_len, t_has_rest, t_unbounded_rest := c.sig_eff_param_shape(target_id)
		s_min_args := c.get_sig_min_arg_count(eff_ssig_id)
		if s_min_args > t_eff_len && !t_unbounded_rest {
			if state.error_node != mem.nil_node_id && state.error_chain.len == 0 {
				state.push_error_frame(RelErrorFrame{
					code:          2849
					expected_args: s_min_args
					got_args:      t_eff_len
				})
			}
			state.in_signature = was_in_sig
			return .false_
		}
		if !t_unbounded_rest && tsig.params_len > 0
			&& c.store.sig_param_at(tsig.params_start + tsig.params_len - 1).is_rest {
			t_min_eff := c.sig_min_eff_param_len(target_id)
			if s_min_args > t_min_eff {
				if state.error_node != mem.nil_node_id && state.error_chain.len == 0 {
					state.push_error_frame(RelErrorFrame{
						code:          2849
						expected_args: s_min_args
						got_args:      t_min_eff
					})
				}
				state.in_signature = was_in_sig
				return .false_
			}
		}

		in_callback := (sig_mode & sig_mode_callback) != 0
		strict_fn := !in_callback && c.strict_function_types()
			&& (eff_ssig.flags & sig_is_method) == 0 && (tsig.flags & sig_is_method) == 0
		s_eff_len, s_has_rest, _ := c.sig_eff_param_shape(eff_ssig_id)

		// If both signatures end in a tuple/tuple-union rest parameter at the same index, compare rest types directly
		if eff_ssig.params_len > 0 && eff_ssig.params_len == tsig.params_len
			&& c.store.sig_param_at(eff_ssig.params_start + eff_ssig.params_len - 1).is_rest
			&& c.store.sig_param_at(tsig.params_start + tsig.params_len - 1).is_rest {
			if !c.relate_sig_rest_union_slow(eff_ssig_id, eff_ssig, target_id, tsig,
				strict_fn, sig_mode, mut state) {
				state.in_signature = was_in_sig
				return .false_
			}
		}

		// Parameter-by-parameter check
		max_p := if s_eff_len > t_eff_len {
			s_eff_len
		} else {
			t_eff_len
		}
		for i in 0 .. max_p {
			s_ty := c.get_sig_param_type_at(eff_ssig_id, i, s_has_rest)
			t_ty := c.get_sig_param_type_at(target_id, i, t_has_rest)
			if s_ty == mem.nil_type_id || t_ty == mem.nil_type_id {
				break
			}
			if !in_callback && s_ty != t_ty
				&& (c.store.flags(s_ty) & (tf_object | tf_union)) != 0
				&& (c.store.flags(t_ty) & (tf_object | tf_union)) != 0 {
				if cb_res := c.relate_sig_cb_param_slow(s_ty, t_ty, strict_fn, mut state) {
					if !cb_res {
						state.in_signature = was_in_sig
						return .false_
					}
					continue
				}
			}
			if strict_fn || (sig_mode & sig_mode_strict_callback) != 0 {
				// Contravariant: target param assignable to source param
				if c.relate_types(t_ty, s_ty, mut state) == .false_ {
					state.in_signature = was_in_sig
					return .false_
				}
			} else {
				// Bivariant: probe covariant direction silently (matching TS relater.go:1651-1657),
				// then elaborate errors on the contravariant direction so TS2849 never clobbers them.
				saved_err_node := state.error_node
				state.error_node = mem.nil_node_id
				r_cov := c.relate_types(s_ty, t_ty, mut state)
				state.error_node = saved_err_node
				if r_cov == .false_ && c.relate_types(t_ty, s_ty, mut state) == .false_ {
					state.in_signature = was_in_sig
					return .false_
				}
			}
		}
	}

	// Return type check: any return type is assignable to `void`
	t_ret := c.get_sig_ret_type(target_id)
	s_ret := c.get_sig_ret_type(eff_ssig_id)
	if t_ret != mem.nil_type_id && s_ret != mem.nil_type_id {
		if (c.store.flags(t_ret) & tf_void) != 0 {
			state.in_signature = was_in_sig
			return .true_
		}
		if (sig_mode & sig_mode_bivariant_callback) != 0 {
			saved_chain_len := state.error_chain.len
			if c.relate_types(t_ret, s_ret, mut state) == .false_ {
				state.truncate_error_chain(saved_chain_len)
				if c.relate_types(s_ret, t_ret, mut state) == .false_ {
					if state.error_node != mem.nil_node_id && state.error_chain.len == saved_chain_len {
						state.push_error_frame(RelErrorFrame{
							code:   2322
							src_ty: s_ret
							tgt_ty: t_ret
							is_ret: true
						})
					}
					state.in_signature = was_in_sig
					return .false_
				}
			}
		} else {
			saved_chain_len := state.error_chain.len
			if c.relate_types(s_ret, t_ret, mut state) == .false_ {
				if state.error_node != mem.nil_node_id && state.error_chain.len == saved_chain_len {
					state.push_error_frame(RelErrorFrame{
						code:   2322
						src_ty: s_ret
						tgt_ty: t_ret
						is_ret: true
					})
				}
				state.in_signature = was_in_sig
				return .false_
			}
		}
	}
	if tsig.has_type_predicate() {
		tpred := c.get_sig_predicate(target_id)
		if tpred.target_type != mem.nil_type_id {
			saved_pred_chain := state.error_chain.len
			if !eff_ssig.has_type_predicate() {
				if s_ret == mem.nil_type_id || (c.store.flags(s_ret) & (tf_never | tf_any)) == 0 {
					if state.error_node != mem.nil_node_id && state.error_chain.len == saved_pred_chain {
						state.push_error_frame(RelErrorFrame{
							code:   1224
							sig_id: eff_ssig_id
						})
					}
					state.in_signature = was_in_sig
					return .false_
				}
			} else {
				spred := c.get_sig_predicate(eff_ssig_id)
				if spred.target_type != mem.nil_type_id
					&& c.relate_types(spred.target_type, tpred.target_type, mut state) == .false_ {
					if state.error_node != mem.nil_node_id {
						state.push_error_frame(RelErrorFrame{
							code:   2322
							src_ty: spred.target_type
							tgt_ty: tpred.target_type
						})
						state.push_error_frame(RelErrorFrame{
							code:   1226
							src_ty: mem.TypeId(eff_ssig_id)
							tgt_ty: mem.TypeId(target_id)
						})
					}
					state.in_signature = was_in_sig
					return .false_
				}
			}
		}
	}
	state.in_signature = was_in_sig
	return .true_
}

@[noinline]
fn (mut c Checker) sig_min_eff_param_len(sig_id mem.SignatureId) u32 {
	sig := c.store.get_sig(sig_id)
	if sig.params_len == 0 {
		return 0
	}
	last_p := c.store.sig_param_at(sig.params_start + sig.params_len - 1)
	if !last_p.is_rest {
		return sig.params_len
	}
	last_pt := c.get_sig_param_type_raw(sig_id, sig.params_len - 1)
	k := c.store.kind(last_pt)
	if k == .tuple {
		return sig.params_len - 1 + c.store.types.get_unchecked(u32(last_pt)).scalar1
	}
	if k == .union {
		ud := c.store.types.get_unchecked(u32(last_pt))
		mut min_l := u32(0xffff_ffff)
		for i in 0 .. ud.scalar1 {
			m := c.store.type_list_at(ud.scalar0 + i)
			if c.store.kind(m) == .tuple {
				ml := c.store.types.get_unchecked(u32(m)).scalar1
				if ml < min_l {
					min_l = ml
				}
			} else {
				return sig.params_len - 1
			}
		}
		if min_l != u32(0xffff_ffff) {
			return sig.params_len - 1 + min_l
		}
	}
	return sig.params_len - 1
}

@[noinline]
fn (mut c Checker) sig_eff_param_shape(sig_id mem.SignatureId) (u32, bool, bool) {
	sig := c.store.get_sig(sig_id)
	if sig.params_len == 0 {
		return 0, false, false
	}
	last_p := c.store.sig_param_at(sig.params_start + sig.params_len - 1)
	if !last_p.is_rest {
		return sig.params_len, false, false
	}
	last_pt := c.get_sig_param_type_raw(sig_id, sig.params_len - 1)
	lk := c.store.kind(last_pt)
	if lk == .tuple {
		td := c.store.types.get_unchecked(u32(last_pt))
		mut unbounded := false
		if td.scalar1 > 0 {
			lte := c.store.tuple_elem_at(td.scalar0 + td.scalar1 - 1)
			unbounded = lte.is_rest || lte.flags == elem_variadic
		}
		return sig.params_len - 1 + td.scalar1, true, unbounded
	}
	if lk == .union {
		ud := c.store.types.get_unchecked(u32(last_pt))
		mut all_tuples := ud.scalar1 > 0
		mut max_len := u32(0)
		mut unbounded := false
		for i in 0 .. ud.scalar1 {
			m := c.store.type_list_at(ud.scalar0 + i)
			if c.store.kind(m) != .tuple {
				all_tuples = false
				break
			}
			md := c.store.types.get_unchecked(u32(m))
			if md.scalar1 > max_len {
				max_len = md.scalar1
			}
			if md.scalar1 > 0 {
				lte := c.store.tuple_elem_at(md.scalar0 + md.scalar1 - 1)
				if lte.is_rest || lte.flags == elem_variadic {
					unbounded = true
				}
			}
		}
		if all_tuples {
			return sig.params_len - 1 + max_len, true, unbounded
		}
	}
	return sig.params_len, true, true
}

@[noinline]
fn (mut c Checker) get_sig_param_type_at(sig_id mem.SignatureId, idx u32, has_rest bool) mem.TypeId {
	sig := c.store.get_sig(sig_id)
	if sig.params_len == 0 {
		return mem.nil_type_id
	}
	last_idx := sig.params_len - 1
	if idx < last_idx || (idx == last_idx && !c.store.sig_param_at(sig.params_start + last_idx).is_rest) {
		p := c.store.sig_param_at(sig.params_start + idx)
		mut pt := c.get_sig_param_type_raw(sig_id, idx)
		if p.is_optional && c.strict_null_checks() {
			pt = c.get_optional_type(pt, true)
		}
		return pt
	}
	if !has_rest && !c.store.sig_param_at(sig.params_start + last_idx).is_rest {
		return mem.nil_type_id
	}
	last_pt := c.get_sig_param_type_raw(sig_id, last_idx)
	lk := c.store.kind(last_pt)
	if lk == .tuple {
		td := c.store.types.get_unchecked(u32(last_pt))
		ei := idx - last_idx
		if ei < td.scalar1 {
			te := c.store.tuple_elem_at(td.scalar0 + ei)
			if te.is_rest || te.flags == elem_variadic {
				return if c.is_array_type(te.element_type) {
					c.get_element_type_of_array_type(te.element_type)
				} else {
					te.element_type
				}
			}
			return te.element_type
		}
		if td.scalar1 > 0 {
			lte := c.store.tuple_elem_at(td.scalar0 + td.scalar1 - 1)
			if lte.is_rest || lte.flags == elem_variadic {
				return if c.is_array_type(lte.element_type) {
					c.get_element_type_of_array_type(lte.element_type)
				} else {
					lte.element_type
				}
			}
		}
		return mem.nil_type_id
	}
	if lk == .union {
		ud := c.store.types.get_unchecked(u32(last_pt))
		ei := idx - last_idx
		mut all_tuples := ud.scalar1 > 0
		mut elem_buf := [8]mem.TypeId{}
		mut elem_tys := if ud.scalar1 <= 8 {
			empty_view[mem.TypeId]()
		} else {
			[]mem.TypeId{cap: int(ud.scalar1)}
		}
		mut elem_n := 0
		for i in 0 .. ud.scalar1 {
			m := c.store.type_list_at(ud.scalar0 + i)
			if c.store.kind(m) != .tuple {
				all_tuples = false
				break
			}
			md := c.store.types.get_unchecked(u32(m))
			mut resolved_et := mem.nil_type_id
			if ei < md.scalar1 {
				te := c.store.tuple_elem_at(md.scalar0 + ei)
				resolved_et = if (te.is_rest || te.flags == elem_variadic)
					&& c.is_array_type(te.element_type) {
					c.get_element_type_of_array_type(te.element_type)
				} else {
					te.element_type
				}
			} else if md.scalar1 > 0 {
				lte := c.store.tuple_elem_at(md.scalar0 + md.scalar1 - 1)
				if lte.is_rest || lte.flags == elem_variadic {
					resolved_et = if c.is_array_type(lte.element_type) {
						c.get_element_type_of_array_type(lte.element_type)
					} else {
						lte.element_type
					}
				}
			}
			if resolved_et != mem.nil_type_id {
				if ud.scalar1 <= 8 {
					elem_buf[elem_n] = resolved_et
					elem_n++
				} else {
					elem_tys << resolved_et
				}
			}
		}
		if all_tuples {
			if ud.scalar1 <= 8 {
				if elem_n == 0 {
					return mem.nil_type_id
				}
				return if elem_n == 1 {
					elem_buf[0]
				} else {
					c.get_union_type(ptr_view(unsafe { &elem_buf[0] }, elem_n))
				}
			}
			if elem_tys.len == 0 {
				unsafe {
					elem_tys.free()
				}
				return mem.nil_type_id
			}
			res_ut := if elem_tys.len == 1 {
				elem_tys[0]
			} else {
				c.get_union_type(elem_tys)
			}
			unsafe {
				elem_tys.free()
			}
			return res_ut
		}
		if ud.scalar1 > 8 {
			unsafe {
				elem_tys.free()
			}
		}
	}
	return c.get_element_type_of_array_type(last_pt)
}

fn (c &Checker) get_param_type_at(params []SignatureParam, idx int, has_rest bool) mem.TypeId {
	if idx < params.len {
		p := params[idx]
		if p.is_rest {
			return c.get_element_type_of_array_type(p.param_type)
		}
		return p.param_type
	}
	if has_rest && params.len > 0 {
		last := params[params.len - 1]
		return c.get_element_type_of_array_type(last.param_type)
	}
	return mem.nil_type_id
}

fn (mut c Checker) index_key_covers(s_key mem.TypeId, s_kt &TypeData, t_key mem.TypeId, t_kt &TypeData) bool {
	if s_key == t_key {
		return true
	}
	if t_kt.kind == .union {
		for ui in 0 .. t_kt.scalar1 {
			um := c.store.type_list_at(t_kt.scalar0 + ui)
			if !c.index_key_covers(s_key, s_kt, um, c.store.types.get_unchecked(u32(um))) {
				return false
			}
		}
		return t_kt.scalar1 > 0
	}
	if s_kt.kind == .union {
		for ui in 0 .. s_kt.scalar1 {
			um := c.store.type_list_at(s_kt.scalar0 + ui)
			if c.index_key_covers(um, c.store.types.get_unchecked(u32(um)), t_key, t_kt) {
				return true
			}
		}
		return false
	}
	if (s_kt.flags & tf_string) != 0
		&& ((t_kt.flags & (tf_string | tf_number | tf_string_literal | tf_number_literal | tf_enum | tf_enum_literal)) != 0
			|| t_kt.kind == .template_literal) {
		return true
	}
	if (s_kt.flags & tf_number) != 0
		&& (t_kt.flags & (tf_number | tf_number_literal)) != 0 {
		return true
	}
	if (s_kt.flags & tf_es_symbol) != 0
		&& (t_kt.flags & (tf_es_symbol | tf_unique_es_symbol)) != 0 {
		return true
	}
	if s_kt.kind == .template_literal
		&& (t_kt.kind == .template_literal || (t_kt.flags & tf_string_literal) != 0) {
		return c.is_type_assignable_to(t_key, s_key)
	}
	if (t_kt.flags & (tf_string_literal | tf_enum_literal | tf_unique_es_symbol)) != 0 {
		return c.is_type_assignable_to(t_key, s_key)
	}
	return false
}
