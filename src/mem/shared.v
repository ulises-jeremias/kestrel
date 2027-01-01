module mem

import simd
import sync
import sync.stdatomic

#include "@VMODROOT/src/mem/atomics.h"

@[noalloc]
fn C.kestrel_atomic_load_acq_u64(p &u64) u64

@[noalloc]
fn C.kestrel_atomic_load_acq_u32(p &u32) u32

@[noalloc]
fn C.kestrel_atomic_load_rlx_u64(p &u64) u64

@[noalloc]
fn C.kestrel_atomic_store_rel_u64(p &u64, v u64)

@[noalloc]
fn C.kestrel_atomic_store_rlx_u64(p &u64, v u64)

@[noalloc]
fn C.kestrel_atomic_cas_acq_rel_u64(p &u64, expected u64, desired u64) bool

@[noalloc]
fn C.kestrel_atomic_cas_acq_rel_u32(p &u32, expected u32, desired u32) bool

@[noalloc]
fn C.kestrel_atomic_fetch_add_rlx_u64(p &u64, delta u64) u64

@[noalloc]
fn C.kestrel_atomic_load_rlx_i32(p &i32) i32

@[noalloc]
fn C.kestrel_atomic_store_rlx_i32(p &i32, v i32)

@[noalloc]
fn C.kestrel_atomic_fetch_sub_rlx_i32(p &i32, delta i32) i32

@[noalloc]
fn C.kestrel_spin_lock(p &u32)

@[noalloc]
fn C.kestrel_spin_unlock(p &u32)

@[noalloc]
fn C.kestrel_cpu_pause()

struct C.KestrelEbrState {}

fn C.kestrel_ebr_alloc_state() &C.KestrelEbrState

@[noalloc]
fn C.kestrel_ebr_enter(st &C.KestrelEbrState) bool

@[noalloc]
fn C.kestrel_ebr_exit()

@[noalloc]
fn C.kestrel_ebr_current_epoch(st &C.KestrelEbrState) u64

@[noalloc]
fn C.kestrel_ebr_quiesce(st &C.KestrelEbrState, out_cur_epoch &u64) u64

@[noalloc]
fn C.kestrel_ebr_is_pinned() bool

@[noalloc]
fn C.kestrel_ebr_is_supported() bool

const g_ebr_state = unsafe { C.kestrel_ebr_alloc_state() }

@[inline; noalloc]
pub fn ebr_is_pinned() bool {
	return C.kestrel_ebr_is_pinned()
}

@[inline; noalloc]
pub fn ebr_is_supported() bool {
	return C.kestrel_ebr_is_supported()
}

@[noalloc; noinline]
fn ebr_enter_slow() {
	C.kestrel_ebr_enter(g_ebr_state)
}

@[noalloc; noinline]
fn ebr_exit_slow() {
	C.kestrel_ebr_exit()
}

@[inline; noalloc]
fn ebr_enter() {
	C.kestrel_ebr_enter(g_ebr_state)
}

@[inline; noalloc]
fn ebr_exit() {
	C.kestrel_ebr_exit()
}

@[inline; noalloc]
pub fn ebr_enter_scope() {
	C.kestrel_ebr_enter(g_ebr_state)
}

@[inline; noalloc]
pub fn ebr_exit_scope() {
	C.kestrel_ebr_exit()
}

@[inline; noalloc]
fn ebr_current_epoch() u64 {
	return C.kestrel_ebr_current_epoch(g_ebr_state)
}

@[inline; noalloc]
pub fn atomic_load_acq_u64(p &u64) u64 {
	return C.kestrel_atomic_load_acq_u64(p)
}

@[inline; noalloc]
pub fn cpu_pause() {
	C.kestrel_cpu_pause()
}

@[inline; noalloc]
pub fn atomic_load_acq_u32(p &u32) u32 {
	return C.kestrel_atomic_load_acq_u32(p)
}

@[inline; noalloc]
pub fn atomic_load_rlx_u64(p &u64) u64 {
	return C.kestrel_atomic_load_rlx_u64(p)
}

@[inline; noalloc]
pub fn atomic_store_rel_u64(p &u64, v u64) {
	C.kestrel_atomic_store_rel_u64(p, v)
}

@[inline; noalloc]
pub fn atomic_store_rlx_u64(p &u64, v u64) {
	C.kestrel_atomic_store_rlx_u64(p, v)
}

@[inline; noalloc]
pub fn atomic_cas_acq_rel_u64(p &u64, expected u64, desired u64) bool {
	return C.kestrel_atomic_cas_acq_rel_u64(p, expected, desired)
}

@[inline; noalloc]
pub fn atomic_cas_acq_rel_u32(p &u32, expected u32, desired u32) bool {
	return C.kestrel_atomic_cas_acq_rel_u32(p, expected, desired)
}

@[inline; noalloc]
pub fn atomic_fetch_add_rlx_u64(p &u64, delta u64) u64 {
	return C.kestrel_atomic_fetch_add_rlx_u64(p, delta)
}

@[inline; noalloc]
pub fn atomic_add_acq_rel_u64(p &u64, delta u64) u64 {
	return stdatomic.add_u64(unsafe { p }, int(delta))
}

@[inline; noalloc]
pub fn atomic_sub_acq_rel_u64(p &u64, delta u64) u64 {
	mut cur := atomic_load_acq_u64(p)
	for {
		next := cur - delta
		if atomic_cas_acq_rel_u64(p, cur, next) {
			return next
		}
		cur = atomic_load_acq_u64(p)
	}
	return 0
}

@[inline; noalloc]
pub fn atomic_swap_acq_rel_u64(p &u64, val u64) u64 {
	mut cur := atomic_load_acq_u64(p)
	for !atomic_cas_acq_rel_u64(p, cur, val) {
		cur = atomic_load_acq_u64(p)
	}
	return cur
}

@[inline; noalloc]
pub fn atomic_fetch_or_acq_rel_u64(p &u64, bits u64) u64 {
	mut cur := atomic_load_acq_u64(p)
	for {
		if (cur & bits) == bits {
			return cur
		}
		if atomic_cas_acq_rel_u64(p, cur, cur | bits) {
			return cur
		}
		cur = atomic_load_acq_u64(p)
	}
	return cur
}

@[inline; noalloc]
pub fn atomic_load_rlx_i32(p &i32) i32 {
	return C.kestrel_atomic_load_rlx_i32(p)
}

@[inline; noalloc]
pub fn atomic_store_rlx_i32(p &i32, v i32) {
	C.kestrel_atomic_store_rlx_i32(p, v)
}

@[inline; noalloc]
pub fn atomic_fetch_sub_rlx_i32(p &i32, delta i32) i32 {
	return C.kestrel_atomic_fetch_sub_rlx_i32(p, delta)
}

@[inline; noalloc]
pub fn spin_lock(p &u32) {
	C.kestrel_spin_lock(p)
}

@[inline; noalloc]
pub fn spin_unlock(p &u32) {
	C.kestrel_spin_unlock(p)
}

// ============================================================================
// CancelToken: Lock-free cooperative cancellation token
// ============================================================================

@[noinit]
pub struct CancelToken {
mut:
	flag u64
}

// new_cancel_token allocates an uncancelled atomic CancelToken.
@[must_use]
pub fn new_cancel_token() &CancelToken {
	return &CancelToken{
		flag: 0
	}
}

// cancel signals cooperative cancellation to all observing workers.
@[inline]
pub fn (mut c CancelToken) cancel() {
	atomic_store_rel_u64(&c.flag, 1)
}

// is_cancelled returns true if cancellation has been requested.
@[inline; must_use; noalloc]
pub fn (c &CancelToken) is_cancelled() bool {
	return _unlikely_(atomic_load_rlx_u64(&c.flag) != 0)
}

// reset clears the cancellation flag back to false.
@[inline]
pub fn (mut c CancelToken) reset() {
	atomic_store_rlx_u64(&c.flag, 0)
}

// ============================================================================
// SharedHandleSet: 64-shard lock-free-read / CAS-insert packed u64 set
// Backed by unmanaged C.calloc (alloc_noscan_array) so Boehm GC never traces slots.
// Packed slot encoding:
//   0                 -> empty
//   (1 << 32)         -> FROZEN (shard is growing/shrinking; low32 == 0)
//   (2 << 32)         -> END (guard past tail; low32 == 0)
//   (hash<<32) | id   -> valid entry (id != 0, so low32 != 0)
// Epoch-free lifetime: superseded shard arrays stay live until free(), eliminating
// per-lookup pin/unpin atomic barriers.
// ============================================================================

const shared_shard_bits = 6
const shared_shards = 1 << shared_shard_bits // 64
const shared_shard_mask = shared_shards - 1
const shared_tail_slots = 32
const shared_max_gens = 16

const set_slot_frozen = u64(1) << 32
const set_slot_end = u64(2) << 32

const spread_mix = u64(0xd6e8_feb8_6659_fd93)

@[ignore_overflow; inline; noalloc]
fn mix_hash32(hash u32) u32 {
	x := u64(hash ^ (hash >> 15)) * spread_mix
	return u32(x >> 32)
}

@[ignore_overflow; inline; noalloc]
fn mix_pair64(key u64) u32 {
	h := (key ^ (key >> 27)) * u64(0x94d0_49bb_1331_11eb)
	return u32(h ^ (h >> 32))
}

@[inline; noalloc]
fn shared_shard_of(mixed u32) int {
	return int(mixed >> (32 - shared_shard_bits)) & shared_shard_mask
}

struct SharedSetArray {
mut:
	max_load u64
	total    int // homes + shared_tail_slots
	mask     u32
	homes    u32
	pad0     u64
}

@[inline; noalloc]
fn (a &SharedSetArray) slots_ptr() &u64 {
	return unsafe { &u64(&u8(a) + 32) }
}

@[inline; noalloc]
fn shared_tail_for(homes u32) int {
	if homes <= 16 {
		return 16
	}
	if homes <= 32 {
		return 24
	}
	return shared_tail_slots
}

fn new_shared_set_array(homes u32) &SharedSetArray {
	total := int(homes) + shared_tail_for(homes)
	total_bytes := uint(32) + uint(total + 1) * uint(sizeof(u64))
	raw := alloc_noscan_zero(total_bytes)
	mut arr := unsafe { &SharedSetArray(raw) }
	arr.max_load = u64(homes - (homes >> 2)) // 75% load bound
	arr.total = total
	arr.mask = homes - 1
	arr.homes = homes
	unsafe {
		arr.slots_ptr()[total] = set_slot_end
	}
	return arr
}

@[noinline]
fn wait_set_gen_slow(gen_ptr &u64, old_gen u64) u64 {
	mut g2 := atomic_load_acq_u64(gen_ptr)
	for g2 == old_gen {
		g2 = atomic_load_acq_u64(gen_ptr)
	}
	return g2
}

@[noinline]
fn wait_pair_cell_slow(cell_ptr &u64) u32 {
	mut cell := atomic_load_acq_u64(cell_ptr)
	for (cell & pair_present) == 0 {
		cell = atomic_load_acq_u64(cell_ptr)
	}
	return u32(cell)
}

struct SharedSetShardCold {
mut:
	retired_count        int
	retired_arrays       [16]&SharedSetArray
	retired_epochs       [16]u64
	retired_extra        []&SharedSetArray
	retired_extra_epochs []u64
}

@[aligned: 64]
struct SharedSetShard {
mut:
	gen     u64
	room    i32
	pad0    i32
	arrs    [16]&SharedSetArray // arrs[0..5] share cache line 0 with gen & room
	cold    &SharedSetShardCold = unsafe { nil }
	grow_mu sync.Mutex
}

@[noinit]
pub struct SharedHandleSet {
mut:
	base_block      voidptr = unsafe { nil }
	retired_pending u64
	reclaiming      u64
	shards          [64]SharedSetShard
}

fn new_shared_handle_set_init(homes u32) &SharedHandleSet {
	total := int(homes) + shared_tail_for(homes)
	arr_bytes := uint(32) + uint(total + 1) * uint(sizeof(u64))
	stride := (arr_bytes + 63) & ~uint(63)
	total_bytes := uint(shared_shards) * stride
	base_block := alloc_noscan_zero(total_bytes)
	mut s := &SharedHandleSet{
		base_block: base_block
	}
	max_load := u64(homes - (homes >> 2))
	mask := homes - 1
	for i in 0 .. shared_shards {
		mut arr0 := unsafe { &SharedSetArray(&u8(base_block) + uint(i) * stride) }
		arr0.max_load = max_load
		arr0.total = total
		arr0.mask = mask
		arr0.homes = homes
		unsafe {
			arr0.slots_ptr()[total] = set_slot_end
		}
		s.shards[i].arrs[0] = arr0
		s.shards[i].pad0 = 1
		atomic_store_rlx_i32(&s.shards[i].room, i32(max_load))
		atomic_store_rel_u64(&s.shards[i].gen, 0)
	}
	return s
}

// new_shared_handle_set creates a 64-shard concurrent handle set sized for `initial_homes_per_shard`.
@[must_use]
pub fn new_shared_handle_set(initial_homes_per_shard int) &SharedHandleSet {
	mut homes := u32(64)
	for int(homes) < initial_homes_per_shard {
		homes <<= 1
	}
	return new_shared_handle_set_init(homes)
}

// new_shared_handle_set_with_cap creates a 64-shard concurrent handle set starting as small as 16 homes/shard.
@[must_use]
pub fn new_shared_handle_set_with_cap(initial_shard_cap int) &SharedHandleSet {
	mut homes := u32(16)
	for int(homes) < initial_shard_cap {
		homes <<= 1
	}
	return new_shared_handle_set_init(homes)
}

// new_shared_handle_set_total creates a 64-shard concurrent handle set sized for `total_cap`
// entries across all 64 shards (dividing `total_cap` by 64, min 16 homes/shard).
@[must_use]
pub fn new_shared_handle_set_total(total_cap int) &SharedHandleSet {
	per_shard := if total_cap <= 0 {
		16
	} else {
		(total_cap + shared_shards - 1) >> shared_shard_bits
	}
	return new_shared_handle_set_with_cap(per_shard)
}

fn migrate_set_shard_locked(mut s SharedHandleSet, mut sh SharedSetShard, cur_gen u64, target_homes u32) {
	if int(cur_gen + 1) >= shared_max_gens {
		panic('SharedHandleSet exceeded maximum generation count')
	}
	old_arr := sh.arrs[cur_gen]
	mut new_homes := if target_homes >= 16 { target_homes } else { old_arr.homes * 2 }
	mut new_arr := new_shared_set_array(new_homes)
	old_slots := old_arr.slots_ptr()
	mut new_slots := new_arr.slots_ptr()

	// Freeze every empty slot in old_arr and copy active entries to new_arr
	old_total := old_arr.total
	mut copied := i32(0)
	for i in 0 .. old_total {
		for {
			cur := atomic_load_acq_u64(unsafe { &old_slots[i] })
			if cur == 0 {
				if atomic_cas_acq_rel_u64(unsafe { &old_slots[i] }, 0, set_slot_frozen) {
					break
				}
				continue
			}
			if cur == set_slot_frozen || cur == set_slot_end {
				break
			}
			copied++
			h := u32(cur >> 32)
			m := mix_hash32(h)
			mut dst := int(m & new_arr.mask)
			for unsafe { new_slots[dst] } != 0 && unsafe { new_slots[dst] } != set_slot_end {
				dst++
			}
			if unsafe { new_slots[dst] } == set_slot_end {
				free_noscan(new_arr)
				new_homes *= 2
				new_arr = new_shared_set_array(new_homes)
				new_slots = new_arr.slots_ptr()
				for j in 0 .. i {
					prev := atomic_load_acq_u64(unsafe { &old_slots[j] })
					if u32(prev) != 0 {
						pm := mix_hash32(u32(prev >> 32))
						mut pdst := int(pm & new_arr.mask)
						for unsafe { new_slots[pdst] } != 0 {
							pdst++
						}
						unsafe {
							new_slots[pdst] = prev
						}
					}
				}
				dst = int(m & new_arr.mask)
				for unsafe { new_slots[dst] } != 0 {
					dst++
				}
			}
			unsafe {
				new_slots[dst] = cur
			}
			break
		}
	}

	next_gen := cur_gen + 1
	sh.arrs[next_gen] = new_arr
	rem_room := i32(new_arr.max_load) - copied
	atomic_store_rlx_i32(&sh.room, if rem_room > 0 { rem_room } else { i32(0) })
	atomic_store_rel_u64(&sh.gen, next_gen)
	if cur_gen > 0 || sh.pad0 == 0 {
		retire_ep := ebr_current_epoch()
		if isnil(sh.cold) {
			$if gcboehm ? {
				new_cold := &SharedSetShardCold{}
				atomic_store_rel_u64(unsafe { &u64(&sh.cold) }, u64(voidptr(new_cold)))
			} $else {
				new_cold := alloc_noscan_item[SharedSetShardCold]()
				atomic_store_rel_u64(unsafe { &u64(&sh.cold) }, u64(voidptr(new_cold)))
			}
		}
		mut cold := sh.cold
		if cold.retired_count < shared_max_gens {
			cold.retired_arrays[cold.retired_count] = old_arr
			cold.retired_epochs[cold.retired_count] = retire_ep
			cold.retired_count++
		} else {
			cold.retired_extra << old_arr
			cold.retired_extra_epochs << retire_ep
		}
		atomic_fetch_add_rlx_u64(&s.retired_pending, 1)
	}
}

@[noinline]
fn (mut s SharedHandleSet) grow_shard(shard_idx int, expected_gen u64) {
	pin_compact_arena()
	mut sh := unsafe { &s.shards[shard_idx] }
	if atomic_load_acq_u64(&sh.gen) != expected_gen {
		return
	}
	sh.grow_mu.lock()
	cur_gen := atomic_load_acq_u64(&sh.gen)
	if cur_gen != expected_gen {
		sh.grow_mu.unlock()
		return
	}
	migrate_set_shard_locked(mut s, mut sh, cur_gen, 0)
	sh.grow_mu.unlock()
}

// contains checks lock-free whether `(hash, id)` is present in the set.
@[inline]
pub fn (s &SharedHandleSet) contains(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := s.contains_inner(hash, id)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (s &SharedHandleSet) contains_ebr_held(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	return s.contains_inner(hash, id)
}

@[direct_array_access]
fn (s &SharedHandleSet) contains_inner(hash u32, id u32) bool {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	target := (u64(hash) << 32) | u64(id)
	mut g := atomic_load_acq_u64(&sh.gen)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		slots := arr.slots_ptr()
		mut idx := int(m & arr.mask)
		for {
			cur := atomic_load_acq_u64(unsafe { &slots[idx] })
			if _unlikely_(u32(cur) == 0) {
				if cur == set_slot_frozen {
					g = wait_set_gen_slow(&sh.gen, g)
					break
				}
				return false
			}
			if cur == target {
				return true
			}
			idx++
			if (idx & 7) == 0 {
				C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
			}
		}
	}
	return false
}

// find performs a lock-free lookup matching hash and eq(existing_id). Returns 0 if absent.
@[inline]
pub fn (s &SharedHandleSet) find(hash u32, eq fn (u32) bool) u32 {
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := s.find_inner(hash, eq)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (s &SharedHandleSet) find_ebr_held(hash u32, eq fn (u32) bool) u32 {
	return s.find_inner(hash, eq)
}

@[direct_array_access]
fn (s &SharedHandleSet) find_inner(hash u32, eq fn (u32) bool) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	mut g := atomic_load_acq_u64(&sh.gen)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		slots := arr.slots_ptr()
		mut idx := int(m & arr.mask)
		for {
			cur := atomic_load_acq_u64(unsafe { &slots[idx] })
			existing := u32(cur)
			if _unlikely_(existing == 0) {
				if cur == set_slot_frozen {
					g = wait_set_gen_slow(&sh.gen, g)
					break
				}
				return 0
			}
			if u32(cur >> 32) == hash && eq(existing) {
				return existing
			}
			idx++
			if (idx & 7) == 0 {
				C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
			}
		}
	}
	return 0
}

// find_ctx performs a zero-allocation lock-free lookup using a caller context pointer.
@[inline]
pub fn (s &SharedHandleSet) find_ctx(hash u32, ctx voidptr, eq fn (voidptr, u32) bool) u32 {
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := s.find_ctx_inner(hash, ctx, eq)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (s &SharedHandleSet) find_ctx_ebr_held(hash u32, ctx voidptr, eq fn (voidptr, u32) bool) u32 {
	return s.find_ctx_inner(hash, ctx, eq)
}

@[direct_array_access]
fn (s &SharedHandleSet) find_ctx_inner(hash u32, ctx voidptr, eq fn (voidptr, u32) bool) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	target_h := simd.splat_u32x4(hash)
	zero4 := simd.U32x4{}
	mut g := atomic_load_acq_u64(&sh.gen)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		slots := arr.slots_ptr()
		total := arr.total
		mut idx := int(m & arr.mask)
		// Fast scalar probe on home slot (common 1-probe hit/empty path avoids 3 extra loads).
		c_home := atomic_load_acq_u64(unsafe { &slots[idx] })
		e_home := u32(c_home)
		if _unlikely_(e_home == 0) {
			if c_home == set_slot_frozen {
				g = wait_set_gen_slow(&sh.gen, g)
				continue
			}
			return 0
		}
		if u32(c_home >> 32) == hash && eq(ctx, e_home) {
			return e_home
		}
		idx++
		// 4-slot SIMD hash filter using Acquire loads (TSan-clean, ARM64-safe).
		for idx + 4 <= total {
			c0 := atomic_load_acq_u64(unsafe { &slots[idx] })
			c1 := atomic_load_acq_u64(unsafe { &slots[idx + 1] })
			c2 := atomic_load_acq_u64(unsafe { &slots[idx + 2] })
			c3 := atomic_load_acq_u64(unsafe { &slots[idx + 3] })
			his := simd.u32x4(u32(c0 >> 32), u32(c1 >> 32), u32(c2 >> 32), u32(c3 >> 32))
			los := simd.u32x4(u32(c0), u32(c1), u32(c2), u32(c3))
			if his.eq(target_h).or(los.eq(zero4)).any() {
				e0 := u32(c0)
				if e0 == 0 {
					if c0 == set_slot_frozen {
						g = wait_set_gen_slow(&sh.gen, g)
						break
					}
					return 0
				}
				if u32(c0 >> 32) == hash && eq(ctx, e0) {
					return e0
				}
				e1 := u32(c1)
				if e1 == 0 {
					if c1 == set_slot_frozen {
						g = wait_set_gen_slow(&sh.gen, g)
						break
					}
					return 0
				}
				if u32(c1 >> 32) == hash && eq(ctx, e1) {
					return e1
				}
				e2 := u32(c2)
				if e2 == 0 {
					if c2 == set_slot_frozen {
						g = wait_set_gen_slow(&sh.gen, g)
						break
					}
					return 0
				}
				if u32(c2 >> 32) == hash && eq(ctx, e2) {
					return e2
				}
				e3 := u32(c3)
				if e3 == 0 {
					if c3 == set_slot_frozen {
						g = wait_set_gen_slow(&sh.gen, g)
						break
					}
					return 0
				}
				if u32(c3 >> 32) == hash && eq(ctx, e3) {
					return e3
				}
			}
			idx += 4
			if (idx & 4) == 0 && idx + 8 < total {
				C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
			}
		}
		if idx + 4 > total {
			for idx <= total {
				cur := atomic_load_acq_u64(unsafe { &slots[idx] })
				existing := u32(cur)
				if _unlikely_(existing == 0) {
					if cur == set_slot_frozen {
						g = wait_set_gen_slow(&sh.gen, g)
						break
					}
					return 0
				}
				if u32(cur >> 32) == hash && eq(ctx, existing) {
					return existing
				}
				idx++
			}
		}
	}
	return 0
}

// insert inserts (hash, id) if not already present. Returns true if newly inserted.
@[inline]
pub fn (mut s SharedHandleSet) insert(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := s.insert_inner(hash, id)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (mut s SharedHandleSet) insert_ebr_held(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	return s.insert_inner(hash, id)
}

@[direct_array_access]
fn (mut s SharedHandleSet) insert_inner(hash u32, id u32) bool {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	mut sh := unsafe { &s.shards[shard_idx] }
	packed := (u64(hash) << 32) | u64(id)
	for {
		g := atomic_load_acq_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		slots := arr.slots_ptr()
		mut idx := int(m & arr.mask)
		for {
			cur := atomic_load_acq_u64(unsafe { &slots[idx] })
			if cur == packed {
				return false
			}
			if _unlikely_(u32(cur) == 0) {
				if cur != 0 || atomic_load_rlx_i32(&sh.room) <= 0 {
					s.grow_shard(shard_idx, g)
					break
				}
				if atomic_cas_acq_rel_u64(unsafe { &slots[idx] }, 0, packed) {
					if arr.homes < 256 {
						if (idx & 3) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 4) <= 4 {
							s.grow_shard(shard_idx, g)
						}
					} else if (idx & 15) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 16) <= 16 {
						s.grow_shard(shard_idx, g)
					}
					return true
				}
				continue
			}
			idx++
			if (idx & 7) == 0 {
				C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
			}
		}
	}
	return false
}

// find_or_insert looks up an entry matching hash and eq(existing_id).
// Only calls alloc_id() when hitting an empty slot (speculative-avoidance).
@[direct_array_access; noinline]
fn (mut s SharedHandleSet) find_or_insert_slow(shard_idx int, start_g u64, hash u32, start_idx int, start_cur u64, start_candidate u32, start_have_cur bool, eq fn (u32) bool, alloc_id fn () u32) u32 {
	mut sh := unsafe { &s.shards[shard_idx] }
	mut g := start_g
	mut idx := start_idx
	mut candidate := start_candidate
	mut cur := start_cur
	mut have_cur := start_have_cur
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		slots := arr.slots_ptr()
		for {
			if !have_cur {
				cur = atomic_load_acq_u64(unsafe { &slots[idx] })
			}
			have_cur = false
			existing := u32(cur)
			if existing == 0 {
				if cur != 0 || atomic_load_rlx_i32(&sh.room) <= 0 {
					s.grow_shard(shard_idx, g)
					break
				}
				if candidate == 0 {
					candidate = alloc_id()
				}
				packed := (u64(hash) << 32) | u64(candidate)
				if atomic_cas_acq_rel_u64(unsafe { &slots[idx] }, 0, packed) {
					if arr.homes < 256 {
						if (idx & 3) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 4) <= 4 {
							s.grow_shard(shard_idx, g)
						}
					} else if (idx & 15) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 16) <= 16 {
						s.grow_shard(shard_idx, g)
					}
					return candidate
				}
				continue
			}
			if u32(cur >> 32) == hash && eq(existing) {
				return existing
			}
			idx++
			if (idx & 7) == 0 {
				C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
			}
		}
		g = atomic_load_acq_u64(&sh.gen)
		new_arr := unsafe { *(&sh.arrs[0] + int(g)) }
		idx = int(mix_hash32(hash) & new_arr.mask)
	}
	return candidate
}

// find_or_insert looks up an entry matching hash and eq(existing_id).
// Only calls alloc_id() when hitting an empty slot (speculative-avoidance).
@[inline]
pub fn (mut s SharedHandleSet) find_or_insert(hash u32, eq fn (u32) bool, alloc_id fn () u32) u32 {
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := s.find_or_insert_inner(hash, eq, alloc_id)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (mut s SharedHandleSet) find_or_insert_ebr_held(hash u32, eq fn (u32) bool, alloc_id fn () u32) u32 {
	return s.find_or_insert_inner(hash, eq, alloc_id)
}

@[direct_array_access]
fn (mut s SharedHandleSet) find_or_insert_inner(hash u32, eq fn (u32) bool, alloc_id fn () u32) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	mut sh := unsafe { &s.shards[shard_idx] }
	g := atomic_load_acq_u64(&sh.gen)
	arr := unsafe { *(&sh.arrs[0] + int(g)) }
	slots := arr.slots_ptr()
	mut idx := int(m & arr.mask)
	for {
		cur := atomic_load_acq_u64(unsafe { &slots[idx] })
		existing := u32(cur)
		if _unlikely_(existing == 0) {
			if _likely_(cur == 0 && atomic_load_rlx_i32(&sh.room) > 0) {
				candidate := alloc_id()
				packed := (u64(hash) << 32) | u64(candidate)
				if _likely_(atomic_cas_acq_rel_u64(unsafe { &slots[idx] }, 0, packed)) {
					if arr.homes < 256 {
						if _unlikely_((idx & 3) == 0) && atomic_fetch_sub_rlx_i32(&sh.room, 4) <= 4 {
							s.grow_shard(shard_idx, g)
						}
					} else if _unlikely_((idx & 15) == 0)
						&& atomic_fetch_sub_rlx_i32(&sh.room, 16) <= 16 {
						s.grow_shard(shard_idx, g)
					}
					return candidate
				}
				return s.find_or_insert_slow(shard_idx, g, hash, idx, 0, candidate, false,
					eq, alloc_id)
			}
			return s.find_or_insert_slow(shard_idx, g, hash, idx, cur, 0, true, eq, alloc_id)
		}
		if u32(cur >> 32) == hash && eq(existing) {
			return existing
		}
		idx++
		if (idx & 7) == 0 {
			C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
		}
	}
	return 0
}

@[direct_array_access; noinline]
fn (mut s SharedHandleSet) find_or_insert_ctx_slow(shard_idx int, start_g u64, hash u32, start_idx int, start_cur u64, start_candidate u32, start_have_cur bool, ctx voidptr, eq fn (voidptr, u32) bool, alloc_fn fn (voidptr) u32) u32 {
	mut sh := unsafe { &s.shards[shard_idx] }
	mut g := start_g
	mut idx := start_idx
	mut candidate := start_candidate
	mut cur := start_cur
	mut have_cur := start_have_cur
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		slots := arr.slots_ptr()
		for {
			if !have_cur {
				cur = atomic_load_acq_u64(unsafe { &slots[idx] })
			}
			have_cur = false
			existing := u32(cur)
			if existing == 0 {
				if cur != 0 || atomic_load_rlx_i32(&sh.room) <= 0 {
					s.grow_shard(shard_idx, g)
					break
				}
				if candidate == 0 {
					candidate = alloc_fn(ctx)
				}
				packed := (u64(hash) << 32) | u64(candidate)
				if atomic_cas_acq_rel_u64(unsafe { &slots[idx] }, 0, packed) {
					if arr.homes < 256 {
						if (idx & 3) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 4) <= 4 {
							s.grow_shard(shard_idx, g)
						}
					} else if (idx & 15) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 16) <= 16 {
						s.grow_shard(shard_idx, g)
					}
					return candidate
				}
				continue
			}
			if u32(cur >> 32) == hash && eq(ctx, existing) {
				return existing
			}
			idx++
			if (idx & 7) == 0 {
				C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
			}
		}
		g = atomic_load_acq_u64(&sh.gen)
		new_arr := unsafe { *(&sh.arrs[0] + int(g)) }
		idx = int(mix_hash32(hash) & new_arr.mask)
	}
	return candidate
}

// find_or_insert_ctx is the zero-closure-allocation variant of find_or_insert.
@[inline]
pub fn (mut s SharedHandleSet) find_or_insert_ctx(hash u32, ctx voidptr, eq fn (voidptr, u32) bool, alloc_fn fn (voidptr) u32) u32 {
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := s.find_or_insert_ctx_inner(hash, ctx, eq, alloc_fn)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (mut s SharedHandleSet) find_or_insert_ctx_ebr_held(hash u32, ctx voidptr, eq fn (voidptr, u32) bool, alloc_fn fn (voidptr) u32) u32 {
	return s.find_or_insert_ctx_inner(hash, ctx, eq, alloc_fn)
}

@[direct_array_access]
fn (mut s SharedHandleSet) find_or_insert_ctx_inner(hash u32, ctx voidptr, eq fn (voidptr, u32) bool, alloc_fn fn (voidptr) u32) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	mut sh := unsafe { &s.shards[shard_idx] }
	g := atomic_load_acq_u64(&sh.gen)
	arr := unsafe { *(&sh.arrs[0] + int(g)) }
	slots := arr.slots_ptr()
	mut idx := int(m & arr.mask)
	for {
		cur := atomic_load_acq_u64(unsafe { &slots[idx] })
		existing := u32(cur)
		if _unlikely_(existing == 0) {
			if _likely_(cur == 0 && atomic_load_rlx_i32(&sh.room) > 0) {
				candidate := alloc_fn(ctx)
				packed := (u64(hash) << 32) | u64(candidate)
				if _likely_(atomic_cas_acq_rel_u64(unsafe { &slots[idx] }, 0, packed)) {
					if arr.homes < 256 {
						if _unlikely_((idx & 3) == 0) && atomic_fetch_sub_rlx_i32(&sh.room, 4) <= 4 {
							s.grow_shard(shard_idx, g)
						}
					} else if _unlikely_((idx & 15) == 0)
						&& atomic_fetch_sub_rlx_i32(&sh.room, 16) <= 16 {
						s.grow_shard(shard_idx, g)
					}
					return candidate
				}
				return s.find_or_insert_ctx_slow(shard_idx, g, hash, idx, 0, candidate,
					false, ctx, eq, alloc_fn)
			}
			return s.find_or_insert_ctx_slow(shard_idx, g, hash, idx, cur, 0, true, ctx,
				eq, alloc_fn)
		}
		if u32(cur >> 32) == hash && eq(ctx, existing) {
			return existing
		}
		idx++
		if (idx & 7) == 0 {
			C.kestrel_prefetch_read(unsafe { &slots[idx + 8] })
		}
	}
	return 0
}

// count returns total active entries across all 64 shards.
pub fn (s &SharedHandleSet) count() int {
	ebr_enter()
	mut total := 0
	for i in 0 .. shared_shards {
		sh := unsafe { &s.shards[i] }
		g := atomic_load_acq_u64(&sh.gen)
		arr := sh.arrs[g]
		if unsafe { arr != nil } {
			slots := arr.slots_ptr()
			for idx in 0 .. arr.total {
				cur := atomic_load_acq_u64(unsafe { &slots[idx] })
				if u32(cur) != 0 {
					total++
				}
			}
		}
	}
	ebr_exit()
	return total
}

// total_homes returns total primary home slots allocated across all 64 shards.
@[noalloc]
pub fn (s &SharedHandleSet) total_homes() int {
	ebr_enter()
	mut total := 0
	for i in 0 .. shared_shards {
		g := atomic_load_acq_u64(&s.shards[i].gen)
		arr := s.shards[i].arrs[g]
		if !isnil(arr) {
			total += int(arr.homes)
		}
	}
	ebr_exit()
	return total
}

// shrink compacts over-provisioned shards (>= 64 homes/shard and < 25% load).
pub fn (mut s SharedHandleSet) shrink() {
	for i in 0 .. shared_shards {
		mut sh := unsafe { &s.shards[i] }
		sh.grow_mu.lock()
		cur_gen := atomic_load_acq_u64(&sh.gen)
		old_arr := sh.arrs[cur_gen]
		if unsafe { old_arr != nil } && old_arr.homes >= 64 {
			old_slots := old_arr.slots_ptr()
			mut cnt := 0
			for idx in 0 .. old_arr.total {
				if u32(atomic_load_acq_u64(unsafe { &old_slots[idx] })) != 0 {
					cnt++
				}
			}
			if cnt * 4 < int(old_arr.homes) {
				mut target := u32(16)
				need := cnt * 2
				for int(target) < need {
					target <<= 1
				}
				if target < old_arr.homes {
					migrate_set_shard_locked(mut s, mut sh, cur_gen, target)
				}
			}
		}
		sh.grow_mu.unlock()
	}
}

// reclaim_retired frees retired shard backing buffers once all concurrent readers
// have passed an epoch grace period.
@[ignore_overflow]
pub fn (mut s SharedHandleSet) reclaim_retired() {
	pin_compact_arena()
	if atomic_load_rlx_u64(&s.retired_pending) == 0 {
		return
	}
	if !atomic_cas_acq_rel_u64(&s.reclaiming, 0, 1) {
		return
	}
	mut cur_ep := u64(0)
	min_ep := C.kestrel_ebr_quiesce(g_ebr_state, &cur_ep)
	if cur_ep != 0 {
		mut freed := u64(0)
		mut freed_bytes := u64(0)
		for i in 0 .. shared_shards {
			mut sh := unsafe { &s.shards[i] }
			if atomic_load_acq_u64(unsafe { &u64(&sh.cold) }) == 0 {
				continue
			}
			sh.grow_mu.lock()
			mut cold := sh.cold
			if !isnil(cold) {
				mut w_idx := 0
				for ri in 0 .. cold.retired_count {
					rarr := cold.retired_arrays[ri]
					rep := cold.retired_epochs[ri]
					if unsafe { rarr != nil } && rep <= cur_ep && rep < min_ep {
						for g in 0 .. shared_max_gens {
							if voidptr(sh.arrs[g]) == voidptr(rarr) {
								sh.arrs[g] = unsafe { nil }
							}
						}
						freed_bytes += u64(32) + u64(rarr.total + 1) * u64(sizeof(u64))
						free_noscan(rarr)
						freed++
					} else if unsafe { rarr != nil } {
						cold.retired_arrays[w_idx] = rarr
						cold.retired_epochs[w_idx] = rep
						w_idx++
					}
				}
				for k in w_idx .. cold.retired_count {
					cold.retired_arrays[k] = unsafe { nil }
					cold.retired_epochs[k] = 0
				}
				cold.retired_count = w_idx
				mut ew_idx := 0
				for ei in 0 .. cold.retired_extra.len {
					earr := cold.retired_extra[ei]
					eep := cold.retired_extra_epochs[ei]
					if unsafe { earr != nil } && eep <= cur_ep && eep < min_ep {
						for g in 0 .. shared_max_gens {
							if voidptr(sh.arrs[g]) == voidptr(earr) {
								sh.arrs[g] = unsafe { nil }
							}
						}
						freed_bytes += u64(32) + u64(earr.total + 1) * u64(sizeof(u64))
						free_noscan(earr)
						freed++
					} else if unsafe { earr != nil } {
						cold.retired_extra[ew_idx] = earr
						cold.retired_extra_epochs[ew_idx] = eep
						ew_idx++
					}
				}
				cold.retired_extra.trim(ew_idx)
				cold.retired_extra_epochs.trim(ew_idx)
			}
			sh.grow_mu.unlock()
		}
		if freed > 0 {
			atomic_fetch_add_rlx_u64(&s.retired_pending, u64(0) - freed)
			if freed_bytes >= 16384 {
				_ = flush_caller_tcache()
			}
		}
	}
	atomic_store_rel_u64(&s.reclaiming, 0)
}

// free releases all active and retired shard backing buffers.
pub fn (mut s SharedHandleSet) free() {
	for i in 0 .. shared_shards {
		mut sh := unsafe { &s.shards[i] }
		sh.grow_mu.lock()
		if !isnil(sh.cold) {
			mut cold := sh.cold
			for ri in 0 .. cold.retired_count {
				rarr := cold.retired_arrays[ri]
				if unsafe { rarr != nil } {
					for g in 0 .. shared_max_gens {
						if voidptr(sh.arrs[g]) == voidptr(rarr) {
							sh.arrs[g] = unsafe { nil }
						}
					}
					free_noscan(rarr)
					cold.retired_arrays[ri] = unsafe { nil }
				}
			}
			cold.retired_count = 0
			for earr in cold.retired_extra {
				if unsafe { earr != nil } {
					for g in 0 .. shared_max_gens {
						if voidptr(sh.arrs[g]) == voidptr(earr) {
							sh.arrs[g] = unsafe { nil }
						}
					}
					free_noscan(earr)
				}
			}
			$if !gcboehm ? {
				unsafe {
					cold.retired_extra.free()
					cold.retired_extra_epochs.free()
				}
				free_noscan(cold)
			}
			sh.cold = unsafe { nil }
		}
		max_g := int(atomic_load_acq_u64(&sh.gen))
		start_g := if !isnil(s.base_block) && sh.pad0 != 0 { 1 } else { 0 }
		for g in start_g .. max_g + 1 {
			arr := sh.arrs[g]
			if unsafe { arr != nil } {
				free_noscan(arr)
			}
		}
		for g in 0 .. max_g + 1 {
			sh.arrs[g] = unsafe { nil }
		}
		sh.pad0 = 0
		atomic_store_rlx_i32(&sh.room, 0)
		atomic_store_rel_u64(&sh.gen, 0)
		sh.grow_mu.unlock()
	}
	atomic_store_rlx_u64(&s.retired_pending, 0)
	if !isnil(s.base_block) {
		free_noscan(s.base_block)
		s.base_block = unsafe { nil }
	}
}

// ============================================================================
// SharedPairMap: 64-shard lock-free-read / CAS-insert u64 -> u32 map
// Backed by unmanaged C.calloc (alloc_noscan_array) so Boehm GC never traces slots.
// Each slot is 2 u64 words:
//   words[2*i]     = key (0 = empty, pair_frozen_key = frozen, pair_end_key = end)
//   words[2*i + 1] = cell (pair_present | u64(val), or 0 while reserved)
// Keys 0, pair_frozen_key, pair_end_key are handled via dedicated atomic cells
// so all 2^64 u64 keys are valid.
// Epoch-free lifetime: superseded shard arrays stay live until free(), eliminating
// per-lookup pin/unpin atomic barriers.
// ============================================================================

const pair_present = u64(1) << 32
const pair_reserving = u64(1) << 33
const pair_frozen_key = u64(0xffff_ffff_ffff_fffe)
const pair_end_key = u64(0xffff_ffff_ffff_ffff)

struct SharedPairArray {
mut:
	max_load u64
	total    int // homes + shared_tail_slots
	mask     u32
	homes    u32
	pad0     u64
}

@[inline; noalloc]
fn (a &SharedPairArray) words_ptr() &u64 {
	return unsafe { &u64(&u8(a) + 32) }
}

fn new_shared_pair_array(homes u32) &SharedPairArray {
	total := int(homes) + shared_tail_for(homes)
	total_bytes := uint(32) + uint((total + 1) * 2) * uint(sizeof(u64))
	raw := alloc_noscan_zero(total_bytes)
	mut arr := unsafe { &SharedPairArray(raw) }
	arr.max_load = u64(homes - (homes >> 2)) // 75% load bound
	arr.total = total
	arr.mask = homes - 1
	arr.homes = homes
	unsafe {
		arr.words_ptr()[total * 2] = pair_end_key
	}
	return arr
}

struct SharedPairShardCold {
mut:
	retired_count        int
	retired_arrays       [16]&SharedPairArray
	retired_epochs       [16]u64
	retired_extra        []&SharedPairArray
	retired_extra_epochs []u64
}

@[aligned: 64]
struct SharedPairShard {
mut:
	gen     u64
	room    i32
	pad0    i32
	arrs    [16]&SharedPairArray // arrs[0..5] share cache line 0 with gen & room
	cold    &SharedPairShardCold = unsafe { nil }
	grow_mu sync.Mutex
}

@[noinit]
pub struct SharedPairMap {
mut:
	base_block      voidptr = unsafe { nil }
	retired_pending u64
	reclaiming      u64
	shards          [64]SharedPairShard
	zero_cell       u64
	frozen_key_cell u64
	end_key_cell    u64
}

fn new_shared_pair_map_init(homes u32) &SharedPairMap {
	total := int(homes) + shared_tail_for(homes)
	arr_bytes := uint(32) + uint((total + 1) * 2) * uint(sizeof(u64))
	stride := (arr_bytes + 63) & ~uint(63)
	total_bytes := uint(shared_shards) * stride
	base_block := alloc_noscan_zero(total_bytes)
	mut m := &SharedPairMap{
		base_block: base_block
	}
	max_load := u64(homes - (homes >> 2))
	mask := homes - 1
	for i in 0 .. shared_shards {
		mut arr0 := unsafe { &SharedPairArray(&u8(base_block) + uint(i) * stride) }
		arr0.max_load = max_load
		arr0.total = total
		arr0.mask = mask
		arr0.homes = homes
		unsafe {
			arr0.words_ptr()[total * 2] = pair_end_key
		}
		m.shards[i].arrs[0] = arr0
		m.shards[i].pad0 = 1
		atomic_store_rlx_i32(&m.shards[i].room, i32(max_load))
		atomic_store_rel_u64(&m.shards[i].gen, 0)
	}
	return m
}

// new_shared_pair_map creates a 64-shard concurrent u64 -> u32 map sized for `initial_homes_per_shard`.
@[must_use]
pub fn new_shared_pair_map(initial_homes_per_shard int) &SharedPairMap {
	mut homes := u32(64)
	for int(homes) < initial_homes_per_shard {
		homes <<= 1
	}
	return new_shared_pair_map_init(homes)
}

// new_shared_pair_map_with_cap creates a 64-shard concurrent u64 -> u32 map starting as small as 16 homes/shard.
@[must_use]
pub fn new_shared_pair_map_with_cap(initial_shard_cap int) &SharedPairMap {
	mut homes := u32(16)
	for int(homes) < initial_shard_cap {
		homes <<= 1
	}
	return new_shared_pair_map_init(homes)
}

// new_shared_pair_map_total creates a 64-shard concurrent u64 -> u32 map sized for `total_cap`
// entries across all 64 shards (dividing `total_cap` by 64, min 16 homes/shard).
@[must_use]
pub fn new_shared_pair_map_total(total_cap int) &SharedPairMap {
	per_shard := if total_cap <= 0 {
		16
	} else {
		(total_cap + shared_shards - 1) >> shared_shard_bits
	}
	return new_shared_pair_map_with_cap(per_shard)
}

@[inline; noalloc]
fn (m &SharedPairMap) special_cell_raw(key u64) ?&u64 {
	if key == 0 {
		return unsafe { &m.zero_cell }
	}
	if key == pair_frozen_key {
		return unsafe { &m.frozen_key_cell }
	}
	if key == pair_end_key {
		return unsafe { &m.end_key_cell }
	}
	return none
}

fn migrate_pair_shard_locked(mut m SharedPairMap, mut sh SharedPairShard, cur_gen u64, target_homes u32) {
	if int(cur_gen + 1) >= shared_max_gens {
		panic('SharedPairMap exceeded maximum generation count')
	}
	old_arr := sh.arrs[cur_gen]
	mut new_homes := if target_homes >= 16 { target_homes } else { old_arr.homes * 2 }
	mut new_arr := new_shared_pair_array(new_homes)
	old_words := old_arr.words_ptr()
	mut new_words := new_arr.words_ptr()

	old_total := old_arr.total
	mut copied := i32(0)
	for i in 0 .. old_total {
		for {
			k := atomic_load_acq_u64(unsafe { &old_words[i * 2] })
			if k == 0 {
				if atomic_cas_acq_rel_u64(unsafe { &old_words[i * 2] }, 0, pair_frozen_key) {
					break
				}
				continue
			}
			if k == pair_frozen_key || k == pair_end_key {
				break
			}
			// Wait for cell to be published by the winning writer
			mut cell := atomic_load_acq_u64(unsafe { &old_words[i * 2 + 1] })
			for (cell & pair_present) == 0 {
				cell = atomic_load_acq_u64(unsafe { &old_words[i * 2 + 1] })
			}
			copied++
			pm := mix_pair64(k)
			mut dst := int(pm & new_arr.mask)
			for unsafe { new_words[dst * 2] } != 0
				&& unsafe { new_words[dst * 2] } != pair_end_key {
				dst++
			}
			if unsafe { new_words[dst * 2] } == pair_end_key {
				free_noscan(new_arr)
				new_homes *= 2
				new_arr = new_shared_pair_array(new_homes)
				new_words = new_arr.words_ptr()
				for j in 0 .. i {
					pk := atomic_load_acq_u64(unsafe { &old_words[j * 2] })
					if pk != 0 && pk != pair_frozen_key && pk != pair_end_key {
						pcell := atomic_load_acq_u64(unsafe { &old_words[j * 2 + 1] })
						ppm := mix_pair64(pk)
						mut pdst := int(ppm & new_arr.mask)
						for unsafe { new_words[pdst * 2] } != 0 {
							pdst++
						}
						unsafe {
							new_words[pdst * 2] = pk
							new_words[pdst * 2 + 1] = pcell
						}
					}
				}
				dst = int(pm & new_arr.mask)
				for unsafe { new_words[dst * 2] } != 0 {
					dst++
				}
			}
			unsafe {
				new_words[dst * 2] = k
				new_words[dst * 2 + 1] = cell
			}
			break
		}
	}

	next_gen := cur_gen + 1
	sh.arrs[next_gen] = new_arr
	rem_room := i32(new_arr.max_load) - copied
	atomic_store_rlx_i32(&sh.room, if rem_room > 0 { rem_room } else { i32(0) })
	atomic_store_rel_u64(&sh.gen, next_gen)
	if cur_gen > 0 || sh.pad0 == 0 {
		retire_ep := ebr_current_epoch()
		if isnil(sh.cold) {
			$if gcboehm ? {
				new_cold := &SharedPairShardCold{}
				atomic_store_rel_u64(unsafe { &u64(&sh.cold) }, u64(voidptr(new_cold)))
			} $else {
				new_cold := alloc_noscan_item[SharedPairShardCold]()
				atomic_store_rel_u64(unsafe { &u64(&sh.cold) }, u64(voidptr(new_cold)))
			}
		}
		mut cold := sh.cold
		if cold.retired_count < shared_max_gens {
			cold.retired_arrays[cold.retired_count] = old_arr
			cold.retired_epochs[cold.retired_count] = retire_ep
			cold.retired_count++
		} else {
			cold.retired_extra << old_arr
			cold.retired_extra_epochs << retire_ep
		}
		atomic_fetch_add_rlx_u64(&m.retired_pending, 1)
	}
}

@[noinline]
fn (mut m SharedPairMap) grow_shard(shard_idx int, expected_gen u64) {
	pin_compact_arena()
	mut sh := unsafe { &m.shards[shard_idx] }
	if atomic_load_acq_u64(&sh.gen) != expected_gen {
		return
	}
	sh.grow_mu.lock()
	cur_gen := atomic_load_acq_u64(&sh.gen)
	if cur_gen != expected_gen {
		sh.grow_mu.unlock()
		return
	}
	migrate_pair_shard_locked(mut m, mut sh, cur_gen, 0)
	sh.grow_mu.unlock()
}

@[noinline]
fn (m &SharedPairMap) get_special(key u64) ?u32 {
	if cell_ptr := m.special_cell_raw(key) {
		mut cell := atomic_load_acq_u64(cell_ptr)
		for cell == pair_reserving {
			cell = atomic_load_acq_u64(cell_ptr)
		}
		if (cell & pair_present) != 0 {
			return u32(cell)
		}
	}
	return none
}

@[noinline]
fn (m &SharedPairMap) get_frozen_slow(sh &SharedPairShard, g_in u64, key u64, pm u64) ?u32 {
	mut g := wait_set_gen_slow(&sh.gen, g_in)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		words := arr.words_ptr()
		mut slot_ptr := unsafe { &words[int(pm & arr.mask) * 2] }
		for {
			k := atomic_load_acq_u64(slot_ptr)
			if k == 0 || k == pair_end_key {
				return none
			}
			if k == key {
				cell_ptr := unsafe { slot_ptr + 1 }
				cell := atomic_load_acq_u64(cell_ptr)
				if _likely_((cell & pair_present) != 0) {
					return u32(cell)
				}
				return wait_pair_cell_slow(cell_ptr)
			}
			if _unlikely_(k == pair_frozen_key) {
				g = wait_set_gen_slow(&sh.gen, g)
				break
			}
			unsafe {
				slot_ptr += 2
			}
		}
	}
	return none
}

// get performs a lock-free lookup for `key`, returning none if absent.
@[inline]
pub fn (m &SharedPairMap) get(key u64) ?u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		return m.get_special(key)
	}
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := m.get_inner(key)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (m &SharedPairMap) get_ebr_held(key u64) ?u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		return m.get_special(key)
	}
	return m.get_inner(key)
}

@[direct_array_access]
fn (m &SharedPairMap) get_inner(key u64) ?u32 {
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	sh := unsafe { &m.shards[shard_idx] }
	g := atomic_load_acq_u64(&sh.gen)
	arr := unsafe { *(&sh.arrs[0] + int(g)) }
	words := arr.words_ptr()
	mut slot_ptr := unsafe { &words[int(pm & arr.mask) * 2] }
	for {
		k := atomic_load_acq_u64(slot_ptr)
		if k == 0 || k == pair_end_key {
			return none
		}
		if k == key {
			cell_ptr := unsafe { slot_ptr + 1 }
			cell := atomic_load_acq_u64(cell_ptr)
			if _likely_((cell & pair_present) != 0) {
				return u32(cell)
			}
			return wait_pair_cell_slow(cell_ptr)
		}
		if _unlikely_(k == pair_frozen_key) {
			return m.get_frozen_slow(sh, g, key, pm)
		}
		unsafe {
			slot_ptr += 2
		}
	}
	return none
}

@[noinline]
fn (mut m SharedPairMap) insert_or_get_special(key u64, val u32) u32 {
	if cell_ptr := m.special_cell_raw(key) {
		for {
			cur := atomic_load_acq_u64(cell_ptr)
			if (cur & pair_present) != 0 {
				return u32(cur)
			}
			if cur == 0 && atomic_cas_acq_rel_u64(cell_ptr, 0, pair_present | u64(val)) {
				return val
			}
		}
	}
	return val
}

// insert_or_get inserts (key -> val) if absent, returning the winning value.
@[inline]
pub fn (mut m SharedPairMap) insert_or_get(key u64, val u32) u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		return m.insert_or_get_special(key, val)
	}
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := m.insert_or_get_inner(key, val)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (mut m SharedPairMap) insert_or_get_ebr_held(key u64, val u32) u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		return m.insert_or_get_special(key, val)
	}
	return m.insert_or_get_inner(key, val)
}

@[direct_array_access]
fn (mut m SharedPairMap) insert_or_get_inner(key u64, val u32) u32 {
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	mut sh := unsafe { &m.shards[shard_idx] }
	for {
		g := atomic_load_acq_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		words := arr.words_ptr()
		mut idx := int(pm & arr.mask)
		for {
			k := atomic_load_acq_u64(unsafe { &words[idx * 2] })
			if k == 0 {
				if atomic_load_rlx_i32(&sh.room) <= 0 {
					m.grow_shard(shard_idx, g)
					break
				}
				if atomic_cas_acq_rel_u64(unsafe { &words[idx * 2] }, 0, key) {
					atomic_store_rel_u64(unsafe { &words[idx * 2 + 1] }, pair_present | u64(val))
					if arr.homes < 256 {
						if (idx & 3) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 4) <= 4 {
							m.grow_shard(shard_idx, g)
						}
					} else if (idx & 15) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 16) <= 16 {
						m.grow_shard(shard_idx, g)
					}
					return val
				}
				continue
			}
			if k == key {
				cell_ptr := unsafe { &words[idx * 2 + 1] }
				cell := atomic_load_acq_u64(cell_ptr)
				if _likely_((cell & pair_present) != 0) {
					return u32(cell)
				}
				return wait_pair_cell_slow(cell_ptr)
			}
			if _unlikely_(k >= pair_frozen_key) {
				m.grow_shard(shard_idx, g)
				break
			}
			idx++
			if (idx & 3) == 0 {
				C.kestrel_prefetch_read(unsafe { &words[(idx + 4) * 2] })
			}
		}
	}
	return val
}

// get_or_insert checks the map lock-free before invoking create().
// Safe when create() is re-entrant on the same SharedPairMap.
pub fn (mut m SharedPairMap) get_or_insert(key u64, create fn () u32) u32 {
	if existing := m.get(key) {
		return existing
	}
	val := create()
	return m.insert_or_get(key, val)
}

pub fn (mut m SharedPairMap) get_or_insert_ebr_held(key u64, create fn () u32) u32 {
	if existing := m.get_ebr_held(key) {
		return existing
	}
	val := create()
	return m.insert_or_get_ebr_held(key, val)
}

// get_or_insert_ctx is the zero-closure-allocation variant of get_or_insert.
pub fn (mut m SharedPairMap) get_or_insert_ctx(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if existing := m.get(key) {
		return existing
	}
	val := create(ctx)
	return m.insert_or_get(key, val)
}

pub fn (mut m SharedPairMap) get_or_insert_ctx_ebr_held(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if existing := m.get_ebr_held(key) {
		return existing
	}
	val := create(ctx)
	return m.insert_or_get_ebr_held(key, val)
}

@[noinline]
fn (mut m SharedPairMap) reserve_or_get_special(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if cell_ptr := m.special_cell_raw(key) {
		for {
			cur := atomic_load_acq_u64(cell_ptr)
			if (cur & pair_present) != 0 {
				return u32(cur)
			}
			if cur == 0 && atomic_cas_acq_rel_u64(cell_ptr, 0, pair_reserving) {
				val := create(ctx)
				atomic_store_rel_u64(cell_ptr, pair_present | u64(val))
				return val
			}
		}
	}
	return 0
}

// reserve_or_get atomically reserves the slot BEFORE calling create(ctx),
// guaranteeing create(ctx) runs at most once per key across all threads.
// Precondition: create(ctx) MUST NOT re-entrantly access this same SharedPairMap.
@[inline]
pub fn (mut m SharedPairMap) reserve_or_get(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		return m.reserve_or_get_special(key, ctx, create)
	}
	pinned := ebr_is_pinned()
	if _unlikely_(!pinned) {
		ebr_enter_slow()
	}
	res := m.reserve_or_get_inner(key, ctx, create)
	if _unlikely_(!pinned) {
		ebr_exit_slow()
	}
	return res
}

@[inline]
pub fn (mut m SharedPairMap) reserve_or_get_ebr_held(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		return m.reserve_or_get_special(key, ctx, create)
	}
	return m.reserve_or_get_inner(key, ctx, create)
}

@[direct_array_access]
fn (mut m SharedPairMap) reserve_or_get_inner(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	mut sh := unsafe { &m.shards[shard_idx] }
	for {
		g := atomic_load_acq_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		words := arr.words_ptr()
		mut idx := int(pm & arr.mask)
		for {
			k := atomic_load_acq_u64(unsafe { &words[idx * 2] })
			if k == 0 {
				if atomic_load_rlx_i32(&sh.room) <= 0 {
					m.grow_shard(shard_idx, g)
					break
				}
				if atomic_cas_acq_rel_u64(unsafe { &words[idx * 2] }, 0, key) {
					val := create(ctx)
					atomic_store_rel_u64(unsafe { &words[idx * 2 + 1] }, pair_present | u64(val))
					if arr.homes < 256 {
						if (idx & 3) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 4) <= 4 {
							m.grow_shard(shard_idx, g)
						}
					} else if (idx & 15) == 0 && atomic_fetch_sub_rlx_i32(&sh.room, 16) <= 16 {
						m.grow_shard(shard_idx, g)
					}
					return val
				}
				continue
			}
			if k == key {
				cell_ptr := unsafe { &words[idx * 2 + 1] }
				cell := atomic_load_acq_u64(cell_ptr)
				if _likely_((cell & pair_present) != 0) {
					return u32(cell)
				}
				return wait_pair_cell_slow(cell_ptr)
			}
			if _unlikely_(k >= pair_frozen_key) {
				m.grow_shard(shard_idx, g)
				break
			}
			idx++
			if (idx & 3) == 0 {
				C.kestrel_prefetch_read(unsafe { &words[(idx + 4) * 2] })
			}
		}
	}
	return 0
}

// count returns total active entries across all shards and special cells.
pub fn (m &SharedPairMap) count() int {
	ebr_enter()
	mut total := 0
	if (atomic_load_acq_u64(&m.zero_cell) & pair_present) != 0 {
		total++
	}
	if (atomic_load_acq_u64(&m.frozen_key_cell) & pair_present) != 0 {
		total++
	}
	if (atomic_load_acq_u64(&m.end_key_cell) & pair_present) != 0 {
		total++
	}
	for i in 0 .. shared_shards {
		sh := unsafe { &m.shards[i] }
		g := atomic_load_acq_u64(&sh.gen)
		arr := sh.arrs[g]
		if unsafe { arr != nil } {
			words := arr.words_ptr()
			for idx in 0 .. arr.total {
				k := atomic_load_acq_u64(unsafe { &words[idx * 2] })
				if k != 0 && k < pair_frozen_key {
					total++
				}
			}
		}
	}
	ebr_exit()
	return total
}

// total_homes returns total primary home slots allocated across all 64 shards.
@[noalloc]
pub fn (m &SharedPairMap) total_homes() int {
	ebr_enter()
	mut total := 0
	for i in 0 .. shared_shards {
		g := atomic_load_acq_u64(&m.shards[i].gen)
		arr := m.shards[i].arrs[g]
		if !isnil(arr) {
			total += int(arr.homes)
		}
	}
	ebr_exit()
	return total
}

// shrink compacts over-provisioned shards (>= 64 homes/shard and < 25% load).
pub fn (mut m SharedPairMap) shrink() {
	for i in 0 .. shared_shards {
		mut sh := unsafe { &m.shards[i] }
		sh.grow_mu.lock()
		cur_gen := atomic_load_acq_u64(&sh.gen)
		old_arr := sh.arrs[cur_gen]
		if unsafe { old_arr != nil } && old_arr.homes >= 64 {
			old_words := old_arr.words_ptr()
			mut cnt := 0
			for idx in 0 .. old_arr.total {
				k := atomic_load_acq_u64(unsafe { &old_words[idx * 2] })
				if k != 0 && k < pair_frozen_key {
					cnt++
				}
			}
			if cnt * 4 < int(old_arr.homes) {
				mut target := u32(16)
				need := cnt * 2
				for int(target) < need {
					target <<= 1
				}
				if target < old_arr.homes {
					migrate_pair_shard_locked(mut m, mut sh, cur_gen, target)
				}
			}
		}
		sh.grow_mu.unlock()
	}
}

// reclaim_retired frees retired shard backing buffers once all concurrent readers
// have passed an epoch grace period.
@[ignore_overflow]
pub fn (mut m SharedPairMap) reclaim_retired() {
	pin_compact_arena()
	if atomic_load_rlx_u64(&m.retired_pending) == 0 {
		return
	}
	if !atomic_cas_acq_rel_u64(&m.reclaiming, 0, 1) {
		return
	}
	mut cur_ep := u64(0)
	min_ep := C.kestrel_ebr_quiesce(g_ebr_state, &cur_ep)
	if cur_ep != 0 {
		mut freed := u64(0)
		mut freed_bytes := u64(0)
		for i in 0 .. shared_shards {
			mut sh := unsafe { &m.shards[i] }
			if atomic_load_acq_u64(unsafe { &u64(&sh.cold) }) == 0 {
				continue
			}
			sh.grow_mu.lock()
			mut cold := sh.cold
			if !isnil(cold) {
				mut w_idx := 0
				for ri in 0 .. cold.retired_count {
					rarr := cold.retired_arrays[ri]
					rep := cold.retired_epochs[ri]
					if unsafe { rarr != nil } && rep <= cur_ep && rep < min_ep {
						for g in 0 .. shared_max_gens {
							if voidptr(sh.arrs[g]) == voidptr(rarr) {
								sh.arrs[g] = unsafe { nil }
							}
						}
						freed_bytes += u64(32) + u64((rarr.total + 1) * 2) * u64(sizeof(u64))
						free_noscan(rarr)
						freed++
					} else if unsafe { rarr != nil } {
						cold.retired_arrays[w_idx] = rarr
						cold.retired_epochs[w_idx] = rep
						w_idx++
					}
				}
				for k in w_idx .. cold.retired_count {
					cold.retired_arrays[k] = unsafe { nil }
					cold.retired_epochs[k] = 0
				}
				cold.retired_count = w_idx
				mut ew_idx := 0
				for ei in 0 .. cold.retired_extra.len {
					earr := cold.retired_extra[ei]
					eep := cold.retired_extra_epochs[ei]
					if unsafe { earr != nil } && eep <= cur_ep && eep < min_ep {
						for g in 0 .. shared_max_gens {
							if voidptr(sh.arrs[g]) == voidptr(earr) {
								sh.arrs[g] = unsafe { nil }
							}
						}
						freed_bytes += u64(32) + u64((earr.total + 1) * 2) * u64(sizeof(u64))
						free_noscan(earr)
						freed++
					} else if unsafe { earr != nil } {
						cold.retired_extra[ew_idx] = earr
						cold.retired_extra_epochs[ew_idx] = eep
						ew_idx++
					}
				}
				cold.retired_extra.trim(ew_idx)
				cold.retired_extra_epochs.trim(ew_idx)
			}
			sh.grow_mu.unlock()
		}
		if freed > 0 {
			atomic_fetch_add_rlx_u64(&m.retired_pending, u64(0) - freed)
			if freed_bytes >= 16384 {
				_ = flush_caller_tcache()
			}
		}
	}
	atomic_store_rel_u64(&m.reclaiming, 0)
}

// free releases all active and retired shard buffers.
pub fn (mut m SharedPairMap) free() {
	for i in 0 .. shared_shards {
		mut sh := unsafe { &m.shards[i] }
		sh.grow_mu.lock()
		if !isnil(sh.cold) {
			mut cold := sh.cold
			for ri in 0 .. cold.retired_count {
				rarr := cold.retired_arrays[ri]
				if unsafe { rarr != nil } {
					for g in 0 .. shared_max_gens {
						if voidptr(sh.arrs[g]) == voidptr(rarr) {
							sh.arrs[g] = unsafe { nil }
						}
					}
					free_noscan(rarr)
					cold.retired_arrays[ri] = unsafe { nil }
				}
			}
			cold.retired_count = 0
			for earr in cold.retired_extra {
				if unsafe { earr != nil } {
					for g in 0 .. shared_max_gens {
						if voidptr(sh.arrs[g]) == voidptr(earr) {
							sh.arrs[g] = unsafe { nil }
						}
					}
					free_noscan(earr)
				}
			}
			$if !gcboehm ? {
				unsafe {
					cold.retired_extra.free()
					cold.retired_extra_epochs.free()
				}
				free_noscan(cold)
			}
			sh.cold = unsafe { nil }
		}
		max_g := int(atomic_load_acq_u64(&sh.gen))
		start_g := if !isnil(m.base_block) && sh.pad0 != 0 { 1 } else { 0 }
		for g in start_g .. max_g + 1 {
			arr := sh.arrs[g]
			if unsafe { arr != nil } {
				free_noscan(arr)
			}
		}
		for g in 0 .. max_g + 1 {
			sh.arrs[g] = unsafe { nil }
		}
		sh.pad0 = 0
		atomic_store_rlx_i32(&sh.room, 0)
		atomic_store_rel_u64(&sh.gen, 0)
		sh.grow_mu.unlock()
	}
	atomic_store_rlx_u64(&m.retired_pending, 0)
	if !isnil(m.base_block) {
		free_noscan(m.base_block)
		m.base_block = unsafe { nil }
	}
	atomic_store_rel_u64(&m.zero_cell, 0)
	atomic_store_rel_u64(&m.frozen_key_cell, 0)
	atomic_store_rel_u64(&m.end_key_cell, 0)
}
